import CameraDuoCore
import SwiftUI
import WatchKit

/// Native Apple Watch Camera Remote & Live Spatial Viewfinder Preview for Camera Duo.
/// - Tap directly anywhere on the Watch viewfinder to pin & follow a target (driving CNObjectTracker + DockKit gimbal!).
/// - Digital Crown zoom (0.5×–10.0×, locked to 1× during active 3D Spatial recording).
/// - Dedicated Record / Stop, Pause / Resume, Photo shutter, DockKit Gimbal D-Pad + Recenter, and iPhone Always-On Blackout.
struct WatchRemoteView: View {
    @EnvironmentObject private var client: WatchRemoteClient
    @State private var showOptionsSheet = false
    @State private var showGimbalSheet = false
    @State private var tapReticlePoint: CGPoint?
    @State private var reticleHideTask: Task<Void, Never>?

    private var minZoom: Double {
        client.status.supportsUltraWideZoom ? 0.5 : 1.0
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Live viewfinder canvas with direct Tap-to-Follow target selection (DockKit + Vision AI!)
            GeometryReader { geo in
                ZStack {
                    if let frame = client.livePreviewImage {
                        Image(uiImage: frame)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                    } else {
                        waitingPlaceholder
                            .frame(width: geo.size.width, height: geo.size.height)
                    }

                    // Live Vision/DockKit tracking bounding box overlay
                    if let box = client.status.trackedTargetBox,
                       client.status.isSubjectTrackingEnabled {
                        let rectW = max(24, CGFloat(box.width) * geo.size.width)
                        let rectH = max(24, CGFloat(box.height) * geo.size.height)
                        let centerX = CGFloat(box.x + box.width * 0.5) * geo.size.width
                        let centerY = CGFloat(box.y + box.height * 0.5) * geo.size.height
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(client.status.isSubjectPinned ? Color.yellow : Color.cyan, lineWidth: 2)
                            .frame(width: rectW, height: rectH)
                            .position(x: centerX, y: centerY)
                            .allowsHitTesting(false)
                    }

                    // Crisp tap reticle feedback when pinning a follow target from Watch
                    if let pt = tapReticlePoint {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.yellow, lineWidth: 2)
                            .frame(width: 34, height: 34)
                            .position(pt)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    SpatialTapGesture()
                        .onEnded { value in
                            guard client.isPhoneReachable, geo.size.width > 1, geo.size.height > 1 else { return }
                            let nx = min(max(Double(value.location.x / geo.size.width), 0.05), 0.95)
                            let ny = min(max(Double(value.location.y / geo.size.height), 0.05), 0.95)
                            tapReticlePoint = value.location
                            reticleHideTask?.cancel()
                            reticleHideTask = Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 1_100_000_000)
                                guard !Task.isCancelled else { return }
                                tapReticlePoint = nil
                            }
                            client.send(.pinTrackingTarget(x: nx, y: ny), haptic: .directionUp)
                        }
                )
            }
            .ignoresSafeArea()

            // Countdown overlay
            if let cd = client.status.activeCountdownSeconds {
                ZStack {
                    Color.black.opacity(0.45).ignoresSafeArea()
                    Text("\(cd)")
                        .font(.system(size: 56, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                }
            }

            // Top & Bottom minimal Apple Watch Camera Remote HUD
            VStack(spacing: 4) {
                topStatusBar
                if client.status.isSubjectPinned {
                    pinnedTargetBanner
                }
                Spacer()
                bottomControlsBar
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
        }
        .focusable(true)
        .digitalCrownRotation(
            $client.crownZoom,
            from: minZoom,
            through: 10.0,
            by: 0.1,
            sensitivity: .medium,
            isContinuous: false,
            isHapticFeedbackEnabled: true
        )
        .onChange(of: client.crownZoom) { _, newVal in
            client.handleCrownZoomChange(newVal)
        }
        .sheet(isPresented: $showOptionsSheet) {
            WatchRemoteOptionsSheet(openGimbal: {
                showOptionsSheet = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    showGimbalSheet = true
                }
            })
            .environmentObject(client)
        }
        .sheet(isPresented: $showGimbalSheet) {
            WatchDockKitGimbalSheet()
                .environmentObject(client)
        }
    }

    private var waitingPlaceholder: some View {
        VStack(spacing: 6) {
            Image(systemName: client.isPhoneReachable ? "visionpro.fill" : "iphone.radiowaves.left.and.right")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(client.isPhoneReachable ? Color.cyan : Color.secondary)
            Text(client.isPhoneReachable ? "Tap preview to follow…" : "Open Camera Duo on iPhone")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
            if !client.isPhoneReachable {
                Button("Sync") {
                    client.send(.requestSync)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
    }

    private var pinnedTargetBanner: some View {
        Button {
            client.send(.clearTrackingTarget, haptic: .click)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: client.status.isDockKitConnected ? "gimbal" : "scope")
                    .font(.system(size: 9, weight: .bold))
                Text(client.status.trackedTargetLabel ?? "Following")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .lineLimit(1)
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(.black)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.yellow.opacity(0.92), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Cancel follow target")
    }

    private var topStatusBar: some View {
        HStack(spacing: 4) {
            if client.status.isRecordingOrPaused {
                HStack(spacing: 4) {
                    if client.status.isPaused {
                        Image(systemName: "pause.fill")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.yellow)
                    } else {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 6, height: 6)
                    }
                    Text(client.status.formattedElapsed)
                        .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    (client.status.isPaused ? Color.yellow : Color.red).opacity(0.65),
                    in: Capsule()
                )
            } else if client.status.isDockKitConnected {
                Button {
                    showGimbalSheet = true
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "gimbal")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.cyan)
                        Text(client.status.isSpatial3D ? "3D" : "2D")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(client.status.isSpatial3D ? .cyan : .white)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.68), in: Capsule())
                    .overlay(Capsule().stroke(Color.cyan.opacity(0.55), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("DockKit gimbal controls")
            } else {
                HStack(spacing: 3) {
                    Image(systemName: "visionpro.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(client.status.isSpatial3D ? Color.cyan : Color.white.opacity(0.7))
                    Text(client.status.isSpatial3D ? "3D" : "2D")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(client.status.isSpatial3D ? Color.cyan : Color.white)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.62), in: Capsule())
            }

            Spacer(minLength: 2)

            if !client.status.supportsManualZoom {
                HStack(spacing: 2) {
                    Image(systemName: "visionpro.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.cyan)
                    Text("1×")
                        .font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.66), in: Capsule())
                .overlay(Capsule().stroke(Color.cyan.opacity(0.55), lineWidth: 0.8))
            } else {
                Text(client.status.formattedZoom)
                    .font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.yellow)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.62), in: Capsule())
            }
        }
    }

    private var bottomControlsBar: some View {
        let active = client.status.isRecordingOrPaused
        let isPhoto = client.status.mediaKind == .spatialPhoto && !active
        let is3D = client.status.isSpatial3D

        return HStack(spacing: 10) {
            // Left: Pause/Resume when recording; when idle: quick Photo capture (in Video mode) or 3s timer (in Photo mode)
            if active {
                Button {
                    client.send(.togglePauseRecording, haptic: .click)
                } label: {
                    Group {
                        if client.status.isPaused {
                            Image(systemName: "play.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.yellow)
                                .offset(x: 1)
                        } else {
                            Image(systemName: "pause.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 34, height: 34)
                    .background(Color.black.opacity(0.68), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(client.status.isPaused ? "Resume recording" : "Pause recording")
            } else if !isPhoto {
                Button {
                    client.send(.capturePhoto, haptic: .success)
                } label: {
                    Image(systemName: "camera.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(Color.black.opacity(0.68), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!client.isPhoneReachable)
                .accessibilityLabel("Capture photo")
            } else {
                Button {
                    client.send(.triggerCountdown3s, haptic: .start)
                } label: {
                    Text("3s")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(.yellow)
                        .frame(width: 34, height: 34)
                        .background(Color.black.opacity(0.68), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!client.isPhoneReachable)
                .accessibilityLabel("3 second timer shutter")
            }

            // Center: Primary Shutter (Red strictly ONLY while actively recording; Cyan ring + Vision Pro when 3D ready!)
            Button {
                let haptic: WKHapticType = active ? .stop : .start
                client.send(.triggerShutter, haptic: haptic)
            } label: {
                let isActivelyRecording = client.status.isRecording
                ZStack {
                    Circle()
                        .stroke(
                            isActivelyRecording
                                ? Color.red
                                : (client.status.isPaused
                                    ? Color.yellow
                                    : (is3D ? Color.cyan : Color.white)),
                            lineWidth: 2.5
                        )
                        .frame(width: 48, height: 48)
                    if active {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(isActivelyRecording ? Color.red : Color.white)
                            .frame(width: 20, height: 20)
                    } else {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 38, height: 38)
                        Image(systemName: is3D ? "visionpro.fill" : (isPhoto ? "camera.fill" : "video.fill"))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.black.opacity(0.76))
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(!client.isPhoneReachable && !active)
            .accessibilityLabel(active ? "Stop recording" : (isPhoto ? "Capture photo" : "Start recording"))

            // Right: Still Spatial Photo while recording/paused, else Options (Mode, Gimbal, Zoom, Blackout)
            if active {
                Button {
                    client.send(.captureStillDuringRecording, haptic: .success)
                } label: {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 26, height: 26)
                        .frame(width: 34, height: 34)
                        .background(Color.black.opacity(0.68), in: Circle())
                        .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Capture photo while recording")
            } else {
                Button {
                    showOptionsSheet = true
                } label: {
                    Image(systemName: client.status.isDockKitConnected ? "gimbal" : "ellipsis")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(client.status.isDockKitConnected ? .cyan : .white)
                        .frame(width: 34, height: 34)
                        .background(Color.black.opacity(0.68), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remote camera & DockKit options")
            }
        }
        .padding(.vertical, 2)
    }
}

/// Dedicated Apple Watch DockKit Gimbal Pan/Tilt/Recenter & Subject Follow remote screen.
private struct WatchDockKitGimbalSheet: View {
    @EnvironmentObject private var client: WatchRemoteClient

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: "gimbal")
                        .foregroundStyle(client.status.isDockKitConnected ? .cyan : .secondary)
                    Text(client.status.isDockKitConnected ? "DockKit Connected" : "DockKit Gimbal")
                        .font(.caption.weight(.semibold))
                }

                // 4-Way Gimbal Pan/Tilt + Center Recenter D-Pad
                VStack(spacing: 6) {
                    gimbalButton(icon: "chevron.up", label: "Tilt up") {
                        client.send(.dockKitNudge(yawSpeedRadPerSec: 0, pitchSpeedRadPerSec: 0.45), haptic: .directionUp)
                    }
                    HStack(spacing: 8) {
                        gimbalButton(icon: "chevron.left", label: "Pan left") {
                            client.send(.dockKitNudge(yawSpeedRadPerSec: -0.55, pitchSpeedRadPerSec: 0), haptic: .click)
                        }
                        gimbalButton(icon: "scope", label: "Recenter gimbal", tint: .cyan) {
                            client.send(.dockKitRecenter, haptic: .success)
                        }
                        gimbalButton(icon: "chevron.right", label: "Pan right") {
                            client.send(.dockKitNudge(yawSpeedRadPerSec: 0.55, pitchSpeedRadPerSec: 0), haptic: .click)
                        }
                    }
                    gimbalButton(icon: "chevron.down", label: "Tilt down") {
                        client.send(.dockKitNudge(yawSpeedRadPerSec: 0, pitchSpeedRadPerSec: -0.45), haptic: .directionDown)
                    }
                }

                Button {
                    if client.status.isSubjectPinned {
                        client.send(.clearTrackingTarget, haptic: .click)
                    } else {
                        client.send(.pinTrackingTarget(x: 0.5, y: 0.5), haptic: .directionUp)
                    }
                } label: {
                    Label(
                        client.status.isSubjectPinned ? "Clear Follow Target" : "Follow Center Subject",
                        systemImage: client.status.isSubjectPinned ? "xmark.circle" : "viewfinder"
                    )
                    .font(.caption2.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(client.status.isSubjectPinned ? .yellow : .cyan)

                Button {
                    client.send(.toggleSubjectTracking)
                } label: {
                    HStack {
                        Text("AI Tracking")
                        Spacer()
                        Text(client.status.isSubjectTrackingEnabled ? "ON" : "OFF")
                            .foregroundStyle(client.status.isSubjectTrackingEnabled ? .cyan : .secondary)
                    }
                    .font(.caption2)
                }
            }
            .padding(.horizontal, 4)
        }
        .navigationTitle("Gimbal")
    }

    private func gimbalButton(
        icon: String,
        label: String,
        tint: Color = .white,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 40, height: 34)
                .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private struct WatchRemoteOptionsSheet: View {
    @EnvironmentObject private var client: WatchRemoteClient
    @Environment(\.dismiss) private var dismiss
    let openGimbal: () -> Void

    var body: some View {
        List {
            Section("Capture") {
                Button {
                    client.send(.setMediaKind(.spatialVideo))
                    dismiss()
                } label: {
                    Label(client.status.isSpatial3D ? "Spatial Video" : "Video", systemImage: "video.fill")
                        .foregroundStyle(client.status.mediaKind == .spatialVideo ? .yellow : .primary)
                }
                Button {
                    client.send(.setMediaKind(.spatialPhoto))
                    dismiss()
                } label: {
                    Label(client.status.isSpatial3D ? "Spatial Photo" : "Photo", systemImage: "camera.fill")
                        .foregroundStyle(client.status.mediaKind == .spatialPhoto ? .yellow : .primary)
                }
                Button {
                    client.send(.triggerCountdown3s, haptic: .start)
                    dismiss()
                } label: {
                    Label("3s Timer Shutter", systemImage: "timer")
                        .foregroundStyle(.yellow)
                }
            }

            Section("DockKit & Tracking") {
                Button(action: openGimbal) {
                    Label(
                        client.status.isDockKitConnected ? "Gimbal Control (Connected)" : "Gimbal Control",
                        systemImage: "gimbal"
                    )
                    .foregroundStyle(client.status.isDockKitConnected ? .cyan : .primary)
                }
                Button {
                    if client.status.isSubjectPinned {
                        client.send(.clearTrackingTarget)
                    } else {
                        client.send(.pinTrackingTarget(x: 0.5, y: 0.5), haptic: .directionUp)
                    }
                    dismiss()
                } label: {
                    Label(
                        client.status.isSubjectPinned ? "Cancel Target Follow" : "Follow Center Target",
                        systemImage: client.status.isSubjectPinned ? "xmark.circle" : "scope"
                    )
                }
                Button {
                    client.send(.toggleSubjectTracking)
                } label: {
                    HStack {
                        Text("AI Tracking")
                        Spacer()
                        Text(client.status.isSubjectTrackingEnabled ? "ON" : "OFF")
                            .foregroundStyle(client.status.isSubjectTrackingEnabled ? .cyan : .secondary)
                    }
                }
            }

            if client.status.supportsManualZoom {
                Section("Zoom") {
                    HStack(spacing: 6) {
                        if client.status.supportsUltraWideZoom {
                            zoomStopButton(".5", value: 0.5)
                        }
                        zoomStopButton("1×", value: 1.0)
                        zoomStopButton("2×", value: 2.0)
                        zoomStopButton("3×", value: 3.0)
                    }
                }
            }

            Section("Controls") {
                Button {
                    client.send(.toggleViewfinderBlackout)
                } label: {
                    HStack {
                        Text("iPhone OLED")
                        Spacer()
                        Text(client.status.isViewfinderBlackoutActive ? "AOD" : "ON")
                            .foregroundStyle(client.status.isViewfinderBlackoutActive ? .cyan : .secondary)
                    }
                }
                Button {
                    client.send(.toggleHDR)
                } label: {
                    HStack {
                        Text("HDR")
                        Spacer()
                        Text(client.status.isHDR ? "ON" : "OFF")
                            .foregroundStyle(client.status.isHDR ? .yellow : .secondary)
                    }
                }
                Button {
                    client.send(.toggleFocusLock)
                } label: {
                    HStack {
                        Text("Focus Lock")
                        Spacer()
                        Text(client.status.isFocusLocked ? "LOCKED" : "AF")
                            .foregroundStyle(client.status.isFocusLocked ? .yellow : .secondary)
                    }
                }
            }

            Section("Status") {
                LabeledContent("Spec", value: client.status.profileShortLabel)
                LabeledContent("Thermal", value: client.status.thermalCompactBadge)
            }
        }
    }

    private func zoomStopButton(_ label: String, value: Double) -> some View {
        let active = abs(client.status.zoomFactor - value) < 0.15
        return Button(label) {
            client.send(.setZoomFactor(value))
            dismiss()
        }
        .font(.caption2.weight(.bold))
        .foregroundStyle(active ? .yellow : .white)
        .buttonStyle(.bordered)
        .controlSize(.mini)
    }
}
