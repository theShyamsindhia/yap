import CoreGraphics
import Foundation

// What the open space of a keyboard with no letters on it shows: which things there are to
// choose from, where the choice is kept, and the shapes and numbers each is drawn from.
// Drawing them is `YapBlankCanvasOverlayView`.

public enum YapBlankCanvasMode: String, CaseIterable, Codable, Identifiable, Sendable {
    /// Nothing extra.
    case clean
    /// One calm line across the keys that moves with your voice.
    case voiceWave
    /// Today's Vibes colors, breathed onto the glass.
    case vibesWash
    /// The time and the date.
    case minimalClock
    /// A row of ticks that answers to how fast you type.
    case rhythmPulse
    /// Contour lines, as on a map.
    case topographic

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .clean: return "Pure Blank"
        case .voiceWave: return "Voice Hairline"
        case .vibesWash: return "Vibes Cover Wash"
        case .minimalClock: return "Minimal Clock"
        case .rhythmPulse: return "Typing Rhythm"
        case .topographic: return "Topographic Grain"
        }
    }

    /// One line under the title.
    public var summary: String {
        switch self {
        case .clean: return "Nothing extra"
        case .voiceWave: return "A calm line that follows your voice"
        case .vibesWash: return "A hint of today’s Vibes colors"
        case .minimalClock: return "The time and date, very quietly"
        case .rhythmPulse: return "Ticks that keep pace with your typing"
        case .topographic: return "Fine contour lines"
        }
    }

    /// How strongly it is drawn while nothing is going on, 0 to 1.
    public var restOpacity: Double {
        switch self {
        case .clean: return 0
        case .voiceWave: return 0.16
        case .vibesWash: return 0.12
        case .minimalClock: return 0.15
        case .rhythmPulse: return 0.12
        case .topographic: return 0.08
        }
    }

    /// And while it has something to answer to: a voice, or a key. The others never change.
    public var liveOpacity: Double {
        switch self {
        case .voiceWave: return 0.55
        case .rhythmPulse: return 0.42
        default: return restOpacity
        }
    }
}

/// The choice as it is kept. A mode this build does not know reads as `clean`.
public struct YapBlankCanvasStyle: Codable, Hashable, Sendable {
    public var mode: YapBlankCanvasMode

    public static let `default` = YapBlankCanvasStyle()

    public init(mode: YapBlankCanvasMode = .clean) {
        self.mode = mode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = (try? c.decodeIfPresent(YapBlankCanvasMode.self, forKey: .mode)) ?? .clean
    }
}

// MARK: - Where It Is Kept

/// Beside `YapKeyboardPreferences` and kept as they are: a file in the container, and a
/// second copy in the App Group's defaults for a process that cannot read the file.
public extension YapSharedStore {
    static let blankCanvasStyleKey = "yap.shared.blankCanvas.v1"

    private var blankCanvasDefaults: UserDefaults? {
        isUsingAppGroupContainer ? UserDefaults(suiteName: appGroupID) : nil
    }

    /// `clean` before anything was chosen, and when what was cannot be read.
    func loadBlankCanvasStyle() -> YapBlankCanvasStyle {
        let decoder = JSONDecoder()
        if let data = try? readFile(named: "\(Self.blankCanvasStyleKey).json"),
           let style = try? decoder.decode(YapBlankCanvasStyle.self, from: data) {
            return style
        }
        if let data = blankCanvasDefaults?.data(forKey: Self.blankCanvasStyleKey),
           let style = try? decoder.decode(YapBlankCanvasStyle.self, from: data) {
            return style
        }
        return .default
    }

    /// Saves the choice and tells the keyboard (`keyboardPreferencesChanged`). Returns
    /// whether it can be read back.
    @discardableResult
    func saveBlankCanvasStyle(_ style: YapBlankCanvasStyle) -> Bool {
        guard let data = try? JSONEncoder().encode(style) else { return false }
        var isSaved = (try? writeFile(data, named: "\(Self.blankCanvasStyleKey).json")) != nil
        if let defaults = blankCanvasDefaults {
            defaults.set(data, forKey: Self.blankCanvasStyleKey)
            isSaved = true
        }
        postIfNotifying(.keyboardPreferencesChanged)
        return isSaved
    }

    /// For a control in Settings to bind to.
    var blankCanvasMode: YapBlankCanvasMode {
        get { loadBlankCanvasStyle().mode }
        set {
            var style = loadBlankCanvasStyle()
            guard style.mode != newValue else { return }
            style.mode = newValue
            saveBlankCanvasStyle(style)
        }
    }
}

// MARK: - Shapes

public enum YapBlankCanvasGeometry {
    /// The voice line from the left edge to the right, flat at both ends.
    ///
    /// The number of points depends on the width alone, so one line can be animated into
    /// another.
    ///
    /// - Parameters:
    ///   - level: 0 for silence, which is still not quite a straight line, to 1.
    ///   - phase: in radians: moves the waves along.
    public static func wave(in size: CGSize, level: Double, phase: Double) -> [CGPoint] {
        guard isUsable(size) else { return [] }
        let level = level.isFinite ? min(max(level, 0), 1) : 0
        let phase = phase.isFinite ? phase : 0
        let height = Double(size.height)
        let reach = height * (0.02 + 0.20 * level)
        let steps = max(16, Int(size.width / 4))
        return (0...steps).map { step in
            let t = Double(step) / Double(steps)
            let envelope = pow(sin(.pi * t), 2)
            let swell = 0.7 * sin(2 * .pi * 2.5 * t - phase) + 0.3 * sin(2 * .pi * 4.7 * t - 1.6 * phase + 1.3)
            return CGPoint(x: Double(size.width) * t, y: height / 2 + reach * envelope * swell)
        }
    }

    /// Closed contour lines round a point a little off the middle, the innermost first. The
    /// same every time: they are part of the keyboard, not a picture that changes.
    public static func contours(in size: CGSize, count: Int = 9, steps: Int = 72) -> [[CGPoint]] {
        guard isUsable(size), count > 0, steps > 2 else { return [] }
        let (width, height) = (Double(size.width), Double(size.height))
        return (1...count).map { ring in
            let share = Double(ring) / Double(count)
            // Each a little different from the last, and never so much that two would cross.
            let drift = share * 1.4
            return (0..<steps).map { step in
                let angle = 2 * Double.pi * Double(step) / Double(steps)
                let bend = 1 + 0.10 * sin(2 * angle + 0.6 + drift) + 0.05 * sin(3 * angle + 2.1 - drift)
                return CGPoint(
                    x: width * (0.46 + 0.66 * share * bend * cos(angle)),
                    y: height * (0.54 + 0.72 * share * bend * sin(angle))
                )
            }
        }
    }

    private static func isUsable(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 1 && size.height > 1
    }
}

// MARK: - Typing Rhythm

/// How fast keys have been coming. It is told when a key was typed and never which, and
/// keeps no more than the last few times, in memory.
public struct YapTypingCadence: Equatable, Sendable {
    /// Times kept.
    public static let window = 12
    /// A gap longer than this is a stop, and what comes after it a new run.
    public static let longestGap: TimeInterval = 2
    /// Every tick is lit from here on.
    public static let fullPace = 80.0

    private var times: [TimeInterval] = []

    public init() {}

    public mutating func note(at time: TimeInterval) {
        guard time.isFinite else { return }
        if let last = times.last, time < last || time - last > Self.longestGap {
            times.removeAll(keepingCapacity: true)
        }
        times.append(time)
        if times.count > Self.window { times.removeFirst(times.count - Self.window) }
    }

    /// Words a minute, five keys to a word. 0 until there have been three keys in a run, and
    /// again once the run is over.
    public func wordsPerMinute(at now: TimeInterval) -> Double {
        guard times.count > 2, let first = times.first, let last = times.last,
              now.isFinite, now - last <= Self.longestGap, last > first else { return 0 }
        return Double(times.count - 1) / 5 * 60 / (last - first)
    }

    /// How many of `count` ticks are lit: one for any key at all.
    public func litTicks(of count: Int, at now: TimeInterval) -> Int {
        guard count > 0, let last = times.last, now.isFinite, now - last <= Self.longestGap else { return 0 }
        let share = min(wordsPerMinute(at: now) / Self.fullPace, 1)
        return min(max(1, Int((share * Double(count)).rounded())), count)
    }
}

// MARK: - Clock

public struct YapBlankCanvasClock {
    private let time = DateFormatter()
    private let day = DateFormatter()
    private let calendar: Calendar

    public init(locale: Locale = .current, timeZone: TimeZone = .current) {
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        self.calendar = calendar
        // `J` is the hour as the region counts it, 12 or 24, without an AM or a PM.
        for (formatter, template) in [(time, "Jmm"), (day, "EEEEMMMMd")] {
            formatter.locale = locale
            formatter.timeZone = timeZone
            formatter.setLocalizedDateFormatFromTemplate(template)
        }
    }

    public func timeText(_ date: Date) -> String { time.string(from: date) }
    public func dayText(_ date: Date) -> String { day.string(from: date) }

    /// When the time it shows is next out of date: the only moments a clock has to be redrawn.
    public func nextMinute(after date: Date) -> Date {
        calendar.nextDate(after: date, matching: DateComponents(second: 0), matchingPolicy: .nextTime)
            ?? date.addingTimeInterval(60)
    }
}

// MARK: - Vibes Wash

public enum YapBlankCanvasWash {
    /// The colors of today's cover. `nil` on a day without one, when the wash is the
    /// theme's accent.
    public static func colors(from snapshot: YapVibesSnapshot?, now: Date = Date()) -> [YapThemeColor]? {
        guard let snapshot else { return nil }
        // Days are named in the time zone of whoever worked them out.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: snapshot.timeZone) ?? .current
        let today = YapVibesDates.dayKey(for: now, calendar: calendar)
        guard let palette = snapshot.days.first(where: { $0.date == today })?.palette else { return nil }
        return [palette.dominant, palette.secondary, palette.accent].map {
            YapThemeColor(red: $0.r, green: $0.g, blue: $0.b)
        }
    }
}
