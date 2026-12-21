import CoreGraphics
import Foundation
import XCTest
@testable import YapCore

/// Quantitative performance and regression tests for Yap's native iOS keyboard hot paths:
///   1. Synchronous `UITextDocumentProxy` XPC read budgets per keystroke
///   2. Sub-2ms main-thread touch-to-text latency across arbiter + hitbox + coordinator
///   3. Layout engine LRU caching and memory purging
///   4. O(1) `YapKeyboardCorrectorEngine` snapshot copying with CoW isolation
///   5. Bounded shadow buffer memory and secure-field zero-retention guarantees
final class YapKeyboardPerformanceTests: XCTestCase {

    // MARK: - Counting Proxy Bridge

    private final class CountingTextBridge: YapTextInputBridge {
        var text: String = ""
        var selectedTextValue: String? = nil
        var docID: String? = "perf-doc-1"

        private(set) var documentIdentifierReads = 0
        private(set) var beforeReads = 0
        private(set) var afterReads = 0
        private(set) var hasTextReads = 0
        private(set) var selectedTextReads = 0
        private(set) var insertWrites = 0
        private(set) var deleteWrites = 0

        var totalReads: Int {
            documentIdentifierReads + beforeReads + afterReads + hasTextReads + selectedTextReads
        }

        func resetCounts() {
            documentIdentifierReads = 0
            beforeReads = 0
            afterReads = 0
            hasTextReads = 0
            selectedTextReads = 0
            insertWrites = 0
            deleteWrites = 0
        }

        var documentContextBeforeInput: String? {
            beforeReads += 1
            return text
        }

        var documentContextAfterInput: String? {
            afterReads += 1
            return ""
        }

        var selectedText: String? {
            selectedTextReads += 1
            return selectedTextValue
        }

        var hasText: Bool {
            hasTextReads += 1
            return !text.isEmpty
        }

        var documentIdentifier: String? {
            documentIdentifierReads += 1
            return docID
        }

        func insertText(_ inserted: String) {
            insertWrites += 1
            text += inserted
        }

        func deleteBackward() {
            deleteWrites += 1
            if !text.isEmpty { text.removeLast() }
        }

        func adjustTextPosition(byCharacterOffset offset: Int) {}
    }

    private final class FastNoOpSpellChecker: YapSpellChecking, @unchecked Sendable {
        func isMisspelled(_ word: String, language: String) -> Bool { false }
        func guesses(forWord word: String, language: String) -> [String] { [] }
        func completions(forPartialWord partial: String, language: String) -> [String] { [] }
    }

    // MARK: - Pillar 1: Synchronous XPC Bridge Read Budget

    func testSteadyStateLetterKeystrokeUsesAtMostTwoProxyReads() {
        let bridge = CountingTextBridge()
        let coordinator = YapTypingSessionCoordinator(
            bridge: bridge,
            spellChecker: FastNoOpSpellChecker(),
            traits: YapTextFieldTraits(),
            now: 1.0
        )
        coordinator.quickTypeMode = .deferred

        // Prime with one letter so the field is non-empty (steady-state typing).
        _ = coordinator.handleCharacter("h", now: 1.1)
        bridge.resetCounts()

        // Type 20 ordinary lowercase letters and read both `quickTypeRequest` and
        // `lastKnownCharacterBeforeCursor` after each keystroke (matching `YapKeyboardTypingSession`).
        let letters = Array("elloworldperformance")
        let interval: TimeInterval = 0.05
        var now: TimeInterval = 1.2
        var lettersThatReadTheHost = 0
        for ch in letters {
            let readsBefore = bridge.totalReads
            let result = coordinator.handleCharacter(String(ch), now: now)
            XCTAssertTrue(result.contains(.inserted))
            XCTAssertNotNil(coordinator.quickTypeRequest)
            XCTAssertEqual(coordinator.lastKnownCharacterBeforeCursor, ch)
            let reads = bridge.totalReads - readsBefore
            // Never more than 1 `documentIdentifier` + 1 `documentContextBeforeInput` for a key.
            XCTAssertLessThanOrEqual(reads, 2, "letter \(ch) read the host \(reads) times")
            if reads > 0 { lettersThatReadTheHost += 1 }
            now += interval
        }

        // The unified touch path: a letter in running text goes in with ZERO proxy reads
        // while the host was seen to agree with the shadow. No host callback ever arrives
        // in this test, so the only reads left are the 350 ms staleness fallback looking
        // at the host again, and each of those looks is the perf pass's two-read budget:
        // 1 `documentIdentifier` + 1 `documentContextBeforeInput`, zero
        // `documentContextAfterInput`, zero `hasText`, zero `selectedText`.
        let staleLooks = Int((Double(letters.count) * interval / YapTextShadowEngine.laggingHostGrace).rounded(.up))
        XCTAssertEqual(bridge.insertWrites, letters.count)
        XCTAssertGreaterThan(lettersThatReadTheHost, 0, "a host that never calls back is still looked at")
        XCTAssertLessThanOrEqual(lettersThatReadTheHost, staleLooks)
        XCTAssertEqual(bridge.documentIdentifierReads, lettersThatReadTheHost)
        XCTAssertEqual(bridge.beforeReads, lettersThatReadTheHost)
        XCTAssertEqual(bridge.afterReads, 0, "ordinary letter typing must never read documentContextAfterInput")
        XCTAssertEqual(bridge.hasTextReads, 0, "non-empty prefix must never trigger redundant hasText XPC read")
        XCTAssertEqual(bridge.selectedTextReads, 0, "ordinary letters must never read selectedText")
        XCTAssertLessThanOrEqual(
            bridge.totalReads, staleLooks * 2,
            "expected zero proxy reads per steady-state letter and <= 2 per staleness look, got \(bridge.totalReads) for \(letters.count) keys"
        )
    }

    /// With the host calling back after every key, as a real text field does, the touch
    /// path asks it nothing at all, and what each callback asks stays inside the perf
    /// pass's budget: the document, the text before the cursor and the selection, once
    /// each, never `hasText` or the text after the cursor while there is text before it.
    func testLettersWithHostCallbacksUseZeroTouchPathReadsAndThreeReadCallbacks() {
        let bridge = CountingTextBridge()
        let coordinator = YapTypingSessionCoordinator(
            bridge: bridge,
            spellChecker: FastNoOpSpellChecker(),
            traits: YapTextFieldTraits(),
            now: 1.0
        )
        coordinator.quickTypeMode = .deferred
        _ = coordinator.handleCharacter("h", now: 1.1)
        _ = coordinator.handleHostCallback(now: 1.105)

        var now: TimeInterval = 1.2
        for ch in "elloworldperformance" {
            bridge.resetCounts()
            _ = coordinator.handleCharacter(String(ch), now: now)
            XCTAssertNotNil(coordinator.quickTypeRequest)
            XCTAssertEqual(coordinator.lastKnownCharacterBeforeCursor, ch)
            XCTAssertEqual(bridge.totalReads, 0, "letter \(ch) read the host on the touch path")
            XCTAssertEqual(bridge.insertWrites, 1)

            bridge.resetCounts()
            _ = coordinator.handleHostCallback(now: now + 0.004)
            XCTAssertEqual(bridge.documentIdentifierReads, 1)
            XCTAssertEqual(bridge.beforeReads, 1)
            XCTAssertEqual(bridge.selectedTextReads, 1)
            XCTAssertEqual(bridge.hasTextReads, 0)
            XCTAssertEqual(bridge.afterReads, 0)
            now += 0.12
        }
    }

    /// Space, punctuation and Backspace look before they act, and ask nothing twice:
    /// once the edit is in, what it left is worked out, not read back from the host.
    func testSpacePunctuationAndBackspaceReadNothingAfterTheirEdit() {
        let bridge = CountingTextBridge()
        let coordinator = YapTypingSessionCoordinator(
            bridge: bridge,
            spellChecker: FastNoOpSpellChecker(),
            traits: YapTextFieldTraits(),
            now: 1.0
        )
        coordinator.quickTypeMode = .deferred
        var now: TimeInterval = 1.1
        for ch in "hello" {
            _ = coordinator.handleCharacter(String(ch), now: now)
            _ = coordinator.handleHostCallback(now: now + 0.004)
            now += 0.1
        }

        func budget(_ name: String, _ action: () -> Void) {
            bridge.resetCounts()
            action()
            _ = coordinator.quickTypeRequest
            _ = coordinator.lastKnownCharacterBeforeCursor
            XCTAssertLessThanOrEqual(bridge.documentIdentifierReads, 1, name)
            XCTAssertLessThanOrEqual(bridge.beforeReads, 1, name)
            XCTAssertLessThanOrEqual(bridge.selectedTextReads, 1, name)
            XCTAssertEqual(bridge.hasTextReads, 0, name)
            XCTAssertEqual(bridge.afterReads, 0, name)
            _ = coordinator.handleHostCallback(now: now + 0.004)
            now += 0.1
        }

        budget("space") { _ = coordinator.handleSpace(now: now) }
        budget("letter after space") { _ = coordinator.handleCharacter("w", now: now) }
        budget("comma") { _ = coordinator.handleCharacter(",", now: now) }
        budget("backspace") {
            _ = coordinator.handleBackspaceDown(now: now)
            _ = coordinator.handleBackspaceUp(now: now + 0.02)
        }
        budget("backspace again") {
            _ = coordinator.handleBackspaceDown(now: now)
            _ = coordinator.handleBackspaceUp(now: now + 0.02)
        }
        XCTAssertEqual(bridge.text, "Hello ")
        XCTAssertEqual(coordinator.lastKnownCharacterBeforeCursor, " ")
    }

    func testQuickTypeRequestAndHitboxCharacterPerformZeroProxyReadsAfterEdit() {
        let bridge = CountingTextBridge()
        let coordinator = YapTypingSessionCoordinator(
            bridge: bridge,
            spellChecker: FastNoOpSpellChecker(),
            now: 1.0
        )
        coordinator.quickTypeMode = .deferred
        _ = coordinator.handleCharacter("t", now: 1.1)
        _ = coordinator.handleCharacter("e", now: 1.2)
        _ = coordinator.handleCharacter("s", now: 1.3)
        bridge.resetCounts()

        let request = coordinator.quickTypeRequest
        let lastChar = coordinator.lastKnownCharacterBeforeCursor
        XCTAssertEqual(request?.contextBefore, "Tes")
        XCTAssertEqual(lastChar, "s")
        XCTAssertEqual(bridge.totalReads, 0, "post-edit quickTypeRequest and hitbox context must use projected local state")
    }

    func testReturnKeyEnabledShortCircuitsHasTextProxyRead() {
        let bridge = CountingTextBridge()
        let autoReturnTraits = YapTextFieldTraits(enablesReturnKeyAutomatically: true)
        let coordinator = YapTypingSessionCoordinator(
            bridge: bridge,
            spellChecker: FastNoOpSpellChecker(),
            traits: autoReturnTraits,
            now: 1.0
        )
        coordinator.quickTypeMode = .deferred
        XCTAssertFalse(coordinator.isReturnEnabled)

        _ = coordinator.handleCharacter("a", now: 1.1)
        bridge.resetCounts()

        // Shadow tail is non-empty -> `isReturnEnabled` is true without an XPC `hasText` read.
        XCTAssertTrue(coordinator.isReturnEnabled)
        XCTAssertEqual(bridge.hasTextReads, 0)
    }

    // MARK: - Pillar 2 & 3: Layout Cache & Touch Arbiter Efficiency

    func testLayoutEngineCacheProducesIdenticalSnapshotsAndPurgesCleanly() {
        YapKeyLayoutEngine.purgeLayoutCache()
        let request = YapKeyLayoutRequest(
            availableWidth: 393,
            availableHeight: 268,
            keyboardType: .default,
            showsGlobe: true,
            showsMic: true
        )

        let uncached = YapKeyLayoutEngine.layout(request)
        let cached = YapKeyLayoutEngine.layout(request)
        XCTAssertEqual(uncached, cached)
        XCTAssertEqual(uncached.letterKeyIndices.count, 26)

        // Purge and recompute: must remain identical.
        YapKeyLayoutEngine.purgeLayoutCache()
        let rebuilt = YapKeyLayoutEngine.layout(request)
        XCTAssertEqual(uncached, rebuilt)
    }

    func testTouchArbiterNoOpLayoutUpdateIsZeroCost() {
        let request = YapKeyLayoutRequest(availableWidth: 393, availableHeight: 268)
        var arbiter = YapTouchArbiter(layout: request)
        let effects = arbiter.updateLayout(request)
        XCTAssertTrue(effects.isEmpty)
        XCTAssertEqual(arbiter.layer, .letters)
    }

    // MARK: - Pillar 1: O(1) Corrector Snapshot Copy & CoW Isolation

    func testCorrectorSnapshotCopyIsFastAndIsolated() {
        let lexicon = (0..<200).map { i -> YapSupplementaryLexiconEntry in
            let suffix = String(UnicodeScalar(97 + (i % 26))!) + String(UnicodeScalar(97 + ((i / 26) % 26))!)
            return YapSupplementaryLexiconEntry(userInput: "abbr\(suffix)", documentText: "expanded\(suffix)")
        }
        let learned = (0..<100).map { i -> YapLearnedCorrection in
            let suffix = String(UnicodeScalar(97 + (i % 26))!) + String(UnicodeScalar(97 + ((i / 26) % 26))!)
            return YapLearnedCorrection(heard: "typo\(suffix)", intended: "fixed\(suffix)", count: 3)
        }
        var engine = YapKeyboardCorrectorEngine(
            spellChecker: FastNoOpSpellChecker(),
            lexicon: lexicon,
            learnedCorrections: learned
        )

        // Snapshot copy must be O(1) ARC retain, not copying 4 dictionaries per keystroke.
        let start = CFAbsoluteTimeGetCurrent()
        var copies: [YapKeyboardCorrectorEngine] = []
        copies.reserveCapacity(1_000)
        for _ in 0..<1_000 {
            copies.append(engine)
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1_000
        XCTAssertEqual(copies.count, 1_000)
        XCTAssertLessThan(elapsedMs, 50.0, "1,000 corrector snapshot copies took \(elapsedMs) ms")

        // Mutating the original must NOT leak into previously captured snapshots (CoW safety).
        let snapshot = engine
        engine.suppress("teh")
        engine.updateSupplementaryLexicon([YapSupplementaryLexiconEntry(userInput: "omw", documentText: "On my way!")])

        let ctx = YapCorrectorContext(contextBefore: "abbrca", startsAtFieldStart: true)
        XCTAssertEqual(snapshot.autoCorrection(in: ctx)?.replacement, "expandedca")
        XCTAssertNil(engine.autoCorrection(in: ctx))
    }

    // MARK: - Pillar 4: Memory Budget & Restricted-Field Zero Retention

    func testShadowEngineRemainsStrictlyBoundedAcrossLongTypingSessions() {
        var shadow = YapTextShadowEngine()
        shadow.beginDocument(id: "long-doc", enabled: true)

        for i in 0..<500 {
            shadow.recordInsert("a", now: TimeInterval(i) * 0.05)
        }

        XCTAssertLessThanOrEqual(shadow.shadow.tail.count, YapTextShadow.maxTailGraphemes)
        XCTAssertLessThanOrEqual(shadow.shadow.pendingOperations.count, YapTextShadow.maxPendingOperations)
    }

    func testDisappearAndSecureFieldsRetainZeroTypedState() {
        let bridge = CountingTextBridge()
        let coordinator = YapTypingSessionCoordinator(
            bridge: bridge,
            spellChecker: FastNoOpSpellChecker(),
            now: 1.0
        )
        coordinator.quickTypeMode = .deferred
        _ = coordinator.handleCharacter("s", now: 1.1)
        _ = coordinator.handleCharacter("e", now: 1.2)
        XCTAssertEqual(coordinator.lastKnownCharacterBeforeCursor, "e")

        _ = coordinator.handleDisappear()
        XCTAssertNil(coordinator.lastKnownCharacterBeforeCursor)
        XCTAssertTrue(coordinator.shadowEngine.shadow.tail.isEmpty)
        XCTAssertTrue(coordinator.shadowEngine.shadow.pendingOperations.isEmpty)

        // Secure field never retains text in shadow or projected context.
        let secureBridge = CountingTextBridge()
        let secureCoordinator = YapTypingSessionCoordinator(
            bridge: secureBridge,
            spellChecker: FastNoOpSpellChecker(),
            traits: YapTextFieldTraits(isSecureTextEntry: true),
            now: 1.0
        )
        secureCoordinator.quickTypeMode = .deferred
        _ = secureCoordinator.handleCharacter("p", now: 1.1)
        _ = secureCoordinator.handleCharacter("w", now: 1.2)
        XCTAssertNil(secureCoordinator.lastKnownCharacterBeforeCursor)
        XCTAssertNil(secureCoordinator.quickTypeRequest)
        XCTAssertTrue(secureCoordinator.shadowEngine.shadow.tail.isEmpty)
    }

    func testEnteringSecureFieldViaTraitsChangeWipesCorrectorSessionAndProjectedContext() {
        struct CompletionStubChecker: YapSpellChecking {
            func isMisspelled(_ word: String, language: String) -> Bool {
                word.lowercased() == "teh"
            }
            func guesses(forWord word: String, language: String) -> [String] {
                word.lowercased() == "teh" ? ["the"] : []
            }
            func completions(forPartialWord partial: String, language: String) -> [String] {
                partial.lowercased() == "alp" ? ["alpha", "alpine"] : []
            }
        }

        let bridge = CountingTextBridge()
        let coordinator = YapTypingSessionCoordinator(
            bridge: bridge,
            spellChecker: CompletionStubChecker(),
            now: 1.0
        )

        // 1. Trigger autocorrection ("teh" -> "the") and undo it with Backspace so "teh" is session-suppressed.
        for (offset, ch) in "teh".enumerated() {
            _ = coordinator.handleCharacter(String(ch), now: 1.1 + Double(offset) * 0.05)
        }
        _ = coordinator.handleSpace(now: 1.3)
        _ = coordinator.handleBackspaceDown(now: 1.35)
        _ = coordinator.handleBackspaceUp(now: 1.4)
        XCTAssertTrue(coordinator.corrector.isSuppressed("teh"))

        // 2. Type "alp" and accept "alpine" from slot 2 so "alpine" enters recentlyAccepted.
        _ = coordinator.handleSpace(now: 1.45)
        for (offset, ch) in "alp".enumerated() {
            _ = coordinator.handleCharacter(String(ch), now: 1.5 + Double(offset) * 0.05)
        }
        let barBeforeAccept = coordinator.quickType
        XCTAssertEqual(barBeforeAccept.slots[1]?.text, "alpha")
        XCTAssertEqual(barBeforeAccept.slots[2]?.text, "alpine")
        _ = coordinator.handleSuggestionTap(slot: 2, now: 1.7)

        let probeContext = YapCorrectorContext(contextBefore: "alp", policy: YapTextFieldTraits().policy)
        XCTAssertEqual(coordinator.corrector.barState(in: probeContext).slots[1]?.text, "alpine")
        XCTAssertEqual(coordinator.lastKnownCharacterBeforeCursor, " ")

        // 3. Transition the same document into a secure text field without changing documentID.
        let result = coordinator.handleTraitsChanged(YapTextFieldTraits(isSecureTextEntry: true), now: 2.0)
        XCTAssertEqual(result.events, [.wiped])
        XCTAssertNil(coordinator.lastKnownCharacterBeforeCursor)
        XCTAssertNil(coordinator.quickTypeRequest)
        XCTAssertTrue(coordinator.shadowEngine.shadow.tail.isEmpty)
        XCTAssertTrue(coordinator.corrector.sessionSuppressed.isEmpty)
        XCTAssertFalse(coordinator.corrector.isSuppressed("teh"))

        // Recently accepted words were also wiped, so checker order ("alpha" first) is restored.
        XCTAssertEqual(coordinator.corrector.barState(in: probeContext).slots[1]?.text, "alpha")

        // 4. Typing inside the secure field keeps ProjectedContext, shadow, and suppressions empty.
        _ = coordinator.handleCharacter("p", now: 2.1)
        _ = coordinator.handleCharacter("w", now: 2.2)
        XCTAssertNil(coordinator.lastKnownCharacterBeforeCursor)
        XCTAssertNil(coordinator.quickTypeRequest)
        XCTAssertTrue(coordinator.shadowEngine.shadow.tail.isEmpty)
        XCTAssertTrue(coordinator.corrector.sessionSuppressed.isEmpty)
    }

    // MARK: - Pillar 1 & 5: Sub-2ms End-to-End Keystroke Hot-Path Budget

    func testEndToEndKeystrokeHotPathStaysWellUnderTwoMillisecondsPerKey() {
        let request = YapKeyLayoutRequest(
            availableWidth: 393,
            availableHeight: 268,
            showsGlobe: true,
            showsMic: true
        )
        var arbiter = YapTouchArbiter(layout: request)
        let bridge = CountingTextBridge()
        let coordinator = YapTypingSessionCoordinator(
            bridge: bridge,
            spellChecker: FastNoOpSpellChecker(),
            now: 1.0
        )
        coordinator.quickTypeMode = .deferred

        let word = Array("quickbrownfoxjumpsoverthelazydog")
        var keyCenters: [Character: CGPoint] = [:]
        for ch in Set(word) {
            if let key = arbiter.snapshot.key(typing: String(ch)) {
                keyCenters[ch] = CGPoint(x: key.visualFrame.midX, y: key.visualFrame.midY)
            }
        }

        let iterations = 500
        var touchID: UInt64 = 1
        var now: TimeInterval = 2.0
        let start = CFAbsoluteTimeGetCurrent()
        for i in 0..<iterations {
            let ch = word[i % word.count]
            let point = keyCenters[ch]!
            let began = arbiter.touchBegan(YapTouchEvent(touchID: touchID, point: point, timestamp: now))
            let ended = arbiter.touchEnded(YapTouchEvent(touchID: touchID, point: point, timestamp: now + 0.03))
            for effect in began + ended {
                if case .commitCharacter(let commit) = effect {
                    _ = coordinator.handleCharacter(commit.base, now: now + 0.03, isShiftChord: commit.isShiftChord)
                    _ = coordinator.quickTypeRequest
                    _ = coordinator.lastKnownCharacterBeforeCursor
                }
            }
            touchID &+= 1
            now += 0.05
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1_000
        let msPerKey = elapsedMs / Double(iterations)
        print(String(format: "YapKeyboard hot path: %.3f ms/keystroke (%.1f us) over %d keys", msPerKey, msPerKey * 1_000, iterations))

        XCTAssertEqual(bridge.insertWrites, iterations)
        XCTAssertLessThan(msPerKey, 2.0, "Hot path exceeded 2ms budget: \(msPerKey) ms/keystroke")
    }
}
