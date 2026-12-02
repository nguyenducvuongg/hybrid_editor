import Foundation

struct BGMGenerationRequest: Sendable {
    var prompt: String
    var lyrics: String = "[inst]"
    var durationSec: Double = 30.0
    var bpm: Double = 120.0
    var mood: String = ""
    var backend: BGMGenerationBackend = .comfyUI
    var seed: Int = Int.random(in: 1...Int(Int32.max))
    var autoDuck: Bool = true
    var beatSync: Bool = false
    var projectFileURL: URL? = nil
    var projectID: UUID? = nil
    var geminiBaseURLOverride: String? = nil
    var sidecarBaseURLOverride: String? = nil
    var comfyPrefsOverride: ComfyConnectionPrefs? = nil
    var secrets: any SecretStore = AppSecrets.shared
}

struct BGMGenerationResult: Sendable {
    var localURL: URL
    var durationSec: Double
    var bpm: Double
    var backend: BGMGenerationBackend
    var workflowName: String
    var license: String
    var registryAssetID: String?
}

/// Commercial-safe Background Music provider: ACE-Step 1.5 (MIT via ComfyUI/Local Sidecar) + optional Gemini Lyria 3.5 (`CP-3.3`).
actor ACEStepAudioProvider {
    static let shared = ACEStepAudioProvider()

    func generate(request: BGMGenerationRequest) async throws -> BGMGenerationResult {
        let clampedDur = max(15.0, min(240.0, request.durationSec))
        let clampedBPM = max(40.0, min(240.0, request.bpm))
        let trimmedPrompt = request.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else {
            throw ComfyError.invalidWorkflow("BGM prompt is required.")
        }
        let fullPrompt = request.mood.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? trimmedPrompt
            : "\(trimmedPrompt), mood: \(request.mood)"

        return try await GenerativeJobCoordinator.shared.run(
            title: "BGM · \(request.backend == .lyriaCloud ? "Lyria 3.5" : "ACE-Step 1.5")",
            lane: request.backend.lane,
            subfolder: .audioBGM
        ) { _, updateProgress in
            let outDir = GenerativeMediaStorage.folder(for: .audioBGM, projectFileURL: request.projectFileURL)
            let stem = GenerativeMediaStorage.safeFilenameStem(trimmedPrompt, fallback: "bgm", maxBytes: 48)
            let localURL: URL
            let wfName: String
            let license: String

            switch request.backend {
            case .comfyUI:
                updateProgress(0.2, "Running ACE-Step 1.5 via ComfyUI…")
                let comfyReq = ComfyGenerationRequest(
                    kind: .audio,
                    prompt: fullPrompt,
                    negativePrompt: "noise, distortion, clipping",
                    workflowNameOrPath: "gallery:ace_step_15_bgm",
                    steps: 8,
                    seed: request.seed,
                    seconds: clampedDur,
                    bpm: clampedBPM,
                    lyrics: request.lyrics.isEmpty ? "[inst]" : request.lyrics
                )
                let prefs = request.comfyPrefsOverride ?? ComfyConnectionPrefs.load()
                let generated = try await ComfyUIClient.shared.generate(
                    comfyReq,
                    prefs: prefs,
                    outputFolder: outDir,
                    secrets: request.secrets
                ) { msg in
                    updateProgress(0.55, msg)
                }
                localURL = generated.localURL
                wfName = generated.workflowName
                license = "MIT (ACE-Step 1.5)"

            case .localSidecar:
                updateProgress(0.25, "Running Local ACE-Step 1.5 Sidecar…")
                let prefs = AudioStudioPrefs.load()
                let base = (request.sidecarBaseURLOverride ?? prefs.aceStepSidecarURL)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                guard let url = URL(string: "\(base)/generate") else {
                    throw ComfyError.invalidEndpoint("Invalid ACE-Step sidecar URL: \(base)")
                }
                var req = URLRequest(url: url, timeoutInterval: 180)
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                let body: [String: Any] = [
                    "prompt": fullPrompt,
                    "lyrics": request.lyrics.isEmpty ? "[inst]" : request.lyrics,
                    "audio_duration": clampedDur,
                    "bpm": clampedBPM,
                    "seed": request.seed,
                ]
                req.httpBody = try JSONSerialization.data(withJSONObject: body)
                let (data, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
                guard (200..<300).contains(code) else {
                    throw ComfyError.httpError(code, String(data: data, encoding: .utf8) ?? "")
                }
                let rawAudio: Data
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let b64 = (obj["audio_base64"] as? String) ?? (obj["data"] as? String),
                   let decoded = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) {
                    rawAudio = decoded
                } else {
                    rawAudio = data
                }
                let dest = GenerativeMediaStorage.unusedURL(outDir.appendingPathComponent("bgm_acestep_\(stem).wav"))
                try HybridStorage.writeAtomicVerified(rawAudio, to: dest)
                localURL = dest
                wfName = "local-acestep-1.5"
                license = "MIT (ACE-Step 1.5)"

            case .lyriaCloud:
                updateProgress(0.25, "Generating BGM via Gemini Lyria 3.5…")
                guard let apiKey = try? request.secrets.get(.geminiAPIKey), !apiKey.isEmpty else {
                    throw VoiceoverError.missingAPIKey("Gemini Lyria 3.5")
                }
                let base = (request.geminiBaseURLOverride ?? "https://generativelanguage.googleapis.com/v1")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                let endpointStr = (base.hasSuffix("/v1") || base.hasSuffix("/v1beta"))
                    ? "\(base)/interactions"
                    : "\(base)/v1/interactions"
                guard let url = URL(string: endpointStr) else {
                    throw ComfyError.invalidEndpoint("Invalid Gemini endpoint URL: \(endpointStr)")
                }
                var req = URLRequest(url: url, timeoutInterval: 120)
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.setValue("2026-05-20", forHTTPHeaderField: "Api-Revision")
                req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
                let promptText = "\(fullPrompt). Tempo: \(Int(clampedBPM)) BPM. Duration: \(Int(clampedDur))s. \(request.lyrics)"
                req.httpBody = try JSONSerialization.data(withJSONObject: [
                    "model": "lyria-3.5",
                    "input": promptText,
                    "response_format": ["type": "audio", "mime_type": "audio/wav"],
                    "store": false,
                ])
                let (data, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
                guard (200..<300).contains(code) else {
                    throw ComfyError.httpError(code, String(data: data, encoding: .utf8) ?? "")
                }
                guard let audio = AudioDSPHelpers.decodeAudioFromInteractionJSON(data) else {
                    throw VoiceoverError.invalidAudioResponse("Lyria 3.5 returned no audio output")
                }
                let dest = GenerativeMediaStorage.unusedURL(outDir.appendingPathComponent("bgm_lyria_\(stem).wav"))
                try HybridStorage.writeAtomicVerified(audio.bytes, to: dest)
                localURL = dest
                wfName = "lyria-3.5"
                license = "Gemini API (lyria-3.5)"
            }

            GenerativeMediaStorage.appendProvenance(
                to: outDir,
                filename: localURL.lastPathComponent,
                source: request.backend.rawValue,
                model: wfName,
                prompt: fullPrompt,
                license: license
            )

            let regID: String? = try? await AssetRegistry.current().registerGeneratedAsset(
                fileURL: localURL,
                kind: .bgm,
                name: "BGM: \(stem)",
                summary: "\(fullPrompt) (\(Int(clampedBPM)) BPM · \(license))",
                tags: ["bgm", "music", request.backend == .lyriaCloud ? "lyria" : "acestep"],
                metadata: AssetTechnicalMetadata(durationSec: clampedDur, bpm: clampedBPM),
                license: license,
                projectId: request.projectID
            ).id

            return BGMGenerationResult(
                localURL: localURL,
                durationSec: clampedDur,
                bpm: clampedBPM,
                backend: request.backend,
                workflowName: wfName,
                license: license,
                registryAssetID: regID
            )
        }
    }
}
