import Foundation

/// What was just said, for reading a word that is typed again because it was misheard.
///
/// A person who deletes a dictated word and taps it out on Reed is most likely after one of the
/// recognizer's other guesses, or a name somebody said a moment ago. So sloppy taps lean that
/// way. They lean and no more: taps that are clearly another word are still that word.
public struct YapReedVoiceFusionContext: Sendable {
    /// What each word gains, in natural logarithms: this times its `YapAcousticRunnerUp.score`.
    static let alternateWeight = 4.5
    /// What a word of something heard lately gains.
    static let heardWeight = 1.5
    /// What the word that was wrong loses.
    static let mishearingPenalty = 2.5
    static let maximumHeardWords = 200
    static let maximumHeardTurns = 40

    /// The words above, by their letters, so that names no list has can be typed as well.
    let index: YapReedLexiconIndex
    /// By normalized word.
    let gains: [String: Double]

    public var isEmpty: Bool { index.count == 0 && gains.isEmpty }

    /// - Parameters:
    ///   - alternates: What Second Hearing has for the word, `YapSecondHearingMatch.runnerUps`.
    ///   - misheard: The dictated word that is being replaced.
    ///   - heardWords: Words said lately, the latest first.
    public init(alternates: [YapAcousticRunnerUp] = [], misheard: String? = nil, heardWords: [String] = []) {
        var gains: [String: Double] = [:]
        var words: [String] = []
        func add(_ text: String, _ gain: Double) {
            guard gain.isFinite, YapReedLexiconIndex.tapKeys(of: text) != nil else { return }
            let key = YapKeyboardEditDistance.normalized(text)
            if gains[key] == nil { words.append(text) }
            gains[key] = max(gains[key] ?? 0, gain)
        }
        for alternate in alternates {
            add(alternate.text, Self.alternateWeight * min(max(alternate.score, 0), 1))
        }
        for word in heardWords.prefix(Self.maximumHeardWords) { add(word, Self.heardWeight) }
        if let misheard {
            // Only a word nothing speaks for: Second Hearing never offers the word itself.
            let key = YapKeyboardEditDistance.normalized(misheard)
            if gains[key] == nil { gains[key] = -Self.mishearingPenalty }
        }
        self.gains = gains
        index = YapReedLexiconIndex(userWords: words)
    }

    /// From the word Second Hearing says the caret is on, and what Heard has.
    ///
    /// `nil` with Privacy Lock on and in a sensitive field, as with both engines, and when
    /// there is nothing to go by.
    public init?(
        secondHearing match: YapSecondHearingMatch?,
        heard: YapHeardPhraseIndex? = nil,
        isPrivacyLocked: Bool,
        isSensitiveField: Bool,
        now: Date = Date()
    ) {
        guard !isPrivacyLocked, !isSensitiveField else { return nil }
        self.init(
            alternates: match?.runnerUps ?? [], misheard: match?.word.text,
            heardWords: heard.map { Self.words(of: $0, now: now) } ?? []
        )
        if isEmpty { return nil }
    }

    /// The words of the latest turns that say something, the latest first.
    static func words(of heard: YapHeardPhraseIndex, now: Date) -> [String] {
        var seen = Set<String>()
        var words: [String] = []
        for entry in heard.entries.suffix(maximumHeardTurns).reversed() {
            let age = now.timeIntervalSince(entry.recordedAt)
            guard age < heard.ttlSeconds, age > -60 else { continue }
            for word in YapVoiceMagicText.words(in: entry.text) where word.isContent {
                guard word.core.count > 1, seen.insert(word.normalized).inserted else { continue }
                // A capital that only starts the sentence is not how the word is written.
                let isName = !word.startsSentence || YapVoiceMagicText.hasOwnSpelling(word.core)
                words.append(isName ? word.core : YapVoiceMagicText.lowercasingFirst(word.core))
                if words.count == maximumHeardWords { return words }
            }
        }
        return words
    }

    func gain(for word: String) -> Double {
        gains.isEmpty ? 0 : gains[YapKeyboardEditDistance.normalized(word)] ?? 0
    }
}
