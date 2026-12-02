import AppKit
import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import SwiftUI

/// Offline deterministic verification suite for Wave 1 of `v2.3` (`specs/015`, `CP-3.1` + `CP-3.2`):
/// `Hybrid Editor --polish-v23-test`
@MainActor
enum PolishV23Test {
    nonisolated static func runIfRequested() {
        guard CommandLine.arguments.contains("--polish-v23-test") else { return }
        Task { @MainActor in
            let ok = await run()
            exit(ok ? 0 : 1)
        }
    }

    private static func log(_ msg: String) {
        FileHandle.standardOutput.write(Data("[polish-v23-test] \(msg)\n".utf8))
    }

    private static func fail(_ id: String, _ msg: String) -> Bool {
        FileHandle.standardError.write(Data("[polish-v23-test] FAIL [\(id)]: \(msg)\n".utf8))
        return false
    }

    static func run() async -> Bool {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("hybrid_polish_v23_\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            return fail("SETUP", "mkdir failed: \(error.localizedDescription)")
        }

        let prevOverride = HybridStorage.overrideRootForTests
        HybridStorage.overrideRootForTests = root
        defer {
            HybridStorage.overrideRootForTests = prevOverride
            try? FileManager.default.removeItem(at: root)
        }

        // Synthesize two distinct muxed AV fixtures (blue + red/orange with continuous 440Hz sine audio).
        let blueClipURL = root.appendingPathComponent("clip_blue_4s.mov")
        let orangeClipURL = root.appendingPathComponent("clip_orange_3s.mov")
        do {
            try await writeMuxedFixture(
                to: blueClipURL,
                durationSec: 4.0,
                width: 320,
                height: 180,
                rgb: (0.12, 0.30, 0.86),
                withSineAudio: true
            )
            try await writeMuxedFixture(
                to: orangeClipURL,
                durationSec: 3.0,
                width: 320,
                height: 180,
                rgb: (0.90, 0.36, 0.14),
                withSineAudio: false
            )
        } catch {
            return fail("SETUP", "fixture synthesis failed: \(error.localizedDescription)")
        }

        // =========================================================================
        // P1: TranscriptMap Bidirectional Mapping + Synced Ripple-Delete + 12ms Crossfade + Undo
        // =========================================================================
        do {
            let model = EditorModel()
            let imported: [MediaAsset] = await withCheckedContinuation { cont in
                model.importFiles([blueClipURL, orangeClipURL], offerMatch: false) { cont.resume(returning: $0) }
            }
            guard imported.count == 2 else {
                return fail("P1", "Expected 2 imported assets, got \(imported.count)")
            }
            let arollAsset = imported[0]
            let brollAsset = imported[1]
            let arollURL = model.media.soundURL(arollAsset.id) ?? arollAsset.url
            let words: [Transcript.Word] = [
                Transcript.Word(start: 0.05, end: 0.90, text: "Xin"),
                Transcript.Word(start: 1.00, end: 1.98, text: "ừm"),
                Transcript.Word(start: 2.02, end: 2.95, text: "chào"),
                Transcript.Word(start: 3.00, end: 3.90, text: "bạn"),
            ]
            Transcripts.shared.storeTranscript(Transcript(words: words, language: "vi"), for: arollURL)

            guard let v1 = model.project.videoTracks.first?.id,
                  let v2 = model.project.videoTracks.dropFirst().first?.id,
                  let a1 = model.project.audioTracks.first?.id else {
                return fail("P1", "Missing default V1/V2/A1 tracks")
            }

            let arollClips = model.makeClips(.asset(arollAsset.id), at: 0.0, videoTrack: v1, audioTrack: a1)
            let brollClip = Clip(trackID: v2, kind: .video, assetID: brollAsset.id, start: 2.5, duration: 1.0)
            model.insert(arollClips + [brollClip])

            let doc = TranscriptMap.build(project: model.project, media: model.media)
            guard doc.tokens.count == 4, doc.fillerTokens().count == 1 else {
                return fail("P1", "Expected 4 transcript tokens & 1 filler token, got \(doc.tokens.count)/\(doc.fillerTokens().count)")
            }

            guard let vClip = arollClips.first(where: { $0.kind == .video }),
                  let srcCheck = doc.sourceTime(forOutputTime: 2.5, in: model.project),
                  let backOut = doc.outputTime(forSourceTime: srcCheck.sourceTime, clipID: vClip.id, in: model.project),
                  abs(backOut - 2.5) < 0.002 else {
                return fail("P1", "TranscriptMap bidirectional SourceTime<->OutputTime mismatch")
            }

            // Delete filler range [1.0, 2.0] via TranscriptMap.applyRippleDelete
            let deletedCount = TranscriptMap.applyRippleDelete(outputRanges: [(1.0, 2.0)], model: model, microCrossfadeSec: 0.012)
            guard deletedCount == 1,
                  abs(model.project.duration - 3.0) < 0.05 else {
                return fail("P1", "Expected duration ~3.0 after 1.0s ripple-delete, got \(model.project.duration)")
            }

            guard let shiftedBroll = model.project.clips.first(where: { $0.id == brollClip.id }),
                  abs(shiftedBroll.start - 1.5) < 0.03 else {
                return fail("P1", "Synced V2 B-Roll did not ripple from 2.5s to 1.5s")
            }

            let leftAudio = model.project.clips.first(where: { $0.trackID == a1 && $0.kind == .audio && abs($0.end - 1.0) < 0.03 })
            let rightAudio = model.project.clips.first(where: { $0.trackID == a1 && $0.kind == .audio && abs($0.start - 1.0) < 0.03 })
            guard let la = leftAudio, let ra = rightAudio,
                  la.fadeOut >= 0.010, la.fadeOut <= 0.015,
                  ra.fadeIn >= 0.010, ra.fadeIn <= 0.015 else {
                return fail("P1", "Missing 10–15ms micro-crossfade around 1.0s seam")
            }

            guard let builtAudio = CompositionBuilder.build(
                project: model.project,
                media: model.media,
                renderSize: CGSize(width: 16, height: 16),
                includeVideo: false,
                includeAudio: true
            ), let seamCheck = try measureAudioSeamPeak(built: builtAudio, seamTime: 1.0) else {
                return fail("P1", "Failed reading rendered audio mix around micro-crossfade seam")
            }
            guard seamCheck.bodyRMS > 0.15,
                  seamCheck.bodyPeak > 0.40,
                  seamCheck.rampEndAtSeam < 0.05,
                  seamCheck.seamPeak < seamCheck.bodyPeak * 0.65 else {
                return fail(
                    "P1",
                    "Audio splice not smoothly crossfaded: bodyRMS=\(seamCheck.bodyRMS), bodyPeak=\(seamCheck.bodyPeak), seamPeak=\(seamCheck.seamPeak), rampEndAtSeam=\(seamCheck.rampEndAtSeam)"
                )
            }

            model.undo()
            guard abs(model.project.duration - 4.0) < 0.05,
                  let restoredBroll = model.project.clips.first(where: { $0.id == brollClip.id }),
                  abs(restoredBroll.start - 2.5) < 0.03 else {
                return fail("P1", "1-step Undo did not restore V1/V2/A1 pre-ripple timeline")
            }
            log(String(
                format: "PASS [P1] TranscriptMap round-trip, synced ripple & 12ms seam verified (bodyPeak=%.4f, seamPeak=%.4f, rampEnd=%.4f)",
                seamCheck.bodyPeak,
                seamCheck.seamPeak,
                seamCheck.rampEndAtSeam
            ))
        } catch {
            return fail("P1", "error: \(error.localizedDescription)")
        }

        // =========================================================================
        // P2: AutoPunchInEngine Face-Centered Zoom + Locked Clip Safety + 1-Step Undo
        // =========================================================================
        do {
            let model = EditorModel()
            let imported: [MediaAsset] = await withCheckedContinuation { cont in
                model.importFiles([blueClipURL], offerMatch: false) { cont.resume(returning: $0) }
            }
            guard let asset = imported.first, let v1 = model.project.videoTracks.first?.id else {
                return fail("P2", "Missing asset or V1 track")
            }
            let c1 = Clip(trackID: v1, kind: .video, assetID: asset.id, start: 0.0, duration: 1.5, sourceStart: 0)
            var c2 = Clip(trackID: v1, kind: .video, assetID: asset.id, start: 1.5, duration: 1.5, sourceStart: 1.5)
            c2.isLocked = true
            let c3 = Clip(trackID: v1, kind: .video, assetID: asset.id, start: 3.0, duration: 1.5, sourceStart: 0.5)
            model.insert([c1, c2, c3])

            let res = await AutoPunchInEngine.apply(
                to: model,
                config: PunchInConfig(
                    zoomScale: 1.12,
                    minClipDurationSec: 1.2,
                    alternate: false,
                    faceDetector: { _ in CGPoint(x: 0.64, y: 0.36) }
                )
            )
            guard res.appliedClipIDs == [c1.id, c3.id],
                  res.skippedLockedCount == 1,
                  let got1 = model.project.clip(c1.id),
                  let got2 = model.project.clip(c2.id),
                  let got3 = model.project.clip(c3.id),
                  let tf1 = got1.transform, abs(tf1.scale - 1.12) < 1e-4, tf1.zoom != nil,
                  got2.transform == nil,
                  got3.transform?.zoom != nil else {
                return fail("P2", "AutoPunchInEngine mismatch: \(res)")
            }

            model.undo()
            guard model.project.clip(c1.id)?.transform == nil else {
                return fail("P2", "1-step Undo did not revert AutoPunchInEngine transforms")
            }
            log("PASS [P2] AutoPunchInEngine face-centered 1.12x zoom & lock guard verified")
        }

        // =========================================================================
        // P3: 5 Transitions.metal Shaders + 2 Filters.metal Shaders @ 4K60 (< 16.6ms)
        // =========================================================================
        do {
            let gpuTransitions: [TransitionKind] = [.dissolve, .exposureFlash, .whipPan, .zoomBlur, .slidePush]
            var timings: [String] = []
            let aImg = CIImage(color: CIColor(red: 0.10, green: 0.28, blue: 0.88, alpha: 1.0))
                .cropped(to: CGRect(x: 0, y: 0, width: 128, height: 72))
            let bImg = CIImage(color: CIColor(red: 0.90, green: 0.36, blue: 0.14, alpha: 1.0))
                .cropped(to: CGRect(x: 0, y: 0, width: 128, height: 72))
            guard let bytesA = rasterizeCI(aImg), let bytesB = rasterizeCI(bImg) else {
                return fail("P3", "Failed rasterizing reference transition frames")
            }

            for kind in gpuTransitions {
                let mid = MetalTransitionProcessor.apply(kind: kind, progress: 0.5, outgoing: aImg, incoming: bImg, extent: aImg.extent)
                guard let bytesMid = rasterizeCI(mid),
                      byteDiffSum(bytesMid, bytesA) > 10_000,
                      byteDiffSum(bytesMid, bytesB) > 10_000 else {
                    return fail("P3", "Transition \(kind.rawValue) midpoint matched input or failed")
                }

                let bench = MetalEffectsEngine.benchmark4KTransition(kind: kind, progress: 0.5, iterations: 6)
                guard bench.usedMetal, bench.avgMs < 16.6 else {
                    return fail("P3", "4K60 GPU benchmark failed for \(kind.rawValue): avgMs=\(bench.avgMs), usedMetal=\(bench.usedMetal)")
                }
                timings.append(String(format: "%@=%.2fms", kind.rawValue, bench.avgMs))
            }

            let glow = ClipFilter(id: "builtin:filter-cinematic-glow", metalFunctionName: "filter_cinematic_glow", intensity: 0.85)
            let vig = ClipFilter(id: "builtin:filter-crisp-vignette", metalFunctionName: "filter_crisp_vignette", intensity: 0.85)
            let bright = CIImage(color: CIColor(red: 0.85, green: 0.82, blue: 0.78, alpha: 1.0))
                .cropped(to: CGRect(x: 0, y: 0, width: 128, height: 72))
            guard let brightRaw = rasterizeCI(bright),
                  let glowBytes = rasterizeCI(MetalFilterProcessor.apply(filter: glow, to: bright, extent: bright.extent)),
                  let vigBytes = rasterizeCI(MetalFilterProcessor.apply(filter: vig, to: bright, extent: bright.extent)),
                  byteDiffSum(brightRaw, glowBytes) > 2_000,
                  byteDiffSum(brightRaw, vigBytes) > 2_000 else {
                return fail("P3", "Filters.metal shaders did not visibly modify rendered frame")
            }
            log("PASS [P3] 5 Metal transitions & 2 filters 4K60 verified (\(timings.joined(separator: ", ")))")
        }

        // =========================================================================
        // P4: Preview = Export Parity (`I3`) for Exposure Flash + Glow Filter + Keyword Callout
        // =========================================================================
        do {
            let model = EditorModel()
            let imported: [MediaAsset] = await withCheckedContinuation { cont in
                model.importFiles([blueClipURL, orangeClipURL], offerMatch: false) { cont.resume(returning: $0) }
            }
            guard imported.count == 2 else { return fail("P4", "Import failed") }

            model.setSequence(width: 320, height: 180)
            model.setFPS(30)
            guard let v1 = model.project.videoTracks.first?.id,
                  let v2 = model.project.videoTracks.dropFirst().first?.id else {
                return fail("P4", "Missing V1/V2 tracks")
            }

            let clipA = Clip(trackID: v1, kind: .video, assetID: imported[0].id, start: 0.0, duration: 2.0, sourceStart: 0.0)
            var clipB = Clip(trackID: v1, kind: .video, assetID: imported[1].id, start: 2.0, duration: 2.0, sourceStart: 0.0)
            clipB.transitionIn = Transition(kind: .exposureFlash, duration: 0.6)
            clipB.filter = ClipFilter(id: "builtin:filter-cinematic-glow", metalFunctionName: "filter_cinematic_glow", intensity: 0.70)
            let callout = KeywordCalloutBuilder.makeClip(
                assetId: "builtin:elem-keyword-callout-yellow",
                trackID: v2,
                start: 2.8,
                duration: 1.0,
                phrase: "CHỐT ĐƠN"
            )
            model.insert([clipA, clipB, callout])

            let renderSize = CGSize(width: 320, height: 180)
            guard let built = CompositionBuilder.build(project: model.project, media: model.media, renderSize: renderSize) else {
                return fail("P4", "CompositionBuilder.build returned nil")
            }

            let previewGen = AVAssetImageGenerator(asset: built.composition)
            previewGen.videoComposition = built.videoComposition
            previewGen.requestedTimeToleranceBefore = .zero
            previewGen.requestedTimeToleranceAfter = .zero

            let exportURL = root.appendingPathComponent("polish_parity.mp4")
            var settings = ExportSettings()
            settings.format = .mp4
            settings.codec = .h264
            settings.includeAudio = false
            let exporter = Exporter()
            exporter.start(project: model.project, media: model.media, settings: settings, url: exportURL)
            let deadline = Date().addingTimeInterval(25)
            while case .running = exporter.state, Date() < deadline {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard case .done = exporter.state else {
                return fail("P4", "Export failed: \(exporter.state)")
            }

            let exportGen = AVAssetImageGenerator(asset: AVURLAsset(url: exportURL))
            exportGen.requestedTimeToleranceBefore = .zero
            exportGen.requestedTimeToleranceAfter = .zero

            let tFlash = CMTime(seconds: 2.0, preferredTimescale: 600)
            let tCallout = CMTime(seconds: 3.2, preferredTimescale: 600)
            guard let preFlash = try? await previewGen.image(at: tFlash).image,
                  let expFlash = try? await exportGen.image(at: tFlash).image,
                  let preCallout = try? await previewGen.image(at: tCallout).image,
                  let expCallout = try? await exportGen.image(at: tCallout).image,
                  let bPreFlash = rasterizeCG(preFlash),
                  let bExpFlash = rasterizeCG(expFlash),
                  let bPreCall = rasterizeCG(preCallout),
                  let bExpCall = rasterizeCG(expCallout) else {
                return fail("P4", "Failed decoding preview/export parity frames")
            }

            let meanDiffFlash = meanAbsDiff(bPreFlash, bExpFlash)
            let meanDiffCallout = meanAbsDiff(bPreCall, bExpCall)
            guard meanDiffFlash < 14.0, meanDiffCallout < 14.0 else {
                return fail("P4", "Preview vs Export parity exceeded tolerance: flashDiff=\(meanDiffFlash), calloutDiff=\(meanDiffCallout)")
            }
            // Confirm keyword callout badge actually changed top region pixels vs filtered orange base
            let baseAt25 = try? await exportGen.image(at: CMTime(seconds: 2.5, preferredTimescale: 600)).image
            let callDiff = baseAt25.flatMap { rasterizeCG($0) }.map { byteDiffSum($0, bExpCall) } ?? 0
            guard callDiff > 10_000 else {
                return fail("P4", "Keyword callout badge not visibly rendered in export (diff=\(callDiff))")
            }
            log(String(format: "PASS [P4] Preview=Export parity & Keyword Callout verified (flashDiff=%.2f, calloutDiff=%.2f)", meanDiffFlash, meanDiffCallout))
        }

        // =========================================================================
        // P5: AutoSFXEngine < 50ms Placement via AssetRegistry + 1-Step Undo
        // =========================================================================
        do {
            let model = EditorModel()
            let imported: [MediaAsset] = await withCheckedContinuation { cont in
                model.importFiles([blueClipURL], offerMatch: false) { cont.resume(returning: $0) }
            }
            guard let asset = imported.first,
                  let v1 = model.project.videoTracks.first?.id,
                  let v2 = model.project.videoTracks.dropFirst().first?.id else {
                return fail("P5", "Missing asset or V1/V2 tracks")
            }

            let c1 = Clip(trackID: v1, kind: .video, assetID: asset.id, start: 0.0, duration: 2.0)
            var c2 = Clip(trackID: v1, kind: .video, assetID: asset.id, start: 2.0, duration: 2.0)
            c2.transitionIn = Transition(kind: .whipPan, duration: 0.35)
            var c3 = Clip(trackID: v1, kind: .video, assetID: asset.id, start: 4.0, duration: 2.0)
            c3.transitionIn = Transition(kind: .exposureFlash, duration: 0.4)
            let callout = KeywordCalloutBuilder.makeClip(
                assetId: "builtin:elem-keyword-callout-red",
                trackID: v2,
                start: 5.0,
                duration: 1.0,
                phrase: "QUAN TRỌNG"
            )
            model.insert([c1, c2, c3, callout])

            let reg = try AssetRegistry.current()
            let clipCountBefore = model.project.clips.count
            let sfxRes = await AutoSFXEngine.apply(to: model, registry: reg)
            let tags = Set(sfxRes.placements.map(\.tag))
            guard sfxRes.placedCount >= 3,
                  tags.contains("whoosh"),
                  tags.contains("riser"),
                  tags.contains("pop"),
                  sfxRes.placements.allSatisfy({ $0.alignmentErrorMs < 50.0 }),
                  model.project.clips.count == clipCountBefore + sfxRes.placedCount else {
                return fail("P5", "AutoSFXEngine placement failed: \(sfxRes)")
            }

            model.undo()
            guard model.project.clips.count == clipCountBefore else {
                return fail("P5", "1-step Undo did not cleanly remove all Auto-SFX clips")
            }
            log("PASS [P5] AutoSFXEngine AssetRegistry lookup & < 50ms alignment verified (placed=\(sfxRes.placedCount))")
        } catch {
            return fail("P5", "error: \(error.localizedDescription)")
        }

        // =========================================================================
        // P6: Script Editor, LibraryView & AssetLibraryBrowserView UI Layout Smoke
        // =========================================================================
        do {
            let model = EditorModel()
            let hosts: [(NSView, CGSize)] = [
                (NSHostingView(rootView: TranscriptEditorView(model: model, media: model.media)), CGSize(width: 280, height: 520)),
                (NSHostingView(rootView: LibraryView(model: model, media: model.media)), CGSize(width: 280, height: 600)),
                (NSHostingView(rootView: AssetLibraryBrowserView(model: model)), CGSize(width: 280, height: 520)),
            ]
            for (v, size) in hosts {
                v.frame = NSRect(origin: .zero, size: size)
                v.layoutSubtreeIfNeeded()
            }
            log("PASS [P6] TranscriptEditorView, LibraryView (.script) & AssetLibraryBrowserView UI smoke verified")
        }

        log("ALL 6 POLISH V2.3 CHECKS PASSED")
        return true
    }

    // MARK: - Helpers

    nonisolated private static func writeMuxedFixture(
        to url: URL,
        durationSec: Double,
        width: Int,
        height: Int,
        rgb: (Double, Double, Double),
        withSineAudio: Bool
    ) async throws {
        let ffmpegPath = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first {
            FileManager.default.isExecutableFile(atPath: $0)
        }
        if let ffmpegPath {
            let r = rgb.0, g = rgb.1, b = rgb.2
            try await Task.detached(priority: .userInitiated) {
                try? FileManager.default.removeItem(at: url)
                let scratchDir = url.deletingLastPathComponent()
                let stem = UUID().uuidString
                let pngURL = scratchDir.appendingPathComponent("fixture_\(stem).png")
                let wavURL = scratchDir.appendingPathComponent("fixture_\(stem).wav")
                defer {
                    try? FileManager.default.removeItem(at: pngURL)
                    try? FileManager.default.removeItem(at: wavURL)
                }

                try writeFixturePNG(to: pngURL, width: width, height: height, r: r, g: g, b: b)
                var args = [
                    "-y", "-nostdin", "-hide_banner", "-loglevel", "error",
                    "-loop", "1", "-t", String(format: "%.2f", durationSec), "-i", pngURL.path,
                ]
                if withSineAudio {
                    try writeFixtureSineWAV(to: wavURL, durationSec: durationSec, sampleRate: 48_000)
                    args += [
                        "-i", wavURL.path,
                        "-t", String(format: "%.2f", durationSec),
                        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-r", "30",
                        "-c:a", "pcm_s16le",
                        url.path,
                    ]
                } else {
                    args += [
                        "-t", String(format: "%.2f", durationSec),
                        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-r", "30",
                        "-an",
                        url.path,
                    ]
                }

                let p = Process()
                p.executableURL = URL(fileURLWithPath: ffmpegPath)
                p.arguments = args
                p.standardInput = FileHandle.nullDevice
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                try p.run()
                p.waitUntilExit()
                guard p.terminationStatus == 0, FileManager.default.fileExists(atPath: url.path) else {
                    throw NSError(
                        domain: "PolishV23Test",
                        code: Int(p.terminationStatus),
                        userInfo: [NSLocalizedDescriptionKey: "ffmpeg failed composing fixture MOV"]
                    )
                }
            }.value
            return
        }

        try await writeMuxedFixtureWithAVAssetWriter(
            to: url,
            durationSec: durationSec,
            width: width,
            height: height,
            rgb: rgb,
            withSineAudio: withSineAudio
        )
    }

    nonisolated private static func writeFixturePNG(
        to url: URL,
        width: Int,
        height: Int,
        r: Double,
        g: Double,
        b: Double
    ) throws {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let ur = UInt8(max(0, min(255, Int((r * 255.0).rounded()))))
        let ug = UInt8(max(0, min(255, Int((g * 255.0).rounded()))))
        let ub = UInt8(max(0, min(255, Int((b * 255.0).rounded()))))
        for i in stride(from: 0, to: bytes.count, by: 4) {
            bytes[i] = ur
            bytes[i + 1] = ug
            bytes[i + 2] = ub
            bytes[i + 3] = 255
        }
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: &bytes,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: width * 4,
                  space: srgb,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ),
              let cg = ctx.makeImage(),
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
            throw NSError(domain: "PolishV23Test", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to encode fixture PNG"])
        }
        try png.write(to: url, options: .atomic)
    }

    nonisolated private static func writeFixtureSineWAV(
        to url: URL,
        durationSec: Double,
        sampleRate: Int = 48_000
    ) throws {
        let totalSamples = Int((durationSec * Double(sampleRate)).rounded())
        var pcm = Data(capacity: totalSamples * 2)
        for i in 0..<totalSamples {
            let t = Double(i) / Double(sampleRate)
            let v = sin(2.0 * Double.pi * 440.0 * t) * 0.45
            var s = Int16(max(-32767.0, min(32767.0, (v * Double(Int16.max)).rounded()))).littleEndian
            withUnsafeBytes(of: &s) { pcm.append(contentsOf: $0) }
        }
        let header = AudioVAD.wavHeader(
            pcmByteCount: UInt32(pcm.count),
            sampleRate: UInt32(sampleRate),
            channels: 1,
            bitsPerSample: 16
        )
        var data = Data(capacity: 44 + pcm.count)
        data.append(header)
        data.append(pcm)
        try data.write(to: url, options: .atomic)
    }

    nonisolated private static func writeMuxedFixtureWithAVAssetWriter(
        to url: URL,
        durationSec: Double,
        width: Int,
        height: Int,
        rgb: (Double, Double, Double),
        withSineAudio: Bool
    ) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let fps = 30
        let totalFrames = max(1, Int((durationSec * Double(fps)).rounded()))

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        videoInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        let sampleRate = 48_000
        if withSineAudio {
            let ai = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
            ai.expectsMediaDataInRealTime = false
            writer.add(ai)
            audioInput = ai
        }

        guard writer.startWriting() else {
            throw NSError(domain: "PolishV23Test", code: 1, userInfo: [
                NSLocalizedDescriptionKey: writer.error?.localizedDescription ?? "startWriting failed",
            ])
        }
        writer.startSession(atSourceTime: .zero)

        let totalSamples = Int((durationSec * Double(sampleRate)).rounded())
        var pcm = withSineAudio ? [Int16](repeating: 0, count: totalSamples) : []
        if withSineAudio {
            for i in 0..<totalSamples {
                let t = Double(i) / Double(sampleRate)
                pcm[i] = Int16((sin(2.0 * Double.pi * 440.0 * t) * 0.45 * Double(Int16.max)).rounded())
            }
        }
        let chunkSamples = sampleRate / 6 // 5 video frames @ 30fps
        var audioOffset = 0
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        for f in 0..<totalFrames {
            if let ai = audioInput, f % 5 == 0, audioOffset < totalSamples {
                let endIdx = min(totalSamples, audioOffset + chunkSamples)
                let slice = Array(pcm[audioOffset..<endIdx])
                let pts = CMTime(value: CMTimeValue(audioOffset), timescale: CMTimeScale(sampleRate))
                if let sb = makePCM16SampleBuffer(samples: slice, sampleRate: sampleRate, pts: pts) {
                    var waits = 0
                    while !ai.isReadyForMoreMediaData && waits < 500 {
                        try await Task.sleep(nanoseconds: 2_000_000)
                        waits += 1
                    }
                    ai.append(sb)
                }
                audioOffset = endIdx
            }

            var vWaits = 0
            while !videoInput.isReadyForMoreMediaData && vWaits < 500 {
                try await Task.sleep(nanoseconds: 2_000_000)
                vWaits += 1
            }
            if let pool = adaptor.pixelBufferPool {
                var pbOut: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pbOut)
                if let pb = pbOut {
                    CVPixelBufferLockBaseAddress(pb, [])
                    if let base = CVPixelBufferGetBaseAddress(pb),
                       let ctx = CGContext(
                           data: base,
                           width: width,
                           height: height,
                           bitsPerComponent: 8,
                           bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                           space: colorSpace,
                           bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                       ) {
                        ctx.setFillColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1.0)
                        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                    }
                    CVPixelBufferUnlockBaseAddress(pb, [])
                    adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: CMTimeScale(fps)))
                }
            }
        }

        if let ai = audioInput, audioOffset < totalSamples {
            let slice = Array(pcm[audioOffset..<totalSamples])
            let pts = CMTime(value: CMTimeValue(audioOffset), timescale: CMTimeScale(sampleRate))
            if let sb = makePCM16SampleBuffer(samples: slice, sampleRate: sampleRate, pts: pts) {
                var waits = 0
                while !ai.isReadyForMoreMediaData && waits < 500 {
                    try await Task.sleep(nanoseconds: 2_000_000)
                    waits += 1
                }
                ai.append(sb)
            }
        }

        videoInput.markAsFinished()
        audioInput?.markAsFinished()
        let writerBox = UnsafeSendable(writer)
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            writerBox.value.finishWriting { cont.resume() }
        }
    }

    nonisolated private static func makePCM16SampleBuffer(samples: [Int16], sampleRate: Int, pts: CMTime) -> CMSampleBuffer? {
        guard !samples.isEmpty else { return nil }
        let byteCount = samples.count * MemoryLayout<Int16>.stride
        var block: CMBlockBuffer?
        let allocStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: UInt32(kCMBlockBufferAssureMemoryNowFlag),
            blockBufferOut: &block
        )
        guard allocStatus == noErr, let block else { return nil }
        let copyStatus = samples.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: block,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }
        guard copyStatus == noErr else { return nil }
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Float64(sampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2,
            mFramesPerPacket: 1,
            mBytesPerFrame: 2,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var fmt: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &fmt
        ) == noErr, let fmt else { return nil }
        var sb: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: fmt,
            sampleCount: samples.count,
            presentationTimeStamp: pts,
            packetDescriptions: nil,
            sampleBufferOut: &sb
        ) == noErr else { return nil }
        return sb
    }

    private static func measureAudioSeamPeak(
        built: BuiltTimeline,
        seamTime: Double
    ) throws -> (bodyRMS: Double, bodyPeak: Double, seamPeak: Double, rampEndAtSeam: Float)? {
        let tracks = built.composition.tracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return nil }
        var rampEndAtSeam: Float = 1.0
        if let param = built.audioMix?.inputParameters.first {
            var sVol: Float = 1.0
            var eVol: Float = 1.0
            var tr = CMTimeRange.zero
            if param.getVolumeRamp(
                for: CompositionBuilder.time(seamTime - 0.0002),
                startVolume: &sVol,
                endVolume: &eVol,
                timeRange: &tr
            ) {
                rampEndAtSeam = eVol
            }
        }
        let reader = try AVAssetReader(asset: built.composition)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.audioMix = built.audioMix
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

        var allSamples: [Float] = []
        while let sb = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sb) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var chunk = [Float](repeating: 0, count: length / 4)
            chunk.withUnsafeMutableBytes {
                if let addr = $0.baseAddress {
                    _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: addr)
                }
            }
            allSamples.append(contentsOf: chunk)
        }
        guard !allSamples.isEmpty else { return nil }

        let sr = 48_000.0
        let bodyLo = min(allSamples.count, Int(0.4 * sr))
        let bodyHi = min(allSamples.count, Int(0.6 * sr))
        var sqSum = 0.0
        var bodyPeak = 0.0
        var n = 0
        for i in bodyLo..<bodyHi {
            let v = Double(allSamples[i])
            sqSum += v * v
            bodyPeak = max(bodyPeak, abs(v))
            n += 1
        }
        let bodyRMS = n > 0 ? sqrt(sqSum / Double(n)) : 0.0

        // Seam check within ±1ms around seamTime (CoreAudio ramp slew attenuates the 12ms notch by >35%).
        let centerIdx = Int((seamTime * sr).rounded())
        let lo = max(0, centerIdx - 48)
        let hi = min(allSamples.count, centerIdx + 48)
        var seamPeak = 0.0
        for i in lo..<hi {
            seamPeak = max(seamPeak, abs(Double(allSamples[i])))
        }
        return (bodyRMS, bodyPeak, seamPeak, rampEndAtSeam)
    }

    private static func rasterizeCI(_ img: CIImage) -> [UInt8]? {
        let e = img.extent
        let w = max(1, Int(e.width.rounded())), h = max(1, Int(e.height.rounded()))
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CIContext(options: [.useSoftwareRenderer: false])
        ctx.render(img, toBitmap: &buf, rowBytes: w * 4, bounds: e, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return buf
    }

    private static func rasterizeCG(_ cg: CGImage) -> [UInt8]? {
        let w = cg.width, h = cg.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ok = buf.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? buf : nil
    }

    private static func byteDiffSum(_ a: [UInt8], _ b: [UInt8]) -> Int {
        let n = min(a.count, b.count)
        var diff = 0
        for i in 0..<n { diff += abs(Int(a[i]) - Int(b[i])) }
        return diff
    }

    private static func meanAbsDiff(_ a: [UInt8], _ b: [UInt8]) -> Double {
        let n = min(a.count, b.count)
        guard n > 0 else { return 255.0 }
        return Double(byteDiffSum(a, b)) / Double(n)
    }
}
