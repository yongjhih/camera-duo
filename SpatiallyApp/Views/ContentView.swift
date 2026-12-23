import SwiftUI

enum SpatiallyTab: String, Hashable {
    case capture
    case library
    case chat
    case optics
}

struct ContentView: View {
    @EnvironmentObject private var viewModel: SpatialCameraViewModel
    @State private var selectedTab: SpatiallyTab = Self.initialTab()

    var body: some View {
        TabView(selection: $selectedTab) {
            CameraStudioView()
                .tag(SpatiallyTab.capture)
                .tabItem {
                    Label("Capture", systemImage: "viewfinder")
                }

            LibraryExportView(onSwitchToCapture: { selectedTab = .capture })
                .tag(SpatiallyTab.library)
                .tabItem {
                    Label("Library", systemImage: "film.stack")
                }

            AIChatView()
                .tag(SpatiallyTab.chat)
                .tabItem {
                    Label("AI Chat", systemImage: "sparkles")
                }

            CalibrationSettingsView()
                .tag(SpatiallyTab.optics)
                .tabItem {
                    Label("Optics", systemImage: "slider.horizontal.3")
                }
        }
        .onAppear {
            viewModel.configureActiveEngine()
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-ui-demo-tour") {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 4_800_000_000)
                    withAnimation(.easeInOut(duration: 0.25)) {
                        selectedTab = .library
                    }
                    try? await Task.sleep(nanoseconds: 4_200_000_000)
                    withAnimation(.easeInOut(duration: 0.25)) {
                        selectedTab = .optics
                    }
                }
            }
            #endif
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
