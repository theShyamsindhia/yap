import AppIntents
import SwiftUI
import WidgetKit
import YapCore

// Yap Launchpad: the widget that starts things. Dictate, Ambient Listening, a meeting
// recording, a photo of a whiteboard, each one press away, and what is running right now.
//
// It shows nothing that was said and counts nothing, so Privacy Lock never replaces it
// with a lock: the one thing the lock takes from it is the paired computer's name, and
// `YapWidgetSnapshotBuilder` has already taken that before the snapshot gets here.
//
// The words in this file are exported with a build, and a build is turned down when one
// of them names a product or a feature of the platform, so they say "computer" and never
// say where a widget can be put.

// MARK: - Configuration

/// "Primary Action": what the widget leads with, and what a tap on its small families does.
enum YapLaunchpadActionOption: String, AppEnum {
    case dictate
    case ambient
    case meeting
    case snap
    case catchUp
    case markMoment

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Action"
    static let caseDisplayRepresentations: [YapLaunchpadActionOption: DisplayRepresentation] = [
        .dictate: DisplayRepresentation(title: "Dictate", image: .init(systemName: "mic.fill")),
        .ambient: DisplayRepresentation(title: "Ambient Listening", image: .init(systemName: "waveform")),
        .meeting: DisplayRepresentation(title: "Meeting Notes", image: .init(systemName: "record.circle")),
        .snap: DisplayRepresentation(title: "Snap Note", image: .init(systemName: "camera.viewfinder")),
        .catchUp: DisplayRepresentation(title: "Quick Catch-Up", image: .init(systemName: "sparkles")),
        .markMoment: DisplayRepresentation(title: "Mark Moment", image: .init(systemName: "bookmark")),
    ]
}

struct YapLaunchpadConfigIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Configure Launchpad"
    static let description = IntentDescription("Choose the default capture action and status details.")

    @Parameter(title: "Primary Action", default: .dictate)
    var primaryAction: YapLaunchpadActionOption

    @Parameter(title: "Show Live Status", default: true)
    var showLiveStatus: Bool

    @Parameter(title: "Show Paired Computer", default: true)
    var showComputerStatus: Bool

    init() {}
}

// MARK: - Timeline

struct YapLaunchpadEntry: TimelineEntry {
    let date: Date
    let snapshot: YapLaunchpadWidgetSnapshot
    let primaryAction: YapLaunchpadActionOption
    let showLiveStatus: Bool
    let showComputerStatus: Bool
}

struct YapLaunchpadProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> YapLaunchpadEntry {
        YapLaunchpadEntry(
            date: Date(),
            snapshot: YapLaunchpadWidgetSnapshot(),
            primaryAction: .dictate,
            showLiveStatus: true,
            showComputerStatus: true
        )
    }

    func snapshot(for configuration: YapLaunchpadConfigIntent, in context: Context) async -> YapLaunchpadEntry {
        // The gallery shows the widget at rest, whatever happens to be running.
        entry(for: configuration, at: Date(), isSample: context.isPreview)
    }

    func timeline(for configuration: YapLaunchpadConfigIntent, in context: Context) async -> Timeline<YapLaunchpadEntry> {
        let now = Date()
        let first = entry(for: configuration, at: now)
        let plan = first.snapshot.refreshPlan(now: now)
        let entries = plan.entryDates.map { $0 == now ? first : entry(for: configuration, at: $0) }
        // Nothing changes by itself while idle: Yap says when a session starts or stops.
        // A warm keyboard voice bridge cools at a time that is known now.
        let policy: TimelineReloadPolicy = plan.reloadAfter.map { .after($0) } ?? .never
        return Timeline(entries: entries, policy: policy)
    }

    private func entry(
        for configuration: YapLaunchpadConfigIntent,
        at date: Date,
        isSample: Bool = false
    ) -> YapLaunchpadEntry {
        YapLaunchpadEntry(
            date: date,
            snapshot: isSample
                ? YapLaunchpadWidgetSnapshot()
                : YapWidgetSnapshotBuilder.launchpad(store: YapSharedStore.shared, now: date),
            primaryAction: configuration.primaryAction,
            showLiveStatus: configuration.showLiveStatus,
            showComputerStatus: configuration.showComputerStatus
        )
    }
}

// MARK: - Widget

struct YapLaunchpadWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: YapWidgetKind.launchpad,
            intent: YapLaunchpadConfigIntent.self,
            provider: YapLaunchpadProvider()
        ) { entry in
            YapLaunchpadWidgetView(entry: entry)
        }
        .configurationDisplayName("Yap Launchpad")
        .description("Start dictation, Ambient Listening, meeting notes, or visual capture with live status.")
        .supportedFamilies([.accessoryInline, .accessoryCircular, .accessoryRectangular, .systemSmall, .systemMedium])
    }
}

// MARK: - What A Tile Is

/// One thing the widget can do. The four that capture, the two that need a conversation
/// to be running, and Stop, which only the wide widget shows.
private enum YapLaunchpadTile: Hashable {
    case dictate
    case ambient
    case meeting
    case snap
    case catchUp
    case mark
    case stop

    /// The four a tile is always found for.
    static let core: [YapLaunchpadTile] = [.dictate, .ambient, .meeting, .snap]

    var title: String {
        switch self {
        case .dictate: return "Dictate"
        case .ambient: return "Ambient"
        case .meeting: return "Meeting"
        case .snap: return "Snap"
        case .catchUp: return "Catch-Up"
        case .mark: return "Mark"
        case .stop: return "Stop"
        }
    }

    /// The longer name, where there is a line to itself for it.
    var longTitle: String {
        switch self {
        case .dictate: return "Quick Dictate"
        case .ambient: return "Ambient Listening"
        case .meeting: return "Meeting Notes"
        case .snap: return "Snap Whiteboard"
        case .catchUp: return "Quick Catch-Up"
        case .mark: return "Mark Moment"
        case .stop: return "Stop"
        }
    }

    var symbolName: String {
        switch self {
        case .dictate: return "mic.fill"
        case .ambient: return "waveform"
        case .meeting: return "record.circle"
        case .snap: return "camera.viewfinder"
        case .catchUp: return "sparkles"
        case .mark: return "bookmark"
        case .stop: return "stop.fill"
        }
    }
}

/// How much a tile stands out.
private enum YapLaunchpadEmphasis {
    case plain
    /// The action the widget was set to lead with: an orange ring and glyph.
    case primary
    /// Ambient Listening is on. It listens all day and is not a recording somebody
    /// started, so it is marked as a selection, in orange.
    case selected
    /// A dictation or a meeting is being recorded: red, and nothing else is.
    case recording
}

private extension YapLaunchpadActionOption {
    var tile: YapLaunchpadTile {
        switch self {
        case .dictate: return .dictate
        case .ambient: return .ambient
        case .meeting: return .meeting
        case .snap: return .snap
        case .catchUp: return .catchUp
        case .markMoment: return .mark
        }
    }

    /// Where a tap that lands on no button takes Yap.
    var url: URL {
        switch self {
        case .dictate: return YapWidgetLink.quickDictate
        case .ambient: return YapWidgetLink.ambient
        case .meeting: return YapWidgetLink.liveSession
        case .snap: return YapWidgetLink.camera
        case .catchUp: return YapWidgetLink.catchUp
        case .markMoment: return YapWidgetLink.markMoment
        }
    }
}

/// What an entry comes to once "Show Live Status" has had its say. With that switched off
/// the widget is a row of buttons and shows nothing of what is running.
private struct YapLaunchpadState {
    let entry: YapLaunchpadEntry

    var snapshot: YapLaunchpadWidgetSnapshot { entry.snapshot }
    var primary: YapLaunchpadTile { entry.primaryAction.tile }

    /// What is being captured, in the builder's order: a dictation before a meeting before
    /// Ambient Listening. The keyboard voice bridge only stands by and is not one of them.
    var liveMode: YapLiveSessionMode? {
        guard entry.showLiveStatus, snapshot.isCapturing else { return nil }
        if snapshot.isDictating { return .dictating }
        if snapshot.isMeetingOn { return .meeting }
        return .ambient
    }

    var isLive: Bool { liveMode != nil }

    /// A conversation is being captured and a moment in it can be marked.
    var canMark: Bool { isLive && snapshot.canMarkMoment }

    var showsBridge: Bool { entry.showLiveStatus && !isLive && snapshot.isBridgeWarm }
    var showsComputer: Bool { entry.showComputerStatus && snapshot.computerLabel != nil }

    /// The tile that starts and stops what `liveMode` is.
    var liveTile: YapLaunchpadTile? {
        switch liveMode {
        case .dictating: return .dictate
        case .meeting: return .meeting
        case .ambient: return .ambient
        default: return nil
        }
    }

    var liveSymbolName: String {
        switch liveMode {
        case .meeting: return "record.circle.fill"
        case .ambient: return "waveform"
        default: return "mic.fill"
        }
    }

    /// "Recording Meeting", "Listening", "Dictating": the one-line family.
    var liveInlineTitle: String {
        switch liveMode {
        case .meeting: return "Recording Meeting"
        case .ambient: return "Listening"
        default: return "Dictating"
        }
    }

    /// "Meeting Recording", "Ambient Listening", "Dictating".
    var liveTitle: String {
        switch liveMode {
        case .meeting: return "Meeting Recording"
        case .ambient: return "Ambient Listening"
        default: return "Dictating"
        }
    }

    /// Under the wide widget's large button.
    var liveCaption: String {
        switch liveMode {
        case .meeting: return "Recording"
        case .ambient: return "Listening"
        default: return "Dictating"
        }
    }

    func isOn(_ tile: YapLaunchpadTile) -> Bool {
        guard entry.showLiveStatus else { return false }
        switch tile {
        case .dictate: return snapshot.isDictating
        case .ambient: return snapshot.isAmbientOn
        case .meeting: return snapshot.isMeetingOn
        default: return false
        }
    }

    func emphasis(of tile: YapLaunchpadTile) -> YapLaunchpadEmphasis {
        if isOn(tile) { return tile == .ambient ? .selected : .recording }
        return tile == primary ? .primary : .plain
    }

    /// The compact pad: the primary action first, then three of the four that capture.
    var smallTiles: [YapLaunchpadTile] {
        [primary] + YapLaunchpadTile.core.filter { $0 != primary }.prefix(3)
    }

    /// The wide widget's large button: the primary action, or Stop for what is running.
    var heroTile: YapLaunchpadTile {
        isLive ? .stop : primary
    }

    /// The four tiles beside the large button. Whatever the large button already does is
    /// left out, so while it is Stop the primary action is still here to be pressed.
    var sideTiles: [YapLaunchpadTile] {
        let taken = isLive ? liveTile : primary
        let core = YapLaunchpadTile.core.filter { $0 != taken }
        let last: YapLaunchpadTile
        if canMark {
            last = .mark
        } else if core.count > 3 {
            last = core[3]
        } else {
            last = .catchUp
        }
        return Array(core.prefix(3)) + [last]
    }

    /// Where a tap on the small families goes: the session that is running, or what the
    /// primary action opens.
    var accessoryURL: URL {
        isLive ? YapWidgetLink.liveSession : entry.primaryAction.url
    }

    /// Where a tap that lands on no tile goes. The compact pad cannot hold a link of its
    /// own, so a Catch-Up tile there is opened by this one and keeps it while a session runs.
    func containerURL(isCompact: Bool) -> URL {
        if isCompact, primary == .catchUp { return YapWidgetLink.catchUp }
        return accessoryURL
    }
}

// MARK: - Views

struct YapLaunchpadWidgetView: View {
    let entry: YapLaunchpadEntry

    @Environment(\.widgetFamily) private var family

    private var state: YapLaunchpadState { YapLaunchpadState(entry: entry) }

    var body: some View {
        content
            .yapWidgetCardBackground()
    }

    @ViewBuilder
    private var content: some View {
        let state = state
        switch family {
        case .accessoryInline:
            YapLaunchpadInlineView(state: state)
                .widgetURL(state.accessoryURL)
        case .accessoryCircular:
            YapLaunchpadCircularView(state: state)
                .widgetURL(state.accessoryURL)
        case .accessoryRectangular:
            YapLaunchpadRectangularView(state: state)
                .widgetURL(state.accessoryURL)
        case .systemMedium:
            YapLaunchpadMediumView(state: state)
                .widgetURL(state.containerURL(isCompact: false))
        default:
            YapLaunchpadSmallView(state: state)
                .widgetURL(state.containerURL(isCompact: true))
        }
    }
}

/// `[mic.fill] Yap · Dictate`, or what is running. Never a word that was said.
private struct YapLaunchpadInlineView: View {
    let state: YapLaunchpadState

    var body: some View {
        if state.isLive {
            Label(state.liveInlineTitle, systemImage: state.liveSymbolName)
        } else {
            Label("Yap · \(state.primary.title)", systemImage: state.primary.symbolName)
        }
    }
}

private struct YapLaunchpadCircularView: View {
    let state: YapLaunchpadState

    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            Image(systemName: state.isLive ? state.liveSymbolName : state.primary.symbolName)
                .font(.title3.weight(.semibold))
                .widgetAccentable()
            if state.isLive {
                // A ring, so that a capture cannot be missed where there is no color.
                Circle()
                    .strokeBorder(.primary, lineWidth: 2)
                    .widgetAccentable()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.isLive ? state.liveTitle : state.primary.longTitle)
    }
}

private struct YapLaunchpadRectangularView: View {
    let state: YapLaunchpadState

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Image(systemName: state.isLive ? state.liveSymbolName : state.primary.symbolName)
                    .font(.headline)
                    .widgetAccentable()
                Text("Yap")
                    .font(.headline)
                if state.isLive {
                    YapWidgetLiveDot()
                }
            }
            Text(state.isLive ? state.liveTitle : state.primary.longTitle)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Text(state.isLive ? "Live in Yap" : "Tap to start")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The compact pad: a line that says "Yap" and what is running, over four tiles.
private struct YapLaunchpadSmallView: View {
    let state: YapLaunchpadState

    var body: some View {
        let tiles = state.smallTiles
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                Text("Yap")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                YapLaunchpadStatusMark(state: state)
            }
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    YapLaunchpadTileButton(tile: tiles[0], state: state, allowsLinks: false)
                    YapLaunchpadTileButton(tile: tiles[1], state: state, allowsLinks: false)
                }
                HStack(spacing: 6) {
                    YapLaunchpadTileButton(tile: tiles[2], state: state, allowsLinks: false)
                    YapLaunchpadTileButton(tile: tiles[3], state: state, allowsLinks: false)
                }
            }
        }
    }
}

/// The wide widget: one large button for the primary action, or for stopping what is
/// running, four tiles beside it, and a line for where voice is processed.
private struct YapLaunchpadMediumView: View {
    let state: YapLaunchpadState

    var body: some View {
        let tiles = state.sideTiles
        VStack(spacing: 6) {
            GeometryReader { proxy in
                HStack(spacing: 6) {
                    YapLaunchpadTileButton(tile: state.heroTile, state: state, isHero: true)
                        .frame(width: max(0, (proxy.size.width - 6) * 0.42))
                    VStack(spacing: 6) {
                        HStack(spacing: 6) {
                            YapLaunchpadTileButton(tile: tiles[0], state: state)
                            YapLaunchpadTileButton(tile: tiles[1], state: state)
                        }
                        HStack(spacing: 6) {
                            YapLaunchpadTileButton(tile: tiles[2], state: state)
                            YapLaunchpadTileButton(tile: tiles[3], state: state)
                        }
                    }
                }
            }
            if state.entry.showComputerStatus {
                YapLaunchpadComputeLine(state: state)
            }
        }
    }
}

/// The right end of the compact pad's top line: "Live" with its dot while the microphone
/// is on, otherwise small marks for a warm keyboard voice bridge and a paired computer.
private struct YapLaunchpadStatusMark: View {
    let state: YapLaunchpadState

    var body: some View {
        if state.isLive {
            HStack(spacing: 4) {
                YapWidgetLiveDot()
                Text("Live")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.primary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(state.liveTitle)
        } else {
            HStack(spacing: 4) {
                if state.showsBridge {
                    Image(systemName: "keyboard")
                        .accessibilityLabel("Keyboard ready")
                }
                if state.showsComputer {
                    Image(systemName: state.snapshot.computerSymbolName ?? YapWidgetPrivacy.computerSymbolName)
                        .accessibilityLabel(state.snapshot.computeLine)
                }
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
    }
}

/// "Studio · Auto", "Paired computer · Auto", "On-Device": under a hairline.
private struct YapLaunchpadComputeLine: View {
    let state: YapLaunchpadState

    var body: some View {
        VStack(spacing: 4) {
            Rectangle()
                .fill(.quaternary)
                .frame(height: 0.5)
                .accessibilityHidden(true)
            HStack(spacing: 4) {
                Image(systemName: state.snapshot.computerLabel == nil
                    ? "cpu"
                    : (state.snapshot.computerSymbolName ?? YapWidgetPrivacy.computerSymbolName))
                Text(state.snapshot.computeLine)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if state.showsBridge {
                    Image(systemName: "keyboard")
                    Text("Keyboard ready")
                        .lineLimit(1)
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }
}

/// A tile, wired to what it does. Starting and stopping run in Yap without opening it;
/// Snap opens Yap's camera; Catch-Up is a link, where a widget may hold one.
private struct YapLaunchpadTileButton: View {
    let tile: YapLaunchpadTile
    let state: YapLaunchpadState
    var isHero = false
    /// The compact pad holds buttons and no links: a tile that would be one is left to
    /// the widget's own link.
    var allowsLinks = true

    var body: some View {
        switch tile {
        case .dictate:
            Button(intent: YapQuickDictateIntent()) { label }
                .buttonStyle(.plain)
                .accessibilityLabel(state.isOn(.dictate) ? "Finish dictation" : "Dictate")
        case .ambient:
            Button(intent: YapToggleAmbientIntent(action: .toggle)) { label }
                .buttonStyle(.plain)
                .accessibilityLabel(state.isOn(.ambient) ? "Stop Ambient Listening" : "Start Ambient Listening")
        case .meeting:
            Button(intent: YapToggleMeetingIntent(action: .toggle)) { label }
                .buttonStyle(.plain)
                .accessibilityLabel(state.isOn(.meeting) ? "Stop meeting recording" : "Start meeting recording")
        case .snap:
            Button(intent: YapCaptureVisualNoteIntent()) { label }
                .buttonStyle(.plain)
                .accessibilityLabel("Snap a visual note")
        case .mark:
            if state.snapshot.canMarkMoment {
                Button(intent: YapMarkMomentIntent()) { label }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Mark this moment")
            } else {
                // Nothing is running to mark a moment in: Yap is opened instead.
                link(to: YapWidgetLink.markMoment)
            }
        case .stop:
            if state.liveMode == .dictating {
                // A dictation is finished by the button that started it.
                Button(intent: YapQuickDictateIntent()) { label }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Finish dictation")
            } else {
                Button(intent: YapStopSessionIntent()) { label }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop \(state.liveTitle)")
            }
        case .catchUp:
            link(to: YapWidgetLink.catchUp)
        }
    }

    @ViewBuilder
    private func link(to url: URL) -> some View {
        if allowsLinks {
            Link(destination: url) { label }
        } else {
            label
        }
    }

    private var label: YapLaunchpadTileLabel {
        if tile == .stop {
            let isDictation = state.liveMode == .dictating
            return YapLaunchpadTileLabel(
                symbolName: tile.symbolName,
                title: isDictation ? "Done" : tile.title,
                caption: state.liveCaption,
                emphasis: state.liveMode == .ambient ? .selected : .recording,
                isHero: isHero
            )
        }
        return YapLaunchpadTileLabel(
            symbolName: tile.symbolName,
            title: tile.title,
            caption: isHero ? "Ready" : nil,
            emphasis: state.emphasis(of: tile),
            isHero: isHero
        )
    }
}

/// What a tile looks like: a glyph over a word on a rounded square.
private struct YapLaunchpadTileLabel: View {
    let symbolName: String
    let title: String
    var caption: String?
    var emphasis: YapLaunchpadEmphasis = .plain
    var isHero = false

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        VStack(spacing: isHero ? 4 : 2) {
            Image(systemName: symbolName)
                .font(isHero ? .system(size: 24, weight: .semibold) : .system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .widgetAccentable(emphasis != .plain)
            Text(title)
                .font(isHero ? .subheadline.weight(.semibold) : .caption2.weight(.semibold))
                .foregroundStyle(isActive ? tint : AnyShapeStyle(.primary))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .widgetAccentable(isActive)
            if let caption {
                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .padding(.horizontal, 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { background }
        .overlay { ring }
        .contentShape(RoundedRectangle(cornerRadius: YapWidgetTheme.tileCornerRadius, style: .continuous))
    }

    /// Ambient Listening is on, or a recording is running.
    private var isActive: Bool {
        emphasis == .selected || emphasis == .recording
    }

    /// Orange and red are for the full-color appearance only. Elsewhere there is one
    /// color to draw in, and the tile is marked as taking the tint instead.
    private var tint: AnyShapeStyle {
        guard renderingMode == .fullColor else { return AnyShapeStyle(.primary) }
        switch emphasis {
        case .plain: return AnyShapeStyle(.primary)
        case .primary, .selected: return AnyShapeStyle(YapWidgetTheme.accent)
        case .recording: return AnyShapeStyle(YapWidgetTheme.recording)
        }
    }

    @ViewBuilder
    private var background: some View {
        if emphasis == .selected, renderingMode == .fullColor {
            RoundedRectangle(cornerRadius: YapWidgetTheme.tileCornerRadius, style: .continuous)
                .fill(YapWidgetTheme.accent.opacity(YapWidgetTheme.selectionFillOpacity))
        } else {
            YapWidgetTileBackground(isRecording: emphasis == .recording)
        }
    }

    /// The primary action's ring. A tile that is on is filled and needs none.
    @ViewBuilder
    private var ring: some View {
        if emphasis == .primary {
            RoundedRectangle(cornerRadius: YapWidgetTheme.tileCornerRadius, style: .continuous)
                .strokeBorder(
                    renderingMode == .fullColor
                        ? AnyShapeStyle(YapWidgetTheme.accent.opacity(0.55))
                        : AnyShapeStyle(.secondary),
                    lineWidth: 1
                )
                .widgetAccentable()
                .accessibilityHidden(true)
        }
    }
}
