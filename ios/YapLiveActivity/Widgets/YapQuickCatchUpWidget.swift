import AppIntents
import SwiftUI
import WidgetKit
import YapCore

// Quick Catch-Up: what was said in the last 5, 10 or 15 minutes of Ambient Listening or
// a meeting, and what was read off the photos taken in that time, as a few bullets.
//
// The bullets are the extractive summary and nothing else: `YapWidgetSnapshotBuilder`
// makes them in a fraction of a millisecond, without a language model and without the
// network. With Privacy Lock on the builder reads neither the turns nor the photos, and
// what it hands over holds no bullet and no count: the widget draws its lock.
//
// The 5m / 10m / 15m pills, Copy and Mark work without opening Yap. The words in this
// file are exported with a build, and a build is turned down when one of them names a
// product or a feature of the platform.

// MARK: - Configuration

/// "Time Window": left on its default the widget follows its own pills.
enum YapWidgetCatchUpWindowOption: String, AppEnum {
    case auto
    case five
    case ten
    case fifteen

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Time Window"
    static let caseDisplayRepresentations: [YapWidgetCatchUpWindowOption: DisplayRepresentation] = [
        .auto: "Default (Interactive)",
        .five: "Last 5 minutes",
        .ten: "Last 10 minutes",
        .fifteen: "Last 15 minutes",
    ]

    /// The window the widget is pinned to. `nil`: it follows its pills.
    var pinnedWindow: YapCatchUpWindow? {
        switch self {
        case .auto: return nil
        case .five: return .fiveMinutes
        case .ten: return .tenMinutes
        case .fifteen: return .fifteenMinutes
        }
    }
}

struct YapCatchUpConfigIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Configure Quick Catch-Up"
    static let description = IntentDescription("Choose the recap time window and display options.")
    static let isDiscoverable: Bool = false

    @Parameter(title: "Time Window", default: .auto)
    var window: YapWidgetCatchUpWindowOption

    @Parameter(title: "Include Visual Notes", default: true)
    var includeVisualNotes: Bool

    @Parameter(title: "Show Speaker Names", default: true)
    var showSpeakers: Bool

    init() {}
}

// MARK: - Timeline

struct YapCatchUpEntry: TimelineEntry {
    let date: Date
    let snapshot: YapCatchUpWidgetSnapshot
    /// Handed on to Copy, which works its text out again when it is pressed.
    let includeVisualNotes: Bool
}

struct YapCatchUpProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> YapCatchUpEntry {
        YapCatchUpEntry(date: Date(), snapshot: Self.sample(window: .tenMinutes), includeVisualNotes: true)
    }

    func snapshot(for configuration: YapCatchUpConfigIntent, in context: Context) async -> YapCatchUpEntry {
        guard context.isPreview else { return entry(for: configuration, at: Date()) }
        // The gallery shows what the widget is for, never what was really said.
        let pinned = configuration.window.pinnedWindow
        return YapCatchUpEntry(
            date: Date(),
            snapshot: Self.sample(window: pinned ?? .tenMinutes, isWindowInteractive: pinned == nil),
            includeVisualNotes: configuration.includeVisualNotes
        )
    }

    func timeline(for configuration: YapCatchUpConfigIntent, in context: Context) async -> Timeline<YapCatchUpEntry> {
        let now = Date()
        let first = entry(for: configuration, at: now)
        // A Copied checkmark goes away by itself, and a summary goes quiet once what it
        // is about is older than its window: neither needs Yap to be running.
        let plan = first.snapshot.refreshPlan(now: now)
        let entries = plan.entryDates.map { $0 == now ? first : entry(for: configuration, at: $0) }
        let policy: TimelineReloadPolicy = plan.reloadAfter.map { .after($0) } ?? .atEnd
        return Timeline(entries: entries, policy: policy)
    }

    private func entry(for configuration: YapCatchUpConfigIntent, at date: Date) -> YapCatchUpEntry {
        YapCatchUpEntry(
            date: date,
            snapshot: YapWidgetSnapshotBuilder.catchUp(
                store: YapSharedStore.shared,
                configuredWindow: configuration.window.pinnedWindow,
                includeVisualNotes: configuration.includeVisualNotes,
                showSpeakers: configuration.showSpeakers,
                now: date
            ),
            includeVisualNotes: configuration.includeVisualNotes
        )
    }

    /// A made-up conversation for the gallery and the placeholder.
    private static func sample(window: YapCatchUpWindow, isWindowInteractive: Bool = true) -> YapCatchUpWidgetSnapshot {
        YapCatchUpWidgetSnapshot(
            window: window,
            isWindowInteractive: isWindowInteractive,
            isEmpty: false,
            headline: "Meeting · 12 turns across 3 speakers",
            bullets: [
                "Decision: Ship the keyboard update on Friday",
                "Action: Follow up with design about the icons",
                "Open Q: Can we confirm the launch budget?",
                "Whiteboard: Launch plan · QA sign-off",
            ],
            turnCount: 12,
            speakerCount: 3,
            visualNoteCount: 1,
            timeSpan: "Last \(window.shortLabel)"
        )
    }
}

// MARK: - Widget

struct YapQuickCatchUpWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: YapWidgetKind.catchUp,
            intent: YapCatchUpConfigIntent.self,
            provider: YapCatchUpProvider()
        ) { entry in
            YapCatchUpWidgetView(entry: entry)
        }
        .configurationDisplayName("Quick Catch-Up")
        .description("See a concise recap of the last 5, 10, or 15 minutes of captured conversation and visual notes.")
        .supportedFamilies([.accessoryInline, .accessoryRectangular, .systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: - Words

private extension YapCatchUpWidgetSnapshot {
    /// "Quiet last 10m".
    var quietTitle: String {
        "Quiet last \(window.shortLabel)"
    }

    /// "12 turns", or "1 note" when nothing was said and a photo was taken.
    var countLabel: String {
        turnCount > 0 || visualNoteCount == 0
            ? YapWidgetFormat.count(turnCount, "turn")
            : YapWidgetFormat.count(visualNoteCount, "note")
    }

    /// The one-line family: a bullet when it is short enough to be read at a glance,
    /// otherwise how much there is.
    var inlineText: String {
        if let first = bullets.first, first.count <= 28 { return first }
        return "\(window.shortLabel) · \(countLabel)"
    }
}

// MARK: - Views

struct YapCatchUpWidgetView: View {
    let entry: YapCatchUpEntry

    @Environment(\.widgetFamily) private var family

    private var snapshot: YapCatchUpWidgetSnapshot { entry.snapshot }

    var body: some View {
        content
            .widgetURL(YapWidgetLink.catchUp(window: snapshot.window))
            .yapWidgetCardBackground()
    }

    @ViewBuilder
    private var content: some View {
        if snapshot.isPrivacyLocked {
            // Handed nothing but the lock: no turn, no count, no Copy.
            YapWidgetLockedView(
                detail: family == .accessoryRectangular
                    ? "Privacy Lock is active"
                    : "Turn off Privacy Lock to view Catch-Up",
                inlineTitle: "Catch-Up locked"
            )
        } else {
            switch family {
            case .accessoryInline:
                YapCatchUpInlineView(snapshot: snapshot)
            case .accessoryRectangular:
                YapCatchUpRectangularView(snapshot: snapshot)
            case .systemMedium:
                YapCatchUpMediumView(entry: entry)
            case .systemLarge:
                YapCatchUpLargeView(entry: entry)
            default:
                YapCatchUpSmallView(snapshot: snapshot)
            }
        }
    }
}

/// `[sparkles] Quiet last 10m`, `[sparkles] 10m · 12 turns`, or one short bullet.
private struct YapCatchUpInlineView: View {
    let snapshot: YapCatchUpWidgetSnapshot

    var body: some View {
        if snapshot.isEmpty {
            Label(snapshot.quietTitle, systemImage: "sparkles")
        } else {
            Label(snapshot.inlineText, systemImage: "sparkles")
                .privacySensitive()
        }
    }
}

private struct YapCatchUpRectangularView: View {
    let snapshot: YapCatchUpWidgetSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                    .widgetAccentable()
                Text("Catch-Up · \(snapshot.window.shortLabel)")
                    .lineLimit(1)
                if snapshot.isLiveListening {
                    YapWidgetLiveDot()
                }
            }
            .font(.caption.weight(.semibold))

            if snapshot.isEmpty {
                Text("Quiet last \(snapshot.window.displayTitle)")
                    .font(.caption2)
                    .lineLimit(1)
                Text("Tap to open Yap")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                YapCatchUpBulletList(bullets: Array(snapshot.bullets.prefix(2)), font: .caption2, linesEach: 1, spacing: 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct YapCatchUpSmallView: View {
    let snapshot: YapCatchUpWidgetSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                YapCatchUpTitle(snapshot: snapshot)
                Spacer(minLength: 2)
                YapWidgetPill(title: snapshot.window.shortLabel, isSelected: true)
            }
            if snapshot.isEmpty {
                YapCatchUpQuietView(snapshot: snapshot, showsDetail: false)
            } else {
                YapCatchUpBulletList(bullets: Array(snapshot.bullets.prefix(2)), font: .caption, linesEach: 2)
                Spacer(minLength: 0)
                Text(snapshot.countLabel)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct YapCatchUpMediumView: View {
    let entry: YapCatchUpEntry

    var body: some View {
        let snapshot = entry.snapshot
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                YapCatchUpTitle(snapshot: snapshot)
                Spacer(minLength: 4)
                YapCatchUpWindowPicker(snapshot: snapshot)
            }
            if snapshot.isEmpty {
                YapCatchUpQuietView(snapshot: snapshot, showsDetail: true)
            } else {
                let bullets = Array(snapshot.bullets.prefix(3))
                // Two lines each where they fit, as in the Live Activity; then fewer
                // bullets, then one line each.
                ViewThatFits(in: .vertical) {
                    YapCatchUpBulletList(bullets: bullets, font: .footnote, linesEach: 2)
                    YapCatchUpBulletList(bullets: Array(bullets.prefix(2)), font: .footnote, linesEach: 2)
                    YapCatchUpBulletList(bullets: bullets, font: .footnote, linesEach: 1)
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
            HStack(spacing: 6) {
                Text(snapshot.timeSpan)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                YapCatchUpMarkButton(snapshot: snapshot, title: "Mark")
                YapCatchUpCopyButton(entry: entry, title: "Copy")
            }
        }
    }
}

private struct YapCatchUpLargeView: View {
    let entry: YapCatchUpEntry

    var body: some View {
        let snapshot = entry.snapshot
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                YapCatchUpTitle(snapshot: snapshot)
                Spacer(minLength: 4)
                YapCatchUpWindowPicker(snapshot: snapshot)
            }
            if snapshot.isEmpty {
                YapCatchUpQuietView(snapshot: snapshot, showsDetail: true)
            } else {
                Text(snapshot.headline)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                ViewThatFits(in: .vertical) {
                    YapCatchUpBulletList(bullets: snapshot.bullets, font: .subheadline, linesEach: 3, spacing: 10, showsTags: true)
                    YapCatchUpBulletList(bullets: snapshot.bullets, font: .subheadline, linesEach: 2, spacing: 10, showsTags: true)
                    YapCatchUpBulletList(bullets: snapshot.bullets, font: .subheadline, linesEach: 1, spacing: 8, showsTags: true)
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
            HStack(spacing: 6) {
                YapCatchUpCopyButton(entry: entry, title: "Copy Recap")
                YapCatchUpMarkButton(snapshot: snapshot, title: "Mark Moment")
                Spacer(minLength: 4)
                Link(destination: YapWidgetLink.catchUp(window: snapshot.window)) {
                    HStack(spacing: 3) {
                        Text("Open Full Recap")
                        Image(systemName: "chevron.right")
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            }
        }
    }
}

// MARK: - Pieces

/// `[sparkles] Catch-Up`, with the dot while Ambient Listening or a meeting is capturing.
private struct YapCatchUpTitle: View {
    let snapshot: YapCatchUpWidgetSnapshot

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "sparkles")
                .widgetAccentable()
            Text("Catch-Up")
                .lineLimit(1)
            if snapshot.isLiveListening {
                YapWidgetLiveDot()
            }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.primary)
    }
}

/// The 5m / 10m / 15m pills in one capsule. Pinned to a window, the widget shows that
/// window as a badge and has nothing to press.
private struct YapCatchUpWindowPicker: View {
    let snapshot: YapCatchUpWidgetSnapshot

    var body: some View {
        if snapshot.isWindowInteractive {
            HStack(spacing: 0) {
                ForEach(YapCatchUpWindow.allCases) { window in
                    Button(intent: YapWidgetSelectCatchUpWindowIntent(minutes: window.minutes)) {
                        YapWidgetPill(
                            title: window.shortLabel,
                            isSelected: window == snapshot.window,
                            showsBackground: false
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Last \(window.minutes) minutes")
                    .accessibilityAddTraits(window == snapshot.window ? .isSelected : [])
                }
            }
            .background(Capsule().fill(.quaternary))
        } else {
            YapWidgetPill(title: snapshot.window.shortLabel, isSelected: true)
                .accessibilityLabel("Last \(snapshot.window.minutes) minutes")
        }
    }
}

/// The bullets. In the large widget a bullet that says what it is about (a decision, an
/// action, an open question, a whiteboard) leads with that instead of a dot.
private struct YapCatchUpBulletList: View {
    let bullets: [String]
    let font: Font
    let linesEach: Int
    var spacing: CGFloat = 3
    var showsTags = false

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(bullets.enumerated()), id: \.offset) { _, bullet in
                row(bullet)
            }
        }
        .font(font)
        // Hidden by the system's own setting while the device is locked, whether or not
        // Privacy Lock is on.
        .privacySensitive()
    }

    @ViewBuilder
    private func row(_ bullet: String) -> some View {
        let parsed: (tag: YapWidgetBulletTag?, body: String) = showsTags
            ? YapWidgetBulletTag.parse(bullet)
            : (tag: nil, body: bullet)
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if let tag = parsed.tag {
                Image(systemName: tag.symbolName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                    .widgetAccentable()
                    .accessibilityHidden(true)
                Text("\(Text(tag.label).fontWeight(.semibold).foregroundStyle(.secondary))  \(parsed.body)")
                    .lineLimit(linesEach)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("•")
                    .foregroundStyle(.tertiary)
                    .frame(width: showsTags ? 16 : nil)
                    .accessibilityHidden(true)
                Text(parsed.body)
                    .lineLimit(linesEach)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Nothing was said and nothing was photographed in the window.
private struct YapCatchUpQuietView: View {
    let snapshot: YapCatchUpWidgetSnapshot
    let showsDetail: Bool

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: "waveform")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text(snapshot.quietTitle)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if showsDetail {
                Text(snapshot.isLiveListening ? "Listening for what comes next" : "Start Ambient Listening or a meeting in Yap")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Copy, which turns into a checkmark for a few seconds once the text is on the
/// clipboard. Not there at all with nothing to copy, and never with Privacy Lock on.
private struct YapCatchUpCopyButton: View {
    let entry: YapCatchUpEntry
    let title: String

    var body: some View {
        if entry.snapshot.canCopy {
            let isCopied = entry.snapshot.isCopiedFeedbackActive
            Button(
                intent: YapWidgetCopyCatchUpIntent(
                    minutes: entry.snapshot.window.minutes,
                    includeVisualNotes: entry.includeVisualNotes
                )
            ) {
                YapWidgetPill(
                    title: isCopied ? "Copied" : title,
                    systemImage: isCopied ? "checkmark" : "doc.on.doc",
                    isSelected: isCopied
                )
            }
            .buttonStyle(.plain)
        }
    }
}

/// Mark, while there is a conversation being captured to mark a moment in.
private struct YapCatchUpMarkButton: View {
    let snapshot: YapCatchUpWidgetSnapshot
    let title: String

    var body: some View {
        if snapshot.canMarkMoment {
            Button(intent: YapMarkMomentIntent()) {
                YapWidgetPill(title: title, systemImage: "bookmark")
            }
            .buttonStyle(.plain)
        }
    }
}
