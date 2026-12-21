import XCTest
@testable import YapCore

/// The three keyboard branches as one keyboard: the performance pass, Slide to Type with
/// its zero-read touch path, and the themes. Each has tests of its own; these hold what
/// only the three together can get wrong.
///
///   - The typing engine asks the host nothing for a letter (the gestures' fast path) and
///     no more than the performance pass allowed for anything else: one look, nothing
///     asked twice, nothing read back after an edit.
///   - A secure field keeps nothing of either branch's: no swiped word or swept text to
///     give back, no restored or accepted word, no text worked out from the last edit.
///   - The four settings the branches added sit side by side, and someone who saved
///     their preferences before any of them existed gets all four as they were meant.
///   - The trail of a gliding finger wears the theme's accent, and is seen on its keys.
final class YapKeyboardUnifiedTests: XCTestCase {
    private func makeCoordinator(
        _ bridge: RecordingTextBridge, traits: YapTextFieldTraits = YapTextFieldTraits()
    ) -> YapTypingSessionCoordinator {
        let coordinator = YapTypingSessionCoordinator(
            bridge: bridge, spellChecker: MockSpellChecker(), traits: traits, now: 0
        )
        // As the keyboard runs it: the bar is worked out off the touch path.
        coordinator.quickTypeMode = .deferred
        return coordinator
    }

    // MARK: - Host Reads

    /// With the host calling back after every key, as a real text field does, the touch
    /// path asks it nothing at all, and what each callback asks stays inside the
    /// performance pass's budget: the document, the text before the cursor and the
    /// selection, once each, and never `hasText` or the text after the cursor while there
    /// is text before it.
    func testLettersAskNothingOnTheTouchPathAndThreeThingsInTheCallback() {
        let bridge = RecordingTextBridge()
        let coordinator = makeCoordinator(bridge)
        var now = 1.0
        coordinator.handleCharacter("h", now: now)
        coordinator.handleHostCallback(now: now + 0.004)

        for letter in "elloworldperformance" {
            now += 0.12
            bridge.reset()
            let result = coordinator.handleCharacter(String(letter), now: now)
            XCTAssertEqual(result.events, [.inserted])
            // What the session asks straight after the key: the bar's next request, the
            // hitbox model's previous character, Return.
            XCTAssertNotNil(coordinator.quickTypeRequest)
            XCTAssertEqual(coordinator.lastKnownCharacterBeforeCursor, letter)
            XCTAssertTrue(result.isReturnEnabled)
            XCTAssertEqual(bridge.calls, [.insert(String(letter))], "\(letter): the insert, and nothing asked")

            bridge.reset()
            coordinator.handleHostCallback(now: now + 0.004)
            XCTAssertNotNil(coordinator.quickTypeRequest)
            XCTAssertEqual(coordinator.lastKnownCharacterBeforeCursor, letter)
            XCTAssertEqual(bridge.reads.count, 3, "\(letter): \(bridge.reads)")
            XCTAssertEqual(Set(bridge.reads), [.documentIdentifier, .contextBefore, .selectedText], "\(letter)")
        }
        XCTAssertEqual(bridge.text, "Helloworldperformance")
    }

    /// Space, punctuation and Backspace look before they act, ask nothing twice, and ask
    /// nothing once the edit is in: what it left is worked out from what was just seen,
    /// not read back from a host that has had no time to show it. Letting a key go, and
    /// Shift, ask nothing either.
    func testEveryOtherKeyLooksOnceAndReadsNothingBackAfterItsEdit() {
        let bridge = RecordingTextBridge()
        let coordinator = makeCoordinator(bridge)
        var now = 1.0
        for letter in "hello" {
            now += 0.1
            coordinator.handleCharacter(String(letter), now: now)
            coordinator.handleHostCallback(now: now + 0.004)
        }

        func key(_ name: String, edits: Bool = true, _ action: () -> Void) {
            now += 0.1
            bridge.reset()
            action()
            _ = coordinator.quickTypeRequest
            _ = coordinator.lastKnownCharacterBeforeCursor
            _ = coordinator.isReturnEnabled
            XCTAssertEqual(Set(bridge.reads).count, bridge.reads.count, "\(name): asked twice, \(bridge.reads)")
            XCTAssertLessThanOrEqual(bridge.reads.count, 3, "\(name): \(bridge.reads)")
            XCTAssertFalse(bridge.reads.contains(.hasText), "\(name): text before the cursor is text")
            XCTAssertFalse(bridge.reads.contains(.contextAfter), name)
            if edits {
                XCTAssertFalse(bridge.readsBeforeFirstEdit.isEmpty, "\(name): looks before it acts")
                XCTAssertEqual(bridge.readsAfterLastEdit, [], "\(name): read back after its edit")
            }
            coordinator.handleHostCallback(now: now + 0.004)
        }

        key("space") { coordinator.handleSpace(now: now) }
        XCTAssertEqual(bridge.text, "Hello ")
        XCTAssertEqual(coordinator.lastKnownCharacterBeforeCursor, " ")
        key("backspace") {
            coordinator.handleBackspaceDown(now: now)
            coordinator.handleBackspaceUp(now: now + 0.03)
        }
        XCTAssertEqual(bridge.text, "Hello")
        XCTAssertEqual(coordinator.lastKnownCharacterBeforeCursor, "o")
        key("comma") { coordinator.handleCharacter(",", now: now) }
        XCTAssertEqual(bridge.text, "Hello,")
        XCTAssertEqual(coordinator.lastKnownCharacterBeforeCursor, ",")
        key("backspace again") {
            coordinator.handleBackspaceDown(now: now)
            coordinator.handleBackspaceUp(now: now + 0.03)
        }
        XCTAssertEqual(bridge.text, "Hello")
        XCTAssertEqual(coordinator.lastKnownCharacterBeforeCursor, "o")
        key("return") { coordinator.handleReturn(now: now) }
        XCTAssertEqual(bridge.text, "Hello\n")

        // Shift put on asks nothing; Shift let go again asks nothing either, after the
        // keyboard's own edit, because what that edit left is still in hand.
        coordinator.handleCharacter("s", now: now + 0.1)
        bridge.reset()
        coordinator.handleShiftTap(now: now + 0.2)
        XCTAssertEqual(coordinator.shiftState, .manualOnce)
        coordinator.handleShiftHoldBegan(now: now + 0.9)
        coordinator.handleShiftHoldEnded(now: now + 1.0)
        XCTAssertEqual(coordinator.shiftState, .off)
        XCTAssertEqual(bridge.calls, [])
    }

    /// The same sentence with every key looked at (a host callback after each) and with
    /// the host never calling back at all: the same text, Shift and events, on the letters'
    /// fast path, the projection after a delete and the staleness fallback alike.
    func testTheTextIsTheSameHoweverTheHostIsRead() {
        func run(callbacks: Bool) -> (String, YapShiftState, [YapTypingResult.Event]) {
            let bridge = RecordingTextBridge()
            let coordinator = makeCoordinator(bridge)
            coordinator.quickTypeMode = .inline
            var events: [YapTypingResult.Event] = []
            var now = 1.0
            // "<" is Backspace: a typo taken back, and a word retyped.
            for character in "hello teh worlx<d. i wentt< home" {
                now += 0.1
                let result: YapTypingResult
                switch character {
                case " ":
                    result = coordinator.handleSpace(now: now)
                case "<":
                    result = coordinator.handleBackspaceDown(now: now)
                    coordinator.handleBackspaceUp(now: now + 0.02)
                default:
                    result = coordinator.handleCharacter(String(character), now: now)
                }
                events += result.events
                if callbacks { coordinator.handleHostCallback(now: now + 0.005) }
            }
            return (bridge.text, coordinator.shiftState, events)
        }
        let withCallbacks = run(callbacks: true)
        let without = run(callbacks: false)
        XCTAssertEqual(withCallbacks.0, "Hello the world. I went home")
        XCTAssertEqual(without.0, withCallbacks.0)
        XCTAssertEqual(without.1, withCallbacks.1)
        XCTAssertEqual(without.2, withCallbacks.2)
        XCTAssertTrue(withCallbacks.2.contains(.autocorrected))
    }

    // MARK: - Nothing Kept in a Secure Field

    /// A field that turns secure under the keyboard keeps nothing of what either branch
    /// remembers: the swiped word and its alternates, the Undo pill of a Delete swipe,
    /// the words restored and accepted this session, and the text worked out from the
    /// last edit.
    func testAFieldThatTurnsSecureKeepsNothingOfEitherBranch() {
        let bridge = RecordingTextBridge()
        let coordinator = makeCoordinator(bridge)
        coordinator.quickTypeMode = .inline
        var now = 1.0

        // A correction taken back: "teh" is not corrected again this session.
        for letter in "teh" {
            now += 0.1
            coordinator.handleCharacter(String(letter), now: now)
            coordinator.handleHostCallback(now: now + 0.004)
        }
        coordinator.handleSpace(now: now + 0.1)
        coordinator.handleHostCallback(now: now + 0.11)
        coordinator.handleBackspaceDown(now: now + 0.2)
        coordinator.handleBackspaceUp(now: now + 0.22)
        coordinator.handleHostCallback(now: now + 0.23)
        XCTAssertTrue(coordinator.corrector.isSuppressed("teh"))
        now += 0.3

        // A swiped word, with its alternates pinned to the bar.
        coordinator.handleSpace(now: now)
        coordinator.handleHostCallback(now: now + 0.004)
        let glided = coordinator.handleGlide(candidates: ["there", "three", "these"], now: now + 0.1)
        XCTAssertEqual(glided.events, [.glideInserted])
        XCTAssertNotNil(coordinator.pinnedQuickType)
        XCTAssertFalse(coordinator.rememberedText.isEmpty)
        XCTAssertEqual(coordinator.lastKnownCharacterBeforeCursor, "e")

        // The same document, and the field is now a password field.
        let result = coordinator.handleTraitsChanged(YapTextFieldTraits(isSecureTextEntry: true), now: now + 0.5)
        XCTAssertEqual(result.events, [.wiped])
        XCTAssertEqual(coordinator.rememberedText, [])
        XCTAssertNil(coordinator.pinnedQuickType)
        XCTAssertNil(result.pinnedQuickType)
        XCTAssertNil(coordinator.lastKnownCharacterBeforeCursor)
        XCTAssertNil(coordinator.quickTypeRequest)
        XCTAssertNil(coordinator.previousWordHint)
        XCTAssertTrue(coordinator.shadowEngine.shadow.tail.isEmpty)
        XCTAssertTrue(coordinator.corrector.sessionSuppressed.isEmpty)
        XCTAssertFalse(coordinator.corrector.isSuppressed("teh"))

        // Typing there is typing, and still nothing is kept.
        for (index, letter) in "pw1".enumerated() {
            coordinator.handleCharacter(String(letter), now: now + 0.6 + Double(index) * 0.1)
        }
        coordinator.handleBackspaceDown(now: now + 1.0)
        coordinator.handleBackspaceUp(now: now + 1.02)
        XCTAssertTrue(bridge.text.hasSuffix("pw"))
        XCTAssertEqual(coordinator.rememberedText, [])
        XCTAssertNil(coordinator.lastKnownCharacterBeforeCursor)
        XCTAssertNil(coordinator.quickTypeRequest)
        XCTAssertTrue(coordinator.shadowEngine.shadow.tail.isEmpty)
        // No Delete swipe remembers a word there, and nothing is pinned to the bar.
        XCTAssertEqual(coordinator.handleBackspaceSweepBegan(now: now + 1.3).events, [.ignored])
        XCTAssertEqual(coordinator.handleBackspaceSweepDelete(now: now + 1.35).events, [.ignored])
        coordinator.handleBackspaceSweepEnded(now: now + 1.4)
        XCTAssertTrue(bridge.text.hasSuffix("pw"), "nothing was swept")
        XCTAssertEqual(coordinator.rememberedText, [])
        XCTAssertNil(coordinator.pinnedQuickType)

        // The keyboard going away leaves nothing either.
        coordinator.handleDisappear()
        XCTAssertEqual(coordinator.rememberedText, [])
        XCTAssertNil(coordinator.lastKnownCharacterBeforeCursor)
    }

    // MARK: - Settings

    func testTheFourNewSettingsSitSideBySide() throws {
        XCTAssertEqual(YapKeyboardPreferences.userConfigurableCount, 25, "21, and two from each of two branches")
        let defaults = YapKeyboardPreferences.default
        XCTAssertTrue(defaults.glideTyping)
        XCTAssertTrue(defaults.gboardGestures)
        XCTAssertEqual(defaults.themeID, .systemGlass)
        XCTAssertEqual(defaults.themeAppearance, .automatic)

        // Exactly what Build 10 wrote: its 21 settings and the reset counter, no more.
        let build10 = """
        {"autoCapitalization":true,"autoCorrection":false,"checkSpelling":true,"predictiveTextBar":true,
         "enableCapsLock":true,"smartPunctuation":false,"periodShortcut":true,"adaptiveHitboxes":true,
         "keyboardClicks":false,"hapticFeedbackEnabled":true,"hapticKeyPress":true,"hapticModifiers":true,
         "hapticTrackpad":false,"keyPressCallouts":true,"spacebarTrackpad":false,"longPressAlternates":true,
         "slideChords":false,"defaultDeckMode":"abc","autoListenOnKeyboardOpen":false,"showToolbarExtras":true,
         "autoReturnToLetters":true,"dictionaryResetGeneration":3}
        """
        let old = try JSONDecoder().decode(YapKeyboardPreferences.self, from: Data(build10.utf8))
        XCTAssertTrue(old.glideTyping)
        XCTAssertTrue(old.gboardGestures)
        XCTAssertEqual(old.themeID, .systemGlass)
        XCTAssertEqual(old.themeAppearance, .automatic)
        // And nothing they had chosen has moved.
        XCTAssertFalse(old.autoCorrection)
        XCTAssertFalse(old.spacebarTrackpad)
        XCTAssertEqual(old.defaultDeckMode, .abc)
        XCTAssertEqual(old.dictionaryResetGeneration, 3)

        // A theme a later build has and this one does not costs none of the others.
        let newer = try JSONDecoder().decode(
            YapKeyboardPreferences.self,
            from: Data(#"{"themeID":"aurora","themeAppearance":"dusk","glideTyping":false,"gboardGestures":false}"#.utf8)
        )
        XCTAssertEqual(newer.themeID, .systemGlass)
        XCTAssertEqual(newer.themeAppearance, .automatic)
        XCTAssertFalse(newer.glideTyping)
        XCTAssertFalse(newer.gboardGestures)

        // All four changed at once: saved, read back, and each in its own runtime field.
        var changed = YapKeyboardPreferences.default
        changed.glideTyping = false
        changed.gboardGestures = false
        changed.themeID = .blank
        changed.themeAppearance = .dark
        let back = try JSONDecoder().decode(YapKeyboardPreferences.self, from: JSONEncoder().encode(changed))
        XCTAssertEqual(back, changed)
        XCTAssertFalse(changed.isAtDefaults)
        let runtime = YapKeyboardRuntimeSettings(preferences: changed)
        XCTAssertFalse(runtime.glideTyping)
        XCTAssertFalse(runtime.gboardGestures)
        XCTAssertEqual(runtime.themeID, .blank)
        XCTAssertEqual(runtime.themeAppearance, .dark)
        XCTAssertEqual(Mirror(reflecting: runtime).children.count, YapKeyboardPreferences.userConfigurableCount)

        // A change of theme while the keyboard is up is a change to its settings and to
        // nothing else: the letters stay up, and nothing typed is forgotten.
        var themed = YapKeyboardPreferences.default
        themed.themeID = .porcelainSculpt
        let update = YapKeyboardPreferenceUpdate.resolve(from: .default, to: themed)
        XCTAssertEqual(update.settings.themeID, .porcelainSculpt)
        XCTAssertTrue(update.settings.glideTyping)
        XCTAssertNil(update.switchesToABC)
        XCTAssertFalse(update.forgetsLearning)

        // "Reset Keyboard Settings" puts all four back.
        let reset = changed.resettingSettings()
        XCTAssertTrue(reset.glideTyping)
        XCTAssertTrue(reset.gboardGestures)
        XCTAssertEqual(reset.themeID, .systemGlass)
        XCTAssertEqual(reset.themeAppearance, .automatic)
    }

    // MARK: - The Glide Trail

    /// The trail of a gliding finger is the theme's accent, and is seen on the letter
    /// caps it is drawn over: 3 to 1 as it is seen there, its opacity counted, in every
    /// theme's Light and Dark, and 4.5 to 1 and opaque with Increase Contrast on.
    func testTheGlideTrailWearsTheThemesAccentAndIsSeenOnItsKeys() {
        var lowest = Double.infinity
        var deepened: [String] = []
        for theme in YapKeyboardThemeID.allCases where theme != .systemGlass {
            for isDark in [false, true] {
                for increaseContrast in [false, true] {
                    let name = "\(theme.rawValue) \(isDark ? "dark" : "light")\(increaseContrast ? " increased" : "")"
                    let variant = YapKeyboardTheme.variant(theme, isDark: isDark)
                    let trail = variant.glideTrail(increaseContrast: increaseContrast)
                    let cap = variant.legendBackdrop(.alpha, increaseContrast: increaseContrast)
                    let ratio = increaseContrast ? YapKeyboardLegibility.text : YapKeyboardLegibility.symbol
                    let seen = trail.compositedContrast(on: cap)
                    XCTAssertGreaterThanOrEqual(seen, ratio, name)
                    lowest = min(lowest, seen)
                    if increaseContrast {
                        XCTAssertEqual(trail.alpha, 1, name)
                    } else {
                        // Let through for the letters under it, where that still reads.
                        XCTAssertGreaterThanOrEqual(trail.alpha, YapKeyboardThemeVariant.glideTrailOpacity, name)
                        XCTAssertLessThanOrEqual(trail.alpha, 1, name)
                    }

                    // The accent itself wherever it can be seen as it is.
                    let accent = variant.accent.opacity(1)
                    if accent.contrast(against: cap) >= ratio {
                        XCTAssertEqual(trail.opacity(1), accent, name)
                    } else {
                        // Moved toward black or white, and no further than it takes: it
                        // is still nearer the accent than it is to either.
                        let away = YapThemeColor.strongest(on: cap)
                        XCTAssertNotEqual(trail.opacity(1), away, name)
                        XCTAssertGreaterThanOrEqual(trail.opacity(1).contrast(against: cap), ratio, name)
                        XCTAssertLessThan(trail.opacity(1).contrast(against: cap), ratio + 0.6, name)
                        if !increaseContrast { deepened.append(name) }
                    }
                }
            }
        }
        XCTAssertGreaterThanOrEqual(lowest, YapKeyboardLegibility.symbol)
        // Most themes show their accent untouched: the few that do not are the ones whose
        // accent is close to their letter caps, Analog Orange's vermilion on cream first.
        XCTAssertTrue(deepened.contains("bramsOrange light"), "\(deepened)")
        XCTAssertLessThanOrEqual(deepened.count, 10, "\(deepened)")
        print(String(format: "Glide trail: 13 themes in Light and Dark, lowest contrast on the letter cap %.2f to 1; ", lowest)
            + "accent moved toward black or white on \(deepened.count): \(deepened.joined(separator: ", "))")

        // System Glass keeps Yap's orange as it was measured over the system's own keys.
        for isDark in [false, true] {
            for increaseContrast in [false, true] {
                XCTAssertEqual(
                    YapKeyboardTheme.variant(.systemGlass, isDark: isDark).glideTrail(increaseContrast: increaseContrast),
                    YapThemeColor(0xFF6B2C, alpha: 0.72)
                )
            }
        }
        XCTAssertEqual(YapKeyboardThemeVariant.glideTrailOpacity, 0.72)
    }

    /// System Glass is drawn as the system's own keys measure, in the swatch as on the deck.
    func testSystemGlassIsTheMeasuredGlassWithThemesBesideIt() {
        for isDark in [false, true] {
            let glass = YapKeyboardTheme.variant(.systemGlass, isDark: isDark)
            XCTAssertEqual(glass.cornerRadius, 8.5)
            XCTAssertEqual(glass.surface, .flatGlass)
            XCTAssertNil(glass.tray, "the system's own material is the tray")
            XCTAssertFalse(glass.accentsPlainReturn)
            XCTAssertEqual(glass.functionLegendOpacity, 1)
        }
        // The dark keycap as it reads on the system's glass: RGB(68, 68, 68) on RGB(32, 32, 32).
        XCTAssertEqual(YapKeyboardTheme.variant(.systemGlass, isDark: true).alpha.fill, YapThemeColor(0x444444))
        XCTAssertEqual(YapKeyboardTheme.variant(.systemGlass, isDark: true).trayBackdrop, YapThemeColor(0x202020))
        XCTAssertEqual(32 + 0.16 * (255 - 32), 68, accuracy: 0.5)
        // Thirteen themes of Yap's own beside it, every one with a tray and sculpted caps.
        let own = YapKeyboardThemeID.allCases.filter { $0 != .systemGlass }
        XCTAssertEqual(own.count, 13)
        for theme in own {
            for isDark in [false, true] {
                let variant = YapKeyboardTheme.variant(theme, isDark: isDark)
                XCTAssertNotNil(variant.tray, theme.rawValue)
                XCTAssertTrue(variant.surface.isSculpted, theme.rawValue)
            }
        }
    }
}
