import XCTest
@testable import YapCore

/// Yap Keyboard's preferences in the shared store, and the settings added with them.
final class YapBuild8SettingsTests: XCTestCase {

    private func makeStore() -> (YapSharedStore, () -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("YapBuild8Settings-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suiteName = "com.yap.tests.build8-settings.\(UUID().uuidString)"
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

    private func json(_ text: String) -> Data {
        Data(text.utf8)
    }

    // MARK: - Keyboard Preferences: The Model

    func testKeyboardPreferencesDefaultToTheSystemKeyboardsBehavior() {
        let prefs = YapKeyboardPreferences.default
        XCTAssertEqual(prefs, YapKeyboardPreferences())
        for isOn in [
            prefs.autoCapitalization, prefs.autoCorrection, prefs.checkSpelling, prefs.predictiveTextBar,
            prefs.enableCapsLock, prefs.smartPunctuation, prefs.periodShortcut, prefs.adaptiveHitboxes,
            prefs.keyboardClicks, prefs.hapticFeedbackEnabled, prefs.hapticKeyPress, prefs.hapticModifiers,
            prefs.hapticTrackpad, prefs.keyPressCallouts, prefs.spacebarTrackpad, prefs.longPressAlternates,
            prefs.slideChords, prefs.showToolbarExtras, prefs.autoReturnToLetters
        ] {
            XCTAssertTrue(isOn)
        }
        XCTAssertEqual(prefs.defaultDeckMode, .voice)
        XCTAssertEqual(
            prefs.autoListenOnKeyboardOpen, YapSettings().autoListenOnKeyboardAppear,
            "the same default as the setting it took over from"
        )
        XCTAssertEqual(prefs.dictionaryResetGeneration, 0)
        XCTAssertNil(prefs.dictionaryResetAt)
        XCTAssertTrue(prefs.isAtDefaults)
    }

    /// Every setting is its own key on disk: a field that is added, renamed or dropped by
    /// mistake shows up here.
    func testKeyboardPreferencesEncodeEverySetting() throws {
        let data = try JSONEncoder().encode(YapKeyboardPreferences.default)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let settings: Set<String> = [
            "autoCapitalization", "autoCorrection", "checkSpelling", "predictiveTextBar", "enableCapsLock",
            "smartPunctuation", "periodShortcut", "adaptiveHitboxes",
            "keyboardClicks", "hapticFeedbackEnabled", "hapticKeyPress", "hapticModifiers", "hapticTrackpad",
            "keyPressCallouts", "spacebarTrackpad", "longPressAlternates", "slideChords",
            "defaultDeckMode", "autoListenOnKeyboardOpen", "showToolbarExtras", "autoReturnToLetters"
        ]
        XCTAssertEqual(settings.count, YapKeyboardPreferences.userConfigurableCount)
        XCTAssertEqual(Set(object.keys), settings.union(["dictionaryResetGeneration"]), "a nil date is left out")
        XCTAssertEqual(object["defaultDeckMode"] as? String, "voice")
    }

    func testKeyboardPreferencesRoundTripWithEverySettingChanged() throws {
        let changed = YapKeyboardPreferences(
            autoCapitalization: false, autoCorrection: false, checkSpelling: false, predictiveTextBar: false,
            enableCapsLock: false, smartPunctuation: false, periodShortcut: false, adaptiveHitboxes: false,
            keyboardClicks: false, hapticFeedbackEnabled: false, hapticKeyPress: false, hapticModifiers: false,
            hapticTrackpad: false, keyPressCallouts: false, spacebarTrackpad: false, longPressAlternates: false,
            slideChords: false, defaultDeckMode: .abc, autoListenOnKeyboardOpen: false, showToolbarExtras: false,
            autoReturnToLetters: false, dictionaryResetGeneration: 4, dictionaryResetAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        XCTAssertFalse(changed.isAtDefaults)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(YapKeyboardPreferences.self, from: encoder.encode(changed)), changed)
    }

    func testKeyboardPreferencesDecodeTolerantly() throws {
        let decoder = JSONDecoder()
        // Nothing saved in it: every default.
        XCTAssertEqual(try decoder.decode(YapKeyboardPreferences.self, from: json("{}")), .default)
        // Saved by a build that knew fewer settings: what is there is kept, the rest default.
        let older = try decoder.decode(
            YapKeyboardPreferences.self,
            from: json(#"{"autoCorrection":false,"defaultDeckMode":"abc","keyboardClicks":false}"#)
        )
        var expected = YapKeyboardPreferences.default
        expected.autoCorrection = false
        expected.defaultDeckMode = .abc
        expected.keyboardClicks = false
        XCTAssertEqual(older, expected)
        // Saved by a later build: keys this one does not know are ignored, and a deck it
        // does not know reads as the default one.
        let newer = try decoder.decode(
            YapKeyboardPreferences.self,
            from: json(#"{"swipeTyping":true,"defaultDeckMode":"emoji","slideChords":false}"#)
        )
        XCTAssertEqual(newer.defaultDeckMode, .voice)
        XCTAssertFalse(newer.slideChords)
        XCTAssertTrue(newer.autoCorrection)
        // A value of the wrong kind costs that one setting, not the others.
        let odd = try decoder.decode(
            YapKeyboardPreferences.self,
            from: json(#"{"autoCapitalization":"no","periodShortcut":false,"dictionaryResetGeneration":"3","dictionaryResetAt":"soon"}"#)
        )
        XCTAssertTrue(odd.autoCapitalization)
        XCTAssertFalse(odd.periodShortcut)
        XCTAssertEqual(odd.dictionaryResetGeneration, 0)
        XCTAssertNil(odd.dictionaryResetAt)
        // A generation that went negative somehow is not taken as it is.
        XCTAssertEqual(
            try decoder.decode(YapKeyboardPreferences.self, from: json(#"{"dictionaryResetGeneration":-2}"#)).dictionaryResetGeneration,
            0
        )
        // Not an object at all.
        XCTAssertEqual(try decoder.decode(YapKeyboardPreferences.self, from: json("[1,2]")), .default)
    }

    func testTheHapticMasterSwitchGatesEachHaptic() {
        var prefs = YapKeyboardPreferences.default
        XCTAssertTrue(prefs.effectiveKeyPressHaptics)
        XCTAssertTrue(prefs.effectiveModifierHaptics)
        XCTAssertTrue(prefs.effectiveTrackpadHaptics)
        XCTAssertTrue(prefs.hasAnyHaptics)

        prefs.hapticModifiers = false
        XCTAssertTrue(prefs.effectiveKeyPressHaptics)
        XCTAssertFalse(prefs.effectiveModifierHaptics)
        XCTAssertTrue(prefs.hasAnyHaptics)

        prefs.hapticFeedbackEnabled = false
        XCTAssertFalse(prefs.effectiveKeyPressHaptics)
        XCTAssertFalse(prefs.effectiveModifierHaptics)
        XCTAssertFalse(prefs.effectiveTrackpadHaptics)
        XCTAssertFalse(prefs.hasAnyHaptics)
        XCTAssertTrue(prefs.hapticKeyPress, "the choices under the master switch are kept for when it comes back on")

        prefs.hapticFeedbackEnabled = true
        prefs.hapticKeyPress = false
        prefs.hapticTrackpad = false
        XCTAssertFalse(prefs.hasAnyHaptics)
    }

    func testDeckModesAreNamedForThePicker() {
        XCTAssertEqual(YapKeyboardDeckMode.allCases, [.voice, .abc])
        XCTAssertEqual(YapKeyboardDeckMode.voice.displayTitle, "Voice Deck")
        XCTAssertEqual(YapKeyboardDeckMode.abc.displayTitle, "ABC Keyboard")
        XCTAssertEqual(YapKeyboardDeckMode.abc.id, "abc")
    }

    // MARK: - Keyboard Preferences: The Shared Store

    func testKeyboardPreferencesAreSavedInTheSharedContainerAndReadByAnotherProcess() throws {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        XCTAssertEqual(store.loadKeyboardPreferences(), .default)

        var prefs = YapKeyboardPreferences.default
        prefs.adaptiveHitboxes = false
        prefs.defaultDeckMode = .abc
        prefs.hapticTrackpad = false
        XCTAssertTrue(store.saveKeyboardPreferences(prefs))
        XCTAssertEqual(store.loadKeyboardPreferences(), prefs)

        // Its own file, beside the others.
        let file = store.containerURL.appendingPathComponent("yap.shared.keyboardPreferences.v1.json")
        XCTAssertEqual(YapSharedStore.keyboardPreferencesKey, "yap.shared.keyboardPreferences.v1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        // The keyboard extension is another store on the same container.
        let keyboard = YapSharedStore(
            customContainerURL: store.containerURL,
            customDefaults: UserDefaults(suiteName: "com.yap.tests.build8-other.\(UUID().uuidString)"),
            enableDarwinNotifications: false
        )
        XCTAssertEqual(keyboard.loadKeyboardPreferences(), prefs)

        // A file that cannot be read is the defaults, not a crash.
        try Data("not json".utf8).write(to: file)
        XCTAssertEqual(store.loadKeyboardPreferences(), .default)
    }

    func testTheDarwinNotificationForKeyboardPreferencesHasItsOwnName() {
        XCTAssertEqual(
            YapDarwinNotification.keyboardPreferencesChanged.rawValue,
            "com.yap-dictate.ios.darwin.keyboardPreferencesChanged"
        )
        XCTAssertTrue(YapDarwinNotification.allCases.contains(.keyboardPreferencesChanged))
        XCTAssertEqual(
            Set(YapDarwinNotification.allCases.map(\.rawValue)).count, YapDarwinNotification.allCases.count,
            "no two notifications share a name"
        )
    }

    /// Before the preferences existed the keyboard read "Listen When Keyboard Appears" from
    /// `YapSettings`, and the keyboard extension still does. The two must never disagree.
    func testAutoListenStaysInStepWithTheSettingTheKeyboardReads() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }

        // Someone who had turned it off updates: with nothing saved yet, it is still off.
        var settings = store.loadSettings()
        XCTAssertTrue(settings.autoListenOnKeyboardAppear)
        settings.autoListenOnKeyboardAppear = false
        store.saveSettings(settings)
        XCTAssertFalse(store.loadKeyboardPreferences().autoListenOnKeyboardOpen)

        // Changing something else keeps it off, in both places.
        store.updateKeyboardPreferences { $0.keyboardClicks = false }
        XCTAssertFalse(store.loadKeyboardPreferences().autoListenOnKeyboardOpen)
        XCTAssertFalse(store.loadSettings().autoListenOnKeyboardAppear)

        // Turning it on in the preferences turns it on for the keyboard.
        store.updateKeyboardPreferences { $0.autoListenOnKeyboardOpen = true }
        XCTAssertTrue(store.loadSettings().autoListenOnKeyboardAppear)
        XCTAssertFalse(store.loadKeyboardPreferences().keyboardClicks)

        // And off again. The rest of the settings are not disturbed by the write-through.
        var withWords = store.loadSettings()
        withWords.autoCopyDictations = true
        store.saveSettings(withWords)
        store.updateKeyboardPreferences { $0.autoListenOnKeyboardOpen = false }
        XCTAssertFalse(store.loadSettings().autoListenOnKeyboardAppear)
        XCTAssertTrue(store.loadSettings().autoCopyDictations)
    }

    func testUpdatingWithNoChangeWritesNothing() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        let file = store.containerURL.appendingPathComponent("\(YapSharedStore.keyboardPreferencesKey).json")

        XCTAssertEqual(store.updateKeyboardPreferences { _ in }, .default)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))

        let saved = store.updateKeyboardPreferences { $0.slideChords = false }
        XCTAssertFalse(saved.slideChords)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(store.loadKeyboardPreferences(), saved)
    }

    func testResettingTheKeyboardDictionaryMovesTheGenerationOnAndKeepsEverySetting() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        store.updateKeyboardPreferences {
            $0.autoCorrection = false
            $0.defaultDeckMode = .abc
        }

        let first = store.resetKeyboardLearning(now: Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(first.dictionaryResetGeneration, 1)
        XCTAssertEqual(first.dictionaryResetAt, Date(timeIntervalSince1970: 1_000))
        XCTAssertFalse(first.autoCorrection, "the settings are not what was reset")
        XCTAssertEqual(first.defaultDeckMode, .abc)
        XCTAssertEqual(store.loadKeyboardPreferences(), first)

        // Each one is a new generation, so a keyboard that missed one still sees it is behind.
        let second = store.resetKeyboardLearning(now: Date(timeIntervalSince1970: 2_000))
        XCTAssertEqual(second.dictionaryResetGeneration, 2)
        XCTAssertEqual(second.dictionaryResetAt, Date(timeIntervalSince1970: 2_000))
        XCTAssertEqual(store.loadKeyboardPreferences().dictionaryResetGeneration, 2)

        // The date survives the trip through the store's file.
        XCTAssertEqual(store.loadKeyboardPreferences().dictionaryResetAt, Date(timeIntervalSince1970: 2_000))
    }

    func testResettingKeyboardSettingsLeavesWhatTheKeyboardHasLearned() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        store.updateKeyboardPreferences {
            $0.periodShortcut = false
            $0.hapticFeedbackEnabled = false
            $0.autoListenOnKeyboardOpen = false
        }
        store.resetKeyboardLearning(now: Date(timeIntervalSince1970: 3_000))
        XCTAssertFalse(store.loadKeyboardPreferences().isAtDefaults)

        let reset = store.resetKeyboardPreferences()
        XCTAssertTrue(reset.isAtDefaults)
        XCTAssertTrue(reset.periodShortcut)
        XCTAssertTrue(reset.hapticFeedbackEnabled)
        XCTAssertEqual(reset.dictionaryResetGeneration, 1, "a reset of the settings does not ask the keyboard to forget again, or to un-forget")
        XCTAssertEqual(reset.dictionaryResetAt, Date(timeIntervalSince1970: 3_000))
        XCTAssertEqual(store.loadKeyboardPreferences(), reset)
        XCTAssertEqual(
            store.loadSettings().autoListenOnKeyboardAppear, YapKeyboardPreferences.default.autoListenOnKeyboardOpen,
            "the keyboard's own copy goes back to the default with it"
        )
    }

    // MARK: - Settings Added in 0.1.87

    func testNewSettingsHaveTheirDefaults() {
        let settings = YapSettings()
        XCTAssertFalse(settings.autoStartAmbientOnLaunch)
        XCTAssertTrue(settings.autoResumeAmbientAfterInterruption)
        XCTAssertTrue(settings.mirrorMacLiveActivity)
        XCTAssertTrue(settings.useRealPhotoDayCovers)
        XCTAssertTrue(settings.visualCaptureAutoOCR)
        XCTAssertTrue(settings.syncVisualMediaToMac)
        XCTAssertFalse(settings.saveSnapsToPhotos)
        XCTAssertTrue(settings.soundTaggingEnabled)
        XCTAssertTrue(settings.moodAnalysisEnabled)
    }

    /// Settings saved by 0.1.84 have none of the new keys. Everything the user had set
    /// is kept, and the new settings read as their defaults.
    func testSettingsSavedByAnEarlierBuildKeepWhatWasSetAndGainTheNewDefaults() throws {
        let saved = json(#"""
        {
          "privacyLockEnabled": true,
          "autoCopyDictations": true,
          "bridgeKeepWarmMinutes": 15,
          "defaultCatchUpWindow": 5,
          "autoListenOnKeyboardAppear": false,
          "vocabulary": [],
          "snippets": []
        }
        """#)
        let settings = try JSONDecoder().decode(YapSettings.self, from: saved)
        XCTAssertTrue(settings.privacyLockEnabled)
        XCTAssertTrue(settings.autoCopyDictations)
        XCTAssertEqual(settings.bridgeKeepWarmMinutes, 15)
        XCTAssertEqual(settings.defaultCatchUpWindow, .fiveMinutes)
        XCTAssertFalse(settings.autoListenOnKeyboardAppear)
        XCTAssertTrue(settings.vocabulary.isEmpty, "an emptied vocabulary is not refilled with the seeds")

        let fresh = YapSettings()
        XCTAssertEqual(settings.autoStartAmbientOnLaunch, fresh.autoStartAmbientOnLaunch)
        XCTAssertEqual(settings.autoResumeAmbientAfterInterruption, fresh.autoResumeAmbientAfterInterruption)
        XCTAssertEqual(settings.mirrorMacLiveActivity, fresh.mirrorMacLiveActivity)
        XCTAssertEqual(settings.useRealPhotoDayCovers, fresh.useRealPhotoDayCovers)
        XCTAssertEqual(settings.visualCaptureAutoOCR, fresh.visualCaptureAutoOCR)
        XCTAssertEqual(settings.syncVisualMediaToMac, fresh.syncVisualMediaToMac)
        XCTAssertEqual(settings.saveSnapsToPhotos, fresh.saveSnapsToPhotos)
        XCTAssertEqual(settings.soundTaggingEnabled, fresh.soundTaggingEnabled)
        XCTAssertEqual(settings.moodAnalysisEnabled, fresh.moodAnalysisEnabled)
    }

    func testNewSettingsRoundTripAndTolerateValuesOfTheWrongKind() throws {
        var settings = YapSettings()
        settings.autoStartAmbientOnLaunch = true
        settings.autoResumeAmbientAfterInterruption = false
        settings.mirrorMacLiveActivity = false
        settings.useRealPhotoDayCovers = false
        settings.visualCaptureAutoOCR = false
        settings.syncVisualMediaToMac = false
        settings.saveSnapsToPhotos = true
        settings.soundTaggingEnabled = false
        settings.moodAnalysisEnabled = false
        XCTAssertEqual(try JSONDecoder().decode(YapSettings.self, from: JSONEncoder().encode(settings)), settings)

        // One new key of the wrong kind falls back by itself; the rest of the settings,
        // old and new, are read as saved.
        let odd = try JSONDecoder().decode(YapSettings.self, from: json(#"""
        {"autoCopyDictations": true, "saveSnapsToPhotos": "yes", "moodAnalysisEnabled": false, "mirrorMacLiveActivity": 0}
        """#))
        XCTAssertTrue(odd.autoCopyDictations)
        XCTAssertFalse(odd.saveSnapsToPhotos)
        XCTAssertFalse(odd.moodAnalysisEnabled)
        XCTAssertTrue(odd.mirrorMacLiveActivity)
    }

    func testNewSettingsSurviveTheSharedStore() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        var settings = store.loadSettings()
        settings.autoStartAmbientOnLaunch = true
        settings.saveSnapsToPhotos = true
        settings.soundTaggingEnabled = false
        store.saveSettings(settings)
        XCTAssertEqual(store.loadSettings(), settings)
    }

    // MARK: - Compute Preference Added in 0.1.87

    func testComputePreferenceStreamingDefaultsAndTolerantDecoding() throws {
        let fresh = YapComputePreference()
        XCTAssertTrue(fresh.thinClientStreamingEnabled)
        XCTAssertTrue(fresh.skipEagerLocalModelLoad)

        // Saved by 0.1.84: the mode, order and offer are kept; the new two default.
        let id = UUID()
        let saved = json(#"""
        {"mode":{"kind":"thisDeviceOnly"},"fallbackToDeviceIfUnavailable":false,"macPriorityOrder":["\#(id.uuidString)"],"macComputeOfferPending":true}
        """#)
        let older = try JSONDecoder().decode(YapComputePreference.self, from: saved)
        var expected = YapComputePreference(
            mode: older.mode, fallbackToDeviceIfUnavailable: false, macPriorityOrder: [id], macComputeOfferPending: true
        )
        XCTAssertEqual(older, expected)
        XCTAssertTrue(older.thinClientStreamingEnabled)
        XCTAssertTrue(older.skipEagerLocalModelLoad)

        // Round trip with both off.
        expected.thinClientStreamingEnabled = false
        expected.skipEagerLocalModelLoad = false
        XCTAssertEqual(try JSONDecoder().decode(YapComputePreference.self, from: JSONEncoder().encode(expected)), expected)

        // Of the wrong kind: the defaults, and nothing else is lost.
        let odd = try JSONDecoder().decode(
            YapComputePreference.self,
            from: json(#"{"fallbackToDeviceIfUnavailable":false,"thinClientStreamingEnabled":"on","skipEagerLocalModelLoad":3}"#)
        )
        XCTAssertFalse(odd.fallbackToDeviceIfUnavailable)
        XCTAssertTrue(odd.thinClientStreamingEnabled)
        XCTAssertTrue(odd.skipEagerLocalModelLoad)
    }

    /// The streaming switch never overrides the mode: on This iPhone Only no audio may go
    /// to a Mac, whatever the switch says.
    func testStreamingIsOnlyEverAllowedWhereTheModeAllowsAMac() {
        var preference = YapComputePreference(mode: .automatic)
        XCTAssertTrue(preference.allowsThinClientStreaming)
        XCTAssertTrue(preference.skipsEagerLocalModelLoad)

        preference.mode = .specificMac(UUID())
        XCTAssertTrue(preference.allowsThinClientStreaming)

        preference.mode = .thisDeviceOnly
        XCTAssertTrue(preference.thinClientStreamingEnabled, "the switch itself is left as it was")
        XCTAssertFalse(preference.allowsThinClientStreaming)
        XCTAssertFalse(preference.skipsEagerLocalModelLoad, "this iPhone is doing the work, so its models are loaded")

        preference.mode = .automatic
        preference.thinClientStreamingEnabled = false
        XCTAssertFalse(preference.allowsThinClientStreaming)
        XCTAssertFalse(preference.skipsEagerLocalModelLoad)

        preference.thinClientStreamingEnabled = true
        preference.skipEagerLocalModelLoad = false
        XCTAssertTrue(preference.allowsThinClientStreaming)
        XCTAssertFalse(preference.skipsEagerLocalModelLoad)
    }

    func testComputePreferenceStreamingSurvivesTheSharedStoreAndPruning() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        var preference = store.loadComputePreference()
        preference.thinClientStreamingEnabled = false
        preference.skipEagerLocalModelLoad = false
        store.saveComputePreference(preference)
        XCTAssertEqual(store.loadComputePreference(), preference)

        var pruned = store.loadComputePreference()
        pruned.prune(to: [])
        pruned.choose(.thisDeviceOnly)
        XCTAssertFalse(pruned.thinClientStreamingEnabled, "choosing a mode does not turn streaming back on")
        XCTAssertFalse(pruned.skipEagerLocalModelLoad)
    }
}
