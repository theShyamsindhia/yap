import Foundation

// MARK: - Redaction

/// A value that holds typed text and must never print it.
///
/// Everything in the shadow buffer lives in RAM only. These types describe themselves by
/// counts alone, so a stray `print`, `dump`, string interpolation or failed assertion cannot
/// put what the user typed into a log.
public protocol YapRedactedDebugOutput: CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    var redactedSummary: String { get }
}

public extension YapRedactedDebugOutput {
    var description: String { redactedSummary }
    var debugDescription: String { redactedSummary }
    var customMirror: Mirror {
        Mirror(self, children: ["redacted": redactedSummary], displayStyle: .struct)
    }
}

// MARK: - Shadow and journal

/// One edit Yap made, kept until the host is seen to reflect it.
public struct ShadowOperation: Equatable, Sendable, YapRedactedDebugOutput {
    public enum OperationKind: String, Sendable {
        case insert
        case delete
        case replace
    }

    public var sequence: UInt64
    public var kind: OperationKind
    public var beforeTail: String
    public var afterTail: String
    public var inserted: String
    public var deleted: String
    public var cursorToken: UInt64
    public var timestamp: TimeInterval

    public init(
        sequence: UInt64,
        kind: OperationKind,
        beforeTail: String,
        afterTail: String,
        inserted: String,
        deleted: String,
        cursorToken: UInt64,
        timestamp: TimeInterval
    ) {
        self.sequence = sequence
        self.kind = kind
        self.beforeTail = beforeTail
        self.afterTail = afterTail
        self.inserted = inserted
        self.deleted = deleted
        self.cursorToken = cursorToken
        self.timestamp = timestamp
    }

    public var redactedSummary: String {
        "ShadowOperation(#\(sequence) \(kind.rawValue), +\(inserted.count) -\(deleted.count))"
    }
}

/// What Yap believes sits just before the cursor, from its own edits and the last host sync.
public struct YapTextShadow: Equatable, Sendable, YapRedactedDebugOutput {
    /// The tail never grows past this many grapheme clusters.
    public static let maxTailGraphemes = 64
    /// The journal never holds more than this many unconfirmed edits.
    public static let maxPendingOperations = 16

    /// The last grapheme clusters before the cursor.
    public var tail: String
    public var documentID: String?
    /// Bumped whenever the cursor moves or the shadow is rebuilt. A record made under an
    /// older token is stale.
    public var cursorToken: UInt64
    /// What the host should end with once it catches up. `nil` when nothing is pending.
    public var expectedProxyTail: String?
    public var pendingOperations: [ShadowOperation]
    public var lastHostSync: TimeInterval

    public init(
        tail: String = "",
        documentID: String? = nil,
        cursorToken: UInt64 = 0,
        expectedProxyTail: String? = nil,
        pendingOperations: [ShadowOperation] = [],
        lastHostSync: TimeInterval = 0
    ) {
        self.tail = tail
        self.documentID = documentID
        self.cursorToken = cursorToken
        self.expectedProxyTail = expectedProxyTail
        self.pendingOperations = pendingOperations
        self.lastHostSync = lastHostSync
    }

    public var redactedSummary: String {
        "YapTextShadow(tail: \(tail.count) graphemes, pending: \(pendingOperations.count), token: \(cursorToken))"
    }
}

// MARK: - Undo metadata

/// The automatic replacement the next Backspace may take back.
public struct LastAutoReplacement: Equatable, Sendable, YapRedactedDebugOutput {
    public enum ReplacementKind: String, Sendable {
        case correction
        case suggestion
        case textReplacement
    }

    public var original: String
    public var replacement: String
    /// What followed the replacement: `" "`, a punctuation mark, a newline, or nothing.
    public var triggerSuffix: String
    public var kind: ReplacementKind
    /// `replacement + triggerSuffix`. Both the shadow and the host must end with it.
    public var expectedTail: String
    public var documentID: String?
    public var cursorToken: UInt64
    public var timestamp: TimeInterval

    public init(
        original: String,
        replacement: String,
        triggerSuffix: String,
        kind: ReplacementKind,
        documentID: String?,
        cursorToken: UInt64,
        timestamp: TimeInterval
    ) {
        self.original = original
        self.replacement = replacement
        self.triggerSuffix = triggerSuffix
        self.kind = kind
        self.expectedTail = replacement + triggerSuffix
        self.documentID = documentID
        self.cursorToken = cursorToken
        self.timestamp = timestamp
    }

    public var redactedSummary: String {
        "LastAutoReplacement(\(kind.rawValue), \(original.count) -> \(replacement.count) graphemes)"
    }
}

/// A trailing space that went in together with a word Yap chose: a tapped suggestion, or a
/// correction or text replacement made on Space. The next punctuation mark may take it away.
public struct AutoSpaceMetadata: Equatable, Sendable, YapRedactedDebugOutput {
    public var active: Bool
    /// The word that was inserted plus the space. Both the shadow and the host must end with
    /// it before the space is deleted.
    public var expectedTail: String
    /// The user pressed Space for it, and a correction or text replacement went in with that
    /// space. `false` for the space a tapped suggestion adds on its own.
    public var typedByHand: Bool
    public var documentID: String?
    public var cursorToken: UInt64

    public init(
        active: Bool,
        expectedTail: String,
        typedByHand: Bool = false,
        documentID: String?,
        cursorToken: UInt64
    ) {
        self.active = active
        self.expectedTail = expectedTail
        self.typedByHand = typedByHand
        self.documentID = documentID
        self.cursorToken = cursorToken
    }

    public static let inactive = AutoSpaceMetadata(
        active: false, expectedTail: "", documentID: nil, cursorToken: 0
    )

    public var redactedSummary: String {
        "AutoSpaceMetadata(active: \(active))"
    }
}

/// A full stop made from two spaces, which the next Backspace turns back into one space.
public struct AutoPeriodUndo: Equatable, Sendable, YapRedactedDebugOutput {
    /// Ends with `". "`.
    public var expectedTail: String
    /// How many trailing grapheme clusters the undo removes.
    public var deleteCount: Int
    /// What the undo leaves in their place: one ordinary space.
    public var restoredText: String
    public var documentID: String?
    public var cursorToken: UInt64
    public var timestamp: TimeInterval

    public init(
        expectedTail: String,
        deleteCount: Int = 2,
        restoredText: String = " ",
        documentID: String?,
        cursorToken: UInt64,
        timestamp: TimeInterval
    ) {
        self.expectedTail = expectedTail
        self.deleteCount = deleteCount
        self.restoredText = restoredText
        self.documentID = documentID
        self.cursorToken = cursorToken
        self.timestamp = timestamp
    }

    public var redactedSummary: String { "AutoPeriodUndo(delete: \(deleteCount))" }
}

/// An em dash made from two hyphens, which the next Backspace turns back into `--`.
public struct SmartDashUndo: Equatable, Sendable, YapRedactedDebugOutput {
    /// Ends with `"—"`.
    public var expectedTail: String
    public var deleteCount: Int
    public var restoredText: String
    public var documentID: String?
    public var cursorToken: UInt64
    public var timestamp: TimeInterval

    public init(
        expectedTail: String,
        deleteCount: Int = 1,
        restoredText: String = "--",
        documentID: String?,
        cursorToken: UInt64,
        timestamp: TimeInterval
    ) {
        self.expectedTail = expectedTail
        self.deleteCount = deleteCount
        self.restoredText = restoredText
        self.documentID = documentID
        self.cursorToken = cursorToken
        self.timestamp = timestamp
    }

    public var redactedSummary: String { "SmartDashUndo(delete: \(deleteCount))" }
}

// MARK: - Reconciliation results

/// How the host's reported context relates to the shadow.
public enum YapShadowHostRelation: String, Sendable {
    /// The host ends with the shadow tail.
    case confirmed
    /// The host shows a shorter window that agrees with the shadow tail.
    case truncated
    /// The host shows a state from before one of Yap's pending edits.
    case lagging
    /// The host shows something no pending edit explains.
    case contradictory
    /// The host reports no context, or an empty one, while the document has text.
    case unobservable
    /// The host reports an empty document.
    case emptyDocument
}

/// The text before the cursor that typing decisions should use.
public struct YapEffectiveContext: Equatable, Sendable, YapRedactedDebugOutput {
    public enum Source: String, Sendable {
        case host
        case shadow
        /// Nothing is known: no host context and no shadow for this document and cursor.
        case unknown
    }

    public var text: String
    public var source: Source
    /// The first character of `text` is the first character of the field.
    public var startsAtFieldStart: Bool
    public var relation: YapShadowHostRelation

    public init(
        text: String,
        source: Source,
        startsAtFieldStart: Bool,
        relation: YapShadowHostRelation
    ) {
        self.text = text
        self.source = source
        self.startsAtFieldStart = startsAtFieldStart
        self.relation = relation
    }

    /// The cursor is known to sit at the very start of the field.
    public var isFieldStart: Bool {
        text.isEmpty && startsAtFieldStart
    }

    public var redactedSummary: String {
        "YapEffectiveContext(\(source.rawValue), \(relation.rawValue), \(text.count) graphemes)"
    }
}

/// What a reconciliation pass did.
public enum YapShadowReconcileOutcome: Equatable, Sendable {
    /// The host reflects every edit. Nothing is pending.
    case inSync
    /// The host is behind. Run another pass on the next run loop, and again after the idle
    /// interval.
    case lagging(retry: Int)
    /// The host reports no context, or an empty one, while the document has text. The shadow
    /// is kept as it is.
    case unobservable
    /// The shadow was thrown away and rebuilt from the host. Undo records are gone.
    case rebuiltFromHost
    /// The host reports an empty field. The shadow now sits at the field start.
    case fieldReset
    /// The field is secure or restricted: nothing is shadowed.
    case disabled

    /// Whatever the keyboard remembered about its last edit no longer holds.
    public var invalidatedRecords: Bool {
        self == .rebuiltFromHost || self == .fieldReset
    }
}

/// Whether a destructive edit may delete an expected tail.
public enum YapTailVerification: String, Sendable {
    /// The shadow ends with the expected tail, and the host reports that it does too.
    case verified
    /// The shadow ends with it, but the host does not show it: the host is behind, reports no
    /// context, shows a window too short to hold it, or shows something unexplained while
    /// edits are pending. Nothing may be deleted on the shadow's word alone.
    case awaitingHost
    /// The tail is not there, or the record belongs to another document or cursor position.
    case mismatch

    /// The exact tail may be deleted: an autocorrection, a text replacement, a double-space
    /// full stop, a smart dash, an eaten space or a Backspace undo may go ahead.
    ///
    /// Only a tail the host itself shows qualifies. A host that drops an insert without saying
    /// so (a full field, a field that filters its input) looks exactly like one that is a
    /// callback behind, so the shadow's own journal is never enough to delete on.
    public var allowsDestructiveEdit: Bool {
        self == .verified
    }
}

// MARK: - Engine

/// The shadow buffer and its reconciliation with the host (spec section 3.5).
///
/// WhatsApp, Safari and web views report `documentContextBeforeInput` late, as `nil`, or cut
/// short. Every edit Yap makes is applied here at once and journalled, so the next key press
/// decides from what was actually typed, and the host is compared against the journal when it
/// calls back.
public struct YapTextShadowEngine: Sendable {
    /// Reconcile once this long has passed without an edit.
    public static let idleReconcileInterval: TimeInterval = 0.350
    /// A host that shows an earlier state of Yap's own edits is not held against the shadow
    /// until it has had this long to catch up. The grace only delays a rebuild: it never
    /// lets anything be deleted before the host shows it.
    public static let laggingHostGrace: TimeInterval = 0.350
    /// A mismatch that survives this many retries rebuilds the shadow from the host.
    public static let maxMismatchRetries = 2

    public private(set) var shadow = YapTextShadow()
    /// False in a secure or restricted field, where nothing typed is held.
    public private(set) var isEnabled = true
    /// The first character of the tail is the first character of the field.
    public private(set) var tailStartsAtFieldStart = false
    public private(set) var mismatchRetries = 0

    public var lastAutoReplacement: LastAutoReplacement?
    public var autoSpace = AutoSpaceMetadata.inactive
    public var autoPeriodUndo: AutoPeriodUndo?
    public var smartDashUndo: SmartDashUndo?

    /// The tail rests on something: a host sync or an edit of Yap's own.
    public private(set) var hasBasis = false
    private var nextSequence: UInt64 = 1

    public init() {}

    // MARK: Lifecycle

    /// Forgets everything: the tail, the journal and every undo record. Called when the
    /// keyboard disappears, the document changes, or the field turns out to be restricted.
    public mutating func wipe() {
        let token = shadow.cursorToken &+ 1
        shadow = YapTextShadow(cursorToken: token)
        tailStartsAtFieldStart = false
        hasBasis = false
        mismatchRetries = 0
        invalidateTransientRecords()
    }

    /// Starts over for a document. `enabled` is false in a secure or restricted field.
    public mutating func beginDocument(id: String?, enabled: Bool) {
        wipe()
        shadow.documentID = id
        isEnabled = enabled
    }

    /// Drops the undo and auto-space records, leaving the tail alone.
    public mutating func invalidateTransientRecords() {
        lastAutoReplacement = nil
        autoSpace = .inactive
        autoPeriodUndo = nil
        smartDashUndo = nil
    }

    /// Whether a record made under `documentID` and `cursorToken` still belongs to this
    /// document and cursor position.
    public func isCurrent(documentID: String?, cursorToken: UInt64) -> Bool {
        isEnabled && documentID == shadow.documentID && cursorToken == shadow.cursorToken
    }

    // MARK: Local edits

    /// Yap inserted `text` at the cursor.
    public mutating func recordInsert(_ text: String, now: TimeInterval) {
        guard isEnabled, !text.isEmpty else { return }
        let before = shadow.tail
        shadow.tail += text
        journal(.insert, before: before, inserted: text, deleted: "", now: now)
    }

    /// Yap deleted `count` grapheme clusters before the cursor. Returns the part of them the
    /// shadow knew.
    @discardableResult
    public mutating func recordDelete(graphemes count: Int, now: TimeInterval) -> String {
        guard isEnabled, count > 0 else { return "" }
        let before = shadow.tail
        let removed = YapTextClass.tail(before, graphemes: count)
        shadow.tail.removeLast(removed.count)
        journal(.delete, before: before, inserted: "", deleted: removed, now: now)
        return removed
    }

    /// Yap deleted `count` grapheme clusters and inserted `text` in their place, as one edit.
    public mutating func recordReplace(deleting count: Int, inserting text: String, now: TimeInterval) {
        guard isEnabled else { return }
        let before = shadow.tail
        let removed = YapTextClass.tail(before, graphemes: max(0, count))
        shadow.tail.removeLast(removed.count)
        shadow.tail += text
        journal(.replace, before: before, inserted: text, deleted: removed, now: now)
    }

    /// The cursor moved. What came before it is no longer known.
    public mutating func recordCursorMove() {
        guard isEnabled else { return }
        shadow.tail = ""
        shadow.pendingOperations = []
        shadow.expectedProxyTail = nil
        shadow.cursorToken &+= 1
        tailStartsAtFieldStart = false
        hasBasis = false
        mismatchRetries = 0
        invalidateTransientRecords()
    }

    private mutating func journal(
        _ kind: ShadowOperation.OperationKind,
        before: String,
        inserted: String,
        deleted: String,
        now: TimeInterval
    ) {
        if shadow.tail.count > YapTextShadow.maxTailGraphemes {
            shadow.tail = YapTextClass.tail(shadow.tail, graphemes: YapTextShadow.maxTailGraphemes)
            tailStartsAtFieldStart = false
        }
        shadow.pendingOperations.append(ShadowOperation(
            sequence: nextSequence,
            kind: kind,
            beforeTail: before,
            afterTail: shadow.tail,
            inserted: inserted,
            deleted: deleted,
            cursorToken: shadow.cursorToken,
            timestamp: now
        ))
        nextSequence &+= 1
        if shadow.pendingOperations.count > YapTextShadow.maxPendingOperations {
            shadow.pendingOperations.removeFirst(
                shadow.pendingOperations.count - YapTextShadow.maxPendingOperations
            )
        }
        shadow.expectedProxyTail = shadow.tail
        hasBasis = true
    }

    // MARK: Host comparison

    private enum Match {
        /// The host shows the current state. `strong` when it ends with the whole tail.
        case confirmed(strong: Bool)
        /// The host shows a window shorter than the tail. The tail ends the way the window
        /// does, and so does the tail as it was before pending operation `firstUnconfirmed`
        /// finished: the window cannot tell which of them it is showing.
        case ambiguousWindow(firstUnconfirmed: Int)
        /// The host shows the state after pending operation `index`, or before the first one
        /// when `index` is -1. `firstUnconfirmedAt` is when the oldest edit it does not show
        /// yet was made.
        case stale(index: Int, firstUnconfirmedAt: TimeInterval)
        case contradictory
        case unobservable
        case emptyDocument
    }

    /// The tail of state `stateIndex` in the virtual sequence `[beforeFirst, after0, after1, ...]`.
    /// When `pending` is empty, `stateIndex == 0` returns `shadow.tail`.
    @inline(__always)
    private func journalState(at stateIndex: Int, pending: [ShadowOperation]) -> String {
        if pending.isEmpty { return shadow.tail }
        return stateIndex == 0 ? pending[0].beforeTail : pending[stateIndex - 1].afterTail
    }

    private func match(proxyBefore: String?, hasText: Bool) -> Match {
        let pending = shadow.pendingOperations
        // `nil` alone never means an empty document.
        if proxyBefore == nil, hasText { return .unobservable }
        let proxy = proxyBefore ?? ""
        if proxy.isEmpty, !hasText, pending.isEmpty || shadow.tail.isEmpty {
            return .emptyDocument
        }

        // Safari, web views and Notes report an empty context at a line or sentence break
        // while the document still has text. That is a window too short to show anything: it
        // neither confirms the tail nor contradicts it. Only an empty context together with
        // `hasText == false` is an empty field.
        if proxy.isEmpty, hasText, !shadow.tail.isEmpty {
            return .unobservable
        }

        // Zero-allocation fast path when no edits are pending (common steady state).
        if pending.isEmpty {
            if YapTextClass.ends(proxy, with: shadow.tail) {
                return .confirmed(strong: true)
            }
            if !proxy.isEmpty, shadow.tail.hasSuffix(proxy) {
                return .confirmed(strong: false)
            }
            return .contradictory
        }

        // Virtual sequence of journal states, oldest first:
        // state 0 = pending[0].beforeTail, state i = pending[i - 1].afterTail, state `last` = current tail.
        let stateCount = pending.count + 1
        let last = stateCount - 1

        func stale(firstUnconfirmed: Int) -> Match {
            .stale(index: firstUnconfirmed - 1, firstUnconfirmedAt: pending[firstUnconfirmed].timestamp)
        }

        // The host ends with a journal state. The longest such state is the most specific:
        // "aaa" then a delete leaves "aa", and a host still showing "aaa" is behind, not current.
        var best: (firstUnconfirmed: Int, length: Int)?
        var hasReplaceOps = false
        for index in 0..<stateCount {
            if index < pending.count,
               pending[index].kind == .replace,
               !pending[index].deleted.isEmpty,
               !pending[index].inserted.isEmpty {
                hasReplaceOps = true
            }
            let state = journalState(at: index, pending: pending)
            // An empty state fits any host, so an earlier one only counts when the host is
            // empty too. The current one counts always: nothing is known, and the host is adopted.
            if state.isEmpty, index != last, !proxy.isEmpty { continue }
            guard YapTextClass.ends(proxy, with: state) else { continue }
            let length = state.count
            if best == nil || length >= best!.length {
                best = (index, length)
            }
        }
        // A replacement the host took half of. Only scanned when a replace op exists.
        if hasReplaceOps {
            for index in pending.indices {
                let operation = pending[index]
                guard operation.kind == .replace, !operation.deleted.isEmpty, !operation.inserted.isEmpty else {
                    continue
                }
                let halfTail = operation.beforeTail.dropLast(operation.deleted.count)
                if halfTail.isEmpty, !proxy.isEmpty { continue }
                guard halfTail.isEmpty || proxy.hasSuffix(halfTail) else { continue }
                let length = halfTail.count
                if best == nil || length > best!.length {
                    best = (index, length)
                }
            }
        }
        if let best {
            if best.firstUnconfirmed == last { return .confirmed(strong: true) }
            return stale(firstUnconfirmed: best.firstUnconfirmed)
        }

        // The host shows a window shorter than the tail that agrees with it.
        if !proxy.isEmpty {
            var oldestEarlier: Int?
            var newestEarlier: Int?
            func noteEarlier(_ opIndex: Int) {
                if oldestEarlier == nil || opIndex < oldestEarlier! { oldestEarlier = opIndex }
                if newestEarlier == nil || opIndex > newestEarlier! { newestEarlier = opIndex }
            }
            for index in 0..<last {
                if journalState(at: index, pending: pending).hasSuffix(proxy) {
                    noteEarlier(index)
                }
            }
            if hasReplaceOps {
                for index in pending.indices {
                    let operation = pending[index]
                    guard operation.kind == .replace, !operation.deleted.isEmpty, !operation.inserted.isEmpty else {
                        continue
                    }
                    let halfTail = operation.beforeTail.dropLast(operation.deleted.count)
                    if halfTail.hasSuffix(proxy) {
                        noteEarlier(index)
                    }
                }
            }

            if journalState(at: last, pending: pending).hasSuffix(proxy) {
                // "xxteh" then " teh" typed into a full field: a window of "teh" is what the
                // host shows whether the second word arrived or not.
                if let oldest = oldestEarlier { return .ambiguousWindow(firstUnconfirmed: oldest) }
                return .confirmed(strong: false)
            }
            if let newest = newestEarlier { return stale(firstUnconfirmed: newest) }
        }
        return .contradictory
    }

    /// The text before the cursor as the shadow alone has it, without asking the host.
    ///
    /// For the letter in the middle of a word, typed straight after the host was seen to
    /// agree with the shadow: nothing about that letter needs the host, and every read of
    /// it is time between the tap and the character. Nothing may be deleted on this: a
    /// destructive edit still goes through `verifyTail`, which asks the host itself.
    ///
    /// Reported as `.lagging`: what the shadow holds beyond the last host sync is its own
    /// edits, which the host has not been seen to show.
    public var localContext: YapEffectiveContext {
        YapEffectiveContext(
            text: shadow.tail,
            source: .shadow,
            startsAtFieldStart: tailStartsAtFieldStart,
            relation: .lagging
        )
    }

    /// The text before the cursor to decide from, given what the host reports right now.
    ///
    /// The host is used when it ends with the shadow tail. When it shows an earlier state of
    /// Yap's own edits the shadow is used. A `nil` or empty context falls back to the shadow
    /// only for the same document and cursor position, and is never read as an empty document
    /// while `hasText` is true.
    public func effectiveContextBefore(
        proxyBefore: String?,
        hasText: Bool,
        documentID: String?,
        proxyAfter: String? = nil
    ) -> YapEffectiveContext {
        let hasTextAfter = !(proxyAfter ?? "").isEmpty

        func hostOnly() -> YapEffectiveContext {
            if let proxyBefore, !proxyBefore.isEmpty {
                return YapEffectiveContext(
                    text: proxyBefore, source: .host, startsAtFieldStart: false, relation: .confirmed
                )
            }
            if !hasText {
                return YapEffectiveContext(
                    text: "", source: .host, startsAtFieldStart: true, relation: .emptyDocument
                )
            }
            // An explicit empty context with text after it is the cursor at the very start.
            if proxyBefore != nil, hasTextAfter {
                return YapEffectiveContext(
                    text: "", source: .host, startsAtFieldStart: true, relation: .confirmed
                )
            }
            return YapEffectiveContext(
                text: "", source: .unknown, startsAtFieldStart: false, relation: .unobservable
            )
        }

        func shadowOnly(_ relation: YapShadowHostRelation) -> YapEffectiveContext {
            YapEffectiveContext(
                text: shadow.tail,
                source: .shadow,
                startsAtFieldStart: tailStartsAtFieldStart,
                relation: relation
            )
        }

        guard isEnabled, documentID == shadow.documentID else { return hostOnly() }

        switch match(proxyBefore: proxyBefore, hasText: hasText) {
        case .emptyDocument:
            return YapEffectiveContext(
                text: "", source: .host, startsAtFieldStart: true, relation: .emptyDocument
            )
        case .confirmed(strong: true):
            let proxy = proxyBefore ?? ""
            if proxy.isEmpty {
                return YapEffectiveContext(
                    text: "",
                    source: .host,
                    startsAtFieldStart: tailStartsAtFieldStart || hasTextAfter || !hasText,
                    relation: .confirmed
                )
            }
            return YapEffectiveContext(
                text: proxy,
                source: .host,
                startsAtFieldStart: tailStartsAtFieldStart && proxy == shadow.tail,
                relation: .confirmed
            )
        case .confirmed(strong: false), .ambiguousWindow:
            return shadowOnly(.truncated)
        case .stale:
            return shadowOnly(.lagging)
        case .contradictory:
            // With nothing pending there is no lag to explain it: the host changed on its own.
            return shadow.pendingOperations.isEmpty ? hostOnly() : shadowOnly(.contradictory)
        case .unobservable:
            return hasBasis ? shadowOnly(.unobservable) : hostOnly()
        }
    }

    /// Compares the host with the journal after a host callback or an idle interval.
    ///
    /// A host that is one callback behind is accepted. A mismatch that survives two retries
    /// drops the pending edits and every undo record, and rebuilds the shadow from the host.
    @discardableResult
    public mutating func reconcile(
        proxyBefore: String?,
        hasText: Bool,
        documentID: String?,
        proxyAfter: String? = nil,
        now: TimeInterval
    ) -> YapShadowReconcileOutcome {
        guard isEnabled else { return .disabled }
        if documentID != shadow.documentID {
            wipe()
            shadow.documentID = documentID
            adoptHost(proxyBefore: proxyBefore, hasText: hasText, proxyAfter: proxyAfter, now: now)
            return .rebuiltFromHost
        }

        switch match(proxyBefore: proxyBefore, hasText: hasText) {
        case .emptyDocument:
            let changed = !shadow.tail.isEmpty || !tailStartsAtFieldStart
            if !shadow.tail.isEmpty {
                shadow.cursorToken &+= 1
                invalidateTransientRecords()
            }
            shadow.tail = ""
            shadow.pendingOperations = []
            shadow.expectedProxyTail = nil
            shadow.lastHostSync = now
            tailStartsAtFieldStart = true
            hasBasis = true
            mismatchRetries = 0
            return changed ? .fieldReset : .inSync

        case .confirmed(let strong):
            let proxy = proxyBefore ?? ""
            if strong {
                if proxy.isEmpty {
                    // The cursor is at the very start when text follows it.
                    if !(proxyAfter ?? "").isEmpty { tailStartsAtFieldStart = true }
                } else if proxy.count > shadow.tail.count {
                    shadow.tail = YapTextClass.tail(proxy, graphemes: YapTextShadow.maxTailGraphemes)
                    tailStartsAtFieldStart = false
                }
            }
            shadow.pendingOperations = []
            shadow.expectedProxyTail = nil
            shadow.lastHostSync = now
            hasBasis = true
            mismatchRetries = 0
            return .inSync

        case .ambiguousWindow(let firstUnconfirmed):
            // The window agrees with the tail, and just as well with the tail before some of
            // the pending edits. The edits it cannot tell apart stay in the journal, so
            // nothing is deleted on their word until the host shows more.
            shadow.pendingOperations.removeFirst(firstUnconfirmed)
            shadow.lastHostSync = now
            return .lagging(retry: mismatchRetries)

        case .stale(let index, let firstUnconfirmedAt):
            if index >= 0 {
                // The host caught up part of the way: those edits are confirmed.
                shadow.pendingOperations.removeFirst(index + 1)
                shadow.lastHostSync = now
                mismatchRetries = 0
                return .lagging(retry: 0)
            }
            // A host gets the grace period to show an edit before it counts as a mismatch.
            if now - firstUnconfirmedAt >= Self.laggingHostGrace {
                mismatchRetries += 1
            }
            if mismatchRetries > Self.maxMismatchRetries {
                rebuild(proxyBefore: proxyBefore, hasText: hasText, proxyAfter: proxyAfter, now: now)
                return .rebuiltFromHost
            }
            return .lagging(retry: mismatchRetries)

        case .contradictory:
            if shadow.pendingOperations.isEmpty {
                rebuild(proxyBefore: proxyBefore, hasText: hasText, proxyAfter: proxyAfter, now: now)
                return .rebuiltFromHost
            }
            mismatchRetries += 1
            if mismatchRetries > Self.maxMismatchRetries {
                rebuild(proxyBefore: proxyBefore, hasText: hasText, proxyAfter: proxyAfter, now: now)
                return .rebuiltFromHost
            }
            return .lagging(retry: mismatchRetries)

        case .unobservable:
            return .unobservable
        }
    }

    private mutating func rebuild(
        proxyBefore: String?,
        hasText: Bool,
        proxyAfter: String?,
        now: TimeInterval
    ) {
        shadow.cursorToken &+= 1
        invalidateTransientRecords()
        adoptHost(proxyBefore: proxyBefore, hasText: hasText, proxyAfter: proxyAfter, now: now)
    }

    private mutating func adoptHost(
        proxyBefore: String?,
        hasText: Bool,
        proxyAfter: String?,
        now: TimeInterval
    ) {
        let host = proxyBefore ?? ""
        shadow.tail = YapTextClass.tail(host, graphemes: YapTextShadow.maxTailGraphemes)
        shadow.pendingOperations = []
        shadow.expectedProxyTail = nil
        shadow.lastHostSync = now
        // Only an empty document, or an explicit empty context with text after it, is a
        // known field start.
        tailStartsAtFieldStart = host.isEmpty && (!hasText || (proxyBefore != nil && !(proxyAfter ?? "").isEmpty))
        hasBasis = proxyBefore != nil || !hasText
        mismatchRetries = 0
    }

    // MARK: Destructive-edit guard

    /// Whether `expected` may be deleted from before the cursor.
    ///
    /// The shadow must end with it, under the same document and cursor token, and the host
    /// must show the current tail: the journal is consulted first, and the host's own text
    /// second. A host that is behind, shows a pending edit half done, reports `nil` or an
    /// empty context, or shows a window shorter than the tail has not confirmed it, however
    /// recently the edit was made.
    ///
    /// The host ending with `expected` is not enough by itself. Text from before a pending
    /// edit can end the same way: "xxteh" in a full field after " teh" was typed and dropped,
    /// or "see the " after a replacement by "the " was dropped. Deleting on that match takes
    /// the user's earlier text, so a host that shows an earlier state is never `verified`.
    public func verifyTail(
        _ expected: String,
        proxyBefore: String?,
        hasText: Bool,
        documentID: String?,
        cursorToken: UInt64
    ) -> YapTailVerification {
        guard isCurrent(documentID: documentID, cursorToken: cursorToken),
              !expected.isEmpty,
              shadow.tail.hasSuffix(expected)
        else { return .mismatch }

        switch match(proxyBefore: proxyBefore, hasText: hasText) {
        case .confirmed(strong: true):
            // The host ends with the whole tail, and the tail ends with `expected`.
            return .verified
        case .confirmed(strong: false):
            // A window that fits the current tail and no earlier one. It must still be long
            // enough to show all of `expected`.
            return (proxyBefore ?? "").hasSuffix(expected) ? .verified : .awaitingHost
        case .emptyDocument:
            return .mismatch
        case .contradictory:
            // With nothing pending there is no lag to wait out: the host changed on its own.
            return shadow.pendingOperations.isEmpty ? .mismatch : .awaitingHost
        case .ambiguousWindow, .stale, .unobservable:
            return .awaitingHost
        }
    }

    /// Whether the host shows something the journal can place before the cursor: the current
    /// tail, an earlier state of a pending edit, a window that agrees with one of them, or
    /// nothing at all.
    ///
    /// `false` means the text before the cursor is not what Yap left there and not what it
    /// was on the way: the cursor moved, the host rewrote its text, or the document is
    /// another one. A key press that was waiting for the host no longer has a place to land.
    public func hostContextIsExplained(
        proxyBefore: String?,
        hasText: Bool,
        documentID: String?
    ) -> Bool {
        guard isEnabled, documentID == shadow.documentID else { return false }
        switch match(proxyBefore: proxyBefore, hasText: hasText) {
        case .confirmed, .ambiguousWindow, .stale, .unobservable:
            return true
        case .emptyDocument:
            return shadow.tail.isEmpty
        case .contradictory:
            return false
        }
    }
}
