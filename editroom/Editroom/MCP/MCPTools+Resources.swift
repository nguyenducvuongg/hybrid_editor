import Foundation

extension MCPTools {
    static var resourceToolDefinitions: [[String: Any]] {
        [
            tool("search_resources", "Search unified Asset & Template Registry",
                 "Queries SQLite3 FTS5 across built-in seeds, Vault packs, templates, LUTs, SFX, transitions, elements, and style profiles (Vietnamese accented & unaccented/đ-folded).",
                 ["query": str("Vietnamese or English search keywords (optional; empty lists top assets)."),
                  "kind": ["type": "string", "enum": AssetKind.allCases.map(\.rawValue), "description": "Optional AssetKind filter."],
                  "domain": ["type": "string", "enum": AssetDomain.allCases.map(\.rawValue), "description": "Optional AssetDomain filter."],
                  "aspect_ratio": str("Optional aspect ratio filter (e.g. 9:16, 16:9, 1:1)."),
                  "limit": ["type": "integer", "description": "Max results (1...100, default 20)."]],
                 readOnly: true),
            tool("get_resource_manifest", "Inspect an AssetEntry, Template slots, or STYLE.md",
                 "Returns full metadata, resolved path, TemplateDescriptor placeholder slots, and STYLE.md guidelines for a registered asset_id.",
                 ["asset_id": str("Unique AssetEntry identifier (e.g. builtin:tpl-short-9x16).")],
                 required: ["asset_id"],
                 readOnly: true),
        ] + styleToolDefinitions + templateToolDefinitions + styleCloneToolDefinitions
    }

    static func callResourceTool(_ name: String, _ args: [String: Any], model: EditorModel, who: String, draft: MCPDraft?) async throws -> [[String: Any]]? {
        func jsonText(_ obj: Any) -> [[String: Any]] {
            let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            return [["type": "text", "text": String(data: data, encoding: .utf8) ?? "{}"]]
        }

        switch name {
        case "search_resources":
            let queryText = (args["query"] as? String) ?? ""
            let kind = (args["kind"] as? String).flatMap { AssetKind(rawValue: $0) }
            let domain = (args["domain"] as? String).flatMap { AssetDomain(rawValue: $0) }
            let aspectRatio = args["aspect_ratio"] as? String
            let limit = max(1, min(100, (args["limit"] as? Int) ?? 20))

            let registry = try AssetRegistry.current()
            let t0 = CFAbsoluteTimeGetCurrent()
            let matches = try await registry.search(AssetSearchQuery(
                query: queryText,
                kind: kind,
                domain: domain,
                aspectRatio: aspectRatio,
                limit: limit
            ))
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

            let items: [[String: Any]] = matches.map { rec in
                var item: [String: Any] = [
                    "asset_id": rec.entry.id,
                    "pack_id": rec.packId,
                    "origin": rec.packOrigin.rawValue,
                    "domain": rec.entry.kind.domain.rawValue,
                    "kind": rec.entry.kind.rawValue,
                    "name": rec.entry.name,
                    "summary": rec.entry.summary,
                    "tags": rec.entry.tags,
                    "usage_count": rec.usageCount,
                    "is_favorite": rec.isFavorite,
                ]
                if let aspect = rec.entry.metadata.aspectRatio { item["aspect_ratio"] = aspect }
                if let dur = rec.entry.metadata.durationSec { item["duration_sec"] = dur }
                if let tpl = rec.entry.metadata.templateSummary {
                    item["template_category"] = tpl.category.rawValue
                    item["slot_count"] = tpl.slotCount
                }
                return item
            }

            return jsonText([
                "count": items.count,
                "elapsed_ms": (elapsedMs * 100).rounded() / 100,
                "results": items,
            ])

        case "get_resource_manifest":
            guard let rawId = args["asset_id"] as? String else {
                throw MCPToolError("asset_id is required.")
            }
            let assetId = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !assetId.isEmpty else {
                throw MCPToolError("asset_id must not be empty.")
            }
            let registry = try AssetRegistry.current()
            guard let detail = try await registry.detail(assetId: assetId) else {
                throw MCPToolError("Resource not found: \(assetId)")
            }

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(detail)
            return [["type": "text", "text": String(data: data, encoding: .utf8) ?? "{}"]]

        default:
            if let styleOut = try await callStyleTool(name, args) { return styleOut }
            if let tplOut = try await callTemplateTool(name, args, model: model, draft: draft) { return tplOut }
            if let cloneOut = try await callStyleCloneTool(name, args, model: model, draft: draft) { return cloneOut }
            return nil
        }
    }
}
