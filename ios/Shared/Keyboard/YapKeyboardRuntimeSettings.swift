import Foundation

/// The user's keyboard settings, as the keyboard surface reads them while it runs.
///
/// A plain value with Apple's own defaults, so the surface never reaches into a store. The
/// host builds one and hands it to `YapKeyboardTypingSession.settings`; from
/// `YapKeyboardPreferences` that is one line per field:
///
///     var settings = YapKeyboardRuntimeSettings()
///     settings.autoCorrection = preferences.autoCorrection
///     settings.predictiveBar = preferences.predictiveTextBar
///
/// The field's own traits still apply on top: a setting can switch a behavior off, never
/// on where the field forbids it.
public struct YapKeyboardRuntimeSettings: Equatable, Sendable {
    // MARK: Typing

    /// Capitalize the first word of a sentence.
    public var autoCapitalization: Bool
    /// Replace a likely typo when Space or punctuation follows it.
    public var autoCorrection: Bool
    /// Let the spell checker's guesses drive a replacement.
    public var checkSpelling: Bool
    /// Show the three QuickType slots above the keys.
    public var predictiveBar: Bool
    /// A double tap on Shift locks capitals.
    public var enableCapsLock: Bool
    /// Curly quotes for straight ones, and a dash for two hyphens.
    public var smartPunctuation: Bool
    /// A double tap on Space types a period and a space.
    public var doubleSpacePeriod: Bool
    /// Lean the edges between keys toward the letter likely to come next.
    public var adaptiveHitboxes: Bool

    // MARK: Touch, sound and feedback

    /// Play the system key click.
    public var keyboardClicks: Bool
    /// A light tap for letters and Space.
    public var keyPressHaptics: Bool
    /// A tap for Shift, Delete, 123, Return, Globe and the microphone.
    public var modifierHaptics: Bool
    /// Taps while the space bar moves the cursor or an alternate is picked.
    public var trackpadHaptics: Bool
    /// Show the magnified letter above a pressed key.
    public var keyCallouts: Bool
    /// Touch and hold Space to move the cursor.
    public var spacebarTrackpad: Bool
    /// Touch and hold a key for its accents and alternates.
    public var longPressAlternates: Bool
    /// Hold 123 or Shift, slide to a key and let go: one symbol or capital, then back.
    public var slideChords: Bool

    // MARK: Layout

    /// Go back from 123 to the letters after Space, Return or an apostrophe.
    public var autoReturnToLetters: Bool
    /// Open on the letter keys instead of the voice deck.
    public var defaultToABC: Bool

    public init(
        autoCapitalization: Bool = true,
        autoCorrection: Bool = true,
        checkSpelling: Bool = true,
        predictiveBar: Bool = true,
        enableCapsLock: Bool = true,
        smartPunctuation: Bool = true,
        doubleSpacePeriod: Bool = true,
        adaptiveHitboxes: Bool = true,
        keyboardClicks: Bool = true,
        keyPressHaptics: Bool = true,
        modifierHaptics: Bool = true,
        trackpadHaptics: Bool = true,
        keyCallouts: Bool = true,
        spacebarTrackpad: Bool = true,
        longPressAlternates: Bool = true,
        slideChords: Bool = true,
        autoReturnToLetters: Bool = true,
        defaultToABC: Bool = false
    ) {
        self.autoCapitalization = autoCapitalization
        self.autoCorrection = autoCorrection
        self.checkSpelling = checkSpelling
        self.predictiveBar = predictiveBar
        self.enableCapsLock = enableCapsLock
        self.smartPunctuation = smartPunctuation
        self.doubleSpacePeriod = doubleSpacePeriod
        self.adaptiveHitboxes = adaptiveHitboxes
        self.keyboardClicks = keyboardClicks
        self.keyPressHaptics = keyPressHaptics
        self.modifierHaptics = modifierHaptics
        self.trackpadHaptics = trackpadHaptics
        self.keyCallouts = keyCallouts
        self.spacebarTrackpad = spacebarTrackpad
        self.longPressAlternates = longPressAlternates
        self.slideChords = slideChords
        self.autoReturnToLetters = autoReturnToLetters
        self.defaultToABC = defaultToABC
    }

    public static let `default` = YapKeyboardRuntimeSettings()
}
