import XCTest
@testable import yap_helper

final class LylaMatcherTests: XCTestCase {
    private func rule(_ phrase: String = "open the calendar", _ id: String = "a",
                      semantic: Bool = true, threshold: Double = LylaMatcher.defaultThreshold,
                      requiresWake: Bool = false) -> LylaMatchRule {
        LylaMatchRule(id: id, phrase: phrase, semantic: semantic, threshold: threshold, requiresWake: requiresWake)
    }

    func testBareTriggerAndBuiltInReservation() {
        XCTAssertEqual(LylaMatcher.normalizedPhrase("  Open   THE calendar!  "), "open the calendar")
        for text in ["", " ", "PLEASE", "Hey Lyla open calendar", "hey Lila", "dictate",
                     "dictate hello", "please dictate hello", "read this", "what’s going on",
                     "what is going on?", "stop!", "cancel", "send message", "Confirm send",
                     "could you confirm send please", "open notes. close mail", "open notes and close mail",
                     "open notes then close mail", "don't open mail", "never open mail", "“open mail”",
                     "say open mail", "open mail\n", String(repeating: "a", count: 257)] {
            XCTAssertNil(LylaMatcher.normalizedPhrase(text), text)
        }
    }

    func testRequiresWholeWakeAndWholeCommand() {
        let rules = [rule(requiresWake: true)]
        for text in ["Hey, Lila. Open the Calendar.", "HEY LYLA: OPEN THE CALENDAR!", "hey Lyla open the calendar"] {
            XCTAssertEqual(LylaMatcher.match(text, rules: rules)?.score, 1, text)
        }
        for prefix in ["", "Lyla ", "I said Hey Lyla ", "Hey Lilac ", "Hey Lily ", "Hey Lyla",
                       "‘Hey Lyla ", "Hey Lyla Hey Lyla ", "Hey Lyla quote ", "Hey Lyla don't "] {
            XCTAssertNil(LylaMatcher.match(prefix + "open the calendar", rules: rules), prefix)
        }
        for suffix in [" now", ". Stop.", ", close mail", " then launch mail", " and open notes",
                       " if you can", " tomorrow", " please don't", "\nlaunch mail", ".!", "…"] {
            XCTAssertNil(LylaMatcher.match("Hey Lyla open the calendar" + suffix, rules: rules), suffix)
        }
    }

    func testBareByDefaultAndWakeIsPerRule() {
        let plain = LylaMatchRule(id: "a", phrase: "open Calendar", semantic: true, threshold: 0.90)
        let guarded = rule("launch Safari", "b", requiresWake: true)
        let rules = [plain, guarded]
        XCTAssertFalse(plain.requiresWake)
        XCTAssertEqual(LylaMatcher.match("Open calendar.", rules: rules)?.score, 1)
        XCTAssertEqual(LylaMatcher.match("please launch calendar", rules: rules)?.id, "a")
        XCTAssertEqual(LylaMatcher.match("Hey Lila, open Calendar", rules: rules)?.id, "a")
        XCTAssertEqual(LylaMatcher.match("Hey Lyla, open Safari", rules: rules)?.id, "b")
        for text in ["launch Safari", "open Safari", "Hey Lily open Calendar", "Lyla open Calendar",
                     "I said Hey Lila open Calendar", "Hey Lyla Hey Lyla open Calendar", "“Open Calendar”",
                     "open calendar. open Safari", "open calendar and stop", "don't open calendar",
                     "read this", "send message", "dictate open calendar", "cancel", "stop"] {
            XCTAssertNil(LylaMatcher.match(text, rules: rules), text)
        }
    }

    func testWakeRequiredCompetitorCannotRedirectBareRequest() {
        let guarded = rule("launch calendar", "b", requiresWake: true)
        for rules in [[rule(), guarded], [guarded, rule()]] {
            XCTAssertNil(LylaMatcher.match("launch calendar", rules: rules))
            XCTAssertNil(LylaMatcher.match("please launch calendar", rules: rules))
            XCTAssertEqual(LylaMatcher.match("open the calendar", rules: rules)?.id, "a")
            XCTAssertEqual(LylaMatcher.match("Hey Lila launch calendar", rules: rules)?.id, "b")
            XCTAssertNil(LylaMatcher.match("Hey Lyla pull up calendar", rules: rules))
        }
    }

    func testSemanticTiersAreInclusiveAndOptIn() {
        XCTAssertTrue(LylaMatcher.semanticAvailable)
        XCTAssertTrue(LylaMatcher.supportsSemantic("launch Safari"))
        XCTAssertFalse(LylaMatcher.supportsSemantic("purple banana"))
        XCTAssertFalse(LylaMatcher.supportsSemantic("read this"))
        let pairs = [
            ("open the calendar", "could you please open the calendar?", 0.98),
            ("open the calendar", "open calendar", 0.96),
            ("open the calendar", "launch the calendar", 0.94),
            ("open the calendar", "please launch calendar", 0.92),
            ("enable focus mode", "switch focus mode on", 0.90)
        ]
        for (phrase, spoken, score) in pairs {
            let text = "Hey Lila, " + spoken
            XCTAssertEqual(LylaMatcher.match(text, rules: [rule(phrase, threshold: score)])?.score, score)
            XCTAssertNil(LylaMatcher.match(text, rules: [rule(phrase, threshold: score.nextUp)]))
            XCTAssertNil(LylaMatcher.match(text, rules: [rule(phrase, semantic: false)]))
        }
    }

    func testOppositesArgumentsAndOrderAreNeverFuzzy() {
        for (phrase, spoken) in [
            ("enable focus mode", "turn focus mode off"), ("turn on the lights", "switch off the lights"),
            ("lower volume", "raise volume"), ("mute microphone", "unmute microphone"),
            ("launch calendar", "close calendar"), ("open the office", "launch office"),
            ("set a timer for five minutes", "set a timer for ten minutes"),
            ("open project 7", "launch project 8"), ("send Alice to Bob", "send Bob to Alice"),
            ("show Katie", "display Katy"), ("start meeting", "stop meeting"),
            ("open calendar", "can you open calendar and stop"), ("open calendar", "can you open calendar later")
        ] {
            XCTAssertNil(LylaMatcher.match("Hey Lyla " + spoken, rules: [rule(phrase, threshold: 0)]), spoken)
        }
    }

    func testCommonCommandsAndScopedProperName() {
        for (phrase, spoken) in [
            ("open my calendar", "pull up my calendar, please"),
            ("pull up calendar", "please, open the calendar"), ("open Safari", "launch Safari"),
            ("begin recording", "start recording"), ("take a screenshot", "capture a screen shot"),
            ("turn on do not disturb", "switch Do Not Disturb on"), ("disable do not disturb", "turn off Do Not Disturb")
        ] {
            XCTAssertTrue(LylaMatcher.supportsSemantic(phrase), phrase)
            XCTAssertEqual(LylaMatcher.match("Hey Lila, " + spoken, rules: [rule(phrase)])?.id, "a", spoken)
        }
        for phrase in ["do not disturb", "do not turn on do not disturb", "do not open calendar",
                       "open calendar close mail", "open notes cancel", "open calendar plus mail",
                       "turn off do not disturb then open mail", "disable do not disturb later"] {
            XCTAssertNil(LylaMatcher.normalizedPhrase(phrase), phrase)
        }
        XCTAssertFalse(LylaMatcher.supportsSemantic("take a message"))
        XCTAssertNil(LylaMatcher.match("Hey Lyla turn Do Not Disturb off", rules: [rule("enable do not disturb")]))
        XCTAssertNil(LylaMatcher.match("Hey Lyla open your calendar", rules: [rule("open my calendar")]))
    }

    func testExactWinsAndSemanticCollisionsAbstainInEitherOrder() {
        let exact = rule("launch calendar", "b", semantic: false)
        for rules in [[rule(), exact], [exact, rule()]] {
            XCTAssertEqual(LylaMatcher.match("Hey Lyla launch calendar", rules: rules)?.id, "b")
            XCTAssertNil(LylaMatcher.match("Hey Lyla launch the calendar", rules: rules))
        }
        let text = "Hey Lyla open the calendar"
        XCTAssertNil(LylaMatcher.match(text, rules: [rule(), rule("OPEN the calendar!", "b")]))
        XCTAssertNil(LylaMatcher.match(text, rules: [rule(), rule("open notes")]))
        XCTAssertNil(LylaMatcher.match(text, rules: Array(repeating: rule(), count: 257)))
        for threshold in [Double.nan, .infinity, -1, 1.01] {
            XCTAssertNil(LylaMatcher.match(text, rules: [rule(threshold: threshold)]))
        }
    }
}
