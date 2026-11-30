import Foundation

extension MCPTools {
    static var styleCloneToolDefinitions: [[String: Any]] {
        [
            tool("plan_style_clone", "Dry-run a 5-layer Style Clone diff plan",
                 "Computes non-destructive pacing, B-Roll, LUT/color, caption, and audio ducking proposals with 0...1 intensity sliders and locked-clip safety.",
                 ["style_id": str("Registered StyleProfile asset_id or StyleProfile UUID."),
                  "pacing": num("0...1 pacing intensity (default 1.0)."),
                  "color": num("0...1 color/LUT intensity (default 1.0)."),
                  "captions": num("0...1 caption style intensity (default 1.0)."),
                  "audio": num("0...1 audio/ducking intensity (default 1.0)."),
                  "broll": num("0...1 B-roll density intensity (default 1.0)."),
                  "display_overlay": ["type": "boolean", "description": "Display plan on TimelineCanvas overlay (default true)."]],
                 required: ["style_id"], readOnly: true),
            tool("apply_style_clone", "Apply a planned or inline Style Clone",
                 "Applies approved StyleClonePlan regions in one AgentTurn (1 Undo step) preserving locked clips/tracks byte-for-byte.",
                 ["plan_id": str("Cached plan_id from plan_style_clone."),
                  "style_id": str("Inline StyleProfile id if plan_id is omitted."),
                  "approved_region_ids": ["type": "array", "items": ["type": "string"], "description": "Optional subset of region IDs to apply."],
                  "pacing": num("Optional inline pacing intensity 0...1."),
                  "color": num("Optional inline color intensity 0...1."),
                  "captions": num("Optional inline caption intensity 0...1."),
                  "audio": num("Optional inline audio intensity 0...1."),
                  "broll": num("Optional inline broll intensity 0...1."),
                  "expected_revision": ["type": "integer", "description": "Optimistic concurrency revision guard."],
                  "session_id": str("Optional held lease session_id.")]),
        ]
    }

    static func callStyleCloneTool(
        _ name: String,
        _ args: [String: Any],
        model: EditorModel,
        draft: MCPDraft?
    ) async throws -> [[String: Any]]? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        encoder.keyEncodingStrategy = .convertToSnakeCase

        func numVal(_ key: String, fallback: Double = 1.0) -> Double {
            if let d = args[key] as? Double { return d }
            if let i = args[key] as? Int { return Double(i) }
            return fallback
        }

        switch name {
        case "plan_style_clone":
            guard let styleId = (args["style_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !styleId.isEmpty else {
                throw MCPToolError("style_id is required.")
            }
            let intensity = StyleCloneIntensity(
                pacing: numVal("pacing"),
                color: numVal("color"),
                captions: numVal("captions"),
                audio: numVal("audio"),
                broll: numVal("broll")
            )
            let registry = try AssetRegistry.current()
            let project = draft?.project ?? model.project
            let plan: StyleClonePlan
            do {
                plan = try await StyleClonePlanner.plan(
                    styleId: styleId,
                    project: project,
                    revision: model.revision,
                    intensity: intensity,
                    registry: registry
                )
            } catch {
                throw MCPToolError(error.localizedDescription)
            }
            if (args["display_overlay"] as? Bool) ?? true {
                model.activeStyleDiffPlan = plan
            }
            let data = try encoder.encode(plan)
            return [["type": "text", "text": String(data: data, encoding: .utf8) ?? "{}"]]

        case "apply_style_clone":
            let plan: StyleClonePlan
            if let planId = args["plan_id"] as? String, !planId.isEmpty {
                guard let cached = StyleClonePlanStore.shared.fetch(id: planId) else {
                    throw MCPToolError("StyleClonePlan not found: \(planId).")
                }
                plan = cached
            } else if let styleId = args["style_id"] as? String, !styleId.isEmpty {
                let intensity = StyleCloneIntensity(
                    pacing: numVal("pacing"),
                    color: numVal("color"),
                    captions: numVal("captions"),
                    audio: numVal("audio"),
                    broll: numVal("broll")
                )
                let registry = try AssetRegistry.current()
                plan = try await StyleClonePlanner.plan(
                    styleId: styleId,
                    project: draft?.project ?? model.project,
                    revision: model.revision,
                    intensity: intensity,
                    registry: registry
                )
            } else {
                throw MCPToolError("Provide either plan_id or style_id.")
            }

            let approvedSet = (args["approved_region_ids"] as? [String]).map(Set.init)
            let result: StyleCloneApplyResult
            do {
                result = try await StyleClonePlanner.apply(
                    plan: plan,
                    approvedRegionIds: approvedSet,
                    to: model,
                    draft: draft
                )
            } catch {
                throw MCPToolError(error.localizedDescription)
            }
            let data = try encoder.encode(result)
            return [["type": "text", "text": String(data: data, encoding: .utf8) ?? "{}"]]

        default:
            return nil
        }
    }
}
