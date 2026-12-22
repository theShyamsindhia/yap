import Foundation

// What every part of Yap Keyboard's customization is read from disk with. A choice a later
// build adds, or one that cannot be read, costs that one choice and never the others.

extension KeyedDecodingContainer {
    /// The value under `key`, or `fallback` where there is none that can be read.
    func value<T: Decodable>(_ key: Key, or fallback: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? fallback
    }

    /// The number under `key` held to `range`, or `fallback`.
    func number(_ key: Key, in range: ClosedRange<Double>, or fallback: Double) -> Double {
        YapBounds.clamp(value(key, or: fallback), to: range, or: fallback)
    }

    /// The number under `key` held to `range`, or `nil` where there is none.
    func number(_ key: Key, in range: ClosedRange<Double>) -> Double? {
        guard let value = try? decodeIfPresent(Double.self, forKey: key), value.isFinite else { return nil }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    /// The list under `key` without the entries this build cannot read, or `fallback` where
    /// there is no list.
    func list<T: Decodable>(_ key: Key, or fallback: [T]) -> [T] {
        guard let entries = try? decodeIfPresent([YapReadableOrNot<T>].self, forKey: key) else { return fallback }
        return entries.compactMap(\.value)
    }
}

private struct YapReadableOrNot<T: Decodable>: Decodable {
    let value: T?

    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}

enum YapBounds {
    /// `value` held to `range`; `fallback` for one that is not a number.
    static func clamp(_ value: Double, to range: ClosedRange<Double>, or fallback: Double) -> Double {
        value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : fallback
    }

    /// 0 at `start` or before, 1 at `end` or after, and eased between.
    static func smoothstep(_ value: Double, from start: Double, to end: Double) -> Double {
        guard value.isFinite, end > start else { return 0 }
        let t = min(max((value - start) / (end - start), 0), 1)
        return t * t * (3 - 2 * t)
    }
}

extension Array where Element: Hashable {
    /// Each element once, where it first appears.
    var withoutRepeats: [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}

/// A color of the user's own, `0xRRGGBB`. Stored as `#RRGGBB`.
public struct YapAccentTint: Codable, Hashable, Sendable {
    public var hex: UInt32

    public init(_ hex: UInt32) {
        self.hex = hex & 0xFF_FFFF
    }

    public var color: YapThemeColor { YapThemeColor(hex) }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard text.hasPrefix("#"), text.utf8.count == 7, let hex = UInt32(text.dropFirst(), radix: 16) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not #RRGGBB"))
        }
        self.init(hex)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode("#" + String(format: "%06X", hex))
    }
}
