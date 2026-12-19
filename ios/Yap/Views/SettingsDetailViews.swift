import AppIntents
import SwiftUI
import UIKit
import YapCore

// MARK: - Action Button

/// Settings → Action Button: how to assign Yap Dictate, what it does, and a way to try it.
struct ActionButtonSetupView: View {
    @EnvironmentObject private var model: YapAppModel

    var body: some View {
        Form {
            Section {
                step("1.circle", "Open Settings → Action Button")
                step("2.circle", "Swipe to Controls, then tap Choose a Control")
                step("3.circle", "Search for Yap and pick Yap Dictate")

                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Label("Open Settings", systemImage: "arrow.up.forward.app")
                }
            } header: {
                Text("Set Up")
            } footer: {
                Text("Prefer Shortcuts? Swipe to Shortcut instead and pick Yap → Dictate & Copy. It does the same thing.")
            }

            Section {
                YapRowLabel("Press the Action Button and talk", systemImage: "mic")
                YapRowLabel("Yap records in the Dynamic Island and stays closed", systemImage: "waveform")
                YapRowLabel("It stops after a short pause, or press again", systemImage: "pause.circle")
                YapRowLabel("Cleaned-up text is copied to the clipboard", systemImage: "doc.on.clipboard")
                YapRowLabel(
                    model.pastesToMac
                        ? "It's pasted into what you're typing in on your Mac"
                        : "With a paired Mac, it's pasted there too",
                    systemImage: "macbook.and.iphone"
                )
                YapRowLabel("It's saved to history and synced to your Mac", systemImage: "clock.arrow.circlepath")
            } header: {
                Text("What It Does")
            } footer: {
                Text("The app you're in stays on screen: WhatsApp, Safari, the Lock Screen. Tap the Dynamic Island for Done and Cancel. Pasting on your Mac is controlled by Auto-Paste to Mac in Settings → Mac Sync.")
            }

            Section {
                YapRowLabel("Control Center: add a control, then Yap Dictate", systemImage: "switch.2")
                YapRowLabel("Lock Screen: customize, then a bottom corner", systemImage: "lock.iphone")
            } header: {
                Text("More Places")
            } footer: {
                Text("Yap Dictate works the same from Control Center and the Lock Screen, so it's there without an Action Button too.")
            }

            Section {
                Button {
                    model.beginQuickDictate()
                } label: {
                    Label("Try Quick Dictate", systemImage: "play.circle")
                }
                .accessibilityIdentifier("action_button_try")

                ShortcutsLink()
                    .shortcutsLinkStyle(.automaticOutline)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Action Button")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func step(_ symbol: String, _ text: String) -> some View {
        YapRowLabel(text, systemImage: symbol)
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
