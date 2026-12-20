import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// How a learned correction may be used, as Yap for Mac classifies it.
///
/// `spelling` and `term` are safe everywhere. `termFromWord` and `confusion` have an everyday
/// word on the heard side ("cloud" → "Claude"), so they only apply where the words around
/// them say so; anywhere else "cloud" is just the weather.
public enum YapLearnedKind: String, Codable, CaseIterable, Sendable {
    /// Same letters, different spacing or capitals ("super base" → "Supabase").
    case spelling
    /// An unusual heard word for a term ("clawd" → "Claude").
    case term
    /// An everyday heard word for a term ("cloud" → "Claude").
    case termFromWord
    /// Two everyday words that sound alike ("broad" → "prod").
    case confusion

    public var isContextual: Bool {
        self == .termFromWord || self == .confusion
    }

    /// What Settings calls it.
    public var displayLabel: String {
        switch self {
        case .spelling: return "Spelling"
        case .term: return "Term"
        case .termFromWord, .confusion: return "Contextual"
        }
    }

    /// A kind this build does not know is treated as the most careful one.
    public init?(wire: String?) {
        guard let wire, !wire.isEmpty else { return nil }
        self = YapLearnedKind(rawValue: wire) ?? .confusion
    }
}

/// A sound-alike Yap has learned for this speaker: the recognizer writes `heard`, the
/// speaker means `intended` ("broad" → "prod").
///
/// Yap for Mac learns these from the edits made after a dictation and sends the ones it
/// trusts with every sync. The iPhone keeps the same list so its dictations benefit too, and
/// can forget one, which mutes it on the Mac as well.
public struct YapLearnedCorrection: Identifiable, Codable, Equatable, Sendable {
    /// The identifier the Mac syncs this pair under. `nil` for one the Mac has not named yet.
    public var syncID: String?
    /// What the recognizer wrote.
    public var heard: String
    /// What the speaker meant.
    public var intended: String
    /// `nil` for a correction saved before kinds were synced.
    public var kind: YapLearnedKind?
    /// 0 to 1: how sure the Mac is.
    public var confidence: Double
    /// How many times the correction was seen.
    public var count: Int?
    /// Lowercased words seen just before and just after the fix, for the contextual kinds.
    public var contextBefore: [String]
    public var contextAfter: [String]
    /// Last change, for last-write-wins when syncing with the Mac.
    public var updatedAt: Date
    /// Tombstone: kept so a deletion is not undone by a later sync, and never applied.
    public var deleted: Bool
    /// Forgotten on this iPhone, and the Mac has not confirmed it yet. Only these tombstones
    /// are ever sent: a removal from an iPhone mutes the correction on the Mac for good.
    public var forgottenHere: Bool

    /// A correction without a kind is applied outright from here up, as before kinds existed.
    public static let autoApplyConfidence = 0.8
    /// A correction the Mac has classified is applied from here up. The Mac halves the
    /// confidence of one it is still gathering sightings for, so this is "active on the Mac".
    public static let trustedConfidence = 0.5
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
        deleted: Bool = false,
        kind: YapLearnedKind? = nil,
        count: Int? = nil,
        contextBefore: [String] = [],
        contextAfter: [String] = [],
        syncID: String? = nil,
        forgottenHere: Bool = false
    ) {
        self.syncID = syncID
        self.heard = heard
        self.intended = intended
        self.kind = kind
        self.confidence = min(1, max(0, confidence))
        self.count = count
        self.contextBefore = contextBefore
        self.contextAfter = contextAfter
        self.updatedAt = updatedAt
        self.deleted = deleted
        self.forgottenHere = forgottenHere
    }

    private enum CodingKeys: String, CodingKey {
        case syncID = "id"
        case heard, intended, kind, confidence, count, contextBefore, contextAfter, updatedAt, deleted, forgottenHere
    }

    /// Reads a list saved by any build, and the Mac's own wire entries: every field but the
    /// pair itself is optional, and `updatedAt` may be a date or seconds since 1970.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        syncID = (try? c.decodeIfPresent(String.self, forKey: .syncID)).flatMap { $0.isEmpty ? nil : $0 }
        heard = try c.decode(String.self, forKey: .heard)
        intended = try c.decode(String.self, forKey: .intended)
        kind = YapLearnedKind(wire: try? c.decodeIfPresent(String.self, forKey: .kind))
        let decoded = (try? c.decodeIfPresent(Double.self, forKey: .confidence)) ?? 1.0
        confidence = decoded.isFinite ? min(1, max(0, decoded)) : 0
        count = try? c.decodeIfPresent(Int.self, forKey: .count)
        contextBefore = (try? c.decodeIfPresent([String].self, forKey: .contextBefore)) ?? []
        contextAfter = (try? c.decodeIfPresent([String].self, forKey: .contextAfter)) ?? []
        if let date = try? c.decodeIfPresent(Date.self, forKey: .updatedAt) {
            updatedAt = date
        } else if let seconds = try? c.decodeIfPresent(Double.self, forKey: .updatedAt), seconds.isFinite {
            updatedAt = Date(timeIntervalSince1970: max(0, seconds))
        } else {
            updatedAt = Date(timeIntervalSince1970: 0)
        }
        deleted = (try? c.decodeIfPresent(Bool.self, forKey: .deleted)) ?? false
        forgottenHere = (try? c.decodeIfPresent(Bool.self, forKey: .forgottenHere)) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(syncID, forKey: .syncID)
        try c.encode(heard, forKey: .heard)
        try c.encode(intended, forKey: .intended)
        try c.encodeIfPresent(kind, forKey: .kind)
        try c.encode(confidence, forKey: .confidence)
        try c.encodeIfPresent(count, forKey: .count)
        if !contextBefore.isEmpty { try c.encode(contextBefore, forKey: .contextBefore) }
        if !contextAfter.isEmpty { try c.encode(contextAfter, forKey: .contextAfter) }
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(deleted, forKey: .deleted)
        if forgottenHere { try c.encode(true, forKey: .forgottenHere) }
    }

    /// Something that can be used: not deleted, and both sides filled in and different. A
    /// difference in capitals alone counts: "github" → "GitHub" is a spelling the Mac learns.
    public var isUsable: Bool {
        let h = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        let i = intended.trimmingCharacters(in: .whitespacesAndNewlines)
        return !deleted && !h.isEmpty && !i.isEmpty && h != i
    }

    /// Only applied where the surrounding words support it.
    public var isContextual: Bool {
        kind?.isContextual ?? false
    }

    /// The confidence from which this correction may replace a word without a language model.
    public var applyConfidence: Double {
        kind == nil ? Self.autoApplyConfidence : Self.trustedConfidence
    }

    /// The identifier this pair goes out under: the Mac's, or the one both devices derive.
    public var wireID: String {
        syncID ?? Self.stableSyncID(forKey: id)
    }

    /// The identifier Yap for Mac derives for a pair it was never told the name of
    /// (`PhoneSyncCorrections.stableID`), so the two devices never disagree about it.
    public static func stableSyncID(forKey key: String) -> String {
        #if canImport(CryptoKit)
        var hasher = SHA256()
        hasher.update(data: Data("yap.learned.v1".utf8))
        hasher.update(data: Data([0x1F]))
        hasher.update(data: Data(key.utf8))
        var bytes = Array(hasher.finalize().prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        )).uuidString
        #else
        return YapSyncID.uuid(from: "yap.learned.v1\u{1F}" + key).uuidString
        #endif
    }

    /// This correction, forgotten on this iPhone at `now`. The stamp is always later than
    /// the one it replaces, whatever the two clocks say, so the Mac takes the removal.
    public func forgotten(now: Date = YapSyncClock.now()) -> YapLearnedCorrection {
        var copy = self
        copy.deleted = true
        copy.forgottenHere = true
        let floor = updatedAt.timeIntervalSince1970.rounded(.down) + 1
        copy.updatedAt = Date(timeIntervalSince1970: max(now.timeIntervalSince1970.rounded(.down), floor))
        return copy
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
    /// How many words either side of a heard word are searched for a context word, and how
    /// many context words are looked at, as on the Mac (`EditDiff.contextReach`).
    public static let contextReach = 4
    public static let contextWordsPerSide = 2

    /// Applies the corrections that are safe to apply to `text` as whole words, and collects
    /// the rest that actually occur in it as hints.
    ///
    /// - `spelling` and `term` replace the heard word everywhere once the Mac trusts them.
    /// - `termFromWord` and `confusion` replace it only where a word seen around the fix
    ///   before is nearby, so "cloud" in a sentence about the weather stays "cloud".
    ///   Elsewhere a `confusion` is left alone and offered to the rewrite as a hint, with
    ///   those words. A `termFromWord` is not even hinted, as on the Mac: a nudge to turn
    ///   an everyday word into a name is how "cloud" becomes "Claude" in the wrong sentence.
    /// - A correction without a kind (saved before kinds were synced) goes by confidence alone.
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

            let trusted = correction.confidence >= correction.applyConfidence
            var leftAlone = false
            if trusted {
                // Decide every occurrence against the text as it is now, then replace from the
                // end so the earlier ranges stay valid.
                let words = correction.isContextual ? scan(outcome.text) : []
                let ranges = matches.compactMap { Range($0.range, in: outcome.text) }
                let supported = ranges.map { range in
                    !correction.isContextual || contextSupports(correction, at: range, words: words)
                }
                for (range, isSupported) in zip(ranges, supported).reversed() {
                    guard isSupported else {
                        leftAlone = true
                        continue
                    }
                    let surface = String(outcome.text[range])
                    let replacement = matchCase(of: surface, in: intended)
                    // Already written the way it was meant ("GitHub" for "github" → "GitHub").
                    guard replacement != surface else { continue }
                    outcome.text.replaceSubrange(range, with: replacement)
                    outcome.appliedCount += 1
                }
            } else {
                leftAlone = true
            }
            if leftAlone, correction.kind != .termFromWord, outcome.hints.count < maxHints {
                outcome.hints.append(YapLearnedHint(
                    heard: heard,
                    intended: intended,
                    context: correction.isContextual ? hintContext(for: correction) : []
                ))
            }
        }
        return outcome
    }

    /// The hints `apply` would give for `text`, without changing it: what is still open for
    /// the rewrite to weigh once the confident corrections are already in.
    public static func hints(_ corrections: [YapLearnedCorrection], in text: String) -> [YapLearnedHint] {
        apply(corrections, to: text).hints
    }

    // MARK: - Context

    private struct Word {
        var key: String
        var range: Range<String.Index>
    }

    /// The words of `text`, lowercased, with where they are.
    private static func scan(_ text: String) -> [Word] {
        var words: [Word] = []
        var start: String.Index?
        var index = text.startIndex
        func close(at end: String.Index) {
            guard let begin = start else { return }
            let key = text[begin..<end].lowercased().replacingOccurrences(of: "’", with: "'")
            words.append(Word(key: key.trimmingCharacters(in: CharacterSet(charactersIn: "'")), range: begin..<end))
            start = nil
        }
        while index < text.endIndex {
            let character = text[index]
            if character.isLetter || character.isNumber || character == "'" || character == "’" {
                if start == nil { start = index }
            } else {
                close(at: index)
            }
            index = text.index(after: index)
        }
        close(at: text.endIndex)
        return words.filter { !$0.key.isEmpty }
    }

    /// Whether a word seen around this fix before is near the heard word at `range`: one of
    /// the two nearest content words on either side, within four words. A heard word that is
    /// itself a stop-word ("or" → "org") needs both of its direct neighbours to match.
    private static func contextSupports(
        _ correction: YapLearnedCorrection,
        at range: Range<String.Index>,
        words: [Word]
    ) -> Bool {
        let before = Set(correction.contextBefore.map { $0.lowercased() })
        let after = Set(correction.contextAfter.map { $0.lowercased() })
        guard !before.isEmpty || !after.isEmpty else { return false }
        guard let first = words.firstIndex(where: { $0.range.lowerBound >= range.lowerBound }) else { return false }
        var last = first
        while last + 1 < words.count, words[last + 1].range.upperBound <= range.upperBound { last += 1 }
        guard words[first].range.lowerBound < range.upperBound else { return false }

        let heardKey = correction.heard.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if stopWords.contains(heardKey) {
            guard first > 0, last + 1 < words.count else { return false }
            return before.contains(words[first - 1].key) && after.contains(words[last + 1].key)
        }

        for step in [-1, 1] {
            var position = step < 0 ? first - 1 : last + 1
            var walked = 0
            var found = 0
            while position >= 0, position < words.count, walked < contextReach, found < contextWordsPerSide {
                let key = words[position].key
                if isContextWord(key) {
                    if (step < 0 ? before : after).contains(key) { return true }
                    found += 1
                }
                position += step
                walked += 1
            }
        }
        return false
    }

    /// The words a contextual correction was seen near, for the rewrite's prompt.
    private static func hintContext(for correction: YapLearnedCorrection) -> [String] {
        var words: [String] = []
        for word in correction.contextBefore + correction.contextAfter {
            let clean = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !clean.isEmpty, !clean.contains(" "), !clean.contains("”"), !clean.contains("\""),
                  clean.count <= 32, !words.contains(clean) else { continue }
            words.append(clean)
            if words.count == 4 { break }
        }
        return words
    }

    static func isContextWord(_ key: String) -> Bool {
        key.count >= 2 && !stopWords.contains(key) && !key.allSatisfy(\.isNumber)
    }

    /// The Mac's list (`EditDiff.stopWords`): words too common to say anything about context.
    static let stopWords: Set<String> = [
        "a", "an", "the", "to", "of", "in", "is", "it", "on", "or", "and", "for", "be", "do", "go", "so",
        "no", "my", "we", "he", "me", "at", "by", "as", "if", "up", "us", "you", "are", "was", "not", "but",
        "can", "had", "has", "her", "him", "his", "how", "its", "our", "out", "she", "too", "use", "who",
        "all", "any", "one", "two", "this", "that", "with", "from", "they", "have", "been", "will", "just",
        "like", "what", "when", "your", "were", "then", "than", "into", "also", "more", "some", "them",
        "here", "there", "where", "which", "would", "could", "should", "about", "their", "these", "those",
        "i", "am", "i'm", "it's", "let's", "please",
    ]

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

    // MARK: - Sync

    /// What goes to the Mac in `POST /v1/sync`.
    ///
    /// The Mac is where corrections are learned, so what it sent is not sent back. Only two
    /// things travel: a correction that exists on this iPhone alone, and a removal the user
    /// asked for here. A tombstone that came from the Mac is never echoed, because a removal
    /// from an iPhone mutes the correction on the Mac for good.
    public static func outbound(_ corrections: [YapLearnedCorrection]) -> [YapSyncLearnedCorrection] {
        corrections.compactMap { correction in
            if correction.deleted {
                return correction.forgottenHere ? YapSyncLearnedCorrection(correction) : nil
            }
            return correction.syncID == nil && correction.isUsable ? YapSyncLearnedCorrection(correction) : nil
        }
    }

    /// Folds the Mac's list into the local one: last write wins by `updatedAt`, a removal
    /// from the Mac leaves a tombstone so the entry cannot come back, and a removal made here
    /// stays until the Mac has taken it. Applying the same response twice changes nothing.
    public static func merge(
        local: [YapLearnedCorrection],
        remote: [YapSyncLearnedCorrection]
    ) -> [YapLearnedCorrection] {
        var result = local
        var byWireID: [String: Int] = [:]
        var byPair: [String: Int] = [:]
        for (index, entry) in result.enumerated() {
            if let id = entry.syncID { byWireID[id.lowercased()] = index }
            byPair[entry.id] = index
        }

        // The same identifier twice in one response: the newer one counts.
        var newest: [String: YapSyncLearnedCorrection] = [:]
        var order: [String] = []
        for entry in remote where entry.updatedAt.isFinite && entry.updatedAt >= 0 {
            let heard = entry.heard.trimmingCharacters(in: .whitespacesAndNewlines)
            let intended = entry.intended.trimmingCharacters(in: .whitespacesAndNewlines)
            let named = !heard.isEmpty && !intended.isEmpty
            guard !entry.id.isEmpty || named else { continue }
            let key = entry.id.isEmpty
                ? "pair:" + YapLearnedCorrection.makeID(heard: heard, intended: intended)
                : entry.id.lowercased()
            if let seen = newest[key] {
                if entry.updatedAt > seen.updatedAt { newest[key] = entry }
            } else {
                newest[key] = entry
                order.append(key)
            }
        }

        for key in order {
            guard let wire = newest[key] else { continue }
            let heard = wire.heard.trimmingCharacters(in: .whitespacesAndNewlines)
            let intended = wire.intended.trimmingCharacters(in: .whitespacesAndNewlines)
            let named = !heard.isEmpty && !intended.isEmpty
            let pairKey = named ? YapLearnedCorrection.makeID(heard: heard, intended: intended) : nil
            let index = (wire.id.isEmpty ? nil : byWireID[wire.id.lowercased()]) ?? pairKey.flatMap { byPair[$0] }
            let syncID = wire.id.isEmpty ? nil : wire.id
            let stamp = Date(timeIntervalSince1970: wire.updatedAt.rounded(.down))

            if wire.deleted {
                if let index {
                    if result[index].deleted {
                        // The Mac has it as removed too: nothing left to tell it.
                        result[index].forgottenHere = false
                        result[index].updatedAt = max(result[index].updatedAt, stamp)
                        if result[index].syncID == nil { result[index].syncID = syncID }
                    } else if stamp >= YapSyncClock.stamp(result[index].updatedAt) {
                        result[index].deleted = true
                        result[index].forgottenHere = false
                        result[index].updatedAt = stamp
                        if let syncID { result[index].syncID = syncID }
                    }
                } else if named {
                    let tombstone = YapLearnedCorrection(
                        heard: heard, intended: intended, confidence: 0, updatedAt: stamp, deleted: true, syncID: syncID
                    )
                    result.append(tombstone)
                    if let syncID { byWireID[syncID.lowercased()] = result.count - 1 }
                    byPair[tombstone.id] = result.count - 1
                }
                continue
            }

            guard named, heard != intended else { continue }
            let incoming = YapLearnedCorrection(
                heard: heard,
                intended: intended,
                confidence: wire.confidence ?? 1.0,
                updatedAt: stamp,
                deleted: false,
                kind: YapLearnedKind(wire: wire.kind),
                count: wire.count,
                contextBefore: contextWords(wire.contextBefore),
                contextAfter: contextWords(wire.contextAfter),
                syncID: syncID
            )
            if let index {
                let current = result[index]
                // A removal made here, or one the Mac sent, only gives way to a later change.
                if current.deleted, stamp <= YapSyncClock.stamp(current.updatedAt) { continue }
                // The Mac's confidence, count and context move without a new stamp, so an
                // entry of the same age is still taken.
                guard stamp >= YapSyncClock.stamp(current.updatedAt) else { continue }
                var next = incoming
                if next.syncID == nil { next.syncID = current.syncID }
                result[index] = next
                if current.id != next.id {
                    byPair[current.id] = nil
                    byPair[next.id] = index
                }
                if let id = next.syncID { byWireID[id.lowercased()] = index }
            } else {
                result.append(incoming)
                if let syncID { byWireID[syncID.lowercased()] = result.count - 1 }
                byPair[incoming.id] = result.count - 1
            }
        }
        return result
    }

    /// Context words fit to keep: lowercased single words, no repeats, at most eight a side.
    private static func contextWords(_ raw: [String]?) -> [String] {
        var kept: [String] = []
        for word in (raw ?? []).prefix(64) {
            let clean = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !clean.isEmpty, clean.count <= 32, !clean.contains(" "), !kept.contains(clean) else { continue }
            kept.append(clean)
            if kept.count == 8 { break }
        }
        return kept
    }
}
