import XCTest
import Network
@testable import YapCore

/// Model tiers, paste-into-Mac, and Live Activity redaction.
final class YapPhase2Tests: XCTestCase {

    // MARK: - Helpers

    private func makeStore() -> (YapSharedStore, () -> Void) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("YapPhase2Tests-\(UUID().uuidString)", isDirectory: true)
        let suiteName = "com.yap.tests.phase2.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let store = YapSharedStore(
            customContainerURL: tempDir,
            customDefaults: defaults,
            enableDarwinNotifications: false
        )
        return (store, {
            try? FileManager.default.removeItem(at: tempDir)
            defaults.removePersistentDomain(forName: suiteName)
        })
    }

    private func jsonObject(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private let mb = YapByteSize.megabyte
    private let gb = YapByteSize.gigabyte
    private let dictationId = UUID(uuidString: "AAAAAAAA-1111-4111-8111-111111111111")!

    /// Answers each address from a script and records what was sent where.
    private final class ScriptedTransport: YapSyncTransport, @unchecked Sendable {
        struct Call {
            var request: YapHTTPRequest
            var endpoint: YapSyncEndpoint
            var timeout: TimeInterval
            var connectTimeout: TimeInterval
        }

        private let lock = NSLock()
        private var recorded: [Call] = []
        private let script: @Sendable (YapSyncEndpoint) throws -> YapHTTPResponse

        init(script: @escaping @Sendable (YapSyncEndpoint) throws -> YapHTTPResponse) {
            self.script = script
        }

        var calls: [Call] {
            lock.lock()
            defer { lock.unlock() }
            return recorded
        }

        func send(_ request: YapHTTPRequest, to endpoint: YapSyncEndpoint, timeout: TimeInterval) async throws -> YapHTTPResponse {
            try await send(request, to: endpoint, timeout: timeout, connectTimeout: timeout)
        }

        func send(
            _ request: YapHTTPRequest,
            to endpoint: YapSyncEndpoint,
            timeout: TimeInterval,
            connectTimeout: TimeInterval
        ) async throws -> YapHTTPResponse {
            record(Call(request: request, endpoint: endpoint, timeout: timeout, connectTimeout: connectTimeout))
            return try script(endpoint)
        }

        private func record(_ call: Call) {
            lock.lock()
            recorded.append(call)
            lock.unlock()
        }
    }

    private func pasteRequest() -> YapMacPasteRequest {
        YapMacPasteRequest(
            id: dictationId,
            text: "Ship it at four.",
            rawText: "um ship it at four",
            source: .actionButton,
            deviceName: "iPhone"
        )
    }

    // MARK: - Model Tiers: Recommendation

    func testTierRecommendationFollowsMemoryAndFreeSpace() {
        // Under 6 GB of memory is always Core, however much space there is.
        XCTAssertEqual(YapModelTier.recommendTier(ramGB: 4, freeGB: 200), .core)
        XCTAssertEqual(YapModelTier.recommendTier(ramGB: 5.9, freeGB: 50), .core)
        // Under 2 GB free is always Core, however much memory there is.
        XCTAssertEqual(YapModelTier.recommendTier(ramGB: 12, freeGB: 1.9), .core)
        XCTAssertEqual(YapModelTier.recommendTier(ramGB: 8, freeGB: 0), .core)

        // 6–7 GB of memory with room: Smart.
        XCTAssertEqual(YapModelTier.recommendTier(ramGB: 6, freeGB: 2), .smart)
        XCTAssertEqual(YapModelTier.recommendTier(ramGB: 6, freeGB: 100), .smart)
        XCTAssertEqual(YapModelTier.recommendTier(ramGB: 7.9, freeGB: 100), .smart)

        // 8 GB and up needs 3 GB free for Studio; with less it stays on Smart.
        XCTAssertEqual(YapModelTier.recommendTier(ramGB: 8, freeGB: 2.9), .smart)
        XCTAssertEqual(YapModelTier.recommendTier(ramGB: 8, freeGB: 3), .studio)
        XCTAssertEqual(YapModelTier.recommendTier(ramGB: 12, freeGB: 64), .studio)
    }

    func testNominalMemoryRoundsReportedBytesUpToTheSoldSize() {
        func gib(_ value: Double) -> UInt64 { UInt64(value * Double(YapByteSize.gibibyte)) }
        XCTAssertEqual(YapModelTier.nominalRAMGB(physicalMemoryBytes: gib(3.7)), 4)
        XCTAssertEqual(YapModelTier.nominalRAMGB(physicalMemoryBytes: gib(5.6)), 6)
        XCTAssertEqual(YapModelTier.nominalRAMGB(physicalMemoryBytes: gib(7.5)), 8)
        XCTAssertEqual(YapModelTier.nominalRAMGB(physicalMemoryBytes: gib(8)), 8)
        XCTAssertEqual(YapModelTier.nominalRAMGB(physicalMemoryBytes: gib(11.3)), 12)
        XCTAssertEqual(YapModelTier.nominalRAMGB(physicalMemoryBytes: gib(64)), 64)
        // A wide gap is not rounded up: 4.5 GiB is not a 6 GB phone.
        XCTAssertEqual(YapModelTier.nominalRAMGB(physicalMemoryBytes: gib(4.5)), 4)
    }

    func testRecommendationFromRawDeviceReadings() {
        let sixGBPhone = YapModelRecommendation(
            physicalMemoryBytes: UInt64(5.6 * Double(YapByteSize.gibibyte)),
            freeBytes: 41 * gb
        )
        XCTAssertEqual(sixGBPhone.tier, .smart)
        XCTAssertEqual(sixGBPhone.ramGB, 6)
        XCTAssertEqual(sixGBPhone.caption, "Recommended for this iPhone: Smart · 6 GB memory, 41 GB free")

        let fullPhone = YapModelRecommendation(physicalMemoryBytes: UInt64(8 * gb), freeBytes: 900 * mb)
        XCTAssertEqual(fullPhone.tier, .core)
        XCTAssertEqual(fullPhone.reason, "storage is nearly full")

        let proPhone = YapModelRecommendation(ramGB: 12, freeGB: 80)
        XCTAssertEqual(proPhone.tier, .studio)

        // A negative reading (the volume query failed) is treated as no space at all.
        XCTAssertEqual(YapModelRecommendation(physicalMemoryBytes: UInt64(12 * gb), freeBytes: -1).tier, .core)
    }

    func testTiersAreCumulativeAndSizedAsDocumented() {
        XCTAssertEqual(YapModelTier.allCases.map(\.displayName), ["Core", "Smart", "Studio"])
        XCTAssertTrue(YapModelTier.core < .smart && YapModelTier.smart < .studio)

        XCTAssertEqual(YapModelTier.core.components, [])
        XCTAssertEqual(YapModelTier.smart.components, [.parakeet])
        XCTAssertEqual(Set(YapModelTier.studio.components), Set(YapModelComponent.allCases))
        XCTAssertEqual(YapModelTier.core.componentsAbove, YapModelComponent.allCases)
        XCTAssertEqual(YapModelTier.studio.componentsAbove, [])

        XCTAssertEqual(YapModelTier.core.approxBytes, 0)
        // Sizes follow what FluidAudio 0.18.7 really caches, not a round marketing number.
        XCTAssertEqual(YapModelTier.smart.approxBytes, 500 * mb)
        XCTAssertEqual(YapModelTier.studio.approxBytes, 520 * mb)
        XCTAssertEqual(YapModelTier.core.sizeLabel, "No download")
        XCTAssertEqual(YapModelTier.smart.sizeLabel, "About 500 MB")
        XCTAssertEqual(YapModelTier.studio.sizeLabel, "About 520 MB")

        XCTAssertEqual(YapModelTier.core.speechEngine, .appleOnDevice)
        XCTAssertEqual(YapModelTier.smart.speechEngine, .parakeetLocal)
        XCTAssertEqual(YapModelTier.studio.speechEngine, .parakeetLocal)
    }

    func testTierPlanCountsOnlyWhatIsMissing() {
        // Nothing on disk: Smart needs the whole Parakeet pack.
        let fresh = YapModelTierPlan(tier: .smart, installedBytes: [:], installed: [], freeBytes: 10 * gb)
        XCTAssertEqual(fresh.missing, [.parakeet])
        XCTAssertEqual(fresh.downloadBytes, 500 * mb)
        XCTAssertTrue(fresh.hasEnoughSpace)
        XCTAssertFalse(fresh.isInstalled)

        // Parakeet is there: upgrading to Studio only needs the two extra packs.
        let upgrade = YapModelTierPlan(
            tier: .studio,
            installedBytes: [.parakeet: 493 * mb],
            installed: [.parakeet],
            freeBytes: 10 * gb
        )
        XCTAssertEqual(Set(upgrade.missing), [.speakers, .voiceActivity])
        XCTAssertEqual(upgrade.downloadBytes, 20 * mb)

        // An interrupted download only needs the rest.
        let resumed = YapModelTierPlan(
            tier: .smart,
            installedBytes: [.parakeet: 200 * mb],
            installed: [],
            freeBytes: 10 * gb
        )
        XCTAssertEqual(resumed.downloadBytes, 300 * mb)

        // The download plus headroom has to fit.
        let tight = YapModelTierPlan(tier: .smart, installedBytes: [:], installed: [], freeBytes: 900 * mb)
        XCTAssertFalse(tight.hasEnoughSpace)
        let installedAlready = YapModelTierPlan(
            tier: .smart,
            installedBytes: [.parakeet: 493 * mb],
            installed: [.parakeet],
            freeBytes: 0
        )
        XCTAssertTrue(installedAlready.isInstalled)
        XCTAssertTrue(installedAlready.hasEnoughSpace)

        // Trimming Studio down gives back exactly the packs above the target tier.
        let everything: [YapModelComponent: Int64] = [.parakeet: 493 * mb, .speakers: 13 * mb, .voiceActivity: 1 * mb]
        let all = Set(YapModelComponent.allCases)
        XCTAssertEqual(YapModelTierPlan(tier: .smart, installedBytes: everything, installed: all, freeBytes: gb).reclaimableBytes, 14 * mb)
        XCTAssertEqual(YapModelTierPlan(tier: .core, installedBytes: everything, installed: all, freeBytes: gb).reclaimableBytes, 507 * mb)
        XCTAssertEqual(YapModelTierPlan(tier: .studio, installedBytes: everything, installed: all, freeBytes: gb).reclaimableBytes, 0)
    }

    // MARK: - Model Tiers: Storage Bar

    func testStorageBarSegmentsAddUpToTheWholeDisk() {
        let bar = YapStorageBar(modelBytes: 612 * mb, pendingBytes: 350 * mb, freeBytes: 41 * gb, totalBytes: 256 * gb)

        XCTAssertEqual(bar.totalBytes, 256 * gb)
        XCTAssertEqual(bar.bytes(for: .models), 612 * mb)
        XCTAssertEqual(bar.bytes(for: .pending), 350 * mb)
        // The pending download comes out of free space rather than being counted twice.
        XCTAssertEqual(bar.bytes(for: .free), 41 * gb - 350 * mb)
        XCTAssertEqual(bar.bytes(for: .other), 256 * gb - 612 * mb - 41 * gb)
        XCTAssertEqual(bar.segments.reduce(0) { $0 + $1.bytes }, 256 * gb)
        XCTAssertEqual(bar.segments.reduce(0) { $0 + $1.fraction }, 1.0, accuracy: 1e-9)
        XCTAssertEqual(bar.segments.map(\.kind), [.models, .pending, .other, .free])

        // 612 MB of 256 GB would be a quarter of a percent; it is still drawn.
        let models = try? XCTUnwrap(bar.segments.first { $0.kind == .models })
        XCTAssertGreaterThanOrEqual(models?.fraction ?? 0, YapStorageBar.minimumVisibleFraction * 0.95)
    }

    func testStorageBarHandlesEmptyAndInconsistentReadings() {
        // Nothing installed and nothing pending: only "other" and "free" are drawn.
        let empty = YapStorageBar(modelBytes: 0, pendingBytes: 0, freeBytes: 30 * gb, totalBytes: 128 * gb)
        XCTAssertEqual(empty.visibleSegments.map(\.kind), [.other, .free])
        XCTAssertEqual(empty.segments.reduce(0) { $0 + $1.fraction }, 1.0, accuracy: 1e-9)

        // A pending download larger than free space is capped, never negative.
        let overfull = YapStorageBar(modelBytes: 0, pendingBytes: 950 * mb, freeBytes: 400 * mb, totalBytes: 64 * gb)
        XCTAssertEqual(overfull.bytes(for: .pending), 400 * mb)
        XCTAssertEqual(overfull.bytes(for: .free), 0)
        XCTAssertEqual(overfull.segments.reduce(0) { $0 + $1.bytes }, 64 * gb)

        // A total that failed to read (zero) falls back to what is known.
        let unknownTotal = YapStorageBar(modelBytes: 600 * mb, pendingBytes: 0, freeBytes: 2 * gb, totalBytes: 0)
        XCTAssertEqual(unknownTotal.totalBytes, 600 * mb + 2 * gb)
        XCTAssertEqual(unknownTotal.bytes(for: .other), 0)
        XCTAssertEqual(unknownTotal.segments.reduce(0) { $0 + $1.fraction }, 1.0, accuracy: 1e-9)

        // Negative readings are clamped.
        let negative = YapStorageBar(modelBytes: -5, pendingBytes: -5, freeBytes: -5, totalBytes: -5)
        XCTAssertTrue(negative.segments.allSatisfy { $0.bytes >= 0 && $0.fraction >= 0 })
    }

    func testByteFormattingMatchesiPhoneStorage() {
        XCTAssertEqual(YapByteSize.format(0), "0 MB")
        XCTAssertEqual(YapByteSize.format(612 * mb), "612 MB")
        XCTAssertEqual(YapByteSize.format(999_400_000), "999 MB")
        XCTAssertEqual(YapByteSize.format(1_200_000_000), "1.2 GB")
        XCTAssertEqual(YapByteSize.format(41 * gb), "41 GB")
        XCTAssertEqual(YapByteSize.format(41_250_000_000), "41.3 GB")
        XCTAssertEqual(YapByteSize.format(256 * gb), "256 GB")
        XCTAssertEqual(YapByteSize.format(-10), "0 MB")
    }

    // MARK: - Settings Persistence

    func testTierAndAutoPasteSettingsPersist() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }

        let defaults = store.loadSettings()
        XCTAssertTrue(defaults.autoPasteToMacEnabled)
        XCTAssertEqual(defaults.modelTier, .smart)
        XCTAssertEqual(defaults.speechEngine, .parakeetLocal)

        var settings = defaults
        settings.autoPasteToMacEnabled = false
        settings.selectModelTier(.studio)
        store.saveSettings(settings)

        let reloaded = store.loadSettings()
        XCTAssertFalse(reloaded.autoPasteToMacEnabled)
        XCTAssertEqual(reloaded.modelTier, .studio)
        XCTAssertEqual(reloaded.speechEngine, .parakeetLocal)

        // Choosing Core also switches dictation to Apple's recognizer.
        settings.selectModelTier(.core)
        store.saveSettings(settings)
        XCTAssertEqual(store.loadSettings().modelTier, .core)
        XCTAssertEqual(store.loadSettings().speechEngine, .appleOnDevice)
    }

    func testSettingsSavedBeforePhase2KeepTheChosenEngine() throws {
        // Settings from 0.1.80 have neither key.
        let appleUser = try JSONDecoder().decode(
            YapSettings.self,
            from: Data(#"{"speechEngine":"apple_on_device","autoSyncEnabled":false}"#.utf8)
        )
        XCTAssertEqual(appleUser.modelTier, .core)
        XCTAssertTrue(appleUser.autoPasteToMacEnabled)
        XCTAssertFalse(appleUser.autoSyncEnabled)

        let parakeetUser = try JSONDecoder().decode(
            YapSettings.self,
            from: Data(#"{"speechEngine":"parakeet_local"}"#.utf8)
        )
        XCTAssertEqual(parakeetUser.modelTier, .smart)

        let explicit = try JSONDecoder().decode(
            YapSettings.self,
            from: Data(#"{"speechEngine":"parakeet_local","modelTier":"studio","autoPasteToMacEnabled":false}"#.utf8)
        )
        XCTAssertEqual(explicit.modelTier, .studio)
        XCTAssertFalse(explicit.autoPasteToMacEnabled)

        XCTAssertEqual(YapSettings(speechEngine: .appleOnDevice).modelTier, .core)
    }

    // MARK: - POST /v1/paste: Encoding

    func testPasteRequestEncodesExactProtocolKeys() throws {
        let body = try JSONEncoder().encode(pasteRequest())
        let object = try jsonObject(body)

        XCTAssertEqual(Set(object.keys), ["id", "text", "rawText", "source", "deviceName"])
        XCTAssertEqual(object["id"] as? String, "AAAAAAAA-1111-4111-8111-111111111111")
        XCTAssertEqual(object["text"] as? String, "Ship it at four.")
        XCTAssertEqual(object["rawText"] as? String, "um ship it at four")
        XCTAssertEqual(object["source"] as? String, "actionButton")
        XCTAssertEqual(object["deviceName"] as? String, "iPhone")

        // The id is uppercase whatever case the UUID was created from.
        let lower = YapMacPasteRequest(
            id: UUID(uuidString: "aaaaaaaa-1111-4111-8111-111111111111")!,
            text: "x",
            rawText: "x",
            deviceName: "iPhone"
        )
        XCTAssertEqual(lower.id, "AAAAAAAA-1111-4111-8111-111111111111")
        XCTAssertEqual(lower.source, "actionButton")

        XCTAssertEqual(try JSONDecoder().decode(YapMacPasteRequest.self, from: body), pasteRequest())
    }

    func testPasteHTTPRequestCarriesBearerTokenAndJSON() throws {
        let request = try YapPeerSyncClient.pasteHTTPRequest(token: "tok-7", request: pasteRequest())
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.path, "/v1/paste")
        XCTAssertEqual(request.headers["Authorization"], "Bearer tok-7")

        let wire = try XCTUnwrap(String(data: request.serialized(hostHeader: "mac.local:48391"), encoding: .utf8))
        XCTAssertTrue(wire.hasPrefix("POST /v1/paste HTTP/1.1\r\n"))
        XCTAssertTrue(wire.contains("\r\nAuthorization: Bearer tok-7\r\n"))
        XCTAssertTrue(wire.contains("\r\nContent-Type: application/json\r\n"))
        XCTAssertTrue(wire.contains("\r\nContent-Length: \(request.body.count)\r\n"))
        XCTAssertTrue(wire.contains("\r\nHost: mac.local:48391\r\n"))
    }

    func testPasteResponseDecoding() throws {
        let pasted = try JSONDecoder().decode(
            YapMacPasteResponse.self,
            from: Data(#"{"pasted":true,"appName":"Notes","macName":"Raj's MacBook Pro"}"#.utf8)
        )
        XCTAssertEqual(pasted, YapMacPasteResponse(pasted: true, appName: "Notes", macName: "Raj's MacBook Pro"))

        let refused = try JSONDecoder().decode(
            YapMacPasteResponse.self,
            from: Data(#"{"pasted":false,"reason":"noFocusedInput","appName":null,"macName":"Mac Studio"}"#.utf8)
        )
        XCTAssertFalse(refused.pasted)
        XCTAssertEqual(refused.reason, "noFocusedInput")
        XCTAssertNil(refused.appName)
        XCTAssertEqual(refused.macName, "Mac Studio")

        // Unknown keys are ignored and a missing `pasted` is never read as a success.
        let sparse = try JSONDecoder().decode(YapMacPasteResponse.self, from: Data(#"{"future":1}"#.utf8))
        XCTAssertFalse(sparse.pasted)

        let roundTrip = try JSONDecoder().decode(YapMacPasteResponse.self, from: JSONEncoder().encode(pasted))
        XCTAssertEqual(roundTrip, pasted)
    }

    // MARK: - POST /v1/paste: Client

    func testPasteToMacReturnsWhatTheMacPastedInto() async throws {
        let transport = ScriptedTransport { _ in
            YapHTTPResponse(status: 200, body: Data(#"{"pasted":true,"appName":"Slack","macName":"Mac Studio"}"#.utf8))
        }
        let client = YapPeerSyncClient(transport: transport)
        let endpoint = YapSyncEndpoint(host: "mac.local")

        let outcome = await client.pasteToMac(candidates: [endpoint], token: "tok-7", request: pasteRequest())
        XCTAssertEqual(outcome, .pasted(appName: "Slack", macName: "Mac Studio"))
        XCTAssertTrue(outcome.didPaste)

        let call = try XCTUnwrap(transport.calls.first)
        XCTAssertEqual(transport.calls.count, 1)
        XCTAssertEqual(call.request.path, "/v1/paste")
        XCTAssertEqual(call.request.headers["Authorization"], "Bearer tok-7")
        XCTAssertEqual(try JSONDecoder().decode(YapMacPasteRequest.self, from: call.request.body), pasteRequest())
        XCTAssertLessThanOrEqual(call.timeout, YapPeerSyncClient.pasteBudget)
        // Long enough for a Tailscale connection over cellular that has to come up first.
        XCTAssertEqual(YapPeerSyncClient.pasteBudget, 2.2)
    }

    func testPasteToMacTriesEveryAddressAndTakesTheOneThatAnswers() async {
        let bonjour = YapSyncEndpoint(bonjourName: "Raj's MacBook Pro")
        let lan = YapSyncEndpoint(host: "192.168.1.20")
        let tailscale = YapSyncEndpoint(host: "macbook.tailnet.ts.net")

        // The first two addresses cannot be connected to; the Tailscale name answers.
        let reachable = ScriptedTransport { endpoint in
            guard endpoint == tailscale else { throw YapPeerSyncError.unreachable("no route") }
            return YapHTTPResponse(status: 200, body: Data(#"{"pasted":true,"appName":"Notes"}"#.utf8))
        }
        let viaTailscale = await YapPeerSyncClient(transport: reachable).pasteToMac(
            candidates: [bonjour, lan, tailscale],
            token: "t",
            request: pasteRequest()
        )
        XCTAssertEqual(viaTailscale, .pasted(appName: "Notes", macName: nil))
        // All at once, so a dead address costs no time at all. No address is asked twice.
        XCTAssertTrue(reachable.calls.map(\.endpoint).contains(tailscale))
        XCTAssertEqual(Set(reachable.calls.map(\.endpoint)).count, reachable.calls.count)
        XCTAssertTrue(reachable.calls.allSatisfy { $0.timeout <= YapPeerSyncClient.pasteBudget })

        // Sent and unanswered on one address: the others are still tried. The Mac pastes
        // a given id once, so the same dictation arriving twice is typed once.
        let silent = ScriptedTransport { _ in throw YapPeerSyncError.timedOut }
        let unanswered = await YapPeerSyncClient(transport: silent).pasteToMac(
            candidates: [bonjour, lan, tailscale],
            token: "t",
            request: pasteRequest()
        )
        XCTAssertEqual(unanswered, .unreachable)
        XCTAssertEqual(Set(silent.calls.map(\.endpoint)), [bonjour, lan, tailscale])
        // Every attempt carries the same id, which is what makes repeating it safe.
        let ids = Set(silent.calls.compactMap { try? JSONDecoder().decode(YapMacPasteRequest.self, from: $0.request.body).id })
        XCTAssertEqual(ids, [pasteRequest().id])

        // Nothing answers anywhere (away from the Mac).
        let away = ScriptedTransport { _ in throw YapPeerSyncError.unreachable("offline") }
        let offline = await YapPeerSyncClient(transport: away).pasteToMac(
            candidates: [bonjour, lan],
            token: "t",
            request: pasteRequest()
        )
        XCTAssertEqual(offline, .unreachable)
        XCTAssertEqual(away.calls.count, 2)

        // Not paired to any address.
        let none = await YapPeerSyncClient(transport: away).pasteToMac(candidates: [], token: "t", request: pasteRequest())
        XCTAssertEqual(none, .unreachable)
    }

    func testPasteToMacTreatsEveryAnswerFromTheMacAsFinal() async {
        let endpoints = [YapSyncEndpoint(host: "a.local"), YapSyncEndpoint(host: "b.local")]

        func outcome(status: Int, body: String) async -> (YapMacPasteOutcome, Int) {
            let transport = ScriptedTransport { _ in YapHTTPResponse(status: status, body: Data(body.utf8)) }
            let result = await YapPeerSyncClient(transport: transport).pasteToMac(
                candidates: endpoints,
                token: "t",
                request: pasteRequest()
            )
            return (result, transport.calls.count)
        }

        // Both addresses are asked at once, and whichever answers first settles it.
        let nothingFocused = await outcome(status: 200, body: #"{"pasted":false,"reason":"noFocusedInput","macName":"Mac Studio"}"#)
        XCTAssertEqual(nothingFocused.0, .notPasted(reason: "noFocusedInput"))
        XCTAssertLessThanOrEqual(nothingFocused.1, endpoints.count)

        // A Mac running an older Yap has no /v1/paste.
        let olderMac = await outcome(status: 404, body: "")
        XCTAssertEqual(olderMac.0, .notPasted(reason: "unsupported"))
        XCTAssertLessThanOrEqual(olderMac.1, endpoints.count)

        let revoked = await outcome(status: 401, body: #"{"error":"bad token"}"#)
        XCTAssertEqual(revoked.0, .notPasted(reason: "unauthorized"))
        XCTAssertLessThanOrEqual(revoked.1, endpoints.count)

        let garbage = await outcome(status: 200, body: "not json")
        XCTAssertEqual(garbage.0, .notPasted(reason: nil))
        XCTAssertFalse(garbage.0.didPaste)
    }

    func testPasteToMacStopsAtTheBudget() async {
        // No address is given longer than the budget, whatever the client's own timeout.
        let transport = ScriptedTransport { _ in throw YapPeerSyncError.unreachable("slow") }
        let outcome = await YapPeerSyncClient(transport: transport, timeout: 30).pasteToMac(
            candidates: [YapSyncEndpoint(host: "a.local"), YapSyncEndpoint(host: "b.local")],
            token: "t",
            request: pasteRequest(),
            budget: 0.4
        )
        XCTAssertEqual(outcome, .unreachable)
        XCTAssertEqual(transport.calls.count, 2)
        XCTAssertTrue(transport.calls.allSatisfy { $0.timeout <= 0.4 })
    }

    func testPasteOverLoopbackSkipsADeadAddressInsideTheBudget() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        let queue = DispatchQueue(label: "yap.tests.paste")
        let received = ReceivedBox()
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                received.append(String(data: data ?? Data(), encoding: .utf8) ?? "")
                let json = Data(#"{"pasted":true,"appName":"TextEdit","macName":"Loopback Mac"}"#.utf8)
                var response = Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(json.count)\r\nConnection: close\r\n\r\n".utf8)
                response.append(json)
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let port: Int = try await withCheckedThrowingContinuation { continuation in
            let once = ReceivedBox()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard once.claim() else { return }
                    continuation.resume(returning: Int(listener.port?.rawValue ?? 0))
                case .failed(let error):
                    guard once.claim() else { return }
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        defer { listener.cancel() }

        // 10.255.255.1 is unroutable, so the first address never connects.
        let dead = YapSyncEndpoint(host: "10.255.255.1", port: 48391)
        let live = YapSyncEndpoint(host: "127.0.0.1", port: port)
        let started = Date()
        let outcome = await YapPeerSyncClient(timeout: 5).pasteToMac(
            candidates: [dead, live],
            token: "live-token",
            request: pasteRequest()
        )
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertEqual(outcome, .pasted(appName: "TextEdit", macName: "Loopback Mac"))
        XCTAssertLessThan(elapsed, 1.2)
        let request = try XCTUnwrap(received.values.first)
        XCTAssertTrue(request.hasPrefix("POST /v1/paste HTTP/1.1\r\n"))
        XCTAssertTrue(request.contains("Authorization: Bearer live-token"))
        XCTAssertTrue(request.contains("\"source\":\"actionButton\""))
        XCTAssertTrue(request.contains("AAAAAAAA-1111-4111-8111-111111111111"))
    }

    func testPasteOverLoopbackGivesUpQuietlyWhenNothingListens() async {
        let started = Date()
        let outcome = await YapPeerSyncClient(timeout: 5).pasteToMac(
            candidates: [YapSyncEndpoint(host: "10.255.255.1"), YapSyncEndpoint(host: "127.0.0.1", port: 1)],
            token: "t",
            request: pasteRequest()
        )
        XCTAssertEqual(outcome, .unreachable)
        XCTAssertLessThan(Date().timeIntervalSince(started), YapPeerSyncClient.pasteBudget + 0.5)
    }

    private final class ReceivedBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []

        func append(_ value: String) {
            lock.lock()
            stored.append(value)
            lock.unlock()
        }

        var values: [String] {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }

        /// True the first time only.
        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !claimed else { return false }
            claimed = true
            return true
        }

        private var claimed = false
    }

    // MARK: - Paste Feedback

    func testPasteFeedbackWording() {
        let pasted = YapPasteFeedback(outcome: .pasted(appName: "Notes", macName: "Raj's MacBook Pro"))
        XCTAssertEqual(pasted.title, "Pasted into Notes on Raj's MacBook Pro")
        XCTAssertEqual(pasted.subtitle, "Also copied to clipboard")
        XCTAssertTrue(pasted.didPasteOnMac)

        // Missing or blank names fall back to "Mac".
        XCTAssertEqual(YapPasteFeedback(outcome: .pasted(appName: nil, macName: nil)).title, "Pasted into Mac on Mac")
        XCTAssertEqual(YapPasteFeedback(outcome: .pasted(appName: "  ", macName: "Mac Studio")).title, "Pasted into Mac on Mac Studio")

        // Anything else is the plain clipboard confirmation, never an error.
        for outcome: YapMacPasteOutcome? in [.notPasted(reason: "noFocusedInput"), .notPasted(reason: nil), .unreachable, nil] {
            let feedback = YapPasteFeedback(outcome: outcome)
            XCTAssertEqual(feedback.title, "Copied to Clipboard")
            XCTAssertNil(feedback.subtitle)
            XCTAssertFalse(feedback.didPasteOnMac)
        }
    }

    // MARK: - Live Activity: Privacy Lock Redaction

    func testLiveActivityLineIsRedactedUnderPrivacyLock() {
        let line = YapLiveActivityLine(
            speaker: "Alex",
            text: "Privacy Lock zeroes out the summary before it reaches the keyboard.",
            privacyLockEnabled: true
        )
        XCTAssertTrue(line.isRedacted)
        XCTAssertNil(line.speaker)
        XCTAssertEqual(line.snippet, "Privacy Lock enabled")

        // Nothing that was said survives in any mode, paused or not.
        for mode in YapLiveSessionMode.allCases {
            for paused in [true, false] {
                let shown = line.displayText(mode: mode, isPaused: paused)
                XCTAssertEqual(shown, "Privacy Lock enabled")
                XCTAssertFalse(shown.contains("Alex"))
                XCTAssertFalse(shown.contains("zeroes"))
            }
        }

        // Redacted even when there is nothing to hide, so the lock state is always visible.
        let empty = YapLiveActivityLine(speaker: nil, text: nil, privacyLockEnabled: true)
        XCTAssertEqual(empty.displayText(mode: .ambient), "Privacy Lock enabled")
    }

    func testLiveActivityLineShowsSpeakerAndSnippetWhenUnlocked() {
        let line = YapLiveActivityLine(
            speaker: " Alex ",
            text: "Privacy Lock zeroes out\nthe summary.",
            privacyLockEnabled: false
        )
        XCTAssertFalse(line.isRedacted)
        XCTAssertEqual(line.speaker, "Alex")
        XCTAssertEqual(line.displayText(mode: .meeting), "Alex: Privacy Lock zeroes out the summary.")

        XCTAssertEqual(
            YapLiveActivityLine(speaker: nil, text: "Just the words", privacyLockEnabled: false).displayText(mode: .ambient),
            "Just the words"
        )
        XCTAssertEqual(
            YapLiveActivityLine(speaker: "", text: "No name", privacyLockEnabled: false).displayText(mode: .ambient),
            "No name"
        )

        // Before the first turn each mode has its own idle line.
        let idle = YapLiveActivityLine(speaker: nil, text: "   ", privacyLockEnabled: false)
        XCTAssertNil(idle.snippet)
        XCTAssertEqual(idle.displayText(mode: .ambient), "Listening for conversation")
        XCTAssertEqual(idle.displayText(mode: .meeting), "Recording this meeting")
        XCTAssertEqual(idle.displayText(mode: .voiceBridge), "Dictate in any app without opening Yap")
        XCTAssertEqual(idle.displayText(mode: .ambient, isPaused: true), "Paused")
    }

    func testLiveActivitySnippetIsClippedAtAWordBoundary() {
        let long = Array(repeating: "transcription", count: 30).joined(separator: " ")
        let line = YapLiveActivityLine(speaker: "Maya", text: long, privacyLockEnabled: false)
        let snippet = try? XCTUnwrap(line.snippet)
        XCTAssertLessThanOrEqual(snippet?.count ?? .max, YapLiveActivityLine.maximumSnippetLength)
        XCTAssertTrue(snippet?.hasSuffix("transcription…") ?? false)

        // One unbroken run is still cut.
        let unbroken = YapLiveActivityLine(speaker: nil, text: String(repeating: "a", count: 500), privacyLockEnabled: false)
        XCTAssertLessThanOrEqual(unbroken.snippet?.count ?? .max, YapLiveActivityLine.maximumSnippetLength)

        // Locking a long line still shows only the lock text.
        XCTAssertEqual(
            YapLiveActivityLine(speaker: "Maya", text: long, privacyLockEnabled: true).snippet,
            "Privacy Lock enabled"
        )
    }

    func testLiveActivityLineFromSessionSnapshot() {
        var snapshot = YapLiveSessionSnapshot(
            mode: .ambient,
            startedAt: Date(timeIntervalSince1970: 1_800_000_000),
            turnCount: 3,
            latestSpeaker: "Maya",
            latestText: "We keep transcription on-device."
        )
        XCTAssertEqual(YapLiveActivityLine(snapshot).displayText(mode: snapshot.mode), "Maya: We keep transcription on-device.")

        // Turning Privacy Lock on mid-session redacts the very next update.
        snapshot.privacyLockEnabled = true
        let locked = YapLiveActivityLine(snapshot)
        XCTAssertTrue(locked.isRedacted)
        XCTAssertEqual(locked.displayText(mode: snapshot.mode), "Privacy Lock enabled")

        snapshot.privacyLockEnabled = false
        XCTAssertFalse(YapLiveActivityLine(snapshot).isRedacted)
    }

    func testLiveActivityModesActionsAndLabels() {
        XCTAssertEqual(YapLiveSessionMode.ambient.displayName, "Ambient")
        XCTAssertEqual(YapLiveSessionMode.meeting.displayName, "Meeting")
        XCTAssertEqual(YapLiveSessionMode.voiceBridge.displayName, "Yap Keyboard")
        XCTAssertFalse(YapLiveSessionMode.voiceBridge.capturesTurns)

        // A meeting outranks Ambient, which outranks the voice bridge.
        XCTAssertEqual(YapLiveActivityFormat.activeMode(isMeetingActive: true, isAmbientListening: true, isVoiceBridgeOn: true), .meeting)
        XCTAssertEqual(YapLiveActivityFormat.activeMode(isMeetingActive: false, isAmbientListening: true, isVoiceBridgeOn: true), .ambient)
        XCTAssertEqual(YapLiveActivityFormat.activeMode(isMeetingActive: false, isAmbientListening: false, isVoiceBridgeOn: true), .voiceBridge)
        XCTAssertNil(YapLiveActivityFormat.activeMode(isMeetingActive: false, isAmbientListening: false, isVoiceBridgeOn: false))

        XCTAssertEqual(YapLiveActivityFormat.turnCount(0), "No turns")
        XCTAssertEqual(YapLiveActivityFormat.turnCount(1), "1 turn")
        XCTAssertEqual(YapLiveActivityFormat.turnCount(12), "12 turns")
        XCTAssertEqual(YapLiveActivityFormat.countLabel(4, mode: .meeting), "4 turns")
        XCTAssertEqual(YapLiveActivityFormat.countLabel(0, mode: .voiceBridge), "No dictations yet")
        XCTAssertEqual(YapLiveActivityFormat.countLabel(1, mode: .voiceBridge), "1 dictation")
        XCTAssertEqual(YapLiveActivityFormat.countLabel(3, mode: .voiceBridge), "3 dictations")

        XCTAssertEqual(YapLiveActivityAction.catchUp.url.absoluteString, "yap://catchup")
        XCTAssertEqual(YapLiveActivityAction.markMoment.url.absoluteString, "yap://mark-moment")
        XCTAssertEqual(YapLiveActivityAction.stopSession.url.absoluteString, "yap://stop-session")
        XCTAssertEqual(YapLiveActivityAction(url: URL(string: "yap://mark-moment")!), .markMoment)
        XCTAssertEqual(YapLiveActivityAction(url: URL(string: "YAP://Stop-Session")!), .stopSession)
        XCTAssertNil(YapLiveActivityAction(url: URL(string: "yap://dictate")!))
        XCTAssertNil(YapLiveActivityAction(url: URL(string: "https://catchup")!))
    }

    func testMomentBookmarksPersistAndStayBounded() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }

        XCTAssertEqual(store.loadBookmarks(), [])
        let sessionId = UUID()
        let first = YapMomentBookmark(
            timestamp: Date(timeIntervalSince1970: 1_800_000_042),
            source: .meeting,
            sessionId: sessionId,
            offsetSeconds: 42.7
        )
        store.appendBookmark(first)
        store.appendBookmark(YapMomentBookmark(timestamp: Date(timeIntervalSince1970: 1_800_003_729), offsetSeconds: 3729))

        let loaded = store.loadBookmarks()
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded.first, first)
        XCTAssertEqual(loaded.first?.offsetLabel, "0:42")
        XCTAssertEqual(loaded.last?.offsetLabel, "1:02:09")
        XCTAssertEqual(YapMomentBookmark(offsetSeconds: 725).offsetLabel, "12:05")

        // Marking a moment leaves dictations and turns alone.
        XCTAssertEqual(store.loadHistory(), [])
        XCTAssertEqual(store.loadTurns(), [])

        for _ in 0..<(YapSharedStore.bookmarkLimit + 20) {
            store.appendBookmark(YapMomentBookmark())
        }
        XCTAssertEqual(store.loadBookmarks().count, YapSharedStore.bookmarkLimit)

        store.clearBookmarks()
        XCTAssertEqual(store.loadBookmarks(), [])
    }
}
