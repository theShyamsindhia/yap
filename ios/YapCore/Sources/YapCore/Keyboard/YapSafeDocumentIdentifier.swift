import Foundation

/// Reads `UITextDocumentProxy.documentIdentifier` without trusting its declaration.
///
/// The property is declared `NSUUID *` with no nullability note inside an
/// `NS_ASSUME_NONNULL` region, so Swift imports it as a non-optional `UUID`. On a real
/// iPhone the proxy can hand back `nil` all the same: the keyboard is asked for its view
/// before the app in front has finished connecting, and until it has there is no document
/// to name. Swift bridges the return value of a non-optional property without a check, and
/// bridging `nil` to `UUID` traps (`EXC_BREAKPOINT`). In a keyboard extension that ends
/// the process before the first frame, and iOS falls back to the system keyboard.
///
/// So the identifier is never read through the Swift property. It is asked for by selector,
/// and whatever comes back is checked before it is believed.
public enum YapSafeDocumentIdentifier {
    /// The selector behind the property.
    public static let selectorName = "documentIdentifier"
    private static let selector = NSSelectorFromString(selectorName)

    /// The proxy's document identifier, or `nil` when it has none yet, is not an object
    /// that has one, or answers with something that is not a UUID.
    public static func read(from proxy: AnyObject?) -> UUID? {
        guard let object = proxy as? NSObject else { return nil }
        guard object.responds(to: selector) else { return nil }
        // `perform` returns an optional: a nil from Objective-C stays a nil here.
        guard let value = object.perform(selector)?.takeUnretainedValue() else { return nil }
        if let uuid = value as? NSUUID {
            return uuid as UUID
        }
        return nil
    }

    /// The same, as the string the typing engine compares fields by.
    public static func readString(from proxy: AnyObject?) -> String? {
        read(from: proxy)?.uuidString
    }
}
