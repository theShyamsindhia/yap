import SwiftUI
import YapCore

/// The icon of a Settings row: a symbol in a soft gray rounded square, the same for every
/// row. Never colored. The dot marks something not seen yet, and is the one place a row
/// shows the accent.
struct YapSettingsBadge: View {
    let systemImage: String
    var showUnreadDot: Bool = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color(uiColor: .tertiarySystemFill))
                .frame(width: 28, height: 28)
                .overlay {
                    Image(systemName: systemImage)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(YapTheme.textPrimary)
                }
            if showUnreadDot {
                Circle()
                    .fill(YapTheme.accent)
                    .frame(width: 8, height: 8)
                    .offset(x: 2, y: -2)
            }
        }
        .accessibilityHidden(true)
    }
}

/// What a row of the Settings hub shows: the badge, the name of the page, and a short word
/// on the right about how it is set.
struct YapSettingsRowLabel<Value: View>: View {
    let title: String
    let systemImage: String
    var showUnreadDot: Bool = false
    @ViewBuilder var value: Value

    var body: some View {
        LabeledContent {
            value
                .lineLimit(1)
                .monospacedDigit()
        } label: {
            Label {
                Text(title)
                    .foregroundStyle(YapTheme.textPrimary)
            } icon: {
                YapSettingsBadge(systemImage: systemImage, showUnreadDot: showUnreadDot)
            }
        }
    }
}

extension YapSettingsRowLabel where Value == Text {
    init(_ title: String, systemImage: String, value: String = "", showUnreadDot: Bool = false) {
        self.title = title
        self.systemImage = systemImage
        self.showUnreadDot = showUnreadDot
        self.value = Text(value)
    }
}

/// One row of the hub: a link to a page of Settings.
struct YapSettingsLink<Value: View>: View {
    let route: YapSettingsRoute
    let title: String
    let systemImage: String
    let identifier: String
    @ViewBuilder var value: Value

    var body: some View {
        NavigationLink(value: route) {
            YapSettingsRowLabel(title: title, systemImage: systemImage) {
                value
            }
        }
        .accessibilityIdentifier(identifier)
    }
}

extension YapSettingsLink where Value == Text {
    init(_ route: YapSettingsRoute, _ title: String, systemImage: String, value: String, identifier: String) {
        self.route = route
        self.title = title
        self.systemImage = systemImage
        self.identifier = identifier
        self.value = Text(value)
    }
}

/// A numbered step in a setup guide, the number in a neutral circle.
struct YapGuideStep: View {
    let number: Int
    let text: String

    var body: some View {
        Label {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "\(number).circle")
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(number). \(text)")
    }
}

extension YapAppModel {
    /// A switch bound to one of the settings, saved as it is flipped.
    func settingBinding(_ keyPath: WritableKeyPath<YapSettings, Bool>) -> Binding<Bool> {
        Binding(
            get: { self.settings[keyPath: keyPath] },
            set: { newValue in
                guard self.settings[keyPath: keyPath] != newValue else { return }
                self.settings[keyPath: keyPath] = newValue
                self.saveSettings()
            }
        )
    }

    /// A switch bound to one of Yap Keyboard's preferences, saved and sent to the keyboard
    /// as it is flipped.
    func keyboardBinding<Value: Equatable>(_ keyPath: WritableKeyPath<YapKeyboardPreferences, Value>) -> Binding<Value> {
        Binding(
            get: { self.keyboardPreferences[keyPath: keyPath] },
            set: { newValue in
                self.updateKeyboardPreferences { $0[keyPath: keyPath] = newValue }
            }
        )
    }
}

/// The app's version and build, as Settings shows them.
enum YapAppVersion {
    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }

    static var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
    }

    /// "Yap 0.1.87 (8)".
    static var display: String {
        "Yap \(version) (\(build))"
    }
}
