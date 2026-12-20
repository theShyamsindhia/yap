import AVFoundation
import Foundation
import Network
import XCTest

@testable import yap_helper

/// iPhone Remote (`/v1/remote/…`) and streamed compute offload (`/v1/compute/stream/…`).
final class PhoneSyncRemoteAndStreamTests: XCTestCase {
    private var tmp: URL!
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private static let macId = "5F1C0A7E-3B2D-5C4E-9A6F-0D1E2B3C4A5F"
    private let connection = PhoneSyncConnectionInfo(localHost: "192.168.1.20", port: 48391)
    private let evil = "https://evil.example"

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("yap-remote-stream-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    // MARK: - Fixtures

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date
        init(_ now: Date) { value = now }

        var now: Date {
            lock.lock()
            defer { lock.unlock() }
            return value
        }

        func advance(_ seconds: TimeInterval) {
            lock.lock()
            value = value.addingTimeInterval(seconds)
            lock.unlock()
        }
    }

    /// Stands in for the app's config. Main thread only.
    private final class FakeApp: @unchecked Sendable {
        var config = Config()
    }

    /// Stands in for this Mac's speech model and local LLM. The engine calls it from several
    /// threads, so everything it holds is behind a lock.
    private final class FakeCompute: @unchecked Sendable {
        struct State {
            var ready = true
            /// A dictation is in progress on this Mac.
            var dictating = false
            var jobs: [PhoneSyncTranscribeJob] = []
            /// What the recognizer hears next, one job at a time. Empty: `heard`.
            var script: [String] = []
            var heard = "um ship it on thursday"
            var formatted = "Ship it on Thursday."
            var polishApplied = true
            var error: Error?
            /// How long a job takes. One cut short while it waits counts as a cancellation.
            var delay: TimeInterval = 0
            var cancellations = 0
            /// A step that cannot be cut short, as the recognizer is halfway through a take.
            var stubborn: TimeInterval = 0
        }

        private let lock = NSLock()
        private var state = State()

        func with<T>(_ body: (inout State) -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body(&state)
        }

        func host(temporaryDirectory: URL, busyWait: TimeInterval) -> PhoneSyncComputeHost {
            PhoneSyncComputeHost(
                isReady: { self.with { $0.ready } },
                status: {
                    PhoneSyncComputeStatus(
                        macModel: "Apple M4 Max", asrModel: "Parakeet v3", asrReady: true, formatterReady: true,
                        repairReady: true, llmModel: "Gemma 4 E2B (MLX)", llmRunning: true, llmInstalled: true,
                        llmEnabled: true)
                },
                isInteractiveDictationActive: { self.with { $0.dictating } },
                transcribe: { job in
                    let (delay, stubborn, error) = self.with { state in
                        state.jobs.append(job)
                        return (state.delay, state.stubborn, state.error)
                    }
                    if delay > 0 {
                        do {
                            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                        } catch {
                            self.with { $0.cancellations += 1 }
                            throw error
                        }
                    }
                    if let error { throw error }
                    if stubborn > 0 {
                        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                            DispatchQueue.global().asyncAfter(deadline: .now() + stubborn) { continuation.resume() }
                        }
                    }
                    try await job.checkpoint()
                    return self.with { state in
                        let raw = state.script.isEmpty ? state.heard : state.script.removeFirst()
                        // The recognizer alone hands its own words back as they are.
                        if job.options.recognizeOnly {
                            return PhoneSyncTranscribeOutput(
                                rawText: raw, formattedText: raw, asrModel: "Parakeet v3", asrMs: 40)
                        }
                        return PhoneSyncTranscribeOutput(
                            rawText: raw, formattedText: state.formatted, asrModel: "Parakeet v3",
                            llmModel: "Gemma 4 E2B (MLX)", polishApplied: state.polishApplied, asrMs: 40, neuralMs: 9,
                            polishMs: 120)
                    }
                },
                busyWait: busyWait,
                temporaryDirectory: temporaryDirectory)
        }
    }

    /// Stands in for the meeting and Ambient controllers, following the rules the app follows:
    /// a meeting pauses Ambient and gives it back, a second start changes nothing, and nothing
    /// can be paused or marked while nothing is recording.
    private final class FakeSession: @unchecked Sendable {
        struct State {
            var session = PhoneSyncRemoteSession(vaultLocked: false)
            /// Always-On Ambient was on when the meeting started, so it is again afterwards.
            var ambientBehindMeeting = false
            var performed: [PhoneSyncRemoteAction] = []
            var recapsAsked: [String] = []
            var sessionReads = 0
            var live = PhoneSyncRemoteRecap(
                recentLine: "Let's ship the beta on Thursday.",
                bullets: ["Maya: Let's ship the beta on Thursday.", "Raj: I'll send the launch checklist."])
            var full = PhoneSyncRemoteRecap(
                recentLine: "Let's ship the beta on Thursday.",
                bullets: ["The beta ships Thursday.", "Raj owns the launch checklist.", "Pricing is still open."])
            /// How long the whole catch-up takes.
            var fullDelay: TimeInterval = 0
            var fullCancelled = 0
            var startFailure: String?
        }

        private let lock = NSLock()
        private var state = State()

        func with<T>(_ body: (inout State) -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body(&state)
        }

        func host(clock: Clock) -> PhoneSyncRemoteHost {
            PhoneSyncRemoteHost(
                session: {
                    self.with { state in
                        state.sessionReads += 1
                        return state.session
                    }
                },
                perform: { action in
                    self.with { state in
                        state.performed.append(action)
                        func done(_ message: String) -> PhoneSyncRemoteOutcome { .init(ok: true, message: message) }
                        func declined(_ message: String) -> PhoneSyncRemoteOutcome { .init(ok: false, message: message) }
                        let nothing = "Nothing is being recorded on this Mac."
                        switch action {
                        case .startMeeting:
                            if state.session.mode == .meeting { return done("Already recording a meeting.") }
                            if let failure = state.startFailure { return declined(failure) }
                            state.ambientBehindMeeting = state.session.mode == .ambient
                            state.session.mode = .meeting
                            state.session.isPaused = false
                            state.session.startedAt = clock.now
                            state.session.markCount = 0
                            return done("Meeting started.")
                        case .stopSession:
                            switch state.session.mode {
                            case .meeting:
                                state.session.mode = state.ambientBehindMeeting ? .ambient : .idle
                                state.ambientBehindMeeting = false
                                state.session.isPaused = false
                                state.session.startedAt = nil
                                state.session.markCount = 0
                                return done("Meeting stopped.")
                            case .ambient:
                                state.session = PhoneSyncRemoteSession(vaultLocked: state.session.vaultLocked)
                                return done("Ambient stopped.")
                            case .idle:
                                return done(nothing)
                            }
                        case .togglePause:
                            guard state.session.mode != .idle else { return declined(nothing) }
                            state.session.isPaused.toggle()
                            return done(state.session.isPaused ? "Paused." : "Resumed.")
                        case .markMoment:
                            guard state.session.mode != .idle else { return declined(nothing) }
                            state.session.markCount += 1
                            return done("Moment marked.")
                        case .catchUp:
                            return declined("Not an action.")
                        }
                    }
                },
                recap: { window, depth in
                    let (delay, live, full) = self.with { state in
                        state.recapsAsked.append("\(depth == .full ? "full" : "live")-\(window.rawValue)")
                        return (state.fullDelay, state.live, state.full)
                    }
                    guard depth == .full else { return live }
                    if delay > 0 {
                        do {
                            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                        } catch {
                            self.with { $0.fullCancelled += 1 }
                            return .locked
                        }
                    }
                    var answer = full
                    answer.bullets = answer.bullets.map { "\(window.rawValue)m · \($0)" }
                    return answer
                })
        }
    }

    private struct Rig {
        let engine: PhoneSyncEngine
        let app: FakeApp
        let clock: Clock
        let compute: FakeCompute
        let session: FakeSession
        let computeTmp: URL
    }

    private func makeRig(name: String = "rig", computeBusyWait: TimeInterval = 0.08, remote: Bool = true) -> Rig {
        let app = FakeApp()
        let clock = Clock(t0)
        let dir = tmp.appendingPathComponent(name, isDirectory: true)
        let compute = FakeCompute()
        let session = FakeSession()
        let computeTmp = dir.appendingPathComponent("compute-tmp", isDirectory: true)
        try? FileManager.default.createDirectory(at: computeTmp, withIntermediateDirectories: true)
        var host = PhoneSyncEngine.Host(
            readConfig: { app.config },
            applyConfig: { app.config = $0 },
            historyURL: dir.appendingPathComponent("history.jsonl"),
            macName: { "Raj’s MacBook Pro" },
            macId: { PhoneSyncRemoteAndStreamTests.macId },
            fallbackHost: { "192.168.1.20" },
            now: { clock.now },
            compute: compute.host(temporaryDirectory: computeTmp, busyWait: computeBusyWait))
        if remote { host.remote = session.host(clock: clock) }
        let engine = PhoneSyncEngine(
            host: host, devices: PhoneSyncDeviceStore(url: dir.appendingPathComponent("phone-sync-devices.json")),
            stateURL: dir.appendingPathComponent("phone-sync-state.json"),
            diagnosticLog: PhoneSyncDiagnosticLog(url: dir.appendingPathComponent("Logs/yap/iphone.log")))
        return Rig(engine: engine, app: app, clock: clock, compute: compute, session: session, computeTmp: computeTmp)
    }

    private func request(
        _ method: String, _ path: String, token: String? = nil, json: Any? = nil, query: String? = nil
    ) throws -> PhoneSyncHTTPRequest {
        var headers: [String: String] = [:]
        if let token { headers["authorization"] = "Bearer \(token)" }
        let body = try json.map { try JSONSerialization.data(withJSONObject: $0) } ?? Data()
        return PhoneSyncHTTPRequest(method: method, path: path, headers: headers, body: body, query: query)
    }

    private func object(_ response: PhoneSyncHTTPResponse) throws -> [String: Any] {
        try XCTUnwrap(
            try JSONSerialization.jsonObject(with: response.body) as? [String: Any],
            String(decoding: response.body, as: UTF8.self))
    }

    private func text(_ response: PhoneSyncHTTPResponse) -> String {
        String(decoding: response.body, as: UTF8.self)
    }

    private func pair(_ rig: Rig, deviceId: String = "IPHONE-1", name: String = "Raj’s iPhone") async throws -> String {
        let code = rig.engine.pairing.begin()
        let response = await rig.engine.respond(
            to: try request("POST", "/v1/pair", json: ["pin": code.pin, "deviceName": name, "deviceId": deviceId]),
            connection: connection)
        XCTAssertEqual(response.status, 200)
        return try XCTUnwrap(try object(response)["token"] as? String)
    }

    /// `XCTAssertEqual` for a value that has to be waited for.
    private func equal<T: Equatable>(
        _ value: @autoclosure () async throws -> T, _ expected: T, _ message: @autoclosure () -> String = "",
        file: StaticString = #filePath, line: UInt = #line
    ) async rethrows {
        let got = try await value()
        XCTAssertEqual(got, expected, message(), file: file, line: line)
    }

    private func waitFor(
        _ what: String, seconds: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line,
        _ condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("never happened: \(what)", file: file, line: line)
                return
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    // MARK: Remote helpers

    private let statusKeys: Set<String> = [
        "macId", "macName", "mode", "isPaused", "startedAt", "markCount", "vaultLocked", "recentLine",
        "catchUpWindowMinutes", "catchUpBullets", "updatedAt",
    ]
    /// Words that are only ever in what somebody said.
    private let spoken = ["beta", "Thursday", "checklist", "Pricing", "Maya", "launch"]

    private func status(_ rig: Rig, token: String?, query: String? = nil) async throws -> PhoneSyncHTTPResponse {
        await rig.engine.respond(
            to: try request("GET", PhoneSyncRemoteRoute.status, token: token, query: query), connection: connection)
    }

    private func act(
        _ rig: Rig, token: String?, _ action: String, window: Int? = nil
    ) async throws -> PhoneSyncHTTPResponse {
        var body: [String: Any] = ["action": action]
        if let window { body["windowMinutes"] = window }
        return await rig.engine.respond(
            to: try request("POST", PhoneSyncRemoteRoute.action, token: token, json: body), connection: connection)
    }

    private func assertNothingSpoken(_ response: PhoneSyncHTTPResponse, _ what: String, line: UInt = #line) {
        let body = text(response)
        for word in spoken {
            XCTAssertFalse(body.contains(word), "\(what): “\(word)” left this Mac", line: line)
        }
    }

    // MARK: Stream helpers

    /// `seconds` of a 440 Hz tone as raw little-endian Int16 samples.
    private func pcm(seconds: Double, sampleRate: Int = 16_000) -> Data {
        let count = Int((seconds * Double(sampleRate)).rounded())
        var data = Data(capacity: count * 2)
        for index in 0..<count {
            let sample = Int16((sin(2 * .pi * 440 * Double(index) / Double(sampleRate)) * 0.4 * 32767).rounded())
            withUnsafeBytes(of: sample.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    /// A 16-bit mono PCM WAV file that says it is at `claimedRate`.
    private func wav(seconds: Double, sampleRate: Int, claimedRate: Int? = nil) -> Data {
        let samples = pcm(seconds: seconds, sampleRate: sampleRate)
        let rate = claimedRate ?? sampleRate
        var data = Data(capacity: 44 + samples.count)
        func text(_ value: String) { data.append(contentsOf: Array(value.utf8)) }
        func u32(_ value: Int) { withUnsafeBytes(of: UInt32(value).littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ value: Int) { withUnsafeBytes(of: UInt16(value).littleEndian) { data.append(contentsOf: $0) } }
        text("RIFF"); u32(36 + samples.count); text("WAVE")
        text("fmt "); u32(16); u16(1); u16(1); u32(rate)
        u32(rate * 2); u16(2); u16(16)
        text("data"); u32(samples.count)
        data.append(samples)
        return data
    }

    /// A tone as AAC in an MPEG-4 file, the way an iPhone records it.
    private func m4a(seconds: Double) throws -> Data {
        let url = tmp.appendingPathComponent("fixture-\(UUID().uuidString.prefix(6)).m4a")
        try autoreleasepool {
            let file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64_000,
            ])
            let frames = AVAudioFrameCount(seconds * 44_100)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
            buffer.frameLength = frames
            let samples = try XCTUnwrap(buffer.floatChannelData)[0]
            for index in 0..<Int(frames) {
                samples[index] = Float(sin(2 * .pi * 440 * Double(index) / 44_100) * 0.5)
            }
            try file.write(from: buffer)
        }
        return try Data(contentsOf: url)
    }

    private func chunkBody(
        session: String = "S-1", seq: Int, mode: String = "dictation", audio: Data? = nil, seconds: Double = 1,
        format: String = "pcm16", sampleRate: Int? = 16_000, isSpeech: Bool? = nil
    ) -> [String: Any] {
        var body: [String: Any] = [
            "sessionId": session, "seq": seq, "mode": mode, "format": format,
            "audioBase64": (audio ?? pcm(seconds: seconds)).base64EncodedString(),
        ]
        if let sampleRate { body["sampleRate"] = sampleRate }
        if let isSpeech { body["isSpeech"] = isSpeech }
        return body
    }

    private func chunk(
        _ rig: Rig, token: String?, session: String = "S-1", seq: Int, mode: String = "dictation", audio: Data? = nil,
        seconds: Double = 1, format: String = "pcm16", sampleRate: Int? = 16_000, isSpeech: Bool? = nil
    ) async throws -> PhoneSyncHTTPResponse {
        let body = chunkBody(
            session: session, seq: seq, mode: mode, audio: audio, seconds: seconds, format: format,
            sampleRate: sampleRate, isSpeech: isSpeech)
        return await rig.engine.respond(
            to: try request("POST", PhoneSyncComputeRoute.streamChunk, token: token, json: body), connection: connection)
    }

    private func finish(
        _ rig: Rig, token: String?, session: String = "S-1", mode: String = "dictation", _ extra: [String: Any] = [:]
    ) async throws -> PhoneSyncHTTPResponse {
        var body: [String: Any] = ["sessionId": session, "mode": mode]
        body.merge(extra) { _, new in new }
        return await rig.engine.respond(
            to: try request("POST", PhoneSyncComputeRoute.streamFinish, token: token, json: body), connection: connection)
    }

    private func cancel(_ rig: Rig, token: String?, session: String = "S-1") async throws -> PhoneSyncHTTPResponse {
        await rig.engine.respond(
            to: try request("POST", PhoneSyncComputeRoute.streamCancel, token: token, json: ["sessionId": session]),
            connection: connection)
    }

    /// `{"error": …, "code": …}`, as every refusal from a compute endpoint is shaped.
    private func code(_ response: PhoneSyncHTTPResponse) throws -> String? {
        let json = try object(response)
        XCTAssertEqual(Set(json.keys), ["error", "code"], text(response))
        return json["code"] as? String
    }

    private func key(_ session: String = "S-1", device: String = "IPHONE-1") -> PhoneSyncStreamStore.Key {
        PhoneSyncStreamStore.Key(deviceId: device.lowercased(), sessionId: session)
    }

    // MARK: Server helpers

    private func startServer(
        _ engine: PhoneSyncEngine, requestTimeout: TimeInterval = 15
    ) async throws -> (server: YapPhoneSyncServer, port: UInt16) {
        let server = YapPhoneSyncServer(
            engine: engine, preferredPort: 0, advertise: false, requestTimeout: requestTimeout,
            addresses: { PhoneSyncNetwork.Addresses(lan: ["192.168.1.20"], tailscale: nil) })
        server.start()
        for _ in 0..<400 {
            if server.status.isRunning, let port = server.status.port { return (server, port) }
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        XCTFail("server did not start: \(server.status)")
        throw CancellationError()
    }

    private func http(
        _ method: String, _ path: String, port: UInt16, token: String? = nil, json: Any? = nil
    ) async throws -> (status: Int, json: [String: Any]) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        request.httpMethod = method
        request.timeoutInterval = 10
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let json {
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        return (http.statusCode, (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
    }

    /// A caller that sends what it is told to and never hangs up by itself.
    private final class Caller: @unchecked Sendable {
        private let connection: NWConnection
        private let queue = DispatchQueue(label: "yap.remote-stream.test-caller")
        private let lock = NSLock()
        private var received = Data()
        private var ended = false

        init(port: UInt16) {
            connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready: self?.read()
                case .failed, .cancelled: self?.note(nil, ended: true)
                default: break
                }
            }
            connection.start(queue: queue)
        }

        private func note(_ data: Data?, ended: Bool) {
            lock.lock()
            if let data { received.append(data) }
            if ended { self.ended = true }
            lock.unlock()
        }

        private var heard: (text: String, ended: Bool) {
            lock.lock()
            defer { lock.unlock() }
            return (String(decoding: received, as: UTF8.self), ended)
        }

        private func read() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
                guard let self else { return }
                let over = complete || error != nil
                self.note(data, ended: over)
                if !over { self.read() }
            }
        }

        func send(_ data: Data) async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                connection.send(content: data, completion: .contentProcessed { _ in continuation.resume() })
            }
        }

        /// Everything the server said, once it has hung up (or `timeout` has passed).
        func reply(timeout: TimeInterval = 10) async -> String {
            let deadline = Date().addingTimeInterval(timeout)
            while !heard.ended, Date() < deadline {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            return heard.text
        }

        func hangUp() {
            connection.cancel()
        }
    }

    private func head(_ path: String, token: String? = nil, origin: String? = nil, length: Int) -> Data {
        let authorization = token.map { "Authorization: Bearer \($0)\r\n" } ?? ""
        let from = origin.map { "Origin: \($0)\r\n" } ?? ""
        return Data("POST \(path) HTTP/1.1\r\nHost: x\r\n\(authorization)\(from)Content-Length: \(length)\r\n\r\n".utf8)
    }

    // MARK: - 1. Remote status

    func testRemoteStatusDescribesIdleAmbientMeetingAndPaused() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        XCTAssertEqual(PhoneSyncRemoteRoute.status, "/v1/remote/status")

        // Idle: nothing is being recorded, so there is no line, no bullet, and nothing was read.
        let idle = try await status(rig, token: token)
        XCTAssertEqual(idle.status, 200)
        let idleJSON = try object(idle)
        XCTAssertEqual(Set(idleJSON.keys), statusKeys)
        XCTAssertEqual(idleJSON["macId"] as? String, Self.macId)
        XCTAssertEqual(idleJSON["macName"] as? String, "Raj’s MacBook Pro")
        XCTAssertEqual(idleJSON["mode"] as? String, "idle")
        XCTAssertEqual(idleJSON["isPaused"] as? Bool, false)
        XCTAssertTrue(idleJSON["startedAt"] is NSNull, "null, never missing")
        XCTAssertEqual(idleJSON["markCount"] as? Int, 0)
        XCTAssertEqual(idleJSON["vaultLocked"] as? Bool, false)
        XCTAssertTrue(idleJSON["recentLine"] is NSNull, "null, never missing")
        XCTAssertEqual(idleJSON["catchUpWindowMinutes"] as? Int, 5, "five minutes unless asked otherwise")
        XCTAssertEqual(idleJSON["catchUpBullets"] as? [String], [])
        XCTAssertEqual(idleJSON["updatedAt"] as? Double, t0.timeIntervalSince1970)
        XCTAssertTrue(rig.session.with { $0.recapsAsked.isEmpty }, "an idle Mac is asked for no recap")
        assertNothingSpoken(idle, "idle")
        // Even asked for the whole catch-up, an idle Mac has none and does no work for one.
        let idleFull = try await status(rig, token: token, query: "includeCatchUp=1&window=15")
        XCTAssertEqual(try object(idleFull)["catchUpBullets"] as? [String], [])
        XCTAssertEqual(try object(idleFull)["catchUpWindowMinutes"] as? Int, 15)
        XCTAssertTrue(rig.session.with { $0.recapsAsked.isEmpty })
        XCTAssertTrue(rig.engine.computeJobs.isIdle)

        // The same identifier the iPhone was given when it paired, and gets when it syncs.
        let code = rig.engine.pairing.begin()
        let paired = try object(await rig.engine.respond(
            to: try request("POST", "/v1/pair", json: ["pin": code.pin, "deviceName": "iPad", "deviceId": "IPAD-1"]),
            connection: connection))
        XCTAssertEqual(paired["macId"] as? String, Self.macId)
        let synced = try object(await rig.engine.respond(
            to: try request("POST", "/v1/sync", token: token, json: ["deviceId": "IPHONE-1", "since": 0]),
            connection: connection))
        XCTAssertEqual(synced["macId"] as? String, Self.macId)

        // Ambient: listening, an episode open since a minute ago, one moment pinned.
        let episodeStart = t0.addingTimeInterval(-60)
        rig.session.with { state in
            state.session = PhoneSyncRemoteSession(
                mode: .ambient, isPaused: false, startedAt: episodeStart, markCount: 1, vaultLocked: false)
        }
        let ambient = try object(try await status(rig, token: token))
        XCTAssertEqual(Set(ambient.keys), statusKeys)
        XCTAssertEqual(ambient["mode"] as? String, "ambient")
        XCTAssertEqual(ambient["isPaused"] as? Bool, false)
        XCTAssertEqual(ambient["startedAt"] as? Double, episodeStart.timeIntervalSince1970)
        XCTAssertEqual(ambient["markCount"] as? Int, 1)
        XCTAssertEqual(ambient["recentLine"] as? String, "Let's ship the beta on Thursday.")
        XCTAssertEqual(
            ambient["catchUpBullets"] as? [String],
            ["Maya: Let's ship the beta on Thursday.", "Raj: I'll send the launch checklist."],
            "without includeCatchUp: what the live session holds, picked out as it is")
        XCTAssertEqual(rig.session.with { $0.recapsAsked }, ["live-5"], "no recognizer and no LLM for a plain status")
        XCTAssertTrue(rig.compute.with { $0.jobs.isEmpty })

        // Ambient, paused (privacy-muted).
        rig.session.with { $0.session.isPaused = true }
        let muted = try object(try await status(rig, token: token))
        XCTAssertEqual(muted["mode"] as? String, "ambient")
        XCTAssertEqual(muted["isPaused"] as? Bool, true)

        // A meeting, with the window asked for and the whole Quick Catch-Up.
        rig.session.with { state in
            state.recapsAsked = []
            state.session = PhoneSyncRemoteSession(
                mode: .meeting, isPaused: false, startedAt: self.t0.addingTimeInterval(-900), markCount: 3,
                vaultLocked: false)
        }
        let meeting = try object(try await status(rig, token: token, query: "window=10&includeCatchUp=1"))
        XCTAssertEqual(Set(meeting.keys), statusKeys)
        XCTAssertEqual(meeting["mode"] as? String, "meeting")
        XCTAssertEqual(meeting["startedAt"] as? Double, t0.timeIntervalSince1970 - 900)
        XCTAssertEqual(meeting["markCount"] as? Int, 3)
        XCTAssertEqual(meeting["catchUpWindowMinutes"] as? Int, 10)
        XCTAssertEqual(
            meeting["catchUpBullets"] as? [String],
            ["10m · The beta ships Thursday.", "10m · Raj owns the launch checklist.", "10m · Pricing is still open."])
        XCTAssertEqual(meeting["recentLine"] as? String, "Let's ship the beta on Thursday.")
        XCTAssertEqual(rig.session.with { $0.recapsAsked }, ["full-10"])
        XCTAssertTrue(rig.engine.computeJobs.isIdle, "the catch-up gave the compute slot back")

        // A paused meeting, and each window.
        rig.session.with { $0.session.isPaused = true }
        for minutes in [5, 10, 15] {
            let paused = try object(try await status(rig, token: token, query: "window=\(minutes)"))
            XCTAssertEqual(paused["mode"] as? String, "meeting")
            XCTAssertEqual(paused["isPaused"] as? Bool, true)
            XCTAssertEqual(paused["catchUpWindowMinutes"] as? Int, minutes)
        }
        // `includeCatchUp` is 1 or true; anything else is a plain status.
        rig.session.with { $0.recapsAsked = [] }
        _ = try await status(rig, token: token, query: "includeCatchUp=0")
        _ = try await status(rig, token: token, query: "includeCatchUp=true&window=15")
        XCTAssertEqual(rig.session.with { $0.recapsAsked }, ["live-5", "full-15"])

        // A window this Mac does not offer is refused, not rounded to one it does.
        for bad in ["window=7", "window=0", "window=-5", "window=abc", "window=", "window=150", "window=5.0"] {
            let refused = try await status(rig, token: token, query: bad)
            XCTAssertEqual(refused.status, 400, bad)
            XCTAssertEqual(try object(refused) as? [String: String], ["error": "window must be 5, 10 or 15"], bad)
        }

        // A session that claims a start time while idle, or a count below zero, is not repeated.
        rig.session.with { state in
            state.session = PhoneSyncRemoteSession(
                mode: .idle, isPaused: true, startedAt: self.t0, markCount: 9, vaultLocked: false)
        }
        let odd = try object(try await status(rig, token: token))
        XCTAssertTrue(odd["startedAt"] is NSNull)
        XCTAssertEqual(odd["markCount"] as? Int, 0)
        XCTAssertEqual(odd["isPaused"] as? Bool, false)
    }

    func testRemoteStatusNeverLeaksWhatTheAmbientVaultLocks() async throws {
        let rig = makeRig()
        let token = try await pair(rig)

        // The vault is on. Whatever is being recorded, and however it is asked for, no line and
        // no bullet leaves this Mac, and nothing that would read one is even asked.
        for mode in [PhoneSyncRemoteMode.ambient, .meeting, .idle] {
            rig.session.with { state in
                state.recapsAsked = []
                state.session = PhoneSyncRemoteSession(
                    mode: mode, isPaused: false, startedAt: self.t0.addingTimeInterval(-120), markCount: 2,
                    vaultLocked: true)
            }
            for query in [nil, "includeCatchUp=1", "window=15&includeCatchUp=1", "window=10"] {
                let locked = try await status(rig, token: token, query: query)
                XCTAssertEqual(locked.status, 200)
                let json = try object(locked)
                XCTAssertEqual(Set(json.keys), statusKeys, "\(mode) \(query ?? "")")
                XCTAssertEqual(json["vaultLocked"] as? Bool, true)
                XCTAssertTrue(json["recentLine"] is NSNull, "\(mode) \(query ?? "")")
                XCTAssertEqual(json["catchUpBullets"] as? [String], [], "\(mode) \(query ?? "")")
                XCTAssertEqual(json["mode"] as? String, mode.rawValue, "what is being recorded is still said")
                assertNothingSpoken(locked, "\(mode) \(query ?? "")")
            }
            // The catch-up action too: declined, with the reason, and as empty.
            for minutes in [5, 10, 15] {
                let asked = try await act(rig, token: token, "catchUp", window: minutes)
                XCTAssertEqual(asked.status, 200)
                let json = try object(asked)
                XCTAssertEqual(json["ok"] as? Bool, false)
                XCTAssertEqual(
                    json["message"] as? String, "The Ambient Vault is on, so this Mac keeps what was said to itself.")
                let inner = try XCTUnwrap(json["status"] as? [String: Any])
                XCTAssertEqual(inner["vaultLocked"] as? Bool, true)
                XCTAssertTrue(inner["recentLine"] is NSNull)
                XCTAssertEqual(inner["catchUpBullets"] as? [String], [])
                XCTAssertEqual(inner["catchUpWindowMinutes"] as? Int, minutes)
                assertNothingSpoken(asked, "catchUp \(mode) \(minutes)")
            }
            XCTAssertTrue(rig.session.with { $0.recapsAsked.isEmpty }, "\(mode): locked, so nothing was read")
            XCTAssertTrue(rig.engine.computeJobs.isIdle)
        }
        XCTAssertTrue(rig.compute.with { $0.jobs.isEmpty })

        // The other actions still work while locked, and their replies are as empty.
        rig.session.with { $0.session.mode = .meeting }
        for action in ["markMoment", "togglePause", "startMeeting", "stopSession"] {
            let done = try await act(rig, token: token, action)
            XCTAssertEqual(done.status, 200, action)
            let inner = try XCTUnwrap(try object(done)["status"] as? [String: Any])
            XCTAssertEqual(inner["vaultLocked"] as? Bool, true, action)
            XCTAssertTrue(inner["recentLine"] is NSNull, action)
            XCTAssertEqual(inner["catchUpBullets"] as? [String], [], action)
            assertNothingSpoken(done, action)
        }
        XCTAssertTrue(rig.session.with { $0.recapsAsked.isEmpty })

        // The vault is switched on between the look at the session and the recap: the recap
        // comes back locked, and that is what the reply says.
        rig.session.with { state in
            state.recapsAsked = []
            state.session = PhoneSyncRemoteSession(mode: .ambient, vaultLocked: false)
            state.live = .locked
            state.full = .locked
        }
        for query in [nil, "includeCatchUp=1"] {
            let raced = try object(try await status(rig, token: token, query: query))
            XCTAssertEqual(raced["vaultLocked"] as? Bool, true, query ?? "")
            XCTAssertTrue(raced["recentLine"] is NSNull)
            XCTAssertEqual(raced["catchUpBullets"] as? [String], [])
        }
        let racedAction = try object(try await act(rig, token: token, "catchUp"))
        XCTAssertEqual(racedAction["ok"] as? Bool, false)

        // A recap that says it is locked and carries words anyway is not believed about the words.
        rig.session.with { state in
            let leaky = PhoneSyncRemoteRecap(
                recentLine: "Let's ship the beta on Thursday.", bullets: ["Pricing is still open."], vaultLocked: true)
            state.live = leaky
            state.full = leaky
        }
        for query in [nil, "includeCatchUp=1"] {
            let leaked = try await status(rig, token: token, query: query)
            XCTAssertEqual(try object(leaked)["vaultLocked"] as? Bool, true)
            assertNothingSpoken(leaked, "a leaky recap \(query ?? "")")
        }
        let leakyCatchUp = try await act(rig, token: token, "catchUp", window: 15)
        assertNothingSpoken(leakyCatchUp, "a leaky catch-up")

        // The one place a line is put into a reply, asked directly.
        let recap = PhoneSyncRemoteRecap(recentLine: "Let's ship the beta on Thursday.", bullets: ["Pricing is open."])
        for (session, shows) in [
            (PhoneSyncRemoteSession(mode: .meeting, vaultLocked: true), false),
            (PhoneSyncRemoteSession(mode: .ambient, vaultLocked: true), false),
            (PhoneSyncRemoteSession(mode: .idle, vaultLocked: false), false),
            (PhoneSyncRemoteSession(mode: .ambient, vaultLocked: false), true),
            (PhoneSyncRemoteSession(mode: .meeting, vaultLocked: false), true),
        ] {
            let built = PhoneSyncRemote.status(
                macId: "M", macName: "Mac", session: session, recap: recap, window: .five, now: t0)
            XCTAssertEqual(built.recentLine != nil, shows, "\(session)")
            XCTAssertEqual(!built.catchUpBullets.isEmpty, shows, "\(session)")
            XCTAssertEqual(built.vaultLocked, session.vaultLocked)
        }

        // An engine the app has not told about its session keeps everything: locked until told.
        let bare = makeRig(name: "bare", remote: false)
        let bareToken = try await pair(bare)
        let untold = try object(try await status(bare, token: bareToken, query: "includeCatchUp=1"))
        XCTAssertEqual(untold["vaultLocked"] as? Bool, true)
        XCTAssertEqual(untold["mode"] as? String, "idle")
        XCTAssertEqual(untold["catchUpBullets"] as? [String], [])
        let unable = try object(try await act(bare, token: bareToken, "startMeeting"))
        XCTAssertEqual(unable["ok"] as? Bool, false)
        XCTAssertEqual(PhoneSyncRemoteSession().vaultLocked, true)
    }

    func testRemoteNeedsAPairedIPhoneAndRefusesBrowsers() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        rig.session.with { $0.session = PhoneSyncRemoteSession(mode: .meeting, vaultLocked: false) }
        let statusPath = PhoneSyncRemoteRoute.status
        let actionPath = PhoneSyncRemoteRoute.action
        XCTAssertEqual(actionPath, "/v1/remote/action")
        XCTAssertTrue(PhoneSyncEngine.needsPairedDevice(statusPath))
        XCTAssertTrue(PhoneSyncEngine.needsPairedDevice(actionPath))

        let attempts: [(what: String, method: String, path: String, json: Any?)] = [
            ("status", "GET", statusPath, nil),
            ("action", "POST", actionPath, ["action": "stopSession"]),
            ("catch-up", "POST", actionPath, ["action": "catchUp", "windowMinutes": 15]),
        ]
        for attempt in attempts {
            // Nobody: 401, and not a word about the session.
            let anonymous = await rig.engine.respond(
                to: try request(attempt.method, attempt.path, json: attempt.json, query: "includeCatchUp=1"),
                connection: connection)
            XCTAssertEqual(anonymous.status, 401, attempt.what)
            XCTAssertEqual(anonymous.headers["WWW-Authenticate"], "Bearer", attempt.what)
            XCTAssertEqual(try object(anonymous) as? [String: String], ["error": "Unauthorized"], attempt.what)
            // A token nobody was given, and one that is not a token.
            for forged in [PhoneSyncCrypto.makeToken(), "not-a-token", String(token.dropLast()) + "0"] {
                guard forged != token else { continue }
                let refused = await rig.engine.respond(
                    to: try request(attempt.method, attempt.path, token: forged, json: attempt.json), connection: connection)
                XCTAssertEqual(refused.status, 401, attempt.what)
                assertNothingSpoken(refused, attempt.what)
            }
            // A web page, even one that got hold of a good token.
            for pageToken in [token, nil] {
                var fromPage = try request(attempt.method, attempt.path, token: pageToken, json: attempt.json)
                fromPage.headers["origin"] = evil
                let page = await rig.engine.respond(to: fromPage, connection: connection)
                XCTAssertEqual(page.status, 403, attempt.what)
                XCTAssertEqual(try object(page) as? [String: String], ["error": "Forbidden"], attempt.what)
            }
        }
        // None of them reached the session: it was not read, steered, or asked what was said.
        XCTAssertEqual(rig.session.with { $0.sessionReads }, 0)
        XCTAssertTrue(rig.session.with { $0.performed.isEmpty && $0.recapsAsked.isEmpty })
        XCTAssertEqual(rig.session.with { $0.session.mode }, .meeting, "the meeting nobody was allowed to stop")

        // The wrong method is told which one it is, once it is known who is asking.
        let posted = await rig.engine.respond(to: try request("POST", statusPath, token: token, json: [:]), connection: connection)
        XCTAssertEqual(posted.status, 405)
        XCTAssertEqual(posted.headers["Allow"], "GET")
        let got = await rig.engine.respond(to: try request("GET", actionPath, token: token), connection: connection)
        XCTAssertEqual(got.status, 405)
        XCTAssertEqual(got.headers["Allow"], "POST")

        // An iPhone that was unpaired is anyone else again.
        try await equal(try await status(rig, token: token).status, 200)
        rig.engine.devices.unpair(deviceId: "IPHONE-1")
        try await equal(try await status(rig, token: token).status, 401)
        try await equal(try await act(rig, token: token, "stopSession").status, 401)
        XCTAssertEqual(rig.session.with { $0.session.mode }, .meeting)
    }

    // MARK: - 2. Remote actions

    func testRemoteActionsDriveTheSessionOnThisMac() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        XCTAssertEqual(
            PhoneSyncRemoteAction.allCases.map(\.rawValue),
            ["startMeeting", "stopSession", "togglePause", "markMoment", "catchUp"])

        func run(_ action: String, window: Int? = nil) async throws -> (ok: Bool?, message: Any?, status: [String: Any]) {
            let response = try await act(rig, token: token, action, window: window)
            XCTAssertEqual(response.status, 200, "\(action): \(text(response))")
            let json = try object(response)
            XCTAssertEqual(Set(json.keys), ["ok", "message", "status"], action)
            let inner = try XCTUnwrap(json["status"] as? [String: Any])
            XCTAssertEqual(Set(inner.keys), statusKeys, action)
            XCTAssertEqual(inner["macId"] as? String, Self.macId, action)
            return (json["ok"] as? Bool, json["message"], inner)
        }

        // Nothing recording: there is nothing to pause, mark or catch up on, and stopping is done.
        for action in ["togglePause", "markMoment"] {
            let declined = try await run(action)
            XCTAssertEqual(declined.ok, false, action)
            XCTAssertEqual(declined.message as? String, "Nothing is being recorded on this Mac.", action)
            XCTAssertEqual(declined.status["mode"] as? String, "idle", action)
        }
        let nothingToStop = try await run("stopSession")
        XCTAssertEqual(nothingToStop.ok, true, "already where it was asked to be")
        let nothingSaid = try await run("catchUp")
        XCTAssertEqual(nothingSaid.ok, false)
        XCTAssertEqual(nothingSaid.message as? String, "Nothing is being recorded on this Mac.")
        XCTAssertEqual(nothingSaid.status["catchUpBullets"] as? [String], [])
        XCTAssertTrue(rig.session.with { $0.recapsAsked.isEmpty })

        // startMeeting from idle.
        let started = try await run("startMeeting")
        XCTAssertEqual(started.ok, true)
        XCTAssertEqual(started.message as? String, "Meeting started.")
        XCTAssertEqual(started.status["mode"] as? String, "meeting")
        XCTAssertEqual(started.status["isPaused"] as? Bool, false)
        XCTAssertEqual(started.status["startedAt"] as? Double, t0.timeIntervalSince1970)
        XCTAssertEqual(started.status["markCount"] as? Int, 0)
        XCTAssertEqual(started.status["recentLine"] as? String, "Let's ship the beta on Thursday.")

        // Asked again during the meeting, it changes nothing and says so.
        rig.clock.advance(30)
        let again = try await run("startMeeting")
        XCTAssertEqual(again.ok, true)
        XCTAssertEqual(again.message as? String, "Already recording a meeting.")
        XCTAssertEqual(again.status["mode"] as? String, "meeting")
        XCTAssertEqual(again.status["startedAt"] as? Double, t0.timeIntervalSince1970, "the same meeting, not a new one")
        XCTAssertEqual(again.status["updatedAt"] as? Double, t0.timeIntervalSince1970 + 30)

        // markMoment counts up.
        for expected in 1...3 {
            let marked = try await run("markMoment")
            XCTAssertEqual(marked.ok, true)
            XCTAssertEqual(marked.status["markCount"] as? Int, expected)
        }

        // togglePause pauses, then resumes.
        let paused = try await run("togglePause")
        XCTAssertEqual(paused.ok, true)
        XCTAssertEqual(paused.status["isPaused"] as? Bool, true)
        XCTAssertEqual(paused.status["mode"] as? String, "meeting")
        let resumed = try await run("togglePause")
        XCTAssertEqual(resumed.status["isPaused"] as? Bool, false)
        XCTAssertEqual(resumed.status["markCount"] as? Int, 3, "pausing keeps the moments")

        // catchUp: this Mac's whole Quick Catch-Up for the window asked for, 5 unless said.
        rig.session.with { $0.recapsAsked = [] }
        let five = try await run("catchUp")
        XCTAssertEqual(five.ok, true)
        XCTAssertTrue(five.message is NSNull, "null, never missing")
        XCTAssertEqual(five.status["catchUpWindowMinutes"] as? Int, 5)
        XCTAssertEqual(
            five.status["catchUpBullets"] as? [String],
            ["5m · The beta ships Thursday.", "5m · Raj owns the launch checklist.", "5m · Pricing is still open."])
        for minutes in [10, 15] {
            let caught = try await run("catchUp", window: minutes)
            XCTAssertEqual(caught.ok, true)
            XCTAssertEqual(caught.status["catchUpWindowMinutes"] as? Int, minutes)
            XCTAssertEqual((caught.status["catchUpBullets"] as? [String])?.first, "\(minutes)m · The beta ships Thursday.")
        }
        XCTAssertEqual(rig.session.with { $0.recapsAsked }, ["full-5", "full-10", "full-15"])
        XCTAssertTrue(rig.engine.computeJobs.isIdle)
        // A window in which nobody spoke is an answer too.
        rig.session.with { $0.full = PhoneSyncRemoteRecap() }
        let quiet = try await run("catchUp", window: 10)
        XCTAssertEqual(quiet.ok, true)
        XCTAssertEqual(quiet.message as? String, "Nothing was said in the last 10 min.")
        XCTAssertEqual(quiet.status["catchUpBullets"] as? [String], [])

        // stopSession ends the meeting.
        let stopped = try await run("stopSession")
        XCTAssertEqual(stopped.ok, true)
        XCTAssertEqual(stopped.message as? String, "Meeting stopped.")
        XCTAssertEqual(stopped.status["mode"] as? String, "idle")
        XCTAssertTrue(stopped.status["startedAt"] is NSNull)
        XCTAssertEqual(stopped.status["markCount"] as? Int, 0)
        XCTAssertTrue(stopped.status["recentLine"] is NSNull)

        // With Ambient on: a meeting takes over from it, and stopping the meeting gives it back.
        rig.session.with { state in
            state.session = PhoneSyncRemoteSession(
                mode: .ambient, isPaused: false, startedAt: self.t0, markCount: 0, vaultLocked: false)
        }
        let ambientMarked = try await run("markMoment")
        XCTAssertEqual(ambientMarked.status["mode"] as? String, "ambient")
        XCTAssertEqual(ambientMarked.status["markCount"] as? Int, 1)
        let ambientPaused = try await run("togglePause")
        XCTAssertEqual(ambientPaused.status["isPaused"] as? Bool, true)
        try await equal(try await run("togglePause").status["isPaused"] as? Bool, false)
        let promoted = try await run("startMeeting")
        XCTAssertEqual(promoted.ok, true)
        XCTAssertEqual(promoted.status["mode"] as? String, "meeting", "Ambient gave way to the meeting")
        XCTAssertEqual(promoted.status["markCount"] as? Int, 0, "a new session, with its own moments")
        let demoted = try await run("stopSession")
        XCTAssertEqual(demoted.status["mode"] as? String, "ambient", "and has the microphone back")
        let off = try await run("stopSession")
        XCTAssertEqual(off.message as? String, "Ambient stopped.")
        XCTAssertEqual(off.status["mode"] as? String, "idle")

        // A meeting that cannot start says why, and nothing changes.
        rig.session.with { $0.startFailure = "Microphone access is required before starting a meeting." }
        let failed = try await run("startMeeting")
        XCTAssertEqual(failed.ok, false)
        XCTAssertEqual(failed.message as? String, "Microphone access is required before starting a meeting.")
        XCTAssertEqual(failed.status["mode"] as? String, "idle")

        // Every action reached the session exactly once, in order, and `catchUp` never as one.
        let performed = rig.session.with { $0.performed }
        XCTAssertFalse(performed.contains(.catchUp))
        XCTAssertEqual(performed.filter { $0 == .startMeeting }.count, 4)
        XCTAssertEqual(performed.filter { $0 == .markMoment }.count, 5)
        XCTAssertEqual(performed.filter { $0 == .stopSession }.count, 4)
    }

    func testRemoteActionRefusesWhatItDoesNotKnow() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        rig.session.with { $0.session = PhoneSyncRemoteSession(mode: .meeting, vaultLocked: false) }
        let path = PhoneSyncRemoteRoute.action

        for action in ["deleteEverything", "", "StartMeeting", "startmeeting", "catchup", " stopSession", "start Meeting"] {
            let refused = try await act(rig, token: token, action)
            XCTAssertEqual(refused.status, 400, action)
            XCTAssertEqual(try object(refused) as? [String: String], ["error": "Unknown action"], action)
        }
        for window in [0, 1, 7, 20, -5, 60] {
            let refused = try await act(rig, token: token, "catchUp", window: window)
            XCTAssertEqual(refused.status, 400, "\(window)")
            XCTAssertEqual(try object(refused) as? [String: String], ["error": "windowMinutes must be 5, 10 or 15"])
        }
        // Not JSON, not an object, no action, an action that is not text, a window that is not a number.
        let bodies = [
            "{nope", "[]", "\"startMeeting\"", "{}", "{\"action\":5}", "{\"action\":null}",
            "{\"action\":\"catchUp\",\"windowMinutes\":\"5\"}", "{\"action\":\"catchUp\",\"windowMinutes\":5.5}", "",
        ]
        for raw in bodies {
            let refused = await rig.engine.respond(
                to: PhoneSyncHTTPRequest(
                    method: "POST", path: path, headers: ["authorization": "Bearer \(token)"], body: Data(raw.utf8)),
                connection: connection)
            XCTAssertEqual(refused.status, 400, raw)
            XCTAssertEqual(try object(refused) as? [String: String], ["error": "Invalid JSON body"], raw)
        }
        // A window on an action that does not read one is checked all the same, and unknown keys are ignored.
        try await equal(try await act(rig, token: token, "markMoment", window: 7).status, 400)
        let extra = await rig.engine.respond(
            to: try request("POST", path, token: token, json: ["action": "markMoment", "note": "hello", "windowMinutes": 15]),
            connection: connection)
        XCTAssertEqual(extra.status, 200)
        XCTAssertEqual((try object(extra)["status"] as? [String: Any])?["catchUpWindowMinutes"] as? Int, 15)

        // None of the refused ones reached the session.
        XCTAssertEqual(rig.session.with { $0.performed }, [.markMoment])
        XCTAssertEqual(rig.session.with { $0.session.mode }, .meeting)
    }

    func testRemoteCatchUpWaitsItsTurnBehindADictationOnThisMac() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        rig.session.with { $0.session = PhoneSyncRemoteSession(mode: .meeting, vaultLocked: false) }
        let liveBullets = ["Maya: Let's ship the beta on Thursday.", "Raj: I'll send the launch checklist."]

        // This Mac is dictating: the whole catch-up, which needs the recognizer and the LLM, is
        // not started. The iPhone hears why, and still gets what the session holds in memory.
        rig.compute.with { $0.dictating = true }
        let busy = try object(try await act(rig, token: token, "catchUp", window: 10))
        XCTAssertEqual(busy["ok"] as? Bool, false)
        XCTAssertEqual(busy["message"] as? String, "This Mac is busy right now. Try again in a moment.")
        XCTAssertEqual((busy["status"] as? [String: Any])?["catchUpBullets"] as? [String], liveBullets)
        let polled = try object(try await status(rig, token: token, query: "includeCatchUp=1&window=10"))
        XCTAssertEqual(polled["catchUpBullets"] as? [String], liveBullets, "a status always answers")
        XCTAssertEqual(rig.session.with { $0.recapsAsked }, ["live-10", "live-10"], "the whole catch-up was never begun")
        // Steering the session needs neither the recognizer nor the LLM, so it is not held up.
        try await equal(try object(try await act(rig, token: token, "markMoment"))["ok"] as? Bool, true)
        try await equal(try object(try await act(rig, token: token, "togglePause"))["ok"] as? Bool, true)
        rig.compute.with { $0.dictating = false }

        // A catch-up under way holds the one compute slot: an iPhone's take does not run beside it.
        rig.session.with { state in
            state.recapsAsked = []
            state.fullDelay = 5
        }
        async let slow = act(rig, token: token, "catchUp", window: 15)
        try await waitFor("the catch-up has the slot") { rig.engine.computeJobs.current == .recap }
        let beside = try await chunk(rig, token: token, session: "AMB", seq: 0, mode: "ambient")
        XCTAssertEqual(beside.status, 503)
        XCTAssertEqual(try code(beside), "busy")
        XCTAssertTrue(rig.compute.with { $0.jobs.isEmpty })
        let capabilities = try object(await rig.engine.respond(
            to: try request("GET", PhoneSyncComputeRoute.capabilities, token: token), connection: connection))
        XCTAssertEqual(capabilities["busy"] as? Bool, true)

        // A dictation starts on this Mac: the catch-up stops at once and gives everything back.
        let began = Date()
        rig.engine.interactiveDictationBegan()
        let interrupted = try object(try await slow)
        XCTAssertLessThan(Date().timeIntervalSince(began), 2, "answered at once, not when the catch-up would have ended")
        XCTAssertEqual(interrupted["ok"] as? Bool, false)
        XCTAssertEqual(interrupted["message"] as? String, "This Mac is busy right now. Try again in a moment.")
        XCTAssertEqual((interrupted["status"] as? [String: Any])?["catchUpBullets"] as? [String], liveBullets)
        try await waitFor("the slot came back") { rig.engine.computeJobs.isIdle }
        try await waitFor("the catch-up was really stopped") { rig.session.with { $0.fullCancelled } == 1 }

        // And afterwards a catch-up is taken again.
        rig.session.with { $0.fullDelay = 0 }
        let after = try object(try await act(rig, token: token, "catchUp", window: 15))
        XCTAssertEqual(after["ok"] as? Bool, true)
        XCTAssertEqual(
            ((after["status"] as? [String: Any])?["catchUpBullets"] as? [String])?.first, "15m · The beta ships Thursday.")
    }

    // MARK: - 3. What Remote reads

    func testRemoteRecapReadsTheLiveSessionAndNothingWhileLocked() async throws {
        let now = t0
        let meeting = LiveMeetingRecapInput(
            sessionId: "MEETING-1", title: "Launch", startedAt: now.addingTimeInterval(-400), baseSeconds: 0,
            currentSessionSeconds: 400,
            segments: [
                MeetingSegment(id: "old", speakerId: "S1", speakerLabel: "Maya", start: 10, end: 20, text: "This was said six minutes ago and is outside five."),
                MeetingSegment(id: "a", speakerId: "S1", speakerLabel: "Maya", start: 200, end: 210, text: "We agreed the beta ships on Thursday morning."),
                MeetingSegment(id: "b", speakerId: "S2", speakerLabel: "Raj", start: 380, end: 395, text: "I will send the launch checklist tonight."),
            ])
        let live = PhoneSyncRemoteRecapEngine.live(
            window: .five, now: now, activeMeeting: meeting, liveAmbient: nil, ambientVaultEnabled: false)
        XCTAssertFalse(live.vaultLocked)
        XCTAssertEqual(live.recentLine, "I will send the launch checklist tonight.", "the last thing said")
        XCTAssertFalse(live.bullets.isEmpty)
        XCTAssertTrue(live.bullets.joined(separator: " ").contains("checklist"))
        XCTAssertFalse(live.bullets.joined(separator: " ").contains("six minutes ago"), "outside the window")
        // A wider window reaches further back.
        let wide = PhoneSyncRemoteRecapEngine.live(
            window: .ten, now: now, activeMeeting: meeting, liveAmbient: nil, ambientVaultEnabled: false)
        XCTAssertGreaterThanOrEqual(wide.bullets.count, live.bullets.count)

        // The vault on, either way it can be: nothing, and not a word of the meeting either.
        let lockedAmbient = LiveAmbientRecapInput(
            isEnabled: true, isVaultLocked: true, hasActiveLockedEpisode: true, activeDocument: nil)
        for locked in [
            PhoneSyncRemoteRecapEngine.live(
                window: .fifteen, now: now, activeMeeting: meeting, liveAmbient: nil, ambientVaultEnabled: true),
            PhoneSyncRemoteRecapEngine.live(
                window: .fifteen, now: now, activeMeeting: meeting, liveAmbient: lockedAmbient, ambientVaultEnabled: false),
        ] {
            XCTAssertEqual(locked, .locked)
            XCTAssertNil(locked.recentLine)
            XCTAssertEqual(locked.bullets, [])
        }

        // Nothing recording and nothing said: an empty recap, not a locked one.
        let silent = PhoneSyncRemoteRecapEngine.live(
            window: .five, now: now, activeMeeting: nil, liveAmbient: nil, ambientVaultEnabled: false)
        XCTAssertEqual(silent, PhoneSyncRemoteRecap())

        // Live means in memory: a saved session on disk is not opened for it.
        let root = tmp.appendingPathComponent("Meetings", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var opened = 0
        let scanned = QuickRecapCollector.collectTurns(
            windowSeconds: 300, now: now, activeMeeting: meeting, liveAmbient: nil,
            meetingsRoot: tmp.appendingPathComponent("no-such-folder"), isSessionEncrypted: { _ in opened += 1; return false },
            scansSavedSessions: false)
        XCTAssertEqual(scanned.turns.map(\.text).last, "I will send the launch checklist tonight.")
        XCTAssertEqual(opened, 0)

        // The whole catch-up: the local LLM's bullets, asked once.
        final class Asked: @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            func note() { lock.lock(); count += 1; lock.unlock() }
            var times: Int { lock.lock(); defer { lock.unlock() }; return count }
        }
        let asked = Asked()
        let summarizer = QuickRecapSummarizer(
            llmComplete: { _, _, _ in
                asked.note()
                return "- The beta ships Thursday morning.\n- Raj sends the launch checklist tonight."
            }, modelLabelProvider: { "Test LLM" })
        let snapshot = QuickRecapCollector.makeSnapshot(
            window: .five, now: now,
            turns: QuickRecapCollector.collectTurns(
                windowSeconds: 300, now: now, activeMeeting: meeting, scansSavedSessions: false
            ).turns,
            lockedAmbientCount: 0, ambientIsEnabled: false, activeMeetingSessionId: "MEETING-1", meetingIsRecording: true)
        let full = await PhoneSyncRemoteRecapEngine.full(snapshot, summarizer: summarizer, vaultLocked: { false })
        XCTAssertEqual(full.bullets, ["The beta ships Thursday morning.", "Raj sends the launch checklist tonight."])
        XCTAssertEqual(full.recentLine, "I will send the launch checklist tonight.")
        XCTAssertEqual(asked.times, 1)

        // The vault on before the work: the LLM is never shown a word.
        let fresh = QuickRecapSummarizer(
            llmComplete: { _, _, _ in
                asked.note()
                return "- Something."
            }, modelLabelProvider: { "Test LLM" })
        let refused = await PhoneSyncRemoteRecapEngine.full(snapshot, summarizer: fresh, vaultLocked: { true })
        XCTAssertEqual(refused, .locked)
        XCTAssertEqual(asked.times, 1, "locked, so the LLM was not asked")

        // The vault switched on while the LLM was writing: what it wrote is not sent.
        final class Flip: @unchecked Sendable {
            private let lock = NSLock()
            private var asks = 0
            func next() -> Bool { lock.lock(); defer { lock.unlock() }; asks += 1; return asks > 1 }
        }
        let flip = Flip()
        let raced = await PhoneSyncRemoteRecapEngine.full(snapshot, summarizer: fresh, vaultLocked: { flip.next() })
        XCTAssertEqual(raced, .locked)

        // An iPhone's catch-up waits behind this Mac's own requests in the LLM's queue.
        XCTAssertEqual(PhoneSyncComputePipeline.llmPriority, "low")
        XCTAssertEqual(PhoneSyncRemoteRecapEngine.llmRequestGroup, "phone-remote-recap")
    }

    func testRemoteQueriesAndWhatIsSentAreKeptInBounds() {
        // The query string of the request target.
        XCTAssertEqual(PhoneSyncRemote.query(nil), [:])
        XCTAssertEqual(PhoneSyncRemote.query(""), [:])
        XCTAssertEqual(PhoneSyncRemote.query("window=10&includeCatchUp=1"), ["window": "10", "includeCatchUp": "1"])
        XCTAssertEqual(PhoneSyncRemote.query("window=10&window=15"), ["window": "10"], "the first of a repeated name")
        XCTAssertEqual(PhoneSyncRemote.query("flag&x=a%20b&=nameless"), ["flag": "", "x": "a b"])
        XCTAssertEqual(PhoneSyncRemote.query("a=b=c"), ["a": "b=c"])
        XCTAssertEqual(PhoneSyncRemote.window(nil), .five)
        XCTAssertEqual(PhoneSyncRemote.window("5"), .five)
        XCTAssertEqual(PhoneSyncRemote.window("10"), .ten)
        XCTAssertEqual(PhoneSyncRemote.window("15"), .fifteen)
        for bad in ["", "7", "05x", "5.0", "-5", "１０", "999", " 5"] { XCTAssertNil(PhoneSyncRemote.window(bad), bad) }
        XCTAssertTrue(PhoneSyncRemote.flag("1"))
        XCTAssertTrue(PhoneSyncRemote.flag("TRUE"))
        for off in [nil, "", "0", "yes", "false"] { XCTAssertFalse(PhoneSyncRemote.flag(off), off ?? "nil") }

        // The parser hands the query over, and the path is still the path.
        var accumulator = PhoneSyncHTTPAccumulator()
        let parsed = accumulator.append(
            Data("GET /v1/remote/status?window=10&includeCatchUp=1#frag HTTP/1.1\r\nHost: x\r\n\r\n".utf8))
        XCTAssertEqual(
            parsed,
            .request(PhoneSyncHTTPRequest(
                method: "GET", path: "/v1/remote/status", headers: ["host": "x"], query: "window=10&includeCatchUp=1")))
        var plain = PhoneSyncHTTPAccumulator()
        XCTAssertEqual(
            plain.append(Data("GET /v1/remote/status HTTP/1.1\r\nHost: x\r\n\r\n".utf8)),
            .request(PhoneSyncHTTPRequest(method: "GET", path: "/v1/remote/status", headers: ["host": "x"])))
        var fragment = PhoneSyncHTTPAccumulator()
        XCTAssertEqual(
            fragment.append(Data("GET /v1/ping#a?b=1 HTTP/1.1\r\nHost: x\r\n\r\n".utf8)),
            .request(PhoneSyncHTTPRequest(method: "GET", path: "/v1/ping", headers: ["host": "x"])),
            "what follows # is no query")

        // What is sent is one line each, without control characters, and bounded.
        XCTAssertEqual(PhoneSyncRemote.line("  two\nlines\u{1B}[31m here \r\n", limit: 100), "two lines[31m here")
        XCTAssertNil(PhoneSyncRemote.line("   \n ", limit: 100))
        XCTAssertNil(PhoneSyncRemote.line(nil, limit: 100))
        XCTAssertEqual(PhoneSyncRemote.line(String(repeating: "a", count: 900), limit: 500)?.count, 500)
        let many = (0..<20).map { "bullet \($0)" } + ["", "  "]
        XCTAssertEqual(PhoneSyncRemote.bullets(many).count, PhoneSyncRemote.maxBullets)
        XCTAssertEqual(PhoneSyncRemote.bullets(["", " ", "kept"]), ["kept"])
        let long = PhoneSyncRemote.status(
            macId: "M", macName: "Mac", session: PhoneSyncRemoteSession(mode: .meeting, vaultLocked: false),
            recap: PhoneSyncRemoteRecap(
                recentLine: String(repeating: "x", count: 5_000), bullets: [String(repeating: "y", count: 5_000)]),
            window: .ten, now: t0)
        XCTAssertEqual(long.recentLine?.count, PhoneSyncRemote.maxLineCharacters)
        XCTAssertEqual(long.catchUpBullets.first?.count, PhoneSyncRemote.maxBulletCharacters)

        // This Mac's own identifier is stable, and is not the hardware's.
        XCTAssertEqual(PhoneSyncNetwork.macID, PhoneSyncNetwork.macID)
        XCTAssertNotNil(UUID(uuidString: PhoneSyncNetwork.macID))
    }

    // MARK: - 4. Capabilities

    func testCapabilitiesAdvertiseStreamingAndRemoteSession() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let response = await rig.engine.respond(
            to: try request("GET", PhoneSyncComputeRoute.capabilities, token: token), connection: connection)
        XCTAssertEqual(response.status, 200)
        let json = try object(response)
        XCTAssertEqual(json["supportsStreaming"] as? Bool, true)
        XCTAssertEqual(json["supportsRemoteSession"] as? Bool, true)
        // Everything an iPhone already reads is still there, unchanged.
        for key in [
            "enabled", "macName", "macModel", "asrModel", "asrReady", "formatterReady", "repairReady", "llmModel",
            "llmRunning", "llmInstalled", "llmEnabled", "supportsAudioFormats", "busy",
        ] {
            XCTAssertNotNil(json[key], key)
        }
        XCTAssertEqual(json["supportsAudioFormats"] as? [String], ["m4a", "wav", "pcm16k"])
        XCTAssertEqual(json.count, 15)

        // `/v1/sync` carries the same object.
        let synced = try object(await rig.engine.respond(
            to: try request("POST", "/v1/sync", token: token, json: ["deviceId": "IPHONE-1", "since": 0]),
            connection: connection))
        let compute = try XCTUnwrap(synced["compute"] as? [String: Any])
        XCTAssertEqual(compute["supportsStreaming"] as? Bool, true)
        XCTAssertEqual(compute["supportsRemoteSession"] as? Bool, true)

        // Switched off, this Mac still says what it could do: the iPhone shows why it is not used.
        rig.app.config.phoneSyncComputeEnabled = false
        let off = try object(await rig.engine.respond(
            to: try request("GET", PhoneSyncComputeRoute.capabilities, token: token), connection: connection))
        XCTAssertEqual(off["enabled"] as? Bool, false)
        XCTAssertEqual(off["supportsStreaming"] as? Bool, true)

        // What a Mac from before sends still decodes, and says neither.
        let old = try JSONDecoder().decode(
            PhoneSyncComputeCapabilities.self,
            from: Data(
                #"{"enabled":true,"macName":"Old Mac","macModel":"Apple M2","asrModel":"Parakeet v3","asrReady":true,"formatterReady":true,"repairReady":true,"llmModel":null,"llmRunning":false,"llmInstalled":false,"llmEnabled":false,"supportsAudioFormats":["m4a","wav","pcm16k"],"busy":false}"#
                    .utf8))
        XCTAssertNil(old.supportsStreaming)
        XCTAssertNil(old.supportsRemoteSession)
        XCTAssertTrue(old.available)
        // And this Mac's reply decodes as the same type an iPhone uses.
        let mine = try JSONDecoder().decode(PhoneSyncComputeCapabilities.self, from: response.body)
        XCTAssertEqual(mine.supportsStreaming, true)
        XCTAssertEqual(mine.supportsRemoteSession, true)
        XCTAssertTrue(PhoneSyncComputeRoute.isWork(PhoneSyncComputeRoute.streamChunk))
        XCTAssertTrue(PhoneSyncComputeRoute.isWork(PhoneSyncComputeRoute.streamFinish))
        XCTAssertFalse(PhoneSyncComputeRoute.isWork(PhoneSyncComputeRoute.streamCancel))
    }

    // MARK: - 5. A dictation stream

    func testDictationStreamGathersPiecesAndFinishesThroughThePipeline() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        XCTAssertEqual(PhoneSyncComputeRoute.streamChunk, "/v1/compute/stream/chunk")
        XCTAssertEqual(PhoneSyncComputeRoute.streamFinish, "/v1/compute/stream/finish")
        XCTAssertEqual(PhoneSyncComputeRoute.streamCancel, "/v1/compute/stream/cancel")
        let session = UUID().uuidString
        rig.compute.with { $0.script = ["um ship", "um ship it on", "um ship it on thursday"] }

        // The first piece: a second of audio, added, and looked at since this Mac is idle.
        let one = pcm(seconds: 1)
        let first = try await chunk(rig, token: token, session: session, seq: 0, audio: one, isSpeech: true)
        XCTAssertEqual(first.status, 200, text(first))
        let firstJSON = try object(first)
        XCTAssertEqual(Set(firstJSON.keys), ["sessionId", "seq", "partialText", "acceptedBytes", "bufferedSeconds"])
        XCTAssertEqual(firstJSON["sessionId"] as? String, session)
        XCTAssertEqual(firstJSON["seq"] as? Int, 0)
        XCTAssertEqual(firstJSON["partialText"] as? String, "um ship")
        XCTAssertEqual(firstJSON["acceptedBytes"] as? Int, one.count)
        XCTAssertEqual(firstJSON["bufferedSeconds"] as? Double, 1)
        XCTAssertEqual(rig.engine.streams.count, 1)
        XCTAssertEqual(rig.engine.streams.bufferedSamples, 16_000)

        // The second: the preview reads the whole take so far, with the recognizer alone.
        let second = try object(try await chunk(rig, token: token, session: session, seq: 1, seconds: 1.5))
        XCTAssertEqual(second["seq"] as? Int, 1)
        XCTAssertEqual(second["partialText"] as? String, "um ship it on")
        XCTAssertEqual(second["bufferedSeconds"] as? Double, 2.5)
        let previews = rig.compute.with { $0.jobs }
        XCTAssertEqual(previews.map(\.samples.count), [16_000, 40_000])
        XCTAssertTrue(previews.allSatisfy { $0.options.recognizeOnly && !$0.options.wantsPolish }, "no LLM for a preview")

        // A sliver too short to be worth another look is added without one.
        let sliver = try object(try await chunk(rig, token: token, session: session, seq: 2, seconds: 0.1))
        XCTAssertEqual(sliver["partialText"] as? String, "um ship it on", "the last preview stands")
        XCTAssertEqual(sliver["bufferedSeconds"] as? Double, 2.6)
        XCTAssertEqual(rig.compute.with { $0.jobs.count }, 2)
        // And a piece the iPhone's voice detector found empty is added, and not looked at either.
        let quiet = try object(try await chunk(rig, token: token, session: session, seq: 3, seconds: 0.5, isSpeech: false))
        XCTAssertEqual(quiet["partialText"] as? String, "um ship it on")
        XCTAssertEqual(quiet["bufferedSeconds"] as? Double, 3.1)
        XCTAssertEqual(rig.compute.with { $0.jobs.count }, 2)
        XCTAssertTrue(rig.engine.computeJobs.isIdle, "a preview never keeps the slot")

        // finish: the stream is taken out, the whole take goes through the dictation pipeline
        // once, and the audio is gone.
        let finished = try await finish(rig, token: token, session: session)
        XCTAssertEqual(finished.status, 200, text(finished))
        let json = try object(finished)
        XCTAssertEqual(
            Set(json.keys),
            ["sessionId", "rawText", "polishedText", "modelUsed", "elapsedMs", "audioSeconds", "polishApplied"])
        XCTAssertEqual(json["sessionId"] as? String, session)
        XCTAssertEqual(json["rawText"] as? String, "um ship it on thursday")
        XCTAssertEqual(json["polishedText"] as? String, "Ship it on Thursday.")
        XCTAssertEqual(json["modelUsed"] as? String, "Parakeet v3 + Gemma 4 E2B (MLX)")
        XCTAssertEqual(json["polishApplied"] as? Bool, true)
        XCTAssertEqual(json["audioSeconds"] as? Double, 3.1)
        XCTAssertNotNil(json["elapsedMs"] as? Int)
        let job = try XCTUnwrap(rig.compute.with { $0.jobs.last })
        XCTAssertEqual(job.samples.count, 49_600, "every piece, in order, and nothing else")
        XCTAssertFalse(job.options.recognizeOnly)
        XCTAssertTrue(job.options.wantsPolish, "the whole pipeline unless asked otherwise")
        XCTAssertNil(job.language)
        XCTAssertEqual(rig.engine.streams.count, 0, "the stream is gone")
        XCTAssertEqual(rig.engine.streams.bufferedSamples, 0, "and so is its audio")
        XCTAssertTrue(rig.engine.computeJobs.isIdle)

        // It is finished once. Asked again, or sent another piece under that name, it is a new story.
        let twice = try await finish(rig, token: token, session: session)
        XCTAssertEqual(twice.status, 404)
        XCTAssertEqual(try code(twice), "unknown_session")
        try await equal(try code(try await finish(rig, token: token, session: "never-started")), "unknown_session")

        // applyPolish false: the recognizer's words as they are, and a language tag is passed on.
        rig.compute.with { $0.script = [] }
        _ = try await chunk(rig, token: token, session: "RAW", seq: 0, isSpeech: false)
        let raw = try object(try await finish(rig, token: token, session: "RAW", ["applyPolish": false, "language": "pt-BR"]))
        XCTAssertEqual(raw["rawText"] as? String, "um ship it on thursday")
        XCTAssertEqual(raw["polishedText"] as? String, "um ship it on thursday")
        XCTAssertEqual(raw["modelUsed"] as? String, "Parakeet v3")
        XCTAssertEqual(raw["polishApplied"] as? Bool, false)
        let rawJob = try XCTUnwrap(rig.compute.with { $0.jobs.last })
        XCTAssertTrue(rawJob.options.recognizeOnly)
        XCTAssertEqual(rawJob.language, "pt-BR")

        // A stream nobody said anything into finishes as an empty take, without the recognizer.
        let before = rig.compute.with { $0.jobs.count }
        _ = try await chunk(rig, token: token, session: "TINY", seq: 0, seconds: 0.02, isSpeech: false)
        let empty = try object(try await finish(rig, token: token, session: "TINY"))
        XCTAssertEqual(empty["rawText"] as? String, "")
        XCTAssertEqual(empty["polishedText"] as? String, "")
        XCTAssertEqual(empty["polishApplied"] as? Bool, false)
        XCTAssertEqual(rig.compute.with { $0.jobs.count }, before)
        XCTAssertEqual(rig.engine.streams.count, 0)

        // A language that is not a tag is refused before the stream is touched.
        _ = try await chunk(rig, token: token, session: "LANG", seq: 0, isSpeech: false)
        for bad in ["e", "en_US", "english please", String(repeating: "a", count: 36), "en;rm"] {
            let refused = try await finish(rig, token: token, session: "LANG", ["language": bad])
            XCTAssertEqual(refused.status, 400, bad)
            XCTAssertEqual(try code(refused), "invalid_request", bad)
        }
        XCTAssertEqual(rig.engine.streams.count, 1, "refused, so the stream is still there to finish")
        try await equal(try await finish(rig, token: token, session: "LANG", ["language": "en"]).status, 200)
        XCTAssertEqual(rig.engine.streams.count, 0)
    }

    func testAPieceSentTwiceIsAcknowledgedAndIgnored() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        rig.compute.with { $0.script = ["one", "one two"] }

        let first = try object(try await chunk(rig, token: token, seq: 4))
        XCTAssertEqual(first["partialText"] as? String, "one")
        XCTAssertNil(first["duplicate"], "left out unless it is one")
        // The reply was lost and the iPhone sends the piece again: acknowledged as it was, and
        // not added twice, decoded twice or looked at twice.
        for _ in 0..<3 {
            let again = try await chunk(rig, token: token, seq: 4)
            XCTAssertEqual(again.status, 200)
            let json = try object(again)
            XCTAssertEqual(
                Set(json.keys), ["sessionId", "seq", "partialText", "acceptedBytes", "bufferedSeconds", "duplicate"])
            XCTAssertEqual(json["duplicate"] as? Bool, true)
            XCTAssertEqual(json["acceptedBytes"] as? Int, 0)
            XCTAssertEqual(json["bufferedSeconds"] as? Double, 1)
            XCTAssertEqual(json["partialText"] as? String, "one")
            XCTAssertEqual(json["seq"] as? Int, 4)
        }
        XCTAssertEqual(rig.engine.streams.bufferedSamples, 16_000)
        XCTAssertEqual(rig.compute.with { $0.jobs.count }, 1)
        // One it can no longer read is acknowledged all the same: it already has that piece.
        let unreadable = try await chunk(rig, token: token, seq: 4, audio: Data([1, 2, 3]))
        XCTAssertEqual(try object(unreadable)["duplicate"] as? Bool, true)

        // The count only goes up. A gap is fine; an older number is a piece already taken.
        let next = try object(try await chunk(rig, token: token, seq: 9))
        XCTAssertEqual(next["bufferedSeconds"] as? Double, 2)
        XCTAssertEqual(next["partialText"] as? String, "one two")
        for old in [0, 3, 4, 8, 9] {
            let stale = try object(try await chunk(rig, token: token, seq: old))
            XCTAssertEqual(stale["duplicate"] as? Bool, true, "\(old)")
            XCTAssertEqual(stale["bufferedSeconds"] as? Double, 2, "\(old)")
        }
        XCTAssertEqual(rig.engine.streams.state(of: key())?.lastSeq, 9)
        XCTAssertEqual(rig.engine.streams.bufferedSamples, 32_000)

        // The whole take is what was added once.
        _ = try await finish(rig, token: token)
        XCTAssertEqual(rig.compute.with { $0.jobs.last?.samples.count }, 32_000)

        // Ambient: the last piece sent again hears what it said, and is not recognized again.
        rig.compute.with { state in
            state.jobs = []
            state.script = ["good morning everyone", "let's begin"]
        }
        let said = try object(try await chunk(rig, token: token, session: "AMB", seq: 0, mode: "ambient"))
        XCTAssertEqual(said["text"] as? String, "good morning everyone")
        let resent = try object(try await chunk(rig, token: token, session: "AMB", seq: 0, mode: "ambient"))
        XCTAssertEqual(resent["text"] as? String, "good morning everyone")
        XCTAssertEqual(resent["durationSeconds"] as? Double, 1)
        XCTAssertEqual(resent["duplicate"] as? Bool, true)
        XCTAssertEqual(rig.compute.with { $0.jobs.count }, 1)
        _ = try await chunk(rig, token: token, session: "AMB", seq: 1, mode: "ambient")
        // An older one was answered long ago: acknowledged, with nothing to say.
        let older = try object(try await chunk(rig, token: token, session: "AMB", seq: 0, mode: "ambient"))
        XCTAssertEqual(older["duplicate"] as? Bool, true)
        XCTAssertEqual(older["text"] as? String, "")
        XCTAssertEqual(rig.compute.with { $0.jobs.count }, 2)
    }

    func testCancelDropsTheStreamAndStopsItsWork() async throws {
        let rig = makeRig()
        let token = try await pair(rig)

        // A dictation with three seconds in it.
        for seq in 0..<3 { _ = try await chunk(rig, token: token, seq: seq, isSpeech: false) }
        XCTAssertEqual(rig.engine.streams.bufferedSamples, 48_000)
        let cancelled = try await cancel(rig, token: token)
        XCTAssertEqual(cancelled.status, 200)
        XCTAssertEqual(try object(cancelled) as NSDictionary, ["sessionId": "S-1", "cancelled": true])
        XCTAssertEqual(rig.engine.streams.count, 0)
        XCTAssertEqual(rig.engine.streams.bufferedSamples, 0)
        // Nothing is left to finish, and cancelling again finds nothing.
        try await equal(try code(try await finish(rig, token: token)), "unknown_session")
        try await equal(try object(try await cancel(rig, token: token))["cancelled"] as? Bool, false)
        try await equal(try object(try await cancel(rig, token: token, session: "never-started"))["cancelled"] as? Bool, false)
        XCTAssertTrue(rig.compute.with { $0.jobs.isEmpty }, "none of it was ever recognized")

        // The same name afterwards is a new stream, with nothing of the old one in it.
        let fresh = try object(try await chunk(rig, token: token, seq: 0, isSpeech: false))
        XCTAssertEqual(fresh["bufferedSeconds"] as? Double, 1)
        XCTAssertNil(fresh["duplicate"])
        _ = try await cancel(rig, token: token)

        // Cancelled while an Ambient piece is with the recognizer: the work is stopped, the
        // piece's request is told the stream is gone, and the slot comes back.
        rig.compute.with { $0.delay = 5 }
        async let recognizing = chunk(rig, token: token, session: "AMB", seq: 0, mode: "ambient")
        try await waitFor("the piece is with the recognizer") { rig.compute.with { $0.jobs.count } == 1 }
        XCTAssertEqual(rig.engine.computeJobs.current, .transcribe)
        let asked = Date()
        try await equal(try object(try await cancel(rig, token: token, session: "AMB"))["cancelled"] as? Bool, true)
        let dropped = try await recognizing
        XCTAssertLessThan(Date().timeIntervalSince(asked), 2, "stopped at once, not five seconds later")
        XCTAssertEqual(dropped.status, 409)
        XCTAssertEqual(try code(dropped), "cancelled")
        try await waitFor("the slot came back") { rig.engine.computeJobs.isIdle }
        try await waitFor("the recognizer was really stopped") { rig.compute.with { $0.cancellations } == 1 }
        XCTAssertEqual(rig.engine.streams.count, 0)

        // Cancelled while its preview runs: the piece went with the rest of the stream.
        async let previewing = chunk(rig, token: token, session: "DICT", seq: 0)
        try await waitFor("the preview is running") { rig.compute.with { $0.jobs.count } == 2 }
        _ = try await cancel(rig, token: token, session: "DICT")
        let lost = try await previewing
        XCTAssertEqual(lost.status, 409)
        XCTAssertEqual(try code(lost), "cancelled")
        XCTAssertEqual(rig.engine.streams.count, 0)
        XCTAssertEqual(rig.engine.streams.bufferedSamples, 0)
        try await waitFor("the slot came back") { rig.engine.computeJobs.isIdle }

        // Cancelled while it is being finished: the take is dropped, and its place is free.
        rig.compute.with { $0.delay = 0 }
        _ = try await chunk(rig, token: token, session: "LATE", seq: 0, isSpeech: false)
        rig.compute.with { $0.delay = 5 }
        async let finishing = finish(rig, token: token, session: "LATE")
        try await waitFor("the take is with the recognizer") { rig.engine.computeJobs.current == .transcribe }
        XCTAssertEqual(rig.engine.streams.count, 1, "being finished, it still has its place")
        try await equal(try object(try await cancel(rig, token: token, session: "LATE"))["cancelled"] as? Bool, true)
        let abandoned = try await finishing
        XCTAssertEqual(abandoned.status, 409)
        XCTAssertEqual(try code(abandoned), "cancelled")
        try await waitFor("everything was let go of") { rig.engine.computeJobs.isIdle && rig.engine.streams.count == 0 }

        // A stream belongs to the iPhone that started it: another paired iPhone that knows its
        // name can neither add to it, finish it nor cancel it.
        rig.compute.with { $0.delay = 0 }
        let other = try await pair(rig, deviceId: "IPHONE-2", name: "Maya’s iPhone")
        _ = try await chunk(rig, token: token, session: "MINE", seq: 0, isSpeech: false)
        try await equal(try object(try await cancel(rig, token: other, session: "MINE"))["cancelled"] as? Bool, false)
        try await equal(try code(try await finish(rig, token: other, session: "MINE")), "unknown_session")
        XCTAssertEqual(rig.engine.streams.state(of: key("MINE"))?.bufferedSamples, 16_000, "untouched")
        let theirs = try object(try await chunk(rig, token: other, session: "MINE", seq: 0, isSpeech: false))
        XCTAssertEqual(theirs["bufferedSeconds"] as? Double, 1, "a stream of its own under the same name")
        XCTAssertEqual(rig.engine.streams.count, 2)
        XCTAssertEqual(rig.engine.streams.state(of: key("MINE", device: "IPHONE-2"))?.bufferedSamples, 16_000)
        try await equal(try await finish(rig, token: token, session: "MINE").status, 200)
        XCTAssertEqual(rig.compute.with { $0.jobs.last?.samples.count }, 16_000, "only what its own iPhone sent")
    }

    // MARK: - 6. Ambient and meeting streams

    func testAmbientAndMeetingPiecesAreRecognizedAsTheyComeAndNeverKept() async throws {
        let rig = makeRig()
        let token = try await pair(rig)

        for mode in ["ambient", "meeting"] {
            let session = "LONG-\(mode)"
            rig.compute.with { state in
                state.jobs = []
                state.script = (0..<40).map { "utterance number \($0)" }
            }
            // Forty stretches of speech, as an hour of a meeting sends them.
            for seq in 0..<40 {
                let piece = try await chunk(rig, token: token, session: session, seq: seq, mode: mode, seconds: 1.5, isSpeech: true)
                XCTAssertEqual(piece.status, 200, text(piece))
                let json = try object(piece)
                XCTAssertEqual(Set(json.keys), ["sessionId", "seq", "text", "durationSeconds", "elapsedMs"], mode)
                XCTAssertEqual(json["sessionId"] as? String, session)
                XCTAssertEqual(json["seq"] as? Int, seq)
                XCTAssertEqual(json["text"] as? String, "utterance number \(seq)")
                XCTAssertEqual(json["durationSeconds"] as? Double, 1.5)
                XCTAssertNotNil(json["elapsedMs"] as? Int)
                // Recognized and dropped: however long this goes on, no audio gathers here.
                XCTAssertEqual(rig.engine.streams.bufferedSamples, 0, "\(mode) \(seq)")
                XCTAssertEqual(rig.engine.streams.state(of: key(session))?.bufferedSamples, 0)
                XCTAssertEqual(rig.engine.streams.count, 1)
                XCTAssertTrue(rig.engine.computeJobs.isIdle)
            }
            let jobs = rig.compute.with { $0.jobs }
            XCTAssertEqual(jobs.count, 40)
            XCTAssertTrue(jobs.allSatisfy { $0.samples.count == 24_000 }, "each piece alone, never with the last")
            XCTAssertTrue(
                jobs.allSatisfy { $0.options.recognizeOnly && !$0.options.wantsPolish },
                "what was said, as it was said: no formatter and no LLM for a conversation")

            // A stretch nobody spoke in is not shown to the recognizer at all.
            let silence = try object(try await chunk(rig, token: token, session: session, seq: 40, mode: mode, isSpeech: false))
            XCTAssertEqual(silence["text"] as? String, "")
            XCTAssertEqual(silence["durationSeconds"] as? Double, 1)
            XCTAssertEqual(rig.compute.with { $0.jobs.count }, 40)

            // finish: nothing is left to recognize, and the stream is gone.
            let finished = try await finish(rig, token: token, session: session, mode: mode)
            XCTAssertEqual(finished.status, 200, text(finished))
            let done = try object(finished)
            XCTAssertEqual(done["rawText"] as? String, "")
            XCTAssertEqual(done["polishedText"] as? String, "")
            XCTAssertEqual(done["audioSeconds"] as? Double, 0)
            XCTAssertEqual(rig.compute.with { $0.jobs.count }, 40)
            XCTAssertEqual(rig.engine.streams.count, 0)
        }

        // A piece is at most thirty seconds, and is measured before it is recognized.
        XCTAssertEqual(PhoneSyncProtocol.maxStreamChunkSeconds, 30)
        rig.compute.with { $0.jobs = [] }
        let long = try await chunk(rig, token: token, session: "LONG", seq: 0, mode: "ambient", seconds: 30.5)
        XCTAssertEqual(long.status, 400)
        XCTAssertEqual(try code(long), "audio_too_long")
        let exact = try await chunk(rig, token: token, session: "LONG", seq: 0, mode: "ambient", seconds: 30)
        XCTAssertEqual(exact.status, 200, text(exact))
        XCTAssertEqual(rig.compute.with { $0.jobs.map(\.samples.count) }, [480_000])
        XCTAssertEqual(rig.engine.streams.bufferedSamples, 0)

        // The recognizer failing is this Mac's problem, said without a word of what it was given.
        struct Secret: LocalizedError {
            var errorDescription: String? { "the beta ships Thursday" }
        }
        rig.compute.with { $0.error = Secret() }
        let failed = try await chunk(rig, token: token, session: "LONG", seq: 1, mode: "ambient")
        XCTAssertEqual(failed.status, 500)
        XCTAssertEqual(try code(failed), "failed")
        XCTAssertFalse(text(failed).contains("Thursday"))
        XCTAssertTrue(rig.engine.computeJobs.isIdle)
        // The piece was not counted, so the iPhone may send it again.
        rig.compute.with { $0.error = nil }
        try await equal(try await chunk(rig, token: token, session: "LONG", seq: 1, mode: "ambient").status, 200)
    }

    // MARK: - 7. The switch, the limits, and time

    func testStreamsNeedComputeOffloadSwitchedOn() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        _ = try await chunk(rig, token: token, session: "A", seq: 0, isSpeech: false)
        _ = try await chunk(rig, token: token, session: "B", seq: 0, mode: "meeting", isSpeech: false)
        XCTAssertEqual(rig.engine.streams.count, 2)

        // "Allow iPhone compute offload" is switched off.
        rig.app.config.phoneSyncComputeEnabled = false
        let piece = try await chunk(rig, token: token, session: "A", seq: 1)
        XCTAssertEqual(piece.status, 503)
        XCTAssertEqual(
            try object(piece) as? [String: String],
            ["error": "Compute offload is disabled on this Mac", "code": "disabled"])
        // And what this Mac was holding for iPhones went with it.
        XCTAssertEqual(rig.engine.streams.count, 0)
        XCTAssertEqual(rig.engine.streams.bufferedSamples, 0)
        let end = try await finish(rig, token: token, session: "A")
        XCTAssertEqual(end.status, 503)
        XCTAssertEqual(try code(end), "disabled")
        for mode in ["dictation", "ambient", "meeting"] {
            let refused = try await chunk(rig, token: token, session: "NEW-\(mode)", seq: 0, mode: mode)
            XCTAssertEqual(refused.status, 503, mode)
            XCTAssertEqual(try code(refused), "disabled", mode)
        }
        XCTAssertEqual(rig.engine.streams.count, 0)
        XCTAssertTrue(rig.compute.with { $0.jobs.isEmpty })
        // Letting go of audio is never refused.
        try await equal(try await cancel(rig, token: token, session: "A").status, 200)
        // Switched off says so before it says anything about the request.
        let malformed = await rig.engine.respond(
            to: try request("POST", PhoneSyncComputeRoute.streamChunk, token: token, json: ["nope": 1]),
            connection: connection)
        XCTAssertEqual(try code(malformed), "disabled")

        // Switched off while a stream is being finished: the next request drops that too.
        rig.app.config.phoneSyncComputeEnabled = true
        _ = try await chunk(rig, token: token, session: "C", seq: 0, isSpeech: false)
        rig.compute.with { $0.delay = 5 }
        async let finishing = finish(rig, token: token, session: "C")
        try await waitFor("the take is with the recognizer") { rig.engine.computeJobs.current == .transcribe }
        rig.app.config.phoneSyncComputeEnabled = false
        try await equal(try code(try await chunk(rig, token: token, session: "D", seq: 0)), "disabled")
        let stopped = try await finishing
        XCTAssertEqual(stopped.status, 409)
        try await waitFor("everything was let go of") { rig.engine.computeJobs.isIdle && rig.engine.streams.count == 0 }
        rig.compute.with { $0.delay = 0 }
        rig.app.config.phoneSyncComputeEnabled = true

        // The speech model is not loaded: said at the first piece, so the iPhone goes elsewhere
        // before it has sent a whole take here.
        rig.compute.with { $0.ready = false }
        for mode in ["dictation", "ambient"] {
            let loading = try await chunk(rig, token: token, session: "E-\(mode)", seq: 0, mode: mode)
            XCTAssertEqual(loading.status, 503, mode)
            XCTAssertEqual(try code(loading), "unavailable", mode)
        }
        XCTAssertEqual(rig.engine.streams.count, 0)
    }

    func testOnlyTwoStreamsAreHeldAndIdleOnesAreDropped() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let other = try await pair(rig, deviceId: "IPHONE-2", name: "Maya’s iPhone")
        XCTAssertEqual(PhoneSyncProtocol.maxStreamSessions, 2)
        XCTAssertEqual(PhoneSyncProtocol.streamIdleTimeout, 45)
        XCTAssertEqual(PhoneSyncProtocol.maxStreamDictationSeconds, 60)
        XCTAssertEqual(PhoneSyncProtocol.maxStreamChunkBodyBytes, 2 * 1024 * 1024)
        XCTAssertLessThanOrEqual(
            PhoneSyncProtocol.maxStreamChunkBodyBytes, PhoneSyncProtocol.maxBodyBytes,
            "a piece is never a large upload, so it never needs the one place those have")

        // Two streams, from whichever iPhones. A third is turned away, and costs this Mac nothing.
        try await equal(try await chunk(rig, token: token, session: "A", seq: 0, isSpeech: false).status, 200)
        try await equal(try await chunk(rig, token: other, session: "B", seq: 0, mode: "meeting", isSpeech: false).status, 200)
        for (who, name, mode) in [(token, "C", "dictation"), (other, "C", "ambient"), (token, "D", "meeting")] {
            let third = try await chunk(rig, token: who, session: name, seq: 0, mode: mode)
            XCTAssertEqual(third.status, 503, "\(name) \(mode)")
            XCTAssertEqual(
                try object(third) as? [String: String],
                ["error": "This Mac is already taking 2 streams", "code": "busy"])
        }
        XCTAssertEqual(rig.engine.streams.count, 2)
        XCTAssertTrue(rig.compute.with { $0.jobs.isEmpty }, "a third stream is not even recognized")
        // The two that are held carry on.
        try await equal(try await chunk(rig, token: token, session: "A", seq: 1, isSpeech: false).status, 200)
        // One ends, and there is room again.
        _ = try await cancel(rig, token: other, session: "B")
        try await equal(try await chunk(rig, token: token, session: "C", seq: 0, isSpeech: false).status, 200)
        XCTAssertEqual(rig.engine.streams.count, 2)

        // A stream being finished keeps its place until its audio is let go of.
        rig.compute.with { $0.delay = 5 }
        async let finishing = finish(rig, token: token, session: "C")
        try await waitFor("the take is with the recognizer") { rig.engine.computeJobs.current == .transcribe }
        XCTAssertEqual(rig.engine.streams.count, 2)
        try await equal(try code(try await chunk(rig, token: other, session: "E", seq: 0, isSpeech: false)), "busy")
        rig.engine.interactiveDictationBegan()
        let preempted = try await finishing
        XCTAssertEqual(preempted.status, 503)
        try await waitFor("its place came back") { rig.engine.streams.count == 1 }
        rig.compute.with { $0.delay = 0 }

        // A dictation holds a minute and no more. What does not fit is refused whole; what is
        // there stays, to be finished.
        _ = try await cancel(rig, token: token, session: "A")
        for seq in 0..<2 {
            try await equal(try await chunk(rig, token: token, session: "MINUTE", seq: seq, seconds: 29, isSpeech: false).status, 200)
        }
        let over = try await chunk(rig, token: token, session: "MINUTE", seq: 2, seconds: 2.5, isSpeech: false)
        XCTAssertEqual(over.status, 400)
        XCTAssertEqual(
            try object(over) as? [String: String],
            ["error": "A dictation stream holds at most 60 seconds", "code": "audio_too_long"])
        XCTAssertEqual(rig.engine.streams.state(of: key("MINUTE"))?.bufferedSamples, 58 * 16_000)
        XCTAssertEqual(rig.engine.streams.state(of: key("MINUTE"))?.lastSeq, 1, "the refused piece was not counted")
        let fits = try object(try await chunk(rig, token: token, session: "MINUTE", seq: 2, seconds: 2, isSpeech: false))
        XCTAssertEqual(fits["bufferedSeconds"] as? Double, 60)
        try await equal(try code(try await chunk(rig, token: token, session: "MINUTE", seq: 3, seconds: 0.5, isSpeech: false)), "audio_too_long")
        XCTAssertEqual(rig.engine.streams.bufferedSamples, 60 * 16_000)
        // So everything iPhones can have this Mac hold is two minutes of audio: under 8 MB.
        XCTAssertLessThanOrEqual(
            PhoneSyncProtocol.maxStreamSessions * Int(PhoneSyncProtocol.maxStreamDictationSeconds) * 16_000
                * MemoryLayout<Float>.size, 8 * 1024 * 1024)
        _ = try await cancel(rig, token: token, session: "MINUTE")
        XCTAssertEqual(rig.engine.streams.count, 0)

        // Time. Two streams, and their iPhones walk away.
        _ = try await chunk(rig, token: token, session: "IDLE-1", seq: 0, isSpeech: false)
        rig.clock.advance(20)
        _ = try await chunk(rig, token: other, session: "IDLE-2", seq: 0, isSpeech: false)
        rig.clock.advance(24.9)
        XCTAssertEqual(rig.engine.streams.evictExpired(), 0, "44.9 seconds is not 45")
        XCTAssertEqual(rig.engine.streams.count, 2)
        rig.clock.advance(0.2)
        XCTAssertEqual(rig.engine.streams.evictExpired(), 1, "the first has been idle 45 seconds")
        XCTAssertEqual(rig.engine.streams.count, 1)
        XCTAssertNil(rig.engine.streams.state(of: key("IDLE-1")))
        XCTAssertEqual(rig.engine.streams.bufferedSamples, 16_000, "its audio went with it")
        try await equal(try code(try await finish(rig, token: token, session: "IDLE-1")), "unknown_session")

        // A piece is what keeps a stream: each one starts the 45 seconds again.
        try await equal(try await chunk(rig, token: other, session: "IDLE-2", seq: 1, isSpeech: false).status, 200)
        for seq in 2...5 {
            rig.clock.advance(40)
            try await equal(try await chunk(rig, token: other, session: "IDLE-2", seq: seq, isSpeech: false).status, 200)
        }
        XCTAssertEqual(
            rig.engine.streams.state(of: key("IDLE-2", device: "IPHONE-2"))?.bufferedSamples, 6 * 16_000,
            "nearly three minutes old, and never 45 seconds idle")

        // An idle stream never keeps a new one out: it is dropped the moment its place is wanted.
        _ = try await chunk(rig, token: token, session: "IDLE-3", seq: 0, isSpeech: false)
        XCTAssertEqual(rig.engine.streams.count, 2)
        rig.clock.advance(46)
        let newcomer = try await chunk(rig, token: token, session: "NEW", seq: 0, isSpeech: false)
        XCTAssertEqual(newcomer.status, 200)
        XCTAssertEqual(rig.engine.streams.count, 1, "both idle ones went; only the new one is held")
        XCTAssertEqual(rig.engine.streams.bufferedSamples, 16_000)
        // Finishing a stream that was dropped finds nothing: its audio is not coming back.
        try await equal(try code(try await finish(rig, token: other, session: "IDLE-2")), "unknown_session")
    }

    func testAnIdleStreamIsDroppedWithoutAnyoneAsking() async throws {
        // No request, no poll: one look, scheduled when the stream began.
        let store = PhoneSyncStreamStore(idleTimeout: 0.2)
        let name = key("ABANDONED")
        guard case .stream(let ticket) = store.open(name, mode: .dictation) else { return XCTFail("not opened") }
        guard case .added = store.append(name, token: ticket.token, seq: 0, samples: [Float](repeating: 0.25, count: 16_000))
        else { return XCTFail("not added") }
        store.close(name, token: ticket.token)
        XCTAssertEqual(store.count, 1)
        XCTAssertEqual(store.bufferedSamples, 16_000)
        try await waitFor("the stream was dropped by itself", seconds: 5) { store.count == 0 }
        XCTAssertEqual(store.bufferedSamples, 0)
        XCTAssertNil(store.state(of: name))
    }

    func testTheStreamStoreKeepsAudioInOnePlace() throws {
        let clock = Clock(t0)
        let store = PhoneSyncStreamStore(now: { clock.now }, maxSessions: 2, idleTimeout: 45, maxSeconds: 2)
        let a = key("A")
        let second = [Float](repeating: 0.5, count: 16_000)

        // A stream exists from the first piece it took. One whose first piece was refused is not kept.
        guard case .stream(let refused) = store.open(a, mode: .dictation) else { return XCTFail("not opened") }
        XCTAssertEqual(store.count, 1)
        store.close(a, token: refused.token)
        XCTAssertEqual(store.count, 0, "nothing accepted, nothing held")

        guard case .stream(let ticket) = store.open(a, mode: .dictation) else { return XCTFail("not opened") }
        XCTAssertNotEqual(ticket.token, refused.token, "a new stream under the old name")
        XCTAssertEqual(store.append(a, token: refused.token, seq: 0, samples: second), .gone, "the old one is gone")
        guard case .added(let state, let due) = store.append(a, token: ticket.token, seq: 0, samples: second) else {
            return XCTFail("not added")
        }
        XCTAssertEqual(state.bufferedSamples, 16_000)
        XCTAssertTrue(due, "a second of new audio is worth a look")
        XCTAssertEqual(store.append(a, token: ticket.token, seq: 0, samples: second), .duplicate(state))
        guard case .added(_, let dueAgain) = store.append(a, token: ticket.token, seq: 1, samples: second) else {
            return XCTFail("not added")
        }
        XCTAssertTrue(dueAgain)
        XCTAssertEqual(store.append(a, token: ticket.token, seq: 2, samples: [0.1]), .tooLong, "two seconds is all it holds")
        XCTAssertEqual(store.bufferedSamples, 32_000)

        // A preview reads a copy of its own, and only the newest preview is kept.
        let copy = try XCTUnwrap(store.previewAudio(a, token: ticket.token))
        XCTAssertEqual(copy.count, 32_000)
        XCTAssertNil(store.previewAudio(a, token: refused.token))
        XCTAssertTrue(store.setPartial(a, token: ticket.token, text: "newer", coveredSamples: 32_000))
        XCTAssertFalse(store.setPartial(a, token: ticket.token, text: "older", coveredSamples: 16_000))
        XCTAssertEqual(store.state(of: a)?.partialText, "newer")

        // Another kind of stream under the same name is not the same stream.
        guard case .wrongMode = store.open(a, mode: .ambient) else { return XCTFail("mode not checked") }
        guard case .wrongMode = store.take(a, mode: .meeting) else { return XCTFail("mode not checked") }
        XCTAssertEqual(store.bufferedSamples, 32_000, "and asking changed nothing")

        // A request working on a stream keeps it from being dropped as idle.
        clock.advance(100)
        XCTAssertEqual(store.evictExpired(), 0, "its request is still at work")
        store.close(a, token: ticket.token)
        XCTAssertEqual(store.evictExpired(), 0, "and it was touched when that request ended")
        clock.advance(44)
        guard case .stream(let working) = store.open(a, mode: .dictation) else { return XCTFail("not reopened") }
        XCTAssertEqual(working.token, ticket.token, "touched in time, so it is the same stream")
        XCTAssertEqual(working.state.lastSeq, 1)
        store.close(a, token: working.token)

        // take: the audio moves out whole, and the stream keeps its place until it is done.
        let job = UUID()
        XCTAssertTrue(store.beginWork(a, token: ticket.token, job: job))
        guard case .stream(let samples, let running) = store.take(a, mode: .dictation) else { return XCTFail("not taken") }
        XCTAssertEqual(samples.count, 32_000)
        XCTAssertEqual(running, job, "the work it had under way, for the caller to stop")
        XCTAssertEqual(store.bufferedSamples, 0)
        XCTAssertEqual(store.count, 1)
        XCTAssertNil(store.state(of: a))
        XCTAssertEqual(store.append(a, token: ticket.token, seq: 5, samples: second), .gone, "a late piece finds no stream")
        guard case .missing = store.take(a, mode: .dictation) else { return XCTFail("taken twice") }
        guard case .full = store.open(a, mode: .dictation) else { return XCTFail("reopened while being finished") }
        let finisher = UUID()
        XCTAssertTrue(store.setFinishJob(a, job: finisher))
        let found = store.cancel(a)
        XCTAssertTrue(found.found)
        XCTAssertEqual(found.job, finisher)
        XCTAssertTrue(store.finishWasCancelled(a))
        XCTAssertFalse(store.setFinishJob(a, job: UUID()), "cancelled, so no job is to start for it")
        store.finished(a)
        XCTAssertEqual(store.count, 0)
        XCTAssertFalse(store.finishWasCancelled(a))

        // purge drops everything and hands back the work to stop.
        let b = key("B")
        guard case .stream(let first) = store.open(a, mode: .ambient), case .stream(let other) = store.open(b, mode: .dictation)
        else { return XCTFail("not opened") }
        XCTAssertTrue(store.record(a, token: first.token, seq: 0, reply: .init(text: "hello", seconds: 1)))
        _ = store.append(b, token: other.token, seq: 0, samples: second)
        let ambientJob = UUID()
        XCTAssertTrue(store.beginWork(a, token: first.token, job: ambientJob))
        XCTAssertEqual(store.purge(), [ambientJob])
        XCTAssertEqual(store.count, 0)
        XCTAssertEqual(store.bufferedSamples, 0)
        XCTAssertFalse(store.record(a, token: first.token, seq: 1, reply: .init(text: "late", seconds: 1)))
        XCTAssertFalse(store.beginWork(b, token: other.token, job: UUID()))

        // The audio of a stream being finished is in one holder, taken once.
        let audio = PhoneSyncStreamAudio(second)
        XCTAssertEqual(audio.count, 16_000)
        XCTAssertEqual(audio.take()?.count, 16_000)
        XCTAssertNil(audio.take(), "taken, so nothing else has it")
        let unused = PhoneSyncStreamAudio(second)
        unused.discard()
        XCTAssertNil(unused.take(), "never taken, so it was let go of")
    }

    // MARK: - 8. A dictation on this Mac comes first

    func testADictationOnThisMacAlwaysComesFirst() async throws {
        let rig = makeRig()
        let token = try await pair(rig)

        // This Mac is dictating. A dictation's piece is still taken, since adding it needs
        // neither the recognizer nor the LLM, but nothing is looked at.
        rig.compute.with { $0.dictating = true }
        for seq in 0..<3 {
            let piece = try await chunk(rig, token: token, session: "DICT", seq: seq, isSpeech: true)
            XCTAssertEqual(piece.status, 200)
            let json = try object(piece)
            XCTAssertEqual(json["partialText"] as? String, "", "no preview while this Mac dictates")
            XCTAssertEqual(json["bufferedSeconds"] as? Double, Double(seq + 1))
        }
        XCTAssertTrue(rig.compute.with { $0.jobs.isEmpty }, "the recognizer was never asked")
        XCTAssertTrue(rig.engine.computeJobs.isIdle)

        // An Ambient or meeting piece needs the recognizer now: `busy`, nothing kept, and the
        // same piece is taken when it is sent again later.
        for mode in ["ambient", "meeting"] {
            let piece = try await chunk(rig, token: token, session: "LIVE", seq: 0, mode: mode)
            XCTAssertEqual(piece.status, 503, mode)
            XCTAssertEqual(try object(piece) as? [String: String], ["error": "Mac is busy dictating", "code": "busy"], mode)
        }
        XCTAssertEqual(rig.engine.streams.count, 1, "only the dictation: a refused piece starts no stream")
        XCTAssertEqual(rig.engine.streams.bufferedSamples, 48_000)
        XCTAssertTrue(rig.compute.with { $0.jobs.isEmpty })

        // finish while this Mac still dictates: `busy`, and the take is dropped, not kept waiting.
        let declined = try await finish(rig, token: token, session: "DICT")
        XCTAssertEqual(declined.status, 503)
        XCTAssertEqual(try code(declined), "busy")
        XCTAssertEqual(rig.engine.streams.count, 0)
        XCTAssertEqual(rig.engine.streams.bufferedSamples, 0)
        XCTAssertTrue(rig.compute.with { $0.jobs.isEmpty })

        // The dictation ends, and the refused piece goes through under the number it had.
        rig.compute.with { $0.dictating = false }
        let retried = try object(try await chunk(rig, token: token, session: "LIVE", seq: 0, mode: "meeting"))
        XCTAssertEqual(retried["text"] as? String, "um ship it on thursday")
        XCTAssertNil(retried["duplicate"])
        _ = try await cancel(rig, token: token, session: "LIVE")

        // A dictation starts on this Mac while an Ambient piece is with the recognizer: the
        // piece is stopped and answered at once.
        rig.compute.with { state in
            state.jobs = []
            state.delay = 5
        }
        async let recognizing = chunk(rig, token: token, session: "LIVE", seq: 0, mode: "ambient")
        try await waitFor("the piece is with the recognizer") { rig.compute.with { $0.jobs.count } == 1 }
        var began = Date()
        rig.engine.interactiveDictationBegan()
        let interrupted = try await recognizing
        XCTAssertLessThan(Date().timeIntervalSince(began), 2, "at once, not five seconds later")
        XCTAssertEqual(interrupted.status, 503)
        XCTAssertEqual(try code(interrupted), "busy")
        try await waitFor("the slot came back") { rig.engine.computeJobs.isIdle }
        XCTAssertEqual(rig.engine.streams.count, 0, "its first piece was refused, so there is no stream")

        // While a preview is running: the piece is still added, and answered at once without one.
        async let previewing = chunk(rig, token: token, session: "DICT", seq: 0)
        try await waitFor("the preview is running") { rig.compute.with { $0.jobs.count } == 2 }
        began = Date()
        rig.engine.interactiveDictationBegan()
        let added = try await previewing
        XCTAssertLessThan(Date().timeIntervalSince(began), 2)
        XCTAssertEqual(added.status, 200)
        XCTAssertEqual(try object(added)["partialText"] as? String, "")
        XCTAssertEqual(try object(added)["bufferedSeconds"] as? Double, 1)
        try await waitFor("the slot came back") { rig.engine.computeJobs.isIdle }

        // While the take is being finished: `busy`, and nothing of it is left here.
        async let finishing = finish(rig, token: token, session: "DICT")
        try await waitFor("the take is with the recognizer") { rig.compute.with { $0.jobs.count } == 3 }
        began = Date()
        rig.engine.interactiveDictationBegan()
        let cut = try await finishing
        XCTAssertLessThan(Date().timeIntervalSince(began), 2)
        XCTAssertEqual(cut.status, 503)
        XCTAssertEqual(try code(cut), "busy")
        try await waitFor("everything was let go of") { rig.engine.computeJobs.isIdle && rig.engine.streams.count == 0 }
        XCTAssertEqual(rig.engine.streams.bufferedSamples, 0)
        XCTAssertEqual(rig.compute.with { $0.cancellations }, 3, "all three were really stopped")

        // A recognizer that cannot be cut short does not hold up the answer, and the slot is
        // not handed on until it has really let go.
        rig.compute.with { state in
            state.delay = 0
            state.stubborn = 0.6
        }
        async let stuck = chunk(rig, token: token, session: "LIVE", seq: 0, mode: "ambient")
        try await waitFor("the piece is with the recognizer") { rig.compute.with { $0.jobs.count } == 4 }
        began = Date()
        rig.engine.interactiveDictationBegan()
        let unstuck = try await stuck
        XCTAssertEqual(unstuck.status, 503)
        XCTAssertLessThan(Date().timeIntervalSince(began), 0.4, "answered before the recognizer was done")
        XCTAssertTrue(rig.engine.computeJobs.isBusy, "and the slot is still its own")
        let waiting = try await chunk(rig, token: token, session: "LIVE", seq: 0, mode: "ambient")
        XCTAssertEqual(waiting.status, 503, "nothing runs beside it")
        try await waitFor("the recognizer let go") { rig.engine.computeJobs.isIdle }

        // Afterwards everything works as before.
        rig.compute.with { $0.stubborn = 0 }
        try await equal(try await chunk(rig, token: token, session: "LIVE", seq: 0, mode: "ambient").status, 200)
        try await equal(try await chunk(rig, token: token, session: "DICT", seq: 0).status, 200)
        try await equal(try await finish(rig, token: token, session: "DICT").status, 200)
        XCTAssertTrue(rig.engine.computeJobs.isIdle)

        // A preview never waits for the slot: taken by someone else, the piece is answered without one.
        let holder = try XCTUnwrap(rig.engine.computeJobs.begin(.polish))
        let asked = Date()
        let unseen = try object(try await chunk(rig, token: token, session: "DICT-2", seq: 0))
        XCTAssertLessThan(Date().timeIntervalSince(asked), 0.5)
        XCTAssertEqual(unseen["partialText"] as? String, "")
        XCTAssertEqual(unseen["bufferedSeconds"] as? Double, 1)
        rig.engine.computeJobs.end(holder)

        // One job of the slot can be stopped alone.
        let jobs = PhoneSyncComputeJobs()
        let id = try XCTUnwrap(jobs.begin(.transcribe))
        var stops = 0
        jobs.attach(id) { stops += 1 }
        XCTAssertFalse(jobs.cancel(UUID()), "not the job in the slot")
        XCTAssertEqual(stops, 0)
        XCTAssertTrue(jobs.cancel(id))
        XCTAssertEqual(stops, 1)
        XCTAssertFalse(jobs.cancel(id), "told once")
        XCTAssertTrue(jobs.isStopped(id))
        XCTAssertTrue(jobs.isBusy, "the slot stays taken until the job lets go")
        XCTAssertTrue(jobs.end(id))
        XCTAssertTrue(jobs.isIdle)
    }

    // MARK: - 9. What is refused before anything is kept

    func testStreamRequestsAreCheckedBeforeAnythingIsKept() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let path = PhoneSyncComputeRoute.streamChunk

        func send(_ changes: [String: Any?]) async throws -> PhoneSyncHTTPResponse {
            var body = chunkBody(seq: 0)
            for (name, value) in changes {
                if let value { body[name] = value } else { body.removeValue(forKey: name) }
            }
            return await rig.engine.respond(to: try request("POST", path, token: token, json: body), connection: connection)
        }

        // The stream's name: a UUID, or letters, digits, - and _, at most 64 of them.
        XCTAssertEqual(PhoneSyncStream.sessionID("3F2504E0-4F89-11D3-9A0C-0305E82C3301"), "3F2504E0-4F89-11D3-9A0C-0305E82C3301")
        XCTAssertEqual(PhoneSyncStream.sessionID(String(repeating: "a", count: 64))?.count, 64)
        let names = [
            "", " ", String(repeating: "a", count: 65), "has space", "../../etc/passwd", "a/b", "a.b", "naïve", "😀",
            "a\nb", "a\u{0}b", "a;b", "a%20b", "ａｂｃ",
        ]
        for name in names {
            XCTAssertNil(PhoneSyncStream.sessionID(name), name)
            let refused = try await send(["sessionId": name])
            XCTAssertEqual(refused.status, 400, name)
            XCTAssertEqual(try code(refused), "invalid_session", name)
            try await equal(try code(try await finish(rig, token: token, session: name)), "invalid_session", name)
            try await equal(try code(try await cancel(rig, token: token, session: name)), "invalid_session", name)
        }

        let refusals: [(what: String, changes: [String: Any?], code: String)] = [
            ("a negative seq", ["seq": -1], "invalid_request"),
            ("a seq that is not a number", ["seq": "0"], "invalid_request"),
            ("no seq", ["seq": nil], "invalid_request"),
            ("no sessionId", ["sessionId": nil], "invalid_request"),
            ("no mode", ["mode": nil], "invalid_request"),
            ("a mode this Mac has not heard of", ["mode": "karaoke"], "unsupported_mode"),
            ("no format", ["format": nil], "invalid_request"),
            ("a format this Mac cannot read", ["format": "flac"], "unsupported_format"),
            ("pcm16 without a rate", ["sampleRate": nil], "invalid_request"),
            ("a rate of one", ["sampleRate": 1], "invalid_request"),
            ("a rate below any recording's", ["sampleRate": 7_999], "invalid_request"),
            ("a rate above any recording's", ["sampleRate": 192_001], "invalid_request"),
            ("a rate of nothing", ["sampleRate": 0], "invalid_request"),
            ("a rate that is not whole", ["sampleRate": 16_000.5], "invalid_request"),
            ("no audio", ["audioBase64": ""], "invalid_audio"),
            ("audio that is not base64", ["audioBase64": "!!!!"], "invalid_audio"),
            ("half a sample", ["audioBase64": Data([1, 2, 3]).base64EncodedString()], "invalid_audio"),
            ("a WAV that is not one", ["format": "wav", "audioBase64": Data("RIFFnope".utf8).base64EncodedString()], "invalid_audio"),
            ("an M4A that is not one", ["format": "m4a", "audioBase64": Data(repeating: 7, count: 4_000).base64EncodedString()], "invalid_audio"),
            // A header can say anything. One hertz would ask for a gigabyte to hold a block of it.
            ("a WAV that says 1 Hz", ["format": "wav", "audioBase64": wav(seconds: 0.5, sampleRate: 16_000, claimedRate: 1).base64EncodedString()], "invalid_audio"),
            ("a WAV that says 4 Hz", ["format": "wav", "audioBase64": wav(seconds: 0.5, sampleRate: 16_000, claimedRate: 4).base64EncodedString()], "invalid_audio"),
            ("a WAV longer than a piece may be", ["format": "wav", "audioBase64": wav(seconds: 31, sampleRate: 8_000).base64EncodedString()], "audio_too_long"),
            ("pcm16 longer than a piece may be", ["sampleRate": 8_000, "audioBase64": pcm(seconds: 31, sampleRate: 8_000).base64EncodedString()], "audio_too_long"),
        ]
        for refusal in refusals {
            let refused = try await send(refusal.changes)
            XCTAssertEqual(refused.status, 400, "\(refusal.what): \(text(refused))")
            XCTAssertEqual(try code(refused), refusal.code, refusal.what)
            // Refused, so nothing was started, nothing kept, and nothing left on disk.
            XCTAssertEqual(rig.engine.streams.count, 0, refusal.what)
            XCTAssertEqual(rig.engine.streams.bufferedSamples, 0, refusal.what)
        }
        XCTAssertTrue(rig.compute.with { $0.jobs.isEmpty })
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: rig.computeTmp.path)) ?? [], [])
        for raw in ["{nope", "[]", "", "null"] {
            for route in [path, PhoneSyncComputeRoute.streamFinish, PhoneSyncComputeRoute.streamCancel] {
                let refused = await rig.engine.respond(
                    to: PhoneSyncHTTPRequest(
                        method: "POST", path: route, headers: ["authorization": "Bearer \(token)"], body: Data(raw.utf8)),
                    connection: connection)
                XCTAssertEqual(refused.status, 400, "\(route) \(raw)")
                XCTAssertEqual(try code(refused), "invalid_request", "\(route) \(raw)")
            }
        }
        try await equal(try code(try await finish(rig, token: token, mode: "karaoke")), "unsupported_mode")

        // A stream is of one kind. A piece or an end of another kind is refused and changes nothing.
        try await equal(try await send(["isSpeech": false]).status, 200)
        for mode in ["ambient", "meeting"] {
            let mixed = try await send(["seq": 1, "mode": mode])
            XCTAssertEqual(mixed.status, 409, mode)
            XCTAssertEqual(try code(mixed), "mode_mismatch", mode)
            let ended = try await finish(rig, token: token, mode: mode)
            XCTAssertEqual(ended.status, 409, mode)
            XCTAssertEqual(try code(ended), "mode_mismatch", mode)
        }
        XCTAssertEqual(rig.engine.streams.state(of: key())?.bufferedSamples, 16_000)
        XCTAssertEqual(rig.engine.streams.state(of: key())?.lastSeq, 0)
        // A piece that cannot be read does not end the stream it was for.
        try await equal(try code(try await send(["seq": 1, "audioBase64": "!!!!"])), "invalid_audio")
        XCTAssertEqual(rig.engine.streams.count, 1)
        _ = try await cancel(rig, token: token)

        // Every format a piece may come in, at the rates iPhones record at, becomes 16 kHz mono.
        let pieces: [(what: String, format: String, rate: Int?, audio: Data, samples: Int)] = [
            ("pcm16 at 16 kHz", "pcm16", 16_000, pcm(seconds: 1), 16_000),
            ("pcm16k, as a whole take names it", "pcm16k", 16_000, pcm(seconds: 1), 16_000),
            ("pcm16 at 48 kHz", "pcm16", 48_000, pcm(seconds: 1, sampleRate: 48_000), 16_000),
            ("pcm16 at 44.1 kHz", "pcm16", 44_100, pcm(seconds: 2, sampleRate: 44_100), 32_000),
            ("pcm16 at 8 kHz", "pcm16", 8_000, pcm(seconds: 1, sampleRate: 8_000), 16_000),
            ("a WAV at 48 kHz", "wav", nil, wav(seconds: 1, sampleRate: 48_000), 16_000),
            ("a WAV at 16 kHz", "WAV", 16_000, wav(seconds: 1.5, sampleRate: 16_000), 24_000),
            ("AAC", "m4a", 44_100, try m4a(seconds: 2), 32_000),
        ]
        rig.compute.with { $0.jobs = [] }
        for (index, piece) in pieces.enumerated() {
            let taken = try await chunk(
                rig, token: token, session: "FORMATS", seq: index, mode: "meeting", audio: piece.audio, format: piece.format,
                sampleRate: piece.rate)
            XCTAssertEqual(taken.status, 200, "\(piece.what): \(text(taken))")
            let heard = try XCTUnwrap(rig.compute.with { $0.jobs.last }, piece.what)
            XCTAssertEqual(Double(heard.samples.count), Double(piece.samples), accuracy: Double(piece.samples) * 0.06, piece.what)
            XCTAssertGreaterThan(heard.samples.map(abs).max() ?? 0, 0.2, "\(piece.what): a tone, not silence")
            XCTAssertLessThanOrEqual(heard.samples.map(abs).max() ?? 9, 1.0, piece.what)
        }
        XCTAssertEqual(rig.compute.with { $0.jobs.count }, pieces.count)
        XCTAssertEqual(
            (try? FileManager.default.contentsOfDirectory(atPath: rig.computeTmp.path)) ?? [], [],
            "a compressed piece is on disk only for the moment it takes to open it")
    }

    func testAStreamPieceIsBoundedBeforeItIsDecoded() throws {
        // Raw samples at another rate: the same sound, at 16 kHz, and no longer than it was.
        let fortyEight = try PhoneSyncAudioDecoder.pcm16(pcm(seconds: 1, sampleRate: 48_000), sampleRate: 48_000, maxSeconds: 30)
        XCTAssertEqual(Double(fortyEight.count), 16_000, accuracy: 200)
        let crossings = zip(fortyEight, fortyEight.dropFirst()).filter { ($0 < 0) != ($1 < 0) }.count
        XCTAssertEqual(Double(crossings), 880, accuracy: 30, "still a 440 Hz tone")
        let same = try PhoneSyncAudioDecoder.pcm16(pcm(seconds: 0.25), sampleRate: 16_000, maxSeconds: 30)
        XCTAssertEqual(same.count, 4_000, "16 kHz is not converted at all")
        let up = try PhoneSyncAudioDecoder.resample([Float](repeating: 0.5, count: 8_000), from: 8_000)
        XCTAssertEqual(Double(up.count), 16_000, accuracy: 200)

        // What is refused, and before anything is sized by a number the request chose.
        let refused: [(what: String, data: Data, rate: Double, failure: PhoneSyncAudioDecoder.Failure)] = [
            ("half a sample", Data([1, 2, 3]), 16_000, .invalid),
            ("one hertz", pcm(seconds: 0.1), 1, .invalid),
            ("a rate below any recording's", pcm(seconds: 0.1), 7_999, .invalid),
            ("a rate above any recording's", pcm(seconds: 0.1), 192_001, .invalid),
            ("a rate that is not a number", pcm(seconds: 0.1), .nan, .invalid),
            ("an endless rate", pcm(seconds: 0.1), .infinity, .invalid),
            ("nothing", Data(), 16_000, .tooShort),
            ("more than a piece may be", pcm(seconds: 30.1), 16_000, .tooLong),
            ("more than a piece may be, at a low rate", pcm(seconds: 31, sampleRate: 8_000), 8_000, .tooLong),
        ]
        for attempt in refused {
            XCTAssertThrowsError(
                try PhoneSyncAudioDecoder.pcm16(attempt.data, sampleRate: attempt.rate, maxSeconds: 30), attempt.what
            ) { error in
                XCTAssertEqual(error as? PhoneSyncAudioDecoder.Failure, attempt.failure, attempt.what)
            }
        }
        XCTAssertThrowsError(try PhoneSyncAudioDecoder.resample([0.1, 0.2], from: 1))
        // The limit is the caller's: a piece that fits in a stream's last second, and one that does not.
        XCTAssertNoThrow(try PhoneSyncAudioDecoder.pcm16(pcm(seconds: 1), sampleRate: 16_000, maxSeconds: 1))
        XCTAssertThrowsError(try PhoneSyncAudioDecoder.pcm16(pcm(seconds: 1.1), sampleRate: 16_000, maxSeconds: 1))

        // A file is held to the same limit from its header, and again while it is read.
        let directory = tmp.appendingPathComponent("decode", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        XCTAssertThrowsError(
            try PhoneSyncAudioDecoder.decodeStream(
                wav(seconds: 3, sampleRate: 16_000), format: .wav, sampleRate: nil, maxSeconds: 2,
                temporaryDirectory: directory)
        ) { XCTAssertEqual($0 as? PhoneSyncAudioDecoder.Failure, .tooLong) }
        let short = try PhoneSyncAudioDecoder.decodeStream(
            wav(seconds: 0.02, sampleRate: 16_000), format: .wav, sampleRate: nil, maxSeconds: 30,
            temporaryDirectory: directory)
        XCTAssertEqual(short.count, 320, "a piece may be shorter than a word: it is part of a take")
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [], [])
        // A whole take is still held to what it always was.
        XCTAssertThrowsError(try PhoneSyncAudioDecoder.pcm16k(pcm(seconds: 0.02))) {
            XCTAssertEqual($0 as? PhoneSyncAudioDecoder.Failure, .tooShort)
        }
        XCTAssertEqual(PhoneSyncAudioDecoder.maxSeconds, 600)

        XCTAssertEqual(PhoneSyncStreamAudioFormat(wire: "PCM16"), .pcm16)
        XCTAssertEqual(PhoneSyncStreamAudioFormat(wire: "pcm16k"), .pcm16)
        XCTAssertEqual(PhoneSyncStreamAudioFormat(wire: "m4a"), .m4a)
        XCTAssertNil(PhoneSyncStreamAudioFormat(wire: "mp3"))
        XCTAssertEqual(PhoneSyncStreamMode.allCases.map(\.rawValue), ["dictation", "ambient", "meeting"])
        XCTAssertEqual(PhoneSyncStreamMode.allCases.filter(\.gathers), [.dictation])
    }

    func testStreamsAndRemoteNeedAPairedIPhoneAndSayWhoMayAskBeforeHowMuch() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        rig.session.with { $0.session = PhoneSyncRemoteSession(mode: .meeting, vaultLocked: false) }
        let small = PhoneSyncProtocol.maxBodyBytes
        let paths = [
            PhoneSyncComputeRoute.streamChunk, PhoneSyncComputeRoute.streamFinish, PhoneSyncComputeRoute.streamCancel,
            PhoneSyncRemoteRoute.action,
        ]

        // With a body it may send: 401 for nobody, 403 for a web page, 405 for the wrong method.
        for path in paths {
            XCTAssertTrue(PhoneSyncEngine.needsPairedDevice(path), path)
            let body = path == PhoneSyncRemoteRoute.action ? ["action": "stopSession"] : chunkBody(seq: 0)
            let anonymous = await rig.engine.respond(to: try request("POST", path, json: body), connection: connection)
            XCTAssertEqual(anonymous.status, 401, path)
            XCTAssertEqual(anonymous.headers["WWW-Authenticate"], "Bearer", path)
            let forged = await rig.engine.respond(
                to: try request("POST", path, token: PhoneSyncCrypto.makeToken(), json: body), connection: connection)
            XCTAssertEqual(forged.status, 401, path)
            var fromPage = try request("POST", path, token: token, json: body)
            fromPage.headers["origin"] = evil
            await equal(await rig.engine.respond(to: fromPage, connection: connection).status, 403, path)
            let wrong = await rig.engine.respond(to: try request("GET", path, token: token), connection: connection)
            XCTAssertEqual(wrong.status, 405, path)
            XCTAssertEqual(wrong.headers["Allow"], "POST", path)
        }
        XCTAssertEqual(rig.engine.streams.count, 0, "none of them started a stream")
        XCTAssertTrue(rig.compute.with { $0.jobs.isEmpty })
        XCTAssertTrue(rig.session.with { $0.performed.isEmpty })

        // Announcing too much: who is asking is settled first, from the headers alone. A stranger
        // hears 401 and a page 403, as with a small body, and neither learns how much this Mac
        // takes. Only the paired iPhone is told about the size.
        func announce(_ path: String, token: String?, origin: String? = nil, length: Int) -> PhoneSyncHTTPAccumulator.Result {
            var accumulator = PhoneSyncHTTPAccumulator(
                bodyLimit: { rig.engine.bodyLimit(for: $0) }, refusal: { rig.engine.refusalBeforeBody(for: $0) })
            return accumulator.append(head(path, token: token, origin: origin, length: length))
        }
        let unauthorized = PhoneSyncHTTPAccumulator.Result.refusal(
            .error(401, "Unauthorized", headers: ["WWW-Authenticate": "Bearer"]))
        let forbidden = PhoneSyncHTTPAccumulator.Result.refusal(.error(403, "Forbidden"))
        let over2 = PhoneSyncHTTPAccumulator.Result.failure(status: 413, message: "Request body is larger than 2 MB")
        for path in paths + [PhoneSyncRemoteRoute.status] {
            for length in [small + 1, PhoneSyncProtocol.maxComputeBodyBytes, 999_999_999] {
                XCTAssertEqual(announce(path, token: nil, length: length), unauthorized, "\(path) \(length)")
                XCTAssertEqual(announce(path, token: PhoneSyncCrypto.makeToken(), length: length), unauthorized, path)
                XCTAssertEqual(announce(path, token: token, origin: evil, length: length), forbidden, "\(path) \(length)")
                XCTAssertEqual(announce(path, token: nil, origin: evil, length: length), forbidden, path)
                // A piece of a stream gets no more room than anything else, even from a paired iPhone.
                XCTAssertEqual(announce(path, token: token, length: length), over2, "\(path) \(length)")
            }
            XCTAssertEqual(rig.engine.bodyLimit(for: PhoneSyncHTTPRequest(
                method: "POST", path: path, headers: ["authorization": "Bearer \(token)"])), small, path)
            XCTAssertEqual(announce(path, token: token, length: small), .incomplete, "\(path): 2 MB exactly is waited for")
            XCTAssertEqual(announce(path, token: nil, length: small), .incomplete, "within the limit the engine answers")
        }

        // Over the wire. None of them sends the body it announced, and none hangs up.
        let (server, port) = try await startServer(rig.engine)
        defer { server.stop() }
        var callers: [Caller] = []
        let large = PhoneSyncProtocol.maxComputeBodyBytes
        let refusals: [(what: String, head: Data, reply: String)] = [
            ("a stranger's piece", head(PhoneSyncComputeRoute.streamChunk, length: large), "HTTP/1.1 401 Unauthorized\r\n"),
            ("a forged token's piece", head(PhoneSyncComputeRoute.streamChunk, token: PhoneSyncCrypto.makeToken(), length: small + 1),
             "HTTP/1.1 401 Unauthorized\r\n"),
            ("a web page's piece", head(PhoneSyncComputeRoute.streamChunk, token: token, origin: evil, length: large),
             "HTTP/1.1 403 Forbidden\r\n"),
            ("a stranger's finish", head(PhoneSyncComputeRoute.streamFinish, length: small + 1), "HTTP/1.1 401 Unauthorized\r\n"),
            ("a stranger's cancel", head(PhoneSyncComputeRoute.streamCancel, length: large), "HTTP/1.1 401 Unauthorized\r\n"),
            ("a stranger's action", head(PhoneSyncRemoteRoute.action, length: large), "HTTP/1.1 401 Unauthorized\r\n"),
            ("a web page's action", head(PhoneSyncRemoteRoute.action, token: token, origin: evil, length: small + 1),
             "HTTP/1.1 403 Forbidden\r\n"),
            ("a web page with no token", head(PhoneSyncRemoteRoute.action, origin: evil, length: small + 1), "HTTP/1.1 403 Forbidden\r\n"),
        ]
        XCTAssertEqual(refusals.count, YapPhoneSyncServer.maxConnections)
        // Three times as many as there are places, one after another. Were any still being read
        // from, the ninth would find no place left and hear nothing.
        for index in 0..<(3 * YapPhoneSyncServer.maxConnections) {
            let refusal = refusals[index % refusals.count]
            let caller = Caller(port: port)
            callers.append(caller)
            let asked = Date()
            await caller.send(refusal.head)
            let reply = await caller.reply()
            XCTAssertTrue(reply.hasPrefix(refusal.reply), "\(index) \(refusal.what): \(reply)")
            XCTAssertTrue(reply.contains("Connection: close\r\n"), "\(index) \(refusal.what)")
            XCTAssertFalse(reply.contains("larger than"), "\(refusal.what): told about the size")
            XCTAssertLessThan(Date().timeIntervalSince(asked), 3, "\(refusal.what): hung up on, not waited for")
        }
        try await waitFor("no stranger has a place") { server.openConnections == 0 }
        XCTAssertEqual(server.heldLargeBodies, 0, "none of them was given room")
        XCTAssertEqual(rig.engine.streams.count, 0)
        XCTAssertTrue(rig.session.with { $0.performed.isEmpty })

        // The paired iPhone is answered straight away, with all of them still connected.
        let streamed = try await http("POST", PhoneSyncComputeRoute.streamChunk, port: port, token: token, json: chunkBody(seq: 0))
        XCTAssertEqual(streamed.status, 200)
        let watched = try await http("GET", PhoneSyncRemoteRoute.status, port: port, token: token)
        XCTAssertEqual(watched.status, 200)

        // Only the paired iPhone hears 413, and it is read from only for a moment.
        let iPhone = Caller(port: port)
        callers.append(iPhone)
        await iPhone.send(
            head(PhoneSyncComputeRoute.streamChunk, token: token, length: small + 1) + Data(repeating: 0x41, count: 128 * 1024))
        let tooMuch = await iPhone.reply()
        XCTAssertTrue(tooMuch.hasPrefix("HTTP/1.1 413 Content Too Large\r\n"), tooMuch)
        XCTAssertTrue(tooMuch.hasSuffix("{\"error\":\"Request body is larger than 2 MB\"}"), tooMuch)
        try await waitFor("the linger ran out") { server.openConnections == 0 }
        XCTAssertEqual(server.heldLargeBodies, 0, "a piece never takes the place a large upload needs")
        XCTAssertEqual(rig.engine.streams.state(of: key())?.bufferedSamples, 16_000, "only the piece that was let in")

        // A piece as large as a piece may be goes through, and takes no large-upload place either.
        let big = pcm(seconds: 29)
        var bigBody = chunkBody(seq: 1, audio: big, isSpeech: false)
        let bytes = try JSONSerialization.data(withJSONObject: bigBody).count
        XCTAssertLessThanOrEqual(bytes, small)
        XCTAssertGreaterThan(bytes, 1024 * 1024)
        bigBody["seq"] = 1
        let whole = try await http("POST", PhoneSyncComputeRoute.streamChunk, port: port, token: token, json: bigBody)
        XCTAssertEqual(whole.status, 200)
        XCTAssertEqual(whole.json["bufferedSeconds"] as? Double, 30)
        XCTAssertEqual(server.heldLargeBodies, 0)

        // Unpaired since: anyone else again, and what it was streaming is no longer reachable.
        rig.engine.devices.unpair(deviceId: "IPHONE-1")
        let unpaired = Caller(port: port)
        callers.append(unpaired)
        await unpaired.send(head(PhoneSyncComputeRoute.streamChunk, token: token, length: small + 1))
        let reply = await unpaired.reply()
        XCTAssertTrue(reply.hasPrefix("HTTP/1.1 401 Unauthorized\r\n"), reply)
        let gone = try await http("POST", PhoneSyncComputeRoute.streamFinish, port: port, token: token, json: ["sessionId": "S-1", "mode": "dictation"])
        XCTAssertEqual(gone.status, 401)
        for caller in callers { caller.hangUp() }
    }

    // MARK: - 10. Over the wire

    func testLoopbackRemoteAndStreamRoundTrip() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let (server, port) = try await startServer(rig.engine)
        defer { server.stop() }
        rig.compute.with { $0.script = ["um ship", "um ship it", "um ship it on thursday", "good morning everyone"] }

        // Remote: watch, steer, catch up.
        let idle = try await http("GET", "/v1/remote/status", port: port, token: token)
        XCTAssertEqual(idle.status, 200)
        XCTAssertEqual(Set(idle.json.keys), statusKeys)
        XCTAssertEqual(idle.json["mode"] as? String, "idle")
        let started = try await http("POST", "/v1/remote/action", port: port, token: token, json: ["action": "startMeeting"])
        XCTAssertEqual(started.status, 200)
        XCTAssertEqual(started.json["ok"] as? Bool, true)
        XCTAssertEqual((started.json["status"] as? [String: Any])?["mode"] as? String, "meeting")
        let marked = try await http("POST", "/v1/remote/action", port: port, token: token, json: ["action": "markMoment"])
        XCTAssertEqual((marked.json["status"] as? [String: Any])?["markCount"] as? Int, 1)
        // The query string reaches the engine through the real parser.
        let watched = try await http("GET", "/v1/remote/status?window=15&includeCatchUp=1", port: port, token: token)
        XCTAssertEqual(watched.status, 200)
        XCTAssertEqual(watched.json["catchUpWindowMinutes"] as? Int, 15)
        XCTAssertEqual((watched.json["catchUpBullets"] as? [String])?.first, "15m · The beta ships Thursday.")
        XCTAssertEqual(watched.json["macId"] as? String, Self.macId)
        let badWindow = try await http("GET", "/v1/remote/status?window=7", port: port, token: token)
        XCTAssertEqual(badWindow.status, 400)
        let caught = try await http(
            "POST", "/v1/remote/action", port: port, token: token, json: ["action": "catchUp", "windowMinutes": 10])
        XCTAssertEqual(caught.json["ok"] as? Bool, true)
        XCTAssertEqual(((caught.json["status"] as? [String: Any])?["catchUpBullets"] as? [String])?.count, 3)
        let unknown = try await http("POST", "/v1/remote/action", port: port, token: token, json: ["action": "selfDestruct"])
        XCTAssertEqual(unknown.status, 400)
        try await equal(try await http("GET", "/v1/remote/status", port: port).status, 401)
        try await equal(try await http("POST", "/v1/remote/action", port: port, json: ["action": "stopSession"]).status, 401)
        let stopped = try await http("POST", "/v1/remote/action", port: port, token: token, json: ["action": "stopSession"])
        XCTAssertEqual((stopped.json["status"] as? [String: Any])?["mode"] as? String, "idle")

        // Capabilities say both are here.
        let capabilities = try await http("GET", "/v1/compute/capabilities", port: port, token: token)
        XCTAssertEqual(capabilities.json["supportsStreaming"] as? Bool, true)
        XCTAssertEqual(capabilities.json["supportsRemoteSession"] as? Bool, true)

        // A dictation, a piece at a time, then finished.
        let session = UUID().uuidString
        let first = try await http(
            "POST", "/v1/compute/stream/chunk", port: port, token: token, json: chunkBody(session: session, seq: 0))
        XCTAssertEqual(first.status, 200)
        XCTAssertEqual(first.json["partialText"] as? String, "um ship")
        let second = try await http(
            "POST", "/v1/compute/stream/chunk", port: port, token: token,
            json: chunkBody(session: session, seq: 1, audio: wav(seconds: 1, sampleRate: 48_000), format: "wav", sampleRate: 48_000))
        XCTAssertEqual(second.status, 200)
        XCTAssertEqual(second.json["partialText"] as? String, "um ship it")
        XCTAssertEqual(second.json["bufferedSeconds"] as? Double ?? 0, 2, accuracy: 0.05)
        let resent = try await http(
            "POST", "/v1/compute/stream/chunk", port: port, token: token, json: chunkBody(session: session, seq: 1))
        XCTAssertEqual(resent.json["duplicate"] as? Bool, true)
        let finished = try await http(
            "POST", "/v1/compute/stream/finish", port: port, token: token,
            json: ["sessionId": session, "mode": "dictation", "applyPolish": true, "language": "en"])
        XCTAssertEqual(finished.status, 200)
        XCTAssertEqual(finished.json["rawText"] as? String, "um ship it on thursday")
        XCTAssertEqual(finished.json["polishedText"] as? String, "Ship it on Thursday.")
        XCTAssertEqual(finished.json["modelUsed"] as? String, "Parakeet v3 + Gemma 4 E2B (MLX)")
        XCTAssertEqual(finished.json["sessionId"] as? String, session)
        XCTAssertEqual(rig.engine.streams.count, 0)

        // A meeting piece, and a stream that is cancelled.
        let said = try await http(
            "POST", "/v1/compute/stream/chunk", port: port, token: token,
            json: chunkBody(session: "MEETING", seq: 0, mode: "meeting", isSpeech: true))
        XCTAssertEqual(said.status, 200)
        XCTAssertEqual(said.json["text"] as? String, "good morning everyone")
        XCTAssertEqual(said.json["durationSeconds"] as? Double, 1)
        let cancelled = try await http(
            "POST", "/v1/compute/stream/cancel", port: port, token: token, json: ["sessionId": "MEETING"])
        XCTAssertEqual(cancelled.status, 200)
        XCTAssertEqual(cancelled.json["cancelled"] as? Bool, true)
        let missing = try await http(
            "POST", "/v1/compute/stream/finish", port: port, token: token, json: ["sessionId": "MEETING", "mode": "meeting"])
        XCTAssertEqual(missing.status, 404)
        XCTAssertEqual(missing.json["code"] as? String, "unknown_session")
        XCTAssertEqual(rig.engine.streams.count, 0)
        XCTAssertEqual(rig.engine.streams.bufferedSamples, 0)

        try await equal(try await http("GET", "/v1/ping", port: port).status, 200)

        // iPhone Sync is switched off while a piece is with the recognizer: the work is stopped,
        // and the slot comes back with no stream left behind.
        rig.compute.with { $0.delay = 5 }
        let body = try JSONSerialization.data(withJSONObject: chunkBody(session: "GONE", seq: 0, mode: "ambient"))
        let waiting = Caller(port: port)
        await waiting.send(
            Data("POST /v1/compute/stream/chunk HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(token)\r\nContent-Length: \(body.count)\r\n\r\n".utf8) + body)
        try await waitFor("the piece is with the recognizer") { rig.engine.computeJobs.current == .transcribe }
        let switchedOff = Date()
        server.stop()
        try await waitFor("switching off stopped the work", seconds: 3) { rig.engine.computeJobs.isIdle }
        XCTAssertLessThan(Date().timeIntervalSince(switchedOff), 3, "not when the recognizer would have been done")
        try await waitFor("and left no stream") { rig.engine.streams.count == 0 }
        try await waitFor("the recognizer was really stopped") { rig.compute.with { $0.cancellations } == 1 }
        waiting.hangUp()
    }

    // MARK: - 11. The log

    /// Everything `Log.info` wrote to stderr while `body` ran.
    private func capturingLog(_ body: () async throws -> Void) async throws -> String {
        let url = tmp.appendingPathComponent("stderr-\(UUID().uuidString.prefix(6)).log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        fflush(stderr)
        let saved = dup(STDERR_FILENO)
        let descriptor = open(url.path, O_WRONLY | O_APPEND)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        dup2(descriptor, STDERR_FILENO)
        close(descriptor)
        defer {
            fflush(stderr)
            dup2(saved, STDERR_FILENO)
            close(saved)
        }
        try await body()
        // The log is written in order on one queue, so once this line is there, so is the rest.
        let sentinel = "log-sentinel-\(UUID().uuidString)"
        Log.info(sentinel)
        for _ in 0..<500 {
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            if text.contains(sentinel) { return text }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("the log never caught up")
        return ""
    }

    func testStreamsAndRemoteLogCountsAndNeverAWord() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        rig.session.with { $0.session = PhoneSyncRemoteSession(mode: .meeting, vaultLocked: false) }
        rig.compute.with { state in
            state.heard = "um the quarterly numbers are down eleven percent"
            state.formatted = "The quarterly numbers are down eleven percent."
        }
        let log = try await capturingLog {
            _ = try await self.chunk(rig, token: token, session: "D", seq: 0)
            try await self.equal(try await self.finish(rig, token: token, session: "D").status, 200)
            try await self.equal(try await self.chunk(rig, token: token, session: "A", seq: 0, mode: "ambient").status, 200)
            _ = try await self.cancel(rig, token: token, session: "A")
            rig.compute.with { $0.dictating = true }
            _ = try await self.chunk(rig, token: token, session: "B", seq: 0, mode: "meeting")
            _ = try await self.act(rig, token: token, "catchUp")
            rig.compute.with { $0.dictating = false }
            try await self.equal(try await self.act(rig, token: token, "catchUp", window: 15).status, 200)
            try await self.equal(try await self.act(rig, token: token, "markMoment").status, 200)
            _ = try await self.status(rig, token: token, query: "includeCatchUp=1")
        }
        let lines = log.split(separator: "\n").filter { $0.contains("phone sync: ") }.map(String.init)
        func has(_ pattern: String) -> Bool {
            lines.contains { $0.range(of: pattern, options: .regularExpression) != nil }
        }
        XCTAssertTrue(has(#"stream dictation finished 1\.0s audio → 7 words in \d+ms$"#), log)
        XCTAssertTrue(has(#"stream ambient piece 1\.0s audio → 8 words in \d+ms$"#), log)
        XCTAssertTrue(has(#"stream cancelled$"#), log)
        XCTAssertTrue(has(#"stream meeting piece declined \(busy\)$"#), log)
        XCTAssertTrue(has(#"remote catch-up declined \(busy\)$"#), log)
        XCTAssertTrue(has(#"remote catchUp \(declined\)$"#), log)
        XCTAssertTrue(has(#"remote catchUp \(done\)$"#), log)
        XCTAssertTrue(has(#"remote markMoment \(done\)$"#), log)
        for word in ["quarterly", "numbers", "eleven", "percent"] + spoken {
            XCTAssertFalse(log.contains(word), "“\(word)” reached the log")
        }
        // The lines are built from numbers alone, so there is nowhere for a word to go.
        XCTAssertEqual(
            PhoneSyncStream.finishLogLine(mode: .dictation, audioSeconds: 18.44, words: 37, ms: 412),
            "phone sync: stream dictation finished 18.4s audio → 37 words in 412ms")
        XCTAssertEqual(
            PhoneSyncStream.chunkLogLine(mode: .meeting, audioSeconds: 4, words: 9, ms: 88),
            "phone sync: stream meeting piece 4.0s audio → 9 words in 88ms")
    }
}
