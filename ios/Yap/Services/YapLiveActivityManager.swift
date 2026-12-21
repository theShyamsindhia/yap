import ActivityKit
import Foundation
import YapCore

/// Keeps one Live Activity in step with what Yap is doing: Ambient Listening, a meeting
/// recording, the keyboard voice bridge, or an Action Button dictation.
///
/// That is this iPhone's own session. A session a paired Mac is running has an activity
/// of its own (`YapRemoteMacLiveActivityManager`), and nothing here ever ends, replaces
/// or counts it: both can be on the Lock Screen at once.
///
/// The app model calls `show(_:)` with the current session whenever anything about it
/// changes, and with `nil` when nothing is running. Requests are applied one after another,
/// so a quick start/stop can never leave an activity behind.
///
/// While one update is on its way to ActivityKit, the ones behind it wait. Of those that
/// only redraw the activity (a new bar of the waveform, a new line) just the newest is
/// kept: the rest are out of date before they could be sent, and sending them anyway
/// would hold up the result that follows them. A result with its alert, and the end of
/// the activity, are never dropped.
///
/// A result (a dictation delivered, a meeting saved) can come with an alert. The update
/// that turns the activity into that result is then sent with an `AlertConfiguration`,
/// which is what makes iOS open the Dynamic Island by itself and light up the Lock Screen:
/// a collapsed island would otherwise change its glyph and say nothing.
@MainActor
final class YapLiveActivityManager {
    private typealias State = YapLiveActivityAttributes.ContentState

    private enum Request: Equatable {
        /// `alert` belongs to the state: the same result always carries the same words.
        case show(State, alert: YapLiveActivityAlert?)
        /// End the activity. With `final`, that state stays on the Lock Screen until `until`.
        case end(final: State?, until: Date?)
        /// End what an earlier launch left behind.
        case endLeftovers

        /// Only the newest of these is worth sending.
        var coalesces: Bool {
            if case .show(_, alert: nil) = self { return true }
            return false
        }
    }

    private var activity: Activity<YapLiveActivityAttributes>?
    private var shown: State?
    private var requested: Request?
    /// What is waiting while an update is on its way.
    private var waiting = YapCoalescingQueue<Request>()
    /// Sends what is waiting, one at a time. `nil` when there is nothing to send.
    private var sender: Task<Void, Never>?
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

    /// - Parameters:
    ///   - catchUp: set while the activity shows Quick Catch-Up instead of the live line.
    ///   - alert: the banner for a result. It is used once, by the update that first
    ///     shows that result; passing it again with the same state does nothing.
    func show(
        _ snapshot: YapLiveSessionSnapshot?,
        bookmarkCount: Int = 0,
        catchUp: YapLiveActivityCatchUp? = nil,
        alert: YapLiveActivityAlert? = nil
    ) {
        if let snapshot {
            enqueue(.show(State(snapshot, bookmarkCount: bookmarkCount, catchUp: catchUp), alert: alert))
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
        while let sender {
            await sender.value
        }
    }

    /// Ends activities left over from an earlier launch. A fresh launch never has a session.
    func endLeftovers() {
        submit(.endLeftovers)
    }

    private func enqueue(_ request: Request) {
        // The model asks several times a second while audio levels change; only a
        // different request is worth a trip to ActivityKit.
        guard request != requested else { return }
        requested = request
        submit(request)
    }

    private func submit(_ request: Request) {
        waiting.enqueue(request, coalesces: request.coalesces)
        guard sender == nil else { return }
        sender = Task { @MainActor [weak self] in
            while let self, let next = self.waiting.next() {
                await self.perform(next)
            }
            self?.sender = nil
        }
    }

    private func perform(_ request: Request) async {
        switch request {
        case .show(let state, let alert):
            await apply(state, alert: alert)
        case .end(let final, let until):
            await end(final: final, until: until)
        case .endLeftovers:
            guard activity == nil else { return }
            await endOthers(keeping: nil)
        }
    }

    /// The banner iOS shows with an update: it opens the Dynamic Island, or lights the
    /// Lock Screen, and plays the default alert sound (silent with the ringer off). The
    /// title and body are what an Apple Watch shows; on the iPhone the activity's own
    /// expanded view is the banner.
    private static func configuration(for alert: YapLiveActivityAlert) -> AlertConfiguration {
        AlertConfiguration(title: "\(alert.title)", body: "\(alert.body)", sound: .default)
    }

    private func apply(_ state: State, alert: YapLiveActivityAlert?) async {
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
                if state.mode == .completed, let alert {
                    // A result with no activity to turn into one (the earlier one was
                    // ended by the system). A request cannot carry an alert, so the
                    // same state is sent once more with it.
                    await update(started, to: state, alert: Self.configuration(for: alert))
                }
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
        // A result that was not showing a moment ago is announced; the same result sent
        // again is not. Privacy Lock going on or off while it shows changes its words,
        // not what happened, so that is not announced a second time either.
        let isNewResult = shown?.mode != .completed
            || shown?.startedAt != state.startedAt
            || shown?.completion?.kind != state.completion?.kind
        let announced = (state.mode == .completed && isNewResult) ? alert : nil
        // Only what changed about the session is worth a line, not every bar of the waveform.
        if state.mode != shown?.mode || state.isPaused != shown?.isPaused
            || state.showingCatchUp != shown?.showingCatchUp || state.isPrivacyLocked != shown?.isPrivacyLocked {
            yapLog(.island, "activity.update", [
                "mode": state.mode.rawValue,
                "paused": state.isPaused,
                "catch_up": state.showingCatchUp,
                "locked": state.isPrivacyLocked,
                "alert": announced != nil
            ])
        }
        await update(current, to: state, alert: announced.map(Self.configuration))
        shown = state
    }

    /// One update of the activity. With an `alert` iOS presents it as well: the Dynamic
    /// Island opens on the new state, where without one it would only be redrawn.
    private func update(
        _ activity: Activity<YapLiveActivityAttributes>,
        to state: State,
        alert: AlertConfiguration? = nil
    ) async {
        await activity.update(ActivityContent(state: state, staleDate: nil), alertConfiguration: alert)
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

    /// Ends this iPhone's other activities. A paired Mac's is not one of them
    /// (`YapLiveActivityCoexistence`): it stays, whatever starts or stops here.
    private func endOthers(keeping kept: Activity<YapLiveActivityAttributes>?) async {
        let all = Activity<YapLiveActivityAttributes>.activities
        let ids = YapLiveActivityCoexistence.activitiesToEnd(
            by: .thisDevice,
            keeping: kept?.id,
            among: all.map { (id: $0.id, identity: $0.attributes.identity) }
        )
        for other in all where ids.contains(other.id) {
            await other.end(nil, dismissalPolicy: .immediate)
        }
    }
}
