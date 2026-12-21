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
    /// The deletion includes the automatic space after a suggestion or a correction.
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

    /// Punctuation that takes the place of the trailing space of a suggestion, a correction
    /// or a text replacement.
    public static let spaceEatingCharacters: Set<Character> = [
        ".", ",", "!", "?", ";", ":", ")", "]", "}", "%", "'", "’", "\"", "”"
    ]

    /// Whether `character` takes away an automatic space.
    ///
    /// - Parameter typedByHand: The user pressed Space for it, and a correction or text
    ///   replacement went in with that space. After a space they typed themselves a straight
    ///   quote opens a quotation (`teh "word"`), so it does not eat the space. After the space
    ///   a tapped suggestion adds on its own, it closes against the word.
    public static func eatsAutoSpace(_ character: Character, typedByHand: Bool) -> Bool {
        guard spaceEatingCharacters.contains(character) else { return false }
        if typedByHand, character == "\"" || character == "'" { return false }
        return true
    }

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
    ///   - canEatAutoSpace: An automatic trailing space is there, the host shows it, and
    ///     `eatsAutoSpace(_:typedByHand:)` lets this character take it.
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

        if character == "\"" || character == "'" {
            if policy.allowsSmartQuotes, !Self.isCodeLike(contextBefore: context, traits: traits),
               let curly = Self.curlyQuote(for: character, contextBefore: context) {
                insert = String(curly)
                transform = .curlyQuote
            }
            suppressesNextDashConversion = false
        } else if character == "-" {
            if suppressesNextDashConversion {
                suppressesNextDashConversion = false
            } else if policy.allowsSmartDashes, canReplacePreviousHyphen,
                      !ateAutoSpace, context.last == "-",
                      !Self.isCodeLike(contextBefore: context, traits: traits) {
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
            returnsToLettersLayer: Self.returnsToLettersLayer(after: character)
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
        return returnsToLettersLayer(after: character)
    }

    @inline(__always)
    static func returnsToLettersLayer(after character: Character) -> Bool {
        YapTextClass.isApostrophe(character) || character == "‘" || character == " "
            || character.isNewline
    }

    /// Whether the text before the cursor reads as code, a web address or an identifier,
    /// where typographic punctuation would break what is being typed.
    public static func isCodeLike(contextBefore: String, traits: YapTextFieldTraits) -> Bool {
        isCodeLike(contextBefore: Substring(contextBefore), traits: traits)
    }

    static func isCodeLike(contextBefore: Substring, traits: YapTextFieldTraits) -> Bool {
        if traits.isCodeOrIdentifierField { return true }
        // Last line without allocating an array of lines.
        let lineStart: Substring.Index
        if let newline = contextBefore.lastIndex(where: \.isNewline) {
            lineStart = contextBefore.index(after: newline)
        } else {
            lineStart = contextBefore.startIndex
        }
        let line = contextBefore[lineStart...]
        // An unclosed backtick on this line: inline code.
        var backticks = 0
        for ch in line where ch == "`" { backticks += 1 }
        if backticks & 1 == 1 { return true }
        // The token under the cursor is an address or an identifier.
        var token = line
        if let space = token.lastIndex(where: \.isWhitespace) {
            token = token[token.index(after: space)...]
        }
        if token.isEmpty { return false }
        if token.contains("://") || token.hasPrefix("www.") { return true }
        if token.contains("_") || token.contains("\\") { return true }
        if token.contains("@"), token.contains(".") { return true }
        return isPartialEmail(token) || isPlainDomain(token)
    }

    /// An email address still being typed: something, then `@` (`name@`, `user@host`). A
    /// token that starts with `@` is a handle, which is prose.
    static func isPartialEmail(_ token: Substring) -> Bool {
        guard let at = token.firstIndex(of: "@") else { return false }
        return at != token.startIndex
    }

    /// A bare domain, with or without a port or a path: `apple.com`, `docs.dev/setup`.
    ///
    /// Every label is ASCII letters, digits and inner hyphens, and the last one is at least
    /// two letters. That leaves decimals (`3.14`), initials (`U.S`), abbreviations (`e.g.`)
    /// and an ellipsis as prose. Hyphens just typed at the end are looked through, so a second
    /// one does not turn `foo.io-` into a dash.
    static func isPlainDomain(_ token: Substring) -> Bool {
        var host = token.prefix { !"/?#:".contains($0) }
        if host.endIndex == token.endIndex {
            while host.last == "-" { host.removeLast() }
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        for label in labels {
            guard let first = label.first, let last = label.last, first != "-", last != "-",
                  label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
            else { return false }
        }
        let topLevel = labels[labels.count - 1]
        return topLevel.count >= 2 && topLevel.allSatisfy(\.isLetter)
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
        guard !Self.isCodeLike(contextBefore: body, traits: traits) else { return .space }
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

    /// A plain letter was typed. What `edit(forCharacter:…)` does for one, without looking
    /// at the text before it: a letter is never changed, and it ends a run of spaces or
    /// hyphens.
    public mutating func noteLetter() {
        firstManualSpace = nil
        suppressesNextDashConversion = false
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
