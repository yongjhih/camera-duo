import SwiftUI

@main
struct SpatiallyApp: App {
    @StateObject private var viewModel = SpatialCameraViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(viewModel)
                .tint(SpatiallyTokens.accent)
                .onOpenURL { url in
                    viewModel.handleDeepLink(url)
                }
        }
    }
}
