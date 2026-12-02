import Foundation

enum VoiceoverTTSBackend: String, Codable, CaseIterable, Identifiable, Sendable {
    case macOS
    case localOpenAI
    case geminiTTS
    case openAITTS
    case comfyUI

    var id: String { rawValue }

    var label: String {
        switch self {
        case .macOS: "Tier 1 · macOS Speech (Offline)"
        case .localOpenAI: "Tier 1 · Local TTS (/v1)"
        case .geminiTTS: "Tier 2 · Gemini 3.8 TTS (Cloud)"
        case .openAITTS: "Tier 2 · OpenAI TTS (Cloud)"
        case .comfyUI: "Tier 3 · ComfyUI Voice Clone"
        }
    }

    var lane: GenerativeLane {
        switch self {
        case .macOS, .localOpenAI:
            return .localChipM
        case .geminiTTS, .openAITTS:
            return .cloudAPI
        case .comfyUI:
            let url = ComfyConnectionPrefs.load().endpointURL.lowercased()
            return (url.contains("127.0.0.1") || url.contains("localhost")) ? .localChipM : .cloudAPI
        }
    }
}

enum BGMGenerationBackend: String, Codable, CaseIterable, Identifiable, Sendable {
    case comfyUI
    case localSidecar
    case lyriaCloud

    var id: String { rawValue }

    var label: String {
        switch self {
        case .comfyUI: "ACE-Step 1.5 · ComfyUI (MIT)"
        case .localSidecar: "ACE-Step 1.5 · Local Sidecar (MPS)"
        case .lyriaCloud: "Gemini Lyria 3.5 · Cloud API"
        }
    }

    var lane: GenerativeLane {
        switch self {
        case .localSidecar:
            return .localChipM
        case .comfyUI:
            let url = ComfyConnectionPrefs.load().endpointURL.lowercased()
            return (url.contains("127.0.0.1") || url.contains("localhost")) ? .localChipM : .cloudAPI
        case .lyriaCloud:
            return .cloudAPI
        }
    }
}

/// Persistent preferences for AI Audio Studio & Flow Inbox (`UserDefaults`).
struct AudioStudioPrefs: Codable, Equatable, Sendable {
    var ttsBackend: VoiceoverTTSBackend = .macOS
    var ttsVoice: String = "vi-VN"
    var geminiTTSModel: String = "gemini-3.8-flash-tts"
    var geminiTTSVoice: String = "Kore"
    var localTTSBaseURL: String = "http://127.0.0.1:8880/v1"
    var localTTSModel: String = "kokoro"
    var bgmBackend: BGMGenerationBackend = .comfyUI
    var aceStepSidecarURL: String = "http://127.0.0.1:8001"
    var stableAudioLicenseAccepted: Bool = false
    var flowInboxBookmark: Data? = nil
    var flowInboxPath: String = ""

    private static let defaultsKey = "hybridAudioStudioPrefsV23"

    static func load(defaults: UserDefaults = .standard) -> AudioStudioPrefs {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(AudioStudioPrefs.self, from: data) else {
            return AudioStudioPrefs()
        }
        return decoded
    }

    func save(defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}
