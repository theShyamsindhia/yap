import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit
import YapCore

@main
struct YapLiveActivityWidgetBundle: WidgetBundle {
    var body: some Widget {
        YapLiveActivityWidget()
        if #available(iOS 18.0, *) {
            YapDictateControl()
        }
    }
}

/// Yap in the Dynamic Island and on the Lock Screen while Ambient Listening, a meeting
/// recording or the keyboard voice bridge is running, and for an Action Button dictation
/// from the first word to "Pasted into Notes".
///
/// Every session has its own symbol, the same one in the compact, minimal and expanded
/// Dynamic Island and on the Lock Screen: a microphone for a dictation, a waveform for
/// Ambient Listening, people for a meeting, a keyboard for the voice bridge.
///
/// Monochrome throughout. The only color is the red dot, and it is only there while a
/// capture is taking audio in. The keyboard voice bridge is standing by, not recording, so
/// it gets neither the dot nor a running clock: "Yap Keyboard", a still "Ready", and one
/// button to turn it off. It carries nothing that was said, so Privacy Lock never shows on it.
struct YapLiveActivityWidget: Widget {
    /// Tapping the activity itself opens Yap on the session it shows, or on the whole
    /// Quick Catch-Up while its bullets are showing.
    private static func openURL(for state: YapLiveActivityAttributes.ContentState) -> URL? {
        state.showingCatchUp ? YapLiveActivityAction.catchUp.url : URL(string: "yap://live-session")
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: YapLiveActivityAttributes.self) { context in
            YapLockScreenActivityView(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.5))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(Self.openURL(for: context.state))
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Image(systemName: state.mode == .completed ? state.titleSymbolName : state.mode.symbolName)
                            .font(.subheadline.weight(.semibold))
                        // A result's title is a sentence; it goes in the wide region below.
                        Text(state.mode == .completed ? "Yap" : state.titleText)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        YapLiveDot(isVisible: state.showsLiveDot, pulses: state.mode == .dictating)
                    }
                    .foregroundStyle(.white)
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    YapLiveTrailing(state: state)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(maxWidth: 80, alignment: .trailing)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        if state.mode == .completed {
                            YapDictationResult(state: state)
                        } else {
                            // About as tall as the latest line it stands in for: three
                            // bullets of one line each, or one of two.
                            YapLiveBody(state: state, catchUpHeight: 56)
                            YapLiveButtons(state: state)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
                }
            } compactLeading: {
                HStack(spacing: 4) {
                    if state.mode == .dictating {
                        // Recording: the dot leads, as it does in Voice Memos.
                        YapLiveDot(isVisible: state.showsLiveDot, pulses: true)
                    }
                    YapLiveGlyph(
                        symbolName: state.mode == .completed ? state.titleSymbolName : state.mode.symbolName,
                        mode: state.mode
                    )
                    if state.mode != .dictating, state.mode != .completed {
                        YapLiveDot(isVisible: state.showsLiveDot)
                    }
                }
                .padding(.leading, 2)
            } compactTrailing: {
                switch state.mode {
                case .completed:
                    Image(systemName: state.resultMarkSymbolName)
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.white.opacity(0.9))
                case .dictating where !state.isListening:
                    Image(systemName: "ellipsis")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.white.opacity(0.8))
                case _ where state.isPaused:
                    Text("\(state.turnCount)")
                        .font(.footnote.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.8))
                case .voiceBridge:
                    // Standing by. A clock ticking here reads as a recording in progress.
                    YapLiveStandby(text: "Ready")
                        .font(.footnote.weight(.medium))
                default:
                    YapLiveTimer(state: state)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(maxWidth: 46)
                        .minimumScaleFactor(0.8)
                }
            } minimal: {
                HStack(spacing: 2) {
                    if state.mode == .dictating {
                        // The one session that is recording because of a button press.
                        YapLiveDot(isVisible: state.showsLiveDot, pulses: true)
                    }
                    YapLiveGlyph(
                        symbolName: state.mode == .completed ? state.resultMarkSymbolName : state.mode.symbolName,
                        mode: state.mode
                    )
                }
            }
            .widgetURL(Self.openURL(for: state))
            .keylineTint(.white.opacity(0.35))
        }
    }
}

// MARK: - Lock Screen Banner

private struct YapLockScreenActivityView: View {
    let state: YapLiveActivityAttributes.ContentState

    var body: some View {
        // The Lock Screen gives a Live Activity at most 160 points of height; these
        // spacings leave room for a two-line quote, or for four lines of Catch-Up.
        VStack(alignment: .leading, spacing: state.showsCatchUpBullets ? 8 : 9) {
            if state.mode == .completed {
                YapDictationResult(state: state)
            } else {
                HStack(spacing: 7) {
                    // The same symbol as in the Dynamic Island. A result has its own header.
                    Image(systemName: state.mode.symbolName)
                        .font(.subheadline.weight(.semibold))
                    Text(state.titleText)
                        .font(.subheadline.weight(.semibold))
                    YapLiveDot(isVisible: state.showsLiveDot, pulses: state.mode == .dictating)
                    if state.showingCatchUp {
                        // What the lines below are, and how far back they reach.
                        Text("Catch-Up · \(state.catchUpWindowMinutes)m")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                            .accessibilityLabel("Catch-Up, last \(state.catchUpWindowMinutes) minutes")
                    }
                    Spacer(minLength: 8)
                    YapLiveTrailing(state: state)
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: 120, alignment: .trailing)
                }
                .foregroundStyle(.white)

                YapLiveBody(state: state)
                YapLiveButtons(state: state)
            }
        }
        .padding(.horizontal, 16)
        // Catch-Up gives up a little margin for a fourth line of text.
        .padding(.vertical, state.showsCatchUpBullets ? 10 : 12)
    }
}

// MARK: - Pieces

/// The session's symbol in the compact and minimal Dynamic Island, where there is no title
/// next to it. The keyboard voice bridge's is dimmed: it is standing by, not capturing.
private struct YapLiveGlyph: View {
    let symbolName: String
    let mode: YapLiveSessionMode

    var body: some View {
        Image(systemName: symbolName)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white.opacity(mode == .voiceBridge ? 0.6 : 1))
    }
}

/// The small red recording dot. Keeps its space when hidden so nothing shifts.
private struct YapLiveDot: View {
    let isVisible: Bool
    /// A dictation's dot breathes while the microphone is open.
    var pulses = false

    var body: some View {
        Group {
            if pulses {
                Image(systemName: "circle.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(Color.red)
                    .symbolEffect(.pulse, options: .repeating, isActive: isVisible)
            } else {
                Circle()
                    .fill(Color.red)
            }
        }
        .frame(width: 6, height: 6)
        .opacity(isVisible ? 1 : 0)
        .accessibilityLabel(isVisible ? "Listening" : "")
        .accessibilityHidden(!isVisible)
    }
}

/// What sits opposite the title: the running time of a capture, a still word for the
/// keyboard voice bridge, or nothing once a dictation has stopped.
private struct YapLiveTrailing: View {
    let state: YapLiveActivityAttributes.ContentState
    /// What the voice bridge shows. Its title already says "Yap Keyboard".
    var standbyText = "Ready"

    var body: some View {
        if state.mode == .dictating, !state.isListening {
            // A Live Activity cannot spin a progress ring; this is on screen for a second.
            Image(systemName: "ellipsis")
                .accessibilityLabel("Working")
        } else if state.mode == .voiceBridge {
            YapLiveStandby(text: state.isPaused ? "Paused" : standbyText)
        } else {
            YapLiveTimer(state: state)
        }
    }
}

/// The voice bridge's stand-in for the timer: a quiet word that does not move.
private struct YapLiveStandby: View {
    let text: String

    var body: some View {
        Text(text)
            .foregroundStyle(.white.opacity(0.6))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }
}

/// Where a dictation went: "Pasted into Notes on Raj's MacBook Pro", what was said, and
/// the small print. Shown for a few seconds, with nothing to tap.
private struct YapDictationResult: View {
    let state: YapLiveActivityAttributes.ContentState

    private var showsText: Bool {
        state.completion?.isSuccess == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: state.titleSymbolName)
                    .font(.subheadline.weight(.semibold))
                Text(state.titleText)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(.white)

            if showsText {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if state.isPrivacyLocked {
                        Image(systemName: "lock.fill")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    Text(state.bodyText)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(state.isPrivacyLocked ? 0.7 : 0.9))
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            if let detail = state.completion?.detail {
                Text(detail)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(2)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Elapsed time, counted by the system so it keeps running without updates from Yap.
/// Only for a capture that is running: a dictation, Ambient Listening or a meeting.
private struct YapLiveTimer: View {
    let state: YapLiveActivityAttributes.ContentState

    var body: some View {
        if state.isPaused {
            Text("Paused")
        } else {
            Text(
                timerInterval: state.startedAt...state.startedAt.addingTimeInterval(24 * 60 * 60),
                countsDown: false
            )
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
        }
    }
}

/// Quick Catch-Up in the activity: up to three short lines. Each gets two lines of text
/// when they all fit in `maximumHeight`, and one line ending in an ellipsis when they do
/// not, so nothing is ever cut off halfway through a line.
private struct YapCatchUpBullets: View {
    let bullets: [String]
    let maximumHeight: CGFloat

    var body: some View {
        YapHeightCap(maximum: maximumHeight) {
            ViewThatFits(in: .vertical) {
                list(linesEach: 2)
                list(linesEach: 1)
            }
        }
    }

    private func list(linesEach: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(bullets.enumerated()), id: \.offset) { _, bullet in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•")
                        .foregroundStyle(.white.opacity(0.45))
                        .accessibilityHidden(true)
                    Text(bullet)
                        .foregroundStyle(.white.opacity(0.95))
                        .lineLimit(linesEach)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .font(.footnote)
    }
}

/// Offers its content `maximum` points of height and then takes only what the content
/// uses. A plain `frame(maxHeight:)` would stretch to the maximum and leave a gap.
private struct YapHeightCap: Layout {
    let maximum: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: maximum))
        return CGSize(width: proposal.width ?? size.width, height: min(size.height, maximum))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: bounds.origin,
            proposal: ProposedViewSize(width: bounds.width, height: maximum)
        )
    }
}

/// The latest line and the session's counts, or Quick Catch-Up once its button was
/// pressed. With Privacy Lock on either one is the lock text: the host app never puts
/// spoken words into a locked activity.
private struct YapLiveBody: View {
    let state: YapLiveActivityAttributes.ContentState
    /// How tall the Catch-Up bullets may be. The Lock Screen leaves 72 points for them
    /// under its 160-point limit: two bullets of two lines each (71 points), or three of one.
    var catchUpHeight: CGFloat = 72

    var body: some View {
        if state.showsCatchUpBullets {
            YapCatchUpBullets(bullets: state.catchUpBullets, maximumHeight: catchUpHeight)
        } else {
            latestLine
        }
    }

    private var latestLine: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if state.isPrivacyLocked {
                    Image(systemName: "lock.fill")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.7))
                }
                Text(state.bodyText)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(isQuietLine ? 0.7 : 1))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 10) {
                if let countdown = state.countdownText {
                    // A quiet dictation is about to finish by itself. Said quietly, where
                    // the word count was: speaking again takes it away.
                    Text(countdown)
                        .foregroundStyle(.white.opacity(0.8))
                        .accessibilityLabel("Finishing in \(state.finishCountdown ?? 0) seconds. Keep talking to continue.")
                } else {
                    Text(YapLiveActivityFormat.countLabel(state.turnCount, mode: state.mode))
                }
                if state.bookmarkCount > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "bookmark.fill")
                            .imageScale(.small)
                        Text("\(state.bookmarkCount)")
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(state.bookmarkCount) marked")
                }
            }
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.55))
        }
    }

    /// Yap's own words, not something that was said.
    private var isQuietLine: Bool {
        state.latestSnippet == nil || state.isPrivacyLocked || state.catchUpNotice != nil
    }
}

/// Every button runs in place, from the Lock Screen too, and Yap stays closed: Catch-Up
/// swaps the latest line for the summary, Meeting starts a recording, Mark and Stop do what
/// they say. A dictation has Done and Cancel instead.
private struct YapLiveButtons: View {
    let state: YapLiveActivityAttributes.ContentState

    private var actions: [YapLiveActivityAction] {
        YapLiveActivityAction.buttons(for: state.mode, showingCatchUp: state.showingCatchUp)
    }

    /// Nothing left to decide once a dictation's words are being cleaned up.
    private var isSettled: Bool {
        state.mode == .dictating && !state.isListening
    }

    var body: some View {
        YapPillRow(spacing: 6) {
            ForEach(actions, id: \.self) { action in
                button(for: action)
                    .accessibilityLabel(
                        state.mode == .voiceBridge ? action.title(for: state.mode) : action.accessibilityLabel
                    )
            }
        }
        .frame(height: YapLivePill.height)
        .opacity(isSettled ? 0.4 : 1)
        .disabled(isSettled)
    }

    @ViewBuilder
    private func button(for action: YapLiveActivityAction) -> some View {
        switch action {
        case .catchUp:
            Button(intent: YapRefreshCatchUpLiveIntent(showsCatchUp: true)) {
                YapLivePill(action)
            }
            .buttonStyle(.plain)
        case .liveLine:
            Button(intent: YapRefreshCatchUpLiveIntent(showsCatchUp: false)) {
                YapLivePill(action)
            }
            .buttonStyle(.plain)
        case .startMeeting:
            Button(intent: YapStartMeetingLiveIntent()) {
                YapLivePill(action)
            }
            .buttonStyle(.plain)
        case .markMoment:
            Button(intent: YapMarkMomentIntent()) {
                YapLivePill(action)
            }
            .buttonStyle(.plain)
        case .stopSession:
            Button(intent: YapStopSessionIntent()) {
                // Red means a recording is being stopped. The voice bridge is only turned off.
                YapLivePill(action, mode: state.mode, symbolColor: state.mode == .voiceBridge ? .white : .red)
            }
            .buttonStyle(.plain)
        case .finishDictation:
            Button(intent: FinishDictationLiveIntent()) {
                YapLivePill(action, isProminent: true)
            }
            .buttonStyle(.plain)
        case .cancelDictation:
            Button(intent: CancelDictationLiveIntent()) {
                YapLivePill(action)
            }
            .buttonStyle(.plain)
        }
    }
}

/// Lays the buttons out in one row that fills the width. How wide each one is comes from
/// `YapLiveActivityAction.buttonWidths`: equal when the labels allow it, by label when
/// there are four.
private struct YapPillRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let labels = subviews.map { $0.sizeThatFits(.unspecified) }
        let gaps = spacing * CGFloat(max(0, subviews.count - 1))
        let natural = labels.reduce(0) { $0 + $1.width } + gaps
        return CGSize(
            width: proposal.width ?? natural,
            height: proposal.height ?? (labels.map(\.height).max() ?? 0)
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let gaps = spacing * CGFloat(subviews.count - 1)
        let widths = YapLiveActivityAction.buttonWidths(
            labelWidths: subviews.map { Double($0.sizeThatFits(.unspecified).width) },
            available: Double(max(0, bounds.width - gaps)),
            minimumInset: Double(YapLivePill.minimumInset)
        )
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths) {
            subview.place(
                at: CGPoint(x: x, y: bounds.minY),
                proposal: ProposedViewSize(width: CGFloat(width), height: bounds.height)
            )
            x += CGFloat(width) + spacing
        }
    }
}

private struct YapLivePill: View {
    static let height: CGFloat = 32
    /// The least room a label keeps on each side inside its capsule.
    static let minimumInset: CGFloat = 8

    let title: String
    let systemImage: String
    var symbolColor: Color = .white
    /// The one main action: a white capsule with dark text.
    var isProminent = false

    /// - Parameter mode: the session the button is on. It changes Stop to Turn Off for the
    ///   keyboard voice bridge.
    init(
        _ action: YapLiveActivityAction,
        mode: YapLiveSessionMode? = nil,
        symbolColor: Color = .white,
        isProminent: Bool = false
    ) {
        self.title = mode.map(action.title(for:)) ?? action.buttonTitle
        self.systemImage = mode.map(action.symbolName(for:)) ?? action.symbolName
        self.symbolColor = symbolColor
        self.isProminent = isProminent
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .imageScale(.small)
                .foregroundStyle(isProminent ? Color.black : symbolColor)
            Text(title)
                .lineLimit(1)
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(isProminent ? Color.black : Color.white)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .background(Color.white.opacity(isProminent ? 0.92 : 0.14), in: Capsule())
        .contentShape(Capsule())
    }
}
