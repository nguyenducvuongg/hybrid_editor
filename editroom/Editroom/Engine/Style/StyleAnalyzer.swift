import Accelerate
import AVFoundation
import CoreImage
import CoreVideo
import Darwin
import Foundation
import Metal
import Vision

struct StyleAnalysisOptions: Sendable {
    var name: String? = nil
    var useVLM: Bool = false
    var maxFPSForLongVideos: Double = 8.0
}

struct StyleAnalysisOutput: Sendable, Equatable {
    let profile: StyleProfile
    let cutTimestampsSec: [Double]
    let bundleDir: URL
    let manifest: AssetManifest
    let styleMarkdown: String
    let peakRSSMB: Double
    let elapsedSec: Double
    let usedMetalGPU: Bool
}

enum StyleAnalyzerError: LocalizedError, Sendable {
    case fileNotFound(String)
    case noVideoTrack(String)
    case readerFailed(String)

    var errorDescription: String? {
        switch self {
        case .fileNotFound(let p): return "Reference video not found: \(p)"
        case .noVideoTrack(let p): return "No video track found in reference file: \(p)"
        case .readerFailed(let msg): return "AVAssetReader failed: \(msg)"
        }
    }
}

/// Apple Silicon M-Series Style Extractor (`specs/012`).
/// Uses NV12 bi-planar decoding + `CVMetalTextureCache` zero-copy Metal compute histograms,
/// `autoreleasepool` frame scoping, `vDSP` audio RMS profiling, Vision OCR/face detection,
/// and HDR-safe Rec.709 `.cube` approximation completely off `@MainActor` (`I6`).
actor StyleAnalyzer {
    static let shared = StyleAnalyzer()

    private struct MetalState {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let nv12Pipeline: MTLComputePipelineState
        let textureCache: CVMetalTextureCache
        let binBuffer: MTLBuffer
    }

    private var cachedMetal: MetalState?
    private var initializedMetal = false

    private static let snapshotContext: CIContext = {
        let opts: [CIContextOption: Any] = [.cacheIntermediates: false]
        if let dev = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: dev, options: opts)
        }
        return CIContext(options: opts)
    }()

    static func currentRSSMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let rc: kern_return_t = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &count)
            }
        }
        guard rc == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / (1024.0 * 1024.0)
    }

    func analyze(
        url: URL,
        options: StyleAnalysisOptions = StyleAnalysisOptions(),
        registry: AssetRegistry? = nil
    ) async throws -> StyleAnalysisOutput {
        let startClock = CFAbsoluteTimeGetCurrent()
        let fileURL = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw StyleAnalyzerError.fileNotFound(fileURL.path)
        }

        let targetRegistry: AssetRegistry
        if let registry {
            targetRegistry = registry
        } else {
            targetRegistry = try AssetRegistry.current()
        }

        let asset = AVURLAsset(url: fileURL)
        let loadedDuration = try await asset.load(.duration).seconds
        let duration = loadedDuration.isFinite ? max(0.1, loadedDuration) : 0.1
        guard let vTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw StyleAnalyzerError.noVideoTrack(fileURL.path)
        }
        let naturalSize = try await vTrack.load(.naturalSize)
        let prefTransform = try await vTrack.load(.preferredTransform)
        let nominalFPS = Double(try await vTrack.load(.nominalFrameRate))
        let transformed = naturalSize.applying(prefTransform)
        let srcW = max(1, Int(abs(transformed.width).rounded()))
        let srcH = max(1, Int(abs(transformed.height).rounded()))
        let fps = nominalFPS > 1 ? nominalFPS : 30.0
        let hasAudio = !(try await asset.loadTracks(withMediaType: .audio)).isEmpty

        let aspectRatioLabel = Self.classifyAspectRatio(width: srcW, height: srcH)
        let analysisSize = Self.evenAnalysisSize(srcWidth: srcW, srcHeight: srcH, maxSide: 320)

        var peakRSS = Self.currentRSSMB()
        let videoScan = try scanVideoFrames(
            asset: asset,
            videoTrack: vTrack,
            targetSize: analysisSize,
            duration: duration,
            maxFPSForLongVideos: options.maxFPSForLongVideos,
            peakRSS: &peakRSS
        )

        let cutTimestamps = Self.detectShotCuts(
            timestamps: videoScan.timestamps,
            scores: videoScan.scores,
            duration: duration
        )

        let (hookDuration, hookASL, bodyASL, outroASL) = Self.computeASLs(
            cuts: cutTimestamps,
            duration: duration
        )

        // Audio profiling (`AudioVAD` + `vDSP` RMS + `MediaAnalyzer.music`)
        var silenceThresholdMs = 180
        var targetLUFS = -14.0
        var bgmDuckingDeltaDB = -12.0
        var beatAlignmentRatio = 0.0

        if hasAudio {
            if let vad = try? await AudioVAD.analyze(url: fileURL) {
                if let inferredGapMs = Self.inferSilenceThresholdMs(from: vad.spans, duration: duration) {
                    silenceThresholdMs = inferredGapMs
                }
                if let mixMetrics = try? await Self.analyzeAudioMix(url: fileURL, speechSpans: vad.spans) {
                    targetLUFS = mixMetrics.targetLUFS
                    bgmDuckingDeltaDB = mixMetrics.duckingDeltaDB
                }
            }
            if !cutTimestamps.isEmpty, duration >= 1.5, let music = await MediaAnalyzer.music(fileURL), !music.beats.isEmpty {
                let matched = cutTimestamps.filter { cut in
                    music.beats.contains { abs($0 - cut) <= 0.08 }
                }.count
                beatAlignmentRatio = Double(matched) / Double(cutTimestamps.count)
            }
        }
        peakRSS = max(peakRSS, Self.currentRSSMB())

        let faceFramingRatio = videoScan.faceSamples > 0
            ? Double(videoScan.faceDetectedCount) / Double(videoScan.faceSamples)
            : 0.5

        let styleName = (options.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? options.name!.trimmingCharacters(in: .whitespacesAndNewlines)
            : fileURL.deletingPathExtension().lastPathComponent

        let lutResult = LUTApproximator.approximate(
            from: videoScan.colorSnapshots,
            title: "\(styleName) Look",
            aspectRatio: aspectRatioLabel,
            faceFramingRatio: faceFramingRatio
        )

        let captionsEnabled = videoScan.captionSamples > 0 && videoScan.captionHits > 0
        let captionY = videoScan.captionYPositions.isEmpty
            ? 0.78
            : videoScan.captionYPositions.reduce(0, +) / Double(videoScan.captionYPositions.count)
        let avgWords = videoScan.captionWordCounts.isEmpty
            ? 4
            : max(2, min(8, Int((Double(videoScan.captionWordCounts.reduce(0, +)) / Double(videoScan.captionWordCounts.count)).rounded())))

        let sfxDensity = duration > 0 ? min(20.0, Double(cutTimestamps.count) / (duration / 60.0)) : 4.0

        var semanticRules = [
            "Maintain Hook ASL near \(String(format: "%.2fs", hookASL)) and Body ASL near \(String(format: "%.2fs", bodyASL)).",
            "Keep speaker centered for \(aspectRatioLabel) framing (\(Int((faceFramingRatio * 100).rounded()))% talking coverage).",
        ]
        if options.useVLM {
            semanticRules.append("Preserve visual rhythm aligned with extracted cut cadence and caption placement.")
        }

        let profile = StyleProfile(
            name: styleName,
            sourceMetadata: SourceMetadata(
                referenceFilename: fileURL.lastPathComponent,
                durationSec: (duration * 100).rounded() / 100,
                width: srcW,
                height: srcH,
                fps: (fps * 100).rounded() / 100,
                extractedAt: Date(),
                usedVLM: options.useVLM
            ),
            pacing: PacingProfile(
                hookDurationSec: (hookDuration * 100).rounded() / 100,
                hookASLSec: (hookASL * 100).rounded() / 100,
                bodyASLSec: (bodyASL * 100).rounded() / 100,
                outroASLSec: (outroASL * 100).rounded() / 100,
                beatAlignmentRatio: (beatAlignmentRatio * 100).rounded() / 100,
                punchInZoomRatio: faceFramingRatio >= 0.45 && cutTimestamps.count >= 2 ? 1.10 : 1.0,
                dominantTransitions: []
            ),
            audio: AudioProfile(
                silenceThresholdMs: silenceThresholdMs,
                microCrossfadeMs: 12,
                targetLUFS: (targetLUFS * 10).rounded() / 10,
                bgmDuckingDeltaDB: (bgmDuckingDeltaDB * 10).rounded() / 10,
                sfxDensityPerMinute: (sfxDensity * 10).rounded() / 10
            ),
            color: lutResult.colorProfile,
            captions: CaptionProfile(
                enabled: captionsEnabled,
                normalizedYPosition: (captionY * 100).rounded() / 100,
                maxWordsPerLine: avgWords,
                mode: avgWords <= 4 ? .wordByWordKaraoke : .phrase,
                highlightHexColor: "#FFD43B"
            ),
            brollRules: BRollRules(
                coverageRatio: faceFramingRatio < 0.5 ? 0.55 : 0.30,
                avgInsertDurationSec: max(1.0, min(3.5, bodyASL)),
                semanticGuidelines: semanticRules
            )
        )

        let saved = try StylePackBundle.save(
            profile: profile,
            cubeText: lutResult.cubeText,
            vaultRoot: targetRegistry.vaultRoot
        )
        try await targetRegistry.database.upsertPack(saved.manifest, rootPath: saved.bundleDir.path)

        let elapsed = CFAbsoluteTimeGetCurrent() - startClock
        peakRSS = max(peakRSS, Self.currentRSSMB())

        return StyleAnalysisOutput(
            profile: saved.finalProfile,
            cutTimestampsSec: cutTimestamps,
            bundleDir: saved.bundleDir,
            manifest: saved.manifest,
            styleMarkdown: saved.markdown,
            peakRSSMB: (peakRSS * 10).rounded() / 10,
            elapsedSec: (elapsed * 1000).rounded() / 1000,
            usedMetalGPU: videoScan.usedMetalGPU
        )
    }

    // MARK: - NV12 Zero-Copy Frame Scanner

    private struct VideoScanResult {
        var timestamps: [Double] = []
        var scores: [Double] = []
        var colorSnapshots: [CIImage] = []
        var faceSamples: Int = 0
        var faceDetectedCount: Int = 0
        var captionSamples: Int = 0
        var captionHits: Int = 0
        var captionYPositions: [Double] = []
        var captionWordCounts: [Int] = []
        var usedMetalGPU: Bool = false
    }

    private func ensureMetalState() -> MetalState? {
        if initializedMetal { return cachedMetal }
        initializedMetal = true
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let fn = library.makeFunction(name: "nv12_hsv_histogram"),
              let pipeline = try? device.makeComputePipelineState(function: fn),
              let binBuffer = device.makeBuffer(length: 64 * MemoryLayout<UInt32>.stride, options: .storageModeShared) else {
            return nil
        }
        var cache: CVMetalTextureCache?
        let rc = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        guard rc == kCVReturnSuccess, let cache else { return nil }
        let state = MetalState(device: device, queue: queue, nv12Pipeline: pipeline, textureCache: cache, binBuffer: binBuffer)
        cachedMetal = state
        return state
    }

    private func scanVideoFrames(
        asset: AVURLAsset,
        videoTrack: AVAssetTrack,
        targetSize: (width: Int, height: Int),
        duration: Double,
        maxFPSForLongVideos: Double,
        peakRSS: inout Double
    ) throws -> VideoScanResult {
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: targetSize.width,
            kCVPixelBufferHeightKey as String: targetSize.height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        let output = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw StyleAnalyzerError.readerFailed("Cannot add NV12 video track output.")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw StyleAnalyzerError.readerFailed(reader.error?.localizedDescription ?? "startReading failed.")
        }

        let metal = ensureMetalState()
        let minStep = duration > 15.0 ? (1.0 / max(1.0, maxFPSForLongVideos)) : 0.0
        var lastProcessedTime = -1.0
        var nextSnapshotTime = 0.0
        let snapshotInterval = max(0.25, duration / 20.0)
        var nextVisionTime = 0.0
        let visionInterval = max(0.5, duration / 12.0)

        var previousDesc: [Float]? = nil
        var result = VideoScanResult()
        result.usedMetalGPU = (metal != nil)

        while reader.status == .reading {
            var shouldBreak = false
            autoreleasepool {
                guard let sampleBuffer = output.copyNextSampleBuffer() else {
                    shouldBreak = true
                    return
                }
                let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
                guard pts.isFinite else { return }
                if minStep > 0, lastProcessedTime >= 0, (pts - lastProcessedTime) < minStep {
                    return
                }
                lastProcessedTime = pts

                guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
                let desc = computeDescriptor(pixelBuffer: pixelBuffer, metal: metal)
                if let prev = previousDesc {
                    let score = descriptorDistance(prev, desc)
                    result.timestamps.append(pts)
                    result.scores.append(score)
                }
                previousDesc = desc

                if pts >= nextSnapshotTime, result.colorSnapshots.count < 24 {
                    nextSnapshotTime = pts + snapshotInterval
                    if let cg = makeTinyCGImage(from: pixelBuffer, width: 96, height: 54) {
                        result.colorSnapshots.append(CIImage(cgImage: cg))
                    }
                }

                if pts >= nextVisionTime, result.faceSamples < 12 {
                    nextVisionTime = pts + visionInterval
                    if let cg = makeTinyCGImage(from: pixelBuffer, width: targetSize.width, height: targetSize.height) {
                        result.faceSamples += 1
                        if AutoReframeEngine.detectFaceCenter(in: cg) != nil {
                            result.faceDetectedCount += 1
                        }
                        result.captionSamples += 1
                        if let textObs = detectCaptionObservation(in: cg) {
                            result.captionHits += 1
                            result.captionYPositions.append(textObs.normalizedY)
                            result.captionWordCounts.append(textObs.wordsCount)
                        }
                    }
                }

                if result.timestamps.count % 16 == 0 {
                    peakRSS = max(peakRSS, Self.currentRSSMB())
                }
            }
            if shouldBreak { break }
        }

        if let cache = metal?.textureCache {
            CVMetalTextureCacheFlush(cache, 0)
        }
        return result
    }

    private func computeDescriptor(pixelBuffer: CVPixelBuffer, metal: MetalState?) -> [Float] {
        if let metal, let gpuBins = computeNV12MetalBins(pixelBuffer: pixelBuffer, metal: metal) {
            return gpuBins
        }
        return computeNV12CPUBins(pixelBuffer: pixelBuffer)
    }

    private func computeNV12MetalBins(pixelBuffer: CVPixelBuffer, metal: MetalState) -> [Float]? {
        let w0 = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let h0 = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let w1 = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
        let h1 = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)
        guard w0 > 0, h0 > 0, w1 > 0, h1 > 0 else { return nil }

        var yTexRef: CVMetalTexture?
        var cbcrTexRef: CVMetalTexture?
        let rc0 = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, metal.textureCache, pixelBuffer, nil, .r8Unorm, w0, h0, 0, &yTexRef
        )
        let rc1 = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, metal.textureCache, pixelBuffer, nil, .rg8Unorm, w1, h1, 1, &cbcrTexRef
        )
        guard rc0 == kCVReturnSuccess, rc1 == kCVReturnSuccess,
              let yRef = yTexRef, let cbRef = cbcrTexRef,
              let yTex = CVMetalTextureGetTexture(yRef),
              let cbcrTex = CVMetalTextureGetTexture(cbRef) else {
            return nil
        }

        memset(metal.binBuffer.contents(), 0, 64 * MemoryLayout<UInt32>.stride)
        guard let cmd = metal.queue.makeCommandBuffer(),
              let enc = cmd.makeComputeCommandEncoder() else {
            return nil
        }
        enc.setComputePipelineState(metal.nv12Pipeline)
        enc.setTexture(yTex, index: 0)
        enc.setTexture(cbcrTex, index: 1)
        enc.setBuffer(metal.binBuffer, offset: 0, index: 0)

        let tgW = max(1, min(16, metal.nv12Pipeline.threadExecutionWidth))
        let tgH = max(1, min(16, metal.nv12Pipeline.maxTotalThreadsPerThreadgroup / tgW))
        let threadsPerGroup = MTLSize(width: tgW, height: tgH, depth: 1)
        let groups = MTLSize(width: (w0 + tgW - 1) / tgW, height: (h0 + tgH - 1) / tgH, depth: 1)
        enc.dispatchThreadgroups(groups, threadsPerThreadgroup: threadsPerGroup)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()

        let ptr = metal.binBuffer.contents().bindMemory(to: UInt32.self, capacity: 64)
        return Self.normalizeRawBins(ptr, pixelCount: w0 * h0)
    }

    private func computeNV12CPUBins(pixelBuffer: CVPixelBuffer) -> [Float] {
        var raw = [UInt32](repeating: 0, count: 64)
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let w = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let h = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let stride0 = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let stride1 = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
        guard w > 0, h > 0,
              let base0 = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)?.assumingMemoryBound(to: UInt8.self),
              let base1 = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1)?.assumingMemoryBound(to: UInt8.self) else {
            return [Float](repeating: 0, count: 64)
        }

        let step = 2
        var sampled = 0
        for y in stride(from: 0, to: h, by: step) {
            let row0 = base0 + y * stride0
            let row1 = base1 + (y >> 1) * stride1
            let gy = min(3, (y * 4) / max(1, h))
            for x in stride(from: 0, to: w, by: step) {
                let yRaw = Float(row0[x]) / 255.0
                let uvIdx = (x >> 1) * 2
                let cb = (Float(row1[uvIdx]) / 255.0) - 0.5
                let cr = (Float(row1[uvIdx + 1]) / 255.0) - 0.5

                let luma = max(0, min(1, (yRaw - 16.0 / 255.0) * (255.0 / 219.0)))
                let r = max(0, min(1, luma + 1.5748 * cr))
                let g = max(0, min(1, luma - 0.1873 * cb - 0.4681 * cr))
                let b = max(0, min(1, luma + 1.8556 * cb))

                let cMax = max(r, max(g, b))
                let cMin = min(r, min(g, b))
                let delta = cMax - cMin
                var hue: Float = 0
                if delta > 1e-4 {
                    if cMax == r {
                        hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0)
                        if hue < 0 { hue += 6.0 }
                    } else if cMax == g {
                        hue = ((b - r) / delta) + 2.0
                    } else {
                        hue = ((r - g) / delta) + 4.0
                    }
                    hue /= 6.0
                }
                let sat = cMax > 1e-4 ? (delta / cMax) : 0
                let hBin = min(7, Int(max(0, min(0.9999, hue)) * 8.0))
                let sBin = min(3, Int(max(0, min(0.9999, sat)) * 4.0))
                let lBin = min(15, Int(max(0, min(0.9999, luma)) * 16.0))
                let gx = min(3, (x * 4) / max(1, w))

                raw[hBin * 4 + sBin] &+= 1
                raw[32 + lBin] &+= 1
                raw[48 + gy * 4 + gx] &+= UInt32(luma * 255.0)
                sampled += 1
            }
        }

        return raw.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return [Float](repeating: 0, count: 64) }
            return Self.normalizeRawBins(base, pixelCount: max(1, sampled))
        }
    }

    private static func normalizeRawBins(_ ptr: UnsafePointer<UInt32>, pixelCount: Int) -> [Float] {
        var out = [Float](repeating: 0, count: 64)
        let denom = Float(max(1, pixelCount))
        for i in 0..<48 {
            out[i] = Float(ptr[i]) / denom
        }
        let perCellDenom = max(1.0, (denom / 16.0) * 255.0)
        for i in 48..<64 {
            out[i] = min(1.0, Float(ptr[i]) / perCellDenom)
        }
        return out
    }

    private func descriptorDistance(_ a: [Float], _ b: [Float]) -> Double {
        var colorL1 = 0.0
        for i in 0..<48 {
            colorL1 += abs(Double(a[i] - b[i]))
        }
        // Each histogram sums to 1 (color + luma = 2.0 total max L1 = 4.0); divide by 4.0 -> [0, 1]
        let histDist = min(1.0, colorL1 / 2.8)
        var spatialDiff = 0.0
        for i in 48..<64 {
            spatialDiff += abs(Double(a[i] - b[i]))
        }
        spatialDiff /= 16.0
        return 0.55 * histDist + 0.45 * spatialDiff
    }

    private func makeTinyCGImage(from pixelBuffer: CVPixelBuffer, width: Int, height: Int) -> CGImage? {
        let ci = CIImage(cvPixelBuffer: pixelBuffer)
        let ext = ci.extent
        guard ext.width > 1, ext.height > 1 else { return nil }
        let sx = CGFloat(width) / ext.width
        let sy = CGFloat(height) / ext.height
        let scaled = ci
            .transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        return Self.snapshotContext.createCGImage(scaled, from: CGRect(x: 0, y: 0, width: width, height: height))
    }

    private func detectCaptionObservation(in cgImage: CGImage) -> (normalizedY: Double, wordsCount: Int)? {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .fast
        req.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([req])
        let obs = req.results ?? []
        guard !obs.isEmpty else { return nil }

        // Vision boundingBox uses bottom-left origin; flip to top-down 0...1
        var ySum = 0.0
        var words = 0
        for item in obs {
            ySum += (1.0 - item.boundingBox.midY)
            if let top = item.topCandidates(1).first {
                words += top.string.split(whereSeparator: \.isWhitespace).count
            }
        }
        return (ySum / Double(obs.count), max(1, words))
    }

    // MARK: - Shot Boundary & Metrics Helpers

    static func detectShotCuts(timestamps: [Double], scores: [Double], duration: Double) -> [Double] {
        guard timestamps.count == scores.count, !scores.isEmpty else { return [] }
        let sorted = scores.sorted()
        let median = sorted[sorted.count / 2]
        let deviations = sorted.map { abs($0 - median) }.sorted()
        let mad = deviations[deviations.count / 2]
        let threshold = max(0.32, median + 4.0 * max(0.02, mad))

        var candidates: [(idx: Int, t: Double, score: Double)] = []
        for i in 0..<scores.count {
            let t = timestamps[i]
            guard t > 0.15, t < duration - 0.15 else { continue }
            let s = scores[i]
            guard s >= threshold else { continue }
            let prev = i > 0 ? scores[i - 1] : 0
            let next = i + 1 < scores.count ? scores[i + 1] : 0
            if s >= prev && s >= next {
                candidates.append((i, t, s))
            }
        }

        // Non-maximum suppression within 0.30s window
        var kept: [(t: Double, score: Double)] = []
        for c in candidates {
            if let last = kept.last, c.t - last.t < 0.30 {
                if c.score > last.score {
                    kept[kept.count - 1] = (c.t, c.score)
                }
            } else {
                kept.append((c.t, c.score))
            }
        }
        return kept.map { ($0.t * 1000).rounded() / 1000 }
    }

    private static func computeASLs(cuts: [Double], duration: Double) -> (hookDur: Double, hookASL: Double, bodyASL: Double, outroASL: Double) {
        let hookEnd = min(3.0, duration * 0.25)
        let outroStart = max(hookEnd, duration - min(3.0, duration * 0.25))
        let boundaries = [0.0] + cuts + [duration]

        var hookShots: [Double] = []
        var bodyShots: [Double] = []
        var outroShots: [Double] = []

        for i in 0..<(boundaries.count - 1) {
            let s = boundaries[i]
            let e = boundaries[i + 1]
            let len = max(0.1, e - s)
            let mid = (s + e) * 0.5
            if mid < hookEnd {
                hookShots.append(len)
            } else if mid > outroStart {
                outroShots.append(len)
            } else {
                bodyShots.append(len)
            }
        }

        let avgAll = duration / Double(max(1, boundaries.count - 1))
        let hookASL = hookShots.isEmpty ? avgAll : (hookShots.reduce(0, +) / Double(hookShots.count))
        let bodyASL = bodyShots.isEmpty ? avgAll : (bodyShots.reduce(0, +) / Double(bodyShots.count))
        let outroASL = outroShots.isEmpty ? avgAll : (outroShots.reduce(0, +) / Double(outroShots.count))
        return (hookEnd, hookASL, bodyASL, outroASL)
    }

    private static func inferSilenceThresholdMs(from spans: [SpeechSpan], duration: Double) -> Int? {
        guard spans.count >= 2 else {
            if spans.isEmpty && duration > 1.0 { return 200 }
            return nil
        }
        var gapsMs: [Double] = []
        for i in 0..<(spans.count - 1) {
            let gap = spans[i + 1].start - spans[i].end
            if gap >= 0.08 && gap <= 2.5 {
                gapsMs.append(gap * 1000.0)
            }
        }
        guard !gapsMs.isEmpty else { return nil }
        let sorted = gapsMs.sorted()
        let p25 = sorted[max(0, (sorted.count - 1) / 4)]
        return max(100, min(600, Int(p25.rounded())))
    }

    private static func analyzeAudioMix(url: URL, speechSpans: [SpeechSpan]) async throws -> (targetLUFS: Double, duckingDeltaDB: Double) {
        let asset = AVURLAsset(url: url)
        guard let aTrack = try await asset.loadTracks(withMediaType: .audio).first else {
            return (-14.0, -12.0)
        }
        let sampleRate: Double = 16_000
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: aTrack, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        guard reader.canAdd(output) else { return (-14.0, -12.0) }
        reader.add(output)
        guard reader.startReading() else { return (-14.0, -12.0) }

        let windowSamples = 1600 // 100 ms @ 16 kHz
        var buffer = [Float]()
        buffer.reserveCapacity(windowSamples * 2)
        var speechDBs: [Double] = []
        var bgmDBs: [Double] = []
        var allEnergies: [Double] = []
        var windowIdx = 0

        while reader.status == .reading {
            var done = false
            autoreleasepool {
                guard let sb = output.copyNextSampleBuffer() else {
                    done = true
                    return
                }
                guard let block = CMSampleBufferGetDataBuffer(sb) else { return }
                var length = 0
                var dataPtr: UnsafeMutablePointer<Int8>?
                guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &dataPtr) == kCMBlockBufferNoErr,
                      let dataPtr, length >= MemoryLayout<Float>.size else { return }
                let count = length / MemoryLayout<Float>.size
                dataPtr.withMemoryRebound(to: Float.self, capacity: count) { fPtr in
                    buffer.append(contentsOf: UnsafeBufferPointer(start: fPtr, count: count))
                }

                while buffer.count >= windowSamples {
                    var rms: Float = 0
                    buffer.withUnsafeBufferPointer { ptr in
                        guard let base = ptr.baseAddress else { return }
                        vDSP_rmsqv(base, 1, &rms, vDSP_Length(windowSamples))
                    }
                    buffer.removeFirst(windowSamples)
                    let t = (Double(windowIdx) + 0.5) * 0.1
                    windowIdx += 1
                    let sq = Double(rms * rms)
                    if rms > 0.001 {
                        allEnergies.append(sq)
                        let db = 20.0 * log10(Double(rms))
                        if speechSpans.contains(where: { t >= $0.start && t <= $0.end }) {
                            speechDBs.append(db)
                        } else {
                            bgmDBs.append(db)
                        }
                    }
                }
            }
            if done { break }
        }

        let targetLUFS: Double
        if allEnergies.isEmpty {
            targetLUFS = -14.0
        } else {
            let meanSq = allEnergies.reduce(0, +) / Double(allEnergies.count)
            let est = 10.0 * log10(max(1e-8, meanSq)) - 0.7
            targetLUFS = min(-8.0, max(-28.0, est))
        }

        let duckingDB: Double
        if !speechDBs.isEmpty && !bgmDBs.isEmpty {
            let sAvg = speechDBs.reduce(0, +) / Double(speechDBs.count)
            let bAvg = bgmDBs.reduce(0, +) / Double(bgmDBs.count)
            let diff = bAvg - sAvg
            duckingDB = min(-4.0, max(-24.0, diff < 0 ? diff : -12.0))
        } else {
            duckingDB = -12.0
        }

        return (targetLUFS, duckingDB)
    }

    private static func classifyAspectRatio(width: Int, height: Int) -> String {
        let ratio = Double(width) / Double(max(1, height))
        if ratio < 0.75 { return "9:16" }
        if ratio > 1.35 { return "16:9" }
        return "1:1"
    }

    private static func evenAnalysisSize(srcWidth: Int, srcHeight: Int, maxSide: Int) -> (width: Int, height: Int) {
        let scale = min(1.0, Double(maxSide) / Double(max(srcWidth, srcHeight)))
        var w = max(64, Int((Double(srcWidth) * scale).rounded()))
        var h = max(64, Int((Double(srcHeight) * scale).rounded()))
        if w % 2 != 0 { w -= 1 }
        if h % 2 != 0 { h -= 1 }
        return (max(64, w), max(64, h))
    }
}
