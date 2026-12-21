import AVFoundation
import Foundation

/// The audio of recent dictations, kept for a day beside the history that names it, so a take
/// that came out wrong can be heard again and re-run through the recognizer.
///
/// A clip exists only for a dictation that has a history line: turning history off stops clips
/// too, deleting a line deletes its clip, and clearing the history removes them all. Clips are
/// encoded after the text has been pasted, on a utility queue that never runs on the hotkey path.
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
    private static let throttle = NSLock()
    private static var lastPruned: [String: Date] = [:]
    private static var retentionTimer: DispatchSourceTimer?

    /// Whether a dictation made now may leave a clip. Ambient's Privacy Mute is the user saying
    /// that nothing they say should be kept as audio, and a dictation is no exception. History
    /// being off is the other reason not to, and `History.record` applies that one.
    static func keepsClips(privacyMuted: Bool) -> Bool {
        !privacyMuted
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

    /// Where the clip named by a history line is, or nil when the name is not a safe one.
    static func url(forFile name: String?, historyURL: URL = Paths.history) -> URL? {
        guard let name, isSafeFilename(name) else { return nil }
        return directory(forHistory: historyURL).appendingPathComponent(name, isDirectory: false)
    }

    /// The clip a history line names, if it is still on disk.
    static func existingURL(forFile name: String?, historyURL: URL = Paths.history) -> URL? {
        guard let url = url(forFile: name, historyURL: historyURL),
              FileManager.default.fileExists(atPath: url.path)
        else { return nil }
        return url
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
        queue.async {
            let saved = write(audio.resolved(), named: name, in: directory(forHistory: historyURL))
            done?(saved)
            pruneIfDue(in: directory(forHistory: historyURL))
        }
    }

    /// Writes one clip and returns the name it was saved under. Runs on the caller's thread.
    static func write(_ samples16k: [Float], named name: String, in directory: URL) -> String? {
        guard isSafeFilename(name), !samples16k.isEmpty, ensureDirectory(directory) else { return nil }
        let url = directory.appendingPathComponent(name, isDirectory: false)
        if name.hasSuffix(".m4a"), MeetingStorageTier.writeCompactAAC(samples16k: samples16k, to: url) {
            protect(url)
            return name
        }
        // The same clip as 16-bit PCM, for a Mac or a test runner without the AAC encoder.
        let fallback = String(name.split(separator: ".")[0]) + ".wav"
        let wav = directory.appendingPathComponent(fallback, isDirectory: false)
        guard (try? wavData(samples16k).write(to: wav, options: .atomic)) != nil else { return nil }
        protect(wav)
        return fallback
    }

    private static func ensureDirectory(_ directory: URL) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return false
        }
        // An existing folder keeps whatever mode it had; tighten it every time.
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        return true
    }

    private static func protect(_ url: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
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

    /// Deletes the clip a history line named. Waits for a write of it that is still in progress.
    static func remove(file name: String?, historyURL: URL = Paths.history) {
        guard let url = url(forFile: name, historyURL: historyURL) else { return }
        queue.sync {
            let fm = FileManager.default
            try? fm.removeItem(at: url)
            // A clip that fell back to WAV may still be named `.m4a` in a line written before it.
            try? fm.removeItem(at: url.deletingPathExtension().appendingPathExtension("wav"))
        }
    }

    /// Deletes every clip. Waits for writes that are still in progress.
    static func removeAll(historyURL: URL = Paths.history) {
        let directory = directory(forHistory: historyURL)
        queue.sync {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    // MARK: - Retention

    /// A clip is encoded into a hidden file and renamed when complete. One left behind by a
    /// crash holds audio under a name no history line knows, so it is cleared once it is older
    /// than any encode could still be running.
    static let partialClipMaxAge: TimeInterval = 600

    /// Whether `name` is the hidden file a clip is encoded into (`MeetingStorageTier.writeCompactAAC`).
    static func isPartialClip(_ name: String) -> Bool {
        name.hasPrefix(".") && name.hasSuffix(".tmp.m4a")
    }

    /// Deletes clips older than `retentionSeconds`, then the oldest of what is left until the
    /// folder fits in `maxBytes`, and any abandoned partial clip. Nothing else in the folder is
    /// touched. Returns how many files were deleted.
    @discardableResult
    static func prune(
        in directory: URL, now: Date = Date(), retention: TimeInterval = retentionSeconds,
        maxBytes: Int64 = maxTotalBytes
    ) -> Int {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)
        else { return 0 }
        var kept: [(url: URL, modified: Date, bytes: Int64)] = []
        var removed = 0
        for url in files {
            let name = url.lastPathComponent
            let partial = isPartialClip(name)
            guard partial || isSafeFilename(name),
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let modified = values.contentModificationDate
            else { continue }
            if now.timeIntervalSince(modified) > (partial ? partialClipMaxAge : retention) {
                if (try? fm.removeItem(at: url)) != nil { removed += 1 }
            } else if !partial {
                kept.append((url, modified, Int64(values.fileSize ?? 0)))
            }
        }
        var total = kept.reduce(Int64(0)) { $0 + $1.bytes }
        for clip in kept.sorted(by: { $0.modified < $1.modified }) where total > maxBytes {
            if (try? fm.removeItem(at: clip.url)) != nil {
                removed += 1
                total -= clip.bytes
            }
        }
        return removed
    }

    /// Prunes unless this folder was pruned within `pruneInterval`. Returns whether it ran.
    @discardableResult
    static func pruneIfDue(in directory: URL, now: Date = Date()) -> Bool {
        throttle.lock()
        if let last = lastPruned[directory.path], now.timeIntervalSince(last) < pruneInterval {
            throttle.unlock()
            return false
        }
        lastPruned[directory.path] = now
        throttle.unlock()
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
            throttle.lock()
            lastPruned[directory.path] = Date()
            throttle.unlock()
            if removed > 0 { Log.info("dictation audio: removed \(removed) expired clip(s)") }
        }
        throttle.lock()
        retentionTimer?.cancel()
        retentionTimer = timer
        throttle.unlock()
        timer.resume()
    }

    /// Returns once everything queued so far has finished. For tests.
    static func waitUntilIdle() {
        queue.sync {}
    }
}

/// Plays one dictation clip at a time from the History list.
@MainActor
enum DictationAudioPlayer {
    private static var player: AVAudioPlayer?

    /// Starts the clip a history line names. False when it has expired or cannot be played.
    @discardableResult
    static func play(file name: String?, historyURL: URL = Paths.history) -> Bool {
        player?.stop()
        player = nil
        guard let url = DictationAudioStore.existingURL(forFile: name, historyURL: historyURL),
              let next = try? AVAudioPlayer(contentsOf: url)
        else { return false }
        player = next
        return next.play()
    }
}
