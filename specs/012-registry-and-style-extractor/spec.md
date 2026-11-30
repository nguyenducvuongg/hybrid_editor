# Feature Specification: Unified Asset & Template Registry + Apple Silicon Style Extractor (`v2.1`)

**Feature Branch**: `main` / `feat/editroom-core`  
**Spec Directory**: `specs/012-registry-and-style-extractor`  
**Created**: 2026-11-29  
**Status**: Active (`CP-0` Baseline → `CP-1.2` Complete)  
**Constitution**: [constitution.md](../../.specify/memory/constitution.md) (`v2.0.0`)

## Summary

Deliver a unified macOS Digital Asset Management (`AssetRegistry` + SQLite3 WAL FTS5) across 5 resource domains (`mediaPool`, `creativeAsset`, `effectAndElement`, `template`, `agenticWorkflow`) and an offline-capable Apple Silicon `StyleAnalyzer` (`NV12` zero-copy `CVMetalTextureCache` + Metal compute histogram + `vDSP` audio + HDR-safe Rec.709 `.cube` LUT approximation) that runs completely off `@MainActor` without requiring a rewrite of `EditorModel`, `TimelineCanvas`, or `PreviewSurface`.

---

## User Scenarios & Testing *(mandatory)*

### User Story 1 — Unified Vietnamese FTS5 Asset & Template Registry (`Priority: P1`)
As a macOS video creator and AI Agent collaborator, I want LUTs, SFX, BGM, transitions, filters, elements, templates, workflows, skills, and style profiles indexed in a single SQLite3 FTS5 database with Vietnamese accent & `đ -> d` folding, so both the responsive SwiftUI browser (via AppKit drag-and-drop) and MCP tools locate assets in `< 5 ms` without copying 4K project footage.

- **Independent Test (`CP-0` & `CP-1.1`):**
  1. Register manifests in `BuiltInResources` and isolated `HYBRID_EDIT_DATA_DIR/vault/`, query accented, unaccented, and `đ` keywords (`"Đường phố"`, `"duong pho"`, `"chuyển cảnh"`), verify `< 5 ms` latency.
  2. Verify path traversal (`../`) and tampered `SHA-256` digests are rejected cleanly before registration.

### User Story 2 — Zero-Copy M-Series Metal Style Analyzer (`Priority: P2`)
As a creator importing a reference short video, I want **Hybrid Editor** to extract pacing metrics (`hookASLSec`, `bodyASLSec`, `outroASLSec`, `beatAlignmentRatio`, `punchInZoomRatio`) via hardware `AVAssetReader` NV12 decoding + `CVMetalTextureCache` + `StyleCutDetector.metal` so a 4K 60s video is analyzed in `< 5 s` with peak RSS `< 350 MB` and zero UI stutter.

- **Independent Test (`CP-1.2`):**
  - Run `StyleAnalyzer` on a synthetic deterministic video fixture with known cut points (`useVLM = false`, 0 network calls) and verify shot-boundary `F1 >= 0.95` and peak RSS `< 350 MB`.

### User Story 3 — HDR-Safe Color Approximation, Audio & OCR Profiling (`Priority: P3`)
As a creator, I want `StyleAnalyzer` to normalize HDR/HLG (BT.2020) frames to SDR Rec.709 before generating a 17×17×17 `.cube` LUT loadable by existing `CubeLUT`, and extract audio dynamics (`silenceThresholdMs`, `targetLUFS`, `bgmDuckingDeltaDB`), face framing ratio (`AutoReframeEngine`), and subtitle layout (`VNRecognizeTextRequest`).

- **Independent Test (`CP-1.2`):**
  - Validate generated `grade.cube` parses cleanly via `CubeLUT`, shows no highlight clipping on HDR test input, and saves a complete `StyleProfile` + `STYLE.md` bundle in `Vault/styles/<id>/`.

### User Story 4 — Native macOS Browser UX & Registry/Style MCP Tools (`Priority: P4`)
As a user working in Hybrid Editor, I want to drag assets onto `TimelineCanvas` (`com.hybrid-editor.asset-id`) and drop reference movies from Finder into `StyleLibraryView`, while Antigravity 2.0 accesses `search_resources`, `get_resource_manifest`, `extract_video_style`, and `list_style_profiles`.

- **Independent Test (`CP-1.1` & `CP-1.2`):**
  - Exercise all 4 new MCP tools against an isolated `HYBRID_EDIT_DATA_DIR` vault and verify deterministic JSON payloads + `AssetRegistry` live index synchronization.

---

## Non-Functional Requirements & Apple Silicon Hardware Targets

1. **Strict Off-MainActor Execution (`I6`):** `AssetDatabase`, `AssetRegistry`, `StyleAnalyzer`, and `LUTApproximator` MUST run on Swift `actor`s / background queues; `@MainActor` UI and 120Hz ProMotion AppKit views (`PreviewSurface`, `TimelineCanvas`) MUST NEVER block on disk or Metal work.
2. **Zero-Copy & Memory Cap:** Frame analysis reads `kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange` (`NV12`) with `kCVPixelBufferMetalCompatibilityKey: true`, wraps every `CMSampleBuffer` decode step in `autoreleasepool`, uses `CVMetalTextureCache`, and keeps peak RSS `< 350 MB` for 4K 60s footage.
3. **Incremental Build & `SelfTest.swift` Protection:** Keep `CP-0`/`v2.1` types decoupled from `Project.swift` and `EditorModel.swift` so incremental UI/Registry/Style builds remain fast (~15–25s).
4. **Offline Deterministic Verification (`I5`):** `--style-v21-test` MUST run with `HYBRID_EDIT_DATA_DIR` / `HybridStorage.overrideRootForTests` isolation and `0` network calls.
5. **Security Hygiene:** Enforce relative-path validation (no leading `/` or `~`, no `..` traversal), `SHA-256` hex verification, and macOS bookmark support (`.withSecurityScope` with `.minimalBookmark` fallback for non-sandboxed DMG/CLI environments).
