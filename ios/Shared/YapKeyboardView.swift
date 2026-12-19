import SwiftUI
import YapCore

/// Shared SwiftUI dictation keyboard used by BOTH the real `YapKeyboard` App Extension
/// (`UIInputViewController`) and the Host App's live Keyboard Sandbox.
public struct YapKeyboardView: View {
    public enum DeckMode {
        case voice
        case qwerty
    }

    public var sessionState: YapKeyboardSessionState
    public var hasFullAccess: Bool
    public var needsInputModeSwitchKey: Bool
    public var canUndo: Bool
    public var snippets: [YapSnippet]
    public var turns: [YapTranscriptTurn]
    public var privacyLockEnabled: Bool
    public var defaultCatchUpWindow: YapCatchUpWindow

    public var onDictateTap: () -> Void
    public var onInsertText: (String) -> Void
    public var onDeleteBackward: () -> Void
    public var onDeleteWord: () -> Void
    public var onNewLine: () -> Void
    public var onUndo: () -> Void
    public var onNextKeyboard: (() -> Void)?
    public var onOpenSettings: (() -> Void)?

    @State private var deckMode: DeckMode = .voice
    @State private var showCatchUpTray: Bool = false
    @State private var showSnippetsTray: Bool = false
    @State private var selectedWindow: YapCatchUpWindow
    @State private var isShiftEnabled: Bool = false
    @State private var insertedToast: String? = nil

    private let recapEngine = YapQuickRecapEngine()

    public init(
        sessionState: YapKeyboardSessionState,
        hasFullAccess: Bool,
        needsInputModeSwitchKey: Bool,
        canUndo: Bool,
        snippets: [YapSnippet],
        turns: [YapTranscriptTurn],
        privacyLockEnabled: Bool,
        defaultCatchUpWindow: YapCatchUpWindow = .tenMinutes,
        onDictateTap: @escaping () -> Void,
        onInsertText: @escaping (String) -> Void,
        onDeleteBackward: @escaping () -> Void,
        onDeleteWord: @escaping () -> Void,
        onNewLine: @escaping () -> Void,
        onUndo: @escaping () -> Void,
        onNextKeyboard: (() -> Void)? = nil,
        onOpenSettings: (() -> Void)? = nil
    ) {
        self.sessionState = sessionState
        self.hasFullAccess = hasFullAccess
        self.needsInputModeSwitchKey = needsInputModeSwitchKey
        self.canUndo = canUndo
        self.snippets = snippets
        self.turns = turns
        self.privacyLockEnabled = privacyLockEnabled
        self.defaultCatchUpWindow = defaultCatchUpWindow
        self.onDictateTap = onDictateTap
        self.onInsertText = onInsertText
        self.onDeleteBackward = onDeleteBackward
        self.onDeleteWord = onDeleteWord
        self.onNewLine = onNewLine
        self.onUndo = onUndo
        self.onNextKeyboard = onNextKeyboard
        self.onOpenSettings = onOpenSettings
        self._selectedWindow = State(initialValue: defaultCatchUpWindow)
    }

    private var currentCatchUp: YapCatchUpSummary {
        recapEngine.summarize(
            turns: turns,
            window: selectedWindow,
            privacyLockEnabled: privacyLockEnabled
        )
    }

    private var isListening: Bool {
        sessionState.status == .listening || sessionState.status == .connecting
    }

    public var body: some View {
        VStack(spacing: 8) {
            utilityToolbar

            if showCatchUpTray {
                catchUpTray
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if showSnippetsTray {
                snippetsTray
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if !hasFullAccess {
                fullAccessBanner
            }

            if deckMode == .voice {
                voiceDeck
            } else {
                qwertyDeck
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(YapTheme.background)
        .animation(.snappy(duration: 0.2), value: showCatchUpTray)
        .animation(.snappy(duration: 0.2), value: showSnippetsTray)
        .animation(.snappy(duration: 0.2), value: deckMode)
    }

    // MARK: - Top Utility Strip

    private var utilityToolbar: some View {
        HStack(spacing: 6) {
            // Brand / Live Status Pill
            HStack(spacing: 5) {
                Circle()
                    .fill(isListening ? YapTheme.accent : YapTheme.success)
                    .frame(width: 7, height: 7)
                Text(statusPillText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(YapTheme.textPrimary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(YapTheme.surface, in: Capsule())
            .overlay(Capsule().stroke(YapTheme.border, lineWidth: 1))

            Spacer(minLength: 2)

            toolbarButton(
                title: "Catch-Up",
                systemImage: "sparkles",
                isActive: showCatchUpTray
            ) {
                YapHaptics.light()
                showCatchUpTray.toggle()
                if showCatchUpTray { showSnippetsTray = false }
            }

            toolbarButton(
                title: "Snippets",
                systemImage: "text.badge.plus",
                isActive: showSnippetsTray
            ) {
                YapHaptics.light()
                showSnippetsTray.toggle()
                if showSnippetsTray { showCatchUpTray = false }
            }

            Button {
                YapHaptics.light()
                onUndo()
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(canUndo ? YapTheme.textPrimary : YapTheme.textSecondary.opacity(0.45))
                    .frame(width: 32, height: 30)
                    .background(YapTheme.surface, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(YapTheme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(!canUndo)
            .accessibilityLabel("Undo")

            Button {
                YapHaptics.light()
                deckMode = (deckMode == .voice) ? .qwerty : .voice
            } label: {
                Text(deckMode == .voice ? "ABC" : "Mic")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(deckMode == .qwerty ? Color.white : YapTheme.textPrimary)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(
                        deckMode == .qwerty ? YapTheme.accent : YapTheme.surface,
                        in: RoundedRectangle(cornerRadius: 8)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(deckMode == .qwerty ? Color.clear : YapTheme.border, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(deckMode == .voice ? "Switch to QWERTY keyboard" : "Switch to Voice dictation")
        }
    }

    private var statusPillText: String {
        if let toast = insertedToast {
            return toast
        }
        switch sessionState.status {
        case .listening:
            return "Listening"
        case .connecting:
            return "Starting…"
        case .processing:
            return "Formatting"
        case .error:
            return "Bridge Idle"
        default:
            return "Yap Local"
        }
    }

    private func toolbarButton(
        title: String,
        systemImage: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(isActive ? Color.white : YapTheme.textPrimary)
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(
                isActive ? YapTheme.accent : YapTheme.surface,
                in: RoundedRectangle(cornerRadius: 8)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isActive ? Color.clear : YapTheme.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Quick Catch-Up Tray (5m / 10m / 15m)

    private var catchUpTray: some View {
        let summary = currentCatchUp
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Quick Catch-Up")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(YapTheme.textPrimary)

                HStack(spacing: 4) {
                    ForEach(YapCatchUpWindow.allCases) { window in
                        Button {
                            YapHaptics.light()
                            selectedWindow = window
                        } label: {
                            Text(window.shortLabel)
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(selectedWindow == window ? Color.white : YapTheme.textSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    selectedWindow == window ? YapTheme.accent : YapTheme.surfaceElevated,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }

                Spacer()

                Button {
                    guard !summary.isPrivacyLocked && !summary.isEmpty else { return }
                    YapHaptics.success()
                    onInsertText(summary.shareableText + "\n")
                    flashToast("Inserted \(selectedWindow.shortLabel)")
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down.doc.fill")
                            .font(.caption2)
                        Text("Insert")
                            .font(.caption.weight(.bold))
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        (!summary.isPrivacyLocked && !summary.isEmpty) ? YapTheme.accent : YapTheme.textSecondary.opacity(0.4),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .disabled(summary.isPrivacyLocked || summary.isEmpty)
            }

            if summary.isPrivacyLocked {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(YapTheme.warning)
                    Text("Privacy Lock is on. Unlock in Yap Settings to view Catch-Up.")
                        .font(.caption)
                        .foregroundStyle(YapTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if summary.isEmpty {
                Text("No spoken turns in the last \(selectedWindow.displayTitle). Start Ambient or load a sample conversation in Yap.")
                    .font(.caption)
                    .foregroundStyle(YapTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(summary.headline)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(YapTheme.accent)
                    ForEach(Array(summary.bullets.prefix(3).enumerated()), id: \.offset) { _, bullet in
                        HStack(alignment: .top, spacing: 5) {
                            Text("•")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(YapTheme.accent)
                            Text(bullet)
                                .font(.caption)
                                .foregroundStyle(YapTheme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(YapTheme.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(YapTheme.border, lineWidth: 1))
    }

    // MARK: - Snippets Tray

    private var snippetsTray: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(snippets) { snippet in
                    Button {
                        YapHaptics.light()
                        onInsertText(snippet.expansion + " ")
                        flashToast(snippet.label)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "bolt.fill")
                                .font(.caption2)
                                .foregroundStyle(YapTheme.accent)
                            Text(snippet.label)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(YapTheme.textPrimary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(YapTheme.surface, in: Capsule())
                        .overlay(Capsule().stroke(YapTheme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - Full Access Banner

    private var fullAccessBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.shield.fill")
                .foregroundStyle(YapTheme.warning)
            Text("Enable Allow Full Access in iOS Settings for live on-device voice bridge.")
                .font(.caption2)
                .foregroundStyle(YapTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let onOpenSettings {
                Button("Fix", action: onOpenSettings)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(YapTheme.accent)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(YapTheme.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Voice Deck

    private var voiceDeck: some View {
        VStack(spacing: 8) {
            // Live Transcript Preview Strip
            if !sessionState.partialText.isEmpty || isListening {
                HStack(spacing: 8) {
                    YapWaveformView(
                        level: sessionState.audioLevel,
                        isActive: isListening,
                        barCount: 7,
                        tint: YapTheme.accent,
                        maxBarHeight: 18
                    )
                    Text(sessionState.partialText.isEmpty ? "Speak clearly — formatting locally…" : sessionState.partialText)
                        .font(.subheadline)
                        .foregroundStyle(YapTheme.textPrimary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(YapTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(YapTheme.accent.opacity(0.45), lineWidth: 1))
            }

            // Main Tactile Dictate Button
            Button {
                YapHaptics.medium()
                onDictateTap()
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Color.white.opacity(0.22))
                            .frame(width: 44, height: 44)
                        Image(systemName: isListening ? "stop.fill" : "mic.fill")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(Color.white)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(isListening ? "Tap to Finish & Insert" : "Tap to Dictate")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(Color.white)
                        Text(isListening ? "\(sessionState.engineLabel) · Live on-device" : "\(sessionState.engineLabel) · Private & offline")
                            .font(.caption)
                            .foregroundStyle(Color.white.opacity(0.86))
                    }

                    Spacer()

                    YapWaveformView(
                        level: sessionState.audioLevel,
                        isActive: isListening,
                        barCount: 6,
                        tint: .white,
                        maxBarHeight: 24
                    )
                }
                .padding(.horizontal, 16)
                .frame(height: 68)
                .background(YapTheme.accentGradient, in: RoundedRectangle(cornerRadius: 18))
                .shadow(color: YapTheme.accent.opacity(isListening ? 0.35 : 0.18), radius: 10, y: 4)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(isListening ? "Finish and Insert Dictation" : "Tap to Dictate")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("yap_keyboard_dictate_button")

            // Bottom Action Row: Globe | Del Word | Space | Backspace | Return
            HStack(spacing: 6) {
                if needsInputModeSwitchKey, let onNextKeyboard {
                    keyCapButton(width: 42, action: onNextKeyboard) {
                        Image(systemName: "globe")
                            .font(.callout.weight(.medium))
                    }
                    .accessibilityLabel("Next Keyboard")
                }

                keyCapButton(width: 72) {
                    YapHaptics.light()
                    onDeleteWord()
                } label: {
                    Text("Del Word")
                        .font(.caption.weight(.semibold))
                }

                keyCapButton(maxWidth: .infinity) {
                    YapHaptics.light()
                    onInsertText(" ")
                } label: {
                    Text("space")
                        .font(.subheadline.weight(.medium))
                }

                keyCapButton(width: 46) {
                    YapHaptics.light()
                    onDeleteBackward()
                } label: {
                    Image(systemName: "delete.left")
                        .font(.callout.weight(.medium))
                }
                .accessibilityLabel("Backspace")

                Button {
                    YapHaptics.light()
                    onNewLine()
                } label: {
                    Text("return")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .frame(width: 72, height: 42)
                        .background(YapTheme.accent, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Compact QWERTY Fallback Deck

    private let row1 = ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"]
    private let row2 = ["a", "s", "d", "f", "g", "h", "j", "k", "l"]
    private let row3 = ["z", "x", "c", "v", "b", "n", "m"]

    private var qwertyDeck: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                ForEach(row1, id: \.self) { char in
                    letterKey(char)
                }
            }

            HStack(spacing: 4) {
                ForEach(row2, id: \.self) { char in
                    letterKey(char)
                }
            }
            .padding(.horizontal, 14)

            HStack(spacing: 4) {
                Button {
                    YapHaptics.light()
                    isShiftEnabled.toggle()
                } label: {
                    Image(systemName: isShiftEnabled ? "shift.fill" : "shift")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(isShiftEnabled ? Color.white : YapTheme.textPrimary)
                        .frame(width: 38, height: 38)
                        .background(
                            isShiftEnabled ? YapTheme.accent : YapTheme.surfaceElevated,
                            in: RoundedRectangle(cornerRadius: 7)
                        )
                }
                .buttonStyle(.plain)

                ForEach(row3, id: \.self) { char in
                    letterKey(char)
                }

                Button {
                    YapHaptics.light()
                    onDeleteBackward()
                } label: {
                    Image(systemName: "delete.left")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(YapTheme.textPrimary)
                        .frame(width: 38, height: 38)
                        .background(YapTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 6) {
                if needsInputModeSwitchKey, let onNextKeyboard {
                    keyCapButton(width: 38, height: 38, action: onNextKeyboard) {
                        Image(systemName: "globe")
                    }
                }

                Button {
                    YapHaptics.medium()
                    deckMode = .voice
                    onDictateTap()
                } label: {
                    Image(systemName: "mic.fill")
                        .font(.callout.weight(.bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 46, height: 38)
                        .background(YapTheme.accent, in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)

                keyCapButton(maxWidth: .infinity, height: 38) {
                    YapHaptics.light()
                    onInsertText(" ")
                } label: {
                    Text("space")
                        .font(.subheadline)
                }

                keyCapButton(width: 38, height: 38) {
                    YapHaptics.light()
                    onInsertText(".")
                } label: {
                    Text(".")
                        .font(.headline)
                }

                Button {
                    YapHaptics.light()
                    onNewLine()
                } label: {
                    Text("return")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 64, height: 38)
                        .background(YapTheme.accent, in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func letterKey(_ raw: String) -> some View {
        let display = isShiftEnabled ? raw.uppercased() : raw
        return Button {
            YapHaptics.light()
            onInsertText(display)
            if isShiftEnabled {
                isShiftEnabled = false
            }
        } label: {
            Text(display)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(YapTheme.textPrimary)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(YapTheme.surface, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(YapTheme.border, lineWidth: 0.7))
        }
        .buttonStyle(.plain)
    }

    private func keyCapButton<Content: View>(
        width: CGFloat? = nil,
        maxWidth: CGFloat? = nil,
        height: CGFloat = 42,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> Content
    ) -> some View {
        Button(action: action) {
            label()
                .foregroundStyle(YapTheme.textPrimary)
                .frame(width: width)
                .frame(maxWidth: maxWidth)
                .frame(height: height)
                .background(YapTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(YapTheme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func flashToast(_ message: String) {
        insertedToast = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            if insertedToast == message {
                insertedToast = nil
            }
        }
    }
}
