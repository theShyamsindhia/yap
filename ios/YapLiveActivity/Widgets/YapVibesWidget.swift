import AppIntents
import SwiftUI
import WidgetKit
import YapCore

// Today's Vibe: the cover of the latest day, how it felt, and how calm it was.
//
// A widget that is a picture first. The small one is the cover from edge to edge with
// the day's title on it; the medium one puts the cover beside a mood ribbon and the chill
// score; the large one adds the week, or the last three days as covers of their own.
// Nothing on it is a button: a tap opens the day, the persona or the trends in Yap.
//
// What it shows is decided in YapCore (`YapWidgetSnapshotBuilder.vibes`). With Privacy
// Lock on the snapshot still has the day by its date, its moods and its chill score, and
// has no caption and no cover of any kind, so nothing here checks for the lock again
// before drawing a line of text. With nothing left that the lock allows, the widget is
// the lock itself.
//
// A cover is only ever read through `YapWidgetArtworkView`, which asks for a thumbnail,
// and one timeline entry draws at most three of them. With Privacy Lock on none is read
// at all, and that is checked here a second time: the file to draw is only ever taken
// from `drawableArtworkFileURL`, which has none for a locked snapshot, and `YapVibesCover`
// draws a locked one as its colors under a lock without being handed to the view that
// reads pictures.

// MARK: - What The Widget Is Set To Show

enum YapVibesWidgetStyleOption: String, AppEnum {
    case todayCover
    case persona
    case weeklyMoods
    case recentGallery

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "View"
    static let caseDisplayRepresentations: [YapVibesWidgetStyleOption: DisplayRepresentation] = [
        .todayCover: "Latest Day Cover",
        .persona: "Voice Persona",
        .weeklyMoods: "7-Day Moods",
        .recentGallery: "Recent Days",
    ]

    var style: YapWidgetVibesStyle {
        switch self {
        case .todayCover: return .todayCover
        case .persona: return .persona
        case .weeklyMoods: return .weeklyMoods
        case .recentGallery: return .recentGallery
        }
    }
}

struct YapVibesConfigIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Configure Vibe"
    static let description = IntentDescription("Choose which vibe view, cover art, and metrics to show.")

    @Parameter(title: "View", default: .todayCover)
    var style: YapVibesWidgetStyleOption

    @Parameter(title: "Show Cover Art", default: true)
    var showArtwork: Bool

    @Parameter(title: "Show Chill Score", default: true)
    var showChillScore: Bool

    @Parameter(title: "Show Top Sounds", default: true)
    var showTopSounds: Bool

    init() {}
}

// MARK: - Timeline

struct YapVibesWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: YapVibesWidgetSnapshot
    let style: YapWidgetVibesStyle
    let showsChillScore: Bool
    let showsTopSounds: Bool
}

struct YapVibesTimelineProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> YapVibesWidgetEntry {
        let now = Date()
        return YapVibesWidgetEntry(
            date: now,
            snapshot: YapVibesWidgetSample.snapshot(now: now),
            style: .todayCover,
            showsChillScore: true,
            showsTopSounds: true
        )
    }

    func snapshot(for configuration: YapVibesConfigIntent, in context: Context) async -> YapVibesWidgetEntry {
        let now = Date()
        let entry = Self.entry(for: configuration, now: now)
        // In the widget gallery, somebody with no Vibes yet is shown what the widget
        // looks like with some. Never in place of the lock.
        guard context.isPreview, entry.snapshot.isEmpty, !entry.snapshot.showsLockedPlaceholder else {
            return entry
        }
        return YapVibesWidgetEntry(
            date: now,
            snapshot: YapVibesWidgetSample.snapshot(now: now),
            style: entry.style,
            showsChillScore: entry.showsChillScore,
            showsTopSounds: entry.showsTopSounds
        )
    }

    func timeline(for configuration: YapVibesConfigIntent, in context: Context) async -> Timeline<YapVibesWidgetEntry> {
        let now = Date()
        let entry = Self.entry(for: configuration, now: now)
        // One entry, and the next asked for at midnight, when today becomes yesterday.
        let plan = entry.snapshot.refreshPlan(now: now)
        let entries = plan.entryDates.map { date in
            YapVibesWidgetEntry(
                date: date,
                snapshot: entry.snapshot,
                style: entry.style,
                showsChillScore: entry.showsChillScore,
                showsTopSounds: entry.showsTopSounds
            )
        }
        return Timeline(entries: entries, policy: plan.reloadAfter.map { .after($0) } ?? .never)
    }

    private static func entry(for configuration: YapVibesConfigIntent, now: Date) -> YapVibesWidgetEntry {
        let style = configuration.style.style
        return YapVibesWidgetEntry(
            date: now,
            snapshot: YapWidgetSnapshotBuilder.vibes(
                store: YapSharedStore.shared,
                style: style,
                showArtwork: configuration.showArtwork,
                now: now
            ),
            style: style,
            showsChillScore: configuration.showChillScore,
            showsTopSounds: configuration.showTopSounds
        )
    }
}

/// What the widget shows in the gallery and while it is loading: made up, and nobody's.
enum YapVibesWidgetSample {
    static func snapshot(now: Date, calendar: Calendar = .current) -> YapVibesWidgetSnapshot {
        let today = calendar.startOfDay(for: now)
        func key(daysAgo: Int) -> String {
            let date = calendar.date(byAdding: .day, value: -daysAgo, to: today) ?? today
            return YapVibesDates.dayKey(for: date, calendar: calendar)
        }
        func share(_ mood: YapVibeMood, _ count: Int) -> YapVibesMoodShare {
            YapVibesMoodShare(mood: mood.rawValue, label: mood.label, count: count, fraction: Double(count) / 25)
        }
        let scores = [72, 78, 69, 81, 76, 88, 84]
        let titles = ["Golden Hour", "Slow Morning", "Deep Focus"]
        let moods: [YapVibeMood] = [.neutral, .happy, .sad]
        return YapVibesWidgetSnapshot(
            isEmpty: false,
            featuredTitle: titles[0],
            featuredSubtitle: "Steady Strategist",
            dayLabel: "Today",
            dayKey: key(daysAgo: 0),
            chillScore: 84,
            chillChange7D: 4,
            dominantMood: .neutral,
            moodShares: [share(.neutral, 14), share(.happy, 6), share(.sad, 3), share(.surprised, 2)],
            topSounds: [
                YapVibesSoundTag(label: "Laughter", category: "reaction", count: 5),
                YapVibesSoundTag(label: "Rain", category: "ambient", count: 3),
                YapVibesSoundTag(label: "Birds", category: "animal", count: 2),
            ],
            dailyChillPoints: scores.enumerated().map { index, score in
                YapVibesDailyPoint(date: key(daysAgo: scores.count - 1 - index), chillScore: score, sampleCount: 6)
            },
            palette: YapLocalVibesBuilder.palette(for: .neutral, seed: titles[0]),
            recentDays: titles.enumerated().map { index, title in
                YapVibesWidgetDayTile(
                    date: key(daysAgo: index),
                    label: YapWidgetSnapshotBuilder.dayLabel(forDayKey: key(daysAgo: index), now: now, calendar: calendar),
                    title: title,
                    mood: moods[index],
                    chillScore: scores[scores.count - 1 - index],
                    palette: YapLocalVibesBuilder.palette(for: moods[index], seed: title)
                )
            }
        )
    }
}

// MARK: - What The Views Read Off An Entry

extension YapVibesWidgetEntry {
    /// The day, the persona or the trends: where a tap on the widget goes.
    var url: URL {
        switch style {
        case .todayCover: return YapWidgetLink.vibes(day: snapshot.dayKey)
        case .persona: return YapWidgetLink.vibes(focus: .persona)
        case .weeklyMoods: return YapWidgetLink.vibes(focus: .trends)
        case .recentGallery: return YapWidgetLink.vibes
        }
    }

    var moodSymbol: String {
        snapshot.dominantMood?.symbolName ?? "sparkles"
    }

    /// The chill score, when the widget is set to show it and there is one.
    var chillScore: Int? {
        showsChillScore ? snapshot.chillScore.map { min(100, max(0, $0)) } : nil
    }

    /// "+4" or "-3": the chill score of these seven days against the seven before.
    var chillChange: String? {
        guard showsChillScore, let change = snapshot.chillChange7D, change != 0 else { return nil }
        return change > 0 ? "+\(change)" : "\(change)"
    }

    var isChillRising: Bool {
        (snapshot.chillChange7D ?? 0) > 0
    }

    var sounds: [YapVibesSoundTag] {
        showsTopSounds ? snapshot.topSounds : []
    }

    /// "Calm · Chill 84", for the one line above the clock.
    var inlineText: String {
        let parts = [snapshot.dominantMood?.label, chillScore.map { "Chill \($0)" }].compactMap { $0 }
        return parts.isEmpty ? Self.widgetName : parts.joined(separator: " · ")
    }

    /// The headline of the rectangle on the locked device: which day this is, or whose
    /// persona. A day's own title is left for where there is room to hide it.
    var compactTitle: String {
        switch style {
        case .persona: return snapshot.featuredTitle
        case .weeklyMoods: return snapshot.dayLabel
        case .todayCover, .recentGallery: return snapshot.dayLabel == "Today" ? Self.widgetName : snapshot.dayLabel
        }
    }

    /// "Calm · +4 vs last wk · Laughter".
    var compactDetail: String {
        [snapshot.dominantMood?.label, chillChange.map { "\($0) vs last wk" }, sounds.first?.label]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    /// The cover over the top of the large widget. Set to "Recent Days" it also draws a
    /// cover for each of three days, and one entry reads three pictures at most: when all
    /// three days have one, the top is drawn in the day's colors instead.
    var largeHeroArtworkURL: URL? {
        guard style == .recentGallery else { return snapshot.drawableArtworkFileURL }
        let tiles = snapshot.recentDays.prefix(YapVibesWidgetSnapshot.recentDayLimit)
        let pictures = tiles.filter { snapshot.drawableArtworkFileURL(for: $0) != nil }.count
        return pictures < YapWidgetImageLoader.maxThumbnailsPerEntry ? snapshot.drawableArtworkFileURL : nil
    }

    static let widgetName = "Today's Vibe"
}

// MARK: - Widget

struct YapVibesWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: YapWidgetKind.vibes,
            intent: YapVibesConfigIntent.self,
            provider: YapVibesTimelineProvider()
        ) { entry in
            YapVibesWidgetView(entry: entry)
        }
        .configurationDisplayName("Today's Vibe")
        .description("Display your daily album cover art, voice persona, chill score, and mood spectrum.")
        .supportedFamilies([
            .accessoryInline, .accessoryCircular, .accessoryRectangular,
            .systemSmall, .systemMedium, .systemLarge,
        ])
        // The cover goes to the edge. Everything that is not a cover pads itself.
        .contentMarginsDisabled()
    }
}

struct YapVibesWidgetView: View {
    let entry: YapVibesWidgetEntry

    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetContentMargins) private var margins

    private var isAccessory: Bool {
        switch family {
        case .accessoryInline, .accessoryCircular, .accessoryRectangular: return true
        default: return false
        }
    }

    var body: some View {
        if isAccessory {
            content
                .padding(margins)
                .widgetURL(entry.url)
                .yapWidgetArtBackground()
        } else if family == .systemSmall, !entry.snapshot.showsLockedPlaceholder, !entry.snapshot.isEmpty {
            content
                .widgetURL(entry.url)
                .yapWidgetArtBackground()
        } else {
            content
                .widgetURL(entry.url)
                .yapWidgetCardBackground()
        }
    }

    @ViewBuilder
    private var content: some View {
        if entry.snapshot.showsLockedPlaceholder {
            // Nothing is left that the lock allows.
            YapWidgetLockedView(detail: "Vibes are protected by Privacy Lock.", inlineTitle: "Vibes locked")
                .padding(isAccessory ? EdgeInsets() : margins)
        } else if entry.snapshot.isEmpty {
            YapVibesEmptyView(palette: entry.snapshot.palette)
        } else {
            switch family {
            case .accessoryInline:
                Label(entry.inlineText, systemImage: entry.moodSymbol)
            case .accessoryCircular:
                YapVibesCircularView(entry: entry)
            case .accessoryRectangular:
                YapVibesRectangularView(entry: entry)
            case .systemSmall:
                YapVibesSmallView(entry: entry)
            case .systemLarge:
                YapVibesLargeView(entry: entry)
            default:
                YapVibesMediumView(entry: entry)
            }
        }
    }
}

// MARK: - Nothing Yet

private struct YapVibesEmptyView: View {
    let palette: YapVibesPalette

    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    @Environment(\.widgetContentMargins) private var margins

    var body: some View {
        switch family {
        case .accessoryInline, .accessoryCircular, .accessoryRectangular:
            YapWidgetEmptyView(
                symbolName: "sparkles",
                title: family == .accessoryInline ? "No vibes yet" : "No Vibes Yet",
                detail: "Dictate to paint your day."
            )
        default:
            ZStack {
                // A wash of gray. With one color to draw in it would be a flat block.
                if renderingMode == .fullColor, showsBackground {
                    YapWidgetPaletteGradient(palette: palette)
                        .opacity(0.2)
                        .accessibilityHidden(true)
                }
                YapWidgetEmptyView(
                    symbolName: "sparkles",
                    title: "No Vibes Yet",
                    detail: "Dictate or start Ambient Listening to paint your day."
                )
                .padding(margins)
            }
        }
    }
}

// MARK: - On The Locked Device

private struct YapVibesCircularView: View {
    let entry: YapVibesWidgetEntry

    var body: some View {
        if let score = entry.chillScore {
            Gauge(value: Double(score), in: 0...100) {
                Image(systemName: entry.moodSymbol)
            } currentValueLabel: {
                Text("\(score)")
                    .font(.system(.title3, design: .rounded).weight(.bold))
                    .monospacedDigit()
            }
            .gaugeStyle(.accessoryCircular)
            .widgetAccentable()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Chill score \(score)")
        } else {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: entry.moodSymbol)
                    .font(.title3.weight(.semibold))
                    .widgetAccentable()
            }
            .accessibilityLabel(entry.inlineText)
        }
    }
}

private struct YapVibesRectangularView: View {
    let entry: YapVibesWidgetEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: entry.moodSymbol)
                    .widgetAccentable()
                Text(entry.compactTitle)
                    .lineLimit(1)
                    .privacySensitive(entry.style == .persona)
                Spacer(minLength: 0)
                if let score = entry.chillScore {
                    Text("\(score)")
                        .monospacedDigit()
                        .widgetAccentable()
                }
            }
            .font(.headline)
            YapWidgetMoodRibbon(shares: entry.snapshot.moodShares, height: 6)
            if !entry.compactDetail.isEmpty {
                Text(entry.compactDetail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Pieces

/// A cover, or the day's colors where there is none. With one color to draw in, a
/// gradient would come out as a flat block, so a day without a picture is a quiet tile
/// with its mood on it instead. A cover there is keeps its own colors there as well.
///
/// With Privacy Lock on it is never a picture: `isLocked` is asked before anything else
/// and has no default, so no cover is drawn without saying whether the lock is on.
private struct YapVibesCover: View {
    let fileURL: URL?
    let palette: YapVibesPalette
    let isLocked: Bool
    /// `false` where the cover is behind words and `YapVibesLockBadge` says it instead.
    var showsLockOnCover = true
    var maxPixelSize = YapWidgetImageLoader.grid
    var glyph: String?

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        if isLocked {
            YapVibesLockedCover(palette: palette, showsLock: showsLockOnCover)
        } else if renderingMode == .fullColor || fileURL != nil {
            YapWidgetArtworkView(
                fileURL: fileURL,
                palette: palette,
                maxPixelSize: maxPixelSize,
                glyph: glyph,
                keepsColorInAccentedMode: true
            )
        } else {
            ZStack {
                // Both by name: inside a link, a style like "quaternary" is the link's tint.
                Rectangle().fill(Color.primary.opacity(0.14))
                if let glyph {
                    Image(systemName: glyph)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(Color.primary)
                        .widgetAccentable()
                }
            }
            .accessibilityHidden(true)
        }
    }
}

/// What a cover is with Privacy Lock on: the day's colors with a lock on them. It is
/// handed no file, so there is none it could read.
private struct YapVibesLockedCover: View {
    let palette: YapVibesPalette
    var showsLock = true

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        ZStack {
            if renderingMode == .fullColor {
                YapWidgetPaletteGradient(palette: palette)
            } else {
                // By name: inside a link, a style like "quaternary" is the link's tint.
                Rectangle().fill(Color.primary.opacity(0.14))
            }
            if showsLock {
                Image(systemName: "lock.fill")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(renderingMode == .fullColor ? Color.white.opacity(0.85) : Color.primary)
                    .widgetAccentable()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(YapWidgetPrivacy.lockIsOn)
        .accessibilityHidden(!showsLock)
    }
}

/// The lock on a cover that has words on it: in a capsule in a corner, with "Privacy
/// Lock is on" beside it where there is room.
private struct YapVibesLockBadge: View {
    var showsTitle = false

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "lock.fill")
            if showsTitle {
                Text(YapWidgetPrivacy.lockIsOn)
                    .lineLimit(1)
            }
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background {
            Capsule().fill(.ultraThinMaterial)
        }
        // The frost is the dark one whatever the appearance: it sits on the day's colors.
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(YapWidgetPrivacy.lockIsOn)
    }
}

/// Which day, its title, and how it felt: on a cover in white, beside one in the
/// system's own label colors.
private struct YapVibesCaption: View {
    let entry: YapVibesWidgetEntry
    var titleFont: Font = .headline.weight(.bold)
    var onArtwork = true
    var showsSubtitle = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.snapshot.dayLabel.uppercased())
                .font(.caption2.weight(.semibold))
                .tracking(0.4)
                .foregroundStyle(onArtwork ? AnyShapeStyle(.white.opacity(0.78)) : AnyShapeStyle(.secondary))
                .lineLimit(1)
            Text(entry.snapshot.featuredTitle)
                .font(titleFont)
                .foregroundStyle(onArtwork ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .privacySensitive()
            if showsSubtitle, let subtitle = entry.snapshot.featuredSubtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(onArtwork ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .privacySensitive()
            }
            YapVibesMoodLine(entry: entry, onArtwork: onArtwork)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "Calm" and the sound heard most, in a pill when both fit.
private struct YapVibesMoodLine: View {
    let entry: YapVibesWidgetEntry
    var onArtwork = true

    var body: some View {
        if let mood = entry.snapshot.dominantMood {
            ViewThatFits(in: .horizontal) {
                if let sound = entry.sounds.first {
                    HStack(spacing: 5) {
                        Text(mood.label)
                        HStack(spacing: 2) {
                            Image(systemName: YapWidgetSoundSymbol.name(for: sound))
                            Text(sound.label)
                        }
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background {
                            Capsule().fill(onArtwork ? AnyShapeStyle(.white.opacity(0.2)) : AnyShapeStyle(.quaternary))
                        }
                    }
                    .fixedSize()
                }
                Text(mood.label)
            }
            .font(.caption2)
            .lineLimit(1)
            .foregroundStyle(onArtwork ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
        }
    }
}

/// "84" and the mood's symbol in a capsule: frosted on a cover, plain beside one.
private struct YapVibesChillBadge: View {
    let entry: YapVibesWidgetEntry
    var onArtwork = true

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let score = entry.chillScore {
            HStack(spacing: 3) {
                Text("\(score)")
                Image(systemName: entry.moodSymbol)
            }
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(onArtwork ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background {
                Capsule().fill(onArtwork ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(.quaternary))
            }
            // The frost is the dark one whatever the appearance: it sits on a picture.
            .environment(\.colorScheme, onArtwork ? .dark : colorScheme)
            .widgetAccentable()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Chill score \(score)")
        }
    }
}

/// The chill score in a ring: the badge of the large widget.
private struct YapVibesChillRing: View {
    let entry: YapVibesWidgetEntry
    var onArtwork = true

    var body: some View {
        if let score = entry.chillScore {
            let ink = onArtwork ? AnyShapeStyle(.white) : AnyShapeStyle(.primary)
            ZStack {
                if onArtwork {
                    Circle().fill(.black.opacity(0.28))
                }
                Circle()
                    .stroke(onArtwork ? AnyShapeStyle(.white.opacity(0.28)) : AnyShapeStyle(.quaternary), lineWidth: 4)
                    .padding(4)
                Circle()
                    .trim(from: 0, to: CGFloat(score) / 100)
                    .stroke(ink, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(4)
                    .widgetAccentable()
                Text("\(score)")
                    .font(.system(.subheadline, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(ink)
            }
            .frame(width: 48, height: 48)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Chill score \(score)")
        }
    }
}

/// "84 Chill +4", or the mood by name where the score is switched off.
private struct YapVibesChillRow: View {
    let entry: YapVibesWidgetEntry

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        if let score = entry.chillScore {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(score)")
                    .font(.system(.title2, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .widgetAccentable()
                Text("Chill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let change = entry.chillChange {
                    Text(change)
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(
                            entry.isChillRising && renderingMode == .fullColor
                                ? AnyShapeStyle(Color.green)
                                : AnyShapeStyle(.secondary)
                        )
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                        .accessibilityLabel("\(change) against the week before")
                }
            }
            .lineLimit(1)
        } else if let mood = entry.snapshot.dominantMood {
            Label(mood.label, systemImage: mood.symbolName)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
        }
    }
}

/// The sounds heard most, each with its symbol, as many as fit on the line.
private struct YapVibesSoundsLine: View {
    let sounds: [YapVibesSoundTag]
    var asPills = false

    var body: some View {
        if !sounds.isEmpty {
            ViewThatFits(in: .horizontal) {
                ForEach((1...sounds.count).reversed(), id: \.self) { count in
                    row(Array(sounds.prefix(count)))
                }
            }
        }
    }

    private func row(_ shown: [YapVibesSoundTag]) -> some View {
        HStack(spacing: asPills ? 6 : 8) {
            ForEach(shown) { sound in
                if asPills {
                    YapWidgetPill(title: sound.label, systemImage: YapWidgetSoundSymbol.name(for: sound))
                } else {
                    HStack(spacing: 3) {
                        Image(systemName: YapWidgetSoundSymbol.name(for: sound))
                        Text(sound.label)
                    }
                }
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .fixedSize()
    }
}

/// The three moods there were most of, with how much of the day each was.
private struct YapVibesMoodLegend: View {
    let shares: [YapVibesMoodShare]

    @Environment(\.widgetRenderingMode) private var renderingMode

    private var top: [(mood: YapVibeMood, percent: Int)] {
        var known: [(mood: YapVibeMood, fraction: Double)] = []
        for share in shares where share.fraction > 0 {
            if let mood = share.vibeMood {
                known.append((mood: mood, fraction: share.fraction))
            }
        }
        known.sort { $0.fraction > $1.fraction }
        return known.prefix(3).map { item in
            (mood: item.mood, percent: Int((item.fraction * 100).rounded()))
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            ForEach(top, id: \.mood) { item in
                HStack(spacing: 4) {
                    Circle()
                        .fill(
                            renderingMode == .fullColor
                                ? AnyShapeStyle(item.mood.widgetScaleColor)
                                : AnyShapeStyle(Color.primary.opacity(item.mood.widgetMonochromeOpacity))
                        )
                        .frame(width: 6, height: 6)
                    Text("\(item.mood.label) \(item.percent)%")
                        .monospacedDigit()
                }
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

/// Seven days of chill score as seven capsules, today's in the accent.
private struct YapVibesChillSparkline: View {
    let points: [YapVibesDailyPoint]
    let todayKey: String

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        GeometryReader { proxy in
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(points) { point in
                    Capsule()
                        .fill(style(for: point))
                        .frame(maxWidth: 14)
                        .frame(height: max(4, proxy.size.height * CGFloat(min(100, max(0, point.chillScore ?? 0))) / 100))
                        .frame(maxWidth: .infinity)
                        .widgetAccentable(point.date == todayKey)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .frame(minHeight: 20)
        .accessibilityHidden(true)
    }

    private func style(for point: YapVibesDailyPoint) -> AnyShapeStyle {
        if point.date == todayKey {
            return renderingMode == .fullColor ? AnyShapeStyle(YapWidgetTheme.accent) : AnyShapeStyle(.primary)
        }
        return point.chillScore == nil ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.secondary)
    }
}

// MARK: - Small

/// The cover from edge to edge, as a record sleeve: the score in a corner, the day's
/// title along the bottom. Where the widget is drawn in one color, nothing can darken a
/// picture for white text to sit on, so the cover becomes a tile and the words go under it.
private struct YapVibesSmallView: View {
    let entry: YapVibesWidgetEntry

    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.widgetContentMargins) private var margins

    var body: some View {
        if renderingMode == .fullColor {
            ZStack {
                YapVibesCover(
                    fileURL: entry.snapshot.drawableArtworkFileURL,
                    palette: entry.snapshot.palette,
                    isLocked: entry.snapshot.isPrivacyLocked,
                    showsLockOnCover: false,
                    maxPixelSize: YapWidgetImageLoader.grid
                )
                YapWidgetScrim(opacity: 0.68)
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        if entry.snapshot.showsRedactedCovers {
                            YapVibesLockBadge()
                        }
                        Spacer(minLength: 0)
                        YapVibesChillBadge(entry: entry)
                    }
                    Spacer(minLength: 0)
                    YapVibesCaption(entry: entry)
                }
                .padding(14)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    YapVibesCover(
                        fileURL: entry.snapshot.drawableArtworkFileURL,
                        palette: entry.snapshot.palette,
                        isLocked: entry.snapshot.isPrivacyLocked,
                        maxPixelSize: YapWidgetImageLoader.grid,
                        glyph: entry.moodSymbol
                    )
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    Spacer(minLength: 0)
                    YapVibesChillBadge(entry: entry, onArtwork: false)
                }
                Spacer(minLength: 0)
                YapVibesCaption(entry: entry, onArtwork: false)
            }
            .padding(margins)
        }
    }
}

// MARK: - Medium

/// The cover as a square on the left; the title, the score, the ribbon and two sounds
/// on the right.
private struct YapVibesMediumView: View {
    let entry: YapVibesWidgetEntry

    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.widgetContentMargins) private var margins

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            YapVibesCover(
                fileURL: entry.snapshot.drawableArtworkFileURL,
                palette: entry.snapshot.palette,
                isLocked: entry.snapshot.isPrivacyLocked,
                maxPixelSize: YapWidgetImageLoader.hero,
                glyph: entry.moodSymbol
            )
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: YapWidgetTheme.coverCornerRadius, style: .continuous))
            .overlay(alignment: .topLeading) {
                if renderingMode == .fullColor {
                    Text(entry.snapshot.dayLabel.uppercased())
                        .font(.caption2.weight(.semibold))
                        .tracking(0.4)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.36), in: Capsule())
                        .padding(6)
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                // Two lines of title and the line under it where they fit, less where not.
                ViewThatFits(in: .vertical) {
                    heading(titleLines: 2, showsSubtitle: true)
                    heading(titleLines: 2, showsSubtitle: false)
                    heading(titleLines: 1, showsSubtitle: false)
                }
                Spacer(minLength: 0)
                YapVibesChillRow(entry: entry)
                YapWidgetMoodRibbon(shares: entry.snapshot.moodShares, height: 6)
                YapVibesSoundsLine(sounds: Array(entry.sounds.prefix(2)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(margins)
    }

    private func heading(titleLines: Int, showsSubtitle: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            if renderingMode != .fullColor {
                Text(entry.snapshot.dayLabel.uppercased())
                    .font(.caption2.weight(.semibold))
                    .tracking(0.4)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(entry.snapshot.featuredTitle)
                .font(.headline)
                .lineLimit(titleLines)
                .fixedSize(horizontal: false, vertical: true)
                .privacySensitive()
            if showsSubtitle, let subtitle = entry.snapshot.featuredSubtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .privacySensitive()
            }
        }
    }
}

// MARK: - Large

/// The cover across the top half with the day on it; under it the moods, the week's
/// chill and the sounds, or the last three days as covers of their own.
private struct YapVibesLargeView: View {
    let entry: YapVibesWidgetEntry

    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.widgetContentMargins) private var margins

    /// Today, as the trend's points name their days.
    private var todayKey: String {
        YapVibesDates.dayKey(for: entry.date, calendar: .current)
    }

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                hero
                    .frame(height: proxy.size.height * 0.52)
                lower
                    .padding(.top, 12)
                    .padding(.leading, margins.leading)
                    .padding(.trailing, margins.trailing)
                    .padding(.bottom, margins.bottom)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    @ViewBuilder
    private var hero: some View {
        if renderingMode == .fullColor {
            ZStack {
                YapVibesCover(
                    fileURL: entry.largeHeroArtworkURL,
                    palette: entry.snapshot.palette,
                    isLocked: entry.snapshot.isPrivacyLocked,
                    showsLockOnCover: false,
                    maxPixelSize: YapWidgetImageLoader.hero
                )
                YapWidgetScrim(opacity: 0.68)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top) {
                        if entry.snapshot.showsRedactedCovers {
                            YapVibesLockBadge(showsTitle: true)
                        }
                        Spacer(minLength: 0)
                        YapVibesChillRing(entry: entry)
                    }
                    Spacer(minLength: 0)
                    YapVibesCaption(entry: entry, titleFont: .title3.weight(.bold), showsSubtitle: true)
                }
                .padding(.top, 14)
                .padding(.bottom, 12)
                .padding(.leading, margins.leading)
                .padding(.trailing, margins.trailing)
            }
            .clipped()
        } else {
            HStack(alignment: .top, spacing: 12) {
                YapVibesCover(
                    fileURL: entry.largeHeroArtworkURL,
                    palette: entry.snapshot.palette,
                    isLocked: entry.snapshot.isPrivacyLocked,
                    maxPixelSize: YapWidgetImageLoader.hero,
                    glyph: entry.moodSymbol
                )
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 124)
                .clipShape(RoundedRectangle(cornerRadius: YapWidgetTheme.coverCornerRadius, style: .continuous))
                YapVibesCaption(entry: entry, titleFont: .title3.weight(.bold), onArtwork: false, showsSubtitle: true)
                YapVibesChillRing(entry: entry, onArtwork: false)
            }
            .padding(.top, margins.top)
            .padding(.leading, margins.leading)
            .padding(.trailing, margins.trailing)
        }
    }

    @ViewBuilder
    private var lower: some View {
        if entry.style == .recentGallery {
            gallery
        } else {
            VStack(alignment: .leading, spacing: 8) {
                YapWidgetMoodRibbon(shares: entry.snapshot.moodShares, height: 8)
                YapVibesMoodLegend(shares: entry.snapshot.moodShares)
                if entry.showsChillScore, !entry.snapshot.dailyChillPoints.isEmpty {
                    HStack(alignment: .bottom, spacing: 12) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("7-Day Chill")
                                .font(.caption2.weight(.semibold))
                            if let change = entry.chillChange {
                                Text("\(change) vs last wk")
                                    .font(.caption2)
                                    .monospacedDigit()
                            }
                        }
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        YapVibesChillSparkline(points: entry.snapshot.dailyChillPoints, todayKey: todayKey)
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    Spacer(minLength: 0)
                }
                YapVibesSoundsLine(sounds: entry.sounds, asPills: true)
            }
        }
    }

    /// Three days side by side, each a way into that day.
    private var gallery: some View {
        let days = Array(entry.snapshot.recentDays.prefix(YapVibesWidgetSnapshot.recentDayLimit))
        return HStack(alignment: .top, spacing: 10) {
            ForEach(0..<YapVibesWidgetSnapshot.recentDayLimit, id: \.self) { index in
                if index < days.count {
                    tile(days[index])
                } else {
                    // Fewer than three days: the ones there are keep their size.
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private func tile(_ day: YapVibesWidgetDayTile) -> some View {
        Link(destination: YapWidgetLink.vibes(day: day.date)) {
            VStack(alignment: .leading, spacing: 4) {
                YapVibesCover(
                    fileURL: entry.snapshot.drawableArtworkFileURL(for: day),
                    palette: day.palette,
                    isLocked: entry.snapshot.isPrivacyLocked,
                    maxPixelSize: 200,
                    glyph: day.mood?.symbolName
                )
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                // The colors by name: inside a link, "primary" would be the link's tint.
                HStack(spacing: 3) {
                    Text(day.label)
                        .foregroundStyle(Color.primary)
                    Spacer(minLength: 0)
                    if entry.showsChillScore, let score = day.chillScore {
                        Text("\(score)")
                            .monospacedDigit()
                            .foregroundStyle(Color.secondary)
                    }
                }
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                Text(day.title)
                    .font(.caption2)
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
                    .privacySensitive()
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
        }
    }
}
