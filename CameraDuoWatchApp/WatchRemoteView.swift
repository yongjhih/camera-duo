import CameraDuoCore
import SwiftUI
import WatchKit

/// Native Apple Watch Camera Remote & Live Spatial Viewfinder Preview for Camera Duo.
/// Supports live viewfinder preview, Digital Crown zoom (0.5×–3.0×), 3s timer shutter,
/// Pause/Resume + in-pause Spatial Photo, Mode switch, HDR & Focus Lock.
struct WatchRemoteView: View {
    @EnvironmentObject private var client: WatchRemoteClient
    @State private var showOptionsSheet = false

    private var minZoom: Double {
        client.status.supportsUltraWideZoom ? 0.5 : 1.0
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let frame = client.livePreviewImage {
                Image(uiImage: frame)
                    .resizable()
                    .scaledToFill()
                    .ignoresSafeArea()
            } else {
                waitingPlaceholder
            }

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
            VStack {
                topStatusBar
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
            through: 3.0,
            by: 0.1,
            sensitivity: .medium,
            isContinuous: false,
            isHapticFeedbackEnabled: true
        )
        .onChange(of: client.crownZoom) { _, newVal in
            client.handleCrownZoomChange(newVal)
        }
        .sheet(isPresented: $showOptionsSheet) {
            WatchRemoteOptionsSheet()
                .environmentObject(client)
        }
    }

    private var waitingPlaceholder: some View {
        VStack(spacing: 6) {
            Image(systemName: client.isPhoneReachable ? "visionpro.fill" : "iphone.radiowaves.left.and.right")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(client.isPhoneReachable ? Color.cyan : Color.secondary)
            Text(client.isPhoneReachable ? "Waiting for Preview…" : "Open Camera Duo on iPhone")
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

            Text(client.status.formattedZoom)
                .font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.yellow)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.62), in: Capsule())
        }
    }

    private var bottomControlsBar: some View {
        let active = client.status.isRecordingOrPaused
        let isPhoto = client.status.mediaKind == .spatialPhoto && !active

        return HStack(spacing: 10) {
            // Left: Pause/Resume when recording, else 3s Timer shutter (Apple Watch Camera classic!)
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

            // Center: Primary Shutter (Red reserved strictly for active recording; White when idle, Yellow ring when paused)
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
                                : (client.status.isPaused ? Color.yellow : Color.white),
                            lineWidth: 2.5
                        )
                        .frame(width: 48, height: 48)
                    if active {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(isActivelyRecording ? Color.red : Color.white)
                            .frame(width: 20, height: 20)
                    } else if isPhoto {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 38, height: 38)
                        Image(systemName: "camera.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.black.opacity(0.76))
                    } else {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 38, height: 38)
                        Image(systemName: "video.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.black.opacity(0.76))
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(!client.isPhoneReachable && !active)
            .accessibilityLabel(active ? "Stop recording" : (isPhoto ? "Capture photo" : "Start recording"))

            // Right: Still Spatial Photo while recording/paused, else Options sheet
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

private struct WatchRemoteOptionsSheet: View {
    @EnvironmentObject private var client: WatchRemoteClient
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section("Mode") {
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
            }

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

            Section("Controls") {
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
            client.crownZoom = value
            client.send(.setZoomFactor(value))
            dismiss()
        }
        .buttonStyle(.bordered)
        .tint(active ? .yellow : .gray)
        .controlSize(.mini)
    }
}
