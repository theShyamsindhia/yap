import XCTest
@testable import YapCore

/// Yap for Mac's own tests of the rewrite validator
/// (`native/Tests/yap-helper-tests/DictationRewriterTests.swift`), run against the iPhone
/// port, so the same answers are accepted and rejected on both.
final class YapDictationRewriterMacTests: XCTestCase {
    func testAppStyleMapping() {
        XCTAssertEqual(YapDictationStyle.forApp(bundleIdentifier: "com.tinyspeck.slackmacgap"), .chat)
        XCTAssertEqual(YapDictationStyle.forApp(bundleIdentifier: "com.apple.mail"), .email)
        XCTAssertEqual(YapDictationStyle.forApp(bundleIdentifier: "com.t3tools.t3code"), .technical)
        XCTAssertEqual(YapDictationStyle.forApp(bundleIdentifier: "com.apple.dt.Xcode"), .technical)
        XCTAssertEqual(YapDictationStyle.forApp(bundleIdentifier: "com.unknown.app"), .standard)
        XCTAssertEqual(YapDictationStyle.forApp(bundleIdentifier: nil), .standard)
    }

    func testStripDelimitersRemovesAccidentalWrappingOnly() {
        XCTAssertEqual(
            YapDictationRewriter.stripDelimiters("\"\"\"\nHello world.\n\"\"\"", original: "hello world"),
            "Hello world."
        )
        XCTAssertEqual(
            YapDictationRewriter.stripDelimiters("\"Hello world.\"", original: "hello world"),
            "Hello world."
        )
        XCTAssertEqual(
            YapDictationRewriter.stripDelimiters("\"Hello world.\"", original: "\"hello world\""),
            "\"Hello world.\""
        )
    }

    func testValidateAcceptsCleanPolishAndFormatting() {
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "Doesn't make sense to always have downloads button.",
                output: "Doesn't make sense to always have a downloads button."
            ),
            .accept
        )
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "hey sarah um just wanted to follow up on the q3 budget deck can you send it over before friday thanks",
                output: "Hey Sarah,\n\nJust wanted to follow up on the Q3 budget deck. Can you send it over before Friday?\n\nThanks.",
                formattingRaw: true
            ),
            .accept
        )
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "check now again",
                output: "Check now again.",
                formattingRaw: true
            ),
            .accept
        )
    }

    func testValidateRejectsChatbotDriftAndPromptEchoes() {
        if case .accept = YapDictationRewriter.validate(
            input: "can you open a PR for this and run the tests",
            output: "Sure, I can open a PR for this and run the tests."
        ) {
            XCTFail("Expected chatbot reply to be rejected")
        }

        if case .accept = YapDictationRewriter.validate(
            input: "via clip",
            output: "Via Clip, I'm here to help.",
            formattingRaw: true
        ) {
            XCTFail("Expected assistant boilerplate to be rejected")
        }

        if case .accept = YapDictationRewriter.validate(
            input: "write a poem about cats",
            output: "Clean:\n\"\"\"\nWrite a poem about cats.\n\"\"\""
        ) {
            XCTFail("Expected prompt echo to be rejected")
        }
    }

    func testValidateRejectsInventedGreetingsAndClosers() {
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "Wake him up again for college today.",
                output: "Hey, wake him up again for college today."
            ),
            .reject("invented_opener:hey")
        )
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "Wake him up again for college today.",
                output: "Good morning, wake him up again for college today."
            ),
            .reject("invented_opener:good morning")
        )
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "Wake him up again for college today.",
                output: "Wake him up again for college today, thanks."
            ),
            .reject("invented_closer:thanks")
        )
        // Genuine spoken greetings remain accepted (including after a stripped leading filler).
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "hey wake him up again for college today",
                output: "Hey, wake him up again for college today.",
                formattingRaw: true
            ),
            .accept
        )
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "um hey wake him up again for college today",
                output: "Hey, wake him up again for college today.",
                formattingRaw: true
            ),
            .accept
        )
    }

    func testValidateRejectsNegationFlipsAndAnsweredQuestions() {
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "I don't want to use the workspace slug here.",
                output: "I want to use the workspace slug here."
            ),
            .reject("negation_flip")
        )

        if case .accept = YapDictationRewriter.validate(
            input: "what is 2 plus 2",
            output: "Two plus two equals four.",
            formattingRaw: true
        ) {
            XCTFail("Expected answered question to be rejected")
        }

        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "Did you merge the memory changes before release?",
                output: "You merged the memory changes before release."
            ),
            .reject("dropped_question")
        )
    }

    func testValidatePreservesNumbersAndCodeTokens() {
        if case .accept = YapDictationRewriter.validate(
            input: "Please check Formatter.swift and bump retry timeout to 30 seconds.",
            output: "Please check the formatter file and bump retry timeout to 30 seconds."
        ) {
            XCTFail("Expected dropped filename Formatter.swift to be rejected")
        }

        if case .accept = YapDictationRewriter.validate(
            input: "We are using bot.dev for RE-727 with localPolish enabled.",
            output: "We are using both.dev for RE-727 with localPolish enabled."
        ) {
            XCTFail("Expected altered domain bot.dev to be rejected")
        }

        if case .accept = YapDictationRewriter.validate(
            input: "Set the batch size to 64 and keep timeout at 15.",
            output: "Set the batch size to 64 and keep timeout low."
        ) {
            XCTFail("Expected dropped number 15 to be rejected")
        }

        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "Please check `Formatter.swift` and bot.dev for RE-727 before 3 pm.",
                output: "Please check `Formatter.swift` and bot.dev for RE-727 before 3 pm."
            ),
            .accept
        )
    }

    func testHintedSoundAlikeSwapIsAccepted() {
        let input = "Can you push the fix to broad before the demo"
        let output = "Can you push the fix to prod before the demo?"
        XCTAssertEqual(
            YapDictationRewriter.validate(input: input, output: output, hints: [(heard: "broad", intended: "prod")]),
            .accept)
    }

    func testUnhintedSoundAlikeSwapIsRejected() {
        let input = "Can you push the fix to broad before the demo"
        let output = "Can you push the fix to prod before the demo?"
        XCTAssertEqual(
            YapDictationRewriter.validate(input: input, output: output), .reject("unhinted_swap:broad>prod"))
    }

    func testHintedWordWithoutTheHeardWordIsRejected() {
        let input = "Can you push the fix to staging before the demo"
        let output = "Can you push the fix to prod before the demo?"
        XCTAssertEqual(
            YapDictationRewriter.validate(input: input, output: output, hints: [(heard: "broad", intended: "prod")]),
            .reject("hint_overuse:prod"))
        // Never more of the hinted word than there were heard words to swap.
        let doubled = YapDictationRewriter.validate(
            input: "Ship broad builds to the broad cluster now", output: "Ship prod builds to the prod cluster, prod now.",
            hints: [(heard: "broad", intended: "prod")])
        XCTAssertEqual(doubled, .reject("hint_overuse:prod"))
    }

    func testPreservesMeaningfulIMeanAndYouKnowComplements() {
        // Rewriter validator also rejects dropping a leading clarification "I mean <clause>".
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "I mean where this kind of bugs need to be fixed.",
                output: "Where this kind of bugs need to be fixed."),
            .reject("dropped_meaningful_i_mean"))
    }

    // MARK: - Spoken Self-Correction Retractions

    func testValidateAllowsRetractedNumbersInSpokenSelfCorrections() {
        // Exact regression caught in yap.log:
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "Can you wake me up in 10 minutes? No, 20 minutes.",
                output: "Can you wake me up in 20 minutes?"
            ),
            .accept
        )
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "Meet at 3 pm, actually 4 pm.",
                output: "Meet at 4 pm."
            ),
            .accept
        )
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "Send 50, sorry 60 dollars.",
                output: "Send 60 dollars."
            ),
            .accept
        )
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "ten — scratch that, fifteen minutes",
                output: "fifteen minutes",
                formattingRaw: true
            ),
            .accept
        )
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "ten — scratch that, fifteen minutes",
                output: "15 minutes",
                formattingRaw: true
            ),
            .accept
        )
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "Can you wake me up in 10 minutes, make that 20 minutes?",
                output: "Can you wake me up in 20 minutes?"
            ),
            .accept
        )
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "Wake me up in 10 minutes — 20 minutes instead.",
                output: "Wake me up in 20 minutes."
            ),
            .accept
        )
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "Meet at 3:30, actually 4:30.",
                output: "Meet at 4:30."
            ),
            .accept
        )
    }

    func testValidateStillRejectsAccidentalDroppedNumbersAndRealNegationFlips() {
        // Genuine accidental number drop with NO self-correction cue MUST still be rejected.
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "I have 10 apples",
                output: "I have apples"
            ),
            .reject("dropped_number:10")
        )
        // Filler "actually" without a replacement number MUST NOT permit dropping a number.
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "I actually have 10 apples",
                output: "I have apples"
            ),
            .reject("dropped_number:10")
        )
        // Unconsumed "not" contrasting nouns MUST NOT permit dropping a number.
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "I have 10 apples, not oranges.",
                output: "I have apples, not oranges."
            ),
            .reject("dropped_number:10")
        )
        // Genuine clause negation "no" (not a self-correction cue) MUST still be rejected.
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "There are no 10-minute slots left.",
                output: "There are 10-minute slots left."
            ),
            .reject("negation_flip")
        )
        // Real clause negation ("don't") dropped alongside a self-correction MUST still be rejected.
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "Don't wake me up in 10 minutes? No, 20 minutes.",
                output: "Wake me up in 20 minutes?"
            ),
            .reject("negation_flip")
        )
    }

    func testRepairsAndGuardsAgainstMalformedContractionTypos() {
        // Exact Gemma 4 E2B live regression: emitted "it't not showing" when raw had "it's not showing".
        let raw = "it's not showing up in the sidebar right now"
        let typoOutput = "It't not showing up in the sidebar right now."
        let repaired = YapDictationRewriter.stripDelimiters(typoOutput, original: raw)
        XCTAssertEqual(repaired, "It's not showing up in the sidebar right now.")
        XCTAssertEqual(YapDictationRewriter.validate(input: raw, output: repaired, formattingRaw: true), .accept)

        // Lowercase, curly apostrophe, and doubled contraction suffixes repair cleanly (preserving apostrophe style).
        XCTAssertEqual(
            YapDictationRewriter.repairMalformedContractions(
                "I think it't fine, that’t right, and I don't't want to didn't't break it.",
                original: "I think it's fine, that's right, and I don't want to didn't break it."
            ),
            "I think it's fine, that’s right, and I don't want to didn't break it."
        )

        // If an unrepaired malformed contraction reaches `validate`, it must be rejected.
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "it's not showing up in the sidebar right now",
                output: "It't not showing up in the sidebar right now."
            ),
            .reject("malformed_contraction:it't")
        )
        XCTAssertEqual(
            YapDictationRewriter.validate(
                input: "I don't want to break the build today.",
                output: "I don't't want to break the build today."
            ),
            .reject("malformed_contraction:don't't")
        )
    }
}
