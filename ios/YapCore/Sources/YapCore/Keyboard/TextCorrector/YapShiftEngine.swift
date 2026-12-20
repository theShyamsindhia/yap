import Foundation

/// What the Shift key is doing (spec section 3.3.1).
public enum YapShiftState: String, CaseIterable, Sendable {
    case off
    /// Armed by auto-capitalization for one character.
    case autoOnce
    /// Armed by a tap for one character.
    case manualOnce
    case capsLock
    /// The user turned an automatic capital off. It stays off until a separator, a cursor
    /// move, a field change or another Shift tap.
    case manualSuppressed

    /// The next letter is typed as a capital.
    public var isUppercase: Bool {
        self == .autoOnce || self == .manualOnce || self == .capsLock
    }

    /// The SF Symbol the key shows.
    public var symbolName: String {
        switch self {
        case .off, .manualSuppressed: return "shift"
        case .autoOnce, .manualOnce: return "shift.fill"
        case .capsLock: return "capslock.fill"
        }
    }
}

/// The Shift state machine. It holds no timers: every call that depends on time takes `now`.
public struct YapShiftEngine: Equatable, Sendable {
    /// A second tap within this long of the first turns Caps Lock on.
    public static let doubleTapInterval: TimeInterval = 0.320

    public private(set) var state: YapShiftState = .off
    /// A finger is on Shift. Letters typed meanwhile are capitals.
    public private(set) var isHeld = false

    private var lastTapAt: TimeInterval?
    private var stateBeforeHold: YapShiftState = .off
    private var chordUsed = false

    public init() {}

    /// The next letter is typed as a capital.
    public var isUppercaseActive: Bool {
        isHeld || state.isUppercase
    }

    // MARK: Taps

    /// Shift was tapped: a touch that began and ended on the key with no character between.
    ///
    /// - Parameter autoCapWouldApply: Auto-capitalization would arm Shift here. Turning Shift
    ///   off at such a place is the user declining the capital, so it stays off.
    public mutating func handleShiftTap(now: TimeInterval, autoCapWouldApply: Bool = false) {
        if let lastTapAt, now >= lastTapAt, now - lastTapAt <= Self.doubleTapInterval {
            state = .capsLock
            self.lastTapAt = nil
            return
        }
        lastTapAt = now
        switch state {
        case .off: state = .manualOnce
        case .manualOnce, .capsLock: state = autoCapWouldApply ? .manualSuppressed : .off
        case .autoOnce: state = .manualSuppressed
        case .manualSuppressed: state = .manualOnce
        }
    }

    // MARK: Chords

    /// A finger came down on Shift.
    public mutating func beginHold() {
        isHeld = true
        stateBeforeHold = state
        chordUsed = false
    }

    /// The finger left Shift. With no character typed meanwhile this was a tap; otherwise the
    /// chord is over and Shift goes back off, unless Caps Lock was on before it.
    public mutating func endHold(now: TimeInterval, autoCapWouldApply: Bool = false) {
        guard isHeld else { return }
        isHeld = false
        if chordUsed {
            state = stateBeforeHold == .capsLock ? .capsLock : .off
            lastTapAt = nil
        } else {
            handleShiftTap(now: now, autoCapWouldApply: autoCapWouldApply)
        }
        chordUsed = false
    }

    /// The Shift touch was cancelled: the system took it away, or the finger slid off the
    /// keyboard. The key is no longer held and no tap is counted. Letters typed while it was
    /// down used it as a chord, so a one-shot Shift is spent exactly as when the finger lifts.
    public mutating func cancelHold() {
        guard isHeld else { return }
        isHeld = false
        if chordUsed {
            state = stateBeforeHold == .capsLock ? .capsLock : .off
            lastTapAt = nil
        }
        chordUsed = false
    }

    // MARK: Typing

    /// A character was inserted. Only a letter uses up a one-shot Shift.
    ///
    /// - Parameter isChord: The character was typed by sliding off Shift onto a key, which
    ///   uses up the modifier even though no finger is holding it.
    public mutating func consumeForInsertedCharacter(isLetter: Bool = true, isChord: Bool = false) {
        lastTapAt = nil
        if isHeld {
            chordUsed = true
            return
        }
        if isChord {
            state = state == .capsLock ? .capsLock : .off
            return
        }
        if isLetter, state == .autoOnce || state == .manualOnce {
            state = .off
        }
    }

    /// Applies an auto-capitalization verdict. It only ever moves between `off` and
    /// `autoOnce`: a manual Shift, Caps Lock and a manual suppression are the user's.
    public mutating func applyAutoCapitalization(_ shouldCapitalize: Bool) {
        switch state {
        case .off, .autoOnce:
            state = shouldCapitalize ? .autoOnce : .off
        case .manualOnce, .capsLock, .manualSuppressed:
            break
        }
    }

    /// A space, a newline or sentence punctuation was typed.
    public mutating func handleSeparator() {
        lastTapAt = nil
        if state == .manualSuppressed { state = .off }
    }

    /// The cursor moved.
    public mutating func handleCursorMove() {
        lastTapAt = nil
        if state == .manualSuppressed { state = .off }
    }

    /// The field or document changed, or the keyboard went away.
    public mutating func handleFieldChange() {
        state = .off
        isHeld = false
        chordUsed = false
        lastTapAt = nil
    }
}

/// Decides whether the next letter starts with a capital (spec section 3.3.2).
public enum YapAutoCapEvaluator {
    /// A full stop after one of these does not end a sentence.
    public static let abbreviations: Set<String> = [
        "mr.", "mrs.", "ms.", "dr.", "prof.", "jr.", "sr.", "vs.", "etc.",
        "e.g.", "i.e.", "u.s.", "u.k."
    ]

    /// Whether Shift should arm itself for the next letter.
    ///
    /// - Parameters:
    ///   - contextBefore: The text before the cursor, from `YapEffectiveContext`.
    ///   - startsAtFieldStart: The first character of `contextBefore` is the first of the field.
    public static func shouldCapitalize(
        contextBefore: String,
        startsAtFieldStart: Bool,
        traits: YapTextFieldTraits,
        policy: YapKeyboardPrivacyPolicy
    ) -> Bool {
        guard policy.allowsAutoCap else { return false }
        switch traits.resolvedAutocapitalization {
        case .none:
            return false
        case .allCharacters:
            return true
        case .words:
            return isWordStart(contextBefore: contextBefore, startsAtFieldStart: startsAtFieldStart)
        case .sentences:
            return isSentenceStart(contextBefore: contextBefore, startsAtFieldStart: startsAtFieldStart)
        }
    }

    /// The cursor sits where a word begins: the field start, after whitespace, or after an
    /// opening quote or bracket.
    public static func isWordStart(contextBefore: String, startsAtFieldStart: Bool) -> Bool {
        guard let last = contextBefore.last else { return startsAtFieldStart }
        if last.isWhitespace { return true }
        if YapTextClass.openingDelimiters.contains(last) { return true }
        if last == "\"" || last == "'" {
            // A straight quote opens only at the start or after whitespace.
            let rest = contextBefore.dropLast()
            guard let previous = rest.last else { return startsAtFieldStart }
            return previous.isWhitespace
        }
        return false
    }

    /// The cursor sits where a sentence begins: the field start, after a newline, or after
    /// `.`, `!`, `?` or `…` and at least one space. Closing quotes and brackets between the
    /// terminator and the space are looked through, and so is an opening quote or bracket
    /// just before the cursor. Decimals, domains, abbreviations and initials do not count.
    public static func isSentenceStart(contextBefore: String, startsAtFieldStart: Bool) -> Bool {
        var body = Substring(contextBefore)

        // "He left. (" and "\"" at the field start still begin a sentence.
        while let last = body.last,
              YapTextClass.openingDelimiters.contains(last) || last == "\"" || last == "'" {
            body.removeLast()
        }
        guard let last = body.last else { return startsAtFieldStart }
        if last.isNewline { return true }
        guard last.isWhitespace else { return false }

        while let trailing = body.last, YapTextClass.isInlineSpace(trailing) {
            body.removeLast()
        }
        guard let beforeSpace = body.last else { return startsAtFieldStart }
        if beforeSpace.isNewline { return true }

        while let trailing = body.last, YapTextClass.closingDelimiters.contains(trailing) {
            body.removeLast()
        }
        guard let terminator = body.last, YapTextClass.sentenceTerminators.contains(terminator) else {
            return false
        }
        if terminator != "." { return true }
        return !isNonTerminalPeriod(body)
    }

    /// Whether the full stop ending `body` belongs to an abbreviation, a set of initials or
    /// a web address rather than to the end of a sentence.
    static func isNonTerminalPeriod(_ body: Substring) -> Bool {
        var start = body.endIndex
        while start > body.startIndex {
            let previous = body.index(before: start)
            if body[previous].isWhitespace { break }
            start = previous
        }
        var token = body[start...]
        while let first = token.first,
              YapTextClass.openingDelimiters.contains(first) || YapTextClass.isStraightOrCurlyQuote(first) {
            token.removeFirst()
        }
        let lowered = token.lowercased()
        if abbreviations.contains(lowered) { return true }
        if lowered == "www." { return true }

        // Initials: a letter and a full stop, once or repeated ("J.", "J.K.", "a.m.").
        let characters = Array(token)
        guard characters.count >= 2, characters.count % 2 == 0 else { return false }
        for (offset, character) in characters.enumerated() {
            if offset % 2 == 0 {
                guard character.isLetter else { return false }
            } else if character != "." {
                return false
            }
        }
        if characters.count == 2 {
            // One letter: an initial when it is a capital, except the pronoun.
            return characters[0].isUppercase && characters[0] != "I"
        }
        return true
    }
}
