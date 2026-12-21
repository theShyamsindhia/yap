import XCTest
@testable import YapCore

/// How much the keyboard asks of the text field for each key.
///
/// In the extension every read of `UITextDocumentProxy` is made on the main thread, between
/// the finger lifting and the letter appearing. A letter in running text needs none of
/// them: it deletes nothing, corrects nothing and eats no space. These tests count the
/// reads with a recording bridge and hold the keyboard to that.
final class YapTypingLatencyTests: XCTestCase {
    private func makeCoordinator(
        _ bridge: RecordingTextBridge,
        traits: YapTextFieldTraits = YapTextFieldTraits(),
        deferred: Bool = true
    ) -> YapTypingSessionCoordinator {
        let coordinator = YapTypingSessionCoordinator(
            bridge: bridge, spellChecker: MockSpellChecker(), traits: traits, now: 0
        )
        // As the keyboard runs it: the bar is worked out off the touch path.
        if deferred { coordinator.quickTypeMode = .deferred }
        return coordinator
    }

    /// One key press the way the keyboard makes it: the key itself, then what the session
    /// asks for straight after (the bar's next request, the hitbox model's previous
    /// character, Return), all in the same turn of the run loop.
    private func press(
        _ letter: String, on coordinator: YapTypingSessionCoordinator, at now: TimeInterval
    ) -> YapTypingResult {
        let result = coordinator.handleCharacter(letter, now: now)
        _ = coordinator.quickTypeRequest
        _ = coordinator.typingContext.text.last
        _ = result.isReturnEnabled
        return result
    }

    // MARK: - The ten letters

    func testALetterInTheMiddleOfAWordAsksTheHostNothingAndGoesInFirst() {
        let bridge = RecordingTextBridge()
        let coordinator = makeCoordinator(bridge)
        var now = 1.0
        var readsInKeyPresses = 0
        var contextReadsInKeyPresses = 0
        var selectionReadsInKeyPresses = 0
        var readsInCallbacks = 0

        for (index, letter) in "helloearth".enumerated() {
            now += 0.12
            bridge.reset()
            let result = press(String(letter), on: coordinator, at: now)
            XCTAssertEqual(result.events, [.inserted])
            let calls = bridge.calls
            // The character is on its way before anything else is asked or done, and
            // nothing at all is asked: not the text before the cursor, not the selection,
            // not whether the field has text, not which document it is.
            XCTAssertEqual(calls, [.insert(index == 0 ? "H" : String(letter))], "letter \(index + 1)")
            XCTAssertEqual(bridge.readsBeforeFirstEdit, [], "letter \(index + 1): nothing read before the insert")
            XCTAssertEqual(bridge.readsAfterLastEdit, [], "letter \(index + 1): nothing read after the insert")
            readsInKeyPresses += bridge.reads.count
            contextReadsInKeyPresses += bridge.reads.filter { $0 == .contextBefore }.count
            selectionReadsInKeyPresses += bridge.reads.filter { $0 == .selectedText }.count

            // `textDidChange`, a moment later and off the touch path: one look at the host.
            bridge.reset()
            coordinator.handleHostCallback(now: now + 0.004)
            _ = coordinator.quickTypeRequest
            _ = coordinator.typingContext
            XCTAssertEqual(Set(bridge.reads).count, bridge.reads.count, "nothing is asked twice in one callback")
            XCTAssertLessThanOrEqual(bridge.reads.count, 5)
            readsInCallbacks += bridge.reads.count
        }

        XCTAssertEqual(bridge.text, "Helloearth")
        XCTAssertEqual(coordinator.shadowEngine.shadow.tail, "Helloearth")
        // Ten letters, and the host was asked nothing on the touch path: the keyboard
        // looked at the field when it appeared, and each callback since has looked again.
        XCTAssertEqual(readsInKeyPresses, 0)
        XCTAssertEqual(contextReadsInKeyPresses, 0)
        XCTAssertEqual(selectionReadsInKeyPresses, 0)
        XCTAssertLessThanOrEqual(readsInCallbacks, 50, "five things, once each, per callback")
        print("Typing latency: 10 letters, \(readsInKeyPresses) host reads on the touch path "
            + "(\(contextReadsInKeyPresses) of the text before the cursor, \(selectionReadsInKeyPresses) of the selection); "
            + "\(readsInCallbacks) reads in the 10 host callbacks that follow, off the touch path")
    }

    func testFastTypingNeedsNoCallbackBetweenLetters() {
        // Two thumbs, 30 ms apart, and the host has not called back once.
        let bridge = RecordingTextBridge()
        let coordinator = makeCoordinator(bridge)
        var now = 1.0
        for (index, letter) in "helloearth".enumerated() {
            now += 0.03
            bridge.reset()
            _ = press(String(letter), on: coordinator, at: now)
            XCTAssertEqual(bridge.reads, [], "letter \(index + 1)")
        }
        XCTAssertEqual(bridge.text, "Helloearth")
    }

    func testAHostThatHasNotCalledBackIsLookedAtAgainBeforeLong() {
        // No callbacks at all, at an ordinary pace: once the host has had
        // `laggingHostGrace` to show the first letter, the next key looks at it again.
        let bridge = RecordingTextBridge()
        let coordinator = makeCoordinator(bridge)
        var now = 1.0
        var lettersThatLooked: [Int] = []
        for (index, letter) in "helloearth".enumerated() {
            now += 0.12
            bridge.reset()
            _ = press(String(letter), on: coordinator, at: now)
            if !bridge.readsBeforeFirstEdit.isEmpty { lettersThatLooked.append(index + 1) }
            // Never twice in one key press, and never after the insert.
            XCTAssertEqual(Set(bridge.reads).count, bridge.reads.count)
            XCTAssertEqual(bridge.readsAfterLastEdit, [])
        }
        XCTAssertEqual(bridge.text, "Helloearth")
        // 120 ms apart: the first letter is 360 ms old when the fourth is pressed.
        XCTAssertEqual(lettersThatLooked.first, 4)
        XCTAssertGreaterThan(lettersThatLooked.count, 1, "and again after that")
        XCTAssertLessThan(lettersThatLooked.count, 5, "but not for every letter")
        for letter in lettersThatLooked {
            XCTAssertTrue([4, 7, 10].contains(letter), "letter \(letter)")
        }
        XCTAssertEqual(YapTextShadowEngine.laggingHostGrace, 0.350)
    }

    // MARK: - What the fast path must not change

    func testLettersTypedOnTheFastPathAreTheSameLetters() {
        // The same sentence through a keyboard whose host calls back after every key and
        // through one whose host never does: the same text and the same Shift.
        func run(callbacks: Bool) -> (String, YapShiftState, [YapTypingResult.Event]) {
            let bridge = RecordingTextBridge()
            let coordinator = makeCoordinator(bridge, deferred: false)
            var events: [YapTypingResult.Event] = []
            var now = 1.0
            for character in "hello teh world. i went home" {
                now += 0.1
                let result = character == " "
                    ? coordinator.handleSpace(now: now)
                    : coordinator.handleCharacter(String(character), now: now)
                events += result.events
                if callbacks { coordinator.handleHostCallback(now: now + 0.005) }
            }
            return (bridge.text, coordinator.shiftState, events)
        }
        let withCallbacks = run(callbacks: true)
        let without = run(callbacks: false)
        XCTAssertEqual(withCallbacks.0, "Hello the world. I went home")
        XCTAssertEqual(without.0, withCallbacks.0)
        XCTAssertEqual(without.1, withCallbacks.1)
        XCTAssertEqual(without.2, withCallbacks.2)
        XCTAssertTrue(withCallbacks.2.contains(.autocorrected))
    }

    func testACapitalAfterAFullStopStillComesFromTheShadow() {
        let bridge = RecordingTextBridge()
        let coordinator = makeCoordinator(bridge)
        var now = 1.0
        for character in "ok. go" {
            now += 0.1
            if character == " " {
                coordinator.handleSpace(now: now)
            } else {
                coordinator.handleCharacter(String(character), now: now)
            }
            coordinator.handleHostCallback(now: now + 0.005)
        }
        XCTAssertEqual(bridge.text, "Ok. Go")
        XCTAssertEqual(coordinator.shiftState, .off)
    }

    func testTextSelectedBetweenTwoKeysIsSeenBeforeTheNextLetter() {
        let bridge = RecordingTextBridge(text: "hello world")
        let coordinator = makeCoordinator(bridge)
        coordinator.handleCharacter("s", now: 1)
        coordinator.handleHostCallback(now: 1.01)
        XCTAssertEqual(bridge.text, "hello worlds")

        // The user selects "worlds": `selectionDidChange` tells the keyboard.
        bridge.real.moveCursor(toGraphemeOffset: 6)
        bridge.real.selectForward(graphemes: 6)
        coordinator.handleHostCallback(now: 1.5)

        bridge.reset()
        coordinator.handleCharacter("x", now: 1.6)
        XCTAssertFalse(bridge.readsBeforeFirstEdit.isEmpty, "a selection is not typed over blind")
        XCTAssertEqual(bridge.text, "hello x")
        // And the letter after it is an ordinary one again.
        coordinator.handleHostCallback(now: 1.61)
        bridge.reset()
        coordinator.handleCharacter("y", now: 1.7)
        XCTAssertEqual(bridge.reads, [])
        XCTAssertEqual(bridge.text, "hello xy")
    }

    func testAMovedCursorIsSeenBeforeTheNextLetter() {
        let bridge = RecordingTextBridge(text: "hello world")
        let coordinator = makeCoordinator(bridge)
        coordinator.handleCharacter("s", now: 1)
        coordinator.handleHostCallback(now: 1.01)
        bridge.real.moveCursor(toGraphemeOffset: 5)
        coordinator.handleHostCallback(now: 1.5)
        bridge.reset()
        coordinator.handleCharacter("s", now: 1.6)
        XCTAssertEqual(bridge.text, "hellos worlds")
        XCTAssertEqual(coordinator.shadowEngine.shadow.tail, "hellos")
        XCTAssertEqual(bridge.reads, [], "the callback already showed where the cursor is")
    }

    func testPunctuationSpaceAndDeleteStillLookBeforeTheyAct() {
        let bridge = RecordingTextBridge()
        let coordinator = makeCoordinator(bridge)
        var now = 1.0
        for letter in "teh" {
            now += 0.1
            coordinator.handleCharacter(String(letter), now: now)
            coordinator.handleHostCallback(now: now + 0.005)
        }
        // Space replaces "teh": that deletes, so the host is asked first.
        bridge.reset()
        let space = coordinator.handleSpace(now: now + 0.1)
        XCTAssertTrue(space.contains(.autocorrected))
        XCTAssertTrue(bridge.readsBeforeFirstEdit.contains(.contextBefore))
        XCTAssertEqual(bridge.text, "The ")
        // But nothing is asked again once the text has gone in.
        XCTAssertEqual(bridge.readsAfterLastEdit, [])

        coordinator.handleHostCallback(now: now + 0.11)
        bridge.reset()
        coordinator.handleBackspaceDown(now: now + 0.3)
        coordinator.handleBackspaceUp(now: now + 0.35)
        XCTAssertTrue(bridge.readsBeforeFirstEdit.contains(.contextBefore))
        // Backspace takes the correction back: what was typed, as it was typed.
        XCTAssertEqual(bridge.text, "Teh")
    }

    func testASecureFieldTypesAsItAlwaysDid() {
        // Nothing is shadowed there, so there is nothing to type on the strength of.
        let bridge = RecordingTextBridge()
        let coordinator = makeCoordinator(bridge, traits: YapTextFieldTraits(isSecureTextEntry: true))
        for (index, letter) in "secret".enumerated() {
            coordinator.handleCharacter(String(letter), now: 1 + Double(index) * 0.1)
        }
        XCTAssertEqual(bridge.text, "secret")
        XCTAssertEqual(coordinator.shadowEngine.shadow.tail, "")
    }

    func testReturnIsOnlyAskedAboutWhereItCanBeOff() {
        // An ordinary field: Return is always on, and the host is never asked.
        let ordinary = RecordingTextBridge()
        let coordinator = makeCoordinator(ordinary)
        ordinary.reset()
        XCTAssertTrue(coordinator.isReturnEnabled)
        XCTAssertEqual(ordinary.reads, [])

        // A field that switches Return off while empty: asked, until the shadow has text.
        let search = RecordingTextBridge()
        let searching = makeCoordinator(search, traits: YapTextFieldTraits(enablesReturnKeyAutomatically: true))
        search.reset()
        XCTAssertFalse(searching.isReturnEnabled)
        XCTAssertEqual(search.reads, [.hasText])
        searching.handleCharacter("a", now: 1)
        search.reset()
        XCTAssertTrue(searching.isReturnEnabled)
        XCTAssertEqual(search.reads, [])
    }

    // MARK: - The bar's queue

    func testACopyOfTheCorrectorSharesItsVocabularyInsteadOfCopyingIt() {
        var lexicon: [YapSupplementaryLexiconEntry] = []
        for index in 0..<2_000 {
            lexicon.append(YapSupplementaryLexiconEntry(userInput: "Name\(index)", documentText: "Name\(index)"))
        }
        let coordinator = YapTypingSessionCoordinator(
            bridge: RecordingTextBridge(), spellChecker: MockSpellChecker(), lexicon: lexicon, now: 0
        )
        // What the session hands the QuickType queue for every key: a copy.
        let job = coordinator.corrector
        XCTAssertTrue(job.sharesTables(with: coordinator.corrector), "one vocabulary, by reference")
        XCTAssertTrue(job.isKnownWord("Name1999"))

        // What the user does while a job is out does not touch what the job reads.
        coordinator.handleCharacter("a", now: 1)
        XCTAssertTrue(job.sharesTables(with: coordinator.corrector))
        coordinator.updateSupplementaryLexicon([])
        XCTAssertFalse(job.sharesTables(with: coordinator.corrector), "a new vocabulary is a new object")
        XCTAssertTrue(job.isKnownWord("Name1999"), "the job in flight keeps the one it was given")
        XCTAssertFalse(coordinator.corrector.isKnownWord("Name1999"))

        // Making a job is the same work whatever the vocabulary's size.
        let started = DispatchTime.now().uptimeNanoseconds
        var kept = 0
        for _ in 0..<10_000 {
            let copy = coordinator.corrector
            kept &+= copy.language.count
        }
        let perCopy = Double(DispatchTime.now().uptimeNanoseconds - started) / 10_000
        XCTAssertGreaterThan(kept, 0)
        XCTAssertLessThan(perCopy, 20_000, "nanoseconds for one copy")
    }
}
