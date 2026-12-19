import SwiftUI

struct YapRootView: View {
    @EnvironmentObject private var model: YapAppModel

    var body: some View {
        TabView(selection: $model.selectedTab) {
            DictateTabView()
                .tabItem {
                    Label("Dictate", systemImage: "mic.fill")
                }
                .tag(YapTab.dictate)

            AmbientTabView()
                .tabItem {
                    Label("Ambient", systemImage: "waveform.and.mic")
                }
                .tag(YapTab.ambient)

            KeyboardTabView()
                .tabItem {
                    Label("Keyboard", systemImage: "keyboard.fill")
                }
                .tag(YapTab.keyboard)

            SettingsTabView()
                .tabItem {
                    Label("Settings", systemImage: "gearshape.fill")
                }
                .tag(YapTab.settings)
        }
        .tint(YapTheme.accent)
    }
}
