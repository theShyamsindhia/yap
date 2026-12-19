import SwiftUI
import YapCore

struct SettingsTabView: View {
    @EnvironmentObject private var model: YapAppModel

    @State private var newSpokenForm: String = ""
    @State private var newReplacement: String = ""

    @State private var newSnippetLabel: String = ""
    @State private var newSnippetTrigger: String = ""
    @State private var newSnippetExpansion: String = ""

    var body: some View {
        NavigationStack {
            List {
                speechEngineSection
                formattingSection
                catchUpSection
                vocabularySection
                snippetsSection
                privacyAndMacSection
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(YapTheme.background.ignoresSafeArea())
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.large)
        }
    }

    // MARK: - Speech Engine

    private var speechEngineSection: some View {
        Section {
            Picker("Engine", selection: Binding(
                get: { model.settings.speechEngine },
                set: { newValue in
                    model.settings.speechEngine = newValue
                    model.saveSettings()
                }
            )) {
                ForEach(YapSpeechEngine.allCases) { engine in
                    Text(engine.displayName).tag(engine)
                }
            }
            .pickerStyle(.navigationLink)

            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Parakeet Model (FluidAudio 0.18.7)")
                        .font(.subheadline.weight(.semibold))
                    Text(model.speechService.parakeetStatus.label)
                        .font(.caption)
                        .foregroundStyle(YapTheme.textSecondary)
                }

                Spacer()

                if !model.speechService.parakeetStatus.isReady {
                    Button("Warm Up") {
                        Task {
                            await model.speechService.warmUpParakeet()
                        }
                    }
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(YapTheme.accent, in: Capsule())
                    .buttonStyle(.plain)
                } else {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(YapTheme.success)
                }
            }
        } header: {
            Text("On-Device Speech Engine")
        } footer: {
            Text("Parakeet runs strictly on-device in the host app using FluidAudio Core ML. If not yet cached, Yap automatically falls back to Apple On-Device Speech.")
        }
    }

    // MARK: - Formatting

    private var formattingSection: some View {
        Section("Local Dictation Formatting") {
            Toggle("Remove filler words (um, uh, you know)", isOn: Binding(
                get: { model.settings.formatting.removeFillerWords },
                set: { model.settings.formatting.removeFillerWords = $0; model.saveSettings() }
            ))
            Toggle("Clean self-repairs (wait no, scratch that)", isOn: Binding(
                get: { model.settings.formatting.cleanSelfRepairs },
                set: { model.settings.formatting.cleanSelfRepairs = $0; model.saveSettings() }
            ))
            Toggle("Smart punctuation", isOn: Binding(
                get: { model.settings.formatting.smartPunctuation },
                set: { model.settings.formatting.smartPunctuation = $0; model.saveSettings() }
            ))
            Toggle("Auto-capitalize sentences & \"I\"", isOn: Binding(
                get: { model.settings.formatting.autoCapitalize },
                set: { model.settings.formatting.autoCapitalize = $0; model.saveSettings() }
            ))
        }
        .tint(YapTheme.accent)
    }

    // MARK: - Quick Catch-Up Default Window

    private var catchUpSection: some View {
        Section {
            Picker("Default Lookback", selection: Binding(
                get: { model.settings.defaultCatchUpWindow },
                set: { model.setDefaultCatchUpWindow($0) }
            )) {
                ForEach(YapCatchUpWindow.allCases) { window in
                    Text(window.displayTitle).tag(window)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Quick Catch-Up")
        } footer: {
            Text("Applies to both the Home Quick Catch-Up card and the Yap Keyboard Catch-Up tray.")
        }
    }

    // MARK: - Personal Vocabulary

    private var vocabularySection: some View {
        Section("Personal Vocabulary") {
            HStack(spacing: 8) {
                TextField("Spoken (e.g. fluid audio)", text: $newSpokenForm)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("vocab_spoken_field")
                Image(systemName: "arrow.right")
                    .font(.caption)
                    .foregroundStyle(YapTheme.textSecondary)
                TextField("Replace (FluidAudio)", text: $newReplacement)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("vocab_replacement_field")
                Button("Add") {
                    model.addVocabulary(spoken: newSpokenForm, replacement: newReplacement)
                    newSpokenForm = ""
                    newReplacement = ""
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    (!newSpokenForm.isEmpty && !newReplacement.isEmpty) ? YapTheme.accent : YapTheme.textSecondary.opacity(0.4),
                    in: Capsule()
                )
                .buttonStyle(.plain)
                .disabled(newSpokenForm.isEmpty || newReplacement.isEmpty)
                .accessibilityIdentifier("vocab_add_button")
            }

            ForEach(model.settings.vocabulary) { entry in
                HStack {
                    Text(entry.spokenForm)
                        .font(.subheadline)
                        .foregroundStyle(YapTheme.textSecondary)
                    Image(systemName: "arrow.right")
                        .font(.caption2)
                        .foregroundStyle(YapTheme.accent)
                    Text(entry.replacement)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(YapTheme.textPrimary)
                    Spacer()
                    Button {
                        model.removeVocabulary(id: entry.id)
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .foregroundStyle(YapTheme.textSecondary.opacity(0.7))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Custom Snippets

    private var snippetsSection: some View {
        Section("Voice & Keyboard Snippets") {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    TextField("Chip label", text: $newSnippetLabel)
                    TextField("Voice trigger", text: $newSnippetTrigger)
                        .textInputAutocapitalization(.never)
                }
                HStack(spacing: 8) {
                    TextField("Expansion text", text: $newSnippetExpansion)
                    Button("Add") {
                        model.addSnippet(
                            label: newSnippetLabel,
                            trigger: newSnippetTrigger,
                            expansion: newSnippetExpansion
                        )
                        newSnippetLabel = ""
                        newSnippetTrigger = ""
                        newSnippetExpansion = ""
                    }
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        (!newSnippetLabel.isEmpty && !newSnippetTrigger.isEmpty && !newSnippetExpansion.isEmpty)
                            ? YapTheme.accent
                            : YapTheme.textSecondary.opacity(0.4),
                        in: Capsule()
                    )
                    .buttonStyle(.plain)
                    .disabled(newSnippetLabel.isEmpty || newSnippetTrigger.isEmpty || newSnippetExpansion.isEmpty)
                }
            }
            .padding(.vertical, 2)

            ForEach(model.settings.snippets) { snippet in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(snippet.label)
                                .font(.subheadline.weight(.semibold))
                            Text("\"\(snippet.trigger)\"")
                                .font(.caption)
                                .foregroundStyle(YapTheme.accent)
                        }
                        Text(snippet.expansion)
                            .font(.caption)
                            .foregroundStyle(YapTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button {
                        model.removeSnippet(id: snippet.id)
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .foregroundStyle(YapTheme.textSecondary.opacity(0.7))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Privacy & Mac Companion

    private var privacyAndMacSection: some View {
        Section("Privacy & Mac Companion") {
            Toggle(isOn: Binding(
                get: { model.settings.privacyLockEnabled },
                set: { model.settings.privacyLockEnabled = $0; model.saveSettings() }
            )) {
                Label("Privacy Lock (Hide Catch-Up)", systemImage: "lock.shield.fill")
            }
            .tint(YapTheme.accent)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Mac Companion (Tailscale / Local)", systemImage: "desktopcomputer")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(model.settings.macCompanionConnected ? "Paired" : "Standby")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(model.settings.macCompanionConnected ? YapTheme.success : YapTheme.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            (model.settings.macCompanionConnected ? YapTheme.success : YapTheme.textSecondary).opacity(0.14),
                            in: Capsule()
                        )
                }

                TextField("Tailscale MagicDNS Host", text: Binding(
                    get: { model.settings.macCompanionHost },
                    set: { model.settings.macCompanionHost = $0; model.saveSettings() }
                ))
                .font(.caption.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                Toggle("Sync vocabulary & remote dictation", isOn: Binding(
                    get: { model.settings.macCompanionConnected },
                    set: { model.settings.macCompanionConnected = $0; model.saveSettings() }
                ))
                .font(.caption)
                .tint(YapTheme.accent)
            }
            .padding(.vertical, 4)

            HStack {
                Text("App Group Storage")
                    .font(.caption)
                    .foregroundStyle(YapTheme.textSecondary)
                Spacer()
                Text(model.store.isUsingAppGroupContainer ? model.store.appGroupID : "Local Simulator Fallback")
                    .font(.caption2.monospaced())
                    .foregroundStyle(YapTheme.textSecondary)
            }
        }
    }
}
