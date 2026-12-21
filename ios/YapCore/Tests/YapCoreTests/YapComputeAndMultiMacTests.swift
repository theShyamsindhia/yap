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

    /// A transport whose Macs take their time. It pays no attention to the timeout it is
    /// given: only being cancelled makes it stop early, which is what a deadline has to do
    /// to a Mac that has gone quiet. It remembers what it was asked, and what was cut off.
    private final class SlowTransport: YapSyncTransport, @unchecked Sendable {
        /// What a Mac does with the audio: wait this long, then answer or never answer.
        struct Behavior {
            var delay: TimeInterval
            var answer: YapHTTPResponse?
        }

        private let lock = NSLock()
        private var asked: [(host: String, timeout: TimeInterval, connectTimeout: TimeInterval)] = []
        private var cutOff: [String] = []
        private let ping: String
        private let behavior: @Sendable (String) -> Behavior

        init(ping: String, behavior: @escaping @Sendable (String) -> Behavior) {
            self.ping = ping
            self.behavior = behavior
        }

        /// The transcribe requests, in order: who was asked, and how long they were given.
        var transcribes: [(host: String, timeout: TimeInterval, connectTimeout: TimeInterval)] {
            lock.lock()
            defer { lock.unlock() }
            return asked
        }

        /// The Macs whose request was cancelled while they were still working.
        var cancelled: [String] {
            lock.lock()
            defer { lock.unlock() }
            return cutOff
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
            guard request.path == "/v1/compute/transcribe" else {
                return YapHTTPResponse(status: 200, body: Data(ping.utf8))
            }
            noteAsked(endpoint.name, timeout: timeout, connectTimeout: connectTimeout)
            let behavior = behavior(endpoint.name)
            do {
                try await Task.sleep(nanoseconds: UInt64(behavior.delay * 1_000_000_000))
            } catch {
                noteCutOff(endpoint.name)
                throw error
            }
            guard let answer = behavior.answer else { throw YapPeerSyncError.timedOut }
            return answer
        }

        private func noteAsked(_ host: String, timeout: TimeInterval, connectTimeout: TimeInterval) {
            lock.lock()
            defer { lock.unlock() }
            asked.append((host, timeout, connectTimeout))
        }

        private func noteCutOff(_ host: String) {
            lock.lock()
            defer { lock.unlock() }
            cutOff.append(host)
        }
    }

    private func isStudio(_ host: String) -> Bool {
        host == "Mac Studio" || host == "192.168.1.20"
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
        // Both of its addresses answer the ping at once, so either may be the one that was
        // used: what matters is that it is one of this Mac's own.
        XCTAssertTrue(report.reachedEndpoints[studioID].map(studio().isReached(at:)) ?? false)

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

    // MARK: - One Deadline for Every Mac

    func testTheDeadlineIsSharedAndLeavesRoomForThisIPhone() {
        XCTAssertEqual(YapComputeTiming.backgroundDeadline, 6, accuracy: 0.001)
        XCTAssertEqual(YapComputeTiming.foregroundDeadline, 12, accuracy: 0.001)
        XCTAssertEqual(YapComputeTiming.deadline(inBackground: true), 6, accuracy: 0.001)
        XCTAssertEqual(YapComputeTiming.deadline(inBackground: false), 12, accuracy: 0.001)
        XCTAssertEqual(YapComputeTiming.minimumAttempt, 0.8, accuracy: 0.001)
        // An App Intent keeps Yap awake for twelve seconds. Half of them are left for this
        // iPhone's own recognizer and clean-up when no Mac answers.
        XCTAssertLessThanOrEqual(
            YapComputeTiming.backgroundDeadline,
            YapIslandDictationTiming.finishSafetyCap / 2
        )

        // One Mac's time is its own budget or what is left, whichever is less.
        XCTAssertEqual(YapComputeTiming.attemptBudget(remaining: 6, budget: 8), 6)
        XCTAssertEqual(YapComputeTiming.attemptBudget(remaining: 6, budget: 30), 6)
        XCTAssertEqual(YapComputeTiming.attemptBudget(remaining: 12, budget: 8), 8)
        XCTAssertEqual(YapComputeTiming.attemptBudget(remaining: 2.5, budget: 8), 2.5)
        XCTAssertEqual(YapComputeTiming.attemptBudget(remaining: 0.8, budget: 8), 0.8)
        XCTAssertNil(YapComputeTiming.attemptBudget(remaining: 0.79, budget: 8), "too little left to ask another Mac")
        XCTAssertNil(YapComputeTiming.attemptBudget(remaining: 0, budget: 30))

        // Two Macs that would take 8 s and 30 s get 6 s between them, not 38: the first has
        // all six, and nothing is left for the second.
        var remaining = YapComputeTiming.backgroundDeadline
        var spent: TimeInterval = 0
        for budget in [8.0, 30.0] {
            guard let time = YapComputeTiming.attemptBudget(remaining: remaining, budget: budget) else { break }
            spent += time
            remaining -= time
        }
        XCTAssertEqual(spent, 6, accuracy: 0.001)
    }

    func testTwoSlowMacsUnderASixSecondCapAreCutOffAtTheDeadlineAndThisIPhoneTakesOver() async {
        // The Mac Studio would take 8 s and the MacBook 30 s. Neither keeps to the timeout
        // it is given, so only the deadline can stop them.
        let transport = SlowTransport(ping: ping) { [isStudio] host in
            SlowTransport.Behavior(delay: isStudio(host) ? 8 : 30, answer: nil)
        }
        let route = YapComputeRouter.route(
            preference: YapComputePreference(macPriorityOrder: [studioID, bookID]),
            pairedMacs: [studio(), book()]
        )
        let offloader = YapComputeOffloader(api: YapMacComputeAPI(transport: transport), connectTimeout: 0.2, reachTimeout: 0.2)

        let startedAt = Date()
        let report = await offloader.run(
            route: route,
            audioSeconds: 4,
            settings: YapSettings(),
            deadline: YapComputeTiming.backgroundDeadline,
            encode: pcmOnly
        )
        let took = Date().timeIntervalSince(startedAt)

        XCTAssertEqual(report.outcome, .runOnDevice, "no error: this iPhone does the work")
        XCTAssertGreaterThan(took, 5.5, "the first Mac had the whole deadline")
        XCTAssertLessThan(took, 7.5, "6 s for both, not 8 s + 30 s")
        XCTAssertTrue(report.deadlineReached)
        XCTAssertEqual(report.attempts.map(\.macID), [studioID], "the second Mac was never asked")
        XCTAssertEqual(report.attempts.map(\.failure), [.timeout])
        XCTAssertEqual(report.logResult, "timeout")
        XCTAssertEqual(report.targetCount, 2)

        // One request went out, with no more time than the deadline, and it was cancelled.
        let sent = transport.transcribes
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue(sent.first.map { isStudio($0.host) } ?? false)
        XCTAssertLessThanOrEqual(sent.first?.timeout ?? .infinity, 6.0)
        XCTAssertLessThanOrEqual(sent.first?.connectTimeout ?? .infinity, 0.2)
        // Cancelling is asynchronous: give the request a moment to notice.
        for _ in 0..<50 where transport.cancelled.isEmpty {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(transport.cancelled.count, 1, "the request in flight was cancelled, not left running")
    }

    func testTheSecondMacGetsOnlyWhatIsLeftOfTheDeadline() async {
        // The Mac Studio says it is busy after a second. The MacBook then has what is left
        // of 3 s, not a budget of its own, and is cut off when that has passed.
        let transport = SlowTransport(ping: ping) { [isStudio] host in
            isStudio(host)
                ? SlowTransport.Behavior(delay: 1.0, answer: YapHTTPResponse(status: 503, body: Data(#"{"code":"busy"}"#.utf8)))
                : SlowTransport.Behavior(delay: 30, answer: nil)
        }
        let route = YapComputeRouter.route(
            preference: YapComputePreference(macPriorityOrder: [studioID, bookID]),
            pairedMacs: [studio(), book()]
        )
        let offloader = YapComputeOffloader(
            api: YapMacComputeAPI(transport: transport),
            connectTimeout: 0.2,
            reachTimeout: 0.2,
            minimumAttempt: 0.2
        )

        let startedAt = Date()
        let report = await offloader.run(route: route, audioSeconds: 4, settings: YapSettings(), deadline: 3.0, encode: pcmOnly)
        let took = Date().timeIntervalSince(startedAt)

        XCTAssertEqual(report.outcome, .runOnDevice)
        XCTAssertGreaterThan(took, 2.5)
        XCTAssertLessThan(took, 4.5, "3 s for both, whatever each would have taken")
        XCTAssertEqual(report.attempts.map(\.macID), [studioID, bookID])
        XCTAssertEqual(report.attempts.map(\.failure), [.busy, .timeout])
        XCTAssertTrue(report.deadlineReached)
        XCTAssertEqual(report.logResult, "timeout")

        let sent = transport.transcribes
        XCTAssertEqual(sent.count, 2)
        XCTAssertLessThanOrEqual(sent.first?.timeout ?? .infinity, 3.0)
        XCTAssertLessThanOrEqual(sent.last?.timeout ?? .infinity, 2.05, "the second the first Mac took is gone")
        XCTAssertGreaterThan(sent.last?.timeout ?? 0, 0)
    }

    func testAMacIsNotAskedWithTooLittleOfTheDeadlineLeft() async {
        // The first Mac uses up most of the time. What is left is under the least a Mac
        // needs, so the second is skipped and this iPhone starts at once.
        let transport = SlowTransport(ping: ping) { [isStudio] host in
            isStudio(host)
                ? SlowTransport.Behavior(delay: 1.5, answer: YapHTTPResponse(status: 503, body: Data(#"{"code":"busy"}"#.utf8)))
                : SlowTransport.Behavior(delay: 0, answer: YapHTTPResponse(status: 200, body: Data(self.okTranscript.utf8)))
        }
        let route = YapComputeRouter.route(
            preference: YapComputePreference(macPriorityOrder: [studioID, bookID]),
            pairedMacs: [studio(), book()]
        )
        let offloader = YapComputeOffloader(
            api: YapMacComputeAPI(transport: transport),
            connectTimeout: 0.2,
            reachTimeout: 0.2,
            minimumAttempt: 0.8
        )
        // 2 s for both: the first takes 1.5 s of them, and 0.5 s is under the 0.8 s a Mac needs.
        let report = await offloader.run(route: route, audioSeconds: 4, settings: YapSettings(), deadline: 2.0, encode: pcmOnly)

        XCTAssertEqual(report.outcome, .runOnDevice)
        XCTAssertEqual(report.attempts.map(\.failure), [.busy])
        XCTAssertTrue(report.deadlineReached)
        XCTAssertEqual(transport.transcribes.count, 1, "the MacBook would have answered, and was not asked")

        // With the whole foreground deadline, the same two Macs end with the MacBook's text.
        let relaxed = await offloader.run(route: route, audioSeconds: 4, settings: YapSettings(), encode: pcmOnly)
        XCTAssertEqual(relaxed.outcome.result?.macID, bookID)
        XCTAssertFalse(relaxed.deadlineReached)
    }

    func testWorkIsCutOffAtItsTimeAndReturnsAtOnce() async {
        let quick = await YapComputeOffloader.within(2) { 42 }
        XCTAssertEqual(quick, 42)

        let startedAt = Date()
        let slow: Int? = await YapComputeOffloader.within(0.15) {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            return 7
        }
        XCTAssertNil(slow)
        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 2.0)

        // Work that does not stop when it is cancelled is still not waited for.
        let stubborn: Int? = await YapComputeOffloader.within(0.15) {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { continuation.resume() }
            }
            return 9
        }
        XCTAssertNil(stubborn)
        let none: Int? = await YapComputeOffloader.within(0) { 1 }
        XCTAssertNil(none, "no time, no work")
    }

    // MARK: - Polish Switched Off, and a Busy Mac

    func testCapabilitiesSayWhenPolishIsOffAndWhenTheMacIsBusy() throws {
        let body = """
        {"enabled":true,"macName":"Mac Studio","macModel":"Apple M4 Max","asrModel":"Parakeet TDT v3","asrReady":true,\
        "formatterReady":true,"repairReady":true,"llmModel":"Gemma 4 E2B (MLX)","llmRunning":false,"llmInstalled":true,\
        "llmEnabled":false,"supportsAudioFormats":["m4a","wav","pcm16k"],"busy":true}
        """
        let off = try JSONDecoder().decode(YapMacComputeCapabilities.self, from: json(body))
        XCTAssertEqual(off.llmEnabled, false)
        XCTAssertEqual(off.busy, true)
        XCTAssertEqual(off.llmModel, "Gemma 4 E2B (MLX)", "what the Mac has is kept; it is just not shown as doing the work")
        XCTAssertNil(off.polishModel)
        XCTAssertEqual(off.modelSummary, "Parakeet TDT v3 · Mac AI Polish off")
        XCTAssertTrue(off.isUsable, "a busy Mac is still one to send a dictation to")
        XCTAssertEqual(try JSONDecoder().decode(YapMacComputeCapabilities.self, from: JSONEncoder().encode(off)), off)

        // Polish on, and free.
        let on = try JSONDecoder().decode(
            YapMacComputeCapabilities.self,
            from: json(body.replacingOccurrences(of: #""llmEnabled":false"#, with: #""llmEnabled":true"#)
                .replacingOccurrences(of: #""busy":true"#, with: #""busy":false"#))
        )
        XCTAssertEqual(on.llmEnabled, true)
        XCTAssertEqual(on.busy, false)
        XCTAssertEqual(on.polishModel, "Gemma 4 E2B (MLX)")
        XCTAssertEqual(on.modelSummary, "Parakeet TDT v3 · Gemma 4 E2B (MLX)")

        // A Mac from before it said either: nothing is assumed, and nothing changes.
        let older = try JSONDecoder().decode(
            YapMacComputeCapabilities.self,
            from: json(#"{"enabled":true,"asrModel":"Parakeet TDT v3","llmModel":"Gemma 4 E2B (MLX)"}"#)
        )
        XCTAssertNil(older.llmEnabled)
        XCTAssertNil(older.busy)
        XCTAssertEqual(older.polishModel, "Gemma 4 E2B (MLX)")
        XCTAssertEqual(older.modelSummary, "Parakeet TDT v3 · Gemma 4 E2B (MLX)")
        let written = try XCTUnwrap(String(data: JSONEncoder().encode(older), encoding: .utf8))
        XCTAssertFalse(written.contains("llmEnabled") || written.contains("busy"), "what was not said is not made up")

        // A field of the wrong kind costs that field only.
        let odd = try JSONDecoder().decode(
            YapMacComputeCapabilities.self,
            from: json(#"{"enabled":true,"llmEnabled":"no","busy":3,"asrModel":"Parakeet TDT v3"}"#)
        )
        XCTAssertNil(odd.llmEnabled)
        XCTAssertNil(odd.busy)
        XCTAssertTrue(odd.isUsable)

        // Polish off and no model at all, and polish off with nothing known of the speech model.
        XCTAssertEqual(
            YapMacComputeCapabilities(enabled: true, macName: "Mac", asrModel: "Parakeet v3", llmEnabled: false).modelSummary,
            "Parakeet v3 · Mac AI Polish off"
        )
        XCTAssertEqual(
            YapMacComputeCapabilities(enabled: true, macName: "Mac", llmModel: "Gemma", llmEnabled: false).modelSummary,
            "Mac AI Polish off"
        )
        XCTAssertNil(YapMacComputeCapabilities(enabled: true, macName: "Mac", llmModel: "  ").polishModel)
    }

    func testABusyMacShowsBusyAndIsNotCalledReady() async {
        func probe(_ capabilities: String) async -> YapMacComputeProbeResult {
            let transport = HostTransport { [ping] _, request in
                request.path == "/v1/ping"
                    ? YapHTTPResponse(status: 200, body: Data(ping.utf8))
                    : YapHTTPResponse(status: 200, body: Data(capabilities.utf8))
            }
            let clock = Clock(times: [0, 10, 10.028, 10.028])
            return await YapMacComputeAPI(transport: transport).probe(studio(), reachTimeout: 0.2, now: { clock.next() })
        }

        let busy = await probe("""
        {"enabled":true,"macName":"Mac Studio","asrModel":"Parakeet TDT v3","asrReady":true,\
        "llmModel":"Gemma 4 E2B (MLX)","llmEnabled":true,"busy":true}
        """)
        XCTAssertTrue(busy.isReachable)
        XCTAssertTrue(busy.isBusy)
        XCTAssertFalse(busy.isReady, "busy is not ready")
        XCTAssertTrue(busy.isUsable, "the next dictation is still expected to go there")
        XCTAssertEqual(busy.status, "Busy")
        XCTAssertEqual(busy.statePill, "Busy")
        XCTAssertEqual(busy.reason, .busy)
        XCTAssertEqual(busy.pill, "Wi-Fi · 28 ms")
        XCTAssertEqual(busy.readout, "Mac Studio · Busy · 28 ms")

        // Ready, with its polish switched off: the speech model is what is named.
        let polishOff = await probe("""
        {"enabled":true,"macName":"Mac Studio","asrModel":"Parakeet TDT v3","asrReady":true,\
        "llmModel":"Gemma 4 E2B (MLX)","llmInstalled":true,"llmEnabled":false,"busy":false}
        """)
        XCTAssertTrue(polishOff.isReady)
        XCTAssertFalse(polishOff.isBusy)
        XCTAssertNil(polishOff.statePill)
        XCTAssertNil(polishOff.reason)
        XCTAssertEqual(polishOff.status, "Ready")
        XCTAssertEqual(polishOff.readout, "Mac Studio · Ready · 28 ms · Parakeet TDT v3 · Mac AI Polish off")
        XCTAssertFalse(polishOff.readout.contains("Gemma"))

        // A Mac that answered a dictation with `503 busy` shows the same.
        var refused = polishOff
        refused.failure = .busy
        XCTAssertTrue(refused.isBusy)
        XCTAssertFalse(refused.isReady)
        XCTAssertFalse(refused.isUsable)
        XCTAssertEqual(refused.statePill, "Busy")
    }

    func testAMacWithPolishOffIsNotCreditedWithItsLanguageModel() async {
        // The Mac has Gemma installed and switched off, and its answer names no polish model.
        var mac = studio()
        mac.capabilities?.llmEnabled = false
        let transport = HostTransport { [ping] _, request in
            request.path == "/v1/ping"
                ? YapHTTPResponse(status: 200, body: Data(ping.utf8))
                : YapHTTPResponse(status: 200, body: Data(#"{"rawText":"ship it","formattedText":"Ship it.","asrModel":"Parakeet TDT v3","polishApplied":false}"#.utf8))
        }
        let route = YapComputeRouter.route(preference: YapComputePreference(), pairedMacs: [mac])
        let report = await offloader(transport).run(route: route, audioSeconds: 2, settings: YapSettings(), encode: pcmOnly)
        XCTAssertEqual(report.outcome.result?.processedBy, "Mac Studio · Parakeet TDT v3")
        XCTAssertNil(report.outcome.result?.llmModel)
        XCTAssertFalse(report.deadlineReached)
    }

    // MARK: - 503: Busy, or No Speech Model

    func testA503SaysWhetherTheMacIsBusyOrHasNoSpeechModel() async {
        let unavailable = answer(503, #"{"error":"The speech model is not ready on this Mac","code":"unavailable"}"#)
        let busy = answer(503, #"{"error":"Mac is busy dictating","code":"busy"}"#)
        XCTAssertEqual(YapMacComputeAPI.failure(for: unavailable), .unavailable)
        XCTAssertEqual(YapMacComputeAPI.failure(for: busy), .busy)
        XCTAssertNotEqual(YapComputeFailure.unavailable, .busy)
        XCTAssertEqual(YapMacComputeAPI.failure(for: answer(503, #"{"code":"UNAVAILABLE"}"#)), .unavailable)
        XCTAssertEqual(YapMacComputeAPI.failure(for: answer(503, "")), .busy, "a 503 that does not say is taken as busy, as before")
        XCTAssertEqual(YapMacComputeAPI.failure(for: answer(503, #"{"code":"something_new"}"#)), .busy)
        XCTAssertEqual(YapMacComputeAPI.failure(for: answer(500, #"{"code":"unavailable"}"#)), .server(500), "only a 503 means it")

        XCTAssertEqual(YapComputeFailure.unavailable.logValue, "unavailable")
        XCTAssertEqual(YapComputeFailure.unavailable.summary, "Speech model not loaded")
        XCTAssertEqual(YapComputeFailure.unavailable.summary(on: "Mac Studio"), "Speech model not loaded on Mac Studio")
        XCTAssertEqual(YapComputeFailure.unavailable.summary(on: "  "), "Speech model not loaded")
        XCTAssertEqual(YapComputeFailure.busy.summary(on: "Mac Studio"), "Busy")
        XCTAssertEqual(YapComputeFailure.busy.summary, "Busy")

        // A Mac without its speech model hands on to the next one, like a busy one does.
        let handsOn = HostTransport { [ping, okTranscript, isStudio] host, request in
            if request.path == "/v1/ping" { return YapHTTPResponse(status: 200, body: Data(ping.utf8)) }
            return isStudio(host)
                ? YapHTTPResponse(status: 503, body: Data(#"{"code":"unavailable"}"#.utf8))
                : YapHTTPResponse(status: 200, body: Data(okTranscript.replacingOccurrences(of: "Mac Studio", with: "Raj’s MacBook Pro").utf8))
        }
        let route = YapComputeRouter.route(
            preference: YapComputePreference(macPriorityOrder: [studioID, bookID]),
            pairedMacs: [studio(), book()]
        )
        var report = await offloader(handsOn).run(route: route, audioSeconds: 4, settings: YapSettings(), encode: pcmOnly)
        XCTAssertEqual(report.outcome.result?.macID, bookID)
        XCTAssertEqual(report.attempts.map(\.failure), [.unavailable])
        XCTAssertEqual(report.logResult, "ok")

        // Neither has one: this iPhone does the work, and the log says why.
        let neither = HostTransport { [ping] _, request in
            request.path == "/v1/ping"
                ? YapHTTPResponse(status: 200, body: Data(ping.utf8))
                : YapHTTPResponse(status: 503, body: Data(#"{"code":"unavailable"}"#.utf8))
        }
        report = await offloader(neither).run(route: route, audioSeconds: 4, settings: YapSettings(), encode: pcmOnly)
        XCTAssertEqual(report.outcome, .runOnDevice, "no error: the iPhone does the work")
        XCTAssertEqual(report.attempts.map(\.failure), [.unavailable, .unavailable])
        XCTAssertEqual(report.logResult, "unavailable")
        XCTAssertFalse(report.deadlineReached)
        XCTAssertEqual(report.reachedEndpoints.count, 2, "they answered: their addresses are good")

        // One of each, in order.
        let mixed = HostTransport { [ping, isStudio] host, request in
            if request.path == "/v1/ping" { return YapHTTPResponse(status: 200, body: Data(ping.utf8)) }
            return YapHTTPResponse(status: 503, body: Data((isStudio(host) ? #"{"code":"unavailable"}"# : #"{"code":"busy"}"#).utf8))
        }
        report = await offloader(mixed).run(route: route, audioSeconds: 4, settings: YapSettings(), encode: pcmOnly)
        XCTAssertEqual(report.outcome, .runOnDevice)
        XCTAssertEqual(report.attempts.map(\.failure), [.unavailable, .busy])
        XCTAssertEqual(report.logResult, "busy")

        // Test Compute Connection names the Mac: "Speech model not loaded on Mac Studio".
        let checked = await YapMacComputeAPI(transport: neither).probe(studio(), reachTimeout: 0.1)
        XCTAssertEqual(checked.failure, .unavailable)
        XCTAssertTrue(checked.isReachable)
        XCTAssertFalse(checked.isReady)
        XCTAssertFalse(checked.isBusy)
        XCTAssertEqual(checked.status, "Speech model not loaded")
        XCTAssertTrue(checked.readout.hasPrefix("Speech model not loaded on Mac Studio"))
        // The same when its capabilities say so themselves.
        var loading = YapMacComputeProbeResult(
            macID: studioID,
            macName: "Mac Studio",
            endpoint: YapSyncEndpoint(host: "192.168.1.20", port: 4455),
            transport: .wifi,
            latencyMs: 28,
            capabilities: YapMacComputeCapabilities(enabled: true, macName: "Mac Studio", asrReady: false)
        )
        XCTAssertEqual(loading.reason, .unavailable)
        XCTAssertEqual(loading.status, "Speech model not loaded")
        XCTAssertEqual(loading.readout, "Speech model not loaded on Mac Studio · 28 ms")
        loading.capabilities?.asrReady = true
        XCTAssertEqual(loading.readout, "Mac Studio · Ready · 28 ms")
    }

    // MARK: - Compute Mode in the Setup Guide

    func testSkippingTheGuideWithNoMacSavesThisIPhoneOnly() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("YapOnboardingCompute-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suiteName = "com.yap.tests.onboarding-compute.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            try? FileManager.default.removeItem(at: directory)
            defaults.removePersistentDomain(forName: suiteName)
        }
        func openStore() -> YapSharedStore {
            YapSharedStore(customContainerURL: directory, customDefaults: defaults, enableDarwinNotifications: false)
        }

        // Someone new: nothing is saved, which reads as Automatic.
        let store = openStore()
        XCTAssertEqual(store.loadComputePreference().mode, .automatic)

        // The "Pair your Mac" step with no Mac paired shows This iPhone Only, and "Skip for
        // Now" saves exactly that.
        var preference = store.loadComputePreference()
        let shown = YapOnboardingPolicy.computeSelection(
            saved: preference.mode, hasPairedMac: false, choice: nil, pairedFirstMacInGuide: false
        )
        XCTAssertEqual(shown, .thisDeviceOnly)
        preference.settleOnboarding(selection: shown, pairedMacs: [])
        XCTAssertEqual(preference.mode, .thisDeviceOnly)
        XCTAssertFalse(preference.macComputeOfferPending)
        store.saveComputePreference(preference)
        store.markOnboardingCompleted()

        // It is on file: another launch reads it, not the default.
        let relaunched = openStore()
        XCTAssertEqual(relaunched.loadComputePreference().mode, .thisDeviceOnly)
        XCTAssertEqual(relaunched.loadComputePreference(), preference)
        XCTAssertTrue(relaunched.hasCompletedOnboarding)

        // A Mac paired later, in Settings, is not sent anything: the mode is untouched and
        // Mac Sync offers to turn Mac Compute on.
        var later = relaunched.loadComputePreference()
        later.noteNewlyPairedMac()
        later.prune(to: [studio()])
        XCTAssertEqual(later.mode, .thisDeviceOnly, "pairing is not consent to send audio")
        XCTAssertFalse(YapComputeRouter.route(preference: later, pairedMacs: [studio()]).usesMac)
        XCTAssertTrue(later.offersMacCompute(pairedMacs: [studio()]))
        XCTAssertEqual(YapComputeRouter.badge(preference: later, pairedMacs: [studio()]), "This iPhone")
        relaunched.saveComputePreference(later)
        XCTAssertTrue(openStore().loadComputePreference().macComputeOfferPending, "the offer is still there next time")

        // Sent away: This iPhone Only it stays, and it is not offered again.
        var dismissed = later
        dismissed.macComputeOfferPending = false
        XCTAssertFalse(dismissed.offersMacCompute(pairedMacs: [studio()]))
        XCTAssertEqual(dismissed.mode, .thisDeviceOnly)

        // Taken up in Settings → Compute: that answers it, and the Mac is used.
        var accepted = later
        accepted.choose(.automatic)
        XCTAssertFalse(accepted.offersMacCompute(pairedMacs: [studio()]))
        XCTAssertTrue(YapComputeRouter.route(preference: accepted, pairedMacs: [studio()]).usesMac)

        // Unpaired again before anything was decided: there is nothing left to offer.
        var unpaired = later
        unpaired.prune(to: [])
        XCTAssertFalse(unpaired.macComputeOfferPending)
        XCTAssertEqual(unpaired.mode, .thisDeviceOnly)
    }

    func testPairingInTheGuideShowsAutomaticAndContinueSavesWhatIsShown() {
        // The first Mac is paired on the step: the picker moves to Automatic, whatever was
        // saved, where it can be seen.
        for saved in [YapComputeMode.automatic, .thisDeviceOnly] {
            XCTAssertEqual(
                YapOnboardingPolicy.computeSelection(saved: saved, hasPairedMac: true, choice: nil, pairedFirstMacInGuide: true),
                .automatic
            )
        }
        // It can be moved straight back, and back again.
        XCTAssertEqual(
            YapOnboardingPolicy.computeSelection(saved: .automatic, hasPairedMac: true, choice: .thisDeviceOnly, pairedFirstMacInGuide: true),
            .thisDeviceOnly
        )
        XCTAssertEqual(
            YapOnboardingPolicy.computeSelection(saved: .thisDeviceOnly, hasPairedMac: true, choice: .automatic, pairedFirstMacInGuide: false),
            .automatic
        )
        // The guide run again with a Mac already paired shows what is saved.
        XCTAssertEqual(
            YapOnboardingPolicy.computeSelection(saved: .thisDeviceOnly, hasPairedMac: true, choice: nil, pairedFirstMacInGuide: false),
            .thisDeviceOnly
        )
        XCTAssertEqual(
            YapOnboardingPolicy.computeSelection(saved: .specificMac(studioID), hasPairedMac: true, choice: nil, pairedFirstMacInGuide: false),
            .specificMac
        )
        // With no Mac nothing but this iPhone can be shown, whatever was tapped before.
        XCTAssertEqual(
            YapOnboardingPolicy.computeSelection(saved: .automatic, hasPairedMac: false, choice: .automatic, pairedFirstMacInGuide: true),
            .thisDeviceOnly
        )

        // Continue saves what was showing.
        var preference = YapComputePreference(mode: .thisDeviceOnly, macComputeOfferPending: true)
        preference.settleOnboarding(selection: .automatic, pairedMacs: [studio()])
        XCTAssertEqual(preference.mode, .automatic)
        XCTAssertFalse(preference.macComputeOfferPending, "a choice made in the guide answers the offer")
        XCTAssertEqual(preference.macPriorityOrder, [studioID])

        preference = YapComputePreference()
        preference.settleOnboarding(selection: .thisDeviceOnly, pairedMacs: [studio()])
        XCTAssertEqual(preference.mode, .thisDeviceOnly, "paired for sync, and nothing sent for compute")
        XCTAssertFalse(preference.offersMacCompute(pairedMacs: [studio()]), "it was decided right there")
        XCTAssertFalse(YapComputeRouter.route(preference: preference, pairedMacs: [studio()]).usesMac)

        // A Mac chosen by name before is kept; the guide never picks one itself.
        preference = YapComputePreference(mode: .specificMac(studioID))
        preference.settleOnboarding(selection: .specificMac, pairedMacs: [studio(), book()])
        XCTAssertEqual(preference.mode, .specificMac(studioID))
        XCTAssertEqual(
            YapOnboardingPolicy.computeMode(leavingWith: .specificMac, saved: .automatic, hasPairedMac: true),
            .automatic
        )
        XCTAssertEqual(
            YapOnboardingPolicy.computeMode(leavingWith: .automatic, saved: .automatic, hasPairedMac: false),
            .thisDeviceOnly
        )
    }

    func testPairingAMacOutsideTheGuideNeverChangesTheMode() throws {
        var deviceOnly = YapComputePreference(mode: .thisDeviceOnly)
        deviceOnly.noteNewlyPairedMac()
        XCTAssertEqual(deviceOnly.mode, .thisDeviceOnly)
        XCTAssertTrue(deviceOnly.macComputeOfferPending)

        // Already on Automatic: there is nothing to offer.
        var automatic = YapComputePreference()
        automatic.noteNewlyPairedMac()
        XCTAssertEqual(automatic.mode, .automatic)
        XCTAssertFalse(automatic.macComputeOfferPending)
        XCTAssertFalse(automatic.offersMacCompute(pairedMacs: [studio()]))

        // A preference saved by a build from before the offer still reads.
        let older = try JSONDecoder().decode(
            YapComputePreference.self,
            from: json(#"{"mode":{"kind":"thisDeviceOnly"},"fallbackToDeviceIfUnavailable":true,"macPriorityOrder":[]}"#)
        )
        XCTAssertEqual(older.mode, .thisDeviceOnly)
        XCTAssertFalse(older.macComputeOfferPending)
        var kept = deviceOnly
        kept.prune(to: [studio()])
        XCTAssertEqual(try JSONDecoder().decode(YapComputePreference.self, from: JSONEncoder().encode(kept)), kept)
    }

    // MARK: - Pairing PIN

    func testThePairingPINIsSubmittedByItsSixthDigit() {
        XCTAssertEqual(YapPairingPIN.length, 6)
        XCTAssertEqual(YapPairingPIN.digits(in: "123456"), "123456")
        XCTAssertEqual(YapPairingPIN.digits(in: "123 456"), "123456", "pasted with a space")
        XCTAssertEqual(YapPairingPIN.digits(in: "123-456\n"), "123456")
        XCTAssertEqual(YapPairingPIN.digits(in: "PIN: 12345678"), "123456", "no more than six")
        XCTAssertEqual(YapPairingPIN.digits(in: "12a3"), "123")
        XCTAssertEqual(YapPairingPIN.digits(in: "١٢٣٤٥٦"), "123456", "a number pad that writes its digits another way")
        XCTAssertEqual(YapPairingPIN.digits(in: ""), "")
        XCTAssertEqual(YapPairingPIN.digits(in: "½⑩"), "")

        XCTAssertFalse(YapPairingPIN.submitsAutomatically("12345", isPairing: false), "five digits wait for the sixth")
        XCTAssertTrue(YapPairingPIN.submitsAutomatically("123456", isPairing: false), "the sixth digit pairs")
        XCTAssertFalse(YapPairingPIN.submitsAutomatically("123456", isPairing: true), "never twice at once")
        XCTAssertFalse(YapPairingPIN.submitsAutomatically("", isPairing: false), "a cleared field after a wrong PIN submits nothing")
        XCTAssertFalse(YapPairingPIN.isComplete("12 456"))
        XCTAssertFalse(YapPairingPIN.isComplete("١٢٣٤٥٦"), "not until it is written the Mac's way")
        XCTAssertTrue(YapPairingPIN.isComplete(YapPairingPIN.digits(in: "١٢٣٤٥٦")))
    }

    // MARK: - Onboarding

    func testOnboardingIsShownToSomeoneNewUntilTheyFinishIt() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }

        XCTAssertFalse(store.hasCompletedOnboarding)
        XCTAssertFalse(store.isExistingUserForOnboarding)
        XCTAssertTrue(store.shouldPresentOnboardingAtLaunch())
        XCTAssertTrue(store.shouldPresentOnboardingAtLaunch(), "asking does not mark it as done")
        XCTAssertFalse(store.hasCompletedOnboarding)
        XCTAssertEqual(store.loadOnboardingState(), YapOnboardingState(), "asking writes nothing")

        store.markOnboardingCompleted(now: Date(timeIntervalSince1970: 1_734_600_000))
        XCTAssertTrue(store.hasCompletedOnboarding)
        XCTAssertFalse(store.shouldPresentOnboardingAtLaunch())
        let state = store.loadOnboardingState()
        XCTAssertEqual(state.completedAt, 1_734_600_000)
        XCTAssertFalse(state.skippedForExistingUser)
        XCTAssertFalse(state.skippedByUser, "finishing the last step is not a skip")
        XCTAssertEqual(state.acknowledgedVersion, YapOnboardingPolicy.currentVersion)

        // Running the guide again from Settings and finishing it records that run.
        store.markOnboardingCompleted(now: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(store.loadOnboardingState().completedAt, 1_800_000_000)
        XCTAssertFalse(store.shouldPresentOnboardingAtLaunch())
    }

    /// Updating from a build that had no setup guide (Builds 1–6): there is history, a
    /// paired Mac, turns or a keyboard, and nothing at all on file about the guide. They
    /// have not been through it, so it is shown, every launch, until they answer.
    func testSomeoneUpdatingFromABuildWithoutTheGuideIsShownIt() {
        // Someone with history.
        do {
            let (store, cleanup) = makeStore()
            defer { cleanup() }
            store.appendDictation(YapDictationItem(rawText: "hi", formattedText: "Hi."))
            XCTAssertTrue(store.isExistingUserForOnboarding)
            XCTAssertTrue(store.shouldPresentOnboardingAtLaunch())
            XCTAssertEqual(store.loadOnboardingState(), YapOnboardingState(), "nothing is marked as done behind their back")
            XCTAssertTrue(store.shouldPresentOnboardingAtLaunch(), "and it comes up again next launch")
            XCTAssertFalse(store.hasCompletedOnboarding)
            // Deleting that history changes nothing about it.
            store.saveHistory([])
            XCTAssertTrue(store.shouldPresentOnboardingAtLaunch())
        }
        // Someone with a paired Mac, saved by a build that knew one Mac.
        do {
            let (store, cleanup) = makeStore()
            defer { cleanup() }
            var state = store.loadSyncState()
            state.isPaired = true
            state.macName = "Mac Studio"
            store.saveSyncState(state)
            XCTAssertTrue(store.isExistingUserForOnboarding)
            XCTAssertTrue(store.shouldPresentOnboardingAtLaunch())
            XCTAssertFalse(store.hasCompletedOnboarding)
        }
        // Someone with Ambient turns, or who has had Yap Keyboard on screen.
        do {
            let (store, cleanup) = makeStore()
            defer { cleanup() }
            store.appendTurn(YapTranscriptTurn(speaker: "You", text: "Hello.", timestamp: Date(), source: .ambient))
            XCTAssertTrue(store.isExistingUserForOnboarding)
            XCTAssertTrue(store.shouldPresentOnboardingAtLaunch())
        }
        do {
            let (store, cleanup) = makeStore()
            defer { cleanup() }
            store.saveKeyboardSetupStatus(YapKeyboardSetupStatus(hasFullAccess: true))
            XCTAssertTrue(store.isExistingUserForOnboarding)
            XCTAssertTrue(store.shouldPresentOnboardingAtLaunch())
        }

        XCTAssertTrue(YapOnboardingPolicy.shouldPresentAtLaunch(state: YapOnboardingState()))
        // Who is asking no longer matters: the older entry point says the same.
        XCTAssertTrue(YapOnboardingPolicy.shouldPresentAtLaunch(state: YapOnboardingState(), isExistingUser: false))
        XCTAssertTrue(YapOnboardingPolicy.shouldPresentAtLaunch(state: YapOnboardingState(), isExistingUser: true))
        XCTAssertFalse(YapOnboardingPolicy.isExistingUser(hasHistory: false, hasTurns: false, hasPairedMac: false, hasUsedKeyboard: false))
    }

    /// 0.1.84 and earlier marked anyone already using Yap as done the first time they
    /// asked, without the guide ever being on screen. That is on file for those users as
    /// `hasCompletedOnboarding` with `skippedForExistingUser`, and nothing acknowledged.
    func testSomeoneAnEarlierBuildSilentlySkippedIsShownTheGuide() throws {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        store.appendDictation(YapDictationItem(rawText: "hi", formattedText: "Hi."))

        // Exactly what that build wrote, read back by this one.
        let written = try JSONDecoder().decode(
            YapOnboardingState.self,
            from: json(#"{"hasCompletedOnboarding":true,"completedAt":77,"skippedForExistingUser":true}"#)
        )
        XCTAssertEqual(written, YapOnboardingState(
            hasCompletedOnboarding: true, completedAt: 77, skippedForExistingUser: true, skippedByUser: false, acknowledgedVersion: 0
        ))
        store.saveOnboardingState(written)

        XCTAssertTrue(store.hasCompletedOnboarding, "what that build believed")
        XCTAssertTrue(store.shouldPresentOnboardingAtLaunch(), "but they never saw it")
        XCTAssertTrue(store.shouldPresentOnboardingAtLaunch())
        XCTAssertEqual(store.loadOnboardingState(), written, "asking leaves it as it was")

        // Going through it now settles it, and the silent skip is no longer what is on file.
        store.markOnboardingCompleted(skipped: false, now: Date(timeIntervalSince1970: 500))
        let state = store.loadOnboardingState()
        XCTAssertEqual(state, YapOnboardingState(
            hasCompletedOnboarding: true,
            completedAt: 500,
            skippedForExistingUser: false,
            skippedByUser: false,
            acknowledgedVersion: YapOnboardingPolicy.currentVersion
        ))
        XCTAssertFalse(store.shouldPresentOnboardingAtLaunch())

        // The same for someone marked as done with nothing else on file, however that came about.
        XCTAssertTrue(YapOnboardingPolicy.shouldPresentAtLaunch(state: YapOnboardingState(hasCompletedOnboarding: true)))
        XCTAssertTrue(YapOnboardingPolicy.shouldPresentAtLaunch(
            state: YapOnboardingState(hasCompletedOnboarding: true, completedAt: 77, skippedForExistingUser: true)
        ))
    }

    /// Skip, tapped in the guide: recorded as their choice, and never asked again.
    func testSkippingTheGuideIsRememberedAsAChoiceAndNeverAskedAgain() {
        for isUpgrade in [false, true] {
            let (store, cleanup) = makeStore()
            defer { cleanup() }
            if isUpgrade {
                store.appendDictation(YapDictationItem(rawText: "hi", formattedText: "Hi."))
                store.saveOnboardingState(YapOnboardingState(
                    hasCompletedOnboarding: true, completedAt: 77, skippedForExistingUser: true
                ))
            }
            XCTAssertTrue(store.shouldPresentOnboardingAtLaunch())

            store.markOnboardingCompleted(skipped: true, now: Date(timeIntervalSince1970: 900))
            let state = store.loadOnboardingState()
            XCTAssertTrue(state.skippedByUser, "they chose to skip")
            XCTAssertFalse(state.skippedForExistingUser, "which is not the silent skip of an earlier build")
            XCTAssertTrue(state.hasCompletedOnboarding)
            XCTAssertEqual(state.acknowledgedVersion, YapOnboardingPolicy.currentVersion)
            XCTAssertEqual(state.completedAt, 900)

            // Not this launch, not the next, and not after anything else they do in Yap.
            XCTAssertFalse(store.shouldPresentOnboardingAtLaunch())
            XCTAssertFalse(store.shouldPresentOnboardingAtLaunch())
            store.appendDictation(YapDictationItem(rawText: "more", formattedText: "More."))
            store.saveHistory([])
            XCTAssertFalse(store.shouldPresentOnboardingAtLaunch())
            XCTAssertEqual(store.loadOnboardingState(), state)
        }

        // Skipped first, then run from Settings and finished: no longer a skip.
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        store.markOnboardingCompleted(skipped: true)
        store.markOnboardingCompleted(skipped: false)
        XCTAssertFalse(store.loadOnboardingState().skippedByUser)
        XCTAssertFalse(store.shouldPresentOnboardingAtLaunch())
    }

    func testOnlyAnAnswerToThisVersionOfTheGuideSettlesIt() {
        let current = YapOnboardingPolicy.currentVersion
        XCTAssertEqual(current, 1)
        XCTAssertTrue(YapOnboardingPolicy.shouldPresentAtLaunch(state: YapOnboardingState(acknowledgedVersion: current - 1)))
        XCTAssertFalse(YapOnboardingPolicy.shouldPresentAtLaunch(state: YapOnboardingState(acknowledgedVersion: current)))
        XCTAssertFalse(
            YapOnboardingPolicy.shouldPresentAtLaunch(state: YapOnboardingState(acknowledgedVersion: current + 1)),
            "a later build's guide was answered: nothing older is shown after a downgrade"
        )
        // What a later build recorded is not wound back by answering again here.
        let later = YapOnboardingState(acknowledgedVersion: current + 3).acknowledged(skipped: true, now: Date(timeIntervalSince1970: 5))
        XCTAssertEqual(later.acknowledgedVersion, current + 3)
        XCTAssertTrue(later.skippedByUser)
        XCTAssertEqual(later.completedAt, 5)
    }

    func testOnboardingStateSavedByAnyBuildStillReads() throws {
        let empty = try JSONDecoder().decode(YapOnboardingState.self, from: json("{}"))
        XCTAssertEqual(empty, YapOnboardingState())
        XCTAssertFalse(empty.skippedByUser)
        XCTAssertEqual(empty.acknowledgedVersion, 0)
        let done = try JSONDecoder().decode(YapOnboardingState.self, from: json(#"{"hasCompletedOnboarding":true,"somethingNew":1}"#))
        XCTAssertTrue(done.hasCompletedOnboarding)
        XCTAssertNil(done.completedAt)
        XCTAssertEqual(done.acknowledgedVersion, 0)
        // Fields of the wrong kind fall back one by one.
        let odd = try JSONDecoder().decode(
            YapOnboardingState.self,
            from: json(#"{"hasCompletedOnboarding":true,"skippedByUser":"yes","acknowledgedVersion":"one"}"#)
        )
        XCTAssertTrue(odd.hasCompletedOnboarding)
        XCTAssertFalse(odd.skippedByUser)
        XCTAssertEqual(odd.acknowledgedVersion, 0)
        // And what this build writes comes back as it was.
        let answered = YapOnboardingState().acknowledged(skipped: true, now: Date(timeIntervalSince1970: 12))
        let round = try JSONDecoder().decode(YapOnboardingState.self, from: JSONEncoder().encode(answered))
        XCTAssertEqual(round, answered)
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
