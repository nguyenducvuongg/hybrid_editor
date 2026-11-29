# Upstream Sync Ledger (`robbietilton/Editroom`)

This repository (`Hybrid Editor`) is built on top of the open-source [Editroom](https://github.com/robbietilton/Editroom) macOS NLE core and preserves the `editroom/Editroom/` module layout so upstream engine, playback, and editing improvements can be selectively synced.

## Current Upstream Sync Baseline

- **Upstream remote:** `upstream-editroom` (`https://github.com/robbietilton/Editroom.git`)
- **Last synced release:** `v1.1.3` (build 17, commit `14b0a378` / `e4099847`)
- **Last sync date:** `2026-11-29`

## Synced Commits (Post-`v1.1.2` → `v1.1.3`)

| Upstream SHA | Summary | Status |
| :--- | :--- | :--- |
| `490a7aa6` | Quiet clicks behind alerts, and `⌘W` closes Settings | Included in base (`79385fdc`) |
| `63047c0f` | Settings › Magic: ChatGPT above Claude | **Skipped** (Hybrid Editor prioritizes Antigravity 2.0) |
| `ef24c45d` | Captions: clearer note under caption field | Synced in `v2.0.1` |
| `6ac95c84` | Captions: outline caption field while typing | Synced in `v2.0.1` |
| `331dee71` | Magic: Claude edits even when Claude Code defaults to plan mode (#20) | Synced in `v2.0.1` |
| `757c1e98` | Titles: outline and drop shadow, tidier Text section, Helvetica (#17) | Synced in `v2.0.1` |
| `f1236425` | Playback waits for viewer when not drawing yet | Synced in `v2.0.1` |
| `7c09493d` | Viewer recovers automatically if player's frame output stalls | Synced in `v2.0.1` |
| `14b0a378` | Captions show on project open; title text box outlined while typing | Synced in `v2.0.1` |

## Pending / Deferred Upstream Work (Tracked for `v2.1+`)

- `91cad569` + `7c73c32c` + `e02e66fa` + `99cd79bf` + `190b995b`: Multi-clip Effects (`ClipEffects`: Color, Hue/Saturation, Levels, Mask, Green Screen), Keyframe diamond UI, and linked audio crossfades on dissolves — scheduled for `v2.1`/`v2.2` after dedicated Hybrid Editor integration testing.

## How to Sync Future Updates

```zsh
git fetch upstream-editroom --tags
git log --oneline e4099847..upstream-editroom/main
# Apply selected commits cleanly into editroom/:
git show <sha> | git apply --directory=editroom
```
