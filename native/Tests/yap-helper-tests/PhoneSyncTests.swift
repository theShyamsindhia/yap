import CryptoKit
import Foundation
import Network
import SwiftUI
import XCTest

@testable import yap_helper

final class PhoneSyncTests: XCTestCase {
    private var tmp: URL!
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("yap-phone-sync-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    // MARK: - Fixtures

    private final class Clock: @unchecked Sendable {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    /// Stands in for the app: the config, and what the engine asked of it. Main thread only.
    private final class FakeApp: @unchecked Sendable {
        var config = Config()
        var applyCount = 0
        var historyReloads = 0
        var turns: [YapSyncAmbientTurn] = []
    }

    /// Stands in for this Mac's screen, keyboard focus and keyboard, so a paste in a test never
    /// reaches a real app. Main thread only.
    private final class FakeMac: @unchecked Sendable {
        var unlocked = true
        var trusted = true
        var front: PhoneSyncPasteApp? = PhoneSyncPasteApp(
            name: "Cursor", bundleID: "com.todesktop.230313mzl4w4u92", pid: 4242)
        var element: PhoneSyncPasteElement? = PhoneSyncPasteElement(role: "AXTextArea", inWebEngine: true)
        /// What the next looks at the focused element find, before `element` again.
        var upcoming: [PhoneSyncPasteElement] = []
        var insertSucceeds = true
        /// Every question the engine put, in order.
        var asked: [String] = []
        var typed: [String] = []

        var environment: PhoneSyncPasteEnvironment {
            PhoneSyncPasteEnvironment(
                sessionUnlocked: {
                    self.asked.append("session")
                    return self.unlocked
                },
                accessibilityTrusted: {
                    self.asked.append("trust")
                    return self.trusted
                },
                frontmostApp: {
                    self.asked.append("front")
                    return self.front
                },
                focusedElement: { _ in
                    self.asked.append("element")
                    return self.upcoming.isEmpty ? self.element : self.upcoming.removeFirst()
                })
        }
    }

    /// Every status a server published, in order.
    private final class StatusLog: @unchecked Sendable {
        private let lock = NSLock()
        private var statuses: [YapPhoneSyncServer.Status] = []

        func append(_ status: YapPhoneSyncServer.Status) {
            lock.lock()
            statuses.append(status)
            lock.unlock()
        }

        /// The server went down and is up again.
        var restarted: Bool {
            lock.lock()
            defer { lock.unlock() }
            return statuses.contains { !$0.isRunning } && statuses.last?.isRunning == true
        }
    }

    private struct Rig {
        let engine: PhoneSyncEngine
        let app: FakeApp
        let mac: FakeMac
        let clock: Clock
        let devicesURL: URL
        let stateURL: URL
        let historyURL: URL
        /// Stands in for `~/Library/Logs/yap/iphone.log`, so no test writes to the real one.
        let logURL: URL
    }

    private func makeRig(
        name: String = "rig", pin: String? = nil, maxLogBytes: UInt64 = PhoneSyncProtocol.maxLogFileBytes,
        recentTurns: ((Date) async -> [YapSyncAmbientTurn])? = nil
    ) -> Rig {
        let app = FakeApp()
        let mac = FakeMac()
        let clock = Clock(t0)
        let dir = tmp.appendingPathComponent(name, isDirectory: true)
        let devicesURL = dir.appendingPathComponent("phone-sync-devices.json")
        let stateURL = dir.appendingPathComponent("phone-sync-state.json")
        let historyURL = dir.appendingPathComponent("history.jsonl")
        let logURL = dir.appendingPathComponent("Logs/yap/iphone.log")
        let host = PhoneSyncEngine.Host(
            readConfig: { app.config },
            applyConfig: { next in
                app.config = next
                app.applyCount += 1
            },
            historyURL: historyURL,
            historyChanged: { app.historyReloads += 1 },
            recentTurns: recentTurns ?? { _ in app.turns },
            macName: { "Raj’s MacBook Pro" },
            fallbackHost: { "192.168.1.20" },
            now: { clock.now },
            pasteEnvironment: mac.environment,
            insertPaste: { text, _ in
                guard mac.insertSucceeds else { return false }
                mac.typed.append(text)
                return true
            },
            pasteSettleDelay: 0
        )
        let pairing = pin.map { fixed in PhoneSyncPairing(now: { clock.now }, makePIN: { fixed }) }
        let engine = PhoneSyncEngine(
            host: host, devices: PhoneSyncDeviceStore(url: devicesURL), stateURL: stateURL, pairing: pairing,
            diagnosticLog: PhoneSyncDiagnosticLog(url: logURL, maxBytes: maxLogBytes))
        return Rig(
            engine: engine, app: app, mac: mac, clock: clock, devicesURL: devicesURL, stateURL: stateURL,
            historyURL: historyURL, logURL: logURL)
    }

    private let connection = PhoneSyncConnectionInfo(localHost: "192.168.1.20", port: 48391)

    private func request(
        _ method: String, _ path: String, token: String? = nil, json: Any? = nil
    ) throws -> PhoneSyncHTTPRequest {
        var headers: [String: String] = [:]
        if let token { headers["authorization"] = "Bearer \(token)" }
        let body = try json.map { try JSONSerialization.data(withJSONObject: $0) } ?? Data()
        return PhoneSyncHTTPRequest(method: method, path: path, headers: headers, body: body)
    }

    private func object(_ response: PhoneSyncHTTPResponse) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: response.body) as? [String: Any])
    }

    /// Pairs "Raj’s iPhone" and returns its bearer token.
    private func pair(_ rig: Rig, deviceId: String = "IPHONE-1", name: String = "Raj’s iPhone") async throws -> String {
        let code = rig.engine.pairing.begin()
        let response = await rig.engine.respond(
            to: try request("POST", "/v1/pair", json: ["pin": code.pin, "deviceName": name, "deviceId": deviceId]),
            connection: connection)
        XCTAssertEqual(response.status, 200)
        return try XCTUnwrap(try object(response)["token"] as? String)
    }

    private func sync(_ rig: Rig, token: String, _ payload: [String: Any]) async throws -> YapSyncResponse {
        var body: [String: Any] = ["deviceId": "IPHONE-1", "deviceName": "Raj’s iPhone", "since": 0]
        body.merge(payload) { _, new in new }
        let response = await rig.engine.respond(
            to: try request("POST", "/v1/sync", token: token, json: body), connection: connection)
        XCTAssertEqual(response.status, 200, String(decoding: response.body, as: UTF8.self))
        return try JSONDecoder().decode(YapSyncResponse.self, from: response.body)
    }

    private func writeHistory(_ entries: [HistoryEntry], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let lines = try entries.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
    }

    private func macEntry(_ text: String, secondsAfterT0 offset: TimeInterval) -> HistoryEntry {
        HistoryEntry(
            at: PhoneSyncDictations.timestamp(t0.addingTimeInterval(offset)), text: text, raw: nil,
            audioSeconds: 2, transcribeMs: 40, delivery: "pasted")
    }

    private func permissions(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue
    }

    // MARK: - 1. Pairing code: generation, expiry, single use, rate limit

    func testPINIsSixUniformDigitsWithLeadingZerosKept() {
        var seen = Set<String>()
        var leadingDigits = Set<Character>()
        for _ in 0..<2000 {
            let pin = PhoneSyncCrypto.makePIN()
            XCTAssertEqual(pin.count, 6)
            XCTAssertTrue(pin.allSatisfy { $0.isASCII && $0.isNumber }, pin)
            seen.insert(pin)
            leadingDigits.insert(pin.first!)
        }
        // 2000 draws from a million: repeats are rare, and every leading digit (0 included) shows up.
        XCTAssertGreaterThan(seen.count, 1980)
        XCTAssertEqual(leadingDigits.count, 10)
    }

    func testPairingCodeExpiresAfterFiveMinutes() {
        let clock = Clock(t0)
        let pairing = PhoneSyncPairing(now: { clock.now }, makePIN: { "004217" })
        XCTAssertFalse(pairing.isActive)
        XCTAssertFalse(pairing.redeem("004217"), "no code is live before Pair iPhone is clicked")

        let code = pairing.begin()
        XCTAssertEqual(code.pin, "004217")
        XCTAssertEqual(code.expiresAt, t0.addingTimeInterval(300))
        clock.now = t0.addingTimeInterval(299)
        XCTAssertTrue(pairing.isActive)

        clock.now = t0.addingTimeInterval(300)
        XCTAssertFalse(pairing.isActive)
        XCTAssertNil(pairing.current)
        XCTAssertFalse(pairing.redeem("004217"), "an expired code is refused even when right")
    }

    func testPairingCodeIsSingleUse() {
        let pairing = PhoneSyncPairing(now: { self.t0 }, makePIN: { "123456" })
        pairing.begin()
        XCTAssertTrue(pairing.redeem("123456"))
        XCTAssertFalse(pairing.isActive)
        XCTAssertFalse(pairing.redeem("123456"))
    }

    func testPairingCodeDiesAfterFiveWrongGuesses() {
        let pairing = PhoneSyncPairing(now: { self.t0 }, makePIN: { "123456" })
        pairing.begin()
        for guess in ["000000", "111111", "222222", "333333"] {
            XCTAssertFalse(pairing.redeem(guess))
            XCTAssertTrue(pairing.isActive)
        }
        XCTAssertFalse(pairing.redeem("444444"))
        XCTAssertFalse(pairing.isActive, "the fifth wrong guess ends the code")
        XCTAssertFalse(pairing.redeem("123456"), "the right code no longer works")

        // Four misses still leave room for the right answer, and a new code resets the count.
        pairing.begin()
        for guess in ["000000", "111111", "222222", "333333"] { XCTAssertFalse(pairing.redeem(guess)) }
        XCTAssertTrue(pairing.redeem("123456"))
    }

    func testCancelAndRestartReplaceTheCode() {
        var pins = ["111111", "222222"]
        let pairing = PhoneSyncPairing(now: { self.t0 }, makePIN: { pins.removeFirst() })
        pairing.begin()
        pairing.begin()
        XCTAssertFalse(pairing.redeem("111111"), "an earlier code is replaced by the next one")
        XCTAssertTrue(pairing.redeem("222222"))
        pairing.cancel()
        XCTAssertFalse(pairing.isActive)
    }

    // MARK: - 2. Tokens, paired devices, unpair

    func testTokenIsSixtyFourHexAndComparedInConstantTime() {
        let token = PhoneSyncCrypto.makeToken()
        XCTAssertEqual(token.count, 64)
        XCTAssertTrue(token.allSatisfy { "0123456789abcdef".contains($0) })
        XCTAssertNotEqual(token, PhoneSyncCrypto.makeToken())

        XCTAssertTrue(PhoneSyncCrypto.constantTimeEquals("abc", "abc"))
        XCTAssertFalse(PhoneSyncCrypto.constantTimeEquals("abc", "abd"))
        XCTAssertFalse(PhoneSyncCrypto.constantTimeEquals("abc", "abcd"))
        XCTAssertFalse(PhoneSyncCrypto.constantTimeEquals("", "a"))
        XCTAssertTrue(PhoneSyncCrypto.constantTimeEquals("", ""))
    }

    func testDeviceStoreKeepsOnlyTokenHashesInAPrivateFile() throws {
        let url = tmp.appendingPathComponent("devices/phone-sync-devices.json")
        let store = PhoneSyncDeviceStore(url: url)
        XCTAssertTrue(store.devices.isEmpty)

        let token = store.pair(deviceId: "IPHONE-1", deviceName: "Raj’s iPhone", now: t0)
        XCTAssertEqual(try permissions(url), 0o600)
        let onDisk = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(onDisk.contains(token), "the bearer token itself is never written to disk")
        XCTAssertTrue(onDisk.contains(PhoneSyncCrypto.sha256Hex(token)))

        XCTAssertEqual(store.authenticate(token: token)?.deviceId, "IPHONE-1")
        XCTAssertNil(store.authenticate(token: PhoneSyncCrypto.makeToken()))
        XCTAssertNil(store.authenticate(token: ""))

        // A second store reading the same file sees the same device (survives a relaunch).
        XCTAssertEqual(PhoneSyncDeviceStore(url: url).authenticate(token: token)?.deviceName, "Raj’s iPhone")

        // Pairing the same iPhone again retires its old token.
        let second = store.pair(deviceId: "iphone-1", deviceName: "Raj’s iPhone", now: t0.addingTimeInterval(60))
        XCTAssertEqual(store.devices.count, 1)
        XCTAssertNil(store.authenticate(token: token))
        XCTAssertNotNil(store.authenticate(token: second))

        store.markSynced(deviceId: "IPHONE-1", deviceName: "Raj’s iPhone 17", at: t0.addingTimeInterval(120))
        XCTAssertEqual(store.devices.first?.lastSyncedAt, t0.addingTimeInterval(120).timeIntervalSince1970)
        XCTAssertEqual(store.devices.first?.deviceName, "Raj’s iPhone 17")
        XCTAssertEqual(try permissions(url), 0o600)

        XCTAssertTrue(store.unpair(deviceId: "IPHONE-1"))
        XCTAssertNil(store.authenticate(token: second))
        XCTAssertFalse(store.unpair(deviceId: "IPHONE-1"))
        XCTAssertTrue(PhoneSyncDeviceStore(url: url).devices.isEmpty)
    }

    func testPairEndpointIssuesTokenAndRefusesBadOrSpentCodes() async throws {
        let rig = makeRig(pin: "480215")

        // No code showing: refused, with the exact error the iPhone expects.
        let pairBody: [String: Any] = ["pin": "480215", "deviceName": "Raj’s iPhone", "deviceId": "IPHONE-1"]
        let early = await rig.engine.respond(to: try request("POST", "/v1/pair", json: pairBody), connection: connection)
        XCTAssertEqual(early.status, 403)
        XCTAssertEqual(try object(early) as? [String: String], ["error": "Invalid or expired pairing code"])

        rig.engine.pairing.begin()
        var wrong = pairBody
        wrong["pin"] = "000000"
        let miss = await rig.engine.respond(to: try request("POST", "/v1/pair", json: wrong), connection: connection)
        XCTAssertEqual(miss.status, 403)
        XCTAssertEqual(try object(miss) as? [String: String], ["error": "Invalid or expired pairing code"])
        XCTAssertTrue(rig.engine.devices.devices.isEmpty)

        let garbage = await rig.engine.respond(
            to: PhoneSyncHTTPRequest(method: "POST", path: "/v1/pair", body: Data("{nope".utf8)), connection: connection)
        XCTAssertEqual(garbage.status, 400)

        let hit = await rig.engine.respond(to: try request("POST", "/v1/pair", json: pairBody), connection: connection)
        XCTAssertEqual(hit.status, 200)
        let json = try object(hit)
        XCTAssertEqual(Set(json.keys), ["token", "macName", "host", "port"])
        let token = try XCTUnwrap(json["token"] as? String)
        XCTAssertEqual(token.count, 64)
        XCTAssertTrue(token.allSatisfy { "0123456789abcdef".contains($0) })
        XCTAssertEqual(json["macName"] as? String, "Raj’s MacBook Pro")
        XCTAssertEqual(json["host"] as? String, "192.168.1.20")
        XCTAssertEqual(json["port"] as? Int, 48391)
        XCTAssertEqual(rig.engine.devices.devices.map(\.deviceName), ["Raj’s iPhone"])

        // The code is spent.
        let replay = await rig.engine.respond(to: try request("POST", "/v1/pair", json: pairBody), connection: connection)
        XCTAssertEqual(replay.status, 403)
    }

    func testPairEndpointLocksOutAfterFiveWrongCodes() async throws {
        let rig = makeRig(pin: "480215")
        rig.engine.pairing.begin()
        for attempt in 0..<5 {
            let body: [String: Any] = ["pin": String(format: "%06d", attempt), "deviceName": "x", "deviceId": "ATTACKER"]
            let response = await rig.engine.respond(to: try request("POST", "/v1/pair", json: body), connection: connection)
            XCTAssertEqual(response.status, 403)
        }
        let right: [String: Any] = ["pin": "480215", "deviceName": "x", "deviceId": "ATTACKER"]
        let response = await rig.engine.respond(to: try request("POST", "/v1/pair", json: right), connection: connection)
        XCTAssertEqual(response.status, 403, "after five misses even the right code is refused")
        XCTAssertTrue(rig.engine.devices.devices.isEmpty)

        let ping = await rig.engine.respond(to: try request("GET", "/v1/ping"), connection: connection)
        XCTAssertEqual(try object(ping)["pairingActive"] as? Bool, false)
    }

    func testSyncNeedsAValidBearerTokenAndUnpairRevokesIt() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let body: [String: Any] = ["deviceId": "IPHONE-1", "deviceName": "Raj’s iPhone", "since": 0]

        let missing = await rig.engine.respond(to: try request("POST", "/v1/sync", json: body), connection: connection)
        XCTAssertEqual(missing.status, 401)
        XCTAssertEqual(missing.headers["WWW-Authenticate"], "Bearer")
        XCTAssertEqual(try object(missing) as? [String: String], ["error": "Unauthorized"])

        for bad in [PhoneSyncCrypto.makeToken(), String(token.dropLast()), token.uppercased(), token + "00", ""] {
            let response = await rig.engine.respond(
                to: try request("POST", "/v1/sync", token: bad, json: body), connection: connection)
            XCTAssertEqual(response.status, 401, bad)
        }
        var basic = try request("POST", "/v1/sync", json: body)
        basic.headers["authorization"] = "Basic \(token)"
        let wrongScheme = await rig.engine.respond(to: basic, connection: connection)
        XCTAssertEqual(wrongScheme.status, 401)

        let good = await rig.engine.respond(
            to: try request("POST", "/v1/sync", token: token, json: body), connection: connection)
        XCTAssertEqual(good.status, 200)

        XCTAssertTrue(rig.engine.devices.unpair(deviceId: "IPHONE-1"))
        let revoked = await rig.engine.respond(
            to: try request("POST", "/v1/sync", token: token, json: body), connection: connection)
        XCTAssertEqual(revoked.status, 401, "an unpaired iPhone is turned away at once")
    }

    func testPingGivesNothingPrivateAndRoutesAreStrict() async throws {
        let rig = makeRig()
        rig.app.config.vocabulary = ["Kubernetes"]
        let ping = await rig.engine.respond(to: try request("GET", "/v1/ping"), connection: connection)
        XCTAssertEqual(ping.status, 200)
        let json = try object(ping)
        XCTAssertEqual(Set(json.keys), ["app", "version", "macName", "pairingActive"])
        XCTAssertEqual(json["app"] as? String, "yap")
        XCTAssertEqual(json["version"] as? String, "1")
        XCTAssertEqual(json["macName"] as? String, "Raj’s MacBook Pro")
        XCTAssertEqual(json["pairingActive"] as? Bool, false)

        rig.engine.pairing.begin()
        let active = await rig.engine.respond(to: try request("GET", "/v1/ping"), connection: connection)
        XCTAssertEqual(try object(active)["pairingActive"] as? Bool, true)
        XCTAssertFalse(String(decoding: active.body, as: UTF8.self).contains(rig.engine.pairing.current!.pin))

        let wrongMethod = await rig.engine.respond(to: try request("POST", "/v1/ping"), connection: connection)
        XCTAssertEqual(wrongMethod.status, 405)
        let getSync = await rig.engine.respond(to: try request("GET", "/v1/sync"), connection: connection)
        XCTAssertEqual(getSync.status, 405)
        let unknown = await rig.engine.respond(to: try request("GET", "/v1/devices"), connection: connection)
        XCTAssertEqual(unknown.status, 404)
        let traversal = await rig.engine.respond(to: try request("GET", "/v1/ping/../sync"), connection: connection)
        XCTAssertEqual(traversal.status, 404)

        // A request a browser made on a web page's behalf carries `Origin` and gets nothing.
        var fromBrowser = try request("GET", "/v1/ping")
        fromBrowser.headers["origin"] = "https://evil.example"
        let browser = await rig.engine.respond(to: fromBrowser, connection: connection)
        XCTAssertEqual(browser.status, 403)
        XCTAssertFalse(String(decoding: browser.body, as: UTF8.self).contains("MacBook"))
        var guess = try request(
            "POST", "/v1/pair",
            json: ["pin": rig.engine.pairing.current!.pin, "deviceName": "x", "deviceId": "WEB"])
        guess.headers["origin"] = "http://192.168.1.20:48391"
        let guessed = await rig.engine.respond(to: guess, connection: connection)
        XCTAssertEqual(guessed.status, 403)
        XCTAssertTrue(rig.engine.devices.devices.isEmpty)
        XCTAssertTrue(rig.engine.pairing.isActive, "and it does not use up the code")
    }

    // MARK: - 3. HTTP parser

    private func parse(_ chunks: [String]) -> PhoneSyncHTTPAccumulator.Result {
        var accumulator = PhoneSyncHTTPAccumulator()
        var result = PhoneSyncHTTPAccumulator.Result.incomplete
        for chunk in chunks { result = accumulator.append(Data(chunk.utf8)) }
        return result
    }

    private func status(_ result: PhoneSyncHTTPAccumulator.Result) -> Int? {
        if case .failure(let status, _) = result { return status }
        return nil
    }

    func testParserReadsARequestHoweverItIsSplit() {
        let whole = "POST /v1/sync?x=1 HTTP/1.1\r\nHost: mac.local:48391\r\nAuthorization: Bearer abc\r\nContent-Type: application/json\r\nContent-Length: 13\r\n\r\n{\"since\":0.5}"
        let expected = PhoneSyncHTTPRequest(
            method: "POST", path: "/v1/sync",
            headers: [
                "host": "mac.local:48391", "authorization": "Bearer abc", "content-type": "application/json",
                "content-length": "13",
            ],
            body: Data("{\"since\":0.5}".utf8))
        XCTAssertEqual(parse([whole]), .request(expected))
        XCTAssertEqual(parse(whole.map(String.init)), .request(expected), "one byte at a time")

        XCTAssertEqual(parse(["GET /v1/ping HTTP/1.1\r\nHost: x\r\n"]), .incomplete)
        XCTAssertEqual(
            parse(["POST /v1/sync HTTP/1.1\r\nContent-Length: 5\r\n\r\n", "{}"]), .incomplete,
            "waits for the whole body")
        XCTAssertEqual(
            parse(["GET /v1/ping HTTP/1.1\r\nHost: x\r\n\r\n"]),
            .request(PhoneSyncHTTPRequest(method: "GET", path: "/v1/ping", headers: ["host": "x"])))
    }

    func testParserRefusesWhatItDoesNotFullyUnderstand() {
        XCTAssertEqual(status(parse(["GARBAGE\r\n\r\n"])), 400)
        XCTAssertEqual(status(parse(["GET  /v1/ping HTTP/1.1\r\n\r\n"])), 400)
        XCTAssertEqual(status(parse(["GET v1/ping HTTP/1.1\r\n\r\n"])), 400)
        XCTAssertEqual(status(parse(["GET /v1/ping HTTP/2.0\r\n\r\n"])), 505)
        XCTAssertEqual(status(parse(["GET /v1/ping HTTP/1.1\r\nNoColonHere\r\n\r\n"])), 400)
        XCTAssertEqual(status(parse(["GET /v1/ping HTTP/1.1\r\nBad Name: x\r\n\r\n"])), 400)
        XCTAssertEqual(status(parse(["GET /v1/ping HTTP/1.1\r\nA: b\r\n folded\r\n\r\n"])), 400)
        XCTAssertEqual(status(parse(["GET /v1/ping HTTP/1.1\r\nA: b\nInjected: c\r\n\r\n"])), 400)

        // Bodies: a length is required, must be a plain number, single, and at most 2 MB.
        XCTAssertEqual(status(parse(["POST /v1/sync HTTP/1.1\r\nHost: x\r\n\r\n"])), 411)
        XCTAssertEqual(status(parse(["POST /v1/sync HTTP/1.1\r\nContent-Length: -1\r\n\r\n"])), 400)
        XCTAssertEqual(status(parse(["POST /v1/sync HTTP/1.1\r\nContent-Length: 1e3\r\n\r\n"])), 400)
        XCTAssertEqual(status(parse(["POST /v1/sync HTTP/1.1\r\nContent-Length: 99999999999999999999\r\n\r\n"])), 400)
        XCTAssertEqual(
            status(parse(["POST /v1/sync HTTP/1.1\r\nContent-Length: 2\r\nContent-Length: 2\r\n\r\n{}"])), 400)
        XCTAssertEqual(
            status(parse(["POST /v1/sync HTTP/1.1\r\nAuthorization: Bearer a\r\nAuthorization: Bearer b\r\nContent-Length: 0\r\n\r\n"])),
            400)
        XCTAssertEqual(
            status(parse(["POST /v1/sync HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n"])), 501)
        XCTAssertEqual(
            status(parse(["POST /v1/sync HTTP/1.1\r\nContent-Length: \(PhoneSyncProtocol.maxBodyBytes + 1)\r\n\r\n"])),
            413, "an oversized body is refused from its header, before any of it is read")
        if case .request = parse(["POST /v1/sync HTTP/1.1\r\nContent-Length: \(PhoneSyncProtocol.maxBodyBytes)\r\n\r\n", String(repeating: " ", count: PhoneSyncProtocol.maxBodyBytes)]) {
        } else {
            XCTFail("exactly 2 MB is allowed")
        }

        // Headers that never end are cut off.
        let endless = "GET /v1/ping HTTP/1.1\r\n" + String(repeating: "X-Pad: \(String(repeating: "a", count: 100))\r\n", count: 200)
        XCTAssertEqual(status(parse([endless])), 431)
        let manyHeaders = "GET /v1/ping HTTP/1.1\r\n" + String(repeating: "A: b\r\n", count: 150) + "\r\n"
        XCTAssertEqual(status(parse([manyHeaders])), 431)
    }

    func testResponsesAlwaysCloseAndNeverCache() {
        let text = String(decoding: PhoneSyncHTTPResponse.error(403, "Invalid or expired pairing code").serialized(), as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("HTTP/1.1 403 Forbidden\r\n"))
        XCTAssertTrue(text.contains("Content-Type: application/json; charset=utf-8\r\n"))
        XCTAssertTrue(text.contains("Content-Length: 43\r\n"))
        XCTAssertTrue(text.contains("Connection: close\r\n"))
        XCTAssertTrue(text.contains("Cache-Control: no-store\r\n"))
        XCTAssertTrue(text.hasSuffix("\r\n\r\n{\"error\":\"Invalid or expired pairing code\"}"))
    }

    // MARK: - 4. Loopback HTTP round trip

    private func startServer(
        _ engine: PhoneSyncEngine, preferredPort: UInt16 = 0, requestTimeout: TimeInterval = 15
    ) async throws -> (server: YapPhoneSyncServer, port: UInt16) {
        let server = YapPhoneSyncServer(
            engine: engine, preferredPort: preferredPort, advertise: false, requestTimeout: requestTimeout,
            addresses: { PhoneSyncNetwork.Addresses(lan: ["192.168.1.20"], tailscale: "100.101.102.103") })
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
    ) async throws -> (status: Int, json: [String: Any], headers: [String: String]) {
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
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields { headers["\(key)".lowercased()] = "\(value)" }
        return (http.statusCode, body, headers)
    }

    /// Sends raw bytes and returns everything the server says before it hangs up.
    private func raw(_ bytes: Data, port: UInt16, timeout: TimeInterval = 8) async -> String {
        await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
            let connection = NWConnection(
                host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            let queue = DispatchQueue(label: "yap.phone-sync.test-client")
            var received = Data()
            var finished = false
            func finish() {
                guard !finished else { return }
                finished = true
                connection.cancel()
                continuation.resume(returning: String(decoding: received, as: UTF8.self))
            }
            func read() {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, complete, error in
                    if let data { received.append(data) }
                    if complete || error != nil { finish() } else { read() }
                }
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if !bytes.isEmpty { connection.send(content: bytes, completion: .contentProcessed { _ in }) }
                    read()
                case .failed, .cancelled, .waiting:
                    finish()
                default:
                    break
                }
            }
            queue.asyncAfter(deadline: .now() + timeout) { finish() }
            connection.start(queue: queue)
        }
    }

    func testLoopbackRoundTripPingPairAndSync() async throws {
        let rig = makeRig(pin: "731904")
        rig.app.config.replacements = ["gonna": "going to"]
        let (server, port) = try await startServer(rig.engine)
        defer { server.stop() }

        let ping = try await http("GET", "/v1/ping", port: port)
        XCTAssertEqual(ping.status, 200)
        XCTAssertEqual(ping.json["app"] as? String, "yap")
        XCTAssertEqual(ping.json["version"] as? String, "1")
        XCTAssertEqual(ping.json["macName"] as? String, "Raj’s MacBook Pro")
        XCTAssertEqual(ping.json["pairingActive"] as? Bool, false)
        XCTAssertEqual(ping.headers["content-type"], "application/json; charset=utf-8")
        XCTAssertEqual(ping.headers["connection"], "close")

        // Not paired: sync is 401; and pairing with no code showing is 403.
        let payload: [String: Any] = ["deviceId": "IPHONE-1", "deviceName": "Raj’s iPhone", "since": 0]
        let unauthenticated = try await http("POST", "/v1/sync", port: port, json: payload)
        XCTAssertEqual(unauthenticated.status, 401)
        let forged = try await http("POST", "/v1/sync", port: port, token: PhoneSyncCrypto.makeToken(), json: payload)
        XCTAssertEqual(forged.status, 401)
        let pairBody: [String: Any] = ["pin": "731904", "deviceName": "Raj’s iPhone", "deviceId": "IPHONE-1"]
        let tooEarly = try await http("POST", "/v1/pair", port: port, json: pairBody)
        XCTAssertEqual(tooEarly.status, 403)
        XCTAssertEqual(tooEarly.json["error"] as? String, "Invalid or expired pairing code")

        rig.engine.pairing.begin()
        let pinging = try await http("GET", "/v1/ping", port: port)
        XCTAssertEqual(pinging.json["pairingActive"] as? Bool, true)
        let wrong = try await http(
            "POST", "/v1/pair", port: port, json: ["pin": "000000", "deviceName": "x", "deviceId": "IPHONE-1"])
        XCTAssertEqual(wrong.status, 403)

        let paired = try await http("POST", "/v1/pair", port: port, json: pairBody)
        XCTAssertEqual(paired.status, 200)
        let token = try XCTUnwrap(paired.json["token"] as? String)
        XCTAssertEqual(token.count, 64)
        XCTAssertEqual(paired.json["port"] as? Int, Int(port), "the port in the reply is the one really bound")
        XCTAssertEqual(paired.json["host"] as? String, "192.168.1.20", "loopback is never handed out as the host")
        XCTAssertEqual(paired.json["macName"] as? String, "Raj’s MacBook Pro")
        XCTAssertEqual(
            paired.json["tailscaleHost"] as? String, "100.101.102.103",
            "the Tailscale address goes along even when the iPhone paired over Wi-Fi, and without the port")

        var first = payload
        first["dictations"] = [[
            "id": "D-1", "text": "Pick up oat milk", "rawText": "pick up oat milk",
            "createdAt": t0.timeIntervalSince1970 - 60, "source": "keyboard", "wordCount": 4,
        ]]
        let synced = try await http("POST", "/v1/sync", port: port, token: token, json: first)
        XCTAssertEqual(synced.status, 200)
        XCTAssertEqual(
            Set(synced.json.keys),
            ["dictations", "vocabulary", "snippets", "ambientTurns", "serverTime", "macName", "tailscaleHost"])
        XCTAssertEqual(synced.json["tailscaleHost"] as? String, "100.101.102.103")
        XCTAssertEqual(synced.json["serverTime"] as? Double, t0.timeIntervalSince1970)
        XCTAssertEqual(synced.json["macName"] as? String, "Raj’s MacBook Pro")
        let vocabulary = try XCTUnwrap(synced.json["vocabulary"] as? [[String: Any]])
        XCTAssertEqual(vocabulary.count, 1)
        XCTAssertEqual(Set(vocabulary[0].keys), ["id", "spoken", "replacement", "updatedAt", "deleted"])
        XCTAssertEqual(vocabulary[0]["spoken"] as? String, "gonna")
        XCTAssertEqual(vocabulary[0]["replacement"] as? String, "going to")
        XCTAssertEqual(History.entries(from: rig.historyURL).map(\.text), ["Pick up oat milk"])

        // A reply of well over a megabyte arrives whole before the connection closes.
        let long = String(repeating: "lorem ipsum dolor sit amet ", count: 600)
        try writeHistory(
            (0..<100).map { macEntry("\($0) \(long)", secondsAfterT0: TimeInterval(-200 + $0)) }, to: rig.historyURL)
        let big = try await http("POST", "/v1/sync", port: port, token: token, json: payload)
        XCTAssertEqual(big.status, 200)
        let sent = try XCTUnwrap(big.json["dictations"] as? [[String: Any]])
        XCTAssertEqual(sent.count, 100)
        XCTAssertEqual((sent.last?["text"] as? String)?.count, "99 \(long)".count)
        XCTAssertGreaterThan(Int(big.headers["content-length"] ?? "0") ?? 0, 1_500_000)

        // Unpair: the same token stops working.
        rig.engine.devices.unpair(deviceId: "IPHONE-1")
        let revoked = try await http("POST", "/v1/sync", port: port, token: token, json: payload)
        XCTAssertEqual(revoked.status, 401)
    }

    func testServerRefusesOversizedBodiesAndTimesOutSlowRequests() async throws {
        let rig = makeRig()
        let (server, port) = try await startServer(rig.engine, requestTimeout: 0.4)
        defer { server.stop() }

        let huge = "POST /v1/sync HTTP/1.1\r\nHost: x\r\nContent-Length: \(PhoneSyncProtocol.maxBodyBytes + 1)\r\n\r\n"
        let tooBig = await raw(Data(huge.utf8), port: port)
        XCTAssertTrue(tooBig.hasPrefix("HTTP/1.1 413 "), tooBig)
        XCTAssertTrue(tooBig.contains("Connection: close"))

        let started = Date()
        let stalled = await raw(Data("GET /v1/ping HTTP/1.1\r\nHost: x\r\n".utf8), port: port)
        XCTAssertTrue(stalled.hasPrefix("HTTP/1.1 408 "), stalled)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)

        let silent = await raw(Data(), port: port)
        XCTAssertTrue(silent.hasPrefix("HTTP/1.1 408 "), "a caller that says nothing is dropped too")

        let malformed = await raw(Data("NOT HTTP AT ALL\r\n\r\n".utf8), port: port)
        XCTAssertTrue(malformed.hasPrefix("HTTP/1.1 400 "), malformed)

        // The server still answers afterwards.
        let ping = try await http("GET", "/v1/ping", port: port)
        XCTAssertEqual(ping.status, 200)
    }

    func testServerFallsBackToAnotherPortWhenThePreferredOneIsBusy() async throws {
        let first = makeRig(name: "first")
        let second = makeRig(name: "second")
        let (serverA, portA) = try await startServer(first.engine)
        defer { serverA.stop() }
        let (serverB, portB) = try await startServer(second.engine, preferredPort: portA)
        defer { serverB.stop() }
        XCTAssertNotEqual(portA, portB)
        XCTAssertNotEqual(portB, 0)
        let ping = try await http("GET", "/v1/ping", port: portB)
        XCTAssertEqual(ping.status, 200)
    }

    func testStoppedServerReleasesItsPort() async throws {
        let rig = makeRig()
        let (server, port) = try await startServer(rig.engine)
        server.stop()
        for _ in 0..<200 where server.status.isRunning { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(server.status, YapPhoneSyncServer.Status())
        let reply = await raw(Data("GET /v1/ping HTTP/1.1\r\n\r\n".utf8), port: port, timeout: 2)
        XCTAssertEqual(reply, "", "nothing answers once iPhone Sync is off")
    }

    func testTurningSyncOffAndOnKeepsThePort() async throws {
        let rig = makeRig()
        let (probe, port) = try await startServer(rig.engine)
        probe.stop()
        for _ in 0..<200 where probe.status.isRunning { try await Task.sleep(nanoseconds: 10_000_000) }

        let (server, bound) = try await startServer(rig.engine, preferredPort: port)
        defer { server.stop() }
        XCTAssertEqual(bound, port)
        // `stop` and `start` only queue their work, so the status can still read "running" from
        // before the first stop. Wait for the server to be seen going down and coming back.
        let statuses = StatusLog()
        server.onStatus = { statuses.append($0) }
        for _ in 0..<5 {
            server.stop()
            server.start()
        }
        for _ in 0..<400 where !statuses.restarted { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(statuses.restarted)
        XCTAssertEqual(server.status.port, port, "no drift to another port after a quick off and on")
        let ping = try await http("GET", "/v1/ping", port: port)
        XCTAssertEqual(ping.status, 200)
    }

    // MARK: - 5. Bidirectional merge

    func testWirePayloadFromTheSpecDecodes() throws {
        let json = """
        {
          "deviceId": "string", "deviceName": "string", "since": 1734600000.0,
          "dictations": [
            { "id": "uuid", "text": "...", "rawText": "...", "createdAt": 1734600000.0, "source": "actionButton", "wordCount": 12 }
          ],
          "vocabulary": [
            { "id": "uuid", "spoken": "...", "replacement": "...", "updatedAt": 1734600000.0, "deleted": false }
          ],
          "snippets": [
            { "id": "uuid", "trigger": "...", "expansion": "...", "updatedAt": 1734600000.0, "deleted": false }
          ],
          "ambientTurns": [
            { "id": "uuid", "speaker": "...", "text": "...", "timestamp": 1734600000.0, "source": "ambient" }
          ]
        }
        """
        let payload = try JSONDecoder().decode(YapSyncPayload.self, from: Data(json.utf8))
        XCTAssertEqual(payload.since, 1_734_600_000)
        XCTAssertEqual(payload.dictations, [YapSyncDictation(
            id: "uuid", text: "...", rawText: "...", createdAt: 1_734_600_000, source: "actionButton", wordCount: 12)])
        XCTAssertEqual(payload.vocabulary.first?.deleted, false)
        XCTAssertEqual(payload.snippets.first?.trigger, "...")
        XCTAssertEqual(payload.ambientTurns.first?.source, "ambient")

        // One broken entry is dropped by itself; missing lists and odd `since` values are tolerated.
        let messy = """
        { "since": -5, "dictations": [ {"id": 7}, {"id": "ok", "text": "hi", "createdAt": 10} ], "vocabulary": "nope" }
        """
        let lenient = try JSONDecoder().decode(YapSyncPayload.self, from: Data(messy.utf8))
        XCTAssertEqual(lenient.since, 0)
        XCTAssertEqual(lenient.dictations.map(\.id), ["ok"])
        XCTAssertEqual(lenient.dictations.first?.rawText, "hi")
        XCTAssertEqual(lenient.dictations.first?.wordCount, 1)
        XCTAssertTrue(lenient.vocabulary.isEmpty)
        XCTAssertTrue(lenient.snippets.isEmpty)
    }

    func testSyncMergesBothWaysAndIsIdempotent() async throws {
        let rig = makeRig()
        rig.app.config.vocabulary = ["Kubernetes"]
        rig.app.config.replacements = ["gonna": "going to"]
        rig.app.config.snippets = ["my email": "raj@example.com"]
        try writeHistory(
            [macEntry("Mac note one", secondsAfterT0: -600), macEntry("Mac note two", secondsAfterT0: -30)],
            to: rig.historyURL)
        let token = try await pair(rig)

        let stamp = t0.timeIntervalSince1970
        let payload: [String: Any] = [
            "since": 0,
            "dictations": [
                ["id": "D-1", "text": "Call the dentist", "rawText": "call the dentist", "createdAt": stamp - 300, "source": "keyboard", "wordCount": 3],
                ["id": "D-2", "text": "Buy stamps", "rawText": "Buy stamps", "createdAt": stamp - 900, "source": "actionButton", "wordCount": 2],
            ],
            "vocabulary": [
                ["id": "V-1", "spoken": "yap", "replacement": "Yap", "updatedAt": stamp - 50, "deleted": false],
                ["id": "V-2", "spoken": "Anthropic", "replacement": "Anthropic", "updatedAt": stamp - 50, "deleted": false],
            ],
            "snippets": [
                ["id": "S-1", "trigger": "my address", "expansion": "12 Lake Road\nPune", "updatedAt": stamp - 50, "deleted": false]
            ],
        ]
        let first = try await sync(rig, token: token, payload)

        // iPhone → Mac.
        XCTAssertEqual(rig.app.config.replacements, ["gonna": "going to", "yap": "Yap"])
        XCTAssertEqual(rig.app.config.vocabulary, ["Kubernetes", "Anthropic"])
        XCTAssertEqual(rig.app.config.snippets, ["my email": "raj@example.com", "my address": "12 Lake Road\nPune"])
        XCTAssertEqual(rig.app.applyCount, 1)
        XCTAssertEqual(rig.app.historyReloads, 1)
        let history = History.entries(from: rig.historyURL)
        XCTAssertEqual(
            history.map(\.text), ["Mac note two", "Call the dentist", "Mac note one", "Buy stamps"],
            "newest first: iPhone dictations sit where they belong in time")
        let dentist = try XCTUnwrap(history.first { $0.syncId == "D-1" })
        XCTAssertEqual(dentist.raw, "call the dentist")
        XCTAssertEqual(dentist.delivery, "iPhone")
        XCTAssertEqual(dentist.syncDevice, "IPHONE-1")
        XCTAssertEqual(dentist.syncSource, "keyboard")
        XCTAssertEqual(dentist.date, t0.addingTimeInterval(-300))
        XCTAssertNil(history.first { $0.syncId == "D-2" }?.raw, "raw is kept only when it differs")
        XCTAssertEqual(try permissions(rig.historyURL) & 0o077, 0)

        // Mac → iPhone.
        XCTAssertEqual(first.dictations.map(\.text), ["Mac note one", "Mac note two"])
        XCTAssertTrue(first.dictations.allSatisfy { $0.source == "mac" && UUID(uuidString: $0.id) != nil })
        XCTAssertEqual(first.dictations.map(\.wordCount), [3, 3])
        XCTAssertEqual(first.dictations.last?.createdAt, stamp - 30)
        XCTAssertEqual(first.serverTime, stamp)
        XCTAssertEqual(first.macName, "Raj’s MacBook Pro")
        let vocabulary = Dictionary(uniqueKeysWithValues: first.vocabulary.map { ($0.spoken, $0) })
        XCTAssertEqual(Set(vocabulary.keys), ["Kubernetes", "gonna", "yap", "Anthropic"])
        XCTAssertEqual(vocabulary["Kubernetes"]?.replacement, "Kubernetes", "a word to listen for replaces itself")
        XCTAssertEqual(vocabulary["gonna"]?.replacement, "going to")
        XCTAssertEqual(vocabulary["gonna"]?.updatedAt, stamp)
        XCTAssertEqual(vocabulary["yap"]?.id, "V-1", "the iPhone's identifier is kept")
        XCTAssertTrue(first.vocabulary.allSatisfy { !$0.deleted })
        XCTAssertEqual(Set(first.snippets.map(\.trigger)), ["my email", "my address"])
        XCTAssertEqual(first.snippets.first { $0.id == "S-1" }?.expansion, "12 Lake Road\nPune")

        // The same request again changes nothing anywhere.
        rig.clock.now = t0.addingTimeInterval(90)
        let historyBefore = try Data(contentsOf: rig.historyURL)
        let second = try await sync(rig, token: token, payload)
        XCTAssertEqual(try Data(contentsOf: rig.historyURL), historyBefore)
        XCTAssertEqual(rig.app.applyCount, 1)
        XCTAssertEqual(rig.app.historyReloads, 1)
        XCTAssertEqual(second.vocabulary, first.vocabulary)
        XCTAssertEqual(second.snippets, first.snippets)
        XCTAssertEqual(second.dictations, first.dictations, "the iPhone's own dictations are not sent back to it")
        XCTAssertEqual(rig.engine.devices.devices.first?.lastSyncedAt, stamp + 90)

        // `since` narrows what the Mac sends.
        let later = try await sync(rig, token: token, ["since": stamp - 100])
        XCTAssertEqual(later.dictations.map(\.text), ["Mac note two"])
        let nothingNew = try await sync(rig, token: token, ["since": stamp + 60])
        XCTAssertTrue(nothingNew.dictations.isEmpty)

        // A second iPhone gets the first one's dictations too, under their original identifiers.
        let other = try await pair(rig, deviceId: "IPAD-9", name: "Raj’s iPad")
        let fanOut = try await sync(rig, token: other, ["deviceId": "IPAD-9", "deviceName": "Raj’s iPad"])
        XCTAssertEqual(fanOut.dictations.map(\.id).filter { $0.hasPrefix("D-") }.sorted(), ["D-1", "D-2"])
        XCTAssertEqual(fanOut.dictations.first { $0.id == "D-2" }?.source, "actionButton")
    }

    func testTombstonesAndLastWriterWins() async throws {
        let rig = makeRig()
        rig.app.config.replacements = ["gonna": "going to", "wanna": "want to"]
        rig.app.config.snippets = ["sig": "— Raj"]
        let token = try await pair(rig)
        let stamp = t0.timeIntervalSince1970

        let first = try await sync(rig, token: token, [
            "vocabulary": [["id": "V-1", "spoken": "yap", "replacement": "Yap", "updatedAt": stamp - 50, "deleted": false]],
            "snippets": [["id": "S-1", "trigger": "addr", "expansion": "12 Lake Road", "updatedAt": stamp - 50, "deleted": false]],
        ])
        let gonnaID = try XCTUnwrap(first.vocabulary.first { $0.spoken == "gonna" }?.id)
        let wannaID = try XCTUnwrap(first.vocabulary.first { $0.spoken == "wanna" }?.id)
        XCTAssertEqual(rig.app.config.replacements["yap"], "Yap")

        // 1. The iPhone deletes its own entry: gone on the Mac, Mac entries untouched.
        rig.clock.now = t0.addingTimeInterval(100)
        let afterDelete = try await sync(rig, token: token, [
            "vocabulary": [["id": "V-1", "spoken": "yap", "replacement": "Yap", "updatedAt": stamp + 60, "deleted": true]],
            "snippets": [["id": "S-1", "trigger": "addr", "expansion": "", "updatedAt": stamp + 60, "deleted": true]],
        ])
        XCTAssertEqual(rig.app.config.replacements, ["gonna": "going to", "wanna": "want to"])
        XCTAssertEqual(rig.app.config.snippets, ["sig": "— Raj"])
        XCTAssertEqual(afterDelete.vocabulary.first { $0.id == "V-1" }?.deleted, true)
        XCTAssertEqual(afterDelete.snippets.first { $0.id == "S-1" }?.deleted, true)

        // 2. An out-of-date copy of that entry does not bring it back.
        _ = try await sync(rig, token: token, [
            "vocabulary": [["id": "V-1", "spoken": "yap", "replacement": "Yap", "updatedAt": stamp - 50, "deleted": false]]
        ])
        XCTAssertNil(rig.app.config.replacements["yap"])

        // 3. A stale delete for something the Mac changed more recently is ignored…
        _ = try await sync(rig, token: token, [
            "vocabulary": [["id": gonnaID, "spoken": "gonna", "replacement": "going to", "updatedAt": stamp - 500, "deleted": true]]
        ])
        XCTAssertEqual(rig.app.config.replacements["gonna"], "going to")
        // …and a newer edit from the iPhone wins.
        rig.clock.now = t0.addingTimeInterval(200)
        _ = try await sync(rig, token: token, [
            "vocabulary": [["id": gonnaID, "spoken": "gonna", "replacement": "going to be", "updatedAt": stamp + 150, "deleted": false]]
        ])
        XCTAssertEqual(rig.app.config.replacements["gonna"], "going to be")

        // 4. Removing something on the Mac travels to the iPhone as a tombstone.
        rig.app.config.replacements.removeValue(forKey: "wanna")
        rig.clock.now = t0.addingTimeInterval(300)
        let macDelete = try await sync(rig, token: token, [:])
        let wanna = try XCTUnwrap(macDelete.vocabulary.first { $0.id == wannaID })
        XCTAssertTrue(wanna.deleted)
        XCTAssertEqual(wanna.updatedAt, stamp + 300)
        // The iPhone still holding the old live copy does not undo the Mac's removal.
        _ = try await sync(rig, token: token, [
            "vocabulary": [["id": wannaID, "spoken": "wanna", "replacement": "want to", "updatedAt": stamp, "deleted": false]]
        ])
        XCTAssertNil(rig.app.config.replacements["wanna"])

        // 5. Editing on the Mac bumps the entry so the edit wins over the iPhone's older copy.
        rig.app.config.snippets["sig"] = "— Raj G."
        rig.clock.now = t0.addingTimeInterval(400)
        let macEdit = try await sync(rig, token: token, [:])
        let sig = try XCTUnwrap(macEdit.snippets.first { $0.trigger == "sig" })
        XCTAssertEqual(sig.expansion, "— Raj G.")
        XCTAssertEqual(sig.updatedAt, stamp + 400)

        // 6. Both devices made the same phrase on their own: the Mac's newer one stays, and the
        //    iPhone is told to drop its duplicate. An older Mac one gives way instead.
        rig.clock.now = t0.addingTimeInterval(500)
        let clash = try await sync(rig, token: token, [
            "snippets": [
                ["id": "S-OLD", "trigger": "sig", "expansion": "Cheers, R", "updatedAt": stamp + 10, "deleted": false]
            ],
            "vocabulary": [
                ["id": "V-NEW", "spoken": "gonna", "replacement": "gonna!", "updatedAt": stamp + 450, "deleted": false]
            ],
        ])
        XCTAssertEqual(rig.app.config.snippets["sig"], "— Raj G.", "a Mac entry is never clobbered by an older one")
        XCTAssertEqual(clash.snippets.first { $0.id == "S-OLD" }?.deleted, true)
        XCTAssertEqual(clash.snippets.filter { $0.trigger == "sig" && !$0.deleted }.map(\.id), [sig.id])
        XCTAssertEqual(rig.app.config.replacements["gonna"], "gonna!")
        XCTAssertEqual(clash.vocabulary.filter { $0.spoken == "gonna" && !$0.deleted }.map(\.id), ["V-NEW"])
        XCTAssertEqual(clash.vocabulary.first { $0.id == gonnaID }?.deleted, true)

        // 7. The tables survive a relaunch: a new engine on the same files knows the same history.
        rig.engine.flush()
        XCTAssertEqual(try permissions(rig.stateURL), 0o600)
        let app = rig.app
        let relaunched = PhoneSyncEngine(
            host: PhoneSyncEngine.Host(
                readConfig: { app.config }, applyConfig: { app.config = $0 }, historyURL: rig.historyURL,
                now: { self.t0.addingTimeInterval(600) }),
            devices: PhoneSyncDeviceStore(url: rig.devicesURL), stateURL: rig.stateURL)
        let response = await relaunched.respond(
            to: try request("POST", "/v1/sync", token: token, json: ["deviceId": "IPHONE-1", "since": 0]),
            connection: connection)
        let again = try JSONDecoder().decode(YapSyncResponse.self, from: response.body)
        XCTAssertEqual(again.vocabulary, clash.vocabulary)
        XCTAssertEqual(again.snippets, clash.snippets)
    }

    func testTableReconcileAndPruneRules() {
        var table = PhoneSyncTable()
        XCTAssertTrue(table.reconcile(with: [("a", "1"), ("b", "2")], now: 100))
        XCTAssertFalse(table.reconcile(with: [("b", "2"), ("a", "1")], now: 200), "nothing changed, nothing restamped")
        XCTAssertEqual(table.records.map(\.updatedAt), [100, 100])

        // Removed and added back: the same entry returns, newer than its tombstone.
        let id = table.records[0].id
        table.reconcile(with: [("b", "2")], now: 300)
        XCTAssertEqual(table.records.first { $0.id == id }?.deleted, true)
        table.reconcile(with: [("a", "9"), ("b", "2")], now: 300)
        let revived = table.records.first { $0.id == id }
        XCTAssertEqual(revived?.deleted, false)
        XCTAssertEqual(revived?.value, "9")
        XCTAssertGreaterThan(revived?.updatedAt ?? 0, 300, "a clock that stands still cannot make an edit lose")
        XCTAssertEqual(table.records.count, 2)

        // Duplicate identifiers in one request: the newest is used, whatever the order.
        let edits = table.merge([
            PhoneSyncRecord(id: "X", key: "c", value: "new", updatedAt: 50, deleted: false),
            PhoneSyncRecord(id: "x", key: "c", value: "old", updatedAt: 40, deleted: false),
        ], now: 400)
        XCTAssertEqual(edits, [.set(key: "c", value: "new")])

        // Renaming on the iPhone moves the entry on the Mac.
        let renamed = table.merge([PhoneSyncRecord(id: "X", key: "d", value: "new", updatedAt: 60, deleted: false)], now: 400)
        XCTAssertEqual(renamed, [.remove(key: "c"), .set(key: "d", value: "new")])

        // Old tombstones are forgotten; live entries never are.
        table.reconcile(with: [("b", "2")], now: 500)
        XCTAssertEqual(table.records.filter(\.deleted).count, 2)
        table.prune(now: 500 + PhoneSyncTable.tombstoneLifetime + 1)
        XCTAssertEqual(table.records.map(\.key), ["b"])
    }

    func testInboundDictationsAreSanitizedAndNeverDuplicated() async throws {
        let rig = makeRig()
        try writeHistory([macEntry("From the Mac", secondsAfterT0: -40)], to: rig.historyURL)
        let token = try await pair(rig)
        let stamp = t0.timeIntervalSince1970
        let macID = PhoneSyncDictations.localID(for: macEntry("From the Mac", secondsAfterT0: -40))

        let response = try await sync(rig, token: token, [
            "dictations": [
                ["id": "D-1", "text": "  Real one  ", "rawText": "real one", "createdAt": stamp - 10, "source": "app", "wordCount": 2],
                ["id": "d-1", "text": "Same id, different case", "rawText": "", "createdAt": stamp - 9, "source": "app", "wordCount": 4],
                ["id": macID, "text": "From the Mac", "rawText": "From the Mac", "createdAt": stamp - 40, "source": "mac", "wordCount": 3],
                ["id": macID.lowercased(), "text": "From the Mac", "rawText": "From the Mac", "createdAt": stamp - 40, "source": "app", "wordCount": 3],
                ["id": "D-EMPTY", "text": "   ", "rawText": "", "createdAt": stamp - 5, "source": "app", "wordCount": 0],
                ["id": "", "text": "No id", "rawText": "", "createdAt": stamp - 5, "source": "app", "wordCount": 2],
                ["id": "D-ZERO", "text": "No time", "rawText": "", "createdAt": 0, "source": "app", "wordCount": 2],
                ["id": "D-FUTURE", "text": "From tomorrow", "rawText": "", "createdAt": stamp + 86_400, "source": "siri", "wordCount": 2],
            ]
        ])
        let history = History.entries(from: rig.historyURL)
        XCTAssertEqual(history.map(\.text), ["From tomorrow", "Real one", "From the Mac"])
        XCTAssertEqual(history.first?.date, t0, "a phone whose clock runs ahead cannot write into the future")
        XCTAssertEqual(history.first?.syncSource, "app", "an unknown source falls back to app")
        XCTAssertEqual(response.dictations.map(\.text), ["From the Mac"])
        XCTAssertEqual(response.dictations.first?.id, macID)

        // Sent again, together with one new dictation: only the new one is added.
        _ = try await sync(rig, token: token, [
            "dictations": [
                ["id": "D-1", "text": "Real one", "rawText": "real one", "createdAt": stamp - 10, "source": "app", "wordCount": 2],
                ["id": "D-2", "text": "Second", "rawText": "Second", "createdAt": stamp - 20, "source": "app", "wordCount": 1],
            ]
        ])
        XCTAssertEqual(
            History.entries(from: rig.historyURL).map(\.text), ["From tomorrow", "Real one", "Second", "From the Mac"])
        XCTAssertEqual(rig.app.historyReloads, 2)
    }

    func testOutboundDictationsAreCappedAtTheNewestHundred() throws {
        let entries = (0..<140).map { macEntry("Note \($0)", secondsAfterT0: TimeInterval($0)) }
        let newestFirst = Array(entries.reversed())
        let out = PhoneSyncDictations.outbound(from: newestFirst, since: 0, excludingDevice: "IPHONE-1")
        XCTAssertEqual(out.count, 100)
        XCTAssertEqual(out.first?.text, "Note 40")
        XCTAssertEqual(out.last?.text, "Note 139")
        XCTAssertEqual(Set(out.map(\.id)).count, 100)
        XCTAssertEqual(out.first?.id, PhoneSyncDictations.localID(for: entries[40]), "identifiers are stable across syncs")
    }

    func testHistoryOffSyncsNoDictationsEitherWay() async throws {
        let rig = makeRig()
        rig.app.config.history = false
        try writeHistory([macEntry("Older Mac note", secondsAfterT0: -40)], to: rig.historyURL)
        let before = try Data(contentsOf: rig.historyURL)
        let token = try await pair(rig)
        let response = try await sync(rig, token: token, [
            "dictations": [["id": "D-1", "text": "Private", "rawText": "", "createdAt": t0.timeIntervalSince1970 - 5, "source": "app", "wordCount": 1]]
        ])
        XCTAssertTrue(response.dictations.isEmpty)
        XCTAssertEqual(try Data(contentsOf: rig.historyURL), before)
        XCTAssertEqual(rig.app.historyReloads, 0)
    }

    func testImportSyncedCreatesAPrivateFileAndIgnoresEntriesWithoutAnID() throws {
        let url = tmp.appendingPathComponent("fresh/history.jsonl")
        let entry = HistoryEntry(
            at: PhoneSyncDictations.timestamp(t0), text: "Hello", raw: nil, audioSeconds: nil, transcribeMs: nil,
            delivery: "iPhone", syncId: "D-1", syncDevice: "IPHONE-1", syncSource: "app")
        XCTAssertEqual(History.importSynced([macEntry("no id", secondsAfterT0: 0)], to: url), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(History.importSynced([entry, entry], to: url), 1)
        XCTAssertEqual(History.importSynced([entry], to: url), 0)
        XCTAssertEqual(try permissions(url), 0o600)
        XCTAssertEqual(History.entries(from: url), [entry])
    }

    // MARK: - 6. Ambient Vault

    private func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    @discardableResult
    private func writeSession(
        id: String, startedSecondsAgo: TimeInterval, isAmbient: Bool, lines: [(speaker: String, text: String)],
        in root: URL
    ) throws -> URL {
        let start = t0.addingTimeInterval(-startedSecondsAgo)
        let doc = MeetingTranscriptDocument(
            id: id, title: isAmbient ? "Ambient" : "Standup", createdAt: iso(start),
            endedAt: iso(start.addingTimeInterval(Double(lines.count) * 10)), status: .completed,
            captureMode: .singleMic, languageMode: .auto,
            speakers: [MeetingSpeaker(id: "S0", displayName: "Pooja", isYou: false), MeetingSpeaker(id: "S1", displayName: "Raj", isYou: true)],
            segments: lines.enumerated().map { index, line in
                MeetingSegment(
                    speakerId: line.speaker == "Pooja" ? "S0" : "S1", speakerLabel: line.speaker,
                    start: Double(index) * 10, end: Double(index) * 10 + 8, text: line.text, channel: .mixed)
            },
            metrics: MeetingQualityMetadata(durationSeconds: Double(lines.count) * 10),
            isPinned: false, isAmbient: isAmbient)
        let dir = root.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try MeetingStore.saveTranscript(doc, in: dir)
        try MeetingStore.saveSummary(MeetingStore.summaryRecord(for: doc, directoryPath: dir.path), in: dir)
        return dir
    }

    func testRecentTurnsCoverThirtyMinutesOfAmbientAndMeetings() throws {
        let root = tmp.appendingPathComponent("meetings", isDirectory: true)
        try writeSession(
            id: "amb-recent", startedSecondsAgo: 300, isAmbient: true,
            lines: [("Pooja", "The launch moved to Thursday"), ("Raj", "I will tell the team")], in: root)
        try writeSession(
            id: "mtg-recent", startedSecondsAgo: 1200, isAmbient: false,
            lines: [("Raj", "Standup: shipping iPhone sync today")], in: root)
        try writeSession(
            id: "amb-old", startedSecondsAgo: 45 * 60, isAmbient: true,
            lines: [("Pooja", "This was said forty five minutes ago")], in: root)

        let turns = PhoneSyncTurns.recent(now: t0, meetingsRoot: root, ambientVaultEnabled: false)
        XCTAssertEqual(turns.map(\.text), [
            "Standup: shipping iPhone sync today", "The launch moved to Thursday", "I will tell the team",
        ])
        XCTAssertEqual(turns.map(\.source), ["meeting", "ambient", "ambient"])
        XCTAssertEqual(turns.map(\.speaker), ["Raj", "Pooja", "Raj"])
        XCTAssertEqual(turns[1].timestamp, t0.timeIntervalSince1970 - 300)
        XCTAssertTrue(turns.allSatisfy { UUID(uuidString: $0.id) != nil })
        XCTAssertEqual(
            turns.map(\.id), PhoneSyncTurns.recent(now: t0, meetingsRoot: root, ambientVaultEnabled: false).map(\.id),
            "a turn keeps its identifier from one sync to the next")

        // More than a hundred turns: the newest hundred.
        try writeSession(
            id: "amb-long", startedSecondsAgo: 1500, isAmbient: true,
            lines: (0..<130).map { ("Raj", "Long conversation line number \($0) about something distinct \($0 * 7)") },
            in: root)
        let capped = PhoneSyncTurns.recent(now: t0, meetingsRoot: root, ambientVaultEnabled: false)
        XCTAssertEqual(capped.count, PhoneSyncProtocol.maxAmbientTurns)
        XCTAssertEqual(capped.map(\.timestamp), capped.map(\.timestamp).sorted())
    }

    func testAmbientVaultLockReturnsNoTurnsAndNeverPromptsOrDecrypts() async throws {
        let root = tmp.appendingPathComponent("meetings", isDirectory: true)
        let ambientDir = try writeSession(
            id: "amb-secret", startedSecondsAgo: 300, isAmbient: true,
            lines: [("Pooja", "Confidential roadmap item"), ("Raj", "Keep this locked with Touch ID")], in: root)
        try writeSession(
            id: "mtg-open", startedSecondsAgo: 600, isAmbient: false,
            lines: [("Raj", "Meeting turn from a normal meeting")], in: root)
        XCTAssertEqual(PhoneSyncTurns.recent(now: t0, meetingsRoot: root, ambientVaultEnabled: false).count, 3)

        // Vault switched on in Settings: nothing at all leaves the Mac, even from plaintext sessions.
        XCTAssertEqual(PhoneSyncTurns.recent(now: t0, meetingsRoot: root, ambientVaultEnabled: true), [])

        // The live Ambient controller reports a locked vault: same.
        let locked = LiveAmbientRecapInput(
            isEnabled: true, isVaultLocked: true, hasActiveLockedEpisode: true, activeDocument: nil)
        XCTAssertEqual(
            PhoneSyncTurns.recent(now: t0, liveAmbient: locked, meetingsRoot: root, ambientVaultEnabled: false), [])

        // A session sealed on disk stays sealed even with the setting now off: it is skipped
        // without ever asking the key backend (no Touch ID prompt), and the rest still syncs.
        var unlockAttempts = 0
        let backend = SoftwareVaultBackend(onAuthorize: { _, _ in unlockAttempts += 1 })
        _ = try AmbientVault.sealSession(in: ambientDir, backend: backend)
        XCTAssertTrue(AmbientVault.isSessionEncrypted(in: ambientDir))
        let afterSeal = PhoneSyncTurns.recent(now: t0, meetingsRoot: root, ambientVaultEnabled: false)
        XCTAssertEqual(afterSeal.map(\.text), ["Meeting turn from a normal meeting"])
        XCTAssertEqual(unlockAttempts, 0)

        // End to end through `/v1/sync`: with the vault on, `ambientTurns` is an empty array.
        let vaultOn = FakeApp()
        vaultOn.config.ambientEncryptWithSecureEnclave = true
        let rig = makeRig(recentTurns: { now in
            PhoneSyncTurns.recent(
                now: now, meetingsRoot: root,
                ambientVaultEnabled: await MainActor.run { vaultOn.config.ambientEncryptWithSecureEnclave })
        })
        let token = try await pair(rig)
        let response = await rig.engine.respond(
            to: try request("POST", "/v1/sync", token: token, json: ["deviceId": "IPHONE-1", "since": 0]),
            connection: connection)
        XCTAssertEqual(response.status, 200)
        let json = try object(response)
        XCTAssertEqual((json["ambientTurns"] as? [Any])?.count, 0)
        let text = String(decoding: response.body, as: UTF8.self)
        XCTAssertTrue(text.contains("\"ambientTurns\":[]"))
        XCTAssertFalse(text.contains("Confidential"))
        XCTAssertFalse(text.contains("Meeting turn"))

        // Vault off again: the sealed session is still withheld, the open meeting comes through.
        await MainActor.run { vaultOn.config.ambientEncryptWithSecureEnclave = false }
        let open = try await sync(rig, token: token, [:])
        XCTAssertEqual(open.ambientTurns.map(\.text), ["Meeting turn from a normal meeting"])
        XCTAssertEqual(open.ambientTurns.first?.source, "meeting")
        XCTAssertEqual(unlockAttempts, 0)
    }

    func testTurnsSentByTheIPhoneAreNotStoredOnTheMac() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let response = try await sync(rig, token: token, [
            "ambientTurns": [["id": "T-1", "speaker": "Raj", "text": "Said to the phone", "timestamp": t0.timeIntervalSince1970, "source": "ambient"]]
        ])
        XCTAssertTrue(response.ambientTurns.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.historyURL.path))
    }

    // MARK: - 7. Config, network helpers

    func testConfigDefaultsAndSnippetsApplyToDictation() throws {
        let legacy = try JSONDecoder().decode(Config.self, from: Data("{}".utf8))
        XCTAssertFalse(legacy.phoneSyncEnabled, "iPhone Sync is off until the user turns it on")
        XCTAssertTrue(legacy.phoneSyncAutoPasteEnabled, "auto-paste is allowed unless the user turns it off")
        XCTAssertTrue(legacy.snippets.isEmpty)

        var config = Config()
        config.phoneSyncEnabled = true
        config.phoneSyncAutoPasteEnabled = false
        config.snippets = ["my address": "12 Lake Road", "sig": "from snippets"]
        config.replacements = ["sig": "from replacements"]
        let url = tmp.appendingPathComponent("config.json")
        config.save(to: url)
        let loaded = Config.load(from: url)
        XCTAssertTrue(loaded.phoneSyncEnabled)
        XCTAssertFalse(loaded.phoneSyncAutoPasteEnabled)
        XCTAssertEqual(loaded.snippets, config.snippets)

        XCTAssertEqual(loaded.effectiveReplacements, ["my address": "12 Lake Road", "sig": "from replacements"])
        let rewritten = DictationReplacements(loaded.effectiveReplacements).apply(to: "Send it to my address please")
        XCTAssertEqual(rewritten, "Send it to 12 Lake Road please")
    }

    func testOnlyLocalAndTailnetCallersAreServed() {
        func local(_ text: String) -> Bool {
            if let v4 = IPv4Address(text) { return PhoneSyncNetwork.isLocalPeer(.ipv4(v4)) }
            return PhoneSyncNetwork.isLocalPeer(.ipv6(IPv6Address(text)!))
        }
        for address in ["127.0.0.1", "10.0.0.7", "172.16.4.2", "172.31.255.1", "192.168.1.44", "169.254.10.1",
                        "100.64.0.1", "100.101.102.103", "100.127.255.254", "::1", "fe80::1c2a:3bff:fe4d:5e6f",
                        "fd7a:115c:a1e0::1", "::ffff:192.168.1.5"] {
            XCTAssertTrue(local(address), address)
        }
        for address in ["8.8.8.8", "172.32.0.1", "172.15.0.1", "100.63.255.255", "100.128.0.1", "192.169.1.1",
                        "2001:4860:4860::8888", "::ffff:8.8.8.8"] {
            XCTAssertFalse(local(address), address)
        }
        XCTAssertFalse(PhoneSyncNetwork.isLocalPeer(.name("example.com", nil)))
    }

    func testPairingHostPrefersAnAddressTheIPhoneCanReuse() {
        let both = PhoneSyncNetwork.Addresses(lan: ["192.168.1.20", "10.0.0.3"], tailscale: "100.101.102.103")
        func host(_ text: String, _ addresses: PhoneSyncNetwork.Addresses) -> String? {
            if let v4 = IPv4Address(text) { return PhoneSyncNetwork.pairingHost(dialed: .ipv4(v4), addresses: addresses) }
            return PhoneSyncNetwork.pairingHost(dialed: .ipv6(IPv6Address(text)!), addresses: addresses)
        }
        XCTAssertEqual(host("10.0.0.3", both), "10.0.0.3", "the IPv4 address it dialed is returned as is")
        XCTAssertEqual(host("100.101.102.103", both), "100.101.102.103", "over Tailscale it keeps the Tailscale address")
        XCTAssertEqual(host("fe80::1c2a:3bff:fe4d:5e6f%en0", both), "192.168.1.20", "Bonjour's link-local address is swapped")
        XCTAssertEqual(host("fd7a:115c:a1e0::1", both), "100.101.102.103")
        XCTAssertEqual(host("127.0.0.1", both), "192.168.1.20")
        XCTAssertEqual(host("::ffff:10.0.0.3", both), "10.0.0.3")
        XCTAssertEqual(PhoneSyncNetwork.pairingHost(dialed: nil, addresses: both), "192.168.1.20")
        let tailnetOnly = PhoneSyncNetwork.Addresses(lan: [], tailscale: "100.101.102.103")
        XCTAssertEqual(host("fe80::1", tailnetOnly), "100.101.102.103")
        XCTAssertEqual(host("127.0.0.1", PhoneSyncNetwork.Addresses()), "127.0.0.1")
        XCTAssertEqual(both.preferred, "192.168.1.20")
        XCTAssertNil(PhoneSyncNetwork.Addresses().preferred)
    }

    func testStableIdentifiersAndLastSyncedLabel() {
        let a = PhoneSyncText.stableID("yap.dictation.v1", "2026-12-19T10:00:00Z", "hello")
        XCTAssertEqual(a, PhoneSyncText.stableID("yap.dictation.v1", "2026-12-19T10:00:00Z", "hello"))
        XCTAssertNotEqual(a, PhoneSyncText.stableID("yap.dictation.v1", "2026-12-19T10:00:00Z", "hello!"))
        XCTAssertNotEqual(
            PhoneSyncText.stableID("n", "ab", "c"), PhoneSyncText.stableID("n", "a", "bc"),
            "parts are kept apart, so different splits never collide")
        XCTAssertNotNil(UUID(uuidString: a))

        XCTAssertEqual(PhoneSyncText.truncated("Raj’s MacBook Pro", utf8Bytes: 63), "Raj’s MacBook Pro")
        let long = PhoneSyncText.truncated(String(repeating: "é", count: 40), utf8Bytes: 63)
        XCTAssertEqual(long.utf8.count, 62, "cut on a character boundary, within Bonjour's 63 bytes")

        var device = PhoneSyncDevice(deviceId: "x", deviceName: "iPhone", tokenHash: "", pairedAt: 0, lastSyncedAt: nil)
        XCTAssertEqual(PhoneSyncSettingsSection.lastSynced(device, now: t0), "Paired · hasn’t synced yet")
        device.lastSyncedAt = t0.timeIntervalSince1970 - 20
        XCTAssertEqual(PhoneSyncSettingsSection.lastSynced(device, now: t0), "Synced just now")
        device.lastSyncedAt = t0.timeIntervalSince1970 - 3600
        XCTAssertTrue(PhoneSyncSettingsSection.lastSynced(device, now: t0).hasPrefix("Synced "))
    }

    // MARK: - 8. Settings

    /// Renders the iPhone Sync group off, mid-pairing and paired. The PNGs land in
    /// $TMPDIR/yap-window-previews, from made-up state.
    @MainActor
    func testSettingsSectionRendersOffPairingAndPaired() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("yap-window-previews")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let addresses = PhoneSyncNetwork.Addresses(lan: ["192.168.1.20"], tailscale: "100.101.102.103")
        let iPhone = PhoneSyncDevice(
            deviceId: "IPHONE-1", deviceName: "Raj’s iPhone", tokenHash: "", pairedAt: 0,
            lastSyncedAt: Date().timeIntervalSince1970 - 240)
        let states: [(String, Bool, PhoneSyncSnapshot, NSAppearance.Name)] = [
            ("off", false, PhoneSyncSnapshot(macName: "Raj’s MacBook Pro", addresses: addresses), .aqua),
            ("pairing", true, PhoneSyncSnapshot(
                isRunning: true, port: 48391, advertising: true, macName: "Raj’s MacBook Pro", addresses: addresses,
                pairing: PhoneSyncPairingCode(pin: "048215", expiresAt: Date().addingTimeInterval(287))), .aqua),
            ("pairing-dark", true, PhoneSyncSnapshot(
                isRunning: true, port: 48391, advertising: true, macName: "Raj’s MacBook Pro", addresses: addresses,
                pairing: PhoneSyncPairingCode(pin: "048215", expiresAt: Date().addingTimeInterval(25)),
                devices: [iPhone]), .darkAqua),
            ("paired", true, PhoneSyncSnapshot(
                isRunning: true, port: 51234, advertising: false, macName: "Raj’s MacBook Pro", addresses: addresses,
                devices: [iPhone, PhoneSyncDevice(
                    deviceId: "IPAD", deviceName: "Raj’s iPad", tokenHash: "", pairedAt: 0, lastSyncedAt: nil)]), .darkAqua),
        ]
        for (name, enabled, snapshot, appearance) in states {
            var config = Config()
            config.phoneSyncEnabled = enabled
            let store = AppStore(config: config, state: DaemonState())
            store.phoneSync.snapshot = snapshot
            let size = CGSize(width: 580, height: 520)
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            let host = NSHostingView(rootView: Form { PhoneSyncSettingsSection(store: store) }.formStyle(.grouped))
            host.sizingOptions = []
            host.frame = NSRect(origin: .zero, size: size)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
            bitmap.size = size
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(png.count, 5_000, "\(name) rendered something")
            try png.write(to: directory.appendingPathComponent("iphone-sync-\(name).png"))
        }
    }

    // MARK: - 9. Action Button paste

    private let pasteBody: [String: Any] = [
        "id": "A-1", "text": "Ship it on Thursday", "rawText": "ship it on thursday", "source": "actionButton",
        "deviceName": "Raj’s iPhone",
    ]

    private func paste(_ rig: Rig, token: String?, _ changes: [String: Any] = [:]) async throws -> PhoneSyncHTTPResponse {
        var body = pasteBody
        body.merge(changes) { _, new in new }
        return await rig.engine.respond(
            to: try request("POST", "/v1/paste", token: token, json: body), connection: connection)
    }

    func testPasteNeedsAPairedIPhoneAndAWellFormedRequest() async throws {
        let rig = makeRig()
        let token = try await pair(rig)

        let missing = try await paste(rig, token: nil)
        XCTAssertEqual(missing.status, 401)
        XCTAssertEqual(missing.headers["WWW-Authenticate"], "Bearer")
        XCTAssertEqual(try object(missing) as? [String: String], ["error": "Unauthorized"])
        for bad in [PhoneSyncCrypto.makeToken(), String(token.dropLast()), token.uppercased(), ""] {
            let response = try await paste(rig, token: bad)
            XCTAssertEqual(response.status, 401, bad)
        }

        // A web page cannot make this Mac type, even with a token it somehow got hold of.
        var fromBrowser = try request("POST", "/v1/paste", token: token, json: pasteBody)
        fromBrowser.headers["origin"] = "https://evil.example"
        let browser = await rig.engine.respond(to: fromBrowser, connection: connection)
        XCTAssertEqual(browser.status, 403)

        let wrongMethod = await rig.engine.respond(
            to: try request("GET", "/v1/paste", token: token), connection: connection)
        XCTAssertEqual(wrongMethod.status, 405)
        XCTAssertEqual(wrongMethod.headers["Allow"], "POST")

        for (name, changes) in [
            ("empty", ["text": ""]), ("spaces", ["text": "  \n\t "]), ("only control characters", ["text": "\u{1B}\u{07}"]),
            ("no id", ["id": ""]), ("id with a newline", ["id": "A\n1"]),
            ("id too long", ["id": String(repeating: "a", count: 129)]),
            ("too long", ["text": String(repeating: "a", count: PhoneSyncLimits.dictationText + 1)]),
            ("text is not a string", ["text": 7]),
        ] as [(String, [String: Any])] {
            let response = try await paste(rig, token: token, changes)
            XCTAssertEqual(response.status, 400, name)
            XCTAssertNotNil(try object(response)["error"] as? String, name)
        }
        let garbage = await rig.engine.respond(
            to: PhoneSyncHTTPRequest(
                method: "POST", path: "/v1/paste", headers: ["authorization": "Bearer \(token)"],
                body: Data("{nope".utf8)),
            connection: connection)
        XCTAssertEqual(garbage.status, 400)
        var missingText = pasteBody
        missingText.removeValue(forKey: "text")
        let noText = await rig.engine.respond(
            to: try request("POST", "/v1/paste", token: token, json: missingText), connection: connection)
        XCTAssertEqual(noText.status, 400)

        // None of the above so much as looked at the Mac, let alone typed.
        XCTAssertEqual(rig.mac.asked, [])
        XCTAssertEqual(rig.mac.typed, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.historyURL.path))

        // An unpaired iPhone can no longer paste.
        let ok = try await paste(rig, token: token)
        XCTAssertEqual(ok.status, 200)
        XCTAssertEqual(rig.mac.typed.count, 1)
        rig.engine.devices.unpair(deviceId: "IPHONE-1")
        let revoked = try await paste(rig, token: token, ["id": "A-2"])
        XCTAssertEqual(revoked.status, 401)
        XCTAssertEqual(rig.mac.typed.count, 1)
    }

    func testPasteDeclinesInOrderAndNeverTypes() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let onePassword = PhoneSyncPasteApp(name: "1Password", bundleID: "com.1password.1password", pid: 77)
        let field = PhoneSyncPasteElement(role: "AXTextField")

        // (name, expected reason, the questions put to the Mac, how the Mac is set up)
        let cases: [(String, PhoneSyncPasteDecline, [String], (Rig) -> Void)] = [
            ("switched off in Settings", .disabled, [], { $0.app.config.phoneSyncAutoPasteEnabled = false }),
            ("locked", .screenLocked, ["session"], { $0.mac.unlocked = false }),
            ("no Accessibility access", .noAccessibility, ["session", "trust"], { $0.mac.trusted = false }),
            ("1Password in front", .passwordManager, ["session", "trust", "front"], { $0.mac.front = onePassword }),
            ("Passwords in front", .passwordManager, ["session", "trust", "front"], {
                $0.mac.front = PhoneSyncPasteApp(name: "Passwords", bundleID: "com.apple.Passwords", pid: 78)
            }),
            ("a password prompt from the system", .passwordManager, ["session", "trust", "front"], {
                $0.mac.front = PhoneSyncPasteApp(name: "SecurityAgent", bundleID: "com.apple.SecurityAgent", pid: 79)
            }),
            ("1Password's quick-access panel over Cursor", .passwordManager, ["session", "trust", "front", "element"], {
                var floating = field
                floating.owner = onePassword
                $0.mac.element = floating
            }),
            ("a native password field", .secureField, ["session", "trust", "front", "element"], {
                $0.mac.element = PhoneSyncPasteElement(role: "AXSecureTextField")
            }),
            ("a web password field", .secureField, ["session", "trust", "front", "element"], {
                $0.mac.element = PhoneSyncPasteElement(role: "AXTextField", subrole: "AXSecureTextField")
            }),
            ("secure keyboard entry", .secureField, ["session", "trust", "front", "element"], {
                var secure = field
                secure.secureInput = true
                $0.mac.element = secure
            }),
            ("nothing has focus", .noFocusedInput, ["session", "trust", "front", "element"], { $0.mac.element = nil }),
            ("no app in front", .noFocusedInput, ["session", "trust", "front"], { $0.mac.front = nil }),
            ("an element that cannot be read", .noFocusedInput, ["session", "trust", "front", "element"], {
                $0.mac.element = PhoneSyncPasteElement(selectedTextSettable: true)
            }),
            ("a button", .noFocusedInput, ["session", "trust", "front", "element"], {
                $0.mac.element = PhoneSyncPasteElement(role: "AXButton")
            }),
            ("the desktop", .noFocusedInput, ["session", "trust", "front", "element"], {
                $0.mac.front = PhoneSyncPasteApp(name: "Finder", bundleID: "com.apple.finder", pid: 80)
                $0.mac.element = PhoneSyncPasteElement(role: "AXScrollArea")
            }),
            ("the paste did not go in", .insertFailed, ["session", "trust", "front", "element"], {
                $0.mac.insertSucceeds = false
            }),
        ]

        var seen = Set<PhoneSyncPasteDecline>()
        for (index, (name, reason, questions, arrange)) in cases.enumerated() {
            rig.app.config = Config()
            let mac = rig.mac
            (mac.unlocked, mac.trusted, mac.insertSucceeds, mac.asked) = (true, true, true, [])
            mac.front = PhoneSyncPasteApp(name: "Cursor", bundleID: "com.todesktop.230313mzl4w4u92", pid: 4242)
            mac.element = PhoneSyncPasteElement(role: "AXTextArea", inWebEngine: true)
            arrange(rig)

            let response = try await paste(rig, token: token, ["id": "DECLINED-\(index)"])
            XCTAssertEqual(response.status, 200, "\(name): declining is still 200, so the iPhone falls back quietly")
            let json = try object(response)
            XCTAssertEqual(Set(json.keys), ["pasted", "reason", "appName", "macName"], name)
            XCTAssertEqual(json["pasted"] as? Bool, false, name)
            XCTAssertEqual(json["reason"] as? String, reason.rawValue, name)
            XCTAssertTrue(json["appName"] is NSNull, name)
            XCTAssertEqual(json["macName"] as? String, "Raj’s MacBook Pro", name)
            XCTAssertEqual(mac.asked, questions, "\(name): later checks are not made once one fails")
            XCTAssertEqual(mac.typed, [], name)
            seen.insert(reason)
        }
        XCTAssertEqual(seen, Set(PhoneSyncPasteDecline.allCases), "every reason on the wire is covered")
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.historyURL.path), "a declined paste leaves no history")
        XCTAssertEqual(rig.app.historyReloads, 0)

        // A paste that failed is not remembered as done: the same dictation can go in next time.
        rig.app.config = Config()
        rig.mac.insertSucceeds = true
        let retried = try await paste(rig, token: token, ["id": "DECLINED-\(cases.count - 1)"])
        XCTAssertEqual(try object(retried)["pasted"] as? Bool, true)
        XCTAssertEqual(rig.mac.typed, ["Ship it on Thursday"])
    }

    func testPasteTypesOnceAndKeepsOneHistoryEntry() async throws {
        let rig = makeRig()
        try writeHistory([macEntry("Mac note", secondsAfterT0: -600)], to: rig.historyURL)
        let token = try await pair(rig)

        let response = try await paste(rig, token: token, ["text": "  Ship it on Thursday\r\n"])
        XCTAssertEqual(response.status, 200)
        let json = try object(response)
        XCTAssertEqual(Set(json.keys), ["pasted", "reason", "appName", "macName"])
        XCTAssertEqual(json["pasted"] as? Bool, true)
        XCTAssertTrue(json["reason"] is NSNull)
        XCTAssertEqual(json["appName"] as? String, "Cursor")
        XCTAssertEqual(json["macName"] as? String, "Raj’s MacBook Pro")
        XCTAssertTrue(String(decoding: response.body, as: UTF8.self).contains("\"reason\":null"))
        XCTAssertEqual(rig.mac.typed, ["Ship it on Thursday"])
        XCTAssertEqual(rig.mac.asked, ["session", "trust", "front", "element"])

        // It is in history at once, marked as coming from the iPhone's Action Button.
        var history = History.entries(from: rig.historyURL)
        XCTAssertEqual(history.map(\.text), ["Ship it on Thursday", "Mac note"])
        let entry = try XCTUnwrap(history.first)
        XCTAssertEqual(entry.syncId, "A-1")
        XCTAssertEqual(entry.syncDevice, "IPHONE-1")
        XCTAssertEqual(entry.syncSource, "actionButton")
        XCTAssertEqual(entry.raw, "ship it on thursday")
        XCTAssertEqual(entry.delivery, "Pasted from Raj’s iPhone")
        XCTAssertEqual(entry.appBundleID, "com.todesktop.230313mzl4w4u92")
        XCTAssertEqual(entry.date, t0)
        XCTAssertEqual(rig.app.historyReloads, 1)
        XCTAssertEqual(try permissions(rig.historyURL) & 0o077, 0)
        XCTAssertNil(rig.engine.devices.devices.first?.lastSyncedAt, "a paste is not a sync")

        // The iPhone never heard the answer and asks again: nothing is typed a second time,
        // whatever now has focus.
        rig.mac.front = PhoneSyncPasteApp(name: "Notes", bundleID: "com.apple.Notes", pid: 9)
        rig.mac.asked = []
        for id in ["A-1", "a-1"] {
            let again = try await paste(rig, token: token, ["id": id])
            XCTAssertEqual(try object(again)["pasted"] as? Bool, true)
            XCTAssertEqual(try object(again)["appName"] as? String, "Cursor")
        }
        XCTAssertEqual(rig.mac.typed, ["Ship it on Thursday"])
        XCTAssertEqual(rig.mac.asked, [])
        XCTAssertEqual(History.entries(from: rig.historyURL).count, 2)
        XCTAssertEqual(rig.app.historyReloads, 1)

        // The next sync carries the same dictation: still one entry, and it is not sent back.
        rig.clock.now = t0.addingTimeInterval(30)
        let synced = try await sync(rig, token: token, [
            "dictations": [[
                "id": "A-1", "text": "Ship it on Thursday", "rawText": "ship it on thursday",
                "createdAt": t0.timeIntervalSince1970 - 2, "source": "actionButton", "wordCount": 4,
            ]]
        ])
        history = History.entries(from: rig.historyURL)
        XCTAssertEqual(history.map(\.text), ["Ship it on Thursday", "Mac note"])
        XCTAssertEqual(history.filter { $0.syncId?.lowercased() == "a-1" }.count, 1)
        XCTAssertEqual(rig.app.historyReloads, 1)
        XCTAssertEqual(synced.dictations.map(\.text), ["Mac note"])

        // Another paired device does get it, under the iPhone's identifier.
        let other = try await pair(rig, deviceId: "IPAD-9", name: "Raj’s iPad")
        let fanOut = try await sync(rig, token: other, ["deviceId": "IPAD-9", "deviceName": "Raj’s iPad"])
        XCTAssertEqual(fanOut.dictations.first { $0.id == "A-1" }?.source, "actionButton")

        // A second dictation is typed into whatever has focus now. The same identifier from a
        // different device is a different dictation.
        let second = try await paste(rig, token: token, ["id": "A-2", "text": "And one more", "rawText": "And one more", "deviceName": ""])
        XCTAssertEqual(try object(second)["appName"] as? String, "Notes")
        let fromPad = try await paste(rig, token: other, ["id": "A-1", "text": "From the iPad", "source": "siri"])
        XCTAssertEqual(try object(fromPad)["pasted"] as? Bool, true)
        XCTAssertEqual(rig.mac.typed, ["Ship it on Thursday", "And one more", "From the iPad"])
        let newest = History.entries(from: rig.historyURL).first { $0.syncId == "A-2" }
        XCTAssertEqual(newest?.delivery, "Pasted from Raj’s iPhone", "without a name in the request, the paired one is used")
        XCTAssertNil(newest?.raw, "raw is kept only when it differs")
    }

    func testPasteWithHistoryOffTypesButKeepsNothing() async throws {
        let rig = makeRig()
        rig.app.config.history = false
        let token = try await pair(rig)
        let response = try await paste(rig, token: token)
        XCTAssertEqual(try object(response)["pasted"] as? Bool, true)
        XCTAssertEqual(rig.mac.typed, ["Ship it on Thursday"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.historyURL.path))
        XCTAssertEqual(rig.app.historyReloads, 0)
    }

    func testPasteWaitsBrieflyForAnAppThatIsStillDescribingItself() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let blank = PhoneSyncPasteElement(role: "AXWindow", inWebEngine: true, settling: true)

        // The composer shows up on the third look.
        rig.mac.upcoming = [blank, blank]
        let found = try await paste(rig, token: token)
        XCTAssertEqual(try object(found)["pasted"] as? Bool, true)
        XCTAssertEqual(rig.mac.asked.filter { $0 == "element" }.count, 3)
        XCTAssertEqual(rig.mac.typed.count, 1)

        // It never does: a bounded number of looks, then a clean decline.
        rig.mac.asked = []
        rig.mac.element = blank
        let never = try await paste(rig, token: token, ["id": "A-2"])
        XCTAssertEqual(never.status, 200)
        XCTAssertEqual(try object(never)["reason"] as? String, "noFocusedInput")
        XCTAssertEqual(rig.mac.asked.filter { $0 == "element" }.count, PhoneSyncProtocol.pasteSettleAttempts)

        // An app that has settled is asked once. So is one whose focus is a password field,
        // settling or not.
        rig.mac.asked = []
        rig.mac.element = PhoneSyncPasteElement(role: "AXWindow", inWebEngine: true)
        _ = try await paste(rig, token: token, ["id": "A-3"])
        XCTAssertEqual(rig.mac.asked.filter { $0 == "element" }.count, 1)
        rig.mac.asked = []
        rig.mac.element = PhoneSyncPasteElement(role: "AXTextField", subrole: "AXSecureTextField", settling: true)
        let secure = try await paste(rig, token: token, ["id": "A-4"])
        XCTAssertEqual(try object(secure)["reason"] as? String, "secureField")
        XCTAssertEqual(rig.mac.asked.filter { $0 == "element" }.count, 1)
        XCTAssertEqual(rig.mac.typed.count, 1)
    }

    func testOnlyEditableTextInputsCountAsAPasteTarget() {
        func editable(_ element: PhoneSyncPasteElement) -> Bool { PhoneSyncPasteTarget.isEditableInput(element) }

        for role in ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"] {
            XCTAssertTrue(editable(PhoneSyncPasteElement(role: role)), role)
            XCTAssertFalse(editable(PhoneSyncPasteElement(role: role, enabled: false)), "\(role), disabled")
        }
        // A terminal or custom view that takes typed text says so through `AXSelectedText`.
        XCTAssertTrue(editable(PhoneSyncPasteElement(role: "AXGroup", selectedTextSettable: true)))
        XCTAssertFalse(editable(PhoneSyncPasteElement(role: "AXGroup", enabled: false, selectedTextSettable: true)))

        // Web content: a settable selection and either `AXEditable` or a character count.
        XCTAssertTrue(editable(PhoneSyncPasteElement(role: "AXWebArea", selectedTextRangeSettable: true, editable: true)))
        XCTAssertTrue(editable(PhoneSyncPasteElement(
            role: "AXWebArea", selectedTextRangeSettable: true, hasCharacterCount: true)))
        XCTAssertFalse(editable(PhoneSyncPasteElement(role: "AXWebArea")), "a page that is only being read")
        XCTAssertFalse(editable(PhoneSyncPasteElement(role: "AXWebArea", selectedTextRangeSettable: true)))
        XCTAssertFalse(editable(PhoneSyncPasteElement(role: "AXWebArea", editable: true, hasCharacterCount: true)))
        // A bare container only counts inside a Chromium or Electron app.
        let container = PhoneSyncPasteElement(role: "AXGroup", selectedTextRangeSettable: true, editable: true)
        XCTAssertFalse(editable(container))
        var inElectron = container
        inElectron.inWebEngine = true
        XCTAssertTrue(editable(inElectron))
        XCTAssertFalse(editable(PhoneSyncPasteElement(role: "AXGroup", inWebEngine: true)))
        XCTAssertFalse(editable(PhoneSyncPasteElement(
            role: "AXWindow", selectedTextRangeSettable: true, editable: true, inWebEngine: true)))

        // Buttons, menus, scroll bars and the like never match, whatever they claim.
        for role in ["AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXMenu",
                     "AXMenuItem", "AXMenuBar", "AXMenuBarItem", "AXScrollBar", "AXSlider", "AXImage",
                     "AXStaticText", "AXLink", "AXList", "AXOutline", "AXTable", "AXRow", "AXToolbar"] {
            XCTAssertFalse(editable(PhoneSyncPasteElement(role: role)), role)
            XCTAssertFalse(editable(PhoneSyncPasteElement(
                role: role, selectedTextSettable: true, selectedTextRangeSettable: true, editable: true,
                hasCharacterCount: true, inWebEngine: true)), "\(role), claiming to be editable")
        }
        for role in ["AXScrollArea", "AXWindow", "AXApplication", "AXUnknown", "AXLayoutArea", "AXSplitGroup", ""] {
            XCTAssertFalse(editable(PhoneSyncPasteElement(role: role)), role)
        }
        XCTAssertFalse(editable(PhoneSyncPasteElement()), "no role at all")
        // An element that could not be read might be a password field, so it never counts.
        XCTAssertFalse(editable(PhoneSyncPasteElement(selectedTextSettable: true)))
        XCTAssertFalse(editable(PhoneSyncPasteElement(
            role: "", selectedTextSettable: true, selectedTextRangeSettable: true, editable: true, inWebEngine: true)))

        XCTAssertTrue(PhoneSyncPasteTarget.isSecure(PhoneSyncPasteElement(role: "AXSecureTextField")))
        XCTAssertTrue(PhoneSyncPasteTarget.isSecure(PhoneSyncPasteElement(role: "AXTextField", subrole: "AXSecureTextField")))
        XCTAssertFalse(PhoneSyncPasteTarget.isSecure(PhoneSyncPasteElement(role: "AXTextField", subrole: "AXSearchField")))

        for bundle in ["com.1password.1password", "com.1password.1password.helper", "com.agilebits.onepassword7",
                       "com.bitwarden.desktop", "com.apple.Passwords", "com.apple.keychainaccess",
                       "com.dashlane.Dashlane", "org.keepassxc.keepassxc", "COM.BITWARDEN.DESKTOP"] {
            XCTAssertTrue(LylaControlPrivacy.isPasswordManager(bundleID: bundle), bundle)
        }
        for bundle in ["com.todesktop.230313mzl4w4u92", "com.apple.Notes", "com.1password.1passwordx", ""] {
            XCTAssertFalse(LylaControlPrivacy.isPasswordManager(bundleID: bundle), bundle)
        }
        XCTAssertFalse(LylaControlPrivacy.isPasswordManager(bundleID: nil))
    }

    @MainActor
    func testPasteGoesToTheAppThatOwnsTheFocusedField() {
        let cursor = PhoneSyncPasteApp(name: "Cursor", bundleID: "com.todesktop.230313mzl4w4u92", pid: 4242)
        func verdict(_ element: PhoneSyncPasteElement?) -> PhoneSyncPasteTarget.Verdict {
            PhoneSyncPasteTarget.verdict(enabled: true, environment: PhoneSyncPasteEnvironment(
                sessionUnlocked: { true }, accessibilityTrusted: { true }, frontmostApp: { cursor },
                focusedElement: { _ in element }))
        }
        XCTAssertEqual(verdict(PhoneSyncPasteElement(role: "AXTextArea")), .paste(cursor))

        // Spotlight floating over Cursor: the text goes to Spotlight, and the reply says so.
        let spotlight = PhoneSyncPasteApp(name: "Spotlight", bundleID: "com.apple.Spotlight", pid: 600)
        XCTAssertEqual(verdict(PhoneSyncPasteElement(owner: spotlight, role: "AXTextField")), .paste(spotlight))

        // A renderer process working for the frontmost app is not named.
        let helper = PhoneSyncPasteApp(name: nil, bundleID: "com.apple.WebKit.WebContent", pid: 601)
        XCTAssertEqual(verdict(PhoneSyncPasteElement(owner: helper, role: "AXTextArea")), .paste(cursor))

        // A password manager's helper owning the field is still a password manager.
        let vault = PhoneSyncPasteApp(name: nil, bundleID: "com.1password.1password.helper", pid: 602)
        XCTAssertEqual(verdict(PhoneSyncPasteElement(owner: vault, role: "AXTextField")), .decline(.passwordManager))

        // An engine nobody wired to a Mac declines everything and never types.
        XCTAssertEqual(PhoneSyncPasteTarget.verdict(enabled: true, environment: .nowhere), .decline(.screenLocked))
        XCTAssertEqual(PhoneSyncPasteTarget.verdict(enabled: false, environment: .nowhere), .decline(.disabled))
    }

    func testSessionLockAndSecureInputChecks() {
        XCTAssertTrue(PhoneSyncPasteTarget.sessionUnlocked(["kCGSSessionOnConsoleKey": true]))
        XCTAssertTrue(PhoneSyncPasteTarget.sessionUnlocked([
            "kCGSSessionOnConsoleKey": NSNumber(value: true), "CGSSessionScreenIsLocked": NSNumber(value: false),
        ]))
        XCTAssertFalse(PhoneSyncPasteTarget.sessionUnlocked([
            "kCGSSessionOnConsoleKey": true, "CGSSessionScreenIsLocked": true,
        ]))
        XCTAssertFalse(PhoneSyncPasteTarget.sessionUnlocked([
            "kCGSSessionOnConsoleKey": true, "CGSSessionScreenIsLocked": NSNumber(value: 1),
        ]))
        XCTAssertFalse(PhoneSyncPasteTarget.sessionUnlocked(["kCGSSessionOnConsoleKey": false]), "switched to another user")
        XCTAssertFalse(PhoneSyncPasteTarget.sessionUnlocked([:]))
        XCTAssertFalse(PhoneSyncPasteTarget.sessionUnlocked(nil), "no session at all, as over SSH")

        let held: [String: Any] = ["kCGSSessionSecureInputPID": NSNumber(value: 4242)]
        XCTAssertTrue(PhoneSyncPasteTarget.holdsSecureInput([4242], session: held, secureInputEnabled: true))
        XCTAssertTrue(PhoneSyncPasteTarget.holdsSecureInput([9, 4242], session: held, secureInputEnabled: true))
        XCTAssertFalse(
            PhoneSyncPasteTarget.holdsSecureInput([9], session: held, secureInputEnabled: true),
            "another app that left secure entry on does not block the field in front")
        XCTAssertFalse(PhoneSyncPasteTarget.holdsSecureInput([4242], session: held, secureInputEnabled: false))
        XCTAssertFalse(PhoneSyncPasteTarget.holdsSecureInput([4242], session: [:], secureInputEnabled: true))
        XCTAssertFalse(PhoneSyncPasteTarget.holdsSecureInput([4242], session: nil, secureInputEnabled: true))
    }

    func testPasteTextIsCleanedAndTheWireFormatMatchesTheSpec() throws {
        XCTAssertEqual(PhoneSyncText.pasteable("  Hello there \n"), "Hello there")
        XCTAssertEqual(PhoneSyncText.pasteable("one\r\ntwo\rthree\nfour"), "one\ntwo\nthree\nfour")
        XCTAssertEqual(PhoneSyncText.pasteable("a\tb"), "a\tb")
        XCTAssertEqual(
            PhoneSyncText.pasteable("rm -rf\u{1B}[2J \u{07}now\u{00}\u{7F}"), "rm -rf[2J now",
            "escape and other control characters never reach a terminal")
        XCTAssertEqual(PhoneSyncText.pasteable("Family 👨‍👩‍👧 café"), "Family 👨‍👩‍👧 café", "joined emoji and accents survive")
        XCTAssertEqual(PhoneSyncText.pasteable(" \r\n\t "), "")

        let request = try JSONDecoder().decode(PhoneSyncPasteRequest.self, from: Data("""
        { "id": "uuid", "text": "formatted text to paste", "rawText": "optional raw text", "source": "actionButton", "deviceName": "Raj's iPhone" }
        """.utf8))
        XCTAssertEqual(request, PhoneSyncPasteRequest(
            id: "uuid", text: "formatted text to paste", rawText: "optional raw text", source: "actionButton",
            deviceName: "Raj's iPhone"))
        let minimal = try JSONDecoder().decode(PhoneSyncPasteRequest.self, from: Data(#"{"id":"x","text":"hi"}"#.utf8))
        XCTAssertEqual(minimal, PhoneSyncPasteRequest(id: "x", text: "hi"))
        XCTAssertEqual(minimal.source, "actionButton")
        XCTAssertNil(minimal.rawText)
        XCTAssertThrowsError(try JSONDecoder().decode(PhoneSyncPasteRequest.self, from: Data(#"{"id":"x"}"#.utf8)))

        let pasted = PhoneSyncHTTPResponse.json(200, PhoneSyncPasteResponse(
            pasted: true, reason: nil, appName: "Cursor", macName: "Raj's MacBook Pro"))
        XCTAssertEqual(
            String(decoding: pasted.body, as: UTF8.self),
            #"{"appName":"Cursor","macName":"Raj's MacBook Pro","pasted":true,"reason":null}"#)
        let declined = PhoneSyncHTTPResponse.json(200, PhoneSyncPasteResponse(
            pasted: false, reason: .secureField, appName: nil, macName: "Raj's MacBook Pro"))
        XCTAssertEqual(
            String(decoding: declined.body, as: UTF8.self),
            #"{"appName":null,"macName":"Raj's MacBook Pro","pasted":false,"reason":"secureField"}"#)
        XCTAssertEqual(
            try JSONDecoder().decode(PhoneSyncPasteResponse.self, from: declined.body),
            PhoneSyncPasteResponse(pasted: false, reason: .secureField, appName: nil, macName: "Raj's MacBook Pro"))
        XCTAssertEqual(
            Set(PhoneSyncPasteDecline.allCases.map(\.rawValue)),
            ["disabled", "screenLocked", "noAccessibility", "passwordManager", "secureField", "noFocusedInput", "insertFailed"])
    }

    func testLoopbackPasteRoundTrip() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let (server, port) = try await startServer(rig.engine)
        defer { server.stop() }

        let unauthenticated = try await http("POST", "/v1/paste", port: port, json: pasteBody)
        XCTAssertEqual(unauthenticated.status, 401)
        let forged = try await http("POST", "/v1/paste", port: port, token: PhoneSyncCrypto.makeToken(), json: pasteBody)
        XCTAssertEqual(forged.status, 401)
        var empty = pasteBody
        empty["text"] = "   "
        let blank = try await http("POST", "/v1/paste", port: port, token: token, json: empty)
        XCTAssertEqual(blank.status, 400)
        let withOrigin = await raw(Data((
            "POST /v1/paste HTTP/1.1\r\nHost: x\r\nOrigin: https://evil.example\r\nAuthorization: Bearer \(token)\r\n"
                + "Content-Length: 2\r\n\r\n{}").utf8), port: port)
        XCTAssertTrue(withOrigin.hasPrefix("HTTP/1.1 403 "), withOrigin)
        XCTAssertEqual(rig.mac.typed, [])

        let pasted = try await http("POST", "/v1/paste", port: port, token: token, json: pasteBody)
        XCTAssertEqual(pasted.status, 200)
        XCTAssertEqual(pasted.json["pasted"] as? Bool, true)
        XCTAssertTrue(pasted.json["reason"] is NSNull)
        XCTAssertEqual(pasted.json["appName"] as? String, "Cursor")
        XCTAssertEqual(pasted.json["macName"] as? String, "Raj’s MacBook Pro")
        XCTAssertEqual(pasted.headers["content-type"], "application/json; charset=utf-8")
        XCTAssertEqual(rig.mac.typed, ["Ship it on Thursday"])

        rig.mac.unlocked = false
        var next = pasteBody
        next["id"] = "A-2"
        let locked = try await http("POST", "/v1/paste", port: port, token: token, json: next)
        XCTAssertEqual(locked.status, 200)
        XCTAssertEqual(locked.json["pasted"] as? Bool, false)
        XCTAssertEqual(locked.json["reason"] as? String, "screenLocked")
        XCTAssertEqual(rig.mac.typed.count, 1)
    }

    // MARK: - 10. Tailscale address

    private func interface(
        _ name: String, _ address: String, flags: Int32 = IFF_UP | IFF_RUNNING
    ) -> PhoneSyncNetwork.Interface {
        PhoneSyncNetwork.Interface(name: name, octets: address.split(separator: ".").map { UInt8($0)! }, flags: flags)
    }

    func testTailscaleIPv4RangeIsExactlyOneHundredSixtyFourSlashTen() {
        for address in ["100.64.0.1", "100.64.0.0", "100.100.100.100", "100.101.102.103", "100.127.255.254",
                        "100.127.255.255"] {
            XCTAssertTrue(PhoneSyncNetwork.isTailscaleIPv4(address), address)
            XCTAssertTrue(PhoneSyncNetwork.isTailscaleIPv4(address.split(separator: ".").map { UInt8($0)! }), address)
        }
        for address in ["100.63.255.255", "100.63.0.1", "100.128.0.1", "100.128.255.255", "100.0.0.1", "100.255.0.1",
                        "192.168.1.20", "192.168.100.64", "10.100.64.1", "101.64.0.1", "99.64.0.1", "172.16.0.1",
                        "127.0.0.1", "8.8.8.8"] {
            XCTAssertFalse(PhoneSyncNetwork.isTailscaleIPv4(address), address)
            XCTAssertFalse(PhoneSyncNetwork.isTailscaleIPv4(address.split(separator: ".").map { UInt8($0)! }), address)
        }
        // Only a bare dotted address counts: never one with a port, a name, or a stray character.
        for text in ["", "100.64.0.1:48391", "100.64.0", "100.64.0.1.2", "100.64.0.256", "100.64.0.-1", "100.64..1",
                     " 100.64.0.1", "100.64.0.1\n", "100.64.0.+1", "100.64.0.0001", "mac.tailnet.ts.net",
                     "fd7a:115c:a1e0::1", "１００.64.0.1"] {
            XCTAssertFalse(PhoneSyncNetwork.isTailscaleIPv4(text), text)
        }
        XCTAssertFalse(PhoneSyncNetwork.isTailscaleIPv4([100, 64, 0]))
        XCTAssertFalse(PhoneSyncNetwork.isTailscaleIPv4([UInt8]()))
    }

    func testTailscaleAddressComesFromAnActiveInterfacePreferringUtun() {
        let wifi = interface("en0", "192.168.1.20")
        let loopback = interface("lo0", "127.0.0.1", flags: IFF_UP | IFF_RUNNING | IFF_LOOPBACK)

        // Tailscale connected: its `utun` address, and the LAN address is unchanged.
        let connected = [loopback, wifi, interface("utun4", "100.101.102.103")]
        XCTAssertEqual(PhoneSyncNetwork.tailscaleIPv4(among: connected), "100.101.102.103")
        XCTAssertEqual(
            PhoneSyncNetwork.addresses(from: connected),
            PhoneSyncNetwork.Addresses(lan: ["192.168.1.20"], tailscale: "100.101.102.103"))

        // `utun` wins over the same range on another interface, whichever is listed first.
        let carrier = interface("en5", "100.64.0.1")
        XCTAssertEqual(
            PhoneSyncNetwork.tailscaleIPv4(among: [carrier, wifi, interface("utun9", "100.127.255.254")]),
            "100.127.255.254")
        XCTAssertEqual(
            PhoneSyncNetwork.tailscaleIPv4(among: [interface("utun9", "100.127.255.254"), carrier]), "100.127.255.254")
        XCTAssertEqual(
            PhoneSyncNetwork.tailscaleIPv4(among: [carrier, wifi]), "100.64.0.1",
            "without a utun interface the range alone is enough")
        XCTAssertEqual(
            PhoneSyncNetwork.tailscaleIPv4(among: [interface("utun2", "100.64.0.7"), interface("utun5", "100.64.0.9")]),
            "100.64.0.7", "between two, the first one listed")

        // Not connected: an interface that is down, not running, or loopback is ignored.
        XCTAssertNil(PhoneSyncNetwork.tailscaleIPv4(among: [loopback, wifi]))
        XCTAssertNil(PhoneSyncNetwork.tailscaleIPv4(among: []))
        XCTAssertNil(PhoneSyncNetwork.tailscaleIPv4(among: [interface("utun4", "100.101.102.103", flags: 0)]))
        XCTAssertNil(PhoneSyncNetwork.tailscaleIPv4(among: [interface("utun4", "100.101.102.103", flags: IFF_UP)]))
        XCTAssertNil(PhoneSyncNetwork.tailscaleIPv4(among: [interface("utun4", "100.101.102.103", flags: IFF_RUNNING)]))
        XCTAssertNil(PhoneSyncNetwork.tailscaleIPv4(
            among: [interface("lo0", "100.64.0.1", flags: IFF_UP | IFF_RUNNING | IFF_LOOPBACK)]))
        XCTAssertEqual(
            PhoneSyncNetwork.tailscaleIPv4(
                among: [interface("utun4", "100.101.102.103", flags: IFF_UP), interface("utun6", "100.64.0.9")]),
            "100.64.0.9", "a utun that is down does not hide one that is up")

        // Other tunnels and other ranges are not Tailscale.
        for address in ["100.63.255.255", "100.128.0.1", "192.168.1.20", "10.8.0.2", "172.16.0.9"] {
            XCTAssertNil(PhoneSyncNetwork.tailscaleIPv4(among: [interface("utun3", address)]), address)
        }
        XCTAssertEqual(
            PhoneSyncNetwork.addresses(from: [interface("utun3", "10.8.0.2"), interface("en1", "10.0.0.3"), wifi]),
            PhoneSyncNetwork.Addresses(lan: ["192.168.1.20", "10.0.0.3"], tailscale: nil),
            "a VPN's private address is not offered as this Mac's Wi-Fi address")

        // Settings says what the Tailscale address is for only when there is one.
        let onTailnet = PhoneSyncNetwork.addresses(from: connected)
        let offTailnet = PhoneSyncNetwork.addresses(from: [loopback, wifi])
        XCTAssertTrue(PhoneSyncSettingsSection.addressCaption(onTailnet).contains("saves the Tailscale address"))
        XCTAssertTrue(PhoneSyncSettingsSection.addressCaption(offTailnet).hasPrefix("Turn on Tailscale"))
        XCTAssertTrue(PhoneSyncSettingsSection.pairingHint(onTailnet).contains("Tailscale"))
        XCTAssertFalse(PhoneSyncSettingsSection.pairingHint(offTailnet).contains("Tailscale"))

        // The real interfaces of whatever Mac runs the tests: an address in range, or nothing.
        if let live = PhoneSyncNetwork.tailscaleHost() {
            XCTAssertTrue(PhoneSyncNetwork.isTailscaleIPv4(live), live)
        }
        XCTAssertEqual(PhoneSyncNetwork.addresses().tailscale, PhoneSyncNetwork.tailscaleIPv4(among: PhoneSyncNetwork.interfaces()))
    }

    func testPairAndSyncReportTheTailscaleHostOnlyWhenThereIsOne() async throws {
        let rig = makeRig(pin: "480215")
        let pairBody: [String: Any] = ["pin": "480215", "deviceName": "Raj’s iPhone", "deviceId": "IPHONE-1"]
        let syncBody: [String: Any] = ["deviceId": "IPHONE-1", "deviceName": "Raj’s iPhone", "since": 0]
        let onTailnet = PhoneSyncConnectionInfo(localHost: "192.168.1.20", port: 48391, tailscaleHost: "100.101.102.103")

        // POST /v1/pair, Tailscale connected: the bare address, exactly as the iPhone decodes it.
        rig.engine.pairing.begin()
        let paired = await rig.engine.respond(to: try request("POST", "/v1/pair", json: pairBody), connection: onTailnet)
        XCTAssertEqual(paired.status, 200)
        let pairJSON = try object(paired)
        XCTAssertEqual(Set(pairJSON.keys), ["token", "macName", "host", "port", "tailscaleHost"])
        XCTAssertEqual(pairJSON["tailscaleHost"] as? String, "100.101.102.103")
        XCTAssertEqual(pairJSON["host"] as? String, "192.168.1.20", "the address it paired on is still its own field")
        XCTAssertEqual(pairJSON["port"] as? Int, 48391)
        let token = try XCTUnwrap(pairJSON["token"] as? String)
        XCTAssertEqual(
            String(decoding: paired.body, as: UTF8.self),
            #"{"host":"192.168.1.20","macName":"Raj’s MacBook Pro","port":48391,"tailscaleHost":"100.101.102.103","token":"\#(token)"}"#)

        // POST /v1/sync, Tailscale connected.
        let synced = await rig.engine.respond(
            to: try request("POST", "/v1/sync", token: token, json: syncBody), connection: onTailnet)
        XCTAssertEqual(synced.status, 200)
        XCTAssertEqual(
            Set(try object(synced).keys),
            ["dictations", "vocabulary", "snippets", "ambientTurns", "serverTime", "macName", "tailscaleHost"])
        XCTAssertEqual(try object(synced)["tailscaleHost"] as? String, "100.101.102.103")
        XCTAssertTrue(String(decoding: synced.body, as: UTF8.self).hasSuffix(#","tailscaleHost":"100.101.102.103","vocabulary":[]}"#))
        XCTAssertEqual(
            try JSONDecoder().decode(YapSyncResponse.self, from: synced.body).tailscaleHost, "100.101.102.103")

        // Tailscale off: the key is left out of both replies, never sent as null or "".
        let offTailnet = PhoneSyncConnectionInfo(localHost: "192.168.1.20", port: 48391, tailscaleHost: nil)
        let plainSync = await rig.engine.respond(
            to: try request("POST", "/v1/sync", token: token, json: syncBody), connection: offTailnet)
        XCTAssertEqual(
            Set(try object(plainSync).keys), ["dictations", "vocabulary", "snippets", "ambientTurns", "serverTime", "macName"])
        XCTAssertFalse(String(decoding: plainSync.body, as: UTF8.self).contains("tailscaleHost"))
        XCTAssertNil(try JSONDecoder().decode(YapSyncResponse.self, from: plainSync.body).tailscaleHost)
        rig.engine.pairing.begin()
        let plainPair = await rig.engine.respond(to: try request("POST", "/v1/pair", json: pairBody), connection: offTailnet)
        XCTAssertEqual(Set(try object(plainPair).keys), ["token", "macName", "host", "port"])
        XCTAssertFalse(String(decoding: plainPair.body, as: UTF8.self).contains("tailscaleHost"))
        let again = try XCTUnwrap(try object(plainPair)["token"] as? String)

        // Anything that is not a bare 100.64.0.0/10 address is never passed on.
        for wrong in ["100.101.102.103:48391", "192.168.1.20", "100.128.0.1", "100.63.255.255", "mac.tailnet.ts.net", ""] {
            let odd = PhoneSyncConnectionInfo(localHost: "192.168.1.20", port: 48391, tailscaleHost: wrong)
            let response = await rig.engine.respond(
                to: try request("POST", "/v1/sync", token: again, json: syncBody), connection: odd)
            XCTAssertEqual(response.status, 200)
            XCTAssertFalse(String(decoding: response.body, as: UTF8.self).contains("tailscaleHost"), wrong)
        }

        // Nobody learns the address without the code or a token, and ping never carries it.
        rig.engine.pairing.begin()
        var miss = pairBody
        miss["pin"] = "000000"
        for refused in [
            await rig.engine.respond(to: try request("POST", "/v1/pair", json: miss), connection: onTailnet),
            await rig.engine.respond(to: try request("POST", "/v1/sync", json: syncBody), connection: onTailnet),
            await rig.engine.respond(to: try request("GET", "/v1/ping"), connection: onTailnet),
        ] {
            XCTAssertFalse(String(decoding: refused.body, as: UTF8.self).contains("100.101.102.103"))
        }
    }

    func testTheServerLooksUpTheTailscaleAddressForPairAndSync() async throws {
        let rig = makeRig(pin: "731904")
        let pairBody: [String: Any] = ["pin": "731904", "deviceName": "Raj’s iPhone", "deviceId": "IPHONE-1"]
        let syncBody: [String: Any] = ["deviceId": "IPHONE-1", "deviceName": "Raj’s iPhone", "since": 0]

        // A Mac that is not on Tailscale: neither reply names an address.
        let offline = YapPhoneSyncServer(
            engine: rig.engine, preferredPort: 0, advertise: false,
            addresses: { PhoneSyncNetwork.Addresses(lan: ["192.168.1.20"], tailscale: nil) })
        offline.start()
        var offlinePort: UInt16?
        for _ in 0..<400 where offlinePort == nil {
            offlinePort = offline.status.isRunning ? offline.status.port : nil
            if offlinePort == nil { try await Task.sleep(nanoseconds: 15_000_000) }
        }
        let plainPort = try XCTUnwrap(offlinePort)
        rig.engine.pairing.begin()
        let plainPair = try await http("POST", "/v1/pair", port: plainPort, json: pairBody)
        XCTAssertEqual(plainPair.status, 200)
        XCTAssertEqual(Set(plainPair.json.keys), ["token", "macName", "host", "port"])
        let token = try XCTUnwrap(plainPair.json["token"] as? String)
        let plainSync = try await http("POST", "/v1/sync", port: plainPort, token: token, json: syncBody)
        XCTAssertEqual(plainSync.status, 200)
        XCTAssertNil(plainSync.json["tailscaleHost"])
        offline.stop()

        // Tailscale comes up: the next sync says so, with no need to pair again.
        let (server, port) = try await startServer(rig.engine)
        defer { server.stop() }
        let synced = try await http("POST", "/v1/sync", port: port, token: token, json: syncBody)
        XCTAssertEqual(synced.status, 200)
        XCTAssertEqual(synced.json["tailscaleHost"] as? String, "100.101.102.103")
        let ping = try await http("GET", "/v1/ping", port: port)
        XCTAssertNil(ping.json["tailscaleHost"])
        let unauthenticated = try await http("POST", "/v1/sync", port: port, json: syncBody)
        XCTAssertEqual(unauthenticated.status, 401)
        XCTAssertNil(unauthenticated.json["tailscaleHost"])
    }

    // MARK: - 11. iPhone diagnostic log

    private func logLines(_ url: URL) throws -> [String] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return String(decoding: try Data(contentsOf: url), as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
    }

    private func logs(
        _ rig: Rig, token: String?, _ lines: Any, deviceName: String = "Raj’s iPhone"
    ) async throws -> PhoneSyncHTTPResponse {
        await rig.engine.respond(
            to: try request(
                "POST", "/v1/logs", token: token, json: ["deviceId": "IPHONE-1", "deviceName": deviceName, "lines": lines]),
            connection: connection)
    }

    func testLogLinesAreSanitizedBeforeTheyAreKept() {
        func clean(_ raw: String) -> String? { PhoneSyncDiagnosticLog.sanitized(raw) }
        XCTAssertEqual(clean("sync finished in 212 ms"), "sync finished in 212 ms")
        XCTAssertEqual(clean("  padded  "), "padded")
        XCTAssertEqual(clean("col1\tcol2"), "col1\tcol2", "a tab is kept")

        // A line break inside a line can never start a line of its own in the file.
        XCTAssertEqual(clean("first\nsecond"), "first second")
        XCTAssertEqual(clean("first\r\nsecond\rthird"), "first second third")
        XCTAssertEqual(clean("a\n\n\r\n\nb"), "a b", "a run of breaks is one space")
        XCTAssertEqual(clean("a\u{2028}b\u{2029}c\u{85}d\u{0B}e\u{0C}f"), "a b c d e f")
        XCTAssertEqual(clean("ends with a break\r\n"), "ends with a break")
        XCTAssertEqual(clean("\n[2026-12-19T10:00:00Z] forged"), "[2026-12-19T10:00:00Z] forged")

        // No other ASCII control character survives: an escape sequence must not reach a terminal.
        XCTAssertEqual(clean("red\u{1B}[31malert\u{07}\u{00}\u{08}\u{7F}"), "red[31malert")
        var everyControl = ""
        for value in (0..<0x20).map(UInt8.init) + [0x7F] { everyControl.unicodeScalars.append(Unicode.Scalar(value)) }
        XCTAssertEqual(clean("a" + everyControl + "b"), "a\t b", "only the tab stays; the breaks become one space")
        XCTAssertEqual(clean("c1\u{9B}31m"), "c131m", "the 8-bit control characters go too")

        XCTAssertNil(clean(""))
        XCTAssertNil(clean("   \t "))
        XCTAssertNil(clean("\r\n\u{1B}\u{00}"))

        // 1,024 characters at most, cut on a character boundary.
        XCTAssertEqual(clean(String(repeating: "x", count: 1024))?.count, 1024)
        XCTAssertEqual(clean(String(repeating: "x", count: 5000))?.count, 1024)
        XCTAssertEqual(clean(String(repeating: "é", count: 3000)), String(repeating: "é", count: 1024))
        XCTAssertEqual(clean(String(repeating: "👩‍👩‍👧‍👦", count: 1200)), String(repeating: "👩‍👩‍👧‍👦", count: 1024))
        let stacked = clean("z" + String(repeating: "\u{0301}", count: 100_000))
        XCTAssertEqual(stacked?.count, 1)
        XCTAssertEqual(stacked?.unicodeScalars.count, 1024 * 8, "one character cannot carry an unbounded line")
    }

    func testLogLinesGetOneTimestampAndTheDeviceName() {
        func line(_ raw: String, tag: String = "Raj’s iPhone") -> String {
            PhoneSyncDiagnosticLog.prefixed(raw, timestamp: "2026-12-19T21:20:38Z", tag: tag)
        }
        XCTAssertEqual(line("bridge: warm session ended"), "[2026-12-19T21:20:38Z][Raj’s iPhone] bridge: warm session ended")

        // Already timestamped by the iPhone: its own time is kept, and is not there twice.
        XCTAssertEqual(line("[2026-12-19T21:19:02Z] mic opened"), "[2026-12-19T21:19:02Z][Raj’s iPhone] mic opened")
        XCTAssertEqual(line("2026-12-19T21:19:02.418Z mic opened"), "[2026-12-19T21:19:02.418Z][Raj’s iPhone] mic opened")
        XCTAssertEqual(line("2026-12-19 13:19:02.418 mic opened"), "[2026-12-19 13:19:02.418][Raj’s iPhone] mic opened")
        XCTAssertEqual(line("[2026-12-19T13:19:02-08:00]\tmic opened"), "[2026-12-19T13:19:02-08:00][Raj’s iPhone] mic opened")
        XCTAssertEqual(line("2026-12-19T21:19:02+0000 x"), "[2026-12-19T21:19:02+0000][Raj’s iPhone] x")
        XCTAssertEqual(
            line("[2026-12-19T21:19:02Z][Raj’s iPhone] already whole"), "[2026-12-19T21:19:02Z][Raj’s iPhone] already whole",
            "a line in the file's own format is written unchanged")
        XCTAssertEqual(line("[2026-12-19T21:19:02Z][keyboard] tap"), "[2026-12-19T21:19:02Z][Raj’s iPhone] [keyboard] tap")
        XCTAssertEqual(line("[2026-12-19T21:19:02Z]"), "[2026-12-19T21:19:02Z][Raj’s iPhone]")

        // Not a timestamp at the start: stamped like any other line.
        for raw in ["[keyboard] tap", "took 2026-12-19T21:19:02Z to land", "2026-12-19 was a Saturday",
                    "2026-12-19T21:19:02Zebra", "20261219T211902Z x", "[2026-12-19T21:19:02Z mic opened"] {
            XCTAssertEqual(line(raw), "[2026-12-19T21:20:38Z][Raj’s iPhone] \(raw)", raw)
        }

        // The name is one bracketed word group, whatever the iPhone calls itself.
        XCTAssertEqual(PhoneSyncDiagnosticLog.deviceTag("Raj’s iPhone"), "Raj’s iPhone")
        XCTAssertEqual(PhoneSyncDiagnosticLog.deviceTag("  "), "iPhone")
        XCTAssertEqual(PhoneSyncDiagnosticLog.deviceTag("evil]\n[2026-01-01T00:00:00Z][Mac"), "evil)(2026-01-01T00:00:00Z)(Mac")
        XCTAssertEqual(PhoneSyncDiagnosticLog.deviceTag(String(repeating: "n", count: 300)).count, 64)
    }

    func testSyncWritesDiagnosticLogsToAPrivateFileAndNothingElse() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        XCTAssertEqual(rig.logURL.lastPathComponent, "iphone.log")
        XCTAssertEqual(Paths.phoneLog.lastPathComponent, "iphone.log")
        XCTAssertEqual(
            Paths.phoneLog.deletingLastPathComponent(), Paths.log.deletingLastPathComponent(),
            "the real file sits next to yap.log")

        // A sync with no logs makes no file at all.
        _ = try await sync(rig, token: token, [:])
        _ = try await sync(rig, token: token, ["diagnosticLogs": [String]()])
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.logURL.path))

        let secret = "the quarterly numbers are down eleven percent"
        let response = try await sync(rig, token: token, [
            "dictations": [[
                "id": "D-1", "text": secret, "rawText": secret, "createdAt": t0.timeIntervalSince1970 - 60,
                "source": "keyboard", "wordCount": 7,
            ]],
            "ambientTurns": [["id": "T-1", "speaker": "Raj", "text": "ambient \(secret)", "timestamp": 1.0, "source": "ambient"]],
            "diagnosticLogs": [
                "bridge: warm session ended",
                "[2026-12-19T21:19:02Z] mic opened",
                "line one\r\nline two",
                "esc\u{1B}[2Jape\u{07}",
                "",
                "   ",
                String(repeating: "y", count: 3000),
            ],
        ])
        XCTAssertEqual(response.serverTime, t0.timeIntervalSince1970)
        XCTAssertFalse(
            String(decoding: try JSONEncoder().encode(response), as: UTF8.self).contains("bridge: warm"),
            "the lines are kept, not sent back")

        let stamp = PhoneSyncDictations.timestamp(t0)
        XCTAssertEqual(try logLines(rig.logURL), [
            "[\(stamp)][Raj’s iPhone] bridge: warm session ended",
            "[2026-12-19T21:19:02Z][Raj’s iPhone] mic opened",
            "[\(stamp)][Raj’s iPhone] line one line two",
            "[\(stamp)][Raj’s iPhone] esc[2Jape",
            "[\(stamp)][Raj’s iPhone] " + String(repeating: "y", count: 1024),
        ])
        XCTAssertEqual(try permissions(rig.logURL), 0o600)
        let bytes = try Data(contentsOf: rig.logURL)
        XCTAssertEqual(bytes.last, 0x0A, "every line ends in a newline")
        XCTAssertFalse(bytes.contains { ($0 < 0x20 && $0 != 0x0A && $0 != 0x09) || $0 == 0x7F })

        // Nothing that was said is in the log, and nothing logged is in history.
        let written = String(decoding: bytes, as: UTF8.self)
        XCTAssertFalse(written.contains("quarterly"))
        XCTAssertEqual(History.entries(from: rig.historyURL).map(\.text), [secret])
        XCTAssertFalse(
            String(decoding: try Data(contentsOf: rig.historyURL), as: UTF8.self).contains("bridge: warm"))

        // A second sync appends, under the name this sync gave; a broken entry is dropped alone.
        rig.clock.now = t0.addingTimeInterval(90)
        _ = try await sync(rig, token: token, [
            "deviceName": "Raj’s [new] iPhone", "diagnosticLogs": ["sync ok", 7, ["nested"], "second"],
        ])
        let later = PhoneSyncDictations.timestamp(t0.addingTimeInterval(90))
        XCTAssertEqual(try logLines(rig.logURL).suffix(2), [
            "[\(later)][Raj’s (new) iPhone] sync ok", "[\(later)][Raj’s (new) iPhone] second",
        ])
        XCTAssertEqual(try logLines(rig.logURL).count, 7)
        XCTAssertEqual(try permissions(rig.logURL), 0o600)

        // `diagnosticLogs` that is not a list is ignored, and the sync still succeeds.
        _ = try await sync(rig, token: token, ["diagnosticLogs": "one big string"])
        XCTAssertEqual(try logLines(rig.logURL).count, 7)

        // The same gates as every sync: no token, a revoked token and a web page write nothing.
        let body: [String: Any] = ["deviceId": "IPHONE-1", "since": 0, "diagnosticLogs": ["should never land"]]
        let missing = await rig.engine.respond(to: try request("POST", "/v1/sync", json: body), connection: connection)
        XCTAssertEqual(missing.status, 401)
        var fromBrowser = try request("POST", "/v1/sync", token: token, json: body)
        fromBrowser.headers["origin"] = "https://evil.example"
        let browser = await rig.engine.respond(to: fromBrowser, connection: connection)
        XCTAssertEqual(browser.status, 403)
        rig.engine.devices.unpair(deviceId: "IPHONE-1")
        let revoked = await rig.engine.respond(
            to: try request("POST", "/v1/sync", token: token, json: body), connection: connection)
        XCTAssertEqual(revoked.status, 401)
        XCTAssertFalse(try logLines(rig.logURL).contains { $0.contains("should never land") })
        XCTAssertEqual(try logLines(rig.logURL).count, 7)
    }

    func testLogsEndpointNeedsAPairedIPhoneAndWritesSanitizedLines() async throws {
        let rig = makeRig()
        let token = try await pair(rig)

        // Unauthorized: 401, and no file.
        let missing = try await logs(rig, token: nil, ["nope"])
        XCTAssertEqual(missing.status, 401)
        XCTAssertEqual(missing.headers["WWW-Authenticate"], "Bearer")
        XCTAssertEqual(try object(missing) as? [String: String], ["error": "Unauthorized"])
        for bad in [PhoneSyncCrypto.makeToken(), String(token.dropLast()), token.uppercased(), token + "00", ""] {
            let response = try await logs(rig, token: bad, ["nope"])
            XCTAssertEqual(response.status, 401, bad)
        }
        var basic = try request("POST", "/v1/logs", json: ["lines": ["nope"]])
        basic.headers["authorization"] = "Basic \(token)"
        let wrongScheme = await rig.engine.respond(to: basic, connection: connection)
        XCTAssertEqual(wrongScheme.status, 401)

        // A web page (`Origin`) is refused even with a good token; other methods are not routes.
        var fromBrowser = try request("POST", "/v1/logs", token: token, json: ["lines": ["nope"]])
        fromBrowser.headers["origin"] = "http://192.168.1.20:48391"
        let browser = await rig.engine.respond(to: fromBrowser, connection: connection)
        XCTAssertEqual(browser.status, 403)
        let get = await rig.engine.respond(to: try request("GET", "/v1/logs", token: token), connection: connection)
        XCTAssertEqual(get.status, 405)
        XCTAssertEqual(get.headers["Allow"], "POST")

        // Malformed bodies: 400.
        for body in ["{nope", "{}", #"{"lines":"one string"}"#, #"{"lines":{"0":"x"}}"#, #"["a","b"]"#, ""] {
            var malformed = try request("POST", "/v1/logs", token: token)
            malformed.body = Data(body.utf8)
            let response = await rig.engine.respond(to: malformed, connection: connection)
            XCTAssertEqual(response.status, 400, body)
            XCTAssertEqual(try object(response) as? [String: String], ["error": "Invalid JSON body"])
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.logURL.path), "nothing above reached the file")

        // An empty batch is fine and writes nothing.
        let empty = try await logs(rig, token: token, [String]())
        XCTAssertEqual(empty.status, 200)
        XCTAssertEqual(String(decoding: empty.body, as: UTF8.self), #"{"written":0}"#)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.logURL.path))

        let good = try await logs(rig, token: token, [
            "keyboard: voice bridge ready",
            "2026-12-19T21:19:02.418Z live activity started",
            "multi\nline\r\nentry",
            "\u{1B}]0;title\u{07}hidden",
            "\t",
            42,
            "tab\tseparated",
        ])
        XCTAssertEqual(good.status, 200)
        XCTAssertEqual(String(decoding: good.body, as: UTF8.self), #"{"written":5}"#)
        let stamp = PhoneSyncDictations.timestamp(t0)
        XCTAssertEqual(try logLines(rig.logURL), [
            "[\(stamp)][Raj’s iPhone] keyboard: voice bridge ready",
            "[2026-12-19T21:19:02.418Z][Raj’s iPhone] live activity started",
            "[\(stamp)][Raj’s iPhone] multi line entry",
            "[\(stamp)][Raj’s iPhone] ]0;titlehidden",
            "[\(stamp)][Raj’s iPhone] tab\tseparated",
        ])
        XCTAssertEqual(try permissions(rig.logURL), 0o600)

        // No name in the request: the name it paired with. A hostile name cannot forge a line.
        let unnamed = await rig.engine.respond(
            to: try request("POST", "/v1/logs", token: token, json: ["lines": ["no name given"]]), connection: connection)
        XCTAssertEqual(String(decoding: unnamed.body, as: UTF8.self), #"{"written":1}"#)
        _ = try await logs(rig, token: token, ["spoofed"], deviceName: "x]\n[2026-01-01T00:00:00Z][Mac] forged")
        XCTAssertEqual(try logLines(rig.logURL).suffix(2), [
            "[\(stamp)][Raj’s iPhone] no name given",
            "[\(stamp)][x)(2026-01-01T00:00:00Z)(Mac) forged] spoofed",
        ])
        XCTAssertEqual(try logLines(rig.logURL).count, 7)

        // Logs do not count as a sync, and are not history.
        XCTAssertNil(rig.engine.devices.devices.first?.lastSyncedAt)
        XCTAssertTrue(History.entries(from: rig.historyURL).isEmpty)

        // Unpaired: turned away at once.
        rig.engine.devices.unpair(deviceId: "IPHONE-1")
        let revoked = try await logs(rig, token: token, ["after unpair"])
        XCTAssertEqual(revoked.status, 401)
        XCTAssertEqual(try logLines(rig.logURL).count, 7)
    }

    func testALogBatchStopsAtFiveHundredLinesAndOneHundredTwentyEightKilobytes() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        XCTAssertEqual(PhoneSyncProtocol.maxLogLines, 500)
        XCTAssertEqual(PhoneSyncProtocol.maxLogBatchBytes, 128 * 1024)
        XCTAssertEqual(PhoneSyncProtocol.maxLogLineLength, 1024)

        // 700 short lines: the first 500 are kept.
        let many = try await logs(rig, token: token, (0..<700).map { "line \($0)" })
        XCTAssertEqual(String(decoding: many.body, as: UTF8.self), #"{"written":500}"#)
        let kept = try logLines(rig.logURL)
        XCTAssertEqual(kept.count, 500)
        XCTAssertTrue(kept.first?.hasSuffix("] line 0") == true)
        XCTAssertTrue(kept.last?.hasSuffix("] line 499") == true)

        // 400 full-length lines are over 128 KB: whole lines up to the limit, never a cut one.
        try FileManager.default.removeItem(at: rig.logURL)
        let long = String(repeating: "w", count: 2000)
        let heavy = try await logs(rig, token: token, Array(repeating: long, count: 400))
        let written = try XCTUnwrap(try object(heavy)["written"] as? Int)
        let size = try Data(contentsOf: rig.logURL).count
        XCTAssertLessThanOrEqual(size, 128 * 1024)
        let each = "[\(PhoneSyncDictations.timestamp(t0))][Raj’s iPhone] ".utf8.count + 1024 + 1
        XCTAssertEqual(written, (128 * 1024) / each)
        XCTAssertEqual(size, written * each)
        XCTAssertLessThan(written, 400)
        XCTAssertTrue(try logLines(rig.logURL).allSatisfy { $0.hasSuffix(String(repeating: "w", count: 1024)) && $0.utf8.count == each - 1 })

        // The same limits hold for `diagnosticLogs` in a sync.
        try FileManager.default.removeItem(at: rig.logURL)
        _ = try await sync(rig, token: token, ["diagnosticLogs": (0..<700).map { "s \($0)" }])
        XCTAssertEqual(try logLines(rig.logURL).count, 500)
        let rendered = PhoneSyncDiagnosticLog.render(Array(repeating: long, count: 400), deviceName: "Raj’s iPhone", now: t0)
        XCTAssertEqual(rendered.count, written)
        XCTAssertEqual(rendered.data.count, size)
    }

    func testTheLogRotatesToOneOlderFileAtItsSizeLimit() async throws {
        XCTAssertEqual(PhoneSyncProtocol.maxLogFileBytes, 5 * 1024 * 1024)
        let rig = makeRig(maxLogBytes: 400)
        let token = try await pair(rig)
        let rotated = rig.logURL.deletingLastPathComponent().appendingPathComponent("iphone.log.1")
        XCTAssertEqual(PhoneSyncDiagnosticLog(url: rig.logURL).rotatedURL, rotated)
        let prefix = "[\(PhoneSyncDictations.timestamp(t0))][Raj’s iPhone] "
        func batch(_ name: String) -> [String] { (0..<3).map { "\(name) \($0) " + String(repeating: "-", count: 60) } }
        let batchBytes = batch("a").reduce(0) { $0 + prefix.utf8.count + $1.utf8.count + 1 }
        XCTAssertTrue((201...399).contains(batchBytes), "one batch fits, two do not: \(batchBytes)")

        // Under the limit: one file, no rotation.
        _ = try await logs(rig, token: token, batch("a"))
        XCTAssertEqual(try Data(contentsOf: rig.logURL).count, batchBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rotated.path))

        // The write that would cross the limit rotates first: the old lines move whole.
        _ = try await logs(rig, token: token, batch("b"))
        XCTAssertEqual(try logLines(rotated).map { String($0.dropFirst(prefix.count).prefix(3)) }, ["a 0", "a 1", "a 2"])
        XCTAssertEqual(try logLines(rig.logURL).map { String($0.dropFirst(prefix.count).prefix(3)) }, ["b 0", "b 1", "b 2"])
        XCTAssertEqual(try permissions(rig.logURL), 0o600)
        XCTAssertEqual(try permissions(rotated), 0o600)
        XCTAssertLessThanOrEqual(try Data(contentsOf: rig.logURL).count, 400)

        // Rotating again replaces `iphone.log.1`: there are only ever two files.
        _ = try await sync(rig, token: token, ["diagnosticLogs": batch("c")])
        XCTAssertEqual(try logLines(rotated).map { String($0.dropFirst(prefix.count).prefix(3)) }, ["b 0", "b 1", "b 2"])
        XCTAssertEqual(try logLines(rig.logURL).map { String($0.dropFirst(prefix.count).prefix(3)) }, ["c 0", "c 1", "c 2"])
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: rig.logURL.deletingLastPathComponent().path).sorted(),
            ["iphone.log", "iphone.log.1"])

        // Exactly at the limit is still inside it.
        let exact = PhoneSyncDiagnosticLog(url: tmp.appendingPathComponent("exact/iphone.log"), maxBytes: 80)
        let forty = String(repeating: "e", count: 40 - "[\(PhoneSyncDictations.timestamp(t0))][i] ".utf8.count - 1)
        XCTAssertEqual(exact.append([forty], deviceName: "i", now: t0), 1)
        XCTAssertEqual(exact.append([forty], deviceName: "i", now: t0), 1)
        XCTAssertEqual(try Data(contentsOf: exact.url).count, 80)
        XCTAssertFalse(FileManager.default.fileExists(atPath: exact.rotatedURL.path))
        XCTAssertEqual(exact.append(["one more"], deviceName: "i", now: t0), 1)
        XCTAssertEqual(try Data(contentsOf: exact.rotatedURL).count, 80)
        XCTAssertEqual(try logLines(exact.url).count, 1)

        // A file that was left readable by others is made private again; a symlink is not followed.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: exact.url.path)
        XCTAssertEqual(exact.append(["tighten"], deviceName: "i", now: t0), 1)
        XCTAssertEqual(try permissions(exact.url), 0o600)
        let target = tmp.appendingPathComponent("elsewhere.txt")
        try Data("untouched\n".utf8).write(to: target)
        let linked = PhoneSyncDiagnosticLog(url: tmp.appendingPathComponent("linked/iphone.log"))
        try FileManager.default.createDirectory(at: linked.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linked.url, withDestinationURL: target)
        XCTAssertEqual(linked.append(["through a link"], deviceName: "i", now: t0), 0)
        XCTAssertEqual(String(decoding: try Data(contentsOf: target), as: UTF8.self), "untouched\n")
    }

    func testLoopbackLogsRoundTrip() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let (server, port) = try await startServer(rig.engine)
        defer { server.stop() }
        let body: [String: Any] = ["deviceId": "IPHONE-1", "deviceName": "Raj’s iPhone", "lines": ["over the wire\r\nfor real"]]

        let unauthenticated = try await http("POST", "/v1/logs", port: port, json: body)
        XCTAssertEqual(unauthenticated.status, 401)
        XCTAssertEqual(unauthenticated.headers["www-authenticate"], "Bearer")
        let forged = try await http("POST", "/v1/logs", port: port, token: PhoneSyncCrypto.makeToken(), json: body)
        XCTAssertEqual(forged.status, 401)
        let payload = String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self)
        let withOrigin = await raw(Data((
            "POST /v1/logs HTTP/1.1\r\nHost: x\r\nOrigin: https://evil.example\r\nAuthorization: Bearer \(token)\r\n"
                + "Content-Length: \(payload.utf8.count)\r\n\r\n" + payload).utf8), port: port)
        XCTAssertTrue(withOrigin.hasPrefix("HTTP/1.1 403 "), withOrigin)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.logURL.path))

        let kept = try await http("POST", "/v1/logs", port: port, token: token, json: body)
        XCTAssertEqual(kept.status, 200)
        XCTAssertEqual(kept.json["written"] as? Int, 1)
        XCTAssertEqual(Set(kept.json.keys), ["written"])
        XCTAssertEqual(kept.headers["content-type"], "application/json; charset=utf-8")
        XCTAssertEqual(try logLines(rig.logURL), ["[\(PhoneSyncDictations.timestamp(t0))][Raj’s iPhone] over the wire for real"])

        var synced = body
        synced["lines"] = nil
        synced["since"] = 0
        synced["diagnosticLogs"] = ["from a sync"]
        let sync = try await http("POST", "/v1/sync", port: port, token: token, json: synced)
        XCTAssertEqual(sync.status, 200)
        XCTAssertNil(sync.json["written"])
        XCTAssertEqual(try logLines(rig.logURL).last, "[\(PhoneSyncDictations.timestamp(t0))][Raj’s iPhone] from a sync")
        XCTAssertEqual(try permissions(rig.logURL), 0o600)
    }
}
