import XCTest
@testable import YapCore

/// Curly quotes, smart dashes, the apostrophe's return to letters, the double-space full
/// stop and suggestion space-eating (spec section 3.4).
final class YapSmartPunctuationEngineTests: XCTestCase {
    private let prose = YapTextFieldTraits()

    private func edit(
        _ character: Character,
        after context: String,
        traits: YapTextFieldTraits = YapTextFieldTraits(),
        canEatAutoSpace: Bool = false,
        canReplacePreviousHyphen: Bool = true,
        engine: inout YapSmartPunctuationEngine
    ) -> YapPunctuationEdit {
        engine.edit(
            forCharacter: character,
            contextBefore: context,
            canEatAutoSpace: canEatAutoSpace,
            canReplacePreviousHyphen: canReplacePreviousHyphen,
            traits: traits,
            policy: traits.policy
        )
    }

    private func typed(
        _ character: Character,
        after context: String,
        traits: YapTextFieldTraits = YapTextFieldTraits()
    ) -> String {
        var engine = YapSmartPunctuationEngine()
        return edit(character, after: context, traits: traits, engine: &engine).insert
    }

    // MARK: - Curly quotes

    func testDoubleQuoteOpensAfterStartWhitespaceNewlineAndOpeningDelimiters() {
        for context in ["", "She said ", "Line\n", "(", "[", "{", "note—"] {
            XCTAssertEqual(typed("\"", after: context), "“", "after \(context.debugDescription)")
        }
    }

    func testDoubleQuoteClosesAnywhereElse() {
        for context in ["She said “hello", "“Stop.", "“Really?", "“Yes!", "“ok)"] {
            XCTAssertEqual(typed("\"", after: context), "”", "after \(context)")
        }
    }

    func testApostropheOpensOrClosesTheSameWay() {
        XCTAssertEqual(typed("'", after: ""), "‘")
        XCTAssertEqual(typed("'", after: "He said "), "‘")
        XCTAssertEqual(typed("'", after: "("), "‘")
        XCTAssertEqual(typed("'", after: "“"), "‘")
        XCTAssertEqual(typed("'", after: "don"), "’")
        XCTAssertEqual(typed("'", after: "James"), "’")
        XCTAssertEqual(typed("'", after: "‘quoted"), "’")
    }

    func testQuotesStayStraightAfterADigitForFeetAndInches() {
        XCTAssertEqual(typed("'", after: "5"), "'")
        XCTAssertEqual(typed("\"", after: "5'10"), "\"")
        XCTAssertEqual(typed("\"", after: "He is 6"), "\"")
    }

    func testCurlyQuotesAreMarkedAsATransformation() {
        var engine = YapSmartPunctuationEngine()
        let result = edit("\"", after: "", engine: &engine)
        XCTAssertEqual(result.transform, .curlyQuote)
        XCTAssertEqual(result.deleteBefore, 0)
        XCTAssertFalse(result.ateAutoSpace)
    }

    func testQuotesStayStraightWhenTheFieldTurnsSmartQuotesOff() {
        let traits = YapTextFieldTraits(smartQuotesEnabled: false)
        XCTAssertEqual(typed("\"", after: "", traits: traits), "\"")
        XCTAssertEqual(typed("'", after: "don", traits: traits), "'")
    }

    func testQuotesStayStraightInAddressSecureASCIIAndCodeFields() {
        let fields: [YapTextFieldTraits] = [
            YapTextFieldTraits(keyboardKind: .url),
            YapTextFieldTraits(keyboardKind: .emailAddress),
            YapTextFieldTraits(keyboardKind: .asciiCapable),
            YapTextFieldTraits(keyboardKind: .numberPad),
            YapTextFieldTraits(isSecureTextEntry: true),
            YapTextFieldTraits(isCodeOrIdentifierField: true)
        ]
        for traits in fields {
            var engine = YapSmartPunctuationEngine()
            let quote = edit("\"", after: "say ", traits: traits, engine: &engine)
            XCTAssertEqual(quote.insert, "\"", "\(traits.keyboardKind)")
            XCTAssertEqual(quote.transform, YapPunctuationEdit.Transform.none)
            XCTAssertEqual(typed("'", after: "don", traits: traits), "'", "\(traits.keyboardKind)")
            XCTAssertEqual(typed("-", after: "a-", traits: traits), "-", "\(traits.keyboardKind)")
        }
    }

    func testQuotesStayStraightInCodeLikeContexts() {
        XCTAssertEqual(typed("\"", after: "run `print("), "\"")
        XCTAssertEqual(typed("'", after: "my_var"), "'")
        XCTAssertEqual(typed("\"", after: "https://example.com/?q="), "\"")
        XCTAssertEqual(typed("'", after: "C:\\Users"), "'")
        // A closed code span is prose again.
        XCTAssertEqual(typed("\"", after: "run `ls` then say "), "“")
    }

    func testCodeLikeDetection() {
        XCTAssertTrue(YapSmartPunctuationEngine.isCodeLike(contextBefore: "see https://yap.app", traits: prose))
        XCTAssertTrue(YapSmartPunctuationEngine.isCodeLike(contextBefore: "go to www.yap", traits: prose))
        XCTAssertTrue(YapSmartPunctuationEngine.isCodeLike(contextBefore: "mail raj@yap.app", traits: prose))
        XCTAssertTrue(YapSmartPunctuationEngine.isCodeLike(contextBefore: "set user_name", traits: prose))
        XCTAssertTrue(YapSmartPunctuationEngine.isCodeLike(contextBefore: "type `git st", traits: prose))
        XCTAssertFalse(YapSmartPunctuationEngine.isCodeLike(contextBefore: "see https://yap.app then ", traits: prose))
        XCTAssertFalse(YapSmartPunctuationEngine.isCodeLike(contextBefore: "meet @raj", traits: prose))
        XCTAssertFalse(YapSmartPunctuationEngine.isCodeLike(contextBefore: "`code`\nplain text", traits: prose))
        XCTAssertTrue(YapSmartPunctuationEngine.isCodeLike(
            contextBefore: "plain", traits: YapTextFieldTraits(isCodeOrIdentifierField: true)
        ))
    }

    // MARK: - Smart dash

    func testTwoHyphensBecomeAnEmDashByReplacingTheFirst() {
        var engine = YapSmartPunctuationEngine()
        let first = edit("-", after: "well", engine: &engine)
        XCTAssertEqual(first.insert, "-")
        XCTAssertEqual(first.deleteBefore, 0)
        let second = edit("-", after: "well-", engine: &engine)
        XCTAssertEqual(second.insert, "—")
        XCTAssertEqual(second.deleteBefore, 1)
        XCTAssertEqual(second.transform, .smartDash)
    }

    func testNoDashConversionWithoutAVerifiedHyphen() {
        var engine = YapSmartPunctuationEngine()
        let result = edit("-", after: "well-", canReplacePreviousHyphen: false, engine: &engine)
        XCTAssertEqual(result.insert, "-")
        XCTAssertEqual(result.deleteBefore, 0)
        XCTAssertEqual(result.transform, YapPunctuationEdit.Transform.none)
    }

    func testNoDashConversionWhenTheFieldTurnsSmartDashesOff() {
        let traits = YapTextFieldTraits(smartDashesEnabled: false)
        XCTAssertEqual(typed("-", after: "well-", traits: traits), "-")
        // Quotes are a separate trait.
        XCTAssertEqual(typed("\"", after: "", traits: traits), "“")
    }

    func testUndoingADashSuppressesConversionForTheNextHyphenOnly() {
        var engine = YapSmartPunctuationEngine()
        _ = edit("-", after: "well-", engine: &engine)
        engine.noteDashUndo()
        XCTAssertTrue(engine.suppressesNextDashConversion)

        let next = edit("-", after: "well--", engine: &engine)
        XCTAssertEqual(next.insert, "-")
        XCTAssertEqual(next.deleteBefore, 0)
        XCTAssertFalse(engine.suppressesNextDashConversion)

        let later = edit("-", after: "a-", engine: &engine)
        XCTAssertEqual(later.insert, "—")
    }

    func testAnotherCharacterClearsTheDashSuppression() {
        var engine = YapSmartPunctuationEngine()
        engine.noteDashUndo()
        _ = edit("x", after: "well--", engine: &engine)
        XCTAssertFalse(engine.suppressesNextDashConversion)
    }

    // MARK: - Layer return

    func testAnApostropheReturnsToLettersInEitherForm() {
        var engine = YapSmartPunctuationEngine()
        XCTAssertTrue(edit("'", after: "don", engine: &engine).returnsToLettersLayer)
        XCTAssertTrue(edit("’", after: "don", engine: &engine).returnsToLettersLayer)
        let straight = YapTextFieldTraits(smartQuotesEnabled: false)
        XCTAssertTrue(edit("'", after: "don", traits: straight, engine: &engine).returnsToLettersLayer)
        XCTAssertTrue(edit("'", after: "", engine: &engine).returnsToLettersLayer, "an opening ‘ is still the apostrophe key")
    }

    func testOtherSymbolsAndDigitsStayOnTheirLayer() {
        var engine = YapSmartPunctuationEngine()
        for character in ["1", "0", ".", ",", "?", "!", "\"", "-", "@", "#", "(", "$"] as [Character] {
            XCTAssertFalse(edit(character, after: "a", engine: &engine).returnsToLettersLayer, "\(character)")
        }
    }

    func testSpaceAndReturnSignalTheLettersLayer() {
        XCTAssertTrue(YapSmartPunctuationEngine.returnsToLettersLayer(after: " "))
        XCTAssertTrue(YapSmartPunctuationEngine.returnsToLettersLayer(after: "\n"))
        XCTAssertTrue(YapSmartPunctuationEngine.returnsToLettersLayer(after: "'"))
        XCTAssertFalse(YapSmartPunctuationEngine.returnsToLettersLayer(after: "7"))
        XCTAssertFalse(YapSmartPunctuationEngine.returnsToLettersLayer(after: ".com"))
        XCTAssertFalse(YapSmartPunctuationEngine.returnsToLettersLayer(after: ""))
    }

    // MARK: - Double-space full stop

    private func secondSpace(
        after context: String,
        gap: TimeInterval = 0.2,
        verified: Bool = true,
        traits: YapTextFieldTraits = YapTextFieldTraits()
    ) -> YapSpaceEdit {
        var engine = YapSmartPunctuationEngine()
        engine.noteManualSpace(now: 10, contextBeforeSpace: context, documentID: "d", cursorToken: 1)
        return engine.edit(
            forManualSpaceAt: 10 + gap,
            contextBefore: context + " ",
            firstSpaceVerified: verified,
            traits: traits,
            policy: traits.policy
        )
    }

    func testASecondSpaceWithin500MillisecondsMakesAFullStop() {
        XCTAssertEqual(secondSpace(after: "Hello"), .period(deleteBefore: 1, insert: ". "))
        XCTAssertEqual(secondSpace(after: "Hello", gap: 0.5), .period(deleteBefore: 1, insert: ". "))
        XCTAssertEqual(secondSpace(after: "Hello", gap: 0.501), .space)
        XCTAssertEqual(secondSpace(after: "Hello", gap: 2), .space)
    }

    func testTheFullStopFollowsALetterADigitOrAClosingQuoteOrBracket() {
        XCTAssertEqual(secondSpace(after: "Room 5"), .period(deleteBefore: 1, insert: ". "))
        XCTAssertEqual(secondSpace(after: "He said “hi”"), .period(deleteBefore: 1, insert: ". "))
        XCTAssertEqual(secondSpace(after: "(as agreed)"), .period(deleteBefore: 1, insert: ". "))
        XCTAssertEqual(secondSpace(after: "café"), .period(deleteBefore: 1, insert: ". "))
    }

    func testNoFullStopAfterPunctuationAnEmojiOrNothing() {
        for context in ["Hello.", "Hello!", "Hello?", "Hello,", "Hello:", "Hello—", "Hi 👍", "“", "("] {
            XCTAssertEqual(secondSpace(after: context), .space, context)
        }
    }

    func testNoFullStopWithoutAVerifiedFirstManualSpace() {
        XCTAssertEqual(secondSpace(after: "Hello", verified: false), .space)

        // A space that came with a suggestion was never noted as a manual one.
        let engine = YapSmartPunctuationEngine()
        XCTAssertNil(engine.firstManualSpace)
        XCTAssertEqual(
            engine.edit(
                forManualSpaceAt: 10, contextBefore: "Hello ", firstSpaceVerified: true,
                traits: prose, policy: prose.policy
            ),
            .space
        )
    }

    func testASpaceAfterASpaceIsNotAFirstManualSpace() {
        var engine = YapSmartPunctuationEngine()
        engine.noteManualSpace(now: 10, contextBeforeSpace: "Hello ", documentID: "d", cursorToken: 1)
        XCTAssertNil(engine.firstManualSpace)
        engine.noteManualSpace(now: 10, contextBeforeSpace: "", documentID: "d", cursorToken: 1)
        XCTAssertNil(engine.firstManualSpace)
    }

    func testTheFirstManualSpaceRecordsWhatToVerify() {
        var engine = YapSmartPunctuationEngine()
        engine.noteManualSpace(now: 10, contextBeforeSpace: "Hello", documentID: "d", cursorToken: 7)
        XCTAssertEqual(engine.firstManualSpace?.expectedTail, "o ")
        XCTAssertEqual(engine.firstManualSpace?.cursorToken, 7)
        XCTAssertEqual(engine.firstManualSpace?.documentID, "d")
        XCTAssertEqual(engine.firstManualSpace?.timestamp, 10)
    }

    func testAnythingBetweenTheTwoSpacesCancelsTheFullStop() {
        var typedBetween = YapSmartPunctuationEngine()
        typedBetween.noteManualSpace(now: 10, contextBeforeSpace: "Hello", documentID: "d", cursorToken: 1)
        _ = edit("x", after: "Hello ", engine: &typedBetween)
        XCTAssertNil(typedBetween.firstManualSpace)

        var unrelated = YapSmartPunctuationEngine()
        unrelated.noteManualSpace(now: 10, contextBeforeSpace: "Hello", documentID: "d", cursorToken: 1)
        unrelated.noteUnrelatedAction()
        XCTAssertNil(unrelated.firstManualSpace)

        var reset = YapSmartPunctuationEngine()
        reset.noteManualSpace(now: 10, contextBeforeSpace: "Hello", documentID: "d", cursorToken: 1)
        reset.noteDashUndo()
        reset.reset()
        XCTAssertNil(reset.firstManualSpace)
        XCTAssertFalse(reset.suppressesNextDashConversion)
    }

    func testTheFullStopIsSuppressedByFieldType() {
        let fields: [YapTextFieldTraits] = [
            YapTextFieldTraits(keyboardKind: .url),
            YapTextFieldTraits(keyboardKind: .emailAddress),
            YapTextFieldTraits(keyboardKind: .webSearch),
            YapTextFieldTraits(keyboardKind: .twitter),
            YapTextFieldTraits(keyboardKind: .numbersAndPunctuation),
            YapTextFieldTraits(keyboardKind: .numberPad),
            YapTextFieldTraits(keyboardKind: .decimalPad),
            YapTextFieldTraits(keyboardKind: .phonePad),
            YapTextFieldTraits(isSecureTextEntry: true),
            YapTextFieldTraits(isCodeOrIdentifierField: true)
        ]
        for traits in fields {
            XCTAssertEqual(secondSpace(after: "Hello", traits: traits), .space, "\(traits.keyboardKind)")
        }
        XCTAssertEqual(
            secondSpace(after: "Hello", traits: YapTextFieldTraits(keyboardKind: .asciiCapable)),
            .period(deleteBefore: 1, insert: ". ")
        )
    }

    func testTheFullStopIsSuppressedInCodeLikeContexts() {
        XCTAssertEqual(secondSpace(after: "set user_name"), .space)
        XCTAssertEqual(secondSpace(after: "open https://yap.app"), .space)
        XCTAssertEqual(secondSpace(after: "run `git status"), .space)
    }

    // MARK: - Suggestion space-eating

    func testPunctuationTakesThePlaceOfASuggestionsSpace() {
        let marks: [Character] = [".", ",", "!", "?", ";", ":", ")", "]", "}", "%", "'", "’", "\"", "”"]
        XCTAssertEqual(Set(marks), YapSmartPunctuationEngine.spaceEatingCharacters)
        for mark in marks {
            var engine = YapSmartPunctuationEngine()
            let result = edit(mark, after: "Hello ", canEatAutoSpace: true, engine: &engine)
            XCTAssertTrue(result.ateAutoSpace, "\(mark)")
            XCTAssertEqual(result.deleteBefore, 1, "\(mark) deletes exactly the one space")
        }
    }

    func testAnEatenSpaceMakesTheQuoteAClosingOne() {
        var engine = YapSmartPunctuationEngine()
        XCTAssertEqual(edit("\"", after: "“Hello ", canEatAutoSpace: true, engine: &engine).insert, "”")
        XCTAssertEqual(edit("'", after: "James ", canEatAutoSpace: true, engine: &engine).insert, "’")
    }

    func testAManuallyTypedSpaceIsNeverEaten() {
        for mark in YapSmartPunctuationEngine.spaceEatingCharacters {
            var engine = YapSmartPunctuationEngine()
            let result = edit(mark, after: "Hello ", canEatAutoSpace: false, engine: &engine)
            XCTAssertFalse(result.ateAutoSpace, "\(mark)")
            XCTAssertEqual(result.deleteBefore, 0, "\(mark)")
        }
    }

    func testLettersDigitsAndOpeningMarksDoNotEatTheSpace() {
        for character in ["a", "Z", "5", "(", "[", "-", "@", "#", "&", "$"] as [Character] {
            var engine = YapSmartPunctuationEngine()
            let result = edit(character, after: "Hello ", canEatAutoSpace: true, engine: &engine)
            XCTAssertFalse(result.ateAutoSpace, "\(character)")
            XCTAssertEqual(result.deleteBefore, 0, "\(character)")
        }
    }

    func testNothingIsEatenWhenTheTextDoesNotEndWithASpace() {
        var engine = YapSmartPunctuationEngine()
        let result = edit(".", after: "Hello", canEatAutoSpace: true, engine: &engine)
        XCTAssertFalse(result.ateAutoSpace)
        XCTAssertEqual(result.deleteBefore, 0)
    }

    func testEatingASpaceBeforeAHyphenNeverTurnsIntoADash() {
        var engine = YapSmartPunctuationEngine()
        let result = edit("-", after: "well- ", canEatAutoSpace: true, engine: &engine)
        XCTAssertEqual(result.insert, "-")
        XCTAssertEqual(result.deleteBefore, 0)
    }
}
