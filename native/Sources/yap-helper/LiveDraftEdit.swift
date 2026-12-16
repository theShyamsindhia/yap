import AppKit
import ApplicationServices

/// Ownership proof for replacing a long preview. All coordinates are UTF-16, as required by AX.
/// Never select the field as a whole or search for a similar draft elsewhere in the editor.
struct LiveDraftEdit {
    static let prefixLength = 8

    // In WhatsApp, successful key dispatch doesn't establish that the composer
    // consumed a suffix rewrite. Only preview where we can verify the whole tail.
    static func requiresVerifiedTail(_ bundleID: String?) -> Bool {
        switch bundleID?.lowercased() {
        case "net.whatsapp.whatsapp", "desktop.whatsapp": return true
        default: return false
        }
    }

    struct Field {
        let value: String
        let selection: NSRange

        enum Source { case value, range }
        var source: Source = .value

        var caretAtEnd: Bool {
            selection.length == 0 && selection.location == value.utf16.count
        }

        static func canSelect(in element: AXUIElement) -> Bool {
            var settable = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable(element, kAXSelectedTextRangeAttribute as CFString,
                                                   &settable) == .success && settable.boolValue
        }

        static func read(_ element: AXUIElement, source: Source = .value) -> Field? {
            AXUIElementSetMessagingTimeout(element, 0.06)
            guard let role = ScreenContext.string(element, kAXRoleAttribute),
                  Inserter.textRoles.contains(role),
                  ScreenContext.string(element, kAXSubroleAttribute) != "AXSecureTextField" else { return nil }
            let value: String
            switch source {
            case .value:
                guard let text = ScreenContext.string(element, kAXValueAttribute),
                      text.utf16.count <= 200_000 else { return nil }
                value = text
            case .range:
                // Some rich editors flatten paragraph breaks or omit attachments in AXValue.
                // Keep text, selection, and all subsequent readbacks in one coordinate system.
                var count: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString,
                                                     &count) == .success,
                      let length = (count as? NSNumber)?.intValue, (1...200_000).contains(length),
                      let text = ScreenContext.stringForCFRange(element, location: 0, length: length),
                      text.utf16.count == length else { return nil }
                value = text
            }
            var ref: CFTypeRef?
            var range = CFRange()
            guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &ref) == .success,
                  let ref, CFGetTypeID(ref) == AXValueGetTypeID(),
                  AXValueGetValue(ref as! AXValue, .cfRange, &range),
                  range.location >= 0, range.length >= 0, range.location <= value.utf16.count,
                  range.length <= value.utf16.count - range.location else { return nil }
            return Field(value: value, selection: NSRange(location: range.location, length: range.length), source: source)
        }

        static func select(_ range: NSRange, in element: AXUIElement) -> Bool {
            var selection = CFRange(location: range.location, length: range.length)
            guard let ax = AXValueCreate(.cfRange, &selection) else { return false }
            return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, ax) == .success
        }
    }

    let original: Field
    let range: NSRange
    let expected: String
    let end: Int

    private static func spaces(_ value: String) -> String {
        value.replacingOccurrences(of: "\u{00a0}", with: " ")
    }

    /// Match only the original insertion point through the current, collapsed caret. An editor
    /// may trim the synthetic trailing space at the very end. Never trim into existing content.
    private static func ownedRange(_ text: String, in field: Field, start: Int, prefix: String) -> Range<String.Index>? {
        let caret = field.selection.location
        guard field.selection.length == 0, start >= 0, caret > start, caret <= field.value.utf16.count,
              !text.contains("\u{fffc}") else { return nil }
        let length = caret - start
        let expected: String
        if length == text.utf16.count {
            expected = text
        } else if caret == field.value.utf16.count, text.last == " ", length == text.utf16.count - 1 {
            expected = String(text.dropLast())
        } else {
            return nil
        }
        guard let span = Range(NSRange(location: start, length: length), in: field.value),
              spaces(String(field.value[span])) == spaces(expected) else { return nil }
        // caretSnapshot removes attachment placeholders from the preceding eight UTF-16 units.
        // Never normalize a placeholder inside the draft or change a selection offset.
        let prefixRange = NSRange(location: max(0, start - prefixLength), length: min(prefixLength, start))
        let preceding = (field.value as NSString).substring(with: prefixRange)
        guard spaces(preceding).replacingOccurrences(of: "\u{fffc}", with: "").hasSuffix(prefix) else { return nil }
        return span
    }

    static func alreadyFinal(_ final: String, in field: Field, start: Int, prefix: String) -> Bool {
        ownedRange(final, in: field, start: start, prefix: prefix) != nil
    }

    /// Allow a single corrected acronym only when the final text independently
    /// preserves that exact spelling between the same two words on either side.
    /// No approximate field search, arbitrary user edits or moved caret.
    private static func correctedDraft(_ typed: String, field: Field, start: Int, final: String) -> String? {
        guard field.selection.length == 0, start >= 0, field.selection.location - start == typed.utf16.count,
              let range = Range(NSRange(location: start, length: typed.utf16.count), in: field.value) else { return nil }
        let actual = spaces(String(field.value[range]))
        let old = spaces(typed)
        let a = KeyUpSuffixDiff.wordSpans(in: old)
        let b = KeyUpSuffixDiff.wordSpans(in: actual)
        guard a.count == b.count, a.count >= 5,
              let i = a.indices.first(where: { a[$0].normalized != b[$0].normalized }),
              i >= 2, i + 2 < a.count else { return nil }
        let from = old[a[i].startIndex..<a[i].endIndex]
        let to = actual[b[i].startIndex..<b[i].endIndex]
        guard (2...8).contains(from.count), from.count == to.count,
              from.allSatisfy(\.isUppercase), to.allSatisfy(\.isUppercase),
              old.replacingCharacters(in: a[i].startIndex..<a[i].endIndex, with: to) == actual else { return nil }
        let window = b[(i - 2)...(i + 2)].map(\.normalized)
        let words = KeyUpSuffixDiff.wordSpans(in: final)
        let matches = KeyUpSuffixDiff.matchingAnchorStarts(needle: window, in: words, expectedEndIndex: i + 3)
        guard matches.count == 1, let first = matches.first else { return nil }
        let word = words[first + 2]
        guard final[word.startIndex..<word.endIndex] == to else { return nil }
        return actual
    }

    init?(field: Field, start: Int, prefix: String, typed: String, final: String, allowCorrection: Bool = false) {
        guard !final.isEmpty, typed != final, !final.contains("\u{fffc}") else { return nil }
        var owned = Self.ownedRange(typed, in: field, start: start, prefix: prefix)
        if owned == nil, allowCorrection,
           let corrected = Self.correctedDraft(typed, field: field, start: start, final: final) {
            owned = Self.ownedRange(corrected, in: field, start: start, prefix: prefix)
        }
        guard let span = owned else { return nil }
        let target = NSRange(span, in: field.value)
        original = field
        range = target
        expected = Self.spaces(field.value.replacingCharacters(in: span, with: final))
        end = start + final.utf16.count
    }

    func selected(_ field: Field) -> Bool {
        field.source == original.source && field.selection == range && field.value.utf16.elementsEqual(original.value.utf16)
    }

    func landed(_ field: Field) -> Bool {
        // Post-paste only. A second AX representation may prove the same
        // complete result, but never use its offsets to select or change text.
        guard field.selection.length == 0, field.selection.location >= 0,
              field.selection.location <= field.value.utf16.count else { return false }
        let value = Self.spaces(field.value)
        if field.selection.location == end, value == expected { return true }
        if end == expected.utf16.count && expected.last == " " &&
            field.selection.location == end - 1 && value == expected.dropLast() { return true }
        // Rich editors can expose CRLF or Unicode paragraph separators. Verify
        // both sides of the caret independently, keeping every paragraph break.
        func normalized(_ part: String) -> String {
            part.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\u{2029}", with: "\n")
                .replacingOccurrences(of: "\u{2028}", with: "\n")
        }
        let observed = value as NSString
        let target = expected as NSString
        let caret = field.selection.location
        return normalized(observed.substring(to: caret)) == normalized(target.substring(to: end)) &&
            normalized(observed.substring(from: caret)) == normalized(target.substring(from: end))
    }
}
