import AppKit
import ApplicationServices

/// Ownership proof for replacing a long preview. All coordinates are UTF-16, as required by AX.
/// Never select the field as a whole or search for a similar draft elsewhere in the editor.
struct LiveDraftEdit {
    static let prefixLength = 8

    struct Field {
        let value: String
        let selection: NSRange

        enum Source { case value, range }
        var source: Source = .value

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

    init?(field: Field, start: Int, prefix: String, typed: String, final: String) {
        guard !final.isEmpty, typed != final, !final.contains("\u{fffc}"),
              let span = Self.ownedRange(typed, in: field, start: start, prefix: prefix) else { return nil }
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
        guard field.source == original.source, field.selection.length == 0 else { return false }
        let value = Self.spaces(field.value)
        if field.selection.location == end, value == expected { return true }
        return end == expected.utf16.count && expected.last == " " &&
            field.selection.location == end - 1 && value == expected.dropLast()
    }
}
