import CoreImage
import Foundation
import Metal

/// HDR-safe Rec.709 color profiler and 17x17x17 3D `.cube` LUT generator compatible with `CubeLUT`.
enum LUTApproximator: Sendable {
    struct SampleStats: Sendable, Equatable {
        let meanR: Double
        let meanG: Double
        let meanB: Double
        let contrast: Double
        let saturation: Double
        let exposureEV: Double
        let kelvinShift: Double
    }

    struct Result: Sendable, Equatable {
        let cubeText: String
        let colorProfile: ColorProfile
        let stats: SampleStats
    }

    private static let rec709 = CGColorSpace(name: CGColorSpace.itur_709)!

    private static let rec709Context: CIContext = {
        let opts: [CIContextOption: Any] = [
            .workingColorSpace: rec709,
            .outputColorSpace: rec709,
            .cacheIntermediates: false,
        ]
        if let dev = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: dev, options: opts)
        }
        return CIContext(options: opts)
    }()

    static func approximate(
        from images: [CIImage],
        title: String = "Hybrid Extracted Look",
        aspectRatio: String,
        faceFramingRatio: Double,
        lutAssetId: String? = nil
    ) -> Result {
        let stats = analyzeColorStats(from: images)
        let cubeText = generateCubeText(stats: stats, title: title)
        let color = ColorProfile(
            lutAssetId: lutAssetId,
            exposureOffsetEV: round2(stats.exposureEV),
            contrast: round2(stats.contrast),
            saturation: round2(stats.saturation),
            temperatureKelvinShift: round2(stats.kelvinShift),
            targetAspectRatio: aspectRatio,
            faceFramingRatio: round2(faceFramingRatio)
        )
        return Result(cubeText: cubeText, colorProfile: color, stats: stats)
    }

    private static func analyzeColorStats(from images: [CIImage]) -> SampleStats {
        guard !images.isEmpty else {
            return SampleStats(meanR: 0.5, meanG: 0.5, meanB: 0.5, contrast: 1.0, saturation: 1.0, exposureEV: 0.0, kelvinShift: 0.0)
        }

        let sampleW = 96
        let sampleH = 54
        var buffer = [UInt8](repeating: 0, count: sampleW * sampleH * 4)

        var sumR = 0.0, sumG = 0.0, sumB = 0.0
        var sumLuma = 0.0, sumLumaSq = 0.0, sumSat = 0.0
        var totalPixels = 0

        for image in images {
            autoreleasepool {
                let ext = image.extent
                guard ext.width > 1, ext.height > 1 else { return }
                let sx = CGFloat(sampleW) / ext.width
                let sy = CGFloat(sampleH) / ext.height
                let scaled = image
                    .transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))
                    .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                let bounds = CGRect(x: 0, y: 0, width: sampleW, height: sampleH)
                buffer.withUnsafeMutableBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    rec709Context.render(
                        scaled,
                        toBitmap: base,
                        rowBytes: sampleW * 4,
                        bounds: bounds,
                        format: .RGBA8,
                        colorSpace: rec709
                    )
                }

                let pxCount = sampleW * sampleH
                for i in 0..<pxCount {
                    let o = i * 4
                    let r = Double(buffer[o]) / 255.0
                    let g = Double(buffer[o + 1]) / 255.0
                    let b = Double(buffer[o + 2]) / 255.0
                    let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    let mx = max(r, max(g, b))
                    let mn = min(r, min(g, b))
                    let sat = mx > 1e-4 ? (mx - mn) / mx : 0.0

                    sumR += r
                    sumG += g
                    sumB += b
                    sumLuma += luma
                    sumLumaSq += luma * luma
                    sumSat += sat
                }
                totalPixels += pxCount
            }
        }

        guard totalPixels > 0 else {
            return SampleStats(meanR: 0.5, meanG: 0.5, meanB: 0.5, contrast: 1.0, saturation: 1.0, exposureEV: 0.0, kelvinShift: 0.0)
        }

        let n = Double(totalPixels)
        let meanR = sumR / n
        let meanG = sumG / n
        let meanB = sumB / n
        let meanLuma = sumLuma / n
        let variance = max(0.0, (sumLumaSq / n) - (meanLuma * meanLuma))
        let stdLuma = sqrt(variance)
        let meanSat = sumSat / n

        let exposureEV = min(0.6, max(-0.6, (meanLuma - 0.48) * 1.4))
        let contrast = min(1.25, max(0.85, stdLuma / 0.22))
        let saturation = min(1.30, max(0.75, meanSat / 0.30))
        let kelvinShift = min(800.0, max(-800.0, (meanR - meanB) * 2200.0))

        return SampleStats(
            meanR: meanR,
            meanG: meanG,
            meanB: meanB,
            contrast: contrast,
            saturation: saturation,
            exposureEV: exposureEV,
            kelvinShift: kelvinShift
        )
    }

    static func generateCubeText(stats: SampleStats, title: String = "Hybrid Extracted Look", dimension: Int = 17) -> String {
        var lines: [String] = []
        lines.reserveCapacity(dimension * dimension * dimension + 5)
        let safeTitle = title.replacingOccurrences(of: "\"", with: "")
        lines.append("TITLE \"\(safeTitle)\"")
        lines.append("LUT_3D_SIZE \(dimension)")
        lines.append("DOMAIN_MIN 0.0 0.0 0.0")
        lines.append("DOMAIN_MAX 1.0 1.0 1.0")

        let expGain = pow(2.0, stats.exposureEV * 0.45)
        let warmBias = max(-0.08, min(0.08, stats.kelvinShift / 10_000.0))
        let denom = Double(max(1, dimension - 1))

        func shoulder(_ x: Double) -> Double {
            let clamped = max(0.0, x)
            if clamped <= 0.85 { return clamped }
            return min(1.0, 0.85 + 0.15 * tanh((clamped - 0.85) / 0.15))
        }

        // CubeLUT order: blue slowest, green middle, red fastest
        for bi in 0..<dimension {
            let b0 = Double(bi) / denom
            for gi in 0..<dimension {
                let g0 = Double(gi) / denom
                for ri in 0..<dimension {
                    let r0 = Double(ri) / denom

                    var r = (r0 - 0.5) * stats.contrast + 0.5
                    var g = (g0 - 0.5) * stats.contrast + 0.5
                    var b = (b0 - 0.5) * stats.contrast + 0.5

                    r *= expGain
                    g *= expGain
                    b *= expGain

                    let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    r = luma + (r - luma) * stats.saturation + warmBias
                    g = luma + (g - luma) * stats.saturation
                    b = luma + (b - luma) * stats.saturation - warmBias

                    r = max(0.0, min(1.0, shoulder(r)))
                    g = max(0.0, min(1.0, shoulder(g)))
                    b = max(0.0, min(1.0, shoulder(b)))

                    lines.append(String(format: "%.5f %.5f %.5f", r, g, b))
                }
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private static func round2(_ v: Double) -> Double {
        (v * 100.0).rounded() / 100.0
    }
}
