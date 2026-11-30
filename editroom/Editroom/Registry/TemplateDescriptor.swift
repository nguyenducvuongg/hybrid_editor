import Foundation

// MARK: - Template Architecture (`template.json`)

public enum TemplateCategory: String, Codable, Sendable, CaseIterable {
    case projectBlueprint   // Complete project blueprint (Intro + Body + Outro)
    case timelineSection    // Reusable multi-track timeline segment
    case introOutro         // Branded intro / outro block
    case motionLayout       // Split-screen, PiP, product comparison frame
    case captionPreset      // Synchronized caption + callout preset
}

public enum TemplateSlotKind: String, Codable, Sendable, CaseIterable {
    case video              // A-Roll or B-Roll slot
    case image              // Product photo or logo
    case audio              // Voiceover or music track
    case text               // Title, price tag, or CTA
}

public enum SlotFitPolicy: String, Codable, Sendable, CaseIterable {
    case trimToSlot         // Trim incoming clip to exact slot length
    case stretchSlotToMedia // Stretch slot duration & ripple downstream tracks
    case loopMedia          // Loop media clip/BGM when shorter than slot
    case autoReframeFace    // Keep speaker centered using AutoReframeEngine
}

public struct TemplateSummaryMetadata: Codable, Sendable, Equatable {
    public let category: TemplateCategory
    public let slotCount: Int
    public let defaultStyleId: String?

    public init(category: TemplateCategory, slotCount: Int, defaultStyleId: String? = nil) {
        self.category = category
        self.slotCount = slotCount
        self.defaultStyleId = defaultStyleId
    }
}

public struct TemplateSlot: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let label: String
    public let kind: TemplateSlotKind
    public let trackIndex: Int
    public let startTimeSec: Double
    public let minDurationSec: Double
    public let maxDurationSec: Double?
    public let fitPolicy: SlotFitPolicy
    public let defaultText: String?
    public let maxCharacters: Int?

    public init(
        id: String,
        label: String,
        kind: TemplateSlotKind,
        trackIndex: Int,
        startTimeSec: Double,
        minDurationSec: Double,
        maxDurationSec: Double? = nil,
        fitPolicy: SlotFitPolicy,
        defaultText: String? = nil,
        maxCharacters: Int? = nil
    ) {
        self.id = id
        self.label = label
        self.kind = kind
        self.trackIndex = trackIndex
        self.startTimeSec = startTimeSec
        self.minDurationSec = minDurationSec
        self.maxDurationSec = maxDurationSec
        self.fitPolicy = fitPolicy
        self.defaultText = defaultText
        self.maxCharacters = maxCharacters
    }
}

public struct TemplateTrackItem: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let assetId: String
    public let trackIndex: Int
    public let startTimeSec: Double
    public let durationSec: Double
    public let parameters: [String: Double]

    public init(
        id: String,
        assetId: String,
        trackIndex: Int,
        startTimeSec: Double,
        durationSec: Double,
        parameters: [String: Double] = [:]
    ) {
        self.id = id
        self.assetId = assetId
        self.trackIndex = trackIndex
        self.startTimeSec = startTimeSec
        self.durationSec = durationSec
        self.parameters = parameters
    }
}

public struct TemplateDescriptor: Codable, Sendable, Identifiable, Equatable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let id: String
    public let name: String
    public let category: TemplateCategory
    public let aspectRatio: String
    public let frameRate: Double
    public let defaultDurationSec: Double
    public let defaultStyleId: String?
    public let slots: [TemplateSlot]
    public let fixedTrackItems: [TemplateTrackItem]
    public let requiredAssetIds: [String]

    public init(
        schemaVersion: Int = TemplateDescriptor.currentSchemaVersion,
        id: String,
        name: String,
        category: TemplateCategory,
        aspectRatio: String,
        frameRate: Double,
        defaultDurationSec: Double,
        defaultStyleId: String? = nil,
        slots: [TemplateSlot],
        fixedTrackItems: [TemplateTrackItem] = [],
        requiredAssetIds: [String] = []
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.category = category
        self.aspectRatio = aspectRatio
        self.frameRate = frameRate
        self.defaultDurationSec = defaultDurationSec
        self.defaultStyleId = defaultStyleId
        self.slots = slots
        self.fixedTrackItems = fixedTrackItems
        self.requiredAssetIds = requiredAssetIds
    }

    public func validate() throws {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw TemplateValidationError.unsupportedSchemaVersion(schemaVersion)
        }
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TemplateValidationError.missingRequiredField("template id/name")
        }
        guard frameRate > 0, defaultDurationSec > 0 else {
            throw TemplateValidationError.invalidTiming("frameRate and defaultDurationSec must be positive")
        }

        var slotIDs = Set<String>()
        for slot in slots {
            let sid = slot.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sid.isEmpty else {
                throw TemplateValidationError.missingRequiredField("slot.id")
            }
            guard slotIDs.insert(sid).inserted else {
                throw TemplateValidationError.duplicateSlotID(sid)
            }
            guard slot.startTimeSec >= 0, slot.minDurationSec > 0 else {
                throw TemplateValidationError.invalidTiming("slot '\(sid)' timing out of range")
            }
            if let maxDur = slot.maxDurationSec, maxDur < slot.minDurationSec {
                throw TemplateValidationError.invalidTiming("slot '\(sid)' maxDurationSec < minDurationSec")
            }
        }

        var itemIDs = Set<String>()
        for item in fixedTrackItems {
            let iid = item.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !iid.isEmpty, !item.assetId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw TemplateValidationError.missingRequiredField("fixedTrackItem id/assetId")
            }
            guard itemIDs.insert(iid).inserted else {
                throw TemplateValidationError.duplicateTrackItemID(iid)
            }
            guard item.startTimeSec >= 0, item.durationSec > 0 else {
                throw TemplateValidationError.invalidTiming("fixedTrackItem '\(iid)' timing out of range")
            }
        }
    }
}

public enum TemplateValidationError: LocalizedError, Equatable, Sendable {
    case unsupportedSchemaVersion(Int)
    case missingRequiredField(String)
    case duplicateSlotID(String)
    case duplicateTrackItemID(String)
    case invalidTiming(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let v):
            return "Unsupported TemplateDescriptor schemaVersion: \(v)."
        case .missingRequiredField(let f):
            return "Missing required TemplateDescriptor field: \(f)."
        case .duplicateSlotID(let id):
            return "Duplicate TemplateSlot id '\(id)'."
        case .duplicateTrackItemID(let id):
            return "Duplicate TemplateTrackItem id '\(id)'."
        case .invalidTiming(let msg):
            return "Invalid TemplateDescriptor timing: \(msg)."
        }
    }
}
