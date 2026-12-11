import SwiftUI
import NexioUI

/// The thin app target: everything lives in the NexioUI package product.
@main
struct NexioSocialAIApp: App {
    @StateObject private var container: AppContainerHolder = AppContainerHolder()

    init() {
        // Background tasks must be registered before the app finishes launching.
        BackgroundWork.register()
    }

    var body: some Scene {
        WindowGroup {
            if let app = container.app {
                RootView().environmentObject(app)
            } else {
                Text(container.error ?? "").padding()
            }
        }
    }
}

@MainActor
final class AppContainerHolder: ObservableObject {
    let app: AppContainer?
    let error: String?
    init() {
        do {
            let args = CommandLine.arguments
            // The UI tests start the app clean, in a throw-away folder; a normal launch never takes this branch.
            app = args.contains("-uitest") ? try AppContainer.forUITesting(onboarded: !args.contains("-uitest-fresh")) : try AppContainer()
            error = nil
        } catch { app = nil; self.error = error.localizedDescription }
    }
}
