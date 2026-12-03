# Third-Party Notices & Attributions

This repository (`hybrid_edit_vid`) builds on the native macOS Swift/AVFoundation/Metal core of **Editroom** and integrates open-source libraries, CLI tools, and optional remote services listed below.

## Core & Libraries

| Component | Source / Version | License | Notes |
| :--- | :--- | :--- | :--- |
| **Editroom** | [`robbietilton/Editroom`](https://github.com/robbietilton/Editroom) (`490a7aa`) | **MIT** | Native macOS timeline engine, Metal compositor, SwiftUI interface (`editroom/LICENSE`) |
| **Sparkle** | [`sparkle-project/Sparkle`](https://github.com/sparkle-project/Sparkle) (`2.10.1`, SPM) | **MIT** | macOS application update framework |
| **FFmpeg** (bundled sidecar) | `editroom/Vendor/ffmpeg/` (`9.1`) | **LGPL-2.1+** | Separate child process binary (`editroom/Vendor/ffmpeg/README.md`) |
| **SQLite3** | Apple macOS System Library (`libsqlite3`) | **Public Domain** | Persistent FTS5 B-roll context index (`BRollFTSIndex`) |

## Optional Runtime Tools & Integrations

- **`whisper.cpp` (`whisper-cli`)**: MIT License — optional local Metal-accelerated ASR invoked as an external process by `WhisperCPPProvider`.
- **Optional Local TTS Sidecars (`Kokoro`, `Piper`, OpenAI-compatible `/v1/audio/speech`)**: External user-managed processes (`SubtitleVoiceoverEngine` Tier 1/2 fallback alongside macOS `AVSpeechSynthesizer`); no weights bundled in `Hybrid Editor.app`.
- **ACE-Step 1.5**: MIT License — commercial-safe external BGM generation weights run via ComfyUI (`MPS`/Colab) or local ACE-Step 1.5 REST server (`ACEStepAudioProvider`); no model weights bundled in `.app`.
- **Stable Audio Open 1.0**: Stability AI Community License — optional external SFX/Foley generation weights (`StableAudioOpenProvider`); Hybrid Editor surfaces an explicit license-tier notice before activation/download and never bundles weights inside `.app`.
- **Google Gemini API (`Nano Banana 2.1`, `Omni 1.2 Flash`, `Gemini 3.8 TTS`, `Gemini 4`, optional `Lyria 3.5`)**: Subject to Google API Terms of Service using the user's own API key stored in macOS Keychain (`GoogleMediaProvider`, `SubtitleVoiceoverEngine`, `AgentProvider`).
- **Google Flow Companion Bridge**: Opens `https://flow.google` cleanly in the user's default browser (`NSWorkspace.shared.open`) with zero cookie/credential extraction or web automation; local `FlowInboxWatcher` monitors only the user-selected macOS folder via `DispatchSource`.
- **Ollama / LM Studio**: Optional OpenAI-compatible local endpoints for Agent Chat and VLM B-roll visual indexing.
- **ComfyUI (Local Apple Silicon MPS / Google Colab)**: Optional image/video/audio generation over HTTP/WebSocket or Cloudflare / Tailscale / SSH tunnel (`assets/colab/editroom_comfyui_colab.ipynb`).
- **Pexels & Pixabay APIs**: Optional free stock media search & import; per-asset licensing attribution is logged automatically to `Sources.txt`.

## Archived Prototype

- **Concat (`jub0t/Concat`, `v0.2.12`)**: Archived intact on branch `archive/concat-m1` and tag `concat-m1-archive` under its upstream **AGPL-3.0-or-later** license.
