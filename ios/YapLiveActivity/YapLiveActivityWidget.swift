import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit
import YapCore

/// Everything the extension offers: the Live Activity, the four controls, and the seven
/// widgets.
///
/// That is twelve, and a bundle's body takes ten at most. So the controls and the widgets
/// are bundles of their own, and this one has three children however many of either
/// there come to be.
@main
struct YapLiveActivityWidgetBundle: WidgetBundle {
    var body: some Widget {
        YapLiveActivityWidget()
        // Controls are newer than the app's deployment target.
        if #available(iOS 18.0, *) {
            YapControlsWidgetBundle().body
        }
        YapHomeAndLockWidgetsBundle().body
    }
}

/// The controls: Yap Dictate, Yap Meeting, Yap Ambient and Yap Camera.
@available(iOS 18.0, *)
struct YapControlsWidgetBundle: WidgetBundle {
    var body: some Widget {
        YapDictateControl()
        YapMeetingControl()
        YapAmbientControl()
        YapCameraControl()
    }
}

/// The widgets, in the order the gallery lists them.
struct YapHomeAndLockWidgetsBundle: WidgetBundle {
    var body: some Widget {
        YapLaunchpadWidget()
        YapQuickCatchUpWidget()
        YapDictationWidget()
        YapVibesWidget()
        YapVoiceRhythmWidget()
        YapVisualNotesWidget()
        YapComputeStatusWidget()
    }
}

/// Yap in the Dynamic Island and on the Lock Screen while Ambient Listening, a meeting
/// recording or the keyboard voice bridge is running, and for an Action Button dictation
/// from the first word to "Pasted into Notes".
///
/// A dictation and a meeting are recordings, and look like one: the session's symbol and
/// name, a red dot, a running clock, a waveform strip, and Pause, Done (or Stop) and the
/// rest underneath. A dictation shows no words while it records. It is transcribed once
/// it is stopped, and the result arrives as a banner that opens the Dynamic Island.
///
/// Every session has its own symbol, the same one in the compact, minimal and expanded
/// Dynamic Island and on the Lock Screen: a microphone for a dictation, a waveform for
/// Ambient Listening, people for a meeting, a keyboard for the voice bridge.
///
/// Monochrome throughout. The only color is red, for the dot and the waveform, and only
/// while a capture is taking audio in. The keyboard voice bridge is standing by, not
/// recording, so it gets neither the dot nor a running clock: "Yap Keyboard", a still
/// "Ready", and one button to turn it off. It carries nothing that was said, so Privacy
/// Lock never shows on it.
///
/// On the Always-On display (`isLuminanceReduced`) everything that moves or asks to be
/// pressed goes away: a dim dot that does not pulse, the name, the clock, and a still
/// outline of a waveform.
///
/// A session that a paired computer is running has an activity of its own, drawn by the
/// same widget (`attributes.isRemoteMac`, further down under "A Paired Computer's
/// Session"). It leads with a computer and that computer's name wherever this iPhone's
/// own shows its session's symbol, so the two are told apart at a glance when both are up.
struct YapLiveActivityWidget: Widget {
    /// Tapping the activity itself opens Yap on the session it shows, or on the whole
    /// Quick Catch-Up while its bullets are showing. A paired computer's opens the
    /// Ambient tab, where that computer's card is.
    private static func openURL(for context: ActivityViewContext<YapLiveActivityAttributes>) -> URL? {
        if context.attributes.isRemoteMac {
            return URL(string: "yap://ambient")
        }
        return context.state.showingCatchUp ? YapLiveActivityAction.catchUp.url : URL(string: "yap://live-session")
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: YapLiveActivityAttributes.self) { context in
            Group {
                if context.attributes.isRemoteMac {
                    YapRemoteLockScreenView(
                        identity: context.attributes.identity,
                        state: context.state,
                        isStale: context.isStale
                    )
                } else {
                    YapLockScreenActivityView(state: context.state)
                }
            }
            .activitySystemActionForegroundColor(.white)
            .widgetURL(Self.openURL(for: context))
        } dynamicIsland: { context in
            let state = context.state
            let remote: YapLiveActivityIdentity? = context.attributes.isRemoteMac ? context.attributes.identity : nil
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    if let remote {
                        YapRemoteBadge(name: remote.remoteDisplayName)
                            .environment(\.yapInExpandedIsland, true)
                            .padding(.leading, 4)
                    } else {
                        YapIslandLeading(state: state)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Group {
                        if let remote {
                            // The clock, and the cross that sends this activity away.
                            YapRemoteTrailing(identity: remote, state: state, isStale: context.isStale)
                        } else {
                            YapLiveTrailing(state: state)
                        }
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.9))
                    // A computer's has the cross after its clock (28), and a clock of ten
                    // hours and more is 66 points wide: 96 is what that takes. Less would
                    // not give the badge more, the camera is what bounds it.
                    .frame(maxWidth: remote == nil ? 80 : 96, alignment: .trailing)
                    .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if let remote {
                        YapRemoteIslandBottom(state: state, identity: remote, isStale: context.isStale)
                    } else {
                        YapIslandBottom(state: state)
                    }
                }
            } compactLeading: {
                if remote != nil {
                    // A computer, where this iPhone's own session shows a waveform or people.
                    HStack(spacing: 4) {
                        YapRemoteGlyph(isDimmed: state.isPaused || context.isStale)
                        YapLiveDot(isVisible: state.showsLiveDot && !context.isStale)
                    }
                    .padding(.leading, 2)
                } else {
                HStack(spacing: 4) {
                    if state.mode == .dictating {
                        // Recording: the dot leads, as it does in Voice Memos.
                        YapLiveDot(isVisible: state.showsLiveDot, pulses: true)
                    }
                    YapLiveGlyph(
                        symbolName: state.mode == .completed ? state.titleSymbolName : state.mode.symbolName,
                        mode: state.mode,
                        isDimmed: state.pausedByUser
                    )
                    if state.mode != .dictating, state.mode != .completed {
                        YapLiveDot(isVisible: state.showsLiveDot)
                    }
                }
                .padding(.leading, 2)
                }
            } compactTrailing: {
                switch state.mode {
                case _ where remote != nil:
                    // The session's own symbol, then its clock: which kind it is, and how long.
                    HStack(spacing: 3) {
                        Image(systemName: state.mode.symbolName)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.7))
                        YapLiveTimer(state: state)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white.opacity(context.isStale ? 0.6 : 0.9))
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: 62)
                case .completed:
                    Image(systemName: state.resultMarkSymbolName)
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.white.opacity(0.9))
                case _ where state.isWorking:
                    // A dictation being transcribed, or a meeting being saved.
                    YapWorkingIndicator()
                        .font(.footnote.weight(.bold))
                case _ where state.pausedByUser || (state.isPaused && state.isPrivacyLocked):
                    // A clock that stands still reads as broken. The word does not. With
                    // Privacy Lock on it also stands in for the turn count below, which a
                    // locked activity never shows.
                    YapLiveStandby(text: "Paused")
                        .font(.footnote.weight(.medium))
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
                if remote != nil {
                    YapRemoteGlyph(isDimmed: state.isPaused || context.isStale)
                } else {
                HStack(spacing: 2) {
                    if state.mode == .dictating {
                        // The one session that is recording because of a button press.
                        YapLiveDot(isVisible: state.showsLiveDot, pulses: true)
                    }
                    YapLiveGlyph(
                        symbolName: state.mode == .completed ? state.resultMarkSymbolName : state.mode.symbolName,
                        mode: state.mode,
                        isDimmed: state.pausedByUser
                    )
                }
                }
            }
            .widgetURL(Self.openURL(for: context))
            .keylineTint(.white.opacity(0.35))
        }
    }
}

// MARK: - Lock Screen Banner

private struct YapLockScreenActivityView: View {
    let state: YapLiveActivityAttributes.ContentState
    /// The Always-On display: the iPhone is lying dimmed on a desk.
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        Group {
            if isLuminanceReduced {
                YapAlwaysOnView(state: state)
            } else {
                // The Lock Screen gives a Live Activity at most 160 points of height; these
                // spacings leave room for the waveform and a line, or four lines of Catch-Up.
                VStack(alignment: .leading, spacing: state.showsCatchUpBullets ? 8 : 9) {
                    if state.mode == .completed {
                        YapDictationResult(state: state)
                    } else {
                        YapLiveHeader(state: state)
                        YapLiveBody(state: state)
                        YapLiveButtons(state: state)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        // Catch-Up gives up a little margin for a fourth line of text.
        .padding(.vertical, state.showsCatchUpBullets && !isLuminanceReduced ? 10 : 12)
        // Darker on the Always-On display, where a lit surface costs battery.
        .activityBackgroundTint(Color.black.opacity(isLuminanceReduced ? 0.85 : 0.5))
    }
}

/// The header of a session: its symbol and name, the recording dot, and the clock.
private struct YapLiveHeader: View {
    let state: YapLiveActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 7) {
            // The same symbol as in the Dynamic Island.
            Image(systemName: state.mode.symbolName)
                .font(.subheadline.weight(.semibold))
                .opacity(state.pausedByUser ? 0.6 : 1)
            Text(state.titleText)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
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
    }
}

/// What the Always-On display shows: which session it is, that it is recording, and for
/// how long. No words, no buttons, nothing that moves except the clock.
private struct YapAlwaysOnView: View {
    let state: YapLiveActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: state.titleSymbolName)
                    .font(.subheadline.weight(.semibold))
                Text(state.titleText)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                YapLiveDot(isVisible: state.showsLiveDot)
                Spacer(minLength: 8)
                if state.mode != .completed {
                    YapLiveTrailing(state: state)
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: 120, alignment: .trailing)
                }
            }
            .foregroundStyle(.white)

            if state.mode.capturesAudio {
                YapLiveWaveformView(bars: state.waveformBars, style: .still, height: 26)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Dynamic Island

/// The room the expanded Dynamic Island has under its header, and how it is spent.
///
/// Measured on a screenshot of Build 9 on an iPhone 402 points wide. The island stops
/// growing at 160 points. Its header ends 40 points down and the bottom region starts at
/// 49. What is drawn there is cut off 147 points down, 13 above the island's lower edge:
/// the bottom region has 97 points and no more. The cut is round at its corners: 3 points
/// above its lower edge it is already 32 points in from the island's side.
///
/// Build 9 put 108 there for a paired computer's Catch-Up (2, the label 14, 8, the
/// bullets 44, 8, the buttons 32), so the buttons lost their lower third. This iPhone's
/// own Catch-Up came to 97, and its two lines with their counts to 97 as well.
///
/// What is spent now, from the top: 2, the body, 6, the buttons (28), and 4. This iPhone's
/// Catch-Up is three bullets (51) and makes 91. A computer's is its label and two bullets
/// (14 and 33, 5 apart) and makes 92; with a third bullet under the label it would make
/// 109, which the island does not have. The tallest of the rest is this iPhone's two
/// lines with their counts, at 93. The buttons end 7 points or more above the cut.
private enum YapIslandMetrics {
    /// Between the body and the buttons, and between the rows of a computer's body.
    static let spacing: CGFloat = 6
    /// The same, with a computer's Catch-Up showing: its label sits close over its lines.
    static let catchUpSpacing: CGFloat = 5
    /// Off each side: with the 4 below, the outer buttons' round ends stay well inside
    /// the island's own round corners.
    static let sideInset: CGFloat = 6
    static let topInset: CGFloat = 2
    static let bottomInset: CGFloat = 4
    /// Three bullets of one line each, 2 apart: 51, and 2 to spare, so that half a point
    /// of rounding does not cost the third.
    static let catchUpHeight: CGFloat = 53
    /// Two bullets of one line each, 2 apart, under "Catch-Up · 15m": 33.3, and as much
    /// to spare.
    static let remoteCatchUpHeight: CGFloat = 36
    /// A dictation's result, which has no buttons under it: 2 above it and 4 below.
    static let resultHeight: CGFloat = 88
}

/// Set on what is drawn in the expanded Dynamic Island. The pieces that are on the Lock
/// Screen too read it to take the smaller of their two sizes: the buttons, the bullets of
/// Quick Catch-Up and the computer's badge.
private struct YapInExpandedIslandKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var yapInExpandedIsland: Bool {
        get { self[YapInExpandedIslandKey.self] }
        set { self[YapInExpandedIslandKey.self] = newValue }
    }
}

/// The expanded Dynamic Island's leading corner: the session's symbol and name.
private struct YapIslandLeading: View {
    let state: YapLiveActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: state.mode == .completed ? state.titleSymbolName : state.mode.symbolName)
                .font(.subheadline.weight(.semibold))
                .opacity(state.pausedByUser ? 0.6 : 1)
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
}

/// The expanded Dynamic Island under its header: the waveform or the latest line, and the
/// buttons. A result has neither; it is what the island opens on when a dictation is done.
private struct YapIslandBottom: View {
    let state: YapLiveActivityAttributes.ContentState
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        VStack(alignment: .leading, spacing: YapIslandMetrics.spacing) {
            if state.mode == .completed {
                // A title of two lines over two lines of text and the small print is 100
                // points tall, which the island does not have: the small print
                // gives up its second line first, then what was said does.
                YapHeightCap(maximum: YapIslandMetrics.resultHeight) {
                    ViewThatFits(in: .vertical) {
                        YapDictationResult(state: state)
                        YapDictationResult(state: state, detailLineLimit: 1)
                        YapDictationResult(state: state, textLineLimit: 1, detailLineLimit: 1)
                    }
                }
                .clipped()
            } else if isLuminanceReduced {
                if state.mode.capturesAudio {
                    YapLiveWaveformView(bars: state.waveformBars, style: .still, height: 24)
                }
            } else {
                // About as tall as the latest line it stands in for: three bullets of
                // one line each, or one of two.
                YapLiveBody(state: state, catchUpHeight: YapIslandMetrics.catchUpHeight, waveformHeight: 28)
                YapLiveButtons(state: state)
            }
        }
        .padding(.horizontal, YapIslandMetrics.sideInset)
        .padding(.top, YapIslandMetrics.topInset)
        .padding(.bottom, YapIslandMetrics.bottomInset)
        .environment(\.yapInExpandedIsland, true)
    }
}

// MARK: - A Paired Computer's Session

// The activity of a session that is running on a paired computer, not here. Everything on
// it comes from what that computer said, by way of Yap: the state is built in the app
// (`YapLiveActivityContent.remoteMac`), and with Privacy Lock on it holds the lock text and
// nothing that was said. This side only draws it.
//
// Its buttons are one intent (`YapRemoteSessionControlIntent`) told which button, which
// computer and which session. It runs in Yap with Yap closed, the control goes to that
// computer, and the activity is redrawn in place.

/// The symbol that says "this one is a computer's": the compact and minimal island.
private struct YapRemoteGlyph: View {
    var isDimmed = false

    var body: some View {
        Image(systemName: "laptopcomputer")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white.opacity(isDimmed ? 0.6 : 1))
            .accessibilityLabel("Paired computer")
    }
}

/// Which computer is listening: the symbol and its name in a capsule. The name is the one
/// the user gave it, read at runtime; nothing here names a product.
///
/// In the expanded Dynamic Island it stands beside the camera, and the camera is what
/// bounds it: on an iPhone 402 points wide the capsule was 99 points wide with its name
/// cut short, whatever is on the other side. Build 9 left the name 58 of them, and a name
/// of eleven letters is 78 wide. There the capsule is trimmer and its symbol smaller,
/// which leaves the name 65, and the name is drawn smaller before it is cut short: 84
/// points of name fit.
private struct YapRemoteBadge: View {
    let name: String
    @Environment(\.yapInExpandedIsland) private var inIsland

    var body: some View {
        HStack(spacing: inIsland ? 4 : 5) {
            Image(systemName: "laptopcomputer")
                .font(.caption.weight(.semibold))
                .imageScale(inIsland ? .small : .medium)
            Text(name)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .minimumScaleFactor(inIsland ? 0.78 : 1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, inIsland ? 7 : 8)
        .padding(.vertical, inIsland ? 3 : 4)
        .background(Color.white.opacity(0.16), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("On \(name)")
    }
}

/// Opposite the badge: the session's clock, and the cross that sends this activity away
/// for the session. The clock is the system's, so it goes on counting between updates.
private struct YapRemoteTrailing: View {
    let identity: YapLiveActivityIdentity
    let state: YapLiveActivityAttributes.ContentState
    /// Yap has not been able to bring this up to date for a while. It only can while it
    /// is running, so what is shown may be old: it steps back, and says so to VoiceOver.
    let isStale: Bool
    var showsDismiss = true
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        HStack(spacing: 6) {
            YapLiveTimer(state: state)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .opacity(isStale ? 0.6 : 1)
                .accessibilityHint(isStale ? "May be out of date" : "")
            // Nothing asks to be pressed on the Always-On display.
            if showsDismiss, !isLuminanceReduced {
                YapRemoteButton(.dismiss, identity: identity) {
                    Image(systemName: YapRemoteMacActivityButton.dismiss.symbolName)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.14), in: Circle())
                        .contentShape(Circle())
                }
            }
        }
    }
}

/// The session's own symbol and name ("Meeting", "Meeting Paused", "Ambient") and the
/// recording dot: what the computer is doing, under which computer it is.
private struct YapRemoteModeRow: View {
    let state: YapLiveActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: state.mode.symbolName)
                .font(.footnote.weight(.semibold))
                .opacity(state.isPaused ? 0.6 : 1)
            Text(state.titleText)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
            YapLiveDot(isVisible: state.showsLiveDot && !isStale)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white.opacity(isStale ? 0.7 : 1))
        .accessibilityElement(children: .combine)
    }
}

/// "Catch-Up · 5m" while the bullets are showing: beside the badge on the Lock Screen,
/// over the bullets in the expanded Dynamic Island.
private struct YapRemoteCatchUpLabel: View {
    let state: YapLiveActivityAttributes.ContentState

    var body: some View {
        Text("Catch-Up · \(state.catchUpWindowMinutes)m")
            .font(.caption.weight(.medium))
            .foregroundStyle(.white.opacity(0.6))
            .lineLimit(1)
            .accessibilityLabel("Catch-Up, last \(state.catchUpWindowMinutes) minutes")
    }
}

/// The latest line the computer heard and how many moments were marked, or Quick Catch-Up
/// once its button was pressed. Locked, either is the lock text: the app never puts what
/// was said into a locked activity (`YapLiveActivityContent.remoteMac`).
private struct YapRemoteBody: View {
    let state: YapLiveActivityAttributes.ContentState
    var catchUpHeight: CGFloat = 56
    var lineLimit = 2

    var body: some View {
        if state.showsCatchUpBullets {
            YapCatchUpBullets(bullets: state.catchUpBullets, maximumHeight: catchUpHeight)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if state.isPrivacyLocked {
                    Image(systemName: "lock.fill")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.7))
                }
                Text(state.bodyText)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(isQuietLine ? 0.7 : 1))
                    .lineLimit(lineLimit)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let marked = state.shownBookmarkCount {
                    HStack(spacing: 3) {
                        Image(systemName: "bookmark.fill")
                            .imageScale(.small)
                        Text("\(marked)")
                    }
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.55))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(marked) marked")
                }
            }
        }
    }

    /// Yap's own words, not something that was said.
    private var isQuietLine: Bool {
        state.latestSnippet == nil || state.isPrivacyLocked || state.catchUpNotice != nil
    }
}

/// One button of a paired computer's activity: the intent that carries it, around a label.
private struct YapRemoteButton<Label: View>: View {
    let button: YapRemoteMacActivityButton
    let identity: YapLiveActivityIdentity
    let label: Label

    init(_ button: YapRemoteMacActivityButton, identity: YapLiveActivityIdentity, @ViewBuilder label: () -> Label) {
        self.button = button
        self.identity = identity
        self.label = label()
    }

    var body: some View {
        Button(
            intent: YapRemoteSessionControlIntent(
                button,
                computer: identity.remoteMacId ?? "",
                session: identity.remoteSessionId ?? ""
            )
        ) {
            label
        }
        .buttonStyle(.plain)
        .accessibilityLabel(button.accessibilityLabel(computerName: identity.remoteDisplayName))
    }
}

/// The row of buttons: Catch-Up (or Live), Meeting or Pause/Resume, Mark, Stop. Each goes
/// to the computer this activity is for, and to no other.
private struct YapRemoteButtons: View {
    let identity: YapLiveActivityIdentity
    let state: YapLiveActivityAttributes.ContentState
    @Environment(\.yapInExpandedIsland) private var inIsland

    var body: some View {
        YapPillRow(spacing: 6) {
            ForEach(YapRemoteMacActivityButton.row(for: state), id: \.self) { button in
                YapRemoteButton(button, identity: identity) {
                    YapLivePill(
                        title: button.title,
                        systemImage: button.symbolName,
                        symbolColor: button == .stop ? .red : .white
                    )
                }
            }
        }
        .frame(height: YapLivePill.height(inIsland: inIsland))
    }
}

/// The Lock Screen banner of a paired computer's session.
///
/// The Lock Screen gives a Live Activity 160 points. With 12 of padding above and below:
/// the badge and the clock (24), what the computer is doing (18), two lines of what it
/// heard (40) and the buttons (32), 7 apart. Catch-Up needs the room of the second row,
/// so its label moves up beside the badge and three one-line bullets take its place.
private struct YapRemoteLockScreenView: View {
    let identity: YapLiveActivityIdentity
    let state: YapLiveActivityAttributes.ContentState
    let isStale: Bool
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                YapRemoteBadge(name: identity.remoteDisplayName)
                if state.showingCatchUp, !isLuminanceReduced {
                    YapRemoteCatchUpLabel(state: state)
                        .layoutPriority(1)
                }
                Spacer(minLength: 8)
                // A timer's text takes all the width it is offered, which would leave the
                // computer's name none: it is held to what a clock needs.
                YapRemoteTrailing(identity: identity, state: state, isStale: isStale)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .frame(maxWidth: 112, alignment: .trailing)
            }
            .frame(height: 24)
            if isLuminanceReduced {
                // Always-On: which computer, what it is doing and for how long. No words
                // and no buttons.
                YapRemoteModeRow(state: state, isStale: isStale)
            } else {
                if !state.showingCatchUp {
                    YapRemoteModeRow(state: state, isStale: isStale)
                }
                YapRemoteBody(state: state, catchUpHeight: 64)
                YapRemoteButtons(identity: identity, state: state)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .activityBackgroundTint(Color.black.opacity(isLuminanceReduced ? 0.85 : 0.5))
    }
}

/// The expanded Dynamic Island under the badge and the clock: what the computer is doing
/// and one line of what it heard, or Quick Catch-Up, and the buttons.
///
/// Quick Catch-Up is its label and two bullets here. A third does not fit over the buttons
/// (`YapIslandMetrics`); the Lock Screen has the room for all three.
private struct YapRemoteIslandBottom: View {
    let state: YapLiveActivityAttributes.ContentState
    let identity: YapLiveActivityIdentity
    let isStale: Bool
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        VStack(
            alignment: .leading,
            spacing: state.showingCatchUp ? YapIslandMetrics.catchUpSpacing : YapIslandMetrics.spacing
        ) {
            if state.showingCatchUp, !isLuminanceReduced {
                YapRemoteCatchUpLabel(state: state)
            } else {
                YapRemoteModeRow(state: state, isStale: isStale)
            }
            if !isLuminanceReduced {
                YapRemoteBody(state: state, catchUpHeight: YapIslandMetrics.remoteCatchUpHeight, lineLimit: 1)
                YapRemoteButtons(identity: identity, state: state)
            }
        }
        .padding(.horizontal, YapIslandMetrics.sideInset)
        .padding(.top, YapIslandMetrics.topInset)
        .padding(.bottom, YapIslandMetrics.bottomInset)
        .environment(\.yapInExpandedIsland, true)
    }
}

// MARK: - Pieces

/// The session's symbol in the compact and minimal Dynamic Island, where there is no title
/// next to it. The keyboard voice bridge's is dimmed: it is standing by, not capturing.
private struct YapLiveGlyph: View {
    let symbolName: String
    let mode: YapLiveSessionMode
    /// A paused recording's symbol steps back, like the voice bridge's.
    var isDimmed = false

    var body: some View {
        Image(systemName: symbolName)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white.opacity(mode == .voiceBridge || isDimmed ? 0.6 : 1))
    }
}

/// The small red recording dot. Keeps its space when hidden so nothing shifts.
private struct YapLiveDot: View {
    let isVisible: Bool
    /// A dictation's dot breathes while the microphone is open.
    var pulses = false
    /// On the Always-On display it is dim and still: nothing there should move.
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        Group {
            if pulses, !isLuminanceReduced {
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
        .opacity(isVisible ? (isLuminanceReduced ? 0.6 : 1) : 0)
        .accessibilityLabel(isVisible ? "Recording" : "")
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
        if state.isWorking {
            YapWorkingIndicator()
        } else if state.mode == .voiceBridge {
            YapLiveStandby(text: state.isPaused ? "Paused" : standbyText)
        } else {
            YapLiveTimer(state: state)
        }
    }
}

/// A recording is being transcribed. A Live Activity cannot spin a progress ring; three
/// dots that light up in turn say the same, and stand still on the Always-On display.
private struct YapWorkingIndicator: View {
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        Image(systemName: "ellipsis")
            .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !isLuminanceReduced)
            .foregroundStyle(.white.opacity(0.85))
            .accessibilityLabel("Working")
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

    /// How many lines what was said may take, and the small print under it. The expanded
    /// Dynamic Island asks for fewer when the rest is tall.
    var textLineLimit = 2
    var detailLineLimit = 2

    /// A dictation that produced text shows it. A saved meeting has none to show.
    private var showsText: Bool {
        state.completion?.hasText == true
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
                        .lineLimit(textLineLimit)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            if let detail = state.completion?.detail {
                Text(detail)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(detailLineLimit)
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
        if let frozen = state.frozenElapsedText {
            // Paused: the time recorded so far, standing still.
            Text(frozen)
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.6))
                .accessibilityLabel("Paused at \(frozen)")
        } else if state.isPaused {
            Text("Paused")
        } else {
            // From the start moved later by the pauses, so it shows the time recorded.
            Text(
                timerInterval: state.timerStart...state.timerStart.addingTimeInterval(24 * 60 * 60),
                countsDown: false
            )
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
        }
    }
}

/// The recording's waveform strip: the last few seconds of the microphone's level as
/// sixteen rounded bars, the newest on the right. One bar for each level in the state,
/// drawn as it is: what is on screen is what was measured.
///
/// Red while audio is being taken in, as in Voice Memos. Paused it turns a dim white and
/// stops; while a dictation is transcribed it is white. On the Always-On display it is a
/// still outline that does not follow the level at all, so nothing there is redrawn.
struct YapLiveWaveformView: View {
    enum Style {
        case recording
        case paused
        /// Stopped; the recording is being transcribed.
        case working
        /// The Always-On display.
        case still
    }

    /// 0...1 each, oldest first.
    let bars: [Double]
    var style: Style = .recording
    var height: CGFloat = 30

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    /// What the Always-On display draws instead of the live level.
    private static let stillOutline: [Double] = [
        0.18, 0.32, 0.5, 0.28, 0.62, 0.4, 0.78, 0.46, 0.3, 0.66, 0.52, 0.24, 0.44, 0.7, 0.36, 0.2
    ]

    private var resolvedStyle: Style {
        isLuminanceReduced ? .still : style
    }

    /// How wide a bar is. Sixteen of them, evenly spaced, carry the strip in the Dynamic
    /// Island and on the Lock Screen alike: wide enough to have some weight against the
    /// gaps between them, narrow enough to stay bars.
    private static let barWidth: CGFloat = 5

    /// The sixteen levels to draw. Nothing is made up between them.
    private var drawn: [Double] {
        resolvedStyle == .still ? Self.stillOutline : bars
    }

    private func color(at index: Int, of count: Int) -> Color {
        // Older audio fades toward the left.
        let age = count > 1 ? Double(index) / Double(count - 1) : 1
        switch resolvedStyle {
        case .recording: return Color.red.opacity(0.45 + 0.55 * age)
        case .paused: return Color.white.opacity(0.3)
        case .working: return Color.white.opacity(0.35 + 0.3 * age)
        case .still: return Color.white.opacity(0.4)
        }
    }

    var body: some View {
        let levels = drawn
        HStack(alignment: .center, spacing: 0) {
            ForEach(Array(levels.enumerated()), id: \.offset) { index, level in
                Capsule()
                    .fill(color(at: index, of: levels.count))
                    .frame(
                        width: Self.barWidth,
                        height: max(Self.barWidth, height * CGFloat(min(1, max(0, level))))
                    )
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: height)
        .animation(resolvedStyle == .recording ? .linear(duration: 0.25) : nil, value: bars)
        .accessibilityHidden(true)
    }
}

/// Quick Catch-Up in the activity: up to three short lines. Each gets two lines of text
/// when they all fit in `maximumHeight`, and one line ending in an ellipsis when they do
/// not, so nothing is ever cut off halfway through a line.
///
/// When one line each is still too tall (a small `maximumHeight`, or larger text), the
/// last bullet is left out whole, and then the second. `ViewThatFits` draws its last
/// choice whether it fits or not, so the last choice is the shortest there is, and the
/// whole is clipped to `maximumHeight`. Build 9 ended on all three: given 44 points in
/// the expanded Dynamic Island they took 53, the last 9 of them over the buttons.
///
/// In the expanded Dynamic Island the lines are a point closer together.
private struct YapCatchUpBullets: View {
    let bullets: [String]
    let maximumHeight: CGFloat
    @Environment(\.yapInExpandedIsland) private var inIsland

    var body: some View {
        YapHeightCap(maximum: maximumHeight) {
            ViewThatFits(in: .vertical) {
                list(linesEach: 2)
                list(linesEach: 1)
                list(first: 2, linesEach: 1)
                list(first: 1, linesEach: 1)
            }
        }
        .clipped()
    }

    private func list(first count: Int? = nil, linesEach: Int) -> some View {
        VStack(alignment: .leading, spacing: inIsland ? 2 : 3) {
            ForEach(Array(bullets.prefix(count ?? bullets.count).enumerated()), id: \.offset) { _, bullet in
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
///
/// It never reports more than `maximum`, but content that is taller is still drawn at its
/// own height, over whatever is below: follow it with `clipped()`.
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
    var waveformHeight: CGFloat = 34

    var body: some View {
        if state.showsCatchUpBullets {
            YapCatchUpBullets(bullets: state.catchUpBullets, maximumHeight: catchUpHeight)
        } else if state.mode == .dictating {
            dictation
        } else if state.showsWaveform {
            meeting
        } else {
            latestLine
        }
    }

    private var waveformStyle: YapLiveWaveformView.Style {
        if state.isWorking { return .working }
        return state.isPaused ? .paused : .recording
    }

    /// A dictation records first and is transcribed afterwards, so there are no words
    /// here: the waveform says that Yap hears you.
    private var dictation: some View {
        VStack(alignment: .leading, spacing: 4) {
            YapLiveWaveformView(bars: state.waveformBars, style: waveformStyle, height: waveformHeight)
            if let countdown = state.countdownText {
                // A quiet dictation is about to finish by itself. Speaking again takes
                // this away.
                Text(countdown)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.8))
                    .accessibilityLabel("Finishing in \(state.finishCountdown ?? 0) seconds. Keep talking to continue.")
            }
        }
    }

    /// A meeting: the waveform, and under it one line of what was just said (or the lock
    /// text) with the session's counts.
    private var meeting: some View {
        VStack(alignment: .leading, spacing: 6) {
            YapLiveWaveformView(bars: state.waveformBars, style: waveformStyle, height: waveformHeight - 8)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if state.isPrivacyLocked {
                    Image(systemName: "lock.fill")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.7))
                }
                Text(state.bodyText)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(isQuietLine ? 0.7 : 1))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let countText = state.countText {
                    counts(countText)
                        .layoutPriority(1)
                }
            }
        }
    }

    /// "12 turns" and the marked moments. Not drawn at all with Privacy Lock on
    /// (`countText` is `nil` then): how much was said is not for the Lock Screen either.
    private func counts(_ countText: String) -> some View {
        HStack(spacing: 10) {
            Text(countText)
            if let marked = state.shownBookmarkCount {
                HStack(spacing: 3) {
                    Image(systemName: "bookmark.fill")
                        .imageScale(.small)
                    Text("\(marked)")
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(marked) marked")
            }
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.white.opacity(0.55))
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

            if let countText = state.countText {
                counts(countText)
            }
        }
    }

    /// Yap's own words, not something that was said.
    private var isQuietLine: Bool {
        state.latestSnippet == nil || state.isPrivacyLocked || state.catchUpNotice != nil
    }
}

/// Every button runs in place, from the Lock Screen too, and Yap stays closed: Catch-Up
/// swaps the latest line for the summary, Meeting starts a recording, Pause, Mark and Stop
/// do what they say. A dictation has Pause, Done and Cancel instead.
private struct YapLiveButtons: View {
    let state: YapLiveActivityAttributes.ContentState

    @Environment(\.yapInExpandedIsland) private var inIsland

    private var actions: [YapLiveActivityAction] {
        state.actions
    }

    /// Nothing left to decide once a dictation is being transcribed, or a meeting has
    /// been stopped and its last words are on their way.
    private var isSettled: Bool {
        state.isWorking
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
        .frame(height: YapLivePill.height(inIsland: inIsland))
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
        case .pauseDictation, .resumeDictation:
            Button(intent: YapTogglePauseDictationLiveIntent(pauses: action == .pauseDictation)) {
                YapLivePill(action)
            }
            .buttonStyle(.plain)
        case .pauseSession, .resumeSession:
            Button(intent: YapTogglePauseSessionLiveIntent(pauses: action == .pauseSession)) {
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
    // Plain numbers, read by `YapPillRow`, whose `Layout` methods do not run on the main
    // actor. A view's members are main-actor isolated by default; these are not.
    nonisolated static let height: CGFloat = 32
    /// In the expanded Dynamic Island, where every point of height is counted
    /// (`YapIslandMetrics`). The Lock Screen keeps 32.
    nonisolated static let islandHeight: CGFloat = 28
    /// The least room a label keeps on each side inside its capsule.
    nonisolated static let minimumInset: CGFloat = 8

    nonisolated static func height(inIsland: Bool) -> CGFloat {
        inIsland ? islandHeight : height
    }

    @Environment(\.yapInExpandedIsland) private var inIsland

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

    /// A button that is not one of this iPhone's own session's: a paired computer's.
    init(title: String, systemImage: String, symbolColor: Color = .white) {
        self.title = title
        self.systemImage = systemImage
        self.symbolColor = symbolColor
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
        .frame(height: Self.height(inIsland: inIsland))
        .background(Color.white.opacity(isProminent ? 0.92 : 0.14), in: Capsule())
        .contentShape(Capsule())
    }
}
