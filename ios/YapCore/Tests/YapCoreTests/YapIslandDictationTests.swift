import XCTest
@testable import YapCore

/// The Dynamic Island dictation states, and the utterance segmenter behind Ambient and
/// Meeting capture on a real microphone.
final class YapIslandDictationTests: XCTestCase {

    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - Dictating

    func testDictatingSnapshotStreamsTheWordsHeardSoFar() {
        let snapshot = YapLiveSessionSnapshot.dictating(startedAt: start, partialText: "um let's ship the keyboard build")
        XCTAssertEqual(snapshot.mode, .dictating)
        XCTAssertTrue(snapshot.isListening)
        XCTAssertEqual(snapshot.turnCount, 6)
        XCTAssertNil(snapshot.completion)

        let line = YapLiveActivityLine(snapshot)
        XCTAssertFalse(line.isRedacted)
        XCTAssertNil(line.speaker)
        XCTAssertEqual(line.displayText(mode: .dictating), "um let's ship the keyboard build")
        XCTAssertEqual(YapLiveActivityFormat.countLabel(snapshot.turnCount, mode: .dictating), "6 words")
    }

    func testDictatingShowsAPromptBeforeAnythingIsHeard() {
        let snapshot = YapLiveSessionSnapshot.dictating(startedAt: start, partialText: "")
        XCTAssertEqual(snapshot.turnCount, 0)
        XCTAssertEqual(YapLiveActivityLine(snapshot).displayText(mode: .dictating), "Listening…")
        XCTAssertEqual(YapLiveActivityFormat.countLabel(0, mode: .dictating), "0 words")
    }

    func testDictatingKeepsTheLatestWordsWhenTheTextIsLong() {
        let words = (1...80).map { "word\($0)" }
        let snapshot = YapLiveSessionSnapshot.dictating(startedAt: start, partialText: words.joined(separator: " "))
        let shown = YapLiveActivityLine(snapshot).displayText(mode: .dictating)

        XCTAssertLessThanOrEqual(shown.count, YapLiveActivityLine.maximumDictationSnippetLength)
        XCTAssertGreaterThan(shown.count, YapLiveActivityLine.maximumDictationSnippetLength - 12)
        XCTAssertTrue(shown.hasPrefix("…word"), shown)
        XCTAssertTrue(shown.hasSuffix("word80"), shown)
        XCTAssertFalse(shown.contains("word1 "), shown)
        // The cut is at a word boundary: every piece is a whole word.
        for piece in shown.dropFirst().split(separator: " ") {
            XCTAssertTrue(words.contains(String(piece)), String(piece))
        }

        // Short enough to fit: shown whole, with no ellipsis.
        let short = YapLiveSessionSnapshot.dictating(startedAt: start, partialText: "  let's   ship\nit ")
        XCTAssertEqual(YapLiveActivityLine(short).displayText(mode: .dictating), "let's ship it")

        // A session line keeps its start instead.
        let ambient = YapLiveActivityLine(speaker: nil, text: words.joined(separator: " "), privacyLockEnabled: false)
        XCTAssertTrue(ambient.displayText(mode: .ambient).hasPrefix("word1 word2"))
    }

    func testDictatingIsRedactedUnderPrivacyLock() {
        let secret = "the launch code is 4 8 15 16 23 42"
        let snapshot = YapLiveSessionSnapshot.dictating(startedAt: start, partialText: secret, privacyLockEnabled: true)
        let line = YapLiveActivityLine(snapshot)

        XCTAssertTrue(line.isRedacted)
        XCTAssertEqual(line.snippet, YapLiveActivityLine.privacyLockText)
        XCTAssertEqual(line.displayText(mode: .dictating), "Privacy Lock enabled")
        XCTAssertFalse(line.displayText(mode: .dictating).contains("launch"))
        // The word count is not the words.
        XCTAssertEqual(YapLiveActivityFormat.countLabel(snapshot.turnCount, mode: .dictating), "10 words")
    }

    // MARK: - Completed

    func testCompletedSaysWhereItWasPastedOnTheMac() {
        let text = "Let's ship the keyboard build at 4 PM today."
        let completion = YapDictationCompletion(
            outcome: .pasted(appName: "Notes", macName: "Raj's MacBook Pro"),
            text: text
        )
        XCTAssertEqual(completion.kind, .pastedOnMac)
        XCTAssertEqual(completion.title, "Pasted into Notes on Raj's MacBook Pro")
        XCTAssertEqual(completion.detail, "Also copied to clipboard · 9 words")
        XCTAssertEqual(completion.wordCount, 9)
        XCTAssertEqual(completion.symbolName, "macbook.and.iphone")
        XCTAssertTrue(completion.isSuccess)

        // A Mac that does not say what it pasted into still reads naturally.
        let unnamed = YapDictationCompletion(outcome: .pasted(appName: nil, macName: " "), text: "hello")
        XCTAssertEqual(unnamed.title, "Pasted into Mac on Mac")
        XCTAssertEqual(unnamed.detail, "Also copied to clipboard · 1 word")
    }

    func testCompletedSaysCopiedWhenTheMacDidNotPaste() {
        let text = "Parakeet is running locally."
        let outcomes: [YapMacPasteOutcome?] = [nil, .unreachable, .notPasted(reason: "nothing focused")]
        for outcome in outcomes {
            let completion = YapDictationCompletion(outcome: outcome, text: text)
            XCTAssertEqual(completion.kind, .copied)
            XCTAssertEqual(completion.title, "Copied to Clipboard · 4 words")
            XCTAssertEqual(completion.detail, "Saved to Yap history")
            XCTAssertEqual(completion.symbolName, "checkmark.circle.fill")
            XCTAssertTrue(completion.isSuccess)
        }
        XCTAssertEqual(YapDictationCompletion(outcome: nil, text: "Hello").title, "Copied to Clipboard · 1 word")
    }

    func testCompletedWithoutTextOrMicrophone() {
        XCTAssertEqual(YapDictationCompletion.nothingHeard.kind, .nothingHeard)
        XCTAssertEqual(YapDictationCompletion.nothingHeard.title, "Didn't Catch That")
        XCTAssertFalse(YapDictationCompletion.nothingHeard.isSuccess)
        XCTAssertEqual(YapDictationCompletion.nothingHeard.symbolName, "mic.slash")

        let failed = YapDictationCompletion.failed("Microphone access is off. Turn it on in Settings → Yap.")
        XCTAssertEqual(failed.kind, .failed)
        XCTAssertEqual(failed.title, "Couldn't Dictate")
        XCTAssertEqual(failed.detail, "Microphone access is off. Turn it on in Settings → Yap.")
        XCTAssertFalse(failed.isSuccess)
        XCTAssertEqual(YapDictationCompletion.failed("  ").detail, "Open Yap to try again")
    }

    func testCompletedSnapshotShowsTheTextUnlessPrivacyLockIsOn() {
        let text = "Let's ship the keyboard build at 4 PM today."
        let completion = YapDictationCompletion(outcome: .pasted(appName: "Slack", macName: "Studio"), text: text)

        let open = YapLiveSessionSnapshot.completed(startedAt: start, text: text, completion: completion)
        XCTAssertEqual(open.mode, .completed)
        XCTAssertFalse(open.isListening)
        XCTAssertEqual(open.turnCount, 9)
        XCTAssertEqual(YapLiveActivityLine(open).displayText(mode: .completed), text)

        let locked = YapLiveSessionSnapshot.completed(
            startedAt: start,
            text: text,
            completion: completion,
            privacyLockEnabled: true
        )
        let line = YapLiveActivityLine(locked)
        XCTAssertTrue(line.isRedacted)
        XCTAssertEqual(line.displayText(mode: .completed), "Privacy Lock enabled")

        // The snapshot is what Yap knows. What it hands to ActivityKit is the content
        // state, and there the result says that the text was pasted and nothing more:
        // "Pasted into Slack on Studio" names the app the user was writing in and the
        // computer it is on, and the word count says how much.
        let stored = YapLiveActivityContent(locked)
        XCTAssertTrue(stored.isPrivacyLocked)
        XCTAssertEqual(stored.completion?.kind, .pastedOnMac)
        XCTAssertEqual(stored.completion?.title, "Pasted")
        XCTAssertEqual(stored.completion?.detail, "Also copied to clipboard")
        XCTAssertNil(stored.completion?.appName)
        XCTAssertNil(stored.completion?.macName)
        XCTAssertEqual(stored.completion?.wordCount, 0)
        XCTAssertEqual(stored.turnCount, 0)
        XCTAssertEqual(stored.titleText, "Pasted")
        for shown in [stored.titleText, stored.bodyText, stored.completion?.detail ?? ""] {
            XCTAssertFalse(shown.contains("Slack"), shown)
            XCTAssertFalse(shown.contains("Studio"), shown)
            XCTAssertFalse(shown.contains("keyboard"), shown)
            XCTAssertNil(shown.rangeOfCharacter(from: .decimalDigits), shown)
        }

        // Unlocked, the same result says where it went.
        let shownOpen = YapLiveActivityContent(open)
        XCTAssertEqual(shownOpen.completion?.title, "Pasted into Slack on Studio")
        XCTAssertEqual(shownOpen.completion?.wordCount, 9)
    }

    func testCompletionSurvivesCoding() throws {
        let completion = YapDictationCompletion(outcome: .pasted(appName: "Notes", macName: "Studio"), text: "one two three")
        let decoded = try JSONDecoder().decode(YapDictationCompletion.self, from: JSONEncoder().encode(completion))
        XCTAssertEqual(decoded, completion)
        XCTAssertEqual(try JSONDecoder().decode(YapLiveSessionMode.self, from: Data("\"dictating\"".utf8)), .dictating)
        XCTAssertEqual(try JSONDecoder().decode(YapLiveSessionMode.self, from: Data("\"completed\"".utf8)), .completed)
    }

    // MARK: - Modes, Actions, Timing

    /// The compact and minimal Dynamic Island show the symbol and nothing else, so it is
    /// what tells a dictation from Ambient Listening, a meeting and the voice bridge.
    func testEveryModeHasItsOwnSymbol() {
        XCTAssertEqual(YapLiveSessionMode.dictating.symbolName, "mic.fill")
        XCTAssertEqual(YapLiveSessionMode.ambient.symbolName, "waveform")
        XCTAssertEqual(YapLiveSessionMode.meeting.symbolName, "person.2.wave.2")
        XCTAssertEqual(YapLiveSessionMode.voiceBridge.symbolName, "keyboard")
        XCTAssertEqual(YapLiveSessionMode.completed.symbolName, "checkmark")

        XCTAssertNotEqual(YapLiveSessionMode.dictating.symbolName, YapLiveSessionMode.ambient.symbolName)
        XCTAssertNotEqual(YapLiveSessionMode.dictating.symbolName, YapLiveSessionMode.meeting.symbolName)

        let modes: [YapLiveSessionMode] = [.dictating, .ambient, .meeting, .voiceBridge, .completed]
        XCTAssertEqual(Set(modes), Set(YapLiveSessionMode.allCases), "A new mode needs a symbol of its own")
        let symbols = YapLiveSessionMode.allCases.map(\.symbolName)
        XCTAssertFalse(symbols.contains(where: \.isEmpty))
        XCTAssertEqual(Set(symbols).count, symbols.count, "Two modes share a symbol: \(symbols)")
    }

    func testDictationModesOutrankRunningSessions() {
        XCTAssertEqual(YapLiveSessionMode.dictating.displayName, "Dictating")
        XCTAssertEqual(YapLiveSessionMode.dictating.symbolName, "mic.fill")
        XCTAssertEqual(YapLiveSessionMode.completed.symbolName, "checkmark")
        XCTAssertTrue(YapLiveSessionMode.dictating.isDictation)
        XCTAssertTrue(YapLiveSessionMode.completed.isDictation)
        XCTAssertFalse(YapLiveSessionMode.ambient.isDictation)
        XCTAssertFalse(YapLiveSessionMode.dictating.capturesTurns)
        XCTAssertFalse(YapLiveSessionMode.completed.capturesTurns)
        XCTAssertTrue(YapLiveSessionMode.ambient.capturesTurns)
        XCTAssertTrue(YapLiveSessionMode.meeting.capturesTurns)

        XCTAssertEqual(
            YapLiveActivityFormat.activeMode(
                isDictating: true,
                hasDictationResult: true,
                isMeetingActive: true,
                isAmbientListening: true,
                isVoiceBridgeOn: true
            ),
            .dictating
        )
        XCTAssertEqual(
            YapLiveActivityFormat.activeMode(
                hasDictationResult: true,
                isMeetingActive: true,
                isAmbientListening: true,
                isVoiceBridgeOn: false
            ),
            .completed
        )
        // Once the result has been shown the session underneath comes back.
        XCTAssertEqual(
            YapLiveActivityFormat.activeMode(isMeetingActive: false, isAmbientListening: true, isVoiceBridgeOn: false),
            .ambient
        )
    }

    func testDictationButtonsHaveDeepLinks() {
        XCTAssertEqual(YapLiveActivityAction.finishDictation.url.absoluteString, "yap://finish-dictation")
        XCTAssertEqual(YapLiveActivityAction.cancelDictation.url.absoluteString, "yap://cancel-dictation")
        XCTAssertEqual(YapLiveActivityAction(url: URL(string: "yap://finish-dictation")!), .finishDictation)
        XCTAssertEqual(YapLiveActivityAction(url: URL(string: "YAP://Cancel-Dictation")!), .cancelDictation)
    }

    func testWordCounting() {
        XCTAssertEqual(YapLiveActivityFormat.wordCount(""), 0)
        XCTAssertEqual(YapLiveActivityFormat.wordCount("   \n "), 0)
        XCTAssertEqual(YapLiveActivityFormat.wordCount("Hello"), 1)
        XCTAssertEqual(YapLiveActivityFormat.wordCount("  one   two\nthree\tfour "), 4)
        XCTAssertEqual(YapLiveActivityFormat.wordCountLabel(0), "0 words")
        XCTAssertEqual(YapLiveActivityFormat.wordCountLabel(1), "1 word")
        XCTAssertEqual(YapLiveActivityFormat.wordCountLabel(14), "14 words")
    }

    func testIslandTimings() {
        // A safety net for a forgotten dictation, not the way to stop one.
        XCTAssertEqual(YapIslandDictationTiming.autoStopSilence, 7, accuracy: 0.001)
        // Long enough to read where the text went (Build 7: with the banner, 3.5 s).
        XCTAssertEqual(YapIslandDictationTiming.completedDisplay, 3.5, accuracy: 0.001)
        XCTAssertGreaterThan(YapIslandDictationTiming.giveUpIfSilent, YapIslandDictationTiming.autoStopSilence)
        XCTAssertGreaterThan(YapIslandDictationTiming.lockScreenLinger, 0)
    }

    // MARK: - Utterance Segmenter Helpers

    private let rate = 16_000.0

    private func silence(_ seconds: Double) -> [Float] {
        [Float](repeating: 0, count: Int(seconds * rate))
    }

    /// A steady 220 Hz tone, standing in for a voiced sound.
    private func tone(_ seconds: Double, amplitude: Float = 0.3) -> [Float] {
        let count = Int(seconds * rate)
        return (0..<count).map { amplitude * sinf(2 * .pi * 220 * Float($0) / Float(rate)) }
    }

    /// Speech-like audio: syllables with short gaps between them, as when someone talks
    /// without pausing.
    private func talking(_ seconds: Double, amplitude: Float = 0.3) -> [Float] {
        var samples: [Float] = []
        let total = Int(seconds * rate)
        while samples.count < total {
            samples += tone(0.28, amplitude: amplitude)
            samples += silence(0.08)
        }
        return Array(samples.prefix(total))
    }

    /// Feeds `samples` in buffers the size the microphone tap delivers.
    private func feed(
        _ segmenter: inout YapUtteranceSegmenter,
        _ samples: [Float],
        bufferSize: Int = 341,
        peak: inout Int
    ) -> [YapUtterance] {
        var found: [YapUtterance] = []
        var index = 0
        while index < samples.count {
            let end = min(samples.count, index + bufferSize)
            found += segmenter.append(Array(samples[index..<end]))
            peak = max(peak, segmenter.bufferedSampleCount)
            index = end
        }
        return found
    }

    private func feed(_ segmenter: inout YapUtteranceSegmenter, _ samples: [Float]) -> [YapUtterance] {
        var peak = 0
        return feed(&segmenter, samples, peak: &peak)
    }

    // MARK: - Utterance Segmenter

    func testSegmenterFlushesAnUtteranceAfterAPause() {
        var segmenter = YapUtteranceSegmenter()
        let audio = silence(1) + talking(2) + silence(2)
        let utterances = feed(&segmenter, audio)

        XCTAssertEqual(utterances.count, 1)
        let utterance = try! XCTUnwrap(utterances.first)
        XCTAssertEqual(utterance.reason, .silence)
        XCTAssertEqual(utterance.sampleRate, rate)
        // Two seconds of talking, with the pre-roll in front and a short pad behind.
        XCTAssertEqual(utterance.duration, 2.5, accuracy: 0.2)
        XCTAssertEqual(utterance.startOffset, 0.7, accuracy: 0.05)
        XCTAssertGreaterThan(utterance.speechDuration, 1.4)
        XCTAssertFalse(segmenter.isInSpeech)
    }

    func testSegmenterWaitsForTheFullPauseBeforeFlushing() {
        var segmenter = YapUtteranceSegmenter()
        // A one second pause is someone thinking, not the end of what they are saying.
        XCTAssertTrue(feed(&segmenter, talking(1.5) + silence(1.0)).isEmpty)
        XCTAssertTrue(segmenter.isInSpeech)
        // 1.2 s of quiet ends it.
        XCTAssertEqual(feed(&segmenter, silence(0.3)).count, 1)
        XCTAssertFalse(segmenter.isInSpeech)
    }

    func testSegmenterKeepsAShortPauseInsideOneUtterance() {
        var segmenter = YapUtteranceSegmenter()
        let audio = talking(1.5) + silence(0.6) + talking(1.5) + silence(1.5)
        let utterances = feed(&segmenter, audio)
        XCTAssertEqual(utterances.count, 1)
        XCTAssertEqual(utterances.first?.duration ?? 0, 3.85, accuracy: 0.2)
    }

    func testSegmenterSeparatesUtterancesOnLongPauses() {
        var segmenter = YapUtteranceSegmenter()
        let audio = talking(1.2) + silence(1.6) + talking(2.4) + silence(1.6) + talking(0.9) + silence(1.6)
        let utterances = feed(&segmenter, audio)

        XCTAssertEqual(utterances.count, 3)
        XCTAssertEqual(utterances.map(\.reason), [.silence, .silence, .silence])
        XCTAssertEqual(utterances[0].startOffset, 0, accuracy: 0.05)
        XCTAssertEqual(utterances[1].startOffset, 2.5, accuracy: 0.1)
        XCTAssertEqual(utterances[2].startOffset, 6.5, accuracy: 0.1)
        XCTAssertGreaterThan(utterances[1].duration, utterances[0].duration)
    }

    func testSegmenterFlushesAtTheMaximumDurationWhileSomeoneKeepsTalking() {
        var segmenter = YapUtteranceSegmenter()
        var peak = 0
        let audio = talking(40) + silence(2)
        let utterances = feed(&segmenter, audio, peak: &peak)

        XCTAssertEqual(utterances.count, 3)
        XCTAssertEqual(utterances.map(\.reason), [.maxDuration, .maxDuration, .silence])
        for utterance in utterances {
            XCTAssertLessThanOrEqual(utterance.duration, 18.01)
        }
        // A forced cut lands in the gap between syllables, close to the limit.
        XCTAssertGreaterThan(utterances[0].duration, 16)
        XCTAssertGreaterThan(utterances[1].duration, 16)

        // Nothing is lost or repeated across the cuts.
        let pieces = utterances.reduce(0) { $0 + $1.samples.count }
        XCTAssertEqual(Double(pieces) / rate, 40.25, accuracy: 0.1)
        XCTAssertEqual(utterances[1].startOffset, utterances[0].duration, accuracy: 0.01)
        XCTAssertEqual(utterances[2].startOffset, utterances[0].duration + utterances[1].duration, accuracy: 0.01)

        // Memory stays within one chunk plus the pre-roll, however long the talking goes on.
        XCTAssertLessThanOrEqual(peak, Int(rate * 18.4))
    }

    func testSegmenterCutsAForcedSplitAtTheQuietestRecentFrame() {
        var segmenter = YapUtteranceSegmenter(config: YapUtteranceSegmenterConfig(maxUtterance: 4, splitSearchWindow: 1))
        // Talking, with one clear breath 0.6 s before the four second limit.
        let audio = tone(3.3) + silence(0.1) + tone(1.6) + silence(1.5)
        let utterances = feed(&segmenter, audio)

        XCTAssertEqual(utterances.count, 2)
        XCTAssertEqual(utterances[0].reason, .maxDuration)
        XCTAssertEqual(utterances[0].duration, 3.35, accuracy: 0.08)
        XCTAssertEqual(utterances[1].reason, .silence)
        // The rest of the sentence is kept even though it is short.
        XCTAssertGreaterThan(utterances[1].speechDuration, 1.2)
    }

    func testSegmenterSkipsSilenceAndStaysFlat() {
        var segmenter = YapUtteranceSegmenter()
        var peak = 0
        let utterances = feed(&segmenter, silence(120), peak: &peak)

        XCTAssertTrue(utterances.isEmpty)
        XCTAssertFalse(segmenter.isInSpeech)
        XCTAssertNil(segmenter.finish())
        // Only the pre-roll and at most one unfinished frame are ever held.
        XCTAssertLessThanOrEqual(peak, Int(rate * 0.3) + 320 + 341)
        XCTAssertEqual(segmenter.streamTime, 120, accuracy: 0.05)
    }

    func testSegmenterSkipsQuietRoomNoiseAndShortBursts() {
        var segmenter = YapUtteranceSegmenter()
        // Room tone well under the speech threshold.
        XCTAssertTrue(feed(&segmenter, tone(10, amplitude: 0.004) + silence(2)).isEmpty)
        // A door closing: loud, but far too short to be words.
        XCTAssertTrue(feed(&segmenter, tone(0.12, amplitude: 0.6) + silence(2)).isEmpty)
        XCTAssertFalse(segmenter.isInSpeech)
        // Real speech afterwards is still picked up.
        XCTAssertEqual(feed(&segmenter, talking(1.5) + silence(1.5)).count, 1)
    }

    func testSegmenterAdaptsToSteadyBackgroundNoise() {
        var segmenter = YapUtteranceSegmenter()
        // A fan that is louder than the fixed threshold reads as sound at first…
        let fan = tone(60, amplitude: 0.05)
        _ = feed(&segmenter, fan)
        // …but after a minute it is the room, and the threshold has moved above it.
        XCTAssertGreaterThan(segmenter.currentThreshold, 0.05 * 0.707)
        var afterAdapting = segmenter
        XCTAssertTrue(feed(&afterAdapting, tone(20, amplitude: 0.05)).filter { $0.reason == .silence }.isEmpty)
        XCTAssertFalse(afterAdapting.isInSpeech)
    }

    func testSegmenterHandsBackWhatWasBeingSaidWhenCaptureStops() {
        var segmenter = YapUtteranceSegmenter()
        XCTAssertTrue(feed(&segmenter, silence(0.5) + talking(2.01)).isEmpty)
        XCTAssertTrue(segmenter.isInSpeech)

        let last = try! XCTUnwrap(segmenter.finish())
        XCTAssertEqual(last.reason, .endOfStream)
        XCTAssertEqual(last.duration, 2.3, accuracy: 0.1)
        XCTAssertFalse(segmenter.isInSpeech)
        XCTAssertEqual(segmenter.bufferedSampleCount, 0)
        XCTAssertNil(segmenter.finish())
    }

    func testSegmenterResetForgetsEverything() {
        var segmenter = YapUtteranceSegmenter()
        _ = feed(&segmenter, talking(3))
        XCTAssertTrue(segmenter.isInSpeech)
        segmenter.reset()
        XCTAssertFalse(segmenter.isInSpeech)
        XCTAssertEqual(segmenter.bufferedSampleCount, 0)
        XCTAssertEqual(segmenter.streamTime, 0)
        XCTAssertTrue(feed(&segmenter, silence(3)).isEmpty)
    }

    func testSegmenterGivesTheSameUtterancesForAnyBufferSize() {
        let audio = silence(0.4) + talking(2.2) + silence(1.5) + talking(1.1) + silence(1.5)
        var reference: [YapUtterance]?
        for bufferSize in [64, 320, 341, 1024, 4800] {
            var segmenter = YapUtteranceSegmenter()
            var peak = 0
            let utterances = feed(&segmenter, audio, bufferSize: bufferSize, peak: &peak)
            XCTAssertEqual(utterances.count, 2, "buffer \(bufferSize)")
            if let reference {
                XCTAssertEqual(utterances, reference, "buffer \(bufferSize)")
            } else {
                reference = utterances
            }
        }
    }
}
