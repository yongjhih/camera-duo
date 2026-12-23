import AVFoundation
import CoreMedia
import Foundation
import SpatiallyCore

public enum RouteBCaptureError: Error, LocalizedError {
    case multiCamNotSupported
    case camerasUnavailable
    case matchingFormatUnavailable

    public var errorDescription: String? {
        switch self {
        case .multiCamNotSupported:
            return "AVCaptureMultiCamSession is not supported on this hardware."
        case .camerasUnavailable:
            return "Back Wide and Ultra-Wide cameras are required for stereo capture."
        case .matchingFormatUnavailable:
            return "Unable to find a synchronized dual-camera format for the selected resolution/FPS."
        }
    }
}

/// Route B: Custom synchronized dual-camera capture pipeline unlocking 4K 30fps HDR and 1080p 60fps HDR.
/// Pipeline: AVCaptureMultiCamSession (Wide + Ultra-Wide) -> AVCaptureDataOutputSynchronizer ->
/// Metal StereoRectifier -> MVHEVCSpatialWriter (VideoToolbox MV-HEVC + Spatial Metadata).
public final class RouteBMultiCamCaptureEngine: NSObject {
    public let session = AVCaptureMultiCamSession()

    private let sessionQueue = DispatchQueue(label: "dev.spatially.multicam.session")
    private let videoQueue = DispatchQueue(label: "dev.spatially.multicam.video", qos: .userInteractive)

    private let wideOutput = AVCaptureVideoDataOutput()
    private let ultraWideOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var synchronizer: AVCaptureDataOutputSynchronizer?

    private let rectifier = StereoRectifier()
    private var writer: MVHEVCSpatialWriter?

    public var calibration: StereoCalibrationProfile = .iPhone15ProDefault
    public var previewMode: StereoPreviewMode = .sideBySide
    public var onFramePairCaptured: ((CVPixelBuffer, CVPixelBuffer) -> Void)?

    public func configure(profile: SpatialCaptureProfile) throws {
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

        for input in session.inputs { session.removeInput(input) }
        for output in session.outputs { session.removeOutput(output) }

        let wideInput = try AVCaptureDeviceInput(device: wideCamera)
        let ultraWideInput = try AVCaptureDeviceInput(device: ultraWideCamera)
        guard session.canAddInput(wideInput), session.canAddInput(ultraWideInput) else {
            throw RouteBCaptureError.multiCamNotSupported
        }
        session.addInputWithNoConnections(wideInput)
        session.addInputWithNoConnections(ultraWideInput)

        try configureCamera(wideCamera, profile: profile)
        try configureCamera(ultraWideCamera, profile: profile)

        let pixelFormat: OSType = profile.hdrMode.isHDR
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_32BGRA

        wideOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: pixelFormat]
        ultraWideOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: pixelFormat]
        wideOutput.alwaysDiscardsLateVideoFrames = true
        ultraWideOutput.alwaysDiscardsLateVideoFrames = true

        guard session.canAddOutput(wideOutput), session.canAddOutput(ultraWideOutput) else {
            throw RouteBCaptureError.multiCamNotSupported
        }
        session.addOutputWithNoConnections(wideOutput)
        session.addOutputWithNoConnections(ultraWideOutput)

        if let widePort = wideInput.ports(for: .video, sourceDeviceType: .builtInWideAngleCamera, sourceDevicePosition: .back).first {
            let conn = AVCaptureConnection(inputPorts: [widePort], output: wideOutput)
            if session.canAddConnection(conn) { session.addConnection(conn) }
        }
        if let uwPort = ultraWideInput.ports(for: .video, sourceDeviceType: .builtInUltraWideCamera, sourceDevicePosition: .back).first {
            let conn = AVCaptureConnection(inputPorts: [uwPort], output: ultraWideOutput)
            if session.canAddConnection(conn) { session.addConnection(conn) }
        }

        if let audioDevice = AVCaptureDevice.default(for: .audio),
           let audioInput = try? AVCaptureDeviceInput(device: audioDevice),
           session.canAddInput(audioInput),
           session.canAddOutput(audioOutput) {
            session.addInput(audioInput)
            session.addOutput(audioOutput)
            audioOutput.setSampleBufferDelegate(self, queue: videoQueue)
        }

        let sync = AVCaptureDataOutputSynchronizer(dataOutputs: [wideOutput, ultraWideOutput])
        sync.setDelegate(self, queue: videoQueue)
        self.synchronizer = sync
    }

    public func startRunning() {
        sessionQueue.async { [weak self] in
            guard let self, !self.session.isRunning else { return }
            self.session.startRunning()
        }
    }

    public func stopRunning() {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    public func startRecording(to url: URL, profile: SpatialCaptureProfile) throws {
        let descriptor = MVHEVCDescriptor.make(profile: profile, calibration: calibration)
        let newWriter = try MVHEVCSpatialWriter(outputURL: url, descriptor: descriptor, enableAudio: true)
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

    private func configureCamera(_ device: AVCaptureDevice, profile: SpatialCaptureProfile) throws {
        let targetW = Int32(profile.dimensions.width)
        let targetH = Int32(profile.dimensions.height)
        let targetFPS = Float64(profile.frameRate)

        let candidates = device.formats.filter { format in
            guard format.isMultiCamSupported else { return false }
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let matchesSize = dims.width == targetW && dims.height == targetH
            let matchesFPS = format.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= targetFPS && targetFPS <= $0.maxFrameRate
            }
            if profile.hdrMode.isHDR {
                return matchesSize && matchesFPS && format.isVideoHDRSupported
            }
            return matchesSize && matchesFPS
        }

        guard let bestFormat = candidates.first else {
            throw RouteBCaptureError.matchingFormatUnavailable
        }

        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        device.activeFormat = bestFormat
        let duration = CMTime(value: 1, timescale: CMTimeScale(profile.frameRate))
        device.activeVideoMinFrameDuration = duration
        device.activeVideoMaxFrameDuration = duration
        if profile.hdrMode.isHDR && bestFormat.isVideoHDRSupported {
            device.automaticallyAdjustsVideoHDREnabled = false
            device.isVideoHDREnabled = true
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
