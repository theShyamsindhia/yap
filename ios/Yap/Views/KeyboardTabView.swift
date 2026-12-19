import SwiftUI
import UIKit
import YapCore

struct KeyboardTabView: View {
    @EnvironmentObject private var model: YapAppModel
    @State private var sandboxText: String = ""
    @State private var undoStack: [String] = []
    @State private var showSetupChecklist: Bool = true
    @FocusState private var isEditorFocused: Bool

    private var wordCount: Int {
        sandboxText.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 14) {
                        setupChecklistCard
                        sandboxEditorCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 12)
                }
                .scrollDismissesKeyboard(.interactively)

                Divider()

                // Live interactive YapKeyboardView (exact same component hosted by YapKeyboard.appex)
                YapKeyboardView(
                    sessionState: model.keyboardSession,
                    hasFullAccess: true,
                    needsInputModeSwitchKey: true,
                    canUndo: !undoStack.isEmpty,
                    snippets: model.settings.snippets,
                    turns: model.turns,
                    privacyLockEnabled: model.settings.privacyLockEnabled,
                    defaultCatchUpWindow: model.settings.defaultCatchUpWindow,
                    onDictateTap: {
                        isEditorFocused = false
                        model.toggleDictation(source: .keyboard) { dictated in
                            insertIntoSandbox(dictated + " ")
                        }
                    },
                    onInsertText: { text in
                        isEditorFocused = false
                        insertIntoSandbox(text)
                    },
                    onDeleteBackward: {
                        isEditorFocused = false
                        deleteLastCharacter()
                    },
                    onDeleteWord: {
                        isEditorFocused = false
                        deleteLastWord()
                    },
                    onNewLine: {
                        isEditorFocused = false
                        insertIntoSandbox("\n")
                    },
                    onUndo: {
                        isEditorFocused = false
                        performUndo()
                    },
                    onNextKeyboard: {
                        isEditorFocused = false
                        YapHaptics.light()
                    },
                    onOpenSettings: {
                        isEditorFocused = false
                        openSystemSettings()
                    }
                )
            }
            .background(YapTheme.background.ignoresSafeArea())
            .navigationTitle("Yap Keyboard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if isEditorFocused {
                        Button("Done") {
                            isEditorFocused = false
                        }
                        .font(.caption.weight(.bold))
                        .foregroundStyle(YapTheme.accent)
                    } else {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                showSetupChecklist.toggle()
                            }
                        } label: {
                            Text(showSetupChecklist ? "Hide Setup" : "Setup Steps")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(YapTheme.accent)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Setup Checklist

    @ViewBuilder
    private var setupChecklistCard: some View {
        if showSetupChecklist {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Enable Yap Keyboard", systemImage: "keyboard.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(YapTheme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer()
                    Text("<25 MB RAM")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(YapTheme.success)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(YapTheme.success.opacity(0.14), in: Capsule())
                }

                checklistRow(
                    step: "1",
                    title: "Add Yap Keyboard",
                    detail: "Settings → General → Keyboard → Keyboards → Add New Keyboard → Yap"
                )
                checklistRow(
                    step: "2",
                    title: "Enable Allow Full Access",
                    detail: "Required so Yap Keyboard can connect to the local on-device voice bridge & shared Catch-Up."
                )

                Button {
                    openSystemSettings()
                } label: {
                    Label("Open iOS Settings", systemImage: "gearshape.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(YapTheme.accent, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("keyboard_open_settings_button")
            }
            .padding(12)
            .background(YapTheme.surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(YapTheme.border, lineWidth: 1))
        }
    }

    private func checklistRow(step: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Text(step)
                .font(.caption2.weight(.heavy))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(YapTheme.accent, in: Circle())
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(YapTheme.textPrimary)
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(YapTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Live Keyboard Sandbox TextEditor

    private var sandboxEditorCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Live Keyboard Sandbox", systemImage: "text.cursor")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(YapTheme.accent)
                Spacer()
                Text("\(wordCount) words")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(YapTheme.textSecondary)
                if !sandboxText.isEmpty {
                    Button("Copy") {
                        model.copyToClipboard(sandboxText)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(YapTheme.accent)

                    Button("Clear") {
                        pushUndoSnapshot()
                        sandboxText = ""
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(YapTheme.textSecondary)
                }
            }

            ZStack(alignment: .topLeading) {
                if sandboxText.isEmpty {
                    Text("Test the live Yap Keyboard below — tap Dictate, open Catch-Up to insert a 5m/10m/15m summary, tap Snippets, or switch to ABC QWERTY.")
                        .font(.subheadline)
                        .foregroundStyle(YapTheme.textSecondary.opacity(0.75))
                        .padding(.top, 8)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }

                TextEditor(text: $sandboxText)
                    .font(.body)
                    .foregroundStyle(YapTheme.textPrimary)
                    .scrollContentBackground(.hidden)
                    .focused($isEditorFocused)
                    .frame(minHeight: 112, maxHeight: 170)
                    .accessibilityIdentifier("keyboard_sandbox_editor")
            }
            .padding(8)
            .background(YapTheme.surfaceElevated.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
        }
        .padding(12)
        .background(YapTheme.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(YapTheme.border, lineWidth: 1))
    }

    // MARK: - Sandbox Text Helpers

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
