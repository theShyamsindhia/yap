import SwiftUI

@main
struct YapApp: App {
    @StateObject private var model = YapAppModel()

    var body: some Scene {
        WindowGroup {
            YapRootView()
                .environmentObject(model)
                .onOpenURL { url in
                    model.handleIncomingURL(url)
                }
        }
    }
}
