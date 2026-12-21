import AVFoundation
import Darwin
import Foundation

/// The audio of recent dictations, kept for a day beside the history that names it, so a take
/// that came out wrong can be heard again and re-run through the recognizer.
///
/// A clip exists only for a dictation that has a history line: turning history off stops clips
/// too, including one still being encoded, deleting a line deletes its clip, and clearing the
/// history removes them all. Clips are encoded after the text has been pasted, on a utility
/// queue that never runs on the hotkey path.
///
/// Clips are plain audio files. Nothing is kept while the user has asked for more than that:
/// under Ambient's Privacy Mute, or while Ambient is encrypted with the Secure Enclave.
enum DictationAudioStore {
    /// How long a clip is kept.
    static let retentionSeconds: TimeInterval = 86_400
    /// Total size above which the oldest clips are removed early, however recent.
    static let maxTotalBytes: Int64 = 250 * 1024 * 1024
    /// A write prunes the folder at most this often; the folder is not scanned on every take.
    static let pruneInterval: TimeInterval = 15 * 60
    static let directoryName = "dictation-audio"

    /// What a take hands over: samples already at 16 kHz, or the recorder's own segments, which
    /// are resampled on the store's queue.
    enum Audio {
        case samples16k([Float])
        case segments([(samples: [Float], sampleRate: Double)])

        var isEmpty: Bool {
            switch self {
            case .samples16k(let samples): return samples.isEmpty
            case .segments(let segments): return segments.allSatisfy { $0.samples.isEmpty }
            }
        }

        func resolved() -> [Float] {
            switch self {
            case .samples16k(let samples): return samples
            case .segments(let segments): return Recorder.resample(segments)
            }
        }
    }

    /// One queue for every write, removal and prune, so a removal always lands after any write
    /// that was already waiting and cannot be undone by it.
    private static let queue = DispatchQueue(label: "yap.dictation-audio", qos: .utility)
    /// Guards everything below it, and the moment a clip appears under its name.
    private static let state = NSLock()
    private static var lastPruned: [String: Date] = [:]
    private static var retentionTimer: DispatchSourceTimer?
    /// Raised by `cancelPending`; a clip asked for under an older value is never written.
    private static var generation = 0
    private static var playing: (folder: String, name: String, stop: @Sendable () -> Void)?

    /// Whether a dictation made now may leave a clip. History has to be on. Ambient's Privacy
    /// Mute is the user saying that nothing they say should be kept as audio, and a dictation is
    /// no exception. And a clip is a plain file, so none is kept while Ambient is encrypted with
    /// the Secure Enclave: that user has asked for recordings of their voice to be locked.
    static func keepsClips(history: Bool, privacyMuted: Bool, vaultEncrypts: Bool) -> Bool {
        history && !privacyMuted && !vaultEncrypts
    }

    /// Tells the store what `keepsClips` answered before and after a change of settings. When
    /// clips stop being kept, the ones still waiting or being encoded are dropped.
    static func retentionChanged(from kept: Bool, to keeps: Bool) {
        if kept, !keeps { cancelPending() }
    }

    /// Drops every clip that was asked for and is not on disk under its name yet. Returns at
    /// once; from here on none of them can appear, however far its encode has got.
    static func cancelPending() {
        state.withLock { generation += 1 }
    }

    /// Clips live next to the history file that links to them.
    static func directory(forHistory historyURL: URL = Paths.history) -> URL {
        historyURL.deletingLastPathComponent().appendingPathComponent(directoryName, isDirectory: true)
    }

    // MARK: - Names

    /// A fresh clip name. It is random, so it says nothing about when or what was dictated.
    static func newFilename() -> String {
        UUID().uuidString.lowercased() + ".m4a"
    }

    /// Whether `name` can only ever mean a clip inside the clips folder. `audioFile` comes from
    /// a file anyone can edit, so it is never trusted as a path.
    static func isSafeFilename(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1] == "m4a" || parts[1] == "wav" else { return false }
        let stem = parts[0]
        return (1...64).contains(stem.utf8.count) && stem.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                || byte == 0x2D || byte == 0x5F
        }
    }

    private static func stem(_ name: String) -> String {
        String(name.split(separator: ".", omittingEmptySubsequences: false)[0])
    }

    /// Where the clip named by a history line is, or nil when the name is not a safe one.
    static func url(forFile name: String?, historyURL: URL = Paths.history) -> URL? {
        guard let name, isSafeFilename(name) else { return nil }
        return directory(forHistory: historyURL).appendingPathComponent(name, isDirectory: false)
    }

    /// The clip a history line names, if it is on disk as a real file in the real clips folder.
    /// A link in place of either is not a clip.
    static func existingURL(forFile name: String?, historyURL: URL = Paths.history) -> URL? {
        guard let name, let url = url(forFile: name, historyURL: historyURL),
              withFolder(directory(forHistory: historyURL), { $0.isRegularFile(name) }) == true
        else { return nil }
        return url
    }

    /// The audio of the clip a history line names, read through the folder so that what is
    /// played is the clip itself and never something a link points at.
    static func data(forFile name: String?, historyURL: URL = Paths.history) -> Data? {
        guard let name, isSafeFilename(name) else { return nil }
        return withFolder(directory(forHistory: historyURL)) { $0.read(name, maxBytes: maxTotalBytes) } ?? nil
    }

    // MARK: - The folder

    /// The clips folder, opened as itself and never through a link left in its place. What is
    /// inside is then reached by bare name from this descriptor, again without following a link,
    /// so nothing the store writes, plays or deletes can be anywhere but in the folder.
    private struct Folder {
        let fd: Int32

        static func open(_ directory: URL, create: Bool) -> Folder? {
            if create {
                try? FileManager.default.createDirectory(
                    at: directory.deletingLastPathComponent(), withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
                if mkdir(directory.path, 0o700) != 0, errno != EEXIST { return nil }
            }
            let fd = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else {
                Darwin.close(fd)
                return nil
            }
            // An existing folder keeps whatever mode it had; tighten it before audio goes in.
            if create, info.st_mode & 0o7777 != 0o700, fchmod(fd, 0o700) != 0 {
                Darwin.close(fd)
                return nil
            }
            return Folder(fd: fd)
        }

        /// What `name` is in the folder; a link is reported as a link.
        func info(_ name: String) -> stat? {
            var info = stat()
            return fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 ? info : nil
        }

        func isRegularFile(_ name: String) -> Bool {
            info(name).map { $0.st_mode & S_IFMT == S_IFREG } ?? false
        }

        /// Whether `name` is still the file open as `file`, with exactly the mode it was made with.
        func isPrivateFile(_ name: String, openAs file: Int32) -> Bool {
            var opened = stat()
            guard let named = info(name), fstat(file, &opened) == 0 else { return false }
            return named.st_dev == opened.st_dev && named.st_ino == opened.st_ino
                && opened.st_mode & S_IFMT == S_IFREG && opened.st_mode & 0o777 == 0o600
        }

        func names() -> [String] {
            let copy = dup(fd)
            guard copy >= 0 else { return [] }
            guard let stream = fdopendir(copy) else {
                Darwin.close(copy)
                return []
            }
            defer { closedir(stream) }
            rewinddir(stream)
            var names: [String] = []
            while let entry = readdir(stream) {
                let name = withUnsafeBytes(of: &entry.pointee.d_name) { bytes in
                    String(decoding: bytes.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
                }
                if name != ".", name != ".." { names.append(name) }
            }
            return names
        }

        /// Runs `body` on a new, empty file that only its owner can read, before anything is
        /// written to it. The file is closed afterwards.
        func withNewPrivateFile(_ name: String, _ body: (Int32) -> Bool) -> Bool {
            let file = openat(fd, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard file >= 0 else { return false }
            defer { Darwin.close(file) }
            guard fchmod(file, 0o600) == 0, body(file) else {
                unlink(name)
                return false
            }
            return true
        }

        func read(_ name: String, maxBytes: Int64) -> Data? {
            // Non-blocking, so a pipe left under a clip's name cannot hang the caller.
            let file = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard file >= 0 else { return nil }
            let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
            var info = stat()
            guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_size > 0, info.st_size <= maxBytes
            else { return nil }
            return try? handle.readToEnd()
        }

        func rename(_ name: String, to other: String) -> Bool {
            renameat(fd, name, fd, other) == 0
        }

        /// Removes the name from the folder. A link goes; what it points at is not touched.
        @discardableResult
        func unlink(_ name: String) -> Bool {
            unlinkat(fd, name, 0) == 0
        }
    }

    /// Runs `body` on the clips folder. Nil when it is missing, cannot be made, or is not a
    /// real folder of this user's.
    private static func withFolder<T>(_ directory: URL, create: Bool = false, _ body: (Folder) -> T) -> T? {
        guard let folder = Folder.open(directory, create: create) else { return nil }
        defer { Darwin.close(folder.fd) }
        return body(folder)
    }

    // MARK: - Writing

    /// Encodes a clip named `name` in the background and returns at once. `done` gets the name
    /// the clip ended up with (`.wav` when AAC could not be written) or nil when nothing was
    /// saved, so the history line can be corrected.
    static func save(
        _ audio: Audio, named name: String, historyURL: URL = Paths.history,
        done: (@Sendable (String?) -> Void)? = nil
    ) {
        guard isSafeFilename(name) else {
            done?(nil)
            return
        }
        let asked = state.withLock { generation }
        queue.async {
            let directory = directory(forHistory: historyURL)
            // Read with `state` held, by `write`. False once clips have stopped being kept.
            let isWanted = { generation == asked }
            let saved = write(audio, named: name, in: directory, isWanted: isWanted)
            done?(saved)
            pruneIfDue(in: directory)
        }
    }

    /// Writes one clip and returns the name it was saved under. Runs on the caller's thread.
    static func write(
        _ samples16k: [Float], named name: String, in directory: URL,
        encodeAAC: ([Float], Int32) -> Bool = encodeAAC, isWanted: () -> Bool = { true }
    ) -> String? {
        write(.samples16k(samples16k), named: name, in: directory, encodeAAC: encodeAAC, isWanted: isWanted)
    }

    /// Encodes samples into an open file. Tests pass their own to `write` to fail or interfere.
    static func encodeAAC(_ samples16k: [Float], to file: Int32) -> Bool {
        FileDescriptorAACEncoder.encode(samples16k: samples16k, to: file)
    }

    /// `isWanted` is asked before any work is done and again as the finished clip is about to
    /// appear under its name; a clip that is no longer wanted leaves nothing behind. It is
    /// called with the store's lock held, so it must not call back into the store.
    private static func write(
        _ audio: Audio, named name: String, in directory: URL,
        encodeAAC: ([Float], Int32) -> Bool = encodeAAC, isWanted: () -> Bool
    ) -> String? {
        guard isSafeFilename(name), !audio.isEmpty, state.withLock(isWanted) else { return nil }
        let samples16k = audio.resolved()
        guard !samples16k.isEmpty else { return nil }
        let saved: String?? = withFolder(directory, create: true) { folder in
            // A clip is built under a hidden name, private from the moment that file exists, and
            // written only through the descriptor it was created with: once open, the file is
            // never looked up by path again, so nothing put under its name can receive audio.
            if name.hasSuffix(".m4a") {
                let staged = stagingName(for: name)
                var encoded = false
                let kept = folder.withNewPrivateFile(staged) { file in
                    encoded = encodeAAC(samples16k, file)
                    return encoded && commit(staged, openAs: file, as: name, in: folder, isWanted: isWanted)
                }
                if encoded { return kept ? name : nil }
            }
            // The same clip as 16-bit PCM, for a Mac or a test runner without the AAC encoder.
            let fallback = stem(name) + ".wav"
            let staged = stagingName(for: fallback)
            let kept = folder.withNewPrivateFile(staged) { file in
                let handle = FileHandle(fileDescriptor: file, closeOnDealloc: false)
                return (try? handle.write(contentsOf: wavData(samples16k))) != nil
                    && commit(staged, openAs: file, as: fallback, in: folder, isWanted: isWanted)
            }
            return kept ? fallback : nil
        }
        return saved ?? nil
    }

    /// The hidden name a clip is built under, in the form `isPartialClip` recognizes.
    private static func stagingName(for name: String) -> String {
        ".\(name).\(UUID().uuidString.prefix(8).lowercased()).tmp.\(name.hasSuffix(".wav") ? "wav" : "m4a")"
    }

    /// Gives a finished clip its name, unless it stopped being wanted while it was encoded or
    /// `staged` is no longer the file that was written. The question and the rename happen under
    /// one lock, so `cancelPending` cannot fall between them.
    private static func commit(
        _ staged: String, openAs file: Int32, as name: String, in folder: Folder, isWanted: () -> Bool
    ) -> Bool {
        state.withLock {
            isWanted() && folder.isPrivateFile(staged, openAs: file) && folder.rename(staged, to: name)
        }
    }

    /// 16 kHz mono 16-bit PCM in a WAV container.
    static func wavData(_ samples: [Float]) -> Data {
        var data = Data(capacity: 44 + samples.count * 2)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let rate = UInt32(Recorder.targetSampleRate)
        let payload = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        append(36 + payload)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))  // PCM
        append(UInt16(1))  // mono
        append(rate)
        append(rate * 2)  // bytes per second
        append(UInt16(2))  // bytes per frame
        append(UInt16(16))  // bits per sample
        data.append(contentsOf: Array("data".utf8))
        append(payload)
        for sample in samples {
            append(Int16((max(-1, min(1, sample)) * 32_767).rounded()))
        }
        return data
    }

    // MARK: - Removing

    /// Deletes the clip a history line named, stopping it first if it is being played. Waits
    /// for a write of it that is still in progress. Only a real clip in the real folder is
    /// deleted: a link under that name, or in place of the folder, is left as it is.
    static func remove(file name: String?, historyURL: URL = Paths.history) {
        guard let name, isSafeFilename(name) else { return }
        let directory = directory(forHistory: historyURL)
        stopPlayback(in: directory, of: name)
        queue.sync {
            _ = withFolder(directory) { folder in
                // A clip that fell back to WAV may still be named `.m4a` in a line written before it.
                for clip in Set([name, stem(name) + ".wav"]) where folder.isRegularFile(clip) {
                    folder.unlink(clip)
                }
            }
        }
    }

    /// Deletes every clip, stopping the one being played. Waits for writes that are still in
    /// progress. The folder is emptied by name, so a link in its place takes nothing with it.
    static func removeAll(historyURL: URL = Paths.history) {
        let directory = directory(forHistory: historyURL)
        stopPlayback(in: directory, of: nil)
        queue.sync {
            let emptied: Void? = withFolder(directory) { folder in
                for name in folder.names() {
                    guard let info = folder.info(name), info.st_mode & S_IFMT != S_IFDIR else { continue }
                    folder.unlink(name)
                }
            }
            if emptied != nil { rmdir(directory.path) }
        }
    }

    // MARK: - Playback

    /// Says that `name` is being played, and how to stop it. Until `endPlayback`, pruning leaves
    /// the clip alone, and deleting it or clearing the history calls `stop` first.
    static func beginPlayback(
        of name: String, historyURL: URL = Paths.history, stop: @escaping @Sendable () -> Void
    ) {
        let folder = directory(forHistory: historyURL).path
        state.withLock { playing = (folder, name, stop) }
    }

    static func endPlayback(of name: String, historyURL: URL = Paths.history) {
        let folder = directory(forHistory: historyURL).path
        state.withLock {
            if playing?.folder == folder, playing?.name == name { playing = nil }
        }
    }

    static func isPlaying(_ name: String, in directory: URL) -> Bool {
        state.withLock { playing?.folder == directory.path && playing?.name == name }
    }

    /// Stops what is being played from `directory` if it is the clip `name` (in either format),
    /// or whatever it is when `name` is nil.
    private static func stopPlayback(in directory: URL, of name: String?) {
        let stop: (@Sendable () -> Void)? = state.withLock {
            guard let current = playing, current.folder == directory.path,
                  name.map({ stem($0) == stem(current.name) }) ?? true
            else { return nil }
            playing = nil
            return current.stop
        }
        stop?()
    }

    // MARK: - Retention

    /// A clip is encoded into a hidden file and renamed when complete. One left behind by a
    /// crash holds audio under a name no history line knows, so it is cleared once it is older
    /// than any encode could still be running.
    static let partialClipMaxAge: TimeInterval = 600

    /// Whether `name` is a hidden file a clip is built in (`stagingName`).
    static func isPartialClip(_ name: String) -> Bool {
        name.hasPrefix(".") && (name.hasSuffix(".tmp.m4a") || name.hasSuffix(".tmp.wav"))
    }

    /// Deletes clips that have reached `retentionSeconds`, then the oldest of what is left
    /// until the folder fits in `maxBytes`, and any abandoned partial clip. The clip being
    /// played is passed over and goes on a later pass. Nothing else in the folder is touched,
    /// and a link is never a clip. Returns how many files were deleted.
    @discardableResult
    static func prune(
        in directory: URL, now: Date = Date(), retention: TimeInterval = retentionSeconds,
        maxBytes: Int64 = maxTotalBytes
    ) -> Int {
        withFolder(directory) { folder in
            var kept: [(name: String, modified: Date, bytes: Int64)] = []
            var total: Int64 = 0
            var removed = 0
            for name in folder.names() {
                let partial = isPartialClip(name)
                guard partial || isSafeFilename(name), let info = folder.info(name),
                      info.st_mode & S_IFMT == S_IFREG
                else { continue }
                if !partial, isPlaying(name, in: directory) {
                    total += Int64(info.st_size)
                    continue
                }
                let modified = Date(
                    timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)
                        + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000)
                if now.timeIntervalSince(modified) >= (partial ? partialClipMaxAge : retention) {
                    if folder.unlink(name) { removed += 1 }
                } else if !partial {
                    kept.append((name, modified, Int64(info.st_size)))
                    total += Int64(info.st_size)
                }
            }
            for clip in kept.sorted(by: { $0.modified < $1.modified }) where total > maxBytes {
                if folder.unlink(clip.name) {
                    removed += 1
                    total -= clip.bytes
                }
            }
            return removed
        } ?? 0
    }

    /// Prunes unless this folder was pruned within `pruneInterval`. Returns whether it ran.
    @discardableResult
    static func pruneIfDue(in directory: URL, now: Date = Date()) -> Bool {
        state.lock()
        if let last = lastPruned[directory.path], now.timeIntervalSince(last) < pruneInterval {
            state.unlock()
            return false
        }
        lastPruned[directory.path] = now
        state.unlock()
        prune(in: directory, now: now)
        return true
    }

    /// Prunes now and then hourly, so clips expire even on a Mac that sits idle or has history
    /// turned off. Called once at launch.
    static func startRetention(historyURL: URL = Paths.history) {
        let directory = directory(forHistory: historyURL)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 5, repeating: 3600, leeway: .seconds(60))
        timer.setEventHandler {
            let removed = prune(in: directory)
            state.lock()
            lastPruned[directory.path] = Date()
            state.unlock()
            if removed > 0 { Log.info("dictation audio: removed \(removed) expired clip(s)") }
        }
        state.lock()
        retentionTimer?.cancel()
        retentionTimer = timer
        state.unlock()
        timer.resume()
    }

    /// Returns once everything queued so far has finished. For tests.
    static func waitUntilIdle() {
        queue.sync {}
    }
}

/// Plays one dictation clip at a time from the History list.
@MainActor
final class DictationAudioPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    static let shared = DictationAudioPlayer()

    /// The clip being played, for the History row that offers to stop it.
    @Published private(set) var playingFile: String?
    private var player: AVAudioPlayer?
    private var playingFrom: URL?

    /// Starts the clip a history line names, in place of any other. False when it has expired
    /// or cannot be played. The clip is read into memory first, so playing never holds on to
    /// the file.
    @discardableResult
    func play(file name: String?, historyURL: URL = Paths.history) -> Bool {
        stop()
        guard let name, let data = DictationAudioStore.data(forFile: name, historyURL: historyURL),
              let next = try? AVAudioPlayer(data: data)
        else { return false }
        next.delegate = self
        guard next.play() else { return false }
        player = next
        playingFile = name
        playingFrom = historyURL
        // The store calls this when the clip is deleted: at once from the main thread, where
        // history is edited, and as soon as the main thread is free from anywhere else.
        DictationAudioStore.beginPlayback(of: name, historyURL: historyURL) {
            if Thread.isMainThread {
                MainActor.assumeIsolated { DictationAudioPlayer.shared.stop(ifPlaying: name) }
            } else {
                Task { @MainActor in DictationAudioPlayer.shared.stop(ifPlaying: name) }
            }
        }
        return true
    }

    /// Plays the clip, or stops it when it is the one already playing. False only when it was
    /// asked to play and could not.
    @discardableResult
    func toggle(file name: String?, historyURL: URL = Paths.history) -> Bool {
        if let name, name == playingFile {
            stop()
            return true
        }
        return play(file: name, historyURL: historyURL)
    }

    func stop() {
        guard let name = playingFile else { return }
        player?.delegate = nil
        player?.stop()
        player = nil
        playingFile = nil
        if let playingFrom { DictationAudioStore.endPlayback(of: name, historyURL: playingFrom) }
        playingFrom = nil
    }

    private func stop(ifPlaying name: String) {
        if playingFile == name { stop() }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        ended(ObjectIdentifier(player))
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        ended(ObjectIdentifier(player))
    }

    private nonisolated func ended(_ finished: ObjectIdentifier) {
        Task { @MainActor in
            if let current = self.player, ObjectIdentifier(current) == finished { self.stop() }
        }
    }
}
