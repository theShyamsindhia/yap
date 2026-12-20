import Foundation

// The requests of Paired Mac Compute, and the order in which Macs are asked.
//
// A dictation is offered to each Mac of the route in turn. A Mac that is switched off for
// compute (`403 disabled`), busy (`503 busy`), out of reach or too slow hands on to the
// next; after the last one this iPhone does the work itself. Nothing here is ever shown as
// an error: the worst case is a dictation that was transcribed on the iPhone.

// MARK: - Failures

/// Why one Mac did not process a dictation.
public enum YapComputeFailure: Error, Equatable, Sendable {
    /// `403`: "Let paired iPhones use this Mac" is off there.
    case disabled
    /// `503`: the Mac is in the middle of something else.
    case busy
    /// The request went out and no answer came back in time.
    case timeout
    /// No address answered.
    case unreachable
    /// `401`: the Mac no longer accepts this iPhone's token.
    case unauthorized
    /// `404`: a Mac from before Paired Mac Compute.
    case unsupported
    case badResponse
    case server(Int)

    /// What the diagnostic log shows.
    public var logValue: String {
        switch self {
        case .disabled: return "disabled"
        case .busy: return "busy"
        case .timeout: return "timeout"
        case .unreachable: return "unreachable"
        case .unauthorized: return "unauthorized"
        case .unsupported: return "unsupported"
        case .badResponse: return "bad_response"
        case .server(let status): return "http_\(status)"
        }
    }

    /// A few words for the Compute screen.
    public var summary: String {
        switch self {
        case .disabled: return "Compute is off on this Mac"
        case .busy: return "Busy"
        case .timeout: return "Didn't answer in time"
        case .unreachable: return "Offline"
        case .unauthorized: return "Pair again"
        case .unsupported: return "Update Yap on this Mac"
        case .badResponse, .server: return "Not available"
        }
    }
}

// MARK: - Transport

/// How a Mac was reached.
public enum YapComputeTransport: String, Codable, Equatable, Sendable {
    case wifi
    case tailscale

    /// "Wi-Fi", "Tailscale".
    public var label: String {
        switch self {
        case .wifi: return "Wi-Fi"
        case .tailscale: return "Tailscale"
        }
    }

    /// A Bonjour service and a private address are the local network. A `.ts.net` name, an
    /// address in Tailscale's range, or a name typed for "Away From This Wi-Fi" is Tailscale.
    public static func classify(_ endpoint: YapSyncEndpoint, mac: YapPairedMac? = nil) -> YapComputeTransport {
        guard endpoint.kind == .host else { return .wifi }
        let host = endpoint.name.lowercased()
        if host.hasSuffix(".ts.net") || host.hasPrefix("fd7a:115c:a1e0") { return .tailscale }
        if let octets = ipv4(host) {
            // 100.64.0.0/10, the range Tailscale hands out.
            return (octets[0] == 100 && (64...127).contains(octets[1])) ? .tailscale : .wifi
        }
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".lan") || host.contains(":") {
            return .wifi
        }
        if let mac {
            let away = [mac.autoFilledTailscaleHost, mac.manualHost].compactMap { $0?.lowercased() }
            if away.contains(host) { return .tailscale }
        }
        return .wifi
    }

    private static func ipv4(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        let octets = parts.compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) else { return nil }
        return octets
    }
}

// MARK: - Timing

public enum YapComputeTiming {
    /// How long an address gets to accept a connection before the next Mac is asked.
    public static let connectTimeout: TimeInterval = 1.0
    /// How long a Mac gets to transcribe and polish a short dictation.
    public static let computeBudget: TimeInterval = 8.0
    public static let maximumBudget: TimeInterval = 30.0
    /// How long finding a Mac may take when nothing is known about where it is.
    public static let reachTimeout: TimeInterval = 1.0
    /// A check of what a Mac can do, from the Compute screen.
    public static let probeTimeout: TimeInterval = 3.0
    /// What a check found is trusted for this long.
    public static let knownRouteLifetime: TimeInterval = 90

    /// The compute budget for `audioSeconds` of audio: eight seconds, and a little more for
    /// every second past the first fifteen.
    public static func budget(audioSeconds: Double) -> TimeInterval {
        min(maximumBudget, computeBudget + max(0, audioSeconds - 15) * 0.2)
    }
}

// MARK: - Requests

/// The HTTP side of Paired Mac Compute, over the same transport as Yap Sync.
public struct YapMacComputeAPI: Sendable {
    private let transport: YapSyncTransport

    public init(transport: YapSyncTransport) {
        self.transport = transport
    }

    public static func capabilitiesRequest(token: String) -> YapHTTPRequest {
        YapHTTPRequest(method: "GET", path: "/v1/compute/capabilities", headers: ["Authorization": "Bearer \(token)"])
    }

    public static func transcribeRequest(token: String, body: YapComputeTranscribeRequest) throws -> YapHTTPRequest {
        YapHTTPRequest(
            method: "POST",
            path: "/v1/compute/transcribe",
            headers: ["Authorization": "Bearer \(token)"],
            body: try JSONEncoder().encode(body)
        )
    }

    public static func polishRequest(token: String, body: YapComputePolishRequest) throws -> YapHTTPRequest {
        YapHTTPRequest(
            method: "POST",
            path: "/v1/compute/polish",
            headers: ["Authorization": "Bearer \(token)"],
            body: try JSONEncoder().encode(body)
        )
    }

    /// What a status other than `2xx` means. `nil` for an answer worth reading.
    public static func failure(for response: YapHTTPResponse) -> YapComputeFailure? {
        guard !(200..<300).contains(response.status) else { return nil }
        let code = errorCode(in: response.body)
        switch (response.status, code) {
        case (_, "disabled"): return .disabled
        case (_, "busy"): return .busy
        case (401, _): return .unauthorized
        case (403, _): return .disabled
        case (503, _), (429, _): return .busy
        case (404, _), (405, _), (501, _): return .unsupported
        case (408, _), (504, _): return .timeout
        default: return .server(response.status)
        }
    }

    private static func errorCode(in body: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        return (object["code"] as? String)?.lowercased()
    }

    public static func decode<Answer: Decodable>(
        _ type: Answer.Type,
        from response: YapHTTPResponse
    ) -> Result<Answer, YapComputeFailure> {
        if let failure = failure(for: response) {
            return .failure(failure)
        }
        guard let answer = try? JSONDecoder().decode(type, from: response.body) else {
            return .failure(.badResponse)
        }
        return .success(answer)
    }

    /// `.timeout` only when the request reached the Mac and went unanswered.
    static func failure(for error: Error) -> YapComputeFailure {
        if let failure = error as? YapComputeFailure { return failure }
        guard let error = error as? YapPeerSyncError else { return .unreachable }
        switch error {
        case .timedOut: return .timeout
        case .unauthorized: return .unauthorized
        case .badResponse, .notYap: return .badResponse
        case .server(let status, _): return .server(status)
        case .unreachable, .invalidEndpoint, .notPaired, .pairingNotActive: return .unreachable
        }
    }

    private func send<Answer: Decodable>(
        _ request: YapHTTPRequest,
        to endpoint: YapSyncEndpoint,
        timeout: TimeInterval,
        connectTimeout: TimeInterval,
        as type: Answer.Type
    ) async -> Result<Answer, YapComputeFailure> {
        do {
            let response = try await transport.send(
                request,
                to: endpoint,
                timeout: timeout,
                connectTimeout: min(timeout, connectTimeout)
            )
            return Self.decode(type, from: response)
        } catch {
            return .failure(Self.failure(for: error))
        }
    }

    /// `GET /v1/compute/capabilities`.
    public func capabilities(
        _ endpoint: YapSyncEndpoint,
        token: String,
        timeout: TimeInterval = YapComputeTiming.probeTimeout
    ) async -> Result<YapMacComputeCapabilities, YapComputeFailure> {
        await send(
            Self.capabilitiesRequest(token: token),
            to: endpoint,
            timeout: timeout,
            connectTimeout: timeout,
            as: YapMacComputeCapabilities.self
        )
    }

    /// `POST /v1/compute/transcribe`: audio in, raw and cleaned-up text out.
    public func transcribe(
        _ endpoint: YapSyncEndpoint,
        token: String,
        request: YapComputeTranscribeRequest,
        timeout: TimeInterval = YapComputeTiming.computeBudget,
        connectTimeout: TimeInterval = YapComputeTiming.connectTimeout
    ) async -> Result<YapComputeTranscribeResponse, YapComputeFailure> {
        guard let http = try? Self.transcribeRequest(token: token, body: request) else {
            return .failure(.badResponse)
        }
        return await send(http, to: endpoint, timeout: timeout, connectTimeout: connectTimeout, as: YapComputeTranscribeResponse.self)
    }

    /// `POST /v1/compute/polish`: text in, the Mac's language model's polish out.
    public func polish(
        _ endpoint: YapSyncEndpoint,
        token: String,
        request: YapComputePolishRequest,
        timeout: TimeInterval = YapComputeTiming.computeBudget,
        connectTimeout: TimeInterval = YapComputeTiming.connectTimeout
    ) async -> Result<YapComputePolishResponse, YapComputeFailure> {
        guard let http = try? Self.polishRequest(token: token, body: request) else {
            return .failure(.badResponse)
        }
        return await send(http, to: endpoint, timeout: timeout, connectTimeout: connectTimeout, as: YapComputePolishResponse.self)
    }

    /// Asks every address at once whether the Mac is there (`GET /v1/ping`) and returns the
    /// first that says yes, or `nil` when none does within `timeout`. Racing the small ping
    /// instead of the audio means the audio is sent once, over the route that answered.
    public func firstReachable(
        _ candidates: [YapSyncEndpoint],
        timeout: TimeInterval = YapComputeTiming.reachTimeout
    ) async -> (endpoint: YapSyncEndpoint, ping: YapSyncPing)? {
        guard !candidates.isEmpty else { return nil }
        let transport = self.transport
        typealias Reached = (endpoint: YapSyncEndpoint, ping: YapSyncPing)
        return await withTaskGroup(of: Reached?.self) { group -> Reached? in
            for candidate in candidates {
                group.addTask {
                    guard let response = try? await transport.send(
                        YapHTTPRequest(method: "GET", path: "/v1/ping"),
                        to: candidate,
                        timeout: timeout,
                        connectTimeout: timeout
                    ), (200..<300).contains(response.status),
                          let ping = try? JSONDecoder().decode(YapSyncPing.self, from: response.body),
                          ping.isYap else { return nil }
                    return (candidate, ping)
                }
            }
            for await reached in group {
                if let reached {
                    group.cancelAll()
                    return reached
                }
            }
            return nil
        }
    }
}

// MARK: - Checking a Mac

/// What a check of one Mac found: whether it answers, how fast, over what, and with which models.
public struct YapMacComputeProbeResult: Equatable, Sendable {
    public var macID: UUID
    public var macName: String
    /// The address that answered. `nil` when none did.
    public var endpoint: YapSyncEndpoint?
    public var transport: YapComputeTransport?
    /// Round trip of the capabilities request, in milliseconds.
    public var latencyMs: Int?
    public var capabilities: YapMacComputeCapabilities?
    /// Why the Mac cannot be used for compute right now. `nil` when it can.
    public var failure: YapComputeFailure?
    public var checkedAt: Date

    public init(
        macID: UUID,
        macName: String,
        endpoint: YapSyncEndpoint? = nil,
        transport: YapComputeTransport? = nil,
        latencyMs: Int? = nil,
        capabilities: YapMacComputeCapabilities? = nil,
        failure: YapComputeFailure? = nil,
        checkedAt: Date = Date()
    ) {
        self.macID = macID
        self.macName = macName
        self.endpoint = endpoint
        self.transport = transport
        self.latencyMs = latencyMs
        self.capabilities = capabilities
        self.failure = failure
        self.checkedAt = checkedAt
    }

    /// An address answered, whatever it said about compute.
    public var isReachable: Bool {
        endpoint != nil
    }

    /// Reachable, switched on, and its speech model is loaded.
    public var isReady: Bool {
        isReachable && failure == nil && (capabilities?.isUsable ?? false)
    }

    /// "Wi-Fi · 18 ms", "Tailscale · 44 ms", "Offline".
    public var pill: String {
        guard isReachable, let transport else { return "Offline" }
        guard let latencyMs else { return transport.label }
        return "\(transport.label) · \(latencyMs) ms"
    }

    /// "Ready", "Compute is off on this Mac", "Offline".
    public var status: String {
        if isReady { return "Ready" }
        if let failure { return failure.summary }
        guard let capabilities else { return isReachable ? "Not available" : "Offline" }
        if !capabilities.enabled { return YapComputeFailure.disabled.summary }
        return capabilities.asrReady ? "Not available" : "Loading its speech model"
    }

    /// "Mac Studio · Ready · 28 ms · Gemma 4 E2B (MLX)".
    public var readout: String {
        var parts = [macName, status]
        if isReachable, let latencyMs {
            parts.append("\(latencyMs) ms")
        }
        if isReady, let model = capabilities?.llmModel ?? capabilities?.asrModel, !model.isEmpty {
            parts.append(model)
        }
        return parts.joined(separator: " · ")
    }
}

public extension YapMacComputeAPI {
    /// Finds the fastest address of `mac`, then asks what it can do and times the answer.
    func probe(
        _ mac: YapPairedMac,
        reachTimeout: TimeInterval = YapComputeTiming.probeTimeout,
        now: @Sendable () -> Date = { Date() }
    ) async -> YapMacComputeProbeResult {
        var result = YapMacComputeProbeResult(macID: mac.id, macName: mac.macName, checkedAt: now())
        guard !mac.token.isEmpty else {
            result.failure = .unauthorized
            return result
        }
        guard let reached = await firstReachable(mac.endpointCandidates(), timeout: reachTimeout) else {
            result.failure = .unreachable
            return result
        }
        result.endpoint = reached.endpoint
        result.transport = YapComputeTransport.classify(reached.endpoint, mac: mac)
        if !reached.ping.macName.isEmpty {
            result.macName = reached.ping.macName
        }

        let startedAt = now()
        let answer = await capabilities(reached.endpoint, token: mac.token, timeout: reachTimeout)
        result.latencyMs = max(1, Int((now().timeIntervalSince(startedAt) * 1000).rounded()))
        result.checkedAt = now()
        switch answer {
        case .success(let capabilities):
            result.capabilities = capabilities
            if !capabilities.enabled {
                result.failure = .disabled
            }
        case .failure(let failure):
            result.failure = failure
        }
        return result
    }
}

// MARK: - Offloading a Dictation

/// A dictation a paired Mac transcribed and cleaned up.
public struct YapRemoteComputeResult: Equatable, Sendable {
    public var rawText: String
    public var formattedText: String
    public var macID: UUID
    public var macName: String
    public var asrModel: String?
    public var llmModel: String?
    public var polishApplied: Bool
    public var audioSeconds: Double
    public var timings: YapComputeTimings?
    public var transport: YapComputeTransport
    /// The whole round trip as this iPhone saw it, in milliseconds.
    public var roundTripMs: Int
    /// "Mac Studio · Gemma 4 E2B": kept with the dictation.
    public var processedBy: String

    public init(
        rawText: String,
        formattedText: String,
        macID: UUID,
        macName: String,
        asrModel: String? = nil,
        llmModel: String? = nil,
        polishApplied: Bool = false,
        audioSeconds: Double = 0,
        timings: YapComputeTimings? = nil,
        transport: YapComputeTransport = .wifi,
        roundTripMs: Int = 0,
        processedBy: String
    ) {
        self.rawText = rawText
        self.formattedText = formattedText
        self.macID = macID
        self.macName = macName
        self.asrModel = asrModel
        self.llmModel = llmModel
        self.polishApplied = polishApplied
        self.audioSeconds = audioSeconds
        self.timings = timings
        self.transport = transport
        self.roundTripMs = roundTripMs
        self.processedBy = processedBy
    }
}

/// What became of offering a dictation to the paired Macs.
public enum YapComputeOffloadOutcome: Equatable, Sendable {
    case processed(YapRemoteComputeResult)
    /// No Mac took it (or none was asked): this iPhone runs its own pipeline.
    case runOnDevice
    /// The one Mac that was chosen did not take it, and "Fall back to this iPhone" is off.
    case unavailable(macName: String)

    public var result: YapRemoteComputeResult? {
        if case .processed(let result) = self { return result }
        return nil
    }
}

/// One Mac that was asked and did not process the dictation.
public struct YapComputeAttempt: Equatable, Sendable {
    public var macID: UUID
    public var failure: YapComputeFailure
    public var transport: YapComputeTransport?
    public var ms: Int

    public init(macID: UUID, failure: YapComputeFailure, transport: YapComputeTransport? = nil, ms: Int = 0) {
        self.macID = macID
        self.failure = failure
        self.transport = transport
        self.ms = ms
    }
}

/// The outcome and what led to it, for the diagnostic log. Nothing here is, or contains,
/// anything that was said.
public struct YapComputeOffloadReport: Equatable, Sendable {
    public var outcome: YapComputeOffloadOutcome
    /// Macs that were asked and did not take it, in order.
    public var attempts: [YapComputeAttempt]
    /// How many Macs the route named.
    public var targetCount: Int
    public var ms: Int
    public var audioSeconds: Double
    /// A Mac that no longer accepts this iPhone's token.
    public var unauthorizedMacIDs: [UUID]
    /// The address each Mac that answered was reached at.
    public var reachedEndpoints: [UUID: YapSyncEndpoint]

    public init(
        outcome: YapComputeOffloadOutcome,
        attempts: [YapComputeAttempt] = [],
        targetCount: Int = 0,
        ms: Int = 0,
        audioSeconds: Double = 0,
        unauthorizedMacIDs: [UUID] = [],
        reachedEndpoints: [UUID: YapSyncEndpoint] = [:]
    ) {
        self.outcome = outcome
        self.attempts = attempts
        self.targetCount = targetCount
        self.ms = ms
        self.audioSeconds = audioSeconds
        self.unauthorizedMacIDs = unauthorizedMacIDs
        self.reachedEndpoints = reachedEndpoints
    }

    /// `ok`, or why the iPhone did the work: `disabled`, `busy`, `timeout`, and
    /// `fallback_local` for a Mac that was simply not there.
    public var logResult: String {
        if case .processed = outcome { return "ok" }
        switch attempts.last?.failure {
        case .disabled?: return "disabled"
        case .busy?: return "busy"
        case .timeout?: return "timeout"
        default: return "fallback_local"
        }
    }

    /// `wifi` or `tailscale`: how the Mac that answered, or the last one tried, was reached.
    public var logTransport: String? {
        if case .processed(let result) = outcome { return result.transport.rawValue }
        return attempts.last(where: { $0.transport != nil })?.transport?.rawValue
    }

    /// `compute.offload target=2 transport=wifi result=ok ms=412 audio_s=18.4`.
    public var logFields: KeyValuePairs<String, Any?> {
        [
            "target": targetCount,
            "transport": logTransport,
            "result": logResult,
            "ms": ms,
            "audio_s": (audioSeconds * 10).rounded() / 10,
            "tried": attempts.count + (outcome.result == nil ? 0 : 1),
            "fallback": outcome == .runOnDevice
        ]
    }
}

/// Offers one dictation to the Macs of a route, in order.
public struct YapComputeOffloader: Sendable {
    private let api: YapMacComputeAPI
    private let connectTimeout: TimeInterval
    private let reachTimeout: TimeInterval

    public init(
        api: YapMacComputeAPI,
        connectTimeout: TimeInterval = YapComputeTiming.connectTimeout,
        reachTimeout: TimeInterval = YapComputeTiming.reachTimeout
    ) {
        self.api = api
        self.connectTimeout = connectTimeout
        self.reachTimeout = reachTimeout
    }

    /// - Parameters:
    ///   - knownEndpoints: where a Mac answered a moment ago (the check made while the user
    ///     was still talking), so finding it again costs nothing.
    ///   - unreachable: Macs that same check found out of reach. They are not waited for.
    ///   - encode: packs the audio in a format. `nil` when that format cannot be made, in
    ///     which case raw PCM is sent instead.
    public func run(
        route: YapComputeRoute,
        audioSeconds: Double,
        settings: YapSettings,
        style: YapDictationStyle = .standard,
        requestID: UUID = UUID(),
        knownEndpoints: [UUID: YapSyncEndpoint] = [:],
        unreachable: Set<UUID> = [],
        budget: TimeInterval? = nil,
        encode: @Sendable (YapOffloadWireFormat) async -> Data?
    ) async -> YapComputeOffloadReport {
        let startedAt = Date()
        var report = YapComputeOffloadReport(
            outcome: .runOnDevice,
            targetCount: route.macs.count,
            audioSeconds: audioSeconds
        )
        func elapsed(since date: Date = startedAt) -> Int {
            Int((Date().timeIntervalSince(date) * 1000).rounded())
        }
        guard route.usesMac else { return report }

        var encoded: [YapOffloadWireFormat: Data] = [:]
        let computeBudget = budget ?? YapComputeTiming.budget(audioSeconds: audioSeconds)

        for mac in route.macs {
            let attemptStartedAt = Date()
            guard !mac.token.isEmpty else {
                report.attempts.append(YapComputeAttempt(macID: mac.id, failure: .unauthorized))
                continue
            }
            // Where is it? The answer from a moment ago if there is one; otherwise every
            // address is asked at once.
            let endpoint: YapSyncEndpoint
            if let known = knownEndpoints[mac.id] {
                endpoint = known
            } else if unreachable.contains(mac.id) {
                report.attempts.append(YapComputeAttempt(macID: mac.id, failure: .unreachable))
                continue
            } else if let reached = await api.firstReachable(mac.endpointCandidates(), timeout: reachTimeout) {
                endpoint = reached.endpoint
            } else {
                report.attempts.append(YapComputeAttempt(macID: mac.id, failure: .unreachable, ms: elapsed(since: attemptStartedAt)))
                continue
            }
            let transport = YapComputeTransport.classify(endpoint, mac: mac)

            // The audio, in a format this Mac reads. Packed once and kept for the next Mac.
            var format = route.audioFormat.wireFormat(audioSeconds: audioSeconds, capabilities: mac.capabilities)
            if encoded[format] == nil {
                encoded[format] = await encode(format)
            }
            if encoded[format] == nil, format != .pcm16k {
                format = .pcm16k
                if encoded[format] == nil {
                    encoded[format] = await encode(format)
                }
            }
            guard let audio = encoded[format], !audio.isEmpty else {
                report.attempts.append(YapComputeAttempt(macID: mac.id, failure: .badResponse, transport: transport))
                continue
            }

            let request = YapComputeTranscribeRequest(
                requestId: requestID,
                format: format,
                audio: audio,
                settings: settings,
                style: style
            )
            let answer = await api.transcribe(
                endpoint,
                token: mac.token,
                request: request,
                timeout: computeBudget,
                connectTimeout: connectTimeout
            )
            switch answer {
            case .success(let response):
                report.reachedEndpoints[mac.id] = endpoint
                let name = response.macName.flatMap { $0.isEmpty ? nil : $0 } ?? mac.macName
                let result = YapRemoteComputeResult(
                    rawText: response.rawText,
                    formattedText: response.formattedText,
                    macID: mac.id,
                    macName: name,
                    asrModel: response.asrModel ?? mac.capabilities?.asrModel,
                    llmModel: response.llmModel ?? mac.capabilities?.llmModel,
                    polishApplied: response.polishApplied,
                    audioSeconds: response.audioSeconds ?? audioSeconds,
                    timings: response.timingsMs,
                    transport: transport,
                    roundTripMs: elapsed(since: attemptStartedAt),
                    processedBy: YapProcessedBy.mac(
                        name: name,
                        asrModel: response.asrModel ?? mac.capabilities?.asrModel,
                        llmModel: response.llmModel ?? mac.capabilities?.llmModel,
                        polishApplied: response.polishApplied
                    )
                )
                report.outcome = .processed(result)
                report.ms = elapsed()
                return report
            case .failure(let failure):
                if failure == .unauthorized {
                    report.unauthorizedMacIDs.append(mac.id)
                }
                if failure != .unreachable {
                    // It answered, even if only to say no: the address is good.
                    report.reachedEndpoints[mac.id] = endpoint
                }
                report.attempts.append(YapComputeAttempt(
                    macID: mac.id,
                    failure: failure,
                    transport: transport,
                    ms: elapsed(since: attemptStartedAt)
                ))
            }
        }

        report.ms = elapsed()
        if !route.fallsBackToDevice, let chosen = route.macs.first {
            report.outcome = .unavailable(macName: chosen.macName)
        }
        return report
    }
}
