import ActivityKit
import Foundation
import YapCore

/// Keeps one Live Activity in step with the session Yap is running: Ambient Listening,
/// a meeting recording, or the keyboard voice bridge.
///
/// The app model calls `show(_:)` with the current session whenever anything about it
/// changes, and with `nil` when nothing is running. Requests are applied one after another,
/// so a quick start/stop can never leave an activity behind.
@MainActor
final class YapLiveActivityManager {
    private typealias State = YapLiveActivityAttributes.ContentState

    private var activity: Activity<YapLiveActivityAttributes>?
    private var shown: State?
    /// The last state `show` was asked for (`.some(nil)` meaning "no session").
    private var requested: State??
    private var queue: Task<Void, Never>?
    /// The user swiped the activity away; it stays away until the session ends.
    private var dismissedByUser = false
    private let launchId = UUID().uuidString

    /// Whether the user allows Live Activities for Yap.
    var isAvailable: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    /// True while an activity is on screen.
    private(set) var isShowing = false

    func show(_ snapshot: YapLiveSessionSnapshot?, bookmarkCount: Int = 0) {
        let state = snapshot.map { State($0, bookmarkCount: bookmarkCount) }
        // The model asks several times a second while audio levels change; only a
        // different state is worth a trip to ActivityKit.
        if let requested, requested == state { return }
        requested = .some(state)
        let previous = queue
        queue = Task { @MainActor [weak self] in
            await previous?.value
            await self?.apply(state)
        }
    }

    /// Ends activities left over from an earlier launch. A fresh launch never has a session.
    func endLeftovers() {
        let previous = queue
        queue = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.activity == nil else { return }
            for leftover in Activity<YapLiveActivityAttributes>.activities {
                await leftover.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    private func apply(_ state: State?) async {
        guard let state else {
            await end()
            return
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
            guard !dismissedByUser, isAvailable else { return }
            do {
                activity = try Activity.request(
                    attributes: YapLiveActivityAttributes(launchId: launchId),
                    content: ActivityContent(state: state, staleDate: nil),
                    pushType: nil
                )
                shown = state
                isShowing = true
            } catch {
                // Not allowed right now (Low Power Mode limits, too many activities, or the
                // app is not in the foreground). The session itself carries on without it.
                isShowing = false
            }
            return
        }

        guard state != shown else { return }
        await current.update(ActivityContent(state: state, staleDate: nil))
        shown = state
    }

    private func end() async {
        dismissedByUser = false
        isShowing = false
        shown = nil
        guard let current = activity else { return }
        activity = nil
        await current.end(nil, dismissalPolicy: .immediate)
    }
}
