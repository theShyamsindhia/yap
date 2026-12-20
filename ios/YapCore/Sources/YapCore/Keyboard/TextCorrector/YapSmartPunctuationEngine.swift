import Foundation

/// What typing one character should do to the text (spec section 3.4).
public struct YapPunctuationEdit: Equatable, Sendable {
    public enum Transform: String, Sendable {
        case none
        case curlyQuote
        case smartDash
    }

    /// Grapheme clusters to delete before the cursor first.
    public var deleteBefore: Int
    /// What to insert after that.
    public var insert: String
    public var transform: Transform
    /// The deletion includes the space a suggestion added on its own.
    public var ateAutoSpace: Bool
    /// A keyboard on the numbers or symbols layer goes back to letters after this key.
    public var returnsToLettersLayer: Bool

    public init(
        deleteBefore: Int,
        insert: String,
        transform: Transform,
        ateAutoSpace: Bool,
        returnsToLettersLayer: Bool
    ) {
        self.deleteBefore = deleteBefore
        self.insert = insert
        self.transform = transform
        self.ateAutoSpace = ateAutoSpace
        self.returnsToLettersLayer = returnsToLettersLayer
    }
}

/// What a manually typed Space should do.
public enum YapSpaceEdit: Equatable, Sendable {
    /// Insert one space.
    case space
    /// Replace the previous space with a full stop and a space.
    case period(deleteBefore: Int, insert: String)
}

/// Curly quotes, smart dashes, the double-space full stop and suggestion space-eating.
///
/// The engine decides; it never touches the text. The caller checks the tail it is about to
/// delete against the shadow buffer first and passes the verdict in, so a stale host can
/// never make this delete the wrong character.
public struct YapSmartPunctuationEngine: Equatable, Sendable {
    /// Two manual spaces this close together make a full stop.
    public static let doubleSpaceInterval: TimeInterval = 0.500

    /// Punctuation that takes the place of a suggestion's trailing space.
    public static let spaceEatingCharacters: Set<Character> = [
        ".", ",", "!", "?", ";", ":", ")", "]", "}", "%", "'", "’", "\"", "”"
    ]

    /// The first of what may become two manual spaces.
    public struct ManualSpace: Equatable, Sendable {
        public var timestamp: TimeInterval
        /// The character it followed plus the space itself.
        public var expectedTail: String
        public var documentID: String?
        public var cursorToken: UInt64
    }

    public private(set) var firstManualSpace: ManualSpace?
    /// A smart dash was just undone: the next hyphen stays a hyphen.
    public private(set) var suppressesNextDashConversion = false

    public init() {}

    // MARK: Characters

    /// The edit for one typed character.
    ///
    /// - Parameters:
    ///   - contextBefore: The effective text before the cursor.
    ///   - canEatAutoSpace: A suggestion's trailing space is there and verified.
    ///   - canReplacePreviousHyphen: The hyphen before the cursor is verified.
    public mutating func edit(
        forCharacter character: Character,
        contextBefore: String,
        canEatAutoSpace: Bool,
        canReplacePreviousHyphen: Bool,
        traits: YapTextFieldTraits,
        policy: YapKeyboardPrivacyPolicy
    ) -> YapPunctuationEdit {
        firstManualSpace = nil
        var context = Substring(contextBefore)
        var deleteBefore = 0
        var ateAutoSpace = false

        if canEatAutoSpace, Self.spaceEatingCharacters.contains(character), context.last == " " {
            context.removeLast()
            deleteBefore = 1
            ateAutoSpace = true
        }

        var insert = String(character)
        var transform = YapPunctuationEdit.Transform.none
        let codeLike = Self.isCodeLike(contextBefore: String(context), traits: traits)

        if character == "\"" || character == "'" {
            if policy.allowsSmartQuotes, !codeLike,
               let curly = Self.curlyQuote(for: character, contextBefore: context) {
                insert = String(curly)
                transform = .curlyQuote
            }
            suppressesNextDashConversion = false
        } else if character == "-" {
            if suppressesNextDashConversion {
                suppressesNextDashConversion = false
            } else if policy.allowsSmartDashes, !codeLike, canReplacePreviousHyphen,
                      !ateAutoSpace, context.last == "-" {
                deleteBefore += 1
                insert = "—"
                transform = .smartDash
            }
        } else {
            suppressesNextDashConversion = false
        }

        return YapPunctuationEdit(
            deleteBefore: deleteBefore,
            insert: insert,
            transform: transform,
            ateAutoSpace: ateAutoSpace,
            returnsToLettersLayer: Self.returnsToLettersLayer(after: String(character))
        )
    }

    /// The curly form of a straight quote, or `nil` to keep it straight.
    ///
    /// A quote opens at the start of the text, after whitespace and after an opening
    /// delimiter; anywhere else it closes. After a digit it stays straight, for feet and
    /// inches (`5'10"`).
    public static func curlyQuote(for character: Character, contextBefore: Substring) -> Character? {
        let opens: Bool
        if let previous = contextBefore.last {
            if previous.isNumber { return nil }
            opens = previous.isWhitespace || YapTextClass.quoteOpeners.contains(previous)
        } else {
            opens = true
        }
        switch character {
        case "\"": return opens ? "“" : "”"
        case "'": return opens ? "‘" : "’"
        default: return nil
        }
    }

    /// An apostrophe sends a keyboard on the numbers or symbols layer straight back to
    /// letters. So do Space and Return. Any other digit or symbol leaves the layer alone.
    public static func returnsToLettersLayer(after typed: String) -> Bool {
        guard typed.count == 1, let character = typed.first else { return false }
        return YapTextClass.isApostrophe(character) || character == "‘" || character == " "
            || character.isNewline
    }

    /// Whether the text before the cursor reads as code, a web address or an identifier,
    /// where typographic punctuation would break what is being typed.
    public static func isCodeLike(contextBefore: String, traits: YapTextFieldTraits) -> Bool {
        if traits.isCodeOrIdentifierField { return true }
        // An unclosed backtick on this line: inline code.
        let line = contextBefore.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last ?? ""
        if line.filter({ $0 == "`" }).count % 2 == 1 { return true }
        // The token under the cursor is an address or an identifier.
        var token = Substring(line)
        if let space = token.lastIndex(where: \.isWhitespace) {
            token = token[token.index(after: space)...]
        }
        if token.contains("://") || token.hasPrefix("www.") { return true }
        if token.contains("_") || token.contains("\\") { return true }
        if token.contains("@"), token.contains(".") { return true }
        return false
    }

    // MARK: Spaces

    /// The edit for a manually typed Space.
    ///
    /// - Parameter firstSpaceVerified: The first manual space is still the last character,
    ///   checked against the shadow buffer.
    public func edit(
        forManualSpaceAt now: TimeInterval,
        contextBefore: String,
        firstSpaceVerified: Bool,
        traits: YapTextFieldTraits,
        policy: YapKeyboardPrivacyPolicy
    ) -> YapSpaceEdit {
        guard policy.allowsDoubleSpacePeriod,
              firstSpaceVerified,
              let first = firstManualSpace,
              now >= first.timestamp,
              now - first.timestamp <= Self.doubleSpaceInterval,
              contextBefore.last == " "
        else { return .space }

        var body = contextBefore.dropLast()
        guard !Self.isCodeLike(contextBefore: String(body), traits: traits) else { return .space }
        // A closing quote or bracket may sit between the word and the space.
        while let last = body.last, YapTextClass.closingDelimiters.contains(last) {
            body.removeLast()
        }
        guard let last = body.last, last.isLetter || last.isNumber else { return .space }
        return .period(deleteBefore: 1, insert: ". ")
    }

    /// A manual Space was inserted. It may be the first of two.
    public mutating func noteManualSpace(
        now: TimeInterval,
        contextBeforeSpace: String,
        documentID: String?,
        cursorToken: UInt64
    ) {
        suppressesNextDashConversion = false
        guard let previous = contextBeforeSpace.last, !previous.isWhitespace else {
            firstManualSpace = nil
            return
        }
        firstManualSpace = ManualSpace(
            timestamp: now,
            expectedTail: String(previous) + " ",
            documentID: documentID,
            cursorToken: cursorToken
        )
    }

    // MARK: State

    /// A smart dash was undone. The next hyphen is not converted again.
    public mutating func noteDashUndo() {
        suppressesNextDashConversion = true
        firstManualSpace = nil
    }

    /// Something else happened: a Backspace, a suggestion, a cursor move. A pending first
    /// space no longer counts.
    public mutating func noteUnrelatedAction() {
        firstManualSpace = nil
    }

    public mutating func reset() {
        firstManualSpace = nil
        suppressesNextDashConversion = false
    }
}
