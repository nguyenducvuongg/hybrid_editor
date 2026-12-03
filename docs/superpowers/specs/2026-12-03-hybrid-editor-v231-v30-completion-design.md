# Hybrid Editor (`v2.3.1 → v3.0`) Completion Design

**Date:** 2026-12-03  
**Baseline:** `Hybrid Editor v2.3.0` (Build `24`, commit `69a9f6ec`, `main` & `feat/editroom-core`, GitHub Release `v2.3.0`)  
**Scope:** Complete remaining roadmap checkpoints `CP-4.1`, `CP-4.2`, `CP-5.1`, `CP-5.2` + close `v2.3.0` docs/skills/CI/Sparkle debt (`v2.3.1`)  
**Distribution Decision:** Open-Source Beta (`Ad-hoc + Sparkle EdDSA + Homebrew Cask`), keeping optional `--notarize` / Developer ID hooks ready without requiring a \$99/yr Apple Developer account today.

---

## 1. Intent & Why

Hybrid Editor has completed `10 / 14` roadmap checkpoints (`v2.1`, `v2.2.0`, `v2.2.1`, `v2.3.0`), shipping `78` MCP tools (`43` core + `35` Hybrid, `57,754` schema bytes `< 65,536`), `14/14` passing offline test suites, Apple Silicon Metal/VideoToolbox/APFS generative workflows (`GenerativeJobCoordinator`, `ACE-Step 1.5`, `Stable Audio Open 1.0`, `Nano Banana 2.1`, `Omni 1.2 Flash`, `Google Flow Bridge`), and an own-key Sparkle EdDSA feed (`SUPublicEDKey = exQRct4yAPmoWAP18cFriXE9NAusR6kZWLNF4jCIhmI=`).

However, finishing to production quality (`v3.0`) requires both closing 5 pieces of `v2.3.0` debt uncovered by repo audit (`README.md`/`PROJECT.md`/`THIRD_PARTY_NOTICES.md` stuck at `v2.0`, missing built-in editor skills for `v2.2–v2.3`, `2,811`-line `SelfTest.swift` RAM pressure on 7 GB CI runners + `ExtensionsTest.swift` Swift 6 warnings, and an unproven live in-app `v2.3.0 → v2.3.1` Sparkle upgrade) and executing the remaining two feature milestones (`v2.4` Batch Queue + CoreML Stems + Style Fidelity loop, and `v3.0` 4 Vietnamese Creator Resource Packs + Homebrew Cask + 16/16 Release Gate).

---

## 2. Goals, Non-Goals & Anti-Goals

### Goals
1. **Stage 1 (`v2.3.1`, Build `25`):** Eliminate `SelfTest.swift` Release/CI RAM bloat and `ExtensionsTest.swift` Swift 6 warnings; ship **3 new built-in runtime editor skills** (`style-clone-template`, `ai-audio-studio`, `google-media-studio` → `8` total); sync `README.md`, `PROJECT.md`, and `THIRD_PARTY_NOTICES.md` to `v2.3.1`; and empirically verify live in-app **Sparkle EdDSA auto-update (`v2.3.0 → v2.3.1`)** on `/Applications/Hybrid Editor.app`.
2. **Stage 2 (`v2.4.0`, Build `26`, `specs/016`):** Implement `CP-4.1` (`BatchCloneCoordinator` + `BatchCloneQueueView` for 5–10 4K clips within `< 1.5 GB` peak RSS) and `CP-4.2` (`OnDemandStemSeparator` using CoreML/ANE with `AudioVAD + vDSP` fallback + `StyleFidelityScorer` + final Hybrid MCP tool `compare_style_fidelity` bringing total to `79` tools `< 65,536` bytes), gated by `--batch-v24-test` (**15/15 suites PASS**).
3. **Stage 3 (`v3.0.0`, Build `27`, `specs/017`):** Ship `CP-5.1` (**Open-Source Beta distribution**: upgraded `scripts/package-dmg.sh` supporting Ad-hoc + Sparkle EdDSA + optional `--notarize` hook, plus `packaging/homebrew/hybrid-editor.rb` Homebrew Cask) and `CP-5.2` (**4 Vietnamese Creator Resource Packs** with SHA-256 verification + complete commercial license audit), gated by `--release-v30-test` (**16/16 suites PASS**).

### Non-Goals
- Purchasing/enrolling in Apple Developer Program (\$99/yr) or notarizing binaries during this cycle (the CLI flag/script hook remains optional).
- Embedding AI, LLM, TTS, or CoreML stem model weights inside `Hybrid Editor.app`.
- Adding MCP tools beyond `compare_style_fidelity` (protecting the `65,536`-byte MCP tool schema cap; `7,782` bytes remain today).

### Anti-Goals
- Modifying `editroom/Editroom/Model/EditorModel.swift` (`I1` authoritative core remains frozen).
- Breaking `.room` project JSON backward compatibility or altering `ComfyUIClient.galleryPresets` count (`4`, pinned by `StudioV13Test R4`).
- Letting batch 4K cloning or CoreML stem inference compete with live 4K playback/export on Apple Silicon Unified Memory.
- Regressing any of the existing 14 offline verification suites.

---

## 3. Approaches Considered & Final Choice

| Option | Sequence | Trade-offs | Decision |
| :--- | :--- | :--- | :--- |
| **Option 1 (Selected)** | `v2.3.1` (Polish + 3 Skills + CI Slim + Live Sparkle Test) → `v2.4` (Batch + Stems) → `v3.0` (4 Packs + Cask) | Adds one fast maintenance release before `v2.4`, but removes CI OOM risk, equips agents with `v2.2–v2.3` skills immediately, and proves live `v2.3.0 → v2.3.1` Sparkle auto-update in-app before shipping bigger releases. | **Chosen by User** |
| **Option 2** | Straight `v2.4` → `v3.0` (docs/skills/CI deferred to `v3.0`) | Reaches `14/14` checkpoints one cycle sooner, but leaves `v2.3` without built-in agent skills, leaves docs 3 versions stale, and risks OOM on `macos-15` CI. | Rejected |
| **Option 3** | `v3.0` Creator Packs & Cask first → `v2.4` Batch/Stems last | Fastest community pack launch, but breaks natural creator workflow order where batch automation & stem separation power multi-clip production. | Rejected |

**Release Channel Decision:** Open-Source Beta (**Ad-hoc signing + own-key Sparkle EdDSA + Homebrew Cask**). Verified directly in `Sparkle 2.10.1` (`SUUpdateValidator.m`): valid EdDSA signature (`SUPublicEDKey` + `sparkle:edSignature`) plus minimum ad-hoc code signing passes Sparkle validation without Developer ID.

---

## 4. Architecture & Stage Breakdown

### Stage 1 — `v2.3.1` (Build `25`): Polish, Runtime Skills, CI Slimming & Auto-Update Proof
- **CI & Compiler Hygiene:** Wrap `SelfTest.run(...)` implementation body in `#if DEBUG` (keeping `@MainActor enum SelfTest` stub in Release for zero symbol breakage while removing ~2,560 lines from Release arm64 CI builds on 7 GB `macos-15` runners); replace mutable `var resumed` capture in `ExtensionsTest.swift` with `ExtOnceGate: @unchecked Sendable`; ignore `*.code-workspace` in `.gitignore` and remove stray `specs/013-style-clone-and-templates/hybrid_edit_vid.code-workspace`.
- **3 New Built-in Runtime Editor Skills (`5 → 8` total):**
  1. `style-clone-template`: guides `search_resources` / `extract_video_style` → `apply_template` → `plan_style_clone` → `apply_style_clone` with Lock (`⌥L`) safety.
  2. `ai-audio-studio`: guides `generate_voiceover_from_captions` (`strict_sync` / `natural_flow`) → `generate_bgm` (`ace_step_15` / `lyria_35`) → `generate_sfx` (`stable_audio_open`) + `-16 LUFS` & `auto_duck_bgm`.
  3. `google-media-studio`: guides `generate_google_image` (`Nano Banana 2.1`, up to 14 refs) & `generate_google_video` (`Omni 1.2 Flash`, first/last frame transitions) + Flow Inbox workflow inside `AgentTurn`.
  - Seeded identically across `assets/editor-skills/<slug>/SKILL.md`, `SkillRegistry.builtInSkillSpecs`, `ExploreCatalogStore.embeddedCatalog`, and `assets/catalog/community_catalog.json`.
- **Docs & License Sync:** Update `README.md`, `PROJECT.md`, and `THIRD_PARTY_NOTICES.md` to reflect `v2.3.1`, `78` tools (`43` core + `35` Hybrid), `14` test suites, `8` built-in skills, and full license disclosures (`ACE-Step 1.5 MIT`, `Stable Audio Open 1.0 Stability AI Community License`, Gemini Interactions/Files API, `Google Flow Bridge` 0-automation policy).
- **Live Auto-Update Proof:** Build/package `Hybrid-Editor-2.3.1.dmg`, sign via `sign_update`, update `editroom/appcast.xml` (`sparkle:version = 25`), publish `v2.3.1`, and trigger `Check for Updates…` from installed `/Applications/Hybrid Editor.app` (`v2.3.0` Build `24`) to confirm real in-app upgrade.

### Stage 2 — `v2.4.0` (Build `26`, `specs/016`): `CP-4.1` Batch Production & `CP-4.2` On-Demand CoreML Stems
- **`CP-4.1` Batch Style & Template Queue:**
  - `actor BatchCloneCoordinator` reuses `AppleSiliconGovernor` (from `GenerativeJobCoordinator.swift`) to schedule queued 4K clips serially with `autoreleasepool` barriers, pausing automatically during thermal `.critical`, low available memory (`< 1.0 GB`), or active Timeline Playback/Export (`< 1.5 GB` peak RSS across 5–10 4K clips).
  - `BatchCloneQueueView` displays per-job status (`queued`, `cloning`, `review`, `exported`, `failed`), pre-export metrics table (`ASL`, measured `LUFS`, B-Roll slot fill count), per-item dry-run diff preview, and hardware **VideoToolbox** Batch Export.
- **`CP-4.2` On-Demand CoreML Stems & Self-Correction Loop:**
  - `actor OnDemandStemSeparator` manages optional external CoreML `.mlmodelc`/ANE stem weights downloaded on-demand into `HybridStorage.vaultModelsURL/stems/` (`I5`), cleanly separating `Voice`, `BGM`, and `SFX` on Apple Neural Engine, and falling back deterministically to `AudioVAD + vDSP` spectral separation when weights are absent/offline.
  - `StyleFidelityScorer` computes multi-metric distance (`Cut Pacing Δ%`, `LUFS Δ dB`, `Saturation/Contrast Histogram Δ`, `Transition Density Δ`) against target `StyleProfile`.
  - Register final Hybrid MCP tool #32 (`79` total, strictly `< 65,536` bytes): `compare_style_fidelity`, supporting bounded self-correction (`<= 2` iterations) inside a single `AgentTurn` (`⌘Z`).
  - Gate #15: `--batch-v24-test` verifying memory ceiling (`< 1.5 GB`), CoreML + `AudioVAD/vDSP` fallback stem separation, `compare_style_fidelity` JSON budget, and 1-step Undo.

### Stage 3 — `v3.0.0` (Build `27`, `specs/017`): `CP-5.1` Distribution & `CP-5.2` 4 Creator Packs + Commercial Audit
- **`CP-5.1` Distribution Pipeline (`Ad-hoc + Sparkle EdDSA + Homebrew Cask + Optional Notarize`):**
  - Enhance `scripts/package-dmg.sh` to retain zero-config `Ad-hoc + Sparkle EdDSA` default while cleanly supporting optional `--identity` / `--notarize` flags for users who later add Developer ID.
  - Add `packaging/homebrew/hybrid-editor.rb` Homebrew Cask pointing at GitHub Releases `Hybrid-Editor-<ver>.dmg` + SHA-256 + `zap` paths (`~/Library/Application Support/HybridEditor/`) + ad-hoc Gatekeeper caveats (`postflight` / `caveats`).
  - Document `SPARKLE_ED_PRIVATE_KEY` GitHub Secret automation in `.github/workflows/release.yml`.
- **`CP-5.2` 4 Vietnamese Creator Resource Packs & Release Gate (`16/16`):**
  - Build and SHA-256-verify 4 Tier B community resource packs under `assets/packs/`:
    1. `vn-tiktok-fast-sell` (fast jump-cut template, bold punchy caption preset, subtle product LUT, commercial-safe transition SFX)
    2. `vn-talking-head-edu` (explainer rhythm profile, clean minimal captions, Auto Punch-In markers, warm studio grade)
    3. `vn-podcast-reels` (9:16 Auto-Reframe dual-focus template, karaoke pill preset, -16 LUFS voice chain)
    4. `vn-cinematic-vlog` (expanded Saigon/Hanoi color `.cube` LUTs, slow cross-dissolve timing, ambient/foley starter stingers)
  - Update `assets/catalog/community_catalog.json` & `ExploreCatalogStore`, complete full commercial/open-source license matrix in `THIRD_PARTY_NOTICES.md`, and run Gate #16 `--release-v30-test` (**16/16 offline suites PASS**).

---

## 5. Builder Decisions & Constraints Summary

- **Left to Builder during Stage 2 & 3:** exact SwiftUI spacing/table column widths in `BatchCloneQueueView`, exact open-weight stem CoreML `.mlmodelc` manifest mirror URL locked inside `specs/016/contracts/`, and synthetic test fixtures for `--batch-v24-test` & `--release-v30-test`.
- **Hard Guardrails (Non-Negotiable):** Never edit `EditorModel.swift`; keep `.room` JSON backward compatible; keep `ComfyUIClient.galleryPresets` count `== 4`; keep total `MCPTools.definitions` JSON `< 65,536` bytes (`<= 79` tools); never bundle AI weights inside `.app`; run `/Users/nguyenducvuong/.local/bin/graphify update .` after structural code edits.
