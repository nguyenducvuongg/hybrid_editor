# Feature Specification 015: Hybrid Editor v2.3 — Creator Polish, Metal Effects, AI Audio Studio & Dual-Mode Google Media

**Feature Branch:** `main`  
**Version Target:** `2.3.0` (Checkpoints `CP-3.1`, `CP-3.2`, `CP-3.3`, `CP-3.4`)  
**Status:** Active Implementation (Wave 1: `CP-3.1` + `CP-3.2` -> Wave 2: `CP-3.3` + `CP-3.4`)  
**Constitution & Invariants:** [constitution.md](../../.specify/memory/constitution.md) (`I1`–`I6`, `P1`–`P7`)

## 1. Overview

Release `v2.3.0` completes the Creator Polish suite and introduces a closed-loop, Apple Silicon (M-Series) & macOS-native generative media + audio ecosystem shared symmetrically between human editors and external/in-app AI Agents over MCP:

- **Wave 1 (`CP-3.1` + `CP-3.2`) — Creator Polish & GPU FX (`--polish-v23-test`, Gate #12):**
  1. **Text-Based A-Roll Editing (`CP-3.1`):** `TranscriptMap` bidirectional `SourceTime ↔ OutputTime` word-index mapping over V1/A1 timelines, native AppKit `NSTextView` (`TranscriptEditorView` inside `Library > Script`), click-to-seek, filler-word highlighting, and transactional ripple-delete synchronized across V1 + linked A1 + V2+ B-Roll overlays with `10–15 ms` micro-crossfades (0 audio click) and 1-step Undo.
  2. **Auto Punch-In Zoom (`CP-3.1`):** `AutoPunchInEngine` reuses Apple Vision face detection (`AutoReframeEngine.detectFaceCenter`) and `ClipTransform` + `ZoomMove` (`1.08x–1.15x`) in 1 atomic Undo step, strictly skipping locked clips (`I1`, `CP-2.1`).
  3. **5 Metal GPU Transitions & 2 Metal Filters (`CP-3.2`):** `Transitions.metal` (`transition_cross_dissolve`, `transition_exposure_flash`, `transition_whip_pan`, `transition_zoom_blur`, `transition_slide_push`) and `Filters.metal` (`filter_cinematic_glow`, `filter_crisp_vignette`) executed in 1-pass `CIImageProcessorKernel` (`MetalEffectsEngine`) inside both `TimelineCompositor` (SDR Rec.709) and `HDRTimelineCompositor` (HLG Rec.2020), targeting 4K @ 60fps (`< 16.6 ms/frame`) with 100% Preview = Export parity (`I3`).
  4. **Keyword Callouts & Auto-SFX (`CP-3.2`):** `TextBackground` pill/badge rendering inside `TextRenderer`, built-in Keyword Callout templates, and `AutoSFXEngine` querying `AssetRegistry` (`kind == .sfx`) to align `whoosh` / `pop` / `riser` / `click` effects within `< 50 ms` of transition/callout anchors (with procedural 48 kHz WAV synthesis fallback for built-in starter SFX and clean hook to `CP-3.3` Stable Audio generation).

- **Wave 2 (`CP-3.3` + `CP-3.4`) — AI Audio Studio & Dual-Mode Google Media (`--audio-gen-v23-test` & `--google-media-v23-test`, Gates #13 & #14):**
  1. **`GenerativeJobCoordinator` (`actor` off `@MainActor`, `I6`):** 3-lane scheduler (*Cloud API max 3*, *Local Chip M MPS/ANE serial 1 + `autoreleasepool`*, *Google Flow `DispatchSource` 0% idle CPU*), Apple Silicon `ThermalState` + `os_proc_available_memory` governor, streaming downloads (`< 8 MB` RAM), APFS `clonefile` zero-copy import, `PromisedMedia` non-blocking placeholders, `<projectDir>/Generated Media/<Google|Flow|Audio|ComfyUI>/` persistence, and symmetrical User + MCP Agent workflow (`26 → 31` Hybrid MCP tools).
  2. **AI Audio Studio (`CP-3.3`):** 3-tier `SubtitleVoiceoverEngine` (including `gemini-3.8-flash-tts`), `-16 LUFS` normalization, `ACEStepAudioProvider` (MIT BGM via ComfyUI/Sidecar/`lyria-3.5`), and `StableAudioOpenProvider` (`stable_audio_open_10_sfx`), adding MCP tools `generate_voiceover_from_captions`, `generate_bgm`, `generate_sfx`.
  3. **Dual-Mode Google Media Studio (`CP-3.4`):** Official Gemini API (`gemini-nano-banana-2.1` images + `gemini-omni-1.2-flash` video) paired with 100%-ToS-compliant `GoogleFlowBridge` (VideoToolbox keyframe PNG export + prompt clipboard + `DispatchSource` `Flow Inbox` watch folder), adding MCP tools `generate_google_image` and `generate_google_video`.

## 2. Hard Invariants & Acceptance Criteria

- `.room` project JSON remains 100% backward-compatible with `v2.2.x` projects (optional Codable fields only).
- All edits mutate through `EditorModel` / `MCPDraft` transactions preserving 1-step Undo/Redo and respecting `Clip.isLocked` & `Track.locked`.
- Metal compute shaders execute zero-copy via `CIImageProcessorKernel` command buffers without manual `commit()` calls and support both `.BGRA8` and `.RGBAh`.
- Verification gates `--polish-v23-test`, `--audio-gen-v23-test`, and `--google-media-v23-test` are 100% offline deterministic and added to GitHub Actions CI.
