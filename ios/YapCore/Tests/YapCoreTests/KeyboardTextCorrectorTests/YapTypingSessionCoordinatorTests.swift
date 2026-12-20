import XCTest
@testable import YapCore

/// Whole typing sessions through `YapTypingSessionCoordinator`: the shadow buffer, Shift,
/// punctuation, correction, undo, Backspace and the trackpad working together, against
/// well-behaved hosts and against the ones that are not.
final class YapTypingSessionCoordinatorTests: XCTestCase {
    // MARK: - Typing and automatic capitals

    func testASentenceIsCapitalizedAsItIsTyped() {
        let h = TypingHarness()
        XCTAssertEqual(h.coordinator.shiftState, .autoOnce)
        h.type("hello world. how are you")
        XCTAssertEqual(h.text, "Hello world. How are you")
        XCTAssertEqual(h.coordinator.shiftState, .off)
    }

    func testANewlineStartsASentence() {
        let h = TypingHarness()
        let result = h.type("hello\n")
        XCTAssertEqual(result.shiftState, .autoOnce)
        h.type("there")
        XCTAssertEqual(h.text, "Hello\nThere")
    }

    func testAbbreviationsAndDecimalsDoNotCapitalizeTheNextWord() {
        let h = TypingHarness()
        h.type("ask dr. no about 3.14 today")
        XCTAssertEqual(h.text, "Ask dr. no about 3.14 today")
    }

    func testBackspacingToASentenceStartReArmsShift() {
        let h = TypingHarness()
        h.type("hi. h")
        XCTAssertEqual(h.text, "Hi. H")
        let result = h.backspace()
        XCTAssertEqual(h.text, "Hi. ")
        XCTAssertEqual(result.shiftState, .autoOnce)
        h.type("ok")
        XCTAssertEqual(h.text, "Hi. Ok")
    }

    func testBackspacingToAnEmptyFieldReArmsShift() {
        let h = TypingHarness()
        h.type("hi")
        h.backspace()
        let result = h.backspace()
        XCTAssertEqual(h.text, "")
        XCTAssertEqual(result.shiftState, .autoOnce)
        h.type("yo")
        XCTAssertEqual(h.text, "Yo")
    }

    func testWordsAllCharactersAndNoneModes() {
        let words = TypingHarness(traits: YapTextFieldTraits(autocapitalizationKind: .words))
        words.type("john smith")
        XCTAssertEqual(words.text, "John Smith")

        let all = TypingHarness(traits: YapTextFieldTraits(autocapitalizationKind: .allCharacters))
        all.type("abc def")
        XCTAssertEqual(all.text, "ABC DEF")

        let none = TypingHarness(traits: YapTextFieldTraits(autocapitalizationKind: YapAutocapitalizationKind.none))
        none.type("hello. there")
        XCTAssertEqual(none.text, "hello. there")
    }

    func testAnExistingDocumentIsContinuedNotRestarted() {
        let h = TypingHarness(text: "First part. ")
        XCTAssertEqual(h.coordinator.shiftState, .autoOnce)
        h.type("second")
        XCTAssertEqual(h.text, "First part. Second")

        let mid = TypingHarness(text: "First part")
        XCTAssertEqual(mid.coordinator.shiftState, .off)
        mid.type(" two")
        XCTAssertEqual(mid.text, "First part two")
    }

    // MARK: - Shift

    func testTappingTheAutomaticShiftOffKeepsItOffUntilASeparator() {
        let h = TypingHarness()
        XCTAssertEqual(h.shiftTap().shiftState, .manualSuppressed)
        // The host's callback right after the tap must not bring the capital back.
        XCTAssertEqual(h.hostCallback().shiftState, .manualSuppressed)
        h.type("hi")
        XCTAssertEqual(h.text, "hi")
        XCTAssertEqual(h.coordinator.shiftState, .manualSuppressed)
        h.type(". ok")
        XCTAssertEqual(h.text, "hi. Ok")
    }

    func testADoubleTapLocksCapitalsUntilTappedAgain() {
        let h = TypingHarness(text: "x ")
        h.shiftTap()
        XCTAssertEqual(h.shiftTap().shiftState, .capsLock)
        h.type("abc")
        XCTAssertEqual(h.text, "x ABC")
        XCTAssertEqual(h.coordinator.shiftState, .capsLock)
        XCTAssertEqual(h.shiftTap().shiftState, .off)
        h.type("d")
        XCTAssertEqual(h.text, "x ABCd")
    }

    func testAManualShiftCapitalizesOneLetter() {
        let h = TypingHarness(text: "x ")
        h.advance(1)
        XCTAssertEqual(h.shiftTap().shiftState, .manualOnce)
        h.type("ab")
        XCTAssertEqual(h.text, "x Ab")
    }

    func testAHeldShiftCapitalizesEveryLetterAndThenReleases() {
        let h = TypingHarness(text: "x ")
        h.coordinator.handleShiftHoldBegan(now: 200)
        XCTAssertTrue(h.coordinator.isUppercaseActive)
        h.type("ab")
        let released = h.coordinator.handleShiftHoldEnded(now: 201)
        XCTAssertEqual(released.shiftState, .off)
        h.type("c")
        XCTAssertEqual(h.text, "x ABc")
    }

    func testAShiftChordDoesNotCancelCapsLock() {
        let h = TypingHarness(text: "x ")
        h.shiftTap()
        h.shiftTap()
        h.coordinator.handleShiftHoldBegan(now: 200)
        h.type("a")
        XCTAssertEqual(h.coordinator.handleShiftHoldEnded(now: 201).shiftState, .capsLock)
        h.key("b", isShiftChord: true)
        XCTAssertEqual(h.coordinator.shiftState, .capsLock)
        XCTAssertEqual(h.text, "x AB")
    }

    func testASlideFromShiftTypesOneCapital() {
        let h = TypingHarness(text: "x ")
        h.key("a", isShiftChord: true)
        h.type("b")
        XCTAssertEqual(h.text, "x Ab")
    }

    // MARK: - Autocorrect and undo

    func testAMisspelledWordIsCorrectedOnSpace() {
        let h = TypingHarness()
        let result = h.type("see teh ")
        XCTAssertEqual(h.text, "See the ")
        XCTAssertTrue(result.contains(.autocorrected))
        XCTAssertTrue(result.returnsToLettersLayer)
    }

    func testCorrectionKeepsTheCapitalOfASentenceStart() {
        let h = TypingHarness()
        h.type("teh cat. teh end")
        XCTAssertEqual(h.text, "The cat. The end")
    }

    func testContractionsAndThePronounAreFixedWithACurlyApostrophe() {
        let h = TypingHarness()
        h.type("so i dont know ")
        XCTAssertEqual(h.text, "So I don’t know ")

        let straight = TypingHarness(traits: YapTextFieldTraits(smartQuotesEnabled: false))
        straight.type("im here ")
        XCTAssertEqual(straight.text, "I'm here ")
    }

    func testAmbiguousWordsAreLeftAsTyped() {
        let h = TypingHarness()
        h.type("its well and we were ill ")
        XCTAssertEqual(h.text, "Its well and we were ill ")
    }

    func testTheFirstBackspaceRestoresTheOriginalWithoutTheSpace() {
        let h = TypingHarness()
        h.type("see teh ")
        let undo = h.backspace()
        XCTAssertEqual(h.text, "See teh")
        XCTAssertTrue(undo.contains(.undidReplacement))
        XCTAssertEqual(undo.nextBackspaceDelay ?? 0, 0.400, accuracy: 1e-9)
        XCTAssertNil(h.coordinator.shadowEngine.lastAutoReplacement)
    }

    func testTheNextSpaceDoesNotCorrectTheRestoredWordAgain() {
        let h = TypingHarness()
        h.type("see teh ")
        h.backspace()
        let space = h.space()
        XCTAssertEqual(h.text, "See teh ")
        XCTAssertFalse(space.contains(.autocorrected))
        XCTAssertTrue(h.coordinator.corrector.isSuppressed("teh"))
        // And not later in the same session either.
        h.type("and teh cat ")
        XCTAssertEqual(h.text, "See teh and teh cat ")
    }

    func testTheUndoIsExactAndHappensOnlyOnce() {
        let h = TypingHarness()
        h.type("see teh ")
        let deletesBefore = h.memory.deleteCallCount
        h.backspace()
        XCTAssertEqual(h.memory.deleteCallCount - deletesBefore, 4, "\"the \" is four grapheme clusters")
        let second = h.backspace()
        XCTAssertEqual(h.text, "See te")
        XCTAssertEqual(second.events, [.deleted(graphemes: 1)])
    }

    func testAnotherKeyAfterTheCorrectionForfeitsTheUndo() {
        let h = TypingHarness()
        h.type("see teh x")
        h.backspace()
        let result = h.backspace()
        XCTAssertEqual(h.text, "See the")
        XCTAssertFalse(result.contains(.undidReplacement))
    }

    func testPunctuationFinishesAndCorrectsAWord() {
        let h = TypingHarness()
        let result = h.type("see teh.")
        XCTAssertEqual(h.text, "See the.")
        XCTAssertTrue(result.contains(.autocorrected))
        XCTAssertTrue(h.backspace().contains(.undidReplacement))
        XCTAssertEqual(h.text, "See teh")
        h.type(".")
        XCTAssertEqual(h.text, "See teh.", "restored words are not corrected again")
    }

    func testReturnFinishesAndCorrectsAWord() {
        let h = TypingHarness()
        h.type("see teh\n")
        XCTAssertEqual(h.text, "See the\n")
        h.backspace()
        XCTAssertEqual(h.text, "See teh")
    }

    func testAmbiguousGuessesAreNotApplied() {
        let h = TypingHarness()
        h.type("the bst one ")
        XCTAssertEqual(h.text, "The bst one ")
    }

    func testTextReplacementsExpandAndUndo() {
        let lexicon = [YapSupplementaryLexiconEntry(userInput: "omw", documentText: "On my way!")]
        let h = TypingHarness(lexicon: lexicon)
        let result = h.type("ok omw ")
        XCTAssertEqual(h.text, "Ok On my way! ")
        XCTAssertTrue(result.contains(.textReplacementExpanded))
        XCTAssertEqual(h.coordinator.shadowEngine.lastAutoReplacement?.kind, .textReplacement)
        h.backspace()
        XCTAssertEqual(h.text, "Ok omw")
        h.space()
        XCTAssertEqual(h.text, "Ok omw ")
    }

    func testContactNamesAndLearnedTermsAreProtectedAndCapitalized() {
        let lexicon = [YapSupplementaryLexiconEntry(userInput: "Priya", documentText: "Priya")]
        let learned = [YapLearnedCorrection(heard: "clawd", intended: "Claude")]
        let checker = MockSpellChecker(guesses: ["priya": ["prior"], "claude": ["cloud"], "clawd": ["claw"]])
        let h = TypingHarness(checker: checker, lexicon: lexicon, learned: learned)
        h.type("ask priya and claude or clawd ")
        XCTAssertEqual(h.text, "Ask Priya and Claude or clawd ")
    }

    func testUpdatingTheLexiconTakesEffectMidSession() {
        let h = TypingHarness()
        h.type("ok omw ")
        XCTAssertEqual(h.text, "Ok omw ")
        h.coordinator.updateSupplementaryLexicon([
            YapSupplementaryLexiconEntry(userInput: "omw", documentText: "On my way!")
        ])
        h.coordinator.updateLearnedCorrections([YapLearnedCorrection(heard: "clawd", intended: "Claude")])
        h.type("omw claude ")
        XCTAssertEqual(h.text, "Ok omw On my way! Claude ")
    }

    // MARK: - Smart punctuation

    func testQuotesCurlAndApostrophesFollow() {
        let h = TypingHarness()
        h.type("she said \"it's fine\" ok")
        XCTAssertEqual(h.text, "She said “it’s fine” ok")
    }

    func testFeetAndInchesStayStraight() {
        let h = TypingHarness()
        h.type("he is 5'10\" tall")
        XCTAssertEqual(h.text, "He is 5'10\" tall")
    }

    func testTwoHyphensBecomeADashAndBackspaceRestoresThem() {
        let h = TypingHarness()
        let dash = h.type("well--")
        XCTAssertEqual(h.text, "Well—")
        XCTAssertTrue(dash.contains(.smartDash))
        let undo = h.backspace()
        XCTAssertEqual(h.text, "Well--")
        XCTAssertTrue(undo.contains(.undidSmartDash))
        h.key("-")
        XCTAssertEqual(h.text, "Well---", "the next hyphen is not converted again")
        h.backspace()
        XCTAssertEqual(h.text, "Well--")
    }

    func testAnApostropheReturnsToLettersButDigitsAndSymbolsDoNot() {
        let h = TypingHarness(text: "x")
        XCTAssertTrue(h.key("'").returnsToLettersLayer)
        XCTAssertFalse(h.key("1").returnsToLettersLayer)
        XCTAssertFalse(h.key("?").returnsToLettersLayer)
        XCTAssertFalse(h.key("\"").returnsToLettersLayer)
        XCTAssertFalse(h.key("a").returnsToLettersLayer)
        XCTAssertTrue(h.space().returnsToLettersLayer)
        XCTAssertTrue(h.returnKey().returnsToLettersLayer)
    }

    // MARK: - Double-space full stop

    func testTwoQuickSpacesMakeAFullStopAndArmShift() {
        let h = TypingHarness()
        h.type("hello ")
        let result = h.space()
        XCTAssertEqual(h.text, "Hello. ")
        XCTAssertTrue(result.contains(.doubleSpacePeriod))
        XCTAssertEqual(result.shiftState, .autoOnce)
        h.type("ok")
        XCTAssertEqual(h.text, "Hello. Ok")
    }

    func testTheFirstBackspaceTurnsTheFullStopBackIntoOneSpace() {
        let h = TypingHarness()
        h.type("hello  ")
        XCTAssertEqual(h.text, "Hello. ")
        let undo = h.backspace()
        XCTAssertEqual(h.text, "Hello ")
        XCTAssertTrue(undo.contains(.undidAutoPeriod))
        XCTAssertEqual(h.backspace().events, [.deleted(graphemes: 1)])
        XCTAssertEqual(h.text, "Hello")
    }

    func testASlowSecondSpaceIsJustASpace() {
        let h = TypingHarness()
        h.type("hello ")
        h.advance(0.6)
        h.space()
        XCTAssertEqual(h.text, "Hello  ")
    }

    func testAThirdSpaceDoesNotMakeAnotherFullStop() {
        let h = TypingHarness()
        h.type("hello   ")
        XCTAssertEqual(h.text, "Hello.  ")
    }

    func testNoFullStopAfterPunctuation() {
        let h = TypingHarness()
        h.type("really?  yes,  ok")
        XCTAssertEqual(h.text, "Really?  Yes,  ok")
    }

    func testNoFullStopWhereTheFieldOrTheUserTurnsItOff() {
        for kind in [YapKeyboardKind.webSearch, .twitter, .url, .emailAddress] {
            let h = TypingHarness(traits: YapTextFieldTraits(keyboardKind: kind))
            h.type("hello  ")
            XCTAssertEqual(h.text.lowercased(), "hello  ", kind.rawValue)
        }
        let off = TypingHarness()
        off.coordinator.isDoubleSpacePeriodEnabled = false
        off.type("hello  ")
        XCTAssertEqual(off.text, "Hello  ")
    }

    func testACorrectionOnTheFirstSpaceStillAllowsTheFullStop() {
        let h = TypingHarness()
        h.type("see teh  ")
        XCTAssertEqual(h.text, "See the. ")
    }

    // MARK: - Suggestions and space-eating

    func testTheBarOffersACorrectionAndTappingItReplacesTheWord() {
        let h = TypingHarness()
        let typed = h.type("say hel")
        XCTAssertEqual(typed.quickType?.verbatim?.text, "hel")
        XCTAssertEqual(typed.quickType?.primary?.text, "hello")
        XCTAssertEqual(typed.quickType?.secondary?.text, "help")
        let tapped = h.suggestion(slot: 2)
        XCTAssertEqual(h.text, "Say help ")
        XCTAssertTrue(tapped.contains(.suggestionAccepted))
        XCTAssertTrue(h.coordinator.shadowEngine.autoSpace.active)
    }

    func testPunctuationAfterASuggestionTakesTheSpaceAway() {
        for mark in [".", ",", "!", "?", ";", ":", ")", "]", "}", "%"] {
            let h = TypingHarness()
            h.type("say hel")
            h.suggestion(slot: 1)
            let result = h.key(mark)
            XCTAssertEqual(h.text, "Say hello\(mark)", mark)
            XCTAssertTrue(result.contains(.autoSpaceEaten), mark)
            XCTAssertFalse(h.coordinator.shadowEngine.autoSpace.active)
        }
    }

    func testAQuoteAfterASuggestionClosesAgainstTheWord() {
        let h = TypingHarness()
        h.type("say \"hel")
        h.suggestion(slot: 1)
        h.key("\"")
        XCTAssertEqual(h.text, "Say “hello”")

        let apostrophe = TypingHarness()
        apostrophe.type("say hel")
        apostrophe.suggestion(slot: 1)
        apostrophe.key("'")
        XCTAssertEqual(apostrophe.text, "Say hello’")
    }

    func testAManuallyTypedSpaceIsNeverEaten() {
        let h = TypingHarness()
        h.type("say hello .")
        XCTAssertEqual(h.text, "Say hello .")

        let corrected = TypingHarness()
        corrected.type("see teh .")
        XCTAssertEqual(corrected.text, "See the .", "the space after a correction was typed by hand")
    }

    func testALetterASpaceABackspaceOrACursorMoveClearsTheAutoSpace() {
        let letter = TypingHarness()
        letter.type("say hel")
        letter.suggestion(slot: 1)
        letter.type("x.")
        XCTAssertEqual(letter.text, "Say hello x.")

        let space = TypingHarness()
        space.type("say hel")
        space.suggestion(slot: 1)
        space.space()
        space.key(".")
        XCTAssertEqual(space.text, "Say hello  .")

        let moved = TypingHarness()
        moved.type("say hel")
        moved.suggestion(slot: 1)
        moved.coordinator.handleCursorMoved(now: 500)
        moved.key(".")
        XCTAssertEqual(moved.text, "Say hello .")

        let deleted = TypingHarness()
        deleted.type("say hel")
        deleted.suggestion(slot: 1)
        deleted.backspace()
        XCTAssertEqual(deleted.text, "Say hel", "Backspace takes the suggestion back")
        deleted.space()
        deleted.key(".")
        XCTAssertEqual(deleted.text, "Say hel .")
    }

    func testBackspaceAfterASuggestionRestoresWhatWasTyped() {
        let h = TypingHarness()
        h.type("say hel")
        h.suggestion(slot: 1)
        XCTAssertEqual(h.coordinator.shadowEngine.lastAutoReplacement?.kind, .suggestion)
        XCTAssertTrue(h.backspace().contains(.undidReplacement))
        XCTAssertEqual(h.text, "Say hel")
    }

    func testTappingTheVerbatimSlotKeepsTheWordForTheSession() {
        let h = TypingHarness()
        let typed = h.type("see teh")
        XCTAssertEqual(typed.quickType?.primary?.willAutoApply, true)
        h.suggestion(slot: 0)
        XCTAssertEqual(h.text, "See teh ")
        h.type("teh ")
        XCTAssertEqual(h.text, "See teh teh ")
    }

    func testTheUndoCandidateRestoresTheOriginalAndKeepsTheSpace() {
        let h = TypingHarness()
        let corrected = h.type("see teh ")
        XCTAssertEqual(corrected.quickType?.verbatim?.kind, .undo)
        XCTAssertEqual(corrected.quickType?.verbatim?.text, "teh")
        let result = h.suggestion(slot: 0)
        XCTAssertEqual(h.text, "See teh ")
        XCTAssertTrue(result.contains(.undidReplacement))
        XCTAssertTrue(h.coordinator.corrector.isSuppressed("teh"))
    }

    func testNextWordPredictionsCanBeTappedAfterASpace() {
        let h = TypingHarness()
        let afterSpace = h.type("i am ")
        XCTAssertEqual(afterSpace.quickType?.primary?.kind, .nextWord)
        XCTAssertEqual(afterSpace.quickType?.secondary?.text, "not")
        h.suggestion(slot: 2)
        XCTAssertEqual(h.text, "I am not ")
        h.key(".")
        XCTAssertEqual(h.text, "I am not.")
    }

    func testAnEmptySlotOrAStaleCandidateDoesNothing() {
        let h = TypingHarness()
        h.type("say hello ")
        let before = h.text
        XCTAssertEqual(h.suggestion(slot: 7).events, [.ignored])
        let stale = YapQuickTypeCandidate(text: "help", kind: .completion)
        XCTAssertEqual(h.coordinator.handleSuggestionTap(stale, now: 900).events, [.ignored])
        XCTAssertEqual(h.text, before)
    }

    func testDeferredModeLeavesTheBarToTheCaller() {
        let h = TypingHarness()
        h.coordinator.quickTypeMode = .deferred
        let guessesBefore = h.checker.guessCalls
        let completionsBefore = h.checker.completionCalls
        let misspelledBefore = h.checker.misspelledCalls
        let result = h.type("hel")
        XCTAssertNil(result.quickType)
        XCTAssertEqual(h.checker.guessCalls, guessesBefore, "no checker work on a letter key")
        XCTAssertEqual(h.checker.completionCalls, completionsBefore)
        XCTAssertEqual(h.checker.misspelledCalls, misspelledBefore)
        XCTAssertEqual(h.coordinator.refreshQuickType().primary?.text, "Hello")
        XCTAssertEqual(h.coordinator.quickType.primary?.text, "Hello")

        // Space runs the one bounded check of the finished word, and still builds no bar.
        let space = h.space()
        XCTAssertNil(space.quickType)
        XCTAssertEqual(h.checker.completionCalls, completionsBefore + 1, "only the refresh asked for completions")
        XCTAssertGreaterThan(h.checker.misspelledCalls, misspelledBefore)
    }

    func testABarComputedOffTheMainThreadIsDroppedOnceTheTextHasChanged() {
        let h = TypingHarness()
        h.coordinator.quickTypeMode = .deferred
        h.type("say hel")
        let generation = h.coordinator.editGeneration
        let request = h.coordinator.quickTypeRequest
        XCTAssertEqual(request?.contextBefore, "Say hel")
        // The serial queue works on a copy of the engine and the request.
        let engine = h.coordinator.corrector
        let bar = engine.barState(in: request!)
        XCTAssertEqual(bar.primary?.text, "hello")

        XCTAssertTrue(h.coordinator.publishQuickType(bar, forGeneration: generation))
        XCTAssertEqual(h.coordinator.quickType.primary?.text, "hello")

        // Another key lands before a second result comes back.
        h.type("p")
        XCTAssertNotEqual(h.coordinator.editGeneration, generation)
        XCTAssertTrue(h.coordinator.quickType.isEmpty, "the old bar is not left tappable")
        XCTAssertFalse(h.coordinator.publishQuickType(bar, forGeneration: generation))
        XCTAssertEqual(h.suggestion(slot: 1).events, [.ignored])
        XCTAssertEqual(h.text, "Say help")
    }

    func testNoQuickTypeRequestInARestrictedField() {
        let h = TypingHarness(traits: YapTextFieldTraits(isSecureTextEntry: true))
        h.type("abc")
        XCTAssertNil(h.coordinator.quickTypeRequest)
    }

    func testTheGenerationMovesWithTheCursorAndTheDocument() {
        let h = TypingHarness(text: "hello")
        var seen: Set<UInt64> = [h.coordinator.editGeneration]
        h.memory.moveCursor(toGraphemeOffset: 2)
        h.coordinator.handleCursorMoved(now: 200)
        XCTAssertTrue(seen.insert(h.coordinator.editGeneration).inserted)
        h.coordinator.handleShiftTap(now: 201)
        XCTAssertFalse(seen.insert(h.coordinator.editGeneration).inserted, "Shift changes no text")
        h.coordinator.handleDocumentChanged(traits: YapTextFieldTraits(), now: 202)
        XCTAssertTrue(seen.insert(h.coordinator.editGeneration).inserted)
        h.coordinator.handleDisappear()
        XCTAssertTrue(seen.insert(h.coordinator.editGeneration).inserted)
    }

    // MARK: - Selections

    func testTypingOverASelectionReplacesItAndTouchesNothingElse() {
        let h = TypingHarness(text: "say teh world")
        h.memory.moveCursor(toGraphemeOffset: 7)
        h.coordinator.handleCursorMoved(now: 150)
        h.memory.selectForward(graphemes: 6)
        let deletes = h.memory.deleteCallCount
        let result = h.space()
        XCTAssertEqual(h.text, "say teh ", "the selection became a space; \"teh\" was not corrected")
        XCTAssertFalse(result.contains(.autocorrected))
        XCTAssertEqual(h.memory.deleteCallCount, deletes)
    }

    func testPunctuationOverASelectionNeverEatsOrCorrects() {
        let h = TypingHarness(text: "say hel there")
        h.memory.moveCursor(toGraphemeOffset: 7)
        h.coordinator.handleCursorMoved(now: 150)
        h.suggestion(slot: 1)
        XCTAssertEqual(h.text, "say hello  there")
        h.memory.selectForward(graphemes: 6)
        let deletes = h.memory.deleteCallCount
        let result = h.key(".")
        XCTAssertEqual(h.text, "say hello .")
        XCTAssertFalse(result.contains(.autoSpaceEaten))
        XCTAssertEqual(h.memory.deleteCallCount, deletes)
    }

    func testASuggestionTapWithASelectionDoesNotReplaceTheWordBeforeIt() {
        let h = TypingHarness(text: "say hel there")
        h.memory.moveCursor(toGraphemeOffset: 7)
        let moved = h.coordinator.handleCursorMoved(now: 150)
        XCTAssertEqual(moved.quickType?.primary?.text, "hello")
        h.memory.selectForward(graphemes: 6)
        XCTAssertEqual(h.suggestion(slot: 1).events, [.ignored])
        XCTAssertEqual(h.text, "say hel there")
    }

    // MARK: - Privacy and field types

    func testASecureFieldGetsNoCapitalsCorrectionsPunctuationOrShadow() {
        let h = TypingHarness(traits: YapTextFieldTraits(isSecureTextEntry: true))
        XCTAssertEqual(h.coordinator.shiftState, .off)
        let result = h.type("teh dont \"x\"--  ")
        XCTAssertEqual(h.text, "teh dont \"x\"--  ")
        XCTAssertEqual(result.quickType, .suppressed)
        XCTAssertFalse(h.coordinator.shadowEngine.isEnabled)
        XCTAssertEqual(h.coordinator.shadowEngine.shadow.tail, "")
        XCTAssertTrue(h.coordinator.shadowEngine.shadow.pendingOperations.isEmpty)
        XCTAssertEqual(h.backspace().events, [.deleted(graphemes: 1)])
        XCTAssertEqual(h.suggestion(slot: 1).events, [.ignored])
    }

    func testAManualShiftStillWorksInASecureField() {
        let h = TypingHarness(traits: YapTextFieldTraits(isSecureTextEntry: true))
        h.shiftTap()
        h.type("ab")
        XCTAssertEqual(h.text, "Ab")
    }

    func testKeypadsAndIdentifierFieldsAreRestricted() {
        for traits in [
            YapTextFieldTraits(keyboardKind: .numberPad),
            YapTextFieldTraits(keyboardKind: .decimalPad),
            YapTextFieldTraits(keyboardKind: .phonePad),
            YapTextFieldTraits(isCodeOrIdentifierField: true)
        ] {
            let h = TypingHarness(traits: traits)
            let result = h.type("12 teh  ")
            XCTAssertEqual(h.text, "12 teh  ", "\(traits.keyboardKind)")
            XCTAssertEqual(result.quickType, .suppressed)
            XCTAssertEqual(h.coordinator.shadowEngine.shadow.tail, "")
        }
    }

    func testAURLFieldIsTypedExactly() {
        let h = TypingHarness(traits: YapTextFieldTraits(keyboardKind: .url))
        h.type("teh")
        h.key(".com")
        h.type("/a--b'c\"")
        XCTAssertEqual(h.text, "teh.com/a--b'c\"")
        XCTAssertEqual(h.coordinator.quickType, .suppressed)
        XCTAssertEqual(h.coordinator.shiftState, .off)
    }

    func testAnEmailFieldIsTypedExactly() {
        let h = TypingHarness(traits: YapTextFieldTraits(keyboardKind: .emailAddress))
        h.type("teh@gmial.com teh ")
        XCTAssertEqual(h.text, "teh@gmial.com teh ")
    }

    func testAutocorrectionOffStillCapitalizesAndPredicts() {
        let h = TypingHarness(traits: YapTextFieldTraits(autocorrectionEnabled: false))
        let result = h.type("see teh")
        XCTAssertEqual(result.quickType?.primary?.text, "the")
        XCTAssertEqual(result.quickType?.primary?.willAutoApply, false)
        h.space()
        XCTAssertEqual(h.text, "See teh ")
    }

    func testHandlesAndHashtagsAreNotCorrected() {
        let h = TypingHarness(traits: YapTextFieldTraits(keyboardKind: .twitter))
        h.type("hi @thr and #thr but thr ")
        XCTAssertEqual(h.text, "Hi @thr and #thr but the ")
    }

    func testReturnIsIgnoredWhileTheFieldKeepsItDisabled() {
        let h = TypingHarness(traits: YapTextFieldTraits(enablesReturnKeyAutomatically: true))
        XCTAssertFalse(h.coordinator.isReturnEnabled)
        let ignored = h.returnKey()
        XCTAssertEqual(ignored.events, [.ignored])
        XCTAssertFalse(ignored.isReturnEnabled)
        XCTAssertEqual(h.text, "")
        XCTAssertTrue(h.type("a").isReturnEnabled)
        h.returnKey()
        XCTAssertEqual(h.text, "A\n")
        h.backspace()
        XCTAssertFalse(h.backspace().isReturnEnabled)
    }

    // MARK: - Backspace

    func testBackspaceDeletesOneWholeGraphemeCluster() {
        let h = TypingHarness(text: "hi 👨‍👩‍👧")
        let deletes = h.memory.deleteCallCount
        XCTAssertEqual(h.backspace().events, [.deleted(graphemes: 1)])
        XCTAssertEqual(h.text, "hi ")
        XCTAssertEqual(h.memory.deleteCallCount - deletes, 1)
    }

    func testBackspaceOnASelectionRemovesItAndLeavesTheShadowAlone() {
        let h = TypingHarness(text: "hello world")
        h.memory.moveCursor(toGraphemeOffset: 6)
        h.coordinator.handleCursorMoved(now: 150)
        h.memory.selectForward(graphemes: 5)
        h.backspace()
        XCTAssertEqual(h.text, "hello ")
        XCTAssertEqual(h.coordinator.shadowEngine.shadow.tail, "hello ")
    }

    func testAHeldBackspaceDeletesCharactersThenWords() {
        let h = TypingHarness(text: "alpha beta gamma delta abcdefghijkl")
        var now: TimeInterval = 200
        let down = h.coordinator.handleBackspaceDown(now: now)
        XCTAssertEqual(down.nextBackspaceDelay ?? 0, 0.400, accuracy: 1e-9)
        var delays: [TimeInterval] = []
        var next = down.nextBackspaceDelay
        for _ in 1...11 {
            now += next ?? 0
            let result = h.coordinator.handleBackspaceRepeat(now: now)
            XCTAssertEqual(result.events, [.deleted(graphemes: 1)])
            next = result.nextBackspaceDelay
            delays.append(next ?? -1)
        }
        XCTAssertEqual(h.text, "alpha beta gamma delta ")
        XCTAssertEqual(delays[0], 0.090, accuracy: 1e-9)
        XCTAssertEqual(delays[9], 0.070, accuracy: 1e-9)
        XCTAssertEqual(delays[10], 0.185, accuracy: 1e-9)

        now += next ?? 0
        let firstWord = h.coordinator.handleBackspaceRepeat(now: now)
        XCTAssertEqual(h.text, "alpha beta gamma ")
        XCTAssertEqual(firstWord.backspaceStep?.unit, .word)
        XCTAssertEqual(firstWord.backspaceStep?.isWordTransition, true)
        XCTAssertEqual(firstWord.events, [.deleted(graphemes: 6)])

        now += firstWord.nextBackspaceDelay ?? 0
        let secondWord = h.coordinator.handleBackspaceRepeat(now: now)
        XCTAssertEqual(h.text, "alpha beta ")
        XCTAssertEqual(secondWord.backspaceStep?.isWordTransition, false)

        h.coordinator.handleBackspaceUp(now: now)
        XCTAssertEqual(h.coordinator.handleBackspaceRepeat(now: now + 0.2).events, [.ignored])
        XCTAssertEqual(h.text, "alpha beta ")
    }

    func testAHeldBackspaceStopsWhenTheFieldIsEmpty() {
        let h = TypingHarness(text: "ab")
        h.coordinator.handleBackspaceDown(now: 200)
        XCTAssertEqual(h.coordinator.handleBackspaceRepeat(now: 200.4).events, [.deleted(graphemes: 1)])
        XCTAssertEqual(h.text, "")
        let stopped = h.coordinator.handleBackspaceRepeat(now: 200.5)
        XCTAssertEqual(stopped.events, [.backspaceStopped])
        XCTAssertEqual(stopped.backspaceStep?.stopReason, .emptyContext)
        XCTAssertNil(stopped.nextBackspaceDelay)
        XCTAssertEqual(stopped.shiftState, .autoOnce)
    }

    func testAHeldBackspaceStopsWhenTheHostStopsChanging() {
        let host = StaleHostBridge(text: "abcdefgh")
        let h = TypingHarness(staleHost: host)
        host.reporting = .frozen
        h.coordinator.handleBackspaceDown(now: 200)
        XCTAssertEqual(h.coordinator.handleBackspaceRepeat(now: 200.40).events, [.deleted(graphemes: 1)])
        XCTAssertEqual(h.coordinator.handleBackspaceRepeat(now: 200.49).events, [.deleted(graphemes: 1)])
        let stopped = h.coordinator.handleBackspaceRepeat(now: 200.58)
        XCTAssertEqual(stopped.backspaceStep?.stopReason, .staleProxy)
        XCTAssertEqual(h.text, "abcde", "one on the way down, two repeats, then it stops")
        XCTAssertEqual(h.coordinator.handleBackspaceRepeat(now: 200.67).events, [.ignored])
        XCTAssertEqual(h.text, "abcde")
    }

    func testAHeldBackspaceContinuesAfterAnUndo() {
        let h = TypingHarness()
        h.type("see teh ")
        let down = h.coordinator.handleBackspaceDown(now: 300)
        XCTAssertTrue(down.contains(.undidReplacement))
        XCTAssertEqual(h.text, "See teh")
        XCTAssertEqual(down.nextBackspaceDelay ?? 0, 0.400, accuracy: 1e-9)
        h.coordinator.handleBackspaceRepeat(now: 300.4)
        XCTAssertEqual(h.text, "See te")
    }

    func testTypingALetterEndsTheBackspaceRepeat() {
        let h = TypingHarness(text: "abcdef")
        h.coordinator.handleBackspaceDown(now: 200)
        h.coordinator.handleCharacter("x", now: 200.1)
        XCTAssertEqual(h.coordinator.handleBackspaceRepeat(now: 200.4).events, [.ignored])
        XCTAssertEqual(h.text, "abcdex")
    }

    // MARK: - Trackpad

    func testTheTrackpadMovesTheCursorByWholeGraphemesAndInsertsNoSpace() {
        let h = TypingHarness(text: "a👍b")
        var now: TimeInterval = 200
        h.coordinator.handleTrackpadBegan(now: now)
        var offsets: [Int] = []
        for _ in 0..<3 {
            now += 0.1
            let result = h.coordinator.handleTrackpadDelta(deltaX: -10, now: now)
            XCTAssertEqual(result.events, [.cursorMoved])
            XCTAssertEqual(result.trackpadStep?.firesSelectionHaptic, true)
            offsets.append(h.memory.cursorUTF16Offset)
        }
        XCTAssertEqual(offsets, [3, 1, 0], "the emoji is crossed in one step of two units")

        now += 0.1
        let clamped = h.coordinator.handleTrackpadDelta(deltaX: -10, now: now)
        XCTAssertEqual(clamped.trackpadStep?.clamped, true)
        XCTAssertEqual(clamped.events, [])
        XCTAssertEqual(h.memory.adjustCallCount, 3, "nothing is sent past the start")

        let ended = h.coordinator.handleTrackpadEnded(now: now + 0.1)
        XCTAssertEqual(h.text, "a👍b", "the trackpad never inserts a space")
        XCTAssertEqual(ended.shiftState, .autoOnce, "the cursor is now at the field start")
        h.type("x")
        XCTAssertEqual(h.text, "Xa👍b")
    }

    func testTheTrackpadMovesRightAcrossAnEmoji() {
        let h = TypingHarness(text: "ab👨‍👩‍👧c")
        h.memory.moveCursor(toGraphemeOffset: 0)
        h.coordinator.handleCursorMoved(now: 150)
        var now: TimeInterval = 200
        h.coordinator.handleTrackpadBegan(now: now)
        var offsets: [Int] = []
        for _ in 0..<5 {
            now += 0.1
            h.coordinator.handleTrackpadDelta(deltaX: 10, now: now)
            offsets.append(h.memory.cursorUTF16Offset)
        }
        XCTAssertEqual(offsets, [1, 2, 10, 11, 11])
        XCTAssertEqual(h.memory.cursorGraphemeOffset, 4)
        h.coordinator.handleTrackpadEnded(now: now)
    }

    func testFastTravelMovesFurtherThanSlowTravel() {
        let text = String(repeating: "word ", count: 20)
        let slow = TypingHarness(text: text)
        slow.coordinator.handleTrackpadBegan(now: 200)
        slow.coordinator.handleTrackpadDelta(deltaX: -42, now: 200.5)
        let fast = TypingHarness(text: text)
        fast.coordinator.handleTrackpadBegan(now: 200)
        fast.coordinator.handleTrackpadDelta(deltaX: -42, now: 200.05)
        XCTAssertEqual(text.count - slow.memory.cursorGraphemeOffset, 4)
        XCTAssertEqual(text.count - fast.memory.cursorGraphemeOffset, 12)
    }

    func testMovingTheCursorForfeitsTheUndoAndTheAutoSpace() {
        let h = TypingHarness()
        h.type("see teh ")
        h.coordinator.handleTrackpadBegan(now: 300)
        h.coordinator.handleTrackpadDelta(deltaX: -10, now: 300.1)
        h.coordinator.handleTrackpadDelta(deltaX: 10, now: 300.2)
        h.coordinator.handleTrackpadEnded(now: 300.3)
        XCTAssertNil(h.coordinator.shadowEngine.lastAutoReplacement)
        XCTAssertEqual(h.backspace().events, [.deleted(graphemes: 1)])
        XCTAssertEqual(h.text, "See the")
    }

    func testTrackpadDeltasAreIgnoredUntilItBegins() {
        let h = TypingHarness(text: "abc")
        XCTAssertEqual(h.coordinator.handleTrackpadDelta(deltaX: -50, now: 200).events, [.ignored])
        XCTAssertEqual(h.memory.adjustCallCount, 0)
    }

    func testAnExternalCursorMoveReArmsShiftAtTheFieldStart() {
        let h = TypingHarness(text: "hello")
        h.memory.moveCursor(toGraphemeOffset: 0)
        let moved = h.coordinator.handleCursorMoved(now: 200)
        XCTAssertEqual(moved.events, [.cursorMoved])
        XCTAssertEqual(moved.shiftState, .autoOnce)
        h.type("oh ")
        XCTAssertEqual(h.text, "Oh hello")
    }

    // MARK: - Lagging host (WhatsApp)

    private func laggingHost(_ text: String = "") -> (StaleHostBridge, TypingHarness) {
        let host = StaleHostBridge(text: text)
        host.reporting = .lagging(actions: 1)
        return (host, TypingHarness(staleHost: host))
    }

    func testAHostOneCallbackBehindStillGetsExactTyping() {
        let (_, h) = laggingHost()
        h.type("hello world. how are you")
        XCTAssertEqual(h.text, "Hello world. How are you", "no doubled capitals, no lost ones")
    }

    func testAHostOneCallbackBehindStillGetsCorrectionsOnce() {
        let (host, h) = laggingHost()
        h.type("see teh cat and i dont know ")
        XCTAssertEqual(h.text, "See the cat and I don’t know ")
        host.catchUp()
        XCTAssertEqual(h.hostCallback().reconcile, .inSync)
        h.hostCallback()
        XCTAssertEqual(h.text, "See the cat and I don’t know ", "a late callback corrects nothing twice")
    }

    func testAHostOneCallbackBehindStillGetsTheDoubleSpaceFullStop() {
        let (_, h) = laggingHost()
        h.type("hello  ok")
        XCTAssertEqual(h.text, "Hello. Ok")
    }

    func testAHostOneCallbackBehindStillGetsSmartPunctuationAndSpaceEating() {
        let (_, h) = laggingHost()
        h.type("say \"hi\" well--ok hel")
        h.suggestion(slot: 1)
        h.key("!")
        XCTAssertEqual(h.text, "Say “hi” well—ok hello!")
    }

    func testUndoWaitsForALaggingHostAndThenRestoresTheOriginal() {
        let (host, h) = laggingHost()
        h.type("see teh ")
        XCTAssertEqual(h.text, "See the ")
        // The host still reports "See teh": nothing is deleted on a guess.
        let down = h.backspace()
        XCTAssertEqual(down.events, [.deferredBackspace])
        XCTAssertTrue(down.needsReconcileRetry)
        XCTAssertEqual(h.text, "See the ")

        host.catchUp()
        let settled = h.hostCallback()
        XCTAssertTrue(settled.contains(.undidReplacement))
        XCTAssertFalse(settled.needsReconcileRetry)
        XCTAssertEqual(h.text, "See teh")

        // Further callbacks do not undo anything twice, and the word stays as restored.
        h.hostCallback()
        h.hostCallback()
        XCTAssertEqual(h.text, "See teh")
        h.space()
        XCTAssertEqual(h.text, "See teh ")
    }

    func testUndoFallsBackToOnePlainDeleteWhenTheHostNeverCatchesUp() {
        let host = StaleHostBridge()
        let h = TypingHarness(staleHost: host)
        h.type("see teh")
        host.reporting = .frozen
        h.space()
        XCTAssertEqual(h.text, "See the ")
        XCTAssertEqual(h.backspace().events, [.deferredBackspace])

        let first = h.hostCallback()
        XCTAssertEqual(first.events, [])
        XCTAssertTrue(first.needsReconcileRetry)
        XCTAssertEqual(h.text, "See the ")

        let second = h.hostCallback()
        XCTAssertEqual(second.events, [.deleted(graphemes: 1)])
        XCTAssertEqual(h.text, "See the", "exactly one character, never the whole word")

        // The retries end, and nothing more is deleted while the host stays frozen.
        var result = second
        var callbacks = 0
        while result.needsReconcileRetry, callbacks < 10 {
            h.advance(0.2)
            result = h.hostCallback()
            callbacks += 1
        }
        XCTAssertFalse(result.needsReconcileRetry)
        XCTAssertLessThan(callbacks, 10)
        XCTAssertEqual(h.text, "See the")
    }

    func testAKeyPressSettlesAWaitingBackspaceFirst() {
        let (_, h) = laggingHost()
        h.type("see teh ")
        XCTAssertEqual(h.backspace().events, [.deferredBackspace])
        // The harness advanced the host by one action, so it now shows the correction.
        h.type("x")
        XCTAssertEqual(h.text, "See tehx")
    }

    func testAHostThatDropsInsertsIsNeverCorrectedIntoDataLoss() {
        let h = TypingHarness(text: "abc ")
        h.memory.maximumLength = 4
        h.type("teh ")
        XCTAssertEqual(h.text, "abc ", "the field is full; nothing typed, nothing deleted")
        XCTAssertEqual(h.memory.deleteCallCount, 0)
    }

    // MARK: - Nil context (Safari)

    func testAHostThatReportsNoContextStillGetsExactTyping() {
        let host = StaleHostBridge()
        host.reporting = .nilContext
        let h = TypingHarness(staleHost: host)
        XCTAssertEqual(h.coordinator.shiftState, .autoOnce, "nil with no text is an empty field")
        h.type("hello teh world. ok  go")
        XCTAssertEqual(h.text, "Hello the world. Ok. Go")
    }

    func testUndoWorksAgainstANilContext() {
        let host = StaleHostBridge()
        host.reporting = .nilContext
        let h = TypingHarness(staleHost: host)
        h.type("see teh ")
        XCTAssertTrue(h.backspace().contains(.undidReplacement))
        XCTAssertEqual(h.text, "See teh")
        h.space()
        XCTAssertEqual(h.text, "See teh ")
    }

    func testANilContextInADocumentWithTextIsNotAFieldStart() {
        let host = StaleHostBridge(text: "Earlier text")
        host.reporting = .nilContext
        let h = TypingHarness(staleHost: host)
        XCTAssertEqual(h.coordinator.shiftState, .off)
        XCTAssertEqual(h.coordinator.effectiveContext.source, .unknown)
        h.type(" and more")
        XCTAssertEqual(h.text, "Earlier text and more")
    }

    func testAHostThatGoesNilMidSentenceKeepsItsPlace() {
        let host = StaleHostBridge()
        let h = TypingHarness(staleHost: host)
        h.type("hello there.")
        host.reporting = .nilContext
        h.type(" ok teh ")
        XCTAssertEqual(h.text, "Hello there. Ok the ")
    }

    // MARK: - Truncated context (web views)

    func testAHostThatReportsAShortWindowStillGetsExactTyping() {
        let host = StaleHostBridge()
        host.reporting = .window(3)
        let h = TypingHarness(staleHost: host)
        h.type("hello world. see teh cat  ok")
        XCTAssertEqual(h.text, "Hello world. See the cat. Ok")
    }

    func testUndoWorksAgainstAShortWindow() {
        let host = StaleHostBridge()
        host.reporting = .window(2)
        let h = TypingHarness(staleHost: host)
        h.type("see teh ")
        XCTAssertTrue(h.backspace().contains(.undidReplacement))
        XCTAssertEqual(h.text, "See teh")
    }

    func testAnEmptyContextAfterALineBreakDoesNotLoseTheSession() {
        let host = StaleHostBridge()
        let h = TypingHarness(staleHost: host)
        h.type("hello\n")
        host.reporting = .fixed("")
        XCTAssertEqual(h.hostCallback().reconcile, .inSync)
        XCTAssertEqual(h.coordinator.shiftState, .autoOnce)
        host.reporting = .live
        h.type("teh ")
        XCTAssertEqual(h.text, "Hello\nThe ")
    }

    // MARK: - Contradictory host

    func testAContradictoryHostBlocksCorrectionAndThenRebuildsTheShadow() {
        let host = StaleHostBridge()
        let h = TypingHarness(staleHost: host)
        h.type("see teh")
        host.reporting = .fixed("something else entirely")
        let space = h.space()
        XCTAssertFalse(space.contains(.autocorrected))
        XCTAssertEqual(h.text, "See teh ", "no destructive edit against a host that disagrees")

        XCTAssertEqual(h.hostCallback().reconcile, .lagging(retry: 2))
        let rebuilt = h.hostCallback()
        XCTAssertEqual(rebuilt.reconcile, .rebuiltFromHost)
        XCTAssertEqual(h.coordinator.shadowEngine.shadow.tail, "something else entirely")
        XCTAssertTrue(h.coordinator.shadowEngine.shadow.pendingOperations.isEmpty)
    }

    func testAHostRewriteInvalidatesTheUndo() {
        let host = StaleHostBridge()
        let h = TypingHarness(staleHost: host)
        h.type("see teh ")
        XCTAssertNotNil(h.coordinator.shadowEngine.lastAutoReplacement)
        h.hostCallback()
        // The app replaces its own text, as a formatter or a paste does.
        host.real.setText("Completely different ")
        XCTAssertEqual(h.hostCallback().reconcile, .rebuiltFromHost)
        XCTAssertNil(h.coordinator.shadowEngine.lastAutoReplacement)
        XCTAssertEqual(h.backspace().events, [.deleted(graphemes: 1)])
        XCTAssertEqual(h.text, "Completely different")
    }

    func testAClearedFieldStartsAFreshSentence() {
        let host = StaleHostBridge()
        let h = TypingHarness(staleHost: host)
        h.type("see teh ")
        h.hostCallback()
        // The message is sent and the app empties its field.
        host.real.setText("")
        let callback = h.hostCallback()
        XCTAssertEqual(callback.reconcile, .fieldReset)
        XCTAssertEqual(callback.shiftState, .autoOnce)
        XCTAssertNil(h.coordinator.shadowEngine.lastAutoReplacement)
        h.type("next")
        XCTAssertEqual(h.text, "Next")
    }

    // MARK: - Lifecycle

    func testADocumentChangeWipesTheSession() {
        let h = TypingHarness()
        h.type("see teh ")
        h.backspace()
        h.type(" teh ")
        XCTAssertTrue(h.coordinator.corrector.isSuppressed("teh"))
        XCTAssertNotEqual(h.coordinator.shadowEngine.shadow.tail, "")

        h.memory.documentIdentifier = "another-document"
        h.memory.setText("")
        let changed = h.coordinator.handleDocumentChanged(traits: YapTextFieldTraits(), now: 400)
        XCTAssertEqual(changed.events, [.wiped])
        XCTAssertEqual(changed.shiftState, .autoOnce)
        XCTAssertEqual(h.coordinator.shadowEngine.shadow.documentID, "another-document")
        XCTAssertEqual(h.coordinator.shadowEngine.shadow.tail, "")
        XCTAssertFalse(h.coordinator.corrector.isSuppressed("teh"))
        h.advance(300)
        h.type("teh ")
        XCTAssertEqual(h.text, "The ")
    }

    func testADocumentChangeTheSurfaceDidNotReportIsNoticedOnTheNextKey() {
        let h = TypingHarness()
        h.type("see teh ")
        h.memory.documentIdentifier = "another-document"
        let result = h.backspace()
        XCTAssertEqual(result.events, [.deleted(graphemes: 1)], "the undo belonged to the other document")
        XCTAssertEqual(h.text, "See the")
        XCTAssertEqual(h.coordinator.shadowEngine.shadow.documentID, "another-document")
    }

    func testAHostCallbackNoticesADocumentChange() {
        let h = TypingHarness()
        h.type("see teh ")
        h.memory.documentIdentifier = "another-document"
        let callback = h.hostCallback()
        XCTAssertEqual(callback.events, [.wiped])
        XCTAssertNil(h.coordinator.shadowEngine.lastAutoReplacement)
    }

    func testDisappearingClearsEverythingSensitive() {
        let h = TypingHarness()
        h.type("see teh ")
        h.backspace()
        h.type(" hel")
        h.suggestion(slot: 1)
        h.coordinator.handleShiftHoldBegan(now: 300)
        h.coordinator.handleBackspaceDown(now: 300)
        h.coordinator.handleTrackpadBegan(now: 300)

        let gone = h.coordinator.handleDisappear()
        XCTAssertEqual(gone.events, [.wiped])
        let engine = h.coordinator.shadowEngine
        XCTAssertEqual(engine.shadow.tail, "")
        XCTAssertNil(engine.shadow.documentID)
        XCTAssertTrue(engine.shadow.pendingOperations.isEmpty)
        XCTAssertNil(engine.lastAutoReplacement)
        XCTAssertFalse(engine.autoSpace.active)
        XCTAssertNil(engine.autoPeriodUndo)
        XCTAssertNil(engine.smartDashUndo)
        XCTAssertTrue(h.coordinator.corrector.sessionSuppressed.isEmpty)
        XCTAssertNil(h.coordinator.punctuation.firstManualSpace)
        XCTAssertFalse(h.coordinator.backspace.isActive)
        XCTAssertEqual(h.coordinator.trackpad.phase, .idle)
        XCTAssertEqual(h.coordinator.shiftState, .off)
        XCTAssertFalse(h.coordinator.shift.isHeld)
        XCTAssertTrue(h.coordinator.quickType.isEmpty)
        XCTAssertEqual(h.coordinator.handleBackspaceRepeat(now: 301).events, [.ignored])
    }

    func testTheSessionResumesCleanlyAfterDisappearing() {
        let h = TypingHarness()
        h.type("see teh ")
        h.coordinator.handleDisappear()
        h.advance(60)
        // No stale undo survives: Backspace is one plain delete.
        XCTAssertEqual(h.backspace().events, [.deleted(graphemes: 1)])
        XCTAssertEqual(h.text, "See the")
        h.type(" teh ")
        XCTAssertEqual(h.text, "See the the ")
    }

    func testAFieldThatTurnsSecureIsWipedAndStopsBeingShadowed() {
        let h = TypingHarness()
        h.type("see teh ")
        let secured = h.coordinator.handleTraitsChanged(YapTextFieldTraits(isSecureTextEntry: true), now: 400)
        XCTAssertEqual(secured.events, [.wiped])
        XCTAssertFalse(h.coordinator.shadowEngine.isEnabled)
        XCTAssertEqual(h.coordinator.shadowEngine.shadow.tail, "")
        XCTAssertNil(h.coordinator.shadowEngine.lastAutoReplacement)
        XCTAssertEqual(secured.quickType, .suppressed)
        h.type("teh ")
        XCTAssertEqual(h.text, "See the teh ")
    }

    func testATraitChangeThatKeepsTheFieldOpenKeepsTheSession() {
        let h = TypingHarness()
        h.type("see teh ")
        let same = h.coordinator.handleTraitsChanged(YapTextFieldTraits(), now: 400)
        XCTAssertEqual(same.events, [])
        let relaxed = h.coordinator.handleTraitsChanged(YapTextFieldTraits(autocorrectionEnabled: false), now: 400)
        XCTAssertEqual(relaxed.events, [])
        XCTAssertNotNil(h.coordinator.shadowEngine.lastAutoReplacement)
        XCTAssertFalse(h.coordinator.policy.allowsAutocorrection)
    }

    func testAnIdleReconcileConfirmsThePendingEdits() {
        let h = TypingHarness()
        h.type("hello")
        XCTAssertFalse(h.coordinator.shadowEngine.shadow.pendingOperations.isEmpty)
        h.advance(YapTextShadowEngine.idleReconcileInterval)
        let idle = h.coordinator.handleIdle(now: h.now)
        XCTAssertEqual(idle.reconcile, .inSync)
        XCTAssertTrue(h.coordinator.shadowEngine.shadow.pendingOperations.isEmpty)
        XCTAssertEqual(h.coordinator.shadowEngine.shadow.tail, "Hello")
    }

    func testALongSessionKeepsTheShadowBounded() {
        let h = TypingHarness()
        h.coordinator.quickTypeMode = .deferred
        for _ in 0..<40 {
            h.type("the cat was here and went home. ")
        }
        XCTAssertLessThanOrEqual(h.coordinator.shadowEngine.shadow.tail.count, YapTextShadow.maxTailGraphemes)
        XCTAssertLessThanOrEqual(
            h.coordinator.shadowEngine.shadow.pendingOperations.count, YapTextShadow.maxPendingOperations
        )
        XCTAssertTrue(h.text.hasSuffix("The cat was here and went home. "))
        XCTAssertEqual(h.text.count, 40 * 32)
    }
}
