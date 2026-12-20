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

    // MARK: - Auto-Start on App Open

    /// The switch is asked at launch, or once the setup guide is off the screen. Whichever
    /// comes first is the one look there is.
    func testAmbientAutoStartsOncePerLaunch() {
        var autoStart = YapAmbientAutoStart()
        XCTAssertFalse(autoStart.wasConsidered)
        XCTAssertTrue(autoStart.consider(
            isEnabled: true, isAmbientListening: false, isMeetingActive: false, isMicrophoneOrScreenTaken: false
        ))
        XCTAssertTrue(autoStart.wasConsidered)
        // Asked again, after the guide is dismissed or by a second scene: nothing more.
        XCTAssertFalse(autoStart.consider(
            isEnabled: true, isAmbientListening: false, isMeetingActive: false, isMicrophoneOrScreenTaken: false
        ))
    }

    func testAmbientAutoStartNeverStartsWhatIsAlreadyOn() {
        var listening = YapAmbientAutoStart()
        XCTAssertFalse(listening.consider(
            isEnabled: true, isAmbientListening: true, isMeetingActive: false, isMicrophoneOrScreenTaken: false
        ))
        var meeting = YapAmbientAutoStart()
        XCTAssertFalse(meeting.consider(
            isEnabled: true, isAmbientListening: false, isMeetingActive: true, isMicrophoneOrScreenTaken: false
        ))
        var dictating = YapAmbientAutoStart()
        XCTAssertFalse(dictating.consider(
            isEnabled: true, isAmbientListening: false, isMeetingActive: false, isMicrophoneOrScreenTaken: true
        ))
        // The look was used up each time: Ambient does not come on a while into using Yap.
        for var used in [listening, meeting, dictating] {
            XCTAssertTrue(used.wasConsidered)
            XCTAssertFalse(used.consider(
                isEnabled: true, isAmbientListening: false, isMeetingActive: false, isMicrophoneOrScreenTaken: false
            ))
        }
    }

    /// With the switch off nothing is used up, so turning it on during the setup guide
    /// still counts when the guide is dismissed.
    func testAmbientAutoStartWaitsForTheSwitch() {
        var autoStart = YapAmbientAutoStart()
        XCTAssertFalse(autoStart.consider(
            isEnabled: false, isAmbientListening: false, isMeetingActive: false, isMicrophoneOrScreenTaken: false
        ))
        XCTAssertFalse(autoStart.wasConsidered)
        XCTAssertTrue(autoStart.consider(
            isEnabled: true, isAmbientListening: false, isMeetingActive: false, isMicrophoneOrScreenTaken: false
        ))
    }

    // MARK: - Resume After Calls & Dictation

    private func afterInterruption(
        autoResume: Bool,
        ambient: Bool = true,
        meeting: Bool = false,
        bridge: Bool = false,
        systemAllowsResume: Bool = true
    ) -> YapAmbientResumePolicy.Decision {
        YapAmbientResumePolicy.afterInterruption(
            autoResume: autoResume,
            isAmbientListening: ambient,
            isMeetingActive: meeting,
            keepsBridgeWarm: bridge,
            systemAllowsResume: systemAllowsResume
        )
    }

    func testAmbientIsPickedUpAgainAfterACallWhenTheSwitchIsOn() {
        XCTAssertEqual(
            afterInterruption(autoResume: true),
            .init(endsAmbientListening: false, revivesEngine: true)
        )
        // The default.
        XCTAssertEqual(
            afterInterruption(autoResume: YapSettings().autoResumeAmbientAfterInterruption),
            .init(endsAmbientListening: false, revivesEngine: true)
        )
    }

    func testAmbientEndsAfterACallWhenTheSwitchIsOff() {
        // Not left paused, and the microphone is not brought back for it.
        XCTAssertEqual(
            afterInterruption(autoResume: false),
            .init(endsAmbientListening: true, revivesEngine: false)
        )
    }

    /// iOS does not always allow the audio to resume. Nothing is started then, and with
    /// the switch off Ambient Listening still ends: coming back to Yap must not start it.
    func testWhenIOSDoesNotAllowResumingNothingIsStarted() {
        XCTAssertEqual(
            afterInterruption(autoResume: true, systemAllowsResume: false),
            .init(endsAmbientListening: false, revivesEngine: false)
        )
        XCTAssertEqual(
            afterInterruption(autoResume: false, systemAllowsResume: false),
            .init(endsAmbientListening: true, revivesEngine: false)
        )
    }

    /// The switch is about Ambient Listening. A meeting being recorded carries on after
    /// the call, and so does the keyboard's voice bridge.
    func testAMeetingAndTheVoiceBridgeCarryOnWithTheSwitchOff() {
        XCTAssertEqual(
            afterInterruption(autoResume: false, ambient: true, meeting: true),
            .init(endsAmbientListening: true, revivesEngine: true),
            "Ambient underneath the meeting ends; the meeting gets its microphone back"
        )
        XCTAssertEqual(
            afterInterruption(autoResume: false, ambient: false, meeting: true),
            .init(endsAmbientListening: false, revivesEngine: true)
        )
        XCTAssertEqual(
            afterInterruption(autoResume: false, ambient: true, bridge: true),
            .init(endsAmbientListening: true, revivesEngine: true)
        )
        XCTAssertEqual(
            afterInterruption(autoResume: false, ambient: false, bridge: true),
            .init(endsAmbientListening: false, revivesEngine: true)
        )
    }

    func testNothingIsEndedOrStartedWhenNothingWasRunning() {
        for autoResume in [true, false] {
            XCTAssertEqual(
                afterInterruption(autoResume: autoResume, ambient: false),
                .init(endsAmbientListening: false, revivesEngine: false)
            )
        }
    }

    /// While an interruption is unanswered the capture takes nothing in, whatever brings
    /// the microphone back; answered, it does again.
    func testAnInterruptedCaptureTakesNothingInUntilItIsAnswered() {
        var gate = YapCaptureGate()
        gate.begin()
        XCTAssertTrue(gate.admitsAudio)
        XCTAssertTrue(gate.setPaused(true, reason: .interruption))
        XCTAssertFalse(gate.admitsAudio)
        // A dictation during the call comes and goes; the capture is still held.
        gate.setPaused(true, reason: .dictation)
        gate.setPaused(false, reason: .dictation)
        XCTAssertFalse(gate.admitsAudio)
        XCTAssertTrue(gate.setPaused(false, reason: .interruption))
        XCTAssertTrue(gate.admitsAudio)
        // Ended instead: there is nothing left to lift.
        gate.setPaused(true, reason: .interruption)
        gate.end()
        XCTAssertFalse(gate.setPaused(false, reason: .interruption))
        XCTAssertFalse(gate.admitsAudio)
    }

    // MARK: - Real-Photo Day Covers

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private let coverNow = Date(timeIntervalSince1970: 1_800_000_000)
    private let teal = YapVibesPalette(
        dominant: YapVibesRGBColor(r: 0.1, g: 0.6, b: 0.6),
        secondary: YapVibesRGBColor(r: 0.0, g: 0.3, b: 0.4),
        accent: YapVibesRGBColor(r: 0.5, g: 0.9, b: 0.9)
    )
    private let macPalette = YapVibesPalette(
        dominant: YapVibesRGBColor(r: 0.8, g: 0.2, b: 0.2),
        secondary: YapVibesRGBColor(r: 0.4, g: 0.1, b: 0.1),
        accent: YapVibesRGBColor(r: 1, g: 0.6, b: 0.6)
    )

    private func coverMoment(
        _ kind: YapVisualMomentKind,
        daysAgo: Int = 0,
        caption: String? = nil,
        ocr: String? = nil,
        receipt: YapMediaReceipt? = nil
    ) -> YapVisualMoment {
        let takenAt = coverNow.addingTimeInterval(-Double(daysAgo) * 86_400 - 600)
        var moment = YapVisualMoment(
            capturedAt: takenAt,
            kind: kind,
            // The day on this iPhone, which is in UTC here wherever the tests are run.
            dateKey: YapVibesDates.dayKey(for: takenAt, calendar: utc),
            caption: caption,
            ocrText: ocr,
            useAsDayCover: true,
            dominantPalette: teal
        )
        moment.macReceipt = receipt
        return moment
    }

    private func dayKey(daysAgo: Int) -> String {
        YapVibesDates.dayKey(for: coverNow.addingTimeInterval(-Double(daysAgo) * 86_400), calendar: utc)
    }

    private func covers(
        mac: YapVibesSnapshot?,
        moments: [YapVisualMoment],
        useRealPhotoDayCovers: Bool,
        privacyLockEnabled: Bool = false
    ) -> YapVibesSnapshot {
        YapLocalVibesBuilder.snapshot(
            mac: mac, turns: [], dictations: [], visualMoments: moments,
            privacyLockEnabled: privacyLockEnabled,
            useRealPhotoDayCovers: useRealPhotoDayCovers,
            now: coverNow, calendar: utc
        )
    }

    /// The default leaves everything as it was: the switch is on, and the photo is the cover.
    func testAPhotoIsTheCoverWhileRealPhotoDayCoversIsOn() throws {
        let photo = coverMoment(.dayCover, caption: "Team lunch")
        let asBefore = YapLocalVibesBuilder.snapshot(
            mac: nil, turns: [], dictations: [], visualMoments: [photo],
            privacyLockEnabled: false, now: coverNow, calendar: utc
        )
        let on = covers(mac: nil, moments: [photo], useRealPhotoDayCovers: true)
        XCTAssertEqual(on, asBefore)
        let day = try XCTUnwrap(on.days.first)
        XCTAssertEqual(day.localCoverFilename, photo.imageFilename)
        XCTAssertEqual(day.palette, teal)
        XCTAssertEqual(day.caption, "Team lunch")
    }

    /// Off, the photo is not a cover: the day keeps what the Mac painted for it, its
    /// colors and its caption, and names no file on this iPhone.
    func testWithRealPhotoDayCoversOffADayKeepsTheMacsPaintedCover() throws {
        let painted = String(repeating: "ab", count: 16)
        let mac = YapVibesSnapshot(
            generatedAt: YapVibesDates.iso(coverNow), macName: "Studio", timeZone: "UTC",
            days: [YapVibesDay(
                date: dayKey(daysAgo: 0), title: "Today", caption: "Painted by the Mac", turnCount: 12,
                palette: macPalette, artworkId: painted, artworkEtag: "v1", artworkSource: "home"
            )]
        )
        let photo = coverMoment(.dayCover, caption: "Team lunch")

        let off = covers(mac: mac, moments: [photo], useRealPhotoDayCovers: false)
        let day = try XCTUnwrap(off.days.first)
        XCTAssertNil(day.localCoverFilename)
        XCTAssertEqual(day.artworkId, painted)
        XCTAssertEqual(day.artworkEtag, "v1")
        XCTAssertEqual(day.palette, macPalette, "the Mac's colors, not the photo's")
        XCTAssertEqual(day.caption, "Painted by the Mac")
        XCTAssertEqual(day.turnCount, 12)

        // On, the same day shows the photo.
        let on = covers(mac: mac, moments: [photo], useRealPhotoDayCovers: true)
        XCTAssertEqual(on.days.first?.localCoverFilename, photo.imageFilename)
        XCTAssertEqual(on.days.first?.palette, teal)
    }

    /// With no Mac there is no painted cover: a day that has only a photo is not made for
    /// it, and one that is there already shows its own colors.
    func testWithRealPhotoDayCoversOffAPhotoMakesNoDayOfItsOwn() {
        let photo = coverMoment(.dayCover, caption: "Team lunch")
        let off = covers(mac: nil, moments: [photo], useRealPhotoDayCovers: false)
        XCTAssertTrue(off.days.isEmpty)
        XCTAssertEqual(off, covers(mac: nil, moments: [], useRealPhotoDayCovers: false))
        XCTAssertFalse(covers(mac: nil, moments: [photo], useRealPhotoDayCovers: true).days.isEmpty)
    }

    /// Sent to the Mac, the photo became the Mac's cover of that day, and the Mac names it
    /// like any painted one. Off, that copy is not shown either.
    func testWithRealPhotoDayCoversOffTheMacsCopyOfThePhotoIsLeftOutToo() throws {
        let photoArt = String(repeating: "cd", count: 16)
        let painted = String(repeating: "ab", count: 16)
        let mac = YapVibesSnapshot(
            generatedAt: YapVibesDates.iso(coverNow), macName: "Studio", timeZone: "UTC",
            days: [
                YapVibesDay(
                    date: dayKey(daysAgo: 0), title: "Today", caption: "A photo from your iPhone.", turnCount: 9,
                    palette: macPalette, artworkId: photoArt, artworkEtag: "e-9", artworkSource: "home"
                ),
                YapVibesDay(
                    date: dayKey(daysAgo: 1), title: "Yesterday", caption: "Painted by the Mac",
                    palette: macPalette, artworkId: painted, artworkEtag: "v1", artworkSource: "home"
                ),
            ]
        )
        let photo = coverMoment(.dayCover, receipt: YapMediaReceipt(
            attachedTo: "day", artworkId: photoArt, artworkEtag: "e-9", dayCoverUpdated: true
        ))

        let off = covers(mac: mac, moments: [photo], useRealPhotoDayCovers: false)
        let today = try XCTUnwrap(off.days.first { $0.date == dayKey(daysAgo: 0) })
        XCTAssertNil(today.localCoverFilename)
        XCTAssertNil(today.artworkId)
        XCTAssertNil(today.artworkEtag)
        XCTAssertNil(today.artworkSource)
        XCTAssertNil(today.caption)
        // The day is still there, drawn in the colors it came with.
        XCTAssertEqual(today.title, "Today")
        XCTAssertEqual(today.turnCount, 9)
        XCTAssertEqual(today.palette, macPalette)
        XCTAssertFalse(off.artworkToPrefetch().contains { $0.id == photoArt })
        // A day the Mac painted is left alone.
        let yesterday = try XCTUnwrap(off.days.first { $0.date == dayKey(daysAgo: 1) })
        XCTAssertEqual(yesterday.artworkId, painted)
        XCTAssertEqual(yesterday.caption, "Painted by the Mac")

        // A photo that is the cover no longer says nothing about the day's cover now.
        var former = photo
        former.useAsDayCover = false
        former.kind = .ambientPhoto
        let afterwards = covers(mac: mac, moments: [former], useRealPhotoDayCovers: false)
        XCTAssertEqual(afterwards.days.first { $0.date == dayKey(daysAgo: 0) }?.artworkId, photoArt)

        // On, the Mac's copy is named as before.
        let on = covers(mac: mac, moments: [photo], useRealPhotoDayCovers: true)
        XCTAssertEqual(on.days.first { $0.date == dayKey(daysAgo: 0) }?.artworkId, photoArt)
    }

    /// Privacy Lock hides the same things whichever way the switch is: the Mac's copy of
    /// a private photo, by its artwork and by its day, and what was said about it.
    func testPrivacyLockHidesTheSameCoversWithRealPhotoDayCoversOff() throws {
        let boardArt = String(repeating: "ef", count: 16)
        let painted = String(repeating: "ab", count: 16)
        let goneArt = String(repeating: "12", count: 16)
        let mac = YapVibesSnapshot(
            generatedAt: YapVibesDates.iso(coverNow), macName: "Studio", timeZone: "UTC",
            days: [
                YapVibesDay(
                    date: dayKey(daysAgo: 0), title: "Today", caption: "Layoff plan",
                    palette: macPalette, artworkId: boardArt, artworkEtag: "e-1", artworkSource: "home"
                ),
                YapVibesDay(
                    date: dayKey(daysAgo: 1), title: "Yesterday", caption: "Painted by the Mac",
                    palette: macPalette, artworkId: painted, artworkEtag: "v1", artworkSource: "home"
                ),
                // A private photo that is no longer on this iPhone.
                YapVibesDay(
                    date: dayKey(daysAgo: 2), title: "Before", caption: "Salaries",
                    palette: macPalette, artworkId: goneArt, artworkEtag: "v2", artworkSource: "home"
                ),
            ]
        )
        let board = coverMoment(.whiteboard, caption: "Keep quiet", ocr: "Layoff plan", receipt: YapMediaReceipt(
            attachedTo: "meeting", artworkId: boardArt, artworkEtag: "e-1", dayCoverUpdated: true
        ))
        XCTAssertTrue(board.isHiddenByPrivacyLock)

        func locked(_ useRealPhotoDayCovers: Bool) -> YapVibesSnapshot {
            YapLocalVibesBuilder.snapshot(
                mac: mac, turns: [], dictations: [], visualMoments: [board],
                privateCoverArtworkIDs: [goneArt],
                privacyLockEnabled: true,
                useRealPhotoDayCovers: useRealPhotoDayCovers,
                now: coverNow, calendar: utc
            )
        }
        for snapshot in [locked(false), locked(true)] {
            let today = try XCTUnwrap(snapshot.days.first { $0.date == dayKey(daysAgo: 0) })
            XCTAssertNil(today.localCoverFilename)
            XCTAssertNil(today.artworkId)
            XCTAssertNil(today.caption)
            let before = try XCTUnwrap(snapshot.days.first { $0.date == dayKey(daysAgo: 2) })
            XCTAssertNil(before.artworkId)
            XCTAssertNil(before.caption)
            let yesterday = try XCTUnwrap(snapshot.days.first { $0.date == dayKey(daysAgo: 1) })
            XCTAssertEqual(yesterday.artworkId, painted)
            XCTAssertTrue(snapshot.ambientLocked)
        }
        // The one difference the switch makes under the lock: the photo's colors.
        XCTAssertEqual(locked(true).days.first { $0.date == dayKey(daysAgo: 0) }?.palette, teal)
        XCTAssertEqual(locked(false).days.first { $0.date == dayKey(daysAgo: 0) }?.palette, macPalette)
    }

    /// A picture taken to be a cover is the one photo Privacy Lock leaves on a day. With
    /// the switch off it is not shown, locked or not.
    func testAPlainCoverTheLockAllowsIsStillLeftOutWithTheSwitchOff() {
        let view = coverMoment(.dayCover, caption: "Do not show")
        XCTAssertFalse(view.isHiddenByPrivacyLock)
        let lockedOn = covers(mac: nil, moments: [view], useRealPhotoDayCovers: true, privacyLockEnabled: true)
        XCTAssertEqual(lockedOn.days.first?.localCoverFilename, view.imageFilename)
        XCTAssertNil(lockedOn.days.first?.caption)

        for locked in [true, false] {
            let off = covers(mac: nil, moments: [view], useRealPhotoDayCovers: false, privacyLockEnabled: locked)
            XCTAssertTrue(off.days.allSatisfy { $0.localCoverFilename == nil })
        }
    }

    /// A day the Mac has heard of a private cover for is hidden under the lock even when
    /// the Mac has not answered yet, with the switch off as with it on.
    func testADayAPrivateCoverWasSentForStaysHiddenWithTheSwitchOff() throws {
        let unanswered = String(repeating: "34", count: 16)
        let mac = YapVibesSnapshot(
            generatedAt: YapVibesDates.iso(coverNow), macName: "Studio", timeZone: "UTC",
            days: [YapVibesDay(
                date: dayKey(daysAgo: 0), title: "Today", caption: "Board notes",
                palette: macPalette, artworkId: unanswered, artworkEtag: "v1", artworkSource: "home"
            )]
        )
        let board = coverMoment(.whiteboard, ocr: "Board notes")
        let snapshot = YapLocalVibesBuilder.snapshot(
            mac: mac, turns: [], dictations: [], visualMoments: [],
            privateCoverDays: [YapPrivateCoverDay(moment: board)],
            privacyLockEnabled: true,
            useRealPhotoDayCovers: false,
            now: coverNow, calendar: utc
        )
        let day = try XCTUnwrap(snapshot.days.first)
        XCTAssertNil(day.artworkId)
        XCTAssertNil(day.caption)
        XCTAssertNil(day.localCoverFilename)
    }

    // MARK: - Save Snaps to Photos

    func testAPhotoIsSavedToPhotosOnlyWithTheSwitchOnAndTheLockOff() {
        XCTAssertNil(YapPhotosSavePolicy.refusal(saveSnapsToPhotos: true, privacyLockEnabled: false))
        XCTAssertEqual(YapPhotosSavePolicy.refusal(saveSnapsToPhotos: false, privacyLockEnabled: false), .settingOff)
        XCTAssertEqual(YapPhotosSavePolicy.refusal(saveSnapsToPhotos: true, privacyLockEnabled: true), .privacyLock)
        XCTAssertEqual(YapPhotosSavePolicy.refusal(saveSnapsToPhotos: false, privacyLockEnabled: true), .privacyLock)
        // Off by default: nothing leaves Yap unasked.
        XCTAssertEqual(YapPhotosSavePolicy.refusal(for: YapSettings()), .settingOff)
        XCTAssertEqual(
            Set(YapPhotosSavePolicy.Refusal.allCases.map(\.rawValue)),
            ["setting_off", "privacy_lock", "cancelled"]
        )
    }

    /// The settings a save is asked against, changed from the test as the user would.
    private final class LiveSettings: @unchecked Sendable {
        private let lock = NSLock()
        private var settings: YapSettings

        init(saveSnapsToPhotos: Bool = true, privacyLockEnabled: Bool = false) {
            settings = YapSettings(privacyLockEnabled: privacyLockEnabled, saveSnapsToPhotos: saveSnapsToPhotos)
        }

        var value: YapSettings {
            lock.lock()
            defer { lock.unlock() }
            return settings
        }

        func change(_ edit: (inout YapSettings) -> Void) {
            lock.lock()
            edit(&settings)
            lock.unlock()
        }
    }

    func testNoSaveToPhotosBeginsUnderPrivacyLockOrWithTheSwitchOff() {
        let locked = LiveSettings(privacyLockEnabled: true)
        XCTAssertNil(YapPhotoSaveGate(settings: { locked.value }).begin())
        let off = LiveSettings(saveSnapsToPhotos: false)
        XCTAssertNil(YapPhotoSaveGate(settings: { off.value }).begin())

        let on = LiveSettings()
        let gate = YapPhotoSaveGate(settings: { on.value })
        XCTAssertNotNil(gate.begin())
        XCTAssertEqual(gate.pendingCount, 1)
    }

    /// Privacy Lock comes on while iOS is asking for permission, or while the Photos
    /// library has the change: the save is asked again at each step and told no.
    func testPrivacyLockTurnedOnMidSaveStopsItAtItsNextStep() throws {
        let settings = LiveSettings()
        let gate = YapPhotoSaveGate(settings: { settings.value })
        let ticket = try XCTUnwrap(gate.begin())
        XCTAssertNil(gate.refusal(for: ticket), "before the permission prompt")

        settings.change { $0.privacyLockEnabled = true }
        // The setting alone stops it, before anything has been told to cancel.
        XCTAssertEqual(gate.refusal(for: ticket), .privacyLock, "before the change is handed over")
        XCTAssertEqual(gate.refusal(for: ticket), .privacyLock, "inside the change block")
    }

    /// Called off when the lock came on, a save stays called off: the lock being turned
    /// off again before its next step does not let it through.
    func testASaveCalledOffByPrivacyLockStaysCalledOff() throws {
        let settings = LiveSettings()
        let gate = YapPhotoSaveGate(settings: { settings.value })
        let first = try XCTUnwrap(gate.begin())
        let second = try XCTUnwrap(gate.begin())
        XCTAssertEqual(gate.pendingCount, 2)

        settings.change { $0.privacyLockEnabled = true }
        XCTAssertEqual(gate.cancelAll(), 2)
        XCTAssertEqual(gate.pendingCount, 0)
        XCTAssertEqual(gate.cancelAll(), 0)

        settings.change { $0.privacyLockEnabled = false }
        XCTAssertEqual(gate.refusal(for: first), .cancelled)
        XCTAssertEqual(gate.refusal(for: second), .cancelled)

        // A photo taken after the lock is off again is saved like any other.
        let later = try XCTUnwrap(gate.begin())
        XCTAssertNil(gate.refusal(for: later))
        gate.finish(later)
        XCTAssertEqual(gate.pendingCount, 0)
        XCTAssertEqual(gate.refusal(for: later), .cancelled, "a finished save has no further step")
    }

    func testTurningSaveSnapsOffMidSaveStopsItToo() throws {
        let settings = LiveSettings()
        let gate = YapPhotoSaveGate(settings: { settings.value })
        let ticket = try XCTUnwrap(gate.begin())
        settings.change { $0.saveSnapsToPhotos = false }
        XCTAssertEqual(gate.refusal(for: ticket), .settingOff)
    }

    /// The gate reads the settings as they are saved, so a lock set from Yap Keyboard, in
    /// another process, stops a save here before the app has taken the change over.
    func testTheGateFollowsSettingsSavedInTheSharedStore() throws {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        var settings = store.loadSettings()
        settings.saveSnapsToPhotos = true
        store.saveSettings(settings)

        let gate = YapPhotoSaveGate(settings: { store.loadSettings() })
        let ticket = try XCTUnwrap(gate.begin())
        XCTAssertNil(gate.refusal(for: ticket))

        settings.privacyLockEnabled = true
        store.saveSettings(settings)
        XCTAssertEqual(gate.refusal(for: ticket), .privacyLock)
        XCTAssertNil(gate.begin())
    }

    /// The Photos library runs its change block on a queue of its own, while the main
    /// thread may be turning the lock on.
    func testTheGateIsAskedFromManyThreadsAtOnce() {
        let settings = LiveSettings()
        let gate = YapPhotoSaveGate(settings: { settings.value })
        let tickets = (0..<64).compactMap { _ in gate.begin() }
        XCTAssertEqual(tickets.count, 64)
        DispatchQueue.concurrentPerform(iterations: 64) { index in
            if index == 32 {
                settings.change { $0.privacyLockEnabled = true }
                gate.cancelAll()
            }
            _ = gate.refusal(for: tickets[index])
            gate.finish(tickets[index])
        }
        XCTAssertEqual(gate.pendingCount, 0)
        XCTAssertTrue(tickets.allSatisfy { gate.refusal(for: $0) == .cancelled })
        XCTAssertNil(gate.begin())
    }
}
