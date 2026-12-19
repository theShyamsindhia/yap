import SwiftUI
import UIKit
import YapCore

struct KeyboardTabView: View {
    @EnvironmentObject private var model: YapAppModel
    @Environment(\.colorScheme) private var colorScheme

    @State private var sandboxText: String = ""
    @State private var undoStack: [String] = []
    @State private var keyboardHeight: CGFloat = YapKeyboardMetrics.voiceDeckHeight
    @State private var note: String? = nil

    private var wordCount: Int {
        sandboxText.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    var body: some View {
        NavigationStack {
            List {
                sandboxSection
                setupSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Keyboard")
            .navigationBarTitleDisplayMode(.large)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                keyboardPanel
            }
        }
    }

    // MARK: - Try It

    private var sandboxSection: some View {
        Section {
            ScrollView {
                // Read-only on purpose: the system keyboard would cover the one being tried out.
                Group {
                    if sandboxText.isEmpty {
                        Text("Hold the mic and talk, or tap it for hands-free.")
                            .foregroundStyle(.tertiary)
                    } else {
                        Text(sandboxText)
                            .foregroundStyle(.primary)
                    }
                }
                .font(.body)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 72, maxHeight: 120)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Sandbox text")
            .accessibilityValue(sandboxText)
            .accessibilityIdentifier("keyboard_sandbox_editor")

            if !sandboxText.isEmpty {
                HStack {
                    Text("\(wordCount) words")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer()
                    Button("Copy") {
                        model.copyToClipboard(sandboxText)
                        flash("Copied")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Button("Clear") {
                        pushUndoSnapshot()
                        sandboxText = ""
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .font(.subheadline)
            }
        } header: {
            Text("Try It")
        } footer: {
            Text("This is the same keyboard that appears in other apps.")
        }
    }

    // MARK: - Set Up

    private var setupSection: some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add Yap Keyboard")
                    Text("Settings → General → Keyboard → Keyboards → Add New Keyboard → Yap")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "1.circle")
                    .foregroundStyle(.secondary)
            }

            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Allow Full Access")
                    Text("Lets the keyboard reach Yap for on-device dictation. Nothing you type leaves your iPhone.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "2.circle")
                    .foregroundStyle(.secondary)
            }

            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Switch with the Globe key")
                    Text("The first dictation opens Yap for a moment. After that you stay in your app.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "3.circle")
                    .foregroundStyle(.secondary)
            }

            Button {
                openSystemSettings()
            } label: {
                Label("Open Settings", systemImage: "arrow.up.forward.app")
            }
            .accessibilityIdentifier("keyboard_open_settings_button")
        } header: {
            Text("Set Up")
        } footer: {
            // iOS draws its own dictation mic under every keyboard, Yap's included.
            Text("Tip: Turn off iOS Settings → General → Keyboard → Enable Dictation if you want to hide Apple's bottom-right mic icon.")
                .accessibilityIdentifier("keyboard_setup_dictation_tip")
        }
    }

    // MARK: - Live Keyboard

    private var keyboardPanel: some View {
        let palette = YapKeyboardPalette.resolve(colorScheme)
        return YapKeyboardView(
            phase: model.sandboxPhase,
            liveText: model.livePartialText,
            audioLevel: model.audioLevel,
            note: note,
            lastResult: model.sandboxLastResult,
            needsInputModeSwitchKey: false,
            canUndo: !undoStack.isEmpty,
            snippets: model.settings.activeSnippets,
            turns: model.turns,
            privacyLockEnabled: model.settings.privacyLockEnabled,
            defaultCatchUpWindow: model.settings.defaultCatchUpWindow,
            paintsBackdrop: false,
            actions: YapKeyboardActions(
                onVoiceTap: {
                    if model.sandboxPhase.isListening {
                        model.stopDictation()
                    } else {
                        startSandboxDictation(.tap)
                    }
                },
                onVoiceHoldBegan: {
                    if model.sandboxPhase.isListening {
                        model.stopDictation()
                    } else {
                        startSandboxDictation(.hold)
                    }
                },
                onVoiceHoldEnded: {
                    if model.sandboxPhase == .listening(hold: true) {
                        model.stopDictation()
                    }
                },
                onInsertText: { insertIntoSandbox($0) },
                onDeleteBackward: { deleteLastCharacter() },
                onDeleteWord: { deleteLastWord() },
                onNewLine: { insertIntoSandbox("\n") },
                onUndo: { performUndo() },
                onCopyLast: {
                    if let last = model.sandboxLastResult {
                        model.copyToClipboard(last)
                        flash("Copied")
                    }
                },
                onPasteLast: {
                    if let last = model.sandboxLastResult {
                        insertIntoSandbox(last + " ")
                        flash("Inserted")
                    }
                },
                onNextKeyboard: nil,
                onLayoutChange: { isQwerty, drawerOpen in
                    withAnimation(.snappy(duration: 0.2)) {
                        keyboardHeight = YapKeyboardMetrics.height(isQwerty: isQwerty, drawerOpen: drawerOpen)
                    }
                }
            )
        )
        .frame(height: keyboardHeight)
        .padding(.bottom, 10)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 26, topTrailingRadius: 26, style: .continuous)
                .fill(palette.backdrop)
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private func startSandboxDictation(_ trigger: YapDictationTrigger) {
        model.sandboxStart(trigger: trigger) { dictated in
            insertIntoSandbox(dictated + " ")
            flash(model.settings.autoCopyDictations ? "Inserted · Copied" : "Inserted")
        }
    }

    // MARK: - Sandbox Text Helpers

    private func flash(_ message: String) {
        note = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.2))
            if note == message {
                note = nil
            }
        }
    }

    private func pushUndoSnapshot() {
        undoStack.append(sandboxText)
        if undoStack.count > 25 {
            undoStack.removeFirst()
        }
    }

    private func insertIntoSandbox(_ text: String) {
        pushUndoSnapshot()
        sandboxText.append(text)
    }

    private func deleteLastCharacter() {
        guard !sandboxText.isEmpty else { return }
        pushUndoSnapshot()
        sandboxText.removeLast()
    }

    private func deleteLastWord() {
        guard !sandboxText.isEmpty else { return }
        pushUndoSnapshot()
        var s = sandboxText
        while let last = s.last, last.isWhitespace {
            s.removeLast()
        }
        while let last = s.last, !last.isWhitespace {
            s.removeLast()
        }
        sandboxText = s
    }

    private func performUndo() {
        guard let previous = undoStack.popLast() else { return }
        sandboxText = previous
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}
