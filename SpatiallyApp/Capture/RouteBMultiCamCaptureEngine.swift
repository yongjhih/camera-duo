import AVFoundation
import CoreMedia
import Foundation
import SpatiallyCore

public enum RouteBCaptureError: Error, LocalizedError {
    case multiCamNotSupported
    case camerasUnavailable
    case matchingFormatUnavailable
    case hardwareCostExceeded

    public var errorDescription: String? {
        switch self {
        case .multiCamNotSupported:
            return "AVCaptureMultiCamSession is not supported on this hardware."
        case .camerasUnavailable:
            return "Back Wide and Ultra-Wide cameras are required for stereo capture."
        case .matchingFormatUnavailable:
            return "Unable to find a synchronized dual-camera format for the selected resolution/FPS."
        case .hardwareCostExceeded:
            return "Dual-camera configuration exceeded hardware Multi-Cam bandwidth."
        }
    }
}

/// Route B: Custom synchronized dual-camera capture pipeline unlocking 4K 30fps HDR and 1080p 60fps HDR.
/// All `AVCaptureMultiCamSession` mutations run strictly serialized on `sessionQueue` so KVO observers
/// on `AVCaptureConnection` are never removed twice or raced across threads.
public final class RouteBMultiCamCaptureEngine: NSObject, @unchecked Sendable {
    public let session = AVCaptureMultiCamSession()

    private let sessionQueue = DispatchQueue(label: "dev.spatially.multicam.session")
    private let videoQueue = DispatchQueue(label: "dev.spatially.multicam.video", qos: .userInteractive)

    private let wideOutput = AVCaptureVideoDataOutput()
    private let ultraWideOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var synchronizer: AVCaptureDataOutputSynchronizer?
    private weak var widePreviewPort: AVCaptureInput.Port?
    private weak var attachedPreviewLayer: AVCaptureVideoPreviewLayer?
    private var previewConnection: AVCaptureConnection?

    private let rectifier = StereoRectifier()
    private var writer: MVHEVCSpatialWriter?

    public private(set) var negotiatedPixelFormat: OSType = kCVPixelFormatType_32BGRA
    public private(set) var activeDimensions: VideoDimensions = VideoDimensions(width: 1920, height: 1080)
    public var calibration: StereoCalibrationProfile = .iPhone15ProDefault
    public var previewMode: StereoPreviewMode = .sideBySide
    public var onFramePairCaptured: ((CVPixelBuffer, CVPixelBuffer) -> Void)?

    public func configure(profile: SpatialCaptureProfile) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sessionQueue.async { [weak self] in
                guard let self else {
                    continuation.resume()
                    return
                }
                do {
                    try self.configureOnQueue(profile: profile)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func configureOnQueue(profile: SpatialCaptureProfile) throws {
        guard AVCaptureMultiCamSession.isMultiCamSupported else {
            throw RouteBCaptureError.multiCamNotSupported
        }

        guard let wideCamera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let ultraWideCamera = AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back)
        else {
            throw RouteBCaptureError.camerasUnavailable
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        // Removing inputs & outputs automatically cleans up all associated connections safely.
        // Never remove connections manually before removing inputs/outputs (prevents KVO double-removal crash).
        previewConnection = nil
        widePreviewPort = nil
        for input in session.inputs { session.removeInput(input) }
        for output in session.outputs { session.removeOutput(output) }

        let wideInput = try AVCaptureDeviceInput(device: wideCamera)
        let ultraWideInput = try AVCaptureDeviceInput(device: ultraWideCamera)
        guard session.canAddInput(wideInput), session.canAddInput(ultraWideInput) else {
            throw RouteBCaptureError.multiCamNotSupported
        }
        session.addInputWithNoConnections(wideInput)
        session.addInputWithNoConnections(ultraWideInput)

        // Add outputs & connections BEFORE querying availableVideoPixelFormatTypes
        wideOutput.alwaysDiscardsLateVideoFrames = true
        ultraWideOutput.alwaysDiscardsLateVideoFrames = true

        guard session.canAddOutput(wideOutput), session.canAddOutput(ultraWideOutput) else {
            throw RouteBCaptureError.multiCamNotSupported
        }
        session.addOutputWithNoConnections(wideOutput)
        session.addOutputWithNoConnections(ultraWideOutput)

        let widePort = wideInput.ports(
            for: .video,
            sourceDeviceType: .builtInWideAngleCamera,
            sourceDevicePosition: .back
        ).first
        let uwPort = ultraWideInput.ports(
            for: .video,
            sourceDeviceType: .builtInUltraWideCamera,
            sourceDevicePosition: .back
        ).first

        self.widePreviewPort = widePort

        if let widePort {
            let conn = AVCaptureConnection(inputPorts: [widePort], output: wideOutput)
            if session.canAddConnection(conn) { session.addConnection(conn) }
        }
        if let uwPort {
            let conn = AVCaptureConnection(inputPorts: [uwPort], output: ultraWideOutput)
            if session.canAddConnection(conn) { session.addConnection(conn) }
        }

        // Re-attach live preview layer if mounted
        if let previewLayer = attachedPreviewLayer, let widePort {
            connectPreviewLayerOnQueue(previewLayer, to: widePort)
        }

        // Configure matching Multi-Cam formats with hardwareCost <= 1.0 protection
        let chosenDims = try configureCamerasWithCostGuard(
            wideCamera: wideCamera,
            ultraWideCamera: ultraWideCamera,
            profile: profile
        )
        self.activeDimensions = chosenDims

        // Negotiate pixel format strictly from the hardware output's supported list
        let wideSupported = wideOutput.availableVideoPixelFormatTypes
        let uwSupported = ultraWideOutput.availableVideoPixelFormatTypes
        let commonSupported = wideSupported.filter { uwSupported.contains($0) }
        let candidatePool = commonSupported.isEmpty ? wideSupported : commonSupported

        if let selected = PixelFormatNegotiator.selectFormat(
            preferHDR: profile.hdrMode.isHDR,
            availableFormats: candidatePool
        ) {
            negotiatedPixelFormat = selected
            wideOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: selected]
            if uwSupported.contains(selected) {
                ultraWideOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: selected]
            } else if let uwFallback = PixelFormatNegotiator.selectFormat(
                preferHDR: profile.hdrMode.isHDR,
                availableFormats: uwSupported
            ) {
                ultraWideOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: uwFallback]
            } else {
                ultraWideOutput.videoSettings = nil
            }
        } else {
            wideOutput.videoSettings = nil
            ultraWideOutput.videoSettings = nil
        }

        // Attach audio input/output safely
        if let audioDevice = AVCaptureDevice.default(for: .audio),
           let audioInput = try? AVCaptureDeviceInput(device: audioDevice),
           session.canAddInput(audioInput),
           session.canAddOutput(audioOutput) {
            session.addInputWithNoConnections(audioInput)
            session.addOutputWithNoConnections(audioOutput)
            if let audioPort = audioInput.ports(for: .audio, sourceDeviceType: nil, sourceDevicePosition: .unspecified).first {
                let audioConn = AVCaptureConnection(inputPorts: [audioPort], output: audioOutput)
                if session.canAddConnection(audioConn) { session.addConnection(audioConn) }
            }
            audioOutput.setSampleBufferDelegate(self, queue: videoQueue)
        }

        let sync = AVCaptureDataOutputSynchronizer(dataOutputs: [wideOutput, ultraWideOutput])
        sync.setDelegate(self, queue: videoQueue)
        self.synchronizer = sync
    }

    /// Connects an `AVCaptureVideoPreviewLayer` explicitly to the Wide camera port on `sessionQueue`.
    public func attachPreviewLayer(_ previewLayer: AVCaptureVideoPreviewLayer) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.attachedPreviewLayer = previewLayer
            if previewLayer.session !== self.session {
                previewLayer.setSessionWithNoConnection(self.session)
            }
            guard let port = self.widePreviewPort else { return }
            self.session.beginConfiguration()
            self.connectPreviewLayerOnQueue(previewLayer, to: port)
            self.session.commitConfiguration()
        }
    }

    /// Safely detaches the preview layer before switching to Route A (`AVCaptureSession`).
    public func detachPreviewLayer(_ previewLayer: AVCaptureVideoPreviewLayer) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.attachedPreviewLayer === previewLayer {
                self.attachedPreviewLayer = nil
            }
            if let existing = self.previewConnection, self.session.connections.contains(existing) {
                self.session.beginConfiguration()
                self.session.removeConnection(existing)
                self.session.commitConfiguration()
            }
            self.previewConnection = nil
        }
    }

    private func connectPreviewLayerOnQueue(_ previewLayer: AVCaptureVideoPreviewLayer, to port: AVCaptureInput.Port) {
        if let existing = previewConnection {
            if session.connections.contains(existing) {
                session.removeConnection(existing)
            }
            previewConnection = nil
        }
        if previewLayer.session !== session {
            previewLayer.setSessionWithNoConnection(session)
        }
        let conn = AVCaptureConnection(inputPort: port, videoPreviewLayer: previewLayer)
        if session.canAddConnection(conn) {
            session.addConnection(conn)
            previewConnection = conn
        }
    }

    public func startRunning() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sessionQueue.async { [weak self] in
                if let self, !self.session.isRunning {
                    self.session.startRunning()
                }
                continuation.resume()
            }
        }
    }

    public func stopRunning() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sessionQueue.async { [weak self] in
                if let self, self.session.isRunning {
                    self.session.stopRunning()
                }
                continuation.resume()
            }
        }
    }

    public func startRecording(to url: URL, profile: SpatialCaptureProfile) throws {
        let effectiveProfile = SpatialCaptureProfile(
            id: profile.id,
            name: profile.name,
            route: profile.route,
            dimensions: activeDimensions,
            frameRate: profile.frameRate,
            hdrMode: negotiatedPixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ? profile.hdrMode : .sdr8Bit,
            targetBitrateMbps: profile.targetBitrateMbps,
            minIOSMajorVersion: profile.minIOSMajorVersion,
            recommendedMaxClipMinutes: profile.recommendedMaxClipMinutes,
            summary: profile.summary
        )
        let descriptor = MVHEVCDescriptor.make(profile: effectiveProfile, calibration: calibration)
        let newWriter = try MVHEVCSpatialWriter(
            outputURL: url,
            descriptor: descriptor,
            sourcePixelFormat: negotiatedPixelFormat,
            enableAudio: true
        )
        try newWriter.start()
        videoQueue.sync {
            self.writer = newWriter
        }
    }

    public func stopRecording() async throws -> URL? {
        let activeWriter: MVHEVCSpatialWriter? = videoQueue.sync {
            let current = self.writer
            self.writer = nil
            return current
        }
        guard let activeWriter else { return nil }
        return try await activeWriter.finish()
    }

    private func configureCamerasWithCostGuard(
        wideCamera: AVCaptureDevice,
        ultraWideCamera: AVCaptureDevice,
        profile: SpatialCaptureProfile
    ) throws -> VideoDimensions {
        let candidateTiers: [(VideoDimensions, Int, Bool)] = [
            (profile.dimensions, profile.frameRate, profile.hdrMode.isHDR),
            (profile.dimensions, profile.frameRate, false),
            (VideoDimensions(width: 1920, height: 1080), profile.frameRate, profile.hdrMode.isHDR),
            (VideoDimensions(width: 1920, height: 1080), 30, profile.hdrMode.isHDR),
            (VideoDimensions(width: 1920, height: 1080), 30, false)
        ]

        for (dims, fps, wantHDR) in candidateTiers {
            guard let wideFormat = bestMultiCamFormat(for: wideCamera, dimensions: dims, fps: fps, preferHDR10: wantHDR),
                  let uwFormat = bestMultiCamFormat(for: ultraWideCamera, dimensions: dims, fps: fps, preferHDR10: wantHDR)
            else {
                continue
            }

            try applyFormat(wideFormat, to: wideCamera, fps: fps, preferHDR10: wantHDR)
            try applyFormat(uwFormat, to: ultraWideCamera, fps: fps, preferHDR10: wantHDR)

            if session.hardwareCost <= 1.0 && session.systemPressureCost <= 1.0 {
                return dims
            }
        }

        throw RouteBCaptureError.matchingFormatUnavailable
    }

    private func bestMultiCamFormat(
        for device: AVCaptureDevice,
        dimensions: VideoDimensions,
        fps: Int,
        preferHDR10: Bool
    ) -> AVCaptureDevice.Format? {
        let targetW = Int32(dimensions.width)
        let targetH = Int32(dimensions.height)
        let targetFPS = Float64(fps)

        let matching = device.formats.filter { format in
            guard format.isMultiCamSupported else { return false }
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let matchesSize = dims.width == targetW && dims.height == targetH
            let matchesFPS = format.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= targetFPS && targetFPS <= $0.maxFrameRate
            }
            return matchesSize && matchesFPS
        }

        if preferHDR10 {
            if let hlg10 = matching.first(where: { format in
                let subType = CMFormatDescriptionGetMediaSubType(format.formatDescription)
                return subType == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                    && format.supportedColorSpaces.contains(.HLG_BT2020)
            }) {
                return hlg10
            }
            if let hdrFallback = matching.first(where: { $0.isVideoHDRSupported }) {
                return hdrFallback
            }
        }

        if let standard8Bit = matching.first(where: { format in
            let subType = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            return subType == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                || subType == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        }) {
            return standard8Bit
        }

        return matching.first
    }

    private func applyFormat(
        _ format: AVCaptureDevice.Format,
        to device: AVCaptureDevice,
        fps: Int,
        preferHDR10: Bool
    ) throws {
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }

        device.activeFormat = format
        let duration = CMTime(value: 1, timescale: CMTimeScale(fps))
        device.activeVideoMinFrameDuration = duration
        device.activeVideoMaxFrameDuration = duration

        if preferHDR10 && format.supportedColorSpaces.contains(.HLG_BT2020) {
            device.activeColorSpace = .HLG_BT2020
        } else if preferHDR10 && format.isVideoHDRSupported {
            device.automaticallyAdjustsVideoHDREnabled = false
            device.isVideoHDREnabled = true
        } else if format.supportedColorSpaces.contains(.sRGB) {
            device.activeColorSpace = .sRGB
        }
    }
}

extension RouteBMultiCamCaptureEngine: AVCaptureDataOutputSynchronizerDelegate {
    public func dataOutputSynchronizer(
        _ synchronizer: AVCaptureDataOutputSynchronizer,
        didOutput synchronizedDataCollection: AVCaptureSynchronizedDataCollection
    ) {
        guard let wideData = synchronizedDataCollection.synchronizedData(for: wideOutput)
                as? AVCaptureSynchronizedSampleBufferData,
              let uwData = synchronizedDataCollection.synchronizedData(for: ultraWideOutput)
                as? AVCaptureSynchronizedSampleBufferData,
              !wideData.sampleBufferWasDropped,
              !uwData.sampleBufferWasDropped,
              let leftBuffer = CMSampleBufferGetImageBuffer(wideData.sampleBuffer),
              let rawRightBuffer = CMSampleBufferGetImageBuffer(uwData.sampleBuffer)
        else {
            return
        }

        let pts = CMSampleBufferGetPresentationTimeStamp(wideData.sampleBuffer)

        var rectifiedRight = rawRightBuffer
        if let writer,
           let rectifier,
           let pooledRight = writer.makeReusablePixelBuffer(),
           CVPixelBufferGetPixelFormatType(rawRightBuffer) == kCVPixelFormatType_32BGRA,
           CVPixelBufferGetPixelFormatType(pooledRight) == kCVPixelFormatType_32BGRA,
           rectifier.rectifyRightEye(
               ultraWideBuffer: rawRightBuffer,
               destinationBuffer: pooledRight,
               calibration: calibration
           ) {
            rectifiedRight = pooledRight
        }

        writer?.appendStereoFrame(
            leftPixelBuffer: leftBuffer,
            rightPixelBuffer: rectifiedRight,
            presentationTime: pts
        )

        onFramePairCaptured?(leftBuffer, rectifiedRight)
    }
}

extension RouteBMultiCamCaptureEngine: AVCaptureAudioDataOutputSampleBufferDelegate {
    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        writer?.appendAudioSampleBuffer(sampleBuffer)
    }
}
