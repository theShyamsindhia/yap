import AppIntents
import SwiftUI
import UIKit
import YapCore

// MARK: - Action Button

/// Settings → Action Button: whether it pastes on the Mac, how to assign Yap Dictate, and a
/// way to try it.
struct ActionButtonSetupView: View {
    @EnvironmentObject private var model: YapAppModel
    @EnvironmentObject private var sync: YapSyncManager

    var body: some View {
        Form {
            Section {
                if sync.isPaired {
                    Toggle("Auto-Paste to Mac", isOn: Binding(
                        get: { model.settings.autoPasteToMacEnabled },
                        set: { model.settings.autoPasteToMacEnabled = $0; model.saveSettings() }
                    ))
                    .accessibilityIdentifier("action_button_auto_paste")
                } else {
                    NavigationLink {
                        MacSyncView()
                    } label: {
                        LabeledContent("Auto-Paste to Mac", value: "Pair a Mac first")
                    }
                    .accessibilityIdentifier("action_button_pair_mac")
                }
            } footer: {
                Text(autoPasteFooter)
            }

            Section {
                YapRowLabel("Open Settings → Action Button", systemImage: "1.circle")
                YapRowLabel("Swipe to Controls, then tap Choose a Control", systemImage: "2.circle")
                YapRowLabel("Search for Yap and pick Yap Dictate", systemImage: "3.circle")
            } header: {
                Text("Set Up")
            } footer: {
                Text("Prefer Shortcuts? Swipe to Shortcut instead and pick Yap → Dictate & Copy.")
            }

            Section {
                Button {
                    model.beginQuickDictate()
                } label: {
                    Label("Try Quick Dictate", systemImage: "play.circle")
                }
                .accessibilityIdentifier("action_button_try")
            } footer: {
                Text("Press and hold the Action Button, then talk. Yap listens in the Dynamic Island while the app you're in stays on screen, stops after a short pause, and copies the cleaned-up text. Touch and hold the Dynamic Island for Done and Cancel.")
            }

            Section {
                ShortcutsLink()
                    .shortcutsLinkStyle(.automaticOutline)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            } footer: {
                Text("Yap Dictate is also a control for Control Center and the Lock Screen, so it works without an Action Button too.")
            }
        }
        .navigationTitle("Action Button")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var autoPasteFooter: String {
        guard sync.isPaired else {
            return "With a paired Mac, what you dictate is also pasted into whatever you're typing in there."
        }
        let mac = sync.state.macName ?? "your Mac"
        return "Pastes what you dictate into whatever you're typing in on \(mac). It's always copied on this iPhone too, and when your Mac isn't in reach that's all that happens."
    }
}

// MARK: - Vocabulary

struct VocabularySettingsView: View {
    @EnvironmentObject private var model: YapAppModel
    @State private var spoken: String = ""
    @State private var replacement: String = ""

    private var canAdd: Bool {
        !spoken.trimmingCharacters(in: .whitespaces).isEmpty &&
        !replacement.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        Form {
            Section {
                TextField("When I say", text: $spoken)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("vocab_spoken_field")
                TextField("Write", text: $replacement)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("vocab_replacement_field")
                Button {
                    model.addVocabulary(spoken: spoken, replacement: replacement)
                    spoken = ""
                    replacement = ""
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .disabled(!canAdd)
                .accessibilityIdentifier("vocab_add_button")
            } header: {
                Text("New Word")
            } footer: {
                Text("For names and terms the recognizer gets wrong, like “tail scale” → Tailscale.")
            }

            Section {
                if model.settings.activeVocabulary.isEmpty {
                    Text("No words yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.settings.activeVocabulary) { entry in
                        LabeledContent(entry.spokenForm, value: entry.replacement)
                    }
                    .onDelete { offsets in
                        let entries = model.settings.activeVocabulary
                        for index in offsets {
                            model.removeVocabulary(id: entries[index].id)
                        }
                    }
                }
            } header: {
                Text("Words")
            }
        }
        .navigationTitle("Vocabulary")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !model.settings.activeVocabulary.isEmpty {
                EditButton()
            }
        }
    }
}

// MARK: - Snippets

struct SnippetsSettingsView: View {
    @EnvironmentObject private var model: YapAppModel
    @State private var label: String = ""
    @State private var trigger: String = ""
    @State private var expansion: String = ""

    private var canAdd: Bool {
        ![label, trigger, expansion].contains { $0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $label)
                TextField("When I say", text: $trigger)
                    .textInputAutocapitalization(.never)
                TextField("Insert", text: $expansion, axis: .vertical)
                    .lineLimit(1...4)
                Button {
                    model.addSnippet(label: label, trigger: trigger, expansion: expansion)
                    label = ""
                    trigger = ""
                    expansion = ""
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .disabled(!canAdd)
            } header: {
                Text("New Snippet")
            } footer: {
                Text("Say the phrase while dictating, or tap the snippet in Yap Keyboard.")
            }

            Section {
                if model.settings.activeSnippets.isEmpty {
                    Text("No snippets yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.settings.activeSnippets) { snippet in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(snippet.label)
                            Text("“\(snippet.trigger)”")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Text(snippet.expansion)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        .padding(.vertical, 2)
                    }
                    .onDelete { offsets in
                        let snippets = model.settings.activeSnippets
                        for index in offsets {
                            model.removeSnippet(id: snippets[index].id)
                        }
                    }
                }
            } header: {
                Text("Snippets")
            }
        }
        .navigationTitle("Snippets")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !model.settings.activeSnippets.isEmpty {
                EditButton()
            }
        }
    }
}
