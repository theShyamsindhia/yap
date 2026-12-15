import XCTest

@testable import yap_helper

final class MeetingReminderExporterTests: XCTestCase {
    /// The system calendar: the date detector resolves phrases in the Mac's own time zone.
    private var cal: Calendar {
        var c = Calendar.current
        c.locale = Locale(identifier: "en_US")
        return c
    }

    private let now = Date()

    private func item(_ text: String, owner: String? = nil, due: String? = nil, id: String = "i1") -> ChecklistItem {
        ChecklistItem(id: id, text: text, assignee: owner, due: due)
    }

    func testDraftCarriesTitleOwnerAndMeetingContext() {
        let d = MeetingReminderExporter.drafts(
            items: [item("Send the deck to legal", owner: "Sam", due: "Thursday")],
            meetingTitle: "Launch plan", meetingDate: now, now: now, calendar: cal)
        XCTAssertEqual(d.count, 1)
        XCTAssertEqual(d[0].title, "Send the deck to legal")
        XCTAssertTrue(d[0].notes.contains("From Yap meeting: Launch plan"))
        XCTAssertTrue(d[0].notes.contains("Owner: Sam"))
        XCTAssertEqual(d[0].due?.weekday, nil, "date-only components")
        XCTAssertNotNil(d[0].due?.day)
    }

    func testRelativeDueIsAnUpcomingDay() throws {
        let due = try XCTUnwrap(
            MeetingReminderExporter.dueComponents("Thursday", meetingDate: now, now: now, calendar: cal))
        let date = try XCTUnwrap(cal.date(from: due))
        XCTAssertGreaterThanOrEqual(date, cal.startOfDay(for: now))
        XCTAssertEqual(cal.component(.weekday, from: date), 5, "Thursday")
    }

    func testTimeOfDayIsKeptOnlyWhenSaid() throws {
        let dayOnly = try XCTUnwrap(MeetingReminderExporter.resolve("Thursday", meetingDate: now, now: now, calendar: cal))
        XCTAssertFalse(dayOnly.hasTime)
        let timed = try XCTUnwrap(MeetingReminderExporter.resolve("Thursday 3pm", meetingDate: now, now: now, calendar: cal))
        XCTAssertTrue(timed.hasTime)
        XCTAssertEqual(cal.component(.hour, from: timed.date), 15)
        let range = try XCTUnwrap(MeetingReminderExporter.resolve("Friday 9am to 10am", meetingDate: now, now: now, calendar: cal))
        XCTAssertEqual(range.duration, 3600)
        let noon = try XCTUnwrap(MeetingReminderExporter.resolve("Friday at noon", meetingDate: now, now: now, calendar: cal))
        XCTAssertTrue(noon.hasTime, "an explicit noon is a time, the detector's bare-day default is not")
    }

    func testADayOfTheMonthIsNotMistakenForNoon() throws {
        // The 12th of next month is always ahead of today.
        let next = try XCTUnwrap(cal.date(byAdding: .month, value: 1, to: now))
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMMM"
        let month = f.string(from: next)
        for phrase in ["\(month) 12", "\(month.prefix(3)) 12", "12 \(month)"] {
            let r = try XCTUnwrap(
                MeetingReminderExporter.resolve(phrase, meetingDate: now, now: now, calendar: cal), phrase)
            XCTAssertFalse(r.hasTime, "\(phrase) is a day, not a time")
        }
        for phrase in ["Friday 12pm", "Friday at 12:00", "Friday 12 p.m."] {
            let r = try XCTUnwrap(
                MeetingReminderExporter.resolve(phrase, meetingDate: now, now: now, calendar: cal), phrase)
            XCTAssertTrue(r.hasTime, "\(phrase) says noon")
        }
    }

    func testStoredScheduleWinsOverTheClickTimePhrase() throws {
        let old = now.addingTimeInterval(-5 * 86_400)
        let stored = MeetingReminderExporter.ResolvedTime(date: old.addingTimeInterval(86_400), hasTime: false, duration: 0)
        let d = MeetingReminderExporter.drafts(
            items: [item("Book room", due: "Thursday")], meetingTitle: "M", meetingDate: old,
            schedule: ["i1": stored], now: now, calendar: cal)
        XCTAssertEqual(d[0].due.flatMap { cal.date(from: $0) }, cal.startOfDay(for: stored.date))
        XCTAssertFalse(d[0].notes.contains("Due:"))
    }

    func testNotesClipALongMeetingTitle() {
        let d = MeetingReminderExporter.drafts(
            items: [item("Task")], meetingTitle: String(repeating: "x", count: 5_000), meetingDate: nil, now: now, calendar: cal)
        XCTAssertLessThan(d[0].notes.count, 200)
    }

    func testReminderDueCarriesHourAndMinuteWhenATimeWasSaid() throws {
        let timed = try XCTUnwrap(MeetingReminderExporter.dueComponents("Thursday 3:30 PM", meetingDate: now, now: now, calendar: cal))
        XCTAssertEqual(timed.hour, 15)
        XCTAssertEqual(timed.minute, 30)
        let plain = try XCTUnwrap(MeetingReminderExporter.dueComponents("Thursday", meetingDate: now, now: now, calendar: cal))
        XCTAssertNil(plain.hour)
    }

    func testEventDraftsAreTimedOrAllDayAndSkipUnreadableDays() throws {
        func ev(_ t: String, _ d: String, _ id: String) -> ListItem { ListItem(id: id, text: t, detail: d) }
        let drafts = MeetingReminderExporter.eventDrafts(
            items: [ev("Pricing review", "Thursday 3pm", "a"), ev("Offsite", "Friday", "b"),
                    ev("Sync", "Friday 9am to 10am", "c"), ev("Someday", "whenever", "d")],
            meetingTitle: "Launch", meetingDate: now, now: now, calendar: cal)
        XCTAssertEqual(drafts.map(\.itemId), ["a", "b", "c"])
        XCTAssertFalse(drafts[0].allDay)
        XCTAssertEqual(drafts[0].end.timeIntervalSince(drafts[0].start), 30 * 60)
        XCTAssertTrue(drafts[1].allDay)
        XCTAssertEqual(drafts[2].end.timeIntervalSince(drafts[2].start), 3600)
        XCTAssertTrue(drafts[0].notes.contains("Launch"))
    }

    func testPhraseTable() {
        // (phrase, resolves, hasTime). English phrases: the date detector follows the system language.
        let rows: [(String, Bool, Bool)] = [
            ("Thursday", true, false), ("Thursday 3pm", true, true), ("Thursday at 3:30 PM", true, true),
            ("Thursday 3 p.m.", true, true), ("Wednesday morning", true, true), ("tomorrow", true, false),
            ("tomorrow at noon", true, true), ("next Monday", true, false), ("today", true, false),
            ("Friday 9am to 10am", true, true), ("5pm", true, true),
            ("", false, false), ("   ", false, false), ("before the launch", false, false), ("ASAP", false, false),
            ("whenever", false, false), ("yesterday", false, false), ("sometime soon", false, false),
        ]
        for (phrase, resolves, hasTime) in rows {
            let r = MeetingReminderExporter.resolve(phrase, meetingDate: now, now: now, calendar: cal)
            XCTAssertEqual(r != nil, resolves, "resolves: \(phrase)")
            if let r, resolves { XCTAssertEqual(r.hasTime, hasTime, "hasTime: \(phrase)") }
        }
    }

    func testMeetingAtMidnightBoundaryStillResolvesTomorrow() throws {
        // A meeting that ended just before midnight, exported just after it.
        let startOfToday = cal.startOfDay(for: now)
        let after = startOfToday.addingTimeInterval(10 * 60)
        let meeting = startOfToday.addingTimeInterval(-20 * 60)
        let r = try XCTUnwrap(MeetingReminderExporter.resolve("tomorrow", meetingDate: meeting, now: after, calendar: cal))
        XCTAssertGreaterThanOrEqual(r.date, startOfToday)
    }

    func testTimedReminderAndEventsNeverGetPastDates() {
        XCTAssertNil(MeetingReminderExporter.resolve("yesterday at 3pm", meetingDate: now, now: now, calendar: cal))
        XCTAssertTrue(MeetingReminderExporter.eventDrafts(
            items: [ListItem(id: "x", text: "Old sync", detail: "yesterday")], meetingTitle: "M", meetingDate: now, now: now, calendar: cal).isEmpty)
    }

    func testOldMeetingsKeepThePhraseInNotesInsteadOfGuessing() {
        let old = now.addingTimeInterval(-5 * 86_400)
        XCTAssertNil(MeetingReminderExporter.dueComponents("Thursday", meetingDate: old, now: now, calendar: cal))
        let d = MeetingReminderExporter.drafts(
            items: [item("Book room", due: "Thursday")], meetingTitle: "M", meetingDate: old, now: now, calendar: cal)
        XCTAssertNil(d[0].due)
        XCTAssertTrue(d[0].notes.contains("Due: Thursday"))
    }

    func testUnparseableOrMissingDueGivesNoDate() {
        XCTAssertNil(MeetingReminderExporter.dueComponents("", meetingDate: now, now: now, calendar: cal))
        XCTAssertNil(MeetingReminderExporter.dueComponents("whenever", meetingDate: now, now: now, calendar: cal))
        XCTAssertNil(MeetingReminderExporter.dueComponents("Thursday", meetingDate: nil, now: now, calendar: cal))
        XCTAssertNil(
            MeetingReminderExporter.dueComponents(String(repeating: "x", count: 200), meetingDate: now, now: now, calendar: cal))
    }

    func testDraftsSkipBlankTitlesAndCapTheBatch() {
        let items = (0..<40).map { item($0 == 0 ? "  " : "Task \($0)", id: "i\($0)") }
        let d = MeetingReminderExporter.drafts(items: items, meetingTitle: "M", meetingDate: now, now: now, calendar: cal)
        XCTAssertLessThanOrEqual(d.count, MeetingReminderExporter.maxItems)
        XCTAssertFalse(d.contains { $0.title.isEmpty })
    }

    func testLedgerPreventsDuplicatesAndIsBounded() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "yap.tests.reminders.\(UUID().uuidString)"))
        XCTAssertTrue(MeetingReminderExporter.exportedKeys(defaults: defaults).isEmpty)
        let key = MeetingReminderExporter.ledgerKey(meetingId: "m1", itemId: "i1")
        MeetingReminderExporter.record([key, key], defaults: defaults)
        XCTAssertEqual(MeetingReminderExporter.exportedKeys(defaults: defaults), [key])
        XCTAssertEqual(defaults.stringArray(forKey: "meetingRemindersExported"), [key], "stored once")
        MeetingReminderExporter.record((0..<2_500).map { "m/\($0)" }, defaults: defaults)
        XCTAssertLessThanOrEqual((defaults.stringArray(forKey: "meetingRemindersExported") ?? []).count, 2_000)
    }
}
