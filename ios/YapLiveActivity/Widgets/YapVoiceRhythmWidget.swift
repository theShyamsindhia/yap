import AppIntents
import SwiftUI
import WidgetKit
import YapCore

// Voice Rhythm: how much was said today, how many days in a row, and how the last week
// and the last month went.
//
// One number is the widget's own: words, speaking time, the streak, dictations or the
// chill score, whichever it is set to. Around it are a ring for the daily word goal,
// seven bars for the week and thirty tiles for the month. The one button is the range
// pill on the medium and large widgets, which steps through today, seven days and thirty
// without opening Yap.
//
// What it counts is decided in YapCore (`YapWidgetSnapshotBuilder.stats`). With Privacy
// Lock on the snapshot holds no count and no streak at all, and the widget is the lock.
//
// Neutral throughout. Orange is the ring's arc, today's bar, the outline of today's tile
// and the range pill, and nothing else.

// MARK: - What The Widget Is Set To Show

enum YapStatsMetricOption: String, AppEnum {
    case words
    case speakingTime
    case streak
    case dictations
    case chillScore

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Metric"
    static let caseDisplayRepresentations: [YapStatsMetricOption: DisplayRepresentation] = [
        .words: "Words Spoken",
        .speakingTime: "Speaking Time",
        .streak: "Active Streak",
        .dictations: "Dictations",
        .chillScore: "Chill Score",
    ]
}

enum YapStatsRangeOption: String, AppEnum {
    case auto
    case today
    case week
    case month

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Range"
    static let caseDisplayRepresentations: [YapStatsRangeOption: DisplayRepresentation] = [
        .auto: "Interactive (Today / 7D / 30D)",
        .today: "Today",
        .week: "Last 7 Days",
        .month: "Last 30 Days",
    ]

    /// The range the widget is pinned to. `nil` when it follows its own pill.
    var window: YapWidgetStatsWindow? {
        switch self {
        case .auto: return nil
        case .today: return .today
        case .week: return .week
        case .month: return .month
        }
    }
}

enum YapWordGoalOption: Int, AppEnum {
    case fiveHundred = 500
    case oneThousand = 1000
    case twoThousandFiveHundred = 2500
    case fiveThousand = 5000

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Daily Word Goal"
    static let caseDisplayRepresentations: [YapWordGoalOption: DisplayRepresentation] = [
        .fiveHundred: "500 words",
        .oneThousand: "1,000 words",
        .twoThousandFiveHundred: "2,500 words",
        .fiveThousand: "5,000 words",
    ]
}

struct YapVoiceRhythmConfigIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Configure Voice Rhythm"
    static let description = IntentDescription("Choose your primary metric, time range, and daily word goal.")
    static let isDiscoverable: Bool = false

    @Parameter(title: "Primary Metric", default: .words)
    var metric: YapStatsMetricOption

    @Parameter(title: "Range", default: .auto)
    var range: YapStatsRangeOption

    @Parameter(title: "Daily Word Goal", default: .oneThousand)
    var dailyWordGoal: YapWordGoalOption

    init() {}
}

// MARK: - Timeline

struct YapVoiceRhythmEntry: TimelineEntry {
    let date: Date
    let snapshot: YapStatsWidgetSnapshot
    let metric: YapStatsMetricOption
}

struct YapVoiceRhythmTimelineProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> YapVoiceRhythmEntry {
        let now = Date()
        return YapVoiceRhythmEntry(date: now, snapshot: YapVoiceRhythmSample.snapshot(now: now), metric: .words)
    }

    func snapshot(for configuration: YapVoiceRhythmConfigIntent, in context: Context) async -> YapVoiceRhythmEntry {
        let now = Date()
        let entry = Self.entry(for: configuration, now: now)
        // In the widget gallery, somebody who has said nothing yet is shown what the
        // widget looks like with a week in it. Never in place of the lock.
        guard context.isPreview, entry.isEmpty else { return entry }
        return YapVoiceRhythmEntry(
            date: now,
            snapshot: YapVoiceRhythmSample.snapshot(
                now: now, range: entry.snapshot.range, dailyGoalWords: entry.snapshot.dailyGoalWords
            ),
            metric: entry.metric
        )
    }

    func timeline(
        for configuration: YapVoiceRhythmConfigIntent,
        in context: Context
    ) async -> Timeline<YapVoiceRhythmEntry> {
        let now = Date()
        let entry = Self.entry(for: configuration, now: now)
        // One entry, and the next asked for at midnight, when today's count starts again.
        let plan = entry.snapshot.refreshPlan(now: now)
        let entries = plan.entryDates.map { date in
            YapVoiceRhythmEntry(date: date, snapshot: entry.snapshot, metric: entry.metric)
        }
        return Timeline(entries: entries, policy: plan.reloadAfter.map { .after($0) } ?? .never)
    }

    private static func entry(for configuration: YapVoiceRhythmConfigIntent, now: Date) -> YapVoiceRhythmEntry {
        YapVoiceRhythmEntry(
            date: now,
            snapshot: YapWidgetSnapshotBuilder.stats(
                store: YapSharedStore.shared,
                configuredRange: configuration.range.window,
                dailyGoalWords: configuration.dailyWordGoal.rawValue,
                now: now
            ),
            metric: configuration.metric
        )
    }
}

/// What the widget shows in the gallery and while it is loading: made up, and nobody's.
enum YapVoiceRhythmSample {
    static func snapshot(
        now: Date,
        range: YapWidgetStatsWindow = .today,
        dailyGoalWords: Int = YapStatsWidgetSnapshot.defaultDailyGoalWords,
        calendar: Calendar = .current
    ) -> YapStatsWidgetSnapshot {
        let letters = ["S", "M", "T", "W", "T", "F", "S"]
        let today = calendar.startOfDay(for: now)
        let week: [Double] = [620, 980, 410, 1_180, 760, 1_640, 1_420]
        let busiest = week.max() ?? 1
        let bars = week.enumerated().map { index, words -> YapWidgetDayBar in
            let date = calendar.date(byAdding: .day, value: index - (week.count - 1), to: today) ?? today
            return YapWidgetDayBar(
                date: YapVibesDates.dayKey(for: date, calendar: calendar),
                dayLetter: letters[(calendar.component(.weekday, from: date) + 6) % 7],
                value: words,
                normalizedHeight: words / busiest,
                mood: .neutral,
                isToday: index == week.count - 1
            )
        }
        let month: [Double] = (0..<30).map { index in
            // Nine days in a row up to today, and a scattering before them.
            if index >= 21 { return 0.35 + Double((index * 7) % 6) * 0.13 }
            return index % 4 == 0 ? 0 : 0.2 + Double((index * 5) % 7) * 0.1
        }
        let words: Int
        let dictations: Int
        let speaking: Double
        let listening: Double
        switch range {
        case .today: (words, dictations, speaking, listening) = (1_420, 18, 11, 28)
        case .week: (words, dictations, speaking, listening) = (7_010, 86, 52, 140)
        case .month: (words, dictations, speaking, listening) = (24_300, 310, 190, 520)
        }
        return YapStatsWidgetSnapshot(
            range: range,
            wordCount: words,
            dictationCount: dictations,
            speakingMinutes: speaking,
            listeningMinutes: listening,
            todayWordCount: 1_420,
            activeStreakDays: 9,
            chillScore: 84,
            goalProgress: YapWidgetSnapshotBuilder.goalProgress(words: 1_420, goal: dailyGoalWords),
            dailyGoalWords: dailyGoalWords,
            last7DayBars: bars,
            last30DayActivity: month,
            topSounds: [
                YapVibesSoundTag(label: "Laughter", category: "reaction", count: 5),
                YapVibesSoundTag(label: "Typing", category: "ambient", count: 4),
                YapVibesSoundTag(label: "Birds", category: "animal", count: 2),
            ]
        )
    }
}

// MARK: - What The Views Read Off An Entry

extension YapVoiceRhythmEntry {
    /// A tap anywhere but the range pill opens the trends in Yap.
    static let url = YapWidgetLink.vibes(focus: .trends)

    /// Nothing was said in thirty days: there is no rhythm to draw yet.
    var isEmpty: Bool {
        !snapshot.isPrivacyLocked
            && snapshot.wordCount == 0 && snapshot.todayWordCount == 0 && snapshot.dictationCount == 0
            && snapshot.speakingMinutes == 0 && snapshot.listeningMinutes == 0
            && snapshot.activeStreakDays == 0 && !snapshot.last30DayActivity.contains { $0 > 0 }
    }

    var symbolName: String {
        switch metric {
        case .words: return "text.word.spacing"
        case .speakingTime: return "clock"
        case .streak: return "flame.fill"
        case .dictations: return "mic.fill"
        case .chillScore: return "leaf"
        }
    }

    /// Under the gauge, where a symbol is a few points across.
    var gaugeSymbolName: String {
        metric == .words ? "mic.fill" : symbolName
    }

    var metricTitle: String {
        switch metric {
        case .words: return "Words"
        case .speakingTime: return "Speaking"
        case .streak: return "Streak"
        case .dictations: return "Dictations"
        case .chillScore: return "Chill Score"
        }
    }

    /// "1,420", "11m", "9", "18", "84".
    var heroValue: String {
        switch metric {
        case .words: return YapWidgetFormat.grouped(snapshot.wordCount)
        case .speakingTime: return YapWidgetFormat.minutes(snapshot.speakingMinutes)
        case .streak: return "\(snapshot.activeStreakDays)"
        case .dictations: return YapWidgetFormat.grouped(snapshot.dictationCount)
        case .chillScore: return snapshot.chillScore.map { "\($0)" } ?? "–"
        }
    }

    var heroUnit: String {
        switch metric {
        case .words: return snapshot.wordCount == 1 ? "word" : "words"
        case .speakingTime: return "spoken"
        case .streak: return "day streak"
        case .dictations: return snapshot.dictationCount == 1 ? "dictation" : "dictations"
        case .chillScore: return "chill"
        }
    }

    /// "words today", "spoken · 7 days". A streak is not over a range.
    var heroCaption: String {
        guard metric != .streak else { return heroUnit }
        switch snapshot.range {
        case .today: return "\(heroUnit) today"
        case .week: return "\(heroUnit) · 7 days"
        case .month: return "\(heroUnit) · 30 days"
        }
    }

    /// "142% of goal": today's words against the daily goal.
    var goalLine: String? {
        snapshot.dailyGoalWords > 0 ? "\(snapshot.goalPercent)% of goal" : nil
    }

    /// "1.4k", "11m", "9d", "84": for the middle of a gauge.
    var compactValue: String {
        switch metric {
        case .words: return YapWidgetFormat.compact(snapshot.wordCount)
        case .speakingTime:
            let minutes = Int(snapshot.speakingMinutes.rounded())
            return minutes < 100 ? "\(minutes)m" : "\(minutes / 60)h"
        case .streak: return "\(snapshot.activeStreakDays)d"
        case .dictations: return YapWidgetFormat.compact(snapshot.dictationCount)
        case .chillScore: return snapshot.chillScore.map { "\($0)" } ?? "–"
        }
    }

    /// "1,420 words", "9-day streak", "11m spoken".
    var inlineText: String {
        switch metric {
        case .words: return YapWidgetFormat.count(snapshot.wordCount, "word")
        case .speakingTime: return "\(YapWidgetFormat.minutes(snapshot.speakingMinutes)) spoken"
        case .streak: return streakText
        case .dictations: return YapWidgetFormat.count(snapshot.dictationCount, "dictation")
        case .chillScore: return snapshot.chillScore.map { "Chill \($0)" } ?? "No chill score yet"
        }
    }

    var streakText: String {
        "\(snapshot.activeStreakDays)-day streak"
    }

    /// The ring: the chill score out of a hundred where that is the number shown, and
    /// today's words against the daily goal everywhere else.
    var ringProgress: Double {
        guard metric == .chillScore else { return snapshot.goalProgress }
        return Double(min(100, max(0, snapshot.chillScore ?? 0))) / 100
    }

    /// The line under the number: the two counts the number itself is not.
    var secondaryLine: String {
        let spoken = YapWidgetFormat.minutes(snapshot.speakingMinutes)
        switch metric {
        case .words, .chillScore:
            return "\(YapWidgetFormat.count(snapshot.dictationCount, "dictation")) · \(spoken)"
        case .speakingTime:
            return "\(YapWidgetFormat.count(snapshot.wordCount, "word")) · \(streakText)"
        case .streak, .dictations:
            return "\(YapWidgetFormat.count(snapshot.wordCount, "word")) · \(spoken)"
        }
    }

    /// "11m speak · 28m listen".
    var speakListenLine: String {
        let speak = YapWidgetFormat.minutes(snapshot.speakingMinutes)
        let listen = YapWidgetFormat.minutes(snapshot.listeningMinutes)
        return "\(speak) speak · \(listen) listen"
    }
}

// MARK: - Widget

struct YapVoiceRhythmWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: YapWidgetKind.stats,
            intent: YapVoiceRhythmConfigIntent.self,
            provider: YapVoiceRhythmTimelineProvider()
        ) { entry in
            YapVoiceRhythmWidgetView(entry: entry)
        }
        .configurationDisplayName("Voice Rhythm")
        .description("Track daily words spoken, active streak, goal progress, and 30-day rhythm.")
        .supportedFamilies([
            .accessoryInline, .accessoryCircular, .accessoryRectangular,
            .systemSmall, .systemMedium, .systemLarge,
        ])
    }
}

struct YapVoiceRhythmWidgetView: View {
    let entry: YapVoiceRhythmEntry

    @Environment(\.widgetFamily) private var family

    var body: some View {
        content
            .widgetURL(YapVoiceRhythmEntry.url)
            .yapWidgetCardBackground()
    }

    @ViewBuilder
    private var content: some View {
        if entry.snapshot.isPrivacyLocked {
            // No count and no streak: the snapshot has none to show.
            YapWidgetLockedView(detail: "Voice stats are protected by Privacy Lock.", inlineTitle: "Stats locked")
        } else if entry.isEmpty {
            YapWidgetEmptyView(
                symbolName: "waveform",
                title: family == .accessoryInline ? "No voice stats yet" : "No Rhythm Yet",
                detail: "Dictate to start your streak."
            )
        } else {
            switch family {
            case .accessoryInline:
                Label(entry.inlineText, systemImage: entry.symbolName)
            case .accessoryCircular:
                YapRhythmCircularView(entry: entry)
            case .accessoryRectangular:
                YapRhythmRectangularView(entry: entry)
            case .systemSmall:
                YapRhythmSmallView(entry: entry)
            case .systemLarge:
                YapRhythmLargeView(entry: entry)
            default:
                YapRhythmMediumView(entry: entry)
            }
        }
    }
}

// MARK: - On The Locked Device

private struct YapRhythmCircularView: View {
    let entry: YapVoiceRhythmEntry

    var body: some View {
        Gauge(value: entry.ringProgress) {
            Image(systemName: entry.gaugeSymbolName)
        } currentValueLabel: {
            Text(entry.compactValue)
                .font(.system(.title3, design: .rounded).weight(.bold))
                .monospacedDigit()
                .minimumScaleFactor(0.6)
        }
        .gaugeStyle(.accessoryCircular)
        .widgetAccentable()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.inlineText)
    }
}

private struct YapRhythmRectangularView: View {
    let entry: YapVoiceRhythmEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: entry.symbolName)
                    .widgetAccentable()
                Text(entry.metricTitle)
                Spacer(minLength: 0)
                Text(entry.snapshot.range.shortLabel)
                    .foregroundStyle(.secondary)
            }
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            Text("\(entry.heroValue) \(entry.heroUnit)")
                .font(.system(.title3, design: .rounded).weight(.bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .widgetAccentable()
            if entry.metric == .words, entry.snapshot.dailyGoalWords > 0 {
                YapRhythmGoalBar(progress: entry.snapshot.goalProgress)
                    .padding(.top, 2)
                    .accessibilityLabel(entry.goalLine ?? "")
            } else {
                Text(entry.secondaryLine)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Pieces

/// How much of the daily word goal is met, as a line.
private struct YapRhythmGoalBar: View {
    /// 0…1.
    let progress: Double
    var height: CGFloat = 5

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(renderingMode == .fullColor ? AnyShapeStyle(YapWidgetTheme.accent) : AnyShapeStyle(.primary))
                    .frame(width: max(height, proxy.size.width * CGFloat(min(1, max(0, progress)))))
                    .opacity(progress > 0 ? 1 : 0)
                    .widgetAccentable()
            }
        }
        .frame(height: height)
    }
}

/// The big number. Where the system has taken the widget's background away, on the
/// dimmed night display, it is a size larger.
private struct YapRhythmHeroValue: View {
    let entry: YapVoiceRhythmEntry
    var size: CGFloat = 30

    @Environment(\.showsWidgetContainerBackground) private var showsBackground

    var body: some View {
        Text(entry.heroValue)
            .font(.system(size: showsBackground ? size : size + 4, weight: .bold, design: .rounded))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .widgetAccentable()
    }
}

/// A flame and the number of days in a row. Nothing for no streak.
private struct YapRhythmStreakBadge: View {
    let days: Int
    /// "9d streak" where there is room, "9" where there is not.
    var isSpelledOut = false

    var body: some View {
        if days > 0 {
            if isSpelledOut {
                YapWidgetPill(title: "\(days)d streak", systemImage: "flame.fill")
                    .accessibilityLabel("\(days)-day streak")
            } else {
                HStack(spacing: 2) {
                    Image(systemName: "flame.fill")
                    Text("\(days)")
                        .monospacedDigit()
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(days)-day streak")
            }
        }
    }
}

/// "Today", "7D" or "30D". Left on its interactive range it is a button that steps to
/// the next one in place; pinned to a range it only says which.
private struct YapRhythmRangePill: View {
    let snapshot: YapStatsWidgetSnapshot

    var body: some View {
        if snapshot.isRangeInteractive {
            Button(intent: YapWidgetSelectStatsWindowIntent()) {
                YapWidgetPill(
                    title: snapshot.range.shortLabel,
                    systemImage: "arrow.triangle.2.circlepath",
                    isSelected: true
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Range, \(snapshot.range.displayTitle)")
            .accessibilityHint("Switches to \(snapshot.range.next.displayTitle)")
        } else {
            YapWidgetPill(title: snapshot.range.shortLabel)
                .accessibilityLabel(snapshot.range.displayTitle)
        }
    }
}

/// Seven days of words as seven capsules, today's in the accent.
private struct YapRhythmBarChart: View {
    let bars: [YapWidgetDayBar]

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        HStack(alignment: .bottom, spacing: 5) {
            ForEach(bars) { bar in
                VStack(spacing: 3) {
                    GeometryReader { proxy in
                        Capsule()
                            .fill(style(for: bar))
                            .frame(maxWidth: 16)
                            .frame(height: max(4, proxy.size.height * CGFloat(min(1, max(0, bar.normalizedHeight)))))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    }
                    Text(bar.dayLetter)
                        .font(.caption2.weight(bar.isToday ? .bold : .regular))
                        .foregroundStyle(bar.isToday ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .widgetAccentable(bar.isToday)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Words spoken on each of the last 7 days")
    }

    private func style(for bar: YapWidgetDayBar) -> AnyShapeStyle {
        if bar.isToday {
            return renderingMode == .fullColor ? AnyShapeStyle(YapWidgetTheme.accent) : AnyShapeStyle(.primary)
        }
        return bar.value > 0 ? AnyShapeStyle(.secondary) : AnyShapeStyle(.quaternary)
    }
}

/// Thirty days as six tiles by five, oldest first, each as strong as the day was busy.
/// Today is the last one, and outlined.
private struct YapRhythmHeatmap: View {
    /// Each 0…1.
    let activity: [Double]

    static let columns = 6

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let rows = (activity.count + Self.columns - 1) / Self.columns
        VStack(spacing: 4) {
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: 4) {
                    ForEach(0..<Self.columns, id: \.self) { column in
                        tile(at: row * Self.columns + column)
                    }
                }
            }
        }
        .widgetAccentable()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Activity on each of the last 30 days")
    }

    @ViewBuilder
    private func tile(at index: Int) -> some View {
        if index < activity.count {
            let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
            let strength = min(1, max(0, activity[index]))
            shape
                .fill(Color.primary.opacity(0.12 + 0.88 * strength))
                .overlay {
                    if index == activity.count - 1 {
                        shape.strokeBorder(
                            renderingMode == .fullColor ? AnyShapeStyle(YapWidgetTheme.accent) : AnyShapeStyle(.primary),
                            lineWidth: 1.5
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Time spent speaking against time spent listening, as one capsule in two parts.
private struct YapRhythmSplitBar: View {
    let speakingMinutes: Double
    let listeningMinutes: Double

    private var speakingShare: Double {
        let total = speakingMinutes + listeningMinutes
        return total > 0 ? speakingMinutes / total : 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule()
                        .fill(.primary)
                        .frame(width: max(6, proxy.size.width * CGFloat(speakingShare)))
                        .opacity(speakingShare > 0 ? 1 : 0)
                        .widgetAccentable()
                }
            }
            .frame(height: 6)
            .accessibilityHidden(true)
            HStack(spacing: 4) {
                Label("\(YapWidgetFormat.minutes(speakingMinutes)) speaking", systemImage: "mic.fill")
                Spacer(minLength: 0)
                Label("\(YapWidgetFormat.minutes(listeningMinutes)) listening", systemImage: "ear")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }
}

private struct YapRhythmStatTile: View {
    let title: String
    let value: String
    let symbolName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 3) {
                Image(systemName: symbolName)
                Text(title)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            Text(value)
                .font(.system(.subheadline, design: .rounded).weight(.bold))
                .monospacedDigit()
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background { YapWidgetTileBackground(cornerRadius: 10) }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Small

/// A ring around the number, with the range above it and the rest under it.
private struct YapRhythmSmallView: View {
    let entry: YapVoiceRhythmEntry

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(entry.snapshot.range.shortLabel.uppercased())
                    .font(.caption2.weight(.semibold))
                    .tracking(0.4)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                YapRhythmStreakBadge(days: entry.snapshot.activeStreakDays)
            }
            .lineLimit(1)
            ZStack {
                YapWidgetProgressRing(progress: entry.ringProgress, lineWidth: 10)
                VStack(spacing: 0) {
                    Text(entry.heroValue)
                        .font(.system(.title3, design: .rounded).weight(.bold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .widgetAccentable()
                    Text(entry.heroUnit)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .padding(.horizontal, 16)
            }
            // Square, so the number is fitted to the inside of the ring and not to the widget.
            .aspectRatio(1, contentMode: .fit)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(entry.inlineText)
            Text(entry.secondaryLine)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}

// MARK: - Medium

/// The number and what goes with it on the left; the range pill over the week's bars on
/// the right.
private struct YapRhythmMediumView: View {
    let entry: YapVoiceRhythmEntry

    private var caption: String {
        guard entry.metric == .words, entry.snapshot.range == .today, let goal = entry.goalLine else {
            return entry.heroCaption
        }
        return "\(entry.heroCaption) · \(goal)"
    }

    var body: some View {
        GeometryReader { proxy in
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    YapRhythmHeroValue(entry: entry)
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    YapRhythmStreakBadge(days: entry.snapshot.activeStreakDays, isSpelledOut: true)
                    Text(entry.speakListenLine)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .frame(width: max(0, (proxy.size.width - 12) * 0.45), alignment: .leading)
                VStack(alignment: .trailing, spacing: 6) {
                    YapRhythmRangePill(snapshot: entry.snapshot)
                    YapRhythmBarChart(bars: entry.snapshot.last7DayBars)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

// MARK: - Large

/// Everything: the number, the goal ring and the range pill; the month as tiles;
/// speaking against listening; three counts; and the sounds heard most.
private struct YapRhythmLargeView: View {
    let entry: YapVoiceRhythmEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    YapRhythmHeroValue(entry: entry, size: 32)
                    Text(entry.heroCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
                goalRing
                YapRhythmRangePill(snapshot: entry.snapshot)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("30-Day Activity")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                YapRhythmHeatmap(activity: entry.snapshot.last30DayActivity)
            }
            .frame(maxHeight: .infinity)
            YapRhythmSplitBar(
                speakingMinutes: entry.snapshot.speakingMinutes,
                listeningMinutes: entry.snapshot.listeningMinutes
            )
            HStack(spacing: 8) {
                YapRhythmStatTile(
                    title: "Dictations",
                    value: YapWidgetFormat.grouped(entry.snapshot.dictationCount),
                    symbolName: "mic.fill"
                )
                YapRhythmStatTile(
                    title: "Streak",
                    value: "\(entry.snapshot.activeStreakDays)d",
                    symbolName: "flame.fill"
                )
                YapRhythmStatTile(
                    title: "Chill Score",
                    value: entry.snapshot.chillScore.map { "\($0)" } ?? "–",
                    symbolName: "leaf"
                )
            }
            if !entry.snapshot.topSounds.isEmpty {
                Label(entry.snapshot.topSounds.map(\.label).joined(separator: " · "), systemImage: "waveform")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    /// Today's words against the daily goal, whatever number the widget is set to.
    private var goalRing: some View {
        ZStack {
            YapWidgetProgressRing(progress: entry.snapshot.goalProgress, lineWidth: 6)
            Text("\(entry.snapshot.goalPercent)%")
                .font(.system(.caption2, design: .rounded).weight(.bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, 9)
        }
        .frame(width: 50, height: 50)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.goalLine ?? "")
    }
}
