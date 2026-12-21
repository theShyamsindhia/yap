import SwiftUI

// MARK: - The deck of a meeting being recorded

/// What the live-meeting deck draws.
struct MeetingDeckContent: Equatable {
    var elapsed: Double = 0
    var isPaused = false
    /// Microphone and call audio on separate tracks, or the room through one microphone.
    var dualChannel = true
    /// The last few turns heard, oldest first.
    var lines: [DeckTranscriptLine] = []
    var speakers = 0
    var marks = 0
    var cameraSnaps = 0
    var screenGrabs = 0
    var files = 0
    /// What the stop key is called here: `Stop`, `Leave` or `End Room`.
    var stopLabel = "Stop"
    var stopHelp = "Stop recording"
    var hasPhone = false

    var sourceLabel: String { dualChannel ? "Mac mic + call audio" : "Room mic" }
}

/// What the live-meeting deck's keys do. Every one reaches the meeting controller or the
/// attachment store.
struct MeetingDeckActions {
    var stop: () -> Void = {}
    var togglePause: () -> Void = {}
    var mark: () -> Void = {}
    var snap: () -> Void = {}
    var grabScreen: () -> Void = {}
    var chooseFiles: () -> Void = {}
    var attach: ([URL]) -> Void = { _ in }
}

/// The deck beside a meeting's notes while it is being recorded, in the style chosen in
/// Settings: the clock, the levels and the last lines heard; Stop, Pause, Mark, Snap Cam, Screen
/// and Drop File; and the visuals attached so far.
struct MeetingHardwareDeck<Visuals: View>: View {
    let deck: DeckTheme
    let content: MeetingDeckContent
    let actions: MeetingDeckActions
    @ObservedObject var micFeed: DeckLevelFeed
    @ObservedObject var callFeed: DeckLevelFeed
    var dropTargeted = false
    @ViewBuilder var visuals: Visuals

    private var live: Bool { !content.isPaused }
    private var statusColor: Color { content.isPaused ? DeckLamp.amber : DeckLamp.orange }

    var body: some View {
        VStack(spacing: 0) {
            readout
            strip.padding(.horizontal, 14).frame(height: 30)
            divider
            DeckSeam(deck: deck)
            keys.padding(.horizontal, 12).padding(.top, 11).padding(.bottom, 11)
            DeckSeam(deck: deck)
            visuals.padding(.horizontal, 12).padding(.top, 12)
            Spacer(minLength: 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(deck.chassis)
    }

    // MARK: Readout

    @ViewBuilder private var readout: some View {
        switch deck.style {
        case .monolith:
            VStack(spacing: 10) {
                MeetingMonolithPlatter(content: content, micFeed: micFeed, callFeed: callFeed)
                    .frame(width: 196, height: 196)
                DeckOLED(radius: 9) {
                    lastLine
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
                .frame(height: 40)
                .padding(.horizontal, 12)
            }
            .padding(.top, 12)
        case .teComposer, .alabaster:
            DeckOLED(radius: 12) { screen.padding(14) }
                .frame(height: 232)
                .padding(.horizontal, 12)
                .padding(.top, 12)
        }
    }

    private var screen: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                DeckLED(deck: deck, color: statusColor, on: true, size: 5)
                DeckLegend(content.isPaused ? "Paused · Meeting" : "Rec · Meeting", size: 9, color: statusColor, weight: .semibold)
                Spacer(minLength: 0)
                DeckLegend(content.sourceLabel, size: 8, color: Color.white.opacity(0.42))
            }
            HStack(alignment: .center, spacing: 12) {
                Text(DeckClock.elapsed(content.elapsed))
                    .font(.system(size: 30, weight: .light, design: .monospaced))
                    .foregroundStyle(DeckLamp.screenInk)
                    .lineLimit(1)
                    .fixedSize()
                DeckLiveBars(feed: micFeed, live: live).frame(height: 34)
            }
            .padding(.top, 9)
            transcript.padding(.top, 13)
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                Image(systemName: "mic.fill").foregroundStyle(live ? DeckLamp.orange : Color.white.opacity(0.3))
                Image(systemName: "speaker.wave.2.fill")
                    .foregroundStyle(live && content.dualChannel ? DeckLamp.orange : Color.white.opacity(0.3))
                Image(systemName: "iphone").foregroundStyle(content.hasPhone ? DeckLamp.orange : Color.white.opacity(0.3))
                Spacer(minLength: 0)
                DeckLegend(speakerLabel, size: 8, color: Color.white.opacity(0.42))
            }
            .font(.system(size: 10.5, weight: .medium))
        }
    }

    private var speakerLabel: String {
        guard content.speakers > 0 else { return "On-device" }
        return "\(content.speakers) \(content.speakers == 1 ? "speaker" : "speakers") · on-device"
    }

    @ViewBuilder private var transcript: some View {
        let shown = Array(content.lines.suffix(4))
        if shown.isEmpty {
            Text(content.isPaused ? "Recording paused" : "Listening…")
                .font(.deckUI(11.5))
                .foregroundStyle(DeckLamp.screenInk.opacity(0.55))
        } else {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, line in
                    let last = index == shown.count - 1
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        DeckLegend(String(line.name.prefix(5)), size: 8, color: line.color, weight: .semibold)
                            .frame(width: 34, alignment: .leading)
                        Text(line.text)
                            .font(.deckUI(11.5))
                            .foregroundStyle(DeckLamp.screenInk)
                            .lineLimit(1)
                            .truncationMode(last ? .head : .tail)
                        if last, live {
                            Rectangle().fill(DeckLamp.orange).frame(width: 5, height: 10.5).offset(x: -4, y: 1.5)
                        }
                        Spacer(minLength: 0)
                    }
                    .opacity(last ? 1 : 0.4 + 0.2 * Double(index + 4 - shown.count))
                }
            }
        }
    }

    @ViewBuilder private var lastLine: some View {
        if let line = content.lines.last {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                DeckLegend(String(line.name.prefix(7)), size: 8, color: line.color, weight: .semibold)
                Text(line.text)
                    .font(.deckUI(11.5))
                    .foregroundStyle(DeckLamp.screenInk)
                    .lineLimit(1)
                    .truncationMode(.head)
                if live { Rectangle().fill(DeckLamp.orange).frame(width: 5, height: 10.5).offset(x: -4, y: 1.5) }
            }
        } else {
            Text(content.isPaused ? "Recording paused" : "Listening…")
                .font(.deckUI(11.5))
                .foregroundStyle(DeckLamp.screenInk.opacity(0.55))
        }
    }

    // MARK: Strip and divider

    private var strip: some View {
        HStack(spacing: 7) {
            switch deck.style {
            case .teComposer:
                DeckScrew(deck: deck, size: 11)
                DeckLED(deck: deck, color: DeckLamp.orange, on: live).padding(.leading, 4)
                DeckLED(deck: deck, color: DeckLamp.amber, on: content.marks > 0)
                DeckLED(deck: deck, color: DeckLamp.green, on: dropTargeted || content.files + content.cameraSnaps + content.screenGrabs > 0)
            case .alabaster, .monolith:
                Capsule().fill(live ? DeckLamp.red : deck.ink3).frame(width: 15, height: 3.5)
                    .shadow(color: live ? DeckLamp.red.opacity(0.8) : .clear, radius: 3)
                DeckLegend(live ? "Rec" : "Paused", size: 8.5, color: deck.engrave, weight: .semibold)
            }
            Spacer(minLength: 0)
            DeckLegend("Yap Meeting Recorder", size: 8.5, color: deck.engrave)
            if deck.style == .teComposer { DeckScrew(deck: deck, size: 11).padding(.leading, 5) }
        }
    }

    @ViewBuilder private var divider: some View {
        switch deck.style {
        case .teComposer:
            DeckGrille(deck: deck).frame(height: 28).padding(.horizontal, 12).padding(.bottom, 10)
        case .alabaster:
            DeckGrille(deck: deck, pitch: 8, dot: 2.2).frame(height: 20).padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 14)
        case .monolith:
            Color.clear.frame(height: 4)
        }
    }

    // MARK: Keys

    private func count(_ n: Int, _ one: String, _ many: String, none: String) -> String {
        n == 0 ? none : "\(n) \(n == 1 ? one : many)"
    }

    @ViewBuilder private var keys: some View {
        let pauseLabel = content.isPaused ? "Resume" : "Pause"
        let pauseSymbol = content.isPaused ? "play.fill" : "pause.fill"
        if deck.style == .monolith {
            VStack(spacing: 14) {
                HStack(spacing: 0) {
                    DeckRoundKey(
                        deck: deck, label: content.stopLabel, symbol: "stop.fill", led: DeckLamp.orange, ledOn: true,
                        size: 44, help: content.stopHelp, action: actions.stop)
                    .frame(maxWidth: .infinity)
                    DeckRoundKey(
                        deck: deck, label: pauseLabel, symbol: pauseSymbol, led: DeckLamp.amber, ledOn: content.isPaused,
                        size: 44, help: content.isPaused ? "Resume recording" : "Pause recording without ending the meeting",
                        action: actions.togglePause)
                    .frame(maxWidth: .infinity)
                    DeckRoundKey(
                        deck: deck, label: "Mark", symbol: "bookmark", led: DeckLamp.amber, ledOn: content.marks > 0,
                        size: 44, help: "Bookmark this moment", action: actions.mark)
                    .frame(maxWidth: .infinity)
                }
                HStack(spacing: 0) {
                    DeckRoundKey(
                        deck: deck, label: "Snap Cam", symbol: "camera", led: DeckLamp.green, ledOn: content.cameraSnaps > 0,
                        size: 44, help: "Open Quick Capture: camera photo or clip (⌥⌘C)", action: actions.snap)
                    .frame(maxWidth: .infinity)
                    DeckRoundKey(
                        deck: deck, label: "Screen", symbol: "rectangle.dashed", led: DeckLamp.green,
                        ledOn: content.screenGrabs > 0, size: 44, help: "Drag over part of the screen to attach it",
                        action: actions.grabScreen)
                    .frame(maxWidth: .infinity)
                    DeckRoundKey(
                        deck: deck, label: "Drop File", symbol: "tray.and.arrow.down", led: DeckLamp.green,
                        ledOn: dropTargeted || content.files > 0, size: 44,
                        help: "Attach files to this meeting. You can also drop them anywhere on it",
                        action: actions.chooseFiles)
                    .frame(maxWidth: .infinity)
                }
            }
            // Equal columns, so the two rows line up whatever their legends say.
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
        } else {
            VStack(spacing: 9) {
                HStack(alignment: .bottom, spacing: 8) {
                    DeckPad(
                        deck: deck, label: content.stopLabel, symbol: "stop.fill", tone: .orange, led: DeckLamp.orange,
                        ledOn: true, sub: "Saves", height: 58, help: content.stopHelp, action: actions.stop)
                    DeckPad(
                        deck: deck, label: pauseLabel, symbol: pauseSymbol, led: DeckLamp.amber, ledOn: content.isPaused,
                        sub: content.isPaused ? "Paused" : "Recording", height: 58,
                        help: content.isPaused ? "Resume recording" : "Pause recording without ending the meeting",
                        action: actions.togglePause)
                    DeckPad(
                        deck: deck, label: "Mark", symbol: "bookmark", tone: deck.dark ? .ivory : .ink, led: DeckLamp.amber,
                        ledOn: content.marks > 0, sub: count(content.marks, "mark", "marks", none: "No marks"), height: 58,
                        help: "Bookmark this moment", action: actions.mark)
                }
                HStack(alignment: .bottom, spacing: 8) {
                    DeckPad(
                        deck: deck, label: "Snap Cam", symbol: "camera", led: DeckLamp.green, ledOn: content.cameraSnaps > 0,
                        sub: count(content.cameraSnaps, "snap", "snaps", none: "⌥⌘C"), height: 58,
                        help: "Open Quick Capture: camera photo or clip (⌥⌘C)", action: actions.snap)
                    DeckPad(
                        deck: deck, label: "Screen", symbol: "rectangle.dashed", led: DeckLamp.green,
                        ledOn: content.screenGrabs > 0, sub: count(content.screenGrabs, "grab", "grabs", none: "Region"),
                        height: 58, help: "Drag over part of the screen to attach it", action: actions.grabScreen)
                    DeckPad(
                        deck: deck, label: "Drop File", symbol: "tray.and.arrow.down", led: DeckLamp.green,
                        ledOn: dropTargeted || content.files > 0, sub: count(content.files, "file", "files", none: "Any file"),
                        height: 58, help: "Attach files to this meeting. You can also drop them anywhere on it",
                        action: actions.chooseFiles)
                }
            }
        }
    }
}

/// The Monolith's platter for a meeting: the sweep is the meeting's clock on a sixty-minute
/// turn, the outer ring is the microphone's level written round and round, and the inner ring
/// is the call's. The white hub says it is recording, and for how long.
struct MeetingMonolithPlatter: View {
    let content: MeetingDeckContent
    @ObservedObject var micFeed: DeckLevelFeed
    @ObservedObject var callFeed: DeckLevelFeed
    static let marks = 72

    var body: some View {
        let live = !content.isPaused
        let sweep = HourPlatterMath.sweep(elapsed: content.elapsed)
        let mic = micFeed.history.ring(slots: Self.marks, gap: 5)
        let call = callFeed.history.ring(slots: Self.marks, gap: 5)
        let legend = Color(deckHex: 0x8E8E8C)
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            // Every radius below is for a 196 pt platter.
            let k = side / 196
            ZStack {
                Circle().fill(Color.black)
                    .overlay(
                        Circle().strokeBorder(
                            LinearGradient(colors: [Color.black, Color.white.opacity(0.3)], startPoint: .top, endPoint: .bottom),
                            lineWidth: 1.25)
                    )
                Circle()
                    .fill(LinearGradient(colors: [Color(deckHex: 0x29292A), Color(deckHex: 0x1B1B1C)], startPoint: .top, endPoint: .bottom))
                    .padding(4 * k)
                Canvas { ctx, size in
                    let dial = DeckDial(ctx: ctx, centre: CGPoint(x: size.width / 2, y: size.height / 2))
                    for i in 0..<60 {
                        let a = Double(i) * 6
                        let major = i % 5 == 0
                        dial.tick(
                            a, from: (major ? 84 : 87) * k, to: 91 * k,
                            Color.white.opacity(a <= sweep ? (major ? 0.9 : 0.55) : (major ? 0.3 : 0.16)), width: major ? 1.3 : 0.9)
                    }
                    dial.tick(sweep, from: 80 * k, to: 93 * k, DeckLamp.orange, width: 2)
                    for i in 0..<Self.marks {
                        let a = Double(i) * 360 / Double(Self.marks)
                        let m = live ? (i < mic.marks.count ? mic.marks[i] : nil) : nil
                        let c = live && content.dualChannel ? (i < call.marks.count ? call.marks[i] : nil) : nil
                        dial.dot(a, radius: 75 * k, size: 2.4 * k, (m ?? 0) > 0.06 ? Color(deckHex: 0xF2F2EE).opacity(0.45 + 0.55 * Double(m ?? 0)) : Color.white.opacity(0.1))
                        dial.dot(a, radius: 67 * k, size: 2.4 * k, (c ?? 0) > 0.06 ? DeckLamp.amber.opacity(0.45 + 0.55 * Double(c ?? 0)) : Color.white.opacity(0.1))
                    }
                    dial.arc(radius: 58 * k, from: 0, to: 360, Color.black.opacity(0.75), width: 1)
                }
                ForEach(Array(["00", "15", "30", "45"].enumerated()), id: \.offset) { i, label in
                    Text(label)
                        .font(.deckMono(6.5))
                        .foregroundStyle(legend)
                        .offset(x: [0.0, 51, 0, -51][i] * k, y: [-51.0, 0, 51, 0][i] * k)
                }
                Circle().fill(Color.black).frame(width: 88 * k, height: 88 * k)
                Circle()
                    .fill(RadialGradient(colors: [Color.white, Color(deckHex: 0xE6E6E2)], center: .center, startRadius: 6, endRadius: 40 * k))
                    .frame(width: 74 * k, height: 74 * k)
                    .shadow(color: Color.white.opacity(live ? 0.34 : 0.14), radius: 10)
                VStack(spacing: 4) {
                    DeckLED(deck: .monolithDark, color: content.isPaused ? DeckLamp.amber : DeckLamp.red, on: true, size: 5)
                    DeckLegend(content.isPaused ? "Paused" : "Rec", size: 8.5, color: Color(deckHex: 0x1C1C1C), weight: .bold)
                    Text(DeckClock.elapsed(content.elapsed))
                        .font(.deckMono(content.elapsed >= 3600 ? 8 : 9.5, .medium))
                        .foregroundStyle(Color(deckHex: 0x6C6C6A))
                }
            }
            .frame(width: side, height: side)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(content.isPaused ? "Meeting paused" : "Recording meeting")
        .accessibilityValue(DeckClock.elapsed(content.elapsed))
    }
}

// MARK: - The column beside a live meeting

/// The deck column of the live-meeting view: reads the meeting from the store, samples its
/// levels only while it is on screen, and shows what was attached. In a window too small for
/// it, it folds down to a rail of the capture keys.
struct LiveMeetingDeckColumn: View {
    @ObservedObject var store: AppStore
    @ObservedObject var attachments: LocalAttachmentsModel
    let layout: DeckLayout
    let style: HardwareDeckStyle
    /// Chassis left bare at the top, where the window's traffic lights sit over the column.
    var topInset: CGFloat = 0
    var dropTargeted = false
    let onStop: () -> Void
    let onOpenPhoto: (AmbientSyncedPhoto) -> Void
    let onExpand: () -> Void

    @Environment(\.colorScheme) private var scheme
    @StateObject private var micFeed = DeckLevelFeed()
    @StateObject private var callFeed = DeckLevelFeed()

    private var deck: DeckTheme { DeckTheme.resolve(style, scheme: scheme) }
    private var meetingId: String? { store.activeMeetingId }
    private var mine: [AmbientLocalAttachment] { attachments.meeting(meetingId) }

    private var content: MeetingDeckContent {
        let mine = mine
        var content = MeetingDeckContent()
        content.elapsed = store.meetingElapsedSeconds
        content.isPaused = store.isMeetingPaused
        content.dualChannel = store.meetingActiveCaptureMode == .dualChannel
        content.marks = store.activeMeetingMoments.count
        content.cameraSnaps = mine.filter { $0.source == .cameraPhoto || $0.source == .cameraVideo }.count
        content.screenGrabs = mine.filter { $0.source == .screenGrab }.count
        content.files = mine.filter { $0.source == .droppedFile }.count
        content.hasPhone = !store.meetingPhotos(for: meetingId).isEmpty
        let spoken = store.meetingLiveSegments.filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        content.speakers = Set(spoken.map(\.speakerId)).count
        content.lines = spoken.suffix(4).map { seg in
            let isYou = seg.speakerId == "YOU"
            return DeckTranscriptLine(
                id: seg.id, name: isYou ? "You" : seg.speakerLabel,
                color: MeetingSpeakerPalette.color(
                    forLabel: seg.speakerLabel, fallbackIndex: 1, isYou: isYou, profiles: store.speakerProfiles),
                text: seg.text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        switch store.collabRoom.phase {
        case .hosting:
            content.stopLabel = store.collabRoom.participants.count >= 2 ? "Leave" : "End Room"
            content.stopHelp = "Leave or end the room"
        case .standbyHost, .peer:
            content.stopLabel = "Leave"
            content.stopHelp = "Leave the room; your recording is kept"
        default:
            content.stopLabel = "Stop"
            content.stopHelp = "Stop recording and save the meeting"
        }
        return content
    }

    private var actions: MeetingDeckActions {
        MeetingDeckActions(
            stop: onStop,
            togglePause: { store.onTogglePauseMeeting?() },
            mark: { store.onAddMeetingMoment?(false) },
            snap: { store.onToggleQuickCapture?() },
            grabScreen: { store.grabScreenRegion() },
            chooseFiles: { store.chooseFilesToAttach() },
            attach: { urls in store.attachToLive(urls: urls) })
    }

    private var meetingStart: Date? {
        store.meetingSessions.first { $0.id == meetingId }?.createdDate
    }

    /// How wide the column is drawn in `layout`.
    static func width(_ layout: DeckLayout, style: HardwareDeckStyle) -> CGFloat {
        switch layout {
        case .full(let scale): return style.meetingDesignSize.width * scale
        case .rail: return DeckLayout.railWidth
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if topInset > 0 { Rectangle().fill(deck.chassisTop).frame(height: topInset) }
            column
        }
        .frame(width: Self.width(layout, style: style))
        .background {
            TabVisibilityReader { active, onScreen in
                Color.clear
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
                    .onChange(of: "\(active)|\(onScreen)|\(store.isMeetingPaused)|\(layout == .rail)", initial: true) { _, _ in
                        syncFeeds(visible: active && onScreen)
                    }
            }
        }
        .onDisappear {
            micFeed.stop()
            callFeed.stop()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(style.title) meeting deck")
    }

    @ViewBuilder private var column: some View {
        Group {
            switch layout {
            case .full(let scale):
                DeckScaledColumn(design: style.meetingDesignSize, scale: scale) { _ in
                    MeetingHardwareDeck(
                        deck: deck, content: content, actions: actions, micFeed: micFeed, callFeed: callFeed,
                        dropTargeted: dropTargeted
                    ) {
                        DeckAttachedVisualsStrip(
                            deck: deck,
                            visuals: DeckVisual.merged(photos: store.meetingPhotos(for: meetingId), attachments: mine),
                            meetingStart: meetingStart, privacy: attachments.privacy,
                            photoPreviewImages: store.meetingPhotoPreviewImages,
                            attachmentPreviewImages: attachments.previewImages,
                            onOpenPhoto: onOpenPhoto, onDelete: { attachments.remove($0) })
                    }
                }
            case .rail:
                rail.frame(width: DeckLayout.railWidth)
            }
        }
    }

    /// The levels are sampled only while the deck is drawn in full, in front, and recording.
    private func syncFeeds(visible: Bool) {
        if let preview = store.meetingDeckPreview {
            micFeed.applyPreview(preview.micLevels)
            callFeed.applyPreview(preview.callLevels)
            return
        }
        guard visible, !store.isMeetingPaused, layout != .rail,
              let mic = store.meetingMicLevelProvider
        else {
            micFeed.stop()
            callFeed.stop()
            return
        }
        micFeed.start(mic)
        if let call = store.meetingSystemLevelProvider { callFeed.start(call) } else { callFeed.stop() }
    }

    /// The deck folded down for a small window: the capture keys, each still real.
    private var rail: some View {
        MeetingDeckRail(deck: deck, content: content, actions: actions, onExpand: onExpand)
    }
}

/// The live-meeting deck folded to a strip of its capture keys.
struct MeetingDeckRail: View {
    let deck: DeckTheme
    let content: MeetingDeckContent
    let actions: MeetingDeckActions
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
            DeckLED(deck: deck, color: content.isPaused ? DeckLamp.amber : DeckLamp.red, on: true, size: 5)
                .frame(height: 10)
            DeckSeam(deck: deck).padding(.horizontal, 9)
            key("bookmark", "Bookmark this moment", lit: content.marks > 0, color: DeckLamp.amber, action: actions.mark)
            key("camera", "Snap the camera", lit: content.cameraSnaps > 0, action: actions.snap)
            key("rectangle.dashed", "Grab a region of the screen", lit: content.screenGrabs > 0, action: actions.grabScreen)
            key("tray.and.arrow.down", "Attach files", lit: content.files > 0, action: actions.chooseFiles)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(deck.chassis)
    }

    private func key(
        _ symbol: String, _ help: String, lit: Bool, color: Color = DeckLamp.green, action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 3) {
            Button(action: action) {
                ZStack {
                    RoundedRectangle(cornerRadius: deck.style == .teComposer ? 8 : 19, style: .continuous).fill(deck.well)
                    RoundedRectangle(cornerRadius: deck.style == .teComposer ? 6 : 17, style: .continuous)
                        .fill(LinearGradient(colors: [deck.keyTop, deck.keyBottom], startPoint: .top, endPoint: .bottom))
                        .shadow(color: .black.opacity(deck.dark ? 0.55 : 0.18), radius: 1.2, y: 1.2)
                        .padding(2.5)
                    Image(systemName: symbol)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(deck.keyInk)
                }
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(DeckGlyphButtonStyle())
            .help(help)
            .accessibilityLabel(help)
            DeckLED(deck: deck, color: color, on: lit, size: 3.5)
        }
    }
}

/// Fixed levels for an off-screen render of the live-meeting deck (`AppStore.meetingDeckPreview`).
struct MeetingDeckPreview {
    var micLevels: [Float] = []
    var callLevels: [Float] = []
    /// The style to draw, whatever is kept in `UserDefaults`.
    var style: HardwareDeckStyle? = nil
}

// MARK: - What was attached to a meeting, outside a deck

/// What was dropped, snapped or grabbed on this Mac for a meeting, as one calm row under its
/// title, beside the iPhone's photos. Draws nothing when there is none.
struct MeetingLocalAttachmentsBar: View {
    @ObservedObject var attachments: LocalAttachmentsModel
    let meetingId: String?
    /// When the meeting began, so a tile can say when on its clock the thing arrived.
    var meetingStart: Date? = nil

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let mine = attachments.meeting(meetingId)
        if !mine.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "paperclip").font(.system(size: 9.5))
                    Text("\(mine.count) attached on this Mac")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 9) {
                        ForEach(mine) { attachment in tile(attachment) }
                    }
                    .padding(.vertical, 1)
                }
            }
        }
    }

    private func tile(_ attachment: AmbientLocalAttachment) -> some View {
        let seconds = attachment.timestampSeconds
            ?? meetingStart.map { max(0, attachment.capturedAt.timeIntervalSince($0)) }
        let page = attachment.media == .pdf || attachment.media == .other
        return Button { AmbientAttachmentActions.quickLook(attachment, privacy: attachments.privacy) } label: {
            VStack(alignment: .leading, spacing: 3) {
                AmbientAttachmentThumbnail(
                    attachment: attachment, width: page ? 46 : MeetingSyncedPhotosBar.thumbWidth,
                    height: MeetingSyncedPhotosBar.thumbHeight, cornerRadius: page ? 3 : 6, privacy: attachments.privacy,
                    previewImage: attachments.previewImages[attachment.id])
                .frame(width: MeetingSyncedPhotosBar.thumbWidth, alignment: .leading)
                HStack(spacing: 3) {
                    Image(systemName: attachment.symbol).font(.system(size: 8))
                    Text(attachment.kindLabel).font(.system(size: 9.5, weight: .medium)).lineLimit(1)
                }
                .foregroundStyle(.secondary)
                Text(seconds.map(MeetingFormatting.clock) ?? AmbientFormat.time.string(from: attachment.capturedAt))
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .frame(width: MeetingSyncedPhotosBar.thumbWidth, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(attachment.kindLabel) · \(attachment.displayName)")
        .accessibilityLabel("\(attachment.kindLabel), \(attachment.displayName)")
        .accessibilityHint("Opens Quick Look")
        .contextMenu {
            AmbientAttachmentMenu(attachment: attachment, privacy: attachments.privacy) { attachments.remove(attachment) }
        }
    }
}

/// What just happened to an attachment, for a few seconds: attached, or why it was not.
struct MeetingAttachmentNotice: View {
    @ObservedObject var attachments: LocalAttachmentsModel

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            if let notice = attachments.notice {
                HStack(spacing: 7) {
                    Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(notice.isError ? Color.orange : Color.green)
                    Text(notice.text)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .frame(maxWidth: 340, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Surface.hairline(scheme), lineWidth: 0.5)
                )
                .padding(14)
                .transition(.opacity.combined(with: .offset(y: 4)))
                .accessibilityAddTraits(.isStaticText)
            }
        }
        .animation(.easeOut(duration: 0.18), value: attachments.notice)
        .allowsHitTesting(false)
    }
}
