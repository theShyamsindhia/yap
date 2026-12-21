import AVFoundation
import Foundation
import XCTest
@testable import yap_helper

/// Dictation clips: written after the fact, linked from history, gone after a day, and gone
/// whenever the history line that names them goes.
final class DictationAudioStoreTests: XCTestCase {
    private var root: URL!
    private var historyURL: URL!
    private var clips: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("yap-clips-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        historyURL = root.appendingPathComponent("history.jsonl")
        clips = DictationAudioStore.directory(forHistory: historyURL)
    }

    override func tearDown() {
        DictationAudioStore.waitUntilIdle()
        try? FileManager.default.removeItem(at: root)
    }

    private func speech(seconds: Double, rate: Double = 16_000) -> [Float] {
        (0..<Int(seconds * rate)).map { 0.2 * sin(2 * .pi * 180 * Float($0) / Float(rate)) }
    }

    private func mode(_ url: URL) -> Int? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber)?.intValue
    }

    private func clipFiles() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: clips.path)) ?? []).sorted()
    }

    private func record(_ text: String, audio: DictationAudioStore.Audio?, keepsHistory: Bool = true) -> String? {
        History.record(
            keepsHistory: keepsHistory, text: text, raw: text, audioSeconds: 1, transcribeMs: 10,
            delivery: "pasted", audio: audio.map { clip in { clip } }, to: historyURL)
    }

    /// Writes a stand-in clip of `bytes` bytes last modified `age` seconds before `now`.
    @discardableResult
    private func plant(_ name: String, age: TimeInterval, bytes: Int = 64, now: Date) throws -> URL {
        try FileManager.default.createDirectory(at: clips, withIntermediateDirectories: true)
        let url = clips.appendingPathComponent(name)
        try Data(count: bytes).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    func testClipIsWrittenInTheBackgroundAndLinkedFromItsHistoryLine() throws {
        // The recorder's own segments, as a take hands them over: resampled on the store's queue.
        let at = record("Give me more ten.", audio: .segments([(speech(seconds: 4, rate: 48_000), 48_000)]))
        XCTAssertNotNil(at)
        DictationAudioStore.waitUntilIdle()

        let entry = try XCTUnwrap(History.entries(from: historyURL).first)
        XCTAssertEqual(entry.at, at)
        let name = try XCTUnwrap(entry.audioFile)
        XCTAssertTrue(DictationAudioStore.isSafeFilename(name))
        let url = try XCTUnwrap(DictationAudioStore.existingURL(forFile: name, historyURL: historyURL))
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "dictation-audio")
        XCTAssertEqual(clipFiles(), [name], "Exactly the linked clip, with no temporary file left behind")
        XCTAssertEqual(mode(clips), 0o700)
        XCTAssertEqual(mode(url), 0o600)

        // It plays back as the four seconds of 16 kHz mono audio that were dictated.
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.fileFormat.sampleRate, 16_000)
        XCTAssertEqual(file.fileFormat.channelCount, 1)
        XCTAssertEqual(Double(file.length) / 16_000, 4.0, accuracy: 0.15)
        if name.hasSuffix(".m4a") {
            // The container costs about 25 KB whatever the length, so compare on a real take.
            let size = try XCTUnwrap((try FileManager.default.attributesOfItem(atPath: url.path))[.size] as? NSNumber)
            XCTAssertLessThan(size.intValue, 64_000, "AAC should be under half the 128 KB of PCM")
        }
    }

    func testSamplesAlreadyAt16kAreSavedAsGiven() throws {
        _ = record("Short one.", audio: .samples16k(speech(seconds: 0.5)))
        DictationAudioStore.waitUntilIdle()
        let name = try XCTUnwrap(History.entries(from: historyURL).first?.audioFile)
        let url = try XCTUnwrap(DictationAudioStore.existingURL(forFile: name, historyURL: historyURL))
        XCTAssertEqual(Double(try AVAudioFile(forReading: url).length) / 16_000, 0.5, accuracy: 0.15)
    }

    func testNoAudioIsKeptWhenHistoryIsOff() {
        var asked = false
        let at = History.record(
            keepsHistory: false, text: "Private.", raw: "Private.", audioSeconds: 1, transcribeMs: 10,
            delivery: "pasted",
            audio: {
                asked = true
                return .samples16k(self.speech(seconds: 1))
            }, to: historyURL)
        DictationAudioStore.waitUntilIdle()

        XCTAssertNil(at)
        XCTAssertFalse(asked, "The audio must not even be read when nothing will be kept")
        XCTAssertFalse(FileManager.default.fileExists(atPath: historyURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: clips.path))
    }

    func testNoAudioIsKeptUnderPrivacyMute() throws {
        XCTAssertTrue(DictationAudioStore.keepsClips(privacyMuted: false))
        XCTAssertFalse(DictationAudioStore.keepsClips(privacyMuted: true))

        // What a muted take does: the transcript is still history, the audio is not offered.
        let clip: () -> DictationAudioStore.Audio? = { .samples16k(self.speech(seconds: 1)) }
        History.record(
            keepsHistory: true, text: "Said while muted.", raw: nil, audioSeconds: 1, transcribeMs: 10,
            delivery: "pasted", audio: DictationAudioStore.keepsClips(privacyMuted: true) ? clip : nil,
            to: historyURL)
        DictationAudioStore.waitUntilIdle()
        let entry = try XCTUnwrap(History.entries(from: historyURL).first)
        XCTAssertEqual(entry.text, "Said while muted.")
        XCTAssertNil(entry.audioFile)
        XCTAssertEqual(clipFiles(), [])
    }

    func testTakeWithoutAudioGetsALineAndNoLink() throws {
        _ = record("No audio.", audio: nil)
        _ = record("Empty audio.", audio: .segments([([], 48_000)]))
        DictationAudioStore.waitUntilIdle()
        let entries = History.entries(from: historyURL)
        XCTAssertEqual(entries.count, 2)
        XCTAssertTrue(entries.allSatisfy { $0.audioFile == nil })
        XCTAssertEqual(clipFiles(), [])
    }

    func testWAVIsWrittenWhenAACIsNotAndTheLineFollowsTheRealName() throws {
        // A `.wav` name skips the AAC encoder, which is the path a failed encode falls back to.
        let samples = speech(seconds: 0.25)
        try FileManager.default.createDirectory(at: clips, withIntermediateDirectories: true)
        XCTAssertEqual(DictationAudioStore.write(samples, named: "fallback.wav", in: clips), "fallback.wav")
        let url = clips.appendingPathComponent("fallback.wav")
        XCTAssertEqual(mode(url), 0o600)
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.fileFormat.sampleRate, 16_000)
        XCTAssertEqual(Int(file.length), samples.count)
        XCTAssertEqual(DictationAudioStore.wavData(samples).count, 44 + samples.count * 2)
        XCTAssertNil(DictationAudioStore.write([], named: "empty.wav", in: clips), "Nothing to save")

        // The line was written naming an `.m4a`; it is pointed at what was really saved.
        let at = History.append(
            text: "Fallback.", raw: nil, audioSeconds: 0.25, transcribeMs: 1, delivery: "pasted",
            audioFile: "fallback.m4a", to: historyURL)
        History.setAudioFile("fallback.wav", at: at, text: "Fallback.", in: historyURL)
        XCTAssertEqual(History.entries(from: historyURL).first?.audioFile, "fallback.wav")
        // And when no clip could be written at all, the link is dropped rather than left dangling.
        History.setAudioFile(nil, at: at, text: "Fallback.", in: historyURL)
        XCTAssertNil(History.entries(from: historyURL).first?.audioFile)
        XCTAssertEqual(History.entries(from: historyURL).first?.text, "Fallback.")
    }

    func testClipsOlderThanADayArePrunedAndNewerOnesKept() throws {
        XCTAssertEqual(DictationAudioStore.retentionSeconds, 86_400)
        let now = Date()
        let expired = try plant("expired.m4a", age: 86_400 + 60, now: now)
        let expiredWav = try plant("expired-too.wav", age: 3 * 86_400, now: now)
        let recent = try plant("recent.m4a", age: 86_400 - 60, now: now)
        let fresh = try plant("fresh.m4a", age: 5, now: now)
        // Only clips are ever pruned, however old anything else in the folder is.
        let stranger = try plant("notes.txt", age: 10 * 86_400, now: now)

        XCTAssertEqual(DictationAudioStore.prune(in: clips, now: now), 2)
        let fm = FileManager.default
        XCTAssertFalse(fm.fileExists(atPath: expired.path))
        XCTAssertFalse(fm.fileExists(atPath: expiredWav.path))
        XCTAssertTrue(fm.fileExists(atPath: recent.path))
        XCTAssertTrue(fm.fileExists(atPath: fresh.path))
        XCTAssertTrue(fm.fileExists(atPath: stranger.path))
        XCTAssertEqual(DictationAudioStore.prune(in: clips, now: now), 0, "Nothing left to prune")
        XCTAssertEqual(DictationAudioStore.prune(in: root.appendingPathComponent("missing"), now: now), 0)
    }

    func testPartialClipLeftByACrashIsCleared() throws {
        // What an interrupted encode leaves: audio under a hidden name no history line links to.
        let now = Date()
        let abandoned = try plant(".3f2a.m4a.1b2c3d4e.tmp.m4a", age: 3600, now: now)
        let inProgress = try plant(".9c1d.m4a.5e6f7a8b.tmp.m4a", age: 5, now: now)
        let otherHidden = try plant(".DS_Store", age: 30 * 86_400, now: now)
        XCTAssertTrue(DictationAudioStore.isPartialClip(abandoned.lastPathComponent))
        XCTAssertFalse(DictationAudioStore.isPartialClip("clip.m4a"))
        XCTAssertFalse(DictationAudioStore.isPartialClip(".DS_Store"))

        XCTAssertEqual(DictationAudioStore.prune(in: clips, now: now), 1)
        let fm = FileManager.default
        XCTAssertFalse(fm.fileExists(atPath: abandoned.path))
        XCTAssertTrue(fm.fileExists(atPath: inProgress.path), "An encode still running is left alone")
        XCTAssertTrue(fm.fileExists(atPath: otherHidden.path))
    }

    func testOldestClipsGoFirstWhenTheFolderOutgrowsItsCap() throws {
        let now = Date()
        let oldest = try plant("a.m4a", age: 3000, bytes: 1000, now: now)
        let middle = try plant("b.m4a", age: 2000, bytes: 1000, now: now)
        let newest = try plant("c.m4a", age: 1000, bytes: 1000, now: now)

        XCTAssertEqual(DictationAudioStore.prune(in: clips, now: now, maxBytes: 2500), 1)
        let fm = FileManager.default
        XCTAssertFalse(fm.fileExists(atPath: oldest.path))
        XCTAssertTrue(fm.fileExists(atPath: middle.path))
        XCTAssertTrue(fm.fileExists(atPath: newest.path))
        XCTAssertEqual(DictationAudioStore.maxTotalBytes, 250 * 1024 * 1024)
    }

    func testPruningAfterWritesIsThrottled() throws {
        let now = Date()
        let first = try plant("first.m4a", age: 2 * 86_400, now: now)
        XCTAssertTrue(DictationAudioStore.pruneIfDue(in: clips, now: now))
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))

        // A minute later another expired clip is there, and the folder is not scanned again yet.
        let second = try plant("second.m4a", age: 2 * 86_400, now: now)
        XCTAssertFalse(DictationAudioStore.pruneIfDue(in: clips, now: now.addingTimeInterval(60)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
        XCTAssertTrue(
            DictationAudioStore.pruneIfDue(
                in: clips, now: now.addingTimeInterval(DictationAudioStore.pruneInterval + 1)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
    }

    func testDeletingAHistoryLineDeletesItsClipAndNoOther() throws {
        _ = record("Keep this one.", audio: .samples16k(speech(seconds: 0.3)))
        _ = record("Delete this one.", audio: .samples16k(speech(seconds: 0.3)))
        DictationAudioStore.waitUntilIdle()
        let entries = History.entries(from: historyURL)
        let doomed = try XCTUnwrap(entries.first { $0.text == "Delete this one." })
        let kept = try XCTUnwrap(entries.first { $0.text == "Keep this one." })
        let doomedClip = try XCTUnwrap(DictationAudioStore.existingURL(forFile: doomed.audioFile, historyURL: historyURL))
        XCTAssertEqual(clipFiles().count, 2)

        History.delete(doomed, at: historyURL)

        XCTAssertFalse(FileManager.default.fileExists(atPath: doomedClip.path))
        XCTAssertEqual(History.entries(from: historyURL).map(\.text), ["Keep this one."])
        XCTAssertNotNil(DictationAudioStore.existingURL(forFile: kept.audioFile, historyURL: historyURL))
        XCTAssertEqual(clipFiles(), [try XCTUnwrap(kept.audioFile)])
    }

    func testDeletingRightAfterDictatingLeavesNoClipBehind() throws {
        // Deleted while its clip may still be encoding: the removal waits for the write.
        _ = record("Gone at once.", audio: .segments([(speech(seconds: 3, rate: 48_000), 48_000)]))
        let entry = try XCTUnwrap(History.entries(from: historyURL).first)
        XCTAssertNotNil(entry.audioFile)
        History.delete(entry, at: historyURL)
        DictationAudioStore.waitUntilIdle()
        XCTAssertEqual(clipFiles(), [])
        XCTAssertEqual(History.entries(from: historyURL).count, 0)
    }

    func testClearingHistoryRemovesEveryClip() throws {
        _ = record("One.", audio: .samples16k(speech(seconds: 0.3)))
        _ = record("Two.", audio: .samples16k(speech(seconds: 0.3)))
        // Cleared while the second clip may still be encoding.
        _ = record("Three.", audio: .segments([(speech(seconds: 3, rate: 48_000), 48_000)]))
        History.clear(at: historyURL)
        DictationAudioStore.waitUntilIdle()

        XCTAssertFalse(FileManager.default.fileExists(atPath: historyURL.path))
        XCTAssertEqual(clipFiles(), [])
        XCTAssertEqual(History.entries(from: historyURL).count, 0)
    }

    func testAudioFileIsNeverTreatedAsAPath() throws {
        let unsafe = [
            "../history.jsonl", "../victim.m4a", "..", ".", "", "/etc/passwd", "sub/clip.m4a", "sub\\clip.m4a",
            ".hidden.m4a", "clip.m4a/..", "clip.txt", "clip", "clip.m4a.wav", "clip..m4a", "~clip.m4a",
            "clip name.m4a", "clip\u{0}.m4a", "clíp.m4a", "clip.M4A", String(repeating: "a", count: 65) + ".m4a",
        ]
        for name in unsafe {
            XCTAssertFalse(DictationAudioStore.isSafeFilename(name), "\(name.debugDescription) should be refused")
            XCTAssertNil(DictationAudioStore.url(forFile: name, historyURL: historyURL))
            XCTAssertNil(DictationAudioStore.existingURL(forFile: name, historyURL: historyURL))
        }
        XCTAssertNil(DictationAudioStore.url(forFile: nil, historyURL: historyURL))
        for name in ["clip.m4a", "clip.wav", "A-b_9.m4a", DictationAudioStore.newFilename()] {
            XCTAssertTrue(DictationAudioStore.isSafeFilename(name), name)
            XCTAssertEqual(
                DictationAudioStore.url(forFile: name, historyURL: historyURL)?.deletingLastPathComponent().path,
                clips.path)
        }

        // A file outside the clips folder that a hand-edited line tries to reach.
        let victim = root.appendingPathComponent("victim.m4a")
        try Data("keep me".utf8).write(to: victim)
        try FileManager.default.createDirectory(at: clips, withIntermediateDirectories: true)

        // Writing: an unsafe name is never recorded, and never written to.
        History.append(
            text: "Unsafe.", raw: nil, audioSeconds: 1, transcribeMs: 1, delivery: "pasted",
            audioFile: "../victim.m4a", to: historyURL)
        XCTAssertNil(History.entries(from: historyURL).first?.audioFile)
        XCTAssertNil(DictationAudioStore.write(speech(seconds: 0.1), named: "../victim.m4a", in: clips))
        let refused = expectation(description: "an unsafe name is refused without writing")
        DictationAudioStore.save(.samples16k(speech(seconds: 0.1)), named: "../victim.m4a", historyURL: historyURL) {
            XCTAssertNil($0)
            refused.fulfill()
        }
        wait(for: [refused], timeout: 5)
        DictationAudioStore.waitUntilIdle()

        // Deleting: a line that names a path outside the folder takes nothing with it.
        let line = #"{"at":"2026-12-21T10:00:00Z","audioFile":"../victim.m4a","delivery":"pasted","text":"Edited by hand."}"#
        try Data((line + "\n").utf8).write(to: historyURL)
        let planted = try XCTUnwrap(History.entries(from: historyURL).first)
        XCTAssertEqual(planted.audioFile, "../victim.m4a")
        DictationAudioStore.remove(file: planted.audioFile, historyURL: historyURL)
        History.delete(planted, at: historyURL)
        XCTAssertEqual(History.entries(from: historyURL).count, 0)
        XCTAssertEqual(try Data(contentsOf: victim), Data("keep me".utf8))
    }

    func testHistoryWrittenBeforeClipsStillDecodes() throws {
        let old = #"{"at":"2026-12-01T10:00:00Z","audioSeconds":2.5,"delivery":"pasted","text":"From an older Yap.","transcribeMs":40}"#
        try Data((old + "\n").utf8).write(to: historyURL)
        let entry = try XCTUnwrap(History.entries(from: historyURL).first)
        XCTAssertEqual(entry.text, "From an older Yap.")
        XCTAssertNil(entry.audioFile)
        XCTAssertNil(entry.captureLagMs)
        // Mood and speaker tags are added to a line later; the link must survive that rewrite.
        _ = record("Tagged later.", audio: .samples16k(speech(seconds: 0.3)))
        DictationAudioStore.waitUntilIdle()
        let fresh = try XCTUnwrap(History.entries(from: historyURL).first)
        History.updateTags(at: fresh.at, text: fresh.text, emotion: "calm", score: 0.9, in: historyURL)
        let tagged = try XCTUnwrap(History.entries(from: historyURL).first)
        XCTAssertEqual(tagged.emotion, "calm")
        XCTAssertEqual(tagged.audioFile, fresh.audioFile)
        XCTAssertNotNil(tagged.audioFile)
    }
}
