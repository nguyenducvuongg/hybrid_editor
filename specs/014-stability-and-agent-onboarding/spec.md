# Feature Specification: Stability Hardening & New-User Agent Onboarding (`v2.2.1`)

**Feature Branch**: `feat/editroom-core`  
**Created**: 2026-12-01  
**Status**: Approved for Implementation  
**Milestones**: `CP-2.3` (Core Stability, `agy` CLI, MCP Hardening & Concurrency) & `CP-2.4` (Settings Option C `AI & Connections`, Guided Agent Setup, Live Connection Tests & First-Launch Onboarding)

## Summary

Stabilize `Hybrid Editor v2.2.0` (`8ec61feb`) for reliable end-user macOS distribution and streamline first-time AI connection setup without modifying `Project.swift` or `EditorModel.swift`.

## Scope & Requirements

### `CP-2.3` — Core Runtime, CLI, MCP & Concurrency Hardening
1. **`CLIProcessAgentProvider` (`AgentProvider.swift`)**:
   - Fix Antigravity (`agy`) CLI `exit 2` argument bug by passing flags before `--print=\(promptPayload)`, enabling `--disable-slash-commands` and `--print-timeout 180s`.
   - Use real hybrid MCP tool names (`begin_agent_turn`, `commit_agent_turn`, `rollback_agent_turn`) in external CLI system note.
   - Extend subprocess `PATH` for Finder-launched GUI sessions, drain `stderr` concurrently without pipe deadlock, and enforce process timeout (`240s`) with actionable OAuth/login error guidance.
   - Upgrade default Gemini model fallback from legacy `gemini-2.5-flash` to `gemini-4-hydrogen` (`AgentProvider.swift`, `IntegrationPrefs.swift`).
2. **`AudioStream` Safety & Power Efficiency (`AudioStream.swift`)**:
   - Verify CoreAudio default output device availability (`hasValidOutputDevice()`) before attaching `AVSampleBufferAudioRenderer`, falling back to silent clock mode when audio hardware is unavailable or disconnected.
   - Cap failed-renderer retries (`<= 3` attempts with `>= 0.25s` backoff), keep the 10ms pump `DispatchSourceTimer` suspended when stopped, and remove all timers/listeners/observers cleanly in `deinit`.
3. **`MCPServer`, `MCPBridge`, & `AgentConnect` Hardening**:
   - Reject negative or oversized (`> 32 MB`) `Content-Length` headers safely; expose `formatPort(_:)` without locale thousands separators; record `lastVerifiedHandshake`, `isPrimaryPort`, and `isSecondaryInstance`.
   - Read `serverInfo.version` dynamically from `CFBundleShortVersionString`.
   - Never overwrite global `~/.gemini/*/mcp_config.json` with ephemeral secondary-instance ports; always create `.before-editroom` backups and fail cleanly on malformed JSON without data loss.
   - Expand GUI-independent CLI discovery for `agy`, `claude`, and `codex` (including custom `agy` binary path picker), populate `.antigravity` & `.claudeCode` download URLs, guard `followMove()` during all `--*-test` flags, and update legacy `"Editroom"` branding in `MCPBridge.swift` and `.mcpb`.
4. **`ChatSessionStore` & Swift 6 Concurrency**:
   - Replace unsynchronized closure mutation of `recordedEvents` with `OSAllocatedUnfairLock` and eliminate `@Sendable` capture warnings across `ChatSessionStore`, `TimelineCompositor`, `PlaybackEngine`, `TimelineCanvas`, `AudioScrubber`, `MediaStore`, `ScrubCache`, and `ScrubStrips`.
   - Preserve external MCP turn undo linkage (`ChatTurnLink`) when CLI calls tools directly without touching `Project.swift` / `EditorModel.swift`.

### `CP-2.4` — Unified Settings (Option C), Guided Agent Tests & First-Launch Onboarding
1. **`AgentDiagnosticsService`**:
   - Unified verification covering HTTP MCP (`initialize` + `tools/list` tool count & latency), Antigravity `connectAndVerifyAntigravity` (returning `"Đã kết nối Antigravity thành công!"` and emitting live notification), Claude/Codex stdio launcher `editroom-mcp` handshake, Claude Code CLI + config verification, Gemini/OpenAI/Ollama API reachability, and Whisper/Stock checks.
2. **Settings Consolidation — Option C (`AI & Connections`, 3 Sub-Tabs)**:
   - Unify `AI & MCP` + `Integrations` into one `AI & Connections` sidebar entry (preserving `"magic"` key and mapping legacy `"integrations"` directly to sub-tab 3 `Media & Engines`) with 3 horizontal segments: `Agents & MCP` | `API & Local Models` | `Media & Engines`.
   - Feature Antigravity 2.0 prominently with 3 status indicators, inline model field, 1-click **Connect & Verify**, deep **Test Connection**, collapsible 3-step guide + JSON copy, green confirmation banner/toast + live handshake badge.
   - Provide collapsible connection guides and real **Test Connection** buttons for Claude Desktop, Claude Code (always visible even if missing), ChatGPT Codex, other MCP apps, and Gemini/OpenAI/Ollama/ComfyUI/Whisper. Fix green-on-error banner color in `Media & Engines`.
3. **First-Launch Onboarding & Offline Verification (`--stability-v221-test`)**:
   - 3-step `FirstLaunchOnboardingView` shown once on interactive first launch (never during CLI test flags) and reopenable from `Help` menu / Settings.
   - Generate dedicated Hybrid Editor Sparkle Ed25519 public key update readiness & bump bundle version to `2.2.1` (Build `23`) alongside deterministic offline suite `StabilityV221Test` (`S1–S6`).
