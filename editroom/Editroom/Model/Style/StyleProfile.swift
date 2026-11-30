import Foundation

// MARK: - Style Profile Contract (`style.json`)

public struct SourceMetadata: Codable, Sendable, Equatable {
    public var referenceFilename: String
    public var durationSec: Double
    public var width: Int
    public var height: Int
    public var fps: Double
    public var extractedAt: Date
    public var usedVLM: Bool

    public init(
        referenceFilename: String,
        durationSec: Double,
        width: Int,
        height: Int,
        fps: Double,
        extractedAt: Date = Date(),
        usedVLM: Bool = false
    ) {
        self.referenceFilename = referenceFilename
        self.durationSec = durationSec
        self.width = width
        self.height = height
        self.fps = fps
        self.extractedAt = extractedAt
        self.usedVLM = usedVLM
    }
}

public struct TransitionWeight: Codable, Sendable, Equatable {
    public var transitionAssetId: String
    public var weight: Double

    public init(transitionAssetId: String, weight: Double) {
        self.transitionAssetId = transitionAssetId
        self.weight = weight
    }
}

public struct PacingProfile: Codable, Sendable, Equatable {
    public var hookDurationSec: Double
    public var hookASLSec: Double
    public var bodyASLSec: Double
    public var outroASLSec: Double
    public var beatAlignmentRatio: Double
    public var punchInZoomRatio: Double
    public var dominantTransitions: [TransitionWeight]

    public init(
        hookDurationSec: Double = 3.0,
        hookASLSec: Double = 1.2,
        bodyASLSec: Double = 2.0,
        outroASLSec: Double = 2.5,
        beatAlignmentRatio: Double = 0.0,
        punchInZoomRatio: Double = 1.0,
        dominantTransitions: [TransitionWeight] = []
    ) {
        self.hookDurationSec = hookDurationSec
        self.hookASLSec = hookASLSec
        self.bodyASLSec = bodyASLSec
        self.outroASLSec = outroASLSec
        self.beatAlignmentRatio = beatAlignmentRatio
        self.punchInZoomRatio = punchInZoomRatio
        self.dominantTransitions = dominantTransitions
    }
}

public struct AudioProfile: Codable, Sendable, Equatable {
    public var silenceThresholdMs: Int
    public var microCrossfadeMs: Int
    public var targetLUFS: Double
    public var bgmDuckingDeltaDB: Double
    public var sfxDensityPerMinute: Double

    public init(
        silenceThresholdMs: Int = 180,
        microCrossfadeMs: Int = 12,
        targetLUFS: Double = -14.0,
        bgmDuckingDeltaDB: Double = -12.0,
        sfxDensityPerMinute: Double = 4.0
    ) {
        self.silenceThresholdMs = silenceThresholdMs
        self.microCrossfadeMs = microCrossfadeMs
        self.targetLUFS = targetLUFS
        self.bgmDuckingDeltaDB = bgmDuckingDeltaDB
        self.sfxDensityPerMinute = sfxDensityPerMinute
    }
}

public struct ColorProfile: Codable, Sendable, Equatable {
    public var lutAssetId: String?
    public var exposureOffsetEV: Double
    public var contrast: Double
    public var saturation: Double
    public var temperatureKelvinShift: Double
    public var targetAspectRatio: String
    public var faceFramingRatio: Double

    public init(
        lutAssetId: String? = nil,
        exposureOffsetEV: Double = 0,
        contrast: Double = 1.0,
        saturation: Double = 1.0,
        temperatureKelvinShift: Double = 0,
        targetAspectRatio: String = "9:16",
        faceFramingRatio: Double = 0.5
    ) {
        self.lutAssetId = lutAssetId
        self.exposureOffsetEV = exposureOffsetEV
        self.contrast = contrast
        self.saturation = saturation
        self.temperatureKelvinShift = temperatureKelvinShift
        self.targetAspectRatio = targetAspectRatio
        self.faceFramingRatio = faceFramingRatio
    }
}

public enum CaptionSyncMode: String, Codable, Sendable, CaseIterable {
    case wordByWordKaraoke
    case phrase
    case keywordCallout
}

public struct CaptionProfile: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var normalizedYPosition: Double
    public var maxWordsPerLine: Int
    public var mode: CaptionSyncMode
    public var highlightHexColor: String

    public init(
        enabled: Bool = true,
        normalizedYPosition: Double = 0.78,
        maxWordsPerLine: Int = 4,
        mode: CaptionSyncMode = .wordByWordKaraoke,
        highlightHexColor: String = "#FFD43B"
    ) {
        self.enabled = enabled
        self.normalizedYPosition = normalizedYPosition
        self.maxWordsPerLine = maxWordsPerLine
        self.mode = mode
        self.highlightHexColor = highlightHexColor
    }
}

public struct BRollRules: Codable, Sendable, Equatable {
    public var coverageRatio: Double
    public var avgInsertDurationSec: Double
    public var semanticGuidelines: [String]

    public init(
        coverageRatio: Double = 0.35,
        avgInsertDurationSec: Double = 1.8,
        semanticGuidelines: [String] = []
    ) {
        self.coverageRatio = coverageRatio
        self.avgInsertDurationSec = avgInsertDurationSec
        self.semanticGuidelines = semanticGuidelines
    }
}

public struct StyleProfile: Codable, Sendable, Identifiable, Equatable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let id: UUID
    public var name: String
    public var sourceMetadata: SourceMetadata
    public var pacing: PacingProfile
    public var audio: AudioProfile
    public var color: ColorProfile
    public var captions: CaptionProfile
    public var brollRules: BRollRules

    public init(
        schemaVersion: Int = StyleProfile.currentSchemaVersion,
        id: UUID = UUID(),
        name: String,
        sourceMetadata: SourceMetadata,
        pacing: PacingProfile = PacingProfile(),
        audio: AudioProfile = AudioProfile(),
        color: ColorProfile = ColorProfile(),
        captions: CaptionProfile = CaptionProfile(),
        brollRules: BRollRules = BRollRules()
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.sourceMetadata = sourceMetadata
        self.pacing = pacing
        self.audio = audio
        self.color = color
        self.captions = captions
        self.brollRules = brollRules
    }

    public func validate() throws {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw StyleProfileValidationError.unsupportedSchemaVersion(schemaVersion)
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StyleProfileValidationError.missingName
        }
        guard (0.0...1.0).contains(pacing.beatAlignmentRatio),
              pacing.punchInZoomRatio >= 1.0,
              audio.silenceThresholdMs >= 0,
              audio.microCrossfadeMs >= 0,
              (0.0...1.0).contains(captions.normalizedYPosition),
              (0.0...1.0).contains(brollRules.coverageRatio) else {
            throw StyleProfileValidationError.outOfRangeParameter
        }
    }
}

public enum StyleProfileValidationError: LocalizedError, Equatable, Sendable {
    case unsupportedSchemaVersion(Int)
    case missingName
    case outOfRangeParameter

    public var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let v):
            return "Unsupported StyleProfile schemaVersion: \(v)."
        case .missingName:
            return "StyleProfile name must not be empty."
        case .outOfRangeParameter:
            return "StyleProfile parameter out of valid normalized bounds."
        }
    }
}
