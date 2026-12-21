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
/// Session"). It leads with that computer's symbol wherever this iPhone's own shows its
/// session's symbol, so the two are told apart at a glance when both are up. The symbol is
/// the one chosen for that computer in Yap (`YapDeviceIconCatalog`), so two computers are
/// told apart as well. In the Dynamic Island it stands alone: beside the camera there is
/// no room for a name, and a name cut short says less than a symbol. The Lock Screen has
/// the width, and shows the name next to it.
///
/// The expanded Dynamic Island has a fixed room under its header, and the system cuts off
/// whatever is drawn below it. What goes there is counted in `YapExpandedIslandLayout`:
/// how many bullets, how tall each row, where the buttons end. The rows here are drawn at
/// those heights, and the text does not grow with the text size setting, so the buttons
/// are where the count says they are.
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
            // The banner has 160 points and is laid out to fill them at this text size.
            .yapActivityTextSize()
            .activitySystemActionForegroundColor(.white)
            .widgetURL(Self.openURL(for: context))
        } dynamicIsland: { context in
            let state = context.state
            let remote: YapLiveActivityIdentity? = context.attributes.isRemoteMac ? context.attributes.identity : nil
            // The symbol the computer goes by now: the state's, which follows the picker
            // while the activity is up, then the one the activity was started with.
            let remoteSymbol = remote?.resolvedRemoteIconSymbolName(current: state.remoteIconSymbolName)
                ?? YapDeviceIconCatalog.fallbackSymbolName
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Group {
                        if let remote {
                            // The symbol alone. The camera leaves about 100 points here,
                            // which cut a name short after six letters.
                            YapRemoteBadge(symbolName: remoteSymbol, name: remote.remoteDisplayName, showsName: false)
                                .padding(.leading, 4)
                        } else {
                            YapIslandLeading(state: state)
                        }
                    }
                    .yapActivityTextSize()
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
                    .yapActivityTextSize()
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Group {
                        if let remote {
                            YapRemoteIslandBottom(state: state, identity: remote, isStale: context.isStale)
                        } else {
                            YapIslandBottom(state: state)
                        }
                    }
                    .yapActivityTextSize()
                }
            } compactLeading: {
                if remote != nil {
                    // The computer's symbol, where this iPhone's own session shows a
                    // waveform or people.
                    HStack(spacing: 4) {
                        YapRemoteGlyph(symbolName: remoteSymbol, isDimmed: state.isPaused || context.isStale)
                        YapLiveDot(isVisible: state.showsLiveDot && !context.isStale)
                    }
                    .padding(.leading, 2)
                    .yapActivityTextSize()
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
                    YapRemoteGlyph(symbolName: remoteSymbol, isDimmed: state.isPaused || context.isStale)
                        .yapActivityTextSize()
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

/// The expanded Dynamic Island under its header, as `YapExpandedIslandLayout` counts it.
///
/// Measured on a screenshot of Build 9 on an iPhone 16 Pro (402 points wide). The island
/// is 374 points wide, 14 in from each side of the screen, and stops growing at 160 points
/// of height. Its header (the badge, the clock) ends 40 points down. The bottom region
/// starts at 49, 19 points in from the island's sides, which leaves it 336 of width. What
/// is drawn in it is cut off 147 points down, 13 above the island's lower edge, along a
/// line that is the island's own outline moved in by those 13: 3 points above the cut it
/// is already 32 points in from the island's side.
///
/// Build 9 put 108 points there for a paired computer's Catch-Up (2, the label 14, 8, the
/// bullets 44 and 9 more they were not counted for, 8, the buttons 32), so the buttons
/// lost their lower third. Now the most that is put there is 93: the buttons end 8 points
/// or more above the cut, for every state there is (`YapExpandedIslandLayout.clearance`,
/// and the test that goes through them).
private enum YapIslandMetrics {
    /// Between what is shown and the buttons under it.
    static let spacing = CGFloat(YapExpandedIslandLayout.spacing)
    static let sideInset = CGFloat(YapExpandedIslandLayout.sideInset)
    static let topInset = CGFloat(YapExpandedIslandLayout.topInset)
    static let bottomInset = CGFloat(YapExpandedIslandLayout.bottomInset)
    /// A dictation's result, which has no buttons under it.
    static let resultHeight = CGFloat(YapExpandedIslandLayout.resultMaximumHeight)
    /// The computer's badge beside the camera: as tall as the cross on the other side,
    /// so the header is no taller for it and the region below starts where it did.
    static let badgeSize = CGSize(width: 34, height: 22)
    /// The largest text size the Live Activity is drawn at. Its room does not grow with
    /// the text size setting: the island has 97 points under its header and the Lock
    /// Screen banner 160, and both are full at this size. A size up, the banner of a
    /// meeting would be 177 points tall and its buttons cut off.
    static let largestTextSize = DynamicTypeSize.large

    static func rowHeight(_ height: Double, if inIsland: Bool) -> CGFloat? {
        inIsland ? CGFloat(height) : nil
    }
}

private extension View {
    /// Holds the text of the Live Activity to the size its layout is counted for, in the
    /// Dynamic Island and on the Lock Screen alike: neither has more room for larger text.
    func yapActivityTextSize() -> some View {
        dynamicTypeSize(...YapIslandMetrics.largestTextSize)
    }

    /// What stands over the buttons in the expanded Dynamic Island: never taller than it
    /// is counted for, and what is over is cut off there, not drawn over the buttons.
    func yapIslandBody(_ state: YapLiveActivityAttributes.ContentState, owner: YapLiveActivityOwner) -> some View {
        frame(
            maxHeight: YapExpandedIslandLayout.maximumBodyHeight(for: state, owner: owner).map { CGFloat($0) },
            alignment: .top
        )
        .clipped()
    }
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
                // A title of two lines over two lines of text and two of small print is
                // 110 points tall, which the island does not have. Held to what it has,
                // the stack hands the room out by priority: the title keeps its lines,
                // then what was said, and the small print gives up its second line first.
                YapDictationResult(state: state)
                    .frame(maxHeight: YapIslandMetrics.resultHeight, alignment: .top)
                    .clipped()
            } else if isLuminanceReduced {
                if state.mode.capturesAudio {
                    YapLiveWaveformView(bars: state.waveformBars, style: .still, height: 24)
                }
            } else {
                // The waveform, the latest line, or Quick Catch-Up: three bullets of one
                // line each, counted out, not fitted.
                YapLiveBody(
                    state: state,
                    waveformHeight: CGFloat(YapExpandedIslandLayout.dictationWaveformHeight)
                )
                .yapIslandBody(state, owner: .thisDevice)
                YapLiveButtons(state: state)
            }
        }
        .padding(.horizontal, YapIslandMetrics.sideInset)
        .padding(.top, YapIslandMetrics.topInset)
        .padding(.bottom, YapIslandMetrics.bottomInset)
        // As tall as what is in it, whatever height the system offers.
        .fixedSize(horizontal: false, vertical: true)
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

/// The computer's symbol, alone: the compact and minimal island.
private struct YapRemoteGlyph: View {
    /// One of `YapDeviceIconCatalog.all`.
    let symbolName: String
    var isDimmed = false

    var body: some View {
        Image(systemName: symbolName)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white.opacity(isDimmed ? 0.6 : 1))
            .accessibilityLabel("Paired computer")
    }
}

/// Which computer is listening: its symbol in a capsule, with its name where there is
/// room for one. The symbol is the one chosen for that computer, and the name is the one
/// the user gave it, read at runtime; nothing here names a product.
///
/// On the Lock Screen the name stands beside the symbol. In the expanded Dynamic Island
/// the badge stands beside the camera, which leaves it about 100 points: Build 9 showed a
/// name of eleven letters there as six and an ellipsis. So there it is the symbol alone,
/// in a capsule of one size whatever the symbol, and VoiceOver still reads the name.
private struct YapRemoteBadge: View {
    /// One of `YapDeviceIconCatalog.all`.
    let symbolName: String
    let name: String
    var showsName = true

    var body: some View {
        Group {
            if showsName {
                HStack(spacing: 5) {
                    Image(systemName: symbolName)
                        .font(.caption.weight(.semibold))
                    Text(name)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            } else {
                Image(systemName: symbolName)
                    .font(.caption.weight(.semibold))
                    .frame(width: YapIslandMetrics.badgeSize.width, height: YapIslandMetrics.badgeSize.height)
            }
        }
        .foregroundStyle(.white)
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
    @Environment(\.yapInExpandedIsland) private var inIsland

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
        .frame(height: YapIslandMetrics.rowHeight(YapExpandedIslandLayout.remoteModeRowHeight, if: inIsland))
        .foregroundStyle(.white.opacity(isStale ? 0.7 : 1))
        .accessibilityElement(children: .combine)
    }
}

/// "Catch-Up · 5m" while the bullets are showing: beside the badge on the Lock Screen,
/// over the bullets in the expanded Dynamic Island.
private struct YapRemoteCatchUpLabel: View {
    let state: YapLiveActivityAttributes.ContentState
    @Environment(\.yapInExpandedIsland) private var inIsland

    var body: some View {
        Text("Catch-Up · \(state.catchUpWindowMinutes)m")
            .font(.caption.weight(.medium))
            .foregroundStyle(.white.opacity(0.6))
            .lineLimit(1)
            .frame(height: YapIslandMetrics.rowHeight(YapExpandedIslandLayout.remoteCatchUpLabelHeight, if: inIsland))
            .accessibilityLabel("Catch-Up, last \(state.catchUpWindowMinutes) minutes")
    }
}

/// The latest line the computer heard and how many moments were marked, or Quick Catch-Up
/// once its button was pressed. Locked, either is the lock text: the app never puts what
/// was said into a locked activity (`YapLiveActivityContent.remoteMac`).
private struct YapRemoteBody: View {
    let state: YapLiveActivityAttributes.ContentState
    var catchUpHeight: CGFloat = 56
    @Environment(\.yapInExpandedIsland) private var inIsland

    var body: some View {
        if state.showsCatchUpBullets, inIsland {
            // Two, a line each: what there is room for under "Catch-Up · 5m".
            YapIslandCatchUpBullets(bullets: YapExpandedIslandLayout.bullets(of: state, owner: .pairedComputer))
        } else if state.showsCatchUpBullets {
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
                    // One line in the island, two on the Lock Screen.
                    .lineLimit(inIsland ? 1 : 2)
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
            .frame(height: YapIslandMetrics.rowHeight(YapExpandedIslandLayout.lineHeight, if: inIsland))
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
                // The Lock Screen has the width: the computer's symbol and its name in full.
                // The name comes before "Catch-Up · 5m" when there is not room for both in
                // full: which computer it is matters more than how far back the lines reach.
                YapRemoteBadge(
                    symbolName: identity.resolvedRemoteIconSymbolName(current: state.remoteIconSymbolName),
                    name: identity.remoteDisplayName
                )
                .layoutPriority(2)
                if state.showingCatchUp, !isLuminanceReduced {
                    YapRemoteCatchUpLabel(state: state)
                        .layoutPriority(1)
                }
                Spacer(minLength: 0)
                // A timer's text takes all the width it is offered, which would leave the
                // computer's name none: it is held to what a clock needs, and has that
                // whatever the name is.
                YapRemoteTrailing(identity: identity, state: state, isStale: isStale)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .frame(width: 104, alignment: .trailing)
                    .layoutPriority(3)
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
/// Quick Catch-Up is its label and two bullets here, a line each: that many are drawn,
/// and no more are tried (`YapExpandedIslandLayout`). A third does not fit over the
/// buttons; the Lock Screen has the room for all three.
private struct YapRemoteIslandBottom: View {
    let state: YapLiveActivityAttributes.ContentState
    let identity: YapLiveActivityIdentity
    let isStale: Bool
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        VStack(alignment: .leading, spacing: YapIslandMetrics.spacing) {
            if isLuminanceReduced {
                YapRemoteModeRow(state: state, isStale: isStale)
            } else {
                VStack(
                    alignment: .leading,
                    spacing: state.showingCatchUp
                        ? CGFloat(YapExpandedIslandLayout.remoteCatchUpLabelSpacing)
                        : YapIslandMetrics.spacing
                ) {
                    // "Catch-Up · 5m" over the bullets, or over the one line that says
                    // why there are none. Otherwise what the computer is doing.
                    if state.showingCatchUp {
                        YapRemoteCatchUpLabel(state: state)
                    } else {
                        YapRemoteModeRow(state: state, isStale: isStale)
                    }
                    YapRemoteBody(state: state)
                }
                .yapIslandBody(state, owner: .pairedComputer)
                YapRemoteButtons(identity: identity, state: state)
            }
        }
        .padding(.horizontal, YapIslandMetrics.sideInset)
        .padding(.top, YapIslandMetrics.topInset)
        .padding(.bottom, YapIslandMetrics.bottomInset)
        // As tall as what is in it, whatever height the system offers.
        .fixedSize(horizontal: false, vertical: true)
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
            // Where there is not room for everything, the title is the last to lose a line.
            .layoutPriority(2)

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
                .layoutPriority(1)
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

/// Quick Catch-Up on the Lock Screen: up to three short lines. Each gets two lines of text
/// when they all fit in `maximumHeight` that way, and one line ending in an ellipsis when
/// they do not, so nothing is ever cut off halfway through a line.
///
/// Which it is comes from how many bullets there are (`YapLockScreenCatchUpLayout`), not
/// from laying the taller ones out and seeing whether they fit: two bullets in 72 points
/// get two lines each, three get one.
///
/// The expanded Dynamic Island does not use this: see `YapIslandCatchUpBullets`.
private struct YapCatchUpBullets: View {
    let bullets: [String]
    let maximumHeight: CGFloat

    var body: some View {
        let shown = bullets.prefix(
            YapLockScreenCatchUpLayout.shownBulletCount(bulletCount: bullets.count, maximumHeight: Double(maximumHeight))
        )
        let lines = YapLockScreenCatchUpLayout.linesPerBullet(
            bulletCount: shown.count, maximumHeight: Double(maximumHeight)
        )
        VStack(alignment: .leading, spacing: CGFloat(YapLockScreenCatchUpLayout.bulletSpacing)) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, bullet in
                YapCatchUpBulletRow(text: bullet, lineLimit: lines)
            }
        }
        .font(.footnote)
        // As tall as its lines, whatever height it is offered.
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Quick Catch-Up in the expanded Dynamic Island: the bullets it is handed, a line each.
///
/// Nothing is fitted here. Whoever draws this has already counted how many bullets there
/// is room for (`YapExpandedIslandLayout.bullets`), and each row is exactly as tall as it
/// was counted: two bullets are 34 points, three are 52, and the buttons under them are
/// where that says. Build 9 tried three in a room for two and a half and drew the last
/// over the buttons; a choice made while drawing is what this does without.
private struct YapIslandCatchUpBullets: View {
    let bullets: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: CGFloat(YapExpandedIslandLayout.bulletSpacing)) {
            ForEach(Array(bullets.enumerated()), id: \.offset) { _, bullet in
                YapCatchUpBulletRow(text: bullet, lineLimit: 1)
                    .frame(height: CGFloat(YapExpandedIslandLayout.bulletRowHeight))
            }
        }
        .font(.footnote)
    }
}

/// One bullet of Quick Catch-Up: the dot, and the line beside it.
private struct YapCatchUpBulletRow: View {
    let text: String
    let lineLimit: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("•")
                .foregroundStyle(.white.opacity(0.45))
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(.white.opacity(0.95))
                .lineLimit(lineLimit)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The latest line and the session's counts, or Quick Catch-Up once its button was
/// pressed. With Privacy Lock on either one is the lock text: the host app never puts
/// spoken words into a locked activity.
private struct YapLiveBody: View {
    let state: YapLiveActivityAttributes.ContentState
    /// How tall the Catch-Up bullets may be. The Lock Screen leaves 72 points for them
    /// under its 160-point limit: two bullets of two lines each (66 points), or three of one.
    var catchUpHeight: CGFloat = 72
    var waveformHeight: CGFloat = 34
    @Environment(\.yapInExpandedIsland) private var inIsland

    var body: some View {
        if state.showsCatchUpBullets, inIsland {
            // Three, a line each: what there is room for over the buttons.
            YapIslandCatchUpBullets(bullets: YapExpandedIslandLayout.bullets(of: state, owner: .thisDevice))
        } else if state.showsCatchUpBullets {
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
                    .lineLimit(1)
                    .frame(height: YapIslandMetrics.rowHeight(YapExpandedIslandLayout.countdownRowHeight, if: inIsland))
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
            .frame(height: YapIslandMetrics.rowHeight(YapExpandedIslandLayout.lineHeight, if: inIsland))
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
        VStack(alignment: .leading, spacing: inIsland ? CGFloat(YapExpandedIslandLayout.countsSpacing) : 3) {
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
            // Two lines at most, and in the island never more room than two are counted for.
            .frame(
                maxHeight: inIsland ? CGFloat(YapExpandedIslandLayout.twoLineHeight) : nil,
                alignment: .top
            )

            if let countText = state.countText {
                counts(countText)
                    .frame(height: YapIslandMetrics.rowHeight(YapExpandedIslandLayout.countsRowHeight, if: inIsland))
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
    /// (`YapExpandedIslandLayout`). The Lock Screen keeps 32.
    nonisolated static let islandHeight = CGFloat(YapExpandedIslandLayout.buttonHeight)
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
