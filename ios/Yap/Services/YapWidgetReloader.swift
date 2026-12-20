import Foundation
import UIKit
import WidgetKit
import YapCore

/// Tells WidgetKit which of Yap's widgets to draw again, and when.
///
/// The app says what happened (`note(_:)`); which widgets that touches and how long to wait
/// is decided in YapCore (`YapWidgetReloadEvent`, `YapWidgetReloadCoalescer`), where it is
/// unit tested. A burst of changes, such as a sync bringing in forty dictations, costs each
/// widget one reload a second or two after it began. A session starting or stopping is
/// shown at once.
///
/// Privacy Lock and unpairing never wait: `privacyLockChanged()` and `unpaired()` reload
/// every timeline in the same turn of the run loop, and drop whatever was still waiting, so
/// nothing drawn from before the change is left to be reloaded "soon".
///
/// What is deliberately not here: the audio level (every 0.4 s) and the keyboard voice
/// bridge's heartbeat (every 1–2 s). No widget shows either, and the system allows only so
/// many reloads a day. Call `note(.computeChanged)` when the bridge warms up or cools
/// down, not on every heartbeat.
@MainActor
final class YapWidgetReloader {
    static let shared = YapWidgetReloader()

    private var coalescer = YapWidgetReloadCoalescer()
    private var timer: Task<Void, Never>?
    private var timerDue: Date?
    private var observers: [NSObjectProtocol] = []

    private let reloadKind: (String) -> Void
    private let reloadEverything: () -> Void
    private let now: () -> Date

    /// - Parameters:
    ///   - reloadKind: reloads the timelines of one kind. `WidgetCenter` unless replaced.
    ///   - reloadEverything: reloads every timeline.
    ///   - observesApp: also listens for covers mirrored for the widgets, and reloads what
    ///     is still waiting when Yap goes to the background, where a timer may never fire.
    init(
        reloadKind: @escaping (String) -> Void = { WidgetCenter.shared.reloadTimelines(ofKind: $0) },
        reloadEverything: @escaping () -> Void = { WidgetCenter.shared.reloadAllTimelines() },
        now: @escaping () -> Date = { Date() },
        observesApp: Bool = true
    ) {
        self.reloadKind = reloadKind
        self.reloadEverything = reloadEverything
        self.now = now
        if observesApp {
            observe(YapArtworkCache.widgetArtworkDidChange) { $0.note(.vibesChanged) }
            observe(UIApplication.didEnterBackgroundNotification) { $0.flush() }
        }
    }

    // MARK: - What Happened

    /// Something a widget shows has changed.
    func note(_ event: YapWidgetReloadEvent) {
        let outcome = coalescer.note(event, now: now())
        if outcome.reloadsEverything {
            reloadEverything()
        } else {
            outcome.kinds.forEach(reloadKind)
        }
        schedule(outcome.nextDue)
    }

    /// Privacy Lock was switched on or off: every widget is reloaded now, with no wait.
    /// The widgets' copies of covers the lock hides are removed as well.
    func privacyLockChanged() {
        note(.privacyLockChanged)
        Task { await YapArtworkCache.shared.purgePrivateWidgetArtwork() }
    }

    /// For wherever Privacy Lock's effects are carried out (`YapPrivacyLock.effects`).
    func apply(_ effects: YapPrivacyLockEffects) {
        guard effects.refreshesWidgets else { return }
        privacyLockChanged()
    }

    /// A paired computer was removed: its name and its covers go from every widget now.
    ///
    /// Call once the paired computers are saved without it. The Vibes it sent are out of
    /// the shared container before that (`YapSyncManager.unpair`), so none of its covers
    /// is drawn by this reload; their files go a moment later, and Today's Vibe is
    /// reloaded for that as well (`YapArtworkCache.widgetArtworkDidChange`).
    func unpaired() {
        note(.unpaired)
    }

    /// Reloads whatever was still waiting, now. Called when Yap goes to the background.
    func flush() {
        let waiting = coalescer.collectAll(now: now())
        guard !waiting.isEmpty else { return }
        waiting.forEach(reloadKind)
        schedule(nil)
    }

    // MARK: - Waiting

    private func schedule(_ due: Date?) {
        guard let due else {
            timer?.cancel()
            timer = nil
            timerDue = nil
            return
        }
        // The timer already running fires soon enough.
        if let timerDue, timer != nil, timerDue <= due { return }
        timer?.cancel()
        timerDue = due
        let delay = max(0, due.timeIntervalSince(now()))
        timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.fire()
        }
    }

    private func fire() {
        timer = nil
        timerDue = nil
        coalescer.collectDue(now: now()).forEach(reloadKind)
        schedule(coalescer.nextDue)
    }

    private func observe(
        _ name: Notification.Name,
        _ action: @escaping @MainActor @Sendable (YapWidgetReloader) -> Void
    ) {
        let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                action(self)
            }
        }
        observers.append(token)
    }
}
