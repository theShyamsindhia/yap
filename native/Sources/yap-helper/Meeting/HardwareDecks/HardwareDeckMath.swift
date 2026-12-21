import CoreGraphics
import Foundation

// MARK: - Rotary scrubber (angle ↔ time)

/// The arithmetic of a platter that is one whole recording: twelve o'clock is its start, angles
/// run clockwise, and one full turn is its whole length. Pure, so it is tested without a view.
enum RotaryScrubMath {
    /// Degrees clockwise from twelve o'clock, in `0..<360`, of `point` about `centre`, in a
    /// view's coordinates (y grows downward). The centre itself reads as twelve o'clock.
    static func angle(of point: CGPoint, around centre: CGPoint) -> Double {
        let dx = Double(point.x - centre.x)
        let dy = Double(point.y - centre.y)
        guard dx != 0 || dy != 0 else { return 0 }
        return normalized(atan2(dx, -dy) * 180 / .pi)
    }

    /// Any angle brought into `0..<360`.
    static func normalized(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0 }
        let wrapped = degrees.truncatingRemainder(dividingBy: 360)
        let positive = wrapped < 0 ? wrapped + 360 : wrapped
        // `-1e-14 + 360` rounds up to exactly 360: that is twelve o'clock again.
        return positive >= 360 ? 0 : positive
    }

    /// Where `time` stands on a platter `duration` long: `0...360`, clamped at both ends. The
    /// very end reads 360, so a played-through sweep closes the circle.
    static func angle(forTime time: Double, duration: Double) -> Double {
        guard duration > 0, time.isFinite else { return 0 }
        return min(1, max(0, time / duration)) * 360
    }

    /// The time a click at `degrees` asks for: `0..<duration`. Twelve o'clock is the start.
    static func time(forAngle degrees: Double, duration: Double) -> Double {
        guard duration > 0 else { return 0 }
        return normalized(degrees) / 360 * duration
    }

    /// The time a drag has reached. A drag follows the finger round the platter, and a platter
    /// has no gap between its end and its start, so this keeps the drag from jumping across it:
    /// dragged past twelve o'clock clockwise it stays at the end, and anticlockwise at the start.
    static func dragTime(toAngle degrees: Double, from previousTime: Double, duration: Double) -> Double {
        guard duration > 0 else { return 0 }
        let previous = angle(forTime: previousTime, duration: duration)
        var delta = normalized(degrees) - previous.truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        let next = min(360, max(0, previous + delta))
        return min(duration, max(0, next / 360 * duration))
    }

    /// A point `radius` from `centre` at `degrees` clockwise from twelve o'clock.
    static func point(radius: CGFloat, degrees: Double, centre: CGPoint = .zero) -> CGPoint {
        let a = (degrees - 90) * .pi / 180
        return CGPoint(x: centre.x + radius * CGFloat(cos(a)), y: centre.y + radius * CGFloat(sin(a)))
    }

    /// Something pinned to the recording at a time.
    struct Pin: Equatable, Identifiable, Sendable {
        enum Kind: Equatable, Sendable { case mark, photo, file }
        let id: String
        let time: Double
        let kind: Kind
    }

    /// A pin where the platter draws it.
    struct PlacedPin: Equatable, Identifiable, Sendable {
        let pin: Pin
        /// `0..<360`. A pin at the very end stands just short of twelve o'clock, not on the start.
        let degrees: Double
        /// Which ring it stands on: 0 is the rim, 1 is one step further out.
        let lane: Int

        var id: String { pin.id }
    }

    /// Stands each pin at its own time round the rim, oldest first. Pins closer together than
    /// `minimumSeparation` degrees step out to the next lane, alternately, so neighbours do not
    /// cover each other. A pin outside the recording is held at its nearest end.
    static func place(
        _ pins: [Pin], duration: Double, minimumSeparation: Double = 11, lanes: Int = 2
    ) -> [PlacedPin] {
        guard duration > 0 else { return [] }
        let ordered = pins.sorted { $0.time != $1.time ? $0.time < $1.time : $0.id < $1.id }
        var lastInLane = Array(repeating: -Double.infinity, count: max(1, lanes))
        var placed: [PlacedPin] = []
        for pin in ordered {
            let degrees = min(359.5, angle(forTime: pin.time, duration: duration))
            // The first lane with room, else the one whose last pin is furthest behind.
            let lane = lastInLane.firstIndex { degrees - $0 >= minimumSeparation }
                ?? lastInLane.indices.min { lastInLane[$0] < lastInLane[$1] } ?? 0
            lastInLane[lane] = degrees
            placed.append(PlacedPin(pin: pin, degrees: degrees, lane: lane))
        }
        return placed
    }
}

// MARK: - Hour platter (Ambient)

/// The arithmetic of the Ambient platter: one turn is sixty minutes of listening.
enum HourPlatterMath {
    static let turnSeconds: Double = 3600

    /// How far round the current turn `elapsed` seconds of listening has come: `0..<360`.
    static func sweep(elapsed: Double) -> Double {
        guard elapsed.isFinite, elapsed > 0 else { return 0 }
        return elapsed.truncatingRemainder(dividingBy: turnSeconds) / turnSeconds * 360
    }

    /// When the turn being drawn began: listening started at `start`, and a new turn begins
    /// every hour after it.
    static func turnStart(listeningSince start: Date, now: Date) -> Date {
        let elapsed = max(0, now.timeIntervalSince(start))
        return start.addingTimeInterval((elapsed / turnSeconds).rounded(.down) * turnSeconds)
    }

    /// Which of `count` equal lamps round the turn are lit: one per stretch of the hour that any
    /// of `spans` reaches into. Nothing after `now` is lit.
    static func litLamps(
        count: Int, turnStart: Date, now: Date, spans: [ClosedRange<Date>]
    ) -> [Bool] {
        guard count > 0 else { return [] }
        var lit = Array(repeating: false, count: count)
        let slot = turnSeconds / Double(count)
        let turnEnd = min(now, turnStart.addingTimeInterval(turnSeconds))
        for span in spans {
            let from = max(span.lowerBound, turnStart)
            let to = min(span.upperBound, turnEnd)
            guard from <= to else { continue }
            let first = Int((from.timeIntervalSince(turnStart) / slot).rounded(.down))
            let last = Int((to.timeIntervalSince(turnStart) / slot).rounded(.down))
            for index in max(0, first)...min(count - 1, max(first, last)) where index < count {
                lit[index] = true
            }
        }
        return lit
    }
}

// MARK: - Levels

/// A short rolling history of a live level, for a waveform that scrolls as the room is heard.
struct DeckLevelHistory: Equatable {
    private(set) var values: [Float]
    /// How many levels were ever pushed: where a ring that goes round and round has got to.
    private(set) var total = 0
    let capacity: Int

    init(capacity: Int) {
        self.capacity = max(1, capacity)
        values = []
    }

    mutating func push(_ level: Float) {
        values.append(min(1, max(0, level.isFinite ? level : 0)))
        total += 1
        if values.count > capacity { values.removeFirst(values.count - capacity) }
    }

    /// The levels as a ring of `slots` marks that is written round and round: the newest value
    /// sits at `head`, older ones behind it, and the `gap` marks ahead of it are still (nil),
    /// so the eye can find where the ring is being written.
    func ring(slots: Int, gap: Int) -> (marks: [Float?], head: Int) {
        guard slots > 0 else { return ([], 0) }
        var marks = [Float?](repeating: nil, count: slots)
        let head = total == 0 ? 0 : (total - 1) % slots
        let kept = min(values.count, max(0, slots - max(0, gap)))
        for back in 0..<kept {
            let slot = ((head - back) % slots + slots) % slots
            marks[slot] = values[values.count - 1 - back]
        }
        return (marks, head)
    }

    /// The newest `count` values, oldest first, padded with silence at the front.
    func tail(_ count: Int) -> [Float] {
        guard count > 0 else { return [] }
        let recent = values.suffix(count)
        return Array(repeating: 0, count: count - recent.count) + recent
    }
}

enum DeckLevelMath {
    /// A level in `0...1` as decibels below full scale, floored at −60.
    static func decibels(_ level: Float) -> Int {
        guard level > 0.001 else { return -60 }
        return max(-60, Int((20 * log10(Double(min(1, level)))).rounded()))
    }

    /// How many of `segments` meter lamps a level lights.
    static func litSegments(_ level: Float, of segments: Int) -> Int {
        guard segments > 0, level.isFinite else { return 0 }
        return min(segments, max(0, Int((Double(min(1, max(0, level))) * Double(segments)).rounded())))
    }
}
