import CoreVideo
import Foundation
import Metal
import CameraDuoCore

/// Metal GPU stereo optical rectifier and live preview compositor.
public final class StereoRectifier {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let stabilizeLeftPipeline: MTLComputePipelineState?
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
        if let leftFn = library.makeFunction(name: "stabilizeLeftEye") {
            self.stabilizeLeftPipeline = try? device.makeComputePipelineState(function: leftFn)
        } else {
            self.stabilizeLeftPipeline = nil
        }
        self.rectifyPipeline = rectifyPipeline
        self.previewPipeline = previewPipeline

        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        self.textureCache = cache
    }

    /// Returns the Metal plane descriptors for any supported CVPixelBuffer format:
    /// - 10-bit HLG HDR BiPlanar YCbCr (`420YpCbCr10BiPlanarVideoRange` / `FullRange`): `.r16Unorm` (Y) + `.rg16Unorm` (UV)
    /// - 8-bit BiPlanar YCbCr (`420YpCbCr8BiPlanarVideoRange` / `FullRange`): `.r8Unorm` (Y) + `.rg8Unorm` (UV)
    /// - 8-bit BGRA (`32BGRA`): `.bgra8Unorm`
    public static func planeDescriptors(for pixelFormat: OSType) -> [(planeIndex: Int, format: MTLPixelFormat)]? {
        switch pixelFormat {
        case kCVPixelFormatType_32BGRA:
            return [(0, .bgra8Unorm)]
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr10BiPlanarFullRange:
            return [(0, .r16Unorm), (1, .rg16Unorm)]
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            return [(0, .r8Unorm), (1, .rg8Unorm)]
        default:
            return nil
        }
    }

    public func supportsPixelFormat(_ pixelFormat: OSType) -> Bool {
        Self.planeDescriptors(for: pixelFormat) != nil
    }

    /// Stabilizes the Left (Wide) buffer AND rectifies+stabilizes the Right (Ultra-Wide) buffer
    /// using the EXACT SAME stereo-locked dynamic EIS homography in ONE single Metal command buffer!
    /// Supports 10-bit HLG HDR BiPlanar YUV (`x420`), 8-bit BiPlanar YUV, AND `32BGRA` with zero CPU copy.
    public func rectifyStereoPairWithDynamicEIS(
        leftBuffer: CVPixelBuffer,
        destinationLeftBuffer: CVPixelBuffer,
        ultraWideBuffer: CVPixelBuffer,
        destinationRightBuffer: CVPixelBuffer,
        calibration: StereoCalibrationProfile,
        eisOutput: DynamicEISFrameOutput
    ) -> Bool {
        let leftFormat = CVPixelBufferGetPixelFormatType(leftBuffer)
        let rightFormat = CVPixelBufferGetPixelFormatType(ultraWideBuffer)
        guard let stabilizeLeftPipeline,
              leftFormat == CVPixelBufferGetPixelFormatType(destinationLeftBuffer),
              rightFormat == CVPixelBufferGetPixelFormatType(destinationRightBuffer),
              let leftPlanes = Self.planeDescriptors(for: leftFormat),
              let rightPlanes = Self.planeDescriptors(for: rightFormat),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder()
        else {
            return false
        }

        var uniforms = calibration.makeShaderUniforms(eisOutput: eisOutput)

        // Pass 1: Left (Wide) stereo-locked EIS homography across all planes (Y + UV for 10-bit HDR, or BGRA)
        for plane in leftPlanes {
            guard let srcTex = makeTexture(from: leftBuffer, pixelFormat: plane.format, planeIndex: plane.planeIndex),
                  let dstTex = makeTexture(from: destinationLeftBuffer, pixelFormat: plane.format, planeIndex: plane.planeIndex)
            else {
                encoder.endEncoding()
                return false
            }
            encoder.setComputePipelineState(stabilizeLeftPipeline)
            encoder.setTexture(srcTex, index: 0)
            encoder.setTexture(dstTex, index: 1)
            encoder.setBytes(&uniforms, length: MemoryLayout<StereoRectifyUniforms>.stride, index: 0)
            dispatch(encoder: encoder, pipeline: stabilizeLeftPipeline, width: dstTex.width, height: dstTex.height)
        }

        // Pass 2: Right (Ultra-Wide) identical stereo-locked EIS + distortion & FOV rectification across all planes
        for plane in rightPlanes {
            guard let srcTex = makeTexture(from: ultraWideBuffer, pixelFormat: plane.format, planeIndex: plane.planeIndex),
                  let dstTex = makeTexture(from: destinationRightBuffer, pixelFormat: plane.format, planeIndex: plane.planeIndex)
            else {
                encoder.endEncoding()
                return false
            }
            encoder.setComputePipelineState(rectifyPipeline)
            encoder.setTexture(srcTex, index: 0)
            encoder.setTexture(dstTex, index: 1)
            encoder.setBytes(&uniforms, length: MemoryLayout<StereoRectifyUniforms>.stride, index: 0)
            dispatch(encoder: encoder, pipeline: rectifyPipeline, width: dstTex.width, height: dstTex.height)
        }

        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        // Propagate BT.2020 / HLG / YCbCr color attachments from source camera frames onto pooled buffers
        // so Left & Right eyes keep identical gamma & color matrix, and flush texture cache to prevent IOSurface leaks!
        CVBufferPropagateAttachments(leftBuffer, destinationLeftBuffer)
        CVBufferPropagateAttachments(ultraWideBuffer, destinationRightBuffer)
        if let cache = textureCache {
            CVMetalTextureCacheFlush(cache, 0)
        }
        return commandBuffer.status == .completed
    }

    /// Rectifies an Ultra-Wide pixel buffer (10-bit HLG YUV, 8-bit YUV, or BGRA) into a destination buffer aligned to Wide.
    public func rectifyRightEye(
        ultraWideBuffer: CVPixelBuffer,
        destinationBuffer: CVPixelBuffer,
        calibration: StereoCalibrationProfile,
        eisOutput: DynamicEISFrameOutput = .neutral
    ) -> Bool {
        let format = CVPixelBufferGetPixelFormatType(ultraWideBuffer)
        guard format == CVPixelBufferGetPixelFormatType(destinationBuffer),
              let planes = Self.planeDescriptors(for: format),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder()
        else {
            return false
        }

        var uniforms = calibration.makeShaderUniforms(eisOutput: eisOutput)
        for plane in planes {
            guard let srcTexture = makeTexture(from: ultraWideBuffer, pixelFormat: plane.format, planeIndex: plane.planeIndex),
                  let dstTexture = makeTexture(from: destinationBuffer, pixelFormat: plane.format, planeIndex: plane.planeIndex)
            else {
                encoder.endEncoding()
                return false
            }
            encoder.setComputePipelineState(rectifyPipeline)
            encoder.setTexture(srcTexture, index: 0)
            encoder.setTexture(dstTexture, index: 1)
            encoder.setBytes(&uniforms, length: MemoryLayout<StereoRectifyUniforms>.stride, index: 0)
            dispatch(encoder: encoder, pipeline: rectifyPipeline, width: dstTexture.width, height: dstTexture.height)
        }

        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        CVBufferPropagateAttachments(ultraWideBuffer, destinationBuffer)
        if let cache = textureCache {
            CVMetalTextureCacheFlush(cache, 0)
        }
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
        if let cache = textureCache {
            CVMetalTextureCacheFlush(cache, 0)
        }
        return commandBuffer.status == .completed
    }

    private func makeTexture(
        from pixelBuffer: CVPixelBuffer,
        pixelFormat: MTLPixelFormat,
        planeIndex: Int = 0
    ) -> MTLTexture? {
        guard let cache = textureCache else { return nil }
        let isPlanar = CVPixelBufferGetPlaneCount(pixelBuffer) > 0
        let width = isPlanar ? CVPixelBufferGetWidthOfPlane(pixelBuffer, planeIndex) : CVPixelBufferGetWidth(pixelBuffer)
        let height = isPlanar ? CVPixelBufferGetHeightOfPlane(pixelBuffer, planeIndex) : CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0 else { return nil }
        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            pixelBuffer,
            nil,
            pixelFormat,
            width,
            height,
            planeIndex,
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
