import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import yap_helper

/// `POST /v1/media`: whiteboards, slides, Ambient photo moments and real-photo day covers sent by
/// a paired iPhone. Every folder is the test's own, so nothing here touches this Mac's real data.
final class PhoneSyncMediaTests: XCTestCase {
    private var tmp: URL!
    /// 2027-01-15 08:00 UTC, which is 13:30 on the same day in India.
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let today = "2027-01-15"

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("yap-phone-media-\(UUID().uuidString.prefix(8))", isDirectory: true)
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

    /// What a rig's engine is told about this Mac. Set before the request that reads it.
    private final class Box: @unchecked Sendable {
        var media = PhoneSyncMediaEnvironment()
        var vibes = PhoneSyncVibesEnvironment()
        private let lock = NSLock()
        private var changed: [String] = []

        func noteCoverChanged(_ day: String) {
            lock.withLock { changed.append(day) }
        }

        /// The days whose cover a photo became, in order.
        var coverChanges: [String] { lock.withLock { changed } }
    }

    private struct Rig {
        let engine: PhoneSyncEngine
        let clock: Clock
        let box: Box
        /// Stands in for `~/Library/Application Support/yap/SyncedMedia`.
        var root: URL { box.media.root }
        var meetings: URL { box.media.meetingsRoot }
        var covers: URL { box.media.homeCovers }
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return calendar
    }

    private func makeRig(_ name: String = "rig") -> Rig {
        let base = tmp.appendingPathComponent(name, isDirectory: true)
        let clock = Clock(t0)
        let box = Box()
        box.vibes.meetingsRoot = base.appendingPathComponent("Meetings", isDirectory: true)
        box.vibes.historyURL = base.appendingPathComponent("history.jsonl")
        box.vibes.homeCovers = base.appendingPathComponent("home/covers", isDirectory: true)
        box.vibes.ambientCovers = base.appendingPathComponent("ambient/covers", isDirectory: true)
        box.vibes.vibeCovers = base.appendingPathComponent("vibes/covers", isDirectory: true)
        box.vibes.personaURL = base.appendingPathComponent("vibe-persona.json")
        box.vibes.ambientVaultLocked = false
        box.vibes.calendar = calendar
        box.media.root = base.appendingPathComponent("SyncedMedia", isDirectory: true)
        box.media.meetingsRoot = box.vibes.meetingsRoot
        box.media.homeCovers = box.vibes.homeCovers
        box.media.ambientVaultLocked = false
        box.media.calendar = calendar
        box.media.dayCoverChanged = { [box] day in box.noteCoverChanged(day) }
        let host = PhoneSyncEngine.Host(
            readConfig: { Config() },
            applyConfig: { _ in },
            historyURL: base.appendingPathComponent("history.jsonl"),
            macName: { "Raj’s MacBook Pro" },
            fallbackHost: { "192.168.1.20" },
            now: { clock.now },
            vibesEnvironment: { box.vibes })
        let engine = PhoneSyncEngine(
            host: host, devices: PhoneSyncDeviceStore(url: base.appendingPathComponent("phone-sync-devices.json")),
            stateURL: base.appendingPathComponent("phone-sync-state.json"),
            diagnosticLog: PhoneSyncDiagnosticLog(url: base.appendingPathComponent("Logs/yap/iphone.log")))
        engine.media.environment = { box.media }
        return Rig(engine: engine, clock: clock, box: box)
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

    private func pair(_ rig: Rig) async throws -> String {
        let code = rig.engine.pairing.begin()
        let response = await rig.engine.respond(
            to: try request(
                "POST", "/v1/pair", json: ["pin": code.pin, "deviceName": "Raj’s iPhone", "deviceId": "IPHONE-1"]),
            connection: connection)
        XCTAssertEqual(response.status, 200)
        return try XCTUnwrap(try object(response)["token"] as? String)
    }

    private func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    /// An image of one colour, or of noise that no encoder can make small.
    private func image(
        _ type: UTType, width: Int = 96, height: Int = 48, rgb: (UInt8, UInt8, UInt8) = (40, 90, 200),
        noisy: Bool = false
    ) throws -> Data {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        pixels.withUnsafeMutableBufferPointer { buffer in
            for index in 0..<(width * height) {
                var color = rgb
                if noisy {
                    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    color = (
                        UInt8(truncatingIfNeeded: state >> 24), UInt8(truncatingIfNeeded: state >> 32),
                        UInt8(truncatingIfNeeded: state >> 40)
                    )
                }
                buffer[index * 4] = color.0
                buffer[index * 4 + 1] = color.1
                buffer[index * 4 + 2] = color.2
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        let image = try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private func jpeg(rgb: (UInt8, UInt8, UInt8) = (40, 90, 200), width: Int = 96, height: Int = 48) throws -> Data {
        try image(.jpeg, width: width, height: height, rgb: rgb)
    }

    private func png(rgb: (UInt8, UInt8, UInt8) = (40, 90, 200), width: Int = 96, height: Int = 48) throws -> Data {
        try image(.png, width: width, height: height, rgb: rgb)
    }

    private func pixelSize(_ data: Data) throws -> (width: Int, height: Int) {
        let size = try XCTUnwrap(PhoneSyncMedia.pixelSize(of: data))
        return (size.width, size.height)
    }

    /// A well-formed upload: a JPEG whiteboard taken two minutes ago.
    private func body(
        id: String = UUID().uuidString, image: Data? = nil, _ changes: [String: Any?] = [:]
    ) throws -> [String: Any] {
        var body: [String: Any] = [
            "id": id,
            "capturedAt": iso(t0.addingTimeInterval(-120)),
            "kind": "whiteboard",
            "useAsDayCover": false,
            "mimeType": "image/jpeg",
            "imageBase64": try (image ?? jpeg()).base64EncodedString(),
        ]
        for (key, value) in changes {
            if let value { body[key] = value } else { body.removeValue(forKey: key) }
        }
        return body
    }

    private func post(_ rig: Rig, token: String?, _ body: [String: Any]) async throws -> PhoneSyncHTTPResponse {
        await rig.engine.respond(to: try request("POST", "/v1/media", token: token, json: body), connection: connection)
    }

    /// Posts and decodes the reply of an upload that must be answered with 200.
    private func upload(_ rig: Rig, token: String, _ body: [String: Any]) async throws -> PhoneSyncMediaResponse {
        let response = try await post(rig, token: token, body)
        XCTAssertEqual(response.status, 200, String(decoding: response.body, as: UTF8.self))
        return try JSONDecoder().decode(PhoneSyncMediaResponse.self, from: response.body)
    }

    private func get(
        _ rig: Rig, _ path: String, token: String?, headers: [String: String] = [:]
    ) async throws -> PhoneSyncHTTPResponse {
        var request = try request("GET", path, token: token)
        for (name, value) in headers { request.headers[name] = value }
        return await rig.engine.respond(to: request, connection: connection)
    }

    private func vibes(_ rig: Rig, token: String) async throws -> PhoneSyncVibesManifest {
        let response = try await get(rig, "/v1/vibes", token: token)
        XCTAssertEqual(response.status, 200, String(decoding: response.body, as: UTF8.self))
        return try JSONDecoder().decode(PhoneSyncVibesManifest.self, from: response.body)
    }

    private func permissions(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue
    }

    /// Every file under `url`, as paths relative to it.
    private func files(under url: URL) -> [String] {
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return []
        }
        let prefix = url.resolvingSymlinksInPath().path + "/"
        return walker.compactMap { $0 as? URL }
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .map { String($0.resolvingSymlinksInPath().path.dropFirst(prefix.count)) }
            .sorted()
    }

    private func record(_ rig: Rig, day: String, id: String) throws -> PhoneSyncMediaRecord {
        let url = rig.root.appendingPathComponent(day).appendingPathComponent("\(id.uppercased()).json")
        return try JSONDecoder().decode(PhoneSyncMediaRecord.self, from: try Data(contentsOf: url))
    }

    /// A finished session that started `startedSecondsAgo` before `t0` and ran for `duration`.
    @discardableResult
    private func writeSession(
        id: String, startedSecondsAgo: TimeInterval, duration: TimeInterval = 600, isAmbient: Bool, in root: URL
    ) throws -> URL {
        let start = t0.addingTimeInterval(-startedSecondsAgo)
        let doc = MeetingTranscriptDocument(
            id: id, title: isAmbient ? "Ambient" : "Design review", createdAt: iso(start),
            endedAt: iso(start.addingTimeInterval(duration)), status: .completed,
            captureMode: .singleMic, languageMode: .auto,
            speakers: [MeetingSpeaker(id: "S0", displayName: "Pooja", isYou: false)],
            segments: [
                MeetingSegment(
                    speakerId: "S0", speakerLabel: "Pooja", start: 0, end: 8,
                    text: "Let us walk through the roadmap on the board.", channel: .mixed)
            ],
            metrics: MeetingQualityMetadata(durationSeconds: duration), isPinned: false, isAmbient: isAmbient)
        let dir = root.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try MeetingStore.saveTranscript(doc, in: dir)
        try MeetingStore.saveSummary(MeetingStore.summaryRecord(for: doc, directoryPath: dir.path), in: dir)
        return dir
    }

    /// Seals a session the way the Ambient Vault marks one: its envelope is there.
    private func seal(_ directory: URL) throws {
        try Data("{}".utf8).write(to: AmbientVault.envelopeURL(in: directory))
        XCTAssertTrue(AmbientVault.isSessionEncrypted(in: directory))
    }

    private func isArtworkID(_ id: String?) -> Bool {
        guard let id else { return false }
        return id.count == 32 && id.allSatisfy { "0123456789abcdef".contains($0) }
    }

    /// Runs `work` and returns everything `Log.info` wrote meanwhile.
    private func capturingLog(_ work: () async throws -> Void) async throws -> String {
        let url = tmp.appendingPathComponent("stderr-\(UUID().uuidString.prefix(8)).txt")
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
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
        try await work()
        // The log writes on its own queue, in order: once the marker is there, so is the rest.
        let marker = "log-marker-\(UUID().uuidString)"
        Log.info(marker)
        for _ in 0..<500 {
            let text = String(decoding: (try? Data(contentsOf: url)) ?? Data(), as: UTF8.self)
            if text.contains(marker) { return text }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("the log never caught up")
        return ""
    }

    // MARK: - 1. Wire format

    func testWireFormatMatchesTheSpec() throws {
        let spec = """
            {
              "id": "6F1C2B0A-3D4E-4F5A-8B6C-7D8E9F0A1B2C",
              "capturedAt": "2026-12-20T10:30:00Z",
              "kind": "whiteboard",
              "dateKey": "2026-12-20",
              "meetingId": "optional-meeting-id",
              "caption": "optional voice caption",
              "ocrText": "optional on-device Vision OCR",
              "useAsDayCover": false,
              "mimeType": "image/jpeg",
              "imageBase64": "AAAA"
            }
            """
        let decoded = try JSONDecoder().decode(PhoneSyncMediaRequest.self, from: Data(spec.utf8))
        XCTAssertEqual(decoded.id, "6F1C2B0A-3D4E-4F5A-8B6C-7D8E9F0A1B2C")
        XCTAssertEqual(decoded.capturedAt, "2026-12-20T10:30:00Z")
        XCTAssertEqual(decoded.kind, "whiteboard")
        XCTAssertEqual(decoded.dateKey, "2026-12-20")
        XCTAssertEqual(decoded.meetingId, "optional-meeting-id")
        XCTAssertEqual(decoded.caption, "optional voice caption")
        XCTAssertEqual(decoded.ocrText, "optional on-device Vision OCR")
        XCTAssertFalse(decoded.useAsDayCover)
        XCTAssertEqual(decoded.mimeType, "image/jpeg")
        XCTAssertEqual(decoded.imageBase64, "AAAA")

        // Everything optional may be left out, or sent as null.
        let bare = #"{"id":"x","capturedAt":"y","kind":"slide","mimeType":"image/png","imageBase64":"","caption":null}"#
        let minimal = try JSONDecoder().decode(PhoneSyncMediaRequest.self, from: Data(bare.utf8))
        XCTAssertNil(minimal.dateKey)
        XCTAssertNil(minimal.meetingId)
        XCTAssertNil(minimal.caption)
        XCTAssertNil(minimal.ocrText)
        XCTAssertFalse(minimal.useAsDayCover)
        XCTAssertThrowsError(try JSONDecoder().decode(PhoneSyncMediaRequest.self, from: Data(#"{"id":"x"}"#.utf8)))

        XCTAssertEqual(PhoneSyncMediaKind.allCases.map(\.rawValue), ["whiteboard", "slide", "ambientPhoto", "dayCover"])
        XCTAssertEqual(PhoneSyncMedia.path, "/v1/media")
        XCTAssertEqual(PhoneSyncMedia.maxBodyBytes, 10 * 1024 * 1024)
        XCTAssertEqual(PhoneSyncMedia.maxImageBytes, 6 * 1024 * 1024)

        // A reply names only what applies.
        let full = PhoneSyncHTTPResponse.json(200, PhoneSyncMediaResponse(
            id: "A", saved: true, attachedTo: "dayCover", sessionId: "s", artworkId: "a", artworkEtag: "e",
            dayCoverUpdated: true))
        XCTAssertEqual(
            Set(try object(full).keys),
            ["id", "saved", "attachedTo", "sessionId", "artworkId", "artworkEtag", "dayCoverUpdated"])
        let declined = PhoneSyncHTTPResponse.json(200, PhoneSyncMediaResponse(
            id: "A", saved: false, reason: "vaultLocked", dayCoverUpdated: false))
        XCTAssertEqual(
            String(decoding: declined.body, as: UTF8.self),
            #"{"dayCoverUpdated":false,"id":"A","reason":"vaultLocked","saved":false}"#)
    }

    func testIdentifiersDaysAndSessionNamesAreStrict() {
        XCTAssertEqual(
            PhoneSyncMedia.canonicalID("6f1c2b0a-3d4e-4f5a-8b6c-7d8e9f0a1b2c"), "6F1C2B0A-3D4E-4F5A-8B6C-7D8E9F0A1B2C")
        for bad in [
            "", "abc", "../../etc/passwd", "6F1C2B0A-3D4E-4F5A-8B6C-7D8E9F0A1B2C/..", "6F1C2B0A-3D4E-4F5A-8B6C-7D8E9F0A1B2",
            "{6F1C2B0A-3D4E-4F5A-8B6C-7D8E9F0A1B2C}", "6F1C2B0A/3D4E-4F5A-8B6C-7D8E9F0A1B2C",
            "6F1C2B0A-3D4E-4F5A-8B6C-7D8E9F0A1B2G", "6F1C2B0A3D4E4F5A8B6C7D8E9F0A1B2C", " 6F1C2B0A-3D4E-4F5A-8B6C-7D8E9F0A1B2C",
            "6F1C2B0A-3D4E-4F5A-8B6C-7D8E9F0A1B2C\n", "６F1C2B0A-3D4E-4F5A-8B6C-7D8E9F0A1B2C",
        ] {
            XCTAssertNil(PhoneSyncMedia.canonicalID(bad), bad)
        }

        for good in ["2026-12-20", "2024-02-29", "2000-01-01", "2027-01-31"] {
            XCTAssertTrue(PhoneSyncMedia.isDateKey(good), good)
        }
        for bad in [
            "", "2026-13-01", "2026-00-10", "2026-02-30", "2025-02-29", "2026-12-32", "2026-12-00", "26-12-20",
            "2026/12/20", "2026-12-2", "../../../etc", "2026-12-20/", "1999-12-31", "2026-12-20 ", "２026-12-20",
        ] {
            XCTAssertFalse(PhoneSyncMedia.isDateKey(bad), bad)
        }

        XCTAssertEqual(PhoneSyncMedia.sessionComponent("ambient-2026_12.20"), "ambient-2026_12.20")
        for bad in ["", "..", "../x", "a/b", "a\\b", ".hidden", "a..b", "a b", "a\u{0}", String(repeating: "a", count: 129)] {
            XCTAssertNil(PhoneSyncMedia.sessionComponent(bad), bad)
        }
    }

    // MARK: - 2. Saving

    func testAWhiteboardJPEGIsKeptPrivatelyWithItsSidecar() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let id = "6f1c2b0a-3d4e-4f5a-8b6c-7d8e9f0a1b2c"
        let photo = try jpeg()
        let reply = try await upload(rig, token: token, try body(id: id, image: photo, [
            "caption": "  Roadmap for Q3\u{1B}[31m  ",
            "ocrText": "Ship sync in March\r\nHire two engineers",
        ]))
        XCTAssertEqual(reply, PhoneSyncMediaResponse(id: id, saved: true, attachedTo: "ambient", dayCoverUpdated: false))

        // Filed under the Mac's own day, named by the identifier and nothing the iPhone chose.
        let day = rig.root.appendingPathComponent(today, isDirectory: true)
        let name = id.uppercased()
        XCTAssertEqual(files(under: rig.root), ["\(today)/\(name).jpg", "\(today)/\(name).json"])
        XCTAssertEqual(try Data(contentsOf: day.appendingPathComponent("\(name).jpg")), photo)
        XCTAssertEqual(try permissions(day.appendingPathComponent("\(name).jpg")), 0o600)
        XCTAssertEqual(try permissions(day.appendingPathComponent("\(name).json")), 0o600)
        XCTAssertEqual(try permissions(day), 0o700)
        XCTAssertEqual(try permissions(rig.root), 0o700)

        let saved = try record(rig, day: today, id: id)
        XCTAssertEqual(saved.id, name)
        XCTAssertEqual(saved.capturedAt, iso(t0.addingTimeInterval(-120)))
        XCTAssertEqual(saved.receivedAt, iso(t0))
        XCTAssertEqual(saved.kind, "whiteboard")
        XCTAssertEqual(saved.dateKey, today)
        XCTAssertEqual(saved.caption, "Roadmap for Q3[31m", "no escape sequence is kept")
        XCTAssertEqual(saved.ocrText, "Ship sync in March\nHire two engineers")
        XCTAssertEqual(saved.attachedTo, "ambient")
        XCTAssertNil(saved.sessionId)
        XCTAssertFalse(saved.useAsDayCover)
        XCTAssertEqual(saved.mimeType, "image/jpeg")
        XCTAssertEqual(saved.fileName, "\(name).jpg")
        XCTAssertEqual(saved.bytes, photo.count)
        XCTAssertEqual(saved.deviceId, "IPHONE-1")
        XCTAssertNil(saved.dayCoverFileName)

        // No cover was asked for, so none was made.
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.covers.path))
        XCTAssertEqual(rig.box.coverChanges, [])
    }

    func testThePhotoIsFiledUnderTheDayItNamesOrTheMacsOwnDay() async throws {
        let rig = makeRig()
        let token = try await pair(rig)

        // 20:00 UTC on the 14th is already the 15th in India, where this Mac is.
        let late = try await upload(rig, token: token, try body([
            "capturedAt": "2027-01-14T20:00:00Z", "kind": "slide", "mimeType": "image/png",
            "imageBase64": try png().base64EncodedString(),
        ]))
        XCTAssertTrue(late.saved)
        // Fractional seconds are read too, and a named day wins over the clock.
        let named = try await upload(rig, token: token, try body(["capturedAt": "2027-01-15T07:58:00.250Z", "dateKey": "2027-01-10"]))
        XCTAssertTrue(named.saved)
        XCTAssertEqual(
            files(under: rig.root).map { String($0.prefix(10)) + "." + ($0 as NSString).pathExtension },
            ["2027-01-10.jpg", "2027-01-10.json", "2027-01-15.json", "2027-01-15.png"])

        // A phone whose clock runs ahead does not plant a photo in the future.
        let id = UUID().uuidString
        _ = try await upload(rig, token: token, try body(id: id, ["capturedAt": iso(t0.addingTimeInterval(3 * 86400))]))
        XCTAssertEqual(try record(rig, day: today, id: id).capturedAt, iso(t0))
    }

    func testPhotosAttachToTheMeetingOrAmbientMomentTheyBelongTo() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        // A meeting that ran from 20 to 10 minutes ago, and an Ambient moment around it.
        try writeSession(id: "review-1", startedSecondsAgo: 1200, isAmbient: false, in: rig.meetings)
        try writeSession(id: "ambient-1", startedSecondsAgo: 1500, duration: 1400, isAmbient: true, in: rig.meetings)
        let sessionFiles = files(under: rig.meetings)

        // Taken during the meeting, with no meeting named: the meeting wins over the Ambient moment.
        let slide = try await upload(rig, token: token, try body([
            "kind": "slide", "capturedAt": iso(t0.addingTimeInterval(-900)), "mimeType": "image/png",
            "imageBase64": try png().base64EncodedString(),
        ]))
        XCTAssertEqual(slide.attachedTo, "meeting")
        XCTAssertEqual(slide.sessionId, "review-1")

        // Taken after it ended, while Ambient was still listening.
        let photo = try await upload(rig, token: token, try body(["kind": "ambientPhoto", "capturedAt": iso(t0.addingTimeInterval(-300))]))
        XCTAssertEqual(photo.attachedTo, "ambient")
        XCTAssertEqual(photo.sessionId, "ambient-1")

        // A session the iPhone names is the one, whenever the photo was taken.
        let named = try await upload(rig, token: token, try body(["meetingId": "review-1", "capturedAt": iso(t0.addingTimeInterval(-30))]))
        XCTAssertEqual(named.attachedTo, "meeting")
        XCTAssertEqual(named.sessionId, "review-1")
        let ambient = try await upload(rig, token: token, try body(["meetingId": "ambient-1"]))
        XCTAssertEqual(ambient.attachedTo, "ambient")
        XCTAssertEqual(ambient.sessionId, "ambient-1")
        // A name this Mac does not know falls back to when the photo was taken.
        let unknown = try await upload(rig, token: token, try body(["meetingId": "no-such-meeting"]))
        XCTAssertEqual(unknown.attachedTo, "ambient")
        XCTAssertEqual(unknown.sessionId, "ambient-1")
        // Before anything was recorded: an Ambient photo moment of its own.
        let loose = try await upload(rig, token: token, try body(["capturedAt": iso(t0.addingTimeInterval(-7200)), "kind": "ambientPhoto"]))
        XCTAssertEqual(loose.attachedTo, "ambient")
        XCTAssertNil(loose.sessionId)

        // A meeting being recorded right now takes what is snapped during it.
        rig.box.media.activeMeeting = .init(id: "live-meeting", startedAt: t0.addingTimeInterval(-240))
        rig.box.media.liveAmbient = .init(id: "live-ambient", startedAt: t0.addingTimeInterval(-3600))
        let live = try await upload(rig, token: token, try body())
        XCTAssertEqual(live.attachedTo, "meeting")
        XCTAssertEqual(live.sessionId, "live-meeting")
        let liveByName = try await upload(rig, token: token, try body(["meetingId": "LIVE-AMBIENT"]))
        XCTAssertEqual(liveByName.attachedTo, "ambient")
        XCTAssertEqual(liveByName.sessionId, "live-ambient")
        rig.box.media.activeMeeting = nil
        let heard = try await upload(rig, token: token, try body(["capturedAt": iso(t0.addingTimeInterval(-5))]))
        XCTAssertEqual(heard.attachedTo, "ambient")
        XCTAssertEqual(heard.sessionId, "live-ambient")

        // Nothing was written into any session folder.
        XCTAssertEqual(files(under: rig.meetings), sessionFiles)
        XCTAssertEqual(try record(rig, day: today, id: slide.id).sessionId, "review-1")
    }

    func testSendingTheSamePhotoAgainKeepsOneCopy() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let id = UUID().uuidString
        let upload = try body(id: id, ["useAsDayCover": true, "caption": "Team offsite"])

        let first = try await post(rig, token: token, upload)
        XCTAssertEqual(first.status, 200)
        let before = files(under: tmp.appendingPathComponent("rig"))
        let sidecar = rig.root.appendingPathComponent(today).appendingPathComponent("\(id).json")
        let stamp = try XCTUnwrap(PhoneSyncFileStamp.of(sidecar))
        let manifest = try XCTUnwrap(PhoneSyncMediaDayCover.manifest(dayKey: today, directory: rig.covers))
        XCTAssertEqual(manifest.versions.count, 1)

        // Again, the same in lowercase, and with a different picture under the same identifier.
        rig.clock.now = t0.addingTimeInterval(90)
        for again in [upload, try body(id: id.lowercased(), ["useAsDayCover": true]), try body(id: id, image: try png(rgb: (200, 30, 30)), ["mimeType": "image/png", "dateKey": "2027-01-02"])] {
            let repeated = try await post(rig, token: token, again)
            XCTAssertEqual(repeated.status, 200)
            var expected = try object(first)
            expected["id"] = again["id"]
            XCTAssertEqual(try object(repeated) as NSDictionary, expected as NSDictionary)
        }
        XCTAssertEqual(files(under: tmp.appendingPathComponent("rig")), before, "no second photo, sidecar or cover")
        XCTAssertEqual(PhoneSyncFileStamp.of(sidecar), stamp, "the sidecar was not rewritten")
        XCTAssertEqual(PhoneSyncMediaDayCover.manifest(dayKey: today, directory: rig.covers), manifest)
        XCTAssertEqual(rig.box.coverChanges, [today], "the cover changed once")
    }

    // MARK: - 3. Refusals

    func testMediaNeedsAPairedIPhoneAndRefusesBrowsers() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let good = try body()

        let anonymous = try await post(rig, token: nil, good)
        XCTAssertEqual(anonymous.status, 401)
        XCTAssertEqual(anonymous.headers["WWW-Authenticate"], "Bearer")
        let stranger = try await post(rig, token: String(repeating: "a", count: 64), good)
        XCTAssertEqual(stranger.status, 401)
        let malformed = try await post(rig, token: "not-a-token", good)
        XCTAssertEqual(malformed.status, 401)

        // A web page sends `Origin`; Yap on iPhone never does. Even with a good token it is refused.
        var browser = try request("POST", "/v1/media", token: token, json: good)
        browser.headers["origin"] = "https://example.com"
        let refused = await rig.engine.respond(to: browser, connection: connection)
        XCTAssertEqual(refused.status, 403)

        let wrongMethod = try await get(rig, "/v1/media", token: token)
        XCTAssertEqual(wrongMethod.status, 405)
        XCTAssertEqual(wrongMethod.headers["Allow"], "POST")
        let nearby = await rig.engine.respond(
            to: try request("POST", "/v1/media/extra", token: token, json: good), connection: connection)
        XCTAssertEqual(nearby.status, 404)

        // An unpaired iPhone is told nothing and keeps nothing here.
        XCTAssertTrue(rig.engine.devices.unpair(deviceId: "IPHONE-1"))
        let revoked = try await post(rig, token: token, good)
        XCTAssertEqual(revoked.status, 401)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.root.path), "nothing was written")
    }

    func testMalformedUploadsAreRefusedAndNothingIsWritten() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let photo = try jpeg()
        let picture = try png()
        // GIF and WebP are images, but not ones this endpoint takes.
        let gif = Data("GIF89a".utf8) + Data(repeating: 0, count: 64)
        let webp = Data("RIFF".utf8) + Data([0x24, 0, 0, 0]) + Data("WEBPVP8 ".utf8) + Data(repeating: 0, count: 32)

        let cases: [(String, [String: Any?], Int)] = [
            ("traversal id", ["id": "../../../etc/passwd"], 400),
            ("short id", ["id": "abc"], 400),
            ("id with a path", ["id": "6F1C2B0A-3D4E-4F5A-8B6C-7D8E9F0A1B2C/.."], 400),
            ("missing id", ["id": nil], 400),
            ("unknown kind", ["kind": "screenshot"], 400),
            ("kind in another case", ["kind": "Whiteboard"], 400),
            ("unknown type", ["mimeType": "image/heic"], 400),
            ("no type", ["mimeType": nil], 400),
            ("no date", ["capturedAt": "yesterday"], 400),
            ("impossible day", ["dateKey": "2027-02-30"], 400),
            ("traversal day", ["dateKey": "../../../tmp"], 400),
            ("traversal meeting", ["meetingId": "../../Meetings"], 400),
            ("meeting with a slash", ["meetingId": "a/b"], 400),
            ("not Base64", ["imageBase64": "!!! not base64 !!!"], 400),
            ("empty image", ["imageBase64": ""], 400),
            ("no image", ["imageBase64": nil], 400),
            ("GIF bytes", ["imageBase64": gif.base64EncodedString()], 400),
            ("WebP bytes", ["imageBase64": webp.base64EncodedString()], 400),
            ("text", ["imageBase64": Data("just some text, not a picture".utf8).base64EncodedString()], 400),
            ("JPEG magic and nothing else", ["imageBase64": Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 0, 0, 0]).base64EncodedString()], 400),
            ("PNG magic and nothing else", ["imageBase64": Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0]).base64EncodedString()], 400),
            ("a PNG called a JPEG", ["imageBase64": picture.base64EncodedString()], 400),
            ("a JPEG called a PNG", ["mimeType": "image/png"], 400),
            // One byte over 6 MB, however it starts.
            ("oversized image", ["imageBase64": (picture + Data(repeating: 0, count: PhoneSyncMedia.maxImageBytes + 1 - picture.count)).base64EncodedString()], 413),
            ("oversized Base64", ["imageBase64": String(repeating: "A", count: PhoneSyncMedia.maxBase64Length + 4)], 413),
        ]
        for (name, changes, status) in cases {
            let response = try await post(rig, token: token, try body(image: photo, changes))
            XCTAssertEqual(response.status, status, name)
            XCTAssertNotNil(try object(response)["error"] as? String, name)
        }
        let notJSON = await rig.engine.respond(
            to: PhoneSyncHTTPRequest(
                method: "POST", path: "/v1/media", headers: ["authorization": "Bearer \(token)"], body: Data("{".utf8)),
            connection: connection)
        XCTAssertEqual(notJSON.status, 400)
        // A body that got past the socket's limit some other way is still turned away.
        let huge = await rig.engine.respond(
            to: PhoneSyncHTTPRequest(
                method: "POST", path: "/v1/media", headers: ["authorization": "Bearer \(token)"],
                body: Data(repeating: 0x20, count: PhoneSyncMedia.maxBodyBytes + 1)),
            connection: connection)
        XCTAssertEqual(huge.status, 413)

        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.root.path), "nothing was written")
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.covers.path))

        // Exactly 6 MB is taken.
        let largest = picture + Data(repeating: 0, count: PhoneSyncMedia.maxImageBytes - picture.count)
        let exact = try await upload(rig, token: token, try body(image: largest, ["mimeType": "image/png"]))
        XCTAssertTrue(exact.saved)
        XCTAssertEqual(try record(rig, day: today, id: exact.id).bytes, 6 * 1024 * 1024)
        XCTAssertEqual(PhoneSyncMedia.maxBase64Length, 8 * 1024 * 1024)
    }

    func testPhotosNeverFollowASymlinkOutOfTheirFolder() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let elsewhere = tmp.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)

        // The day's folder is a link to somewhere else.
        try FileManager.default.createDirectory(at: rig.root, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: rig.root.appendingPathComponent(today), withDestinationURL: elsewhere)
        let linkedDay = try await post(rig, token: token, try body())
        XCTAssertEqual(linkedDay.status, 500)
        XCTAssertEqual(files(under: elsewhere), [])

        // So is the Home covers folder: the photo is kept, but it is not made a cover there.
        try FileManager.default.createDirectory(at: rig.covers.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: rig.covers, withDestinationURL: elsewhere)
        let linkedCovers = try await upload(rig, token: token, try body(["kind": "dayCover", "dateKey": "2027-01-14"]))
        XCTAssertTrue(linkedCovers.saved)
        XCTAssertFalse(linkedCovers.dayCoverUpdated)
        XCTAssertNil(linkedCovers.artworkId)
        XCTAssertEqual(files(under: elsewhere), [])

        // And the whole SyncedMedia folder.
        let other = makeRig("linked-root")
        let otherToken = try await pair(other)
        try FileManager.default.createDirectory(at: other.root.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: other.root, withDestinationURL: elsewhere)
        let linkedRoot = try await post(other, token: otherToken, try body())
        XCTAssertEqual(linkedRoot.status, 500)
        XCTAssertEqual(files(under: elsewhere), [])

        // A link where the photo's own file would go is not written through.
        let third = makeRig("linked-file")
        let thirdToken = try await pair(third)
        let id = UUID().uuidString
        let victim = elsewhere.appendingPathComponent("victim.txt")
        try Data("untouched".utf8).write(to: victim)
        let day = third.root.appendingPathComponent(today, isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: day.appendingPathComponent("\(id).jpg"), withDestinationURL: victim)
        let linkedFile = try await post(third, token: thirdToken, try body(id: id))
        XCTAssertEqual(linkedFile.status, 500)
        XCTAssertEqual(try Data(contentsOf: victim), Data("untouched".utf8))
    }

    // MARK: - 4. The socket's size limit

    func testOnlyMediaMayBeLargerThanTwoMegabytes() {
        func result(_ path: String, length: Int) -> PhoneSyncHTTPAccumulator.Result {
            var accumulator = PhoneSyncHTTPAccumulator()
            return accumulator.append(Data("POST \(path) HTTP/1.1\r\nHost: x\r\nContent-Length: \(length)\r\n\r\n".utf8))
        }
        let twoMegabytes = PhoneSyncProtocol.maxBodyBytes
        XCTAssertEqual(twoMegabytes, 2 * 1024 * 1024, "every other endpoint keeps its limit")
        XCTAssertEqual(result("/v1/media", length: twoMegabytes + 1), .incomplete)
        XCTAssertEqual(result("/v1/media?retry=1", length: PhoneSyncMedia.maxBodyBytes), .incomplete)
        XCTAssertEqual(
            result("/v1/media", length: PhoneSyncMedia.maxBodyBytes + 1),
            .failure(status: 413, message: "Request body is larger than 10 MB"))
        for path in ["/v1/sync", "/v1/paste", "/v1/logs", "/v1/pair", "/v1/media/", "/v1/media/extra", "/v1/mediax", "/v1/vibes"] {
            XCTAssertEqual(
                result(path, length: twoMegabytes + 1),
                .failure(status: 413, message: "Request body is larger than 2 MB"), path)
        }
        XCTAssertEqual(PhoneSyncMedia.bodyLimit(forPath: "/v1/media"), 10 * 1024 * 1024)
        XCTAssertEqual(PhoneSyncMedia.bodyLimit(forPath: "/v1/sync"), twoMegabytes)
    }

    func testLoopbackUploadOfALargePhotoThenItsCover() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let server = YapPhoneSyncServer(
            engine: rig.engine, preferredPort: 0, advertise: false,
            addresses: { PhoneSyncNetwork.Addresses(lan: ["192.168.1.20"], tailscale: nil) })
        server.start()
        defer { server.stop() }
        var bound: UInt16?
        for _ in 0..<400 where bound == nil {
            if server.status.isRunning { bound = server.status.port }
            if bound == nil { try await Task.sleep(nanoseconds: 15_000_000) }
        }
        let port = try XCTUnwrap(bound, "server did not start: \(server.status)")

        func send(_ method: String, _ path: String, token: String?, body: Data? = nil) async throws -> (HTTPURLResponse, Data) {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
            request.httpMethod = method
            request.timeoutInterval = 20
            if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            if let body {
                request.httpBody = body
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            let session = URLSession(configuration: .ephemeral)
            defer { session.finishTasksAndInvalidate() }
            let (data, response) = try await session.data(for: request)
            return (try XCTUnwrap(response as? HTTPURLResponse), data)
        }

        // About 3 MB of picture is 4 MB of request: past the old limit, inside the new one.
        let photo = try image(.png, width: 1200, height: 900, noisy: true)
        XCTAssertGreaterThan(photo.count, 2_500_000)
        let payload = try JSONSerialization.data(withJSONObject: try body(image: photo, [
            "kind": "dayCover", "mimeType": "image/png", "caption": "Sunset from the roof",
        ]))
        XCTAssertGreaterThan(payload.count, PhoneSyncProtocol.maxBodyBytes)

        let (unauthorized, _) = try await send("POST", "/v1/media", token: nil, body: payload)
        XCTAssertEqual(unauthorized.statusCode, 401)
        let (response, data) = try await send("POST", "/v1/media", token: token, body: payload)
        XCTAssertEqual(response.statusCode, 200, String(decoding: data, as: UTF8.self))
        XCTAssertEqual(response.value(forHTTPHeaderField: "Cache-Control"), "no-store")
        let reply = try JSONDecoder().decode(PhoneSyncMediaResponse.self, from: data)
        XCTAssertTrue(reply.saved)
        XCTAssertTrue(reply.dayCoverUpdated)
        XCTAssertEqual(reply.attachedTo, "dayCover")

        // The same photo, straight back as the day's album art: small enough for a phone.
        let artworkId = try XCTUnwrap(reply.artworkId)
        let (art, bytes) = try await send("GET", "/v1/artwork/\(artworkId)", token: token)
        XCTAssertEqual(art.statusCode, 200)
        XCTAssertEqual(art.value(forHTTPHeaderField: "ETag"), "\"\(try XCTUnwrap(reply.artworkEtag))\"")
        XCTAssertEqual(art.value(forHTTPHeaderField: "Content-Type"), "image/jpeg")
        XCTAssertLessThanOrEqual(bytes.count, PhoneSyncArtwork.maxBytes)
        let size = try pixelSize(bytes)
        XCTAssertLessThanOrEqual(size.width, PhoneSyncArtwork.maxPixels)
        XCTAssertEqual(size.width * 3, size.height * 4, "still the photo's own shape")
    }

    // MARK: - 5. The Ambient Vault

    func testNothingAboutAnAmbientPhotoIsKeptWhileTheVaultIsLocked() async throws {
        // Until the app says what the vault is doing, it is taken to be locked.
        XCTAssertTrue(PhoneSyncMediaEnvironment().ambientVaultLocked)

        let rig = makeRig()
        let token = try await pair(rig)
        rig.box.media.ambientVaultLocked = true
        try writeSession(id: "ambient-1", startedSecondsAgo: 1500, duration: 1400, isAmbient: true, in: rig.meetings)
        let meetingsBefore = files(under: rig.meetings)

        let secret = "Acquisition offer is forty million"
        let log = try await capturingLog {
            for changes: [String: Any?] in [
                ["kind": "ambientPhoto", "caption": secret, "ocrText": secret],
                ["kind": "whiteboard", "ocrText": secret],
                ["kind": "slide", "meetingId": "ambient-1", "caption": secret],
                // Asking for a cover does not get an Ambient photo past the vault.
                ["kind": "ambientPhoto", "useAsDayCover": true, "caption": secret],
            ] {
                let id = UUID().uuidString
                let response = try await post(rig, token: token, try body(id: id, changes))
                XCTAssertEqual(response.status, 200)
                XCTAssertEqual(
                    String(decoding: response.body, as: UTF8.self),
                    #"{"dayCoverUpdated":false,"id":"\#(id)","reason":"vaultLocked","saved":false}"#)
            }
        }
        // Fail closed: no photo, no sidecar, no cover, nothing in the session, nothing in the log.
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.root.appendingPathComponent(today).path))
        XCTAssertEqual(files(under: rig.root), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.covers.path))
        XCTAssertEqual(files(under: rig.meetings), meetingsBefore)
        XCTAssertEqual(rig.box.coverChanges, [])
        XCTAssertFalse(log.contains(secret))
        XCTAssertEqual(log.components(separatedBy: "phone sync: visual media declined (vaultLocked) kind=").count - 1, 4)

        // A meeting is not Ambient, and a day cover is a picture the user chose for a day. Neither
        // is kept in the vault, so both still arrive.
        try writeSession(id: "review-1", startedSecondsAgo: 600, isAmbient: false, in: rig.meetings)
        let meeting = try await upload(rig, token: token, try body(["kind": "whiteboard"]))
        XCTAssertEqual(meeting.attachedTo, "meeting")
        XCTAssertEqual(meeting.sessionId, "review-1")
        XCTAssertTrue(meeting.saved)
        let cover = try await upload(rig, token: token, try body(["kind": "dayCover"]))
        XCTAssertEqual(cover.attachedTo, "dayCover")
        XCTAssertTrue(cover.saved)
        XCTAssertTrue(cover.dayCoverUpdated)

        // The vault opens: the same Ambient photo is now kept.
        rig.box.media.ambientVaultLocked = false
        let later = try await upload(rig, token: token, try body(["kind": "ambientPhoto", "capturedAt": iso(t0.addingTimeInterval(-900))]))
        XCTAssertTrue(later.saved)
        XCTAssertEqual(later.attachedTo, "ambient")
        XCTAssertEqual(later.sessionId, "ambient-1")
    }

    func testASealedSessionTakesNoPhotoEvenWithTheVaultSwitchedOff() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        // Sealed while the vault was on. The vault has since been switched off.
        let sealed = try writeSession(id: "ambient-sealed", startedSecondsAgo: 1500, duration: 1400, isAmbient: true, in: rig.meetings)
        try seal(sealed)
        let bare = rig.meetings.appendingPathComponent("envelope-only", isDirectory: true)
        try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
        try seal(bare)
        let before = files(under: rig.meetings)

        for changes: [String: Any?] in [
            ["meetingId": "ambient-sealed", "caption": "private"],
            ["meetingId": "envelope-only", "ocrText": "private"],
            // Not named, but taken while the sealed moment was being recorded.
            ["kind": "ambientPhoto", "capturedAt": iso(t0.addingTimeInterval(-600))],
        ] {
            let reply = try await upload(rig, token: token, try body(changes))
            XCTAssertFalse(reply.saved)
            XCTAssertEqual(reply.reason, "vaultLocked")
            XCTAssertNil(reply.attachedTo)
            XCTAssertNil(reply.sessionId)
        }
        XCTAssertEqual(files(under: rig.root), [])
        XCTAssertEqual(files(under: rig.meetings), before, "nothing was written into a sealed folder")

        // An open Ambient moment at the same time is used instead of the sealed one.
        try writeSession(id: "ambient-open", startedSecondsAgo: 900, duration: 800, isAmbient: true, in: rig.meetings)
        let open = try await upload(rig, token: token, try body(["kind": "ambientPhoto", "capturedAt": iso(t0.addingTimeInterval(-600))]))
        XCTAssertTrue(open.saved)
        XCTAssertEqual(open.sessionId, "ambient-open")
    }

    // MARK: - 6. The log

    func testTheLogSaysHowMuchWasKeptAndNeverWhatItSaid() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let caption = "Layoffs planned for the Bangalore office"
        let text = String(repeating: "Confidential salary bands ", count: 10) + "end of board."
        let photo = try jpeg()
        let id = UUID().uuidString

        let log = try await capturingLog {
            _ = try await upload(rig, token: token, try body(id: id, image: photo, ["caption": caption, "ocrText": text]))
            _ = try await upload(rig, token: token, try body(image: photo, ["kind": "dayCover", "caption": caption]))
            _ = try await upload(rig, token: token, try body(id: id, image: photo, ["caption": caption, "ocrText": text]))
        }
        XCTAssertTrue(
            log.contains("phone sync: saved visual media kind=whiteboard bytes=\(photo.count) ocr_chars=\(text.count) day_cover=false"),
            log)
        XCTAssertTrue(log.contains("phone sync: saved visual media kind=dayCover bytes=\(photo.count) ocr_chars=0 day_cover=true"), log)
        XCTAssertTrue(log.contains("phone sync: visual media already saved kind=whiteboard"), log)
        for leaked in [caption, "Layoffs", "Bangalore", "Confidential", "salary", id, id.lowercased(), "IPHONE-1"] {
            XCTAssertFalse(log.contains(leaked), leaked)
        }
    }

    // MARK: - 7. Quick Catch-Up

    func testCatchUpFoldsInARecentWhiteboardAndLeavesOutOldOnes() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        let board = "Q3 goals: ship iPhone sync, cut cold start to 2 seconds, hire a designer"
        let photos: [(kind: String, minutesAgo: Double, caption: String?, text: String?)] = [
            ("whiteboard", 2, "Roadmap board", board),
            ("slide", 8, nil, "Revenue grew 40% quarter over quarter"),
            ("ambientPhoto", 12, "Lunch menu at the offsite", nil),
            ("whiteboard", 20, nil, "An old board from the morning standup"),
            // A day cover is a picture, and a photo with no words says nothing.
            ("dayCover", 1, "Sunset", nil),
            ("ambientPhoto", 1, nil, nil),
        ]
        for photo in photos {
            var changes: [String: Any?] = [
                "kind": photo.kind, "capturedAt": iso(t0.addingTimeInterval(-photo.minutesAgo * 60)),
            ]
            if let caption = photo.caption { changes.updateValue(caption, forKey: "caption") }
            if let text = photo.text { changes.updateValue(text, forKey: "ocrText") }
            let reply = try await upload(rig, token: token, try body(changes))
            XCTAssertTrue(reply.saved)
        }

        func collect(_ window: QuickRecapWindow, media: Bool = true, vault: Bool = false) -> QuickRecapActivitySnapshot {
            QuickRecapCollector.collect(
                window: window, now: t0, meetingsRoot: rig.meetings, ambientVaultEnabled: vault,
                syncedMediaRoot: media ? rig.root : nil)
        }

        // Five minutes: the whiteboard from two minutes ago, with its caption and what was on it.
        let five = collect(.five)
        XCTAssertEqual(five.turns.count, 1)
        let turn = try XCTUnwrap(five.turns.first)
        XCTAssertEqual(turn.speakerLabel, "[Whiteboard]")
        XCTAssertEqual(turn.text, "Roadmap board — \(board)")
        XCTAssertEqual(turn.timestamp, t0.addingTimeInterval(-120))
        XCTAssertTrue(turn.isSyncedMedia)
        XCTAssertTrue(turn.isAmbient)
        XCTAssertEqual(five.sourceKind, .ambient)
        XCTAssertEqual(five.speakerCount, 0, "a photo is nobody speaking")
        XCTAssertFalse(five.turns.contains { $0.text.contains("old board") })

        // Ten and fifteen reach further back. Twenty minutes ago is never in a catch-up.
        XCTAssertEqual(collect(.ten).turns.map(\.speakerLabel), ["[Slide]", "[Whiteboard]"])
        let fifteen = collect(.fifteen)
        XCTAssertEqual(fifteen.turns.map(\.speakerLabel), ["[Photo]", "[Slide]", "[Whiteboard]"])
        XCTAssertEqual(fifteen.turns.map(\.text), ["Lunch menu at the offsite", "Revenue grew 40% quarter over quarter", "Roadmap board — \(board)"])
        XCTAssertFalse(fifteen.turns.contains { $0.text.contains("old board") || $0.text.contains("Sunset") })

        // The summary gets it: in what the local model reads, and in the instant fallback.
        let excerpt = QuickRecapSummarizer.buildTranscriptExcerpt(turns: five.turns)
        XCTAssertTrue(excerpt.contains("[Whiteboard]: Roadmap board — Q3 goals: ship iPhone sync"), excerpt)
        let summarizer = QuickRecapSummarizer(llmComplete: { _, _, _ in nil })
        guard case .ready(let summary) = await summarizer.summarize(five, now: t0).state else {
            return XCTFail("a whiteboard alone is something to catch up on")
        }
        XCTAssertEqual(summary.bullets.count, 1)
        XCTAssertTrue(summary.bullets[0].hasPrefix("[Whiteboard]: Roadmap board — Q3 goals"), summary.bullets[0])
        // A new photo is a new catch-up, not the cached one.
        XCTAssertNotEqual(five.cacheKey, collect(.ten).cacheKey)

        // Not asked for, nothing is read. With the Ambient Vault on, Ambient photos stay out.
        XCTAssertEqual(collect(.fifteen, media: false).turns, [])
        XCTAssertEqual(collect(.fifteen, vault: true).turns, [])
        let locked = QuickRecapCollector.collect(
            window: .fifteen, now: t0,
            liveAmbient: LiveAmbientRecapInput(isEnabled: true, isVaultLocked: true, hasActiveLockedEpisode: false, activeDocument: nil),
            meetingsRoot: rig.meetings, syncedMediaRoot: rig.root)
        XCTAssertEqual(locked.turns, [])
    }

    func testCatchUpPutsAMeetingsWhiteboardAmongItsTurns() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        // A meeting that started four minutes ago and is over; Pooja spoke at its start.
        try writeSession(id: "review-1", startedSecondsAgo: 240, duration: 200, isAmbient: false, in: rig.meetings)
        let board = try await upload(rig, token: token, try body(["ocrText": "Decision: launch on Friday", "capturedAt": iso(t0.addingTimeInterval(-100))]))
        XCTAssertEqual(board.sessionId, "review-1")

        let snapshot = QuickRecapCollector.collect(window: .five, now: t0, meetingsRoot: rig.meetings, syncedMediaRoot: rig.root)
        XCTAssertEqual(snapshot.turns.map(\.speakerLabel), ["Pooja", "[Whiteboard]"])
        XCTAssertEqual(snapshot.turns[1].text, "Decision: launch on Friday")
        XCTAssertEqual(snapshot.turns[1].sessionId, "review-1")
        XCTAssertFalse(snapshot.turns[1].isAmbient)
        XCTAssertEqual(snapshot.sourceKind, .recentMeeting)
        XCTAssertEqual(snapshot.speakerCount, 1, "the whiteboard is not a second speaker")
        // "Open in Yap" still goes to what was said, not to the photo.
        XCTAssertEqual(snapshot.primarySessionId, "review-1")
        XCTAssertEqual(snapshot.primarySessionJumpSeconds, 0)
        XCTAssertEqual(snapshot.subtitle.components(separatedBy: " · ").prefix(2), ["Recent Meeting", "2 turns"])

        // A meeting's whiteboard is not Ambient, so the vault does not hide it.
        let vaultOn = QuickRecapCollector.collect(
            window: .five, now: t0, meetingsRoot: rig.meetings, ambientVaultEnabled: true, syncedMediaRoot: rig.root)
        XCTAssertEqual(vaultOn.turns.map(\.speakerLabel), ["Pooja", "[Whiteboard]"])

        // An Ambient moment's photo goes with it when the moment is sealed later.
        let ambient = try writeSession(id: "ambient-1", startedSecondsAgo: 3000, duration: 600, isAmbient: true, in: rig.meetings)
        let photo = try await upload(rig, token: token, try body([
            "kind": "ambientPhoto", "meetingId": "ambient-1", "caption": "Whiteboard in the cafe",
            "capturedAt": iso(t0.addingTimeInterval(-60)),
        ]))
        XCTAssertEqual(photo.sessionId, "ambient-1")
        let open = QuickRecapCollector.collect(window: .five, now: t0, meetingsRoot: rig.meetings, syncedMediaRoot: rig.root)
        XCTAssertEqual(open.turns.map(\.speakerLabel), ["Pooja", "[Whiteboard]", "[Photo]"])
        XCTAssertEqual(open.sourceKind, .mixed)
        try seal(ambient)
        let sealed = QuickRecapCollector.collect(window: .five, now: t0, meetingsRoot: rig.meetings, syncedMediaRoot: rig.root)
        XCTAssertEqual(sealed.turns.map(\.speakerLabel), ["Pooja", "[Whiteboard]"])

        // A long slide is clipped, so one photo cannot crowd out the conversation.
        let wall = String(repeating: "lorem ipsum dolor sit amet ", count: 200)
        _ = try await upload(rig, token: token, try body(["kind": "slide", "ocrText": wall, "capturedAt": iso(t0.addingTimeInterval(-30))]))
        let clipped = QuickRecapCollector.collect(window: .five, now: t0, meetingsRoot: rig.meetings, syncedMediaRoot: rig.root)
        let slide = try XCTUnwrap(clipped.turns.last)
        XCTAssertEqual(slide.speakerLabel, "[Slide]")
        XCTAssertLessThanOrEqual(slide.text.count, PhoneSyncMedia.recapTextLength + 1)
        XCTAssertTrue(slide.text.hasSuffix("…"))
    }

    // MARK: - 8. Real-photo day covers

    func testADayCoverPhotoIsServedByVibesAndArtworkWithItsColours() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        // Before the photo: nothing happened today, so Vibes lists no day at all.
        let empty = try await vibes(rig, token: token)
        XCTAssertEqual(empty.days, [])

        let photo = try jpeg(rgb: (30, 70, 210), width: 2000, height: 1000)
        let id = UUID().uuidString
        let reply = try await upload(rig, token: token, try body(id: id, image: photo, [
            "kind": "dayCover", "dateKey": today, "caption": "Monsoon over  the\nlake",
        ]))
        XCTAssertTrue(reply.saved)
        XCTAssertEqual(reply.attachedTo, "dayCover")
        XCTAssertNil(reply.sessionId)
        XCTAssertTrue(reply.dayCoverUpdated)
        XCTAssertTrue(isArtworkID(reply.artworkId))
        XCTAssertTrue(isArtworkID(reply.artworkEtag))
        XCTAssertNotEqual(reply.artworkId, reply.artworkEtag)
        XCTAssertEqual(rig.box.coverChanges, [today])

        // The original is kept as it came. The cover is a PNG of it, no larger than a cover needs.
        XCTAssertEqual(try Data(contentsOf: rig.root.appendingPathComponent(today).appendingPathComponent("\(id).jpg")), photo)
        let saved = try record(rig, day: today, id: id)
        XCTAssertEqual(saved.attachedTo, "dayCover")
        XCTAssertTrue(saved.useAsDayCover)
        let coverName = try XCTUnwrap(saved.dayCoverFileName)
        XCTAssertEqual(coverName, "home-\(today)-photo-\(id.lowercased().replacingOccurrences(of: "-", with: "")).png")
        let coverURL = rig.covers.appendingPathComponent(coverName)
        let cover = try Data(contentsOf: coverURL)
        XCTAssertEqual(PhoneSyncArtwork.format(of: cover), .png)
        XCTAssertEqual(try pixelSize(cover).width, 1280)
        XCTAssertEqual(try pixelSize(cover).height, 640)
        XCTAssertEqual(try permissions(coverURL), 0o600)

        // The Mac's own Home and History read it as the day's cover, colours and all.
        let home = try XCTUnwrap(HomeDayCoverEvolution.cachedCover(forDayKey: today, directory: rig.covers))
        XCTAssertEqual(home.url.lastPathComponent, coverName)
        XCTAssertEqual(home.entry.captionLine, "Monsoon over the lake")
        XCTAssertEqual(home.entry.reason, "Photo from iPhone")
        XCTAssertTrue(PhoneSyncMediaDayCover.isPhoto(home.entry))
        XCTAssertTrue(PhoneSyncMediaDayCover.currentIsPhoto(dayKey: today, directory: rig.covers))
        let palette = try XCTUnwrap(CoverColorPalette.loadOrExtract(forImageAt: coverURL))
        XCTAssertEqual(
            palette,
            try JSONDecoder().decode(CoverColorPalette.self, from: try Data(contentsOf: CoverColorPalette.sidecarURL(for: coverURL))))
        XCTAssertGreaterThan(palette.dominant.b, palette.dominant.r + 0.2, "a blue photo has a blue palette")
        XCTAssertGreaterThan(palette.dominant.b, palette.dominant.g)

        // GET /v1/vibes: the day is there because of the photo, and the photo is its album art.
        let manifest = try await vibes(rig, token: token)
        XCTAssertEqual(manifest.days.map(\.date), [today])
        let day = manifest.days[0]
        XCTAssertEqual(day.artworkId, reply.artworkId)
        XCTAssertEqual(day.artworkEtag, reply.artworkEtag)
        XCTAssertEqual(day.artworkSource, "home")
        XCTAssertEqual(day.caption, "Monsoon over the lake")
        XCTAssertEqual(day.palette, PhoneSyncVibePalette(palette))
        XCTAssertEqual(day.palette?.dominant.hex, palette.dominant.hex)
        XCTAssertEqual(day.dictationCount, 0)
        XCTAssertEqual(day.meetingCount, 0)
        XCTAssertEqual(manifest.trends.last7Days.activeDays, 0, "a cover is not activity")

        // GET /v1/artwork/<id>: the photo, under the validator both replies gave.
        let artworkId = try XCTUnwrap(reply.artworkId)
        let etag = try XCTUnwrap(reply.artworkEtag)
        let art = try await get(rig, "/v1/artwork/\(artworkId)", token: token)
        XCTAssertEqual(art.status, 200)
        XCTAssertEqual(art.headers, ["ETag": "\"\(etag)\""])
        XCTAssertEqual(art.cacheControl, "private, max-age=3600")
        XCTAssertEqual(art.contentType, "image/png")
        XCTAssertEqual(art.body, cover)
        let served = try XCTUnwrap(CoverColorPalette.extract(fromPNGData: art.body))
        XCTAssertEqual(served.dominant.hex, palette.dominant.hex)
        let cached = try await get(rig, "/v1/artwork/\(artworkId)", token: token, headers: ["if-none-match": "\"\(etag)\""])
        XCTAssertEqual(cached.status, 304)
        XCTAssertEqual(cached.body, Data())
        XCTAssertEqual(cached.headers, ["ETag": "\"\(etag)\""])
        let stale = try await get(rig, "/v1/artwork/\(artworkId)", token: token, headers: ["if-none-match": "\"0000\""])
        XCTAssertEqual(stale.status, 200)
        let anonymous = try await get(rig, "/v1/artwork/\(artworkId)", token: nil)
        XCTAssertEqual(anonymous.status, 401)

        // Sent again, it still names the cover the day shows.
        let again = try await upload(rig, token: token, try body(id: id, image: photo, ["kind": "dayCover", "dateKey": today]))
        XCTAssertEqual(again, reply)
    }

    func testAPhotoReplacesAPaintedCoverAndANewerPhotoReplacesIt() async throws {
        let rig = makeRig()
        let token = try await pair(rig)
        // The day already has a cover Yap painted, version 1.
        var painted = HomeDayCoverManifest(dayKey: today, aesthetic: .neonRain)
        let paintedURL = HomeDayCoverEvolution.versionImageURL(dayKey: today, version: 1, directory: rig.covers)
        try FileManager.default.createDirectory(at: rig.covers, withIntermediateDirectories: true)
        try png(rgb: (20, 160, 60)).write(to: paintedURL)
        HomeDayCoverEvolution.recordVersion(
            version: 1, fileName: paintedURL.lastPathComponent, aesthetic: .neonRain, wordsToday: 1200, hour: 9,
            reason: "Passed 1,000 words", captionLine: "1,200 words today.", automatic: true, now: t0.addingTimeInterval(-3600),
            in: &painted)
        HomeDayCoverEvolution.saveManifest(painted, directory: rig.covers)
        let before = try await vibes(rig, token: token)
        XCTAssertEqual(before.days, [], "no activity yet, so the painted cover alone lists no day")

        // A whiteboard that is also to be the day's cover: both things happen.
        let red = try await upload(rig, token: token, try body(image: try png(rgb: (210, 40, 30)), [
            "useAsDayCover": true, "mimeType": "image/png", "ocrText": "Launch plan",
        ]))
        XCTAssertEqual(red.attachedTo, "ambient")
        XCTAssertTrue(red.dayCoverUpdated)
        var manifest = try XCTUnwrap(PhoneSyncMediaDayCover.manifest(dayKey: today, directory: rig.covers))
        XCTAssertEqual(manifest.versions.map(\.version), [1, 2])
        XCTAssertEqual(manifest.activeVersion, 2)
        XCTAssertEqual(manifest.versions[0], painted.versions[0], "the painted cover is still there to go back to")
        XCTAssertEqual(manifest.versions[1].captionLine, "A photo from your iPhone.")
        XCTAssertEqual(manifest.versions[1].daypart, .afternoon, "13:28 in India")
        XCTAssertEqual(manifest.versions[1].wordsThen, 1200)
        // What paces Yap's own covers is left as it was.
        XCTAssertEqual(manifest.aesthetic, .neonRain)
        XCTAssertEqual(manifest.lastWordCount, painted.lastWordCount)
        XCTAssertEqual(manifest.lastMilestoneReached, painted.lastMilestoneReached)
        XCTAssertEqual(manifest.lastRunAt, painted.lastRunAt)
        XCTAssertEqual(manifest.automaticRendersToday, 1)

        var listed = try await vibes(rig, token: token)
        var day = try XCTUnwrap(listed.days.first)
        XCTAssertEqual(day.artworkId, red.artworkId)
        XCTAssertEqual(day.artworkEtag, red.artworkEtag)
        let redPalette = try XCTUnwrap(day.palette)
        XCTAssertGreaterThan(redPalette.dominant.r, redPalette.dominant.b + 0.2)

        // A second photo takes over: same artwork id for the day, a new validator, new colours.
        rig.clock.now = t0.addingTimeInterval(600)
        let blue = try await upload(rig, token: token, try body(image: try jpeg(rgb: (30, 60, 220)), [
            "kind": "dayCover", "capturedAt": iso(t0.addingTimeInterval(500)),
        ]))
        XCTAssertEqual(blue.artworkId, red.artworkId)
        XCTAssertNotEqual(blue.artworkEtag, red.artworkEtag)
        listed = try await vibes(rig, token: token)
        day = try XCTUnwrap(listed.days.first)
        XCTAssertEqual(day.artworkEtag, blue.artworkEtag)
        XCTAssertGreaterThan(try XCTUnwrap(day.palette).dominant.b, try XCTUnwrap(day.palette).dominant.r + 0.2)
        let old = try await get(
            rig, "/v1/artwork/\(try XCTUnwrap(red.artworkId))", token: token,
            headers: ["if-none-match": "\"\(try XCTUnwrap(red.artworkEtag))\""])
        XCTAssertEqual(old.status, 200, "the iPhone's copy of the first photo is out of date")
        XCTAssertEqual(old.headers["ETag"], "\"\(try XCTUnwrap(blue.artworkEtag))\"")
        XCTAssertEqual(rig.box.coverChanges, [today, today])

        // The first photo sent again is already kept. It no longer names the day's artwork.
        manifest = try XCTUnwrap(PhoneSyncMediaDayCover.manifest(dayKey: today, directory: rig.covers))
        XCTAssertEqual(manifest.versions.map(\.version), [1, 2, 3])
        let replay = try await upload(rig, token: token, try body(id: red.id, image: try png(rgb: (210, 40, 30)), ["useAsDayCover": true, "mimeType": "image/png"]))
        XCTAssertTrue(replay.saved)
        XCTAssertTrue(replay.dayCoverUpdated)
        XCTAssertNil(replay.artworkId)
        XCTAssertNil(replay.artworkEtag)
        XCTAssertEqual(PhoneSyncMediaDayCover.manifest(dayKey: today, directory: rig.covers), manifest)

        // The user goes back to the painted cover on the Mac: Vibes follows.
        manifest.activeVersion = 1
        HomeDayCoverEvolution.saveManifest(manifest, directory: rig.covers)
        XCTAssertFalse(PhoneSyncMediaDayCover.currentIsPhoto(dayKey: today, directory: rig.covers))
        listed = try await vibes(rig, token: token)
        XCTAssertEqual(listed.days, [], "a painted cover alone lists no day")

        // Only six versions are kept. A photo that falls off the end takes its files with it.
        manifest.activeVersion = 3
        HomeDayCoverEvolution.saveManifest(manifest, directory: rig.covers)
        let firstPhoto = rig.covers.appendingPathComponent(manifest.versions[1].fileName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: firstPhoto.path))
        for index in 0..<5 {
            _ = try await upload(rig, token: token, try body(image: try jpeg(rgb: (UInt8(40 * index), 200, 90)), ["kind": "dayCover"]))
        }
        manifest = try XCTUnwrap(PhoneSyncMediaDayCover.manifest(dayKey: today, directory: rig.covers))
        XCTAssertEqual(manifest.versions.map(\.version), [3, 4, 5, 6, 7, 8])
        XCTAssertEqual(manifest.activeVersion, 8)
        XCTAssertFalse(FileManager.default.fileExists(atPath: firstPhoto.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: CoverColorPalette.sidecarURL(for: firstPhoto).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paintedURL.path), "a painted cover's file is Yap's to manage")
        for version in manifest.versions {
            XCTAssertTrue(FileManager.default.fileExists(atPath: rig.covers.appendingPathComponent(version.fileName).path))
        }
    }
}
