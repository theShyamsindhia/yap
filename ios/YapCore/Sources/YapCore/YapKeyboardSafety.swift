import Foundation

// What keeps Yap Keyboard from changing text it has no business changing: Undo only ever
// removes what the keyboard itself just inserted, and a dictation that finished while the
// keyboard was away is only inserted where it was asked for. Pure logic, so it can be tested
// without a text field.

// MARK: - Undo

/// The text Yap Keyboard inserted, newest last, so Undo can take exactly that back out.
///
/// Remembering how many characters went in is not enough. By the time Undo is pressed the
/// cursor may have moved, the text may have been edited, or a different field may have
/// focus, and deleting "the last 40 characters" there would eat someone's words. So the
/// stack keeps the inserted text itself and checks it against what is in front of the
/// cursor before anything is deleted.
public struct YapKeyboardUndoStack: Equatable, Sendable {
    public static let limit = 20
    /// When the app only shows part of the text before the cursor, at least this much of it
    /// has to match the end of the insertion.
    public static let minimumPartialMatch = 8

    public private(set) var entries: [String] = []

    public init() {}

    public var canUndo: Bool {
        !entries.isEmpty
    }

    public mutating func record(_ inserted: String) {
        guard !inserted.isEmpty else { return }
        entries.append(inserted)
        if entries.count > Self.limit {
            entries.removeFirst(entries.count - Self.limit)
        }
    }

    public mutating func removeAll() {
        entries.removeAll()
    }

    /// Whether the newest insertion is still right in front of the cursor.
    public func isValid(contextBeforeInput: String?) -> Bool {
        guard let newest = entries.last else { return false }
        return Self.deleteCount(forInserted: newest, contextBeforeInput: contextBeforeInput) != nil
    }

    /// Forgets everything once the text in front of the cursor is no longer what the
    /// keyboard put there: the cursor moved, something was edited, or the field changed.
    /// Returns whether Undo is still on offer.
    @discardableResult
    public mutating func validate(contextBeforeInput: String?) -> Bool {
        guard canUndo else { return false }
        guard isValid(contextBeforeInput: contextBeforeInput) else {
            entries.removeAll()
            return false
        }
        return true
    }

    /// Takes the newest insertion off the stack and returns how many times to delete
    /// backward. Returns `nil`, and forgets everything, when that would no longer remove
    /// exactly what was inserted.
    public mutating func popForUndo(contextBeforeInput: String?) -> Int? {
        guard let newest = entries.last,
              let count = Self.deleteCount(forInserted: newest, contextBeforeInput: contextBeforeInput) else {
            entries.removeAll()
            return nil
        }
        entries.removeLast()
        return count
    }

    /// How many backward deletes remove `inserted`, or `nil` when the text before the cursor
    /// does not end with it.
    ///
    /// Apps do not always hand a keyboard everything before the cursor: a long dictation can
    /// reach further back than `documentContextBeforeInput` does. Then all of what is
    /// visible has to be the tail of the insertion.
    public static func deleteCount(forInserted inserted: String, contextBeforeInput: String?) -> Int? {
        guard !inserted.isEmpty, let context = contextBeforeInput, !context.isEmpty else { return nil }
        if context.hasSuffix(inserted) {
            return inserted.count
        }
        if context.count < inserted.count,
           context.count >= min(minimumPartialMatch, inserted.count),
           inserted.hasSuffix(context) {
            return inserted.count
        }
        return nil
    }
}

// MARK: - Where A Dictation Belongs

/// Which document, and where in it, Yap Keyboard was asked to dictate into.
///
/// The text before the cursor is kept as a hash only: enough to tell "the same place" from
/// "somewhere else" later, without storing what was written there.
public struct YapDocumentAnchor: Codable, Equatable, Sendable {
    /// How much of the text before the cursor goes into the fingerprint.
    public static let fingerprintLength = 64
    /// A fingerprint of fewer characters than this proves nothing: two empty message fields
    /// look the same.
    public static let minimumEvidenceLength = 12

    /// `UITextDocumentProxy.documentIdentifier`; a different field has a different one.
    public var documentID: String?
    /// Hash of the last `fingerprintLength` characters before the cursor.
    public var contextHash: String?
    /// How many characters went into `contextHash`.
    public var contextLength: Int
    public var anchoredAt: TimeInterval

    public init(documentID: UUID?, contextBeforeInput: String?, at date: Date = Date()) {
        self.documentID = documentID?.uuidString
        let tail = String((contextBeforeInput ?? "").suffix(Self.fingerprintLength))
        self.contextLength = tail.count
        self.contextHash = tail.isEmpty ? nil : Self.hash(tail)
        self.anchoredAt = date.timeIntervalSince1970
    }

    /// FNV-1a, 64-bit: stable between the keyboard's process launches, unlike `Hasher`.
    static func hash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    /// The same document, as far as iOS says.
    public func isSameDocument(as other: YapDocumentAnchor) -> Bool {
        guard let documentID, let otherID = other.documentID else { return false }
        return documentID == otherID
    }

    /// The same text in front of the cursor, and enough of it to mean something.
    public func hasSameContext(as other: YapDocumentAnchor) -> Bool {
        guard let contextHash, let otherHash = other.contextHash else { return false }
        return contextLength >= Self.minimumEvidenceLength
            && contextLength == other.contextLength
            && contextHash == otherHash
    }
}

public enum YapPendingDeliveryDecision: Equatable, Sendable {
    /// The cursor is where the dictation was asked for: insert it.
    case insert
    /// It might not be. Show "Dictation ready" with Insert and Discard.
    case askFirst(Reason)

    public enum Reason: String, Sendable {
        /// The text has been waiting for the keyboard for too long.
        case stale
        /// iOS says this is a different field.
        case documentChanged
        /// Nothing says it is the same field.
        case unverifiable
    }
}

/// Decides what happens to a finished dictation when Yap Keyboard is on screen to take it.
///
/// A dictation started in one field must never land in another one: a reply dictated for one
/// chat, inserted into a different one, is the worst thing this keyboard could do. So text
/// is only inserted by itself when it is certain that the cursor is where it was asked for.
public enum YapPendingDeliveryLogic {
    /// Text that has been ready for longer than this is never inserted without asking.
    public static let maximumResultAge: TimeInterval = 60

    /// - Parameters:
    ///   - anchor: where the dictation was asked for, or last confirmed (finishing it from
    ///     the keyboard confirms the field it is finished in). `nil` for a request made by
    ///     an older build.
    ///   - current: where the cursor is now.
    ///   - completedAt: when Yap finished the text.
    public static func decide(
        anchor: YapDocumentAnchor?,
        current: YapDocumentAnchor,
        completedAt: Date,
        now: Date = Date()
    ) -> YapPendingDeliveryDecision {
        if now.timeIntervalSince(completedAt) > maximumResultAge {
            return .askFirst(.stale)
        }
        guard let anchor else {
            return .askFirst(.unverifiable)
        }
        if anchor.isSameDocument(as: current) {
            return .insert
        }
        // The keyboard came back in a new process, or iOS gave the same field a new
        // identifier: the same text in front of the cursor is the evidence that is left.
        if anchor.hasSameContext(as: current) {
            return .insert
        }
        let bothKnown = anchor.documentID != nil && current.documentID != nil
        return .askFirst(bothKnown ? .documentChanged : .unverifiable)
    }
}

// MARK: - Setup

/// Written by Yap Keyboard each time it appears, so Yap can tell whether setup is done.
/// The keyboard can only write to the shared container with Full Access, so in practice
/// this exists only once Full Access has been allowed.
public struct YapKeyboardSetupStatus: Codable, Equatable, Sendable {
    public var hasFullAccess: Bool
    public var lastSeenAt: TimeInterval

    public init(hasFullAccess: Bool, lastSeenAt: Date = Date()) {
        self.hasFullAccess = hasFullAccess
        self.lastSeenAt = lastSeenAt.timeIntervalSince1970
    }
}

public enum YapKeyboardSetupState: Equatable, Sendable {
    /// Yap Keyboard is not in the list of keyboards.
    case notAdded
    /// It is in the list, but has not been seen with Full Access.
    case needsFullAccess
    case ready

    public var isReady: Bool {
        self == .ready
    }
}

public enum YapKeyboardSetupLogic {
    /// - Parameters:
    ///   - isEnabledInSettings: whether Yap Keyboard is among the keyboards switched on in
    ///     Settings; `nil` when iOS does not say.
    ///   - status: what the keyboard last reported.
    public static func state(isEnabledInSettings: Bool?, status: YapKeyboardSetupStatus?) -> YapKeyboardSetupState {
        // Removed again after it was set up.
        if isEnabledInSettings == false {
            return .notAdded
        }
        if status?.hasFullAccess == true {
            return .ready
        }
        return (isEnabledInSettings == true || status != nil) ? .needsFullAccess : .notAdded
    }
}

// MARK: - "Away From This Wi-Fi" Field

/// What to do with the text in Mac Sync's extra host field as it is being edited.
public enum YapExtraHostDraft {
    public enum Resolution: Equatable, Sendable {
        case save(host: String, port: Int)
        /// The field was emptied on purpose.
        case clear
        /// Half-typed or not an address: leave what is saved alone.
        case keep
    }

    /// - Parameter isFinal: the field was submitted or left. Only then does an empty field
    ///   clear the saved host; while typing, an empty field is just someone starting over.
    public static func resolve(
        draft: String,
        savedHost: String,
        savedPort: Int,
        isFinal: Bool
    ) -> Resolution {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return (isFinal && !savedHost.isEmpty) ? .clear : .keep
        }
        guard let endpoint = YapSyncEndpoint.parse(trimmed) else { return .keep }
        // Parsed with a different default, a port that was typed stays the same.
        let hasExplicitPort = YapSyncEndpoint.parse(trimmed, defaultPort: 1)?.port == endpoint.port
        let port: Int
        if hasExplicitPort {
            port = endpoint.port
        } else if endpoint.name == savedHost {
            // The same host again, shown without its port: keep the custom port it has.
            port = savedPort
        } else {
            port = YapPeerSyncConstants.defaultPort
        }
        if endpoint.name == savedHost, port == savedPort {
            return .keep
        }
        return .save(host: endpoint.name, port: port)
    }

    /// What the field shows for a saved host: the port too, when it is not the usual one.
    public static func display(host: String, port: Int) -> String {
        guard !host.isEmpty else { return "" }
        guard port != YapPeerSyncConstants.defaultPort else { return host }
        return host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }
}
