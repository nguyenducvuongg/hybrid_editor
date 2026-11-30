import Foundation

/// 5-axis normalized intensity multipliers (`0.0 ... 1.0`) controlling controlled Style Clone.
struct StyleCloneIntensity: Codable, Sendable, Equatable {
    var pacing: Double
    var color: Double
    var captions: Double
    var audio: Double
    var broll: Double

    init(
        pacing: Double = 1.0,
        color: Double = 1.0,
        captions: Double = 1.0,
        audio: Double = 1.0,
        broll: Double = 1.0
    ) {
        self.pacing = min(1.0, max(0.0, pacing))
        self.color = min(1.0, max(0.0, color))
        self.captions = min(1.0, max(0.0, captions))
        self.audio = min(1.0, max(0.0, audio))
        self.broll = min(1.0, max(0.0, broll))
    }

    static func uniform(_ value: Double) -> StyleCloneIntensity {
        StyleCloneIntensity(pacing: value, color: value, captions: value, audio: value, broll: value)
    }
}

enum StyleDiffRegionKind: String, Codable, Sendable, CaseIterable {
    case pacingCut
    case brollInsert
    case colorGrade
    case captionStyle
    case audioDuck

    var displayLabel: String {
        switch self {
        case .pacingCut: return "Pacing"
        case .brollInsert: return "B-Roll"
        case .colorGrade: return "Color"
        case .captionStyle: return "Captions"
        case .audioDuck: return "Audio"
        }
    }
}

struct StyleDiffRegion: Codable, Sendable, Identifiable, Equatable {
    let id: String
    let kind: StyleDiffRegionKind
    let trackLabel: String
    let startSec: Double
    let endSec: Double
    let summary: String
    let targetClipId: UUID?
    var approved: Bool
    var parameters: [String: Double]
    var metadata: [String: String]

    init(
        id: String,
        kind: StyleDiffRegionKind,
        trackLabel: String,
        startSec: Double,
        endSec: Double,
        summary: String,
        targetClipId: UUID? = nil,
        approved: Bool = true,
        parameters: [String: Double] = [:],
        metadata: [String: String] = [:]
    ) {
        self.id = id
        self.kind = kind
        self.trackLabel = trackLabel
        self.startSec = startSec
        self.endSec = endSec
        self.summary = summary
        self.targetClipId = targetClipId
        self.approved = approved
        self.parameters = parameters
        self.metadata = metadata
    }
}

struct StyleCloneSummaryMetrics: Codable, Sendable, Equatable {
    var proposedCuts: Int
    var proposedBRollCount: Int
    var effectiveLookIntensity: Double
    var effectiveDuckDB: Double
    var effectiveCaptionPositionY: Double
    var effectiveCaptionSize: Double
    var punchInScale: Double
}

struct StyleClonePlan: Codable, Sendable, Identifiable, Equatable {
    let id: String
    let styleAssetId: String
    let styleName: String
    let baseRevision: UInt64
    let intensity: StyleCloneIntensity
    let lockedClipIds: [UUID]
    var regions: [StyleDiffRegion]
    let summaryMetrics: StyleCloneSummaryMetrics
    let createdAt: Date

    init(
        id: String = "plan-" + UUID().uuidString.prefix(8).lowercased(),
        styleAssetId: String,
        styleName: String,
        baseRevision: UInt64,
        intensity: StyleCloneIntensity,
        lockedClipIds: [UUID],
        regions: [StyleDiffRegion],
        summaryMetrics: StyleCloneSummaryMetrics,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.styleAssetId = styleAssetId
        self.styleName = styleName
        self.baseRevision = baseRevision
        self.intensity = intensity
        self.lockedClipIds = lockedClipIds
        self.regions = regions
        self.summaryMetrics = summaryMetrics
        self.createdAt = createdAt
    }
}

/// Thread-safe cache storing generated dry-run plans so `apply_style_clone` can reference `plan_id`.
final class StyleClonePlanStore: @unchecked Sendable {
    static let shared = StyleClonePlanStore()
    private let lock = NSLock()
    private var plans: [String: StyleClonePlan] = [:]
    private var order: [String] = []

    func store(_ plan: StyleClonePlan) {
        lock.lock()
        defer { lock.unlock() }
        plans[plan.id] = plan
        order.removeAll { $0 == plan.id }
        order.append(plan.id)
        if order.count > 24 {
            let evicted = order.removeFirst()
            plans.removeValue(forKey: evicted)
        }
    }

    func fetch(id: String) -> StyleClonePlan? {
        lock.lock()
        defer { lock.unlock() }
        return plans[id]
    }
}
