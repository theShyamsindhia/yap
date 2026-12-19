import SwiftUI

@main
struct YapApp: App {
    @StateObject private var model = YapAppModel.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Background task handlers have to be registered before launch finishes.
        YapBackgroundTaskManager.shared.registerHandlers()
        // The Action Button can launch Yap in the background, with no window: the model
        // has to exist before the intent's `perform()` asks it to start recording.
        YapIntentRouter.shared.attach(YapAppModel.shared)
    }

    var body: some Scene {
        WindowGroup {
            YapRootView()
                .environmentObject(model)
                .environmentObject(model.sync)
                .onOpenURL { url in
                    model.handleIncomingURL(url)
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.sceneDidBecomeActive()
            }
        }
    }
}
