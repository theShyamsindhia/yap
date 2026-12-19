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
                    Label("Ambient", systemImage: "waveform")
                }
                .tag(YapTab.ambient)

            KeyboardTabView()
                .tabItem {
                    Label("Keyboard", systemImage: "keyboard")
                }
                .tag(YapTab.keyboard)

            SettingsTabView()
                .tabItem {
                    Label("Settings", systemImage: "gearshape")
                }
                .tag(YapTab.settings)
        }
        .tint(YapTheme.accent)
        .toggleStyle(YapSwitchStyle())
        .fullScreenCover(isPresented: Binding(
            get: { model.quickDictate != nil },
            set: { presented in
                if !presented {
                    model.dismissQuickDictate()
                }
            }
        )) {
            QuickDictateView()
                .environmentObject(model)
        }
    }
}

/// A list-row label whose symbol stays neutral, so the accent color is left for things you can tap.
struct YapRowLabel: View {
    let title: String
    let systemImage: String

    init(_ title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
        }
    }
}

/// Switches keep the system green instead of picking up the app tint.
struct YapSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(isOn: configuration.$isOn) {
            configuration.label
        }
        .toggleStyle(.switch)
        .tint(YapTheme.success)
    }
}
