# Tasks — Feature 013: Controlled Style Clone, Templates & Safe Co-Editing (`v2.2`)

**Spec:** [spec.md](./spec.md) | **Plan:** [plan.md](./plan.md) | **Contracts:** [style_clone_and_templates_contracts.md](./contracts/style_clone_and_templates_contracts.md)

## CP-2.1 — Optimistic Concurrency, Clip Lock & Template Engine
- [x] **T030** Create `UndoCoalescer.swift` (2.5s coalescing window + hard flush on `AgentTurn` boundaries).
- [x] **T031** Create `TemplateInstantiator.swift` (all 4 `SlotFitPolicy` modes including `stretchSlotToMedia` downstream ripple + `requiredAssetIds` check + atomic 1 `AgentTurn` commit).
- [x] **T032** Add `Clip.isLocked: Bool?` (`Project.swift`), clip-lock actions & `UndoCoalescer` (`EditorModel.swift`), `⌥L` shortcut (`Shortcuts.swift`, `EditroomApp.swift`, `ContentView.swift`), and badge/guard (`TimelineCanvas.swift`).
- [x] **T033** Enforce `expected_revision` -> `REVISION_CONFLICT` & `isClipLocked` guards centrally in `MCPTools.swift` / `MCPTools+Hybrid.swift`.
- [x] **T034** Register MCP `apply_template` in `MCPTools+Templates.swift` (chained from `MCPTools+Resources.swift`).
- [x] **T035** Build responsive SwiftUI `TemplateBrowserView.swift` & wire Apply action in `AssetLibraryBrowserView.swift`.

## CP-2.2 — `StyleClonePlanner`, Diff Overlay & 5 Intensity Sliders
- [x] **T040** Create `StyleClonePlan.swift` (`StyleCloneIntensity`, `StyleDiffRegion`, `StyleClonePlan`, `StyleClonePlanStore`).
- [x] **T041** Create `StyleDiffOverlayLayer.swift` (`CALayer` + non-hit-testing `NSView`) and mount in `TimelineCanvas.swift` below `playheadView`.
- [x] **T042** Implement 5-layer `StyleClonePlanner.swift` (V1 Pacing + locked safety, V2 B-Roll 3-tier offline proposal/local match, Color/LUT, Captions, Audio Ducking, 0–100% linear scaling, 1 `AgentTurn` apply).
- [x] **T043** Register `plan_style_clone` & `apply_style_clone` in `MCPTools+StyleClone.swift`.
- [x] **T044** Build responsive 5-slider `StyleIntensityPopover.swift` (Preview Diff, per-region approval checkboxes, Apply Selected, Clear Preview) & wire into `StyleLibraryView.swift`.
- [x] **T045** Implement 7-check offline gate `CloneV22Test.swift` (`--clone-v22-test` `[C2-1..C2-7]`) and add to `.github/workflows/ci.yml` + `release.yml`.
- [x] **T046** Build Debug app once cleanly (`BUILD SUCCEEDED`), pass `--clone-v22-test` (`7/7`), `--style-v21-test` (`14/14`), `--ecosystem-v20-test` (`6/6`), and run `graphify update .`.
