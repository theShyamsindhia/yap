import XCTest
@testable import YapCore

/// The shadow buffer against hosts that report their text late, as `nil`, cut short, or
/// wrongly (spec section 3.5).
final class YapTextShadowEngineTests: XCTestCase {
    private let doc = "doc-1"

    /// An engine in a field the host reports as holding `text` before the cursor.
    private func makeEngine(hostText text: String = "") -> YapTextShadowEngine {
        var engine = YapTextShadowEngine()
        engine.beginDocument(id: doc, enabled: true)
        engine.reconcile(proxyBefore: text, hasText: !text.isEmpty, documentID: doc, now: 0)
        return engine
    }

    private func context(
        _ engine: YapTextShadowEngine,
        proxy: String?,
        hasText: Bool = true,
        document: String? = nil,
        after: String? = nil
    ) -> YapEffectiveContext {
        engine.effectiveContextBefore(
            proxyBefore: proxy, hasText: hasText, documentID: document ?? doc, proxyAfter: after
        )
    }

    private func verify(
        _ engine: YapTextShadowEngine,
        _ expected: String,
        proxy: String?,
        hasText: Bool = true,
        now: TimeInterval = 1
    ) -> YapTailVerification {
        engine.verifyTail(
            expected,
            proxyBefore: proxy,
            hasText: hasText,
            documentID: doc,
            cursorToken: engine.shadow.cursorToken,
            now: now
        )
    }

    // MARK: - Field start

    func testAnEmptyHostFieldIsTheFieldStart() {
        var engine = YapTextShadowEngine()
        engine.beginDocument(id: doc, enabled: true)
        XCTAssertEqual(engine.reconcile(proxyBefore: "", hasText: false, documentID: doc, now: 0), .fieldReset)
        XCTAssertEqual(engine.reconcile(proxyBefore: "", hasText: false, documentID: doc, now: 0.1), .inSync)
        XCTAssertTrue(engine.tailStartsAtFieldStart)
        XCTAssertTrue(context(engine, proxy: "", hasText: false).isFieldStart)
    }

    func testANilContextInAnEmptyFieldIsTheFieldStart() {
        var engine = YapTextShadowEngine()
        engine.beginDocument(id: doc, enabled: true)
        XCTAssertEqual(engine.reconcile(proxyBefore: nil, hasText: false, documentID: doc, now: 0), .fieldReset)
        XCTAssertTrue(context(engine, proxy: nil, hasText: false).isFieldStart)
    }

    func testAnExistingDocumentIsAdoptedFromTheHost() {
        let engine = makeEngine(hostText: "Hello wor")
        XCTAssertEqual(engine.shadow.tail, "Hello wor")
        XCTAssertTrue(engine.shadow.pendingOperations.isEmpty)
        // The host may be showing only part of the document.
        XCTAssertFalse(engine.tailStartsAtFieldStart)
    }

    func testAHostLongerThanTheTailLimitIsAdoptedTruncated() {
        let long = String(repeating: "abcdefghij", count: 10)
        let engine = makeEngine(hostText: long)
        XCTAssertEqual(engine.shadow.tail.count, YapTextShadow.maxTailGraphemes)
        XCTAssertTrue(long.hasSuffix(engine.shadow.tail))
    }

    // MARK: - Local edits

    func testInsertsAndDeletesUpdateTheShadowAtOnce() {
        var engine = makeEngine()
        engine.recordInsert("H", now: 1.0)
        engine.recordInsert("i", now: 1.1)
        XCTAssertEqual(engine.shadow.tail, "Hi")
        XCTAssertEqual(engine.shadow.expectedProxyTail, "Hi")
        XCTAssertEqual(engine.shadow.pendingOperations.map(\.sequence), [1, 2])
        XCTAssertEqual(engine.shadow.pendingOperations.map(\.kind), [.insert, .insert])
        XCTAssertEqual(engine.shadow.pendingOperations[1].beforeTail, "H")
        XCTAssertEqual(engine.shadow.pendingOperations[1].afterTail, "Hi")
        XCTAssertEqual(engine.shadow.pendingOperations[1].inserted, "i")
        XCTAssertEqual(engine.shadow.pendingOperations[1].timestamp, 1.1)

        XCTAssertEqual(engine.recordDelete(graphemes: 1, now: 1.2), "i")
        XCTAssertEqual(engine.shadow.tail, "H")
        XCTAssertEqual(engine.shadow.pendingOperations.last?.kind, .delete)
        XCTAssertEqual(engine.shadow.pendingOperations.last?.deleted, "i")
    }

    func testReplaceIsOneJournalEntry() {
        var engine = makeEngine(hostText: "see teh")
        engine.recordReplace(deleting: 3, inserting: "the ", now: 1)
        XCTAssertEqual(engine.shadow.tail, "see the ")
        XCTAssertEqual(engine.shadow.pendingOperations.count, 1)
        XCTAssertEqual(engine.shadow.pendingOperations[0].kind, .replace)
        XCTAssertEqual(engine.shadow.pendingOperations[0].deleted, "teh")
        XCTAssertEqual(engine.shadow.pendingOperations[0].inserted, "the ")
    }

    func testDeletingMoreThanIsKnownEmptiesTheTailWithoutCrashing() {
        var engine = makeEngine(hostText: "ab")
        XCTAssertEqual(engine.recordDelete(graphemes: 5, now: 1), "ab")
        XCTAssertEqual(engine.shadow.tail, "")
        XCTAssertEqual(engine.recordDelete(graphemes: 1, now: 1.1), "")
    }

    func testTheTailIsBoundedTo64GraphemeClusters() {
        var engine = makeEngine()
        for index in 0..<40 {
            engine.recordInsert(index.isMultiple(of: 2) ? "👨‍👩‍👧" : "é", now: Double(index))
        }
        engine.recordInsert(String(repeating: "x", count: 50), now: 41)
        XCTAssertEqual(engine.shadow.tail.count, 64)
        XCTAssertTrue(engine.shadow.tail.hasSuffix("xxx"))
        XCTAssertFalse(engine.tailStartsAtFieldStart)
    }

    func testTheJournalIsBoundedTo16Operations() {
        var engine = makeEngine()
        for index in 0..<40 {
            engine.recordInsert("a", now: Double(index) * 0.01)
        }
        XCTAssertEqual(engine.shadow.pendingOperations.count, YapTextShadow.maxPendingOperations)
        XCTAssertEqual(engine.shadow.pendingOperations.last?.sequence, 40)
        XCTAssertEqual(engine.shadow.pendingOperations.first?.sequence, 25)
    }

    // MARK: - Effective context

    func testAHostThatEndsWithTheShadowTailIsUsed() {
        var engine = makeEngine(hostText: "Hello wor")
        engine.recordInsert("l", now: 1)
        let effective = context(engine, proxy: "Hello worl")
        XCTAssertEqual(effective.source, .host)
        XCTAssertEqual(effective.relation, .confirmed)
        XCTAssertEqual(effective.text, "Hello worl")
    }

    func testAStalePrefixKeepsTheShadowTail() {
        var engine = makeEngine(hostText: "Hello wor")
        engine.recordInsert("l", now: 1)
        engine.recordInsert("d", now: 1.1)
        // WhatsApp still shows what it showed two key presses ago.
        let effective = context(engine, proxy: "Hello wor")
        XCTAssertEqual(effective.source, .shadow)
        XCTAssertEqual(effective.relation, .lagging)
        XCTAssertEqual(effective.text, "Hello world")
    }

    func testAHostOneEditBehindAtTheFieldStartDoesNotLookLikeAnEmptyField() {
        var engine = makeEngine()
        engine.recordInsert("H", now: 1)
        // The host has not heard of the first letter yet.
        let effective = context(engine, proxy: "", hasText: false)
        XCTAssertEqual(effective.text, "H")
        XCTAssertFalse(effective.isFieldStart)
        XCTAssertEqual(effective.relation, .lagging)
    }

    func testANilContextUsesTheShadowForTheSameDocumentOnly() {
        var engine = makeEngine(hostText: "Hello")
        engine.recordInsert("!", now: 1)
        let same = context(engine, proxy: nil)
        XCTAssertEqual(same.source, .shadow)
        XCTAssertEqual(same.relation, .unobservable)
        XCTAssertEqual(same.text, "Hello!")

        let other = context(engine, proxy: nil, document: "another-document")
        XCTAssertEqual(other.source, .unknown)
        XCTAssertEqual(other.text, "")
        XCTAssertFalse(other.isFieldStart)
    }

    func testANilContextAloneIsNeverAnEmptyDocument() {
        var engine = makeEngine(hostText: "Hello. ")
        XCTAssertEqual(engine.reconcile(proxyBefore: nil, hasText: true, documentID: doc, now: 2), .unobservable)
        XCTAssertEqual(engine.shadow.tail, "Hello. ")
        XCTAssertFalse(context(engine, proxy: nil).isFieldStart)
    }

    func testANilContextWithNoShadowIsUnknownRatherThanEmpty() {
        var engine = YapTextShadowEngine()
        engine.beginDocument(id: doc, enabled: true)
        let effective = context(engine, proxy: nil, hasText: true)
        XCTAssertEqual(effective.source, .unknown)
        XCTAssertFalse(effective.isFieldStart)
    }

    func testAnExplicitEmptyContextWithTextAfterItIsTheFieldStart() {
        var engine = YapTextShadowEngine()
        engine.beginDocument(id: doc, enabled: true)
        engine.reconcile(proxyBefore: "", hasText: true, documentID: doc, proxyAfter: "rest", now: 0)
        XCTAssertTrue(context(engine, proxy: "", hasText: true, after: "rest").isFieldStart)
        // Without anything after it, an empty context in a document with text proves nothing.
        var blind = YapTextShadowEngine()
        blind.beginDocument(id: doc, enabled: true)
        blind.reconcile(proxyBefore: "", hasText: true, documentID: doc, now: 0)
        XCTAssertFalse(context(blind, proxy: "", hasText: true).isFieldStart)
    }

    func testATruncatedWindowThatAgreesWithTheShadowKeepsTheLongerShadow() {
        var engine = makeEngine(hostText: "Hello world")
        let effective = context(engine, proxy: "rld")
        XCTAssertEqual(effective.source, .shadow)
        XCTAssertEqual(effective.relation, .truncated)
        XCTAssertEqual(effective.text, "Hello world")
        XCTAssertEqual(engine.reconcile(proxyBefore: "rld", hasText: true, documentID: doc, now: 1), .inSync)
        XCTAssertEqual(engine.shadow.tail, "Hello world")
    }

    func testAnEmptyContextRightAfterALineBreakIsAShortWindowNotAContradiction() {
        var engine = makeEngine()
        engine.recordInsert("Hi", now: 1)
        engine.recordInsert("\n", now: 1.1)
        let effective = context(engine, proxy: "", hasText: true)
        XCTAssertEqual(effective.text, "Hi\n")
        XCTAssertEqual(effective.relation, .truncated)
        XCTAssertEqual(engine.reconcile(proxyBefore: "", hasText: true, documentID: doc, now: 1.2), .inSync)
        XCTAssertEqual(engine.shadow.tail, "Hi\n")
    }

    func testAHostThatChangedOnItsOwnWithNothingPendingIsBelieved() {
        let engine = makeEngine(hostText: "Hello")
        let effective = context(engine, proxy: "Pasted text")
        XCTAssertEqual(effective.source, .host)
        XCTAssertEqual(effective.text, "Pasted text")
    }

    func testAContradictoryHostWithEditsPendingDoesNotOverrideTheShadow() {
        var engine = makeEngine(hostText: "Hello")
        engine.recordInsert("!", now: 1)
        let effective = context(engine, proxy: "Something else")
        XCTAssertEqual(effective.source, .shadow)
        XCTAssertEqual(effective.relation, .contradictory)
        XCTAssertEqual(effective.text, "Hello!")
    }

    func testAStaleHostAfterADeleteIsNotMistakenForTheCurrentState() {
        var engine = makeEngine(hostText: "aaa")
        engine.recordDelete(graphemes: 1, now: 1)
        // "aaa" also ends with "aa": the longer journal state wins.
        XCTAssertEqual(context(engine, proxy: "aaa").relation, .lagging)
        XCTAssertEqual(context(engine, proxy: "aa").relation, .confirmed)
    }

    // MARK: - Reconciliation

    func testAOneCallbackLagIsAcceptedAndRetried() {
        var engine = makeEngine()
        engine.recordInsert("a", now: 1.0)
        XCTAssertEqual(
            engine.reconcile(proxyBefore: "", hasText: false, documentID: doc, now: 1.01),
            .lagging(retry: 0)
        )
        XCTAssertEqual(engine.shadow.pendingOperations.count, 1)
        XCTAssertEqual(engine.shadow.tail, "a")
        XCTAssertEqual(engine.reconcile(proxyBefore: "a", hasText: true, documentID: doc, now: 1.02), .inSync)
        XCTAssertTrue(engine.shadow.pendingOperations.isEmpty)
        XCTAssertNil(engine.shadow.expectedProxyTail)
        XCTAssertEqual(engine.shadow.lastHostSync, 1.02)
    }

    func testAPartialCatchUpConfirmsTheEditsTheHostShows() {
        var engine = makeEngine()
        engine.recordInsert("a", now: 1.0)
        engine.recordInsert("b", now: 1.1)
        engine.recordInsert("c", now: 1.2)
        XCTAssertEqual(
            engine.reconcile(proxyBefore: "ab", hasText: true, documentID: doc, now: 1.25),
            .lagging(retry: 0)
        )
        XCTAssertEqual(engine.shadow.pendingOperations.map(\.inserted), ["c"])
        XCTAssertEqual(engine.shadow.tail, "abc")
    }

    func testAMismatchAfterTwoRetriesInvalidatesEverythingAndRebuildsFromTheHost() {
        var engine = makeEngine()
        engine.recordInsert("abc ", now: 1.0)
        let token = engine.shadow.cursorToken
        engine.lastAutoReplacement = LastAutoReplacement(
            original: "abd", replacement: "abc", triggerSuffix: " ", kind: .correction,
            documentID: doc, cursorToken: token, timestamp: 1.0
        )
        engine.autoSpace = AutoSpaceMetadata(active: true, expectedTail: "c ", documentID: doc, cursorToken: token)
        engine.autoPeriodUndo = AutoPeriodUndo(expectedTail: ". ", documentID: doc, cursorToken: token, timestamp: 1)
        engine.smartDashUndo = SmartDashUndo(expectedTail: "—", documentID: doc, cursorToken: token, timestamp: 1)

        XCTAssertEqual(engine.reconcile(proxyBefore: "xyz", hasText: true, documentID: doc, now: 1.01), .lagging(retry: 1))
        XCTAssertNotNil(engine.lastAutoReplacement)
        XCTAssertEqual(engine.reconcile(proxyBefore: "xyz", hasText: true, documentID: doc, now: 1.02), .lagging(retry: 2))
        XCTAssertEqual(engine.shadow.tail, "abc ")

        let outcome = engine.reconcile(proxyBefore: "xyz", hasText: true, documentID: doc, now: 1.03)
        XCTAssertEqual(outcome, .rebuiltFromHost)
        XCTAssertTrue(outcome.invalidatedRecords)
        XCTAssertEqual(engine.shadow.tail, "xyz")
        XCTAssertTrue(engine.shadow.pendingOperations.isEmpty)
        XCTAssertNil(engine.lastAutoReplacement)
        XCTAssertFalse(engine.autoSpace.active)
        XCTAssertNil(engine.autoPeriodUndo)
        XCTAssertNil(engine.smartDashUndo)
        XCTAssertNotEqual(engine.shadow.cursorToken, token)
        XCTAssertEqual(engine.mismatchRetries, 0)
    }

    func testAHostThatIgnoresAnEditOnlyCountsAgainstItAfterTheGracePeriod() {
        var engine = makeEngine()
        engine.recordInsert("a", now: 1.0)
        func tick(_ now: TimeInterval) -> YapShadowReconcileOutcome {
            engine.reconcile(proxyBefore: "", hasText: false, documentID: doc, now: now)
        }
        XCTAssertEqual(tick(1.10), .lagging(retry: 0))
        XCTAssertEqual(tick(1.30), .lagging(retry: 0))
        XCTAssertEqual(tick(1.36), .lagging(retry: 1))
        XCTAssertEqual(tick(1.50), .lagging(retry: 2))
        XCTAssertEqual(tick(1.60), .rebuiltFromHost)
        XCTAssertEqual(engine.shadow.tail, "")
        XCTAssertTrue(engine.tailStartsAtFieldStart)
    }

    func testACatchUpResetsTheRetryCount() {
        var engine = makeEngine()
        engine.recordInsert("abc", now: 1.0)
        _ = engine.reconcile(proxyBefore: "xyz", hasText: true, documentID: doc, now: 1.01)
        _ = engine.reconcile(proxyBefore: "xyz", hasText: true, documentID: doc, now: 1.02)
        XCTAssertEqual(engine.mismatchRetries, 2)
        XCTAssertEqual(engine.reconcile(proxyBefore: "abc", hasText: true, documentID: doc, now: 1.03), .inSync)
        XCTAssertEqual(engine.mismatchRetries, 0)
    }

    func testAContradictionWithNothingPendingRebuildsAtOnce() {
        var engine = makeEngine(hostText: "Hello")
        let token = engine.shadow.cursorToken
        XCTAssertEqual(
            engine.reconcile(proxyBefore: "Pasted", hasText: true, documentID: doc, now: 1),
            .rebuiltFromHost
        )
        XCTAssertEqual(engine.shadow.tail, "Pasted")
        XCTAssertNotEqual(engine.shadow.cursorToken, token)
    }

    func testAHostThatGrewBeforeTheTailIsAdoptedInFull() {
        var engine = makeEngine(hostText: "world")
        XCTAssertEqual(engine.reconcile(proxyBefore: "Hello world", hasText: true, documentID: doc, now: 1), .inSync)
        XCTAssertEqual(engine.shadow.tail, "Hello world")
    }

    func testAnExplicitEmptyHostResetsTheFieldStartAndTheRecords() {
        var engine = makeEngine(hostText: "Sent message")
        let token = engine.shadow.cursorToken
        engine.autoSpace = AutoSpaceMetadata(active: true, expectedTail: "e ", documentID: doc, cursorToken: token)
        XCTAssertEqual(engine.reconcile(proxyBefore: "", hasText: false, documentID: doc, now: 2), .fieldReset)
        XCTAssertEqual(engine.shadow.tail, "")
        XCTAssertTrue(engine.tailStartsAtFieldStart)
        XCTAssertFalse(engine.autoSpace.active)
        XCTAssertNotEqual(engine.shadow.cursorToken, token)
    }

    func testAnEmptyReportWhileAnEditIsPendingIsLagNotAReset() {
        var engine = makeEngine()
        engine.recordInsert("Hello", now: 1.0)
        XCTAssertEqual(
            engine.reconcile(proxyBefore: nil, hasText: false, documentID: doc, now: 1.05),
            .lagging(retry: 0)
        )
        XCTAssertEqual(engine.shadow.tail, "Hello")
    }

    func testADifferentDocumentRebuildsFromTheHost() {
        var engine = makeEngine(hostText: "First document")
        engine.recordInsert("!", now: 1)
        XCTAssertEqual(
            engine.reconcile(proxyBefore: "Second", hasText: true, documentID: "doc-2", now: 2),
            .rebuiltFromHost
        )
        XCTAssertEqual(engine.shadow.documentID, "doc-2")
        XCTAssertEqual(engine.shadow.tail, "Second")
        XCTAssertTrue(engine.shadow.pendingOperations.isEmpty)
    }

    // MARK: - Exact-tail guard

    func testATailTheHostShowsIsVerified() {
        var engine = makeEngine(hostText: "see ")
        engine.recordInsert("the ", now: 1)
        XCTAssertEqual(verify(engine, "the ", proxy: "see the "), .verified)
        XCTAssertTrue(verify(engine, "the ", proxy: "see the ").allowsImmediateUndo)
    }

    func testATailBehindANilOrShortWindowIsTrustedFromTheShadow() {
        var engine = makeEngine(hostText: "see ")
        engine.recordInsert("the ", now: 1)
        XCTAssertEqual(verify(engine, "the ", proxy: nil), .trustedLimitedHost)
        XCTAssertEqual(verify(engine, "the ", proxy: "e "), .trustedLimitedHost)
        XCTAssertTrue(verify(engine, "the ", proxy: nil).allowsImmediateUndo)
        XCTAssertTrue(verify(engine, "the ", proxy: "e ").allowsInFlowEdit)
    }

    func testATailTheHostHasNotCaughtUpWithAllowsTypingEditsButNotUndo() {
        var engine = makeEngine(hostText: "see te")
        engine.recordInsert("h", now: 1.0)
        let verdict = verify(engine, "teh", proxy: "see te", now: 1.1)
        XCTAssertEqual(verdict, .trustedLaggingHost)
        XCTAssertTrue(verdict.allowsInFlowEdit)
        XCTAssertFalse(verdict.allowsImmediateUndo)
    }

    func testAHostThatHasIgnoredAnEditPastTheGracePeriodIsNotTrusted() {
        var engine = makeEngine(hostText: "abc ")
        engine.recordInsert("teh", now: 1.0)
        // A full field drops the insert. Deleting three characters now would eat real text.
        let verdict = verify(engine, "teh", proxy: "abc ", now: 1.4)
        XCTAssertEqual(verdict, .awaitingHost)
        XCTAssertFalse(verdict.allowsInFlowEdit)
        XCTAssertFalse(verdict.allowsImmediateUndo)
    }

    func testAContradictoryHostBlocksDestructiveEdits() {
        var engine = makeEngine(hostText: "see ")
        engine.recordInsert("teh", now: 1)
        XCTAssertEqual(verify(engine, "teh", proxy: "something else", now: 1.01), .awaitingHost)

        var settled = makeEngine(hostText: "see teh")
        settled.autoSpace = .inactive
        XCTAssertEqual(verify(settled, "teh", proxy: "see tea"), .mismatch)
    }

    func testAnAbsentTailAStaleTokenOrAnotherDocumentIsAMismatch() {
        var engine = makeEngine(hostText: "see the ")
        XCTAssertEqual(verify(engine, "teh ", proxy: "see the "), .mismatch)
        XCTAssertEqual(verify(engine, "", proxy: "see the "), .mismatch)

        let staleToken = engine.shadow.cursorToken
        engine.recordCursorMove()
        XCTAssertEqual(
            engine.verifyTail(
                "the ", proxyBefore: "see the ", hasText: true, documentID: doc, cursorToken: staleToken, now: 1
            ),
            .mismatch
        )

        let other = makeEngine(hostText: "see the ")
        XCTAssertEqual(
            other.verifyTail(
                "the ", proxyBefore: "see the ", hasText: true, documentID: "doc-2",
                cursorToken: other.shadow.cursorToken, now: 1
            ),
            .mismatch
        )
    }

    func testAnEmptyHostNeverVerifiesATail() {
        var engine = makeEngine(hostText: "see the ")
        XCTAssertEqual(verify(engine, "the ", proxy: "", hasText: false), .mismatch)
    }

    // MARK: - Invalidation

    func testACursorMoveForgetsTheTailTheJournalAndEveryRecord() {
        var engine = makeEngine(hostText: "Hello")
        engine.recordInsert(" ", now: 1)
        let token = engine.shadow.cursorToken
        engine.lastAutoReplacement = LastAutoReplacement(
            original: "helo", replacement: "Hello", triggerSuffix: " ", kind: .suggestion,
            documentID: doc, cursorToken: token, timestamp: 1
        )
        engine.autoSpace = AutoSpaceMetadata(active: true, expectedTail: "o ", documentID: doc, cursorToken: token)
        engine.recordCursorMove()
        XCTAssertEqual(engine.shadow.tail, "")
        XCTAssertTrue(engine.shadow.pendingOperations.isEmpty)
        XCTAssertNil(engine.lastAutoReplacement)
        XCTAssertFalse(engine.autoSpace.active)
        XCTAssertFalse(engine.isCurrent(documentID: doc, cursorToken: token))
        XCTAssertTrue(engine.isCurrent(documentID: doc, cursorToken: engine.shadow.cursorToken))
    }

    func testWipeForgetsEverything() {
        var engine = makeEngine(hostText: "Hello")
        engine.recordInsert("!", now: 1)
        engine.autoPeriodUndo = AutoPeriodUndo(
            expectedTail: ". ", documentID: doc, cursorToken: engine.shadow.cursorToken, timestamp: 1
        )
        engine.wipe()
        XCTAssertEqual(engine.shadow.tail, "")
        XCTAssertNil(engine.shadow.documentID)
        XCTAssertTrue(engine.shadow.pendingOperations.isEmpty)
        XCTAssertNil(engine.shadow.expectedProxyTail)
        XCTAssertNil(engine.autoPeriodUndo)
        XCTAssertFalse(engine.tailStartsAtFieldStart)
    }

    func testARestrictedFieldHoldsNothing() {
        var engine = YapTextShadowEngine()
        engine.beginDocument(id: doc, enabled: false)
        XCTAssertFalse(engine.isEnabled)
        engine.recordInsert("hunter2", now: 1)
        engine.recordReplace(deleting: 0, inserting: "secret", now: 1.1)
        XCTAssertEqual(engine.recordDelete(graphemes: 1, now: 1.2), "")
        XCTAssertEqual(engine.shadow.tail, "")
        XCTAssertTrue(engine.shadow.pendingOperations.isEmpty)
        XCTAssertEqual(engine.reconcile(proxyBefore: "hunter2", hasText: true, documentID: doc, now: 2), .disabled)
        XCTAssertEqual(engine.shadow.tail, "")
        XCTAssertEqual(verify(engine, "2", proxy: "hunter2"), .mismatch)
        // Decisions still read the host, which is all there is.
        XCTAssertEqual(context(engine, proxy: "hunter2").source, .host)
    }

    func testBeginningADocumentClearsTheOneBefore() {
        var engine = makeEngine(hostText: "Private note")
        let token = engine.shadow.cursorToken
        engine.beginDocument(id: "doc-2", enabled: true)
        XCTAssertEqual(engine.shadow.tail, "")
        XCTAssertEqual(engine.shadow.documentID, "doc-2")
        XCTAssertNotEqual(engine.shadow.cursorToken, token)
    }

    // MARK: - Never logged

    func testNothingTypedAppearsInDebugOutput() {
        let secret = "zebracrossing"
        var engine = makeEngine(hostText: secret)
        engine.recordInsert(secret, now: 1)
        let token = engine.shadow.cursorToken
        engine.lastAutoReplacement = LastAutoReplacement(
            original: secret, replacement: secret, triggerSuffix: " ", kind: .correction,
            documentID: doc, cursorToken: token, timestamp: 1
        )
        engine.autoSpace = AutoSpaceMetadata(active: true, expectedTail: secret, documentID: doc, cursorToken: token)
        engine.autoPeriodUndo = AutoPeriodUndo(expectedTail: secret, documentID: doc, cursorToken: token, timestamp: 1)
        engine.smartDashUndo = SmartDashUndo(expectedTail: secret, documentID: doc, cursorToken: token, timestamp: 1)
        let effective = context(engine, proxy: secret + secret)

        var output = ""
        dump(engine, to: &output)
        dump(effective, to: &output)
        let values: [Any] = [
            engine.shadow, engine.shadow.pendingOperations, engine.shadow.pendingOperations[0],
            engine.lastAutoReplacement as Any, engine.autoSpace, engine.autoPeriodUndo as Any,
            engine.smartDashUndo as Any, effective
        ]
        for value in values {
            output += String(describing: value)
            output += String(reflecting: value)
            output += "\(value)"
            dump(value, to: &output)
        }
        XCTAssertFalse(output.isEmpty)
        XCTAssertFalse(output.contains(secret), "typed text leaked into debug output")
        XCTAssertTrue(output.contains("YapTextShadow(tail: 26 graphemes"))
    }
}
