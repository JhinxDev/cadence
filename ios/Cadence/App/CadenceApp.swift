import SwiftUI
import CadenceCore

@main
struct CadenceApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var appState = AppState.shared

    init() {
        URLCache.shared = URLCache(
            memoryCapacity: 16 * 1024 * 1024,
            diskCapacity: 200 * 1024 * 1024,
            diskPath: "cadence-urlcache"
        )
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if appState.account != nil {
                    MainTabView()
                } else {
                    LoginView()
                }
            }
            .environment(appState)
            .preferredColorScheme(.dark)
            .tint(CadencePalette.accentPrimary)
            .onChange(of: scenePhase) { _, newPhase in
                switch newPhase {
                case .active:
                    Task { await appState.handleSceneBecameActive() }
                case .background:
                    appState.persistPlaybackSession()
                    appState.persistContentCache()
                default:
                    break
                }
            }
        }
    }
}
