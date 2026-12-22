import AppIntents
import SwiftUI
import YapCore

/// Settings → Shortcuts, Controls & Widgets: every way to start Yap without opening it, and
/// how to set each one up.
///
///   Action Button            assigning Dictate, and a way to try it
///   Controls                 the four controls Yap adds to the Lock Screen and Control Center
///   Widgets                  the seven widgets Yap adds to the Home Screen and the Lock Screen
///   Shortcuts                the six actions Yap gives the Shortcuts app
///
/// What is listed is what this build ships: `controls`, `widgets` and `shortcuts` below
/// are the lists to add to when the widget extension or the app's intents gain an entry.
/// Each is in the order, and by the name, the system shows it under.
struct ShortcutsWidgetsGuideView: View {
    @EnvironmentObject private var model: YapAppModel
    @EnvironmentObject private var sync: YapSyncManager

    /// Something Yap adds to the system: a control, a widget or a shortcut.
    struct Entry: Identifiable {
        let name: String
        let systemImage: String
        let detail: String

        var id: String { name }
    }

    /// The controls in the Lock Screen's and Control Center's galleries, by the names they
    /// have there.
    static let controls: [Entry] = [
        Entry(name: "Dictate", systemImage: "mic.fill", detail: "Dictate in a Live Activity without opening Yap"),
        Entry(name: "Record Meeting", systemImage: "record.circle", detail: "Record a meeting in the background"),
        Entry(name: "Ambient", systemImage: "waveform.circle", detail: "Turn Ambient Listening on or off in the background"),
        Entry(name: "Snap Whiteboard", systemImage: "camera.viewfinder", detail: "Snap a quick note: a whiteboard, slide or moment")
    ]

    /// The widgets in the widget gallery, in the order it lists them.
    static let widgets: [Entry] = [
        Entry(name: "Yap Launchpad", systemImage: "square.grid.2x2", detail: "Start dictation, Ambient Listening, meeting notes or the camera, with live status"),
        Entry(name: "Quick Catch-Up", systemImage: "sparkles", detail: "A recap of the last 5, 10 or 15 minutes"),
        Entry(name: "Recent Dictations", systemImage: "text.quote", detail: "Your latest dictation, to copy in one tap"),
        Entry(name: "Today’s Vibe", systemImage: "music.note", detail: "The day’s cover art, voice persona and mood"),
        Entry(name: "Voice Rhythm", systemImage: "chart.bar.fill", detail: "Words spoken, your streak and a 30-day rhythm"),
        Entry(name: "Visual Notes", systemImage: "photo.on.rectangle", detail: "Recent whiteboard and slide captures"),
        Entry(name: "Compute & Sync", systemImage: "bolt.fill", detail: "Paired computers, where voice is processed, and sync")
    ]

    /// The actions in the Shortcuts app, by the names they have there. The system lists
    /// them under Yap, so none of them says Yap again.
    static let shortcuts: [Entry] = [
        Entry(name: "Quick Dictate", systemImage: "waveform", detail: "Dictate from anywhere; the text is copied"),
        Entry(name: "Dictate in App", systemImage: "mic.fill", detail: "Open Yap ready to dictate"),
        Entry(name: "Catch Up", systemImage: "sparkles", detail: "Sum up the last few minutes"),
        Entry(name: "Ambient Listening", systemImage: "waveform.circle", detail: "Start, stop or toggle Ambient Listening in the background"),
        Entry(name: "Record Meeting", systemImage: "record.circle", detail: "Start, stop or toggle a meeting recording in the background"),
        Entry(name: "Snap Whiteboard", systemImage: "camera", detail: "Open Yap’s camera"),
        Entry(name: "Set Keyboard Profile", systemImage: "keyboard", detail: "Switch Yap Keyboard to a preset profile for an app or Focus"),
        Entry(name: "Reset Keyboard Profile", systemImage: "arrow.counterclockwise", detail: "Clear any active keyboard profile override")
    ]

    var body: some View {
        Form {
            actionButtonSection
            trySection
            controlsSection
            widgetsSection
            shortcutsSection
        }
        .navigationTitle("Shortcuts, Controls & Widgets")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Action Button

    private var actionButtonSection: some View {
        Section {
            LabeledContent {
                Text(model.pastesToMac ? "Dictate & Paste" : "Dictate & Copy")
            } label: {
                YapRowLabel("Action Button", systemImage: "button.horizontal.top.press")
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("shortcuts_action_button_status")

            YapGuideStep(number: 1, text: "Open Settings → Action Button")
            YapGuideStep(number: 2, text: "Swipe to Controls, then tap Choose a Control")
            YapGuideStep(number: 3, text: "Search for Yap and pick Dictate")

            NavigationLink(value: YapSettingsRoute.dictation) {
                LabeledContent {
                    Text(autoPasteValue)
                } label: {
                    YapRowLabel("Auto-Paste to Paired Mac", systemImage: "desktopcomputer")
                }
            }
            .accessibilityIdentifier("shortcuts_auto_paste_link")
        } header: {
            Text("Action Button")
        } footer: {
            Text("Record Meeting can be assigned the same way. Prefer Shortcuts? Swipe to Shortcut instead and pick Yap → Quick Dictate.")
        }
    }

    private var autoPasteValue: String {
        guard sync.isPaired else { return "Pair a Mac first" }
        return model.settings.autoPasteToMacEnabled ? "On" : "Off"
    }

    private var trySection: some View {
        Section {
            Button {
                model.beginQuickDictate()
            } label: {
                Label("Try Quick Dictate", systemImage: "play.circle")
            }
            .accessibilityIdentifier("action_button_try")
        } footer: {
            Text("Press and hold the Action Button, then talk. Yap records in the Dynamic Island while the app you’re in stays on screen. Press again when you’re done: Yap transcribes it, copies the cleaned-up text, and the Dynamic Island opens to say where it went. Touch and hold the Dynamic Island for Pause, Done and Cancel.")
        }
    }

    // MARK: - Lock Screen & Control Center Controls

    private var controlsSection: some View {
        Section {
            ForEach(Self.controls) { control in
                entryRow(control)
                    .accessibilityIdentifier("shortcuts_control_\(control.name)")
            }
            YapGuideStep(number: 1, text: "Touch and hold the Lock Screen, then tap Customize")
            YapGuideStep(number: 2, text: "Tap a bottom corner shortcut, then choose a control")
            YapGuideStep(number: 3, text: "Search for Yap and pick the control you want")
        } header: {
            Text("Lock Screen & Control Center Controls")
        } footer: {
            Text("Yap’s controls sit in the Lock Screen’s bottom corners like the flashlight. Touch and hold one to start; it stays lit while Yap records or listens. Touch and hold again to finish a dictation, to stop and save a meeting, or to turn Ambient Listening off. They are in Control Center’s controls gallery too, so they work without an Action Button.")
        }
    }

    // MARK: - Widgets

    @ViewBuilder
    private var widgetsSection: some View {
        if Self.widgets.isEmpty {
            Section {
                YapRowLabel("Live Activity", systemImage: "platter.filled.top.iphone")
            } header: {
                Text("Lock Screen & Home Screen")
            } footer: {
                Text("While Yap is dictating, listening or recording a meeting, a Live Activity on the Lock Screen and in the Dynamic Island shows what it is doing, with Pause, Mark and Stop. It appears by itself: there is nothing to add.")
            }
        } else {
            Section {
                ForEach(Self.widgets) { widget in
                    entryRow(widget)
                        .accessibilityIdentifier("shortcuts_widget_\(widget.name)")
                }
                YapGuideStep(number: 1, text: "Touch and hold the Home Screen or the Lock Screen")
                YapGuideStep(number: 2, text: "Tap Edit, then Add Widget")
                YapGuideStep(number: 3, text: "Search for Yap and pick a widget")
            } header: {
                Text("Lock Screen & Home Screen Widgets")
            } footer: {
                Text("With Privacy Lock on, no widget shows what was said. A Live Activity also appears by itself on the Lock Screen and in the Dynamic Island while Yap is dictating, listening or recording, and while a paired Mac is.")
            }
        }
    }

    // MARK: - Shortcuts

    private var shortcutsSection: some View {
        Section {
            ForEach(Self.shortcuts) { shortcut in
                entryRow(shortcut)
                    .accessibilityIdentifier("shortcuts_shortcut_\(shortcut.name)")
            }
            ShortcutsLink()
                .shortcutsLinkStyle(.automaticOutline)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
        } header: {
            Text("Shortcuts")
        } footer: {
            Text("Use these in your own shortcuts and automations, or ask for them by name.")
        }
    }

    private func entryRow(_ entry: Entry) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .foregroundStyle(YapTheme.textPrimary)
                Text(entry.detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } icon: {
            YapSettingsBadge(systemImage: entry.systemImage)
        }
        .accessibilityElement(children: .combine)
    }
}
