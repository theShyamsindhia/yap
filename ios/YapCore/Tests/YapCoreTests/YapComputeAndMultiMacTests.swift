import XCTest
@testable import YapCore

/// Build 7 (0.1.86): more than one paired Mac, Paired Mac Compute, and the setup guide.
final class YapComputeAndMultiMacTests: XCTestCase {

    // MARK: - Helpers

    private func makeStore() -> (YapSharedStore, () -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("YapComputeTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suiteName = "com.yap.tests.compute.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let store = YapSharedStore(
            customContainerURL: directory,
            customDefaults: defaults,
            enableDarwinNotifications: false
        )
        return (store, {
            try? FileManager.default.removeItem(at: directory)
            defaults.removePersistentDomain(forName: suiteName)
        })
    }

    private let studioID = UUID(uuidString: "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA")!
    private let bookID = UUID(uuidString: "BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB")!
    private let miniID = UUID(uuidString: "CCCCCCCC-CCCC-4CCC-8CCC-CCCCCCCCCCCC")!

    private func studio(token: String = "studio-token") -> YapPairedMac {
        YapPairedMac(
            id: studioID,
            macName: "Mac Studio",
            token: token,
            bonjourServiceName: "Mac Studio",
            lastHost: "192.168.1.20",
            pairedAt: Date(timeIntervalSince1970: 1_000),
            capabilities: YapMacComputeCapabilities(
                enabled: true,
                macName: "Mac Studio",
                asrModel: "Parakeet TDT v3",
                llmModel: "Gemma 4 E2B (MLX)",
                llmRunning: true,
                llmInstalled: true,
                supportsAudioFormats: ["m4a", "wav", "pcm16k"]
            )
        )
    }

    private func book(token: String = "book-token") -> YapPairedMac {
        YapPairedMac(
            id: bookID,
            macName: "Raj’s MacBook Pro",
            token: token,
            bonjourServiceName: "Raj’s MacBook Pro",
            manualHost: "rajs-macbook-pro.tailnet.ts.net",
            pairedAt: Date(timeIntervalSince1970: 2_000)
        )
    }

    private func json(_ text: String) -> Data {
        Data(text.utf8)
    }

    private func answer(_ status: Int, _ body: String) -> YapHTTPResponse {
        YapHTTPResponse(status: status, body: Data(body.utf8))
    }

    private let okTranscript = """
    {"rawText":"um ship it at 3 wait no 4","formattedText":"Ship it at 4.","macName":"Mac Studio",\
    "asrModel":"Parakeet TDT v3","llmModel":"Gemma 4 E2B (MLX)","polishApplied":true,"audioSeconds":18.4,\
    "timingsMs":{"decode":8,"asr":185,"neural":19,"polish":190,"total":412}}
    """

    /// Answers by host and path, and remembers every request it was sent.
    private final class HostTransport: YapSyncTransport, @unchecked Sendable {
        struct Sent: Equatable {
            var host: String
            var path: String
        }

        private let lock = NSLock()
        private var sent: [Sent] = []
        private var bodies: [Data] = []
        private let responder: @Sendable (String, YapHTTPRequest) throws -> YapHTTPResponse

        init(responder: @escaping @Sendable (String, YapHTTPRequest) throws -> YapHTTPResponse) {
            self.responder = responder
        }

        var requests: [Sent] {
            lock.lock()
            defer { lock.unlock() }
            return sent
        }

        var paths: [String] {
            requests.map(\.path)
        }

        /// The bodies of the transcribe requests, in the order they were sent.
        var transcribeBodies: [YapComputeTranscribeRequest] {
            lock.lock()
            defer { lock.unlock() }
            return bodies.compactMap { try? JSONDecoder().decode(YapComputeTranscribeRequest.self, from: $0) }
        }

        func send(_ request: YapHTTPRequest, to endpoint: YapSyncEndpoint, timeout: TimeInterval) async throws -> YapHTTPResponse {
            record(request, host: endpoint.name)
            return try responder(endpoint.name, request)
        }

        private func record(_ request: YapHTTPRequest, host: String) {
            lock.lock()
            defer { lock.unlock() }
            sent.append(Sent(host: host, path: request.path))
            if request.path == "/v1/compute/transcribe" {
                bodies.append(request.body)
            }
        }
    }

    private let ping = #"{"app":"yap","version":"1","macName":"Mac Studio","pairingActive":false,"computeAvailable":true}"#

    private func offloader(_ transport: HostTransport) -> YapComputeOffloader {
        YapComputeOffloader(api: YapMacComputeAPI(transport: transport), connectTimeout: 0.2, reachTimeout: 0.2)
    }

    private let pcmOnly: @Sendable (YapOffloadWireFormat) async -> Data? = { format in
        Data("audio-\(format.rawValue)".utf8)
    }

    // MARK: - Migration of a Single-Mac Pairing

    func testLegacySingleMacStateShowsItsMacWithoutBeingRewritten() throws {
        // What a build that knew one Mac saved: no `pairedMacs` at all.
        let legacy = try JSONDecoder().decode(
            YapSyncState.self,
            from: json("""
            {"deviceId":"iphone-1","isPaired":true,"macName":"Mac Studio","lastServerTime":1734600050.5,\
            "lastSyncedAt":1734600060,"lastPushedAt":1734600055,"deletedDictationIds":[],\
            "endpoint":{"kind":"bonjour","name":"Mac Studio","port":48391,"domain":"local."},\
            "fallbackEndpoint":{"kind":"host","name":"192.168.1.20","port":5000},\
            "lastWorkingEndpoint":{"kind":"host","name":"100.64.0.7","port":5000},\
            "autoFilledTailscaleHost":"100.64.0.7"}
            """)
        )
        XCTAssertNil(legacy.pairedMacs)
        XCTAssertTrue(legacy.isPaired, "the pairing itself survives the update")

        let macs = legacy.macs
        XCTAssertEqual(macs.count, 1, "the one Mac is there to be listed before anything is saved")
        let mac = try XCTUnwrap(macs.first)
        XCTAssertEqual(mac.id, legacy.migratedMacID)
        XCTAssertEqual(legacy.macs.first?.id, mac.id, "the id is the same every time it is read")
        XCTAssertTrue(mac.isPrimarySync)
        XCTAssertTrue(mac.computeEnabled)
        XCTAssertEqual(mac.macName, "Mac Studio")
        XCTAssertEqual(mac.bonjourServiceName, "Mac Studio")
        XCTAssertEqual(mac.lastHost, "192.168.1.20")
        XCTAssertEqual(mac.port, 5000)
        XCTAssertEqual(mac.lastWorkingEndpoint, YapSyncEndpoint(host: "100.64.0.7", port: 5000))
        XCTAssertEqual(mac.lastServerTime, 1_734_600_050.5)
        XCTAssertEqual(mac.lastPushedAt, 1_734_600_055)
        XCTAssertEqual(mac.lastSyncedAt, Date(timeIntervalSince1970: 1_734_600_060))
        XCTAssertEqual(mac.autoFilledTailscaleHost, "100.64.0.7")
        XCTAssertEqual(legacy.primaryMac?.id, mac.id)
    }

    func testReconcileMovesTheLegacyMacIntoPairedMacsAndKeepsThePrimaryAccessors() {
        var state = YapSyncState(
            deviceId: "iphone-1",
            endpoint: YapSyncEndpoint(bonjourName: "Mac Studio"),
            fallbackEndpoint: YapSyncEndpoint(host: "192.168.1.20"),
            macName: "Mac Studio",
            isPaired: true,
            lastSyncedAt: 1_734_600_060,
            lastServerTime: 42
        )
        let untouched = state
        XCTAssertTrue(state.reconcilePairedMacs(now: Date(timeIntervalSince1970: 9)))
        XCTAssertEqual(state.pairedMacs?.count, 1)
        XCTAssertFalse(state.reconcilePairedMacs(), "a second pass has nothing to do")

        // Everything Vibes, Auto-Paste, learned corrections and the logs read is unchanged.
        XCTAssertEqual(state.endpoint, untouched.endpoint)
        XCTAssertEqual(state.fallbackEndpoint, untouched.fallbackEndpoint)
        XCTAssertEqual(state.macName, "Mac Studio")
        XCTAssertTrue(state.isPaired)
        XCTAssertEqual(state.lastServerTime, 42)
        XCTAssertEqual(state.lastSyncedAt, 1_734_600_060)
        XCTAssertEqual(state.endpointCandidates(), untouched.endpointCandidates())

        // A sync moves the cursors on the state; the primary's record follows on the next save.
        state.lastServerTime = 99
        state.lastWorkingEndpoint = YapSyncEndpoint(host: "192.168.1.20")
        state.macName = "Studio"
        XCTAssertTrue(state.reconcilePairedMacs())
        XCTAssertEqual(state.primaryMac?.lastServerTime, 99)
        XCTAssertEqual(state.primaryMac?.lastWorkingEndpoint, YapSyncEndpoint(host: "192.168.1.20"))
        XCTAssertEqual(state.primaryMac?.macName, "Studio")

        // A state that was never paired has no Macs, before or after.
        var fresh = YapSyncState()
        XCTAssertTrue(fresh.macs.isEmpty)
        XCTAssertFalse(fresh.reconcilePairedMacs())
        XCTAssertNil(fresh.pairedMacs)
    }

    func testStoreMigratesOnceAndCarriesTheAwayHostFromSettings() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }

        var settings = store.loadSettings()
        settings.macCompanionHost = "studio.tailnet.ts.net"
        settings.macCompanionPort = 5000
        store.saveSettings(settings)

        var legacy = store.loadSyncState()
        legacy.isPaired = true
        legacy.macName = "Mac Studio"
        legacy.endpoint = YapSyncEndpoint(bonjourName: "Mac Studio")
        legacy.lastServerTime = 7
        store.saveSyncState(legacy)
        XCTAssertNil(store.loadSyncState().pairedMacs)
        XCTAssertEqual(store.loadPairedMacs().count, 1, "listed even before it has been migrated on disk")

        let migrated = store.loadSyncStateMigratingPairedMacs(now: Date(timeIntervalSince1970: 500))
        let mac = migrated.pairedMacs?.first
        XCTAssertEqual(migrated.pairedMacs?.count, 1)
        XCTAssertEqual(mac?.id, legacy.migratedMacID)
        XCTAssertEqual(mac?.manualHost, "studio.tailnet.ts.net")
        XCTAssertEqual(mac?.manualPort, 5000)
        XCTAssertEqual(mac?.awayEndpoint, YapSyncEndpoint(host: "studio.tailnet.ts.net", port: 5000))
        XCTAssertEqual(mac?.pairedAt, Date(timeIntervalSince1970: 500))
        XCTAssertEqual(mac?.lastServerTime, 7)

        // Written back, and the same on every later load.
        XCTAssertEqual(store.loadSyncState(), migrated)
        XCTAssertEqual(store.loadSyncStateMigratingPairedMacs(now: Date(timeIntervalSince1970: 900)), migrated)
        // The primary accessors still say what they said.
        XCTAssertTrue(migrated.isPaired)
        XCTAssertEqual(migrated.endpoint, YapSyncEndpoint(bonjourName: "Mac Studio"))
        XCTAssertEqual(migrated.macName, "Mac Studio")
    }

    func testPairedMacNeverWritesItsTokenAndReadsBackWhateverTheDateStrategy() throws {
        var mac = studio(token: "secret-bearer-token")
        mac.lastSyncedAt = Date(timeIntervalSince1970: 1_734_600_060.25)
        mac.isPrimarySync = true

        let plain = try JSONEncoder().encode(mac)
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("secret-bearer-token"))
        let iso = JSONEncoder()
        iso.dateEncodingStrategy = .iso8601
        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601

        var expected = mac
        expected.token = ""
        XCTAssertEqual(try JSONDecoder().decode(YapPairedMac.self, from: plain), expected)
        XCTAssertEqual(try isoDecoder.decode(YapPairedMac.self, from: iso.encode(mac)), expected)

        // A record with next to nothing in it still reads, with the defaults that matter.
        let sparse = try JSONDecoder().decode(
            YapPairedMac.self,
            from: json(#"{"id":"AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA"}"#)
        )
        XCTAssertEqual(sparse.macName, "Mac")
        XCTAssertEqual(sparse.port, YapPeerSyncConstants.defaultPort)
        XCTAssertTrue(sparse.computeEnabled)
        XCTAssertFalse(sparse.isPrimarySync)
        XCTAssertTrue(sparse.endpointCandidates().isEmpty)
    }

    // MARK: - Several Macs

    func testAddingASecondMacKeepsThePrimaryAndRemovingThePrimaryPromotesTheNext() {
        var state = YapSyncState(deviceId: "iphone-1")
        state.upsertPairedMac(studio(), makePrimary: false)
        XCTAssertTrue(state.isPaired, "the first Mac is the primary whether or not it was asked to be")
        XCTAssertEqual(state.primaryMac?.id, studioID)
        XCTAssertEqual(state.macName, "Mac Studio")
        XCTAssertEqual(state.endpoint, YapSyncEndpoint(bonjourName: "Mac Studio"))
        XCTAssertEqual(state.fallbackEndpoint, YapSyncEndpoint(host: "192.168.1.20"))
        XCTAssertEqual(state.pairedMacs?.first?.token, "", "a token never lands in the state")

        state.lastServerTime = 50
        state.lastSyncedAt = 1_000
        state.upsertPairedMac(book(), makePrimary: false)
        XCTAssertEqual(state.macs.map(\.id), [studioID, bookID])
        XCTAssertEqual(state.primaryMac?.id, studioID, "an additional Mac does not take over sync")
        XCTAssertEqual(state.macName, "Mac Studio")
        XCTAssertEqual(state.lastServerTime, 50)
        XCTAssertEqual(state.macs.filter(\.isPrimarySync).count, 1)

        // Unpairing the additional Mac leaves the primary alone.
        var withoutBook = state
        XCTAssertEqual(withoutBook.removePairedMac(id: bookID)?.id, bookID)
        XCTAssertEqual(withoutBook.macs.map(\.id), [studioID])
        XCTAssertEqual(withoutBook.lastServerTime, 50)
        XCTAssertNil(withoutBook.removePairedMac(id: bookID), "there is nothing to remove twice")

        // Unpairing the primary hands sync to the next Mac, with that Mac's own cursors.
        XCTAssertEqual(state.removePairedMac(id: studioID)?.id, studioID)
        XCTAssertEqual(state.macs.map(\.id), [bookID])
        XCTAssertEqual(state.primaryMac?.id, bookID)
        XCTAssertTrue(state.isPaired)
        XCTAssertEqual(state.macName, "Raj’s MacBook Pro")
        XCTAssertEqual(state.endpoint, YapSyncEndpoint(bonjourName: "Raj’s MacBook Pro"))
        XCTAssertEqual(state.lastServerTime, 0, "a Mac that has never synced is synced in full")
        XCTAssertNil(state.lastSyncedAt)

        // And unpairing the last one leaves Yap unpaired.
        state.removePairedMac(id: bookID)
        XCTAssertFalse(state.isPaired)
        XCTAssertNil(state.endpoint)
        XCTAssertNil(state.macName)
        XCTAssertNil(state.pairedMacs)
        XCTAssertTrue(state.macs.isEmpty)
        XCTAssertEqual(state.deviceId, "iphone-1")
    }

    func testSwitchingThePrimarySyncMacKeepsEachMacsCursors() {
        var state = YapSyncState(deviceId: "iphone-1")
        state.upsertPairedMac(studio(), makePrimary: true)
        state.upsertPairedMac(book(), makePrimary: false)
        state.lastServerTime = 50
        state.lastPushedAt = 49
        state.lastSyncedAt = 1_000
        state.lastWorkingEndpoint = YapSyncEndpoint(host: "192.168.1.20")

        XCTAssertFalse(state.setPrimarySyncMac(id: studioID), "it already is")
        XCTAssertFalse(state.setPrimarySyncMac(id: miniID), "an unknown Mac cannot be chosen")
        XCTAssertTrue(state.setPrimarySyncMac(id: bookID))
        XCTAssertEqual(state.primaryMac?.id, bookID)
        XCTAssertEqual(state.macs.filter(\.isPrimarySync).map(\.id), [bookID])
        XCTAssertEqual(state.macName, "Raj’s MacBook Pro")
        XCTAssertEqual(state.lastServerTime, 0)
        XCTAssertNil(state.lastPushedAt)
        XCTAssertEqual(state.endpoint, YapSyncEndpoint(bonjourName: "Raj’s MacBook Pro"))

        // The MacBook syncs for a while, then the Mac Studio is chosen again.
        state.lastServerTime = 77
        state.lastSyncedAt = 2_000
        XCTAssertTrue(state.setPrimarySyncMac(id: studioID))
        XCTAssertEqual(state.lastServerTime, 50, "the Mac Studio picks up where it left off")
        XCTAssertEqual(state.lastPushedAt, 49)
        XCTAssertEqual(state.lastSyncedAt, 1_000)
        XCTAssertEqual(state.lastWorkingEndpoint, YapSyncEndpoint(host: "192.168.1.20"))
        XCTAssertEqual(state.pairedMac(id: bookID)?.lastServerTime, 77)
        XCTAssertEqual(state.pairedMac(id: bookID)?.lastSyncedAt, Date(timeIntervalSince1970: 2_000))
    }

    func testPerMacSettingsPairingAgainAndResetPairing() {
        var state = YapSyncState(deviceId: "iphone-1")
        state.upsertPairedMac(studio(), makePrimary: true)
        state.upsertPairedMac(book(), makePrimary: false)

        // "Use for Compute" is one Mac's switch.
        state.updatePairedMac(id: bookID) { $0.computeEnabled = false }
        XCTAssertEqual(state.pairedMac(id: bookID)?.computeEnabled, false)
        XCTAssertEqual(state.pairedMac(id: studioID)?.computeEnabled, true)
        // A change to a record cannot move the primary by accident.
        state.updatePairedMac(id: bookID) { $0.isPrimarySync = true }
        XCTAssertEqual(state.primaryMac?.id, studioID)

        // The primary's away host comes from Settings; another Mac keeps its own.
        state.setPrimaryAwayHost(YapSyncEndpoint(host: "mac-studio.tailnet.ts.net", port: 5000))
        XCTAssertEqual(state.primaryMac?.awayEndpoint, YapSyncEndpoint(host: "mac-studio.tailnet.ts.net", port: 5000))
        XCTAssertEqual(state.pairedMac(id: bookID)?.manualHost, "rajs-macbook-pro.tailnet.ts.net")
        state.setPrimaryAwayHost(nil)
        XCTAssertNil(state.primaryMac?.awayEndpoint)

        // Pairing with a Mac that is already paired is recognised by its service, its
        // address or its name, so it replaces the record instead of adding a second one.
        let studioMac = studio()
        XCTAssertTrue(studioMac.isSameMac(macName: "Studio (renamed)", pairedVia: YapSyncEndpoint(bonjourName: "mac studio")))
        XCTAssertTrue(studioMac.isSameMac(macName: "Something Else", pairedVia: YapSyncEndpoint(host: "192.168.1.20")))
        XCTAssertTrue(studioMac.isSameMac(macName: "MAC STUDIO", pairedVia: YapSyncEndpoint(host: "10.0.0.9")))
        XCTAssertFalse(studioMac.isSameMac(macName: "Mac Studio", pairedVia: YapSyncEndpoint(bonjourName: "Office Mac Studio")))
        XCTAssertFalse(studioMac.isSameMac(macName: "Raj’s MacBook Pro", pairedVia: YapSyncEndpoint(host: "10.0.0.9")))

        // Two Macs behind one host on different ports are two Macs: the port is part of
        // the address, and the one that owns the address wins over one with the same name.
        var onPortA = YapPairedMac(id: studioID, macName: "Mac", lastHost: "10.0.0.5", port: 5001)
        onPortA.manualHost = "relay.example.com"
        onPortA.manualPort = 7001
        let onPortB = YapPairedMac(id: bookID, macName: "Other Mac", lastHost: "10.0.0.5", port: 5002)
        XCTAssertTrue(onPortA.isReached(at: YapSyncEndpoint(host: "10.0.0.5", port: 5001)))
        XCTAssertFalse(onPortA.isReached(at: YapSyncEndpoint(host: "10.0.0.5", port: 5002)))
        XCTAssertTrue(onPortA.isReached(at: YapSyncEndpoint(host: "RELAY.example.com", port: 7001)))
        XCTAssertFalse(onPortA.isReached(at: YapSyncEndpoint(bonjourName: "Mac")), "it has no Bonjour service on file")
        var shared = YapSyncState(deviceId: "iphone-2")
        shared.upsertPairedMac(onPortA, makePrimary: true)
        shared.upsertPairedMac(onPortB, makePrimary: false)
        XCTAssertEqual(shared.pairedMac(named: "Mac", pairedVia: YapSyncEndpoint(host: "10.0.0.5", port: 5002))?.id, bookID)
        XCTAssertEqual(shared.pairedMac(named: "Other Mac", pairedVia: YapSyncEndpoint(host: "10.0.0.5", port: 5001))?.id, studioID)
        XCTAssertEqual(shared.pairedMac(named: "other mac", pairedVia: YapSyncEndpoint(host: "10.9.9.9"))?.id, bookID, "found by name at a new address")
        XCTAssertNil(shared.pairedMac(named: "Brand New Mac", pairedVia: YapSyncEndpoint(host: "10.0.0.5", port: 5003)))

        var again = studio()
        again.notePairing(via: YapSyncEndpoint(host: "studio.tailnet.ts.net", port: 5000), reportedHost: "192.168.1.44", reportedPort: 5000)
        XCTAssertEqual(again.manualHost, "studio.tailnet.ts.net")
        XCTAssertEqual(again.manualPort, 5000)
        XCTAssertEqual(again.lastHost, "192.168.1.44")
        XCTAssertEqual(again.port, 5000)
        XCTAssertEqual(again.bonjourServiceName, "Mac Studio", "what was known before is kept")
        XCTAssertEqual(again.lastWorkingEndpoint, YapSyncEndpoint(host: "studio.tailnet.ts.net", port: 5000))
        state.upsertPairedMac(again, makePrimary: false)
        XCTAssertEqual(state.macs.count, 2)
        XCTAssertEqual(state.primaryMac?.id, studioID, "it was the primary and stays the primary")
        XCTAssertEqual(state.fallbackEndpoint, YapSyncEndpoint(host: "192.168.1.44", port: 5000))

        // Every address a Mac has, the last one that worked first, none twice.
        XCTAssertEqual(again.endpointCandidates(), [
            YapSyncEndpoint(host: "studio.tailnet.ts.net", port: 5000),
            YapSyncEndpoint(bonjourName: "Mac Studio"),
            YapSyncEndpoint(host: "192.168.1.44", port: 5000)
        ])

        state.resetPairing()
        XCTAssertFalse(state.isPaired)
        XCTAssertTrue(state.macs.isEmpty, "resetting forgets every Mac")
    }

    func testComputePriorityOrder() {
        let macs = [studio(), book(), YapPairedMac(id: miniID, macName: "Mac mini", token: "t", pairedAt: Date(timeIntervalSince1970: 500))]
        // Named Macs first, in the order given; the rest by when they were paired.
        XCTAssertEqual(YapComputeRouter.ordered(macs, priority: [bookID]).map(\.id), [bookID, miniID, studioID])
        XCTAssertEqual(YapComputeRouter.ordered(macs, priority: [studioID, bookID, miniID]).map(\.id), [studioID, bookID, miniID])
        XCTAssertEqual(YapComputeRouter.ordered(macs, priority: []).map(\.id), [miniID, studioID, bookID])
        XCTAssertEqual(YapComputeRouter.ordered(macs, priority: [bookID, UUID(), bookID, studioID]).map(\.id), [bookID, studioID, miniID])

        var preference = YapComputePreference(mode: .specificMac(miniID), macPriorityOrder: [miniID, bookID])
        preference.prune(to: [studio(), book()])
        XCTAssertEqual(preference.macPriorityOrder, [bookID, studioID], "a Mac that was unpaired drops out; a new one joins the end")
        XCTAssertEqual(preference.mode, .automatic, "the chosen Mac is gone, so the choice is too")

        var kept = YapComputePreference(mode: .specificMac(bookID))
        kept.prune(to: [studio(), book()])
        XCTAssertEqual(kept.mode, .specificMac(bookID))
        XCTAssertEqual(kept.macPriorityOrder, [studioID, bookID])
    }

    func testTailscaleAutoFillForAnAdditionalMac() {
        var mac = YapPairedMac(id: bookID, macName: "MacBook", port: 5000)
        XCTAssertTrue(YapTailscaleAutoFill.apply(reported: " 100.64.0.9 ", mac: &mac))
        XCTAssertEqual(mac.manualHost, "100.64.0.9")
        XCTAssertEqual(mac.manualPort, 5000, "the Mac's own port is used when the report has none")
        XCTAssertEqual(mac.autoFilledTailscaleHost, "100.64.0.9")
        XCTAssertFalse(YapTailscaleAutoFill.apply(reported: "100.64.0.9", mac: &mac), "the same report changes nothing")
        XCTAssertTrue(YapTailscaleAutoFill.apply(reported: "100.70.0.2", mac: &mac), "a newer report replaces what Yap filled in")

        mac.manualHost = "typed.example.com"
        XCTAssertFalse(YapTailscaleAutoFill.apply(reported: "100.80.0.3", mac: &mac), "a typed host is left alone")
        XCTAssertEqual(mac.manualHost, "typed.example.com")
        XCTAssertFalse(YapTailscaleAutoFill.apply(reported: nil, mac: &mac))
        XCTAssertFalse(YapTailscaleAutoFill.apply(reported: "not a host", mac: &mac))
    }

    // MARK: - Routing

    func testRoutingAutomaticAsksEveryEnabledMacInPriorityOrder() {
        var off = book()
        off.computeEnabled = false
        let mini = YapPairedMac(id: miniID, macName: "Mac mini", token: "", pairedAt: Date(timeIntervalSince1970: 500))

        let both = YapComputeRouter.route(
            preference: YapComputePreference(mode: .automatic, macPriorityOrder: [bookID, studioID]),
            pairedMacs: [studio(), book()]
        )
        XCTAssertEqual(both.macs.map(\.id), [bookID, studioID])
        XCTAssertTrue(both.fallsBackToDevice)
        XCTAssertTrue(both.usesMac)

        let filtered = YapComputeRouter.route(
            preference: YapComputePreference(mode: .automatic),
            pairedMacs: [studio(), off, mini]
        )
        XCTAssertEqual(filtered.macs.map(\.id), [studioID], "a Mac switched off for compute, or without a token, is never asked")

        let none = YapComputeRouter.route(preference: YapComputePreference(), pairedMacs: [])
        XCTAssertFalse(none.usesMac)
        XCTAssertTrue(none.fallsBackToDevice)
    }

    func testRoutingSpecificMacWithAndWithoutFallbackAndThisDeviceOnly() {
        let macs = [studio(), book()]

        let specific = YapComputeRouter.route(preference: YapComputePreference(mode: .specificMac(bookID)), pairedMacs: macs)
        XCTAssertEqual(specific.macs.map(\.id), [bookID], "only the chosen Mac, whatever the priority order")
        XCTAssertTrue(specific.fallsBackToDevice, "falling back is the default")

        let strict = YapComputeRouter.route(
            preference: YapComputePreference(mode: .specificMac(bookID), fallbackToDeviceIfUnavailable: false),
            pairedMacs: macs
        )
        XCTAssertEqual(strict.macs.map(\.id), [bookID])
        XCTAssertFalse(strict.fallsBackToDevice)

        // The chosen Mac was unpaired or switched off: the iPhone does the work, and
        // nothing is left waiting on a Mac that cannot answer.
        let gone = YapComputeRouter.route(
            preference: YapComputePreference(mode: .specificMac(miniID), fallbackToDeviceIfUnavailable: false),
            pairedMacs: macs
        )
        XCTAssertFalse(gone.usesMac)
        XCTAssertTrue(gone.fallsBackToDevice)

        let local = YapComputeRouter.route(preference: YapComputePreference(mode: .thisDeviceOnly), pairedMacs: macs)
        XCTAssertFalse(local.usesMac, "This iPhone Only never names a Mac")
        XCTAssertTrue(local.fallsBackToDevice)
    }

    func testComputeBadgeAndModeTitles() {
        let macs = [studio(), book()]
        let auto = YapComputePreference(mode: .automatic, macPriorityOrder: [studioID, bookID])
        XCTAssertEqual(YapComputeRouter.badge(preference: auto, pairedMacs: macs), "Auto · Mac Studio")
        // Going by the last check: the first Mac in the order that is actually there.
        XCTAssertEqual(YapComputeRouter.badge(preference: auto, pairedMacs: macs, reachable: [bookID]), "Auto · Raj’s MacBook Pro")
        XCTAssertEqual(YapComputeRouter.badge(preference: auto, pairedMacs: macs, reachable: []), "This iPhone")
        XCTAssertEqual(YapComputeRouter.badge(preference: auto, pairedMacs: []), "This iPhone")
        XCTAssertEqual(
            YapComputeRouter.badge(preference: YapComputePreference(mode: .specificMac(bookID)), pairedMacs: macs),
            "Raj’s MacBook Pro"
        )
        XCTAssertEqual(
            YapComputeRouter.badge(preference: YapComputePreference(mode: .thisDeviceOnly), pairedMacs: macs),
            "This iPhone"
        )

        XCTAssertEqual(YapComputeMode.automatic.title, "Automatic")
        XCTAssertEqual(YapComputeMode.specificMac(studioID).title, "Specific Mac")
        XCTAssertEqual(YapComputeMode.thisDeviceOnly.title, "This iPhone Only")
    }

    func testComputePreferencePersistsAndDefaultsToAutomatic() throws {
        let (store, cleanup) = makeStore()
        defer { cleanup() }

        let fresh = store.loadComputePreference()
        XCTAssertEqual(fresh.mode, .automatic)
        XCTAssertTrue(fresh.fallbackToDeviceIfUnavailable)
        XCTAssertEqual(fresh.offloadAudioFormat, .automatic)
        XCTAssertTrue(fresh.macPriorityOrder.isEmpty)

        let chosen = YapComputePreference(
            mode: .specificMac(bookID),
            fallbackToDeviceIfUnavailable: false,
            macPriorityOrder: [bookID, studioID],
            offloadAudioFormat: .m4a
        )
        store.saveComputePreference(chosen)
        XCTAssertEqual(store.loadComputePreference(), chosen)

        store.saveComputePreference(YapComputePreference(mode: .thisDeviceOnly))
        XCTAssertEqual(store.loadComputePreference().mode, .thisDeviceOnly)

        // A specific Mac without its id cannot be honored, and anything unknown is Automatic.
        let broken = try JSONDecoder().decode(YapComputePreference.self, from: json(#"{"mode":{"kind":"specificMac"}}"#))
        XCTAssertEqual(broken.mode, .automatic)
        let future = try JSONDecoder().decode(YapComputePreference.self, from: json(#"{"mode":{"kind":"theCloud"},"offloadAudioFormat":"opus"}"#))
        XCTAssertEqual(future, YapComputePreference())
    }

    // MARK: - Audio

    func testOffloadAudioFormatBySizeAndByWhatTheMacReads() {
        let all = studio().capabilities
        XCTAssertEqual(YapOffloadAudioFormat.automatic.wireFormat(audioSeconds: 4, capabilities: all), .pcm16k)
        XCTAssertEqual(YapOffloadAudioFormat.automatic.wireFormat(audioSeconds: 12, capabilities: all), .pcm16k)
        XCTAssertEqual(YapOffloadAudioFormat.automatic.wireFormat(audioSeconds: 12.1, capabilities: all), .m4a)
        XCTAssertEqual(YapOffloadAudioFormat.automatic.wireFormat(audioSeconds: 120, capabilities: nil), .m4a)
        XCTAssertEqual(YapOffloadAudioFormat.m4a.wireFormat(audioSeconds: 2, capabilities: all), .m4a)
        XCTAssertEqual(YapOffloadAudioFormat.pcm16k.wireFormat(audioSeconds: 300, capabilities: all), .pcm16k)

        let wavOnly = YapMacComputeCapabilities(enabled: true, macName: "Mac", supportsAudioFormats: ["WAV"])
        XCTAssertEqual(YapOffloadAudioFormat.automatic.wireFormat(audioSeconds: 120, capabilities: wavOnly), .wav)
        // A Mac that lists nothing is sent the one format every build of it reads.
        let silent = YapMacComputeCapabilities(enabled: true, macName: "Mac")
        XCTAssertEqual(YapOffloadAudioFormat.automatic.wireFormat(audioSeconds: 120, capabilities: silent), .pcm16k)
    }

    func testPCMAndWAVEncoding() {
        let samples: [Float] = [0, 1, -1, 0.5, 2, -3, .nan]
        let pcm = YapComputeAudio.pcm16(samples)
        XCTAssertEqual(pcm.count, samples.count * 2)
        func sample(_ index: Int) -> Int16 {
            Int16(bitPattern: UInt16(pcm[index * 2]) | (UInt16(pcm[index * 2 + 1]) << 8))
        }
        XCTAssertEqual(sample(0), 0)
        XCTAssertEqual(sample(1), 32_767)
        XCTAssertEqual(sample(2), -32_767)
        XCTAssertEqual(sample(3), 16_384)
        XCTAssertEqual(sample(4), 32_767, "louder than full scale is clipped, not wrapped")
        XCTAssertEqual(sample(5), -32_767)
        XCTAssertEqual(sample(6), 0, "a sample that is not a number is silence")
        XCTAssertTrue(YapComputeAudio.pcm16([]).isEmpty)

        let wav = YapComputeAudio.wav(samples)
        XCTAssertEqual(wav.count, 44 + pcm.count)
        XCTAssertEqual(String(decoding: wav.prefix(4), as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: wav[8..<12], as: UTF8.self), "WAVE")
        XCTAssertEqual(UInt32(wav[24]) | (UInt32(wav[25]) << 8), 16_000, "16 kHz")
        XCTAssertEqual(wav[22], 1, "mono")
        XCTAssertEqual(wav[34], 16, "16-bit")
        XCTAssertEqual(wav.suffix(pcm.count), pcm)

        XCTAssertEqual(YapComputeAudio.seconds(sampleCount: 16_000 * 12), 12)
        // Twelve seconds of raw PCM, the most that is sent uncompressed, is under 400 KB.
        XCTAssertLessThan(16_000 * 2 * Int(YapOffloadAudioFormat.shortClipSeconds), 400_000)
    }

    // MARK: - Wire Models

    func testDecodingCapabilities() throws {
        let full = try JSONDecoder().decode(
            YapMacComputeCapabilities.self,
            from: json("""
            {"enabled":true,"macName":"Raj’s MacBook Pro","macModel":"Apple Silicon Mac","asrModel":"Parakeet TDT v3",\
            "asrReady":true,"formatterReady":true,"repairReady":true,"llmModel":"Gemma 4 E2B (MLX)","llmRunning":true,\
            "llmInstalled":true,"supportsAudioFormats":["m4a","wav","pcm16k"]}
            """)
        )
        XCTAssertTrue(full.enabled)
        XCTAssertEqual(full.macName, "Raj’s MacBook Pro")
        XCTAssertEqual(full.macModel, "Apple Silicon Mac")
        XCTAssertEqual(full.asrModel, "Parakeet TDT v3")
        XCTAssertTrue(full.asrReady && full.formatterReady && full.repairReady)
        XCTAssertEqual(full.llmModel, "Gemma 4 E2B (MLX)")
        XCTAssertTrue(full.llmRunning && full.llmInstalled)
        XCTAssertEqual(full.supportsAudioFormats, ["m4a", "wav", "pcm16k"])
        XCTAssertTrue(full.isUsable)
        XCTAssertEqual(full.modelSummary, "Parakeet TDT v3 · Gemma 4 E2B (MLX)")
        XCTAssertTrue(full.supports(.m4a) && full.supports(.wav) && full.supports(.pcm16k))
        XCTAssertEqual(try JSONDecoder().decode(YapMacComputeCapabilities.self, from: JSONEncoder().encode(full)), full)

        // The summary a sync response carries may say much less.
        let sparse = try JSONDecoder().decode(YapMacComputeCapabilities.self, from: json(#"{"enabled":true}"#))
        XCTAssertTrue(sparse.isUsable, "a Mac that only says it is on is taken at its word")
        XCTAssertEqual(sparse.macName, "Mac")
        XCTAssertEqual(sparse.modelSummary, "")
        XCTAssertTrue(sparse.supports(.pcm16k))
        XCTAssertFalse(sparse.supports(.m4a))

        let off = try JSONDecoder().decode(YapMacComputeCapabilities.self, from: json(#"{"enabled":false,"asrReady":true,"llmModel":7}"#))
        XCTAssertFalse(off.isUsable)
        XCTAssertNil(off.llmModel, "a field of the wrong kind costs that field only")
        let loading = try JSONDecoder().decode(YapMacComputeCapabilities.self, from: json(#"{"enabled":true,"asrReady":false}"#))
        XCTAssertFalse(loading.isUsable)
        let empty = try JSONDecoder().decode(YapMacComputeCapabilities.self, from: json("{}"))
        XCTAssertFalse(empty.enabled)
    }

    func testDecodingTranscribeAndPolishResponses() throws {
        let transcript = try JSONDecoder().decode(YapComputeTranscribeResponse.self, from: json(okTranscript))
        XCTAssertEqual(transcript.rawText, "um ship it at 3 wait no 4")
        XCTAssertEqual(transcript.formattedText, "Ship it at 4.")
        XCTAssertEqual(transcript.macName, "Mac Studio")
        XCTAssertEqual(transcript.asrModel, "Parakeet TDT v3")
        XCTAssertEqual(transcript.llmModel, "Gemma 4 E2B (MLX)")
        XCTAssertTrue(transcript.polishApplied)
        XCTAssertEqual(transcript.audioSeconds, 18.4)
        XCTAssertEqual(transcript.timingsMs, YapComputeTimings(decode: 8, asr: 185, neural: 19, polish: 190, total: 412))

        // Fractional timings, and an answer with only one of the two texts.
        let loose = try JSONDecoder().decode(
            YapComputeTranscribeResponse.self,
            from: json(#"{"rawText":"hello there","timingsMs":{"asr":184.6,"total":"n/a"}}"#)
        )
        XCTAssertEqual(loose.formattedText, "hello there")
        XCTAssertEqual(loose.timingsMs?.asr, 185)
        XCTAssertNil(loose.timingsMs?.total)
        XCTAssertFalse(loose.polishApplied)
        XCTAssertNil(loose.macName)
        XCTAssertThrowsError(try JSONDecoder().decode(YapComputeTranscribeResponse.self, from: json(#"{"macName":"Mac"}"#)))

        let polish = try JSONDecoder().decode(
            YapComputePolishResponse.self,
            from: json(#"{"formattedText":"Ship it at 4.","polished":true,"macName":"Mac Studio","llmModel":"Gemma 4 E2B (MLX)","ms":180}"#)
        )
        XCTAssertEqual(polish, YapComputePolishResponse(
            formattedText: "Ship it at 4.", polished: true, macName: "Mac Studio", llmModel: "Gemma 4 E2B (MLX)", ms: 180
        ))
        let plain = try JSONDecoder().decode(YapComputePolishResponse.self, from: json(#"{"formattedText":"As it was.","ms":12.4}"#))
        XCTAssertFalse(plain.polished)
        XCTAssertEqual(plain.ms, 12)
        XCTAssertThrowsError(try JSONDecoder().decode(YapComputePolishResponse.self, from: json(#"{"polished":true}"#)))
    }

    func testPingAndSyncResponseCarryCompute() throws {
        let withCompute = try JSONDecoder().decode(YapSyncPing.self, from: json(ping))
        XCTAssertEqual(withCompute.computeAvailable, true)
        XCTAssertTrue(withCompute.isYap)
        let older = try JSONDecoder().decode(YapSyncPing.self, from: json(#"{"app":"yap","version":1,"macName":"Mac","pairingActive":true}"#))
        XCTAssertNil(older.computeAvailable, "a Mac from before compute does not say")
        XCTAssertTrue(older.pairingActive)

        let sync = try JSONDecoder().decode(
            YapSyncResponse.self,
            from: json(#"{"serverTime":5,"macName":"Mac Studio","compute":{"enabled":true,"asrModel":"Parakeet TDT v3","llmModel":"Gemma 4 E2B (MLX)"}}"#)
        )
        XCTAssertEqual(sync.compute?.modelSummary, "Parakeet TDT v3 · Gemma 4 E2B (MLX)")
        XCTAssertEqual(sync.serverTime, 5)
        let plain = try JSONDecoder().decode(YapSyncResponse.self, from: json(#"{"serverTime":5,"macName":"Mac Studio"}"#))
        XCTAssertNil(plain.compute)
        // A summary Yap cannot read costs the summary, never the sync.
        let odd = try JSONDecoder().decode(YapSyncResponse.self, from: json(#"{"serverTime":5,"macName":"Mac Studio","compute":"yes"}"#))
        XCTAssertNil(odd.compute)
        XCTAssertEqual(odd.macName, "Mac Studio")
    }

    func testTranscribeAndPolishRequestsOnTheWire() throws {
        var settings = YapSettings()
        settings.formatting.removeFillerWords = false
        settings.formatting.cleanSelfRepairs = true
        settings.smartRewriteEnabled = true
        let requestID = UUID(uuidString: "DDDDDDDD-DDDD-4DDD-8DDD-DDDDDDDDDDDD")!
        let body = YapComputeTranscribeRequest(
            requestId: requestID,
            format: .m4a,
            audio: Data([1, 2, 3]),
            settings: settings,
            style: .email
        )
        let http = try YapMacComputeAPI.transcribeRequest(token: "tok", body: body)
        XCTAssertEqual(http.method, "POST")
        XCTAssertEqual(http.path, "/v1/compute/transcribe")
        XCTAssertEqual(http.headers["Authorization"], "Bearer tok")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: http.body) as? [String: Any])
        XCTAssertEqual(object["requestId"] as? String, requestID.uuidString)
        XCTAssertEqual(object["format"] as? String, "m4a")
        XCTAssertEqual(object["sampleRate"] as? Int, 16_000)
        XCTAssertEqual(object["audioBase64"] as? String, "AQID")
        XCTAssertEqual(object["style"] as? String, "email")
        XCTAssertEqual(object["removeFillers"] as? Bool, false)
        XCTAssertEqual(object["cleanRestarts"] as? Bool, true)
        XCTAssertEqual(object["smartPunctuation"] as? Bool, true)
        XCTAssertEqual(object["autoCapitalization"] as? Bool, true)
        // The polish needs all three switches, exactly as on this iPhone.
        XCTAssertEqual(object["enablePolish"] as? Bool, false)
        XCTAssertEqual(Set(object.keys), [
            "requestId", "format", "sampleRate", "audioBase64", "style", "removeFillers",
            "cleanRestarts", "smartPunctuation", "autoCapitalization", "enablePolish"
        ])
        XCTAssertEqual(YapComputeTranscribeRequest(requestId: requestID, format: .pcm16k, audio: Data(), settings: YapSettings()).enablePolish, true)

        let capabilities = YapMacComputeAPI.capabilitiesRequest(token: "tok")
        XCTAssertEqual(capabilities.method, "GET")
        XCTAssertEqual(capabilities.path, "/v1/compute/capabilities")
        XCTAssertEqual(capabilities.headers["Authorization"], "Bearer tok")

        let polish = try YapMacComputeAPI.polishRequest(token: "tok", body: YapComputePolishRequest(text: "ship it", style: "chat"))
        XCTAssertEqual(polish.path, "/v1/compute/polish")
        let polishBody = try XCTUnwrap(JSONSerialization.jsonObject(with: polish.body) as? [String: String])
        XCTAssertEqual(polishBody, ["text": "ship it", "style": "chat"])
    }

    func testStatusCodesBecomeTheRightFailure() {
        XCTAssertNil(YapMacComputeAPI.failure(for: answer(200, "{}")))
        XCTAssertEqual(YapMacComputeAPI.failure(for: answer(403, #"{"code":"disabled","error":"Compute is off"}"#)), .disabled)
        XCTAssertEqual(YapMacComputeAPI.failure(for: answer(403, "")), .disabled)
        XCTAssertEqual(YapMacComputeAPI.failure(for: answer(503, #"{"code":"busy"}"#)), .busy)
        XCTAssertEqual(YapMacComputeAPI.failure(for: answer(503, "Service Unavailable")), .busy)
        XCTAssertEqual(YapMacComputeAPI.failure(for: answer(429, "")), .busy)
        XCTAssertEqual(YapMacComputeAPI.failure(for: answer(500, #"{"code":"BUSY"}"#)), .busy, "the code says more than the status")
        XCTAssertEqual(YapMacComputeAPI.failure(for: answer(401, "")), .unauthorized)
        XCTAssertEqual(YapMacComputeAPI.failure(for: answer(404, "")), .unsupported, "a Mac from before compute")
        XCTAssertEqual(YapMacComputeAPI.failure(for: answer(504, "")), .timeout)
        XCTAssertEqual(YapMacComputeAPI.failure(for: answer(500, "")), .server(500))

        XCTAssertEqual(YapMacComputeAPI.failure(for: YapPeerSyncError.timedOut), .timeout)
        XCTAssertEqual(YapMacComputeAPI.failure(for: YapPeerSyncError.unreachable("no route")), .unreachable)
        XCTAssertEqual(YapMacComputeAPI.failure(for: CancellationError()), .unreachable)

        let good = YapMacComputeAPI.decode(YapComputeTranscribeResponse.self, from: answer(200, okTranscript))
        XCTAssertEqual(try? good.get().formattedText, "Ship it at 4.")
        let garbled = YapMacComputeAPI.decode(YapComputeTranscribeResponse.self, from: answer(200, "<html>"))
        XCTAssertEqual(garbled, .failure(.badResponse))

        XCTAssertEqual(YapComputeFailure.disabled.logValue, "disabled")
        XCTAssertEqual(YapComputeFailure.busy.logValue, "busy")
        XCTAssertEqual(YapComputeFailure.timeout.logValue, "timeout")
        XCTAssertEqual(YapComputeFailure.server(500).logValue, "http_500")
    }

    // MARK: - Offloading a Dictation

    func testOffloadReturnsTheMacsTextAndSaysWhoProcessedIt() async {
        let transport = HostTransport { [ping, okTranscript] _, request in
            request.path == "/v1/ping"
                ? YapHTTPResponse(status: 200, body: Data(ping.utf8))
                : YapHTTPResponse(status: 200, body: Data(okTranscript.utf8))
        }
        let route = YapComputeRouter.route(preference: YapComputePreference(), pairedMacs: [studio()])
        let report = await offloader(transport).run(route: route, audioSeconds: 4, settings: YapSettings(), encode: pcmOnly)

        guard case .processed(let result) = report.outcome else {
            return XCTFail("expected the Mac's answer, got \(report.outcome)")
        }
        XCTAssertEqual(result.rawText, "um ship it at 3 wait no 4")
        XCTAssertEqual(result.formattedText, "Ship it at 4.")
        XCTAssertEqual(result.macID, studioID)
        XCTAssertEqual(result.processedBy, "Mac Studio · Gemma 4 E2B")
        XCTAssertEqual(result.transport, .wifi)
        XCTAssertEqual(result.audioSeconds, 18.4)
        XCTAssertEqual(result.timings?.total, 412)
        XCTAssertTrue(report.attempts.isEmpty)
        XCTAssertEqual(report.targetCount, 1)
        XCTAssertEqual(report.logResult, "ok")
        XCTAssertEqual(report.logTransport, "wifi")
        XCTAssertEqual(report.reachedEndpoints[studioID]?.kind, .bonjour)

        // A short clip goes as raw PCM, sent once, over the address that answered the ping.
        XCTAssertEqual(transport.paths.filter { $0 == "/v1/compute/transcribe" }.count, 1)
        XCTAssertEqual(transport.transcribeBodies.first?.format, "pcm16k")
        XCTAssertEqual(transport.transcribeBodies.first?.audioBase64, Data("audio-pcm16k".utf8).base64EncodedString())
    }

    func testDisabledMacHandsOnToTheNextMac() async {
        // The Mac Studio has compute switched off; the MacBook takes the dictation.
        let transport = HostTransport { [ping, okTranscript] host, request in
            if request.path == "/v1/ping" { return YapHTTPResponse(status: 200, body: Data(ping.utf8)) }
            let isStudio = host == "Mac Studio" || host == "192.168.1.20"
            return isStudio
                ? YapHTTPResponse(status: 403, body: Data(#"{"code":"disabled"}"#.utf8))
                : YapHTTPResponse(status: 200, body: Data(okTranscript.replacingOccurrences(of: "Mac Studio", with: "Raj’s MacBook Pro").utf8))
        }
        let route = YapComputeRouter.route(
            preference: YapComputePreference(macPriorityOrder: [studioID, bookID]),
            pairedMacs: [studio(), book()]
        )
        let report = await offloader(transport).run(route: route, audioSeconds: 4, settings: YapSettings(), encode: pcmOnly)

        XCTAssertEqual(report.outcome.result?.macID, bookID)
        XCTAssertEqual(report.outcome.result?.processedBy, "Raj’s MacBook Pro · Gemma 4 E2B")
        XCTAssertEqual(report.attempts.map(\.macID), [studioID])
        XCTAssertEqual(report.attempts.map(\.failure), [.disabled])
        XCTAssertEqual(report.targetCount, 2)
        XCTAssertEqual(report.logResult, "ok")
        XCTAssertEqual(transport.paths.filter { $0 == "/v1/compute/transcribe" }.count, 2)
    }

    func testBusyDisabledAndUnreachableAllFallBackToThisIPhone() async {
        // 503 busy.
        let busy = HostTransport { [ping] _, request in
            request.path == "/v1/ping"
                ? YapHTTPResponse(status: 200, body: Data(ping.utf8))
                : YapHTTPResponse(status: 503, body: Data(#"{"code":"busy"}"#.utf8))
        }
        let route = YapComputeRouter.route(preference: YapComputePreference(), pairedMacs: [studio(), book()])
        var report = await offloader(busy).run(route: route, audioSeconds: 4, settings: YapSettings(), encode: pcmOnly)
        XCTAssertEqual(report.outcome, .runOnDevice, "no error: the iPhone does the work")
        XCTAssertNil(report.outcome.result)
        XCTAssertEqual(report.attempts.map(\.failure), [.busy, .busy], "every Mac was asked before giving up")
        XCTAssertEqual(report.logResult, "busy")

        // 403 disabled.
        let disabled = HostTransport { [ping] _, request in
            request.path == "/v1/ping"
                ? YapHTTPResponse(status: 200, body: Data(ping.utf8))
                : YapHTTPResponse(status: 403, body: Data(#"{"code":"disabled"}"#.utf8))
        }
        report = await offloader(disabled).run(route: route, audioSeconds: 4, settings: YapSettings(), encode: pcmOnly)
        XCTAssertEqual(report.outcome, .runOnDevice)
        XCTAssertEqual(report.logResult, "disabled")

        // Nothing answers at all: no audio is ever sent.
        let dead = HostTransport { _, _ in throw YapPeerSyncError.unreachable("no route") }
        report = await offloader(dead).run(route: route, audioSeconds: 4, settings: YapSettings(), encode: pcmOnly)
        XCTAssertEqual(report.outcome, .runOnDevice)
        XCTAssertEqual(report.attempts.map(\.failure), [.unreachable, .unreachable])
        XCTAssertEqual(report.logResult, "fallback_local")
        XCTAssertFalse(dead.paths.contains("/v1/compute/transcribe"))

        // It took the audio and then never answered.
        let slow = HostTransport { [ping] _, request in
            if request.path == "/v1/ping" { return YapHTTPResponse(status: 200, body: Data(ping.utf8)) }
            throw YapPeerSyncError.timedOut
        }
        report = await offloader(slow).run(route: route, audioSeconds: 4, settings: YapSettings(), encode: pcmOnly)
        XCTAssertEqual(report.outcome, .runOnDevice)
        XCTAssertEqual(report.logResult, "timeout")

        // A token the Mac no longer accepts is reported, so the app can say "Pair again".
        let revoked = HostTransport { [ping] _, request in
            request.path == "/v1/ping"
                ? YapHTTPResponse(status: 200, body: Data(ping.utf8))
                : YapHTTPResponse(status: 401, body: Data())
        }
        report = await offloader(revoked).run(route: route, audioSeconds: 4, settings: YapSettings(), encode: pcmOnly)
        XCTAssertEqual(report.outcome, .runOnDevice)
        XCTAssertEqual(report.unauthorizedMacIDs, [studioID, bookID])
    }

    func testThisDeviceOnlyAndNoMacsNeverTouchTheNetwork() async {
        let transport = HostTransport { _, _ in
            XCTFail("nothing may be sent")
            return YapHTTPResponse(status: 200)
        }
        let local = YapComputeRouter.route(preference: YapComputePreference(mode: .thisDeviceOnly), pairedMacs: [studio(), book()])
        var report = await offloader(transport).run(route: local, audioSeconds: 4, settings: YapSettings(), encode: { _ in
            XCTFail("nothing is encoded either")
            return nil
        })
        XCTAssertEqual(report.outcome, .runOnDevice)
        XCTAssertEqual(report.targetCount, 0)
        XCTAssertEqual(report.ms, 0)

        let unpaired = YapComputeRouter.route(preference: YapComputePreference(), pairedMacs: [])
        report = await offloader(transport).run(route: unpaired, audioSeconds: 4, settings: YapSettings(), encode: pcmOnly)
        XCTAssertEqual(report.outcome, .runOnDevice)
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testSpecificMacWithoutFallbackSaysSoInsteadOfRunningLocally() async {
        let dead = HostTransport { _, _ in throw YapPeerSyncError.unreachable("no route") }
        let strict = YapComputeRouter.route(
            preference: YapComputePreference(mode: .specificMac(bookID), fallbackToDeviceIfUnavailable: false),
            pairedMacs: [studio(), book()]
        )
        var report = await offloader(dead).run(route: strict, audioSeconds: 4, settings: YapSettings(), encode: pcmOnly)
        XCTAssertEqual(report.outcome, .unavailable(macName: "Raj’s MacBook Pro"))
        XCTAssertNil(report.outcome.result)
        XCTAssertEqual(dead.requests.map(\.host).filter { $0 == "Mac Studio" }, [], "the other Mac is not asked")

        // With the fallback on, which is the default, the same Mac being away is no error.
        let forgiving = YapComputeRouter.route(preference: YapComputePreference(mode: .specificMac(bookID)), pairedMacs: [studio(), book()])
        report = await offloader(dead).run(route: forgiving, audioSeconds: 4, settings: YapSettings(), encode: pcmOnly)
        XCTAssertEqual(report.outcome, .runOnDevice)
    }

    func testKnownRoutesSkipThePingAndKnownUnreachableMacsAreNotWaitedFor() async {
        let transport = HostTransport { [okTranscript] _, request in
            XCTAssertNotEqual(request.path, "/v1/ping", "where the Macs are is already known")
            return YapHTTPResponse(status: 200, body: Data(okTranscript.utf8))
        }
        let route = YapComputeRouter.route(
            preference: YapComputePreference(macPriorityOrder: [bookID, studioID]),
            pairedMacs: [studio(), book()]
        )
        let known = YapSyncEndpoint(host: "192.168.1.20")
        let report = await offloader(transport).run(
            route: route,
            audioSeconds: 4,
            settings: YapSettings(),
            knownEndpoints: [studioID: known],
            unreachable: [bookID],
            encode: pcmOnly
        )
        XCTAssertEqual(report.outcome.result?.macID, studioID)
        XCTAssertEqual(report.attempts, [YapComputeAttempt(macID: bookID, failure: .unreachable)])
        XCTAssertEqual(transport.requests, [HostTransport.Sent(host: "192.168.1.20", path: "/v1/compute/transcribe")])
    }

    func testLongClipsGoAsAACAndFallBackToPCMWhenItCannotBeMade() async {
        let transport = HostTransport { [ping, okTranscript] _, request in
            request.path == "/v1/ping"
                ? YapHTTPResponse(status: 200, body: Data(ping.utf8))
                : YapHTTPResponse(status: 200, body: Data(okTranscript.utf8))
        }
        let route = YapComputeRouter.route(preference: YapComputePreference(), pairedMacs: [studio()])
        _ = await offloader(transport).run(route: route, audioSeconds: 90, settings: YapSettings(), encode: pcmOnly)
        XCTAssertEqual(transport.transcribeBodies.last?.format, "m4a")

        // No AAC encoder: the same dictation still goes, as PCM.
        let report = await offloader(transport).run(route: route, audioSeconds: 90, settings: YapSettings()) { format in
            format == .m4a ? nil : Data("pcm".utf8)
        }
        XCTAssertNotNil(report.outcome.result)
        XCTAssertEqual(transport.transcribeBodies.last?.format, "pcm16k")

        XCTAssertEqual(YapComputeTiming.budget(audioSeconds: 4), 8)
        XCTAssertEqual(YapComputeTiming.budget(audioSeconds: 15), 8)
        XCTAssertEqual(YapComputeTiming.budget(audioSeconds: 25), 10, accuracy: 0.001)
        XCTAssertEqual(YapComputeTiming.budget(audioSeconds: 600), YapComputeTiming.maximumBudget)
        XCTAssertEqual(YapComputeTiming.connectTimeout, 1.0)
    }

    func testOffloadLogLineSaysNothingThatWasSaid() {
        let result = YapRemoteComputeResult(
            rawText: "the secret plan", formattedText: "The secret plan.", macID: studioID, macName: "Mac Studio",
            transport: .tailscale, processedBy: "Mac Studio · Gemma 4 E2B"
        )
        let ok = YapComputeOffloadReport(outcome: .processed(result), targetCount: 2, ms: 412, audioSeconds: 18.44)
        let fields = Dictionary(uniqueKeysWithValues: ok.logFields.map { ($0.key, $0.value) })
        XCTAssertEqual(fields["target"] as? Int, 2)
        XCTAssertEqual(fields["transport"] as? String, "tailscale")
        XCTAssertEqual(fields["result"] as? String, "ok")
        XCTAssertEqual(fields["ms"] as? Int, 412)
        XCTAssertEqual(fields["audio_s"] as? Double, 18.4)
        let line = ok.logFields.map { "\($0.key)=\($0.value.map { "\($0)" } ?? "")" }.joined(separator: " ")
        XCTAssertFalse(line.lowercased().contains("secret"))
        XCTAssertFalse(line.contains("Mac Studio"), "no names either")

        let fallback = YapComputeOffloadReport(
            outcome: .runOnDevice,
            attempts: [YapComputeAttempt(macID: studioID, failure: .unreachable), YapComputeAttempt(macID: bookID, failure: .busy, transport: .wifi)],
            targetCount: 2
        )
        XCTAssertEqual(fallback.logResult, "busy")
        XCTAssertEqual(fallback.logTransport, "wifi")
        XCTAssertEqual(YapComputeOffloadReport(outcome: .runOnDevice).logResult, "fallback_local")
    }

    // MARK: - Checking a Mac

    func testProbeMeasuresLatencyAndReadsCapabilities() async {
        let capabilities = """
        {"enabled":true,"macName":"Mac Studio","asrModel":"Parakeet TDT v3","asrReady":true,\
        "llmModel":"Gemma 4 E2B (MLX)","llmRunning":true,"llmInstalled":true,"supportsAudioFormats":["m4a","wav","pcm16k"]}
        """
        let transport = HostTransport { [ping] _, request in
            request.path == "/v1/ping"
                ? YapHTTPResponse(status: 200, body: Data(ping.utf8))
                : YapHTTPResponse(status: 200, body: Data(capabilities.utf8))
        }
        // The clock moves 28 ms between asking and the answer.
        let clock = Clock(times: [0, 10, 10.028, 10.028])
        let result = await YapMacComputeAPI(transport: transport).probe(studio(), reachTimeout: 0.2, now: { clock.next() })
        XCTAssertTrue(result.isReachable)
        XCTAssertTrue(result.isReady)
        XCTAssertEqual(result.latencyMs, 28)
        XCTAssertEqual(result.transport, .wifi)
        XCTAssertEqual(result.pill, "Wi-Fi · 28 ms")
        XCTAssertEqual(result.status, "Ready")
        XCTAssertEqual(result.readout, "Mac Studio · Ready · 28 ms · Gemma 4 E2B (MLX)")
        XCTAssertEqual(result.capabilities?.modelSummary, "Parakeet TDT v3 · Gemma 4 E2B (MLX)")
        XCTAssertTrue(transport.paths.contains("/v1/compute/capabilities"))
    }

    func testProbeOfAMacThatIsAwayOffOrTooOld() async {
        let dead = HostTransport { _, _ in throw YapPeerSyncError.unreachable("no route") }
        let away = await YapMacComputeAPI(transport: dead).probe(studio(), reachTimeout: 0.1)
        XCTAssertFalse(away.isReachable)
        XCTAssertFalse(away.isReady)
        XCTAssertEqual(away.pill, "Offline")
        XCTAssertEqual(away.failure, .unreachable)
        XCTAssertEqual(away.readout, "Mac Studio · Offline")

        let off = HostTransport { [ping] _, request in
            request.path == "/v1/ping"
                ? YapHTTPResponse(status: 200, body: Data(ping.utf8))
                : YapHTTPResponse(status: 403, body: Data(#"{"code":"disabled"}"#.utf8))
        }
        let disabled = await YapMacComputeAPI(transport: off).probe(studio(), reachTimeout: 0.1)
        XCTAssertTrue(disabled.isReachable, "it is there; it just is not offering compute")
        XCTAssertFalse(disabled.isReady)
        XCTAssertEqual(disabled.failure, .disabled)
        XCTAssertEqual(disabled.status, "Compute is off on this Mac")
        XCTAssertTrue(disabled.pill.hasPrefix("Wi-Fi"))

        let old = HostTransport { [ping] _, request in
            request.path == "/v1/ping"
                ? YapHTTPResponse(status: 200, body: Data(ping.utf8))
                : YapHTTPResponse(status: 404, body: Data())
        }
        let unsupported = await YapMacComputeAPI(transport: old).probe(studio(), reachTimeout: 0.1)
        XCTAssertEqual(unsupported.failure, .unsupported)
        XCTAssertEqual(unsupported.status, "Update Yap on this Mac")

        // Without a token nothing is sent at all.
        let silent = HostTransport { _, _ in
            XCTFail("nothing may be sent")
            return YapHTTPResponse(status: 200)
        }
        let unpaired = await YapMacComputeAPI(transport: silent).probe(studio(token: ""), reachTimeout: 0.1)
        XCTAssertEqual(unpaired.failure, .unauthorized)
        XCTAssertEqual(unpaired.status, "Pair again")
    }

    func testTransportIsWiFiOrTailscale() {
        XCTAssertEqual(YapComputeTransport.classify(YapSyncEndpoint(bonjourName: "Mac Studio")), .wifi)
        XCTAssertEqual(YapComputeTransport.classify(YapSyncEndpoint(host: "192.168.1.20")), .wifi)
        XCTAssertEqual(YapComputeTransport.classify(YapSyncEndpoint(host: "10.0.0.5")), .wifi)
        XCTAssertEqual(YapComputeTransport.classify(YapSyncEndpoint(host: "mac-studio.local")), .wifi)
        XCTAssertEqual(YapComputeTransport.classify(YapSyncEndpoint(host: "localhost")), .wifi)
        XCTAssertEqual(YapComputeTransport.classify(YapSyncEndpoint(host: "100.64.0.7")), .tailscale)
        XCTAssertEqual(YapComputeTransport.classify(YapSyncEndpoint(host: "100.127.255.1")), .tailscale)
        XCTAssertEqual(YapComputeTransport.classify(YapSyncEndpoint(host: "100.128.0.1")), .wifi, "just outside Tailscale's range")
        XCTAssertEqual(YapComputeTransport.classify(YapSyncEndpoint(host: "Mac-Studio.Tailnet.TS.net")), .tailscale)
        XCTAssertEqual(YapComputeTransport.classify(YapSyncEndpoint(host: "fd7a:115c:a1e0::7")), .tailscale)
        // A bare name typed for "Away From This Wi-Fi" is a MagicDNS name.
        var mac = studio()
        mac.manualHost = "mac-studio"
        XCTAssertEqual(YapComputeTransport.classify(YapSyncEndpoint(host: "mac-studio"), mac: mac), .tailscale)
        XCTAssertEqual(YapComputeTransport.classify(YapSyncEndpoint(host: "mac-studio")), .wifi)
        XCTAssertEqual(YapComputeTransport.wifi.label, "Wi-Fi")
        XCTAssertEqual(YapComputeTransport.tailscale.label, "Tailscale")
    }

    // MARK: - Where a Dictation Was Processed

    func testProcessedByLabels() {
        XCTAssertEqual(YapProcessedBy.onDevice(engine: .parakeetLocal), "This iPhone · Parakeet")
        XCTAssertEqual(YapProcessedBy.onDevice(engine: .appleOnDevice), "This iPhone · Apple Speech")
        XCTAssertEqual(
            YapProcessedBy.mac(name: "Mac Studio", asrModel: "Parakeet TDT v3", llmModel: "Gemma 4 E2B (MLX)", polishApplied: true),
            "Mac Studio · Gemma 4 E2B"
        )
        // Without a polish, the speech model had the last word.
        XCTAssertEqual(
            YapProcessedBy.mac(name: "Mac Studio", asrModel: "Parakeet TDT v3", llmModel: "Gemma 4 E2B (MLX)", polishApplied: false),
            "Mac Studio · Parakeet TDT v3"
        )
        XCTAssertEqual(YapProcessedBy.mac(name: " ", asrModel: nil, llmModel: nil, polishApplied: false), "Mac")
        XCTAssertEqual(YapProcessedBy.shortModel("Gemma 4 E2B (MLX)"), "Gemma 4 E2B")
        XCTAssertEqual(YapProcessedBy.shortModel("Parakeet TDT v3"), "Parakeet TDT v3")
        XCTAssertNil(YapProcessedBy.shortModel("  "))

        XCTAssertEqual(YapProcessedBy.detail("Mac Studio · Gemma 4 E2B"), "Processed on Mac Studio · Gemma 4 E2B")
        XCTAssertEqual(YapProcessedBy.detail("This iPhone · Parakeet"), "On this iPhone · Parakeet")
        XCTAssertEqual(YapProcessedBy.detail("This iPhone"), "On this iPhone")
        XCTAssertNil(YapProcessedBy.detail(nil), "a dictation from before this was kept says nothing")
        XCTAssertEqual(YapProcessedBy.macName("Mac Studio · Gemma 4 E2B"), "Mac Studio")
        XCTAssertNil(YapProcessedBy.macName("This iPhone · Parakeet"))
        XCTAssertNil(YapProcessedBy.macName(nil))
    }

    func testDictationItemKeepsProcessedByAndOlderHistoryStillReads() throws {
        let (store, cleanup) = makeStore()
        defer { cleanup() }

        let item = YapDictationItem(
            rawText: "um ship it", formattedText: "Ship it.", createdAt: Date(timeIntervalSince1970: 1_734_600_000),
            processedBy: "Mac Studio · Gemma 4 E2B"
        )
        store.appendDictation(item)
        XCTAssertEqual(store.loadHistory().first?.processedBy, "Mac Studio · Gemma 4 E2B")
        XCTAssertEqual(store.loadHistory().first, item)

        // History saved before the field existed.
        let older = try JSONDecoder().decode(
            YapDictationItem.self,
            from: json(#"{"id":"11111111-1111-4111-8111-111111111111","rawText":"x","formattedText":"X.","createdAt":0,"durationSeconds":1,"engineUsed":"parakeet_local","source":"keyboard"}"#)
        )
        XCTAssertNil(older.processedBy)
        XCTAssertEqual(older.formattedText, "X.")
        // A dictation that arrives from the Mac through sync was not processed here.
        XCTAssertNil(YapSyncDictation(id: "a", text: "Hi.", rawText: "hi", createdAt: 0, source: "mac", wordCount: 1).localItem.processedBy)
    }

    func testEachMacHasItsOwnToken() {
        let tokens = YapInMemoryTokenStore(token: "legacy")
        XCTAssertNil(tokens.loadToken(for: studioID))
        XCTAssertTrue(tokens.saveToken("studio", for: studioID))
        XCTAssertTrue(tokens.saveToken("book", for: bookID))
        XCTAssertEqual(tokens.loadToken(for: studioID), "studio")
        XCTAssertEqual(tokens.loadToken(for: bookID), "book")
        XCTAssertEqual(tokens.loadToken(), "legacy", "the token of the single-Mac build is left where it was")

        tokens.deleteToken(for: studioID)
        XCTAssertNil(tokens.loadToken(for: studioID))
        XCTAssertEqual(tokens.loadToken(for: bookID), "book", "unpairing one Mac leaves the other's token alone")
        tokens.deleteToken()
        XCTAssertNil(tokens.loadToken())
        XCTAssertEqual(tokens.loadToken(for: bookID), "book")
    }

    // MARK: - Onboarding

    func testOnboardingIsShownToSomeoneNewUntilTheyFinishIt() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }

        XCTAssertFalse(store.hasCompletedOnboarding)
        XCTAssertTrue(store.shouldPresentOnboardingAtLaunch())
        XCTAssertTrue(store.shouldPresentOnboardingAtLaunch(), "asking does not mark it as done for someone new")
        XCTAssertFalse(store.hasCompletedOnboarding)

        store.markOnboardingCompleted(now: Date(timeIntervalSince1970: 1_734_600_000))
        XCTAssertTrue(store.hasCompletedOnboarding)
        XCTAssertFalse(store.shouldPresentOnboardingAtLaunch())
        let state = store.loadOnboardingState()
        XCTAssertEqual(state.completedAt, 1_734_600_000)
        XCTAssertFalse(state.skippedForExistingUser)

        // Running the guide again from Settings keeps the first date.
        store.markOnboardingCompleted(now: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(store.loadOnboardingState().completedAt, 1_734_600_000)
    }

    func testOnboardingIsNeverForcedOnSomeoneAlreadyUsingYap() {
        // Someone with history.
        do {
            let (store, cleanup) = makeStore()
            defer { cleanup() }
            store.appendDictation(YapDictationItem(rawText: "hi", formattedText: "Hi."))
            XCTAssertFalse(store.shouldPresentOnboardingAtLaunch(now: Date(timeIntervalSince1970: 77)))
            let state = store.loadOnboardingState()
            XCTAssertTrue(state.hasCompletedOnboarding, "marked as done on the spot")
            XCTAssertTrue(state.skippedForExistingUser)
            XCTAssertEqual(state.completedAt, 77)
            // Deleting that history later does not bring the guide back.
            store.saveHistory([])
            XCTAssertFalse(store.shouldPresentOnboardingAtLaunch())
        }
        // Someone with a paired Mac, saved by a build that knew one Mac.
        do {
            let (store, cleanup) = makeStore()
            defer { cleanup() }
            var state = store.loadSyncState()
            state.isPaired = true
            state.macName = "Mac Studio"
            store.saveSyncState(state)
            XCTAssertFalse(store.shouldPresentOnboardingAtLaunch())
            XCTAssertTrue(store.hasCompletedOnboarding)
        }
        // Someone with Ambient turns, or who has had Yap Keyboard on screen.
        do {
            let (store, cleanup) = makeStore()
            defer { cleanup() }
            store.appendTurn(YapTranscriptTurn(speaker: "You", text: "Hello.", timestamp: Date(), source: .ambient))
            XCTAssertFalse(store.shouldPresentOnboardingAtLaunch())
        }
        do {
            let (store, cleanup) = makeStore()
            defer { cleanup() }
            store.saveKeyboardSetupStatus(YapKeyboardSetupStatus(hasFullAccess: true))
            XCTAssertFalse(store.shouldPresentOnboardingAtLaunch())
        }

        XCTAssertTrue(YapOnboardingPolicy.shouldPresentAtLaunch(state: YapOnboardingState(), isExistingUser: false))
        XCTAssertFalse(YapOnboardingPolicy.shouldPresentAtLaunch(state: YapOnboardingState(), isExistingUser: true))
        XCTAssertFalse(YapOnboardingPolicy.shouldPresentAtLaunch(
            state: YapOnboardingState(hasCompletedOnboarding: true), isExistingUser: false
        ))
        XCTAssertFalse(YapOnboardingPolicy.isExistingUser(hasHistory: false, hasTurns: false, hasPairedMac: false, hasUsedKeyboard: false))
    }

    func testOnboardingStateSavedByAnyBuildStillReads() throws {
        let empty = try JSONDecoder().decode(YapOnboardingState.self, from: json("{}"))
        XCTAssertEqual(empty, YapOnboardingState())
        let done = try JSONDecoder().decode(YapOnboardingState.self, from: json(#"{"hasCompletedOnboarding":true,"somethingNew":1}"#))
        XCTAssertTrue(done.hasCompletedOnboarding)
        XCTAssertNil(done.completedAt)
    }
}

/// Hands out a fixed list of times, one a call, then stays on the last.
private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var times: [TimeInterval]

    init(times: [TimeInterval]) {
        self.times = times
    }

    func next() -> Date {
        lock.lock()
        defer { lock.unlock() }
        let value = times.count > 1 ? times.removeFirst() : (times.first ?? 0)
        return Date(timeIntervalSince1970: value)
    }
}
