import AppKit
import SwiftUI

// MARK: - What an Ambient deck shows

/// One line on a deck's screen: who spoke and what they said.
struct DeckTranscriptLine: Identifiable, Equatable {
    let id: String
    let name: String
    let color: Color
    let text: String
}

/// Everything an Ambient deck draws, worked out by the timeline from what it already holds.
/// While the Ambient Vault withholds a moment, nothing of what was said is in here.
struct AmbientDeckContent: Equatable {
    enum Status: Equatable {
        case off
        case listening
        case capturing
        case muted
        case meeting
        case paused
    }

    var status: Status = .off
    /// When Ambient began listening without a break, for the clock and the platter.
    var listeningSince: Date?
    /// True while the vault withholds what is being said: the deck shows a lock, not words.
    var vaultLocked = false
    /// The last few turns of the conversation being heard, oldest first. Empty when locked.
    var lines: [DeckTranscriptLine] = []
    var voices = 0
    var words = 0
    /// When this Mac's microphone heard speech today.
    var micSpans: [ClosedRange<Date>] = []
    /// When the paired iPhone sent something today: a photo, or a sync.
    var phoneTimes: [Date] = []
    /// The paired iPhone's name, when one is paired.
    var phoneName: String?
    var marksToday = 0
    var attachmentsToday = 0
    var isRecordingMeeting = false
    var meetingShortcut: String?
    var catchUpShortcut: String?
    /// A fixed clock for an off-screen render. Nil in the running app.
    var previewNow: Date?

    var isLive: Bool { status == .listening || status == .capturing }

    var statusLabel: String {
        switch status {
        case .off: return "Off"
        case .listening: return "Listening"
        case .capturing: return "Capturing"
        case .muted: return "Muted"
        case .meeting: return "In meeting"
        case .paused: return "Paused"
        }
    }

    /// `3 voices · 612 words`, or what the deck says instead when there is nothing to count.
    var statsLabel: String {
        if vaultLocked { return "Vault locked" }
        guard words > 0 else { return isLive ? "Nothing said yet" : "Standing by" }
        return "\(voices) \(voices == 1 ? "voice" : "voices") · \(words) \(words == 1 ? "word" : "words")"
    }

    func elapsed(at now: Date) -> Double {
        guard let listeningSince else { return 0 }
        return max(0, now.timeIntervalSince(listeningSince))
    }

    /// How lately the iPhone was heard from, as a level in `0...1`: full for the first few
    /// seconds after it sends something, fading to nothing over five minutes.
    func phoneActivity(at now: Date) -> Float {
        guard let last = phoneTimes.max() else { return 0 }
        let age = now.timeIntervalSince(last)
        guard age >= 0 else { return 1 }
        return Float(max(0, 1 - age / 300))
    }

    static func status(for snapshot: AmbientRecordingController.Snapshot) -> Status {
        guard snapshot.isEnabled else { return .off }
        switch snapshot.phase {
        case .off: return .off
        case .capturingEpisode: return .capturing
        case .idleListening, .finalizing: return .listening
        case .privacyMuted: return .muted
        case .pausedForManualMeeting: return .meeting
        case .pausedClamshell, .sleeping: return .paused
        }
    }
}

/// What a deck's keys do. Every one reaches a real controller.
struct AmbientDeckActions {
    /// Opens the Quick Capture panel.
    var snap: () -> Void = {}
    /// Grabs a region of the screen and attaches it.
    var grabScreen: () -> Void = {}
    /// Opens the file picker.
    var chooseFiles: () -> Void = {}
    /// Attaches dropped files.
    var attach: ([URL]) -> Void = { _ in }
    /// Saves what Ambient just heard.
    var mark: () -> Void = {}
    /// Starts a meeting, or opens the one being recorded.
    var meeting: () -> Void = {}
    /// Opens Quick Catch-Up.
    var catchUp: () -> Void = {}
    /// Mutes or resumes listening.
    var toggleMute: () -> Void = {}
    var earlierDay: (() -> Void)?
    var laterDay: (() -> Void)?
    /// Opens the moment one newer (`-1`) or one older (`+1`) than the one that is open.
    var stepMoment: (Int) -> Void = { _ in }
}

/// Fixed state for an off-screen render of a deck (`AmbientTimelinePreview.deck`).
struct AmbientDeckPreview {
    var now: Date
    var listeningSince: Date?
    /// Microphone levels, oldest first.
    var levels: [Float] = []
    var phoneName: String? = nil
    var phoneTimes: [Date] = []
    /// Draws the deck as it looks with files dragged over it.
    var isDropTargeted = false
    /// The style to draw, whatever is kept in `UserDefaults`.
    var style: HardwareDeckStyle? = nil
}

// MARK: - Session clock

/// How long Ambient has been listening without a break. Starts when listening starts, and
/// stops the moment it is muted, paused or switched off.
final class AmbientDeckSessionClock: ObservableObject {
    @Published private(set) var listeningSince: Date?

    /// When the unbroken stretch of listening began, given what it was and what Ambient is now.
    static func next(
        current: Date?, snapshot: AmbientRecordingController.Snapshot, now: Date
    ) -> Date? {
        guard snapshot.isActivelyListening else { return nil }
        return current ?? now
    }

    func update(_ snapshot: AmbientRecordingController.Snapshot, now: Date = Date()) {
        let next = Self.next(current: listeningSince, snapshot: snapshot, now: now)
        if next != listeningSince { listeningSince = next }
    }

    /// A fixed start for an off-screen render.
    func applyPreview(_ start: Date?) {
        if listeningSince != start { listeningSince = start }
    }
}

// MARK: - Live level feed

/// Samples a live level ten times a second while a deck is on screen, and keeps the last few
/// seconds of it for a waveform. It holds numbers, never audio, and stops the moment the deck
/// is hidden so an idle window costs nothing.
final class DeckLevelFeed: ObservableObject {
    static let interval: TimeInterval = 0.1

    @Published private(set) var history = DeckLevelHistory(capacity: 240)
    @Published private(set) var level: Float = 0
    private var timer: Timer?
    private var provider: (() -> Float)?

    var isRunning: Bool { timer != nil }

    func start(_ provider: @escaping () -> Float) {
        self.provider = provider
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        provider = nil
        if level != 0 { level = 0 }
    }

    private func tick() {
        let next = min(1, max(0, provider?() ?? 0))
        history.push(next)
        if abs(next - level) > 0.004 || (next == 0 && level != 0) { level = next }
    }

    /// Fixed levels for an off-screen render, oldest first.
    func applyPreview(_ levels: [Float]) {
        stop()
        var next = DeckLevelHistory(capacity: 240)
        for value in levels { next.push(value) }
        history = next
        level = levels.last ?? 0
    }

    deinit { timer?.invalidate() }
}

/// Text that follows the clock: redrawn once a second while live, still otherwise.
struct DeckTicking<Content: View>: View {
    /// A fixed time for an off-screen render.
    var previewNow: Date?
    var live = true
    var every: TimeInterval = 1
    @ViewBuilder var content: (Date) -> Content

    var body: some View {
        if let previewNow {
            content(previewNow)
        } else if live {
            TabVisibilityReader { active, onScreen in
                TimelineView(.periodic(from: .now, by: every)) { context in
                    content(context.date)
                }
                // Hidden: the timeline stops asking for frames.
                .id(active && onScreen)
            }
        } else {
            content(Date())
        }
    }
}

// MARK: - Layout

/// How a deck is drawn in the room it has: at a scale, or folded down to a rail.
enum DeckLayout: Equatable {
    case full(scale: CGFloat)
    case rail

    static let railWidth: CGFloat = 54

    /// A deck designed at `design` in a pane of `available`, leaving `reserve` points beside it
    /// for what it sits next to. Below `minimumScale` its lettering stops being legible, so it
    /// folds to a rail instead; it never grows past its design size.
    static func resolve(
        design: CGSize, available: CGSize, reserve: CGFloat = 400, minimumScale: CGFloat = 0.62,
        collapsed: Bool = false
    ) -> DeckLayout {
        guard !collapsed, design.width > 0, design.height > 0 else { return .rail }
        let byHeight = available.height / design.height
        let byWidth = (available.width - reserve) / design.width
        let scale = min(1, byHeight, byWidth)
        return scale >= minimumScale ? .full(scale: scale) : .rail
    }

    var width: CGFloat {
        switch self {
        case .full: return 0
        case .rail: return Self.railWidth
        }
    }
}

extension HardwareDeckStyle {
    /// The size the Ambient deck of this style is designed at.
    var ambientDesignSize: CGSize {
        switch self {
        case .monolith: return CGSize(width: 420, height: 664)
        case .teComposer: return CGSize(width: 384, height: 672)
        case .alabaster: return CGSize(width: 356, height: 664)
        }
    }

    /// The size the live-meeting deck of this style is designed at.
    var meetingDesignSize: CGSize { CGSize(width: 330, height: 644) }

    /// The size the playback inspector of this style is designed at.
    var playbackDesignSize: CGSize { CGSize(width: 412, height: 664) }
}

/// Resizes the window a deck is in so the whole deck fits, when it is too small for it.
enum DeckWindow {
    /// The content size a window needs for a deck designed at `design` beside `reserve` points
    /// of content, under `chrome` points of title bar.
    static func sizeFitting(design: CGSize, reserve: CGFloat = 460, chrome: CGFloat = 44) -> CGSize {
        CGSize(width: design.width + reserve, height: design.height + chrome)
    }

    static func grow(toFit design: CGSize) {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow, let screen = window.screen else { return }
        let wanted = sizeFitting(design: design)
        let visible = screen.visibleFrame
        var frame = window.frame
        let chromeHeight = frame.height - window.contentLayoutRect.height
        let width = min(visible.width, max(frame.width, wanted.width))
        let height = min(visible.height, max(frame.height, wanted.height + max(0, chromeHeight - 44)))
        guard width > frame.width + 1 || height > frame.height + 1 else { return }
        // Grow from the top-left corner, kept on the screen.
        frame.origin.y -= height - frame.height
        frame.size = CGSize(width: width, height: height)
        frame.origin.x = min(max(visible.minX, frame.origin.x), visible.maxX - width)
        frame.origin.y = min(max(visible.minY, frame.origin.y), visible.maxY - height)
        window.setFrame(frame, display: true, animate: true)
    }
}

// MARK: - The deck column beside the timeline

/// The hardware deck beside the Ambient timeline, in the style chosen in Settings. Files dropped
/// anywhere on it are attached. In a window too small for it, it folds down to a rail of keys.
struct AmbientHardwareDeckColumn: View {
    let content: AmbientDeckContent
    let actions: AmbientDeckActions
    let layout: DeckLayout
    let style: HardwareDeckStyle
    @ObservedObject var feed: DeckLevelFeed
    var forceDropTargeted = false
    let onCollapse: () -> Void
    let onExpand: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var dropTargeted = false

    private var deck: DeckTheme { DeckTheme.resolve(style, scheme: scheme) }
    private var targeted: Bool { dropTargeted || forceDropTargeted }

    var body: some View {
        Group {
            switch layout {
            case .full(let scale):
                let design = style.ambientDesignSize
                DeckScaledColumn(design: design, scale: scale) { height in
                    full(height: height)
                }
            case .rail:
                AmbientDeckRail(deck: deck, content: content, actions: actions, onExpand: onExpand)
                    .frame(width: DeckLayout.railWidth)
            }
        }
        .overlay {
            if targeted, case .full = layout {
                DeckDropHighlight(label: "Drop to attach", radius: 0).padding(6)
            }
        }
        .onDrop(of: AttachmentDrop.types, isTargeted: $dropTargeted) { providers in
            AttachmentDrop.handle(providers, attach: actions.attach)
        }
        .contextMenu {
            ForEach(HardwareDeckStyle.allCases) { option in
                Button {
                    HardwareDeckStyle.store(option)
                } label: {
                    if option == style { Label(option.title, systemImage: "checkmark") } else { Text(option.title) }
                }
            }
            Divider()
            if case .full = layout {
                Button("Fold Deck to a Rail", action: onCollapse)
            } else {
                Button("Open Deck", action: onExpand)
            }
        }
        .animation(.easeOut(duration: 0.15), value: targeted)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(style.title) deck")
    }

    @ViewBuilder
    private func full(height: CGFloat) -> some View {
        switch style {
        case .monolith:
            MonolithAmbientDeck(deck: deck, content: content, actions: actions, feed: feed, dropTargeted: targeted)
        case .teComposer:
            TEComposerAmbientDeck(deck: deck, content: content, actions: actions, feed: feed, dropTargeted: targeted)
        case .alabaster:
            AlabasterAmbientDeck(deck: deck, content: content, actions: actions, feed: feed)
        }
    }
}

/// A deck drawn at its design width and at least its design height, then scaled as one piece.
struct DeckScaledColumn<Content: View>: View {
    let design: CGSize
    let scale: CGFloat
    @ViewBuilder var content: (_ height: CGFloat) -> Content

    var body: some View {
        GeometryReader { geo in
            let height = max(design.height, geo.size.height / max(0.01, scale))
            content(height)
                .frame(width: design.width, height: height)
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: design.width * scale, height: geo.size.height, alignment: .topLeading)
                .clipped()
        }
        .frame(width: design.width * scale)
    }
}

/// The deck folded down: a strip of its keys, for a window too small for the whole thing.
struct AmbientDeckRail: View {
    let deck: DeckTheme
    let content: AmbientDeckContent
    let actions: AmbientDeckActions
    let onExpand: () -> Void

    var body: some View {
        VStack(spacing: 9) {
            Button(action: onExpand) {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(deck.engrave)
                    .frame(width: 30, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(DeckGlyphButtonStyle())
            .help("Open the \(deck.style.title) deck")
            .accessibilityLabel("Open deck")

            VStack(spacing: 3) {
                DeckLED(deck: deck, color: DeckLamp.orange, on: content.isLive, size: 5)
                DeckTicking(previewNow: content.previewNow, live: content.isLive) { now in
                    Text(content.listeningSince == nil ? "--:--" : DeckClock.elapsed(content.elapsed(at: now)))
                        .font(.deckMono(7.5))
                        .foregroundStyle(deck.engrave)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .frame(height: 24)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Ambient \(content.statusLabel)")

            DeckSeam(deck: deck).padding(.horizontal, 9)

            key("camera", "Snap a photo or clip", lit: false, action: actions.snap)
            key("rectangle.dashed", "Grab a region of the screen", lit: false, action: actions.grabScreen)
            key("tray.and.arrow.down", "Attach files", lit: content.attachmentsToday > 0, color: DeckLamp.green, action: actions.chooseFiles)
            key("bookmark", "Save what was just heard", lit: content.marksToday > 0, color: DeckLamp.amber, enabled: content.isLive, action: actions.mark)
            key("sparkles", "Quick Catch-Up", lit: false, action: actions.catchUp)
            key("record.circle", content.isRecordingMeeting ? "Open the meeting being recorded" : "Start a meeting",
                lit: content.isRecordingMeeting, action: actions.meeting)
            Spacer(minLength: 0)
        }
        .padding(.top, 10)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(deck.chassis)
    }

    private func key(
        _ symbol: String, _ help: String, lit: Bool, color: Color = DeckLamp.orange, enabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 3) {
            Button(action: action) { EmptyView() }
                .buttonStyle(RailKeyStyle(deck: deck, symbol: symbol))
                .disabled(!enabled)
                .help(help)
                .accessibilityLabel(help)
            DeckLED(deck: deck, color: color, on: lit && enabled, size: 3.5)
        }
    }

    /// A small key: round on the disc decks, square on the sampler.
    private struct RailKeyStyle: ButtonStyle {
        let deck: DeckTheme
        let symbol: String
        @Environment(\.isEnabled) private var isEnabled

        func makeBody(configuration: Configuration) -> some View {
            let pressed = configuration.isPressed
            let radius: CGFloat = deck.style == .teComposer ? 6 : 17
            return ZStack {
                RoundedRectangle(cornerRadius: radius + 2, style: .continuous).fill(deck.well)
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: pressed ? [deck.keyBottom, deck.keyTop] : [deck.keyTop, deck.keyBottom],
                            startPoint: .top, endPoint: .bottom))
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(deck.dark ? 0.16 : 0.9), .clear],
                                    startPoint: .top, endPoint: .center),
                                lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(deck.dark ? 0.55 : 0.18), radius: pressed ? 0.4 : 1.2, y: pressed ? 0.3 : 1.2)
                    .padding(2.5)
                    .offset(y: pressed ? 0.6 : 0)
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(deck.keyInk)
                    .offset(y: pressed ? 0.6 : 0)
            }
            .frame(width: 36, height: 36)
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.08), value: pressed)
        }
    }
}

// MARK: - Pieces shared by the three Ambient decks

/// The screen line every deck ends on: the speaker, what was just said, and a caret. With the
/// vault locked it shows a lock and never a word.
struct DeckLiveLine: View {
    let content: AmbientDeckContent
    var nameSize: CGFloat = 8.5
    var textSize: CGFloat = 12

    var body: some View {
        if content.vaultLocked {
            HStack(spacing: 7) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(DeckLamp.orange)
                Text("Locked in the Ambient Vault")
                    .font(.deckUI(textSize))
                    .foregroundStyle(DeckLamp.screenInk.opacity(0.72))
                    .lineLimit(1)
            }
        } else if let line = content.lines.last {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                DeckLegend(line.name, size: nameSize, color: line.color, weight: .semibold)
                Text(line.text)
                    .font(.deckUI(textSize))
                    .foregroundStyle(DeckLamp.screenInk)
                    .lineLimit(1)
                    .truncationMode(.head)
                if content.isLive {
                    Rectangle().fill(DeckLamp.orange).frame(width: 5.5, height: 11).offset(x: -4, y: 1.5)
                }
            }
        } else {
            Text(Self.idleText(content.status))
                .font(.deckUI(textSize))
                .foregroundStyle(DeckLamp.screenInk.opacity(0.55))
                .lineLimit(1)
        }
    }

    static func idleText(_ status: AmbientDeckContent.Status) -> String {
        switch status {
        case .off: return "Ambient is off"
        case .listening: return "Listening quietly"
        case .capturing: return "Hearing the room…"
        case .muted: return "Microphone muted"
        case .meeting: return "A meeting is recording"
        case .paused: return "Paused"
        }
    }
}

/// The trace of the microphone on a deck's screen: live levels, or a flat line when still.
struct DeckLiveBars: View {
    @ObservedObject var feed: DeckLevelFeed
    var color: Color = DeckLamp.screenInk
    var live = true

    var body: some View {
        DeckLevelBars(levels: live ? feed.history.values : [], color: color, accentCount: live ? 4 : 0)
    }
}
