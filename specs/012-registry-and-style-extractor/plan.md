# Implementation Plan: Unified Asset & Template Registry + Apple Silicon Style Extractor (`v2.1`)

**Branch**: `main` / `feat/editroom-core` | **Date**: 2026-11-29 | **Spec**: [spec.md](./spec.md)

## Summary

Implement `v2.1` incrementally on top of Hybrid Editor's native AppKit/SwiftUI/AVFoundation/Metal architecture without rewriting `EditorModel`, `TimelineCanvas`, `PreviewSurface`, or `WindowRoot`:
- **CP-0 (Foundation & Normalizer):** Lock schemas (`AssetManifest`, `TemplateDescriptor`, `StyleProfile`), extract shared `VietnameseTextNormalizer` (reused by `BRollFTSIndex` & `AssetDatabase`), expose `HybridStorage.vaultRoot`/`cachesRoot`, and wire `--style-v21-test`.
- **CP-1.1 (`AssetRegistry` + FTS5 + MCP Resources):** Implement `AssetDatabase` (`actor`, SQLite3 WAL + FTS5 + BM25), `MediaBookmarkStore`, `ResourcePackInstaller` (SHA-256 verified), `AssetRegistry`, `BuiltInResources/`, and `search_resources` / `get_resource_manifest`.
- **CP-1.2 (`StyleAnalyzer` + Metal + UI + Full `v2.1` Gate):** Implement NV12 zero-copy `StyleAnalyzer` + `StyleCutDetector.metal`, HDR-safe `LUTApproximator` (17×17×17 `.cube` for `CubeLUT`), `AssetLibraryBrowserView` / `StyleLibraryView`, and `extract_video_style` / `list_style_profiles`.

## Technical Context

- **Language/Version:** Swift (`SWIFT_VERSION = 5.0` target setting for upstream compatibility; all new files written strictly `Sendable`, `actor`-isolated, and Swift 6 concurrency clean).
- **Primary Dependencies:** Apple SDK only — `Foundation`, `CryptoKit`, `SQLite3`, `AVFoundation`, `CoreImage`, `Metal`, `Vision`, `Accelerate` (`vDSP`), `AppKit`, `SwiftUI` (zero Python/Node/external runtime bloat).
- **Storage:** SQLite3 WAL + FTS5 at `HybridStorage.vaultRoot/catalog.sqlite`, plus file manifests and `.cube` / `.json` / `STYLE.md` bundles under `HybridStorage.vaultRoot` (`HYBRID_EDIT_DATA_DIR` override for isolated tests).
- **Testing:** Offline deterministic CLI flag `Hybrid Editor --style-v21-test`, alongside existing 8 suites (`--hybrid-test`, `--extensions-test`, `--media-providers-test`, `--smart-editing-test`, `--hardening-4k-test`, `--creator-v12-test`, `--studio-v13-test`, `--ecosystem-v20-test`).
- **Target Platform:** macOS 14.0 deployment target, optimized for macOS 15+ Apple Silicon M-Series (Unified Memory, VideoToolbox Media Engine, Metal TBDR, ANE) and dual-SDK compatibility (Xcode 16 `macos-15` CI + local Xcode 26/27 via `#if compiler(>=6.2)`).

## Constitution Check

| Invariant | Status | Notes |
| :--- | :---: | :--- |
| **I1. Single Command Bus (`EditorModel`)** | PASS | `CP-0`/`v2.1` keeps `EditorModel` as sole timeline mutation door; `Registry` and `StyleAnalyzer` produce immutable `Sendable` descriptors off `@MainActor`. |
| **I2. Live-Attach External MCP** | PASS | New MCP tools (`search_resources`, `get_resource_manifest`, `extract_video_style`, `list_style_profiles`) reuse existing `MCPServer` + `MCPTools+Hybrid`. |
| **I3. Single Renderer Parity** | PASS | Extracted `.cube` LUTs are consumed directly by existing `CubeLUT` + `TimelineCompositor` `CIColorCube` on both Preview & Export. |
| **I4. Non-Destructive Derived Media** | PASS | Source media is referenced via `MediaBookmarkStore` and never modified/duplicated; caches use `HybridStorage.cachesRoot`. |
| **I5. Data/Code Separation** | PASS | Vault and SQLite DB live inside `HybridStorage.vaultRoot` honoring `HYBRID_EDIT_DATA_DIR`. |
| **I6. Off-Thread Heavy Execution** | PASS | `AssetDatabase`, `AssetRegistry`, and `StyleAnalyzer` run on isolated Swift `actor`s with `autoreleasepool` and `CVMetalTextureCache`. |

## Project Structure (`editroom/Editroom/`)

Using Xcode's `PBXFileSystemSynchronizedRootGroup`, new Swift/Metal files placed inside the folders below are automatically compiled into the target:

```text
editroom/Editroom/
├── Registry/
│   ├── VietnameseTextNormalizer.swift   # CP-0: Shared Vietnamese diacritics + đ/Đ folding & safe FTS5 query builder
│   ├── AssetManifest.swift              # CP-0: AssetDomain, AssetKind, AssetManifest, validation + HybridStorage Vault paths
│   ├── TemplateDescriptor.swift         # CP-0: TemplateCategory, TemplateSlot, SlotFitPolicy, TemplateDescriptor
│   ├── MediaBookmarkStore.swift         # CP-1.1: macOS bookmarks (.withSecurityScope / .minimalBookmark fallback)
│   ├── AssetDatabase.swift              # CP-1.1: actor SQLite3 WAL + FTS5 + triggers + BM25 search
│   ├── ResourcePackInstaller.swift      # CP-1.1: SHA-256 verification & Tier B pack installer
│   └── AssetRegistry.swift              # CP-1.1: actor unified indexer & lazy cache over BuiltIn + Vault
├── Model/Style/
│   ├── StyleProfile.swift               # CP-0: StyleProfile schema v1 (Pacing/Audio/Color/Caption/BRoll)
│   └── StylePackBundle.swift            # CP-1.2: Reader/writer for Vault/styles/<id>/ bundle
├── Engine/Style/
│   ├── StyleCutDetector.metal           # CP-1.2: NV12 (Y + CbCr) HSV histogram + frame delta Metal compute kernel
│   ├── StyleAnalyzer.swift              # CP-1.2: actor NV12 CVMetalTextureCache + vDSP + Vision OCR pipeline
│   └── LUTApproximator.swift            # CP-1.2: HDR/HLG -> Rec.709 normalization + 17x17x17 .cube generator
├── MCP/
│   ├── MCPTools+Resources.swift         # CP-1.1: search_resources, get_resource_manifest
│   └── MCPTools+Style.swift             # CP-1.2: extract_video_style, list_style_profiles
├── UI/Panels/
│   ├── AssetLibraryBrowserView.swift    # CP-1.2: 5-domain responsive SwiftUI browser + NSDraggingSource
│   └── StyleLibraryView.swift           # CP-1.2: Finder movie drop zone + extracted style cards
└── App/
    └── StyleExtractorV21Test.swift      # CP-0 -> CP-1.2: Offline deterministic verification suite (--style-v21-test)
```
