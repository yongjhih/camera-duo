import SwiftUI

enum SpatiallyTab: String, Hashable {
    case capture
    case library
    case chat
    case optics
}

struct ContentView: View {
    @EnvironmentObject private var viewModel: SpatialCameraViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: SpatiallyTab = Self.initialTab()

    var body: some View {
        let lockToCapture = viewModel.sessionController.phase.isRecordingOrPaused
        let tabSelection = Binding<SpatiallyTab>(
            get: { lockToCapture ? .capture : selectedTab },
            set: { newTab in
                guard !viewModel.sessionController.phase.isRecordingOrPaused else { return }
                selectedTab = newTab
            }
        )
        TabView(selection: tabSelection) {
            CameraStudioView()
                .tag(SpatiallyTab.capture)
                .toolbar(lockToCapture ? .hidden : .visible, for: .tabBar)
                .tabItem {
                    Label(viewModel.t(.tabCapture), systemImage: "viewfinder")
                }

            LibraryExportView(onSwitchToCapture: { selectedTab = .capture })
                .tag(SpatiallyTab.library)
                .tabItem {
                    Label(viewModel.t(.tabLibrary), systemImage: "film.stack")
                }

            AIChatView()
                .tag(SpatiallyTab.chat)
                .tabItem {
                    Label(viewModel.t(.tabAIChat), systemImage: "sparkles")
                }

            CalibrationSettingsView()
                .tag(SpatiallyTab.optics)
                .tabItem {
                    Label(viewModel.t(.tabOptics), systemImage: "slider.horizontal.3")
                }
        }
        .onAppear {
            viewModel.setCaptureTabActive(selectedTab == .capture)
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-ui-demo-tour") {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 6_800_000_000)
                    withAnimation(.easeInOut(duration: 0.25)) {
                        selectedTab = .library
                    }
                    try? await Task.sleep(nanoseconds: 2_200_000_000)
                    withAnimation(.easeInOut(duration: 0.25)) {
                        selectedTab = .chat
                    }
                    try? await Task.sleep(nanoseconds: 2_200_000_000)
                    withAnimation(.easeInOut(duration: 0.25)) {
                        selectedTab = .optics
                    }
                }
            }
            #endif
        }
        .onChange(of: selectedTab) { _, newTab in
            viewModel.setCaptureTabActive(newTab == .capture)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                if selectedTab == .capture {
                    viewModel.resumeCameraHardwareIfNeeded()
                }
            case .background:
                viewModel.suspendCameraHardwareForPowerSaving()
            default:
                break
            }
        }
    }

    private static func initialTab() -> SpatiallyTab {
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-ui-tab"), idx + 1 < args.count {
            return SpatiallyTab(rawValue: args[idx + 1]) ?? .capture
        }
        return .capture
    }
}
