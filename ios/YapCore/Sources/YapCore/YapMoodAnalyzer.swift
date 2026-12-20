import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// How one utterance was said, measured from its audio: loudness, how much it swings, and
/// how fast the words came. Nothing here is the audio itself.
public struct YapProsody: Equatable, Sendable {
    /// Average level of the spoken part, 0 to 1 (RMS of 16 kHz samples).
    public var loudness: Double
    /// How much the level moves between short frames, relative to its average: 0 is a flat,
    /// even voice, 1 and above is a voice that keeps jumping.
    public var variability: Double
    /// Words per second over the time speech was actually present.
    public var wordsPerSecond: Double

    public init(loudness: Double, variability: Double, wordsPerSecond: Double) {
        self.loudness = loudness
        self.variability = variability
        self.wordsPerSecond = wordsPerSecond
    }

    /// Measures `samples` (16 kHz mono) in 50 ms frames. `speechDuration` is how long speech
    /// was present, and `wordCount` how many words were recognized in it.
    public static func measure(
        samples: [Float],
        sampleRate: Double = 16_000,
        speechDuration: TimeInterval,
        wordCount: Int
    ) -> YapProsody? {
        let frame = max(1, Int(sampleRate * 0.05))
        guard samples.count >= frame * 4 else { return nil }

        var levels: [Double] = []
        levels.reserveCapacity(samples.count / frame)
        var index = 0
        while index + frame <= samples.count {
            var sum = 0.0
            for i in index..<(index + frame) {
                let value = Double(samples[i])
                sum += value * value
            }
            levels.append((sum / Double(frame)).squareRoot())
            index += frame
        }
        guard let peak = levels.max(), peak > 0 else { return nil }
        // Frames well below the loudest are pauses between words, not the voice.
        let voiced = levels.filter { $0 >= peak * 0.15 }
        guard voiced.count >= 3 else { return nil }

        let mean = voiced.reduce(0, +) / Double(voiced.count)
        let variance = voiced.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(voiced.count)
        let seconds = max(0.3, speechDuration)
        return YapProsody(
            loudness: min(1, mean),
            variability: mean > 0 ? variance.squareRoot() / mean : 0,
            wordsPerSecond: Double(max(0, wordCount)) / seconds
        )
    }
}

/// The mood read off one turn, and how sure the analyzer is of it.
public struct YapMoodReading: Equatable, Sendable {
    public var mood: YapMoodTag
    /// 0 to 1.
    public var confidence: Double

    public init(mood: YapMoodTag, confidence: Double) {
        self.mood = mood
        self.confidence = confidence
    }
}

/// Reads the mood of an Ambient or meeting turn on the iPhone, from three kinds of
/// evidence: the sounds heard with it (laughter, a sigh), the words (sentiment from
/// `NaturalLanguage`, plus telling phrases) and how they were said (loud and fast, or quiet
/// and even).
///
/// Each mood collects evidence, the strongest wins, and a turn with too little evidence
/// gets no mood at all. A wrong label on every line would be worse than a label on some.
public struct YapMoodAnalyzer: Sendable {
    /// Below this the turn is left without a mood.
    public static let minimumConfidence = 0.35
    /// The most the analyzer will ever claim.
    public static let maximumConfidence = 0.95

    public init() {}

    /// - Parameter sentiment: -1 to 1, when it is already known. Left out, it is read from
    ///   the text with `NaturalLanguage`.
    public func analyze(
        text: String,
        soundTags: [YapSoundTag] = [],
        prosody: YapProsody? = nil,
        sentiment knownSentiment: Double? = nil
    ) -> YapMoodReading? {
        let lowered = " " + text.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ") + " "
        let wordCount = lowered.split(separator: " ").count
        guard wordCount > 0 || !soundTags.isEmpty else { return nil }

        var scores: [YapMoodTag: Double] = [:]
        func add(_ mood: YapMoodTag, _ amount: Double) {
            scores[mood, default: 0] += amount
        }

        // 1. Sounds heard alongside the words.
        let sounds = Set(soundTags)
        if sounds.contains(.laughter) { add(.upbeat, 0.62) }
        if sounds.contains(.applause) { add(.upbeat, 0.45); add(.energetic, 0.25) }
        if sounds.contains(.sigh) { add(.tense, 0.50) }
        if sounds.contains(.crying) { add(.tense, 0.55) }
        if sounds.contains(.alarm) { add(.urgent, 0.45) }
        if sounds.contains(.music) { add(.calm, 0.12) }

        // 2. The words: phrases first, then overall sentiment.
        for (mood, phrases, weight) in Self.cues {
            let hits = phrases.reduce(0) { $0 + (lowered.contains(" \($1) ") ? 1 : 0) }
            if hits > 0 {
                add(mood, min(weight * 1.6, weight * (1 + 0.3 * Double(hits - 1))))
            }
        }
        let exclamations = text.filter { $0 == "!" }.count
        if exclamations > 0 { add(.energetic, min(0.3, 0.15 * Double(exclamations))) }
        if text.hasSuffix("?"), wordCount >= 4 { add(.focused, 0.10) }

        let sentiment = max(-1, min(1, knownSentiment ?? Self.sentiment(of: text)))
        if sentiment >= 0.4 {
            add(.upbeat, 0.5 * sentiment)
        } else if sentiment <= -0.4 {
            add(.tense, 0.5 * -sentiment)
        }

        // 3. How it was said.
        if let prosody {
            let loud = prosody.loudness >= 0.12
            let quiet = prosody.loudness <= 0.035
            let fast = prosody.wordsPerSecond >= 3.3
            let slow = prosody.wordsPerSecond > 0 && prosody.wordsPerSecond <= 1.8
            let lively = prosody.variability >= 0.75
            let even = prosody.variability <= 0.40

            if loud && fast { add(.energetic, 0.42) } else if loud || fast { add(.energetic, 0.18) }
            if lively && loud { add(sentiment < -0.2 ? .tense : .energetic, 0.20) }
            if quiet && slow { add(.calm, 0.50) } else if quiet || slow { add(.calm, 0.16) }
            if even && !loud && !quiet && !fast && !slow { add(.focused, 0.44) }
            if slow && even && wordCount >= 8 { add(.reflective, 0.14) }
            // Urgency said in a rush is more urgent; said slowly it is just a word.
            if fast, scores[.urgent, default: 0] > 0 { add(.urgent, 0.15) }
        }

        guard let top = scores.max(by: { ($0.value, $1.key.rawValue) < ($1.value, $0.key.rawValue) }),
              top.value > 0 else {
            return nil
        }
        let runnerUp = scores.filter { $0.key != top.key }.values.max() ?? 0
        // Sure when one mood stands clear of the rest; unsure when two are level.
        let margin = (top.value - runnerUp) / top.value
        // Never quite certain: this is a reading of tone, not a measurement.
        let confidence = min(Self.maximumConfidence, min(1, top.value) * (0.7 + 0.3 * margin))
        guard confidence >= Self.minimumConfidence else { return nil }
        return YapMoodReading(mood: top.key, confidence: (confidence * 100).rounded() / 100)
    }

    /// Phrases that give a mood away, matched as whole words in lowercased text.
    private static let cues: [(YapMoodTag, [String], Double)] = [
        (.urgent, [
            "urgent", "urgently", "asap", "immediately", "right now", "right away", "emergency",
            "hurry", "deadline", "as soon as possible", "critical", "drop everything", "running out of time",
        ], 0.58),
        (.tense, [
            "worried", "frustrated", "frustrating", "annoyed", "annoying", "stressed", "stressful",
            "angry", "upset", "concerned", "nervous", "anxious", "broken", "blocked", "unacceptable",
            "can't believe", "fed up", "what went wrong", "not happy", "disappointed", "this is a problem",
        ], 0.50),
        (.energetic, [
            "excited", "exciting", "can't wait", "let's go", "incredible", "amazing", "unbelievable",
            "wow", "huge", "so pumped", "fantastic", "this is great",
        ], 0.48),
        (.upbeat, [
            "awesome", "great", "love it", "love this", "nice work", "well done", "congrats",
            "congratulations", "thank you", "thanks", "happy", "glad", "perfect", "good news",
            "haha", "that's funny", "nailed it",
        ], 0.40),
        (.calm, [
            "no rush", "take your time", "no worries", "all good", "relax", "it's fine", "that's fine",
            "no problem", "whenever you can", "easy", "sounds good", "no pressure",
        ], 0.46),
        (.reflective, [
            "i wonder", "looking back", "in hindsight", "thinking about", "i've been thinking", "i guess",
            "perhaps", "maybe we", "remember when", "i realized", "it made me think", "on reflection",
        ], 0.46),
        (.focused, [
            "next step", "next steps", "action item", "let's lock", "we need to", "we should", "the plan",
            "first we", "then we", "make sure", "double check", "let's test", "let's ship", "verify",
            "the goal", "priority", "scope", "i will", "let's decide", "agenda",
        ], 0.44),
    ]

    /// -1 (very negative) to 1 (very positive); 0 when it cannot be told.
    static func sentiment(of text: String) -> Double {
        #if canImport(NaturalLanguage)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8 else { return 0 }
        let tagger = NLTagger(tagSchemes: [.sentimentScore])
        tagger.string = trimmed
        let (tag, _) = tagger.tag(at: trimmed.startIndex, unit: .paragraph, scheme: .sentimentScore)
        guard let raw = tag?.rawValue, let score = Double(raw), score.isFinite else { return 0 }
        return max(-1, min(1, score))
        #else
        return 0
        #endif
    }
}
