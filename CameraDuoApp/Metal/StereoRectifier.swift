import CoreVideo
import Foundation
import Metal
import CameraDuoCore

/// Metal GPU stereo optical rectifier and live preview compositor.
public final class StereoRectifier {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let rectifyPipeline: MTLComputePipelineState
    private let previewPipeline: MTLComputePipelineState
    private var textureCache: CVMetalTextureCache?

    public init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let rectifyFn = library.makeFunction(name: "rectifyRightEye"),
              let previewFn = library.makeFunction(name: "composeStereoPreview"),
              let rectifyPipeline = try? device.makeComputePipelineState(function: rectifyFn),
              let previewPipeline = try? device.makeComputePipelineState(function: previewFn)
        else {
            return nil
        }

        self.device = device
        self.commandQueue = queue
        self.rectifyPipeline = rectifyPipeline
        self.previewPipeline = previewPipeline

        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        self.textureCache = cache
    }

    /// Rectifies an Ultra-Wide BGRA pixel buffer into a destination BGRA pixel buffer aligned to the Wide camera.
    public func rectifyRightEye(
        ultraWideBuffer: CVPixelBuffer,
        destinationBuffer: CVPixelBuffer,
        calibration: StereoCalibrationProfile
    ) -> Bool {
        guard let srcTexture = makeTexture(from: ultraWideBuffer, pixelFormat: .bgra8Unorm),
              let dstTexture = makeTexture(from: destinationBuffer, pixelFormat: .bgra8Unorm),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder()
        else {
            return false
        }

        var uniforms = calibration.makeShaderUniforms()
        encoder.setComputePipelineState(rectifyPipeline)
        encoder.setTexture(srcTexture, index: 0)
        encoder.setTexture(dstTexture, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<StereoRectifyUniforms>.stride, index: 0)

        dispatch(encoder: encoder, pipeline: rectifyPipeline, width: dstTexture.width, height: dstTexture.height)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        return commandBuffer.status == .completed
    }

    /// Renders a stereo preview texture (SBS, Anaglyph, Single Eye, Split) from left and rectified right buffers.
    public func renderPreview(
        leftBuffer: CVPixelBuffer,
        rightBuffer: CVPixelBuffer,
        outputTexture: MTLTexture,
        calibration: StereoCalibrationProfile,
        previewMode: StereoPreviewMode
    ) -> Bool {
        guard let leftTex = makeTexture(from: leftBuffer, pixelFormat: .bgra8Unorm),
              let rightTex = makeTexture(from: rightBuffer, pixelFormat: .bgra8Unorm),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder()
        else {
            return false
        }

        var uniforms = calibration.makeShaderUniforms(previewMode: previewMode)
        encoder.setComputePipelineState(previewPipeline)
        encoder.setTexture(leftTex, index: 0)
        encoder.setTexture(rightTex, index: 1)
        encoder.setTexture(outputTexture, index: 2)
        encoder.setBytes(&uniforms, length: MemoryLayout<StereoRectifyUniforms>.stride, index: 0)

        dispatch(encoder: encoder, pipeline: previewPipeline, width: outputTexture.width, height: outputTexture.height)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        return commandBuffer.status == .completed
    }

    private func makeTexture(from pixelBuffer: CVPixelBuffer, pixelFormat: MTLPixelFormat) -> MTLTexture? {
        guard let cache = textureCache else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            pixelBuffer,
            nil,
            pixelFormat,
            width,
            height,
            0,
            &cvTexture
        )
        guard status == kCVReturnSuccess, let cvTexture else { return nil }
        return CVMetalTextureGetTexture(cvTexture)
    }

    private func dispatch(
        encoder: MTLComputeCommandEncoder,
        pipeline: MTLComputePipelineState,
        width: Int,
        height: Int
    ) {
        let w = pipeline.threadExecutionWidth
        let h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
        let threadsPerGroup = MTLSize(width: w, height: h, depth: 1)
        let threadgroups = MTLSize(
            width: (width + w - 1) / w,
            height: (height + h - 1) / h,
            depth: 1
        )
        encoder.dispatchThreadgroups(threadgroups, threadsPerThreadgroup: threadsPerGroup)
    }
}
