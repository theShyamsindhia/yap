import SwiftUI

// MARK: - Alabaster: a matte platter lit from its rim, a dot-matrix pill and a jog dial

/// The matte deck beside the Ambient timeline: a platter whose ring of level marks follows the
/// room, a black dot-matrix pill with a jog dial, a meter for each source and three round keys.
/// White stone by day, smoked graphite after dark; the pill is black glass in both.
struct AlabasterAmbientDeck: View {
    let deck: DeckTheme
    let content: AmbientDeckContent
    let actions: AmbientDeckActions
    @ObservedObject var feed: DeckLevelFeed

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                (deck.dark ? Color(deckHex: 0x242527) : Color(deckHex: 0xDFE0DE)).frame(height: 268)
                lowerPanel
            }
            VStack(spacing: 0) {
                HStack {
                    DeckLegend("Room audio", size: 8.5, color: deck.engrave)
                    Spacer()
                    LevelReadout(deck: deck, feed: feed, live: content.isLive)
                }
                .padding(.horizontal, 18)
                .padding(.top, 16)
                AlabasterHaloPlatter(deck: deck, content: content, feed: feed)
                    .frame(width: 296, height: 296)
                    .padding(.top, 10)
                HStack(spacing: 7) {
                    Capsule().fill(content.isLive ? DeckLamp.red : deck.ink3).frame(width: 16, height: 3.5)
                        .shadow(color: content.isLive ? DeckLamp.red.opacity(0.8) : .clear, radius: 3)
                    DeckLegend(content.isLive ? "Live" : content.statusLabel, size: 8.5, color: deck.engrave, weight: .semibold)
                    Spacer()
                    DeckLegend("Yap Ambient", size: 8.5, color: deck.engrave)
                }
                .padding(.horizontal, 22)
                .padding(.top, 12)
                DeckTicking(previewNow: content.previewNow, live: content.isLive) { now in
                    DeckPillAndDial(deck: deck, text: pillText(now), dial: jog)
                }
                .padding(.top, 20)
                meters.padding(.horizontal, 26).padding(.top, 24)
                Spacer(minLength: 14)
                HStack(spacing: 0) {
                    DeckRoundKey(
                        deck: deck, label: "Mark", symbol: "bookmark", led: DeckLamp.amber, ledOn: content.marksToday > 0,
                        size: 44, help: "Save what was just heard and keep its audio", enabled: content.isLive,
                        action: actions.mark)
                    Spacer(minLength: 0)
                    DeckRoundKey(
                        deck: deck, label: "Catch-Up", symbol: "sparkles", led: DeckLamp.amber,
                        ledOn: content.words > 0 && !content.vaultLocked, size: 44,
                        help: "Quick Catch-Up: what was said in the last few minutes", action: actions.catchUp)
                    Spacer(minLength: 0)
                    DeckRoundKey(
                        deck: deck, label: "Meeting", symbol: "record.circle", led: DeckLamp.red,
                        ledOn: content.isRecordingMeeting, size: 44,
                        help: content.isRecordingMeeting ? "Open the meeting being recorded" : "Start recording a meeting",
                        action: actions.meeting)
                }
                .padding(.horizontal, 44)
                .padding(.bottom, 22)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(deck.chassisTop)
    }

    /// `AMBIENT · 42:18` while listening; what Ambient is doing otherwise.
    private func pillText(_ now: Date) -> String {
        guard content.listeningSince != nil else {
            switch content.status {
            case .off: return "AMBIENT OFF"
            case .muted: return "AMBIENT MUTED"
            case .meeting: return "IN MEETING"
            case .paused: return "AMBIENT PAUSED"
            case .listening, .capturing: return "AMBIENT · 00:00"
            }
        }
        return "AMBIENT · \(DeckClock.minutes(content.elapsed(at: now)))"
    }

    /// The jog dial steps through the timeline: left and right walk the days, up and down walk
    /// the moments of the day in view, and the hub mutes or resumes listening.
    private var jog: DeckJogDial.Actions {
        DeckJogDial.Actions(
            left: .init(
                symbol: "backward.end.fill", help: "Earlier day", enabled: actions.earlierDay != nil,
                action: { actions.earlierDay?() }),
            up: .init(symbol: "plus", help: "Newer moment", action: { actions.stepMoment(-1) }),
            right: .init(
                symbol: "forward.end.fill", help: "Later day", enabled: actions.laterDay != nil,
                action: { actions.laterDay?() }),
            down: .init(symbol: "minus", help: "Older moment", action: { actions.stepMoment(1) }),
            hub: .init(
                symbol: content.status == .muted ? "mic.slash.fill" : "mic.fill",
                help: content.status == .muted ? "Resume listening" : "Mute Ambient",
                enabled: content.status != .off, action: actions.toggleMute))
    }

    private struct LevelReadout: View {
        let deck: DeckTheme
        @ObservedObject var feed: DeckLevelFeed
        let live: Bool

        var body: some View {
            DeckLegend(live ? "\(DeckLevelMath.decibels(feed.level)) dB" : "— dB", size: 8.5, color: deck.engrave)
        }
    }

    private var lowerPanel: some View {
        UnevenRoundedRectangle(topLeadingRadius: 26, topTrailingRadius: 26, style: .continuous)
            .fill(
                LinearGradient(
                    colors: deck.dark
                        ? [Color(deckHex: 0x323335), Color(deckHex: 0x2A2B2D)]
                        : [Color(deckHex: 0xFAFAF9), Color(deckHex: 0xF0F0EE)],
                    startPoint: .top, endPoint: .bottom))
            .overlay(
                UnevenRoundedRectangle(topLeadingRadius: 26, topTrailingRadius: 26, style: .continuous)
                    .strokeBorder(deck.dark ? Color.white.opacity(0.08) : Color.black.opacity(0.09), lineWidth: 0.75)
            )
            .padding(.horizontal, 8)
    }

    private var meters: some View {
        VStack(spacing: 11) {
            MacMeter(deck: deck, feed: feed, live: content.isLive)
            DeckTicking(previewNow: content.previewNow, live: content.phoneName != nil, every: 5) { now in
                DeckMeterRow(
                    deck: deck, name: content.phoneName ?? "iPhone", symbol: "iphone",
                    level: content.phoneActivity(at: now), present: content.phoneName != nil, showsPeak: false)
            }
        }
    }

    private struct MacMeter: View {
        let deck: DeckTheme
        @ObservedObject var feed: DeckLevelFeed
        let live: Bool

        var body: some View {
            DeckMeterRow(deck: deck, name: "This Mac", symbol: "desktopcomputer", level: live ? feed.level : 0, present: live)
        }
    }
}

/// The platter: stone on stone, lit from its rim, with a ring of level marks that is written
/// round and round as the room is heard. The newest marks are orange.
struct AlabasterHaloPlatter: View {
    let deck: DeckTheme
    let content: AmbientDeckContent
    @ObservedObject var feed: DeckLevelFeed
    static let marks = 120

    var body: some View {
        let ring = feed.history.ring(slots: Self.marks, gap: 8)
        let ink = deck.dark ? Color.white : Color.black
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color.white.opacity(deck.dark ? 0.16 : 1), Color.white.opacity(0)],
                        center: .center, startRadius: 118, endRadius: 148)
                )
            Circle()
                .fill(
                    LinearGradient(
                        colors: deck.dark
                            ? [Color(deckHex: 0x19191A), Color(deckHex: 0x3A3B3D)]
                            : [Color(deckHex: 0xC9CAC8), Color(deckHex: 0xE9E9E7)],
                        startPoint: .top, endPoint: .bottom))
                .frame(width: 262, height: 262)
                .shadow(color: .black.opacity(deck.dark ? 0.5 : 0.2), radius: 14, y: 10)
            Circle()
                .fill(
                    LinearGradient(
                        colors: deck.dark
                            ? [Color(deckHex: 0x3D3E40), Color(deckHex: 0x303133)]
                            : [Color.white, Color(deckHex: 0xF3F3F1)],
                        startPoint: .top, endPoint: .bottom))
                .frame(width: 252, height: 252)
                .overlay(
                    Circle()
                        .strokeBorder(Color.white.opacity(deck.dark ? 0.5 : 1), lineWidth: deck.dark ? 1.5 : 3)
                        .shadow(color: .white.opacity(deck.dark ? 0.6 : 1), radius: 5)
                )
                .shadow(color: Color.white.opacity(deck.dark ? 0.2 : 0.95), radius: 13)
            Canvas { ctx, size in
                let dial = DeckDial(ctx: ctx, centre: CGPoint(x: size.width / 2, y: size.height / 2))
                for i in 0..<Self.marks {
                    let value = i < ring.marks.count ? ring.marks[i] : nil
                    let level = CGFloat(content.isLive ? (value ?? 0) : 0)
                    let quiet = value == nil || !content.isLive
                    // The eight newest marks, counting back from the one just written.
                    let age = ((ring.head - i) % Self.marks + Self.marks) % Self.marks
                    let now = !quiet && age < 8
                    let length = quiet ? 2 : 3 + level * 15
                    let color: Color = now
                        ? DeckLamp.orange
                        : ink.opacity(quiet ? 0.12 : 0.2 + 0.25 * Double(level))
                    dial.tick(Double(i) * 3, from: 112 - length, to: 112, color, width: 1.6)
                }
                for a in [45.0, 135, 225, 315] {
                    dial.dot(a, radius: 36, size: 3.5, ink.opacity(0.16))
                }
                for a in [62.0, 240, 300] {
                    dial.tick(a, from: 66, to: 76, ink.opacity(0.55), width: 1.6)
                }
            }
            Circle()
                .strokeBorder(ink.opacity(0.08), lineWidth: 0.75)
                .frame(width: 118, height: 118)
            Circle()
                .fill(
                    LinearGradient(
                        colors: deck.dark
                            ? [Color(deckHex: 0x5A5B5D), Color(deckHex: 0x38393B)]
                            : [Color(deckHex: 0xFDFDFC), Color(deckHex: 0xE4E4E2)],
                        startPoint: .top, endPoint: .bottom))
                .frame(width: 13, height: 13)
                .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
            DeckLegend(content.statusLabel, size: 8.5, color: deck.ink2, weight: .semibold)
                .offset(y: 78)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Ambient \(content.statusLabel)")
    }
}

/// The tray along the foot of the timeline in the Alabaster style: a pocket that takes dropped
/// files, and the two capture keys.
struct AlabasterCaptureTray: View {
    let deck: DeckTheme
    let actions: AmbientDeckActions
    var dropTargeted = false
    /// How many of Ambient's attachments the vault withholds: a count, never a name.
    var withheld = 0

    var body: some View {
        HStack(spacing: 10) {
            Button(action: actions.chooseFiles) {
                HStack(spacing: 10) {
                    Image(systemName: dropTargeted ? "arrow.down.to.line" : "tray.and.arrow.down")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(dropTargeted ? DeckLamp.orange : deck.ink2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(dropTargeted ? "Release to attach" : "Drop files anywhere")
                            .font(.deckUI(12.5, .semibold))
                            .foregroundStyle(deck.ink)
                            .lineLimit(1)
                        Text(withheld > 0
                            ? "\(withheld) locked in the Ambient Vault"
                            : "or Snap Photo / Screen")
                            .font(.deckUI(11))
                            .foregroundStyle(deck.ink2)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(dropTargeted ? DeckLamp.orange.opacity(0.08) : deck.ink.opacity(0.035))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            dropTargeted ? DeckLamp.orange.opacity(0.75) : deck.ink.opacity(0.22),
                            style: StrokeStyle(lineWidth: 1, dash: [4, 3.5]))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(DeckGlyphButtonStyle())
            .help("Drop files on the timeline, or click to choose them")
            .accessibilityLabel("Attach files")
            trayKey("Snap Photo", "camera", strong: true, help: "Open Quick Capture (⌥⌘C)", action: actions.snap)
            trayKey("Grab Screen", "rectangle.dashed", strong: false, help: "Drag over part of the screen to attach it", action: actions.grabScreen)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: deck.dark
                            ? [Color(deckHex: 0x2E2F31), Color(deckHex: 0x262729)]
                            : [Color.white, Color(deckHex: 0xF1F1EF)],
                        startPoint: .top, endPoint: .bottom))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(deck.dark ? Color.white.opacity(0.1) : Color.black.opacity(0.1), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(deck.dark ? 0.35 : 0.1), radius: 10, y: 5)
        .animation(.easeOut(duration: 0.15), value: dropTargeted)
    }

    private func trayKey(
        _ title: String, _ symbol: String, strong: Bool, help: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) { EmptyView() }
            .buttonStyle(TrayKeyStyle(deck: deck, title: title, symbol: symbol, strong: strong))
            .help(help)
            .accessibilityLabel(title)
    }

    /// A capsule key. The strong one is the ink of the chassis: black on white stone, ivory on
    /// graphite.
    private struct TrayKeyStyle: ButtonStyle {
        let deck: DeckTheme
        let title: String
        let symbol: String
        let strong: Bool

        func makeBody(configuration: Configuration) -> some View {
            let pressed = configuration.isPressed
            let fill: [Color]
            let ink: Color
            switch (strong, deck.dark) {
            case (true, false): (fill, ink) = ([Color(deckHex: 0x2C2C2C), Color(deckHex: 0x111111)], .white)
            case (true, true): (fill, ink) = ([Color(deckHex: 0xF3F0E8), Color(deckHex: 0xDEDAD0)], Color(deckHex: 0x1C1C1C))
            case (false, false): (fill, ink) = ([Color.white, Color(deckHex: 0xEDEDEB)], deck.ink)
            case (false, true): (fill, ink) = ([Color(deckHex: 0x45464A), Color(deckHex: 0x36373A)], deck.ink)
            }
            return HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                Text(title).font(.deckUI(12, .semibold)).fixedSize()
            }
            .foregroundStyle(ink)
            .padding(.horizontal, 12)
            .frame(height: 50)
            .background(
                ZStack {
                    Capsule().fill(Color.black.opacity(strong ? 0.14 : 0.1)).padding(-0.75).offset(y: 1.25)
                    Capsule().fill(
                        LinearGradient(colors: pressed ? fill.reversed() : fill, startPoint: .top, endPoint: .bottom))
                }
            )
            .offset(y: pressed ? 0.8 : 0)
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.08), value: pressed)
        }
    }
}
