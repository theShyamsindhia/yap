import AppKit
import ApplicationServices

/// Ownership proof for replacing a long preview. All coordinates are UTF-16, as required by AX.
/// Never select the field as a whole or search for a similar draft elsewhere in the editor.
struct LiveDraftEdit {
    struct Field {
        let value: String
        let selection: NSRange

        static func read(_ element: AXUIElement) -> Field? {
            AXUIElementSetMessagingTimeout(element, 0.06)
            guard let role = ScreenContext.string(element, kAXRoleAttribute),
                  Inserter.textRoles.contains(role),
                  ScreenContext.string(element, kAXSubroleAttribute) != "AXSecureTextField",
                  let value = ScreenContext.string(element, kAXValueAttribute),
                  value.utf16.count <= 200_000 else { return nil }
            var ref: CFTypeRef?
            var range = CFRange()
            guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &ref) == .success,
                  let ref, CFGetTypeID(ref) == AXValueGetTypeID(),
                  AXValueGetValue(ref as! AXValue, .cfRange, &range),
                  range.location >= 0, range.length >= 0, range.location <= value.utf16.count,
                  range.length <= value.utf16.count - range.location else { return nil }
            return Field(value: value, selection: NSRange(location: range.location, length: range.length))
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

    init?(field: Field, start: Int, prefix: String, typed: String, final: String) {
        guard !typed.isEmpty, !final.isEmpty, typed != final, !typed.contains("\u{fffc}"),
              field.selection.length == 0, start >= 0, start <= field.value.utf16.count,
              field.selection.location == start + typed.utf16.count else { return nil }
        let target = NSRange(location: start, length: typed.utf16.count)
        guard let span = Range(target, in: field.value),
              Self.spaces(String(field.value[span])) == Self.spaces(typed),
              Self.spaces(String(field.value[..<span.lowerBound])).hasSuffix(prefix) else { return nil }
        original = field
        range = target
        expected = Self.spaces(field.value.replacingCharacters(in: span, with: final))
        end = start + final.utf16.count
    }

    func selected(_ field: Field) -> Bool {
        field.selection == range && field.value.utf16.elementsEqual(original.value.utf16)
    }

    func landed(_ field: Field) -> Bool {
        field.selection == NSRange(location: end, length: 0) && Self.spaces(field.value) == expected
    }
}
