import Foundation

// The audio of a meeting recorded on this iPhone, kept so its page can play it back.
//
//   Audio      `meeting-audio/<meeting>.m4a` in the app's own Application Support: AAC,
//              16 kHz, one channel. Not in the App Group: nothing but Yap reads it.
//   Timeline   `meeting-audio/<meeting>.json`, which says when each stretch of the audio
//              was recorded. A meeting that was paused has a gap on the wall clock and none
//              in its audio, and this is what puts a turn or a photo at its place in it.
//
// The audio never leaves this iPhone: it is not synced, not sent to a paired Mac and not
// in any log. It goes when its meeting is deleted, when "Keep Meeting Audio" is switched
// off for the meetings after that, and oldest first once the audio kept takes more room
// than `byteBudget`.
//
// Nothing here touches the microphone or a file's contents, so all of it is unit tested.

/// When each stretch of a meeting's audio was recorded.
public struct YapMeetingAudioTimeline: Codable, Equatable, Sendable {
    /// One unbroken stretch of recording.
    public struct Segment: Codable, Equatable, Sendable {
        /// When it began, on the wall clock.
        public var startedAt: Date
        /// Where it begins in the audio, in seconds.
        public var audioOffset: Double
        public var duration: Double

        public init(startedAt: Date, audioOffset: Double, duration: Double) {
            self.startedAt = startedAt
            self.audioOffset = audioOffset
            self.duration = duration
        }

        var endedAt: Date {
            startedAt.addingTimeInterval(duration)
        }
    }

    /// Audio arriving this long after the stretch before it ended begins a new stretch:
    /// the meeting was paused, or a call had the microphone.
    public static let gapThreshold: TimeInterval = 1.0

    public private(set) var segments: [Segment]

    public init(segments: [Segment] = []) {
        self.segments = segments
    }

    /// How long the audio is.
    public var duration: Double {
        segments.last.map { $0.audioOffset + $0.duration } ?? 0
    }

    public var isEmpty: Bool {
        duration <= 0
    }

    /// `seconds` of audio were just recorded, ending at `date`.
    public mutating func append(seconds: Double, endingAt date: Date) {
        guard seconds.isFinite, seconds > 0 else { return }
        let began = date.addingTimeInterval(-seconds)
        if var last = segments.last, began.timeIntervalSince(last.endedAt) < Self.gapThreshold {
            last.duration += seconds
            segments[segments.count - 1] = last
        } else {
            segments.append(Segment(startedAt: began, audioOffset: duration, duration: seconds))
        }
    }

    /// Where in the audio `date` is. A moment while the meeting was paused is where the
    /// audio picks up again; one before the meeting is its beginning, and one after it
    /// its end.
    public func audioTime(for date: Date) -> Double {
        guard let first = segments.first else { return 0 }
        guard date > first.startedAt else { return 0 }
        for segment in segments {
            if date < segment.startedAt {
                return segment.audioOffset
            }
            if date <= segment.endedAt {
                return segment.audioOffset + date.timeIntervalSince(segment.startedAt)
            }
        }
        return duration
    }

    /// When the audio at `seconds` was recorded.
    public func date(forAudioTime seconds: Double) -> Date? {
        guard let last = segments.last else { return nil }
        let seconds = min(max(seconds.isFinite ? seconds : 0, 0), duration)
        let segment = segments.last { $0.audioOffset <= seconds } ?? last
        return segment.startedAt.addingTimeInterval(min(seconds - segment.audioOffset, segment.duration))
    }
}

/// Where a meeting's audio is kept, and which of it goes when there is too much.
public enum YapMeetingAudioFiles {
    public static let directoryName = "meeting-audio"
    /// The most room all meetings' audio takes on this iPhone. About seventy hours.
    public static let byteBudget = 1024 * 1024 * 1024
    /// What the audio is recorded as: speech, at the rate Yap listens at.
    public static let sampleRate = 16_000.0
    public static let bitRate = 32_000

    public static func audioFilename(for meeting: UUID) -> String {
        "\(meeting.uuidString.lowercased()).m4a"
    }

    public static func timelineFilename(for meeting: UUID) -> String {
        "\(meeting.uuidString.lowercased()).json"
    }

    /// The meeting a file in the directory belongs to. `nil` for anything else that is there.
    public static func meeting(ofFilename filename: String) -> UUID? {
        guard filename.hasSuffix(".m4a") || filename.hasSuffix(".json"),
              let stem = filename.split(separator: ".").first, stem.utf8.count == 36 else { return nil }
        return UUID(uuidString: String(stem))
    }

    /// One meeting's audio as it is on disk.
    public struct Stored: Equatable, Sendable {
        public var meeting: UUID
        public var bytes: Int
        public var modified: Date

        public init(meeting: UUID, bytes: Int, modified: Date) {
            self.meeting = meeting
            self.bytes = bytes
            self.modified = modified
        }
    }

    /// The meetings whose audio goes: every one that is no longer a meeting here, and then
    /// the oldest, until what is left fits in `budget`. The one being recorded is never
    /// among them.
    public static func evictions(
        stored: [Stored],
        meetings: Set<UUID>,
        recording: UUID?,
        budget: Int = byteBudget
    ) -> [UUID] {
        var gone: [UUID] = []
        var kept: [Stored] = []
        for item in stored {
            if item.meeting == recording || meetings.contains(item.meeting) {
                kept.append(item)
            } else {
                gone.append(item.meeting)
            }
        }
        var total = kept.reduce(0) { $0 + $1.bytes }
        for item in kept.sorted(by: { $0.modified < $1.modified }) where total > max(0, budget) {
            guard item.meeting != recording else { continue }
            gone.append(item.meeting)
            total -= item.bytes
        }
        return gone
    }
}
