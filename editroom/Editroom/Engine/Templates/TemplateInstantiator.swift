import AVFoundation
import CoreGraphics
import Foundation

struct TemplateSlotBinding: Codable, Sendable, Equatable {
    let slotId: String
    var assetId: UUID?
    var mediaPath: String?
    var text: String?

    init(slotId: String, assetId: UUID? = nil, mediaPath: String? = nil, text: String? = nil) {
        self.slotId = slotId
        self.assetId = assetId
        self.mediaPath = mediaPath
        self.text = text
    }
}

struct TemplateApplyRequest: Sendable {
    var templateId: String
    var bindings: [TemplateSlotBinding]
    var replaceExisting: Bool
    var checkRequiredAssets: Bool
    var turnId: String?

    init(
        templateId: String,
        bindings: [TemplateSlotBinding] = [],
        replaceExisting: Bool = false,
        checkRequiredAssets: Bool = true,
        turnId: String? = nil
    ) {
        self.templateId = templateId
        self.bindings = bindings
        self.replaceExisting = replaceExisting
        self.checkRequiredAssets = checkRequiredAssets
        self.turnId = turnId
    }
}

struct TemplateApplyResult: Codable, Sendable, Equatable {
    let templateId: String
    let templateName: String
    let turnId: String
    let revision: UInt64
    let placedClipIds: [UUID]
    let durationSec: Double
    let warnings: [String]
}

enum TemplateInstantiationError: LocalizedError, Equatable {
    case templateNotFound(String)
    case invalidTemplate(String)
    case missingRequiredAssets([String])
    case missingMediaForSlot(slotId: String, message: String)
    case lockedTargetTrack(String)

    var errorDescription: String? {
        switch self {
        case .templateNotFound(let id):
            return "Template not found in AssetRegistry: \(id)."
        case .invalidTemplate(let msg):
            return "Invalid template descriptor: \(msg)."
        case .missingRequiredAssets(let ids):
            return "Missing required assets in registry: \(ids.joined(separator: ", "))."
        case .missingMediaForSlot(let slotId, let message):
            return "Slot '\(slotId)' binding error: \(message)"
        case .lockedTargetTrack(let label):
            return "Cannot apply template onto locked track \(label)."
        }
    }
}

/// Deterministic slot-based template engine (`CP-2.1`, `specs/013`).
/// Executes full template assembly inside 1 transactional `AgentTurn` (`I1`).
enum TemplateInstantiator {
    @MainActor
    static func apply(
        _ request: TemplateApplyRequest,
        to model: EditorModel,
        draft: MCPDraft? = nil
    ) async throws -> TemplateApplyResult {
        let registry = try AssetRegistry.current()
        guard let detail = try await registry.detail(assetId: request.templateId),
              let template = detail.templateDescriptor else {
            throw TemplateInstantiationError.templateNotFound(request.templateId)
        }
        do {
            try template.validate()
        } catch {
            throw TemplateInstantiationError.invalidTemplate(error.localizedDescription)
        }

        // Verify required assets first so missing dependencies fail loudly before touching timeline.
        if request.checkRequiredAssets, !template.requiredAssetIds.isEmpty {
            var missing: [String] = []
            for reqId in template.requiredAssetIds {
                if try await registry.detail(assetId: reqId) == nil {
                    missing.append(reqId)
                }
            }
            if !missing.isEmpty {
                throw TemplateInstantiationError.missingRequiredAssets(missing)
            }
        }

        // Resolve LUT look string if any required/default LUT exists.
        var resolvedLUTLook: String? = nil
        for reqId in template.requiredAssetIds {
            if let assetDetail = try await registry.detail(assetId: reqId),
               assetDetail.record.entry.kind == .lut {
                resolvedLUTLook = Self.resolveLookName(detail: assetDetail, assetId: reqId)
                break
            }
        }

        // Map bindings by slotId & pre-import any local mediaPath BEFORE opening a turn.
        var bindingsBySlot: [String: TemplateSlotBinding] = [:]
        for b in request.bindings {
            bindingsBySlot[b.slotId] = b
        }

        var resolvedAssetsBySlot: [String: MediaAsset] = [:]
        let initialProject = draft?.project ?? model.project
        for slot in template.slots where slot.kind != .text {
            let binding = bindingsBySlot[slot.id]
            if let aid = binding?.assetId, let existing = initialProject.asset(aid) {
                resolvedAssetsBySlot[slot.id] = existing
                continue
            }
            if let rawPath = binding?.mediaPath?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawPath.isEmpty {
                let path = (rawPath as NSString).expandingTildeInPath
                if let already = initialProject.assets.first(where: { $0.path == path }) {
                    resolvedAssetsBySlot[slot.id] = already
                    continue
                }
                guard FileManager.default.fileExists(atPath: path) else {
                    throw TemplateInstantiationError.missingMediaForSlot(slotId: slot.id, message: "File does not exist at \(path).")
                }
                let url = URL(fileURLWithPath: path)
                let imported: [MediaAsset] = await withCheckedContinuation { cont in
                    model.importFiles([url], offerMatch: false) { cont.resume(returning: $0) }
                }
                guard let asset = imported.first else {
                    throw TemplateInstantiationError.missingMediaForSlot(slotId: slot.id, message: "Could not import media at \(path).")
                }
                draft?.addAsset(asset)
                resolvedAssetsBySlot[slot.id] = asset
                continue
            }
            // Fallback to compatible asset in current project library matching slot kind
            let matchingKind: MediaKind = (slot.kind == .audio) ? .audio : (slot.kind == .image ? .image : .video)
            if let autoPicked = initialProject.assets.first(where: { $0.kind == matchingKind }) {
                resolvedAssetsBySlot[slot.id] = autoPicked
            }
        }

        // Optional face center lookup for `.autoReframeFace` slots off MainActor prior to synchronous project mutation.
        var faceCenterBySlot: [String: CGPoint] = [:]
        for slot in template.slots where slot.fitPolicy == .autoReframeFace && slot.kind == .video {
            if let asset = resolvedAssetsBySlot[slot.id] {
                if let pt = await detectPrimaryFace(for: asset) {
                    faceCenterBySlot[slot.id] = pt
                }
            }
        }

        let managedTurnId = request.turnId ?? "tpl-\(UUID().uuidString.prefix(8).lowercased())"
        let startedLocalTurn: Bool
        let activeDraft: MCPDraft
        if let existingDraft = draft {
            startedLocalTurn = false
            activeDraft = existingDraft
        } else {
            try model.beginAgentTurn(turnId: managedTurnId, summary: "Apply template: \(template.name)")
            guard let active = model.activeAgentTurn else {
                throw TemplateInstantiationError.invalidTemplate("Could not open AgentTurn.")
            }
            startedLocalTurn = true
            activeDraft = active.draft
        }

        var placedIds: [UUID] = []
        var warnings: [String] = []
        var lockedTrackFailure: String? = nil

        activeDraft.apply([.change(nil, "Apply template: \(template.name)") { proj in
            // 1. Sequence dimensions & fps for projectBlueprint
            if template.category == .projectBlueprint {
                let dims = Self.dimensions(for: template.aspectRatio)
                proj.width = dims.width
                proj.height = dims.height
                if template.frameRate > 0 { proj.fps = template.frameRate }
            }

            // 2. Replace unlocked clips if requested, preserving locked clips byte-for-byte
            if request.replaceExisting {
                let lockedTracks = Set((proj.videoTracks + proj.audioTracks).filter(\.locked).map(\.id))
                proj.clips.removeAll { !$0.clipLocked && !lockedTracks.contains($0.trackID) }
            }

            func ensureVideoTrack(index: Int) -> UUID? {
                while proj.videoTracks.count <= index {
                    _ = proj.addTrack(.video)
                }
                let t = proj.videoTracks[index]
                if t.locked { return nil }
                return t.id
            }

            func ensureAudioTrack(index: Int) -> UUID? {
                let normalized = index >= 100 ? index - 100 : index
                while proj.audioTracks.count <= normalized {
                    _ = proj.addTrack(.audio)
                }
                let t = proj.audioTracks[normalized]
                if t.locked { return nil }
                return t.id
            }

            // Track cumulative ripple offsets keyed by nominal end timestamp in template time
            struct RippleShift {
                let fromTemplateTime: Double
                let delta: Double
            }
            var rippleShifts: [RippleShift] = []
            var maxVisualEnd: Double = template.defaultDurationSec

            func adjustedStart(_ nominalStart: Double) -> Double {
                var t = nominalStart
                for s in rippleShifts where nominalStart >= s.fromTemplateTime - 1e-6 {
                    t += s.delta
                }
                return max(0, proj.snapFrame(t))
            }

            // Sort slots deterministically; audio slots (.loopMedia) execute after visual slots so we know total span
            let sortedSlots = template.slots.sorted { a, b in
                let aLoopAudio = (a.kind == .audio && a.fitPolicy == .loopMedia) ? 1 : 0
                let bLoopAudio = (b.kind == .audio && b.fitPolicy == .loopMedia) ? 1 : 0
                if aLoopAudio != bLoopAudio { return aLoopAudio < bLoopAudio }
                if a.startTimeSec != b.startTimeSec { return a.startTimeSec < b.startTimeSec }
                return a.id < b.id
            }

            for slot in sortedSlots {
                let slotStart = adjustedStart(slot.startTimeSec)
                let nominalDur = (slot.fitPolicy == .stretchSlotToMedia)
                    ? slot.minDurationSec
                    : (slot.maxDurationSec ?? slot.minDurationSec)

                switch slot.kind {
                case .text:
                    guard let vTrack = ensureVideoTrack(index: max(1, slot.trackIndex)) else {
                        lockedTrackFailure = "V\(max(1, slot.trackIndex) + 1)"
                        return
                    }
                    let binding = bindingsBySlot[slot.id]
                    var textVal = binding?.text?.trimmingCharacters(in: .newlines) ?? slot.defaultText ?? slot.label
                    if let maxChars = slot.maxCharacters, maxChars > 0, textVal.count > maxChars {
                        textVal = String(textVal.prefix(maxChars))
                    }
                    let dur = max(1 / proj.fps, proj.snapFrame(nominalDur))
                    var clip = Clip(trackID: vTrack, kind: .text, start: slotStart, duration: dur)
                    clip.text.string = textVal
                    clip.text.size = proj.height > proj.width ? 78 : 96
                    clip.text.y = 0.80
                    proj.clips.append(clip)
                    proj.resolveOverlaps(keeping: [clip.id])
                    placedIds.append(clip.id)
                    maxVisualEnd = max(maxVisualEnd, clip.end)

                case .video, .image:
                    guard let vTrack = ensureVideoTrack(index: max(0, slot.trackIndex)) else {
                        lockedTrackFailure = "V\(max(0, slot.trackIndex) + 1)"
                        return
                    }
                    guard let asset = resolvedAssetsBySlot[slot.id] else {
                        warnings.append("No media bound for slot '\(slot.id)' (\(slot.label)).")
                        continue
                    }

                    let assetDur = asset.kind == .image ? nominalDur : max(1 / proj.fps, asset.duration)
                    var targetDur: Double
                    switch slot.fitPolicy {
                    case .trimToSlot, .autoReframeFace:
                        targetDur = min(assetDur, nominalDur)
                    case .stretchSlotToMedia:
                        let ceiling = slot.maxDurationSec ?? max(slot.minDurationSec, assetDur)
                        targetDur = max(slot.minDurationSec, min(ceiling, assetDur))
                        let delta = targetDur - nominalDur
                        if abs(delta) > 1e-4 {
                            rippleShifts.append(RippleShift(fromTemplateTime: slot.startTimeSec + nominalDur, delta: delta))
                        }
                    case .loopMedia:
                        targetDur = max(slot.minDurationSec, nominalDur)
                    }
                    targetDur = max(1 / proj.fps, proj.snapFrame(targetDur))

                    if slot.fitPolicy == .loopMedia && asset.kind == .video && assetDur > 1 / proj.fps && targetDur > assetDur + 1e-4 {
                        var cursor = slotStart
                        let targetEnd = slotStart + targetDur
                        while cursor < targetEnd - (0.5 / proj.fps) {
                            let pieceDur = min(assetDur, targetEnd - cursor)
                            var clip = Clip(trackID: vTrack, kind: .video, assetID: asset.id,
                                            start: proj.snapFrame(cursor), duration: proj.snapFrame(pieceDur), sourceStart: 0)
                            if let look = resolvedLUTLook {
                                clip.grade = ColorGrade(look: look, lookIntensity: 0.85)
                            }
                            proj.clips.append(clip)
                            proj.resolveOverlaps(keeping: [clip.id])
                            placedIds.append(clip.id)
                            cursor += pieceDur
                        }
                        maxVisualEnd = max(maxVisualEnd, targetEnd)
                    } else {
                        var clip = Clip(
                            trackID: vTrack,
                            kind: asset.kind == .image ? .image : .video,
                            assetID: asset.id,
                            start: slotStart,
                            duration: targetDur,
                            sourceStart: 0
                        )
                        if let look = resolvedLUTLook {
                            clip.grade = ColorGrade(look: look, lookIntensity: 0.85)
                        }
                        if slot.fitPolicy == .autoReframeFace, let face = faceCenterBySlot[slot.id] {
                            let dx = (0.5 - face.x).clamped(to: -0.35...0.35)
                            let dy = (0.45 - face.y).clamped(to: -0.25...0.25)
                            clip.transform = ClipTransform(scale: 1.08, x: dx, y: dy)
                        }
                        var keeping: Set<UUID> = [clip.id]
                        if asset.kind == .video, asset.hasAudio, let aTrack = ensureAudioTrack(index: 0) {
                            let link = UUID()
                            clip.linkID = link
                            var aClip = Clip(trackID: aTrack, kind: .audio, assetID: asset.id,
                                             start: slotStart, duration: targetDur, sourceStart: 0)
                            aClip.linkID = link
                            proj.clips.append(aClip)
                            keeping.insert(aClip.id)
                            placedIds.append(aClip.id)
                        }
                        proj.clips.append(clip)
                        proj.resolveOverlaps(keeping: keeping)
                        placedIds.append(clip.id)
                        maxVisualEnd = max(maxVisualEnd, clip.end)
                    }

                case .audio:
                    guard let aTrack = ensureAudioTrack(index: slot.trackIndex) else {
                        let aIdx = slot.trackIndex >= 100 ? (slot.trackIndex - 100) + 1 : slot.trackIndex + 1
                        lockedTrackFailure = "A\(aIdx)"
                        return
                    }
                    guard let asset = resolvedAssetsBySlot[slot.id] else {
                        warnings.append("No audio bound for slot '\(slot.id)' (\(slot.label)).")
                        continue
                    }
                    let assetDur = max(1 / proj.fps, asset.duration)
                    let desiredSpan: Double
                    switch slot.fitPolicy {
                    case .loopMedia:
                        desiredSpan = max(nominalDur, max(0.5, maxVisualEnd - slotStart))
                    case .stretchSlotToMedia:
                        let ceiling = slot.maxDurationSec ?? max(slot.minDurationSec, assetDur)
                        desiredSpan = max(slot.minDurationSec, min(ceiling, assetDur))
                        let delta = desiredSpan - nominalDur
                        if abs(delta) > 1e-4 {
                            rippleShifts.append(RippleShift(fromTemplateTime: slot.startTimeSec + nominalDur, delta: delta))
                        }
                    default:
                        desiredSpan = min(assetDur, nominalDur)
                    }

                    if slot.fitPolicy == .loopMedia && desiredSpan > assetDur + 1e-4 {
                        var cursor = slotStart
                        let targetEnd = slotStart + proj.snapFrame(desiredSpan)
                        while cursor < targetEnd - (0.5 / proj.fps) {
                            let pieceDur = max(1 / proj.fps, proj.snapFrame(min(assetDur, targetEnd - cursor)))
                            let clip = Clip(trackID: aTrack, kind: .audio, assetID: asset.id,
                                            start: proj.snapFrame(cursor), duration: pieceDur, sourceStart: 0)
                            proj.clips.append(clip)
                            proj.resolveOverlaps(keeping: [clip.id])
                            placedIds.append(clip.id)
                            cursor += pieceDur
                        }
                    } else {
                        let dur = max(1 / proj.fps, proj.snapFrame(desiredSpan))
                        let clip = Clip(trackID: aTrack, kind: .audio, assetID: asset.id,
                                        start: slotStart, duration: dur, sourceStart: 0)
                        proj.clips.append(clip)
                        proj.resolveOverlaps(keeping: [clip.id])
                        placedIds.append(clip.id)
                    }
                }
            }

            // 3. Fixed track items shifted by accumulated ripple offsets
            for item in template.fixedTrackItems {
                let start = adjustedStart(item.startTimeSec)
                let dur = max(1 / proj.fps, proj.snapFrame(item.durationSec))
                guard let vTrack = ensureVideoTrack(index: max(0, item.trackIndex)) else { continue }
                var textClip = Clip(trackID: vTrack, kind: .text, start: start, duration: dur)
                textClip.text.string = item.assetId
                proj.clips.append(textClip)
                proj.resolveOverlaps(keeping: [textClip.id])
                placedIds.append(textClip.id)
            }
        }])

        if let lockedLabel = lockedTrackFailure {
            if startedLocalTurn { _ = try? model.rollbackAgentTurn(turnId: managedTurnId) }
            throw TemplateInstantiationError.lockedTargetTrack(lockedLabel)
        }

        let rev: UInt64
        if startedLocalTurn {
            let commit = try model.commitAgentTurn(turnId: managedTurnId)
            rev = commit.revision
        } else {
            rev = model.revision
        }

        let finalProject = draft?.project ?? model.project
        return TemplateApplyResult(
            templateId: template.id,
            templateName: template.name,
            turnId: managedTurnId,
            revision: rev,
            placedClipIds: placedIds,
            durationSec: finalProject.duration,
            warnings: warnings
        )
    }

    private static func dimensions(for aspect: String) -> (width: Int, height: Int) {
        switch aspect.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "9:16": return (1080, 1920)
        case "1:1": return (1080, 1080)
        case "4:5": return (1080, 1350)
        default: return (1920, 1080)
        }
    }

    private static func resolveLookName(detail: AssetDetail, assetId: String) -> String {
        if let resolved = detail.resolvedFilePath, FileManager.default.fileExists(atPath: resolved) {
            return resolved
        }
        switch assetId {
        case "builtin:lut-warm-film": return "Warm film"
        case "builtin:lut-cool-cinema": return "Cool night"
        default: return "Film print"
        }
    }

    private static func detectPrimaryFace(for asset: MediaAsset) async -> CGPoint? {
        guard FileManager.default.fileExists(atPath: asset.path) else { return nil }
        let avAsset = AVURLAsset(url: asset.url)
        let gen = AVAssetImageGenerator(asset: avAsset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 480, height: 480)
        let t = CMTime(seconds: min(1.0, max(0.0, asset.duration * 0.25)), preferredTimescale: 600)
        guard let cg = try? await gen.image(at: t).image else { return nil }
        return AutoReframeEngine.detectFaceCenter(in: cg)
    }
}
