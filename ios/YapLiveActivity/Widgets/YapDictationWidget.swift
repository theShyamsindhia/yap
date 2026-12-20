import AppIntents
import SwiftUI
import WidgetKit
import YapCore

// Recent Dictations: the last thing that was dictated, a button that copies it, and a
// button that starts the next one. The large widget lists the last four, each with its
// own Copy.
//
// What is shown is decided in `YapWidgetSnapshotBuilder`. With Privacy Lock on it does
// not read the history at all: the widget gets no word, no count and no time, and draws
// its lock with the Dictate button under it, which gives nothing away. A widget set not
// to show previews is handed no words either, only how many there were.
//
// The words in this file are exported with a build, and a build is turned down when one
// of them names a product or a feature of the platform, so a dictation made on a paired
// computer is from a "Paired Computer" and one made here is from "This Device".

// MARK: - Configuration

/// "Source Filter": where a dictation was made.
enum YapDictationSourceFilterOption: String, AppEnum {
    case all
    case thisDevice
    case computer
    case keyboard

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Source"
    static let caseDisplayRepresentations: [YapDictationSourceFilterOption: DisplayRepresentation] = [
        .all: "All Sources",
        .thisDevice: "This Device",
        .computer: "Paired Computer",
        .keyboard: "Keyboard",
    ]

    /// The same choice in YapCore, where what it lets through is decided and unit tested.
    var filter: YapWidgetDictationSourceFilter {
        switch self {
        case .all: return .all
        case .thisDevice: return .thisDevice
        case .computer: return .computer
        case .keyboard: return .keyboard
        }
    }
}

struct YapDictationConfigIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Configure Dictations"
    static let description = IntentDescription("Filter dictation sources and choose whether text previews are shown.")
    static let isDiscoverable: Bool = false

    @Parameter(title: "Source Filter", default: .all)
    var sourceFilter: YapDictationSourceFilterOption

    @Parameter(title: "Show Text Preview", default: true)
    var showPreview: Bool

    @Parameter(title: "Show Word Count", default: true)
    var showWordCount: Bool

    init() {}
}

// MARK: - Timeline

struct YapDictationEntry: TimelineEntry {
    let date: Date
    let snapshot: YapDictationWidgetSnapshot
    let showPreview: Bool
    let showWordCount: Bool
}

struct YapDictationProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> YapDictationEntry {
        let now = Date()
        return YapDictationEntry(date: now, snapshot: Self.sample(now: now), showPreview: true, showWordCount: true)
    }

    func snapshot(for configuration: YapDictationConfigIntent, in context: Context) async -> YapDictationEntry {
        let now = Date()
        guard context.isPreview else { return entry(for: configuration, at: now) }
        // The gallery shows what the widget is for, never what was really dictated.
        return YapDictationEntry(
            date: now,
            snapshot: Self.sample(now: now, showPreview: configuration.showPreview),
            showPreview: configuration.showPreview,
            showWordCount: configuration.showWordCount
        )
    }

    func timeline(for configuration: YapDictationConfigIntent, in context: Context) async -> Timeline<YapDictationEntry> {
        let now = Date()
        let first = entry(for: configuration, at: now)
        // A Copied checkmark goes away by itself; otherwise the history is read again
        // within the hour.
        let plan = first.snapshot.refreshPlan(now: now)
        var entries = plan.entryDates.map { $0 == now ? first : entry(for: configuration, at: $0) }
        let reloadAt = plan.reloadAfter ?? now.addingTimeInterval(YapDictationWidgetSnapshot.idleRefresh)

        // "4m ago" has to become "5m ago" a minute later, and nothing is dictated in
        // between to cause a reload: the same snapshot is shown again at each minute.
        if let last = entries.last {
            let ticks = Self.minuteTicks(newest: last.snapshot.latest?.createdAt, after: last.date, until: reloadAt)
            entries += ticks.map {
                YapDictationEntry(
                    date: $0,
                    snapshot: last.snapshot,
                    showPreview: last.showPreview,
                    showWordCount: last.showWordCount
                )
            }
        }
        return Timeline(entries: entries, policy: .after(reloadAt))
    }

    /// The moments between `start` and `end` at which the newest dictation turns a whole
    /// minute older, up to the hour: from then on its age is written in hours, and the
    /// hourly reload is enough. No dictation, no moments.
    static func minuteTicks(newest: Date?, after start: Date, until end: Date) -> [Date] {
        guard let newest else { return [] }
        var ticks: [Date] = []
        var minute = Int(max(0, start.timeIntervalSince(newest)) / 60) + 1
        while minute <= 60 {
            let date = newest.addingTimeInterval(TimeInterval(minute * 60))
            guard date < end else { break }
            if date > start { ticks.append(date) }
            minute += 1
        }
        return ticks
    }

    private func entry(for configuration: YapDictationConfigIntent, at date: Date) -> YapDictationEntry {
        YapDictationEntry(
            date: date,
            snapshot: YapWidgetSnapshotBuilder.dictations(
                store: YapSharedStore.shared,
                filter: configuration.sourceFilter.filter,
                showPreview: configuration.showPreview,
                now: date
            ),
            showPreview: configuration.showPreview,
            showWordCount: configuration.showWordCount
        )
    }

    /// Made-up dictations for the gallery and the placeholder.
    private static func sample(now: Date, showPreview: Bool = true) -> YapDictationWidgetSnapshot {
        let rows: [(text: String, words: Int, minutesAgo: Double, symbol: String, label: String)] = [
            ("Let's move the design review to Thursday afternoon so everyone can make it.", 13, 3, "mic", "Yap"),
            ("Thanks for the quick turnaround, the new build feels much faster.", 11, 42, "keyboard", "Keyboard"),
            ("Remember to book the room for the planning session next week.", 11, 95, "mic.badge.plus", "Quick Dictate"),
            ("Draft the release notes and send them over before lunch.", 10, 180, "desktopcomputer", "Computer"),
        ]
        return YapDictationWidgetSnapshot(
            items: rows.map { row in
                YapWidgetDictationRow(
                    id: UUID(),
                    preview: showPreview ? row.text : "",
                    wordCount: row.words,
                    createdAt: now.addingTimeInterval(-row.minutesAgo * 60),
                    sourceSymbol: row.symbol,
                    sourceLabel: row.label
                )
            },
            todayCount: rows.count
        )
    }
}

// MARK: - Widget

struct YapDictationWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: YapWidgetKind.dictation,
            intent: YapDictationConfigIntent.self,
            provider: YapDictationProvider()
        ) { entry in
            YapDictationWidgetView(entry: entry)
        }
        .configurationDisplayName("Recent Dictations")
        .description("Glance at your latest dictation, copy it in one tap, or start dictating right away.")
        .supportedFamilies([.accessoryInline, .accessoryRectangular, .systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: - Words

private extension YapDictationEntry {
    /// "3m ago", counted from when this entry is shown.
    func ago(_ row: YapWidgetDictationRow) -> String {
        YapWidgetFormat.ago(row.createdAt, now: date)
    }

    func words(_ row: YapWidgetDictationRow) -> String {
        YapWidgetFormat.count(row.wordCount, "word")
    }

    /// Whether there are words of this row to show: the widget is set to show previews,
    /// and the builder handed some over.
    func showsText(of row: YapWidgetDictationRow) -> Bool {
        showPreview && !row.preview.isEmpty
    }

    /// "3m ago · 24 words", or only the time for a widget set not to count.
    func caption(_ row: YapWidgetDictationRow) -> String {
        showWordCount ? "\(ago(row)) · \(words(row))" : ago(row)
    }
}

// MARK: - Views

struct YapDictationWidgetView: View {
    let entry: YapDictationEntry

    @Environment(\.widgetFamily) private var family

    private var snapshot: YapDictationWidgetSnapshot { entry.snapshot }

    private var isAccessory: Bool {
        family == .accessoryInline || family == .accessoryRectangular
    }

    /// The history, at the latest dictation. With nothing dictated yet the small
    /// families say "Tap to dictate", and a tap there dictates.
    private var url: URL {
        if snapshot.isEmpty, isAccessory { return YapWidgetLink.quickDictate }
        return YapWidgetLink.history(id: snapshot.latest?.id)
    }

    var body: some View {
        content
            .widgetURL(url)
            .yapWidgetCardBackground()
    }

    @ViewBuilder
    private var content: some View {
        if snapshot.isPrivacyLocked {
            YapDictationLockedView(isAccessory: isAccessory)
        } else if let latest = snapshot.latest {
            switch family {
            case .accessoryInline:
                Label(entry.caption(latest), systemImage: "mic.fill")
            case .accessoryRectangular:
                YapDictationRectangularView(entry: entry, latest: latest)
            case .systemMedium:
                YapDictationMediumView(entry: entry, latest: latest)
            case .systemLarge:
                YapDictationLargeView(entry: entry)
            default:
                YapDictationSmallView(entry: entry, latest: latest)
            }
        } else {
            YapDictationEmptyView()
        }
    }
}

/// The lock, and under it the one thing a locked widget can still do: start a dictation.
private struct YapDictationLockedView: View {
    let isAccessory: Bool

    var body: some View {
        if isAccessory {
            locked
        } else {
            VStack(spacing: 6) {
                locked
                YapDictationDictateButton(title: "Dictate")
            }
        }
    }

    private var locked: some View {
        YapWidgetLockedView(detail: "Dictation history is protected.", inlineTitle: "Dictations locked")
    }
}

/// Nothing dictated yet, or nothing from the source the widget is set to.
private struct YapDictationEmptyView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryInline:
            Label("Tap to dictate", systemImage: "mic")
        case .accessoryRectangular:
            YapWidgetEmptyView(symbolName: "mic", title: "No Dictations Yet", detail: "Tap to dictate")
        default:
            YapWidgetEmptyView(
                symbolName: "mic",
                title: "No Dictations Yet",
                detail: "What you dictate next shows up here."
            ) {
                YapDictationDictateButton(title: "Start Dictating")
            }
        }
    }
}

private struct YapDictationRectangularView: View {
    let entry: YapDictationEntry
    let latest: YapWidgetDictationRow

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: "mic.fill")
                    .widgetAccentable()
                Text("Last Dictation")
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(entry.ago(latest))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .font(.caption.weight(.semibold))

            if entry.showsText(of: latest) {
                Text(latest.preview)
                    .font(.caption2)
                    .lineLimit(2)
                    .privacySensitive()
            } else {
                Text(entry.showWordCount ? "\(entry.words(latest)) · Ready to copy" : "Ready to copy")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct YapDictationSmallView: View {
    let entry: YapDictationEntry
    let latest: YapWidgetDictationRow

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "mic.fill")
                    .widgetAccentable()
                Text(entry.ago(latest))
                    .monospacedDigit()
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)

            YapDictationPreview(entry: entry, row: latest, font: .footnote, lines: 3)
                .frame(maxHeight: .infinity, alignment: .topLeading)

            HStack(spacing: 6) {
                YapDictationCopyButton(row: latest)
                Spacer(minLength: 0)
                YapDictationDictateButton(title: nil)
            }
        }
    }
}

private struct YapDictationMediumView: View {
    let entry: YapDictationEntry
    let latest: YapWidgetDictationRow

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "mic.fill")
                    .widgetAccentable()
                Text("Latest Dictation")
                    .lineLimit(1)
                Text(entry.ago(latest))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                YapDictationDictateButton(title: "Dictate")
            }
            .font(.caption.weight(.semibold))

            YapDictationPreview(entry: entry, row: latest, font: .subheadline, lines: 3)
                .frame(maxHeight: .infinity, alignment: .topLeading)

            HStack(spacing: 6) {
                if entry.showWordCount {
                    Text(entry.words(latest))
                        .monospacedDigit()
                }
                Label(latest.sourceLabel, systemImage: latest.sourceSymbol)
                    .labelStyle(.titleAndIcon)
                Spacer(minLength: 4)
                YapDictationCopyButton(row: latest)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }
}

private struct YapDictationLargeView: View {
    let entry: YapDictationEntry

    var body: some View {
        let rows = entry.snapshot.items
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Recent Dictations")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text("Today: \(entry.snapshot.todayCount)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                YapDictationDictateButton(title: "Dictate")
            }
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 {
                        Divider()
                    }
                    YapDictationRowView(entry: entry, row: row)
                        .padding(.vertical, 6)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }
}

// MARK: - Pieces

/// One dictation in the large widget: where it was made, two lines of it, when, and its
/// own Copy. The text opens that dictation in Yap.
private struct YapDictationRowView: View {
    let entry: YapDictationEntry
    let row: YapWidgetDictationRow

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Link(destination: YapWidgetLink.history(id: row.id)) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: row.sourceSymbol)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(width: 20)
                        .accessibilityLabel(row.sourceLabel)
                    VStack(alignment: .leading, spacing: 2) {
                        YapDictationPreview(entry: entry, row: row, font: .footnote, lines: 2, showsCount: false)
                        Text(entry.caption(row))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            YapDictationCopyButton(row: row, isCompact: true)
        }
    }
}

/// The words of a dictation, or "Snippet hidden" for a widget set not to show them.
private struct YapDictationPreview: View {
    let entry: YapDictationEntry
    let row: YapWidgetDictationRow
    let font: Font
    let lines: Int
    /// Under "Snippet hidden", how many words there were. Off where that is said nearby.
    var showsCount = true

    var body: some View {
        if entry.showsText(of: row) {
            Text(row.preview)
                .font(font)
                .foregroundStyle(.primary)
                .lineLimit(lines)
                .multilineTextAlignment(.leading)
                // Hidden by the system's own setting while the device is locked, whether
                // or not Privacy Lock is on.
                .privacySensitive()
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text("Snippet hidden")
                    .font(font.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if showsCount, entry.showWordCount {
                    Text(entry.words(row))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
        }
    }
}

/// Copy for one dictation. For a few seconds after it is pressed it is a checkmark, in
/// the accent: the text is on the clipboard. The intent asks about Privacy Lock again
/// when it runs.
private struct YapDictationCopyButton: View {
    let row: YapWidgetDictationRow
    /// A 28-point circle with the glyph alone, for a row of the large widget.
    var isCompact = false

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        Button(intent: YapWidgetCopyDictationIntent(dictationID: row.id)) {
            if isCompact {
                Image(systemName: row.isCopied ? "checkmark" : "doc.on.doc")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(glyphStyle)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(.quaternary))
                    .widgetAccentable(row.isCopied)
            } else {
                YapWidgetPill(
                    title: row.isCopied ? "Copied" : "Copy",
                    systemImage: row.isCopied ? "checkmark" : "doc.on.doc",
                    isSelected: row.isCopied
                )
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(row.isCopied ? "Copied" : "Copy dictation")
    }

    private var glyphStyle: AnyShapeStyle {
        guard row.isCopied else { return AnyShapeStyle(.secondary) }
        return renderingMode == .fullColor ? AnyShapeStyle(YapWidgetTheme.accent) : AnyShapeStyle(.primary)
    }
}

/// Starts a dictation without opening Yap, and finishes the one that is running.
private struct YapDictationDictateButton: View {
    /// `nil`: the microphone alone.
    let title: String?

    var body: some View {
        Button(intent: YapQuickDictateIntent()) {
            YapWidgetPill(title: title, systemImage: "mic.fill")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dictate")
    }
}
