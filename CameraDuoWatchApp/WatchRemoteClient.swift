import Foundation
import CameraDuoCore
import SwiftUI
import UIKit
import WatchConnectivity
import WatchKit

/// Apple Watch-side WatchConnectivity client that displays live JPEG viewfinder frames
/// from iPhone and sends remote shutter, timer, pause/resume, still photo, and Digital Crown zoom commands.
@MainActor
final class WatchRemoteClient: NSObject, ObservableObject {
    @Published var livePreviewImage: UIImage?
    @Published var status = WatchRemoteStatusSnapshot()
    @Published var isPhoneReachable = false
    @Published var crownZoom: Double = 1.0

    private var zoomDebounceTask: Task<Void, Never>?

    override init() {
        super.init()
        if WCSession.isSupported() {
            let session = WCSession.default
            session.delegate = self
            session.activate()
        }
    }

    func send(_ command: WatchRemoteCommand, haptic: WKHapticType? = .click) {
        if let haptic {
            WKInterfaceDevice.current().play(haptic)
        }
        if command == .clearTrackingTarget {
            // Optimistically clear local tracking HUD immediately so UI feels instant on Watch
            let s = status
            status = WatchRemoteStatusSnapshot(
                mediaKind: s.mediaKind,
                isSpatial3D: s.isSpatial3D,
                isRecording: s.isRecording,
                isPaused: s.isPaused,
                elapsedSeconds: s.elapsedSeconds,
                activeCountdownSeconds: s.activeCountdownSeconds,
                profileShortLabel: s.profileShortLabel,
                isHDR: s.isHDR,
                zoomFactor: s.zoomFactor,
                isFocusLocked: s.isFocusLocked,
                thermalCompactBadge: s.thermalCompactBadge,
                isThermalWarning: s.isThermalWarning,
                supportsUltraWideZoom: s.supportsUltraWideZoom,
                supportsManualZoom: s.supportsManualZoom,
                isDockKitConnected: s.isDockKitConnected,
                isSubjectTrackingEnabled: false,
                isSubjectPinned: false,
                trackedTargetLabel: nil,
                trackedTargetBox: nil,
                isViewfinderBlackoutActive: s.isViewfinderBlackoutActive
            )
        }
        guard WCSession.isSupported(), WCSession.default.isReachable else { return }
        WCSession.default.sendMessage(
            command.toMessageDictionary(),
            replyHandler: { [weak self] reply in
                if let updated = WatchRemoteStatusSnapshot.from(messageDictionary: reply) {
                    Task { @MainActor [weak self] in
                        self?.applyStatus(updated)
                    }
                }
            },
            errorHandler: nil
        )
    }

    func handleCrownZoomChange(_ newZoom: Double) {
        guard status.supportsManualZoom else { return }
        let minAllowed = status.supportsUltraWideZoom ? 0.5 : 1.0
        let clamped = (min(max(newZoom, minAllowed), 10.0) * 10.0).rounded() / 10.0
        guard abs(clamped - status.zoomFactor) >= 0.09 else { return }
        zoomDebounceTask?.cancel()
        zoomDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard !Task.isCancelled, let self else { return }
            self.send(.setZoomFactor(clamped), haptic: .click)
        }
    }

    private func applyStatus(_ updated: WatchRemoteStatusSnapshot) {
        status = updated
        if abs(crownZoom - updated.zoomFactor) > 0.15 {
            crownZoom = updated.zoomFactor
        }
    }
}

extension WatchRemoteClient: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        let reachable = (activationState == .activated && session.isReachable)
        let context = session.receivedApplicationContext
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isPhoneReachable = reachable
            if let snapshot = WatchRemoteStatusSnapshot.from(messageDictionary: context) {
                self.applyStatus(snapshot)
            }
            if reachable {
                self.send(.requestSync, haptic: .click)
            }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isPhoneReachable = reachable
            if reachable {
                self.send(.requestSync, haptic: .click)
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let snapshot = WatchRemoteStatusSnapshot.from(messageDictionary: message) else { return }
        Task { @MainActor [weak self] in
            self?.applyStatus(snapshot)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let snapshot = WatchRemoteStatusSnapshot.from(messageDictionary: applicationContext) else { return }
        Task { @MainActor [weak self] in
            self?.applyStatus(snapshot)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessageData messageData: Data) {
        guard let image = UIImage(data: messageData) else { return }
        Task { @MainActor [weak self] in
            self?.livePreviewImage = image
        }
    }
}
