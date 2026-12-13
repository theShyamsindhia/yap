import Foundation

/// Read-only search of committed Ambient speech. Never consult a potentially stale text index,
/// unlock a vault, repair a summary, start a daemon or touch audio.
enum AmbientSearch {
    static let usage = """
    yap ambient search <word-or-phrase> [alternative ...] [--json]
      --on DAY | --from DAY --through DAY    Inclusive local days, either bound optional
      --speaker NAME                         Match a speaker label (not names in speech)
      --context 0..3                         Nearby turns on either side (default 1)
      --limit 1..100 --offset N              Newest first (default 20, offset 0)
    DAY is YYYY-MM-DD, today, yesterday or the most recent weekday, including today.
    Example: yap ambient search "spare key" keys चाबी --through Friday --json
    """

    struct Invalid: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }

    struct Query {
        var terms: [String] = []
        var speaker: String?
        var from = Date.distantPast
        var until = Date.distantFuture
        var limit = 20
        var offset = 0
        var context = 1
        let timeZone: TimeZone

        init(_ args: [String], now: Date = Date(), timeZone: TimeZone = .current) throws {
            self.timeZone = timeZone
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let today = calendar.startOfDay(for: now)
            func day(_ input: String) throws -> Date {
                let key = input.lowercased()
                if key == "today" { return today }
                if key == "yesterday" { return calendar.date(byAdding: .day, value: -1, to: today)! }
                let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
                if let index = names.firstIndex(of: key) {
                    let days = (calendar.component(.weekday, from: today) - 1 - index + 7) % 7
                    return calendar.date(byAdding: .day, value: -days, to: today)!
                }
                let parser = DateFormatter()
                parser.locale = Locale(identifier: "en_US_POSIX")
                parser.calendar = calendar
                parser.timeZone = timeZone
                parser.dateFormat = "yyyy-MM-dd"
                guard let date = parser.date(from: input), parser.string(from: date) == input else {
                    throw Invalid("Invalid day. Use YYYY-MM-DD, today, yesterday or a weekday.")
                }
                return date
            }
            var options: [String: String] = [:]
            var it = args.makeIterator()
            while let arg = it.next() {
                if arg == "--json" { continue }
                if arg.hasPrefix("-") {
                    guard ["--speaker", "--on", "--from", "--through", "--limit", "--context", "--offset"].contains(arg),
                          options[arg] == nil, let value = it.next(), !value.hasPrefix("-") else { throw Invalid(usage) }
                    options[arg] = value
                } else {
                    let term = normalized(arg)
                    guard term != " ", term.utf8.count <= 514, terms.count < 32 else { throw Invalid(usage) }
                    terms.append(term)
                }
            }
            guard !terms.isEmpty else { throw Invalid(usage) }
            if let who = options["--speaker"] {
                speaker = normalized(who)
                if speaker == " " { throw Invalid(usage) }
            }
            if let on = options["--on"] {
                guard options["--from"] == nil && options["--through"] == nil else { throw Invalid(usage) }
                options["--from"] = on
                options["--through"] = on
            }
            if let start = options["--from"] { from = try day(start) }
            if let end = options["--through"] {
                guard let next = calendar.date(byAdding: .day, value: 1, to: try day(end)) else { throw Invalid(usage) }
                until = next
            }
            guard from < until else { throw Invalid("The start day must be on or before the end day.") }
            limit = Int(options["--limit"] ?? "20") ?? -1
            offset = Int(options["--offset"] ?? "0") ?? -1
            context = Int(options["--context"] ?? "1") ?? -1
            guard (1...100).contains(limit), offset >= 0, (0...3).contains(context) else { throw Invalid(usage) }
        }
    }

    // Keep combining marks in words such as चाबी. Punctuation separates words, so key ≠ keyboard.
    private static func normalized(_ text: String) -> String {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }
        return words.isEmpty ? " " : " " + words.joined(separator: " ") + " "
    }

    // Prefer a timed word for the jump. Fall back to the turn when word timing is absent or stale.
    private static func phraseTime(in segment: MeetingSegment, query: Query) -> Double? {
        let phrases = query.terms.map { $0.split(separator: " ").map(String.init) }
        let tokens = segment.words.flatMap { word in
            normalized(word.text).split(separator: " ").map { (String($0), word.start) }
        }
        for i in tokens.indices {
            if phrases.contains(where: { phrase in tokens[i...].lazy.map { $0.0 }.starts(with: phrase) }) {
                let t = tokens[i].1
                return t >= segment.start && t <= segment.end ? t : nil
            }
        }
        return nil
    }

    struct Turn: Encodable {
        let segmentId: String
        let timestamp: Date
        let offsetSeconds: Double
        let speaker: String
        let speakerUncertain: Bool
        let overlap: Bool
        let text: String
    }
    struct Hit: Encodable {
        let sessionId: String
        let match: Turn
        let phraseTimestamp: Date?
        let phraseOffsetSeconds: Double?
        let before: [Turn]
        let after: [Turn]
    }
    struct Page: Encodable {
        let timeZone: String
        var sessionsSearched = 0
        var lockedSkipped = 0
        var unavailable = 0
        var emptyTranscripts = 0
        var total = 0
        var nextOffset: Int?
        var hits: [Hit] = []
    }

    static func search(_ query: Query, root: URL = MeetingStore.rootDirectory) throws -> Page {
        var page = Page(timeZone: query.timeZone.identifier)
        let fm = FileManager.default
        if !fm.fileExists(atPath: root.path) { return page }
        let dirs = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                             options: [.skipsHiddenFiles])
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        // Retain a revision only for matching sessions, and recheck just before returning.
        var revisions: [String: (URL, NSObjectProtocol)] = [:]
        for dir in dirs {
            guard let attrs = try? dir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  attrs.isDirectory == true, attrs.isSymbolicLink != true else { continue }
            let summary = MeetingStore.loadSummary(in: dir)
            if let summary, !summary.isAmbient && !summary.isEncrypted { continue }
            if let summary, let start = summary.createdDate {
                let end = max(start.addingTimeInterval(summary.durationSeconds),
                              summary.endedAt.flatMap(PageLoading.parseISO8601Date) ?? start)
                if start >= query.until || (end > start && end < query.from && summary.status == .completed) { continue }
            }
            if AmbientVault.isSessionEncrypted(in: dir) || summary?.isEncrypted == true {
                page.lockedSkipped += 1
                continue
            }
            let file = dir.appendingPathComponent("transcript.json")
            guard let revision = try? file.resourceValues(forKeys: [.fileResourceIdentifierKey, .isSymbolicLinkKey]),
                  revision.isSymbolicLink != true, let doc = MeetingStore.loadTranscript(in: dir) else {
                if summary?.isAmbient == true { page.unavailable += 1 }
                continue
            }
            guard doc.isAmbient else { continue }
            guard doc.id == dir.lastPathComponent, doc.status == .completed,
                  let start = PageLoading.parseISO8601Date(doc.createdAt) ?? fractional.date(from: doc.createdAt)
            else { page.unavailable += 1; continue }
            let clock = AmbientMomentClock(doc: doc, fallbackDuration: doc.metrics.durationSeconds)
            guard start < query.until, start.addingTimeInterval(clock.total) >= query.from else { continue }
            var turns: [Turn] = []
            var byID: [String: MeetingSegment] = [:]
            for seg in doc.segments where !seg.isPeerMuted && !seg.isProvisional && !seg.text.isEmpty {
                let offset = clock.display(seg.start)
                let timestamp = start.addingTimeInterval(offset)
                guard timestamp >= query.from, timestamp < query.until,
                      !doc.pauseEvents.contains(where: {
                          seg.end > $0.pausedAtSessionSeconds && seg.start < ($0.resumedAtSessionSeconds ?? .infinity)
                      }) else { continue }
                byID[seg.id] = seg
                let label = doc.resolvedLabel(for: seg.speakerId)
                turns.append(Turn(segmentId: seg.id, timestamp: timestamp, offsetSeconds: offset,
                                  speaker: label == seg.speakerId ? seg.speakerLabel : label,
                                  speakerUncertain: doc.activeSuggestion(for: seg.speakerId) != nil,
                                  overlap: seg.isOverlap, text: seg.text))
            }
            turns.sort { $0.timestamp < $1.timestamp }
            if doc.segments.isEmpty { page.emptyTranscripts += 1; continue }
            var hits: [Hit] = []
            for (i, turn) in turns.enumerated() {
                if let who = query.speaker, !normalized(turn.speaker).contains(who) { continue }
                let text = normalized(turn.text)
                guard query.terms.contains(where: { text.contains($0) }) else { continue }
                let phrase = byID[turn.segmentId].flatMap { phraseTime(in: $0, query: query) }
                    .map(clock.display).flatMap { start.addingTimeInterval($0) < query.until ? $0 : nil }
                hits.append(Hit(sessionId: doc.id, match: turn,
                                phraseTimestamp: phrase.map(start.addingTimeInterval), phraseOffsetSeconds: phrase,
                                before: Array(turns[max(0, i - query.context)..<i]),
                                after: Array(turns[(i + 1)..<min(turns.count, i + 1 + query.context)])))
            }
            if !hits.isEmpty {
                guard let revisionID = revision.fileResourceIdentifier else { page.unavailable += 1; continue }
                revisions[doc.id] = (dir, revisionID)
                page.hits += hits
            }
            page.sessionsSearched += 1
        }
        // Transcript writes are atomic. Drop sessions edited, forgotten or sealed during the scan.
        let stale = Set(revisions.compactMap { key, revision -> String? in
            let (dir, original) = revision
            let file = URL(fileURLWithPath: dir.path).appendingPathComponent("transcript.json")
            guard !AmbientVault.isSessionEncrypted(in: dir),
                  let current = try? file.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
                  original.isEqual(current) else { return key }
            return nil
        })
        page.unavailable += stale.count
        page.sessionsSearched -= stale.count
        if !stale.isEmpty { page.hits.removeAll { stale.contains($0.sessionId) } }
        page.hits.sort {
            if $0.match.timestamp != $1.match.timestamp { return $0.match.timestamp > $1.match.timestamp }
            return ($0.sessionId, $0.match.segmentId) < ($1.sessionId, $1.match.segmentId)
        }
        page.total = page.hits.count
        page.hits = Array(page.hits.dropFirst(query.offset).prefix(query.limit))
        if query.offset < page.total - page.hits.count { page.nextOffset = query.offset + page.hits.count }
        return page
    }

    static func run(_ arguments: [String]) throws {
        if arguments == ["--help"] || arguments == ["-h"] { printJSON(["message": usage]); return }
        guard ProcessInfo.processInfo.environment["YAP_HOOK_DEPTH"] == nil else {
            throw Invalid("Ambient search is unavailable inside automatic hooks.")
        }
        let query = try Query(arguments)
        let result = try search(query)
        let dates = ISO8601DateFormatter()
        dates.timeZone = query.timeZone
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var value = encoder.singleValueContainer()
            try value.encode(dates.string(from: date))
        }
        print(String(decoding: try encoder.encode(result), as: UTF8.self))
    }
}
