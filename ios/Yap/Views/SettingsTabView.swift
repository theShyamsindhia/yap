import SwiftUI
import YapCore

struct SettingsTabView: View {
    @EnvironmentObject private var model: YapAppModel
    @EnvironmentObject private var sync: YapSyncManager

    var body: some View {
        NavigationStack {
            Form {
                connectionsSection
                dictationSection
                personalSection
                privacySection
                aboutSection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.large)
        }
    }

    // MARK: - Mac Sync, Action Button & Speech Models

    private var connectionsSection: some View {
        Section {
            NavigationLink {
                MacSyncView()
            } label: {
                LabeledContent {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(syncSummary(now: context.date))
                    }
                } label: {
                    YapRowLabel("Mac Sync", systemImage: "macbook.and.iphone")
                }
            }
            .accessibilityIdentifier("settings_mac_sync")

            NavigationLink {
                ActionButtonSetupView()
            } label: {
                LabeledContent {
                    Text(model.pastesToMac ? "Dictate & Paste" : "Dictate & Copy")
                } label: {
                    YapRowLabel("Action Button", systemImage: "button.horizontal.top.press")
                }
            }
            .accessibilityIdentifier("settings_action_button")

            SpeechModelsRow(storage: model.modelStorage)
        }
    }

    private func syncSummary(now: Date) -> String {
        guard sync.isPaired else { return "Off" }
        switch sync.activity {
        case .syncing:
            return "Syncing…"
        case .failed:
            return "Not reachable"
        case .idle:
            return YapSyncStatusFormatter.syncedLabel(lastSyncedAt: sync.state.lastSyncedAt, now: now)
        }
    }

    // MARK: - Dictation

    /// How dictated text is cleaned up and where it goes. The keyboard's own controls
    /// (Voice Bridge, Stay Ready For, Listen When Keyboard Appears) live on the Keyboard tab.
    private var dictationSection: some View {
        Section {
            Toggle("Copy Dictations to Clipboard", isOn: Binding(
                get: { model.settings.autoCopyDictations },
                set: { model.settings.autoCopyDictations = $0; model.saveSettings() }
            ))
            .accessibilityIdentifier("settings_auto_copy")
            Toggle("Remove Filler Words", isOn: Binding(
                get: { model.settings.formatting.removeFillerWords },
                set: { model.settings.formatting.removeFillerWords = $0; model.saveSettings() }
            ))
            Toggle("Clean Up Restarts", isOn: Binding(
                get: { model.settings.formatting.cleanSelfRepairs },
                set: { model.settings.formatting.cleanSelfRepairs = $0; model.saveSettings() }
            ))
            Toggle("Smart Punctuation", isOn: Binding(
                get: { model.settings.formatting.smartPunctuation },
                set: { model.settings.formatting.smartPunctuation = $0; model.saveSettings() }
            ))
            Toggle("Auto-Capitalization", isOn: Binding(
                get: { model.settings.formatting.autoCapitalize },
                set: { model.settings.formatting.autoCapitalize = $0; model.saveSettings() }
            ))
        } header: {
            Text("Dictation")
        } footer: {
            Text("Restarts are phrases like “at 3, wait no, 4”. Yap keeps the correction.")
        }
    }

    // MARK: - Vocabulary & Snippets

    private var personalSection: some View {
        Section {
            NavigationLink {
                VocabularySettingsView()
            } label: {
                LabeledContent {
                    Text("\(model.settings.activeVocabulary.count)")
                } label: {
                    YapRowLabel("Vocabulary", systemImage: "character.book.closed")
                }
            }
            .accessibilityIdentifier("settings_vocabulary")

            NavigationLink {
                SnippetsSettingsView()
            } label: {
                LabeledContent {
                    Text("\(model.settings.activeSnippets.count)")
                } label: {
                    YapRowLabel("Snippets", systemImage: "text.badge.plus")
                }
            }
            .accessibilityIdentifier("settings_snippets")
        } footer: {
            Text("Vocabulary and snippets sync with your Mac.")
        }
    }

    // MARK: - Privacy & About

    private var privacySection: some View {
        Section {
            // The one Privacy Lock switch. It goes through the model, which stops a summary
            // being read aloud and redraws Live Activities the moment it is turned on.
            Toggle("Privacy Lock", isOn: Binding(
                get: { model.settings.privacyLockEnabled },
                set: { model.setPrivacyLockEnabled($0) }
            ))
            .accessibilityIdentifier("settings_privacy_lock")
        } header: {
            Text("Privacy")
        } footer: {
            Text(YapPrivacyLock.explanation)
        }
    }

    private var aboutSection: some View {
        Section {
            LabeledContent("Version", value: appVersion)
            LabeledContent(
                "Storage",
                value: model.store.isUsingAppGroupContainer ? "Shared with Yap Keyboard" : "This app only"
            )
        } header: {
            Text("About")
        }
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }
}
