import XCTest
@testable import YapCore

/// The keyboard profile that Shortcuts and Focus filters put over the user's settings.
final class YapKeyboardProfileOverrideStoreTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000.25)
    private var root: URL!
    private var folder: URL { root.appendingPathComponent("YapShared", isDirectory: true) }
    private var file: URL { folder.appendingPathComponent(YapKeyboardProfileOverrideStore.fileName) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("YapKeyboardProfileOverrideStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    /// A new one each time, as the app and the keyboard each have their own.
    private func makeStore() -> YapKeyboardProfileOverrideStore {
        YapKeyboardProfileOverrideStore(store: YapSharedStore(
            customContainerURL: folder,
            customDefaults: UserDefaults(suiteName: "com.yap.tests.profile-override.\(UUID().uuidString)")!,
            enableDarwinNotifications: false
        ))
    }

    // MARK: - Round Trip

    func testNothingIsSetAtFirst() {
        XCTAssertNil(makeStore().activeOverride(now: now))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testEveryFieldComesBackInAnotherStore() throws {
        for preset in YapKeyboardProfilePresetID.allCases {
            let override = YapKeyboardProfileOverride(
                presetID: preset, sourceLabel: "Slack Automation", expiresAt: now.addingTimeInterval(90.5),
                hushKeySounds: true, darkroomEnabled: false, preferReed: true
            )
            try makeStore().set(override, from: .shortcuts, now: now)
            XCTAssertEqual(makeStore().activeOverride(now: now), override)
        }
        // Replaced in one step, with nothing unfinished left beside it.
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: folder.path), [YapKeyboardProfileOverrideStore.fileName]
        )
    }

    func testAReaderNeverFindsHalfAFile() throws {
        try makeStore().set(YapKeyboardProfileOverride(presetID: .programmer), from: .shortcuts, now: now)
        let stores = (0..<8).map { _ in makeStore() }
        DispatchQueue.concurrentPerform(iterations: 200) { index in
            let store = stores[index % stores.count]
            if index.isMultiple(of: 4) {
                let preset: YapKeyboardProfilePresetID = index.isMultiple(of: 8) ? .reedCompact : .programmer
                do {
                    try store.set(YapKeyboardProfileOverride(presetID: preset), from: .shortcuts, now: now)
                } catch {
                    XCTFail("\(error)")
                }
            } else {
                XCTAssertNotNil(store.activeOverride(now: now))
            }
        }
    }

    func testTheSourceIsNamedWhenNobodyNamedIt() throws {
        try makeStore().set(YapKeyboardProfileOverride(presetID: .voiceFirst), from: .shortcuts, now: now)
        XCTAssertEqual(makeStore().activeOverride(now: now)?.sourceLabel, "Shortcuts")
        try makeStore().set(YapKeyboardProfileOverride(presetID: .voiceFirst), from: .focusFilter, now: now)
        XCTAssertEqual(makeStore().activeOverride(now: now)?.sourceLabel, "Focus Filter")
    }

    func testAFileThatMakesNoSenseIsNoOverrideAndCanBeReplaced() throws {
        let store = makeStore()
        try Data("{ not json".utf8).write(to: file)
        XCTAssertNil(store.activeOverride(now: now))
        try store.set(YapKeyboardProfileOverride(presetID: .meetingNotes), from: .shortcuts, now: now)
        XCTAssertEqual(store.activeOverride(now: now)?.presetID, .meetingNotes)
    }

    // MARK: - Links

    func testALinkInPlaceOfTheFileIsNotReadAndNotWrittenThrough() throws {
        let store = makeStore()
        try store.set(YapKeyboardProfileOverride(presetID: .programmer), from: .shortcuts, now: now)
        // A file that would be believed, if the link to it were followed.
        let elsewhere = root.appendingPathComponent("elsewhere.json")
        try FileManager.default.moveItem(at: file, to: elsewhere)
        let before = try Data(contentsOf: elsewhere)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: elsewhere)

        XCTAssertNil(store.activeOverride(now: now))

        // The link is replaced, as everywhere in the shared store, and what it led to is not.
        try store.set(YapKeyboardProfileOverride(presetID: .reedCompact), from: .shortcuts, now: now)
        XCTAssertEqual(store.activeOverride(now: now)?.presetID, .reedCompact)
        XCTAssertEqual(try Data(contentsOf: elsewhere), before)
        let kind = try FileManager.default.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType
        XCTAssertEqual(kind, .typeRegular)
    }

    func testALinkInPlaceOfTheFolderIsRefused() throws {
        let store = makeStore()
        try store.set(YapKeyboardProfileOverride(presetID: .programmer), from: .shortcuts, now: now)
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: elsewhere)
        let there = elsewhere.appendingPathComponent(YapKeyboardProfileOverrideStore.fileName)
        let before = try Data(contentsOf: there)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: elsewhere)

        XCTAssertNil(store.activeOverride(now: now))
        XCTAssertThrowsError(
            try store.set(YapKeyboardProfileOverride(presetID: .reedCompact), from: .shortcuts, now: now)
        ) { XCTAssertEqual($0 as? YapDrawerStorageError, .unreadable) }
        XCTAssertEqual(try Data(contentsOf: there), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path).count, 1)
    }

    // MARK: - Running Out

    func testMinutesBecomeAnExpirationAndNoneIsUntilChanged() {
        XCTAssertEqual(YapKeyboardProfileOverride.expiration(afterMinutes: 25, from: now), now.addingTimeInterval(1_500))
        XCTAssertNil(YapKeyboardProfileOverride.expiration(afterMinutes: 0, from: now))
        XCTAssertNil(YapKeyboardProfileOverride.expiration(afterMinutes: -5, from: now))
        XCTAssertFalse(YapKeyboardProfileOverride(presetID: .programmer).isExpired(now: .distantFuture))
    }

    func testAnOverrideCountsUntilTheMomentItRunsOut() throws {
        let store = makeStore()
        let end = now.addingTimeInterval(60)
        try store.set(YapKeyboardProfileOverride(presetID: .programmer, expiresAt: end), from: .shortcuts, now: now)
        XCTAssertNotNil(store.activeOverride(now: end.addingTimeInterval(-0.5)))
        XCTAssertNil(store.activeOverride(now: end))
        XCTAssertNil(store.activeOverride(now: end.addingTimeInterval(1)))
    }

    // MARK: - Shortcuts And Focus

    func testTheOneSetLastCounts() throws {
        let store = makeStore()
        try store.set(YapKeyboardProfileOverride(presetID: .programmer), from: .shortcuts, now: now)
        try store.set(YapKeyboardProfileOverride(presetID: .darkroomNight), from: .focusFilter, now: now)
        XCTAssertEqual(store.activeOverride(now: now)?.presetID, .darkroomNight)
        try store.set(YapKeyboardProfileOverride(presetID: .reedCompact), from: .shortcuts, now: now)
        XCTAssertEqual(store.activeOverride(now: now)?.presetID, .reedCompact)
    }

    func testAFocusThatEndsLeavesTheShortcutsProfile() throws {
        let store = makeStore()
        try store.set(YapKeyboardProfileOverride(presetID: .programmer), from: .shortcuts, now: now)
        try store.set(YapKeyboardProfileOverride(presetID: .focusSilent), from: .focusFilter, now: now)
        try store.clear(.focusFilter, now: now)
        XCTAssertEqual(store.activeOverride(now: now)?.presetID, .programmer)
        // Ended again, or ended without having been on: still nothing of the shortcut's.
        try store.clear(.focusFilter, now: now)
        XCTAssertEqual(store.activeOverride(now: now)?.presetID, .programmer)
    }

    func testAShortcutThatRunsOutGivesWayToTheFocusThatIsOn() throws {
        let store = makeStore()
        let end = now.addingTimeInterval(600)
        try store.set(YapKeyboardProfileOverride(presetID: .focusSilent), from: .focusFilter, now: now)
        try store.set(YapKeyboardProfileOverride(presetID: .reedCompact, expiresAt: end), from: .shortcuts, now: now)
        XCTAssertEqual(store.activeOverride(now: now)?.presetID, .reedCompact)
        XCTAssertEqual(store.activeOverride(now: end)?.presetID, .focusSilent)
    }

    func testTheSameFocusHandedOverAgainDoesNotGoBeforeALaterShortcut() throws {
        let store = makeStore()
        let work = YapKeyboardProfileOverride(presetID: .meetingNotes)
        try store.set(work, from: .focusFilter, now: now)
        try store.set(YapKeyboardProfileOverride(presetID: .programmer), from: .shortcuts, now: now)
        try store.set(work, from: .focusFilter, now: now)
        XCTAssertEqual(store.activeOverride(now: now)?.presetID, .programmer)
        // Another Focus, or this one set up differently, does.
        try store.set(YapKeyboardProfileOverride(presetID: .meetingNotes, darkroomEnabled: true), from: .focusFilter, now: now)
        XCTAssertEqual(store.activeOverride(now: now)?.darkroomEnabled, true)
        // And a shortcut that is run again always does.
        try store.set(YapKeyboardProfileOverride(presetID: .programmer), from: .shortcuts, now: now)
        XCTAssertEqual(store.activeOverride(now: now)?.presetID, .programmer)
    }

    func testResetTakesBackBoth() throws {
        let store = makeStore()
        try store.set(YapKeyboardProfileOverride(presetID: .programmer), from: .shortcuts, now: now)
        try store.set(YapKeyboardProfileOverride(presetID: .focusSilent), from: .focusFilter, now: now)
        try store.clear(now: now)
        XCTAssertNil(makeStore().activeOverride(now: now))
    }

    // MARK: - What A Profile Means

    func testASwitchGoesBeforeWhatTheProfileSays() {
        let silent = YapKeyboardProfileOverride(presetID: .focusSilent)
        XCTAssertTrue(silent.effectiveHushKeySounds)
        XCTAssertFalse(silent.effectiveDarkroomEnabled)
        XCTAssertFalse(YapKeyboardProfileOverride(presetID: .focusSilent, hushKeySounds: false).effectiveHushKeySounds)
        XCTAssertTrue(YapKeyboardProfileOverride(presetID: .meetingNotes).effectiveHushKeySounds)
        XCTAssertTrue(YapKeyboardProfileOverride(presetID: .darkroomNight).effectiveDarkroomEnabled)
        XCTAssertTrue(YapKeyboardProfileOverride(presetID: .reedCompact).effectivePreferReed)

        let own = YapKeyboardProfileOverride(presetID: .default, darkroomEnabled: true)
        XCTAssertTrue(own.effectiveDarkroomEnabled)
        XCTAssertFalse(own.effectiveHushKeySounds)
        XCTAssertFalse(own.effectivePreferReed)
    }

    /// The app has its own copy of the names, for the system's pickers. No test target reaches
    /// it, so it is read from the source.
    func testTheAppOffersEveryProfileUnderItsName() throws {
        let ios = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(
            contentsOf: ios.appendingPathComponent("Yap/Intents/SetYapKeyboardProfileIntent.swift"), encoding: .utf8
        )
        for preset in YapKeyboardProfilePresetID.allCases {
            XCTAssertTrue(source.contains(".\(preset.rawValue): \"\(preset.displayName)\""), preset.rawValue)
        }
    }
}
