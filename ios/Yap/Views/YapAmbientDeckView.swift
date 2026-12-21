import SwiftUI
import YapCore

// The Ambient tab's deck: what Yap is hearing right now, as hardware. It is the first
// screen of the tab, in the housing chosen in Settings, and the day's timeline carries on
// under it.
//
//   Monolith Disc   the hour platter: the sweep is how far into the hour it is, the outer
//                   lamps what the microphone heard in it, the inner ones where words were
//                   written down; the newest line on a strip of black glass
//   TE Composer     a screen of black glass with the clock, the level and the last three
//                   lines; a grille; the newest turns and photo in a recessed pane
//   Alabaster       the halo platter with the level round its rim, the dot-matrix pill and
//                   jog dial, the newest line pressed into the panel, two level meters
//
// Every one of them has the same four keys: Rec Meeting, Mark, Snap, Catch-Up.
//
// Nothing on a deck is made up. With Privacy Lock on, what was said is not on it.

// MARK: - What a Deck Shows

/// What the Ambient deck is showing, worked out once from the app's state.
struct YapAmbientDeckData {
    enum Phase: Equatable {
        case standby
        case listening
        /// Listening, with the microphone taken by a call or a dictation.
        case paused
        /// A meeting is being recorded, and has the microphone.
        case meeting(isPaused: Bool)

        var isLive: Bool {
            self == .listening || self == .meeting(isPaused: false)
        }

        var isOn: Bool {
            self != .standby
        }
    }

    /// One line that was heard.
    struct Line: Identifiable {
        let id: UUID
        let speaker: String
        let text: String
        let time: Date
        let tint: YapSpeakerTint
    }

    var phase: Phase
    /// When what is running began: Ambient Listening, or the meeting.
    var since: Date?
    /// The newest lines, oldest first. Empty under Privacy Lock.
    var lines: [Line]
    var voiceCount: Int
    var wordCount: Int
    var isLocked: Bool
    /// The newest photo or clip of today. `nil` under Privacy Lock.
    var visual: YapVisualMoment?
    var isVisualSynced: Bool
    var isPaired: Bool
    var marksToday: Int
    var catchUpCount: Int
    /// `On device · Parakeet`, or the Mac the audio is streamed to.
    var route: String
    var isStreaming: Bool

    /// `Listening`, `Standby`.
    var statusWord: String {
        switch phase {
        case .standby: return "Standby"
        case .listening: return "Listening"
        case .paused: return "Paused"
        case .meeting(let isPaused): return isPaused ? "Rec Paused" : "Rec Meeting"
        }
    }

    /// `3 voices · 612 words`. Under Privacy Lock, that the lock is on.
    var counts: String {
        if isLocked { return "Privacy Lock on" }
        let voices = voiceCount == 1 ? "1 voice" : "\(voiceCount) voices"
        let words = wordCount == 1 ? "1 word" : "\(wordCount.formatted()) words"
        return "\(voices) · \(words)"
    }

    /// What the strip under the platter says when there is no line to show.
    var placeholder: String {
        if isLocked { return "Hidden by Privacy Lock" }
        switch phase {
        case .standby: return "Tap Listen and leave the iPhone out"
        case .paused: return "The microphone is in use elsewhere"
        case .meeting(isPaused: true): return "Meeting paused"
        default: return "Listening for the first words"
        }
    }

    @MainActor
    init(model: YapAppModel, visual: YapVisualCaptureService, now: Date = Date()) {
        let isLocked = model.settings.privacyLockEnabled
        self.isLocked = isLocked
        if model.activeMeeting != nil {
            phase = .meeting(isPaused: model.isMeetingPaused)
            since = model.activeMeeting?.startedAt
        } else if model.isAmbientListening {
            phase = model.speechService.isAmbientCapturePaused ? .paused : .listening
            since = model.ambientListeningSince
        } else {
            phase = .standby
            since = nil
        }

        // What this session heard: since it began. In standby, the day so far.
        let calendar = Calendar.current
        let from = since ?? calendar.startOfDay(for: now)
        let heard = model.turns.filter { $0.timestamp >= from }
        let speakers = heard.reduce(into: [String]()) { list, turn in
            if !list.contains(turn.speaker) { list.append(turn.speaker) }
        }
        voiceCount = speakers.count
        wordCount = heard.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
        let tints = YapSpeakerPalette.tints(for: speakers)
        lines = isLocked ? [] : heard.suffix(3).map { turn in
            Line(
                id: turn.id, speaker: turn.speaker, text: turn.text, time: turn.timestamp,
                tint: YapSpeakerPalette.tint(for: turn.speaker, in: tints)
            )
        }

        let today = YapVibesDates.dayKey(for: now, calendar: calendar)
        let newest = isLocked ? nil : visual.moments.first {
            YapVibesDates.dayKey(for: $0.capturedAt, calendar: calendar) == today
        }
        self.visual = newest
        isVisualSynced = newest?.isSyncedToMac ?? false
        isPaired = model.sync.isPaired
        marksToday = model.bookmarks.filter {
            YapVibesDates.dayKey(for: $0.timestamp, calendar: calendar) == today
        }.count
        catchUpCount = isLocked ? 0 : model.catchUpSummary.bullets.count

        if let mac = model.ambientStreamingMacName {
            route = "Streaming · \(mac)"
            isStreaming = true
        } else {
            isStreaming = false
            switch model.effectiveSpeechEngine {
            case .parakeetLocal: route = "On device · Parakeet"
            case .appleOnDevice: route = "On device · Apple Speech"
            }
        }
    }

    /// The clock of what is running: `42:18`. `0:00` in standby.
    func clock(at now: Date, meetingElapsed: TimeInterval?) -> String {
        if case .meeting = phase {
            return YapElapsedFormat.clock(meetingElapsed ?? 0)
        }
        guard let since, phase != .standby else { return "0:00" }
        return YapElapsedFormat.clock(now.timeIntervalSince(since))
    }

    /// What a photo's card says under its title: its caption, the first of its text, or
    /// when it was taken.
    func visualDetail(_ moment: YapVisualMoment) -> String {
        if let caption = moment.trimmedCaption { return caption }
        if let text = moment.trimmedOCRText {
            return YapVisualOCRText.preview(text, lines: 1, limit: 60)
        }
        let time = moment.capturedAt.formatted(date: .omitted, time: .shortened)
        if let video = moment.video {
            return "\(video.durationLabel) · \(time)"
        }
        return "Taken \(time)"
    }

    /// Where the photo is: `Synced to Mac`, `Waiting to sync`, `On this iPhone`.
    func visualStatus(_ moment: YapVisualMoment) -> (text: String, color: Color, lit: Bool) {
        if !moment.goesToMac || !isPaired {
            return ("On this iPhone", YapDeckInk.green, false)
        }
        return moment.isSyncedToMac
            ? ("Synced to Mac", YapDeckInk.green, true)
            : ("Waiting to sync", YapDeckInk.amber, true)
    }
}

// MARK: - Deck

/// The Ambient deck in the chosen housing.
struct YapAmbientDeckView: View {
    /// The height of the screen the deck is the first of.
    let viewportHeight: CGFloat
    let onOpenVisual: (YapVisualMoment) -> Void
    let onSearch: (() -> Void)?
    let onToast: (String) -> Void

    @EnvironmentObject private var model: YapAppModel
    @ObservedObject private var visual = YapVisualCaptureService.shared

    var body: some View {
        let deck = model.deck
        let data = YapAmbientDeckData(model: model, visual: visual)
        Group {
            switch deck.style {
            case .monolith:
                YapAmbientMonolithDeck(deck: deck, data: data, height: viewportHeight, actions: actions(data))
            case .teComposer:
                YapAmbientTEDeck(deck: deck, data: data, height: viewportHeight, actions: actions(data))
            case .alabaster:
                YapAmbientAlabasterDeck(deck: deck, data: data, height: viewportHeight, actions: actions(data))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: viewportHeight, alignment: .top)
        .background(deck.chassis)
        .yapDeckSurface(deck)
        .onAppear { YapDeckMeter.shared.watch() }
        .onDisappear { YapDeckMeter.shared.unwatch() }
        .animation(.snappy(duration: 0.22), value: data.phase)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ambient_deck")
    }

    private func actions(_ data: YapAmbientDeckData) -> YapAmbientDeckActions {
        YapAmbientDeckActions(
            toggleListening: {
                if model.activeMeeting != nil {
                    model.showMeetingsTab(.meetings, route: .live)
                } else {
                    model.toggleAmbientListening()
                }
            },
            keys: keys(data),
            openVisual: onOpenVisual,
            search: onSearch
        )
    }

    /// Rec Meeting, Mark, Snap, Catch-Up: the same four on every housing.
    private func keys(_ data: YapAmbientDeckData) -> [YapDeckKey] {
        let isMeeting = model.activeMeeting != nil
        let deck = model.deck
        return [
            YapDeckKey(
                id: "ambient_rec_meeting_button",
                label: "Rec\nMeeting",
                symbol: "record.circle",
                tone: deck.style == .teComposer ? .orange : .plain,
                tint: deck.style == .teComposer ? nil : YapDeckInk.orange,
                lamp: YapDeckInk.red,
                lampOn: isMeeting,
                sub: isMeeting ? "Open" : "Start",
                accessibilityLabel: isMeeting ? "Open Live Meeting" : "Record Meeting",
                accessibilityHint: isMeeting ? "" : "Ambient Listening, if on, carries on underneath",
                action: {
                    // Ambient Listening, if on, carries on underneath: nothing is interrupted.
                    if isMeeting || model.startMeeting(titled: "") {
                        model.showMeetingsTab(.meetings, route: .live)
                    }
                }
            ),
            YapDeckKey(
                id: "ambient_mark_moment_button",
                label: "Mark",
                symbol: "bookmark",
                lamp: YapDeckInk.amber,
                lampOn: data.marksToday > 0,
                sub: data.marksToday == 0 ? "None yet" : "\(data.marksToday) today",
                isEnabled: model.canMarkMoment,
                accessibilityLabel: "Mark Moment",
                accessibilityHint: model.canMarkMoment ? "" : "Available while Yap is listening",
                action: {
                    if model.markMoment() != nil {
                        onToast("Moment Marked")
                    }
                }
            ),
            YapDeckKey(
                id: "ambient_snap_button",
                label: "Snap",
                symbol: "camera",
                lamp: YapDeckInk.green,
                lampOn: data.visual != nil,
                sub: "Photo",
                accessibilityLabel: "Snap Whiteboard",
                accessibilityHint: "Press and hold to record a clip",
                action: { visual.openCamera(from: .ambientTab) },
                holdAction: { visual.openCamera(from: .ambientTab, media: .video) }
            ),
            YapDeckKey(
                id: "ambient_open_catchup_button",
                label: "Catch-Up",
                symbol: "sparkles",
                tone: deck.style == .teComposer ? .ivory : .plain,
                lamp: YapDeckInk.amber,
                lampOn: data.catchUpCount > 0,
                sub: data.catchUpCount > 0 ? "\(data.catchUpCount) ready" : model.selectedCatchUpWindow.displayTitle,
                accessibilityLabel: "Catch Up",
                accessibilityHint: "Summarizes the last few minutes",
                action: {
                    model.refreshCatchUp()
                    model.isShowingCatchUpSheet = true
                }
            )
        ]
    }
}

struct YapAmbientDeckActions {
    var toggleListening: () -> Void
    var keys: [YapDeckKey]
    var openVisual: (YapVisualMoment) -> Void
    var search: (() -> Void)?
}

// MARK: - Shared Pieces

/// The row every housing starts with: where the audio goes, Search, and Listen or Stop.
private struct YapAmbientDeckHeader: View {
    let deck: YapDeck
    let data: YapAmbientDeckData
    let actions: YapAmbientDeckActions

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4.5) {
                Circle()
                    .fill(data.phase.isOn ? (data.isStreaming ? YapDeckInk.amber : YapDeckInk.green) : deck.ink3)
                    .frame(width: 4.5, height: 4.5)
                    .shadow(color: data.phase.isOn ? YapDeckInk.green.opacity(0.8) : .clear, radius: 2)
                YapDeckLegend(data.route, size: 7.5, color: deck.ink2, weight: .semibold, fitted: true)
            }
            .padding(.horizontal, 6.5)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(deck.tint(0.9)))
            .overlay(Capsule().strokeBorder(deck.ink.opacity(0.08), lineWidth: 0.5))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(data.route)
            .accessibilityIdentifier("ambient_route")
            Spacer(minLength: 4)
            if let search = actions.search {
                Button(action: search) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(deck.ink2)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(deck.tint()))
                        .frame(width: 40, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(YapDeckPressStyle())
                .accessibilityLabel("Search Timeline")
                .accessibilityIdentifier("ambient_search_button")
            }
            listenKey
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .frame(height: 44)
    }

    /// Listen, Stop, or Open while a meeting has the microphone.
    private var listenKey: some View {
        let isMeeting: Bool = { if case .meeting = data.phase { return true } else { return false } }()
        let isOn = data.phase.isOn
        return Button {
            YapHaptics.light()
            actions.toggleListening()
        } label: {
            HStack(spacing: 6) {
                if isMeeting {
                    Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold))
                } else if isOn {
                    RoundedRectangle(cornerRadius: 1.5).frame(width: 7.5, height: 7.5)
                } else {
                    Circle().frame(width: 7.5, height: 7.5)
                }
                YapDeckLegend(isMeeting ? "Open" : (isOn ? "Stop" : "Listen"), size: 9.5, color: isOn ? deck.keyInk : .white, weight: .bold)
            }
            .foregroundStyle(isOn ? deck.keyInk : .white)
            .padding(.horizontal, 13)
            .frame(height: 32)
            .background(
                Capsule().fill(
                    isOn
                        ? LinearGradient(colors: [deck.keyTop, deck.keyBottom], startPoint: .top, endPoint: .bottom)
                        : LinearGradient(colors: YapDeckKeyTone.orange.cap(deck), startPoint: .top, endPoint: .bottom))
            )
            .overlay(
                Capsule().strokeBorder(
                    LinearGradient(colors: [Color.white.opacity(deck.dark ? 0.2 : 0.9), .clear], startPoint: .top, endPoint: .center),
                    lineWidth: 1)
            )
            .shadow(color: .black.opacity(deck.dark ? 0.5 : 0.16), radius: 1.5, y: 1.5)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(YapDeckPressStyle())
        .accessibilityLabel(isMeeting ? "Open Live Meeting" : (isOn ? "Stop Ambient Listening" : "Start Ambient Listening"))
        .accessibilityIdentifier(isMeeting ? "ambient_open_meeting_button" : "ambient_toggle_button")
    }
}

/// The clock of what is running, kept up to date once a second.
private struct YapAmbientDeckClock<Content: View>: View {
    let data: YapAmbientDeckData
    @ViewBuilder var content: (String) -> Content

    @EnvironmentObject private var model: YapAppModel

    var body: some View {
        TimelineView(YapDeckTick.second) { context in
            content(data.clock(at: context.date, meetingElapsed: model.meetingElapsed(at: context.date)))
        }
    }
}

/// The newest photo or clip, as a card that opens it.
private struct YapAmbientVisualButton: View {
    let deck: YapDeck
    let data: YapAmbientDeckData
    let moment: YapVisualMoment
    let open: (YapVisualMoment) -> Void

    var body: some View {
        let status = data.visualStatus(moment)
        Button {
            open(moment)
        } label: {
            YapDeckVisualCard(
                deck: deck, moment: moment, detail: data.visualDetail(moment),
                status: status.text, statusColor: status.color, statusLit: status.lit
            )
        }
        .buttonStyle(YapDeckPressStyle())
        .accessibilityLabel("\(moment.displayLabel), \(data.visualDetail(moment)). \(status.text)")
        .accessibilityHint("Shows it")
        .accessibilityIdentifier("ambient_deck_visual")
    }
}

// MARK: - C · Monolith Disc

private struct YapAmbientMonolithDeck: View {
    let deck: YapDeck
    let data: YapAmbientDeckData
    let height: CGFloat
    let actions: YapAmbientDeckActions

    @ObservedObject private var meter = YapDeckMeter.shared
    @EnvironmentObject private var model: YapAppModel

    var body: some View {
        // The platter takes what the rest leaves it, between a size that still reads and
        // the size it was drawn at.
        let fixed: CGFloat = data.visual == nil ? 318 : 402
        let platter = min(324, max(196, height - fixed))
        VStack(spacing: 0) {
            YapAmbientDeckHeader(deck: deck, data: data, actions: actions)
            TimelineView(.periodic(from: .now, by: 5)) { context in
                YapDeckMonoPlatter(
                    deck: deck,
                    size: platter,
                    // The hour platter: how far into the hour it is.
                    sweep: data.phase.isOn ? YapDeckHourRing.sweep(at: context.date) : 0,
                    hub: platter * 106 / 324,
                    arc: data.isStreaming ? "Streaming to your Mac" : "Always-on · private to this iPhone",
                    outer: data.phase.isOn ? meter.hour.buckets : [],
                    inner: data.phase.isOn ? wordsHeard(at: context.date) : []
                ) {
                    VStack(spacing: 5) {
                        YapDeckLED(deck: deck, color: data.phase.isLive ? YapDeckInk.orange : YapDeckInk.amber, on: data.phase.isOn, size: 5)
                        YapDeckLegend(data.statusWord, size: platter > 260 ? 9.5 : 8.5, color: YapDeckInk.keyInkDark, weight: .bold)
                        YapAmbientDeckClock(data: data) { clock in
                            Text(clock)
                                .font(.deckMono(11, .medium))
                                .foregroundStyle(Color(hex: 0x5A5A58))
                        }
                    }
                }
            }
            .padding(.top, 2)
            // The engraving is not read out letter by letter: the platter says what it is doing.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(data.statusWord)
            .accessibilityIdentifier("ambient_deck_platter")
            HStack(spacing: 0) {
                ringKey("Outer ring · iPhone mic", YapDeckInk.lamp)
                Spacer(minLength: 8)
                ringKey("Inner ring · words heard", YapDeckInk.amber)
            }
            .padding(.horizontal, 22)
            .padding(.top, 10)
            YapDeckSeam(deck: deck).padding(.top, 11)
            YapDeckOLED(radius: 10) {
                HStack(spacing: 9) {
                    if let line = data.lines.last {
                        YapDeckLegend(line.speaker, size: 9, color: line.tint.textOnCharcoal.color, weight: .semibold)
                            .frame(maxWidth: 76, alignment: .leading)
                            .fixedSize()
                        YapDeckTicker(text: line.text, font: .deckUI(14), color: YapDeckInk.glass)
                            .frame(maxWidth: .infinity)
                    } else {
                        Text(data.placeholder)
                            .font(.deckUI(13.5))
                            .foregroundStyle(YapDeckInk.glass.opacity(0.62))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if data.phase.isLive {
                        Rectangle().fill(YapDeckInk.orange).frame(width: 6, height: 13)
                    }
                    YapDeckLevelBars(levels: data.phase.isLive ? meter.history.levels : [], color: YapDeckInk.glass)
                        .frame(width: 58, height: 20)
                }
                .padding(.horizontal, 14)
                .frame(maxHeight: .infinity)
            }
            .frame(height: 46)
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .accessibilityIdentifier("ambient_deck_live_line")
            if let moment = data.visual {
                YapAmbientVisualButton(deck: deck, data: data, moment: moment, open: actions.openVisual)
                    .padding(.horizontal, 16)
                    .padding(.top, 9)
            }
            Spacer(minLength: 10)
            HStack {
                YapAmbientDeckClock(data: data) { clock in
                    YapDeckLegend("Session \(clock)", size: 8.5, color: deck.engrave)
                }
                Spacer(minLength: 8)
                YapDeckLegend(data.counts, size: 8.5, color: deck.engrave)
                    .accessibilityIdentifier("ambient_deck_counts")
            }
            .padding(.horizontal, 22)
            Spacer(minLength: 10)
            YapDeckSeam(deck: deck)
            YapDeckKeyRow(deck: deck, keys: actions.keys)
                .padding(.top, 12)
                .padding(.bottom, 12)
        }
    }

    /// The inner ring: where in this hour a turn was written down.
    private func wordsHeard(at now: Date) -> [Double] {
        guard !data.isLocked else { return [] }
        var lamps = YapDeckHourRing(lamps: 72)
        let topOfHour = now.addingTimeInterval(-YapDeckHourRing.sweep(at: now) / 360 * 3_600)
        for turn in model.turns.reversed() {
            guard turn.timestamp >= topOfHour else { break }
            if turn.timestamp <= now {
                lamps.record(level: 1, at: turn.timestamp)
            }
        }
        return lamps.buckets
    }

    private func ringKey(_ text: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            YapDeckLED(deck: deck, color: color, on: data.phase.isOn, size: 4.5)
            YapDeckLegend(text, size: 8.5, color: deck.engrave)
        }
    }
}

// MARK: - A · TE Composer

private struct YapAmbientTEDeck: View {
    let deck: YapDeck
    let data: YapAmbientDeckData
    let height: CGFloat
    let actions: YapAmbientDeckActions

    @ObservedObject private var meter = YapDeckMeter.shared

    var body: some View {
        // The screen gives up a little on a shorter iPhone; the pane under it takes the rest.
        let screen = min(270, max(214, height - 420))
        VStack(spacing: 0) {
            YapAmbientDeckHeader(deck: deck, data: data, actions: actions)
            YapDeckOLED(radius: 18) { self.screen }
                .frame(height: screen)
                .padding(.horizontal, 14)
                .padding(.top, 2)
            HStack(spacing: 7) {
                YapDeckScrew(deck: deck)
                YapDeckLED(deck: deck, color: YapDeckInk.orange, on: data.phase.isOn).padding(.leading, 4)
                YapDeckLED(deck: deck, color: YapDeckInk.amber, on: data.marksToday > 0)
                YapDeckLED(deck: deck, color: YapDeckInk.green, on: data.visual != nil)
                Spacer(minLength: 8)
                YapDeckLegend("Yap Ambient Recorder", size: 9, color: deck.engrave)
                YapDeckScrew(deck: deck)
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .accessibilityHidden(true)
            YapDeckGrille(deck: deck)
                .frame(height: 30)
                .padding(.horizontal, 18)
                .padding(.top, 9)
            YapDeckSeam(deck: deck).padding(.top, 11)
            pane
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 96, maxHeight: .infinity, alignment: .topLeading)
                .background(deck.panel)
                .clipped()
            YapDeckSeam(deck: deck)
            YapDeckKeyRow(deck: deck, keys: actions.keys)
                .padding(.top, 10)
                .padding(.bottom, 10)
        }
        // One screen and no more: the keys are always in reach, and the pane shows what
        // fits over them. Only an iPhone too short for the parts themselves scrolls.
        .frame(height: max(height, 600))
    }

    private var screen: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                YapDeckLED(deck: deck, color: YapDeckInk.orange, on: data.phase.isOn, size: 5)
                YapDeckLegend("Ambient · \(data.statusWord)", size: 9.5, color: YapDeckInk.orange, weight: .semibold)
                Spacer(minLength: 6)
                TimelineView(.everyMinute) { context in
                    YapDeckLegend(
                        context.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()),
                        size: 8.5, color: Color.white.opacity(0.55)
                    )
                }
            }
            HStack(alignment: .center, spacing: 14) {
                YapAmbientDeckClock(data: data) { clock in
                    Text(clock)
                        .font(.system(size: 56, weight: .light).monospacedDigit())
                        .foregroundStyle(YapDeckInk.glass)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .accessibilityIdentifier("ambient_deck_clock")
                }
                VStack(alignment: .leading, spacing: 6) {
                    YapDeckLegend(data.phase.isLive ? "Capturing" : data.statusWord, size: 9, color: Color.white.opacity(0.85), weight: .semibold)
                    YapDeckLegend(data.counts, size: 8.5, color: Color.white.opacity(0.55), fitted: true)
                        .accessibilityIdentifier("ambient_deck_counts")
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
            }
            .padding(.top, 4)
            YapDeckLevelBars(levels: data.phase.isLive ? meter.history.levels : [], color: YapDeckInk.glass, barWidth: 2.5, gap: 2.5)
                .frame(height: 40)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 7) {
                if data.lines.isEmpty {
                    Text(data.placeholder)
                        .font(.deckUI(14))
                        .foregroundStyle(YapDeckInk.glass.opacity(0.6))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(Array(data.lines.enumerated()), id: \.element.id) { index, line in
                        let isNewest = index == data.lines.count - 1
                        ticker(line, strength: isNewest ? 1 : (index == data.lines.count - 2 ? 0.7 : 0.45), live: isNewest && data.phase.isLive)
                    }
                }
            }
            .padding(.top, 12)
            .accessibilityIdentifier("ambient_deck_live_line")
            Spacer(minLength: 6)
            HStack(spacing: 13) {
                Image(systemName: "mic.fill")
                    .foregroundStyle(data.phase.isLive ? YapDeckInk.orange : Color.white.opacity(0.25))
                Image(systemName: data.isStreaming ? "desktopcomputer" : "iphone")
                    .foregroundStyle(data.phase.isOn ? YapDeckInk.orange : Color.white.opacity(0.25))
                Image(systemName: "lock.shield.fill")
                    .foregroundStyle(data.isLocked ? YapDeckInk.orange : Color.white.opacity(0.25))
                Spacer(minLength: 6)
                YapDeckLegend(data.route, size: 8, color: Color.white.opacity(0.55), fitted: true)
            }
            .font(.system(size: 12, weight: .semibold))
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
    }

    private func ticker(_ line: YapAmbientDeckData.Line, strength: Double, live: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            YapDeckLegend(line.speaker, size: 8.5, color: line.tint.textOnCharcoal.color.opacity(0.5 + 0.5 * strength), weight: .semibold, fitted: true)
                .frame(width: 58, alignment: .leading)
            YapDeckTicker(text: line.text, font: .deckUI(14.5), color: YapDeckInk.glass.opacity(strength))
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 18)
            if live {
                Rectangle().fill(YapDeckInk.orange).frame(width: 6, height: 13)
            }
        }
    }

    /// The newest turns and the newest photo, in the order they came.
    @ViewBuilder
    private var pane: some View {
        if data.lines.isEmpty, data.visual == nil {
            Text(data.placeholder)
                .font(.yap(14, relativeTo: .subheadline, limit: 1.25))
                .foregroundStyle(deck.ink2)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            // As much of it as there is room for: the newest turn goes last.
            ViewThatFits(in: .vertical) {
                stream(turns: 2, lines: 3)
                stream(turns: 2, lines: 2)
                stream(turns: 1, lines: 3)
                stream(turns: 1, lines: 2)
                stream(turns: 1, lines: 1)
            }
        }
    }

    private func stream(turns count: Int, lines: Int) -> some View {
        let turns = Array(data.lines.suffix(count))
        return VStack(alignment: .leading, spacing: 11) {
            ForEach(turns) { line in
                if let moment = data.visual, isFirst(line, after: moment, in: turns) {
                    visualRow(moment)
                }
                YapDeckTurnRow(
                    deck: deck, time: line.time.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute()),
                    name: line.speaker, nameColor: deck.voice(line.tint), text: line.text, lineLimit: lines
                )
            }
            if let moment = data.visual, turns.allSatisfy({ $0.time <= moment.capturedAt }) {
                visualRow(moment)
            }
        }
    }

    /// `line` is the first of the turns shown that was said after the photo was taken.
    private func isFirst(_ line: YapAmbientDeckData.Line, after moment: YapVisualMoment, in turns: [YapAmbientDeckData.Line]) -> Bool {
        turns.first { $0.time > moment.capturedAt }?.id == line.id
    }

    private func visualRow(_ moment: YapVisualMoment) -> some View {
        HStack(alignment: .top, spacing: 8) {
            YapDeckTimeStamp(
                deck: deck,
                time: moment.capturedAt.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
            )
            .padding(.top, 5)
            YapAmbientVisualButton(deck: deck, data: data, moment: moment, open: actions.openVisual)
        }
    }
}

// MARK: - B · Alabaster

private struct YapAmbientAlabasterDeck: View {
    let deck: YapDeck
    let data: YapAmbientDeckData
    let height: CGFloat
    let actions: YapAmbientDeckActions

    @ObservedObject private var meter = YapDeckMeter.shared

    var body: some View {
        let fixed: CGFloat = data.visual == nil ? 372 : 456
        let disc = min(262, max(176, height - fixed))
        ZStack(alignment: .top) {
            // The white panel the lower half is moulded from begins behind the platter.
            YapDeckAlabasterPanel().padding(.top, 44 + disc * 0.76)
            VStack(spacing: 0) {
                YapAmbientDeckHeader(deck: deck, data: data, actions: actions)
                YapDeckHaloDisc(
                    deck: deck, size: disc, label: data.statusWord,
                    levels: data.phase.isLive ? meter.history.bars(112) : [],
                    isLive: data.phase.isLive
                ) {
                    YapDeckHaloPin()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(data.statusWord)
                YapDeckLiveSlit(
                    deck: deck, label: data.phase.isLive ? "Live" : "Idle",
                    model: data.isStreaming ? "Yap Ambient · Mac" : "Yap Ambient · On device",
                    lit: data.phase.isLive
                )
                .padding(.horizontal, 28)
                .padding(.top, 6)
                YapAmbientDeckClock(data: data) { clock in
                    YapDeckPillAndDial(text: "AMBIENT · \(clock)", pitch: 2.5) {
                        Button {
                            YapHaptics.light()
                            actions.toggleListening()
                        } label: {
                            YapDeckJogDial(
                                size: 62,
                                symbol: data.phase.isOn ? "stop.fill" : "mic.fill",
                                symbolTint: data.phase.isOn ? YapDeckInk.keyInkDark : YapDeckInk.orangeDeep
                            )
                        }
                        .buttonStyle(YapDeckPressStyle())
                        // The row above says the same to VoiceOver, once.
                        .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 13)
                liveLine
                    .padding(.horizontal, 22)
                    .padding(.top, 13)
                if let moment = data.visual {
                    YapAmbientVisualButton(deck: deck, data: data, moment: moment, open: actions.openVisual)
                        .padding(.horizontal, 22)
                        .padding(.top, 9)
                }
                Spacer(minLength: 10)
                VStack(spacing: 10) {
                    YapDeckSegmentMeter(deck: deck, name: "This iPhone", symbol: "iphone", level: data.phase.isLive ? meter.level : 0)
                    YapDeckSegmentMeter(deck: deck, name: "Peak", symbol: "waveform", level: data.phase.isLive ? meter.peak : 0)
                }
                .padding(.horizontal, 30)
                HStack {
                    Spacer(minLength: 0)
                    YapDeckLegend(data.counts, size: 8.5, color: deck.engrave)
                        .accessibilityIdentifier("ambient_deck_counts")
                }
                .padding(.horizontal, 30)
                .padding(.top, 8)
                Spacer(minLength: 10)
                YapDeckKeyRow(deck: deck, keys: actions.keys)
                    .padding(.bottom, 12)
            }
        }
    }

    /// The newest line, on a strip pressed into the panel.
    private var liveLine: some View {
        HStack(spacing: 9) {
            if let line = data.lines.last {
                YapDeckLegend(line.speaker, size: 9, color: deck.voice(line.tint), weight: .semibold)
                    .frame(maxWidth: 76, alignment: .leading)
                    .fixedSize()
                YapDeckTicker(text: line.text, font: .deckUI(14.5), color: deck.ink)
                    .frame(maxWidth: .infinity)
            } else {
                Text(data.placeholder)
                    .font(.deckUI(13.5))
                    .foregroundStyle(deck.ink2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if data.phase.isLive {
                Rectangle().fill(YapDeckInk.orange).frame(width: 6, height: 13)
            }
            YapDeckLevelBars(
                levels: data.phase.isLive ? meter.history.levels : [],
                color: YapDeckInk.keyInkDark, accent: YapDeckInk.orange, dim: Color.black.opacity(0.16)
            )
            .frame(width: 58, height: 18)
        }
        .padding(.horizontal, 13)
        .frame(height: 42)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.045)))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    LinearGradient(colors: [Color.black.opacity(0.12), Color.white], startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.75)
        )
        .accessibilityIdentifier("ambient_deck_live_line")
    }
}
