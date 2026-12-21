import Combine
import Foundation
import YapCore

/// What the Meetings and Ambient tabs list: every meeting, recorded here or sent by a paired
/// Mac, and the days of the Ambient timeline. Rebuilt when one of its sources changes, and
/// only then: the pages that show it are redrawn several times a second while a meeting is
/// being recorded, and none of that should group five hundred turns again.
@MainActor
final class YapEditorialLibraryModel: ObservableObject {
    /// Meetings and moments, newest first.
    @Published private(set) var entries: [YapMeetingLibraryEntry] = []
    /// The days of the Ambient timeline, newest first.
    @Published private(set) var ambientDays: [YapAmbientDay] = []

    private var subscriptions = Set<AnyCancellable>()

    func entry(_ id: String) -> YapMeetingLibraryEntry? {
        entries.first { $0.id == id }
    }

    func ambientDay(_ key: String) -> YapAmbientDay? {
        ambientDays.first { $0.key == key }
    }

    /// Follows the app model from now on. The values come from the publishers, not from
    /// the model: `@Published` announces a change before it is stored.
    func attach(to app: YapAppModel) {
        subscriptions.removeAll()
        let privacyLock = app.$settings.map(\.privacyLockEnabled).removeDuplicates()
        let recording = app.$activeMeeting.map { $0?.id }.removeDuplicates()

        Publishers.CombineLatest4(app.$meetings, app.$turns, app.$meetingAnnotations, privacyLock)
            .combineLatest(app.vibes.$snapshot.map(\.meetings).removeDuplicates(), app.$sampleMacMeetings, recording)
            .sink { [weak self] local, vibes, sample, recording in
                let next = YapMeetingLibrary.entries(
                    sessions: local.0,
                    vibes: vibes + sample,
                    turns: local.1,
                    annotations: local.2,
                    recordingMeeting: recording,
                    privacyLockEnabled: local.3
                )
                if next != self?.entries {
                    self?.entries = next
                }
            }
            .store(in: &subscriptions)

        Publishers.CombineLatest4(app.$turns, app.$bookmarks, YapVisualCaptureService.shared.$moments, app.$meetings)
            .combineLatest(recording)
            .sink { [weak self] sources, recording in
                let next = YapAmbientTimeline.days(
                    turns: sources.0,
                    bookmarks: sources.1,
                    visualMoments: sources.2,
                    sessions: sources.3,
                    recordingMeeting: recording
                )
                if next != self?.ambientDays {
                    self?.ambientDays = next
                }
            }
            .store(in: &subscriptions)
    }
}
