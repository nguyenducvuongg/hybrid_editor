# Contracts — Feature 013: Controlled Style Clone & Templates (`v2.2`)

## 1. Optimistic Revision Conflict Error (`MCPTools`)
Any mutating or guarded MCP call supplying `"expected_revision"` (integer) when `expected != model.revision` throws an MCP tool error whose message encodes:
```json
{
  "error": "REVISION_CONFLICT",
  "expected_revision": 4,
  "current_revision": 5,
  "message": "Timeline changed since revision 4 (current revision is 5). Call get_project and re-plan."
}
```

## 2. `Clip.isLocked` (Backward-Compatible `.room` Schema)
- Stored on `Clip` as `var isLocked: Bool?` (`nil` treated as `false`).
- Exposed in `clipJSON` as `"locked": true` when locked.
- Keyboard shortcut: `ShortcutAction.toggleClipLock` (`⌥L`), menu `Clip > Lock Clip / Unlock Clip`, right-click timeline context menu.

## 3. MCP Tool: `apply_template`
- **Inputs**:
  - `template_id` (required `string`): Built-in or Vault `TemplateDescriptor` asset ID (e.g. `builtin:tpl-short-9x16`).
  - `bindings` (`array<object>`): `[{"slot_id": "...", "asset_id": "uuid?", "media_path": "path?", "text": "string?"}]`.
  - `replace_existing` (`boolean`, default `false`): Clear unlocked clips before placing template.
  - `check_required_assets` (`boolean`, default `true`): Verify `requiredAssetIds` exist in `AssetRegistry`.
  - `expected_revision` (`integer`, optional)
- **Returns**: `template_id`, `turn_id`, `revision`, `placed_clip_ids`, `duration_sec`, `warnings`.

## 4. MCP Tool: `plan_style_clone` (Read-Only Dry-Run)
- **Inputs**:
  - `style_id` (required `string`): `StyleProfile` `asset_id` (e.g. `style-...:style`) or `StyleProfile.id` UUID.
  - `pacing`, `color`, `captions`, `audio`, `broll` (`number` `0...1`, default `1.0` each).
  - `display_overlay` (`boolean`, default `true`): Syncs `StyleDiffOverlayLayer` on `TimelineCanvas`.
- **Returns**: Full `StyleClonePlan` JSON (`id`, `style_asset_id`, `base_revision`, `intensity`, `locked_clip_ids`, `regions[]`, `summary_metrics`).

## 5. MCP Tool: `apply_style_clone`
- **Inputs**:
  - `plan_id` (`string`, optional): Cached plan ID from `plan_style_clone` (or provide `style_id` + intensities directly).
  - `style_id` (`string`, optional), `pacing`/`color`/`captions`/`audio`/`broll` (`number` `0...1`).
  - `approved_region_ids` (`array<string>`, optional): Selective subset of `plan.regions` IDs to apply.
  - `expected_revision` (`integer`, optional).
- **Returns**: `plan_id`, `turn_id`, `revision`, `applied_region_ids`, `preserved_locked_clip_ids`, `affected_clip_ids`, `proposals`.
