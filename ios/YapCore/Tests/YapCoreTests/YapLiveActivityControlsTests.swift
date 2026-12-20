import XCTest
@testable import YapCore

/// The two things an Ambient or Meeting Live Activity does without opening Yap: showing
/// Quick Catch-Up in place of its latest line, and turning Ambient into a meeting recording.
final class YapLiveActivityControlsTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func turn(
        _ speaker: String,
        _ text: String,
        minutesAgo: Double,
        tags: [YapSoundTag] = [],
        source: YapTurnSource = .ambient
    ) -> YapTranscriptTurn {
        YapTranscriptTurn(
            speaker: speaker,
            text: text,
            timestamp: now.addingTimeInterval(-minutesAgo * 60),
            source: source,
            soundTags: tags
        )
    }

    // MARK: - Catch-Up Bullets

    func testCatchUpKeepsShortBulletsAsTheyAre() {
        let catchUp = YapLiveActivityCatchUp(
            bullets: ["Maya: Ship Friday", "Open Q (Alex): Who owns the release notes?"],
            window: .tenMinutes,
            privacyLockEnabled: false
        )
        XCTAssertEqual(catchUp.windowMinutes, 10)
        XCTAssertEqual(catchUp.bullets, ["Maya: Ship Friday", "Open Q (Alex): Who owns the release notes?"])
        XCTAssertFalse(catchUp.isRedacted)
        XCTAssertNil(catchUp.notice)
    }

    func testCatchUpShowsAtMostThreeBulletsAndKeepsTheNewest() {
        let catchUp = YapLiveActivityCatchUp(
            bullets: ["first", "second", "third", "fourth", "fifth"],
            window: .fiveMinutes,
            privacyLockEnabled: false
        )
        XCTAssertEqual(YapLiveActivityCatchUp.maximumBullets, 3)
        XCTAssertEqual(catchUp.bullets, ["third", "fourth", "fifth"])
    }

    func testCatchUpCutsALongBulletAtAWordBoundary() {
        let words = (1...40).map { "word\($0)" }
        let long = "Decision (Maya): " + words.joined(separator: " ")
        XCTAssertGreaterThan(long.count, 200)

        let catchUp = YapLiveActivityCatchUp(bullets: [long], window: .tenMinutes, privacyLockEnabled: false)
        let shown = try! XCTUnwrap(catchUp.bullets.first)

        XCTAssertEqual(YapLiveActivityCatchUp.maximumBulletLength, 95)
        XCTAssertLessThanOrEqual(shown.count, 95)
        // Nearly all of the room is used: the cut is at the last word that fits.
        XCTAssertGreaterThan(shown.count, 95 - 10)
        XCTAssertTrue(shown.hasPrefix("Decision (Maya): word1 word2"), shown)
        XCTAssertTrue(shown.hasSuffix("…"), shown)
        for piece in shown.dropLast().split(separator: " ").dropFirst(2) {
            XCTAssertTrue(words.contains(String(piece)), String(piece))
        }
    }

    func testCatchUpBulletOfExactlyTheLimitIsNotCut() {
        let exact = String(repeating: "a", count: 95)
        let over = String(repeating: "a", count: 96)
        let catchUp = YapLiveActivityCatchUp(bullets: [exact, over], window: .tenMinutes, privacyLockEnabled: false)
        XCTAssertEqual(catchUp.bullets[0], exact)
        // One unbroken word: cut inside it, still with the ellipsis and still within the limit.
        XCTAssertEqual(catchUp.bullets[1].count, 95)
        XCTAssertTrue(catchUp.bullets[1].hasSuffix("…"))
    }

    func testCatchUpBulletsAreSingleLinesAndBlankOnesAreDropped() {
        let catchUp = YapLiveActivityCatchUp(
            bullets: ["  Maya:  ship\n\tit   Friday ", "", "   \n ", "Alex: ok then"],
            window: .tenMinutes,
            privacyLockEnabled: false
        )
        XCTAssertEqual(catchUp.bullets, ["Maya: ship it Friday", "Alex: ok then"])
    }

    func testCatchUpWithNothingHeardSaysSoForItsWindow() {
        for window in YapCatchUpWindow.allCases {
            let catchUp = YapLiveActivityCatchUp(bullets: [], window: window, privacyLockEnabled: false)
            XCTAssertEqual(catchUp.bullets, ["Nothing heard in the last \(window.minutes)m"])
            XCTAssertEqual(catchUp.notice, "Nothing heard in the last \(window.minutes)m")
            XCTAssertFalse(catchUp.isRedacted)
        }
        // Only blank bullets is the same as none.
        let blank = YapLiveActivityCatchUp(bullets: ["  ", "\n"], window: .fifteenMinutes, privacyLockEnabled: false)
        XCTAssertEqual(blank.bullets, ["Nothing heard in the last 15m"])
    }

    func testCatchUpStaysFarBelowTheActivityPayloadLimit() throws {
        // The worst case: three bullets of emoji, four bytes a character.
        let heavy = String(repeating: "🎙️ ", count: 200)
        let catchUp = YapLiveActivityCatchUp(
            bullets: [heavy, heavy, heavy, heavy],
            window: .fifteenMinutes,
            privacyLockEnabled: false
        )
        XCTAssertEqual(catchUp.bullets.count, 3)
        for bullet in catchUp.bullets {
            XCTAssertLessThanOrEqual(bullet.count, 95)
            XCTAssertLessThanOrEqual(bullet.utf8.count, 4 * 95)
        }
        let encoded = try JSONEncoder().encode(catchUp.bullets)
        // ActivityKit allows 4 KB for the whole state; the latest line takes at most 140
        // characters more and the rest is a few numbers.
        XCTAssertLessThan(encoded.count, 1_300)

        // A character made of very many code points cannot get past the byte limit either.
        let stacked = "a" + String(repeating: "\u{0301}", count: 2_000)
        let odd = YapLiveActivityCatchUp(bullets: [stacked + " " + stacked], window: .tenMinutes, privacyLockEnabled: false)
        for bullet in odd.bullets {
            XCTAssertLessThanOrEqual(bullet.utf8.count, 4 * 95)
        }
    }

    // MARK: - Catch-Up and Privacy Lock

    func testCatchUpUnderPrivacyLockCarriesNoBullets() {
        let secrets = ["Maya: the launch code is 4 8 15 16 23 42", "Alex: wire the money to account 99-1182"]
        let catchUp = YapLiveActivityCatchUp(bullets: secrets, window: .tenMinutes, privacyLockEnabled: true)

        XCTAssertTrue(catchUp.isRedacted)
        XCTAssertEqual(catchUp.bullets, ["Privacy Lock enabled"])
        XCTAssertEqual(catchUp.notice, "Privacy Lock enabled")
        XCTAssertEqual(catchUp.windowMinutes, 10)
        let everything = catchUp.bullets.joined(separator: " ")
        for word in ["launch", "code", "Maya", "Alex", "money", "account", "99"] {
            XCTAssertFalse(everything.contains(word), word)
        }
        // Nothing heard is not said either: that would tell whether anyone spoke.
        let quiet = YapLiveActivityCatchUp(bullets: [], window: .tenMinutes, privacyLockEnabled: true)
        XCTAssertEqual(quiet, catchUp)
    }

    func testCatchUpFromALockedSummaryIsRedactedWhateverTheFlagSays() {
        let engine = YapQuickRecapEngine()
        let turns = [turn("Maya", "The launch code is 4 8 15 16 23 42 and nobody else knows it", minutesAgo: 2)]
        let locked = engine.summarizeExtractive(turns: turns, window: .tenMinutes, now: now, privacyLockEnabled: true)
        XCTAssertTrue(locked.isPrivacyLocked)
        XCTAssertEqual(locked.bullets, [])
        XCTAssertEqual(locked, engine.summarize(turns: turns, window: .tenMinutes, now: now, privacyLockEnabled: true))

        let catchUp = YapLiveActivityCatchUp(locked, privacyLockEnabled: false)
        XCTAssertTrue(catchUp.isRedacted)
        XCTAssertEqual(catchUp.bullets, ["Privacy Lock enabled"])
    }

    func testCatchUpIsRedactedWhenPrivacyLockComesOnWhileItIsShowing() {
        let open = YapLiveActivityCatchUp(
            bullets: ["Maya: the launch code is 4 8 15 16 23 42"],
            window: .fiveMinutes,
            privacyLockEnabled: false
        )
        XCTAssertEqual(open.redacted(if: false), open)

        let locked = open.redacted(if: true)
        XCTAssertTrue(locked.isRedacted)
        XCTAssertEqual(locked.bullets, ["Privacy Lock enabled"])
        XCTAssertEqual(locked.windowMinutes, 5)
        XCTAssertFalse(locked.bullets.joined().contains("launch"))
        // Already locked: unchanged.
        XCTAssertEqual(locked.redacted(if: true), locked)
    }

    // MARK: - Catch-Up from a Real Summary

    func testCatchUpFromQuickRecapFitsTheActivity() {
        let engine = YapQuickRecapEngine()
        let filler = "and then we went through every single item on the list one more time to be completely sure"
        let turns = [
            turn("Maya", "We decided to keep all transcription strictly on-device, \(filler)", minutesAgo: 8, tags: [.decision]),
            turn("Alex", "The keyboard tray pulls the latest summary from shared storage, \(filler)", minutesAgo: 6, tags: [.focus]),
            turn("You", "Let's follow up on the release notes tomorrow, \(filler)", minutesAgo: 4, tags: [.actionItem]),
            turn("Maya", "Who is going to confirm the budget with finance before Friday, \(filler)?", minutesAgo: 2, tags: [.question]),
            turn("Alex", "I will review the launch deadline and update everyone, \(filler)", minutesAgo: 1, tags: [.actionItem])
        ]
        let summary = engine.summarizeExtractive(turns: turns, window: .tenMinutes, now: now)
        XCTAssertEqual(summary.bullets.count, 4)
        // The activity quotes what was said. The same turns give the same bullets every time.
        XCTAssertEqual(summary.bullets, engine.summarizeExtractive(turns: turns, window: .tenMinutes, now: now).bullets)
        XCTAssertEqual(summary.bullets, YapQuickRecapEngine().summarize(turns: turns, window: .tenMinutes, now: now).bullets)
        XCTAssertTrue(summary.bullets[0].hasPrefix("Decision (Maya): We decided"), summary.bullets[0])

        let catchUp = YapLiveActivityCatchUp(summary, privacyLockEnabled: false)
        XCTAssertEqual(catchUp.windowMinutes, 10)
        XCTAssertEqual(catchUp.bullets.count, 3)
        XCTAssertNil(catchUp.notice)
        for bullet in catchUp.bullets {
            XCTAssertLessThanOrEqual(bullet.count, 95)
            XCTAssertTrue(bullet.hasSuffix("…"), bullet)
            XCTAssertFalse(bullet.contains("\n"))
        }
        // The newest three of the summary's four, in the order they were said.
        XCTAssertEqual(
            catchUp.bullets,
            summary.bullets.suffix(3).map { YapLiveActivityCatchUp.compact($0)! }
        )
    }

    func testCatchUpOnlyCoversItsWindow() {
        let engine = YapQuickRecapEngine()
        let turns = [turn("Maya", "We agreed to ship the keyboard build on Friday", minutesAgo: 12)]

        let five = YapLiveActivityCatchUp(
            engine.summarizeExtractive(turns: turns, window: .fiveMinutes, now: now),
            privacyLockEnabled: false
        )
        XCTAssertEqual(five.bullets, ["Nothing heard in the last 5m"])
        XCTAssertEqual(five.notice, "Nothing heard in the last 5m")

        let fifteen = YapLiveActivityCatchUp(
            engine.summarizeExtractive(turns: turns, window: .fifteenMinutes, now: now),
            privacyLockEnabled: false
        )
        XCTAssertEqual(fifteen.bullets, ["Maya: We agreed to ship the keyboard build on Friday"])
        XCTAssertNil(fifteen.notice)
    }

    // MARK: - Live / Catch-Up

    func testCatchUpButtonSwitchesBetweenLiveAndCatchUp() {
        var presentation = YapLiveActivityPresentation()
        XCTAssertNil(presentation.mode)
        XCTAssertFalse(presentation.showsCatchUp)

        presentation.sessionChanged(to: .ambient)
        XCTAssertFalse(presentation.showsCatchUp)
        XCTAssertTrue(presentation.setCatchUp(true))
        XCTAssertTrue(presentation.showsCatchUp)
        // A second tap that was already on its way asks for the same thing.
        XCTAssertTrue(presentation.setCatchUp(true))
        XCTAssertTrue(presentation.showsCatchUp)

        XCTAssertFalse(presentation.setCatchUp(false))
        XCTAssertFalse(presentation.showsCatchUp)
        XCTAssertFalse(presentation.setCatchUp(false))
    }

    func testCatchUpSurvivesUpdatesToTheSameSession() {
        var presentation = YapLiveActivityPresentation()
        presentation.sessionChanged(to: .meeting)
        presentation.setCatchUp(true)
        // New turns, a bookmark, a pause: the same session is still showing.
        presentation.sessionChanged(to: .meeting)
        presentation.sessionChanged(to: .meeting)
        XCTAssertTrue(presentation.showsCatchUp)
    }

    func testOnlySessionsThatCollectTurnsShowCatchUp() {
        for mode in YapLiveSessionMode.allCases {
            var presentation = YapLiveActivityPresentation()
            presentation.sessionChanged(to: mode)
            XCTAssertEqual(presentation.setCatchUp(true), mode == .ambient || mode == .meeting, "\(mode)")
        }
        var none = YapLiveActivityPresentation()
        XCTAssertFalse(none.setCatchUp(true))
    }

    func testCatchUpEndsWithItsSession() {
        var presentation = YapLiveActivityPresentation()
        presentation.sessionChanged(to: .ambient)
        presentation.setCatchUp(true)

        // An Action Button dictation takes the activity over, then hands it back.
        presentation.sessionChanged(to: .dictating)
        XCTAssertFalse(presentation.showsCatchUp)
        presentation.sessionChanged(to: .ambient)
        XCTAssertFalse(presentation.showsCatchUp)

        presentation.setCatchUp(true)
        presentation.sessionChanged(to: nil)
        XCTAssertFalse(presentation.showsCatchUp)
        XCTAssertNil(presentation.mode)
    }

    // MARK: - Ambient → Meeting

    func testAmbientOffersMeetingAndNothingElseDoes() {
        XCTAssertTrue(YapLiveSessionMode.ambient.offersMeetingStart)
        for mode in YapLiveSessionMode.allCases where mode != .ambient {
            XCTAssertFalse(mode.offersMeetingStart, "\(mode)")
        }
    }

    func testStartingAMeetingFromAmbientPromotesTheActivity() {
        // Ambient Listening is running and Catch-Up is showing.
        var isMeetingActive = false
        let isAmbientListening = true
        var presentation = YapLiveActivityPresentation()

        var mode = YapLiveActivityFormat.activeMode(
            isMeetingActive: isMeetingActive,
            isAmbientListening: isAmbientListening,
            isVoiceBridgeOn: false
        )
        XCTAssertEqual(mode, .ambient)
        presentation.sessionChanged(to: mode)
        presentation.setCatchUp(true)
        XCTAssertEqual(
            YapLiveActivityAction.buttons(for: .ambient, showingCatchUp: true),
            [.liveLine, .startMeeting, .markMoment, .stopSession]
        )

        // "Meeting" is pressed: a meeting starts and Ambient carries on underneath.
        XCTAssertTrue(mode?.offersMeetingStart == true)
        isMeetingActive = true
        mode = YapLiveActivityFormat.activeMode(
            isMeetingActive: isMeetingActive,
            isAmbientListening: isAmbientListening,
            isVoiceBridgeOn: false
        )
        XCTAssertEqual(mode, .meeting)
        presentation.sessionChanged(to: mode)

        // The activity is the meeting's now, on its first line, with no Meeting button.
        XCTAssertEqual(presentation.mode, .meeting)
        XCTAssertFalse(presentation.showsCatchUp)
        XCTAssertEqual(YapLiveSessionMode.meeting.displayName, "Meeting")
        XCTAssertFalse(YapLiveSessionMode.meeting.offersMeetingStart)
        XCTAssertTrue(YapLiveSessionMode.meeting.capturesTurns)
        XCTAssertEqual(
            YapLiveActivityAction.buttons(for: .meeting, showingCatchUp: presentation.showsCatchUp),
            [.pauseSession, .catchUp, .markMoment, .stopSession]
        )
        let line = YapLiveActivityLine(YapLiveSessionSnapshot(mode: .meeting, startedAt: now))
        XCTAssertEqual(line.displayText(mode: .meeting), "Recording this meeting")
        XCTAssertEqual(YapLiveActivityFormat.countLabel(0, mode: .meeting), "No turns")

        // Stopping the meeting leaves Ambient Listening, which never stopped.
        isMeetingActive = false
        mode = YapLiveActivityFormat.activeMode(
            isMeetingActive: isMeetingActive,
            isAmbientListening: isAmbientListening,
            isVoiceBridgeOn: false
        )
        XCTAssertEqual(mode, .ambient)
        presentation.sessionChanged(to: mode)
        XCTAssertFalse(presentation.showsCatchUp)
        XCTAssertTrue(YapLiveActivityAction.buttons(for: .ambient).contains(.startMeeting))
    }

    func testAMeetingLineIsRedactedUnderPrivacyLockAfterPromotion() {
        let snapshot = YapLiveSessionSnapshot(
            mode: .meeting,
            startedAt: now,
            turnCount: 1,
            latestSpeaker: "Maya",
            latestText: "the launch code is 4 8 15 16 23 42",
            privacyLockEnabled: true
        )
        let line = YapLiveActivityLine(snapshot)
        XCTAssertTrue(line.isRedacted)
        XCTAssertEqual(line.displayText(mode: .meeting), "Privacy Lock enabled")
    }

    // MARK: - Buttons

    func testButtonsForEachSession() {
        XCTAssertEqual(
            YapLiveActivityAction.buttons(for: .ambient),
            [.catchUp, .startMeeting, .markMoment, .stopSession]
        )
        XCTAssertEqual(
            YapLiveActivityAction.buttons(for: .ambient).map(\.buttonTitle),
            ["Catch-Up", "Meeting", "Mark", "Stop"]
        )
        // A meeting has Pause where Ambient has Meeting (Build 7).
        XCTAssertEqual(
            YapLiveActivityAction.buttons(for: .meeting),
            [.pauseSession, .catchUp, .markMoment, .stopSession]
        )
        XCTAssertEqual(
            YapLiveActivityAction.buttons(for: .meeting, showingCatchUp: true).map(\.buttonTitle),
            ["Pause", "Live", "Mark", "Stop"]
        )
        // The voice bridge has nothing to switch to: its Catch-Up stays a link into Yap.
        XCTAssertEqual(YapLiveActivityAction.buttons(for: .voiceBridge, showingCatchUp: true), [.stopSession])
        XCTAssertEqual(
            YapLiveActivityAction.buttons(for: .dictating),
            [.pauseDictation, .finishDictation, .cancelDictation]
        )
        XCTAssertEqual(YapLiveActivityAction.buttons(for: .completed), [])
    }

    func testButtonLabels() {
        XCTAssertEqual(YapLiveActivityAction.startMeeting.buttonTitle, "Meeting")
        XCTAssertEqual(YapLiveActivityAction.startMeeting.symbolName, "record.circle")
        XCTAssertEqual(YapLiveActivityAction.catchUp.symbolName, "sparkles")
        XCTAssertEqual(YapLiveActivityAction.liveLine.buttonTitle, "Live")
        for action in YapLiveActivityAction.allCases {
            // One short word each: four of them share a row.
            XCTAssertLessThanOrEqual(action.buttonTitle.count, 8, action.buttonTitle)
            XCTAssertFalse(action.buttonTitle.contains(" "), action.buttonTitle)
            XCTAssertFalse(action.symbolName.isEmpty)
            XCTAssertFalse(action.accessibilityLabel.isEmpty)
        }
        XCTAssertEqual(YapLiveActivityAction.startMeeting.url.absoluteString, "yap://start-meeting")
        XCTAssertEqual(YapLiveActivityAction(url: URL(string: "yap://start-meeting")!), .startMeeting)
    }

    func testTwoOrThreeButtonsShareTheRowEqually() {
        // Done / Cancel, and Catch-Up / Mark / Stop: every label fits a share with room to spare.
        XCTAssertEqual(YapLiveActivityAction.buttonWidths(labelWidths: [50, 62], available: 340), [170, 170])
        XCTAssertEqual(
            YapLiveActivityAction.buttonWidths(labelWidths: [76, 48, 46], available: 330),
            [110, 110, 110]
        )
    }

    func testFourButtonsFitWithoutTruncatingAnyLabel() {
        // Catch-Up, Meeting, Mark, Stop as measured at the footnote size, in the narrower
        // of the two places they are shown (the expanded Dynamic Island).
        let labels: [Double] = [76, 70, 48, 46]
        let available: Double = 312
        let widths = YapLiveActivityAction.buttonWidths(labelWidths: labels, available: available)

        XCTAssertEqual(widths.count, 4)
        XCTAssertEqual(widths.reduce(0, +), available, accuracy: 0.001)
        // A quarter each (78) would leave "Catch-Up" two points: shared by label instead.
        XCTAssertNotEqual(widths[0], widths[3])
        for (width, label) in zip(widths, labels) {
            // Every label keeps the same room around it, and all of it fits.
            XCTAssertEqual(width - label, (available - labels.reduce(0, +)) / 4, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(width - label, 16)
        }
    }

    func testButtonsShrinkTogetherWhenTheRowIsTooNarrow() {
        let labels: [Double] = [76, 70, 48, 46]
        let widths = YapLiveActivityAction.buttonWidths(labelWidths: labels, available: 120)
        XCTAssertEqual(widths.reduce(0, +), 120, accuracy: 0.001)
        for (width, label) in zip(widths, labels) {
            XCTAssertEqual(width / label, 0.5, accuracy: 0.001)
        }
        XCTAssertEqual(YapLiveActivityAction.buttonWidths(labelWidths: [], available: 300), [])
        XCTAssertEqual(YapLiveActivityAction.buttonWidths(labelWidths: [40, 40], available: 0), [0, 0])
    }
}
