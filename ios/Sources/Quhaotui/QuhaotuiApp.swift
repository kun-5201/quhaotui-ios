import SwiftUI

@main
struct QuhaotuiApp: App {
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appState)
                .task {
                    if appState.auth.isLoggedIn {
                        await appState.refreshUserInfo()
                        await appState.loadDictionariesIfNeeded()
                    }
                }
        }
    }
}
