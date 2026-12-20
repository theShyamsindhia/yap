import Foundation

/// Character classes shared by the keyboard text engines.
///
/// Everything here works on `Character` (a grapheme cluster), never on UTF-16 units, so an
/// emoji or a letter with a combining mark is always one unit.
enum YapTextClass {
    /// Brackets and quotes that open a span. A capital may follow one of these.
    static let openingDelimiters: Set<Character> = ["(", "[", "{", "“", "‘", "«"]
    /// What a quotation mark opens after, besides whitespace and the start of the text.
    static let quoteOpeners: Set<Character> = ["(", "[", "{", "<", "“", "‘", "«", "—", "–"]
    /// Brackets and quotes that close a span. They sit between a full stop and its space.
    static let closingDelimiters: Set<Character> = [")", "]", "}", "”", "’", "\"", "'", "»"]
    static let sentenceTerminators: Set<Character> = [".", "!", "?", "…"]

    static func isApostrophe(_ character: Character) -> Bool {
        character == "'" || character == "’"
    }

    static func isStraightOrCurlyQuote(_ character: Character) -> Bool {
        character == "\"" || character == "'" || character == "“" || character == "”"
            || character == "‘" || character == "’"
    }

    /// A space or tab: whitespace that does not end the line.
    static func isInlineSpace(_ character: Character) -> Bool {
        character.isWhitespace && !character.isNewline
    }

    /// One emoji grapheme, including flags, keycaps, skin tones and ZWJ families.
    static func isEmoji(_ character: Character) -> Bool {
        guard let first = character.unicodeScalars.first else { return false }
        if first.properties.isEmojiPresentation { return true }
        guard first.properties.isEmoji else { return false }
        // Digits, `#` and `*` are emoji bases only inside a keycap sequence.
        return first.value > 0x238C || character.unicodeScalars.count > 1
    }

    /// A letter, digit or apostrophe: what one word-deletion run is made of.
    static func isWordCharacter(_ character: Character) -> Bool {
        if isEmoji(character) { return false }
        return character.isLetter || character.isNumber || isApostrophe(character)
    }

    /// `hasSuffix` that treats the empty suffix as always matching, on every SDK.
    static func ends(_ text: String, with suffix: String) -> Bool {
        suffix.isEmpty || text.hasSuffix(suffix)
    }

    /// The last `count` grapheme clusters of `text`.
    static func tail(_ text: String, graphemes count: Int) -> String {
        count <= 0 ? "" : String(text.suffix(count))
    }
}
