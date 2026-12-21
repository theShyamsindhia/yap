import SwiftUI
import UIKit
import YapCore

// A saved conversation's deck: a scrub platter with the conversation once round it, its
// marks, photos and clips pinned to the rim where they were, the timecode, the turn under
// the playhead, and Play, 15s back, Mark and Share.
//
//   Monolith Disc   the black platter, lit as far as the playhead; the timecode on a
//                   dot-matrix pill between −15 and +15
//   TE Composer     the timecode on black glass over the level of the whole conversation;
//                   the slate wheel with who spoke when round it
//   Alabaster       the white scrub wheel, dark up to the playhead; the timecode pill and
//                   the jog dial, which plays and pauses
//
// Going round the platter with a finger moves the playhead through the conversation, and
// a touch on it moves the playhead there. A pin moves it to what it stands for.
//
// A meeting whose audio was kept plays it. One with none still has a playhead: Play moves
// it through the transcript at the speed it was said, and the deck says "Text only".

// MARK: - What a Deck Shows

/// A saved conversation as its deck draws it.
struct YapPlaybackDeckData {
    /// One turn at its place in the conversation.
    struct Line: Identifiable {
        let id: UUID
        let speaker: String
        let text: String
        let start: Double
        let tint: YapSpeakerTint
    }

    var timeline: YapPlaybackTimeline
    var lines: [Line]
    var pins: [YapDeckPin]
    var markCount: Int
    /// How much was said in each of 120 parts of the conversation.
    var density: [Double]
    /// When it began: what every offset is counted from.
    var start: Date

    init(entry: YapMeetingLibraryEntry, tints: [String: YapSpeakerTint], visuals: [YapVisualMoment], marks: [YapMomentBookmark]) {
        let start = entry.session?.startedAt ?? entry.turns.first?.timestamp ?? entry.startedAt
        self.start = start
        lines = entry.turns.map { turn in
            Line(
                id: turn.id, speaker: turn.speaker, text: turn.text,
                start: max(0, turn.timestamp.timeIntervalSince(start)),
                tint: YapSpeakerPalette.tint(for: turn.speaker, in: tints)
            )
        }
        var pins = marks.map { mark in
            YapDeckPin(id: "mark-\(mark.id.uuidString)", time: max(0, mark.timestamp.timeIntervalSince(start)), kind: .mark)
        }
        pins += visuals.map { moment in
            YapDeckPin(id: "visual-\(moment.id.uuidString)", time: max(0, moment.capturedAt.timeIntervalSince(start)), kind: .visual(moment))
        }
        self.pins = pins
        markCount = marks.count
        timeline = YapPlaybackTimeline(
            duration: entry.durationSeconds,
            turns: lines.map { (offset: $0.start, words: $0.text.split(whereSeparator: \.isWhitespace).count) },
            others: pins.map(\.time)
        )
        density = timeline.density(buckets: 120)
    }

    /// Who spoke when, as arcs round the slate wheel.
    var voices: [YapDeckVoiceArc] {
        zip(lines, timeline.turns).map { line, turn in
            YapDeckVoiceArc(
                from: YapPlaybackScrub.angle(forTime: turn.start, duration: timeline.span),
                to: YapPlaybackScrub.angle(forTime: turn.end, duration: timeline.span),
                color: line.tint.fill.color
            )
        }
    }

    /// The photo or clip pinned at or after `position`, within the next two minutes.
    func visual(after position: Double) -> (moment: YapVisualMoment, time: Double)? {
        let coming = pins.compactMap { pin -> (YapVisualMoment, Double)? in
            guard case .visual(let moment) = pin.kind, pin.time >= position - 5, pin.time <= position + 120 else { return nil }
            return (moment, pin.time)
        }
        return coming.min { $0.1 < $1.1 }.map { (moment: $0.0, time: $0.1) }
    }
}

struct YapPlaybackDeckActions {
    var openVisual: (YapVisualMoment) -> Void
    /// Mark the place the playhead is at. `nil` when this conversation cannot be marked.
    var mark: ((Double) -> Void)?
    /// What Share sends. `nil` when there is nothing to send.
    var shareText: String?
    /// The turn under the playhead changed while it was moving.
    var activeTurn: (UUID?) -> Void
}

// MARK: - Deck

/// The playback deck in the chosen housing. `header` is the conversation's title block,
/// drawn at the top of the chassis.
struct YapPlaybackDeckView<Header: View>: View {
    let deck: YapDeck
    let data: YapPlaybackDeckData
    @ObservedObject var playback: YapMeetingPlayback
    let actions: YapPlaybackDeckActions
    /// The width the deck has: the platter is drawn smaller on a narrower iPhone.
    let width: CGFloat
    @ViewBuilder var header: Header

    @State private var isSharing = false

    var body: some View {
        let active = data.timeline.activeIndex(at: playback.position)
        VStack(spacing: 0) {
            header
            switch deck.style {
            case .monolith: monolith(active)
            case .teComposer: composer(active)
            case .alabaster: alabaster(active)
            }
        }
        .frame(maxWidth: .infinity)
        .background {
            if deck.style == .alabaster {
                ZStack(alignment: .top) {
                    deck.chassis
                    YapDeckAlabasterPanel().padding(.top, 250)
                }
            } else {
                deck.chassis
            }
        }
        .yapDeckSurface(deck)
        .onChange(of: active) { _, index in
            actions.activeTurn(index.map { data.lines[$0].id })
        }
        .sheet(isPresented: $isSharing) {
            YapActivitySheet(items: [actions.shareText ?? ""])
                .presentationDetents([.medium, .large])
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback_deck")
    }

    // MARK: Pieces

    /// How much smaller than drawn the platter is: it never runs off a narrow screen.
    private func scale(for radius: CGFloat) -> CGFloat {
        min(1, (width - 16) / (2 * radius + 76))
    }

    private var timecode: String {
        "\(YapCameraReadout.clock(playback.position)) / \(YapCameraReadout.clock(playback.duration))"
    }

    private func scrub(_ seconds: Double, _ isDragging: Bool) {
        playback.seek(to: seconds)
    }

    /// The platter with its pins standing off it, in a box no taller than the pins need.
    private func pinned<Platter: View>(radius: CGFloat, @ViewBuilder _ platter: () -> Platter) -> some View {
        ZStack {
            platter()
            YapDeckPinRing(deck: deck, radius: radius, pins: data.pins, duration: playback.duration) { pin in
                playback.seek(to: pin.time)
            }
        }
        // The pins stand 24 out from the rim and are 28 across: none reaches out of the box.
        .frame(height: 2 * radius + 80)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback_platter")
    }

    /// What VoiceOver is told about the platter, and how it moves the playhead.
    private func scrubbable<Platter: View>(_ platter: Platter) -> some View {
        platter
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Playback position")
            .accessibilityValue("\(YapCameraReadout.clock(playback.position)) of \(YapCameraReadout.clock(playback.duration))")
            .accessibilityAdjustableAction { direction in
                playback.skip(direction == .increment ? 15 : -15)
            }
            .accessibilityIdentifier("playback_scrubber")
    }

    private func playButton<Label: View>(diameter: CGFloat, @ViewBuilder label: () -> Label) -> some View {
        Button {
            YapHaptics.light()
            playback.toggle()
        } label: {
            label()
                .frame(width: diameter, height: diameter)
                .contentShape(Circle())
        }
        .buttonStyle(YapDeckPressStyle())
        .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
        .accessibilityIdentifier("playback_hub_button")
    }

    /// Play, 15s, Mark, Share: the same four on every housing.
    private var keys: [YapDeckKey] {
        [
            YapDeckKey(
                id: "playback_play_button",
                label: playback.isPlaying ? "Pause" : "Play",
                symbol: playback.isPlaying ? "pause.fill" : "play.fill",
                tone: .orange,
                lampOn: playback.isPlaying,
                sub: playback.hasAudio ? "Audio" : "Text only",
                isEnabled: playback.duration > 0,
                accessibilityLabel: playback.isPlaying ? "Pause" : "Play",
                accessibilityHint: playback.hasAudio ? "" : "No audio was kept for this conversation: Play moves through the transcript",
                action: { playback.toggle() }
            ),
            YapDeckKey(
                id: "playback_back_button",
                label: "−15s",
                symbol: "gobackward.15",
                lamp: YapDeckInk.amber,
                sub: "Back",
                isEnabled: playback.duration > 0,
                accessibilityLabel: "Back 15 Seconds",
                action: { playback.skip(-15) }
            ),
            YapDeckKey(
                id: "playback_mark_button",
                label: "Mark",
                symbol: data.markCount > 0 ? "bookmark.fill" : "bookmark",
                tone: deck.style == .teComposer ? .ivory : .plain,
                lamp: YapDeckInk.amber,
                lampOn: data.markCount > 0,
                sub: data.markCount == 0 ? "None yet" : (data.markCount == 1 ? "1 mark" : "\(data.markCount) marks"),
                isEnabled: actions.mark != nil,
                accessibilityLabel: "Mark This Place",
                action: { actions.mark?(playback.position) }
            ),
            YapDeckKey(
                id: "playback_share_button",
                label: "Share",
                symbol: "square.and.arrow.up",
                lamp: YapDeckInk.green,
                sub: "Text",
                isEnabled: actions.shareText != nil,
                accessibilityLabel: "Share",
                action: { isSharing = true }
            )
        ]
    }

    // MARK: The Turn Under the Playhead

    /// The turn before the playhead, the one under it, the photo pinned next, and the turn
    /// after. A turn that is not the one under the playhead moves it there when pressed.
    @ViewBuilder
    private func transcript(_ active: Int?) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if data.lines.isEmpty {
                Text("This conversation's transcript is not on this iPhone. Its marks and photos are round the platter.")
                    .font(.yap(14, relativeTo: .subheadline, limit: 1.25))
                    .foregroundStyle(deck.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
            } else {
                if let active, active > 0 {
                    turnButton(data.lines[active - 1])
                }
                if let active {
                    activeTurn(data.lines[active])
                }
                let next = (active ?? -1) + 1
                let coming = data.visual(after: playback.position)
                let nextLine = next < data.lines.count ? data.lines[next] : nil
                // In the order they happened: a photo taken after the next turn is under it.
                let turnIsFirst = (nextLine?.start ?? .infinity) < (coming?.time ?? 0)
                if turnIsFirst, let nextLine {
                    turnButton(nextLine)
                }
                if let coming {
                    HStack(alignment: .top, spacing: 8) {
                        YapDeckTimeStamp(deck: deck, time: YapCameraReadout.clock(coming.time)).padding(.top, 5)
                        Button {
                            actions.openVisual(coming.moment)
                        } label: {
                            YapDeckVisualCard(
                                deck: deck, moment: coming.moment,
                                detail: coming.moment.trimmedCaption
                                    ?? coming.moment.trimmedOCRText.map { YapVisualOCRText.preview($0, lines: 1, limit: 60) }
                                    ?? "Taken \(coming.moment.capturedAt.formatted(date: .omitted, time: .shortened))",
                                status: "Pinned \(YapCameraReadout.clock(coming.time))",
                                statusColor: YapDeckInk.orange
                            )
                        }
                        .buttonStyle(YapDeckPressStyle())
                        .accessibilityLabel("\(coming.moment.displayLabel) at \(YapCameraReadout.clock(coming.time))")
                        .accessibilityIdentifier("playback_visual_card")
                    }
                    .padding(.leading, 10)
                }
                if !turnIsFirst, let nextLine {
                    turnButton(nextLine)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback_transcript")
    }

    private func turnButton(_ line: YapPlaybackDeckData.Line) -> some View {
        Button {
            YapHaptics.light()
            playback.seek(to: line.start)
        } label: {
            YapDeckTurnRow(
                deck: deck, time: YapCameraReadout.clock(line.start), name: line.speaker,
                nameColor: deck.voice(line.tint), text: line.text, dim: true, lineLimit: 4
            )
            .padding(.horizontal, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Moves the playhead here")
    }

    /// The turn under the playhead, set apart from the ones around it.
    private func activeTurn(_ line: YapPlaybackDeckData.Line) -> some View {
        YapDeckTurnRow(
            deck: deck, time: YapCameraReadout.clock(line.start), name: line.speaker,
            nameColor: deck.voice(line.tint), text: line.text
        )
        .padding(.vertical, 9)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(YapDeckInk.orange.opacity(deck.dark ? 0.14 : 0.1))
        )
        .overlay(alignment: .leading) {
            Capsule().fill(YapDeckInk.orange).frame(width: 2.5).padding(.vertical, 8).padding(.leading, 3)
        }
        .accessibilityIdentifier("playback_active_turn")
    }

    // MARK: C · Monolith Disc

    private func monolith(_ active: Int?) -> some View {
        let k = scale(for: 98)
        let size = 196 * k
        let hub = 78 * k
        return VStack(spacing: 0) {
            pinned(radius: 98 * k) {
                scrubbable(
                    YapDeckMonoPlatter(
                        deck: deck, size: size, sweep: playback.progress * 360, hub: hub, quarters: nil,
                        // The outer lamps are where there was talk; the inner ones are lit
                        // all the way round when there is audio to play.
                        outer: data.density,
                        inner: playback.hasAudio ? Array(repeating: 1, count: 72) : [],
                        showsAhead: true
                    ) {
                        EmptyView()
                    }
                    .yapDeckScrubSurface(size: size, hubRadius: hub / 2 + 9, progress: playback.progress, duration: playback.duration, onScrub: scrub)
                )
                .overlay {
                    playButton(diameter: hub) {
                        VStack(spacing: 3) {
                            Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(YapDeckInk.orange)
                            YapDeckLegend(playback.isPlaying ? "Playing" : "Paused", size: 8.5, color: YapDeckInk.keyInkDark, weight: .bold)
                            YapDeckLegend(playback.hasAudio ? "Audio" : "Text", size: 7.5, color: Color(hex: 0x6C6C6A))
                        }
                    }
                }
            }
            HStack(spacing: 4) {
                skipButton(-15)
                YapDeckMatrixPill(text: timecode, pitch: 2.6, width: min(232, width - 150), height: 46)
                    .accessibilityIdentifier("playback_timecode")
                skipButton(15)
            }
            .padding(.top, 2)
            .padding(.bottom, 13)
            YapDeckSeam(deck: deck)
            // Over the transcript, not under it: a longer turn must not move the key a
            // finger is on its way to.
            YapDeckKeyRow(deck: deck, keys: keys)
                .padding(.top, 12)
                .padding(.bottom, 12)
            YapDeckSeam(deck: deck)
            transcript(active)
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .background(deck.panel)
            YapDeckSeam(deck: deck)
        }
    }

    private func skipButton(_ seconds: Double) -> some View {
        Button {
            YapHaptics.light()
            playback.skip(seconds)
        } label: {
            YapDeckLegend(seconds < 0 ? "−15" : "+15", size: 9, color: deck.engrave, weight: .semibold)
                .frame(width: 44, height: 46)
                .contentShape(Rectangle())
        }
        .buttonStyle(YapDeckPressStyle())
        .disabled(playback.duration <= 0)
        .accessibilityLabel(seconds < 0 ? "Back 15 Seconds" : "Forward 15 Seconds")
        .accessibilityIdentifier(seconds < 0 ? "playback_skip_back" : "playback_skip_forward")
    }

    // MARK: A · TE Composer

    private func composer(_ active: Int?) -> some View {
        let k = scale(for: 86)
        let size = 172 * k
        return VStack(spacing: 0) {
            YapDeckOLED(radius: 18) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Image(systemName: playback.isPlaying ? "play.fill" : "pause.fill")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(YapDeckInk.orange)
                        YapDeckLegend(playback.isPlaying ? "Play · Saved" : "Paused · Saved", size: 9.5, color: YapDeckInk.orange, weight: .semibold)
                        Spacer(minLength: 6)
                        YapDeckLegend(
                            "\(data.pins.count == 1 ? "1 pin" : "\(data.pins.count) pins") · \(playback.hasAudio ? "Audio" : "Text only")",
                            size: 8.5, color: Color.white.opacity(0.55)
                        )
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(YapCameraReadout.clock(playback.position))
                            .font(.system(size: 40, weight: .light).monospacedDigit())
                            .foregroundStyle(YapDeckInk.glass)
                        Text("/ \(YapCameraReadout.clock(playback.duration))")
                            .font(.system(size: 19, weight: .light).monospacedDigit())
                            .foregroundStyle(Color.white.opacity(0.5))
                        Spacer(minLength: 0)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 3)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("playback_timecode")
                    Spacer(minLength: 0)
                    YapDeckLevelBars(
                        levels: data.density, color: YapDeckInk.glass, dim: Color.white.opacity(0.24),
                        barWidth: 2.5, gap: 2.5, played: playback.progress
                    )
                    .frame(height: 24)
                    .overlay(alignment: .leading) {
                        GeometryReader { geo in
                            Rectangle().fill(YapDeckInk.orange).frame(width: 2, height: geo.size.height + 8)
                                .offset(x: geo.size.width * playback.progress, y: -4)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
            }
            .frame(height: 122)
            .padding(.horizontal, 14)
            .padding(.top, 6)
            HStack(spacing: 7) {
                YapDeckScrew(deck: deck)
                YapDeckLED(deck: deck, color: YapDeckInk.orange, on: playback.isPlaying).padding(.leading, 4)
                YapDeckLED(deck: deck, color: YapDeckInk.amber, on: data.markCount > 0)
                YapDeckLED(deck: deck, color: YapDeckInk.green, on: playback.hasAudio)
                Spacer(minLength: 8)
                YapDeckLegend("Yap Playback", size: 9, color: deck.engrave)
                YapDeckScrew(deck: deck)
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .accessibilityHidden(true)
            pinned(radius: 86 * k) {
                scrubbable(
                    YapDeckSlatePlatter(deck: deck, size: size, progress: playback.progress, voices: data.voices) {
                        EmptyView()
                    }
                    .yapDeckScrubSurface(size: size, hubRadius: size * 0.17 + 6, progress: playback.progress, duration: playback.duration, onScrub: scrub)
                )
                .overlay {
                    playButton(diameter: size * 0.3 + 8) {
                        ZStack {
                            YapDeckKnob(deck: deck, tone: .ivory, size: size * 0.3, angle: playback.progress * 360)
                            Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: size * 0.058, weight: .bold))
                                .foregroundStyle(YapDeckInk.keyInkDark)
                        }
                    }
                }
            }
            .padding(.top, 2)
            YapDeckSeam(deck: deck)
            YapDeckKeyRow(deck: deck, keys: keys)
                .padding(.top, 10)
                .padding(.bottom, 12)
            YapDeckSeam(deck: deck)
            transcript(active)
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .background(deck.panel)
            YapDeckSeam(deck: deck)
        }
    }

    // MARK: B · Alabaster

    private func alabaster(_ active: Int?) -> some View {
        let k = scale(for: 94)
        let size = 221 * k
        let hub = size * 92 / 296
        return VStack(spacing: 0) {
            pinned(radius: 94 * k) {
                scrubbable(
                    YapDeckHaloDisc(deck: deck, size: size, label: nil, levels: data.density, progress: playback.progress) {
                        EmptyView()
                    }
                    .yapDeckScrubSurface(size: size, hubRadius: hub / 2 + 6, progress: playback.progress, duration: playback.duration, onScrub: scrub)
                )
                .overlay {
                    playButton(diameter: hub) {
                        YapDeckHaloHub(diameter: hub) {
                            VStack(spacing: 4) {
                                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(YapDeckInk.orange)
                                YapDeckLegend(playback.isPlaying ? "Playing" : "Paused", size: 8.5, color: deck.ink, weight: .bold)
                                YapDeckLegend(playback.hasAudio ? "Audio" : "Text", size: 7.5, color: deck.ink3)
                            }
                        }
                    }
                }
            }
            YapDeckPillAndDial(text: timecode, pitch: 2.7) {
                Button {
                    YapHaptics.light()
                    playback.toggle()
                } label: {
                    YapDeckJogDial(size: 62, symbol: playback.isPlaying ? "pause.fill" : "play.fill")
                }
                .buttonStyle(YapDeckPressStyle())
                // The Play key and the hub say the same to VoiceOver.
                .accessibilityHidden(true)
            }
            .padding(.horizontal, 22)
            .padding(.top, 4)
            .accessibilityIdentifier("playback_timecode")
            YapDeckKeyRow(deck: deck, keys: keys)
                .padding(.top, 14)
            transcript(active)
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }
}

// MARK: - Share

/// The system's share sheet, for a deck's Share key.
struct YapActivitySheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
