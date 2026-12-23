import AVFoundation
import Foundation
import SpatiallyCore

public enum RouteACaptureError: Error, LocalizedError {
    case requiresIOS18
    case dualWideCameraUnavailable
    case spatialFormatUnavailable

    public var errorDescription: String? {
        switch self {
        case .requiresIOS18:
            return "Route A official Spatial Video API requires iOS 18.0+ and Xcode 16 SDK."
        case .dualWideCameraUnavailable:
            return "Built-in Dual Wide camera (Wide + Ultra-Wide) is not available on this device."
        case .spatialFormatUnavailable:
            return "No active camera format supports Apple native spatial video capture."
        }
    }
}

/// Route A: Apple iOS 18+ official high-level spatial video capture (`AVCaptureMovieFileOutput`).
/// All `AVCaptureSession` operations run strictly on a dedicated background serial queue
/// (zero main-thread blocking or Thread Performance Checker warnings).
public final class RouteASpatialCaptureEngine: NSObject, @unchecked Sendable {
    public let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "dev.spatially.routea.session")
    private let movieOutput = AVCaptureMovieFileOutput()
    private var completionHandler: ((Result<URL, Error>) -> Void)?

    public static var isRuntimeSupported: Bool {
        #if compiler(>=6.0)
        if #available(iOS 18.0, *) {
            return true
        }
        #endif
        return false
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
        #if compiler(>=6.0)
        guard #available(iOS 18.0, *) else {
            throw RouteACaptureError.requiresIOS18
        }

        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInDualWideCamera],
            mediaType: .video,
            position: .back
        )
        guard let dualWide = discovery.devices.first else {
            throw RouteACaptureError.dualWideCameraUnavailable
        }

        guard let spatialFormat = dualWide.formats.first(where: { $0.isSpatialVideoCaptureSupported }) else {
            throw RouteACaptureError.spatialFormatUnavailable
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        for input in session.inputs { session.removeInput(input) }
        for output in session.outputs { session.removeOutput(output) }

        let videoInput = try AVCaptureDeviceInput(device: dualWide)
        if session.canAddInput(videoInput) {
            session.addInput(videoInput)
        }

        try dualWide.lockForConfiguration()
        defer { dualWide.unlockForConfiguration() }
        dualWide.activeVideoMinFrameDuration = .invalid
        dualWide.activeVideoMaxFrameDuration = .invalid
        dualWide.activeFormat = spatialFormat
        let targetFPS = Float64(profile.frameRate)
        if let range = dualWide.activeFormat.videoSupportedFrameRateRanges.first(where: { $0.minFrameRate <= targetFPS && targetFPS <= $0.maxFrameRate }) {
            let duration = abs(targetFPS - range.maxFrameRate) < 0.01
                ? range.minFrameDuration
                : CMTime(value: 1, timescale: CMTimeScale(profile.frameRate))
            dualWide.activeVideoMinFrameDuration = duration
            dualWide.activeVideoMaxFrameDuration = duration
        }

        if let audioDevice = AVCaptureDevice.default(for: .audio),
           let audioInput = try? AVCaptureDeviceInput(device: audioDevice),
           session.canAddInput(audioInput) {
            session.addInput(audioInput)
        }

        if session.canAddOutput(movieOutput) {
            session.addOutput(movieOutput)
        }

        if movieOutput.isSpatialVideoCaptureSupported {
            movieOutput.isSpatialVideoCaptureEnabled = true
        }

        if let connection = movieOutput.connection(with: .video),
           movieOutput.availableVideoCodecTypes.contains(.hevc) {
            let customSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: Int(profile.targetBitrateMbps * 1_000_000.0)
                ]
            ]
            movieOutput.setOutputSettings(customSettings, for: connection)
        }
        #else
        throw RouteACaptureError.requiresIOS18
        #endif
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

    public func updateVideoRotationAngle(_ angle: CGFloat) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if let connection = self.movieOutput.connection(with: .video),
               connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        }
    }

    /// Applies real hardware Focus Lock (manual lens position), AE/AF lock, EV bias, and torch to Dual-Wide camera.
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
                        }
                    }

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

                    let maxAllowed = min(device.activeFormat.videoMaxZoomFactor, 3.0)
                    let targetZoom = max(1.0, min(CGFloat(zoomFactor), maxAllowed))
                    if abs(device.videoZoomFactor - targetZoom) > 0.01 {
                        device.videoZoomFactor = targetZoom
                    }
                } catch {
                    // Ignore transient lock failure
                }
            }
        }
    }

    public func startRecording(
        to outputURL: URL,
        orientation: DeviceOrientation = .landscapeLeft,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            #if compiler(>=6.0)
            if #available(iOS 18.0, *), self.movieOutput.isSpatialVideoCaptureSupported {
                self.movieOutput.isSpatialVideoCaptureEnabled = orientation.isHorizontalStereoAligned
            }
            #endif
            if let connection = self.movieOutput.connection(with: .video) {
                let angle = CGFloat(orientation.backCameraVideoRotationAngle)
                if connection.isVideoRotationAngleSupported(angle) {
                    connection.videoRotationAngle = angle
                }
            }
            self.completionHandler = completion
            self.movieOutput.startRecording(to: outputURL, recordingDelegate: self)
        }
    }

    public func pauseRecording() {
        sessionQueue.async { [weak self] in
            guard let self, self.movieOutput.isRecording else { return }
            #if compiler(>=6.0)
            if #available(iOS 18.0, *), !self.movieOutput.isRecordingPaused {
                self.movieOutput.pauseRecording()
            }
            #endif
        }
    }

    public func resumeRecording() {
        sessionQueue.async { [weak self] in
            guard let self, self.movieOutput.isRecording else { return }
            #if compiler(>=6.0)
            if #available(iOS 18.0, *), self.movieOutput.isRecordingPaused {
                self.movieOutput.resumeRecording()
            }
            #endif
        }
    }

    public func stopRecording() {
        sessionQueue.async { [weak self] in
            guard let self, self.movieOutput.isRecording else { return }
            self.movieOutput.stopRecording()
        }
    }
}

extension RouteASpatialCaptureEngine: AVCaptureFileOutputRecordingDelegate {
    public func fileOutput(
        _ output: AVCaptureFileOutput,
        didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection],
        error: Error?
    ) {
        if let error {
            completionHandler?(.failure(error))
        } else {
            completionHandler?(.success(outputFileURL))
        }
        completionHandler = nil
    }
}
