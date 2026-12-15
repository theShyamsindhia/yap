import Foundation
import XCTest

@testable import yap_helper

private final class FakeBriefReminders: BriefReminderBackend {
    var authorized = true
    var items = [String: Bool]()
    var saved = [ReminderDraft]()
    var writes = 0
    var reads = 0
    var failingID: String?
    func create(_ drafts: [ReminderDraft]) throws -> [(local: String, external: String?)] {
        saved += drafts
        return drafts.map {
            items[$0.itemId] = false
            return ($0.itemId, nil)
        }
    }
    func completion(for link: inout BriefReminderLink) -> Bool? {
        reads += 1
        return items[link.localID]
    }
    func setCompleted(_ value: Bool, for link: BriefReminderLink) throws {
        if failingID == link.localID { throw CocoaError(.fileWriteUnknown) }
        writes += 1
        items[link.localID] = value
    }
}

final class MeetingReminderSyncTests: XCTestCase {
    let suite = "test.yap.reminders." + UUID().uuidString
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let backend = FakeBriefReminders()
    let items = [ChecklistItem(text: "Send the notes", assignee: "Sam"),
                 ChecklistItem(text: "Call legal", assignee: "Ana"),
                 ChecklistItem(text: "Check the deck"),
                 ChecklistItem(text: "Pick the date", assignee: "Sam, Ana")]
    var dir: URL { MeetingStore.sessionDirectory(id: "m", root: root) }
    var doc = MeetingTranscriptDocument(id: "m", title: "Test", createdAt: "2026-12-10T00:00:00Z",
        speakers: [.init(id: "local", displayName: "Sam", isYou: true), .init(id: "other", displayName: "Ana")],
        segments: [.init(speakerId: "local", start: 0, end: 5, text: "I'll send the notes.")])

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try MeetingStore.saveTranscript(doc, in: dir)
        let brief = MeetingBrief(actions: items.map { .init(text: $0.text, owner: $0.assignee) })
        XCTAssertTrue(try MeetingBriefGenerator.write(brief, in: dir))
    }

    override func tearDownWithError() throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    private func service(auto: Bool = true, sync: Bool = true) -> MeetingReminderSync {
        MeetingReminderSync(root: root, suite: suite, backend: backend) {
            var c = Config()
            c.meetingAutoReminders = auto
            c.meetingReminderSync = sync
            return c
        }
    }

    private func toggle(_ completed: Bool, index: Int = 0) throws {
        try MeetingAgentPanelStore.updateState(in: dir) {
            $0.setChecked(completed, panelId: "yap-brief", itemId: items[index].id, contentChecked: false)
        }
    }

    private func checked() throws -> Bool {
        try MeetingAgentPanelStore.readStateStrict(in: dir).effectiveChecked(
            panelId: "yap-brief", itemId: items[0].id, contentChecked: false)
    }

    func testDefaultsAndNoBackfill() async throws {
        let c = try JSONDecoder().decode(Config.self, from: Data("{}".utf8))
        XCTAssertFalse(c.meetingAutoReminders)
        XCTAssertFalse(c.meetingReminderSync)
        let n = try await service(auto: false).export(meetingID: "m", items: items, automatic: true)
        XCTAssertEqual(n, 0)
        try await service().reconcile()
        XCTAssertTrue(backend.saved.isEmpty)
    }

    func testExactOwnerOnlyAndConcurrentDeduplication() async throws {
        let sync = service()
        async let a = sync.export(meetingID: "m", items: items, automatic: true)
        async let b = sync.export(meetingID: "m", items: items, automatic: true)
        let counts = try await [a, b]
        XCTAssertEqual(counts.sorted(), [0, 1])
        XCTAssertEqual(backend.saved.map(\.title), ["Send the notes"])
        try toggle(true, index: 1)
        let manual = try await service().export(meetingID: "m", items: items, automatic: false)
        XCTAssertEqual(manual, 2)
        XCTAssertEqual(backend.saved.count, 3)
    }

    func testAmbiguityAndUnverifiedSpeech() throws {
        XCTAssertEqual(BriefOwnership.myNames(in: doc, profile: "Sam L"), ["sam", "sam l"])
        doc.speakers[1].displayName = "SAM"
        XCTAssertTrue(BriefOwnership.myNames(in: doc, profile: "Sam").isEmpty)
        doc.speakers[1].displayName = "Ana"
        doc.segments[0].isProvisional = true
        XCTAssertTrue(BriefOwnership.myNames(in: doc, profile: "Sam").isEmpty)
        doc.segments[0].isProvisional = false
        doc.speakerMatchDecisions = ["local": .unknown]
        XCTAssertTrue(BriefOwnership.myNames(in: doc, profile: "Sam").isEmpty)
    }

    func testCompletionAndReopenBothWaysAcrossRestart() async throws {
        let key = items[0].id
        _ = try await service().export(meetingID: "m", items: items, automatic: true)
        let sync = service()
        try toggle(true)
        try await sync.reconcile(meetingID: "m")
        XCTAssertEqual(backend.items[key], true)
        try toggle(false)
        try await sync.reconcile()
        XCTAssertEqual(backend.items[key], false)
        backend.items[key] = true
        try await service(sync: false).reconcile()
        XCTAssertFalse(try checked())
        try await sync.reconcile()
        XCTAssertTrue(try checked())
        backend.items[key] = false
        try await service().reconcile()
        XCTAssertFalse(try checked())
        try await service().reconcile()
        XCTAssertEqual(backend.writes, 2)
    }

    func testDeniedAccessRetryAndMissingRemote() async throws {
        let sync = service()
        backend.authorized = false
        do {
            _ = try await sync.export(meetingID: "m", items: items, automatic: true)
            XCTFail("Denied")
        } catch { XCTAssertTrue(backend.saved.isEmpty) }
        backend.authorized = true
        _ = try await sync.export(meetingID: "m", items: items, automatic: true)
        try toggle(true)
        backend.failingID = items[0].id
        do { try await sync.reconcile(); XCTFail("Write failed") } catch { XCTAssertEqual(backend.writes, 0) }
        backend.failingID = nil
        try await sync.reconcile()
        XCTAssertEqual(backend.writes, 1)
        backend.items.removeAll()
        try await sync.reconcile()
        _ = try await sync.export(meetingID: "m", items: items, automatic: true)
        XCTAssertTrue(backend.items.isEmpty)
        XCTAssertTrue(try checked())
    }

    func testStaleForeignAndDeletedMeetings() async throws {
        let sync = service()
        var stale = items[0]
        stale.text = "Changed"
        _ = try await sync.export(meetingID: "m", items: [stale], automatic: false)
        doc.isAmbient = true
        try MeetingStore.saveTranscript(doc, in: dir)
        _ = try await sync.export(meetingID: "m", items: items, automatic: true)
        doc.isAmbient = false
        try MeetingStore.saveTranscript(doc, in: dir)
        let surface = try XCTUnwrap(MeetingAgentPanelStore.loadSurface(in: dir))
        _ = try MeetingAgentPanelStore.set(surface, in: dir, agent: "other")
        _ = try await sync.export(meetingID: "m", items: items, automatic: true)
        try FileManager.default.removeItem(at: dir)
        _ = try await sync.export(meetingID: "m", items: items, automatic: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
        XCTAssertTrue(backend.saved.isEmpty)
    }

    func testCorruptStateCannotReopenCompletedReminders() async throws {
        let sync = service()
        _ = try await sync.export(meetingID: "m", items: items, automatic: true)
        backend.items[items[0].id] = true
        try await sync.reconcile()
        let url = MeetingAgentPanelStore.stateURL(in: dir)
        let corrupt = Data(#"{"checks":42}"#.utf8)
        try corrupt.write(to: url)
        do { try await sync.reconcile(); XCTFail("Corrupt state") } catch {}
        XCTAssertEqual(try Data(contentsOf: url), corrupt)
        XCTAssertEqual(backend.writes, 0)
    }

    func testAllDayEventEndsAtNextLocalMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8)))
        let item = ListItem(text: "Workshop")
        let events = MeetingReminderExporter.eventDrafts(items: [item], meetingTitle: "", meetingDate: start,
            schedule: [item.id: .init(date: start, hasTime: false, duration: 0)], calendar: calendar)
        XCTAssertEqual(events.first?.end.timeIntervalSince(start), 23 * 3600)
    }
}
