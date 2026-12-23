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
        let view = PreviewContainerView(routeASession: routeASession, routeBEngine: routeBEngine)
        view.apply(route: route, rotationAngle: videoRotationAngle)
        return view
    }

    func updateUIView(_ uiView: PreviewContainerView, context: Context) {
        uiView.apply(route: route, rotationAngle: videoRotationAngle)
    }

    /// Hosts two dedicated `AVCaptureVideoPreviewLayer`s (one permanently bound to Route A,
    /// one permanently bound to Route B) and switches visibility cleanly via `isHidden`.
    /// Eliminates `AVCaptureVideoPreviewLayer` cross-session reattachment races
    /// (`Assertion failed: (_internal->figCaptureSession == NULL)`).
    final class PreviewContainerView: UIView {
        private let routeALayer = AVCaptureVideoPreviewLayer()
        private let routeBLayer = AVCaptureVideoPreviewLayer()
        private weak var routeBEngine: RouteBMultiCamCaptureEngine?
        private var lastRoute: CaptureRoute?
        private var lastAngle: CGFloat?

        init(routeASession: AVCaptureSession, routeBEngine: RouteBMultiCamCaptureEngine) {
            self.routeBEngine = routeBEngine
            super.init(frame: .zero)
            backgroundColor = .black

            routeALayer.videoGravity = .resizeAspectFill
            routeALayer.session = routeASession
            layer.addSublayer(routeALayer)

            routeBLayer.videoGravity = .resizeAspectFill
            routeBLayer.setSessionWithNoConnection(routeBEngine.session)
            layer.addSublayer(routeBLayer)
            routeBEngine.attachPreviewLayer(routeBLayer)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            routeALayer.frame = bounds
            routeBLayer.frame = bounds
            CATransaction.commit()
        }

        func apply(route: CaptureRoute, rotationAngle: CGFloat) {
            guard route != lastRoute || rotationAngle != lastAngle else { return }
            lastRoute = route
            lastAngle = rotationAngle

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            routeALayer.isHidden = (route != .routeANativeAPI)
            routeBLayer.isHidden = (route != .routeBCustomMultiCam)
            CATransaction.commit()

            if route == .routeANativeAPI {
                if let conn = routeALayer.connection,
                   conn.isVideoRotationAngleSupported(rotationAngle),
                   conn.videoRotationAngle != rotationAngle {
                    conn.videoRotationAngle = rotationAngle
                }
            } else {
                routeBEngine?.updateVideoRotationAngle(rotationAngle)
            }
        }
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
    @State private var showThermalForecastCard = false
    @State private var showFocusReticle = false
    @State private var isDraggingEV = false
    @State private var evDragStartBias: Double?
    @State private var lastHapticEV: Double = 0
    @State private var focusAutoHideTask: Task<Void, Never>?
    @State private var viewportSize: CGSize = .zero
    @State private var isPressingPhotoShutter = false
    @State private var isShutterPulsing = false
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

            if viewModel.pausedViewfinderSleep != .awake {
                let isAsleep = viewModel.pausedViewfinderSleep == .asleep
                Color.black
                    .opacity(isAsleep ? 0.98 : 0.56)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        viewModel.wakePausedViewfinder()
                    }
                    .overlay(alignment: .center) {
                        VStack(spacing: 8) {
                            Image(systemName: isAsleep ? "eye.slash.fill" : "eye.slash")
                                .font(.title2.weight(.light))
                                .foregroundStyle(Color.white.opacity(isAsleep ? 0.42 : 0.80))
                            Text(viewModel.t(isAsleep ? .pausedViewfinderSleepingHint : .pausedViewfinderDimmingHint))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color.white.opacity(isAsleep ? 0.45 : 0.85))
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(Color.black.opacity(isAsleep ? 0.0 : 0.45), in: Capsule())
                        }
                        .rotationEffect(hudRotation)
                        .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                        .allowsHitTesting(false)
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 1.5), value: viewModel.pausedViewfinderSleep)
                    .transition(.opacity)
            } else if viewModel.isScreenDimmedForCooling {
                Color.black
                    .opacity(0.58)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        viewModel.wakeScreenFromCoolingDim()
                    }
                    .overlay(alignment: .center) {
                        Text(viewModel.t(.coolingDimTapToWake))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Color.white.opacity(0.45))
                            .rotationEffect(hudRotation)
                            .allowsHitTesting(false)
                    }
                    .transition(.opacity)
            }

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
                Button("") {
                    guard !viewModel.sessionController.phase.isRecordingOrPaused else { return }
                    showProToolsDrawer.toggle()
                }.keyboardShortcut("t", modifiers: [])
                Button("") { viewModel.viewfinderTools.showHorizonLevel.toggle() }.keyboardShortcut("l", modifiers: [])
                Button("") { viewModel.viewfinderTools.showHorizonGrid.toggle() }.keyboardShortcut("g", modifiers: [])
                Button("") { viewModel.toggleFocusLock() }.keyboardShortcut("f", modifiers: [])
            }
            .opacity(0.001)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onChange(of: viewModel.sessionController.phase.isRecording) { _, recording in
            guard !reduceMotion else {
                isShutterPulsing = false
                return
            }
            if recording {
                withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                    isShutterPulsing = true
                }
            } else {
                withAnimation(.easeOut(duration: 0.2)) {
                    isShutterPulsing = false
                }
            }
        }
        .onChange(of: viewModel.sessionController.phase.isRecordingOrPaused) { _, isActive in
            if isActive {
                showProToolsDrawer = false
                showThermalForecastCard = false
            }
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
            if args.contains("-ui-demo-paused") {
                var demoCtrl = RecordingSessionController(
                    profile: viewModel.activeProfile,
                    calibration: viewModel.calibration,
                    capabilities: .iPhone15ProIOS18
                )
                demoCtrl.updateOrientation(.landscapeLeft)
                let now = Date().timeIntervalSince1970
                _ = demoCtrl.startRecording(at: now - 14)
                _ = demoCtrl.pauseRecording(at: now)
                viewModel.sessionController = demoCtrl
                viewModel.elapsedDisplay = 14
            }
            if args.contains("-ui-thermal-card") {
                showThermalForecastCard = true
            }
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

    private static let fixedBottomDeckHeight: CGFloat = 160

    private var portraitStudioLayout: some View {
        VStack(spacing: SpatiallyTokens.Spacing.sm) {
            topQuickBar

            Spacer(minLength: SpatiallyTokens.Spacing.sm)

            // Bottom control dock: Pro Tools config panel swaps cleanly IN-PLACE inside the exact
            // same 160pt shutter deck footprint (Apple Native Camera UX — zero viewfinder push!).
            ZStack {
                if showProToolsDrawer {
                    proToolsDrawer
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
                } else {
                    bottomShutterDeck
                        .transition(.opacity)
                }
            }
            .frame(height: Self.fixedBottomDeckHeight)
        }
        .overlay(alignment: .top) {
            VStack(spacing: SpatiallyTokens.Spacing.xs) {
                if viewModel.sessionController.phase.isRecordingOrPaused, !isLandscapeHUDRotation {
                    recordingTimerLabel
                        .transition(.opacity)
                }
                if showThermalForecastCard {
                    thermalForecastOverlayCard
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing)))
                }
                if viewModel.viewfinderTools.isAEAFLocked || viewModel.viewfinderTools.isFocusLocked || viewModel.dockKitState.isDocked {
                    monitoringBadgesRow
                }
                if !viewModel.sessionController.warnings.isEmpty {
                    warningStack
                }
            }
            .padding(.top, SpatiallyTokens.minTouchTarget + SpatiallyTokens.Spacing.sm)
        }
        .overlay(alignment: landscapeHUDPhysicalTopEdgeAlignment) {
            // In Landscape (horizontal stereo posture), place the recording timer at the physical
            // TOP-CENTER of the screen (middle of right edge in landscapeLeft, middle of left edge
            // in landscapeRight), keeping the glass capsule unrotated while rotating only inner text!
            if viewModel.sessionController.phase.isRecordingOrPaused, isLandscapeHUDRotation {
                recordingTimerLabel
                    .transition(.opacity)
            }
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
                    if !showProToolsDrawer, let status = viewModel.statusMessage {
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
                    if viewModel.sessionController.phase.isRecordingOrPaused && !viewModel.isQuickTakeRecording {
                        inRecordingSpatialPhotoButton
                    } else {
                        cornerPreviewButton
                    }
                    Spacer()
                    shutterButton
                    if viewModel.sessionController.phase.isRecordingOrPaused {
                        recordingTimerLabel
                    } else {
                        Text(viewModel.viewfinderTools.mediaKind == .spatialVideo ? "\(viewModel.activeProfile.frameRate) FPS" : "PHOTO")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if viewModel.sessionController.phase.isRecordingOrPaused && !viewModel.isQuickTakeRecording {
                        pauseResumeButton
                    } else {
                        proToolsToggleButton
                    }
                }
                .padding(.horizontal, SpatiallyTokens.Spacing.sm)
                .padding(.vertical, SpatiallyTokens.Spacing.md)
                .liquidGlassPanel()
            }
            .overlay(alignment: .bottomTrailing) {
                if showProToolsDrawer {
                    proToolsDrawer
                        .frame(maxWidth: 420)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .bottomTrailing)))
                }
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
                    ZStack(alignment: .bottomLeading) {
                        VStack(alignment: .leading, spacing: SpatiallyTokens.Spacing.xs) {
                            if !viewModel.sessionController.phase.isRecording {
                                ForEach(SpatialCaptureProfile.allPresets) { preset in
                                    presetButton(for: preset, compact: true)
                                }
                            }
                        }
                        .frame(maxWidth: 220)
                        .padding(SpatiallyTokens.Spacing.sm)
                        .liquidGlassPanel()
                        .opacity(showProToolsDrawer ? 0 : 1)
                        .allowsHitTesting(!showProToolsDrawer)
                        .accessibilityHidden(showProToolsDrawer)

                        if showProToolsDrawer {
                            proToolsDrawer
                                .frame(maxWidth: 360)
                        }
                    }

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
            .overlay(alignment: .bottomTrailing) {
                if showProToolsDrawer {
                    proToolsDrawer
                        .frame(maxWidth: 440)
                }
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
                    focusReticleWithEVScrollbar(in: geo.size)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture(coordinateSpace: .local)
                    .onEnded { value in
                        if showProToolsDrawer || showThermalForecastCard {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                                showProToolsDrawer = false
                                showThermalForecastCard = false
                            }
                        }
                        let nx = value.location.x / max(1, geo.size.width)
                        let ny = value.location.y / max(1, geo.size.height)
                        viewModel.setExposureBias(0.0)
                        viewModel.focusViewfinder(at: NormalizedPoint(x: nx, y: ny), lockAEAF: false)
                        showFocusReticle = true
                        scheduleFocusReticleAutoHide()
                    }
            )
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.45)
                    .onEnded { _ in
                        focusAutoHideTask?.cancel()
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        viewModel.focusViewfinder(at: viewModel.viewfinderTools.focusPoint, lockAEAF: true)
                        showFocusReticle = true
                    }
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 8, coordinateSpace: .local)
                    .onChanged { value in
                        guard showFocusReticle || viewModel.viewfinderTools.isAEAFLocked else { return }
                        if evDragStartBias == nil {
                            evDragStartBias = viewModel.viewfinderTools.exposureBiasEV
                            lastHapticEV = viewModel.viewfinderTools.exposureBiasEV
                            isDraggingEV = true
                            focusAutoHideTask?.cancel()
                        }
                        guard let startEV = evDragStartBias else { return }
                        let nextEV = ViewfinderToolsState.exposureBiasFromReticleDrag(
                            startEV: startEV,
                            translationX: Double(value.translation.width),
                            translationY: Double(value.translation.height),
                            hudRotationDegrees: viewModel.hudControlRotationDegrees
                        )
                        if nextEV != viewModel.viewfinderTools.exposureBiasEV {
                            let crossedZero = (lastHapticEV < 0 && nextEV >= 0)
                                || (lastHapticEV > 0 && nextEV <= 0)
                                || (lastHapticEV != 0 && nextEV == 0)
                            if crossedZero {
                                UISelectionFeedbackGenerator().selectionChanged()
                            }
                            lastHapticEV = nextEV
                            viewModel.setExposureBias(nextEV)
                        }
                    }
                    .onEnded { _ in
                        guard evDragStartBias != nil else { return }
                        evDragStartBias = nil
                        isDraggingEV = false
                        scheduleFocusReticleAutoHide()
                    }
            )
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

    private func scheduleFocusReticleAutoHide() {
        focusAutoHideTask?.cancel()
        guard !viewModel.viewfinderTools.isAEAFLocked, !isDraggingEV else { return }
        focusAutoHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard !Task.isCancelled, !isDraggingEV, !viewModel.viewfinderTools.isAEAFLocked else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                showFocusReticle = false
            }
        }
    }

    /// Apple Native Camera-style yellow focus reticle with an adjacent vertical sun-icon EV scrollbar.
    /// Tap anywhere to focus, then drag up/down anywhere on the viewfinder to dial exposure bias (`±2.0 EV`).
    private func focusReticleWithEVScrollbar(in size: CGSize) -> some View {
        let pt = viewModel.viewfinderTools.focusPoint
        let ev = viewModel.viewfinderTools.exposureBiasEV
        let progress = CGFloat(viewModel.viewfinderTools.normalizedExposureProgress)
        let trackHeight: CGFloat = 96
        let sunOffsetY = (0.5 - progress) * trackHeight
        let placeOnLeading = ViewfinderToolsState.shouldPlaceEVBarOnLeadingSide(
            focusPoint: pt,
            hudRotationDegrees: viewModel.hudControlRotationDegrees
        )
        let showActiveTrack = isDraggingEV || abs(ev) >= 0.05
        let upperTrackLength = max(0, (trackHeight / 2.0 + sunOffsetY) - 11)
        let lowerTrackLength = max(0, (trackHeight / 2.0 - sunOffsetY) - 11)

        return ZStack {
            // Classic Apple Camera 68x68 yellow focus square with subtle center edge ticks
            ZStack {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .stroke(Color.yellow, lineWidth: 1.5)
                    .frame(width: 68, height: 68)
                // Inner center ticks on all four edges
                VStack {
                    Rectangle().fill(Color.yellow).frame(width: 1.5, height: 5)
                    Spacer()
                    Rectangle().fill(Color.yellow).frame(width: 1.5, height: 5)
                }
                .frame(height: 68)
                HStack {
                    Rectangle().fill(Color.yellow).frame(width: 5, height: 1.5)
                    Spacer()
                    Rectangle().fill(Color.yellow).frame(width: 5, height: 1.5)
                }
                .frame(width: 68)
            }
            .shadow(color: .black.opacity(0.45), radius: 2)

            // Adjacent vertical sun-icon EV exposure scrollbar (flips to leading side near screen edge)
            ZStack {
                // Upper & lower hairline track with clean break around the sun glyph
                VStack(spacing: 0) {
                    Capsule()
                        .fill(Color.yellow.opacity(showActiveTrack ? 0.92 : 0.42))
                        .frame(width: 1.5, height: upperTrackLength)
                    Spacer(minLength: 22)
                    Capsule()
                        .fill(Color.yellow.opacity(showActiveTrack ? 0.92 : 0.42))
                        .frame(width: 1.5, height: lowerTrackLength)
                }
                .frame(height: trackHeight)
                .shadow(color: .black.opacity(0.45), radius: 1.5)

                Image(systemName: "sun.max.fill")
                    .font(.system(size: isDraggingEV ? 17 : 15, weight: .regular))
                    .foregroundStyle(Color.yellow)
                    .shadow(color: .black.opacity(0.55), radius: 2)
                    .offset(y: sunOffsetY)
            }
            .frame(width: 28, height: trackHeight + 16)
            .offset(x: placeOnLeading ? -52 : 52)
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("focusReticleEVScrollbar")
            .accessibilityLabel("Viewfinder exposure bias scrollbar")
            .accessibilityValue(viewModel.viewfinderTools.formattedEV)

            // 1-tap Focus / Exposure Lock toggle button right below the focus square
            let isLocked = viewModel.viewfinderTools.isAEAFLocked || viewModel.viewfinderTools.isFocusLocked
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                if isLocked {
                    viewModel.unlockAEAF()
                    scheduleFocusReticleAutoHide()
                } else {
                    focusAutoHideTask?.cancel()
                    viewModel.focusViewfinder(at: pt, lockAEAF: true)
                    showFocusReticle = true
                }
            } label: {
                Image(systemName: isLocked ? "lock.fill" : "lock.open")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(isLocked ? Color.black : Color.yellow)
                    .frame(width: 28, height: 28)
                    .background(
                        isLocked ? Color.yellow : Color.black.opacity(0.55),
                        in: Circle()
                    )
                    .overlay(
                        Circle()
                            .stroke(Color.yellow.opacity(isLocked ? 0 : 0.75), lineWidth: 1)
                    )
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .offset(y: 52)
            .accessibilityIdentifier("focusReticleLockButton")
            .accessibilityLabel(isLocked ? "Unlock focus and exposure" : "Lock focus and exposure")
            .accessibilityValue(isLocked ? "Locked" : "Unlocked")
        }
        .rotationEffect(hudRotation)
        .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
        .position(x: pt.x * size.width, y: pt.y * size.height)
    }

    private var hudRotation: Angle {
        .degrees(viewModel.hudControlRotationDegrees)
    }

    private var hudRotationAnimation: Animation? {
        reduceMotion ? nil : .spring(duration: 0.40, bounce: 0.06)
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

    // MARK: - Top Spatialify-Style Quick Bar (1:1 Circular Rotating Controls — Zero Clipping at ±90°)

    private var topQuickBar: some View {
        let isPhotoMode = viewModel.viewfinderTools.mediaKind == .spatialPhoto && !viewModel.isQuickTakeRecording
        return LiquidGlassCluster(spacing: SpatiallyTokens.Spacing.xs) {
            HStack(spacing: SpatiallyTokens.Spacing.xs) {
                if isPhotoMode {
                    VStack(spacing: 0) {
                        Text("12M")
                            .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                        Text("3D")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                    }
                    .foregroundStyle(.yellow)
                    .rotationEffect(hudRotation)
                    .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                    .frame(width: SpatiallyTokens.minTouchTarget, height: SpatiallyTokens.minTouchTarget)
                    .fixedSize()
                    .liquidGlassCircle(tint: Color.yellow.opacity(0.25), interactive: false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("12 megapixel Spatial Photo HEIC")
                } else {
                    quickResolutionButton
                    quickHDRButton
                }
                Spacer(minLength: 4)
                thermalAndRateBadge
            }
            .frame(height: SpatiallyTokens.minTouchTarget)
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
            let tier = viewModel.activeProfile.qualityTier
            let resolvedShort = tier == .uhd4K ? "4K" : (tier == .smooth60fps ? "60" : "1K")
            VStack(spacing: 0) {
                if viewModel.isAutoQualityEnabled {
                    Text(viewModel.t(.autoModeShort))
                        .font(.system(size: 8.5, weight: .heavy, design: .rounded))
                        .foregroundStyle(SpatiallyTokens.accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .fixedSize()
                    Text(resolvedShort)
                        .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .fixedSize()
                } else {
                    Text(tier == .uhd4K ? "4K" : (tier == .smooth60fps ? "60" : viewModel.t(.qualityStandardShort)))
                        .font(.system(size: tier == .standard ? 11 : 12, weight: .bold, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .fixedSize()
                    Text(tier == .uhd4K ? "30" : (tier == .smooth60fps ? "FPS" : "30"))
                        .font(.system(size: 9, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .contentTransition(.numericText())
            .rotationEffect(hudRotation)
            .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
            .frame(width: SpatiallyTokens.minTouchTarget, height: SpatiallyTokens.minTouchTarget)
            .fixedSize()
            .liquidGlassCircle(
                tint: viewModel.isAutoQualityEnabled ? SpatiallyTokens.accent.opacity(0.22) : nil,
                interactive: true
            )
        }
        .buttonStyle(.plain)
        .disabled(viewModel.sessionController.phase.isRecordingOrPaused)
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
            // Apple Native Camera style: always displays "HDR" — lit yellow when ON, dimmed + diagonal slash when OFF
            ZStack {
                Text("HDR")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(isHDR ? Color.yellow : Color.white.opacity(0.42))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .fixedSize()
                if !isHDR {
                    Capsule()
                        .fill(Color.white.opacity(0.60))
                        .frame(width: 24, height: 1.5)
                        .rotationEffect(.degrees(-32))
                }
            }
            .rotationEffect(hudRotation)
            .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
            .frame(width: SpatiallyTokens.minTouchTarget, height: SpatiallyTokens.minTouchTarget)
            .fixedSize()
            .liquidGlassCircle(
                tint: isHDR ? Color.yellow.opacity(0.24) : nil,
                interactive: true,
                fallbackFill: isHDR ? Color.yellow.opacity(0.28) : Color.white.opacity(0.10)
            )
        }
        .buttonStyle(.plain)
        .disabled(viewModel.sessionController.phase.isRecordingOrPaused)
        .accessibilityLabel("Dynamic range")
        .accessibilityValue(viewModel.activeProfile.hdrMode.label)
        .accessibilityHint("Tap to toggle 10-bit HLG HDR")
    }

    private var thermalAndRateBadge: some View {
        let estimate = viewModel.sessionController.currentStorageEstimate(at: Date().timeIntervalSince1970)
        let forecast = viewModel.thermalForecast
        let tierColor = powerTierColor(forecast.powerTier)
        let iconName: String = {
            if forecast.limitingFactor == .storage { return "internaldrive" }
            if forecast.thermalLevel >= .serious { return "flame.fill" }
            switch forecast.powerTier {
            case .highPower: return "flame.fill"
            case .balanced: return "thermometer.medium"
            case .coolConservative: return "snowflake"
            }
        }()
        let badgeTint = forecast.riskLevel == .comfortable ? tierColor : thermalColor
        return Button {
            if reduceMotion {
                showThermalForecastCard.toggle()
            } else {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                    showThermalForecastCard.toggle()
                }
            }
        } label: {
            // 1:1 44x44 Liquid Glass circle — inner thermal icon + k-m range rotates smoothly with gravity (zero clip!)
            VStack(spacing: 1) {
                Image(systemName: iconName)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(badgeTint)
                    .accessibilityHidden(true)
                Text(forecast.compactRangeBadge)
                    .font(.system(size: 9.5, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(forecast.riskLevel == .comfortable ? Color.primary : thermalColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .fixedSize()
            }
            .rotationEffect(hudRotation)
            .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
            .frame(width: SpatiallyTokens.minTouchTarget, height: SpatiallyTokens.minTouchTarget)
            .fixedSize()
            .liquidGlassCircle(
                tint: showThermalForecastCard ? badgeTint.opacity(0.28) : nil,
                interactive: true
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("thermalForecastBadge")
        .accessibilityLabel("Thermal forecast: \(forecast.powerTier.localizedLabel(in: viewModel.language)), \(forecast.hotCountdownText(language: viewModel.language)), \(forecast.remainingRecordingText(language: viewModel.language)), \(Int(estimate.megabytesPerMinute)) megabytes per minute")
        .accessibilityHint("Tap to adjust quality versus low heat and inspect remaining recording time")
    }

    private func powerTierColor(_ tier: ThermalPowerTier) -> Color {
        switch tier {
        case .highPower: return .orange
        case .balanced: return SpatiallyTokens.accent
        case .coolConservative: return .green
        }
    }

    /// Floating Liquid Glass Thermal Overheat, Power Tier & Remaining Recording Time forecast card.
    /// Anchored below `topQuickBar` in the top overlay layer — zero layout push!
    private var thermalForecastOverlayCard: some View {
        let forecast = viewModel.thermalForecast
        let estimate = viewModel.sessionController.currentStorageEstimate(at: Date().timeIntervalSince1970)
        let freeGB = Double(viewModel.sessionController.capabilities.availableStorageBytes) / 1_000_000_000.0
        let limitLabel = forecast.limitingFactor == .thermal
            ? viewModel.t(.thermalLimitByHeat)
            : viewModel.t(.thermalLimitByStorage)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label("\(viewModel.activeProfile.name) · \(forecast.powerTier.localizedLabel(in: viewModel.language))", systemImage: "thermometer.medium")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(powerTierColor(forecast.powerTier))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    if viewModel.isAutoQualityEnabled {
                        viewModel.setQualityLadderIndex(viewModel.qualityLadderIndex)
                    } else {
                        viewModel.enableSmartAutoQuality()
                    }
                } label: {
                    Text(viewModel.t(.autoModeShort))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(viewModel.isAutoQualityEnabled ? Color.black : Color.secondary)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(
                            viewModel.isAutoQualityEnabled ? SpatiallyTokens.accent : Color.white.opacity(0.1),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .disabled(viewModel.sessionController.phase.isRecordingOrPaused)
                .accessibilityIdentifier("smartAutoToggleButton")

                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                        showThermalForecastCard = false
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close thermal forecast")
            }

            // Single intuitive Quality ↔ Low-Heat Seekbar with Cool (-) and High Quality (+) step buttons
            HStack(spacing: 10) {
                Button {
                    viewModel.stepQualityDown()
                } label: {
                    Image(systemName: "snowflake")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.green)
                        .frame(width: 30, height: 30)
                        .background(Color.green.opacity(0.16), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.sessionController.phase.isRecordingOrPaused || viewModel.qualityLadderIndex <= 0)
                .accessibilityIdentifier("qualityStepDownButton")
                .accessibilityLabel("Lower quality and heat")

                Slider(
                    value: Binding(
                        get: { Double(viewModel.qualityLadderIndex) },
                        set: { viewModel.setQualityLadderIndex(Int($0.rounded())) }
                    ),
                    in: 0...Double(SpatialCaptureProfile.qualityHeatLadder.count - 1),
                    step: 1
                )
                .tint(powerTierColor(forecast.powerTier))
                .disabled(viewModel.sessionController.phase.isRecordingOrPaused)
                .accessibilityIdentifier("qualityThermalSeekbar")
                .accessibilityLabel("Quality versus low heat balance")
                .accessibilityValue("\(viewModel.activeProfile.name), \(forecast.powerTier.localizedLabel(in: viewModel.language))")

                Button {
                    viewModel.stepQualityUp()
                } label: {
                    Image(systemName: "sparkles")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.orange)
                        .frame(width: 30, height: 30)
                        .background(Color.orange.opacity(0.16), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.sessionController.phase.isRecordingOrPaused || viewModel.qualityLadderIndex >= SpatialCaptureProfile.qualityHeatLadder.count - 1)
                .accessibilityIdentifier("qualityStepUpButton")
                .accessibilityLabel("Higher quality")
            }

            if viewModel.isAutoQualityEnabled {
                Text(viewModel.smartAutoDecision.reason.localizedSummary(in: viewModel.language))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(SpatiallyTokens.accent)
                    .lineLimit(1)
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(viewModel.t(.thermalHotPredictionLabel))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(forecast.hotCountdownText(language: viewModel.language))
                        .font(.subheadline.monospacedDigit().weight(.bold))
                        .foregroundStyle(forecast.riskLevel == .comfortable ? Color.primary : thermalColor)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 2) {
                    Text(viewModel.t(.thermalRemainingLabel))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(forecast.remainingRecordingText(language: viewModel.language))
                        .font(.subheadline.monospacedDigit().weight(.bold))
                        .foregroundStyle(SpatiallyTokens.accent)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 8) {
                Text("\(viewModel.t(.thermalCurrentStateLabel)): \(forecast.thermalLevel.localizedLabel(in: viewModel.language))")
                Text("·")
                Text("\(viewModel.t(.thermalBottleneckLabel)): \(limitLabel)")
                Spacer()
                Text(String(format: "%.0f GB · %.0f MB/m", freeGB, estimate.megabytesPerMinute))
                    .monospacedDigit()
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlassPanel(cornerRadius: 18, tint: Color.black.opacity(0.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("thermalForecastCard")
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

    // MARK: - In-Place Pro Tools Config Overlay (Directly Covers Control Deck, Apple Camera UX)

    private var proToolsDrawer: some View {
        VStack(spacing: 6) {
            // Subtle iOS 26 Camera sheet grabber bar
            Capsule()
                .fill(Color.white.opacity(0.32))
                .frame(width: 36, height: 4)
                .accessibilityHidden(true)

            // Row 1 (fixed 34pt): All 1:1 circular buttons — zero clipping when rotated ±90°!
            HStack(spacing: SpatiallyTokens.Spacing.xs) {
                Button {
                    viewModel.viewfinderTools.showHorizonLevel.toggle()
                } label: {
                    Image(systemName: "level")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(viewModel.viewfinderTools.showHorizonLevel ? Color.yellow : .secondary)
                        .rotationEffect(hudRotation)
                        .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                        .frame(width: 34, height: 34)
                        .fixedSize()
                        .liquidGlassCircle(interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Horizon spirit level")
                .accessibilityValue(viewModel.viewfinderTools.showHorizonLevel ? "On" : "Off")

                Button {
                    viewModel.viewfinderTools.showHorizonGrid.toggle()
                } label: {
                    Image(systemName: viewModel.viewfinderTools.showHorizonGrid ? "grid" : "grid.circle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(viewModel.viewfinderTools.showHorizonGrid ? SpatiallyTokens.accent : .secondary)
                        .rotationEffect(hudRotation)
                        .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                        .frame(width: 34, height: 34)
                        .fixedSize()
                        .liquidGlassCircle(interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stereo horizon grid")
                .accessibilityValue(viewModel.viewfinderTools.showHorizonGrid ? "On" : "Off")

                previewModeMenu

                Spacer(minLength: 4)

                Button {
                    if reduceMotion {
                        showProToolsDrawer = false
                    } else {
                        withAnimation(.easeOut(duration: 0.2)) {
                            showProToolsDrawer = false
                        }
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .rotationEffect(hudRotation)
                        .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                        .frame(width: 34, height: 34)
                        .fixedSize()
                        .liquidGlassCircle(tint: SpatiallyTokens.accent.opacity(0.6), interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Pro camera tools")
                .accessibilityValue("Expanded")
                .accessibilityHint("Close pro camera controls and return to shutter")
            }
            .frame(height: 34)

            // Row 2 (fixed 56pt): 5 Apple Camera-style 1:1 square circular tool tiles (zero overlap at ±90°)
            HStack(spacing: 6) {
                toolPill(
                    title: viewModel.viewfinderTools.isFocusLocked ? viewModel.t(.toolMFLock) : viewModel.t(.toolFocus),
                    accessibilityTitle: viewModel.viewfinderTools.isFocusLocked ? "MF Lock" : "Focus",
                    systemImage: viewModel.viewfinderTools.isFocusLocked ? "lock.fill" : "camera.metering.center.weighted",
                    active: viewModel.viewfinderTools.isFocusLocked
                ) {
                    viewModel.toggleFocusLock()
                }

                toolPill(
                    title: viewModel.viewfinderTools.torchMode == .off ? viewModel.t(.toolTorch) : viewModel.viewfinderTools.torchMode.label,
                    accessibilityTitle: viewModel.viewfinderTools.torchMode == .off ? "Torch" : "Torch \(viewModel.viewfinderTools.torchMode.label)",
                    systemImage: viewModel.viewfinderTools.torchMode == .off ? "bolt.slash" : "bolt.fill",
                    active: viewModel.viewfinderTools.torchMode != .off
                ) {
                    viewModel.cycleTorch()
                }

                toolPill(
                    title: viewModel.viewfinderTools.timerOption == .off ? viewModel.t(.toolTimer) : viewModel.viewfinderTools.timerOption.label,
                    accessibilityTitle: viewModel.viewfinderTools.timerOption == .off ? "Timer" : viewModel.viewfinderTools.timerOption.label,
                    systemImage: "timer",
                    active: viewModel.viewfinderTools.timerOption != .off
                ) {
                    viewModel.viewfinderTools.cycleTimer()
                }

                toolPill(
                    title: viewModel.t(.toolZebra),
                    accessibilityTitle: "Zebra",
                    systemImage: "sun.max",
                    active: viewModel.viewfinderTools.showZebraOverexposure
                ) {
                    viewModel.viewfinderTools.showZebraOverexposure.toggle()
                }

                toolPill(
                    title: viewModel.t(.toolPeaking),
                    accessibilityTitle: "Peaking",
                    systemImage: "scope",
                    active: viewModel.viewfinderTools.showFocusPeaking
                ) {
                    viewModel.viewfinderTools.showFocusPeaking.toggle()
                }
            }
            .frame(height: 56)

            // Row 3 (fixed 32pt): Context precision slider — Manual Focus when MF locked, else EV
            HStack(spacing: SpatiallyTokens.Spacing.sm) {
                if viewModel.viewfinderTools.isFocusLocked {
                    Label(viewModel.viewfinderTools.formattedFocusDistance, systemImage: "lock.fill")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.yellow)
                        .lineLimit(1)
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
                } else {
                    Label(viewModel.viewfinderTools.formattedEV, systemImage: "sun.max.fill")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.yellow)
                        .lineLimit(1)
                        .frame(width: 82, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { viewModel.viewfinderTools.exposureBiasEV },
                            set: { viewModel.setExposureBias($0) }
                        ),
                        in: ViewfinderToolsState.evRange,
                        step: 0.1
                    )
                    .tint(.yellow)
                    .accessibilityLabel("Exposure compensation")
                    .accessibilityValue(viewModel.viewfinderTools.formattedEV)
                }
            }
            .frame(height: 32)
        }
        .padding(.horizontal, SpatiallyTokens.Spacing.md)
        .padding(.vertical, 8)
        .frame(height: Self.fixedBottomDeckHeight)
        .liquidGlassPanel(tint: Color.black.opacity(0.45))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("proToolsOverlay")
    }

    /// 1:1 square circular tool button matching Apple iOS 26 Camera's bottom control sheet:
    /// rotates cleanly at ±90° without ever colliding with sibling buttons or clipping outside the card!
    private func toolPill(
        title: String,
        accessibilityTitle: String,
        systemImage: String,
        active: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(active ? Color.black : Color.white)
                    .frame(width: 34, height: 34)
                    .background(
                        active ? Color.yellow : Color.white.opacity(0.14),
                        in: Circle()
                    )
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(active ? Color.yellow : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .rotationEffect(hudRotation)
            .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
            .frame(width: 56, height: 56)
            .fixedSize()
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityAddTraits(active ? [.isSelected] : [])
    }

    // MARK: - Bottom Shutter Deck (Spatialify-Clean Minimal Liquid Glass Dock)

    private var bottomShutterDeck: some View {
        let isPhotoMode = viewModel.viewfinderTools.mediaKind == .spatialPhoto && !viewModel.isQuickTakeRecording
        let isRecording = viewModel.sessionController.phase.isRecording
        let isPaused = viewModel.sessionController.phase.isPaused
        let isSessionActive = viewModel.sessionController.phase.isRecordingOrPaused
        let showPauseAndPhotoButtons = isSessionActive && !viewModel.isQuickTakeRecording
        let footerText: String = {
            if let status = viewModel.statusMessage, !status.isEmpty {
                return status
            }
            if isPaused {
                return viewModel.t(.hintRecordingPaused)
            }
            if isRecording {
                return viewModel.isQuickTakeRecording
                    ? viewModel.t(.hintQuickTakeRelease)
                    : viewModel.t(.hintRecordingActive)
            }
            return isPhotoMode
                ? viewModel.t(.hintPhotoQuickTake)
                : viewModel.t(.hintTapFocusSlideEV)
        }()

        return VStack(spacing: SpatiallyTokens.Spacing.sm) {
            // Row 1 (fixed 34pt): Mode switcher when idle; stays clear while recording/paused
            // (recording timer is elevated prominently onto the top HUD so you never forget you're recording!)
            ZStack {
                if !isSessionActive {
                    HStack(spacing: SpatiallyTokens.Spacing.sm) {
                        ForEach(CaptureMediaKind.allCases) { kind in
                            let selected = viewModel.viewfinderTools.mediaKind == kind
                            let accentTint: Color = kind == .spatialPhoto ? .yellow : SpatiallyTokens.tallyRed
                            Button {
                                guard !viewModel.sessionController.phase.isRecordingOrPaused else { return }
                                UISelectionFeedbackGenerator().selectionChanged()
                                viewModel.viewfinderTools.mediaKind = kind
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: kind == .spatialPhoto ? "camera.fill" : "video.fill")
                                        .font(.caption2.weight(.bold))
                                    Text(kind == .spatialPhoto ? viewModel.t(.modeSpatialPhoto) : viewModel.t(.modeSpatialVideo))
                                        .font(.caption.weight(selected ? .bold : .medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(selected ? (kind == .spatialPhoto ? Color.black : Color.white) : .secondary)
                                .padding(.horizontal, 12)
                                .frame(height: 32)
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
            }
            .frame(height: 34)

            // Row 2 (fixed 76pt): Apple Native Camera 3-zone shutter row:
            // - Idle: [Corner Thumbnail] · (Shutter) · [Tools]
            // - Recording / Paused: [Pause/Resume] · (Stop) · [Spatial Photo Shutter] (works EVEN while paused!)
            HStack(alignment: .center) {
                if showPauseAndPhotoButtons {
                    pauseResumeButton
                } else {
                    cornerPreviewButton
                }
                Spacer()
                shutterButton
                Spacer()
                if showPauseAndPhotoButtons {
                    inRecordingSpatialPhotoButton
                } else {
                    proToolsToggleButton
                }
            }
            .frame(height: 76)

            // Row 3 (fixed 18pt): Single-line status / hint bar — always present so deck height never jumps!
            Text(footerText)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity)
                .frame(height: 18)
        }
        .padding(.horizontal, SpatiallyTokens.Spacing.md)
        .padding(.vertical, SpatiallyTokens.Spacing.sm)
        .frame(height: Self.fixedBottomDeckHeight)
        .liquidGlassPanel()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bottomShutterDeck")
    }

    /// Apple iOS 18+/26 Native Camera-style Pause / Resume button (`50×50` 1:1 circle — zero rotation clip).
    private var pauseResumeButton: some View {
        let isPaused = viewModel.sessionController.phase.isPaused
        return Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            viewModel.togglePauseRecording()
        } label: {
            ZStack {
                if isPaused {
                    Circle()
                        .fill(SpatiallyTokens.tallyRed)
                        .frame(width: 22, height: 22)
                } else {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .rotationEffect(hudRotation)
            .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
            .frame(width: 50, height: 50)
            .fixedSize()
            .liquidGlassCircle(
                tint: isPaused ? SpatiallyTokens.tallyRed.opacity(0.28) : nil,
                interactive: true
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("pauseResumeRecordingButton")
        .accessibilityLabel(isPaused ? "Resume spatial video recording" : "Pause spatial video recording")
    }

    /// Apple Camera-style secondary white shutter button for capturing verified StereoPair HEIC Spatial Photos
    /// BOTH during active recording AND while paused (exceeding Apple Native Camera!).
    private var inRecordingSpatialPhotoButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            viewModel.captureSpatialPhoto()
        } label: {
            ZStack {
                Circle()
                    .stroke(Color.white, lineWidth: 2.5)
                    .frame(width: 50, height: 50)
                Circle()
                    .fill(Color.white)
                    .frame(width: 40, height: 40)
                Image(systemName: "camera.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.black.opacity(0.75))
                    .rotationEffect(hudRotation)
                    .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
            }
            .frame(width: 50, height: 50)
            .fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("stillPhotoDuringRecordingButton")
        .accessibilityLabel("Capture spatial photo while recording or paused")
    }

    /// 1:1 circular Apple iOS 26 Camera-style Tools button (`50×50` circle — rotates ±90° with zero overflow).
    /// Subtly glows yellow when any pro assist (Focus Lock, Torch, Timer, Zebra, Peaking) is active so
    /// the viewfinder stays clean without floating clutter badges.
    private var proToolsToggleButton: some View {
        let hasActiveAssist = viewModel.viewfinderTools.isFocusLocked
            || viewModel.viewfinderTools.torchMode != .off
            || viewModel.viewfinderTools.timerOption != .off
            || viewModel.viewfinderTools.showZebraOverexposure
            || viewModel.viewfinderTools.showFocusPeaking
        return Button {
            if reduceMotion {
                showProToolsDrawer.toggle()
            } else {
                withAnimation(.easeOut(duration: 0.2)) {
                    showProToolsDrawer.toggle()
                }
            }
        } label: {
            Image(systemName: showProToolsDrawer ? "xmark" : "circle.grid.2x2.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(showProToolsDrawer || hasActiveAssist ? Color.yellow : Color.white)
                .rotationEffect(hudRotation)
                .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                .frame(width: 50, height: 50)
                .fixedSize()
                .liquidGlassCircle(
                    tint: showProToolsDrawer || hasActiveAssist ? Color.yellow.opacity(0.26) : nil,
                    interactive: true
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
                    Text(warning.localizedMessage(in: viewModel.language))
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
                viewModel.statusMessage = viewModel.t(.previewEmptyStatus)
            }
        } label: {
            ZStack(alignment: .bottomTrailing) {
                if let thumb = viewModel.latestCapturedMedia?.thumbnail {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                        .rotationEffect(hudRotation)
                        .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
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
                                .rotationEffect(hudRotation)
                                .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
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
                        .rotationEffect(hudRotation)
                        .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                        .padding(4)
                        .background(Color.black.opacity(0.65), in: Circle())
                        .padding(3)
                }
            }
            .frame(width: 50, height: 50)
            .fixedSize()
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
            Image(systemName: "eye")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
                .rotationEffect(hudRotation)
                .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                .frame(width: 34, height: 34)
                .fixedSize()
                .liquidGlassCircle(interactive: true)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Stereo preview mode")
        .accessibilityValue(viewModel.previewMode.displayName)
    }

    private var normalizedHUDRotationQuadrant: Int {
        let mod = Int(viewModel.hudControlRotationDegrees.rounded()) % 360
        let pos = (mod + 360) % 360
        if pos >= 45 && pos < 135 { return 90 }
        if pos >= 225 && pos < 315 { return 270 }
        return 0
    }

    private var isLandscapeHUDRotation: Bool {
        normalizedHUDRotationQuadrant == 90 || normalizedHUDRotationQuadrant == 270
    }

    /// Physical top-center edge in the portrait window when the iPhone is held in landscape.
    private var landscapeHUDPhysicalTopEdgeAlignment: Alignment {
        normalizedHUDRotationQuadrant == 270 ? .leading : .trailing
    }

    private var recordingTimerLabel: some View {
        let isRecording = viewModel.sessionController.phase.isRecording
        let isPaused = viewModel.sessionController.phase.isPaused
        let dotColor: Color = isPaused ? .yellow : SpatiallyTokens.tallyRed
        let text: String = {
            if isPaused {
                return "\(viewModel.t(.pausedBadgeLabel)) · \(formatTime(viewModel.elapsedDisplay))"
            }
            if viewModel.isQuickTakeRecording {
                return "QUICKTAKE · \(formatTime(viewModel.elapsedDisplay))"
            }
            return formatTime(viewModel.elapsedDisplay)
        }()
        let isLandscape = isLandscapeHUDRotation
        let innerContent = HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
                .opacity(isRecording && isShutterPulsing ? 0.30 : 1.0)
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline.monospacedDigit().weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize()
        }
        .rotationEffect(hudRotation)
        .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)

        return Group {
            if isLandscape {
                // Unrotated vertical edge-hugging Liquid Glass capsule at physical top-center;
                // ONLY the inner dot + time rotates smoothly!
                innerContent
                    .frame(width: 32, height: isPaused || viewModel.isQuickTakeRecording ? 136 : 92)
                    .fixedSize()
                    .liquidGlassCapsule(
                        tint: dotColor.opacity(isPaused ? 0.45 : 0.72),
                        interactive: false,
                        fallbackFill: dotColor.opacity(0.65)
                    )
            } else {
                innerContent
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .fixedSize()
                    .liquidGlassCapsule(
                        tint: dotColor.opacity(isPaused ? 0.45 : 0.72),
                        interactive: false,
                        fallbackFill: dotColor.opacity(0.65)
                    )
            }
        }
        .accessibilityIdentifier("hudRecordingTimer")
        .accessibilityLabel("Recording duration \(formatTime(viewModel.elapsedDisplay))")
    }

    private var shutterButton: some View {
        let isPhoto = viewModel.viewfinderTools.mediaKind == .spatialPhoto
        let isSessionActive = viewModel.sessionController.phase.isRecordingOrPaused
        let canStart = viewModel.sessionController.canStartRecording

        return Group {
            if isPhoto {
                // Spatial Photo shutter with Apple Camera QuickTake (requires landscape stereo baseline):
                // - Quick tap -> verified StereoPair HEIC Spatial Photo saved to Photos / Google Photos
                // - Press & hold (>= 0.32s) -> seamlessly morphs into QuickTake Spatial Video recording!
                let canShootPhoto = viewModel.sessionController.orientation.isHorizontalStereoAligned
                ZStack {
                    Circle()
                        .stroke(viewModel.isQuickTakeRecording ? SpatiallyTokens.tallyRed : (canShootPhoto ? Color.white : Color.white.opacity(0.45)), lineWidth: viewModel.isQuickTakeRecording ? 4.5 : 3.5)
                        .frame(width: viewModel.isQuickTakeRecording ? 76 : 68, height: viewModel.isQuickTakeRecording ? 76 : 68)
                    Circle()
                        .fill(viewModel.isQuickTakeRecording ? SpatiallyTokens.tallyRed : (canShootPhoto ? Color.white : Color.secondary))
                        .frame(width: isPressingPhotoShutter && !viewModel.isQuickTakeRecording ? 48 : 54, height: isPressingPhotoShutter && !viewModel.isQuickTakeRecording ? 48 : 54)
                    if !viewModel.isQuickTakeRecording {
                        Image(systemName: "camera.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.black.opacity(canShootPhoto ? 0.72 : 0.45))
                            .rotationEffect(hudRotation)
                            .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                    }
                }
                .frame(width: 76, height: 76)
                .contentShape(Circle())
                .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.78), value: viewModel.isQuickTakeRecording)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isPressingPhotoShutter)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            guard canShootPhoto, !isPressingPhotoShutter else { return }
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
                            let wasPressing = isPressingPhotoShutter
                            let wasQuickTake = viewModel.isQuickTakeRecording
                            isPressingPhotoShutter = false
                            guard wasPressing || wasQuickTake else {
                                if !canShootPhoto {
                                    viewModel.statusMessage = viewModel.t(.warnPortraitBlocked)
                                }
                                return
                            }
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
                    let isActivelyRecording = viewModel.sessionController.phase.isRecording
                    ZStack {
                        if isActivelyRecording {
                            Circle()
                                .stroke(SpatiallyTokens.tallyRed.opacity(isShutterPulsing ? 0.18 : 0.65), lineWidth: 3)
                                .frame(width: 72, height: 72)
                                .scaleEffect(isShutterPulsing ? 1.14 : 1.0)
                        }
                        Circle()
                            .stroke(isActivelyRecording ? SpatiallyTokens.tallyRed.opacity(0.95) : Color.white, lineWidth: 3.5)
                            .frame(width: 68, height: 68)
                        RoundedRectangle(cornerRadius: isSessionActive ? 8 : 27, style: .continuous)
                            .fill(isSessionActive || canStart ? SpatiallyTokens.tallyRed : Color.secondary)
                            .frame(width: isSessionActive ? 28 : 54, height: isSessionActive ? 28 : 54)
                            .scaleEffect(isActivelyRecording && isShutterPulsing ? 0.90 : 1.0)
                    }
                    .frame(width: 76, height: 76)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!isSessionActive && !canStart)
                .accessibilityLabel(isSessionActive ? "Stop spatial video recording" : "Start spatial video recording")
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
                        ContentUnavailableView(viewModel.t(.previewLoadFailed), systemImage: "photo")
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
                            Label(viewModel.t(.saveToPhotos), systemImage: "photo.badge.plus")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .liquidGlassButtonStyle(prominent: true)
                        .minimumTouchTarget()

                        if media.clip != nil {
                            Button {
                                show3DViewer = true
                            } label: {
                                Label(viewModel.t(.view3D), systemImage: "eyeglasses")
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
            .navigationTitle(media.isVideo ? viewModel.t(.previewVideoTitle) : viewModel.t(.previewPhotoTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(viewModel.t(.doneButton)) { dismiss() }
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
