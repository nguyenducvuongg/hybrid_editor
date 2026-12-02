import CoreImage
import CoreVideo
import Foundation
import Metal
import os
import simd

private struct TransitionUniforms {
    var progress: Float
    var intensity: Float
    var kind: UInt32
    var flags: UInt32
    var outRect: SIMD4<Float>
    var in0Rect: SIMD4<Float>
    var in1Rect: SIMD4<Float>
    var fullRect: SIMD4<Float>
}

private struct FilterUniforms {
    var intensity: Float
    var param1: Float
    var outRect: SIMD4<Float>
    var inRect: SIMD4<Float>
    var fullRect: SIMD4<Float>
}

/// Thread-safe Apple Silicon Metal shader cache + 4K60 benchmark helper (`CP-3.2`).
enum MetalEffectsEngine {
    private struct CacheState {
        var initialized = false
        var device: MTLDevice?
        var pipelines: [String: MTLComputePipelineState] = [:]
    }

    private static let lock = OSAllocatedUnfairLock(initialState: CacheState())

    static func pipeline(named functionName: String) -> MTLComputePipelineState? {
        lock.withLock { state in
            if !state.initialized {
                state.initialized = true
                state.device = MTLCreateSystemDefaultDevice()
            }
            if let cached = state.pipelines[functionName] {
                return cached
            }
            guard let dev = state.device,
                  let lib = dev.makeDefaultLibrary(),
                  let fn = lib.makeFunction(name: functionName),
                  let pso = try? dev.makeComputePipelineState(function: fn) else {
                return nil
            }
            state.pipelines[functionName] = pso
            return pso
        }
    }

    static func metalFunctionName(for kind: TransitionKind) -> String {
        switch kind {
        case .dissolve: return "transition_cross_dissolve"
        case .exposureFlash: return "transition_exposure_flash"
        case .whipPan: return "transition_whip_pan"
        case .zoomBlur: return "transition_zoom_blur"
        case .slidePush: return "transition_slide_push"
        case .dipToBlack, .wipe: return "transition_cross_dissolve"
        }
    }

    /// Measures warm GPU transition frame latency at 4K (`3840x2160`) through `TimelineCompositor.context`.
    static func benchmark4KTransition(
        kind: TransitionKind,
        progress: Double = 0.5,
        iterations: Int = 10
    ) -> (avgMs: Double, usedMetal: Bool) {
        let size = CGSize(width: 3840, height: 2160)
        let extent = CGRect(origin: .zero, size: size)
        let fnName = metalFunctionName(for: kind)
        let hasPSO = pipeline(named: fnName) != nil

        var pb: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:],
        ]
        CVPixelBufferCreate(
            kCFAllocatorDefault,
            3840,
            2160,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pb
        )
        guard let outputPB = pb else { return (999.0, false) }

        let a = CIImage(color: CIColor(red: 0.14, green: 0.34, blue: 0.85, alpha: 1.0)).cropped(to: extent)
        let b = CIImage(color: CIColor(red: 0.88, green: 0.32, blue: 0.18, alpha: 1.0)).cropped(to: extent)
        let composited = MetalTransitionProcessor.apply(kind: kind, progress: progress, outgoing: a, incoming: b, extent: extent)

        // Warmup pipeline compilation & Metal texture allocation before timing.
        TimelineCompositor.context.render(composited, to: outputPB, bounds: extent, colorSpace: nil)

        let count = max(1, iterations)
        let t0 = CFAbsoluteTimeGetCurrent()
        for _ in 0..<count {
            TimelineCompositor.context.render(composited, to: outputPB, bounds: extent, colorSpace: nil)
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0 / Double(count)
        return (elapsedMs, hasPSO)
    }
}

private func rectVec(_ r: CGRect) -> SIMD4<Float> {
    SIMD4<Float>(Float(r.origin.x), Float(r.origin.y), Float(r.width), Float(r.height))
}

private func paddedToExtent(_ img: CIImage, extent: CGRect) -> CIImage {
    if img.extent == extent { return img }
    let bg = CIImage(color: .clear).cropped(to: extent)
    return img.cropped(to: extent).composited(over: bg).cropped(to: extent)
}

/// Zero-copy 1-pass `CIImageProcessorKernel` driving all 5 compute transitions in `Transitions.metal` (`I3`).
final class MetalTransitionProcessor: CIImageProcessorKernel {
    override class var synchronizeInputs: Bool { false }

    override class func roi(forInput inputIndex: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        let fn = (arguments?["fn"] as? String) ?? "transition_cross_dissolve"
        if fn == "transition_cross_dissolve" || fn == "transition_exposure_flash" {
            return outputRect
        }
        if let extentVec = arguments?["extent"] as? CIVector {
            return extentVec.cgRectValue
        }
        return outputRect
    }

    override class func process(
        with inputs: [any CIImageProcessorInput]?,
        arguments: [String: Any]?,
        output: any CIImageProcessorOutput
    ) throws {
        guard let inputs, inputs.count >= 2,
              let fnName = arguments?["fn"] as? String,
              let cmdBuf = output.metalCommandBuffer,
              let in0Tex = inputs[0].metalTexture,
              let in1Tex = inputs[1].metalTexture,
              let outTex = output.metalTexture,
              let pso = MetalEffectsEngine.pipeline(named: fnName),
              let encoder = cmdBuf.makeComputeCommandEncoder() else {
            return
        }

        let fullRect = (arguments?["extent"] as? CIVector)?.cgRectValue ?? output.region
        var uniforms = TransitionUniforms(
            progress: Float((arguments?["progress"] as? Double) ?? 0.5),
            intensity: Float((arguments?["intensity"] as? Double) ?? 1.0),
            kind: 0,
            flags: 0,
            outRect: rectVec(output.region),
            in0Rect: rectVec(inputs[0].region),
            in1Rect: rectVec(inputs[1].region),
            fullRect: rectVec(fullRect)
        )

        encoder.setComputePipelineState(pso)
        encoder.setTexture(in0Tex, index: 0)
        encoder.setTexture(in1Tex, index: 1)
        encoder.setTexture(outTex, index: 2)
        encoder.setBytes(&uniforms, length: MemoryLayout<TransitionUniforms>.stride, index: 0)

        let w = outTex.width
        let h = outTex.height
        let tgW = max(1, min(16, pso.threadExecutionWidth))
        let tgH = max(1, min(16, pso.maxTotalThreadsPerThreadgroup / tgW))
        let groups = MTLSize(width: (w + tgW - 1) / tgW, height: (h + tgH - 1) / tgH, depth: 1)
        encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: MTLSize(width: tgW, height: tgH, depth: 1))
        encoder.endEncoding()
    }

    static func apply(
        kind: TransitionKind,
        progress: Double,
        outgoing: CIImage,
        incoming: CIImage,
        extent: CGRect,
        intensity: Double = 1.0
    ) -> CIImage {
        let clampedP = min(1.0, max(0.0, progress))
        let a = paddedToExtent(outgoing, extent: extent)
        let b = paddedToExtent(incoming, extent: extent)
        let fn = MetalEffectsEngine.metalFunctionName(for: kind)

        if MetalEffectsEngine.pipeline(named: fn) != nil,
           let result = try? apply(
               withExtent: extent,
               inputs: [a, b],
               arguments: [
                   "fn": fn,
                   "progress": clampedP,
                   "intensity": intensity,
                   "extent": CIVector(cgRect: extent),
               ]
           ) {
            return result
        }

        // Core Image fallback when running without a Metal device.
        let eased = clampedP * clampedP * (3.0 - 2.0 * clampedP)
        let fadeIn = b.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: eased)])
        return fadeIn.composited(over: a).cropped(to: extent)
    }
}

/// Zero-copy 1-pass `CIImageProcessorKernel` driving compute filters in `Filters.metal` (`I3`).
final class MetalFilterProcessor: CIImageProcessorKernel {
    override class var synchronizeInputs: Bool { false }

    override class func roi(forInput inputIndex: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        if let extentVec = arguments?["extent"] as? CIVector {
            return extentVec.cgRectValue
        }
        return outputRect
    }

    override class func process(
        with inputs: [any CIImageProcessorInput]?,
        arguments: [String: Any]?,
        output: any CIImageProcessorOutput
    ) throws {
        guard let inputs, let in0 = inputs.first,
              let fnName = arguments?["fn"] as? String,
              let cmdBuf = output.metalCommandBuffer,
              let inTex = in0.metalTexture,
              let outTex = output.metalTexture,
              let pso = MetalEffectsEngine.pipeline(named: fnName),
              let encoder = cmdBuf.makeComputeCommandEncoder() else {
            return
        }

        let fullRect = (arguments?["extent"] as? CIVector)?.cgRectValue ?? output.region
        var uniforms = FilterUniforms(
            intensity: Float((arguments?["intensity"] as? Double) ?? 0.65),
            param1: Float((arguments?["param1"] as? Double) ?? 0.0),
            outRect: rectVec(output.region),
            inRect: rectVec(in0.region),
            fullRect: rectVec(fullRect)
        )

        encoder.setComputePipelineState(pso)
        encoder.setTexture(inTex, index: 0)
        encoder.setTexture(outTex, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<FilterUniforms>.stride, index: 0)

        let w = outTex.width
        let h = outTex.height
        let tgW = max(1, min(16, pso.threadExecutionWidth))
        let tgH = max(1, min(16, pso.maxTotalThreadsPerThreadgroup / tgW))
        let groups = MTLSize(width: (w + tgW - 1) / tgW, height: (h + tgH - 1) / tgH, depth: 1)
        encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: MTLSize(width: tgW, height: tgH, depth: 1))
        encoder.endEncoding()
    }

    static func apply(filter: ClipFilter, to image: CIImage, extent: CGRect) -> CIImage {
        let padded = paddedToExtent(image, extent: extent)
        if MetalEffectsEngine.pipeline(named: filter.metalFunctionName) != nil,
           let result = try? apply(
               withExtent: extent,
               inputs: [padded],
               arguments: [
                   "fn": filter.metalFunctionName,
                   "intensity": filter.intensity,
                   "extent": CIVector(cgRect: extent),
               ]
           ) {
            return result
        }
        return padded
    }
}
