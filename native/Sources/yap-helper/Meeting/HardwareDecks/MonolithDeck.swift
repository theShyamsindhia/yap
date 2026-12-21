import SwiftUI

// MARK: - Monolith Disc (the default): a black disc that keeps the hour

/// The black disc deck beside the Ambient timeline: a recessed platter that keeps the hour, a
/// white hub that says what Ambient is doing, two lamp rings, four round keys and a screen line.
struct MonolithAmbientDeck: View {
    let deck: DeckTheme
    let content: AmbientDeckContent
    let actions: AmbientDeckActions
    @ObservedObject var feed: DeckLevelFeed
    var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                DeckLegend("Yap Ambient", size: 8.5, color: deck.engrave, weight: .semibold)
                Spacer()
                DeckLegend("One turn · 60 minutes", size: 8.5, color: deck.engrave)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)

            DeckTicking(previewNow: content.previewNow, live: content.isLive, every: 5) { now in
                MonolithPlatter(deck: deck, content: content, now: now)
            }
            .frame(width: 348, height: 348)
            .padding(.top, 12)

            HStack(spacing: 0) {
                ringKey("Outer ring · Mac mic", Color(deckHex: 0xF2F2EE), on: content.isLive)
                Spacer()
                ringKey(
                    "Inner ring · \(content.phoneName == nil ? "iPhone" : "iPhone synced")", DeckLamp.amber,
                    on: content.phoneName != nil)
            }
            .padding(.horizontal, 22)
            .padding(.top, 12)
            .padding(.bottom, 16)

            DeckSeam(deck: deck)

            HStack(spacing: 0) {
                DeckRoundKey(
                    deck: deck, label: "Snap", symbol: "camera", led: DeckLamp.orange, ledOn: false,
                    help: "Open Quick Capture: camera, screen region, files (⌥⌘C)", action: actions.snap)
                Spacer(minLength: 0)
                DeckRoundKey(
                    deck: deck, label: "Drop", symbol: "tray.and.arrow.down", led: DeckLamp.green,
                    ledOn: dropTargeted || content.attachmentsToday > 0,
                    help: "Attach files to the timeline. You can also drop them on the deck", action: actions.chooseFiles)
                Spacer(minLength: 0)
                DeckRoundKey(
                    deck: deck, label: "Mark", symbol: "bookmark", led: DeckLamp.amber, ledOn: content.marksToday > 0,
                    help: "Save what was just heard and keep its audio", enabled: content.isLive, action: actions.mark)
                Spacer(minLength: 0)
                DeckRoundKey(
                    deck: deck, label: "Meeting", symbol: "record.circle", led: DeckLamp.orange,
                    ledOn: content.isRecordingMeeting,
                    help: content.isRecordingMeeting ? "Open the meeting being recorded" : "Start recording a meeting",
                    action: actions.meeting)
            }
            .padding(.horizontal, 34)
            .padding(.top, 18)

            Spacer(minLength: 12)

            DeckOLED(radius: 9) {
                HStack(spacing: 10) {
                    DeckLiveLine(content: content)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    DeckLiveBars(feed: feed, live: content.isLive)
                        .frame(width: 96, height: 20)
                }
                .padding(.horizontal, 14)
                .frame(maxHeight: .infinity)
            }
            .frame(height: 50)
            .padding(.horizontal, 20)

            Spacer(minLength: 12)

            DeckSeam(deck: deck)
            HStack {
                DeckTicking(previewNow: content.previewNow, live: content.isLive) { now in
                    DeckLegend(
                        "Session \(content.listeningSince == nil ? "--:--" : DeckClock.elapsed(content.elapsed(at: now)))",
                        size: 8, color: deck.engrave)
                }
                Spacer()
                DeckLegend(content.statsLabel, size: 8, color: deck.engrave)
                Spacer()
                DeckLegend("On this Mac", size: 8, color: deck.engrave)
            }
            .padding(.horizontal, 20)
            .frame(height: 34)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(deck.chassis)
    }

    private func ringKey(_ text: String, _ color: Color, on: Bool) -> some View {
        HStack(spacing: 6) {
            // On its own black pocket, so an ivory lamp reads on a silver chassis too.
            DeckLED(deck: .monolithDark, color: color, on: on, size: 4.5)
                .frame(width: 9, height: 9)
                .background(Circle().fill(Color.black.opacity(deck.dark ? 0 : 0.85)))
            DeckLegend(text, size: 8, color: deck.engrave)
        }
    }
}

/// The platter reads as a clock face for the hour: the lit sweep is how long Ambient has been
/// listening this turn. The outer lamp ring is lit where this Mac's microphone heard speech,
/// the inner one where the paired iPhone sent something. The disc is black in both appearances.
struct MonolithPlatter: View {
    let deck: DeckTheme
    let content: AmbientDeckContent
    let now: Date
    /// Drawn at this size; every radius below is for 348.
    static let size: CGFloat = 348
    static let outerLamps = 90
    static let innerLamps = 72

    private var elapsed: Double { content.elapsed(at: now) }
    private var sweep: Double { content.listeningSince == nil ? 0 : HourPlatterMath.sweep(elapsed: elapsed) }
    private let legend = Color(deckHex: 0x8E8E8C)

    var body: some View {
        let turnStart = content.listeningSince.map { HourPlatterMath.turnStart(listeningSince: $0, now: now) }
        let outer = turnStart.map {
            HourPlatterMath.litLamps(count: Self.outerLamps, turnStart: $0, now: now, spans: content.micSpans)
        } ?? []
        let inner = turnStart.map {
            HourPlatterMath.litLamps(
                count: Self.innerLamps, turnStart: $0, now: now, spans: content.phoneTimes.map { $0...$0 })
        } ?? []
        let sweep = sweep
        ZStack {
            Circle().fill(Color.black)
                .overlay(
                    Circle().strokeBorder(
                        LinearGradient(
                            colors: [Color.black, Color.white.opacity(deck.dark ? 0.14 : 0.5)],
                            startPoint: .top, endPoint: .bottom),
                        lineWidth: 1.25)
                )
                .shadow(color: .black.opacity(deck.dark ? 0 : 0.28), radius: 10, y: 6)
            Circle()
                .fill(LinearGradient(colors: [Color(deckHex: 0x29292A), Color(deckHex: 0x1B1B1C)], startPoint: .top, endPoint: .bottom))
                .padding(5)
                .overlay(
                    Circle()
                        .strokeBorder(
                            LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0.02)], startPoint: .top, endPoint: .bottom),
                            lineWidth: 1)
                        .padding(5)
                )
            Canvas { ctx, size in
                let dial = DeckDial(ctx: ctx, centre: CGPoint(x: size.width / 2, y: size.height / 2))
                let seam = Color.black.opacity(0.75)
                for a in [62.0, 298] {
                    dial.tick(a, from: 66, to: 168, seam, width: 1)
                    dial.tick(a + 0.35, from: 66, to: 168, Color.white.opacity(0.05), width: 0.5)
                }
                dial.tick(180, from: 66, to: 96, seam, width: 1)
                dial.arc(radius: 96, from: 0, to: 360, seam, width: 1)
                for i in 0..<120 {
                    let a = Double(i) * 3
                    let major = i % 10 == 0
                    let heard = content.listeningSince != nil && a <= sweep
                    dial.tick(
                        a, from: major ? 150 : 155, to: 162,
                        Color.white.opacity(heard ? (major ? 0.9 : 0.55) : (major ? 0.3 : 0.16)), width: major ? 1.4 : 1)
                }
                if content.listeningSince != nil {
                    dial.tick(sweep, from: 144, to: 165, DeckLamp.orange, width: 2)
                }
                for i in 0..<Self.outerLamps {
                    let on = i < outer.count && outer[i]
                    dial.dot(
                        Double(i) * 360 / Double(Self.outerLamps), radius: 136, size: 2.6,
                        on ? Color(deckHex: 0xF2F2EE) : Color.white.opacity(0.1))
                }
                for i in 0..<Self.innerLamps {
                    let on = i < inner.count && inner[i]
                    dial.dot(
                        Double(i) * 360 / Double(Self.innerLamps), radius: 124, size: 2.6,
                        on ? DeckLamp.amber : Color.white.opacity(0.1))
                }
            }
            ForEach(Array(["00", "15", "30", "45"].enumerated()), id: \.offset) { i, label in
                Text(label)
                    .font(.deckMono(7.5))
                    .foregroundStyle(legend)
                    .offset(x: [0.0, 110, 0, -110][i], y: [-110.0, 0, 110, 0][i])
            }
            DeckArcText(text: "Always-on · private to this Mac", radius: 80, centre: 0, step: 3.0, size: 6.5, color: legend)
            hub
        }
        .frame(width: Self.size, height: Self.size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Ambient \(content.statusLabel)")
        .accessibilityValue(content.listeningSince == nil ? "" : DeckClock.elapsed(elapsed))
    }

    private var hub: some View {
        ZStack {
            Circle().fill(Color.black).frame(width: 124, height: 124)
                .overlay(
                    Circle().strokeBorder(
                        LinearGradient(colors: [Color.black, Color.white.opacity(0.16)], startPoint: .top, endPoint: .bottom),
                        lineWidth: 1)
                )
            Circle()
                .fill(RadialGradient(colors: [Color.white, Color(deckHex: 0xE6E6E2)], center: .center, startRadius: 10, endRadius: 54))
                .frame(width: 104, height: 104)
                .shadow(color: Color.white.opacity(content.isLive ? 0.34 : 0.14), radius: 14)
            VStack(spacing: 5) {
                DeckLED(deck: deck, color: hubLamp, on: content.status != .off, size: 5)
                DeckLegend(content.statusLabel, size: content.statusLabel.count > 9 ? 8 : 9.5, color: Color(deckHex: 0x1C1C1C), weight: .bold)
                Text(content.listeningSince == nil ? "--:--" : DeckClock.elapsed(elapsed))
                    .font(.deckMono(10, .medium))
                    .foregroundStyle(Color(deckHex: 0x6C6C6A))
            }
        }
    }

    private var hubLamp: Color {
        switch content.status {
        case .listening, .capturing, .meeting: return DeckLamp.orange
        case .muted, .paused: return DeckLamp.amber
        case .off: return DeckLamp.orange
        }
    }
}
