import XCTest
@testable import YapCore

/// Build 8 (0.1.87): a paired Mac's session on this iPhone, streaming compute, this iPhone
/// as a thin client, and What's New.
final class YapRemoteMacAndChangelogTests: XCTestCase {

    // MARK: - Helpers

    private let studioID = UUID(uuidString: "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA")!
    private let bookID = UUID(uuidString: "BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB")!
    private let miniID = UUID(uuidString: "CCCCCCCC-CCCC-4CCC-8CCC-CCCCCCCCCCCC")!

    private let lanHost = "192.168.1.20"
    private let tailscaleHost = "mac-studio.tailnet.ts.net"

    /// Known by its Bonjour service, its address on the local network and its Tailscale name.
    private func studio(token: String = "studio-token") -> YapPairedMac {
        YapPairedMac(
            id: studioID,
            macName: "Mac Studio",
            token: token,
            bonjourServiceName: "Mac Studio",
            lastHost: lanHost,
            manualHost: tailscaleHost,
            pairedAt: Date(timeIntervalSince1970: 1_000)
        )
    }

    private func book(token: String = "book-token") -> YapPairedMac {
        YapPairedMac(
            id: bookID,
            macName: "MacBook Pro",
            token: token,
            lastHost: "192.168.1.30",
            pairedAt: Date(timeIntervalSince1970: 2_000)
        )
    }

    private func mini(token: String = "mini-token") -> YapPairedMac {
        YapPairedMac(
            id: miniID,
            macName: "Mac mini",
            token: token,
            lastHost: "192.168.1.40",
            pairedAt: Date(timeIntervalSince1970: 3_000)
        )
    }

    private func answer(_ status: Int, _ body: String) -> YapHTTPResponse {
        YapHTTPResponse(status: status, body: Data(body.utf8))
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func roundTrip<Value: Codable>(_ value: Value) throws -> Value {
        try JSONDecoder().decode(Value.self, from: try JSONEncoder().encode(value))
    }

    private func decode<Value: Decodable>(_ type: Value.Type, _ json: String) throws -> Value {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private func makeDefaults() -> (UserDefaults, () -> Void) {
        let suiteName = "com.yap.tests.remote.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    /// Answers by host, and remembers every request it was sent.
    private final class RecordingTransport: YapSyncTransport, @unchecked Sendable {
        struct Sent: Equatable {
            var host: String
            var method: String
            var path: String
            var authorization: String?
            var body: Data
        }

        private let lock = NSLock()
        private var sent: [Sent] = []
        private let responder: @Sendable (String, YapHTTPRequest) throws -> YapHTTPResponse

        init(responder: @escaping @Sendable (String, YapHTTPRequest) throws -> YapHTTPResponse) {
            self.responder = responder
        }

        var requests: [Sent] {
            lock.lock()
            defer { lock.unlock() }
            return sent
        }

        var hosts: [String] { requests.map(\.host) }
        var paths: [String] { requests.map(\.path) }

        func send(_ request: YapHTTPRequest, to endpoint: YapSyncEndpoint, timeout: TimeInterval) async throws -> YapHTTPResponse {
            record(request, host: endpoint.name)
            return try responder(endpoint.name, request)
        }

        private func record(_ request: YapHTTPRequest, host: String) {
            lock.lock()
            defer { lock.unlock() }
            sent.append(Sent(
                host: host,
                method: request.method,
                path: request.path,
                authorization: request.headers["Authorization"],
                body: request.body
            ))
        }
    }

    private let meetingStatus = """
    {"macId":"studio-1","macName":"Mac Studio","mode":"meeting","isPaused":false,"startedAt":1766200000,\
    "markCount":2,"vaultLocked":false,"recentLine":"Let's ship it on Friday.","catchUpWindowMinutes":5,\
    "catchUpBullets":["Ship on Friday","Raj owns the build"],"updatedAt":1766200300.5}
    """

    private func status(
        _ mode: YapRemoteMacSessionMode,
        startedAt: Double? = nil,
        name: String = "Mac"
    ) -> YapRemoteMacStatus {
        YapRemoteMacStatus(macName: name, mode: mode, startedAt: mode.isActive ? (startedAt ?? 1_000) : nil)
    }

    private func assertThrows<Value>(
        _ expected: YapComputeFailure,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ work: () async throws -> Value
    ) async {
        do {
            _ = try await work()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? YapComputeFailure, expected, file: file, line: line)
        }
    }

    // MARK: - Remote Status

    func testRemoteStatusDecodesWhatAMacSends() throws {
        let status = try decode(YapRemoteMacStatus.self, meetingStatus)
        XCTAssertEqual(status.macId, "studio-1")
        XCTAssertEqual(status.macName, "Mac Studio")
        XCTAssertEqual(status.mode, .meeting)
        XCTAssertFalse(status.isPaused)
        XCTAssertEqual(status.startedAt, 1_766_200_000)
        XCTAssertEqual(status.markCount, 2)
        XCTAssertFalse(status.vaultLocked)
        XCTAssertEqual(status.recentLine, "Let's ship it on Friday.")
        XCTAssertEqual(status.catchUpWindowMinutes, 5)
        XCTAssertEqual(status.catchUpBullets, ["Ship on Friday", "Raj owns the build"])
        XCTAssertEqual(status.updatedAt, 1_766_200_300.5)
        XCTAssertTrue(status.hasActiveSession)
        XCTAssertEqual(status.title, "Meeting")
    }

    func testRemoteStatusRoundTrips() throws {
        let status = try decode(YapRemoteMacStatus.self, meetingStatus)
        XCTAssertEqual(try roundTrip(status), status)

        let paused = YapRemoteMacStatus(macId: "m", macName: "Mac mini", mode: .ambient, isPaused: true, startedAt: 12)
        XCTAssertEqual(try roundTrip(paused), paused)
        XCTAssertEqual(paused.title, "Ambient · Paused")

        let idle = YapRemoteMacStatus(macName: "Mac mini")
        XCTAssertEqual(try roundTrip(idle), idle)
        XCTAssertFalse(idle.hasActiveSession)
        XCTAssertNil(try object(JSONEncoder().encode(idle))["startedAt"])
    }

    func testRemoteStatusSurvivesMissingAndMalformedFields() throws {
        let bare = try decode(YapRemoteMacStatus.self, "{}")
        XCTAssertEqual(bare.mode, .idle)
        XCTAssertEqual(bare.macName, "")
        XCTAssertEqual(bare.markCount, 0)
        XCTAssertEqual(bare.catchUpBullets, [])
        XCTAssertNil(bare.recentLine)

        // A mode from a newer Mac, a count that is not a number, a blank line.
        let odd = try decode(
            YapRemoteMacStatus.self,
            #"{"macName":"Mac","mode":"karaoke","markCount":"three","recentLine":"   ","catchUpBullets":["  one ",""]}"#
        )
        XCTAssertEqual(odd.mode, .idle)
        XCTAssertEqual(odd.markCount, 0)
        XCTAssertNil(odd.recentLine)
        XCTAssertEqual(odd.catchUpBullets, ["one"])

        XCTAssertEqual(try decode(YapRemoteMacSessionMode.self, #""AMBIENT""#), .ambient)
        XCTAssertEqual(Set(YapRemoteMacSessionMode.allCases.map(\.rawValue)), ["idle", "ambient", "meeting"])
    }

    func testALockedVaultKeepsNoWords() throws {
        // Even a Mac that sent them by mistake.
        let locked = try decode(
            YapRemoteMacStatus.self,
            #"{"macName":"Mac","mode":"ambient","startedAt":5,"markCount":3,"vaultLocked":true,"# +
                #""recentLine":"the secret plan","catchUpWindowMinutes":10,"catchUpBullets":["secret one","secret two"]}"#
        )
        XCTAssertTrue(locked.vaultLocked)
        XCTAssertNil(locked.recentLine)
        XCTAssertEqual(locked.catchUpBullets, [])
        // What is not a word stays.
        XCTAssertEqual(locked.mode, .ambient)
        XCTAssertEqual(locked.markCount, 3)
        XCTAssertEqual(locked.startedAt, 5)

        let built = YapRemoteMacStatus(macName: "Mac", mode: .meeting, vaultLocked: true, recentLine: "secret", catchUpBullets: ["secret"])
        XCTAssertNil(built.recentLine)
        XCTAssertEqual(built.catchUpBullets, [])

        // Nor does one written onto a locked status afterwards leave this iPhone.
        var edited = built
        edited.recentLine = "secret"
        edited.catchUpBullets = ["secret"]
        let encoded = String(decoding: try JSONEncoder().encode(edited), as: UTF8.self)
        XCTAssertFalse(encoded.contains("secret"))
        XCTAssertTrue(edited.hidesWords(privacyLocked: false))
        XCTAssertNil(edited.presented(privacyLocked: false).recentLine)
    }

    func testPrivacyLockHidesWordsAndKeepsTheRest() throws {
        let status = try decode(YapRemoteMacStatus.self, meetingStatus)
        XCTAssertEqual(status.presented(privacyLocked: false), status)

        let hidden = status.presented(privacyLocked: true)
        XCTAssertNil(hidden.recentLine)
        XCTAssertEqual(hidden.catchUpBullets, [])
        XCTAssertEqual(hidden.mode, .meeting)
        XCTAssertEqual(hidden.markCount, 2)
        XCTAssertEqual(hidden.startedAt, status.startedAt)
        XCTAssertEqual(hidden.macName, "Mac Studio")
    }

    // MARK: - Remote Actions

    func testActionKindsAreSpelledAsTheMacReadsThem() {
        XCTAssertEqual(
            YapRemoteMacActionKind.allCases.map(\.rawValue),
            ["startMeeting", "stopSession", "togglePause", "markMoment", "catchUp"]
        )
        for kind in YapRemoteMacActionKind.allCases {
            XCTAssertFalse(kind.title.isEmpty)
            XCTAssertFalse(kind.symbolName.isEmpty)
        }
    }

    func testActionRequestRoundTrips() throws {
        let mark = YapRemoteMacActionRequest(action: .markMoment)
        XCTAssertEqual(try roundTrip(mark), mark)
        let markBody = try object(JSONEncoder().encode(mark))
        XCTAssertEqual(markBody["action"] as? String, "markMoment")
        XCTAssertNil(markBody["windowMinutes"])

        let catchUp = YapRemoteMacActionRequest(action: .catchUp, windowMinutes: 15)
        XCTAssertEqual(try roundTrip(catchUp), catchUp)
        XCTAssertEqual(try object(JSONEncoder().encode(catchUp))["windowMinutes"] as? Int, 15)
    }

    func testActionResponseRoundTrips() throws {
        let response = YapRemoteMacActionResponse(
            ok: true,
            message: "Meeting started",
            status: YapRemoteMacStatus(macName: "Mac Studio", mode: .meeting, startedAt: 44)
        )
        XCTAssertEqual(try roundTrip(response), response)

        let refused = try decode(YapRemoteMacActionResponse.self, #"{"ok":false,"message":"No meeting is running"}"#)
        XCTAssertFalse(refused.ok)
        XCTAssertEqual(refused.message, "No meeting is running")
        XCTAssertNil(refused.status)

        // Without `ok` there is no telling whether it was done.
        XCTAssertThrowsError(try decode(YapRemoteMacActionResponse.self, #"{"message":"hm"}"#))
    }

    // MARK: - Streaming Compute Models

    func testStreamChunkRequestRoundTrips() throws {
        let audio = Data([0x01, 0x02, 0x03, 0x04])
        let chunk = YapComputeStreamChunkRequest(
            sessionId: "s-1",
            seq: 3,
            mode: .meeting,
            audioBase64: audio.base64EncodedString(),
            isSpeech: false
        )
        XCTAssertEqual(try roundTrip(chunk), chunk)
        XCTAssertEqual(chunk.audio, audio)

        let body = try object(JSONEncoder().encode(chunk))
        XCTAssertEqual(Set(body.keys), ["sessionId", "seq", "mode", "format", "sampleRate", "audioBase64", "isSpeech"])
        XCTAssertEqual(body["sessionId"] as? String, "s-1")
        XCTAssertEqual(body["seq"] as? Int, 3)
        XCTAssertEqual(body["mode"] as? String, "meeting")
        XCTAssertEqual(body["format"] as? String, "pcm16k")
        XCTAssertEqual(body["sampleRate"] as? Int, 16_000)
        XCTAssertEqual(body["isSpeech"] as? Bool, false)

        XCTAssertEqual(YapComputeStreamMode.allCases.map(\.rawValue), ["dictation", "ambient", "meeting"])
    }

    func testStreamChunkResponseRoundTrips() throws {
        let response = try decode(
            YapComputeStreamChunkResponse.self,
            #"{"sessionId":"s-1","seq":3,"partialText":"on fri","text":"Ship it","acceptedBytes":32000,"# +
                #""bufferedSeconds":0.4,"durationSeconds":4.0,"elapsedMs":61.6}"#
        )
        XCTAssertEqual(response.sessionId, "s-1")
        XCTAssertEqual(response.seq, 3)
        XCTAssertEqual(response.partialText, "on fri")
        XCTAssertEqual(response.text, "Ship it")
        XCTAssertEqual(response.acceptedBytes, 32_000)
        XCTAssertEqual(response.bufferedSeconds, 0.4)
        XCTAssertEqual(response.durationSeconds, 4.0)
        // A Mac that sends fractions is rounded.
        XCTAssertEqual(response.elapsedMs, 62)
        XCTAssertEqual(response.liveText, "Ship it on fri")
        XCTAssertEqual(try roundTrip(response), response)

        // Only the piece it answers is required.
        let bare = try decode(YapComputeStreamChunkResponse.self, #"{"sessionId":"s-1","seq":0}"#)
        XCTAssertNil(bare.partialText)
        XCTAssertEqual(bare.acceptedBytes, 0)
        XCTAssertEqual(bare.liveText, "")
        XCTAssertThrowsError(try decode(YapComputeStreamChunkResponse.self, #"{"text":"hello"}"#))
    }

    func testStreamFinishRoundTrips() throws {
        let request = YapComputeStreamFinishRequest(sessionId: "s-1", mode: .dictation, applyPolish: true, language: "en-IN")
        XCTAssertEqual(try roundTrip(request), request)
        let body = try object(JSONEncoder().encode(request))
        XCTAssertEqual(body["applyPolish"] as? Bool, true)
        XCTAssertEqual(body["language"] as? String, "en-IN")
        XCTAssertNil(try object(JSONEncoder().encode(YapComputeStreamFinishRequest(sessionId: "s")))["language"])

        let polished = try decode(
            YapComputeStreamFinishResponse.self,
            #"{"sessionId":"s-1","rawText":"um ship it friday","polishedText":"Ship it on Friday.","# +
                #""modelUsed":"Gemma 4 E2B (MLX)","elapsedMs":412}"#
        )
        XCTAssertEqual(polished.rawText, "um ship it friday")
        XCTAssertEqual(polished.polishedText, "Ship it on Friday.")
        XCTAssertEqual(polished.modelUsed, "Gemma 4 E2B (MLX)")
        XCTAssertEqual(polished.elapsedMs, 412)
        XCTAssertTrue(polished.polishApplied)
        XCTAssertEqual(polished.finalText, "Ship it on Friday.")
        XCTAssertEqual(try roundTrip(polished), polished)

        // No polish, or an empty one: what was heard is the text.
        let raw = try decode(YapComputeStreamFinishResponse.self, #"{"sessionId":"s-1","rawText":"ship it","polishedText":" "}"#)
        XCTAssertFalse(raw.polishApplied)
        XCTAssertEqual(raw.finalText, "ship it")

        // An answer with no text at all is not an answer.
        XCTAssertThrowsError(try decode(YapComputeStreamFinishResponse.self, #"{"sessionId":"s-1","modelUsed":"x"}"#))
    }

    func testStreamCancelAndCapabilitiesRoundTrip() throws {
        let cancel = YapComputeStreamCancelRequest(sessionId: "s-9")
        XCTAssertEqual(try roundTrip(cancel), cancel)
        XCTAssertEqual(try object(JSONEncoder().encode(cancel))["sessionId"] as? String, "s-9")

        // Read from the answer `YapMacComputeCapabilities` is read from.
        let body = #"{"enabled":true,"macName":"Mac Studio","asrReady":true,"supportsStreaming":true}"#
        XCTAssertTrue(try decode(YapComputeStreamCapabilities.self, body).supportsStreaming)
        XCTAssertTrue(try decode(YapMacComputeCapabilities.self, body).isUsable)
        // A Mac from before streams does not say, and does not stream.
        XCTAssertFalse(try decode(YapComputeStreamCapabilities.self, #"{"enabled":true}"#).supportsStreaming)
        XCTAssertEqual(try roundTrip(YapComputeStreamCapabilities(supportsStreaming: true)).supportsStreaming, true)
    }

    // MARK: - The API: Authorization, Paths and Queries

    func testFetchRemoteStatusSendsTheBearerTokenAndItsQuery() async throws {
        let body = meetingStatus
        let transport = RecordingTransport { _, _ in YapHTTPResponse(status: 200, body: Data(body.utf8)) }
        let api = YapRemoteMacAPI(transport: transport)

        let status = try await api.fetchRemoteStatus(from: studio())
        XCTAssertEqual(status.mode, .meeting)
        XCTAssertEqual(status.recentLine, "Let's ship it on Friday.")

        let sent = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(sent.method, "GET")
        XCTAssertEqual(sent.path, "/v1/remote/status?windowMinutes=5&includeCatchUp=false")
        XCTAssertEqual(sent.authorization, "Bearer studio-token")
        XCTAssertTrue(sent.body.isEmpty)
        // The Bonjour service is where a Mac on this network is looked for first.
        XCTAssertEqual(sent.host, "Mac Studio")
    }

    func testFetchRemoteStatusAsksForCatchUpAndKeepsTheWindowSensible() async throws {
        let transport = RecordingTransport { _, _ in YapHTTPResponse(status: 200, body: Data(#"{"mode":"idle"}"#.utf8)) }
        let api = YapRemoteMacAPI(transport: transport)

        _ = try await api.fetchRemoteStatus(from: studio(), windowMinutes: 15, includeCatchUp: true)
        _ = try await api.fetchRemoteStatus(from: studio(), windowMinutes: 0)
        _ = try await api.fetchRemoteStatus(from: studio(), windowMinutes: 9_999, includeCatchUp: true)
        XCTAssertEqual(transport.paths, [
            "/v1/remote/status?windowMinutes=15&includeCatchUp=true",
            "/v1/remote/status?windowMinutes=1&includeCatchUp=false",
            "/v1/remote/status?windowMinutes=120&includeCatchUp=true"
        ])
    }

    func testAStatusWithoutANameIsTheMacThatWasAsked() async throws {
        let transport = RecordingTransport { _, _ in YapHTTPResponse(status: 200, body: Data(#"{"mode":"ambient","startedAt":7}"#.utf8)) }
        let status = try await YapRemoteMacAPI(transport: transport).fetchRemoteStatus(from: studio())
        XCTAssertEqual(status.macName, "Mac Studio")
        XCTAssertEqual(status.macId, studioID.uuidString)
        XCTAssertEqual(status.mode, .ambient)
    }

    // MARK: - The API: Local Network First, Then Tailscale

    func testFallsBackFromTheLocalNetworkToTailscale() async throws {
        let tailscale = tailscaleHost
        let body = meetingStatus
        // Away from home: neither the Bonjour service nor the local address is there.
        let transport = RecordingTransport { host, _ in
            guard host == tailscale else { throw YapPeerSyncError.unreachable("no route to \(host)") }
            return YapHTTPResponse(status: 200, body: Data(body.utf8))
        }
        let api = YapRemoteMacAPI(transport: transport)

        let status = try await api.fetchRemoteStatus(from: studio())
        XCTAssertEqual(status.mode, .meeting)
        XCTAssertEqual(transport.hosts, ["Mac Studio", lanHost, tailscaleHost])
        XCTAssertEqual(api.lastReachedEndpoint(for: studioID)?.name, tailscaleHost)
        XCTAssertEqual(api.lastTransport(for: studio()), .tailscale)

        // The address that answered is asked first from then on.
        _ = try await api.fetchRemoteStatus(from: studio())
        XCTAssertEqual(transport.hosts, ["Mac Studio", lanHost, tailscaleHost, tailscaleHost])
    }

    func testTheLastWorkingAddressIsTriedFirst() async throws {
        var mac = studio()
        mac.lastWorkingEndpoint = YapSyncEndpoint(host: tailscaleHost)
        let transport = RecordingTransport { _, _ in YapHTTPResponse(status: 200, body: Data(#"{"mode":"idle"}"#.utf8)) }
        _ = try await YapRemoteMacAPI(transport: transport).fetchRemoteStatus(from: mac)
        XCTAssertEqual(transport.hosts, [tailscaleHost])
    }

    func testAnAddressThatWentAwayIsForgotten() async throws {
        let home = LockedFlag(true)
        let lan = lanHost
        let transport = RecordingTransport { host, _ in
            let reachable = home.value ? (host == "Mac Studio") : (host == lan)
            guard reachable else { throw YapPeerSyncError.unreachable("gone") }
            return YapHTTPResponse(status: 200, body: Data(#"{"mode":"idle"}"#.utf8))
        }
        let api = YapRemoteMacAPI(transport: transport)
        _ = try await api.fetchRemoteStatus(from: studio())
        XCTAssertEqual(api.lastTransport(for: studio()), .wifi)

        home.value = false
        _ = try await api.fetchRemoteStatus(from: studio())
        XCTAssertEqual(api.lastReachedEndpoint(for: studioID)?.name, lanHost)
    }

    func testAMacOutOfReachEverywhereIsUnreachable() async {
        let transport = RecordingTransport { _, _ in throw YapPeerSyncError.unreachable("nobody home") }
        let api = YapRemoteMacAPI(transport: transport)
        await assertThrows(.unreachable) { try await api.fetchRemoteStatus(from: self.studio()) }
        XCTAssertEqual(transport.hosts, ["Mac Studio", lanHost, tailscaleHost])
        XCTAssertNil(api.lastReachedEndpoint(for: studioID))
    }

    func testARequestThatWasTakenIsNeverSentToAnotherAddress() async {
        // The local address took the request and went quiet. A second "pause" over
        // Tailscale would resume.
        let transport = RecordingTransport { _, _ in throw YapPeerSyncError.timedOut }
        let api = YapRemoteMacAPI(transport: transport)
        await assertThrows(.timeout) { try await api.sendRemoteAction(.togglePause, to: self.studio()) }
        XCTAssertEqual(transport.requests.count, 1)

        // Nor is an answer that says no followed by a second try.
        let busy = RecordingTransport { _, _ in
            YapHTTPResponse(status: 503, body: Data(#"{"code":"busy"}"#.utf8))
        }
        let busyAPI = YapRemoteMacAPI(transport: busy)
        await assertThrows(.busy) { try await busyAPI.fetchRemoteStatus(from: self.studio()) }
        XCTAssertEqual(busy.requests.count, 1)
        // It answered, even if only to say no: the address is good.
        XCTAssertEqual(busyAPI.lastReachedEndpoint(for: studioID)?.name, "Mac Studio")
    }

    // MARK: - The API: What Goes Wrong

    func testFailuresReadAsTheyDoForCompute() async {
        let cases: [(Int, String, YapComputeFailure)] = [
            (401, "{}", .unauthorized),
            (403, #"{"code":"disabled"}"#, .disabled),
            (404, "{}", .unsupported),
            (503, #"{"code":"busy"}"#, .busy),
            (503, #"{"code":"unavailable"}"#, .unavailable),
            (504, "{}", .timeout),
            (500, "{}", .server(500)),
            (200, "not json", .badResponse)
        ]
        for (code, body, expected) in cases {
            let transport = RecordingTransport { _, _ in YapHTTPResponse(status: code, body: Data(body.utf8)) }
            let api = YapRemoteMacAPI(transport: transport)
            await assertThrows(expected) { try await api.fetchRemoteStatus(from: self.studio()) }
            await assertThrows(expected) {
                try await api.sendStreamChunk(YapComputeStreamChunkRequest(sessionId: "s", seq: 0, audioBase64: ""), to: self.studio())
            }
            await assertThrows(expected) {
                try await api.finishStream(YapComputeStreamFinishRequest(sessionId: "s"), on: self.studio())
            }
        }
    }

    func testAMacWithoutATokenIsNotAsked() async {
        let transport = RecordingTransport { _, _ in YapHTTPResponse(status: 200, body: Data("{}".utf8)) }
        let api = YapRemoteMacAPI(transport: transport)
        await assertThrows(.unauthorized) { try await api.fetchRemoteStatus(from: self.studio(token: "")) }
        await assertThrows(.unauthorized) { try await api.sendRemoteAction(.stopSession, to: self.studio(token: "")) }
        XCTAssertTrue(transport.requests.isEmpty)

        // And one with no address is out of reach.
        let nowhere = YapPairedMac(id: miniID, macName: "Mac mini", token: "t")
        await assertThrows(.unreachable) { try await api.fetchRemoteStatus(from: nowhere) }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    // MARK: - The API: Actions

    func testSendRemoteActionPostsTheAction() async throws {
        let transport = RecordingTransport { _, _ in
            YapHTTPResponse(status: 200, body: Data(#"{"ok":true,"message":"Marked","status":{"mode":"meeting","startedAt":9,"markCount":3}}"#.utf8))
        }
        let api = YapRemoteMacAPI(transport: transport)

        let response = try await api.sendRemoteAction(.markMoment, to: studio())
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.message, "Marked")
        XCTAssertEqual(response.status?.markCount, 3)
        XCTAssertEqual(response.status?.macName, "Mac Studio")

        let sent = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(sent.method, "POST")
        XCTAssertEqual(sent.path, "/v1/remote/action")
        XCTAssertEqual(sent.authorization, "Bearer studio-token")
        let body = try object(sent.body)
        XCTAssertEqual(body["action"] as? String, "markMoment")
        // A window means nothing to a mark, even when one is passed.
        XCTAssertNil(body["windowMinutes"])
        _ = try await api.sendRemoteAction(.stopSession, windowMinutes: 10, to: studio())
        XCTAssertNil(try object(transport.requests[1].body)["windowMinutes"])
    }

    func testCatchUpCarriesItsWindow() async throws {
        let transport = RecordingTransport { _, _ in
            YapHTTPResponse(status: 200, body: Data(#"{"ok":true,"status":{"mode":"ambient","catchUpWindowMinutes":10,"catchUpBullets":["One","Two"]}}"#.utf8))
        }
        let api = YapRemoteMacAPI(transport: transport)

        let response = try await api.sendRemoteAction(.catchUp, windowMinutes: 10, to: studio())
        XCTAssertEqual(response.status?.catchUpBullets, ["One", "Two"])
        XCTAssertEqual(try object(transport.requests[0].body)["windowMinutes"] as? Int, 10)

        // Five minutes when none is given.
        _ = try await api.sendRemoteAction(.catchUp, to: studio())
        XCTAssertEqual(try object(transport.requests[1].body)["windowMinutes"] as? Int, 5)
        XCTAssertEqual(try object(transport.requests[1].body)["action"] as? String, "catchUp")
    }

    func testARefusalWithAReasonIsAnAnswer() async throws {
        let said = RecordingTransport { _, _ in
            YapHTTPResponse(status: 200, body: Data(#"{"ok":false,"message":"No meeting is running"}"#.utf8))
        }
        let quiet = try await YapRemoteMacAPI(transport: said).sendRemoteAction(.stopSession, to: studio())
        XCTAssertFalse(quiet.ok)
        XCTAssertEqual(quiet.message, "No meeting is running")

        // The same under a status of its own.
        let conflict = RecordingTransport { _, _ in
            YapHTTPResponse(status: 409, body: Data(#"{"ok":false,"message":"A meeting is already running"}"#.utf8))
        }
        let refused = try await YapRemoteMacAPI(transport: conflict).sendRemoteAction(.startMeeting, to: studio())
        XCTAssertFalse(refused.ok)
        XCTAssertEqual(refused.message, "A meeting is already running")

        // A status with nothing to read in it is a failure.
        let broken = RecordingTransport { _, _ in YapHTTPResponse(status: 409, body: Data()) }
        let brokenAPI = YapRemoteMacAPI(transport: broken)
        await assertThrows(.server(409)) { try await brokenAPI.sendRemoteAction(.startMeeting, to: self.studio()) }
    }

    // MARK: - The API: Streams

    func testAStreamIsSentPieceByPieceFinishedAndCancelled() async throws {
        let transport = RecordingTransport { _, request in
            switch request.path {
            case "/v1/compute/stream/chunk":
                let chunk = try JSONDecoder().decode(YapComputeStreamChunkRequest.self, from: request.body)
                let reply = YapComputeStreamChunkResponse(
                    sessionId: chunk.sessionId,
                    seq: chunk.seq,
                    partialText: "piece \(chunk.seq)",
                    acceptedBytes: chunk.audio?.count ?? 0
                )
                return YapHTTPResponse(status: 200, body: try JSONEncoder().encode(reply))
            case "/v1/compute/stream/finish":
                return YapHTTPResponse(status: 200, body: Data(#"{"rawText":"ship it","polishedText":"Ship it.","modelUsed":"Gemma"}"#.utf8))
            case "/v1/compute/stream/cancel":
                return YapHTTPResponse(status: 200, body: Data(#"{"ok":true}"#.utf8))
            default:
                return YapHTTPResponse(status: 404)
            }
        }
        let api = YapRemoteMacAPI(transport: transport)
        var chunker = YapAudioStreamChunker(sessionId: "dictation-1")

        for chunk in chunker.append([Float](repeating: 0.25, count: 32_000)) {
            let reply = try await api.sendStreamChunk(chunk, to: studio())
            XCTAssertEqual(reply.seq, chunk.seq)
            XCTAssertEqual(reply.sessionId, "dictation-1")
            XCTAssertEqual(reply.acceptedBytes, 32_000)
            XCTAssertEqual(reply.partialText, "piece \(chunk.seq)")
        }
        let finished = try await api.finishStream(
            YapComputeStreamFinishRequest(sessionId: "dictation-1", applyPolish: true),
            on: studio()
        )
        XCTAssertEqual(finished.finalText, "Ship it.")
        // A Mac that leaves the id out is answering the stream it was asked about.
        XCTAssertEqual(finished.sessionId, "dictation-1")
        await api.cancelStream(sessionId: "dictation-1", on: studio())

        XCTAssertEqual(transport.paths, [
            "/v1/compute/stream/chunk",
            "/v1/compute/stream/chunk",
            "/v1/compute/stream/finish",
            "/v1/compute/stream/cancel"
        ])
        XCTAssertTrue(transport.requests.allSatisfy { $0.method == "POST" && $0.authorization == "Bearer studio-token" })
        XCTAssertEqual(try object(transport.requests[2].body)["applyPolish"] as? Bool, true)
        XCTAssertEqual(try object(transport.requests[3].body)["sessionId"] as? String, "dictation-1")
    }

    func testCancellingAStreamNeverFails() async {
        let transport = RecordingTransport { _, _ in throw YapPeerSyncError.unreachable("gone") }
        let api = YapRemoteMacAPI(transport: transport)
        await api.cancelStream(sessionId: "s", on: studio())
        await api.cancelStream(sessionId: "s", on: studio(token: ""))
        XCTAssertEqual(transport.requests.count, 3)
    }

    func testThinClientReadinessIsReadFromCapabilities() async {
        func readiness(_ status: Int, _ body: String) async -> YapThinClientMacReadiness {
            let transport = RecordingTransport { _, request in
                XCTAssertEqual(request.path, "/v1/compute/capabilities")
                return YapHTTPResponse(status: status, body: Data(body.utf8))
            }
            return await YapRemoteMacAPI(transport: transport).fetchThinClientReadiness(of: studio())
        }

        let streams = await readiness(200, #"{"enabled":true,"macName":"Mac Studio","asrReady":true,"supportsStreaming":true}"#)
        XCTAssertTrue(streams.isReachable)
        XCTAssertTrue(streams.isComputeReady)
        XCTAssertTrue(streams.supportsStreaming)
        XCTAssertTrue(streams.canCompute)

        let older = await readiness(200, #"{"enabled":true,"macName":"Mac Studio","asrReady":true}"#)
        XCTAssertTrue(older.canCompute)
        XCTAssertFalse(older.supportsStreaming)

        let busy = await readiness(200, #"{"enabled":true,"macName":"Mac Studio","asrReady":true,"supportsStreaming":true,"busy":true}"#)
        XCTAssertTrue(busy.isBusy)
        XCTAssertFalse(busy.canCompute)

        let off = await readiness(403, #"{"code":"disabled"}"#)
        XCTAssertTrue(off.isReachable)
        XCTAssertFalse(off.canCompute)

        let gone = RecordingTransport { _, _ in throw YapPeerSyncError.unreachable("gone") }
        let unreachable = await YapRemoteMacAPI(transport: gone).fetchThinClientReadiness(of: studio())
        XCTAssertFalse(unreachable.isReachable)
        XCTAssertFalse(unreachable.canCompute)
    }

    // MARK: - Showing a Mac's Session: the Switch and Dismissals

    func testTheMirrorIsOnUntilSwitchedOff() {
        let (defaults, cleanUp) = makeDefaults()
        defer { cleanUp() }

        XCTAssertEqual(YapRemoteLiveMirrorPreference.enabledKey, "yap.remoteMacLiveActivityEnabled")
        // Never written: on.
        XCTAssertNil(defaults.object(forKey: "yap.remoteMacLiveActivityEnabled"))
        var preference = YapRemoteLiveMirrorPreference.load(from: defaults)
        XCTAssertTrue(preference.isEnabled)
        XCTAssertTrue(preference.shouldMirror(macID: "mac", sessionStartedAt: 100))

        preference.setEnabled(false)
        preference.save(to: defaults)
        XCTAssertEqual(defaults.object(forKey: "yap.remoteMacLiveActivityEnabled") as? Bool, false)
        let reloaded = YapRemoteLiveMirrorPreference.load(from: defaults)
        XCTAssertFalse(reloaded.isEnabled)
        XCTAssertFalse(reloaded.shouldMirror(macID: "mac", sessionStartedAt: 100))
        XCTAssertFalse(reloaded.shouldMirror(macID: studioID, status: status(.meeting)))
    }

    func testADismissedSessionStaysDismissedUntilTheNextOneStarts() {
        let mac = studioID.uuidString
        let sessionA: Double = 1_766_200_000
        let sessionB: Double = 1_766_203_600
        var preference = YapRemoteLiveMirrorPreference()

        XCTAssertTrue(preference.shouldMirror(macID: mac, sessionStartedAt: sessionA))
        preference.dismiss(macID: mac, sessionStartedAt: sessionA)
        XCTAssertEqual(preference.dismissedSessionStartedAtByMac, [mac: sessionA])

        // Session A is still running on the Mac: every status says so, and none brings it back.
        XCTAssertFalse(preference.shouldMirror(macID: mac, sessionStartedAt: sessionA))
        XCTAssertFalse(preference.shouldMirror(macID: mac, sessionStartedAt: sessionA + 0.4))
        XCTAssertFalse(preference.note(status(.meeting, startedAt: sessionA), macID: mac))
        XCTAssertFalse(preference.shouldMirror(macID: studioID, status: status(.meeting, startedAt: sessionA)))
        // Pausing it is not ending it.
        var paused = status(.meeting, startedAt: sessionA)
        paused.isPaused = true
        XCTAssertFalse(preference.note(paused, macID: mac))
        XCTAssertFalse(preference.shouldMirror(macID: studioID, status: paused))

        // Another Mac was never dismissed.
        XCTAssertTrue(preference.shouldMirror(macID: bookID.uuidString, sessionStartedAt: sessionA))

        // Session B starts on the same Mac: it is shown, and the old dismissal is gone.
        XCTAssertTrue(preference.shouldMirror(macID: mac, sessionStartedAt: sessionB))
        XCTAssertTrue(preference.note(status(.meeting, startedAt: sessionB), macID: mac))
        XCTAssertEqual(preference.dismissedSessionStartedAtByMac, [:])
        XCTAssertTrue(preference.shouldMirror(macID: studioID, status: status(.meeting, startedAt: sessionB)))
    }

    func testTheEndOfASessionEndsItsDismissal() {
        let mac = studioID.uuidString
        var preference = YapRemoteLiveMirrorPreference()
        preference.dismiss(macID: mac, sessionStartedAt: 500)

        XCTAssertTrue(preference.note(status(.idle), macID: mac))
        XCTAssertEqual(preference.dismissedSessionStartedAtByMac, [:])
        XCTAssertFalse(preference.note(status(.idle), macID: mac))
        // Whatever starts next is shown, even at the very same second on a Mac whose clock
        // was set back.
        XCTAssertTrue(preference.shouldMirror(macID: mac, sessionStartedAt: 500))
    }

    func testADismissalWithoutAStartTimeLastsUntilIdle() {
        let mac = studioID.uuidString
        var preference = YapRemoteLiveMirrorPreference()
        preference.dismiss(macID: mac, sessionStartedAt: nil)

        XCTAssertFalse(preference.shouldMirror(macID: mac, sessionStartedAt: nil))
        XCTAssertFalse(preference.shouldMirror(macID: mac, sessionStartedAt: 900))
        XCTAssertFalse(preference.note(YapRemoteMacStatus(macName: "Mac", mode: .ambient), macID: mac))

        XCTAssertTrue(preference.note(status(.idle), macID: mac))
        XCTAssertTrue(preference.shouldMirror(macID: mac, sessionStartedAt: nil))
    }

    func testSwitchingTheMirrorBackOnShowsWhatIsRunning() {
        var preference = YapRemoteLiveMirrorPreference()
        preference.dismiss(macID: "mac", sessionStartedAt: 10)

        // Off and on again is asking to see it.
        preference.setEnabled(false)
        XCTAssertEqual(preference.dismissedSessionStartedAtByMac.count, 1)
        preference.setEnabled(true)
        XCTAssertTrue(preference.shouldMirror(macID: "mac", sessionStartedAt: 10))

        // Setting it to what it already is changes nothing.
        preference.dismiss(macID: "mac", sessionStartedAt: 10)
        preference.setEnabled(true)
        XCTAssertFalse(preference.shouldMirror(macID: "mac", sessionStartedAt: 10))
    }

    func testDismissalsArePersistedAndPrunedToPairedMacs() throws {
        let (defaults, cleanUp) = makeDefaults()
        defer { cleanUp() }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("YapRemoteTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = YapSharedStore(customContainerURL: directory, customDefaults: defaults, enableDarwinNotifications: false)

        XCTAssertTrue(store.loadRemoteLiveMirrorPreference(defaults: defaults).isEnabled)
        store.dismissRemoteMacLiveActivity(macID: studioID, sessionStartedAt: 1_766_200_000.25, defaults: defaults)
        store.dismissRemoteMacLiveActivity(macID: bookID, sessionStartedAt: nil, defaults: defaults)

        var loaded = store.loadRemoteLiveMirrorPreference(defaults: defaults)
        XCTAssertEqual(loaded.dismissedSessionStartedAtByMac, [
            studioID.uuidString: 1_766_200_000.25,
            bookID.uuidString: YapRemoteLiveMirrorPreference.unknownSessionStart
        ])
        XCTAssertFalse(loaded.shouldMirror(macID: studioID, status: status(.meeting, startedAt: 1_766_200_000.25)))
        XCTAssertNotNil(defaults.dictionary(forKey: "yap.remoteMacLiveActivityDismissedSessions"))

        // The MacBook was unpaired.
        XCTAssertTrue(loaded.prune(to: [studio()]))
        XCTAssertEqual(Array(loaded.dismissedSessionStartedAtByMac.keys), [studioID.uuidString])
        XCTAssertFalse(loaded.prune(to: [studio()]))

        store.setRemoteMacLiveActivityEnabled(false, defaults: defaults)
        XCTAssertFalse(store.loadRemoteLiveMirrorPreference(defaults: defaults).isEnabled)
        store.setRemoteMacLiveActivityEnabled(true, defaults: defaults)
        let back = store.loadRemoteLiveMirrorPreference(defaults: defaults)
        XCTAssertTrue(back.isEnabled)
        XCTAssertEqual(back.dismissedSessionStartedAtByMac, [:])
        XCTAssertNil(defaults.dictionary(forKey: "yap.remoteMacLiveActivityDismissedSessions"))

        XCTAssertEqual(try roundTrip(loaded), loaded)
        XCTAssertTrue(try decode(YapRemoteLiveMirrorPreference.self, "{}").isEnabled)
    }

    // MARK: - Finding the Mac With a Session

    /// What each Mac answers, changeable between rounds.
    private final class Script: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [UUID: Result<YapRemoteMacStatus, YapComputeFailure>] = [:]
        private var asked: [UUID] = []

        func set(_ id: UUID, _ answer: Result<YapRemoteMacStatus, YapComputeFailure>) {
            lock.lock()
            answers[id] = answer
            lock.unlock()
        }

        var askedIDs: [UUID] {
            lock.lock()
            defer { lock.unlock() }
            return asked
        }

        func fetch(_ mac: YapPairedMac) throws -> YapRemoteMacStatus {
            lock.lock()
            asked.append(mac.id)
            let answer = answers[mac.id] ?? .failure(.unreachable)
            lock.unlock()
            return try answer.get()
        }
    }

    private final class LockedFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Bool

        init(_ value: Bool) { stored = value }

        var value: Bool {
            get { lock.lock(); defer { lock.unlock() }; return stored }
            set { lock.lock(); stored = newValue; lock.unlock() }
        }
    }

    private func poller(_ script: Script, grace: TimeInterval = 20) -> YapRemoteMacSessionPoller {
        YapRemoteMacSessionPoller(grace: grace) { mac in try script.fetch(mac) }
    }

    func testThePollerFindsTheMacWithASession() async {
        let script = Script()
        script.set(studioID, .success(status(.idle, name: "Mac Studio")))
        script.set(bookID, .success(status(.meeting, startedAt: 700, name: "MacBook Pro")))
        script.set(miniID, .failure(.unreachable))

        let result = await poller(script).poll(
            macs: [studio(), book(), mini()],
            preference: YapRemoteLiveMirrorPreference()
        )
        XCTAssertEqual(Set(script.askedIDs), [studioID, bookID, miniID])
        XCTAssertEqual(result.sessions.map(\.macID), [bookID])
        XCTAssertEqual(result.mirrored?.macID, bookID)
        XCTAssertEqual(result.mirrored?.macName, "MacBook Pro")
        XCTAssertEqual(result.mirrored?.status.mode, .meeting)
        XCTAssertEqual(result.mirrored?.isStale, false)
        XCTAssertEqual(result.idleMacIDs, [studioID])
        XCTAssertEqual(result.failures, [miniID: .unreachable])
        XCTAssertTrue(result.hasActiveSession)
        XCTAssertFalse(result.preferenceChanged)
    }

    func testThePollerAsksMacsInPriorityOrderAndOnlyThoseWithAToken() async {
        let targets = YapRemoteMacSessionPoller.targets(
            [studio(), book(token: ""), mini()],
            priority: [miniID, bookID, studioID]
        )
        XCTAssertEqual(targets.map(\.id), [miniID, studioID])
        // Without a priority: in the order they were paired. Compute being off plays no part.
        var quiet = studio()
        quiet.computeEnabled = false
        XCTAssertEqual(YapRemoteMacSessionPoller.targets([mini(), quiet, book()], priority: []).map(\.id), [studioID, bookID, miniID])

        let script = Script()
        script.set(studioID, .success(status(.ambient, startedAt: 1, name: "Mac Studio")))
        script.set(miniID, .success(status(.ambient, startedAt: 2, name: "Mac mini")))
        let result = await poller(script).poll(
            macs: [studio(), book(token: ""), mini()],
            priority: [miniID, bookID, studioID],
            preference: YapRemoteLiveMirrorPreference()
        )
        XCTAssertFalse(script.askedIDs.contains(bookID))
        // Two Macs listening: both are found, the one that is asked first is shown.
        XCTAssertEqual(result.sessions.map(\.macID), [miniID, studioID])
        XCTAssertEqual(result.mirrored?.macID, miniID)
        XCTAssertEqual(result.mirrorCandidates.map(\.macID), [miniID, studioID])
    }

    func testAMeetingIsShownBeforeAmbientOnAnotherMac() async {
        let script = Script()
        script.set(studioID, .success(status(.ambient, startedAt: 1, name: "Mac Studio")))
        script.set(bookID, .success(status(.meeting, startedAt: 2, name: "MacBook Pro")))
        let result = await poller(script).poll(macs: [studio(), book()], preference: YapRemoteLiveMirrorPreference())
        XCTAssertEqual(result.sessions.map(\.macID), [studioID, bookID])
        XCTAssertEqual(result.mirrorCandidates.map(\.macID), [bookID, studioID])
        XCTAssertEqual(result.mirrored?.status.mode, .meeting)
    }

    func testThePollerRespectsTheSwitchAndADismissedSession() async {
        let script = Script()
        script.set(studioID, .success(status(.meeting, startedAt: 700, name: "Mac Studio")))
        let poller = poller(script)

        // Switched off: the session is known, and nothing is shown.
        let off = await poller.poll(macs: [studio()], preference: YapRemoteLiveMirrorPreference(isEnabled: false))
        XCTAssertEqual(off.sessions.map(\.macID), [studioID])
        XCTAssertNil(off.mirrored)

        // Dismissed: the same.
        var preference = YapRemoteLiveMirrorPreference()
        preference.dismiss(macID: studioID.uuidString, sessionStartedAt: 700)
        let dismissed = await poller.poll(macs: [studio()], preference: preference)
        XCTAssertEqual(dismissed.sessions.count, 1)
        XCTAssertNil(dismissed.mirrored)
        XCTAssertFalse(dismissed.preferenceChanged)
        XCTAssertEqual(dismissed.preference, preference)

        // A Mac that does not answer has not ended anything: the dismissal stands.
        script.set(studioID, .failure(.unreachable))
        let silent = await poller.poll(macs: [studio()], preference: preference)
        XCTAssertNil(silent.mirrored)
        XCTAssertFalse(silent.preferenceChanged)
        XCTAssertEqual(silent.preference.dismissedSessionStartedAtByMac.count, 1)

        // The Mac starts another meeting: shown, and the dismissal is dropped.
        script.set(studioID, .success(status(.meeting, startedAt: 4_300, name: "Mac Studio")))
        let next = await poller.poll(macs: [studio()], preference: preference)
        XCTAssertEqual(next.mirrored?.status.startedAt, 4_300)
        XCTAssertTrue(next.preferenceChanged)
        XCTAssertEqual(next.preference.dismissedSessionStartedAtByMac, [:])
    }

    func testADismissedMacDoesNotHideAnother() async {
        let script = Script()
        script.set(studioID, .success(status(.meeting, startedAt: 10, name: "Mac Studio")))
        script.set(bookID, .success(status(.ambient, startedAt: 20, name: "MacBook Pro")))
        var preference = YapRemoteLiveMirrorPreference()
        preference.dismiss(macID: studioID.uuidString, sessionStartedAt: 10)
        // A dismissal for a Mac that is no longer paired is cleared away.
        preference.dismiss(macID: miniID.uuidString, sessionStartedAt: 30)

        let result = await poller(script).poll(macs: [studio(), book()], preference: preference)
        XCTAssertEqual(result.mirrored?.macID, bookID)
        XCTAssertTrue(result.preferenceChanged)
        XCTAssertEqual(Array(result.preference.dismissedSessionStartedAtByMac.keys), [studioID.uuidString])
    }

    func testOneMissedAnswerDoesNotEndASession() async {
        let script = Script()
        script.set(studioID, .success(status(.meeting, startedAt: 700, name: "Mac Studio")))
        let poller = poller(script, grace: 20)
        let start = Date(timeIntervalSince1970: 10_000)
        let preference = YapRemoteLiveMirrorPreference()

        let first = await poller.poll(macs: [studio()], preference: preference, now: start)
        XCTAssertEqual(first.mirrored?.isStale, false)

        // The Mac goes quiet. What it said a moment ago still stands.
        script.set(studioID, .failure(.timeout))
        let soon = await poller.poll(macs: [studio()], preference: preference, now: start.addingTimeInterval(5))
        XCTAssertEqual(soon.mirrored?.macID, studioID)
        XCTAssertEqual(soon.mirrored?.isStale, true)
        XCTAssertEqual(soon.failures, [studioID: .timeout])

        // Still quiet after the grace: the session is let go.
        let later = await poller.poll(macs: [studio()], preference: preference, now: start.addingTimeInterval(21))
        XCTAssertNil(later.mirrored)
        XCTAssertTrue(later.sessions.isEmpty)
        // And it does not come back by itself.
        let after = await poller.poll(macs: [studio()], preference: preference, now: start.addingTimeInterval(22))
        XCTAssertTrue(after.sessions.isEmpty)
    }

    func testARefusedTokenEndsTheSessionAtOnce() async {
        let script = Script()
        script.set(studioID, .success(status(.meeting, startedAt: 700, name: "Mac Studio")))
        let poller = poller(script)
        let start = Date(timeIntervalSince1970: 10_000)
        _ = await poller.poll(macs: [studio()], preference: YapRemoteLiveMirrorPreference(), now: start)

        script.set(studioID, .failure(.unauthorized))
        let refused = await poller.poll(macs: [studio()], preference: YapRemoteLiveMirrorPreference(), now: start.addingTimeInterval(1))
        XCTAssertTrue(refused.sessions.isEmpty)
        XCTAssertEqual(refused.failures, [studioID: .unauthorized])

        XCTAssertTrue(YapRemoteMacSessionSelector.isPassing(.unreachable))
        XCTAssertTrue(YapRemoteMacSessionSelector.isPassing(.busy))
        XCTAssertFalse(YapRemoteMacSessionSelector.isPassing(.unsupported))
    }

    func testAnUnpairedMacIsForgottenAndPollIntervalsFollowTheSession() async {
        let script = Script()
        script.set(studioID, .success(status(.meeting, startedAt: 700, name: "Mac Studio")))
        let poller = poller(script)
        let start = Date(timeIntervalSince1970: 10_000)
        _ = await poller.poll(macs: [studio()], preference: YapRemoteLiveMirrorPreference(), now: start)

        // Unpaired, paired again, and not answering: nothing of the old session is left.
        _ = await poller.poll(macs: [], preference: YapRemoteLiveMirrorPreference(), now: start.addingTimeInterval(1))
        script.set(studioID, .failure(.unreachable))
        let again = await poller.poll(macs: [studio()], preference: YapRemoteLiveMirrorPreference(), now: start.addingTimeInterval(2))
        XCTAssertTrue(again.sessions.isEmpty)

        XCTAssertLessThan(
            YapRemoteMacTiming.pollInterval(hasActiveSession: true),
            YapRemoteMacTiming.pollInterval(hasActiveSession: false)
        )
        let session = YapRemoteMacSession(macID: studioID, macName: "Mac Studio", status: status(.meeting, startedAt: 700))
        let other = YapRemoteMacSession(macID: studioID, macName: "Mac Studio", status: status(.meeting, startedAt: 900))
        XCTAssertNotEqual(session.id, other.id)
    }

    // MARK: - This iPhone as a Thin Client

    private let now = Date(timeIntervalSince1970: 50_000)

    private func ready(_ id: UUID, streams: Bool = true, busy: Bool = false, age: TimeInterval = 5) -> YapThinClientMacReadiness {
        YapThinClientMacReadiness(
            macID: id,
            isReachable: true,
            isComputeReady: true,
            supportsStreaming: streams,
            isBusy: busy,
            checkedAt: now.addingTimeInterval(-age)
        )
    }

    private func decide(
        _ mode: YapComputeMode,
        macs: [YapPairedMac],
        readiness: [YapThinClientMacReadiness],
        fallback: Bool = true,
        priority: [UUID] = []
    ) -> YapThinClientOffloadDecision {
        YapThinClientOffloadPolicy.decide(
            preference: YapComputePreference(mode: mode, fallbackToDeviceIfUnavailable: fallback, macPriorityOrder: priority),
            pairedMacs: macs,
            readiness: Dictionary(uniqueKeysWithValues: readiness.map { ($0.macID, $0) }),
            now: now
        )
    }

    func testThisIPhoneOnlyAlwaysRunsHere() {
        // Even with a Mac in reach that streams.
        let decision = decide(.thisDeviceOnly, macs: [studio()], readiness: [ready(studioID)])
        XCTAssertEqual(decision.execution, .onDevice)
        XCTAssertFalse(decision.shouldSkipEagerLocalModelLoad)
        XCTAssertFalse(decision.prefersStreamingToMac)
        XCTAssertTrue(decision.runsOnDevice)
        XCTAssertEqual(decision.reason, .thisDeviceOnly)
        XCTAssertTrue(decision.candidateMacIDs.isEmpty)
    }

    func testNoPairedMacAlwaysRunsHere() {
        for mode in [YapComputeMode.automatic, .specificMac(studioID), .thisDeviceOnly] {
            let decision = decide(mode, macs: [], readiness: [ready(studioID)])
            XCTAssertEqual(decision.execution, .onDevice)
            XCTAssertFalse(decision.shouldSkipEagerLocalModelLoad)
        }
        XCTAssertEqual(decide(.automatic, macs: [], readiness: []).reason, .noPairedMac)
    }

    func testAutomaticStreamsToAReachableMacAndSkipsTheLocalModel() {
        let decision = decide(.automatic, macs: [studio()], readiness: [ready(studioID)])
        XCTAssertEqual(decision.execution, .streamToMac(studioID))
        XCTAssertTrue(decision.shouldSkipEagerLocalModelLoad)
        XCTAssertTrue(decision.prefersStreamingToMac)
        XCTAssertTrue(decision.fallsBackToDevice)
        XCTAssertTrue(decision.loadsLocalModelLazily)
        XCTAssertFalse(decision.runsOnDevice)
        XCTAssertEqual(decision.reason, .macReady)
        XCTAssertEqual(decision.execution.macID, studioID)
    }

    func testAMacThatDoesNotStreamStillSparesTheLocalModel() {
        // Compute is ready there: the whole recording goes over once the user stops.
        let decision = decide(.automatic, macs: [studio()], readiness: [ready(studioID, streams: false)])
        XCTAssertEqual(decision.execution, .offloadToMac(studioID))
        XCTAssertTrue(decision.shouldSkipEagerLocalModelLoad)
        XCTAssertFalse(decision.prefersStreamingToMac)
        XCTAssertTrue(decision.loadsLocalModelLazily)
    }

    func testAutomaticRunsHereWhenNoMacCanBeCountedOn() {
        let unreachable = YapThinClientMacReadiness(macID: studioID, isReachable: false, checkedAt: now)
        let notReady = YapThinClientMacReadiness(macID: studioID, isReachable: true, isComputeReady: false, supportsStreaming: true, checkedAt: now)
        let cases: [([YapThinClientMacReadiness], YapThinClientOffloadDecision.Reason)] = [
            ([], .noReachableMac),                                  // never checked
            ([unreachable], .noReachableMac),
            ([ready(studioID, age: 600)], .noReachableMac),         // checked long ago
            ([ready(studioID, age: -60)], .noReachableMac),         // a check from the future
            ([notReady], .macNotReady),                             // compute off, or no speech model
            ([ready(studioID, busy: true)], .macNotReady)
        ]
        for (readiness, reason) in cases {
            let decision = decide(.automatic, macs: [studio()], readiness: readiness)
            XCTAssertEqual(decision.execution, .onDevice, "\(reason)")
            // Nothing else will hear it: the model is warmed up as it always was.
            XCTAssertFalse(decision.shouldSkipEagerLocalModelLoad, "\(reason)")
            XCTAssertFalse(decision.loadsLocalModelLazily)
            XCTAssertEqual(decision.reason, reason)
        }
    }

    func testAutomaticFollowsPriorityAndPrefersAMacThatStreams() {
        // Both stream: the one named first.
        let both = decide(
            .automatic,
            macs: [studio(), book()],
            readiness: [ready(studioID), ready(bookID)],
            priority: [bookID, studioID]
        )
        XCTAssertEqual(both.execution, .streamToMac(bookID))
        XCTAssertEqual(both.candidateMacIDs, [bookID, studioID])

        // The first cannot stream: the second is streamed to, the first kept in reserve.
        let mixed = decide(
            .automatic,
            macs: [studio(), book()],
            readiness: [ready(studioID, streams: false), ready(bookID)],
            priority: [studioID, bookID]
        )
        XCTAssertEqual(mixed.execution, .streamToMac(bookID))
        XCTAssertEqual(mixed.candidateMacIDs, [bookID, studioID])

        // The first is out of reach: the second.
        let away = decide(.automatic, macs: [studio(), book()], readiness: [ready(bookID)], priority: [studioID, bookID])
        XCTAssertEqual(away.execution, .streamToMac(bookID))
    }

    func testAMacSwitchedOffForComputeIsNotUsed() {
        var off = studio()
        off.computeEnabled = false
        let switchedOff = decide(.automatic, macs: [off], readiness: [ready(studioID)])
        XCTAssertEqual(switchedOff.execution, .onDevice)
        XCTAssertFalse(switchedOff.shouldSkipEagerLocalModelLoad)
        XCTAssertEqual(switchedOff.reason, .noMacForCompute)

        let noToken = decide(.automatic, macs: [studio(token: "")], readiness: [ready(studioID)])
        XCTAssertEqual(noToken.execution, .onDevice)
        XCTAssertEqual(noToken.reason, .noMacForCompute)
    }

    func testASpecificMacIsTheOnlyOneAsked() {
        let chosen = decide(.specificMac(bookID), macs: [studio(), book()], readiness: [ready(studioID), ready(bookID)])
        XCTAssertEqual(chosen.execution, .streamToMac(bookID))
        XCTAssertEqual(chosen.candidateMacIDs, [bookID])
        XCTAssertTrue(chosen.shouldSkipEagerLocalModelLoad)

        // It is out of reach, and the other one is not a stand-in for it.
        let away = decide(.specificMac(bookID), macs: [studio(), book()], readiness: [ready(studioID)])
        XCTAssertEqual(away.execution, .onDevice)
        XCTAssertFalse(away.shouldSkipEagerLocalModelLoad)
        XCTAssertEqual(away.reason, .noReachableMac)

        // A Mac that is no longer paired leaves nothing waiting on it.
        let gone = decide(.specificMac(miniID), macs: [studio()], readiness: [ready(studioID)])
        XCTAssertEqual(gone.execution, .onDevice)
        XCTAssertEqual(gone.reason, .noMacForCompute)
    }

    func testASpecificMacWithoutFallbackNeverRunsHere() {
        let reachable = decide(.specificMac(studioID), macs: [studio()], readiness: [ready(studioID)], fallback: false)
        XCTAssertEqual(reachable.execution, .streamToMac(studioID))
        XCTAssertFalse(reachable.fallsBackToDevice)
        XCTAssertTrue(reachable.shouldSkipEagerLocalModelLoad)
        XCTAssertFalse(reachable.loadsLocalModelLazily)

        let away = decide(.specificMac(studioID), macs: [studio()], readiness: [], fallback: false)
        XCTAssertEqual(away.execution, .unavailable(studioID))
        XCTAssertFalse(away.runsOnDevice)
        XCTAssertNil(away.execution.macID)
        // Nothing will run here, so nothing is warmed up.
        XCTAssertTrue(away.shouldSkipEagerLocalModelLoad)
        XCTAssertFalse(away.loadsLocalModelLazily)
    }

    func testAMacThatFailsHandsTheDictationToThisIPhone() {
        let streaming = decide(.automatic, macs: [studio()], readiness: [ready(studioID)])

        // The Mac dropped out in the middle of a sentence: this iPhone loads its recognizer
        // now and reads what the chunker kept.
        let fallback = YapThinClientOffloadPolicy.afterFailure(of: streaming, streamed: true)
        XCTAssertEqual(fallback.execution, .onDevice)
        XCTAssertFalse(fallback.shouldSkipEagerLocalModelLoad)
        XCTAssertEqual(fallback.reason, .macFailed)

        // Something that already runs here has nothing to fall back from.
        XCTAssertEqual(YapThinClientOffloadPolicy.afterFailure(of: fallback, streamed: false), fallback)
    }

    func testAFailureBeforeAnyAudioTriesTheNextMac() {
        let readiness = [ready(studioID), ready(bookID, streams: false)]
        let first = decide(.automatic, macs: [studio(), book()], readiness: readiness, priority: [studioID, bookID])
        XCTAssertEqual(first.execution, .streamToMac(studioID))
        let known = Dictionary(uniqueKeysWithValues: readiness.map { ($0.macID, $0) })

        // The first never took a piece: the second gets the dictation.
        let next = YapThinClientOffloadPolicy.afterFailure(of: first, streamed: false, readiness: known)
        XCTAssertEqual(next.execution, .offloadToMac(bookID))
        XCTAssertTrue(next.shouldSkipEagerLocalModelLoad)
        XCTAssertEqual(next.candidateMacIDs, [bookID])

        // And after the last one, this iPhone.
        XCTAssertEqual(YapThinClientOffloadPolicy.afterFailure(of: next, streamed: false, readiness: known).execution, .onDevice)

        // A stream that was under way is not started over on a Mac that heard none of it.
        XCTAssertEqual(YapThinClientOffloadPolicy.afterFailure(of: first, streamed: true, readiness: known).execution, .onDevice)

        // Without "Fall back to this iPhone" there is nowhere left.
        let strict = decide(.specificMac(studioID), macs: [studio()], readiness: [ready(studioID)], fallback: false)
        let stuck = YapThinClientOffloadPolicy.afterFailure(of: strict, streamed: true)
        XCTAssertEqual(stuck.execution, .unavailable(studioID))
        XCTAssertEqual(stuck.reason, .macFailed)
    }

    func testReadinessComesFromACheckOfTheMac() {
        let probe = YapMacComputeProbeResult(
            macID: studioID,
            macName: "Mac Studio",
            endpoint: YapSyncEndpoint(host: lanHost),
            transport: .wifi,
            capabilities: YapMacComputeCapabilities(enabled: true, macName: "Mac Studio"),
            checkedAt: now
        )
        let readiness = YapThinClientMacReadiness(probe: probe, supportsStreaming: true)
        XCTAssertTrue(readiness.canCompute)
        XCTAssertTrue(readiness.supportsStreaming)
        XCTAssertTrue(readiness.isFresh(now: now.addingTimeInterval(30)))
        XCTAssertFalse(readiness.isFresh(now: now.addingTimeInterval(YapComputeTiming.knownRouteLifetime + 1)))

        let offline = YapThinClientMacReadiness(
            probe: YapMacComputeProbeResult(macID: studioID, macName: "Mac Studio", failure: .unreachable, checkedAt: now),
            supportsStreaming: true
        )
        XCTAssertFalse(offline.canCompute)
    }

    // MARK: - Cutting Audio Into a Stream

    /// A sound that is different at every sample, so nothing can be lost or swapped unseen.
    private func audio(_ count: Int, from start: Int = 0) -> [Float] {
        (start..<(start + count)).map { Float(($0 * 37) % 2_000) / 1_000 - 1 }
    }

    func testADictationIsCutIntoOneSecondPieces() throws {
        var chunker = YapAudioStreamChunker(sessionId: "s-1", mode: .dictation)
        XCTAssertEqual(chunker.configuration.samplesPerChunk, 16_000)
        let samples = audio(40_000)   // 2.5 s

        // As it comes off the microphone: uneven buffers.
        var chunks: [YapComputeStreamChunkRequest] = []
        var offset = 0
        for size in [4_800, 1_600, 9_700, 15_900, 8_000] {
            chunks += chunker.append(Array(samples[offset..<(offset + size)]))
            offset += size
        }
        XCTAssertEqual(offset, 40_000)
        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(chunker.pendingSampleCount, 8_000)
        XCTAssertEqual(chunker.capturedSeconds, 2.5)

        let last = try XCTUnwrap(chunker.finish())
        chunks.append(last)
        XCTAssertNil(chunker.finish())
        XCTAssertEqual(chunker.pendingSampleCount, 0)

        XCTAssertEqual(chunks.map(\.seq), [0, 1, 2])
        XCTAssertEqual(chunker.nextSeq, 3)
        XCTAssertTrue(chunks.allSatisfy { $0.sessionId == "s-1" && $0.mode == .dictation })
        XCTAssertTrue(chunks.allSatisfy { $0.format == "pcm16k" && $0.sampleRate == 16_000 && $0.isSpeech })
        // A second of 16-bit audio is 32 000 bytes; the last piece is the half second left.
        XCTAssertEqual(chunks.map { $0.audio?.count }, [32_000, 32_000, 16_000])

        // Put back together, the pieces are the recording: nothing missing, nothing twice.
        let sent = chunks.compactMap(\.audio).reduce(Data(), +)
        XCTAssertEqual(sent, YapComputeAudio.pcm16(samples))
    }

    func testAPieceNeverWeighsMoreThan128KB() throws {
        // Asked for ten seconds a piece: the limit decides.
        let configuration = YapAudioStreamChunker.Configuration(chunkSeconds: 10)
        XCTAssertEqual(configuration.maxChunkBytes, 131_072)
        XCTAssertEqual(configuration.samplesPerChunk, 48_960)
        var chunker = YapAudioStreamChunker(sessionId: UUID().uuidString, mode: .meeting, configuration: configuration)

        var chunks = chunker.append(audio(160_000))
        if let rest = chunker.finish() { chunks.append(rest) }
        XCTAssertEqual(chunks.count, 4)
        for chunk in chunks {
            XCTAssertLessThanOrEqual(chunk.audioBase64.utf8.count, 128 * 1024)
            // The whole request, as it goes to the Mac.
            let request = try YapRemoteMacAPI.streamChunkRequest(token: "t", body: chunk)
            XCTAssertLessThanOrEqual(request.body.count, 128 * 1024)
            XCTAssertEqual(try JSONDecoder().decode(YapComputeStreamChunkRequest.self, from: request.body), chunk)
        }
        XCTAssertEqual(chunks[0].audioBase64.utf8.count, 130_560)
        XCTAssertEqual(chunks.map(\.seq), [0, 1, 2, 3])

        // The standard pieces are far inside it.
        for mode in YapComputeStreamMode.allCases {
            let standard = YapAudioStreamChunker.Configuration.standard(for: mode)
            XCTAssertLessThanOrEqual(standard.samplesPerChunk, standard.maxSamplesPerChunk)
        }
        XCTAssertEqual(YapAudioStreamChunker.Configuration.standard(for: .dictation).chunkSeconds, 1.0)
        XCTAssertEqual(YapAudioStreamChunker.Configuration.standard(for: .meeting).samplesPerChunk, 32_000)

        // A limit of nothing still makes progress, a sample at a time.
        let tiny = YapAudioStreamChunker.Configuration(maxChunkBytes: 0)
        XCTAssertGreaterThanOrEqual(tiny.samplesPerChunk, 1)
    }

    func testSequenceNumbersOnlyGoUp() {
        var chunker = YapAudioStreamChunker(sessionId: "s", configuration: .init(chunkSeconds: 0.1))
        var seqs: [Int] = []
        for round in 0..<50 {
            seqs += chunker.append(audio(700 + round * 13)).map(\.seq)
        }
        if let rest = chunker.finish() { seqs.append(rest.seq) }
        XCTAssertFalse(seqs.isEmpty)
        XCTAssertEqual(seqs, Array(0..<seqs.count))
        XCTAssertEqual(chunker.nextSeq, seqs.count)
        XCTAssertEqual(chunker.append([]), [])
    }

    func testAPieceIsSpeechWhenAnyOfItWas() {
        var chunker = YapAudioStreamChunker(sessionId: "s")
        // A second of silence, then a second that is silence with a word in the middle.
        var chunks = chunker.append(audio(16_000), isSpeech: false)
        chunks += chunker.append(audio(6_000), isSpeech: false)
        chunks += chunker.append(audio(4_000), isSpeech: true)
        chunks += chunker.append(audio(6_000), isSpeech: false)
        // And silence again.
        chunks += chunker.append(audio(16_000), isSpeech: false)
        XCTAssertEqual(chunks.map(\.isSpeech), [false, true, false])
    }

    func testEverythingSaidIsKeptForThisIPhone() throws {
        var chunker = YapAudioStreamChunker(sessionId: "s-1")
        let samples = audio(16_000 * 7 + 3_210)

        // The Mac takes three pieces and then is gone, in the middle of a sentence.
        var sent: [YapComputeStreamChunkRequest] = []
        var offset = 0
        while offset < samples.count {
            let size = min(1_024, samples.count - offset)
            let chunks = chunker.append(Array(samples[offset..<(offset + size)]))
            if sent.count < 3 { sent += chunks }
            offset += size
        }
        XCTAssertGreaterThanOrEqual(sent.count, 3)

        // This iPhone has the dictation from its first sample, pieces sent or not.
        XCTAssertTrue(chunker.isFallbackComplete)
        XCTAssertEqual(chunker.droppedFallbackSampleCount, 0)
        XCTAssertEqual(chunker.fallbackSamples, samples)
        XCTAssertEqual(chunker.totalSampleCount, samples.count)
        XCTAssertEqual(chunker.fallbackSeconds, Double(samples.count) / 16_000, accuracy: 0.000_1)

        // And the two fit: with fallback allowed, the policy hands over to this iPhone.
        let decision = YapThinClientOffloadDecision(
            execution: .streamToMac(studioID),
            shouldSkipEagerLocalModelLoad: true,
            candidateMacIDs: [studioID],
            reason: .macReady
        )
        XCTAssertEqual(YapThinClientOffloadPolicy.afterFailure(of: decision, streamed: true).execution, .onDevice)
    }

    func testWhatIsKeptForThisIPhoneIsBounded() {
        // Two seconds are kept.
        var chunker = YapAudioStreamChunker(
            sessionId: "s",
            mode: .ambient,
            configuration: .init(chunkSeconds: 1, maxFallbackSeconds: 2)
        )
        let samples = audio(16_000 * 30)
        var offset = 0
        var pieces = 0
        while offset < samples.count {
            pieces += chunker.append(Array(samples[offset..<(offset + 1_600)])).count
            offset += 1_600
            XCTAssertLessThanOrEqual(chunker.fallbackSamples.count, 32_000)
        }
        // Everything was still sent.
        XCTAssertEqual(pieces, 30)
        // What is left is the latest two seconds, in order.
        XCTAssertEqual(chunker.fallbackSamples, Array(samples.suffix(32_000)))
        XCTAssertFalse(chunker.isFallbackComplete)
        XCTAssertEqual(chunker.droppedFallbackSampleCount, samples.count - 32_000)
        XCTAssertEqual(chunker.fallbackSeconds, 2)

        // A session that runs for hours keeps less than a dictation does.
        XCTAssertLessThan(
            YapAudioStreamChunker.Configuration.standard(for: .meeting).maxFallbackSeconds,
            YapAudioStreamChunker.Configuration.standard(for: .dictation).maxFallbackSeconds
        )

        // Keeping nothing is allowed too.
        var none = YapAudioStreamChunker(configuration: .init(maxFallbackSeconds: 0))
        _ = none.append(audio(1_000))
        XCTAssertEqual(none.fallbackSamples, [])
        XCTAssertFalse(none.isFallbackComplete)
    }

    // MARK: - What's New

    func testTheHistoryRunsFromBuild8BackToBuild1() {
        let entries = YapChangelog.entries
        XCTAssertEqual(entries.map(\.version), ["0.1.87", "0.1.86", "0.1.85", "0.1.84", "0.1.83", "0.1.82", "0.1.81", "0.1.80"])
        XCTAssertEqual(entries.map(\.build), [8, 7, 6, 5, 4, 3, 2, 1])
        XCTAssertEqual(entries.first?.label, "0.1.87 (8)")
        XCTAssertEqual(YapChangelog.latest, entries.first)
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count)

        // Newest first, by version and by day.
        XCTAssertEqual(YapChangelog.sorted(entries.shuffled()), entries)
        for (newer, older) in zip(entries, entries.dropFirst()) {
            XCTAssertGreaterThan(newer.marker, older.marker)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(newer.day), try XCTUnwrap(older.day))
        }

        for entry in entries {
            XCTAssertFalse(entry.headline.isEmpty, entry.label)
            XCTAssertFalse(entry.highlights.isEmpty, entry.label)
            XCTAssertNotNil(entry.day, entry.label)
            XCTAssertEqual(Set(entry.highlights.map(\.id)).count, entry.highlights.count, entry.label)
            for highlight in entry.highlights {
                XCTAssertFalse(highlight.title.isEmpty)
                XCTAssertTrue(highlight.detail.hasSuffix("."), highlight.title)
                XCTAssertFalse(highlight.category.symbolName.isEmpty)
            }
        }
        for category in YapChangelogCategory.allCases {
            XCTAssertFalse(category.title.isEmpty)
            XCTAssertFalse(category.symbolName.isEmpty)
        }
    }

    func testBuild8NamesWhatItBrought() throws {
        let build8 = try XCTUnwrap(YapChangelog.entries.first)
        XCTAssertEqual(build8.highlights.map(\.title), [
            "Native ABC Keyboard",
            "Ambient and Meeting Shortcuts",
            "Your Mac\u{2019}s Sessions, Live",
            "Streaming to Your Mac",
            "What\u{2019}s New"
        ])
        XCTAssertEqual(build8.highlights.map(\.category), [.keyboard, .shortcuts, .liveActivity, .compute, .app])
        XCTAssertTrue(build8.highlights[1].detail.contains("Lock Screen"))
    }

    func testChangelogDaysAreRealDays() {
        let entry = YapChangelogEntry(version: "1.0", build: 1, date: "2026-12-20", headline: "", highlights: [])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let day = entry.day.map { calendar.dateComponents([.year, .month, .day], from: $0) }
        XCTAssertEqual(day, DateComponents(year: 2026, month: 12, day: 20))

        for bad in ["", "December 20", "2026-12", "2026-02-31", "2026-13-01"] {
            var broken = entry
            broken.date = bad
            XCTAssertNil(broken.day, bad)
        }
    }

    func testVersionsArePutInOrderByNumber() throws {
        func version(_ label: String) throws -> YapChangelogVersion {
            try XCTUnwrap(YapChangelogVersion(label: label))
        }
        // By number, not by letter.
        XCTAssertLessThan(try version("0.1.9 (3)"), try version("0.1.10 (1)"))
        XCTAssertLessThan(try version("0.1.87 (8)"), try version("0.2 (1)"))
        XCTAssertLessThan(try version("0.1.87 (8)"), try version("0.1.87 (9)"))
        XCTAssertEqual(try version("0.1.87 (8)"), try version("0.1.87.0 (8)"))
        XCTAssertEqual(try version("0.1.87 (8)").hashValue, try version("0.1.87.0 (8)").hashValue)

        XCTAssertEqual(try version(" 0.1.87 (8) ").label, "0.1.87 (8)")
        XCTAssertEqual(try version("0.1.87").label, "0.1.87")
        XCTAssertNil(try version("0.1.87").build)
        XCTAssertEqual(try version("0.1.87 (8) beta").build, 8)
        XCTAssertNil(YapChangelogVersion(label: "—"))
        XCTAssertNil(YapChangelogVersion(label: ""))

        // A version alone stands for every build of it.
        XCTAssertTrue(try version("0.1.87").matches(try version("0.1.87 (8)")))
        XCTAssertFalse(try version("0.1.87 (7)").matches(try version("0.1.87 (8)")))
        XCTAssertFalse(try version("0.1.86").matches(try version("0.1.87 (8)")))
    }

    func testTheRunningBuildIsFoundInTheHistory() {
        XCTAssertEqual(YapChangelog.current(version: "0.1.87", build: "8")?.label, "0.1.87 (8)")
        XCTAssertEqual(YapChangelog.current(version: "0.1.84", build: "5")?.label, "0.1.84 (5)")
        XCTAssertEqual(YapChangelog.current(version: "0.1.86")?.label, "0.1.86 (7)")
        // The same version built again under a higher number is still that version.
        XCTAssertEqual(YapChangelog.current(version: "0.1.87", build: "12")?.label, "0.1.87 (8)")
        // A build the history does not have, and one that cannot be read, have no entry.
        XCTAssertNil(YapChangelog.current(version: "0.1.99", build: "20"))
        XCTAssertNil(YapChangelog.current(version: "—", build: "—"))
        XCTAssertNil(YapChangelog.current(version: nil))

        XCTAssertEqual(YapChangelog.entries(newerThan: YapChangelogVersion(label: "0.1.85 (6)")).map(\.build), [8, 7])
        XCTAssertEqual(YapChangelog.entries(newerThan: nil).count, 8)
        XCTAssertEqual(YapChangelog.entries(newerThan: YapChangelogVersion(label: "0.1.87 (8)")), [])
    }

    func testSearchFiltersBuildsAndTheirChanges() throws {
        XCTAssertEqual(YapChangelog.search(""), YapChangelog.entries)
        XCTAssertEqual(YapChangelog.search("   "), YapChangelog.entries)

        // A word from one change: its build, with that change only.
        let streaming = YapChangelog.search("streaming")
        XCTAssertEqual(streaming.map(\.label), ["0.1.87 (8)"])
        XCTAssertEqual(streaming.first?.highlights.map(\.title), ["Streaming to Your Mac"])

        // A version or a build: that build with everything in it.
        let build7 = try XCTUnwrap(YapChangelog.entries.first { $0.build == 7 })
        XCTAssertEqual(YapChangelog.search("0.1.86"), [build7])
        XCTAssertEqual(YapChangelog.search("build 7"), [build7])
        XCTAssertEqual(YapChangelog.search("0.1.86 (7)"), [build7])
        XCTAssertEqual(YapChangelog.search("v0.1.86"), [build7])
        XCTAssertEqual(YapChangelog.search("0.1.8").count, 8)
        // A version beside a word: that build, with the change that has the word.
        XCTAssertEqual(YapChangelog.search("0.1.86 photos").first?.highlights.map(\.title), ["Photos"])
        XCTAssertEqual(YapChangelog.search("0.1.86 photos").count, 1)
        // Words only its headline has: the build, whole.
        XCTAssertEqual(YapChangelog.search("comes to iphone").map(\.build), [1])
        XCTAssertEqual(YapChangelog.search("comes to iphone").first?.highlights.count, 4)

        // Any case, any accents, any order, every word.
        XCTAssertEqual(YapChangelog.search("STREAMING"), streaming)
        XCTAssertEqual(YapChangelog.search("strëaming"), streaming)
        let paste = YapChangelog.search("paste mac")
        XCTAssertEqual(paste.map(\.build), [7, 6, 2])
        XCTAssertEqual(paste.first?.highlights.map(\.title), ["Several Macs"])
        XCTAssertEqual(paste.last?.highlights.map(\.title), ["Mac Sync and Auto-Paste"])
        XCTAssertEqual(YapChangelog.search("paste zebra"), [])

        // The name of a kind of change.
        XCTAssertTrue(YapChangelog.search("privacy").contains { $0.highlights.contains { $0.category == .privacy } })
        // Either apostrophe.
        XCTAssertEqual(YapChangelog.search("what's new").first?.label, "0.1.87 (8)")
        XCTAssertEqual(YapChangelog.search("what\u{2019}s new").first?.label, "0.1.87 (8)")

        // Several builds, each with only what matches, still newest first.
        let vibes = YapChangelog.search("vibes")
        XCTAssertGreaterThan(vibes.count, 1)
        XCTAssertEqual(vibes, YapChangelog.sorted(vibes))
        XCTAssertTrue(vibes.allSatisfy { !$0.highlights.isEmpty })

        XCTAssertEqual(YapChangelog.search("zzzz"), [])
        XCTAssertEqual(YapChangelog.search("vibes", in: []), [])
    }

    func testEverythingIsUnreadUntilWhatsNewIsOpened() {
        let (defaults, cleanUp) = makeDefaults()
        defer { cleanUp() }
        let tracker = YapChangelogTracker(defaults: defaults)

        XCTAssertEqual(YapChangelogTracker.lastSeenKey, "yap.lastSeenChangelogVersion")
        XCTAssertNil(tracker.lastSeenChangelogVersion)
        XCTAssertTrue(tracker.hasUnread(runningVersion: "0.1.87", build: "8"))
        XCTAssertEqual(tracker.unreadEntries(runningVersion: "0.1.87", build: "8").count, 8)

        tracker.markSeen(runningVersion: "0.1.87", build: "8")
        XCTAssertEqual(tracker.lastSeenChangelogVersion, "0.1.87 (8)")
        XCTAssertEqual(defaults.string(forKey: "yap.lastSeenChangelogVersion"), "0.1.87 (8)")
        XCTAssertFalse(tracker.hasUnread(runningVersion: "0.1.87", build: "8"))
        XCTAssertEqual(tracker.unreadEntries(runningVersion: "0.1.87", build: "8"), [])

        // It is kept: another tracker on the same defaults reads the same.
        XCTAssertFalse(YapChangelogTracker(defaults: defaults).hasUnread(runningVersion: "0.1.87", build: "8"))

        tracker.reset()
        XCTAssertNil(tracker.lastSeenChangelogVersion)
        XCTAssertTrue(tracker.hasUnread(runningVersion: "0.1.87", build: "8"))
    }

    func testANewBuildIsUnreadUntilItIsOpened() {
        let (defaults, cleanUp) = makeDefaults()
        defer { cleanUp() }
        let tracker = YapChangelogTracker(defaults: defaults)

        // Build 7 was read.
        tracker.markSeen(runningVersion: "0.1.86", build: "7")
        XCTAssertEqual(tracker.lastSeenChangelogVersion, "0.1.86 (7)")
        XCTAssertFalse(tracker.hasUnread(runningVersion: "0.1.86", build: "7"))

        // Build 8 is installed: its entry, and only its entry, is unread.
        XCTAssertTrue(tracker.hasUnread(runningVersion: "0.1.87", build: "8"))
        XCTAssertEqual(tracker.unreadEntries(runningVersion: "0.1.87", build: "8").map(\.label), ["0.1.87 (8)"])

        tracker.markSeen(runningVersion: "0.1.87", build: "8")
        XCTAssertFalse(tracker.hasUnread(runningVersion: "0.1.87", build: "8"))

        // Back on build 7: nothing to read, and the mark does not move back.
        XCTAssertFalse(tracker.hasUnread(runningVersion: "0.1.86", build: "7"))
        tracker.markSeen(runningVersion: "0.1.86", build: "7")
        XCTAssertEqual(tracker.lastSeenChangelogVersion, "0.1.87 (8)")
    }

    func testAnOlderBuildNeverAnnouncesANewerOne() {
        let (defaults, cleanUp) = makeDefaults()
        defer { cleanUp() }
        let tracker = YapChangelogTracker(defaults: defaults)

        // Running build 5 with nothing read: builds 1 to 5, not 6 to 8.
        XCTAssertEqual(tracker.unreadEntries(runningVersion: "0.1.84", build: "5").map(\.build), [5, 4, 3, 2, 1])
        tracker.markSeen(runningVersion: "0.1.84", build: "5")
        XCTAssertEqual(tracker.lastSeenChangelogVersion, "0.1.84 (5)")
        XCTAssertFalse(tracker.hasUnread(runningVersion: "0.1.84", build: "5"))

        // A build after the last entry has read everything once the newest entry is read.
        XCTAssertEqual(tracker.unreadEntries(runningVersion: "0.1.90", build: "11").map(\.build), [8, 7, 6])
        tracker.markSeen(runningVersion: "0.1.90", build: "11")
        XCTAssertEqual(tracker.lastSeenChangelogVersion, "0.1.87 (8)")
        XCTAssertFalse(tracker.hasUnread(runningVersion: "0.1.90", build: "11"))
    }

    func testTheTrackerCopesWithWhatItCannotRead() {
        let (defaults, cleanUp) = makeDefaults()
        defer { cleanUp() }
        let tracker = YapChangelogTracker(defaults: defaults)

        // Something else wrote under the key: taken as nothing read.
        defaults.set("latest", forKey: YapChangelogTracker.lastSeenKey)
        XCTAssertNil(tracker.lastSeenChangelogVersion)
        XCTAssertTrue(tracker.hasUnread(runningVersion: "0.1.87", build: "8"))

        // A running version that cannot be read is taken to be the newest there is.
        tracker.markSeen(runningVersion: nil)
        XCTAssertEqual(tracker.lastSeenChangelogVersion, "0.1.87 (8)")
        XCTAssertFalse(tracker.hasUnread(runningVersion: "—", build: "—"))

        // A version without its build stands for every build of it.
        tracker.reset()
        tracker.markSeen(runningVersion: "0.1.86")
        XCTAssertEqual(tracker.lastSeenChangelogVersion, "0.1.86 (7)")
        XCTAssertEqual(tracker.unreadEntries(runningVersion: "0.1.87").map(\.build), [8])

        // A history of nothing has nothing unread.
        let empty = YapChangelogTracker(defaults: defaults, entries: [])
        empty.reset()
        XCTAssertFalse(empty.hasUnread(runningVersion: "0.1.87", build: "8"))
        empty.markSeen(runningVersion: "0.1.87", build: "8")
        XCTAssertNil(empty.lastSeenChangelogVersion)
    }
}
