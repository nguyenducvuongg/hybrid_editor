# Tasks — Feature 012: Unified Asset & Template Registry + Style Extractor (`v2.1`)

**Spec:** [spec.md](./spec.md) | **Plan:** [plan.md](./plan.md) | **Contracts:** [asset_registry_and_style_contracts.md](./contracts/asset_registry_and_style_contracts.md)

## CP-0 — Spec Kit & Decoupled Swift Foundation Models (Target: Day 0–1)
- [x] **T001** Update `.specify/feature.json` and create `spec.md`, `plan.md`, `contracts/asset_registry_and_style_contracts.md`, `tasks.md`.
- [x] **T002** Create shared `VietnameseTextNormalizer` in `editroom/Editroom/Registry/VietnameseTextNormalizer.swift` and refactor `BRollFTSIndex.normalizeVietnamese` / `safeFTSQuery` in `editroom/Editroom/Providers/BRoll/BRollIndex.swift` to reuse it.
- [x] **T003 [P]** Implement `AssetManifest`, `AssetEntry`, `AssetDomain`, `AssetKind`, `AssetOrigin`, `MediaBookmarkRecord`, manifest validation guards, and `HybridStorage` Vault/Cache accessors in `editroom/Editroom/Registry/AssetManifest.swift`.
- [x] **T004 [P]** Implement `TemplateDescriptor`, `TemplateCategory`, `TemplateSlot`, `SlotFitPolicy`, `TemplateTrackItem`, and validation guards in `editroom/Editroom/Registry/TemplateDescriptor.swift`.
- [x] **T005 [P]** Implement `StyleProfile` (`schemaVersion: 1`, `PacingProfile`, `AudioProfile`, `ColorProfile`, `CaptionProfile`, `BRollRules`) and validation in `editroom/Editroom/Model/Style/StyleProfile.swift`.
- [x] **T006** Create offline verification suite `StyleExtractorV21Test` (`--style-v21-test`) in `editroom/Editroom/App/StyleExtractorV21Test.swift` and wire test flag into `editroom/Editroom/App/EditroomApp.swift`.
- [x] **T007** Verify incremental `xcodebuild`, `--style-v21-test`, regression suites (`--ecosystem-v20-test`, `--smart-editing-test`), and `graphify update .`.

## CP-1.1 — Unified Asset Registry Core & MCP Resources (Week 1)
- [x] **T010** Implement `MediaBookmarkStore.swift` (macOS Security-Scoped Bookmarks + `.minimalBookmark` DMG/CLI fallback).
- [x] **T011** Implement `AssetDatabase.swift` (`actor`, SQLite3 WAL + FTS5 + triggers `assets_ai/ad/au` + BM25 `< 5 ms` Vietnamese search).
- [x] **T012** Implement `ResourcePackInstaller.swift` (SHA-256 verification & Tier B pack staging) and `AssetRegistry.swift` (`BuiltInResources` + `Vault` scanner).
- [x] **T013** Add starter `BuiltInResources/Manifests/builtin_manifest.json` (3 LUTs, 2 starter templates).
- [x] **T014** Register `search_resources` & `get_resource_manifest` in `editroom/Editroom/MCP/MCPTools+Resources.swift` + extend `--style-v21-test`.

## CP-1.2 — Apple Silicon `StyleAnalyzer` + Metal + UI Browser (Week 2)
- [x] **T020** Implement `StyleCutDetector.metal` + `StyleAnalyzer.swift` (`NV12` `AVAssetReader` + `autoreleasepool` + `CVMetalTextureCache` zero-copy; `0.56s` synthetic, `187.4 MB < 350 MB` peak RSS).
- [x] **T021** Implement `LUTApproximator.swift` (HDR/HLG BT.2020 -> SDR Rec.709 normalization + 17×17×17 `.cube` compatible with `CubeLUT`).
- [x] **T022** Connect `AudioVAD`, `vDSP`, `Loudness`, `MediaAnalyzer.music`, `AutoReframeEngine`, `VNRecognizeTextRequest`, and optional `LocalVLMVisionProvider` -> `StylePackBundle.swift`.
- [x] **T023** Build responsive SwiftUI `AssetLibraryBrowserView.swift` (`"hybrid-asset:<id>"` / `com.hybrid-editor.asset-id` drag-drop) & `StyleLibraryView.swift` (Finder movie drop) integrated into `LibraryView` + `TimelineCanvas`.
- [x] **T024** Register `extract_video_style` & `list_style_profiles` in `editroom/Editroom/MCP/MCPTools+Style.swift` (`schema = 48,104 bytes < 65,536 bytes`).
- [x] **T025** Complete full offline `--style-v21-test` Verification Gate (`14/14 PASS`, `F1 = 1.00`, `metal = true`, HDR `.cube`, 0 network calls, `peakRSS = 187.4 MB`) + CI `.github/workflows/ci.yml` & `release.yml` (ready for user smoke test on real Vietnamese short videos in the `Styles` tab).
