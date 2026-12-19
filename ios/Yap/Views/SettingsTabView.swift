import SwiftUI
import YapCore

struct SettingsTabView: View {
    @EnvironmentObject private var model: YapAppModel
    @EnvironmentObject private var sync: YapSyncManager

    var body: some View {
        NavigationStack {
            Form {
                connectionsSection
                voiceBridgeSection
                speechSection
                formattingSection
                catchUpSection
                personalSection
                privacySection
                aboutSection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.large)
        }
    }

    // MARK: - Mac Sync & Action Button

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
                    Text("Dictate & Copy")
                } label: {
                    YapRowLabel("Action Button", systemImage: "button.horizontal.top.press")
                }
            }
            .accessibilityIdentifier("settings_action_button")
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

    // MARK: - Keyboard Voice Bridge

    private var voiceBridgeSection: some View {
        Section {
            LabeledContent {
                TimelineView(.periodic(from: .now, by: 20)) { _ in
                    Text(bridgeStatus)
                }
            } label: {
                YapRowLabel("Voice Bridge", systemImage: "dot.radiowaves.left.and.right")
            }

            Picker(selection: Binding(
                get: { model.settings.bridgeKeepWarmMinutes },
                set: { model.setKeepWarmMinutes($0) }
            )) {
                ForEach(YapSettings.keepWarmChoices, id: \.self) { minutes in
                    Text(minutes == 60 ? "1 hour" : "\(minutes) minutes").tag(minutes)
                }
            } label: {
                Text("Stay Ready For")
            }

            Toggle("Listen When Keyboard Appears", isOn: Binding(
                get: { model.settings.autoListenOnKeyboardAppear },
                set: { model.settings.autoListenOnKeyboardAppear = $0; model.saveSettings() }
            ))
            .accessibilityIdentifier("settings_auto_listen")

            Toggle("Copy Dictations to Clipboard", isOn: Binding(
                get: { model.settings.autoCopyDictations },
                set: { model.settings.autoCopyDictations = $0; model.saveSettings() }
            ))
            .accessibilityIdentifier("settings_auto_copy")

            if model.bridgeWarmUntil != nil {
                Button("Turn Off Voice Bridge", role: .destructive) {
                    model.stopVoiceBridge()
                }
            } else {
                Button("Turn On Voice Bridge") {
                    model.startVoiceBridge()
                }
                .accessibilityIdentifier("settings_bridge_start")
            }
        } header: {
            Text("Yap Keyboard")
        } footer: {
            Text("The voice bridge lets Yap Keyboard dictate inside other apps without opening Yap. iOS only allows that while Yap already has the microphone open, so the microphone indicator stays on until the bridge turns off. Audio is discarded unless you are dictating.")
        }
    }

    private var bridgeStatus: String {
        guard let until = model.bridgeWarmUntil else { return "Off" }
        guard model.isVoiceBridgeWarm else { return "Paused" }
        return "On until \(until.formatted(date: .omitted, time: .shortened))"
    }

    // MARK: - Speech

    private var speechSection: some View {
        Section {
            Picker("Engine", selection: Binding(
                get: { model.settings.speechEngine },
                set: { model.settings.speechEngine = $0; model.saveSettings() }
            )) {
                Text("Parakeet").tag(YapSpeechEngine.parakeetLocal)
                Text("Apple Speech").tag(YapSpeechEngine.appleOnDevice)
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Parakeet Model")
                    Text(model.speechService.parakeetStatus.label)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                parakeetAccessory
            }
        } header: {
            Text("Speech")
        } footer: {
            Text("Both engines run on this iPhone. Until Parakeet is downloaded, Yap uses Apple's on-device recognizer.")
        }
    }

    @ViewBuilder
    private var parakeetAccessory: some View {
        switch model.speechService.parakeetStatus {
        case .ready:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(YapTheme.success)
                .accessibilityLabel("Downloaded")
        case .downloading:
            ProgressView()
        case .notDownloaded, .failed:
            Button("Download") {
                Task {
                    await model.speechService.warmUpParakeet()
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    // MARK: - Formatting

    private var formattingSection: some View {
        Section {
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
            Text("Formatting")
        } footer: {
            Text("Restarts are phrases like “at 3, wait no, 4”. Yap keeps the correction.")
        }
    }

    // MARK: - Quick Catch-Up

    private var catchUpSection: some View {
        Section {
            Picker("Default Window", selection: Binding(
                get: { model.settings.defaultCatchUpWindow },
                set: { model.setDefaultCatchUpWindow($0) }
            )) {
                ForEach(YapCatchUpWindow.allCases) { window in
                    Text(window.displayTitle).tag(window)
                }
            }
        } header: {
            Text("Quick Catch-Up")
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
            Toggle(isOn: Binding(
                get: { model.settings.privacyLockEnabled },
                set: { model.settings.privacyLockEnabled = $0; model.saveSettings() }
            )) {
                YapRowLabel("Privacy Lock", systemImage: "lock")
            }
        } header: {
            Text("Privacy")
        } footer: {
            Text("Hides Quick Catch-Up summaries in Yap and Yap Keyboard.")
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
