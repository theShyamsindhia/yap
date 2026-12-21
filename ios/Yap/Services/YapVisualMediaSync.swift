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
/// A photo that is undone or deleted here is taken back from the Mac as well (`DELETE
/// /v1/media/<id>`, `deleteRemote`), when the Mac may have it. One that is deleted while it
/// is on its way is taken back as soon as that upload has ended. A Mac out of reach, or one
/// from before photos could be taken back, keeps its copy: this is asked once.
///
/// Which photos go and when one is tried again is decided by `YapVisualUploadPlanner`. This
/// class keeps its own client and reads the pairing from the store and the Keychain, so it
/// needs nothing from `YapSyncManager` but to be told when a sync finished and when the
/// Primary Sync Mac changed.
///
/// Photos go to the Primary Sync Mac, under that Mac's own token
/// (`YapSyncState.primaryMacAccess`). An additional Mac, paired for compute, gets none.
///
/// The diagnostic log gets one line per upload with the kind, sizes and outcome:
/// `media.sync kind=whiteboard bytes=412345 ocr_chars=118 saved=true`. Never a caption, the
/// text in a photo, or a file name.
@MainActor
final class YapVisualMediaSync {
    typealias Reason = YapVisualUploadPlanner.Trigger

    /// Whether automatic sync is switched on in Settings.
    var isAutoSyncEnabled: () -> Bool = { true }
    /// Whether Privacy Lock is on. Until the app says otherwise it is, so nothing leaves
    /// this iPhone before the setting has been read.
    var isPrivacyLockEnabled: () -> Bool = { true }
    /// "Sync Visual Captures to Paired Mac" in Settings. Off: photos stay on this iPhone,
    /// pending, and go once it is switched back on and a sync has gone through.
    var isMediaSyncEnabled: () -> Bool = { true }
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
    /// The photo being sent right now.
    private(set) var inFlightUploadMomentID: UUID?
    /// Photos an upload was started for since Yap launched. An upload that broke off may
    /// have reached the Mac all the same.
    private var sentMomentIDs = Set<UUID>()
    /// Photos deleted here while they were on their way. Taken back once that upload ends:
    /// asked for before it, the Mac would save the photo after having removed it.
    private var removedWhileInFlight: [UUID: YapVisualMoment] = [:]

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
        // The planner takes in a sync that went through before it looks at Privacy Lock:
        // the Mac took the token, lock or no lock, and photos go as soon as it is off.
        guard planner.admit(
            reason,
            privacyLockEnabled: isPrivacyLockEnabled(),
            autoSyncEnabled: isAutoSyncEnabled()
        ) else { return }
        guard isMediaSyncEnabled() else { return }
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

    /// The Primary Sync Mac is another one than it was, or there is none any more, or there
    /// is one again. Whichever Mac is the primary next has seen none of the photos, and what
    /// a photo still on its way to the last one comes back with is dropped
    /// (`pairingGeneration`).
    ///
    /// Returns whether photos were sent to a Mac that is the primary no longer: the caller
    /// then drops what it said about them.
    @discardableResult
    func primaryMacChanged(from old: UUID?, to new: UUID?) -> Bool {
        let sentElsewhere = planner.primaryMacChanged(from: old, to: new)
        if sentElsewhere {
            scheduled?.cancel()
            scheduled = nil
            running?.cancel()
            uploadAgainWhenDone = false
        }
        return sentElsewhere
    }

    // MARK: - Taking a Photo Back

    /// `moment` was undone or deleted on this iPhone: the Mac's copy goes too, when it may
    /// have one. Not while Privacy Lock is on or photos are not synced, and never for a
    /// photo that was not sent: Undo within the wait before an upload costs no request.
    func deleteRemote(moment: YapVisualMoment) {
        let isInFlight = inFlightUploadMomentID == moment.id
        guard YapVisualMediaRemoval.isAllowed(
            privacyLockEnabled: isPrivacyLockEnabled(),
            mediaSyncEnabled: isMediaSyncEnabled()
        ) else {
            // An upload still under way is not waited for either.
            removedWhileInFlight[moment.id] = nil
            return
        }
        guard isInFlight || YapVisualMediaRemoval.macMayHave(moment, wasSent: sentMomentIDs.contains(moment.id)) else {
            return
        }
        if isInFlight {
            // The pass asks for it the moment this upload is over.
            removedWhileInFlight[moment.id] = moment
            return
        }
        let pairing = planner.pairingGeneration
        Task { @MainActor [weak self] in
            await self?.sendDelete(of: moment, ids: YapVisualMediaRemoval.ids(for: moment), startedUnder: pairing)
        }
    }

    /// Asks the Primary Sync Mac to drop its copy of `moment`: the version that was sent,
    /// and the moment itself (`ids`). Once, with nothing kept for later.
    private func sendDelete(of moment: YapVisualMoment, ids: [UUID], startedUnder pairing: Int) async {
        // The lock may have come on, or the Mac been unpaired, since this was asked for.
        guard planner.isCurrent(pairing), YapVisualMediaRemoval.isAllowed(
            privacyLockEnabled: isPrivacyLockEnabled(),
            mediaSyncEnabled: isMediaSyncEnabled()
        ) else { return }
        guard let mac = store.loadSyncState().primaryMacAccess(
            tokens: tokens,
            extra: YapSyncEndpoint.parse(extraHost())
        ) else { return }
        let background = UIApplication.shared.beginBackgroundTask(withName: "YapMediaDelete")
        defer {
            if background != .invalid {
                UIApplication.shared.endBackgroundTask(background)
            }
        }
        var outcomes: [YapMediaDeleteOutcome] = []
        for id in ids {
            guard !isPrivacyLockEnabled() else { return }
            let outcome = await client.deleteOutcome(id: id, candidates: mac.candidates, token: mac.token)
            outcomes.append(outcome)
            // Out of reach under one id is out of reach under the next.
            if outcome == .unreachable { break }
        }
        sentMomentIDs.remove(moment.id)
        // The kind and what the Mac answered. Never a caption, text or file name. A Mac
        // from before photos could be taken back answers `not_found` and keeps its copy.
        yapLog(.sync, "media.delete", [
            "kind": moment.kind.rawValue,
            "removed": outcomes.contains(.removed),
            "outcome": outcomes.map(\.diagnosticName).joined(separator: ",")
        ])
    }

    /// Sends every pending photo that is due, oldest first, and marks the ones the Mac saved.
    private func uploadPending() async {
        guard !isPrivacyLockEnabled(), isMediaSyncEnabled() else { return }
        // The Primary Sync Mac, its own token and its addresses. Never the token an older
        // build kept under one name, unless that Mac is the one it was for.
        guard let mac = store.loadSyncState().primaryMacAccess(
            tokens: tokens,
            extra: YapSyncEndpoint.parse(extraHost())
        ) else { return }
        let token = mac.token
        var candidates = mac.candidates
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
            // The answer to the photo before may have put this one off: the Mac's vault is
            // locked, and this is the vault's too.
            guard planner.isDue(moment, now: Date()) else { continue }
            guard let jpeg = store.visualMomentImageData(for: moment), !jpeg.isEmpty else {
                // A record without its photo: nothing to send.
                planner.markUnsendable(moment)
                continue
            }
            let startedAt = Date()
            inFlightUploadMomentID = moment.id
            sentMomentIDs.insert(moment.id)
            // Through the store: a private photo that becomes a cover has its day written
            // down before it is sent, and is not sent when that could not be done.
            let result = await client.upload(
                moment,
                jpegData: jpeg,
                from: store,
                candidates: candidates,
                token: token
            )
            inFlightUploadMomentID = nil
            let outcome = result.outcome
            if let removed = removedWhileInFlight.removeValue(forKey: moment.id) {
                // Undone or deleted while it was on its way: the Mac may have saved it just
                // now, and lets go of it again. The version that went, and the one deleted
                // if it was changed in between.
                var ids = YapVisualMediaRemoval.ids(for: moment)
                for id in YapVisualMediaRemoval.ids(for: removed) where !ids.contains(id) {
                    ids.append(id)
                }
                // On its own, so the photos behind this one are not kept waiting.
                Task { @MainActor [weak self] in
                    await self?.sendDelete(of: removed, ids: ids, startedUnder: pairing)
                }
            }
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
