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
    private weak var widePreviewPort: AVCaptureInput.Port?
    private weak var ultraWidePreviewPort: AVCaptureInput.Port?
    private weak var attachedPreviewLayer: AVCaptureVideoPreviewLayer?
    private var previewConnection: AVCaptureConnection?
    private var isPreviewingUltraWide = false
    private var desiredRotationAngle: CGFloat = 90
    private var isGraphBuilt = false

    private let rectifier = StereoRectifier()
    private var writer: MVHEVCSpatialWriter?
    private var latestWideFrame: (buffer: CVPixelBuffer, pts: CMTime)?
    private var latestUltraWideFrame: (buffer: CVPixelBuffer, pts: CMTime)?
    private var latestStereoPair: (CVPixelBuffer, CVPixelBuffer)?
    private var lastEmittedPTS: CMTime = .invalid

    /// Tracks the currently running Multi-Cam engine in-process so two sessions never fight for hardware.
    private static weak var activeHardwareEngine: RouteBMultiCamCaptureEngine?

    public private(set) var negotiatedPixelFormat: OSType = kCVPixelFormatType_32BGRA
    public private(set) var activeDimensions: VideoDimensions = VideoDimensions(width: 1920, height: 1080)
    public private(set) var lastRuntimeError: String?
    public private(set) var wideFramesReceived: Int = 0
    public private(set) var ultraWideFramesReceived: Int = 0
    public var calibration: StereoCalibrationProfile = .iPhone15ProDefault
    public var previewMode: StereoPreviewMode = .sideBySide
    public var onFramePairCaptured: ((CVPixelBuffer, CVPixelBuffer) -> Void)?

    public override init() {
        super.init()
        NotificationCenter.default.addObserver(
            forName: .AVCaptureSessionRuntimeError,
            object: session,
            queue: nil
        ) { [weak self] note in
            let err = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
            self?.lastRuntimeError = err?.description ?? "Unknown runtime error"
        }
    }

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

        // SILKY HOT-SWAP PATH: When the Multi-Cam input/output/preview graph is already wired,
        // switching between 4K 30fps HDR, 4K 30fps SDR, and 1080p 60fps HDR updates activeFormat
        // and pixel format IN-PLACE without tearing down inputs, outputs, or the live preview layer!
        let canHotSwap = isGraphBuilt
            && session.inputs.count >= 2
            && session.outputs.contains(wideOutput)
            && session.outputs.contains(ultraWideOutput)
            && widePreviewPort != nil

        if !canHotSwap {
            // Full graph construction (first launch or returning from Route A).
            // Never remove connections manually before removing inputs/outputs (prevents KVO double-removal crash).
            previewConnection = nil
            widePreviewPort = nil
            ultraWidePreviewPort = nil
            isPreviewingUltraWide = false
            for input in session.inputs { session.removeInput(input) }
            for output in session.outputs { session.removeOutput(output) }

            let wideInput = try AVCaptureDeviceInput(device: wideCamera)
            let ultraWideInput = try AVCaptureDeviceInput(device: ultraWideCamera)
            guard session.canAddInput(wideInput), session.canAddInput(ultraWideInput) else {
                throw RouteBCaptureError.multiCamNotSupported
            }
            session.addInputWithNoConnections(wideInput)
            session.addInputWithNoConnections(ultraWideInput)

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
            self.ultraWidePreviewPort = uwPort

            if let widePort {
                let conn = AVCaptureConnection(inputPorts: [widePort], output: wideOutput)
                if session.canAddConnection(conn) { session.addConnection(conn) }
            }
            if let uwPort {
                let conn = AVCaptureConnection(inputPorts: [uwPort], output: ultraWideOutput)
                if session.canAddConnection(conn) { session.addConnection(conn) }
            }

            if let previewLayer = attachedPreviewLayer, let widePort {
                connectPreviewLayerOnQueue(previewLayer, to: widePort)
            }

            // Attach audio input/output safely on initial graph setup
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

            // Attach delegates directly on the serial videoQueue!
            // NOTE: AVCaptureDataOutputSynchronizer does NOT fire for outputs belonging to two
            // separate physical devices in AVCaptureMultiCamSession; direct delegates + PTS pairing
            // deliver rock-solid 30fps/60fps stereo pairs on iPhone 15 Pro / 16 Pro.
            wideOutput.setSampleBufferDelegate(self, queue: videoQueue)
            ultraWideOutput.setSampleBufferDelegate(self, queue: videoQueue)
            self.isGraphBuilt = true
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
            if !canHotSwap || selected != negotiatedPixelFormat {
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
            }
        } else if !canHotSwap {
            wideOutput.videoSettings = nil
            ultraWideOutput.videoSettings = nil
        }
    }

    /// Connects an `AVCaptureVideoPreviewLayer` explicitly to the Wide camera port on `sessionQueue`.
    /// Note: `previewLayer.setSessionWithNoConnection(session)` is invoked on the Main Thread inside
    /// `PreviewContainerView.init` so `AVCaptureVideoPreviewLayer` never races across threads.
    public func attachPreviewLayer(_ previewLayer: AVCaptureVideoPreviewLayer) {
        if Thread.isMainThread && previewLayer.session !== self.session {
            previewLayer.setSessionWithNoConnection(self.session)
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.attachedPreviewLayer = previewLayer
            guard let port = self.widePreviewPort else { return }
            self.session.beginConfiguration()
            self.connectPreviewLayerOnQueue(previewLayer, to: port)
            self.session.commitConfiguration()
        }
    }

    /// Non-blocking snapshot of the Wide camera's live ISO, exposure duration, and aperture
    /// used by `SmartAutoCapturePolicy` to switch between 60fps HDR (bright) and 4K 30fps HDR (indoor/low light).
    public func currentAmbientExposureMetrics() -> (iso: Double, exposureSeconds: Double, lensAperture: Double)? {
        for input in session.inputs {
            guard let devInput = input as? AVCaptureDeviceInput,
                  devInput.device.deviceType == .builtInWideAngleCamera
            else { continue }
            let dev = devInput.device
            let seconds = CMTimeGetSeconds(dev.exposureDuration)
            guard seconds.isFinite, seconds > 0, dev.iso > 0 else { return nil }
            return (Double(dev.iso), seconds, Double(dev.lensAperture))
        }
        return nil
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
        guard previewLayer.session === session else { return }
        let conn = AVCaptureConnection(inputPort: port, videoPreviewLayer: previewLayer)
        if session.canAddConnection(conn) {
            if conn.isVideoRotationAngleSupported(desiredRotationAngle) {
                conn.videoRotationAngle = desiredRotationAngle
            }
            session.addConnection(conn)
            previewConnection = conn
        }
    }

    /// Enables or disables GPU preview layer compositing while keeping capture outputs warm
    /// so paused-recording sleep saves OLED + GPU heat with instant zero-lag resume.
    public func setPreviewLayerEnabled(_ enabled: Bool) {
        sessionQueue.async { [weak self] in
            guard let self, let conn = self.previewConnection else { return }
            if conn.isEnabled != enabled {
                conn.isEnabled = enabled
            }
        }
    }

    /// Enables or disables electronic video stabilization (EIS) on both Wide and Ultra-Wide connections.
    /// Disabling EIS on a gimbal (Flow 3 Pro), tripod Focus Lock, or when warm cuts ISP heat & sharpens stereo alignment.
    public func setVideoStabilizationEnabled(_ enabled: Bool) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let target: AVCaptureVideoStabilizationMode = enabled ? .standard : .off
            for output in [self.wideOutput, self.ultraWideOutput] {
                if let conn = output.connection(with: .video),
                   conn.isVideoStabilizationSupported,
                   conn.preferredVideoStabilizationMode != target {
                    conn.preferredVideoStabilizationMode = target
                }
            }
        }
    }

    public func updateVideoRotationAngle(_ angle: CGFloat) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.desiredRotationAngle = angle
            if let conn = self.previewConnection, conn.isVideoRotationAngleSupported(angle) {
                conn.videoRotationAngle = angle
            }
        }
    }

    /// Applies real hardware Focus Lock (including fixed manual lens position for tabletop/tripod scenes
    /// so passing objects never pull autofocus), AE/AF lock, EV bias, and torch mode to BOTH back cameras.
    public func applyOpticalControls(
        focusPoint: NormalizedPoint,
        lockFocus: Bool,
        manualLensPosition: Double?,
        lockExposure: Bool,
        exposureBiasEV: Double,
        torchMode: TorchAssistMode,
        zoomFactor: Double = 1.0
    ) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let devices = self.session.inputs.compactMap { ($0 as? AVCaptureDeviceInput)?.device }.filter { $0.hasMediaType(.video) }
            let cgPoint = CGPoint(x: focusPoint.x, y: focusPoint.y)

            for device in devices {
                do {
                    try device.lockForConfiguration()
                    defer { device.unlockForConfiguration() }

                    // 1. Focus Lock / Fixed Manual Lens Position (prevents focus hunting on tripod/still-life shots)
                    if lockFocus {
                        if let pos = manualLensPosition, device.isLockingFocusWithCustomLensPositionSupported {
                            let clamped = Float(min(max(pos, 0.0), 1.0))
                            device.setFocusModeLocked(lensPosition: clamped, completionHandler: nil)
                        } else if device.isFocusModeSupported(.locked) {
                            device.focusMode = .locked
                        }
                    } else {
                        if device.isFocusPointOfInterestSupported {
                            device.focusPointOfInterest = cgPoint
                        }
                        if device.isFocusModeSupported(.continuousAutoFocus) {
                            device.focusMode = .continuousAutoFocus
                        } else if device.isFocusModeSupported(.autoFocus) {
                            device.focusMode = .autoFocus
                        }
                    }

                    // 2. Exposure Lock + EV Compensation
                    if lockExposure {
                        if device.isExposureModeSupported(.locked) {
                            device.exposureMode = .locked
                        }
                    } else {
                        if device.isExposurePointOfInterestSupported {
                            device.exposurePointOfInterest = cgPoint
                        }
                        if device.isExposureModeSupported(.continuousAutoExposure) {
                            device.exposureMode = .continuousAutoExposure
                        }
                    }
                    let clampedEV = Float(min(max(exposureBiasEV, Double(device.minExposureTargetBias)), Double(device.maxExposureTargetBias)))
                    device.setExposureTargetBias(clampedEV, completionHandler: nil)

                    // 3. Torch (Wide camera carries the flash LED)
                    if device.hasTorch && device.isTorchAvailable {
                        let target: AVCaptureDevice.TorchMode
                        switch torchMode {
                        case .off: target = .off
                        case .auto: target = .auto
                        case .on: target = .on
                        }
                        if device.isTorchModeSupported(target) {
                            device.torchMode = target
                        }
                    }

                    // 4. Multi-lens zoom (0.5x Ultra-Wide, 1x / 2x / 3x synchronized Wide + Ultra-Wide)
                    let isUltraWide = device.deviceType == .builtInUltraWideCamera
                    let rawTarget: CGFloat
                    if zoomFactor < 1.0 {
                        rawTarget = isUltraWide ? CGFloat(zoomFactor * 2.0) : 1.0
                    } else {
                        rawTarget = CGFloat(zoomFactor)
                    }
                    let maxAllowed = min(device.activeFormat.videoMaxZoomFactor, 3.0)
                    let targetZoom = max(1.0, min(rawTarget, maxAllowed))
                    if abs(device.videoZoomFactor - targetZoom) > 0.01 {
                        device.videoZoomFactor = targetZoom
                    }
                } catch {
                    // Ignore transient lock failure while session transitions
                }
            }

            // Seamlessly swap live viewfinder preview port between Ultra-Wide (0.5x) and Wide (1x-3x)
            let wantUltraWidePreview = zoomFactor < 0.99
            if wantUltraWidePreview != self.isPreviewingUltraWide,
               let previewLayer = self.attachedPreviewLayer,
               let targetPort = wantUltraWidePreview ? self.ultraWidePreviewPort : self.widePreviewPort {
                self.session.beginConfiguration()
                self.connectPreviewLayerOnQueue(previewLayer, to: targetPort)
                self.session.commitConfiguration()
                self.isPreviewingUltraWide = wantUltraWidePreview
            }
        }
    }

    public func startRunning() async {
        if let prior = Self.activeHardwareEngine, prior !== self {
            await prior.stopRunning()
        }
        Self.activeHardwareEngine = self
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
                if let self {
                    if self.session.isRunning {
                        self.session.stopRunning()
                    }
                    // Rebuild cleanly if returning from Route A; Route B <-> Route B never calls stopRunning().
                    self.isGraphBuilt = false
                }
                continuation.resume()
            }
        }
        if Self.activeHardwareEngine === self {
            Self.activeHardwareEngine = nil
        }
    }

    public func latestCapturedStereoBuffers() -> (CVPixelBuffer, CVPixelBuffer)? {
        videoQueue.sync { latestStereoPair }
    }

    public func latestCapturedWideBuffer() -> CVPixelBuffer? {
        videoQueue.sync { latestWideFrame?.buffer }
    }

    public func latestCapturedUltraWideBuffer() -> CVPixelBuffer? {
        videoQueue.sync { latestUltraWideFrame?.buffer }
    }

    public func startRecording(
        to url: URL,
        profile: SpatialCaptureProfile,
        orientation: DeviceOrientation = .landscapeLeft
    ) throws {
        let isSpatial = orientation.isHorizontalStereoAligned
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
        let transform: CGAffineTransform
        switch orientation {
        case .landscapeLeft: transform = .identity
        case .landscapeRight: transform = CGAffineTransform(rotationAngle: .pi)
        case .portrait: transform = CGAffineTransform(rotationAngle: .pi / 2)
        case .portraitUpsideDown: transform = CGAffineTransform(rotationAngle: -.pi / 2)
        }
        let micAuthorized = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let newWriter = try MVHEVCSpatialWriter(
            outputURL: url,
            descriptor: descriptor,
            sourcePixelFormat: negotiatedPixelFormat,
            enableAudio: micAuthorized,
            videoTransform: transform,
            isSpatial3D: isSpatial
        )
        try newWriter.start()
        videoQueue.sync {
            self.writer = newWriter
        }
    }

    public func pauseRecording() {
        videoQueue.async { [weak self] in
            self?.writer?.pause()
        }
    }

    public func resumeRecording() {
        videoQueue.async { [weak self] in
            self?.writer?.resume()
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

        // Always reset frame durations BEFORE switching format/colorSpace so a stale 60fps duration
        // never triggers NSInvalidArgumentException on a 30fps-capped format.
        device.activeVideoMinFrameDuration = .invalid
        device.activeVideoMaxFrameDuration = .invalid
        device.activeFormat = format

        if preferHDR10 && format.supportedColorSpaces.contains(.HLG_BT2020) {
            device.activeColorSpace = .HLG_BT2020
        } else if preferHDR10 && format.isVideoHDRSupported {
            device.automaticallyAdjustsVideoHDREnabled = false
            device.isVideoHDREnabled = true
        } else if format.supportedColorSpaces.contains(.sRGB) {
            device.activeColorSpace = .sRGB
        }

        // Clamp strictly to the ACTIVE format's supported frame-rate range after colorSpace selection.
        let ranges = device.activeFormat.videoSupportedFrameRateRanges
        let desiredFPS = Double(fps)
        if let exactRange = ranges.first(where: { $0.minFrameRate <= desiredFPS && desiredFPS <= $0.maxFrameRate }) {
            let duration: CMTime
            if abs(desiredFPS - exactRange.maxFrameRate) < 0.01 {
                duration = exactRange.minFrameDuration
            } else {
                duration = CMTime(value: 1, timescale: CMTimeScale(fps))
            }
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
        } else if let bestRange = ranges.max(by: { $0.maxFrameRate < $1.maxFrameRate }) {
            device.activeVideoMinFrameDuration = bestRange.minFrameDuration
            device.activeVideoMaxFrameDuration = bestRange.minFrameDuration
        }
    }
}

extension RouteBMultiCamCaptureEngine: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        if output === audioOutput {
            writer?.appendAudioSampleBuffer(sampleBuffer)
            return
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        if output === wideOutput {
            wideFramesReceived += 1
            latestWideFrame = (pixelBuffer, pts)
            // When recording standard 2D Portrait video at >= 1x, append Wide frames directly
            if let activeWriter = writer, !activeWriter.isSpatial3D, !isPreviewingUltraWide {
                activeWriter.append2DFrame(pixelBuffer: pixelBuffer, presentationTime: pts)
                return
            }
        } else if output === ultraWideOutput {
            ultraWideFramesReceived += 1
            latestUltraWideFrame = (pixelBuffer, pts)
            // When recording standard 2D Portrait video at 0.5x (< 1x), append Ultra-Wide frames directly
            if let activeWriter = writer, !activeWriter.isSpatial3D, isPreviewingUltraWide {
                activeWriter.append2DFrame(pixelBuffer: pixelBuffer, presentationTime: pts)
                return
            }
        } else {
            return
        }

        // Emit synchronized stereo frame pair driven by Wide (Left eye) cadence whenever Ultra-Wide is present
        guard output === wideOutput,
              let left = latestWideFrame,
              let right = latestUltraWideFrame
        else {
            return
        }

        // Guard against duplicate timestamps
        if lastEmittedPTS.isValid && CMTimeCompare(left.pts, lastEmittedPTS) <= 0 {
            return
        }
        lastEmittedPTS = left.pts

        let leftBuffer = left.buffer
        let rawRightBuffer = right.buffer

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
            presentationTime: left.pts
        )

        latestStereoPair = (leftBuffer, rectifiedRight)
        onFramePairCaptured?(leftBuffer, rectifiedRight)
    }
}
