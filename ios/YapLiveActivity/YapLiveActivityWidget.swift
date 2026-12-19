import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit
import YapCore

@main
struct YapLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        YapLiveActivityWidget()
    }
}

/// Yap in the Dynamic Island and on the Lock Screen while Ambient Listening, a meeting
/// recording or the keyboard voice bridge is running.
///
/// Monochrome throughout. The only color is the red dot, and it is only there while audio
/// is being taken in.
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
                        Image(systemName: state.mode.symbolName)
                            .font(.subheadline.weight(.semibold))
                        Text(state.mode.displayName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        YapLiveDot(isVisible: state.showsLiveDot)
                    }
                    .foregroundStyle(.white)
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    YapLiveTimer(state: state)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(maxWidth: 72, alignment: .trailing)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        YapLiveBody(state: state)
                        YapLiveButtons(state: state)
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
                }
            } compactLeading: {
                HStack(spacing: 4) {
                    Image(systemName: "waveform")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                    YapLiveDot(isVisible: state.showsLiveDot)
                }
                .padding(.leading, 2)
            } compactTrailing: {
                if state.isPaused {
                    Text("\(state.turnCount)")
                        .font(.footnote.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.8))
                } else {
                    YapLiveTimer(state: state)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(maxWidth: 46)
                        .minimumScaleFactor(0.8)
                }
            } minimal: {
                Image(systemName: "waveform")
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
            HStack(spacing: 7) {
                Image(systemName: state.mode.symbolName)
                    .font(.subheadline.weight(.semibold))
                Text(state.mode.displayName)
                    .font(.subheadline.weight(.semibold))
                YapLiveDot(isVisible: state.showsLiveDot)
                Spacer(minLength: 8)
                YapLiveTimer(state: state)
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: 80, alignment: .trailing)
            }
            .foregroundStyle(.white)

            YapLiveBody(state: state)
            YapLiveButtons(state: state)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

// MARK: - Pieces

/// The small red recording dot. Keeps its space when hidden so nothing shifts.
private struct YapLiveDot: View {
    let isVisible: Bool

    var body: some View {
        Circle()
            .fill(Color.red)
            .frame(width: 6, height: 6)
            .opacity(isVisible ? 1 : 0)
            .accessibilityLabel(isVisible ? "Listening" : "")
            .accessibilityHidden(!isVisible)
    }
}

/// Elapsed time, counted by the system so it keeps running without updates from Yap.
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

/// Catch-Up opens Yap; Mark and Stop run in place, from the Lock Screen too.
private struct YapLiveButtons: View {
    let state: YapLiveActivityAttributes.ContentState

    var body: some View {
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

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .imageScale(.small)
                .foregroundStyle(symbolColor)
            Text(title)
                .lineLimit(1)
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .frame(height: 32)
        .background(Color.white.opacity(0.14), in: Capsule())
        .contentShape(Capsule())
    }
}
