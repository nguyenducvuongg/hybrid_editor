import AppKit
import QuartzCore

/// Hardware-composited CoreAnimation overlay drawing `StyleClonePlan` diff regions
/// directly over `TimelineCanvas` at ProMotion frame rates without altering underlying clip pixels (`I3`).
final class StyleDiffOverlayLayer: CALayer {
    var plan: StyleClonePlan?
    var project = Project()
    var layout = TimelineLayout(project: Project(), rowHeight: 62)
    var pps: CGFloat = 10
    var scrollX: CGFloat = 0
    var scrollY: CGFloat = 0

    override init() {
        super.init()
        needsDisplayOnBoundsChange = true
        isOpaque = false
    }

    override init(layer: Any) {
        super.init(layer: layer)
        if let other = layer as? StyleDiffOverlayLayer {
            self.plan = other.plan
            self.project = other.project
            self.layout = other.layout
            self.pps = other.pps
            self.scrollX = other.scrollX
            self.scrollY = other.scrollY
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func x(_ time: Double) -> CGFloat {
        CGFloat(time) * pps - scrollX
    }

    override func draw(in ctx: CGContext) {
        guard let plan, !plan.regions.isEmpty else { return }
        let ruler = TimelineLayout.ruler

        for region in plan.regions {
            guard let band = bandRect(for: region, ruler: ruler) else { continue }
            guard band.maxX > -4, band.minX < bounds.width + 4 else { continue }

            let baseColor = color(for: region.kind)
            let alphaScale: CGFloat = region.approved ? 1.0 : 0.25

            switch region.kind {
            case .pacingCut:
                let cutX = x(region.startSec)
                ctx.saveGState()
                ctx.setFillColor(baseColor.withAlphaComponent(0.10 * alphaScale).cgColor)
                ctx.fill(band)
                ctx.setFillColor(baseColor.withAlphaComponent(0.90 * alphaScale).cgColor)
                ctx.fill(CGRect(x: cutX - 1, y: band.minY + 1, width: 2, height: max(4, band.height - 2)))
                let diamond = CGMutablePath()
                let cy = band.minY + 5
                diamond.move(to: CGPoint(x: cutX, y: cy - 4))
                diamond.addLine(to: CGPoint(x: cutX + 4, y: cy))
                diamond.addLine(to: CGPoint(x: cutX, y: cy + 4))
                diamond.addLine(to: CGPoint(x: cutX - 4, y: cy))
                diamond.closeSubpath()
                ctx.addPath(diamond)
                ctx.fillPath()
                ctx.restoreGState()

            case .brollInsert:
                let pillRect = band.insetBy(dx: 0, dy: 3)
                guard pillRect.width >= 2, pillRect.height >= 4 else { continue }
                let path = CGPath(roundedRect: pillRect, cornerWidth: 5, cornerHeight: 5, transform: nil)
                ctx.saveGState()
                ctx.addPath(path)
                ctx.setFillColor(baseColor.withAlphaComponent(0.22 * alphaScale).cgColor)
                ctx.fillPath()
                ctx.addPath(path)
                ctx.setStrokeColor(baseColor.withAlphaComponent(0.85 * alphaScale).cgColor)
                ctx.setLineWidth(1.25)
                ctx.setLineDash(phase: 0, lengths: [4, 3])
                ctx.strokePath()
                ctx.restoreGState()

            case .colorGrade:
                let bar = CGRect(x: band.minX, y: band.minY + 2, width: band.width, height: 3.5)
                ctx.setFillColor(baseColor.withAlphaComponent(0.85 * alphaScale).cgColor)
                ctx.fill(bar)

            case .captionStyle:
                let box = band.insetBy(dx: 0, dy: 2)
                ctx.setFillColor(baseColor.withAlphaComponent(0.24 * alphaScale).cgColor)
                ctx.fill(box)
                ctx.setFillColor(baseColor.withAlphaComponent(0.85 * alphaScale).cgColor)
                ctx.fill(CGRect(x: box.minX, y: box.minY, width: box.width, height: 2))

            case .audioDuck:
                let box = band.insetBy(dx: 0, dy: 4)
                ctx.setFillColor(baseColor.withAlphaComponent(0.18 * alphaScale).cgColor)
                ctx.fill(box)
                ctx.setStrokeColor(baseColor.withAlphaComponent(0.75 * alphaScale).cgColor)
                ctx.setLineWidth(1)
                ctx.stroke(box)
            }
        }
    }

    private func bandRect(for region: StyleDiffRegion, ruler: CGFloat) -> CGRect? {
        let rx0 = x(region.startSec)
        let rx1 = x(max(region.endSec, region.startSec + 0.08))
        let w = max(4, rx1 - rx0)

        if region.kind == .captionStyle {
            let cy = layout.captionY ?? max(0, layout.videoZoneY)
            return CGRect(x: rx0, y: ruler + cy - scrollY, width: w, height: TimelineLayout.captionRow)
        }

        if let clipId = region.targetClipId, let clip = project.clip(clipId), let band = layout.band(for: clip.trackID) {
            return CGRect(x: rx0, y: ruler + band.y - scrollY, width: w, height: band.height)
        }

        let upper = region.trackLabel.uppercased()
        if upper.hasPrefix("V"), let idx = Int(upper.dropFirst()), idx >= 1 {
            if idx <= project.videoTracks.count, let band = layout.band(for: project.videoTracks[idx - 1].id) {
                return CGRect(x: rx0, y: ruler + band.y - scrollY, width: w, height: band.height)
            }
            if let band = layout.band(for: TrackToken.newVideo) {
                return CGRect(x: rx0, y: ruler + band.y - scrollY, width: w, height: band.height)
            }
        }
        if upper.hasPrefix("A"), let idx = Int(upper.dropFirst()), idx >= 1 {
            if idx <= project.audioTracks.count, let band = layout.band(for: project.audioTracks[idx - 1].id) {
                return CGRect(x: rx0, y: ruler + band.y - scrollY, width: w, height: band.height)
            }
            if let band = layout.band(for: TrackToken.newAudio) {
                return CGRect(x: rx0, y: ruler + band.y - scrollY, width: w, height: band.height)
            }
        }
        return nil
    }

    private func color(for kind: StyleDiffRegionKind) -> NSColor {
        switch kind {
        case .pacingCut: return NSColor(hex: 0xF59E0B)
        case .brollInsert: return NSColor(hex: 0x10B981)
        case .colorGrade: return NSColor(hex: 0xA855F7)
        case .captionStyle: return NSColor(hex: 0x06B6D4)
        case .audioDuck: return NSColor(hex: 0x3B82F6)
        }
    }
}

/// Non-interactive layer-backed NSView hosting `StyleDiffOverlayLayer` below the playhead view.
final class StyleDiffOverlayView: NSView {
    let diffLayer = StyleDiffOverlayLayer()

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        diffLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        layer?.addSublayer(diffLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        diffLayer.frame = bounds
        CATransaction.commit()
    }

    func update(plan: StyleClonePlan?, project: Project, layout: TimelineLayout, pps: CGFloat, scrollX: CGFloat, scrollY: CGFloat) {
        diffLayer.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        diffLayer.plan = plan
        diffLayer.project = project
        diffLayer.layout = layout
        diffLayer.pps = pps
        diffLayer.scrollX = scrollX
        diffLayer.scrollY = scrollY
        diffLayer.isHidden = (plan == nil || plan?.regions.isEmpty == true)
        diffLayer.setNeedsDisplay()
    }
}
