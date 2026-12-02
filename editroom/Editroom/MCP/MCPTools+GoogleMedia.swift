import Foundation

extension MCPTools {
    static var googleMediaToolDefinitions: [[String: Any]] {
        [
            tool("generate_google_image", "Generate image via Gemini",
                 "Generates or edits an image with Nano Banana 2.1 (up to 14 refs), saves to Generated Media/Google, indexes AssetRegistry, and optionally places at place_at.",
                 ["prompt": str("Image prompt."),
                  "model": ["type": "string", "enum": GoogleImageModel.allCases.map(\.rawValue), "description": "Image model."],
                  "aspect_ratio": str("Aspect (16:9, 9:16, 1:1, 4:3, 3:4)."),
                  "resolution": ["type": "string", "enum": GoogleImageResolution.allCases.map(\.rawValue), "description": "1K, 2K, or 4K."],
                  "reference_paths": ["type": "array", "items": ["type": "string"], "description": "Local ref image paths."],
                  "reference_clip_ids": ["type": "array", "items": ["type": "string"], "description": "Timeline clip UUIDs for frame refs."],
                  "place_at": num("Optional timeline placement timestamp in seconds."),
                  "duration": num("Clip duration when place_at is set (default 5)."),
                  "session_id": str("Optional session lease id.")],
                 required: ["prompt"]),
            tool("generate_google_video", "Generate video via Omni 1.2 Flash",
                 "Generates or extends 3-15s video via Gemini Omni 1.2 Flash (first/last frames, up to 6 ref images), streams MP4 to Generated Media/Google, and optionally places at place_at.",
                 ["prompt": str("Video motion & scene prompt."),
                  "aspect_ratio": ["type": "string", "enum": GoogleVideoAspectRatio.allCases.map(\.rawValue), "description": "16:9 or 9:16."],
                  "resolution": ["type": "string", "enum": GoogleVideoResolution.allCases.map(\.rawValue), "description": "360p, 720p, 1080p, or 4k."],
                  "duration_sec": ["type": "integer", "description": "3-15s (max 10s for 2-frame/extend)."],
                  "first_frame_path": str("Optional opening frame PNG/JPG path."),
                  "last_frame_path": str("Optional closing frame path (requires first_frame)."),
                  "first_frame_clip_id": str("Optional clip UUID for opening keyframe."),
                  "last_frame_clip_id": str("Optional clip UUID for closing keyframe."),
                  "reference_images": ["type": "array", "items": ["type": "string"], "description": "Up to 6 ref image paths."],
                  "reference_videos": ["type": "array", "items": ["type": "string"], "description": "Up to 3 (<=10s) or 1 (11-15s) ref videos."],
                  "extend_video_path": str("Optional video path to extend (<=10s)."),
                  "previous_interaction_id": str("Optional interaction id to continue."),
                  "place_at": num("Optional timeline placement timestamp in seconds."),
                  "session_id": str("Optional session lease id.")],
                 required: ["prompt"]),
        ]
    }

    static func callGoogleMediaTool(
        _ name: String,
        _ args: [String: Any],
        model: EditorModel,
        who: String,
        draft: MCPDraft?
    ) async throws -> [[String: Any]]? {
        func json(_ obj: [String: Any]) -> [[String: Any]] {
            guard JSONSerialization.isValidJSONObject(obj),
                  let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
                  let text = String(data: d, encoding: .utf8) else {
                return [["type": "text", "text": "{}"]]
            }
            return [["type": "text", "text": text]]
        }

        let p0 = draft?.project ?? model.project
        let refsDir = GenerativeMediaStorage.folder(for: .google, projectFileURL: model.fileURL)
            .appendingPathComponent("Refs", isDirectory: true)

        switch name {
        case "generate_google_image":
            guard let prompt = args["prompt"] as? String,
                  !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPToolError("prompt is required.")
            }
            let imgModel = (args["model"] as? String).flatMap(GoogleImageModel.init(rawValue:)) ?? .nanoBanana21
            let aspect = (args["aspect_ratio"] as? String) ?? "16:9"
            let res = (args["resolution"] as? String).flatMap(GoogleImageResolution.init(rawValue:)) ?? .r1K

            var refPaths = (args["reference_paths"] as? [String]) ?? []
            if let refClipIDs = args["reference_clip_ids"] as? [String] {
                for (idx, cid) in refClipIDs.enumerated() {
                    let framePath = try await extractClipFrame(
                        clipIDString: cid,
                        atEnd: false,
                        stem: "mcp_ref_\(idx)",
                        project: p0,
                        media: model.media,
                        refsDir: refsDir
                    )
                    refPaths.append(framePath)
                }
            }

            let req = GoogleImageRequest(
                prompt: prompt,
                model: imgModel,
                aspectRatio: aspect,
                resolution: res,
                referenceImagePaths: refPaths,
                projectFileURL: model.fileURL,
                projectID: nil
            )
            let placeholder = model.beginGenerativePlaceholder()
            defer { model.finishGenerativePlaceholder(placeholder) }

            let result = try await GoogleMediaProvider.shared.generateImage(request: req)
            let imported = try await importExternalMediaFile(result.localURL, into: model, draft: draft)

            var clipID: String?
            var trackName: String?
            if let placeAt = double(args["place_at"]) {
                let dur = max(0.25, double(args["duration"]) ?? 5.0)
                let placed = try await placeGeneratedVisualAsset(
                    imported,
                    kind: .image,
                    startTime: max(0, placeAt),
                    duration: dur,
                    label: "Add Google Image",
                    model: model,
                    who: who,
                    draft: draft
                )
                clipID = placed.clipID.uuidString
                trackName = placed.trackName
            }

            let outputPath: String = result.localURL.path
            return json([
                "asset_id": imported.id.uuidString,
                "clip_id": clipID ?? NSNull(),
                "track": trackName ?? NSNull(),
                "path": outputPath,
                "model": result.model,
                "interaction_id": result.interactionID,
                "width": result.width,
                "height": result.height,
                "registry_asset_id": result.registryAssetID ?? NSNull(),
                "revision": Int(model.revision),
            ])

        case "generate_google_video":
            guard let prompt = args["prompt"] as? String,
                  !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPToolError("prompt is required.")
            }
            let aspect = (args["aspect_ratio"] as? String).flatMap(GoogleVideoAspectRatio.init(rawValue:)) ?? .landscape16x9
            let resolution = (args["resolution"] as? String).flatMap(GoogleVideoResolution.init(rawValue:)) ?? .p720
            let durationSec = (args["duration_sec"] as? Int) ?? (double(args["duration_sec"]).map { Int($0.rounded()) } ?? 10)

            var firstPath = args["first_frame_path"] as? String
            if firstPath == nil, let cid = args["first_frame_clip_id"] as? String {
                firstPath = try await extractClipFrame(
                    clipIDString: cid,
                    atEnd: false,
                    stem: "mcp_first",
                    project: p0,
                    media: model.media,
                    refsDir: refsDir
                )
            }
            var lastPath = args["last_frame_path"] as? String
            if lastPath == nil, let cid = args["last_frame_clip_id"] as? String {
                lastPath = try await extractClipFrame(
                    clipIDString: cid,
                    atEnd: true,
                    stem: "mcp_last",
                    project: p0,
                    media: model.media,
                    refsDir: refsDir
                )
            }

            let req = GoogleVideoRequest(
                prompt: prompt,
                aspectRatio: aspect,
                resolution: resolution,
                durationSec: durationSec,
                firstFramePath: firstPath,
                lastFramePath: lastPath,
                referenceImagePaths: (args["reference_images"] as? [String]) ?? [],
                referenceVideoPaths: (args["reference_videos"] as? [String]) ?? [],
                extendVideoPath: args["extend_video_path"] as? String,
                previousInteractionID: args["previous_interaction_id"] as? String,
                projectFileURL: model.fileURL,
                projectID: nil
            )
            let placeholder = model.beginGenerativePlaceholder()
            defer { model.finishGenerativePlaceholder(placeholder) }

            let result = try await GoogleMediaProvider.shared.generateVideo(request: req)
            let imported = try await importExternalMediaFile(result.localURL, into: model, draft: draft)

            var clipID: String?
            var trackName: String?
            if let placeAt = double(args["place_at"]) {
                let dur = max(0.25, imported.duration > 0 ? imported.duration : Double(result.durationSec))
                let placed = try await placeGeneratedVisualAsset(
                    imported,
                    kind: .video,
                    startTime: max(0, placeAt),
                    duration: dur,
                    label: "Add Google Video",
                    model: model,
                    who: who,
                    draft: draft
                )
                clipID = placed.clipID.uuidString
                trackName = placed.trackName
            }

            let outputPath: String = result.localURL.path
            return json([
                "asset_id": imported.id.uuidString,
                "clip_id": clipID ?? NSNull(),
                "track": trackName ?? NSNull(),
                "path": outputPath,
                "model": result.model,
                "interaction_id": result.interactionID,
                "duration_sec": result.durationSec,
                "resolution": result.resolution,
                "aspect_ratio": result.aspectRatio,
                "registry_asset_id": result.registryAssetID ?? NSNull(),
                "revision": Int(model.revision),
            ])

        default:
            return nil
        }
    }

    private static func extractClipFrame(
        clipIDString: String,
        atEnd: Bool,
        stem: String,
        project: Project,
        media: MediaStore,
        refsDir: URL
    ) async throws -> String {
        guard let cid = UUID(uuidString: clipIDString),
              let clip = project.clips.first(where: { $0.id == cid }) else {
            throw MCPToolError("Clip not found for keyframe extraction: \(clipIDString)")
        }
        let sampleT = atEnd
            ? max(clip.start, clip.end - 1.0 / max(1.0, project.fps))
            : clip.start
        let url = try await GoogleMediaProvider.extractKeyframePNG(
            project: project,
            media: media,
            at: sampleT,
            outputDirectory: refsDir,
            filenameStem: stem
        )
        return url.path
    }

    private static func placeGeneratedVisualAsset(
        _ asset: MediaAsset,
        kind: ClipKind,
        startTime: Double,
        duration: Double,
        label: String,
        model: EditorModel,
        who: String,
        draft: MCPDraft?
    ) async throws -> (clipID: UUID, trackName: String) {
        var placedID = UUID()
        var trackNameLabel = "V1"
        try await perform([.change(nil, label) { proj in
            let snappedStart = proj.snapFrame(startTime)
            let snappedDur = proj.snapFrame(max(1.0 / proj.fps, duration))
            let trackID = proj.freeTrack(.video, start: snappedStart, duration: snappedDur) ?? proj.addTrack(.video)
            let clip = Clip(
                trackID: trackID,
                kind: kind,
                assetID: asset.id,
                start: snappedStart,
                duration: snappedDur,
                sourceStart: 0
            )
            proj.clips.append(clip)
            proj.resolveOverlaps(keeping: [clip.id])
            placedID = clip.id
            if let vi = proj.trackIndex(trackID, kind: .video) {
                trackNameLabel = "V\(vi + 1)"
            }
        }], model, who, draft)
        return (placedID, trackNameLabel)
    }
}
