import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import Network
import SwiftUI

private final class GoogleTestOnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func acquire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return false }
        done = true
        return true
    }
}

private final class GoogleSendableBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// Offline loopback mock HTTP server for `--google-media-v23-test` simulating:
/// 1) Gemini Files API (`POST /upload/v1beta/files?uploadType=multipart` + `GET /v1beta/files/...` PROCESSING -> ACTIVE),
/// 2) Gemini Interactions API GA (`POST /v1/interactions` with `Api-Revision: 2026-05-20`, Nano Banana 2.1 + Omni 1.2 Flash),
/// 3) Video polling (`GET /v1/interactions/<id>`) & streaming MP4 download (`GET /download/omni_out.mp4`).
private final class V23GoogleMockServer: @unchecked Sendable {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "local.hybrid.v23.googlemock")
    private let lock = NSLock()
    private(set) var port: UInt16 = 0

    private let samplePNG: Data
    private let sampleMP4: Data

    private var fileSeq = 0
    private var interactionSeq = 0
    private var filePollCounts: [String: Int] = [:]
    private var vidPollCounts: [String: Int] = [:]

    private(set) var sawApiRevisionHeader = false
    private(set) var sawApiKeyHeader = false
    private(set) var sawLegacyTags = false
    private(set) var sawFileProcessingThenActive = false
    private(set) var capturedModels: [String] = []

    init(samplePNG: Data, sampleMP4: Data) {
        self.samplePNG = samplePNG
        self.sampleMP4 = sampleMP4
    }

    func start() async throws {
        let l = try NWListener(using: .tcp, on: .any)
        l.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let gate = GoogleTestOnceGate()
            l.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    guard gate.acquire() else { return }
                    self?.port = l.port?.rawValue ?? 0
                    cont.resume()
                case .failed(let err):
                    guard gate.acquire() else { return }
                    cont.resume(throwing: err)
                default:
                    break
                }
            }
            l.start(queue: queue)
        }
        listener = l
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, buf: Data())
    }

    private func receive(_ conn: NWConnection, buf: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] data, _, complete, err in
            guard let self else { conn.cancel(); return }
            var acc = buf
            if let data { acc.append(data) }
            if let req = Self.parseHTTP(acc) {
                self.respond(conn, req)
            } else if complete || err != nil || acc.count > 10 * 1024 * 1024 {
                conn.cancel()
            } else {
                self.receive(conn, buf: acc)
            }
        }
    }

    private struct ParsedReq {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    private static func parseHTTP(_ raw: Data) -> ParsedReq? {
        guard let sep = raw.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let headerText = String(data: raw[..<sep.lowerBound], encoding: .utf8) ?? ""
        let lines = headerText.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let cols = first.split(separator: " ", maxSplits: 2).map(String.init)
        guard cols.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        var contentLen = 0
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2 {
                let k = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
                let v = parts[1].trimmingCharacters(in: .whitespaces)
                headers[k] = v
                if k == "content-length" {
                    contentLen = Int(v) ?? 0
                }
            }
        }
        let bodyStart = sep.upperBound
        guard raw.count - bodyStart >= contentLen else { return nil }
        let body = raw[bodyStart..<(bodyStart + contentLen)]
        return ParsedReq(method: cols[0].uppercased(), path: cols[1], headers: headers, body: Data(body))
    }

    private func respond(_ conn: NWConnection, _ req: ParsedReq) {
        var status = 200
        var ctype = "application/json"
        var body = Data("{}".utf8)

        if req.method == "POST", req.path.hasPrefix("/upload/v1beta/files") {
            let fid: String = lock.withLock {
                fileSeq += 1
                return "files/mock-\(fileSeq)"
            }
            let obj: [String: Any] = [
                "file": [
                    "name": fid,
                    "uri": "http://127.0.0.1:\(port)/v1beta/\(fid)",
                    "mimeType": "image/png",
                    "state": "PROCESSING",
                ]
            ]
            body = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        } else if req.method == "GET", req.path.hasPrefix("/v1beta/files/") {
            let cleanName = String(req.path.dropFirst("/v1beta/".count)).components(separatedBy: "?").first ?? "files/mock-1"
            let polls: Int = lock.withLock {
                let next = filePollCounts[cleanName, default: 0] + 1
                filePollCounts[cleanName] = next
                if next >= 2 { sawFileProcessingThenActive = true }
                return next
            }
            let state = polls >= 2 ? "ACTIVE" : "PROCESSING"
            let obj: [String: Any] = [
                "file": [
                    "name": cleanName,
                    "uri": "http://127.0.0.1:\(port)/v1beta/\(cleanName)",
                    "mimeType": "image/png",
                    "state": state,
                ]
            ]
            body = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        } else if req.method == "POST", req.path.hasPrefix("/v1/interactions") {
            let json = (try? JSONSerialization.jsonObject(with: req.body) as? [String: Any]) ?? [:]
            let model = (json["model"] as? String) ?? ""
            let bodyText = String(data: req.body, encoding: .utf8) ?? ""
            lock.withLock {
                if req.headers["api-revision"] == GoogleMediaProvider.apiRevision {
                    sawApiRevisionHeader = true
                }
                if let k = req.headers["x-goog-api-key"], !k.isEmpty {
                    sawApiKeyHeader = true
                }
                if bodyText.contains("<FIRST_FRAME>") || bodyText.contains("<IMAGE_REF_") {
                    sawLegacyTags = true
                }
                capturedModels.append(model)
            }

            if model.contains("image") || model.contains("nano-banana") {
                let iid: String = lock.withLock {
                    interactionSeq += 1
                    return "int-img-\(interactionSeq)"
                }
                let obj: [String: Any] = [
                    "id": iid,
                    "status": "completed",
                    "steps": [[
                        "content": [[
                            "type": "image",
                            "data": samplePNG.base64EncodedString(),
                            "mime_type": "image/png",
                        ]]
                    ]],
                ]
                body = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
            } else if model == GoogleMediaProvider.videoModelID {
                if bodyText.contains("TRIGGER_EEA_EMPTY") {
                    let obj: [String: Any] = [
                        "id": "int-eea-empty",
                        "status": "completed",
                        "steps": [],
                        "usage": ["total_output_tokens": 0],
                    ]
                    body = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
                } else {
                    let iid: String = lock.withLock {
                        interactionSeq += 1
                        return "int-vid-\(interactionSeq)"
                    }
                    let obj: [String: Any] = [
                        "id": iid,
                        "status": "in_progress",
                    ]
                    body = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
                }
            } else {
                status = 404
                body = Data("{\"error\":{\"message\":\"unknown model\"}}".utf8)
            }
        } else if req.method == "GET", req.path.hasPrefix("/v1/interactions/") {
            let iid = String(req.path.dropFirst("/v1/interactions/".count)).components(separatedBy: "?").first ?? "int-vid-1"
            let polls: Int = lock.withLock {
                let next = vidPollCounts[iid, default: 0] + 1
                vidPollCounts[iid] = next
                return next
            }
            if polls < 1 {
                body = (try? JSONSerialization.data(withJSONObject: ["id": iid, "status": "in_progress"])) ?? Data()
            } else {
                let obj: [String: Any] = [
                    "id": iid,
                    "status": "completed",
                    "steps": [[
                        "content": [[
                            "type": "video",
                            "uri": "http://127.0.0.1:\(port)/download/omni_out.mp4",
                            "mime_type": "video/mp4",
                        ]]
                    ]],
                ]
                body = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
            }
        } else if req.method == "GET", req.path.hasPrefix("/download/omni_out.mp4") {
            ctype = "video/mp4"
            body = sampleMP4
        } else {
            status = 404
        }

        let header = "HTTP/1.1 \(status) OK\r\nContent-Type: \(ctype)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(body)
        conn.send(content: payload, completion: .contentProcessed { _ in conn.cancel() })
    }
}

/// Offline deterministic verification suite for Gate #14 (`CP-3.4`, Dual-Mode Google Media Studio):
/// `Hybrid Editor --google-media-v23-test`
@MainActor
enum GoogleMediaV23Test {
    nonisolated static func runIfRequested() {
        guard CommandLine.arguments.contains("--google-media-v23-test") else { return }
        Task { @MainActor in
            let ok = await run()
            exit(ok ? 0 : 1)
        }
    }

    private static func log(_ msg: String) {
        FileHandle.standardOutput.write(Data("[google-media-v23-test] \(msg)\n".utf8))
    }

    private static func fail(_ id: String, _ msg: String) -> Bool {
        FileHandle.standardError.write(Data("[google-media-v23-test] FAIL [\(id)]: \(msg)\n".utf8))
        return false
    }

    private static func parseJSON(_ content: [[String: Any]]) -> [String: Any]? {
        guard let text = content.first(where: { ($0["type"] as? String) == "text" })?["text"] as? String,
              let data = text.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    nonisolated private static func writePNGData(width: Int = 64, height: Int = 64, r: UInt8 = 64, g: UInt8 = 164, b: UInt8 = 240) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            bytes[i] = r
            bytes[i + 1] = g
            bytes[i + 2] = b
            bytes[i + 3] = 255
        }
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw NSError(domain: "GoogleMediaV23Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to acquire sRGB colorspace"])
        }
        let png: Data? = bytes.withUnsafeMutableBytes { ptr -> Data? in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: srgb,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ),
                  let cg = ctx.makeImage() else {
                return nil
            }
            return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
        }
        guard let png else {
            throw NSError(domain: "GoogleMediaV23Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to synthesize PNG fixture"])
        }
        return png
    }

    nonisolated private static func writeSampleMP4(to url: URL) async throws {
        let ffmpegPath = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first {
            FileManager.default.isExecutableFile(atPath: $0)
        }
        if let ffmpegPath {
            try await Task.detached(priority: .userInitiated) {
                try? FileManager.default.removeItem(at: url)
                let pngURL = url.deletingLastPathComponent().appendingPathComponent("fixture_src_\(UUID().uuidString).png")
                defer { try? FileManager.default.removeItem(at: pngURL) }
                try writePNGData(width: 320, height: 180, r: 64, g: 140, b: 235).write(to: pngURL, options: .atomic)

                let p = Process()
                p.executableURL = URL(fileURLWithPath: ffmpegPath)
                p.arguments = [
                    "-y", "-nostdin", "-hide_banner", "-loglevel", "error",
                    "-loop", "1", "-t", "1.0", "-i", pngURL.path,
                    "-t", "1.0", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-r", "24", "-an",
                    url.path,
                ]
                p.standardInput = FileHandle.nullDevice
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                try p.run()
                p.waitUntilExit()
                guard p.terminationStatus == 0, FileManager.default.fileExists(atPath: url.path) else {
                    throw NSError(domain: "GoogleMediaV23Test", code: Int(p.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "ffmpeg failed composing fixture MP4"])
                }
            }.value
            return
        }

        try await Task.detached(priority: .userInitiated) {
            try? FileManager.default.removeItem(at: url)
            let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            let width = 320, height = 180, fps = 24, totalFrames = 24
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
            ])
            input.expectsMediaDataInRealTime = false
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: input,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: width,
                    kCVPixelBufferHeightKey as String: height,
                ]
            )
            writer.add(input)
            guard writer.startWriting() else {
                throw NSError(domain: "GoogleMediaV23Test", code: 2, userInfo: [NSLocalizedDescriptionKey: writer.error?.localizedDescription ?? "MP4 writer start failed"])
            }
            writer.startSession(atSourceTime: .zero)
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            for f in 0..<totalFrames {
                var waits = 0
                while !input.isReadyForMoreMediaData && waits < 300 {
                    try await Task.sleep(nanoseconds: 2_000_000)
                    waits += 1
                }
                if let pool = adaptor.pixelBufferPool {
                    var pbOut: CVPixelBuffer?
                    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pbOut)
                    if let pb = pbOut {
                        CVPixelBufferLockBaseAddress(pb, [])
                        if let base = CVPixelBufferGetBaseAddress(pb),
                           let ctx = CGContext(
                               data: base,
                               width: width,
                               height: height,
                               bitsPerComponent: 8,
                               bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                               space: colorSpace,
                               bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                           ) {
                            ctx.setFillColor(red: 0.25, green: 0.55, blue: 0.92, alpha: 1.0)
                            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                        }
                        CVPixelBufferUnlockBaseAddress(pb, [])
                        adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: CMTimeScale(fps)))
                    }
                }
            }
            input.markAsFinished()
            let box = GoogleSendableBox(writer)
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                box.value.finishWriting { cont.resume() }
            }
        }.value
    }

    static func run() async -> Bool {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("hybrid_google_media_v23_\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            return fail("SETUP", "mkdir failed: \(error.localizedDescription)")
        }

        let prevRoot = HybridStorage.overrideRootForTests
        let prevHeldGen = GenerativeMediaStorage.heldRootForTests
        let prevThermal = AppleSiliconGovernor.thermalOverrideForTests
        let prevMem = AppleSiliconGovernor.availableMemoryOverrideForTests
        let prevBaseURL = GoogleMediaProvider.baseURLOverrideForTests
        let prevPollMs = GoogleMediaProvider.pollIntervalMsForTests
        let prevStabilityMs = FlowInboxWatcher.shared.stabilityCheckDelayMs
        let prevAudioPrefs = AudioStudioPrefs.load()
        let prevGemini = try? AppSecrets.shared.get(.geminiAPIKey)
        let prevLastSession = UserDefaults.standard.string(forKey: "lastSession")
        UserDefaults.standard.removeObject(forKey: "lastSession")

        HybridStorage.overrideRootForTests = root
        GenerativeMediaStorage.heldRootForTests = root.appendingPathComponent("HeldGenerated", isDirectory: true)
        GoogleMediaProvider.pollIntervalMsForTests = 25
        FlowInboxWatcher.shared.stabilityCheckDelayMs = 60

        defer {
            FlowInboxWatcher.shared.stop()
            FlowInboxWatcher.shared.stabilityCheckDelayMs = prevStabilityMs
            GenerativeQueueStore.shared.dismissToast()
            GoogleMediaProvider.baseURLOverrideForTests = prevBaseURL
            GoogleMediaProvider.pollIntervalMsForTests = prevPollMs
            AppleSiliconGovernor.thermalOverrideForTests = prevThermal
            AppleSiliconGovernor.availableMemoryOverrideForTests = prevMem
            prevAudioPrefs.save()
            if let prevLastSession { UserDefaults.standard.set(prevLastSession, forKey: "lastSession") }
            else { UserDefaults.standard.removeObject(forKey: "lastSession") }
            if let prevGemini { try? AppSecrets.shared.set(prevGemini, for: .geminiAPIKey) }
            else { try? AppSecrets.shared.delete(.geminiAPIKey) }
            GenerativeMediaStorage.heldRootForTests = prevHeldGen
            HybridStorage.overrideRootForTests = prevRoot
            try? FileManager.default.removeItem(at: root)
        }

        let samplePNG: Data
        let sampleMP4URL = root.appendingPathComponent("fixture_omni.mp4")
        let sampleMP4: Data
        let samplePNGURL = root.appendingPathComponent("fixture_ref.png")
        do {
            samplePNG = try writePNGData()
            try samplePNG.write(to: samplePNGURL)
            try await writeSampleMP4(to: sampleMP4URL)
            sampleMP4 = try Data(contentsOf: sampleMP4URL)
        } catch {
            return fail("SETUP", "fixture synthesis failed: \(error.localizedDescription)")
        }

        let mockServer = V23GoogleMockServer(samplePNG: samplePNG, sampleMP4: sampleMP4)
        do {
            try await mockServer.start()
        } catch {
            return fail("SETUP", "Mock HTTP server start failed: \(error.localizedDescription)")
        }
        defer { mockServer.stop() }

        GoogleMediaProvider.baseURLOverrideForTests = "http://127.0.0.1:\(mockServer.port)"
        try? AppSecrets.shared.set("AIzaMockGoogleMediaV23Key", for: .geminiAPIKey)

        // =========================================================================
        // G1: Flow Inbox DispatchSource Watcher + Partial Guard + APFS Clone + Toast + Launcher
        // =========================================================================
        do {
            let flowDir = root.appendingPathComponent("FlowDownloads", isDirectory: true)
            try FileManager.default.createDirectory(at: flowDir, withIntermediateDirectories: true)

            let pkg = try GoogleFlowBridge.prepareAndOpen(
                prompt: "Golden hour dolly shot",
                aspectRatio: "9:16",
                frameURLs: [samplePNGURL],
                projectFileURL: nil,
                openBrowser: false,
                copyToPasteboard: false
            )
            guard pkg.exportedFrameURLs.count == 1,
                  FileManager.default.fileExists(atPath: pkg.exportedFrameURLs[0].path),
                  pkg.promptText.contains("9:16") else {
                return fail("G1", "GoogleFlowBridge.prepareAndOpen did not stage prompt frame cleanly")
            }

            let model = EditorModel()
            defer { model.forgetSlot() }
            FlowInboxWatcher.shared.attach(model)
            FlowInboxWatcher.shared.configureFolder(flowDir)
            guard FlowInboxWatcher.shared.isWatching else {
                return fail("G1", "FlowInboxWatcher did not enter watching state")
            }

            let countBefore = FlowInboxWatcher.shared.importedCount
            let partialURL = flowDir.appendingPathComponent("flow_render.crdownload")
            try sampleMP4.write(to: partialURL)
            try await Task.sleep(nanoseconds: 220_000_000)
            guard FlowInboxWatcher.shared.importedCount == countBefore, model.project.assets.isEmpty else {
                return fail("G1", "FlowInboxWatcher imported a .crdownload partial file unexpectedly")
            }

            let finalFlowURL = flowDir.appendingPathComponent("flow_render.mp4")
            try FileManager.default.moveItem(at: partialURL, to: finalFlowURL)

            var arrived = false
            for _ in 0..<80 {
                if FlowInboxWatcher.shared.importedCount > countBefore,
                   !model.project.assets.isEmpty,
                   GenerativeQueueStore.shared.activeToast?.headline.contains("Google Flow") == true {
                    arrived = true
                    break
                }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            guard arrived else {
                return fail("G1", "DispatchSource FlowInboxWatcher did not auto-import completed MP4 or raise arrival toast")
            }

            let importedAsset = model.project.assets[0]
            let flowSources = URL(fileURLWithPath: importedAsset.path).deletingLastPathComponent().appendingPathComponent("Sources.txt")
            let hits = try await AssetRegistry.current().search(AssetSearchQuery(query: "flow_render", kind: .mediaVideo, limit: 10))
            guard importedAsset.path.contains("Flow"),
                  FileManager.default.fileExists(atPath: flowSources.path),
                  !hits.isEmpty else {
                return fail("G1", "Flow Inbox import did not clone into Flow/ or log Sources.txt / AssetRegistry")
            }
            FlowInboxWatcher.shared.stop()
            GenerativeQueueStore.shared.dismissToast()
            log("PASS [G1] DispatchSource FlowInboxWatcher, .crdownload guard, APFS clone, MediaStore import & Toast verified")
        } catch {
            return fail("G1", "error: \(error.localizedDescription)")
        }

        // =========================================================================
        // G2: Gemini Nano Banana 2.1 Image Generation (<=14 Refs Guard + Untitled -> Saved Relocation)
        // =========================================================================
        do {
            let tooManyRefs = Array(repeating: samplePNGURL.path, count: 15)
            var threwRefCap = false
            do {
                _ = try await GoogleMediaProvider.shared.generateImage(request: GoogleImageRequest(
                    prompt: "Too many refs",
                    referenceImagePaths: tooManyRefs
                ))
            } catch let err as GoogleMediaError {
                if case .invalidArguments = err { threwRefCap = true }
            }
            guard threwRefCap else {
                return fail("G2", "Expected invalidArguments when passing 15 reference images")
            }

            let model = EditorModel()
            defer {
                model.forgetSlot()
                UserDefaults.standard.removeObject(forKey: "lastSession")
            }
            let res = try await GoogleMediaProvider.shared.generateImage(request: GoogleImageRequest(
                prompt: "Minimalist studio hero shot",
                model: .nanoBanana21,
                aspectRatio: "16:9",
                resolution: .r2K,
                referenceImagePaths: [samplePNGURL.path, samplePNGURL.path],
                projectFileURL: model.fileURL
            ))
            guard mockServer.sawApiRevisionHeader,
                  mockServer.sawApiKeyHeader,
                  FileManager.default.fileExists(atPath: res.localURL.path),
                  res.localURL.path.contains("HeldGenerated") else {
                return fail("G2", "Nano Banana 2.1 headers or held output path failed: \(res.localURL.path)")
            }

            let imported: [MediaAsset] = await withCheckedContinuation { cont in
                model.importFiles([res.localURL], offerMatch: false) { cont.resume(returning: $0) }
            }
            guard let imgAsset = imported.first else {
                return fail("G2", "Failed importing generated Nano Banana image into EditorModel")
            }

            let savedDir = root.appendingPathComponent("SavedGoogleProject", isDirectory: true)
            try FileManager.default.createDirectory(at: savedDir, withIntermediateDirectories: true)
            model.saveForTest(to: savedDir.appendingPathComponent("google_demo.room"))
            UserDefaults.standard.removeObject(forKey: "lastSession")

            guard let relocated = model.project.asset(imgAsset.id),
                  relocated.path.hasPrefix(savedDir.appendingPathComponent("Generated Media/Google").standardizedFileURL.path),
                  FileManager.default.fileExists(atPath: relocated.path) else {
                return fail("G2", "Untitled -> Saved relocation did not move Generated Media/Google beside .room")
            }
            log("PASS [G2] Nano Banana 2.1 (Api-Revision 2026-05-20), 14-ref guard & project save relocation verified")
        } catch {
            return fail("G2", "error: \(error.localizedDescription)")
        }

        // =========================================================================
        // G3: Gemini Omni 1.2 Flash Video Validation, Files Poll, Streaming MP4 & EEA Guard
        // =========================================================================
        do {
            var threwLastWithoutFirst = false
            do {
                _ = try await GoogleMediaProvider.shared.generateVideo(request: GoogleVideoRequest(
                    prompt: "Invalid last frame",
                    lastFramePath: samplePNGURL.path
                ))
            } catch let err as GoogleMediaError {
                if case .invalidArguments = err { threwLastWithoutFirst = true }
            }

            var threwTwoFrameCap = false
            do {
                _ = try await GoogleMediaProvider.shared.generateVideo(request: GoogleVideoRequest(
                    prompt: "Too long transition",
                    durationSec: 12,
                    firstFramePath: samplePNGURL.path,
                    lastFramePath: samplePNGURL.path
                ))
            } catch let err as GoogleMediaError {
                if case .invalidArguments = err { threwTwoFrameCap = true }
            }

            var threwSixRefCap = false
            do {
                _ = try await GoogleMediaProvider.shared.generateVideo(request: GoogleVideoRequest(
                    prompt: "Too many ref images",
                    referenceImagePaths: Array(repeating: samplePNGURL.path, count: 7)
                ))
            } catch let err as GoogleMediaError {
                if case .invalidArguments = err { threwSixRefCap = true }
            }

            guard threwLastWithoutFirst, threwTwoFrameCap, threwSixRefCap else {
                return fail("G3", "Omni validation failed (last=\(threwLastWithoutFirst), cap10=\(threwTwoFrameCap), ref6=\(threwSixRefCap))")
            }

            let vidReq = GoogleVideoRequest(
                prompt: "Smooth camera transition between opening and closing shot",
                aspectRatio: .landscape16x9,
                resolution: .p720,
                durationSec: 6,
                firstFramePath: samplePNGURL.path,
                lastFramePath: samplePNGURL.path,
                referenceImagePaths: [samplePNGURL.path]
            )
            let vidRes = try await GoogleMediaProvider.shared.generateVideo(request: vidReq)
            let vidHits = try await AssetRegistry.current().search(AssetSearchQuery(query: "Smooth camera transition", kind: .mediaVideo, limit: 10))
            guard !mockServer.sawLegacyTags,
                  mockServer.sawFileProcessingThenActive,
                  FileManager.default.fileExists(atPath: vidRes.localURL.path),
                  !vidHits.isEmpty else {
                return fail("G3", "Omni 1.2 Flash generation/Files polling/AssetRegistry failed")
            }

            var threwEEA = false
            do {
                _ = try await GoogleMediaProvider.shared.generateVideo(request: GoogleVideoRequest(
                    prompt: "TRIGGER_EEA_EMPTY continue motion",
                    durationSec: 6,
                    extendVideoPath: sampleMP4URL.path
                ))
            } catch let err as GoogleMediaError {
                if case .regionalRestriction(let msg) = err,
                   msg.contains("EEA") && msg.contains("Google Flow") {
                    threwEEA = true
                }
            }
            guard threwEEA else {
                return fail("G3", "EEA/UK empty video-to-video fallback guard did not fire")
            }
            log("PASS [G3] Omni 1.2 Flash validation, Files API ACTIVE poll, MP4 stream download & EEA/UK fallback verified")
        } catch {
            return fail("G3", "error: \(error.localizedDescription)")
        }

        // =========================================================================
        // G4: GenerativeJobCoordinator Concurrency Telemetry Under Nominal / Warm / Critical
        // =========================================================================
        do {
            AppleSiliconGovernor.thermalOverrideForTests = .nominal
            AppleSiliconGovernor.availableMemoryOverrideForTests = 8_000_000_000
            await GenerativeJobCoordinator.shared.resetTelemetryForTests()

            try await withThrowingTaskGroup(of: Void.self) { group in
                for i in 0..<4 {
                    group.addTask {
                        _ = try await GenerativeJobCoordinator.shared.run(title: "Cloud-\(i)", lane: .cloudAPI, subfolder: .google) { _, _ in
                            try await Task.sleep(nanoseconds: 100_000_000)
                            return true
                        }
                    }
                }
                try await group.waitForAll()
            }
            let peakNominalCloud = await GenerativeJobCoordinator.shared.peakCount(for: .cloudAPI)

            AppleSiliconGovernor.thermalOverrideForTests = .serious
            await GenerativeJobCoordinator.shared.resetTelemetryForTests()
            try await withThrowingTaskGroup(of: Void.self) { group in
                for i in 0..<3 {
                    group.addTask {
                        _ = try await GenerativeJobCoordinator.shared.run(title: "Warm-\(i)", lane: .cloudAPI, subfolder: .google) { _, _ in
                            try await Task.sleep(nanoseconds: 70_000_000)
                            return true
                        }
                    }
                }
                try await group.waitForAll()
            }
            let peakWarmCloud = await GenerativeJobCoordinator.shared.peakCount(for: .cloudAPI)

            AppleSiliconGovernor.thermalOverrideForTests = .nominal
            await GenerativeJobCoordinator.shared.resetTelemetryForTests()
            try await withThrowingTaskGroup(of: Void.self) { group in
                for i in 0..<2 {
                    group.addTask {
                        _ = try await GenerativeJobCoordinator.shared.run(title: "Local-\(i)", lane: .localChipM, subfolder: .audioBGM) { _, _ in
                            try await Task.sleep(nanoseconds: 70_000_000)
                            return true
                        }
                    }
                }
                try await group.waitForAll()
            }
            let peakLocal = await GenerativeJobCoordinator.shared.peakCount(for: .localChipM)

            AppleSiliconGovernor.thermalOverrideForTests = .critical
            var blockedCriticalLocal = false
            do {
                _ = try await GenerativeJobCoordinator.shared.run(title: "CriticalLocal", lane: .localChipM, subfolder: .audioSFX) { _, _ in true }
            } catch let err as GenerativeCoordinatorError {
                if case .throttled = err { blockedCriticalLocal = true }
            }
            AppleSiliconGovernor.thermalOverrideForTests = nil
            AppleSiliconGovernor.availableMemoryOverrideForTests = nil

            guard peakNominalCloud == 3, peakWarmCloud == 1, peakLocal == 1, blockedCriticalLocal else {
                return fail("G4", "Governor concurrency mismatch: nominalCloud=\(peakNominalCloud), warmCloud=\(peakWarmCloud), local=\(peakLocal), criticalBlocked=\(blockedCriticalLocal)")
            }
            log("PASS [G4] Apple Silicon Governor concurrency verified (cloud 3x->1x, local 1x->0x throttled)")
        } catch {
            return fail("G4", "error: \(error.localizedDescription)")
        }

        // =========================================================================
        // G5: 2 New MCP Google Media Tools + AgentTurn 1-Step Undo + Schema Budget (<65KB, 78 Tools)
        // =========================================================================
        do {
            let model = EditorModel()
            defer { model.forgetSlot() }
            _ = try await MCPTools.call("begin_agent_turn", ["turn_id": "turn-google", "summary": "Add Google Media"], model: model, client: nil)
            let imgOut = try await MCPTools.call("generate_google_image", [
                "prompt": "Minimal studio shot",
                "aspect_ratio": "16:9",
                "resolution": "1K",
                "place_at": 0.0,
                "duration": 2.0,
            ], model: model, client: nil, isExternal: true)
            let vidOut = try await MCPTools.call("generate_google_video", [
                "prompt": "Orbit product shot",
                "aspect_ratio": "16:9",
                "resolution": "720p",
                "duration_sec": 5,
                "place_at": 2.0,
            ], model: model, client: nil, isExternal: true)
            _ = try await MCPTools.call("commit_agent_turn", ["turn_id": "turn-google"], model: model, client: nil)

            guard let imgObj = parseJSON(imgOut), imgObj["asset_id"] != nil, imgObj["clip_id"] != nil,
                  let vidObj = parseJSON(vidOut), vidObj["asset_id"] != nil, vidObj["clip_id"] != nil,
                  model.project.clips.count == 2 else {
                return fail("G5", "MCP generate_google_image/video placement inside AgentTurn failed (clips=\(model.project.clips.count))")
            }

            model.undo()
            guard model.project.clips.isEmpty else {
                return fail("G5", "1-step Undo did not revert both Google Media MCP clips")
            }

            let schemaData = try JSONSerialization.data(withJSONObject: MCPTools.definitions, options: [.sortedKeys])
            let names = Set(MCPTools.definitions.compactMap { $0["name"] as? String })
            guard MCPTools.definitions.count == 78,
                  names.contains("generate_google_image"),
                  names.contains("generate_google_video"),
                  schemaData.count < 65_536 else {
                return fail("G5", "MCP tool count/budget failed: count=\(MCPTools.definitions.count), bytes=\(schemaData.count)")
            }
            log("PASS [G5] 2 Google Media MCP tools, AgentTurn 1-step Undo & schema budget verified (tools=\(MCPTools.definitions.count), bytes=\(schemaData.count))")
        } catch {
            return fail("G5", "error: \(error.localizedDescription)")
        }

        // =========================================================================
        // G6: GoogleMediaStudioView, GenerativeStudioContainerView & MediaEnginesSettings UI Smoke
        // =========================================================================
        do {
            let model = EditorModel()
            defer { model.forgetSlot() }
            let views: [(NSView, CGSize)] = [
                (NSHostingView(rootView: GoogleMediaStudioView(model: model)), CGSize(width: 280, height: 520)),
                (NSHostingView(rootView: GenerativeStudioContainerView(model: model)), CGSize(width: 280, height: 560)),
                (NSHostingView(rootView: MediaEnginesSettingsContent()), CGSize(width: 720, height: 680)),
            ]
            for (view, size) in views {
                view.frame = NSRect(origin: .zero, size: size)
                view.layoutSubtreeIfNeeded()
            }
            log("PASS [G6] GoogleMediaStudioView, GenerativeStudioContainerView & MediaEnginesSettings UI smoke verified")
        }

        log("ALL 6 GOOGLE MEDIA V2.3 CHECKS PASSED")
        return true
    }
}
