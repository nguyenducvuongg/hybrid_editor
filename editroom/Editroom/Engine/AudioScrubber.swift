import AVFoundation
import os

/// Audio scrubbing that answers instantly. The edit's mixed sound is rendered into memory in the
/// background whenever the audio changes; scrubbing then plays straight out of that memory through
/// a low-latency render callback, so sound starts within one audio buffer (about 10 ms) of the
/// mouse moving. The mix is the same composition and audio mix as playback, so gains, fades,
/// mute/solo and ducking are all heard.
final class AudioScrubber: @unchecked Sendable {
    /// How long each scrub position keeps sounding if the mouse stops.
    static let snippet = 0.08
    static let rate = 32000.0
    /// Longer edits aren't held in memory; scrubbing falls back to reading from the media.
    static let maxSeconds = 45.0 * 60

    private struct BufferState: Sendable {
        var samples: [Int16] = []     // interleaved stereo
        var readFrame = 0
        var remaining = 0
        var fadeIn = 0
    }

    private let engine = AVAudioEngine()
    private let source: AVAudioSourceNode
    private let buffer: OSAllocatedUnfairLock<BufferState>

    private var fingerprint: Int?
    private var renderTask: Task<Void, Never>?
    private(set) var ready = false

    init() {
        let buffer = OSAllocatedUnfairLock(initialState: BufferState())
        self.buffer = buffer
        let format = AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 2)!
        self.source = AVAudioSourceNode(format: format) { _, _, frameCount, list -> OSStatus in
            let bufs = UnsafeMutableAudioBufferListPointer(list)
            guard bufs.count >= 2, let l = bufs[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = bufs[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let nFrames = Int(frameCount)
            let handled = buffer.withLockIfAvailableUnchecked { state -> Bool in
                var pos = state.readFrame, remain = state.remaining, fade = state.fadeIn
                let count = state.samples.count / 2
                state.samples.withUnsafeBufferPointer { s in
                    for i in 0..<nFrames {
                        if remain > 0, pos < count, pos >= 0 {
                            // Ease in after each jump and out at the end, so nothing clicks.
                            var g: Float = 1
                            if fade < 96 { g = Float(fade) / 96; fade += 1 }
                            if remain < 160 { g *= Float(remain) / 160 }
                            l[i] = Float(s[pos * 2]) / 32768 * g
                            r[i] = Float(s[pos * 2 + 1]) / 32768 * g
                            pos += 1
                            remain -= 1
                        } else {
                            l[i] = 0
                            r[i] = 0
                        }
                    }
                }
                state.readFrame = pos
                state.remaining = remain
                state.fadeIn = fade
                return true
            } ?? false
            if !handled {
                for i in 0..<nFrames {
                    l[i] = 0
                    r[i] = 0
                }
            }
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
    }

    deinit {
        renderTask?.cancel()
        buffer.withLock { $0.remaining = 0 }
        engine.stop()
    }

    /// Starts the audio output ahead of time, so the first scrub isn't delayed.
    func warmUp() {
        guard !engine.isRunning else { return }
        try? engine.start()
    }

    func shutDown() {
        buffer.withLock { $0.remaining = 0 }
        engine.pause()
    }

    private func replaceSamples(_ rendered: [Int16]) {
        let old = buffer.withLock { state -> [Int16] in
            let prev = state.samples
            state.samples = rendered
            return prev
        }
        _ = old
    }

    /// Renders the mix into memory when the edit's audio has changed since last time.
    @MainActor
    func prepare(project: Project, media: MediaStore) {
        var h = Hasher()
        h.combine(project.audioTracks)
        for c in project.clips where c.kind == .audio { h.combine(c) }
        for a in project.assets where a.kind != .image { h.combine(a.id); h.combine(media.runtimes[a.id] != nil); h.combine(media.runtimes[a.id]?.reversedAudio != nil) }
        let print = h.finalize()
        guard print != fingerprint else { return }
        fingerprint = print
        guard project.duration > 0, project.duration < Self.maxSeconds,
              let built = CompositionBuilder.build(project: project, media: media, renderSize: CGSize(width: 16, height: 16),
                                                   includeVideo: false, includeAudio: true), built.hasAudio else {
            let old = buffer.withLock { state -> [Int16] in
                let prev = state.samples
                state.samples = []
                state.remaining = 0
                return prev
            }
            _ = old
            ready = false
            return
        }
        renderTask?.cancel()
        let compBox = UnsafeSendable(built.composition)
        let mixBox = UnsafeSendable(built.audioMix)
        renderTask = Task { @MainActor [weak self] in
            let rendered = await Task.detached(priority: .utility) {
                Self.renderAll(compBox.value, mix: mixBox.value)
            }.value
            guard let rendered, !Task.isCancelled, let self else { return }
            self.replaceSamples(rendered)
            self.ready = true
        }
    }

    /// Plays from a time on the timeline. Each call restarts the short burst from the new place.
    func play(at time: Double) {
        let frame = Int(max(0, time) * Self.rate)
        buffer.withLock { state in
            state.readFrame = frame
            state.remaining = Int(Self.snippet * Self.rate)
            state.fadeIn = 0
        }
    }

    private static func renderAll(_ asset: AVAsset, mix: AVAudioMix?) -> [Int16]? {
        let tracks = asset.tracks(withMediaType: .audio)
        guard !tracks.isEmpty, let reader = try? AVAssetReader(asset: asset) else { return nil }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        output.audioMix = mix
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        var out: [Int16] = []
        out.reserveCapacity(Int(asset.duration.seconds * rate * 2) + 4096)
        while let sample = output.copyNextSampleBuffer() {
            if Task.isCancelled { reader.cancelReading(); return nil }
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let n = length / 2
            let start = out.count
            out.append(contentsOf: repeatElement(0, count: n))
            out.withUnsafeMutableBytes { raw in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n * 2, destination: raw.baseAddress! + start * 2)
            }
        }
        return out
    }

    /// The mix at a time, for checking: peak level over a short stretch, 0...1.
    func peak(at time: Double, seconds: Double = 0.05) -> Float {
        buffer.withLock { state in
            let a = Int(time * Self.rate) * 2, b = min(state.samples.count, a + Int(seconds * Self.rate) * 2)
            guard a >= 0, a < b else { return 0 }
            var m: Int16 = 0
            for i in a..<b { m = max(m, abs(state.samples[i] == .min ? .max : state.samples[i])) }
            return Float(m) / 32768
        }
    }
}
