import AVFoundation
import CoreMedia
import Foundation
import CameraDuoCore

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

    private let sessionQueue = DispatchQueue(label: "dev.cameraduo.multicam.session")
    private let videoQueue = DispatchQueue(label: "dev.cameraduo.multicam.video", qos: .userInitiated)

    private let wideOutput = AVCaptureVideoDataOutput()
    private let ultraWideOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private weak var widePreviewPort: AVCaptureInput.Port?
    private weak var ultraWidePreviewPort: AVCaptureInput.Port?
    private weak var attachedPreviewLayer: AVCaptureVideoPreviewLayer?
    private weak var attachedUltraWidePreviewLayer: AVCaptureVideoPreviewLayer?
    private weak var mainWidePreviewLayer: AVCaptureVideoPreviewLayer?
    private weak var mainUltraWidePreviewLayer: AVCaptureVideoPreviewLayer?
    private var previewConnection: AVCaptureConnection?
    private var ultraWidePreviewConnection: AVCaptureConnection?
    private var attachedAudioInput: AVCaptureDeviceInput?
    private var attachedAudioConnection: AVCaptureConnection?
    private var shouldBeRunning: Bool = false
    private let stateLock = NSLock()
    private var _isPreviewingUltraWide = false
    private var _isSpatialRecordingActive = false
    private var _lastRequestedZoomFactor: Double = 1.0
    private var desiredRotationAngle: CGFloat = 90
    private var isGraphBuilt = false
    private var lastAudioMeterTimestamp: TimeInterval = 0
    private var targetCaptureFPS: Int = 30
    private var lastPowerState: (videoData: Bool, stereoRight: Bool, audio: Bool, uwPreview: Bool)?
    private var isVideoFrameCallbackActive: Bool = false
    private var isBlowWakeCallbackEnabled: Bool = false
    public var onAudioSamplesForBlowWake: (([Float], Double) -> Void)?

    public func setBlowWakeCallbackEnabled(_ enabled: Bool) {
        videoQueue.async { [weak self] in
            self?.isBlowWakeCallbackEnabled = enabled
        }
    }

    private let rectifier = StereoRectifier()
    private let dynamicEISLock = NSLock()
    private var _latestDynamicEIS: DynamicEISFrameOutput = .neutral
    private var writer: MVHEVCSpatialWriter?
    private var latestWideFrame: (buffer: CVPixelBuffer, pts: CMTime)?
    private var latestUltraWideFrame: (buffer: CVPixelBuffer, pts: CMTime)?
    private var latestStereoPair: (CVPixelBuffer, CVPixelBuffer)?
    private var lastEmittedPTS: CMTime = .invalid

    /// Tracks the currently running Multi-Cam engine in-process so two sessions never fight for hardware.
    private static weak var activeHardwareEngine: RouteBMultiCamCaptureEngine?

    public private(set) var negotiatedPixelFormat: OSType = kCVPixelFormatType_32BGRA
    public private(set) var activeDimensions: VideoDimensions = VideoDimensions(width: 1920, height: 1080)
    public private(set) var maxUserZoomFactor: Double = ViewfinderToolsState.zoomRange.upperBound
    public private(set) var lastRuntimeError: String?
    public private(set) var wideFramesReceived: Int = 0
    public private(set) var ultraWideFramesReceived: Int = 0
    public var calibration: StereoCalibrationProfile = .iPhone15ProDefault
    public var previewMode: StereoPreviewMode = .sideBySide
    public var preferAppleLog: Bool = false
    public var onFramePairCaptured: ((CVPixelBuffer, CVPixelBuffer) -> Void)?
    public var onPreviewBufferForWatch: ((CVPixelBuffer) -> Void)?
    /// Synchronized `(primaryEye, secondaryRightEye?)` callback delivered directly on `videoQueue`
    /// for real-time stereo disparity + Apple Cinematic `CNObjectTracker` subject tracking.
    public var onPreviewStereoPairForVision: ((CVPixelBuffer, CVPixelBuffer?) -> Void)?
    public var onAudioLevelSampled: ((Double) -> Void)?

    public override init() {
        super.init()
        NotificationCenter.default.addObserver(
            forName: .AVCaptureSessionRuntimeError,
            object: session,
            queue: nil
        ) { [weak self] note in
            let err = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
            self?.lastRuntimeError = err?.description ?? "Unknown runtime error"
            self?.sessionQueue.async { [weak self] in
                guard let self, self.shouldBeRunning, !self.session.isRunning else { return }
                if RouteASpatialCaptureEngine.isExternalVoiceCallOrMeetingActive {
                    self.detachAudioInputOnQueue()
                }
                self.session.startRunning()
            }
        }
        NotificationCenter.default.addObserver(
            forName: AVCaptureSession.wasInterruptedNotification,
            object: session,
            queue: nil
        ) { [weak self] note in
            let reasonRaw = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int
            let reason = reasonRaw.flatMap(AVCaptureSession.InterruptionReason.init(rawValue:))
            self?.sessionQueue.async { [weak self] in
                guard let self else { return }
                if reason == .audioDeviceInUseByAnotherClient {
                    self.detachAudioInputOnQueue()
                    if self.shouldBeRunning && !self.session.isRunning {
                        self.session.startRunning()
                    }
                }
            }
        }
        NotificationCenter.default.addObserver(
            forName: AVCaptureSession.interruptionEndedNotification,
            object: session,
            queue: nil
        ) { [weak self] _ in
            self?.sessionQueue.async { [weak self] in
                guard let self, self.shouldBeRunning, !self.session.isRunning else { return }
                if RouteASpatialCaptureEngine.isExternalVoiceCallOrMeetingActive {
                    self.detachAudioInputOnQueue()
                }
                self.session.startRunning()
            }
        }
    }

    private func attachAudioInputIfAvailableOnQueue(insideConfig: Bool = false) {
        guard attachedAudioInput == nil,
              !RouteASpatialCaptureEngine.isExternalVoiceCallOrMeetingActive,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let audioDevice = AVCaptureDevice.default(for: .audio),
              let audioInput = try? AVCaptureDeviceInput(device: audioDevice) else { return }
        if !insideConfig { session.beginConfiguration() }
        if session.canAddInput(audioInput) {
            session.addInputWithNoConnections(audioInput)
            attachedAudioInput = audioInput
            if !session.outputs.contains(audioOutput), session.canAddOutput(audioOutput) {
                session.addOutputWithNoConnections(audioOutput)
            }
            if let audioPort = audioInput.ports(for: .audio, sourceDeviceType: nil, sourceDevicePosition: .unspecified).first {
                let conn = AVCaptureConnection(inputPorts: [audioPort], output: audioOutput)
                if session.canAddConnection(conn) {
                    conn.isEnabled = false // Keep mic DSP asleep while idle; enabled on recording start!
                    session.addConnection(conn)
                    attachedAudioConnection = conn
                }
            }
            audioOutput.setSampleBufferDelegate(self, queue: videoQueue)
        }
        if !insideConfig { session.commitConfiguration() }
    }

    private func detachAudioInputOnQueue(insideConfig: Bool = false) {
        guard attachedAudioInput != nil || attachedAudioConnection != nil else { return }
        if !insideConfig { session.beginConfiguration() }
        if let conn = attachedAudioConnection, session.connections.contains(conn) {
            session.removeConnection(conn)
        }
        attachedAudioConnection = nil
        if let existingInput = attachedAudioInput, session.inputs.contains(existingInput) {
            session.removeInput(existingInput)
        }
        attachedAudioInput = nil
        if !insideConfig { session.commitConfiguration() }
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
            ultraWidePreviewConnection = nil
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
                if session.canAddConnection(conn) {
                    session.addConnection(conn)
                }
            }
            if let uwPort {
                let conn = AVCaptureConnection(inputPorts: [uwPort], output: ultraWideOutput)
                if session.canAddConnection(conn) {
                    session.addConnection(conn)
                }
            }

            if let previewLayer = attachedPreviewLayer, let widePort {
                connectWidePreviewLayerOnQueue(previewLayer, to: widePort)
            }
            if let uwLayer = attachedUltraWidePreviewLayer, let uwPort {
                connectUltraWidePreviewLayerOnQueue(uwLayer, to: uwPort)
            }

            // Attach audio input at graph setup (with connection disabled while idle -> zero idle mic DSP)
            // UNLESS an external call/meeting owns voice audio (prevents preview freeze during meetings!).
            attachedAudioInput = nil
            attachedAudioConnection = nil
            if session.canAddOutput(audioOutput) {
                session.addOutputWithNoConnections(audioOutput)
                audioOutput.setSampleBufferDelegate(self, queue: videoQueue)
            }
            if !RouteASpatialCaptureEngine.isExternalVoiceCallOrMeetingActive {
                attachAudioInputIfAvailableOnQueue(insideConfig: true)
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
        self.targetCaptureFPS = profile.frameRate
        let chosenDims = try configureCamerasWithCostGuard(
            wideCamera: wideCamera,
            ultraWideCamera: ultraWideCamera,
            profile: profile
        )
        self.activeDimensions = chosenDims
        self.lastPowerState = nil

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

    /// Connects dedicated permanent Wide and Ultra-Wide `AVCaptureVideoPreviewLayer`s ONCE on `sessionQueue`.
    /// Switching between `.5×` (Ultra-Wide) and `1× / 2× / 3×` (Wide) then only flips `isHidden` on the
    /// Main Thread — ZERO `session.beginConfiguration()` graph rebuilds, ZERO freeze, ZERO SIGKILL!
    public func attachPreviewLayer(_ previewLayer: AVCaptureVideoPreviewLayer) {
        attachPreviewLayers(wideLayer: previewLayer, ultraWideLayer: nil)
    }

    public func attachPreviewLayers(
        wideLayer: AVCaptureVideoPreviewLayer,
        ultraWideLayer: AVCaptureVideoPreviewLayer?
    ) {
        if Thread.isMainThread {
            self.mainWidePreviewLayer = wideLayer
            self.mainUltraWidePreviewLayer = ultraWideLayer
            if wideLayer.session !== self.session {
                wideLayer.setSessionWithNoConnection(self.session)
            }
            if let uwLayer = ultraWideLayer, uwLayer.session !== self.session {
                uwLayer.setSessionWithNoConnection(self.session)
            }
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.attachedPreviewLayer = wideLayer
            self.attachedUltraWidePreviewLayer = ultraWideLayer
            guard self.widePreviewPort != nil || self.ultraWidePreviewPort != nil else { return }
            self.session.beginConfiguration()
            if let widePort = self.widePreviewPort {
                self.connectWidePreviewLayerOnQueue(wideLayer, to: widePort)
            }
            if let uwLayer = ultraWideLayer, let uwPort = self.ultraWidePreviewPort {
                self.connectUltraWidePreviewLayerOnQueue(uwLayer, to: uwPort)
            }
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

    private var isPreviewingUltraWide: Bool {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _isPreviewingUltraWide
        }
        set {
            stateLock.lock()
            _isPreviewingUltraWide = newValue
            stateLock.unlock()
        }
    }

    private var isSpatialRecordingActive: Bool {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _isSpatialRecordingActive
        }
        set {
            stateLock.lock()
            _isSpatialRecordingActive = newValue
            stateLock.unlock()
        }
    }

    private var lastRequestedZoomFactor: Double {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _lastRequestedZoomFactor
        }
        set {
            stateLock.lock()
            _lastRequestedZoomFactor = newValue
            stateLock.unlock()
        }
    }

    /// Thread-safe setter fed at 100Hz from `SpatialDynamicEISController` for stereo-locked Metal EIS.
    public func updateDynamicEIS(_ output: DynamicEISFrameOutput) {
        dynamicEISLock.lock()
        _latestDynamicEIS = output
        dynamicEISLock.unlock()
    }

    private func snapshotDynamicEIS() -> DynamicEISFrameOutput {
        dynamicEISLock.lock()
        defer { dynamicEISLock.unlock() }
        return _latestDynamicEIS
    }

    /// Non-blocking snapshot of the Ultra-Wide (f/2.2) camera's live ISO so `SpatialSafetyMonitor`
    /// can warn of right-eye HDR noise / binocular rivalry when Ultra-Wide ISO > 1000 for >= 2s.
    public func currentUltraWideISO() -> Double? {
        for input in session.inputs {
            guard let devInput = input as? AVCaptureDeviceInput,
                  devInput.device.deviceType == .builtInUltraWideCamera
            else { continue }
            let iso = Double(devInput.device.iso)
            if iso.isFinite, iso > 0 {
                return iso
            }
        }
        return nil
    }

    /// Synchronizes Ultra-Wide's white balance temperature & tint to match the Wide (Left eye) camera's
    /// live AWB measurement so side-lit scenes never suffer left/right color tint binocular rivalry.
    public func syncWideWhiteBalanceToUltraWide() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            var wideDevice: AVCaptureDevice?
            var uwDevice: AVCaptureDevice?
            for input in self.session.inputs {
                guard let dev = (input as? AVCaptureDeviceInput)?.device else { continue }
                if dev.deviceType == .builtInWideAngleCamera { wideDevice = dev }
                else if dev.deviceType == .builtInUltraWideCamera { uwDevice = dev }
            }
            guard let wide = wideDevice,
                  let uw = uwDevice,
                  uw.isWhiteBalanceModeSupported(.locked)
            else { return }
            let wideGains = wide.deviceWhiteBalanceGains
            guard wideGains.redGain >= 1.0, wideGains.greenGain >= 1.0, wideGains.blueGain >= 1.0 else { return }
            let wideTempTint = wide.temperatureAndTintValues(for: wideGains)
            let rawUWGains = uw.deviceWhiteBalanceGains(for: wideTempTint)
            let maxGain = uw.maxWhiteBalanceGain
            let safeUWGains = AVCaptureDevice.WhiteBalanceGains(
                redGain: min(max(rawUWGains.redGain, 1.0), maxGain),
                greenGain: min(max(rawUWGains.greenGain, 1.0), maxGain),
                blueGain: min(max(rawUWGains.blueGain, 1.0), maxGain)
            )
            do {
                try uw.lockForConfiguration()
                uw.setWhiteBalanceModeLocked(with: safeUWGains, completionHandler: nil)
                uw.unlockForConfiguration()
            } catch {
                // Best-effort stereo AWB alignment
            }
        }
    }

    /// Non-blocking snapshot of the Wide camera's live sharp autofocus `lensPosition` (`0.0...1.0`)
    /// so locking focus preserves the exact current focus distance and initializes the MF slider cleanly.
    public func currentWideLensPosition() -> Double? {
        for input in session.inputs {
            guard let devInput = input as? AVCaptureDeviceInput,
                  devInput.device.deviceType == .builtInWideAngleCamera
            else { continue }
            let pos = Double(devInput.device.lensPosition)
            if pos.isFinite, pos >= 0.0, pos <= 1.0 {
                return pos
            }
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
            if self.attachedUltraWidePreviewLayer === previewLayer {
                self.attachedUltraWidePreviewLayer = nil
            }
            var changed = false
            if let existing = self.previewConnection, self.session.connections.contains(existing) {
                if !changed { self.session.beginConfiguration(); changed = true }
                self.session.removeConnection(existing)
            }
            if let existingUW = self.ultraWidePreviewConnection, self.session.connections.contains(existingUW) {
                if !changed { self.session.beginConfiguration(); changed = true }
                self.session.removeConnection(existingUW)
            }
            if changed { self.session.commitConfiguration() }
            self.previewConnection = nil
            self.ultraWidePreviewConnection = nil
        }
    }

    private func connectWidePreviewLayerOnQueue(_ previewLayer: AVCaptureVideoPreviewLayer, to port: AVCaptureInput.Port) {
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

    private func connectUltraWidePreviewLayerOnQueue(_ previewLayer: AVCaptureVideoPreviewLayer, to port: AVCaptureInput.Port) {
        if let existing = ultraWidePreviewConnection {
            if session.connections.contains(existing) {
                session.removeConnection(existing)
            }
            ultraWidePreviewConnection = nil
        }
        guard previewLayer.session === session else { return }
        let conn = AVCaptureConnection(inputPort: port, videoPreviewLayer: previewLayer)
        if session.canAddConnection(conn) {
            if conn.isVideoRotationAngleSupported(desiredRotationAngle) {
                conn.videoRotationAngle = desiredRotationAngle
            }
            session.addConnection(conn)
            ultraWidePreviewConnection = conn
        }
    }

    /// Safe Idle Preview Power-Saving Gate for `AVCaptureMultiCamSession`:
    /// - Never disables video/preview connections or mutates active frame durations outside `beginConfiguration()`
    ///   (which can stall Apple's Multi-Cam `FigCaptureSession` to a black preview).
    /// - Safely gates microphone `audioOutput` DSP off while idle (eliminates idle mic power & orange mic dot).
    /// - Suppresses per-frame Watch / Vision `MainActor` callbacks on `videoQueue` when idle so CPU wakeups stay near zero.
    public func setIdlePowerSavingState(
        needsVideoData: Bool,
        needsStereoRightEye: Bool,
        needsAudio: Bool,
        previewingUltraWide: Bool
    ) {
        videoQueue.async { [weak self] in
            self?.isVideoFrameCallbackActive = needsVideoData
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let next = (needsVideoData, needsStereoRightEye, needsAudio, previewingUltraWide)
            if let prev = self.lastPowerState, prev == next {
                return
            }
            self.lastPowerState = next
            self.isPreviewingUltraWide = previewingUltraWide

            // Gate audio connection cleanly without mutating session inputs on idle/record transitions!
            // If an external call/meeting is active, keep audio disabled/detached so video never stalls.
            let effectiveNeedsAudio = (needsAudio || self.isSpatialRecordingActive)
                && !RouteASpatialCaptureEngine.isExternalVoiceCallOrMeetingActive
            if let audioConn = self.attachedAudioConnection ?? self.audioOutput.connection(with: .audio),
               audioConn.isEnabled != effectiveNeedsAudio {
                if effectiveNeedsAudio || self.videoQueue.sync(execute: { self.writer == nil }) {
                    audioConn.isEnabled = effectiveNeedsAudio
                }
            }
            // Always guarantee both preview connections stay enabled so 0.5x <-> 1x switches never black-screen!
            if let widePrev = self.previewConnection, !widePrev.isEnabled {
                widePrev.isEnabled = true
            }
            if let uwPrev = self.ultraWidePreviewConnection, !uwPrev.isEnabled {
                uwPrev.isEnabled = true
            }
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
            if let uwConn = self.ultraWidePreviewConnection, uwConn.isVideoRotationAngleSupported(angle) {
                uwConn.videoRotationAngle = angle
            }
        }
    }

    /// Converts a visible viewfinder normalized point (`0...1`) into exact hardware back-camera
    /// `AVCaptureDevice.focusPointOfInterest` / `exposurePointOfInterest` sensor coordinates.
    /// Uses Apple's `AVCaptureVideoPreviewLayer.captureDevicePointConverted(fromLayerPoint:)` when
    /// attached (exact match for `.resizeAspectFill`, zoom, and rotation), with mathematical fallback.
    @MainActor
    public func visiblePreviewNormalizedSensorRect(useUltraWide: Bool) -> CGRect? {
        let layer = useUltraWide ? (mainUltraWidePreviewLayer ?? mainWidePreviewLayer) : mainWidePreviewLayer
        guard let layer,
              layer.connection?.isActive == true,
              layer.bounds.width > 1,
              layer.bounds.height > 1 else { return nil }
        let p0 = layer.captureDevicePointConverted(fromLayerPoint: CGPoint(x: 0, y: 0))
        let p1 = layer.captureDevicePointConverted(fromLayerPoint: CGPoint(x: layer.bounds.width, y: layer.bounds.height))
        guard p0.x.isFinite, p0.y.isFinite, p1.x.isFinite, p1.y.isFinite else { return nil }
        let minX = max(0.0, min(p0.x, p1.x))
        let maxX = min(1.0, max(p0.x, p1.x))
        let minY = max(0.0, min(p0.y, p1.y))
        let maxY = min(1.0, max(p0.y, p1.y))
        guard maxX - minX > 0.05, maxY - minY > 0.05 else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    @MainActor
    public func captureDevicePoint(
        forViewfinderPoint point: NormalizedPoint,
        viewportSize: CGSize,
        previewRotationAngle: CGFloat,
        useUltraWide: Bool
    ) -> CGPoint {
        let layer = useUltraWide ? (mainUltraWidePreviewLayer ?? mainWidePreviewLayer) : mainWidePreviewLayer
        if let layer,
           layer.connection?.isActive == true,
           layer.bounds.width > 1,
           layer.bounds.height > 1 {
            let layerPt = CGPoint(
                x: CGFloat(point.x) * layer.bounds.width,
                y: CGFloat(point.y) * layer.bounds.height
            )
            let converted = layer.captureDevicePointConverted(fromLayerPoint: layerPt)
            if converted.x.isFinite && converted.y.isFinite {
                return CGPoint(
                    x: min(max(converted.x, 0.0), 1.0),
                    y: min(max(converted.y, 0.0), 1.0)
                )
            }
        }
        let vpAspect = viewportSize.height > 0 ? Double(viewportSize.width / viewportSize.height) : (9.0 / 19.5)
        let normAngle = ((Int(previewRotationAngle.rounded()) % 360) + 360) % 360
        let bufAspect = (normAngle == 90 || normAngle == 270) ? (9.0 / 16.0) : (16.0 / 9.0)
        let mapped = point.viewfinderToCaptureDevicePoint(
            previewRotationAngle: Double(previewRotationAngle),
            bufferAspect: bufAspect,
            viewportAspect: vpAspect
        )
        return CGPoint(x: mapped.x, y: mapped.y)
    }

    /// Immediately cancels any in-flight hardware zoom ramp (e.g. when user cancels tracking/Auto-Zoom).
    public func cancelActiveZoomRamp() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let devices = self.session.inputs.compactMap { ($0 as? AVCaptureDeviceInput)?.device }.filter { $0.hasMediaType(.video) }
            for device in devices where device.isRampingVideoZoom {
                do {
                    try device.lockForConfiguration()
                    device.cancelVideoZoomRamp()
                    device.unlockForConfiguration()
                } catch {}
            }
        }
    }

    /// Slow, silky cinema-dolly zoom ramp dedicated to opt-in Tracking Auto-Zoom (`rate ≈ 0.22–0.34` doublings/sec).
    /// Runs directly in the iPhone GPU/ISP at 60/120Hz without touching focus, exposure, WB, or torch!
    public func setCinemaAutoZoom(_ zoomFactor: Double, rampRate: Float = 0.24) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.isPreviewingUltraWide = (zoomFactor < 0.99)
            self.lastRequestedZoomFactor = zoomFactor
            let devices = self.session.inputs.compactMap { ($0 as? AVCaptureDeviceInput)?.device }.filter { $0.hasMediaType(.video) }
            for device in devices {
                let isUltraWide = device.deviceType == .builtInUltraWideCamera
                let rawTarget: CGFloat = (zoomFactor < 1.0)
                    ? (isUltraWide ? CGFloat(zoomFactor * 2.0) : 1.0)
                    : CGFloat(zoomFactor)
                let maxAllowed = min(device.activeFormat.videoMaxZoomFactor, 3.0)
                let targetZoom = max(1.0, min(rawTarget, maxAllowed))
                guard abs(device.videoZoomFactor - targetZoom) > 0.01 else { continue }
                do {
                    try device.lockForConfiguration()
                    if device.isRampingVideoZoom {
                        device.cancelVideoZoomRamp()
                    }
                    device.ramp(toVideoZoomFactor: targetZoom, withRate: max(0.15, min(rampRate, 4.0)))
                    device.unlockForConfiguration()
                } catch {}
            }
        }
    }

    /// Lightweight, zero-debounce hardware AF/AE ROI tracker for AI subject/object follow.
    /// Transient Apple Cinematic-style AF freeze during brief foreground occlusion:
    /// locks Wide + Ultra-Wide lenses at their current sharp `lensPosition` without shifting focus,
    /// then restores `.continuousAutoFocus` immediately on re-lock or timeout!
    public func setTransientOcclusionFocusFreeze(_ freeze: Bool) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let devices = self.session.inputs.compactMap { ($0 as? AVCaptureDeviceInput)?.device }.filter { $0.hasMediaType(.video) }
            for device in devices {
                do {
                    try device.lockForConfiguration()
                    defer { device.unlockForConfiguration() }
                    if freeze {
                        if device.isFocusModeSupported(.locked) {
                            device.focusMode = .locked
                        }
                    } else {
                        if device.isFocusModeSupported(.continuousAutoFocus) {
                            device.focusMode = .continuousAutoFocus
                        }
                    }
                } catch {
                    // Best-effort transient AF freeze
                }
            }
        }
    }

    /// Updates `focusPointOfInterest` + `exposurePointOfInterest` in exact sensor coordinates,
    /// disables sluggish smooth-AF ramp for instant depth pull (e.g. moving a cup closer/farther),
    /// and never touches zoom, WB, torch, or session graph.
    public func trackFocusAndExposure(
        atDevicePoint cgPoint: CGPoint,
        fastTrackingAF: Bool,
        forceImmediateFocus: Bool = false,
        lockFocus: Bool,
        lockExposure: Bool,
        isManualCinemaExposure: Bool
    ) {
        let clamped = CGPoint(
            x: min(max(cgPoint.x, 0.0), 1.0),
            y: min(max(cgPoint.y, 0.0), 1.0)
        )
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let devices = self.session.inputs.compactMap { ($0 as? AVCaptureDeviceInput)?.device }.filter { $0.hasMediaType(.video) }
            for device in devices {
                do {
                    try device.lockForConfiguration()
                    defer { device.unlockForConfiguration() }

                    device.isSubjectAreaChangeMonitoringEnabled = true
                    if !lockFocus {
                        if device.isAutoFocusRangeRestrictionSupported {
                            device.autoFocusRangeRestriction = .none
                        }
                        if device.isSmoothAutoFocusSupported {
                            device.isSmoothAutoFocusEnabled = !(fastTrackingAF || forceImmediateFocus)
                        }
                        if device.isFocusPointOfInterestSupported {
                            device.focusPointOfInterest = clamped
                        }
                        // Always stay in `.continuousAutoFocus` during tracking so stationary pinned targets
                        // never freeze focus or exposure if subject distance or room lighting changes!
                        if device.isFocusModeSupported(.continuousAutoFocus) {
                            device.focusMode = .continuousAutoFocus
                        } else if device.isFocusModeSupported(.autoFocus) {
                            device.focusMode = .autoFocus
                        }
                    }

                    if !lockExposure && !isManualCinemaExposure {
                        if device.isExposurePointOfInterestSupported {
                            device.exposurePointOfInterest = clamped
                        }
                        if device.isExposureModeSupported(.continuousAutoExposure) {
                            device.exposureMode = .continuousAutoExposure
                        } else if device.isExposureModeSupported(.autoExpose) {
                            device.exposureMode = .autoExpose
                        }
                    }
                } catch {
                    // Best-effort optical tracking update
                }
            }
        }
    }

    /// Applies real hardware Focus Lock, Exposure (Auto/EV or Blackmagic Cinema Manual Shutter + ISO),
    /// White Balance (Auto or Manual Kelvin + Tint), Torch, and Zoom (`0.5×–3.0×`) to BOTH back cameras.
    /// NEVER calls `session.beginConfiguration()` so rapid `.5 ↔ 1 ↔ 2 ↔ 3` switching never freezes!
    public func applyOpticalControls(
        focusPoint: NormalizedPoint,
        deviceFocusPoint: CGPoint? = nil,
        fastTrackingAF: Bool = false,
        explicitTapFocus: Bool = false,
        lockFocus: Bool,
        manualLensPosition: Double?,
        lockExposure: Bool,
        exposureBiasEV: Double,
        torchMode: TorchAssistMode,
        zoomFactor: Double = 1.0,
        animateZoom: Bool = true,
        cinema: CinemaProControlsState = CinemaProControlsState(),
        frameRate: Int = 30
    ) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.isPreviewingUltraWide = (zoomFactor < 0.99)
            self.lastRequestedZoomFactor = zoomFactor
            let devices = self.session.inputs.compactMap { ($0 as? AVCaptureDeviceInput)?.device }.filter { $0.hasMediaType(.video) }
            let cgPoint: CGPoint
            if let explicit = deviceFocusPoint {
                cgPoint = CGPoint(x: min(max(explicit.x, 0.0), 1.0), y: min(max(explicit.y, 0.0), 1.0))
            } else {
                let normAngle = ((Int(self.desiredRotationAngle.rounded()) % 360) + 360) % 360
                let bufAspect = (normAngle == 90 || normAngle == 270) ? (9.0 / 16.0) : (16.0 / 9.0)
                let mapped = focusPoint.viewfinderToCaptureDevicePoint(
                    previewRotationAngle: Double(self.desiredRotationAngle),
                    bufferAspect: bufAspect,
                    viewportAspect: bufAspect
                )
                cgPoint = CGPoint(x: mapped.x, y: mapped.y)
            }

            for device in devices {
                do {
                    try device.lockForConfiguration()
                    defer { device.unlockForConfiguration() }

                    device.isSubjectAreaChangeMonitoringEnabled = true

                    // 1. Focus Lock / Fixed Manual Lens Position (prevents focus hunting on tripod/still-life shots)
                    if lockFocus {
                        if let pos = manualLensPosition, device.isLockingFocusWithCustomLensPositionSupported {
                            let clamped = Float(min(max(pos, 0.0), 1.0))
                            device.setFocusModeLocked(lensPosition: clamped, completionHandler: nil)
                        } else if device.isFocusModeSupported(.locked) {
                            device.focusMode = .locked
                        }
                    } else {
                        if device.isAutoFocusRangeRestrictionSupported {
                            device.autoFocusRangeRestriction = .none
                        }
                        if device.isSmoothAutoFocusSupported {
                            device.isSmoothAutoFocusEnabled = !(fastTrackingAF || explicitTapFocus)
                        }
                        if device.isFocusPointOfInterestSupported {
                            device.focusPointOfInterest = cgPoint
                        }
                        // Explicit tap-to-focus uses `.autoFocus` (Apple AVCam standard) to force an immediate
                        // hardware PDAF sweep right onto `cgPoint`; scene movement later resets to continuous AF!
                        if explicitTapFocus && device.isFocusModeSupported(.autoFocus) {
                            device.focusMode = .autoFocus
                        } else if device.isFocusModeSupported(.continuousAutoFocus) {
                            device.focusMode = .continuousAutoFocus
                        } else if device.isFocusModeSupported(.autoFocus) {
                            device.focusMode = .autoFocus
                        }
                    }

                    // 2. Blackmagic Cinema Manual Shutter Angle + ISO OR Auto Exposure + EV Compensation
                    if cinema.isManualExposure,
                       let targetSeconds = cinema.shutterAngle.exposureDurationSeconds(forFrameRate: frameRate),
                       device.isExposureModeSupported(.custom) {
                        let minSec = CMTimeGetSeconds(device.activeFormat.minExposureDuration)
                        let frameCapSec = 1.0 / Double(max(frameRate, 24))
                        let maxSec = min(CMTimeGetSeconds(device.activeFormat.maxExposureDuration), frameCapSec)
                        let minISO = device.activeFormat.minISO
                        let maxISO = device.activeFormat.maxISO
                        if minSec.isFinite, maxSec.isFinite, maxSec >= minSec, minISO > 0, maxISO >= minISO {
                            let clampedSec = min(max(targetSeconds, minSec), maxSec)
                            let duration = CMTimeMakeWithSeconds(clampedSec, preferredTimescale: 1_000_000_000)
                            let clampedISO = min(max(Float(cinema.manualISO), minISO), maxISO)
                            device.setExposureModeCustom(duration: duration, iso: clampedISO, completionHandler: nil)
                        }
                    } else {
                        if lockExposure {
                            if device.isExposureModeSupported(.locked) {
                                device.exposureMode = .locked
                            }
                        } else {
                            if device.isExposurePointOfInterestSupported {
                                device.exposurePointOfInterest = cgPoint
                            }
                            if explicitTapFocus && device.isExposureModeSupported(.autoExpose) {
                                device.exposureMode = .autoExpose
                            } else if device.isExposureModeSupported(.continuousAutoExposure) {
                                device.exposureMode = .continuousAutoExposure
                            }
                        }
                        let clampedEV = Float(min(max(exposureBiasEV, Double(device.minExposureTargetBias)), Double(device.maxExposureTargetBias)))
                        device.setExposureTargetBias(clampedEV, completionHandler: nil)
                    }

                    // 3. Blackmagic Cinema White Balance (locked identically across both eyes when manual).
                    // In auto-WB Spatial 3D, keep Ultra-Wide synced to Wide rather than clobbering stereo AWB lock!
                    if cinema.isManualWhiteBalance {
                        if device.isLockingWhiteBalanceWithCustomDeviceGainsSupported,
                           device.isWhiteBalanceModeSupported(.locked) {
                            let tt = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(
                                temperature: Float(cinema.whiteBalanceKelvin),
                                tint: Float(cinema.whiteBalanceTint)
                            )
                            let rawGains = device.deviceWhiteBalanceGains(for: tt)
                            let maxGain = device.maxWhiteBalanceGain
                            let safeGains = AVCaptureDevice.WhiteBalanceGains(
                                redGain: min(max(rawGains.redGain, 1.0), maxGain),
                                greenGain: min(max(rawGains.greenGain, 1.0), maxGain),
                                blueGain: min(max(rawGains.blueGain, 1.0), maxGain)
                            )
                            device.setWhiteBalanceModeLocked(with: safeGains, completionHandler: nil)
                        } else if device.isWhiteBalanceModeSupported(.locked) {
                            device.whiteBalanceMode = .locked
                        }
                    } else if device.deviceType == .builtInWideAngleCamera,
                              device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance),
                              device.whiteBalanceMode != .continuousAutoWhiteBalance {
                        device.whiteBalanceMode = .continuousAutoWhiteBalance
                    } else if device.deviceType == .builtInUltraWideCamera,
                              !self.isSpatialRecordingActive,
                              device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance),
                              device.whiteBalanceMode != .continuousAutoWhiteBalance {
                        device.whiteBalanceMode = .continuousAutoWhiteBalance
                    }

                    // 4. Torch (Wide camera carries the flash LED)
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

                    // 5. Smooth Apple Camera-grade multi-lens zoom (0.5x Ultra-Wide, 1x / 2x / 3x synchronized Wide + Ultra-Wide)
                    // When recording Spatial 3D (10-bit HLG HDR YUV or BGRA) with manual zoom-in > 1.0x, split zoom
                    // across ISP + Metal EIS (`hardwareSensorZoom = max(1.0, userZoom / eisScale)`) so the user's
                    // manual zoom redundancy is harvested directly as FREE gyro-stabilization margin with zero extra crop!
                    let isUltraWide = device.deviceType == .builtInUltraWideCamera
                    let rawTarget: CGFloat
                    if zoomFactor < 1.0 {
                        rawTarget = isUltraWide ? CGFloat(zoomFactor * 2.0) : 1.0
                    } else if let rectifier = self.rectifier,
                              rectifier.supportsPixelFormat(self.negotiatedPixelFormat),
                              self.isSpatialRecordingActive {
                        let eisOut = self.snapshotDynamicEIS()
                        let split = SpatialZoomStabilizationSplit.resolve(
                            userZoomFactor: zoomFactor,
                            requiredEISScale: eisOut.cropScale
                        )
                        rawTarget = CGFloat(split.hardwareSensorZoom)
                    } else {
                        rawTarget = CGFloat(zoomFactor)
                    }
                    let maxAllowed = min(device.activeFormat.videoMaxZoomFactor, CGFloat(ViewfinderToolsState.zoomRange.upperBound))
                    let targetZoom = max(1.0, min(rawTarget, maxAllowed))
                    if abs(device.videoZoomFactor - targetZoom) > 0.005 {
                        if device.isRampingVideoZoom {
                            device.cancelVideoZoomRamp()
                        }
                        // Cinema-duration optical ramp for discrete stops (~260–420ms) and fast 22.0 ramp for pinch!
                        let delta = abs(device.videoZoomFactor - targetZoom)
                        if animateZoom && delta >= 0.02 {
                            let octaves = abs(log2(max(Double(targetZoom), 0.25) / max(Double(device.videoZoomFactor), 0.25)))
                            let duration = min(0.42, max(0.24, 0.22 + octaves * 0.08))
                            let cinemaRate = Float(max(1.8, min(10.0, octaves / duration)))
                            device.ramp(toVideoZoomFactor: targetZoom, withRate: cinemaRate)
                        } else if !animateZoom && delta >= 0.02 {
                            device.ramp(toVideoZoomFactor: targetZoom, withRate: 22.0)
                        } else {
                            device.videoZoomFactor = targetZoom
                        }
                    }
                } catch {
                    // Ignore transient lock failure while session transitions
                }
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
                if let self {
                    self.shouldBeRunning = true
                    if RouteASpatialCaptureEngine.isExternalVoiceCallOrMeetingActive {
                        self.detachAudioInputOnQueue()
                    }
                    if !self.session.isRunning {
                        self.session.startRunning()
                    }
                }
                continuation.resume()
            }
        }
    }

    public func stopRunning() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sessionQueue.async { [weak self] in
                if let self {
                    self.shouldBeRunning = false
                    if self.session.isRunning {
                        self.session.stopRunning()
                    }
                    self.detachAudioInputOnQueue()
                    // Rebuild cleanly if returning from Route A; Route B <-> Route B never calls stopRunning().
                    self.isGraphBuilt = false
                    self.clearCachedFrames()
                }
                continuation.resume()
            }
        }
        if Self.activeHardwareEngine === self {
            Self.activeHardwareEngine = nil
        }
    }

    /// Scrubs retained Wide / Ultra-Wide / Stereo pixel buffers from RAM (called on session stop / backgrounding for privacy).
    public func clearCachedFrames() {
        videoQueue.async { [weak self] in
            self?.latestWideFrame = nil
            self?.latestUltraWideFrame = nil
            self?.latestStereoPair = nil
        }
    }

    public func latestCapturedStereoBuffers() -> (CVPixelBuffer, CVPixelBuffer)? {
        guard session.isRunning else { return nil }
        return videoQueue.sync { latestStereoPair }
    }

    public func latestCapturedWideBuffer() -> CVPixelBuffer? {
        guard session.isRunning else { return nil }
        return videoQueue.sync { latestWideFrame?.buffer }
    }

    public func latestCapturedUltraWideBuffer() -> CVPixelBuffer? {
        guard session.isRunning else { return nil }
        return videoQueue.sync { latestUltraWideFrame?.buffer }
    }

    public func startRecording(
        to url: URL,
        profile: SpatialCaptureProfile,
        orientation: DeviceOrientation = .landscapeLeft,
        isSpatial3D: Bool? = nil
    ) throws {
        let isSpatial = isSpatial3D ?? orientation.isHorizontalStereoAligned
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
        let hasAttachedAudio = sessionQueue.sync { attachedAudioInput != nil }
        let canRecordAudio = hasAttachedAudio
            && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            && !RouteASpatialCaptureEngine.isExternalVoiceCallOrMeetingActive
        let newWriter = try MVHEVCSpatialWriter(
            outputURL: url,
            descriptor: descriptor,
            sourcePixelFormat: negotiatedPixelFormat,
            enableAudio: canRecordAudio,
            videoTransform: transform,
            isSpatial3D: isSpatial,
            isAppleLog: preferAppleLog
        )
        try newWriter.start()
        self.isSpatialRecordingActive = isSpatial
        // Immediately wake Wide, Ultra-Wide (if 3D), and on-demand Audio (skipped during active calls/meetings!)
        setIdlePowerSavingState(
            needsVideoData: true,
            needsStereoRightEye: isSpatial,
            needsAudio: canRecordAudio,
            previewingUltraWide: isPreviewingUltraWide
        )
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
        self.isSpatialRecordingActive = false
        let activeWriter: MVHEVCSpatialWriter? = videoQueue.sync {
            let current = self.writer
            self.writer = nil
            return current
        }
        // Restore hardware videoZoomFactor back to full user zoom after ending Spatial 3D zoom-split!
        let restoreZoom = lastRequestedZoomFactor
        if restoreZoom > 1.01 {
            sessionQueue.async { [weak self] in
                guard let self else { return }
                let devices = self.session.inputs.compactMap { ($0 as? AVCaptureDeviceInput)?.device }.filter { $0.hasMediaType(.video) }
                for device in devices {
                    let target = max(1.0, min(CGFloat(restoreZoom), min(device.activeFormat.videoMaxZoomFactor, CGFloat(ViewfinderToolsState.zoomRange.upperBound))))
                    guard abs(device.videoZoomFactor - target) > 0.005 else { continue }
                    do {
                        try device.lockForConfiguration()
                        device.videoZoomFactor = target
                        device.unlockForConfiguration()
                    } catch {}
                }
            }
        }
        guard let activeWriter else { return nil }
        return try await activeWriter.finish()
    }

    /// Best-effort synchronous stop used strictly on `UIApplication.willTerminateNotification`
    /// when the user swipes the app away mid-recording.
    @discardableResult
    public func stopRecordingSynchronously(timeoutSeconds: TimeInterval = 1.5) -> URL? {
        self.isSpatialRecordingActive = false
        let activeWriter: MVHEVCSpatialWriter? = videoQueue.sync {
            let current = self.writer
            self.writer = nil
            return current
        }
        return activeWriter?.finishSynchronously(timeoutSeconds: timeoutSeconds)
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
                self.maxUserZoomFactor = max(3.0, min(Double(wideCamera.activeFormat.videoMaxZoomFactor), ViewfinderToolsState.zoomRange.upperBound))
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

        if preferAppleLog && format.supportedColorSpaces.contains(.appleLog) {
            device.activeColorSpace = .appleLog
        } else if preferHDR10 && format.supportedColorSpaces.contains(.HLG_BT2020) {
            device.activeColorSpace = .HLG_BT2020
        } else if preferHDR10 && format.isVideoHDRSupported {
            device.automaticallyAdjustsVideoHDREnabled = false
            device.isVideoHDREnabled = true
        } else {
            // Explicitly clear HDR flag when switching to SDR so highlights never stay in stale HDR state!
            device.automaticallyAdjustsVideoHDREnabled = false
            if format.isVideoHDRSupported {
                device.isVideoHDREnabled = false
            }
            if format.supportedColorSpaces.contains(.P3_D65) {
                device.activeColorSpace = .P3_D65
            } else if format.supportedColorSpaces.contains(.sRGB) {
                device.activeColorSpace = .sRGB
            }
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
            if isBlowWakeCallbackEnabled, let blowCallback = onAudioSamplesForBlowWake,
               let extracted = Self.extractMonoFloatSamples(from: sampleBuffer) {
                blowCallback(extracted.samples, extracted.sampleRate)
            }
            if let callback = onAudioLevelSampled {
                let now = Date().timeIntervalSinceReferenceDate
                if now - lastAudioMeterTimestamp >= 0.10 {
                    lastAudioMeterTimestamp = now
                    if let dB = Self.computeAudioPeakDB(from: sampleBuffer) {
                        callback(dB)
                    }
                }
            }
            return
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        if output === wideOutput {
            wideFramesReceived += 1
            latestWideFrame = (pixelBuffer, pts)
            if isVideoFrameCallbackActive && !isPreviewingUltraWide {
                onPreviewBufferForWatch?(pixelBuffer)
                onPreviewStereoPairForVision?(pixelBuffer, latestUltraWideFrame?.buffer)
            }
            // When recording standard 2D Portrait video at >= 1x, append Wide frames directly
            if let activeWriter = writer, !activeWriter.isSpatial3D, !isPreviewingUltraWide {
                activeWriter.append2DFrame(pixelBuffer: pixelBuffer, presentationTime: pts)
                return
            }
        } else if output === ultraWideOutput {
            ultraWideFramesReceived += 1
            latestUltraWideFrame = (pixelBuffer, pts)
            if isVideoFrameCallbackActive && isPreviewingUltraWide {
                onPreviewBufferForWatch?(pixelBuffer)
                onPreviewStereoPairForVision?(pixelBuffer, nil)
            }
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

        var stabilizedLeft = leftBuffer
        var rectifiedRight = rawRightBuffer
        if let writer,
           !writer.isPaused,
           let rectifier,
           let pooledRight = writer.makeReusablePixelBuffer() {
            let rightFmt = CVPixelBufferGetPixelFormatType(rawRightBuffer)
            let pooledRightFmt = CVPixelBufferGetPixelFormatType(pooledRight)
            if rectifier.supportsPixelFormat(rightFmt), rightFmt == pooledRightFmt {
                let eisOutput = snapshotDynamicEIS()
                let leftFmt = CVPixelBufferGetPixelFormatType(leftBuffer)
                if eisOutput.cropScale > 1.005,
                   rectifier.supportsPixelFormat(leftFmt),
                   let pooledLeft = writer.makeReusablePixelBuffer(),
                   leftFmt == CVPixelBufferGetPixelFormatType(pooledLeft),
                   rectifier.rectifyStereoPairWithDynamicEIS(
                       leftBuffer: leftBuffer,
                       destinationLeftBuffer: pooledLeft,
                       ultraWideBuffer: rawRightBuffer,
                       destinationRightBuffer: pooledRight,
                       calibration: calibration,
                       eisOutput: eisOutput
                   ) {
                    stabilizedLeft = pooledLeft
                    rectifiedRight = pooledRight
                } else if rectifier.rectifyRightEye(
                    ultraWideBuffer: rawRightBuffer,
                    destinationBuffer: pooledRight,
                    calibration: calibration,
                    eisOutput: eisOutput
                ) {
                    rectifiedRight = pooledRight
                }
            }
        }

        writer?.appendStereoFrame(
            leftPixelBuffer: stabilizedLeft,
            rightPixelBuffer: rectifiedRight,
            presentationTime: left.pts
        )

        latestStereoPair = (stabilizedLeft, rectifiedRight)
        onFramePairCaptured?(stabilizedLeft, rectifiedRight)
    }

    /// Lightweight PCM peak meter (`-60...0 dBFS`) for Blackmagic-style live audio monitoring.
    private static func computeAudioPeakDB(from sampleBuffer: CMSampleBuffer) -> Double? {
        var blockBuffer: CMBlockBuffer?
        var audioBufferList = AudioBufferList()
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: &audioBufferList,
            bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr, let data = audioBufferList.mBuffers.mData else { return nil }
        let sampleCount = Int(audioBufferList.mBuffers.mDataByteSize) / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return nil }
        let samples = data.bindMemory(to: Int16.self, capacity: sampleCount)
        let strideStep = max(1, sampleCount / 64)
        var peak: Int32 = 0
        var i = 0
        while i < sampleCount {
            let v = abs(Int32(samples[i]))
            if v > peak { peak = v }
            i += strideStep
        }
        guard peak > 0 else { return -60.0 }
        let normalized = Double(peak) / Double(Int16.max)
        return max(-60.0, min(0.0, 20.0 * log10(normalized)))
    }

    /// Extracts normalized mono Float PCM samples (`[-1, 1]`) + sample rate for opt-in blow-to-wake DSP.
    public static func extractMonoFloatSamples(from sampleBuffer: CMSampleBuffer) -> (samples: [Float], sampleRate: Double)? {
        guard let desc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(desc) else { return nil }
        let asbd = asbdPtr.pointee
        let sampleRate = asbd.mSampleRate > 1000 ? asbd.mSampleRate : 48_000.0
        var blockBuffer: CMBlockBuffer?
        var audioBufferList = AudioBufferList()
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: &audioBufferList,
            bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr, let data = audioBufferList.mBuffers.mData else { return nil }
        let bytes = Int(audioBufferList.mBuffers.mDataByteSize)
        guard bytes > 0 else { return nil }
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let channels = max(1, Int(asbd.mChannelsPerFrame))
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let step = isNonInterleaved ? 1 : channels

        if isFloat && asbd.mBitsPerChannel == 32 {
            let count = bytes / MemoryLayout<Float>.size
            guard count > 0 else { return nil }
            let ptr = data.bindMemory(to: Float.self, capacity: count)
            var out: [Float] = []
            out.reserveCapacity(count / step)
            var i = 0
            while i < count {
                out.append(ptr[i])
                i += step
            }
            return (out, sampleRate)
        } else if asbd.mBitsPerChannel == 16 {
            let count = bytes / MemoryLayout<Int16>.size
            guard count > 0 else { return nil }
            let ptr = data.bindMemory(to: Int16.self, capacity: count)
            let inv = Float(1.0 / Double(Int16.max))
            var out: [Float] = []
            out.reserveCapacity(count / step)
            var i = 0
            while i < count {
                out.append(Float(ptr[i]) * inv)
                i += step
            }
            return (out, sampleRate)
        }
        return nil
    }
}
