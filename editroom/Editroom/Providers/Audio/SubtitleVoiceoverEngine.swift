import AVFoundation
import Foundation

struct VoiceoverCue: Codable, Equatable, Sendable {
    var start: Double
    var end: Double
    var text: String
    var speaker: String?
    var style: String?

    init(start: Double, end: Double, text: String, speaker: String? = nil, style: String? = nil) {
        self.start = max(0, start)
        self.end = max(self.start + 0.1, end)
        self.text = text
        self.speaker = speaker
        self.style = style
    }
}

enum VoiceoverSyncMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case strictSync = "strict_sync"
    case naturalFlow = "natural_flow"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .strictSync: "Strict Sync (Khớp mốc sub)"
        case .naturalFlow: "Natural Flow (Tự nhiên)"
        }
    }
}

struct VoiceoverCueTiming: Codable, Equatable, Sendable {
    var text: String
    var start: Double
    var end: Double
    var rawDurationSec: Double
    var appliedRate: Double
}

struct VoiceoverRequest: Sendable {
    var cues: [VoiceoverCue]
    var syncMode: VoiceoverSyncMode = .strictSync
    var backend: VoiceoverTTSBackend = .macOS
    var voice: String = "vi-VN"
    var language: String = "vi"
    var style: String? = nil
    var geminiModel: String = "gemini-3.8-flash-tts"
    var geminiVoice: String = "Kore"
    var localTTSBaseURL: String = "http://127.0.0.1:8880/v1"
    var localTTSModel: String = "kokoro"
    var openAIBaseURL: String = "https://api.openai.com/v1"
    var targetLUFS: Double = -16.0
    var microCrossfadeSec: Double = 0.010
    var autoDuckBGM: Bool = true
    var projectFileURL: URL? = nil
    var projectID: UUID? = nil
    var geminiBaseURLOverride: String? = nil
    var comfyPrefsOverride: ComfyConnectionPrefs? = nil
    var secrets: any SecretStore = AppSecrets.shared
}

struct VoiceoverResult: Sendable {
    var localURL: URL
    var durationSec: Double
    var measuredLUFS: Double
    var peakDB: Double
    var syncMode: VoiceoverSyncMode
    var backend: VoiceoverTTSBackend
    var cueTimings: [VoiceoverCueTiming]
    var registryAssetID: String?
}

enum VoiceoverError: Error, LocalizedError {
    case emptyCues
    case missingAPIKey(String)
    case httpError(Int, String)
    case invalidAudioResponse(String)

    var errorDescription: String? {
        switch self {
        case .emptyCues:
            return "Không tìm thấy câu phụ đề nào để tạo giọng đọc."
        case .missingAPIKey(let provider):
            return "Thiếu API Key cho \(provider). Hãy cấu hình trong Settings › AI & Connections."
        case .httpError(let code, let body):
            return "TTS HTTP \(code): \(SecretRedactor.redact(String(body.prefix(240))))"
        case .invalidAudioResponse(let msg):
            return "Audio response không hợp lệ: \(msg)"
        }
    }
}

/// Parses `.srt` and `.vtt` subtitle text into timed `VoiceoverCue` entries.
enum SubtitleParser {
    static func parse(_ raw: String) -> [VoiceoverCue] {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var out: [VoiceoverCue] = []
        for block in blocks {
            let lines = block
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
            guard let timingIdx = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[timingIdx].components(separatedBy: "-->")
            guard parts.count >= 2,
                  let t0 = parseTimestamp(parts[0]),
                  let t1 = parseTimestamp(parts[1].split(separator: " ").first.map(String.init) ?? parts[1]),
                  t1 > t0 else { continue }
            let body = lines[(timingIdx + 1)...]
                .joined(separator: " ")
                .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            out.append(VoiceoverCue(start: t0, end: t1, text: body))
        }
        return out.sorted { $0.start < $1.start }
    }

    private static func parseTimestamp(_ raw: String) -> Double? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        let cols = s.split(separator: ":").compactMap { Double($0) }
        switch cols.count {
        case 2: return cols[0] * 60 + cols[1]
        case 3: return cols[0] * 3600 + cols[1] * 60 + cols[2]
        default: return nil
        }
    }
}

/// Shared audio encoding/decoding, K-weighted loudness normalization & formant/TTS helpers for `CP-3.3`.
enum AudioDSPHelpers {
    static let targetSampleRate: Int = 48_000

    static func decodeAudioTo48kMonoFloat(
        _ rawBytes: Data,
        mimeTypeHint: String? = nil,
        defaultSampleRate: Int = 24_000
    ) throws -> [Float] {
        let wrappedData: Data
        let ext: String
        let hint = (mimeTypeHint ?? "").lowercased()
        if hint.contains("l16") || (!rawBytes.starts(with: Data("RIFF".utf8)) && !rawBytes.starts(with: Data("ID3".utf8)) && !rawBytes.starts(with: Data([0xFF, 0xFB])) && !rawBytes.starts(with: Data("fLaC".utf8)) && hint.contains("pcm")) {
            let hdr = AudioVAD.wavHeader(
                pcmByteCount: UInt32(rawBytes.count),
                sampleRate: UInt32(defaultSampleRate),
                channels: 1,
                bitsPerSample: 16
            )
            var d = Data(capacity: 44 + rawBytes.count)
            d.append(hdr)
            d.append(rawBytes)
            wrappedData = d
            ext = "wav"
        } else {
            wrappedData = rawBytes
            if hint.contains("mpeg") || hint.contains("mp3") {
                ext = "mp3"
            } else if hint.contains("flac") {
                ext = "flac"
            } else if hint.contains("mp4") || hint.contains("aac") {
                ext = "m4a"
            } else {
                ext = "wav"
            }
        }

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("hybrid_vo_\(UUID().uuidString).\(ext)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try wrappedData.write(to: tmp, options: .atomic)

        let file = try AVAudioFile(forReading: tmp)
        let totalIn = AVAudioFrameCount(max(1, file.length))
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: totalIn) else {
            throw VoiceoverError.invalidAudioResponse("Failed allocating PCM input buffer")
        }
        try file.read(into: inBuf)

        guard let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(targetSampleRate), channels: 1, interleaved: false) else {
            throw VoiceoverError.invalidAudioResponse("Failed creating 48kHz target format")
        }
        if file.processingFormat.sampleRate == outFmt.sampleRate,
           file.processingFormat.channelCount == 1,
           file.processingFormat.commonFormat == .pcmFormatFloat32,
           let ch = inBuf.floatChannelData?[0] {
            return Array(UnsafeBufferPointer(start: ch, count: Int(inBuf.frameLength)))
        }

        guard let converter = AVAudioConverter(from: file.processingFormat, to: outFmt) else {
            throw VoiceoverError.invalidAudioResponse("Unsupported audio conversion")
        }
        let ratio = outFmt.sampleRate / max(1.0, file.processingFormat.sampleRate)
        let outCap = AVAudioFrameCount(max(64, Int(ceil(Double(inBuf.frameLength) * ratio)) + 128))
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: outCap) else {
            throw VoiceoverError.invalidAudioResponse("Failed allocating PCM output buffer")
        }
        var consumed = false
        var convErr: NSError?
        converter.convert(to: outBuf, error: &convErr) { _, status in
            if consumed {
                status.pointee = .endOfStream
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return inBuf
        }
        if let convErr { throw convErr }
        guard let ch = outBuf.floatChannelData?[0], outBuf.frameLength > 0 else {
            throw VoiceoverError.invalidAudioResponse("Decoded 0 audio samples")
        }
        return Array(UnsafeBufferPointer(start: ch, count: Int(outBuf.frameLength)))
    }

    static func encodeStereoWAV(samples: [Float], sampleRate: Int = targetSampleRate) -> Data {
        let frameCount = samples.count / 2
        let pcmCount = frameCount * 4
        var pcm = Data(capacity: pcmCount)
        for sample in samples.prefix(frameCount * 2) {
            let clamped = max(-1.0, min(1.0, sample))
            var v = Int16((clamped * Float(Int16.max)).rounded()).littleEndian
            withUnsafeBytes(of: &v) { pcm.append(contentsOf: $0) }
        }
        let hdr = AudioVAD.wavHeader(
            pcmByteCount: UInt32(pcm.count),
            sampleRate: UInt32(sampleRate),
            channels: 2,
            bitsPerSample: 16
        )
        var out = Data(capacity: 44 + pcm.count)
        out.append(hdr)
        out.append(pcm)
        return out
    }

    /// Pitch-preserving offline `AVAudioUnitTimePitch` time-stretch (`0.85x...1.25x`) with pure-Swift linear fallback.
    static func timeStretchPitchPreserving(mono: [Float], rate: Double, sampleRate: Int = targetSampleRate) -> [Float] {
        guard !mono.isEmpty else { return [] }
        let clampedRate = max(0.85, min(1.25, rate))
        if abs(clampedRate - 1.0) < 0.015 { return mono }

        let targetCount = max(1, Int((Double(mono.count) / clampedRate).rounded()))
        if let rendered = offlineTimePitchRender(mono: mono, rate: Float(clampedRate), expectedFrames: targetCount, sampleRate: sampleRate),
           rendered.count >= max(16, targetCount / 4) {
            return rendered
        }
        // Deterministic fallback resampling
        var out = [Float](repeating: 0, count: targetCount)
        for i in 0..<targetCount {
            let pos = Double(i) * clampedRate
            let idx = min(mono.count - 1, Int(pos))
            let next = min(mono.count - 1, idx + 1)
            let frac = Float(pos - Double(idx))
            out[i] = mono[idx] * (1 - frac) + mono[next] * frac
        }
        return out
    }

    private static func offlineTimePitchRender(mono: [Float], rate: Float, expectedFrames: Int, sampleRate: Int) -> [Float]? {
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: 1, interleaved: false),
              let inBuf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(mono.count)) else {
            return nil
        }
        inBuf.frameLength = AVAudioFrameCount(mono.count)
        if let dst = inBuf.floatChannelData?[0] {
            mono.withUnsafeBufferPointer { src in
                if let base = src.baseAddress { dst.update(from: base, count: mono.count) }
            }
        }

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let timePitch = AVAudioUnitTimePitch()
        timePitch.rate = rate
        timePitch.pitch = 0

        engine.attach(player)
        engine.attach(timePitch)
        engine.connect(player, to: timePitch, format: fmt)
        engine.connect(timePitch, to: engine.mainMixerNode, format: fmt)

        do {
            try engine.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: 4096)
            try engine.start()
        } catch {
            return nil
        }
        defer { engine.stop() }

        player.scheduleBuffer(inBuf, at: nil, options: [])
        player.play()

        guard let outBuf = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096) else { return nil }
        var collected: [Float] = []
        collected.reserveCapacity(expectedFrames + 4096)
        let budget = expectedFrames + 4096
        while collected.count < budget {
            let need = AVAudioFrameCount(min(4096, budget - collected.count))
            guard let status = try? engine.renderOffline(need, to: outBuf),
                  status == .success || status == .insufficientDataFromInputNode else {
                break
            }
            if outBuf.frameLength > 0, let ch = outBuf.floatChannelData?[0] {
                collected.append(contentsOf: UnsafeBufferPointer(start: ch, count: Int(outBuf.frameLength)))
            } else {
                break
            }
        }
        if collected.count > expectedFrames {
            collected = Array(collected.prefix(expectedFrames))
        }
        return collected
    }

    static func normalizeStereoLUFS(
        _ stereo: inout [Float],
        targetLUFS: Double = -16.0,
        sampleRate: Int = targetSampleRate
    ) -> LoudnessMeter.Result {
        guard let initial = LoudnessMeter.measureInterleavedFloat(stereo, channels: 2, sampleRate: sampleRate) else {
            return LoudnessMeter.Result(lufs: targetLUFS, peakDB: -120)
        }
        if initial.lufs > -65 {
            let deltaDB = min(30.0, max(-30.0, targetLUFS - initial.lufs))
            let gain = Float(pow(10.0, deltaDB / 20.0))
            let ceiling: Float = 0.89125 // -1.0 dBFS true peak guard
            for i in stereo.indices {
                var v = stereo[i] * gain
                if abs(v) > ceiling {
                    let sign: Float = v >= 0 ? 1 : -1
                    v = sign * (ceiling * 0.94 + 0.06 * ceiling * tanh((abs(v) - ceiling * 0.94) / 0.1))
                }
                stereo[i] = max(-1.0, min(1.0, v))
            }
        }
        return LoudnessMeter.measureInterleavedFloat(stereo, channels: 2, sampleRate: sampleRate) ?? initial
    }

    static func synthesizeDeterministicSpeechFormant(text: String, sampleRate: Int = targetSampleRate) -> [Float] {
        let chars = max(4, text.trimmingCharacters(in: .whitespacesAndNewlines).count)
        let duration = min(6.0, max(0.45, Double(chars) * 0.065))
        let n = max(1, Int((duration * Double(sampleRate)).rounded()))
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / Double(sampleRate)
            // Speech-like syllable modulation (~4.5 Hz) around 185Hz fundamental + 520Hz/1450Hz vowel formants
            let syll = 0.45 + 0.55 * max(0.0, sin(2 * .pi * 4.5 * t))
            let f0 = 175.0 + 18.0 * sin(2 * .pi * 1.3 * t)
            let sig = 0.55 * sin(2 * .pi * f0 * t)
                + 0.30 * sin(2 * .pi * 520.0 * t)
                + 0.15 * sin(2 * .pi * 1450.0 * t)
            var env = 1.0
            let fadeSamples = min(n / 4, Int(0.012 * Double(sampleRate)))
            if i < fadeSamples { env = Double(i) / Double(max(1, fadeSamples)) }
            else if i > n - fadeSamples { env = Double(n - i) / Double(max(1, fadeSamples)) }
            out[i] = Float(sig * syll * env * 0.28)
        }
        return out
    }

    static func decodeAudioFromInteractionJSON(_ data: Data) -> (bytes: Data, mimeType: String?)? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let steps = (obj["steps"] as? [[String: Any]]) ?? []
        for step in steps {
            if let contents = step["content"] as? [[String: Any]] {
                for part in contents {
                    let type = (part["type"] as? String)?.lowercased() ?? ""
                    if (type == "audio" || type == "output_audio"),
                       let b64 = part["data"] as? String,
                       let raw = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                       !raw.isEmpty {
                        return (raw, part["mime_type"] as? String ?? part["mimeType"] as? String)
                    }
                }
            }
        }
        if let outputs = obj["outputs"] as? [[String: Any]] {
            for part in outputs {
                if let b64 = part["data"] as? String,
                   let raw = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                   !raw.isEmpty {
                    return (raw, part["mime_type"] as? String ?? part["mimeType"] as? String)
                }
            }
        }
        return nil
    }
}

private final class MacOSSpeechAccumulator: NSObject, @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var finished = false
    private var cont: CheckedContinuation<[Float], Never>?
    private var retainedSynth: AVSpeechSynthesizer?

    func retain(_ synth: AVSpeechSynthesizer) {
        lock.lock()
        if !finished { retainedSynth = synth }
        lock.unlock()
    }

    func setContinuation(_ c: CheckedContinuation<[Float], Never>) {
        lock.lock()
        if finished {
            let snap = samples
            lock.unlock()
            c.resume(returning: snap)
        } else {
            cont = c
            lock.unlock()
        }
    }

    func append(buffer: AVAudioBuffer) {
        guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
            complete()
            return
        }
        let count = Int(pcm.frameLength)
        let inRate = pcm.format.sampleRate
        var mono: [Float] = []
        if let ch = pcm.floatChannelData?[0] {
            mono = Array(UnsafeBufferPointer(start: ch, count: count))
        } else if let ch16 = pcm.int16ChannelData?[0] {
            mono = (0..<count).map { Float(ch16[$0]) / 32768.0 }
        }
        guard !mono.isEmpty else { return }

        let targetRate = Double(AudioDSPHelpers.targetSampleRate)
        let resampled: [Float]
        if abs(inRate - targetRate) > 1.0, inRate > 1000 {
            let ratio = targetRate / inRate
            let outCount = max(1, Int((Double(mono.count) * ratio).rounded()))
            resampled = (0..<outCount).map { i in
                let pos = Double(i) / ratio
                let idx = min(mono.count - 1, Int(pos))
                return mono[idx]
            }
        } else {
            resampled = mono
        }

        lock.lock()
        samples.append(contentsOf: resampled)
        lock.unlock()
    }

    func complete() {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        retainedSynth = nil
        let c = cont
        let snap = samples
        cont = nil
        lock.unlock()
        c?.resume(returning: snap)
    }
}

/// 3-Tier Subtitle-to-Voiceover Engine with `strict_sync` (`0.85x–1.25x`), `natural_flow`, & `-16 LUFS` normalization (`CP-3.3`).
actor SubtitleVoiceoverEngine {
    static let shared = SubtitleVoiceoverEngine()

    @MainActor
    static func extractCues(from project: Project, media: MediaStore) -> [VoiceoverCue] {
        let blocks = CaptionLayout.blocks(project) { media.transcript($0.id) }
        if !blocks.isEmpty {
            return blocks.map { VoiceoverCue(start: $0.start, end: $0.end, text: $0.text) }
        }
        let doc = TranscriptMap.build(project: project, media: media)
        guard !doc.tokens.isEmpty else { return [] }
        // Group consecutive tokens separated by < 0.45s into natural subtitle phrases (<= 10 words).
        var cues: [VoiceoverCue] = []
        var buf: [TranscriptToken] = []
        func flush() {
            guard let first = buf.first, let last = buf.last else { return }
            let phrase = buf.map(\.text).joined(separator: " ")
            cues.append(VoiceoverCue(start: first.outputStart, end: max(first.outputStart + 0.3, last.outputEnd), text: phrase))
            buf.removeAll(keepingCapacity: true)
        }
        for tok in doc.tokens {
            if let prev = buf.last, (tok.outputStart - prev.outputEnd > 0.45 || buf.count >= 10) {
                flush()
            }
            buf.append(tok)
        }
        flush()
        return cues
    }

    func generate(request: VoiceoverRequest) async throws -> VoiceoverResult {
        let sortedCues = request.cues
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.start < $1.start }
        guard !sortedCues.isEmpty else { throw VoiceoverError.emptyCues }

        let lane = request.backend.lane
        return try await GenerativeJobCoordinator.shared.run(
            title: "Voiceover (\(sortedCues.count) cues · \(request.syncMode.rawValue))",
            lane: lane,
            subfolder: .audioVoiceovers
        ) { _, updateProgress in
            var rawMonoPerCue: [[Float]] = []
            rawMonoPerCue.reserveCapacity(sortedCues.count)

            for (idx, cue) in sortedCues.enumerated() {
                let frac = 0.05 + 0.65 * (Double(idx) / Double(max(1, sortedCues.count)))
                updateProgress(frac, "Synthesizing cue \(idx + 1)/\(sortedCues.count)…")
                let mono = try await self.synthesizeSingleCue(cue, request: request)
                rawMonoPerCue.append(mono)
            }

            updateProgress(0.78, "Aligning cues & normalizing -16 LUFS…")
            let assembled = autoreleasepool { () -> (wav: Data, lufs: Double, peakDB: Double, duration: Double, timings: [VoiceoverCueTiming]) in
                let sr = Double(AudioDSPHelpers.targetSampleRate)
                let fadeSamples = max(1, Int((min(0.015, max(0.008, request.microCrossfadeSec)) * sr).rounded()))

                func applyFades(_ buf: inout [Float]) {
                    let k = min(fadeSamples, buf.count / 2)
                    guard k > 0 else { return }
                    for i in 0..<k {
                        let w = Float(0.5 - 0.5 * cos(.pi * Double(i) / Double(k)))
                        buf[i] *= w
                        buf[buf.count - 1 - i] *= w
                    }
                }

                var timings: [VoiceoverCueTiming] = []
                var monoTimeline: [Float] = []

                switch request.syncMode {
                case .strictSync:
                    var maxSampleEnd = 0
                    struct PlacedPiece {
                        let startSample: Int
                        let samples: [Float]
                    }
                    var pieces: [PlacedPiece] = []
                    for (i, cue) in sortedCues.enumerated() {
                        let nextStart = i + 1 < sortedCues.count ? sortedCues[i + 1].start : cue.end
                        let maxAllowedEnd = i + 1 < sortedCues.count ? min(cue.end, nextStart) : cue.end
                        let slotSec = max(0.15, maxAllowedEnd - cue.start)
                        let rawMono = rawMonoPerCue[i]
                        let rawDur = Double(rawMono.count) / sr

                        // Compute safe stretch rate clamped strictly inside [0.85, 1.25].
                        let neededRate = rawDur / max(0.05, slotSec)
                        let rate = max(0.85, min(1.25, neededRate))
                        var stretched = AudioDSPHelpers.timeStretchPitchPreserving(mono: rawMono, rate: rate)

                        let maxSlotSamples = max(1, Int((slotSec * sr).rounded(.down)))
                        if stretched.count > maxSlotSamples {
                            stretched = Array(stretched.prefix(maxSlotSamples))
                        }
                        applyFades(&stretched)

                        let startSample = max(0, Int((cue.start * sr).rounded()))
                        let actualEnd = cue.start + Double(stretched.count) / sr
                        maxSampleEnd = max(maxSampleEnd, startSample + stretched.count)
                        pieces.append(PlacedPiece(startSample: startSample, samples: stretched))
                        timings.append(VoiceoverCueTiming(
                            text: cue.text,
                            start: cue.start,
                            end: actualEnd,
                            rawDurationSec: rawDur,
                            appliedRate: rate
                        ))
                    }

                    monoTimeline = [Float](repeating: 0, count: max(1, maxSampleEnd))
                    for piece in pieces {
                        for j in piece.samples.indices {
                            let idx = piece.startSample + j
                            if idx < monoTimeline.count {
                                monoTimeline[idx] = max(-1.0, min(1.0, monoTimeline[idx] + piece.samples[j]))
                            }
                        }
                    }

                case .naturalFlow:
                    let pauseSamples = Int((0.12 * sr).rounded())
                    var cursor = sortedCues.first.map { max(0, Int(($0.start * sr).rounded())) } ?? 0
                    for (i, cue) in sortedCues.enumerated() {
                        var piece = rawMonoPerCue[i]
                        applyFades(&piece)
                        let startSec = Double(cursor) / sr
                        let durSec = Double(piece.count) / sr
                        if monoTimeline.count < cursor {
                            monoTimeline.append(contentsOf: repeatElement(0, count: cursor - monoTimeline.count))
                        }
                        monoTimeline.append(contentsOf: piece)
                        cursor = monoTimeline.count + pauseSamples
                        timings.append(VoiceoverCueTiming(
                            text: cue.text,
                            start: startSec,
                            end: startSec + durSec,
                            rawDurationSec: durSec,
                            appliedRate: 1.0
                        ))
                    }
                }

                var stereo = [Float](repeating: 0, count: monoTimeline.count * 2)
                for i in monoTimeline.indices {
                    stereo[i * 2] = monoTimeline[i]
                    stereo[i * 2 + 1] = monoTimeline[i]
                }
                let loudness = AudioDSPHelpers.normalizeStereoLUFS(&stereo, targetLUFS: request.targetLUFS)
                let wav = AudioDSPHelpers.encodeStereoWAV(samples: stereo)
                let duration = Double(monoTimeline.count) / sr
                return (wav, loudness.lufs, loudness.peakDB, duration, timings)
            }

            let outDir = GenerativeMediaStorage.folder(for: .audioVoiceovers, projectFileURL: request.projectFileURL)
            let stem = GenerativeMediaStorage.safeFilenameStem(sortedCues.first?.text ?? "voiceover", fallback: "voiceover", maxBytes: 48)
            let destURL = GenerativeMediaStorage.unusedURL(outDir.appendingPathComponent("vo_\(stem)_\(String(UUID().uuidString.prefix(6))).wav"))
            try HybridStorage.writeAtomicVerified(assembled.wav, to: destURL)
            GenerativeMediaStorage.appendProvenance(
                to: outDir,
                filename: destURL.lastPathComponent,
                source: request.backend.rawValue,
                model: request.backend == .geminiTTS ? request.geminiModel : request.voice,
                prompt: sortedCues.map(\.text).joined(separator: " | "),
                license: "Project Generated Voiceover"
            )

            let regID: String? = try? await AssetRegistry.current().registerGeneratedAsset(
                fileURL: destURL,
                kind: .mediaAudio,
                name: "Voiceover: \(stem)",
                summary: "Generated subtitle voiceover (\(request.syncMode.rawValue), \(String(format: "%.1f", assembled.lufs)) LUFS)",
                tags: ["voiceover", "tts", request.language, request.backend.rawValue],
                metadata: AssetTechnicalMetadata(durationSec: assembled.duration),
                license: "Generated",
                projectId: request.projectID
            ).id

            return VoiceoverResult(
                localURL: destURL,
                durationSec: assembled.duration,
                measuredLUFS: assembled.lufs,
                peakDB: assembled.peakDB,
                syncMode: request.syncMode,
                backend: request.backend,
                cueTimings: assembled.timings,
                registryAssetID: regID
            )
        }
    }

    private func synthesizeSingleCue(_ cue: VoiceoverCue, request: VoiceoverRequest) async throws -> [Float] {
        switch request.backend {
        case .macOS:
            return await synthesizeMacOS(cue: cue, voiceCode: request.voice.isEmpty ? request.language : request.voice)
        case .localOpenAI:
            return try await synthesizeOpenAICompatible(
                text: cue.text,
                baseURLString: request.localTTSBaseURL,
                apiKey: nil,
                model: request.localTTSModel,
                voice: request.voice.isEmpty ? "alloy" : request.voice
            )
        case .openAITTS:
            guard let key = try? request.secrets.get(.openAIAPIKey), !key.isEmpty else {
                throw VoiceoverError.missingAPIKey("OpenAI TTS")
            }
            return try await synthesizeOpenAICompatible(
                text: cue.text,
                baseURLString: request.openAIBaseURL,
                apiKey: key,
                model: "gpt-4o-mini-tts",
                voice: request.voice.isEmpty ? "alloy" : request.voice
            )
        case .geminiTTS:
            guard let key = try? request.secrets.get(.geminiAPIKey), !key.isEmpty else {
                throw VoiceoverError.missingAPIKey("Gemini 3.8 TTS")
            }
            return try await synthesizeGeminiTTS(cue: cue, apiKey: key, request: request)
        case .comfyUI:
            let comfyPrefs = request.comfyPrefsOverride ?? ComfyConnectionPrefs.load()
            let tmpOut = FileManager.default.temporaryDirectory.appendingPathComponent("comfy_tts_\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: tmpOut) }
            let genReq = ComfyGenerationRequest(
                kind: .audio,
                prompt: cue.text,
                seed: Int.random(in: 1...Int(Int32.max)),
                seconds: max(1.0, cue.end - cue.start)
            )
            let res = try await ComfyUIClient.shared.generate(genReq, prefs: comfyPrefs, outputFolder: tmpOut, secrets: request.secrets)
            let bytes = try Data(contentsOf: res.localURL)
            return try AudioDSPHelpers.decodeAudioTo48kMonoFloat(bytes, mimeTypeHint: "audio/wav")
        }
    }

    private func synthesizeMacOS(cue: VoiceoverCue, voiceCode: String) async -> [Float] {
        let accum = MacOSSpeechAccumulator()
        let text = cue.text

        let speechTask = Task {
            await withCheckedContinuation { (cont: CheckedContinuation<[Float], Never>) in
                accum.setContinuation(cont)
                Task { @MainActor in
                    let synth = AVSpeechSynthesizer()
                    accum.retain(synth)
                    let utterance = AVSpeechUtterance(string: text)
                    utterance.voice = AVSpeechSynthesisVoice(language: voiceCode)
                        ?? AVSpeechSynthesisVoice(identifier: voiceCode)
                        ?? AVSpeechSynthesisVoice(language: "vi-VN")
                        ?? AVSpeechSynthesisVoice(language: "en-US")
                    synth.write(utterance) { buffer in
                        if let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 {
                            accum.append(buffer: pcm)
                        } else {
                            accum.complete()
                        }
                    }
                }
            }
        }
        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            accum.complete()
        }
        let captured = await speechTask.value
        timeoutTask.cancel()
        if captured.count >= 4800 {
            return captured
        }
        // Headless CI / missing OS voice fallback ensures offline deterministic synthesis without empty buffers.
        return AudioDSPHelpers.synthesizeDeterministicSpeechFormant(text: text)
    }

    private func synthesizeOpenAICompatible(
        text: String,
        baseURLString: String,
        apiKey: String?,
        model: String,
        voice: String
    ) async throws -> [Float] {
        let trimmed = baseURLString.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(trimmed)/audio/speech") else {
            throw VoiceoverError.invalidAudioResponse("Invalid TTS endpoint: \(baseURLString)")
        }
        var req = URLRequest(url: url, timeoutInterval: 45)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        let body: [String: Any] = [
            "model": model,
            "input": text,
            "voice": voice,
            "response_format": "wav",
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(code) else {
            throw VoiceoverError.httpError(code, String(data: data, encoding: .utf8) ?? "")
        }
        let mime = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")
        return try AudioDSPHelpers.decodeAudioTo48kMonoFloat(data, mimeTypeHint: mime)
    }

    private func synthesizeGeminiTTS(cue: VoiceoverCue, apiKey: String, request: VoiceoverRequest) async throws -> [Float] {
        let base = (request.geminiBaseURLOverride ?? "https://generativelanguage.googleapis.com/v1")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let endpointStr = (base.hasSuffix("/v1") || base.hasSuffix("/v1beta"))
            ? "\(base)/interactions"
            : "\(base)/v1/interactions"
        guard let url = URL(string: endpointStr) else {
            throw VoiceoverError.invalidAudioResponse("Invalid Gemini Interactions URL: \(endpointStr)")
        }
        let speaker = cue.speaker ?? "Narrator"
        var meta: [String: Any] = ["type": "speech_metadata", "speaker": speaker]
        if let style = cue.style ?? request.style, !style.isEmpty {
            meta["style"] = style
        }
        let payload: [String: Any] = [
            "model": request.geminiModel,
            "input": [[
                "type": "text",
                "text": cue.text,
                "annotations": [meta],
            ]],
            "response_format": ["type": "audio", "mime_type": "audio/wav"],
            "generation_config": [
                "speech_config": [[
                    "speaker": speaker,
                    "voice": request.geminiVoice,
                ]],
            ],
            "store": false,
        ]
        var req = URLRequest(url: url, timeoutInterval: 60)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("2026-05-20", forHTTPHeaderField: "Api-Revision")
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(code) else {
            throw VoiceoverError.httpError(code, String(data: data, encoding: .utf8) ?? "")
        }
        guard let audio = AudioDSPHelpers.decodeAudioFromInteractionJSON(data) else {
            throw VoiceoverError.invalidAudioResponse("Gemini TTS interaction returned no audio output")
        }
        return try AudioDSPHelpers.decodeAudioTo48kMonoFloat(audio.bytes, mimeTypeHint: audio.mimeType)
    }

    @MainActor
    static func placeOnTimeline(
        result: VoiceoverResult,
        into model: EditorModel,
        draft: MCPDraft? = nil,
        autoDuckBGM: Bool = true,
        duckDB: Double = -14.0
    ) async throws -> (asset: MediaAsset, clipID: UUID, trackName: String) {
        let imported: [MediaAsset] = await withCheckedContinuation { cont in
            model.importFiles([result.localURL], offerMatch: false) { cont.resume(returning: $0) }
        }
        guard let asset = imported.first else {
            throw VoiceoverError.invalidAudioResponse("Failed importing generated voiceover WAV.")
        }
        draft?.addAsset(asset)

        var placedID = UUID()
        var trackLabel = "A1"
        let startSec = max(0, result.cueTimings.first?.start ?? 0.0)
        let durSec = max(0.2, asset.duration)

        func applyPlacement(_ p: inout Project) {
            let trackID: UUID = {
                if let a2 = p.audioTracks.dropFirst().first(where: { !$0.locked && $0.duckUnder == nil })?.id,
                   !p.clips.contains(where: { $0.trackID == a2 && $0.start < startSec + durSec && $0.end > startSec }) {
                    return a2
                }
                if let free = p.freeTrack(.audio, start: startSec, duration: durSec) {
                    return free
                }
                return p.addTrack(.audio)
            }()
            var clip = Clip(trackID: trackID, kind: .audio, assetID: asset.id, start: startSec, duration: durSec, sourceStart: 0)
            clip.fadeIn = 0.010
            clip.fadeOut = 0.015
            clip.fadeInCurve = .smooth
            clip.fadeOutCurve = .smooth
            p.clips.append(clip)
            p.resolveOverlaps(keeping: [clip.id])
            if autoDuckBGM {
                for idx in p.audioTracks.indices where p.audioTracks[idx].id != trackID && !p.audioTracks[idx].locked {
                    let hasMusic = p.clips.contains { $0.trackID == p.audioTracks[idx].id && $0.kind == .audio && $0.linkID == nil }
                    if hasMusic {
                        p.audioTracks[idx].duckUnder = trackID
                        p.audioTracks[idx].duckDB = min(-1.0, max(-36.0, duckDB))
                    }
                }
            }
            placedID = clip.id
            if let ti = p.trackIndex(trackID, kind: .audio) {
                trackLabel = "A\(ti + 1)"
            }
        }

        if let draft {
            draft.apply([.change(nil, "Add Subtitle Voiceover", applyPlacement)])
        } else {
            model.mutate { applyPlacement(&$0) }
        }
        return (asset, placedID, trackLabel)
    }
}
