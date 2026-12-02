import Foundation

/// Builds stylized Keyword Callout text clips backed by `TextBackground` pills (`CP-3.2`).
enum KeywordCalloutBuilder {
    static func textStyle(for assetId: String, phrase: String = "ĐIỂM NHẤN") -> TextStyle {
        var style = TextStyle()
        style.string = phrase
        style.bold = true
        style.size = 92
        style.x = 0.5
        style.y = 0.24
        style.shadow = TextShadow(on: true, color: .black, opacity: 0.55, blur: 10, distance: 4)

        let key = assetId.lowercased()
        if key.contains("red") || key.contains("alert") {
            style.color = .white
            style.outline = nil
            style.background = TextBackground(
                on: true,
                color: RGBA(r: 0.90, g: 0.20, b: 0.18, a: 0.96),
                cornerRadius: 20,
                paddingX: 38,
                paddingY: 18,
                badgeStyle: "red_alert"
            )
        } else if key.contains("glass") || key.contains("dark") {
            style.color = .white
            style.outline = nil
            style.background = TextBackground(
                on: true,
                color: RGBA(r: 0.10, g: 0.12, b: 0.16, a: 0.86),
                cornerRadius: 24,
                paddingX: 40,
                paddingY: 20,
                badgeStyle: "dark_glass"
            )
        } else {
            style.color = RGBA(r: 0.08, g: 0.08, b: 0.10, a: 1.0)
            style.outline = nil
            style.background = TextBackground(
                on: true,
                color: RGBA(r: 0.99, g: 0.82, b: 0.14, a: 0.98),
                cornerRadius: 22,
                paddingX: 38,
                paddingY: 18,
                badgeStyle: "yellow_pill"
            )
        }
        return style
    }

    static func makeClip(assetId: String, trackID: UUID, start: Double, duration: Double = 2.0, phrase: String = "ĐIỂM NHẤN") -> Clip {
        var c = Clip(trackID: trackID, kind: .text, start: start, duration: duration)
        c.text = textStyle(for: assetId, phrase: phrase)
        return c
    }
}

/// Generates lightweight, zero-click 48 kHz stereo PCM WAV starter SFX files into `HybridStorage` when built-in seeds lack disk binaries.
enum ProceduralSFXSynthesizer {
    private struct Spec {
        let filename: String
        let duration: Double
        let peakOffset: Double
        let kind: String
    }

    private static let specs: [String: Spec] = [
        "builtin:sfx-whoosh": Spec(filename: "builtin_whoosh.wav", duration: 0.44, peakOffset: 0.22, kind: "whoosh"),
        "builtin:sfx-pop": Spec(filename: "builtin_pop.wav", duration: 0.20, peakOffset: 0.025, kind: "pop"),
        "builtin:sfx-riser": Spec(filename: "builtin_riser.wav", duration: 0.48, peakOffset: 0.43, kind: "riser"),
        "builtin:sfx-click": Spec(filename: "builtin_click.wav", duration: 0.12, peakOffset: 0.015, kind: "click"),
    ]

    static func peakOffsetSec(for assetIdOrTag: String) -> Double {
        let lower = assetIdOrTag.lowercased()
        if let exact = specs[lower] { return exact.peakOffset }
        if lower.contains("whoosh") { return 0.22 }
        if lower.contains("riser") { return 0.43 }
        if lower.contains("pop") { return 0.025 }
        return 0.015
    }

    @discardableResult
    static func ensureFile(for assetId: String) throws -> URL {
        let spec = specs[assetId] ?? specs["builtin:sfx-pop"]!
        let dir = HybridStorage.subdir("BuiltInSFX")
        let url = dir.appendingPathComponent(spec.filename)
        if FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        let sampleRate = 48_000
        let count = max(128, Int((spec.duration * Double(sampleRate)).rounded()))
        var stereo = [Int16](repeating: 0, count: count * 2)
        var rngState: UInt64 = 0x9E37_79B9_7F4A_7C15
        var lpState = 0.0

        func nextNoise() -> Double {
            rngState = rngState &* 6364136223846793005 &+ 1442695040888963407
            let val = Double((rngState >> 33) & 0xFFFF_FFFF) / Double(UInt32.max)
            return val * 2.0 - 1.0
        }

        for i in 0..<count {
            let t = Double(i) / Double(sampleRate)
            let norm = Double(i) / Double(max(1, count - 1))
            let sample: Double
            switch spec.kind {
            case "whoosh":
                let bell = sin(Double.pi * norm)
                let env = bell * bell
                let alpha = 0.05 + 0.35 * sin(Double.pi * norm)
                lpState += alpha * (nextNoise() - lpState)
                sample = (lpState * 0.7 + sin(2.0 * Double.pi * (120 + 240 * sin(Double.pi * norm)) * t) * 0.15) * env * 0.65
            case "riser":
                let env = pow(norm, 1.8) * (norm > 0.9 ? (1.0 - (norm - 0.9) / 0.1) : 1.0)
                let freq = 220.0 + 1320.0 * norm * norm
                sample = (sin(2.0 * Double.pi * freq * t) * 0.5 + sin(Double.pi * freq * t) * 0.25) * env * 0.55
            case "pop":
                let env = exp(-norm * 10.0) * sin(min(1.0, norm * 25.0) * Double.pi * 0.5)
                let freq = 620.0 * exp(-norm * 3.5) + 140.0
                sample = sin(2.0 * Double.pi * freq * t) * env * 0.72
            default:
                let env = exp(-norm * 18.0) * sin(min(1.0, norm * 40.0) * Double.pi * 0.5)
                sample = (sin(2.0 * Double.pi * 1800.0 * t) * 0.5 + nextNoise() * 0.25) * env * 0.65
            }
            let q = Int16(max(-32767.0, min(32767.0, sample * 32767.0)))
            stereo[i * 2] = q
            stereo[i * 2 + 1] = q
        }

        let wavData = encodeStereoPCM16WAV(samples: stereo, sampleRate: sampleRate)
        try HybridStorage.writeAtomicVerified(wavData, to: url)
        return url
    }

    private static func encodeStereoPCM16WAV(samples: [Int16], sampleRate: Int) -> Data {
        let dataBytes = samples.count * MemoryLayout<Int16>.size
        let header = AudioVAD.wavHeader(
            pcmByteCount: UInt32(dataBytes),
            sampleRate: UInt32(sampleRate),
            channels: 2,
            bitsPerSample: 16
        )
        var data = Data(capacity: 44 + dataBytes)
        data.append(header)
        samples.withUnsafeBufferPointer { buf in
            if let base = buf.baseAddress {
                let raw = UnsafeBufferPointer(
                    start: UnsafeRawPointer(base).assumingMemoryBound(to: UInt8.self),
                    count: dataBytes
                )
                data.append(contentsOf: raw)
            }
        }
        return data
    }
}

struct AutoSFXPlacement: Sendable, Equatable {
    let eventTime: Double
    let anchorTime: Double
    let clipStart: Double
    let tag: String
    let assetID: String
    var alignmentErrorMs: Double { abs(anchorTime - eventTime) * 1000.0 }
}

struct AutoSFXResult: Sendable {
    let placedCount: Int
    let placements: [AutoSFXPlacement]
    let missingTags: [String]
}

/// Automatically aligns `AssetRegistry` SFX clips to timeline transitions, callouts & punch-ins (`< 50ms`, `CP-3.2`).
enum AutoSFXEngine {
    static func preferredTag(for transitionKind: TransitionKind) -> String {
        switch transitionKind {
        case .whipPan, .slidePush: return "whoosh"
        case .exposureFlash, .zoomBlur: return "riser"
        case .dissolve, .dipToBlack, .wipe: return "click"
        }
    }

    @MainActor
    static func apply(
        to model: EditorModel,
        gainDB: Double = -8.0,
        registry: AssetRegistry? = nil
    ) async -> AutoSFXResult {
        let projSnapshot = model.project
        var anchors: [(time: Double, tag: String)] = []

        for clip in projSnapshot.clips {
            if let tr = clip.transitionIn, clip.kind != .audio, projSnapshot.previous(touching: clip) != nil {
                anchors.append((clip.start, preferredTag(for: tr.kind)))
            } else if clip.kind == .text && clip.text.showsBackground {
                anchors.append((clip.start, "pop"))
            } else if clip.transform?.zoom != nil {
                anchors.append((clip.start, "pop"))
            }
        }
        guard !anchors.isEmpty else {
            return AutoSFXResult(placedCount: 0, placements: [], missingTags: [])
        }
        anchors.sort { $0.time < $1.time }

        let targetReg: AssetRegistry
        do {
            targetReg = try registry ?? AssetRegistry.current()
        } catch {
            return AutoSFXResult(placedCount: 0, placements: [], missingTags: Array(Set(anchors.map(\.tag))).sorted())
        }

        var resolvedByTag: [String: (assetID: String, url: URL, peakOffset: Double)] = [:]
        var missingTags = Set<String>()

        for tag in Set(anchors.map(\.tag)) {
            let hits = (try? await targetReg.search(AssetSearchQuery(query: tag, kind: .sfx, limit: 4))) ?? []
            var picked: (assetID: String, url: URL, peakOffset: Double)?
            for rec in hits {
                if let detail = try? await targetReg.detail(assetId: rec.id),
                   let diskPath = detail.resolvedFilePath,
                   FileManager.default.fileExists(atPath: diskPath) {
                    picked = (rec.id, URL(fileURLWithPath: diskPath), ProceduralSFXSynthesizer.peakOffsetSec(for: tag))
                    break
                }
                if rec.packRootPath == "builtin",
                   let synthURL = try? ProceduralSFXSynthesizer.ensureFile(for: rec.id) {
                    picked = (rec.id, synthURL, ProceduralSFXSynthesizer.peakOffsetSec(for: rec.id))
                    break
                }
            }
            if let picked {
                resolvedByTag[tag] = picked
            } else {
                missingTags.insert(tag)
            }
        }

        // Choose or create an unlocked dedicated SFX audio track (preferring last non-V1-linked audio track).
        let existingTrack = projSnapshot.audioTracks.last(where: { !$0.locked })?.id
        var importedAssetsByPath: [String: MediaAsset] = [:]
        for resolved in resolvedByTag.values where importedAssetsByPath[resolved.url.path] == nil {
            if let existing = projSnapshot.assets.first(where: { $0.path == resolved.url.path }) {
                importedAssetsByPath[resolved.url.path] = existing
            } else {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    model.importFiles([resolved.url], offerMatch: false) { added in
                        if let asset = added.first {
                            importedAssetsByPath[resolved.url.path] = asset
                        }
                        cont.resume()
                    }
                }
            }
        }

        var placements: [AutoSFXPlacement] = []
        let clampedGain = min(6.0, max(-36.0, gainDB))

        model.mutate { proj in
            let sfxTrackID: UUID = {
                if let existingTrack, let track = proj.track(existingTrack), !track.locked {
                    return existingTrack
                }
                return proj.addTrack(.audio)
            }()

            let existingSFXStarts = proj.clips
                .filter { $0.trackID == sfxTrackID && $0.kind == .audio }
                .map { $0.start + ProceduralSFXSynthesizer.peakOffsetSec(for: proj.asset($0.assetID)?.name ?? "click") }

            var placedTimes = existingSFXStarts
            for anchor in anchors {
                guard let resolved = resolvedByTag[anchor.tag],
                      let mediaAsset = importedAssetsByPath[resolved.url.path] else { continue }
                if placedTimes.contains(where: { abs($0 - anchor.time) < 0.15 }) {
                    continue
                }

                let desiredStart = anchor.time - resolved.peakOffset
                let clipStart = max(0.0, desiredStart)
                let srcStart = desiredStart < 0.0 ? -desiredStart : 0.0
                let rawDur = max(0.08, mediaAsset.duration - srcStart)
                let anchorPlaced = clipStart + (resolved.peakOffset - srcStart)

                var sfxClip = Clip(
                    trackID: sfxTrackID,
                    kind: .audio,
                    assetID: mediaAsset.id,
                    start: clipStart,
                    duration: rawDur,
                    sourceStart: srcStart
                )
                sfxClip.gainDB = clampedGain
                sfxClip.fadeIn = min(0.012, rawDur * 0.25)
                sfxClip.fadeOut = min(0.025, rawDur * 0.30)
                sfxClip.fadeInCurve = .smooth
                sfxClip.fadeOutCurve = .smooth
                proj.clips.append(sfxClip)
                placedTimes.append(anchorPlaced)

                placements.append(AutoSFXPlacement(
                    eventTime: anchor.time,
                    anchorTime: anchorPlaced,
                    clipStart: clipStart,
                    tag: anchor.tag,
                    assetID: resolved.assetID
                ))
            }
        }

        return AutoSFXResult(
            placedCount: placements.count,
            placements: placements,
            missingTags: missingTags.sorted()
        )
    }

    /// Synthesizes missing SFX tags via `StableAudioOpenProvider` (`CP-3.3`) into `AssetRegistry` so subsequent `AutoSFXEngine.apply` hits local assets cleanly.
    @MainActor
    static func generateMissingSFX(
        tags: [String],
        model: EditorModel,
        comfyPrefs: ComfyConnectionPrefs? = nil
    ) async -> [SFXGenerationResult] {
        var created: [SFXGenerationResult] = []
        let projectFile = model.fileURL
        for tag in tags {
            let prompt = promptForTag(tag)
            let req = SFXGenerationRequest(
                prompt: prompt,
                durationSec: tag == "riser" ? 2.0 : 1.5,
                tags: [tag, "tieng-dong", "auto-sfx"],
                projectFileURL: projectFile,
                projectID: nil,
                comfyPrefsOverride: comfyPrefs
            )
            if let res = try? await StableAudioOpenProvider.shared.generate(request: req) {
                created.append(res)
            }
        }
        return created
    }

    private static func promptForTag(_ tag: String) -> String {
        switch tag.lowercased() {
        case "whoosh": "Crisp cinematic swoosh transition sound effect, 44.1kHz stereo"
        case "riser": "Clean tension builder riser transition whoosh, 44.1kHz stereo"
        case "pop": "Snappy warm UI pop highlight callout sound effect, 44.1kHz stereo"
        default: "Clean short tactile \(tag) transition sound effect, 44.1kHz stereo"
        }
    }
}
