import Foundation

// What Yap's widgets show, as plain values.
//
// The widgets are drawn in the widget extension, where no test target reaches, so what
// they say is decided here: `YapWidgetSnapshotBuilder` turns what is in the shared store
// into one snapshot per widget, and a widget only lays that snapshot out. With Privacy Lock
// on, a snapshot holds nothing that was said, read or photographed, and no computer's
// name: it never reaches a view at all.

// MARK: - Kinds

/// The `kind` of each widget. A kind is what the system knows a widget by, so these never
/// change once a build has shipped.
public enum YapWidgetKind {
    public static let launchpad = "com.yap-dictate.ios.widget.launchpad"
    public static let catchUp = "com.yap-dictate.ios.widget.catchup"
    public static let vibes = "com.yap-dictate.ios.widget.vibes"
    public static let dictation = "com.yap-dictate.ios.widget.dictation"
    public static let stats = "com.yap-dictate.ios.widget.stats"
    public static let visuals = "com.yap-dictate.ios.widget.visuals"
    public static let compute = "com.yap-dictate.ios.widget.compute"

    public static let allKinds: [String] = [launchpad, catchUp, vibes, dictation, stats, visuals, compute]
}

// MARK: - Words Every Widget Shares

/// What a widget says in place of something Privacy Lock hides.
public enum YapWidgetPrivacy {
    /// The title of a locked widget.
    public static let lockedTitle = "Locked in Yap"
    /// On a day Today's Vibe draws without its cover.
    public static let lockIsOn = "Privacy Lock is on"
    /// In place of one paired computer's name.
    public static let computerLabel = "Paired computer"
    /// The symbol in place of the one a computer goes by, with Privacy Lock on: the one the
    /// user chose can say which computer it is as well as its name does.
    public static let computerSymbolName = "desktopcomputer"
    /// In place of the names of the models a paired computer runs.
    public static let protectedModels = "Protected"
    /// In place of the name of the speech model on this device.
    public static let localEngine = "Local engine"

    /// In place of a computer's name, or of several: "Paired computer", "2 computers".
    public static func computersLabel(count: Int) -> String {
        count > 1 ? "\(count) computers" : computerLabel
    }
}

// MARK: - Links

/// The `yap://` links a widget opens Yap with.
public enum YapWidgetLink {
    public static let scheme = "yap"

    public static let liveSession = url("live-session")
    public static let dictate = url("dictate")
    public static let quickDictate = url("quick-dictate")
    public static let camera = url("camera")
    public static let keyboard = url("keyboard")
    public static let markMoment = url("mark-moment")
    public static let compute = url("compute")
    public static let ambient = url("ambient")
    public static let vibes = url("vibes")
    public static let history = url("history")
    public static let catchUp = url("catchup")

    public enum VibesFocus: String, Sendable {
        case persona
        case trends
    }

    /// `yap://catchup?window=10`.
    public static func catchUp(window: YapCatchUpWindow) -> URL {
        url("catchup", [("window", "\(window.minutes)")])
    }

    /// `yap://vibes?day=2026-01-15`. The plain Vibes link for anything that is not a day.
    public static func vibes(day: String?) -> URL {
        guard let day, isDayKey(day) else { return vibes }
        return url("vibes", [("day", day)])
    }

    /// `yap://vibes?focus=persona`.
    public static func vibes(focus: VibesFocus) -> URL {
        url("vibes", [("focus", focus.rawValue)])
    }

    /// `yap://history?id=<uuid>`, or the whole history.
    public static func history(id: UUID?) -> URL {
        guard let id else { return history }
        return url("history", [("id", id.uuidString)])
    }

    /// `yap://ambient?section=visuals&id=<uuid>`: one photo in the timeline, or the photos.
    public static func visualNote(id: UUID?) -> URL {
        var query = [("section", "visuals")]
        if let id { query.append(("id", id.uuidString)) }
        return url("ambient", query)
    }

    /// A place in Yap one of these links leads to. The links that start something
    /// (`quick-dictate`, `camera`, `mark-moment`, `catchup`, `live-session`) are not
    /// places and are not here.
    public enum Destination: Equatable, Sendable {
        /// The Vibes tab: one day's page, the persona, or the trends.
        case vibes(day: String?, focus: VibesFocus?)
        /// The dictations on the Dictate tab, or one of them in full.
        case history(id: UUID?)
        /// The Ambient tab.
        case ambient
        /// The photos in the Ambient timeline, or one of them.
        case visualNotes(id: UUID?)
        /// Compute, in Settings.
        case compute
    }

    /// Reads a link back: where `yap://vibes`, `yap://history`, `yap://ambient` and
    /// `yap://compute` lead, with what their queries name. `nil` for any other link.
    ///
    /// A query that names nothing Yap can show is dropped and the rest of the link still
    /// counts: a day that is not a day opens Vibes, an id that is not an id opens the list.
    /// A photo is named by `id`, and by `visual` as well.
    public static func destination(for url: URL) -> Destination? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first(where: { $0.name == name })?.value
        }
        switch url.host?.lowercased() ?? "" {
        case "vibes":
            return .vibes(
                day: value("day").flatMap { isDayKey($0) ? $0 : nil },
                focus: value("focus").flatMap(VibesFocus.init(rawValue:))
            )
        case "history":
            return .history(id: value("id").flatMap(UUID.init(uuidString:)))
        case "ambient":
            let photo = value("visual") ?? value("id")
            guard value("section") == "visuals" || value("visual") != nil else { return .ambient }
            return .visualNotes(id: photo.flatMap(UUID.init(uuidString:)))
        case "compute":
            return .compute
        default:
            return nil
        }
    }

    /// `yyyy-MM-dd` and nothing else.
    public static func isDayKey(_ text: String) -> Bool {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2 else { return false }
        return parts.allSatisfy { $0.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 } }
    }

    private static func url(_ host: String, _ query: [(String, String)] = []) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        if !query.isEmpty {
            components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        }
        // A scheme, a fixed host and a query that was just escaped always make a URL.
        return components.url ?? URL(fileURLWithPath: "/")
    }
}

// MARK: - What Was Pressed On A Widget

/// The range Voice Rhythm counts over.
public enum YapWidgetStatsWindow: String, Codable, CaseIterable, Identifiable, Sendable {
    case today
    case week
    case month

    public var id: String { rawValue }

    public var days: Int {
        switch self {
        case .today: return 1
        case .week: return 7
        case .month: return 30
        }
    }

    /// The pill: "Today", "7D", "30D".
    public var shortLabel: String {
        switch self {
        case .today: return "Today"
        case .week: return "7D"
        case .month: return "30D"
        }
    }

    public var displayTitle: String {
        switch self {
        case .today: return "Today"
        case .week: return "Last 7 Days"
        case .month: return "Last 30 Days"
        }
    }

    /// Today, then 7 days, then 30, then today again.
    public var next: YapWidgetStatsWindow {
        switch self {
        case .today: return .week
        case .week: return .month
        case .month: return .today
        }
    }
}

/// A Copy button on a widget was pressed: for a few seconds it shows a checkmark.
public struct YapWidgetCopyFeedback: Codable, Equatable, Sendable {
    /// How long the checkmark shows.
    public static let lifetime: TimeInterval = 3.5
    /// The Quick Catch-Up widget's Copy button.
    public static let catchUpKey = "catchup"

    /// The Copy button of one dictation.
    public static func dictationKey(_ id: UUID) -> String {
        "dictation:\(id.uuidString.lowercased())"
    }

    /// Which button: `catchUpKey` or `dictationKey(_:)`.
    public var targetKey: String
    public var copiedAt: Date

    public init(targetKey: String, copiedAt: Date = Date()) {
        self.targetKey = targetKey
        self.copiedAt = copiedAt
    }

    public var expiresAt: Date {
        copiedAt.addingTimeInterval(Self.lifetime)
    }

    /// A press from the future means the clock was changed; it is not shown.
    public func isActive(now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(copiedAt)
        return age >= -1 && age < Self.lifetime
    }

    public func isActive(for key: String, now: Date = Date()) -> Bool {
        targetKey == key && isActive(now: now)
    }

    private enum CodingKeys: String, CodingKey {
        case targetKey, copiedAt
    }

    // Seconds since 1970 as they are: the checkmark lasts 3.5 seconds, and a date written
    // as ISO 8601 loses up to one of them.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        targetKey = try c.decode(String.self, forKey: .targetKey)
        copiedAt = Date(timeIntervalSince1970: try c.decode(Double.self, forKey: .copiedAt))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(targetKey, forKey: .targetKey)
        try c.encode(copiedAt.timeIntervalSince1970, forKey: .copiedAt)
    }
}

/// What the buttons on the widgets were last set to. Written by the widget extension and
/// read back when it draws; Yap itself never needs it.
public struct YapWidgetInteractionState: Codable, Equatable, Sendable {
    /// The file it is kept in, in the shared container. Never mirrored to the defaults.
    public static let storageKey = "yap.shared.widgetInteraction.v1"

    /// The 5m / 10m / 15m pills of a Quick Catch-Up widget left on its interactive window.
    public var catchUpWindowOverride: YapCatchUpWindow?
    /// The Today / 7D / 30D pill of a Voice Rhythm widget left on its interactive range.
    public var statsWindowOverride: YapWidgetStatsWindow?
    public var copyFeedback: YapWidgetCopyFeedback?

    public init(
        catchUpWindowOverride: YapCatchUpWindow? = nil,
        statsWindowOverride: YapWidgetStatsWindow? = nil,
        copyFeedback: YapWidgetCopyFeedback? = nil
    ) {
        self.catchUpWindowOverride = catchUpWindowOverride
        self.statsWindowOverride = statsWindowOverride
        self.copyFeedback = copyFeedback
    }

    /// A value a newer build wrote and this one does not know is left out, one by one.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        catchUpWindowOverride = try? c.decodeIfPresent(YapCatchUpWindow.self, forKey: .catchUpWindowOverride)
        statsWindowOverride = try? c.decodeIfPresent(YapWidgetStatsWindow.self, forKey: .statsWindowOverride)
        copyFeedback = try? c.decodeIfPresent(YapWidgetCopyFeedback.self, forKey: .copyFeedback)
    }

    /// The press still showing its checkmark, if there is one.
    public func activeCopyFeedback(now: Date = Date()) -> YapWidgetCopyFeedback? {
        guard let copyFeedback, copyFeedback.isActive(now: now) else { return nil }
        return copyFeedback
    }
}

// MARK: - What A Widget Is Set To Show

/// "View" on Today's Vibe.
public enum YapWidgetVibesStyle: String, Codable, CaseIterable, Sendable {
    case todayCover
    case persona
    case weeklyMoods
    case recentGallery
}

/// "Source Filter" on Recent Dictations.
public enum YapWidgetDictationSourceFilter: String, Codable, CaseIterable, Sendable {
    case all
    /// Everything said into this device, Yap Keyboard included.
    case thisDevice
    /// What arrived from a paired computer.
    case computer
    case keyboard

    public func includes(_ source: YapDictationSource) -> Bool {
        switch self {
        case .all: return true
        case .thisDevice: return source != .mac
        case .computer: return source == .mac
        case .keyboard: return source == .keyboard
        }
    }
}

/// "Filter" on Visual Notes.
public enum YapWidgetVisualKindFilter: String, Codable, CaseIterable, Sendable {
    case whiteboardsAndSlides
    case all
    case whiteboards
    case slides

    public func includes(_ kind: YapVisualMomentKind) -> Bool {
        switch self {
        case .whiteboardsAndSlides: return kind.isMeetingMaterial
        case .all: return true
        case .whiteboards: return kind == .whiteboard
        case .slides: return kind == .slide
        }
    }
}

// MARK: - When A Widget Is Drawn Again

/// The entries of one timeline, and when the system should ask for the next.
public struct YapWidgetRefreshPlan: Equatable, Sendable {
    /// When each entry starts. The first is always now.
    public var entryDates: [Date]
    /// When to ask again. `nil`: not until Yap says something changed.
    public var reloadAfter: Date?

    public init(entryDates: [Date], reloadAfter: Date?) {
        self.entryDates = entryDates
        self.reloadAfter = reloadAfter
    }
}

// MARK: - Yap Launchpad

public struct YapLaunchpadWidgetSnapshot: Equatable, Sendable {
    /// What is running: a dictation before a meeting before Ambient Listening before the
    /// keyboard voice bridge. `nil` when nothing is.
    public var activeMode: YapLiveSessionMode?
    public var isDictating: Bool
    public var isAmbientOn: Bool
    public var isMeetingOn: Bool
    public var isBridgeWarm: Bool
    /// When the voice bridge cools, while it is warm.
    public var bridgeWarmUntil: Date?
    /// The Primary Sync computer's name, `YapWidgetPrivacy.computerLabel` with Privacy Lock
    /// on, `nil` when none is paired.
    public var computerLabel: String?
    /// The symbol that computer goes by (`YapPairedMac.resolvedIconSymbolName`), a plain
    /// computer with Privacy Lock on, `nil` when none is paired.
    public var computerSymbolName: String?
    /// "Auto" or "On-Device": where voice is processed.
    public var routeLabel: String
    public var isPrivacyLocked: Bool

    public init(
        activeMode: YapLiveSessionMode? = nil,
        isDictating: Bool = false,
        isAmbientOn: Bool = false,
        isMeetingOn: Bool = false,
        isBridgeWarm: Bool = false,
        bridgeWarmUntil: Date? = nil,
        computerLabel: String? = nil,
        computerSymbolName: String? = nil,
        routeLabel: String = YapComputeWidgetSnapshot.onDeviceLabel,
        isPrivacyLocked: Bool = false
    ) {
        self.activeMode = activeMode
        self.isDictating = isDictating
        self.isAmbientOn = isAmbientOn
        self.isMeetingOn = isMeetingOn
        self.isBridgeWarm = isBridgeWarm
        self.bridgeWarmUntil = bridgeWarmUntil
        self.computerLabel = computerLabel
        self.computerSymbolName = computerSymbolName
        self.routeLabel = routeLabel
        self.isPrivacyLocked = isPrivacyLocked
    }

    /// The microphone is being recorded: a dictation, a meeting or Ambient Listening.
    public var isCapturing: Bool {
        isDictating || isMeetingOn || isAmbientOn
    }

    /// Ambient Listening or a meeting: there is a conversation to mark a moment in.
    public var canMarkMoment: Bool {
        isMeetingOn || isAmbientOn
    }

    /// "Studio · Auto", "Paired computer · Auto", "On-Device".
    public var computeLine: String {
        guard let computerLabel else { return routeLabel }
        return "\(computerLabel) · \(routeLabel)"
    }

    /// Nothing changes by itself while idle. A warm voice bridge cools at a known time.
    public func refreshPlan(now: Date) -> YapWidgetRefreshPlan {
        guard isBridgeWarm, let bridgeWarmUntil, bridgeWarmUntil > now else {
            return YapWidgetRefreshPlan(entryDates: [now], reloadAfter: nil)
        }
        return YapWidgetRefreshPlan(entryDates: [now], reloadAfter: bridgeWarmUntil)
    }
}

// MARK: - Quick Catch-Up

/// What a Catch-Up bullet is about, read off its first words.
public enum YapWidgetBulletTag: String, CaseIterable, Sendable {
    case decision
    case action
    case openQuestion
    case whiteboard
    case slide
    case photo

    public var label: String {
        switch self {
        case .decision: return "Decision"
        case .action: return "Action"
        case .openQuestion: return "Open Q"
        case .whiteboard: return "Whiteboard"
        case .slide: return "Slide"
        case .photo: return "Photo"
        }
    }

    public var symbolName: String {
        switch self {
        case .decision: return YapSoundTag.decision.symbolName
        case .action: return YapSoundTag.actionItem.symbolName
        case .openQuestion: return YapSoundTag.question.symbolName
        case .whiteboard: return YapVisualMomentKind.whiteboard.symbolName
        case .slide: return YapVisualMomentKind.slide.symbolName
        case .photo: return YapVisualMomentKind.ambientPhoto.symbolName
        }
    }

    /// "Decision (Maya): Ship Friday" → `.decision`, "Ship Friday" with "Maya" left in the
    /// body as "Maya: Ship Friday". A bullet that starts with no tag is returned as it is.
    public static func parse(_ bullet: String) -> (tag: YapWidgetBulletTag?, body: String) {
        for tag in allCases where bullet.hasPrefix(tag.label) {
            let rest = bullet.dropFirst(tag.label.count)
            if rest.hasPrefix(": ") {
                return (tag, String(rest.dropFirst(2)))
            }
            if rest.hasPrefix(" ("), let close = rest.range(of: "): ") {
                let speaker = rest[rest.index(rest.startIndex, offsetBy: 2)..<close.lowerBound]
                return (tag, "\(speaker): \(rest[close.upperBound...])")
            }
        }
        return (nil, bullet)
    }
}

public struct YapCatchUpWidgetSnapshot: Equatable, Sendable {
    /// At most this many bullets, whatever the summary holds.
    public static let bulletLimit = 4

    public var window: YapCatchUpWindow
    /// The widget is left on its interactive window: the 5m / 10m / 15m pills are shown.
    public var isWindowInteractive: Bool
    /// Ambient Listening or a meeting is capturing right now.
    public var isLiveListening: Bool
    public var isPrivacyLocked: Bool
    /// Nothing was said and nothing was photographed in the window.
    public var isEmpty: Bool
    public var headline: String
    public var bullets: [String]
    public var turnCount: Int
    public var speakerCount: Int
    public var visualNoteCount: Int
    public var timeSpan: String
    /// The Copy button was pressed a moment ago.
    public var isCopiedFeedbackActive: Bool
    /// When that checkmark goes away.
    public var copyFeedbackExpiresAt: Date?
    /// When the oldest thing in the summary falls out of the window.
    public var oldestEventExpiresAt: Date?

    public init(
        window: YapCatchUpWindow,
        isWindowInteractive: Bool = true,
        isLiveListening: Bool = false,
        isPrivacyLocked: Bool = false,
        isEmpty: Bool = true,
        headline: String = "",
        bullets: [String] = [],
        turnCount: Int = 0,
        speakerCount: Int = 0,
        visualNoteCount: Int = 0,
        timeSpan: String = "",
        isCopiedFeedbackActive: Bool = false,
        copyFeedbackExpiresAt: Date? = nil,
        oldestEventExpiresAt: Date? = nil
    ) {
        self.window = window
        self.isWindowInteractive = isWindowInteractive
        self.isLiveListening = isLiveListening
        self.isPrivacyLocked = isPrivacyLocked
        self.isEmpty = isEmpty
        self.headline = headline
        self.bullets = bullets
        self.turnCount = turnCount
        self.speakerCount = speakerCount
        self.visualNoteCount = visualNoteCount
        self.timeSpan = timeSpan
        self.isCopiedFeedbackActive = isCopiedFeedbackActive
        self.copyFeedbackExpiresAt = copyFeedbackExpiresAt
        self.oldestEventExpiresAt = oldestEventExpiresAt
    }

    /// There is something to copy. Never with Privacy Lock on.
    public var canCopy: Bool {
        !isPrivacyLocked && !isEmpty && !bullets.isEmpty
    }

    /// Ambient Listening or a meeting is running, so a moment can be marked.
    public var canMarkMoment: Bool {
        isLiveListening
    }

    /// How long a summary with nothing due to change is kept.
    public static let idleRefresh: TimeInterval = 30 * 60

    /// A checkmark goes away by itself, and so does a summary once what it is about is
    /// older than the window: neither needs Yap to be running.
    public func refreshPlan(now: Date) -> YapWidgetRefreshPlan {
        if isCopiedFeedbackActive, let copyFeedbackExpiresAt, copyFeedbackExpiresAt > now {
            return YapWidgetRefreshPlan(entryDates: [now, copyFeedbackExpiresAt], reloadAfter: copyFeedbackExpiresAt)
        }
        if let oldestEventExpiresAt, oldestEventExpiresAt > now {
            return YapWidgetRefreshPlan(entryDates: [now], reloadAfter: oldestEventExpiresAt)
        }
        return YapWidgetRefreshPlan(entryDates: [now], reloadAfter: now.addingTimeInterval(Self.idleRefresh))
    }
}

// MARK: - Today's Vibe

/// One day in the "Recent Days" row.
public struct YapVibesWidgetDayTile: Equatable, Identifiable, Sendable {
    /// `yyyy-MM-dd`.
    public var date: String
    /// "Today", "Yesterday", "Jan 14".
    public var label: String
    public var title: String
    public var mood: YapVibeMood?
    public var chillScore: Int?
    public var artworkFileURL: URL?
    public var palette: YapVibesPalette

    public var id: String { date }

    public init(
        date: String,
        label: String,
        title: String,
        mood: YapVibeMood? = nil,
        chillScore: Int? = nil,
        artworkFileURL: URL? = nil,
        palette: YapVibesPalette
    ) {
        self.date = date
        self.label = label
        self.title = title
        self.mood = mood
        self.chillScore = chillScore
        self.artworkFileURL = artworkFileURL
        self.palette = palette
    }
}

public struct YapVibesWidgetSnapshot: Equatable, Sendable {
    public static let soundLimit = 3
    public static let recentDayLimit = 3
    public static let chillPointLimit = 7

    public var isPrivacyLocked: Bool
    /// Ambient moments are withheld: by Privacy Lock here, or by the paired computer.
    public var isAmbientLocked: Bool
    public var isEmpty: Bool
    public var featuredTitle: String
    /// A caption or an archetype. Never a caption with Privacy Lock on.
    public var featuredSubtitle: String?
    /// "Today", "Yesterday", "Jan 14", "Voice Persona", "Last 7 Days".
    public var dayLabel: String
    /// `yyyy-MM-dd` of the day shown, for the link into Vibes.
    public var dayKey: String?
    public var chillScore: Int?
    public var chillChange7D: Int?
    public var dominantMood: YapVibeMood?
    public var moodShares: [YapVibesMoodShare]
    public var topSounds: [YapVibesSoundTag]
    /// The last seven days, oldest first.
    public var dailyChillPoints: [YapVibesDailyPoint]
    /// A file the extension can read: a photo taken in Yap, or a cover mirrored for the
    /// widgets. Always `nil` with Privacy Lock on, here and on every one of `recentDays`.
    /// The widget reads `drawableArtworkFileURL`, never this.
    public var artworkFileURL: URL?
    public var palette: YapVibesPalette
    public var recentDays: [YapVibesWidgetDayTile]

    public init(
        isPrivacyLocked: Bool = false,
        isAmbientLocked: Bool = false,
        isEmpty: Bool = true,
        featuredTitle: String = "",
        featuredSubtitle: String? = nil,
        dayLabel: String = "",
        dayKey: String? = nil,
        chillScore: Int? = nil,
        chillChange7D: Int? = nil,
        dominantMood: YapVibeMood? = nil,
        moodShares: [YapVibesMoodShare] = [],
        topSounds: [YapVibesSoundTag] = [],
        dailyChillPoints: [YapVibesDailyPoint] = [],
        artworkFileURL: URL? = nil,
        palette: YapVibesPalette,
        recentDays: [YapVibesWidgetDayTile] = []
    ) {
        self.isPrivacyLocked = isPrivacyLocked
        self.isAmbientLocked = isAmbientLocked
        self.isEmpty = isEmpty
        self.featuredTitle = featuredTitle
        self.featuredSubtitle = featuredSubtitle
        self.dayLabel = dayLabel
        self.dayKey = dayKey
        self.chillScore = chillScore
        self.chillChange7D = chillChange7D
        self.dominantMood = dominantMood
        self.moodShares = moodShares
        self.topSounds = topSounds
        self.dailyChillPoints = dailyChillPoints
        self.artworkFileURL = artworkFileURL
        self.palette = palette
        self.recentDays = recentDays
    }

    /// Nothing is left to show that the lock allows: the widget draws its lock instead.
    public var showsLockedPlaceholder: Bool {
        isEmpty && (isPrivacyLocked || isAmbientLocked)
    }

    /// Privacy Lock is on and there is a day to show: every cover is drawn as the day's
    /// colors under a lock, and no picture is read.
    public var showsRedactedCovers: Bool {
        isPrivacyLocked && !isEmpty
    }

    /// The cover the widget may read. The builder hands over none with Privacy Lock on,
    /// and this holds whatever the snapshot was given: locked, there is no file to read.
    public var drawableArtworkFileURL: URL? {
        isPrivacyLocked ? nil : artworkFileURL
    }

    /// The same for one of `recentDays`.
    public func drawableArtworkFileURL(for day: YapVibesWidgetDayTile) -> URL? {
        isPrivacyLocked ? nil : day.artworkFileURL
    }

    /// "Today" becomes "Yesterday" at midnight.
    public func refreshPlan(now: Date, calendar: Calendar = .current) -> YapWidgetRefreshPlan {
        YapWidgetRefreshPlan(
            entryDates: [now],
            reloadAfter: YapWidgetSnapshotBuilder.startOfTomorrow(after: now, calendar: calendar)
        )
    }
}

// MARK: - Recent Dictations

public struct YapWidgetDictationRow: Equatable, Identifiable, Sendable {
    /// No preview is longer.
    public static let previewLimit = 240

    public var id: UUID
    public var preview: String
    public var wordCount: Int
    public var createdAt: Date
    public var sourceSymbol: String
    /// "Yap", "Keyboard", "Quick Dictate", "Computer".
    public var sourceLabel: String
    /// This row's Copy button was pressed a moment ago.
    public var isCopied: Bool

    public init(
        id: UUID,
        preview: String,
        wordCount: Int,
        createdAt: Date,
        sourceSymbol: String,
        sourceLabel: String,
        isCopied: Bool = false
    ) {
        self.id = id
        self.preview = preview
        self.wordCount = wordCount
        self.createdAt = createdAt
        self.sourceSymbol = sourceSymbol
        self.sourceLabel = sourceLabel
        self.isCopied = isCopied
    }
}

public struct YapDictationWidgetSnapshot: Equatable, Sendable {
    public static let itemLimit = 4

    public var isPrivacyLocked: Bool
    /// Newest first.
    public var items: [YapWidgetDictationRow]
    /// Dictations made today that pass the widget's filter.
    public var todayCount: Int
    /// When the checkmark on a Copy button goes away, while one is showing.
    public var copyFeedbackExpiresAt: Date?

    public init(
        isPrivacyLocked: Bool = false,
        items: [YapWidgetDictationRow] = [],
        todayCount: Int = 0,
        copyFeedbackExpiresAt: Date? = nil
    ) {
        self.isPrivacyLocked = isPrivacyLocked
        self.items = items
        self.todayCount = todayCount
        self.copyFeedbackExpiresAt = copyFeedbackExpiresAt
    }

    public var latest: YapWidgetDictationRow? {
        items.first
    }

    public var isEmpty: Bool {
        !isPrivacyLocked && items.isEmpty
    }

    /// "4m ago" has to move on, even when nothing is dictated.
    public static let idleRefresh: TimeInterval = 60 * 60

    public func refreshPlan(now: Date) -> YapWidgetRefreshPlan {
        if let copyFeedbackExpiresAt, copyFeedbackExpiresAt > now {
            return YapWidgetRefreshPlan(entryDates: [now, copyFeedbackExpiresAt], reloadAfter: copyFeedbackExpiresAt)
        }
        return YapWidgetRefreshPlan(entryDates: [now], reloadAfter: now.addingTimeInterval(Self.idleRefresh))
    }
}

// MARK: - Voice Rhythm

/// One bar of the seven-day chart.
public struct YapWidgetDayBar: Equatable, Identifiable, Sendable {
    /// `yyyy-MM-dd`.
    public var date: String
    /// "M", "T", "W".
    public var dayLetter: String
    /// Words spoken that day.
    public var value: Double
    /// 0…1 against the busiest of the seven days.
    public var normalizedHeight: Double
    public var mood: YapVibeMood?
    public var isToday: Bool

    public var id: String { date }

    public init(
        date: String,
        dayLetter: String,
        value: Double,
        normalizedHeight: Double,
        mood: YapVibeMood? = nil,
        isToday: Bool = false
    ) {
        self.date = date
        self.dayLetter = dayLetter
        self.value = value
        self.normalizedHeight = normalizedHeight
        self.mood = mood
        self.isToday = isToday
    }
}

public struct YapStatsWidgetSnapshot: Equatable, Sendable {
    public static let defaultDailyGoalWords = 1_000
    public static let soundLimit = 3

    public var isPrivacyLocked: Bool
    public var range: YapWidgetStatsWindow
    /// The widget is left on its interactive range: the pill cycles it.
    public var isRangeInteractive: Bool
    /// Words, dictations and minutes over `range`.
    public var wordCount: Int
    public var dictationCount: Int
    public var speakingMinutes: Double
    public var listeningMinutes: Double
    /// Words spoken today, whatever `range` is: what the goal is measured against.
    public var todayWordCount: Int
    public var activeStreakDays: Int
    public var chillScore: Int?
    /// 0…1 of the daily word goal, from today's words.
    public var goalProgress: Double
    public var dailyGoalWords: Int
    /// Seven days ending today, oldest first.
    public var last7DayBars: [YapWidgetDayBar]
    /// Thirty days ending today, oldest first, each 0…1.
    public var last30DayActivity: [Double]
    public var topSounds: [YapVibesSoundTag]

    public init(
        isPrivacyLocked: Bool = false,
        range: YapWidgetStatsWindow = .today,
        isRangeInteractive: Bool = true,
        wordCount: Int = 0,
        dictationCount: Int = 0,
        speakingMinutes: Double = 0,
        listeningMinutes: Double = 0,
        todayWordCount: Int = 0,
        activeStreakDays: Int = 0,
        chillScore: Int? = nil,
        goalProgress: Double = 0,
        dailyGoalWords: Int = YapStatsWidgetSnapshot.defaultDailyGoalWords,
        last7DayBars: [YapWidgetDayBar] = [],
        last30DayActivity: [Double] = [],
        topSounds: [YapVibesSoundTag] = []
    ) {
        self.isPrivacyLocked = isPrivacyLocked
        self.range = range
        self.isRangeInteractive = isRangeInteractive
        self.wordCount = wordCount
        self.dictationCount = dictationCount
        self.speakingMinutes = speakingMinutes
        self.listeningMinutes = listeningMinutes
        self.todayWordCount = todayWordCount
        self.activeStreakDays = activeStreakDays
        self.chillScore = chillScore
        self.goalProgress = goalProgress
        self.dailyGoalWords = dailyGoalWords
        self.last7DayBars = last7DayBars
        self.last30DayActivity = last30DayActivity
        self.topSounds = topSounds
    }

    /// "142" for 1,420 words against a goal of 1,000. Not capped, unlike `goalProgress`.
    public var goalPercent: Int {
        guard dailyGoalWords > 0 else { return 0 }
        return Int((Double(todayWordCount) / Double(dailyGoalWords) * 100).rounded())
    }

    /// Today's bar and today's count start again at midnight.
    public func refreshPlan(now: Date, calendar: Calendar = .current) -> YapWidgetRefreshPlan {
        YapWidgetRefreshPlan(
            entryDates: [now],
            reloadAfter: YapWidgetSnapshotBuilder.startOfTomorrow(after: now, calendar: calendar)
        )
    }
}

// MARK: - Visual Notes

public struct YapWidgetVisualRow: Equatable, Identifiable, Sendable {
    public var id: UUID
    public var kind: YapVisualMomentKind
    public var capturedAt: Date
    /// The photo, in the shared container.
    public var imageURL: URL?
    /// What was read in it, or what was said about it.
    public var ocrPreview: String?
    public var isSynced: Bool

    public init(
        id: UUID,
        kind: YapVisualMomentKind,
        capturedAt: Date,
        imageURL: URL? = nil,
        ocrPreview: String? = nil,
        isSynced: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.capturedAt = capturedAt
        self.imageURL = imageURL
        self.ocrPreview = ocrPreview
        self.isSynced = isSynced
    }
}

public struct YapVisualNotesWidgetSnapshot: Equatable, Sendable {
    public static let momentLimit = 3
    public static let previewLines = 2
    public static let previewLimit = 110

    public var isPrivacyLocked: Bool
    /// Newest first.
    public var moments: [YapWidgetVisualRow]
    /// Every photo that passes the widget's filter, not only the ones shown.
    public var totalCount: Int

    public init(isPrivacyLocked: Bool = false, moments: [YapWidgetVisualRow] = [], totalCount: Int = 0) {
        self.isPrivacyLocked = isPrivacyLocked
        self.moments = moments
        self.totalCount = totalCount
    }

    public var latest: YapWidgetVisualRow? {
        moments.first
    }

    public var isEmpty: Bool {
        !isPrivacyLocked && moments.isEmpty
    }

    /// "12m ago" has to move on.
    public static let idleRefresh: TimeInterval = 2 * 60 * 60

    public func refreshPlan(now: Date) -> YapWidgetRefreshPlan {
        YapWidgetRefreshPlan(entryDates: [now], reloadAfter: now.addingTimeInterval(Self.idleRefresh))
    }
}

// MARK: - Compute & Sync

public struct YapWidgetComputerRow: Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var isPrimary: Bool
    public var computeEnabled: Bool
    public var modelSummary: String
    /// The symbol this computer goes by; a plain computer with Privacy Lock on.
    public var symbolName: String

    public init(
        id: UUID,
        name: String,
        isPrimary: Bool,
        computeEnabled: Bool,
        modelSummary: String,
        symbolName: String = YapWidgetPrivacy.computerSymbolName
    ) {
        self.id = id
        self.name = name
        self.isPrimary = isPrimary
        self.computeEnabled = computeEnabled
        self.modelSummary = modelSummary
        self.symbolName = symbolName
    }
}

public struct YapComputeWidgetSnapshot: Equatable, Sendable {
    public static let computerLimit = 2
    public static let automaticLabel = "Auto"
    public static let onDeviceLabel = "On-Device"
    public static let automaticTitle = "Automatic"
    public static let onDeviceTitle = "This Device Only"

    public var isPrivacyLocked: Bool
    public var isPaired: Bool
    public var pairedCount: Int
    /// The Primary Sync computer's name. With Privacy Lock on, "Paired computer" or
    /// "2 computers". `nil` when none is paired.
    public var primaryComputerName: String?
    public var lastSyncedAt: Date?
    public var computeMode: YapComputeMode
    /// A paired computer is asked first, as things are set now.
    public var usesComputer: Bool
    /// "Auto", "On-Device", or the name of the one computer that was chosen.
    public var routeLabel: String
    /// "Automatic", "This Device Only", or that computer's name.
    public var routeTitle: String
    /// "Parakeet TDT v3 · Gemma 4 E2B", "Parakeet ANE". With Privacy Lock on,
    /// "Protected" for a computer's models and "Local engine" for this device's.
    public var activeModelSummary: String
    /// "Core", "Smart", "Studio": the model pack on this device.
    public var deviceTierName: String
    public var isBridgeWarm: Bool
    public var bridgeWarmUntil: Date?
    /// There is a computer to switch to or away from.
    public var canToggleComputeRoute: Bool
    public var computers: [YapWidgetComputerRow]
    /// The symbol of the computer voice goes to first, when it goes to one; a plain
    /// computer with Privacy Lock on.
    public var routeComputerSymbolName: String?

    public init(
        isPrivacyLocked: Bool = false,
        isPaired: Bool = false,
        pairedCount: Int = 0,
        primaryComputerName: String? = nil,
        lastSyncedAt: Date? = nil,
        computeMode: YapComputeMode = .automatic,
        usesComputer: Bool = false,
        routeLabel: String = YapComputeWidgetSnapshot.onDeviceLabel,
        routeTitle: String = YapComputeWidgetSnapshot.onDeviceTitle,
        activeModelSummary: String = "",
        deviceTierName: String = "",
        isBridgeWarm: Bool = false,
        bridgeWarmUntil: Date? = nil,
        canToggleComputeRoute: Bool = false,
        computers: [YapWidgetComputerRow] = [],
        routeComputerSymbolName: String? = nil
    ) {
        self.isPrivacyLocked = isPrivacyLocked
        self.isPaired = isPaired
        self.pairedCount = pairedCount
        self.primaryComputerName = primaryComputerName
        self.lastSyncedAt = lastSyncedAt
        self.computeMode = computeMode
        self.usesComputer = usesComputer
        self.routeLabel = routeLabel
        self.routeTitle = routeTitle
        self.activeModelSummary = activeModelSummary
        self.deviceTierName = deviceTierName
        self.isBridgeWarm = isBridgeWarm
        self.bridgeWarmUntil = bridgeWarmUntil
        self.canToggleComputeRoute = canToggleComputeRoute
        self.computers = computers
        self.routeComputerSymbolName = routeComputerSymbolName
    }

    /// Synced within the last quarter of an hour.
    public func isRecentlySynced(now: Date) -> Bool {
        guard let lastSyncedAt else { return false }
        let age = now.timeIntervalSince(lastSyncedAt)
        return age >= -60 && age < Self.recentSync
    }

    public static let recentSync: TimeInterval = 15 * 60
    public static let idleRefresh: TimeInterval = 30 * 60

    /// "Warm" turns into "Standby" at a known time, without Yap running.
    public func refreshPlan(now: Date) -> YapWidgetRefreshPlan {
        if isBridgeWarm, let bridgeWarmUntil, bridgeWarmUntil > now {
            return YapWidgetRefreshPlan(entryDates: [now, bridgeWarmUntil], reloadAfter: bridgeWarmUntil)
        }
        return YapWidgetRefreshPlan(entryDates: [now], reloadAfter: now.addingTimeInterval(Self.idleRefresh))
    }
}

// MARK: - Reloading

/// Something happened in Yap that a widget shows. Each names the widgets it touches and
/// how soon they are drawn again.
///
/// The audio level (every 0.4 s) and the keyboard heartbeat (every 1–2 s) are not here on
/// purpose: a widget shows neither, and the system only allows so many reloads a day.
public enum YapWidgetReloadEvent: String, CaseIterable, Sendable {
    /// Privacy Lock was switched on or off.
    case privacyLockChanged
    /// The last paired computer was removed: its name and its covers have to go at once.
    case unpaired
    /// A dictation was saved, deleted or arrived in a sync.
    case dictationsChanged
    /// A dictation, Ambient Listening or a meeting started, paused, carried on or stopped.
    case sessionChanged
    /// One more turn of an Ambient or meeting conversation was kept.
    case turnPersisted
    /// A moment was marked, or a mark was deleted.
    case bookmarksChanged
    /// A photo was saved, read, edited or deleted.
    case visualMomentsChanged
    /// Vibes arrived from a paired computer, or a cover was mirrored for the widgets.
    case vibesChanged
    /// A computer was synced with, paired or removed, where voice is processed was
    /// changed, or the keyboard voice bridge warmed up or cooled down.
    case computeChanged

    public enum Timing: Equatable, Sendable {
        /// Every widget, now, and whatever was waiting is dropped.
        case everythingNow
        /// Now.
        case now
        /// One reload this long after the first of a burst.
        case coalesced(TimeInterval)
        /// Now, unless it was reloaded less than this long ago; then as soon as that is up.
        case atMost(every: TimeInterval)
    }

    public var kinds: [String] {
        switch self {
        case .privacyLockChanged, .unpaired:
            return YapWidgetKind.allKinds
        case .dictationsChanged:
            return [YapWidgetKind.dictation, YapWidgetKind.stats, YapWidgetKind.vibes]
        case .sessionChanged:
            return [YapWidgetKind.launchpad, YapWidgetKind.catchUp, YapWidgetKind.stats, YapWidgetKind.vibes]
        case .turnPersisted:
            return [YapWidgetKind.catchUp]
        case .bookmarksChanged:
            return [YapWidgetKind.launchpad, YapWidgetKind.catchUp]
        case .visualMomentsChanged:
            return [YapWidgetKind.visuals, YapWidgetKind.catchUp, YapWidgetKind.vibes]
        case .vibesChanged:
            return [YapWidgetKind.vibes, YapWidgetKind.stats]
        case .computeChanged:
            return [YapWidgetKind.compute, YapWidgetKind.launchpad]
        }
    }

    public var timing: Timing {
        switch self {
        case .privacyLockChanged, .unpaired:
            return .everythingNow
        case .sessionChanged:
            return .now
        case .dictationsChanged, .bookmarksChanged, .visualMomentsChanged, .computeChanged:
            return .coalesced(1.5)
        case .vibesChanged:
            return .coalesced(2.0)
        case .turnPersisted:
            return .atMost(every: 15)
        }
    }
}

/// Decides when each widget is reloaded, so a burst of changes costs one reload. It keeps
/// no timer and calls nothing: `YapWidgetReloader` in the app does both.
public struct YapWidgetReloadCoalescer: Equatable, Sendable {
    public struct Outcome: Equatable, Sendable {
        /// Reload every widget now.
        public var reloadsEverything = false
        /// Reload these kinds now.
        public var kinds: [String] = []
        /// When `collectDue` next has something to hand back.
        public var nextDue: Date?

        public init(reloadsEverything: Bool = false, kinds: [String] = [], nextDue: Date? = nil) {
            self.reloadsEverything = reloadsEverything
            self.kinds = kinds
            self.nextDue = nextDue
        }
    }

    private var due: [String: Date] = [:]
    private var lastReloaded: [String: Date] = [:]

    public init() {}

    /// The earliest reload still waiting.
    public var nextDue: Date? {
        due.values.min()
    }

    public var pendingKinds: [String] {
        YapWidgetKind.allKinds.filter { due[$0] != nil }
    }

    public mutating func note(_ event: YapWidgetReloadEvent, now: Date) -> Outcome {
        switch event.timing {
        case .everythingNow:
            due.removeAll()
            for kind in YapWidgetKind.allKinds { lastReloaded[kind] = now }
            return Outcome(reloadsEverything: true, kinds: YapWidgetKind.allKinds, nextDue: nil)
        case .now:
            for kind in event.kinds {
                due[kind] = nil
                lastReloaded[kind] = now
            }
            return Outcome(kinds: event.kinds, nextDue: nextDue)
        case .coalesced(let delay):
            for kind in event.kinds {
                schedule(kind, at: now.addingTimeInterval(delay))
            }
            return Outcome(nextDue: nextDue)
        case .atMost(let interval):
            var immediate: [String] = []
            for kind in event.kinds {
                let earliest = lastReloaded[kind].map { $0.addingTimeInterval(interval) } ?? now
                // A reload stamped in the future means the clock was changed.
                if earliest <= now || earliest > now.addingTimeInterval(interval) {
                    due[kind] = nil
                    lastReloaded[kind] = now
                    immediate.append(kind)
                } else {
                    schedule(kind, at: earliest)
                }
            }
            return Outcome(kinds: immediate, nextDue: nextDue)
        }
    }

    /// The kinds whose time has come, in the order of `YapWidgetKind.allKinds`. They are
    /// no longer waiting once this returns.
    public mutating func collectDue(now: Date) -> [String] {
        let ready = YapWidgetKind.allKinds.filter { kind in
            guard let date = due[kind] else { return false }
            return date <= now
        }
        for kind in ready {
            due[kind] = nil
            lastReloaded[kind] = now
        }
        return ready
    }

    /// Everything still waiting, whether or not its time has come: for the moment Yap goes
    /// to the background, where a timer may never fire.
    public mutating func collectAll(now: Date) -> [String] {
        let waiting = pendingKinds
        for kind in waiting {
            due[kind] = nil
            lastReloaded[kind] = now
        }
        return waiting
    }

    /// A kind already waiting keeps its earlier time: a burst is one reload, a short
    /// while after it began, however long it goes on.
    private mutating func schedule(_ kind: String, at date: Date) {
        if let waiting = due[kind], waiting <= date { return }
        due[kind] = date
    }
}

// MARK: - How A Widget Writes Numbers And Times

public enum YapWidgetFormat {
    /// "now", "4m ago", "3h ago", "2d ago".
    public static func ago(_ date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "now" }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h ago" }
        return "\(hours / 24)d ago"
    }

    /// "1,420".
    public static func grouped(_ value: Int) -> String {
        let digits = String(abs(value))
        var result = ""
        for (index, character) in digits.enumerated() {
            if index > 0, (digits.count - index) % 3 == 0 { result.append(",") }
            result.append(character)
        }
        return value < 0 ? "-\(result)" : result
    }

    /// "940", "1.4k", "12k", "1.2M": for the middle of a ring.
    public static func compact(_ value: Int) -> String {
        let magnitude = abs(value)
        let sign = value < 0 ? "-" : ""
        func scaled(_ divisor: Double, _ suffix: String) -> String {
            let number = Double(magnitude) / divisor
            if number >= 10 { return "\(sign)\(Int(number))\(suffix)" }
            let tenths = (number * 10).rounded(.down) / 10
            return tenths == tenths.rounded()
                ? "\(sign)\(Int(tenths))\(suffix)"
                : "\(sign)\(String(format: "%.1f", tenths))\(suffix)"
        }
        if magnitude < 1_000 { return "\(value)" }
        if magnitude < 1_000_000 { return scaled(1_000, "k") }
        return scaled(1_000_000, "M")
    }

    /// "48s", "11m", "1h 5m".
    public static func minutes(_ minutes: Double) -> String {
        let seconds = Int((max(0, minutes) * 60).rounded())
        if seconds < 60 { return "\(seconds)s" }
        let whole = Int((Double(seconds) / 60).rounded())
        if whole < 60 { return "\(whole)m" }
        return whole % 60 == 0 ? "\(whole / 60)h" : "\(whole / 60)h \(whole % 60)m"
    }

    /// "1 word", "24 words".
    public static func count(_ value: Int, _ singular: String, _ plural: String? = nil) -> String {
        "\(grouped(value)) \(value == 1 ? singular : (plural ?? singular + "s"))"
    }

    /// `text` on one line and at most `limit` characters, cut at a word where it can be.
    public static func clipped(_ text: String, limit: Int) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard line.count > limit else { return line }
        let cut = line.prefix(max(1, limit - 1))
        if let lastSpace = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: lastSpace) > limit / 2 {
            return String(cut[..<lastSpace]) + "…"
        }
        return String(cut) + "…"
    }
}
