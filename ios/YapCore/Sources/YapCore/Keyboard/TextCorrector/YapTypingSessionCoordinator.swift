import Foundation

/// What one keyboard action did, and what the keyboard should show afterwards.
public struct YapTypingResult: Equatable, Sendable {
    public enum Event: Equatable, Sendable {
        case inserted
        case autocorrected
        case textReplacementExpanded
        case suggestionAccepted
        case curlyQuote
        case smartDash
        case doubleSpacePeriod
        case autoSpaceEaten
        case deleted(graphemes: Int)
        case undidReplacement
        case undidAutoPeriod
        case undidSmartDash
        /// A Backspace undo is waiting for the host to catch up. Nothing was deleted yet.
        case deferredBackspace
        case backspaceStopped
        case cursorMoved
        case shiftChanged
        /// The shadow buffer and every record were cleared.
        case wiped
        /// The action did nothing: a disabled Return, an empty key, a stale suggestion.
        case ignored
    }

    public var events: [Event]
    public var shiftState: YapShiftState
    /// The next letter will be a capital. Draw the letter keys accordingly.
    public var isUppercaseActive: Bool
    /// The QuickType bar. `nil` in deferred mode: call `refreshQuickType()` when ready.
    public var quickType: YapQuickTypeBarState?
    /// A keyboard on the numbers or symbols layer should go back to letters now.
    public var returnsToLettersLayer: Bool
    public var isReturnEnabled: Bool
    /// When to call `handleBackspaceRepeat` next. `nil` when the repeat has stopped.
    public var nextBackspaceDelay: TimeInterval?
    public var backspaceStep: YapBackspaceStep?
    public var trackpadStep: YapTrackpadStep?
    public var reconcile: YapShadowReconcileOutcome?
    /// Call `handleHostCallback` again on the next run loop: the host is behind.
    public var needsReconcileRetry: Bool

    public func contains(_ event: Event) -> Bool {
        events.contains(event)
    }
}

/// One typing session in one text field.
///
/// This is the only type the keyboard surface needs to call. It puts the shadow buffer, the
/// Shift machine, smart punctuation, the corrector, Backspace and the trackpad behind one
/// call per key, and applies every edit to the bridge itself. It owns no timers, views or
/// haptics: every call that depends on time takes `now`, a monotonic clock in seconds.
///
/// Call it on the main thread, in touch-down order.
public final class YapTypingSessionCoordinator {
    public enum QuickTypeMode: Sendable {
        /// Every result carries a freshly computed bar.
        case inline
        /// Results carry no bar. Call `refreshQuickType()` from a debounced task.
        case deferred
    }

    public let bridge: any YapTextInputBridge
    public private(set) var traits: YapTextFieldTraits
    public private(set) var policy: YapKeyboardPrivacyPolicy
    public private(set) var shadowEngine = YapTextShadowEngine()
    public private(set) var shift = YapShiftEngine()
    public private(set) var punctuation = YapSmartPunctuationEngine()
    public private(set) var corrector: YapKeyboardCorrectorEngine
    public private(set) var backspace = YapBackspaceEngine()
    public private(set) var trackpad = YapTrackpadEngine()
    /// The bar as last computed.
    public private(set) var quickType = YapQuickTypeBarState.empty

    public var quickTypeMode = QuickTypeMode.inline
    /// The user's "." shortcut setting. The field's own policy still applies.
    public var isDoubleSpacePeriodEnabled = true

    /// Punctuation that finishes the word before it, as Space does.
    public static let correctionTriggers: Set<Character> = [
        ".", ",", "!", "?", ";", ":", ")", "]", "}", "\"", "”"
    ]

    /// A Backspace that found an undo the host did not show yet, and the cursor position it
    /// was pressed at. It deletes nothing anywhere else.
    private struct DeferredBackspace {
        var attempts: Int
        var documentID: String?
        var cursorToken: UInt64
    }

    private var deferredBackspace: DeferredBackspace?
    private var quickTypeGeneration: UInt64 = 0

    /// Per-action lazy cache of `UITextDocumentProxy` reads so one keystroke never issues
    /// duplicate synchronous Mach IPC round-trips to the host app. Cleared on bridge mutation
    /// and on exit from every coordinator entry point.
    private struct ProxySnapshot {
        var hasDocumentID = false
        var documentID: String?
        var hasBefore = false
        var before: String?
        var hasAfter = false
        var after: String?
        var hasHasText = false
        var hasTextValue = false
        var hasSelectedText = false
        var selectedText: String?
    }

    /// Post-edit projected context valid while `editGeneration` has not advanced and the
    /// shadow buffer is enabled. Eliminates redundant host XPC reads for `autoCapWouldApply`,
    /// `quickTypeRequest`, and `lastKnownCharacterBeforeCursor` immediately after a local edit.
    private struct ProjectedContext {
        var generation: UInt64
        var text: String
        var startsAtFieldStart: Bool
    }

    private var activeSnapshot: ProxySnapshot?
    private var projectedContext: ProjectedContext?

    /// Text is selected. An insert replaces it and a delete removes it, so nothing may
    /// delete "the characters before the cursor" on the strength of the shadow buffer.
    private var hasSelection: Bool {
        !(snapSelectedText() ?? "").isEmpty
    }
    private var reconcilesSinceLocalEdit = 0
    private var trackpadBefore: String?
    /// `trackpadBefore` is only the end of the text before the cursor: the host showed a
    /// window, and what lies before it has not been seen. Its start is not the field's start.
    private var trackpadBeforeIsWindow = false
    private var trackpadAfter: String?

    public init(
        bridge: any YapTextInputBridge,
        spellChecker: any YapSpellChecking,
        traits: YapTextFieldTraits = YapTextFieldTraits(),
        language: String = "en_US",
        lexicon: [YapSupplementaryLexiconEntry] = [],
        learnedCorrections: [YapLearnedCorrection] = [],
        now: TimeInterval = 0
    ) {
        self.bridge = bridge
        self.traits = traits
        self.policy = traits.policy
        self.corrector = YapKeyboardCorrectorEngine(
            spellChecker: spellChecker,
            language: language,
            lexicon: lexicon,
            learnedCorrections: learnedCorrections
        )
        withProxySnapshot {
            beginSession(now: now, resetCorrector: true)
            refresh()
        }
    }

    // MARK: - State the surface reads

    public var shiftState: YapShiftState { shift.state }
    public var isUppercaseActive: Bool { shift.isUppercaseActive }

    /// Return is disabled only when the field asked for that and neither the host nor the
    /// shadow buffer knows of any text.
    public var isReturnEnabled: Bool {
        guard traits.enablesReturnKeyAutomatically else { return true }
        if shadowEngine.isEnabled && !shadowEngine.shadow.tail.isEmpty { return true }
        return snapHasTextRaw()
    }

    /// The text before the cursor that decisions are made from.
    public var effectiveContext: YapEffectiveContext {
        context()
    }

    /// The character immediately before the cursor from the coordinator's local state,
    /// without reading the host text proxy. `nil` in restricted fields or when unknown.
    public var lastKnownCharacterBeforeCursor: Character? {
        guard shadowEngine.isEnabled else { return nil }
        if let projected = projectedContext, projected.generation == editGeneration {
            return projected.text.last
        }
        return shadowEngine.shadow.tail.last
    }

    /// Recomputes the QuickType bar. In deferred mode, call this off the touch path.
    @discardableResult
    public func refreshQuickType() -> YapQuickTypeBarState {
        withProxySnapshot {
            quickType = computeQuickType()
            return quickType
        }
    }

    /// Counts every change to the text, the cursor or the field. A bar computed for an older
    /// generation is out of date.
    public private(set) var editGeneration: UInt64 = 0

    /// What the corrector needs to compute the bar for the text as it is now. Take it with
    /// `corrector` and `editGeneration` on the main thread, compute
    /// `corrector.barState(in:)` on a serial queue, and hand the result to
    /// `publishQuickType(_:forGeneration:)`. `nil` where predictions are not allowed.
    public var quickTypeRequest: YapCorrectorContext? {
        guard policy.allowsPredictions, shadowEngine.isEnabled else { return nil }
        let current = effectiveContextForDecision()
        return correctorContext(text: current.text, startsAtFieldStart: current.startsAtFieldStart)
    }

    /// Stores a bar computed elsewhere, unless the text, the cursor or the field has changed
    /// since. Returns whether it was stored.
    ///
    /// The field's policy is checked again here, whatever the generation says: a bar computed
    /// for a prose field is never shown in a web address, email, secure or restricted field.
    @discardableResult
    public func publishQuickType(_ state: YapQuickTypeBarState, forGeneration generation: UInt64) -> Bool {
        guard policy.allowsPredictions, shadowEngine.isEnabled else {
            quickType = .suppressed
            return false
        }
        guard generation == editGeneration else { return false }
        quickType = state
        return true
    }

    // MARK: - Lexicon

    public func updateSupplementaryLexicon(_ entries: [YapSupplementaryLexiconEntry]) {
        corrector.updateSupplementaryLexicon(entries)
    }

    public func updateLearnedCorrections(_ corrections: [YapLearnedCorrection]) {
        corrector.updateLearnedCorrections(corrections)
    }

    // MARK: - Characters

    /// A character key was committed. Pass the key's base character: Shift, curly quotes,
    /// smart dashes and space-eating are applied here.
    ///
    /// - Parameter isShiftChord: The key was reached by sliding off Shift.
    @discardableResult
    public func handleCharacter(_ input: String, now: TimeInterval, isShiftChord: Bool = false) -> YapTypingResult {
        withProxySnapshot {
            prepare(now: now)
            guard !input.isEmpty else { return finish([.ignored]) }
            backspace.end()

            var text = input
            if input.count == 1, let only = input.first, only.isLetter,
               isShiftChord || shift.isUppercaseActive {
                text = input.uppercased()
            }

            guard text.count == 1, let character = text.first, shadowEngine.isEnabled else {
                // A restricted field, or a key that types several characters (".com"): as typed.
                insert(text, now: now)
                shadowEngine.invalidateTransientRecords()
                punctuation.noteUnrelatedAction()
                shift.consumeForInsertedCharacter(
                    isLetter: text.contains(where: \.isLetter), isChord: isShiftChord
                )
                return finish(
                    [.inserted],
                    returnsToLettersLayer: YapSmartPunctuationEngine.returnsToLettersLayer(after: text)
                )
            }

            var events: [YapTypingResult.Event] = [.inserted]
            var current = context()
            var applied: YapCorrectionDecision?
            let isTrigger = Self.correctionTriggers.contains(character)
            // Selection is only checked lazily when an operation could delete text before
            // the cursor (correction trigger, auto-space eating, or double-hyphen dash).
            // Ordinary letters skip `selectedText` IPC completely.
            var cachedSelection: Bool?
            func replacesSelection() -> Bool {
                if let cachedSelection { return cachedSelection }
                let value = hasSelection
                cachedSelection = value
                return value
            }

            // A sentence mark finishes the word before it, exactly as Space does.
            if isTrigger, !replacesSelection(),
               let decision = verifiedCorrection(in: current) {
                replace(deleting: decision.original.count, inserting: decision.replacement, now: now)
                applied = decision
                events.append(decision.source == .textReplacement ? .textReplacementExpanded : .autocorrected)
                current = Self.applyingReplace(to: current, deleting: decision.original.count, inserting: decision.replacement)
            }

            let autoSpace = shadowEngine.autoSpace
            let canEatAutoSpace = autoSpace.active
                && shadowEngine.isCurrent(documentID: autoSpace.documentID, cursorToken: autoSpace.cursorToken)
                && YapSmartPunctuationEngine.eatsAutoSpace(character, typedByHand: autoSpace.typedByHand)
                && !replacesSelection()
                && verify(autoSpace.expectedTail).allowsDestructiveEdit
            let canReplaceHyphen = character == "-" && current.text.last == "-"
                && !replacesSelection()
                && verify("-").allowsDestructiveEdit
            let edit = punctuation.edit(
                forCharacter: character,
                contextBefore: current.text,
                canEatAutoSpace: canEatAutoSpace,
                canReplacePreviousHyphen: canReplaceHyphen,
                traits: traits,
                policy: policy
            )
            if edit.deleteBefore > 0 {
                replace(deleting: edit.deleteBefore, inserting: edit.insert, now: now)
                storeProjectedContext(from: current, deleting: edit.deleteBefore, inserting: edit.insert)
            } else {
                insert(edit.insert, now: now)
                storeProjectedContext(from: current, deleting: 0, inserting: edit.insert)
            }

            shadowEngine.invalidateTransientRecords()
            if edit.ateAutoSpace { events.append(.autoSpaceEaten) }
            switch edit.transform {
            case .none:
                break
            case .curlyQuote:
                events.append(.curlyQuote)
            case .smartDash:
                events.append(.smartDash)
                shadowEngine.smartDashUndo = SmartDashUndo(
                    expectedTail: edit.insert,
                    documentID: shadowEngine.shadow.documentID,
                    cursorToken: shadowEngine.shadow.cursorToken,
                    timestamp: now
                )
            }
            if let applied {
                shadowEngine.lastAutoReplacement = LastAutoReplacement(
                    original: applied.original,
                    replacement: applied.replacement,
                    triggerSuffix: edit.insert,
                    kind: applied.replacementKind,
                    documentID: shadowEngine.shadow.documentID,
                    cursorToken: shadowEngine.shadow.cursorToken,
                    timestamp: now
                )
            }

            if isTrigger || character.isWhitespace {
                shift.handleSeparator()
            }
            shift.consumeForInsertedCharacter(isLetter: character.isLetter, isChord: isShiftChord)
            return finish(events, returnsToLettersLayer: edit.returnsToLettersLayer)
        }
    }

    /// Space was typed by hand. Finishes the word, or turns two spaces into a full stop.
    @discardableResult
    public func handleSpace(now: TimeInterval) -> YapTypingResult {
        withProxySnapshot {
            prepare(now: now)
            backspace.end()

            guard shadowEngine.isEnabled else {
                insert(" ", now: now)
                shift.handleSeparator()
                return finish([.inserted], returnsToLettersLayer: true)
            }

            let current = context()
            var events: [YapTypingResult.Event]
            let replacesSelection = hasSelection
            var firstSpaceVerified = false
            if !replacesSelection, let first = punctuation.firstManualSpace {
                firstSpaceVerified = shadowEngine.isCurrent(documentID: first.documentID, cursorToken: first.cursorToken)
                    && verify(first.expectedTail).allowsDestructiveEdit
            }
            let spaceEdit = isDoubleSpacePeriodEnabled
                ? punctuation.edit(
                    forManualSpaceAt: now,
                    contextBefore: current.text,
                    firstSpaceVerified: firstSpaceVerified,
                    traits: traits,
                    policy: policy
                )
                : .space

            switch spaceEdit {
            case .period(let deleteBefore, let inserted):
                replace(deleting: deleteBefore, inserting: inserted, now: now)
                storeProjectedContext(from: current, deleting: deleteBefore, inserting: inserted)
                shadowEngine.invalidateTransientRecords()
                shadowEngine.autoPeriodUndo = AutoPeriodUndo(
                    expectedTail: inserted,
                    deleteCount: inserted.count,
                    documentID: shadowEngine.shadow.documentID,
                    cursorToken: shadowEngine.shadow.cursorToken,
                    timestamp: now
                )
                punctuation.noteUnrelatedAction()
                events = [.doubleSpacePeriod]

            case .space:
                if !replacesSelection, let decision = verifiedCorrection(in: current) {
                    replace(deleting: decision.original.count, inserting: decision.replacement + " ", now: now)
                    storeProjectedContext(from: current, deleting: decision.original.count, inserting: decision.replacement + " ")
                    shadowEngine.invalidateTransientRecords()
                    shadowEngine.lastAutoReplacement = LastAutoReplacement(
                        original: decision.original,
                        replacement: decision.replacement,
                        triggerSuffix: " ",
                        kind: decision.replacementKind,
                        documentID: shadowEngine.shadow.documentID,
                        cursorToken: shadowEngine.shadow.cursorToken,
                        timestamp: now
                    )
                    // The space went in with the replacement, so the next punctuation mark takes
                    // it away again. It was still typed by hand: a second Space makes a full stop.
                    markAutoSpace(after: decision.replacement, typedByHand: true)
                    noteManualSpace(after: decision.replacement, now: now)
                    events = [.inserted, decision.source == .textReplacement ? .textReplacementExpanded : .autocorrected]
                } else {
                    insert(" ", now: now)
                    storeProjectedContext(from: current, deleting: 0, inserting: " ")
                    shadowEngine.invalidateTransientRecords()
                    noteManualSpace(after: current.text, now: now)
                    events = [.inserted]
                }
            }

            shift.handleSeparator()
            return finish(events, returnsToLettersLayer: true)
        }
    }

    /// Return was pressed. Does nothing while Return is disabled.
    @discardableResult
    public func handleReturn(now: TimeInterval) -> YapTypingResult {
        withProxySnapshot {
            prepare(now: now)
            guard isReturnEnabled else { return finish([.ignored]) }
            backspace.end()

            var events: [YapTypingResult.Event] = [.inserted]
            var applied: YapCorrectionDecision?
            if shadowEngine.isEnabled {
                let current = context()
                if !hasSelection, let decision = verifiedCorrection(in: current) {
                    replace(deleting: decision.original.count, inserting: decision.replacement + "\n", now: now)
                    storeProjectedContext(from: current, deleting: decision.original.count, inserting: decision.replacement + "\n")
                    applied = decision
                    events.append(decision.source == .textReplacement ? .textReplacementExpanded : .autocorrected)
                } else {
                    insert("\n", now: now)
                    storeProjectedContext(from: current, deleting: 0, inserting: "\n")
                }
            } else {
                insert("\n", now: now)
            }
            shadowEngine.invalidateTransientRecords()
            if let applied {
                shadowEngine.lastAutoReplacement = LastAutoReplacement(
                    original: applied.original,
                    replacement: applied.replacement,
                    triggerSuffix: "\n",
                    kind: applied.replacementKind,
                    documentID: shadowEngine.shadow.documentID,
                    cursorToken: shadowEngine.shadow.cursorToken,
                    timestamp: now
                )
            }
            punctuation.noteUnrelatedAction()
            shift.handleSeparator()
            return finish(events, returnsToLettersLayer: true)
        }
    }

    // MARK: - Backspace

    /// Backspace came down. An automatic replacement, full stop or dash made by the last
    /// action is taken back first; otherwise one grapheme cluster is deleted.
    @discardableResult
    public func handleBackspaceDown(now: TimeInterval) -> YapTypingResult {
        withProxySnapshot {
            prepare(now: now)
            punctuation.noteUnrelatedAction()

            var events: [YapTypingResult.Event]
            let preContext: YapEffectiveContext? = shadowEngine.isEnabled ? context() : nil
            if let undo = pendingUndo(), !hasSelection {
                let verification = verify(undo.expectedTail)
                if verification.allowsDestructiveEdit {
                    events = [perform(undo, now: now)]
                } else if verification == .mismatch {
                    events = [plainDelete(now: now, preContext: preContext)]
                } else {
                    // The host does not show the replacement. Wait for it rather than guess: if it
                    // never does, this Backspace becomes one plain delete, never the undo.
                    deferredBackspace = DeferredBackspace(
                        attempts: 0,
                        documentID: shadowEngine.shadow.documentID,
                        cursorToken: shadowEngine.shadow.cursorToken
                    )
                    events = [.deferredBackspace]
                }
            } else {
                events = [plainDelete(now: now, preContext: preContext)]
            }

            let delay = backspace.begin()
            return finish(
                events,
                nextBackspaceDelay: delay,
                needsReconcileRetry: deferredBackspace != nil
            )
        }
    }

    /// The repeat timer fired while Backspace is still down.
    @discardableResult
    public func handleBackspaceRepeat(now: TimeInterval) -> YapTypingResult {
        withProxySnapshot {
            prepare(now: now)
            guard backspace.isActive else { return finish([.ignored]) }

            let before = snapBefore()
            let hasText = snapHasText(given: before)
            let preContext = context()
            let step = backspace.repeatTick(
                observedContext: before,
                hasText: hasText,
                effectiveContext: preContext.text,
                shadowHasContent: shadowEngine.isEnabled && !shadowEngine.shadow.tail.isEmpty
            )
            guard step.graphemesToDelete > 0 else {
                return finish([.backspaceStopped], backspaceStep: step)
            }

            let hadSelection = hasSelection
            if hadSelection {
                bridge.deleteBackward()
                invalidateProxySnapshot()
                projectedContext = nil
            } else {
                for _ in 0..<step.graphemesToDelete {
                    bridge.deleteBackward()
                }
                invalidateProxySnapshot()
                shadowEngine.recordDelete(graphemes: step.graphemesToDelete, now: now)
                noteLocalEdit()
                if shadowEngine.isEnabled, preContext.text.count > step.graphemesToDelete || preContext.startsAtFieldStart {
                    storeProjectedContext(from: preContext, deleting: step.graphemesToDelete, inserting: "")
                }
            }
            shadowEngine.invalidateTransientRecords()
            punctuation.noteUnrelatedAction()
            return finish(
                [.deleted(graphemes: step.graphemesToDelete)],
                nextBackspaceDelay: step.nextDelay,
                backspaceStep: step
            )
        }
    }

    /// Backspace was released or its touch was cancelled.
    @discardableResult
    public func handleBackspaceUp(now: TimeInterval) -> YapTypingResult {
        withProxySnapshot {
            backspace.end()
            return finish([])
        }
    }

    // MARK: - Suggestions

    /// A QuickType slot was tapped.
    @discardableResult
    public func handleSuggestionTap(slot: Int, now: TimeInterval) -> YapTypingResult {
        guard quickType.slots.indices.contains(slot), let candidate = quickType.slots[slot] else {
            return finish([.ignored])
        }
        return handleSuggestionTap(candidate, now: now)
    }

    /// A QuickType candidate was tapped. The word under the cursor is replaced and followed
    /// by a space of Yap's own, which the next punctuation mark takes away again.
    @discardableResult
    public func handleSuggestionTap(_ candidate: YapQuickTypeCandidate, now: TimeInterval) -> YapTypingResult {
        withProxySnapshot {
            prepare(now: now)
            backspace.end()
            guard policy.allowsPredictions, shadowEngine.isEnabled else { return finish([.ignored]) }

            // With text selected there is no word under the cursor to replace.
            let current = context()
            let replacesSelection = hasSelection
            let token = replacesSelection ? nil : YapKeyboardCorrectorEngine.trailingToken(in: current.text)
            var events: [YapTypingResult.Event] = [.suggestionAccepted]

            switch candidate.kind {
            case .undo:
                guard !replacesSelection, let replacement = shadowEngine.lastAutoReplacement,
                      shadowEngine.isCurrent(documentID: replacement.documentID, cursorToken: replacement.cursorToken),
                      verify(replacement.expectedTail).allowsDestructiveEdit
                else { return finish([.ignored]) }
                let restored = replacement.original + replacement.triggerSuffix
                replace(
                    deleting: replacement.expectedTail.count,
                    inserting: restored,
                    now: now
                )
                storeProjectedContext(from: current, deleting: replacement.expectedTail.count, inserting: restored)
                shadowEngine.invalidateTransientRecords()
                corrector.suppress(replacement.original)
                events = [.undidReplacement]

            case .verbatim:
                guard let token else { return finish([.ignored]) }
                corrector.suppress(token.text)
                insert(" ", now: now)
                storeProjectedContext(from: current, deleting: 0, inserting: " ")
                shadowEngine.invalidateTransientRecords()
                markAutoSpace(after: token.text)

            case .nextWord where token == nil:
                insert(candidate.text + " ", now: now)
                storeProjectedContext(from: current, deleting: 0, inserting: candidate.text + " ")
                shadowEngine.invalidateTransientRecords()
                corrector.noteAccepted(candidate.text)
                markAutoSpace(after: candidate.text)

            case .nextWord, .correction, .completion, .contraction, .textReplacement, .learnedTerm:
                guard let token, verify(token.text).allowsDestructiveEdit else { return finish([.ignored]) }
                replace(deleting: token.text.count, inserting: candidate.text + " ", now: now)
                storeProjectedContext(from: current, deleting: token.text.count, inserting: candidate.text + " ")
                shadowEngine.invalidateTransientRecords()
                shadowEngine.lastAutoReplacement = LastAutoReplacement(
                    original: token.text,
                    replacement: candidate.text,
                    triggerSuffix: " ",
                    kind: candidate.kind == .textReplacement ? .textReplacement : .suggestion,
                    documentID: shadowEngine.shadow.documentID,
                    cursorToken: shadowEngine.shadow.cursorToken,
                    timestamp: now
                )
                corrector.noteAccepted(candidate.text)
                markAutoSpace(after: candidate.text)
            }

            punctuation.noteUnrelatedAction()
            shift.handleSeparator()
            shift.consumeForInsertedCharacter(isLetter: true)
            return finish(events)
        }
    }

    // MARK: - Shift

    /// Shift was tapped.
    @discardableResult
    public func handleShiftTap(now: TimeInterval) -> YapTypingResult {
        withProxySnapshot {
            let needsAutoCapCheck = shift.state == .manualOnce || shift.state == .capsLock
            shift.handleShiftTap(now: now, autoCapWouldApply: needsAutoCapCheck ? autoCapWouldApply() : false)
            return finish([.shiftChanged], reevaluatesAutoCap: false)
        }
    }

    /// A finger came down on Shift. Letters typed while it stays down are capitals.
    @discardableResult
    public func handleShiftHoldBegan(now: TimeInterval) -> YapTypingResult {
        withProxySnapshot {
            shift.beginHold()
            return finish([.shiftChanged], reevaluatesAutoCap: false)
        }
    }

    /// The finger left Shift. With nothing typed meanwhile, this is a tap.
    @discardableResult
    public func handleShiftHoldEnded(now: TimeInterval) -> YapTypingResult {
        withProxySnapshot {
            let needsAutoCapCheck = shift.state == .manualOnce || shift.state == .capsLock
            shift.endHold(now: now, autoCapWouldApply: needsAutoCapCheck ? autoCapWouldApply() : false)
            return finish([.shiftChanged], reevaluatesAutoCap: false)
        }
    }

    /// The Shift touch was cancelled: the system took it away, or the finger slid off the
    /// keyboard. Shift is no longer held and no tap is counted, so the next letter is typed
    /// as it would have been before the finger came down.
    @discardableResult
    public func handleShiftHoldCancelled(now: TimeInterval) -> YapTypingResult {
        withProxySnapshot {
            shift.cancelHold()
            return finish([.shiftChanged])
        }
    }

    // MARK: - Trackpad

    /// The held Space became the trackpad. No space is inserted, now or when it ends.
    @discardableResult
    public func handleTrackpadBegan(now: TimeInterval) -> YapTypingResult {
        withProxySnapshot {
            prepare(now: now)
            backspace.end()
            trackpad.activate(now: now)
            readTrackpadContextBefore()
            trackpadAfter = bridge.documentContextAfterInput
            return finish([], reevaluatesAutoCap: false, refreshesQuickType: false)
        }
    }

    /// The trackpad finger moved `deltaX` points since the last call.
    @discardableResult
    public func handleTrackpadDelta(deltaX: Double, now: TimeInterval) -> YapTypingResult {
        withProxySnapshot {
            guard trackpad.phase == .active else { return finish([.ignored], reevaluatesAutoCap: false, refreshesQuickType: false) }

            // The view of the text taken when the trackpad began is walked locally, so a host
            // that reports late cannot skew the offsets. It is read again only at its edges, and
            // while a side is not known at all. A side that stays unknown moves nothing.
            if deltaX < 0, trackpadBefore?.isEmpty ?? true {
                readTrackpadContextBefore()
            }
            if deltaX > 0, trackpadAfter?.isEmpty ?? true {
                trackpadAfter = bridge.documentContextAfterInput
            }

            let step = trackpad.accumulate(
                deltaX: deltaX,
                now: now,
                contextBefore: trackpadBefore,
                contextAfter: trackpadAfter,
                contextBeforeIsWindow: trackpadBeforeIsWindow
            )
            guard step.utf16Offset != 0 else {
                return finish([], trackpadStep: step, reevaluatesAutoCap: false, refreshesQuickType: false)
            }

            bridge.adjustTextPosition(byCharacterOffset: step.utf16Offset)
            invalidateProxySnapshot()
            projectedContext = nil
            shadowEngine.recordCursorMove()
            editGeneration &+= 1
            shift.handleCursorMove()
            punctuation.reset()
            deferredBackspace = nil
            advanceTrackpadView(by: step.graphemeSteps)
            return finish([.cursorMoved], trackpadStep: step, reevaluatesAutoCap: false, refreshesQuickType: false)
        }
    }

    /// The trackpad touch ended or was cancelled.
    @discardableResult
    public func handleTrackpadEnded(now: TimeInterval) -> YapTypingResult {
        withProxySnapshot {
            trackpad.end()
            trackpadBefore = nil
            trackpadBeforeIsWindow = false
            trackpadAfter = nil
            projectedContext = nil
            let outcome = reconcile(now: now)
            return finish([], reconcile: outcome)
        }
    }

    // MARK: - Host and lifecycle

    /// The host called back: `textDidChange`, `selectionDidChange`, or a retry on the next
    /// run loop. Compares the host with the shadow buffer and settles a waiting Backspace.
    @discardableResult
    public func handleHostCallback(now: TimeInterval) -> YapTypingResult {
        withProxySnapshot {
            projectedContext = nil
            if snapDocumentID() != shadowEngine.shadow.documentID {
                beginSession(now: now, resetCorrector: true)
                return finish([.wiped], reconcile: .rebuiltFromHost)
            }
            // Before the journal is reconciled: a rebuild makes the shadow agree with whatever
            // the host shows, and a cursor that moved would no longer be told apart.
            cancelDeferredBackspaceIfTheCursorChanged()
            let outcome = reconcile(now: now)
            reconcilesSinceLocalEdit += 1

            var events: [YapTypingResult.Event] = []
            if let settled = settleDeferredBackspace(now: now) {
                events.append(settled)
            }
            var needsRetry = deferredBackspace != nil
            if case .lagging = outcome, reconcilesSinceLocalEdit <= YapTextShadowEngine.maxMismatchRetries {
                needsRetry = true
            }
            return finish(events, reconcile: outcome, needsReconcileRetry: needsRetry)
        }
    }

    /// Nothing was typed for `YapTextShadowEngine.idleReconcileInterval`.
    @discardableResult
    public func handleIdle(now: TimeInterval) -> YapTypingResult {
        handleHostCallback(now: now)
    }

    /// The cursor was moved by something other than the trackpad.
    @discardableResult
    public func handleCursorMoved(now: TimeInterval) -> YapTypingResult {
        withProxySnapshot {
            projectedContext = nil
            shadowEngine.recordCursorMove()
            editGeneration &+= 1
            shift.handleCursorMove()
            punctuation.reset()
            deferredBackspace = nil
            let outcome = reconcile(now: now)
            return finish([.cursorMoved], reconcile: outcome)
        }
    }

    /// The field's traits changed without the document changing.
    ///
    /// Any change is a new generation: a bar computed for the old traits is dropped here, and
    /// one still on its way from the serial queue is refused when it arrives.
    @discardableResult
    public func handleTraitsChanged(_ traits: YapTextFieldTraits, now: TimeInterval) -> YapTypingResult {
        withProxySnapshot {
            guard traits != self.traits else { return finish([]) }
            let wasShadowed = policy.allowsShadowBuffer
            let becameSecure = !self.traits.isSecureTextEntry && traits.isSecureTextEntry
            self.traits = traits
            policy = traits.policy
            projectedContext = nil
            editGeneration &+= 1
            quickType = policy.allowsPredictions && policy.allowsShadowBuffer ? .empty : .suppressed
            if wasShadowed != policy.allowsShadowBuffer {
                // The field became secure or restricted, or stopped being so: start clean.
                // Entering a secure field also wipes session suppressions and accepted words.
                beginSession(now: now, resetCorrector: traits.isSecureTextEntry)
                return finish([.wiped])
            }
            if becameSecure {
                corrector.resetSession()
            }
            return finish([])
        }
    }

    /// The focused field or document changed, or the keyboard appeared.
    @discardableResult
    public func handleDocumentChanged(traits: YapTextFieldTraits, now: TimeInterval) -> YapTypingResult {
        withProxySnapshot {
            self.traits = traits
            policy = traits.policy
            beginSession(now: now, resetCorrector: true)
            return finish([.wiped])
        }
    }

    /// The keyboard is going away, or memory is short. Everything typed is forgotten.
    @discardableResult
    public func handleDisappear() -> YapTypingResult {
        shadowEngine.wipe()
        projectedContext = nil
        editGeneration &+= 1
        corrector.resetSession()
        punctuation.reset()
        backspace.end()
        trackpad = YapTrackpadEngine()
        shift.handleFieldChange()
        deferredBackspace = nil
        trackpadBefore = nil
        trackpadBeforeIsWindow = false
        trackpadAfter = nil
        quickType = .empty
        return finish([.wiped], reevaluatesAutoCap: false, refreshesQuickType: false)
    }

    // MARK: - Internals

    @inline(__always)
    private func withProxySnapshot<T>(_ body: () -> T) -> T {
        let alreadyActive = activeSnapshot != nil
        if !alreadyActive {
            activeSnapshot = ProxySnapshot()
        }
        defer {
            if !alreadyActive {
                activeSnapshot = nil
            }
        }
        return body()
    }

    @inline(__always)
    private func invalidateProxySnapshot() {
        if activeSnapshot != nil {
            activeSnapshot = ProxySnapshot()
        }
    }

    private func snapDocumentID() -> String? {
        if var snap = activeSnapshot {
            if !snap.hasDocumentID {
                snap.documentID = bridge.documentIdentifier
                snap.hasDocumentID = true
                activeSnapshot = snap
            }
            return snap.documentID
        }
        return bridge.documentIdentifier
    }

    private func snapBefore() -> String? {
        if var snap = activeSnapshot {
            if !snap.hasBefore {
                snap.before = bridge.documentContextBeforeInput
                snap.hasBefore = true
                activeSnapshot = snap
            }
            return snap.before
        }
        return bridge.documentContextBeforeInput
    }

    private func snapHasTextRaw() -> Bool {
        if var snap = activeSnapshot {
            if !snap.hasHasText {
                snap.hasTextValue = bridge.hasText
                snap.hasHasText = true
                activeSnapshot = snap
            }
            return snap.hasTextValue
        }
        return bridge.hasText
    }

    /// Avoids a `bridge.hasText` XPC round-trip whenever `proxyBefore` is non-empty:
    /// `YapTextShadowEngine` never reads `hasText` when `proxyBefore` contains text.
    @inline(__always)
    private func snapHasText(given proxyBefore: String?) -> Bool {
        if let proxyBefore, !proxyBefore.isEmpty { return true }
        return snapHasTextRaw()
    }

    /// Avoids a `bridge.documentContextAfterInput` XPC round-trip whenever `proxyBefore`
    /// is non-empty or the field has no text: `YapTextShadowEngine` only inspects `proxyAfter`
    /// to distinguish an explicit empty prefix at the start of a non-empty field.
    @inline(__always)
    private func snapAfter(given proxyBefore: String?, hasText: Bool) -> String? {
        guard (proxyBefore ?? "").isEmpty, hasText else { return nil }
        if var snap = activeSnapshot {
            if !snap.hasAfter {
                snap.after = bridge.documentContextAfterInput
                snap.hasAfter = true
                activeSnapshot = snap
            }
            return snap.after
        }
        return bridge.documentContextAfterInput
    }

    private func snapSelectedText() -> String? {
        if var snap = activeSnapshot {
            if !snap.hasSelectedText {
                snap.selectedText = bridge.selectedText
                snap.hasSelectedText = true
                activeSnapshot = snap
            }
            return snap.selectedText
        }
        return bridge.selectedText
    }

    private static func applyingReplace(
        to current: YapEffectiveContext,
        deleting count: Int,
        inserting text: String
    ) -> YapEffectiveContext {
        var updated = current
        if count > 0 {
            updated.text = String(updated.text.dropLast(count))
        }
        if !text.isEmpty {
            updated.text += text
        }
        return updated
    }

    private func storeProjectedContext(from current: YapEffectiveContext, deleting count: Int, inserting text: String) {
        guard shadowEngine.isEnabled else {
            projectedContext = nil
            return
        }
        var projectedText = current.text
        if count > 0 {
            if projectedText.count <= count && !current.startsAtFieldStart {
                // Deleted past our known prefix window; fall back to live read on demand.
                projectedContext = nil
                return
            }
            projectedText = String(projectedText.dropLast(count))
        }
        if !text.isEmpty {
            projectedText += text
        }
        let maxStored = 192
        var startsAtStart = current.startsAtFieldStart
        if projectedText.count > maxStored {
            projectedText = String(projectedText.suffix(maxStored))
            startsAtStart = false
        }
        projectedContext = ProjectedContext(
            generation: editGeneration,
            text: projectedText,
            startsAtFieldStart: startsAtStart
        )
    }

    private func effectiveContextForDecision() -> (text: String, startsAtFieldStart: Bool) {
        if shadowEngine.isEnabled, let projected = projectedContext, projected.generation == editGeneration {
            return (projected.text, projected.startsAtFieldStart)
        }
        let current = context()
        return (current.text, current.startsAtFieldStart)
    }

    private func beginSession(now: TimeInterval, resetCorrector: Bool) {
        projectedContext = nil
        editGeneration &+= 1
        shadowEngine.beginDocument(id: snapDocumentID(), enabled: policy.allowsShadowBuffer)
        punctuation.reset()
        backspace.end()
        trackpad = YapTrackpadEngine()
        shift.handleFieldChange()
        deferredBackspace = nil
        reconcilesSinceLocalEdit = 0
        trackpadBefore = nil
        trackpadBeforeIsWindow = false
        trackpadAfter = nil
        if resetCorrector { corrector.resetSession() }
        reconcile(now: now)
    }

    /// Runs before every action: a document that changed starts a new session, a Backspace
    /// still waiting is settled, and the host is compared with the journal.
    private func prepare(now: TimeInterval) {
        projectedContext = nil
        if snapDocumentID() != shadowEngine.shadow.documentID {
            beginSession(now: now, resetCorrector: true)
            return
        }
        flushDeferredBackspace(now: now)
        reconcile(now: now)
    }

    @discardableResult
    private func reconcile(now: TimeInterval) -> YapShadowReconcileOutcome {
        let before = snapBefore()
        let hasText = snapHasText(given: before)
        let after = snapAfter(given: before, hasText: hasText)
        let outcome = shadowEngine.reconcile(
            proxyBefore: before,
            hasText: hasText,
            documentID: snapDocumentID(),
            proxyAfter: after,
            now: now
        )
        if outcome.invalidatedRecords {
            projectedContext = nil
            editGeneration &+= 1
            shift.handleCursorMove()
            punctuation.reset()
        }
        return outcome
    }

    private func context() -> YapEffectiveContext {
        let before = snapBefore()
        let hasText = snapHasText(given: before)
        let after = snapAfter(given: before, hasText: hasText)
        return shadowEngine.effectiveContextBefore(
            proxyBefore: before,
            hasText: hasText,
            documentID: snapDocumentID(),
            proxyAfter: after
        )
    }

    /// Whether `expected` may be deleted from before the cursor right now: the shadow ends
    /// with it and the host itself reports that it does too.
    private func verify(_ expected: String) -> YapTailVerification {
        let before = snapBefore()
        return shadowEngine.verifyTail(
            expected,
            proxyBefore: before,
            hasText: snapHasText(given: before),
            documentID: snapDocumentID(),
            cursorToken: shadowEngine.shadow.cursorToken
        )
    }

    private func correctorContext(_ current: YapEffectiveContext) -> YapCorrectorContext {
        correctorContext(text: current.text, startsAtFieldStart: current.startsAtFieldStart)
    }

    private func correctorContext(text: String, startsAtFieldStart: Bool) -> YapCorrectorContext {
        let limit = 160
        var pendingUndo: LastAutoReplacement?
        if let replacement = shadowEngine.lastAutoReplacement,
           shadowEngine.isCurrent(documentID: replacement.documentID, cursorToken: replacement.cursorToken) {
            pendingUndo = replacement
        }
        let clipped: String
        let starts: Bool
        if text.count <= limit {
            clipped = text
            starts = startsAtFieldStart
        } else {
            clipped = String(text.suffix(limit))
            starts = false
        }
        return YapCorrectorContext(
            contextBefore: clipped,
            startsAtFieldStart: starts,
            isCapsLockActive: shift.state == .capsLock,
            prefersCurlyApostrophe: policy.allowsSmartQuotes,
            traits: traits,
            policy: policy,
            pendingUndo: pendingUndo
        )
    }

    /// The correction for the word before the cursor, when the host shows that exact word
    /// there. A word the host has not confirmed is left as typed.
    private func verifiedCorrection(in current: YapEffectiveContext) -> YapCorrectionDecision? {
        guard policy.allowsAutocorrection,
              let decision = corrector.autoCorrection(in: correctorContext(current)),
              verify(decision.original).allowsDestructiveEdit
        else { return nil }
        return decision
    }

    private func autoCapWouldApply() -> Bool {
        guard policy.allowsAutoCap else { return false }
        switch traits.resolvedAutocapitalization {
        case .none:
            return false
        case .allCharacters:
            return true
        case .words, .sentences:
            let current = effectiveContextForDecision()
            return YapAutoCapEvaluator.shouldCapitalize(
                contextBefore: current.text,
                startsAtFieldStart: current.startsAtFieldStart,
                traits: traits,
                policy: policy
            )
        }
    }

    private func computeQuickType() -> YapQuickTypeBarState {
        guard policy.allowsPredictions, shadowEngine.isEnabled else { return .suppressed }
        let current = effectiveContextForDecision()
        return corrector.barState(in: correctorContext(text: current.text, startsAtFieldStart: current.startsAtFieldStart))
    }

    private func refresh() {
        shift.applyAutoCapitalization(autoCapWouldApply())
        if quickTypeMode == .inline {
            quickType = computeQuickType()
        }
    }

    private func finish(
        _ events: [YapTypingResult.Event],
        returnsToLettersLayer: Bool = false,
        nextBackspaceDelay: TimeInterval? = nil,
        backspaceStep: YapBackspaceStep? = nil,
        trackpadStep: YapTrackpadStep? = nil,
        reconcile: YapShadowReconcileOutcome? = nil,
        needsReconcileRetry: Bool = false,
        reevaluatesAutoCap: Bool = true,
        refreshesQuickType: Bool = true
    ) -> YapTypingResult {
        if reevaluatesAutoCap, shift.state == .off || shift.state == .autoOnce {
            shift.applyAutoCapitalization(autoCapWouldApply())
        }
        var bar: YapQuickTypeBarState?
        if quickTypeMode == .inline {
            if refreshesQuickType { quickType = computeQuickType() }
            bar = quickType
        } else if quickTypeGeneration != editGeneration {
            // The stored bar was computed for other text. A tap on it must do nothing.
            quickType = policy.allowsPredictions && shadowEngine.isEnabled ? .empty : .suppressed
        }
        quickTypeGeneration = editGeneration
        return YapTypingResult(
            events: events,
            shiftState: shift.state,
            isUppercaseActive: shift.isUppercaseActive,
            quickType: bar,
            returnsToLettersLayer: returnsToLettersLayer,
            isReturnEnabled: isReturnEnabled,
            nextBackspaceDelay: nextBackspaceDelay,
            backspaceStep: backspaceStep,
            trackpadStep: trackpadStep,
            reconcile: reconcile,
            needsReconcileRetry: needsReconcileRetry
        )
    }

    // MARK: Edits

    private func noteLocalEdit() {
        reconcilesSinceLocalEdit = 0
        editGeneration &+= 1
    }

    private func insert(_ text: String, now: TimeInterval) {
        bridge.insertText(text)
        invalidateProxySnapshot()
        projectedContext = nil
        shadowEngine.recordInsert(text, now: now)
        noteLocalEdit()
    }

    private func replace(deleting count: Int, inserting text: String, now: TimeInterval) {
        for _ in 0..<max(0, count) {
            bridge.deleteBackward()
        }
        if !text.isEmpty {
            bridge.insertText(text)
        }
        invalidateProxySnapshot()
        projectedContext = nil
        shadowEngine.recordReplace(deleting: count, inserting: text, now: now)
        noteLocalEdit()
    }

    private func plainDelete(now: TimeInterval, preContext: YapEffectiveContext? = nil) -> YapTypingResult.Event {
        let hadSelection = hasSelection
        bridge.deleteBackward()
        invalidateProxySnapshot()
        projectedContext = nil
        if !hadSelection {
            // Deleting a selection leaves the text before it as it was.
            shadowEngine.recordDelete(graphemes: 1, now: now)
        }
        shadowEngine.invalidateTransientRecords()
        noteLocalEdit()
        if let preContext {
            if hadSelection {
                storeProjectedContext(from: preContext, deleting: 0, inserting: "")
            } else {
                storeProjectedContext(from: preContext, deleting: 1, inserting: "")
            }
        }
        return .deleted(graphemes: 1)
    }

    private func noteManualSpace(after contextBeforeSpace: String, now: TimeInterval) {
        punctuation.noteManualSpace(
            now: now,
            contextBeforeSpace: contextBeforeSpace,
            documentID: shadowEngine.shadow.documentID,
            cursorToken: shadowEngine.shadow.cursorToken
        )
    }

    /// `word` and a space were just inserted together. The next punctuation mark may take
    /// the space away, once the host shows exactly that word and space before the cursor.
    ///
    /// - Parameter typedByHand: The user pressed Space for it (a correction or a text
    ///   replacement), rather than tapping a suggestion.
    private func markAutoSpace(after word: String, typedByHand: Bool = false) {
        shadowEngine.autoSpace = AutoSpaceMetadata(
            active: true,
            expectedTail: YapTextClass.tail(word + " ", graphemes: YapTextShadow.maxTailGraphemes),
            typedByHand: typedByHand,
            documentID: shadowEngine.shadow.documentID,
            cursorToken: shadowEngine.shadow.cursorToken
        )
    }

    // MARK: Undo

    private enum PendingUndo {
        case smartDash(SmartDashUndo)
        case autoPeriod(AutoPeriodUndo)
        case replacement(LastAutoReplacement)

        var expectedTail: String {
            switch self {
            case .smartDash(let undo): return undo.expectedTail
            case .autoPeriod(let undo): return undo.expectedTail
            case .replacement(let undo): return undo.expectedTail
            }
        }
    }

    /// The one thing the next Backspace would take back, if it still belongs to this
    /// document and cursor position.
    private func pendingUndo() -> PendingUndo? {
        guard shadowEngine.isEnabled else { return nil }
        if let undo = shadowEngine.smartDashUndo,
           shadowEngine.isCurrent(documentID: undo.documentID, cursorToken: undo.cursorToken) {
            return .smartDash(undo)
        }
        if let undo = shadowEngine.autoPeriodUndo,
           shadowEngine.isCurrent(documentID: undo.documentID, cursorToken: undo.cursorToken) {
            return .autoPeriod(undo)
        }
        if let undo = shadowEngine.lastAutoReplacement,
           shadowEngine.isCurrent(documentID: undo.documentID, cursorToken: undo.cursorToken) {
            return .replacement(undo)
        }
        return nil
    }

    private func perform(_ undo: PendingUndo, now: TimeInterval) -> YapTypingResult.Event {
        switch undo {
        case .smartDash(let dash):
            replace(deleting: dash.deleteCount, inserting: dash.restoredText, now: now)
            shadowEngine.invalidateTransientRecords()
            punctuation.noteDashUndo()
            return .undidSmartDash
        case .autoPeriod(let period):
            replace(deleting: period.deleteCount, inserting: period.restoredText, now: now)
            shadowEngine.invalidateTransientRecords()
            return .undidAutoPeriod
        case .replacement(let replacement):
            // The exact tail goes, and the word comes back without the space that followed.
            replace(deleting: replacement.expectedTail.count, inserting: replacement.original, now: now)
            shadowEngine.invalidateTransientRecords()
            corrector.suppress(replacement.original)
            return .undidReplacement
        }
    }

    /// A waiting Backspace belongs to the place it was pressed at. Once text is selected,
    /// the document or the cursor has changed, or the host shows something before the cursor
    /// that the journal cannot place, there is no such place any more: the key press is
    /// dropped and the undo is forfeited, with nothing deleted.
    ///
    /// A selection matters most. The first `deleteBackward` of an undo would remove the
    /// selection, and the rest would eat into the text before it.
    @discardableResult
    private func cancelDeferredBackspaceIfTheCursorChanged() -> Bool {
        guard let deferred = deferredBackspace else { return false }
        let docID = snapDocumentID()
        let before = snapBefore()
        let isWhereItWasPressed = !hasSelection
            && docID == deferred.documentID
            && shadowEngine.isCurrent(documentID: deferred.documentID, cursorToken: deferred.cursorToken)
            && shadowEngine.hostContextIsExplained(
                proxyBefore: before,
                hasText: snapHasText(given: before),
                documentID: docID
            )
        guard !isWhereItWasPressed else { return false }
        cancelDeferredBackspace()
        return true
    }

    private func cancelDeferredBackspace() {
        deferredBackspace = nil
        shadowEngine.invalidateTransientRecords()
    }

    /// A Backspace is still waiting and another action arrived: settle it now, as an undo if
    /// the host has caught up and as one plain delete if it has not. Nothing is deleted when
    /// the cursor is no longer where the key was pressed.
    private func flushDeferredBackspace(now: TimeInterval) {
        guard deferredBackspace != nil, !cancelDeferredBackspaceIfTheCursorChanged() else { return }
        deferredBackspace = nil
        if let undo = pendingUndo(), verify(undo.expectedTail).allowsDestructiveEdit {
            _ = perform(undo, now: now)
        } else {
            _ = plainDelete(now: now)
        }
    }

    /// After a reconciliation: perform the waiting undo once the host shows the expected
    /// tail, and fall back to one plain delete when it never does. With text selected
    /// neither happens: both would delete the selection.
    private func settleDeferredBackspace(now: TimeInterval) -> YapTypingResult.Event? {
        guard let deferred = deferredBackspace else { return nil }
        guard !hasSelection else {
            cancelDeferredBackspace()
            return nil
        }
        if let undo = pendingUndo() {
            let verification = verify(undo.expectedTail)
            if verification.allowsDestructiveEdit {
                deferredBackspace = nil
                return perform(undo, now: now)
            }
            if verification != .mismatch, deferred.attempts + 1 < YapTextShadowEngine.maxMismatchRetries {
                deferredBackspace?.attempts += 1
                return nil
            }
        }
        deferredBackspace = nil
        return plainDelete(now: now)
    }

    /// Reads the text before the cursor that the trackpad may measure a step against: only
    /// what the host itself reports there. `nil` when the host shows nothing, or something
    /// the shadow has not seen it confirm. The widths of text the host does not show are
    /// never guessed.
    ///
    /// A host that shows a window shorter than the shadow tail has confirmed that window and
    /// no more. The rest of the tail is the shadow's own belief, and an insert the host
    /// dropped without saying so sits in it unnoticed: "ab👍" with a dropped "x" and then "c"
    /// is "ab👍xc" to the shadow and "ab👍c" to the host. Two steps left measured against the
    /// shadow are two UTF-16 units, which in the host end inside the emoji. So the walk stops
    /// where the window does, and reads the host again from there.
    private func readTrackpadContextBefore() {
        let current = context()
        switch current.relation {
        case .confirmed, .emptyDocument:
            trackpadBefore = current.text
            trackpadBeforeIsWindow = false
        case .truncated:
            trackpadBefore = snapBefore()
            trackpadBeforeIsWindow = true
        case .lagging, .contradictory, .unobservable:
            trackpadBefore = nil
            trackpadBeforeIsWindow = false
        }
    }

    /// Moves the local view of the text along with the cursor. A step is only ever taken
    /// across text that was known, so what was crossed is known to sit on the other side now,
    /// even where the rest of that side is not.
    private func advanceTrackpadView(by graphemeSteps: Int) {
        if graphemeSteps > 0, let after = trackpadAfter {
            let moved = after.prefix(graphemeSteps)
            // With nothing known before the cursor, what was just crossed is all that is.
            if trackpadBefore == nil { trackpadBeforeIsWindow = true }
            trackpadBefore = (trackpadBefore ?? "") + moved
            trackpadAfter = String(after.dropFirst(moved.count))
        } else if graphemeSteps < 0, let before = trackpadBefore {
            let moved = before.suffix(-graphemeSteps)
            trackpadAfter = String(moved) + (trackpadAfter ?? "")
            trackpadBefore = String(before.dropLast(moved.count))
        }
    }
}
