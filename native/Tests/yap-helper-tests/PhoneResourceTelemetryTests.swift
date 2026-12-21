import Foundation
import XCTest
@testable import yap_helper

/// iPhone resource telemetry on the Mac: `POST /v1/telemetry` and what it keeps.
///
///   Route      only a paired iPhone gets in, and only with a `POST`; a web page is refused
///   Batch      a sample that cannot be one is dropped on its own and the rest are kept
///   Device     an identifier that could leave `telemetry/iphone` names nothing and writes
///              nothing; the folder is the paired iPhone's, never one the body picked
///   Twice      a batch sent again leaves one copy of every sample
///   Week       files older than seven days go, the iPhone's folder with them once it is quiet
///   Settings   the day's samples load back as the timeline, its numbers and its pills
///   Tests      a store without a folder of its own refuses this Mac's real telemetry
final class PhoneResourceTelemetryTests: XCTestCase {
    private var tmp: URL!
    private var utc: Calendar!
    /// 2026-12-21 12:00:00 UTC.
    private let noon = Date(timeIntervalSince1970: 1_797_854_400)
    private let connection = PhoneSyncConnectionInfo(localHost: "192.168.1.20", port: 48391)
    private let phoneID = "0F2A6C1E-7B3D-4C5E-9A6F-1D2E3B4C5A6F"

    override func setUpWithError() throws {
        try super.setUpWithError()
        tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("yap-phone-telemetry-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        utc = calendar
    }

    override func tearDownWithError() throws {
        if let tmp { try? FileManager.default.removeItem(at: tmp) }
        try super.tearDownWithError()
    }

    // MARK: - Rig

    private final class Clock: @unchecked Sendable {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    private final class Arrivals: @unchecked Sendable {
        var devices: [PhoneResourceDeviceInfo] = []
    }

    private struct Rig {
        let engine: PhoneSyncEngine
        let store: PhoneResourceTelemetryStore
        let clock: Clock
        let arrivals: Arrivals
        let root: URL
    }

    private func makeRig(_ name: String = "rig", calendar: Calendar? = nil) -> Rig {
        let dir = tmp.appendingPathComponent(name, isDirectory: true)
        let root = dir.appendingPathComponent("telemetry/iphone", isDirectory: true)
        let clock = Clock(noon)
        let arrivals = Arrivals()
        let store = PhoneResourceTelemetryStore(root: root, calendar: calendar ?? utc)
        var host = PhoneSyncEngine.Host(
            readConfig: { Config() },
            applyConfig: { _ in },
            historyURL: dir.appendingPathComponent("history.jsonl"),
            macName: { "Raj’s MacBook Pro" },
            macId: { "5F1C0A7E-3B2D-5C4E-9A6F-0D1E2B3C4A5F" },
            fallbackHost: { "192.168.1.20" },
            now: { clock.now })
        host.phoneTelemetryReceived = { arrivals.devices.append($0) }
        let engine = PhoneSyncEngine(
            host: host,
            devices: PhoneSyncDeviceStore(url: dir.appendingPathComponent("phone-sync-devices.json")),
            stateURL: dir.appendingPathComponent("phone-sync-state.json"),
            diagnosticLog: PhoneSyncDiagnosticLog(url: dir.appendingPathComponent("Logs/iphone.log")),
            telemetry: store)
        return Rig(engine: engine, store: store, clock: clock, arrivals: arrivals, root: root)
    }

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

    private func pair(_ rig: Rig, deviceId: String? = nil, name: String = "Raj’s iPhone") async throws -> String {
        let code = rig.engine.pairing.begin()
        let response = await rig.engine.respond(
            to: try request(
                "POST", "/v1/pair", json: ["pin": code.pin, "deviceName": name, "deviceId": deviceId ?? phoneID]),
            connection: connection)
        XCTAssertEqual(response.status, 200)
        return try XCTUnwrap(try object(response)["token"] as? String)
    }

    /// One sample as the iPhone writes it, `offset` seconds before noon.
    private func sample(
        _ offset: TimeInterval, m: Double = 180.4, c: Double = 3.2, a: String = "idle",
        th: Int? = 0, bl: Int? = 80, bs: String? = "unplugged"
    ) -> [String: Any] {
        var json: [String: Any] = ["t": noon.timeIntervalSince1970 - offset, "m": m, "c": c, "a": a, "lp": false, "bg": false]
        if let th { json["th"] = th }
        if let bl { json["bl"] = bl }
        if let bs { json["bs"] = bs }
        return json
    }

    /// - Parameter name: `nil` is what an iPhone sends: no name at all. A name is what one
    ///   that sent it anyway would look like.
    private func upload(
        _ rig: Rig, token: String?, samples: [Any], deviceId: String? = nil, name: String? = nil
    ) async throws -> PhoneSyncHTTPResponse {
        var body: [String: Any] = [
            "deviceId": deviceId ?? phoneID, "appVersion": "0.1.87 (10)",
            "osVersion": "iOS 27.3", "samples": samples,
        ]
        if let name { body["deviceName"] = name }
        return await rig.engine.respond(
            to: try request("POST", PhoneSyncTelemetry.path, token: token, json: body), connection: connection)
    }

    private func lines(_ url: URL) throws -> [String] {
        String(decoding: try Data(contentsOf: url), as: UTF8.self).split(separator: "\n").map(String.init)
    }

    private func dayFile(_ rig: Rig, device: String? = nil, day: Date? = nil) throws -> URL {
        try XCTUnwrap(rig.store.fileURL(deviceId: device ?? phoneID, day: day ?? noon))
    }

    /// Every file under `root`, by its path from there.
    private func files(under root: URL) -> [String] {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return []
        }
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        var found: [String] = []
        for case let url as URL in walker {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            found.append(String(url.standardizedFileURL.resolvingSymlinksInPath().path.dropFirst(base.count + 1)))
        }
        return found.sorted()
    }

    // MARK: - Route

    func testOnlyAPairedIPhoneMayPostTelemetry() async throws {
        let rig = makeRig()
        let token = try await pair(rig)

        let missing = try await upload(rig, token: nil, samples: [sample(0)])
        XCTAssertEqual(missing.status, 401)
        XCTAssertEqual(missing.headers["WWW-Authenticate"], "Bearer")
        let forged = try await upload(rig, token: PhoneSyncCrypto.makeToken(), samples: [sample(0)])
        XCTAssertEqual(forged.status, 401)
        let malformed = try await upload(rig, token: "not-a-token", samples: [sample(0)])
        XCTAssertEqual(malformed.status, 401)
        var basic = try request("POST", PhoneSyncTelemetry.path, json: ["samples": [sample(0)]])
        basic.headers["authorization"] = "Basic \(token)"
        let viaBasic = await rig.engine.respond(to: basic, connection: connection)
        XCTAssertEqual(viaBasic.status, 401)

        // A web page is refused even with a token it somehow got hold of.
        var fromBrowser = try request("POST", PhoneSyncTelemetry.path, token: token, json: ["samples": [sample(0)]])
        fromBrowser.headers["origin"] = "https://evil.example"
        let browser = await rig.engine.respond(to: fromBrowser, connection: connection)
        XCTAssertEqual(browser.status, 403)

        let get = await rig.engine.respond(
            to: try request("GET", PhoneSyncTelemetry.path, token: token), connection: connection)
        XCTAssertEqual(get.status, 405)
        XCTAssertEqual(get.headers["Allow"], "POST")

        // None of that wrote anything, anywhere.
        XCTAssertEqual(files(under: tmp).filter { $0.contains("telemetry") }, [])
        XCTAssertTrue(rig.arrivals.devices.isEmpty)

        // The socket turns the same callers away before it reads a byte of their body.
        XCTAssertTrue(PhoneSyncEngine.needsPairedDevice(PhoneSyncTelemetry.path))
        let head = PhoneSyncHTTPRequest(method: "POST", path: PhoneSyncTelemetry.path, headers: [:])
        XCTAssertEqual(rig.engine.refusalBeforeBody(for: head)?.status, 401)
        var paired = head
        paired.headers["authorization"] = "Bearer \(token)"
        XCTAssertNil(rig.engine.refusalBeforeBody(for: paired))

        // Unpaired again, the token is worth nothing.
        let ok = try await upload(rig, token: token, samples: [sample(0)])
        XCTAssertEqual(ok.status, 200)
        _ = rig.engine.devices.unpair(deviceId: phoneID)
        let revoked = try await upload(rig, token: token, samples: [sample(30)])
        XCTAssertEqual(revoked.status, 401)
        XCTAssertEqual(try lines(dayFile(rig)).count, 1)
    }

    func testAnOversizedBodyIsRefusedWith413() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        XCTAssertEqual(PhoneSyncTelemetry.maxBodyBytes, 512 * 1024)

        // Whoever asks, the socket allows this route half a megabyte and no more.
        var head = PhoneSyncHTTPRequest(method: "POST", path: PhoneSyncTelemetry.path, headers: [:])
        XCTAssertEqual(rig.engine.bodyLimit(for: head), 512 * 1024)
        head.headers["authorization"] = "Bearer \(token)"
        XCTAssertEqual(rig.engine.bodyLimit(for: head), 512 * 1024)

        // Its headers alone get a paired iPhone the 413, before any of the body is kept.
        var accumulator = PhoneSyncHTTPAccumulator(
            bodyLimit: { rig.engine.bodyLimit(for: $0) }, refusal: { rig.engine.refusalBeforeBody(for: $0) })
        let announced = "POST /v1/telemetry HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(token)\r\n"
            + "Content-Length: \(512 * 1024 + 1)\r\n\r\n"
        XCTAssertEqual(
            accumulator.append(Data(announced.utf8)),
            .failure(status: 413, message: "Request body is larger than 512 KB"))
        // And exactly the limit is still read.
        var atLimit = PhoneSyncHTTPAccumulator(
            bodyLimit: { rig.engine.bodyLimit(for: $0) }, refusal: { rig.engine.refusalBeforeBody(for: $0) })
        let allowed = "POST /v1/telemetry HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer \(token)\r\n"
            + "Content-Length: \(512 * 1024)\r\n\r\n"
        XCTAssertEqual(atLimit.append(Data(allowed.utf8)), .incomplete)
        // Someone unpaired is told 401 and nothing about sizes.
        var stranger = PhoneSyncHTTPAccumulator(
            bodyLimit: { rig.engine.bodyLimit(for: $0) }, refusal: { rig.engine.refusalBeforeBody(for: $0) })
        let unpaired = "POST /v1/telemetry HTTP/1.1\r\nHost: x\r\nContent-Length: \(8 * 1024 * 1024)\r\n\r\n"
        guard case .refusal(let refusal) = stranger.append(Data(unpaired.utf8)) else {
            return XCTFail("an unpaired caller was not refused from its headers")
        }
        XCTAssertEqual(refusal.status, 401)

        // The engine holds the same line for a request handed to it whole.
        var huge = try request("POST", PhoneSyncTelemetry.path, token: token)
        huge.body = Data(#"{"deviceId":"\#(phoneID)","samples":["#.utf8)
            + Data(repeating: 0x20, count: 512 * 1024) + Data("]}".utf8)
        let response = await rig.engine.respond(to: huge, connection: connection)
        XCTAssertEqual(response.status, 413)
        XCTAssertEqual(try object(response)["error"] as? String, "Request body is larger than 512 KB")
        XCTAssertEqual(files(under: rig.root), [])

        // Limits of a megabyte and up still read as they always did.
        XCTAssertEqual(PhoneSyncHTTPAccumulator.tooLargeMessage(limit: 2 * 1024 * 1024), "Request body is larger than 2 MB")
    }

    /// Over a real socket, with the bytes an iPhone's `JSONEncoder` writes.
    func testLoopbackTelemetryRoundTrip() async throws {
        let rig = makeRig("loopback")
        let token = try await pair(rig)
        let server = YapPhoneSyncServer(
            engine: rig.engine, preferredPort: 0, advertise: false, requestTimeout: 15,
            addresses: { PhoneSyncNetwork.Addresses(lan: ["192.168.1.20"], tailscale: nil) })
        server.start()
        defer { server.stop() }
        var found: UInt16?
        for _ in 0..<400 where found == nil {
            if server.status.isRunning, let port = server.status.port { found = port } else {
                try await Task.sleep(nanoseconds: 15_000_000)
            }
        }
        let port = try XCTUnwrap(found, "the server did not start")

        func post(_ body: Data, token: String?) async throws -> (status: Int, json: [String: Any]) {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(PhoneSyncTelemetry.path)")!)
            request.httpMethod = "POST"
            request.timeoutInterval = 10
            request.httpBody = body
            if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            let session = URLSession(configuration: .ephemeral)
            defer { session.finishTasksAndInvalidate() }
            let (data, response) = try await session.data(for: request)
            let status = try XCTUnwrap(response as? HTTPURLResponse).statusCode
            return (status, (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
        }

        // Exactly what Yap for iPhone sends: its key order, its numbers, its slashes.
        let now = noon.timeIntervalSince1970
        let body = Data(#"""
        {"deviceId":"\#(phoneID)","samples":[{"a":"idle","t":\#(now - 60),"c":1.8,"th":0,"lp":false,"bs":"unplugged","m":142.3,"bg":false,"bl":81},{"a":"meeting","t":\#(now - 30),"c":87,"th":1,"lp":false,"bs":"unplugged","m":402.5,"bg":true,"bl":81}],"osVersion":"iOS 27.3","deviceName":"Raj’s iPhone","appVersion":"0.1.87 (10)"}
        """#.utf8)

        let unauthenticated = try await post(body, token: nil)
        XCTAssertEqual(unauthenticated.status, 401)
        let forged = try await post(body, token: PhoneSyncCrypto.makeToken())
        XCTAssertEqual(forged.status, 401)
        XCTAssertEqual(files(under: rig.root), [])

        let kept = try await post(body, token: token)
        XCTAssertEqual(kept.status, 200)
        XCTAssertEqual(kept.json["ok"] as? Bool, true)
        XCTAssertEqual(kept.json["accepted"] as? Int, 2)
        let stored = rig.store.loadTodaySamples(deviceId: phoneID, now: noon)
        XCTAssertEqual(stored.map(\.activity), [.idle, .meeting])
        XCTAssertEqual(stored.map(\.memoryMB), [142.3, 402.5])
        XCTAssertEqual(stored.map(\.isBackgrounded), [false, true])
        XCTAssertEqual(stored.map(\.batteryLevel), [81, 81])

        // Sent again over the wire: still two.
        let again = try await post(body, token: token)
        XCTAssertEqual(again.json["accepted"] as? Int, 2)
        XCTAssertEqual(try lines(dayFile(rig)).count, 2)

        // More than half a megabyte is turned down from its headers, paired or not.
        let big = Data(#"{"deviceId":"\#(phoneID)","samples":["#.utf8)
            + Data(repeating: 0x20, count: PhoneSyncTelemetry.maxBodyBytes) + Data("]}".utf8)
        let tooLarge = try await post(big, token: token)
        XCTAssertEqual(tooLarge.status, 413)
        XCTAssertEqual(tooLarge.json["error"] as? String, "Request body is larger than 512 KB")
        XCTAssertEqual(try lines(dayFile(rig)).count, 2)
    }

    // MARK: - Batch

    func testAGoodBatchIsStoredAsTheExactJSONL() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let response = try await upload(rig, token: token, samples: [
            sample(20, m: 412.66, c: 87.04, a: "meeting", th: 1, bl: 79, bs: "unplugged"),
            sample(30, m: 180.4, c: 3.2, a: "idle"),
        ])
        XCTAssertEqual(response.status, 200)
        let answer = try object(response)
        XCTAssertEqual(answer["ok"] as? Bool, true)
        XCTAssertEqual(answer["accepted"] as? Int, 2)
        XCTAssertEqual(Set(answer.keys), ["ok", "accepted"])

        let folder = rig.root.appendingPathComponent(phoneID, isDirectory: true)
        XCTAssertEqual(files(under: rig.root), ["\(phoneID)/device.json", "\(phoneID)/resources-2026-12-21.jsonl"])

        // Oldest first, a line each, with the iPhone's own short keys and rounding.
        let written = try lines(try dayFile(rig)).map { line in
            try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        }
        XCTAssertEqual(written.count, 2)
        XCTAssertEqual(Set(written[1].keys), ["t", "m", "c", "a", "th", "bl", "bs", "lp", "bg"])
        XCTAssertEqual(written[0]["a"] as? String, "idle")
        XCTAssertEqual(written[1]["t"] as? Double, noon.timeIntervalSince1970 - 20)
        XCTAssertEqual(written[1]["m"] as? Double, 412.7)
        XCTAssertEqual(written[1]["c"] as? Double, 87.0)
        XCTAssertEqual(written[1]["a"] as? String, "meeting")
        XCTAssertEqual(written[1]["th"] as? Int, 1)
        XCTAssertEqual(written[1]["bl"] as? Int, 79)
        XCTAssertEqual(written[1]["bs"] as? String, "unplugged")
        XCTAssertEqual(written[1]["lp"] as? Bool, false)
        XCTAssertEqual(written[1]["bg"] as? Bool, false)

        // Private files in a private folder.
        let attributes = try FileManager.default.attributesOfItem(atPath: try dayFile(rig).path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let info = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("device.json").path)
        XCTAssertEqual((info[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        // `device.json` is what a probe reads: which iPhone, which Yap, which iOS, when.
        // Not what the iPhone is called, though it paired as "Raj’s iPhone".
        let device = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("device.json")))
                as? [String: Any])
        XCTAssertEqual(Set(device.keys), ["deviceId", "appVersion", "osVersion", "lastReceivedAt"])
        XCTAssertEqual(device["deviceId"] as? String, phoneID)
        XCTAssertEqual(device["appVersion"] as? String, "0.1.87 (10)")
        XCTAssertEqual(device["osVersion"] as? String, "iOS 27.3")
        XCTAssertEqual(device["lastReceivedAt"] as? String, "2026-12-21T12:00:00Z")

        // Settings → Resources is told, once, on the main thread's behalf.
        XCTAssertEqual(rig.arrivals.devices.map(\.deviceId), [phoneID])
        XCTAssertEqual(
            Mirror(reflecting: try XCTUnwrap(rig.arrivals.devices.first)).children.compactMap(\.label),
            ["deviceId", "appVersion", "osVersion", "lastReceivedAt"])
    }

    func testTheIPhonesNameIsNeverWrittenWithItsSamples() async throws {
        let rig = makeRig()
        // It pairs under its owner's name, as iPhones do.
        let token = try await pair(rig, name: "Raj’s iPhone")
        /// Everything under `telemetry/iphone`, file names and contents, as one text.
        func everythingOnDisk() throws -> String {
            var text = ""
            for path in files(under: rig.root) {
                text += path + "\n"
                text += String(decoding: try Data(contentsOf: rig.root.appendingPathComponent(path)), as: UTF8.self)
            }
            return text
        }
        func assertNoName(_ line: UInt = #line) throws {
            let text = try everythingOnDisk()
            XCTAssertFalse(text.isEmpty, line: line)
            for word in ["Raj", "iPhone of", "deviceName", "Odd", "Work iPhone"] {
                XCTAssertNil(text.range(of: word, options: .caseInsensitive), word, line: line)
            }
        }

        // What this build's iPhone sends: no name. Nothing of the pairing's name is filed.
        let plain = try await upload(rig, token: token, samples: [sample(0)])
        XCTAssertEqual(plain.status, 200)
        try assertNoName()
        XCTAssertEqual(
            Mirror(reflecting: try XCTUnwrap(rig.store.deviceInfo(deviceId: phoneID))).children.compactMap(\.label),
            ["deviceId", "appVersion", "osVersion", "lastReceivedAt"])

        // A body that carries a name all the same (an earlier build did) is taken for its
        // samples, and the name is left unread.
        let named = try await upload(rig, token: token, samples: [sample(30)], name: "Raj’s iPhone of Raj")
        XCTAssertEqual(named.status, 200)
        XCTAssertEqual(try object(named)["accepted"] as? Int, 1)
        try assertNoName()
        // Nor does a name get in by way of a field that is kept.
        let sneaky = await rig.engine.respond(
            to: try request("POST", PhoneSyncTelemetry.path, token: token, json: [
                "deviceId": phoneID, "deviceName": "Raj’s iPhone", "name": "Raj", "model": "Raj’s iPhone",
                "samples": [sample(60)],
            ]),
            connection: connection)
        XCTAssertEqual(sneaky.status, 200)
        try assertNoName()

        // A `device.json` an earlier build left behind, name and all: still read, and
        // written without the name the next time that iPhone sends anything.
        let file = rig.root.appendingPathComponent("\(phoneID)/device.json")
        try Data("""
        {"appVersion":"0.1.87 (10)","deviceId":"\(phoneID)","deviceName":"Raj’s iPhone","lastReceivedAt":"2026-12-21T11:00:00Z","osVersion":"iOS 27.3"}
        """.utf8).write(to: file)
        XCTAssertEqual(rig.store.devices().map(\.deviceId), [phoneID])
        XCTAssertEqual(rig.store.devices().first?.osVersion, "iOS 27.3")
        let rewritten = try await upload(rig, token: token, samples: [sample(90)])
        XCTAssertEqual(rewritten.status, 200)
        try assertNoName()

        // What is logged about it is a count.
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Sources/yap-helper/PhoneSync.swift"),
            encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "private func keepTelemetry("))
        let end = try XCTUnwrap(source.range(of: "\n    }\n", range: start.upperBound..<source.endIndex))
        let keep = String(source[start.lowerBound..<end.upperBound])
        XCTAssertFalse(keep.contains("deviceName"))
        XCTAssertTrue(keep.contains(#"Log.info("phone sync: kept \(kept.stored) iPhone resource samples")"#))
    }

    func testSettingsNamesAnIPhoneFromThePairedIPhonesAndNotFromItsFiles() async throws {
        let rig = makeRig("names", calendar: .current)
        let other = "9E8D7C6B-5A4F-4E3D-8C2B-1A0F9E8D7C6B"
        let token = try await pair(rig, name: "Raj’s iPhone")
        let second = try await pair(rig, deviceId: other.lowercased(), name: "  Work\u{1B} iPhone\n")
        rig.clock.now = Date()
        _ = try await upload(rig, token: token, samples: [sample(0)])
        _ = try await upload(rig, token: second, samples: [sample(0)], deviceId: other.lowercased())

        // The names come from the list iPhone Sync keeps, matched by the folder an iPhone's
        // samples are in, whatever case it paired its identifier in. One line, nothing a
        // terminal would act on.
        let paired = rig.engine.devices.devices
        XCTAssertEqual(Set(paired.map(\.deviceName)).count, 2)
        let names = PhoneResourceTelemetryMonitor.names(of: paired)
        XCTAssertEqual(names, [phoneID: "Raj’s iPhone", other: "Work iPhone"])

        let monitor = PhoneResourceTelemetryMonitor(store: rig.store)
        // Before the list is known, and for an iPhone not on it: just "iPhone".
        let unknown = await MainActor.run { monitor.displayName(forDevice: phoneID) }
        XCTAssertEqual(unknown, "iPhone")
        XCTAssertEqual(PhoneResourceTelemetryMonitor.unpairedName, "iPhone")
        let shown = await MainActor.run { () -> [String] in
            monitor.setPairedPhones(paired)
            return [monitor.displayName(forDevice: phoneID), monitor.displayName(forDevice: other)]
        }
        XCTAssertEqual(shown, ["Raj’s iPhone", "Work iPhone"])

        // Renamed and paired again: the new name, at once, with nothing rewritten on disk.
        let before = try Data(contentsOf: rig.root.appendingPathComponent("\(phoneID)/device.json"))
        _ = try await pair(rig, name: "Raj’s iPhone 17")
        let renamed = await MainActor.run { () -> String in
            monitor.setPairedPhones(rig.engine.devices.devices)
            return monitor.displayName(forDevice: phoneID)
        }
        XCTAssertEqual(renamed, "Raj’s iPhone 17")
        XCTAssertEqual(try Data(contentsOf: rig.root.appendingPathComponent("\(phoneID)/device.json")), before)

        // Unpaired on this Mac: its samples are still listed, under "iPhone".
        rig.engine.devices.unpair(deviceId: phoneID)
        let afterUnpair = await MainActor.run { () -> [String] in
            monitor.setPairedPhones(rig.engine.devices.devices)
            return [monitor.displayName(forDevice: phoneID), monitor.displayName(forDevice: other)]
        }
        XCTAssertEqual(afterUnpair, ["iPhone", "Work iPhone"])
        XCTAssertEqual(Set(rig.store.devices().map(\.deviceId)), [phoneID, other])

        // An identifier no folder can have names nothing, and an empty name is no name.
        XCTAssertEqual(
            PhoneResourceTelemetryMonitor.names(of: [
                PhoneSyncDevice(deviceId: "../x", deviceName: "Odd", tokenHash: "", pairedAt: 0),
                PhoneSyncDevice(deviceId: "ABC", deviceName: " \n ", tokenHash: "", pairedAt: 0),
            ]),
            [:])
    }

    func testMalformedSamplesAreDroppedWithoutFailingTheBatch() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let now = noon.timeIntervalSince1970
        var body = try request("POST", PhoneSyncTelemetry.path, token: token)
        // Written by hand: a number too large to be one cannot be made with JSONSerialization.
        body.body = Data(#"""
        {"deviceId":"\#(phoneID)","deviceName":"Raj’s iPhone","appVersion":"0.1.87","osVersion":"iOS 27.3","samples":[
          {"t":\#(now - 10),"m":200.5,"c":4.0,"a":"dictation","th":2,"bl":55,"bs":"charging"},
          {"t":\#(now - 20),"m":1e999,"c":4.0,"a":"idle"},
          {"t":\#(now - 30),"m":-5,"c":4.0,"a":"idle"},
          {"t":\#(now - 40),"m":200,"c":-0.1,"a":"idle"},
          {"t":\#(now - 50),"m":200,"c":1e999,"a":"idle"},
          {"t":1e999,"m":200,"c":4.0,"a":"idle"},
          {"t":12,"m":200,"c":4.0,"a":"idle"},
          {"t":\#(now + 86400),"m":200,"c":4.0,"a":"idle"},
          {"t":\#(now - 30 * 86400),"m":200,"c":4.0,"a":"idle"},
          {"t":\#(now - 60),"m":9000000,"c":4.0,"a":"idle"},
          {"t":\#(now - 70),"m":200,"c":999999,"a":"idle"},
          {"t":"yesterday","m":200,"c":4.0,"a":"idle"},
          {"m":200,"c":4.0,"a":"idle"},
          {"t":\#(now - 80),"c":4.0},
          "not a sample", 42, null, [1, 2],
          {"t":\#(now - 90),"m":150.25,"c":0,"a":"somethingNew","th":9,"bl":250,"bs":"wireless","lp":"yes","bg":1},
          {"t":\#(now - 100),"m":0,"c":0}
        ]}
        """#.utf8)
        let response = await rig.engine.respond(to: body, connection: connection)
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(try object(response)["accepted"] as? Int, 3)

        let kept = rig.store.loadTodaySamples(deviceId: phoneID, now: noon)
        XCTAssertEqual(kept.map { $0.timestamp.timeIntervalSince1970 }, [now - 100, now - 90, now - 10])
        // Nothing but a time and two numbers is needed.
        XCTAssertEqual(kept[0], PhoneResourceSample(
            timestamp: Date(timeIntervalSince1970: now - 100), memoryMB: 0, cpuPercent: 0, activity: .idle))
        // What is merely unknown is left out; the numbers are kept.
        XCTAssertEqual(kept[1].memoryMB, 150.3)
        XCTAssertEqual(kept[1].activity, .idle)
        XCTAssertNil(kept[1].thermalState)
        XCTAssertNil(kept[1].batteryLevel)
        XCTAssertNil(kept[1].batteryState)
        XCTAssertNil(kept[1].lowPowerMode)
        XCTAssertNil(kept[1].isBackgrounded)
        XCTAssertEqual(kept[2].activity, .dictation)
        XCTAssertEqual(kept[2].thermalState, .serious)
        XCTAssertEqual(kept[2].batteryLevel, 55)
        XCTAssertEqual(kept[2].batteryState, .charging)
        // No line that is not a finite, plain number.
        let text = String(decoding: try Data(contentsOf: try dayFile(rig)), as: UTF8.self).lowercased()
        for forbidden in ["nan", "inf", "e+", "-5", "null"] {
            XCTAssertFalse(text.contains(forbidden), forbidden)
        }

        // A batch with nothing usable in it is still an answer, and writes no samples.
        let nothing = try await upload(rig, token: token, samples: ["x", ["t": "y"]])
        XCTAssertEqual(nothing.status, 200)
        XCTAssertEqual(try object(nothing)["accepted"] as? Int, 0)
        let empty = try await upload(rig, token: token, samples: [])
        XCTAssertEqual(empty.status, 200)
        XCTAssertEqual(try object(empty)["accepted"] as? Int, 0)
        XCTAssertEqual(try lines(dayFile(rig)).count, 3)

        // A body that is not the shape at all is the caller's mistake.
        for bad in ["", "{", "[]", #"{"samples":"many"}"#, #"{"deviceId":"\#(phoneID)"}"#, #"{"samples":NaN}"#] {
            var malformed = try request("POST", PhoneSyncTelemetry.path, token: token)
            malformed.body = Data(bad.utf8)
            let answer = await rig.engine.respond(to: malformed, connection: connection)
            XCTAssertEqual(answer.status, 400, bad)
        }

        // More samples than one request may add are not looked at.
        let flood = (0..<(PhoneSyncTelemetry.maxSamples + 50)).map { sample(200 + Double($0) * 0.5) }
        let flooded = try await upload(rig, token: token, samples: flood)
        XCTAssertEqual(try object(flooded)["accepted"] as? Int, PhoneSyncTelemetry.maxSamples)
    }

    // MARK: - Device

    func testAnUnsafeDeviceIdIsRejectedAndWritesNothing() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let outside = tmp.appendingPathComponent("rig/telemetry/escaped", isDirectory: true)

        let unsafe = [
            "../escaped", "..", ".", "../../../../etc", "/etc/passwd", "a/b", "a\\b", "a.b", ".hidden", "~",
            "a b", "id\n", "id\u{0}", "-leading", "naïve", "😀", String(repeating: "A", count: 65), "%2e%2e%2fescaped",
            "telemetry/../../x",
        ]
        for id in unsafe {
            XCTAssertNil(PhoneResourceTelemetryStore.safeDeviceID(id), id)
            XCTAssertNil(rig.store.directory(forDevice: id), id)
            let response = try await upload(rig, token: token, samples: [sample(0)], deviceId: id)
            XCTAssertEqual(response.status, 400, id)
            XCTAssertEqual(try object(response)["error"] as? String, "Invalid device id", id)
        }
        XCTAssertEqual(files(under: tmp).filter { $0.contains("telemetry") }, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.path))
        XCTAssertTrue(rig.arrivals.devices.isEmpty)

        // Nor does the store keep anything handed to it under such a name.
        let direct = PhoneResourceDeviceInfo(
            deviceId: "../escaped", appVersion: "", osVersion: "", lastReceivedAt: noon)
        XCTAssertNil(rig.store.ingest(
            [PhoneResourceSample(timestamp: noon, memoryMB: 1, cpuPercent: 1, activity: .idle)], from: direct, now: noon))
        XCTAssertEqual(rig.store.loadTodaySamples(deviceId: "../escaped", now: noon), [])
        XCTAssertEqual(files(under: tmp).filter { $0.contains("telemetry") }, [])

        // Letters, digits and hyphens are all an identifier is ever made of.
        XCTAssertEqual(PhoneResourceTelemetryStore.safeDeviceID(phoneID), phoneID)
        XCTAssertEqual(PhoneResourceTelemetryStore.safeDeviceID(phoneID.lowercased()), phoneID)
        XCTAssertEqual(PhoneResourceTelemetryStore.safeDeviceID("IPHONE-1"), "IPHONE-1")
        XCTAssertEqual(
            PhoneResourceTelemetryStore.safeDeviceID(String(repeating: "A", count: 64))?.count, 64)
    }

    func testSamplesAreFiledUnderThePairedIPhoneWhateverTheBodySays() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let other = "9E8D7C6B-5A4F-4E3D-8C2B-1A0F9E8D7C6B"

        // The token is this iPhone's. Naming another one in the body files nothing there.
        let spoofed = try await upload(rig, token: token, samples: [sample(0)], deviceId: other)
        XCTAssertEqual(spoofed.status, 200)
        XCTAssertEqual(files(under: rig.root), ["\(phoneID)/device.json", "\(phoneID)/resources-2026-12-21.jsonl"])
        // No identifier in the body at all: still the paired iPhone's folder.
        let unnamed = await rig.engine.respond(
            to: try request("POST", PhoneSyncTelemetry.path, token: token, json: ["samples": [sample(30)]]),
            connection: connection)
        XCTAssertEqual(unnamed.status, 200)
        XCTAssertEqual(try lines(dayFile(rig)).count, 2)
        XCTAssertEqual(rig.store.deviceInfo(deviceId: phoneID)?.deviceId, phoneID)

        // What is kept of the body besides its samples is the two versions: one line each,
        // of a sensible length, with nothing a terminal would act on.
        let versioned = await rig.engine.respond(
            to: try request("POST", PhoneSyncTelemetry.path, token: token, json: [
                "appVersion": "0.1\u{1B}[31m.87\n(10) " + String(repeating: "x", count: 200),
                "osVersion": "iOS\u{07} 27.3", "samples": [sample(60)],
            ]),
            connection: connection)
        XCTAssertEqual(versioned.status, 200)
        let kept = try XCTUnwrap(rig.store.deviceInfo(deviceId: phoneID))
        XCTAssertTrue(kept.appVersion.hasPrefix("0.1[31m.87(10) x"), kept.appVersion)
        XCTAssertEqual(kept.appVersion.count, PhoneSyncTelemetry.versionLength)
        XCTAssertEqual(kept.osVersion, "iOS 27.3")
        XCTAssertFalse(kept.appVersion.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) })

        // An iPhone that paired under a name no folder can have is refused, not guessed at.
        let odd = try await pair(rig, deviceId: "iPhone of Raj/../x", name: "Odd")
        let refused = try await upload(rig, token: odd, samples: [sample(90)], deviceId: other)
        XCTAssertEqual(refused.status, 400)
        XCTAssertEqual(files(under: rig.root), ["\(phoneID)/device.json", "\(phoneID)/resources-2026-12-21.jsonl"])

        // Two iPhones, two folders.
        let second = try await pair(rig, deviceId: other, name: "Work iPhone")
        let secondUpload = try await upload(rig, token: second, samples: [sample(0, m: 99)], deviceId: other)
        XCTAssertEqual(secondUpload.status, 200)
        XCTAssertEqual(rig.store.devices().map(\.deviceId).sorted(), [phoneID, other].sorted())
        XCTAssertEqual(rig.store.loadTodaySamples(deviceId: other, now: noon).map(\.memoryMB), [99])
        XCTAssertEqual(rig.store.loadTodaySamples(deviceId: phoneID, now: noon).count, 3)
    }

    func testAFolderReplacedWithALinkIsNotWrittenThrough() throws {
        let root = tmp.appendingPathComponent("linked/telemetry/iphone", isDirectory: true)
        let elsewhere = tmp.appendingPathComponent("linked/elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent(phoneID), withDestinationURL: elsewhere)
        let store = PhoneResourceTelemetryStore(root: root, calendar: utc)
        let device = PhoneResourceDeviceInfo(
            deviceId: phoneID, appVersion: "", osVersion: "", lastReceivedAt: noon)
        let one = PhoneResourceSample(timestamp: noon, memoryMB: 1, cpuPercent: 1, activity: .idle)
        XCTAssertNil(store.ingest([one], from: device, now: noon))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path), [])
        XCTAssertEqual(store.devices(), [])

        // Nor is a day file that is itself a link.
        let honest = tmp.appendingPathComponent("linked2/telemetry/iphone", isDirectory: true)
        let folder = honest.appendingPathComponent(phoneID, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = tmp.appendingPathComponent("linked2/target.txt")
        try Data("untouched\n".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("resources-2026-12-21.jsonl"), withDestinationURL: target)
        let second = PhoneResourceTelemetryStore(root: honest, calendar: utc)
        XCTAssertNil(second.ingest([one], from: device, now: noon))
        XCTAssertEqual(String(decoding: try Data(contentsOf: target), as: UTF8.self), "untouched\n")
    }

    // MARK: - Twice

    func testAReUploadLeavesOneCopyOfEverySample() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let batch = (0..<40).map { sample(Double($0) * 10, m: 180 + Double($0)) }

        let first = try await upload(rig, token: token, samples: batch)
        XCTAssertEqual(try object(first)["accepted"] as? Int, 40)
        let before = try Data(contentsOf: try dayFile(rig))
        XCTAssertEqual(rig.arrivals.devices.count, 1)

        // The answer was lost on the way back, so the iPhone sends the same batch again.
        rig.clock.now = noon.addingTimeInterval(45)
        let again = try await upload(rig, token: token, samples: batch)
        XCTAssertEqual(again.status, 200)
        // The Mac holds all forty, which is what the iPhone needs to hear to move on.
        XCTAssertEqual(try object(again)["accepted"] as? Int, 40)
        XCTAssertEqual(try Data(contentsOf: try dayFile(rig)), before)
        // Nothing new: Settings is not told to read the files again.
        XCTAssertEqual(rig.arrivals.devices.count, 1)
        // But that the iPhone was heard from is.
        XCTAssertEqual(
            rig.store.deviceInfo(deviceId: phoneID)?.lastReceivedAt, noon.addingTimeInterval(45))

        // A batch that overlaps the last one adds only what is new, and a sample that
        // differs by less than a tenth of a second is the same sample.
        var overlapping = Array(batch.suffix(10))
        overlapping.append(sample(-10, m: 500))
        overlapping.append(sample(-10.04, m: 501))
        overlapping.append(sample(-20, m: 503))
        let third = try await upload(rig, token: token, samples: overlapping)
        XCTAssertEqual(try object(third)["accepted"] as? Int, 13)
        let stored = rig.store.loadTodaySamples(deviceId: phoneID, now: rig.clock.now)
        XCTAssertEqual(stored.count, 42)
        XCTAssertEqual(Set(stored.map(\.tenths)).count, 42)
        XCTAssertEqual(stored.map(\.tenths), stored.map(\.tenths).sorted())
        // The first one to arrive is the one kept.
        XCTAssertEqual(stored.suffix(2).map(\.memoryMB), [500, 503])
        XCTAssertEqual(try lines(dayFile(rig)).count, 42)

        // A store made afresh, as after a relaunch, knows what is on file all the same.
        let relaunched = PhoneResourceTelemetryStore(root: rig.root, calendar: utc)
        let device = PhoneResourceDeviceInfo(
            deviceId: phoneID, appVersion: "", osVersion: "", lastReceivedAt: noon)
        let known = stored.prefix(5).map { $0 }
        XCTAssertEqual(
            relaunched.ingest(known, from: device, now: rig.clock.now),
            PhoneResourceTelemetryStore.IngestResult(accepted: 5, stored: 0))
        XCTAssertEqual(try lines(dayFile(rig)).count, 42)
    }

    func testAppendsAreWholeLinesEvenAfterATornWrite() throws {
        let store = PhoneResourceTelemetryStore(root: tmp.appendingPathComponent("torn"), calendar: utc)
        let device = PhoneResourceDeviceInfo(
            deviceId: phoneID, appVersion: "", osVersion: "", lastReceivedAt: noon)
        let first = PhoneResourceSample(timestamp: noon.addingTimeInterval(-60), memoryMB: 100, cpuPercent: 1, activity: .idle)
        XCTAssertEqual(store.ingest([first], from: device, now: noon)?.stored, 1)

        // The Mac lost power halfway through a line, and somebody left a note in the file.
        let url = try XCTUnwrap(store.fileURL(deviceId: phoneID, day: noon))
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("not json at all\n{\"t\":17978".utf8))
        try handle.close()

        let second = PhoneResourceSample(timestamp: noon.addingTimeInterval(-30), memoryMB: 120, cpuPercent: 2, activity: .ambient)
        XCTAssertEqual(store.ingest([second], from: device, now: noon)?.stored, 1)
        // The torn line was ended, so the new sample has a line to itself.
        XCTAssertEqual(store.loadTodaySamples(deviceId: phoneID, now: noon).map(\.memoryMB), [100, 120])
        XCTAssertTrue(try Data(contentsOf: url).last == 0x0A)

        // A day's file stops growing at its limit, and saying so is not an error.
        XCTAssertEqual(PhoneResourceTelemetryStore.maxDayFileBytes, 4 * 1024 * 1024)
        try Data(repeating: 0x0A, count: PhoneResourceTelemetryStore.maxDayFileBytes - 10).write(to: url)
        let third = PhoneResourceSample(timestamp: noon.addingTimeInterval(-10), memoryMB: 130, cpuPercent: 2, activity: .idle)
        XCTAssertEqual(
            store.ingest([third], from: device, now: noon),
            PhoneResourceTelemetryStore.IngestResult(accepted: 0, stored: 0))
        XCTAssertEqual(try Data(contentsOf: url).count, PhoneResourceTelemetryStore.maxDayFileBytes - 10)
    }

    // MARK: - Week

    func testFilesOlderThanSevenDaysArePruned() throws {
        let store = PhoneResourceTelemetryStore(root: tmp.appendingPathComponent("week"), calendar: utc)
        let device = PhoneResourceDeviceInfo(
            deviceId: phoneID, appVersion: "", osVersion: "", lastReceivedAt: noon)
        // A sample a day for the last eight days, kept as each day's "now" comes round.
        for daysAgo in (0...7).reversed() {
            let at = noon.addingTimeInterval(-Double(daysAgo) * 86_400)
            let one = PhoneResourceSample(timestamp: at, memoryMB: 100 + Double(daysAgo), cpuPercent: 1, activity: .idle)
            XCTAssertEqual(store.ingest([one], from: device, now: at)?.stored, 1)
        }
        let folder = try XCTUnwrap(store.directory(forDevice: phoneID))
        func dayFiles() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".jsonl") }.sorted()
        }
        // All eight are there: the 14th is exactly seven days back, and is kept.
        XCTAssertEqual(try dayFiles(), (14...21).map { "resources-2026-12-\($0).jsonl" })

        // Files that are not a day's are left alone, whatever their age.
        try Data("{}".utf8).write(to: folder.appendingPathComponent("notes.jsonl"))
        try Data("x".utf8).write(to: folder.appendingPathComponent("resources-2020-13-45.jsonl"))

        // Three days on, three more days have gone.
        let later = noon.addingTimeInterval(3 * 86_400)
        XCTAssertEqual(store.pruneOldFiles(now: later), 3)
        XCTAssertEqual(try dayFiles(), ["notes.jsonl", "resources-2020-13-45.jsonl"]
            + (17...21).map { "resources-2026-12-\($0).jsonl" })
        XCTAssertEqual(store.pruneOldFiles(now: later), 0)
        XCTAssertEqual(store.devices().map(\.deviceId), [phoneID])

        // A shorter week can be asked for. Less than a day cannot: it is taken as one.
        XCTAssertEqual(store.pruneOldFiles(retentionDays: 4, now: later), 3)
        XCTAssertEqual(try dayFiles(), ["notes.jsonl", "resources-2020-13-45.jsonl"]
            + (20...21).map { "resources-2026-12-\($0).jsonl" })
        XCTAssertEqual(store.pruneOldFiles(retentionDays: 0, now: noon.addingTimeInterval(86_400)), 1)
        XCTAssertEqual(try dayFiles(), ["notes.jsonl", "resources-2020-13-45.jsonl", "resources-2026-12-21.jsonl"])

        // An iPhone not heard from since, with nothing left on file, is forgotten whole.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("notes.jsonl"))
        try FileManager.default.removeItem(at: folder.appendingPathComponent("resources-2020-13-45.jsonl"))
        let muchLater = noon.addingTimeInterval(30 * 86_400)
        XCTAssertEqual(store.pruneOldFiles(now: muchLater), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertEqual(store.devices(), [])

        // This Mac's own files next door are never this store's to delete.
        let telemetry = tmp.appendingPathComponent("shared/telemetry", isDirectory: true)
        let phones = PhoneResourceTelemetryStore(root: telemetry.appendingPathComponent("iphone"), calendar: utc)
        let mac = ResourceUsageStore(directory: telemetry, calendar: utc)
        mac.append(ResourceSample(timestamp: noon, memoryMB: 300, cpuPercent: 2, activity: .idle))
        let old = PhoneResourceSample(timestamp: noon.addingTimeInterval(-86_400), memoryMB: 1, cpuPercent: 1, activity: .idle)
        XCTAssertEqual(phones.ingest([old], from: device, now: noon)?.stored, 1)
        XCTAssertEqual(phones.pruneOldFiles(now: muchLater), 1)
        XCTAssertEqual(mac.loadTodaySamples(now: noon).count, 1)
        // And clearing or pruning the Mac's leaves the iPhones' alone.
        XCTAssertEqual(phones.ingest(
            [PhoneResourceSample(timestamp: noon, memoryMB: 2, cpuPercent: 1, activity: .idle)], from: device, now: noon)?.stored, 1)
        mac.pruneOldFiles(now: muchLater)
        mac.clearAll()
        XCTAssertEqual(phones.loadTodaySamples(deviceId: phoneID, now: noon).count, 1)
    }

    // MARK: - Settings

    func testTheDayLoadsBackAsTheTimelineItsNumbersAndItsPills() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        // 11:40 to 11:50 idle on battery, 80% falling to 78%: ten minutes, 2%.
        var samples: [[String: Any]] = []
        for step in 0...20 {
            let offset = 1200 - Double(step) * 30
            samples.append(sample(offset, m: 180, c: 2, a: "idle", th: 0, bl: step < 10 ? 80 : (step < 20 ? 79 : 78)))
        }
        // 11:50 to 11:55 a meeting, warmer, 520 MB at its peak.
        for step in 1...30 {
            let offset = 600 - Double(step) * 10
            samples.append(sample(
                offset, m: step == 12 ? 520.5 : 400, c: step == 20 ? 164 : 80, a: "meeting", th: step > 15 ? 2 : 1,
                bl: step < 15 ? 78 : 77))
        }
        // Then plugged in: what the battery does now is not Yap's doing.
        samples.append(sample(280, m: 210, c: 6, a: "idle", th: 1, bl: 77, bs: "charging"))
        samples.append(sample(250, m: 205, c: 3, a: "idle", th: 1, bl: 90, bs: "charging"))
        // Yesterday's are on file but not in today's timeline.
        samples.append(sample(86_400, m: 999, c: 1, a: "camera"))
        let response = try await upload(rig, token: token, samples: samples)
        XCTAssertEqual(try object(response)["accepted"] as? Int, 54)
        XCTAssertEqual(
            Set(files(under: rig.root)),
            ["\(phoneID)/device.json", "\(phoneID)/resources-2026-12-20.jsonl", "\(phoneID)/resources-2026-12-21.jsonl"])

        let device = try XCTUnwrap(rig.store.devices().first)
        XCTAssertEqual(device.deviceId, phoneID)
        XCTAssertEqual(device.lastReceivedAt, noon)
        let today = rig.store.loadTodaySamples(deviceId: phoneID, now: noon)
        XCTAssertEqual(today.count, 53)
        let timeline = PhoneResourceTimeline(device: device, samples: today)

        // The same numbers the Mac's own card shows, worked out the same way.
        XCTAssertEqual(timeline.samples.count, 53)
        XCTAssertEqual(timeline.summary.sampleCount, 53)
        XCTAssertEqual(timeline.summary.currentMemoryMB, 205)
        XCTAssertEqual(timeline.summary.currentCPUPercent, 3)
        XCTAssertEqual(timeline.summary.currentActivity, .idle)
        XCTAssertEqual(timeline.summary.peakMemoryMB, 520.5)
        XCTAssertEqual(timeline.summary.peakMemoryActivity, .meeting)
        XCTAssertEqual(timeline.summary.peakMemoryTimestamp, noon.addingTimeInterval(-480))
        XCTAssertEqual(timeline.summary.peakCPUPercent, 164)
        XCTAssertEqual(try XCTUnwrap(timeline.summary.idleAverageMemoryMB), (21 * 180 + 210 + 205) / 23.0, accuracy: 0.01)
        // 950 seconds were watched, 300 of them in the meeting.
        XCTAssertEqual(timeline.summary.monitoredSeconds, 950, accuracy: 0.01)
        XCTAssertEqual(timeline.summary.activeComputeSeconds, 300, accuracy: 0.01)
        XCTAssertEqual(timeline.summary.activeComputePercent, 300.0 / 950.0 * 100, accuracy: 0.01)

        // And what only an iPhone says.
        XCTAssertEqual(timeline.extras.peakThermalState, .serious)
        XCTAssertEqual(timeline.extras.currentThermalState, .fair)
        XCTAssertEqual(timeline.extras.currentBatteryLevel, 90)
        XCTAssertEqual(timeline.extras.currentBatteryState, .charging)
        XCTAssertEqual(timeline.extras.lowPowerMode, false)
        // 80% to 77% over the 900 seconds on battery: 12% an hour. The 13% gained on the
        // charger is not counted, and neither is the time spent there.
        XCTAssertEqual(try XCTUnwrap(timeline.extras.batteryDrainPerHour), 12, accuracy: 0.01)
        XCTAssertEqual(ResourceUsageFormatting.battery(timeline.extras), "12%/h · 90%")

        // Every activity an iPhone names has a name and a colour on the Mac.
        for tag in ["idle", "dictation", "ambient", "meeting", "diarization", "ocr", "camera", "sync", "playback"] {
            let known = try XCTUnwrap(ResourceActivityTag(rawValue: tag), tag)
            XCTAssertFalse(known.displayName.isEmpty)
            XCTAssertFalse(known.shortLabel.isEmpty)
        }
        XCTAssertEqual(rig.store.loadSamples(deviceId: phoneID, day: noon.addingTimeInterval(-86_400)).map(\.activity), [.camera])
    }

    func testBatteryDrainIgnoresChargingAndTimeAsleep() {
        func at(_ seconds: TimeInterval, _ level: Int?, _ state: PhoneResourceBatteryState?) -> PhoneResourceSample {
            PhoneResourceSample(
                timestamp: noon.addingTimeInterval(seconds), memoryMB: 100, cpuPercent: 1, activity: .idle,
                thermalState: .nominal, batteryLevel: level, batteryState: state)
        }
        // Too little time on battery to say anything.
        XCTAssertNil(PhoneResourceExtras.compute(from: [at(0, 90, .unplugged), at(120, 89, .unplugged)]).batteryDrainPerHour)
        XCTAssertNil(PhoneResourceExtras.compute(from: []).batteryDrainPerHour)

        // Ten minutes on battery for 1%, then five hours asleep that took 40%, then five
        // minutes more for 1%: 2% in 900 seconds, 8% an hour. The night is not Yap's.
        var day: [PhoneResourceSample] = []
        for step in 0...5 { day.append(at(Double(step) * 120, step < 3 ? 90 : 89, .unplugged)) }
        for step in 0...5 { day.append(at(18_600 + Double(step) * 60, step < 3 ? 49 : 48, .unplugged)) }
        XCTAssertEqual(try XCTUnwrap(PhoneResourceExtras.compute(from: day).batteryDrainPerHour), 8, accuracy: 0.01)

        // On the charger the level climbs: no drain, and no negative one either.
        var charging: [PhoneResourceSample] = []
        for step in 0...10 { charging.append(at(Double(step) * 60, 50 + step, .charging)) }
        let onCharger = PhoneResourceExtras.compute(from: charging)
        XCTAssertNil(onCharger.batteryDrainPerHour)
        XCTAssertEqual(ResourceUsageFormatting.battery(onCharger), "Charging · 60%")

        // Unplugging and plugging back in: only the stretches between two readings on
        // battery count, not the step across the change.
        var mixed: [PhoneResourceSample] = []
        for step in 0...5 { mixed.append(at(Double(step) * 60, 80, .unplugged)) }
        mixed.append(at(360, 80, .charging))
        mixed.append(at(420, 95, .charging))
        mixed.append(at(480, 95, .unplugged))
        for step in 1...5 { mixed.append(at(480 + Double(step) * 60, 94, .unplugged)) }
        // 600 seconds on battery, 1%: 6% an hour.
        XCTAssertEqual(try XCTUnwrap(PhoneResourceExtras.compute(from: mixed).batteryDrainPerHour), 6, accuracy: 0.01)

        // An iPhone that says nothing about its battery (the Simulator) gets a dash.
        let silent = PhoneResourceExtras.compute(from: [at(0, nil, nil), at(600, nil, .unknown)])
        XCTAssertNil(silent.batteryDrainPerHour)
        XCTAssertNil(silent.currentBatteryLevel)
        XCTAssertEqual(ResourceUsageFormatting.battery(silent), "—")
        XCTAssertEqual(ResourceUsageFormatting.battery(.empty), "—")
    }

    func testClearingAnIPhonesHistoryKeepsItListed() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        _ = try await upload(rig, token: token, samples: [sample(0), sample(30), sample(86_400)])
        XCTAssertEqual(rig.store.loadTodaySamples(deviceId: phoneID, now: noon).count, 2)

        rig.store.clear(deviceId: phoneID)
        XCTAssertEqual(files(under: rig.root), ["\(phoneID)/device.json"])
        XCTAssertEqual(rig.store.loadTodaySamples(deviceId: phoneID, now: noon), [])
        XCTAssertEqual(rig.store.devices().map(\.deviceId), [phoneID])
        // What it sends next has somewhere to go.
        let next = try await upload(rig, token: token, samples: [sample(-5)])
        XCTAssertEqual(try object(next)["accepted"] as? Int, 1)

        // A name that is not an iPhone's clears nothing.
        rig.store.clear(deviceId: "../\(phoneID)")
        XCTAssertEqual(rig.store.loadTodaySamples(deviceId: phoneID, now: noon.addingTimeInterval(10)).count, 1)
    }

    // MARK: - Tests

    func testAStoreWithoutAFolderOfItsOwnRefusesTheRealSupportFolder() async throws {
        // What the running app uses: this Mac's real telemetry.
        XCTAssertEqual(
            PhoneResourceTelemetryStore.defaultRoot.path,
            Paths.support.appendingPathComponent("telemetry/iphone").path)
        XCTAssertTrue(TestDataGuard.isInsideRealSupportDirectory(PhoneResourceTelemetryStore.defaultRoot))

        let real = PhoneResourceTelemetryStore()
        XCTAssertTrue(real.refusesStorage)
        let device = PhoneResourceDeviceInfo(
            deviceId: "XCTEST-GUARD-PROBE", appVersion: "", osVersion: "", lastReceivedAt: noon)
        let one = PhoneResourceSample(timestamp: noon, memoryMB: 1, cpuPercent: 1, activity: .idle)
        // Nothing is written, read, pruned or cleared there under XCTest.
        XCTAssertNil(real.ingest([one], from: device, now: noon))
        XCTAssertEqual(real.devices(), [])
        XCTAssertNil(real.deviceInfo(deviceId: "XCTEST-GUARD-PROBE"))
        XCTAssertEqual(real.loadTodaySamples(deviceId: "XCTEST-GUARD-PROBE", now: noon), [])
        XCTAssertEqual(real.pruneOldFiles(now: noon.addingTimeInterval(365 * 86_400)), 0)
        real.clear(deviceId: "XCTEST-GUARD-PROBE")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: PhoneResourceTelemetryStore.defaultRoot.appendingPathComponent("XCTEST-GUARD-PROBE").path))

        // The same store in the running app, where it is not a test, does not refuse.
        XCTAssertFalse(PhoneResourceTelemetryStore(underTest: false).refusesStorage)
        // And a test's own folder is never refused.
        XCTAssertFalse(PhoneResourceTelemetryStore(root: tmp.appendingPathComponent("own")).refusesStorage)

        // An engine a test builds without saying where telemetry goes gets that guarded
        // store: the iPhone is told the samples were not kept, and sends them again later.
        let dir = tmp.appendingPathComponent("guarded", isDirectory: true)
        let engine = PhoneSyncEngine(
            host: PhoneSyncEngine.Host(readConfig: { Config() }, applyConfig: { _ in }, now: { [noon] in noon }),
            devices: PhoneSyncDeviceStore(url: dir.appendingPathComponent("phone-sync-devices.json")),
            stateURL: dir.appendingPathComponent("phone-sync-state.json"),
            diagnosticLog: PhoneSyncDiagnosticLog(url: dir.appendingPathComponent("iphone.log")))
        XCTAssertTrue(engine.telemetry.refusesStorage)
        let code = engine.pairing.begin()
        let paired = await engine.respond(
            to: try request("POST", "/v1/pair", json: ["pin": code.pin, "deviceName": "Probe", "deviceId": "XCTEST-GUARD-PROBE"]),
            connection: connection)
        let token = try XCTUnwrap(try object(paired)["token"] as? String)
        let response = await engine.respond(
            to: try request(
                "POST", PhoneSyncTelemetry.path, token: token,
                json: ["deviceId": "XCTEST-GUARD-PROBE", "samples": [sample(0)]]),
            connection: connection)
        XCTAssertEqual(response.status, 500)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: PhoneResourceTelemetryStore.defaultRoot.appendingPathComponent("XCTEST-GUARD-PROBE").path))

        // The monitor Settings uses reads through the same guard: nothing to show in a test.
        let monitor = PhoneResourceTelemetryMonitor()
        monitor.reload()
        let settled = expectation(description: "the monitor's queue has run")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { settled.fulfill() }
        await fulfillment(of: [settled], timeout: 5)
        let shown = await MainActor.run { monitor.timelines }
        XCTAssertEqual(shown, [])
    }

    func testTheMonitorPublishesWhatArrivesWhileSettingsIsShowing() async throws {
        // Days as the monitor counts them: this Mac's own.
        let rig = makeRig("monitor", calendar: .current)
        let token = try await pair(rig)
        let monitor = PhoneResourceTelemetryMonitor(store: rig.store)
        func timelines(after delay: TimeInterval = 0.3) async -> [PhoneResourceTimeline] {
            let settled = expectation(description: "the monitor's queue has run")
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) { settled.fulfill() }
            await fulfillment(of: [settled], timeout: 5)
            return await MainActor.run { monitor.timelines }
        }
        // The rig's clock is the test's; the monitor reads "today" off the real one.
        rig.clock.now = Date()
        func recent(_ offset: TimeInterval) -> [String: Any] {
            ["t": rig.clock.now.timeIntervalSince1970 - offset, "m": 200, "c": 5, "a": "ambient", "th": 1]
        }

        // Settings is closed: telemetry arriving is kept, and nothing is read or published.
        _ = try await upload(rig, token: token, samples: [recent(2)])
        monitor.telemetryArrived()
        let whileClosed = await timelines()
        XCTAssertEqual(whileClosed, [])

        // Settings → Resources opens: the iPhone is there.
        monitor.beginUIObserving()
        let opened = await timelines()
        XCTAssertEqual(opened.map(\.device.deviceId), [phoneID])
        XCTAssertEqual(opened.first?.device.osVersion, "iOS 27.3")
        XCTAssertEqual(opened.first?.extras.peakThermalState, .fair)
        let before = opened.first?.samples.count ?? 0
        XCTAssertGreaterThanOrEqual(before, 0)

        // More arrives while it is showing: the card updates without being asked.
        _ = try await upload(rig, token: token, samples: [recent(1)])
        monitor.telemetryArrived()
        let live = await timelines()
        XCTAssertEqual((live.first?.samples.count ?? 0) - before, 1)

        // Clear History for the iPhone empties its day and keeps it in the selector.
        monitor.clearHistory(deviceId: phoneID)
        let cleared = await timelines()
        XCTAssertEqual(cleared.map(\.device.deviceId), [phoneID])
        XCTAssertEqual(cleared.first?.samples, [])
        XCTAssertEqual(cleared.first?.summary, .empty)
        monitor.endUIObserving()

        // A preview shows what it was given and reads nothing.
        let preview = await MainActor.run {
            PhoneResourceTelemetryMonitor.preview(timelines: live)
        }
        preview.reload()
        preview.beginUIObserving()
        let settled = expectation(description: "the preview's queue has run")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { settled.fulfill() }
        await fulfillment(of: [settled], timeout: 5)
        let previewed = await MainActor.run { preview.timelines }
        XCTAssertEqual(previewed, live)
    }
}
