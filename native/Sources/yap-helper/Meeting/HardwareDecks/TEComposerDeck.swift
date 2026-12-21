import SwiftUI

// MARK: - TE Composer: a sampler with a black glass screen, a grille and square keys

/// The sampler beside the Ambient timeline: a black screen with the clock, the room's level and
/// the last lines heard; a perforated grille; square backlit keys with a level knob; and a slot
/// along the foot of the deck that takes dropped files.
struct TEComposerAmbientDeck: View {
    let deck: DeckTheme
    let content: AmbientDeckContent
    let actions: AmbientDeckActions
    @ObservedObject var feed: DeckLevelFeed
    var dropTargeted = false

    private static let screenDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE d MMM  HH:mm"
        return formatter
    }()

    var body: some View {
        VStack(spacing: 0) {
            DeckOLED { screen.padding(16) }
                .frame(height: 290)
                .padding(.horizontal, 14)
                .padding(.top, 14)
            strip
                .padding(.horizontal, 16)
                .frame(height: 34)
            DeckGrille(deck: deck)
                .frame(height: 40)
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            DeckSeam(deck: deck)
            keys.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 12)
            DeckSeam(deck: deck)
            slot
                .padding(.horizontal, 14)
                .frame(maxHeight: .infinity)
                .frame(minHeight: 52)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(deck.chassis)
    }

    private var statusColor: Color {
        content.isLive ? DeckLamp.orange : (content.status == .off ? Color.white.opacity(0.45) : DeckLamp.amber)
    }

    private var screen: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                DeckLED(deck: deck, color: statusColor, on: content.status != .off, size: 5)
                DeckLegend("Ambient · \(content.statusLabel)", size: 9.5, color: statusColor, weight: .semibold)
                Spacer(minLength: 0)
                DeckTicking(previewNow: content.previewNow, live: true, every: 20) { now in
                    DeckLegend(Self.screenDate.string(from: now), size: 8.5, color: Color.white.opacity(0.42))
                }
            }
            HStack(alignment: .lastTextBaseline, spacing: 12) {
                DeckTicking(previewNow: content.previewNow, live: content.isLive) { now in
                    Text(content.listeningSince == nil ? "--:--" : DeckClock.elapsed(content.elapsed(at: now)))
                        .font(.system(size: 40, weight: .light, design: .monospaced))
                        .foregroundStyle(DeckLamp.screenInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                VStack(alignment: .leading, spacing: 4) {
                    DeckLegend(
                        content.status == .capturing ? "Capturing" : content.statusLabel, size: 8.5,
                        color: Color.white.opacity(0.72), weight: .semibold)
                    DeckLegend(content.statsLabel, size: 8.5, color: Color.white.opacity(0.42))
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 10)
            DeckLiveBars(feed: feed, live: content.isLive)
                .frame(height: 50)
                .padding(.top, 12)
            transcript
                .padding(.top, 14)
            Spacer(minLength: 0)
            HStack(spacing: 11) {
                Image(systemName: "mic.fill")
                    .foregroundStyle(content.isLive ? DeckLamp.orange : Color.white.opacity(0.3))
                Image(systemName: "iphone")
                    .foregroundStyle(content.phoneName != nil ? DeckLamp.orange : Color.white.opacity(0.3))
                Image(systemName: "lock.shield.fill")
                    .foregroundStyle(content.vaultLocked ? DeckLamp.orange : Color.white.opacity(0.3))
                Spacer(minLength: 0)
                MicReadout(feed: feed, content: content)
            }
            .font(.system(size: 11.5, weight: .medium))
        }
    }

    /// The level in decibels, redrawn only as the level moves.
    private struct MicReadout: View {
        @ObservedObject var feed: DeckLevelFeed
        let content: AmbientDeckContent

        var body: some View {
            let mic = content.isLive ? "Mac mic \(DeckLevelMath.decibels(feed.level)) dB" : "Mac mic off"
            let phone = content.phoneName == nil ? "No iPhone" : "iPhone synced"
            DeckLegend("\(mic) · \(phone)", size: 8, color: Color.white.opacity(0.42))
        }
    }

    @ViewBuilder
    private var transcript: some View {
        if content.vaultLocked || content.lines.isEmpty {
            DeckLiveLine(content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            let shown = Array(content.lines.suffix(3))
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, line in
                    let last = index == shown.count - 1
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        DeckLegend(String(line.name.prefix(5)), size: 8.5, color: line.color, weight: .semibold)
                            .frame(width: 38, alignment: .leading)
                        Text(line.text)
                            .font(.deckUI(12))
                            .foregroundStyle(DeckLamp.screenInk)
                            .lineLimit(1)
                            .truncationMode(last ? .head : .tail)
                        if last, content.isLive {
                            Rectangle().fill(DeckLamp.orange).frame(width: 5.5, height: 11).offset(x: -4, y: 1.5)
                        }
                        Spacer(minLength: 0)
                    }
                    .opacity(last ? 1 : (index == shown.count - 2 ? 0.68 : 0.42))
                }
            }
        }
    }

    private var strip: some View {
        HStack(spacing: 7) {
            DeckScrew(deck: deck)
            DeckLED(deck: deck, color: DeckLamp.orange, on: content.isLive).padding(.leading, 5)
            DeckLED(deck: deck, color: DeckLamp.amber, on: content.phoneName != nil)
            DeckLED(deck: deck, color: DeckLamp.green, on: dropTargeted || content.attachmentsToday > 0)
            Spacer(minLength: 0)
            DeckLegend("Yap Ambient Recorder", size: 9.5, color: deck.engrave)
            DeckScrew(deck: deck).padding(.leading, 6)
        }
    }

    private var keys: some View {
        VStack(spacing: 10) {
            HStack(alignment: .bottom, spacing: 10) {
                DeckPad(
                    deck: deck, label: content.isRecordingMeeting ? "Open\nMeeting" : "Rec\nMeeting",
                    symbol: "record.circle", tone: .orange, led: DeckLamp.orange, ledOn: content.isRecordingMeeting,
                    sub: content.meetingShortcut ?? "Meeting", height: 64,
                    help: content.isRecordingMeeting ? "Open the meeting being recorded" : "Start recording a meeting",
                    action: actions.meeting)
                DeckPad(
                    deck: deck, label: "Mark", symbol: "bookmark", led: DeckLamp.amber, ledOn: content.marksToday > 0,
                    sub: content.marksToday == 0 ? "None today" : "\(content.marksToday) today", height: 64,
                    help: "Save what was just heard and keep its audio", enabled: content.isLive, action: actions.mark)
                DeckPad(
                    deck: deck, label: "Catch-Up", symbol: "sparkles", tone: .ivory, led: DeckLamp.amber,
                    ledOn: content.words > 0 && !content.vaultLocked, sub: content.catchUpShortcut ?? "Recap", height: 64,
                    help: "Quick Catch-Up: what was said in the last few minutes", action: actions.catchUp)
            }
            HStack(alignment: .bottom, spacing: 10) {
                DeckPad(
                    deck: deck, label: "Snap\nPhoto", symbol: "camera", led: DeckLamp.orange, ledOn: false,
                    sub: "⌥⌘C", height: 64, help: "Open Quick Capture: camera photo or clip", action: actions.snap)
                DeckPad(
                    deck: deck, label: "Grab\nScreen", symbol: "rectangle.dashed", led: DeckLamp.orange, ledOn: false,
                    sub: "Region", height: 64, help: "Drag over part of the screen to attach it",
                    action: actions.grabScreen)
                LevelKnob(deck: deck, feed: feed, live: content.isLive)
            }
        }
    }

    /// The knob turns with the microphone's level, from seven o'clock (silence) to five (full).
    private struct LevelKnob: View {
        let deck: DeckTheme
        @ObservedObject var feed: DeckLevelFeed
        let live: Bool

        var body: some View {
            let level = live ? Double(feed.level) : 0
            VStack(spacing: 5) {
                DeckKnob(deck: deck, tone: .ivory, size: 50, angle: -140 + 280 * level)
                    .frame(maxWidth: .infinity)
                    .frame(height: 77)
                    .animation(.easeOut(duration: 0.12), value: level)
                DeckLegend("Mic level", size: 7.5, color: deck.engrave)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Microphone level")
            .accessibilityValue("\(Int(level * 100)) percent")
        }
    }

    /// A card slot along the foot of the deck: the drop target, drawn as hardware. Clicking it
    /// opens the file picker.
    private var slot: some View {
        Button(action: actions.chooseFiles) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    DeckLegend(dropTargeted ? "Release to attach" : "Drop slot", size: 9, color: deck.keyInk, weight: .semibold)
                    DeckLegend("PDF · image · audio · video", size: 7.5, color: deck.engrave)
                }
                Spacer(minLength: 0)
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.black.opacity(deck.dark ? 0.75 : 0.82))
                    .frame(width: 150, height: 9)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.black, Color.white.opacity(deck.dark ? 0.14 : 0.6)],
                                    startPoint: .top, endPoint: .bottom),
                                lineWidth: 1)
                    )
                    .overlay(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(DeckLamp.orange)
                            .frame(width: dropTargeted ? 140 : 44, height: 3)
                            .padding(.leading, 5)
                            .shadow(color: DeckLamp.orange.opacity(0.9), radius: 3)
                            .opacity(dropTargeted || content.attachmentsToday > 0 ? 1 : 0.35)
                    }
                DeckLED(deck: deck, color: DeckLamp.orange, on: dropTargeted || content.attachmentsToday > 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(DeckGlyphButtonStyle())
        .help("Drop files here, or click to choose them")
        .accessibilityLabel("Drop slot: attach files")
        .animation(.easeOut(duration: 0.18), value: dropTargeted)
    }
}
