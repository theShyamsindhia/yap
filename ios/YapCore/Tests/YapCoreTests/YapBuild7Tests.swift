import XCTest
@testable import YapCore

/// Build 7 (0.1.86): a dictation that records first and is transcribed once it is stopped,
/// a Live Activity that looks like a recording (waveform, clock, Pause), the banner that
/// opens the Dynamic Island with where the text went, and the Yap Meeting control.
final class YapBuild7Tests: XCTestCase {
    // MARK: - Helpers

    private func makeStore() -> (YapSharedStore, () -> Void) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("YapBuild7Tests-\(UUID().uuidString)", isDirectory: true)
        let suiteName = "com.yap.tests.build7.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let store = YapSharedStore(
            customContainerURL: tempDir,
            customDefaults: defaults,
            enableDarwinNotifications: false
        )
        return (store, {
            try? FileManager.default.removeItem(at: tempDir)
            defaults.removePersistentDomain(forName: suiteName)
        })
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private typealias Content = YapLiveActivityContent

    private func encoded(_ content: Content) throws -> Data {
        try JSONEncoder().encode(content)
    }

    // MARK: - Waveform: Packing & Quantization

    func testBarsPackToOneHexDigitEach() {
        let bars = YapWaveformBars(levels: [0, 1, 0.5, 0.2])
        XCTAssertEqual(bars.packed.count, YapWaveformBars.barCount)
        // Fewer than sixteen are padded with silence at the old end.
        XCTAssertEqual(bars.packed, "00000000000" + "0" + "0f83")
        XCTAssertEqual(bars.steps.suffix(4), [0, 15, 8, 3])
        XCTAssertEqual(YapWaveformBars.barCount, 16)
    }

    func testBarsKeepTheNewestWhenThereAreTooMany() {
        let levels = (0..<40).map { Double($0) / 39 }
        let bars = YapWaveformBars(levels: levels)
        XCTAssertEqual(bars.steps.count, 16)
        XCTAssertEqual(bars.steps.last, 15)
        // The oldest bar on show is the 25th of the forty.
        XCTAssertEqual(bars.steps.first, YapWaveformBars.quantize(24.0 / 39))
    }

    func testQuantizationClampsAndSurvivesNonsense() {
        XCTAssertEqual(YapWaveformBars.quantize(-3), 0)
        XCTAssertEqual(YapWaveformBars.quantize(0), 0)
        XCTAssertEqual(YapWaveformBars.quantize(1), 15)
        XCTAssertEqual(YapWaveformBars.quantize(7), 15)
        XCTAssertEqual(YapWaveformBars.quantize(.nan), 0)
        XCTAssertEqual(YapWaveformBars.quantize(.infinity), 0)
        // Sixteen steps: a level moves a bar only when it crosses one.
        XCTAssertEqual(YapWaveformBars.quantize(0.50), YapWaveformBars.quantize(0.52))
        XCTAssertNotEqual(YapWaveformBars.quantize(0.50), YapWaveformBars.quantize(0.60))
    }

    func testBarsRoundTripWithinOneStep() {
        let levels: [Double] = [0.03, 0.11, 0.9, 0.44, 0.67, 1, 0, 0.25, 0.5, 0.75, 0.33, 0.81, 0.19, 0.58, 0.07, 0.96]
        let bars = YapWaveformBars(levels: levels)
        for (original, restored) in zip(levels, bars.levels) {
            XCTAssertEqual(original, restored, accuracy: 0.5 / 15 + 0.0001)
        }
        XCTAssertEqual(YapWaveformBars(packed: bars.packed), bars)
    }

    func testBarsTravelAsOneShortString() throws {
        let bars = YapWaveformBars(levels: Array(repeating: 1, count: 16))
        let data = try JSONEncoder().encode(bars)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "\"ffffffffffffffff\"")
        XCTAssertEqual(try JSONDecoder().decode(YapWaveformBars.self, from: data), bars)
    }

    func testAStripThatCannotBeReadIsDrawnFlat() throws {
        XCTAssertNil(YapWaveformBars(packed: "abc"))
        XCTAssertNil(YapWaveformBars(packed: "zzzzzzzzzzzzzzzz"))
        XCTAssertEqual(YapWaveformBars(packed: "0F83000000000000")?.packed, "0f83000000000000")
        let odd = try JSONDecoder().decode(YapWaveformBars.self, from: Data("\"not-a-waveform\"".utf8))
        XCTAssertEqual(odd, .silent)
        XCTAssertTrue(odd.isSilent)
        XCTAssertFalse(YapWaveformBars(levels: [0.4]).isSilent)
    }

    func testAQuietRoomMakesTheSameStateEveryTime() {
        // Levels that differ by less than a step are the same strip, and the same strip
        // is the same content state: nothing is sent to ActivityKit for it.
        let a = YapWaveformBars(levels: Array(repeating: 0.010, count: 16))
        let b = YapWaveformBars(levels: Array(repeating: 0.025, count: 16))
        XCTAssertEqual(a, b)
        let first = Content(mode: .dictating, startedAt: now, waveform: a)
        let second = Content(mode: .dictating, startedAt: now, waveform: b)
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.hashValue, second.hashValue)
    }

    // MARK: - Waveform: Metering & Throttling

    func testMeterFinishesOneBarPerInterval() {
        var meter = YapWaveformMeter()
        XCTAssertEqual(meter.interval, 0.4, accuracy: 0.0001)
        var finished = 0
        // The level is read ten times a second, for three seconds.
        for tick in 0...30 {
            if meter.ingest(level: 0.5, at: Double(tick) * 0.1) {
                finished += 1
            }
        }
        // Two or three bars a second, never ten: 3.0 s / 0.4 s.
        XCTAssertEqual(finished, 7)
        XCTAssertEqual(meter.levels.count, 7)
        XCTAssertLessThanOrEqual(1 / meter.interval, 3)
        XCTAssertGreaterThanOrEqual(1 / meter.interval, 2)
    }

    func testABarIsTheLoudestMomentOfItsInterval() {
        var meter = YapWaveformMeter()
        meter.ingest(level: 0.1, at: 0)
        meter.ingest(level: 0.9, at: 0.1)
        meter.ingest(level: 0.2, at: 0.2)
        XCTAssertTrue(meter.ingest(level: 0.1, at: 0.4))
        XCTAssertEqual(meter.levels.last ?? 0, YapWaveformMeter.shape(0.9), accuracy: 0.0001)
    }

    func testMeterKeepsSixteenBarsAndForgetsTheOldest() {
        var meter = YapWaveformMeter(interval: 0.1)
        for tick in 0..<60 {
            meter.ingest(level: tick < 30 ? 0.05 : 1, at: Double(tick) * 0.1)
        }
        XCTAssertEqual(meter.levels.count, YapWaveformBars.barCount)
        XCTAssertEqual(meter.bars.packed, "ffffffffffffffff")
    }

    func testSilenceDrawsNothingAndQuietSpeechIsLifted() {
        XCTAssertEqual(YapWaveformMeter.shape(YapWaveformMeter.levelFloor), 0)
        XCTAssertEqual(YapWaveformMeter.shape(0), 0)
        XCTAssertEqual(YapWaveformMeter.shape(1), 1, accuracy: 0.0001)
        XCTAssertEqual(YapWaveformMeter.shape(.nan), 0)
        // Speech at arm's length reads about 0.2: drawn as is it would barely lift a bar.
        XCTAssertGreaterThan(YapWaveformMeter.shape(0.2), 0.3)
        XCTAssertLessThan(YapWaveformMeter.shape(0.2), YapWaveformMeter.shape(0.6))
    }

    func testAPauseDoesNotBecomeOneLongBar() {
        var meter = YapWaveformMeter()
        meter.ingest(level: 0.8, at: 0)
        XCTAssertTrue(meter.ingest(level: 0.8, at: 0.4))
        meter.ingest(level: 0.9, at: 0.5)
        meter.hold()
        // Two minutes later the recording carries on: the first reading starts a new bar.
        XCTAssertFalse(meter.ingest(level: 0.3, at: 120))
        XCTAssertEqual(meter.levels.count, 1)
        XCTAssertTrue(meter.ingest(level: 0.3, at: 120.4))
        XCTAssertEqual(meter.levels.last ?? 0, YapWaveformMeter.shape(0.3), accuracy: 0.0001)
    }

    func testLowPowerModeDrawsFewerBars() {
        XCTAssertEqual(YapWaveformMeter.interval(lowPowerMode: false), 0.4, accuracy: 0.0001)
        XCTAssertEqual(YapWaveformMeter.interval(lowPowerMode: true), 1.0, accuracy: 0.0001)
        var meter = YapWaveformMeter(interval: YapWaveformMeter.interval(lowPowerMode: true))
        var finished = 0
        for tick in 0...30 where meter.ingest(level: 0.5, at: Double(tick) * 0.1) {
            finished += 1
        }
        XCTAssertEqual(finished, 3)
    }

    // MARK: - Content State: Size

    func testTheFullestStateIsFarBelowFourKilobytes() throws {
        // Everything at once, each field at its longest.
        let longLine = String(repeating: "wörd ", count: 80)
        let bullets = (0..<5).map { _ in String(repeating: "字", count: 200) }
        let snapshot = YapLiveSessionSnapshot(
            mode: .meeting,
            startedAt: now,
            isPaused: true,
            isListening: false,
            turnCount: 9_999,
            latestSpeaker: "A Speaker With A Rather Long Name",
            latestText: longLine,
            privacyLockEnabled: false,
            pausedByUser: true,
            waveform: YapWaveformBars(levels: Array(repeating: 1, count: 16)),
            clock: YapRecordingClock(startedAt: now)
        )
        let catchUp = YapLiveActivityCatchUp(bullets: bullets, window: .fifteenMinutes, privacyLockEnabled: false)
        let content = Content(snapshot, bookmarkCount: 99, catchUp: catchUp)
        let size = try encoded(content).count
        XCTAssertLessThan(size, 2_048, "\(size) bytes")

        // The waveform itself costs about thirty bytes of that.
        var bare = content
        bare.waveform = nil
        XCTAssertLessThanOrEqual(size - (try encoded(bare).count), 32)
    }

    func testADictationsStateIsTiny() throws {
        let content = Content(.dictating(
            startedAt: now,
            waveform: YapWaveformBars(levels: Array(repeating: 0.7, count: 16)),
            clock: YapRecordingClock(startedAt: now)
        ))
        XCTAssertLessThan(try encoded(content).count, 512)
    }

    func testAResultWithALongMacNameStaysSmall() throws {
        let text = String(repeating: "word ", count: 400)
        let completion = YapDictationCompletion(
            outcome: .pasted(appName: String(repeating: "App", count: 20), macName: String(repeating: "Mac", count: 20)),
            text: text
        )
        let content = Content(.completed(startedAt: now, text: text, completion: completion))
        XCTAssertLessThan(try encoded(content).count, 1_024)
    }

    // MARK: - Content State: Round Trip & Older Builds

    func testStateRoundTripsWithItsNewFields() throws {
        var clock = YapRecordingClock(startedAt: now)
        clock.pause(at: now.addingTimeInterval(42))
        let content = Content(.dictating(
            startedAt: now,
            waveform: YapWaveformBars(levels: [0.2, 0.9, 0.4]),
            clock: clock
        ))
        let restored = try JSONDecoder().decode(Content.self, from: encoded(content))
        XCTAssertEqual(restored, content)
        XCTAssertTrue(restored.pausedByUser)
        XCTAssertEqual(restored.frozenElapsed, 42)
        XCTAssertEqual(restored.waveform?.steps.suffix(3), [3, 14, 6])
    }

    func testAStateFromBuild6StillDecodes() throws {
        // What 0.1.85 stored: none of the fields Build 7 added.
        let json = """
        {"mode":"meeting","startedAt":821692800,"isPaused":false,"turnCount":4,\
        "latestSpeaker":"Maya","latestSnippet":"Ship it.","isListening":true,\
        "isPrivacyLocked":false,"bookmarkCount":1,"showingCatchUp":false,\
        "catchUpWindowMinutes":0,"catchUpBullets":[]}
        """
        let content = try JSONDecoder().decode(Content.self, from: Data(json.utf8))
        XCTAssertEqual(content.mode, .meeting)
        XCTAssertFalse(content.pausedByUser)
        XCTAssertNil(content.waveform)
        XCTAssertEqual(content.pausedDuration, 0)
        XCTAssertNil(content.frozenElapsed)
        // It draws: a flat strip, a clock from its start, and a Stop button that works.
        XCTAssertEqual(content.waveformBars, Array(repeating: 0, count: 16))
        XCTAssertEqual(content.timerStart, content.startedAt)
        XCTAssertEqual(content.actions.last, .stopSession)
    }

    // MARK: - Record First, Transcribe After Stop

    func testADictationInProgressCarriesNoWords() {
        // Even if a caller hands the snapshot text, none of it reaches ActivityKit while
        // the dictation is being recorded or transcribed.
        let secret = "the launch code is four seven two"
        for isListening in [true, false] {
            let content = Content(.dictating(startedAt: now, partialText: secret, isListening: isListening))
            XCTAssertNil(content.latestSnippet)
            XCTAssertNil(content.latestSpeaker)
            let json = String(decoding: (try? encoded(content)) ?? Data(), as: UTF8.self)
            XCTAssertFalse(json.contains("launch"), json)
        }
    }

    func testDictationTitlesFollowWhatIsHappening() {
        var clock = YapRecordingClock(startedAt: now)
        XCTAssertEqual(Content(.dictating(startedAt: now, clock: clock)).titleText, "Dictating")
        clock.pause(at: now.addingTimeInterval(5))
        let paused = Content(.dictating(startedAt: now, clock: clock))
        XCTAssertEqual(paused.titleText, "Paused")
        XCTAssertFalse(paused.showsLiveDot, "no red dot while nothing is recorded")
        XCTAssertFalse(paused.isTranscribing)

        let transcribing = Content(.dictating(startedAt: now, isListening: false, clock: clock))
        XCTAssertEqual(transcribing.titleText, "Transcribing…")
        XCTAssertTrue(transcribing.isTranscribing)
        XCTAssertFalse(transcribing.showsLiveDot)
        // Stopping ends the pause: a recording being transcribed is not "Paused".
        XCTAssertFalse(transcribing.isPaused)
        XCTAssertFalse(transcribing.pausedByUser)
    }

    func testPausedTooLongStillTranscribesWhatWasRecorded() {
        XCTAssertTrue(YapCaptureStopReason.pausedTooLong.transcribesCapturedAudio)
        XCTAssertEqual(YapCaptureStopReason.pausedTooLong.rawValue, "pausedTooLong")
        XCTAssertGreaterThanOrEqual(YapIslandDictationTiming.pauseLimit, 60)
    }

    func testResumingDoesNotHoldTheEarlierQuietAgainstTheSpeaker() {
        var tracker = YapSpeechActivityTracker()
        tracker.ingest(vadProbability: 0.9, frameEnd: 1.0)
        tracker.ingest(vadProbability: 0.1, frameEnd: 1.3)
        // Six seconds of quiet, one short of the safety net, and then Pause.
        XCTAssertEqual(tracker.silence(at: 7.0), 6.0, accuracy: 0.001)
        tracker.noteResumed(at: 7.0)
        XCTAssertEqual(tracker.silence(at: 7.0), 0, accuracy: 0.001)
        XCTAssertNil(YapCaptureStopLogic.reason(
            elapsed: 9.0,
            heardSpeech: tracker.heardSpeech,
            silence: tracker.silence(at: 9.0),
            autoStopAfterSilence: YapIslandDictationTiming.autoStopSilence,
            giveUpIfSilentFor: YapIslandDictationTiming.giveUpIfSilent,
            maximumDuration: 600
        ))
        // Before anyone has spoken there is nothing to forgive.
        var fresh = YapSpeechActivityTracker()
        fresh.noteResumed(at: 3)
        XCTAssertFalse(fresh.heardSpeech)
    }

    // MARK: - Pause & Resume: The Clock

    func testClockStandsStillWhilePaused() {
        var clock = YapRecordingClock(startedAt: now)
        XCTAssertFalse(clock.isPaused)
        XCTAssertEqual(clock.elapsed(at: now.addingTimeInterval(10)), 10, accuracy: 0.001)
        XCTAssertNil(clock.frozenElapsed)

        XCTAssertTrue(clock.pause(at: now.addingTimeInterval(10)))
        XCTAssertTrue(clock.isPaused)
        XCTAssertEqual(clock.elapsed(at: now.addingTimeInterval(70)), 10, accuracy: 0.001)
        XCTAssertEqual(clock.frozenElapsed, 10)
        XCTAssertEqual(clock.pausedFor(at: now.addingTimeInterval(70)), 60, accuracy: 0.001)

        XCTAssertTrue(clock.resume(at: now.addingTimeInterval(70)))
        XCTAssertFalse(clock.isPaused)
        XCTAssertEqual(clock.pausedTotal, 60, accuracy: 0.001)
        XCTAssertEqual(clock.elapsed(at: now.addingTimeInterval(75)), 15, accuracy: 0.001)
        XCTAssertNil(clock.frozenElapsed)
        // The timer counts up from the start, moved later by the pause.
        XCTAssertEqual(clock.timerStart, now.addingTimeInterval(60))
    }

    func testPausesAddUpAndRepeatedPressesChangeNothing() {
        var clock = YapRecordingClock(startedAt: now)
        clock.pause(at: now.addingTimeInterval(5))
        // A second Pause while paused is not a second pause.
        XCTAssertFalse(clock.pause(at: now.addingTimeInterval(8)))
        clock.resume(at: now.addingTimeInterval(15))
        XCTAssertFalse(clock.resume(at: now.addingTimeInterval(20)))
        clock.pause(at: now.addingTimeInterval(30))
        clock.resume(at: now.addingTimeInterval(50))
        XCTAssertEqual(clock.pausedTotal, 30, accuracy: 0.001)
        XCTAssertEqual(clock.elapsed(at: now.addingTimeInterval(60)), 30, accuracy: 0.001)
    }

    func testClockNeverRunsBackwards() {
        var clock = YapRecordingClock(startedAt: now)
        XCTAssertEqual(clock.elapsed(at: now.addingTimeInterval(-5)), 0)
        clock.pause(at: now.addingTimeInterval(-5))
        XCTAssertEqual(clock.frozenElapsed, 0)
        clock.resume(at: now.addingTimeInterval(-9))
        XCTAssertEqual(clock.pausedTotal, 0)
    }

    func testClockRoundTrips() throws {
        var clock = YapRecordingClock(startedAt: now)
        clock.pause(at: now.addingTimeInterval(12))
        let restored = try JSONDecoder().decode(YapRecordingClock.self, from: JSONEncoder().encode(clock))
        XCTAssertEqual(restored, clock)
    }

    // MARK: - Pause & Resume: Dictation

    func testPausingADictationFreezesItsClockAndSwapsTheButton() {
        var clock = YapRecordingClock(startedAt: now)
        let recording = Content(.dictating(startedAt: now, finishCountdown: 2, clock: clock))
        XCTAssertEqual(recording.actions, [.pauseDictation, .finishDictation, .cancelDictation])
        XCTAssertEqual(recording.actions.map(\.buttonTitle), ["Pause", "Done", "Cancel"])
        XCTAssertNil(recording.frozenElapsedText)
        XCTAssertEqual(recording.countdownText, "Finishing in 2…")
        XCTAssertTrue(recording.showsLiveDot)

        clock.pause(at: now.addingTimeInterval(42))
        let paused = Content(.dictating(startedAt: now, finishCountdown: 2, clock: clock))
        XCTAssertTrue(paused.isPaused)
        XCTAssertTrue(paused.pausedByUser)
        XCTAssertEqual(paused.actions, [.resumeDictation, .finishDictation, .cancelDictation])
        XCTAssertEqual(paused.actions.map(\.buttonTitle), ["Resume", "Done", "Cancel"])
        XCTAssertEqual(paused.frozenElapsedText, "0:42")
        // Nothing counts down while nothing is recorded.
        XCTAssertNil(paused.countdownText)
        XCTAssertNil(paused.finishCountdown)

        clock.resume(at: now.addingTimeInterval(102))
        let resumed = Content(.dictating(startedAt: now, clock: clock))
        XCTAssertFalse(resumed.isPaused)
        XCTAssertEqual(resumed.actions.first, .pauseDictation)
        XCTAssertNil(resumed.frozenElapsedText)
        XCTAssertEqual(resumed.pausedDuration, 60, accuracy: 0.001)
        // A minute after the start: the timer reads 0:42 again and counts on from there.
        XCTAssertEqual(resumed.timerStart, now.addingTimeInterval(60))
        // Same dictation throughout.
        XCTAssertEqual(resumed.startedAt, recording.startedAt)
    }

    func testDictationShowsItsWaveformAndAmbientDoesNot() {
        let bars = YapWaveformBars(levels: [0.5, 1])
        let dictation = Content(.dictating(startedAt: now, waveform: bars))
        XCTAssertTrue(dictation.showsWaveform)
        XCTAssertEqual(dictation.waveform, bars)
        XCTAssertEqual(dictation.waveformBars.count, 16)

        let ambient = Content(YapLiveSessionSnapshot(mode: .ambient, startedAt: now, waveform: bars))
        XCTAssertFalse(ambient.showsWaveform)
        XCTAssertNil(ambient.waveform, "a strip is never stored for a session that does not draw one")
        XCTAssertFalse(YapLiveSessionMode.voiceBridge.showsWaveform)
        XCTAssertFalse(YapLiveSessionMode.completed.showsWaveform)
        XCTAssertTrue(YapLiveSessionMode.ambient.capturesAudio)
        XCTAssertFalse(YapLiveSessionMode.voiceBridge.capturesAudio)
    }

    func testPauseActionsHaveLinksAndLabels() {
        XCTAssertEqual(YapLiveActivityAction.pauseDictation.url.absoluteString, "yap://pause-dictation")
        XCTAssertEqual(YapLiveActivityAction(url: URL(string: "yap://resume-dictation")!), .resumeDictation)
        XCTAssertEqual(YapLiveActivityAction(url: URL(string: "yap://pause-session")!), .pauseSession)
        XCTAssertEqual(YapLiveActivityAction(url: URL(string: "YAP://Resume-Session")!), .resumeSession)
        XCTAssertEqual(YapLiveActivityAction.pauseDictation.symbolName, "pause.fill")
        XCTAssertEqual(YapLiveActivityAction.resumeSession.symbolName, "play.fill")
        XCTAssertEqual(YapLiveActivityAction.pauseSession.accessibilityLabel, "Pause recording")
        XCTAssertTrue(YapLiveSessionMode.dictating.canBePaused)
        XCTAssertTrue(YapLiveSessionMode.meeting.canBePaused)
        XCTAssertFalse(YapLiveSessionMode.ambient.canBePaused)
    }

    // MARK: - Pause & Resume: Meeting

    private func meeting(
        clock: YapRecordingClock,
        pausedByUser: Bool,
        microphoneLost: Bool = false,
        privacyLockEnabled: Bool = false
    ) -> YapLiveSessionSnapshot {
        let isPaused = pausedByUser || microphoneLost
        return YapLiveSessionSnapshot(
            mode: .meeting,
            startedAt: now,
            isPaused: isPaused,
            isListening: !isPaused,
            turnCount: 3,
            latestSpeaker: "Maya",
            latestText: "We ship on Friday.",
            privacyLockEnabled: privacyLockEnabled,
            pausedByUser: pausedByUser,
            waveform: YapWaveformBars(levels: [0.3, 0.8]),
            clock: clock
        )
    }

    func testPausingAMeetingFreezesItsClockAndSwapsTheButton() {
        var clock = YapRecordingClock(startedAt: now)
        let recording = Content(meeting(clock: clock, pausedByUser: false))
        XCTAssertEqual(recording.titleText, "Meeting")
        XCTAssertEqual(recording.actions, [.pauseSession, .catchUp, .markMoment, .stopSession])
        XCTAssertTrue(recording.showsLiveDot)
        XCTAssertTrue(recording.showsWaveform)

        clock.pause(at: now.addingTimeInterval(302))
        let paused = Content(meeting(clock: clock, pausedByUser: true))
        XCTAssertEqual(paused.titleText, "Meeting Paused")
        XCTAssertEqual(paused.actions, [.resumeSession, .catchUp, .markMoment, .stopSession])
        XCTAssertEqual(paused.actions.map(\.buttonTitle), ["Resume", "Catch-Up", "Mark", "Stop"])
        XCTAssertEqual(paused.frozenElapsedText, "5:02")
        XCTAssertFalse(paused.showsLiveDot)

        clock.resume(at: now.addingTimeInterval(902))
        let resumed = Content(meeting(clock: clock, pausedByUser: false))
        XCTAssertEqual(resumed.titleText, "Meeting")
        XCTAssertEqual(resumed.actions.first, .pauseSession)
        XCTAssertEqual(resumed.timerStart, now.addingTimeInterval(600))
        XCTAssertNil(resumed.frozenElapsedText)
    }

    func testAMeetingThatLostTheMicrophoneIsNotPausedByTheUser() {
        // A call took the microphone. The activity says Paused, but there is nothing to
        // resume by hand, so the button still offers Pause.
        let content = Content(meeting(clock: YapRecordingClock(startedAt: now), pausedByUser: false, microphoneLost: true))
        XCTAssertTrue(content.isPaused)
        XCTAssertFalse(content.pausedByUser)
        XCTAssertEqual(content.titleText, "Meeting")
        XCTAssertEqual(content.actions.first, .pauseSession)
        XCTAssertNil(content.frozenElapsedText)
        XCTAssertFalse(content.showsLiveDot)
    }

    func testCatchUpTakesTheWaveformsPlaceOnAMeeting() {
        let snapshot = meeting(clock: YapRecordingClock(startedAt: now), pausedByUser: false)
        let catchUp = YapLiveActivityCatchUp(bullets: ["Shipping Friday"], window: .tenMinutes, privacyLockEnabled: false)
        let content = Content(snapshot, catchUp: catchUp)
        XCTAssertTrue(content.showsCatchUpBullets)
        XCTAssertFalse(content.showsWaveform)
        XCTAssertEqual(content.actions, [.pauseSession, .liveLine, .markMoment, .stopSession])
    }

    func testPrivacyLockRedactsAMeetingButKeepsItsWaveform() throws {
        let content = Content(meeting(clock: YapRecordingClock(startedAt: now), pausedByUser: false, privacyLockEnabled: true))
        XCTAssertTrue(content.isPrivacyLocked)
        XCTAssertEqual(content.bodyText, YapLiveActivityLine.privacyLockText)
        XCTAssertNil(content.latestSpeaker)
        XCTAssertTrue(content.showsWaveform, "a level is not something that was said")
        let json = String(decoding: try encoded(content), as: UTF8.self)
        XCTAssertFalse(json.contains("Friday"), json)
        XCTAssertFalse(json.contains("Maya"), json)
    }

    func testFourMeetingButtonsFitARow() {
        // Measured labels on an iPhone, in points: Resume, Catch-Up, Mark, Stop.
        let widths = YapLiveActivityAction.buttonWidths(labelWidths: [72, 82, 54, 50], available: 322)
        XCTAssertEqual(widths.reduce(0, +), 322, accuracy: 0.001)
        for (label, width) in zip([72.0, 82, 54, 50], widths) {
            XCTAssertGreaterThanOrEqual(width, label)
        }
    }

    // MARK: - Completion Banner

    func testCopiedBanner() {
        let text = "let's ship the keyboard build at four today and then go home early for once okay"
        let completion = YapDictationCompletion(outcome: nil, text: text)
        let alert = YapLiveActivityAlert(completion: completion)
        XCTAssertEqual(alert.title, "Copied to Clipboard")
        XCTAssertEqual(alert.body, "Last note copied · 16 words")
        XCTAssertNil(completion.macName)
    }

    func testAMacThatDidNotPasteIsStillACopy() {
        for outcome in [YapMacPasteOutcome.unreachable, .notPasted(reason: "nothing focused")] {
            let alert = YapLiveActivityAlert(completion: YapDictationCompletion(outcome: outcome, text: "hello there"))
            XCTAssertEqual(alert.title, "Copied to Clipboard")
            XCTAssertEqual(alert.body, "Last note copied · 2 words")
        }
    }

    func testPastedOnMacBanner() {
        let completion = YapDictationCompletion(
            outcome: .pasted(appName: "T3 Code", macName: "Raj's MacBook Pro"),
            text: "one two three"
        )
        XCTAssertEqual(completion.kind, .pastedOnMac)
        XCTAssertEqual(completion.macName, "Raj's MacBook Pro")
        XCTAssertEqual(completion.appName, "T3 Code")
        let alert = YapLiveActivityAlert(completion: completion)
        XCTAssertEqual(alert.title, "Pasted on Raj's MacBook Pro")
        XCTAssertEqual(alert.body, "Pasted into T3 Code · also copied")
    }

    func testPastedBannerWithoutNames() {
        let completion = YapDictationCompletion(outcome: .pasted(appName: nil, macName: "  "), text: "one")
        let alert = YapLiveActivityAlert(completion: completion)
        XCTAssertEqual(alert.title, "Pasted on Mac")
        XCTAssertEqual(alert.body, "Pasted at the cursor · also copied")
    }

    func testALongMacNameIsCutToOneLine() {
        let completion = YapDictationCompletion(
            outcome: .pasted(appName: "Notes", macName: "The Extremely Long Name Of A Computer In The Studio"),
            text: "one"
        )
        let alert = YapLiveActivityAlert(completion: completion)
        XCTAssertLessThanOrEqual(alert.title.count, YapLiveActivityAlert.maximumTitleLength)
        XCTAssertTrue(alert.title.hasPrefix("Pasted on The Extremely Long"))
        XCTAssertTrue(alert.title.hasSuffix("…"))
    }

    func testInsertedInKeyboardBanner() {
        let alert = YapLiveActivityAlert(completion: .insertedInKeyboard(text: "one two three four"))
        XCTAssertEqual(alert.title, "Inserted in Keyboard")
        XCTAssertEqual(alert.body, "Typed at the cursor · 4 words")
    }

    func testMeetingSavedBanner() {
        let completion = YapDictationCompletion.meetingSaved(turnCount: 12, duration: 302.7)
        XCTAssertEqual(completion.kind, .meetingSaved)
        XCTAssertTrue(completion.isSuccess)
        XCTAssertFalse(completion.hasText, "a saved meeting has no dictated text to show")
        XCTAssertEqual(completion.symbolName, "checkmark.circle.fill")
        let alert = YapLiveActivityAlert(completion: completion)
        XCTAssertEqual(alert.title, "Meeting Saved")
        XCTAssertEqual(alert.body, "Saved to Yap · 12 turns · 5:02")
        XCTAssertEqual(
            YapDictationCompletion.meetingSaved(turnCount: 0, duration: -4).detail,
            "Saved to Yap · No turns · 0:00"
        )

        // In the activity it takes the place of the meeting it was.
        let content = Content(.completed(startedAt: now, text: "", completion: completion))
        XCTAssertEqual(content.mode, .completed)
        XCTAssertEqual(content.titleText, "Meeting Saved")
        XCTAssertEqual(content.actions, [])
        XCTAssertEqual(content.resultMarkSymbolName, "checkmark")
    }

    func testBannersForADictationThatDidNotWork() {
        let nothing = YapLiveActivityAlert(completion: .nothingHeard)
        XCTAssertEqual(nothing.title, "Didn't Catch That")
        XCTAssertEqual(nothing.body, "Nothing was copied")
        let failed = YapLiveActivityAlert(completion: .failed("Open Yap to turn the microphone on."))
        XCTAssertEqual(failed.title, "Couldn't Dictate")
        XCTAssertEqual(failed.body, "Open Yap to turn the microphone on.")
    }

    func testBannersNeverCarryWhatWasSaid() {
        let secret = "the surprise party is at Maya's on Saturday"
        let completions: [YapDictationCompletion] = [
            YapDictationCompletion(outcome: nil, text: secret),
            YapDictationCompletion(outcome: .pasted(appName: "Notes", macName: "Studio"), text: secret),
            YapDictationCompletion(outcome: .unreachable, text: secret),
            .insertedInKeyboard(text: secret)
        ]
        for completion in completions {
            for locked in [false, true] {
                let alert = YapLiveActivityAlert(completion: completion, privacyLockEnabled: locked)
                for word in ["surprise", "party", "Maya", "Saturday"] {
                    XCTAssertFalse(alert.title.contains(word), alert.title)
                    XCTAssertFalse(alert.body.contains(word), alert.body)
                }
            }
        }
    }

    /// With Privacy Lock on the banner says what happened and nothing about it: not how
    /// many words, not which app, and not which computer either. "Pasted on Studio" told
    /// whoever picked up the phone where the text had gone.
    func testPrivacyLockLeavesOutCountsAppNamesAndComputerNames() {
        let text = "one two three four five"
        let copied = YapLiveActivityAlert(completion: YapDictationCompletion(outcome: nil, text: text), privacyLockEnabled: true)
        XCTAssertEqual(copied.title, "Copied")
        XCTAssertEqual(copied.body, "Saved to Yap history")

        let pasted = YapLiveActivityAlert(
            completion: YapDictationCompletion(outcome: .pasted(appName: "Messages", macName: "Studio"), text: text),
            privacyLockEnabled: true
        )
        XCTAssertEqual(pasted.title, "Pasted")
        XCTAssertEqual(pasted.body, "Also copied to clipboard")
        XCTAssertFalse(pasted.title.contains("Studio"))
        XCTAssertFalse(pasted.body.contains("Messages"))

        let typed = YapLiveActivityAlert(completion: .insertedInKeyboard(text: text), privacyLockEnabled: true)
        XCTAssertEqual(typed.title, "Inserted")
        XCTAssertEqual(typed.body, "Also copied to clipboard")

        let saved = YapLiveActivityAlert(
            completion: .meetingSaved(turnCount: 12, duration: 300),
            privacyLockEnabled: true
        )
        XCTAssertEqual(saved.title, "Meeting saved")
        XCTAssertEqual(saved.body, "Saved to Yap")

        for alert in [copied, pasted, typed, saved] {
            XCTAssertNil(alert.title.rangeOfCharacter(from: .decimalDigits), alert.title)
            XCTAssertNil(alert.body.rangeOfCharacter(from: .decimalDigits), alert.body)
        }
    }

    func testALockedResultStoresNoWordsEither() throws {
        let secret = "the surprise party is on Saturday"
        let content = Content(.completed(
            startedAt: now,
            text: secret,
            completion: YapDictationCompletion(outcome: nil, text: secret),
            privacyLockEnabled: true
        ))
        XCTAssertEqual(content.bodyText, YapLiveActivityLine.privacyLockText)
        XCTAssertFalse(String(decoding: try encoded(content), as: UTF8.self).contains("surprise"))
    }

    func testAResultFromBuild6StillDecodes() throws {
        // A completion stored before it knew which Mac and which app.
        let json = #"{"kind":"pastedOnMac","title":"Pasted into Notes on Studio","detail":"Also copied","wordCount":3}"#
        let completion = try JSONDecoder().decode(YapDictationCompletion.self, from: Data(json.utf8))
        XCTAssertNil(completion.macName)
        XCTAssertEqual(YapLiveActivityAlert(completion: completion).title, "Pasted on Mac")
    }

    func testTheResultStaysLongEnoughToRead() {
        XCTAssertEqual(YapIslandDictationTiming.completedDisplay, 3.5, accuracy: 0.001)
        XCTAssertGreaterThan(YapIslandDictationTiming.lockScreenLinger, 0)
    }

    // MARK: - Controls

    func testControlKinds() {
        XCTAssertEqual(YapControlKind.dictate, "com.yap-dictate.ios.control.dictate")
        XCTAssertEqual(YapControlKind.meeting, "com.yap-dictate.ios.control.meeting")
        XCTAssertNotEqual(YapControlKind.dictate, YapControlKind.meeting)
    }

    func testMeetingControlStateRoundTrips() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }

        XCTAssertFalse(store.isMeetingActive(now: now), "off until Yap says otherwise")
        XCTAssertFalse(store.isControlActive(YapControlKind.meeting, now: now))

        XCTAssertTrue(store.setMeetingActive(true, now: now), "a change: the control is redrawn")
        XCTAssertTrue(store.isMeetingActive(now: now))
        XCTAssertTrue(store.isControlActive(YapControlKind.meeting, now: now))
        XCTAssertFalse(store.setMeetingActive(true, now: now), "no change: nothing to redraw")

        XCTAssertTrue(store.setMeetingActive(false, now: now.addingTimeInterval(600)))
        XCTAssertFalse(store.isMeetingActive(now: now.addingTimeInterval(600)))
        XCTAssertFalse(store.setMeetingActive(false, now: now.addingTimeInterval(601)))
    }

    func testTheTwoControlsDoNotShareTheirState() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }

        store.setMeetingActive(true, now: now)
        XCTAssertFalse(store.isDictationActive(now: now))
        XCTAssertFalse(store.isControlActive(YapControlKind.dictate, now: now))

        store.setDictationActive(true, now: now)
        store.setMeetingActive(false, now: now)
        XCTAssertTrue(store.isControlActive(YapControlKind.dictate, now: now))
        XCTAssertFalse(store.isControlActive(YapControlKind.meeting, now: now))
        XCTAssertFalse(store.isControlActive("com.yap-dictate.ios.control.unknown", now: now))
    }

    func testAMeetingFlagLeftByADeadProcessGoesOut() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }

        store.setMeetingActive(true, now: now)
        // A long meeting is still a meeting.
        XCTAssertTrue(store.isMeetingActive(now: now.addingTimeInterval(3 * 60 * 60)))
        // Half a day later nothing is recording any more.
        XCTAssertFalse(store.isMeetingActive(now: now.addingTimeInterval(YapMeetingActivityState.lifetime + 1)))
        // A clock that jumped back does not light the control either.
        XCTAssertFalse(store.isMeetingActive(now: now.addingTimeInterval(-60)))
        XCTAssertTrue(YapMeetingActivityState(isRecording: true, updatedAt: now).isActive(now: now))
        XCTAssertFalse(YapMeetingActivityState(isRecording: false, updatedAt: now).isActive(now: now))
    }

    func testMeetingStateIsSeenByAnotherProcess() {
        // The control reads what the app wrote: two stores on one container.
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("YapBuild7Tests-shared-\(UUID().uuidString)", isDirectory: true)
        let suiteA = "com.yap.tests.build7.a.\(UUID().uuidString)"
        let suiteB = "com.yap.tests.build7.b.\(UUID().uuidString)"
        defer {
            try? FileManager.default.removeItem(at: tempDir)
            UserDefaults(suiteName: suiteA)?.removePersistentDomain(forName: suiteA)
            UserDefaults(suiteName: suiteB)?.removePersistentDomain(forName: suiteB)
        }
        let app = YapSharedStore(
            customContainerURL: tempDir,
            customDefaults: UserDefaults(suiteName: suiteA)!,
            enableDarwinNotifications: false
        )
        let widget = YapSharedStore(
            customContainerURL: tempDir,
            customDefaults: UserDefaults(suiteName: suiteB)!,
            enableDarwinNotifications: false
        )
        app.setMeetingActive(true, now: now)
        XCTAssertTrue(widget.isControlActive(YapControlKind.meeting, now: now))
        app.setMeetingActive(false, now: now)
        XCTAssertFalse(widget.isControlActive(YapControlKind.meeting, now: now))
    }

    // MARK: - Small Things

    func testElapsedLabels() {
        XCTAssertEqual(YapLiveActivityFormat.elapsed(0), "0:00")
        XCTAssertEqual(YapLiveActivityFormat.elapsed(42), "0:42")
        XCTAssertEqual(YapLiveActivityFormat.elapsed(725), "12:05")
        XCTAssertEqual(YapLiveActivityFormat.elapsed(3_729), "1:02:09")
        XCTAssertEqual(YapLiveActivityFormat.elapsed(-9), "0:00")
        // A bookmark's offset reads the same way it always did.
        XCTAssertEqual(YapMomentBookmark(offsetSeconds: 725.9).offsetLabel, "12:05")
    }
}
