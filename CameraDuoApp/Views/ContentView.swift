import SwiftUI

enum CameraDuoSheet: String, Identifiable {
    case library
    case chat
    case optics

    var id: String { rawValue }
}

/// Full-screen camera-first root container (zero persistent bottom TabBar chrome — matching native
/// Apple Camera / Spatialify ergonomics). Secondary low-frequency surfaces (Spatial Library, AI Copilot,
/// Optics & MCP Settings) present as clean native sheets via the bottom-left thumbnail or top-right `⋯` menu.
struct ContentView: View {
    @EnvironmentObject private var viewModel: SpatialCameraViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var presentedSheet: CameraDuoSheet? = Self.initialSheet()

    var body: some View {
        CameraStudioView(onOpenSheet: { sheet in
            guard !viewModel.sessionController.phase.isRecordingOrPaused else { return }
            presentedSheet = sheet
        })
        .sheet(item: $presentedSheet) { sheet in
            switch sheet {
            case .library:
                LibraryExportView(onSwitchToCapture: { presentedSheet = nil })
            case .chat:
                AIChatView(onDismiss: { presentedSheet = nil })
            case .optics:
                CalibrationSettingsView(onDismiss: { presentedSheet = nil })
            }
        }
        .onAppear {
            viewModel.setCaptureTabActive(presentedSheet == nil)
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-ui-demo-tour") {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 6_800_000_000)
                    presentedSheet = .library
                    try? await Task.sleep(nanoseconds: 2_200_000_000)
                    presentedSheet = .chat
                    try? await Task.sleep(nanoseconds: 2_200_000_000)
                    presentedSheet = .optics
                }
            }
            #endif
        }
        .onChange(of: presentedSheet) { _, newSheet in
            viewModel.setCaptureTabActive(newSheet == nil)
        }
        .onChange(of: viewModel.sessionController.phase.isRecordingOrPaused) { _, isActive in
            if isActive && presentedSheet != nil {
                presentedSheet = nil
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                if presentedSheet == nil {
                    viewModel.resumeCameraHardwareIfNeeded()
                }
            case .background:
                if !viewModel.isBackgroundPiPEnabled || !viewModel.pipController.isArmedForBackgroundPiP {
                    viewModel.suspendCameraHardwareForPowerSaving()
                }
            default:
                break
            }
        }
    }

    private static func initialSheet() -> CameraDuoSheet? {
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-ui-tab"), idx + 1 < args.count {
            return CameraDuoSheet(rawValue: args[idx + 1])
        }
        return nil
    }
}
