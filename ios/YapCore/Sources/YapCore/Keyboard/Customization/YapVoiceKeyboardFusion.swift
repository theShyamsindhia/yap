import CoreGraphics
import Foundation

// Voice and keys at once: keys that change what is said while it is said, a voice that picks
// from the bar, and how much of the keyboard is a microphone.

// MARK: - Voice modifiers

/// A key held while talking.
public enum YapVoiceModifierKey: String, CaseIterable, Codable, Identifiable, Sendable {
    case shift
    /// `123`.
    case numbers
    case code
    case emoji

    public var id: String { rawValue }
}

public enum YapVoiceModifierEffect: String, CaseIterable, Codable, Identifiable, Sendable {
    /// "the quick fox" is "The Quick Fox".
    case titleCase
    /// "four one five" is "415", and "twenty three" is "23".
    case literalDigits
    /// "foo dot bar open paren close paren" is "foo.bar()".
    case spokenSymbols
    /// "thumbs up" is 👍.
    case emojiNames
    case none

    public var id: String { rawValue }
}

/// Which key does what to the words said while it is held.
public struct YapVoiceModifierMap: Codable, Equatable, Sendable {
    public static let defaultEffects: [YapVoiceModifierKey: YapVoiceModifierEffect] = [
        .shift: .titleCase, .numbers: .literalDigits, .code: .spokenSymbols, .emoji: .emojiNames
    ]

    public var isEnabled: Bool
    /// By raw value, and only what differs from the usual.
    private var changes: [String: String]

    public init(isEnabled: Bool = false, _ effects: [YapVoiceModifierKey: YapVoiceModifierEffect] = [:]) {
        self.isEnabled = isEnabled
        changes = [:]
        for (key, effect) in effects { self[key] = effect }
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, changes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = c.value(.isEnabled, or: false)
        changes = c.value(.changes, or: [:])
    }

    public subscript(key: YapVoiceModifierKey) -> YapVoiceModifierEffect {
        get { changes[key.rawValue].flatMap(YapVoiceModifierEffect.init) ?? Self.defaultEffects[key] ?? .none }
        set { changes[key.rawValue] = newValue == Self.defaultEffects[key] ? nil : newValue.rawValue }
    }

    /// `text` as it goes in after being said with `held` down.
    public func apply(_ held: Set<YapVoiceModifierKey>, to text: String) -> String {
        guard isEnabled else { return text }
        // Always in the same order, whichever key went down first.
        return YapVoiceModifierKey.allCases.filter(held.contains).map { self[$0] }.withoutRepeats
            .sorted { Self.order($0) < Self.order($1) }
            .reduce(text) { YapVoiceModifierEngine.apply($1, to: $0) }
    }

    /// Case last: it has to see the words as they will be.
    private static func order(_ effect: YapVoiceModifierEffect) -> Int {
        switch effect {
        case .emojiNames: return 0
        case .spokenSymbols: return 1
        case .literalDigits: return 2
        case .titleCase: return 3
        case .none: return 4
        }
    }
}

public enum YapVoiceModifierEngine {
    public static func apply(_ effect: YapVoiceModifierEffect, to text: String) -> String {
        switch effect {
        case .none: return text
        case .titleCase: return titleCased(text)
        case .literalDigits: return digits(in: text)
        case .spokenSymbols: return symbols(in: text)
        case .emojiNames: return emoji(in: text)
        }
    }

    // MARK: Title Case

    /// The words a title leaves small unless they are at one of its ends.
    private static let small: Set<String> = [
        "a", "an", "the", "and", "or", "but", "nor", "of", "to", "in", "on", "at", "by", "for", "from", "with", "as"
    ]

    static func titleCased(_ text: String) -> String {
        let words = YapVoiceMagicText.words(in: text)
        var characters = Array(text).map(String.init)
        for (index, word) in words.enumerated() {
            let isEnd = index == 0 || index == words.count - 1 || word.startsSentence
            if !isEnd, small.contains(word.normalized) { continue }
            guard !YapVoiceMagicText.hasOwnSpelling(word.core) else { continue }
            characters[word.start] = characters[word.start].uppercased()
        }
        return characters.joined()
    }

    // MARK: Digits

    private static let tens: Set<Int> = [20, 30, 40, 50, 60, 70, 80, 90]
    private static let scales = ["hundred": 100, "thousand": 1_000, "million": 1_000_000, "billion": 1_000_000_000]

    /// Words in a run of number words become digits: a run of single digits is spelled out one
    /// after another, as a phone number is, and any other is the number it says.
    static func digits(in text: String) -> String {
        rewrite(text) { words, start in
            var numbers: [(value: Int, isScale: Bool)] = []
            var end = start
            while end < words.count {
                let word = words[end]
                // A comma or a full stop ends a run: "one, two" is two numbers.
                if end > start, !words[end - 1].trailing.isEmpty { break }
                if let scale = scales[word.normalized] {
                    guard !numbers.isEmpty else { break }
                    numbers.append((scale, true))
                } else if word.normalized == "oh", !numbers.isEmpty, numbers.allSatisfy({ !$0.isScale && $0.value < 10 }) {
                    numbers.append((0, false))
                } else if let value = YapVoiceMagicText.digits[YapVoiceMagicText.fold(word.core)].flatMap(Int.init) {
                    numbers.append((value, false))
                } else if word.normalized == "and", numbers.last?.isScale == true, end + 1 < words.count,
                          YapVoiceMagicText.digits[YapVoiceMagicText.fold(words[end + 1].core)] != nil {
                    // "two hundred and five".
                } else {
                    break
                }
                end += 1
            }
            guard !numbers.isEmpty else { return nil }
            return (Self.written(numbers), end - start)
        }
    }

    private static func written(_ numbers: [(value: Int, isScale: Bool)]) -> String {
        guard numbers.contains(where: \.isScale) else {
            // "twenty three" is one number; "four one five" and "nineteen eighty" are written
            // side by side.
            var parts: [String] = []
            var index = 0
            while index < numbers.count {
                let value = numbers[index].value
                if tens.contains(value), index + 1 < numbers.count, (1...9).contains(numbers[index + 1].value) {
                    parts.append(String(value + numbers[index + 1].value))
                    index += 2
                } else {
                    parts.append(String(value))
                    index += 1
                }
            }
            return parts.joined()
        }
        var total = 0, group = 0
        for (value, isScale) in numbers {
            if !isScale {
                group = min(group + value, 1_000_000)
            } else if value == 100 {
                group = min(max(group, 1) * 100, 1_000_000)
            } else {
                total = min(total + max(group, 1) * value, Int.max / 4)
                group = 0
            }
        }
        return String(total + group)
    }

    // MARK: Symbols

    private enum Spacing {
        /// Against what is on both sides.
        case none
        /// A space on both sides.
        case both
        /// Against what comes after it.
        case after
        /// Against what comes before it.
        case before
    }

    private static let spoken: [(words: [String], text: String, spacing: Spacing)] = {
        let table: [(String, String, Spacing)] = [
            ("open paren", "(", .none), ("close paren", ")", .before), ("open parenthesis", "(", .none),
            ("close parenthesis", ")", .before), ("open bracket", "[", .none), ("close bracket", "]", .before),
            ("open brace", "{", .both), ("close brace", "}", .both), ("open angle", "<", .none), ("close angle", ">", .before),
            ("double equals", "==", .both), ("triple equals", "===", .both), ("not equals", "!=", .both),
            ("less than", "<", .both), ("greater than", ">", .both), ("fat arrow", "=>", .both), ("arrow", "->", .both),
            ("equals", "=", .both), ("plus", "+", .both), ("minus", "-", .both), ("times", "*", .both),
            ("dot", ".", .none), ("comma", ",", .before), ("colon", ":", .before), ("double colon", "::", .none),
            ("semicolon", ";", .before), ("underscore", "_", .none), ("dash", "-", .none), ("hyphen", "-", .none),
            ("slash", "/", .none), ("forward slash", "/", .none), ("backslash", "\\", .none), ("pipe", "|", .both),
            ("ampersand", "&", .both), ("at sign", "@", .none), ("hashtag", "#", .after), ("hash", "#", .after),
            ("dollar sign", "$", .after), ("percent sign", "%", .before), ("caret", "^", .none), ("tilde", "~", .after),
            ("backtick", "`", .none), ("bang", "!", .after), ("question mark", "?", .before),
            ("exclamation mark", "!", .before), ("single quote", "'", .none), ("double quote", "\"", .none)
        ]
        // The longest first: "double equals" before "equals".
        return table.map { ($0.0.split(separator: " ").map(String.init), $0.1, $0.2) }
            .sorted { $0.words.count > $1.words.count }
    }()

    static func symbols(in text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let plain = words.map { YapVoiceMagicText.fold($0.trimmingCharacters(in: .punctuationCharacters)) }
        var output = ""
        var joinsNext = true
        var index = 0
        while index < words.count {
            let match = spoken.first { entry in
                index + entry.words.count <= words.count && Array(plain[index..<(index + entry.words.count)]) == entry.words
            }
            guard let match else {
                if !joinsNext { output += " " }
                output += words[index]
                joinsNext = false
                index += 1
                continue
            }
            let isAgainstLast = match.spacing == .none || match.spacing == .before
            if !isAgainstLast, !joinsNext { output += " " }
            output += match.text
            joinsNext = match.spacing == .none || match.spacing == .after
            index += match.words.count
        }
        return output
    }

    // MARK: Emoji

    private static let longestEmojiName = 5

    static func emoji(in text: String) -> String {
        rewrite(text) { words, start in
            for count in stride(from: min(longestEmojiName, words.count - start), through: 1, by: -1) {
                let slice = words[start..<(start + count)]
                guard slice.dropLast().allSatisfy({ $0.trailing.isEmpty }) else { continue }
                let name = slice.map { YapVoiceMagicText.fold($0.core) }.joined(separator: " ")
                if let emoji = emojiNames[name] { return (emoji, count) }
            }
            return nil
        }
    }

    /// Folded name or alias to its emoji. Of two with one name the first in the catalog has
    /// it, and a name before an alias.
    private static let emojiNames: [String: String] = {
        var names: [String: String] = [:]
        let all = YapEmojiCatalog.shared.all
        for emoji in all {
            let name = YapVoiceMagicText.fold(emoji.name)
            if names[name] == nil { names[name] = emoji.character }
        }
        for emoji in all {
            for alias in emoji.aliases {
                let name = YapVoiceMagicText.fold(alias).replacingOccurrences(of: "_", with: " ")
                // "on", "up" and the like are said for themselves.
                if name.count > 2, !YapVoiceMagicText.smallWords.contains(name), names[name] == nil {
                    names[name] = emoji.character
                }
            }
        }
        return names
    }()

    // MARK: Rewriting

    /// Goes through the words of `text` and puts what `change` gives in place of the ones it
    /// takes. Everything between them, and the punctuation after them, stays.
    private static func rewrite(
        _ text: String, _ change: ([YapVoiceMagicText.Word], Int) -> (text: String, count: Int)?
    ) -> String {
        let characters = Array(text)
        let words = YapVoiceMagicText.words(in: characters)
        var output = ""
        var place = 0, index = 0
        while index < words.count {
            guard let (replacement, count) = change(words, index), count > 0 else {
                index += 1
                continue
            }
            output += String(characters[place..<words[index].start]) + replacement
            place = words[index + count - 1].end
            index += count
        }
        return output + String(characters[place...])
    }
}

// MARK: - Speak to pick

/// Chooses one of the bar's candidates by what the user says: the word itself, or which one
/// it is.
public enum YapSpeakToPick {
    public static let candidateRange = 3...8
    /// A candidate sounds at least this much like what was said, and more so than any other
    /// by `minimumMargin`. Otherwise nothing is picked.
    public static let minimumSimilarity = 0.6
    public static let minimumMargin = 0.06

    public struct Pick: Equatable, Sendable {
        public var index: Int
        public var similarity: Double
        /// Over the next best. 1 for one picked by its number.
        public var margin: Double
    }

    private static let ordinals: [String: Int] = [
        "first": 0, "second": 1, "third": 2, "fourth": 3, "fifth": 4, "sixth": 5, "seventh": 6, "eighth": 7
    ]

    /// `nil` when nothing was said, when there are fewer than three candidates, and when it
    /// could have been more than one of them. Past the eighth they are not looked at.
    public static func pick(heard: String, candidates: [String]) -> Pick? {
        guard candidates.count >= candidateRange.lowerBound else { return nil }
        let candidates = Array(candidates.prefix(candidateRange.upperBound))
        let words = YapVoiceMagicText.words(in: heard).map(\.normalized)
        guard !words.isEmpty else { return nil }
        let said = words.joined(separator: " ")
        // A candidate said as it is written comes before its number: "second" may be one.
        if let index = candidates.firstIndex(where: {
            YapVoiceMagicText.words(in: $0).map(\.normalized).joined(separator: " ") == said
        }) {
            return Pick(index: index, similarity: 1, margin: 1)
        }
        if let index = position(in: words, of: candidates.count) { return Pick(index: index, similarity: 1, margin: 1) }

        let ranked = candidates.enumerated()
            .map { (index: $0.offset, similarity: similarity(heard, $0.element)) }
            .sorted { $0.similarity != $1.similarity ? $0.similarity > $1.similarity : $0.index < $1.index }
        let margin = ranked[0].similarity - ranked[1].similarity
        guard ranked[0].similarity >= minimumSimilarity, margin >= minimumMargin else { return nil }
        return Pick(index: ranked[0].index, similarity: ranked[0].similarity, margin: margin)
    }

    /// "the second one", "number two", "last".
    private static func position(in words: [String], of count: Int) -> Int? {
        let said = words.filter { !["the", "1", "option", "number", "pick", "choose"].contains($0) || words.count == 1 }
        if words == ["number", "1"] || words == ["option", "1"] { return 0 }
        guard said.count == 1, let word = said.first else { return nil }
        if word == "last" { return count - 1 }
        if let index = ordinals[word] { return index < count ? index : nil }
        guard ["number", "option"].contains(words[0]), let number = Int(word), (1...count).contains(number) else { return nil }
        return number - 1
    }

    /// Word by word where there are as many of each, and otherwise as one long word: "to do"
    /// against "todo".
    private static func similarity(_ heard: String, _ candidate: String) -> Double {
        let a = YapVoiceMagicText.words(in: heard).map(\.core)
        let b = YapVoiceMagicText.words(in: candidate).map(\.core)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let whole = YapPhoneticDistance.similarity(a.joined(), b.joined())
        guard a.count == b.count, a.count > 1 else { return whole }
        let pairs = zip(a, b).map { YapPhoneticDistance.similarity($0, $1) }
        return max(whole, pairs.reduce(0, +) / Double(pairs.count))
    }
}

// MARK: - Tone dial

/// How much a dictation is tidied before it goes in.
public enum YapToneDialSetting: String, CaseIterable, Codable, Identifiable, Sendable {
    /// Every word as it was said.
    case verbatim
    /// Without the ums and the false starts.
    case clean
    case polished
    case bullets

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .verbatim: return "Verbatim"
        case .clean: return "Clean"
        case .polished: return "Polished"
        case .bullets: return "Bullets"
        }
    }
}

/// The knurled dial: a drag turns it a notch at a time, and it stops at both ends.
public struct YapToneDial: Equatable, Sendable {
    /// Points of drag from one notch to the next.
    public static let notch = 26.0
    static let slack = 0.2

    public private(set) var setting: YapToneDialSetting
    private var origin: Int?
    private var detent = 0

    public init(setting: YapToneDialSetting = .clean) {
        self.setting = setting
    }

    private static func index(of setting: YapToneDialSetting) -> Int {
        YapToneDialSetting.allCases.firstIndex(of: setting) ?? 0
    }

    public mutating func beginDrag() {
        origin = Self.index(of: setting)
        detent = 0
    }

    /// - Parameter translation: points from where the drag began, right or up being positive.
    /// - Returns: the notches passed since the last call: one tick for each.
    @discardableResult
    public mutating func drag(translation: Double) -> Int {
        guard let origin else { return 0 }
        detent = YapDragDetents.detent(translation: translation, step: Self.notch, slack: Self.slack, current: detent)
        let before = Self.index(of: setting)
        let after = min(max(origin + detent, 0), YapToneDialSetting.allCases.count - 1)
        setting = YapToneDialSetting.allCases[after]
        return abs(after - before)
    }

    public mutating func endDrag() {
        origin = nil
        detent = 0
    }
}

// MARK: - Blend

/// One slider from a keyboard that is all microphone to one that is all keys.
public enum YapVoiceKeyBlend {
    public enum Posture: String, CaseIterable, Codable, Sendable {
        /// The dictation pad over one row of keys.
        case voiceOnly
        /// A narrow pad over the letters.
        case reed
        /// The letters, and the microphone on the bar.
        case fullQwerty
    }

    /// Where one posture gives way to the next, and how far past it the slider goes before it
    /// does, so that a finger resting there does not flip the keyboard back and forth.
    static let reedStart = 0.25
    static let qwertyStart = 0.75
    static let hysteresis = 0.04

    public struct Layout: Equatable, Sendable {
        public var posture: Posture
        /// How much of the keyboard's height is the dictation pad, 0 to 1.
        public var padFraction: Double
        /// How much of the letters shows, 0 to 1.
        public var keysOpacity: Double
        /// The microphone key's size against its usual one.
        public var micScale: Double
        /// How tall the bar is against its usual height.
        public var barProportion: Double
    }

    public static func posture(_ blend: Double, current: Posture? = nil) -> Posture {
        let blend = YapBounds.clamp(blend, to: 0...1, or: 0)
        func edge(_ place: Double, isPast: Bool) -> Double { isPast ? place - hysteresis : place + hysteresis }
        let reed: Double, qwerty: Double
        switch current {
        case nil: (reed, qwerty) = (reedStart, qwertyStart)
        case .voiceOnly: (reed, qwerty) = (edge(reedStart, isPast: false), edge(qwertyStart, isPast: false))
        case .reed: (reed, qwerty) = (edge(reedStart, isPast: true), edge(qwertyStart, isPast: false))
        case .fullQwerty: (reed, qwerty) = (edge(reedStart, isPast: true), edge(qwertyStart, isPast: true))
        }
        return blend < reed ? .voiceOnly : blend < qwerty ? .reed : .fullQwerty
    }

    /// Everything but the posture moves evenly with the slider: nothing jumps on the way.
    public static func layout(_ blend: Double, current: Posture? = nil) -> Layout {
        let blend = YapBounds.clamp(blend, to: 0...1, or: 0)
        return Layout(
            posture: posture(blend, current: current),
            padFraction: 0.78 * (1 - YapBounds.smoothstep(blend, from: 0, to: 1)),
            keysOpacity: YapBounds.smoothstep(blend, from: 0.08, to: 0.45),
            micScale: 1 + 1.4 * (1 - YapBounds.smoothstep(blend, from: 0, to: 1)),
            barProportion: 0.7 + 0.3 * YapBounds.smoothstep(blend, from: 0.1, to: 0.9)
        )
    }

    /// Where the slider is for someone who has never moved it.
    public static func initial(for mode: YapKeyboardDeckMode) -> Double { mode == .abc ? 1 : 0 }
}

// MARK: - Landing

/// How a dictation goes into the text.
public enum YapLandingStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case allAtOnce
    case wordByWordTick
    /// It waits on the bar first: `YapProofStrip`.
    case proofStrip

    public var id: String { rawValue }

    public struct Step: Equatable, Sendable {
        public var text: String
        /// Seconds after the first.
        public var delay: TimeInterval
        public var ticks: Bool
    }

    /// Between two words, and the longest the whole of it may take.
    static let wordInterval: TimeInterval = 0.045
    static let longest: TimeInterval = 0.9

    /// What to insert, and when. Together the steps are `text`, character for character. None
    /// for the proof strip, which inserts when it is told to.
    public func steps(for text: String, reducesMotion: Bool = false) -> [Step] {
        guard !text.isEmpty else { return [] }
        switch self {
        case .proofStrip: return []
        case .allAtOnce: return [Step(text: text, delay: 0, ticks: false)]
        case .wordByWordTick:
            guard !reducesMotion else { return [Step(text: text, delay: 0, ticks: true)] }
            var pieces: [String] = []
            for character in text {
                // Each word with the space after it.
                if let last = pieces.last?.last, last.isWhitespace, !character.isWhitespace {
                    pieces.append(String(character))
                } else if pieces.isEmpty {
                    pieces.append(String(character))
                } else {
                    pieces[pieces.count - 1].append(character)
                }
            }
            let interval = min(Self.wordInterval, Self.longest / Double(max(pieces.count - 1, 1)))
            return pieces.enumerated().map { Step(text: $1, delay: Double($0) * interval, ticks: true) }
        }
    }
}

/// What the microphone key looks like.
public enum YapMicCapPersonality: String, CaseIterable, Codable, Identifiable, Sendable {
    case recButton
    case shutterRelease
    case warmthLampRing

    public var id: String { rawValue }

    /// How bright its lamp or ring is, 0 to 1.
    public func lamp(phase: YapKeyboardVoicePhase, level: Double = 0) -> Double {
        let level = YapBounds.clamp(level, to: 0...1, or: 0)
        switch (self, phase) {
        case (_, .needsWake), (_, .needsFullAccess): return 0
        case (.recButton, .listening): return 1
        case (.recButton, _): return 0
        case (.shutterRelease, .listening): return 0.6
        case (.shutterRelease, _): return 0
        case (.warmthLampRing, .listening): return 0.55 + 0.45 * level
        case (.warmthLampRing, .ready): return 0.18
        case (.warmthLampRing, .connecting), (.warmthLampRing, .processing): return 0.35
        }
    }
}

public struct YapVoiceFusionConfig: Codable, Equatable, Sendable {
    public static let `default` = YapVoiceFusionConfig()

    public var modifiers: YapVoiceModifierMap
    public var speakToPick: Bool
    /// `nil` is how dictation is set in Yap.
    public var tone: YapToneDialSetting?
    /// 0 to 1. `nil` follows the keyboard chosen in Settings.
    public var blend: Double?
    public var landing: YapLandingStyle
    /// `nil` is the plain microphone.
    public var micCap: YapMicCapPersonality?

    public init(
        modifiers: YapVoiceModifierMap = YapVoiceModifierMap(),
        speakToPick: Bool = false,
        tone: YapToneDialSetting? = nil,
        blend: Double? = nil,
        landing: YapLandingStyle = .allAtOnce,
        micCap: YapMicCapPersonality? = nil
    ) {
        self.modifiers = modifiers
        self.speakToPick = speakToPick
        self.tone = tone
        self.blend = blend.map { YapBounds.clamp($0, to: 0...1, or: 0) }
        self.landing = landing
        self.micCap = micCap
    }

    private enum CodingKeys: String, CodingKey {
        case modifiers, speakToPick, tone, blend, landing, micCap
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            modifiers: c.value(.modifiers, or: YapVoiceModifierMap()),
            speakToPick: c.value(.speakToPick, or: false),
            tone: c.value(.tone, or: nil),
            blend: c.number(.blend, in: 0...1),
            landing: c.value(.landing, or: .allAtOnce),
            micCap: c.value(.micCap, or: nil)
        )
    }

    public func blend(for mode: YapKeyboardDeckMode) -> Double {
        blend ?? YapVoiceKeyBlend.initial(for: mode)
    }
}
