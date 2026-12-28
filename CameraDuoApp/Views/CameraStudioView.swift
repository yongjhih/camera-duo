import AVFoundation
import AVKit
import CameraDuoCore
import SwiftUI

struct CameraSessionPreviewRepresentable: UIViewRepresentable {
    let route: CaptureRoute
    let routeAEngine: RouteASpatialCaptureEngine
    let routeBEngine: RouteBMultiCamCaptureEngine
    let pipController: CameraPiPController
    let videoRotationAngle: CGFloat
    let useUltraWidePreview: Bool
    let isPreviewHidden: Bool

    func makeUIView(context: Context) -> PreviewContainerView {
        let view = PreviewContainerView(
            routeAEngine: routeAEngine,
            routeBEngine: routeBEngine,
            pipController: pipController
        )
        view.apply(route: route, rotationAngle: videoRotationAngle, useUltraWide: useUltraWidePreview, isPreviewHidden: isPreviewHidden)
        return view
    }

    func updateUIView(_ uiView: PreviewContainerView, context: Context) {
        uiView.apply(route: route, rotationAngle: videoRotationAngle, useUltraWide: useUltraWidePreview, isPreviewHidden: isPreviewHidden)
    }

    /// Hosts three dedicated permanent `AVCaptureVideoPreviewLayer`s:
    /// - `routeALayer` (Route A official Dual-Wide session)
    /// - `routeBWideLayer` (Route B Wide 1×/2×/3× port)
    /// - `routeBUltraWideLayer` (Route B Ultra-Wide 0.5× port)
    /// Switching Route A ↔ B OR switching `.5× ↔ 1×/2×/3×` OR hiding preview for OLED blackout
    /// ONLY toggles `isHidden` on the Main Thread — ZERO `session.beginConfiguration()` / `removeConnection` rebuilds!
    final class PreviewContainerView: UIView {
        private let routeALayer = AVCaptureVideoPreviewLayer()
        private let routeBWideLayer = AVCaptureVideoPreviewLayer()
        private let routeBUltraWideLayer = AVCaptureVideoPreviewLayer()
        private weak var routeBEngine: RouteBMultiCamCaptureEngine?
        private weak var pipController: CameraPiPController?
        private var lastRoute: CaptureRoute?
        private var lastAngle: CGFloat?
        private var lastUseUltraWide: Bool?
        private var lastPreviewHidden: Bool?

        init(
            routeAEngine: RouteASpatialCaptureEngine,
            routeBEngine: RouteBMultiCamCaptureEngine,
            pipController: CameraPiPController
        ) {
            self.routeBEngine = routeBEngine
            self.pipController = pipController
            super.init(frame: .zero)
            backgroundColor = .black

            routeALayer.videoGravity = .resizeAspect
            routeALayer.session = routeAEngine.session
            layer.addSublayer(routeALayer)
            routeAEngine.attachPreviewLayer(routeALayer)

            routeBWideLayer.videoGravity = .resizeAspect
            routeBWideLayer.setSessionWithNoConnection(routeBEngine.session)
            routeBWideLayer.opacity = 1.0
            layer.addSublayer(routeBWideLayer)

            routeBUltraWideLayer.videoGravity = .resizeAspect
            routeBUltraWideLayer.setSessionWithNoConnection(routeBEngine.session)
            routeBUltraWideLayer.opacity = 0.0
            layer.addSublayer(routeBUltraWideLayer)

            routeBEngine.attachPreviewLayers(wideLayer: routeBWideLayer, ultraWideLayer: routeBUltraWideLayer)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                pipController?.attachSourceView(self)
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            routeALayer.frame = bounds
            routeBWideLayer.frame = bounds
            routeBUltraWideLayer.frame = bounds
            CATransaction.commit()
        }

        func apply(route: CaptureRoute, rotationAngle: CGFloat, useUltraWide: Bool, isPreviewHidden: Bool) {
            let routeChanged = route != lastRoute
            let angleChanged = rotationAngle != lastAngle
            let lensChanged = useUltraWide != lastUseUltraWide
            let hiddenChanged = isPreviewHidden != lastPreviewHidden
            guard routeChanged || angleChanged || lensChanged || hiddenChanged else { return }
            let hadPriorLens = lastUseUltraWide != nil
            lastRoute = route
            lastAngle = rotationAngle
            lastUseUltraWide = useUltraWide
            lastPreviewHidden = isPreviewHidden

            CATransaction.begin()
            if isPreviewHidden {
                // OLED Viewfinder Blackout: hide ALL preview layers immediately to stop GPU display compositing
                // and EDR/P3 tone-mapping without disturbing any AVCaptureSession connection!
                CATransaction.setDisableActions(true)
                routeBWideLayer.removeAllAnimations()
                routeBUltraWideLayer.removeAllAnimations()
                routeALayer.isHidden = true
                routeBWideLayer.isHidden = true
                routeBUltraWideLayer.isHidden = true
            } else if route == .routeANativeAPI {
                // Route A uses Apple's native virtual Dual-Wide camera on `routeALayer` for ALL focal lengths
                // (0.5x / 1x / 2x / 3x..10x). NEVER unhide stopped Route B preview layers when zooming in Route A —
                // otherwise stale frozen GPU frames from a prior Route B session cover the live viewfinder!
                CATransaction.setDisableActions(true)
                routeBWideLayer.removeAllAnimations()
                routeBUltraWideLayer.removeAllAnimations()
                routeALayer.isHidden = false
                routeBWideLayer.isHidden = true
                routeBUltraWideLayer.isHidden = true
                routeBWideLayer.transform = CATransform3DIdentity
                routeBUltraWideLayer.transform = CATransform3DIdentity
                routeBWideLayer.opacity = 0.0
                routeBUltraWideLayer.opacity = 0.0
            } else if routeChanged || !hadPriorLens || hiddenChanged {
                CATransaction.setDisableActions(true)
                routeBWideLayer.removeAllAnimations()
                routeBUltraWideLayer.removeAllAnimations()
                routeALayer.isHidden = true
                routeBWideLayer.isHidden = useUltraWide
                routeBUltraWideLayer.isHidden = !useUltraWide
                routeBWideLayer.transform = CATransform3DIdentity
                routeBUltraWideLayer.transform = CATransform3DIdentity
                routeBWideLayer.opacity = useUltraWide ? 0.0 : 1.0
                routeBUltraWideLayer.opacity = useUltraWide ? 1.0 : 0.0
            } else if lensChanged {
                // Route B ONLY: true simultaneous dual-lens live optical scale-swap between Ultra-Wide (0.5x) and Wide (1x):
                // both preview layers stay live while scaling seamlessly to match each other's FOV,
                // then hide the inactive 4K preview layer immediately to cut GPU compositing power in half!
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                routeALayer.isHidden = true
                routeBWideLayer.isHidden = false
                routeBUltraWideLayer.isHidden = false
                if useUltraWide {
                    // 1x -> 0.5x: Wide starts at 1.0 -> 0.5, live Ultra-Wide starts at 2.0 -> 1.0
                    routeBWideLayer.transform = CATransform3DIdentity
                    routeBUltraWideLayer.transform = CATransform3DMakeScale(2.0, 2.0, 1.0)
                    routeBWideLayer.opacity = 1.0
                    routeBUltraWideLayer.opacity = 0.0
                } else {
                    // 0.5x -> 1x: Ultra-Wide starts at 1.0 -> 2.0, live Wide starts at 0.5 -> 1.0
                    routeBUltraWideLayer.transform = CATransform3DIdentity
                    routeBWideLayer.transform = CATransform3DMakeScale(0.5, 0.5, 1.0)
                    routeBUltraWideLayer.opacity = 1.0
                    routeBWideLayer.opacity = 0.0
                }
                CATransaction.commit()

                CATransaction.begin()
                CATransaction.setAnimationDuration(0.30)
                CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
                CATransaction.setCompletionBlock { [weak self] in
                    guard let self,
                          self.lastRoute == .routeBCustomMultiCam,
                          self.lastUseUltraWide == useUltraWide,
                          self.lastPreviewHidden != true else { return }
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    self.routeBWideLayer.transform = CATransform3DIdentity
                    self.routeBUltraWideLayer.transform = CATransform3DIdentity
                    self.routeBWideLayer.isHidden = useUltraWide
                    self.routeBUltraWideLayer.isHidden = !useUltraWide
                    CATransaction.commit()
                }
                if useUltraWide {
                    routeBWideLayer.transform = CATransform3DMakeScale(0.5, 0.5, 1.0)
                    routeBUltraWideLayer.transform = CATransform3DIdentity
                    routeBWideLayer.opacity = 0.0
                    routeBUltraWideLayer.opacity = 1.0
                } else {
                    routeBUltraWideLayer.transform = CATransform3DMakeScale(2.0, 2.0, 1.0)
                    routeBWideLayer.transform = CATransform3DIdentity
                    routeBUltraWideLayer.opacity = 0.0
                    routeBWideLayer.opacity = 1.0
                }
                CATransaction.commit()
            }
            CATransaction.commit()

            if routeChanged || angleChanged {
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
}

/// Captures physical iPhone Volume Up / Volume Down, Bluetooth HID shutter remotes, AirPods stem clicks,
/// and Camera Control presses via iOS 17.2+ `AVCaptureEventInteraction` (forwarding `.began`, `.ended`, and
/// `.cancelled` phases so single-click Pause/Resume, double-click in-recording Photo, and 1s Long-Press Save
/// work seamlessly without interfering with touch hit-testing).
private struct HardwareVolumeShutterRepresentable: UIViewRepresentable {
    let onEvent: (HardwareShutterSource, HardwareShutterPhase) -> Void

    final class Coordinator {
        var onEvent: (HardwareShutterSource, HardwareShutterPhase) -> Void
        init(onEvent: @escaping (HardwareShutterSource, HardwareShutterPhase) -> Void) {
            self.onEvent = onEvent
        }
    }

    final class PassthroughVolumeView: UIView {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            nil
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onEvent: onEvent)
    }

    func makeUIView(context: Context) -> PassthroughVolumeView {
        let view = PassthroughVolumeView(frame: .zero)
        view.backgroundColor = .clear
        #if os(iOS)
        if #available(iOS 17.2, *) {
            let coordinator = context.coordinator
            func forward(_ event: AVCaptureEvent, source: HardwareShutterSource) {
                let mappedPhase: HardwareShutterPhase
                switch event.phase {
                case .began: mappedPhase = .began
                case .ended: mappedPhase = .ended
                case .cancelled: mappedPhase = .cancelled
                @unknown default: return
                }
                Task { @MainActor in
                    coordinator.onEvent(source, mappedPhase)
                }
            }
            // Separate primary (Volume Up / BT Primary) & secondary (Volume Down / BT Secondary)
            // so gimbal shutters firing VolumeUp+VolumeDown simultaneously are deduplicated as ONE click!
            let interaction = AVCaptureEventInteraction(
                primary: { event in forward(event, source: .systemPrimary) },
                secondary: { event in forward(event, source: .systemSecondary) }
            )
            view.addInteraction(interaction)
        }
        #endif
        return view
    }

    func updateUIView(_ uiView: PassthroughVolumeView, context: Context) {
        context.coordinator.onEvent = onEvent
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

    var onOpenSheet: (CameraDuoSheet) -> Void = { _ in }

    private enum ProToolsPage {
        case standard
        case cinema
        case tracker
    }

    private struct HUDTooltipInfo: Equatable {
        let icon: String
        let title: String
        let detail: String
    }

    @State private var showProToolsDrawer = false
    @State private var proToolsPage: ProToolsPage = .standard
    @State private var showThermalForecastCard = false
    @State private var activeHUDTooltip: HUDTooltipInfo?
    @State private var tooltipAutoHideTask: Task<Void, Never>?
    @State private var showFocusReticle = false
    @State private var isDraggingEV = false
    @State private var evDragStartBias: Double?
    @State private var lastHapticEV: Double = 0
    @State private var focusAutoHideTask: Task<Void, Never>?
    @State private var viewportSize: CGSize = .zero
    @State private var isPressingPhotoShutter = false
    @State private var didStartHoldRecording = false
    @State private var quickTakeHoldTask: Task<Void, Never>?
    @State private var shutterFlashOpacity: Double = 0
    @State private var presentedCapturedMedia: LatestCapturedMedia?
    @State private var pinchZoomStart: Double?
    @State private var zoomScrubStart: Double?
    @State private var zoomIndicatorDragIndex: CGFloat?
    @State private var lastZoomHapticMark: Double = 1.0
    @State private var modeInteractiveProgress: CGFloat?
    @State private var modeDragStartProgress: CGFloat?
    @State private var lastViewfinderTapAt: TimeInterval = 0
    @State private var lastViewfinderTapLocation: CGPoint = .zero
    @State private var transitionFrostActive = false
    @State private var lockedTapPromptBoost = false
    @State private var lockedTapBoostTask: Task<Void, Never>?
    @State private var aodPhotoShutterPulse = false
    @Namespace private var modePillNamespace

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
            CameraDuoTokens.viewfinderCanvas
                .ignoresSafeArea()

            previewBackdrop

            if viewModel.viewfinderPowerSavePhase == .dimming {
                Color.black
                    .opacity(0.56)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        viewModel.wakeFromViewfinderBlackout()
                    }
                    .overlay(alignment: .center) {
                        VStack(spacing: 8) {
                            Image(systemName: "eye.slash")
                                .font(.title2.weight(.light))
                                .foregroundStyle(Color.white.opacity(0.80))
                            Text(viewModel.t(.pausedViewfinderDimmingHint))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color.white.opacity(0.85))
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(Color.black.opacity(0.45), in: Capsule())
                        }
                        .rotationEffect(hudRotation)
                        .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                        .allowsHitTesting(false)
                    }
                    .transition(.opacity)
            }

            if let remaining = viewModel.activeCountdownSeconds {
                ZStack {
                    Color.black.opacity(0.28)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture {
                            viewModel.cancelShutterCountdown()
                        }
                    Text("\(remaining)")
                        .font(.system(size: 112, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.65), radius: 12)
                        .contentTransition(.numericText())
                        .rotationEffect(hudRotation)
                        .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier("shutterCountdownOverlay")
                .transition(.opacity)
            }

            Color.white
                .opacity(shutterFlashOpacity)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            Group {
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
            .opacity(viewModel.isPreviewLayerHiddenForPowerSaving ? 0 : 1)
            .allowsHitTesting(!viewModel.isPreviewLayerHiddenForPowerSaving)

            if viewModel.isPreviewLayerHiddenForPowerSaving {
                oledViewfinderBlackoutOverlay
                    .transition(.opacity)
                    .zIndex(100)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.75), value: viewModel.viewfinderPowerSavePhase)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .environment(\.colorScheme, .dark)
        .background {
            // Physical Volume Up/Down, Bluetooth HID shutter remotes, AirPods & Camera Control via AVCaptureEventInteraction
            HardwareVolumeShutterRepresentable { source, phase in
                viewModel.handleHardwareShutterEvent(source: source, phase: phase)
            }
            // Hardware keyboard shortcuts for iPad Magic Keyboard & Touch MacBook
            Group {
                Button("") { viewModel.triggerPrimaryShutter() }.keyboardShortcut(.space, modifiers: [])
                Button("") { viewModel.toggleQuickHDR() }.keyboardShortcut("h", modifiers: [])
                Button("") { viewModel.cycleQuickResolution() }.keyboardShortcut("r", modifiers: [])
                Button("") {
                    guard !viewModel.sessionController.phase.isRecordingOrPaused else { return }
                    showProToolsDrawer.toggle()
                }.keyboardShortcut("t", modifiers: [])
                Button("") { viewModel.viewfinderTools.showHorizonLevel.toggle() }.keyboardShortcut("l", modifiers: [])
                Button("") { viewModel.viewfinderTools.showHorizonGrid.toggle() }.keyboardShortcut("g", modifiers: [])
                Button("") { viewModel.toggleFocusLock() }.keyboardShortcut("f", modifiers: [])
                Button("") { viewModel.toggleViewfinderBlackout() }.keyboardShortcut("b", modifiers: [])
                Button("") {
                    if viewModel.isBlackoutScreenLocked {
                        viewModel.unlockDarkScreenAndWake()
                    } else {
                        viewModel.enterLockedDarkScreen()
                    }
                }.keyboardShortcut("k", modifiers: [])
            }
            .opacity(0.001)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onChange(of: viewModel.viewfinderTools.mediaKind) { _, _ in
            viewModel.syncRouteASpatialVideoEnabledState()
        }
        .onChange(of: viewModel.sessionController.phase.isRecordingOrPaused) { _, isActive in
            if isActive {
                showProToolsDrawer = false
                showThermalForecastCard = false
            }
        }
        .onChange(of: viewModel.captureFlashToken) { _, _ in
            guard !reduceMotion, !viewModel.isPreviewLayerHiddenForPowerSaving else { return }
            shutterFlashOpacity = 0.72
            withAnimation(.easeOut(duration: 0.22)) {
                shutterFlashOpacity = 0
            }
        }
        .sheet(item: $presentedCapturedMedia) { media in
            CapturedMediaViewerSheet(media: media) {
                presentedCapturedMedia = nil
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    onOpenSheet(.library)
                }
            }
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
            if args.contains("-ui-track-open") {
                showProToolsDrawer = true
                proToolsPage = .tracker
                viewModel.subjectTracker.isEnabled = true
            } else if args.contains("-ui-cinema-open") {
                showProToolsDrawer = true
                proToolsPage = .cinema
                viewModel.cinemaControls.shutterAngle = .deg180
                viewModel.cinemaControls.setManualISO(400)
                viewModel.cinemaControls.whiteBalancePreset = .daylight5600K
                viewModel.cinemaControls.whiteBalanceKelvin = 5600
                viewModel.cinemaControls.colorSpace = .appleLog
                viewModel.cinemaControls.frameGuide = .scope239
                viewModel.cinemaControls.showCinemaHUD = true
            } else if args.contains("-ui-tools-open") {
                showProToolsDrawer = true
                proToolsPage = .standard
                showFocusReticle = true
                viewModel.viewfinderTools.showZebraOverexposure = true
                viewModel.viewfinderTools.showFocusPeaking = true
                viewModel.viewfinderTools.setExposureBias(-0.3)
                viewModel.focusViewfinder(at: NormalizedPoint(x: 0.5, y: 0.44), lockAEAF: true)
            } else if args.contains("-ui-demo-tour") {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    withAnimation(.easeOut(duration: 0.25)) {
                        viewModel.setZoomFactor(2.0)
                    }
                    try? await Task.sleep(nanoseconds: 900_000_000)
                    withAnimation(.easeOut(duration: 0.25)) {
                        viewModel.setZoomFactor(1.0)
                        showProToolsDrawer = true
                        proToolsPage = .standard
                        showFocusReticle = true
                        viewModel.viewfinderTools.setExposureBias(-0.3)
                        viewModel.focusViewfinder(at: NormalizedPoint(x: 0.5, y: 0.44), lockAEAF: true)
                    }
                    try? await Task.sleep(nanoseconds: 1_800_000_000)
                    withAnimation(.easeOut(duration: 0.25)) {
                        proToolsPage = .cinema
                        showFocusReticle = false
                        viewModel.cinemaControls.shutterAngle = .deg180
                        viewModel.cinemaControls.setManualISO(400)
                        viewModel.cinemaControls.whiteBalancePreset = .daylight5600K
                        viewModel.cinemaControls.colorSpace = .appleLog
                        viewModel.cinemaControls.frameGuide = .scope239
                        viewModel.cinemaControls.showCinemaHUD = true
                    }
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    withAnimation(.easeOut(duration: 0.2)) {
                        showProToolsDrawer = false
                    }
                }
            }
            #endif
        }
    }

    // MARK: - Portrait Layout

    private static let fixedBottomDeckHeight: CGFloat = 148

    private var portraitStudioLayout: some View {
        VStack(spacing: CameraDuoTokens.Spacing.sm) {
            topQuickBar

            Spacer(minLength: CameraDuoTokens.Spacing.sm)

            // Floating status toast (only when non-empty) + Apple Native Camera circular [.5 · 1× · 2 · 3] zoom selector
            if !showProToolsDrawer && !viewModel.isQuickTakeRecording {
                VStack(spacing: 6) {
                    if let status = viewModel.statusMessage, !status.isEmpty {
                        Text(status)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .liquidGlassCapsule(interactive: false)
                            .padding(.horizontal, 8)
                    }
                    floatingZoomSelector
                }
                .transition(.opacity)
            }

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
            VStack(spacing: CameraDuoTokens.Spacing.xs) {
                if viewModel.sessionController.phase.isRecordingOrPaused {
                    recordingTimerLabel
                        .transition(.opacity)
                }
                if let tooltip = activeHUDTooltip {
                    hudTooltipBanner(tooltip)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                }
                if viewModel.cinemaControls.showCinemaHUD {
                    cinemaTelemetryStrip
                        .transition(.opacity)
                }
                if showThermalForecastCard {
                    thermalForecastOverlayCard
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing)))
                }
                if shouldShowMonitoringBadgesRow {
                    monitoringBadgesRow
                }
                if !viewModel.sessionController.warnings.isEmpty || !viewModel.spatialSafetyAlerts.isEmpty {
                    warningStack
                }
            }
            .padding(.top, CameraDuoTokens.minTouchTarget + CameraDuoTokens.Spacing.sm)
        }
        .overlay(alignment: .trailing) {
            if !showProToolsDrawer && !showThermalForecastCard && !viewModel.isQuickTakeRecording {
                edgePreviewBrightnessSlider
                    .padding(.bottom, 48)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, CameraDuoTokens.Spacing.md)
        .padding(.top, CameraDuoTokens.Spacing.sm)
        .padding(.bottom, 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Landscape Layout (Spatialify-Clean Primary Spatial Video Posture)

    private var landscapeStudioLayout: some View {
        LiquidGlassCluster(spacing: CameraDuoTokens.Spacing.md) {
            HStack(spacing: CameraDuoTokens.Spacing.md) {
                // Left minimal floating Liquid Glass telemetry pills (no cluttered preset list!)
                VStack(alignment: .leading, spacing: CameraDuoTokens.Spacing.xs) {
                    HStack(spacing: 6) {
                        quickResolutionButton
                        quickHDRButton
                        quickBlackoutButton
                        if viewModel.sessionController.phase.isRecordingOrPaused {
                            quickLockDarkScreenButton
                        } else {
                            moreMenuButton
                        }
                    }
                    thermalAndRateBadge

                    if shouldShowMonitoringBadgesRow {
                        monitoringBadgesRow
                    }
                    Spacer()
                }
                .frame(maxWidth: 210, alignment: .leading)

                // Center 100% unobstructed optical viewfinder + precision horizon level
                VStack {
                    if let tooltip = activeHUDTooltip {
                        hudTooltipBanner(tooltip)
                            .frame(maxWidth: 360)
                            .transition(.opacity)
                    }
                    if !viewModel.sessionController.warnings.isEmpty || !viewModel.spatialSafetyAlerts.isEmpty {
                        warningStack
                    }
                    Spacer()
                    if !showProToolsDrawer && !viewModel.isQuickTakeRecording {
                        VStack(spacing: 6) {
                            if let status = viewModel.statusMessage, !status.isEmpty {
                                Text(status)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, CameraDuoTokens.Spacing.sm)
                                    .padding(.vertical, CameraDuoTokens.Spacing.xxs)
                                    .liquidGlassCapsule(interactive: false)
                            }
                            floatingZoomSelector
                        }
                    }
                }
                .overlay(alignment: .leading) {
                    if !showProToolsDrawer && !showThermalForecastCard && !viewModel.isQuickTakeRecording {
                        edgePreviewBrightnessSlider
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Right clean Apple Camera / Spatialify shutter rail
                VStack(spacing: CameraDuoTokens.Spacing.sm) {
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
                .padding(.horizontal, CameraDuoTokens.Spacing.sm)
                .padding(.vertical, CameraDuoTokens.Spacing.md)
                .liquidGlassPanel()
            }
            .overlay(alignment: .bottomTrailing) {
                if showProToolsDrawer {
                    proToolsDrawer
                        .frame(maxWidth: 420)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .bottomTrailing)))
                }
            }
            .padding(.horizontal, CameraDuoTokens.Spacing.md)
            .padding(.vertical, CameraDuoTokens.Spacing.xs)
        }
    }

    // MARK: - Foldable iPhone Duo / Fold Unfolded Layout (Hinge-Safe Split Liquid Glass HUD)

    private var foldableDuoLayout: some View {
        let isSessionActive = viewModel.sessionController.phase.isRecordingOrPaused
        return LiquidGlassCluster(spacing: CameraDuoTokens.Spacing.md) {
            VStack(spacing: CameraDuoTokens.Spacing.sm) {
                topQuickBar

                if isSessionActive {
                    recordingTimerLabel
                }
                if viewModel.cinemaControls.showCinemaHUD {
                    cinemaTelemetryStrip
                }
                if showThermalForecastCard {
                    thermalForecastOverlayCard
                        .frame(maxWidth: 420)
                }
                if !viewModel.sessionController.warnings.isEmpty || !viewModel.spatialSafetyAlerts.isEmpty {
                    warningStack
                }

                Spacer()

                // Keep center fold/hinge corridor (>= 56pt) completely unobstructed; split controls left & right
                HStack(alignment: .bottom, spacing: CameraDuoTokens.Spacing.lg) {
                    ZStack(alignment: .bottomLeading) {
                        if showProToolsDrawer {
                            proToolsDrawer
                                .frame(maxWidth: 380)
                        } else {
                            VStack(alignment: .leading, spacing: 10) {
                                floatingZoomSelector
                                if !isSessionActive {
                                    nativeCameraModePill
                                        .frame(maxWidth: 240)
                                }
                            }
                        }
                    }

                    Spacer(minLength: 56)

                    VStack(spacing: 12) {
                        HStack(spacing: 12) {
                            if isSessionActive {
                                pauseResumeButton
                            } else {
                                quickFocusLockButton
                            }
                            shutterButton
                            if isSessionActive {
                                inRecordingSpatialPhotoButton
                            } else {
                                proToolsToggleButton
                            }
                        }
                        if !isSessionActive {
                            HStack(spacing: 18) {
                                cornerPreviewButton
                                quickTimerButton
                            }
                        }
                    }
                    .padding(CameraDuoTokens.Spacing.md)
                    .liquidGlassPanel()
                }
            }
            .padding(CameraDuoTokens.Spacing.md)
        }
    }

    // MARK: - iPad & Touch MacBook Immersive Cinema Studio Layout

    private var tabletAndTouchMacLayout: some View {
        let isSessionActive = viewModel.sessionController.phase.isRecordingOrPaused
        return LiquidGlassCluster(spacing: CameraDuoTokens.Spacing.md) {
            HStack(spacing: CameraDuoTokens.Spacing.md) {
                VStack(alignment: .leading, spacing: CameraDuoTokens.Spacing.sm) {
                    topQuickBar

                    if viewModel.cinemaControls.showCinemaHUD {
                        cinemaTelemetryStrip
                    }
                    if showThermalForecastCard {
                        thermalForecastOverlayCard
                            .frame(maxWidth: 440)
                    }
                    if shouldShowMonitoringBadgesRow {
                        monitoringBadgesRow
                    }
                    if !viewModel.sessionController.warnings.isEmpty || !viewModel.spatialSafetyAlerts.isEmpty {
                        warningStack
                    }

                    Spacer()

                    HStack {
                        Spacer()
                        VStack(spacing: 6) {
                            if let status = viewModel.statusMessage, !status.isEmpty {
                                Text(status)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, CameraDuoTokens.Spacing.sm)
                                    .padding(.vertical, CameraDuoTokens.Spacing.xxs)
                                    .liquidGlassCapsule(interactive: false)
                            }
                            floatingZoomSelector
                        }
                        Spacer()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Floating right Apple Camera + Blackmagic Cinema Command Rail
                VStack(spacing: CameraDuoTokens.Spacing.md) {
                    if !isSessionActive {
                        nativeCameraModePill
                    } else {
                        recordingTimerLabel
                    }

                    Spacer()

                    if isSessionActive {
                        inRecordingSpatialPhotoButton
                    } else {
                        quickFocusLockButton
                    }
                    shutterButton
                    if isSessionActive {
                        pauseResumeButton
                    } else {
                        proToolsToggleButton
                    }

                    Spacer()

                    if !isSessionActive {
                        HStack(spacing: 16) {
                            cornerPreviewButton
                            quickTimerButton
                        }
                        Text("\(viewModel.activeProfile.frameRate) FPS · Space")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 210)
                .padding(CameraDuoTokens.Spacing.md)
                .liquidGlassPanel()
            }
            .overlay(alignment: .bottomTrailing) {
                if showProToolsDrawer {
                    proToolsDrawer
                        .frame(maxWidth: 440)
                }
            }
            .padding(CameraDuoTokens.Spacing.lg)
        }
    }

    /// Computes the exact uncropped 9:16 (or 16:9) live sensor frame inside full screen bounds
    /// so iPhone never crops the sides (matching Apple Camera's 16:9 framing + Watch/Web Remote 1:1).
    private func liveVideoFrameRect(in containerSize: CGSize) -> CGRect {
        guard containerSize.width > 1, containerSize.height > 1 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let normAngle = ((Int(viewModel.previewVideoRotationAngle.rounded()) % 360) + 360) % 360
        let videoAspect: CGFloat = (normAngle == 90 || normAngle == 270) ? (9.0 / 16.0) : (16.0 / 9.0)
        let containerAspect = containerSize.width / containerSize.height
        let drawW: CGFloat
        let drawH: CGFloat
        if videoAspect > containerAspect {
            drawW = containerSize.width
            drawH = containerSize.width / videoAspect
        } else {
            drawH = containerSize.height
            drawW = containerSize.height * videoAspect
        }
        return CGRect(
            x: (containerSize.width - drawW) * 0.5,
            y: (containerSize.height - drawH) * 0.5,
            width: drawW,
            height: drawH
        )
    }

    /// Apple Camera-style "View Outside the Frame" translucent framing mask:
    /// - Video mode: crisp hairline boundary around the exact uncropped 16:9 / 9:16 recording frame.
    /// - Photo mode: translucent dark letterbox mask outside the centered 4:3 / 3:4 photo capture area
    ///   so the photographer still sees outside the frame while knowing the exact photo crop.
    @ViewBuilder
    private func captureFrameMaskOverlay(size: CGSize) -> some View {
        let isPhoto = viewModel.viewfinderTools.mediaKind == .spatialPhoto && !viewModel.sessionController.phase.isRecordingOrPaused
        if isPhoto {
            // Portrait-locked 9:16 video box -> centered 3:4 photo region (width = full, height = width * 4/3)
            let photoHeight = min(size.height, size.width * (4.0 / 3.0))
            let barHeight = max(0, (size.height - photoHeight) * 0.5)
            ZStack {
                VStack(spacing: 0) {
                    Color.black.opacity(0.54).frame(height: barHeight)
                    Rectangle()
                        .fill(Color.clear)
                        .frame(height: photoHeight)
                        .overlay(
                            Rectangle()
                                .stroke(Color.white.opacity(0.32), lineWidth: 0.75)
                        )
                    Color.black.opacity(0.54).frame(height: barHeight)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        } else {
            Rectangle()
                .stroke(
                    viewModel.sessionController.phase.isRecording
                        ? CameraDuoTokens.tallyRed.opacity(0.42)
                        : Color.white.opacity(0.16),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    // MARK: - Interactive Optical Viewfinder

    private var previewBackdrop: some View {
        GeometryReader { fullGeo in
            let videoRect = liveVideoFrameRect(in: fullGeo.size)
            ZStack {
                Color.black

                ZStack {
                    if let fakeImage = viewModel.fakeCameraPreviewImage, viewModel.isFakeCameraActive {
                        fakeCameraViewfinder(image: fakeImage)
                    } else {
                        #if targetEnvironment(simulator)
                        LinearGradient(
                            colors: [Color(white: 0.11), Color(white: 0.03)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        #else
                        CameraSessionPreviewRepresentable(
                            route: viewModel.activeProfile.route,
                            routeAEngine: viewModel.routeAEngine,
                            routeBEngine: viewModel.routeBEngine,
                            pipController: viewModel.pipController,
                            videoRotationAngle: viewModel.previewVideoRotationAngle,
                            useUltraWidePreview: viewModel.viewfinderTools.zoomFactor < 0.99,
                            isPreviewHidden: viewModel.isPreviewLayerHiddenForPowerSaving
                        )
                        #endif
                    }

                    // Seamless 1:1 focal-length transition matching exact uncropped videoRect bounds
                    if let snapshot = viewModel.previewTransitionSnapshot,
                       !viewModel.isPreviewLayerHiddenForPowerSaving {
                        Image(uiImage: snapshot)
                            .resizable()
                            .scaledToFit()
                            .frame(width: videoRect.width, height: videoRect.height)
                            .scaleEffect(transitionFrostActive ? viewModel.previewTransitionScale : 1.0)
                            .clipped()
                            .onAppear {
                                transitionFrostActive = false
                                if !reduceMotion && abs(viewModel.previewTransitionScale - 1.0) > 0.01 {
                                    withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                                        transitionFrostActive = true
                                    }
                                }
                            }
                            .onDisappear {
                                transitionFrostActive = false
                            }
                            .transition(.asymmetric(
                                insertion: .identity,
                                removal: .opacity
                            ))
                            .allowsHitTesting(false)
                    }

                    // Pure black OLED preview dimming scrim driven by the user's Preview Brightness seekbar
                    if !viewModel.isPreviewLayerHiddenForPowerSaving && viewModel.viewfinderPreviewBrightness < 0.99 {
                        Color.black
                            .opacity(max(0.0, min(0.95, 1.0 - viewModel.viewfinderPreviewBrightness)))
                            .allowsHitTesting(false)
                    }

                    if !viewModel.isPreviewLayerHiddenForPowerSaving {
                        captureFrameMaskOverlay(size: videoRect.size)

                        if viewModel.cinemaControls.frameGuide != .off {
                            cinemaFrameGuideOverlay(size: videoRect.size)
                        }

                        if viewModel.viewfinderTools.showHorizonGrid {
                            stereoGridOverlay(size: videoRect.size)
                        }

                        if viewModel.viewfinderTools.showHorizonLevel {
                            horizonLevelOverlay(reading: viewModel.horizonLevel)
                        }

                        if !viewModel.isFakeCameraActive {
                            SubjectTrackingBoxesOverlayView(
                                store: viewModel.trackingOverlayStore,
                                size: videoRect.size,
                                language: viewModel.language,
                                reduceMotion: reduceMotion
                            )
                        }
                    }

                    #if targetEnvironment(simulator)
                    if !viewModel.isFakeCameraActive {
                        VStack(spacing: CameraDuoTokens.Spacing.xs) {
                            Image(systemName: "visionpro")
                                .font(.system(size: reticleIconSize, weight: .light))
                                .foregroundStyle(CameraDuoTokens.accent)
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
                                .foregroundStyle(CameraDuoTokens.accent)
                                .padding(.top, 2)
                        }
                        .padding(.horizontal, CameraDuoTokens.Spacing.lg)
                    }
                    #endif

                    if !viewModel.isPreviewLayerHiddenForPowerSaving && (showFocusReticle || viewModel.viewfinderTools.isAEAFLocked) {
                        focusReticleWithEVScrollbar(in: videoRect.size)
                    }
                }
                .frame(width: videoRect.width, height: videoRect.height)
                .clipped()
                .position(x: videoRect.midX, y: videoRect.midY)
                .animation(
                    viewModel.previewTransitionSnapshot == nil && !reduceMotion
                        ? .easeOut(duration: 0.18)
                        : nil,
                    value: viewModel.previewTransitionSnapshot != nil
                )
            }
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture(coordinateSpace: .local)
                    .onEnded { value in
                        viewModel.registerViewfinderUserInteraction()
                        if showProToolsDrawer || showThermalForecastCard || activeHUDTooltip != nil {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                                showProToolsDrawer = false
                                showThermalForecastCard = false
                                dismissHUDTooltip()
                            }
                        }
                        let nx = min(max((value.location.x - videoRect.minX) / max(1, videoRect.width), 0.0), 1.0)
                        let ny = min(max((value.location.y - videoRect.minY) / max(1, videoRect.height), 0.0), 1.0)
                        let tapPoint = NormalizedPoint(x: nx, y: ny)
                        let resolvedTap: NormalizedPoint = {
                            if viewModel.isFakeCameraActive, let fakeImage = viewModel.fakeCameraPreviewImage {
                                return Self.normalizedPointInFittedImage(
                                    tapLocation: CGPoint(
                                        x: value.location.x - videoRect.minX,
                                        y: value.location.y - videoRect.minY
                                    ),
                                    containerSize: videoRect.size,
                                    imageSize: fakeImage.size
                                )
                            }
                            return tapPoint
                        }()

                        let now = Date().timeIntervalSinceReferenceDate
                        let tapDist = hypot(
                            value.location.x - lastViewfinderTapLocation.x,
                            value.location.y - lastViewfinderTapLocation.y
                        )
                        let isDoubleTap = (now - lastViewfinderTapAt) <= 0.34 && tapDist <= 48

                        // Double-tap ANYWHERE on viewfinder -> instantly enable & lock automatic object tracking!
                        if isDoubleTap {
                            lastViewfinderTapAt = 0
                            focusAutoHideTask?.cancel()
                            showFocusReticle = false
                            viewModel.quickDoubleTapPinTarget(at: resolvedTap)
                            return
                        }

                        lastViewfinderTapAt = now
                        lastViewfinderTapLocation = value.location

                        // Single-tap anywhere -> automatically shuts down ALL tracking/follow & performs pure Tap-to-Focus!
                        viewModel.cancelTrackingForSingleTapFocus()
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        viewModel.focusViewfinder(at: tapPoint, lockAEAF: false)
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
                        if showFocusReticle || viewModel.viewfinderTools.isAEAFLocked {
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
                            return
                        }
                        // Apple Native Camera live-interpolated viewfinder swipe: mode pill glides 1:1 with finger!
                        guard !viewModel.sessionController.phase.isRecordingOrPaused,
                              !showProToolsDrawer,
                              !showThermalForecastCard else { return }
                        let dx = value.translation.width
                        let dy = value.translation.height
                        if modeInteractiveProgress != nil || (abs(dx) > 14 && abs(dx) > abs(dy) * 1.25) {
                            let base: CGFloat = viewModel.viewfinderTools.mediaKind == .spatialVideo ? 0.0 : 1.0
                            let raw = base - (dx / 150.0)
                            modeInteractiveProgress = rubberBandUnitProgress(raw)
                        }
                    }
                    .onEnded { value in
                        if evDragStartBias != nil {
                            evDragStartBias = nil
                            isDraggingEV = false
                            scheduleFocusReticleAutoHide()
                            return
                        }
                        guard !viewModel.sessionController.phase.isRecordingOrPaused,
                              !showProToolsDrawer,
                              !showThermalForecastCard else {
                            modeInteractiveProgress = nil
                            return
                        }
                        let base: CGFloat = viewModel.viewfinderTools.mediaKind == .spatialVideo ? 0.0 : 1.0
                        let projected = base - (value.predictedEndTranslation.width / 150.0)
                        let current = modeInteractiveProgress ?? (base - (value.translation.width / 150.0))
                        let target: CaptureMediaKind = {
                            if viewModel.viewfinderTools.mediaKind == .spatialVideo {
                                // Forgiving threshold: 18% drag (~27pt) or gentle leftward flick commits switch
                                return (current > 0.18 || projected > 0.28) ? .spatialPhoto : .spatialVideo
                            } else {
                                return (current < 0.82 || projected < 0.72) ? .spatialVideo : .spatialPhoto
                            }
                        }()
                        if viewModel.viewfinderTools.mediaKind != target {
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                        withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.84)) {
                            viewModel.viewfinderTools.mediaKind = target
                            modeInteractiveProgress = nil
                        }
                    }
            )
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { scale in
                        guard viewModel.supportsManualZoom else { return }
                        if pinchZoomStart == nil {
                            pinchZoomStart = viewModel.viewfinderTools.zoomFactor
                            lastZoomHapticMark = viewModel.viewfinderTools.zoomFactor
                        }
                        guard let start = pinchZoomStart else { return }
                        let nextZoom = start * Double(scale)
                        viewModel.setZoomFactor(nextZoom, animated: false)
                        let current = viewModel.viewfinderTools.zoomFactor
                        for mark in [0.5, 1.0, 2.0, 3.0, 5.0, 10.0] {
                            if abs(current - mark) < 0.05 && abs(lastZoomHapticMark - mark) >= 0.05 {
                                UISelectionFeedbackGenerator().selectionChanged()
                                lastZoomHapticMark = mark
                                break
                            }
                        }
                    }
                    .onEnded { _ in
                        pinchZoomStart = nil
                    }
            )
            .onAppear {
                viewportSize = videoRect.size
                viewModel.updateViewportSize(videoRect.size)
            }
            .onChange(of: fullGeo.size) { _, newFullSize in
                let nextVideoRect = liveVideoFrameRect(in: newFullSize)
                viewportSize = nextVideoRect.size
                viewModel.updateViewportSize(nextVideoRect.size)
            }
        }
        .ignoresSafeArea()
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

    private func localizedTooltip(
        icon: String,
        zhTitle: String,
        zhDetail: String,
        enTitle: String,
        enDetail: String
    ) -> HUDTooltipInfo {
        if viewModel.language.resolved == .en {
            return HUDTooltipInfo(icon: icon, title: enTitle, detail: enDetail)
        }
        return HUDTooltipInfo(icon: icon, title: zhTitle, detail: zhDetail)
    }

    private func showHUDTooltip(_ info: HUDTooltipInfo) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        tooltipAutoHideTask?.cancel()
        if reduceMotion {
            activeHUDTooltip = info
        } else {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                activeHUDTooltip = info
            }
        }
        tooltipAutoHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            dismissHUDTooltip()
        }
    }

    private func dismissHUDTooltip() {
        tooltipAutoHideTask?.cancel()
        tooltipAutoHideTask = nil
        if reduceMotion {
            activeHUDTooltip = nil
        } else {
            withAnimation(.easeOut(duration: 0.18)) {
                activeHUDTooltip = nil
            }
        }
    }

    private func hudTooltipBanner(_ info: HUDTooltipInfo) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: info.icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(CameraDuoTokens.accent)
                .frame(width: 24, height: 24)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(info.title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                Text(info.detail)
                    .font(.caption2)
                    .foregroundStyle(Color.white.opacity(0.84))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.55))
                .padding(.top, 3)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: 340, alignment: .leading)
        .liquidGlassPanel(
            cornerRadius: CameraDuoTokens.Radius.control,
            tint: Color.black.opacity(0.45),
            interactive: false
        )
        .contentShape(RoundedRectangle(cornerRadius: CameraDuoTokens.Radius.control, style: .continuous))
        .onTapGesture {
            dismissHUDTooltip()
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("hudTooltipBanner")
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

    /// Hairline Blackmagic Camera-style aspect ratio frame guide (`2.39:1`, `1.85:1`, `16:9`, `4:3`, `1:1`).
    /// Invisible by default so the outermost Apple Native Camera viewfinder stays 100% pure.
    private func cinemaFrameGuideOverlay(size: CGSize) -> some View {
        let guide = viewModel.cinemaControls.frameGuide
        let ratio = guide.aspectRatio ?? 1.0
        let isHorizontal = viewModel.sessionController.orientation.isHorizontalStereoAligned
        // On a portrait-locked iPhone window held horizontally, the cinema aspect ratio is rotated 90°
        let effectiveRatio = isHorizontal ? (1.0 / ratio) : ratio
        let maxW = size.width * 0.94
        let maxH = size.height * 0.68
        let rectW: CGFloat
        let rectH: CGFloat
        if maxW / maxH > effectiveRatio {
            rectH = maxH
            rectW = maxH * effectiveRatio
        } else {
            rectW = maxW
            rectH = maxW / effectiveRatio
        }
        return ZStack {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .stroke(Color.white.opacity(0.65), lineWidth: 1.0)
                .frame(width: rectW, height: rectH)
            Text(guide.label)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.72))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.black.opacity(0.45), in: Capsule())
                .rotationEffect(hudRotation)
                .offset(y: -rectH / 2 + 16)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Optional Blackmagic Camera compact cinema telemetry strip (`FPS · SHUTTER · ISO · WB · COLOR · dB`).
    /// Strictly OFF by default so the outermost native Apple Camera UX stays uncluttered.
    private var cinemaTelemetryStrip: some View {
        let c = viewModel.cinemaControls
        let fps = viewModel.activeProfile.frameRate
        let audioLevel = CinemaProControlsState.normalizedAudioLevel(decibels: viewModel.liveAudioLevelDB)
        return HStack(spacing: 8) {
            Text("\(fps)P")
            Text(c.shutterAngle.formattedShutterSpeed(forFrameRate: fps))
                .foregroundStyle(c.isManualExposure ? Color.yellow : Color.white)
            Text(c.formattedISO)
                .foregroundStyle(c.isManualExposure ? Color.yellow : Color.white.opacity(0.85))
            Text(c.formattedWB)
                .foregroundStyle(c.isManualWhiteBalance ? Color.yellow : Color.white.opacity(0.85))
            Text(c.colorSpace.shortLabel)
                .foregroundStyle(c.colorSpace == .appleLog ? CameraDuoTokens.accent : Color.white.opacity(0.85))
            // Compact live stereo peak audio bar
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18)).frame(width: 34, height: 5)
                Capsule()
                    .fill(audioLevel > 0.85 ? Color.orange : (audioLevel > 0.65 ? Color.yellow : Color.green))
                    .frame(width: max(3, 34 * CGFloat(audioLevel)), height: 5)
            }
        }
        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .liquidGlassCapsule(interactive: false)
        .allowsHitTesting(false)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cinemaTelemetryStrip")
    }

    private func subjectTrackingColor(for category: TrackableSubjectCategory) -> Color {
        switch category {
        case .face: return CameraDuoTokens.accent
        case .animal: return .green
        case .vehicle: return .orange
        case .ball: return .yellow
        }
    }

    @ViewBuilder
    private func fakeCameraViewfinder(image: UIImage) -> some View {
        let visualScale = max(0.85, min(2.2, CGFloat(viewModel.viewfinderTools.zoomFactor)))
        Color.black.ignoresSafeArea()
        Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .accessibilityIdentifier("fakeCameraLivePreview")
            .overlay {
                GeometryReader { imgGeo in
                    SubjectTrackingBoxesOverlayView(
                        store: viewModel.trackingOverlayStore,
                        size: imgGeo.size,
                        language: viewModel.language,
                        reduceMotion: reduceMotion
                    )
                }
            }
            .scaleEffect(visualScale)
            .animation(reduceMotion ? nil : .interactiveSpring(response: 0.28, dampingFraction: 0.86), value: viewModel.viewfinderTools.zoomFactor)
    }

    private static func normalizedPointInFittedImage(
        tapLocation: CGPoint,
        containerSize: CGSize,
        imageSize: CGSize
    ) -> NormalizedPoint {
        guard containerSize.width > 0, containerSize.height > 0,
              imageSize.width > 0, imageSize.height > 0 else {
            return NormalizedPoint(
                x: Double(tapLocation.x / max(1, containerSize.width)),
                y: Double(tapLocation.y / max(1, containerSize.height))
            )
        }
        let imgAspect = imageSize.width / imageSize.height
        let viewAspect = containerSize.width / containerSize.height
        let fittedW: CGFloat
        let fittedH: CGFloat
        if imgAspect > viewAspect {
            fittedW = containerSize.width
            fittedH = containerSize.width / imgAspect
        } else {
            fittedH = containerSize.height
            fittedW = containerSize.height * imgAspect
        }
        let originX = (containerSize.width - fittedW) / 2.0
        let originY = (containerSize.height - fittedH) / 2.0
        let nx = Double((tapLocation.x - originX) / max(1, fittedW))
        let ny = Double((tapLocation.y - originY) / max(1, fittedH))
        return NormalizedPoint(x: min(max(nx, 0.0), 1.0), y: min(max(ny, 0.0), 1.0))
    }

    private var localizedTrackingFollowLabel: String {
        switch viewModel.language.resolved {
        case .en: return "Tracking"
        case .ja: return "追尾中"
        case .ko: return "추적 중"
        default: return "跟隨中"
        }
    }

    /// Real-time Apple Vision / FakeCamera subject tracking & moving tap-to-follow selection window.
    /// Locked / user-pinned active target glides continuously with the moving object using Camera Duo's
    /// optical-teal accent + precision focus-reticle corner ticks (zero drop shadow per DESIGN.md).
    private func subjectTrackingBoxesOverlay(size: CGSize) -> some View {
        let activeTarget = viewModel.subjectTracker.activeTarget
        let activeID = activeTarget?.id
        let isUserPinned = viewModel.subjectTracker.isUserPinned
        var displayedSubjects = viewModel.subjectTracker.detectedSubjects
        if let activeTarget, !displayedSubjects.contains(where: { $0.id == activeTarget.id }) {
            displayedSubjects.append(activeTarget)
        }
        // Tight 50ms linear interpolation matches 30Hz Vision tracking with zero spring lag or rubber-banding
        let trackingAnim: Animation? = reduceMotion ? nil : .linear(duration: 0.05)

        return ZStack(alignment: .topLeading) {
            ForEach(displayedSubjects) { subject in
                let isLocked = subject.id == activeID
                let isPinnedActive = isLocked && isUserPinned
                let isHintCandidate = !isUserPinned
                let isHiddenByPin = isUserPinned && !isLocked
                let color: Color = {
                    if isPinnedActive { return CameraDuoTokens.accent }
                    if subject.regionKind == .salientObject { return .white.opacity(0.85) }
                    return isLocked ? CameraDuoTokens.accent : subjectTrackingColor(for: subject.category)
                }()
                let boxW = max(48, CGFloat(subject.boundingBox.width) * size.width)
                let boxH = max(48, CGFloat(subject.boundingBox.height) * size.height)
                let centerX = CGFloat(subject.boundingBox.center.x) * size.width
                let centerY = CGFloat(subject.boundingBox.center.y) * size.height
                let regionTitle = subject.regionKind.localizedName(for: viewModel.language)
                let pillTitle: String = {
                    if isPinnedActive {
                        return "\(localizedTrackingFollowLabel) · \(regionTitle)"
                    }
                    return regionTitle
                }()
                let boxAccessibilityID: String = {
                    if isPinnedActive {
                        return "pinnedTrackingReticle"
                    }
                    switch subject.regionKind {
                    case .humanFace: return "trackedSubjectBox_face"
                    case .humanBody: return "trackedSubjectBox_human_body"
                    case .animalFace: return "trackedSubjectBox_animal_face"
                    case .animalBody: return "trackedSubjectBox_animal"
                    case .vehicle: return "trackedSubjectBox_vehicle"
                    case .ball: return "trackedSubjectBox_ball"
                    case .salientObject: return "trackedSubjectBox_object"
                    case .customPoint: return "trackedSubjectBox_target"
                    }
                }()

                ZStack(alignment: .top) {
                    // Selection / tracking reticle frame (subtle dashed hint before tap -> bold solid teal once locked!)
                    ZStack {
                        if isHintCandidate {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(
                                    color.opacity(0.78),
                                    style: StrokeStyle(lineWidth: 1.4, lineCap: .round, dash: [6, 4])
                                )
                                .frame(width: boxW, height: boxH)
                        } else {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(color, lineWidth: 2.5)
                                .frame(width: boxW, height: boxH)
                        }

                        if isPinnedActive {
                            // Precision camera focus-tracking edge ticks + center optical pip
                            VStack {
                                Rectangle().fill(color).frame(width: 2, height: 6)
                                Spacer()
                                Rectangle().fill(color).frame(width: 2, height: 6)
                            }
                            .frame(height: boxH)
                            HStack {
                                Rectangle().fill(color).frame(width: 6, height: 2)
                                Spacer()
                                Rectangle().fill(color).frame(width: 6, height: 2)
                            }
                            .frame(width: boxW)
                            Circle()
                                .fill(color.opacity(0.9))
                                .frame(width: 4, height: 4)
                        }
                    }
                    .allowsHitTesting(false)

                    // Clean floating label on the tracked reticle (non-interactive so taps cleanly re-pin;
                    // fixed one-tap unlock/stop controls live in the stationary top HUD bar!)
                    HStack(spacing: 4) {
                        Image(systemName: isPinnedActive ? subject.regionKind.systemImage : "plus.viewfinder")
                            .font(.caption2.weight(.bold))
                        Text(pillTitle)
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .lineLimit(1)
                    }
                    .foregroundStyle(isPinnedActive ? Color.black : Color.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        isPinnedActive ? CameraDuoTokens.accent : Color.black.opacity(0.55),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .stroke(isPinnedActive ? Color.clear : color.opacity(0.6), lineWidth: 0.75)
                    )
                    .offset(y: -30)
                    .allowsHitTesting(false)
                }
                .frame(width: boxW, height: boxH)
                .position(x: centerX, y: centerY)
                .opacity(isHiddenByPin ? 0.0 : 1.0)
                .animation(trackingAnim, value: subject.boundingBox)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isHiddenByPin)
                .accessibilityElement(children: isPinnedActive ? .contain : .ignore)
                .accessibilityIdentifier(boxAccessibilityID)
                .accessibilityLabel(isPinnedActive ? "Pinned follow target: \(regionTitle)" : "Tap to follow \(regionTitle)")
                .accessibilityValue(subject.regionKind.rawValue)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("subjectTrackingOverlay")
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

    // MARK: - Top Apple iOS 26 Native Camera Quick Bar (1:1 Circular Rotating Controls — Zero Clipping at ±90°)

    private var topQuickBar: some View {
        let isPhotoMode = viewModel.viewfinderTools.mediaKind == .spatialPhoto && !viewModel.isQuickTakeRecording
        return LiquidGlassCluster(spacing: 4) {
            HStack(spacing: 4) {
                quickFlashButton
                if isPhotoMode {
                    let isSpatial3D = viewModel.sessionController.isCapturingSpatial3D && viewModel.viewfinderTools.zoomFactor >= 0.99
                    VStack(spacing: 0) {
                        Text("12M")
                            .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                        Text(isSpatial3D ? "3D" : "2D")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                    }
                    .foregroundStyle(isSpatial3D ? Color.yellow : Color.white)
                    .rotationEffect(hudRotation)
                    .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                    .frame(width: CameraDuoTokens.minTouchTarget, height: CameraDuoTokens.minTouchTarget)
                    .fixedSize()
                    .liquidGlassCircle(tint: isSpatial3D ? Color.yellow.opacity(0.25) : nil, interactive: false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(isSpatial3D ? "12 megapixel Spatial Photo HEIC" : "12 megapixel 2D Photo HEIC")
                } else {
                    quickResolutionButton
                    quickHDRButton
                }
                Spacer(minLength: 2)
                if viewModel.isBackgroundPiPEnabled && viewModel.isBackgroundPiPSupported {
                    quickPiPButton
                }
                quickBlackoutButton
                thermalAndRateBadge
                if viewModel.sessionController.phase.isRecordingOrPaused {
                    quickLockDarkScreenButton
                } else {
                    moreMenuButton
                }
            }
            .frame(height: CameraDuoTokens.minTouchTarget)
            .background {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { }
            }
        }
    }

    /// Single compact Liquid Glass overflow menu (`⋯`) replacing the permanent bottom TabBar:
    /// opens low-frequency surfaces (Spatial Library, AI Copilot, Optics & MCP Settings) as native sheets
    /// so the viewfinder stays 100% full-screen and unobstructed.
    private var moreMenuButton: some View {
        Menu {
            Button {
                onOpenSheet(.library)
            } label: {
                let count = viewModel.recordedClips.count
                let label = count > 0
                    ? "\(viewModel.t(.tabLibrary)) (\(count))"
                    : viewModel.t(.tabLibrary)
                Label(label, systemImage: "film.stack")
            }

            Button {
                onOpenSheet(.chat)
            } label: {
                Label(viewModel.t(.tabAIChat), systemImage: "sparkles")
            }

            Button {
                viewModel.enterLockedDarkScreen()
            } label: {
                Label(viewModel.t(.lockDarkScreenButtonLabel), systemImage: "lock.fill")
            }

            if viewModel.isBackgroundPiPSupported {
                Button {
                    viewModel.isBackgroundPiPEnabled.toggle()
                } label: {
                    Label(
                        viewModel.isBackgroundPiPEnabled ? "關閉背景畫中畫 PiP" : "開啟背景畫中畫 PiP",
                        systemImage: viewModel.isBackgroundPiPEnabled ? "pip.fill" : "pip"
                    )
                }

                if viewModel.isBackgroundPiPEnabled {
                    Button {
                        viewModel.togglePictureInPicture()
                    } label: {
                        Label(
                            viewModel.isPictureInPictureActive ? "結束畫中畫" : "立即進入畫中畫 PiP",
                            systemImage: viewModel.isPictureInPictureActive ? "pip.exit" : "pip.enter"
                        )
                    }
                }
            }

            Divider()

            Button {
                onOpenSheet(.optics)
            } label: {
                Label(viewModel.t(.tabOptics), systemImage: "slider.horizontal.3")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.88))
                .rotationEffect(hudRotation)
                .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                .frame(width: CameraDuoTokens.minTouchTarget, height: CameraDuoTokens.minTouchTarget)
                .fixedSize()
                .liquidGlassCircle(interactive: true)
        }
        .accessibilityIdentifier("cameraStudioMoreMenuButton")
        .accessibilityLabel("Library, AI Copilot, and Settings")
    }

    /// Sleek, ultra-slim vertical edge Preview Brightness slider (`0% AOD ↔ 100%`) tucked along the
    /// viewfinder edge (like iOS Control Center / cinema monitor brightness) so the center framing &
    /// zoom wheel remain 100% unobstructed. Generous `44pt` hit width with direct 1:1 vertical drag!
    private var edgePreviewBrightnessSlider: some View {
        let brightness = viewModel.viewfinderPreviewBrightness
        let isLocked = viewModel.isPreviewBrightnessLocked
        let pct = Int((brightness * 100.0).rounded())
        let trackHeight: CGFloat = 148
        let barWidth: CGFloat = 26

        return VStack(spacing: 5) {
            if isLocked {
                // Tappable Lock Seek Indicator: clearly marks manual brightness lock (auto-dim paused);
                // 1 tap unlocks and returns smoothly to Auto brightness mode!
                HUDTooltipButton(
                    action: {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                            viewModel.unlockPreviewBrightnessToAuto()
                        }
                    },
                    onLongPress: {
                        showHUDTooltip(localizedTooltip(
                            icon: "lock.fill",
                            zhTitle: "已鎖定觀景窗亮度（\(pct)%）",
                            zhDetail: "手動滑動亮度後鎖定在目前進度並暫停自動漸暗；輕觸鎖頭僅解除鎖定（維持目前亮度並恢復自動模式）。",
                            enTitle: "Preview Brightness Locked (\(pct)%)",
                            enDetail: "Locked at the current brightness level with auto-dim paused. Tap the lock to unlock while keeping this brightness level."
                        ))
                    }
                ) {
                    VStack(spacing: 1.5) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10.5, weight: .bold))
                        Text("\(pct)%")
                            .font(.system(size: 8.5, weight: .bold, design: .rounded).monospacedDigit())
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(CameraDuoTokens.accent, in: Capsule())
                    .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
                    .rotationEffect(hudRotation)
                    .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                    .frame(minWidth: CameraDuoTokens.minTouchTarget, minHeight: 36)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("hudPreviewBrightnessLockIndicator")
                .accessibilityLabel(viewModel.t(.previewBrightnessLockedHint))
                .transition(.scale(scale: 0.85).combined(with: .opacity))
            } else if brightness < 0.99 {
                Text(brightness <= 0.02 ? "AOD" : "\(pct)%")
                    .font(.system(size: 9.5, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(CameraDuoTokens.accent)
                    .lineLimit(1)
                    .fixedSize()
                    .rotationEffect(hudRotation)
                    .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .allowsHitTesting(false)
            }

            ZStack(alignment: .bottom) {
                // Dark translucent OLED track
                Capsule()
                    .fill(Color.black.opacity(0.42))
                    .overlay(
                        Capsule()
                            .stroke(
                                isLocked ? CameraDuoTokens.accent.opacity(0.65) : Color.white.opacity(0.20),
                                lineWidth: isLocked ? 1.1 : 0.75
                            )
                    )

                // Continuous bottom-to-top fill
                Capsule()
                    .fill((isLocked || brightness < 0.99) ? CameraDuoTokens.accent.opacity(0.75) : Color.white.opacity(0.32))
                    .frame(height: max(barWidth, trackHeight * CGFloat(brightness)))
                    .clipShape(Capsule())

                // Subtle top (100% Sun / Lock) & bottom (0% AOD Eye-Slash) icons
                VStack {
                    Image(systemName: isLocked ? "lock.fill" : "sun.max.fill")
                        .font(.system(size: isLocked ? 9.5 : 10.5, weight: .bold))
                        .foregroundStyle(
                            isLocked
                                ? (brightness >= 0.85 ? Color.black.opacity(0.85) : CameraDuoTokens.accent)
                                : (brightness >= 0.99 ? Color.white.opacity(0.90) : Color.white.opacity(0.55))
                        )
                        .rotationEffect(hudRotation)
                        .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                        .padding(.top, 8)
                    Spacer()
                    Image(systemName: brightness <= 0.02 ? "eye.slash.fill" : "eye.slash")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(brightness <= 0.02 ? Color.black : Color.white.opacity(0.70))
                        .rotationEffect(hudRotation)
                        .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                        .padding(.bottom, 8)
                }
                .allowsHitTesting(false)
            }
            .frame(width: barWidth, height: trackHeight)
            .clipShape(Capsule())
            .frame(width: CameraDuoTokens.minTouchTarget, height: trackHeight)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        let normalized = 1.0 - Double(value.location.y / trackHeight)
                        let clamped = min(max(normalized, 0.0), 1.0)
                        // Snap cleanly to 0% (AOD) at bottom 8% and 100% at top 6%
                        if clamped <= 0.08 {
                            viewModel.setViewfinderPreviewBrightness(0.0)
                        } else if clamped >= 0.94 {
                            viewModel.setViewfinderPreviewBrightness(1.0)
                        } else {
                            viewModel.setViewfinderPreviewBrightness(clamped)
                        }
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("hudPreviewBrightnessSeekbar")
            .accessibilityLabel(viewModel.t(.previewBrightnessLabel))
            .accessibilityValue(brightness <= 0.02 ? "Always-On 0%" : "\(pct)%")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    viewModel.setViewfinderPreviewBrightness(min(1.0, brightness + 0.15))
                case .decrement:
                    viewModel.setViewfinderPreviewBrightness(max(0.0, brightness - 0.15))
                @unknown default:
                    break
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("hudPreviewBrightnessPill")
    }

    /// 1-tap Picture-in-Picture (PiP) button (`pip.enter`): floats the live camera viewfinder so you can
    /// browse Safari or reply to messages while Camera Duo continues filming in the background.
    private var quickPiPButton: some View {
        HUDTooltipButton(
            action: {
                viewModel.togglePictureInPicture()
            },
            onLongPress: {
                showHUDTooltip(localizedTooltip(
                    icon: "pip.enter",
                    zhTitle: "背景畫中畫（PiP）",
                    zhDetail: "將觀景窗縮成浮動小窗，邊錄影邊看網頁或回訊息（滑回桌面也會自動進入 PiP；可搭配 Apple Watch 或音量鍵拍照／停錄）。",
                    enTitle: "Background Camera PiP",
                    enDetail: "Floats the live viewfinder in Picture-in-Picture so you can browse or message while recording continues."
                ))
            }
        ) {
            Image(systemName: viewModel.isPictureInPictureActive ? "pip.exit" : "pip.enter")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(viewModel.isPictureInPictureActive ? CameraDuoTokens.accent : Color.white.opacity(0.84))
                .rotationEffect(hudRotation)
                .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                .frame(width: CameraDuoTokens.minTouchTarget, height: CameraDuoTokens.minTouchTarget)
                .liquidGlassCircle(tint: viewModel.isPictureInPictureActive ? CameraDuoTokens.accent.opacity(0.24) : nil)
        }
        .accessibilityIdentifier("quickPiPButton")
        .accessibilityLabel("Picture in Picture")
    }

    /// 1-tap OLED Viewfinder Blackout toggle (`eye.slash`): hides preview layers & dims OLED to pure black
    /// while keeping recording, Cinematic focus/metering, and DockKit gimbal follow 100% live.
    private var quickBlackoutButton: some View {
        HUDTooltipButton(
            action: {
                viewModel.toggleViewfinderBlackout()
            },
            onLongPress: {
                showHUDTooltip(localizedTooltip(
                    icon: "eye.slash.fill",
                    zhTitle: "OLED 黑屏省電（Always-On）",
                    zhDetail: "關閉觀景窗畫面以大幅省電降溫；錄影、電影級追焦與雲台跟隨仍持續運作。點擊黑屏或輕敲機背／側面兩下即可喚醒。",
                    enTitle: "OLED Always-On Blackout",
                    enDetail: "Turns off live preview to save OLED power and heat while recording, tracking, and DockKit continue. Tap screen or double-knock to wake."
                ))
            }
        ) {
            Image(systemName: viewModel.isViewfinderBlackoutEnabled ? "eye.slash.fill" : "eye.slash")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(viewModel.isViewfinderBlackoutEnabled ? CameraDuoTokens.accent : Color.white.opacity(0.76))
                .rotationEffect(hudRotation)
                .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                .frame(width: CameraDuoTokens.minTouchTarget, height: CameraDuoTokens.minTouchTarget)
                .liquidGlassCircle(tint: viewModel.isViewfinderBlackoutEnabled ? CameraDuoTokens.accent.opacity(0.24) : nil)
        }
        .accessibilityIdentifier("blackoutPreviewToggle")
        .accessibilityLabel(viewModel.t(.blackoutPreviewButtonLabel))
    }

    /// 1-tap Locked Dark-Screen Mode button (`lock.fill`): enters pure OLED blackout with ALL single-tap
    /// buttons, double-knock, blow-wake, and phone-body volume buttons disabled until the user completes
    /// the horizontal Slide-to-Unlock gesture (prevents accidental wake or stop during recording).
    private var quickLockDarkScreenButton: some View {
        HUDTooltipButton(
            action: {
                viewModel.enterLockedDarkScreen()
            },
            onLongPress: {
                showHUDTooltip(localizedTooltip(
                    icon: "lock.fill",
                    zhTitle: "鎖定暗屏模式（滑動解鎖）",
                    zhDetail: "立即進入純黑 OLED 並鎖定所有單擊按鍵與音量鍵，僅能透過下方滑桿向右滑動解鎖，徹底避免誤觸或誤解鎖。",
                    enTitle: "Locked Dark-Screen Mode",
                    enDetail: "Blacks out OLED and locks all single-tap controls and volume buttons. Only the horizontal Slide-to-Unlock track can unlock."
                ))
            }
        ) {
            Image(systemName: "lock.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.84))
                .rotationEffect(hudRotation)
                .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                .frame(width: CameraDuoTokens.minTouchTarget, height: CameraDuoTokens.minTouchTarget)
                .liquidGlassCircle(interactive: true)
        }
        .accessibilityIdentifier("quickLockDarkScreenButton")
        .accessibilityLabel(viewModel.t(.lockDarkScreenButtonLabel))
    }

    private func triggerLockedDarkScreenTapReminder() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        lockedTapBoostTask?.cancel()
        withAnimation(.easeOut(duration: 0.18)) {
            lockedTapPromptBoost = true
        }
        lockedTapBoostTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.65)) {
                lockedTapPromptBoost = false
            }
        }
    }

    /// Apple Always-On Display (AOD / LTPO 1Hz) pure OLED black overlay (`0 mW` pixel emission)
    /// rendered above all HUD chrome after a smooth `.awake -> .dimming -> .alwaysOn` fade.
    /// - Keeps **1:1 identical button layout & screen coordinates** as `portraitStudioLayout` / `landscapeStudioLayout`
    ///   (`fixedBottomDeckHeight = 160`, Row 1 `76pt` Left/Center/Right, Row 2 `52pt`), morphing primary buttons
    ///   IN-PLACE into ultra-thin low-luma AOD hairline strokes (0 pt jump, zero muscle-memory break!).
    /// - 98%+ pixels pure `#000000`, zero 60/120Hz animations, 1Hz integer-second updates so LTPO ProMotion
    ///   drops cleanly to minimum foreground refresh rate. Tapping empty black area wakes in 0 ms.
    private var oledViewfinderBlackoutOverlay: some View {
        let isRecording = viewModel.sessionController.phase.isRecording
        let isPaused = viewModel.sessionController.phase.isPaused
        let isActiveSession = isRecording || isPaused
        let isPhotoMode = viewModel.viewfinderTools.mediaKind == .spatialPhoto && !isActiveSession
        let isLocked = viewModel.isBlackoutScreenLocked
        let shiftPhase = Int(viewModel.elapsedDisplay / 30.0) % 4
        let driftX: CGFloat = (shiftPhase == 1 ? 6 : (shiftPhase == 3 ? -6 : 0))
        let driftY: CGFloat = (shiftPhase == 2 ? 5 : (shiftPhase == 0 ? 0 : -5))
        let hintKey: L10nKey = isLocked
            ? .tapLockedScreenFeedback
            : (viewModel.pausedViewfinderSleep == .asleep
                ? .pausedViewfinderSleepingHint
                : (viewModel.isScreenDimmedForCooling ? .coolingDimTapToWake : .blackoutPreviewActiveHint))
        let isSpatial3D = viewModel.sessionController.isCapturingSpatial3D
        let modeLine: String = {
            if isPhotoMode {
                let photoTitle = isSpatial3D ? viewModel.t(.modeSpatialPhoto) : viewModel.t(.modeStandardPhoto)
                return "\(photoTitle) · \(viewModel.viewfinderTools.formattedZoom)"
            }
            let videoTitle = isSpatial3D ? viewModel.t(.modeSpatialVideo) : viewModel.t(.modeStandardVideo)
            return "\(videoTitle) · \(viewModel.activeProfile.dimensions.label) \(viewModel.activeProfile.frameRate)\(viewModel.activeProfile.hdrMode.isHDR ? " HDR" : "")"
        }()

        let aodTimerHero = VStack(spacing: 8) {
            if isLocked {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 12, weight: .semibold))
                    Text(viewModel.t(.darkScreenLockedTitle))
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(Color.white.opacity(lockedTapPromptBoost ? 0.78 : 0.36))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .overlay(
                    Capsule()
                        .stroke(Color.white.opacity(lockedTapPromptBoost ? 0.42 : 0.18), lineWidth: 1)
                )
                .accessibilityIdentifier("darkScreenLockedBadge")
            }

            if isActiveSession {
                HStack(spacing: 10) {
                    if isPaused {
                        Image(systemName: "pause.fill")
                            .font(.system(size: 16, weight: .light))
                            .foregroundStyle(Color.yellow.opacity(0.54))
                            .accessibilityHidden(true)
                    } else {
                        Circle()
                            .fill(CameraDuoTokens.tallyRed.opacity(0.68))
                            .frame(width: 10, height: 10)
                            .accessibilityHidden(true)
                    }
                    Text(formatTime(viewModel.elapsedDisplay))
                        .font(.system(size: 52, weight: .ultraLight, design: .rounded).monospacedDigit())
                        .foregroundStyle(Color.white.opacity(isPaused ? 0.38 : 0.50))
                        .lineLimit(1)
                        .fixedSize()
                }
                .accessibilityIdentifier("blackoutRecordingTimer")
            } else if !isLocked {
                Image(systemName: "eye.slash")
                    .font(.system(size: 32, weight: .ultraLight))
                    .foregroundStyle(Color.white.opacity(0.32))
                    .accessibilityHidden(true)
            }

            HStack(spacing: 8) {
                Text(modeLine)
                    .font(.caption.monospacedDigit().weight(.light))
                    .foregroundStyle(Color.white.opacity(0.28))
                if viewModel.subjectTracker.isUserPinned || viewModel.subjectTracker.activeTarget != nil {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(CameraDuoTokens.accent.opacity(0.55))
                            .frame(width: 5, height: 5)
                        Text("AF/AE")
                            .font(.caption2.monospacedDigit().weight(.light))
                            .foregroundStyle(CameraDuoTokens.accent.opacity(0.48))
                    }
                }
            }

            // Place wake/lock hint inside the SAME rotated stack as the timer & mode line so ±90° Landscape
            // rotates them together as one rigid group (preventing vertical hint text from slicing across timer digits!).
            Text(viewModel.t(hintKey))
                .font(.caption2.weight(.light))
                .foregroundStyle(Color.white.opacity(isLocked && lockedTapPromptBoost ? 0.62 : 0.26))
                .lineLimit(1)
                .truncationMode(.tail)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.top, 6)
                .accessibilityIdentifier("blackoutWakeHint")
        }
        .offset(x: driftX, y: driftY)
        .rotationEffect(hudRotation)
        .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
        .allowsHitTesting(false)

        let normalizedMod = ((Int(viewModel.hudControlRotationDegrees.rounded()) % 360) + 360) % 360
        let isSidewaysWindow = (normalizedMod == 90 || normalizedMod == 270)
        let isLandscapeLeftSideways = (normalizedMod == 90)

        let aodLockPillButton = Button {
            viewModel.lockActiveBlackoutScreen()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "lock.open")
                    .font(.system(size: 12, weight: .regular))
                Text(viewModel.t(.lockDarkScreenButtonLabel))
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(Color.white.opacity(0.46))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .overlay(
                Capsule()
                    .stroke(Color.white.opacity(0.24), lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .rotationEffect(hudRotation)
        .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
        .accessibilityIdentifier("blackoutEngageLockButton")

        let aodSlideToUnlock = DarkScreenSlideToUnlockTrack(
            hintText: viewModel.t(.slideToUnlockHint),
            boostOpacity: lockedTapPromptBoost,
            onUnlock: {
                lockedTapBoostTask?.cancel()
                lockedTapPromptBoost = false
                viewModel.unlockDarkScreenAndWake()
            }
        )
        .rotationEffect(hudRotation)
        .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)

        let sharedLockOrUnlockControl = Group {
            if isLocked {
                aodSlideToUnlock
            } else {
                aodLockPillButton
            }
        }

        let aodPauseButton = Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            viewModel.togglePauseRecording()
        } label: {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.26), lineWidth: 1.25)
                    .frame(width: 50, height: 50)
                if isPaused {
                    Image(systemName: "play.fill")
                        .font(.system(size: 16, weight: .light))
                        .foregroundStyle(Color.yellow.opacity(0.78))
                        .offset(x: 1.5)
                } else {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 16, weight: .light))
                        .foregroundStyle(Color.white.opacity(0.52))
                }
            }
            .rotationEffect(hudRotation)
            .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
            .frame(width: 50, height: 50)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("blackoutPauseResumeButton")
        .accessibilityLabel(isPaused ? "Resume recording" : "Pause recording")

        let aodModeToggleButton = Button {
            UISelectionFeedbackGenerator().selectionChanged()
            viewModel.viewfinderTools.mediaKind = isPhotoMode ? .spatialVideo : .spatialPhoto
        } label: {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.26), lineWidth: 1.25)
                    .frame(width: 50, height: 50)
                VStack(spacing: 2) {
                    Image(systemName: isPhotoMode ? "video" : "camera")
                        .font(.system(size: 13, weight: .light))
                        .foregroundStyle(Color.white.opacity(0.56))
                    Text(isPhotoMode ? viewModel.t(.modeStandardVideo) : viewModel.t(.modeStandardPhoto))
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.42))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .padding(.horizontal, 4)
            }
            .rotationEffect(hudRotation)
            .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
            .frame(width: 50, height: 50)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("blackoutModeSwitchButton")
        .accessibilityLabel(isPhotoMode ? "Switch to video mode" : "Switch to photo mode")

        let aodPrimaryShutter = Button {
            if isActiveSession {
                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                viewModel.stopRecording()
            } else {
                UIImpactFeedbackGenerator(style: isPhotoMode ? .light : .medium).impactOccurred()
                if isPhotoMode {
                    aodPhotoShutterPulse = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                        aodPhotoShutterPulse = false
                    }
                }
                viewModel.triggerPrimaryShutter()
            }
        } label: {
            ZStack {
                Circle()
                    .stroke(
                        isRecording
                            ? CameraDuoTokens.tallyRed.opacity(0.52)
                            : (isPaused
                                ? Color.yellow.opacity(0.55)
                                : (aodPhotoShutterPulse
                                    ? Color.white.opacity(0.78)
                                    : (isSpatial3D ? CameraDuoTokens.accent.opacity(0.48) : Color.white.opacity(0.36)))),
                        lineWidth: aodPhotoShutterPulse ? 2.2 : 1.5
                    )
                    .frame(width: 68, height: 68)
                if isActiveSession {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isRecording ? CameraDuoTokens.tallyRed.opacity(0.72) : Color.white.opacity(0.60))
                        .frame(width: 24, height: 24)
                } else if isPhotoMode {
                    Image(systemName: "camera")
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(Color.white.opacity(aodPhotoShutterPulse ? 0.85 : 0.54))
                        .rotationEffect(hudRotation)
                        .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                } else {
                    Circle()
                        .stroke(Color.white.opacity(0.50), lineWidth: 2.0)
                        .frame(width: 24, height: 24)
                }
            }
            .frame(width: 76, height: 76)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(
            isActiveSession
                ? "blackoutStopRecordingButton"
                : (isPhotoMode ? "blackoutCapturePhotoButton" : "blackoutStartRecordingButton")
        )
        .accessibilityLabel(
            isActiveSession
                ? "Stop recording"
                : (isPhotoMode ? "Capture photo" : "Start recording")
        )

        let aodRightButton = Group {
            if isActiveSession {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    viewModel.captureSpatialPhoto()
                } label: {
                    ZStack {
                        Circle()
                            .stroke(Color.white.opacity(0.26), lineWidth: 1.25)
                            .frame(width: 50, height: 50)
                        Image(systemName: "camera")
                            .font(.system(size: 16, weight: .light))
                            .foregroundStyle(Color.white.opacity(0.52))
                    }
                    .rotationEffect(hudRotation)
                    .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                    .frame(width: 50, height: 50)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("blackoutStillPhotoButton")
                .accessibilityLabel("Capture spatial photo")
            } else {
                Button {
                    viewModel.wakeFromViewfinderBlackout()
                } label: {
                    ZStack {
                        Circle()
                            .stroke(Color.white.opacity(0.26), lineWidth: 1.25)
                            .frame(width: 50, height: 50)
                        Image(systemName: "eye")
                            .font(.system(size: 16, weight: .light))
                            .foregroundStyle(Color.white.opacity(0.50))
                    }
                    .rotationEffect(hudRotation)
                    .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                    .frame(width: 50, height: 50)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("blackoutWakePreviewButton")
                .accessibilityLabel("Wake viewfinder preview")
            }
        }

        let strayTapAbsorber = Color.clear
            .contentShape(Rectangle())
            .onTapGesture {
                if isLocked {
                    triggerLockedDarkScreenTapReminder()
                }
                // Intentionally swallow stray taps inside control zones so slightly off-center
                // button taps never accidentally wake the bright viewfinder!
            }

        return ZStack {
            // Pure #000000 OLED canvas:
            // - Unlocked AOD: tap empty upper/center viewfinder area to wake live preview in 0 ms
            // - Locked Dark-Screen Mode: tapping NEVER wakes or stops; subtly brightens slide-to-unlock reminder
            Color.black
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    if isLocked {
                        triggerLockedDarkScreenTapReminder()
                    } else {
                        viewModel.wakeFromViewfinderBlackout()
                    }
                }

            if formFactor == .phoneLandscape {
                // Native landscape window (e.g. iPad): shared bottom-center slot for both Lock & Slide-to-Unlock!
                HStack(spacing: CameraDuoTokens.Spacing.md) {
                    Spacer()
                    VStack(spacing: 14) {
                        Spacer()
                        aodTimerHero
                        Spacer()
                        sharedLockOrUnlockControl
                            .frame(height: 52)
                            .padding(.horizontal, 16)
                            .background(strayTapAbsorber)
                    }
                    Spacer()
                    VStack(spacing: CameraDuoTokens.Spacing.sm) {
                        if !isLocked {
                            aodRightButton
                            Spacer()
                            aodPrimaryShutter
                            Spacer()
                            if isActiveSession {
                                aodPauseButton
                            } else {
                                aodModeToggleButton
                            }
                        } else {
                            Color.clear.frame(width: 76)
                        }
                    }
                    .padding(.horizontal, CameraDuoTokens.Spacing.sm)
                    .padding(.vertical, CameraDuoTokens.Spacing.md)
                    .background(strayTapAbsorber.ignoresSafeArea(edges: .trailing))
                }
                .padding(.horizontal, CameraDuoTokens.Spacing.md)
                .padding(.vertical, CameraDuoTokens.Spacing.sm)
            } else {
                // Portrait-locked iPhone window (supports both 0° Portrait and ±90° Landscape postures):
                // - Unlocked shutter row keeps 1:1 coordinates with `bottomShutterDeck` (0pt jump).
                // - Portrait (0°): Lock & Slide-to-Unlock share bottom Row 2 (10pt clear gap below shutter row).
                // - Sideways (±90°): Lock & Slide-to-Unlock share the landscape bottom-center rail (>190pt clear of shutter row, >60pt clear of timer hero!).
                ZStack {
                    VStack(spacing: CameraDuoTokens.Spacing.sm) {
                        Color.clear
                            .frame(height: CameraDuoTokens.minTouchTarget)
                            .allowsHitTesting(false)

                        Spacer(minLength: CameraDuoTokens.Spacing.sm)

                        aodTimerHero
                            .offset(x: isSidewaysWindow ? (isLandscapeLeftSideways ? 26 : -26) : 0)

                        Spacer(minLength: CameraDuoTokens.Spacing.sm)

                        // Identical 148pt footprint to `bottomShutterDeck` (Row 1 = 76pt, Row 2 = 50pt)!
                        // Full-width background absorber shields the entire lower button zone (including margins &
                        // bottom safe area) so stray taps around buttons NEVER accidentally wake the screen.
                        VStack(spacing: 10) {
                            HStack(alignment: .center) {
                                if !isLocked {
                                    if isActiveSession {
                                        aodPauseButton
                                    } else {
                                        aodModeToggleButton
                                    }
                                    Spacer()
                                    aodPrimaryShutter
                                    Spacer()
                                    aodRightButton
                                } else {
                                    Color.clear
                                }
                            }
                            .frame(height: 76)

                            if !isSidewaysWindow {
                                sharedLockOrUnlockControl
                                    .frame(height: 50)
                            } else {
                                Color.clear
                                    .frame(height: 50)
                                    .allowsHitTesting(false)
                            }
                        }
                        .padding(.horizontal, CameraDuoTokens.Spacing.sm + CameraDuoTokens.Spacing.md)
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                        .frame(maxWidth: .infinity)
                        .frame(height: Self.fixedBottomDeckHeight)
                        .background(
                            strayTapAbsorber
                                .padding(.top, -16)
                                .ignoresSafeArea(edges: [.bottom, .horizontal])
                        )
                    }
                    .padding(.top, CameraDuoTokens.Spacing.sm)
                    .padding(.bottom, 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if isSidewaysWindow {
                        // Physical bottom-center of Landscape view (completely clear of shutter deck & timer hero!)
                        HStack {
                            if !isLandscapeLeftSideways {
                                Spacer()
                            }
                            sharedLockOrUnlockControl
                                .frame(width: 54, height: 224)
                                .padding(isLandscapeLeftSideways ? .leading : .trailing, 14)
                                .background(strayTapAbsorber)
                                .offset(y: -60)
                            if isLandscapeLeftSideways {
                                Spacer()
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("oledViewfinderBlackoutOverlay")
    }

    /// Apple Native Camera-style top-left Flash / Torch assist circle (`bolt.slash` / `bolt.badge.a` / `bolt.fill`).
    private var quickFlashButton: some View {
        let mode = viewModel.viewfinderTools.torchMode
        let iconName: String = {
            switch mode {
            case .off: return "bolt.slash.fill"
            case .auto: return "bolt.badge.a.fill"
            case .on: return "bolt.fill"
            }
        }()
        return HUDTooltipButton(
            action: {
                UISelectionFeedbackGenerator().selectionChanged()
                viewModel.cycleTorch()
            },
            onLongPress: {
                showHUDTooltip(localizedTooltip(
                    icon: iconName,
                    zhTitle: "補光燈／閃光燈（\(mode.label)）",
                    zhDetail: "點擊循環切換關閉、自動或常亮補光，在低光環境減少超廣角右眼噪點。",
                    enTitle: "Flash & Torch (\(mode.label))",
                    enDetail: "Tap to cycle Off, Auto, or On to reduce low-light Ultra-Wide right-eye noise."
                ))
            }
        ) {
            Image(systemName: iconName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(mode == .on ? Color.yellow : (mode == .auto ? Color.white : Color.white.opacity(0.68)))
                .rotationEffect(hudRotation)
                .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                .frame(width: CameraDuoTokens.minTouchTarget, height: CameraDuoTokens.minTouchTarget)
                .fixedSize()
                .liquidGlassCircle(
                    tint: mode == .on ? Color.yellow.opacity(0.24) : nil,
                    interactive: true
                )
        }
        .accessibilityIdentifier("quickFlashButton")
        .accessibilityLabel("Flash and torch")
        .accessibilityValue(mode.label)
        .accessibilityHint("Tap to cycle flash and torch mode between off, auto, and on")
    }

    /// Soft iOS rubber-band damping past `[0, 1]` edges during live finger drag.
    private func rubberBandUnitProgress(_ raw: CGFloat) -> CGFloat {
        if raw < 0 { return max(-0.10, raw * 0.22) }
        if raw > 1 { return min(1.10, 1.0 + (raw - 1.0) * 0.22) }
        return raw
    }

    /// Piecewise-linear continuous stop index across zoom stops (e.g. `[0.5, 1.0, 2.0, 3.0] -> 0...3`)
    /// so the active zoom highlight glides pixel-by-pixel with thumb-scrub & pinch gestures.
    private func continuousZoomStopIndex(for zoom: Double, stops: [Double]) -> CGFloat {
        guard stops.count >= 2 else { return 0 }
        if zoom <= stops[0] { return 0 }
        if zoom >= stops[stops.count - 1] { return CGFloat(stops.count - 1) }
        for i in 0..<(stops.count - 1) {
            let lo = stops[i]
            let hi = stops[i + 1]
            if zoom >= lo && zoom <= hi {
                let frac = (zoom - lo) / max(0.001, hi - lo)
                return CGFloat(i) + CGFloat(frac)
            }
        }
        return 0
    }

    /// Apple iOS 26 Native Camera floating centered-indicator zoom wheel (`.5 · 1 · 2 · 3` in Photo & 2D Portrait,
    /// `1 · 2 · 3` in Landscape 3D Spatial Video):
    /// - The active zoom circle stays DEAD-CENTER directly above the shutter button!
    /// - Dragging the indicator glides the track 1:1 under your finger and snaps cleanly to `.5 / 1 / 2 / 3`
    ///   while the viewfinder transitions smoothly via GPU optical ramp (`animated: true`).
    /// - Two-finger pinch interpolates smoothly across continuous `.x` zoom factors (`1.3×`, `2.4×`, etc.),
    ///   displaying the live decimal zoom inside the centered circle while gliding the stop track underneath!
    @ViewBuilder
    private var floatingZoomSelector: some View {
        if viewModel.supportsManualZoom {
            floatingZoomSelectorBody
        } else {
            spatialLockedZoomBadge
        }
    }

    /// Centered 38×38 Liquid Glass `visionpro.fill / 1×` circle that stays in the exact same dead-center
    /// slot whenever focal length is locked to `1×` for 3D Spatial capture (active Spatial recording or Apple Safe Guardrail).
    private var spatialLockedZoomBadge: some View {
        let showLockedTooltip = {
            showHUDTooltip(localizedTooltip(
                icon: "visionpro.fill",
                zhTitle: "空間影片鎖定 1×",
                zhDetail: "3D 空間雙鏡頭立體對齊中，焦段固定於 1×。",
                enTitle: "Spatial 3D Locked at 1×",
                enDetail: "Dual-lens stereo alignment is active; focal length is locked to 1×."
            ))
        }
        return HUDTooltipButton(action: showLockedTooltip, onLongPress: showLockedTooltip) {
            VStack(spacing: 0) {
                Image(systemName: "visionpro.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(CameraDuoTokens.accent)
                Text("1×")
                    .font(.system(size: 10.5, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
            }
            .frame(width: 38, height: 38)
            .liquidGlassCircle(
                tint: CameraDuoTokens.accent.opacity(0.24),
                interactive: false,
                fallbackFill: Color.black.opacity(0.64)
            )
            .overlay(
                Circle()
                    .stroke(CameraDuoTokens.accent.opacity(0.65), lineWidth: 1.2)
            )
            .rotationEffect(hudRotation)
            .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
        }
        .frame(width: 46, height: 46)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("spatialLockedZoomBadge")
        .accessibilityLabel("Spatial 3D locked at 1x")
    }

    private var floatingZoomSelectorBody: some View {
        let zoom = viewModel.viewfinderTools.zoomFactor
        let showUltraWide = viewModel.supportsUltraWideZoom
        let stops: [(value: Double, idleLabel: String, id: String, a11y: String)] = showUltraWide
            ? [
                (0.5, ".5", "zoomFactor_05x", "0.5x ultra wide zoom"),
                (1.0, "1", "zoomFactor_1x", "1x wide zoom"),
                (2.0, "2", "zoomFactor_2x", "2x zoom"),
                (3.0, "3", "zoomFactor_3x", "3x telephoto zoom")
            ]
            : [
                (1.0, "1", "zoomFactor_1x", "1x wide stereo zoom"),
                (2.0, "2", "zoomFactor_2x", "2x stereo zoom"),
                (3.0, "3", "zoomFactor_3x", "3x telephoto stereo zoom")
            ]

        let stopValues = stops.map(\.value)
        let stopIndex = continuousZoomStopIndex(for: zoom, stops: stopValues)
        let isPinching = (pinchZoomStart != nil)
        let isScrubbingPill = (zoomIndicatorDragIndex != nil)
        let visualIndex = zoomIndicatorDragIndex ?? stopIndex
        let buttonPitch: CGFloat = 44 // Apple HIG 44×44 hit target with zero overlap
        let pillWidth: CGFloat = showUltraWide ? 244 : 196
        let indicatorSize: CGFloat = (isPinching || isScrubbingPill) ? 40 : 38
        // Center `visualIndex` dead-center (x = 0) inside the capsule!
        let centerIndex = CGFloat(stops.count - 1) / 2.0
        let trackOffsetX = (centerIndex - visualIndex) * buttonPitch

        // Nearest stop for accessibility selection state & showing continuous `.x` while pinching
        let nearestIdx = Int(stopIndex.rounded())
        let isBetweenStops = abs(stopIndex - CGFloat(nearestIdx)) > 0.06

        return ZStack {
            // Fixed DEAD-CENTER Liquid Glass active zoom circle (no outer bar — Apple Native Camera!)
            Color.clear
                .frame(width: indicatorSize, height: indicatorSize)
                .liquidGlassCircle(
                    tint: Color.black.opacity(0.38),
                    interactive: true,
                    fallbackFill: Color.black.opacity(0.62)
                )
                .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.84), value: isPinching || isScrubbingPill)
                .allowsHitTesting(false)

            // Continuously sliding stops track centered under the fixed Liquid Glass circle
            // Uses pure Text labels (zero child Button competition!) so tap AND drag work instantaneously with 0 conflict.
            HStack(spacing: 0) {
                ForEach(Array(stops.enumerated()), id: \.element.id) { idx, stop in
                    let proximity = max(0.0, 1.0 - abs(visualIndex - CGFloat(idx)))
                    let isSelected = idx == nearestIdx
                    let labelText: String = {
                        if isBetweenStops {
                            return stop.idleLabel
                        }
                        return isSelected ? viewModel.viewfinderTools.formattedZoom : stop.idleLabel
                    }()
                    let hideForLiveReadout = isBetweenStops && proximity > 0.45
                    zoomStopLabel(
                        label: labelText,
                        isSelected: isSelected,
                        highlightProximity: isBetweenStops ? 0 : proximity,
                        opacity: hideForLiveReadout ? 0.0 : 1.0,
                        identifier: stop.id,
                        accessibilityText: stop.a11y
                    ) {
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.84)) {
                            viewModel.setZoomFactor(stop.value, animated: true)
                        }
                    }
                }
            }
            .offset(x: trackOffsetX)
            .animation(
                reduceMotion || isScrubbingPill
                    ? nil
                    : (isPinching ? .interactiveSpring(response: 0.14, dampingFraction: 0.90) : .spring(response: 0.28, dampingFraction: 0.84)),
                value: visualIndex
            )

            // Live interpolated `.x` decimal readout centered in the active circle while pinching between stops
            if isBetweenStops {
                Text(viewModel.viewfinderTools.formattedZoom)
                    .font(.system(size: 12.5, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Color.yellow)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .fixedSize()
                    .rotationEffect(hudRotation)
                    .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: pillWidth, height: 46)
        .contentShape(Rectangle())
        .clipShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    if zoomScrubStart == nil {
                        zoomScrubStart = viewModel.viewfinderTools.zoomFactor
                        lastZoomHapticMark = viewModel.viewfinderTools.zoomFactor
                    }
                    guard abs(value.translation.width) >= 6, let start = zoomScrubStart else { return }
                    // Natural Apple dial drag: dragging left slides higher stops (2, 3) into dead-center;
                    // dragging right slides lower stops (1, .5) into dead-center.
                    let startIdx = continuousZoomStopIndex(for: start, stops: stopValues)
                    let rawIdx = min(max(startIdx - value.translation.width / buttonPitch, 0), CGFloat(stopValues.count - 1))
                    zoomIndicatorDragIndex = rawIdx
                    let snappedIdx = Int(rawIdx.rounded())
                    let targetStop = stopValues[snappedIdx]
                    if abs(viewModel.viewfinderTools.zoomFactor - targetStop) > 0.01 {
                        UISelectionFeedbackGenerator().selectionChanged()
                        lastZoomHapticMark = targetStop
                        viewModel.setZoomFactor(targetStop, animated: true)
                    }
                }
                .onEnded { value in
                    let wasTap = abs(value.translation.width) < 8 && abs(value.translation.height) < 8
                    zoomScrubStart = nil
                    if wasTap {
                        // Exact tap-to-stop resolution from local x coordinate (zero Button gesture fight!)
                        let dxFromCenter = value.location.x - (pillWidth / 2.0)
                        let tappedIdx = Int((stopIndex + dxFromCenter / buttonPitch).rounded())
                        let clampedIdx = min(max(tappedIdx, 0), stopValues.count - 1)
                        let targetStop = stopValues[clampedIdx]
                        if abs(viewModel.viewfinderTools.zoomFactor - targetStop) > 0.01 {
                            UISelectionFeedbackGenerator().selectionChanged()
                            withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.84)) {
                                viewModel.setZoomFactor(targetStop, animated: true)
                            }
                        }
                    }
                    withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.84)) {
                        zoomIndicatorDragIndex = nil
                    }
                }
        )
        .onChange(of: viewModel.supportsUltraWideZoom) { _, allowed in
            if !allowed && viewModel.viewfinderTools.zoomFactor < 1.0 {
                viewModel.setZoomFactor(1.0)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("floatingZoomSelector")
    }

    private func zoomStopLabel(
        label: String,
        isSelected: Bool,
        highlightProximity: CGFloat,
        opacity: Double = 1.0,
        identifier: String,
        accessibilityText: String,
        onAccessibilityActivate: @escaping () -> Void
    ) -> some View {
        let baseSize: CGFloat = label.count >= 4 ? 10.2 : 11.5
        let fontSize: CGFloat = baseSize + highlightProximity * (label.count >= 4 ? 0.8 : 1.2)
        let textColor: Color = highlightProximity > 0.5 ? .yellow : Color.white.opacity(0.90)

        return ZStack {
            Text(label)
                .font(.system(size: fontSize, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(textColor)
                .opacity(opacity)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .fixedSize()
                .rotationEffect(hudRotation)
                .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
        }
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction(.default, onAccessibilityActivate)
    }

    private var quickResolutionButton: some View {
        HUDTooltipButton(
            action: {
                if reduceMotion {
                    viewModel.cycleQuickResolution()
                } else {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                        viewModel.cycleQuickResolution()
                    }
                }
            },
            onLongPress: {
                showHUDTooltip(localizedTooltip(
                    icon: "4k.tv",
                    zhTitle: "錄影解析度與幀率（\(viewModel.activeProfile.name)）",
                    zhDetail: "點擊循環切換 4K 30 / 1080p 60 / 原廠 1080p 30；接上 DockKit 雲台會自動解鎖 4K HDR。",
                    enTitle: "Resolution & FPS (\(viewModel.activeProfile.name))",
                    enDetail: "Tap to cycle 4K 30 / 1080p 60 / Native 1080p 30. DockKit gimbal unlocks 4K HDR automatically."
                ))
            }
        ) {
            let tier = viewModel.activeProfile.qualityTier
            let resolvedShort = tier == .uhd4K ? "4K" : (tier == .smooth60fps ? "60" : "1K")
            let isSpatial3D = viewModel.sessionController.isCapturingSpatial3D
            VStack(spacing: 0) {
                if !isSpatial3D {
                    Text("2D")
                        .font(.system(size: 8.5, weight: .heavy, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .lineLimit(1)
                        .fixedSize()
                    Text(resolvedShort)
                        .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .fixedSize()
                } else if viewModel.isAutoQualityEnabled {
                    Text(viewModel.t(.autoModeShort))
                        .font(.system(size: 8.5, weight: .heavy, design: .rounded))
                        .foregroundStyle(CameraDuoTokens.accent)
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
            .frame(width: CameraDuoTokens.minTouchTarget, height: CameraDuoTokens.minTouchTarget)
            .fixedSize()
            .liquidGlassCircle(
                tint: viewModel.isAutoQualityEnabled ? CameraDuoTokens.accent.opacity(0.22) : nil,
                interactive: true
            )
        }
        .disabled(viewModel.sessionController.phase.isRecordingOrPaused)
        .accessibilityLabel("Resolution and frame rate")
        .accessibilityValue("\(viewModel.activeProfile.dimensions.label), \(viewModel.activeProfile.frameRate) frames per second")
        .accessibilityHint("Tap to cycle spatial capture resolution and frame rate")
    }

    private var quickHDRButton: some View {
        let isHDR = viewModel.activeProfile.hdrMode.isHDR
        return HUDTooltipButton(
            action: {
                if reduceMotion {
                    viewModel.toggleQuickHDR()
                } else {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                        viewModel.toggleQuickHDR()
                    }
                }
            },
            onLongPress: {
                showHUDTooltip(localizedTooltip(
                    icon: "sun.max.trianglebadge.exclamationmark",
                    zhTitle: "動態範圍（\(isHDR ? "10-bit HLG HDR" : "標準 SDR")）",
                    zhDetail: "點擊切換 10-bit HDR 與低發熱 SDR；暗光或長時間手持錄影建議使用 SDR 以減少雙眼噪點落差。",
                    enTitle: "Dynamic Range (\(isHDR ? "10-bit HLG HDR" : "Standard SDR"))",
                    enDetail: "Tap to toggle 10-bit HDR vs cool SDR. SDR reduces binocular noise mismatch in low light."
                ))
            }
        ) {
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
            .frame(width: CameraDuoTokens.minTouchTarget, height: CameraDuoTokens.minTouchTarget)
            .fixedSize()
            .liquidGlassCircle(
                tint: isHDR ? Color.yellow.opacity(0.24) : nil,
                interactive: true,
                fallbackFill: isHDR ? Color.yellow.opacity(0.28) : Color.white.opacity(0.10)
            )
        }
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
        return HUDTooltipButton(
            action: {
                viewModel.registerViewfinderUserInteraction()
                if reduceMotion {
                    showThermalForecastCard.toggle()
                } else {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                        showThermalForecastCard.toggle()
                    }
                }
            },
            onLongPress: {
                showHUDTooltip(localizedTooltip(
                    icon: iconName,
                    zhTitle: "溫控預測與畫質平衡（\(forecast.compactRangeBadge)）",
                    zhDetail: "點擊展開預估可錄時長、畫質↔低溫滑桿，以及一鍵「原廠標準（Apple Safe）」切換。",
                    enTitle: "Thermal & Quality Forecast (\(forecast.compactRangeBadge))",
                    enDetail: "Tap for remaining recordable time, Quality ↔ Cool slider, and 1-tap Apple Safe mode."
                ))
            }
        ) {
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
            .frame(width: CameraDuoTokens.minTouchTarget, height: CameraDuoTokens.minTouchTarget)
            .fixedSize()
            .liquidGlassCircle(
                tint: showThermalForecastCard ? badgeTint.opacity(0.28) : nil,
                interactive: true
            )
        }
        .accessibilityIdentifier("thermalForecastBadge")
        .accessibilityLabel("Thermal forecast: \(forecast.powerTier.localizedLabel(in: viewModel.language)), \(forecast.hotCountdownText(language: viewModel.language)), \(forecast.remainingRecordingText(language: viewModel.language)), \(Int(estimate.megabytesPerMinute)) megabytes per minute")
        .accessibilityHint("Tap to adjust quality versus low heat and inspect remaining recording time")
    }

    private func powerTierColor(_ tier: ThermalPowerTier) -> Color {
        switch tier {
        case .highPower: return .orange
        case .balanced: return CameraDuoTokens.accent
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
                    viewModel.toggleAppleNativeGuardrailMode()
                } label: {
                    let nativeLabel = viewModel.language.resolved == .en ? "Apple Safe" : "原廠標準"
                    Text(nativeLabel)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(viewModel.isAppleNativeGuardrailMode ? Color.black : Color.secondary)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(
                            viewModel.isAppleNativeGuardrailMode ? CameraDuoTokens.accent : Color.white.opacity(0.1),
                            in: Capsule()
                        )
                        .frame(minWidth: CameraDuoTokens.minTouchTarget, minHeight: CameraDuoTokens.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.sessionController.phase.isRecordingOrPaused)
                .accessibilityIdentifier("appleNativeGuardrailToggleButton")
                .accessibilityLabel("Apple Native Spatial Guardrail Mode")
                .accessibilityValue(viewModel.isAppleNativeGuardrailMode ? "On" : "Off")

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
                            viewModel.isAutoQualityEnabled ? CameraDuoTokens.accent : Color.white.opacity(0.1),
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

            if viewModel.isAppleNativeGuardrailMode {
                let note = viewModel.language.resolved == .en
                    ? "Apple Native 1080p 30 SDR + EIS · 1× lock · Cinematic track & metering only"
                    : "Apple 原廠 1080p 30 SDR 防抖 · 1× 鎖定 · 僅保留電影級跟隨測光"
                Text(note)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(CameraDuoTokens.accent)
                    .fixedSize(horizontal: false, vertical: true)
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
                    .foregroundStyle(CameraDuoTokens.accent)
                    .lineLimit(1)
            }

            // Live Viewfinder Preview Brightness Seekbar (0% = Always-On OLED Blackout ↔ 100% Full)
            // Always available — including during active recording — without affecting recorded exposure!
            HStack(spacing: 10) {
                Button {
                    viewModel.setViewfinderPreviewBrightness(0.0)
                } label: {
                    Image(systemName: "eye.slash")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(viewModel.viewfinderPreviewBrightness <= 0.02 ? CameraDuoTokens.accent : .secondary)
                        .frame(width: 30, height: 30)
                        .background(Color.white.opacity(0.10), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("previewBrightnessMinButton")
                .accessibilityLabel(viewModel.t(.blackoutPreviewButtonLabel))

                Slider(
                    value: Binding(
                        get: { viewModel.viewfinderPreviewBrightness },
                        set: { viewModel.setViewfinderPreviewBrightness($0) }
                    ),
                    in: 0.0...1.0
                )
                .tint(CameraDuoTokens.accent)
                .accessibilityIdentifier("previewBrightnessSeekbar")
                .accessibilityLabel(viewModel.t(.previewBrightnessLabel))
                .accessibilityValue(viewModel.viewfinderPreviewBrightness <= 0.02 ? "Always-On 0%" : "\(Int((viewModel.viewfinderPreviewBrightness * 100).rounded()))%")

                Button {
                    viewModel.setViewfinderPreviewBrightness(1.0)
                } label: {
                    Image(systemName: "sun.max.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(viewModel.viewfinderPreviewBrightness >= 0.99 ? Color.yellow : .secondary)
                        .frame(width: 30, height: 30)
                        .background(Color.white.opacity(0.10), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("previewBrightnessMaxButton")
                .accessibilityLabel("100% preview brightness")

                Text(viewModel.viewfinderPreviewBrightness <= 0.02 ? "AOD" : "\(Int((viewModel.viewfinderPreviewBrightness * 100).rounded()))%")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(viewModel.viewfinderPreviewBrightness < 0.99 ? CameraDuoTokens.accent : .secondary)
                    .frame(width: 36, alignment: .trailing)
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
                        .foregroundStyle(CameraDuoTokens.accent)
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

    private var shouldShowMonitoringBadgesRow: Bool {
        viewModel.viewfinderTools.isAEAFLocked
            || viewModel.viewfinderTools.isFocusLocked
            || viewModel.dockKitState.isDocked
            || viewModel.subjectTracker.isEnabled
            || viewModel.sessionController.isCapturingSpatial3D
    }

    private var monitoringBadgesRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LiquidGlassCluster(spacing: CameraDuoTokens.Spacing.xs) {
                HStack(spacing: CameraDuoTokens.Spacing.xs) {
                    if viewModel.sessionController.isCapturingSpatial3D {
                        if viewModel.shouldSuggestRouteB4KWhenSteady {
                            let promptText = viewModel.language.resolved == .en
                                ? "Steady · Tap for 4K HDR"
                                : "畫面穩定 · 一鍵切 4K HDR"
                            Button {
                                viewModel.acceptSteadyRouteB4KSuggestion()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "sparkles")
                                        .font(.caption2.weight(.bold))
                                    Text(promptText)
                                        .font(.caption2.weight(.bold))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .foregroundStyle(Color.black)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(CameraDuoTokens.accent, in: Capsule())
                                .frame(minHeight: CameraDuoTokens.minTouchTarget)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("steadySwitchTo4KHDRButton")
                            .accessibilityLabel("Camera steady. Tap to switch to Route B 4K 30fps HDR.")
                        } else if viewModel.isAppleNativeGuardrailMode || viewModel.activeProfile.route == .routeANativeAPI {
                            let nativeBadge = viewModel.language.resolved == .en
                                ? "Apple EIS · Track AF"
                                : "原廠防抖 · 電影追焦"
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.shield.fill")
                                    .font(.caption2.weight(.semibold))
                                Text(nativeBadge)
                                    .font(.caption2.weight(.semibold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .liquidGlassCapsule(tint: CameraDuoTokens.accent.opacity(0.45), interactive: false)
                            .accessibilityIdentifier("appleNativeGuardrailBadge")
                        } else {
                            let eis = viewModel.activeDynamicEIS
                            let isHarvesting = eis.isUsingHarvestedUserZoomMargin
                            let policyIcon: String = {
                                if isHarvesting { return "plus.magnifyingglass" }
                                switch eis.policy {
                                case .dockedPro: return "gyroscope"
                                case .handheldSafe: return "hand.raised.fill"
                                }
                            }()
                            let policyTitle: String = {
                                if isHarvesting {
                                    return viewModel.language.resolved == .en
                                        ? "Zoom EIS \(eis.marginPercent)%"
                                        : "借用變焦防抖 \(eis.marginPercent)%"
                                }
                                let label = eis.policy.localizedBadge(for: viewModel.language)
                                return "\(label) \(eis.marginPercent)%"
                            }()
                            let policyTint: Color = {
                                if isHarvesting || eis.policy.isStabilizedSupport {
                                    return CameraDuoTokens.accent.opacity(0.42)
                                }
                                return eis.isHighShakeWarning ? .orange.opacity(0.55) : .white.opacity(0.18)
                            }()
                            HStack(spacing: 4) {
                                Image(systemName: policyIcon)
                                    .font(.caption2.weight(.semibold))
                                Text(policyTitle)
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .liquidGlassCapsule(tint: policyTint, interactive: false)
                            .accessibilityIdentifier("spatialDynamicEISBadge")
                        }
                    }

                    if viewModel.subjectTracker.isEnabled,
                       viewModel.subjectTracker.isUserPinned,
                       let pinned = viewModel.subjectTracker.activeTarget {
                        let regionTitle = pinned.regionKind.localizedName(for: viewModel.language)
                        let unlockTitle = viewModel.language.resolved == .en
                            ? "Unlock · \(regionTitle)"
                            : "解除鎖定 · \(regionTitle)"
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            viewModel.clearPinnedTrackingTarget()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: pinned.regionKind.systemImage)
                                    .font(.caption2.weight(.bold))
                                Text(unlockTitle)
                                    .font(.caption2.weight(.bold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption.weight(.bold))
                            }
                            .foregroundStyle(Color.black)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(CameraDuoTokens.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("clearPinnedSubjectButton")
                        .accessibilityLabel("Cancel pinned target follow")
                    }

                    if viewModel.dockKitState.isDocked,
                       viewModel.subjectTracker.isEnabled,
                       viewModel.subjectTracker.autoFollowDockKit {
                        let stopFollowTitle = viewModel.language.resolved == .en ? "Stop Follow" : "關閉跟隨"
                        Button {
                            viewModel.setDockKitFollowEnabled(false)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "gyroscope")
                                    .font(.caption2.weight(.bold))
                                Text(stopFollowTitle)
                                    .font(.caption2.weight(.bold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption.weight(.bold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .liquidGlassCapsule(tint: CameraDuoTokens.accent.opacity(0.75), interactive: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("fixedStopDockKitFollowButton")
                        .accessibilityLabel("Stop DockKit gimbal follow")
                    } else if viewModel.subjectTracker.isEnabled && !viewModel.subjectTracker.isUserPinned {
                        let stopTrackTitle = viewModel.language.resolved == .en ? "Stop Track" : "關閉追蹤"
                        Button {
                            viewModel.toggleSubjectTracker()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "viewfinder")
                                    .font(.caption2.weight(.bold))
                                Text(stopTrackTitle)
                                    .font(.caption2.weight(.semibold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .liquidGlassCapsule(interactive: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("fixedStopTrackingButton")
                        .accessibilityLabel("Turn off subject tracking")
                    }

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
                                .foregroundStyle(CameraDuoTokens.accent)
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
                            .foregroundStyle(CameraDuoTokens.accent)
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
        VStack(spacing: 4) {
            // Subtle iOS 26 Camera sheet grabber bar
            Capsule()
                .fill(Color.white.opacity(0.32))
                .frame(width: 36, height: 4)
                .accessibilityHidden(true)

            // Row 1 (fixed 34pt): All 1:1 circular buttons — zero clipping when rotated ±90°!
            HStack(spacing: CameraDuoTokens.Spacing.xs) {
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
                        .foregroundStyle(viewModel.viewfinderTools.showHorizonGrid ? CameraDuoTokens.accent : .secondary)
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

                // Compact 3-page switcher inside the 160pt drawer: PRO (Camera) · CINE (Blackmagic) · AI (Subject Track)
                HStack(spacing: 2) {
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        proToolsPage = .standard
                    } label: {
                        Text("PRO")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(proToolsPage == .standard ? Color.black : Color.white.opacity(0.72))
                            .padding(.horizontal, 8)
                            .frame(minWidth: 44, minHeight: 28)
                            .background(proToolsPage == .standard ? Color.white : Color.clear, in: Capsule())
                            .frame(minHeight: CameraDuoTokens.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("proToolsTabStandard")
                    .accessibilityLabel("Standard pro camera tools")
                    .accessibilityAddTraits(proToolsPage == .standard ? [.isSelected] : [])

                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        proToolsPage = .cinema
                    } label: {
                        Text("CINE")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(proToolsPage == .cinema ? Color.black : (viewModel.cinemaControls.hasActiveOverrides ? Color.yellow : Color.white.opacity(0.72)))
                            .padding(.horizontal, 8)
                            .frame(minWidth: 44, minHeight: 28)
                            .background(proToolsPage == .cinema ? Color.yellow : Color.clear, in: Capsule())
                            .frame(minHeight: CameraDuoTokens.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("proToolsTabCinema")
                    .accessibilityLabel("Blackmagic Cinema controls")
                    .accessibilityAddTraits(proToolsPage == .cinema ? [.isSelected] : [])

                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        proToolsPage = .tracker
                    } label: {
                        Text(localizedTrackerTabTitle)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(proToolsPage == .tracker ? Color.black : (viewModel.subjectTracker.isEnabled ? CameraDuoTokens.accent : Color.white.opacity(0.72)))
                            .padding(.horizontal, 8)
                            .frame(minWidth: 44, minHeight: 28)
                            .background(proToolsPage == .tracker ? CameraDuoTokens.accent : Color.clear, in: Capsule())
                            .frame(minHeight: CameraDuoTokens.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("proToolsTabTracker")
                    .accessibilityLabel("AI subject tracking and DockKit follow")
                    .accessibilityAddTraits(proToolsPage == .tracker ? [.isSelected] : [])
                }
                .padding(.horizontal, 3)
                .frame(height: 32)
                .background(Color.white.opacity(0.12), in: Capsule())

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
                        .liquidGlassCircle(tint: CameraDuoTokens.accent.opacity(0.6), interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Pro camera tools")
                .accessibilityValue("Expanded")
                .accessibilityHint("Close pro camera controls and return to shutter")
            }
            .frame(height: 34)

            // Row 2 (fixed 56pt): 5 1:1 circular tiles — Standard Pro, Blackmagic Cinema, OR AI Vision Subject Tracking
            if proToolsPage == .tracker {
                HStack(spacing: 6) {
                    ForEach(TrackableSubjectCategory.allCases) { category in
                        let isSelected = viewModel.subjectTracker.isEnabled && viewModel.subjectTracker.enabledCategories.contains(category)
                        toolPill(
                            title: viewModel.language == .en ? category.displayName : category.shortLocalizedName,
                            accessibilityTitle: "Track \(category.displayName)",
                            systemImage: category.systemImage,
                            active: isSelected
                        ) {
                            if !viewModel.subjectTracker.isEnabled {
                                viewModel.subjectTracker.isEnabled = true
                                viewModel.subjectTracker.enabledCategories = [category]
                                if viewModel.isFakeCameraActive {
                                    viewModel.ingestSubjectDetections(viewModel.fakeCameraEngine.latestSyntheticDetections())
                                }
                            } else {
                                viewModel.toggleSubjectCategory(category)
                            }
                        }
                        .accessibilityIdentifier("trackCategory_\(category.rawValue)")
                    }

                    let isDockKitConnected = viewModel.dockKitState.isDocked
                    let isDockKitFollowActive = isDockKitConnected
                        && viewModel.subjectTracker.isEnabled
                        && viewModel.subjectTracker.autoFollowDockKit
                    toolPill(
                        title: viewModel.language == .en ? "Follow" : "跟隨",
                        accessibilityTitle: "DockKit gimbal auto-follow",
                        systemImage: "gyroscope",
                        active: isDockKitFollowActive
                    ) {
                        viewModel.toggleSubjectAutoFollow()
                    }
                    .disabled(!isDockKitConnected)
                    .opacity(isDockKitConnected ? 1.0 : 0.38)
                    .accessibilityHint(isDockKitConnected ? "Toggle DockKit gimbal follow" : "Connect a DockKit gimbal to enable follow")
                    .accessibilityIdentifier("trackDockKitFollowButton")
                }
                .frame(height: 56)

                // Row 3 (fixed 32pt): Live Vision + DockKit Auto-Follow telemetry summary
                subjectTrackerStatusRow
                    .frame(height: 32)
            } else if proToolsPage == .cinema {
                HStack(spacing: 6) {
                    toolPill(
                        title: viewModel.cinemaControls.shutterAngle.shortLabel,
                        accessibilityTitle: "Cinema shutter angle",
                        systemImage: "camera.aperture",
                        active: viewModel.cinemaControls.isManualExposure
                    ) {
                        viewModel.cycleCinemaShutterAngle()
                    }

                    toolPill(
                        title: viewModel.cinemaControls.formattedWB,
                        accessibilityTitle: "Cinema white balance",
                        systemImage: "thermometer.sun.fill",
                        active: viewModel.cinemaControls.isManualWhiteBalance
                    ) {
                        viewModel.cycleCinemaWhiteBalance()
                    }

                    toolPill(
                        title: viewModel.cinemaControls.colorSpace.shortLabel,
                        accessibilityTitle: "Cinema color space",
                        systemImage: "film",
                        active: viewModel.cinemaControls.colorSpace == .appleLog
                    ) {
                        viewModel.cycleCinemaColorSpace()
                    }

                    toolPill(
                        title: viewModel.cinemaControls.frameGuide.label,
                        accessibilityTitle: "Cinema frame guide",
                        systemImage: "rectangle.dashed",
                        active: viewModel.cinemaControls.frameGuide != .off
                    ) {
                        viewModel.cycleCinemaFrameGuide()
                    }

                    toolPill(
                        title: "HUD",
                        accessibilityTitle: "Cinema HUD telemetry",
                        systemImage: "waveform",
                        active: viewModel.cinemaControls.showCinemaHUD
                    ) {
                        UISelectionFeedbackGenerator().selectionChanged()
                        viewModel.cinemaControls.showCinemaHUD.toggle()
                    }
                }
                .frame(height: 56)

                // Row 3 (fixed 32pt): Context Cinema Slider (Manual ISO / Manual Kelvin / Quick Reset)
                HStack(spacing: CameraDuoTokens.Spacing.sm) {
                    if viewModel.cinemaControls.isManualExposure {
                        Text(viewModel.cinemaControls.formattedISO)
                            .font(.caption.monospacedDigit().weight(.bold))
                            .foregroundStyle(.yellow)
                            .frame(width: 68, alignment: .leading)

                        Slider(
                            value: Binding(
                                get: { viewModel.cinemaControls.manualISO },
                                set: { viewModel.setCinemaManualISO($0) }
                            ),
                            in: CinemaProControlsState.isoRange,
                            step: 10
                        )
                        .tint(.yellow)
                        .accessibilityIdentifier("cinemaISOSlider")
                        .accessibilityLabel("Cinema manual ISO")

                        Text(viewModel.cinemaControls.shutterAngle.formattedShutterSpeed(forFrameRate: viewModel.activeProfile.frameRate))
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.secondary)
                    } else if viewModel.cinemaControls.isManualWhiteBalance {
                        Text(viewModel.cinemaControls.formattedWB)
                            .font(.caption.monospacedDigit().weight(.bold))
                            .foregroundStyle(.yellow)
                            .frame(width: 56, alignment: .leading)

                        Slider(
                            value: Binding(
                                get: { viewModel.cinemaControls.whiteBalanceKelvin },
                                set: { viewModel.setCinemaWhiteBalanceKelvin($0) }
                            ),
                            in: CinemaProControlsState.kelvinRange,
                            step: 50
                        )
                        .tint(.yellow)
                        .accessibilityIdentifier("cinemaKelvinSlider")
                        .accessibilityLabel("Cinema white balance Kelvin")
                    } else {
                        Text("Blackmagic Cinema · 180° · ISO · WB · Log")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        if viewModel.cinemaControls.hasActiveOverrides {
                            Button("Reset") {
                                viewModel.resetCinemaControls()
                            }
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.yellow)
                        }
                    }
                }
                .frame(height: 32)
            } else {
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
                HStack(spacing: CameraDuoTokens.Spacing.sm) {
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
        }
        .padding(.horizontal, CameraDuoTokens.Spacing.md)
        .padding(.vertical, 6)
        .frame(height: Self.fixedBottomDeckHeight)
        .liquidGlassPanel(tint: Color.black.opacity(0.45))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("proToolsOverlay")
    }

    private var localizedTrackerTabTitle: String {
        switch viewModel.language.resolved {
        case .en: return "Track"
        case .ja: return "追尾"
        case .ko: return "추적"
        default: return "追蹤"
        }
    }

    private var localizedTrackerHintLine: String {
        switch viewModel.language.resolved {
        case .en: return "Track · Face/Body · Pet · Object · DockKit"
        case .ja: return "追尾 · 顔／人物 · 動物 · 物体 · DockKit"
        case .ko: return "추적 · 얼굴/인물 · 동물 · 물체 · DockKit"
        default: return "追蹤 · 人臉／人體 · 動物 · 物品 · DockKit"
        }
    }

    private var localizedAutoZoomTitle: String {
        switch viewModel.language.resolved {
        case .en: return "Auto Zoom"
        case .ja: return "自動ズーム"
        case .ko: return "자동 줌"
        default: return "自動變焦"
        }
    }

    private var subjectTrackerStatusRow: some View {
        let isTrackEnabled = viewModel.subjectTracker.isEnabled
        let isAutoZoomOn = viewModel.subjectTracker.autoZoomEnabled
        let fg: Color = isTrackEnabled ? .black : .white
        let bg: Color = isTrackEnabled ? CameraDuoTokens.accent : Color.white.opacity(0.16)
        let zoomFg: Color = isAutoZoomOn ? .black : .white.opacity(0.82)
        let zoomBg: Color = isAutoZoomOn ? .yellow : Color.white.opacity(0.14)
        return HStack(spacing: CameraDuoTokens.Spacing.xs) {
            Button {
                viewModel.toggleSubjectTracker()
            } label: {
                Text(isTrackEnabled ? "\(localizedTrackerTabTitle) ON" : "\(localizedTrackerTabTitle) OFF")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(fg)
                    .padding(.horizontal, 9)
                    .frame(minWidth: 54, minHeight: 26)
                    .background(bg, in: Capsule())
                    .frame(minHeight: CameraDuoTokens.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("subjectTrackerMasterToggle")
            .accessibilityLabel("Subject tracking")
            .accessibilityValue(isTrackEnabled ? "On" : "Off")
            .accessibilityAddTraits(isTrackEnabled ? [.isSelected] : [])

            if let target = viewModel.subjectTracker.activeTarget {
                let followText: String = {
                    if let cmd = viewModel.subjectTracker.lastFollowCommand,
                       viewModel.subjectTracker.autoFollowDockKit,
                       viewModel.dockKitState.isDocked {
                        if cmd.isCentered {
                            return viewModel.language.resolved == .en ? "Gimbal OK" : "雲台置中"
                        }
                        return String(format: "雲台 %.0f°/s", cmd.panVelocityDegPerSec)
                    }
                    return viewModel.language.resolved == .en ? "Locked" : "鎖定追焦"
                }()
                let regionTitle = target.regionKind.localizedName(for: viewModel.language)
                Text("\(regionTitle) · \(followText)")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(CameraDuoTokens.accent)
                    .lineLimit(1)
            } else {
                Text(localizedTrackerHintLine)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)

            // Opt-in tracking Auto-Zoom pill (default OFF)
            Button {
                viewModel.toggleSubjectAutoZoom()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "plus.magnifyingglass")
                        .font(.system(size: 10, weight: .bold))
                    Text(localizedAutoZoomTitle)
                        .font(.caption2.weight(.bold))
                }
                .foregroundStyle(zoomFg)
                .padding(.horizontal, 8)
                .frame(minHeight: 26)
                .background(zoomBg, in: Capsule())
                .frame(minHeight: CameraDuoTokens.minTouchTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("trackAutoZoomToggle")
            .accessibilityLabel("Auto zoom during tracking")
            .accessibilityValue(isAutoZoomOn ? "On" : "Off")
            .accessibilityAddTraits(isAutoZoomOn ? [.isSelected] : [])
        }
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

    // MARK: - Bottom Shutter Deck (Apple iOS 26 Native Camera 1:1 Outermost Chrome)

    private var bottomShutterDeck: some View {
        let isPaused = viewModel.sessionController.phase.isPaused
        let isSessionActive = viewModel.sessionController.phase.isRecordingOrPaused
        let showPauseAndPhotoButtons = isSessionActive && !viewModel.isQuickTakeRecording

        return VStack(spacing: 10) {
            // Row 1 (fixed 76pt) — Apple iOS 26 Native Camera Shutter Row:
            // - Idle: [MF Focus Circle (48×48)] · (Shutter 76×76) · [Pro Tools Circle (48×48)]
            // - Recording / Paused: [Pause/Resume (50×50)] · (Stop 76×76) · [Still Spatial Photo (50×50)]
            HStack(alignment: .center) {
                if showPauseAndPhotoButtons {
                    pauseResumeButton
                } else {
                    quickFocusLockButton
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

            // Row 2 (fixed 52pt) — Apple iOS 26 Native Camera Bottom Row:
            // - Idle: [Round 46×46 Thumbnail] · [ 空間影片 | 空間照片 ] Liquid Glass Pill · [Timer 46×46 Circle]
            // - Recording / Paused: mode switcher strictly hidden & locked, keeps exact 52pt height!
            ZStack {
                if !isSessionActive {
                    // Use spacing: 0 with explicit Spacers so 3D Spatial mode ("空間影片") NEVER overflows
                    // 345pt inner deck width and pushes cornerPreviewButton / quickTimerButton flush to screen edges!
                    HStack(spacing: 0) {
                        cornerPreviewButton
                        Spacer(minLength: 6)
                        nativeCameraModePill
                        Spacer(minLength: 6)
                        quickTimerButton
                    }
                } else {
                    Text(
                        isPaused
                            ? viewModel.t(.hintRecordingPaused)
                            : (viewModel.isQuickTakeRecording ? viewModel.t(.hintQuickTakeRelease) : viewModel.t(.hintRecordingActive))
                    )
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                }
            }
            .frame(height: 48)
        }
        .padding(.horizontal, CameraDuoTokens.Spacing.sm)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .frame(height: Self.fixedBottomDeckHeight)
        .background {
            LinearGradient(
                colors: [Color.black.opacity(0.0), Color.black.opacity(0.68), Color.black.opacity(0.88)],
                startPoint: .top,
                endPoint: .bottom
            )
            .padding(.horizontal, -CameraDuoTokens.Spacing.md)
            .ignoresSafeArea(edges: .bottom)
            .contentShape(Rectangle())
            .onTapGesture { } // Absorb taps on bottom dock so focus reticle never pops behind shutter/mode bar
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bottomShutterDeck")
    }

    /// Apple iOS 26 Native Camera-style floating Liquid Glass mode carousel:
    /// Outer capsule is compact (exact 3 elements wide), dead-center glass selection pill is 1 element wide,
    /// and the mode labels (`影片` / `照片` or `空間影片` / `空間照片`) glide 1:1 with finger drag or viewfinder swipe!
    private var nativeCameraModePill: some View {
        let isSpatial3D = viewModel.sessionController.isCapturingSpatial3D
        let restingProgress: CGFloat = viewModel.viewfinderTools.mediaKind == .spatialVideo ? 0.0 : 1.0
        let activeProgress: CGFloat = modeInteractiveProgress ?? restingProgress
        let isDraggingPill = (modeInteractiveProgress != nil)
        // Exact 3-element outer capsule width, 1-element centered selection pill width (1:1 Apple iOS 26 Camera!).
        // Sized cleanly (202pt in 3D / 178pt in 2D) so Row 2 always stays well inside 345pt with generous edge margins!
        let itemWidth: CGFloat = isSpatial3D ? 66 : 58
        let pillTotalWidth: CGFloat = itemWidth * 3 + 4
        let stripOffsetX = (0.5 - activeProgress) * itemWidth

        return ZStack {
            // Fixed dead-center Apple iOS 26 Liquid Glass selection pill (1 element wide, directly below shutter!)
            Color.clear
                .frame(width: itemWidth, height: 36)
                .liquidGlassCapsule(
                    tint: Color.white.opacity(isDraggingPill ? 0.16 : 0.08),
                    interactive: true,
                    fallbackFill: Color.white.opacity(isDraggingPill ? 0.22 : 0.16)
                )
                .overlay(
                    Capsule()
                        .stroke(Color.white.opacity(isDraggingPill ? 0.36 : 0.22), lineWidth: 0.75)
                )
                .scaleEffect(x: isDraggingPill ? 1.04 : 1.0, y: isDraggingPill ? 0.96 : 1.0)
                .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.82), value: isDraggingPill)
                .allowsHitTesting(false)

            // Continuously sliding mode label track centered under the fixed 1-element Liquid Glass indicator.
            // Uses pure Text labels (ZERO child Button competition!) + unified DragGesture(minimumDistance: 0)
            // with LIVE mode commit as you cross center so releasing your finger can NEVER snap back!
            HStack(spacing: 0) {
                ForEach(Array(CaptureMediaKind.allCases.enumerated()), id: \.element.id) { idx, kind in
                    let selected = viewModel.viewfinderTools.mediaKind == kind
                    let proximity = max(0.0, 1.0 - abs(activeProgress - CGFloat(idx)))
                    let modeLabel: String = {
                        if kind == .spatialPhoto {
                            return isSpatial3D ? viewModel.t(.modeSpatialPhoto) : viewModel.t(.modeStandardPhoto)
                        } else {
                            return isSpatial3D ? viewModel.t(.modeSpatialVideo) : viewModel.t(.modeStandardVideo)
                        }
                    }()
                    Text(modeLabel)
                        .font(.subheadline.weight(proximity > 0.5 ? .semibold : .medium))
                        .foregroundStyle(proximity > 0.5 ? Color.yellow : Color.white.opacity(0.68 + 0.24 * proximity))
                        .lineLimit(1)
                        .minimumScaleFactor(0.76)
                        .frame(width: itemWidth, height: 36)
                        .contentShape(Rectangle())
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(kind.accessibilityName)
                        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : [.isButton])
                        .accessibilityAction(.default) {
                            guard !viewModel.sessionController.phase.isRecordingOrPaused else { return }
                            UISelectionFeedbackGenerator().selectionChanged()
                            withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.84)) {
                                viewModel.viewfinderTools.mediaKind = kind
                                modeInteractiveProgress = nil
                                modeDragStartProgress = nil
                            }
                        }
                }
            }
            .offset(x: stripOffsetX)
            .animation(
                reduceMotion || isDraggingPill
                    ? nil
                    : .spring(response: 0.28, dampingFraction: 0.84),
                value: activeProgress
            )
        }
        .frame(width: pillTotalWidth, height: 44)
        .liquidGlassCapsule(
            tint: Color.black.opacity(0.32),
            interactive: false,
            fallbackFill: Color.black.opacity(0.46)
        )
        .clipShape(Capsule())
        .contentShape(Capsule())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    guard !viewModel.sessionController.phase.isRecordingOrPaused else { return }
                    if modeDragStartProgress == nil {
                        modeDragStartProgress = restingProgress
                    }
                    guard abs(value.translation.width) >= 5, let startProgress = modeDragStartProgress else { return }
                    // Natural 1:1 scroll-wheel direction anchored to `startProgress`:
                    // drag left pulls Photo (1.0) into dead-center; drag right pulls Video (0.0) into dead-center.
                    let deltaProgress = -value.translation.width / max(40, itemWidth)
                    let nextProgress = rubberBandUnitProgress(startProgress + deltaProgress)
                    modeInteractiveProgress = nextProgress
                    // LIVE COMMIT the instant the target label enters the center Liquid Glass pill!
                    // Shutter & top badges update immediately while dragging — releasing NEVER snaps back!
                    let liveTarget: CaptureMediaKind = nextProgress >= 0.5 ? .spatialPhoto : .spatialVideo
                    if viewModel.viewfinderTools.mediaKind != liveTarget {
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                            viewModel.viewfinderTools.mediaKind = liveTarget
                        }
                    }
                }
                .onEnded { value in
                    let startProgress = modeDragStartProgress ?? restingProgress
                    let wasTap = abs(value.translation.width) < 8 && abs(value.translation.height) < 8
                    modeDragStartProgress = nil

                    guard !viewModel.sessionController.phase.isRecordingOrPaused else {
                        modeInteractiveProgress = nil
                        return
                    }

                    let target: CaptureMediaKind
                    if wasTap {
                        // Tap on left or right side of the pill selects the tapped mode directly
                        let dxFromCenter = value.location.x - (pillTotalWidth / 2.0)
                        if dxFromCenter > itemWidth * 0.30 {
                            target = .spatialPhoto
                        } else if dxFromCenter < -itemWidth * 0.30 {
                            target = .spatialVideo
                        } else {
                            target = viewModel.viewfinderTools.mediaKind
                        }
                    } else {
                        let current = modeInteractiveProgress ?? startProgress
                        let projected = startProgress - (value.predictedEndTranslation.width / max(40, itemWidth))
                        if startProgress < 0.5 {
                            target = (current > 0.25 || projected > 0.35) ? .spatialPhoto : .spatialVideo
                        } else {
                            target = (current < 0.75 || projected < 0.65) ? .spatialVideo : .spatialPhoto
                        }
                    }

                    if viewModel.viewfinderTools.mediaKind != target {
                        UISelectionFeedbackGenerator().selectionChanged()
                    }
                    withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.84)) {
                        viewModel.viewfinderTools.mediaKind = target
                        modeInteractiveProgress = nil
                    }
                }
        )
    }

    /// Left shutter-row 48×48 circle mirroring Apple iOS 26 Camera's `[f]` circle: 1-tap Manual Focus Lock.
    private var quickFocusLockButton: some View {
        let locked = viewModel.viewfinderTools.isFocusLocked
        return HUDTooltipButton(
            action: {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                viewModel.toggleFocusLock()
            },
            onLongPress: {
                showHUDTooltip(localizedTooltip(
                    icon: locked ? "lock.fill" : "camera.metering.center.weighted",
                    zhTitle: "固定焦距鎖定（MF）",
                    zhDetail: "點擊鎖定或解除固定對焦距離，防止前景障礙或背景干擾造成拉風箱。",
                    enTitle: "Manual Focus Lock (MF)",
                    enDetail: "Tap to lock or unlock lens focus distance to prevent focus hunting."
                ))
            }
        ) {
            Image(systemName: locked ? "lock.fill" : "camera.metering.center.weighted")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(locked ? Color.yellow : Color.white)
                .rotationEffect(hudRotation)
                .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                .frame(width: 48, height: 48)
                .fixedSize()
                .liquidGlassCircle(
                    tint: locked ? Color.yellow.opacity(0.26) : nil,
                    interactive: true
                )
        }
        .accessibilityIdentifier("quickFocusLockButton")
        .accessibilityLabel(locked ? "Unlock fixed focus" : "Lock fixed focus")
        .accessibilityValue(locked ? viewModel.viewfinderTools.formattedFocusDistance : "Auto")
    }

    /// Right bottom-row 46×46 circle mirroring Apple iOS 26 Camera's bottom-right circle: 1-tap Self-Timer (`Off / 3s / 10s`).
    private var quickTimerButton: some View {
        let timer = viewModel.viewfinderTools.timerOption
        let active = timer != .off
        return HUDTooltipButton(
            action: {
                UISelectionFeedbackGenerator().selectionChanged()
                viewModel.viewfinderTools.cycleTimer()
            },
            onLongPress: {
                showHUDTooltip(localizedTooltip(
                    icon: "timer",
                    zhTitle: "倒數快門計時器（\(timer.label)）",
                    zhDetail: "點擊切換關閉、3 秒或 10 秒倒數自動開拍，適合上架雲台後遠距入鏡。",
                    enTitle: "Self-Timer (\(timer.label))",
                    enDetail: "Tap to cycle Off, 3s, or 10s shutter countdown before recording or shooting."
                ))
            }
        ) {
            Group {
                if active {
                    Text(timer.label)
                        .font(.system(size: 13, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Color.yellow)
                } else {
                    Image(systemName: "timer")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .rotationEffect(hudRotation)
            .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
            .frame(width: 46, height: 46)
            .fixedSize()
            .liquidGlassCircle(
                tint: active ? Color.yellow.opacity(0.24) : nil,
                interactive: true
            )
        }
        .accessibilityIdentifier("quickTimerButton")
        .accessibilityLabel("Shutter timer")
        .accessibilityValue(timer.label)
        .accessibilityHint("Tap to cycle self-timer between off, 3 seconds, and 10 seconds")
    }

    /// Apple iOS 18+/26 Native Camera-style Pause / Resume button (`50×50` 1:1 circle — zero rotation clip).
    private var pauseResumeButton: some View {
        let isPaused = viewModel.sessionController.phase.isPaused
        return HUDTooltipButton(
            action: {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                viewModel.togglePauseRecording()
            },
            onLongPress: {
                showHUDTooltip(localizedTooltip(
                    icon: isPaused ? "play.fill" : "pause.fill",
                    zhTitle: isPaused ? "繼續錄影" : "暫停錄影",
                    zhDetail: "暫停與續錄會無縫寫入同一支 MV-HEVC 空間影片並自動補入關鍵幀。",
                    enTitle: isPaused ? "Resume Recording" : "Pause Recording",
                    enDetail: "Pauses and resumes cleanly into the same MV-HEVC spatial clip with IDR keyframe sync."
                ))
            }
        ) {
            ZStack {
                if isPaused {
                    Image(systemName: "play.fill")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Color.yellow)
                        .offset(x: 1.5)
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
                tint: isPaused ? Color.yellow.opacity(0.24) : nil,
                interactive: true
            )
        }
        .accessibilityIdentifier("pauseResumeRecordingButton")
        .accessibilityLabel(isPaused ? "Resume spatial video recording" : "Pause spatial video recording")
    }

    /// Apple Camera-style secondary white shutter button for capturing verified StereoPair HEIC Spatial Photos
    /// BOTH during active recording AND while paused (exceeding Apple Native Camera!).
    private var inRecordingSpatialPhotoButton: some View {
        HUDTooltipButton(
            action: {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                viewModel.captureSpatialPhoto()
            },
            onLongPress: {
                showHUDTooltip(localizedTooltip(
                    icon: "camera.fill",
                    zhTitle: "錄中拍 3D 空間照",
                    zhDetail: "錄影或暫停途中零掉幀直接擷取一張 StereoPair 空間照片。",
                    enTitle: "In-Recording Spatial Photo",
                    enDetail: "Snaps a zero-drop StereoPair 3D HEIC photo while recording or paused."
                ))
            }
        ) {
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
            || viewModel.cinemaControls.hasActiveOverrides
            || viewModel.subjectTracker.isEnabled
        return HUDTooltipButton(
            action: {
                viewModel.registerViewfinderUserInteraction()
                if reduceMotion {
                    showProToolsDrawer.toggle()
                } else {
                    withAnimation(.easeOut(duration: 0.2)) {
                        showProToolsDrawer.toggle()
                    }
                }
            },
            onLongPress: {
                showHUDTooltip(localizedTooltip(
                    icon: "circle.grid.2x2.fill",
                    zhTitle: "專業工具列（PRO / CINE / 追蹤）",
                    zhDetail: "展開曝光 EV、斑馬紋、峰值對焦、電影快門角度／Apple Log 與電影級主體追蹤設定。",
                    enTitle: "Pro Tools Drawer (PRO / CINE / Track)",
                    enDetail: "Opens EV bias, Zebra, Focus Peaking, Cinema shutter/Apple Log, and Cinematic tracking controls."
                ))
            }
        ) {
            Image(systemName: showProToolsDrawer ? "xmark" : "circle.grid.2x2.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(showProToolsDrawer || hasActiveAssist ? Color.yellow : Color.white)
                .rotationEffect(hudRotation)
                .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                .frame(width: 48, height: 48)
                .fixedSize()
                .liquidGlassCircle(
                    tint: showProToolsDrawer || hasActiveAssist ? Color.yellow.opacity(0.26) : nil,
                    interactive: true
                )
                .overlay(
                    Circle()
                        .stroke(showProToolsDrawer || hasActiveAssist ? Color.yellow.opacity(0.85) : Color.clear, lineWidth: 1.5)
                )
        }
        .accessibilityLabel("Pro camera tools")
        .accessibilityValue(showProToolsDrawer ? "Expanded" : "Collapsed")
        .accessibilityHint("Toggle exposure bias, torch, timer, zebra, and focus peaking controls")
    }

    private var warningStack: some View {
        VStack(alignment: .leading, spacing: CameraDuoTokens.Spacing.xxs) {
            ForEach(Array(viewModel.sessionController.warnings).sorted(by: { $0.rawValue < $1.rawValue }), id: \.self) { warning in
                HStack(alignment: .top, spacing: CameraDuoTokens.Spacing.xs) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                        .accessibilityHidden(true)
                    Text(warning.localizedMessage(in: viewModel.language))
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(viewModel.spatialSafetyAlerts, id: \.self) { alert in
                HStack(alignment: .top, spacing: CameraDuoTokens.Spacing.xs) {
                    Image(systemName: "visionpro")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text(alert.localizedBanner(for: viewModel.language))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(CameraDuoTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlassPanel(cornerRadius: CameraDuoTokens.Radius.control, tint: Color.yellow.opacity(0.18))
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
            .padding(.horizontal, CameraDuoTokens.Spacing.sm)
            .padding(.vertical, CameraDuoTokens.Spacing.xs)
            .frame(minHeight: CameraDuoTokens.minTouchTarget)
            .liquidGlassControl(active: isSelected)
        }
        .buttonStyle(.plain)
        .disabled(viewModel.sessionController.phase.isRecording)
        .accessibilityLabel("\(preset.name), \(preset.route.displayName), \(preset.hdrMode.label)")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    /// Apple iOS 26 Native Camera-style circular bottom-left preview thumbnail of the latest captured
    /// Spatial Photo (.heic) or Spatial Video (.mov).
    /// - Tap with latest capture -> instant preview (with 1-tap jump to full Spatial Library)
    /// - Tap without recent capture -> opens Spatial Library directly
    /// - Long-press -> quick menu for Library / latest media
    private var cornerPreviewButton: some View {
        Button {
            if let latest = viewModel.latestCapturedMedia {
                presentedCapturedMedia = latest
            } else {
                onOpenSheet(.library)
            }
        } label: {
            ZStack(alignment: .bottomTrailing) {
                if let thumb = viewModel.latestCapturedMedia?.thumbnail {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                        .rotationEffect(hudRotation)
                        .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                        .frame(width: 46, height: 46)
                        .clipShape(Circle())
                        .overlay(
                            Circle()
                                .stroke(Color.white.opacity(0.65), lineWidth: 1.5)
                        )
                } else {
                    Circle()
                        .fill(Color.white.opacity(0.10))
                        .frame(width: 46, height: 46)
                        .overlay(
                            Image(systemName: viewModel.recordedClips.isEmpty ? "photo.on.rectangle" : "film.stack")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(.secondary)
                                .rotationEffect(hudRotation)
                                .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                        )
                        .overlay(
                            Circle()
                                .stroke(Color.white.opacity(0.22), lineWidth: 1)
                        )
                }

                if let latest = viewModel.latestCapturedMedia {
                    Image(systemName: latest.isVideo ? "play.fill" : "visionpro")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .rotationEffect(hudRotation)
                        .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                        .padding(3.5)
                        .background(Color.black.opacity(0.70), in: Circle())
                } else if !viewModel.recordedClips.isEmpty {
                    Text("\(viewModel.recordedClips.count)")
                        .font(.system(size: 9, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                        .rotationEffect(hudRotation)
                        .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1.5)
                        .background(Color.black.opacity(0.75), in: Capsule())
                }
            }
            .frame(width: 46, height: 46)
            .fixedSize()
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                onOpenSheet(.library)
            } label: {
                Label(viewModel.t(.tabLibrary), systemImage: "film.stack")
            }
            if let latest = viewModel.latestCapturedMedia {
                Button {
                    presentedCapturedMedia = latest
                } label: {
                    Label(latest.isVideo ? viewModel.t(.previewVideoTitle) : viewModel.t(.previewPhotoTitle), systemImage: latest.isVideo ? "play.circle" : "photo")
                }
            }
        }
        .accessibilityLabel(viewModel.latestCapturedMedia == nil ? "Open Spatial Library" : "View latest captured spatial media")
        .accessibilityHint("Tap to preview latest media or open Spatial Library")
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
        let dotColor: Color = isPaused ? .yellow : CameraDuoTokens.tallyRed
        let text = formatTime(viewModel.elapsedDisplay)

        // Anchored rock-steady at the top edge once recording starts — never rotates or flips shape mid-take!
        return HStack(spacing: 6) {
            if isPaused {
                Image(systemName: "pause.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.yellow)
                    .accessibilityHidden(true)
            } else {
                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(.subheadline.monospacedDigit().weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
        .fixedSize()
        .liquidGlassCapsule(
            tint: dotColor.opacity(isPaused ? 0.48 : 0.72),
            interactive: false,
            fallbackFill: dotColor.opacity(0.65)
        )
        .accessibilityIdentifier("hudRecordingTimer")
        .accessibilityLabel("Recording duration \(formatTime(viewModel.elapsedDisplay))")
    }

    private var shutterButton: some View {
        let isPhoto = viewModel.viewfinderTools.mediaKind == .spatialPhoto
        let isSessionActive = viewModel.sessionController.phase.isRecordingOrPaused
        let canStart = viewModel.sessionController.canStartRecording
        let isSpatial3D = viewModel.sessionController.isCapturingSpatial3D

        return Group {
            if isPhoto && !isSessionActive {
                // Photo shutter with persistent Hold-to-Record (Landscape 1× -> 3D Spatial, Portrait/Zoomed -> 2D):
                // - Quick tap -> HEIC Photo saved to Photos / Google Photos
                // - Press & hold (>= 0.32s) -> enters FULL continuous video recording (does NOT stop on release,
                //   unlocking Pause/Resume and in-recording/in-pause Still Photo immediately!)
                ZStack {
                    Circle()
                        .stroke(isSpatial3D ? CameraDuoTokens.accent : Color.white, lineWidth: 3.5)
                        .frame(width: 68, height: 68)
                    Circle()
                        .fill(Color.white)
                        .frame(width: isPressingPhotoShutter ? 48 : 54, height: isPressingPhotoShutter ? 48 : 54)
                    Image(systemName: isSpatial3D ? "visionpro.fill" : "camera.fill")
                        .font(.system(size: isSpatial3D ? 19 : 18, weight: .semibold))
                        .foregroundStyle(.black.opacity(0.76))
                        .rotationEffect(hudRotation)
                        .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                }
                .frame(width: 76, height: 76)
                .contentShape(Circle())
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isPressingPhotoShutter)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            guard !isPressingPhotoShutter, !didStartHoldRecording else { return }
                            isPressingPhotoShutter = true
                            quickTakeHoldTask?.cancel()
                            quickTakeHoldTask = Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 320_000_000)
                                guard !Task.isCancelled, isPressingPhotoShutter else { return }
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                didStartHoldRecording = true
                                isPressingPhotoShutter = false
                                viewModel.startRecording()
                            }
                        }
                        .onEnded { _ in
                            quickTakeHoldTask?.cancel()
                            quickTakeHoldTask = nil
                            let startedVideo = didStartHoldRecording
                            let wasPressing = isPressingPhotoShutter
                            didStartHoldRecording = false
                            isPressingPhotoShutter = false
                            // Releasing after Hold-to-Record keeps recording running (with Pause & Still Photo)!
                            guard !startedVideo, wasPressing else { return }
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            viewModel.triggerPrimaryShutter()
                        }
                )
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("Capture spatial photo")
                .accessibilityHint("Tap for Photo, or press and hold to start continuous Video recording with Pause and Still Photo")
            } else {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    if reduceMotion {
                        viewModel.triggerPrimaryShutter()
                    } else {
                        withAnimation(.easeOut(duration: 0.2)) {
                            viewModel.triggerPrimaryShutter()
                        }
                    }
                } label: {
                    let isActivelyRecording = viewModel.sessionController.phase.isRecording
                    let isPaused = viewModel.sessionController.phase.isPaused
                    ZStack {
                        Circle()
                            .stroke(
                                isActivelyRecording
                                    ? CameraDuoTokens.tallyRed.opacity(0.95)
                                    : (isPaused
                                        ? Color.yellow.opacity(0.90)
                                        : (isSpatial3D ? CameraDuoTokens.accent : Color.white)),
                                lineWidth: 3.5
                            )
                            .frame(width: 68, height: 68)
                        RoundedRectangle(cornerRadius: isSessionActive ? 8 : 27, style: .continuous)
                            .fill(
                                isActivelyRecording
                                    ? CameraDuoTokens.tallyRed
                                    : (isPaused ? Color.white.opacity(0.90) : (canStart ? Color.white : Color.secondary))
                            )
                            .frame(width: isSessionActive ? 28 : 54, height: isSessionActive ? 28 : 54)
                        if !isSessionActive {
                            Image(systemName: isSpatial3D ? "visionpro.fill" : "video.fill")
                                .font(.system(size: isSpatial3D ? 19 : 18, weight: .semibold))
                                .foregroundStyle(.black.opacity(canStart ? 0.76 : 0.42))
                                .rotationEffect(hudRotation)
                                .animation(hudRotationAnimation, value: viewModel.hudControlRotationDegrees)
                        }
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
        case .critical: return .orange
        }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

/// Zero-conflict HUD button: quick taps execute immediately while holding (>= 0.40s) pops a non-intrusive
/// Liquid Glass tooltip banner and cancels the inner Button touch so long-press discovery never triggers side effects.
private struct HUDTooltipButton<Label: View>: View {
    let action: () -> Void
    let onLongPress: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var didFireLongPress = false

    var body: some View {
        Button {
            if didFireLongPress {
                didFireLongPress = false
                return
            }
            action()
        } label: {
            label()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45)
                .onEnded { _ in
                    didFireLongPress = true
                    onLongPress()
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        didFireLongPress = false
                    }
                }
        )
    }
}

/// Native Camera-style full preview sheet presented when tapping the bottom-left corner thumbnail.
/// Plays real MV-HEVC Spatial Videos via `VideoPlayer` or displays real StereoPair HEIC Spatial Photos
/// with 1-tap Photos save, ShareLink, and built-in 3D Viewer access.
private struct CapturedMediaViewerSheet: View {
    let media: LatestCapturedMedia
    var onOpenLibrary: (() -> Void)? = nil
    @EnvironmentObject private var viewModel: SpatialCameraViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var show3DViewer = false

    var body: some View {
        NavigationStack {
            VStack(spacing: CameraDuoTokens.Spacing.md) {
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
                .clipShape(RoundedRectangle(cornerRadius: CameraDuoTokens.Radius.panel, style: .continuous))

                VStack(alignment: .leading, spacing: CameraDuoTokens.Spacing.xs) {
                    Label(media.verificationBadge, systemImage: "visionpro")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(CameraDuoTokens.accent)

                    Text(media.url.lastPathComponent)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    HStack(spacing: CameraDuoTokens.Spacing.xs) {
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
                .padding(CameraDuoTokens.Spacing.md)
                .liquidGlassPanel()
            }
            .padding(CameraDuoTokens.Spacing.md)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(media.isVideo ? viewModel.t(.previewVideoTitle) : viewModel.t(.previewPhotoTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let onOpenLibrary {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            onOpenLibrary()
                        } label: {
                            Label(viewModel.t(.tabLibrary), systemImage: "film.stack")
                        }
                        .minimumTouchTarget()
                    }
                }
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

/// Isolated lightweight tracking reticle overlay observing ONLY `TrackingOverlayStore`
/// so 15–25 Hz moving bounding boxes NEVER re-render `CameraStudioView`'s Liquid Glass buttons or HUD!
private struct SubjectTrackingBoxesOverlayView: View {
    @ObservedObject var store: TrackingOverlayStore
    let size: CGSize
    let language: CameraDuoLanguage
    let reduceMotion: Bool

    private var localizedTrackingFollowLabel: String {
        switch language.resolved {
        case .en: return "Tracking"
        case .ja: return "追尾中"
        case .ko: return "추적 중"
        default: return "跟隨中"
        }
    }

    private var localizedSearchingLabel: String {
        switch language.resolved {
        case .en: return "Searching"
        case .ja: return "探索中"
        case .ko: return "탐색 중"
        default: return "搜尋中"
        }
    }

    private func subjectTrackingColor(for category: TrackableSubjectCategory) -> Color {
        switch category {
        case .face: return CameraDuoTokens.accent
        case .animal: return .green
        case .vehicle: return .orange
        case .ball: return .yellow
        }
    }

    var body: some View {
        if store.isEnabled && (!store.detectedSubjects.isEmpty || store.activeTarget != nil) {
            let activeTarget = store.activeTarget
            let activeID = activeTarget?.id
            let isUserPinned = store.isUserPinned
            let displayedSubjects: [DetectedSubject] = {
                var list = store.detectedSubjects
                if let activeTarget, !list.contains(where: { $0.id == activeTarget.id }) {
                    list.append(activeTarget)
                }
                return list
            }()
            let trackingAnim: Animation? = reduceMotion ? nil : .linear(duration: 0.05)

            ZStack(alignment: .topLeading) {
                ForEach(displayedSubjects) { subject in
                    let isLocked = subject.id == activeID
                    let isPinnedActive = isLocked && isUserPinned
                    let isReacquiringGhost = isPinnedActive && store.isReacquiring
                    let isHintCandidate = !isUserPinned
                    let isHiddenByPin = isUserPinned && !isLocked
                    let color: Color = {
                        if isReacquiringGhost { return Color.orange.opacity(0.85) }
                        if isPinnedActive { return CameraDuoTokens.accent }
                        if subject.regionKind == .salientObject { return .white.opacity(0.85) }
                        return isLocked ? CameraDuoTokens.accent : subjectTrackingColor(for: subject.category)
                    }()
                    let boxW = max(48, CGFloat(subject.boundingBox.width) * size.width)
                    let boxH = max(48, CGFloat(subject.boundingBox.height) * size.height)
                    let centerX = CGFloat(subject.boundingBox.center.x) * size.width
                    let centerY = CGFloat(subject.boundingBox.center.y) * size.height
                    let regionTitle = subject.regionKind.localizedName(for: language)
                    let pillTitle: String = {
                        if isReacquiringGhost { return "\(localizedSearchingLabel) · \(regionTitle)" }
                        if isPinnedActive { return "\(localizedTrackingFollowLabel) · \(regionTitle)" }
                        return regionTitle
                    }()
                    let boxAccessibilityID: String = {
                        if isPinnedActive { return "pinnedTrackingReticle" }
                        switch subject.regionKind {
                        case .humanFace: return "trackedSubjectBox_face"
                        case .humanBody: return "trackedSubjectBox_human_body"
                        case .animalFace: return "trackedSubjectBox_animal_face"
                        case .animalBody: return "trackedSubjectBox_animal"
                        case .vehicle: return "trackedSubjectBox_vehicle"
                        case .ball: return "trackedSubjectBox_ball"
                        case .salientObject: return "trackedSubjectBox_object"
                        case .customPoint: return "trackedSubjectBox_target"
                        }
                    }()

                    ZStack(alignment: .top) {
                        ZStack {
                            if isHintCandidate || isReacquiringGhost {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(
                                        color.opacity(isReacquiringGhost ? 0.65 : 0.78),
                                        style: StrokeStyle(lineWidth: isReacquiringGhost ? 1.8 : 1.4, lineCap: .round, dash: [6, 4])
                                    )
                                    .frame(width: boxW, height: boxH)
                            } else {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(color, lineWidth: 2.5)
                                    .frame(width: boxW, height: boxH)
                            }

                            if isPinnedActive && !isReacquiringGhost {
                                VStack {
                                    Rectangle().fill(color).frame(width: 2, height: 6)
                                    Spacer()
                                    Rectangle().fill(color).frame(width: 2, height: 6)
                                }
                                .frame(height: boxH)
                                HStack {
                                    Rectangle().fill(color).frame(width: 6, height: 2)
                                    Spacer()
                                    Rectangle().fill(color).frame(width: 6, height: 2)
                                }
                                .frame(width: boxW)
                                Circle()
                                    .fill(color.opacity(0.9))
                                    .frame(width: 4, height: 4)
                            }
                        }
                        .allowsHitTesting(false)

                        HStack(spacing: 4) {
                            Image(systemName: isPinnedActive ? subject.regionKind.systemImage : "plus.viewfinder")
                                .font(.caption2.weight(.bold))
                            Text(pillTitle)
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .lineLimit(1)
                        }
                        .foregroundStyle((isPinnedActive && !isReacquiringGhost) ? Color.black : Color.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            isReacquiringGhost
                                ? Color.black.opacity(0.65)
                                : (isPinnedActive ? CameraDuoTokens.accent : Color.black.opacity(0.55)),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .stroke((isPinnedActive && !isReacquiringGhost) ? Color.clear : color.opacity(0.75), lineWidth: 0.75)
                        )
                        .offset(y: -30)
                        .allowsHitTesting(false)
                    }
                    .frame(width: boxW, height: boxH)
                    .position(x: centerX, y: centerY)
                    .opacity(isHiddenByPin ? 0.0 : (isReacquiringGhost ? 0.55 : 1.0))
                    .animation(trackingAnim, value: subject.boundingBox)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isHiddenByPin)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier(boxAccessibilityID)
                    .accessibilityLabel(isPinnedActive ? "Pinned follow target: \(regionTitle)" : "Tap to follow \(regionTitle)")
                    .accessibilityValue(subject.regionKind.rawValue)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// Ultra-low-power OLED Always-On horizontal Slide-to-Unlock capsule for Locked Dark-Screen Mode.
/// - Zero continuous 60/120Hz animations when idle so LTPO ProMotion drops to 1Hz/10Hz.
/// - Dragging strictly along the local horizontal axis past `DarkScreenLockPolicy.unlockThreshold` (82%)
///   fires a latch haptic tick and unlocks on release; partial drags spring smoothly back to `0`.
private struct DarkScreenSlideToUnlockTrack: View {
    let hintText: String
    let boostOpacity: Bool
    let onUnlock: () -> Void

    private let trackWidth: CGFloat = 224
    private let trackHeight: CGFloat = 50
    private let thumbSize: CGFloat = 42
    private let inset: CGFloat = 4

    @State private var dragOffsetX: CGFloat = 0
    @State private var isDragging: Bool = false
    @State private var crossedThreshold: Bool = false

    private var maxTravel: CGFloat {
        trackWidth - thumbSize - inset * 2
    }

    private var progress: Double {
        DarkScreenLockPolicy.normalizedProgress(
            translationX: Double(dragOffsetX),
            maxTravel: Double(maxTravel)
        )
    }

    var body: some View {
        let activeHighlight = isDragging || boostOpacity
        let borderOpacity: Double = crossedThreshold ? 0.72 : (activeHighlight ? 0.44 : 0.24)
        let labelOpacity: Double = max(0.0, (activeHighlight ? 0.68 : 0.34) * (1.0 - progress * 1.4))

        ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.white.opacity(activeHighlight ? 0.08 : 0.04))
                .overlay(
                    Capsule()
                        .stroke(
                            crossedThreshold
                                ? CameraDuoTokens.accent.opacity(borderOpacity)
                                : Color.white.opacity(borderOpacity),
                            lineWidth: 1.1
                        )
                )

            // Progress trail expanding behind the lock knob
            if dragOffsetX > 1 {
                Capsule()
                    .fill(
                        crossedThreshold
                            ? CameraDuoTokens.accent.opacity(0.32)
                            : Color.white.opacity(0.14)
                    )
                    .frame(width: min(trackWidth, thumbSize + inset * 2 + dragOffsetX), height: trackHeight)
            }

            // Dim centered hint label + double chevrons
            HStack(spacing: 5) {
                Text(hintText)
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
                Image(systemName: "chevron.right.2")
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(Color.white.opacity(labelOpacity))
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.leading, thumbSize * 0.55)
            .allowsHitTesting(false)

            // Draggable lock thumb
            ZStack {
                Circle()
                    .fill(
                        crossedThreshold
                            ? CameraDuoTokens.accent.opacity(0.88)
                            : Color.white.opacity(activeHighlight ? 0.24 : 0.14)
                    )
                    .overlay(
                        Circle()
                            .stroke(
                                crossedThreshold
                                    ? CameraDuoTokens.accent
                                    : Color.white.opacity(activeHighlight ? 0.55 : 0.32),
                                lineWidth: 1.1
                            )
                    )
                Image(systemName: crossedThreshold ? "lock.open.fill" : "lock.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(crossedThreshold ? Color.black : Color.white.opacity(activeHighlight ? 0.90 : 0.62))
            }
            .frame(width: thumbSize, height: thumbSize)
            .offset(x: inset + dragOffsetX)
        }
        .frame(width: trackWidth, height: trackHeight)
        .contentShape(Capsule())
        .highPriorityGesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .local)
                .onChanged { value in
                    if !isDragging {
                        isDragging = true
                    }
                    let clamped = min(max(value.translation.width, 0), maxTravel)
                    dragOffsetX = clamped
                    let nowCrossed = DarkScreenLockPolicy.shouldUnlock(
                        translationX: Double(clamped),
                        maxTravel: Double(maxTravel)
                    )
                    if nowCrossed != crossedThreshold {
                        crossedThreshold = nowCrossed
                        UIImpactFeedbackGenerator(style: nowCrossed ? .medium : .light).impactOccurred()
                    }
                }
                .onEnded { value in
                    let finalX = min(max(value.translation.width, 0), maxTravel)
                    let shouldUnlock = DarkScreenLockPolicy.shouldUnlock(
                        translationX: Double(finalX),
                        maxTravel: Double(maxTravel)
                    )
                    isDragging = false
                    if shouldUnlock {
                        dragOffsetX = maxTravel
                        onUnlock()
                    } else {
                        crossedThreshold = false
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                            dragOffsetX = 0
                        }
                    }
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("darkScreenSlideToUnlockTrack")
        .accessibilityLabel(hintText)
        .accessibilityAction(named: hintText) {
            onUnlock()
        }
    }
}
