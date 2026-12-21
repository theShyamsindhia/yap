import SwiftUI
import YapCore

// The head of a live meeting's deck, in each housing: the clock and the microphone's level
// as hardware. `LiveMeetingView` puts the title, the transcript, the attached visuals and
// the transport under it.
//
//   Monolith Disc   the black platter: the sweep is how far into the hour the meeting is,
//                   the outer lamps what the microphone heard, the inner ones where turns
//                   were written down; the hub keeps the clock
//   TE Composer     the clock on black glass beside the level, a grille under it
//   Alabaster       the level round the halo platter, two meters, and the dot-matrix pill
//                   with the clock; the jog dial pauses and resumes

/// The head of the live meeting's deck in the chosen housing.
struct YapLiveMeetingHead: View {
    let deck: YapDeck
    let isPaused: Bool
    /// How many people have spoken. `nil` under Privacy Lock.
    let speakers: Int?
    let route: String
    let isStreaming: Bool
    let isLocked: Bool
    /// When each turn began, in seconds from the meeting's start.
    let turnOffsets: [Double]
    /// The height of the whole page: the head takes its share of it.
    let height: CGFloat
    let onPause: () -> Void

    @EnvironmentObject private var model: YapAppModel
    @ObservedObject private var meter = YapDeckMeter.shared

    var body: some View {
        Group {
            switch deck.style {
            case .monolith: monolith
            case .teComposer: composer
            case .alabaster: alabaster
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("live_meeting_head")
    }

    private var isLive: Bool {
        !isPaused
    }

    private var speakerLine: String {
        guard let speakers else { return "Privacy Lock on" }
        return speakers == 1 ? "1 speaker" : "\(speakers) speakers"
    }

    private func clock(at date: Date) -> String {
        YapEditorialFormat.clock(model.meetingElapsed(at: date) ?? 0)
    }

    // MARK: C · Monolith Disc

    private var monolith: some View {
        let size = min(222, max(150, height * 0.3))
        return VStack(spacing: 0) {
            TimelineView(YapDeckTick.second) { context in
                let elapsed = model.meetingElapsed(at: context.date) ?? 0
                YapDeckMonoPlatter(
                    deck: deck,
                    size: size,
                    // How far into the hour the meeting is: the lit sweep is the meeting so far.
                    sweep: YapDeckHourRing.sweep(at: Date(timeIntervalSince1970: elapsed)),
                    hub: size * 82 / 222,
                    quarters: nil,
                    outer: meter.meeting.buckets,
                    inner: wordsHeard(elapsed: elapsed)
                ) {
                    VStack(spacing: 3) {
                        YapDeckLED(deck: deck, color: isLive ? YapDeckInk.red : YapDeckInk.amber, on: true, size: 5)
                        YapDeckLegend(isLive ? "Rec" : "Paused", size: size > 190 ? 9.5 : 8.5, color: YapDeckInk.keyInkDark, weight: .bold)
                        Text(YapEditorialFormat.clock(elapsed))
                            .font(.deckMono(size > 190 ? 11.5 : 10.5, .medium))
                            .foregroundStyle(Color(hex: 0x4C4C4A))
                    }
                }
            }
            .padding(.top, 2)
            .accessibilityHidden(true)
            HStack(spacing: 0) {
                ringKey("Outer ring · iPhone mic", YapDeckInk.lamp)
                Spacer(minLength: 8)
                ringKey("Inner ring · words heard", YapDeckInk.amber)
            }
            .padding(.horizontal, 22)
            .padding(.top, 8)
            .accessibilityHidden(true)
        }
    }

    /// The inner ring: where in this hour of the meeting a turn was written down.
    private func wordsHeard(elapsed: Double) -> [Double] {
        guard !isLocked else { return [] }
        var lamps = YapDeckHourRing(lamps: 72)
        let lap = (elapsed / 3_600).rounded(.down) * 3_600
        for offset in turnOffsets where offset >= lap && offset <= elapsed {
            lamps.record(level: 1, at: Date(timeIntervalSince1970: offset))
        }
        return lamps.buckets
    }

    private func ringKey(_ text: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            YapDeckLED(deck: deck, color: color, on: true, size: 4.5)
            YapDeckLegend(text, size: 8.5, color: deck.engrave)
        }
    }

    // MARK: A · TE Composer

    private var composer: some View {
        let screen = min(168, max(128, height * 0.23))
        return VStack(spacing: 0) {
            YapDeckOLED(radius: 18) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        YapDeckLED(deck: deck, color: isLive ? YapDeckInk.orange : YapDeckInk.amber, on: true, size: 5)
                        YapDeckLegend(isLive ? "Rec · Meeting" : "Paused · Meeting", size: 9.5, color: YapDeckInk.orange, weight: .semibold)
                        Spacer(minLength: 6)
                        YapDeckLegend(isStreaming ? "Streaming to Mac" : "iPhone mic", size: 8.5, color: Color.white.opacity(0.55))
                    }
                    HStack(alignment: .center, spacing: 16) {
                        TimelineView(YapDeckTick.second) { context in
                            Text(clock(at: context.date))
                                .font(.system(size: screen > 150 ? 56 : 44, weight: .light).monospacedDigit())
                                .foregroundStyle(YapDeckInk.glass)
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .layoutPriority(1)
                        YapDeckLevelBars(levels: isLive ? meter.history.levels : [], color: YapDeckInk.glass, barWidth: 2.5, gap: 2.5)
                            .frame(height: screen > 150 ? 46 : 36)
                            .frame(minWidth: 60)
                    }
                    .padding(.top, 6)
                    Spacer(minLength: 0)
                    HStack(spacing: 13) {
                        Image(systemName: "mic.fill")
                            .foregroundStyle(isLive ? YapDeckInk.orange : Color.white.opacity(0.25))
                        Image(systemName: isStreaming ? "macbook.and.iphone" : "iphone")
                            .foregroundStyle(YapDeckInk.orange)
                        Image(systemName: "lock.shield.fill")
                            .foregroundStyle(isLocked ? YapDeckInk.orange : Color.white.opacity(0.25))
                        Spacer(minLength: 6)
                        YapDeckLegend(speakerLine, size: 8, color: Color.white.opacity(0.55))
                    }
                    .font(.system(size: 12, weight: .semibold))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
            }
            .frame(height: screen)
            .padding(.horizontal, 14)
            .padding(.top, 2)
            .accessibilityHidden(true)
            HStack(spacing: 7) {
                YapDeckScrew(deck: deck)
                YapDeckLED(deck: deck, color: YapDeckInk.orange, on: isLive).padding(.leading, 4)
                YapDeckLED(deck: deck, color: YapDeckInk.amber, on: isPaused)
                YapDeckLED(deck: deck, color: YapDeckInk.green, on: isStreaming)
                Spacer(minLength: 8)
                YapDeckLegend("Yap Meeting Recorder", size: 9, color: deck.engrave)
                YapDeckScrew(deck: deck)
            }
            .padding(.horizontal, 18)
            .padding(.top, 9)
            .accessibilityHidden(true)
            YapDeckGrille(deck: deck)
                .frame(height: height > 620 ? 18 : 12)
                .padding(.horizontal, 18)
                .padding(.top, 8)
        }
    }

    // MARK: B · Alabaster

    private var alabaster: some View {
        let disc = min(138, max(104, height * 0.19))
        return VStack(spacing: 0) {
            HStack(spacing: 14) {
                YapDeckHaloDisc(
                    deck: deck, size: disc, label: nil,
                    levels: isLive ? meter.history.bars(112) : [],
                    isLive: isLive
                ) {
                    YapDeckHaloPin()
                }
                VStack(alignment: .leading, spacing: 11) {
                    YapDeckLiveSlit(
                        deck: deck, label: isLive ? "Rec" : "Paused",
                        model: isStreaming ? "Yap Meeting · Mac" : "Yap Meeting · On device",
                        lit: isLive
                    )
                    YapDeckSegmentMeter(deck: deck, name: "iPhone mic", symbol: "iphone", level: isLive ? meter.level : 0, segments: 12)
                    YapDeckSegmentMeter(deck: deck, name: "Peak", symbol: "waveform", level: isLive ? meter.peak : 0, segments: 12)
                    YapDeckLegend(speakerLine, size: 8.5, color: deck.engrave)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 2)
            .accessibilityHidden(true)
            TimelineView(YapDeckTick.second) { context in
                YapDeckPillAndDial(text: "\(isLive ? "REC" : "PAUSE") · \(clock(at: context.date))", pitch: 2.9, lamp: isLive ? YapDeckInk.red : nil) {
                    Button {
                        YapHaptics.light()
                        onPause()
                    } label: {
                        YapDeckJogDial(size: 62, symbol: isPaused ? "play.fill" : "pause.fill")
                    }
                    .buttonStyle(YapDeckPressStyle())
                    // The Pause key of the transport says the same to VoiceOver, once.
                    .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 8)
        }
    }
}

/// What is left of the head while the keyboard is up: the lamp, the clock and the level.
struct YapLiveMeetingCompactHead: View {
    let deck: YapDeck
    let isPaused: Bool

    @EnvironmentObject private var model: YapAppModel
    @ObservedObject private var meter = YapDeckMeter.shared

    var body: some View {
        YapDeckOLED(radius: 10) {
            HStack(spacing: 9) {
                YapDeckLED(deck: deck, color: isPaused ? YapDeckInk.amber : YapDeckInk.red, on: true, size: 5)
                TimelineView(YapDeckTick.second) { context in
                    YapDeckLegend(
                        "\(isPaused ? "Paused" : "Rec") \(YapEditorialFormat.clock(model.meetingElapsed(at: context.date) ?? 0))",
                        size: 10, color: YapDeckInk.glass, weight: .semibold
                    )
                }
                YapDeckLevelBars(levels: isPaused ? [] : meter.history.levels, color: YapDeckInk.glass, barWidth: 2, gap: 2)
                    .frame(height: 16)
            }
            .padding(.horizontal, 14)
            .frame(maxHeight: .infinity)
        }
        .frame(height: 38)
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .accessibilityHidden(true)
    }
}

/// A photo or a clip in the live meeting's strip: its picture over what it is and when.
/// The one just taken is outlined and lit.
struct YapLiveMeetingVisualTile: View {
    let deck: YapDeck
    let moment: YapVisualMoment
    /// `12:04`: how far into the meeting it was taken.
    let stamp: String
    let isFresh: Bool

    /// Lit as new for this long after it was taken.
    static let freshFor: TimeInterval = 90

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            let lit = isFresh && context.date.timeIntervalSince(moment.capturedAt) < Self.freshFor
            VStack(alignment: .leading, spacing: 5) {
                YapDeckVisualThumb(moment: moment, width: 112, height: 58, radius: 7)
                    .overlay {
                        if lit {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(YapDeckInk.orange, lineWidth: 1.5)
                        }
                    }
                HStack(spacing: 4) {
                    if lit {
                        YapDeckLED(deck: deck, color: YapDeckInk.orange, on: true, size: 4)
                    } else {
                        Image(systemName: moment.isVideo ? "video.fill" : "camera.fill")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(deck.engrave)
                    }
                    YapDeckLegend(
                        "\(moment.displayLabel) \(stamp)", size: 7.5,
                        color: lit ? (deck.dark ? YapDeckInk.orange : YapDeckInk.orangeDeep) : deck.engrave, fitted: true
                    )
                }
                .frame(width: 112, alignment: .leading)
            }
        }
    }
}
