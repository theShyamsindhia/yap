import Foundation
import XCTest
@testable import yap_helper

/// The end of a take: what a speculative hit may paste, when the tail may stop listening, and
/// what the history records about both.
final class SpeculativeTailTests: XCTestCase {
    private let rate = 48_000.0
    private let frames = 1024

    private func tone(_ count: Int, amplitude: Float, rate: Double) -> [Float] {
        (0..<count).map { amplitude * sin(2 * .pi * 220 * Float($0) / Float(rate)) }
    }

    private func rms(_ samples: ArraySlice<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        return (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
    }

    /// A take of quiet room, speech, then a held pause: every buffer the recorder would be given.
    private func feed(_ recorder: Recorder, quiet: Int, loud: Int, pause: Int) {
        for _ in 0..<quiet { recorder.ingestMono([Float](repeating: 0.0005, count: frames), sampleRate: rate) }
        for _ in 0..<loud { recorder.ingestMono(tone(frames, amplitude: 0.2, rate: rate), sampleRate: rate) }
        for _ in 0..<pause { recorder.ingestMono([Float](repeating: 0.0005, count: frames), sampleRate: rate) }
    }

    /// 1024 frames at 48 kHz plus the 2 ms the recorder allows the hardware, and the slack.
    private let maxAge = 1024.0 / 48_000 + 0.002 + AppDelegate.captureStalenessSlack

    func testTimelineIsCurrentOnlyWhileBuffersKeepArriving() {
        let recorder = Recorder(attachToAudioSystem: false)
        XCTAssertFalse(
            recorder.captureTimeline.isCurrent(at: ProcessInfo.processInfo.systemUptime, maxAge: maxAge),
            "With no buffer yet there is nothing to call current")

        feed(recorder, quiet: 6, loud: 10, pause: 8)
        let timeline = recorder.captureTimeline
        guard let arrived = timeline.lastBufferUptime else { return XCTFail("Expected an arrival time") }
        XCTAssertEqual(timeline.totalSeconds, 24 * Double(frames) / rate, accuracy: 1e-9)
        XCTAssertEqual(timeline.loudEndSeconds, 16 * Double(frames) / rate, accuracy: 1e-9)

        // Buffers 21 ms apart are current whenever the key comes up, even one that runs late.
        XCTAssertTrue(timeline.isCurrent(at: arrived, maxAge: maxAge))
        XCTAssertTrue(timeline.isCurrent(at: arrived + 0.0213, maxAge: maxAge))
        XCTAssertTrue(timeline.isCurrent(at: arrived + 0.040, maxAge: maxAge))
        // Past that, more of the take is unseen than a decision may be blind to.
        XCTAssertFalse(timeline.isCurrent(at: arrived + 0.050, maxAge: maxAge))
        XCTAssertFalse(timeline.isCurrent(at: arrived + 0.3, maxAge: maxAge))
    }

    func testInstantHitIsRefusedWhileTheRecorderIsBehind() {
        let recorder = Recorder(attachToAudioSystem: false)
        feed(recorder, quiet: 6, loud: 10, pause: 8)
        let timeline = recorder.captureTimeline
        guard let arrived = timeline.lastBufferUptime else { return XCTFail("Expected an arrival time") }
        // A speculation that heard all the speech and the whole pause that followed.
        let spec = SpeculationBox.Result(
            take: 3, loudEndAtSpec: timeline.loudEndSeconds, coveredEndSeconds: timeline.totalSeconds,
            raw: "Give me more ten.", text: "Give me more ten.", ms: 40)
        func delivers(_ clock: Recorder.CaptureTimeline, at now: TimeInterval) -> Bool {
            SpeculationBox.canDeliver(
                spec: spec, take: 3, timeline: clock, stopSilenceSeconds: 0.123, maxUncoveredSeconds: 0.10,
                now: now, maxCaptureAge: maxAge)
        }

        XCTAssertTrue(delivers(timeline, at: arrived + 0.01), "Capture on time: the hit pastes at once")

        // The same timeline 200 ms later, with no buffer since. Every sample it describes is
        // still covered, so the sample clock alone accepts it; whatever was said in those
        // 200 ms is in no buffer yet, and a hit would discard it.
        XCTAssertTrue(
            SpeculationBox.canAccept(
                spec: spec, take: 3, timeline: timeline, stopSilenceSeconds: 0.123, maxUncoveredSeconds: 0.10))
        XCTAssertFalse(delivers(timeline, at: arrived + 0.2))

        // The missing audio lands and it carried speech: the hit is refused for good.
        recorder.ingestMono(tone(frames, amplitude: 0.2, rate: rate), sampleRate: rate)
        let caughtUp = recorder.captureTimeline
        XCTAssertGreaterThan(caughtUp.loudEndSeconds, timeline.loudEndSeconds)
        XCTAssertFalse(delivers(caughtUp, at: caughtUp.lastBufferUptime ?? 0))

        // An unknown arrival time fails closed.
        let unknown = Recorder.CaptureTimeline(
            totalSeconds: timeline.totalSeconds, loudEndSeconds: timeline.loudEndSeconds, heard: true,
            noiseFloorReady: true)
        XCTAssertFalse(delivers(unknown, at: arrived))
    }

    func testTailDoesNotEndOnSilenceItHasNotHeard() {
        let timeline = Recorder.CaptureTimeline(
            totalSeconds: 3, loudEndSeconds: 2.8, heard: true, noiseFloorReady: true, lastBufferUptime: 100)
        func ends(silence: TimeInterval?, at now: TimeInterval) -> Bool {
            AppDelegate.tailMayEndEarly(silence: silence, timeline: timeline, now: now, maxCaptureAge: maxAge)
        }
        XCTAssertTrue(ends(silence: 0.12, at: 100.02))
        XCTAssertFalse(ends(silence: 0.05, at: 100.02), "Still talking")
        XCTAssertFalse(ends(silence: nil, at: 100.02), "Nothing heard yet")
        // 120 ms with no loud buffer, because no buffer came at all: wait for one, or the deadline.
        XCTAssertFalse(ends(silence: 0.12, at: 100.12))
    }

    /// Speculation snapshots the recorder mid-take, which splits the audio into segments. The
    /// last 60 ms of a take must survive that and the resampling to 16 kHz.
    func testFinalSoundSurvivesSnapshotsAndResampling() {
        let recorder = Recorder(attachToAudioSystem: false)
        let take = [Float](repeating: 0, count: Int(rate * 0.8)) + tone(Int(rate * 0.06), amplitude: 0.25, rate: rate)

        var offset = 0
        var buffers = 0
        while offset < take.count {
            let end = min(take.count, offset + frames)
            recorder.ingestMono(Array(take[offset..<end]), sampleRate: rate)
            offset = end
            buffers += 1
            if buffers % 7 == 0 { _ = recorder.snapshotRaw() }
        }
        let snapshot = recorder.snapshotRaw()
        XCTAssertEqual(snapshot.endSeconds, Double(take.count) / rate, accuracy: 1e-6)
        XCTAssertGreaterThan(snapshot.segments.count, 1, "The take should have been split by snapshots")
        XCTAssertEqual(snapshot.segments.reduce(0) { $0 + $1.samples.count }, take.count)
        assertEndingSurvives(Recorder.resample(snapshot.segments), inputFrames: take.count, inputRate: rate)

        // What `stopRaw` returns at key-up is the same audio, cut the same way.
        let again = Recorder.resample(recorder.snapshotRaw().segments)
        XCTAssertEqual(again.count, Int(Double(take.count) / rate * 16_000))
    }

    /// The same, for input rates that go through the general converter instead of the 3:1 path.
    func testFinalSoundSurvivesResamplingAtOtherInputRates() {
        for inputRate in [44_100.0, 24_000.0, 96_000.0] {
            let take = [Float](repeating: 0, count: Int(inputRate * 0.8))
                + tone(Int(inputRate * 0.06), amplitude: 0.25, rate: inputRate)
            var segments: [(samples: [Float], sampleRate: Double)] = []
            var offset = 0
            while offset < take.count {
                let end = min(take.count, offset + 7 * frames)
                segments.append((Array(take[offset..<end]), inputRate))
                offset = end
            }
            assertEndingSurvives(Recorder.resample(segments), inputFrames: take.count, inputRate: inputRate)
        }
    }

    private func assertEndingSurvives(
        _ samples: [Float], inputFrames: Int, inputRate: Double, file: StaticString = #filePath, line: UInt = #line
    ) {
        let expected = Double(inputFrames) / inputRate * 16_000
        XCTAssertEqual(
            Double(samples.count), expected, accuracy: 16, "\(Int(inputRate)) Hz lost audio", file: file, line: line)
        // The middle of where the final sound should be, clear of the filter's edges.
        let tail = samples.suffix(Int(16_000 * 0.05)).dropLast(Int(16_000 * 0.01))
        XCTAssertEqual(
            rms(tail), 0.25 / Float(2).squareRoot(), accuracy: 0.03, "\(Int(inputRate)) Hz cut the ending",
            file: file, line: line)
    }

    func testSpeculativeHitHistoryRecordsWhatTheRecognizerHeard() throws {
        let spec = SpeculationBox.Result(
            take: 1, loudEndAtSpec: 4.0, coveredEndSeconds: 4.13, raw: "Give me more ten.",
            text: "Give me more ten.", ms: 222, asrMs: 61)
        let timeline = Recorder.CaptureTimeline(
            totalSeconds: 4.2, loudEndSeconds: 4.0, heard: true, noiseFloorReady: true)
        let telemetry = SpeculationBox.telemetry(
            for: spec, timeline: timeline, joined: false, model: "fluid-speech-pro",
            silenceAtKeyUpMs: 180, captureLagMs: 12.34, handsFree: false, lowLatencyAudio: false)

        // Key-up waited for nothing; the work was done earlier and is recorded as such.
        XCTAssertEqual(telemetry.path, "speculative_hit")
        XCTAssertEqual(telemetry.tailMs, 0)
        XCTAssertEqual(telemetry.asrMs, 0)
        XCTAssertEqual(telemetry.formatMs, 0)
        XCTAssertEqual(telemetry.speculateMs, 222)
        XCTAssertEqual(telemetry.speculateAsrMs, 61)
        XCTAssertEqual(try XCTUnwrap(telemetry.speculateUncoveredMs), 70, accuracy: 0.001)
        XCTAssertEqual(
            SpeculationBox.telemetry(
                for: spec, timeline: timeline, joined: true, model: "m", silenceAtKeyUpMs: nil,
                captureLagMs: nil, handsFree: false, lowLatencyAudio: false
            ).path, "speculative_join")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("yap-spec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.jsonl")

        // Formatting left the recognizer's words alone, so `raw` is left out: a missing `raw`
        // means "the same as text", on a speculative hit as on any other path.
        History.append(
            text: spec.text, raw: spec.raw, audioSeconds: 4.2, transcribeMs: 0, delivery: "pasted",
            telemetry: telemetry, to: url)
        // Formatting changed them, so both are kept.
        History.append(
            text: "Give me more 10.", raw: spec.raw, audioSeconds: 4.2, transcribeMs: 0, delivery: "pasted",
            telemetry: telemetry, to: url)

        let entries = History.entries(from: url)
        XCTAssertEqual(entries.count, 2)
        let changed = entries[0]
        let unchanged = entries[1]
        XCTAssertNil(unchanged.raw)
        XCTAssertEqual(changed.raw, "Give me more ten.")
        XCTAssertEqual(unchanged.path, "speculative_hit")
        XCTAssertEqual(unchanged.speculateMs, 222)
        XCTAssertEqual(unchanged.speculateAsrMs, 61)
        XCTAssertEqual(unchanged.speculateUncoveredMs, 70)
        XCTAssertEqual(unchanged.captureLagMs, 12.3)
        XCTAssertEqual(unchanged.formatMs, 0)
    }

    func testPolishTimeIsKeptApartFromRecognitionTime() {
        let box = SpeculationBox()
        box.recordPendingASR(take: 5, loudEnd: 2, coveredEnd: 2.07, raw: "Ship it.", screenVersion: 1)
        box.storePolish(
            take: 5, loudEnd: 2, coveredEnd: 2.07, raw: "Ship it.", text: "Ship it.", ms: 58, asrMs: 17,
            screenVersion: 1)
        XCTAssertEqual(box.result(take: 5)?.ms, 58)
        XCTAssertEqual(box.result(take: 5)?.asrMs, 17)
    }

    /// Row 1064 had no `raw`, so the text the recognizer produced was the text that was pasted.
    /// This pins the other half: nothing after the recognizer turns "ten" into "time", with or
    /// without number formatting, and even with "more time" on screen to snap to.
    func testNothingAfterTheRecognizerTurnsTenIntoTime() {
        let screen = ScreenVocabulary(
            texts: ["All of these are also bad. Give me more time.", "I said give more time. I mean"],
            always: [], supportsInlineCode: false)
        for heard in ["All of these are also bad. Give me more ten.", "All of these are also bad. Give me more 10."] {
            for itn in [false, true] {
                for vocabulary in [nil, screen] {
                    let text = Dictation.text(from: heard, format: true, screen: vocabulary, learned: .empty, itn: itn)
                    let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
                    XCTAssertFalse(words.contains("time"), "\"\(heard)\" became \"\(text)\"")
                    XCTAssertTrue(words.contains("ten") || words.contains("10"), "\"\(heard)\" became \"\(text)\"")
                }
            }
        }
        // Local polish may not swap the number for a likelier word either.
        if case .accept = DictationRewriter.validate(
            input: "All of these are also bad. Give me more 10.",
            output: "All of these are also bad. Give me more time.")
        {
            XCTFail("Polish must not replace a number with another word")
        }
    }
}
