import SwiftUI

@main
struct YapApp: App {
    @StateObject private var model = YapAppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            YapRootView()
                .environmentObject(model)
                .environmentObject(model.sync)
                .onOpenURL { url in
                    model.handleIncomingURL(url)
                }
                .onAppear {
                    YapIntentRouter.shared.attach(model)
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.sceneDidBecomeActive()
            }
        }
    }
}
