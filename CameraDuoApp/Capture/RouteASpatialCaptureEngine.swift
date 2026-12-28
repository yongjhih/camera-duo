import AVFoundation
import Foundation
import CameraDuoCore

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
    private let sessionQueue = DispatchQueue(label: "dev.cameraduo.routea.session")
    private let videoQueue = DispatchQueue(label: "dev.cameraduo.routea.video", qos: .userInitiated)
    private let movieOutput = AVCaptureMovieFileOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private let audioDataOutput = AVCaptureAudioDataOutput()
    private var attachedAudioInput: AVCaptureDeviceInput?
    private var shouldBeRunning: Bool = false
    private var activeStereoPhotoDelegate: StereoConstituentPhotoDelegate?
    private weak var mainPreviewLayer: AVCaptureVideoPreviewLayer?
    private var previewRotationAngle: CGFloat = 90
    /// Default to Landscape (`0°` = `1920×1080`) so Apple's native Spatial Video pipeline is pre-aligned
    /// from launch and Portrait ↔ Landscape rotation NEVER reallocates `movieOutput` buffers!
    private var recordingRotationAngle: CGFloat = 0
    private var completionHandler: ((Result<URL, Error>) -> Void)?
    private var pendingOutputURL: URL?
    private var isVisionFrameCallbackEnabled: Bool = false
    private var isBlowWakeCallbackEnabled: Bool = false
    private var desiredSpatialVideoEnabled: Bool = false
    private var latestVideoBuffer: CVPixelBuffer?
    private var postReconfigFramesRemaining: Int = 0
    private var onPostReconfigFrameReady: (() -> Void)?
    public var onPostSpatialResetReady: (@Sendable () -> Void)?

    /// Opt-in PCM mono samples forwarded on `videoQueue` ONLY when blow-to-wake is enabled during blackout.
    public var onAudioSamplesForBlowWake: (([Float], Double) -> Void)?

    /// Live diagnostic snapshot of whether Apple's native spatial capture (`AVCaptureMovieFileOutput`)
    /// actually activated on the current Dual-Wide session (used by hardware tests & diagnostics).
    public private(set) var isSpatialCaptureSupportedNow: Bool = false
    public private(set) var isSpatialCaptureEnabledNow: Bool = false
    public private(set) var maxUserZoomFactor: Double = ViewfinderToolsState.zoomRange.upperBound
    public private(set) var isSpatialPhotoSupportedNow: Bool = false
    public private(set) var activeVideoStabilizationModeRaw: Int = 0
    public private(set) var spatialDiagnosticsNote: String = ""

    /// Live preview pixel buffer delivered on `videoQueue` when Cinematic subject tracking is enabled
    /// in Route A Apple Native Spatial mode (zero idle cost when tracking is OFF).
    public var onPreviewBufferForVision: ((CVPixelBuffer) -> Void)?
    /// Live preview pixel buffer delivered on `videoQueue` for Apple Watch remote preview.
    public var onPreviewBufferForWatch: ((CVPixelBuffer) -> Void)?

    /// True whenever a phone call or VoIP meeting (Google Meet, Zoom, Teams, FaceTime, LINE)
    /// owns iOS voice communication audio. Touching the microphone while this is true stalls
    /// `AVCaptureSession` with `.audioDeviceInUseByAnotherClient`, freezing the camera preview.
    public static var isExternalVoiceCallOrMeetingActive: Bool {
        AVAudioSession.sharedInstance().secondaryAudioShouldBeSilencedHint
    }

    public override init() {
        super.init()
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
                    // Drop audio input immediately so live video preview keeps running during meetings/calls!
                    self.detachAudioInputOnQueue(insideConfig: false)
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
                if Self.isExternalVoiceCallOrMeetingActive {
                    self.detachAudioInputOnQueue(insideConfig: false)
                }
                self.session.startRunning()
            }
        }
        NotificationCenter.default.addObserver(
            forName: .AVCaptureSessionRuntimeError,
            object: session,
            queue: nil
        ) { [weak self] _ in
            self?.sessionQueue.async { [weak self] in
                guard let self, self.shouldBeRunning, !self.session.isRunning else { return }
                if Self.isExternalVoiceCallOrMeetingActive {
                    self.detachAudioInputOnQueue(insideConfig: false)
                }
                self.session.startRunning()
            }
        }
    }

    private func attachAudioInputIfAvailableOnQueue(insideConfig: Bool) {
        guard attachedAudioInput == nil,
              !Self.isExternalVoiceCallOrMeetingActive,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let audioDevice = AVCaptureDevice.default(for: .audio),
              let audioInput = try? AVCaptureDeviceInput(device: audioDevice) else { return }
        if !insideConfig { session.beginConfiguration() }
        session.usesApplicationAudioSession = true
        session.automaticallyConfiguresApplicationAudioSession = true
        if session.canAddInput(audioInput) {
            session.addInput(audioInput)
            attachedAudioInput = audioInput
        }
        if !insideConfig { session.commitConfiguration() }
    }

    private func detachAudioInputOnQueue(insideConfig: Bool) {
        let existing = attachedAudioInput
        guard existing != nil || session.usesApplicationAudioSession else { return }
        if !insideConfig { session.beginConfiguration() }
        if let existing, session.inputs.contains(existing) {
            session.removeInput(existing)
        }
        attachedAudioInput = nil
        session.usesApplicationAudioSession = false
        if !insideConfig { session.commitConfiguration() }
    }

    public static var isRuntimeSupported: Bool {
        #if compiler(>=6.0)
        if #available(iOS 18.0, *) {
            return true
        }
        #endif
        return false
    }

    public func configure(profile: SpatialCaptureProfile, enableSpatialVideo: Bool = true) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sessionQueue.async { [weak self] in
                guard let self else {
                    continuation.resume()
                    return
                }
                do {
                    self.desiredSpatialVideoEnabled = enableSpatialVideo
                    try self.configureOnQueue(profile: profile, enableSpatialVideo: enableSpatialVideo)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Computes a silky cinema-grade `AVCaptureDevice.ramp(toVideoZoomFactor:withRate:)` rate
    /// (in octaves/sec) so both small steps (`2x -> 3x`) and wide sweeps (`3x -> 0.5x`) glide smoothly
    /// (~260–420ms) instead of snapping in 4 frames.
    private static func cinemaOpticalRampRate(from current: CGFloat, to target: CGFloat) -> Float {
        let safeCurrent = max(Double(current), 0.25)
        let safeTarget = max(Double(target), 0.25)
        let octaves = abs(log2(safeTarget / safeCurrent))
        guard octaves > 0.01 else { return 4.0 }
        let targetDuration = min(0.42, max(0.24, 0.22 + octaves * 0.08))
        return Float(max(1.8, min(10.0, octaves / targetDuration)))
    }

    /// Smoothly ramps the live Dual-Wide hardware optical zoom right now (zero debounce)
    /// so cross-focal-length transitions (`3x -> 1x` or `0.5x -> 1x`) happen LIVE before any
    /// `isSpatialVideoCaptureEnabled` handoff!
    public func rampZoomImmediately(to userZoomFactor: Double, rate: Float? = nil) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let devices = self.session.inputs.compactMap { ($0 as? AVCaptureDeviceInput)?.device }.filter { $0.hasMediaType(.video) }
            for device in devices {
                let switchOver = device.virtualDeviceSwitchOverVideoZoomFactors.first?.doubleValue ?? 1.0
                let mappedZoom = userZoomFactor * switchOver
                let maxAllowed = min(
                    device.maxAvailableVideoZoomFactor,
                    device.activeFormat.videoMaxZoomFactor,
                    CGFloat(ViewfinderToolsState.zoomRange.upperBound * switchOver)
                )
                let clamped = max(device.minAvailableVideoZoomFactor, min(CGFloat(mappedZoom), maxAllowed))
                guard abs(device.videoZoomFactor - clamped) > 0.005 else { continue }
                do {
                    try device.lockForConfiguration()
                    if device.isRampingVideoZoom {
                        device.cancelVideoZoomRamp()
                    }
                    let chosenRate = rate ?? Self.cinemaOpticalRampRate(from: device.videoZoomFactor, to: clamped)
                    device.ramp(toVideoZoomFactor: clamped, withRate: max(1.5, min(chosenRate, 24.0)))
                    device.unlockForConfiguration()
                } catch {}
            }
        }
    }

    /// Toggles `movieOutput.isSpatialVideoCaptureEnabled` dynamically at MATCHED `1.0x` FOV
    /// (zero double-exposure ghosting!) and fires `onLiveFrameReady` once fresh post-reconfig frames flow.
    public func setSpatialVideoEnabled(
        _ enabled: Bool,
        restoreZoomFactor: Double = 1.0,
        onLiveFrameReady: (@Sendable () -> Void)? = nil
    ) {
        sessionQueue.async { [weak self] in
            guard let self else {
                onLiveFrameReady?()
                return
            }
            self.desiredSpatialVideoEnabled = enabled
            #if compiler(>=6.0)
            guard #available(iOS 18.0, *), !self.movieOutput.isRecording else {
                onLiveFrameReady?()
                return
            }
            let target = enabled && self.movieOutput.isSpatialVideoCaptureSupported
            guard self.movieOutput.isSpatialVideoCaptureEnabled != target else {
                onLiveFrameReady?()
                return
            }
            self.session.beginConfiguration()
            self.movieOutput.isSpatialVideoCaptureEnabled = target
            self.session.commitConfiguration()
            self.isSpatialCaptureSupportedNow = self.movieOutput.isSpatialVideoCaptureSupported
            self.isSpatialCaptureEnabledNow = self.movieOutput.isSpatialVideoCaptureEnabled

            let finishAndOptionalRamp: @Sendable () -> Void = { [weak self] in
                onLiveFrameReady?()
                // After the matching 1.0x snapshot dismisses, smoothly ramp LIVE optical zoom to the user's target!
                if !target, abs(restoreZoomFactor - 1.0) > 0.01 {
                    self?.rampZoomImmediately(to: restoreZoomFactor)
                }
            }

            if self.session.outputs.contains(self.videoOutput) && self.session.isRunning {
                self.videoQueue.async { [weak self] in
                    self?.postReconfigFramesRemaining = 1
                    self?.onPostReconfigFrameReady = finishAndOptionalRamp
                }
            } else {
                finishAndOptionalRamp()
            }
            #else
            onLiveFrameReady?()
            #endif
        }
    }

    private func configureOnQueue(profile: SpatialCaptureProfile, enableSpatialVideo: Bool) throws {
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

        let spatialFormats = dualWide.formats.filter { $0.isSpatialVideoCaptureSupported }
        guard let spatialFormat = Self.bestSpatialFormat(
            from: spatialFormats,
            dimensions: profile.dimensions,
            fps: profile.frameRate,
            preferHDR: profile.hdrMode.isHDR
        ) else {
            throw RouteACaptureError.spatialFormatUnavailable
        }

        session.beginConfiguration()
        session.sessionPreset = .inputPriority
        // Never touch AVAudioSession or attach microphone during idle preview (matches Apple Native Camera):
        // prevents preview freezes during Google Meet / Zoom / FaceTime / Phone calls and never pauses music!
        session.usesApplicationAudioSession = false
        attachedAudioInput = nil

        for input in session.inputs { session.removeInput(input) }
        for output in session.outputs { session.removeOutput(output) }

        let videoInput = try AVCaptureDeviceInput(device: dualWide)
        if session.canAddInput(videoInput) {
            session.addInput(videoInput)
        }

        if session.canAddOutput(movieOutput) {
            session.addOutput(movieOutput)
            // Crash- & swipe-kill-proof 2-second QuickTime fragment commits (down from Apple's 10s default)
            // so even an instant swipe-away or power loss preserves up to the last 2 seconds cleanly on disk!
            movieOutput.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        }

        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
        }

        // Attach native-format YUV video data output (nil videoSettings = zero forced BGRA tone-map conversion!)
        // so Apple Cinematic tracking (`CNObjectTracker + ViTTrack`) & tracked AF/AE work cleanly on Route A.
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = nil
        if session.canAddOutput(videoOutput) {
            session.addOutput(videoOutput)
            videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
        }

        // Attach opt-in audio data output (disabled by default -> zero idle mic overhead & zero impact on Spatial Video!)
        if session.canAddOutput(audioDataOutput) {
            session.addOutput(audioDataOutput)
            audioDataOutput.setSampleBufferDelegate(self, queue: videoQueue)
            audioDataOutput.connection(with: .audio)?.isEnabled = false
        }

        // Configure Dual-Wide format AFTER inputs/outputs are attached and sessionPreset is `.inputPriority`
        // so adding outputs can never reset `activeFormat` away from the spatial-capable format!
        var supportsConstituentSwitching = false
        try dualWide.lockForConfiguration()
        do {
            defer { dualWide.unlockForConfiguration() }
            dualWide.activeVideoMinFrameDuration = .invalid
            dualWide.activeVideoMaxFrameDuration = .invalid
            dualWide.activeFormat = spatialFormat

            // Explicitly lock SDR color space (.P3_D65 / .sRGB) when !preferHDR so iPhone 15 Pro never leaves
            // a 10-bit HLG format un-tonemapped (which blows out highlights / overexposes the viewfinder!).
            // On 8-bit SDR formats (no HLG_BT2020), enable Apple's automatic sensor-level Video HDR highlight roll-off.
            if profile.hdrMode.isHDR && spatialFormat.supportedColorSpaces.contains(.HLG_BT2020) {
                dualWide.activeColorSpace = .HLG_BT2020
            } else {
                dualWide.automaticallyAdjustsVideoHDREnabled = false
                if spatialFormat.supportedColorSpaces.contains(.P3_D65) {
                    dualWide.activeColorSpace = .P3_D65
                } else if spatialFormat.supportedColorSpaces.contains(.sRGB) {
                    dualWide.activeColorSpace = .sRGB
                }
                if !spatialFormat.supportedColorSpaces.contains(.HLG_BT2020), spatialFormat.isVideoHDRSupported {
                    dualWide.automaticallyAdjustsVideoHDREnabled = true
                }
            }

            // Reset clean center-weighted continuous AE / AWB / 0.0 EV on session configure
            if dualWide.isExposurePointOfInterestSupported {
                dualWide.exposurePointOfInterest = CGPoint(x: 0.5, y: 0.5)
            }
            if dualWide.isExposureModeSupported(.continuousAutoExposure) {
                dualWide.exposureMode = .continuousAutoExposure
            }
            dualWide.setExposureTargetBias(0.0, completionHandler: nil)
            if dualWide.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                dualWide.whiteBalanceMode = .continuousAutoWhiteBalance
            }

            // Initialize Dual-Wide zoom cleanly to 1x Wide switchover on configure so the first
            // optical control sync never triggers an unexpected 1.0 -> 2.0 zoom jump!
            let initSwitchOver = dualWide.virtualDeviceSwitchOverVideoZoomFactors.first?.doubleValue ?? 1.0
            let hwMaxZoom = Double(min(dualWide.maxAvailableVideoZoomFactor, dualWide.activeFormat.videoMaxZoomFactor)) / max(initSwitchOver, 1.0)
            self.maxUserZoomFactor = max(3.0, min(hwMaxZoom, ViewfinderToolsState.zoomRange.upperBound))
            let initZoom = max(dualWide.minAvailableVideoZoomFactor, min(CGFloat(initSwitchOver), dualWide.maxAvailableVideoZoomFactor))
            if abs(dualWide.videoZoomFactor - initZoom) > 0.005 {
                dualWide.videoZoomFactor = initZoom
            }

            // Prevent Auto-Macro / close-subject Wide <-> Ultra-Wide constituent lens jumps!
            // Wide and Ultra-Wide are 19.2 mm apart horizontally; automatic focus-distance or exposure
            // fallback lens switching causes an instant horizontal shift & perspective angle jump
            // whenever a close target enters or exits the frame.
            // Using `.restricted` with `[]` (`.none`) disallows all fallback switching (including on
            // tracked AF/AE updates) while still allowing explicit zoom-factor changes.
            supportsConstituentSwitching = dualWide.primaryConstituentDeviceSwitchingBehavior != .unsupported
            if supportsConstituentSwitching {
                // Allow explicit user zoom (`0.5× <-> 1×–3×`) while still blocking Auto-Macro / close-focus / low-light jumps!
                dualWide.setPrimaryConstituentDeviceSwitchingBehavior(
                    .restricted,
                    restrictedSwitchingBehaviorConditions: [.videoZoomChanged]
                )
            }

            let targetFPS = Float64(profile.frameRate)
            if let range = dualWide.activeFormat.videoSupportedFrameRateRanges.first(where: { $0.minFrameRate <= targetFPS && targetFPS <= $0.maxFrameRate }) {
                let duration = abs(targetFPS - range.maxFrameRate) < 0.01
                    ? range.minFrameDuration
                    : CMTime(value: 1, timescale: CMTimeScale(profile.frameRate))
                dualWide.activeVideoMinFrameDuration = duration
                dualWide.activeVideoMaxFrameDuration = duration
            }
        }

        if supportsConstituentSwitching,
           movieOutput.isPrimaryConstituentDeviceSwitchingBehaviorForRecordingEnabled {
            movieOutput.setPrimaryConstituentDeviceSwitchingBehaviorForRecording(
                .restricted,
                restrictedSwitchingBehaviorConditions: [.videoZoomChanged]
            )
        }

        // Apple SDK Requirement (`AVCaptureFileOutput.h` — `spatialVideoCaptureSupported`):
        // Condition (1): `activeFormat.isSpatialVideoCaptureSupported == true`
        // Condition (2): `movieOutput.connection(with: .video).activeVideoStabilizationMode` MUST be
        // `.cinematic`, `.cinematicExtended`, or `.cinematicExtendedEnhanced` (NOT `.standard`!).
        if let connection = movieOutput.connection(with: .video), connection.isVideoStabilizationSupported {
            if spatialFormat.isVideoStabilizationModeSupported(.cinematicExtendedEnhanced) {
                connection.preferredVideoStabilizationMode = .cinematicExtendedEnhanced
            } else if spatialFormat.isVideoStabilizationModeSupported(.cinematicExtended) {
                connection.preferredVideoStabilizationMode = .cinematicExtended
            } else if spatialFormat.isVideoStabilizationModeSupported(.cinematic) {
                connection.preferredVideoStabilizationMode = .cinematic
            } else {
                connection.preferredVideoStabilizationMode = .auto
            }
            if connection.isVideoRotationAngleSupported(recordingRotationAngle),
               connection.videoRotationAngle != recordingRotationAngle {
                connection.videoRotationAngle = recordingRotationAngle
            }
        }

        // Commit Pass 1 so AVFoundation resolves `connection.activeVideoStabilizationMode`
        // before querying `movieOutput.isSpatialVideoCaptureSupported`!
        session.commitConfiguration()

        // Pass 2: Activate Apple native Spatial Video (MV-HEVC) capture once cinematic stabilization is active!
        session.beginConfiguration()
        var spatialSupported = movieOutput.isSpatialVideoCaptureSupported
        if !spatialSupported, session.outputs.contains(photoOutput) {
            // Never sacrifice native Spatial Video if photoOutput competes with spatial stabilization negotiation
            session.removeOutput(photoOutput)
            session.commitConfiguration()
            session.beginConfiguration()
            spatialSupported = movieOutput.isSpatialVideoCaptureSupported
        }
        if !spatialSupported, session.outputs.contains(videoOutput) {
            // Diagnostic fallback: if AVCaptureVideoDataOutput prevented spatial stabilization negotiation,
            // verify whether removing it unlocks spatial capture (never silently record 2D!).
            session.removeOutput(videoOutput)
            session.commitConfiguration()
            session.beginConfiguration()
            spatialSupported = movieOutput.isSpatialVideoCaptureSupported
            spatialDiagnosticsNote = "removedVideoOutputToUnlockSpatial=\(spatialSupported)"
        }
        if session.outputs.contains(photoOutput) {
            if photoOutput.isVirtualDeviceConstituentPhotoDeliverySupported {
                photoOutput.isVirtualDeviceConstituentPhotoDeliveryEnabled = true
            }
            isSpatialPhotoSupportedNow = photoOutput.isVirtualDeviceConstituentPhotoDeliveryEnabled
        } else {
            isSpatialPhotoSupportedNow = false
        }
        if spatialSupported {
            movieOutput.isSpatialVideoCaptureEnabled = enableSpatialVideo
        }
        if let connection = movieOutput.connection(with: .video) {
            activeVideoStabilizationModeRaw = connection.activeVideoStabilizationMode.rawValue
            // Do NOT blindly overwrite codec/output settings with plain 2D `.hevc` when spatial MV-HEVC is enabled,
            // unless bitrate override preserves spatial encoding — start with Apple's native MV-HEVC settings when spatial!
            if !movieOutput.isSpatialVideoCaptureEnabled, movieOutput.availableVideoCodecTypes.contains(.hevc) {
                let customSettings: [String: Any] = [
                    AVVideoCodecKey: AVVideoCodecType.hevc,
                    AVVideoCompressionPropertiesKey: [
                        AVVideoAverageBitRateKey: Int(profile.targetBitrateMbps * 1_000_000.0)
                    ]
                ]
                movieOutput.setOutputSettings(customSettings, for: connection)
            }
        }
        session.commitConfiguration()

        isSpatialCaptureSupportedNow = movieOutput.isSpatialVideoCaptureSupported
        isSpatialCaptureEnabledNow = movieOutput.isSpatialVideoCaptureEnabled
        if spatialDiagnosticsNote.isEmpty {
            let activeStab = movieOutput.connection(with: .video)?.activeVideoStabilizationMode.rawValue ?? -1
            let prefStab = movieOutput.connection(with: .video)?.preferredVideoStabilizationMode.rawValue ?? -1
            spatialDiagnosticsNote = "fmtSpatial=\(dualWide.activeFormat.isSpatialVideoCaptureSupported) prefStab=\(prefStab) activeStab=\(activeStab) movieSupported=\(isSpatialCaptureSupportedNow) movieEnabled=\(isSpatialCaptureEnabledNow) hasVideoOut=\(session.outputs.contains(videoOutput))"
        }
        let rotAngle = previewRotationAngle
        DispatchQueue.main.async { [weak self] in
            guard let self, let conn = self.mainPreviewLayer?.connection else { return }
            if conn.isVideoRotationAngleSupported(rotAngle) {
                conn.videoRotationAngle = rotAngle
            }
        }
        #else
        throw RouteACaptureError.requiresIOS18
        #endif
    }

    private static func bestSpatialFormat(
        from formats: [AVCaptureDevice.Format],
        dimensions: VideoDimensions,
        fps: Int,
        preferHDR: Bool
    ) -> AVCaptureDevice.Format? {
        guard !formats.isEmpty else { return nil }
        let targetW = Int32(dimensions.width)
        let targetH = Int32(dimensions.height)
        let targetFPS = Float64(fps)

        let matchingSizeAndFPS = formats.filter { fmt in
            let dims = CMVideoFormatDescriptionGetDimensions(fmt.formatDescription)
            let matchesSize = dims.width == targetW && dims.height == targetH
            let matchesFPS = fmt.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= targetFPS && targetFPS <= $0.maxFrameRate
            }
            return matchesSize && matchesFPS
        }
        let pool = matchingSizeAndFPS.isEmpty ? formats : matchingSizeAndFPS

        if preferHDR {
            if let hlg = pool.first(where: { fmt in
                let sub = CMFormatDescriptionGetMediaSubType(fmt.formatDescription)
                return sub == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                    && fmt.supportedColorSpaces.contains(.HLG_BT2020)
            }) {
                return hlg
            }
        } else {
            // Strictly prefer 8-bit SDR YUV (420v / 420f) so iPhone 15 Pro never feeds un-tonemapped 10-bit HLG into SDR!
            if let sdr8 = pool.first(where: { fmt in
                let sub = CMFormatDescriptionGetMediaSubType(fmt.formatDescription)
                return sub == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                    || sub == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            }) {
                return sdr8
            }
        }
        return pool.first
    }

    public func attachPreviewLayer(_ previewLayer: AVCaptureVideoPreviewLayer) {
        if Thread.isMainThread {
            self.mainPreviewLayer = previewLayer
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.mainPreviewLayer = previewLayer
            }
        }
    }

    /// Returns the exact normalized sensor rectangle (`0...1 × 0...1`, top-left origin) currently visible
    /// inside `AVCaptureVideoPreviewLayer` (accounting for aspect-fill, zoom, and stabilization crop) so
    /// transition snapshots match the live preview 1:1 with zero zoom-out mismatch.
    @MainActor
    public func visiblePreviewNormalizedSensorRect() -> CGRect? {
        guard let layer = mainPreviewLayer,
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

    /// Converts a visible viewfinder normalized point (`0...1`) into exact Route A sensor coordinates
    /// using the LIVE `routeALayer` (never a disconnected Route B layer!).
    public func captureDevicePoint(
        forViewfinderPoint point: NormalizedPoint,
        viewportSize: CGSize,
        previewRotationAngle: CGFloat
    ) -> CGPoint {
        if let layer = mainPreviewLayer,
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

    public func setVisionFrameCallbackEnabled(_ enabled: Bool) {
        videoQueue.async { [weak self] in
            self?.isVisionFrameCallbackEnabled = enabled
        }
    }

    public func setBlowWakeCallbackEnabled(_ enabled: Bool) {
        videoQueue.async { [weak self] in
            self?.isBlowWakeCallbackEnabled = enabled
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            // Never mutate an AVCaptureConnection's `isEnabled` state while `movieOutput` is actively recording
            // (changing audio connections mid-recording can drop audio or interrupt file finalization!).
            guard !self.movieOutput.isRecording else { return }
            if enabled {
                self.attachAudioInputIfAvailableOnQueue(insideConfig: false)
                if let conn = self.audioDataOutput.connection(with: .audio), !conn.isEnabled {
                    conn.isEnabled = true
                }
            } else {
                if let conn = self.audioDataOutput.connection(with: .audio), conn.isEnabled {
                    conn.isEnabled = false
                }
                self.detachAudioInputOnQueue(insideConfig: false)
            }
        }
    }

    public func latestCapturedBuffer() -> CVPixelBuffer? {
        guard session.isRunning else { return nil }
        return videoQueue.sync { latestVideoBuffer }
    }

    /// Scrubs retained camera pixel buffers from RAM (called on session stop / app backgrounding for privacy).
    public func clearCachedFrames() {
        videoQueue.async { [weak self] in
            self?.latestVideoBuffer = nil
        }
    }

    public func currentLensPosition() -> Double? {
        for input in session.inputs {
            guard let devInput = input as? AVCaptureDeviceInput, devInput.device.hasMediaType(.video) else { continue }
            let pos = Double(devInput.device.lensPosition)
            if pos.isFinite, pos >= 0.0, pos <= 1.0 { return pos }
        }
        return nil
    }

    public func currentAmbientExposureMetrics() -> (iso: Double, exposureSeconds: Double, lensAperture: Double)? {
        for input in session.inputs {
            guard let devInput = input as? AVCaptureDeviceInput, devInput.device.hasMediaType(.video) else { continue }
            let dev = devInput.device
            let seconds = CMTimeGetSeconds(dev.exposureDuration)
            guard seconds.isFinite, seconds > 0, dev.iso > 0 else { return nil }
            return (Double(dev.iso), seconds, Double(dev.lensAperture))
        }
        return nil
    }

    public func updatePreviewRotationAngle(_ angle: CGFloat) {
        sessionQueue.async { [weak self] in
            self?.previewRotationAngle = angle
        }
        DispatchQueue.main.async { [weak self] in
            guard let conn = self?.mainPreviewLayer?.connection,
                  conn.isVideoRotationAngleSupported(angle),
                  conn.videoRotationAngle != angle
            else { return }
            conn.videoRotationAngle = angle
        }
    }

    public func startRunning() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sessionQueue.async { [weak self] in
                if let self {
                    self.shouldBeRunning = true
                    if Self.isExternalVoiceCallOrMeetingActive {
                        self.detachAudioInputOnQueue(insideConfig: false)
                    }
                    if !self.session.isRunning {
                        self.session.startRunning()
                    }
                    #if compiler(>=6.0)
                    if #available(iOS 18.0, *) {
                        let targetSpatial = self.desiredSpatialVideoEnabled && self.movieOutput.isSpatialVideoCaptureSupported
                        if self.movieOutput.isSpatialVideoCaptureEnabled != targetSpatial {
                            self.session.beginConfiguration()
                            self.movieOutput.isSpatialVideoCaptureEnabled = targetSpatial
                            self.session.commitConfiguration()
                        }
                        self.isSpatialCaptureSupportedNow = self.movieOutput.isSpatialVideoCaptureSupported
                        self.isSpatialCaptureEnabledNow = self.movieOutput.isSpatialVideoCaptureEnabled
                        self.activeVideoStabilizationModeRaw = self.movieOutput.connection(with: .video)?.activeVideoStabilizationMode.rawValue ?? 0
                    }
                    #endif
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
                    self.detachAudioInputOnQueue(insideConfig: false)
                    self.clearCachedFrames()
                }
                continuation.resume()
            }
        }
    }

    public func updateVideoRotationAngle(_ angle: CGFloat) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            // Store desired recording orientation in memory ONLY — NEVER mutate
            // `movieOutput.connection(with: .video).videoRotationAngle` during idle rotation!
            // Changing `movieOutput` between 90° (1080×1920) and 0°/180° (1920×1080) while
            // `isSpatialVideoCaptureEnabled` + `.cinematicExtendedEnhanced` are active forces
            // `mediaserverd` to rebuild the entire ISP/EIS pipeline and stutter the live preview.
            // `startRecording(to:orientation:)` applies the exact angle right when recording starts.
            self.recordingRotationAngle = angle
        }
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
    public func setCinemaAutoZoom(_ zoomFactor: Double, rampRate: Float = 0.24) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let devices = self.session.inputs.compactMap { ($0 as? AVCaptureDeviceInput)?.device }.filter { $0.hasMediaType(.video) }
            for device in devices {
                let maxAllowed = min(device.maxAvailableVideoZoomFactor, device.activeFormat.videoMaxZoomFactor, 3.0)
                let targetZoom = max(device.minAvailableVideoZoomFactor, min(CGFloat(zoomFactor), maxAllowed))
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

    /// Lightweight, zero-debounce hardware AF/AE ROI tracker for AI subject/object follow on Route A.
    public func trackFocusAndExposure(
        atDevicePoint cgPoint: CGPoint,
        fastTrackingAF: Bool,
        forceImmediateFocus: Bool = false,
        lockFocus: Bool,
        lockExposure: Bool,
        isManualCinemaExposure: Bool = false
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
                        // Keep continuous AF active during pinned tracking so stationary targets never freeze focus!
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

    /// Transient Apple Cinematic-style AF freeze during brief foreground occlusion.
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
                    } else if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                } catch {
                    // Best-effort transient AF freeze
                }
            }
        }
    }

    /// Applies real hardware Focus Lock (manual lens position), AE/AF lock, Cinema manual Shutter/ISO/WB,
    /// EV bias, torch, and virtual-device switchover-aware zoom to the Dual-Wide camera.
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
            let devices = self.session.inputs.compactMap { ($0 as? AVCaptureDeviceInput)?.device }.filter { $0.hasMediaType(.video) }
            let cgPoint: CGPoint
            if let explicit = deviceFocusPoint {
                cgPoint = CGPoint(x: min(max(explicit.x, 0.0), 1.0), y: min(max(explicit.y, 0.0), 1.0))
            } else {
                let mapped = focusPoint.viewfinderToCaptureDevicePoint(
                    previewRotationAngle: Double(self.previewRotationAngle),
                    bufferAspect: 9.0 / 16.0,
                    viewportAspect: 9.0 / 16.0
                )
                cgPoint = CGPoint(x: mapped.x, y: mapped.y)
            }

            for device in devices {
                do {
                    try device.lockForConfiguration()
                    defer { device.unlockForConfiguration() }

                    device.isSubjectAreaChangeMonitoringEnabled = true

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
                        if explicitTapFocus && device.isFocusModeSupported(.autoFocus) {
                            device.focusMode = .autoFocus
                        } else if device.isFocusModeSupported(.continuousAutoFocus) {
                            device.focusMode = .continuousAutoFocus
                        }
                    }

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
                            // Virtual Dual-Wide cameras support `.locked` WB but NOT custom device gains;
                            // locking current WB avoids an uncaught NSInvalidArgumentException crash!
                            device.whiteBalanceMode = .locked
                        }
                    } else if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance),
                              device.whiteBalanceMode != .continuousAutoWhiteBalance {
                        device.whiteBalanceMode = .continuousAutoWhiteBalance
                    }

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

                    // Map user zoom (0.5x Ultra-Wide, 1x Wide, 2x, 3x) using Dual-Wide switchover factor
                    // so 0.5x cleanly maps to 1.0 on Dual-Wide while 1.0x maps to the Wide switchover!
                    // Note: When `movieOutput.isSpatialVideoCaptureEnabled == true`, Apple locks
                    // `minAvailableVideoZoomFactor` & `maxAvailableVideoZoomFactor` to the narrower lens (~2.0),
                    // so we MUST clamp against `device.maxAvailableVideoZoomFactor` to avoid NSRangeException!
                    let switchOver = device.virtualDeviceSwitchOverVideoZoomFactors.first?.doubleValue ?? 1.0
                    let mappedZoom = zoomFactor * switchOver
                    let maxAllowed = min(
                        device.maxAvailableVideoZoomFactor,
                        device.activeFormat.videoMaxZoomFactor,
                        CGFloat(ViewfinderToolsState.zoomRange.upperBound * switchOver)
                    )
                    let targetZoom = max(device.minAvailableVideoZoomFactor, min(CGFloat(mappedZoom), maxAllowed))
                    if abs(device.videoZoomFactor - targetZoom) > 0.005 {
                        if device.isRampingVideoZoom {
                            device.cancelVideoZoomRamp()
                        }
                        let delta = abs(device.videoZoomFactor - targetZoom)
                        if animateZoom && delta >= 0.02 {
                            let rate = Self.cinemaOpticalRampRate(from: device.videoZoomFactor, to: targetZoom)
                            device.ramp(toVideoZoomFactor: targetZoom, withRate: rate)
                        } else if !animateZoom && delta >= 0.02 {
                            device.ramp(toVideoZoomFactor: targetZoom, withRate: 22.0)
                        } else {
                            device.videoZoomFactor = targetZoom
                        }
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
        enableSpatialVideo: Bool? = nil,
        targetBitrateMbps: Double? = nil,
        onLiveFrameReady: (@Sendable () -> Void)? = nil,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            var didReconfigureSpatial = false
            let connection = self.movieOutput.connection(with: .video)
            let desiredAngle = CGFloat(orientation.backCameraVideoRotationAngle)
            let needsAngleChange: Bool = {
                guard let connection else { return false }
                return connection.isVideoRotationAngleSupported(desiredAngle)
                    && connection.videoRotationAngle != desiredAngle
            }()
            var needsSpatialChange = false
            var wantSpatial = false
            #if compiler(>=6.0)
            if #available(iOS 18.0, *), self.movieOutput.isSpatialVideoCaptureSupported {
                wantSpatial = enableSpatialVideo ?? orientation.isHorizontalStereoAligned
                needsSpatialChange = (self.movieOutput.isSpatialVideoCaptureEnabled != wantSpatial)
            }
            #endif

            // Batch spatial toggle + rotation angle + on-demand audio input into ONE atomic session config pass
            // (skips mic cleanly during active meetings/calls so video records without freezing or dropping the call!).
            let wantAudio = !Self.isExternalVoiceCallOrMeetingActive
                && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            let needsAudioAttach = wantAudio && self.attachedAudioInput == nil
            let needsAudioDetach = !wantAudio && self.attachedAudioInput != nil
            if needsSpatialChange || needsAngleChange || needsAudioAttach || needsAudioDetach {
                self.session.beginConfiguration()
                if needsAudioAttach {
                    self.attachAudioInputIfAvailableOnQueue(insideConfig: true)
                    if let audioConn = self.audioDataOutput.connection(with: .audio), !self.isBlowWakeCallbackEnabled {
                        audioConn.isEnabled = false
                    }
                } else if needsAudioDetach {
                    self.detachAudioInputOnQueue(insideConfig: true)
                }
                #if compiler(>=6.0)
                if #available(iOS 18.0, *), needsSpatialChange {
                    self.movieOutput.isSpatialVideoCaptureEnabled = wantSpatial
                    didReconfigureSpatial = true
                }
                #endif
                if let connection, needsAngleChange {
                    connection.videoRotationAngle = desiredAngle
                }
                self.session.commitConfiguration()
            }
            #if compiler(>=6.0)
            if #available(iOS 18.0, *) {
                self.isSpatialCaptureEnabledNow = self.movieOutput.isSpatialVideoCaptureEnabled
            }
            #endif

            if let connection {
                // Preserve Apple's native MV-HEVC spatial encoder settings when spatial capture is active!
                let isSpatialRecording: Bool
                #if compiler(>=6.0)
                if #available(iOS 18.0, *) {
                    isSpatialRecording = self.movieOutput.isSpatialVideoCaptureEnabled
                } else {
                    isSpatialRecording = false
                }
                #else
                isSpatialRecording = false
                #endif
                if !isSpatialRecording, let mbps = targetBitrateMbps, self.movieOutput.availableVideoCodecTypes.contains(.hevc) {
                    let customSettings: [String: Any] = [
                        AVVideoCodecKey: AVVideoCodecType.hevc,
                        AVVideoCompressionPropertiesKey: [
                            AVVideoAverageBitRateKey: Int(mbps * 1_000_000.0)
                        ]
                    ]
                    self.movieOutput.setOutputSettings(customSettings, for: connection)
                }
            }
            self.pendingOutputURL = outputURL
            self.completionHandler = completion
            self.movieOutput.startRecording(to: outputURL, recordingDelegate: self)
            // Arm frame readiness AFTER `movieOutput.startRecording()` so Apple's spatial + EIS lookahead crop
            // settles completely behind the sharp 1080p frame (zero zoom-out -> recover visual jolt!).
            if let onLiveFrameReady {
                if didReconfigureSpatial && self.session.outputs.contains(self.videoOutput) && self.session.isRunning {
                    self.videoQueue.async { [weak self] in
                        self?.postReconfigFramesRemaining = 6
                        self?.onPostReconfigFrameReady = onLiveFrameReady
                    }
                } else {
                    onLiveFrameReady()
                }
            }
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
            guard let self else { return }
            if self.movieOutput.isRecording {
                self.movieOutput.stopRecording()
            } else if let handler = self.completionHandler {
                // Prevent phase from ever hanging forever in `.finishing` if recording had already ended
                // or failed to start; recover any valid non-empty `.mov` at `pendingOutputURL`!
                let pendingURL = self.pendingOutputURL
                self.completionHandler = nil
                self.pendingOutputURL = nil
                if let url = pendingURL, Self.isNonEmptyRecordingFile(at: url) {
                    handler(.success(url))
                } else {
                    handler(.failure(RouteACaptureError.spatialFormatUnavailable))
                }
            }
        }
    }

    private static func isNonEmptyRecordingFile(at url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return false
        }
        return size.int64Value > 0
    }

    /// Captures a simultaneous Wide (1×) + Ultra-Wide (0.5×) constituent stereo photo pair from
    /// `builtInDualWideCamera` via `AVCapturePhotoOutput` so Route A produces genuine Apple 3D Spatial Photos!
    public func captureStereoPhotoPair(orientation: DeviceOrientation) async -> (wide: CGImage, ultraWide: CGImage)? {
        await withCheckedContinuation { (continuation: CheckedContinuation<(wide: CGImage, ultraWide: CGImage)?, Never>) in
            sessionQueue.async { [weak self] in
                guard let self,
                      self.session.isRunning,
                      self.session.outputs.contains(self.photoOutput),
                      self.photoOutput.isVirtualDeviceConstituentPhotoDeliveryEnabled,
                      let dualWide = self.session.inputs
                          .compactMap({ ($0 as? AVCaptureDeviceInput)?.device })
                          .first(where: { $0.deviceType == .builtInDualWideCamera }),
                      dualWide.constituentDevices.count >= 2
                else {
                    continuation.resume(returning: nil)
                    return
                }

                let settings = AVCapturePhotoSettings()
                settings.virtualDeviceConstituentPhotoDeliveryEnabledDevices = dualWide.constituentDevices
                if let conn = self.photoOutput.connection(with: .video) {
                    let angle = CGFloat(orientation.backCameraVideoRotationAngle)
                    if conn.isVideoRotationAngleSupported(angle) {
                        conn.videoRotationAngle = angle
                    }
                }

                let delegate = StereoConstituentPhotoDelegate { [weak self] pair in
                    self?.sessionQueue.async {
                        self?.activeStereoPhotoDelegate = nil
                    }
                    continuation.resume(returning: pair)
                }
                self.activeStereoPhotoDelegate = delegate
                self.photoOutput.capturePhoto(with: settings, delegate: delegate)

                // Safety timeout (3s) so callers can never hang if AVFoundation drops a constituent callback
                self.sessionQueue.asyncAfter(deadline: .now() + 3.0) { [weak self, weak delegate] in
                    guard let delegate else { return }
                    delegate.finishWithTimeoutIfNeeded()
                    if self?.activeStereoPhotoDelegate === delegate {
                        self?.activeStereoPhotoDelegate = nil
                    }
                }
            }
        }
    }
}

private final class StereoConstituentPhotoDelegate: NSObject, AVCapturePhotoCaptureDelegate {
    private let lock = NSLock()
    private var wideImage: CGImage?
    private var ultraWideImage: CGImage?
    private var didComplete = false
    private var completion: (((wide: CGImage, ultraWide: CGImage)?) -> Void)?

    init(completion: @escaping ((wide: CGImage, ultraWide: CGImage)?) -> Void) {
        self.completion = completion
    }

    func finishWithTimeoutIfNeeded() {
        complete(with: nil)
    }

    private func complete(with pair: (wide: CGImage, ultraWide: CGImage)?) {
        lock.lock()
        guard !didComplete else {
            lock.unlock()
            return
        }
        didComplete = true
        let cb = completion
        completion = nil
        lock.unlock()
        cb?(pair)
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        guard error == nil, let cg = photo.cgImageRepresentation() else { return }
        lock.lock()
        switch photo.sourceDeviceType {
        case .builtInWideAngleCamera:
            wideImage = cg
        case .builtInUltraWideCamera:
            ultraWideImage = cg
        default:
            if wideImage == nil {
                wideImage = cg
            } else if ultraWideImage == nil {
                ultraWideImage = cg
            }
        }
        let pair: (wide: CGImage, ultraWide: CGImage)? = {
            if let w = wideImage, let uw = ultraWideImage {
                return (w, uw)
            }
            return nil
        }()
        lock.unlock()
        if let pair {
            complete(with: pair)
        }
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: Error?
    ) {
        lock.lock()
        let pair: (wide: CGImage, ultraWide: CGImage)? = {
            if let w = wideImage, let uw = ultraWideImage {
                return (w, uw)
            }
            return nil
        }()
        lock.unlock()
        complete(with: pair)
    }
}

extension RouteASpatialCaptureEngine: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        if output === audioDataOutput {
            if isBlowWakeCallbackEnabled, let blowCallback = onAudioSamplesForBlowWake,
               let extracted = RouteBMultiCamCaptureEngine.extractMonoFloatSamples(from: sampleBuffer) {
                blowCallback(extracted.samples, extracted.sampleRate)
            }
            return
        }
        guard output === videoOutput,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer)
        else { return }
        latestVideoBuffer = pixelBuffer
        if postReconfigFramesRemaining > 0 {
            postReconfigFramesRemaining -= 1
            if postReconfigFramesRemaining == 0, let cb = onPostReconfigFrameReady {
                onPostReconfigFrameReady = nil
                cb()
            }
        }
        onPreviewBufferForWatch?(pixelBuffer)
        if isVisionFrameCallbackEnabled {
            onPreviewBufferForVision?(pixelBuffer)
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
        let nsError = error as NSError?
        // Apple AVFoundation contract: when recording stops due to session interruption, backgrounding,
        // or limit, `error` is non-nil even though `AVErrorRecordingSuccessfullyFinishedKey == true`
        // and the `.mov` file is 100% valid on disk — NEVER discard a successfully finished recording!
        let finishedSuccessfully = (nsError?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool) == true
        let hasValidFile = Self.isNonEmptyRecordingFile(at: outputFileURL)
        let handler = completionHandler
        completionHandler = nil
        pendingOutputURL = nil

        if error == nil || (finishedSuccessfully && hasValidFile) {
            handler?(.success(outputFileURL))
        } else {
            handler?(.failure(error!))
        }
        // Return Route A preview to unlocked dual-lens simultaneous zoom mode and release mic after recording finishes
        sessionQueue.async { [weak self] in
            guard let self, !self.movieOutput.isRecording, !self.isBlowWakeCallbackEnabled else { return }
            self.detachAudioInputOnQueue(insideConfig: false)
        }
        if !desiredSpatialVideoEnabled {
            let resetCb = onPostSpatialResetReady
            setSpatialVideoEnabled(false, restoreZoomFactor: 1.0, onLiveFrameReady: resetCb)
        }
    }
}
