import SpatiallyCore
import SwiftUI
import UIKit

/// Native iOS Optics, Calibration, In-App MCP Service & Hardware Benchmark settings screen.
/// Uses semantic system grouped Form styling with full Light & Dark support,
/// Dynamic Type, tabular numerals, and accessible slider value readouts.
struct CalibrationSettingsView: View {
    @EnvironmentObject private var viewModel: SpatialCameraViewModel
    @State private var showResetConfirmation = false
    @State private var copiedLabel: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(viewModel.t(.languagePickerLabel), selection: $viewModel.language) {
                        ForEach(SpatiallyLanguage.allCases) { lang in
                            Text(lang.nativeDisplayName).tag(lang)
                        }
                    }
                    .accessibilityIdentifier("appLanguagePicker")
                } header: {
                    Text(viewModel.t(.languageSectionHeader))
                } footer: {
                    Text(viewModel.t(.languageSectionFooter))
                }

                Section {
                    let forecast = viewModel.thermalForecast
                    LabeledContent(viewModel.t(.powerTierLabel)) {
                        Text(forecast.powerTier.localizedLabel(in: viewModel.language))
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(forecast.powerTier == .highPower ? Color.orange : (forecast.powerTier == .balanced ? SpatiallyTokens.accent : Color.green))
                    }
                    LabeledContent(viewModel.t(.thermalCurrentStateLabel)) {
                        Text(forecast.thermalLevel.localizedLabel(in: viewModel.language))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(forecast.riskLevel == .comfortable ? Color.green : Color.orange)
                    }
                    LabeledContent(viewModel.t(.thermalHotPredictionLabel)) {
                        Text(forecast.hotCountdownText(language: viewModel.language))
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                    }
                    LabeledContent(viewModel.t(.thermalRemainingLabel)) {
                        Text(forecast.remainingRecordingText(language: viewModel.language))
                            .font(.subheadline.monospacedDigit().weight(.bold))
                            .foregroundStyle(SpatiallyTokens.accent)
                    }
                    LabeledContent(viewModel.t(.thermalBottleneckLabel)) {
                        Text(forecast.limitingFactor == .thermal ? viewModel.t(.thermalLimitByHeat) : viewModel.t(.thermalLimitByStorage))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    Toggle(viewModel.t(.coolingAutoDimToggle), isOn: $viewModel.autoDimScreenDuringRecording)
                    Toggle(viewModel.t(.coolingAutoEISOffToggle), isOn: $viewModel.autoDisableEISForCooling)
                } header: {
                    Text(viewModel.t(.thermalSectionHeader))
                }

                Section {
                    Toggle("Enable In-App MCP Service", isOn: Binding(
                        get: { viewModel.mcpServerEnabled },
                        set: { viewModel.setMCPServerEnabled($0) }
                    ))
                    .accessibilityIdentifier("mcpServiceToggle")

                    Toggle("Allow LAN Wi-Fi Access", isOn: Binding(
                        get: { viewModel.mcpAllowLAN },
                        set: {
                            viewModel.mcpAllowLAN = $0
                            if viewModel.mcpServerEnabled {
                                viewModel.restartMCPServer()
                            }
                        }
                    ))

                    LabeledContent("MCP Service (JSON-RPC)") {
                        Text(viewModel.mcpServiceEndpointURL)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(SpatiallyTokens.accent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    LabeledContent("In-App MCP Page") {
                        Text(viewModel.mcpPageEndpointURL)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(SpatiallyTokens.accent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    LabeledContent("Phone-AI REST API") {
                        Text("\(viewModel.mcpBaseURLString)/api/v1/command")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(SpatiallyTokens.accent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    LabeledContent("Live Preview JPEG") {
                        Text("\(viewModel.mcpBaseURLString)/api/v1/preview.jpg")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    LabeledContent("Shortcuts / URL Scheme") {
                        Text("spatially://capture?action=photo")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    LabeledContent("Apple Watch Remote") {
                        Text(viewModel.isAppleWatchConnected ? "Connected · Live Preview" : "Ready (WatchConnectivity)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(viewModel.isAppleWatchConnected ? Color.green : .secondary)
                    }

                    #if targetEnvironment(simulator)
                    Toggle("FakeCamera Stereo Input (Simulator)", isOn: Binding(
                        get: { viewModel.isFakeCameraActive },
                        set: { viewModel.setFakeCameraEnabled($0) }
                    ))
                    .accessibilityIdentifier("fakeCameraSimulatorToggle")
                    #endif

                    LabeledContent("Bearer Token") {
                        Text(viewModel.mcpSessionToken)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    HStack(spacing: SpatiallyTokens.Spacing.xs) {
                        Button {
                            UIPasteboard.general.string = "npx ai-proxy add \(viewModel.mcpPageEndpointURL)"
                            copiedLabel = "Copied ai-proxy command"
                        } label: {
                            Label("Copy ai-proxy", systemImage: "doc.on.doc")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .liquidGlassButtonStyle(prominent: false)
                        .minimumTouchTarget()

                        Button {
                            UIPasteboard.general.string = viewModel.mcpSessionToken
                            copiedLabel = "Copied Bearer token"
                        } label: {
                            Label("Copy Token", systemImage: "key")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .liquidGlassButtonStyle(prominent: false)
                        .minimumTouchTarget()

                        Spacer()

                        Button {
                            viewModel.rotateMCPSessionToken()
                            copiedLabel = "Rotated session token"
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .minimumTouchTarget()
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Rotate MCP session token")
                    }

                    if let copiedLabel {
                        Text(copiedLabel)
                            .font(.caption2)
                            .foregroundStyle(SpatiallyTokens.accent)
                    }

                    if !viewModel.mcpRecentLogs.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Recent AI Agent Calls")
                                .font(.caption.weight(.semibold))
                            ForEach(viewModel.mcpRecentLogs.prefix(4), id: \.self) { entry in
                                Text(entry)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text(viewModel.t(.mcpSectionHeader))
                } footer: {
                    Text("External AI agents (Claude, Cursor, Antigravity, ai-proxy) can connect to POST /mcp or GET /mcp.html on this iPhone to inspect camera telemetry, switch 4K HDR presets, adjust EV/calibration, and trigger recording.")
                }

                Section {
                    LabeledContent("Dock Status") {
                        Text(viewModel.dockKitState.isDocked ? viewModel.dockKitState.accessoryName : "Waiting for NFC Tap (Flow 3 Pro)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(viewModel.dockKitState.isDocked ? SpatiallyTokens.accent : .secondary)
                    }

                    Picker("Tracking Mode", selection: Binding(
                        get: { viewModel.dockKitState.trackingMode },
                        set: { viewModel.setDockKitTrackingMode($0) }
                    )) {
                        ForEach(DockKitTrackingMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }

                    Picker("Framing Position", selection: Binding(
                        get: { viewModel.dockKitState.framingPosition },
                        set: { viewModel.setDockKitFraming($0) }
                    )) {
                        ForEach(DockKitFramingPosition.allCases) { pos in
                            Text(pos.displayName).tag(pos)
                        }
                    }

                    Toggle("Stereo-Safe Pan/Tilt Speed Limit", isOn: Binding(
                        get: { viewModel.dockKitState.stereoSafeSpeedLimitEnabled },
                        set: { viewModel.setDockKitStereoSafeLimit($0) }
                    ))

                    if viewModel.dockKitState.isDocked {
                        LabeledContent("Live Gimbal Angles") {
                            Text(String(
                                format: "Yaw %.1f° · Pitch %.1f°",
                                viewModel.dockKitState.yawDegrees,
                                viewModel.dockKitState.pitchDegrees
                            ))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: SpatiallyTokens.Spacing.xs) {
                        Button {
                            viewModel.recenterDockKitGimbal()
                        } label: {
                            Label("Recenter", systemImage: "scope")
                                .font(.caption.weight(.semibold))
                        }
                        .liquidGlassButtonStyle(prominent: false)
                        .minimumTouchTarget()

                        Button {
                            viewModel.animateDockKitGimbal(.wakeup)
                        } label: {
                            Label("Wakeup Nod", systemImage: "hand.wave")
                                .font(.caption.weight(.semibold))
                        }
                        .liquidGlassButtonStyle(prominent: false)
                        .minimumTouchTarget()
                    }
                } header: {
                    Text("Apple DockKit Gimbal (Insta360 Flow 3 Pro NFC)")
                } footer: {
                    Text("Tap iPhone onto a DockKit-certified NFC gimbal (such as Insta360 Flow 3 Pro) to automatically link subject tracking, physical shutter recording, and stereo-safe cinema speed limits.")
                }

                Section {
                    let range = viewModel.activeProfile.bitrateRangeMbps
                    VStack(alignment: .leading, spacing: SpatiallyTokens.Spacing.xs) {
                        HStack {
                            Text("Target MV-HEVC Bitrate")
                            Spacer()
                            Text("\(Int(viewModel.bitrateMbps)) Mbps")
                                .font(.subheadline.monospacedDigit().weight(.semibold))
                                .foregroundStyle(SpatiallyTokens.accent)
                        }
                        Slider(
                            value: Binding(
                                get: { viewModel.bitrateMbps },
                                set: { viewModel.updateBitrate($0) }
                            ),
                            in: range,
                            step: 2
                        )
                        .accessibilityLabel("Target MV-HEVC Bitrate")
                        .accessibilityValue("\(Int(viewModel.bitrateMbps)) megabits per second")

                        Text(
                            String(
                                format: "Estimated storage: %.0f MB/min (%.1f GB/hr)",
                                viewModel.activeProfile.megabytesPerMinute,
                                viewModel.activeProfile.gigabytesPerHour
                            )
                        )
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, SpatiallyTokens.Spacing.xxs)
                } header: {
                    Text("Encoding & Storage Budget")
                }

                Section {
                    calibrationSlider(
                        title: "Ultra-Wide Crop Scale",
                        value: Binding(
                            get: { viewModel.calibration.ultraWideCropScale },
                            set: { viewModel.calibration.ultraWideCropScale = $0 }
                        ),
                        range: 1.70...2.20,
                        formatted: String(format: "%.2f×", viewModel.calibration.ultraWideCropScale),
                        spoken: String(format: "%.2f times", viewModel.calibration.ultraWideCropScale)
                    )

                    calibrationSlider(
                        title: "Vertical Rectification",
                        value: Binding(
                            get: { viewModel.calibration.verticalRectificationOffset },
                            set: { viewModel.calibration.verticalRectificationOffset = $0 }
                        ),
                        range: -0.05...0.05,
                        formatted: String(format: "%+.3f", viewModel.calibration.verticalRectificationOffset),
                        spoken: String(format: "%+.3f normalized offset", viewModel.calibration.verticalRectificationOffset)
                    )

                    calibrationSlider(
                        title: "Convergence / Disparity",
                        value: Binding(
                            get: { viewModel.calibration.convergenceShiftNormalized },
                            set: { viewModel.calibration.convergenceShiftNormalized = $0 }
                        ),
                        range: -0.05...0.05,
                        formatted: String(format: "%+.3f", viewModel.calibration.convergenceShiftNormalized),
                        spoken: String(format: "%+.3f disparity shift", viewModel.calibration.convergenceShiftNormalized)
                    )

                    calibrationSlider(
                        title: "Roll Alignment",
                        value: Binding(
                            get: { viewModel.calibration.rollCorrectionDegrees },
                            set: { viewModel.calibration.rollCorrectionDegrees = $0 }
                        ),
                        range: -3.0...3.0,
                        formatted: String(format: "%+.2f°", viewModel.calibration.rollCorrectionDegrees),
                        spoken: String(format: "%+.2f degrees", viewModel.calibration.rollCorrectionDegrees)
                    )

                    Button("Reset iPhone 15 Pro Optical Defaults", role: .destructive) {
                        showResetConfirmation = true
                    }
                    .minimumTouchTarget()
                } header: {
                    Text("Route B Stereo Rectification (Metal)")
                } footer: {
                    Text("Aligns the Ultra-Wide 0.5× sensor onto the Wide 1× optical plane to prevent vertical ghosting on Apple Vision Pro.")
                }

                Section("MV-HEVC Metadata Preview") {
                    let descriptor = MVHEVCDescriptor.make(
                        profile: viewModel.activeProfile,
                        calibration: viewModel.calibration
                    )
                    ForEach(descriptor.compressionPropertiesSummary().sorted(by: { $0.key < $1.key }), id: \.key) { key, value in
                        LabeledContent(key) {
                            Text(value)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Vision Pro Recording Benchmarks") {
                    ForEach(HardwareBenchmarkTier.referenceTiers) { tier in
                        VStack(alignment: .leading, spacing: SpatiallyTokens.Spacing.xxs) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(tier.name)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(String(format: "%.2f GB/m", tier.gigabytesPerMinute))
                                    .font(.caption.monospacedDigit().weight(.medium))
                                    .foregroundStyle(SpatiallyTokens.accent)
                            }
                            Text("\(tier.resolutionPerEye) · \(tier.frameRate)fps · \(tier.fovDegrees)° FOV")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(tier.workflowNotes)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .navigationTitle(viewModel.t(.opticsTitle))
            .navigationBarTitleDisplayMode(.large)
            .confirmationDialog(
                "Reset optical calibration to iPhone 15 Pro factory defaults?",
                isPresented: $showResetConfirmation,
                titleVisibility: .visible
            ) {
                Button("Reset Defaults", role: .destructive) {
                    viewModel.calibration = .iPhone15ProDefault
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private func calibrationSlider(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        formatted: String,
        spoken: String
    ) -> some View {
        VStack(alignment: .leading, spacing: SpatiallyTokens.Spacing.xxs) {
            HStack {
                Text(title)
                Spacer()
                Text(formatted)
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(SpatiallyTokens.accent)
            }
            Slider(value: value, in: range)
                .accessibilityLabel(title)
                .accessibilityValue(spoken)
        }
        .padding(.vertical, 2)
    }
}
