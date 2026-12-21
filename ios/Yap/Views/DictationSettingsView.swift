import SwiftUI
import YapCore

/// Settings → Dictation & Correction: where a dictation goes, how it is cleaned up, and the
/// words and phrases Yap has been taught.
struct DictationSettingsView: View {
    @EnvironmentObject private var model: YapAppModel
    @EnvironmentObject private var sync: YapSyncManager

    var body: some View {
        Form {
            deliverySection
            formattingSection
            personalizationSection
        }
        .navigationTitle("Dictation & Correction")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Output & Delivery

    private var deliverySection: some View {
        Section {
            Toggle("Copy Dictations to Clipboard", isOn: model.settingBinding(\.autoCopyDictations))
                .accessibilityIdentifier("settings_auto_copy")

            if sync.isPaired {
                Toggle("Auto-Paste to Paired Mac", isOn: model.settingBinding(\.autoPasteToMacEnabled))
                    .accessibilityIdentifier("settings_auto_paste")
            } else {
                NavigationLink(value: YapSettingsRoute.macSync) {
                    LabeledContent("Auto-Paste to Paired Mac", value: "Pair a Mac first")
                }
                .accessibilityIdentifier("settings_auto_paste_pair_mac")
            }

            Picker("Stay Ready For", selection: Binding(
                get: { model.settings.bridgeKeepWarmMinutes },
                set: { model.setKeepWarmMinutes($0) }
            )) {
                ForEach(YapSettings.keepWarmChoices, id: \.self) { minutes in
                    Text(YapSettings.keepWarmLabel(minutes)).tag(minutes)
                }
            }
            .accessibilityIdentifier("settings_keep_warm")
        } header: {
            Text("Output & Delivery")
        } footer: {
            Text(deliveryFooter)
        }
    }

    private var deliveryFooter: String {
        let stayReady = "Stay Ready For is how long the microphone is kept ready for Yap Keyboard after it was last used. Every dictation starts the time over."
        guard sync.isPaired else { return stayReady }
        let mac = sync.state.macName ?? "your Mac"
        return "Auto-Paste puts what you dictate from the Action Button into whatever you’re typing in on \(mac). It’s always copied on this iPhone too. \(stayReady)"
    }

    // MARK: - Formatting & Repair

    /// The five stages a dictation goes through, in the order they run.
    private var formattingSection: some View {
        Section {
            stage(1, "Remove Filler Words", isOn: model.settingBinding(\.formatting.removeFillerWords))
            stage(2, "Clean Up Restarts", isOn: model.settingBinding(\.formatting.cleanSelfRepairs))
            stage(3, "Smart Punctuation", isOn: model.settingBinding(\.formatting.smartPunctuation))
            stage(4, "Auto-Capitalization", isOn: model.settingBinding(\.formatting.autoCapitalize))
            stage(5, "Neural Formatting & Repair", isOn: model.settingBinding(\.neuralFormattingEnabled))
                .accessibilityIdentifier("settings_neural_formatting")
            Toggle("AI Dictation Polish", isOn: model.settingBinding(\.smartRewriteEnabled))
                .accessibilityIdentifier("settings_ai_polish")
        } header: {
            Text("Formatting & Repair")
        } footer: {
            Text("Restarts are phrases like “at 3, wait no, 4”. Yap keeps the correction. Neural Formatting and AI Dictation Polish run on this iPhone, or on a paired Mac when Compute sends a dictation there, and a polish that changes what you said is thrown away.")
        }
    }

    private func stage(_ number: Int, _ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Label {
                Text(title)
            } icon: {
                Image(systemName: "\(number).circle")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityLabel("Stage \(number), \(title)")
    }

    // MARK: - Personalization

    private var personalizationSection: some View {
        Section {
            NavigationLink {
                VocabularySettingsView()
            } label: {
                LabeledContent {
                    Text("\(model.settings.activeVocabulary.count)")
                        .monospacedDigit()
                } label: {
                    YapRowLabel("Personal Vocabulary", systemImage: "character.book.closed")
                }
            }
            .accessibilityIdentifier("settings_vocabulary")

            NavigationLink {
                LearnedCorrectionsView()
            } label: {
                LabeledContent {
                    Text("\(model.learnedCorrections.count)")
                        .monospacedDigit()
                } label: {
                    YapRowLabel("Learned Corrections", systemImage: "wand.and.stars")
                }
            }
            .accessibilityIdentifier("settings_learned_corrections")

            NavigationLink {
                SnippetsSettingsView()
            } label: {
                LabeledContent {
                    Text("\(model.settings.activeSnippets.count)")
                        .monospacedDigit()
                } label: {
                    YapRowLabel("Snippets", systemImage: "text.badge.plus")
                }
            }
            .accessibilityIdentifier("settings_snippets")
        } header: {
            Text("Personalization")
        } footer: {
            Text("Vocabulary, snippets and learned corrections sync with your Mac.")
        }
    }
}
