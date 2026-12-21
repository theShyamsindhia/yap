import AppIntents
import SwiftUI
import WidgetKit
import YapCore

// Compute & Sync: which computers are paired, where voice is processed, how long ago Yap
// synced, and whether the keyboard voice bridge is warm. One button switches the route
// between automatic and this device only without opening Yap.
//
// What it shows is decided in YapCore (`YapWidgetSnapshotBuilder.compute`), where it is
// unit tested; this file only lays the snapshot out. With Privacy Lock on, the snapshot
// already says "Paired computer" and "Protected" in place of a computer's name and its
// models, so nothing here knows either. The route button stays: it gives nothing away.
//
// The words here are exported with a build, and a build is turned down when one of them
// names a product or a feature of the platform, so they say "computer" and "this device".

// MARK: - What It Is Set To Show

/// "Focus" when the widget is edited.
enum YapComputeWidgetFocusOption: String, AppEnum {
    case overview
    case keyboardBridge
    case models

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Focus"
    static let caseDisplayRepresentations: [YapComputeWidgetFocusOption: DisplayRepresentation] = [
        .overview: "Paired Computer & Route",
        .keyboardBridge: "Keyboard Voice Bridge",
        .models: "Active Speech Models",
    ]
}

struct YapComputeConfigIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Configure Compute & Sync"
    static let description = IntentDescription("Choose which connection and engine details appear.")

    @Parameter(title: "Focus", default: .overview)
    var focus: YapComputeWidgetFocusOption

    @Parameter(title: "Show Model Names", default: true)
    var showModels: Bool

    init() {}
}

// MARK: - Timeline

struct YapComputeStatusEntry: TimelineEntry {
    let date: Date
    let snapshot: YapComputeWidgetSnapshot
    let focus: YapComputeWidgetFocusOption
    let showModels: Bool
}

struct YapComputeStatusProvider: AppIntentTimelineProvider {
    /// Drawn before anything is read, and redacted by the system: it names nothing.
    func placeholder(in context: Context) -> YapComputeStatusEntry {
        YapComputeStatusEntry(
            date: Date(),
            snapshot: YapComputeWidgetSnapshot(activeModelSummary: YapWidgetPrivacy.localEngine),
            focus: .overview,
            showModels: true
        )
    }

    func snapshot(for configuration: YapComputeConfigIntent, in context: Context) async -> YapComputeStatusEntry {
        entry(for: configuration, at: Date())
    }

    func timeline(for configuration: YapComputeConfigIntent, in context: Context) async -> Timeline<YapComputeStatusEntry> {
        let now = Date()
        let first = entry(for: configuration, at: now)
        // A warm voice bridge cools at a known time, so the plan has a second entry for
        // that moment. Each entry is built for its own time: the second one is not warm.
        let plan = first.snapshot.refreshPlan(now: now)
        let entries = plan.entryDates.map { $0 == now ? first : entry(for: configuration, at: $0) }
        return Timeline(entries: entries, policy: plan.reloadAfter.map { TimelineReloadPolicy.after($0) } ?? .never)
    }

    private func entry(for configuration: YapComputeConfigIntent, at date: Date) -> YapComputeStatusEntry {
        YapComputeStatusEntry(
            date: date,
            snapshot: YapWidgetSnapshotBuilder.compute(store: .shared, now: date),
            focus: configuration.focus,
            showModels: configuration.showModels
        )
    }
}

// MARK: - Widget

struct YapComputeStatusWidget: Widget {
    static let kind = YapWidgetKind.compute

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: Self.kind,
            intent: YapComputeConfigIntent.self,
            provider: YapComputeStatusProvider()
        ) { entry in
            YapComputeStatusWidgetView(entry: entry)
        }
        .configurationDisplayName("Compute & Sync")
        .description("Monitor paired computers, voice processing route, sync status, and keyboard bridge readiness.")
        .supportedFamilies([.accessoryInline, .accessoryCircular, .accessoryRectangular, .systemSmall, .systemMedium])
    }
}

// MARK: - What It Says

/// The words and symbols of one entry, worked out once for every family. Every name in
/// them comes from the snapshot, which Privacy Lock has already been applied to.
private struct YapComputeStatusWords {
    let entry: YapComputeStatusEntry

    static let computerSymbol = "desktopcomputer"
    static let deviceSymbol = "cpu"
    static let bridgeSymbol = "keyboard"
    static let thisDevice = "This Device"
    /// In place of a computer's name on the one-line family, with Privacy Lock on.
    static let pairedWord = "Paired"

    var snapshot: YapComputeWidgetSnapshot { entry.snapshot }

    var isBridgeFocus: Bool { entry.focus == .keyboardBridge }

    /// The models lead, where the widget is set to that and may name them.
    var leadsWithModels: Bool { entry.focus == .models && entry.showModels }

    /// Where voice goes: a computer, or the chip in this device.
    var routeSymbol: String {
        snapshot.usesComputer ? (snapshot.routeComputerSymbolName ?? Self.computerSymbol) : Self.deviceSymbol
    }

    var focusSymbol: String {
        isBridgeFocus ? Self.bridgeSymbol : routeSymbol
    }

    var bridgeWord: String {
        snapshot.isBridgeWarm ? "Warm" : "Idle"
    }

    var bridgeLine: String {
        "Keyboard Bridge: \(bridgeWord)"
    }

    /// Something happened lately: Yap synced within a quarter of an hour, or the voice
    /// bridge is warm. With the bridge in focus, only the bridge counts.
    var isLive: Bool {
        if isBridgeFocus { return snapshot.isBridgeWarm }
        return snapshot.isBridgeWarm || snapshot.isRecentlySynced(now: entry.date)
    }

    /// "Synced 4m ago". `nil` when nothing is paired or nothing has synced yet.
    var syncLine: String? {
        snapshot.lastSyncedAt.map { "Synced \(YapWidgetFormat.ago($0, now: entry.date))" }
    }

    /// The computer voice goes to, or "This Device".
    var routeName: String {
        guard snapshot.usesComputer else { return Self.thisDevice }
        if case .specificMac = snapshot.computeMode { return snapshot.routeTitle }
        return snapshot.primaryComputerName ?? YapWidgetPrivacy.computerLabel
    }

    /// One line: "Studio · Auto", "Paired · Auto" with Privacy Lock on, "On-Device ·
    /// Parakeet ANE" with nothing paired.
    var inlineTitle: String {
        if isBridgeFocus { return "Bridge \(bridgeWord)" }
        if leadsWithModels { return snapshot.activeModelSummary }
        guard snapshot.isPaired else {
            return entry.showModels
                ? "\(YapComputeWidgetSnapshot.onDeviceLabel) · \(snapshot.activeModelSummary)"
                : YapComputeWidgetSnapshot.onDeviceLabel
        }
        // One computer was picked by hand: the route is that computer, and says so alone.
        // With Privacy Lock on the snapshot has "Paired computer" there in place of its name.
        if case .specificMac = snapshot.computeMode { return snapshot.routeLabel }
        let name = snapshot.isPrivacyLocked
            ? Self.pairedWord
            : (snapshot.primaryComputerName ?? YapWidgetPrivacy.computerLabel)
        return "\(name) · \(snapshot.routeLabel)"
    }

    /// "Compute · Auto", "Compute · On-Device".
    var routeHeadline: String {
        "Compute · \(snapshot.routeLabel)"
    }

    /// "Studio · Synced 4m ago", "Not Paired".
    var computerLine: String {
        guard let name = snapshot.primaryComputerName else { return "Not Paired" }
        return syncLine.map { "\(name) · \($0)" } ?? name
    }

    /// The last line of the wide monochrome family: the models, or the bridge.
    var detailLine: String {
        if isBridgeFocus || !entry.showModels { return bridgeLine }
        return snapshot.activeModelSummary
    }

    /// What the route button says it will read as: the title, in full.
    var accessibilityRoute: String {
        "Voice processing: \(snapshot.routeTitle)"
    }
}

// MARK: - Views

struct YapComputeStatusWidgetView: View {
    let entry: YapComputeStatusEntry

    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var snapshot: YapComputeWidgetSnapshot { entry.snapshot }
    private var words: YapComputeStatusWords { YapComputeStatusWords(entry: entry) }

    var body: some View {
        content
            .yapWidgetCardBackground()
            .widgetURL(entry.focus == .keyboardBridge ? YapWidgetLink.keyboard : YapWidgetLink.compute)
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        case .accessoryInline:
            Label(words.inlineTitle, systemImage: words.focusSymbol)
        case .accessoryCircular:
            circular
        case .accessoryRectangular:
            rectangular
        case .systemSmall:
            small
        default:
            medium
        }
    }

    // MARK: Small Monochrome Families

    /// The route's symbol, with a ring around it while something is live.
    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            if words.isLive {
                Circle()
                    .strokeBorder(.primary, lineWidth: 2)
                    .widgetAccentable()
            }
            Image(systemName: words.focusSymbol)
                .font(.title3.weight(.semibold))
                .widgetAccentable()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(words.inlineTitle)
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(words.routeHeadline, systemImage: words.focusSymbol)
                .font(.headline)
                .lineLimit(1)
                .widgetAccentable()
            Text(words.computerLine)
                .font(.caption2)
                .monospacedDigit()
                .lineLimit(1)
            Text(words.detailLine)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Small

    private var small: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                YapComputeStatusDot(isLive: words.isLive)
                Text(words.isBridgeFocus ? "Bridge" : "Compute")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 2)
                if snapshot.isPrivacyLocked {
                    lockMark
                }
            }
            Spacer(minLength: 4)
            Image(systemName: words.focusSymbol)
                .font(.title2.weight(.semibold))
                .foregroundStyle(.secondary)
                .widgetAccentable()
            Spacer(minLength: 4)
            smallHeadline
            Spacer(minLength: 6)
            if snapshot.canToggleComputeRoute {
                YapComputeRouteButton(snapshot: snapshot, style: .capsule)
            } else {
                // The small size takes one tap for the whole widget, which opens Compute.
                YapWidgetPill(title: "Pair Computer", systemImage: "plus")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The name in bold with one line under it, for what the widget is set to lead with.
    @ViewBuilder
    private var smallHeadline: some View {
        if words.isBridgeFocus {
            Text(words.bridgeWord)
                .font(.headline)
                .lineLimit(1)
            if let until = snapshot.bridgeWarmUntil, snapshot.isBridgeWarm {
                bridgeCountdown(until)
            } else {
                caption("Keyboard voice bridge")
            }
        } else if words.leadsWithModels {
            Text(snapshot.activeModelSummary)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .minimumScaleFactor(0.85)
            caption(words.routeName)
        } else {
            Text(words.routeName)
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            caption(entry.showModels ? snapshot.activeModelSummary : (words.syncLine ?? words.bridgeLine))
        }
    }

    // MARK: Medium

    private var medium: some View {
        GeometryReader { proxy in
            HStack(alignment: .top, spacing: 12) {
                computersColumn
                    .frame(width: (proxy.size.width - 12) * 0.52, alignment: .topLeading)
                VStack(spacing: 8) {
                    routeCard
                    bridgeCard
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// The paired computers, the one Yap syncs with first; or, with none, what this device
    /// runs by itself.
    private var computersColumn: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                YapComputeStatusDot(isLive: words.isLive)
                Text(snapshot.isPaired ? "Paired Computers" : "Compute")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if snapshot.isPaired {
                    Text(YapWidgetFormat.grouped(snapshot.pairedCount))
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if snapshot.isPrivacyLocked {
                    lockMark
                }
            }
            if snapshot.isPaired {
                ForEach(snapshot.computers.prefix(YapComputeWidgetSnapshot.computerLimit)) { computer in
                    computerRow(computer)
                }
                Spacer(minLength: 0)
                caption(words.syncLine ?? "Not synced yet")
            } else {
                Spacer(minLength: 0)
                Label("On-Device Processing", systemImage: YapComputeStatusWords.deviceSymbol)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .widgetAccentable()
                caption(deviceLine)
                Spacer(minLength: 0)
                caption("Pair in Yap")
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private func computerRow(_ computer: YapWidgetComputerRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: computer.isPrimary ? "star.fill" : computer.symbolName)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 14)
                .widgetAccentable(computer.isPrimary)
                .accessibilityLabel(computer.isPrimary ? "Primary" : "Paired")
            VStack(alignment: .leading, spacing: 0) {
                Text(computer.name)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                if entry.showModels, !computer.modelSummary.isEmpty {
                    caption(computer.modelSummary)
                } else if !computer.computeEnabled {
                    caption("Sync only")
                }
            }
        }
    }

    /// The route: a button while a computer is paired, a plain card while none is.
    @ViewBuilder
    private var routeCard: some View {
        if snapshot.canToggleComputeRoute {
            YapComputeRouteButton(snapshot: snapshot, style: .card)
        } else {
            YapComputeRouteLabel(snapshot: snapshot, style: .card)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(words.accessibilityRoute)
        }
    }

    /// The keyboard voice bridge: "Warm" with the time it has left, or "Idle".
    private var bridgeCard: some View {
        HStack(spacing: 6) {
            Image(systemName: YapComputeStatusWords.bridgeSymbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .widgetAccentable(snapshot.isBridgeWarm)
            VStack(alignment: .leading, spacing: 0) {
                Text("Voice Bridge")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(words.bridgeWord)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    if let until = snapshot.bridgeWarmUntil, snapshot.isBridgeWarm {
                        bridgeCountdown(until)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(YapWidgetTileBackground())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(words.bridgeLine)
    }

    // MARK: Pieces

    /// The model pack on this device, and its speech model where the widget may name it.
    private var deviceLine: String {
        let tier = snapshot.deviceTierName
        guard entry.showModels, !snapshot.activeModelSummary.isEmpty else {
            return tier.isEmpty ? YapWidgetPrivacy.localEngine : tier
        }
        return tier.isEmpty ? snapshot.activeModelSummary : "\(tier) · \(snapshot.activeModelSummary)"
    }

    /// The time the warm voice bridge has left, counted down by the system.
    private func bridgeCountdown(_ until: Date) -> some View {
        Text(until, style: .relative)
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .multilineTextAlignment(.leading)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    /// Privacy Lock is on: why the names read "Paired computer" and "Protected".
    private var lockMark: some View {
        Image(systemName: "lock.fill")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.tertiary)
            .accessibilityLabel("Privacy Lock is on")
    }
}

/// Green while something is live, quiet otherwise. With one color to draw in, a live dot
/// is filled and a quiet one is an outline.
private struct YapComputeStatusDot: View {
    let isLive: Bool

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        Group {
            if isLive {
                Circle().fill(renderingMode == .fullColor ? AnyShapeStyle(Color.green) : AnyShapeStyle(.primary))
            } else if renderingMode == .fullColor {
                Circle().fill(.tertiary)
            } else {
                Circle().strokeBorder(.secondary, lineWidth: 1)
            }
        }
        .frame(width: 7, height: 7)
        .widgetAccentable(isLive)
        .accessibilityHidden(true)
    }
}

/// What the route is, as the capsule of the small size or the card of the medium one.
/// Automatic carries the accent: it is the choice that reaches for a computer.
private struct YapComputeRouteLabel: View {
    enum Style {
        case capsule
        case card
    }

    let snapshot: YapComputeWidgetSnapshot
    let style: Style

    @Environment(\.widgetRenderingMode) private var renderingMode

    /// A computer is asked first, and not because one was picked by hand.
    private var isAutomatic: Bool {
        snapshot.computeMode == .automatic && snapshot.isPaired
    }

    var body: some View {
        switch style {
        case .capsule:
            HStack(spacing: 5) {
                if isAutomatic {
                    accentDot
                }
                Text(snapshot.routeLabel)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 2)
                if snapshot.canToggleComputeRoute {
                    switchMark
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(.quaternary, in: Capsule())
        case .card:
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Compute Route")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        if isAutomatic {
                            accentDot
                        }
                        Text(snapshot.routeTitle)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
                Spacer(minLength: 0)
                if snapshot.canToggleComputeRoute {
                    switchMark
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(YapWidgetTileBackground())
        }
    }

    private var accentDot: some View {
        Circle()
            .fill(renderingMode == .fullColor ? AnyShapeStyle(YapWidgetTheme.accent) : AnyShapeStyle(.primary))
            .frame(width: 6, height: 6)
            .widgetAccentable()
            .accessibilityHidden(true)
    }

    /// Says the card can be pressed.
    private var switchMark: some View {
        Image(systemName: "arrow.left.arrow.right")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }
}

/// Switches between automatic and this device only, in the widget, without opening Yap.
private struct YapComputeRouteButton: View {
    let snapshot: YapComputeWidgetSnapshot
    let style: YapComputeRouteLabel.Style

    var body: some View {
        Button(intent: YapWidgetCycleComputeModeIntent()) {
            YapComputeRouteLabel(snapshot: snapshot, style: style)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Voice processing: \(snapshot.routeTitle)")
        .accessibilityHint("Switches between automatic and this device only")
    }
}
