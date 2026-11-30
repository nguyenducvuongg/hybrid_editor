import Foundation

extension MCPTools {
    static var styleToolDefinitions: [[String: Any]] {
        [
            tool("extract_video_style", "Extract editing style from a reference video",
                 "Analyzes a reference MP4/MOV using Apple Silicon NV12 Metal cut detection, vDSP audio profiling, HDR-safe Rec.709 17x17x17 LUT approximation, and Vision framing/OCR; saves & indexes the resulting StyleProfile bundle into AssetRegistry.",
                 ["reference_path": str("Absolute path to the reference MP4/MOV video file."),
                  "name": str("Optional human-readable style name (defaults to video filename)."),
                  "use_vlm": ["type": "boolean", "description": "Optional VLM semantic enrichment flag (default false for offline deterministic extraction)."]],
                 required: ["reference_path"]),
            tool("list_style_profiles", "List extracted and installed StyleProfiles",
                 "Queries AssetRegistry for all available styleProfile entries (extracted from reference videos or installed from Explore packs).",
                 ["include_explore_installed": ["type": "boolean", "description": "Include community pack styles alongside user-extracted styles (default true)."]],
                 readOnly: true),
        ]
    }

    static func callStyleTool(_ name: String, _ args: [String: Any]) async throws -> [[String: Any]]? {
        func jsonText(_ obj: Any) -> [[String: Any]] {
            let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            return [["type": "text", "text": String(data: data, encoding: .utf8) ?? "{}"]]
        }

        switch name {
        case "extract_video_style":
            guard let rawPath = args["reference_path"] as? String else {
                throw MCPToolError("reference_path is required.")
            }
            let path = (rawPath.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
            guard !path.isEmpty else {
                throw MCPToolError("reference_path must not be empty.")
            }
            let styleName = args["name"] as? String
            let useVLM = (args["use_vlm"] as? Bool) ?? false

            let output = try await StyleAnalyzer.shared.analyze(
                url: URL(fileURLWithPath: path),
                options: StyleAnalysisOptions(name: styleName, useVLM: useVLM)
            )

            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let profileData = try encoder.encode(output.profile)
            let profileObj = (try? JSONSerialization.jsonObject(with: profileData)) ?? [:]

            return jsonText([
                "pack_id": output.manifest.id,
                "style_asset_id": "\(output.manifest.id):style",
                "lut_asset_id": output.profile.color.lutAssetId ?? NSNull(),
                "bundle_dir": output.bundleDir.path,
                "cut_timestamps_sec": output.cutTimestampsSec,
                "elapsed_sec": output.elapsedSec,
                "peak_rss_mb": output.peakRSSMB,
                "used_metal_gpu": output.usedMetalGPU,
                "profile": profileObj,
                "style_markdown": output.styleMarkdown,
            ])

        case "list_style_profiles":
            let includePacks = (args["include_explore_installed"] as? Bool) ?? true
            let registry = try AssetRegistry.current()
            let hits = try await registry.search(AssetSearchQuery(
                query: "",
                kind: .styleProfile,
                limit: 100
            ))
            let filtered = includePacks ? hits : hits.filter { $0.packOrigin != .communityPack }
            let rows: [[String: Any]] = filtered.map { rec in
                var item: [String: Any] = [
                    "asset_id": rec.entry.id,
                    "pack_id": rec.packId,
                    "origin": rec.packOrigin.rawValue,
                    "name": rec.entry.name,
                    "summary": rec.entry.summary,
                    "tags": rec.entry.tags,
                ]
                if let aspect = rec.entry.metadata.aspectRatio { item["aspect_ratio"] = aspect }
                if let dur = rec.entry.metadata.durationSec { item["duration_sec"] = dur }
                return item
            }
            return jsonText([
                "count": rows.count,
                "profiles": rows,
            ])

        default:
            return nil
        }
    }
}
