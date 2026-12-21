import AVFoundation
import Combine
import Foundation
import UIKit
import YapCore

// A meeting's audio: kept as it is recorded, and played back on its page.
//
//   Recorder   `YapMeetingAudioRecorder` writes what the microphone delivers for a meeting,
//              and nothing else: not Ambient Listening before or after it, not a dictation
//              made during it, and nothing while it is paused.
//   Files      `meeting-audio/<meeting>.m4a` and `.json` in the app's own Application
//              Support, kept out of backups (`YapMeetingAudioFiles`).
//   Player     `YapMeetingPlayback` plays it, and keeps the place in the meeting that a
//              scrub platter shows.
//
// The audio never leaves this iPhone. Nothing here logs a title, a file name or a word.

// MARK: - Recorder

/// Writes the audio of the meeting being recorded to its file.
///
/// `append` is called on the audio thread with every buffer the capture takes in. It only
/// copies the samples; the file is written on a queue of its own, so the microphone never
/// waits for the disk.
final class YapMeetingAudioRecorder: @unchecked Sendable {
    static let shared = YapMeetingAudioRecorder()

    private let queue = DispatchQueue(label: "com.yap-dictate.ios.meeting-audio", qos: .utility)
    private let lock = NSLock()
    /// The meeting whose audio is being kept. Read on the audio thread.
    private var recording: UUID?
    // Everything below is only touched on `queue`.
    private var file: AVAudioFile?
    private var fileMeeting: UUID?
    private var timeline = YapMeetingAudioTimeline()
    private var unsavedSeconds: Double = 0
    private let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: YapMeetingAudioFiles.sampleRate,
        channels: 1,
        interleaved: false
    )

    /// Where the audio is kept. `nil` when the app has no Application Support directory.
    static var directory: URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return support.appendingPathComponent(YapMeetingAudioFiles.directoryName, isDirectory: true)
    }

    static func audioURL(for meeting: UUID) -> URL? {
        directory?.appendingPathComponent(YapMeetingAudioFiles.audioFilename(for: meeting), isDirectory: false)
    }

    static func timelineURL(for meeting: UUID) -> URL? {
        directory?.appendingPathComponent(YapMeetingAudioFiles.timelineFilename(for: meeting), isDirectory: false)
    }

    /// The audio of `meeting` and when each stretch of it was recorded, once the meeting
    /// has been stopped. `nil` when none was kept.
    static func stored(for meeting: UUID) -> (url: URL, timeline: YapMeetingAudioTimeline)? {
        guard let url = audioURL(for: meeting), let mapURL = timelineURL(for: meeting),
              FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: mapURL),
              let timeline = try? JSONDecoder().decode(YapMeetingAudioTimeline.self, from: data),
              !timeline.isEmpty else { return nil }
        return (url, timeline)
    }

    /// The meeting whose audio is being written right now.
    var recordingMeeting: UUID? {
        lock.lock()
        defer { lock.unlock() }
        return recording
    }

    /// A meeting has started and its audio is to be kept.
    func begin(meeting: UUID) {
        lock.lock()
        recording = meeting
        lock.unlock()
        queue.async { [self] in
            closeFile()
            open(meeting)
        }
    }

    /// The meeting has stopped: what is still on its way to the file is written, and the
    /// file is closed. Nothing delivered after this is kept.
    func end(meeting: UUID) {
        lock.lock()
        if recording == meeting {
            recording = nil
        }
        lock.unlock()
        queue.async { [self] in
            guard fileMeeting == meeting else { return }
            closeFile()
        }
    }

    /// One buffer of 16 kHz audio that the capture took in for `meeting`. On the audio thread.
    func append(_ samples: UnsafeBufferPointer<Float>, meeting: UUID?) {
        guard let meeting, !samples.isEmpty else { return }
        lock.lock()
        let wanted = recording == meeting
        lock.unlock()
        guard wanted else { return }
        let copy = Array(samples)
        let arrived = Date()
        queue.async { [self] in
            write(copy, meeting: meeting, endingAt: arrived)
        }
    }

    /// Deletes the audio of one meeting.
    func remove(meeting: UUID) {
        lock.lock()
        if recording == meeting {
            recording = nil
        }
        lock.unlock()
        queue.async { [self] in
            if fileMeeting == meeting {
                closeFile()
            }
            Self.delete(meeting)
        }
    }

    /// Deletes the audio of every meeting but the one being recorded.
    func removeAll() {
        prune(meetings: [], budget: 0)
    }

    /// Deletes the audio of meetings that are gone, and then the oldest until what is
    /// left fits (`YapMeetingAudioFiles.evictions`).
    func prune(meetings: Set<UUID>, budget: Int = YapMeetingAudioFiles.byteBudget) {
        let current = recordingMeeting
        queue.async {
            guard let directory = Self.directory else { return }
            let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
            let files = (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
            )) ?? []
            var stored: [UUID: YapMeetingAudioFiles.Stored] = [:]
            for url in files {
                guard let meeting = YapMeetingAudioFiles.meeting(ofFilename: url.lastPathComponent) else { continue }
                let values = try? url.resourceValues(forKeys: keys)
                var item = stored[meeting] ?? YapMeetingAudioFiles.Stored(meeting: meeting, bytes: 0, modified: .distantPast)
                item.bytes += values?.fileSize ?? 0
                item.modified = max(item.modified, values?.contentModificationDate ?? .distantPast)
                stored[meeting] = item
            }
            let gone = YapMeetingAudioFiles.evictions(
                stored: Array(stored.values), meetings: meetings, recording: current, budget: budget
            )
            gone.forEach(Self.delete)
            if !gone.isEmpty {
                yapLog(.app, "meeting.audio_pruned", ["count": gone.count])
            }
        }
    }

    // MARK: On the Queue

    private func open(_ meeting: UUID) {
        guard let directory = Self.directory, let url = Self.audioURL(for: meeting), let format else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Not in a backup: the audio stays on this iPhone.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var folder = directory
            try? folder.setResourceValues(values)
            Self.delete(meeting)
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: YapMeetingAudioFiles.sampleRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: YapMeetingAudioFiles.bitRate
            ]
            file = try AVAudioFile(
                forWriting: url,
                settings: settings,
                commonFormat: format.commonFormat,
                interleaved: false
            )
            fileMeeting = meeting
            timeline = YapMeetingAudioTimeline()
            unsavedSeconds = 0
        } catch {
            file = nil
            fileMeeting = nil
            yapLog(.app, "meeting.audio_failed", ["stage": "open", "code": YapDiagnosticLog.code(for: error)])
        }
    }

    private func write(_ samples: [Float], meeting: UUID, endingAt date: Date) {
        guard fileMeeting == meeting, let file, let format,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return }
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress {
                channel.update(from: base, count: samples.count)
            }
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        do {
            try file.write(from: buffer)
        } catch {
            // The disk is full, say. The meeting goes on; what was written is kept.
            yapLog(.app, "meeting.audio_failed", ["stage": "write", "code": YapDiagnosticLog.code(for: error)])
            closeFile()
            return
        }
        let seconds = Double(samples.count) / YapMeetingAudioFiles.sampleRate
        timeline.append(seconds: seconds, endingAt: date)
        unsavedSeconds += seconds
        if unsavedSeconds >= 15 {
            saveTimeline()
        }
    }

    private func closeFile() {
        guard let meeting = fileMeeting else { return }
        if #available(iOS 18.0, *) {
            file?.close()
        }
        // The file is only complete once the writer has let go of it.
        file = nil
        saveTimeline()
        let seconds = timeline.duration
        fileMeeting = nil
        timeline = YapMeetingAudioTimeline()
        if seconds <= 0 {
            // Nothing was recorded: a meeting stopped at once, or one that was all pause.
            Self.delete(meeting)
        }
        yapLog(.app, "meeting.audio_kept", ["seconds": Int(seconds)])
    }

    private func saveTimeline() {
        unsavedSeconds = 0
        guard let meeting = fileMeeting, let url = Self.timelineURL(for: meeting),
              let data = try? JSONEncoder().encode(timeline) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private static func delete(_ meeting: UUID) {
        for url in [audioURL(for: meeting), timelineURL(for: meeting)] {
            if let url {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}

// MARK: - Player

/// Plays a saved meeting, and keeps the place in it that the scrub platter shows.
///
/// The place is counted in seconds since the meeting began, on the wall clock: that is how
/// a turn, a mark and a photo say when they were. A meeting whose audio was kept plays it,
/// and skips whatever stretch the meeting was paused for. One whose audio was not kept (it
/// was recorded before audio was, or with "Keep Meeting Audio" off) still has a playhead:
/// Play moves it through the transcript at the speed it was said.
///
/// It never takes the microphone, and never changes the audio session while Yap is
/// listening or recording: it then plays through the session that is already there.
@MainActor
final class YapMeetingPlayback: NSObject, ObservableObject, AVAudioPlayerDelegate {
    /// Seconds into the meeting.
    @Published private(set) var position: Double = 0
    @Published private(set) var isPlaying = false
    /// The meeting's audio is on this iPhone.
    @Published private(set) var hasAudio = false
    /// How long the meeting is: once round the platter.
    @Published private(set) var duration: Double = 0

    private var player: AVAudioPlayer?
    private var timeline = YapMeetingAudioTimeline()
    private var startedAt = Date()
    private var loaded: UUID?
    private var ticker: Timer?
    private var lastTick = Date()
    /// This player switched the audio session on, and switches it off again.
    private var ownsSession = false
    /// Whether Yap has the microphone right now.
    var isMicrophoneInUse: () -> Bool = { false }

    /// Where the playhead is, 0 to 1.
    var progress: Double {
        duration > 0 ? min(max(position / duration, 0), 1) : 0
    }

    /// Gets a meeting ready: its length, and its audio when that was kept.
    ///
    /// - Parameters:
    ///   - meeting: the recording on this iPhone, or `nil` for a meeting from the Mac.
    ///   - span: how long the meeting is, from its start to the last thing in it.
    func load(meeting: UUID?, startedAt: Date, span: Double) {
        let span = span.isFinite ? max(0, span) : 0
        guard loaded != meeting || abs(duration - span) > 0.5 || self.startedAt != startedAt else { return }
        let isSame = loaded == meeting
        if !isSame {
            stop()
            position = 0
        }
        loaded = meeting
        self.startedAt = startedAt
        duration = span
        guard !isSame || player == nil else { return }
        player = nil
        hasAudio = false
        timeline = YapMeetingAudioTimeline()
        guard let meeting, YapMeetingAudioRecorder.shared.recordingMeeting != meeting,
              let stored = YapMeetingAudioRecorder.stored(for: meeting),
              let player = try? AVAudioPlayer(contentsOf: stored.url) else { return }
        player.delegate = self
        player.prepareToPlay()
        self.player = player
        timeline = stored.timeline
        hasAudio = true
        // The platter is never shorter than the audio there is to play.
        if let end = stored.timeline.date(forAudioTime: stored.timeline.duration) {
            duration = max(duration, end.timeIntervalSince(startedAt))
        }
    }

    func toggle() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard duration > 0, !isPlaying else { return }
        if position >= duration - 0.05 {
            // At the end: Play starts again from the beginning.
            position = 0
        }
        if let player {
            activateSession()
            player.currentTime = audioTime(for: position)
            guard player.play() else {
                releaseSession()
                return
            }
        }
        isPlaying = true
        lastTick = Date()
        let ticker = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        RunLoop.main.add(ticker, forMode: .common)
        self.ticker = ticker
    }

    func pause() {
        guard isPlaying else { return }
        player?.pause()
        isPlaying = false
        ticker?.invalidate()
        ticker = nil
        releaseSession()
    }

    /// The page is going away.
    func stop() {
        pause()
        player?.stop()
    }

    /// Moves the playhead to `seconds` into the meeting.
    func seek(to seconds: Double) {
        let target = min(max(seconds.isFinite ? seconds : 0, 0), duration)
        position = target
        lastTick = Date()
        if let player {
            player.currentTime = audioTime(for: target)
        }
    }

    /// Moves the playhead by `seconds`: fifteen back, fifteen on.
    func skip(_ seconds: Double) {
        seek(to: position + seconds)
    }

    private func audioTime(for position: Double) -> Double {
        min(timeline.audioTime(for: startedAt.addingTimeInterval(position)), max(0, (player?.duration ?? 0) - 0.01))
    }

    private func tick() {
        guard isPlaying else { return }
        let now = Date()
        if let player {
            guard player.isPlaying else {
                // A call, or another app, has taken the sound: the playhead stops with it.
                // At the end `audioPlayerDidFinishPlaying` says so instead.
                if position < duration - 0.5, player.currentTime > 0 { pause() }
                return
            }
            if let date = timeline.date(forAudioTime: player.currentTime) {
                position = min(max(date.timeIntervalSince(startedAt), 0), duration)
            }
        } else {
            position = min(duration, position + now.timeIntervalSince(lastTick))
            if position >= duration {
                finished()
            }
        }
        lastTick = now
    }

    private func finished() {
        isPlaying = false
        ticker?.invalidate()
        ticker = nil
        position = duration
        releaseSession()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            self?.finished()
        }
    }

    // MARK: Audio Session

    /// Yap is listening or recording: its audio session is the recorder's, and playback
    /// goes through it as it is. Otherwise the session is set up for playing, and given
    /// back when playing stops.
    private func activateSession() {
        guard !isMicrophoneInUse() else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: [])
            try session.setActive(true, options: [])
            ownsSession = true
        } catch {
            ownsSession = false
            yapLog(.audio, "playback.session_refused", ["code": YapDiagnosticLog.code(for: error)])
        }
    }

    private func releaseSession() {
        guard ownsSession else { return }
        ownsSession = false
        // Something started listening while this played: the session is theirs now.
        guard !isMicrophoneInUse() else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
