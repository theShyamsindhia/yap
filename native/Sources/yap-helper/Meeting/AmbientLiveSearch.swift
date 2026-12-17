import CoreServices
import Foundation

/// Search input is ephemeral. A private match carries a navigation target only,
/// never a snippet or a title from a conversation.
struct AmbientSearchHit: Equatable, Sendable {
    let title: String
    let detail: String
    let source: String
    var bookmark: Bookmark?
    var prompt: AmbientSearchPrompt?

    struct Bookmark: Equatable, Sendable {
        let session: String
        let time: Double
        let revision: [Stamp]

        struct Stamp: Equatable, Sendable {
            let inode: UInt64
            let modified: Date
        }

        static func revision(in dir: URL) -> [Stamp]? {
            guard !AmbientVault.isSessionEncrypted(in: dir),
                  (try? dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else { return nil }
            var result: [Stamp] = []
            for name in ["summary.json", "transcript.json", "moments.json"] {
                let path = dir.appendingPathComponent(name).path
                guard let attr = try? FileManager.default.attributesOfItem(atPath: path) else {
                    if name == "moments.json", !FileManager.default.fileExists(atPath: path) { continue }
                    return nil
                }
                guard attr[.type] as? FileAttributeType == .typeRegular,
                      let inode = attr[.systemFileNumber] as? NSNumber,
                      let modified = attr[.modificationDate] as? Date else { return nil }
                result.append(Stamp(inode: inode.uint64Value, modified: modified))
            }
            return result
        }

        func valid(root: URL = MeetingStore.rootDirectory) -> Bool {
            Self.revision(in: MeetingStore.sessionDirectory(id: session, root: root)) == revision
        }
    }
}

struct AmbientLiveSearch {
    typealias Hit = AmbientSearchHit
    struct Passage {
        let terms: Set<String>
        let hit: Hit

        init(_ text: String, hit: Hit) {
            terms = Set(words(text).map(term))
            self.hit = hit
        }
    }

    private static let ignored = Set(words("""
        this that those these here there just really still about some something very more other
        with from then think want need what how when why where which who would could should were have
        been will does they them their your going like also because into know remember talking
        talked yesterday earlier before again said saying please today last time next week first second
        through after right actually mean rather instead changing topic looking trying back only
        the and was are you our can but did yes all for has its not look get let put one out now
        """))
    private static let cuts = ["actually","instead","rather","sorry","scratch that","i mean","i meant",
                               "what about","how does","what is","no wait","changing topics","moving on","forget that"]

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    static func term(_ word: String) -> String {
        if word.count >= 5, word.hasSuffix("s"), !["ss","is","us"].contains(String(word.suffix(2))) {
            return String(word.dropLast())
        }
        return word
    }

    struct Query {
        let terms: [String]
        let cut: String
        let recall: Bool
        let phrases: [String]

        init(_ text: String) {
            let phrase = " " + words(String(text.suffix(600))).joined(separator: " ") + " "
            let last = cuts.compactMap { phrase.range(of: " " + $0 + " ", options: .backwards)?.upperBound }.max()
            let current = String(phrase[(last ?? phrase.startIndex)...])
            cut = last.map { String(phrase[..<$0].suffix(64)) } ?? ""
            recall = ["yesterday","earlier","remember","we decided","we discussed","last time"].contains { current.contains($0) }
            let tokens = words(current)
            var seen = Set<String>()
            terms = tokens.reversed().filter {
                $0.count >= 3 && !ignored.contains($0) && seen.insert(term($0)).inserted
            }.prefix(9).reversed().map(term)
            // Only contiguous content words. Never look up a name or number by itself.
            let pairs = zip(tokens, tokens.dropFirst()).suffix(4)
            phrases = pairs.reversed().compactMap { a, b in
                guard a != b, [a,b].allSatisfy({ (3...32).contains($0.count) && !ignored.contains($0) && $0.allSatisfy(\.isLetter) })
                else { return nil }
                return a + " " + b
            }
        }
    }

    static let reference: [Passage] = [
        ("Moon phases", "A lunar cycle takes about 29.5 days. Moon phases follow the changing view of its sunlit half."),
        ("Lunar eclipse", "During a lunar eclipse Earth casts its shadow on the Moon."),
        ("Solar eclipse", "A solar eclipse occurs when the Moon passes between Earth and the Sun."),
        ("Binary search", "Binary search halves the remaining search interval at each step. The input must be sorted."),
        ("Hash tables", "A hash table maps keys to buckets. A collision occurs when different keys map to the same bucket."),
        ("Bread fermentation", "Yeast releases carbon dioxide during bread fermentation. Gas trapped in dough makes it rise."),
        ("Solar panels", "Photovoltaic solar panels convert sunlight into electrical energy."),
        ("Camera aperture", "A wider camera aperture lets in more light and reduces depth of field."),
        ("Ocean tides", "Ocean tides are driven mainly by the gravitational pull of the Moon and the Sun."),
        ("Rain shadow", "A rain shadow is a dry region on the sheltered side of a mountain range."),
        ("Plate tectonics", "Plate tectonics describes the motion of the rigid plates of Earth's outer shell."),
        ("Water cycle", "In the water cycle, evaporation turns liquid into vapor. Condensation forms droplets."),
    ].map { title, detail in
        Passage(title + " " + detail, hit: Hit(title: title, detail: detail, source: "Yap offline reference"))
    }

    /// The OS looks in installed dictionaries. Require an exact compound headword.
    static func definition(_ phrase: String) -> Hit? {
        let range = CFRange(location: 0, length: phrase.utf16.count)
        guard let entry = DCSCopyTextDefinition(nil, phrase as CFString, range)?.takeRetainedValue() as String?,
              entry.lowercased().hasPrefix(phrase + " ") else { return nil }
        let parts = entry.split(separator: "|", maxSplits: 2)
        let body = parts.count == 3 ? String(parts[2]) : String(entry.dropFirst(phrase.count))
        let detail = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !detail.isEmpty else { return nil }
        return Hit(title: phrase.capitalized, detail: String(detail.prefix(600)), source: "Mac dictionary")
    }

    /// Only explicitly saved, completed local Ambient material. No live drafts, cached
    /// summaries or decrypted vault content. Bound both the scan and the RAM index.
    static func saved(_ ids: [String], root: URL = MeetingStore.rootDirectory) -> [Passage] {
        var results: [Passage] = []
        var remainingBytes = 16 * 1024 * 1024
        for id in ids.prefix(24) {
            if Task.isCancelled || results.count >= 2000 { break }
            guard UUID(uuidString: id) != nil else { continue }
            let dir = MeetingStore.sessionDirectory(id: id, root: root)
            guard let revision = Hit.Bookmark.revision(in: dir),
                  let size = try? dir.appendingPathComponent("transcript.json").resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size <= remainingBytes else { continue }
            remainingBytes -= size
            guard let record = MeetingStore.loadSummary(in: dir), record.id == id, record.isAmbient,
                  record.status == .completed, !record.isEncrypted, !record.isCollaborative,
                  record.isPinned || record.momentCount > 0,
                  let doc = MeetingStore.loadTranscript(in: dir), doc.id == id, doc.isAmbient,
                  doc.status == .completed, doc.collab == nil, doc.pauseEvents.isEmpty,
                  !doc.segments.contains(where: \.isPeerMuted), !Task.isCancelled else { continue }
            let bookmarks = Set(MeetingStore.loadMoments(in: dir).compactMap(\.segmentId))
            guard Hit.Bookmark.revision(in: dir) == revision else { continue }
            for seg in doc.segments.reversed() where !seg.isProvisional && !seg.isOverlap &&
                seg.start >= 0 && seg.end > seg.start && (record.isPinned || bookmarks.contains(seg.id)) {
                if Task.isCancelled || results.count >= 2000 { break }
                let target = Hit.Bookmark(session: id, time: seg.start, revision: revision)
                let hit = Hit(title: "Related saved conversation",
                              detail: "Open the saved moment in Ambient to read the matching passage.",
                              source: "Saved in Ambient", bookmark: target)
                results.append(Passage(String(seg.text.prefix(600)), hit: hit))
            }
        }
        return results
    }

    private let items: [Passage]
    private var postings: [String: [Int]] = [:]
    private let lookup: (String) -> Hit?
    private let webEngine: AmbientWebEngine?
    private let localAnswers: Bool
    private let webAnswers: Bool
    private let includeTopics: Bool
    private var previous = "", cut = ""
    private var pending: Hit?
    private var since = 0.0, lastShown = -10.0, lastSupport = 0.0, changed = 0.0
    private(set) var visible: Hit?

    init(passages: [Passage] = reference, webEngine: AmbientWebEngine? = nil, localAnswers: Bool = false,
         webAnswers: Bool = false, includeTopics: Bool = false, lookup: @escaping (String) -> Hit? = definition) {
        self.includeTopics = includeTopics
        self.webEngine = webEngine
        self.localAnswers = localAnswers
        self.webAnswers = webAnswers && webEngine != nil
        items = passages
        self.lookup = lookup
        for (i, p) in items.enumerated() {
            for word in p.terms { postings[word, default: []].append(i) }
        }
    }

    private func top(_ query: Query) -> Hit? {
        guard query.terms.count >= 2 else { return nil }
        var ranks = [Int: Double](), matches = [Int: Int](), recent = Set<Int>()
        for (age, word) in query.terms.reversed().enumerated() {
            guard let ids = postings[word] else { continue }
            let weight = pow(0.79, Double(age)) * (1 + log(Double(items.count + 1) / Double(ids.count + 1)))
            for id in ids {
                if age < 4 { recent.insert(id) }
                matches[id, default: 0] += 1
                ranks[id, default: 0] += weight
            }
        }
        let sorted = ranks.compactMap { id, score -> (Int, Double)? in
            let memory = items[id].hit.bookmark != nil
            guard recent.contains(id), matches[id, default: 0] >= (memory && !query.recall ? 3 : 2) else { return nil }
            return (id, score * (query.recall && memory ? 1.4 : 1))
        }.sorted { $0.1 > $1.1 }
        if let best = sorted.first {
            guard sorted.count == 1 || best.1 >= 1.18 * sorted[1].1 else { return nil }
            return items[best.0].hit
        }
        for phrase in query.phrases {
            if let hit = lookup(phrase) { return hit }
        }
        return nil
    }

    /// One completed caption can be evaluated directly. Streaming recognition
    /// applies the additional stability window below.
    func candidate(_ text: String) -> Hit? {
        if includeTopics && AmbientSearchPrompt.retracted(text) { return nil }
        let direct = AmbientSearchPrompt.question(text)
        let raw = Query(text)
        let recall = raw.recall && (includeTopics || ["what", "when", "where", "who", "how", "did", "do"].contains(Self.words(text).first ?? ""))
        guard includeTopics || direct != nil || recall else {
            return nil
        }
        let query = direct.map(Query.init) ?? raw
        var next = top(query)
        // A related entry may not answer the question (e.g. time vs definition).
        if let direct, let result = next, result.bookmark == nil,
           !AmbientWebAnswer.supports(title: result.title, passage: result.detail, question: direct) {
            next = nil
        }
        if !includeTopics && direct == nil && next?.bookmark == nil { next = nil }
        if (webEngine != nil || localAnswers), !raw.recall, next?.bookmark == nil {
            let question = direct ?? (includeTopics ? AmbientSearchPrompt.suggestion(text) : nil)
            // A matched bookmark cannot reach either the model or the web.
            // Keep the offline entry available while web evidence is fetched.
            if webAnswers, let question = direct, AmbientSearchPrompt.canSend(question, from: text) {
                if next == nil { next = Hit(title: question, detail: "", source: "Web search") }
                next?.prompt = AmbientSearchPrompt(text: question, engine: webEngine,
                                                   askModel: localAnswers, automatic: true)
            } else if let title = next?.title, webEngine != nil {
                next?.prompt = AmbientSearchPrompt(text: question ?? title, engine: webEngine, askModel: false)
            } else if next == nil, let question {
                let askModel = localAnswers && !AmbientSearchPrompt.needsWeb(question)
                if askModel || webEngine != nil {
                    next = Hit(title: question, detail: "", source: askModel ? "On-device question" : "Web suggestion",
                               prompt: AmbientSearchPrompt(text: question, engine: webEngine, askModel: askModel))
                }
            }
        }
        return next
    }

    /// One cumulative partial per audio block. Repeated hypotheses confirm a match
    /// but cannot keep it alive indefinitely. Times use the capture clock.
    mutating func feed(_ text: String, at now: Double) -> Hit? {
        if previous != text {
            previous = text
            changed = now
            let next = candidate(text)
            let currentCut = Query(text).cut
            if cut != currentCut || (next == nil && !includeTopics) {
                cut = currentCut
                visible = nil
                pending = nil
            }
            if next != pending {
                // Invalidate a revised question immediately so the old model answer
                // cannot race the next partial or spend its inference budget.
                if visible?.prompt != nil && visible?.prompt != next?.prompt { visible = nil }
                pending = next
                since = now
            }
        }
        if now - changed >= 3 { pending = nil; visible = nil }
        if pending == visible { lastSupport = now; return visible }
        if now - lastSupport >= 0.768 { visible = nil }
        if let pending, now - since >= (pending.detail.isEmpty || pending.prompt?.automatic == true ? 0.5 : 0.2), now - lastShown >= 1.5 {
            visible = pending
            lastShown = now
            lastSupport = now
        }
        return visible
    }
}
