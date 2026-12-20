import Foundation
import UIKit
import YapCore

/// Sends photos taken in Yap to the paired Mac (`POST /v1/media`).
///
/// A photo goes a few seconds after it was taken, once its text has been read, and again
/// whenever its caption or its cover switch changes. Whatever could not be sent (the Mac out
/// of reach, its vault locked, a Mac from before photos were synced) stays pending and goes
/// after a later sync with the Mac has gone through. A photo the Mac was too busy for is
/// tried again a few times, further apart each time.
///
/// Nothing is sent while Privacy Lock is on. A photo taken then waits on this iPhone and
/// goes once the lock is off.
///
/// Which photos go and when one is tried again is decided by `YapVisualUploadPlanner`. This
/// class keeps its own client and reads the pairing from the store and the Keychain, so it
/// needs nothing from `YapSyncManager` but to be told when a sync finished.
///
/// The diagnostic log gets one line per upload with the kind, sizes and outcome:
/// `media.sync kind=whiteboard bytes=412345 ocr_chars=118 saved=true`. Never a caption, the
/// text in a photo, or a file name.
@MainActor
final class YapVisualMediaSync {
    enum Reason: String {
        case afterCapture = "capture"
        case afterEdit = "edit"
        case afterSync = "sync"
        case afterUnlock = "unlock"
        case retry
    }

    /// Whether automatic sync is switched on in Settings.
    var isAutoSyncEnabled: () -> Bool = { true }
    /// Whether Privacy Lock is on. Until the app says otherwise it is, so nothing leaves
    /// this iPhone before the setting has been read.
    var isPrivacyLockEnabled: () -> Bool = { true }
    /// An extra host for reaching the Mac away from its Wi-Fi, usually its Tailscale name.
    var extraHost: () -> String = { "" }
    /// A photo was marked as sent, or the Mac said what it did with one.
    var onRecordsChanged: (() -> Void)?

    private let store: YapSharedStore
    private let client: YapVisualMediaClient
    private let tokens: YapSyncTokenStoring
    private var planner = YapVisualUploadPlanner()
    /// Waiting to start a pass.
    private var scheduled: Task<Void, Never>?
    /// The pass that is sending photos now.
    private var running: Task<Void, Never>?
    private var isUploading = false
    private var uploadAgainWhenDone = false

    init(
        store: YapSharedStore,
        client: YapVisualMediaClient = YapVisualMediaClient(),
        tokens: YapSyncTokenStoring = YapKeychainTokenStore()
    ) {
        self.store = store
        self.client = client
        self.tokens = tokens
    }

    /// Sends what is pending a moment from now. Calls in quick succession share one pass:
    /// a photo that is captioned right after it was taken goes once, with its caption.
    func uploadPendingSoon(after delay: TimeInterval = 4, reason: Reason) {
        guard !isPrivacyLockEnabled() else { return }
        // Right after a capture or an edit this is automatic sync, and follows its switch.
        // After a sync the user (or automatic sync) has just talked to the Mac anyway, and
        // a retry carries on with a pass that was allowed to start.
        switch reason {
        case .afterCapture, .afterEdit, .afterUnlock:
            guard isAutoSyncEnabled() else { return }
        case .afterSync:
            planner.macWasReached()
        case .retry:
            break
        }
        guard store.loadSyncState().isPaired else { return }
        scheduled?.cancel()
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(delay * 1000)))
            guard !Task.isCancelled, let self else { return }
            let pass = self.scheduled
            self.scheduled = nil
            guard !self.isUploading else {
                // A pass is sending photos now. It goes round once more when it is done.
                self.uploadAgainWhenDone = true
                return
            }
            // From here on this is a pass, not a wait: the next call must not cancel a
            // photo that is half sent.
            self.running = pass
            await self.uploadPending()
            self.running = nil
        }
        scheduled = task
    }

    /// Privacy Lock was switched on: nothing that is waiting goes, and a photo on its way
    /// is called back.
    func pauseForPrivacyLock() {
        scheduled?.cancel()
        scheduled = nil
        running?.cancel()
        uploadAgainWhenDone = false
    }

    /// The pairing is gone. Whichever Mac is paired next has seen none of this, and what a
    /// photo still on its way comes back with is dropped (`pairingGeneration`).
    func resetForNewPairing() {
        scheduled?.cancel()
        scheduled = nil
        running?.cancel()
        uploadAgainWhenDone = false
        planner.reset()
    }

    /// This iPhone is paired again: photos the Mac refused the token for go as before.
    func pairingWasRestored() {
        planner.resetAuthSuspension()
    }

    /// Sends every pending photo that is due, oldest first, and marks the ones the Mac saved.
    private func uploadPending() async {
        guard !isPrivacyLockEnabled() else { return }
        let state = store.loadSyncState()
        guard state.isPaired, let token = tokens.loadToken() else { return }
        var candidates = state.endpointCandidates(extra: YapSyncEndpoint.parse(extraHost()))
        guard !candidates.isEmpty else { return }
        // The pairing this pass belongs to. Unpairing while a photo is on its way moves on
        // to the next one, and the answer to that photo is then no longer taken.
        let pairing = planner.pairingGeneration
        let batch = planner.batch(from: store.pendingVisualMoments(), privacyLockEnabled: false, now: Date())
        guard !batch.isEmpty else {
            scheduleRetryIfNeeded()
            return
        }

        isUploading = true
        // Keep going if Yap is sent to the background with a photo half sent.
        let background = UIApplication.shared.beginBackgroundTask(withName: "YapMediaSync")
        var changed = false
        var sentWholeBatch = true
        defer {
            isUploading = false
            if background != .invalid {
                UIApplication.shared.endBackgroundTask(background)
            }
            if changed {
                onRecordsChanged?()
            }
            if uploadAgainWhenDone || (sentWholeBatch && batch.count == YapVisualUploadPlanner.batchLimit) {
                // Something changed meanwhile, or there are more than one pass takes.
                uploadAgainWhenDone = false
                uploadPendingSoon(after: 1, reason: .retry)
            } else {
                scheduleRetryIfNeeded()
            }
        }

        for moment in batch {
            // The lock may have come on between two photos.
            guard !isPrivacyLockEnabled(), !Task.isCancelled else {
                sentWholeBatch = false
                return
            }
            guard let jpeg = store.visualMomentImageData(for: moment), !jpeg.isEmpty else {
                // A record without its photo: nothing to send.
                planner.markUnsendable(moment)
                continue
            }
            let startedAt = Date()
            // Through the store: a private photo that becomes a cover has its day written
            // down before it is sent.
            let result = await client.upload(
                store.mediaUploadRequest(for: moment, jpegData: jpeg),
                candidates: candidates,
                token: token
            )
            let outcome = result.outcome
            guard planner.isCurrent(pairing) else {
                // Unpaired meanwhile. Whatever that Mac answered, it is not the Mac's to say.
                yapLog(.sync, "media.sync_stale", ["kind": moment.kind.rawValue])
                sentWholeBatch = false
                return
            }
            if !outcome.didSave, Task.isCancelled || isPrivacyLockEnabled() {
                // Called back, not failed: it counts against nothing and goes again later.
                yapLog(.sync, "media.sync_paused", ["kind": moment.kind.rawValue])
                sentWholeBatch = false
                return
            }
            yapLog(.sync, "media.sync", YapMediaUploadLog.fields(
                moment: moment,
                bytes: jpeg.count,
                outcome: outcome,
                milliseconds: Int(Date().timeIntervalSince(startedAt) * 1000)
            ))
            // The address that answered goes first for the rest.
            if let reached = result.reached, candidates.first != reached {
                candidates.removeAll { $0 == reached }
                candidates.insert(reached, at: 0)
            }

            let step = planner.settle(result, for: moment, startedUnder: pairing, in: store, now: Date())
            if outcome.didSave {
                changed = true
            }
            if step != .carryOn {
                sentWholeBatch = false
                return
            }
        }
    }

    /// A photo that failed for now is due again later, with nothing else to prompt it.
    private func scheduleRetryIfNeeded() {
        guard scheduled == nil else { return }
        let locked = isPrivacyLockEnabled()
        guard let delay = planner.retryDelay(
            for: store.pendingVisualMoments(), privacyLockEnabled: locked, now: Date()
        ) else { return }
        uploadPendingSoon(after: delay, reason: .retry)
    }
}
