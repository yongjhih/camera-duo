import AVFoundation
import SpatiallyCore
import SwiftUI

struct CameraSessionPreviewRepresentable: UIViewRepresentable {
    let route: CaptureRoute
    let routeASession: AVCaptureSession
    let routeBEngine: RouteBMultiCamCaptureEngine

    func makeUIView(context: Context) -> PreviewContainerView {
        let view = PreviewContainerView()
        view.previewLayer.videoGravity = .resizeAspectFill
        attach(to: view)
        return view
    }

    func updateUIView(_ uiView: PreviewContainerView, context: Context) {
        attach(to: uiView)
    }

    private func attach(to view: PreviewContainerView) {
        switch route {
        case .routeANativeAPI:
            if view.previewLayer.session !== routeASession {
                routeBEngine.detachPreviewLayer(view.previewLayer)
                view.previewLayer.session = routeASession
            }
        case .routeBCustomMultiCam:
            if view.previewLayer.session !== routeBEngine.session {
                routeBEngine.attachPreviewLayer(view.previewLayer)
            }
        }
    }

    final class PreviewContainerView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}

/// Spatialify-inspired Native iOS Pro Spatial Camera Studio.
/// - Top quick-toggle strip: 1-tap Resolution/FPS cycle, HDR toggle, Save Destination & Thermal/Rate telemetry.
/// - Interactive viewfinder: tap-to-focus, long-press AE/AF Lock reticle, stereo horizon grid, Zebra & Focus Peaking badges.
/// - Collapsible pro tool drawer: EV exposure slider, Torch, Timer, Zebra, Focus Peaking, Grid.
/// - Media mode switcher (`SPATIAL VIDEO` / `SPATIAL PHOTO`) above a tactile 68pt shutter.
/// - Adapts via `verticalSizeClass`: Landscape switches to a pro side-rail layout.
struct CameraStudioView: View {
    @EnvironmentObject private var viewModel: SpatialCameraViewModel
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var reticleIconSize: CGFloat = 42

    @State private var showProToolsDrawer = false
    @State private var showFocusReticle = false

    private var isLandscapeLayout: Bool {
        verticalSizeClass == .compact
    }

    var body: some View {
        ZStack {
            SpatiallyTokens.viewfinderCanvas
                .ignoresSafeArea()

            previewBackdrop

            if isLandscapeLayout {
                landscapeStudioLayout
            } else {
                portraitStudioLayout
            }
        }
        .environment(\.colorScheme, .dark)
        .toolbarBackground(.black.opacity(0.85), for: .tabBar)
        .toolbarColorScheme(.dark, for: .tabBar)
        .onAppear {
            #if targetEnvironment(simulator)
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-ui-tools-open") {
                showProToolsDrawer = true
                showFocusReticle = true
                viewModel.viewfinderTools.showZebraOverexposure = true
                viewModel.viewfinderTools.showFocusPeaking = true
                viewModel.viewfinderTools.setExposureBias(-0.3)
                viewModel.focusViewfinder(at: NormalizedPoint(x: 0.5, y: 0.44), lockAEAF: true)
            } else if args.contains("-ui-demo-tour") {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_400_000_000)
                    withAnimation(.easeOut(duration: 0.25)) {
                        showProToolsDrawer = true
                        showFocusReticle = true
                        viewModel.viewfinderTools.showZebraOverexposure = true
                        viewModel.viewfinderTools.showFocusPeaking = true
                        viewModel.viewfinderTools.setExposureBias(-0.3)
                        viewModel.focusViewfinder(at: NormalizedPoint(x: 0.5, y: 0.44), lockAEAF: true)
                    }
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    withAnimation(.easeOut(duration: 0.2)) {
                        viewModel.selectProfile(.routeB1080p60HDR)
                        showProToolsDrawer = false
                    }
                }
            }
            #endif
        }
    }

    // MARK: - Portrait Layout

    private var portraitStudioLayout: some View {
        VStack(spacing: SpatiallyTokens.Spacing.sm) {
            topQuickBar

            if viewModel.viewfinderTools.isAEAFLocked || viewModel.viewfinderTools.showZebraOverexposure || viewModel.viewfinderTools.showFocusPeaking || viewModel.dockKitState.isDocked {
                monitoringBadgesRow
            }

            if !viewModel.sessionController.warnings.isEmpty {
                warningStack
            }

            Spacer(minLength: SpatiallyTokens.Spacing.sm)

            if showProToolsDrawer {
                proToolsDrawer
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }

            bottomShutterDeck
        }
        .padding(.horizontal, SpatiallyTokens.Spacing.md)
        .padding(.vertical, SpatiallyTokens.Spacing.sm)
    }

    // MARK: - Landscape Layout (Primary Spatial Video Posture)

    private var landscapeStudioLayout: some View {
        HStack(spacing: SpatiallyTokens.Spacing.md) {
            // Left pro rail: quick resolution/HDR toggles + preset stack
            VStack(alignment: .leading, spacing: SpatiallyTokens.Spacing.xs) {
                HStack(spacing: 6) {
                    quickResolutionButton
                    quickHDRButton
                }
                thermalAndRateBadge

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: SpatiallyTokens.Spacing.xs) {
                        ForEach(SpatialCaptureProfile.allPresets) { preset in
                            presetButton(for: preset, compact: true)
                        }
                    }
                }
                .frame(maxWidth: 176)
            }
            .padding(SpatiallyTokens.Spacing.sm)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: SpatiallyTokens.Radius.panel, style: .continuous))

            // Center unobstructed optical viewfinder overlay
            VStack {
                if !viewModel.sessionController.warnings.isEmpty {
                    warningStack
                }
                Spacer()
                if let status = viewModel.statusMessage {
                    Text(status)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, SpatiallyTokens.Spacing.sm)
                        .padding(.vertical, SpatiallyTokens.Spacing.xxs)
                        .background(.ultraThinMaterial, in: Capsule())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Right pro rail: preview mode, shutter, pro tools toggle
            VStack(spacing: SpatiallyTokens.Spacing.sm) {
                previewModeMenu
                Spacer()
                shutterButton
                if viewModel.sessionController.phase.isRecording {
                    recordingTimerLabel
                } else {
                    Text(viewModel.viewfinderTools.mediaKind == .spatialVideo ? "\(viewModel.activeProfile.frameRate) FPS" : "12MP HDR")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                proToolsToggleButton
            }
            .padding(.horizontal, SpatiallyTokens.Spacing.sm)
            .padding(.vertical, SpatiallyTokens.Spacing.md)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: SpatiallyTokens.Radius.panel, style: .continuous))
        }
        .padding(.horizontal, SpatiallyTokens.Spacing.md)
        .padding(.vertical, SpatiallyTokens.Spacing.xs)
    }

    // MARK: - Interactive Optical Viewfinder

    private var previewBackdrop: some View {
        GeometryReader { geo in
            ZStack {
                #if targetEnvironment(simulator)
                LinearGradient(
                    colors: [Color(white: 0.11), Color(white: 0.03)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()
                #else
                CameraSessionPreviewRepresentable(
                    route: viewModel.activeProfile.route,
                    routeASession: viewModel.routeAEngine.session,
                    routeBEngine: viewModel.routeBEngine
                )
                .ignoresSafeArea()
                #endif

                if viewModel.viewfinderTools.showHorizonGrid {
                    stereoGridOverlay(size: geo.size)
                }

                #if targetEnvironment(simulator)
                VStack(spacing: SpatiallyTokens.Spacing.xs) {
                    Image(systemName: "visionpro")
                        .font(.system(size: reticleIconSize, weight: .light))
                        .foregroundStyle(SpatiallyTokens.accent)
                        .accessibilityHidden(true)

                    Text("Dual-Camera Stereo Preview")
                        .font(.headline)
                        .foregroundStyle(.primary)

                    Text("Wide 1× (Left) · Ultra-Wide 0.5× Rectified (Right)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    Text("\(viewModel.previewMode.displayName) · \(viewModel.activeProfile.dimensions.label) · \(viewModel.viewfinderTools.formattedEV)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(SpatiallyTokens.accent)
                        .padding(.top, 2)
                }
                .padding(.horizontal, SpatiallyTokens.Spacing.lg)
                #endif

                if showFocusReticle || viewModel.viewfinderTools.isAEAFLocked {
                    let pt = viewModel.viewfinderTools.focusPoint
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Color.yellow, lineWidth: 1.5)
                        .frame(width: 68, height: 68)
                        .position(x: pt.x * geo.size.width, y: pt.y * geo.size.height)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { location in
                let nx = location.x / max(1, geo.size.width)
                let ny = location.y / max(1, geo.size.height)
                viewModel.focusViewfinder(at: NormalizedPoint(x: nx, y: ny), lockAEAF: false)
                showFocusReticle = true
            }
            .onLongPressGesture(minimumDuration: 0.45) {
                viewModel.focusViewfinder(at: viewModel.viewfinderTools.focusPoint, lockAEAF: true)
                showFocusReticle = true
            }
        }
    }

    private func stereoGridOverlay(size: CGSize) -> some View {
        Path { path in
            // Rule of thirds
            for factor in [1.0 / 3.0, 2.0 / 3.0] {
                path.move(to: CGPoint(x: size.width * factor, y: size.height * 0.14))
                path.addLine(to: CGPoint(x: size.width * factor, y: size.height * 0.82))
                path.move(to: CGPoint(x: size.width * 0.08, y: size.height * factor))
                path.addLine(to: CGPoint(x: size.width * 0.92, y: size.height * factor))
            }
            // Center optical horizon level
            path.move(to: CGPoint(x: size.width * 0.36, y: size.height * 0.5))
            path.addLine(to: CGPoint(x: size.width * 0.45, y: size.height * 0.5))
            path.move(to: CGPoint(x: size.width * 0.55, y: size.height * 0.5))
            path.addLine(to: CGPoint(x: size.width * 0.64, y: size.height * 0.5))
        }
        .stroke(Color.white.opacity(0.16), lineWidth: 0.75)
        .accessibilityHidden(true)
    }

    // MARK: - Top Spatialify-Style Quick Bar

    private var topQuickBar: some View {
        HStack(spacing: SpatiallyTokens.Spacing.xs) {
            quickResolutionButton
            quickHDRButton
            Spacer(minLength: 4)
            thermalAndRateBadge
        }
    }

    private var quickResolutionButton: some View {
        Button {
            viewModel.cycleQuickResolution()
        } label: {
            Text("\(viewModel.activeProfile.dimensions.width >= 3840 ? "4K" : "1080p") · \(viewModel.activeProfile.frameRate)")
                .font(.caption.monospacedDigit().weight(.semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 12)
                .frame(minHeight: SpatiallyTokens.minTouchTarget)
                .background(.regularMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(viewModel.sessionController.phase.isRecording)
        .accessibilityLabel("Resolution and frame rate")
        .accessibilityValue("\(viewModel.activeProfile.dimensions.label), \(viewModel.activeProfile.frameRate) frames per second")
        .accessibilityHint("Tap to cycle spatial capture resolution and frame rate")
    }

    private var quickHDRButton: some View {
        let isHDR = viewModel.activeProfile.hdrMode.isHDR
        return Button {
            viewModel.toggleQuickHDR()
        } label: {
            Text(isHDR ? "HDR" : "SDR")
                .font(.caption.weight(.bold))
                .foregroundStyle(isHDR ? Color.black : Color.primary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 12)
                .frame(minHeight: SpatiallyTokens.minTouchTarget)
                .background(isHDR ? SpatiallyTokens.accent : Color.white.opacity(0.14), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(viewModel.sessionController.phase.isRecording)
        .accessibilityLabel("Dynamic range")
        .accessibilityValue(viewModel.activeProfile.hdrMode.label)
        .accessibilityHint("Tap to toggle 10-bit HLG HDR")
    }

    private var thermalAndRateBadge: some View {
        let estimate = viewModel.sessionController.currentStorageEstimate(at: Date().timeIntervalSince1970)
        return HStack(spacing: 6) {
            Circle()
                .fill(thermalColor)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(viewModel.viewfinderTools.saveDestination.shortLabel)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
            Text("·")
                .accessibilityHidden(true)
            Text(String(format: "%.0f MB/m", estimate.megabytesPerMinute))
                .font(.caption2.monospacedDigit())
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 12)
        .frame(minHeight: SpatiallyTokens.minTouchTarget)
        .background(.regularMaterial, in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Saving to \(viewModel.viewfinderTools.saveDestination.displayName), thermal state \(viewModel.sessionController.thermalLevel.label), \(Int(estimate.megabytesPerMinute)) megabytes per minute")
    }

    private var monitoringBadgesRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: SpatiallyTokens.Spacing.xs) {
                if viewModel.viewfinderTools.isAEAFLocked {
                    Button {
                        viewModel.unlockAEAF()
                        showFocusReticle = false
                    } label: {
                        Text("AE/AF LOCK")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.black)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.yellow, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Tap to unlock focus and exposure")
                }

                if viewModel.dockKitState.isDocked {
                    Menu {
                        Picker("Tracking", selection: Binding(
                            get: { viewModel.dockKitState.trackingMode },
                            set: { viewModel.setDockKitTrackingMode($0) }
                        )) {
                            ForEach(DockKitTrackingMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        Picker("Framing", selection: Binding(
                            get: { viewModel.dockKitState.framingPosition },
                            set: { viewModel.setDockKitFraming($0) }
                        )) {
                            ForEach(DockKitFramingPosition.allCases) { pos in
                                Text(pos.displayName).tag(pos)
                            }
                        }
                        Divider()
                        Button("Recenter Gimbal", systemImage: "scope") {
                            viewModel.recenterDockKitGimbal()
                        }
                    } label: {
                        Label(viewModel.dockKitState.statusBadgeText, systemImage: "gyroscope")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(SpatiallyTokens.accent)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .accessibilityLabel("Apple DockKit Gimbal: \(viewModel.dockKitState.statusBadgeText)")
                }

                if viewModel.viewfinderTools.showZebraOverexposure {
                    Label("Zebra", systemImage: "sun.max.trianglebadge.exclamationmark")
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(.regularMaterial, in: Capsule())
                }

                if viewModel.viewfinderTools.showFocusPeaking {
                    Label("Peaking", systemImage: "viewfinder.circle")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(SpatiallyTokens.accent)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(.regularMaterial, in: Capsule())
                }
            }
        }
    }

    // MARK: - Collapsible Pro Tools Drawer (Spatialify EV / Torch / Timer / Monitors)

    private var proToolsDrawer: some View {
        VStack(spacing: SpatiallyTokens.Spacing.sm) {
            HStack(spacing: SpatiallyTokens.Spacing.xs) {
                toolPill(
                    title: viewModel.viewfinderTools.torchMode == .off ? "Torch" : "Torch \(viewModel.viewfinderTools.torchMode.label)",
                    systemImage: viewModel.viewfinderTools.torchMode == .off ? "bolt.slash" : "bolt.fill",
                    active: viewModel.viewfinderTools.torchMode != .off
                ) {
                    viewModel.viewfinderTools.cycleTorch()
                }

                toolPill(
                    title: viewModel.viewfinderTools.timerOption == .off ? "Timer" : viewModel.viewfinderTools.timerOption.label,
                    systemImage: "timer",
                    active: viewModel.viewfinderTools.timerOption != .off
                ) {
                    viewModel.viewfinderTools.cycleTimer()
                }

                toolPill(
                    title: "Zebra",
                    systemImage: "sun.max",
                    active: viewModel.viewfinderTools.showZebraOverexposure
                ) {
                    viewModel.viewfinderTools.showZebraOverexposure.toggle()
                }

                toolPill(
                    title: "Peaking",
                    systemImage: "scope",
                    active: viewModel.viewfinderTools.showFocusPeaking
                ) {
                    viewModel.viewfinderTools.showFocusPeaking.toggle()
                }
            }

            HStack(spacing: SpatiallyTokens.Spacing.sm) {
                Label(viewModel.viewfinderTools.formattedEV, systemImage: "plusminus")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(SpatiallyTokens.accent)
                    .frame(width: 82, alignment: .leading)

                Slider(
                    value: Binding(
                        get: { viewModel.viewfinderTools.exposureBiasEV },
                        set: { viewModel.viewfinderTools.setExposureBias($0) }
                    ),
                    in: ViewfinderToolsState.evRange,
                    step: 0.1
                )
                .accessibilityLabel("Exposure compensation")
                .accessibilityValue(viewModel.viewfinderTools.formattedEV)

                Button {
                    viewModel.viewfinderTools.showHorizonGrid.toggle()
                } label: {
                    Image(systemName: viewModel.viewfinderTools.showHorizonGrid ? "grid" : "grid.circle")
                        .foregroundStyle(viewModel.viewfinderTools.showHorizonGrid ? SpatiallyTokens.accent : .secondary)
                        .minimumTouchTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stereo horizon grid")
                .accessibilityValue(viewModel.viewfinderTools.showHorizonGrid ? "On" : "Off")
            }
        }
        .padding(SpatiallyTokens.Spacing.sm)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: SpatiallyTokens.Radius.panel, style: .continuous))
    }

    private func toolPill(title: String, systemImage: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(active ? Color.black : Color.primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: SpatiallyTokens.minTouchTarget)
            .background(
                active ? SpatiallyTokens.accent : Color.white.opacity(0.1),
                in: RoundedRectangle(cornerRadius: SpatiallyTokens.Radius.control, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Bottom Shutter Deck

    private var bottomShutterDeck: some View {
        VStack(spacing: SpatiallyTokens.Spacing.sm) {
            // Spatialify / iOS Camera mode switcher: SPATIAL VIDEO vs SPATIAL PHOTO
            HStack(spacing: SpatiallyTokens.Spacing.md) {
                ForEach(CaptureMediaKind.allCases) { kind in
                    let selected = viewModel.viewfinderTools.mediaKind == kind
                    Button {
                        viewModel.viewfinderTools.mediaKind = kind
                    } label: {
                        Text(kind.displayName)
                            .font(.caption.weight(selected ? .bold : .medium))
                            .foregroundStyle(selected ? SpatiallyTokens.accent : .secondary)
                            .frame(minHeight: 32)
                            .padding(.horizontal, 8)
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.sessionController.phase.isRecording)
                    .accessibilityLabel(kind.accessibilityName)
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                }
            }

            // Preset selector strip
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: SpatiallyTokens.Spacing.xs) {
                    ForEach(SpatialCaptureProfile.allPresets) { preset in
                        presetButton(for: preset, compact: false)
                    }
                }
            }

            // 3-zone hardware shutter row
            HStack(alignment: .center) {
                previewModeMenu
                Spacer()
                shutterButton
                Spacer()
                proToolsToggleButton
            }

            if viewModel.sessionController.phase.isRecording {
                recordingTimerLabel
            } else if let status = viewModel.statusMessage {
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(2)
            }
        }
        .padding(SpatiallyTokens.Spacing.md)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: SpatiallyTokens.Radius.panel, style: .continuous))
    }

    private var proToolsToggleButton: some View {
        Button {
            if reduceMotion {
                showProToolsDrawer.toggle()
            } else {
                withAnimation(.easeOut(duration: 0.2)) {
                    showProToolsDrawer.toggle()
                }
            }
        } label: {
            Label("Tools", systemImage: showProToolsDrawer ? "slider.horizontal.below.square.filled.and.square" : "slider.horizontal.3")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(showProToolsDrawer ? Color.black : Color.primary)
                .padding(.horizontal, SpatiallyTokens.Spacing.sm)
                .frame(minWidth: SpatiallyTokens.minTouchTarget, minHeight: SpatiallyTokens.minTouchTarget)
                .background(
                    showProToolsDrawer ? SpatiallyTokens.accent : Color.white.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: SpatiallyTokens.Radius.control, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Pro camera tools")
        .accessibilityValue(showProToolsDrawer ? "Expanded" : "Collapsed")
        .accessibilityHint("Toggle exposure bias, torch, timer, zebra, and focus peaking controls")
    }

    private var warningStack: some View {
        VStack(alignment: .leading, spacing: SpatiallyTokens.Spacing.xxs) {
            ForEach(Array(viewModel.sessionController.warnings).sorted(by: { $0.rawValue < $1.rawValue }), id: \.self) { warning in
                HStack(alignment: .top, spacing: SpatiallyTokens.Spacing.xs) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                        .accessibilityHidden(true)
                    Text(warning.message)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(SpatiallyTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: SpatiallyTokens.Radius.control, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func presetButton(for preset: SpatialCaptureProfile, compact: Bool) -> some View {
        let isSelected = viewModel.activeProfile.id == preset.id
        return Button {
            if reduceMotion {
                viewModel.selectProfile(preset)
            } else {
                withAnimation(.easeOut(duration: 0.18)) {
                    viewModel.selectProfile(preset)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(preset.name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text("\(preset.route.shortLabel) · \(preset.hdrMode.isHDR ? "10-bit HDR" : "SDR")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: compact ? .infinity : nil, alignment: .leading)
            .padding(.horizontal, SpatiallyTokens.Spacing.sm)
            .padding(.vertical, SpatiallyTokens.Spacing.xs)
            .frame(minHeight: SpatiallyTokens.minTouchTarget)
            .background(
                isSelected ? SpatiallyTokens.accent.opacity(0.24) : Color.white.opacity(0.08),
                in: RoundedRectangle(cornerRadius: SpatiallyTokens.Radius.control, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: SpatiallyTokens.Radius.control, style: .continuous)
                    .stroke(isSelected ? SpatiallyTokens.accent : Color.white.opacity(0.14), lineWidth: isSelected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(viewModel.sessionController.phase.isRecording)
        .accessibilityLabel("\(preset.name), \(preset.route.displayName), \(preset.hdrMode.label)")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private var previewModeMenu: some View {
        Menu {
            Picker("Stereo Preview Mode", selection: $viewModel.previewMode) {
                ForEach(StereoPreviewMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
        } label: {
            Label(viewModel.previewMode.displayName, systemImage: "eye")
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, SpatiallyTokens.Spacing.sm)
                .frame(minWidth: SpatiallyTokens.minTouchTarget, minHeight: SpatiallyTokens.minTouchTarget)
                .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: SpatiallyTokens.Radius.control, style: .continuous))
        }
        .accessibilityLabel("Stereo preview mode")
        .accessibilityValue(viewModel.previewMode.displayName)
    }

    private var recordingTimerLabel: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(SpatiallyTokens.tallyRed)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(formatTime(viewModel.elapsedDisplay))
                .font(.headline.monospacedDigit())
                .foregroundStyle(.primary)
        }
        .accessibilityLabel("Recording duration \(formatTime(viewModel.elapsedDisplay))")
    }

    private var shutterButton: some View {
        let isPhoto = viewModel.viewfinderTools.mediaKind == .spatialPhoto
        let isRecording = viewModel.sessionController.phase.isRecording
        let canStart = viewModel.sessionController.canStartRecording
        return Button {
            if isPhoto {
                viewModel.statusMessage = "Captured 12MP HDR Spatial Photo (\(viewModel.viewfinderTools.saveDestination.shortLabel))"
            } else if reduceMotion {
                viewModel.toggleRecording()
            } else {
                withAnimation(.easeOut(duration: 0.2)) {
                    viewModel.toggleRecording()
                }
            }
        } label: {
            ZStack {
                Circle()
                    .stroke(Color.white, lineWidth: 3.5)
                    .frame(width: 68, height: 68)
                if isPhoto {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 54, height: 54)
                } else {
                    RoundedRectangle(cornerRadius: isRecording ? 8 : 27, style: .continuous)
                        .fill(isRecording || canStart ? SpatiallyTokens.tallyRed : Color.secondary)
                        .frame(width: isRecording ? 28 : 54, height: isRecording ? 28 : 54)
                }
            }
            .frame(minWidth: 68, minHeight: 68)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!isPhoto && !isRecording && !canStart)
        .accessibilityLabel(isPhoto ? "Capture spatial photo" : (isRecording ? "Stop spatial video recording" : "Start spatial video recording"))
    }

    private var thermalColor: Color {
        switch viewModel.sessionController.thermalLevel {
        case .nominal: return .green
        case .fair: return .yellow
        case .serious: return .orange
        case .critical: return SpatiallyTokens.tallyRed
        }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
