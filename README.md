<h1 align="center">Hybrid Editor (<code>hybrid_edit_vid</code>)</h1>

<p align="center">
  <strong>AI-Native macOS Video Editor built on Editroom (Swift · SwiftUI · AVFoundation · Metal · MCP)</strong><br />
  <sub>Transitional AI Agent Editing + Vietnamese Smart A-Roll + Metal Style Clone + AI Audio Studio + Dual-Mode Google Media (`78` MCP Tools)</sub>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-0568FD?style=flat" alt="License: MIT" /></a>
  <img src="https://img.shields.io/badge/Platform-macOS%20Apple%20Silicon%20(M4%20Pro)-212123?style=flat" alt="Platform: macOS Apple Silicon" />
  <img src="https://img.shields.io/badge/Stack-Swift%20%2B%20Metal%20%2B%20SQLite%20FTS5%20%2B%20MCP-18181b?style=flat" alt="Stack" />
</p>

<p align="center">
  <a href="#overview"><strong>🇬🇧 English</strong></a> · <a href="#tiếng-việt"><strong>🇻🇳 Tiếng Việt</strong></a>
</p>

---

## Overview

**Hybrid Editor (`hybrid_edit_vid`)** is a native macOS Apple Silicon AI-hybrid video editor built atop [`robbietilton/Editroom`](https://github.com/robbietilton/Editroom) (`MIT`). It pairs a responsive SwiftUI + AVFoundation + Metal timeline with an **in-app AI Agent Chat (`⌘L`)**, extensible **GitHub `SKILL.md` / Plugin system**, **ComfyUI Google Colab & Stock Media integrations**, and a **Smart Vietnamese A-Roll + 3-Tier B-Roll engine**.

> **Legacy Archive:** The earlier Rust + Slint prototype based on `jub0t/Concat` is preserved intact on the [`archive/concat-m1`](../../tree/archive/concat-m1) branch (`concat-m1-archive` tag).

### Key Capabilities (`M1-E` → `v2.3.1` Complete Capabilities)

| Milestone | Scope | Highlights |
| :--- | :--- | :--- |
| **M1-E → M6-E** | Guardrails, UI, Providers & 4K E2E | `HybridStorage` (`HYBRID_EDIT_DATA_DIR`), `SessionLease` (`0o600`, `SIGKILL` recovery), `AgentTurn` (`⌘Z` unified undo), Keychain `SecretStore`, `SkillRegistry`, 2-tier `PluginHost`, ComfyUI Colab/Stock, Whisper Metal + VAD + SQLite FTS5 (`đ -> d`), IPv4/IPv6 `[::1]` MCP hardening |
| **v1.1 → v1.3** | Audit Fixes, VN Suite & Auto-Reframe | Multimodal chat (`inlineData`/`image_url`), Stop rollback, word-level CapCut/Karaoke captions, `auto_duck_bgm`, `beat_sync_cuts`, visual `Library > B-Roll`, Apple Vision `AutoReframeEngine` (`16:9 → 9:16`), curated ComfyUI gallery & WS progress |
| **v2.0** | Release CI/CD & Explore | `Settings > Explore` catalog (`ExploreCatalogStore`, `browse_catalog`, `vietnamese-cinematic-pack`), Sparkle `appcast.xml`, `scripts/package-dmg.sh` & GitHub Actions CI |
| **v2.1** | Asset Registry & Style Extractor | Unified SQLite3 WAL + FTS5 catalog (`AssetRegistry` + `MediaBookmarkStore` + SHA-256 `ResourcePackInstaller`), Metal NV12 shot boundary detector (`F1 = 1.00`), HDR-safe `17×17×17` `.cube` LUT approximator, `StyleProfile` Vault |
| **v2.2.0** | Templates & Controlled Style Clone | `TemplateInstantiator` (`4` `SlotFitPolicy` modes + stretch ripple), `StyleClonePlanner` dry-run diff + 5 intensity sliders & 120Hz CoreAnimation `StyleDiffOverlayLayer`, `Clip.isLocked` (`⌥L`), `expected_revision` → `REVISION_CONFLICT` |
| **v2.2.1** *(in `v2.3.0`)* | Stability, Unified UI & Agent Onboarding | Fixed Antigravity `agy` `--print=` flag & `--disable-slash-commands`, CoreAudio safe fallback in `AudioStream`, consolidated 3-tab `AI & Connections` settings (`gemini-4-hydrogen` default), `AgentDiagnosticsService` + First-Launch Onboarding wizard |
| **v2.3.0 → v2.3.1** | Script Cut, Metal FX, Audio Studio & Google Media | Transcript-synced cut (`TranscriptMap`) + `AutoPunchIn` + 5 Metal FX (`4K60`) + `AutoSFXEngine`; **AI Audio Studio** (3-tier TTS `-16 LUFS`, `ACE-Step 1.5` MIT, `Stable Audio Open 1.0`); **Dual-Mode Google Media Studio** (`Nano Banana 2.1`, `Omni 1.2 Flash`, `Google Flow` Bridge + 0%-idle-CPU `DispatchSource` Flow Inbox, `AppleSiliconGovernor`, APFS `clonefile`); `8` built-in runtime skills & Sparkle EdDSA auto-update |

---

## Repository Structure

```text
hybrid_editor/
├── editroom/                    # Native macOS Xcode project (`Editroom.xcodeproj`, SwiftUI/AVFoundation/Metal)
│   ├── Editroom/
│   │   ├── App/                 # App entry point & offline deterministic test runners
│   │   ├── Agent/               # Multi-provider AI backend & ChatSessionStore
│   │   ├── Engine/              # PlaybackEngine, CompositionBuilder, Exporter, Transcripts
│   │   ├── Extensions/          # SecretStore, SkillRegistry, PluginHost, ExploreCatalog
│   │   ├── MCP/                 # HTTP MCPServer, SessionLease, AgentConnect, Diagnostics & 78 MCP tools (43 core + 35 Hybrid)
│   │   ├── Model/               # EditorModel, Project, AgentTurn, HybridStorage, Workspace
│   │   ├── Providers/           # Audio/ (TTS, ACE-Step, Stable Audio), Google/ (Gemini & Flow), ComfyUI/, Stock/, Speech/, BRoll/
│   │   ├── Registry/            # AssetRegistry, AssetDatabase (SQLite FTS5 VN), BuiltInAssetSeeds, Templates
│   │   └── UI/                  # AgentChatPanel, Unified Settings, AudioStudioView, GoogleMediaStudioView, Timeline
│   └── Vendor/ffmpeg/           # LGPL-2.1+ FFmpeg sidecar binary
├── assets/
│   ├── catalog/                 # Community Explore Skills & Plugins JSON catalog (`community_catalog.json`)
│   ├── comfy-workflows/         # Curated ComfyUI API templates (`flux_schnell`, `flux_dev`, `wan21_i2v`, `stable_audio_sfx`)
│   ├── editor-skills/           # Runtime video-editing SKILL.md workflows (8 built-in skills)
│   ├── plugins/                 # Sample Tier B asset pack (`vietnamese-cinematic-pack`)
│   └── colab/                   # `editroom_comfyui_colab.ipynb` (Cloudflare/Tailscale GPU setup)
├── scripts/
│   └── package-dmg.sh           # Self-contained macOS DMG + SHA-256 + Sparkle EdDSA appcast.xml packager
├── specs/                       # Spec Kit design specs, contracts & checklists (`001..015`)
├── docs/
│   ├── ARCHITECTURE.md          # Detailed invariants (`I1–I6`), MCP tools & 3-tier B-roll ladder
│   ├── kit/                     # Antigravity Starter Kit docs
│   └── superpowers/             # Superpowers completion specs (`v2.3.1 → v3.0`) & plans
├── .specify/                    # Constitution v2.0.0 & Spec Kit templates
├── .agents/                     # Dev-workflow skills & Graphify rules
├── PROJECT.md                   # Engineering changelog & empirical M4 Pro test metrics
├── LICENSE                      # MIT License
└── THIRD_PARTY_NOTICES.md       # Attributions (Editroom, Sparkle, FFmpeg, SQLite3, ACE-Step 1.5, Stable Audio Open, Google APIs)
```

---

## Build & Empirical Test Suites (macOS Apple Silicon)

Open `editroom/Editroom.xcodeproj` in Xcode, or build and run all **14 offline verification suites** from Terminal:

```bash
# 1. Build Debug (ad-hoc signed locally, Apple Silicon batching off for clean incremental speed)
xcodebuild -project editroom/Editroom.xcodeproj -scheme Editroom -configuration Debug \
  -derivedDataPath /tmp/hybrid_edit_editroom_dd ONLY_ACTIVE_ARCH=YES SWIFT_ENABLE_BATCH_MODE=NO \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO build

BIN="/tmp/hybrid_edit_editroom_dd/Build/Products/Debug/Hybrid Editor.app/Contents/MacOS/Hybrid Editor"

# 2. Run all 14 offline verification suites
HYBRID_EDIT_DATA_DIR=/tmp/hybrid_edit_test_1 "$BIN" --hybrid-test /tmp/hybrid_out_1           # 7/7 checks (T1-T7)
HYBRID_EDIT_DATA_DIR=/tmp/hybrid_edit_test_2 "$BIN" --extensions-test /tmp/hybrid_out_2       # 7/7 checks (E1-E7)
HYBRID_EDIT_DATA_DIR=/tmp/hybrid_edit_test_3 "$BIN" --media-providers-test /tmp/hybrid_out_3  # 6/6 checks (M1-M6)
HYBRID_EDIT_DATA_DIR=/tmp/hybrid_edit_test_4 "$BIN" --smart-editing-test /tmp/hybrid_out_4    # 6/6 checks (S1-S6)
HYBRID_EDIT_DATA_DIR=/tmp/hybrid_edit_test_5 "$BIN" --hardening-4k-test /tmp/hybrid_out_5     # 11/11 checks (H1-H6, V1-V5)
"$BIN" --creator-v12-test                                                                      # 6/6 checks (C1-C6)
"$BIN" --studio-v13-test                                                                       # 5/5 checks (R1-R5)
"$BIN" --ecosystem-v20-test                                                                    # 6/6 checks (D1-D6)
"$BIN" --style-v21-test                                                                        # 14/14 checks (S0-S2)
"$BIN" --clone-v22-test                                                                        # 7/7 checks (C2-1..C2-7)
"$BIN" --stability-v221-test                                                                   # 6/6 checks (S1-S6)
"$BIN" --polish-v23-test                                                                       # 6/6 checks (P1-P6)
"$BIN" --audio-gen-v23-test                                                                    # 6/6 checks (A1-A6)
"$BIN" --google-media-v23-test                                                                 # 6/6 checks (G1-G6)

# 3. Package verified macOS DMG & sign Sparkle appcast.xml (Open-Source Beta)
./scripts/package-dmg.sh --out dist
```

### Installing Open-Source Beta DMG & In-App Sparkle Auto-Updates
- Drag `Hybrid Editor.app` from `Hybrid-Editor-<version>.dmg` into `/Applications` and clear Gatekeeper quarantine once:
  ```zsh
  xattr -cr "/Applications/Hybrid Editor.app"
  ```
- Starting with **`v2.3.0`+**, releases are cryptographically signed via **Sparkle Ed25519 (`SUPublicEDKey`)** so in-app updates (**Hybrid Editor → Check for Updates…**) upgrade cleanly between releases (`v2.3.0 → v2.3.1 → v2.4+`) while preserving `.room` projects, settings, API keys, and `~/.gemini/` MCP config.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and [PROJECT.md](PROJECT.md) for detailed MCP tool schemas, architecture notes, and M4 Pro verification logs.

---

## Tiếng Việt

**Hybrid Editor (`hybrid_edit_vid`)** là trình dựng phim native cho macOS Apple Silicon, xây dựng trên lõi [`robbietilton/Editroom`](https://github.com/robbietilton/Editroom) (`Swift / SwiftUI / AVFoundation / Metal`). Ứng dụng kết hợp chỉnh sửa timeline trực tiếp với tác tử AI (**Agent Chat `⌘L`** + **MCP Server** `78` công cụ, **1-step Undo `⌘Z`**), hệ sinh thái **Skill / Plugin (`8` built-in skills)**, **Metal Style Extractor & Controlled Style Clone**, **Script Cut & 5 hiệu ứng Metal 4K60**, **AI Audio Studio** (`SubtitleVoiceoverEngine` `-16 LUFS`, `ACE-Step 1.5`, `Stable Audio Open 1.0`), **Dual-Mode Google Media Studio** (`Nano Banana 2.1`, `Omni 1.2 Flash`, `Google Flow` Bridge + `DispatchSource` `Flow Inbox`), và tự động cập nhật trong ứng dụng qua **Sparkle EdDSA**.

> **Lưu trữ mã nguồn Concat cũ:** Phiên bản thử nghiệm Rust/Slint trước đây dựa trên `jub0t/Concat` được giữ nguyên tại nhánh [`archive/concat-m1`](../../tree/archive/concat-m1) và tag `concat-m1-archive`.

### Lộ trình hiện tại
- ✅ **Hoàn tất 10/14 Checkpoints (`M1-E → M6-E`, `v1.1 → v2.0`, `v2.1`, `v2.2.0`, `v2.2.1`, `v2.3.0` + chặng chốt nền `v2.3.1`)**, đạt **14/14 bộ kiểm thử offline PASS** trên Apple Silicon cùng bộ cài Open-Source Beta (`Ad-hoc + Sparkle EdDSA`).
- 🎯 **Tiếp theo:** Chặng **`v2.4.0`** (`CP-4.1` Batch Style & Template Queue RAM `< 1.5 GB`, `CP-4.2` On-Demand CoreML ANE Stems + `compare_style_fidelity` → `79` tools) và **`v3.0.0`** (`CP-5.1` Homebrew Cask + `CP-5.2` 4 gói Creator Resource Packs + `--release-v30-test` `16/16` suite).
