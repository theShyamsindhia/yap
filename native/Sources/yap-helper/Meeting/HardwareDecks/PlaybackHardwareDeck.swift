import AppKit
import SwiftUI

// MARK: - Playback: a platter that is the whole recording

/// A stretch of one speaker's talking, in seconds from the start of the platter's turn.
struct PlaybackSpeakerArc: Equatable {
    var start: Double
    var end: Double
    var color: Color
}

/// Something pinned to the recording, with what the platter draws for it.
struct PlaybackPin: Identifiable, Equatable {
    /// What a pin shows at the rim.
    enum Content: Equatable {
        case mark
        case photo(AmbientSyncedPhoto)
        case attachment(AmbientLocalAttachment)
    }

    let id: String
    /// Seconds from the start of the platter's turn.
    let time: Double
    let content: Content

    var kind: RotaryScrubMath.Pin.Kind {
        switch content {
        case .mark: return .mark
        case .photo: return .photo
        case .attachment(let attachment):
            return attachment.media == .image || attachment.media == .movie ? .photo : .file
        }
    }

    var math: RotaryScrubMath.Pin { RotaryScrubMath.Pin(id: id, time: time, kind: kind) }
}

/// Everything the playback inspector draws that does not change as the audio plays.
struct PlaybackDeckContent: Equatable {
    var kicker = "Saved conversation"
    var title = ""
    var subtitle = ""
    /// The length of the platter's turn, in seconds.
    var duration: Double = 1
    var arcs: [PlaybackSpeakerArc] = []
    var pins: [PlaybackPin] = []
    /// False when no audio was kept: the platter still shows the recording, and cannot play it.
    var hasAudio = true
    var marks = 0

    /// Speaker arcs for a transcript: each turn in its speaker's colour, neighbouring turns of
    /// one speaker joined, in seconds from `origin`.
    static func arcs(
        segments: [MeetingSegment], origin: Double, duration: Double, color: (MeetingSegment) -> Color
    ) -> [PlaybackSpeakerArc] {
        var out: [PlaybackSpeakerArc] = []
        var lastSpeaker: String?
        for seg in segments where seg.end > seg.start {
            let start = max(0, seg.start - origin)
            let end = min(duration, seg.end - origin)
            guard end > start else { continue }
            if lastSpeaker == seg.speakerId, let last = out.last, start - last.end < 1.5 {
                out[out.count - 1].end = max(last.end, end)
            } else {
                out.append(PlaybackSpeakerArc(start: start, end: end, color: color(seg)))
            }
            lastSpeaker = seg.speakerId
        }
        return out
    }
}

/// What the playback inspector's controls do. Times are seconds from the start of the turn.
struct PlaybackDeckActions {
    var togglePlay: () -> Void = {}
    /// Moves the playhead. `commit` is false while the platter is being dragged, and true when
    /// it is let go or clicked.
    var seek: (_ time: Double, _ commit: Bool) -> Void = { _, _ in }
    var skip: (_ delta: Double) -> Void = { _ in }
    /// Bookmarks what is under the playhead.
    var mark: () -> Void = {}
    /// Opens the file picker, to attach at the playhead.
    var chooseFiles: () -> Void = {}
    /// Attaches dropped files at the playhead.
    var attach: ([URL]) -> Void = { _ in }
    var cycleRate: () -> Void = {}
    var openPhoto: (AmbientSyncedPhoto) -> Void = { _ in }
    var deleteAttachment: (AmbientLocalAttachment) -> Void = { _ in }
}

/// The playback inspector beside a saved conversation or meeting: a platter that is the whole
/// recording, its readout, and Play, Back 15s, Mark and Drop File, in the style chosen in
/// Settings.
struct PlaybackHardwareDeck: View {
    let deck: DeckTheme
    let content: PlaybackDeckContent
    let actions: PlaybackDeckActions
    @ObservedObject var player: MeetingAudioPlayer
    @ObservedObject var clock: MeetingAudioPlayer.PlayheadClock
    /// Where the audio's `currentTime` stands on the platter, or nil before anything has played.
    let platterTime: (_ audioTime: Double) -> Double?
    /// Whether the player holds this recording.
    let isThis: Bool
    var privacy: AmbientLocalAttachmentPrivacy = .open
    var photoPreviewImages: [String: NSImage] = [:]
    var attachmentPreviewImages: [String: NSImage] = [:]
    var dropTargeted = false

    static let skipSeconds: Double = 15

    private var playing: Bool { isThis && player.isPlaying }
    private var head: Double {
        guard isThis, let t = platterTime(clock.currentTime) else { return 0 }
        return min(content.duration, max(0, t))
    }

    var body: some View {
        let head = head
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                DeckLegend(content.kicker, size: 8.5, color: deck.engrave, weight: .semibold)
                Text(content.title)
                    .font(.deckUI(16, .semibold))
                    .foregroundStyle(deck.ink)
                    .lineLimit(1)
                Text(content.subtitle)
                    .font(.deckUI(11.5))
                    .foregroundStyle(deck.ink2)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 16)

            PlaybackScrubPlatter(
                deck: deck, content: content, head: head, playing: playing, rate: player.playbackRate,
                privacy: privacy, photoPreviewImages: photoPreviewImages,
                attachmentPreviewImages: attachmentPreviewImages, actions: actions)
            .frame(width: 412, height: 372)

            readout(head: head)

            Spacer(minLength: 10)
            DeckSeam(deck: deck)
            keys(head: head)
                .padding(.horizontal, 20)
                .padding(.top, 11)
                .padding(.bottom, 13)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(deck.chassis)
    }

    /// `1.0×`, `1.5×`.
    private var rateLabel: String { PlaybackScrubPlatter.rateText(player.playbackRate) }

    private func clockText(_ head: Double) -> String {
        "\(DeckClock.elapsed(head)) / \(DeckClock.elapsed(content.duration))"
    }

    private var jog: DeckJogDial.Actions {
        DeckJogDial.Actions(
            left: .init(symbol: "backward.end.fill", help: "Back 15 seconds", enabled: content.hasAudio) {
                actions.skip(-Self.skipSeconds)
            },
            up: .init(symbol: "plus", help: "Playback speed", enabled: content.hasAudio, action: actions.cycleRate),
            right: .init(symbol: "forward.end.fill", help: "Forward 15 seconds", enabled: content.hasAudio) {
                actions.skip(Self.skipSeconds)
            },
            down: .init(symbol: "minus", help: "Back to the start", enabled: content.hasAudio) { actions.seek(0, true) },
            hub: .init(
                symbol: playing ? "pause.fill" : "play.fill", help: playing ? "Pause" : "Play",
                enabled: content.hasAudio, action: actions.togglePlay))
    }

    /// The clock under the platter: a dot-matrix pill and jog dial on Alabaster, a black glass
    /// strip with the played waveform on the other two.
    @ViewBuilder private func readout(head: Double) -> some View {
        switch deck.style {
        case .alabaster:
            DeckPillAndDial(deck: deck, text: clockText(head), pillWidth: 206, pitch: 2.5, dial: jog)
        case .monolith, .teComposer:
            HStack(spacing: 12) {
                DeckOLED(radius: deck.style == .monolith ? 9 : 12) {
                    HStack(spacing: 12) {
                        Text(clockText(head))
                            .font(.deckMono(13, .medium))
                            .foregroundStyle(DeckLamp.screenInk)
                            .lineLimit(1)
                            .fixedSize()
                        DeckLevelBars(
                            levels: isThis ? player.waveformBins : [], color: DeckLamp.screenInk,
                            played: content.duration > 0 ? head / content.duration : 0)
                        .frame(height: 22)
                    }
                    .padding(.horizontal, 14)
                    .frame(maxHeight: .infinity)
                }
                .frame(height: 58)
                DeckJogDial(deck: deck, size: 62, actions: jog)
            }
            .padding(.horizontal, 20)
        }
    }

    @ViewBuilder private func keys(head: Double) -> some View {
        let at = "At \(DeckClock.elapsed(head))"
        let marks = content.marks == 0 ? "No marks" : "\(content.marks) \(content.marks == 1 ? "mark" : "marks")"
        if deck.style == .monolith {
            HStack(spacing: 0) {
                DeckRoundKey(
                    deck: deck, label: playing ? "Pause" : "Play", symbol: playing ? "pause.fill" : "play.fill",
                    led: DeckLamp.orange, ledOn: playing, size: 46, help: playing ? "Pause" : "Play",
                    enabled: content.hasAudio, action: actions.togglePlay)
                Spacer(minLength: 0)
                DeckRoundKey(
                    deck: deck, label: "−15s", symbol: "gobackward.15", led: DeckLamp.amber, ledOn: false, size: 46,
                    help: "Back 15 seconds", enabled: content.hasAudio) { actions.skip(-Self.skipSeconds) }
                Spacer(minLength: 0)
                DeckRoundKey(
                    deck: deck, label: "Mark", symbol: "bookmark", led: DeckLamp.amber, ledOn: content.marks > 0,
                    size: 46, help: "Bookmark what is under the playhead", action: actions.mark)
                Spacer(minLength: 0)
                DeckRoundKey(
                    deck: deck, label: "Drop File", symbol: "tray.and.arrow.down", led: DeckLamp.green,
                    ledOn: dropTargeted, size: 46, help: "Attach a file at the playhead. You can also drop it on the deck",
                    action: actions.chooseFiles)
            }
            .padding(.horizontal, 14)
        } else {
            HStack(alignment: .bottom, spacing: 9) {
                DeckPad(
                    deck: deck, label: playing ? "Pause" : "Play", symbol: playing ? "pause.fill" : "play.fill",
                    tone: .orange, led: DeckLamp.orange, ledOn: playing, sub: rateLabel, height: 58,
                    help: playing ? "Pause" : "Play", enabled: content.hasAudio, action: actions.togglePlay)
                DeckPad(
                    deck: deck, label: "−15s", symbol: "gobackward.15", led: DeckLamp.amber, ledOn: false,
                    sub: "Back", height: 58, help: "Back 15 seconds", enabled: content.hasAudio
                ) { actions.skip(-Self.skipSeconds) }
                DeckPad(
                    deck: deck, label: "Mark", symbol: "bookmark", led: DeckLamp.amber, ledOn: content.marks > 0,
                    sub: marks, height: 58, help: "Bookmark what is under the playhead", action: actions.mark)
                DeckPad(
                    deck: deck, label: "Drop File", symbol: "tray.and.arrow.down", tone: deck.dark ? .ivory : .ink,
                    led: DeckLamp.green, ledOn: dropTargeted, sub: at, height: 58,
                    help: "Attach a file at the playhead. You can also drop it on the deck", action: actions.chooseFiles)
            }
        }
    }
}

/// The platter is the whole recording: one turn is its full length, and everything pinned to it
/// stands at its own time around the rim. Dragging round it, or clicking anywhere on it, moves
/// the playhead to that time.
struct PlaybackScrubPlatter: View {
    let deck: DeckTheme
    let content: PlaybackDeckContent
    /// The playhead, in seconds from the start of the turn.
    let head: Double
    let playing: Bool
    let rate: Float
    var privacy: AmbientLocalAttachmentPrivacy = .open
    var photoPreviewImages: [String: NSImage] = [:]
    var attachmentPreviewImages: [String: NSImage] = [:]
    let actions: PlaybackDeckActions

    /// Where the drag has the playhead, so it follows the pointer before the audio catches up.
    @State private var dragTime: Double?
    @State private var dragMoved = false

    static let discRadius: CGFloat = 117
    static let hubRadius: CGFloat = 42
    static let pinRadius: CGFloat = 146
    static let laneStep: CGFloat = 30

    private var shownHead: Double { dragTime ?? head }
    private var headAngle: Double { RotaryScrubMath.angle(forTime: shownHead, duration: content.duration) }

    private func angle(_ time: Double) -> Double {
        RotaryScrubMath.angle(forTime: time, duration: content.duration)
    }

    private func offset(_ radius: CGFloat, _ degrees: Double) -> CGSize {
        let p = RotaryScrubMath.point(radius: radius, degrees: degrees)
        return CGSize(width: p.x, height: p.y)
    }

    var body: some View {
        let placed = RotaryScrubMath.place(content.pins.map(\.math), duration: content.duration)
        let byId = Dictionary(content.pins.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let headAngle = headAngle
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: deck.dark
                            ? [Color(deckHex: 0x0B0B0C), Color(deckHex: 0x4A4B4D)]
                            : [Color(deckHex: 0xB9BAB8), Color(deckHex: 0xF4F4F2)],
                        startPoint: .top, endPoint: .bottom))
                .frame(width: 244, height: 244)
            Circle()
                .fill(LinearGradient(colors: [Color(deckHex: 0x2A2A2B), Color(deckHex: 0x171718)], startPoint: .top, endPoint: .bottom))
                .frame(width: 234, height: 234)
                .overlay(
                    Circle().strokeBorder(
                        LinearGradient(colors: [Color.white.opacity(0.2), Color.white.opacity(0.02)], startPoint: .top, endPoint: .bottom),
                        lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.3), radius: 8, y: 5)
            Canvas { ctx, size in
                let dial = DeckDial(ctx: ctx, centre: CGPoint(x: size.width / 2, y: size.height / 2))
                for i in 0..<120 {
                    let a = Double(i) * 3
                    let major = i % 10 == 0
                    let played = a <= headAngle
                    dial.tick(
                        a, from: major ? 100 : 104, to: 110,
                        Color.white.opacity(played ? (major ? 0.95 : 0.6) : (major ? 0.32 : 0.17)), width: major ? 1.4 : 1)
                }
                for arc in content.arcs {
                    let from = angle(arc.start), to = angle(arc.end)
                    // A turn too short to draw with a gap either side is drawn as it is.
                    let inset = to - from > 3 ? 1.2 : 0
                    dial.arc(
                        radius: 90, from: from + inset, to: max(from + inset + 0.4, to - inset),
                        arc.color.opacity(arc.start <= shownHead ? 1 : 0.38), width: 4)
                }
                dial.arc(radius: 76, from: 0, to: 360, Color.black.opacity(0.6), width: 1)
                dial.arc(radius: 58, from: 0, to: 360, Color.black.opacity(0.6), width: 1)
                dial.tick(headAngle, from: 44, to: 113, DeckLamp.orange, width: 2)
                let stem = deck.dark ? Color.white : Color.black
                for pin in placed {
                    let reach = Self.pinRadius + CGFloat(pin.lane) * Self.laneStep - 17
                    dial.tick(pin.degrees, from: 119, to: reach, stem.opacity(0.34), width: 1)
                    dial.dot(pin.degrees, radius: 117, size: 3.5, stem.opacity(0.5))
                }
            }
            // The disc is the scrub surface: everything from the hub out to the rim.
            Circle()
                .fill(Color.white.opacity(0.001))
                .frame(width: Self.discRadius * 2, height: Self.discRadius * 2)
                .contentShape(Circle())
                .gesture(scrub)
                .help(content.hasAudio ? "Drag round the platter, or click, to move the playhead" : "No audio was kept for this recording")
                .accessibilityElement()
                .accessibilityLabel("Playback position")
                .accessibilityValue("\(DeckClock.elapsed(shownHead)) of \(DeckClock.elapsed(content.duration))")
                .accessibilityAdjustableAction { direction in
                    guard content.hasAudio else { return }
                    actions.skip(direction == .increment ? PlaybackHardwareDeck.skipSeconds : -PlaybackHardwareDeck.skipSeconds)
                }
            grip(headAngle)
            hub
            ForEach(placed) { pin in
                if let info = byId[pin.id] {
                    let radius = Self.pinRadius + CGFloat(pin.lane) * Self.laneStep
                    pinView(info)
                        .offset(offset(radius, pin.degrees))
                    DeckLegend(DeckClock.elapsed(info.time), size: 7.5, color: deck.engrave, weight: .semibold)
                        .offset(offset(Self.labelRadius(radius, pin.degrees), pin.degrees))
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: head) { _, _ in
            // The audio has caught up with where the platter was let go.
            if dragTime != nil, !dragMoved { dragTime = nil }
        }
    }

    /// `1.0×`, `1.25×`, `1.5×`.
    static func rateText(_ rate: Float) -> String {
        String(format: (rate * 10).rounded() == rate * 10 ? "%.1f×" : "%.2f×", rate)
    }

    /// Far enough out that a label clears its pin whichever side of the dial it is on.
    static func labelRadius(_ pinRadius: CGFloat, _ degrees: Double) -> CGFloat {
        let a = degrees * .pi / 180
        return pinRadius + 21 + 16 * CGFloat(abs(sin(a))) + 5 * CGFloat(abs(cos(a)))
    }

    private var scrub: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                guard content.hasAudio else { return }
                let centre = CGPoint(x: Self.discRadius, y: Self.discRadius)
                let distance = hypot(value.location.x - centre.x, value.location.y - centre.y)
                // The hub is the play key's, not the platter's.
                if dragTime == nil, distance < Self.hubRadius { return }
                let degrees = RotaryScrubMath.angle(of: value.location, around: centre)
                let moved = hypot(value.translation.width, value.translation.height) > 3
                let next: Double
                if let current = dragTime, dragMoved || moved {
                    // Following the finger round: it never jumps across twelve o'clock.
                    next = RotaryScrubMath.dragTime(toAngle: degrees, from: current, duration: content.duration)
                } else {
                    next = RotaryScrubMath.time(forAngle: degrees, duration: content.duration)
                }
                dragMoved = dragMoved || moved
                dragTime = next
                actions.seek(next, false)
            }
            .onEnded { _ in
                guard let time = dragTime else { return }
                dragMoved = false
                actions.seek(time, true)
                // Held until the audio reports the new time, so the playhead does not flick back.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { dragTime = nil }
            }
    }

    /// The dished finger grip that rides the playhead.
    private func grip(_ degrees: Double) -> some View {
        Circle()
            .fill(LinearGradient(colors: [Color(deckHex: 0x0E0E0F), Color(deckHex: 0x2E2E2F)], startPoint: .top, endPoint: .bottom))
            .frame(width: 19, height: 19)
            .overlay(Circle().strokeBorder(DeckLamp.orange, lineWidth: 1.5))
            .shadow(color: DeckLamp.orange.opacity(0.7), radius: 4)
            .offset(offset(67, degrees))
            .allowsHitTesting(false)
    }

    private var hub: some View {
        Button(action: actions.togglePlay) {
            ZStack {
                Circle().fill(Color.black).frame(width: 84, height: 84)
                Circle()
                    .fill(RadialGradient(colors: [Color.white, Color(deckHex: 0xE6E6E2)], center: .center, startRadius: 6, endRadius: 38))
                    .frame(width: 70, height: 70)
                    .shadow(color: Color.white.opacity(0.3), radius: 10)
                VStack(spacing: 4) {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(DeckLamp.orange)
                    DeckLegend(
                        content.hasAudio ? (playing ? "Playing" : "Paused") : "No audio", size: 8,
                        color: Color(deckHex: 0x1C1C1C), weight: .bold)
                    Text(Self.rateText(rate))
                        .font(.deckMono(8.5))
                        .foregroundStyle(Color(deckHex: 0x6C6C6A))
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(DeckGlyphButtonStyle())
        .disabled(!content.hasAudio)
        .help(content.hasAudio ? (playing ? "Pause" : "Play") : "No audio was kept for this recording")
        .accessibilityLabel(playing ? "Pause" : "Play")
    }

    @ViewBuilder private func pinView(_ pin: PlaybackPin) -> some View {
        let time = DeckClock.elapsed(pin.time)
        switch pin.content {
        case .mark:
            Button { actions.seek(pin.time, true) } label: {
                chip("bookmark.fill", DeckLamp.orange)
            }
            .buttonStyle(DeckGlyphButtonStyle())
            .help("Mark at \(time)")
            .accessibilityLabel("Mark at \(time)")
        case .photo(let photo):
            Button { actions.seek(pin.time, true) } label: {
                AmbientPhotoThumbnail(
                    photo: photo, width: 32, height: 32, cornerRadius: 16, previewImage: photoPreviewImages[photo.id])
                .overlay(Circle().strokeBorder(Color.white, lineWidth: 2))
                .clipShape(Circle())
                .shadow(color: .black.opacity(0.28), radius: 3, y: 2)
                .contentShape(Circle())
            }
            .buttonStyle(DeckGlyphButtonStyle())
            .help("\(photo.kindLabel) from iPhone at \(time)")
            .accessibilityLabel("\(photo.kindLabel) from iPhone at \(time)")
            .contextMenu {
                Button("Open Picture") { actions.openPhoto(photo) }
                Button("Play from Here") { actions.seek(pin.time, true) }
            }
        case .attachment(let attachment):
            Button { actions.seek(pin.time, true) } label: {
                Group {
                    if pin.kind == .photo {
                        AmbientAttachmentThumbnail(
                            attachment: attachment, width: 32, height: 32, cornerRadius: 16, privacy: privacy,
                            previewImage: attachmentPreviewImages[attachment.id])
                        .overlay(Circle().strokeBorder(Color.white, lineWidth: 2))
                        .clipShape(Circle())
                        .shadow(color: .black.opacity(0.28), radius: 3, y: 2)
                    } else {
                        chip(attachment.symbol + (attachment.symbol == "doc.richtext" || attachment.symbol == "doc" ? ".fill" : ""), Color(deckHex: 0x141414))
                    }
                }
                .contentShape(Circle())
            }
            .buttonStyle(DeckGlyphButtonStyle())
            .help("\(attachment.kindLabel) at \(time)")
            .accessibilityLabel("\(attachment.kindLabel) at \(time)")
            .contextMenu {
                Button("Play from Here") { actions.seek(pin.time, true) }
                Divider()
                AmbientAttachmentMenu(attachment: attachment, privacy: privacy) { actions.deleteAttachment(attachment) }
            }
        }
    }

    private func chip(_ symbol: String, _ color: Color) -> some View {
        Circle()
            .fill(Color.white)
            .frame(width: 28, height: 28)
            .overlay(Circle().strokeBorder(Color.black.opacity(0.1), lineWidth: 0.75))
            .overlay(Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(color))
            .shadow(color: .black.opacity(0.22), radius: 3, y: 2)
    }
}

/// The playback inspector as a column: scaled to the room it has, and absent in a window too
/// small for it, where the reader's own player bar does the work.
struct PlaybackDeckColumn: View {
    let layout: DeckLayout
    let style: HardwareDeckStyle
    let content: PlaybackDeckContent
    let actions: PlaybackDeckActions
    let player: MeetingAudioPlayer
    let platterTime: (_ audioTime: Double) -> Double?
    let isThis: Bool
    var privacy: AmbientLocalAttachmentPrivacy = .open
    var photoPreviewImages: [String: NSImage] = [:]
    var attachmentPreviewImages: [String: NSImage] = [:]
    /// Chassis left bare at the top, where the window's traffic lights sit over the column.
    var topInset: CGFloat = 0

    @Environment(\.colorScheme) private var scheme
    @State private var dropTargeted = false

    /// How wide the column is drawn in `layout`, with its seam: nothing when it is not drawn.
    static func width(_ layout: DeckLayout, style: HardwareDeckStyle) -> CGFloat {
        guard case .full(let scale) = layout else { return 0 }
        return style.playbackDesignSize.width * scale + 1.5
    }

    var body: some View {
        if case .full(let scale) = layout {
            let deck = DeckTheme.resolve(style, scheme: scheme)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if topInset > 0 { Rectangle().fill(deck.chassisTop).frame(height: topInset) }
                    DeckScaledColumn(design: style.playbackDesignSize, scale: scale) { _ in
                        PlaybackHardwareDeck(
                            deck: deck, content: content, actions: actions, player: player, clock: player.clock,
                            platterTime: platterTime, isThis: isThis, privacy: privacy,
                            photoPreviewImages: photoPreviewImages, attachmentPreviewImages: attachmentPreviewImages,
                            dropTargeted: dropTargeted)
                    }
                }
                .frame(width: style.playbackDesignSize.width * scale)
                .overlay {
                    if dropTargeted { DeckDropHighlight(label: "Drop to attach at the playhead", radius: 0).padding(6) }
                }
                .onDrop(of: AttachmentDrop.types, isTargeted: $dropTargeted) { providers in
                    AttachmentDrop.handle(providers, attach: actions.attach)
                }
                DeckSeam(deck: deck, vertical: true)
            }
            .animation(.easeOut(duration: 0.15), value: dropTargeted)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(style.title) playback deck")
        }
    }
}

// MARK: - A saved meeting on the platter

/// The playback inspector beside a saved meeting: its transcript as speaker arcs, its marks, the
/// iPhone's photos and what was attached on this Mac as pins, and the meeting's own player.
struct SavedMeetingPlaybackDeck: View {
    @ObservedObject var store: AppStore
    @ObservedObject var attachments: LocalAttachmentsModel
    @ObservedObject var audioPlayer: MeetingAudioPlayer
    let doc: MeetingTranscriptDocument
    let layout: DeckLayout
    let style: HardwareDeckStyle
    var topInset: CGFloat = 0
    /// Scrolls the transcript to the turn at a time on the meeting's clock.
    let onReveal: (Double) -> Void
    let onOpenPhoto: (AmbientSyncedPhoto) -> Void

    private static let subtitleDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE, MMM d · h:mm a"
        return formatter
    }()

    private var isThis: Bool { audioPlayer.sessionId == doc.id }
    private var started: Date? { PageLoading.parseISO8601Date(doc.createdAt) }

    private var duration: Double {
        max(1, isThis ? audioPlayer.duration : 0, doc.metrics.durationSeconds, doc.segments.map(\.end).max() ?? 0)
    }

    private var content: PlaybackDeckContent {
        let duration = duration
        let moments = store.selectedMeetingId == doc.id ? store.selectedMeetingMoments : []
        let photos = store.meetingPhotos(for: doc.id)
        let mine = attachments.meeting(doc.id)
        var order: [String: Int] = [:]
        for seg in doc.segments where order[seg.speakerId] == nil { order[seg.speakerId] = order.count }
        var content = PlaybackDeckContent()
        content.kicker = "Saved meeting"
        content.title = doc.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Meeting" : doc.title
        var parts: [String] = []
        if let started { parts.append(Self.subtitleDate.string(from: started)) }
        parts.append(MeetingFormatting.clock(duration))
        if !order.isEmpty { parts.append("\(order.count) \(order.count == 1 ? "voice" : "voices")") }
        let pinCount = moments.count + photos.count + mine.count
        if pinCount > 0 { parts.append("\(pinCount) \(pinCount == 1 ? "pin" : "pins")") }
        content.subtitle = parts.joined(separator: " · ")
        content.duration = duration
        content.arcs = PlaybackDeckContent.arcs(segments: doc.segments, origin: 0, duration: duration) { seg in
            MeetingSpeakerPalette.color(
                forLabel: doc.resolvedLabel(for: seg.speakerId), fallbackIndex: order[seg.speakerId] ?? 0,
                isYou: seg.speakerId == "YOU", profiles: store.speakerProfiles)
        }
        var pins = moments.map { PlaybackPin(id: "mark-\($0.id)", time: $0.timestampSeconds, content: .mark) }
        pins += photos.compactMap { photo in
            started.map {
                PlaybackPin(id: "photo-\(photo.id)", time: max(0, photo.capturedAt.timeIntervalSince($0)), content: .photo(photo))
            }
        }
        pins += mine.compactMap { attachment in
            let time = attachment.timestampSeconds ?? started.map { max(0, attachment.capturedAt.timeIntervalSince($0)) }
            return time.map { PlaybackPin(id: "file-\(attachment.id)", time: $0, content: .attachment(attachment)) }
        }
        content.pins = pins
        content.hasAudio = !isThis || audioPlayer.isAvailable || audioPlayer.isLoading
        content.marks = moments.count
        return content
    }

    private var actions: PlaybackDeckActions {
        let duration = duration
        let head = isThis ? audioPlayer.currentTime : 0
        let target = AmbientLocalAttachment.Target.meeting(id: doc.id, timestampSeconds: head)
        let landsAt = (started ?? Date()).addingTimeInterval(head)
        var actions = PlaybackDeckActions()
        actions.togglePlay = { audioPlayer.togglePlayPause() }
        actions.seek = { time, commit in
            let t = min(duration, max(0, time))
            audioPlayer.seek(to: t)
            if commit { onReveal(t) }
        }
        actions.skip = { delta in
            audioPlayer.skip(by: delta)
            onReveal(min(duration, max(0, head + delta)))
        }
        actions.mark = {
            // The turn under the playhead, else the one nearest it.
            guard let segment = doc.segments.last(where: { $0.start <= head && !$0.text.isEmpty })
                ?? doc.segments.first(where: { !$0.text.isEmpty })
            else { return }
            let name = doc.resolvedLabel(for: segment.speakerId).trimmingCharacters(in: .whitespacesAndNewlines)
            store.onToggleAmbientTurnBookmark?(
                doc.id, segment.id, segment.start, segment.end, segment.text, name.isEmpty ? [] : [name])
        }
        actions.chooseFiles = { store.chooseFilesToAttach(target: target, capturedAt: landsAt) }
        actions.attach = { urls in attachments.attach(urls: urls, target: target, capturedAt: landsAt) }
        actions.cycleRate = { audioPlayer.cyclePlaybackRate() }
        actions.openPhoto = onOpenPhoto
        actions.deleteAttachment = { attachments.remove($0) }
        return actions
    }

    var body: some View {
        PlaybackDeckColumn(
            layout: layout, style: style, content: content, actions: actions, player: audioPlayer,
            platterTime: { audio in audio }, isThis: isThis, privacy: attachments.privacy,
            photoPreviewImages: store.meetingPhotoPreviewImages, attachmentPreviewImages: attachments.previewImages,
            topInset: topInset)
    }
}
