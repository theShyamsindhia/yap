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
    /// The bar offers Copy and Insert Again for the dictation that was just inserted.
    @State private var showsResultActions = false

    private var wordCount: Int {
        sandboxText.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    var body: some View {
        NavigationStack {
            List {
                // What still has to be done comes first, above the keyboard that is pinned
                // to the bottom. Once it is done it shrinks to one "Ready" row further down.
                if !model.keyboardSetup.isReady {
                    setupSection
                }
                sandboxSection
                keyboardSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Keyboard")
            .navigationBarTitleDisplayMode(.large)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                keyboardPanel
            }
        }
    }

    // MARK: - Set Up

    private var setupSection: some View {
        Section {
            Text(setupInstruction)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("keyboard_setup_instruction")

            Button {
                openSystemSettings()
            } label: {
                Label("Open Settings", systemImage: "arrow.up.forward.app")
            }
            .accessibilityIdentifier("keyboard_open_settings_button")
        } header: {
            Text("Set Up")
        } footer: {
            Text("Full Access lets the keyboard reach Yap for on-device dictation. Nothing you type leaves your iPhone.")
        }
    }

    /// Matches where "Open Settings" lands: Yap's own page in Settings, which has a
    /// Keyboards row.
    private var setupInstruction: String {
        switch model.keyboardSetup {
        case .notAdded, .ready:
            return "Open Settings → Keyboards → turn on Yap Keyboard and Allow Full Access."
        case .needsFullAccess:
            return "Open Settings → Keyboards → turn on Allow Full Access, then switch to Yap Keyboard with the Globe key."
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
                        showsResultActions = false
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

    // MARK: - Yap Keyboard Controls

    private var keyboardSection: some View {
        Section {
            if model.keyboardSetup.isReady {
                LabeledContent("Yap Keyboard") {
                    HStack(spacing: 5) {
                        Text("Ready")
                        Image(systemName: "checkmark")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(YapTheme.success)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("keyboard_setup_ready")
            }

            VoiceBridgeToggleRow()

            Picker("Stay Ready For", selection: Binding(
                get: { model.settings.bridgeKeepWarmMinutes },
                set: { model.setKeepWarmMinutes($0) }
            )) {
                ForEach(YapSettings.keepWarmChoices, id: \.self) { minutes in
                    Text(YapSettings.keepWarmLabel(minutes)).tag(minutes)
                }
            }
            .accessibilityIdentifier("settings_keep_warm")

            Toggle("Listen When Keyboard Appears", isOn: Binding(
                get: { model.settings.autoListenOnKeyboardAppear },
                set: { model.settings.autoListenOnKeyboardAppear = $0; model.saveSettings() }
            ))
            .accessibilityIdentifier("settings_auto_listen")
        } header: {
            Text("Yap Keyboard")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if let message = model.voiceBridgeMessage {
                    Text(message)
                        .foregroundStyle(YapTheme.danger)
                        .accessibilityIdentifier("voice_bridge_message")
                }
                Text("Dictate in any app without opening Yap. The microphone stays on; audio is discarded unless you're dictating. Five minutes is enough for most: every dictation starts the time over.")
            }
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
        .padding(.bottom, 9)
        // A keyboard-colored panel that ends above the tab bar. It does not run on behind
        // the floating tab bar, where it used to show as a gray shelf.
        .background(palette.backdrop, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .padding(.horizontal, 6)
        .padding(.top, 6)
        .padding(.bottom, 8)
        // Behind the panel and the tab bar is plain page, so the list ends at the panel
        // instead of showing through in the gap under it.
        .background(YapTheme.background.ignoresSafeArea(edges: .bottom))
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

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

/// The one control for the keyboard voice bridge: a switch that says what state it is in.
/// On: "On until 3:11 AM". The microphone was taken away: "Paused". Otherwise "Off".
struct VoiceBridgeToggleRow: View {
    @EnvironmentObject private var model: YapAppModel

    var body: some View {
        Toggle(isOn: Binding(
            get: { model.bridgeWarmUntil != nil },
            set: { isOn in
                guard isOn != (model.bridgeWarmUntil != nil) else { return }
                YapHaptics.light()
                if isOn {
                    model.startVoiceBridge()
                } else {
                    model.stopVoiceBridge()
                }
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Voice Bridge")
                // Re-read every 20 s so "Paused" and the end of the window show up unprompted.
                TimelineView(.periodic(from: .now, by: 20)) { _ in
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .accessibilityIdentifier("voice_bridge_toggle")
    }

    private var status: String {
        guard let until = model.bridgeWarmUntil else { return "Off" }
        if model.isVoiceBridgeStarting { return "Turning on…" }
        guard model.isVoiceBridgeWarm else { return "Paused" }
        return "On until \(until.formatted(date: .omitted, time: .shortened))"
    }
}
