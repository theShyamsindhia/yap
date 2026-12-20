import ActivityKit
import Foundation
import YapCore

/// Keeps one Live Activity in step with what Yap is doing: Ambient Listening, a meeting
/// recording, the keyboard voice bridge, or an Action Button dictation.
///
/// The app model calls `show(_:)` with the current session whenever anything about it
/// changes, and with `nil` when nothing is running. Requests are applied one after another,
/// so a quick start/stop can never leave an activity behind.
@MainActor
final class YapLiveActivityManager {
    private typealias State = YapLiveActivityAttributes.ContentState

    private enum Request: Equatable {
        case show(State)
        /// End the activity. With `final`, that state stays on the Lock Screen until `until`.
        case end(final: State?, until: Date?)
    }

    private var activity: Activity<YapLiveActivityAttributes>?
    private var shown: State?
    private var requested: Request?
    private var queue: Task<Void, Never>?
    /// The user swiped the activity away; it stays away until the session ends.
    private var dismissedByUser = false
    /// Start time of the dictation the activity was last asked to show.
    private var dictationStartedAt: Date?
    private let launchId = UUID().uuidString

    /// Whether the user allows Live Activities for Yap.
    var isAvailable: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    /// True while an activity is on screen.
    private(set) var isShowing = false

    /// - Parameter catchUp: set while the activity shows Quick Catch-Up instead of the live line.
    func show(
        _ snapshot: YapLiveSessionSnapshot?,
        bookmarkCount: Int = 0,
        catchUp: YapLiveActivityCatchUp? = nil
    ) {
        if let snapshot {
            enqueue(.show(State(snapshot, bookmarkCount: bookmarkCount, catchUp: catchUp)))
        } else {
            enqueue(.end(final: nil, until: nil))
        }
    }

    /// Ends the activity on `snapshot`: it leaves the Dynamic Island at once and stays on
    /// the Lock Screen until `until`. Used for the result of a dictation.
    func end(showing snapshot: YapLiveSessionSnapshot, until: Date) {
        enqueue(.end(final: State(snapshot), until: until))
    }

    /// Returns once every request made so far has reached ActivityKit. An App Intent that
    /// starts recording waits on this before it returns, so the activity exists by then.
    func settle() async {
        await queue?.value
    }

    /// Ends activities left over from an earlier launch. A fresh launch never has a session.
    func endLeftovers() {
        let previous = queue
        queue = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.activity == nil else { return }
            await self.endOthers(keeping: nil)
        }
    }

    private func enqueue(_ request: Request) {
        // The model asks several times a second while audio levels change; only a
        // different request is worth a trip to ActivityKit.
        guard request != requested else { return }
        requested = request
        let previous = queue
        queue = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            switch request {
            case .show(let state):
                await self.apply(state)
            case .end(let final, let until):
                await self.end(final: final, until: until)
            }
        }
    }

    private func apply(_ state: State) async {
        // A new dictation is something the user just asked for: it gets an activity even
        // if they swiped away the one for the session running underneath.
        if state.mode == .dictating, state.startedAt != dictationStartedAt {
            dictationStartedAt = state.startedAt
            dismissedByUser = false
        }

        if let current = activity {
            switch current.activityState {
            case .active, .stale:
                break
            default:
                // Dismissed from the Lock Screen, or ended by the system.
                activity = nil
                shown = nil
                isShowing = false
                dismissedByUser = true
            }
        }

        guard let current = activity else {
            guard !dismissedByUser, isAvailable else {
                yapLog(.island, "activity.not_started", ["dismissed": dismissedByUser, "allowed": isAvailable])
                return
            }
            do {
                // The new activity first. A recording started from the background is only
                // allowed to go on while an activity of Yap's is up, so there must never
                // be a moment without one: what is left over from before (a finished
                // dictation lingering on the Lock Screen) is ended once this one exists.
                let started = try Activity.request(
                    attributes: YapLiveActivityAttributes(launchId: launchId),
                    content: ActivityContent(state: state, staleDate: nil),
                    pushType: nil
                )
                activity = started
                shown = state
                isShowing = true
                yapLog(.island, "activity.start", ["mode": state.mode.rawValue])
                await endOthers(keeping: started)
            } catch {
                yapLog(.island, "activity.start_failed", [
                    "mode": state.mode.rawValue,
                    "code": YapDiagnosticLog.code(for: error)
                ])
                // Not allowed right now (Low Power Mode limits, too many activities, or the
                // app is in the background outside an App Intent). Whatever is running
                // carries on without it.
                isShowing = false
                await endOthers(keeping: nil)
            }
            return
        }

        guard state != shown else { return }
        // Only what changed about the session is worth a line, not every new word or level.
        if state.mode != shown?.mode || state.isPaused != shown?.isPaused
            || state.showingCatchUp != shown?.showingCatchUp || state.isPrivacyLocked != shown?.isPrivacyLocked {
            yapLog(.island, "activity.update", [
                "mode": state.mode.rawValue,
                "paused": state.isPaused,
                "catch_up": state.showingCatchUp,
                "locked": state.isPrivacyLocked
            ])
        }
        await current.update(ActivityContent(state: state, staleDate: nil))
        shown = state
    }

    private func end(final: State?, until: Date?) async {
        dismissedByUser = false
        isShowing = false
        shown = nil
        guard let current = activity else { return }
        activity = nil
        yapLog(.island, "activity.stop", ["lingers": final != nil])
        if let final, let until, until > Date() {
            await current.end(ActivityContent(state: final, staleDate: nil), dismissalPolicy: .after(until))
        } else {
            await current.end(nil, dismissalPolicy: .immediate)
        }
    }

    private func endOthers(keeping kept: Activity<YapLiveActivityAttributes>?) async {
        for other in Activity<YapLiveActivityAttributes>.activities where other.id != kept?.id {
            await other.end(nil, dismissalPolicy: .immediate)
        }
    }
}
