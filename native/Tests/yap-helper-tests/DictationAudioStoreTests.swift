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
        if let outside { try? FileManager.default.removeItem(at: outside) }
    }

    /// A folder outside the clips folder, holding a file that must survive whatever is done
    /// through a link to it.
    private var outside: URL?

    private func makeOutside(holding name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("yap-outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        outside = folder
        let file = folder.appendingPathComponent(name)
        try DictationAudioStore.wavData(speech(seconds: 0.2)).write(to: file)
        return file
    }

    /// Runs `body` as an app launched from the Finder would: files it creates are readable by
    /// everyone unless the code says otherwise. (An agent's shell hides that with umask 077.)
    private func withOrdinaryUmask<T>(_ body: () throws -> T) rethrows -> T {
        let previous = umask(0o022)
        defer { umask(previous) }
        return try body()
    }

    /// Every file in the clips folder, hidden ones included, while `condition` is false.
    /// Returns the modes of the partial clips seen on the way.
    private func watchPartialClips(until condition: () -> Bool, timeout: TimeInterval = 20) -> [Int] {
        var modes: [Int] = []
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            for name in clipFiles() where DictationAudioStore.isPartialClip(name) {
                if let mode = mode(clips.appendingPathComponent(name)) { modes.append(mode) }
            }
            usleep(500)
        }
        return modes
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

    func testNoAudioIsKeptUnderPrivacyMuteOrWhileAmbientIsEncrypted() throws {
        let keeps = DictationAudioStore.keepsClips
        XCTAssertTrue(keeps(true, false, false))
        XCTAssertFalse(keeps(false, false, false), "History off")
        XCTAssertFalse(keeps(true, true, false), "Privacy Mute")
        XCTAssertFalse(keeps(true, false, true), "Ambient encrypted with the Secure Enclave")
        XCTAssertFalse(keeps(true, true, true))

        // What such a take does: the transcript is still history, the audio is not offered.
        let clip: () -> DictationAudioStore.Audio? = { .samples16k(self.speech(seconds: 1)) }
        for (text, muted, encrypted) in [("Said while muted.", true, false), ("Said with the vault on.", false, true)] {
            let kept = DictationAudioStore.keepsClips(history: true, privacyMuted: muted, vaultEncrypts: encrypted)
            History.record(
                keepsHistory: true, text: text, raw: nil, audioSeconds: 1, transcribeMs: 10,
                delivery: "pasted", audio: kept ? clip : nil, to: historyURL)
        }
        DictationAudioStore.waitUntilIdle()
        let entries = History.entries(from: historyURL)
        XCTAssertEqual(Set(entries.map(\.text)), ["Said while muted.", "Said with the vault on."])
        XCTAssertTrue(entries.allSatisfy { $0.audioFile == nil })
        XCTAssertFalse(FileManager.default.fileExists(atPath: clips.path))
    }

    // MARK: - Clips that stop being wanted while they are encoded

    func testTurningHistoryOffDropsAClipThatIsStillBeingEncoded() throws {
        // Ten minutes of audio takes the encoder long enough to be caught in the act.
        _ = record("Dictated just before history went off.", audio: .samples16k(speech(seconds: 600)))
        _ = watchPartialClips(until: { !self.clipFiles().isEmpty })
        XCTAssertFalse(clipFiles().isEmpty, "The encode never started")
        XCTAssertEqual(clipFiles().filter { !DictationAudioStore.isPartialClip($0) }, [], "Still being encoded")

        // What `applyConfig` does when the History toggle goes off.
        DictationAudioStore.retentionChanged(
            from: DictationAudioStore.keepsClips(history: true, privacyMuted: false, vaultEncrypts: false),
            to: DictationAudioStore.keepsClips(history: false, privacyMuted: false, vaultEncrypts: false))
        DictationAudioStore.waitUntilIdle()

        XCTAssertEqual(clipFiles(), [], "Neither the clip nor a partial file is left")
        let entry = try XCTUnwrap(History.entries(from: historyURL).first)
        XCTAssertEqual(entry.text, "Dictated just before history went off.")
        XCTAssertNil(entry.audioFile, "The line no longer names a clip that was never written")
    }

    func testClipsStillWaitingAreDroppedAndLaterOnesAreKept() throws {
        // Three clips asked for while history was on, held in the queue behind one that is
        // already saved and is not letting go yet.
        let saved = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        DictationAudioStore.save(.samples16k(speech(seconds: 0.3)), named: "earlier.wav", historyURL: historyURL) { _ in
            saved.signal()
            release.wait()
        }
        // On a busy Mac the queue may not have started yet, and the change below would drop it.
        XCTAssertEqual(saved.wait(timeout: .now() + 60), .success)
        for i in 1...3 { _ = record("Waiting \(i).", audio: .samples16k(speech(seconds: 0.5))) }
        DictationAudioStore.retentionChanged(from: true, to: false)
        release.signal()
        DictationAudioStore.waitUntilIdle()
        XCTAssertEqual(clipFiles(), ["earlier.wav"], "What was saved before the change stays; nothing after it")
        XCTAssertEqual(History.entries(from: historyURL).count, 3)
        XCTAssertTrue(History.entries(from: historyURL).allSatisfy { $0.audioFile == nil })
        DictationAudioStore.remove(file: "earlier.wav", historyURL: historyURL)

        // Nothing is dropped by a change that does not stop clips being kept.
        DictationAudioStore.retentionChanged(from: false, to: true)
        _ = record("History is back on.", audio: .samples16k(speech(seconds: 0.3)))
        DictationAudioStore.retentionChanged(from: true, to: true)
        DictationAudioStore.retentionChanged(from: false, to: false)
        DictationAudioStore.waitUntilIdle()
        let kept = try XCTUnwrap(History.entries(from: historyURL).first { $0.text == "History is back on." })
        XCTAssertEqual(clipFiles(), [try XCTUnwrap(kept.audioFile)])
    }

    func testClipUnwantedByTheTimeItIsEncodedLeavesNothing() throws {
        // Wanted when the work starts, not when it ends: the check that guards the final name.
        for name in ["late.m4a", "late.wav"] {
            var asked = 0
            let saved = DictationAudioStore.write(speech(seconds: 0.5), named: name, in: clips, isWanted: {
                asked += 1
                return asked == 1
            })
            XCTAssertNil(saved)
            XCTAssertEqual(asked, 2, "Asked before encoding and again before the clip gets its name")
            XCTAssertEqual(clipFiles(), [])
        }
        var asked = false
        let unmade = root.appendingPathComponent("unmade")
        XCTAssertNil(
            DictationAudioStore.write(speech(seconds: 0.5), named: "never.m4a", in: unmade, isWanted: {
                asked = true
                return false
            }))
        XCTAssertTrue(asked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: unmade.path), "Not even the folder is made")
    }

    // MARK: - Permissions

    func testClipIsPrivateFromTheMomentItsFileExists() throws {
        try withOrdinaryUmask {
            XCTAssertEqual(umask(0o022), 0o022)
            // AAC, watched while it is encoded.
            _ = record("A long one.", audio: .samples16k(speech(seconds: 600)))
            var name: String?
            let partialModes = watchPartialClips(until: {
                name = History.entries(from: self.historyURL).first?.audioFile
                return name.map { self.clipFiles().contains($0) } ?? true
            })
            DictationAudioStore.waitUntilIdle()
            XCTAssertFalse(partialModes.isEmpty, "The partial clip was never seen")
            XCTAssertEqual(Set(partialModes), [0o600], "A partial clip was readable by others")
            let clip = try XCTUnwrap(DictationAudioStore.existingURL(forFile: name, historyURL: historyURL))
            XCTAssertEqual(mode(clip), 0o600)
            XCTAssertEqual(mode(clips), 0o700)

            // The WAV fallback, in a folder that was left open to everyone.
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: clips.path)
            XCTAssertEqual(DictationAudioStore.write(speech(seconds: 1), named: "plain.wav", in: clips), "plain.wav")
            XCTAssertEqual(mode(clips.appendingPathComponent("plain.wav")), 0o600)
            XCTAssertEqual(mode(clips), 0o700, "An existing folder is tightened before audio goes in")
            XCTAssertEqual(clipFiles().filter(DictationAudioStore.isPartialClip), [])
        }
    }

    // MARK: - Encoding into an open file

    /// An empty file in the clips folder, open the way the store opens one.
    private func openNew(_ name: String, _ access: Int32 = O_RDWR) throws -> Int32 {
        try FileManager.default.createDirectory(at: clips, withIntermediateDirectories: true)
        let fd = open(clips.appendingPathComponent(name).path, access | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        return try XCTUnwrap(fd >= 0 ? fd : nil)
    }

    /// Files under this test's folder that the process still has open.
    private func openFiles() -> [String] {
        (0..<getdtablesize()).compactMap { fd in
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(fd, F_GETPATH, &path) == 0 else { return nil }
            let name = String(cString: path)
            return name.contains(root.lastPathComponent) ? name : nil
        }
    }

    func testEncoderWritesAPlayableClipIntoTheFileItIsGiven() throws {
        try withOrdinaryUmask {
            let samples = speech(seconds: 4)
            let fd = try openNew("clip.m4a")
            var before = stat()
            XCTAssertEqual(fstat(fd, &before), 0)
            guard FileDescriptorAACEncoder.encode(samples16k: samples, to: fd) else {
                close(fd)
                throw XCTSkip("No AAC encoder here")
            }
            var after = stat()
            XCTAssertEqual(fstat(fd, &after), 0, "The file is left open for the caller")
            XCTAssertEqual(close(fd), 0)

            let url = clips.appendingPathComponent("clip.m4a")
            var named = stat()
            XCTAssertEqual(lstat(url.path, &named), 0)
            XCTAssertEqual(named.st_ino, before.st_ino, "The very file that was opened, not a replacement")
            XCTAssertEqual(mode(url), 0o600)
            XCTAssertEqual(clipFiles(), ["clip.m4a"], "No file of the encoder's own")
            XCTAssertEqual(openFiles(), [])

            // Decoded, it is the tone that went in: same length, same loudness.
            let file = try AVAudioFile(forReading: url)
            XCTAssertEqual(file.fileFormat.streamDescription.pointee.mFormatID, kAudioFormatMPEG4AAC)
            XCTAssertEqual(file.fileFormat.sampleRate, 16_000)
            XCTAssertEqual(file.fileFormat.channelCount, 1)
            let decoded = try MeetingStorageTier.decodeAudioFileTo16kMono(at: url)
            XCTAssertEqual(Double(decoded.count) / 16_000, 4.0, accuracy: 0.15)
            func rms(_ x: [Float]) -> Float { (x.reduce(0) { $0 + $1 * $1 } / Float(max(1, x.count))).squareRoot() }
            XCTAssertEqual(rms(decoded), rms(samples), accuracy: 0.02)
            // And the player History uses opens it from memory.
            XCTAssertEqual(try AVAudioPlayer(data: Data(contentsOf: url)).duration, 4.0, accuracy: 0.15)
        }
    }

    func testEncoderRefusesAFileItCannotUse() throws {
        let samples = speech(seconds: 0.5)
        let writeOnly = try openNew("write-only.m4a", O_WRONLY)
        let readOnly = open(clips.appendingPathComponent("write-only.m4a").path, O_RDONLY)
        let used = try openNew("used.m4a")
        XCTAssertEqual(write(used, "taken", 5), 5)
        let empty = try openNew("empty.m4a")
        var pipes: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&pipes), 0)
        defer { for fd in [writeOnly, readOnly, used, empty] + pipes { close(fd) } }

        for (what, fd) in [("write-only", writeOnly), ("read-only", readOnly), ("in use", used), ("pipe", pipes[1]), ("closed", -1)] {
            XCTAssertFalse(FileDescriptorAACEncoder.encode(samples16k: samples, to: fd), what)
        }
        XCTAssertFalse(FileDescriptorAACEncoder.encode(samples16k: [], to: empty), "Nothing to encode")
        XCTAssertEqual(try Data(contentsOf: clips.appendingPathComponent("used.m4a")), Data("taken".utf8))
        XCTAssertNotEqual(fcntl(empty, F_GETFD), -1, "A refused file is still the caller's")
    }

    func testEncoderReportsWritesThatStartFailingPartway() throws {
        // The descriptor is swapped for a read-only one mid-encode, so every later write fails
        // as it would on a full disk.
        let fd = try openNew("failing.m4a")
        defer { close(fd) }
        let decoy = root.appendingPathComponent("decoy")
        try Data("untouched".utf8).write(to: decoy)
        let readOnly = open(decoy.path, O_RDONLY)
        defer { close(readOnly) }
        let samples = speech(seconds: 600)
        let finished = expectation(description: "the encoder returned")
        let result = Listening()  // counts successes
        DispatchQueue.global().async {
            if FileDescriptorAACEncoder.encode(samples16k: samples, to: fd) { result.stop() }
            finished.fulfill()
        }
        var info = stat()
        let deadline = Date().addingTimeInterval(20)
        while fstat(fd, &info) == 0, info.st_size < 60_000, Date() < deadline { usleep(200) }
        XCTAssertGreaterThanOrEqual(info.st_size, 60_000, "The encode never got going")
        XCTAssertEqual(dup2(readOnly, fd), fd)
        wait(for: [finished], timeout: 60)
        XCTAssertEqual(result.stops, 0, "A clip with writes missing must not pass for a good one")
        XCTAssertEqual(try Data(contentsOf: decoy), Data("untouched".utf8))
    }

    func testEncoderCallbacksRefuseOffsetsNoFileCanHave() throws {
        let fd = try openNew("offsets.m4a")
        defer { close(fd) }
        XCTAssertEqual(write(fd, "untouched", 9), 9)
        var bytes = [UInt8](repeating: 0x41, count: 16)

        // Before the start, and ranges whose end is past the largest offset there is.
        for position in [-1, Int64.min, Int64.max, Int64.max - 15] {
            for (what, isWrite) in [("read", false), ("write", true)] {
                var io = FileDescriptorAACEncoder.IO(fd: fd)
                var actual: UInt32 = 99
                let status = isWrite
                    ? FileDescriptorAACEncoder.writeProc(&io, position, 16, &bytes, &actual)
                    : FileDescriptorAACEncoder.readProc(&io, position, 16, &bytes, &actual)
                XCTAssertEqual(status, kAudioFilePositionError, "\(what) at \(position)")
                XCTAssertEqual(actual, 0)
                XCTAssertTrue(io.failed, "Remembered, in case CoreAudio does not pass it on")
            }
        }
        for size in [-1, Int64.min] {
            var io = FileDescriptorAACEncoder.IO(fd: fd)
            XCTAssertEqual(FileDescriptorAACEncoder.setSizeProc(&io, size), kAudioFilePositionError, "size \(size)")
            XCTAssertTrue(io.failed)
        }
        XCTAssertEqual(try Data(contentsOf: clips.appendingPathComponent("offsets.m4a")), Data("untouched".utf8))

        // Ordinary offsets still work, a read that runs into the end of the file included.
        var io = FileDescriptorAACEncoder.IO(fd: fd)
        var actual: UInt32 = 0
        XCTAssertEqual(FileDescriptorAACEncoder.writeProc(&io, 9, 16, &bytes, &actual), noErr)
        XCTAssertEqual(actual, 16)
        XCTAssertEqual(FileDescriptorAACEncoder.readProc(&io, 20, 16, &bytes, &actual), noErr)
        XCTAssertEqual(actual, 5)
        XCTAssertEqual(FileDescriptorAACEncoder.setSizeProc(&io, 0), noErr)
        XCTAssertFalse(io.failed)
    }

    func testClipWhoseModeWasChangedIsNotPublished() throws {
        for changed: mode_t in [0o644, 0o640, 0o700, 0o400, 0o600] {
            let saved = DictationAudioStore.write(speech(seconds: 0.2), named: "clip.m4a", in: clips, encodeAAC: { _, file in
                XCTAssertEqual(write(file, "a clip", 6), 6)
                return fchmod(file, changed) == 0
            })
            let what = String(changed, radix: 8)
            XCTAssertEqual(saved, changed == 0o600 ? "clip.m4a" : nil, what)
            XCTAssertEqual(clipFiles(), changed == 0o600 ? ["clip.m4a"] : [], what)
        }
        XCTAssertEqual(openFiles(), [])
    }

    func testFailedEncodeLeavesNothingAndFallsBackToWAV() throws {
        let samples = speech(seconds: 0.5)
        let saved = DictationAudioStore.write(samples, named: "clip.m4a", in: clips, encodeAAC: { _, file in
            XCTAssertEqual(write(file, "half a clip", 11), 11)
            return false
        })
        XCTAssertEqual(saved, "clip.wav")
        XCTAssertEqual(clipFiles(), ["clip.wav"], "The half-written file is gone")
        XCTAssertEqual(mode(clips.appendingPathComponent("clip.wav")), 0o600)
        XCTAssertEqual(try Data(contentsOf: clips.appendingPathComponent("clip.wav")), DictationAudioStore.wavData(samples))
        XCTAssertEqual(openFiles(), [])
    }

    func testLinkPutUnderAPartialClipsNameReceivesNothing() throws {
        // The race itself: the moment the file exists, its name is made to point elsewhere.
        let target = try makeOutside(holding: "victim.m4a")
        let original = try Data(contentsOf: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
        var encoded = false
        let saved = DictationAudioStore.write(speech(seconds: 1), named: "clip.m4a", in: clips, encodeAAC: { samples, file in
            guard let staged = self.clipFiles().first(where: DictationAudioStore.isPartialClip) else { return false }
            let url = self.clips.appendingPathComponent(staged)
            XCTAssertEqual(unlink(url.path), 0)
            XCTAssertEqual(symlink(target.path, url.path), 0)
            encoded = DictationAudioStore.encodeAAC(samples, to: file)
            return true
        })
        XCTAssertTrue(encoded, "The encoder does not notice: it never looks at the name")
        XCTAssertNil(saved, "What is under the name is not the clip, so it is not published")
        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertEqual(mode(target), 0o644, "Nor is its mode changed")
        XCTAssertEqual(clipFiles(), [])
        XCTAssertEqual(openFiles(), [])
    }

    func testFolderSwappedForALinkMidEncodeReceivesNothing() throws {
        let target = try makeOutside(holding: "memo.wav")
        let folder = target.deletingLastPathComponent()
        let moved = root.appendingPathComponent("moved")
        let saved = DictationAudioStore.write(speech(seconds: 1), named: "clip.m4a", in: clips, encodeAAC: { samples, file in
            XCTAssertEqual(rename(self.clips.path, moved.path), 0)
            XCTAssertEqual(symlink(folder.path, self.clips.path), 0)
            return DictationAudioStore.encodeAAC(samples, to: file)
        })
        XCTAssertNotNil(saved)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["memo.wav"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: moved.path), [try XCTUnwrap(saved)],
                       "It stays in the folder that was opened")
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

    func testClipExactlyADayOldIsPruned() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let atTheLimit = try plant("limit.m4a", age: DictationAudioStore.retentionSeconds, now: now)
        let justUnder = try plant("under.m4a", age: DictationAudioStore.retentionSeconds - 1, now: now)
        let partialAtTheLimit = try plant(
            ".x.m4a.1b2c3d4e.tmp.m4a", age: DictationAudioStore.partialClipMaxAge, now: now)

        XCTAssertEqual(DictationAudioStore.prune(in: clips, now: now), 2)
        let fm = FileManager.default
        XCTAssertFalse(fm.fileExists(atPath: atTheLimit.path), "86,400 seconds old is a day old")
        XCTAssertTrue(fm.fileExists(atPath: justUnder.path))
        XCTAssertFalse(fm.fileExists(atPath: partialAtTheLimit.path))
    }

    func testPartialClipLeftByACrashIsCleared() throws {
        // What an interrupted encode leaves: audio under a hidden name no history line links to.
        let now = Date()
        let abandoned = try plant(".3f2a.m4a.1b2c3d4e.tmp.m4a", age: 3600, now: now)
        let abandonedWav = try plant(".3f2a.wav.1b2c3d4e.tmp.wav", age: 3600, now: now)
        let inProgress = try plant(".9c1d.m4a.5e6f7a8b.tmp.m4a", age: 5, now: now)
        let otherHidden = try plant(".DS_Store", age: 30 * 86_400, now: now)
        XCTAssertTrue(DictationAudioStore.isPartialClip(abandoned.lastPathComponent))
        XCTAssertFalse(DictationAudioStore.isPartialClip("clip.m4a"))
        XCTAssertFalse(DictationAudioStore.isPartialClip(".DS_Store"))

        XCTAssertEqual(DictationAudioStore.prune(in: clips, now: now), 2)
        let fm = FileManager.default
        XCTAssertFalse(fm.fileExists(atPath: abandoned.path))
        XCTAssertFalse(fm.fileExists(atPath: abandonedWav.path))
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

    // MARK: - Links

    func testLinkInPlaceOfAClipIsNeverFollowed() throws {
        let target = try makeOutside(holding: "someone-elses.wav")
        let original = try Data(contentsOf: target)
        try FileManager.default.createDirectory(at: clips, withIntermediateDirectories: true)
        let link = clips.appendingPathComponent("linked.wav")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-10 * 86_400)], ofItemAtPath: target.path)
        // The same name is what a history line edited by hand would carry.
        XCTAssertTrue(DictationAudioStore.isSafeFilename("linked.wav"))

        XCTAssertNil(DictationAudioStore.existingURL(forFile: "linked.wav", historyURL: historyURL))
        XCTAssertNil(DictationAudioStore.data(forFile: "linked.wav", historyURL: historyURL), "Not played")
        DictationAudioStore.remove(file: "linked.wav", historyURL: historyURL)
        DictationAudioStore.remove(file: "linked.m4a", historyURL: historyURL)
        XCTAssertEqual(DictationAudioStore.prune(in: clips), 0)
        XCTAssertEqual(DictationAudioStore.prune(in: clips, maxBytes: 0), 0)
        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: link.path), "The link is not ours to delete")

        // A clip saved under that name replaces the link; it is not written through it.
        XCTAssertEqual(DictationAudioStore.write(speech(seconds: 0.5), named: "linked.wav", in: clips), "linked.wav")
        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertNotNil(DictationAudioStore.existingURL(forFile: "linked.wav", historyURL: historyURL))
        XCTAssertEqual(
            DictationAudioStore.data(forFile: "linked.wav", historyURL: historyURL),
            DictationAudioStore.wavData(speech(seconds: 0.5)))

        // Clearing removes a link from the folder and leaves what it points at.
        try FileManager.default.createSymbolicLink(
            at: clips.appendingPathComponent("again.m4a"), withDestinationURL: target)
        DictationAudioStore.removeAll(historyURL: historyURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: clips.path))
        XCTAssertEqual(try Data(contentsOf: target), original)
    }

    func testLinkInPlaceOfTheClipsFolderIsNeverFollowed() throws {
        // `dictation-audio` points at a folder of someone's own recordings, old enough to prune.
        let target = try makeOutside(holding: "memo.wav")
        let folder = target.deletingLastPathComponent()
        let original = try Data(contentsOf: target)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-10 * 86_400)], ofItemAtPath: target.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try FileManager.default.createSymbolicLink(at: clips, withDestinationURL: folder)
        func untouched(_ what: String) throws {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["memo.wav"], what)
            XCTAssertEqual(try Data(contentsOf: target), original, what)
            XCTAssertEqual(mode(folder), 0o755, what)
            XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: clips.path), what)
        }

        XCTAssertNil(DictationAudioStore.existingURL(forFile: "memo.wav", historyURL: historyURL))
        XCTAssertNil(DictationAudioStore.data(forFile: "memo.wav", historyURL: historyURL))
        DictationAudioStore.remove(file: "memo.wav", historyURL: historyURL)
        try untouched("remove")
        XCTAssertEqual(DictationAudioStore.prune(in: clips), 0)
        XCTAssertEqual(DictationAudioStore.prune(in: clips, maxBytes: 0), 0)
        try untouched("prune")

        // Nothing is written through the link, and the history line ends up without a clip.
        XCTAssertNil(DictationAudioStore.write(speech(seconds: 0.5), named: "new.m4a", in: clips))
        XCTAssertNil(DictationAudioStore.write(speech(seconds: 0.5), named: "new.wav", in: clips))
        _ = record("Dictated with a link for a folder.", audio: .samples16k(speech(seconds: 0.5)))
        DictationAudioStore.waitUntilIdle()
        XCTAssertNil(History.entries(from: historyURL).first?.audioFile)
        try untouched("save")

        History.clear(at: historyURL)
        try untouched("clear")
    }

    func testOnlyARealFileIsAClip() throws {
        try FileManager.default.createDirectory(at: clips.appendingPathComponent("folder.m4a"), withIntermediateDirectories: true)
        try Data("inside".utf8).write(to: clips.appendingPathComponent("folder.m4a/kept.txt"))
        XCTAssertNil(DictationAudioStore.existingURL(forFile: "folder.m4a", historyURL: historyURL))
        XCTAssertNil(DictationAudioStore.data(forFile: "folder.m4a", historyURL: historyURL))
        DictationAudioStore.remove(file: "folder.m4a", historyURL: historyURL)
        XCTAssertEqual(DictationAudioStore.prune(in: clips, now: Date().addingTimeInterval(10 * 86_400)), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: clips.appendingPathComponent("folder.m4a/kept.txt").path))
        XCTAssertNil(DictationAudioStore.existingURL(forFile: "missing.m4a", historyURL: historyURL))
        XCTAssertNil(DictationAudioStore.data(forFile: "missing.m4a", historyURL: historyURL))
    }

    // MARK: - Playback

    /// Stands in for the player: says a clip is playing and records being told to stop.
    private final class Listening: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var stops: Int { lock.withLock { count } }
        func stop() { lock.withLock { count += 1 } }
    }

    private func startListening(to name: String) -> Listening {
        let listening = Listening()
        DictationAudioStore.beginPlayback(of: name, historyURL: historyURL) { listening.stop() }
        return listening
    }

    func testDeletingAHistoryLineStopsItsClipAndNoOther() throws {
        _ = record("Playing.", audio: .samples16k(speech(seconds: 0.3)))
        _ = record("Other.", audio: .samples16k(speech(seconds: 0.3)))
        DictationAudioStore.waitUntilIdle()
        let entries = History.entries(from: historyURL)
        let playing = try XCTUnwrap(entries.first { $0.text == "Playing." })
        let other = try XCTUnwrap(entries.first { $0.text == "Other." })
        let name = try XCTUnwrap(playing.audioFile)
        let listening = startListening(to: name)
        defer { DictationAudioStore.endPlayback(of: name, historyURL: historyURL) }
        XCTAssertTrue(DictationAudioStore.isPlaying(name, in: clips))

        History.delete(other, at: historyURL)
        XCTAssertEqual(listening.stops, 0, "Deleting another line leaves this one playing")
        XCTAssertTrue(DictationAudioStore.isPlaying(name, in: clips))

        History.delete(playing, at: historyURL)
        XCTAssertEqual(listening.stops, 1)
        XCTAssertFalse(DictationAudioStore.isPlaying(name, in: clips))
        XCTAssertEqual(clipFiles(), [])
    }

    func testClearingHistoryStopsWhateverIsPlaying() throws {
        _ = record("Playing.", audio: .samples16k(speech(seconds: 0.3)))
        DictationAudioStore.waitUntilIdle()
        let name = try XCTUnwrap(History.entries(from: historyURL).first?.audioFile)
        let listening = startListening(to: name)
        defer { DictationAudioStore.endPlayback(of: name, historyURL: historyURL) }

        // Another history's clips are not this one's to stop.
        let elsewhere = root.appendingPathComponent("elsewhere/history.jsonl")
        History.clear(at: elsewhere)
        XCTAssertEqual(listening.stops, 0)

        History.clear(at: historyURL)
        XCTAssertEqual(listening.stops, 1)
        XCTAssertFalse(DictationAudioStore.isPlaying(name, in: clips))
        XCTAssertFalse(FileManager.default.fileExists(atPath: clips.path))
    }

    func testPruningPassesOverTheClipBeingPlayed() throws {
        let now = Date()
        let playing = try plant("playing.m4a", age: 2 * 86_400, bytes: 1000, now: now)
        let expired = try plant("expired.m4a", age: 2 * 86_400, bytes: 1000, now: now)
        let recent = try plant("recent.m4a", age: 60, bytes: 1000, now: now)
        let listening = startListening(to: "playing.m4a")
        let fm = FileManager.default

        // Past its day, and past the size cap as well: it is neither deleted nor stopped.
        XCTAssertEqual(DictationAudioStore.prune(in: clips, now: now), 1)
        XCTAssertFalse(fm.fileExists(atPath: expired.path))
        XCTAssertTrue(fm.fileExists(atPath: playing.path))
        XCTAssertEqual(DictationAudioStore.prune(in: clips, now: now, maxBytes: 1500), 1, "The cap still counts it")
        XCTAssertFalse(fm.fileExists(atPath: recent.path))
        XCTAssertTrue(fm.fileExists(atPath: playing.path))
        XCTAssertEqual(listening.stops, 0)

        // Once it has finished, the next pass takes it.
        DictationAudioStore.endPlayback(of: "playing.m4a", historyURL: historyURL)
        XCTAssertEqual(DictationAudioStore.prune(in: clips, now: now), 1)
        XCTAssertFalse(fm.fileExists(atPath: playing.path))
        XCTAssertEqual(listening.stops, 0)
    }

    @MainActor
    func testPlayerStopsWhenItsClipIsDeletedOrChosenAgain() throws {
        // Near silence, so a run of the tests is not heard.
        let quiet = (0..<16_000).map { 0.0005 * sin(Float($0) * 0.07) }
        _ = record("One.", audio: .samples16k(quiet))
        _ = record("Two.", audio: .samples16k(quiet))
        DictationAudioStore.waitUntilIdle()
        let entries = History.entries(from: historyURL)
        let one = try XCTUnwrap(entries.first { $0.text == "One." })
        let two = try XCTUnwrap(entries.first { $0.text == "Two." })
        let player = DictationAudioPlayer.shared
        defer { player.stop() }

        XCTAssertFalse(player.toggle(file: "missing.m4a", historyURL: historyURL))
        XCTAssertFalse(player.toggle(file: "../history.jsonl", historyURL: historyURL))
        XCTAssertNil(player.playingFile)
        guard player.toggle(file: one.audioFile, historyURL: historyURL) else {
            throw XCTSkip("No audio output to play through here")
        }
        XCTAssertEqual(player.playingFile, one.audioFile)
        XCTAssertTrue(DictationAudioStore.isPlaying(try XCTUnwrap(one.audioFile), in: clips))

        // Chosen again: it stops.
        XCTAssertTrue(player.toggle(file: one.audioFile, historyURL: historyURL))
        XCTAssertNil(player.playingFile)
        XCTAssertFalse(DictationAudioStore.isPlaying(try XCTUnwrap(one.audioFile), in: clips))

        // Another clip takes over from the one playing.
        XCTAssertTrue(player.toggle(file: one.audioFile, historyURL: historyURL))
        XCTAssertTrue(player.toggle(file: two.audioFile, historyURL: historyURL))
        XCTAssertEqual(player.playingFile, two.audioFile)
        XCTAssertFalse(DictationAudioStore.isPlaying(try XCTUnwrap(one.audioFile), in: clips))

        // Deleting a line that is not playing changes nothing; deleting the one that is stops it.
        History.delete(one, at: historyURL)
        XCTAssertEqual(player.playingFile, two.audioFile)
        History.delete(two, at: historyURL)
        XCTAssertNil(player.playingFile)
        XCTAssertEqual(clipFiles(), [])

        // And so does clearing the history.
        _ = record("Three.", audio: .samples16k(quiet))
        DictationAudioStore.waitUntilIdle()
        let three = try XCTUnwrap(History.entries(from: historyURL).first)
        XCTAssertTrue(player.play(file: three.audioFile, historyURL: historyURL))
        History.clear(at: historyURL)
        XCTAssertNil(player.playingFile)
        XCTAssertFalse(player.play(file: three.audioFile, historyURL: historyURL), "Its clip is gone")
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
