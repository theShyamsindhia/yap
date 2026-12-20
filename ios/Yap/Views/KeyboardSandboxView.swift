import SwiftUI
import UIKit
import YapCore

/// Settings → Keyboard → Keyboard Sandbox: the keyboard itself, to try out without leaving
/// Yap. It is the same keyboard that appears in other apps.
///
/// The tab bar is hidden while this is on screen, so the keyboard sits at the bottom edge
/// the way it does in any app, with nothing stacked under it.
struct KeyboardSandboxView: View {
    @EnvironmentObject private var model: YapAppModel
    @Environment(\.colorScheme) private var colorScheme

    @State private var sandboxText: String = ""
    @State private var undoStack: [String] = []
    @State private var keyboardHeight: CGFloat = YapKeyboardMetrics.voiceDeckHeight
    @State private var note: String? = nil
    /// The bar offers Copy and Insert Again for the dictation that was just inserted.
    @State private var showsResultActions = false

    private var wordCount: Int {
        sandboxText.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    var body: some View {
        List {
            sandboxSection
            bridgeSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Keyboard Sandbox")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Reset Text") {
                    resetText()
                }
                .disabled(sandboxText.isEmpty && undoStack.isEmpty)
                .accessibilityIdentifier("keyboard_sandbox_reset")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            keyboardPanel
        }
        .onDisappear {
            // Leaving with the microphone open would leave a dictation with nowhere to go.
            if model.sandboxPhase.isListening {
                model.cancelDictation()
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
                        Text("Type on the keys, hold the mic and talk, or tap it for hands-free.")
                            .foregroundStyle(.tertiary)
                    } else {
                        Text(sandboxText)
                            .foregroundStyle(.primary)
                    }
                }
                .font(.body)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 96, maxHeight: 168)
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
                    .accessibilityIdentifier("keyboard_sandbox_copy")
                    Button("Clear") {
                        pushUndoSnapshot()
                        sandboxText = ""
                        showsResultActions = false
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("keyboard_sandbox_clear")
                }
                .font(.subheadline)
            }
        } footer: {
            Text("This is the same keyboard that appears in other apps. Nothing typed here is kept.")
        }
    }

    /// Whether dictating from the keyboard in another app would work right now.
    private var bridgeSection: some View {
        Section {
            LabeledContent {
                HStack(spacing: 5) {
                    Circle()
                        .fill(model.isVoiceBridgeWarm ? YapTheme.success : Color(uiColor: .systemGray3))
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    // Re-read every 20 s so the end of the window shows up unprompted.
                    TimelineView(.periodic(from: .now, by: 20)) { _ in
                        Text(bridgeStatus)
                            .monospacedDigit()
                    }
                }
            } label: {
                YapRowLabel("Voice Bridge", systemImage: "dot.radiowaves.left.and.right")
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("keyboard_sandbox_bridge_status")
        }
    }

    private var bridgeStatus: String {
        guard let until = model.bridgeWarmUntil else { return "Off" }
        if model.isVoiceBridgeStarting { return "Turning on…" }
        guard model.isVoiceBridgeWarm else { return "Paused" }
        return "On until \(until.formatted(date: .omitted, time: .shortened))"
    }

    // MARK: - Live Keyboard

    private var keyboardPanel: some View {
        let palette = YapKeyboardPalette.resolve(colorScheme)
        return YapKeyboardView(
            phase: model.sandboxPhase,
            liveText: model.livePartialText,
            audioLevel: model.audioLevel,
            note: note,
            showsResultActions: showsResultActions && model.sandboxLastResult != nil,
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
                onVoiceCancel: {
                    if model.sandboxPhase.isListening {
                        model.cancelDictation()
                    }
                },
                onInsertText: {
                    showsResultActions = false
                    insertIntoSandbox($0)
                },
                onDeleteBackward: {
                    showsResultActions = false
                    deleteLastCharacter()
                },
                onDeleteWord: {
                    showsResultActions = false
                    deleteLastWord()
                },
                onNewLine: {
                    showsResultActions = false
                    insertIntoSandbox("\n")
                },
                onUndo: { performUndo() },
                onCopyLast: {
                    if let last = model.sandboxLastResult {
                        model.copyToClipboard(last)
                        flash("Copied")
                    }
                },
                onInsertLastAgain: {
                    if let last = model.sandboxLastResult {
                        insertIntoSandbox(last + " ")
                        flash("Inserted")
                    }
                },
                onCatchUpWindowChange: { model.setCatchUpWindow($0) },
                onNextKeyboard: nil,
                onLayoutChange: { isQwerty, drawerOpen in
                    withAnimation(.snappy(duration: 0.2)) {
                        keyboardHeight = YapKeyboardMetrics.height(isQwerty: isQwerty, drawerOpen: drawerOpen)
                    }
                }
            )
        )
        .frame(height: keyboardHeight)
        .padding(.horizontal, 3)
        .padding(.top, 6)
        .padding(.bottom, 4)
        // The keyboard's own backdrop, edge to edge and down under the home indicator, the
        // way a keyboard sits in any app. The tab bar is hidden on this page.
        .background(palette.backdrop.ignoresSafeArea(edges: .bottom))
    }

    private func startSandboxDictation(_ trigger: YapDictationTrigger) {
        showsResultActions = false
        model.sandboxStart(trigger: trigger) { dictated in
            insertIntoSandbox(dictated + " ")
            showsResultActions = true
            flash(model.settings.autoCopyDictations ? "Inserted · Copied" : "Inserted")
        }
    }

    // MARK: - Sandbox Text Helpers

    private func flash(_ message: String) {
        note = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.4))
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

    /// "Reset Text": the editor and everything Undo remembers.
    private func resetText() {
        sandboxText = ""
        undoStack = []
        showsResultActions = false
        note = nil
    }
}
