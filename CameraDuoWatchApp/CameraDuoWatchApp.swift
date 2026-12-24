import SwiftUI

@main
struct CameraDuoWatchApp: App {
    @StateObject private var client = WatchRemoteClient()

    var body: some Scene {
        WindowGroup {
            WatchRemoteView()
                .environmentObject(client)
        }
    }
}
