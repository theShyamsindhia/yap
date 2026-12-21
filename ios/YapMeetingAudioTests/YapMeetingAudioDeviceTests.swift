import AVFoundation
import XCTest
import YapCore

/// The real recorder and the real player, on a Simulator: a meeting's audio written with
/// `AVAudioFile`, how the files are protected, played with `AVAudioPlayer`, stopped by
/// Privacy Lock and deleted. `YapCoreTests` has the rules; this has what carries them out.
///
/// Run with `run-on-simulator.sh`, which gives the process a home folder of its own.
@MainActor
final class YapMeetingAudioDeviceTests: XCTestCase {
    private let recorder = YapMeetingAudioRecorder.shared

    override func setUp() async throws {
        // Never on the files of a Yap that is installed.
        let home = try XCTUnwrap(ProcessInfo.processInfo.environment["YAP_MEETING_AUDIO_TESTS_HOME"])
        let directory = try XCTUnwrap(YapMeetingAudioRecorder.store?.directory.path)
        guard directory.hasPrefix(home) else {
            XCTFail("the audio would be kept in \(directory)")
            throw XCTSkip("not in the test's own home folder")
        }
    }

    override func tearDown() async throws {
        recorder.removeAll()
        recorder.waitForFiles()
    }

    /// A tone, handed over in buffers as the microphone's audio is.
    private func feed(_ meeting: UUID, seconds: Double) {
        let samples = (0..<Int(YapMeetingAudioFiles.sampleRate / 10)).map { index in
            Float(sin(2 * .pi * 220 * Double(index) / YapMeetingAudioFiles.sampleRate) * 0.1)
        }
        for _ in 0..<Int(seconds * 10) {
            samples.withUnsafeBufferPointer { recorder.append($0, meeting: meeting) }
        }
    }

    private func keepAudio(seconds: Double) throws -> (meeting: UUID, startedAt: Date) {
        let meeting = UUID()
        recorder.begin(meeting: meeting)
        feed(meeting, seconds: seconds)
        recorder.end(meeting: meeting)
        recorder.waitForFiles()
        let stored = try XCTUnwrap(YapMeetingAudioRecorder.stored(for: meeting))
        return (meeting, try XCTUnwrap(stored.timeline.segments.first?.startedAt))
    }

    private func exists(_ meeting: UUID) throws -> (audio: Bool, timeline: Bool) {
        let store = try XCTUnwrap(YapMeetingAudioRecorder.store)
        return (
            FileManager.default.fileExists(atPath: store.audioURL(for: meeting).path),
            FileManager.default.fileExists(atPath: store.timelineURL(for: meeting).path)
        )
    }

    func testARecordedMeetingsFilesAreProtected() throws {
        let meeting = UUID()
        recorder.begin(meeting: meeting)
        recorder.waitForFiles()
        let store = try XCTUnwrap(YapMeetingAudioRecorder.store)
        func protection(_ url: URL) throws -> URLFileProtection? {
            // A fresh URL: one that has been asked keeps its answer.
            try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileProtectionKey]).fileProtection
        }
        // As soon as the file is there, with nothing in it yet. A Simulator tells no
        // protection of a folder: `YapHardwareDeckTests` looks at that, on a Mac.
        XCTAssertEqual(try protection(store.audioURL(for: meeting)), .completeUntilFirstUserAuthentication)
        feed(meeting, seconds: 2)
        recorder.end(meeting: meeting)
        recorder.waitForFiles()
        XCTAssertEqual(try protection(store.audioURL(for: meeting)), .completeUntilFirstUserAuthentication)
        XCTAssertEqual(try protection(store.timelineURL(for: meeting)), .completeUntilFirstUserAuthentication)
    }

    func testPrivacyLockStopsTheMeetingThatIsPlayingAndNothingPlaysUntilItIsOff() async throws {
        let kept = try keepAudio(seconds: 6)
        let gate = YapMeetingPlaybackGate(isLocked: false)
        let player = YapMeetingPlayback(gate: gate)
        player.load(meeting: kept.meeting, startedAt: kept.startedAt, span: 6)
        XCTAssertTrue(player.hasAudio)
        player.play()
        XCTAssertTrue(player.isPlaying)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertTrue(player.isPlaying)
        XCTAssertGreaterThan(player.position, 0.2, "the audio is really being played")

        gate.setLocked(true)
        // At once: nothing is waited for.
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.hasAudio)
        XCTAssertEqual(player.position, 0)
        XCTAssertEqual(player.duration, 0)

        // Neither Play, nor loading it again and then Play.
        player.play()
        XCTAssertFalse(player.isPlaying)
        player.load(meeting: kept.meeting, startedAt: kept.startedAt, span: 6)
        XCTAssertFalse(player.hasAudio)
        player.toggle()
        XCTAssertFalse(player.isPlaying)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(player.position, 0)
        // The lock hides. It does not delete.
        XCTAssertTrue(try exists(kept.meeting) == (true, true))

        gate.setLocked(false)
        XCTAssertFalse(player.isPlaying)
        player.load(meeting: kept.meeting, startedAt: kept.startedAt, span: 6)
        XCTAssertTrue(player.hasAudio)
        player.play()
        XCTAssertTrue(player.isPlaying)
        player.stop()
    }

    func testDeletingAMeetingDeletesItsAudioAndItsTimeline() throws {
        let one = try keepAudio(seconds: 1).meeting
        let other = try keepAudio(seconds: 1).meeting
        XCTAssertTrue(try exists(one) == (true, true))
        recorder.remove(meeting: one)
        recorder.waitForFiles()
        XCTAssertTrue(try exists(one) == (false, false))
        XCTAssertTrue(try exists(other) == (true, true))
    }

    func testClearingEverythingDeletesWhatIsBeingRecordedAsWell() throws {
        let saved = try keepAudio(seconds: 1).meeting
        let live = UUID()
        recorder.begin(meeting: live)
        feed(live, seconds: 5)
        recorder.removeAll()
        recorder.waitForFiles()
        XCTAssertTrue(try exists(saved) == (false, false))
        // The recording goes on, with nothing in it of what was cleared.
        feed(live, seconds: 1)
        recorder.end(meeting: live)
        recorder.waitForFiles()
        let stored = try XCTUnwrap(YapMeetingAudioRecorder.stored(for: live))
        XCTAssertEqual(stored.timeline.duration, 1, accuracy: 0.05)
        XCTAssertEqual(try AVAudioPlayer(contentsOf: stored.url).duration, 1, accuracy: 0.2)
    }
}
