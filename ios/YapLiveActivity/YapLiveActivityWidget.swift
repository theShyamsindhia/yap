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
/// Monochrome throughout. The only color is the red dot, and it is only there while a
/// capture is taking audio in. The keyboard voice bridge is standing by, not recording, so
/// it gets neither the dot nor a running clock: just a still "Ready".
struct YapLiveActivityWidget: Widget {
    /// Tapping the activity itself opens Yap on the session it shows.
    private static let openURL = URL(string: "yap://live-session")

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: YapLiveActivityAttributes.self) { context in
            YapLockScreenActivityView(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.5))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(Self.openURL)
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
                            YapLiveBody(state: state)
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
                    Image(systemName: state.mode == .completed ? state.titleSymbolName : "waveform")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                    if state.mode != .dictating, state.mode != .completed {
                        YapLiveDot(isVisible: state.showsLiveDot)
                    }
                }
                .padding(.leading, 2)
            } compactTrailing: {
                switch state.mode {
                case .completed:
                    Image(systemName: state.completion?.isSuccess == false ? "xmark" : "checkmark")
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
                Image(systemName: state.mode == .completed ? "checkmark" : "waveform")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
            }
            .widgetURL(Self.openURL)
            .keylineTint(.white.opacity(0.35))
        }
    }
}

// MARK: - Lock Screen Banner

private struct YapLockScreenActivityView: View {
    let state: YapLiveActivityAttributes.ContentState

    var body: some View {
        // The Lock Screen gives a Live Activity at most 160 points of height; these
        // spacings leave room for a two-line quote.
        VStack(alignment: .leading, spacing: 9) {
            if state.mode == .completed {
                YapDictationResult(state: state)
            } else {
                HStack(spacing: 7) {
                    Image(systemName: state.mode.symbolName)
                        .font(.subheadline.weight(.semibold))
                    Text(state.titleText)
                        .font(.subheadline.weight(.semibold))
                    YapLiveDot(isVisible: state.showsLiveDot, pulses: state.mode == .dictating)
                    Spacer(minLength: 8)
                    YapLiveTrailing(state: state, standbyText: "Keyboard ready")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: 120, alignment: .trailing)
                }
                .foregroundStyle(.white)

                YapLiveBody(state: state)
                YapLiveButtons(state: state)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

// MARK: - Pieces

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
    /// What the voice bridge shows. The Lock Screen has room for "Keyboard ready".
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

/// The latest line and the session's counts. With Privacy Lock on the line is the lock
/// text: the host app never puts spoken words into a locked activity.
private struct YapLiveBody: View {
    let state: YapLiveActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if state.isPrivacyLocked {
                    Image(systemName: "lock.fill")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.7))
                }
                Text(state.bodyText)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(state.latestSnippet == nil || state.isPrivacyLocked ? 0.7 : 1))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 10) {
                Text(YapLiveActivityFormat.countLabel(state.turnCount, mode: state.mode))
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
}

/// Catch-Up opens Yap; Mark and Stop run in place, from the Lock Screen too. A dictation
/// has Done and Cancel instead.
private struct YapLiveButtons: View {
    let state: YapLiveActivityAttributes.ContentState

    var body: some View {
        if state.mode == .dictating {
            dictationButtons
        } else {
            sessionButtons
        }
    }

    private var dictationButtons: some View {
        HStack(spacing: 8) {
            Button(intent: FinishDictationLiveIntent()) {
                YapLivePill(title: "Done", systemImage: "checkmark", isProminent: true)
            }
            .buttonStyle(.plain)

            Button(intent: CancelDictationLiveIntent()) {
                YapLivePill(title: "Cancel", systemImage: "xmark")
            }
            .buttonStyle(.plain)
        }
        // Nothing left to decide once the words are being cleaned up.
        .opacity(state.isListening ? 1 : 0.4)
        .disabled(!state.isListening)
    }

    private var sessionButtons: some View {
        HStack(spacing: 8) {
            Link(destination: YapLiveActivityAction.catchUp.url) {
                YapLivePill(title: "Catch-Up", systemImage: "sparkles")
            }

            if state.mode.capturesTurns {
                Button(intent: YapMarkMomentIntent()) {
                    YapLivePill(title: "Mark", systemImage: "bookmark")
                }
                .buttonStyle(.plain)
            }

            Button(intent: YapStopSessionIntent()) {
                YapLivePill(title: "Stop", systemImage: "stop.fill", symbolColor: .red)
            }
            .buttonStyle(.plain)
        }
    }
}

private struct YapLivePill: View {
    let title: String
    let systemImage: String
    var symbolColor: Color = .white
    /// The one main action: a white capsule with dark text.
    var isProminent = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .imageScale(.small)
                .foregroundStyle(isProminent ? Color.black : symbolColor)
            Text(title)
                .lineLimit(1)
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(isProminent ? Color.black : Color.white)
        .frame(maxWidth: .infinity)
        .frame(height: 32)
        .background(Color.white.opacity(isProminent ? 0.92 : 0.14), in: Capsule())
        .contentShape(Capsule())
    }
}
