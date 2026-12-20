import SwiftUI
import YapCore

struct SettingsTabView: View {
    @EnvironmentObject private var model: YapAppModel
    @EnvironmentObject private var sync: YapSyncManager

    @State private var isShowingSetupGuide = false
    /// Compute, opened from the Compute & Sync widget.
    @State private var isShowingCompute = false

    var body: some View {
        NavigationStack {
            Form {
                connectionsSection
                dictationSection
                personalSection
                ambientSection
                privacySection
                aboutSection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.large)
            .navigationDestination(isPresented: $isShowingCompute) {
                ComputeSettingsView()
            }
        }
        // `yap://compute`. Asked for again when this tab is first drawn: a link that
        // launched Yap got here before the tab did.
        .onChange(of: model.widgetDestination, initial: true) { _, destination in
            guard destination == .compute else { return }
            model.widgetDestination = nil
            isShowingCompute = true
        }
        .fullScreenCover(isPresented: $isShowingSetupGuide) {
            OnboardingFlowView(isRerun: true)
                .environmentObject(model)
                .environmentObject(sync)
        }
    }

    // MARK: - Mac Sync, Compute, Action Button & Speech Models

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

            // Where a dictation is turned into text: a paired Mac, or this iPhone.
            NavigationLink {
                ComputeSettingsView()
            } label: {
                LabeledContent {
                    Text(sync.computeBadge)
                } label: {
                    YapRowLabel("Compute", systemImage: "bolt")
                }
            }
            .accessibilityIdentifier("settings_compute")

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
            Toggle("Neural Formatting & Repair", isOn: Binding(
                get: { model.settings.neuralFormattingEnabled },
                set: { model.settings.neuralFormattingEnabled = $0; model.saveSettings() }
            ))
            .accessibilityIdentifier("settings_neural_formatting")
            Toggle("AI Dictation Polish", isOn: Binding(
                get: { model.settings.smartRewriteEnabled },
                set: { model.settings.smartRewriteEnabled = $0; model.saveSettings() }
            ))
            .accessibilityIdentifier("settings_ai_polish")
        } header: {
            Text("Dictation")
        } footer: {
            Text("Restarts are phrases like “at 3, wait no, 4”. Yap keeps the correction. Neural Formatting and AI Dictation Polish run on this iPhone, or on a paired Mac when Compute sends a dictation there, and a polish that changes what you said is thrown away.")
        }
    }

    // MARK: - Ambient Alerts

    private var ambientSection: some View {
        Section {
            NavigationLink {
                AmbientAlertsView()
            } label: {
                LabeledContent {
                    Text(ambientAlertsSummary)
                } label: {
                    YapRowLabel("Ambient Alerts", systemImage: "bell.badge")
                }
            }
            .accessibilityIdentifier("settings_ambient_alerts")
        } footer: {
            Text("A notification when your name or a sound like the doorbell is heard while Yap is listening.")
        }
    }

    private var ambientAlertsSummary: String {
        let alerts = model.settings.ambientAlerts
        switch (alerts.mentionAlertsEnabled, alerts.soundAlertsEnabled) {
        case (true, true): return "On"
        case (true, false): return "Mentions"
        case (false, true): return "Sounds"
        case (false, false): return "Off"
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

            NavigationLink {
                LearnedCorrectionsView()
            } label: {
                LabeledContent {
                    Text("\(model.learnedCorrections.count)")
                } label: {
                    YapRowLabel("Learned Corrections", systemImage: "wand.and.stars")
                }
            }
            .accessibilityIdentifier("settings_learned_corrections")
        } footer: {
            Text("Vocabulary, snippets and learned corrections sync with your Mac.")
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
            Text(privacyFooter)
        }
    }

    /// What Privacy Lock hides, and, while a paired Mac may be sent what is dictated, that
    /// the lock is not what decides that.
    private var privacyFooter: String {
        guard sync.computeRoute.usesMac else { return YapPrivacyLock.explanation }
        return "\(YapPrivacyLock.explanation) It doesn’t change where audio is processed: Mac Compute sends what you dictate to your own paired Mac. To keep audio on this iPhone, choose This iPhone Only in Compute."
    }

    private var aboutSection: some View {
        Section {
            LabeledContent("Version", value: appVersion)
            LabeledContent(
                "Storage",
                value: model.store.isUsingAppGroupContainer ? "Shared with Yap Keyboard" : "This app only"
            )
            Button {
                isShowingSetupGuide = true
            } label: {
                YapRowLabel("Run Setup Guide", systemImage: "sparkles.rectangle.stack")
                    .foregroundStyle(YapTheme.textPrimary)
            }
            .accessibilityIdentifier("settings_run_setup_guide")
        } header: {
            Text("About")
        } footer: {
            Text("The setup guide walks through permissions, pairing a Mac, and the fastest ways to dictate.")
        }
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }
}
