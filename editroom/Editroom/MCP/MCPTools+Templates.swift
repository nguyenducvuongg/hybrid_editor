import Foundation

extension MCPTools {
    static var templateToolDefinitions: [[String: Any]] {
        [
            tool("apply_template", "Apply a slot-based TemplateDescriptor",
                 "Applies a TemplateDescriptor (supports trimToSlot, stretchSlotToMedia with downstream ripple, loopMedia, and autoReframeFace) atomically in one AgentTurn.",
                 ["template_id": str("Registered TemplateDescriptor asset_id (e.g. builtin:tpl-short-9x16)."),
                  "bindings": ["type": "array", "description": "Optional array of {slot_id, asset_id, media_path, text}.",
                               "items": ["type": "object"]],
                  "replace_existing": ["type": "boolean", "description": "Replace unlocked timeline clips before placing template (default false)."],
                  "check_required_assets": ["type": "boolean", "description": "Fail if required_asset_ids are missing in AssetRegistry (default true)."],
                  "expected_revision": ["type": "integer", "description": "Optimistic concurrency revision guard."],
                  "session_id": str("Optional held lease session_id.")],
                 required: ["template_id"]),
        ]
    }

    static func callTemplateTool(
        _ name: String,
        _ args: [String: Any],
        model: EditorModel,
        draft: MCPDraft?
    ) async throws -> [[String: Any]]? {
        guard name == "apply_template" else { return nil }
        guard let templateId = (args["template_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !templateId.isEmpty else {
            throw MCPToolError("template_id is required.")
        }

        let rawBindings = (args["bindings"] as? [[String: Any]]) ?? []
        var bindings: [TemplateSlotBinding] = []
        for row in rawBindings {
            guard let slotId = row["slot_id"] as? String, !slotId.isEmpty else { continue }
            let assetId = (row["asset_id"] as? String).flatMap(UUID.init(uuidString:))
            let mediaPath = row["media_path"] as? String
            let textVal = row["text"] as? String
            bindings.append(TemplateSlotBinding(slotId: slotId, assetId: assetId, mediaPath: mediaPath, text: textVal))
        }

        let replaceExisting = (args["replace_existing"] as? Bool) ?? false
        let checkRequired = (args["check_required_assets"] as? Bool) ?? true

        let result: TemplateApplyResult
        do {
            result = try await TemplateInstantiator.apply(
                TemplateApplyRequest(
                    templateId: templateId,
                    bindings: bindings,
                    replaceExisting: replaceExisting,
                    checkRequiredAssets: checkRequired
                ),
                to: model,
                draft: draft
            )
        } catch {
            throw MCPToolError(error.localizedDescription)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try encoder.encode(result)
        return [["type": "text", "text": String(data: data, encoding: .utf8) ?? "{}"]]
    }
}
