import CadenceCore
import SwiftUI
import UIKit

@main
struct CadenceApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(AppModel.shared)
                .preferredColorScheme(.dark)
                .tint(Theme.accentInk)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: AppModel.shared.becameActive()
            case .background: AppModel.shared.enteredBackground()
            default: break
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Also runs for background and CarPlay launches, which have no phone screen.
        Probe.install()
        AppModel.shared.start()
        AppModel.shared.services.player.onQueueWritten = { Probe.log("QUEUE written") }
        return true
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        let handled = BackgroundDownloadTransport.shared.handleEvents(
            identifier: identifier, completionHandler: completionHandler
        )
        if !handled { completionHandler() }
    }
}
