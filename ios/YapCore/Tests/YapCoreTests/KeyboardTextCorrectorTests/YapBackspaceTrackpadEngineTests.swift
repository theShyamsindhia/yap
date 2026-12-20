import XCTest
@testable import YapCore

/// The held-Backspace schedule and word deletion, and the spacebar trackpad (spec section 3.7).
final class YapBackspaceTrackpadEngineTests: XCTestCase {
    // MARK: - Backspace schedule

    func testTheFirstRepeatWaits400Milliseconds() {
        XCTAssertEqual(YapBackspaceSchedule.delay(afterCharacterRepeats: 0, wordDeletes: 0), 0.400, accuracy: 1e-9)
        var engine = YapBackspaceEngine()
        XCTAssertEqual(engine.begin(), 0.400, accuracy: 1e-9)
        XCTAssertTrue(engine.isActive)
    }

    func testCharactersRepeatAt90MillisecondsThenAccelerateTo70AfterSixRepeats() {
        for repeats in 1...5 {
            XCTAssertEqual(
                YapBackspaceSchedule.delay(afterCharacterRepeats: repeats, wordDeletes: 0), 0.090,
                accuracy: 1e-9, "repeat \(repeats)"
            )
        }
        var previous = 0.090
        for repeats in 6...10 {
            let delay = YapBackspaceSchedule.delay(afterCharacterRepeats: repeats, wordDeletes: 0)
            XCTAssertLessThan(delay, previous, "repeat \(repeats)")
            XCTAssertGreaterThanOrEqual(delay, 0.070 - 1e-9, "repeat \(repeats)")
            previous = delay
        }
        XCTAssertEqual(YapBackspaceSchedule.delay(afterCharacterRepeats: 10, wordDeletes: 0), 0.070, accuracy: 1e-9)
    }

    func testWordsRepeatAt185MillisecondsThenAccelerateTo140AfterFiveDeletes() {
        // The eleventh character repeat is followed by the first word delete.
        XCTAssertEqual(YapBackspaceSchedule.delay(afterCharacterRepeats: 11, wordDeletes: 0), 0.185, accuracy: 1e-9)
        for words in 1...4 {
            XCTAssertEqual(
                YapBackspaceSchedule.delay(afterCharacterRepeats: 11, wordDeletes: words), 0.185,
                accuracy: 1e-9, "word \(words)"
            )
        }
        var previous = 0.185
        for words in 5...9 {
            let delay = YapBackspaceSchedule.delay(afterCharacterRepeats: 11, wordDeletes: words)
            XCTAssertLessThan(delay, previous, "word \(words)")
            previous = delay
        }
        XCTAssertEqual(YapBackspaceSchedule.delay(afterCharacterRepeats: 11, wordDeletes: 9), 0.140, accuracy: 1e-9)
        XCTAssertEqual(YapBackspaceSchedule.delay(afterCharacterRepeats: 11, wordDeletes: 40), 0.140, accuracy: 1e-9)
    }

    // MARK: - Backspace repeat

    func testElevenCharacterRepeatsThenWholeWords() {
        var engine = YapBackspaceEngine()
        engine.begin()
        var text = "one two three four five six seven eight nine ten"
        for tick in 1...11 {
            let step = engine.repeatTick(
                observedContext: text, hasText: true, effectiveContext: text, shadowHasContent: true
            )
            XCTAssertEqual(step.unit, .grapheme, "tick \(tick)")
            XCTAssertEqual(step.graphemesToDelete, 1, "tick \(tick)")
            XCTAssertFalse(step.isWordTransition)
            XCTAssertNil(step.stopReason)
            text.removeLast(step.graphemesToDelete)
        }
        XCTAssertEqual(engine.characterRepeats, 11)
        XCTAssertEqual(text, "one two three four five six seven eig")

        let first = engine.repeatTick(
            observedContext: text, hasText: true, effectiveContext: text, shadowHasContent: true
        )
        XCTAssertEqual(first.unit, .word)
        XCTAssertEqual(first.graphemesToDelete, 3)
        XCTAssertTrue(first.isWordTransition)
        XCTAssertEqual(first.nextDelay ?? 0, 0.185, accuracy: 1e-9)
        text.removeLast(first.graphemesToDelete)

        let second = engine.repeatTick(
            observedContext: text, hasText: true, effectiveContext: text, shadowHasContent: true
        )
        XCTAssertEqual(second.unit, .word)
        XCTAssertEqual(second.graphemesToDelete, 6, "the space and \"seven\"")
        XCTAssertFalse(second.isWordTransition)
        XCTAssertEqual(engine.wordDeletes, 2)
    }

    func testTheRepeatDelaysFollowTheSchedule() {
        var engine = YapBackspaceEngine()
        engine.begin()
        var text = String(repeating: "word ", count: 30)
        var delays: [TimeInterval] = []
        for _ in 1...22 {
            let step = engine.repeatTick(
                observedContext: text, hasText: true, effectiveContext: text, shadowHasContent: true
            )
            delays.append(step.nextDelay ?? -1)
            text.removeLast(step.graphemesToDelete)
        }
        let expected: [TimeInterval] = [
            0.090, 0.090, 0.090, 0.090, 0.090, 0.086, 0.082, 0.078, 0.074, 0.070, 0.185,
            0.185, 0.185, 0.185, 0.185, 0.176, 0.167, 0.158, 0.149, 0.140, 0.140, 0.140
        ]
        XCTAssertEqual(delays.count, expected.count)
        for (index, pair) in zip(delays, expected).enumerated() {
            XCTAssertEqual(pair.0, pair.1, accuracy: 1e-9, "tick \(index + 1)")
        }
    }

    func testItStopsWhenTheHostShowsTheSameContextForTwoTicks() {
        var engine = YapBackspaceEngine()
        engine.begin()
        func tick() -> YapBackspaceStep {
            engine.repeatTick(
                observedContext: "frozen text", hasText: true, effectiveContext: "frozen text", shadowHasContent: true
            )
        }
        XCTAssertEqual(tick().graphemesToDelete, 1)
        XCTAssertEqual(tick().graphemesToDelete, 1, "one unchanged tick is tolerated")
        XCTAssertEqual(engine.unchangedTicks, 1)
        let stopped = tick()
        XCTAssertEqual(stopped.stopReason, .staleProxy)
        XCTAssertEqual(stopped.graphemesToDelete, 0)
        XCTAssertNil(stopped.nextDelay)
        XCTAssertFalse(engine.isActive)
    }

    func testAHostOneTickBehindDoesNotStopTheRepeat() {
        var engine = YapBackspaceEngine()
        engine.begin()
        // Each tick sees what the previous tick left: always moving, one step late.
        let observations = ["abcdefgh", "abcdefgh", "abcdefg", "abcdef", "abcde", "abcd"]
        for (index, observed) in observations.enumerated() {
            let step = engine.repeatTick(
                observedContext: observed, hasText: true, effectiveContext: observed, shadowHasContent: true
            )
            XCTAssertNil(step.stopReason, "tick \(index + 1)")
            XCTAssertEqual(step.graphemesToDelete, 1)
        }
    }

    func testItStopsAtAnEmptyContext() {
        var engine = YapBackspaceEngine()
        engine.begin()
        let stopped = engine.repeatTick(
            observedContext: "", hasText: false, effectiveContext: "", shadowHasContent: false
        )
        XCTAssertEqual(stopped.stopReason, .emptyContext)
        XCTAssertFalse(engine.isActive)

        var blind = YapBackspaceEngine()
        blind.begin()
        XCTAssertEqual(
            blind.repeatTick(observedContext: nil, hasText: false, effectiveContext: "", shadowHasContent: false).stopReason,
            .emptyContext
        )
    }

    func testAnEmptyReportDoesNotStopItWhileTheShadowKnowsOfText() {
        var engine = YapBackspaceEngine()
        engine.begin()
        let step = engine.repeatTick(
            observedContext: "", hasText: false, effectiveContext: "still here", shadowHasContent: true
        )
        XCTAssertNil(step.stopReason)
        XCTAssertEqual(step.graphemesToDelete, 1)
    }

    func testANilContextKeepsDeletingWhileTheDocumentHasText() {
        var engine = YapBackspaceEngine()
        engine.begin()
        for _ in 0..<5 {
            let step = engine.repeatTick(
                observedContext: nil, hasText: true, effectiveContext: "", shadowHasContent: false
            )
            XCTAssertNil(step.stopReason)
            XCTAssertEqual(step.graphemesToDelete, 1)
        }
    }

    func testItStopsWhenTheTouchEnds() {
        var engine = YapBackspaceEngine()
        engine.begin()
        engine.end()
        let step = engine.repeatTick(
            observedContext: "abc", hasText: true, effectiveContext: "abc", shadowHasContent: true
        )
        XCTAssertEqual(step.stopReason, .cancelled)
        XCTAssertEqual(step.graphemesToDelete, 0)
    }

    func testItStopsRatherThanOverDeleteWhenAHostSplitsAGrapheme() {
        var engine = YapBackspaceEngine()
        engine.begin()
        let family = "a👨‍👩‍👧"
        XCTAssertEqual(
            engine.repeatTick(observedContext: family, hasText: true, effectiveContext: family, shadowHasContent: true)
                .graphemesToDelete,
            1
        )
        // A web view took only the last person out of the family.
        let split = "a👨‍👩"
        let stopped = engine.repeatTick(
            observedContext: split, hasText: true, effectiveContext: split, shadowHasContent: true
        )
        XCTAssertEqual(stopped.stopReason, .splitGrapheme)
        XCTAssertFalse(engine.isActive)
    }

    func testAWholeGraphemeDeleteIsNotASplit() {
        XCTAssertFalse(YapBackspaceEngine.isSplitGrapheme(previous: "a👨‍👩‍👧", current: "a", deletedGraphemes: 1))
        XCTAssertFalse(YapBackspaceEngine.isSplitGrapheme(previous: "abc", current: "ab", deletedGraphemes: 1))
        XCTAssertFalse(YapBackspaceEngine.isSplitGrapheme(previous: "abc", current: "abc", deletedGraphemes: 1))
        XCTAssertFalse(YapBackspaceEngine.isSplitGrapheme(previous: nil, current: "ab", deletedGraphemes: 1))
        XCTAssertTrue(YapBackspaceEngine.isSplitGrapheme(previous: "e\u{301}", current: "e", deletedGraphemes: 1))
        XCTAssertTrue(YapBackspaceEngine.isSplitGrapheme(previous: "🇮🇳", current: "🇮", deletedGraphemes: 1))
    }

    // MARK: - Word deletion

    private func wordLength(_ text: String) -> Int {
        YapBackspaceEngine.wordDeletionLength(in: text)
    }

    func testAWordIsARunOfLettersDigitsAndApostrophes() {
        XCTAssertEqual(wordLength("hello world"), 5)
        XCTAssertEqual(wordLength("room abc123"), 6)
        XCTAssertEqual(wordLength("i don't"), 5)
        XCTAssertEqual(wordLength("i don’t"), 5)
        XCTAssertEqual(wordLength("naïve café"), 4)
        XCTAssertEqual(wordLength("cafe\u{301}"), 4, "a combining accent is part of its letter")
        XCTAssertEqual(wordLength("日本語"), 3)
    }

    func testTrailingSpacesGoWithTheWordBeforeThem() {
        XCTAssertEqual(wordLength("hello world "), 6)
        XCTAssertEqual(wordLength("hello world   "), 8)
        XCTAssertEqual(wordLength("    "), 4)
        XCTAssertEqual(wordLength("tab\t"), 4)
    }

    func testPunctuationIsItsOwnRun() {
        XCTAssertEqual(wordLength("hello..."), 3)
        XCTAssertEqual(wordLength("wait?!"), 2)
        XCTAssertEqual(wordLength("hello, "), 2)
        XCTAssertEqual(wordLength("hello-world"), 5)
        XCTAssertEqual(wordLength("hello-"), 1)
        XCTAssertEqual(wordLength("#tag"), 3)
        XCTAssertEqual(wordLength("ok #"), 1)
        XCTAssertEqual(wordLength("(“quoted”)"), 2)
    }

    func testAnEmojiIsOneUnitHoweverManyScalarsItHas() {
        XCTAssertEqual(wordLength("hi 👍"), 1)
        XCTAssertEqual(wordLength("hi 👍👍"), 1)
        XCTAssertEqual(wordLength("hi 👍 "), 2)
        XCTAssertEqual(wordLength("hi 👨‍👩‍👧"), 1)
        XCTAssertEqual(wordLength("hi 🇮🇳"), 1)
        XCTAssertEqual(wordLength("hi 👍🏽"), 1)
        XCTAssertEqual(wordLength("press 1️⃣"), 1)
        XCTAssertEqual(wordLength("love ❤️"), 1)
        XCTAssertEqual(wordLength("great👍"), 1, "an emoji is not part of the word before it")
        XCTAssertEqual(wordLength("👍great"), 5)
    }

    func testANewlineIsAlwaysOneUnitAndNoRunCrossesOne() {
        XCTAssertEqual(wordLength("line\n"), 1)
        XCTAssertEqual(wordLength("line\n\n"), 1)
        XCTAssertEqual(wordLength("line\nnext"), 4)
        XCTAssertEqual(wordLength("line\n  "), 2, "the spaces go; the line break stays")
        XCTAssertEqual(wordLength("line\r\n"), 1)
    }

    func testNothingToDeleteInAnEmptyContext() {
        XCTAssertEqual(wordLength(""), 0)
    }

    func testWordDeletionCountsGraphemesNotUTF16Units() {
        let text = "ok 👨‍👩‍👧"
        XCTAssertEqual(wordLength(text), 1)
        XCTAssertEqual(String(text.suffix(1)).utf16.count, 8)
        var remaining = text
        remaining.removeLast(wordLength(remaining))
        XCTAssertEqual(remaining, "ok ")
    }

    // MARK: - Trackpad activation

    func testAStationaryHoldOf380MillisecondsBecomesTheTrackpad() {
        var trackpad = YapTrackpadEngine()
        trackpad.beginCandidate(x: 100, y: 20, now: 10)
        XCTAssertEqual(trackpad.phase, .candidate)
        XCTAssertFalse(trackpad.activateIfReady(now: 10.379))
        XCTAssertEqual(trackpad.phase, .candidate)
        XCTAssertTrue(trackpad.activateIfReady(now: 10.380))
        XCTAssertEqual(trackpad.phase, .active)
    }

    func testMovementWithinTheSlopKeepsTheCandidate() {
        var trackpad = YapTrackpadEngine()
        trackpad.beginCandidate(x: 100, y: 20, now: 10)
        XCTAssertEqual(trackpad.candidateMoved(x: 112, y: 20, now: 10.1), .candidate, "exactly 12 pt")
        XCTAssertEqual(trackpad.candidateMoved(x: 105, y: 26, now: 10.2), .candidate)
        XCTAssertEqual(trackpad.candidateMoved(x: 104, y: 21, now: 10.4), .active, "the hold completed")
    }

    func testMovementBeyondTheSlopCancelsAndTheTouchIsAnOrdinarySpace() {
        var trackpad = YapTrackpadEngine()
        trackpad.beginCandidate(x: 100, y: 20, now: 10)
        XCTAssertEqual(trackpad.candidateMoved(x: 113, y: 20, now: 10.1), .cancelled)
        XCTAssertFalse(trackpad.activateIfReady(now: 11), "a cancelled hold never activates")
        XCTAssertTrue(trackpad.end(), "it inserts a space after all")
        XCTAssertEqual(trackpad.phase, .idle)

        var diagonal = YapTrackpadEngine()
        diagonal.beginCandidate(x: 0, y: 0, now: 0)
        XCTAssertEqual(diagonal.candidateMoved(x: 9, y: 9, now: 0.1), .cancelled, "12.7 pt in a straight line")
    }

    func testASecondTouchCancelsCandidacyButNotAnActiveTrackpad() {
        var candidate = YapTrackpadEngine()
        candidate.beginCandidate(x: 0, y: 0, now: 0)
        candidate.secondTouchBegan()
        XCTAssertEqual(candidate.phase, .cancelled)
        XCTAssertTrue(candidate.end())

        var active = YapTrackpadEngine()
        active.beginCandidate(x: 0, y: 0, now: 0)
        active.activateIfReady(now: 0.4)
        active.secondTouchBegan()
        XCTAssertEqual(active.phase, .active)
    }

    func testAnActiveTrackpadNeverInsertsASpace() {
        var trackpad = YapTrackpadEngine()
        trackpad.beginCandidate(x: 0, y: 0, now: 0)
        trackpad.activateIfReady(now: 0.4)
        XCTAssertFalse(trackpad.end())
        XCTAssertEqual(trackpad.phase, .idle)

        var tap = YapTrackpadEngine()
        tap.beginCandidate(x: 0, y: 0, now: 0)
        XCTAssertTrue(tap.end(), "a quick tap is a space")
    }

    // MARK: - Trackpad velocity

    func testVelocityBands() {
        XCTAssertEqual(YapTrackpadEngine.pointsPerCharacter(velocity: 0), 10, accuracy: 1e-9)
        XCTAssertEqual(YapTrackpadEngine.pointsPerCharacter(velocity: 119), 10, accuracy: 1e-9)
        XCTAssertEqual(YapTrackpadEngine.pointsPerCharacter(velocity: 120), 10, accuracy: 1e-9)
        XCTAssertEqual(YapTrackpadEngine.pointsPerCharacter(velocity: 260), 7.75, accuracy: 1e-9)
        XCTAssertEqual(YapTrackpadEngine.pointsPerCharacter(velocity: 400), 5.5, accuracy: 1e-9)
        XCTAssertEqual(YapTrackpadEngine.pointsPerCharacter(velocity: 400.5), 3.5, accuracy: 1e-9)
        XCTAssertEqual(YapTrackpadEngine.pointsPerCharacter(velocity: 2000), 3.5, accuracy: 1e-9)
        XCTAssertEqual(YapTrackpadEngine.pointsPerCharacter(velocity: -260), 7.75, accuracy: 1e-9)
    }

    func testTheMiddleBandInterpolatesInAStraightLine() {
        var previous = 10.0
        for velocity in stride(from: 130.0, through: 400.0, by: 10.0) {
            let points = YapTrackpadEngine.pointsPerCharacter(velocity: velocity)
            XCTAssertLessThan(points, previous, "\(velocity) pt/s")
            let expected = 10 - 4.5 * (velocity - 120) / 280
            XCTAssertEqual(points, expected, accuracy: 1e-9)
            previous = points
        }
    }

    private func activeTrackpad(at now: TimeInterval = 0) -> YapTrackpadEngine {
        var trackpad = YapTrackpadEngine()
        trackpad.activate(now: now)
        return trackpad
    }

    func testSlowTravelMovesOneCharacterPerTenPoints() {
        var trackpad = activeTrackpad()
        let first = trackpad.accumulate(deltaX: 10, now: 0.1, contextBefore: "abc", contextAfter: "def")
        XCTAssertEqual(first.graphemeSteps, 1)
        XCTAssertEqual(first.utf16Offset, 1)
        XCTAssertFalse(first.clamped)

        let half = trackpad.accumulate(deltaX: 5, now: 0.2, contextBefore: "abcd", contextAfter: "ef")
        XCTAssertEqual(half, .none, "half a character is kept for later")
        let rest = trackpad.accumulate(deltaX: 5, now: 0.3, contextBefore: "abcd", contextAfter: "ef")
        XCTAssertEqual(rest.graphemeSteps, 1)
    }

    func testFastTravelMovesOneCharacterPerThreeAndAHalfPoints() {
        var trackpad = activeTrackpad()
        // 7 pt in 10 ms is 700 pt/s.
        let step = trackpad.accumulate(deltaX: 7, now: 0.01, contextBefore: "", contextAfter: "abcdef")
        XCTAssertEqual(step.graphemeSteps, 2)
        XCTAssertEqual(step.utf16Offset, 2)
    }

    func testMediumTravelUsesTheInterpolatedRate() {
        var trackpad = activeTrackpad()
        // 26 pt in 100 ms is 260 pt/s, so 7.75 pt per character.
        let step = trackpad.accumulate(deltaX: 26, now: 0.1, contextBefore: "", contextAfter: "abcdef")
        XCTAssertEqual(step.graphemeSteps, 3)
    }

    func testLeftwardTravelMovesBackwards() {
        var trackpad = activeTrackpad()
        let step = trackpad.accumulate(deltaX: -20, now: 0.2, contextBefore: "abc", contextAfter: "")
        XCTAssertEqual(step.graphemeSteps, -2)
        XCTAssertEqual(step.utf16Offset, -2)
    }

    func testReversingDirectionUsesTheLeftoverTravel() {
        var trackpad = activeTrackpad()
        _ = trackpad.accumulate(deltaX: 6, now: 0.1, contextBefore: "abc", contextAfter: "def")
        // 6 pt right then 6 pt left cancel out.
        XCTAssertEqual(trackpad.accumulate(deltaX: -6, now: 0.2, contextBefore: "abc", contextAfter: "def"), .none)
        XCTAssertEqual(
            trackpad.accumulate(deltaX: -10, now: 0.3, contextBefore: "abc", contextAfter: "def").graphemeSteps, -1
        )
    }

    // MARK: - Trackpad offsets

    func testOffsetsAreTheUTF16WidthOfTheGraphemesCrossed() {
        func offset(_ steps: Int, before: String?, after: String?) -> Int {
            YapTrackpadEngine.utf16Offset(graphemeSteps: steps, contextBefore: before, contextAfter: after).utf16Offset
        }
        XCTAssertEqual(offset(1, before: "", after: "abc"), 1)
        XCTAssertEqual(offset(1, before: "", after: "👍abc"), 2)
        XCTAssertEqual(offset(2, before: "", after: "👍abc"), 3)
        XCTAssertEqual(offset(1, before: "", after: "👨‍👩‍👧!"), 8)
        XCTAssertEqual(offset(1, before: "", after: "🇮🇳"), 4)
        XCTAssertEqual(offset(1, before: "", after: "e\u{301}x"), 2)
        XCTAssertEqual(offset(1, before: "", after: "👍🏽"), 4)
        XCTAssertEqual(offset(-1, before: "a👍", after: ""), -2)
        XCTAssertEqual(offset(-2, before: "a👍", after: ""), -3)
        XCTAssertEqual(offset(-1, before: "ok 👨‍👩‍👧", after: ""), -8)
        XCTAssertEqual(offset(-1, before: "line\r\n", after: ""), -2)
        XCTAssertEqual(offset(0, before: "abc", after: "abc"), 0)
    }

    func testAccumulatedTravelCrossesAnEmojiInOneStep() {
        var trackpad = activeTrackpad()
        let step = trackpad.accumulate(deltaX: -10, now: 0.1, contextBefore: "hi 👨‍👩‍👧", contextAfter: "")
        XCTAssertEqual(step.graphemeSteps, -1)
        XCTAssertEqual(step.utf16Offset, -8)
    }

    func testTravelIsClampedAtTheEndsOfTheDocument() {
        var trackpad = activeTrackpad()
        let pastTheEnd = trackpad.accumulate(deltaX: 50, now: 0.5, contextBefore: "abc", contextAfter: "de")
        XCTAssertEqual(pastTheEnd.graphemeSteps, 2)
        XCTAssertEqual(pastTheEnd.utf16Offset, 2)
        XCTAssertTrue(pastTheEnd.clamped)

        let atTheEnd = trackpad.accumulate(deltaX: 30, now: 1.0, contextBefore: "abcde", contextAfter: "")
        XCTAssertEqual(atTheEnd.graphemeSteps, 0)
        XCTAssertEqual(atTheEnd.utf16Offset, 0)
        XCTAssertTrue(atTheEnd.clamped)
        XCTAssertFalse(atTheEnd.firesSelectionHaptic)

        // Travel past the end is not saved up: the way back starts at once.
        let back = trackpad.accumulate(deltaX: -10, now: 1.5, contextBefore: "abcde", contextAfter: "")
        XCTAssertEqual(back.graphemeSteps, -1)

        var start = activeTrackpad()
        let pastTheStart = start.accumulate(deltaX: -40, now: 0.5, contextBefore: "a", contextAfter: "bc")
        XCTAssertEqual(pastTheStart.graphemeSteps, -1)
        XCTAssertTrue(pastTheStart.clamped)
    }

    /// Review finding: one UTF-16 unit per step was assumed when the context was `nil`. The
    /// next grapheme cluster may be an emoji or a ZWJ sequence, and one unit lands inside it.
    func testAnUnknownContextAfterTheCursorMovesNothingToTheRight() {
        var trackpad = activeTrackpad()
        let step = trackpad.accumulate(deltaX: 20, now: 0.2, contextBefore: "abc", contextAfter: nil)
        XCTAssertEqual(step.graphemeSteps, 0)
        XCTAssertEqual(step.utf16Offset, 0, "never 1: the unseen tail may start with 👨‍👩‍👧")
        XCTAssertTrue(step.stoppedForUnknownContext)
        XCTAssertFalse(step.clamped, "this is not known to be the end of the document")
        XCTAssertFalse(step.firesSelectionHaptic)

        // The dropped travel is not saved up, and the side that is known still works.
        let back = trackpad.accumulate(deltaX: -10, now: 0.4, contextBefore: "abc", contextAfter: nil)
        XCTAssertEqual(back.graphemeSteps, -1)
        XCTAssertEqual(back.utf16Offset, -1)
        XCTAssertFalse(back.stoppedForUnknownContext)
    }

    func testAnUnknownContextBeforeTheCursorMovesNothingToTheLeft() {
        var trackpad = activeTrackpad()
        let step = trackpad.accumulate(deltaX: -20, now: 0.2, contextBefore: nil, contextAfter: "abc")
        XCTAssertEqual(step.graphemeSteps, 0)
        XCTAssertEqual(step.utf16Offset, 0)
        XCTAssertTrue(step.stoppedForUnknownContext)
        XCTAssertFalse(step.clamped)

        var blind = activeTrackpad()
        for delta in [20.0, -20, 35, -35] {
            let none = blind.accumulate(deltaX: delta, now: 0.2, contextBefore: nil, contextAfter: nil)
            XCTAssertEqual(none.utf16Offset, 0)
            XCTAssertTrue(none.stoppedForUnknownContext)
        }
    }

    func testOffsetsAreNeverGuessedForAnUnknownSide() {
        for steps in 1...4 {
            let right = YapTrackpadEngine.utf16Offset(graphemeSteps: steps, contextBefore: "a", contextAfter: nil)
            XCTAssertEqual(right.graphemeSteps, 0)
            XCTAssertEqual(right.utf16Offset, 0)
            let left = YapTrackpadEngine.utf16Offset(graphemeSteps: -steps, contextBefore: nil, contextAfter: "👨‍👩‍👧")
            XCTAssertEqual(left.graphemeSteps, 0)
            XCTAssertEqual(left.utf16Offset, 0)
        }
        // The other side being unknown changes nothing for the side that is known.
        let right = YapTrackpadEngine.utf16Offset(graphemeSteps: 1, contextBefore: nil, contextAfter: "👨‍👩‍👧b")
        XCTAssertEqual(right.graphemeSteps, 1)
        XCTAssertEqual(right.utf16Offset, 8)
        let left = YapTrackpadEngine.utf16Offset(graphemeSteps: -1, contextBefore: "a👨‍👩‍👧", contextAfter: nil)
        XCTAssertEqual(left.graphemeSteps, -1)
        XCTAssertEqual(left.utf16Offset, -8)
    }

    func testReachingAnEndOfTheDocumentIsNotAnUnknownContext() {
        var trackpad = activeTrackpad()
        let atTheEnd = trackpad.accumulate(deltaX: 30, now: 1.0, contextBefore: "abc", contextAfter: "")
        XCTAssertTrue(atTheEnd.clamped)
        XCTAssertFalse(atTheEnd.stoppedForUnknownContext)
    }

    /// Review finding R2-3: a context that is only a window of the text ends at text nobody
    /// has seen, not at the start of the document.
    func testRunningOutOfAWindowIsAStopAtUnknownTextNotTheStartOfTheDocument() {
        var trackpad = activeTrackpad()
        let step = trackpad.accumulate(
            deltaX: -20, now: 0.5, contextBefore: "c", contextAfter: "", contextBeforeIsWindow: true
        )
        XCTAssertEqual(step.graphemeSteps, -1)
        XCTAssertEqual(step.utf16Offset, -1)
        XCTAssertTrue(step.stoppedForUnknownContext)
        XCTAssertFalse(step.clamped)
        XCTAssertTrue(step.firesSelectionHaptic, "the one step that was taken still ticks")

        // A step that stays inside the window is an ordinary step.
        var inside = activeTrackpad()
        let within = inside.accumulate(
            deltaX: -10, now: 0.5, contextBefore: "bc", contextAfter: "", contextBeforeIsWindow: true
        )
        XCTAssertEqual(within.graphemeSteps, -1)
        XCTAssertFalse(within.stoppedForUnknownContext)
        XCTAssertFalse(within.clamped)

        // The window says nothing about the other side.
        var right = activeTrackpad()
        let pastTheEnd = right.accumulate(
            deltaX: 30, now: 0.5, contextBefore: "c", contextAfter: "d", contextBeforeIsWindow: true
        )
        XCTAssertEqual(pastTheEnd.graphemeSteps, 1)
        XCTAssertTrue(pastTheEnd.clamped)
        XCTAssertFalse(pastTheEnd.stoppedForUnknownContext)
    }

    func testNothingMovesUnlessTheTrackpadIsActive() {
        var idle = YapTrackpadEngine()
        XCTAssertEqual(idle.accumulate(deltaX: 100, now: 1, contextBefore: "abc", contextAfter: "def"), .none)
        var candidate = YapTrackpadEngine()
        candidate.beginCandidate(x: 0, y: 0, now: 0)
        XCTAssertEqual(candidate.accumulate(deltaX: 100, now: 0.1, contextBefore: "abc", contextAfter: "def"), .none)
    }

    // MARK: - Trackpad haptics

    func testSelectionHapticsAreAtLeast45MillisecondsApart() {
        var trackpad = activeTrackpad()
        let after = String(repeating: "a", count: 40)
        let first = trackpad.accumulate(deltaX: 10, now: 0.100, contextBefore: "", contextAfter: after)
        XCTAssertTrue(first.firesSelectionHaptic)
        // 4 pt every 10 ms is 400 pt/s: a step most frames, a tick only every 45 ms.
        var ticks: [TimeInterval] = [0.100]
        var steps = 0
        for frame in 1...20 {
            let now = 0.100 + Double(frame) * 0.010
            let step = trackpad.accumulate(deltaX: 4, now: now, contextBefore: "", contextAfter: after)
            steps += step.graphemeSteps
            if step.firesSelectionHaptic { ticks.append(now) }
        }
        XCTAssertGreaterThan(steps, 8)
        XCTAssertGreaterThan(ticks.count, 2)
        XCTAssertLessThan(ticks.count - 1, steps, "fewer ticks than steps")
        for (earlier, later) in zip(ticks, ticks.dropFirst()) {
            XCTAssertGreaterThanOrEqual(later - earlier, 0.045 - 1e-9)
        }
    }

    func testNoHapticWithoutAStep() {
        var trackpad = activeTrackpad()
        XCTAssertFalse(
            trackpad.accumulate(deltaX: 2, now: 0.1, contextBefore: "abc", contextAfter: "def").firesSelectionHaptic
        )
    }
}
