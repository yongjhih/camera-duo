import CoreImage
import CoreVideo
import Foundation
import CameraDuoCore
import UIKit
import WatchConnectivity

/// iPhone-side Apple Watch Remote Control & Live Viewfinder Preview bridge.
/// - Zero overhead when no Apple Watch is paired or the Watch app is closed (`!isReachable`).
/// - Streams throttled ~4 FPS (idle) / ~1.5 FPS (recording) JPEG viewfinder frames over WatchConnectivity.
/// - Receives remote shutter, 3s timer, Pause/Resume, Still Photo, Digital Crown zoom, Mode, HDR & Focus Lock commands.
public final class WatchConnectivityManager: NSObject, @unchecked Sendable {
    private let encodeQueue = DispatchQueue(label: "dev.cameraduo.watch.preview-encode", qos: .utility)
    private let stateLock = NSLock()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private var _isReachable = false
    private var _isEncodingFrame = false
    private var _lastFrameSentAt: TimeInterval?
    private var _lastStatusSent: WatchRemoteStatusSnapshot?
    private var _cachedOrientation: DeviceOrientation = .portrait
    private var _cachedIsRecording = false

    public var onCommandReceived: ((WatchRemoteCommand) -> Void)?
    public var onReachabilityChanged: ((Bool) -> Void)?

    public var isWatchReachable: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _isReachable
    }

    public override init() {
        super.init()
        if WCSession.isSupported() {
            let session = WCSession.default
            session.delegate = self
            session.activate()
        }
    }

    public func updateCaptureContext(orientation: DeviceOrientation, isRecording: Bool) {
        stateLock.lock()
        _cachedOrientation = orientation
        _cachedIsRecording = isRecording
        stateLock.unlock()
    }

    /// Submits a live camera `CVPixelBuffer` using thread-safe cached orientation & recording state.
    public func submitPreviewPixelBufferFromCaptureQueue(_ pixelBuffer: CVPixelBuffer) {
        stateLock.lock()
        let orient = _cachedOrientation
        let rec = _cachedIsRecording
        stateLock.unlock()
        submitPreviewPixelBuffer(pixelBuffer, orientation: orient, isRecording: rec)
    }

    /// Submits a live camera `CVPixelBuffer` for throttled JPEG streaming to Apple Watch.
    /// Returns immediately in O(1) when Watch is unreachable or within the throttle window.
    public func submitPreviewPixelBuffer(
        _ pixelBuffer: CVPixelBuffer,
        orientation: DeviceOrientation,
        isRecording: Bool
    ) {
        let now = Date().timeIntervalSinceReferenceDate
        stateLock.lock()
        let reachable = _isReachable
        let busy = _isEncodingFrame
        let shouldSend = !busy && WatchPreviewThrottlePolicy.shouldSendFrame(
            now: now,
            lastSentAt: _lastFrameSentAt,
            isRecording: isRecording,
            isWatchReachable: reachable
        )
        if shouldSend {
            _isEncodingFrame = true
            _lastFrameSentAt = now
        }
        stateLock.unlock()

        guard shouldSend else { return }

        let spec = WatchPreviewThrottlePolicy.encodingSpec(isRecording: isRecording)
        encodeQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.stateLock.lock()
                self._isEncodingFrame = false
                self.stateLock.unlock()
            }
            guard WCSession.isSupported(), WCSession.default.isReachable else { return }
            guard let jpeg = self.encodeCompactJPEG(
                from: pixelBuffer,
                orientation: orientation,
                maxDimension: spec.maxDimension,
                quality: spec.jpegQuality
            ) else { return }
            WCSession.default.sendMessageData(jpeg, replyHandler: nil, errorHandler: nil)
        }
    }

    /// Pushes compact camera telemetry state to Apple Watch (distinct-guarded to prevent chatter).
    public func pushStatus(_ snapshot: WatchRemoteStatusSnapshot, force: Bool = false) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }

        stateLock.lock()
        let changed = force || (_lastStatusSent != snapshot)
        if changed {
            _lastStatusSent = snapshot
        }
        let reachable = _isReachable
        stateLock.unlock()

        guard changed else { return }
        let payload = snapshot.toMessageDictionary()
        if reachable && session.isReachable {
            session.sendMessage(payload, replyHandler: nil, errorHandler: nil)
        }
        try? session.updateApplicationContext(payload)
    }

    private func encodeCompactJPEG(
        from buffer: CVPixelBuffer,
        orientation: DeviceOrientation,
        maxDimension: Int,
        quality: Double
    ) -> Data? {
        let baseCI = CIImage(cvPixelBuffer: buffer)
        let cgOrientation: CGImagePropertyOrientation
        switch orientation {
        case .portrait: cgOrientation = .right
        case .portraitUpsideDown: cgOrientation = .left
        case .landscapeLeft: cgOrientation = .up
        case .landscapeRight: cgOrientation = .down
        }
        let oriented = baseCI.oriented(cgOrientation)
        let extent = oriented.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        let scale = min(1.0, CGFloat(maxDimension) / max(extent.width, extent.height))
        let scaled = oriented.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage).jpegData(compressionQuality: CGFloat(quality))
    }

    private func updateReachability(_ reachable: Bool) {
        stateLock.lock()
        let changed = (_isReachable != reachable)
        _isReachable = reachable
        if !reachable {
            _lastFrameSentAt = nil
        }
        stateLock.unlock()
        if changed {
            DispatchQueue.main.async { [weak self] in
                self?.onReachabilityChanged?(reachable)
            }
        }
    }
}

extension WatchConnectivityManager: WCSessionDelegate {
    public func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        updateReachability(activationState == .activated && session.isReachable)
    }

    public func sessionDidBecomeInactive(_ session: WCSession) {
        updateReachability(false)
    }

    public func sessionDidDeactivate(_ session: WCSession) {
        updateReachability(false)
        session.activate()
    }

    public func sessionReachabilityDidChange(_ session: WCSession) {
        updateReachability(session.isReachable)
    }

    public func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let command = WatchRemoteCommand.from(messageDictionary: message) else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onCommandReceived?(command)
        }
    }

    public func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        guard let command = WatchRemoteCommand.from(messageDictionary: message) else {
            stateLock.lock()
            let reply = _lastStatusSent?.toMessageDictionary() ?? ["ok": true]
            stateLock.unlock()
            replyHandler(reply)
            return
        }
        // Execute command on MainActor BEFORE replying so the replyHandler ALWAYS returns
        // the updated post-command snapshot instead of overwriting Watch UI with stale pre-command state!
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                replyHandler(["ok": true])
                return
            }
            self.onCommandReceived?(command)
            self.stateLock.lock()
            let reply = self._lastStatusSent?.toMessageDictionary() ?? ["ok": true]
            self.stateLock.unlock()
            replyHandler(reply)
        }
    }
}
