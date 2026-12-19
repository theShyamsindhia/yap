import Foundation

/// A sound-alike Yap has learned for this speaker: the recognizer writes `heard`, the
/// speaker means `intended` ("broad" → "prod").
///
/// Yap for Mac learns these from the edits made after a dictation. The iPhone keeps the
/// same list so its dictations benefit too; syncing it from the Mac is Build 5 Part B, and
/// until then the list is simply empty.
public struct YapLearnedCorrection: Identifiable, Codable, Equatable, Sendable {
    /// What the recognizer wrote.
    public var heard: String
    /// What the speaker meant.
    public var intended: String
    /// 0 to 1. At `autoApplyConfidence` and above the correction is applied outright; below
    /// it, it is only offered to the on-device rewrite as a hint.
    public var confidence: Double
    /// Last change, for last-write-wins when syncing with the Mac.
    public var updatedAt: Date
    /// Tombstone: kept so a deletion reaches other devices, and never applied.
    public var deleted: Bool

    /// Sure enough to replace the word without asking a language model.
    public static let autoApplyConfidence = 0.8
    /// Below this a correction is not even offered as a hint.
    public static let hintConfidence = 0.3

    /// The same key Yap for Mac uses, so the two lists line up when they sync.
    public var id: String {
        Self.makeID(heard: heard, intended: intended)
    }

    public static func makeID(heard: String, intended: String) -> String {
        "\(heard.lowercased())→\(intended)"
    }

    public init(
        heard: String,
        intended: String,
        confidence: Double = 1.0,
        updatedAt: Date = YapSyncClock.now(),
        deleted: Bool = false
    ) {
        self.heard = heard
        self.intended = intended
        self.confidence = min(1, max(0, confidence))
        self.updatedAt = updatedAt
        self.deleted = deleted
    }

    private enum CodingKeys: String, CodingKey {
        case heard, intended, confidence, updatedAt, deleted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        heard = try c.decode(String.self, forKey: .heard)
        intended = try c.decode(String.self, forKey: .intended)
        let decoded = try c.decodeIfPresent(Double.self, forKey: .confidence) ?? 1.0
        confidence = min(1, max(0, decoded))
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date(timeIntervalSince1970: 0)
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
    }

    /// Something that can be used: not deleted, and both sides filled in and different.
    public var isUsable: Bool {
        let h = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        let i = intended.trimmingCharacters(in: .whitespacesAndNewlines)
        return !deleted && !h.isEmpty && !i.isEmpty && h.caseInsensitiveCompare(i) != .orderedSame
    }
}

/// What the learned corrections did to one dictation.
public struct YapLearnedOutcome: Equatable, Sendable {
    public var text: String
    /// How many confident corrections were applied.
    public var appliedCount: Int
    /// Less certain corrections whose heard word is in the text, for the rewrite to weigh.
    public var hints: [YapLearnedHint]

    public init(text: String, appliedCount: Int = 0, hints: [YapLearnedHint] = []) {
        self.text = text
        self.appliedCount = appliedCount
        self.hints = hints
    }
}

public enum YapLearnedCorrections {
    /// The most hints handed to the rewrite, as on the Mac.
    public static let maxHints = 3

    /// Applies the confident corrections to `text` as whole words, and collects the less
    /// certain ones that actually occur in it as hints.
    ///
    /// A correction never fires inside a longer word ("broad" does not touch "broadcast"),
    /// and the replacement keeps a leading capital when the heard word had one.
    public static func apply(_ corrections: [YapLearnedCorrection], to text: String) -> YapLearnedOutcome {
        var outcome = YapLearnedOutcome(text: text)
        let usable = corrections
            .filter { $0.isUsable && $0.confidence >= YapLearnedCorrection.hintConfidence }
            // Longest heard phrase first, so "fluid audio" wins over "fluid"; the more
            // confident of two corrections for the same word goes first.
            .sorted {
                if $0.heard.count != $1.heard.count { return $0.heard.count > $1.heard.count }
                if $0.confidence != $1.confidence { return $0.confidence > $1.confidence }
                return $0.updatedAt > $1.updatedAt
            }
        guard !usable.isEmpty, !text.isEmpty else { return outcome }

        var handled = Set<String>()
        for correction in usable {
            let heard = correction.heard.trimmingCharacters(in: .whitespacesAndNewlines)
            let intended = correction.intended.trimmingCharacters(in: .whitespacesAndNewlines)
            // One correction per heard word: a second one for the same word is a conflict
            // the less confident side loses.
            guard handled.insert(heard.lowercased()).inserted else { continue }
            guard let regex = wholeWordRegex(for: heard) else { continue }
            let range = NSRange(outcome.text.startIndex..., in: outcome.text)
            let matches = regex.matches(in: outcome.text, range: range)
            guard !matches.isEmpty else { continue }

            if correction.confidence >= YapLearnedCorrection.autoApplyConfidence {
                for match in matches.reversed() {
                    guard let swiftRange = Range(match.range, in: outcome.text) else { continue }
                    let surface = String(outcome.text[swiftRange])
                    outcome.text.replaceSubrange(swiftRange, with: matchCase(of: surface, in: intended))
                    outcome.appliedCount += 1
                }
            } else if outcome.hints.count < maxHints {
                outcome.hints.append(YapLearnedHint(heard: heard, intended: intended))
            }
        }
        return outcome
    }

    private static func wholeWordRegex(for phrase: String) -> NSRegularExpression? {
        let escaped = NSRegularExpression.escapedPattern(for: phrase)
        return try? NSRegularExpression(
            pattern: #"(?<![\p{L}\p{N}_])"# + escaped + #"(?![\p{L}\p{N}_])"#,
            options: [.caseInsensitive]
        )
    }

    /// "Broad" → "Prod", "broad" → "prod". An intended word with its own capitals inside it
    /// ("GitHub") is written exactly as learned.
    private static func matchCase(of surface: String, in intended: String) -> String {
        guard let first = surface.first, first.isUppercase, let head = intended.first else { return intended }
        // Already capitalized, or mixed-case on purpose.
        if head.isUppercase || intended.dropFirst().contains(where: \.isUppercase) { return intended }
        return head.uppercased() + intended.dropFirst()
    }
}
