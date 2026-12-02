import AVFoundation
import CoreGraphics
import Foundation

/// Configuration for automatic speaker punch-in zoom on talking-head cuts (`CP-3.1`).
struct PunchInConfig: Sendable {
    var zoomScale: Double = 1.12
    var minClipDurationSec: Double = 1.2
    var alternate: Bool = true
    var smoothRampSec: Double = 0.18
    var faceDetector: (@Sendable (CGImage) -> CGPoint?)? = nil

    var clampedScale: Double { min(1.15, max(1.08, zoomScale)) }
}

/// Summary returned after applying Auto Punch-In Zoom.
struct PunchInResult: Sendable {
    let appliedClipIDs: [UUID]
    let skippedLockedCount: Int
    let faceCenters: [UUID: CGPoint]
}

/// Applies non-destructive Apple Vision face-centered `ZoomMove` punch-ins across A-roll clips (`CP-3.1`).
enum AutoPunchInEngine {
    /// Detects speaker face centers off `@MainActor` and applies `ZoomMove` inside 1 atomic Undo step.
    @MainActor
    static func apply(
        to model: EditorModel,
        clipIDs: [UUID]? = nil,
        config: PunchInConfig = PunchInConfig()
    ) async -> PunchInResult {
        let project = model.project
        guard let v1 = project.videoTracks.first else {
            return PunchInResult(appliedClipIDs: [], skippedLockedCount: 0, faceCenters: [:])
        }

        let targetFilter = clipIDs.map(Set.init)
        let candidates = project.clips
            .filter { clip in
                guard clip.kind == .video, clip.duration >= config.minClipDurationSec else { return false }
                if let filter = targetFilter {
                    return filter.contains(clip.id)
                }
                return clip.trackID == v1.id
            }
            .sorted { $0.start < $1.start }

        var skippedLocked = 0
        var workItems: [(clipID: UUID, duration: Double, assetURL: URL?, sourceMid: Double, slot: Int)] = []

        for (slot, clip) in candidates.enumerated() {
            if project.isClipLocked(clip) {
                skippedLocked += 1
                continue
            }
            if config.alternate, clipIDs == nil, candidates.count >= 2, slot % 2 == 1 {
                continue
            }
            let assetURL = clip.assetID.flatMap { project.asset($0)?.url }
            let midSource = clip.sourceStart + clip.sourceLength * 0.5
            workItems.append((clip.id, clip.duration, assetURL, midSource, slot))
        }

        guard !workItems.isEmpty else {
            return PunchInResult(appliedClipIDs: [], skippedLockedCount: skippedLocked, faceCenters: [:])
        }

        let detectFn: @Sendable (CGImage) -> CGPoint? = config.faceDetector ?? { img in
            AutoReframeEngine.detectFaceCenter(in: img)
        }
        let defaultCenter = CGPoint(x: 0.5, y: 0.42)

        let detectedCenters: [UUID: CGPoint] = await Task.detached(priority: .userInitiated) {
            var centers: [UUID: CGPoint] = [:]
            for item in workItems {
                guard let url = item.assetURL,
                      FileManager.default.fileExists(atPath: url.path) else {
                    centers[item.clipID] = defaultCenter
                    continue
                }
                let asset = AVURLAsset(url: url)
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 640, height: 640)
                generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
                generator.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)
                let t = CMTime(seconds: max(0, item.sourceMid), preferredTimescale: 600)
                if let cg = try? await generator.image(at: t).image,
                   let face = detectFn(cg) {
                    centers[item.clipID] = face
                } else {
                    centers[item.clipID] = defaultCenter
                }
            }
            return centers
        }.value

        let scale = config.clampedScale
        var appliedIDs: [UUID] = []

        model.mutate { proj in
            for item in workItems {
                guard let i = proj.index(of: item.clipID),
                      !proj.isClipLocked(proj.clips[i]) else { continue }
                let center = detectedCenters[item.clipID] ?? defaultCenter
                // `ClipTransform`: positive x moves picture right, positive y moves picture down in UI fraction.
                let offsetX = (0.5 - center.x) * (scale - 1.0)
                let offsetY = (0.5 - center.y) * (scale - 1.0)
                let rampEnd = min(max(0.08, config.smoothRampSec), proj.clips[i].duration * 0.25)
                let len = proj.clips[i].duration
                let zoom = ZoomMove(mode: .zoomIn, p1: 0, p2: rampEnd, p3: len, p4: len, smooth: true)
                var tf = ClipTransform(scale: scale, x: offsetX, y: offsetY, zoom: zoom)
                let bounded = tf.zoomedOffset
                tf.x = bounded.x
                tf.y = bounded.y
                proj.clips[i].transform = tf
                appliedIDs.append(item.clipID)
            }
        }

        return PunchInResult(appliedClipIDs: appliedIDs, skippedLockedCount: skippedLocked, faceCenters: detectedCenters)
    }
}
