import AppIntents
import SwiftUI
import WidgetKit
import YapCore

// Visual Notes: the photos of whiteboards and slides taken in Yap, with what was read in
// them, and a button that opens Yap's camera for the next one.
//
// What it shows is decided in YapCore (`YapWidgetSnapshotBuilder.visualNotes`), where it is
// unit tested; this file only lays the snapshot out. With Privacy Lock on, the snapshot
// holds no photo's file and no text, so there is nothing here to hide: the widget shows a
// lock and the camera button, which gives nothing away.
//
// A photo is never read whole. `YapWidgetArtworkView` reads a small thumbnail of it, and
// one entry shows at most `YapWidgetImageLoader.maxThumbnailsPerEntry` of them.
//
// The words here are exported with a build, and a build is turned down when one of them
// names a product or a feature of the platform, so they stay generic.

// MARK: - What It Is Set To Show

/// "Filter" when the widget is edited.
enum YapVisualKindFilterOption: String, AppEnum {
    case whiteboardsAndSlides
    case all
    case whiteboards
    case slides

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Filter"
    static let caseDisplayRepresentations: [YapVisualKindFilterOption: DisplayRepresentation] = [
        .whiteboardsAndSlides: "Whiteboards & Slides",
        .all: "All Visual Notes",
        .whiteboards: "Whiteboards Only",
        .slides: "Slides Only",
    ]

    /// The same choice, as YapCore knows it.
    var filter: YapWidgetVisualKindFilter {
        switch self {
        case .whiteboardsAndSlides: return .whiteboardsAndSlides
        case .all: return .all
        case .whiteboards: return .whiteboards
        case .slides: return .slides
        }
    }
}

struct YapVisualNotesConfigIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Configure Visual Notes"
    static let description = IntentDescription(
        "Choose which kinds of visual notes to display and whether extracted text is shown."
    )

    @Parameter(title: "Filter", default: .whiteboardsAndSlides)
    var kindFilter: YapVisualKindFilterOption

    @Parameter(title: "Show Recognized Text", default: true)
    var showRecognizedText: Bool

    init() {}
}

// MARK: - Timeline

struct YapVisualNotesEntry: TimelineEntry {
    let date: Date
    let snapshot: YapVisualNotesWidgetSnapshot
    let showRecognizedText: Bool
}

struct YapVisualNotesProvider: AppIntentTimelineProvider {
    /// Drawn before anything is read, and redacted by the system: it holds nothing.
    func placeholder(in context: Context) -> YapVisualNotesEntry {
        YapVisualNotesEntry(date: Date(), snapshot: YapVisualNotesWidgetSnapshot(), showRecognizedText: true)
    }

    func snapshot(for configuration: YapVisualNotesConfigIntent, in context: Context) async -> YapVisualNotesEntry {
        entry(for: configuration, at: Date())
    }

    func timeline(for configuration: YapVisualNotesConfigIntent, in context: Context) async -> Timeline<YapVisualNotesEntry> {
        let now = Date()
        let first = entry(for: configuration, at: now)
        // One entry, asked for again in two hours so "12m ago" moves on. Yap reloads the
        // widget itself when a photo is added, read, edited, synced or deleted.
        let plan = first.snapshot.refreshPlan(now: now)
        let entries = plan.entryDates.map {
            YapVisualNotesEntry(date: $0, snapshot: first.snapshot, showRecognizedText: first.showRecognizedText)
        }
        return Timeline(entries: entries, policy: plan.reloadAfter.map { TimelineReloadPolicy.after($0) } ?? .never)
    }

    private func entry(for configuration: YapVisualNotesConfigIntent, at date: Date) -> YapVisualNotesEntry {
        // With Privacy Lock on this reads no photo at all: no record, no file, no text.
        let snapshot = YapWidgetSnapshotBuilder.visualNotes(
            store: .shared,
            filter: configuration.kindFilter.filter,
            showRecognizedText: configuration.showRecognizedText
        )
        return YapVisualNotesEntry(date: date, snapshot: snapshot, showRecognizedText: configuration.showRecognizedText)
    }
}

// MARK: - Widget

struct YapVisualNotesWidget: Widget {
    static let kind = YapWidgetKind.visuals

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: Self.kind,
            intent: YapVisualNotesConfigIntent.self,
            provider: YapVisualNotesProvider()
        ) { entry in
            YapVisualNotesWidgetView(entry: entry)
        }
        .configurationDisplayName("Visual Notes")
        .description("Preview recent whiteboard and slide captures with recognized text, or snap a new note.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .systemSmall, .systemMedium, .systemLarge])
        // The small widget is a photo from edge to edge. The other sizes put the margins
        // back themselves (`widgetContentMargins`).
        .contentMarginsDisabled()
    }
}

// MARK: - Views

struct YapVisualNotesWidgetView: View {
    let entry: YapVisualNotesEntry

    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.widgetContentMargins) private var margins

    private var snapshot: YapVisualNotesWidgetSnapshot { entry.snapshot }

    /// The photos this entry may draw: never more than an entry is allowed to decode.
    private var rows: [YapWidgetVisualRow] {
        Array(snapshot.moments.prefix(YapWidgetImageLoader.maxThumbnailsPerEntry))
    }

    var body: some View {
        content
            .widgetURL(destination)
    }

    /// Where a tap that is not on a button goes: the newest photo in Yap, and the camera
    /// when there is none. The round one is a camera button and nothing else.
    private var destination: URL {
        if family == .accessoryCircular { return YapWidgetLink.camera }
        if let latest = snapshot.latest { return YapWidgetLink.visualNote(id: latest.id) }
        if snapshot.isPrivacyLocked, family != .accessoryRectangular, family != .accessoryInline {
            return YapWidgetLink.visualNote(id: nil)
        }
        return YapWidgetLink.camera
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        case .accessoryCircular:
            circular
        case .accessoryInline:
            inline
        case .accessoryRectangular:
            rectangular
                .padding(margins)
                .yapWidgetCardBackground()
        default:
            if snapshot.isPrivacyLocked {
                locked
                    .padding(margins)
                    .yapWidgetCardBackground()
            } else if let latest = rows.first {
                switch family {
                case .systemSmall:
                    small(latest)
                case .systemMedium:
                    medium(latest)
                        .padding(margins)
                        .yapWidgetCardBackground()
                default:
                    large(latest, earlier: Array(rows.dropFirst()))
                        .padding(margins)
                        .yapWidgetCardBackground()
                }
            } else {
                empty
                    .padding(margins)
                    .yapWidgetCardBackground()
            }
        }
    }

    // MARK: Small Monochrome Families

    /// A camera button, whatever is in Yap: it shows nothing, so Privacy Lock changes nothing.
    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            Image(systemName: YapVisualNotesSnapButton.symbol)
                .font(.title3.weight(.semibold))
                .widgetAccentable()
        }
        .accessibilityLabel(YapVisualNotesSnapButton.title)
        .yapWidgetCardBackground()
    }

    /// One line, with nothing that was read in a photo.
    @ViewBuilder
    private var inline: some View {
        if snapshot.isPrivacyLocked {
            YapWidgetLockedView(inlineTitle: "Visual notes locked")
        } else if let latest = snapshot.latest {
            Label("\(latest.kind.displayLabel) · \(ago(latest))", systemImage: latest.kind.symbolName)
        } else {
            Label(YapVisualNotesSnapButton.title, systemImage: YapVisualNotesSnapButton.symbol)
        }
    }

    @ViewBuilder
    private var rectangular: some View {
        if snapshot.isPrivacyLocked {
            YapWidgetLockedView(detail: "Tap to snap a note")
        } else if let latest = snapshot.latest {
            VStack(alignment: .leading, spacing: 2) {
                Label("\(latest.kind.displayLabel) · \(ago(latest))", systemImage: latest.kind.symbolName)
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .widgetAccentable()
                if let text = latest.ocrPreview {
                    Text(text)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .privacySensitive()
                } else {
                    Text(noTextLine)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            YapWidgetEmptyView(symbolName: YapVisualNotesSnapButton.symbol, title: "Snap a Whiteboard", detail: "Tap to snap a note")
        }
    }

    // MARK: Locked And Empty

    /// Privacy Lock is on: a lock, and the camera button. No photo was read to draw this.
    private var locked: some View {
        VStack(spacing: 8) {
            YapWidgetLockedView(detail: family == .systemSmall ? nil : "Visual notes are protected.")
            YapVisualNotesSnapButton(style: .capsule)
        }
    }

    private var empty: some View {
        YapWidgetEmptyView(
            symbolName: YapVisualNotesSnapButton.symbol,
            title: "Snap a Whiteboard",
            detail: "Capture slides & boards for Quick Catch-Up."
        ) {
            YapVisualNotesSnapButton(style: .capsule)
                .padding(.top, 2)
        }
    }

    // MARK: Small

    /// The newest photo with what was read in it. In full color the photo fills the widget
    /// and the words sit on it; with one color to draw in, where a dark scrim would be
    /// drawn as a light one, the words sit under the photo instead.
    @ViewBuilder
    private func small(_ row: YapWidgetVisualRow) -> some View {
        if renderingMode == .fullColor {
            ZStack {
                YapVisualNotePhoto(row: row, maxPixelSize: YapWidgetImageLoader.grid)
                YapWidgetScrim()
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .top) {
                        Text(row.kind.displayLabel)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.ultraThinMaterial, in: Capsule())
                        Spacer(minLength: 4)
                        YapVisualNotesSnapButton(style: .frosted)
                    }
                    Spacer(minLength: 0)
                    if let text = row.ocrPreview {
                        Text(text)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .privacySensitive()
                    }
                    Text(ago(row))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.78))
                }
                .padding(12)
                // The words and the frosted marks are on a photo, light or dark outside.
                .environment(\.colorScheme, .dark)
            }
            .yapWidgetArtBackground()
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Label(row.kind.displayLabel, systemImage: row.kind.symbolName)
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .widgetAccentable()
                    Spacer(minLength: 4)
                    YapVisualNotesSnapButton(style: .icon)
                }
                YapVisualNotePhoto(row: row, maxPixelSize: YapWidgetImageLoader.grid)
                    .clipShape(RoundedRectangle(cornerRadius: YapWidgetTheme.tileCornerRadius, style: .continuous))
                Text(row.ocrPreview ?? ago(row))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .privacySensitive(row.ocrPreview != nil)
            }
            .padding(margins)
            .yapWidgetCardBackground()
        }
    }

    // MARK: Medium

    private func medium(_ row: YapWidgetVisualRow) -> some View {
        GeometryReader { proxy in
            HStack(spacing: 12) {
                YapVisualNotePhoto(row: row, maxPixelSize: YapWidgetImageLoader.grid)
                    .frame(width: proxy.size.width * 0.42)
                    .clipShape(RoundedRectangle(cornerRadius: YapWidgetTheme.tileCornerRadius, style: .continuous))
                    .overlay(alignment: .topLeading) {
                        // A frosted mark on the photo only where the photo keeps its colors.
                        if renderingMode == .fullColor {
                            Image(systemName: row.kind.symbolName)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(.ultraThinMaterial, in: Circle())
                                .environment(\.colorScheme, .dark)
                                .padding(6)
                                .accessibilityHidden(true)
                        }
                    }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Text(row.kind.displayLabel)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .widgetAccentable()
                        Text(ago(row))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        YapVisualNotesSnapButton(style: .icon)
                    }
                    recognizedText(row, font: .footnote, lines: 3)
                    Spacer(minLength: 0)
                    HStack(spacing: 4) {
                        Text(YapWidgetFormat.count(snapshot.totalCount, "note"))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        if row.isSynced {
                            syncedMark
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    // MARK: Large

    /// The newest photo wide across the top, and the two before it side by side under it,
    /// each opening its own photo in Yap.
    private func large(_ row: YapWidgetVisualRow, earlier: [YapWidgetVisualRow]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Visual Notes")
                    .font(.headline)
                    .lineLimit(1)
                Text(YapWidgetFormat.grouped(snapshot.totalCount))
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(YapWidgetFormat.count(snapshot.totalCount, "note"))
                Spacer(minLength: 4)
                YapVisualNotesSnapButton(style: .capsule)
            }
            VStack(alignment: .leading, spacing: 6) {
                YapVisualNotePhoto(row: row, maxPixelSize: 300)
                    .frame(maxWidth: .infinity, minHeight: 64, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: YapWidgetTheme.coverCornerRadius, style: .continuous))
                HStack(spacing: 5) {
                    Label(row.kind.displayLabel, systemImage: row.kind.symbolName)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .widgetAccentable()
                    Text(ago(row))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    if row.isSynced {
                        syncedMark
                    }
                }
                recognizedText(row, font: .footnote, lines: 3)
            }
            if !earlier.isEmpty {
                HStack(spacing: 10) {
                    ForEach(earlier.prefix(2)) { earlierRow in
                        Link(destination: YapWidgetLink.visualNote(id: earlierRow.id)) {
                            tile(earlierRow)
                        }
                    }
                    if earlier.count == 1 {
                        // Room for one more: the place of the second photo takes the next one.
                        YapVisualNotesSnapButton(style: .tile)
                    }
                }
                .frame(height: 98)
            }
        }
    }

    /// One of the two earlier photos: the photo, its kind and one line of what it says.
    private func tile(_ row: YapWidgetVisualRow) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            YapVisualNotePhoto(row: row, maxPixelSize: 200)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text("\(row.kind.displayLabel) · \(ago(row))")
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
            if let text = row.ocrPreview {
                Text(text)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .privacySensitive()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Pieces

    /// What was read in the photo, or a line saying why there is nothing to show.
    @ViewBuilder
    private func recognizedText(_ row: YapWidgetVisualRow, font: Font, lines: Int) -> some View {
        if let text = row.ocrPreview {
            Text(text)
                .font(font)
                .foregroundStyle(.primary)
                .lineLimit(lines)
                .privacySensitive()
        } else {
            Text(noTextLine)
                .font(font)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    /// The photo is on the paired computer as well.
    private var syncedMark: some View {
        Image(systemName: "checkmark.circle")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityLabel("Synced")
    }

    private var noTextLine: String {
        entry.showRecognizedText ? "No text found in this note" : "Open Yap to read this note"
    }

    private func ago(_ row: YapWidgetVisualRow) -> String {
        YapWidgetFormat.ago(row.capturedAt, now: entry.date)
    }
}

/// One photo, read as a small thumbnail and hidden where the system hides private content.
private struct YapVisualNotePhoto: View {
    let row: YapWidgetVisualRow
    var maxPixelSize = YapWidgetImageLoader.grid

    @Environment(\.redactionReasons) private var redactionReasons

    var body: some View {
        YapWidgetArtworkView(
            // Where what is drawn is being hidden anyway, the file is not opened at all.
            fileURL: redactionReasons.isEmpty ? row.imageURL : nil,
            palette: YapLocalVibesBuilder.palette(for: nil, seed: row.id.uuidString),
            maxPixelSize: maxPixelSize,
            glyph: row.kind.symbolName
        )
        .privacySensitive()
    }
}

/// "Snap Note": opens Yap's camera. It carries nothing private, so it is there with
/// Privacy Lock on as well.
private struct YapVisualNotesSnapButton: View {
    enum Style {
        /// A round frosted button on a photo.
        case frosted
        /// A round button on the widget's own background.
        case icon
        /// A capsule with the title.
        case capsule
        /// As large as one photo tile.
        case tile
    }

    let style: Style

    static let symbol = "camera.viewfinder"
    static let title = "Snap Note"

    var body: some View {
        Button(intent: YapCaptureVisualNoteIntent()) {
            label
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Self.title)
    }

    @ViewBuilder
    private var label: some View {
        switch style {
        case .frosted:
            Image(systemName: Self.symbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(.ultraThinMaterial, in: Circle())
        case .icon:
            Image(systemName: Self.symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 26, height: 26)
                .background(.quaternary, in: Circle())
                .widgetAccentable()
        case .capsule:
            YapWidgetPill(title: Self.title, systemImage: Self.symbol)
        case .tile:
            VStack(spacing: 4) {
                Image(systemName: Self.symbol)
                    .font(.title3.weight(.semibold))
                    .widgetAccentable()
                Text(Self.title)
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(YapWidgetTileBackground())
        }
    }
}
