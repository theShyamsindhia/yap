import Foundation

// The requests behind a paired Mac's session on this iPhone and behind streaming compute,
// the poller that finds which Mac has a session running, and the chunker that cuts a
// dictation into the pieces a stream sends.
//
// Every request goes to one paired Mac, under that Mac's own token, over the transport Yap
// Sync and Paired Mac Compute use. Its addresses are tried in the order `YapPairedMac`
// gives them: the one that worked last, its Bonjour service, the address it reported on the
// local network, then "Away From This Wi-Fi" (Tailscale). An address that accepts no
// connection hands on to the next. One that took the request is never followed by another,
// whatever became of the answer: a second "pause" would resume.
//
// What fails is a `YapComputeFailure`, as with `YapMacComputeAPI`, so a Mac that is busy,
// switched off for compute or out of reach reads the same everywhere.

// MARK: - Timing

public enum YapRemoteMacTiming {
    /// How long one address gets to accept a connection before the next is tried.
    public static let connectTimeout: TimeInterval = YapComputeTiming.connectTimeout
    /// What a Mac is doing: a small answer it has at hand.
    public static let statusTimeout: TimeInterval = 3.0
    /// The same with Quick Catch-Up in it, which the Mac may have to write first.
    public static let catchUpTimeout: TimeInterval = 20.0
    /// Start, stop, pause and mark.
    public static let actionTimeout: TimeInterval = 6.0
    /// One piece of audio. A Mac slower than this is not keeping up with speech.
    public static let chunkTimeout: TimeInterval = 4.0
    /// Dropping a stream is a courtesy to the Mac; nothing waits on it for long.
    public static let cancelTimeout: TimeInterval = 2.0

    /// How often a Mac is asked what it is doing while Yap is in front.
    public static let pollInterval: TimeInterval = 5.0
    /// And while a session of its is being shown, when the clock and latest line matter.
    public static let activePollInterval: TimeInterval = 2.0
    /// A Mac that stops answering keeps its session on screen this long: one missed answer
    /// on a train is not the end of a meeting.
    public static let sessionGrace: TimeInterval = 20.0

    public static func pollInterval(hasActiveSession: Bool) -> TimeInterval {
        hasActiveSession ? activePollInterval : pollInterval
    }
}

// MARK: - Requests

/// The HTTP side of a paired Mac's remote session and of streaming compute.
public struct YapRemoteMacAPI: Sendable {
    private let transport: YapSyncTransport
    private let connectTimeout: TimeInterval
    private let routes = RouteMemory()

    public init(transport: YapSyncTransport, connectTimeout: TimeInterval = YapRemoteMacTiming.connectTimeout) {
        self.transport = transport
        self.connectTimeout = connectTimeout
    }

    // MARK: Building Requests

    public static let statusPath = "/v1/remote/status"
    public static let actionPath = "/v1/remote/action"
    public static let streamChunkPath = "/v1/compute/stream/chunk"
    public static let streamFinishPath = "/v1/compute/stream/finish"
    public static let streamCancelPath = "/v1/compute/stream/cancel"

    /// Catch-Up looks back between a minute and two hours.
    public static func clampedWindow(_ minutes: Int) -> Int {
        min(120, max(1, minutes))
    }

    public static func statusRequest(token: String, windowMinutes: Int = 5, includeCatchUp: Bool = false) -> YapHTTPRequest {
        let query = "windowMinutes=\(clampedWindow(windowMinutes))&includeCatchUp=\(includeCatchUp ? "true" : "false")"
        return YapHTTPRequest(method: "GET", path: "\(statusPath)?\(query)", headers: authorization(token))
    }

    public static func actionRequest(token: String, body: YapRemoteMacActionRequest) throws -> YapHTTPRequest {
        try post(actionPath, token: token, body: body)
    }

    public static func streamChunkRequest(token: String, body: YapComputeStreamChunkRequest) throws -> YapHTTPRequest {
        try post(streamChunkPath, token: token, body: body)
    }

    public static func streamFinishRequest(token: String, body: YapComputeStreamFinishRequest) throws -> YapHTTPRequest {
        try post(streamFinishPath, token: token, body: body)
    }

    public static func streamCancelRequest(token: String, sessionId: String) throws -> YapHTTPRequest {
        try post(streamCancelPath, token: token, body: YapComputeStreamCancelRequest(sessionId: sessionId))
    }

    private static func authorization(_ token: String) -> [String: String] {
        ["Authorization": "Bearer \(token)"]
    }

    private static func post<Body: Encodable>(_ path: String, token: String, body: Body) throws -> YapHTTPRequest {
        var headers = authorization(token)
        headers["Content-Type"] = "application/json"
        // Base64 is full of slashes. Left as they are, a piece of audio weighs what the
        // chunker counted on, and not a slash more.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return YapHTTPRequest(method: "POST", path: path, headers: headers, body: try encoder.encode(body))
    }

    // MARK: A Mac's Session

    /// `GET /v1/remote/status`: what `mac` is doing right now.
    ///
    /// - Parameters:
    ///   - windowMinutes: how far back Quick Catch-Up looks, when it is asked for.
    ///   - includeCatchUp: have the Mac write Catch-Up into the answer. It can take the
    ///     Mac's language model a while, so the request is given longer.
    public func fetchRemoteStatus(
        from mac: YapPairedMac,
        windowMinutes: Int = 5,
        includeCatchUp: Bool = false
    ) async throws -> YapRemoteMacStatus {
        let request = Self.statusRequest(token: mac.token, windowMinutes: windowMinutes, includeCatchUp: includeCatchUp)
        let timeout = includeCatchUp ? YapRemoteMacTiming.catchUpTimeout : YapRemoteMacTiming.statusTimeout
        let response = try await exchange(request, with: mac, timeout: timeout)
        let status = try Self.answer(YapRemoteMacStatus.self, in: response)
        return Self.filledIn(status, from: mac)
    }

    /// `POST /v1/remote/action`: start a meeting, stop, pause or resume, mark the moment, or
    /// ask for Quick Catch-Up of the last `windowMinutes`.
    ///
    /// An answer with `ok: false` is returned, not thrown: the Mac heard the request and
    /// says in `message` why it did not act on it.
    public func sendRemoteAction(
        _ action: YapRemoteMacActionKind,
        windowMinutes: Int? = nil,
        to mac: YapPairedMac
    ) async throws -> YapRemoteMacActionResponse {
        let body = YapRemoteMacActionRequest(
            action: action,
            windowMinutes: action == .catchUp ? Self.clampedWindow(windowMinutes ?? 5) : nil
        )
        guard let request = try? Self.actionRequest(token: mac.token, body: body) else {
            throw YapComputeFailure.badResponse
        }
        let timeout = action == .catchUp ? YapRemoteMacTiming.catchUpTimeout : YapRemoteMacTiming.actionTimeout
        let response = try await exchange(request, with: mac, timeout: timeout)
        if let failure = YapMacComputeAPI.failure(for: response) {
            // A refusal with a reason in it ("No meeting is running") is still an answer.
            if case .server = failure,
               let refusal = try? JSONDecoder().decode(YapRemoteMacActionResponse.self, from: response.body),
               !refusal.ok {
                return Self.filledIn(refusal, from: mac)
            }
            throw failure
        }
        return Self.filledIn(try Self.answer(YapRemoteMacActionResponse.self, in: response), from: mac)
    }

    // MARK: Streaming Compute

    /// `POST /v1/compute/stream/chunk`: the next piece of audio in, the words so far out.
    public func sendStreamChunk(
        _ request: YapComputeStreamChunkRequest,
        to mac: YapPairedMac
    ) async throws -> YapComputeStreamChunkResponse {
        guard let http = try? Self.streamChunkRequest(token: mac.token, body: request) else {
            throw YapComputeFailure.badResponse
        }
        let response = try await exchange(http, with: mac, timeout: YapRemoteMacTiming.chunkTimeout)
        return try Self.answer(YapComputeStreamChunkResponse.self, in: response)
    }

    /// `POST /v1/compute/stream/finish`: no more audio is coming; the finished text out.
    ///
    /// - Parameter timeout: how long the Mac gets for its last pass and its polish.
    ///   `YapComputeTiming.budget(audioSeconds:)` is the measure for a long dictation.
    public func finishStream(
        _ request: YapComputeStreamFinishRequest,
        on mac: YapPairedMac,
        timeout: TimeInterval = YapComputeTiming.computeBudget
    ) async throws -> YapComputeStreamFinishResponse {
        guard let http = try? Self.streamFinishRequest(token: mac.token, body: request) else {
            throw YapComputeFailure.badResponse
        }
        let response = try await exchange(http, with: mac, timeout: timeout)
        var answer = try Self.answer(YapComputeStreamFinishResponse.self, in: response)
        if answer.sessionId.isEmpty {
            answer.sessionId = request.sessionId
        }
        return answer
    }

    /// `POST /v1/compute/stream/cancel`: the Mac drops what it holds of the stream. Nothing
    /// is reported back: a Mac that cannot be told forgets the stream by itself.
    public func cancelStream(sessionId: String, on mac: YapPairedMac) async {
        guard let http = try? Self.streamCancelRequest(token: mac.token, sessionId: sessionId) else { return }
        _ = try? await exchange(http, with: mac, timeout: YapRemoteMacTiming.cancelTimeout)
    }

    /// `GET /v1/compute/capabilities`, read for what `YapThinClientOffloadPolicy` asks:
    /// is `mac` in reach, is its compute ready, and does it take streams.
    public func fetchThinClientReadiness(
        of mac: YapPairedMac,
        timeout: TimeInterval = YapComputeTiming.probeTimeout,
        now: @Sendable () -> Date = { Date() }
    ) async -> YapThinClientMacReadiness {
        var readiness = YapThinClientMacReadiness(macID: mac.id, isReachable: false, checkedAt: now())
        let request = YapMacComputeAPI.capabilitiesRequest(token: mac.token)
        guard let response = try? await exchange(request, with: mac, timeout: timeout) else { return readiness }
        readiness.checkedAt = now()
        readiness.isReachable = true
        if let failure = YapMacComputeAPI.failure(for: response) {
            readiness.isBusy = failure == .busy
            return readiness
        }
        guard let capabilities = try? JSONDecoder().decode(YapMacComputeCapabilities.self, from: response.body) else {
            return readiness
        }
        let streams = try? JSONDecoder().decode(YapComputeStreamCapabilities.self, from: response.body)
        readiness.isComputeReady = capabilities.isUsable
        readiness.isBusy = capabilities.busy ?? false
        readiness.supportsStreaming = streams?.supportsStreaming ?? false
        return readiness
    }

    // MARK: Routing

    /// The address `macID` last answered at, to keep as its `lastWorkingEndpoint`.
    public func lastReachedEndpoint(for macID: UUID) -> YapSyncEndpoint? {
        routes.endpoint(for: macID)
    }

    /// How `macID` was last reached: over the local network, or over Tailscale.
    public func lastTransport(for mac: YapPairedMac) -> YapComputeTransport? {
        routes.endpoint(for: mac.id).map { YapComputeTransport.classify($0, mac: mac) }
    }

    /// The addresses of `mac`, the one that answered this API last in front.
    func candidates(for mac: YapPairedMac) -> [YapSyncEndpoint] {
        var seen = Set<YapSyncEndpoint>()
        return ([routes.endpoint(for: mac.id)].compactMap { $0 } + mac.endpointCandidates())
            .filter { seen.insert($0).inserted }
    }

    /// Sends `request` to the first address of `mac` that accepts a connection, and returns
    /// what came back, whatever its status.
    private func exchange(
        _ request: YapHTTPRequest,
        with mac: YapPairedMac,
        timeout: TimeInterval
    ) async throws -> YapHTTPResponse {
        guard !mac.token.isEmpty else { throw YapComputeFailure.unauthorized }
        let candidates = candidates(for: mac)
        guard !candidates.isEmpty else { throw YapComputeFailure.unreachable }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .milliseconds(Int((max(0, timeout) * 1000).rounded())))

        for endpoint in candidates {
            try Task.checkCancellation()
            let left = clock.now.duration(to: deadline)
            let remaining = Double(left.components.seconds) + Double(left.components.attoseconds) / 1e18
            // The time for this request is spent, on addresses that did not answer.
            guard remaining > 0 else { throw YapComputeFailure.timeout }
            do {
                let response = try await transport.send(
                    request,
                    to: endpoint,
                    timeout: remaining,
                    connectTimeout: min(remaining, connectTimeout)
                )
                // It answered, even if only to say no: the address is good.
                routes.remember(endpoint, for: mac.id)
                return response
            } catch {
                if error is CancellationError { throw error }
                let failure = YapMacComputeAPI.failure(for: error)
                guard failure == .unreachable else { throw failure }
                routes.forget(endpoint, for: mac.id)
            }
        }
        throw YapComputeFailure.unreachable
    }

    private static func answer<Answer: Decodable>(_ type: Answer.Type, in response: YapHTTPResponse) throws -> Answer {
        try YapMacComputeAPI.decode(type, from: response).get()
    }

    /// A Mac that leaves out its name or id is the Mac that was asked.
    private static func filledIn(_ status: YapRemoteMacStatus, from mac: YapPairedMac) -> YapRemoteMacStatus {
        var status = status
        if status.macId.isEmpty { status.macId = mac.id.uuidString }
        if status.macName.isEmpty { status.macName = mac.macName }
        return status
    }

    private static func filledIn(_ response: YapRemoteMacActionResponse, from mac: YapPairedMac) -> YapRemoteMacActionResponse {
        var response = response
        response.status = response.status.map { filledIn($0, from: mac) }
        return response
    }

    /// Where each Mac answered last. Shared by every copy of the API it was made for.
    private final class RouteMemory: @unchecked Sendable {
        private let lock = NSLock()
        private var endpoints: [UUID: YapSyncEndpoint] = [:]

        func endpoint(for macID: UUID) -> YapSyncEndpoint? {
            lock.lock()
            defer { lock.unlock() }
            return endpoints[macID]
        }

        func remember(_ endpoint: YapSyncEndpoint, for macID: UUID) {
            lock.lock()
            endpoints[macID] = endpoint
            lock.unlock()
        }

        func forget(_ endpoint: YapSyncEndpoint, for macID: UUID) {
            lock.lock()
            if endpoints[macID] == endpoint {
                endpoints[macID] = nil
            }
            lock.unlock()
        }
    }
}

// MARK: - Finding the Mac With a Session

/// A session running on one paired Mac.
public struct YapRemoteMacSession: Equatable, Identifiable, Sendable {
    /// `YapPairedMac.id`: this iPhone's own id for the Mac.
    public var macID: UUID
    public var macName: String
    public var status: YapRemoteMacStatus
    /// The Mac did not answer just now, and this is what it said a moment ago.
    public var isStale: Bool

    public init(macID: UUID, macName: String, status: YapRemoteMacStatus, isStale: Bool = false) {
        self.macID = macID
        self.macName = macName
        self.status = status
        self.isStale = isStale
    }

    /// One id per session: the Mac and when the session began.
    public var id: String {
        "\(macID.uuidString)#\(Int((status.startedAt ?? 0).rounded()))"
    }
}

/// What one round of asking every paired Mac found.
public struct YapRemoteMacPollResult: Equatable, Sendable {
    /// Every Mac with a session running, in the order the Macs are asked.
    public var sessions: [YapRemoteMacSession]
    /// The sessions a Live Activity may show: the switch is on and the session was not
    /// sent away. Meetings first, then Ambient, each in the order of `sessions`.
    public var mirrorCandidates: [YapRemoteMacSession]
    /// Macs that answered with nothing running.
    public var idleMacIDs: [UUID]
    /// Macs that did not give an answer, and why.
    public var failures: [UUID: YapComputeFailure]
    /// The preference as it stands after this round: a dismissal is dropped once its
    /// session is over. Save it when `preferenceChanged`.
    public var preference: YapRemoteLiveMirrorPreference
    public var preferenceChanged: Bool

    public init(
        sessions: [YapRemoteMacSession] = [],
        mirrorCandidates: [YapRemoteMacSession] = [],
        idleMacIDs: [UUID] = [],
        failures: [UUID: YapComputeFailure] = [:],
        preference: YapRemoteLiveMirrorPreference = YapRemoteLiveMirrorPreference(),
        preferenceChanged: Bool = false
    ) {
        self.sessions = sessions
        self.mirrorCandidates = mirrorCandidates
        self.idleMacIDs = idleMacIDs
        self.failures = failures
        self.preference = preference
        self.preferenceChanged = preferenceChanged
    }

    /// The one session to show when there is room for one.
    public var mirrored: YapRemoteMacSession? {
        mirrorCandidates.first
    }

    public var hasActiveSession: Bool {
        !sessions.isEmpty
    }
}

/// Asks every paired Mac what it is doing and works out which session, if any, this iPhone
/// shows. It keeps what each Mac said last, so that one answer lost on the way does not
/// take a meeting off the screen. It stores nothing and starts no timer: whoever owns it
/// calls `poll` as often as `YapRemoteMacTiming.pollInterval(hasActiveSession:)` says.
public actor YapRemoteMacSessionPoller {
    public typealias Fetch = @Sendable (YapPairedMac) async throws -> YapRemoteMacStatus

    private let fetch: Fetch
    private let grace: TimeInterval
    private var lastSeen: [UUID: (session: YapRemoteMacSession, at: Date)] = [:]

    public init(grace: TimeInterval = YapRemoteMacTiming.sessionGrace, fetch: @escaping Fetch) {
        self.fetch = fetch
        self.grace = grace
    }

    public init(
        api: YapRemoteMacAPI,
        windowMinutes: Int = 5,
        includeCatchUp: Bool = false,
        grace: TimeInterval = YapRemoteMacTiming.sessionGrace
    ) {
        self.init(grace: grace) { mac in
            try await api.fetchRemoteStatus(from: mac, windowMinutes: windowMinutes, includeCatchUp: includeCatchUp)
        }
    }

    /// The Macs that are asked, in order: the ones named in `priority` first, then the rest
    /// by when they were paired. Whether a Mac is used for compute plays no part, only
    /// whether this iPhone still has its token.
    public static func targets(_ macs: [YapPairedMac], priority: [UUID]) -> [YapPairedMac] {
        YapComputeRouter.ordered(macs, priority: priority).filter { !$0.token.isEmpty }
    }

    /// Asks every Mac at once.
    ///
    /// - Parameters:
    ///   - macs: every paired Mac, with its token filled in.
    ///   - priority: `YapComputePreference.macPriorityOrder`.
    public func poll(
        macs: [YapPairedMac],
        priority: [UUID] = [],
        preference: YapRemoteLiveMirrorPreference,
        now: Date = Date()
    ) async -> YapRemoteMacPollResult {
        let targets = Self.targets(macs, priority: priority)
        let fetch = fetch
        var answers: [UUID: Result<YapRemoteMacStatus, YapComputeFailure>] = [:]
        await withTaskGroup(of: (UUID, Result<YapRemoteMacStatus, YapComputeFailure>).self) { group in
            for mac in targets {
                group.addTask {
                    do {
                        return (mac.id, .success(try await fetch(mac)))
                    } catch {
                        return (mac.id, .failure(YapMacComputeAPI.failure(for: error)))
                    }
                }
            }
            for await (id, answer) in group {
                answers[id] = answer
            }
        }

        // A Mac that is no longer paired has nothing to keep.
        let paired = Set(macs.map(\.id))
        lastSeen = lastSeen.filter { paired.contains($0.key) }

        var observations: [YapRemoteMacSessionSelector.Observation] = []
        for mac in targets {
            switch answers[mac.id] {
            case .success(let status):
                let session = YapRemoteMacSession(
                    macID: mac.id,
                    macName: status.macName.isEmpty ? mac.macName : status.macName,
                    status: status
                )
                lastSeen[mac.id] = status.hasActiveSession ? (session, now) : nil
                observations.append(.answered(session))
            case .failure(let failure):
                if YapRemoteMacSessionSelector.isPassing(failure),
                   let last = lastSeen[mac.id], now.timeIntervalSince(last.at) <= grace {
                    var session = last.session
                    session.isStale = true
                    observations.append(.remembered(session, failure))
                } else {
                    lastSeen[mac.id] = nil
                    observations.append(.failed(mac.id, failure))
                }
            case nil:
                observations.append(.failed(mac.id, .unreachable))
            }
        }

        var preference = preference
        let pruned = preference.prune(to: macs)
        var result = YapRemoteMacSessionSelector.select(observations, preference: preference)
        result.preferenceChanged = result.preferenceChanged || pruned
        return result
    }

    /// Forgets what the Macs said: after unpairing, or when the user signs the feature off.
    public func reset() {
        lastSeen.removeAll()
    }
}

/// The part of the poller with nothing to wait for: from what each Mac said to what is shown.
public enum YapRemoteMacSessionSelector {
    public enum Observation: Equatable, Sendable {
        /// The Mac answered just now.
        case answered(YapRemoteMacSession)
        /// It did not, and what it said a moment ago still stands.
        case remembered(YapRemoteMacSession, YapComputeFailure)
        case failed(UUID, YapComputeFailure)
    }

    /// A failure that says nothing about the session: the Mac may be recording all the
    /// same. A token it refuses, or a Mac from before all this, is a different matter.
    public static func isPassing(_ failure: YapComputeFailure) -> Bool {
        switch failure {
        case .unreachable, .timeout, .busy: return true
        case .disabled, .unavailable, .unauthorized, .unsupported, .badResponse, .server: return false
        }
    }

    /// - Parameter observations: one per Mac, in the order the Macs are asked.
    public static func select(
        _ observations: [Observation],
        preference: YapRemoteLiveMirrorPreference
    ) -> YapRemoteMacPollResult {
        var preference = preference
        var result = YapRemoteMacPollResult()
        for observation in observations {
            switch observation {
            case .answered(let session):
                // Only an answer ends a dismissal: silence is not the end of a session.
                if preference.note(session.status, macID: session.macID.uuidString) {
                    result.preferenceChanged = true
                }
                if session.status.hasActiveSession {
                    result.sessions.append(session)
                } else {
                    result.idleMacIDs.append(session.macID)
                }
            case .remembered(let session, let failure):
                result.failures[session.macID] = failure
                if session.status.hasActiveSession {
                    result.sessions.append(session)
                }
            case .failed(let macID, let failure):
                result.failures[macID] = failure
            }
        }
        let shown = result.sessions.filter { preference.shouldMirror(macID: $0.macID, status: $0.status) }
        // A meeting was started on purpose and Ambient runs all day: the meeting is the one
        // to show when both are going on different Macs.
        result.mirrorCandidates = shown.filter { $0.status.mode == .meeting }
            + shown.filter { $0.status.mode != .meeting }
        result.preference = preference
        return result
    }
}

// MARK: - Cutting Audio Into a Stream

/// Cuts captured audio into the pieces `POST /v1/compute/stream/chunk` takes, and keeps all
/// of it meanwhile.
///
/// The audio goes in as it comes off the microphone: 16 kHz mono floats, any number at a
/// time. What comes out is numbered, 16-bit PCM in Base64, about a second each for a
/// dictation and never more than 128 KB as a request. Whatever is fed in also stays in
/// `fallbackSamples`,
/// so if the Mac lets go in the middle of a sentence, this iPhone's own recognizer reads
/// the whole dictation from its first word and nothing has to be said again.
public struct YapAudioStreamChunker: Sendable {
    public struct Configuration: Equatable, Sendable {
        public var sampleRate: Int
        /// How much audio one piece holds.
        public var chunkSeconds: Double
        /// The most one piece may weigh on the wire, in bytes: its Base64 audio and the
        /// few fields around it.
        public var maxChunkBytes: Int
        /// How much audio is kept for this iPhone to fall back on. Past it the oldest goes.
        public var maxFallbackSeconds: Double

        public static let defaultMaxChunkBytes = 128 * 1024
        /// Room left in a piece for everything that is not audio: the session id, the
        /// sequence number and the JSON that holds them.
        public static let envelopeBytes = 512

        public init(
            sampleRate: Int = YapComputeAudio.sampleRate,
            chunkSeconds: Double = 1.0,
            maxChunkBytes: Int = Configuration.defaultMaxChunkBytes,
            maxFallbackSeconds: Double = 600
        ) {
            self.sampleRate = max(1, sampleRate)
            self.chunkSeconds = chunkSeconds
            self.maxChunkBytes = maxChunkBytes
            self.maxFallbackSeconds = maxFallbackSeconds
        }

        /// A dictation is sent a second at a time, so its words show as they are said, and
        /// ten minutes of it are kept. Ambient and a meeting are in no such hurry and run
        /// for hours: two seconds a piece, and the last two minutes kept, which is more
        /// than a Mac ever has still to answer for.
        public static func standard(for mode: YapComputeStreamMode) -> Configuration {
            switch mode {
            case .dictation: return Configuration(chunkSeconds: 1.0, maxFallbackSeconds: 600)
            case .ambient, .meeting: return Configuration(chunkSeconds: 2.0, maxFallbackSeconds: 120)
            }
        }

        /// The most samples a piece can hold inside `maxChunkBytes`: three bytes of audio
        /// become four of Base64, and a sample is two bytes.
        public var maxSamplesPerChunk: Int {
            let audioBytes = max(4, maxChunkBytes - Self.envelopeBytes)
            return max(1, (audioBytes / 4) * 3 / 2)
        }

        public var samplesPerChunk: Int {
            let wanted = Int((chunkSeconds * Double(sampleRate)).rounded())
            return max(1, min(wanted, maxSamplesPerChunk))
        }

        public var maxFallbackSamples: Int {
            max(0, Int((maxFallbackSeconds * Double(sampleRate)).rounded()))
        }
    }

    public let sessionId: String
    public let mode: YapComputeStreamMode
    public let configuration: Configuration

    /// The number the next piece gets. Also how many pieces have been cut.
    public private(set) var nextSeq = 0
    /// Every sample ever fed in.
    public private(set) var totalSampleCount = 0

    /// Audio waiting for enough company to make a piece.
    private var pending: [Float] = []
    private var pendingHasSpeech = false
    /// The audio kept for this iPhone. Allowed to run a little over its limit between
    /// trims, so that a long session is not shifted down on every buffer.
    private var kept: [Float] = []

    public init(
        sessionId: String = UUID().uuidString,
        mode: YapComputeStreamMode = .dictation,
        configuration: Configuration? = nil
    ) {
        self.sessionId = sessionId
        self.mode = mode
        self.configuration = configuration ?? .standard(for: mode)
    }

    // MARK: Feeding Audio In

    /// Takes the next buffer off the microphone and returns the pieces it completed, in
    /// order: none while a piece is still filling, several for a long buffer.
    ///
    /// - Parameter isSpeech: voice was heard in `samples`. A piece is marked as speech when
    ///   any of the audio in it was.
    public mutating func append(_ samples: [Float], isSpeech: Bool = true) -> [YapComputeStreamChunkRequest] {
        guard !samples.isEmpty else { return [] }
        totalSampleCount += samples.count
        keep(samples)

        let size = configuration.samplesPerChunk
        var chunks: [YapComputeStreamChunkRequest] = []
        var offset = 0
        while offset < samples.count {
            let take = min(size - pending.count, samples.count - offset)
            pending.append(contentsOf: samples[offset..<(offset + take)])
            pendingHasSpeech = pendingHasSpeech || isSpeech
            offset += take
            if pending.count >= size {
                chunks.append(cut())
            }
        }
        return chunks
    }

    /// The audio left over when the user stops: shorter than a piece, and the last one.
    /// `nil` when the audio ended exactly on a piece.
    public mutating func finish() -> YapComputeStreamChunkRequest? {
        pending.isEmpty ? nil : cut()
    }

    private mutating func cut() -> YapComputeStreamChunkRequest {
        let chunk = YapComputeStreamChunkRequest(
            sessionId: sessionId,
            seq: nextSeq,
            mode: mode,
            format: YapOffloadWireFormat.pcm16k.rawValue,
            sampleRate: configuration.sampleRate,
            audioBase64: YapComputeAudio.pcm16(pending).base64EncodedString(),
            isSpeech: pendingHasSpeech
        )
        nextSeq += 1
        pending.removeAll(keepingCapacity: true)
        pendingHasSpeech = false
        return chunk
    }

    // MARK: What This iPhone Keeps

    private mutating func keep(_ samples: [Float]) {
        let limit = configuration.maxFallbackSamples
        guard limit > 0 else { return }
        kept.append(contentsOf: samples)
        // Trimmed back to the limit only once it is an eighth over.
        if kept.count > limit + max(configuration.sampleRate, limit / 8) {
            kept.removeFirst(kept.count - limit)
        }
    }

    /// The audio for this iPhone's own recognizer: all of it, or the latest
    /// `maxFallbackSeconds` of something longer.
    public var fallbackSamples: [Float] {
        let limit = configuration.maxFallbackSamples
        return kept.count > limit ? Array(kept.suffix(limit)) : kept
    }

    /// Samples that are no longer kept: the start of something longer than the limit.
    public var droppedFallbackSampleCount: Int {
        totalSampleCount - min(totalSampleCount, min(kept.count, configuration.maxFallbackSamples))
    }

    /// `fallbackSamples` is everything that was said, from the first sample.
    public var isFallbackComplete: Bool {
        droppedFallbackSampleCount == 0
    }

    /// Samples fed in and not yet in a piece.
    public var pendingSampleCount: Int {
        pending.count
    }

    public var capturedSeconds: Double {
        Double(totalSampleCount) / Double(configuration.sampleRate)
    }

    public var fallbackSeconds: Double {
        Double(min(kept.count, configuration.maxFallbackSamples)) / Double(configuration.sampleRate)
    }
}
