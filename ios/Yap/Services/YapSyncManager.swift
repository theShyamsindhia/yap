import Foundation
import Network
import UIKit
import YapCore

/// A Mac running Yap Sync, found over Bonjour.
struct YapDiscoveredMac: Identifiable, Hashable {
    let name: String
    let endpoint: YapSyncEndpoint

    var id: String { name }
}

/// Automatic Mac ↔ iPhone sync: Bonjour discovery, PIN pairing, and merging dictations,
/// vocabulary, snippets, learned corrections and ambient turns with the paired Mac. After a
/// sync it also brings over the Mac's Vibes and the cover art that goes with them.
@MainActor
final class YapSyncManager: ObservableObject {
    enum Activity: Equatable {
        case idle
        case syncing
        case failed(String)
    }

    @Published private(set) var state: YapSyncState
    @Published private(set) var activity: Activity = .idle
    @Published private(set) var discovered: [YapDiscoveredMac] = []
    @Published private(set) var isBrowsing = false
    @Published private(set) var browseError: String?
    /// The Vibes the paired Mac last sent. `nil` without a Mac, or before a first sync.
    @Published private(set) var macVibes: YapVibesSnapshot?
    @Published private(set) var isRefreshingVibes = false

    /// Called after a sync changed local data, so the app can reload it.
    var onDataMerged: (() -> Void)?
    /// Whether automatic sync is switched on in Settings.
    var isAutoSyncEnabled: () -> Bool = { true }
    /// An extra host for reaching the Mac away from its Wi-Fi, usually its Tailscale name.
    var extraHost: () -> String = { "" }

    private let store: YapSharedStore
    private let client: YapPeerSyncClient
    private let tokens: YapSyncTokenStoring
    private var browser: NWBrowser?
    private var pendingAutoSync: Task<Void, Never>?
    private var isSyncing = false
    private var syncAgainWhenDone = false
    private let diagnosticLog: YapDiagnosticLog
    let artwork: YapArtworkCache
    private var lastVibesFetchAt: Date?
    private var isFetchingVibes = false
    private var partialVibesFollowUp: Task<Void, Never>?
    /// Set when a cover could not be fetched because the Mac is out of reach, so a page of
    /// covers does not wait for the same timeout a dozen times over.
    private var artworkUnreachableUntil: Date?

    /// A backlog of log lines is sent in at most this many extra requests after a sync.
    private static let maxLogBacklogUploads = 4
    /// Syncs in quick succession share one Vibes request.
    private static let vibesCooldown: TimeInterval = 20
    /// How long after a partial answer the Mac is asked once more.
    private static let partialVibesDelay: TimeInterval = 2
    /// What the last warm-up probe found (`nil` endpoint: no address answered), and when.
    private var warmEndpoint: (endpoint: YapSyncEndpoint?, at: Date)?
    private var warmUp: Task<YapSyncEndpoint?, Never>?
    /// The paste budget right after a probe that reached nothing: the Mac is very likely
    /// not there, so "Copied to Clipboard" should not be kept waiting for long.
    private static let pasteBudgetWhenUnreachable: TimeInterval = 1.2
    /// Covers fetched ahead for each of the newest days and meetings.
    private static let artworkPrefetchPerList = 6
    private static let artworkPrefetchConcurrency = 4
    private static let artworkUnreachablePause: TimeInterval = 30

    init(
        store: YapSharedStore,
        client: YapPeerSyncClient = YapPeerSyncClient(),
        tokens: YapSyncTokenStoring = YapKeychainTokenStore(),
        diagnosticLog: YapDiagnosticLog = .shared,
        artwork: YapArtworkCache = .shared
    ) {
        self.store = store
        self.client = client
        self.tokens = tokens
        self.diagnosticLog = diagnosticLog
        self.artwork = artwork
        var loaded = store.loadSyncState()
        // A pairing without its Keychain token (restored backup, new phone) cannot sync.
        if loaded.isPaired, tokens.loadToken() == nil {
            loaded.isPaired = false
            loaded.lastErrorMessage = "Pair again to keep syncing."
            store.saveSyncState(loaded)
        }
        self.state = loaded
        // What the Mac said last time, so Vibes has something on it before the first sync.
        self.macVibes = loaded.isPaired ? store.loadVibesSnapshot() : nil
    }

    var isPaired: Bool {
        state.isPaired
    }

    var deviceName: String {
        UIDevice.current.name
    }

    // MARK: - Discovery

    func startBrowsing() {
        guard browser == nil else { return }
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        let browser = NWBrowser(
            for: .bonjour(type: YapPeerSyncConstants.bonjourServiceType, domain: nil),
            using: parameters
        )
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let macs = results.compactMap { result -> YapDiscoveredMac? in
                guard case let .service(name, _, domain, _) = result.endpoint else { return nil }
                return YapDiscoveredMac(
                    name: name,
                    endpoint: YapSyncEndpoint(bonjourName: name, domain: domain.isEmpty ? "local." : domain)
                )
            }
            Task { @MainActor [weak self] in
                self?.discovered = macs.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }
        }
        browser.stateUpdateHandler = { [weak self] newState in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch newState {
                case .ready:
                    self.isBrowsing = true
                    self.browseError = nil
                case .waiting(let error), .failed(let error):
                    self.isBrowsing = false
                    self.browseError = Self.describeBrowse(error)
                case .cancelled:
                    self.isBrowsing = false
                default:
                    break
                }
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stopBrowsing() {
        browser?.cancel()
        browser = nil
        isBrowsing = false
        discovered = []
    }

    private static func describeBrowse(_ error: NWError) -> String {
        // -65570 is kDNSServiceErr_PolicyDenied: Local Network access was refused.
        if case .dns(let code) = error, code == -65570 {
            return "Allow Local Network for Yap in Settings to find your Mac on Wi-Fi."
        }
        return "Can't look for Macs on this network right now."
    }

    // MARK: - Pairing

    /// Checks that `endpoint` is a Mac running Yap Sync.
    func probe(_ endpoint: YapSyncEndpoint) async throws -> YapSyncPing {
        try await client.ping(endpoint)
    }

    func pair(with endpoint: YapSyncEndpoint, pin: String) async throws {
        let response = try await client.pair(
            endpoint,
            pin: pin,
            deviceName: deviceName,
            deviceId: state.deviceId
        )
        guard tokens.saveToken(response.token) else {
            yapLog(.sync, "pair.keychain_failed")
            throw YapPeerSyncError.server(status: 0, message: "Couldn't save the pairing in the Keychain.")
        }
        yapLog(.sync, "pair.ok", ["via": endpoint.kind.rawValue, "tailscale": response.tailscaleHost != nil])

        var next = store.loadSyncState()
        // Keep the address that was actually used to pair: a Bonjour name survives the Mac
        // changing IP, and a typed Tailscale name works away from home. The address the Mac
        // reports for itself is kept as a second route.
        let reported: YapSyncEndpoint? = {
            guard let host = response.host, !host.isEmpty else { return nil }
            return YapSyncEndpoint(host: host, port: response.port ?? YapPeerSyncConstants.defaultPort)
        }()
        next.endpoint = endpoint
        next.fallbackEndpoint = (reported == endpoint) ? nil : reported
        next.lastWorkingEndpoint = endpoint
        next.macName = response.macName
        next.isPaired = true
        next.lastServerTime = 0
        next.lastPushedAt = nil
        next.lastSyncedAt = nil
        next.lastErrorMessage = nil
        let filledExtraHost = autoFillExtraHost(
            from: response.tailscaleHost,
            port: response.port ?? next.knownPort,
            state: &next
        )
        store.saveSyncState(next)
        state = next
        activity = .idle
        if filledExtraHost {
            onDataMerged?()
        }

        await syncNow(full: true)
    }

    /// Fills in the "Away From This Wi-Fi" host from the Tailscale address the Mac reported,
    /// unless the person typed their own. Returns `true` when Settings changed.
    private func autoFillExtraHost(from reported: String?, port: Int, state: inout YapSyncState) -> Bool {
        var settings = store.loadSettings()
        guard YapTailscaleAutoFill.apply(reported: reported, port: port, settings: &settings, state: &state) else {
            return false
        }
        store.saveSettings(settings)
        return true
    }

    func unpair() {
        yapLog(.sync, "unpair")
        pendingAutoSync?.cancel()
        partialVibesFollowUp?.cancel()
        tokens.deleteToken()
        var next = store.loadSyncState()
        next.resetPairing()
        store.saveSyncState(next)
        state = next
        activity = .idle
        // The Vibes and their covers came from that Mac.
        forgetMacVibes()
    }

    private func forgetMacVibes() {
        // With the Vibes goes what was known about the covers that Mac made from private
        // photos. This is the only place it does: a refused token (`markNeedsPairing`)
        // leaves the Vibes on screen, and Privacy Lock still has those covers to hide.
        store.forgetMacVibes()
        macVibes = nil
        lastVibesFetchAt = nil
        artworkUnreachableUntil = nil
        let artwork = artwork
        Task { await artwork.removeAll() }
    }

    // MARK: - Paste Into the Mac

    /// Finds the fastest way to the paired Mac ahead of time. Called when an Action Button
    /// dictation starts: every known address (the one that last worked, the Bonjour
    /// service, the address the Mac reported, the Tailscale host) is asked at once, and
    /// the first to answer is where the paste goes when the user stops talking. Over
    /// cellular this also brings the Tailscale connection up while there is time to.
    ///
    /// Returns at once. Does nothing without a paired Mac.
    func warmMacEndpoints() {
        guard state.isPaired, tokens.loadToken() != nil else { return }
        let candidates = state.endpointCandidates(extra: YapSyncEndpoint.parse(extraHost()))
        guard !candidates.isEmpty else { return }
        warmUp?.cancel()
        warmEndpoint = nil
        let client = client
        let startedAt = Date()
        let task = Task { @MainActor [weak self] () -> YapSyncEndpoint? in
            let reached = await client.fastestReachable(candidates: candidates)
            guard !Task.isCancelled, let self else { return reached }
            self.warmEndpoint = (reached, Date())
            // Which kind of address won and how fast. Never the address itself.
            yapLog(.sync, "paste.warm", [
                "via": reached?.kind.rawValue,
                "reached": reached != nil,
                "candidates": candidates.count,
                "ms": Int(Date().timeIntervalSince(startedAt) * 1000)
            ])
            return reached
        }
        warmUp = task
    }

    /// What the warm-up found, if it is recent enough to still be trusted: the address to
    /// try first, and how long to give the paste.
    private func pastePlan() -> (preferred: YapSyncEndpoint?, budget: TimeInterval) {
        guard let warmEndpoint,
              Date().timeIntervalSince(warmEndpoint.at) < YapPeerSyncClient.warmEndpointLifetime else {
            // No probe, or it is still running: the full budget, every address at once.
            return (nil, YapPeerSyncClient.pasteBudget)
        }
        guard let endpoint = warmEndpoint.endpoint else {
            return (nil, Self.pasteBudgetWhenUnreachable)
        }
        return (endpoint, YapPeerSyncClient.pasteBudget)
    }

    /// Sends one finished dictation to the paired Mac to be pasted into whatever field has
    /// focus there (`POST /v1/paste`). Takes at most 2.2 seconds: the address the warm-up
    /// found goes first, and every other known address is tried alongside it if it is
    /// slow. The Mac pastes a given `id` once, however many addresses it arrives over.
    ///
    /// Never throws and never records a sync error: away from the Mac this simply returns
    /// `.unreachable` and the text stays on the clipboard.
    func pasteToMac(
        id: UUID,
        text: String,
        rawText: String,
        source: YapDictationSource = .actionButton
    ) async -> YapMacPasteOutcome {
        guard state.isPaired, let token = tokens.loadToken() else { return .unreachable }
        let candidates = state.endpointCandidates(extra: YapSyncEndpoint.parse(extraHost()))
        guard !candidates.isEmpty else { return .unreachable }

        let startedAt = Date()
        let plan = pastePlan()
        let preferred = plan.preferred
        let outcome = await client.pasteToMac(
            candidates: candidates,
            preferred: preferred,
            token: token,
            request: YapMacPasteRequest(
                id: id,
                text: text,
                rawText: rawText,
                source: source,
                deviceName: deviceName
            ),
            budget: plan.budget
        )
        if outcome.didPaste {
            // It is there after all: the next dictation gets the full budget again.
            warmEndpoint = nil
        }
        // The outcome and how long it took, never what was pasted or into which app.
        yapLog(.sync, "paste", [
            "outcome": Self.diagnosticName(outcome),
            "ms": Int(Date().timeIntervalSince(startedAt) * 1000),
            "candidates": candidates.count,
            "warm": preferred != nil
        ])
        if case .pasted(_, let macName) = outcome, let macName, !macName.isEmpty, macName != state.macName {
            var next = store.loadSyncState()
            next.macName = macName
            store.saveSyncState(next)
            state = next
        }
        return outcome
    }

    // MARK: - Sync

    /// Coalesces bursts of changes into one sync a moment later.
    func requestAutoSync(after delay: TimeInterval = 1.5) {
        guard state.isPaired, isAutoSyncEnabled() else { return }
        pendingAutoSync?.cancel()
        pendingAutoSync = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(delay * 1000)))
            guard !Task.isCancelled else { return }
            await self?.syncNow(full: false)
        }
    }

    /// - Parameter full: send every local record and ask the Mac for everything ("Sync Now").
    func syncNow(full: Bool) async {
        guard state.isPaired, state.endpoint != nil else { return }
        guard let token = tokens.loadToken() else {
            markNeedsPairing("Pair again to keep syncing.")
            return
        }
        if isSyncing {
            syncAgainWhenDone = true
            return
        }
        isSyncing = true
        activity = .syncing
        defer {
            isSyncing = false
            if syncAgainWhenDone {
                syncAgainWhenDone = false
                requestAutoSync(after: 0.5)
            }
        }

        // Keep running if Yap is sent to the background mid-request.
        let background = UIApplication.shared.beginBackgroundTask(withName: "YapSync")
        defer {
            if background != .invalid {
                UIApplication.shared.endBackgroundTask(background)
            }
        }

        let builtAt = Date()
        let cursor = store.loadSyncState()
        let changedAfter: Date? = full
            ? nil
            : cursor.lastPushedAt.map { Date(timeIntervalSince1970: $0 - 60) }
        // New diagnostic lines ride along. They are only marked as sent once the Mac has
        // answered 200; until then the same lines go out again with the next sync.
        let logs = sendsDiagnosticLogs ? diagnosticLog.pendingBatch() : .empty
        let payload = YapSyncMerger.makePayload(
            deviceId: cursor.deviceId,
            deviceName: deviceName,
            since: full ? 0 : cursor.lastServerTime,
            snapshot: localSnapshot(),
            changedAfter: changedAfter,
            diagnosticLogs: logs.lines
        )

        do {
            // Try each known address in turn; only a connection failure moves on to the next.
            let candidates = cursor.endpointCandidates(extra: YapSyncEndpoint.parse(extraHost()))
            var response: YapSyncResponse?
            var reached: YapSyncEndpoint?
            var lastError: YapPeerSyncError = .unreachable("")
            var latency = 0
            var status = 0
            for candidate in candidates {
                let attemptedAt = Date()
                do {
                    let answer = try await client.syncReturningStatus(candidate, token: token, payload: payload)
                    response = answer.response
                    status = answer.status
                    reached = candidate
                    latency = Int(Date().timeIntervalSince(attemptedAt) * 1000)
                    break
                } catch let error as YapPeerSyncError where Self.isConnectivity(error) {
                    yapLog(.sync, "sync.attempt_failed", [
                        "via": candidate.kind.rawValue,
                        "code": error.diagnosticCode,
                        "ms": Int(Date().timeIntervalSince(attemptedAt) * 1000)
                    ])
                    lastError = error
                }
            }
            guard let response, let reached else { throw lastError }
            // The lines count as delivered on a 200 and nothing else.
            if status == 200 {
                diagnosticLog.markSynced(logs)
            }
            yapLog(.sync, "sync.ok", [
                "status": status,
                "ms": latency,
                "full": full,
                "via": reached.kind.rawValue,
                "sent_dictations": payload.dictations.count,
                "sent_turns": payload.ambientTurns.count,
                "sent_logs": logs.lines.count,
                "sent_learned": payload.learnedCorrections?.count ?? 0,
                "sent_forgotten": payload.learnedCorrections?.filter(\.deleted).count ?? 0,
                "got_dictations": response.dictations.count,
                "got_turns": response.ambientTurns.count,
                "got_learned": response.learnedCorrections?.count
            ])
            apply(response, builtAt: builtAt, reached: reached)
            if logs.hasMore, status == 200 {
                await uploadLogBacklog(to: reached, token: token, deviceId: cursor.deviceId)
            }
            // The Mac's Vibes follow a sync, without holding it up.
            Task { @MainActor [weak self] in
                await self?.fetchVibes(reason: .afterSync)
            }
        } catch let error as YapPeerSyncError {
            yapLog(.sync, "sync.failed", ["code": error.diagnosticCode, "full": full])
            if error == .unauthorized {
                tokens.deleteToken()
                markNeedsPairing("Your Mac no longer recognises this iPhone. Pair again.")
            } else {
                record(failure: error.errorDescription ?? "Sync failed.")
            }
        } catch {
            yapLog(.sync, "sync.failed", ["code": YapDiagnosticLog.code(for: error), "full": full])
            record(failure: "Sync failed.")
        }
    }

    // MARK: - Diagnostic Logs

    /// "Sync Diagnostic Logs" in Mac Sync.
    private var sendsDiagnosticLogs: Bool {
        store.loadSettings().syncDiagnosticLogsToMac
    }

    /// More lines were waiting than fit into the sync: a first sync after a long time away
    /// from the Mac. They go to `POST /v1/logs`, a batch at a time. Anything but a `200`
    /// (a Mac that does not have the endpoint yet, the network going away) just ends this;
    /// what is left rides along with later syncs.
    private func uploadLogBacklog(to endpoint: YapSyncEndpoint, token: String, deviceId: String) async {
        for _ in 0..<Self.maxLogBacklogUploads {
            let batch = diagnosticLog.pendingBatch()
            guard !batch.isEmpty else { return }
            do {
                try await client.uploadLogs(
                    endpoint,
                    token: token,
                    upload: YapDiagnosticLogUpload(deviceId: deviceId, deviceName: deviceName, lines: batch.lines)
                )
                diagnosticLog.markSynced(batch)
            } catch {
                let code = (error as? YapPeerSyncError)?.diagnosticCode ?? YapDiagnosticLog.code(for: error)
                yapLog(.sync, "logs.upload_failed", ["code": code, "lines": batch.lines.count])
                return
            }
            guard batch.hasMore else { return }
        }
    }

    private static func diagnosticName(_ outcome: YapMacPasteOutcome) -> String {
        switch outcome {
        case .pasted: return "pasted"
        case .notPasted: return "not_pasted"
        case .unreachable: return "unreachable"
        }
    }

    private static func isConnectivity(_ error: YapPeerSyncError) -> Bool {
        switch error {
        case .unreachable, .timedOut, .invalidEndpoint: return true
        default: return false
        }
    }

    private func localSnapshot() -> YapSyncSnapshot {
        let settings = store.loadSettings()
        return YapSyncSnapshot(
            history: store.loadHistory(),
            vocabulary: settings.vocabulary,
            snippets: settings.snippets,
            turns: store.loadTurns(),
            learned: store.loadLearnedCorrections()
        )
    }

    private func apply(_ response: YapSyncResponse, builtAt: Date, reached: YapSyncEndpoint) {
        // Read local data again: a dictation may have landed while the request was in flight.
        let local = localSnapshot()
        var next = store.loadSyncState()
        let merged = YapSyncMerger.merge(
            local: local,
            remote: response,
            deletedDictationIds: Set(next.deletedDictationIds),
            deletedTurnIds: Set(next.deletedTurnIds ?? [])
        )

        var changed = false
        if merged.history != local.history {
            store.saveHistory(merged.history)
            changed = true
        }
        if merged.turns != local.turns {
            store.saveTurns(merged.turns)
            changed = true
        }
        if merged.vocabulary != local.vocabulary || merged.snippets != local.snippets {
            var settings = store.loadSettings()
            settings.vocabulary = merged.vocabulary
            settings.snippets = merged.snippets
            store.saveSettings(settings)
            changed = true
        }
        if merged.learned != local.learned {
            store.saveLearnedCorrections(merged.learned)
            changed = true
        }
        if autoFillExtraHost(from: response.tailscaleHost, port: next.knownPort, state: &next) {
            changed = true
        }

        if response.serverTime > 0 {
            next.lastServerTime = response.serverTime
        }
        next.lastPushedAt = builtAt.timeIntervalSince1970
        next.lastSyncedAt = Date().timeIntervalSince1970
        next.lastErrorMessage = nil
        next.lastWorkingEndpoint = reached
        if !response.macName.isEmpty {
            next.macName = response.macName
        }
        store.saveSyncState(next)
        state = next
        activity = .idle

        if changed {
            onDataMerged?()
        }
    }

    // MARK: - Vibes

    private enum VibesReason: String {
        /// A sync just finished. Skipped when the Mac was asked a moment ago.
        case afterSync = "sync"
        /// Pull-to-refresh on the Vibes tab: always asks, and checks every cover again.
        case userRefresh = "refresh"
        /// The Mac had not read every transcript yet and was asked once more.
        case partialFollowUp = "partial"
    }

    /// Pull-to-refresh on the Vibes tab: a sync, then the Mac's Vibes and covers. Without a
    /// Mac there is nothing to fetch, and the tab shows what this iPhone has.
    func refreshVibes() async {
        guard state.isPaired else { return }
        await syncNow(full: false)
        await fetchVibes(reason: .userRefresh)
    }

    /// `GET /v1/vibes`, then the covers for what is on the first screen.
    private func fetchVibes(reason: VibesReason) async {
        guard state.isPaired, let token = tokens.loadToken() else { return }
        if reason == .afterSync, let last = lastVibesFetchAt,
           Date().timeIntervalSince(last) < Self.vibesCooldown {
            return
        }
        // One request at a time. A pull-to-refresh during one waits for it and asks again,
        // so it never ends before there is something new to show.
        if isFetchingVibes {
            guard reason == .userRefresh else { return }
            while isFetchingVibes {
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
        isFetchingVibes = true
        isRefreshingVibes = true
        lastVibesFetchAt = Date()
        defer {
            isFetchingVibes = false
            isRefreshingVibes = false
        }

        let startedAt = Date()
        let candidates = state.endpointCandidates(extra: YapSyncEndpoint.parse(extraHost()))
        var fetched: YapVibesSnapshot?
        var failure = "unreachable"
        for candidate in candidates {
            do {
                fetched = try await client.vibes(candidate, token: token)
                break
            } catch let error as YapPeerSyncError where Self.isConnectivity(error) {
                failure = error.diagnosticCode
            } catch let error as YapPeerSyncError {
                // The Mac answered. A 404 is a Mac from before Vibes were synced; a 401 is for
                // the next sync to deal with. Neither is worth another address.
                failure = error.diagnosticCode
                break
            } catch {
                failure = YapDiagnosticLog.code(for: error)
                break
            }
        }
        // Unpaired while the request was under way: these Vibes are no longer wanted.
        guard state.isPaired else { return }
        guard let snapshot = fetched else {
            yapLog(.sync, "vibes.failed", ["code": failure, "reason": reason.rawValue])
            return
        }

        artworkUnreachableUntil = nil
        store.saveVibesSnapshot(snapshot)
        if snapshot != macVibes {
            macVibes = snapshot
        }
        let covers = await prefetchArtwork(for: snapshot, policy: reason == .userRefresh ? .revalidate : .ifStale)
        // Counts only: never a title, a caption or a summary.
        yapLog(.sync, "vibes.sync", [
            "days": snapshot.days.count,
            "meetings": snapshot.meetings.count,
            "locked": snapshot.meetings.filter(\.isLocked).count,
            "persona": snapshot.persona != nil,
            "partial": snapshot.isPartial,
            "reason": reason.rawValue,
            "artworkCached": covers.cached,
            "artworkDownloaded": covers.downloaded,
            "artworkNotModified": covers.notModified,
            "artworkFailed": covers.failed,
            "ms": Int(Date().timeIntervalSince(startedAt) * 1000)
        ])

        // A partial answer is asked for again once, a moment later. The follow-up never
        // schedules another, so a Mac that stays partial is not asked in a loop.
        partialVibesFollowUp?.cancel()
        if snapshot.isPartial, reason != .partialFollowUp {
            partialVibesFollowUp = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(Int(Self.partialVibesDelay * 1000)))
                guard !Task.isCancelled else { return }
                await self?.fetchVibes(reason: .partialFollowUp)
            }
        }
    }

    // MARK: - Cover Art

    /// Fetches one cover from the paired Mac, conditionally when `cachedEtag` is given.
    /// `nil` when no address answered. Handed to `YapArtworkCache`, which decides when to ask.
    var artworkFetcher: YapArtworkCache.Fetcher {
        { [weak self] id, cachedEtag in
            await self?.fetchArtwork(id: id, cachedEtag: cachedEtag)
        }
    }

    private func fetchArtwork(id: String, cachedEtag: String?) async -> YapArtworkResponse? {
        guard state.isPaired, let token = tokens.loadToken() else { return nil }
        if let until = artworkUnreachableUntil, Date() < until { return nil }
        for candidate in state.endpointCandidates(extra: YapSyncEndpoint.parse(extraHost())) {
            do {
                return try await client.artwork(candidate, token: token, id: id, cachedEtag: cachedEtag)
            } catch let error as YapPeerSyncError where Self.isConnectivity(error) {
                continue
            } catch {
                // The Mac answered and has no such cover (it changed, or was locked since).
                return nil
            }
        }
        artworkUnreachableUntil = Date().addingTimeInterval(Self.artworkUnreachablePause)
        return nil
    }

    /// The persona's cover and those of the newest days and meetings, a few at a time, so
    /// they are there when the Vibes tab opens and stay there away from the Mac.
    private func prefetchArtwork(
        for snapshot: YapVibesSnapshot,
        policy: YapArtworkCache.Policy
    ) async -> (cached: Int, downloaded: Int, notModified: Int, failed: Int) {
        let references = snapshot.artworkToPrefetch(perList: Self.artworkPrefetchPerList)
        guard !references.isEmpty else { return (0, 0, 0, 0) }
        let cache = artwork
        let fetch = artworkFetcher
        let outcomes = await withTaskGroup(of: YapArtworkCache.Outcome.self) { group -> [YapArtworkCache.Outcome] in
            var results: [YapArtworkCache.Outcome] = []
            var waiting = references.makeIterator()
            for _ in 0..<Self.artworkPrefetchConcurrency {
                guard let reference = waiting.next() else { break }
                group.addTask { await cache.load(reference, policy: policy, fetch: fetch).1 }
            }
            for await outcome in group {
                results.append(outcome)
                if let reference = waiting.next() {
                    group.addTask { await cache.load(reference, policy: policy, fetch: fetch).1 }
                }
            }
            return results
        }
        func count(_ outcome: YapArtworkCache.Outcome) -> Int {
            outcomes.filter { $0 == outcome }.count
        }
        return (count(.cached), count(.downloaded), count(.notModified), count(.failed))
    }

    private func record(failure message: String) {
        var next = store.loadSyncState()
        next.lastErrorMessage = message
        store.saveSyncState(next)
        state = next
        activity = .failed(message)
    }

    /// The Mac no longer takes this iPhone's token, or the token is gone. The Mac's Vibes
    /// and covers stay as they are, and so does everything Privacy Lock hides among them.
    private func markNeedsPairing(_ message: String) {
        var next = store.loadSyncState()
        next.isPaired = false
        next.lastErrorMessage = message
        store.saveSyncState(next)
        state = next
        activity = .failed(message)
    }
}
