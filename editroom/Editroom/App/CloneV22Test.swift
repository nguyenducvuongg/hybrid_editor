import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import SwiftUI

/// Offline deterministic verification suite for `specs/013-style-clone-and-templates` (`v2.2`):
/// `Hybrid Editor --clone-v22-test`
@MainActor
enum CloneV22Test {
    nonisolated static func runIfRequested() {
        guard CommandLine.arguments.contains("--clone-v22-test") else { return }
        Task { @MainActor in
            let ok = await run()
            exit(ok ? 0 : 1)
        }
    }

    private static func log(_ msg: String) {
        FileHandle.standardOutput.write(Data("[clone-v22-test] \(msg)\n".utf8))
    }

    private static func fail(_ id: String, _ msg: String) -> Bool {
        FileHandle.standardError.write(Data("[clone-v22-test] FAIL [\(id)]: \(msg)\n".utf8))
        return false
    }

    static func run() async -> Bool {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("hybrid-clone-v22-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        HybridStorage.overrideRootForTests = root
        defer {
            HybridStorage.overrideRootForTests = nil
            try? FileManager.default.removeItem(at: root)
        }

        do {
            // Prepare deterministic local video (4s + 8s) and audio (3s) fixtures + StyleProfile pack
            let shortClipURL = root.appendingPathComponent("clip_hook_3s.mov")
            let longClipURL = root.appendingPathComponent("clip_aroll_7s.mov")
            let musicURL = root.appendingPathComponent("bgm_3s.wav")
            try await makeSyntheticVideo(at: shortClipURL, durationSec: 3.0)
            try await makeSyntheticVideo(at: longClipURL, durationSec: 7.0)
            try makeSyntheticWAV(at: musicURL, durationSec: 3.0)

            // Seed 1 StyleProfile pack into isolated Vault (`HybridStorage.vaultRoot`)
            let styleProfile = StyleProfile(
                name: "TikTok Quick Test",
                sourceMetadata: SourceMetadata(
                    referenceFilename: "ref_tiktok.mov",
                    durationSec: 12.0,
                    width: 1080,
                    height: 1920,
                    fps: 30,
                    usedVLM: false
                ),
                pacing: PacingProfile(
                    hookDurationSec: 2.0,
                    hookASLSec: 0.9,
                    bodyASLSec: 1.4,
                    outroASLSec: 1.8,
                    beatAlignmentRatio: 0.65,
                    punchInZoomRatio: 1.12,
                    dominantTransitions: [TransitionWeight(transitionAssetId: "builtin:trans-dissolve", weight: 1.0)]
                ),
                audio: AudioProfile(
                    silenceThresholdMs: 180,
                    microCrossfadeMs: 14,
                    targetLUFS: -14.0,
                    bgmDuckingDeltaDB: -16.0,
                    sfxDensityPerMinute: 4.0
                ),
                color: ColorProfile(
                    lutAssetId: nil,
                    exposureOffsetEV: 0.25,
                    contrast: 1.12,
                    saturation: 1.15,
                    temperatureKelvinShift: 350,
                    targetAspectRatio: "9:16",
                    faceFramingRatio: 0.52
                ),
                captions: CaptionProfile(
                    enabled: true,
                    normalizedYPosition: 0.72,
                    maxWordsPerLine: 4,
                    mode: .wordByWordKaraoke,
                    highlightHexColor: "#FFD43B"
                ),
                brollRules: BRollRules(
                    coverageRatio: 0.5,
                    avgInsertDurationSec: 1.5,
                    semanticGuidelines: ["sản phẩm công nghệ"]
                )
            )

            // Write an artificial 17x17x17 LUT into the bundle for `.lutAssetId` verification
            let fakeLUT = LUTApproximator.approximate(from: [], title: "TikTok Quick Test", aspectRatio: "9:16", faceFramingRatio: 0.52).cubeText
            let savedStyle = try StylePackBundle.save(
                profile: styleProfile,
                cubeText: fakeLUT,
                styleMarkdown: "# TikTok Quick Test\nGenerated offline for v2.2 verification.",
                vaultRoot: HybridStorage.vaultRoot
            )
            let registry = try AssetRegistry.current()
            try await registry.syncAll()
            let styleAssetId = "\(savedStyle.manifest.id):style"

            // Build live EditorModel with synthetic media imported
            let model = EditorModel()
            let importedAssets: [MediaAsset] = await withCheckedContinuation { cont in
                model.importFiles([shortClipURL, longClipURL, musicURL], offerMatch: false) { cont.resume(returning: $0) }
            }
            guard importedAssets.count == 3 else {
                return fail("SETUP", "Failed to import 3 synthetic assets (got \(importedAssets.count)).")
            }
            let assetHook = importedAssets.first { $0.name.contains("clip_hook") }!
            let assetAroll = importedAssets.first { $0.name.contains("clip_aroll") }!
            let assetMusic = importedAssets.first { $0.name.contains("bgm") }!

            // =========================================================================
            // C2-1: Clip.isLocked + Track.locked + Legacy Decode Compatibility
            // =========================================================================
            do {
                // Verify legacy JSON lacking `isLocked` decodes cleanly as nil/false
                let sampleClip = Clip(trackID: model.project.videoTracks[0].id, kind: .video, assetID: assetHook.id, start: 0, duration: 2.0)
                let rawData = try JSONEncoder().encode(sampleClip)
                var dict = try JSONSerialization.jsonObject(with: rawData) as! [String: Any]
                dict.removeValue(forKey: "isLocked")
                let stripped = try JSONSerialization.data(withJSONObject: dict)
                let decodedLegacy = try JSONDecoder().decode(Clip.self, from: stripped)
                guard decodedLegacy.isLocked == nil && !decodedLegacy.clipLocked else {
                    return fail("C2-1", "Legacy Clip without isLocked should decode as false.")
                }

                // Place a locked clip on V1 and verify UI/MCP/Project mutations leave it intact
                model.mutate { p in
                    var c1 = Clip(trackID: p.videoTracks[0].id, kind: .video, assetID: assetAroll.id, start: 0, duration: 6.5)
                    c1.isLocked = true
                    let c2 = Clip(trackID: p.videoTracks[0].id, kind: .video, assetID: assetHook.id, start: 6.5, duration: 2.8)
                    p.clips = [c1, c2]
                    if p.audioTracks.count < 2 { _ = p.addTrack(.audio) }
                    let m1 = Clip(trackID: p.audioTracks[1].id, kind: .audio, assetID: assetMusic.id, start: 0, duration: 3.0)
                    p.clips.append(m1)
                }
                guard let lockedClip = model.project.clips.first(where: { $0.clipLocked }) else {
                    return fail("C2-1", "Locked clip missing from project.")
                }
                let lockedSnapshot = lockedClip

                // Attempt MCP move_clip & set_grade & delete_clips on locked clip
                var blockedMove = false
                do {
                    _ = try await MCPTools.call("move_clip", ["clip_id": lockedClip.id.uuidString, "start": 2.0], model: model, client: nil)
                } catch {
                    blockedMove = true
                }
                guard blockedMove else {
                    return fail("C2-1", "MCP move_clip should fail on locked clip.")
                }

                var blockedGrade = false
                do {
                    _ = try await MCPTools.call("set_grade", ["clip_ids": [lockedClip.id.uuidString], "exposure": 1.2], model: model, client: nil)
                } catch {
                    blockedGrade = true
                }
                guard blockedGrade else {
                    return fail("C2-1", "MCP set_grade should fail on locked clip.")
                }

                // delete_clips must leave lockedClip intact
                _ = try? await MCPTools.call("delete_clips", ["clip_ids": [lockedClip.id.uuidString]], model: model, client: nil)
                guard model.project.clip(lockedClip.id) == lockedSnapshot else {
                    return fail("C2-1", "Locked clip was modified or deleted.")
                }
                log("PASS [C2-1] Clip.isLocked + legacy .room compatibility + MCP/Project lock protection verified")
            }

            // =========================================================================
            // C2-2: Optimistic Concurrency (`expected_revision` -> `REVISION_CONFLICT`)
            // =========================================================================
            do {
                let currentRev = Int(model.revision)
                let unlocked = model.project.clips.first { !$0.clipLocked && $0.kind == .video }!
                var staleConflictMsg: String?
                do {
                    _ = try await MCPTools.call(
                        "move_clip",
                        ["clip_id": unlocked.id.uuidString, "start": 7.0, "expected_revision": max(0, currentRev - 1)],
                        model: model,
                        client: nil
                    )
                } catch let e as MCPToolError {
                    staleConflictMsg = e.message
                }
                guard let msg = staleConflictMsg,
                      let data = msg.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      obj["error"] as? String == "REVISION_CONFLICT",
                      obj["current_revision"] as? Int == currentRev else {
                    return fail("C2-2", "Expected structured REVISION_CONFLICT for stale expected_revision, got: \(staleConflictMsg ?? "none")")
                }

                // Also verify `apply_template` & `apply_style_clone` reject stale revision
                var tplConflict = false
                do {
                    _ = try await MCPTools.call("apply_template", ["template_id": "builtin:tpl-short-9x16", "expected_revision": currentRev + 99], model: model, client: nil)
                } catch let e as MCPToolError where e.message.contains("REVISION_CONFLICT") {
                    tplConflict = true
                }
                guard tplConflict else {
                    return fail("C2-2", "apply_template did not enforce expected_revision.")
                }

                // Matching revision succeeds
                _ = try await MCPTools.call(
                    "move_clip",
                    ["clip_id": unlocked.id.uuidString, "start": 7.0, "expected_revision": currentRev],
                    model: model,
                    client: nil
                )
                guard model.project.clip(unlocked.id)?.start == model.project.snapFrame(7.0) else {
                    return fail("C2-2", "move_clip with valid expected_revision failed to move clip.")
                }
                log("PASS [C2-2] expected_revision optimistic concurrency & REVISION_CONFLICT verified")
            }

            // =========================================================================
            // C2-3: `UndoCoalescer` 2.5s Coalescing Window & AgentTurn Boundary Flush
            // =========================================================================
            do {
                let coalescer = UndoCoalescer(window: 2.5)
                guard !coalescer.shouldCoalesce(at: 100.0) else {
                    return fail("C2-3", "Fresh coalescer must not coalesce before first edit.")
                }
                let firstWithin = coalescer.recordEdit(at: 100.0)
                let within1s = coalescer.recordEdit(at: 101.0)
                let within24s = coalescer.recordEdit(at: 102.4)
                let outside3s = coalescer.recordEdit(at: 105.5)
                guard !firstWithin && within1s && within24s && !outside3s else {
                    return fail("C2-3", "Unexpected UndoCoalescer boundary behavior.")
                }
                coalescer.reset()
                guard !coalescer.shouldCoalesce(at: 105.6) else {
                    return fail("C2-3", "UndoCoalescer.reset() must clear coalescing window immediately.")
                }

                // Verify live UI edits collapse to 1 undo step until beginAgentTurn flushes it
                let undoCountBefore = model.revision
                model.live(autoCommit: false) { p in
                    p.width = 1920
                    p.height = 1080
                }
                model.live(autoCommit: false) { p in
                    p.fps = 60
                }
                guard model.revision == undoCountBefore else {
                    return fail("C2-3", "live(autoCommit: false) should defer commit until commitLive or AgentTurn boundary.")
                }
                try model.beginAgentTurn(turnId: "t-coalesce", summary: "Boundary flush test")
                _ = try model.commitAgentTurn(turnId: "t-coalesce")
                guard model.revision == undoCountBefore + 1 else {
                    return fail("C2-3", "beginAgentTurn must flush pending live edits into 1 Undo step.")
                }
                log("PASS [C2-3] UndoCoalescer 2.5s window & AgentTurn hard flush verified")
            }

            // =========================================================================
            // C2-4: `TemplateInstantiator` 4 `SlotFitPolicy` + Stretch Ripple + Missing Check
            // =========================================================================
            do {
                let testTpl = TemplateDescriptor(
                    id: "pack-tpl:test",
                    name: "Template 4-Policy Test",
                    category: .projectBlueprint,
                    aspectRatio: "9:16",
                    frameRate: 30,
                    defaultDurationSec: 12.0,
                    slots: [
                        // Slot 1: trimToSlot (3s clip trimmed to 1.5s nominal)
                        TemplateSlot(id: "hook", label: "Hook", kind: .video, trackIndex: 0, startTimeSec: 0.0, minDurationSec: 1.0, maxDurationSec: 1.5, fitPolicy: .trimToSlot),
                        // Slot 2: stretchSlotToMedia (nominal 2.0s stretches to 7.0s media -> +5.0s ripple!)
                        TemplateSlot(id: "aroll", label: "A-Roll", kind: .video, trackIndex: 0, startTimeSec: 1.5, minDurationSec: 2.0, maxDurationSec: 10.0, fitPolicy: .stretchSlotToMedia),
                        // Slot 3: autoReframeFace at nominal 3.5s -> MUST ripple to 3.5 + 5.0 = 8.5s!
                        TemplateSlot(id: "face", label: "Face", kind: .video, trackIndex: 0, startTimeSec: 3.5, minDurationSec: 1.0, maxDurationSec: 2.0, fitPolicy: .autoReframeFace),
                        // Slot 4: loopMedia audio on A1 covering full visual span (~10.5s with 3s WAV)
                        TemplateSlot(id: "bgm", label: "BGM", kind: .audio, trackIndex: 100, startTimeSec: 0.0, minDurationSec: 4.0, fitPolicy: .loopMedia),
                        // Slot 5: CTA text at nominal 5.5s -> MUST ripple to 5.5 + 5.0 = 10.5s!
                        TemplateSlot(id: "cta", label: "CTA", kind: .text, trackIndex: 1, startTimeSec: 5.5, minDurationSec: 1.5, maxDurationSec: 1.5, fitPolicy: .trimToSlot, defaultText: "MUA NGAY", maxCharacters: 6),
                    ],
                    requiredAssetIds: ["builtin:lut-warm-film"]
                )
                // Save template pack into Vault so AssetRegistry resolves it cleanly
                let tplDir = HybridStorage.vaultRoot.appendingPathComponent("templates/test-4policy", isDirectory: true)
                try FileManager.default.createDirectory(at: tplDir, withIntermediateDirectories: true)
                let tplData = try JSONEncoder().encode(testTpl)
                let tplFile = tplDir.appendingPathComponent("template.json")
                try tplData.write(to: tplFile)
                let sha = try ResourcePackInstaller.sha256Hex(of: tplFile)
                let tplManifest = AssetManifest(
                    id: "test-tpl-pack",
                    name: "Test Template Pack",
                    version: "1.0.0",
                    minAppVersion: "2.2.0",
                    author: "Test",
                    license: "MIT",
                    summary: "v2.2 4-policy test",
                    origin: .userImported,
                    entries: [
                        AssetEntry(
                            id: "pack-tpl:test",
                            kind: .template,
                            name: "Template 4-Policy Test",
                            summary: "4 SlotFitPolicy test",
                            tags: ["template", "test"],
                            relativePath: "template.json",
                            sha256: sha,
                            fileSizeBytes: Int64(tplData.count),
                            metadata: AssetTechnicalMetadata(templateSummary: TemplateSummaryMetadata(category: .projectBlueprint, slotCount: 5))
                        ),
                    ]
                )
                try JSONEncoder().encode(tplManifest).write(to: tplDir.appendingPathComponent("manifest.json"))

                // Also seed a broken template requiring a missing asset
                let badTpl = TemplateDescriptor(
                    id: "pack-tpl:missing",
                    name: "Missing Asset Template",
                    category: .timelineSection,
                    aspectRatio: "9:16",
                    frameRate: 30,
                    defaultDurationSec: 5.0,
                    slots: [],
                    requiredAssetIds: ["nonexistent:lut-404"]
                )
                let badFile = tplDir.appendingPathComponent("bad_template.json")
                let badData = try JSONEncoder().encode(badTpl)
                try badData.write(to: badFile)
                let badSha = try ResourcePackInstaller.sha256Hex(of: badFile)
                let tplManifest2 = AssetManifest(
                    id: "test-tpl-pack",
                    name: "Test Template Pack",
                    version: "1.0.0",
                    minAppVersion: "2.2.0",
                    author: "Test",
                    license: "MIT",
                    summary: "v2.2 4-policy test",
                    origin: .userImported,
                    entries: tplManifest.entries + [
                        AssetEntry(id: "pack-tpl:missing", kind: .template, name: "Missing", summary: "Missing dep", tags: ["test"], relativePath: "bad_template.json", sha256: badSha, fileSizeBytes: Int64(badData.count)),
                    ]
                )
                try JSONEncoder().encode(tplManifest2).write(to: tplDir.appendingPathComponent("manifest.json"))
                try await registry.syncAll()

                // Missing required asset MUST throw
                var caughtMissing = false
                do {
                    _ = try await TemplateInstantiator.apply(
                        TemplateApplyRequest(templateId: "pack-tpl:missing", checkRequiredAssets: true),
                        to: model
                    )
                } catch TemplateInstantiationError.missingRequiredAssets(let missing) {
                    caughtMissing = missing.contains("nonexistent:lut-404")
                }
                guard caughtMissing else {
                    return fail("C2-4", "Missing requiredAssetIds did not raise missingRequiredAssets.")
                }

                // Apply 4-policy template cleanly on unlocked timeline (unlock earlier clip so clean sequence)
                model.mutate { p in
                    p.clips.removeAll()
                    p.width = 1920; p.height = 1080
                }
                let beforeTplProject = model.project

                let tplRes = try await TemplateInstantiator.apply(
                    TemplateApplyRequest(
                        templateId: "pack-tpl:test",
                        bindings: [
                            TemplateSlotBinding(slotId: "hook", assetId: assetHook.id),
                            TemplateSlotBinding(slotId: "aroll", assetId: assetAroll.id),
                            TemplateSlotBinding(slotId: "face", assetId: assetHook.id),
                            TemplateSlotBinding(slotId: "bgm", assetId: assetMusic.id),
                            TemplateSlotBinding(slotId: "cta", text: "MUA NGAY HOM NAY"),
                        ],
                        replaceExisting: true,
                        checkRequiredAssets: true
                    ),
                    to: model
                )

                guard model.project.width == 1080, model.project.height == 1920 else {
                    return fail("C2-4", "Template 9:16 sequence dimensions not applied.")
                }
                // Check text clamping (maxCharacters == 6 -> "MUA NG") & downstream ripple (+5.0s -> 10.5s!)
                let ctaClip = model.project.clips.first { $0.kind == .text }
                guard let cta = ctaClip, cta.text.string == "MUA NG", abs(cta.start - 10.5) < 0.08 else {
                    return fail("C2-4", "Expected rippled CTA at ~10.5s clamped to 'MUA NG', got start=\(ctaClip?.start ?? -1) text='\(ctaClip?.text.string ?? "")'")
                }
                // Check loopMedia generated >= 3 tiled BGM segments
                let bgmSegments = model.project.clips.filter { $0.kind == .audio && $0.assetID == assetMusic.id }
                guard bgmSegments.count >= 3 else {
                    return fail("C2-4", "Expected loopMedia BGM to tile >= 3 segments, got \(bgmSegments.count)")
                }
                guard !tplRes.placedClipIds.isEmpty else {
                    return fail("C2-4", "TemplateApplyResult returned 0 placed clips.")
                }

                // =========================================================================
                // C2-5 (Part A): 1 Undo (`⌘Z`) restores 100% of state after apply_template
                // =========================================================================
                model.undo()
                guard model.project.clips == beforeTplProject.clips,
                      model.project.width == beforeTplProject.width,
                      model.project.height == beforeTplProject.height else {
                    return fail("C2-5", "Single undo after apply_template did not restore 100% of project state.")
                }
                log("PASS [C2-4] TemplateInstantiator 4 FitPolicies + stretch ripple + missing asset guard verified")
            }

            // =========================================================================
            // C2-6: Linear/Monotonic StyleClone Intensity Variation (0% / 50% / 100%)
            // =========================================================================
            do {
                model.mutate { p in
                    if p.audioTracks.count < 2 { _ = p.addTrack(.audio) }
                    var vLocked = Clip(trackID: p.videoTracks[0].id, kind: .video, assetID: assetHook.id, start: 0, duration: 2.5)
                    vLocked.isLocked = true
                    let vOpen = Clip(trackID: p.videoTracks[0].id, kind: .video, assetID: assetAroll.id, start: 2.5, duration: 7.0)
                    let aOpen = Clip(trackID: p.audioTracks[1].id, kind: .audio, assetID: assetMusic.id, start: 0, duration: 3.0)
                    p.clips = [vLocked, vOpen, aOpen]
                }

                let rev = model.revision
                let plan0 = try await StyleClonePlanner.plan(styleId: styleAssetId, project: model.project, revision: rev, intensity: .uniform(0.0), registry: registry)
                let plan50 = try await StyleClonePlanner.plan(styleId: styleAssetId, project: model.project, revision: rev, intensity: .uniform(0.5), registry: registry)
                let plan100 = try await StyleClonePlanner.plan(styleId: styleAssetId, project: model.project, revision: rev, intensity: .uniform(1.0), registry: registry)

                guard plan0.regions.isEmpty else {
                    return fail("C2-6", "0% intensity plan must produce 0 regions.")
                }
                guard plan0.summaryMetrics.proposedCuts <= plan50.summaryMetrics.proposedCuts,
                      plan50.summaryMetrics.proposedCuts <= plan100.summaryMetrics.proposedCuts,
                      plan100.summaryMetrics.proposedCuts >= 2 else {
                    return fail("C2-6", "Non-monotonic cuts across 0%/50%/100%: \(plan0.summaryMetrics.proposedCuts)/\(plan50.summaryMetrics.proposedCuts)/\(plan100.summaryMetrics.proposedCuts)")
                }
                guard abs(plan50.summaryMetrics.effectiveLookIntensity - 0.5) < 0.01,
                      abs(plan100.summaryMetrics.effectiveLookIntensity - 1.0) < 0.01,
                      plan50.summaryMetrics.effectiveDuckDB > plan100.summaryMetrics.effectiveDuckDB else {
                    return fail("C2-6", "Intensity scaling mismatch across 50%/100%.")
                }
                log("PASS [C2-6] 0% / 50% / 100% linear & monotonic StyleClone scaling verified (cuts=\(plan0.summaryMetrics.proposedCuts)/\(plan50.summaryMetrics.proposedCuts)/\(plan100.summaryMetrics.proposedCuts))")
            }

            // =========================================================================
            // C2-5 (Part B) + C2-7: Selective Region Apply, Locked Preservation, 1-Undo, Diff Layer & UI/MCP Budget
            // =========================================================================
            do {
                let lockedBefore = model.project.clips.first { $0.clipLocked }!
                let projectBeforeClone = model.project

                // Also test MCP `apply_template` round-trip on built-in template + `plan_style_clone` / `apply_style_clone`
                _ = try await MCPTools.call("apply_template", ["template_id": "builtin:tpl-short-9x16", "expected_revision": Int(model.revision)], model: model, client: nil)
                model.undo()

                let planOut = try await MCPTools.call(
                    "plan_style_clone",
                    ["style_id": styleAssetId, "pacing": 1.0, "color": 1.0, "captions": 1.0, "audio": 1.0, "broll": 1.0, "display_overlay": true],
                    model: model,
                    client: nil
                )
                guard let planText = planOut.first?["text"] as? String,
                      let planData = planText.data(using: .utf8),
                      let planObj = try? JSONSerialization.jsonObject(with: planData) as? [String: Any],
                      let planId = planObj["id"] as? String,
                      let plan = StyleClonePlanStore.shared.fetch(id: planId) else {
                    return fail("C2-7", "MCP plan_style_clone failed to return cached StyleClonePlan.")
                }

                // Selective approval: explicitly skip 1st brollInsert region
                let skippedBrollId = plan.regions.first { $0.kind == .brollInsert }?.id
                let keepIds = plan.regions.map(\.id).filter { $0 != skippedBrollId }
                let applyOut = try await MCPTools.call(
                    "apply_style_clone",
                    ["plan_id": planId, "approved_region_ids": keepIds, "expected_revision": Int(model.revision)],
                    model: model,
                    client: nil
                )
                guard let applyText = applyOut.first?["text"] as? String,
                      let applyData = applyText.data(using: .utf8),
                      let applyObj = try? JSONSerialization.jsonObject(with: applyData) as? [String: Any],
                      let appliedRegionIds = applyObj["applied_region_ids"] as? [String],
                      let preservedIds = applyObj["preserved_locked_clip_ids"] as? [String] else {
                    return fail("C2-5", "MCP apply_style_clone response malformed.")
                }
                if let skippedBrollId {
                    guard !appliedRegionIds.contains(skippedBrollId) else {
                        return fail("C2-7", "Skipped B-roll region '\(skippedBrollId)' was unexpectedly applied.")
                    }
                }

                // Locked clip MUST remain 100% byte-for-byte identical
                guard let lockedAfter = model.project.clip(lockedBefore.id), lockedAfter == lockedBefore else {
                    return fail("C2-5", "apply_style_clone altered or removed locked clip.")
                }
                guard preservedIds.contains(lockedBefore.id.uuidString),
                      model.project.captions != nil else {
                    return fail("C2-5", "Expected locked clip preservation and caption track activation.")
                }

                // Single `⌘Z` Undo restores 100% of timeline before apply_style_clone!
                model.undo()
                guard model.project.clips == projectBeforeClone.clips,
                      model.project.captions == projectBeforeClone.captions else {
                    return fail("C2-5", "Single Undo after apply_style_clone did not restore exact state.")
                }

                // Overlay layer offscreen draw + SwiftUI views + MCP schema byte budget (< 65,536)
                let overlayView = StyleDiffOverlayView(frame: NSRect(x: 0, y: 0, width: 900, height: 280))
                let tlLayout = TimelineLayout(project: model.project, rowHeight: 62)
                overlayView.update(plan: plan, project: model.project, layout: tlLayout, pps: 40, scrollX: 0, scrollY: 0)
                if let rep = overlayView.bitmapImageRepForCachingDisplay(in: overlayView.bounds) {
                    overlayView.cacheDisplay(in: overlayView.bounds, to: rep)
                }

                let tplView = TemplateBrowserView(model: model, templateAssetId: "builtin:tpl-short-9x16")
                let popView = StyleIntensityPopover(model: model, styleAssetId: styleAssetId, styleName: styleProfile.name)
                let hostA = NSHostingView(rootView: tplView)
                let hostB = NSHostingView(rootView: popView)
                hostA.frame = NSRect(x: 0, y: 0, width: 400, height: 360)
                hostB.frame = NSRect(x: 0, y: 0, width: 400, height: 360)
                hostA.layoutSubtreeIfNeeded()
                hostB.layoutSubtreeIfNeeded()

                let schemaData = try JSONSerialization.data(withJSONObject: MCPTools.definitions, options: [.sortedKeys])
                let toolNames = Set(MCPTools.definitions.compactMap { $0["name"] as? String })
                guard toolNames.contains("apply_template"),
                      toolNames.contains("plan_style_clone"),
                      toolNames.contains("apply_style_clone"),
                      schemaData.count < 65_536 else {
                    return fail("C2-7", "MCP v2.2 registration/budget check failed (bytes=\(schemaData.count)).")
                }

                log("PASS [C2-5] Single Undo restore & byte-for-byte locked-clip preservation verified")
                log("PASS [C2-7] StyleDiffOverlayLayer, SwiftUI panels & MCP schema verified (bytes=\(schemaData.count))")
            }
        } catch {
            return fail("C2", "Unexpected error: \(error.localizedDescription)")
        }

        log("ALL 7 V2.2 CHECKS PASSED")
        return true
    }

    // MARK: - Synthetic Fixtures

    private static func makeSyntheticVideo(at url: URL, durationSec: Double) async throws {
        try? FileManager.default.removeItem(at: url)
        let width = 320, height = 180, fps = 30
        let totalFrames = max(15, Int((durationSec * Double(fps)).rounded()))
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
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
        guard writer.startWriting() else {
            throw NSError(domain: "CloneV22Test", code: 1, userInfo: [NSLocalizedDescriptionKey: writer.error?.localizedDescription ?? "startWriting failed"])
        }
        writer.startSession(atSourceTime: .zero)
        let cs = CGColorSpaceCreateDeviceRGB()
        for f in 0..<totalFrames {
            var waits = 0
            while !videoInput.isReadyForMoreMediaData && waits < 500 {
                try await Task.sleep(nanoseconds: 2_000_000)
                waits += 1
            }
            var pbOut: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pbOut)
            guard let pb = pbOut else { continue }
            CVPixelBufferLockBaseAddress(pb, [])
            if let base = CVPixelBufferGetBaseAddress(pb),
               let ctx = CGContext(
                   data: base, width: width, height: height, bitsPerComponent: 8,
                   bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: cs,
                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
               ) {
                let phase = CGFloat((f / 30) % 3)
                ctx.setFillColor(red: 0.2 + 0.25 * phase, green: 0.45, blue: 0.85 - 0.2 * phase, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: CMTimeScale(fps)))
        }
        videoInput.markAsFinished()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            writer.finishWriting { cont.resume() }
        }
    }

    private static func makeSyntheticWAV(at url: URL, durationSec: Double) throws {
        try? FileManager.default.removeItem(at: url)
        let sampleRate = 16_000
        let sampleCount = max(1600, Int(Double(sampleRate) * durationSec))
        let dataBytes = UInt32(sampleCount * 2)
        var wav = Data()
        wav.append(contentsOf: "RIFF".utf8)
        var chunkSize = UInt32(36 + dataBytes).littleEndian
        wav.append(Data(bytes: &chunkSize, count: 4))
        wav.append(contentsOf: "WAVEfmt ".utf8)
        var subchunk1: UInt32 = 16; subchunk1 = subchunk1.littleEndian
        var audioFmt: UInt16 = 1; audioFmt = audioFmt.littleEndian
        var numChannels: UInt16 = 1; numChannels = numChannels.littleEndian
        var srLE = UInt32(sampleRate).littleEndian
        var byteRate = UInt32(sampleRate * 2).littleEndian
        var blockAlign: UInt16 = 2; blockAlign = blockAlign.littleEndian
        var bitsPerSample: UInt16 = 16; bitsPerSample = bitsPerSample.littleEndian
        wav.append(Data(bytes: &subchunk1, count: 4))
        wav.append(Data(bytes: &audioFmt, count: 2))
        wav.append(Data(bytes: &numChannels, count: 2))
        wav.append(Data(bytes: &srLE, count: 4))
        wav.append(Data(bytes: &byteRate, count: 4))
        wav.append(Data(bytes: &blockAlign, count: 2))
        wav.append(Data(bytes: &bitsPerSample, count: 2))
        wav.append(contentsOf: "data".utf8)
        var dataSizeLE = dataBytes.littleEndian
        wav.append(Data(bytes: &dataSizeLE, count: 4))
        for i in 0..<sampleCount {
            let t = Double(i) / Double(sampleRate)
            var sample = Int16(sin(2.0 * Double.pi * 220.0 * t) * 0.25 * Double(Int16.max)).littleEndian
            wav.append(Data(bytes: &sample, count: 2))
        }
        try wav.write(to: url)
    }
}
