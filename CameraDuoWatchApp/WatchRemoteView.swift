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

    /// Computes the exact drawn frame of an `.scaledToFit()` `UIImage` inside `containerSize`
    /// so tracking bounding boxes and `SpatialTapGesture` taps map 1:1 with zero aspect-crop offset.
    private static func fittedImageRect(imageSize: CGSize, in containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let imageAspect = imageSize.width / imageSize.height
        let containerAspect = containerSize.width / containerSize.height
        let drawW: CGFloat
        let drawH: CGFloat
        if imageAspect > containerAspect {
            drawW = containerSize.width
            drawH = containerSize.width / imageAspect
        } else {
            drawH = containerSize.height
            drawW = containerSize.height * imageAspect
        }
        return CGRect(
            x: (containerSize.width - drawW) * 0.5,
            y: (containerSize.height - drawH) * 0.5,
            width: drawW,
            height: drawH
        )
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Live viewfinder canvas with direct Tap-to-Follow target selection (DockKit + Vision AI!)
            GeometryReader { geo in
                let imgRect: CGRect = {
                    if let frame = client.livePreviewImage {
                        return Self.fittedImageRect(imageSize: frame.size, in: geo.size)
                    }
                    return CGRect(origin: .zero, size: geo.size)
                }()
                ZStack {
                    if let frame = client.livePreviewImage {
                        Image(uiImage: frame)
                            .resizable()
                            .scaledToFit()
                            .frame(width: geo.size.width, height: geo.size.height)
                    } else {
                        waitingPlaceholder
                            .frame(width: geo.size.width, height: geo.size.height)
                    }

                    // Live Vision/DockKit tracking bounding box aligned 1:1 to fitted preview frame
                    // Matches iPhone & Webapp: dashed Optical Teal for unpinned candidates, solid Optical Teal once locked!
                    if let box = client.status.trackedTargetBox,
                       client.status.isSubjectTrackingEnabled,
                       client.livePreviewImage != nil {
                        let rectW = max(18, CGFloat(box.width) * imgRect.width)
                        let rectH = max(18, CGFloat(box.height) * imgRect.height)
                        let centerX = imgRect.minX + CGFloat(box.x + box.width * 0.5) * imgRect.width
                        let centerY = imgRect.minY + CGFloat(box.y + box.height * 0.5) * imgRect.height
                        if client.status.isSubjectPinned {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(Color.cyan, lineWidth: 2.2)
                                .frame(width: rectW, height: rectH)
                                .position(x: centerX, y: centerY)
                                .animation(.linear(duration: 0.12), value: box)
                                .allowsHitTesting(false)
                        } else {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(
                                    Color.cyan.opacity(0.85),
                                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [5, 3])
                                )
                                .frame(width: rectW, height: rectH)
                                .position(x: centerX, y: centerY)
                                .animation(.linear(duration: 0.12), value: box)
                                .allowsHitTesting(false)
                        }
                    }

                    // Crisp tap reticle feedback when pinning a follow target from Watch
                    if let pt = tapReticlePoint {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.cyan, lineWidth: 2)
                            .frame(width: 34, height: 34)
                            .position(pt)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    SpatialTapGesture()
                        .onEnded { value in
                            guard client.isPhoneReachable, imgRect.width > 1, imgRect.height > 1 else { return }
                            // Ignore stray edge taps near top HUD / close-follow pill or bottom shutter bar
                            let safeTop: CGFloat = (client.status.isSubjectPinned || client.status.isSubjectTrackingEnabled) ? 62 : 34
                            let safeBottom: CGFloat = geo.size.height - 54
                            guard value.location.y >= safeTop && value.location.y <= safeBottom else { return }
                            let nx = min(max(Double((value.location.x - imgRect.minX) / imgRect.width), 0.02), 0.98)
                            let ny = min(max(Double((value.location.y - imgRect.minY) / imgRect.height), 0.02), 0.98)
                            tapReticlePoint = CGPoint(
                                x: imgRect.minX + CGFloat(nx) * imgRect.width,
                                y: imgRect.minY + CGFloat(ny) * imgRect.height
                            )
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
                if client.status.isSubjectPinned || client.status.isSubjectTrackingEnabled {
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
            WatchDockKitGimbalSheet(openOptions: {
                showGimbalSheet = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    showOptionsSheet = true
                }
            })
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
        let pinned = client.status.isSubjectPinned
        return Button {
            tapReticlePoint = nil
            client.send(.clearTrackingTarget, haptic: .click)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: client.status.isDockKitConnected ? "gimbal" : "scope")
                    .font(.system(size: 10, weight: .bold))
                Text(pinned ? (client.status.trackedTargetLabel ?? "跟隨中") : "AI 追蹤中")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .lineLimit(1)
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(pinned ? Color.black : Color.cyan)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                pinned ? Color.cyan.opacity(0.95) : Color.black.opacity(0.76),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .stroke(
                        Color.cyan.opacity(pinned ? 0.0 : 0.75),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(pinned ? "關閉跟隨目標" : "關閉 AI 追蹤")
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
            } else {
                Button {
                    showOptionsSheet = true
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "visionpro.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(client.status.isSpatial3D ? Color.cyan : Color.white.opacity(0.75))
                        Text(client.status.isSpatial3D ? "3D" : "2D")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(client.status.isSpatial3D ? Color.cyan : Color.white)
                        Image(systemName: "ellipsis")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.white.opacity(0.65))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.66), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Camera options")
            }

            Spacer(minLength: 2)

            if client.status.isDockKitConnected {
                Button {
                    showGimbalSheet = true
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "gimbal")
                            .font(.system(size: 9, weight: .bold))
                        Text("搖桿")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                    }
                    .foregroundStyle(.cyan)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.72), in: Capsule())
                    .overlay(Capsule().stroke(Color.cyan.opacity(0.65), lineWidth: 0.9))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("開啟雲台蘑菇頭搖桿")
            }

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
                Button {
                    showOptionsSheet = true
                } label: {
                    Text(client.status.formattedZoom)
                        .font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.yellow)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.62), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Zoom and options")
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

            // Right: Still Spatial Photo while recording/paused, else Direct 蘑菇頭 Gimbal Joystick (when docked) or Options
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
            } else if client.status.isDockKitConnected {
                Button {
                    showGimbalSheet = true
                } label: {
                    Image(systemName: "gimbal")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.cyan)
                        .frame(width: 34, height: 34)
                        .background(Color.black.opacity(0.72), in: Circle())
                        .overlay(Circle().stroke(Color.cyan.opacity(0.65), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("開啟 DockKit 雲台蘑菇頭搖桿")
            } else {
                Button {
                    showOptionsSheet = true
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(Color.black.opacity(0.68), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remote camera options")
            }
        }
        .padding(.vertical, 2)
    }
}

/// Dedicated Apple Watch DockKit Virtual Analog Joystick (蘑菇頭) with live viewfinder backdrop.
private struct WatchDockKitGimbalSheet: View {
    @EnvironmentObject private var client: WatchRemoteClient
    let openOptions: () -> Void
    @State private var stickOffset: CGSize = .zero
    @State private var isDraggingStick = false
    @State private var lastSendAt: TimeInterval = 0
    @State private var activeVelocity: (yaw: Double, pitch: Double) = (0, 0)
    @State private var heartbeatTask: Task<Void, Never>?
    @State private var liveVelocityText = "拖曳蘑菇頭控制雲台"

    private let wellDiameter: CGFloat = 114
    private let puckDiameter: CGFloat = 44
    private let maxRadius: CGFloat = 35
    private let deadzone: CGFloat = 0.14
    private let maxYawRad: Double = 0.85
    private let maxPitchRad: Double = 0.65

    private func curvedSpeed(_ normalized: Double, maxSpeed: Double) -> Double {
        let mag = abs(normalized)
        guard mag >= Double(deadzone) else { return 0 }
        let scaled = (mag - Double(deadzone)) / (1.0 - Double(deadzone))
        return (normalized >= 0 ? 1.0 : -1.0) * pow(scaled, 1.45) * maxSpeed
    }

    var body: some View {
        ZStack {
            // Subtle live camera preview backdrop so the user sees gimbal pan/tilt in real time!
            if let frame = client.livePreviewImage {
                Image(uiImage: frame)
                    .resizable()
                    .scaledToFit()
                    .opacity(0.32)
                    .ignoresSafeArea()
            } else {
                Color.black.ignoresSafeArea()
            }

            VStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "gimbal")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(client.status.isDockKitConnected ? .cyan : .secondary)
                    Text(liveVelocityText)
                        .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(isDraggingStick ? .cyan : .white.opacity(0.85))
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.black.opacity(0.62), in: Capsule())

                // 360° Virtual Analog Thumbstick (蘑菇頭)
                ZStack {
                    Circle()
                        .fill(Color.black.opacity(0.58))
                        .frame(width: wellDiameter, height: wellDiameter)
                        .overlay(
                            Circle()
                                .stroke(isDraggingStick ? Color.cyan : Color.white.opacity(0.28), lineWidth: 1.5)
                        )

                    Circle()
                        .stroke(Color.white.opacity(0.16), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .frame(width: wellDiameter - 30, height: wellDiameter - 30)

                    // Subtle N/S/E/W directional chevrons
                    Image(systemName: "chevron.up")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.45))
                        .offset(y: -(wellDiameter / 2 - 10))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.45))
                        .offset(y: wellDiameter / 2 - 10)
                    Image(systemName: "chevron.left")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.45))
                        .offset(x: -(wellDiameter / 2 - 10))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.45))
                        .offset(x: wellDiameter / 2 - 10)

                    // Draggable Thumbstick Puck (44×44 pt touch target)
                    ZStack {
                        Circle()
                            .fill(isDraggingStick ? Color.cyan : Color.white.opacity(0.18))
                            .frame(width: puckDiameter, height: puckDiameter)
                            .overlay(
                                Circle()
                                    .stroke(isDraggingStick ? Color.white : Color.cyan.opacity(0.75), lineWidth: 2)
                            )
                        Circle()
                            .fill(isDraggingStick ? Color.black : Color.cyan)
                            .frame(width: 10, height: 10)
                    }
                    .offset(stickOffset)
                    .animation(isDraggingStick ? nil : .spring(response: 0.22, dampingFraction: 0.72), value: stickOffset)
                }
                .contentShape(Circle())
                .onTapGesture(count: 2) {
                    client.send(.dockKitRecenter, haptic: .success)
                    liveVelocityText = "已回正"
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !isDraggingStick {
                                isDraggingStick = true
                                WKInterfaceDevice.current().play(.click)
                                heartbeatTask?.cancel()
                                heartbeatTask = Task { @MainActor in
                                    while !Task.isCancelled && isDraggingStick {
                                        try? await Task.sleep(nanoseconds: 180_000_000)
                                        guard !Task.isCancelled && isDraggingStick else { break }
                                        let v = activeVelocity
                                        if abs(v.yaw) > 0.005 || abs(v.pitch) > 0.005 {
                                            client.send(.dockKitNudge(yawSpeedRadPerSec: v.yaw, pitchSpeedRadPerSec: v.pitch), haptic: nil)
                                        }
                                    }
                                }
                            }
                            let center = wellDiameter / 2
                            var dx = value.location.x - center
                            var dy = value.location.y - center
                            let dist = hypot(dx, dy)
                            if dist > maxRadius {
                                let ratio = maxRadius / dist
                                dx *= ratio
                                dy *= ratio
                            }
                            stickOffset = CGSize(width: dx, height: dy)

                            let normX = Double(dx / maxRadius)
                            let normY = Double(-dy / maxRadius) // Up = positive pitch
                            let yaw = curvedSpeed(normX, maxSpeed: maxYawRad)
                            let pitch = curvedSpeed(normY, maxSpeed: maxPitchRad)
                            activeVelocity = (yaw, pitch)
                            liveVelocityText = String(format: "Y %+.2f · P %+.2f", yaw, pitch)

                            let now = Date().timeIntervalSinceReferenceDate
                            if now - lastSendAt >= 0.12 {
                                lastSendAt = now
                                client.send(.dockKitNudge(yawSpeedRadPerSec: yaw, pitchSpeedRadPerSec: pitch), haptic: nil)
                            }
                        }
                        .onEnded { _ in
                            heartbeatTask?.cancel()
                            heartbeatTask = nil
                            isDraggingStick = false
                            activeVelocity = (0, 0)
                            stickOffset = .zero
                            lastSendAt = 0
                            liveVelocityText = "拖曳蘑菇頭控制雲台"
                            client.send(.dockKitNudge(yawSpeedRadPerSec: 0, pitchSpeedRadPerSec: 0), haptic: .click)
                        }
                )
                .accessibilityLabel("DockKit 雲台蘑菇頭搖桿，拖曳調整方向，雙擊回正")

                // Compact Quick Action Row: Recenter + Follow/Close + Options
                HStack(spacing: 5) {
                    Button {
                        client.send(.dockKitRecenter, haptic: .success)
                        liveVelocityText = "已回正"
                    } label: {
                        Label("回正", systemImage: "scope")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    let trackingActive = client.status.isSubjectPinned || client.status.isSubjectTrackingEnabled
                    Button {
                        if trackingActive {
                            client.send(.clearTrackingTarget, haptic: .click)
                        } else {
                            client.send(.pinTrackingTarget(x: 0.5, y: 0.5), haptic: .directionUp)
                        }
                    } label: {
                        Label(
                            trackingActive ? "關跟隨" : "跟中心",
                            systemImage: trackingActive ? "xmark.circle.fill" : "viewfinder"
                        )
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(trackingActive ? .black : .cyan)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(
                            trackingActive ? Color.cyan : Color.cyan.opacity(0.22),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)

                    Button(action: openOptions) {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 26)
                            .background(Color.white.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("相機選項")
                }
                .padding(.horizontal, 4)
            }
            .padding(.vertical, 2)
        }
        .onDisappear {
            heartbeatTask?.cancel()
            heartbeatTask = nil
            if isDraggingStick {
                isDraggingStick = false
                activeVelocity = (0, 0)
                client.send(.dockKitNudge(yawSpeedRadPerSec: 0, pitchSpeedRadPerSec: 0), haptic: nil)
            }
        }
        .navigationTitle("雲台搖桿")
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
                    if client.status.isSubjectPinned || client.status.isSubjectTrackingEnabled {
                        client.send(.clearTrackingTarget, haptic: .click)
                    } else {
                        client.send(.pinTrackingTarget(x: 0.5, y: 0.5), haptic: .directionUp)
                    }
                    dismiss()
                } label: {
                    Label(
                        (client.status.isSubjectPinned || client.status.isSubjectTrackingEnabled)
                            ? "關閉跟隨 / 停止追蹤"
                            : "鎖定中心目標跟隨",
                        systemImage: (client.status.isSubjectPinned || client.status.isSubjectTrackingEnabled)
                            ? "xmark.circle.fill"
                            : "scope"
                    )
                    .foregroundStyle((client.status.isSubjectPinned || client.status.isSubjectTrackingEnabled) ? .cyan : .primary)
                }
                Button {
                    if client.status.isSubjectTrackingEnabled {
                        client.send(.clearTrackingTarget, haptic: .click)
                    } else {
                        client.send(.toggleSubjectTracking, haptic: .click)
                    }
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
