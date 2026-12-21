import XCTest
@testable import YapCore

/// The field traits, the keyboard-type and privacy matrix (spec section 5), and the
/// in-memory text bridge the sandbox and the other suites are built on.
final class YapTextBridgeAndPolicyTests: XCTestCase {
    // MARK: - Traits

    func testDefaultTraitsDescribeAnOrdinaryProseField() {
        let traits = YapTextFieldTraits()
        XCTAssertEqual(traits.keyboardKind, .default)
        XCTAssertNil(traits.autocapitalizationKind)
        XCTAssertEqual(traits.resolvedAutocapitalization, .sentences)
        XCTAssertTrue(traits.autocorrectionEnabled)
        XCTAssertTrue(traits.spellCheckingEnabled)
        XCTAssertFalse(traits.isSecureTextEntry)
        XCTAssertFalse(traits.isCodeOrIdentifierField)
    }

    func testReturnIsDisabledOnlyWhenTheFieldAsksAndIsEmpty() {
        let ordinary = YapTextFieldTraits()
        XCTAssertTrue(ordinary.isReturnEnabled(hasText: false))

        let automatic = YapTextFieldTraits(enablesReturnKeyAutomatically: true)
        XCTAssertFalse(automatic.isReturnEnabled(hasText: false))
        XCTAssertTrue(automatic.isReturnEnabled(hasText: true))
    }

    func testReturnStaysEnabledWhileTheShadowKnowsOfTextTheHostHasNotReported() {
        let automatic = YapTextFieldTraits(enablesReturnKeyAutomatically: true)
        XCTAssertTrue(automatic.isReturnEnabled(hostHasText: false, shadowHasText: true))
        XCTAssertTrue(automatic.isReturnEnabled(hostHasText: true, shadowHasText: false))
        XCTAssertFalse(automatic.isReturnEnabled(hostHasText: false, shadowHasText: false))
    }

    func testKeyboardKindMapsSystemRawValues() {
        let expected: [(Int, YapKeyboardKind)] = [
            (0, .default), (1, .asciiCapable), (2, .numbersAndPunctuation), (3, .url),
            (4, .numberPad), (5, .phonePad), (6, .namePhonePad), (7, .emailAddress),
            (8, .decimalPad), (9, .twitter), (10, .webSearch), (11, .asciiCapableNumberPad),
            (99, .default), (-1, .default)
        ]
        for (raw, kind) in expected {
            XCTAssertEqual(YapKeyboardKind(uiKeyboardTypeRawValue: raw), kind, "raw \(raw)")
        }
    }

    func testAutocapitalizationMapsSystemRawValuesAndTreatsNilAsSentences() {
        XCTAssertEqual(YapAutocapitalizationKind(uiAutocapitalizationTypeRawValue: 0), YapAutocapitalizationKind.none)
        XCTAssertEqual(YapAutocapitalizationKind(uiAutocapitalizationTypeRawValue: 1), .words)
        XCTAssertEqual(YapAutocapitalizationKind(uiAutocapitalizationTypeRawValue: 2), .sentences)
        XCTAssertEqual(YapAutocapitalizationKind(uiAutocapitalizationTypeRawValue: 3), .allCharacters)
        XCTAssertEqual(YapAutocapitalizationKind(uiAutocapitalizationTypeRawValue: nil), .sentences)
    }

    func testIdentifierContentTypesAreRecognised() {
        for value in ["username", "password", "new-password", "one-time-code", "cc-number", "cc-exp"] {
            XCTAssertTrue(YapTextFieldTraits.isIdentifierContentType(value), value)
        }
        for value in ["name", "email", "street-address", "", nil] as [String?] {
            XCTAssertFalse(YapTextFieldTraits.isIdentifierContentType(value))
        }
    }

    // MARK: - Privacy and keyboard-type matrix

    func testDefaultFieldAllowsEverything() {
        let policy = YapTextFieldTraits().policy
        XCTAssertFalse(policy.isRestricted)
        XCTAssertTrue(policy.allowsPredictions)
        XCTAssertTrue(policy.allowsAutocorrection)
        XCTAssertTrue(policy.allowsSpellcheckCorrection)
        XCTAssertTrue(policy.allowsSmartPunctuation)
        XCTAssertTrue(policy.allowsSmartQuotes)
        XCTAssertTrue(policy.allowsSmartDashes)
        XCTAssertTrue(policy.allowsDoubleSpacePeriod)
        XCTAssertTrue(policy.allowsAutoCap)
        XCTAssertTrue(policy.allowsAdaptiveLanguageScoring)
        XCTAssertTrue(policy.allowsNextWordPrediction)
        XCTAssertTrue(policy.allowsLearning)
        XCTAssertTrue(policy.allowsShadowBuffer)
        XCTAssertFalse(policy.usesConservativeCorrection)
    }

    func testURLAndEmailFieldsDisablePredictionCorrectionPunctuationAndCapitals() {
        for kind in [YapKeyboardKind.url, .emailAddress] {
            let policy = YapTextFieldTraits(keyboardKind: kind).policy
            XCTAssertFalse(policy.allowsPredictions, kind.rawValue)
            XCTAssertFalse(policy.allowsAutocorrection, kind.rawValue)
            XCTAssertFalse(policy.allowsSmartPunctuation, kind.rawValue)
            XCTAssertFalse(policy.allowsSmartQuotes, kind.rawValue)
            XCTAssertFalse(policy.allowsSmartDashes, kind.rawValue)
            XCTAssertFalse(policy.allowsDoubleSpacePeriod, kind.rawValue)
            XCTAssertFalse(policy.allowsAutoCap, kind.rawValue)
            XCTAssertFalse(policy.allowsAdaptiveLanguageScoring, kind.rawValue)
            XCTAssertFalse(policy.allowsNextWordPrediction, kind.rawValue)
            // Not a secret: the shadow buffer still guards against a lagging host.
            XCTAssertFalse(policy.isRestricted, kind.rawValue)
            XCTAssertTrue(policy.allowsShadowBuffer, kind.rawValue)
        }
    }

    func testWebSearchKeepsCorrectionButNotTheDoubleSpacePeriod() {
        let policy = YapTextFieldTraits(keyboardKind: .webSearch).policy
        XCTAssertTrue(policy.allowsAutocorrection)
        XCTAssertTrue(policy.allowsPredictions)
        XCTAssertTrue(policy.allowsAutoCap)
        XCTAssertFalse(policy.allowsDoubleSpacePeriod)
    }

    func testTwitterIsConservativeAndHasNoDoubleSpacePeriod() {
        let policy = YapTextFieldTraits(keyboardKind: .twitter).policy
        XCTAssertTrue(policy.usesConservativeCorrection)
        XCTAssertTrue(policy.allowsAutocorrection)
        XCTAssertFalse(policy.allowsDoubleSpacePeriod)
    }

    func testNumbersAndPunctuationHasNoAutoCap() {
        let policy = YapTextFieldTraits(keyboardKind: .numbersAndPunctuation).policy
        XCTAssertFalse(policy.allowsAutoCap)
        XCTAssertFalse(policy.allowsDoubleSpacePeriod)
        XCTAssertFalse(policy.allowsAdaptiveLanguageScoring)
    }

    func testKeypadsAndPhonePadsAreRestricted() {
        for kind in [YapKeyboardKind.numberPad, .asciiCapableNumberPad, .decimalPad, .phonePad, .namePhonePad] {
            assertEverythingIsOff(YapTextFieldTraits(keyboardKind: kind).policy, kind.rawValue)
        }
    }

    func testSecureAndIdentifierFieldsAreRestricted() {
        assertEverythingIsOff(YapTextFieldTraits(isSecureTextEntry: true).policy, "secure")
        assertEverythingIsOff(YapTextFieldTraits(isCodeOrIdentifierField: true).policy, "identifier")
    }

    func testAutocorrectionOffDisablesReplacementButNotPredictions() {
        let policy = YapTextFieldTraits(autocorrectionEnabled: false).policy
        XCTAssertFalse(policy.allowsAutocorrection)
        XCTAssertFalse(policy.allowsSpellcheckCorrection)
        XCTAssertFalse(policy.allowsAdaptiveLanguageScoring)
        XCTAssertTrue(policy.allowsPredictions)
        XCTAssertTrue(policy.allowsAutoCap)
    }

    func testSpellCheckingOffDisablesOnlySpellcheckDrivenCorrection() {
        let policy = YapTextFieldTraits(spellCheckingEnabled: false).policy
        XCTAssertTrue(policy.allowsAutocorrection)
        XCTAssertFalse(policy.allowsSpellcheckCorrection)
    }

    func testStrictASCIIKeepsCorrectionButNoTypographicPunctuation() {
        let policy = YapTextFieldTraits(keyboardKind: .asciiCapable).policy
        XCTAssertTrue(policy.allowsAutocorrection)
        XCTAssertTrue(policy.allowsDoubleSpacePeriod)
        XCTAssertFalse(policy.allowsSmartPunctuation)
        XCTAssertFalse(policy.allowsSmartQuotes)
        XCTAssertFalse(policy.allowsSmartDashes)
        XCTAssertFalse(policy.allowsAdaptiveLanguageScoring)
    }

    func testSmartQuoteAndDashTraitsAreHonouredSeparately() {
        let noQuotes = YapTextFieldTraits(smartQuotesEnabled: false).policy
        XCTAssertFalse(noQuotes.allowsSmartQuotes)
        XCTAssertTrue(noQuotes.allowsSmartDashes)

        let noDashes = YapTextFieldTraits(smartDashesEnabled: false).policy
        XCTAssertTrue(noDashes.allowsSmartQuotes)
        XCTAssertFalse(noDashes.allowsSmartDashes)
    }

    private func assertEverythingIsOff(
        _ policy: YapKeyboardPrivacyPolicy,
        _ label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(policy.isRestricted, label, file: file, line: line)
        XCTAssertFalse(policy.allowsPredictions, label, file: file, line: line)
        XCTAssertFalse(policy.allowsAutocorrection, label, file: file, line: line)
        XCTAssertFalse(policy.allowsSpellcheckCorrection, label, file: file, line: line)
        XCTAssertFalse(policy.allowsSmartPunctuation, label, file: file, line: line)
        XCTAssertFalse(policy.allowsDoubleSpacePeriod, label, file: file, line: line)
        XCTAssertFalse(policy.allowsAutoCap, label, file: file, line: line)
        XCTAssertFalse(policy.allowsAdaptiveLanguageScoring, label, file: file, line: line)
        XCTAssertFalse(policy.allowsNextWordPrediction, label, file: file, line: line)
        XCTAssertFalse(policy.allowsLearning, label, file: file, line: line)
        XCTAssertFalse(policy.allowsShadowBuffer, label, file: file, line: line)
    }

    // MARK: - In-memory bridge

    func testInsertAndDeleteAtTheCursor() {
        let bridge = YapInMemoryTextBridge()
        XCTAssertFalse(bridge.hasText)
        bridge.insertText("Hello")
        bridge.insertText(" world")
        XCTAssertEqual(bridge.text, "Hello world")
        XCTAssertEqual(bridge.documentContextBeforeInput, "Hello world")
        XCTAssertEqual(bridge.documentContextAfterInput, "")
        bridge.deleteBackward()
        XCTAssertEqual(bridge.text, "Hello worl")
        XCTAssertTrue(bridge.hasText)
        XCTAssertEqual(bridge.insertCallCount, 2)
        XCTAssertEqual(bridge.deleteCallCount, 1)
    }

    func testInsertInTheMiddleKeepsTheTextAfterTheCursor() {
        let bridge = YapInMemoryTextBridge(text: "Hello world", cursorGraphemeOffset: 5)
        bridge.insertText(",")
        XCTAssertEqual(bridge.text, "Hello, world")
        XCTAssertEqual(bridge.documentContextBeforeInput, "Hello,")
        XCTAssertEqual(bridge.documentContextAfterInput, " world")
    }

    func testDeleteBackwardRemovesOneWholeGraphemeCluster() {
        let bridge = YapInMemoryTextBridge(text: "ok 👨‍👩‍👧")
        bridge.deleteBackward()
        XCTAssertEqual(bridge.text, "ok ")
        let flag = YapInMemoryTextBridge(text: "🇮🇳")
        flag.deleteBackward()
        XCTAssertEqual(flag.text, "")
        flag.deleteBackward()
        XCTAssertEqual(flag.text, "")
    }

    func testAdjustTextPositionMovesByUTF16Units() {
        let bridge = YapInMemoryTextBridge(text: "a👍b")
        XCTAssertEqual(bridge.cursorUTF16Offset, 4)
        bridge.adjustTextPosition(byCharacterOffset: -1)
        XCTAssertEqual(bridge.textBeforeCursor, "a👍")
        bridge.adjustTextPosition(byCharacterOffset: -2)
        XCTAssertEqual(bridge.textBeforeCursor, "a")
        XCTAssertEqual(bridge.textAfterCursor, "👍b")
        bridge.adjustTextPosition(byCharacterOffset: 3)
        XCTAssertEqual(bridge.textBeforeCursor, "a👍b")
    }

    func testAdjustTextPositionClampsAndNeverSplitsAGrapheme() {
        let bridge = YapInMemoryTextBridge(text: "a👍b")
        bridge.adjustTextPosition(byCharacterOffset: -2)
        // Two units back from the end lands inside the emoji: it is not cut in half.
        XCTAssertEqual(bridge.textBeforeCursor, "a")
        bridge.adjustTextPosition(byCharacterOffset: -50)
        XCTAssertEqual(bridge.cursorUTF16Offset, 0)
        bridge.adjustTextPosition(byCharacterOffset: 50)
        XCTAssertEqual(bridge.cursorUTF16Offset, 4)
        XCTAssertEqual(bridge.text, "a👍b")
        XCTAssertEqual(bridge.adjustCallCount, 3)
    }

    func testSelectionIsReplacedByAnInsertAndRemovedByADelete() {
        let bridge = YapInMemoryTextBridge(text: "Hello world", cursorGraphemeOffset: 6)
        bridge.selectForward(graphemes: 5)
        XCTAssertEqual(bridge.selectedText, "world")
        bridge.insertText("there")
        XCTAssertEqual(bridge.text, "Hello there")
        XCTAssertNil(bridge.selectedText)

        bridge.moveCursor(toGraphemeOffset: 0)
        bridge.selectForward(graphemes: 6)
        bridge.deleteBackward()
        XCTAssertEqual(bridge.text, "there")
        XCTAssertEqual(bridge.cursorGraphemeOffset, 0)
    }

    func testEmptyContextCanBeReportedAsNil() {
        let bridge = YapInMemoryTextBridge()
        XCTAssertEqual(bridge.documentContextBeforeInput, "")
        bridge.reportsNilForEmptyContext = true
        XCTAssertNil(bridge.documentContextBeforeInput)
        XCTAssertNil(bridge.documentContextAfterInput)
        bridge.insertText("a")
        XCTAssertEqual(bridge.documentContextBeforeInput, "a")
    }

    func testContextWindowTruncatesWhatIsReported() {
        let bridge = YapInMemoryTextBridge(text: "Hello world", cursorGraphemeOffset: 5)
        bridge.contextWindow = 3
        XCTAssertEqual(bridge.documentContextBeforeInput, "llo")
        XCTAssertEqual(bridge.documentContextAfterInput, " wo")
        XCTAssertEqual(bridge.text, "Hello world")
    }

    func testMaximumLengthDropsInsertsLikeAFullField() {
        let bridge = YapInMemoryTextBridge(text: "abc")
        bridge.maximumLength = 4
        bridge.insertText("d")
        bridge.insertText("e")
        XCTAssertEqual(bridge.text, "abcd")
    }

    func testSetTextAndDocumentIdentifier() {
        let bridge = YapInMemoryTextBridge(text: "one", documentIdentifier: "doc-a")
        XCTAssertEqual(bridge.documentIdentifier, "doc-a")
        bridge.setText("two words", cursorGraphemeOffset: 3)
        XCTAssertEqual(bridge.textBeforeCursor, "two")
        XCTAssertEqual(bridge.textAfterCursor, " words")
        bridge.setText("x", cursorGraphemeOffset: 40)
        XCTAssertEqual(bridge.cursorGraphemeOffset, 1)
    }
}
