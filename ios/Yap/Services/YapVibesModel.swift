import Combine
import Foundation
import YapCore

/// What the Vibes tab shows: this iPhone's own turns and dictations, folded into the paired
/// Mac's Vibes when there are any, with the photos chosen as covers on their days. Rebuilt
/// whenever one of its sources changes.
@MainActor
final class YapVibesModel: ObservableObject {
    @Published private(set) var snapshot = YapVibesSnapshot(generatedAt: "")

    private weak var app: YapAppModel?
    private var subscriptions = Set<AnyCancellable>()

    /// Follows the app model and the sync manager from now on.
    func attach(to app: YapAppModel) {
        self.app = app
        subscriptions.removeAll()
        let locked = app.$settings.map(\.privacyLockEnabled).removeDuplicates()
        // The values come from the publishers, not from the model: `@Published` announces a
        // change before it is stored. Nothing is debounced, so turning Privacy Lock on takes
        // the summaries off the screen in the same pass.
        Publishers.CombineLatest4(app.$turns, app.$history, app.$meetings, locked)
            .combineLatest(app.sync.$macVibes, YapVisualCaptureService.shared.$moments)
            .sink { [weak self] local, mac, photos in
                self?.rebuild(
                    mac: mac, turns: local.0, dictations: local.1, sessions: local.2, photos: photos,
                    privacyLockEnabled: local.3
                )
            }
            .store(in: &subscriptions)
    }

    /// Builds again from what the app has now. For a new day: "Today" moves on at midnight
    /// without any of the sources changing.
    func refresh() {
        guard let app else { return }
        rebuild(
            mac: app.sync.macVibes,
            turns: app.turns,
            dictations: app.history,
            sessions: app.meetings,
            photos: YapVisualCaptureService.shared.moments,
            privacyLockEnabled: app.settings.privacyLockEnabled
        )
    }

    private func rebuild(
        mac: YapVibesSnapshot?,
        turns: [YapTranscriptTurn],
        dictations: [YapDictationItem],
        sessions: [YapMeetingSession],
        photos: [YapVisualMoment],
        privacyLockEnabled: Bool
    ) {
        let store = app?.store ?? .shared
        let next = YapLocalVibesBuilder.snapshot(
            mac: mac,
            turns: turns,
            dictations: dictations,
            sessions: sessions,
            visualMoments: photos,
            // The Mac's own copy of a private cover stays out of Vibes while the lock is on:
            // the ones it answered for, and the days one was sent for with no answer.
            privateCoverArtworkIDs: privacyLockEnabled ? store.privateCoverArtworkIDs() : [],
            privateCoverDays: privacyLockEnabled ? store.privateCoverDays() : [],
            privacyLockEnabled: privacyLockEnabled
        )
        // The time it was built changes every time for Vibes without a Mac; that alone is
        // not worth redrawing the page for.
        var comparable = next
        comparable.generatedAt = snapshot.generatedAt
        if comparable != snapshot {
            snapshot = next
        }
    }
}
