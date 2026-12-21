import Foundation

/// How a learned correction may be used. Class A kinds are safe to apply everywhere; Class B kinds
/// involve an everyday word and are only ever applied when the surrounding context supports them.
enum LearnedKind: String, Codable, Sendable, CaseIterable {
    /// Same letters, different spacing/casing ("super base" → "Supabase", "github" → "GitHub").
    case spelling
    /// An unusual heard word for a term ("Ania" → "Anya", "clawd" → "Claude").
    case term
    /// An everyday heard word for a term ("cloud" → "Claude"). Never a global replacement or a
    /// FluidAudio alias: FluidAudio treats exact aliases as close spellings with a large boost, which
    /// would hijack every "cloud".
    case termFromWord
    /// Two everyday words that sound alike ("broad" → "prod", "except" → "accept").
    case confusion

    var isClassA: Bool { self == .spelling || self == .term }
    var isContextual: Bool { !isClassA }
}

enum LearnedStatus: String, Codable, Sendable {
    /// Seen, but not yet trusted enough to apply.
    case pending
    case active
    /// Forgotten by the user: a tombstone, so it is never learned again automatically.
    case muted
}

struct LearnedEntry: Codable, Equatable, Identifiable, Sendable {
    struct Context: Codable, Equatable, Sendable {
        /// Up to two lowercased content words before / after the fix, nearest first.
        var left: [String]
        var right: [String]
        var bundleID: String?
        var date: Date
    }

    /// `"\(heardKey)→\(intended)"`.
    let id: String
    var heard: String
    var intended: String
    var kind: LearnedKind
    var status: LearnedStatus
    var count: Int
    /// Times a Class B `heard` word was pasted and left untouched (negative evidence).
    var kept: Int
    /// Times the user edited an applied `intended` back to `heard`.
    var reverts: Int
    /// Times Yap applied this rule to a dictation.
    var applied: Int
    /// Ring buffer of the most recent sightings' surroundings (≤ 8).
    var contexts: [Context]
    var firstSeen: Date
    var lastSeen: Date
    /// Promoted by hand ("Always"), so it does not wait for more sightings.
    var userPromoted: Bool

    static let maxContexts = 8

    static func makeID(heard: String, intended: String) -> String {
        "\(heard.lowercased())→\(intended)"
    }

    init(
        heard: String, intended: String, kind: LearnedKind, status: LearnedStatus = .pending, count: Int = 0,
        kept: Int = 0, reverts: Int = 0, applied: Int = 0, contexts: [Context] = [],
        firstSeen: Date = Date(), lastSeen: Date = Date(), userPromoted: Bool = false
    ) {
        self.id = Self.makeID(heard: heard, intended: intended)
        self.heard = heard
        self.intended = intended
        self.kind = kind
        self.status = status
        self.count = count
        self.kept = kept
        self.reverts = reverts
        self.applied = applied
        self.contexts = contexts
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.userPromoted = userPromoted
    }

    private enum CodingKeys: String, CodingKey {
        case id, heard, intended, kind, status, count, kept, reverts, applied, contexts, firstSeen, lastSeen,
            userPromoted
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        heard = try c.decode(String.self, forKey: .heard)
        intended = try c.decode(String.self, forKey: .intended)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? Self.makeID(heard: heard, intended: intended)
        kind = try c.decode(LearnedKind.self, forKey: .kind)
        status = try c.decodeIfPresent(LearnedStatus.self, forKey: .status) ?? .pending
        count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 1
        kept = try c.decodeIfPresent(Int.self, forKey: .kept) ?? 0
        reverts = try c.decodeIfPresent(Int.self, forKey: .reverts) ?? 0
        applied = try c.decodeIfPresent(Int.self, forKey: .applied) ?? 0
        contexts = try c.decodeIfPresent([Context].self, forKey: .contexts) ?? []
        firstSeen = try c.decodeIfPresent(Date.self, forKey: .firstSeen) ?? Date()
        lastSeen = try c.decodeIfPresent(Date.self, forKey: .lastSeen) ?? firstSeen
        userPromoted = try c.decodeIfPresent(Bool.self, forKey: .userPromoted) ?? false
    }

    /// Distinct context words seen around this correction, for the Settings tooltip and scoring.
    var contextWords: [String] {
        var seen = Set<String>()
        var words: [String] = []
        for context in contexts.reversed() {
            for word in context.left + context.right where seen.insert(word).inserted {
                words.append(word)
            }
        }
        return words
    }

    /// Sightings still needed before this entry applies on its own (0 when active or eligible).
    var sightingsNeeded: Int {
        switch kind {
        case .spelling, .term, .termFromWord: return 1
        case .confusion: return 2
        }
    }

    // MARK: - Global rules must not be keyed on ordinary words

    /// Short everyday words that turn up in most dictations. `Vocabulary.isEveryday` knows them too, but
    /// it reads the system word list, and a rule learned or loaded while that list was unavailable must
    /// still never rewrite these everywhere.
    static let commonHeardWords: Set<String> = [
        "file", "files", "time", "times", "know", "line", "lines", "code", "name", "names", "text", "call",
        "send", "work", "works", "list", "view", "mode", "data", "test", "tests", "play", "stop", "open", "save",
        "show", "make", "take", "need", "want", "look", "find", "give", "tell", "keep", "help", "move", "turn",
        "start", "close", "check", "change", "write", "read", "run", "set", "get", "got", "put", "add", "new",
        "old", "good", "bad", "big", "back", "next", "last", "first", "same", "more", "less", "page", "part",
        "place", "point", "thing", "things", "way", "day", "week", "year", "note", "notes", "word", "words",
        "type", "kind", "side", "case", "form", "plan", "key", "main", "long", "short", "right", "left", "true",
        "false", "yes", "okay", "done", "said", "say", "see", "think", "feel", "try", "use", "used", "user",
        "build", "push", "pull", "fix", "bug", "app", "site", "link", "post", "mail", "chat", "team", "task",
    ]

    static func isOrdinaryWord(_ word: String) -> Bool {
        let key = EditDiff.matchKey(word)
        return EditDiff.stopWords.contains(key) || commonHeardWords.contains(key) || Vocabulary.isEveryday(key)
    }

    /// True for a Class A entry that would rewrite ordinary English everywhere it is said: `file → fal`
    /// turning "What is the file name?" into "What is the fal name?". Such an entry reaches the store
    /// when it was classified by an older build, or on a device or at a moment without the word list.
    ///
    /// Respacing or recasing the same letters ("super base" → "Supabase", "git hub" → "GitHub") changes
    /// no word and stays global, unless the heard words are nothing but sentence glue: "to do" → "TODO"
    /// would rewrite "I need to do this". Anything the user pinned with "Always" stays global too.
    var hijacksOrdinaryWords: Bool {
        guard kind.isClassA, !userPromoted else { return false }
        let heardWords = EditDiff.tokens(in: heard).map(\.text)
        guard !heardWords.isEmpty, heardWords.allSatisfy(Self.isOrdinaryWord) else { return false }
        if Vocabulary.isFunctionWordRun(heardWords) { return true }
        guard EditDiff.normalizedBytes(heard) != EditDiff.normalizedBytes(intended) else { return false }
        let intendedWords = EditDiff.tokens(in: intended).map(\.text)
        return EditDiff.classify(removed: heardWords, inserted: intendedWords) != .spelling
    }

    /// The kind this entry may be used as: its own, unless that would make ordinary words a global
    /// replacement, in which case the contextual kind that only applies where the context supports it.
    var safeKind: LearnedKind {
        guard hijacksOrdinaryWords else { return kind }
        let heardWords = EditDiff.tokens(in: heard).map(\.text)
        let intendedWords = EditDiff.tokens(in: intended).map(\.text)
        if let classified = EditDiff.classify(removed: heardWords, inserted: intendedWords), classified.isContextual {
            return classified
        }
        // As `EditDiff.classify` reads it: a term's own casing ("TODO", "GitHub") makes it a term.
        return intendedWords.allSatisfy(EditDiff.isEverydayIntended) ? .confusion : .termFromWord
    }
}

/// Persisted edit-learning state (`learned.json`, schema v2). Learned entries live only here and are never
/// written into `config.vocabulary` or `config.replacements`.
struct LearnedStore: Codable, Equatable {
    static let currentVersion = 2
    static let maxEntries = 500
    static let pendingLifetime: TimeInterval = 60 * 24 * 60 * 60

    var version = LearnedStore.currentVersion
    var entries: [LearnedEntry] = []

    static let fileURL = Paths.support.appendingPathComponent("learned.json")

    init(entries: [LearnedEntry] = []) {
        self.entries = entries
    }

    private enum CodingKeys: String, CodingKey { case version, entries, sightings }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let entries = try c.decodeIfPresent([LearnedEntry].self, forKey: .entries) {
            self.entries = entries
        } else if let sightings = try c.decodeIfPresent([String: Int].self, forKey: .sightings) {
            self = Self.migrate(v1: sightings)
        }
        version = Self.currentVersion
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentVersion, forKey: .version)
        try c.encode(entries, forKey: .entries)
    }

    /// v1 kept only `"<wrong lowercased>→<right>": count`. Each pair is re-classified under the v2 rules; pairs
    /// v2 would reject (meaning changes, stop-words) are dropped.
    static func migrate(v1 sightings: [String: Int], now: Date = Date()) -> LearnedStore {
        var store = LearnedStore()
        for (key, count) in sightings.sorted(by: { $0.key < $1.key }) {
            let parts = key.components(separatedBy: "→")
            guard parts.count == 2, count > 0 else { continue }
            let heard = parts[0], intended = parts[1]
            let removed = heard.split(separator: " ").map(String.init)
            let inserted = intended.split(separator: " ").map(String.init)
            guard (1...3).contains(removed.count), (1...3).contains(inserted.count),
                let kind = EditDiff.classify(removed: removed, inserted: inserted)
            else { continue }
            var entry = LearnedEntry(
                heard: heard, intended: intended, kind: kind, count: count, firstSeen: now, lastSeen: now)
            entry.status = store.isEligible(entry, userVocabulary: []) ? .active : .pending
            store.entries.append(entry)
        }
        return store
    }

    static func load(from url: URL = fileURL) -> LearnedStore {
        guard let data = try? Data(contentsOf: url),
            var decoded = try? JSONDecoder.learned.decode(LearnedStore.self, from: data)
        else { return LearnedStore() }
        // Heal global rules keyed on ordinary words before anything is built from them, so Settings and a
        // paired iPhone see the kind this Mac now applies. Loading never writes: the repair reaches the
        // file with the app's next save, and is made again on every load until then.
        let healed = decoded.demoteRulesThatHijackOrdinaryWords()
        if healed > 0 {
            Log.info("learned: \(healed) global rule(s) that replaced an everyday word now apply in context only")
        }
        // Re-evaluate pending entries so rules made eligible by an upgrade (e.g. 1-sighting
        // `.termFromWord` entries like `yes → Yash`) activate immediately on launch.
        for i in decoded.entries.indices where decoded.entries[i].status == .pending {
            if decoded.isEligible(decoded.entries[i], userVocabulary: []) {
                decoded.entries[i].status = .active
            }
        }
        return decoded
    }

    /// Turns every auto-learned Class A entry that would rewrite ordinary words everywhere into its
    /// contextual kind (see `LearnedEntry.hijacksOrdinaryWords`), and re-checks whether it is still
    /// trusted under that kind. Pinned ("Always") and forgotten entries are left alone. Returns how many changed.
    @discardableResult
    mutating func demoteRulesThatHijackOrdinaryWords() -> Int {
        var changed = 0
        for index in entries.indices where entries[index].status != .muted && entries[index].hijacksOrdinaryWords {
            entries[index].kind = entries[index].safeKind
            if entries[index].status == .active, !isEligible(entries[index], userVocabulary: []) {
                entries[index].status = .pending
            }
            changed += 1
        }
        return changed
    }

    func encoded() -> Data? {
        guard var data = try? JSONEncoder.learned.encode(self) else { return nil }
        data.append(0x0A)
        return data
    }

    /// Atomic, owner-only (0600) write: the file is created with its final permissions and renamed into place.
    func save(to url: URL = fileURL) {
        guard let data = encoded() else { return }
        Self.write(data, to: url)
    }

    static func write(_ data: Data, to url: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        if rename(temp.path, url.path) != 0 {
            try? fm.removeItem(at: temp)
        }
    }

    // MARK: - Queries

    func entry(id: String) -> LearnedEntry? {
        entries.first { $0.id == id }
    }

    /// Entries worth showing: everything not forgotten, newest first, active before pending.
    var visibleEntries: [LearnedEntry] {
        entries.filter { $0.status != .muted }.sorted { a, b in
            if (a.status == .active) != (b.status == .active) { return a.status == .active }
            return a.lastSeen > b.lastSeen
        }
    }

    var activeCount: Int { entries.filter { $0.status == .active }.count }

    // MARK: - Learning

    struct RecordResult: Equatable {
        var entry: LearnedEntry
        /// True when this sighting turned the entry `.active`.
        var promoted: Bool
    }

    /// Records one correction. Returns nil for forgotten (muted) pairs, which are never re-learned.
    @discardableResult
    mutating func record(
        _ correction: LearnedCorrection, bundleID: String? = nil, userVocabulary: Set<String> = [], now: Date = Date()
    ) -> RecordResult? {
        let id = LearnedEntry.makeID(heard: correction.wrong, intended: correction.right)
        let context = LearnedEntry.Context(
            left: Array(correction.before.prefix(2)), right: Array(correction.after.prefix(2)), bundleID: bundleID,
            date: now)
        if let index = entries.firstIndex(where: { $0.id == id }) {
            guard entries[index].status != .muted else { return nil }
            var entry = entries[index]
            let previousContexts = entry.contexts
            entry.kind = entry.safeKind
            entry.count += 1
            entry.lastSeen = now
            entry.contexts.append(context)
            if entry.contexts.count > LearnedEntry.maxContexts {
                entry.contexts.removeFirst(entry.contexts.count - LearnedEntry.maxContexts)
            }
            let wasActive = entry.status == .active
            let eligible = isEligible(entry, userVocabulary: userVocabulary, newContext: context, previous: previousContexts)
            entry.status = eligible ? .active : .pending
            entries[index] = entry
            return RecordResult(entry: entry, promoted: eligible && !wasActive)
        }
        var entry = LearnedEntry(
            heard: correction.wrong, intended: correction.right, kind: correction.kind, count: 1,
            contexts: [context], firstSeen: now, lastSeen: now)
        // Whatever the correction was classified as, ordinary heard words never become a global rule.
        entry.kind = entry.safeKind
        let eligible = isEligible(entry, userVocabulary: userVocabulary, newContext: context, previous: [])
        entry.status = eligible ? .active : .pending
        entries.append(entry)
        enforceCap()
        return RecordResult(entry: entry, promoted: eligible)
    }

    /// Promotion rules. Class A and `.termFromWord` (unusual name/term, still context-gated): one sighting.
    /// `.confusion` (everyday → everyday): two sightings sharing a context word, or three. Any kind is held
    /// back when reverts reach 2 or exceed a third of sightings (so a single-sighting rule demotes on one revert).
    func isEligible(
        _ entry: LearnedEntry, userVocabulary: Set<String>, newContext: LearnedEntry.Context? = nil,
        previous: [LearnedEntry.Context]? = nil
    ) -> Bool {
        if entry.reverts >= 2 || Double(entry.reverts) > Double(entry.count) / 3 { return false }
        if entry.userPromoted { return true }
        switch entry.kind {
        case .spelling, .term, .termFromWord:
            return entry.count >= 1
        case .confusion:
            if entry.count >= 3 { return true }
            guard entry.count >= 2 else { return false }
            let earlier = previous ?? Array(entry.contexts.dropLast())
            let latest = newContext ?? entry.contexts.last
            guard let latest else { return false }
            let latestWords = Set(latest.left + latest.right)
            return earlier.contains { !latestWords.isDisjoint(with: $0.left + $0.right) }
        }
    }

    /// A Class B `heard` word pasted and left alone.
    mutating func recordKeep(id: String, now: Date = Date()) {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].kind.isContextual else { return }
        entries[index].kept += 1
    }

    /// The user edited an applied `intended` back to `heard`. Returns true when this demoted the entry.
    @discardableResult
    mutating func recordRevert(id: String, userVocabulary: Set<String> = []) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return false }
        entries[index].reverts += 1
        guard entries[index].status == .active else { return false }
        if !isEligible(entries[index], userVocabulary: userVocabulary) {
            entries[index].status = .pending
            return true
        }
        return false
    }

    mutating func recordApplied(ids: [String]) {
        guard !ids.isEmpty else { return }
        for id in ids {
            if let index = entries.firstIndex(where: { $0.id == id }) { entries[index].applied += 1 }
        }
    }

    enum EditError: LocalizedError {
        case missing, empty, identical, unsupported, duplicate

        var errorDescription: String? {
            switch self {
            case .missing: return "This correction is no longer available. Close the editor and try again."
            case .empty: return "Fill in both fields."
            case .identical: return "Enter a different spelling or phrase for Yap to type."
            case .unsupported: return "Use words separated by spaces for what Yap heard. For longer text, use Replacements."
            case .duplicate: return "Another correction already matches those words. Edit that correction instead."
            }
        }
    }

    /// Keep observations and promotion state attached to the edited pair. Rebuild the ID,
    /// which is also the key used by the learner and the acoustic vocabulary.
    mutating func edit(id: String, heard: String, intended: String) throws {
        guard let index = entries.firstIndex(where: { $0.id == id && $0.status != .muted }) else {
            throw EditError.missing
        }
        let old = entries[index]
        let heard = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        let intended = intended.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !heard.isEmpty, !intended.isEmpty else { throw EditError.empty }
        guard heard != intended else { throw EditError.identical }
        guard heard != old.heard || intended != old.intended else { return }
        guard heard.count <= 128, intended.count <= 128,
              !heard.contains("→"), !intended.contains("→"),
              !heard.contains(where: \.isNewline), !intended.contains(where: \.isNewline)
        else { throw EditError.unsupported }
        let tokens = EditDiff.tokens(in: heard)
        let keys = tokens.map(\.key)
        if heard != old.heard {
            // Restrict input to what the whole-word matcher can actually consume.
            guard !keys.isEmpty, tokens.map(\.text).joined(separator: " ") == heard,
                  !heard.contains(where: { ".+#-".contains($0) }),
                  tokens.dropLast().allSatisfy({ $0.key == $0.text.lowercased() })
            else { throw EditError.unsupported }
        }
        let newID = LearnedEntry.makeID(heard: heard, intended: intended)
        let changedSource = keys != EditDiff.tokens(in: old.heard).map(\.key)
        guard !entries.contains(where: { other in
            guard other.id != id, other.status != .muted else { return false }
            return other.id == newID || ((changedSource || other.intended == intended) &&
                EditDiff.tokens(in: other.heard).map(\.key) == keys)
        }) else { throw EditError.duplicate }

        var kind = old.kind
        if changedSource {
            let classified = EditDiff.classify(removed: tokens.map(\.text), inserted: EditDiff.tokens(in: intended).map(\.text))
            if !old.kind.isContextual || classified?.isContextual == true {
                kind = classified ?? .confusion
            }
        }
        entries[index] = LearnedEntry(
            heard: heard, intended: intended, kind: kind, status: old.status, count: old.count,
            kept: old.kept, reverts: old.reverts, applied: old.applied, contexts: old.contexts,
            firstSeen: old.firstSeen, lastSeen: old.lastSeen, userPromoted: old.userPromoted)
        // Explicitly editing back to a previously forgotten pair supersedes its tombstone.
        entries.removeAll { $0.id == newID && $0.status == .muted }
    }

    /// "Always": trust this entry now and clear any prior negative evidence.
    mutating func promote(id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].userPromoted = true
        entries[index].reverts = 0
        entries[index].kept = 0
        entries[index].status = .active
    }

    /// Forget: keep a muted tombstone so the same fix is never learned again automatically.
    mutating func forget(id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].status = .muted
        entries[index].contexts = []
        entries[index].userPromoted = false
    }

    mutating func forgetAll() {
        for index in entries.indices {
            entries[index].status = .muted
            entries[index].contexts = []
            entries[index].userPromoted = false
        }
    }

    /// Drops pending entries not seen for 60 days, then enforces the 500-entry cap.
    mutating func prune(now: Date = Date()) {
        entries.removeAll { $0.status == .pending && now.timeIntervalSince($0.lastSeen) > Self.pendingLifetime }
        enforceCap()
    }

    /// Over the cap, drop the oldest pending entries first, then the oldest tombstones, then the oldest active.
    private mutating func enforceCap() {
        guard entries.count > Self.maxEntries else { return }
        var overflow = entries.count - Self.maxEntries
        for status in [LearnedStatus.pending, .muted, .active] where overflow > 0 {
            let victims = entries.enumerated()
                .filter { $0.element.status == status }
                .sorted { $0.element.lastSeen < $1.element.lastSeen }
                .prefix(overflow)
                .map(\.offset)
            let doomed = Set(victims)
            entries = entries.enumerated().filter { !doomed.contains($0.offset) }.map(\.element)
            overflow -= doomed.count
        }
    }
}

extension JSONEncoder {
    static var learned: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

extension JSONDecoder {
    static var learned: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// Writes `learned.json` off the main thread, coalescing bursts of changes into one write.
final class LearnedPersistence: @unchecked Sendable {
    private let queue = DispatchQueue(label: "yap.learned.save", qos: .utility)
    private let url: URL
    private let delay: TimeInterval
    private let lock = NSLock()
    private var pendingStore: LearnedStore?
    private var generation = 0

    init(url: URL = LearnedStore.fileURL, delay: TimeInterval = 0.5) {
        self.url = url
        self.delay = delay
    }

    func schedule(_ store: LearnedStore) {
        lock.lock()
        pendingStore = store
        generation += 1
        let scheduled = generation
        lock.unlock()
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.writePending(ifGeneration: scheduled)
        }
    }

    /// Writes any scheduled snapshot now (tests and shutdown).
    func flush() {
        queue.sync { writePending(ifGeneration: nil) }
    }

    private func writePending(ifGeneration expected: Int?) {
        lock.lock()
        if let expected, expected != generation {
            lock.unlock()
            return
        }
        let store = pendingStore
        pendingStore = nil
        lock.unlock()
        guard let store, let data = store.encoded() else { return }
        LearnedStore.write(data, to: url)
    }
}

// MARK: - Rules

/// Something the local polish model may weigh: this speaker often says `heard` when they mean `intended`.
struct LearnedHint: Equatable, Sendable {
    let heard: String
    let intended: String
}

/// What learned rules did to one dictation.
struct LearnedOutcome: Equatable, Sendable {
    var text: String
    var applied: [AppliedLearnedRule] = []
    /// Class B `heard` words Yap left in the text, for negative evidence when the user keeps them.
    var observed: [ObservedLearnedWord] = []
    /// Inconclusive Class B candidates for the local polish model.
    var hints: [LearnedHint] = []

    var appliedRuleIDs: [String] { applied.map(\.id) }
}

/// An immutable, pre-indexed snapshot of active learned entries, applied to every dictation in `Dictation.text`.
/// Built on the main thread when `learned.json` changes; applying it costs well under 0.1 ms.
struct LearnedRules: Sendable {
    struct Rule: Sendable {
        let id: String
        /// Lowercased heard words (possessive-free).
        let heardWords: [String]
        let heard: String
        let intended: String
        let kind: LearnedKind
        let before: Set<String>
        let after: Set<String>
        let bundleIDs: Set<String>
        let count: Int
        let kept: Int
        let heardIsStopWord: Bool
        let isActive: Bool
        let intendedKey: String
    }

    /// Rules by their first heard word: active Class A and B rules, plus pending Class B entries (watch only).
    private let byFirstWord: [String: [Rule]]
    let isEmpty: Bool
    /// Class A terms the decoder and `snap` should always listen for.
    let alwaysTerms: [String]
    /// CTC vocabulary for learned terms: Class A with `heard` as an alias, Class B canonical only.
    let vocabSpecs: [VocabTermSpec]
    /// Active Class B heard words → intended terms, so the transcript can trigger the acoustic check.
    let classBTriggers: [String: [String]]
    /// Class A heard (lowercased) → intended, for exact alias acceptance.
    let exactAliases: [String: String]

    static let empty = LearnedRules(entries: [])

    /// Context scores at or above this apply a Class B rule.
    static let applyThreshold = 1.0

    init(entries: [LearnedEntry]) {
        var index: [String: [Rule]] = [:]
        var always: [String] = []
        var specs: [VocabTermSpec] = []
        var triggers: [String: [String]] = [:]
        var aliases: [String: String] = [:]
        for var entry in entries where entry.status != .muted {
            let heardWords = EditDiff.tokens(in: entry.heard).map(\.key)
            guard let first = heardWords.first, !entry.intended.isEmpty else { continue }
            // The last line of defence for entries that did not come through `LearnedStore.load` or
            // `record` (a paired iPhone, an edit): ordinary heard words are never applied everywhere.
            entry.kind = entry.safeKind
            let isActive = entry.status == .active
            // Pending Class A entries do nothing yet; pending Class B entries are watched for keeps.
            if !isActive && entry.kind.isClassA { continue }
            var before = Set<String>(), after = Set<String>(), bundles = Set<String>()
            for context in entry.contexts {
                before.formUnion(context.left)
                after.formUnion(context.right)
                if let bundle = context.bundleID { bundles.insert(bundle) }
            }
            let rule = Rule(
                id: entry.id, heardWords: heardWords, heard: entry.heard, intended: entry.intended, kind: entry.kind,
                before: before, after: after, bundleIDs: bundles, count: entry.count,
                kept: entry.kept, heardIsStopWord: heardWords.count == 1 && EditDiff.stopWords.contains(first),
                isActive: isActive, intendedKey: entry.intended.lowercased())
            index[first, default: []].append(rule)
            if !isActive {
                // Even at 1/2 sightings, a new unusual term ("yash" from "yes → yash", "Claude" from
                // "cloud → Claude") is safe to add canonically (no alias!) so non-everyday mishearings
                // like "yesh" → "yash" start snapping immediately without ever hijacking everyday "yes".
                if entry.kind == .termFromWord {
                    if !always.contains(entry.intended) { always.append(entry.intended) }
                    specs.append(VocabTermSpec(text: entry.intended, aliases: [], minSimilarity: 0.5))
                }
                continue
            }
            if entry.kind.isClassA {
                if !always.contains(entry.intended) { always.append(entry.intended) }
                specs.append(VocabTermSpec(text: entry.intended, aliases: [entry.heard]))
                aliases[entry.heard.lowercased()] = entry.intended
            } else {
                if entry.kind == .termFromWord, !always.contains(entry.intended) {
                    always.append(entry.intended)
                }
                specs.append(VocabTermSpec(text: entry.intended, aliases: [], minSimilarity: 0.5, contextOnly: true))
                if !rule.heardIsStopWord {
                    triggers[heardWords.joined(separator: " "), default: []].append(entry.intended)
                }
            }
        }
        // Longer heard phrases first, so "super base" wins over "super".
        for key in index.keys {
            index[key]!.sort { $0.heardWords.count > $1.heardWords.count }
        }
        byFirstWord = index
        isEmpty = index.isEmpty
        alwaysTerms = always
        vocabSpecs = Self.mergeSpecs(specs)
        classBTriggers = triggers
        exactAliases = aliases
    }

    private static func mergeSpecs(_ specs: [VocabTermSpec]) -> [VocabTermSpec] {
        var order: [String] = []
        var merged: [String: VocabTermSpec] = [:]
        for spec in specs {
            let key = spec.text.lowercased()
            if var existing = merged[key] {
                for alias in spec.aliases where !existing.aliases.contains(alias) { existing.aliases.append(alias) }
                existing.contextOnly = existing.contextOnly && spec.contextOnly
                if existing.minSimilarity == nil { existing.minSimilarity = spec.minSimilarity }
                merged[key] = existing
            } else {
                order.append(key)
                merged[key] = spec
            }
        }
        return order.compactMap { merged[$0] }
    }

    static func acousticKey(heard: String, intended: String, occurrence: Int = 0, count: Int = 1) -> String {
        let heardKey = EditDiff.tokens(in: heard).map(\.key).joined(separator: " ")
        let intendedKey = EditDiff.tokens(in: intended).map(\.key).joined(separator: " ")
        // Include multiplicity so a formatter that drops a repeat cannot shift its score to another word.
        let pair = "\(heardKey)→\(intendedKey)"
        return count == 1 ? pair : "\(pair)#\(occurrence)/\(count)"
    }

    private struct Word {
        let range: Range<String.Index>
        let key: String
        let possessive: Substring
    }

    /// Lightweight word scan: runs of letters/digits with inner apostrophes, hyphens kept as separators.
    private static func scan(_ text: String) -> [Word] {
        var words: [Word] = []
        var index = text.startIndex
        let end = text.endIndex
        while index < end {
            let character = text[index]
            guard character.isLetter || character.isNumber else {
                index = text.index(after: index)
                continue
            }
            let start = index
            var cursor = index
            while cursor < end {
                let c = text[cursor]
                if c.isLetter || c.isNumber {
                    cursor = text.index(after: cursor)
                } else if c == "'" || c == "’", text.index(after: cursor) < end,
                    text[text.index(after: cursor)].isLetter
                {
                    cursor = text.index(after: cursor)
                } else {
                    break
                }
            }
            let word = text[start..<cursor]
            var key = word.lowercased()
            var possessive: Substring = ""
            if key.count > 2, key.hasSuffix("'s") || key.hasSuffix("’s") {
                key.removeLast(2)
                possessive = word.suffix(2)
            }
            words.append(Word(range: start..<cursor, key: key, possessive: possessive))
            index = cursor
        }
        return words
    }

    /// Applies learned rules to `text`. Class A rules replace whole words everywhere (keeping case and
    /// possessives, never inside URLs or emails). Class B rules only apply when context supports them.
    func apply(
        to text: String, screen: ScreenVocabulary? = nil, bundleID: String? = nil, acoustic: [String: Float] = [:]
    ) -> LearnedOutcome {
        var outcome = LearnedOutcome(text: text)
        guard !isEmpty, !text.isEmpty else { return outcome }
        let words = Self.scan(text)
        guard !words.isEmpty else { return outcome }

        var edits: [(range: Range<String.Index>, replacement: String)] = []
        var counts: [String: Int] = [:]
        var ordinals: [Int: Int] = [:]
        for (index, word) in words.enumerated() where byFirstWord[word.key] != nil {
            ordinals[index] = counts[word.key, default: 0]
            counts[word.key, default: 0] += 1
        }
        var observedIDs = Set<String>()
        var hinted = Set<String>()
        var index = 0
        while index < words.count {
            guard let candidates = byFirstWord[words[index].key] else {
                index += 1
                continue
            }
            var consumed = 0
            for rule in candidates {
                let length = rule.heardWords.count
                guard index + length <= words.count else { continue }
                var matches = true
                for offset in 0..<length {
                    let word = words[index + offset]
                    // Only the last word may carry a possessive; words must be separated by spaces or hyphens.
                    if word.key != rule.heardWords[offset] || (offset < length - 1 && !word.possessive.isEmpty) {
                        matches = false
                        break
                    }
                    if offset > 0 {
                        let gap = text[words[index + offset - 1].range.upperBound..<word.range.lowerBound]
                        if !gap.allSatisfy({ $0 == " " || $0 == "-" }) {
                            matches = false
                            break
                        }
                    }
                }
                guard matches else { continue }
                let span = words[index].range.lowerBound..<words[index + length - 1].range.upperBound
                if Vocabulary.isInsideEmailOrURL(span, in: text) { continue }
                if span.upperBound < text.endIndex, text[span.upperBound] == "-" { continue }
                if span.lowerBound > text.startIndex, text[text.index(before: span.lowerBound)] == "-" { continue }

                if rule.kind.isClassA {
                    guard rule.isActive else { continue }
                    edits.append((span, replacement(for: rule, words: words, at: index, length: length, in: text)))
                    outcome.applied.append(AppliedLearnedRule(id: rule.id, heard: rule.heard, intended: rule.intended))
                    consumed = length
                    break
                }

                let decision = rule.isActive
                    ? score(rule, words: words, at: index, length: length, screen: screen, bundleID: bundleID,
                            acoustic: acoustic, ordinal: ordinals[index] ?? 0, count: counts[words[index].key] ?? 1)
                    : .keep
                switch decision {
                case .apply:
                    edits.append((span, replacement(for: rule, words: words, at: index, length: length, in: text)))
                    outcome.applied.append(AppliedLearnedRule(id: rule.id, heard: rule.heard, intended: rule.intended))
                    consumed = length
                case .hint:
                    if hinted.insert(rule.id).inserted {
                        outcome.hints.append(LearnedHint(heard: rule.heard, intended: rule.intended))
                    }
                    fallthrough
                case .keep:
                    if observedIDs.insert(rule.id).inserted {
                        outcome.observed.append(ObservedLearnedWord(id: rule.id, heard: rule.heard))
                    }
                }
                if consumed > 0 { break }
            }
            index += max(consumed, 1)
        }

        guard !edits.isEmpty else { return outcome }
        var output = text
        for edit in edits.reversed() {
            output.replaceSubrange(edit.range, with: edit.replacement)
        }
        outcome.text = output
        return outcome
    }

    private enum Decision { case apply, hint, keep }

    private func score(
        _ rule: Rule, words: [Word], at index: Int, length: Int, screen: ScreenVocabulary?, bundleID: String?,
        acoustic: [String: Float], ordinal: Int, count: Int
    ) -> Decision {
        let repeated = length == 1 && count > 1
        let key = Self.acousticKey(heard: rule.heard, intended: rule.intended,
                                   occurrence: repeated ? ordinal : 0, count: repeated ? count : 1)
        let margin = acoustic[key]
        if rule.kind == .termFromWord {
            // Short spellings compete with ordinary words even on a weak positive CTC score.
            // App, screen and a take-wide polish hint cannot distinguish "file" from "fal".
            if !rule.heardIsStopWord, rule.intendedKey.count <= 3 {
                let adjacent = (index > 0 && rule.before.contains(words[index - 1].key)) ||
                    (index + length < words.count && rule.after.contains(words[index + length].key))
                guard adjacent, let margin, margin >= 1 else { return .keep }
            }
            if let margin, margin < -1 { return .keep }
        }
        var score = 0.0
        var anchored = false
        var neighbourMatched = false
        if rule.heardIsStopWord {
            // A stop-word ("or" → "org") only changes between both of the neighbours it was fixed between.
            guard index > 0, index + length < words.count,
                rule.before.contains(words[index - 1].key), rule.after.contains(words[index + length].key)
            else { return .keep }
            score += 2
            anchored = true
            neighbourMatched = true
        } else if neighbourMatches(rule, words: words, at: index, length: length) {
            score += 1
            anchored = true
            neighbourMatched = true
        }
        let visible = screen.map { Self.isOnScreen(rule.intended, key: rule.intendedKey, screen: $0) } ?? false
        if visible { score += 1 }
        if let bundleID, rule.bundleIDs.contains(bundleID) { score += 0.5 }
        if let margin {
            if margin > 0 {
                score += 0.5
                // An app is never a linguistic anchor. Require a learned context or the visible term.
                if visible { anchored = true }
            } else if margin < -1 {
                score -= 0.5
            }
        }
        // Negative evidence: keeping a common word ("yes", "cloud") in unrelated sentences suppresses
        // out-of-context swaps, but never blocks an exact learned neighbour-context match ("call yes").
        let prior = Double(rule.count + 1) / Double(rule.count + rule.kept + 2)
        if !neighbourMatched {
            if rule.kept > 0 { score -= Double(rule.kept) / Double(rule.count + rule.kept) }
            guard prior > 0.5 else { return .keep }
        }
        if anchored && score >= Self.applyThreshold { return .apply }
        if score > 0 && !rule.heardIsStopWord && !repeated && rule.kind != .termFromWord { return .hint }
        return .keep
    }

    /// Whether one of the two nearest content words on either side was seen around this fix before.
    private func neighbourMatches(_ rule: Rule, words: [Word], at index: Int, length: Int) -> Bool {
        guard !rule.before.isEmpty || !rule.after.isEmpty else { return false }
        for step in [-1, 1] {
            var position = step < 0 ? index - 1 : index + length
            var walked = 0
            var found = 0
            while position >= 0, position < words.count, walked < EditDiff.contextReach, found < 2 {
                let key = words[position].key
                if EditDiff.isContextWord(key) {
                    if (step < 0 ? rule.before : rule.after).contains(key) { return true }
                    found += 1
                }
                position += step
                walked += 1
            }
        }
        return false
    }

    private static func isOnScreen(_ intended: String, key: String, screen: ScreenVocabulary) -> Bool {
        if screen.visibleTerms.contains(key) { return true }
        return screen.visiblePhrases.contains(phrase: intended)
    }

    /// Keeps the speaker's sentence-start capital for lowercase terms, the term's own casing otherwise, and
    /// any possessive the heard word carried.
    private func replacement(for rule: Rule, words: [Word], at index: Int, length: Int, in text: String) -> String {
        let surface = text[words[index].range]
        var result = rule.intended
        if !rule.intended.contains(where: \.isUppercase), surface.first?.isUppercase == true {
            result = rule.intended.prefix(1).uppercased() + rule.intended.dropFirst()
        }
        let possessive = words[index + length - 1].possessive
        if !possessive.isEmpty, EditDiff.matchKey(result) == result.lowercased() {
            result += possessive
        }
        return result
    }
}
