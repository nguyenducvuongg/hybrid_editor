# Feature Specification: Controlled Style Clone, Templates & Safe Co-Editing (`v2.2`)

**Feature Branch**: `feat/v2.2-style-clone-and-templates`  
**Created**: 2026-11-30  
**Status**: Active (`CP-2.1` + `CP-2.2`)

---

## User Scenarios & Testing

### User Story 1 — Safe Co-Editing with Clip Lock & Optimistic Revision (`CP-2.1`)
As an editor collaborating with AI Agents, I can lock individual clips (`⌥L` or context menu) in addition to whole tracks, and every external MCP write validates `expected_revision` so neither manual edits nor AI turns silently overwrite protected clips or stale timeline state.
- **Acceptance**:
  1. `Clip.isLocked: Bool?` decodes safely from legacy `.room` files (`nil` -> `false`).
  2. UI clicks can select a locked clip on an unlocked track, render a crisp padlock badge, and block drag/trim/fade/gain/cut/delete/grade mutations; MCP mutation tools skip or reject locked clips byte-for-byte.
  3. Any MCP write supplying a mismatched `expected_revision` fails immediately with structured `REVISION_CONFLICT` + `current_revision`.
  4. `UndoCoalescer` groups continuous UI edits inside a 2.5s coalescing window and flushes hard boundaries when `AgentTurn` begins/commits.

### User Story 2 — Slot-Based Project & Section Templates (`CP-2.1`)
As a creator, I can apply a `TemplateDescriptor` (`9:16` Short, `16:9` Talking-Head, or Vault pack template) via `TemplateBrowserView` or MCP `apply_template` with deterministic handling of `trimToSlot`, `stretchSlotToMedia` (rippling downstream slots & fixed items), `loopMedia`, and `autoReframeFace` in 1 unified Undo step.

### User Story 3 — Controlled 5-Slider Style Clone & Timeline Diff Overlay (`CP-2.2`)
As a creator, I can pick any extracted or installed `StyleProfile`, tune 5 intensity sliders (0–100%: *Pacing*, *Color/LUT*, *Captions*, *Audio/Ducking*, *B-Roll Density*), preview color-coded proposed regions on `TimelineCanvas` (`StyleDiffOverlayLayer`), selectively approve/skip regions, and apply the entire clone in **1 `AgentTurn` (`⌘Z` once restores 100%)**.

---

## Functional Requirements

- **FR-001 (`Clip.isLocked`)**: `Project.unlocked(_:)`, `delete(ids:ripple:)`, `rippleRemove(from:to:tracks:)`, `MCPTools.clipArg`, `set_grade`, `delete_clips`, and `StyleClonePlanner` preserve locked clips byte-for-byte.
- **FR-002 (`REVISION_CONFLICT`)**: `MCPTools.call(...)` centrally enforces `expected_revision` / `expectedRevision` when provided against `model.revision`.
- **FR-003 (`UndoCoalescer`)**: Deterministic 2.5s live-edit coalescing helper integrated with `EditorModel.live` / `commitLive` / `beginAgentTurn`.
- **FR-004 (`TemplateInstantiator`)**: Supports all 4 `SlotFitPolicy` modes, `requiredAssetIds` verification, `.text` clamping, track mapping, and atomic `AgentTurn` execution.
- **FR-005 (`StyleClonePlanner` + `StyleDiffOverlayLayer`)**: Non-mutating dry-run plan + CoreAnimation sublayer overlay (`CALayer` off main layout pass, zero pixel copy) + 5-axis linear scaling + selective approval + single-Undo commit.
- **FR-006 (`MCP Tools`)**: Registers `apply_template`, `plan_style_clone`, and `apply_style_clone` while keeping total `MCPTools.definitions` JSON `< 65,536` bytes.
- **FR-007 (`--clone-v22-test`)**: Offline 7-check suite `[C2-1..C2-7]` wired into CI & Release workflows.
