import XCTest
@testable import yap_helper

final class AmbientSearchTests: XCTestCase {
    let zone = TimeZone(identifier: "Asia/Kolkata")!
    let now = ISO8601DateFormatter().date(from: "2026-12-13T04:30:00Z")!

    func query(_ args: [String]) throws -> AmbientSearch.Query {
        try AmbientSearch.Query(args, now: now, timeZone: zone)
    }

    func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    @discardableResult
    func save(_ root: URL, _ id: String, ambient: Bool = true, locked: Bool = false) throws -> URL {
        let dir = root.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var doc = MeetingTranscriptDocument(
            id: id, title: "", createdAt: "2026-12-11T18:29:50Z",
            segments: [
                MeetingSegment(speakerId: "a", start: 0, end: 1, text: "keyboard"),
                MeetingSegment(speakerId: "a", start: 1, end: 2, text: "Hidden key", isPeerMutedRedaction: true),
                MeetingSegment(speakerId: "a", start: 2, end: 3, text: "Provisional key", isProvisional: true),
                MeetingSegment(speakerId: "a", start: 3, end: 4, text: "Paused key"),
                MeetingSegment(speakerId: "b", start: 5, end: 8, text: "A spare-key!", words: [
                    MeetingWord(text: "spare", start: 6, end: 7), MeetingWord(text: "key", start: 7, end: 8)
                ], isOverlap: true),
                MeetingSegment(speakerId: "c", start: 10, end: 12, text: "चाबी")
            ], pauseEvents: [MeetingPauseEvent(pausedBy: "a", pausedAtSessionSeconds: 3, pausedAt: "",
                                               resumedAtSessionSeconds: 4)],
            speakerRenames: ["b": "Priya Singh"], isAmbient: ambient)
        doc.ambientClockVersion = 2
        try JSONEncoder().encode(doc).write(to: dir.appendingPathComponent("transcript.json"))
        if locked { try Data().write(to: dir.appendingPathComponent("vault.json")) }
        return dir
    }

    func testDateSpeakerPhraseAndTime() throws {
        let root = try directory()
        try save(root, "first")
        let page = try AmbientSearch.search(query(["spare key", "चाबी", "--through", "Friday",
                                                  "--speaker", "priya", "--json"]), root: root)
        XCTAssertEqual(page.total, 1)
        let hit = try XCTUnwrap(page.hits.first)
        XCTAssertEqual(hit.match.speaker, "Priya Singh")
        XCTAssertTrue(hit.match.overlap)
        XCTAssertEqual(hit.match.offsetSeconds, 5)
        XCTAssertEqual(hit.phraseOffsetSeconds, 6)
        XCTAssertEqual(hit.phraseTimestamp, ISO8601DateFormatter().date(from: "2026-12-11T18:29:56Z"))
        XCTAssertEqual(hit.before.map(\.text), ["keyboard"])
        XCTAssertTrue(hit.after.isEmpty)
        let next = try AmbientSearch.search(query(["चाबी", "--on", "yesterday"]), root: root)
        XCTAssertEqual(next.total, 1)
        XCTAssertTrue(try XCTUnwrap(next.hits.first).before.isEmpty)
    }

    func testProtectedNonAmbientAndHiddenTurnsExcluded() throws {
        let root = try directory()
        try save(root, "locked", locked: true)
        try save(root, "manual", ambient: false)
        let dir = try save(root, "visible")
        let page = try AmbientSearch.search(query(["key", "--context", "3"]), root: root)
        XCTAssertEqual(page.total, 1)
        XCTAssertEqual(page.sessionsSearched, 1)
        XCTAssertEqual(page.lockedSkipped, 1)
        let hit = try XCTUnwrap(page.hits.first)
        XCTAssertEqual(hit.sessionId, "visible")
        XCTAssertEqual(hit.before.map(\.text), ["keyboard"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("summary.json").path))
        try FileManager.default.removeItem(at: dir)
        XCTAssertEqual(try AmbientSearch.search(query(["key"]), root: root).total, 0)
    }

    func testNewestFirstPaginationAndLocalDates() throws {
        let root = try directory()
        try save(root, "a")
        let args = ["key", "चाबी", "--from", "2026-12-11", "--limit", "1", "--context", "0"]
        let page = try AmbientSearch.search(query(args), root: root)
        XCTAssertEqual(page.total, 2)
        XCTAssertEqual(page.hits.first?.match.text, "चाबी")
        XCTAssertEqual(page.nextOffset, 1)
        let next = try AmbientSearch.search(query(args + ["--offset", "1"]), root: root)
        XCTAssertNil(next.nextOffset)
        XCTAssertEqual(next.hits.first?.match.text, "A spare-key!")
        XCTAssertEqual(next.hits.first?.after.count, 0)
    }

    func testRejectInvalidFilters() {
        for args in [[], ["!!!"], ["hi", "--on", "2026-02-29"], ["hi", "--limit", "101"],
                     ["hi", "--from", "today", "--through", "yesterday"], ["hi", "--context", "4"],
                     ["hi", "--unknown"], ["hi", "--speaker"], ["hi", "--on", "Friday", "--through", "today"]] {
            XCTAssertThrowsError(try query(args), "\(args)")
        }
    }
}
