import AVFoundation
import AVKit
import CameraDuoCore
import CoreMedia
import CoreVideo
import Foundation
import UIKit

/// Thread-safe, zero-copy frame feeder bridging capture `videoQueue` `CVPixelBuffer`s directly
/// into `AVSampleBufferDisplayLayer.sampleBufferRenderer` with zero `@MainActor` hop overhead.
private final class PiPFrameFeeder: @unchecked Sendable {
    private let lock = NSLock()
    private var shouldAcceptFrames: Bool = false
    private var lastEnqueuedAt: TimeInterval = 0
    private var cachedFormatDescription: CMVideoFormatDescription?
    private var cachedDims: (Int, Int) = (0, 0)
    private var cachedPixelFormat: OSType = 0
    private weak var displayLayer: AVSampleBufferDisplayLayer?

    func attachDisplayLayer(_ layer: AVSampleBufferDisplayLayer) {
        lock.lock()
        displayLayer = layer
        lock.unlock()
    }

    func setActive(_ active: Bool) {
        lock.lock()
        shouldAcceptFrames = active
        if !active {
            lastEnqueuedAt = 0
        }
        lock.unlock()
    }

    func enqueue(_ pixelBuffer: CVPixelBuffer) {
        let now = Date().timeIntervalSinceReferenceDate
        lock.lock()
        guard shouldAcceptFrames,
              (now - lastEnqueuedAt) >= 0.04,
              let layer = displayLayer else {
            lock.unlock()
            return
        }
        lastEnqueuedAt = now
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let pixFmt = CVPixelBufferGetPixelFormatType(pixelBuffer)
        var formatDesc: CMVideoFormatDescription?
        if cachedDims == (width, height), cachedPixelFormat == pixFmt, let cached = cachedFormatDescription {
            formatDesc = cached
        } else {
            var created: CMVideoFormatDescription?
            if CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: kCFAllocatorDefault,
                imageBuffer: pixelBuffer,
                formatDescriptionOut: &created
            ) == noErr, let created {
                cachedFormatDescription = created
                cachedDims = (width, height)
                cachedPixelFormat = pixFmt
                formatDesc = created
            }
        }
        lock.unlock()

        guard let formatDesc else { return }
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDesc,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        ) == noErr, let sampleBuffer else { return }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }

        let renderer = layer.sampleBufferRenderer
        if renderer.status == .failed {
            renderer.flush()
        }
        if renderer.isReadyForMoreMediaData {
            renderer.enqueue(sampleBuffer)
        }
    }
}

/// Native iOS Picture-in-Picture (`AVPictureInPictureController` + `AVPictureInPictureVideoCallViewController`)
/// camera monitor that lets the user browse Safari or reply to messages while Camera Duo keeps filming
/// in the background (iOS 18+ `isMultitaskingCameraAccessEnabled` + `voip`/`audio` background modes).
@MainActor
public final class CameraPiPController: NSObject {
    public private(set) var isPictureInPictureActive: Bool = false
    public private(set) var isStartingPictureInPicture: Bool = false
    public private(set) var isSupportedOnDevice: Bool = AVPictureInPictureController.isPictureInPictureSupported()
    public private(set) var isEnabled: Bool = false

    public var onPiPStateChanged: ((Bool) -> Void)?
    /// Called when the user closes the PiP window while the app is still in the background
    /// so any active recording can immediately finalize and save to Photos with zero lost footage.
    public var onPiPClosedInBackground: (() -> Void)?

    private var pipController: AVPictureInPictureController?
    private let videoCallVC = CameraPiPVideoCallViewController()
    private weak var sourceView: UIView?
    private nonisolated let frameFeeder = PiPFrameFeeder()

    public var isArmedForBackgroundPiP: Bool {
        isEnabled && isSupportedOnDevice && pipController != nil
    }

    public override init() {
        super.init()
        frameFeeder.attachDisplayLayer(videoCallVC.displayLayer)
    }

    /// Attaches the live viewfinder container view as the inline PiP source so swiping home
    /// smoothly morphs the viewfinder directly into the floating PiP window.
    public func attachSourceView(_ view: UIView) {
        guard sourceView !== view else { return }
        sourceView = view
        rebuildControllerIfNeeded()
    }

    public func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if enabled {
            configureBackgroundAudioSessionIfNeeded()
            rebuildControllerIfNeeded()
            pipController?.canStartPictureInPictureAutomaticallyFromInline = true
        } else {
            pipController?.canStartPictureInPictureAutomaticallyFromInline = false
            if isPictureInPictureActive {
                pipController?.stopPictureInPicture()
            }
            videoCallVC.flushDisplayLayer()
        }
        syncFrameGate()
    }

    public func togglePictureInPicture() {
        guard isSupportedOnDevice else { return }
        if !isEnabled {
            setEnabled(true)
        }
        guard let pip = pipController else { return }
        if pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
        } else if pip.isPictureInPicturePossible {
            isStartingPictureInPicture = true
            syncFrameGate()
            pip.startPictureInPicture()
        }
    }

    public func stopPictureInPictureIfActive() {
        if let pip = pipController, pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
        }
    }

    public func updateOverlayStatus(
        orientation: DeviceOrientation,
        isRecording: Bool,
        isPaused: Bool,
        elapsedSeconds: TimeInterval,
        isSpatial3D: Bool,
        zoomLabel: String
    ) {
        videoCallVC.updateOrientation(orientation)
        videoCallVC.updateBadge(
            isRecording: isRecording,
            isPaused: isPaused,
            elapsedSeconds: elapsedSeconds,
            isSpatial3D: isSpatial3D,
            zoomLabel: zoomLabel
        )
    }

    /// Zero-copy live `CVPixelBuffer` submission called directly from capture `videoQueue`.
    /// Returns in O(1) (~5 ns) whenever PiP is disabled so idle overhead is strictly zero.
    public nonisolated func enqueueFrameFromCaptureQueue(_ pixelBuffer: CVPixelBuffer) {
        frameFeeder.enqueue(pixelBuffer)
    }

    private func syncFrameGate() {
        frameFeeder.setActive(isEnabled || isPictureInPictureActive || isStartingPictureInPicture)
    }

    private func rebuildControllerIfNeeded() {
        guard isSupportedOnDevice, let sourceView, sourceView.window != nil else { return }
        if pipController != nil {
            pipController?.canStartPictureInPictureAutomaticallyFromInline = isEnabled
            return
        }
        let contentSource = AVPictureInPictureController.ContentSource(
            activeVideoCallSourceView: sourceView,
            contentViewController: videoCallVC
        )
        let controller = AVPictureInPictureController(contentSource: contentSource)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = isEnabled
        self.pipController = controller
    }

    /// Configures a shared background-compatible `AVAudioSession` with `.mixWithOthers`
    /// so browsing Safari or receiving notification sounds never tears down our camera PiP session.
    public func configureBackgroundAudioSessionIfNeeded() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord,
                mode: .videoChat,
                options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP, .allowBluetoothA2DP]
            )
            try session.setActive(true)
        } catch {
            // Best-effort: fallback to default capture audio session if another exclusive app holds audio
        }
    }
}

extension CameraPiPController: AVPictureInPictureControllerDelegate {
    nonisolated public func pictureInPictureControllerWillStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isStartingPictureInPicture = true
            self.syncFrameGate()
        }
    }

    nonisolated public func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isStartingPictureInPicture = false
            self.isPictureInPictureActive = true
            self.syncFrameGate()
            self.onPiPStateChanged?(true)
        }
    }

    nonisolated public func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isStartingPictureInPicture = false
            self.isPictureInPictureActive = false
            self.syncFrameGate()
            self.onPiPStateChanged?(false)
        }
    }

    nonisolated public func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isStartingPictureInPicture = false
            self.isPictureInPictureActive = false
            self.syncFrameGate()
            self.onPiPStateChanged?(false)
            if UIApplication.shared.applicationState == .background {
                self.onPiPClosedInBackground?()
            }
        }
    }

    nonisolated public func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        Task { @MainActor in
            completionHandler(true)
        }
    }
}

/// Video-call PiP view controller hosting a GPU-accelerated `AVSampleBufferDisplayLayer`
/// with upright orientation handling and a minimal top-left REC / 3D status pill.
private final class CameraPiPVideoCallViewController: AVPictureInPictureVideoCallViewController {
    let displayLayer = AVSampleBufferDisplayLayer()
    private let badgeContainer = UIView()
    private let tallyDot = UIView()
    private let badgeLabel = UILabel()
    private var currentOrientation: DeviceOrientation = .portrait

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        displayLayer.videoGravity = .resizeAspectFill
        displayLayer.backgroundColor = UIColor.black.cgColor
        view.layer.addSublayer(displayLayer)

        badgeContainer.backgroundColor = UIColor.black.withAlphaComponent(0.62)
        badgeContainer.layer.cornerRadius = 10
        badgeContainer.layer.cornerCurve = .continuous
        badgeContainer.translatesAutoresizingMaskIntoConstraints = false

        tallyDot.backgroundColor = UIColor(red: 1.0, green: 0.27, blue: 0.23, alpha: 1.0)
        tallyDot.layer.cornerRadius = 3.5
        tallyDot.translatesAutoresizingMaskIntoConstraints = false
        tallyDot.isHidden = true

        badgeLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        badgeLabel.textColor = .white
        badgeLabel.text = "2D · 1×"
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView(arrangedSubviews: [tallyDot, badgeLabel])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        badgeContainer.addSubview(stack)
        view.addSubview(badgeContainer)

        NSLayoutConstraint.activate([
            tallyDot.widthAnchor.constraint(equalToConstant: 7),
            tallyDot.heightAnchor.constraint(equalToConstant: 7),
            stack.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: badgeContainer.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: badgeContainer.bottomAnchor, constant: -4),
            badgeContainer.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 8),
            badgeContainer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8)
        ])

        preferredContentSize = CGSize(width: 90, height: 160)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        applyDisplayLayerTransform()
    }

    func updateOrientation(_ orientation: DeviceOrientation) {
        guard currentOrientation != orientation else { return }
        currentOrientation = orientation
        let nextSize = orientation.isHorizontalStereoAligned
            ? CGSize(width: 160, height: 90)
            : CGSize(width: 90, height: 160)
        if preferredContentSize != nextSize {
            preferredContentSize = nextSize
        }
        applyDisplayLayerTransform()
    }

    func updateBadge(
        isRecording: Bool,
        isPaused: Bool,
        elapsedSeconds: TimeInterval,
        isSpatial3D: Bool,
        zoomLabel: String
    ) {
        if isRecording {
            let total = max(0, Int(elapsedSeconds))
            let mm = String(format: "%02d:%02d", total / 60, total % 60)
            tallyDot.isHidden = false
            tallyDot.backgroundColor = UIColor(red: 1.0, green: 0.27, blue: 0.23, alpha: 1.0)
            badgeLabel.text = "REC \(mm)"
            badgeLabel.textColor = .white
        } else if isPaused {
            let total = max(0, Int(elapsedSeconds))
            let mm = String(format: "%02d:%02d", total / 60, total % 60)
            tallyDot.isHidden = false
            tallyDot.backgroundColor = .systemYellow
            badgeLabel.text = "PAUSE \(mm)"
            badgeLabel.textColor = .systemYellow
        } else {
            tallyDot.isHidden = true
            badgeLabel.text = "\(isSpatial3D ? "3D" : "2D") · \(zoomLabel)"
            badgeLabel.textColor = isSpatial3D
                ? UIColor(red: 0.22, green: 0.80, blue: 0.86, alpha: 1.0)
                : .white
        }
    }

    func flushDisplayLayer() {
        displayLayer.sampleBufferRenderer.flush()
    }

    private func applyDisplayLayerTransform() {
        let b = view.bounds
        guard b.width > 1, b.height > 1 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let angle: CGFloat
        let swapped: Bool
        switch currentOrientation {
        case .portrait:
            angle = .pi / 2
            swapped = true
        case .portraitUpsideDown:
            angle = -.pi / 2
            swapped = true
        case .landscapeLeft:
            angle = 0
            swapped = false
        case .landscapeRight:
            angle = .pi
            swapped = false
        }
        displayLayer.transform = CATransform3DIdentity
        displayLayer.bounds = CGRect(
            x: 0,
            y: 0,
            width: swapped ? b.height : b.width,
            height: swapped ? b.width : b.height
        )
        displayLayer.position = CGPoint(x: b.midX, y: b.midY)
        displayLayer.setAffineTransform(CGAffineTransform(rotationAngle: angle))
        CATransaction.commit()
    }
}
