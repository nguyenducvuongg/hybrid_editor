import Foundation

struct SFXGenerationRequest: Sendable {
    var prompt: String
    var negativePrompt: String = "speech, singing, noise, distortion"
    var durationSec: Double = 3.0
    var tags: [String] = []
    var seed: Int = Int.random(in: 1...Int(Int32.max))
    var steps: Int = 50
    var projectFileURL: URL? = nil
    var projectID: UUID? = nil
    var comfyPrefsOverride: ComfyConnectionPrefs? = nil
    var secrets: any SecretStore = AppSecrets.shared
}

struct SFXGenerationResult: Sendable {
    var localURL: URL
    var durationSec: Double
    var tags: [String]
    var workflowName: String
    var licenseNotice: String
    var registryAssetID: String?
}

/// 44.1 kHz stereo SFX / Foley / Loop provider using Stable Audio Open 1.0 (`stable_audio_open_10_sfx`) (`CP-3.3`).
actor StableAudioOpenProvider {
    static let shared = StableAudioOpenProvider()

    static let communityLicenseNotice =
        "Stable Audio Open 1.0 sử dụng Stability AI Community License (miễn phí cá nhân/nghiên cứu & doanh thu < $1M/năm). Nhạc nền thương mại mặc định khuyến nghị ACE-Step 1.5 (MIT)."

    func generate(request: SFXGenerationRequest) async throws -> SFXGenerationResult {
        let clampedDur = max(1.0, min(47.0, request.durationSec))
        let trimmedPrompt = request.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else {
            throw ComfyError.invalidWorkflow("SFX prompt is required.")
        }

        let prefs = request.comfyPrefsOverride ?? ComfyConnectionPrefs.load()
        let lowerURL = prefs.endpointURL.lowercased()
        let lane: GenerativeLane = (lowerURL.contains("127.0.0.1") || lowerURL.contains("localhost")) ? .localChipM : .cloudAPI

        return try await GenerativeJobCoordinator.shared.run(
            title: "SFX · Stable Audio Open 1.0",
            lane: lane,
            subfolder: .audioSFX
        ) { _, updateProgress in
            updateProgress(0.2, "Running Stable Audio Open 1.0…")
            let outDir = GenerativeMediaStorage.folder(for: .audioSFX, projectFileURL: request.projectFileURL)
            let comfyReq = ComfyGenerationRequest(
                kind: .audio,
                prompt: trimmedPrompt,
                negativePrompt: request.negativePrompt,
                workflowNameOrPath: "gallery:stable_audio_open_10_sfx",
                steps: max(1, min(100, request.steps)),
                seed: request.seed,
                seconds: clampedDur
            )
            let generated = try await ComfyUIClient.shared.generate(
                comfyReq,
                prefs: prefs,
                outputFolder: outDir,
                secrets: request.secrets
            ) { msg in
                updateProgress(0.6, msg)
            }

            let mergedTags = Array(Set(["sfx", "foley", "stable-audio"] + request.tags.map { $0.lowercased() })).sorted()
            let stem = GenerativeMediaStorage.safeFilenameStem(trimmedPrompt, fallback: "sfx", maxBytes: 48)
            GenerativeMediaStorage.appendProvenance(
                to: outDir,
                filename: generated.localURL.lastPathComponent,
                source: "comfyui-stable-audio-1.0",
                model: "stable-audio-open-1.0",
                prompt: trimmedPrompt,
                license: "Stability AI Community License"
            )

            let regID: String? = try? await AssetRegistry.current().registerGeneratedAsset(
                fileURL: generated.localURL,
                kind: .sfx,
                name: "SFX: \(stem)",
                summary: trimmedPrompt,
                tags: mergedTags,
                metadata: AssetTechnicalMetadata(durationSec: clampedDur),
                license: "Stability AI Community License",
                projectId: request.projectID
            ).id

            return SFXGenerationResult(
                localURL: generated.localURL,
                durationSec: clampedDur,
                tags: mergedTags,
                workflowName: generated.workflowName,
                licenseNotice: Self.communityLicenseNotice,
                registryAssetID: regID
            )
        }
    }
}
