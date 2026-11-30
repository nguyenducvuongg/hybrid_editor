# Implementation Plan: Controlled Style Clone, Templates & Safe Co-Editing (`v2.2`)

**Spec**: [spec.md](./spec.md) | **Contracts**: [style_clone_and_templates_contracts.md](./contracts/style_clone_and_templates_contracts.md) | **Tasks**: [tasks.md](./tasks.md)

## Architecture Decisions (M-Series & Compile-Fast Guardrails)

1. **1-Batch Core Edit Strategy**:
   - Build all decoupled models, engines, and CoreAnimation layers first (`UndoCoalescer`, `StyleClonePlan`, `StyleDiffOverlayLayer`, `TemplateInstantiator`, `StyleClonePlanner`).
   - Apply all changes touching `Project.swift`, `EditorModel.swift`, `Shortcuts.swift`, `EditroomApp.swift`, `ContentView.swift`, `MCPTools.swift`, `MCPTools+Hybrid.swift`, and `TimelineCanvas.swift` in a single coordinated batch so `SelfTest.swift` only recompiles once.
2. **ProMotion 120Hz Timeline Diff Overlay**:
   - `StyleDiffOverlayView` (`NSView` hosting `StyleDiffOverlayLayer` `CALayer`) mounts inside `TimelineCanvas` strictly beneath `playheadView` with `hitTest` returning `nil` so mouse dragging, trimming, and playhead scrubbing incur zero hit-testing or SwiftUI diffing overhead.
3. **Invariant Preservation (`I1` / `I3` / `I5`)**:
   - Both `TemplateInstantiator` and `StyleClonePlanner.apply` mutate strictly inside 1 transactional `AgentTurn`, guaranteeing single-step `⌘Z` restore.
   - Tier 2 (Stock) / Tier 3 (ComfyUI) B-Roll candidates discovered during offline planning stay as metadata proposals in `StyleDiffRegion` without network I/O until explicitly invoked.
4. **MCP Budget (`H6`)**:
   - Keep `apply_template`, `plan_style_clone`, and `apply_style_clone` schema concise in dedicated files `MCPTools+Templates.swift` & `MCPTools+StyleClone.swift` chained through `MCPTools+Resources.swift`.
