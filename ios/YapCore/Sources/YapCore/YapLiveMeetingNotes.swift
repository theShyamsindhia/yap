import Foundation

// The notes of the meeting being recorded: what the editor holds, and where it is saved.
//
// Two things went wrong with them in the live workspace before these existed. Privacy
// Lock hid the transcript and left the notes readable beside it. And notes typed in the
// half second before Stop were dropped: the editor saved on a delay, and by the time it
// came to save, the meeting was no longer the one being recorded.

/// What the live workspace's notes editor holds.
///
/// While Privacy Lock is on it is sealed: it holds nothing, takes nothing, and has nothing
/// to save. An empty editor is then never written over the notes it was not allowed to show.
public struct YapLiveMeetingNotesDraft: Equatable, Sendable {
    private var storage: String
    /// Privacy Lock is on: the notes are on the meeting, and not here.
    public private(set) var isSealed: Bool

    /// - Parameters:
    ///   - stored: the notes the meeting has.
    ///   - isLocked: Privacy Lock is on, so they are not read into the editor.
    public init(stored: String = "", isLocked: Bool = false) {
        storage = isLocked ? "" : stored
        isSealed = isLocked
    }

    /// The editor's text. Always empty while sealed, whatever is written to it.
    public var text: String {
        get { storage }
        set {
            guard !isSealed else { return }
            storage = newValue
        }
    }

    /// What to save on the meeting now. `nil` while sealed: there is nothing here that is
    /// the meeting's notes.
    public var textToSave: String? {
        isSealed ? nil : storage
    }

    /// Privacy Lock came on. Returns what was in the editor, to be saved first, and keeps
    /// none of it. `nil` when it was sealed already.
    public mutating func seal() -> String? {
        guard !isSealed else { return nil }
        let text = storage
        storage = ""
        isSealed = true
        return text
    }

    /// Privacy Lock went off: the notes are read from the meeting again.
    public mutating func unseal(stored: String) {
        isSealed = false
        storage = stored
    }

    /// The meeting's notes were changed from outside the editor (a timestamp from the
    /// action bar). Never over what is being typed, which is ahead of what is stored, and
    /// never into a sealed editor.
    public mutating func adopt(stored: String, isEditing: Bool) {
        guard !isSealed, !isEditing, storage != stored else { return }
        storage = stored
    }
}

public enum YapMeetingNotesSave {
    /// Puts `notes` on the meeting `id`, wherever it is kept: on the one being recorded
    /// when it is that one, and in the list of meetings either way. A meeting that has
    /// just been stopped is in the list and nowhere else, and its notes still land.
    ///
    /// - Returns: whether `meetings` changed and has to be written to the store.
    @discardableResult
    public static func apply(
        _ notes: String,
        toSessionID id: UUID,
        active: inout YapMeetingSession?,
        meetings: inout [YapMeetingSession]
    ) -> Bool {
        if active?.id == id, active?.notes != notes {
            active?.notes = notes
        }
        guard let index = meetings.firstIndex(where: { $0.id == id }), meetings[index].notes != notes else {
            return false
        }
        meetings[index].notes = notes
        return true
    }
}
