import SwiftUI

struct YapRootView: View {
    @EnvironmentObject private var model: YapAppModel
    @State private var isShowingOnboarding = false

    var body: some View {
        TabView(selection: $model.selectedTab) {
            DictateTabView()
                .tint(YapTheme.control)
                .tabItem {
                    Label("Dictate", systemImage: "mic.fill")
                }
                .tag(YapTab.dictate)

            AmbientTabView()
                .tint(YapTheme.control)
                .tabItem {
                    Label("Ambient", systemImage: "waveform")
                }
                .tag(YapTab.ambient)

            VibesTabView()
                .tint(YapTheme.control)
                .tabItem {
                    Label("Vibes", systemImage: "sparkles")
                }
                .tag(YapTab.vibes)

            KeyboardTabView()
                .tint(YapTheme.control)
                .tabItem {
                    Label("Keyboard", systemImage: "keyboard")
                }
                .tag(YapTab.keyboard)

            SettingsTabView()
                .tint(YapTheme.control)
                .tabItem {
                    Label("Settings", systemImage: "gearshape")
                }
                .tag(YapTab.settings)
        }
        // The tab bar is the one place the brand orange shows as a tint: it marks the
        // selected tab. Each tab's content is tinted neutral above.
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
                .environmentObject(model.sync)
                .tint(YapTheme.control)
                .toggleStyle(YapSwitchStyle())
        }
        // The setup guide, once, for someone new. Anyone who was already using Yap when it
        // arrived is marked as done without seeing it; it is in Settings for them.
        .fullScreenCover(isPresented: $isShowingOnboarding) {
            OnboardingFlowView()
                .environmentObject(model)
                .environmentObject(model.sync)
        }
        .task {
            if model.store.shouldPresentOnboardingAtLaunch() {
                isShowingOnboarding = true
            }
        }
        // Yap's camera, wherever it was asked for.
        .modifier(YapCameraCaptureHost())
    }
}

/// The one primary action on a screen: a full-width capsule in the label color, so it reads
/// as the main button in Light and Dark without a colored fill.
struct YapPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Color(uiColor: .systemBackground))
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(Color(uiColor: .label), in: Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.35)
            .contentShape(Capsule())
    }
}

/// A secondary action beside it: the same capsule in a quiet system fill.
struct YapSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(YapTheme.textPrimary)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(Color(uiColor: .secondarySystemFill), in: Capsule())
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Capsule())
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
