import Foundation
import UIKit
import YapCore

/// Sends photos taken in Yap to the paired Mac (`POST /v1/media`).
///
/// A photo goes a few seconds after it was taken, once its text has been read, and again
/// whenever its caption or its cover switch changes. Whatever could not be sent (the Mac out
/// of reach, its vault locked, a Mac from before photos were synced) stays pending and goes
/// after a later sync with the Mac has gone through.
///
/// It keeps its own client and reads the pairing from the store and the Keychain, so it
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
    }

    /// Whether automatic sync is switched on in Settings.
    var isAutoSyncEnabled: () -> Bool = { true }
    /// An extra host for reaching the Mac away from its Wi-Fi, usually its Tailscale name.
    var extraHost: () -> String = { "" }
    /// A photo was marked as sent.
    var onRecordsChanged: (() -> Void)?

    private let store: YapSharedStore
    private let client: YapVisualMediaClient
    private let tokens: YapSyncTokenStoring
    private var scheduled: Task<Void, Never>?
    private var isUploading = false
    private var uploadAgainWhenDone = false
    /// Nothing is sent before this: the Mac said its vault is locked, or has no `/v1/media`.
    private var pausedUntil: Date?
    /// Photos the Mac refused, or whose file is gone. Not offered again until Yap restarts.
    private var skipped = Set<UUID>()

    /// The most photos sent in one go, so a long backlog does not hold the radio for minutes.
    private static let batchLimit = 6
    private static let vaultLockedPause: TimeInterval = 10 * 60
    private static let unsupportedPause: TimeInterval = 60 * 60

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
        // Right after a capture or an edit this is automatic sync, and follows its switch.
        // After a sync the user (or automatic sync) has just talked to the Mac anyway.
        guard reason == .afterSync || isAutoSyncEnabled() else { return }
        guard store.loadSyncState().isPaired else { return }
        scheduled?.cancel()
        scheduled = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(delay * 1000)))
            guard !Task.isCancelled else { return }
            await self?.uploadPending(reason: reason)
        }
    }

    /// Sends every pending photo, oldest first, and marks the ones the Mac saved.
    func uploadPending(reason: Reason) async {
        let state = store.loadSyncState()
        guard state.isPaired, let token = tokens.loadToken() else { return }
        if let pausedUntil, Date() < pausedUntil { return }
        if isUploading {
            uploadAgainWhenDone = true
            return
        }
        let pending = store.pendingVisualMoments().filter { !skipped.contains($0.id) }
        guard !pending.isEmpty else { return }
        var candidates = state.endpointCandidates(extra: YapSyncEndpoint.parse(extraHost()))
        guard !candidates.isEmpty else { return }

        isUploading = true
        // Keep going if Yap is sent to the background with a photo half sent.
        let background = UIApplication.shared.beginBackgroundTask(withName: "YapMediaSync")
        defer {
            isUploading = false
            if background != .invalid {
                UIApplication.shared.endBackgroundTask(background)
            }
            if uploadAgainWhenDone {
                uploadAgainWhenDone = false
                uploadPendingSoon(after: 1, reason: reason)
            }
        }

        var changed = false
        defer {
            if changed {
                onRecordsChanged?()
            }
        }
        for moment in pending.prefix(Self.batchLimit) {
            guard let jpeg = store.visualMomentImageData(for: moment), !jpeg.isEmpty else {
                // A record without its photo: nothing to send.
                skipped.insert(moment.id)
                continue
            }
            let startedAt = Date()
            let (outcome, reached) = await client.upload(
                YapMediaUploadRequest(moment: moment, jpegData: jpeg),
                candidates: candidates,
                token: token
            )
            yapLog(.sync, "media.sync", YapMediaUploadLog.fields(
                moment: moment,
                bytes: jpeg.count,
                outcome: outcome,
                milliseconds: Int(Date().timeIntervalSince(startedAt) * 1000)
            ))
            // The address that answered goes first for the rest.
            if let reached, candidates.first != reached {
                candidates.removeAll { $0 == reached }
                candidates.insert(reached, at: 0)
            }

            switch outcome {
            case .saved:
                store.markVisualMomentSynced(moment)
                changed = true
            case .rejected:
                skipped.insert(moment.id)
            case .vaultLocked:
                // Not an error: the Mac takes photos again once it is unlocked.
                pausedUntil = Date().addingTimeInterval(Self.vaultLockedPause)
                return
            case .unsupported:
                pausedUntil = Date().addingTimeInterval(Self.unsupportedPause)
                return
            case .unauthorized, .unreachable:
                // The next sync either reaches the Mac or finds out the pairing is gone.
                return
            }
        }
    }
}
