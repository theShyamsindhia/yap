import EventKit
import Foundation

/// Only a name already identified as this Mac's user can opt an item into automatic export.
/// Never infer the owner from a first name, a substring, or an unassigned task.
enum BriefOwnership {
    static func myNames(in doc: MeetingTranscriptDocument, profile: String?) -> Set<String> {
        guard !doc.isAmbient else { return [] }
        let spoken = Set(doc.segments.filter { !$0.isPeerMuted && !$0.isProvisional }.map(\.speakerId))
        let speakers = doc.speakersResolved(localDeviceId: doc.collab?.localDeviceId)
        let mine = speakers.filter {
            ($0.isYou || (doc.collab == nil && $0.id == "YOU")) && spoken.contains($0.id)
                && doc.speakerMatchDecisions?[$0.id] != .unknown && doc.speakerSuggestions?[$0.id] == nil
        }
        guard !mine.isEmpty else { return [] }
        let ids = Set(mine.map(\.id))
        let others = Set(speakers.filter { !ids.contains($0.id) }
            .map { AgentItemID.normalize(doc.resolvedLabel(for: $0.id)) })
        let candidates = mine.map { doc.resolvedLabel(for: $0.id) } + [profile ?? ""]
        return Set(candidates.map(AgentItemID.normalize).filter {
            !$0.isEmpty && !others.contains($0) && !MeetingSpeaker.isUnnamedLabel($0) && !VibeAnalytics.isUnlabeledSpeakerName($0)
                && !MeetingBriefGenerator.isGenericSpeakerLabel($0)
        })
    }

    static func eligible(_ item: ChecklistItem, names: Set<String>) -> Bool {
        guard !item.checked, let owner = item.assignee else { return false }
        let name = AgentItemID.normalize(owner)
        return !name.isEmpty && !name.contains(",") && names.contains(name)
    }
}

/// Persist only the IDs of reminders created here and our last agreed completion bit.
/// Never take an EventKit identifier from an agent-writable meeting folder.
struct BriefReminderLink: Codable, Equatable, Sendable {
    let meetingID: String
    let itemID: String
    let ownerHash: String
    var localID: String
    var externalID: String?
    var completed: Bool
}

protocol BriefReminderBackend: AnyObject {
    var authorized: Bool { get }
    func create(_ drafts: [ReminderDraft]) throws -> [(local: String, external: String?)]
    func completion(for link: inout BriefReminderLink) -> Bool?
    func setCompleted(_ value: Bool, for link: BriefReminderLink) throws
}

private final class AppleBriefReminders: BriefReminderBackend {
    private lazy var store = EKEventStore()
    var authorized: Bool { EKEventStore.authorizationStatus(for: .reminder) == .fullAccess }

    func create(_ drafts: [ReminderDraft]) throws -> [(local: String, external: String?)] {
        guard let list = store.defaultCalendarForNewReminders() else {
            throw MeetingReminderExporter.ExportError(errorDescription: "Create a default list in Reminders first.")
        }
        let reminders = drafts.map { draft in
            let reminder = EKReminder(eventStore: store)
            reminder.title = draft.title
            reminder.notes = draft.notes
            reminder.calendar = list
            reminder.dueDateComponents = draft.due
            return reminder
        }
        do {
            for item in reminders { try store.save(item, commit: false) }
            try store.commit()
        } catch {
            store.reset() // Never commit part of a failed batch on the next save.
            throw error
        }
        return reminders.map { ($0.calendarItemIdentifier, $0.calendarItemExternalIdentifier) }
    }

    func completion(for link: inout BriefReminderLink) -> Bool? {
        var reminder = store.calendarItem(withIdentifier: link.localID) as? EKReminder
        // A full account resync can replace local IDs. Never fall back to matching titles.
        if reminder == nil, let external = link.externalID, !external.isEmpty {
            let hits = store.calendarItems(withExternalIdentifier: external).compactMap { $0 as? EKReminder }
            if hits.count == 1 { reminder = hits.first }
        }
        guard let reminder, !reminder.hasRecurrenceRules else { return nil }
        link.localID = reminder.calendarItemIdentifier
        link.externalID = reminder.calendarItemExternalIdentifier
        return reminder.isCompleted
    }

    func setCompleted(_ value: Bool, for link: BriefReminderLink) throws {
        guard let item = store.calendarItem(withIdentifier: link.localID) as? EKReminder,
              !item.hasRecurrenceRules else {
            throw MeetingReminderExporter.ExportError(errorDescription: "The linked reminder is unavailable.")
        }
        item.isCompleted = value
        do { try store.save(item, commit: true) } catch { store.reset(); throw error }
    }
}

/// Serializes button clicks, automatic exports and EventKit callbacks. There are no
/// suspension points between checking the ledger, committing and saving the links.
actor MeetingReminderSync {
    static let shared = MeetingReminderSync()
    private static let linksKey = "yap.brief.reminderLinks.v1"
    private let backend: BriefReminderBackend
    private let defaults: UserDefaults
    private let root: URL
    private let preferences: @Sendable () -> Config
    private var links: [String: BriefReminderLink]

    init(root: URL = MeetingStore.rootDirectory, suite: String? = nil,
         backend: BriefReminderBackend? = nil, preferences: @escaping @Sendable () -> Config = { Config.load() }) {
        let defaults = suite.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        self.defaults = defaults
        self.root = root
        self.preferences = preferences
        self.backend = backend ?? AppleBriefReminders()
        links = Self.savedLinks(defaults)
    }

    static func savedLinks(_ defaults: UserDefaults = .standard) -> [String: BriefReminderLink] {
        guard let data = defaults.data(forKey: linksKey) else { return [:] }
        return (try? JSONDecoder().decode([String: BriefReminderLink].self, from: data)) ?? [:]
    }

    private func persist() throws {
        defaults.set(try JSONEncoder().encode(links), forKey: Self.linksKey)
    }

    static func requestAccess() async throws {
        if EKEventStore.authorizationStatus(for: .reminder) == .fullAccess { return }
        guard try await EKEventStore().requestFullAccessToReminders() else { throw accessError }
    }

    private static var accessError: MeetingReminderExporter.ExportError {
        .init(errorDescription: "Allow Yap in System Settings → Privacy & Security → Reminders.")
    }

    private func actions(in dir: URL) throws -> [ChecklistItem] {
        guard let panel = try MeetingAgentPanelStore.readSurfaceStrict(in: dir)?.panels.first(where: {
            $0.id == MeetingBriefGenerator.panelId && $0.source?.agent == MeetingBriefGenerator.agentName
        }) else { return [] }
        for case .checklist(let list) in panel.blocks where list.id == MeetingBriefGenerator.actionsBlockId {
            return list.items
        }
        return []
    }

    private func directory(_ id: String) -> URL? {
        guard !id.isEmpty, id != ".", id != "..", !id.contains("/") else { return nil }
        let dir = MeetingStore.sessionDirectory(id: id, root: root)
        guard let record = MeetingStore.loadSummary(in: dir), record.id == id, !record.isAmbient,
              !record.isEncrypted, record.status == .completed else { return nil }
        return dir
    }

    /// The original generated items (or items explicitly selected in the UI)
    /// bound the export even if the panel changes while waiting for permission.
    func export(meetingID: String, items: [ChecklistItem], automatic: Bool) throws -> Int {
        guard let dir = directory(meetingID), let record = MeetingStore.loadSummary(in: dir) else { return 0 }
        let config = preferences()
        var names: Set<String> = []
        if automatic {
            guard config.meetingBrief && config.meetingAutoReminders,
                  let doc = MeetingStore.loadTranscript(in: dir), doc.id == meetingID else { return 0 }
            let profile = SpeakerVoiceprintStore.selfEntry(in: SpeakerVoiceprintStore.load(root: root))
            names = BriefOwnership.myNames(in: doc, profile: profile?.name)
        }
        let state = try MeetingAgentPanelStore.readStateStrict(in: dir)
        let pending = try actions(in: dir).filter { item in
            let key = MeetingReminderExporter.ledgerKey(meetingId: meetingID, itemId: item.id)
            guard links[key] == nil, AgentItemID.derive(from: item.text) == item.id,
                  !state.effectiveChecked(panelId: MeetingBriefGenerator.panelId, itemId: item.id, contentChecked: item.checked),
                  items.contains(where: { $0.id == item.id && $0.text == item.text &&
                      $0.assignee == item.assignee && $0.due == item.due && !$0.checked }) else { return false }
            return !automatic || BriefOwnership.eligible(item, names: names)
        }
        guard !pending.isEmpty else { return 0 }
        guard backend.authorized else { throw Self.accessError }
        let drafts = MeetingReminderExporter.drafts(
            items: pending, meetingTitle: record.title, meetingDate: record.createdDate,
            schedule: MeetingReminderExporter.BriefSchedule.load(in: dir)?.actions ?? [:])
        guard !drafts.isEmpty else { return 0 }
        let ids = try backend.create(drafts)

        for (draft, id) in zip(drafts, ids) {
            let key = MeetingReminderExporter.ledgerKey(meetingId: meetingID, itemId: draft.itemId)
            let owner = pending.first { $0.id == draft.itemId }?.assignee ?? ""
            links[key] = BriefReminderLink(meetingID: meetingID, itemID: draft.itemId,
                ownerHash: AgentItemID.derive(from: owner), localID: id.local, externalID: id.external, completed: false)
        }
        try persist()
        return ids.count
    }

    /// Three-way comparison of booleans. If both sides changed since the last
    /// successful sync they already agree. Imported changes don't fire user hooks.
    func reconcile(meetingID: String? = nil) throws {
        guard !links.isEmpty, preferences().meetingReminderSync else { return }
        guard backend.authorized else { throw Self.accessError }
        let original = links
        var issue: Error?
        let relevant = links.filter { meetingID == nil || $0.value.meetingID == meetingID }
        for (id, entries) in Dictionary(grouping: relevant, by: { $0.value.meetingID }) {
            guard preferences().meetingReminderSync else { break }
            let keys = entries.map(\.key)
            guard let dir = directory(id) else {
                if !FileManager.default.fileExists(atPath: MeetingStore.sessionDirectory(id: id, root: root).path) {
                    for key in keys { links.removeValue(forKey: key) }
                }
                continue
            }
            do {
                let current = try actions(in: dir)
                let state = try MeetingAgentPanelStore.readStateStrict(in: dir)
                for key in keys {
                    guard var link = links[key], let item = current.first(where: { $0.id == link.itemID }),
                          AgentItemID.derive(from: item.text) == item.id,
                          AgentItemID.derive(from: item.assignee ?? "") == link.ownerHash,
                          let remote = backend.completion(for: &link) else { continue }
                    let local = state.effectiveChecked(panelId: MeetingBriefGenerator.panelId,
                                                       itemId: item.id, contentChecked: item.checked)
                    if local != remote {
                        if local != link.completed {
                            do { try backend.setCompleted(local, for: link) }
                            catch { issue = error; continue }
                        } else {
                            try MeetingAgentPanelStore.updateState(in: dir) { latest in
                                // A new local edit during the lookup must survive.
                                guard latest.effectiveChecked(panelId: MeetingBriefGenerator.panelId,
                                    itemId: item.id, contentChecked: item.checked) == local else { return }
                                latest.setChecked(remote, panelId: MeetingBriefGenerator.panelId,
                                                  itemId: item.id, contentChecked: item.checked)
                            }
                        }
                    }
                    link.completed = local != link.completed ? local : remote
                    links[key] = link
                }
            } catch { issue = error }
        }
        if links != original { try persist() }
        if let issue { throw issue }
    }
}
