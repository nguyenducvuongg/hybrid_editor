import AppKit
import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum GoogleImageModel: String, Codable, CaseIterable, Identifiable, Sendable {
    case nanoBanana21 = "gemini-nano-banana-2.1"
    case gemini3ProImage = "gemini-3-pro-image"
    case gemini31FlashLiteImage = "gemini-3.1-flash-lite-image"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .nanoBanana21: "Nano Banana 2.1 (Default)"
        case .gemini3ProImage: "Gemini 3 Pro Image"
        case .gemini31FlashLiteImage: "Gemini 3.1 Flash Lite Image"
        }
    }
}

enum GoogleImageResolution: String, Codable, CaseIterable, Identifiable, Sendable {
    case r1K = "1K"
    case r2K = "2K"
    case r4K = "4K"

    var id: String { rawValue }
}

enum GoogleVideoResolution: String, Codable, CaseIterable, Identifiable, Sendable {
    case p360 = "360p"
    case p720 = "720p"
    case p1080 = "1080p"
    case p4K = "4k"

    var id: String { rawValue }

    var costTierLabel: String {
        switch self {
        case .p360: "Budget tier"
        case .p720: "Standard tier"
        case .p1080: "HD tier"
        case .p4K: "Ultra tier"
        }
    }
}

enum GoogleVideoAspectRatio: String, Codable, CaseIterable, Identifiable, Sendable {
    case landscape16x9 = "16:9"
    case portrait9x16 = "9:16"

    var id: String { rawValue }
}

enum GoogleMediaError: Error, LocalizedError, Equatable {
    case missingAPIKey
    case invalidArguments(String)
    case httpError(Int, String)
    case fileProcessingFailed(String)
    case regionalRestriction(String)
    case missingOutput(String)
    case frameExtractionFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Gemini API Key chưa được cấu hình. Vào Settings → AI & Connections → API & Local Models để nhập key."
        case .invalidArguments(let msg):
            return msg
        case .httpError(let code, let msg):
            return "Google Media API HTTP \(code): \(msg)"
        case .fileProcessingFailed(let msg):
            return msg
        case .regionalRestriction(let msg):
            return msg
        case .missingOutput(let msg):
            return msg
        case .frameExtractionFailed(let msg):
            return msg
        }
    }
}

struct GoogleImageRequest: Sendable {
    var prompt: String
    var model: GoogleImageModel = .nanoBanana21
    var aspectRatio: String = "16:9"
    var resolution: GoogleImageResolution = .r1K
    var referenceImagePaths: [String] = []
    var projectFileURL: URL? = nil
    var projectID: UUID? = nil

    func validate() throws {
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GoogleMediaError.invalidArguments("Image prompt cannot be empty.")
        }
        guard referenceImagePaths.count <= 14 else {
            throw GoogleMediaError.invalidArguments("Nano Banana 2.1 supports at most 14 reference images (received \(referenceImagePaths.count)).")
        }
    }
}

struct GoogleImageResult: Sendable {
    var localURL: URL
    var interactionID: String
    var model: String
    var width: Int
    var height: Int
    var registryAssetID: String?
}

struct GoogleVideoRequest: Sendable {
    var prompt: String
    var aspectRatio: GoogleVideoAspectRatio = .landscape16x9
    var resolution: GoogleVideoResolution = .p720
    var durationSec: Int = 10
    var firstFramePath: String? = nil
    var lastFramePath: String? = nil
    var referenceImagePaths: [String] = []
    var referenceVideoPaths: [String] = []
    var extendVideoPath: String? = nil
    var sourceVideoPath: String? = nil
    var previousInteractionID: String? = nil
    var projectFileURL: URL? = nil
    var projectID: UUID? = nil

    func estimatedCostSummary() -> String {
        "\(resolution.rawValue) · \(durationSec)s · \(aspectRatio.rawValue) · \(resolution.costTierLabel)"
    }

    var usesVideoInput: Bool {
        extendVideoPath != nil
            || sourceVideoPath != nil
            || !referenceVideoPaths.isEmpty
            || !(previousInteractionID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    func validate() throws {
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GoogleMediaError.invalidArguments("Video prompt cannot be empty.")
        }
        if lastFramePath != nil, firstFramePath == nil {
            throw GoogleMediaError.invalidArguments("last_frame requires first_frame to be provided.")
        }
        guard (3...15).contains(durationSec) else {
            throw GoogleMediaError.invalidArguments("Gemini Omni 1.2 Flash duration must be between 3 and 15 seconds (got \(durationSec)s).")
        }
        let isTwoFrameOrExtend = (firstFramePath != nil && lastFramePath != nil)
            || extendVideoPath != nil
            || !(previousInteractionID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if isTwoFrameOrExtend, durationSec > 10 {
            throw GoogleMediaError.invalidArguments("Duration is capped at 10 seconds when using first+last frame transitions or video extension (got \(durationSec)s).")
        }
        guard referenceImagePaths.count <= 6 else {
            throw GoogleMediaError.invalidArguments("Gemini Omni 1.2 Flash supports at most 6 reference images (got \(referenceImagePaths.count)).")
        }
        if !referenceVideoPaths.isEmpty {
            if extendVideoPath != nil || sourceVideoPath != nil || previousInteractionID != nil {
                throw GoogleMediaError.invalidArguments("reference_videos cannot be combined with extend/edit or previous_interaction_id.")
            }
            let cap = durationSec <= 10 ? 3 : 1
            if referenceVideoPaths.count > cap {
                throw GoogleMediaError.invalidArguments("reference_videos allows at most \(cap) video(s) for \(durationSec)s generation.")
            }
        }
    }
}

struct GoogleVideoResult: Sendable {
    var localURL: URL
    var interactionID: String
    var model: String
    var durationSec: Int
    var resolution: String
    var aspectRatio: String
    var registryAssetID: String?
}

/// Off-MainActor provider wrapping Google Gemini Interactions API GA (`Nano Banana 2.1` + `Omni 1.2 Flash`) (`CP-3.4`).
actor GoogleMediaProvider {
    static let shared = GoogleMediaProvider()
    static let defaultBaseURL = "https://generativelanguage.googleapis.com"
    static let apiRevision = "2026-05-20"
    static let videoModelID = "gemini-omni-1.2-flash"

    nonisolated(unsafe) static var baseURLOverrideForTests: String?
    nonisolated(unsafe) static var pollIntervalMsForTests: UInt64 = 1500

    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: - VideoToolbox Keyframe Extraction (`M-series Hardware`)

    /// Renders a PNG frame from the active composition at `time` using hardware VideoToolbox (`AVAssetImageGenerator`).
    @MainActor
    static func extractKeyframePNG(
        project: Project,
        media: MediaStore,
        at time: Double,
        outputDirectory: URL,
        filenameStem: String = "keyframe"
    ) async throws -> URL {
        let size = CGSize(width: max(2, project.width), height: max(2, project.height))
        guard let built = CompositionBuilder.build(project: project, media: media, renderSize: size, includeAudio: false) else {
            throw GoogleMediaError.frameExtractionFailed("Timeline has no renderable video frames.")
        }
        let gen = AVAssetImageGenerator(asset: built.composition)
        gen.videoComposition = built.videoComposition
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        if project.isHDR, #available(macOS 15, *) {
            gen.dynamicRangePolicy = .forceSDR
        }
        let maxT = max(0, built.duration - 1.0 / max(1.0, project.fps))
        let clamped = min(max(0, time), maxT)
        let cgImage: CGImage
        do {
            cgImage = try await gen.image(at: CompositionBuilder.time(clamped)).image
        } catch {
            throw GoogleMediaError.frameExtractionFailed("Failed to extract timeline frame at \(String(format: "%.2f", clamped))s: \(error.localizedDescription)")
        }
        return try writePNG(cgImage: cgImage, to: outputDirectory, stem: filenameStem)
    }

    /// Extracts a PNG keyframe directly from a single local media file via VideoToolbox.
    static func extractAssetFramePNG(
        fileURL: URL,
        at time: Double,
        outputDirectory: URL,
        filenameStem: String = "clip_frame"
    ) async throws -> URL {
        let fm = FileManager.default
        let dest = GenerativeMediaStorage.unusedURL(
            outputDirectory.appendingPathComponent("\(GenerativeMediaStorage.safeFilenameStem(filenameStem)).png")
        )
        try fm.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        if let src = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
           let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            return try writePNG(cgImage: cg, to: dest)
        }

        let asset = AVURLAsset(url: fileURL)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        let cg = try await gen.image(at: CMTime(seconds: max(0, time), preferredTimescale: 600)).image
        return try writePNG(cgImage: cg, to: dest)
    }

    private static func writePNG(cgImage: CGImage, to directory: URL, stem: String) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let safeStem = GenerativeMediaStorage.safeFilenameStem(stem, fallback: "keyframe", maxBytes: 70)
        let out = GenerativeMediaStorage.unusedURL(directory.appendingPathComponent("\(safeStem).png"))
        return try writePNG(cgImage: cgImage, to: out)
    }

    private static func writePNG(cgImage: CGImage, to destination: URL) throws -> URL {
        guard let dest = CGImageDestinationCreateWithURL(destination as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw GoogleMediaError.frameExtractionFailed("Could not open PNG writer at \(destination.lastPathComponent).")
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw GoogleMediaError.frameExtractionFailed("Failed to encode PNG keyframe.")
        }
        return destination
    }

    // MARK: - Image Generation (`Nano Banana 2.1`)

    func generateImage(
        request: GoogleImageRequest,
        apiKeyOverride: String? = nil,
        secrets: any SecretStore = AppSecrets.shared
    ) async throws -> GoogleImageResult {
        try request.validate()
        let apiKey = try resolveAPIKey(override: apiKeyOverride, secrets: secrets)
        let baseURL = Self.baseURLOverrideForTests ?? Self.defaultBaseURL

        return try await GenerativeJobCoordinator.shared.run(
            title: "Google Image · \(request.model.rawValue)",
            lane: .cloudAPI,
            subfolder: .google
        ) { [session] _, updateProgress in
            updateProgress(0.15, "Đang gửi yêu cầu tới \(request.model.rawValue)…")
            var parts: [[String: Any]] = []
            for path in request.referenceImagePaths {
                let fileURL = URL(fileURLWithPath: path)
                let data = try Data(contentsOf: fileURL)
                parts.append([
                    "type": "image",
                    "data": data.base64EncodedString(),
                    "mime_type": Self.mimeType(for: fileURL),
                ])
            }
            parts.append(["type": "text", "text": request.prompt])

            let body: [String: Any] = [
                "model": request.model.rawValue,
                "input": parts,
                "response_format": [
                    "type": "image",
                    "aspect_ratio": request.aspectRatio,
                    "image_size": request.resolution.rawValue,
                    "mime_type": "image/png",
                ],
            ]

            let responseObj = try await Self.postInteraction(
                baseURL: baseURL,
                apiKey: apiKey,
                body: body,
                session: session
            )
            let interactionID = (responseObj["id"] as? String) ?? UUID().uuidString
            updateProgress(0.75, "Đang lưu ảnh vào Generated Media/Google…")

            let folder = GenerativeMediaStorage.folder(for: .google, projectFileURL: request.projectFileURL)
            let stem = GenerativeMediaStorage.safeFilenameStem(request.prompt, fallback: "google_image", maxBytes: 50)
            let savedURL: URL

            if let inline = Self.extractMediaPart(from: responseObj, kind: "image") {
                if let rawData = inline.data {
                    let target = GenerativeMediaStorage.unusedURL(folder.appendingPathComponent("\(stem).\(Self.fileExtension(for: inline.mimeType, fallback: "png"))"))
                    try HybridStorage.writeAtomicVerified(rawData, to: target)
                    savedURL = target
                } else if let uri = inline.uri {
                    let dlReq = Self.authorizedDownloadRequest(uri: uri, apiKey: apiKey)
                    savedURL = try await GenerativeMediaStorage.downloadStreaming(
                        request: dlReq,
                        to: folder,
                        filename: "\(stem).\(Self.fileExtension(for: inline.mimeType, fallback: "png"))",
                        session: session
                    )
                } else {
                    throw GoogleMediaError.missingOutput("Google Image response contained neither image data nor URI.")
                }
            } else {
                throw GoogleMediaError.missingOutput("No image content found in Gemini Interactions response.")
            }

            let dims = Self.imageDimensions(of: savedURL) ?? Self.defaultDimensions(for: request.aspectRatio)
            GenerativeMediaStorage.appendProvenance(
                to: folder,
                filename: savedURL.lastPathComponent,
                source: "Google Gemini Interactions API",
                model: request.model.rawValue,
                prompt: request.prompt,
                license: "Google Gemini API Terms"
            )

            let regEntry = try? await AssetRegistry.current().registerGeneratedAsset(
                fileURL: savedURL,
                kind: .mediaImage,
                name: savedURL.deletingPathExtension().lastPathComponent,
                summary: request.prompt,
                tags: ["google-image", request.model.rawValue, request.aspectRatio],
                metadata: AssetTechnicalMetadata(
                    aspectRatio: request.aspectRatio,
                    resolution: PixelSize(width: dims.width, height: dims.height)
                ),
                license: "Google Gemini API Terms",
                projectId: request.projectID
            )

            updateProgress(0.98, "Đã lưu \(savedURL.lastPathComponent)")
            return GoogleImageResult(
                localURL: savedURL,
                interactionID: interactionID,
                model: request.model.rawValue,
                width: dims.width,
                height: dims.height,
                registryAssetID: regEntry?.id
            )
        }
    }

    // MARK: - Video Generation (`Omni 1.2 Flash`)

    func generateVideo(
        request: GoogleVideoRequest,
        apiKeyOverride: String? = nil,
        secrets: any SecretStore = AppSecrets.shared
    ) async throws -> GoogleVideoResult {
        try request.validate()
        let apiKey = try resolveAPIKey(override: apiKeyOverride, secrets: secrets)
        let baseURL = Self.baseURLOverrideForTests ?? Self.defaultBaseURL
        let pollNs = max(10, Self.pollIntervalMsForTests) * 1_000_000

        return try await GenerativeJobCoordinator.shared.run(
            title: "Google Video · Omni 1.2 Flash (\(request.durationSec)s)",
            lane: .cloudAPI,
            subfolder: .google
        ) { [session] _, updateProgress in
            var inputParts: [[String: Any]] = []

            func uploadAndAppend(path: String, roleText: String?, mediaType: String) async throws {
                let url = URL(fileURLWithPath: path)
                let uploaded = try await Self.uploadFileAndWaitActive(
                    fileURL: url,
                    baseURL: baseURL,
                    apiKey: apiKey,
                    pollNs: pollNs,
                    session: session
                )
                if let roleText {
                    inputParts.append(["type": "text", "text": roleText])
                }
                inputParts.append([
                    "type": mediaType,
                    "uri": uploaded.uri,
                    "mime_type": uploaded.mimeType,
                ])
            }

            updateProgress(0.10, "Đang tải frame/video tham chiếu lên Gemini Files API…")
            if let sourceVideo = request.sourceVideoPath {
                try await uploadAndAppend(path: sourceVideo, roleText: "Use this video as the source clip to edit:", mediaType: "video")
            }
            if let extendVideo = request.extendVideoPath {
                try await uploadAndAppend(path: extendVideo, roleText: "Continue seamlessly from this video:", mediaType: "video")
            }
            for (idx, vidPath) in request.referenceVideoPaths.enumerated() {
                try await uploadAndAppend(path: vidPath, roleText: "Reference motion and style from video #\(idx + 1):", mediaType: "video")
            }
            if let firstFrame = request.firstFramePath {
                let role = request.lastFramePath == nil
                    ? "Start the generated video from this opening frame:"
                    : "Start the generated video from this exact opening frame:"
                try await uploadAndAppend(path: firstFrame, roleText: role, mediaType: "image")
            }
            if let lastFrame = request.lastFramePath {
                try await uploadAndAppend(path: lastFrame, roleText: "End the generated video smoothly at this closing frame:", mediaType: "image")
            }
            for (idx, refImg) in request.referenceImagePaths.enumerated() {
                try await uploadAndAppend(path: refImg, roleText: "Maintain subject, identity, or visual style from reference image #\(idx + 1):", mediaType: "image")
            }

            inputParts.append(["type": "text", "text": request.prompt])

            updateProgress(0.32, "Đang khởi tạo job Omni 1.2 Flash…")
            var payload: [String: Any] = [
                "model": Self.videoModelID,
                "input": inputParts,
                "response_format": [
                    "type": "video",
                    "delivery": "uri",
                    "aspect_ratio": request.aspectRatio.rawValue,
                    "duration": "\(request.durationSec)s",
                    "resolution": request.resolution.rawValue,
                ],
            ]
            if let prevID = request.previousInteractionID?.trimmingCharacters(in: .whitespacesAndNewlines), !prevID.isEmpty {
                payload["previous_interaction_id"] = prevID
            }

            var interaction = try await Self.postInteraction(
                baseURL: baseURL,
                apiKey: apiKey,
                body: payload,
                session: session
            )
            guard let interactionID = interaction["id"] as? String else {
                throw GoogleMediaError.missingOutput("Interactions API did not return an interaction id.")
            }

            var pollCount = 0
            while true {
                let status = (interaction["status"] as? String)?.lowercased() ?? "completed"
                if status == "queued" || status == "in_progress" {
                    pollCount += 1
                    if pollCount > 180 {
                        throw GoogleMediaError.httpError(504, "Timed out waiting for Gemini Omni 1.2 Flash job \(interactionID).")
                    }
                    let pct = min(0.82, 0.35 + Double(pollCount) * 0.04)
                    updateProgress(pct, "Đang render video Gemini Omni (\(status))…")
                    try await Task.sleep(nanoseconds: pollNs)
                    interaction = try await Self.getInteraction(
                        id: interactionID,
                        baseURL: baseURL,
                        apiKey: apiKey,
                        session: session
                    )
                    continue
                }
                if status == "failed" || status == "cancelled" {
                    let msg = ((interaction["error"] as? [String: Any])?["message"] as? String)
                        ?? "Gemini Omni video generation \(status)."
                    throw GoogleMediaError.httpError(400, msg)
                }
                break
            }

            guard let part = Self.extractMediaPart(from: interaction, kind: "video"), let videoURI = part.uri else {
                let outTokens = (interaction["usage"] as? [String: Any])?["total_output_tokens"] as? Int
                if request.usesVideoInput || outTokens == 0 {
                    throw GoogleMediaError.regionalRestriction(
                        "Gemini Omni video-to-video / extension returned empty output (commonly due to EEA / UK / Switzerland regional restrictions). Switch to Google Flow Companion Bridge or ComfyUI Wan2.1."
                    )
                }
                throw GoogleMediaError.missingOutput("Gemini Omni completed without returning a video URI.")
            }

            updateProgress(0.86, "Đang stream video về Generated Media/Google (<8MB RAM)…")
            let folder = GenerativeMediaStorage.folder(for: .google, projectFileURL: request.projectFileURL)
            let stem = GenerativeMediaStorage.safeFilenameStem(request.prompt, fallback: "google_video", maxBytes: 50)
            let dlReq = Self.authorizedDownloadRequest(uri: videoURI, apiKey: apiKey)
            let savedURL = try await GenerativeMediaStorage.downloadStreaming(
                request: dlReq,
                to: folder,
                filename: "\(stem).mp4",
                session: session
            )

            GenerativeMediaStorage.appendProvenance(
                to: folder,
                filename: savedURL.lastPathComponent,
                source: "Google Gemini Interactions API",
                model: Self.videoModelID,
                prompt: request.prompt,
                license: "Google Gemini API Terms"
            )

            let regEntry = try? await AssetRegistry.current().registerGeneratedAsset(
                fileURL: savedURL,
                kind: .mediaVideo,
                name: savedURL.deletingPathExtension().lastPathComponent,
                summary: request.prompt,
                tags: ["google-video", Self.videoModelID, request.aspectRatio.rawValue, request.resolution.rawValue],
                metadata: AssetTechnicalMetadata(
                    durationSec: Double(request.durationSec),
                    aspectRatio: request.aspectRatio.rawValue,
                    resolution: Self.pixelSize(resolution: request.resolution, aspect: request.aspectRatio)
                ),
                license: "Google Gemini API Terms",
                projectId: request.projectID
            )

            updateProgress(0.98, "Đã tải \(savedURL.lastPathComponent)")
            return GoogleVideoResult(
                localURL: savedURL,
                interactionID: interactionID,
                model: Self.videoModelID,
                durationSec: request.durationSec,
                resolution: request.resolution.rawValue,
                aspectRatio: request.aspectRatio.rawValue,
                registryAssetID: regEntry?.id
            )
        }
    }

    // MARK: - HTTP & Multipart Helpers

    private func resolveAPIKey(override: String?, secrets: any SecretStore) throws -> String {
        if let override, !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return override.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let stored = try? secrets.get(.geminiAPIKey), !stored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return stored.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        throw GoogleMediaError.missingAPIKey
    }

    private static func postInteraction(
        baseURL: String,
        apiKey: String,
        body: [String: Any],
        session: URLSession
    ) async throws -> [String: Any] {
        guard let url = URL(string: "\(baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/v1/interactions") else {
            throw GoogleMediaError.invalidArguments("Invalid Gemini API base URL.")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiRevision, forHTTPHeaderField: "Api-Revision")
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(code) else {
            let msg = SecretRedactor.redact(String(data: data, encoding: .utf8) ?? "Request failed")
            throw GoogleMediaError.httpError(code, msg)
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GoogleMediaError.missingOutput("Malformed JSON from Gemini Interactions API.")
        }
        return obj
    }

    private static func getInteraction(
        id: String,
        baseURL: String,
        apiKey: String,
        session: URLSession
    ) async throws -> [String: Any] {
        guard let url = URL(string: "\(baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/v1/interactions/\(id)") else {
            throw GoogleMediaError.invalidArguments("Invalid Gemini interaction status URL.")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 60
        req.setValue(apiRevision, forHTTPHeaderField: "Api-Revision")
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(code) else {
            let msg = SecretRedactor.redact(String(data: data, encoding: .utf8) ?? "Status poll failed")
            throw GoogleMediaError.httpError(code, msg)
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GoogleMediaError.missingOutput("Malformed interaction status JSON.")
        }
        return obj
    }

    private static func uploadFileAndWaitActive(
        fileURL: URL,
        baseURL: String,
        apiKey: String,
        pollNs: UInt64,
        session: URLSession
    ) async throws -> (name: String, uri: String, mimeType: String) {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let uploadURL = URL(string: "\(base)/upload/v1beta/files?uploadType=multipart") else {
            throw GoogleMediaError.invalidArguments("Invalid Gemini Files API URL.")
        }
        let fileData = try Data(contentsOf: fileURL)
        let mime = mimeType(for: fileURL)
        let boundary = "HybridEditorBoundary-\(UUID().uuidString)"
        let metaObj: [String: Any] = ["file": ["display_name": fileURL.lastPathComponent]]
        let metaData = try JSONSerialization.data(withJSONObject: metaObj)

        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        body.append(metaData)
        body.append(Data("\r\n--\(boundary)\r\n".utf8))
        body.append(Data("Content-Type: \(mime)\r\n\r\n".utf8))
        body.append(fileData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var req = URLRequest(url: uploadURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        req.httpBody = body

        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(code) else {
            throw GoogleMediaError.httpError(code, SecretRedactor.redact(String(data: data, encoding: .utf8) ?? "Upload failed"))
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GoogleMediaError.fileProcessingFailed("Invalid JSON response from Gemini Files API.")
        }
        var fileObj = (json["file"] as? [String: Any]) ?? json
        guard let name = fileObj["name"] as? String else {
            throw GoogleMediaError.fileProcessingFailed("Gemini Files API response missing file name.")
        }

        var polls = 0
        while (fileObj["state"] as? String)?.uppercased() != "ACTIVE" {
            let state = (fileObj["state"] as? String)?.uppercased() ?? ""
            if state == "FAILED" {
                throw GoogleMediaError.fileProcessingFailed("Gemini file processing failed for \(fileURL.lastPathComponent).")
            }
            polls += 1
            if polls > 90 {
                throw GoogleMediaError.fileProcessingFailed("Timed out waiting for uploaded file \(name) to become ACTIVE.")
            }
            try await Task.sleep(nanoseconds: pollNs)
            guard let statusURL = URL(string: "\(base)/v1beta/\(name)") else {
                throw GoogleMediaError.invalidArguments("Invalid Gemini file status URL.")
            }
            var pollReq = URLRequest(url: statusURL)
            pollReq.httpMethod = "GET"
            pollReq.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            let (pData, pResp) = try await session.data(for: pollReq)
            let pCode = (pResp as? HTTPURLResponse)?.statusCode ?? -1
            guard (200..<300).contains(pCode) else {
                throw GoogleMediaError.httpError(pCode, SecretRedactor.redact(String(data: pData, encoding: .utf8) ?? "File poll failed"))
            }
            if let pJson = try JSONSerialization.jsonObject(with: pData) as? [String: Any] {
                fileObj = (pJson["file"] as? [String: Any]) ?? pJson
            }
        }

        let uri = (fileObj["uri"] as? String) ?? "\(base)/v1beta/\(name)"
        let resolvedMime = (fileObj["mimeType"] as? String) ?? (fileObj["mime_type"] as? String) ?? mime
        return (name, uri, resolvedMime)
    }

    private static func authorizedDownloadRequest(uri: String, apiKey: String) -> URLRequest {
        var resolved = uri
        if let url = URL(string: uri),
           let host = url.host?.lowercased(),
           host.contains("generativelanguage.googleapis.com"),
           !(url.query?.contains("alt=media") ?? false) {
            let sep = url.query == nil ? "?" : "&"
            resolved = "\(uri)\(sep)alt=media"
        }
        let target = URL(string: resolved) ?? URL(string: uri)!
        var req = URLRequest(url: target)
        req.httpMethod = "GET"
        req.timeoutInterval = 180
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        return req
    }

    private struct ExtractedMediaPart {
        let data: Data?
        let uri: String?
        let mimeType: String?
    }

    private static func extractMediaPart(from obj: [String: Any], kind: String) -> ExtractedMediaPart? {
        var candidates: [[String: Any]] = []
        if let steps = obj["steps"] as? [[String: Any]] {
            for step in steps {
                if let content = step["content"] as? [[String: Any]] {
                    candidates.append(contentsOf: content)
                }
            }
        }
        if let outputs = obj["outputs"] as? [[String: Any]] {
            candidates.append(contentsOf: outputs)
        }
        for part in candidates {
            let type = (part["type"] as? String)?.lowercased() ?? ""
            let matchesKind = type == kind
                || type == "output_\(kind)"
                || (kind == "image" && type.contains("image"))
                || (kind == "video" && type.contains("video"))
            guard matchesKind else { continue }
            let mime = (part["mime_type"] as? String) ?? (part["mimeType"] as? String)
            if let uri = part["uri"] as? String, !uri.isEmpty {
                return ExtractedMediaPart(data: nil, uri: uri, mimeType: mime)
            }
            if let b64 = part["data"] as? String,
               let raw = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
               !raw.isEmpty {
                return ExtractedMediaPart(data: raw, uri: nil, mimeType: mime)
            }
        }
        return nil
    }

    private static func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg": "image/jpeg"
        case "webp": "image/webp"
        case "heic": "image/heic"
        case "mov": "video/quicktime"
        case "mp4", "m4v": "video/mp4"
        case "webm": "video/webm"
        case "wav": "audio/wav"
        case "mp3": "audio/mpeg"
        default: "image/png"
        }
    }

    private static func fileExtension(for mime: String?, fallback: String) -> String {
        switch mime?.lowercased() {
        case "image/jpeg": "jpg"
        case "image/webp": "webp"
        case "video/quicktime": "mov"
        case "video/mp4": "mp4"
        default: fallback
        }
    }

    private static func imageDimensions(of url: URL) -> (width: Int, height: Int)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        return (w, h)
    }

    private static func defaultDimensions(for aspect: String) -> (width: Int, height: Int) {
        switch aspect {
        case "9:16": (1080, 1920)
        case "1:1": (1024, 1024)
        case "4:3": (1440, 1080)
        case "3:4": (1080, 1440)
        default: (1920, 1080)
        }
    }

    private static func pixelSize(resolution: GoogleVideoResolution, aspect: GoogleVideoAspectRatio) -> PixelSize {
        let baseH: Int = switch resolution {
        case .p360: 360
        case .p720: 720
        case .p1080: 1080
        case .p4K: 2160
        }
        let longSide = (baseH * 16) / 9
        return aspect == .portrait9x16 ? PixelSize(width: baseH, height: longSide) : PixelSize(width: longSide, height: baseH)
    }
}
