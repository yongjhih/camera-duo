import SwiftUI

@main
struct SpatiallyWatchApp: App {
    @StateObject private var client = WatchRemoteClient()

    var body: some Scene {
        WindowGroup {
            WatchRemoteView()
                .environmentObject(client)
        }
    }
}
