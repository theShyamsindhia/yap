import Foundation

// This iPhone as a thin client, put together: the plan made before the microphone starts,
// and one stream to a paired Mac from its first piece of audio to its text, or to the
// moment the Mac lets go and this iPhone takes over.
//
// `YapThinClientOffloadPolicy` and `YapAudioStreamChunker` (YapRemoteMacModels.swift,
// YapRemoteMacAPI.swift) decide and cut. What is here joins them to the two switches in
// Settings → Compute & Streaming and runs a stream against whatever carries it, so all of
// it is unit tested with a transport that answers `503 busy` or nothing at all.

// MARK: - The Plan

/// What a dictation, or Ambient Listening, does about a paired Mac before any audio exists.
public struct YapThinClientPlan: Equatable, Sendable {
    public var decision: YapThinClientOffloadDecision
    /// Pieces of audio go to this Mac while the user talks. `nil`: no stream. Either
    /// "Thin-Client Streaming" is off, or no Mac that takes streams is ready.
    public var streamingMacID: UUID?
    /// Leave this iPhone's Core ML speech model unloaded for now. Only ever with
    /// `streamingMacID`: a Mac is in reach, ready and takes streams, and "Skip Eager iPhone
    /// Model Load" is on. The model is still loaded the moment that Mac lets go.
    public var skipsEagerLocalModelLoad: Bool

    public init(
        decision: YapThinClientOffloadDecision,
        streamingMacID: UUID? = nil,
        skipsEagerLocalModelLoad: Bool = false
    ) {
        self.decision = decision
        self.streamingMacID = streamingMacID
        self.skipsEagerLocalModelLoad = skipsEagerLocalModelLoad && streamingMacID != nil
    }

    public var streams: Bool {
        streamingMacID != nil
    }

    /// Nothing is streamed and nothing is skipped: this iPhone goes on as it always has.
    public static func onDevice(_ reason: YapThinClientOffloadDecision.Reason) -> YapThinClientPlan {
        YapThinClientPlan(decision: .onDevice(reason))
    }

    /// - Parameters:
    ///   - preference: Settings → Compute & Streaming. `thinClientStreamingEnabled` is what
    ///     allows a stream at all; `skipEagerLocalModelLoad` what allows the model to wait.
    ///   - pairedMacs: with their tokens filled in.
    ///   - readiness: what the last check of each Mac found (`readiness(probes:macs:)`).
    public static func make(
        preference: YapComputePreference,
        pairedMacs: [YapPairedMac],
        readiness: [UUID: YapThinClientMacReadiness],
        now: Date = Date(),
        lifetime: TimeInterval = YapComputeTiming.knownRouteLifetime
    ) -> YapThinClientPlan {
        let decision = YapThinClientOffloadPolicy.decide(
            preference: preference,
            pairedMacs: pairedMacs,
            readiness: readiness,
            now: now,
            lifetime: lifetime
        )
        guard preference.allowsThinClientStreaming, case .streamToMac(let macID) = decision.execution else {
            return YapThinClientPlan(decision: decision)
        }
        return YapThinClientPlan(
            decision: decision,
            streamingMacID: macID,
            skipsEagerLocalModelLoad: preference.skipsEagerLocalModelLoad
        )
    }

    /// What the Compute screen's checks say about each Mac, as the policy reads it. A Mac
    /// takes streams when its latest answer says so; one that did not answer this time is
    /// not counted on, whatever it said before.
    public static func readiness(
        probes: [UUID: YapMacComputeProbeResult],
        macs: [YapPairedMac]
    ) -> [UUID: YapThinClientMacReadiness] {
        var all: [UUID: YapThinClientMacReadiness] = [:]
        for mac in macs {
            guard let probe = probes[mac.id] else { continue }
            all[mac.id] = YapThinClientMacReadiness(
                probe: probe,
                supportsStreaming: probe.capabilities?.supportsStreaming ?? false
            )
        }
        return all
    }
}

/// After a Mac let go of a stream it is left alone for a little while: Ambient Listening
/// hands over an utterance every few seconds, and a Mac that is busy dictating would be
/// asked, and refuse, for each of them.
public struct YapThinClientBackoff: Equatable, Sendable {
    /// How long a Mac is not offered a stream after it failed one.
    public static let pause: TimeInterval = 20
    /// A Mac that says it is busy is dictating itself: that is over sooner.
    public static let busyPause: TimeInterval = 8

    private var until: [UUID: Date] = [:]

    public init() {}

    public mutating func noteFailure(_ failure: YapComputeFailure, macID: UUID, now: Date = Date()) {
        until[macID] = now.addingTimeInterval(failure == .busy ? Self.busyPause : Self.pause)
    }

    public mutating func noteSuccess(macID: UUID) {
        until[macID] = nil
    }

    public func allows(macID: UUID, now: Date = Date()) -> Bool {
        guard let end = until[macID] else { return true }
        return now >= end
    }
}

// MARK: - One Stream

/// One dictation, or one utterance of Ambient Listening, on its way to a paired Mac.
///
/// Audio is fed in as it is captured. Pieces go to the Mac one at a time, in order, and the
/// words it has so far come back with each. `finish()` sends what is left and asks for the
/// text.
///
/// The first thing that goes wrong ends it, whatever it is: `503 busy` because the Mac's
/// owner started dictating there, a timeout, the network going away, an answer that cannot
/// be read. The Mac is told to drop what it holds, no further piece is sent, and
/// `fallbackSamples` is everything that was fed in, from the first sample: this iPhone's
/// own recognizer reads the whole thing and nothing has to be said again.
public actor YapThinClientStream {
    /// How the three requests are carried. `YapRemoteMacAPI` in the app, a fake in tests.
    public struct Transport: Sendable {
        public var sendChunk: @Sendable (YapComputeStreamChunkRequest) async throws -> YapComputeStreamChunkResponse
        public var finish: @Sendable (YapComputeStreamFinishRequest) async throws -> YapComputeStreamFinishResponse
        public var cancel: @Sendable (_ sessionId: String) async -> Void

        public init(
            sendChunk: @escaping @Sendable (YapComputeStreamChunkRequest) async throws -> YapComputeStreamChunkResponse,
            finish: @escaping @Sendable (YapComputeStreamFinishRequest) async throws -> YapComputeStreamFinishResponse,
            cancel: @escaping @Sendable (_ sessionId: String) async -> Void
        ) {
            self.sendChunk = sendChunk
            self.finish = finish
            self.cancel = cancel
        }
    }

    public enum State: Equatable, Sendable {
        case streaming
        /// The Mac has the last piece and is writing its answer.
        case finishing
        case finished
        /// The Mac let go. This iPhone reads `fallbackSamples`.
        case failed(YapComputeFailure)
        /// The user threw the dictation away.
        case cancelled

        public var isOver: Bool {
            switch self {
            case .streaming, .finishing: return false
            case .finished, .failed, .cancelled: return true
            }
        }
    }

    public enum Outcome: Equatable, Sendable {
        case text(YapComputeStreamFinishResponse)
        /// Read it here: the audio, all of it, and why the Mac did not.
        case fallBack(samples: [Float], failure: YapComputeFailure)
        case cancelled
    }

    public nonisolated let sessionId: String
    public nonisolated let mode: YapComputeStreamMode
    public nonisolated let macID: UUID

    private let transport: Transport
    private var chunker: YapAudioStreamChunker
    private var waiting: [YapComputeStreamChunkRequest] = []
    private var sender: Task<Void, Never>?
    public private(set) var state: State = .streaming
    /// The words the Mac has so far.
    public private(set) var liveText = ""
    /// Pieces the Mac took.
    public private(set) var acceptedChunkCount = 0

    public init(
        macID: UUID,
        mode: YapComputeStreamMode = .dictation,
        sessionId: String = UUID().uuidString,
        configuration: YapAudioStreamChunker.Configuration? = nil,
        transport: Transport
    ) {
        self.macID = macID
        self.mode = mode
        self.sessionId = sessionId
        self.transport = transport
        self.chunker = YapAudioStreamChunker(sessionId: sessionId, mode: mode, configuration: configuration)
    }

    // MARK: What This iPhone Keeps

    /// Everything that was fed in, for this iPhone's own recognizer.
    public var fallbackSamples: [Float] {
        chunker.fallbackSamples
    }

    /// `fallbackSamples` starts at the first sample that was captured.
    public var isFallbackComplete: Bool {
        chunker.isFallbackComplete
    }

    public var capturedSeconds: Double {
        chunker.capturedSeconds
    }

    /// Any audio reached the Mac: it is not started over on another one.
    public var hasStreamed: Bool {
        acceptedChunkCount > 0
    }

    public var failure: YapComputeFailure? {
        if case .failed(let failure) = state { return failure }
        return nil
    }

    // MARK: Feeding Audio In

    /// Takes the next audio off the microphone. It is always kept for this iPhone; while
    /// the stream is alive the pieces it completes are queued for the Mac as well.
    ///
    /// Returns at once: sending happens behind it, one piece at a time.
    public func append(_ samples: [Float], isSpeech: Bool = true) {
        let chunks = chunker.append(samples, isSpeech: isSpeech)
        guard state == .streaming, !chunks.isEmpty else { return }
        waiting.append(contentsOf: chunks)
        startSending()
    }

    /// Waits until every piece queued so far has been answered, or the stream has failed.
    public func drain() async {
        while let sender {
            await sender.value
        }
    }

    private func startSending() {
        guard sender == nil else { return }
        sender = Task { [weak self] in
            await self?.sendWaiting()
        }
    }

    private func sendWaiting() async {
        while state == .streaming || state == .finishing, !waiting.isEmpty {
            let chunk = waiting.removeFirst()
            do {
                let answer = try await transport.sendChunk(chunk)
                // Cancelled or failed while this piece was on its way: its answer is not wanted.
                guard state == .streaming || state == .finishing else { break }
                acceptedChunkCount += 1
                let words = answer.liveText
                if !words.isEmpty {
                    liveText = words
                }
            } catch {
                await fail(YapMacComputeAPI.failure(for: error))
                break
            }
        }
        sender = nil
    }

    /// The Mac let go. It is told to drop what it has, and nothing more is sent.
    private func fail(_ failure: YapComputeFailure) async {
        guard !state.isOver else { return }
        state = .failed(failure)
        waiting.removeAll()
        await transport.cancel(sessionId)
    }

    // MARK: Ending It

    /// The user stopped. The audio that did not fill a piece is sent, the pieces still
    /// waiting are waited for, and the Mac is asked for its text.
    ///
    /// Whatever goes wrong on the way, the answer is `.fallBack` with all of the audio.
    public func finish(applyPolish: Bool = true, language: String? = nil) async -> Outcome {
        switch state {
        case .cancelled:
            return .cancelled
        case .failed(let failure):
            return .fallBack(samples: chunker.fallbackSamples, failure: failure)
        case .finished, .finishing:
            return .fallBack(samples: chunker.fallbackSamples, failure: .badResponse)
        case .streaming:
            break
        }
        state = .finishing
        if let last = chunker.finish() {
            waiting.append(last)
            startSending()
        }
        await drain()
        if case .failed(let failure) = state {
            return .fallBack(samples: chunker.fallbackSamples, failure: failure)
        }
        guard state == .finishing else { return .cancelled }
        // A Mac that heard nothing has nothing to write.
        guard acceptedChunkCount > 0 else {
            await fail(.badResponse)
            return .fallBack(samples: chunker.fallbackSamples, failure: .badResponse)
        }
        do {
            let answer = try await transport.finish(
                YapComputeStreamFinishRequest(sessionId: sessionId, mode: mode, applyPolish: applyPolish, language: language)
            )
            guard state == .finishing else { return .cancelled }
            state = .finished
            return .text(answer)
        } catch {
            let failure = YapMacComputeAPI.failure(for: error)
            await fail(failure)
            return .fallBack(samples: chunker.fallbackSamples, failure: failure)
        }
    }

    /// The dictation was thrown away, or the session it belonged to ended: the Mac drops
    /// what it holds. Nothing is read anywhere.
    public func cancel() async {
        guard !state.isOver else { return }
        state = .cancelled
        waiting.removeAll()
        await transport.cancel(sessionId)
    }

    /// Gives up on the Mac from this side, for a reason of this iPhone's own (it took too
    /// long). The same as the Mac failing: it is cancelled there, and the audio is here.
    public func abandon(_ failure: YapComputeFailure = .timeout) async -> [Float] {
        await fail(failure)
        return chunker.fallbackSamples
    }
}

public extension YapThinClientStream.Transport {
    /// The stream's three requests against `mac`, over `api`.
    static func remoteMac(
        _ mac: YapPairedMac,
        api: YapRemoteMacAPI,
        finishTimeout: TimeInterval = YapComputeTiming.computeBudget
    ) -> YapThinClientStream.Transport {
        YapThinClientStream.Transport(
            sendChunk: { try await api.sendStreamChunk($0, to: mac) },
            finish: { try await api.finishStream($0, on: mac, timeout: finishTimeout) },
            cancel: { await api.cancelStream(sessionId: $0, on: mac) }
        )
    }
}
