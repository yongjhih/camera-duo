import SwiftUI

@main
struct CameraDuoApp: App {
    @StateObject private var viewModel = SpatialCameraViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(viewModel)
                .tint(CameraDuoTokens.accent)
                .onOpenURL { url in
                    viewModel.handleDeepLink(url)
                }
        }
    }
}
