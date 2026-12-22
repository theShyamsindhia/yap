import CoreGraphics
import Foundation

// Which letters are where, and what else the user has put on the deck. `YapKeyLayoutEngine`
// lays all of it out; nothing here draws or handles a touch.

// MARK: - The Letters

/// Where the letters are.
public enum YapKeyboardAlphaLayout: String, CaseIterable, Codable, Identifiable, Sendable {
    case qwerty
    case colemakDH
    case dvorak
    case workman
    case azerty
    case qwertz
    /// QWERTY in straight columns, with no stagger from row to row.
    case ortholinear

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .qwerty: return "QWERTY"
        case .colemakDH: return "Colemak-DH"
        case .dvorak: return "Dvorak"
        case .workman: return "Workman"
        case .azerty: return "AZERTY"
        case .qwertz: return "QWERTZ"
        case .ortholinear: return "Ortholinear"
        }
    }

    /// The three rows of letters, top row first. A layout with nine letters in a row of ten
    /// has an apostrophe in the place left over.
    public var rows: [[String]] {
        let lines: [String]
        switch self {
        case .qwerty: lines = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        case .colemakDH: lines = ["qwfpbjluy'", "arstgmneio", "zxcdvkh"]
        case .dvorak: lines = ["',.pyfgcrl", "aoeuidhtns", "qjkxbmwvz"]
        case .workman: lines = ["qdrwbjfup'", "ashtgyneoi", "zxmcvkl"]
        case .azerty: lines = ["azertyuiop", "qsdfghjklm", "wxcvbn'"]
        case .qwertz: lines = ["qwertzuiop", "asdfghjkl", "yxcvbnm"]
        case .ortholinear: lines = ["qwertyuiop", "asdfghjkl'", "zxcvbnm"]
        }
        return lines.map { $0.map(String.init) }
    }

    /// Every key stands on one of ten columns.
    public var isGrid: Bool { self == .ortholinear }

    /// How many keys of each row the left thumb has on a split deck.
    public var splitColumns: [Int] {
        self == .dvorak ? [5, 5, 4] : [5, 5, 5]
    }

    /// The two keys the index fingers rest on.
    public var homingKeys: [String] {
        switch self {
        case .qwerty, .azerty, .qwertz, .ortholinear: return ["f", "j"]
        case .colemakDH, .workman: return ["t", "n"]
        case .dvorak: return ["u", "h"]
        }
    }

    /// The numeral over a key of the top row, by where the key is and not by its letter.
    public func topRowNumeral(for output: String) -> String? {
        guard let column = rows[0].firstIndex(of: output.lowercased()), column < 10 else { return nil }
        return column == 9 ? "0" : String(column + 1)
    }

    /// What a letter types when it is flicked down. The marks keep their places on the deck
    /// whichever letters are on it, so a letter has what `YapKeyFlickMap` gives the QWERTY
    /// key in the same place.
    public func flickSymbol(for output: String) -> String? {
        let wanted = output.lowercased()
        for (row, keys) in rows.enumerated() {
            guard let column = keys.firstIndex(of: wanted) else { continue }
            let marks = Self.flickMarks[row]
            return column < marks.count ? marks[column] : nil
        }
        return nil
    }

    private static let flickMarks = ["1234567890", "@#$&*()'\"%", "!?/:;-+=_"].map { $0.map(String.init) }

    /// Where the letters are before any deck has been laid out.
    public var letterKeys: YapLetterKeyMap {
        if self == .qwerty { return .qwerty }
        let rows = self.rows
        return YapLetterKeyMap(rows: rows.enumerated().map { index, keys in
            // Each row centred under the ten keys of the top one, except on a grid.
            let start = isGrid ? (index == 2 ? 1 : 0) : max(Double(10 - keys.count) / 2, index == 2 ? 0.5 : 0)
            return (keys, start + 0.5)
        }) ?? .qwerty
    }
}

// MARK: - Keys That Do Something

/// What a key does besides typing a character. The engine gives such a key the role
/// `.blank`, so a surface that knows nothing of it draws and does nothing; one that does
/// looks at `YapKeySpec.action`.
public enum YapKeyAction: String, CaseIterable, Codable, Hashable, Sendable {
    case escape
    case tab
    /// Held for the next key: see `YapTerminalControl`.
    case control
    case arrowLeft
    case arrowDown
    case arrowUp
    case arrowRight
    case emoji
    case undo
    case snippet
    case radialPunctuation
    case timestamp

    /// What the keycap says.
    public var label: String {
        switch self {
        case .escape: return "esc"
        case .tab: return "tab"
        case .control: return "ctrl"
        case .arrowLeft: return "←"
        case .arrowDown: return "↓"
        case .arrowUp: return "↑"
        case .arrowRight: return "→"
        case .emoji: return "emoji"
        case .undo: return "undo"
        case .snippet: return "snippet"
        case .radialPunctuation: return ".?!"
        case .timestamp: return "time"
        }
    }

    /// The characters a terminal expects. `nil` for a key that sends none.
    public var terminalSequence: String? {
        switch self {
        case .escape: return "\u{1B}"
        case .tab: return "\t"
        case .arrowUp: return "\u{1B}[A"
        case .arrowDown: return "\u{1B}[B"
        case .arrowRight: return "\u{1B}[C"
        case .arrowLeft: return "\u{1B}[D"
        case .control, .emoji, .undo, .snippet, .radialPunctuation, .timestamp: return nil
        }
    }

    /// Characters to move the cursor by in an ordinary field. `nil` for a key that does not,
    /// and for up and down, which are a line and not a number of characters.
    public var cursorOffset: Int? {
        switch self {
        case .arrowLeft: return -1
        case .arrowRight: return 1
        default: return nil
        }
    }
}

/// Ctrl, held for one key or, tapped twice, until it is tapped again.
public struct YapTerminalControl: Equatable, Sendable {
    public enum State: String, Sendable {
        case off, once, locked
    }

    public private(set) var state: State = .off

    public init() {}

    public mutating func tap() {
        switch state {
        case .off: state = .once
        case .once: state = .locked
        case .locked: state = .off
        }
    }

    /// What `text` becomes. Ctrl and a key that has no control character is that key.
    public mutating func apply(to text: String) -> String {
        guard state != .off else { return text }
        if state == .once { state = .off }
        return Self.controlCharacter(for: text) ?? text
    }

    /// `c` is U+0003, `[` is Escape, and so on: the key's lowest five bits.
    public static func controlCharacter(for text: String) -> String? {
        guard text.unicodeScalars.count == 1, let scalar = text.uppercased().unicodeScalars.first else { return nil }
        if scalar == " " { return "\u{0}" }
        if scalar == "?" { return "\u{7F}" }
        guard (0x40...0x5F).contains(scalar.value) else { return nil }
        return Unicode.Scalar(scalar.value & 0x1F).map { String(Character($0)) }
    }
}

// MARK: - More Rows

/// A row over the letters.
public enum YapExtraKeyRow: Codable, Hashable, Sendable {
    /// `{ } [ ] ( ) ; = | _`
    case programmer
    /// esc, tab, ctrl and the arrows.
    case terminal
    /// The user's own: each key types all of its text.
    case pinned([String])

    /// The most rows a deck has room for.
    public static let maximumRows = 3
    public static let maximumPinnedKeys = 10
    public static let maximumPinnedLength = 12
    /// Lower than a letter key, as `YapKeyboardNumberRow` is.
    public static let heightFraction: CGFloat = 0.84

    public enum Key: Equatable, Sendable {
        case text(String)
        case action(YapKeyAction)
    }

    public static let programmerKeys = ["{", "}", "[", "]", "(", ")", ";", "=", "|", "_"]
    public static let terminalActions: [YapKeyAction] = [
        .escape, .tab, .control, .arrowLeft, .arrowDown, .arrowUp, .arrowRight
    ]

    public var keys: [Key] {
        switch self {
        case .programmer: return Self.programmerKeys.map(Key.text)
        case .terminal: return Self.terminalActions.map(Key.action)
        case .pinned(let texts):
            return texts
                .filter { !$0.isEmpty && $0.count <= Self.maximumPinnedLength && !$0.contains(where: \.isNewline) }
                .withoutRepeats.prefix(Self.maximumPinnedKeys).map(Key.text)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case kind, keys
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "programmer": self = .programmer
        case "terminal": self = .terminal
        case "pinned": self = .pinned(c.list(.keys, or: []))
        default: throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "unknown row")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .programmer: try c.encode("programmer", forKey: .kind)
        case .terminal: try c.encode("terminal", forKey: .kind)
        case .pinned(let keys):
            try c.encode("pinned", forKey: .kind)
            try c.encode(keys, forKey: .keys)
        }
    }
}

/// What stands beside Space.
public enum YapBottomRowSlot: String, CaseIterable, Codable, Hashable, Sendable {
    case comma
    case period
    case at
    case slash
    case emoji
    case undo
    case snippet
    case radialPunctuation
    case timestamp

    /// What it types. `nil` for one that does something instead.
    public var output: String? {
        switch self {
        case .comma: return ","
        case .period: return "."
        case .at: return "@"
        case .slash: return "/"
        case .emoji, .undo, .snippet, .radialPunctuation, .timestamp: return nil
        }
    }

    public var action: YapKeyAction? {
        switch self {
        case .comma, .period, .at, .slash: return nil
        case .emoji: return .emoji
        case .undo: return .undo
        case .snippet: return .snippet
        case .radialPunctuation: return .radialPunctuation
        case .timestamp: return .timestamp
        }
    }
}

// MARK: - The Radial Key

/// One key with eight marks round it: tap for the one in the middle, or slide toward another
/// and let go.
public struct YapRadialPunctuationKey: Codable, Equatable, Hashable, Sendable {
    public static let sectorCount = 8
    public static let defaultMarks = ["?", "!", ")", ";", ",", ":", "(", "'"]
    /// A finger this near where it landed is still tapping, in points.
    public static let deadZone: CGFloat = 14
    /// A finger this far away has changed its mind.
    public static let cancelRadius: CGFloat = 120
    /// How far past the edge of a sector a finger goes before the next one takes over.
    static let hysteresisDegrees = 6.0

    /// The marks clockwise from straight up: always eight.
    public private(set) var marks: [String]
    public var center: String

    public static let `default` = YapRadialPunctuationKey()

    /// Marks that are missing or empty are the usual ones in those places.
    public init(marks: [String] = YapRadialPunctuationKey.defaultMarks, center: String = ".") {
        self.marks = Self.defaultMarks.enumerated().map { index, usual in
            index < marks.count && !marks[index].isEmpty ? marks[index] : usual
        }
        self.center = center.isEmpty ? "." : center
    }

    public mutating func setMark(_ mark: String, at sector: Int) {
        guard marks.indices.contains(sector), !mark.isEmpty else { return }
        marks[sector] = mark
    }

    public enum Selection: Equatable, Sendable {
        case center
        case sector(Int)
        case cancelled
    }

    /// Which mark a finger `dx`, `dy` from where it landed is on. `dy` grows downward.
    ///
    /// - Parameter current: what it was on, so that a finger on the line between two marks
    ///   does not flicker.
    public func selection(dx: CGFloat, dy: CGFloat, current: Selection? = nil) -> Selection {
        let distance = (dx * dx + dy * dy).squareRoot()
        guard distance.isFinite, distance <= Self.cancelRadius else { return .cancelled }
        guard distance > Self.deadZone else { return .center }
        // 0 is up, and it grows clockwise.
        let degrees = Double(atan2(dx, -dy)) * 180 / .pi
        let angle = degrees < 0 ? degrees + 360 : degrees
        let width = 360 / Double(Self.sectorCount)
        if case .sector(let held)? = current, marks.indices.contains(held) {
            var off = abs(angle - Double(held) * width)
            if off > 180 { off = 360 - off }
            if off <= width / 2 + Self.hysteresisDegrees { return .sector(held) }
        }
        return .sector(Int((angle / width).rounded()) % Self.sectorCount)
    }

    /// What is typed when the finger lifts there.
    public func mark(for selection: Selection) -> String? {
        switch selection {
        case .center: return center
        case .sector(let index): return marks.indices.contains(index) ? marks[index] : nil
        case .cancelled: return nil
        }
    }

    private enum CodingKeys: String, CodingKey {
        case marks, center
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(marks: c.value(.marks, or: Self.defaultMarks), center: c.value(.center, or: "."))
    }
}

// MARK: - Key-Size Bias

/// How much wider the touch area of a key that is often missed is made. The keycaps stay
/// where they are: only the line between two of them moves, and never on to a keycap.
public enum YapKeySizeBias {
    /// Of the space between two keycaps, how much of each half may be given away.
    static let gapShare: CGFloat = 0.9
    /// Fewer presses than this say nothing.
    static let minimumPresses = 20.0

    /// A weight from 0 to 1 for each letter that is missed more than most.
    public static func weights(from history: YapKeyAccuracyHistory) -> [String: Double] {
        let known = history.records.filter { $0.value.presses >= minimumPresses }
        guard known.count > 1 else { return [:] }
        let average = known.values.reduce(0) { $0 + $1.missRate } / Double(known.count)
        var weights: [String: Double] = [:]
        for (key, record) in known {
            // Three times the usual rate, or 15 points over it, is all there is to give.
            let excess = record.missRate - average
            let weight = min(excess / max(average * 2, 0.15), 1)
            if weight > 0.05 { weights[key] = (weight * 100).rounded() / 100 }
        }
        return weights
    }

    /// How far to move the line between two keycaps `gap` apart. To the right when positive.
    static func shift(left: Double, right: Double, gap: CGFloat) -> CGFloat {
        CGFloat(min(max(left - right, -1), 1)) * max(gap, 0) / 2 * gapShare
    }
}

// MARK: - What the Deck Is Laid Out With

/// Everything the user can change about where the keys are. The default is the deck as it
/// always was, point for point.
public struct YapKeyLayoutOptions: Codable, Equatable, Hashable, Sendable {
    public static let heightScaleRange = 0.80...1.30
    public static let chinLiftRange = 0.0...32.0
    public static let keyGapRange = 0.0...8.0
    /// A portrait deck has to be a Pro Max's before it is split.
    public static let splitMinimumWidth: CGFloat = 428

    public static let `default` = YapKeyLayoutOptions()

    public var alphaLayout: YapKeyboardAlphaLayout
    /// What a key's height and the space between rows are multiplied by.
    public var heightScale: Double {
        didSet { heightScale = YapBounds.clamp(heightScale, to: Self.heightScaleRange, or: 1) }
    }
    /// Points of space under the bottom row.
    public var chinLiftPt: Double {
        didSet { chinLiftPt = YapBounds.clamp(chinLiftPt, to: Self.chinLiftRange, or: 0) }
    }
    /// Points between two keycaps. `nil` is the system keyboard's own.
    public var keyGap: Double? {
        didSet { keyGap = keyGap.map { YapBounds.clamp($0, to: Self.keyGapRange, or: 6) } }
    }
    /// Left and right halves with a dictation pad between them, where the deck is wide enough.
    public var splitsDeck: Bool
    /// The letters follow this thumb's reach. Not on a split deck, nor on an iPhone on its side.
    public var thumbArc: YapThumbArcGeometry?
    public var leftOfSpace: YapBottomRowSlot?
    public var rightOfSpace: YapBottomRowSlot?
    public var radialKey: YapRadialPunctuationKey
    /// Rows over the letters, top one first.
    public var extraRows: [YapExtraKeyRow]
    /// Lowercase letter to a weight from 0 to 1: see `YapKeySizeBias`.
    public var keySizeBias: [String: Double]

    public init(
        alphaLayout: YapKeyboardAlphaLayout = .qwerty,
        heightScale: Double = 1,
        chinLiftPt: Double = 0,
        keyGap: Double? = nil,
        splitsDeck: Bool = false,
        thumbArc: YapThumbArcGeometry? = nil,
        leftOfSpace: YapBottomRowSlot? = nil,
        rightOfSpace: YapBottomRowSlot? = nil,
        radialKey: YapRadialPunctuationKey = .default,
        extraRows: [YapExtraKeyRow] = [],
        keySizeBias: [String: Double] = [:]
    ) {
        self.alphaLayout = alphaLayout
        self.heightScale = YapBounds.clamp(heightScale, to: Self.heightScaleRange, or: 1)
        self.chinLiftPt = YapBounds.clamp(chinLiftPt, to: Self.chinLiftRange, or: 0)
        self.keyGap = keyGap.map { YapBounds.clamp($0, to: Self.keyGapRange, or: 6) }
        self.splitsDeck = splitsDeck
        self.thumbArc = thumbArc
        self.leftOfSpace = leftOfSpace
        self.rightOfSpace = rightOfSpace
        self.radialKey = radialKey
        self.extraRows = extraRows
        self.keySizeBias = keySizeBias
    }

    private enum CodingKeys: String, CodingKey {
        case alphaLayout, heightScale, chinLiftPt, keyGap, splitsDeck, thumbArc, leftOfSpace, rightOfSpace
        case radialKey, extraRows, keySizeBias
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self.default
        self.init(
            alphaLayout: c.value(.alphaLayout, or: d.alphaLayout),
            heightScale: c.value(.heightScale, or: d.heightScale),
            chinLiftPt: c.value(.chinLiftPt, or: d.chinLiftPt),
            keyGap: c.number(.keyGap, in: Self.keyGapRange),
            splitsDeck: c.value(.splitsDeck, or: d.splitsDeck),
            thumbArc: c.value(.thumbArc, or: d.thumbArc),
            leftOfSpace: c.value(.leftOfSpace, or: d.leftOfSpace),
            rightOfSpace: c.value(.rightOfSpace, or: d.rightOfSpace),
            radialKey: c.value(.radialKey, or: d.radialKey),
            extraRows: c.list(.extraRows, or: d.extraRows),
            keySizeBias: c.value(.keySizeBias, or: d.keySizeBias)
        )
    }

    // MARK: What applies where

    /// The rows over the letters for this kind of deck: none on a keypad, or on an iPhone on
    /// its side, which has no height to give.
    func rowsShown(isKeypad: Bool, isCompactLandscape: Bool) -> [YapExtraKeyRow] {
        guard !extraRows.isEmpty, !isKeypad, !isCompactLandscape else { return [] }
        return Array(extraRows.withoutRepeats.filter { !$0.keys.isEmpty }.prefix(YapExtraKeyRow.maximumRows))
    }

    /// Whether a deck this wide is split.
    public func isSplit(availableWidth: CGFloat, isCompactLandscape: Bool, isKeypad: Bool = false) -> Bool {
        splitsDeck && !isKeypad && (isCompactLandscape || availableWidth >= Self.splitMinimumWidth)
    }

    /// The arc the letters follow on this deck, if they do.
    func arc(availableWidth: CGFloat, isCompactLandscape: Bool, isKeypad: Bool) -> YapThumbArcGeometry? {
        guard let thumbArc, !isCompactLandscape, !isKeypad,
              !isSplit(availableWidth: availableWidth, isCompactLandscape: isCompactLandscape) else { return nil }
        return thumbArc
    }

    /// The deck's measurements with these options.
    func applied(to metrics: YapKeyboardMetrics) -> YapKeyboardMetrics {
        var metrics = metrics
        let isLandscape = metrics.widthClass == .compactLandscape
        // An iPhone on its side only gets shorter.
        let scale = CGFloat(isLandscape ? min(heightScale, 1) : heightScale)
        if scale != 1 {
            metrics.keyHeight *= scale
            metrics.rowGap *= scale
        }
        if !isLandscape { metrics.bottomReserve += CGFloat(chinLiftPt) }
        if let keyGap {
            metrics.keyGap = CGFloat(keyGap)
            metrics.widenedGutter = max(metrics.widenedGutter, metrics.keyGap)
        }
        return metrics
    }
}
