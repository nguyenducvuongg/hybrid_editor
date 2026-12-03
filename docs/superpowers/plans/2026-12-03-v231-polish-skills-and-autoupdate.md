# Hybrid Editor `v2.3.1` Polish, Runtime Skills, CI Slimming & Auto-Update Proof Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use `superpowers:subagent-driven-development` or `superpowers:executing-plans` (native) to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Resolve the 5 audit gaps in `v2.3.0` (`SelfTest.swift` Release/CI RAM bloat, `ExtensionsTest.swift` Swift 6 warnings, missing `v2.2–v2.3` built-in runtime skills, stale `README.md` / `PROJECT.md` / `THIRD_PARTY_NOTICES.md`, and live Sparkle auto-update proof) and ship signed `Hybrid-Editor-2.3.1.dmg` (Build `25`) verified upgrading live from `v2.3.0` (Build `24`).

**Architecture:** Keep all changes tightly scoped outside `EditorModel.swift` and `.room` schemas: gate `SelfTest.swift`'s heavy test bodies under `#if DEBUG` while preserving Debug `--selftest`, mirror the 3 new `SKILL.md` skills symmetrically across `assets/editor-skills/`, `SkillRegistry.builtInSkillSpecs`, `ExploreCatalog.embeddedCatalog`, and `assets/catalog/community_catalog.json`, then cut `v2.3.1` (Build `25`) signed with the existing macOS Keychain Sparkle Ed25519 key (`SUPublicEDKey = exQRct4yAPmoWAP18cFriXE9NAusR6kZWLNF4jCIhmI=`) to verify end-to-end in-app self-update.

**Tech Stack:** Swift 5 / Swift 6 strict concurrency checks, SwiftUI / AppKit, Xcode (`Editroom.xcodeproj`), Sparkle `2.10.1` (`sign_update`, `SPUUpdater`), `hdiutil`, `git`, `graphify`.

**Spec:** [2026-12-03-hybrid-editor-v231-v30-completion-design.md](../../docs/superpowers/specs/2026-12-03-hybrid-editor-v231-v30-completion-design.md)

## Global Constraints
- Never modify `editroom/Editroom/Model/EditorModel.swift` (`I1` frozen).
- Keep `.room` JSON serialization 100% backward compatible.
- Keep `ComfyUIClient.galleryPresets` count at exactly `4` (`StudioV13Test R4`).
- Keep total `MCPTools.definitions` JSON strictly `< 65,536` bytes (`78` tools = `57,754` bytes; add `0` MCP tools in `v2.3.1`).
- Keep `SWIFT_ENABLE_BATCH_MODE=NO` during Xcode/CI builds and run `/Users/nguyenducvuong/.local/bin/graphify update .` after code changes.
- Distribute via Open-Source Beta (`Ad-hoc + Sparkle EdDSA`); never commit private keys, secrets, or `dist/`.

## Review Focus
1. **Release build with `#if DEBUG` around `SelfTest`:** Release configuration (`-configuration Release`) compiles `EditroomApp.swift:400` (`SelfTest.runIfRequested()`) and `ContentView` / `Editroom` cleanly with zero missing symbol errors while keeping Debug `--selftest` intact -> pinned to **Task 1** (`xcodebuild -configuration Release` + Debug check).
2. **Stale `ExploreCatalogStore` cache (`~/Library/Application Support/.../Catalog/community_catalog.json`):** `ExploreCatalogStore` reads existing cache only when `decoded.schemaVersion == 1 && !decoded.entries.isEmpty`; ensure both `ExploreCatalog.embeddedCatalog` and `assets/catalog/community_catalog.json` have `entries.count == 9` (`8` skills + `1` plugin) and validate via fresh isolated dir in `EcosystemV20Test` -> pinned to **Task 2**.
3. **`SkillRegistry` slug validation & existing `Hardening4KBenchmarkTest V5` / `CreatorFeaturesTest C6` assertions:** All 3 new skill slugs (`style-clone-template`, `ai-audio-studio`, `google-media-studio`) must satisfy `SafePath.isValidSlug` (`a-z0-9-_`), seed with `.builtIn` source, and compose clean `SKILL.md` prompts referencing only existing MCP tools -> pinned to **Task 2**.
4. **Swift 6 `@Sendable` data-race fix in `ExtensionsTest.swift`:** `NWListener.stateUpdateHandler` runs on `DispatchQueue` while `withCheckedThrowingContinuation` wraps it; `ExtOnceGate` (`NSLock`) must prevent double-resume and eliminate all 3 `#SendableClosureCaptures` warnings -> pinned to **Task 1**.
5. **Sparkle EdDSA live upgrade continuity (`v2.3.0` Build `24` -> `v2.3.1` Build `25`):** `editroom/appcast.xml` must keep `Version 2.3.0` (or latest item `2.3.1` with `<sparkle:version>25</sparkle:version>`), match exact byte `length` of `Hybrid-Editor-2.3.1.dmg`, pass `sign_update --verify`, and preserve `SUPublicEDKey = exQRct4yAPmoWAP18cFriXE9NAusR6kZWLNF4jCIhmI=` inside `Hybrid Editor.app/Contents/Info.plist` -> pinned to **Task 5**.

---

## File Structure

- Modify: `.gitignore` — ignore `*.code-workspace` files repo-wide.
- Delete: `specs/013-style-clone-and-templates/hybrid_edit_vid.code-workspace` — remove untracked workspace file.
- Modify: `editroom/Editroom/App/ExtensionsTest.swift:51-82` — replace `var resumed` capture with `@unchecked Sendable` `ExtOnceGate`.
- Modify: `editroom/Editroom/App/SelfTest.swift:9-2811` — keep lightweight `@MainActor enum SelfTest` stub in Release and guard heavy benchmark/test bodies with `#if DEBUG`.
- Create: `assets/editor-skills/style-clone-template/SKILL.md` — runtime skill for Style Clone & Templates (`v2.2`).
- Create: `assets/editor-skills/ai-audio-studio/SKILL.md` — runtime skill for Voiceover + ACE-Step 1.5 BGM + Stable Audio Open 1.0 SFX (`v2.3`).
- Create: `assets/editor-skills/google-media-studio/SKILL.md` — runtime skill for Nano Banana 2.1 + Omni 1.2 Flash + Flow Inbox (`v2.3`).
- Modify: `editroom/Editroom/Extensions/SkillRegistry.swift:326-390` — register the 3 new `builtInSkillSpecs` (`5 -> 8` total) and update docstring count.
- Modify: `editroom/Editroom/Extensions/ExploreCatalog.swift:71-143` — add the 3 skills to `embeddedCatalog` (`updatedAt: "2026-12-03"`).
- Modify: `assets/catalog/community_catalog.json` — mirror the 3 new skill entries (`9` entries total).
- Modify: `editroom/Editroom/App/Hardening4KBenchmarkTest.swift:973-994` & `editroom/Editroom/App/EcosystemV20Test.swift:180-200, 230-281` — assert `8` built-in skills (`V5`), `>= 9` catalog entries (`D2`), and version `2.3.1` Build `25` (`D4`/`D5`).
- Modify: `README.md`, `PROJECT.md`, `THIRD_PARTY_NOTICES.md` — sync architecture, counts (`78` MCP tools, `14` suites, `8` skills), and licenses through `v2.3.1`.
- Modify: `editroom/Editroom.xcodeproj/project.pbxproj`, `editroom/Editroom/App/EditroomApp.swift:217-222`, `scripts/package-dmg.sh:30-37`, `editroom/appcast.xml` — bump `2.3.1` (Build `25`) and publish signed Sparkle enclosure.

---

### Task 1: CI RAM Slimming (`SelfTest.swift`), Swift 6 Concurrency Fix (`ExtensionsTest.swift`) & Workspace Hygiene

**Files:**
- Modify: `.gitignore`
- Delete: `specs/013-style-clone-and-templates/hybrid_edit_vid.code-workspace`
- Modify: `editroom/Editroom/App/ExtensionsTest.swift:50-82`
- Modify: `editroom/Editroom/App/SelfTest.swift:9-2811`

**Interfaces:**
- Consumes: `EditroomApp.swift:400` (`SelfTest.runIfRequested()`)
- Produces: `@MainActor enum SelfTest` exposing `nonisolated static func runIfRequested()` in both `DEBUG` and `Release`, and `private final class ExtOnceGate: @unchecked Sendable` in `ExtensionsTest.swift`.

- [ ] **Step 1 (Red):** Reproduce the current 3 `#SendableClosureCaptures` compiler warnings on `ExtensionsTest.swift` and observe `SelfTest.swift` compiling unconditionally in Release:

```bash
grep -rn 'resumed' editroom/Editroom/App/ExtensionsTest.swift
```
Expected: lines `64, 66, 69, 73` use mutable `var resumed = false` captured inside `@Sendable` `NWListener.stateUpdateHandler`.

- [ ] **Step 2:** Ignore `*.code-workspace` in `.gitignore` and remove untracked `specs/013-style-clone-and-templates/hybrid_edit_vid.code-workspace`:

```bash
printf "\n*.code-workspace\n" >> .gitignore
rm -f specs/013-style-clone-and-templates/hybrid_edit_vid.code-workspace
```

- [ ] **Step 3:** Fix `ExtensionsTest.swift:50-82` by introducing `private final class ExtOnceGate: @unchecked Sendable` (matching `AudioGenV23Test` / `GoogleMediaV23Test`) and replacing `var resumed = false` with `let gate = ExtOnceGate()` / `guard gate.acquire() else { return }`.

- [ ] **Step 4:** In `SelfTest.swift`, keep lines `1-10` (`@MainActor enum SelfTest`) and `nonisolated static func runIfRequested()` signature outside `#if DEBUG` (with `#if DEBUG` wrapping the `--bench` / `--bench-files` / `--reverse-bench` / `--selftest` body plus `bench`, `benchFiles`, `log`, `makeTestClip`, `transferFunction`, `lumaSamples`, `export`, and `run`, while Release `runIfRequested()` is a no-op).

- [ ] **Step 5 (Green):** Build both **Debug** and **Release** with `SWIFT_ENABLE_BATCH_MODE=NO` and inspect build logs for `ExtensionsTest.swift` warnings (`0` expected) and Release `** BUILD SUCCEEDED **`:

```bash
xcodebuild -project editroom/Editroom.xcodeproj -scheme Editroom -configuration Release \
  -derivedDataPath /tmp/hybrid_edit_v231_rel_dd ONLY_ACTIVE_ARCH=YES \
  COMPILER_INDEX_STORE_ENABLE=NO SWIFT_COMPILATION_MODE=incremental \
  SWIFT_ENABLE_BATCH_MODE=NO CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO \
  -disableAutomaticPackageResolution build | grep -E "ExtensionsTest\.swift.*warning:|BUILD SUCCEEDED"
```
Expected: `** BUILD SUCCEEDED **` with zero `ExtensionsTest.swift` warnings.

- [ ] **Step 6:** Run Debug `--extensions-test`:

```bash
xcodebuild -project editroom/Editroom.xcodeproj -scheme Editroom -configuration Debug \
  -derivedDataPath /tmp/hybrid_edit_editroom_dd ONLY_ACTIVE_ARCH=YES \
  COMPILER_INDEX_STORE_ENABLE=NO SWIFT_ENABLE_BATCH_MODE=NO \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO -disableAutomaticPackageResolution build
"/tmp/hybrid_edit_editroom_dd/Build/Products/Debug/Hybrid Editor.app/Contents/MacOS/Hybrid Editor" --extensions-test /tmp/v231_ext_check
```
Expected: `EXT-TEST ALL 7 EXTENSION CHECKS PASSED` (exit `0`).

- [ ] **Step 7:** Commit Task 1:

```bash
git add .gitignore editroom/Editroom/App/ExtensionsTest.swift editroom/Editroom/App/SelfTest.swift
git commit -m "chore(v2.3.1): slim Release SelfTest, clear ExtensionsTest Swift 6 warnings & ignore workspace files"
```

---

### Task 2: Add 3 Built-in Runtime Editor Skills (`style-clone-template`, `ai-audio-studio`, `google-media-studio`)

**Files:**
- Create: `assets/editor-skills/style-clone-template/SKILL.md`
- Create: `assets/editor-skills/ai-audio-studio/SKILL.md`
- Create: `assets/editor-skills/google-media-studio/SKILL.md`
- Modify: `editroom/Editroom/Extensions/SkillRegistry.swift:326-390`
- Modify: `editroom/Editroom/Extensions/ExploreCatalog.swift:71-143`
- Modify: `assets/catalog/community_catalog.json`
- Modify: `editroom/Editroom/App/Hardening4KBenchmarkTest.swift:973-994`
- Modify: `editroom/Editroom/App/EcosystemV20Test.swift:180-200`

**Interfaces:**
- Consumes: MCP tool definitions (`search_resources`, `get_resource_manifest`, `extract_video_style`, `list_style_profiles`, `apply_template`, `plan_style_clone`, `apply_style_clone`, `generate_voiceover_from_captions`, `generate_bgm`, `generate_sfx`, `generate_google_image`, `generate_google_video`), `SafePath.isValidSlug(_:)`.
- Produces: `8` entries in `SkillRegistry.builtInSkillSpecs`, `9` entries in `ExploreCatalogStore.embeddedCatalog` & `assets/catalog/community_catalog.json`.

- [ ] **Step 1 (Red):** Update `Hardening4KBenchmarkTest.swift:980-986` (`V5`) to require `expectedIDs.count == 8` and verify `expectedIDs.contains("style-clone-template")`, `"ai-audio-studio"`, and `"google-media-studio"` + verify `SkillRegistry.composePromptSection` includes `plan_style_clone`, `generate_voiceover_from_captions`, and `generate_google_video`. Also update `EcosystemV20Test.swift:188` (`D2`) to assert `decoded.entries.count >= 9`. Run `--hardening-4k-test` to confirm RED before adding skills:

```bash
"/tmp/hybrid_edit_editroom_dd/Build/Products/Debug/Hybrid Editor.app/Contents/MacOS/Hybrid Editor" --hardening-4k-test /tmp/v231_hrd_red
```
Expected: FAIL `[V5]` because `expectedIDs.count` is `5`, not `8`.

- [ ] **Step 2:** Create the 3 runtime `SKILL.md` files with YAML frontmatter (`name`, `description`) and concise numbered workflows using exact MCP tool names:
  - `assets/editor-skills/style-clone-template/SKILL.md` (`name: style-clone-template`): calls `extract_video_style` / `list_style_profiles` / `search_resources` -> `get_resource_manifest` -> `apply_template` -> `plan_style_clone` (inspect locked clips & diff preview) -> `apply_style_clone` inside 1 `AgentTurn` -> `preview_timeline_strip`.
  - `assets/editor-skills/ai-audio-studio/SKILL.md` (`name: ai-audio-studio`): calls `transcribe_aroll` / reads captions -> `generate_voiceover_from_captions(sync_mode: "strict_sync", auto_duck_bgm: true)` -> `generate_bgm` (`ace_step_15` commercial-safe default) -> `generate_sfx` (`stable_audio_open`) aligned `<50ms` at cuts -> verify `-16 LUFS` & `auto_duck_bgm`.
  - `assets/editor-skills/google-media-studio/SKILL.md` (`name: google-media-studio`): calls `generate_google_image` (`gemini-nano-banana-2.1`, up to 14 refs / `reference_clip_ids`) or `generate_google_video` (`first_frame_clip_id`, `last_frame_clip_id`, `duration_sec`, `resolution: "720p"`) inside 1 `AgentTurn` (`⌘Z`), or guides user's `Flow Inbox` assets via `list_media` + `insert_broll_overlay`.

- [ ] **Step 3:** Add the exact same 3 `(id, markdown)` tuples to `SkillRegistry.builtInSkillSpecs` in `SkillRegistry.swift` and update its docstring comment (`Seeds the 8 built-in editor workflow skills`).

- [ ] **Step 4:** Add matching `CommunityCatalogEntry` entries for `"style-clone-template"`, `"ai-audio-studio"`, and `"google-media-studio"` to both `ExploreCatalog.swift` (`updatedAt: "2026-12-03"`) and `assets/catalog/community_catalog.json` (`"updatedAt": "2026-12-03"`).

- [ ] **Step 5 (Green):** Rebuild Debug and run `--hardening-4k-test`, `--creator-v12-test`, `--media-providers-test`, and `--ecosystem-v20-test` (after syncing `EcosystemV20Test` `D4/D5` in Task 4 or keep `D4/D5` checks passing cleanly):

```bash
xcodebuild -project editroom/Editroom.xcodeproj -scheme Editroom -configuration Debug \
  -derivedDataPath /tmp/hybrid_edit_editroom_dd ONLY_ACTIVE_ARCH=YES \
  COMPILER_INDEX_STORE_ENABLE=NO SWIFT_ENABLE_BATCH_MODE=NO \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO -disableAutomaticPackageResolution build
"/tmp/hybrid_edit_editroom_dd/Build/Products/Debug/Hybrid Editor.app/Contents/MacOS/Hybrid Editor" --hardening-4k-test /tmp/v231_hrd_green
"/tmp/hybrid_edit_editroom_dd/Build/Products/Debug/Hybrid Editor.app/Contents/MacOS/Hybrid Editor" --creator-v12-test
```
Expected: `HARDENING-4K ALL 11 HARDENING, V1.1 AUDIT FIX & 4K E2E CHECKS PASSED` (`V5` prints `8 built-in skills auto-seeded`) and `[creator-v12-test] ALL 6 CREATOR V1.2 CHECKS PASSED`.

- [ ] **Step 6:** Commit Task 2:

```bash
git add assets/editor-skills/ assets/catalog/community_catalog.json \
  editroom/Editroom/Extensions/SkillRegistry.swift editroom/Editroom/Extensions/ExploreCatalog.swift \
  editroom/Editroom/App/Hardening4KBenchmarkTest.swift editroom/Editroom/App/EcosystemV20Test.swift
git commit -m "feat(v2.3.1): add 3 built-in runtime skills for Style Clone, AI Audio Studio & Google Media"
```

---

### Task 3: Sync Living Documentation & Third-Party License Inventory (`README.md`, `PROJECT.md`, `THIRD_PARTY_NOTICES.md`)

**Files:**
- Modify: `README.md`
- Modify: `PROJECT.md`
- Modify: `THIRD_PARTY_NOTICES.md`

- [ ] **Step 1:** Update `README.md` (both English & Vietnamese sections):
  - Add `v2.1`, `v2.2.0`, `v2.2.1` (included in `v2.3.0`), `v2.3.0`, and `v2.3.1` rows to Capabilities & Roadmap.
  - Update counts (`78` MCP tools = `43` core + `35` Hybrid, `14` offline verification suites, `8` built-in editor skills).
  - Document the Open-Source Beta distribution workflow (`Hybrid-Editor-<ver>.dmg` + `xattr -cr` + Sparkle EdDSA in-app updates via `SUFeedURL`).
  - Fix example binary path (`"Hybrid Editor.app/Contents/MacOS/Hybrid Editor"` instead of `Editroom.app/Contents/MacOS/Editroom`) and list all 14 CLI test flags.

- [ ] **Step 2:** Append Sections `16`, `17`, `18`, and `19` to `PROJECT.md` documenting implemented milestones `v2.1` (`012`), `v2.2.0` (`013`), `v2.2.1` (`014`), `v2.3.0` (`015`), and `v2.3.1` with observed verification numbers (`78` tools / `57,754` bytes, `14/14` suites PASS, Sparkle EdDSA key activation).

- [ ] **Step 3:** Update `THIRD_PARTY_NOTICES.md` to add explicit sections for:
  - `ACE-Step 1.5` (**MIT License** — commercial-safe external BGM model weights, never bundled in `.app`)
  - `Stable Audio Open 1.0` (**Stability AI Community License** — commercial-tier threshold notice in UI prior to enablement, external weights)
  - `Google Gemini API` (`Nano Banana 2.1`, `Omni 1.2 Flash`, `Gemini 3.8 TTS`, `Gemini 4` chat — user-provided API key / Google API Terms)
  - `Google Flow Companion Bridge` (`https://flow.google` — user-initiated OS browser launch + local `Flow Inbox` `DispatchSource` watcher; zero session hijacking or web automation)
  - `Local Speech / TTS Sidecars` (`whisper.cpp` MIT, optional `Kokoro`/`Piper`/OpenAI-compatible TTS)

- [ ] **Step 4:** Verify markdown links inside `README.md` and `THIRD_PARTY_NOTICES.md` point to real existing paths (`ls` check), then commit Task 3:

```bash
git add README.md PROJECT.md THIRD_PARTY_NOTICES.md
git commit -m "docs(v2.3.1): sync README, PROJECT.md & THIRD_PARTY_NOTICES through v2.3.1"
```

---

### Task 4: Bump Version to `2.3.1` (Build `25`), Run Full 14/14 Offline Verification & Update Graphify

**Files:**
- Modify: `editroom/Editroom.xcodeproj/project.pbxproj` (`MARKETING_VERSION = 2.3.1`, `CURRENT_PROJECT_VERSION = 25` for Debug & Release)
- Modify: `editroom/Editroom/App/EditroomApp.swift:217-222` (`AboutHybridEditorView` fallback `"2.3.1"` / `"25"`)
- Modify: `scripts/package-dmg.sh:32,36` (fallback `2.3.1` / `25`)
- Modify: `editroom/Editroom/App/EcosystemV20Test.swift:246-247,273` (`2.3.1`, `25`)

- [ ] **Step 1:** Update `MARKETING_VERSION = 2.3.1` and `CURRENT_PROJECT_VERSION = 25` (both Debug and Release blocks) in `project.pbxproj`, `EditroomApp.swift`, `package-dmg.sh`, and `EcosystemV20Test.swift` (`D4` & `D5`). *(Also add placeholder `Version 2.3.1` Build `25` entry at top of `editroom/appcast.xml` first so `D4` validates XML before exact byte length/signature replacement in Task 5.)*

- [ ] **Step 2:** Build Debug (`SWIFT_ENABLE_BATCH_MODE=NO`) cleanly with 0 warnings on modified files.

- [ ] **Step 3:** Run **all 14 offline verification suites** sequentially on the Debug `2.3.1 (25)` binary:
  1. `--hybrid-test`
  2. `--extensions-test`
  3. `--media-providers-test`
  4. `--smart-editing-test`
  5. `--hardening-4k-test`
  6. `--creator-v12-test`
  7. `--studio-v13-test`
  8. `--ecosystem-v20-test`
  9. `--style-v21-test`
  10. `--clone-v22-test`
  11. `--stability-v221-test`
  12. `--polish-v23-test`
  13. `--audio-gen-v23-test`
  14. `--google-media-v23-test`
  Expected: **14/14 PASS**, `tools=78`, `bytes=57754` (`< 65,536`), `EditorModel.swift` untouched.

- [ ] **Step 4:** Run `/Users/nguyenducvuong/.local/bin/graphify update .`, clean temp `/tmp/v231_*` dirs, and commit Task 4:

```bash
git add editroom/Editroom.xcodeproj/project.pbxproj editroom/Editroom/App/EditroomApp.swift \
  editroom/Editroom/App/EcosystemV20Test.swift editroom/appcast.xml scripts/package-dmg.sh
git commit -m "chore(release): bump Hybrid Editor to v2.3.1 (Build 25) & verify 14/14 suites"
```

---

### Task 5: Package `Hybrid-Editor-2.3.1.dmg`, Sign EdDSA, Publish GitHub Release & Live-Test Sparkle Self-Update (`2.3.0 → 2.3.1`)

**Files:**
- Modify: `editroom/appcast.xml`
- Output (untracked): `dist/Hybrid-Editor-2.3.1.dmg`, `dist/Hybrid-Editor-2.3.1.dmg.sha256`, `dist/appcast.xml`

- [ ] **Step 1:** Build **Release** (`v2.3.1`, Build `25`, `SWIFT_ENABLE_BATCH_MODE=NO`) and run 4 smoke checks (`--ecosystem-v20-test`, `--stability-v221-test`, `--audio-gen-v23-test`, `--google-media-v23-test`) on the Release binary -> all 4 PASS.

- [ ] **Step 2:** Package `dist/Hybrid-Editor-2.3.1.dmg` via `scripts/package-dmg.sh`, sign it with `sign_update -p` (same macOS Keychain Ed25519 key whose public key `exQRct4yAPmoWAP18cFriXE9NAusR6kZWLNF4jCIhmI=` sits in both `2.3.0` and `2.3.1`), verify with `sign_update --verify`, and update `editroom/appcast.xml` with exact `sparkle:edSignature`, byte `length`, `sparkle:version = 25`, `sparkle:shortVersionString = 2.3.1`, and `pubDate` (keeping `2.3.0` and `2.2.0` items below). Mirror `dist/appcast.xml`.

- [ ] **Step 3:** Re-run `--ecosystem-v20-test` (`D4`/`D5`), commit final `editroom/appcast.xml`, sync `feat/editroom-core` to `main`, create annotated tag `v2.3.1`, and `git push origin main feat/editroom-core v2.3.1`.

- [ ] **Step 4:** Stage `Hybrid-Editor-2.3.1.dmg`, `.sha256`, and `appcast.xml` and publish GitHub Release `Hybrid Editor v2.3.1` (`Latest`) via the browser publisher subagent (`https://github.com/nguyenducvuongg/hybrid_editor/releases/tag/v2.3.1`).

- [ ] **Step 5 (Live End-to-End Auto-Update Verification):** Open the currently installed `/Applications/Hybrid Editor.app` (`v2.3.0` Build `24`), trigger **Hybrid Editor → Check for Updates…**, confirm Sparkle detects `2.3.1 (25)` from `appcast.xml`, verifies EdDSA signature, downloads `Hybrid-Editor-2.3.1.dmg`, installs into `/Applications/Hybrid Editor.app`, and relaunches on **`Version 2.3.1 (Build 25)`**!

---

## Subsequent Stage Plans (Created After `v2.3.1` Ships)
- **`v2.4.0` Plan (`specs/016`, `CP-4.1` & `CP-4.2`):** Authored via `superpowers:writing-plans` immediately after `v2.3.1` so `BatchCloneCoordinator`, `OnDemandStemSeparator`, `StyleFidelityScorer`, and MCP tool #32 (`compare_style_fidelity`) target the clean post-`v2.3.1` repo.
- **`v3.0.0` Plan (`specs/017`, `CP-5.1` & `CP-5.2`):** Authored via `superpowers:writing-plans` after `v2.4.0` to cover Homebrew Cask (`packaging/homebrew/hybrid-editor.rb`), 4 Vietnamese Creator Packs, full license audit, and `16/16` Release Gate.
