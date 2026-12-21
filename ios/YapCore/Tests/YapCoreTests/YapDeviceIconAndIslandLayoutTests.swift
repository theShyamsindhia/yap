import XCTest
@testable import YapCore
#if canImport(AppKit)
import AppKit
#endif

/// The symbol a paired Mac goes by, and the expanded Dynamic Island counted out.
///
///   Icon     a paired Mac has a symbol the user chose from a short list; it is saved with
///            the Mac, read back by a build from before it as "not chosen", carried in the
///            Mac's Live Activity, and followed by an activity that is already up
///   Island   how many bullets of Quick Catch-Up the expanded island shows and where its
///            buttons end is arithmetic on the state, and for every state there is the
///            buttons end above where the system cuts the region off
///   Result   a dictation's result is given a number of lines for each of its parts that
///            fits where it is shown, and is never laid out taller and cut
///   Banner   the Lock Screen banner's text grows with the text size setting, two sizes
///            past the default, and at each of them what is shown is counted to fit in
///            160 points; a computer's name is whole before "Catch-Up · 5m" is
final class YapDeviceIconAndIslandLayoutTests: XCTestCase {

    // MARK: - Helpers

    private let studioID = UUID(uuidString: "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA")!
    private let bookID = UUID(uuidString: "BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB")!

    private func makeStore() -> (YapSharedStore, () -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("YapDeviceIcon-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suiteName = "com.yap.tests.device-icon.\(UUID().uuidString)"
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

    private var ios: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // YapCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // YapCore
            .deletingLastPathComponent() // ios
    }

    /// A source file without its comments.
    private func code(_ path: String) throws -> String {
        try String(contentsOf: ios.appendingPathComponent(path), encoding: .utf8)
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    private func status(
        mode: YapRemoteMacSessionMode = .ambient,
        isPaused: Bool = false,
        line: String? = "Let's ship the keyboard on Friday.",
        bullets: [String] = ["Ship on Friday", "Raj owns the build", "The island is next"]
    ) -> YapRemoteMacStatus {
        YapRemoteMacStatus(
            macId: "studio-1",
            macName: "Mac Studio",
            mode: mode,
            isPaused: isPaused,
            startedAt: 1_766_200_000,
            markCount: 3,
            recentLine: line,
            catchUpWindowMinutes: 5,
            catchUpBullets: bullets,
            updatedAt: 1_766_200_300
        )
    }

    private func session(name: String = "Mac Studio", icon: String? = nil) -> YapRemoteMacSession {
        YapRemoteMacSession(macID: studioID, macName: name, status: status(), macIconSymbolName: icon)
    }

    private func json(_ value: some Encodable) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - The List of Symbols

    func testTheCatalogIsAShortListOfDistinctSymbolsWithNames() {
        let all = YapDeviceIconCatalog.all
        XCTAssertGreaterThanOrEqual(all.count, 10)
        XCTAssertLessThanOrEqual(all.count, 16, "a picker, not a symbol browser")
        XCTAssertEqual(Set(all.map(\.symbolName)).count, all.count)
        XCTAssertEqual(Set(all.map(\.label)).count, all.count)
        for icon in all {
            XCTAssertFalse(icon.label.trimmingCharacters(in: .whitespaces).isEmpty, icon.symbolName)
            XCTAssertLessThanOrEqual(icon.label.count, 10, "\(icon.label) has to fit under its symbol")
            XCTAssertEqual(icon.id, icon.symbolName)
        }
        // The computers themselves, and what a symbol-less computer falls back to.
        for needed in ["laptopcomputer", "macbook", "desktopcomputer", "macstudio", "macmini", "macpro.gen3"] {
            XCTAssertNotNil(YapDeviceIconCatalog.icon(for: needed), needed)
        }
        XCTAssertEqual(YapDeviceIconCatalog.fallbackSymbolName, "laptopcomputer")
        XCTAssertNotNil(YapDeviceIconCatalog.icon(for: YapDeviceIconCatalog.fallbackSymbolName))
        XCTAssertEqual(YapDeviceIconCatalog.icon(for: "macstudio")?.label, "Mac Studio")
    }

    func testEverySymbolOnTheListIsARealSymbol() throws {
        #if canImport(AppKit)
        for icon in YapDeviceIconCatalog.all {
            XCTAssertNotNil(
                NSImage(systemSymbolName: icon.symbolName, accessibilityDescription: nil),
                "\(icon.symbolName) is not a symbol the system has"
            )
        }
        // The check can tell a symbol from a name that is none.
        XCTAssertNil(NSImage(systemSymbolName: "yap.no.such.symbol", accessibilityDescription: nil))
        #else
        throw XCTSkip("needs AppKit to ask the system for a symbol")
        #endif
    }

    func testOnlyASymbolOnTheListIsEverKept() {
        XCTAssertEqual(YapDeviceIconCatalog.validated("macstudio"), "macstudio")
        XCTAssertEqual(YapDeviceIconCatalog.validated("  macmini\n"), "macmini")
        XCTAssertNil(YapDeviceIconCatalog.validated(nil))
        XCTAssertNil(YapDeviceIconCatalog.validated(""))
        XCTAssertNil(YapDeviceIconCatalog.validated("   "))
        // A real symbol that is not on the list, a symbol of a later Yap, and no symbol.
        XCTAssertNil(YapDeviceIconCatalog.validated("trash.fill"))
        XCTAssertNil(YapDeviceIconCatalog.validated("macstudio.gen9"))
        XCTAssertNil(YapDeviceIconCatalog.validated("MacStudio"))
        XCTAssertNil(YapDeviceIconCatalog.validated("<script>"))
    }

    func testAComputerNobodyChoseASymbolForGoesByWhatItsNameSays() {
        let cases: [(String, String)] = [
            ("Raj's MacBook Pro", "laptopcomputer"),
            ("MacBook Air", "laptopcomputer"),
            ("Work Laptop", "laptopcomputer"),
            ("MacBookPro18,3", "laptopcomputer"),
            ("Mac Studio", "macstudio"),
            ("Studio", "macstudio"),
            ("Raj's Mac mini", "macmini"),
            ("Macmini9,1", "macmini"),
            ("Kitchen iMac", "desktopcomputer"),
            ("iMac21,1", "desktopcomputer"),
            ("Mac Pro", "macpro.gen3"),
            ("Edit Bay Mac Pro", "macpro.gen3"),
            ("MacPro7,1", "macpro.gen3"),
            // Nothing to go by.
            ("Raj's Mac", "laptopcomputer"),
            ("Computer", "laptopcomputer"),
            ("", "laptopcomputer"),
            ("Mac14,13", "laptopcomputer"),
            // Parts of other words are not words: Dominic has no Mac mini.
            ("Dominic's Mac", "laptopcomputer"),
            ("Improv Mac", "laptopcomputer")
        ]
        for (name, expected) in cases {
            XCTAssertEqual(YapDeviceIconCatalog.inferredSymbolName(forName: name), expected, name)
        }
        // Whatever the name suggests is on the list, so it can be shown as the choice.
        for (name, _) in cases {
            XCTAssertNotNil(YapDeviceIconCatalog.icon(for: YapDeviceIconCatalog.inferredSymbolName(forName: name)), name)
        }
        // A notebook comes first: a MacBook Pro is not a Mac Pro, with or without the space.
        XCTAssertEqual(YapDeviceIconCatalog.inferredSymbolName(forName: "Mac Book Pro Studio Edition"), "macstudio")
        XCTAssertEqual(YapDeviceIconCatalog.inferredSymbolName(forName: "MACBOOK PRO"), "laptopcomputer")
    }

    // MARK: - A Paired Mac's Symbol

    func testAPairedMacGoesByItsNameUntilASymbolIsChosen() {
        var mac = YapPairedMac(id: studioID, macName: "Mac Studio")
        XCTAssertNil(mac.iconSymbolName)
        XCTAssertEqual(mac.resolvedIconSymbolName, "macstudio")
        XCTAssertEqual(mac.resolvedIcon.label, "Mac Studio")

        XCTAssertTrue(mac.chooseIcon("building.2.fill"))
        XCTAssertEqual(mac.iconSymbolName, "building.2.fill")
        XCTAssertEqual(mac.resolvedIconSymbolName, "building.2.fill")
        XCTAssertEqual(mac.resolvedIcon.label, "Office")
        // The same one again changes nothing.
        XCTAssertFalse(mac.chooseIcon("building.2.fill"))

        // Something that is not on the list hands the choice back to the name.
        XCTAssertTrue(mac.chooseIcon("trash.fill"))
        XCTAssertNil(mac.iconSymbolName)
        XCTAssertEqual(mac.resolvedIconSymbolName, "macstudio")
        XCTAssertFalse(mac.chooseIcon(nil))
    }

    func testTheModelAMacReportsCountsWhereItsNameSaysNothing() {
        let named = YapPairedMac(
            id: studioID,
            macName: "Basement",
            capabilities: YapMacComputeCapabilities(enabled: true, macName: "Basement", macModel: "Macmini9,1")
        )
        XCTAssertEqual(named.resolvedIconSymbolName, "macmini")
        XCTAssertEqual(YapPairedMac(id: studioID, macName: "Basement").resolvedIconSymbolName, "laptopcomputer")
        // A chosen symbol beats both.
        var chosen = named
        chosen.chooseIcon("house.fill")
        XCTAssertEqual(chosen.resolvedIconSymbolName, "house.fill")
    }

    func testAMacSavedBeforeThePickerReadsAsNotChosen() throws {
        // What Build 10 wrote for a paired Mac: no `iconSymbolName` at all.
        let saved = """
        {"id":"AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA","macName":"Mac Studio","port":4141,
         "pairedAt":1766000000,"isPrimarySync":true,"computeEnabled":true,"lastServerTime":12,
         "remoteMacId":"studio-1"}
        """
        let mac = try JSONDecoder().decode(YapPairedMac.self, from: Data(saved.utf8))
        XCTAssertNil(mac.iconSymbolName)
        XCTAssertEqual(mac.resolvedIconSymbolName, "macstudio")
        XCTAssertEqual(mac.macName, "Mac Studio")
        XCTAssertTrue(mac.isPrimarySync)
        XCTAssertEqual(mac.remoteMacId, "studio-1")
        // And is written back without one: a build from before it sees what it wrote.
        XCTAssertNil(try json(mac)["iconSymbolName"])
    }

    func testAChosenSymbolIsSavedAndReadBack() throws {
        var mac = YapPairedMac(id: bookID, macName: "Raj's MacBook Pro", token: "secret")
        mac.chooseIcon("briefcase.fill")
        let written = try json(mac)
        XCTAssertEqual(written["iconSymbolName"] as? String, "briefcase.fill")
        XCTAssertNil(written["token"], "the token still stays out of the record")

        let read = try JSONDecoder().decode(YapPairedMac.self, from: JSONEncoder().encode(mac))
        XCTAssertEqual(read.iconSymbolName, "briefcase.fill")
        XCTAssertEqual(read.resolvedIconSymbolName, "briefcase.fill")
        XCTAssertEqual(read.macName, mac.macName)
    }

    func testASymbolThisBuildDoesNotOfferOrAMalformedOneCostsOnlyTheSymbol() throws {
        for bad in ["\"macstudio.gen9\"", "\"\"", "42", "null", "[\"macmini\"]", "{\"a\":1}"] {
            let saved = """
            {"id":"AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA","macName":"Mac mini","iconSymbolName":\(bad)}
            """
            let mac = try JSONDecoder().decode(YapPairedMac.self, from: Data(saved.utf8))
            XCTAssertNil(mac.iconSymbolName, bad)
            XCTAssertEqual(mac.resolvedIconSymbolName, "macmini", bad)
            XCTAssertEqual(mac.macName, "Mac mini", bad)
        }
        // Handed to the initializer, it is checked the same way.
        XCTAssertNil(YapPairedMac(macName: "Mac", iconSymbolName: "trash.fill").iconSymbolName)
        XCTAssertEqual(YapPairedMac(macName: "Mac", iconSymbolName: "display").iconSymbolName, "display")
    }

    func testTheSymbolSurvivesTheSharedStoreASyncAndPairingAgain() throws {
        let (store, cleanup) = makeStore()
        defer { cleanup() }

        var state = YapSyncState()
        state.isPaired = true
        state.macName = "Mac Studio"
        state.pairedMacs = [
            YapPairedMac(id: studioID, macName: "Mac Studio", isPrimarySync: true),
            YapPairedMac(id: bookID, macName: "Raj's MacBook Pro")
        ]
        state.updatePairedMac(id: studioID) { $0.chooseIcon("bolt.fill") }
        state.updatePairedMac(id: bookID) { $0.chooseIcon("house.fill") }
        store.saveSyncState(state)

        // The widget extension reads the same file.
        let read = store.loadPairedMacs()
        XCTAssertEqual(read.first { $0.id == studioID }?.resolvedIconSymbolName, "bolt.fill")
        XCTAssertEqual(read.first { $0.id == bookID }?.resolvedIconSymbolName, "house.fill")
        XCTAssertEqual(store.loadSyncState().deviceIconSymbolName(for: bookID, named: "whatever"), "house.fill")
        // A Mac that is not paired is known by its name alone.
        XCTAssertEqual(store.loadSyncState().deviceIconSymbolName(for: UUID(), named: "Mac mini"), "macmini")

        // A sync rewrites the primary's fields from the state, and leaves the symbol.
        var synced = store.loadSyncState()
        synced.lastSyncedAt = 1_766_300_000
        synced.lastServerTime = 99
        synced.macName = "Mac Studio (Office)"
        XCTAssertTrue(synced.reconcilePairedMacs())
        XCTAssertEqual(synced.pairedMac(id: studioID)?.macName, "Mac Studio (Office)")
        XCTAssertEqual(synced.pairedMac(id: studioID)?.iconSymbolName, "bolt.fill")

        // Pairing the same Mac again starts from its record, as `YapSyncManager.pair` does.
        var again = try XCTUnwrap(synced.pairedMac(id: bookID))
        again.macName = "Raj's MacBook Pro"
        synced.upsertPairedMac(again, makePrimary: false)
        XCTAssertEqual(synced.pairedMac(id: bookID)?.iconSymbolName, "house.fill")

        // Other changes to a Mac leave it too.
        synced.updatePairedMac(id: bookID) { $0.computeEnabled = false }
        XCTAssertEqual(synced.pairedMac(id: bookID)?.iconSymbolName, "house.fill")
        store.saveSyncState(synced)
        XCTAssertEqual(store.loadPairedMacs().map(\.resolvedIconSymbolName).sorted(), ["bolt.fill", "house.fill"])
    }

    // MARK: - The Symbol in a Mac's Live Activity

    func testAnActivityIsStartedWithTheSymbolItsMacGoesBy() {
        let named = YapLiveActivityIdentity(launchId: "L", session: session())
        XCTAssertEqual(named.remoteIconSymbolName, "macstudio", "the name decides when nothing was chosen")
        XCTAssertEqual(named.resolvedRemoteIconSymbolName, "macstudio")

        let chosen = YapLiveActivityIdentity(launchId: "L", session: session(icon: "building.2.fill"))
        XCTAssertEqual(chosen.remoteIconSymbolName, "building.2.fill")
        XCTAssertEqual(chosen.resolvedRemoteIconSymbolName, "building.2.fill")
        XCTAssertEqual(chosen.remoteDisplayName, "Mac Studio")
        XCTAssertTrue(YapLiveActivityCoexistence.shows(chosen, session: session(icon: "house.fill")),
                      "another symbol is the same session")
    }

    func testThisIPhonesOwnActivityNeverCarriesAComputersSymbol() throws {
        let local = YapLiveActivityIdentity(launchId: "L", isRemoteMac: false, remoteIconSymbolName: "macstudio")
        XCTAssertNil(local.remoteIconSymbolName)
        XCTAssertNil(try json(local)["remoteIconSymbolName"])
        // And a symbol that is not on the list is never handed to the system.
        let odd = YapLiveActivityIdentity(launchId: "L", isRemoteMac: true, remoteMacName: "Mac mini", remoteIconSymbolName: "trash.fill")
        XCTAssertNil(odd.remoteIconSymbolName)
        XCTAssertEqual(odd.resolvedRemoteIconSymbolName, "macmini")
    }

    func testAnActivityFromBeforeThePickerStillDecodesAndHasASymbol() throws {
        // Attributes as Build 8 to Build 10 wrote them.
        let before = """
        {"launchId":"L","isRemoteMac":true,"remoteMacId":"AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA",
         "remoteMacName":"Raj's MacBook Pro","remoteSessionId":"AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA#1766200000"}
        """
        let identity = try JSONDecoder().decode(YapLiveActivityIdentity.self, from: Data(before.utf8))
        XCTAssertTrue(identity.isRemoteMac)
        XCTAssertNil(identity.remoteIconSymbolName)
        XCTAssertEqual(identity.resolvedRemoteIconSymbolName, "laptopcomputer")
        XCTAssertEqual(identity.remoteMacUUID, studioID)
        XCTAssertEqual(identity.remoteSessionId, "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA#1766200000")

        // Without a name either, it is the plain notebook Build 10 always drew.
        let bare = try JSONDecoder().decode(
            YapLiveActivityIdentity.self, from: Data(#"{"launchId":"L","isRemoteMac":true}"#.utf8)
        )
        XCTAssertEqual(bare.resolvedRemoteIconSymbolName, "laptopcomputer")
        // From before Build 8: this iPhone's own, as ever.
        let old = try JSONDecoder().decode(YapLiveActivityIdentity.self, from: Data(#"{"launchId":"L"}"#.utf8))
        XCTAssertEqual(old.owner, .thisDevice)
        XCTAssertNil(old.remoteIconSymbolName)

        // A malformed symbol costs the symbol and nothing else.
        let odd = try JSONDecoder().decode(
            YapLiveActivityIdentity.self,
            from: Data(#"{"launchId":"L","isRemoteMac":true,"remoteMacName":"Mac mini","remoteSessionId":"s","remoteIconSymbolName":7}"#.utf8)
        )
        XCTAssertNil(odd.remoteIconSymbolName)
        XCTAssertEqual(odd.remoteSessionId, "s")
        XCTAssertEqual(odd.resolvedRemoteIconSymbolName, "macmini")
    }

    func testTheSymbolGoesThroughTheAttributesAndComesBack() throws {
        let identity = YapLiveActivityIdentity(launchId: "L", session: session(icon: "server.rack"))
        XCTAssertEqual(try json(identity)["remoteIconSymbolName"] as? String, "server.rack")
        let back = try JSONDecoder().decode(YapLiveActivityIdentity.self, from: JSONEncoder().encode(identity))
        XCTAssertEqual(back, identity)
        XCTAssertEqual(back.remoteIconSymbolName, "server.rack")
    }

    func testTheStatesSymbolWinsOverTheOneTheActivityWasStartedWith() {
        let identity = YapLiveActivityIdentity(launchId: "L", session: session(icon: "macstudio"))
        // The picker was used while the activity was up: the state has the new one.
        XCTAssertEqual(identity.resolvedRemoteIconSymbolName(current: "house.fill"), "house.fill")
        // A state from before the picker, or one that names nothing usable: the attributes'.
        XCTAssertEqual(identity.resolvedRemoteIconSymbolName(current: nil), "macstudio")
        XCTAssertEqual(identity.resolvedRemoteIconSymbolName(current: ""), "macstudio")
        XCTAssertEqual(identity.resolvedRemoteIconSymbolName(current: "trash.fill"), "macstudio")
        // Neither has one: the name, then the plain notebook.
        let legacy = YapLiveActivityIdentity(launchId: "L", isRemoteMac: true, remoteMacName: "Kitchen iMac")
        XCTAssertEqual(legacy.resolvedRemoteIconSymbolName(current: nil), "desktopcomputer")
        XCTAssertEqual(
            YapLiveActivityIdentity(launchId: "L", isRemoteMac: true).resolvedRemoteIconSymbolName(current: nil),
            "laptopcomputer"
        )
    }

    func testAComputersStateCarriesItsSymbolAndThisIPhonesHasNone() throws {
        let remote = try XCTUnwrap(
            YapLiveActivityContent.remoteMac(status(), privacyLocked: false, iconSymbolName: "building.2.fill")
        )
        XCTAssertEqual(remote.remoteIconSymbolName, "building.2.fill")
        XCTAssertEqual(try json(remote)["remoteIconSymbolName"] as? String, "building.2.fill")
        let back = try JSONDecoder().decode(YapLiveActivityContent.self, from: JSONEncoder().encode(remote))
        XCTAssertEqual(back, remote)

        // Privacy Lock hides what was said. Which computer it is was never hidden.
        let locked = try XCTUnwrap(
            YapLiveActivityContent.remoteMac(status(), privacyLocked: true, showsCatchUp: true, iconSymbolName: "house.fill")
        )
        XCTAssertEqual(locked.remoteIconSymbolName, "house.fill")
        XCTAssertTrue(locked.isPrivacyLocked)

        // Not handed one, or one that is not on the list: none, and the attributes decide.
        XCTAssertNil(YapLiveActivityContent.remoteMac(status(), privacyLocked: false)?.remoteIconSymbolName)
        XCTAssertNil(
            YapLiveActivityContent.remoteMac(status(), privacyLocked: false, iconSymbolName: "trash.fill")?.remoteIconSymbolName
        )

        let local = YapLiveActivityContent(mode: .ambient, startedAt: Date(timeIntervalSince1970: 1_766_200_000))
        XCTAssertNil(local.remoteIconSymbolName)
        XCTAssertNil(try json(local)["remoteIconSymbolName"])
        // The symbol is a few bytes of ActivityKit's 4 KB.
        XCTAssertLessThan(YapLiveActivityPayload.encodedSize(remote), YapLiveActivityPayload.maximumBytes)
        XCTAssertEqual(remote.fittedToPayload().remoteIconSymbolName, "building.2.fill")
    }

    func testAStateFromBeforeThePickerOrWithAMalformedSymbolStillDecodes() throws {
        let content = YapLiveActivityContent.remoteMac(status(mode: .meeting), privacyLocked: false, iconSymbolName: "macmini")
        var written = try json(try XCTUnwrap(content))
        XCTAssertEqual(written["remoteIconSymbolName"] as? String, "macmini")

        // Build 10's state: the key is not there.
        written["remoteIconSymbolName"] = nil
        let before = try JSONDecoder().decode(
            YapLiveActivityContent.self, from: JSONSerialization.data(withJSONObject: written)
        )
        XCTAssertNil(before.remoteIconSymbolName)
        XCTAssertEqual(before.mode, .meeting)
        XCTAssertEqual(before.latestSnippet, "Let's ship the keyboard on Friday.")

        // A number where the symbol's name should be: the activity and its Stop button stay.
        for bad in [7, ["macmini"], "macstudio.gen9", ""] as [Any] {
            written["remoteIconSymbolName"] = bad
            let odd = try JSONDecoder().decode(
                YapLiveActivityContent.self, from: JSONSerialization.data(withJSONObject: written)
            )
            XCTAssertNil(odd.remoteIconSymbolName, "\(bad)")
            XCTAssertEqual(odd.mode, .meeting)
            XCTAssertEqual(YapRemoteMacActivityButton.row(for: odd).last, .stop)
        }
    }

    // MARK: - Choosing Another Symbol While the Activity Is Up

    func testASessionTakesTheSymbolItsMacGoesByNow() {
        let plain = session()
        XCTAssertNil(plain.macIconSymbolName, "the Mac does not know its symbol; the poller hands none over")
        XCTAssertEqual(plain.resolvedIconSymbolName, "macstudio")

        var studio = YapPairedMac(id: studioID, macName: "Mac Studio")
        let book = YapPairedMac(id: bookID, macName: "Raj's MacBook Pro", iconSymbolName: "house.fill")
        XCTAssertEqual(plain.withIcon(of: [book, studio]).macIconSymbolName, "macstudio")

        studio.chooseIcon("bolt.fill")
        let stamped = plain.withIcon(of: [book, studio])
        XCTAssertEqual(stamped.macIconSymbolName, "bolt.fill")
        XCTAssertEqual(stamped.resolvedIconSymbolName, "bolt.fill")
        XCTAssertEqual(stamped.id, plain.id, "the same session")
        XCTAssertEqual(stamped.status, plain.status)

        // A Mac that is no longer paired: its name decides again.
        XCTAssertNil(stamped.withIcon(of: [book]).macIconSymbolName)
        XCTAssertEqual(stamped.withIcon(of: [book]).resolvedIconSymbolName, "macstudio")
        // Only a symbol on the list is ever kept on a session.
        XCTAssertNil(session(icon: "trash.fill").macIconSymbolName)
    }

    func testAnotherSymbolUpdatesTheActivityInPlace() throws {
        let before = session(icon: "macstudio")
        let after = session(icon: "building.2.fill")
        // The card in the Ambient tab is drawn again: the two do not look the same.
        XCTAssertFalse(before.showsSame(as: after))
        XCTAssertTrue(before.showsSame(as: session(icon: "macstudio")))

        // The activity is the same session's: it is updated, not ended and started again.
        let shown = YapLiveActivityIdentity(launchId: "L", session: before)
        XCTAssertEqual(
            YapRemoteMacActivityPolicy.step(
                sessions: [after],
                preference: YapRemoteLiveMirrorPreference(),
                shownSessionID: shown.remoteSessionId,
                activitiesAllowed: true
            ),
            .update(after)
        )

        // And the update is not skipped as "nothing new": the state differs by the symbol.
        let old = try XCTUnwrap(YapLiveActivityContent.remoteMac(
            before.status, privacyLocked: false, iconSymbolName: before.resolvedIconSymbolName,
            now: Date(timeIntervalSince1970: 1_766_200_400)
        ))
        let new = try XCTUnwrap(YapLiveActivityContent.remoteMac(
            after.status, privacyLocked: false, iconSymbolName: after.resolvedIconSymbolName,
            now: Date(timeIntervalSince1970: 1_766_200_400)
        ))
        XCTAssertNotEqual(old, new)
        XCTAssertEqual(new.remoteIconSymbolName, "building.2.fill")
        // What is drawn follows the state, whatever the activity was started with.
        XCTAssertEqual(shown.resolvedRemoteIconSymbolName(current: new.remoteIconSymbolName), "building.2.fill")
        XCTAssertEqual(shown.resolvedRemoteIconSymbolName(current: old.remoteIconSymbolName), "macstudio")
    }

    func testTheAppFollowsAChangedSymbolAllTheWayToTheActivity() throws {
        // Mac Sync → a Mac: the picker saves through the sync manager.
        let view = try code("Yap/Views/MacSyncView.swift")
        XCTAssertTrue(view.contains("PairedMacIconPicker(selection: mac.resolvedIconSymbolName)"))
        XCTAssertTrue(view.contains("sync.setIcon(icon.symbolName, for: mac.id)"))
        XCTAssertTrue(view.contains("ForEach(YapDeviceIconCatalog.all)"))
        XCTAssertFalse(view.contains("enum YapMacSymbol"), "one rule for a Mac's symbol, in YapCore")

        let sync = try code("Yap/Services/YapSyncManager.swift")
        let setter = try XCTUnwrap(sync.range(of: "func setIcon(_ symbolName: String?, for macID: UUID) {"))
        let body = String(sync[setter.lowerBound...].prefix(600))
        XCTAssertTrue(body.contains("next.updatePairedMac(id: macID) { $0.chooseIcon(symbolName) }"))
        XCTAssertTrue(body.contains("commit(next)"), "saved to the shared container at once")

        // The app model hears of it and tells the service, a turn later.
        let model = try code("Yap/Services/YapDictationBridge.swift")
        XCTAssertTrue(model.contains(".map { $0.macs.map { [$0.id.uuidString, $0.macName, $0.resolvedIconSymbolName] } }"))
        XCTAssertTrue(model.contains("self?.remoteMac.pairedMacsChanged()"))

        // The service stamps every session and hands the symbol to the activity's state.
        let service = try code("Yap/Services/YapRemoteMacSessionService.swift")
        XCTAssertTrue(service.contains("let next = answered.map { $0.withIcon(of: macs) }"))
        XCTAssertTrue(service.contains("iconSymbolName: session.resolvedIconSymbolName"))
        let changed = try XCTUnwrap(service.range(of: "func pairedMacsChanged() {"))
        let changedBody = String(service[changed.lowerBound...].prefix(260))
        XCTAssertTrue(changedBody.contains("replaceSessions(with: sessions)"))
        XCTAssertTrue(changedBody.contains("reconcile()"))

        // No screen of Yap draws a paired Mac with a symbol of its own choosing any more.
        for file in ["Yap/Views/ComputeSettingsView.swift", "Yap/Views/OnboardingFlowView.swift",
                     "Yap/Views/RemoteMacSessionBanner.swift", "Yap/Views/MacSyncView.swift"] {
            let text = try code(file)
            XCTAssertFalse(text.contains("YapMacSymbol"), file)
            XCTAssertTrue(text.contains("resolvedIconSymbolName"), file)
        }
        XCTAssertTrue(try code("Shared/YapLiveActivityAttributes.swift").contains("remoteIconSymbolName: remoteIconSymbolName"))
    }

    // MARK: - The Symbol on the Widgets

    func testTheWidgetsShowTheSymbolAndHideItWithTheNameUnderPrivacyLock() {
        let studio = YapPairedMac(id: studioID, macName: "Mac Studio", isPrimarySync: true, iconSymbolName: "bolt.fill")
        let book = YapPairedMac(id: bookID, macName: "Raj's MacBook Pro", iconSymbolName: "house.fill")

        func compute(locked: Bool) -> YapComputeWidgetSnapshot {
            YapWidgetSnapshotBuilder.compute(
                computers: [studio, book],
                computePreference: YapComputePreference(mode: .specificMac(bookID)),
                speechEngine: .parakeetLocal,
                modelTier: .smart,
                bridgeStatus: nil,
                privacyLockEnabled: locked
            )
        }
        let open = compute(locked: false)
        XCTAssertEqual(open.computers.map(\.symbolName), ["bolt.fill", "house.fill"])
        XCTAssertEqual(open.routeComputerSymbolName, "house.fill", "the Mac voice goes to")
        let locked = compute(locked: true)
        XCTAssertEqual(locked.computers.map(\.symbolName), ["desktopcomputer", "desktopcomputer"])
        XCTAssertEqual(locked.routeComputerSymbolName, YapWidgetPrivacy.computerSymbolName)

        func launchpad(locked: Bool, computers: [YapPairedMac]) -> YapLaunchpadWidgetSnapshot {
            YapWidgetSnapshotBuilder.launchpad(
                isDictating: false, isMeetingOn: false, isAmbientOn: false, bridgeStatus: nil,
                computers: computers, computePreference: YapComputePreference(mode: .thisDeviceOnly),
                privacyLockEnabled: locked
            )
        }
        XCTAssertEqual(launchpad(locked: false, computers: [studio, book]).computerSymbolName, "bolt.fill")
        XCTAssertEqual(launchpad(locked: true, computers: [studio, book]).computerSymbolName, "desktopcomputer")
        XCTAssertNil(launchpad(locked: false, computers: []).computerSymbolName)
        // Nothing chosen: what the name says, as everywhere else.
        XCTAssertEqual(
            launchpad(locked: false, computers: [YapPairedMac(id: studioID, macName: "Mac mini", isPrimarySync: true)])
                .computerSymbolName,
            "macmini"
        )
    }

    // MARK: - The Expanded Dynamic Island, Counted

    private typealias Island = YapExpandedIslandLayout

    private let longBullets = [
        "Kim was selected as a guide for the autumn walking tour of the old town and its markets",
        "Opinions were shared on first impressions before the group settled on a plan for the week",
        "There was a discussion about different types of attire for the opening night and after"
    ]

    /// Every state the expanded island can be asked to draw, with whose it is.
    private func everyState() -> [(name: String, content: YapLiveActivityContent, owner: YapLiveActivityOwner)] {
        var states: [(String, YapLiveActivityContent, YapLiveActivityOwner)] = []
        let start = Date(timeIntervalSince1970: 1_766_200_000)
        let line = String(repeating: "So the plan is to ship the keyboard on Friday. ", count: 8)

        for mode in [YapLiveSessionMode.ambient, .meeting, .voiceBridge, .dictating] {
            for paused in [false, true] {
                for locked in [false, true] {
                    for bullets in 0...3 {
                        for showsCatchUp in [false, true] where showsCatchUp || bullets == 0 {
                            for countdown in [nil, 3] as [Int?] where countdown == nil || mode == .dictating {
                                let content = YapLiveActivityContent(
                                    mode: mode,
                                    startedAt: start,
                                    isPaused: paused,
                                    turnCount: locked ? 0 : 128,
                                    latestSpeaker: "Speaker 2",
                                    latestSnippet: locked ? YapLiveActivityLine.privacyLockText : line,
                                    isListening: !paused,
                                    isPrivacyLocked: locked,
                                    bookmarkCount: 12,
                                    showingCatchUp: showsCatchUp && mode.capturesTurns,
                                    catchUpWindowMinutes: 15,
                                    catchUpBullets: locked
                                        ? [YapLiveActivityLine.privacyLockText]
                                        : Array(longBullets.prefix(bullets)),
                                    finishCountdown: countdown,
                                    pausedByUser: paused,
                                    waveform: mode.showsWaveform ? YapWaveformBars(levels: [0.2, 0.8, 0.5]) : nil
                                )
                                let name = "\(mode.rawValue) paused=\(paused) locked=\(locked) bullets=\(bullets) "
                                    + "catchUp=\(showsCatchUp) countdown=\(countdown ?? 0)"
                                states.append((name, content, .thisDevice))
                                if mode == .ambient || mode == .meeting {
                                    states.append((name, content, .pairedComputer))
                                }
                            }
                        }
                    }
                }
            }
        }
        // A dictation's result, the tallest there is.
        let text = String(repeating: "Draft the release notes and send them over before lunch. ", count: 6)
        let result = YapLiveActivityContent(
            mode: .completed,
            startedAt: start,
            latestSnippet: text,
            isListening: false,
            completion: YapDictationCompletion(
                outcome: .pasted(appName: "Visual Studio Code Insiders", macName: "Raj's MacBook Pro 16-inch"),
                text: text
            ).processed(by: "Raj's Mac Studio in the Office")
        )
        states.append(("completed", result, .thisDevice))
        return states
    }

    func testTheButtonsEndAboveTheCutInEveryStateThereIs() {
        let states = everyState()
        XCTAssertGreaterThan(states.count, 120)
        XCTAssertEqual(Island.bottomRegionHeight, 97, "measured on an iPhone 16 Pro: 147 less 49, with a point kept back")
        XCTAssertGreaterThanOrEqual(Island.minimumClearance, 8)

        var tallest = 0.0
        for (name, content, owner) in states {
            let label = "\(owner.rawValue): \(name)"
            let bottom = Island.contentBottom(for: content, owner: owner)
            XCTAssertGreaterThanOrEqual(Island.clearance(for: content, owner: owner), Island.minimumClearance, label)
            XCTAssertLessThanOrEqual(Island.regionHeight(for: content, owner: owner), Island.bottomRegionHeight, label)
            XCTAssertEqual(Island.clearance(for: content, owner: owner), Island.bottomRegionHeight - bottom, label)
            if content.mode != .completed {
                // The buttons are whole: all 28 points of them, over the cut.
                let body = Island.maximumBodyHeight(for: content, owner: owner)
                XCTAssertNotNil(body, label)
                XCTAssertEqual(bottom, Island.topInset + (body ?? 0) + Island.spacing + Island.buttonHeight, label)
                XCTAssertGreaterThan(body ?? 0, 0, label)
            } else {
                XCTAssertNil(Island.maximumBodyHeight(for: content, owner: owner), "a result has no buttons")
                XCTAssertEqual(bottom, Island.topInset + Island.resultHeight(for: content))
                XCTAssertLessThanOrEqual(bottom, Island.topInset + Island.resultMaximumHeight)
            }
            tallest = max(tallest, bottom)
        }
        // The tallest of all: this iPhone's two lines with their counts.
        XCTAssertEqual(tallest, 89)
    }

    func testAComputersCatchUpShowsTwoBulletsAndThisIPhonesThree() {
        XCTAssertEqual(Island.maximumBullets(for: .pairedComputer), 2)
        XCTAssertEqual(Island.maximumBullets(for: .thisDevice), 3)
        XCTAssertEqual(YapLiveActivityCatchUp.maximumBullets, 3, "what a state can carry")

        let remote = YapLiveActivityContent.remoteMac(
            status(bullets: longBullets), privacyLocked: false, showsCatchUp: true, iconSymbolName: "laptopcomputer"
        )!
        XCTAssertEqual(remote.catchUpBullets.count, 3, "all three are in the state, for the Lock Screen")
        XCTAssertEqual(Island.bullets(of: remote, owner: .pairedComputer), Array(remote.catchUpBullets.prefix(2)))
        XCTAssertEqual(Island.bullets(of: remote, owner: .thisDevice).count, 3)

        // What Build 9 got wrong on an iPhone 16 Pro: this state, with the buttons cut off.
        // Label 15, 3, two bullets 34, 6, buttons 28: they end 86 points down, 11 over the cut.
        XCTAssertEqual(Island.maximumBodyHeight(for: remote, owner: .pairedComputer), 52)
        XCTAssertEqual(Island.contentBottom(for: remote, owner: .pairedComputer), 86)
        XCTAssertEqual(Island.clearance(for: remote, owner: .pairedComputer), 11)
        XCTAssertEqual(Island.regionHeight(for: remote, owner: .pairedComputer), 90)
        // A third bullet under the label would have left the buttons 7 points short.
        let third = Island.contentBottom(for: remote, owner: .pairedComputer) + Island.bulletSpacing + Island.bulletRowHeight
        XCTAssertGreaterThan(third, Island.bottomRegionHeight)

        // This iPhone's own says "Catch-Up · 5m" in its header, and has the row for a third.
        var local = remote
        local.remoteIconSymbolName = nil
        XCTAssertEqual(Island.maximumBodyHeight(for: local, owner: .thisDevice), 52)
        XCTAssertEqual(Island.contentBottom(for: local, owner: .thisDevice), 86)

        // Fewer bullets than there is room for: as many rows as there are bullets.
        for count in 1...3 {
            var some = remote
            some.catchUpBullets = Array(longBullets.prefix(count))
            XCTAssertEqual(Island.bullets(of: some, owner: .pairedComputer).count, min(count, 2))
            XCTAssertEqual(Island.bullets(of: some, owner: .thisDevice).count, count)
        }
        XCTAssertEqual(Island.bulletsHeight(count: 0), 0)
        XCTAssertEqual(Island.bulletsHeight(count: 1), 16)
        XCTAssertEqual(Island.bulletsHeight(count: 2), 34)
        XCTAssertEqual(Island.bulletsHeight(count: 3), 52)
    }

    func testCatchUpWithNothingToShowHasNoBulletsToCount() {
        // Privacy Lock, and nothing heard: one line each, drawn as the latest line is.
        let locked = YapLiveActivityContent.remoteMac(status(), privacyLocked: true, showsCatchUp: true)!
        XCTAssertFalse(locked.showsCatchUpBullets)
        XCTAssertEqual(Island.bullets(of: locked, owner: .pairedComputer), [])
        XCTAssertEqual(Island.maximumBodyHeight(for: locked, owner: .pairedComputer), 40)

        let empty = YapLiveActivityContent.remoteMac(status(bullets: []), privacyLocked: false, showsCatchUp: true)!
        XCTAssertFalse(empty.showsCatchUpBullets)
        XCTAssertEqual(Island.bullets(of: empty, owner: .pairedComputer), [])

        // The live line: no bullets, whatever the state carries.
        let live = YapLiveActivityContent.remoteMac(status(), privacyLocked: false)!
        XCTAssertEqual(Island.bullets(of: live, owner: .pairedComputer), [])
        XCTAssertEqual(Island.contentBottom(for: live, owner: .pairedComputer), 74)
    }

    func testTheLockScreenGivesABulletTwoLinesOnlyWhenAllOfThemFit() {
        typealias Lock = YapLockScreenCatchUpLayout
        // This iPhone's banner leaves the bullets 72 points, a computer's 64.
        XCTAssertEqual(Lock.linesPerBullet(bulletCount: 3, maximumHeight: 72), 1)
        XCTAssertEqual(Lock.linesPerBullet(bulletCount: 2, maximumHeight: 72), 2)
        XCTAssertEqual(Lock.linesPerBullet(bulletCount: 1, maximumHeight: 72), 2)
        XCTAssertEqual(Lock.linesPerBullet(bulletCount: 3, maximumHeight: 64), 1)
        XCTAssertEqual(Lock.linesPerBullet(bulletCount: 2, maximumHeight: 64), 1, "two of two lines are 65.7 points")
        XCTAssertEqual(Lock.linesPerBullet(bulletCount: 1, maximumHeight: 64), 2)
        XCTAssertEqual(Lock.linesPerBullet(bulletCount: 0, maximumHeight: 64), 1)
        // Whatever it says fits, at every text size.
        for textSize in YapActivityTextSize.allCases {
            for height in [40.0, 56, 64, 72] {
                for count in 1...3 {
                    let shown = Lock.shownBulletCount(bulletCount: count, maximumHeight: height, textSize: textSize)
                    let lines = Lock.linesPerBullet(bulletCount: shown, maximumHeight: height, textSize: textSize)
                    let used = Lock.height(bulletCount: shown, linesPerBullet: lines, textSize: textSize)
                    XCTAssertLessThanOrEqual(used, height, "\(count) bullets in \(height) at \(textSize)")
                    XCTAssertGreaterThanOrEqual(shown, 1)
                }
            }
        }
        // A line of a bullet is 16 points and two are 34; larger text has room for fewer.
        XCTAssertEqual(Lock.height(bulletCount: 3, linesPerBullet: 1), 54)
        XCTAssertEqual(Lock.height(bulletCount: 2, linesPerBullet: 2), 71)
        XCTAssertEqual(Lock.shownBulletCount(bulletCount: 3, maximumHeight: 61, textSize: .xLarge), 3)
        XCTAssertEqual(Lock.shownBulletCount(bulletCount: 3, maximumHeight: 61, textSize: .xxLarge), 2)
        XCTAssertEqual(Lock.shownBulletCount(bulletCount: 3, maximumHeight: 72), 3)
        XCTAssertEqual(Lock.shownBulletCount(bulletCount: 3, maximumHeight: 64), 3)
        XCTAssertEqual(Lock.shownBulletCount(bulletCount: 3, maximumHeight: 40), 2)
    }

    func testTheWidgetDrawsWhatWasCountedAndFitsNothingWhileDrawing() throws {
        let widget = try code("YapLiveActivity/YapLiveActivityWidget.swift")

        // Nothing is tried for size while it is drawn, in the island or on the Lock Screen.
        XCTAssertFalse(widget.contains("ViewThatFits"))
        XCTAssertFalse(widget.contains("YapHeightCap"))
        XCTAssertFalse(widget.contains(": Layout {\n    let maximum"))

        // The island's bullets are the counted ones, a line each, in rows of the counted height.
        XCTAssertTrue(widget.contains(
            "YapIslandCatchUpBullets(bullets: YapExpandedIslandLayout.bullets(of: state, owner: .pairedComputer))"
        ))
        XCTAssertTrue(widget.contains(
            "YapIslandCatchUpBullets(bullets: YapExpandedIslandLayout.bullets(of: state, owner: .thisDevice))"
        ))
        let start = try XCTUnwrap(widget.range(of: "private struct YapIslandCatchUpBullets: View {"))
        let bullets = String(widget[start.lowerBound...].prefix(520))
        XCTAssertTrue(bullets.contains("YapCatchUpBulletRow(text: bullet, lineLimit: 1)"))
        XCTAssertTrue(bullets.contains(".frame(height: CGFloat(YapExpandedIslandLayout.bulletRowHeight))"))

        // What stands over the buttons is held to what it was counted for, and cut there.
        XCTAssertTrue(widget.contains(".yapIslandBody(state, owner: .thisDevice)"))
        XCTAssertTrue(widget.contains(".yapIslandBody(state, owner: .pairedComputer)"))
        XCTAssertTrue(widget.contains("maxHeight: YapExpandedIslandLayout.maximumBodyHeight(for: state, owner: owner)"))
        XCTAssertTrue(widget.contains("nonisolated static let islandHeight = CGFloat(YapExpandedIslandLayout.buttonHeight)"))

        // The island's text does not grow with the text size setting: every part of it is
        // held to the size the counting is for. The Lock Screen banner's does, two sizes.
        XCTAssertTrue(widget.contains("dynamicTypeSize(...YapIslandMetrics.largestIslandTextSize)"))
        XCTAssertTrue(widget.contains("static let largestIslandTextSize = DynamicTypeSize.large"))
        XCTAssertEqual(widget.components(separatedBy: ".yapIslandTextSize()").count - 1, 5,
                       "the island's leading, trailing, bottom, compact and minimal")
        XCTAssertTrue(widget.contains("dynamicTypeSize(...YapIslandMetrics.largestLockScreenTextSize)"))
        XCTAssertTrue(widget.contains("static let largestLockScreenTextSize = DynamicTypeSize.xxLarge"))
        XCTAssertEqual(widget.components(separatedBy: ".yapLockScreenTextSize()").count - 1, 1,
                       "the Lock Screen banner, and nothing in the island")
        XCTAssertFalse(widget.contains("yapActivityTextSize()"), "no one clamp for both any more")

        // In the island the computer is its symbol alone; the Lock Screen names it.
        XCTAssertTrue(widget.contains(
            "YapRemoteBadge(symbolName: remoteSymbol, name: remote.remoteDisplayName, showsName: false)"
        ))
        XCTAssertEqual(widget.components(separatedBy: "showsName: false").count - 1, 1)
        XCTAssertTrue(widget.contains("YapRemoteGlyph(symbolName: remoteSymbol, isDimmed: state.isPaused || context.isStale)"))
        XCTAssertTrue(widget.contains(
            "symbolName: identity.resolvedRemoteIconSymbolName(current: state.remoteIconSymbolName),\n"
                + "                    name: identity.remoteDisplayName"
        ))
        XCTAssertTrue(widget.contains(".accessibilityLabel(\"On \\(name)\")"), "VoiceOver still reads the name")
        // No symbol is typed into the computer's views any more: it is the one that was chosen.
        XCTAssertFalse(widget.contains("Image(systemName: \"laptopcomputer\")"))
    }

    // MARK: - A Dictation's Result

    private let said = String(repeating: "Draft the release notes and send them over before lunch. ", count: 6)

    private func result(_ completion: YapDictationCompletion, text: String? = nil, locked: Bool = false) -> YapLiveActivityContent {
        YapLiveActivityContent(
            mode: .completed,
            startedAt: Date(timeIntervalSince1970: 1_766_200_000),
            latestSnippet: text,
            isListening: false,
            isPrivacyLocked: locked,
            completion: completion
        )
    }

    /// Every kind of result there is, with titles and small print of every length.
    private func everyResult() -> [(name: String, content: YapLiveActivityContent)] {
        let long = YapDictationCompletion(
            outcome: .pasted(appName: "Visual Studio Code Insiders", macName: "Raj's MacBook Pro 16-inch"), text: said
        )
        let short = YapDictationCompletion(outcome: .pasted(appName: "Notes", macName: "Mac"), text: said)
        let copied = YapDictationCompletion(outcome: nil, text: said)
        let chinese = YapDictationCompletion(outcome: .pasted(appName: "备忘录备忘录备忘录", macName: "拉杰的工作室电脑"), text: said)
        var results: [(String, YapLiveActivityContent)] = [
            ("pasted, long title", result(long, text: said)),
            ("pasted, long title, processed on a Mac", result(long.processed(by: "Raj's Mac Studio in the Office"), text: said)),
            ("pasted, short title", result(short, text: said)),
            ("pasted, short title, processed on a Mac", result(short.processed(by: "Mac Studio"), text: said)),
            ("pasted, Chinese names", result(chinese, text: said)),
            ("copied", result(copied, text: said)),
            ("copied, processed on a Mac", result(copied.processed(by: "Raj's Mac Studio in the Office"), text: said)),
            ("inserted in keyboard", result(.insertedInKeyboard(text: said), text: said)),
            ("meeting saved", result(.meetingSaved(turnCount: 128, duration: 3_754))),
            ("nothing recorded", result(.meetingEnded(turnCount: 0, duration: 0))),
            ("nothing heard", result(.nothingHeard)),
            ("failed", result(.failed(String(repeating: "The microphone is in use by another app. ", count: 4)))),
            ("timed out", result(.timedOut))
        ]
        for (name, content) in results where content.completion != nil {
            let locked = content.completion!.redactedForPrivacyLock()
            results.append((
                "locked: \(name)",
                result(locked, text: locked.hasText ? YapLiveActivityLine.privacyLockText : nil, locked: true)
            ))
        }
        return results
    }

    func testAResultInTheIslandIsGivenLinesThatFitAndNothingIsCutOff() {
        let results = everyResult()
        XCTAssertEqual(results.count, 26)
        XCTAssertEqual(Island.resultMaximumHeight, 84)

        for (name, content) in results {
            let lines = Island.resultLines(for: content)
            // Every part there is has a line, and no part more than two.
            XCTAssertTrue((1...2).contains(lines.title), name)
            XCTAssertEqual(lines.text > 0, content.completion?.hasText == true, name)
            XCTAssertTrue((1...2).contains(lines.detail), name)
            XCTAssertLessThanOrEqual(lines.text, 2, name)
            // It fits: under 84 points, and the region with its inset under what the
            // island has. Nothing is left for `.clipped()` to hide.
            XCTAssertLessThanOrEqual(Island.resultHeight(for: content), Island.resultMaximumHeight, name)
            XCTAssertLessThanOrEqual(Island.regionHeight(for: content, owner: .thisDevice), Island.bottomRegionHeight, name)
            XCTAssertGreaterThanOrEqual(Island.clearance(for: content, owner: .thisDevice), 13, name)
            XCTAssertEqual(Island.bottomInset(for: content, owner: .thisDevice), Island.resultBottomInset, name)
        }

        // A title of two lines leaves what was said one, and the small print one.
        let long = results[1].content
        XCTAssertEqual(long.titleText, "Pasted into Visual Studio Code Insiders on Raj's MacBook Pro 16-inch")
        XCTAssertEqual(Island.resultLines(for: long), YapDictationResultLines(title: 2, text: 1, detail: 1))
        XCTAssertEqual(Island.resultHeight(for: long), 84, "38, 6, 18, 6, 15, and 1 for the symbol")
        // All of them two would be 119: what the island was asked for before, and cut.
        XCTAssertEqual(
            YapDictationResultLayout.height(
                of: YapDictationResultLines(title: 2, text: 2, detail: 2), spacing: Island.resultSpacing, textSize: .regular
            ),
            119
        )
        // A title of one line leaves what was said two.
        XCTAssertEqual(Island.resultLines(for: results[2].content), YapDictationResultLines(title: 1, text: 2, detail: 1))
        XCTAssertEqual(Island.resultLines(for: results[5].content), YapDictationResultLines(title: 1, text: 2, detail: 1))
        XCTAssertEqual(Island.resultHeight(for: results[5].content), 84)
        // Nothing said: the small print has two lines to say why.
        XCTAssertEqual(Island.resultLines(for: results[8].content), YapDictationResultLines(title: 1, text: 0, detail: 2))
        XCTAssertEqual(Island.resultLines(for: results[11].content), YapDictationResultLines(title: 1, text: 0, detail: 2))
        // The buttons' inset is still the buttons'.
        let live = YapLiveActivityContent(mode: .ambient, startedAt: Date())
        XCTAssertEqual(Island.bottomInset(for: live, owner: .thisDevice), Island.bottomInset)
        XCTAssertEqual(Island.bottomInset(for: live, owner: .pairedComputer), Island.bottomInset)
    }

    func testATitleGetsOneLineWhenItIsShortAndTwoWhenItIsNot() {
        typealias Result = YapDictationResultLayout
        XCTAssertEqual(Result.titleLines("Meeting Saved", textSize: .regular), 1)
        XCTAssertEqual(Result.titleLines("Copied to Clipboard · 1,204 words", textSize: .regular), 1)
        XCTAssertEqual(Result.titleLines("Pasted into Notes on Raj's MacBook Pro", textSize: .regular), 1)
        XCTAssertEqual(Result.titleLines("Pasted into Notes on Raj's MacBook Pro", textSize: .xxLarge), 2, "larger letters")
        XCTAssertEqual(
            Result.titleLines("Pasted into Visual Studio Code Insiders on Raj's MacBook Pro 16-inch", textSize: .regular), 2
        )
        // A Chinese letter is two wide: twenty of them are a line, forty are not.
        XCTAssertEqual(Result.titleLines(String(repeating: "备", count: 19), textSize: .regular), 1)
        XCTAssertEqual(Result.titleLines(String(repeating: "备", count: 40), textSize: .regular), 2)
        // An accent or a middle dot is not.
        XCTAssertEqual(
            YapActivityTextSize.regular.estimatedWidth(of: "é·…", style: .caption),
            YapActivityTextSize.regular.estimatedWidth(of: "abc", style: .caption)
        )
        XCTAssertEqual(Result.titleLines("", textSize: .regular), 1)
        // A part with no lines takes no room and no gap.
        XCTAssertEqual(
            Result.height(of: YapDictationResultLines(title: 1, text: 0, detail: 0), spacing: 7, textSize: .regular), 18
        )
        XCTAssertEqual(
            Result.height(of: YapDictationResultLines(title: 1, text: 0, detail: 2), spacing: 7, textSize: .regular), 56
        )
    }

    // MARK: - The Lock Screen Banner

    private typealias Banner = YapLockScreenLayout

    func testTextIsCountedAsTallAsItMeasures() {
        // Rounded up from what an iPhone 16 Pro simulator draws: 18.00 and 38.00, 15.67
        // and 33.67, 14.33 and 30.33 at the default size.
        XCTAssertEqual(YapActivityTextSize.regular.height(of: .subheadline), 18)
        XCTAssertEqual(YapActivityTextSize.regular.height(of: .subheadline, lines: 2), 38)
        XCTAssertEqual(YapActivityTextSize.regular.height(of: .footnote), 16)
        XCTAssertEqual(YapActivityTextSize.regular.height(of: .footnote, lines: 2), 34)
        XCTAssertEqual(YapActivityTextSize.regular.height(of: .caption), 15)
        XCTAssertEqual(YapActivityTextSize.regular.height(of: .caption, lines: 2), 31)
        XCTAssertEqual(YapActivityTextSize.xLarge.height(of: .subheadline, lines: 2), 43)
        XCTAssertEqual(YapActivityTextSize.xxLarge.height(of: .subheadline, lines: 2), 47)
        XCTAssertEqual(YapActivityTextSize.xxLarge.height(of: .footnote), 21)
        XCTAssertEqual(YapActivityTextSize.regular.height(of: .caption, lines: 0), 0)
        // The island's rows are the default size's.
        XCTAssertEqual(Island.lineHeight, YapActivityTextSize.regular.height(of: .subheadline))
        XCTAssertEqual(Island.twoLineHeight, YapActivityTextSize.regular.height(of: .subheadline, lines: 2))
        XCTAssertEqual(Island.bulletRowHeight, YapActivityTextSize.regular.height(of: .footnote))
        XCTAssertEqual(Island.countsRowHeight, YapActivityTextSize.regular.height(of: .caption))
        // Larger text is never counted shorter.
        for style in [YapActivityTextStyle.subheadline, .footnote, .caption] {
            for lines in 1...3 {
                XCTAssertLessThan(
                    YapActivityTextSize.regular.height(of: style, lines: lines),
                    YapActivityTextSize.xLarge.height(of: style, lines: lines)
                )
                XCTAssertLessThan(
                    YapActivityTextSize.xLarge.height(of: style, lines: lines),
                    YapActivityTextSize.xxLarge.height(of: style, lines: lines)
                )
            }
        }
    }

    func testTheBannerFitsIn160PointsInEveryStateAtEveryTextSize() {
        XCTAssertEqual(Banner.maximumHeight, 160)
        var states = everyState().filter { $0.content.mode != .completed }
        states += everyResult().map { ($0.name, $0.content, YapLiveActivityOwner.thisDevice) }
        XCTAssertGreaterThan(states.count, 140)

        var tallest = 0.0
        for textSize in YapActivityTextSize.allCases {
            for (name, content, owner) in states {
                let label = "\(textSize) \(owner.rawValue): \(name)"
                let height = Banner.height(for: content, owner: owner, textSize: textSize)
                XCTAssertLessThanOrEqual(height, Banner.maximumHeight - Banner.minimumClearance, label)
                XCTAssertLessThanOrEqual(
                    Banner.bodyHeight(for: content, owner: owner, textSize: textSize),
                    Banner.bodyRoom(for: content, owner: owner, textSize: textSize),
                    label
                )
                // Something is always shown: a line, a bullet, a part of a result.
                XCTAssertGreaterThan(Banner.bodyHeight(for: content, owner: owner, textSize: textSize), 0, label)
                XCTAssertTrue((1...2).contains(Banner.bodyLines(for: content, owner: owner, textSize: textSize)), label)
                if content.showsCatchUpBullets {
                    let shown = Banner.catchUp(for: content, owner: owner, textSize: textSize)
                    XCTAssertTrue((1...content.catchUpBullets.count).contains(shown.bulletCount), label)
                    XCTAssertTrue((1...2).contains(shown.linesPerBullet), label)
                }
                if content.mode == .completed {
                    let lines = Banner.resultLines(for: content, textSize: textSize)
                    XCTAssertGreaterThanOrEqual(lines.title, 1, label)
                    XCTAssertEqual(lines.text > 0, content.completion?.hasText == true, label)
                    XCTAssertGreaterThanOrEqual(lines.detail, 1, label)
                }
                tallest = max(tallest, height)
            }
        }
        XCTAssertEqual(tallest, 159, "a meeting's Catch-Up of two bullets, two lines each")
    }

    func testLargerTextShowsFewerLinesAndFewerBulletsOnTheLockScreen() {
        let remote = YapLiveActivityContent.remoteMac(
            status(bullets: longBullets), privacyLocked: false, showsCatchUp: true, iconSymbolName: "laptopcomputer"
        )!
        // A computer's Catch-Up: three bullets, and two at the largest size.
        XCTAssertEqual(Banner.catchUp(for: remote, owner: .pairedComputer, textSize: .regular),
                       YapLockScreenCatchUp(bulletCount: 3, linesPerBullet: 1))
        XCTAssertEqual(Banner.catchUp(for: remote, owner: .pairedComputer, textSize: .xLarge),
                       YapLockScreenCatchUp(bulletCount: 3, linesPerBullet: 1))
        XCTAssertEqual(Banner.catchUp(for: remote, owner: .pairedComputer, textSize: .xxLarge),
                       YapLockScreenCatchUp(bulletCount: 2, linesPerBullet: 1))
        XCTAssertEqual(Banner.height(for: remote, owner: .pairedComputer, textSize: .regular), 148)
        XCTAssertEqual(Banner.height(for: remote, owner: .pairedComputer, textSize: .xLarge), 156)
        XCTAssertEqual(Banner.height(for: remote, owner: .pairedComputer, textSize: .xxLarge), 141)
        // Three at the largest size would be 164 points: over.
        XCTAssertGreaterThan(
            Banner.frameHeight(for: remote, owner: .pairedComputer, textSize: .xxLarge)
                + YapLockScreenCatchUpLayout.height(bulletCount: 3, linesPerBullet: 1, textSize: .xxLarge),
            Banner.maximumHeight
        )

        // This iPhone's: the same, and two bullets get two lines each at the default size.
        var local = remote
        local.remoteIconSymbolName = nil
        XCTAssertEqual(Banner.catchUp(for: local, owner: .thisDevice, textSize: .regular).bulletCount, 3)
        XCTAssertEqual(Banner.catchUp(for: local, owner: .thisDevice, textSize: .xLarge).bulletCount, 3)
        XCTAssertEqual(Banner.catchUp(for: local, owner: .thisDevice, textSize: .xxLarge).bulletCount, 2)
        local.catchUpBullets = Array(longBullets.prefix(2))
        XCTAssertEqual(Banner.catchUp(for: local, owner: .thisDevice, textSize: .regular),
                       YapLockScreenCatchUp(bulletCount: 2, linesPerBullet: 2))
        XCTAssertEqual(Banner.catchUp(for: local, owner: .thisDevice, textSize: .xLarge),
                       YapLockScreenCatchUp(bulletCount: 2, linesPerBullet: 1))
        // No bullets to show: none are counted.
        let live = YapLiveActivityContent.remoteMac(status(), privacyLocked: false)!
        XCTAssertEqual(Banner.catchUp(for: live, owner: .pairedComputer, textSize: .regular).bulletCount, 0)

        // What a computer heard: two lines, and one once the text is larger.
        XCTAssertEqual(Banner.bodyLines(for: live, owner: .pairedComputer, textSize: .regular), 2)
        XCTAssertEqual(Banner.bodyLines(for: live, owner: .pairedComputer, textSize: .xLarge), 1)
        XCTAssertEqual(Banner.bodyLines(for: live, owner: .pairedComputer, textSize: .xxLarge), 1)
        XCTAssertEqual(Banner.height(for: live, owner: .pairedComputer, textSize: .regular), 156)
        // Two lines a size up would be 166 points: what the first round measured as 177
        // before the rows were counted, and why it held the text to the default size.
        XCTAssertGreaterThan(
            Banner.frameHeight(for: live, owner: .pairedComputer, textSize: .xLarge)
                + YapActivityTextSize.xLarge.height(of: .subheadline, lines: 2),
            Banner.maximumHeight
        )

        // This iPhone's latest line: two with its counts under it, one at the larger
        // sizes; without counts (Privacy Lock) there is room for two at every size.
        let start = Date(timeIntervalSince1970: 1_766_200_000)
        let ambient = YapLiveActivityContent(mode: .ambient, startedAt: start, turnCount: 128, latestSnippet: said)
        XCTAssertNotNil(ambient.countText)
        XCTAssertEqual(Banner.bodyLines(for: ambient, owner: .thisDevice, textSize: .regular), 2)
        XCTAssertEqual(Banner.bodyLines(for: ambient, owner: .thisDevice, textSize: .xLarge), 1)
        XCTAssertEqual(Banner.bodyLines(for: ambient, owner: .thisDevice, textSize: .xxLarge), 1)
        let locked = YapLiveActivityContent(
            mode: .ambient, startedAt: start, latestSnippet: YapLiveActivityLine.privacyLockText, isPrivacyLocked: true
        )
        XCTAssertNil(locked.countText)
        for textSize in YapActivityTextSize.allCases {
            XCTAssertEqual(Banner.bodyLines(for: locked, owner: .thisDevice, textSize: textSize), 2, "\(textSize)")
        }
        // A meeting's line stands under its waveform, and is one at every size.
        let meeting = YapLiveActivityContent(
            mode: .meeting, startedAt: start, turnCount: 128, latestSnippet: said,
            waveform: YapWaveformBars(levels: [0.2, 0.8, 0.5])
        )
        for textSize in YapActivityTextSize.allCases {
            XCTAssertEqual(Banner.bodyLines(for: meeting, owner: .thisDevice, textSize: textSize), 1, "\(textSize)")
        }

        // A result: two lines each at the default size, and the small print gives way first.
        let pasted = result(
            YapDictationCompletion(
                outcome: .pasted(appName: "Visual Studio Code Insiders", macName: "Raj's MacBook Pro 16-inch"), text: said
            ).processed(by: "Raj's Mac Studio in the Office"),
            text: said
        )
        XCTAssertEqual(Banner.resultLines(for: pasted, textSize: .regular), YapDictationResultLines(title: 2, text: 2, detail: 2))
        XCTAssertEqual(Banner.resultLines(for: pasted, textSize: .xLarge), YapDictationResultLines(title: 2, text: 2, detail: 1))
        XCTAssertEqual(Banner.resultLines(for: pasted, textSize: .xxLarge), YapDictationResultLines(title: 2, text: 2, detail: 1))
    }

    func testAComputersNameIsWholeBeforeTheCatchUpLabelIs() {
        let catchUp = YapLiveActivityContent.remoteMac(
            status(bullets: longBullets), privacyLocked: false, showsCatchUp: true, iconSymbolName: "laptopcomputer"
        )!
        XCTAssertEqual(Banner.catchUpLabel(for: catchUp), "Catch-Up · 5m")
        XCTAssertEqual(Banner.shortCatchUpLabel(for: catchUp), "5m")
        func form(_ name: String, _ textSize: YapActivityTextSize) -> YapCatchUpLabelForm {
            Banner.catchUpLabelForm(for: catchUp, owner: .pairedComputer, computerName: name, textSize: textSize)
        }
        // Beside a short name it is written out; beside a longer one it is "5m"; and a
        // name that needs the row has the row.
        XCTAssertEqual(form("iMac", .regular), .writtenOut)
        XCTAssertEqual(form("MacBook Pro", .regular), .writtenOut)
        XCTAssertEqual(form("Raj's MacBook Pro", .regular), .short)
        XCTAssertEqual(form("Raj's MacBook Pro 16-inch", .regular), .hidden)
        XCTAssertEqual(form("Raj's Mac Studio in the Office", .regular), .hidden)
        XCTAssertEqual(form("iMac", .xxLarge), .writtenOut)
        XCTAssertEqual(form("MacBook Pro", .xLarge), .short)
        XCTAssertEqual(form("MacBook Pro", .xxLarge), .short)
        XCTAssertEqual(form("Raj's MacBook Pro", .xxLarge), .hidden)
        // Never more of the label for a longer name or larger text.
        let order: [YapCatchUpLabelForm] = [.writtenOut, .short, .hidden]
        for textSize in YapActivityTextSize.allCases {
            var last = 0
            for length in 1...40 {
                let rank = order.firstIndex(of: form(String(repeating: "a", count: length), textSize))!
                XCTAssertGreaterThanOrEqual(rank, last, "\(length) letters at \(textSize)")
                last = rank
            }
            XCTAssertEqual(last, 2, "forty letters leave the label no room")
        }
        // The badge is a size past the default at most, so a long name is whole beside
        // the clock at every text size: thirty letters of it are 198 points there, and
        // the row leaves a name 201 after the symbol, the padding and the clock.
        XCTAssertEqual(Banner.badgeTextSize(.regular), .regular)
        XCTAssertEqual(Banner.badgeTextSize(.xLarge), .xLarge)
        XCTAssertEqual(Banner.badgeTextSize(.xxLarge), .xLarge)
        let inner = Banner.bannerWidth - 2 * Banner.horizontalPadding
        XCTAssertGreaterThanOrEqual(inner - Banner.remoteTrailingWidth(.xxLarge) - 8 - 25 - 5 - 16, 175)

        // This iPhone's own header: its session's name is whole first, too.
        let start = Date(timeIntervalSince1970: 1_766_200_000)
        func own(_ mode: YapLiveSessionMode, paused: Bool, _ textSize: YapActivityTextSize) -> YapCatchUpLabelForm {
            let content = YapLiveActivityContent(
                mode: mode, startedAt: start, isPaused: paused, isListening: !paused, showingCatchUp: true,
                catchUpWindowMinutes: 15, catchUpBullets: longBullets, pausedByUser: paused
            )
            return Banner.catchUpLabelForm(for: content, owner: .thisDevice, textSize: textSize)
        }
        XCTAssertEqual(own(.ambient, paused: false, .regular), .writtenOut)
        XCTAssertEqual(own(.ambient, paused: false, .xLarge), .writtenOut)
        XCTAssertEqual(own(.ambient, paused: false, .xxLarge), .short)
        XCTAssertEqual(own(.meeting, paused: true, .regular), .short, "\"Meeting Paused\"")
        XCTAssertEqual(own(.meeting, paused: true, .xxLarge), .hidden)
    }

    func testTheWidgetDrawsTheLinesItWasHandedAndTheNameInFull() throws {
        let widget = try code("YapLiveActivity/YapLiveActivityWidget.swift")

        // A result's parts are drawn with the lines they were counted, in the island
        // and on the Lock Screen, and the island does not cut a taller one off.
        XCTAssertTrue(widget.contains("lines: YapExpandedIslandLayout.resultLines(for: state),"))
        XCTAssertTrue(widget.contains("lines: YapLockScreenLayout.resultLines(for: state, textSize: textSize),"))
        let start = try XCTUnwrap(widget.range(of: "private struct YapDictationResult: View {"))
        let end = try XCTUnwrap(widget.range(of: "private struct YapLiveTimer: View {"))
        let resultView = String(widget[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(resultView.contains(".lineLimit(lines.title)"))
        XCTAssertTrue(resultView.contains(".lineLimit(lines.text)"))
        XCTAssertTrue(resultView.contains(".lineLimit(lines.detail)"))
        XCTAssertFalse(resultView.contains(".lineLimit(2)"))
        XCTAssertFalse(resultView.contains("layoutPriority"), "nothing is handed out while it is drawn")
        let island = try XCTUnwrap(widget.range(of: "private struct YapIslandBottom: View {"))
        let islandEnd = try XCTUnwrap(widget.range(of: "private struct YapRemoteGlyph: View {"))
        let islandBottom = String(widget[island.lowerBound..<islandEnd.lowerBound])
        XCTAssertFalse(islandBottom.contains(".clipped()"))
        XCTAssertFalse(islandBottom.contains("resultHeight"))

        // The Lock Screen draws what was counted for its text size.
        XCTAssertTrue(widget.contains("shown: YapLockScreenLayout.catchUp(for: state, owner: .pairedComputer, textSize: textSize)"))
        XCTAssertTrue(widget.contains("shown: YapLockScreenLayout.catchUp(for: state, owner: .thisDevice, textSize: textSize)"))
        XCTAssertTrue(widget.contains("YapLockScreenLayout.bodyLines(for: state, owner: .pairedComputer, textSize: textSize)"))
        XCTAssertTrue(widget.contains("YapLockScreenLayout.bodyLines(for: state, owner: .thisDevice, textSize: textSize)"))
        XCTAssertTrue(widget.contains(".frame(height: CGFloat(YapLockScreenLayout.headerHeight(textSize)))"))
        XCTAssertTrue(widget.contains(".frame(height: CGFloat(YapLockScreenLayout.remoteHeaderHeight(textSize)))"))
        XCTAssertTrue(widget.contains("YapLockScreenLayout.remoteModeRowHeight(dynamicTypeSize.yapActivityTextSize)"))
        XCTAssertFalse(widget.contains("catchUpHeight"))

        // The computer's name on the Lock Screen: one line, smaller before it is cut
        // short, and first in line for the room.
        let badgeStart = try XCTUnwrap(widget.range(of: "private struct YapRemoteBadge: View {"))
        let badgeEnd = try XCTUnwrap(widget.range(of: "private struct YapRemoteTrailing: View {"))
        let badge = String(widget[badgeStart.lowerBound..<badgeEnd.lowerBound])
        XCTAssertTrue(badge.contains(
            ".lineLimit(1)\n                        .minimumScaleFactor(0.8)\n"
                + "                        .truncationMode(.tail)\n                        .layoutPriority(1)"
        ))
        XCTAssertTrue(badge.contains(".dynamicTypeSize(...YapIslandMetrics.largestControlTextSize)"))
        XCTAssertTrue(widget.contains("static let largestControlTextSize = DynamicTypeSize.xLarge"))
        // And "Catch-Up · 5m" beside it is whole or not there: counted, then drawn at its size.
        XCTAssertTrue(widget.contains("form: inIsland ? .writtenOut : YapLockScreenLayout.catchUpLabelForm("))
        XCTAssertTrue(widget.contains("YapRemoteCatchUpLabel(state: state, computerName: identity.remoteDisplayName)"))
        let labelStart = try XCTUnwrap(widget.range(of: "private struct YapCatchUpLabel: View {"))
        let label = String(widget[labelStart.lowerBound...].prefix(1_100))
        XCTAssertTrue(label.contains("if form != .hidden {"))
        XCTAssertTrue(label.contains(".fixedSize()"))
    }
}
