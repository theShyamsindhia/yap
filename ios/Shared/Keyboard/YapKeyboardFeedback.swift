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

    public init(settings: YapKeyboardRuntimeSettings = .default) {
        self.settings = settings
    }

    /// Warms the generators. Call when the keyboard appears, after a finger lifts or is
    /// cancelled, and before a burst such as the trackpad or a row of alternates.
    public func prepare() {
        if settings.keyPressHaptics || settings.modifierHaptics {
            light.prepare()
        }
        if settings.trackpadHaptics {
            medium.prepare()
            selection.prepare()
        }
    }

    /// A key went down: one click and one light tap.
    public func keyDown(_ kind: YapKeyFeedbackKind) {
        click()
        switch kind {
        case .character, .space:
            if settings.keyPressHaptics { light.impactOccurred() }
        case .delete, .modifier:
            if settings.modifierHaptics { light.impactOccurred() }
        }
    }

    /// A QuickType slot or the bar's mode toggle was tapped: a click and a light tap.
    public func barTap() {
        click()
        if settings.modifierHaptics { light.impactOccurred() }
    }

    /// One of Yap's own controls was pressed: the voice key, Catch-Up, Undo. A light tap
    /// and no click, which the microphone would otherwise pick up as a dictation starts.
    public func tap() {
        guard settings.modifierHaptics else { return }
        light.impactOccurred()
        light.prepare()
    }

    /// Space became the trackpad: one medium tap, no click.
    public func trackpadActivated() {
        if settings.trackpadHaptics { medium.impactOccurred() }
        selection.prepare()
    }

    /// The cursor moved a character, or another alternate is selected.
    public func selectionChanged(now: TimeInterval) {
        guard settings.trackpadHaptics, now - lastSelectionAt >= Self.selectionInterval else { return }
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
        if isWordTransition, settings.modifierHaptics {
            light.impactOccurred()
            light.prepare()
        }
    }

    private func click() {
        guard settings.keyboardClicks else { return }
        UIDevice.current.playInputClick()
    }
}
