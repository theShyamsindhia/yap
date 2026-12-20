import XCTest
@testable import YapCore

/// The Shift state machine and automatic capitals (spec section 3.3).
final class YapShiftEngineTests: XCTestCase {
    // MARK: - Taps

    func testAFirstTapArmsShiftOnceAndALaterTapTurnsItOff() {
        var shift = YapShiftEngine()
        XCTAssertEqual(shift.state, .off)
        shift.handleShiftTap(now: 10)
        XCTAssertEqual(shift.state, .manualOnce)
        XCTAssertTrue(shift.isUppercaseActive)
        shift.handleShiftTap(now: 10.5)
        XCTAssertEqual(shift.state, .off)
        XCTAssertFalse(shift.isUppercaseActive)
    }

    func testASecondTapWithin320MillisecondsIsCapsLock() {
        var shift = YapShiftEngine()
        shift.handleShiftTap(now: 10)
        shift.handleShiftTap(now: 10.2)
        XCTAssertEqual(shift.state, .capsLock)

        var atTheLimit = YapShiftEngine()
        atTheLimit.handleShiftTap(now: 0)
        atTheLimit.handleShiftTap(now: 0.320)
        XCTAssertEqual(atTheLimit.state, .capsLock)

        var justLate = YapShiftEngine()
        justLate.handleShiftTap(now: 0)
        justLate.handleShiftTap(now: 0.321)
        XCTAssertEqual(justLate.state, .off)
    }

    func testATapTurnsCapsLockOff() {
        var shift = YapShiftEngine()
        shift.handleShiftTap(now: 10)
        shift.handleShiftTap(now: 10.1)
        XCTAssertEqual(shift.state, .capsLock)
        // Even a tap right after: the pair that made Caps Lock is used up.
        shift.handleShiftTap(now: 10.2)
        XCTAssertEqual(shift.state, .off)
    }

    func testALetterBetweenTwoTapsBreaksTheDoubleTap() {
        var shift = YapShiftEngine()
        shift.handleShiftTap(now: 10)
        shift.consumeForInsertedCharacter()
        XCTAssertEqual(shift.state, .off)
        shift.handleShiftTap(now: 10.1)
        XCTAssertEqual(shift.state, .manualOnce)
    }

    // MARK: - Automatic Shift and suppression

    func testAutoCapitalizationArmsAndDisarmsOnlyTheAutomaticState() {
        var shift = YapShiftEngine()
        shift.applyAutoCapitalization(true)
        XCTAssertEqual(shift.state, .autoOnce)
        shift.applyAutoCapitalization(false)
        XCTAssertEqual(shift.state, .off)

        shift.handleShiftTap(now: 1)
        shift.applyAutoCapitalization(false)
        XCTAssertEqual(shift.state, .manualOnce, "a manual Shift is the user's")

        shift.handleShiftTap(now: 1.1)
        XCTAssertEqual(shift.state, .capsLock)
        shift.applyAutoCapitalization(false)
        shift.applyAutoCapitalization(true)
        XCTAssertEqual(shift.state, .capsLock)
    }

    func testTappingAnAutomaticShiftSuppressesItAndATextChangeDoesNotBringItBack() {
        var shift = YapShiftEngine()
        shift.applyAutoCapitalization(true)
        shift.handleShiftTap(now: 5)
        XCTAssertEqual(shift.state, .manualSuppressed)
        XCTAssertFalse(shift.isUppercaseActive)
        // The host's textDidChange arrives right after and re-evaluates.
        shift.applyAutoCapitalization(true)
        shift.applyAutoCapitalization(true)
        XCTAssertEqual(shift.state, .manualSuppressed)
    }

    func testSuppressionSurvivesLettersAndIsClearedByASeparator() {
        var shift = YapShiftEngine()
        shift.applyAutoCapitalization(true)
        shift.handleShiftTap(now: 5)
        shift.consumeForInsertedCharacter()
        shift.applyAutoCapitalization(true)
        XCTAssertEqual(shift.state, .manualSuppressed)
        shift.handleSeparator()
        XCTAssertEqual(shift.state, .off)
        shift.applyAutoCapitalization(true)
        XCTAssertEqual(shift.state, .autoOnce)
    }

    func testSuppressionIsClearedByACursorMoveAFieldChangeAndAShiftTap() {
        func suppressed() -> YapShiftEngine {
            var shift = YapShiftEngine()
            shift.applyAutoCapitalization(true)
            shift.handleShiftTap(now: 5)
            XCTAssertEqual(shift.state, .manualSuppressed)
            return shift
        }
        var moved = suppressed()
        moved.handleCursorMove()
        XCTAssertEqual(moved.state, .off)

        var changed = suppressed()
        changed.handleFieldChange()
        XCTAssertEqual(changed.state, .off)

        var tapped = suppressed()
        tapped.handleShiftTap(now: 9)
        XCTAssertEqual(tapped.state, .manualOnce)
    }

    func testADoubleTapOnAnAutomaticShiftIsStillCapsLock() {
        var shift = YapShiftEngine()
        shift.applyAutoCapitalization(true)
        shift.handleShiftTap(now: 5)
        shift.handleShiftTap(now: 5.2)
        XCTAssertEqual(shift.state, .capsLock)
    }

    func testTurningShiftOffWhereACapitalWouldBeAutomaticStaysOff() {
        var shift = YapShiftEngine()
        shift.handleShiftTap(now: 1)
        shift.handleShiftTap(now: 1.1)
        XCTAssertEqual(shift.state, .capsLock)
        shift.handleShiftTap(now: 3, autoCapWouldApply: true)
        XCTAssertEqual(shift.state, .manualSuppressed)
        shift.applyAutoCapitalization(true)
        XCTAssertEqual(shift.state, .manualSuppressed)
    }

    // MARK: - Typing

    func testALetterConsumesAOneShotShift() {
        var auto = YapShiftEngine()
        auto.applyAutoCapitalization(true)
        auto.consumeForInsertedCharacter()
        XCTAssertEqual(auto.state, .off)

        var manual = YapShiftEngine()
        manual.handleShiftTap(now: 1)
        manual.consumeForInsertedCharacter()
        XCTAssertEqual(manual.state, .off)
    }

    func testCapsLockSurvivesLetters() {
        var shift = YapShiftEngine()
        shift.handleShiftTap(now: 1)
        shift.handleShiftTap(now: 1.1)
        for _ in 0..<5 { shift.consumeForInsertedCharacter() }
        XCTAssertEqual(shift.state, .capsLock)
        XCTAssertTrue(shift.isUppercaseActive)
    }

    func testAPunctuationMarkDoesNotConsumeAOneShotShift() {
        var shift = YapShiftEngine()
        shift.applyAutoCapitalization(true)
        shift.consumeForInsertedCharacter(isLetter: false)
        XCTAssertEqual(shift.state, .autoOnce)
    }

    // MARK: - Chords

    func testAShiftChordInsertsCapitalsAndReturnsToOff() {
        var shift = YapShiftEngine()
        shift.beginHold()
        XCTAssertTrue(shift.isHeld)
        XCTAssertTrue(shift.isUppercaseActive)
        shift.consumeForInsertedCharacter()
        shift.consumeForInsertedCharacter()
        XCTAssertTrue(shift.isUppercaseActive, "letters stay capitals while Shift is held")
        shift.endHold(now: 2)
        XCTAssertEqual(shift.state, .off)
        XCTAssertFalse(shift.isUppercaseActive)
    }

    func testAShiftChordDoesNotCancelCapsLock() {
        var shift = YapShiftEngine()
        shift.handleShiftTap(now: 1)
        shift.handleShiftTap(now: 1.1)
        shift.beginHold()
        shift.consumeForInsertedCharacter()
        shift.endHold(now: 3)
        XCTAssertEqual(shift.state, .capsLock)
    }

    func testAHoldWithNothingTypedIsATap() {
        var shift = YapShiftEngine()
        shift.beginHold()
        shift.endHold(now: 1)
        XCTAssertEqual(shift.state, .manualOnce)
        shift.beginHold()
        shift.endHold(now: 1.2)
        XCTAssertEqual(shift.state, .capsLock)
    }

    func testAChordIsNotHalfOfADoubleTap() {
        var shift = YapShiftEngine()
        shift.handleShiftTap(now: 1)
        shift.beginHold()
        shift.consumeForInsertedCharacter()
        shift.endHold(now: 1.1)
        XCTAssertEqual(shift.state, .off)
        shift.handleShiftTap(now: 1.2)
        XCTAssertEqual(shift.state, .manualOnce)
    }

    func testASlideFromShiftToALetterConsumesTheModifierOnce() {
        var shift = YapShiftEngine()
        shift.handleShiftTap(now: 1)
        shift.consumeForInsertedCharacter(isChord: true)
        XCTAssertEqual(shift.state, .off)

        var caps = YapShiftEngine()
        caps.handleShiftTap(now: 1)
        caps.handleShiftTap(now: 1.1)
        caps.consumeForInsertedCharacter(isChord: true)
        XCTAssertEqual(caps.state, .capsLock)
    }

    func testACancelledHoldChangesNothing() {
        var shift = YapShiftEngine()
        shift.applyAutoCapitalization(true)
        shift.beginHold()
        shift.cancelHold()
        XCTAssertFalse(shift.isHeld)
        XCTAssertEqual(shift.state, .autoOnce)
        shift.endHold(now: 1)
        XCTAssertEqual(shift.state, .autoOnce)
    }

    func testACancelledHoldIsNotATap() {
        var shift = YapShiftEngine()
        shift.beginHold()
        XCTAssertTrue(shift.isUppercaseActive)
        shift.cancelHold()
        XCTAssertFalse(shift.isHeld)
        XCTAssertFalse(shift.isUppercaseActive)
        XCTAssertEqual(shift.state, .off, "a lifted finger would have armed Shift; a cancelled one does not")
        // Nor is it the first half of a double tap.
        shift.handleShiftTap(now: 1.0)
        XCTAssertEqual(shift.state, .manualOnce)
    }

    func testACancelledHoldAfterAChordSpendsTheOneShotButKeepsCapsLock() {
        var once = YapShiftEngine()
        once.handleShiftTap(now: 1)
        once.beginHold()
        once.consumeForInsertedCharacter()
        once.cancelHold()
        XCTAssertEqual(once.state, .off)
        XCTAssertFalse(once.isUppercaseActive)

        var caps = YapShiftEngine()
        caps.handleShiftTap(now: 1)
        caps.handleShiftTap(now: 1.1)
        caps.beginHold()
        caps.consumeForInsertedCharacter()
        caps.cancelHold()
        XCTAssertEqual(caps.state, .capsLock)

        // Cancelling when nothing is held changes nothing.
        var idle = YapShiftEngine()
        idle.handleShiftTap(now: 1)
        idle.cancelHold()
        XCTAssertEqual(idle.state, .manualOnce)
    }

    func testFieldChangeResetsEverything() {
        var shift = YapShiftEngine()
        shift.handleShiftTap(now: 1)
        shift.handleShiftTap(now: 1.1)
        shift.beginHold()
        shift.handleFieldChange()
        XCTAssertEqual(shift.state, .off)
        XCTAssertFalse(shift.isHeld)
        // The tap before the change is not half of a double tap after it.
        shift.handleShiftTap(now: 1.2)
        XCTAssertEqual(shift.state, .manualOnce)
    }

    func testKeySymbols() {
        XCTAssertEqual(YapShiftState.off.symbolName, "shift")
        XCTAssertEqual(YapShiftState.manualSuppressed.symbolName, "shift")
        XCTAssertEqual(YapShiftState.autoOnce.symbolName, "shift.fill")
        XCTAssertEqual(YapShiftState.manualOnce.symbolName, "shift.fill")
        XCTAssertEqual(YapShiftState.capsLock.symbolName, "capslock.fill")
        XCTAssertFalse(YapShiftState.manualSuppressed.isUppercase)
    }

    // MARK: - Automatic capitals

    private func capitalizes(
        _ context: String,
        atFieldStart: Bool = true,
        _ traits: YapTextFieldTraits = YapTextFieldTraits()
    ) -> Bool {
        YapAutoCapEvaluator.shouldCapitalize(
            contextBefore: context, startsAtFieldStart: atFieldStart, traits: traits, policy: traits.policy
        )
    }

    func testSentencesModeCapitalizesAtTheFieldStartOnly() {
        XCTAssertTrue(capitalizes(""))
        XCTAssertFalse(capitalizes("", atFieldStart: false), "an unknown start is not a field start")
        XCTAssertFalse(capitalizes("Hello"))
        XCTAssertFalse(capitalizes("Hello "))
        XCTAssertFalse(capitalizes("Hello, "))
    }

    func testSentencesModeCapitalizesAfterATerminatorAndASpace() {
        for context in ["Hello. ", "Hello! ", "Hello? ", "Hello… ", "Hello.  ", "Wait?! "] {
            XCTAssertTrue(capitalizes(context), context)
        }
        for context in ["Hello.", "Hello!", "Hello?", "Hello…"] {
            XCTAssertFalse(capitalizes(context), "\(context) has no space yet")
        }
    }

    func testSentencesModeCapitalizesAfterANewline() {
        XCTAssertTrue(capitalizes("Hello\n"))
        XCTAssertTrue(capitalizes("Hello.\n"))
        XCTAssertTrue(capitalizes("Dear team,\n\n"))
        XCTAssertTrue(capitalizes("Hello\n", atFieldStart: false))
    }

    func testClosingQuotesAndBracketsAreLookedThrough() {
        XCTAssertTrue(capitalizes("He said “hi.” "))
        XCTAssertTrue(capitalizes("He said \"hi.\" "))
        XCTAssertTrue(capitalizes("(Done.) "))
        XCTAssertTrue(capitalizes("Really?’ "))
        XCTAssertFalse(capitalizes("He said “hi” "))
    }

    func testAnOpeningQuoteOrBracketBeforeTheCursorStillStartsASentence() {
        XCTAssertTrue(capitalizes("He left. “"))
        XCTAssertTrue(capitalizes("He left. ("))
        XCTAssertTrue(capitalizes("“"))
        XCTAssertTrue(capitalizes("\""))
        XCTAssertFalse(capitalizes("He said “"))
        XCTAssertFalse(capitalizes("don'"))
    }

    func testDecimalsAndDomainsDoNotStartASentence() {
        XCTAssertFalse(capitalizes("Pi is 3.14 "))
        XCTAssertFalse(capitalizes("Pi is 3."))
        XCTAssertFalse(capitalizes("Pi is 3.1"))
        XCTAssertFalse(capitalizes("Go to apple.com "))
        XCTAssertFalse(capitalizes("Go to apple."))
        XCTAssertFalse(capitalizes("Go to www. "))
        XCTAssertTrue(capitalizes("Go to apple.com. "))
    }

    func testCommonAbbreviationsDoNotStartASentence() {
        let abbreviations = [
            "Mr.", "Mrs.", "Ms.", "Dr.", "Prof.", "Jr.", "Sr.", "vs.", "etc.", "e.g.", "i.e.",
            "U.S.", "U.K."
        ]
        for abbreviation in abbreviations {
            XCTAssertFalse(capitalizes("Ask \(abbreviation) "), abbreviation)
            XCTAssertFalse(capitalizes("\(abbreviation) "), "\(abbreviation) at the field start")
        }
        XCTAssertFalse(capitalizes("(see Dr. "))
    }

    func testInitialsDoNotStartASentenceButThePronounDoes() {
        XCTAssertFalse(capitalizes("Written by J. "))
        XCTAssertFalse(capitalizes("Written by J.K. "))
        XCTAssertFalse(capitalizes("At 5 a.m. "))
        XCTAssertTrue(capitalizes("So am I. "))
        XCTAssertTrue(capitalizes("Option a. "))
    }

    func testWordsModeCapitalizesEveryWord() {
        let traits = YapTextFieldTraits(autocapitalizationKind: .words)
        XCTAssertTrue(capitalizes("", traits))
        XCTAssertTrue(capitalizes("John ", traits))
        XCTAssertTrue(capitalizes("John\n", traits))
        XCTAssertTrue(capitalizes("John (", traits))
        XCTAssertTrue(capitalizes("John “", traits))
        XCTAssertTrue(capitalizes("John \"", traits))
        XCTAssertFalse(capitalizes("John", traits))
        XCTAssertFalse(capitalizes("John’", traits))
        XCTAssertFalse(capitalizes("O'", traits))
        XCTAssertFalse(capitalizes("", atFieldStart: false, traits))
    }

    func testAllCharactersModeAlwaysCapitalizes() {
        let traits = YapTextFieldTraits(autocapitalizationKind: .allCharacters)
        XCTAssertTrue(capitalizes("", traits))
        XCTAssertTrue(capitalizes("AB", traits))
        XCTAssertTrue(capitalizes("AB C", atFieldStart: false, traits))
    }

    func testNoneModeNeverCapitalizes() {
        let traits = YapTextFieldTraits(autocapitalizationKind: YapAutocapitalizationKind.none)
        XCTAssertFalse(capitalizes("", traits))
        XCTAssertFalse(capitalizes("Hello. ", traits))
        XCTAssertFalse(capitalizes("Hello\n", traits))
    }

    func testAMissingAutocapitalizationTraitMeansSentences() {
        let traits = YapTextFieldTraits(autocapitalizationKind: nil)
        XCTAssertTrue(capitalizes("", traits))
        XCTAssertTrue(capitalizes("Hi. ", traits))
        XCTAssertFalse(capitalizes("Hi ", traits))
    }

    func testRestrictedAndAddressFieldsNeverCapitalize() {
        let fields: [YapTextFieldTraits] = [
            YapTextFieldTraits(keyboardKind: .url),
            YapTextFieldTraits(keyboardKind: .emailAddress),
            YapTextFieldTraits(keyboardKind: .numberPad),
            YapTextFieldTraits(keyboardKind: .decimalPad),
            YapTextFieldTraits(keyboardKind: .phonePad),
            YapTextFieldTraits(keyboardKind: .namePhonePad),
            YapTextFieldTraits(keyboardKind: .numbersAndPunctuation),
            YapTextFieldTraits(isSecureTextEntry: true),
            YapTextFieldTraits(isCodeOrIdentifierField: true),
            YapTextFieldTraits(keyboardKind: .url, autocapitalizationKind: .allCharacters)
        ]
        for traits in fields {
            XCTAssertFalse(capitalizes("", traits), "\(traits.keyboardKind)")
            XCTAssertFalse(capitalizes("Hello. ", traits), "\(traits.keyboardKind)")
        }
    }
}
