import Foundation

// Ambient Alerts: a notification when a watched word is said, or a watched sound is heard,
// while Ambient Listening is on. Everything that decides whether to notify, and what the
// notification may say, is here so it can be unit tested. Posting it is the app's job
// (`YapLocalNotifier`).

/// A kind of sound the user can ask to be told about.
public enum YapSoundAlertCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case doorbell
    case alarm
    case babyCrying
    case dogBarking
    case laughter
    case knocking

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .doorbell: return "Doorbell"
        case .alarm: return "Alarm or Siren"
        case .babyCrying: return "Baby Crying"
        case .dogBarking: return "Dog Barking"
        case .laughter: return "Laughter"
        case .knocking: return "Knocking"
        }
    }

    public var symbolName: String {
        switch self {
        case .doorbell: return "bell"
        case .alarm: return "light.beacon.max"
        case .babyCrying: return "drop"
        case .dogBarking: return "dog"
        case .laughter: return "face.smiling"
        case .knocking: return "hand.raised"
        }
    }

    /// The sound tag that sets this alert off.
    public var tag: YapSoundTag {
        switch self {
        case .doorbell: return .doorbell
        case .alarm: return .alarm
        case .babyCrying: return .crying
        case .dogBarking: return .dogBark
        case .laughter: return .laughter
        case .knocking: return .knock
        }
    }
}

public struct YapAmbientAlertSettings: Codable, Equatable, Sendable {
    /// Notify when one of `watchWords` is said.
    public var mentionAlertsEnabled: Bool
    /// What the user typed: words or short phrases separated by commas ("Raj, urgent").
    public var watchWords: String
    /// Notify when one of `soundCategories` is heard.
    public var soundAlertsEnabled: Bool
    public var soundCategories: Set<YapSoundAlertCategory>

    public static let defaultSoundCategories: Set<YapSoundAlertCategory> = [.doorbell, .alarm, .babyCrying]
    /// The most watch words used; more would only slow every turn down.
    public static let maxWatchWords = 20

    public init(
        mentionAlertsEnabled: Bool = false,
        watchWords: String = "",
        soundAlertsEnabled: Bool = false,
        soundCategories: Set<YapSoundAlertCategory> = YapAmbientAlertSettings.defaultSoundCategories
    ) {
        self.mentionAlertsEnabled = mentionAlertsEnabled
        self.watchWords = watchWords
        self.soundAlertsEnabled = soundAlertsEnabled
        self.soundCategories = soundCategories
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mentionAlertsEnabled = try c.decodeIfPresent(Bool.self, forKey: .mentionAlertsEnabled) ?? false
        watchWords = try c.decodeIfPresent(String.self, forKey: .watchWords) ?? ""
        soundAlertsEnabled = try c.decodeIfPresent(Bool.self, forKey: .soundAlertsEnabled) ?? false
        // A category from a newer build is dropped, not a reason to lose the others.
        let raw = try c.decodeIfPresent([String].self, forKey: .soundCategories)
        soundCategories = raw.map { Set($0.compactMap(YapSoundAlertCategory.init(rawValue:))) }
            ?? Self.defaultSoundCategories
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(mentionAlertsEnabled, forKey: .mentionAlertsEnabled)
        try c.encode(watchWords, forKey: .watchWords)
        try c.encode(soundAlertsEnabled, forKey: .soundAlertsEnabled)
        try c.encode(soundCategories.map(\.rawValue).sorted(), forKey: .soundCategories)
    }

    private enum CodingKeys: String, CodingKey {
        case mentionAlertsEnabled, watchWords, soundAlertsEnabled, soundCategories
    }

    /// The watch words, trimmed, without blanks or repeats, in the order they were typed.
    public var parsedWatchWords: [String] {
        var seen = Set<String>()
        var words: [String] = []
        for piece in watchWords.split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == ";" }) {
            let word = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard word.count >= 2, seen.insert(word.lowercased()).inserted else { continue }
            words.append(word)
            if words.count == Self.maxWatchWords { break }
        }
        return words
    }

    /// A mention alert can actually fire: it is on and there is something to watch for.
    public var watchesMentions: Bool {
        mentionAlertsEnabled && !parsedWatchWords.isEmpty
    }

    /// A sound alert can actually fire.
    public var watchesSounds: Bool {
        soundAlertsEnabled && !soundCategories.isEmpty
    }

    /// Notifications are needed at all, which is when iOS is asked for permission.
    public var needsNotifications: Bool {
        mentionAlertsEnabled || soundAlertsEnabled
    }
}

/// One notification to post.
public struct YapAmbientAlert: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case mention(word: String)
        case sound(YapSoundAlertCategory)
    }

    public var kind: Kind
    /// Identifies the rule that fired, for its cooldown: "mention:urgent", "sound:doorbell".
    public var ruleKey: String
    public var title: String
    public var body: String

    public init(kind: Kind, ruleKey: String, title: String, body: String) {
        self.kind = kind
        self.ruleKey = ruleKey
        self.title = title
        self.body = body
    }
}

/// Decides which alerts a turn sets off. Keeps the time each rule last fired, so a word
/// said five times in a row, or a dog that will not stop, makes one notification and not
/// five.
public struct YapAmbientAlertEngine: Equatable, Sendable {
    /// A rule that has fired stays quiet for this long.
    public static let cooldown: TimeInterval = 45
    /// The longest quote of a turn a notification carries.
    public static let maxQuoteLength = 110

    /// What a locked notification says about a mention. It names neither the word nor the
    /// sentence it was in.
    public static let lockedMentionBody = "Keyword heard in Ambient"
    public static let alertTitle = "Yap Ambient"

    private var lastFired: [String: Date] = [:]

    public init() {}

    /// The alerts to post for one turn (or one sound heard with no words: `text` empty).
    ///
    /// - Parameter privacyLockEnabled: with Privacy Lock on, nothing that was said appears
    ///   in a notification: a mention becomes "Keyword heard in Ambient" and a sound keeps
    ///   only its name.
    public mutating func alerts(
        text: String,
        soundTags: [YapSoundTag],
        settings: YapAmbientAlertSettings,
        privacyLockEnabled: Bool,
        now: Date = Date()
    ) -> [YapAmbientAlert] {
        var fired: [YapAmbientAlert] = []

        if settings.watchesMentions, !text.isEmpty {
            for word in settings.parsedWatchWords where Self.mentions(word, in: text) {
                let key = "mention:\(word.lowercased())"
                guard claim(key, now: now) else { continue }
                fired.append(YapAmbientAlert(
                    kind: .mention(word: word),
                    ruleKey: key,
                    title: privacyLockEnabled ? Self.alertTitle : "“\(word)” mentioned",
                    body: privacyLockEnabled ? Self.lockedMentionBody : Self.quote(text)
                ))
            }
        }

        if settings.watchesSounds, !soundTags.isEmpty {
            let heard = Set(soundTags)
            for category in YapSoundAlertCategory.allCases
            where settings.soundCategories.contains(category) && heard.contains(category.tag) {
                let key = "sound:\(category.rawValue)"
                guard claim(key, now: now) else { continue }
                fired.append(YapAmbientAlert(
                    kind: .sound(category),
                    ruleKey: key,
                    title: Self.alertTitle,
                    // A sound's name is not something anybody said, so it reads the same
                    // locked or not.
                    body: "Sound detected: \(category.displayName)"
                ))
            }
        }
        return fired
    }

    /// Forgets every cooldown, for when alerts are switched off and on again.
    public mutating func reset() {
        lastFired.removeAll()
    }

    /// Whether `ruleKey` could fire at `now`.
    public func isCoolingDown(_ ruleKey: String, now: Date = Date()) -> Bool {
        guard let last = lastFired[ruleKey] else { return false }
        let elapsed = now.timeIntervalSince(last)
        // A clock that jumped backwards must not silence a rule for hours.
        return elapsed >= 0 && elapsed < Self.cooldown
    }

    private mutating func claim(_ ruleKey: String, now: Date) -> Bool {
        guard !isCoolingDown(ruleKey, now: now) else { return false }
        lastFired[ruleKey] = now
        return true
    }

    /// Whole-word, case-insensitive: "art" is not mentioned by "start", and "Raj" is by
    /// "raj's".
    public static func mentions(_ word: String, in text: String) -> Bool {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let escaped = NSRegularExpression.escapedPattern(for: trimmed)
            .replacingOccurrences(of: " ", with: #"\s+"#)
        let pattern = #"(?<![\p{L}\p{N}])"# + escaped + #"(?![\p{L}\p{N}])"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return false
        }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// The turn in quotation marks, cut on a word boundary if it is long.
    static func quote(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxQuoteLength else { return "“\(trimmed)”" }
        var cut = String(trimmed.prefix(maxQuoteLength))
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) > maxQuoteLength / 2 {
            cut = String(cut[..<space])
        }
        return "“\(cut)…”"
    }
}
