import AppKit
import AVFoundation
import Foundation
import Network
import SwiftUI

private final class AudioTestOnceGate: @unchecked Sendable {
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

/// Offline loopback mock HTTP server for `--audio-gen-v23-test` simulating:
/// 1) Gemini Interactions API (`gemini-3.8-flash-tts` + `lyria-3.5`),
/// 2) Local OpenAI-compatible TTS (`/v1/audio/speech`),
/// 3) Local ACE-Step Sidecar (`/generate`),
/// 4) ComfyUI endpoints (`/object_info/CheckpointLoaderSimple`, `/prompt`, `/history/...`, `/view`).
private final class V23AudioMockServer: @unchecked Sendable {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "local.hybrid.v23.audiomock")
    private let lock = NSLock()
    private(set) var port: UInt16 = 0
    private let sampleWAV: Data
    private(set) var capturedInteractionModels: [String] = []
    private(set) var sawSpeechMetadataAnnotation = false
    private(set) var sawSpeechEndpoint = false
    private(set) var capturedComfyGraphs: [[String: Any]] = []

    init(sampleWAV: Data) {
        self.sampleWAV = sampleWAV
    }

    func start() async throws {
        let l = try NWListener(using: .tcp, on: .any)
        l.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let gate = AudioTestOnceGate()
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
        conn.receive(minimumIncompleteLength: 1, maximumLength: 131_072) { [weak self] data, _, complete, err in
            guard let self else { conn.cancel(); return }
            var acc = buf
            if let data { acc.append(data) }
            if let req = Self.parseHTTP(acc) {
                self.respond(conn, req)
            } else if complete || err != nil || acc.count > 2 * 1024 * 1024 {
                conn.cancel()
            } else {
                self.receive(conn, buf: acc)
            }
        }
    }

    private struct ParsedReq {
        let method: String
        let path: String
        let body: Data
    }

    private static func parseHTTP(_ raw: Data) -> ParsedReq? {
        guard let sep = raw.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let headerText = String(data: raw[..<sep.lowerBound], encoding: .utf8) ?? ""
        let lines = headerText.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let cols = first.split(separator: " ", maxSplits: 2).map(String.init)
        guard cols.count >= 2 else { return nil }
        var contentLen = 0
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                contentLen = Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        let bodyStart = sep.upperBound
        guard raw.count - bodyStart >= contentLen else { return nil }
        let body = raw[bodyStart..<(bodyStart + contentLen)]
        return ParsedReq(method: cols[0].uppercased(), path: cols[1], body: Data(body))
    }

    private func respond(_ conn: NWConnection, _ req: ParsedReq) {
        func send(status: String = "200 OK", contentType: String, body: Data) {
            let head = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            conn.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in conn.cancel() })
        }
        func sendJSON(_ obj: Any, status: String = "200 OK") {
            let d = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
            send(status: status, contentType: "application/json", body: d)
        }

        let cleanPath = req.path.components(separatedBy: "?").first ?? req.path
        switch (req.method, cleanPath) {
        case ("GET", "/system_stats"):
            sendJSON(["devices": [["name": "Mock M4 Max", "vram_total": 32 * 1024 * 1024 * 1024, "vram_free": 24 * 1024 * 1024 * 1024]]])
        case ("GET", "/object_info/CheckpointLoaderSimple"):
            sendJSON(["CheckpointLoaderSimple": ["input": ["required": ["ckpt_name": [["acestep_v1.5_turbo.safetensors", "stable-audio-open-1.0.safetensors"]]]]]])
        case ("POST", "/prompt"):
            if let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
               let graph = obj["prompt"] as? [String: Any] {
                lock.lock()
                capturedComfyGraphs.append(graph)
                lock.unlock()
            }
            sendJSON(["prompt_id": "prompt-audio-23"])
        case ("GET", _) where cleanPath.hasPrefix("/history/"):
            sendJSON(["prompt-audio-23": ["outputs": ["8": ["audio": [["filename": "mock_comfy_audio.wav", "subfolder": "", "type": "output"]]]]]])
        case ("GET", "/view"):
            send(contentType: "audio/wav", body: sampleWAV)
        case ("POST", "/v1/audio/speech"), ("POST", "/audio/speech"):
            lock.lock()
            sawSpeechEndpoint = true
            lock.unlock()
            send(contentType: "audio/wav", body: sampleWAV)
        case ("POST", "/generate"):
            send(contentType: "audio/wav", body: sampleWAV)
        case ("POST", "/v1/interactions"):
            let obj = (try? JSONSerialization.jsonObject(with: req.body) as? [String: Any]) ?? [:]
            let modelName = (obj["model"] as? String) ?? ""
            var sawMeta = false
            if let inputArr = obj["input"] as? [[String: Any]] {
                for item in inputArr {
                    if let anns = item["annotations"] as? [[String: Any]],
                       anns.contains(where: { ($0["type"] as? String) == "speech_metadata" }) {
                        sawMeta = true
                    }
                }
            }
            lock.lock()
            capturedInteractionModels.append(modelName)
            if sawMeta { sawSpeechMetadataAnnotation = true }
            lock.unlock()
            sendJSON([
                "id": "int-audio-23",
                "status": "completed",
                "steps": [[
                    "type": "model_output",
                    "content": [[
                        "type": "audio",
                        "data": sampleWAV.base64EncodedString(),
                        "mime_type": "audio/wav",
                    ]],
                ]],
            ])
        default:
            sendJSON(["error": "Not found: \(cleanPath)"], status: "404 Not Found")
        }
    }
}

/// Offline deterministic verification suite for Wave 2A (`CP-3.3` AI Audio Studio + `GenerativeJobCoordinator`):
/// `Hybrid Editor --audio-gen-v23-test`
@MainActor
enum AudioGenV23Test {
    nonisolated static func runIfRequested() {
        guard CommandLine.arguments.contains("--audio-gen-v23-test") else { return }
        Task { @MainActor in
            let ok = await run()
            exit(ok ? 0 : 1)
        }
    }

    private static func log(_ msg: String) {
        FileHandle.standardOutput.write(Data("[audio-gen-v23-test] \(msg)\n".utf8))
    }

    private static func fail(_ id: String, _ msg: String) -> Bool {
        FileHandle.standardError.write(Data("[audio-gen-v23-test] FAIL [\(id)]: \(msg)\n".utf8))
        return false
    }

    private static func makeSampleStereoWAV(durationSec: Double = 2.0, freq: Double = 330.0) -> Data {
        let sr = 48_000
        let n = max(1, Int((durationSec * Double(sr)).rounded()))
        var stereo = [Float](repeating: 0, count: n * 2)
        for i in 0..<n {
            let t = Double(i) / Double(sr)
            let v = Float(sin(2 * .pi * freq * t) * 0.25)
            stereo[i * 2] = v
            stereo[i * 2 + 1] = v
        }
        return AudioDSPHelpers.encodeStereoWAV(samples: stereo, sampleRate: sr)
    }

    private static func parseJSON(_ content: [[String: Any]]) -> [String: Any]? {
        guard let text = content.first(where: { ($0["type"] as? String) == "text" })?["text"] as? String,
              let data = text.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    static func run() async -> Bool {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("hybrid_audio_gen_v23_\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            return fail("SETUP", "mkdir failed: \(error.localizedDescription)")
        }

        let prevRoot = HybridStorage.overrideRootForTests
        let prevHeldGen = GenerativeMediaStorage.heldRootForTests
        let prevThermal = AppleSiliconGovernor.thermalOverrideForTests
        let prevMem = AppleSiliconGovernor.availableMemoryOverrideForTests
        let prevComfy = ComfyConnectionPrefs.load()
        let prevAudio = AudioStudioPrefs.load()
        let prevGemini = try? AppSecrets.shared.get(.geminiAPIKey)
        let prevLastSession = UserDefaults.standard.string(forKey: "lastSession")
        UserDefaults.standard.removeObject(forKey: "lastSession")

        HybridStorage.overrideRootForTests = root
        GenerativeMediaStorage.heldRootForTests = root.appendingPathComponent("HeldGenerated", isDirectory: true)

        defer {
            AppleSiliconGovernor.thermalOverrideForTests = prevThermal
            AppleSiliconGovernor.availableMemoryOverrideForTests = prevMem
            prevComfy.save()
            prevAudio.save()
            if let prevLastSession { UserDefaults.standard.set(prevLastSession, forKey: "lastSession") }
            else { UserDefaults.standard.removeObject(forKey: "lastSession") }
            if let prevGemini { try? AppSecrets.shared.set(prevGemini, for: .geminiAPIKey) }
            else { try? AppSecrets.shared.delete(.geminiAPIKey) }
            GenerativeMediaStorage.heldRootForTests = prevHeldGen
            HybridStorage.overrideRootForTests = prevRoot
            try? FileManager.default.removeItem(at: root)
        }

        let sampleWAV = makeSampleStereoWAV(durationSec: 2.0, freq: 330.0)
        let mockServer = V23AudioMockServer(sampleWAV: sampleWAV)
        do {
            try await mockServer.start()
        } catch {
            return fail("SETUP", "Mock HTTP server start failed: \(error.localizedDescription)")
        }
        defer { mockServer.stop() }

        let mockBase = "http://127.0.0.1:\(mockServer.port)"
        var testComfy = ComfyConnectionPrefs()
        testComfy.mode = .cloudflare
        testComfy.endpointURL = mockBase
        testComfy.save()

        try? AppSecrets.shared.set("AIzaMockAudioV23SecretKey", for: .geminiAPIKey)

        // =========================================================================
        // A1: SubtitleVoiceoverEngine Strict Sync (0.85x-1.25x, 0 Overlap) + -16 LUFS + Save Relocation + Undo
        // =========================================================================
        do {
            let srt = """
            1
            00:00:00,000 --> 00:00:00,600
            Xin chào các bạn hôm nay chúng ta cùng dựng một thước phim thật nhanh và gọn nhé

            2
            00:00:00,600 --> 00:00:02,000
            Chuyển cảnh mượt mà chuẩn âm lượng

            3
            00:00:02,100 --> 00:00:03,400
            Kết thúc sắc nét
            """
            let parsed = SubtitleParser.parse(srt)
            guard parsed.count == 3 else {
                return fail("A1", "SubtitleParser expected 3 cues, got \(parsed.count)")
            }

            let model = EditorModel()
            let req = VoiceoverRequest(
                cues: parsed,
                syncMode: .strictSync,
                backend: .macOS,
                voice: "vi-VN",
                autoDuckBGM: false,
                projectFileURL: model.fileURL,
                projectID: nil
            )
            let voRes = try await SubtitleVoiceoverEngine.shared.generate(request: req)

            // Verify zero cue overlaps & clamped rates in [0.85, 1.25]
            for i in voRes.cueTimings.indices {
                let t = voRes.cueTimings[i]
                guard t.appliedRate >= 0.85 - 1e-4, t.appliedRate <= 1.25 + 1e-4 else {
                    return fail("A1", "Rate out of [0.85, 1.25]: \(t.appliedRate)")
                }
                if i + 1 < voRes.cueTimings.count {
                    let next = voRes.cueTimings[i + 1]
                    guard next.start >= t.end - 1e-4 else {
                        return fail("A1", "Strict sync overlap detected between cue \(i) end \(t.end) and cue \(i + 1) start \(next.start)")
                    }
                }
            }

            // Verify Loudness (-16.0 ± 1.5 LUFS)
            guard abs(voRes.measuredLUFS - (-16.0)) <= 1.5 else {
                return fail("A1", "Voiceover loudness out of -16 ± 1.5 LUFS range: \(voRes.measuredLUFS)")
            }
            guard voRes.localURL.path.contains("Generated Media") || voRes.localURL.path.contains("HeldGenerated"),
                  FileManager.default.fileExists(atPath: voRes.localURL.path) else {
                return fail("A1", "Voiceover WAV not persisted in Generated Media hierarchy: \(voRes.localURL.path)")
            }

            let placed = try await SubtitleVoiceoverEngine.placeOnTimeline(result: voRes, into: model, autoDuckBGM: false)
            guard model.project.clips.contains(where: { $0.id == placed.clipID }) else {
                return fail("A1", "Voiceover clip not placed on timeline")
            }

            // Verify Untitled -> Saved relocation moves Generated Media beside .room
            let savedDir = root.appendingPathComponent("SavedProject", isDirectory: true)
            try FileManager.default.createDirectory(at: savedDir, withIntermediateDirectories: true)
            let savedProjectURL = savedDir.appendingPathComponent("demo.room")
            model.saveForTest(to: savedProjectURL)
            UserDefaults.standard.removeObject(forKey: "lastSession")
            guard let relocatedAsset = model.project.asset(placed.asset.id),
                  relocatedAsset.path.hasPrefix(savedDir.appendingPathComponent("Generated Media").standardizedFileURL.path),
                  FileManager.default.fileExists(atPath: relocatedAsset.path) else {
                return fail("A1", "Saved project did not relocate held Generated Media beside demo.room")
            }

            // Verify 1-step Undo removes clip cleanly
            model.undo()
            guard !model.project.clips.contains(where: { $0.id == placed.clipID }) else {
                return fail("A1", "1-step Undo did not remove placed voiceover clip")
            }

            log(String(format: "PASS [A1] Voiceover strict_sync, 0 overlap, %.2f LUFS, relocation & 1-step Undo verified", voRes.measuredLUFS))
        } catch {
            return fail("A1", "error: \(error.localizedDescription)")
        }

        // =========================================================================
        // A2: Gemini 3.8 TTS (speech_metadata) + Local OpenAI /v1/audio/speech Mock Loopback
        // =========================================================================
        do {
            let cue = [VoiceoverCue(start: 0.0, end: 1.8, text: "Chào mừng đến với Studio", speaker: "Host", style: "warm")]
            let gemReq = VoiceoverRequest(
                cues: cue,
                syncMode: .naturalFlow,
                backend: .geminiTTS,
                voice: "Kore",
                geminiModel: "gemini-3.8-flash-tts",
                geminiVoice: "Kore",
                geminiBaseURLOverride: mockBase
            )
            let gemRes = try await SubtitleVoiceoverEngine.shared.generate(request: gemReq)

            let localReq = VoiceoverRequest(
                cues: cue,
                syncMode: .naturalFlow,
                backend: .localOpenAI,
                voice: "alloy",
                localTTSBaseURL: "\(mockBase)/v1",
                localTTSModel: "kokoro"
            )
            let localRes = try await SubtitleVoiceoverEngine.shared.generate(request: localReq)

            guard mockServer.capturedInteractionModels.contains("gemini-3.8-flash-tts"),
                  mockServer.sawSpeechMetadataAnnotation,
                  mockServer.sawSpeechEndpoint,
                  gemRes.durationSec > 0.5,
                  localRes.durationSec > 0.5 else {
                return fail("A2", "Gemini 3.8 TTS / Local OpenAI TTS mock check failed")
            }
            log("PASS [A2] Gemini 3.8 TTS (speech_metadata) & Local OpenAI TTS loopback verified")
        } catch {
            return fail("A2", "error: \(error.localizedDescription)")
        }

        // =========================================================================
        // A3: ACE-Step 1.5 BGM Workflow Graph + ComfyUI & Lyria 3.5 + AssetRegistry
        // =========================================================================
        do {
            guard let rawGraph = ComfyUIClient.galleryTemplate(id: "ace_step_15_bgm"),
                  let graphData = try? JSONSerialization.data(withJSONObject: rawGraph),
                  let graphText = String(data: graphData, encoding: .utf8),
                  graphText.contains("acestep_v1.5_turbo.safetensors"),
                  graphText.contains("qwen_0.6b_ace15.safetensors"),
                  graphText.contains("TextEncodeAceStepAudio"),
                  graphText.contains("EmptyAceStepLatentAudio"),
                  graphText.contains("VAEDecodeAudio"),
                  graphText.contains("SaveAudio") else {
                return fail("A3", "ace_step_15_bgm workflow graph incomplete")
            }

            let comfyBGM = try await ACEStepAudioProvider.shared.generate(request: BGMGenerationRequest(
                prompt: "Upbeat lo-fi Saigon chill",
                durationSec: 20,
                bpm: 112,
                backend: .comfyUI,
                comfyPrefsOverride: testComfy
            ))
            let lyriaBGM = try await ACEStepAudioProvider.shared.generate(request: BGMGenerationRequest(
                prompt: "Warm acoustic guitar morning",
                durationSec: 20,
                bpm: 96,
                backend: .lyriaCloud,
                geminiBaseURLOverride: mockBase
            ))

            let hits = try await AssetRegistry.current().search(AssetSearchQuery(query: "Saigon", kind: .bgm, limit: 10))
            guard comfyBGM.license.contains("MIT"),
                  lyriaBGM.backend == .lyriaCloud,
                  mockServer.capturedInteractionModels.contains("lyria-3.5"),
                  FileManager.default.fileExists(atPath: comfyBGM.localURL.path),
                  !hits.isEmpty else {
                return fail("A3", "ACEStepAudioProvider BGM execution or AssetRegistry lookup failed")
            }
            log("PASS [A3] ACE-Step 1.5 MIT graph, Lyria 3.5 & AssetRegistry (.bgm) verified")
        } catch {
            return fail("A3", "error: \(error.localizedDescription)")
        }

        // =========================================================================
        // A4: Stable Audio Open 1.0 Graph + License Notice + AutoSFXEngine Integration
        // =========================================================================
        do {
            guard let sfxGraph = ComfyUIClient.galleryTemplate(id: "stable_audio_open_10_sfx"),
                  let compatGraph = ComfyUIClient.galleryTemplate(id: "stable_audio_sfx"),
                  let d1 = try? JSONSerialization.data(withJSONObject: sfxGraph),
                  let d2 = try? JSONSerialization.data(withJSONObject: compatGraph),
                  let t1 = String(data: d1, encoding: .utf8),
                  let t2 = String(data: d2, encoding: .utf8),
                  t1.contains("CheckpointLoaderSimple"),
                  t1.contains("stable-audio-open-1.0.safetensors"),
                  t1.contains("VAEDecodeAudio"),
                  t2.contains("CheckpointLoaderSimple"),
                  t2.contains("VAEDecodeAudio") else {
                return fail("A4", "stable_audio_open_10_sfx / stable_audio_sfx graph missing CheckpointLoaderSimple or VAEDecodeAudio")
            }

            let sfxRes = try await StableAudioOpenProvider.shared.generate(request: SFXGenerationRequest(
                prompt: "Crisp futuristic camera shutter click foley",
                durationSec: 2.0,
                tags: ["shutter-sfx"],
                comfyPrefsOverride: testComfy
            ))
            let hits = try await AssetRegistry.current().search(AssetSearchQuery(query: "shutter-sfx", kind: .sfx, limit: 10))
            guard sfxRes.licenseNotice.contains("Stability AI Community License"),
                  !hits.isEmpty else {
                return fail("A4", "StableAudioOpenProvider license notice or AssetRegistry SFX indexing failed")
            }

            let model = EditorModel()
            let synthesized = await AutoSFXEngine.generateMissingSFX(tags: ["laserwhoosh"], model: model, comfyPrefs: testComfy)
            let sfxFollowup = try await AssetRegistry.current().search(AssetSearchQuery(query: "laserwhoosh", kind: .sfx, limit: 5))
            guard synthesized.count == 1, !sfxFollowup.isEmpty else {
                return fail("A4", "AutoSFXEngine.generateMissingSFX did not register missing tag in AssetRegistry")
            }
            log("PASS [A4] Stable Audio Open 1.0 graph, Community License notice & AutoSFX hook verified")
        } catch {
            return fail("A4", "error: \(error.localizedDescription)")
        }

        // =========================================================================
        // A5: 3 New MCP Tools (AgentTurn + 1-Step Undo) + Schema Budget + Apple Silicon Governor
        // =========================================================================
        do {
            var prefs = AudioStudioPrefs.load()
            prefs.ttsBackend = .macOS
            prefs.bgmBackend = .comfyUI
            prefs.stableAudioLicenseAccepted = true
            prefs.save()

            let model = EditorModel()
            // Test generate_bgm inside an AgentTurn
            _ = try await MCPTools.call("begin_agent_turn", ["turn_id": "turn-bgm", "summary": "Add BGM"], model: model, client: nil)
            let bgmOut = try await MCPTools.call("generate_bgm", [
                "prompt": "Smooth podcast ambient bed",
                "duration_sec": 18.0,
                "bpm": 95.0,
            ], model: model, client: nil, isExternal: true)
            _ = try await MCPTools.call("commit_agent_turn", ["turn_id": "turn-bgm"], model: model, client: nil)

            guard let bgmObj = parseJSON(bgmOut),
                  bgmObj["asset_id"] != nil,
                  bgmObj["registry_asset_id"] != nil,
                  model.project.clips.count == 1 else {
                return fail("A5", "generate_bgm MCP AgentTurn placement failed")
            }
            model.undo()
            guard model.project.clips.isEmpty else {
                return fail("A5", "1-step Undo did not revert generate_bgm turn")
            }

            // Test generate_voiceover_from_captions + generate_sfx via MCP
            let voOut = try await MCPTools.call("generate_voiceover_from_captions", [
                "cues": [["start": 0.0, "end": 1.5, "text": "Xin chào"]],
                "backend": "macOS",
                "auto_duck_bgm": false,
            ], model: model, client: nil)
            let sfxOut = try await MCPTools.call("generate_sfx", [
                "prompt": "Sharp swish",
                "duration_sec": 1.5,
                "tags": ["whoosh"],
                "align_time": 0.8,
            ], model: model, client: nil)
            guard parseJSON(voOut)?["asset_id"] != nil,
                  parseJSON(sfxOut)?["asset_id"] != nil,
                  model.project.clips.count == 2 else {
                return fail("A5", "generate_voiceover_from_captions or generate_sfx MCP call failed")
            }
            model.undo()
            model.undo()
            guard model.project.clips.isEmpty else {
                return fail("A5", "Undo stack failed reverting MCP voiceover/SFX clips")
            }

            // Verify AppleSiliconGovernor throttling under simulated critical thermal state
            AppleSiliconGovernor.thermalOverrideForTests = .critical
            let throttledCloud = AppleSiliconGovernor.maxConcurrency(for: .cloudAPI)
            let throttledLocal = AppleSiliconGovernor.maxConcurrency(for: .localChipM)
            var threwThrottle = false
            do {
                _ = try await GenerativeJobCoordinator.shared.run(title: "BlockedLocal", lane: .localChipM, subfolder: .audioSFX) { _, _ in
                    return true
                }
            } catch let err as GenerativeCoordinatorError {
                if case .throttled = err { threwThrottle = true }
            }
            AppleSiliconGovernor.thermalOverrideForTests = nil
            guard throttledCloud == 1, throttledLocal == 0, threwThrottle else {
                return fail("A5", "AppleSiliconGovernor failed throttling: cloud=\(throttledCloud), local=\(throttledLocal), threw=\(threwThrottle)")
            }

            // Verify MCP schema byte budget strictly < 65,536
            let schemaData = try JSONSerialization.data(withJSONObject: MCPTools.definitions, options: [.sortedKeys])
            let toolNames = Set(MCPTools.definitions.compactMap { $0["name"] as? String })
            guard toolNames.contains("generate_voiceover_from_captions"),
                  toolNames.contains("generate_bgm"),
                  toolNames.contains("generate_sfx"),
                  schemaData.count < 65_536 else {
                return fail("A5", "MCP schema registration/budget check failed (bytes=\(schemaData.count))")
            }
            log("PASS [A5] 3 MCP Audio Studio tools, Undo, AppleSiliconGovernor & schema budget verified (tools=\(MCPTools.definitions.count), bytes=\(schemaData.count))")
        } catch {
            return fail("A5", "error: \(error.localizedDescription)")
        }

        // =========================================================================
        // A6: AudioStudioView, GenerationQueuePill & LibraryView (.studio) UI Smoke
        // =========================================================================
        do {
            let model = EditorModel()
            let views: [(NSView, CGSize)] = [
                (NSHostingView(rootView: AudioStudioView(model: model)), CGSize(width: 280, height: 520)),
                (NSHostingView(rootView: GenerationQueuePill(model: model)), CGSize(width: 200, height: 34)),
                (NSHostingView(rootView: LibraryView(model: model, media: model.media)), CGSize(width: 280, height: 600)),
            ]
            for (view, size) in views {
                view.frame = NSRect(origin: .zero, size: size)
                view.layoutSubtreeIfNeeded()
            }
            log("PASS [A6] AudioStudioView, GenerationQueuePill & LibraryView UI smoke verified")
        }

        log("ALL 6 AUDIO GEN V2.3 CHECKS PASSED")
        return true
    }
}
