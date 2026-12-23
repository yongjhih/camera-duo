import AVFoundation
import AVKit
import SpatiallyCore
import SwiftUI

struct CameraSessionPreviewRepresentable: UIViewRepresentable {
    let route: CaptureRoute
    let routeASession: AVCaptureSession
    let routeBEngine: RouteBMultiCamCaptureEngine
    let videoRotationAngle: CGFloat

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
            if let conn = view.previewLayer.connection,
               conn.isVideoRotationAngleSupported(videoRotationAngle) {
                conn.videoRotationAngle = videoRotationAngle
            }
        case .routeBCustomMultiCam:
            if view.previewLayer.session !== routeBEngine.session {
                routeBEngine.attachPreviewLayer(view.previewLayer)
            }
            routeBEngine.updateVideoRotationAngle(videoRotationAngle)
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
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var reticleIconSize: CGFloat = 42

    @State private var showProToolsDrawer = false
    @State private var showFocusReticle = false
    @State private var viewportSize: CGSize = .zero
    @State private var isPressingPhotoShutter = false
    @State private var quickTakeHoldTask: Task<Void, Never>?
    @State private var shutterFlashOpacity: Double = 0
    @State private var presentedCapturedMedia: LatestCapturedMedia?

    private var formFactor: StudioFormFactor {
        let isMac: Bool
        #if targetEnvironment(macCatalyst)
        isMac = true
        #else
        isMac = ProcessInfo.processInfo.isiOSAppOnMac
        #endif
        return StudioFormFactor.classify(
            width: Double(viewportSize.width),
            height: Double(viewportSize.height),
            isRegularWidth: horizontalSizeClass == .regular,
            isRegularHeight: verticalSizeClass == .regular,
            isMac: isMac
        )
    }

    var body: some View {
        ZStack {
            SpatiallyTokens.viewfinderCanvas
                .ignoresSafeArea()

            previewBackdrop

            Color.white
                .opacity(shutterFlashOpacity)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            switch formFactor {
            case .phonePortrait:
                portraitStudioLayout
            case .phoneLandscape:
                landscapeStudioLayout
            case .foldableUnfolded:
                foldableDuoLayout
            case .tabletOrTouchMac:
                tabletAndTouchMacLayout
            }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .environment(\.colorScheme, .dark)
        .liquidGlassViewfinderTabBar()
        .background {
            // Hardware keyboard shortcuts for iPad Magic Keyboard & Touch MacBook
            Group {
                Button("") { viewModel.toggleRecording() }.keyboardShortcut(.space, modifiers: [])
                Button("") { viewModel.toggleQuickHDR() }.keyboardShortcut("h", modifiers: [])
                Button("") { viewModel.cycleQuickResolution() }.keyboardShortcut("r", modifiers: [])
                Button("") { showProToolsDrawer.toggle() }.keyboardShortcut("t", modifiers: [])
                Button("") { viewModel.viewfinderTools.showHorizonLevel.toggle() }.keyboardShortcut("l", modifiers: [])
                Button("") { viewModel.viewfinderTools.showHorizonGrid.toggle() }.keyboardShortcut("g", modifiers: [])
                Button("") { viewModel.toggleFocusLock() }.keyboardShortcut("f", modifiers: [])
            }
            .opacity(0.001)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onChange(of: viewModel.captureFlashToken) { _, _ in
            guard !reduceMotion else { return }
            shutterFlashOpacity = 0.72
            withAnimation(.easeOut(duration: 0.22)) {
                shutterFlashOpacity = 0
            }
        }
        .sheet(item: $presentedCapturedMedia) { media in
            CapturedMediaViewerSheet(media: media)
        }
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

            if viewModel.viewfinderTools.isAEAFLocked || viewModel.viewfinderTools.isFocusLocked || viewModel.viewfinderTools.showZebraOverexposure || viewModel.viewfinderTools.showFocusPeaking || viewModel.dockKitState.isDocked {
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

    // MARK: - Landscape Layout (Spatialify-Clean Primary Spatial Video Posture)

    private var landscapeStudioLayout: some View {
        LiquidGlassCluster(spacing: SpatiallyTokens.Spacing.md) {
            HStack(spacing: SpatiallyTokens.Spacing.md) {
                // Left minimal floating Liquid Glass telemetry pills (no cluttered preset list!)
                VStack(alignment: .leading, spacing: SpatiallyTokens.Spacing.xs) {
                    HStack(spacing: 6) {
                        quickResolutionButton
                        quickHDRButton
                    }
                    thermalAndRateBadge

                    if viewModel.viewfinderTools.isAEAFLocked || viewModel.viewfinderTools.isFocusLocked || viewModel.dockKitState.isDocked {
                        monitoringBadgesRow
                    }
                    Spacer()
                }
                .frame(maxWidth: 210, alignment: .leading)

                // Center 100% unobstructed optical viewfinder + precision horizon level
                VStack {
                    if !viewModel.sessionController.warnings.isEmpty {
                        warningStack
                    }
                    Spacer()
                    if showProToolsDrawer {
                        proToolsDrawer
                            .frame(maxWidth: 420)
                    } else if let status = viewModel.statusMessage {
                        Text(status)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, SpatiallyTokens.Spacing.sm)
                            .padding(.vertical, SpatiallyTokens.Spacing.xxs)
                            .liquidGlassCapsule(interactive: false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Right clean Apple Camera / Spatialify shutter rail
                VStack(spacing: SpatiallyTokens.Spacing.sm) {
                    cornerPreviewButton
                    Spacer()
                    shutterButton
                    if viewModel.sessionController.phase.isRecording {
                        recordingTimerLabel
                    } else {
                        Text(viewModel.viewfinderTools.mediaKind == .spatialVideo ? "\(viewModel.activeProfile.frameRate) FPS" : "PHOTO")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    proToolsToggleButton
                }
                .padding(.horizontal, SpatiallyTokens.Spacing.sm)
                .padding(.vertical, SpatiallyTokens.Spacing.md)
                .liquidGlassPanel()
            }
            .padding(.horizontal, SpatiallyTokens.Spacing.md)
            .padding(.vertical, SpatiallyTokens.Spacing.xs)
        }
    }

    // MARK: - Foldable iPhone Duo Unfolded Layout (Hinge-Safe Split Liquid Glass HUD)

    private var foldableDuoLayout: some View {
        LiquidGlassCluster(spacing: SpatiallyTokens.Spacing.md) {
            VStack(spacing: SpatiallyTokens.Spacing.sm) {
                topQuickBar

                if !viewModel.sessionController.warnings.isEmpty {
                    warningStack
                }

                Spacer()

                // Keep center fold/hinge corridor completely unobstructed; split pro controls left & right
                HStack(alignment: .bottom, spacing: SpatiallyTokens.Spacing.lg) {
                    VStack(alignment: .leading, spacing: SpatiallyTokens.Spacing.xs) {
                        if !viewModel.sessionController.phase.isRecording {
                            ForEach(SpatialCaptureProfile.allPresets) { preset in
                                presetButton(for: preset, compact: true)
                            }
                        }
                        if showProToolsDrawer {
                            proToolsDrawer
                        }
                    }
                    .frame(maxWidth: 220)
                    .padding(SpatiallyTokens.Spacing.sm)
                    .liquidGlassPanel()

                    Spacer(minLength: 48)

                    VStack(spacing: SpatiallyTokens.Spacing.sm) {
                        cornerPreviewButton
                        shutterButton
                        if viewModel.sessionController.phase.isRecording {
                            recordingTimerLabel
                        }
                        proToolsToggleButton
                    }
                    .padding(SpatiallyTokens.Spacing.md)
                    .liquidGlassPanel()
                }
            }
            .padding(SpatiallyTokens.Spacing.md)
        }
    }

    // MARK: - iPad & Touch MacBook Immersive Cinema Studio Layout

    private var tabletAndTouchMacLayout: some View {
        LiquidGlassCluster(spacing: SpatiallyTokens.Spacing.md) {
            HStack(spacing: SpatiallyTokens.Spacing.md) {
                VStack(alignment: .leading, spacing: SpatiallyTokens.Spacing.sm) {
                    topQuickBar

                    if viewModel.viewfinderTools.isAEAFLocked || viewModel.viewfinderTools.showZebraOverexposure || viewModel.viewfinderTools.showFocusPeaking || viewModel.dockKitState.isDocked {
                        monitoringBadgesRow
                    }

                    if !viewModel.sessionController.warnings.isEmpty {
                        warningStack
                    }

                    Spacer()

                    if showProToolsDrawer {
                        proToolsDrawer
                            .frame(maxWidth: 460)
                    }

                    if let status = viewModel.statusMessage {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, SpatiallyTokens.Spacing.sm)
                            .padding(.vertical, SpatiallyTokens.Spacing.xxs)
                            .liquidGlassCapsule(interactive: false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Floating right Cinema Command Rail
                VStack(spacing: SpatiallyTokens.Spacing.md) {
                    cornerPreviewButton

                    if !viewModel.sessionController.phase.isRecording {
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(spacing: SpatiallyTokens.Spacing.xs) {
                                ForEach(SpatialCaptureProfile.allPresets) { preset in
                                    presetButton(for: preset, compact: true)
                                }
                            }
                        }
                        .frame(maxHeight: 240)
                    }

                    Spacer()
                    shutterButton
                    if viewModel.sessionController.phase.isRecording {
                        recordingTimerLabel
                    } else {
                        Text("\(viewModel.activeProfile.frameRate) FPS · Space")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    proToolsToggleButton
                }
                .frame(width: 196)
                .padding(SpatiallyTokens.Spacing.md)
                .liquidGlassPanel()
            }
            .padding(SpatiallyTokens.Spacing.lg)
        }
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
                    routeBEngine: viewModel.routeBEngine,
                    videoRotationAngle: viewModel.previewVideoRotationAngle
                )
                .ignoresSafeArea()
                #endif

                if viewModel.viewfinderTools.showHorizonGrid {
                    stereoGridOverlay(size: geo.size)
                }

                if viewModel.viewfinderTools.showHorizonLevel {
                    horizonLevelOverlay(reading: viewModel.horizonLevel)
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
            .onChange(of: viewModel.captureFlashToken) { _, _ in
            guard !reduceMotion else { return }
            shutterFlashOpacity = 0.72
            withAnimation(.easeOut(duration: 0.22)) {
                shutterFlashOpacity = 0
            }
        }
        .sheet(item: $presentedCapturedMedia) { media in
            CapturedMediaViewerSheet(media: media)
        }
        .onAppear {
                viewportSize = geo.size
                viewModel.updateViewportSize(geo.size)
            }
            .onChange(of: geo.size) { _, newSize in
                viewportSize = newSize
                viewModel.updateViewportSize(newSize)
            }
        }
    }

    private var hudRotation: Angle {
        .degrees(viewModel.hudControlRotationDegrees)
    }

    private var hudRotationAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82)
    }

    /// Apple Native Camera-style precision optical horizon level (輔助水平線).
    /// Rotates smoothly with the physical device posture while the preview surface stays rock-solid.
    private func horizonLevelOverlay(reading: HorizonLevelReading) -> some View {
        let color: Color = reading.isLevel ? .yellow : .white.opacity(0.85)
        return Group {
            if reading.isTopDownFlat {
                ZStack {
                    Image(systemName: "plus")
                        .font(.system(size: 26, weight: .ultraLight))
                        .foregroundStyle(Color.white.opacity(0.6))
                    Image(systemName: "plus")
                        .font(.system(size: 26, weight: .regular))
                        .foregroundStyle(color)
                        .offset(x: reading.topDownOffsetX * 36, y: reading.topDownOffsetY * 36)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: reading)
                }
            } else {
                ZStack {
                    HStack(spacing: 112) {
                        Capsule()
                            .fill(reading.isLevel ? Color.yellow : Color.white.opacity(0.55))
                            .frame(width: 24, height: 1.5)
                        Capsule()
                            .fill(reading.isLevel ? Color.yellow : Color.white.opacity(0.55))
                            .frame(width: 24, height: 1.5)
                    }

                    Capsule()
                        .fill(color)
                        .frame(width: reading.isLevel ? 112 : 96, height: reading.isLevel ? 2.0 : 1.5)
                        .shadow(color: reading.isLevel ? .yellow.opacity(0.5) : .black.opacity(0.45), radius: 3)
                        .rotationEffect(.degrees(reading.isLevel ? 0 : reading.rollDegrees))
                        .animation(reduceMotion ? nil : .interactiveSpring(response: 0.14, dampingFraction: 0.85), value: reading.rollDegrees)
                }
                .rotationEffect(hudRotation)
                .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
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
        let isPhotoMode = viewModel.viewfinderTools.mediaKind == .spatialPhoto && !viewModel.isQuickTakeRecording
        return LiquidGlassCluster(spacing: SpatiallyTokens.Spacing.xs) {
            HStack(spacing: SpatiallyTokens.Spacing.xs) {
                if isPhotoMode {
                    Label("12MP · HEIC", systemImage: "camera.fill")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.yellow)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 12)
                        .frame(minHeight: SpatiallyTokens.minTouchTarget)
                        .liquidGlassCapsule(tint: Color.yellow.opacity(0.25), interactive: false)
                        .rotationEffect(hudRotation)
                        .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                } else {
                    quickResolutionButton
                    quickHDRButton
                }
                Spacer(minLength: 4)
                thermalAndRateBadge
            }
        }
    }

    private var quickResolutionButton: some View {
        Button {
            if reduceMotion {
                viewModel.cycleQuickResolution()
            } else {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                    viewModel.cycleQuickResolution()
                }
            }
        } label: {
            Text("\(viewModel.activeProfile.dimensions.width >= 3840 ? "4K" : "1080p") · \(viewModel.activeProfile.frameRate)")
                .font(.caption.monospacedDigit().weight(.semibold))
                .contentTransition(.numericText())
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 12)
                .frame(minHeight: SpatiallyTokens.minTouchTarget)
                .liquidGlassCapsule(interactive: true)
                .rotationEffect(hudRotation)
                .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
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
            if reduceMotion {
                viewModel.toggleQuickHDR()
            } else {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                    viewModel.toggleQuickHDR()
                }
            }
        } label: {
            Text(isHDR ? "HDR" : "SDR")
                .font(.caption.weight(.bold))
                .contentTransition(.interpolate)
                .foregroundStyle(isHDR ? Color.white : Color.primary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 12)
                .frame(minHeight: SpatiallyTokens.minTouchTarget)
                .liquidGlassCapsule(
                    tint: isHDR ? SpatiallyTokens.accent.opacity(0.65) : nil,
                    interactive: true,
                    fallbackFill: isHDR ? SpatiallyTokens.accent : Color.white.opacity(0.14)
                )
                .rotationEffect(hudRotation)
                .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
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
        .liquidGlassCapsule(interactive: false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Saving to \(viewModel.viewfinderTools.saveDestination.displayName), thermal state \(viewModel.sessionController.thermalLevel.label), \(Int(estimate.megabytesPerMinute)) megabytes per minute")
    }

    private var monitoringBadgesRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LiquidGlassCluster(spacing: SpatiallyTokens.Spacing.xs) {
                HStack(spacing: SpatiallyTokens.Spacing.xs) {
                    if viewModel.viewfinderTools.isAEAFLocked || viewModel.viewfinderTools.isFocusLocked {
                        Button {
                            viewModel.unlockAEAF()
                            showFocusReticle = false
                        } label: {
                            Text(viewModel.viewfinderTools.isAEAFLocked ? "AE/AF LOCK" : "FOCUS LOCK · \(viewModel.viewfinderTools.formattedFocusDistance)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .liquidGlassCapsule(tint: Color.yellow.opacity(0.65), interactive: true, fallbackFill: Color.yellow)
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
                                .liquidGlassCapsule(interactive: true)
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
                            .liquidGlassCapsule(interactive: false)
                    }

                    if viewModel.viewfinderTools.showFocusPeaking {
                        Label("Peaking", systemImage: "viewfinder.circle")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(SpatiallyTokens.accent)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .liquidGlassCapsule(interactive: false)
                    }
                }
            }
        }
    }

    // MARK: - Collapsible Pro Tools Drawer (Spatialify EV / Torch / Timer / Monitors)

    private var proToolsDrawer: some View {
        VStack(spacing: SpatiallyTokens.Spacing.sm) {
            HStack(spacing: SpatiallyTokens.Spacing.xs) {
                toolPill(
                    title: viewModel.viewfinderTools.isFocusLocked ? "MF Lock" : "Focus",
                    systemImage: viewModel.viewfinderTools.isFocusLocked ? "lock.fill" : "camera.metering.center.weighted",
                    active: viewModel.viewfinderTools.isFocusLocked
                ) {
                    viewModel.toggleFocusLock()
                }

                toolPill(
                    title: viewModel.viewfinderTools.torchMode == .off ? "Torch" : "Torch \(viewModel.viewfinderTools.torchMode.label)",
                    systemImage: viewModel.viewfinderTools.torchMode == .off ? "bolt.slash" : "bolt.fill",
                    active: viewModel.viewfinderTools.torchMode != .off
                ) {
                    viewModel.cycleTorch()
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

            if viewModel.viewfinderTools.isFocusLocked {
                HStack(spacing: SpatiallyTokens.Spacing.sm) {
                    Label(viewModel.viewfinderTools.formattedFocusDistance, systemImage: "lock.fill")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.yellow)
                        .frame(width: 96, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { viewModel.viewfinderTools.manualLensPosition },
                            set: { viewModel.setManualFocusPosition($0) }
                        ),
                        in: ViewfinderToolsState.lensPositionRange,
                        step: 0.01
                    )
                    .tint(.yellow)
                    .accessibilityLabel("Manual fixed focus distance")
                    .accessibilityValue(viewModel.viewfinderTools.formattedFocusDistance)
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
                        set: { viewModel.setExposureBias($0) }
                    ),
                    in: ViewfinderToolsState.evRange,
                    step: 0.1
                )
                .accessibilityLabel("Exposure compensation")
                .accessibilityValue(viewModel.viewfinderTools.formattedEV)

                Button {
                    viewModel.viewfinderTools.showHorizonLevel.toggle()
                } label: {
                    Image(systemName: "level")
                        .foregroundStyle(viewModel.viewfinderTools.showHorizonLevel ? Color.yellow : .secondary)
                        .minimumTouchTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Horizon spirit level")
                .accessibilityValue(viewModel.viewfinderTools.showHorizonLevel ? "On" : "Off")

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

                previewModeMenu
            }
        }
        .padding(SpatiallyTokens.Spacing.sm)
        .liquidGlassPanel()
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
            .rotationEffect(hudRotation)
            .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
            .foregroundStyle(active ? Color.white : Color.primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: SpatiallyTokens.minTouchTarget)
            .liquidGlassControl(active: active)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Bottom Shutter Deck (Spatialify-Clean Minimal Liquid Glass Dock)

    private var bottomShutterDeck: some View {
        let isPhotoMode = viewModel.viewfinderTools.mediaKind == .spatialPhoto && !viewModel.isQuickTakeRecording
        return VStack(spacing: SpatiallyTokens.Spacing.sm) {
            // Unmistakable mode distinction: crimson SPATIAL VIDEO vs amber-yellow SPATIAL PHOTO pill
            if !viewModel.sessionController.phase.isRecording {
                HStack(spacing: SpatiallyTokens.Spacing.sm) {
                    ForEach(CaptureMediaKind.allCases) { kind in
                        let selected = viewModel.viewfinderTools.mediaKind == kind
                        let accentTint: Color = kind == .spatialPhoto ? .yellow : SpatiallyTokens.tallyRed
                        Button {
                            viewModel.viewfinderTools.mediaKind = kind
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: kind == .spatialPhoto ? "camera.fill" : "video.fill")
                                    .font(.caption2.weight(.bold))
                                Text(kind.displayName)
                                    .font(.caption.weight(selected ? .bold : .medium))
                            }
                            .foregroundStyle(selected ? (kind == .spatialPhoto ? Color.black : Color.white) : .secondary)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 32)
                            .background(
                                selected ? accentTint : Color.white.opacity(0.06),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(kind.accessibilityName)
                        .accessibilityAddTraits(selected ? [.isSelected] : [])
                    }
                }
            }

            // 3-zone Apple Native Camera hardware shutter row: [Corner Thumbnail] · (Shutter) · [Tools]
            HStack(alignment: .center) {
                cornerPreviewButton
                Spacer()
                shutterButton
                Spacer()
                proToolsToggleButton
            }

            if viewModel.sessionController.phase.isRecording {
                recordingTimerLabel
            } else if isPhotoMode {
                Text(viewModel.statusMessage ?? "輕點拍攝空間照片 · 長按自動轉空間錄影")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if let status = viewModel.statusMessage {
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, SpatiallyTokens.Spacing.md)
        .padding(.vertical, SpatiallyTokens.Spacing.sm)
        .liquidGlassPanel()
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
                .foregroundStyle(showProToolsDrawer ? Color.white : Color.primary)
                .rotationEffect(hudRotation)
                .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                .padding(.horizontal, SpatiallyTokens.Spacing.sm)
                .frame(minWidth: SpatiallyTokens.minTouchTarget, minHeight: SpatiallyTokens.minTouchTarget)
                .liquidGlassControl(active: showProToolsDrawer)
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
        .liquidGlassPanel(cornerRadius: SpatiallyTokens.Radius.control, tint: Color.yellow.opacity(0.18))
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
            .liquidGlassControl(active: isSelected)
        }
        .buttonStyle(.plain)
        .disabled(viewModel.sessionController.phase.isRecording)
        .accessibilityLabel("\(preset.name), \(preset.route.displayName), \(preset.hdrMode.label)")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    /// Apple Native Camera-style bottom-left corner preview thumbnail of the latest captured
    /// Spatial Photo (.heic) or Spatial Video (.mov). Tap to inspect, play, verify, or share!
    private var cornerPreviewButton: some View {
        Button {
            if let latest = viewModel.latestCapturedMedia {
                presentedCapturedMedia = latest
            } else {
                viewModel.statusMessage = "尚無已拍攝的空間照片或影片"
            }
        } label: {
            ZStack(alignment: .bottomTrailing) {
                if let thumb = viewModel.latestCapturedMedia?.thumbnail {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 50, height: 50)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color.white.opacity(0.65), lineWidth: 1.5)
                        )
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white.opacity(0.1))
                        .frame(width: 50, height: 50)
                        .overlay(
                            Image(systemName: "photo.on.rectangle")
                                .font(.body)
                                .foregroundStyle(.secondary)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color.white.opacity(0.22), lineWidth: 1)
                        )
                }

                if let latest = viewModel.latestCapturedMedia {
                    Image(systemName: latest.isVideo ? "play.fill" : "visionpro")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(Color.black.opacity(0.65), in: Circle())
                        .padding(3)
                }
            }
            .frame(minWidth: 50, minHeight: 50)
            .rotationEffect(hudRotation)
            .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(viewModel.latestCapturedMedia == nil ? "Recent spatial media preview, empty" : "View latest captured spatial media")
        .accessibilityHint("Tap to preview and inspect the most recently captured spatial photo or video")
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
                .rotationEffect(hudRotation)
                .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                .padding(.horizontal, SpatiallyTokens.Spacing.sm)
                .frame(minWidth: SpatiallyTokens.minTouchTarget, minHeight: SpatiallyTokens.minTouchTarget)
                .liquidGlassControl(active: false)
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
            Text(viewModel.isQuickTakeRecording ? "QUICKTAKE · \(formatTime(viewModel.elapsedDisplay))" : formatTime(viewModel.elapsedDisplay))
                .font(.headline.monospacedDigit())
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .liquidGlassCapsule(tint: SpatiallyTokens.tallyRed.opacity(0.45), interactive: false, fallbackFill: SpatiallyTokens.tallyRed.opacity(0.25))
        .accessibilityLabel("Recording duration \(formatTime(viewModel.elapsedDisplay))")
    }

    private var shutterButton: some View {
        let isPhoto = viewModel.viewfinderTools.mediaKind == .spatialPhoto
        let isRecording = viewModel.sessionController.phase.isRecording
        let canStart = viewModel.sessionController.canStartRecording

        return Group {
            if isPhoto {
                // Spatial Photo shutter with Apple Camera QuickTake:
                // - Quick tap -> verified StereoPair HEIC Spatial Photo saved to Photos / Google Photos
                // - Press & hold (>= 0.32s) -> seamlessly morphs into QuickTake Spatial Video recording!
                ZStack {
                    Circle()
                        .stroke(viewModel.isQuickTakeRecording ? SpatiallyTokens.tallyRed : Color.white, lineWidth: viewModel.isQuickTakeRecording ? 4.5 : 3.5)
                        .frame(width: viewModel.isQuickTakeRecording ? 76 : 68, height: viewModel.isQuickTakeRecording ? 76 : 68)
                    Circle()
                        .fill(viewModel.isQuickTakeRecording ? SpatiallyTokens.tallyRed : Color.white)
                        .frame(width: isPressingPhotoShutter && !viewModel.isQuickTakeRecording ? 48 : 54, height: isPressingPhotoShutter && !viewModel.isQuickTakeRecording ? 48 : 54)
                    if !viewModel.isQuickTakeRecording {
                        Image(systemName: "camera.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.black.opacity(0.72))
                            .rotationEffect(hudRotation)
                    }
                }
                .frame(minWidth: 76, minHeight: 76)
                .contentShape(Circle())
                .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.78), value: viewModel.isQuickTakeRecording)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isPressingPhotoShutter)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            guard !isPressingPhotoShutter else { return }
                            isPressingPhotoShutter = true
                            quickTakeHoldTask?.cancel()
                            quickTakeHoldTask = Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 320_000_000)
                                guard !Task.isCancelled, isPressingPhotoShutter else { return }
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                viewModel.startQuickTakeSpatialVideo()
                            }
                        }
                        .onEnded { _ in
                            quickTakeHoldTask?.cancel()
                            quickTakeHoldTask = nil
                            let wasQuickTake = viewModel.isQuickTakeRecording
                            isPressingPhotoShutter = false
                            if wasQuickTake {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                viewModel.stopQuickTakeSpatialVideo()
                            } else {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                viewModel.captureSpatialPhoto()
                            }
                        }
                )
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(viewModel.isQuickTakeRecording ? "QuickTake spatial video recording" : "Capture spatial photo")
                .accessibilityHint("Tap for Spatial Photo, or press and hold for QuickTake Spatial Video")
            } else {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    if reduceMotion {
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
                        RoundedRectangle(cornerRadius: isRecording ? 8 : 27, style: .continuous)
                            .fill(isRecording || canStart ? SpatiallyTokens.tallyRed : Color.secondary)
                            .frame(width: isRecording ? 28 : 54, height: isRecording ? 28 : 54)
                    }
                    .frame(minWidth: 68, minHeight: 68)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!isRecording && !canStart)
                .accessibilityLabel(isRecording ? "Stop spatial video recording" : "Start spatial video recording")
            }
        }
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

/// Native Camera-style full preview sheet presented when tapping the bottom-left corner thumbnail.
/// Plays real MV-HEVC Spatial Videos via `VideoPlayer` or displays real StereoPair HEIC Spatial Photos
/// with 1-tap Photos save, ShareLink, and built-in 3D Viewer access.
private struct CapturedMediaViewerSheet: View {
    let media: LatestCapturedMedia
    @EnvironmentObject private var viewModel: SpatialCameraViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var show3DViewer = false

    var body: some View {
        NavigationStack {
            VStack(spacing: SpatiallyTokens.Spacing.md) {
                ZStack {
                    Color.black
                    if media.isVideo {
                        if let player {
                            VideoPlayer(player: player)
                        } else {
                            ProgressView()
                                .tint(.white)
                        }
                    } else if let fullImage = UIImage(contentsOfFile: media.url.path) ?? media.thumbnail {
                        Image(uiImage: fullImage)
                            .resizable()
                            .scaledToFit()
                    } else {
                        ContentUnavailableView("無法載入預覽", systemImage: "photo")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: SpatiallyTokens.Radius.panel, style: .continuous))

                VStack(alignment: .leading, spacing: SpatiallyTokens.Spacing.xs) {
                    Label(media.verificationBadge, systemImage: "visionpro")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SpatiallyTokens.accent)

                    Text(media.url.lastPathComponent)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    HStack(spacing: SpatiallyTokens.Spacing.xs) {
                        Button {
                            if media.isVideo, let clip = media.clip {
                                viewModel.saveClipToPhotos(clip)
                            } else {
                                viewModel.savePhotoFileToPhotos(media.url)
                            }
                        } label: {
                            Label("存入照片", systemImage: "photo.badge.plus")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .liquidGlassButtonStyle(prominent: true)
                        .minimumTouchTarget()

                        if media.clip != nil {
                            Button {
                                show3DViewer = true
                            } label: {
                                Label("3D 檢視", systemImage: "eyeglasses")
                                    .font(.subheadline.weight(.medium))
                            }
                            .liquidGlassButtonStyle(prominent: false)
                            .minimumTouchTarget()
                        }

                        ShareLink(item: media.url) {
                            Image(systemName: "square.and.arrow.up")
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .liquidGlassButtonStyle(prominent: false)
                        .accessibilityLabel("Share spatial media")
                    }
                }
                .padding(SpatiallyTokens.Spacing.md)
                .liquidGlassPanel()
            }
            .padding(SpatiallyTokens.Spacing.md)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(media.isVideo ? "空間影片預覽" : "空間照片預覽")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .minimumTouchTarget()
                }
            }
            .onAppear {
                if media.isVideo {
                    let avPlayer = AVPlayer(url: media.url)
                    self.player = avPlayer
                    avPlayer.play()
                }
            }
            .onDisappear {
                player?.pause()
                player = nil
            }
            .sheet(isPresented: $show3DViewer) {
                if let clip = media.clip {
                    Spatial3DViewerSheet(clip: clip)
                }
            }
        }
        .environment(\.colorScheme, .dark)
    }
}
