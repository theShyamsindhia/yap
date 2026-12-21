import SwiftUI
import UIKit
import YapCore

// MARK: - State, Metrics & Palette

/// What the voice key is doing. Derived by the host (keyboard extension or in-app sandbox).
public enum YapKeyboardVoicePhase: Equatable, Sendable {
    /// The voice bridge is live: hold or tap to dictate without leaving the current app.
    case ready
    /// Waiting for Yap to answer. Bounded by `YapBridgeTiming.wakeAckTimeout`, never indefinite.
    case connecting
    case listening(hold: Bool)
    case processing
    /// Yap is suspended, so the next tap opens it once to take the microphone.
    case needsWake
    case needsFullAccess

    public var isListening: Bool {
        if case .listening = self { return true }
        return false
    }

    public var isBusy: Bool {
        switch self {
        case .connecting, .listening, .processing: return true
        case .ready, .needsWake, .needsFullAccess: return false
        }
    }
}

/// Geometry of the SwiftUI part of the keyboard: the bar, the voice deck and its drawers.
/// The letter keys are measured by `YapKeyLayoutEngine`, from the keyboard's own width.
public enum YapKeyboardMetrics {
    public static let barHeight: CGFloat = 38
    public static let keyHeight: CGFloat = 43
    public static let rowGap: CGFloat = 11
    public static let keyGap: CGFloat = 7
    public static let topInset: CGFloat = 3
    /// Room for the window picker and five lines of Catch-Up, so a bullet is never cut
    /// through the middle.
    public static let drawerHeight: CGFloat = 128

    /// Dictation deck: bar, voice key, one key row.
    public static let voiceDeckHeight: CGFloat = 226
    /// Dictation deck with the Catch-Up or Snippets drawer open.
    public static let drawerDeckHeight: CGFloat = voiceDeckHeight + drawerHeight
    /// The width assumed for the letter keys before the keyboard has been laid out once.
    public static let assumedWidth: CGFloat = 390

    /// Height the keyboard asks the system for. `compact` is landscape on iPhone.
    ///
    /// - Parameter width: the keyboard's own width. The letter keys' height follows the
    ///   layout engine's measurements for it: bar, four rows and the reserves round them.
    public static func height(
        isQwerty: Bool,
        drawerOpen: Bool,
        compact: Bool = false,
        width: CGFloat = 0
    ) -> CGFloat {
        if isQwerty {
            return YapKeyLayoutEngine.preferredHeight(
                availableWidth: width > 0 ? width : assumedWidth, isCompactLandscape: compact
            )
        }
        if compact {
            return drawerOpen ? 208 : 156
        }
        return drawerOpen ? drawerDeckHeight : voiceDeckHeight
    }
}

/// Keycap colors. On iOS 26 and later the system keyboard draws every key in one flat
/// color with no drop shadow; earlier systems use lighter character keys, darker
/// function keys and a 1 px bottom shadow. Both are reproduced here.
public struct YapKeyboardPalette {
    public var key: Color
    public var keyPressed: Color
    public var functionKey: Color
    public var functionKeyPressed: Color
    public var keyShadow: Color
    public var backdrop: Color
    public var label: Color
    public var secondaryLabel: Color
    public var divider: Color
    /// A QuickType candidate. A step quieter than a key's label, as the system's are.
    public var candidateLabel: Color
    /// The QuickType candidate that Space or punctuation will put in: a neutral capsule
    /// with the label color on it, the way the system keyboard marks its own on iOS 27.
    public var activeCandidateFill: Color
    public var activeCandidateLabel: Color
    public var cornerRadius: CGFloat
    public var showsBarHairline: Bool

    private static func gray(_ value: Double) -> Color {
        Color(red: value / 255, green: value / 255, blue: value / 255)
    }

    private static func rgb(_ r: Double, _ g: Double, _ b: Double) -> Color {
        Color(red: r / 255, green: g / 255, blue: b / 255)
    }

    public static func resolve(_ scheme: ColorScheme) -> YapKeyboardPalette {
        let dark = scheme == .dark
        // Fixed values for the scheme asked for, not the one the device happens to be in:
        // a field that asks for a dark keyboard in a light app still gets the dark bar.
        let candidateLabel = Color(uiColor: YapKeyboardSurfacePalette.quickTypeLabel(isDark: dark))
        let activeCandidateFill = Color(uiColor: YapKeyboardSurfacePalette.quickTypeActiveFill(isDark: dark))
        let activeCandidateLabel = Color(uiColor: YapKeyboardSurfacePalette.quickTypeActiveLabel(isDark: dark))
        if #available(iOS 26.0, *) {
            return YapKeyboardPalette(
                key: dark ? gray(0x44) : .white,
                keyPressed: dark ? gray(0x62) : rgb(0xCD, 0xCF, 0xD6),
                functionKey: dark ? gray(0x44) : .white,
                functionKeyPressed: dark ? gray(0x62) : rgb(0xCD, 0xCF, 0xD6),
                keyShadow: .clear,
                backdrop: dark ? gray(0x20) : rgb(0xE2, 0xE3, 0xE8),
                label: dark ? .white : .black,
                secondaryLabel: dark ? Color.white.opacity(0.6) : Color.black.opacity(0.62),
                divider: dark ? Color.white.opacity(0.14) : Color.black.opacity(0.14),
                candidateLabel: candidateLabel,
                activeCandidateFill: activeCandidateFill,
                activeCandidateLabel: activeCandidateLabel,
                cornerRadius: YapKeyboardSurfacePalette.glassEraKeycapCornerRadius,
                showsBarHairline: false
            )
        }
        return YapKeyboardPalette(
            key: dark ? rgb(0x5A, 0x5A, 0x5E) : .white,
            keyPressed: dark ? rgb(0x3A, 0x3A, 0x3C) : rgb(0xAE, 0xB3, 0xBE),
            functionKey: dark ? rgb(0x3A, 0x3A, 0x3C) : rgb(0xAE, 0xB3, 0xBE),
            functionKeyPressed: dark ? rgb(0x5A, 0x5A, 0x5E) : .white,
            keyShadow: Color.black.opacity(0.28),
            backdrop: dark ? rgb(0x1C, 0x1C, 0x1E) : Color(uiColor: .systemGray5),
            label: dark ? .white : .black,
            secondaryLabel: dark ? Color.white.opacity(0.6) : Color.black.opacity(0.6),
            divider: dark ? Color.white.opacity(0.16) : Color.black.opacity(0.16),
            candidateLabel: candidateLabel,
            activeCandidateFill: activeCandidateFill,
            activeCandidateLabel: activeCandidateLabel,
            cornerRadius: 5,
            showsBarHairline: true
        )
    }
}

public struct YapKeyboardActions {
    /// Quick tap on the voice key: start or finish hands-free listening.
    public var onVoiceTap: () -> Void
    /// The voice key has been held past `YapBridgeTiming.holdThreshold`.
    public var onVoiceHoldBegan: () -> Void
    public var onVoiceHoldEnded: () -> Void
    /// Cancel in the bar while listening: stop and throw the audio away.
    public var onVoiceCancel: () -> Void
    public var onInsertText: (String) -> Void
    public var onDeleteBackward: () -> Void
    public var onDeleteWord: () -> Void
    public var onNewLine: () -> Void
    public var onUndo: () -> Void
    /// Copy the last dictation to the clipboard.
    public var onCopyLast: () -> Void
    /// Insert the last dictation again at the cursor.
    public var onInsertLastAgain: () -> Void
    /// "Dictation ready": put the waiting text in at the cursor, or drop it.
    public var onInsertPending: () -> Void
    public var onDiscardPending: () -> Void
    /// The Catch-Up window was switched in the drawer; it is remembered everywhere.
    public var onCatchUpWindowChange: ((YapCatchUpWindow) -> Void)?
    public var onNextKeyboard: (() -> Void)?
    /// Called when the deck changes size, so a keyboard extension can update its height constraint.
    public var onLayoutChange: ((_ isQwerty: Bool, _ drawerOpen: Bool) -> Void)?

    public init(
        onVoiceTap: @escaping () -> Void,
        onVoiceHoldBegan: @escaping () -> Void,
        onVoiceHoldEnded: @escaping () -> Void,
        onVoiceCancel: @escaping () -> Void,
        onInsertText: @escaping (String) -> Void,
        onDeleteBackward: @escaping () -> Void,
        onDeleteWord: @escaping () -> Void,
        onNewLine: @escaping () -> Void,
        onUndo: @escaping () -> Void,
        onCopyLast: @escaping () -> Void,
        onInsertLastAgain: @escaping () -> Void,
        onInsertPending: @escaping () -> Void = {},
        onDiscardPending: @escaping () -> Void = {},
        onCatchUpWindowChange: ((YapCatchUpWindow) -> Void)? = nil,
        onNextKeyboard: (() -> Void)? = nil,
        onLayoutChange: ((_ isQwerty: Bool, _ drawerOpen: Bool) -> Void)? = nil
    ) {
        self.onVoiceTap = onVoiceTap
        self.onVoiceHoldBegan = onVoiceHoldBegan
        self.onVoiceHoldEnded = onVoiceHoldEnded
        self.onVoiceCancel = onVoiceCancel
        self.onInsertText = onInsertText
        self.onDeleteBackward = onDeleteBackward
        self.onDeleteWord = onDeleteWord
        self.onNewLine = onNewLine
        self.onUndo = onUndo
        self.onCopyLast = onCopyLast
        self.onInsertLastAgain = onInsertLastAgain
        self.onInsertPending = onInsertPending
        self.onDiscardPending = onDiscardPending
        self.onCatchUpWindowChange = onCatchUpWindowChange
        self.onNextKeyboard = onNextKeyboard
        self.onLayoutChange = onLayoutChange
    }
}

// MARK: - Keycaps

/// A keycap that fills its cell. The cell includes half of the gap to each neighbour,
/// so there is no dead space between keys, as on the system keyboard.
private struct YapKeyStyle: ButtonStyle {
    let palette: YapKeyboardPalette
    var isFunction: Bool = false
    var insets: EdgeInsets = EdgeInsets(
        top: YapKeyboardMetrics.rowGap / 2,
        leading: YapKeyboardMetrics.keyGap / 2,
        bottom: YapKeyboardMetrics.rowGap / 2,
        trailing: YapKeyboardMetrics.keyGap / 2
    )

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(palette.label)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(YapKeycapShape(palette: palette, isFunction: isFunction, isPressed: configuration.isPressed))
            .padding(insets)
            .contentShape(Rectangle())
    }
}

private struct YapKeycapShape: View {
    let palette: YapKeyboardPalette
    var isFunction: Bool = false
    var isPressed: Bool = false
    var cornerRadius: CGFloat? = nil

    private var fill: Color {
        if isFunction {
            return isPressed ? palette.functionKeyPressed : palette.functionKey
        }
        return isPressed ? palette.keyPressed : palette.key
    }

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius ?? palette.cornerRadius, style: .continuous)
            .fill(fill)
            .shadow(color: palette.keyShadow, radius: 0, x: 0, y: 1)
    }
}

/// A key that fires once on touch-down and then repeats while held, like the system Delete
/// key. Held long enough it speeds up into `acceleratedAction`, the way holding Delete on
/// the system keyboard goes from letters to whole words.
private struct YapRepeatingKey<Label: View>: View {
    /// Single repeats before the key speeds up: about a second and a half of holding.
    private static var repeatsBeforeAccelerating: Int { 12 }

    let palette: YapKeyboardPalette
    var isFunction: Bool = true
    var insets: EdgeInsets
    let action: () -> Void
    var acceleratedAction: (() -> Void)? = nil
    /// Felt on the first press and on each whole-word delete.
    var haptic: () -> Void = {}
    @ViewBuilder var label: () -> Label

    @GestureState private var isDown = false
    @State private var repeatTask: Task<Void, Never>?

    var body: some View {
        label()
            .foregroundStyle(palette.label)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(YapKeycapShape(palette: palette, isFunction: isFunction, isPressed: isDown))
            .padding(insets)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isDown) { _, state, _ in state = true }
            )
            .onChange(of: isDown) { _, down in
                repeatTask?.cancel()
                repeatTask = nil
                guard down else { return }
                haptic()
                action()
                repeatTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(420))
                    var repeats = 0
                    while !Task.isCancelled {
                        if let acceleratedAction, repeats >= Self.repeatsBeforeAccelerating {
                            haptic()
                            acceleratedAction()
                            try? await Task.sleep(for: .milliseconds(190))
                        } else {
                            action()
                            repeats += 1
                            try? await Task.sleep(for: .milliseconds(85))
                        }
                    }
                }
            }
            .onDisappear {
                repeatTask?.cancel()
                repeatTask = nil
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

// MARK: - Keyboard

/// The SwiftUI part of Yap's keyboard: the accessory bar, the voice deck and the Catch-Up
/// and Snippets drawers. Shared by the real `YapKeyboard` extension (clear background, so
/// the system's keyboard material shows through) and the in-app sandbox (which paints the
/// system backdrop color itself).
///
/// The letter keys are not here. They are one UIKit touch surface,
/// `YapKeyDeckSurfaceView`, laid over the space this view leaves under the bar by
/// `YapKeyboardSurfaceController`. The two share a `YapKeyboardTypingSession`: this view
/// shows its QuickType slots and switches it between voice and letters.
public struct YapKeyboardView: View {
    private enum Drawer: Equatable {
        case catchUp
        case snippets
    }

    public var phase: YapKeyboardVoicePhase
    /// Words recognized so far in the current dictation.
    public var liveText: String
    public var audioLevel: Double
    /// Short transient status for the bar, for example "Inserted" or "Didn't catch that".
    public var note: String?
    /// A dictation was just inserted: the bar offers Copy and Insert Again for it.
    public var showsResultActions: Bool
    /// A finished dictation is waiting because the cursor may not be where it was asked
    /// for: the bar asks, with Insert and Discard, instead of inserting it blindly.
    public var hasPendingResult: Bool
    public var needsInputModeSwitchKey: Bool
    public var canUndo: Bool
    /// The last dictation went in without being asked for here (on the way back from
    /// waking Yap, or from the Action Button): Undo leads the bar until it is used or
    /// something is typed.
    public var offersUndoFirst: Bool
    public var snippets: [YapSnippet]
    public var turns: [YapTranscriptTurn]
    public var privacyLockEnabled: Bool
    /// The Catch-Up window chosen last, in Yap or in this drawer.
    public var defaultCatchUpWindow: YapCatchUpWindow
    /// `true` in the in-app sandbox; the extension leaves it `false` for a clear background.
    public var paintsBackdrop: Bool
    /// Landscape on iPhone: shorter rows.
    public var isCompact: Bool
    public var actions: YapKeyboardActions

    /// The typing the letter keys do, and the QuickType bar that goes with it.
    @ObservedObject private var typing: YapKeyboardTypingSession

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    @State private var drawer: Drawer? = nil
    @State private var selectedWindow: YapCatchUpWindow
    @State private var isHolding = false
    @State private var holdTask: Task<Void, Never>?
    @GestureState private var isVoiceDown = false

    private let recapEngine = YapQuickRecapEngine(visualMomentSource: { YapSharedStore.shared.loadVisualMoments() })

    public init(
        phase: YapKeyboardVoicePhase,
        liveText: String = "",
        audioLevel: Double = 0,
        note: String? = nil,
        showsResultActions: Bool = false,
        hasPendingResult: Bool = false,
        needsInputModeSwitchKey: Bool,
        canUndo: Bool,
        offersUndoFirst: Bool = false,
        snippets: [YapSnippet],
        turns: [YapTranscriptTurn],
        privacyLockEnabled: Bool,
        defaultCatchUpWindow: YapCatchUpWindow = .tenMinutes,
        paintsBackdrop: Bool = false,
        isCompact: Bool = false,
        typing: YapKeyboardTypingSession,
        actions: YapKeyboardActions
    ) {
        self.phase = phase
        self.liveText = liveText
        self.audioLevel = audioLevel
        self.note = note
        self.showsResultActions = showsResultActions
        self.hasPendingResult = hasPendingResult
        self.needsInputModeSwitchKey = needsInputModeSwitchKey
        self.canUndo = canUndo
        self.offersUndoFirst = offersUndoFirst
        self.snippets = snippets.filter { !$0.isDeleted }
        self.turns = turns
        self.privacyLockEnabled = privacyLockEnabled
        self.defaultCatchUpWindow = defaultCatchUpWindow
        self.paintsBackdrop = paintsBackdrop
        self.isCompact = isCompact
        self.typing = typing
        self.actions = actions
        self._selectedWindow = State(initialValue: defaultCatchUpWindow)
    }

    /// The letter keys are up, not the voice deck.
    private var isQwerty: Bool {
        typing.isDeckActive
    }

    /// Light or dark as the field asked. Its `keyboardAppearance` wins; the app's own
    /// color scheme only decides when the field says `.default`.
    private var resolvedScheme: ColorScheme {
        typing.field.appearance.isDark(fallbackIsDark: colorScheme == .dark) ? .dark : .light
    }

    private var palette: YapKeyboardPalette {
        YapKeyboardPalette.resolve(resolvedScheme)
    }

    /// Under the letter keys the bar is as tall as the key layout reserves for it.
    private var barHeight: CGFloat {
        isQwerty ? typing.barHeight : YapKeyboardMetrics.barHeight
    }

    private var keyHeight: CGFloat {
        isCompact ? 34 : YapKeyboardMetrics.keyHeight
    }

    private var rowGap: CGFloat {
        isCompact ? 7 : YapKeyboardMetrics.rowGap
    }

    /// Height of one key row including half a row gap above and below.
    private var rowCellHeight: CGFloat {
        keyHeight + rowGap
    }

    private var cellInsets: EdgeInsets {
        EdgeInsets(
            top: rowGap / 2,
            leading: YapKeyboardMetrics.keyGap / 2,
            bottom: rowGap / 2,
            trailing: YapKeyboardMetrics.keyGap / 2
        )
    }

    public var body: some View {
        VStack(spacing: 0) {
            accessoryBar

            if let drawer, !isQwerty {
                drawerView(drawer)
                    .frame(height: isCompact ? nil : YapKeyboardMetrics.drawerHeight)
                    .frame(maxHeight: isCompact ? .infinity : nil)
                    .transition(.opacity)
            }

            if isQwerty {
                // The UIKit key deck is laid over this space and takes its touches.
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else {
                voiceDeck
            }
        }
        // Rows carry half a gap above and below; trim it at the top and remove it at the bottom
        // so the last row sits flush with the bottom edge, as the system keyboard does.
        .padding(.bottom, isQwerty ? 0 : -rowGap / 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(paintsBackdrop ? palette.backdrop : Color.clear)
        .environment(\.colorScheme, resolvedScheme)
        .onChange(of: typing.isDeckActive) { _, _ in
            actions.onLayoutChange?(isQwerty, drawer != nil && !isQwerty)
        }
        .onChange(of: drawer) { _, _ in
            actions.onLayoutChange?(isQwerty, drawer != nil && !isQwerty)
        }
        .onChange(of: typing.settings.showToolbarExtras) { _, shows in
            // Switched off in Yap with a drawer open: it has no button left to close it.
            if !shows, drawer != nil {
                drawer = nil
            }
        }
        .onChange(of: phase) { _, newPhase in
            guard newPhase.isListening else { return }
            // The bar shows live words while listening, so a drawer would only get in the way.
            if drawer != nil {
                drawer = nil
            }
            // Listening belongs on the voice deck, where the key that finishes it is.
            if isQwerty {
                typing.isDeckActive = false
            }
        }
        .onChange(of: defaultCatchUpWindow) { _, window in
            // Switched in Yap while the keyboard was open.
            if selectedWindow != window {
                selectedWindow = window
            }
        }
    }

    // MARK: - Accessory Bar (QuickType-style)

    /// What the bar is for right now. One thing at a time: it never shows the same control
    /// twice, and never repeats what the voice key already says.
    private enum BarMode {
        /// Starting or listening: the words so far, and Cancel.
        case capture
        /// A dictation is waiting to be placed: Insert or Discard.
        case pending
        /// A dictation was just inserted: Copy, Insert Again.
        case result
        case standard
    }

    private var barMode: BarMode {
        if phase.isListening || phase == .connecting {
            return .capture
        }
        if hasPendingResult {
            return .pending
        }
        if showsResultActions, phase == .ready || phase == .needsWake {
            return .result
        }
        return .standard
    }

    /// The three QuickType slots, while the letter keys are up and there is something to
    /// suggest. Capture, a waiting dictation, a fresh result or a passing note come first,
    /// and a field that allows no predictions shows Yap's own controls.
    private var quickTypeState: YapQuickTypeBarState? {
        guard isQwerty, typing.settings.predictiveBar else { return nil }
        let activity: YapAccessoryBarContent.Activity
        switch barMode {
        case .capture: activity = .capturing
        case .pending: activity = .pending
        case .result: activity = .result
        case .standard: activity = statusText.isEmpty ? .idle : .result
        }
        let content = YapAccessoryBarContent.resolve(
            activity: activity, quickType: typing.quickType, policy: typing.policy
        )
        if case .quickType(let state) = content {
            return state
        }
        return nil
    }

    @ViewBuilder
    private var accessoryBar: some View {
        if let state = quickTypeState {
            quickTypeBar(state)
        } else {
            yapControlsBar
        }
    }

    /// Slot 0 keeps what was typed or offers to take a correction back, slot 1 is the best
    /// candidate, slot 2 the next. A compact toggle at the edge leads back to the voice
    /// deck, where Catch-Up and Snippets are.
    ///
    /// Hairlines stand between ordinary predictions. The ones on either side of the
    /// candidate that will be applied are hidden, so its capsule stands by itself.
    private func quickTypeBar(_ state: YapQuickTypeBarState) -> some View {
        let applies = state.slots.map { $0?.willAutoApply ?? false }
        return HStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { slot in
                if slot > 0 {
                    barDivider
                        .opacity(applies[slot - 1] || applies[slot] ? 0 : 1)
                }
                quickTypeSlot(state.slots[slot], slot: slot)
            }
            barDivider
                .opacity(applies[2] ? 0 : 1)
            Button {
                typing.feedback.barTap()
                typing.isDeckActive = false
            } label: {
                Image(systemName: "waveform")
                    .font(.system(size: 17))
                    .foregroundStyle(palette.secondaryLabel)
                    .frame(width: 44, height: barHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Voice")
            .accessibilityIdentifier("yap_keyboard_mode")
        }
        .padding(.leading, 4)
        .frame(height: barHeight)
    }

    /// Height of the capsule round the candidate that will be applied: 36 pt under a
    /// full-height bar, less where the bar itself is shorter.
    private var candidateCapsuleHeight: CGFloat {
        min(36, max(barHeight - 6, 22))
    }

    @ViewBuilder
    private func quickTypeSlot(_ candidate: YapQuickTypeCandidate?, slot: Int) -> some View {
        if let candidate {
            Button {
                typing.suggestionTapped(slot: slot)
            } label: {
                Text(candidate.displayText)
                    .font(.system(size: 16))
                    .foregroundStyle(candidate.willAutoApply ? palette.activeCandidateLabel : palette.candidateLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity)
                    .frame(height: candidateCapsuleHeight)
                    .background {
                        // Space or punctuation will put this one in: a neutral capsule,
                        // not a blue one. Blue is for Return and a chosen alternate.
                        if candidate.willAutoApply {
                            Capsule()
                                .fill(palette.activeCandidateFill)
                        }
                    }
                    .padding(.horizontal, 3)
                    .frame(height: barHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(candidate.displayText)
            .accessibilityAddTraits(candidate.willAutoApply ? .isSelected : [])
            .accessibilityIdentifier("yap_keyboard_quicktype_\(slot)")
        } else {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: barHeight)
        }
    }

    private var yapControlsBar: some View {
        HStack(spacing: 0) {
            switch barMode {
            case .capture:
                captureStatus
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 14)
                    .padding(.trailing, 8)
                barButton("Cancel", systemImage: nil, compact: false, isOn: false, identifier: "yap_keyboard_cancel") {
                    actions.onVoiceCancel()
                }
                .padding(.trailing, 6)

            case .pending:
                barText("Dictation ready", identifier: "yap_keyboard_pending_status")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 14)
                    .padding(.trailing, 8)
                HStack(spacing: 0) {
                    barButton("Discard", systemImage: nil, compact: false, isOn: false, identifier: "yap_keyboard_pending_discard") {
                        actions.onDiscardPending()
                    }
                    barDivider
                    barButton("Insert", systemImage: nil, compact: false, isOn: true, identifier: "yap_keyboard_pending_insert") {
                        actions.onInsertPending()
                    }
                }
                .layoutPriority(1)
                .padding(.trailing, 6)

            case .result:
                Group {
                    if offersUndoFirst, canUndo {
                        // Text that arrived by itself: what it was and how to take it
                        // back out, side by side, for as long as that is possible.
                        HStack(spacing: 0) {
                            barText(note?.isEmpty == false ? (note ?? "") : "Inserted", identifier: "yap_keyboard_status")
                                .padding(.leading, 14)
                                .padding(.trailing, 6)
                            barButton(
                                "Undo",
                                systemImage: "arrow.uturn.backward",
                                compact: false,
                                isOn: true,
                                identifier: "yap_keyboard_result_undo_first"
                            ) {
                                actions.onUndo()
                            }
                        }
                    } else if let note, !note.isEmpty {
                        // "Inserted", "Copied": said once, in place of the actions.
                        barText(note, identifier: "yap_keyboard_status")
                            .padding(.leading, 14)
                    } else {
                        resultActions
                            .padding(.leading, 6)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // The standing actions make room by shrinking to their symbols.
                barActionRow(compact: true)
                    .layoutPriority(1)
                    .padding(.trailing, 6)

            case .standard:
                barText(statusText, identifier: "yap_keyboard_status")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 14)
                    .padding(.trailing, 8)
                barActions
                    .layoutPriority(1)
                    .padding(.trailing, 6)
            }
        }
        .frame(height: barHeight)
        .overlay(alignment: .bottom) {
            if palette.showsBarHairline {
                Rectangle()
                    .fill(palette.divider)
                    .frame(height: 1 / max(displayScale, 1))
            }
        }
    }

    private var captureStatus: some View {
        HStack(spacing: 7) {
            if phase.isListening {
                Circle()
                    .fill(YapTheme.recording)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
            }
            Text(liveText.isEmpty ? (phase.isListening ? "Listening…" : "Starting…") : liveText)
                .font(.system(size: 16))
                .foregroundStyle(liveText.isEmpty ? palette.secondaryLabel : palette.label)
                .lineLimit(1)
                .truncationMode(.head)
                .accessibilityIdentifier("yap_keyboard_live_text")
        }
    }

    private func barText(_ text: String, identifier: String) -> some View {
        Text(text)
            .font(.system(size: 15))
            .foregroundStyle(palette.secondaryLabel)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .accessibilityIdentifier(identifier)
    }

    /// A passing note, or nothing. The voice key says what it does and what it is doing
    /// ("Hold to talk", "Formatting…"), so the bar does not say it again. On the letter
    /// keys there is no voice key, and the bar reports what would otherwise go unseen.
    private var statusText: String {
        if let note, !note.isEmpty {
            return note
        }
        guard isQwerty else { return "" }
        switch phase {
        case .ready, .needsWake, .connecting, .listening: return ""
        case .processing: return "Formatting…"
        case .needsFullAccess: return "Full Access is off"
        }
    }

    /// Text actions like the QuickType bar; symbols when the keyboard is too narrow for them.
    private var barActions: some View {
        barActionRow(compact: typing.surfaceWidth > 0 && typing.surfaceWidth < 380)
    }

    private func barActionRow(compact: Bool) -> some View {
        HStack(spacing: 0) {
            // "Show Catch-Up & Snippets Bar" in Settings → Keyboard. Off leaves the bar
            // with the one button that switches between voice and the letters.
            if typing.settings.showToolbarExtras {
                barButton(
                    "Catch-Up",
                    systemImage: "sparkles",
                    compact: compact,
                    isOn: drawer == .catchUp && !isQwerty,
                    identifier: "yap_keyboard_catchup"
                ) {
                    toggleDrawer(.catchUp)
                }
                barDivider
                barButton(
                    "Snippets",
                    systemImage: "text.badge.plus",
                    compact: compact,
                    isOn: drawer == .snippets && !isQwerty,
                    identifier: "yap_keyboard_snippets"
                ) {
                    toggleDrawer(.snippets)
                }
                barDivider
            }
            barButton(
                isQwerty ? "Voice" : "ABC",
                systemImage: nil,
                compact: compact,
                isOn: false,
                identifier: "yap_keyboard_mode"
            ) {
                // The deck opens on the field's first layer with Shift as the text needs it.
                typing.isDeckActive.toggle()
            }
        }
    }

    /// What can be done with the dictation that was just inserted. Undo is here only on the
    /// letter keys: the voice deck has an Undo key of its own right below.
    private var resultActions: some View {
        ViewThatFits(in: .horizontal) {
            resultActionRow(compact: false)
            resultActionRow(compact: true)
        }
    }

    private func resultActionRow(compact: Bool) -> some View {
        HStack(spacing: 0) {
            barButton("Copy", systemImage: "doc.on.doc", compact: compact, isOn: false, identifier: "yap_keyboard_result_copy") {
                actions.onCopyLast()
            }
            barDivider
            barButton(
                "Insert Again",
                systemImage: "text.insert",
                compact: compact,
                isOn: false,
                identifier: "yap_keyboard_result_insert_again"
            ) {
                actions.onInsertLastAgain()
            }
            if isQwerty, canUndo {
                barDivider
                barButton(
                    "Undo",
                    systemImage: "arrow.uturn.backward",
                    compact: compact,
                    isOn: false,
                    identifier: "yap_keyboard_result_undo"
                ) {
                    actions.onUndo()
                }
            }
        }
    }

    private var barDivider: some View {
        Rectangle()
            .fill(palette.divider)
            .frame(width: 1, height: 20)
    }

    private func barButton(
        _ title: String,
        systemImage: String?,
        compact: Bool,
        isOn: Bool,
        isEnabled: Bool = true,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            typing.feedback.tap()
            action()
        } label: {
            Group {
                if compact, let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 16))
                } else {
                    Text(title)
                        .font(.system(size: 15, weight: isOn ? .semibold : .regular))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .foregroundStyle(isOn ? palette.label : palette.secondaryLabel)
            .opacity(isEnabled ? 1 : 0.4)
            .padding(.horizontal, 8)
            .frame(height: barHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }

    private func toggleDrawer(_ target: Drawer) {
        if isQwerty {
            typing.isDeckActive = false
            drawer = target
        } else {
            drawer = (drawer == target) ? nil : target
        }
    }

    // MARK: - Drawer (Catch-Up / Snippets)

    @ViewBuilder
    private func drawerView(_ drawer: Drawer) -> some View {
        switch drawer {
        case .catchUp:
            catchUpDrawer
        case .snippets:
            snippetsDrawer
        }
    }

    private static let catchUpFontSize: CGFloat = 13
    /// The height of one line of Catch-Up text.
    private static let catchUpLineHeight = UIFont.systemFont(ofSize: catchUpFontSize).lineHeight

    private var catchUpSummary: YapCatchUpSummary {
        recapEngine.summarize(turns: turns, window: selectedWindow, privacyLockEnabled: privacyLockEnabled)
    }

    private var catchUpDrawer: some View {
        let summary = catchUpSummary
        let canInsert = !summary.isPrivacyLocked && !summary.isEmpty
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Picker("Catch-Up window", selection: Binding(
                    get: { selectedWindow },
                    set: { window in
                        selectedWindow = window
                        actions.onCatchUpWindowChange?(window)
                    }
                )) {
                    ForEach(YapCatchUpWindow.allCases) { window in
                        Text(window.shortLabel).tag(window)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 168)

                Spacer(minLength: 0)

                Button {
                    typing.feedback.tap()
                    actions.onInsertText(summary.shareableText + "\n")
                } label: {
                    Text("Insert")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.label)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(YapKeycapShape(palette: palette, cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .disabled(!canInsert)
                .opacity(canInsert ? 1 : 0.4)
                .accessibilityIdentifier("yap_keyboard_catchup_insert")
            }

            // The text area is cut to a whole number of lines, and scrolling comes to rest
            // on a bullet, so a line is never sliced through the middle. The scroll
            // indicator shows when there is more than fits.
            GeometryReader { proxy in
                let lineHeight = Self.catchUpLineHeight
                let lines = max(1, (proxy.size.height / lineHeight).rounded(.down))
                ScrollView(.vertical) {
                    catchUpBody(summary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, 8)
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.visible)
                .scrollIndicatorsFlash(onAppear: true)
                .frame(height: lines * lineHeight, alignment: .top)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 2)
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private func catchUpBody(_ summary: YapCatchUpSummary) -> some View {
        if summary.isPrivacyLocked {
            Label("Privacy Lock is on. Turn it off in Yap to see Catch-Up.", systemImage: "lock.fill")
                .font(.system(size: 13))
                .foregroundStyle(palette.secondaryLabel)
        } else if summary.isEmpty {
            Text("Nothing was said in the last \(selectedWindow.displayTitle).")
                .font(.system(size: 13))
                .foregroundStyle(palette.secondaryLabel)
        } else {
            // No gap between bullets: every row is then a whole number of text lines tall,
            // which is what lets the drawer stop on a line boundary.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(summary.bullets.prefix(4).enumerated()), id: \.offset) { _, bullet in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•")
                            .foregroundStyle(palette.secondaryLabel)
                        Text(bullet)
                            .foregroundStyle(palette.label)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.system(size: Self.catchUpFontSize))
                }
            }
            .scrollTargetLayout()
        }
    }

    private var snippetsDrawer: some View {
        Group {
            if snippets.isEmpty {
                Text("No snippets yet. Add some in Yap → Settings.")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.secondaryLabel)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Two rows that scroll sideways together, like the emoji keyboard.
                ScrollView(.horizontal, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 8) {
                        snippetRow(startingAt: 0)
                        snippetRow(startingAt: 1)
                    }
                    .padding(.horizontal, 10)
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    private func snippetRow(startingAt offset: Int) -> some View {
        HStack(spacing: 8) {
            ForEach(Array(stride(from: offset, to: snippets.count, by: 2)), id: \.self) { index in
                let snippet = snippets[index]
                Button {
                    typing.feedback.tap()
                    actions.onInsertText(snippet.expansion + " ")
                } label: {
                    Text(snippet.label)
                        .font(.system(size: 15))
                        .foregroundStyle(palette.label)
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(YapKeycapShape(palette: palette, cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(height: 36)
    }

    // MARK: - Voice Deck

    private var voiceDeck: some View {
        VStack(spacing: 0) {
            if !(isCompact && drawer != nil) {
                voiceKey
                    .frame(minHeight: 44, maxHeight: .infinity)
            }

            HStack(spacing: 0) {
                if needsInputModeSwitchKey, let onNextKeyboard = actions.onNextKeyboard {
                    Button(action: onNextKeyboard) {
                        Image(systemName: "globe")
                            .font(.system(size: 20))
                    }
                    .buttonStyle(YapKeyStyle(palette: palette, isFunction: true, insets: cellInsets))
                    .frame(width: 50)
                    .accessibilityLabel("Next Keyboard")
                }

                // Takes back exactly what the keyboard last inserted. Holding Delete is
                // what removes whole words, as on the system keyboard.
                Button {
                    typing.feedback.tap()
                    actions.onUndo()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 16))
                        Text("Undo")
                            .font(.system(size: 16))
                    }
                    .opacity(canUndo ? 1 : 0.35)
                }
                .buttonStyle(YapKeyStyle(palette: palette, isFunction: true, insets: cellInsets))
                .frame(width: 92)
                .disabled(!canUndo)
                .accessibilityLabel("Undo")
                .accessibilityIdentifier("yap_keyboard_undo")

                Button {
                    typing.feedback.tap()
                    actions.onInsertText(" ")
                } label: {
                    Text("space")
                        .font(.system(size: 16))
                        .foregroundStyle(palette.secondaryLabel)
                }
                .buttonStyle(YapKeyStyle(palette: palette, insets: cellInsets))
                .accessibilityLabel("Space")
                .accessibilityIdentifier("yap_keyboard_space")

                YapRepeatingKey(
                    palette: palette,
                    insets: cellInsets,
                    action: actions.onDeleteBackward,
                    acceleratedAction: actions.onDeleteWord,
                    haptic: { typing.feedback.tap() }
                ) {
                    Image(systemName: "delete.left")
                        .font(.system(size: 21))
                }
                .frame(width: 54)
                .accessibilityLabel("Delete")
                .accessibilityIdentifier("yap_keyboard_backspace")

                returnKey
                    .frame(width: 92)
            }
            .padding(.horizontal, YapKeyboardMetrics.keyGap / 2)
            .frame(height: rowCellHeight)
        }
        .padding(.top, YapKeyboardMetrics.topInset - rowGap / 2)
    }

    private var returnKey: some View {
        Button {
            typing.feedback.tap()
            actions.onNewLine()
        } label: {
            Image(systemName: "return")
                .font(.system(size: 20))
        }
        .buttonStyle(YapKeyStyle(palette: palette, isFunction: true, insets: cellInsets))
        .accessibilityLabel("Return")
        .accessibilityIdentifier("yap_keyboard_return")
    }

    // MARK: - Voice Key (hold to dictate, tap for hands-free)

    private var voiceKey: some View {
        YapKeycapShape(palette: palette, isPressed: isVoiceDown, cornerRadius: 12)
            .overlay {
                voiceKeyContent
                    .padding(.horizontal, 16)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isVoiceDown) { _, state, _ in state = true }
            )
            .onChange(of: isVoiceDown) { _, down in
                down ? voicePressBegan() : voicePressEnded()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(voiceAccessibilityLabel)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { actions.onVoiceTap() }
            .accessibilityIdentifier("yap_keyboard_dictate_button")
            // Nothing else lives on this key: buttons on top of a press-and-hold surface
            // would fight it for the touch.
            .padding(cellInsets)
    }

    private func voicePressBegan() {
        holdTask?.cancel()
        isHolding = false
        holdTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int(YapBridgeTiming.holdThreshold * 1000)))
            guard !Task.isCancelled else { return }
            isHolding = true
            typing.feedback.tap()
            actions.onVoiceHoldBegan()
        }
    }

    private func voicePressEnded() {
        holdTask?.cancel()
        holdTask = nil
        if isHolding {
            isHolding = false
            actions.onVoiceHoldEnded()
        } else {
            typing.feedback.tap()
            actions.onVoiceTap()
        }
    }

    private var voiceAccessibilityLabel: String {
        switch phase {
        case .ready: return "Dictate. Hold to talk, or double tap for hands-free."
        case .connecting: return "Starting dictation"
        case .listening: return "Finish dictation and insert"
        case .processing: return "Formatting dictation"
        case .needsWake: return "Wake Yap"
        case .needsFullAccess: return "Allow Full Access in Settings"
        }
    }

    @ViewBuilder
    private var voiceKeyContent: some View {
        switch phase {
        case .ready:
            voiceIdle(symbol: "mic.fill", title: nil, caption: "Hold to talk  ·  Tap for hands-free")
        case .connecting:
            voiceProgress(caption: "Starting…")
        case .processing:
            voiceProgress(caption: "Formatting…")
        case .listening(let hold):
            VStack(spacing: isCompact ? 4 : 10) {
                YapWaveformView(
                    level: audioLevel,
                    isActive: true,
                    barCount: 13,
                    tint: palette.label,
                    maxBarHeight: isCompact ? 18 : 30,
                    barWidth: 3,
                    spacing: 4
                )
                HStack(spacing: 6) {
                    Circle()
                        .fill(YapTheme.recording)
                        .frame(width: 6, height: 6)
                    Text(hold ? "Release to insert" : "Tap to finish")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.secondaryLabel)
                }
            }
        case .needsWake:
            voiceIdle(
                symbol: "mic.fill",
                title: "Tap to wake Yap",
                caption: "Opens Yap for a moment to turn on the microphone"
            )
        case .needsFullAccess:
            voiceIdle(
                symbol: "lock.fill",
                title: "Allow Full Access in Settings",
                caption: "Settings → Keyboards → Yap Keyboard → Allow Full Access"
            )
        }
    }

    private func voiceIdle(symbol: String, title: String?, caption: String) -> some View {
        VStack(spacing: isCompact ? 2 : 6) {
            Image(systemName: symbol)
                .font(.system(size: title == nil ? 26 : 20))
                .foregroundStyle(palette.label)
            if let title {
                Text(title)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(palette.label)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            if !isCompact || title == nil {
                Text(caption)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.secondaryLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
    }

    private func voiceProgress(caption: String) -> some View {
        VStack(spacing: isCompact ? 4 : 10) {
            ProgressView()
                .tint(palette.label)
            Text(caption)
                .font(.system(size: 13))
                .foregroundStyle(palette.secondaryLabel)
        }
    }
}
