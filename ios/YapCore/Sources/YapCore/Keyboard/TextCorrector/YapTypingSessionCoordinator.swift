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
        /// A word was typed by sliding from letter to letter.
        case glideInserted
        /// A tapped alternate took the place of the word a glide typed.
        case glideReplaced
        /// Backspace took a whole swiped word back out, with the space that went in before it.
        case undidGlide
        /// A swipe left from Delete took out one more word.
        case sweepDeleted(graphemes: Int)
        /// Sliding back to the right put the last swept word back.
        case sweepRestored(graphemes: Int)
        /// The Undo pill was tapped: everything a Delete swipe took out went back in.
        case sweepUndone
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
    /// A bar the typing engine decided by itself, to show at once and whatever the mode:
    /// the alternates of a word just swiped, or the Undo pill after a Delete swipe. `nil`
    /// when there is neither. It stands until the next edit or cursor move.
    public var pinnedQuickType: YapQuickTypeBarState? = nil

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

    // MARK: Host reads

    /// What the host has been asked during the action in hand, so that nothing is asked
    /// twice. In a keyboard extension every one of these is a call out to the app in
    /// front, made on the main thread between the tap and the character.
    ///
    /// The text, `hasText` and the selection are forgotten whenever the keyboard changes
    /// the text itself: the host may answer differently afterwards.
    private struct HostReads {
        var before: String??
        var after: String??
        var hasText: Bool?
        var documentID: String??
        var selectedText: String??
    }

    private var reads = HostReads()
    /// The text before the cursor as the action in hand last worked it out. Kept so the
    /// capital, Return and the next bar are all decided from one look; dropped whenever
    /// the text, the cursor or the shadow changes.
    private var settled: YapEffectiveContext?

    /// What the keyboard knows of a selection without asking: what the host said the last
    /// time it was looked at, and that an edit of the keyboard's own leaves none.
    private enum SelectionKnowledge {
        case unknown
        case none
        case some
    }

    private var selection = SelectionKnowledge.unknown
    /// The host showed what the shadow holds the last time it was looked at, or an earlier
    /// state of the keyboard's own edits that it was still catching up from. Every action
    /// but a letter in running text looks again; the letters between two looks are typed
    /// on this, for no longer than `laggingHostGrace` without a look.
    private var hostAgreedAtLastLook = false
    /// The action in hand decides from the shadow alone: a letter typed while the host is
    /// known to agree with it. Ends with the next action that is not one.
    private var trustsShadow = false

    private func hostBefore() -> String? {
        if let known = reads.before { return known }
        let value = bridge.documentContextBeforeInput
        reads.before = .some(value)
        return value
    }

    private func hostAfter() -> String? {
        if let known = reads.after { return known }
        let value = bridge.documentContextAfterInput
        reads.after = .some(value)
        return value
    }

    private func hostHasText() -> Bool {
        if let known = reads.hasText { return known }
        let value = bridge.hasText
        reads.hasText = value
        return value
    }

    private func hostDocumentID() -> String? {
        if let known = reads.documentID { return known }
        let value = bridge.documentIdentifier
        reads.documentID = .some(value)
        return value
    }

    private func hostSelectedText() -> String? {
        if let known = reads.selectedText { return known }
        let value = bridge.selectedText
        reads.selectedText = .some(value)
        return value
    }

    /// A new action: nothing read for the last one still holds, and the host is asked again.
    private func beginAction() {
        reads = HostReads()
        settled = nil
        trustsShadow = false
    }

    /// Something between two actions wants to know how the text stands: the bar's next
    /// request, the hitbox model. It gets what the last action worked out, and the host is
    /// only asked when that is gone.
    private func beginRead() {
        if settled == nil { reads = HostReads() }
    }

    /// The keyboard changed the text: what the host said of it before no longer holds.
    /// The document is still the same one.
    private func forgetTextReads() {
        settled = nil
        reads.before = nil
        reads.after = nil
        reads.hasText = nil
        reads.selectedText = nil
    }

    /// Text is selected. An insert replaces it and a delete removes it, so nothing may
    /// delete "the characters before the cursor" on the strength of the shadow buffer.
    private var hasSelection: Bool {
        !(hostSelectedText() ?? "").isEmpty
    }

    // MARK: Glide and sweep records

    /// The word a glide just typed, for Backspace to take out whole and for the bar to
    /// swap for one of its alternates. Gone with the next edit or cursor move.
    private struct GlideRecord {
        /// The space that went in before the word, or nothing.
        var prefix: String
        /// The word as it stands in the text.
        var word: String
        /// What the bar offers, best first, each in the case it would be typed in.
        var candidates: [String]
        var documentID: String?
        var cursorToken: UInt64
        /// The edit generation it was made in: any edit after it retires it.
        var generation: UInt64

        var inserted: String { prefix + word }
    }

    private var glide: GlideRecord?

    /// A swipe left from Delete, while the finger is still down.
    private struct Sweep {
        /// What each step took out, in the order it went: the last is nearest the cursor's
        /// present place.
        var chunks: [String] = []
        /// Steps the finger took with nothing known to delete. They are walked back
        /// first, so the words come back at the places they left from.
        var emptySteps = 0
        /// The character the key deleted as it went down. It belongs to the first word
        /// the swipe takes, and comes back with it.
        var seed: String?
        var documentID: String?
        var cursorToken: UInt64
    }

    private var sweep: Sweep?

    /// What the last Delete swipe took out, for the Undo pill.
    private struct SweepUndo {
        var text: String
        var documentID: String?
        var cursorToken: UInt64
        var generation: UInt64
    }

    private var sweepUndo: SweepUndo?

    /// What the Delete key has taken out since it came down, one character and then
    /// whatever its repeat took, while every part of it is known and nothing else has
    /// happened. A swipe left that follows gives it back with the rest.
    private struct TouchDeleted {
        var text: String
        var generation: UInt64
    }

    private var touchDeleted: TouchDeleted?
    /// What the plain delete of the action in hand removed, as far as the shadow knew it.
    /// Never kept past the action: `finish` lets it go.
    private var lastRemoved: String?

    /// Lets go of every piece of the user's text that is kept to be given back: the word
    /// a glide typed and its alternates, what a Delete swipe has taken and its Undo pill,
    /// and what the Delete key took out as it came down.
    ///
    /// Every way a session ends comes through here (another document, a field that
    /// became secure or restricted, the keyboard going away, short memory), so nothing
    /// typed or deleted in one field can be offered, or sit in memory, in the next.
    private func forgetRememberedText() {
        glide = nil
        sweep = nil
        sweepUndo = nil
        touchDeleted = nil
        lastRemoved = nil
    }

    /// The user's text this is holding to give back, piece by piece. For the tests, which
    /// ask that it is empty once a session has ended. What the shadow buffer holds is not
    /// counted: `shadowEngine` answers for that.
    var rememberedText: [String] {
        var held: [String] = []
        if let glide { held += [glide.inserted] + glide.candidates }
        if let sweep { held += sweep.chunks + [sweep.seed].compactMap { $0 } }
        if let sweepUndo { held.append(sweepUndo.text) }
        if let touchDeleted { held.append(touchDeleted.text) }
        if let lastRemoved { held.append(lastRemoved) }
        held += [trackpadBefore, trackpadAfter].compactMap { $0 }
        return held.filter { !$0.isEmpty }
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
        beginSession(now: now, resetCorrector: true)
        refresh()
    }

    // MARK: - State the surface reads

    public var shiftState: YapShiftState { shift.state }
    public var isUppercaseActive: Bool { shift.isUppercaseActive }

    /// Return is disabled only when the field asked for that and neither the host nor the
    /// shadow buffer knows of any text.
    public var isReturnEnabled: Bool {
        reads.hasText = nil
        return returnEnabled()
    }

    /// The host is only asked where its answer can matter: a field that switches Return
    /// off while it is empty, with nothing in the shadow either.
    private func returnEnabled() -> Bool {
        let shadowHasText = !shadowEngine.shadow.tail.isEmpty
        guard traits.enablesReturnKeyAutomatically, !shadowHasText else { return true }
        return traits.isReturnEnabled(hostHasText: hostHasText(), shadowHasText: shadowHasText)
    }

    /// The text before the cursor that decisions are made from, as the host reports it
    /// right now. Always asks the host.
    public var effectiveContext: YapEffectiveContext {
        reads = HostReads()
        return hostContext()
    }

    /// The text before the cursor as the last action left it: what the capital after it,
    /// Return and the bar were decided from. Asks the host nothing after a key that typed.
    public var typingContext: YapEffectiveContext {
        beginRead()
        return context()
    }

    /// Recomputes the QuickType bar. In deferred mode, call this off the touch path.
    @discardableResult
    public func refreshQuickType() -> YapQuickTypeBarState {
        beginRead()
        quickType = computeQuickType()
        return quickType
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
        beginRead()
        return correctorContext(context())
    }

    /// The last word before the cursor, when the cursor follows it directly or after
    /// spaces: what a swipe's candidates may be weighed against. `nil` where nothing is
    /// predicted.
    public var previousWordHint: String? {
        guard policy.allowsNextWordPrediction, shadowEngine.isEnabled else { return nil }
        beginRead()
        let text = context().text
        let trimmed = String(text.reversed().drop(while: YapTextClass.isInlineSpace).reversed())
        return YapKeyboardCorrectorEngine.trailingToken(in: trimmed)?.text
    }

    /// The bar the typing engine pins by itself: a swiped word's alternates, or the Undo
    /// pill after a Delete swipe. `nil` when there is neither.
    public var pinnedQuickType: YapQuickTypeBarState? {
        pinnedBar()
    }

    /// Stores a bar computed elsewhere, unless the text, the cursor or the field has changed
    /// since. Returns whether it was stored.
    ///
    /// The field's policy is checked again here, whatever the generation says: a bar computed
    /// for a prose field is never shown in a web address, email, secure or restricted field.
    @discardableResult
    public func publishQuickType(_ state: YapQuickTypeBarState, forGeneration generation: UInt64) -> Bool {
        guard policy.allowsPredictions, shadowEngine.isEnabled else {
            quickType = pinnedBar() ?? .suppressed
            return false
        }
        guard generation == editGeneration else { return false }
        quickType = merged(state)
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
        if let result = typeLetterFromShadow(input, now: now, isShiftChord: isShiftChord) {
            return result
        }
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
        // Typing over a selection replaces it. Nothing before it is touched.
        let replacesSelection = hasSelection

        // A sentence mark finishes the word before it, exactly as Space does.
        if !replacesSelection, Self.correctionTriggers.contains(character), currentGlide() == nil,
           let decision = verifiedCorrection(in: current) {
            replace(deleting: decision.original.count, inserting: decision.replacement, now: now)
            applied = decision
            events.append(decision.source == .textReplacement ? .textReplacementExpanded : .autocorrected)
            current = context()
        }

        let autoSpace = shadowEngine.autoSpace
        let canEatAutoSpace = !replacesSelection && autoSpace.active
            && shadowEngine.isCurrent(documentID: autoSpace.documentID, cursorToken: autoSpace.cursorToken)
            && YapSmartPunctuationEngine.eatsAutoSpace(character, typedByHand: autoSpace.typedByHand)
            && verify(autoSpace.expectedTail).allowsDestructiveEdit
        let canReplaceHyphen = !replacesSelection && character == "-" && current.text.last == "-"
            && verify("-").allowsDestructiveEdit
        let edit = punctuation.edit(
            forCharacter: character,
            contextBefore: current.text,
            canEatAutoSpace: canEatAutoSpace,
            canReplacePreviousHyphen: canReplaceHyphen,
            traits: traits,
            policy: policy
        )
        // A letter or digit typed straight after a swiped word starts the next word: the
        // space between them goes in with it, as it would before another swipe.
        let startsWordAfterGlide = !replacesSelection && edit.deleteBefore == 0
            && (character.isLetter || character.isNumber)
            && currentGlide().map { current.text.hasSuffix($0.word) } == true
        if edit.deleteBefore > 0 {
            replace(deleting: edit.deleteBefore, inserting: edit.insert, now: now)
        } else {
            insert((startsWordAfterGlide ? " " : "") + edit.insert, now: now)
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

        if Self.correctionTriggers.contains(character) || character.isWhitespace {
            shift.handleSeparator()
        }
        shift.consumeForInsertedCharacter(isLetter: character.isLetter, isChord: isShiftChord)
        return finish(events, returnsToLettersLayer: edit.returnsToLettersLayer)
    }

    /// The fast path for a letter in running text: the character goes to the host first,
    /// and nothing is asked of the host before it or after it.
    ///
    /// Taken only while the host was seen to agree with the shadow at the last look, no
    /// text was selected then, and no Backspace is waiting on the host. A letter deletes
    /// nothing, corrects nothing and eats no space, so none of what the slow path asks the
    /// host for can change what it does: only when it appears. The capital it gets, the
    /// Return key and the next bar are all worked out from the shadow, which the host's own
    /// callback checks a moment later, off the touch path.
    ///
    /// Every so many letters the slow path is taken anyway, so a host that never calls
    /// back is still looked at.
    private func typeLetterFromShadow(_ input: String, now: TimeInterval, isShiftChord: Bool) -> YapTypingResult? {
        guard input.count == 1, let base = input.first, base.isLetter,
              shadowEngine.isEnabled, shadowEngine.hasBasis, hostAgreedAtLastLook,
              selection == .none, deferredBackspace == nil, sweep == nil,
              currentGlide() == nil, hostIsKeepingUp(now: now)
        else { return nil }

        let text = isShiftChord || shift.isUppercaseActive ? input.uppercased() : input
        // "ß" has no single capital: the slow path types it as it always did.
        guard text.count == 1 else { return nil }

        reads = HostReads()
        bridge.insertText(text)

        // Everything from here on is bookkeeping, done after the character is on its way.
        settled = nil
        trustsShadow = true
        backspace.end()
        shadowEngine.recordInsert(text, now: now)
        noteLocalEdit()
        punctuation.noteLetter()
        shadowEngine.invalidateTransientRecords()
        shift.consumeForInsertedCharacter(isLetter: true, isChord: isShiftChord)
        return finish([.inserted])
    }

    /// Whether the host has shown every edit but the newest few. A host that has gone
    /// `laggingHostGrace` without showing one is looked at again before anything more is
    /// typed on the shadow's word alone.
    private func hostIsKeepingUp(now: TimeInterval) -> Bool {
        let pending = shadowEngine.shadow.pendingOperations
        guard let oldest = pending.first else { return true }
        return pending.count < YapTextShadow.maxPendingOperations - 2
            && now - oldest.timestamp < YapTextShadowEngine.laggingHostGrace
    }

    /// Space was typed by hand. Finishes the word, or turns two spaces into a full stop.
    @discardableResult
    public func handleSpace(now: TimeInterval) -> YapTypingResult {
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
            // A word that was swiped was chosen from the dictionary: it is not second-guessed.
            if !replacesSelection, currentGlide() == nil, let decision = verifiedCorrection(in: current) {
                replace(deleting: decision.original.count, inserting: decision.replacement + " ", now: now)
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
                shadowEngine.invalidateTransientRecords()
                noteManualSpace(after: current.text, now: now)
                events = [.inserted]
            }
        }

        shift.handleSeparator()
        return finish(events, returnsToLettersLayer: true)
    }

    /// Return was pressed. Does nothing while Return is disabled.
    @discardableResult
    public func handleReturn(now: TimeInterval) -> YapTypingResult {
        prepare(now: now)
        guard isReturnEnabled else { return finish([.ignored]) }
        backspace.end()

        var events: [YapTypingResult.Event] = [.inserted]
        var applied: YapCorrectionDecision?
        if shadowEngine.isEnabled, !hasSelection, currentGlide() == nil,
           let decision = verifiedCorrection(in: context()) {
            replace(deleting: decision.original.count, inserting: decision.replacement + "\n", now: now)
            applied = decision
            events.append(decision.source == .textReplacement ? .textReplacementExpanded : .autocorrected)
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

    // MARK: - Backspace

    /// Backspace came down. An automatic replacement, full stop or dash made by the last
    /// action is taken back first; otherwise one grapheme cluster is deleted.
    @discardableResult
    public func handleBackspaceDown(now: TimeInterval) -> YapTypingResult {
        prepare(now: now)
        punctuation.noteUnrelatedAction()
        lastRemoved = nil

        var events: [YapTypingResult.Event]
        if !hasSelection, let undo = pendingUndo() {
            let verification = verify(undo.expectedTail)
            if verification.allowsDestructiveEdit {
                events = [perform(undo, now: now)]
            } else if verification == .mismatch {
                events = [plainDelete(now: now)]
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
            events = [plainDelete(now: now)]
        }

        // What this press has taken out so far, for a swipe left that may follow it: the
        // one character, or the swiped word it took back whole.
        if events == [.deleted(graphemes: 1)], let removed = lastRemoved, removed.count == 1 {
            touchDeleted = TouchDeleted(text: removed, generation: editGeneration)
        } else if events == [.undidGlide], let removed = lastRemoved {
            touchDeleted = TouchDeleted(text: removed, generation: editGeneration)
        } else {
            touchDeleted = nil
        }

        let delay = backspace.begin()
        return finish(
            events,
            nextBackspaceDelay: delay,
            needsReconcileRetry: deferredBackspace != nil
        )
    }

    /// The repeat timer fired while Backspace is still down.
    @discardableResult
    public func handleBackspaceRepeat(now: TimeInterval) -> YapTypingResult {
        prepare(now: now)
        guard backspace.isActive else { return finish([.ignored]) }

        let step = backspace.repeatTick(
            observedContext: hostBefore(),
            hasText: hostHasText(),
            effectiveContext: context().text,
            shadowHasContent: shadowEngine.isEnabled && !shadowEngine.shadow.tail.isEmpty
        )
        guard step.graphemesToDelete > 0 else {
            return finish([.backspaceStopped], backspaceStep: step)
        }

        if hasSelection {
            bridge.deleteBackward()
            forgetTextReads()
            selection = .none
            touchDeleted = nil
        } else {
            let earlier = touchDeleted.flatMap { $0.generation == editGeneration ? $0.text : nil }
            for _ in 0..<step.graphemesToDelete {
                bridge.deleteBackward()
            }
            forgetTextReads()
            let removed = shadowEngine.recordDelete(graphemes: step.graphemesToDelete, now: now)
            noteLocalEdit()
            // Still the whole of what this press took out, while every part of it is known.
            if let earlier, removed.count == step.graphemesToDelete {
                touchDeleted = TouchDeleted(text: removed + earlier, generation: editGeneration)
            } else {
                touchDeleted = nil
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

    /// Backspace was released or its touch was cancelled.
    @discardableResult
    public func handleBackspaceUp(now: TimeInterval) -> YapTypingResult {
        beginAction()
        backspace.end()
        return finish([])
    }

    // MARK: - Delete swipe

    /// How far one step of a Delete swipe may reach back. A word longer than this goes in
    /// two steps: a step is one move of the finger, and must not stall it.
    public static let sweepStepLimit = 48
    /// How much of the swept text the Undo pill shows.
    public static let sweepUndoLabelLimit = 18

    /// The finger on Delete slid left: the key stops repeating and takes out a word for
    /// every step the finger goes on, putting one back for every step it comes back.
    ///
    /// Nothing is swept in a secure or restricted field: the words would have to be
    /// remembered to be put back, and nothing typed there is.
    @discardableResult
    public func handleBackspaceSweepBegan(now: TimeInterval) -> YapTypingResult {
        prepare(now: now)
        backspace.end()
        punctuation.noteUnrelatedAction()
        guard shadowEngine.isEnabled else {
            sweep = nil
            return finish([.ignored], reevaluatesAutoCap: false, refreshesQuickType: false)
        }
        var seed: String?
        if let touchDeleted, touchDeleted.generation == editGeneration {
            seed = touchDeleted.text
        }
        touchDeleted = nil
        sweep = Sweep(
            seed: seed,
            documentID: shadowEngine.shadow.documentID,
            cursorToken: shadowEngine.shadow.cursorToken
        )
        return finish([], reevaluatesAutoCap: false, refreshesQuickType: false)
    }

    /// The swiping finger went one step further left: the word before the cursor goes,
    /// with the spaces after it.
    @discardableResult
    public func handleBackspaceSweepDelete(now: TimeInterval) -> YapTypingResult {
        prepare(now: now)
        guard var active = currentSweep() else {
            return finish([.ignored], reevaluatesAutoCap: false, refreshesQuickType: false)
        }
        let current = context()
        var count = 0
        // Only text that is known: what the host shows, or what the shadow typed there.
        if !hasSelection, current.source != .unknown, current.relation != .contradictory {
            count = min(YapBackspaceEngine.wordDeletionLength(in: current.text), Self.sweepStepLimit)
        }
        guard count > 0 else {
            active.emptySteps += 1
            sweep = active
            return finish([.ignored], reevaluatesAutoCap: false, refreshesQuickType: false)
        }
        let chunk = String(current.text.suffix(count))
        for _ in 0..<count {
            bridge.deleteBackward()
        }
        forgetTextReads()
        selection = .none
        shadowEngine.recordDelete(graphemes: count, now: now)
        shadowEngine.invalidateTransientRecords()
        noteLocalEdit()
        active.chunks.append(chunk)
        sweep = active
        return finish([.sweepDeleted(graphemes: count)])
    }

    /// The swiping finger came one step back to the right: the last word it took goes
    /// back in, exactly as it was.
    @discardableResult
    public func handleBackspaceSweepRestore(now: TimeInterval) -> YapTypingResult {
        prepare(now: now)
        guard var active = currentSweep() else {
            return finish([.ignored], reevaluatesAutoCap: false, refreshesQuickType: false)
        }
        if active.emptySteps > 0 {
            active.emptySteps -= 1
            sweep = active
            return finish([.ignored], reevaluatesAutoCap: false, refreshesQuickType: false)
        }
        guard !hasSelection, var chunk = active.chunks.popLast() else {
            return finish([.ignored], reevaluatesAutoCap: false, refreshesQuickType: false)
        }
        if active.chunks.isEmpty, let seed = active.seed {
            // All the way back: what the key took as it came down returns with the first
            // word, so a swipe that is walked back leaves the text as it found it.
            chunk += seed
            active.seed = nil
        }
        insert(chunk, now: now)
        shadowEngine.invalidateTransientRecords()
        sweep = active
        return finish([.sweepRestored(graphemes: chunk.count)])
    }

    /// The swiping finger lifted, or its touch was cancelled. What it took stays out, and
    /// the bar offers it back until the next edit or cursor move.
    @discardableResult
    public func handleBackspaceSweepEnded(now: TimeInterval) -> YapTypingResult {
        beginAction()
        backspace.end()
        let ended = currentSweep()
        sweep = nil
        guard let active = ended, !active.chunks.isEmpty else { return finish([]) }
        sweepUndo = SweepUndo(
            text: active.chunks.reversed().joined() + (active.seed ?? ""),
            documentID: active.documentID,
            cursorToken: active.cursorToken,
            generation: editGeneration
        )
        return finish([])
    }

    /// What the Undo pill says for a swept block: its first words, in quotation marks.
    public static func sweepUndoLabel(for text: String) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard flat.count > sweepUndoLabelLimit else { return "Undo “\(flat)”" }
        var head = String(flat.prefix(sweepUndoLabelLimit - 1))
        while let last = head.last, last.isWhitespace { head.removeLast() }
        return "Undo “\(head)…”"
    }

    // MARK: - Glide

    /// A word was swiped. The best candidate goes in at once, after a space where the
    /// text before the cursor ends in a word or closing punctuation, and the bar offers
    /// the others in its place.
    ///
    /// - Parameter candidates: The decoder's words, best first, as the lexicon writes
    ///   them. Shift and Caps Lock are applied here.
    @discardableResult
    public func handleGlide(candidates: [String], now: TimeInterval) -> YapTypingResult {
        prepare(now: now)
        backspace.end()
        guard !policy.isRestricted else { return finish([.ignored]) }

        let current = context()
        let replacesSelection = hasSelection
        let prefix = !replacesSelection && Self.needsSpaceBeforeWord(after: current.text) ? " " : ""
        // The space that goes in first may be what starts a sentence: "Done." and then a
        // swiped word is "Done. Thanks", as it would be had Space been pressed.
        let startsSentence = !prefix.isEmpty && shift.state == .off && YapAutoCapEvaluator.shouldCapitalize(
            contextBefore: current.text + prefix,
            startsAtFieldStart: current.startsAtFieldStart,
            traits: traits,
            policy: policy
        )

        var shaped: [String] = []
        for candidate in candidates where !candidate.isEmpty {
            let word = shapedForShift(candidate, capitalizes: startsSentence)
            if !shaped.contains(word) { shaped.append(word) }
        }
        guard let word = shaped.first else { return finish([.ignored]) }

        insert(prefix + word, now: now)
        shadowEngine.invalidateTransientRecords()
        punctuation.noteUnrelatedAction()
        shift.consumeForInsertedCharacter(isLetter: true)
        if shadowEngine.isEnabled {
            glide = GlideRecord(
                prefix: prefix,
                word: word,
                candidates: Array(shaped.prefix(3)),
                documentID: shadowEngine.shadow.documentID,
                cursorToken: shadowEngine.shadow.cursorToken,
                generation: editGeneration
            )
        }
        return finish([.glideInserted])
    }

    /// Whether a word that starts here needs a space put before it: the text ends in a
    /// word, an emoji or punctuation that closes. Never at the start of the field, after
    /// whitespace, after anything that opens (a bracket, an opening quote) or after a mark
    /// a word is written against, as in `@name`, `#tag`, `well-known` and `a/b`.
    public static func needsSpaceBeforeWord(after contextBefore: String) -> Bool {
        guard let last = contextBefore.last else { return false }
        if last.isWhitespace || YapTextClass.openingDelimiters.contains(last) { return false }
        if YapTextClass.isEmoji(last) { return true }
        if last.isLetter || last.isNumber { return true }
        if last == "\"" || last == "'" {
            // A straight quote closes when it follows something, and opens otherwise.
            guard let previous = contextBefore.dropLast().last else { return false }
            return !previous.isWhitespace && !YapTextClass.openingDelimiters.contains(previous)
        }
        return wordClosers.contains(last)
    }

    /// Punctuation a new word stands a space away from.
    private static let wordClosers: Set<Character> = [
        ".", ",", "!", "?", ";", ":", ")", "]", "}", "”", "’", "»", "…", "%"
    ]

    /// A swiped word in the case Shift asks for: capitals under Caps Lock, a capital first
    /// letter where the next letter would be one. A word with capitals of its own keeps them.
    private func shapedForShift(_ word: String, capitalizes: Bool = false) -> String {
        if shift.state == .capsLock { return word.uppercased() }
        guard capitalizes || shift.isUppercaseActive, let first = word.first, first.isLowercase
        else { return word }
        return first.uppercased() + word.dropFirst()
    }

    // MARK: - Suggestions

    /// A QuickType slot was tapped.
    @discardableResult
    public func handleSuggestionTap(slot: Int, now: TimeInterval) -> YapTypingResult {
        guard quickType.slots.indices.contains(slot), let candidate = quickType.slots[slot] else {
            beginAction()
            return finish([.ignored])
        }
        return handleSuggestionTap(candidate, now: now)
    }

    /// A QuickType candidate was tapped. The word under the cursor is replaced and followed
    /// by a space of Yap's own, which the next punctuation mark takes away again.
    @discardableResult
    public func handleSuggestionTap(_ candidate: YapQuickTypeCandidate, now: TimeInterval) -> YapTypingResult {
        prepare(now: now)
        backspace.end()
        // The Undo pill is no prediction: it is there wherever a Delete swipe was.
        if candidate.kind == .restoreDeleted {
            guard !hasSelection, let undo = currentSweepUndo(), undo.text == candidate.text else {
                return finish([.ignored])
            }
            sweepUndo = nil
            insert(undo.text, now: now)
            shadowEngine.invalidateTransientRecords()
            punctuation.noteUnrelatedAction()
            return finish([.sweepUndone])
        }
        guard policy.allowsPredictions, shadowEngine.isEnabled else { return finish([.ignored]) }

        if candidate.kind == .glide {
            // One of the other words the swipe could have been: it takes the place of the
            // one that went in, once the host shows that word before the cursor.
            guard !hasSelection, var record = currentGlide(), record.candidates.contains(candidate.text),
                  candidate.text != record.word, verify(record.word).allowsDestructiveEdit
            else { return finish([.ignored]) }
            replace(deleting: record.word.count, inserting: candidate.text, now: now)
            shadowEngine.invalidateTransientRecords()
            punctuation.noteUnrelatedAction()
            record.word = candidate.text
            record.generation = editGeneration
            glide = record
            return finish([.glideReplaced])
        }

        // With text selected there is no word under the cursor to replace.
        let token = hasSelection ? nil : YapKeyboardCorrectorEngine.trailingToken(in: context().text)
        var events: [YapTypingResult.Event] = [.suggestionAccepted]

        switch candidate.kind {
        case .undo:
            guard !hasSelection, let replacement = shadowEngine.lastAutoReplacement,
                  shadowEngine.isCurrent(documentID: replacement.documentID, cursorToken: replacement.cursorToken),
                  verify(replacement.expectedTail).allowsDestructiveEdit
            else { return finish([.ignored]) }
            replace(
                deleting: replacement.expectedTail.count,
                inserting: replacement.original + replacement.triggerSuffix,
                now: now
            )
            shadowEngine.invalidateTransientRecords()
            corrector.suppress(replacement.original)
            events = [.undidReplacement]

        case .verbatim:
            guard let token else { return finish([.ignored]) }
            corrector.suppress(token.text)
            insert(" ", now: now)
            shadowEngine.invalidateTransientRecords()
            markAutoSpace(after: token.text)

        case .nextWord where token == nil:
            insert(candidate.text + " ", now: now)
            shadowEngine.invalidateTransientRecords()
            corrector.noteAccepted(candidate.text)
            markAutoSpace(after: candidate.text)

        case .glide, .restoreDeleted:
            // Dealt with above.
            return finish([.ignored])

        case .nextWord, .correction, .completion, .contraction, .textReplacement, .learnedTerm:
            guard let token, verify(token.text).allowsDestructiveEdit else { return finish([.ignored]) }
            replace(deleting: token.text.count, inserting: candidate.text + " ", now: now)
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

    // MARK: - Shift

    /// Shift was tapped.
    @discardableResult
    public func handleShiftTap(now: TimeInterval) -> YapTypingResult {
        beginAction()
        shift.handleShiftTap(now: now, autoCapWouldApply: autoCapWouldApply())
        return finish([.shiftChanged], reevaluatesAutoCap: false)
    }

    /// A finger came down on Shift. Letters typed while it stays down are capitals.
    @discardableResult
    public func handleShiftHoldBegan(now: TimeInterval) -> YapTypingResult {
        beginAction()
        shift.beginHold()
        return finish([.shiftChanged], reevaluatesAutoCap: false)
    }

    /// The finger left Shift. With nothing typed meanwhile, this is a tap.
    @discardableResult
    public func handleShiftHoldEnded(now: TimeInterval) -> YapTypingResult {
        beginAction()
        shift.endHold(now: now, autoCapWouldApply: autoCapWouldApply())
        return finish([.shiftChanged], reevaluatesAutoCap: false)
    }

    /// The Shift touch was cancelled: the system took it away, or the finger slid off the
    /// keyboard. Shift is no longer held and no tap is counted, so the next letter is typed
    /// as it would have been before the finger came down.
    @discardableResult
    public func handleShiftHoldCancelled(now: TimeInterval) -> YapTypingResult {
        beginAction()
        shift.cancelHold()
        return finish([.shiftChanged])
    }

    // MARK: - Trackpad

    /// The held Space became the trackpad. No space is inserted, now or when it ends.
    ///
    /// - Parameter slides: The finger slid along Space instead of holding it still. The
    ///   cursor then moves one character for every `YapTrackpadEngine.slidePointsPerCharacter`
    ///   of travel, whatever the speed, so it stays under the finger.
    @discardableResult
    public func handleTrackpadBegan(now: TimeInterval, slides: Bool = false) -> YapTypingResult {
        prepare(now: now)
        backspace.end()
        trackpad.activate(
            now: now, pointsPerCharacter: slides ? YapTrackpadEngine.slidePointsPerCharacter : nil
        )
        readTrackpadContextBefore()
        trackpadAfter = hostAfter()
        return finish([], reevaluatesAutoCap: false, refreshesQuickType: false)
    }

    /// The trackpad finger moved `deltaX` points since the last call.
    @discardableResult
    public func handleTrackpadDelta(deltaX: Double, now: TimeInterval) -> YapTypingResult {
        beginAction()
        guard trackpad.phase == .active else { return finish([.ignored], reevaluatesAutoCap: false, refreshesQuickType: false) }

        // The view of the text taken when the trackpad began is walked locally, so a host
        // that reports late cannot skew the offsets. It is read again only at its edges, and
        // while a side is not known at all. A side that stays unknown moves nothing.
        if deltaX < 0, trackpadBefore?.isEmpty ?? true {
            readTrackpadContextBefore()
        }
        if deltaX > 0, trackpadAfter?.isEmpty ?? true {
            trackpadAfter = hostAfter()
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
        forgetTextReads()
        // Moving the cursor leaves nothing selected, and nothing known of what is before it.
        selection = .none
        hostAgreedAtLastLook = false
        settled = nil
        shadowEngine.recordCursorMove()
        editGeneration &+= 1
        shift.handleCursorMove()
        punctuation.reset()
        deferredBackspace = nil
        advanceTrackpadView(by: step.graphemeSteps)
        return finish([.cursorMoved], trackpadStep: step, reevaluatesAutoCap: false, refreshesQuickType: false)
    }

    /// The trackpad touch ended or was cancelled.
    @discardableResult
    public func handleTrackpadEnded(now: TimeInterval) -> YapTypingResult {
        beginAction()
        trackpad.end()
        trackpadBefore = nil
        trackpadBeforeIsWindow = false
        trackpadAfter = nil
        let outcome = reconcile(now: now)
        return finish([], reconcile: outcome)
    }

    // MARK: - Host and lifecycle

    /// The host called back: `textDidChange`, `selectionDidChange`, or a retry on the next
    /// run loop. Compares the host with the shadow buffer and settles a waiting Backspace.
    @discardableResult
    public func handleHostCallback(now: TimeInterval) -> YapTypingResult {
        beginAction()
        if hostDocumentID() != shadowEngine.shadow.documentID {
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

    /// Nothing was typed for `YapTextShadowEngine.idleReconcileInterval`.
    @discardableResult
    public func handleIdle(now: TimeInterval) -> YapTypingResult {
        handleHostCallback(now: now)
    }

    /// The cursor was moved by something other than the trackpad.
    @discardableResult
    public func handleCursorMoved(now: TimeInterval) -> YapTypingResult {
        beginAction()
        hostAgreedAtLastLook = false
        selection = .unknown
        shadowEngine.recordCursorMove()
        editGeneration &+= 1
        shift.handleCursorMove()
        punctuation.reset()
        deferredBackspace = nil
        let outcome = reconcile(now: now)
        return finish([.cursorMoved], reconcile: outcome)
    }

    /// The field's traits changed without the document changing.
    ///
    /// Any change is a new generation: a bar computed for the old traits is dropped here, and
    /// one still on its way from the serial queue is refused when it arrives.
    @discardableResult
    public func handleTraitsChanged(_ traits: YapTextFieldTraits, now: TimeInterval) -> YapTypingResult {
        beginAction()
        guard traits != self.traits else { return finish([]) }
        let wasShadowed = policy.allowsShadowBuffer
        self.traits = traits
        policy = traits.policy
        editGeneration &+= 1
        quickType = policy.allowsPredictions && policy.allowsShadowBuffer ? .empty : .suppressed
        if wasShadowed != policy.allowsShadowBuffer {
            // The field became secure or restricted, or stopped being so: start clean.
            // Whatever was held to be given back (a swiped word, swept words, the Undo
            // pill) goes with the old session, a swipe still under a finger too.
            beginSession(now: now, resetCorrector: false)
            return finish([.wiped])
        }
        // Any other change is a new generation: `finish` lets go of the swiped word, the
        // Undo pill and the Delete key's last character, none of which stands any longer.
        return finish([])
    }

    /// The focused field or document changed, or the keyboard appeared.
    @discardableResult
    public func handleDocumentChanged(traits: YapTextFieldTraits, now: TimeInterval) -> YapTypingResult {
        beginAction()
        self.traits = traits
        policy = traits.policy
        beginSession(now: now, resetCorrector: true)
        return finish([.wiped])
    }

    /// The keyboard is going away, or memory is short. Everything typed is forgotten.
    @discardableResult
    public func handleDisappear() -> YapTypingResult {
        beginAction()
        hostAgreedAtLastLook = false
        selection = .unknown
        forgetRememberedText()
        shadowEngine.wipe()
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

    private func beginSession(now: TimeInterval, resetCorrector: Bool) {
        editGeneration &+= 1
        forgetRememberedText()
        shadowEngine.beginDocument(id: hostDocumentID(), enabled: policy.allowsShadowBuffer)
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
        beginAction()
        if hostDocumentID() != shadowEngine.shadow.documentID {
            beginSession(now: now, resetCorrector: true)
            return
        }
        flushDeferredBackspace(now: now)
        reconcile(now: now)
    }

    @discardableResult
    private func reconcile(now: TimeInterval) -> YapShadowReconcileOutcome {
        let outcome = shadowEngine.reconcile(
            proxyBefore: hostBefore(),
            hasText: hostHasText(),
            documentID: hostDocumentID(),
            proxyAfter: hostAfter(),
            now: now
        )
        if outcome.invalidatedRecords {
            editGeneration &+= 1
            shift.handleCursorMove()
            punctuation.reset()
        }
        settled = nil
        noteHostLook(outcome)
        return outcome
    }

    /// The host was just looked at: whether it agrees with the shadow, and whether anything
    /// is selected. The letters that follow are typed on this until it is looked at again.
    private func noteHostLook(_ outcome: YapShadowReconcileOutcome) {
        switch outcome {
        case .inSync, .fieldReset, .rebuiltFromHost:
            hostAgreedAtLastLook = shadowEngine.hasBasis
        case .lagging(let retry):
            // Behind by edits of the keyboard's own, and not for long: it is catching up.
            hostAgreedAtLastLook = retry == 0
        case .unobservable, .disabled:
            hostAgreedAtLastLook = false
        }
        selection = hasSelection ? .some : .none
    }

    private func context() -> YapEffectiveContext {
        if let settled { return settled }
        // Text the keyboard has just typed where the host agreed with the shadow, and
        // whatever follows from it in the same turn (the capital after it, Return, the
        // next bar): the shadow is what there is to go on until the host calls back, and
        // asking a host that has had no time to show the edit changes nothing.
        let current = trustsShadow && shadowEngine.isEnabled ? shadowEngine.localContext : hostContext()
        settled = current
        return current
    }

    private func hostContext() -> YapEffectiveContext {
        shadowEngine.effectiveContextBefore(
            proxyBefore: hostBefore(),
            hasText: hostHasText(),
            documentID: hostDocumentID(),
            proxyAfter: hostAfter()
        )
    }

    /// Whether `expected` may be deleted from before the cursor right now: the shadow ends
    /// with it and the host itself reports that it does too.
    private func verify(_ expected: String) -> YapTailVerification {
        shadowEngine.verifyTail(
            expected,
            proxyBefore: hostBefore(),
            hasText: hostHasText(),
            documentID: hostDocumentID(),
            cursorToken: shadowEngine.shadow.cursorToken
        )
    }

    private func correctorContext(_ current: YapEffectiveContext) -> YapCorrectorContext {
        let limit = 160
        var pendingUndo: LastAutoReplacement?
        if let replacement = shadowEngine.lastAutoReplacement,
           shadowEngine.isCurrent(documentID: replacement.documentID, cursorToken: replacement.cursorToken) {
            pendingUndo = replacement
        }
        return YapCorrectorContext(
            contextBefore: String(current.text.suffix(limit)),
            startsAtFieldStart: current.startsAtFieldStart && current.text.count <= limit,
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
        let current = context()
        return YapAutoCapEvaluator.shouldCapitalize(
            contextBefore: current.text,
            startsAtFieldStart: current.startsAtFieldStart,
            traits: traits,
            policy: policy
        )
    }

    private func computeQuickType() -> YapQuickTypeBarState {
        if let pinned = pinnedBar() { return pinned }
        guard policy.allowsPredictions, shadowEngine.isEnabled else { return .suppressed }
        return corrector.barState(in: correctorContext(context()))
    }

    /// The bar the typing engine pins by itself, while what it is about still stands: the
    /// other words a swipe could have been, or the Undo pill after a Delete swipe.
    private func pinnedBar() -> YapQuickTypeBarState? {
        if let undo = currentSweepUndo() {
            return YapQuickTypeBarState(primary: YapQuickTypeCandidate(
                text: undo.text, displayText: Self.sweepUndoLabel(for: undo.text), kind: .restoreDeleted
            ))
        }
        if let record = currentGlide(), record.candidates.count > 1, policy.allowsPredictions {
            let slots = record.candidates.map {
                YapQuickTypeCandidate(text: $0, kind: .glide, willAutoApply: $0 == record.word)
            }
            return YapQuickTypeBarState(
                verbatim: slots[0], primary: slots[1], secondary: slots.count > 2 ? slots[2] : nil
            )
        }
        return nil
    }

    /// A bar worked out for the text, unless the typing engine has one of its own up.
    private func merged(_ state: YapQuickTypeBarState) -> YapQuickTypeBarState {
        pinnedBar() ?? state
    }

    /// The swiped word, while it is still the last thing that happened here.
    private func currentGlide() -> GlideRecord? {
        guard let glide, glide.generation == editGeneration,
              shadowEngine.isCurrent(documentID: glide.documentID, cursorToken: glide.cursorToken)
        else { return nil }
        return glide
    }

    /// The Delete swipe in hand, while the cursor is still where it has been working.
    private func currentSweep() -> Sweep? {
        guard let sweep,
              shadowEngine.isCurrent(documentID: sweep.documentID, cursorToken: sweep.cursorToken)
        else { return nil }
        return sweep
    }

    /// What the last Delete swipe took out, until the next edit or cursor move.
    private func currentSweepUndo() -> SweepUndo? {
        guard let sweepUndo, sweepUndo.generation == editGeneration,
              shadowEngine.isCurrent(documentID: sweepUndo.documentID, cursorToken: sweepUndo.cursorToken)
        else { return nil }
        return sweepUndo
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
        if reevaluatesAutoCap {
            shift.applyAutoCapitalization(autoCapWouldApply())
        }
        // A record that no longer stands is let go, so nothing typed outlives its use.
        if glide != nil, currentGlide() == nil { glide = nil }
        if sweepUndo != nil, currentSweepUndo() == nil { sweepUndo = nil }
        if let touchDeleted, touchDeleted.generation != editGeneration { self.touchDeleted = nil }
        // Only the Backspace that made it reads it, and it has by now.
        lastRemoved = nil
        let pinned = pinnedBar()
        var bar: YapQuickTypeBarState?
        if quickTypeMode == .inline {
            if refreshesQuickType || pinned != nil { quickType = computeQuickType() }
            bar = quickType
        } else if let pinned {
            // The engine's own bar is shown at once: it is not worked out on any queue.
            quickType = pinned
        } else if quickTypeGeneration != editGeneration || quickType.isPinned {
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
            isReturnEnabled: returnEnabled(),
            nextBackspaceDelay: nextBackspaceDelay,
            backspaceStep: backspaceStep,
            trackpadStep: trackpadStep,
            reconcile: reconcile,
            needsReconcileRetry: needsReconcileRetry,
            pinnedQuickType: pinned
        )
    }

    // MARK: Edits

    private func noteLocalEdit() {
        reconcilesSinceLocalEdit = 0
        editGeneration &+= 1
        settled = nil
    }

    private func insert(_ text: String, now: TimeInterval) {
        bridge.insertText(text)
        noteOwnEdit(inserted: !text.isEmpty)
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
        noteOwnEdit(inserted: !text.isEmpty)
        shadowEngine.recordReplace(deleting: count, inserting: text, now: now)
        noteLocalEdit()
    }

    /// The keyboard changed the text. What the host said of it before no longer holds, and
    /// nothing is selected any more: an insert replaces a selection and a delete removes it.
    ///
    /// After an insert made while the host agreed with the shadow, the shadow is the text
    /// before the cursor: the rest of the action is decided from it, without asking a host
    /// that has had no time to show the edit yet. After a delete the host is asked, since
    /// only it knows whether the field is now empty.
    private func noteOwnEdit(inserted: Bool) {
        forgetTextReads()
        selection = .none
        if inserted, hostAgreedAtLastLook, shadowEngine.isEnabled {
            trustsShadow = true
        } else if !inserted {
            trustsShadow = false
        }
    }

    private func plainDelete(now: TimeInterval) -> YapTypingResult.Event {
        let hadSelection = hasSelection
        bridge.deleteBackward()
        noteOwnEdit(inserted: false)
        lastRemoved = nil
        if !hadSelection {
            // Deleting a selection leaves the text before it as it was.
            lastRemoved = shadowEngine.recordDelete(graphemes: 1, now: now)
        }
        shadowEngine.invalidateTransientRecords()
        noteLocalEdit()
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
        case glide(GlideRecord)
        case smartDash(SmartDashUndo)
        case autoPeriod(AutoPeriodUndo)
        case replacement(LastAutoReplacement)

        var expectedTail: String {
            switch self {
            case .glide(let record): return record.inserted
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
        // A swiped word comes out whole, with the space that went in before it.
        if let record = currentGlide() {
            return .glide(record)
        }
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
        case .glide(let record):
            let count = record.inserted.count
            for _ in 0..<count {
                bridge.deleteBackward()
            }
            noteOwnEdit(inserted: false)
            shadowEngine.recordDelete(graphemes: count, now: now)
            shadowEngine.invalidateTransientRecords()
            noteLocalEdit()
            glide = nil
            lastRemoved = record.inserted
            return .undidGlide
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
        let isWhereItWasPressed = !hasSelection
            && hostDocumentID() == deferred.documentID
            && shadowEngine.isCurrent(documentID: deferred.documentID, cursorToken: deferred.cursorToken)
            && shadowEngine.hostContextIsExplained(
                proxyBefore: hostBefore(),
                hasText: hostHasText(),
                documentID: hostDocumentID()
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
            trackpadBefore = hostBefore()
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
