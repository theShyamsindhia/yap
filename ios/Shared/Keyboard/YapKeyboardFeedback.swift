import UIKit
import YapCore

/// The keyboard's root input view. Conforming to `UIInputViewAudioFeedback` is what lets
/// `UIDevice.current.playInputClick()` make a sound at all, and the system then plays it
/// only when the user has Keyboard Clicks switched on.
public final class YapAudibleInputView: UIInputView, UIInputViewAudioFeedback {
    public var enableInputClicksWhenVisible: Bool { true }
}

/// Key clicks and haptics for the whole keyboard.
///
/// Three generators are made once and kept warm. Nothing here allocates on a key press:
/// a generator made in the tap path arrives late, after the finger has already felt
/// nothing.
///
/// Every haptic asks `settings` for what is really felt (`effectiveKeyPressHaptics`,
/// `effectiveModifierHaptics`, `effectiveTrackpadHaptics`), never for a kind's own switch:
/// with "Haptic Feedback" off, nothing is felt whatever the three under it say.
@MainActor
public final class YapKeyboardFeedbackController {
    /// Selection haptics come no closer together than this.
    public static let selectionInterval: TimeInterval = 0.045
    /// Clicks while Delete repeats come no closer together than this.
    public static let repeatClickInterval: TimeInterval = 0.085

    public var settings: YapKeyboardRuntimeSettings

    private let light = UIImpactFeedbackGenerator(style: .light)
    private let medium = UIImpactFeedbackGenerator(style: .medium)
    private let selection = UISelectionFeedbackGenerator()
    private var lastSelectionAt: TimeInterval = -.infinity
    private var lastRepeatClickAt: TimeInterval = -.infinity
    private var prepareScheduled = false

    public init(settings: YapKeyboardRuntimeSettings = .default) {
        self.settings = settings
    }

    /// Warms the generators. Call when the keyboard appears, after a finger lifts or is
    /// cancelled, and before a burst such as the trackpad or a row of alternates.
    public func prepare() {
        if settings.effectiveKeyPressHaptics || settings.effectiveModifierHaptics {
            light.prepare()
        }
        if settings.effectiveTrackpadHaptics {
            medium.prepare()
            selection.prepare()
        }
    }

    /// Warms the generators on the next turn of the run loop, once however often it is
    /// asked. For the end of a touch: the character and the keycap's release are on screen
    /// before anything is done for the key press after this one.
    public func prepareSoon() {
        guard !prepareScheduled else { return }
        prepareScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.prepareScheduled = false
            self.prepare()
        }
    }

    /// A key went down: one click and one light tap.
    public func keyDown(_ kind: YapKeyFeedbackKind) {
        click()
        switch kind {
        case .character, .space:
            if settings.effectiveKeyPressHaptics { light.impactOccurred() }
        case .delete, .modifier:
            if settings.effectiveModifierHaptics { light.impactOccurred() }
        }
    }

    /// A QuickType slot or the bar's mode toggle was tapped: a click and a light tap.
    public func barTap() {
        click()
        if settings.effectiveModifierHaptics { light.impactOccurred() }
    }

    /// One of Yap's own controls was pressed: the voice key, Catch-Up, Undo. A light tap
    /// and no click, which the microphone would otherwise pick up as a dictation starts.
    public func tap() {
        guard settings.effectiveModifierHaptics else { return }
        light.impactOccurred()
        light.prepare()
    }

    /// The Mic key has been held long enough to start push-to-talk: one medium tap, and no
    /// click for the microphone to pick up as it opens.
    public func holdBegan() {
        guard settings.effectiveModifierHaptics else { return }
        medium.impactOccurred()
        light.prepare()
    }

    /// Space became the trackpad: one medium tap, no click.
    public func trackpadActivated() {
        if settings.effectiveTrackpadHaptics { medium.impactOccurred() }
        selection.prepare()
    }

    /// Space was slid sideways and moves the cursor from here: one light tap, no click.
    public func caretSlideActivated() {
        if settings.effectiveTrackpadHaptics { light.impactOccurred() }
        selection.prepare()
    }

    /// A Delete swipe took out one more word: a selection tick and a click, like a key.
    public func sweepDeleted() {
        click()
        guard settings.effectiveModifierHaptics else { return }
        selection.selectionChanged()
        selection.prepare()
    }

    /// Sliding back put a swept word back: one light tap.
    public func sweepRestored() {
        guard settings.effectiveModifierHaptics else { return }
        light.impactOccurred()
        light.prepare()
    }

    /// The cursor moved a character, or another alternate is selected.
    public func selectionChanged(now: TimeInterval) {
        guard settings.effectiveTrackpadHaptics, now - lastSelectionAt >= Self.selectionInterval else { return }
        lastSelectionAt = now
        selection.selectionChanged()
        selection.prepare()
    }

    /// Delete repeated. Clicks are rate-limited, and only a move from letters to whole
    /// words is felt.
    public func deleteRepeated(now: TimeInterval, isWordTransition: Bool) {
        if now - lastRepeatClickAt >= Self.repeatClickInterval {
            lastRepeatClickAt = now
            click()
        }
        if isWordTransition, settings.effectiveModifierHaptics {
            light.impactOccurred()
            light.prepare()
        }
    }

    private func click() {
        guard settings.keyboardClicks else { return }
        UIDevice.current.playInputClick()
    }
}
