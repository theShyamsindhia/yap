import EventKit
import Foundation

/// One reminder to create from a brief action item.
struct ReminderDraft: Equatable, Sendable {
    var itemId: String
    var title: String
    var notes: String
    var due: DateComponents?
}

/// One calendar event to create from a brief event.
struct EventDraft: Equatable, Sendable {
    var itemId: String
    var title: String
    var notes: String
    var start: Date
    var end: Date
    var allDay: Bool
}

/// Sends the brief's action items to Apple Reminders, and its events to Calendar, on an explicit click. The pure parts
/// (drafts, due-date parsing, the already-exported ledger) are unit tested; `export` is the thin
/// EventKit layer.
enum MeetingReminderExporter {
    static let maxItems = 25
    /// "Thursday" only means something close to the meeting. For older meetings the phrase is kept
    /// in the reminder's notes instead of guessing a date.
    static let relativeDueWindow: TimeInterval = 36 * 3600

    struct ExportError: LocalizedError {
        let errorDescription: String?
    }

    // MARK: Drafts (pure)

    /// `schedule` holds the dates resolved when the brief was written (see `BriefSchedule`); an item
    /// missing from it falls back to resolving its phrase now, only close to the meeting.
    static func drafts(
        items: [ChecklistItem], meetingTitle: String, meetingDate: Date?, schedule: [String: ResolvedTime] = [:],
        now: Date = Date(), calendar: Calendar = .current
    ) -> [ReminderDraft] {
        items.prefix(maxItems).compactMap { item in
            let title = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            var notes = [noteHeader(meetingTitle)]
            if let who = item.assignee, !who.isEmpty { notes.append("Owner: \(who)") }
            let phrase = (item.due ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let due = (schedule[item.id] ?? resolve(phrase, meetingDate: meetingDate, now: now, calendar: calendar))
                .map { components(of: $0, calendar: calendar) }
            if !phrase.isEmpty, due == nil { notes.append("Due: \(phrase)") }
            return ReminderDraft(
                itemId: item.id, title: String(title.prefix(300)), notes: notes.joined(separator: "\n"), due: due)
        }
    }

    /// A day (and maybe a time) said in the meeting, resolved with the system's date detector so it
    /// follows the user's locale ("Thursday", "Thursday 3pm", "next Friday", "9am to 10am").
    struct ResolvedTime: Codable, Equatable, Sendable {
        var date: Date
        /// False when only a day was said (the detector fills in 12:00 for a bare day).
        var hasTime: Bool
        var duration: TimeInterval
    }

    /// True when the phrase contains a date the detector understands. Independent of when the
    /// meeting happened, so the brief can use it to tell scheduled events from plain tasks.
    static func isParseableDate(_ phrase: String) -> Bool {
        detect(phrase) != nil
    }

    /// Built once: constructing a detector is far costlier than a match, and a configured
    /// `NSDataDetector` is immutable and safe to share across threads.
    private static let dateDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)

    private static func detect(_ phrase: String) -> NSTextCheckingResult? {
        guard !phrase.isEmpty, phrase.count <= 80, let detector = dateDetector else { return nil }
        let match = detector.firstMatch(in: phrase, range: NSRange(phrase.startIndex..., in: phrase))
        return match?.date == nil ? nil : match
    }

    /// Relative phrases ("Thursday") are only resolved close to the meeting; older meetings keep
    /// the phrase in the notes instead of guessing.
    static func resolve(
        _ phrase: String, meetingDate: Date?, now: Date = Date(), calendar: Calendar = .current
    ) -> ResolvedTime? {
        guard let meetingDate, abs(now.timeIntervalSince(meetingDate)) <= relativeDueWindow,
            let match = detect(phrase), let date = match.date,
            date >= calendar.startOfDay(for: now)
        else { return nil }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let isNoonDefault = parts.hour == 12 && parts.minute == 0 && !saysNoon(phrase)
        return ResolvedTime(date: date, hasTime: !isNoonDefault, duration: match.duration)
    }

    /// An explicit noon ("noon", "12pm", "12:00", "12h00"), as opposed to the detector's bare-day
    /// default. A plain "12" is a day of the month ("Dec 12"), not a time.
    private static func saysNoon(_ phrase: String) -> Bool {
        phrase.range(
            of: #"(?i)\b(?:noon|midday)\b|\b12\s*(?:[:.h]\s*00\b|[ap]\.?\s?m\b)"#, options: .regularExpression) != nil
    }

    /// Reminder due components: date-only (all-day) unless a time was said.
    static func dueComponents(
        _ phrase: String, meetingDate: Date?, now: Date = Date(), calendar: Calendar = .current
    ) -> DateComponents? {
        resolve(phrase, meetingDate: meetingDate, now: now, calendar: calendar).map { components(of: $0, calendar: calendar) }
    }

    private static func components(of r: ResolvedTime, calendar: Calendar) -> DateComponents {
        calendar.dateComponents(
            r.hasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day], from: r.date)
    }

    private static func noteHeader(_ meetingTitle: String) -> String {
        let title = meetingTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return "From Yap meeting: \(title.isEmpty ? "Meeting" : String(title.prefix(120)))"
    }

    // MARK: Calendar events (pure)

    static let defaultEventMinutes: TimeInterval = 30

    static func eventDrafts(
        items: [ListItem], meetingTitle: String, meetingDate: Date?, schedule: [String: ResolvedTime] = [:],
        now: Date = Date(), calendar: Calendar = .current
    ) -> [EventDraft] {
        items.prefix(maxItems).compactMap { item in
            let title = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty,
                let r = schedule[item.id]
                    ?? resolve(item.detail ?? "", meetingDate: meetingDate, now: now, calendar: calendar)
            else { return nil }
            let length = r.duration > 0 ? r.duration : defaultEventMinutes * 60
            let start = r.hasTime ? r.date : calendar.startOfDay(for: r.date)
            return EventDraft(
                itemId: item.id, title: String(title.prefix(300)),
                notes: noteHeader(meetingTitle), start: start,
                end: r.hasTime ? start.addingTimeInterval(length) : start, allDay: !r.hasTime)
        }
    }

    // MARK: Ledger (so a second click never duplicates reminders)

    private static let ledgerKey = "meetingRemindersExported"
    private static let ledgerCap = 2_000

    static func exportedKeys(defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: ledgerKey) ?? [])
    }

    static func record(_ keys: [String], defaults: UserDefaults = .standard) {
        var all = defaults.stringArray(forKey: ledgerKey) ?? []
        var seen = Set(all)
        for key in keys where seen.insert(key).inserted { all.append(key) }
        defaults.set(Array(all.suffix(ledgerCap)), forKey: ledgerKey)
    }

    static func ledgerKey(meetingId: String, itemId: String) -> String { "\(meetingId)/\(itemId)" }

    // MARK: Schedule (dates resolved when the brief is written)

    /// "Thursday" and "tomorrow" only mean something relative to the meeting, so the brief resolves
    /// them as soon as the meeting ends and keeps the answer beside the panel. Exporting days
    /// later then uses the meeting's Thursday, not the one after the click.
    struct BriefSchedule: Codable, Equatable, Sendable {
        static let fileName = "brief_schedule.json"
        /// Keyed by checklist item id (action items) and list item id (events).
        var actions: [String: ResolvedTime] = [:]
        var events: [String: ResolvedTime] = [:]

        var isEmpty: Bool { actions.isEmpty && events.isEmpty }

        static func url(in dir: URL) -> URL { dir.appendingPathComponent(fileName) }

        static func load(in dir: URL) -> BriefSchedule? {
            guard let data = try? Data(contentsOf: url(in: dir)), data.count <= 64 * 1024 else { return nil }
            return try? JSONDecoder().decode(BriefSchedule.self, from: data)
        }

        /// Writes the schedule, or removes a stale one when nothing resolved.
        func write(in dir: URL) throws {
            if isEmpty {
                try? FileManager.default.removeItem(at: Self.url(in: dir))
                return
            }
            try JSONEncoder().encode(self).write(to: Self.url(in: dir), options: .atomic)
        }
    }

    static func schedule(
        for panel: AgentPanel, at time: Date = Date(), calendar: Calendar = .current
    ) -> BriefSchedule {
        var schedule = BriefSchedule()
        for block in panel.blocks {
            switch block {
            case .checklist(let b) where b.id == MeetingBriefGenerator.actionsBlockId:
                for item in b.items {
                    if let r = resolve(item.due ?? "", meetingDate: time, now: time, calendar: calendar) {
                        schedule.actions[item.id] = r
                    }
                }
            case .list(let b) where b.id == MeetingBriefGenerator.eventsBlockId:
                for item in b.items {
                    if let r = resolve(item.detail ?? "", meetingDate: time, now: time, calendar: calendar) {
                        schedule.events[item.id] = r
                    }
                }
            default:
                continue
            }
        }
        return schedule
    }

    // MARK: EventKit

    /// Creates the reminders in the user's default Reminders list. Throws a readable error when
    /// access is denied. Returns how many were saved.
    static func export(_ drafts: [ReminderDraft]) async throws -> Int {
        guard !drafts.isEmpty else { return 0 }
        let store = EKEventStore()
        let granted: Bool
        do {
            granted = try await store.requestFullAccessToReminders()
        } catch {
            throw ExportError(errorDescription: "Reminders access failed: \(error.localizedDescription)")
        }
        guard granted else {
            throw ExportError(
                errorDescription: "Allow Yap in System Settings > Privacy & Security > Reminders, then try again.")
        }
        guard let list = store.defaultCalendarForNewReminders() else {
            throw ExportError(errorDescription: "No default Reminders list. Create one in the Reminders app.")
        }
        for draft in drafts {
            let reminder = EKReminder(eventStore: store)
            reminder.title = draft.title
            reminder.notes = draft.notes
            reminder.calendar = list
            reminder.dueDateComponents = draft.due
            try store.save(reminder, commit: false)
        }
        try store.commit()
        return drafts.count
    }

    /// Creates the events in the user's default calendar. Write-only access: Yap can add events
    /// but never read the calendar. Returns how many were saved.
    static func exportEvents(_ drafts: [EventDraft]) async throws -> Int {
        guard !drafts.isEmpty else { return 0 }
        let store = EKEventStore()
        let granted: Bool
        do {
            granted = try await store.requestWriteOnlyAccessToEvents()
        } catch {
            throw ExportError(errorDescription: "Calendar access failed: \(error.localizedDescription)")
        }
        guard granted else {
            throw ExportError(
                errorDescription: "Allow Yap in System Settings > Privacy & Security > Calendars, then try again.")
        }
        guard let calendar = store.defaultCalendarForNewEvents else {
            throw ExportError(errorDescription: "No default calendar. Create one in the Calendar app.")
        }
        for draft in drafts {
            let event = EKEvent(eventStore: store)
            event.title = draft.title
            event.notes = draft.notes
            event.calendar = calendar
            event.isAllDay = draft.allDay
            event.startDate = draft.start
            event.endDate = draft.allDay ? draft.start : draft.end
            try store.save(event, span: .thisEvent, commit: false)
        }
        try store.commit()
        return drafts.count
    }
}
