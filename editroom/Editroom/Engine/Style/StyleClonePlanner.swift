import Foundation

struct StyleCloneApplyResult: Codable, Sendable, Equatable {
    let planId: String
    let turnId: String
    let revision: UInt64
    let appliedRegionIds: [String]
    let preservedLockedClipIds: [UUID]
    let affectedClipIds: [UUID]
    let proposals: [StyleDiffRegion]
}

enum StyleCloneError: LocalizedError, Equatable {
    case styleNotFound(String)
    case planNotFound(String)
    case noValidRegions
    case invalidProfile(String)

    var errorDescription: String? {
        switch self {
        case .styleNotFound(let id): return "StyleProfile not found in AssetRegistry: \(id)."
        case .planNotFound(let id): return "StyleClonePlan not found in cache: \(id). Call plan_style_clone first."
        case .noValidRegions: return "StyleClonePlan has no approved regions to apply."
        case .invalidProfile(let msg): return "Invalid StyleProfile: \(msg)"
        }
    }
}

/// 5-layer controlled Style Clone planner & single-`AgentTurn` applicator (`CP-2.2`, `specs/013`).
/// Guarantees zero mutations during `plan()`, strict `Clip.isLocked` + `Track.locked` byte-for-byte
/// preservation, linear `0% -> 50% -> 100%` intensity scaling, and single-Undo commit (`I1`).
enum StyleClonePlanner {
    // MARK: - Resolve StyleProfile

    static func resolveStyleProfile(styleId: String, registry: AssetRegistry) async throws -> (assetId: String, profile: StyleProfile, packRoot: String) {
        if let detail = try await registry.detail(assetId: styleId),
           detail.record.entry.kind == .styleProfile {
            if let profile = loadProfile(detail: detail) {
                return (detail.record.id, profile, detail.record.packRootPath)
            }
        }

        // Also match either `StyleProfile.id` UUID or packId across registered styles
        let allStyles = try await registry.search(AssetSearchQuery(query: "", kind: .styleProfile, limit: 100))
        for rec in allStyles {
            if rec.packId == styleId || rec.id == styleId {
                if let detail = try await registry.detail(assetId: rec.id),
                   let profile = loadProfile(detail: detail) {
                    return (rec.id, profile, rec.packRootPath)
                }
            }
            if let detail = try await registry.detail(assetId: rec.id),
               let profile = loadProfile(detail: detail),
               profile.id.uuidString.caseInsensitiveCompare(styleId) == .orderedSame {
                return (rec.id, profile, rec.packRootPath)
            }
        }

        throw StyleCloneError.styleNotFound(styleId)
    }

    private static func loadProfile(detail: AssetDetail) -> StyleProfile? {
        let candidatePaths = [
            detail.resolvedFilePath,
            URL(fileURLWithPath: detail.record.packRootPath).appendingPathComponent("style.json").path,
        ].compactMap { $0 }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for path in candidatePaths where FileManager.default.fileExists(atPath: path) {
            if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
               let profile = try? decoder.decode(StyleProfile.self, from: data) {
                return profile
            }
        }
        return nil
    }

    // MARK: - Dry-Run Plan (`0` Timeline Mutations)

    static func plan(
        styleId: String,
        project: Project,
        revision: UInt64,
        intensity: StyleCloneIntensity,
        registry: AssetRegistry
    ) async throws -> StyleClonePlan {
        let (styleAssetId, profile, _) = try await resolveStyleProfile(styleId: styleId, registry: registry)
        do {
            try profile.validate()
        } catch {
            throw StyleCloneError.invalidProfile(error.localizedDescription)
        }

        let lockedClips = project.clips.filter { project.isClipLocked($0) }.map(\.id)
        let v1Id = project.videoTracks.first?.id
        let v1Locked = v1Id.map { project.isLocked($0) } ?? true
        let unlockedV1Clips = project.clips
            .filter { $0.trackID == v1Id && ($0.kind == .video || $0.kind == .image) && !project.isClipLocked($0) }
            .sorted { $0.start < $1.start }

        var regions: [StyleDiffRegion] = []
        let minCutLen = max(0.35, 2.0 / max(1.0, project.fps))

        // Layer 1: V1 Pacing cuts & subtle punch-in zoom
        var proposedCuts = 0
        let punchInScale = 1.0 + max(0.0, profile.pacing.punchInZoomRatio - 1.0) * intensity.pacing
        if intensity.pacing > 0.001, !v1Locked, !unlockedV1Clips.isEmpty {
            var candidateCutTimes: [(clipId: UUID, time: Double, spanEnd: Double)] = []
            for clip in unlockedV1Clips {
                let isHook = clip.start < profile.pacing.hookDurationSec
                let targetASL = max(0.4, isHook ? profile.pacing.hookASLSec : profile.pacing.bodyASLSec)
                let maxSplits = Int(floor(clip.duration / max(targetASL, minCutLen))) - 1
                if maxSplits > 0 {
                    for idx in 1...maxSplits {
                        let t = project.snapFrame(clip.start + Double(idx) * (clip.duration / Double(maxSplits + 1)))
                        if t > clip.start + minCutLen * 0.5 && t < clip.end - minCutLen * 0.5 {
                            candidateCutTimes.append((clip.id, t, min(clip.end, t + targetASL)))
                        }
                    }
                }
            }
            if !candidateCutTimes.isEmpty {
                let want = max(1, Int((Double(candidateCutTimes.count) * intensity.pacing).rounded()))
                let step = Double(candidateCutTimes.count) / Double(want)
                var chosenIndices = Set<Int>()
                for k in 0..<want {
                    let idx = min(candidateCutTimes.count - 1, Int(Double(k) * step))
                    if chosenIndices.insert(idx).inserted {
                        let item = candidateCutTimes[idx]
                        proposedCuts += 1
                        regions.append(StyleDiffRegion(
                            id: "pacing-\(proposedCuts)",
                            kind: .pacingCut,
                            trackLabel: "V1",
                            startSec: item.time,
                            endSec: item.spanEnd,
                            summary: String(format: "Cut V1 at %.2fs (punch-in %.2fx)", item.time, punchInScale),
                            targetClipId: item.clipId,
                            approved: true,
                            parameters: ["cut_time": item.time, "punch_in_scale": punchInScale]
                        ))
                    }
                }
            } else if let firstV1 = unlockedV1Clips.first, punchInScale > 1.005 {
                regions.append(StyleDiffRegion(
                    id: "pacing-zoom-1",
                    kind: .pacingCut,
                    trackLabel: "V1",
                    startSec: firstV1.start,
                    endSec: firstV1.end,
                    summary: String(format: "Punch-in zoom %.2fx on V1", punchInScale),
                    targetClipId: firstV1.id,
                    approved: true,
                    parameters: ["punch_in_scale": punchInScale]
                ))
            }
        }

        // Layer 2: V2 B-Roll 3-Tier (Local FTS5 / Registry -> Stock Proposal -> ComfyUI Proposal; 0 network calls)
        var proposedBRoll = 0
        if intensity.broll > 0.001, profile.brollRules.coverageRatio > 0.01, !unlockedV1Clips.isEmpty {
            let unlockedDuration = unlockedV1Clips.reduce(0.0) { $0 + $1.duration }
            let insertDur = max(0.8, min(4.0, profile.brollRules.avgInsertDurationSec))
            let desiredCount = max(0, Int(((unlockedDuration * profile.brollRules.coverageRatio * intensity.broll) / insertDur).rounded()))
            let localHits = (try? (try? BRollFTSIndex())?.listRecent(limit: 12)) ?? []
            let localAssets = try await registry.search(AssetSearchQuery(query: "", kind: .mediaVideo, limit: 12))
            let totalUnlockedEnd = unlockedV1Clips.map(\.end).max() ?? unlockedDuration

            if desiredCount > 0 {
                let strideSec = max(insertDur, unlockedDuration / Double(desiredCount))
                for idx in 0..<desiredCount {
                    let start = project.snapFrame(min(max(0, totalUnlockedEnd - insertDur), Double(idx) * strideSec + 0.5))
                    let end = project.snapFrame(min(totalUnlockedEnd, start + insertDur))
                    guard end - start >= 0.35 else { continue }
                    // Skip any window whose V1 base clip or V2 target is locked
                    if project.videoTracks.count > 1, project.isLocked(project.videoTracks[1].id) { continue }

                    proposedBRoll += 1
                    var meta: [String: String] = [:]
                    let tierLabel: String
                    if idx < localHits.count {
                        tierLabel = "Tier 1 Local (\(localHits[idx].assetName))"
                        meta["tier"] = "tier1_local"
                        meta["path"] = localHits[idx].assetPath
                        meta["source_start"] = String(format: "%.3f", localHits[idx].startSec)
                    } else if idx < localAssets.count,
                              let detail = try? await registry.detail(assetId: localAssets[idx].id),
                              let path = detail.resolvedFilePath {
                        tierLabel = "Tier 1 Vault (\(localAssets[idx].entry.name))"
                        meta["tier"] = "tier1_local"
                        meta["path"] = path
                        meta["source_start"] = "0"
                    } else if idx % 2 == 0 {
                        let topic = profile.brollRules.semanticGuidelines.first ?? profile.name
                        tierLabel = "Tier 2 Stock proposal: \(topic)"
                        meta["tier"] = "tier2_stock_proposal"
                        meta["query"] = topic
                    } else {
                        let topic = profile.brollRules.semanticGuidelines.first ?? profile.name
                        tierLabel = "Tier 3 ComfyUI proposal: \(topic)"
                        meta["tier"] = "tier3_comfyui_proposal"
                        meta["prompt"] = topic
                    }

                    regions.append(StyleDiffRegion(
                        id: "broll-\(proposedBRoll)",
                        kind: .brollInsert,
                        trackLabel: "V2",
                        startSec: start,
                        endSec: end,
                        summary: tierLabel,
                        approved: true,
                        parameters: ["duration": end - start],
                        metadata: meta
                    ))
                }
            }
        }

        // Layer 3: Color / LUT Grade scaled linearly by `intensity.color`
        let effectiveLookIntensity = (intensity.color).clamped(to: 0.0...1.0)
        if intensity.color > 0.001 {
            let unlockedVisual = project.clips
                .filter { $0.kind != .audio && $0.kind != .text && !project.isClipLocked($0) }
                .sorted { $0.start < $1.start }
            let lutPath: String?
            if let lutId = profile.color.lutAssetId,
               let lutDetail = try? await registry.detail(assetId: lutId) {
                lutPath = lutDetail.resolvedFilePath
            } else {
                lutPath = nil
            }
            let exposure = profile.color.exposureOffsetEV * intensity.color
            let contrast = (profile.color.contrast - 1.0) * 50.0 * intensity.color
            let saturation = (profile.color.saturation - 1.0) * 100.0 * intensity.color
            let tempShift = (profile.color.temperatureKelvinShift / 100.0) * intensity.color

            for (idx, clip) in unlockedVisual.enumerated() {
                var meta: [String: String] = [:]
                if let lutPath { meta["look"] = lutPath }
                else if let lutId = profile.color.lutAssetId { meta["look_id"] = lutId }
                regions.append(StyleDiffRegion(
                    id: "color-\(idx + 1)",
                    kind: .colorGrade,
                    trackLabel: trackName(for: clip.trackID, in: project),
                    startSec: clip.start,
                    endSec: clip.end,
                    summary: String(format: "Color Grade (%.0f%% LUT intensity)", effectiveLookIntensity * 100.0),
                    targetClipId: clip.id,
                    approved: true,
                    parameters: [
                        "look_intensity": effectiveLookIntensity,
                        "exposure": exposure,
                        "contrast": contrast,
                        "saturation": saturation,
                        "temperature": tempShift,
                    ],
                    metadata: meta
                ))
            }
        }

        // Layer 4: Captions scaled by `intensity.captions`
        let baseY = 0.78
        let effectiveCapY = baseY + (profile.captions.normalizedYPosition - baseY) * intensity.captions
        let presetSize: Double = profile.captions.mode == .wordByWordKaraoke ? 76.0 : (profile.captions.mode == .keywordCallout ? 82.0 : 66.0)
        let effectiveCapSize = 64.0 + (presetSize - 64.0) * intensity.captions
        if intensity.captions > 0.001, profile.captions.enabled {
            let capEnd = max(1.0, project.duration)
            regions.append(StyleDiffRegion(
                id: "captions-1",
                kind: .captionStyle,
                trackLabel: "Captions",
                startSec: 0,
                endSec: capEnd,
                summary: String(format: "Captions %@ (Y=%.2f, %.0fpt)", profile.captions.mode.rawValue, effectiveCapY, effectiveCapSize),
                approved: true,
                parameters: [
                    "y": effectiveCapY,
                    "size": effectiveCapSize,
                    "max_words": Double(max(1, profile.captions.maxWordsPerLine)),
                ],
                metadata: [
                    "mode": profile.captions.mode.rawValue,
                    "highlight_hex": profile.captions.highlightHexColor,
                ]
            ))
        }

        // Layer 5: Audio & BGM Ducking scaled linearly by `intensity.audio`
        let effectiveDuckDB = (profile.audio.bgmDuckingDeltaDB * intensity.audio).clamped(to: -36.0...0.0)
        if intensity.audio > 0.001 {
            let unlockedAudio = project.clips
                .filter { $0.kind == .audio && !project.isClipLocked($0) }
                .sorted { $0.start < $1.start }
            let microFadeSec = (Double(profile.audio.microCrossfadeMs) / 1000.0) * intensity.audio
            for (idx, clip) in unlockedAudio.enumerated() {
                regions.append(StyleDiffRegion(
                    id: "audio-\(idx + 1)",
                    kind: .audioDuck,
                    trackLabel: trackName(for: clip.trackID, in: project),
                    startSec: clip.start,
                    endSec: clip.end,
                    summary: String(format: "Audio Duck %.1f dB, fade %.0fms", effectiveDuckDB, microFadeSec * 1000.0),
                    targetClipId: clip.id,
                    approved: true,
                    parameters: [
                        "duck_db": effectiveDuckDB,
                        "micro_fade_sec": microFadeSec,
                    ]
                ))
            }
        }

        let plan = StyleClonePlan(
            styleAssetId: styleAssetId,
            styleName: profile.name,
            baseRevision: revision,
            intensity: intensity,
            lockedClipIds: lockedClips,
            regions: regions,
            summaryMetrics: StyleCloneSummaryMetrics(
                proposedCuts: proposedCuts,
                proposedBRollCount: proposedBRoll,
                effectiveLookIntensity: effectiveLookIntensity,
                effectiveDuckDB: effectiveDuckDB,
                effectiveCaptionPositionY: effectiveCapY,
                effectiveCaptionSize: effectiveCapSize,
                punchInScale: punchInScale
            )
        )
        StyleClonePlanStore.shared.store(plan)
        return plan
    }

    // MARK: - Single-AgentTurn Execution (`1 Undo Step`)

    @MainActor
    static func apply(
        plan: StyleClonePlan,
        approvedRegionIds: Set<String>? = nil,
        to model: EditorModel,
        draft: MCPDraft? = nil
    ) async throws -> StyleCloneApplyResult {
        let activeRegions = plan.regions.filter { region in
            if let filter = approvedRegionIds {
                return filter.contains(region.id)
            }
            return region.approved
        }
        guard !activeRegions.isEmpty else {
            throw StyleCloneError.noValidRegions
        }

        // Pre-import any Tier 1 local B-Roll files BEFORE opening AgentTurn so library state is clean
        var brollAssetByPath: [String: MediaAsset] = [:]
        let initialProject = draft?.project ?? model.project
        for region in activeRegions where region.kind == .brollInsert {
            guard region.metadata["tier"] == "tier1_local",
                  let path = region.metadata["path"],
                  FileManager.default.fileExists(atPath: path) else { continue }
            if let existing = initialProject.assets.first(where: { $0.path == path }) {
                brollAssetByPath[path] = existing
                continue
            }
            let url = URL(fileURLWithPath: path)
            let imported: [MediaAsset] = await withCheckedContinuation { cont in
                model.importFiles([url], offerMatch: false) { cont.resume(returning: $0) }
            }
            if let a = imported.first {
                draft?.addAsset(a)
                brollAssetByPath[path] = a
            }
        }

        let lockedBaseline = Dictionary(
            initialProject.clips.filter { initialProject.isClipLocked($0) }.map { ($0.id, $0) },
            uniquingKeysWith: { a, _ in a }
        )

        let turnId = "clone-\(UUID().uuidString.prefix(8).lowercased())"
        let startedLocalTurn: Bool
        let targetDraft: MCPDraft
        if let existingDraft = draft {
            startedLocalTurn = false
            targetDraft = existingDraft
        } else {
            try model.beginAgentTurn(turnId: turnId, summary: "Clone style: \(plan.styleName)")
            guard let active = model.activeAgentTurn else {
                throw StyleCloneError.noValidRegions
            }
            startedLocalTurn = true
            targetDraft = active.draft
        }

        var proposals: [StyleDiffRegion] = []
        var appliedIds: [String] = []

        targetDraft.apply([.change(nil, "Clone style: \(plan.styleName)") { proj in
            // 1. Apply Color Grade on UNLOCKED clips first so subsequent splits inherit grade cleanly
            let colorRegions = activeRegions.filter { $0.kind == .colorGrade }
            for region in colorRegions {
                guard let cid = region.targetClipId,
                      let idx = proj.index(of: cid),
                      !proj.isClipLocked(proj.clips[idx]) else { continue }
                var g = proj.clips[idx].grade ?? ColorGrade()
                if let lookPath = region.metadata["look"] {
                    g.look = lookPath
                } else if let lookId = region.metadata["look_id"] {
                    switch lookId {
                    case "builtin:lut-warm-film": g.look = "Warm film"
                    case "builtin:lut-cool-cinema": g.look = "Cool night"
                    default: break
                    }
                }
                if let li = region.parameters["look_intensity"] { g.lookIntensity = li }
                if let exp = region.parameters["exposure"] { g.exposure = exp.clamped(to: -2...2) }
                if let con = region.parameters["contrast"] { g.contrast = con.clamped(to: -50...50) }
                if let sat = region.parameters["saturation"] { g.saturation = sat.clamped(to: -100...100) }
                if let tmp = region.parameters["temperature"] { g.temperature = tmp.clamped(to: -50...50) }
                g.off = false
                proj.clips[idx].grade = g
                appliedIds.append(region.id)
            }

            // 2. Pacing cuts & punch-in zoom on UNLOCKED clips only
            let pacingRegions = activeRegions.filter { $0.kind == .pacingCut }
            let cutTimes = pacingRegions.compactMap { $0.parameters["cut_time"] }.sorted(by: >)
            if let punchScale = pacingRegions.first?.parameters["punch_in_scale"], punchScale > 1.005 {
                for i in proj.clips.indices where !proj.isClipLocked(proj.clips[i]) && proj.clips[i].isTransformable {
                    if let v1 = proj.videoTracks.first?.id, proj.clips[i].trackID == v1 {
                        var tf = proj.clips[i].transform ?? ClipTransform()
                        tf.scale = max(tf.scale, punchScale)
                        proj.clips[i].transform = tf
                    }
                }
            }
            for t in cutTimes {
                let candidates = proj.clips.filter {
                    !proj.isClipLocked($0)
                        && $0.trackID == proj.videoTracks.first?.id
                        && t > $0.start + 0.5 / proj.fps
                        && t < $0.end - 0.5 / proj.fps
                }
                if !candidates.isEmpty {
                    let group = proj.unlocked(proj.linked(Set(candidates.map(\.id))))
                    _ = proj.split(ids: group, at: t)
                }
            }
            appliedIds.append(contentsOf: pacingRegions.map(\.id))

            // 3. B-Roll local inserts + external Tier 2/3 proposals
            for region in activeRegions where region.kind == .brollInsert {
                if region.metadata["tier"] == "tier1_local",
                   let path = region.metadata["path"],
                   let asset = brollAssetByPath[path] {
                    let srcStart = Double(region.metadata["source_start"] ?? "0") ?? 0
                    let dur = max(1 / proj.fps, proj.snapFrame(region.endSec - region.startSec))
                    let trackId: UUID
                    if let free = proj.videoTracks.dropFirst().first(where: { !$0.locked }) {
                        trackId = free.id
                    } else {
                        trackId = proj.addTrack(.video)
                    }
                    let brollClip = Clip(
                        trackID: trackId,
                        kind: asset.kind == .image ? .image : .video,
                        assetID: asset.id,
                        start: proj.snapFrame(region.startSec),
                        duration: dur,
                        sourceStart: asset.kind == .image ? 0 : srcStart
                    )
                    proj.clips.append(brollClip)
                    proj.resolveOverlaps(keeping: [brollClip.id])
                    appliedIds.append(region.id)
                } else {
                    proposals.append(region)
                    appliedIds.append(region.id)
                }
            }

            // 4. Captions
            if let capRegion = activeRegions.first(where: { $0.kind == .captionStyle }) {
                let presetName = capRegion.metadata["mode"] == CaptionSyncMode.keywordCallout.rawValue ? "capcut_yellow" : "karaoke_pill"
                var capTrack = proj.captions ?? CaptionTrack()
                if let preset = CaptionPreset.from(presetName) {
                    capTrack.style.apply(preset: preset)
                }
                if let y = capRegion.parameters["y"] { capTrack.style.y = y.clamped(to: 0.1...0.95) }
                if let sz = capRegion.parameters["size"] { capTrack.style.size = sz.clamped(to: CaptionStyle.sizeRange) }
                if let mw = capRegion.parameters["max_words"] { capTrack.style.maxWordsPerLine = max(1, min(8, Int(mw.rounded()))) }
                // Ensure Project.sanitize() preserves CaptionTrack when audio/video clips exist
                let hasCaptioned = proj.clips.contains { $0.captioned == true }
                if !hasCaptioned {
                    for i in proj.clips.indices where !proj.isClipLocked(proj.clips[i]) && proj.clips[i].kind != .image && proj.clips[i].kind != .solid {
                        proj.clips[i].captioned = true
                    }
                }
                if proj.clips.contains(where: { $0.captioned == true }) {
                    proj.captions = capTrack
                }
                appliedIds.append(capRegion.id)
            }

            // 5. Audio Ducking & micro-fade on UNLOCKED audio
            let audioRegions = activeRegions.filter { $0.kind == .audioDuck }
            if !audioRegions.isEmpty {
                let duckDB = audioRegions[0].parameters["duck_db"] ?? -12.0
                if proj.audioTracks.count >= 2, !proj.audioTracks[1].locked {
                    proj.audioTracks[1].duckUnder = proj.audioTracks[0].id
                    proj.audioTracks[1].duckDB = duckDB
                }
                for region in audioRegions {
                    guard let cid = region.targetClipId,
                          let idx = proj.index(of: cid),
                          !proj.isClipLocked(proj.clips[idx]) else { continue }
                    let fade = min(0.05, max(0.0, region.parameters["micro_fade_sec"] ?? 0.012))
                    if fade > 0 {
                        proj.clips[idx].fadeIn = max(proj.clips[idx].fadeIn, fade)
                        proj.clips[idx].fadeOut = max(proj.clips[idx].fadeOut, fade)
                        proj.clips[idx].clampFades()
                    }
                    appliedIds.append(region.id)
                }
            }

            // Defense-in-depth: restore any locked clip byte-for-byte if touched indirectly
            for (lockedId, original) in lockedBaseline {
                if let idx = proj.index(of: lockedId) {
                    proj.clips[idx] = original
                } else {
                    proj.clips.append(original)
                }
            }
        }])

        let rev: UInt64
        let affected: [UUID]
        if startedLocalTurn {
            let commit = try model.commitAgentTurn(turnId: turnId)
            rev = commit.revision
            affected = commit.affectedClipIds
        } else {
            rev = model.revision
            affected = diffAffectedClipIds(before: initialProject, after: targetDraft.project)
        }
        model.activeStyleDiffPlan = nil

        return StyleCloneApplyResult(
            planId: plan.id,
            turnId: turnId,
            revision: rev,
            appliedRegionIds: Array(Set(appliedIds)),
            preservedLockedClipIds: Array(lockedBaseline.keys),
            affectedClipIds: affected,
            proposals: proposals
        )
    }

    private static func trackName(for trackID: UUID, in p: Project) -> String {
        if let i = p.trackIndex(trackID, kind: .video) { return "V\(i + 1)" }
        if let i = p.trackIndex(trackID, kind: .audio) { return "A\(i + 1)" }
        return "V1"
    }
}
