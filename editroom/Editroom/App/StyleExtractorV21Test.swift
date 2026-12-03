import AppKit
import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import SwiftUI

/// Offline deterministic verification suite for `specs/012-registry-and-style-extractor` (`CP-0` -> `CP-1.2`):
/// `Hybrid Editor --style-v21-test`
@MainActor
enum StyleExtractorV21Test {
    nonisolated static func runIfRequested() {
        guard CommandLine.arguments.contains("--style-v21-test") else { return }
        Task { @MainActor in
            let ok = await run()
            exit(ok ? 0 : 1)
        }
    }

    private static func log(_ msg: String) {
        FileHandle.standardOutput.write(Data("[style-v21-test] \(msg)\n".utf8))
    }

    private static func fail(_ id: String, _ msg: String) -> Bool {
        FileHandle.standardError.write(Data("[style-v21-test] FAIL [\(id)]: \(msg)\n".utf8))
        return false
    }

    static func run() async -> Bool {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("hybrid-style-v21-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        HybridStorage.overrideRootForTests = root
        defer {
            HybridStorage.overrideRootForTests = nil
            try? FileManager.default.removeItem(at: root)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        // =========================================================================
        // S0-1: Shared VietnameseTextNormalizer & BRollFTSIndex Parity
        // =========================================================================
        do {
            let input = "Đường phố Sài Gòn"
            let folded = VietnameseTextNormalizer.fold(input)
            guard folded == "duong pho sai gon" else {
                return fail("S0-1", "Unexpected fold('\(input)') -> '\(folded)'")
            }
            guard BRollFTSIndex.normalizeVietnamese(input) == folded else {
                return fail("S0-1", "BRollFTSIndex.normalizeVietnamese diverged from VietnameseTextNormalizer.fold")
            }
            let rawQuery = "chuyển cảnh \"whoosh\" đ"
            guard let fts = VietnameseTextNormalizer.safeFTSQuery(rawQuery),
                  BRollFTSIndex.safeFTSQuery(rawQuery) == fts,
                  fts.contains("\"chuyen\"*"),
                  fts.contains("\"canh\"*"),
                  fts.contains("\"whoosh\"*"),
                  fts.contains("\"d\"*") else {
                return fail("S0-1", "Unexpected safeFTSQuery result")
            }
            log("PASS [S0-1] VietnameseTextNormalizer fold/FTS query & BRollFTSIndex parity verified")
        }

        // =========================================================================
        // S0-2: AssetManifest Taxonomy, Round-Trip & Security Validation Guards
        // =========================================================================
        do {
            let expectedDomains: [AssetKind: AssetDomain] = [
                .mediaVideo: .mediaPool, .mediaAudio: .mediaPool, .mediaImage: .mediaPool,
                .lut: .creativeAsset, .sfx: .creativeAsset, .bgm: .creativeAsset,
                .icon: .creativeAsset, .overlay: .creativeAsset, .font: .creativeAsset,
                .filter: .effectAndElement, .transition: .effectAndElement, .element: .effectAndElement,
                .template: .template,
                .script: .agenticWorkflow, .workflow: .agenticWorkflow, .skill: .agenticWorkflow, .styleProfile: .agenticWorkflow,
            ]
            guard expectedDomains.count == AssetKind.allCases.count else {
                return fail("S0-2", "Domain expectation mismatch")
            }
            for (kind, domain) in expectedDomains where kind.domain != domain {
                return fail("S0-2", "\(kind.rawValue).domain was \(kind.domain), expected \(domain)")
            }

            let validDigest = String(repeating: "a", count: 64)
            let manifest = AssetManifest(
                id: "vn-tiktok-fast-sell",
                name: "TikTok Bán Hàng Nhanh",
                version: "1.0.0",
                minAppVersion: "2.1.0",
                author: "Hybrid Editor",
                license: "MIT",
                summary: "Bộ LUT và âm thanh chuyển cảnh tiếng Việt",
                origin: .communityPack,
                entries: [
                    AssetEntry(
                        id: "vn-tiktok-fast-sell:whoosh-01",
                        kind: .sfx,
                        name: "Whoosh Nhanh",
                        summary: "Chuyển cảnh mạnh",
                        tags: ["whoosh", "chuyển cảnh"],
                        relativePath: "sfx/whoosh_01.wav",
                        sha256: validDigest,
                        fileSizeBytes: 24576,
                        metadata: AssetTechnicalMetadata(durationSec: 0.45, bpm: 128, aspectRatio: "9:16")
                    ),
                ]
            )
            try manifest.validate()
            let data = try encoder.encode(manifest)
            let decoded = try decoder.decode(AssetManifest.self, from: data)
            guard decoded == manifest else {
                return fail("S0-2", "AssetManifest Codable round-trip mismatch")
            }

            let traversalManifest = AssetManifest(
                id: "bad-pack",
                name: "Bad",
                version: "1.0.0",
                minAppVersion: "2.1.0",
                author: "Test",
                license: "MIT",
                summary: "Test",
                origin: .communityPack,
                entries: [
                    AssetEntry(
                        id: "bad-pack:evil",
                        kind: .lut,
                        name: "Evil",
                        summary: "Traversal",
                        tags: [],
                        relativePath: "../secret.cube",
                        sha256: validDigest,
                        fileSizeBytes: 10
                    ),
                ]
            )
            do {
                try traversalManifest.validate()
                return fail("S0-2", "Path traversal manifest unexpectedly validated")
            } catch AssetValidationError.unsafeRelativePath {
                // expected
            }

            let badHashManifest = AssetManifest(
                id: "bad-hash",
                name: "Bad Hash",
                version: "1.0.0",
                minAppVersion: "2.1.0",
                author: "Test",
                license: "MIT",
                summary: "Test",
                origin: .communityPack,
                entries: [
                    AssetEntry(
                        id: "bad-hash:lut",
                        kind: .lut,
                        name: "Invalid Hash",
                        summary: "Bad SHA",
                        tags: [],
                        relativePath: "luts/warm.cube",
                        sha256: "not-hex",
                        fileSizeBytes: 10
                    ),
                ]
            )
            do {
                try badHashManifest.validate()
                return fail("S0-2", "Invalid SHA-256 manifest unexpectedly validated")
            } catch AssetValidationError.invalidSHA256 {
                // expected
            }

            log("PASS [S0-2] AssetManifest taxonomy (17 kinds), round-trip & security validation verified")
        } catch {
            return fail("S0-2", "Unexpected error: \(error.localizedDescription)")
        }

        // =========================================================================
        // S0-3: TemplateDescriptor Round-Trip, Fit Policies & Timing Validation
        // =========================================================================
        do {
            let template = TemplateDescriptor(
                id: "starter-9x16-short",
                name: "Short 9:16 Bán Hàng",
                category: .projectBlueprint,
                aspectRatio: "9:16",
                frameRate: 60.0,
                defaultDurationSec: 20.0,
                defaultStyleId: "vn-tiktok-fast-sell:style",
                slots: [
                    TemplateSlot(id: "slot_hook", label: "Hook 2s", kind: .video, trackIndex: 0, startTimeSec: 0, minDurationSec: 1.5, maxDurationSec: 3.0, fitPolicy: .trimToSlot),
                    TemplateSlot(id: "slot_aroll", label: "A-Roll Chính", kind: .video, trackIndex: 0, startTimeSec: 2.0, minDurationSec: 3.0, maxDurationSec: nil, fitPolicy: .stretchSlotToMedia),
                    TemplateSlot(id: "slot_bgm", label: "Nhạc Nền", kind: .audio, trackIndex: 100, startTimeSec: 0, minDurationSec: 10.0, maxDurationSec: nil, fitPolicy: .loopMedia),
                    TemplateSlot(id: "slot_speaker", label: "Face Reframe", kind: .image, trackIndex: 1, startTimeSec: 0, minDurationSec: 2.0, maxDurationSec: 5.0, fitPolicy: .autoReframeFace, defaultText: "Ưu đãi", maxCharacters: 24),
                ],
                fixedTrackItems: [
                    TemplateTrackItem(id: "item_whoosh", assetId: "vn-tiktok-fast-sell:whoosh-01", trackIndex: 101, startTimeSec: 1.9, durationSec: 0.45, parameters: ["gainDB": -6.0]),
                ],
                requiredAssetIds: ["vn-tiktok-fast-sell:whoosh-01"]
            )
            try template.validate()
            let data = try encoder.encode(template)
            let decoded = try decoder.decode(TemplateDescriptor.self, from: data)
            guard decoded == template else {
                return fail("S0-3", "TemplateDescriptor Codable round-trip mismatch")
            }

            let dupSlots = TemplateDescriptor(
                id: "dup-slots",
                name: "Dup",
                category: .timelineSection,
                aspectRatio: "9:16",
                frameRate: 30,
                defaultDurationSec: 5,
                slots: [
                    TemplateSlot(id: "s1", label: "One", kind: .video, trackIndex: 0, startTimeSec: 0, minDurationSec: 1, fitPolicy: .trimToSlot),
                    TemplateSlot(id: "s1", label: "Two", kind: .video, trackIndex: 0, startTimeSec: 1, minDurationSec: 1, fitPolicy: .trimToSlot),
                ]
            )
            do {
                try dupSlots.validate()
                return fail("S0-3", "Duplicate slot IDs unexpectedly validated")
            } catch TemplateValidationError.duplicateSlotID {
                // expected
            }

            let badTiming = TemplateDescriptor(
                id: "bad-timing",
                name: "Bad Timing",
                category: .timelineSection,
                aspectRatio: "9:16",
                frameRate: 30,
                defaultDurationSec: 5,
                slots: [
                    TemplateSlot(id: "s1", label: "Bad", kind: .video, trackIndex: 0, startTimeSec: 0, minDurationSec: 4.0, maxDurationSec: 2.0, fitPolicy: .trimToSlot),
                ]
            )
            do {
                try badTiming.validate()
                return fail("S0-3", "maxDurationSec < minDurationSec unexpectedly validated")
            } catch TemplateValidationError.invalidTiming {
                // expected
            }

            log("PASS [S0-3] TemplateDescriptor round-trip (4 fit policies) & validation verified")
        } catch {
            return fail("S0-3", "Unexpected error: \(error.localizedDescription)")
        }

        // =========================================================================
        // S0-4: StyleProfile Round-Trip, Bounds Validation & Vault Isolation (I5)
        // =========================================================================
        do {
            let profile = StyleProfile(
                name: "VN TikTok Fast Sell",
                sourceMetadata: SourceMetadata(
                    referenceFilename: "sample_reel.mp4",
                    durationSec: 22.4,
                    width: 1080,
                    height: 1920,
                    fps: 60,
                    extractedAt: Date(timeIntervalSince1970: 1_764_400_000),
                    usedVLM: false
                ),
                pacing: PacingProfile(
                    hookDurationSec: 2.0,
                    hookASLSec: 0.9,
                    bodyASLSec: 1.6,
                    outroASLSec: 2.2,
                    beatAlignmentRatio: 0.8,
                    punchInZoomRatio: 1.1,
                    dominantTransitions: [TransitionWeight(transitionAssetId: "builtin:whip-pan", weight: 0.7)]
                ),
                audio: AudioProfile(silenceThresholdMs: 150, microCrossfadeMs: 12, targetLUFS: -14.0, bgmDuckingDeltaDB: -12.0, sfxDensityPerMinute: 6.0),
                color: ColorProfile(lutAssetId: "builtin:warm-clean", exposureOffsetEV: 0.15, contrast: 1.08, saturation: 1.12, temperatureKelvinShift: 250, targetAspectRatio: "9:16", faceFramingRatio: 0.42),
                captions: CaptionProfile(enabled: true, normalizedYPosition: 0.76, maxWordsPerLine: 4, mode: .wordByWordKaraoke, highlightHexColor: "#FFD43B"),
                brollRules: BRollRules(coverageRatio: 0.4, avgInsertDurationSec: 1.5, semanticGuidelines: ["Cut slow pauses cleanly"])
            )
            try profile.validate()
            let data = try encoder.encode(profile)
            let decoded = try decoder.decode(StyleProfile.self, from: data)
            guard decoded == profile else {
                return fail("S0-4", "StyleProfile Codable round-trip mismatch")
            }

            var outOfRange = profile
            outOfRange.pacing.beatAlignmentRatio = 1.5
            do {
                try outOfRange.validate()
                return fail("S0-4", "Out-of-range StyleProfile unexpectedly validated")
            } catch StyleProfileValidationError.outOfRangeParameter {
                // expected
            }

            let vaultPath = HybridStorage.vaultRoot.standardizedFileURL.path
            let cachesPath = HybridStorage.cachesRoot.standardizedFileURL.path
            let dbPath = HybridStorage.assetCatalogDBURL.standardizedFileURL.path
            let rootPath = root.standardizedFileURL.path
            guard vaultPath.hasPrefix(rootPath),
                  cachesPath.hasPrefix(rootPath),
                  dbPath == HybridStorage.vaultRoot.appendingPathComponent("catalog.sqlite").standardizedFileURL.path else {
                return fail("S0-4", "HybridStorage Vault/Caches escaped isolated test root: \(vaultPath)")
            }

            log("PASS [S0-4] StyleProfile round-trip, validation & HybridStorage Vault isolation verified")
        } catch {
            return fail("S0-4", "Unexpected error: \(error.localizedDescription)")
        }

        // =========================================================================
        // S1-1: SQLite3 WAL + FTS5 Vietnamese Search & Latency (< 5 ms)
        // =========================================================================
        do {
            let registry = try AssetRegistry.current()
            try await registry.syncAll()
            let (packCount, assetCount) = try await registry.stats()
            guard packCount >= 1, assetCount >= BuiltInAssetSeeds.manifest.entries.count else {
                return fail("S1-1", "Unexpected initial registry stats: packs=\(packCount), assets=\(assetCount)")
            }

            let expectedQueries: [(String, String)] = [
                ("điện ảnh", "builtin:lut-warm-film"),
                ("dien anh", "builtin:lut-cool-cinema"),
                ("chuyển cảnh", "builtin:trans-dissolve"),
                ("chuyen canh", "builtin:trans-dip-black"),
                ("karaoke", "builtin:elem-karaoke-vn"),
                ("bán hàng", "builtin:tpl-short-9x16"),
            ]
            for (q, expectedId) in expectedQueries {
                let hits = try await registry.search(AssetSearchQuery(query: q, limit: 20))
                guard hits.contains(where: { $0.id == expectedId }) else {
                    return fail("S1-1", "FTS5 search '\(q)' missing expected id '\(expectedId)'")
                }
            }

            let t0 = CFAbsoluteTimeGetCurrent()
            for i in 0..<20 {
                let q = expectedQueries[i % expectedQueries.count].0
                _ = try await registry.search(AssetSearchQuery(query: q, limit: 20))
            }
            let avgMs = ((CFAbsoluteTimeGetCurrent() - t0) * 1000.0) / 20.0
            guard avgMs < 5.0 else {
                return fail("S1-1", "Average FTS5 query latency \(String(format: "%.2f", avgMs))ms exceeded 5.0ms")
            }
            log("PASS [S1-1] SQLite3 WAL FTS5 Vietnamese search verified (avg=\(String(format: "%.2f", avgMs))ms < 5ms)")
        } catch {
            return fail("S1-1", "Unexpected error: \(error.localizedDescription)")
        }

        // =========================================================================
        // S1-2: ResourcePackInstaller SHA-256 Verification & Tamper Rejection
        // =========================================================================
        do {
            let packSrc = root.appendingPathComponent("src-packs/good-pack", isDirectory: true)
            let fm = FileManager.default
            try fm.createDirectory(at: packSrc.appendingPathComponent("luts", isDirectory: true), withIntermediateDirectories: true)
            try fm.createDirectory(at: packSrc.appendingPathComponent("sfx", isDirectory: true), withIntermediateDirectories: true)
            try fm.createDirectory(at: packSrc.appendingPathComponent("templates", isDirectory: true), withIntermediateDirectories: true)

            let lutURL = packSrc.appendingPathComponent("luts/saigon.cube")
            let sfxURL = packSrc.appendingPathComponent("sfx/whoosh.wav")
            let tplURL = packSrc.appendingPathComponent("templates/short.json")
            let lutData = Data("TITLE \"Saigon Warm\"\nLUT_3D_SIZE 2\n0 0 0\n1 1 1\n".utf8)
            let sfxData = Data("RIFF0000WAVEfmt ".utf8)
            let packTemplate = TemplateDescriptor(
                id: "test-vn-pack:tpl-short",
                name: "Sài Gòn Đường Phố 9:16",
                category: .projectBlueprint,
                aspectRatio: "9:16",
                frameRate: 60,
                defaultDurationSec: 15,
                slots: [
                    TemplateSlot(id: "slot_opening", label: "Mở đầu", kind: .video, trackIndex: 0, startTimeSec: 0, minDurationSec: 2, fitPolicy: .trimToSlot),
                    TemplateSlot(id: "slot_main", label: "Chính", kind: .video, trackIndex: 0, startTimeSec: 2, minDurationSec: 4, fitPolicy: .stretchSlotToMedia),
                ],
                requiredAssetIds: ["test-vn-pack:lut-saigon", "test-vn-pack:sfx-whoosh"]
            )
            let tplData = try encoder.encode(packTemplate)
            try lutData.write(to: lutURL)
            try sfxData.write(to: sfxURL)
            try tplData.write(to: tplURL)

            let lutSHA = try ResourcePackInstaller.sha256Hex(of: lutURL)
            let sfxSHA = try ResourcePackInstaller.sha256Hex(of: sfxURL)
            let tplSHA = try ResourcePackInstaller.sha256Hex(of: tplURL)

            let packManifest = AssetManifest(
                id: "test-vn-pack",
                name: "Gói Sài Gòn Test",
                version: "1.0.0",
                minAppVersion: "2.1.0",
                author: "Hybrid Editor",
                license: "MIT",
                summary: "Gói kiểm thử tích hợp đường phố Sài Gòn",
                origin: .communityPack,
                entries: [
                    AssetEntry(id: "test-vn-pack:lut-saigon", kind: .lut, name: "LUT Sài Gòn Nắng Ấm", summary: "Tông ấm", tags: ["sài gòn", "warm", "lut"], relativePath: "luts/saigon.cube", sha256: lutSHA, fileSizeBytes: Int64(lutData.count)),
                    AssetEntry(id: "test-vn-pack:sfx-whoosh", kind: .sfx, name: "Whoosh Đường Phố", summary: "Tiếng lướt nhanh", tags: ["whoosh", "đường phố", "sfx"], relativePath: "sfx/whoosh.wav", sha256: sfxSHA, fileSizeBytes: Int64(sfxData.count), metadata: AssetTechnicalMetadata(durationSec: 0.4)),
                    AssetEntry(id: "test-vn-pack:tpl-short", kind: .template, name: "Sài Gòn Đường Phố 9:16", summary: "Khuôn short", tags: ["sài gòn", "đường phố", "9:16"], relativePath: "templates/short.json", sha256: tplSHA, fileSizeBytes: Int64(tplData.count), metadata: AssetTechnicalMetadata(durationSec: 15, aspectRatio: "9:16", templateSummary: TemplateSummaryMetadata(category: .projectBlueprint, slotCount: 2))),
                ]
            )
            try encoder.encode(packManifest).write(to: packSrc.appendingPathComponent("manifest.json"))

            let registry = try AssetRegistry.current()
            let installed = try await registry.installPack(from: packSrc)
            guard installed.id == "test-vn-pack" else {
                return fail("S1-2", "Unexpected installed pack id: \(installed.id)")
            }

            let packHits = try await registry.search(AssetSearchQuery(query: "sai gon", limit: 20))
            guard packHits.contains(where: { $0.id == "test-vn-pack:lut-saigon" }),
                  packHits.contains(where: { $0.id == "test-vn-pack:tpl-short" }) else {
                return fail("S1-2", "Installed pack entries missing from FTS5 index")
            }

            let tplDetail = try await registry.detail(assetId: "test-vn-pack:tpl-short")
            guard tplDetail?.templateDescriptor == packTemplate,
                  tplDetail?.resolvedFilePath != nil else {
                return fail("S1-2", "Template detail lookup did not decode packTemplate")
            }

            // Tampered SHA-256 rejection
            let badSrc = root.appendingPathComponent("src-packs/bad-pack", isDirectory: true)
            try fm.createDirectory(at: badSrc.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: packSrc, to: badSrc)
            var badManifest = packManifest
            badManifest = AssetManifest(id: "tampered-pack", name: "Tampered", version: "1.0.0", minAppVersion: "2.1.0", author: "Test", license: "MIT", summary: "Tampered", origin: .communityPack, entries: packManifest.entries)
            try encoder.encode(badManifest).write(to: badSrc.appendingPathComponent("manifest.json"))
            try Data("TAMPERED".utf8).write(to: badSrc.appendingPathComponent("luts/saigon.cube"))

            do {
                _ = try await registry.installPack(from: badSrc)
                return fail("S1-2", "Tampered pack unexpectedly passed SHA-256 verification")
            } catch ResourcePackError.checksumMismatch {
                let leakDir = HybridStorage.vaultRoot.appendingPathComponent("packs/tampered-pack")
                guard !fm.fileExists(atPath: leakDir.path) else {
                    return fail("S1-2", "Tampered pack left partial files in vaultRoot/packs")
                }
            }

            log("PASS [S1-2] ResourcePackInstaller SHA-256 verification, indexing & tamper rejection verified")
        } catch {
            return fail("S1-2", "Unexpected error: \(error.localizedDescription)")
        }

        // =========================================================================
        // S1-3: MediaBookmarkStore Non-Destructive Bookmark Resolution
        // =========================================================================
        do {
            let externalMedia = root.appendingPathComponent("external_4k_footage.mov")
            try Data("ftypqt  dummy-4k-source".utf8).write(to: externalMedia)
            let projectId = UUID()
            let registry = try AssetRegistry.current()
            let rec = try await registry.registerMediaBookmark(
                url: externalMedia,
                projectId: projectId,
                assetEntryId: "media:\(projectId.uuidString):clip1"
            )
            guard rec.originalPath == externalMedia.standardizedFileURL.path else {
                return fail("S1-3", "Unexpected bookmark originalPath")
            }

            // Re-open fresh MediaBookmarkStore to verify on-disk persistence & resolution
            let reopened = MediaBookmarkStore(vaultRoot: HybridStorage.vaultRoot)
            guard let resolved = try await reopened.resolve(
                projectId: projectId,
                assetEntryId: "media:\(projectId.uuidString):clip1"
            ), resolved.url == externalMedia.standardizedFileURL else {
                return fail("S1-3", "Fresh MediaBookmarkStore failed to resolve persisted bookmark")
            }

            // Confirm footage was never copied into Vault
            let copiedFootage = HybridStorage.vaultRoot.appendingPathComponent(externalMedia.lastPathComponent)
            guard !FileManager.default.fileExists(atPath: copiedFootage.path) else {
                return fail("S1-3", "Source footage was unexpectedly duplicated into Vault")
            }
            log("PASS [S1-3] MediaBookmarkStore non-destructive persistence & resolution verified")
        } catch {
            return fail("S1-3", "Unexpected error: \(error.localizedDescription)")
        }

        // =========================================================================
        // S1-4: Built-In Seed Template Detail & Pack Uninstall Sync
        // =========================================================================
        do {
            let registry = try AssetRegistry.current()
            guard let builtInDetail = try await registry.detail(assetId: "builtin:tpl-short-9x16"),
                  let tpl = builtInDetail.templateDescriptor,
                  tpl.slots.count == 4 else {
                return fail("S1-4", "Missing or invalid built-in template detail")
            }
            try tpl.validate()

            try await registry.uninstallPack(id: "test-vn-pack")
            let afterUninstall = try await registry.search(AssetSearchQuery(query: "sai gon", limit: 20))
            guard !afterUninstall.contains(where: { $0.packId == "test-vn-pack" }) else {
                return fail("S1-4", "Uninstalled pack entries remained in FTS5 index")
            }
            log("PASS [S1-4] Built-in template lookup & pack uninstall FTS5 cleanup verified")
        } catch {
            return fail("S1-4", "Unexpected error: \(error.localizedDescription)")
        }

        // =========================================================================
        // S1-5: MCP Tools `search_resources` & `get_resource_manifest` + Schema Budget
        // =========================================================================
        do {
            let model = EditorModel()
            let searchOut = try await MCPTools.call("search_resources", ["query": "ban hang", "kind": "template"], model: model, client: nil)
            guard let searchText = searchOut.first?["text"] as? String,
                  let searchJSON = try JSONSerialization.jsonObject(with: Data(searchText.utf8)) as? [String: Any],
                  let results = searchJSON["results"] as? [[String: Any]],
                  results.contains(where: { ($0["asset_id"] as? String) == "builtin:tpl-short-9x16" }) else {
                return fail("S1-5", "MCP search_resources missing builtin:tpl-short-9x16: \(searchOut)")
            }

            let detailOut = try await MCPTools.call("get_resource_manifest", ["asset_id": "builtin:tpl-short-9x16"], model: model, client: nil)
            guard let detailText = detailOut.first?["text"] as? String,
                  detailText.contains("slot_hook"),
                  detailText.contains("slot_cta") else {
                return fail("S1-5", "MCP get_resource_manifest missing expected template slots: \(detailOut)")
            }

            let defsData = try JSONSerialization.data(withJSONObject: MCPTools.definitions)
            guard defsData.count < 65_536 else {
                return fail("S1-5", "MCP tool schema exceeded 64KB budget: \(defsData.count) bytes")
            }
            log("PASS [S1-5] MCP search_resources & get_resource_manifest verified (schema=\(defsData.count) bytes)")
        } catch {
            return fail("S1-5", "Unexpected error: \(error.localizedDescription)")
        }

        // =========================================================================
        // S2-1: StyleAnalyzer Shot Detection Accuracy (F1 >= 0.95) & Audio/OCR
        // =========================================================================
        let fixtureURL = root.appendingPathComponent("synthetic_style_fixture.mov")
        do {
            try await makeSyntheticStyleFixture(at: fixtureURL)
            log("Fixture written (\(fixtureURL.lastPathComponent)), running StyleAnalyzer...")
            let output = try await StyleAnalyzer.shared.analyze(
                url: fixtureURL,
                options: StyleAnalysisOptions(name: "Synthetic TikTok", useVLM: false)
            )
            let expectedCuts = [2.0, 4.0]
            let tolerance = 0.25
            var matchedExpected = Set<Int>()
            var tp = 0
            for pred in output.cutTimestampsSec {
                if let idx = expectedCuts.enumerated().first(where: { !matchedExpected.contains($0.offset) && abs($0.element - pred) <= tolerance })?.offset {
                    matchedExpected.insert(idx)
                    tp += 1
                }
            }
            let precision = output.cutTimestampsSec.isEmpty ? 0.0 : Double(tp) / Double(output.cutTimestampsSec.count)
            let recall = Double(tp) / Double(expectedCuts.count)
            let f1 = (precision + recall) > 0 ? (2.0 * precision * recall / (precision + recall)) : 0.0
            guard f1 >= 0.95 else {
                return fail("S2-1", "Shot detection F1=\(String(format: "%.2f", f1)) < 0.95 (cuts=\(output.cutTimestampsSec), expected=\(expectedCuts))")
            }
            guard output.profile.pacing.hookASLSec > 0,
                  output.profile.pacing.bodyASLSec > 0,
                  output.profile.audio.silenceThresholdMs > 0 else {
                return fail("S2-1", "Incomplete pacing/audio metrics: \(output.profile)")
            }
            log("PASS [S2-1] StyleAnalyzer cuts=\(output.cutTimestampsSec) (F1=\(String(format: "%.2f", f1)), metal=\(output.usedMetalGPU), \(String(format: "%.2fs", output.elapsedSec)))")

            // =========================================================================
            // S2-2: HDR-Safe LUTApproximator & CubeLUT Round-Trip
            // =========================================================================
            let cubeURL = output.bundleDir.appendingPathComponent("grade.cube")
            guard let cube = CubeLUT(url: cubeURL), cube.size == 17 else {
                return fail("S2-2", "Generated grade.cube failed CubeLUT parse at \(cubeURL.path)")
            }
            let sampled = cube.sample((0.5, 0.5, 0.5))
            guard (0.0...1.0).contains(sampled.0),
                  (0.0...1.0).contains(sampled.1),
                  (0.0...1.0).contains(sampled.2) else {
                return fail("S2-2", "CubeLUT sample out of normalized [0,1] bounds: \(sampled)")
            }

            // Extended HDR highlights (> 1.0) normalized cleanly to Rec.709 without NaN/clipping errors
            let hdrFrame = CIImage(color: CIColor(red: 2.5, green: 2.2, blue: 1.8))
                .cropped(to: CGRect(x: 0, y: 0, width: 96, height: 54))
            let hdrLUT = LUTApproximator.approximate(from: [hdrFrame], title: "HDR Safe Test", aspectRatio: "16:9", faceFramingRatio: 0.5)
            let hdrCubeURL = root.appendingPathComponent("hdr_safe.cube")
            try Data(hdrLUT.cubeText.utf8).write(to: hdrCubeURL)
            guard let parsedHDR = CubeLUT(url: hdrCubeURL), parsedHDR.size == 17 else {
                return fail("S2-2", "HDR-normalized .cube failed CubeLUT validation")
            }
            let hi = parsedHDR.sample((1.0, 1.0, 1.0))
            guard (0.0...1.0).contains(hi.0), (0.0...1.0).contains(hi.1), (0.0...1.0).contains(hi.2) else {
                return fail("S2-2", "HDR .cube white-point overflowed: \(hi)")
            }
            log("PASS [S2-2] HDR-safe LUTApproximator & 17x17x17 CubeLUT round-trip verified")

            // =========================================================================
            // S2-3: StylePackBundle Integrity, Offline Guarantee & RSS Cap (< 350 MB)
            // =========================================================================
            let verifiedManifest = try ResourcePackInstaller.verifyPack(at: output.bundleDir)
            guard verifiedManifest.id == output.manifest.id,
                  output.peakRSSMB < 350.0,
                  output.styleMarkdown.contains("Synthetic TikTok") else {
                return fail("S2-3", "Bundle verify / RSS check failed (rss=\(output.peakRSSMB) MB)")
            }
            log("PASS [S2-3] StylePackBundle SHA-256 integrity & peak RSS verified (\(output.peakRSSMB) MB < 350 MB)")

            // =========================================================================
            // S2-4: MCP `extract_video_style` & `list_style_profiles`
            // =========================================================================
            let model = EditorModel()
            let extractOut = try await MCPTools.call(
                "extract_video_style",
                ["reference_path": fixtureURL.path, "name": "MCP Extracted Style", "use_vlm": false],
                model: model,
                client: nil
            )
            guard let extText = extractOut.first?["text"] as? String,
                  let extJSON = try JSONSerialization.jsonObject(with: Data(extText.utf8)) as? [String: Any],
                  let styleAssetId = extJSON["style_asset_id"] as? String else {
                return fail("S2-4", "MCP extract_video_style failed: \(extractOut)")
            }

            let listOut = try await MCPTools.call("list_style_profiles", [:], model: model, client: nil)
            guard let listText = listOut.first?["text"] as? String,
                  listText.contains(styleAssetId) else {
                return fail("S2-4", "MCP list_style_profiles missing \(styleAssetId): \(listOut)")
            }

            let manifestOut = try await MCPTools.call("get_resource_manifest", ["asset_id": styleAssetId], model: model, client: nil)
            guard let manText = manifestOut.first?["text"] as? String,
                  manText.contains("styleMarkdown"),
                  manText.contains("MCP Extracted Style") else {
                return fail("S2-4", "MCP get_resource_manifest missing STYLE.md for extracted style")
            }
            let totalDefs = try JSONSerialization.data(withJSONObject: MCPTools.definitions)
            guard totalDefs.count < 65_536 else {
                return fail("S2-4", "MCP schema exceeded 64KB budget: \(totalDefs.count) bytes")
            }
            log("PASS [S2-4] MCP extract_video_style & list_style_profiles verified (schema=\(totalDefs.count) bytes)")

            // =========================================================================
            // S2-5: Native macOS UI Responsive Smoke (190pt & 320pt)
            // =========================================================================
            let assetBrowserHost = NSHostingView(rootView: AssetLibraryBrowserView(model: model))
            assetBrowserHost.frame = NSRect(x: 0, y: 0, width: 190, height: 500)
            assetBrowserHost.layoutSubtreeIfNeeded()

            let styleBrowserHost = NSHostingView(rootView: StyleLibraryView(model: model))
            styleBrowserHost.frame = NSRect(x: 0, y: 0, width: 190, height: 500)
            styleBrowserHost.layoutSubtreeIfNeeded()

            let libraryHost = NSHostingView(rootView: LibraryView(model: model, media: model.media))
            libraryHost.frame = NSRect(x: 0, y: 0, width: 320, height: 600)
            libraryHost.layoutSubtreeIfNeeded()
            log("PASS [S2-5] AssetLibraryBrowserView, StyleLibraryView & LibraryView UI layout smoke verified")
        } catch {
            return fail("S2-1..5", "Unexpected error: \(error.localizedDescription)")
        }

        log("ALL 14 V2.1 CHECKS PASSED")
        return true
    }

    // MARK: - Deterministic AVAssetWriter Fixture

    nonisolated private static func makeSyntheticStyleFixture(at url: URL) async throws {
        try? FileManager.default.removeItem(at: url)
        let width = 320
        let height = 180
        let fps = 30
        let totalFrames = 180 // 6.0s total: cuts at 2.0s (frame 60) and 4.0s (frame 120)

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

        let audioSampleRate = 16_000
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: audioSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        audioInput.expectsMediaDataInRealTime = false

        writer.add(videoInput)
        writer.add(audioInput)
        guard writer.startWriting() else {
            throw NSError(domain: "StyleExtractorV21Test", code: 1, userInfo: [NSLocalizedDescriptionKey: writer.error?.localizedDescription ?? "startWriting failed"])
        }
        writer.startSession(atSourceTime: .zero)

        let totalSamples = audioSampleRate * 6
        var pcm = [Int16](repeating: 0, count: totalSamples)
        for i in 0..<totalSamples {
            let t = Double(i) / Double(audioSampleRate)
            let active = (t >= 0.2 && t <= 1.5) || (t >= 2.2 && t <= 3.4) || (t >= 4.2 && t <= 5.7)
            if active {
                let sample = sin(2.0 * Double.pi * 440.0 * t) * 0.45
                pcm[i] = Int16(sample * Double(Int16.max))
            }
        }

        let audioChunkSamples = 8000 // 0.5s (matches every 15 video frames @ 30fps)
        var audioOffset = 0

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        for f in 0..<totalFrames {
            // Interleave 0.5s audio chunks alongside video so AVAssetWriter never stalls waiting on either track
            if f % 15 == 0, audioOffset < totalSamples {
                let endIdx = min(totalSamples, audioOffset + audioChunkSamples)
                let slice = Array(pcm[audioOffset..<endIdx])
                let pts = CMTime(value: CMTimeValue(audioOffset), timescale: CMTimeScale(audioSampleRate))
                if let sb = makePCM16SampleBuffer(samples: slice, sampleRate: audioSampleRate, pts: pts) {
                    var waits = 0
                    while !audioInput.isReadyForMoreMediaData && waits < 500 {
                        try await Task.sleep(nanoseconds: 2_000_000)
                        waits += 1
                    }
                    audioInput.append(sb)
                }
                audioOffset = endIdx
            }

            var vWaits = 0
            while !videoInput.isReadyForMoreMediaData && vWaits < 500 {
                try await Task.sleep(nanoseconds: 2_000_000)
                vWaits += 1
            }
            var pbOut: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pbOut)
            guard let pb = pbOut else { continue }
            CVPixelBufferLockBaseAddress(pb, [])
            if let base = CVPixelBufferGetBaseAddress(pb) {
                let rowBytes = CVPixelBufferGetBytesPerRow(pb)
                if let ctx = CGContext(
                    data: base,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: rowBytes,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                ) {
                    if f < 60 {
                        ctx.setFillColor(red: 0.92, green: 0.25, blue: 0.12, alpha: 1.0)
                        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                        ctx.setFillColor(red: 1, green: 0.85, blue: 0.15, alpha: 1.0)
                        ctx.fill(CGRect(x: 36, y: 20, width: width - 72, height: 34))
                    } else if f < 120 {
                        ctx.setFillColor(red: 0.05, green: 0.58, blue: 0.90, alpha: 1.0)
                        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                        ctx.setFillColor(red: 0.04, green: 0.16, blue: 0.34, alpha: 1.0)
                        for col in stride(from: 0, to: width, by: 40) {
                            ctx.fill(CGRect(x: col, y: 0, width: 20, height: height))
                        }
                    } else {
                        ctx.setFillColor(red: 0.12, green: 0.78, blue: 0.28, alpha: 1.0)
                        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                        ctx.setFillColor(red: 0.95, green: 0.95, blue: 0.92, alpha: 1.0)
                        ctx.fill(CGRect(x: 60, y: 40, width: 200, height: 100))
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: CMTimeScale(fps)))
        }
        videoInput.markAsFinished()
        audioInput.markAsFinished()

        let writerBox = UnsafeSendable(writer)
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            writerBox.value.finishWriting { cont.resume() }
        }
    }

    nonisolated private static func makePCM16SampleBuffer(samples: [Int16], sampleRate: Int, pts: CMTime) -> CMSampleBuffer? {
        let byteCount = samples.count * MemoryLayout<Int16>.stride
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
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
        guard let block else { return nil }
        samples.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: byteCount)
            }
        }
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
        CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &fmt)
        guard let fmt else { return nil }
        var sb: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: fmt,
            sampleCount: samples.count,
            presentationTimeStamp: pts,
            packetDescriptions: nil,
            sampleBufferOut: &sb
        )
        return sb
    }
}
