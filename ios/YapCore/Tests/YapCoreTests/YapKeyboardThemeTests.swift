import XCTest
@testable import YapCore

/// Yap Keyboard's themes: which there are, that every one has a Light and a Dark of its
/// own, how a theme is saved and read back, how Auto, Light and Dark resolve, and the two
/// themes whose rules are about legends: Blank and Analog Orange.
///
/// The UIKit side (the keycap images, the deck, the picker) cannot run on the Mac, so its
/// wiring is read from the source, as the other keyboard tests do.
final class YapKeyboardThemeTests: XCTestCase {
    private typealias Theme = YapKeyboardTheme

    private var ios: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // YapCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // YapCore
            .deletingLastPathComponent() // ios
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOf: ios.appendingPathComponent(path), encoding: .utf8)
    }

    /// The source without its comments.
    private func code(_ source: String) -> String {
        source.components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    private func count(of needle: String, in haystack: String) -> Int {
        haystack.components(separatedBy: needle).count - 1
    }

    /// The files an Xcode target compiles, by name.
    private func sources(ofTarget name: String) throws -> Set<String> {
        let project = try source("Yap.xcodeproj/project.pbxproj")
        let target = try XCTUnwrap(project.range(of: "/* \(name) */ = {\n\t\t\tisa = PBXNativeTarget;"), name)
        let phases = project[target.upperBound...]
        let phaseLine = try XCTUnwrap(phases.range(of: " /* Sources */,"))
        let phaseID = phases[..<phaseLine.lowerBound].suffix(24)
        let phase = try XCTUnwrap(project.range(of: "\(phaseID) /* Sources */ = {"))
        let end = try XCTUnwrap(project[phase.upperBound...].range(of: ");"))
        return Set(project[phase.upperBound..<end.lowerBound].components(separatedBy: .newlines).compactMap { line in
            guard let open = line.range(of: "/* "), let close = line.range(of: " in Sources */") else { return nil }
            return String(line[open.upperBound..<close.lowerBound])
        })
    }

    private func json(_ text: String) -> Data {
        Data(text.utf8)
    }

    private var everyVariant: [YapKeyboardThemeVariant] {
        YapKeyboardThemeID.allCases.flatMap { [Theme.variant($0, isDark: false), Theme.variant($0, isDark: true)] }
    }

    /// The colors that make a variant what it is, for telling two apart.
    private func signature(_ variant: YapKeyboardThemeVariant) -> [YapThemeColor?] {
        [
            variant.tray, variant.trayInk,
            variant.alpha.fill, variant.alpha.legend,
            variant.modifier.fill, variant.modifier.legend,
            variant.action.fill, variant.action.legend,
            variant.space.fill, variant.delete.fill
        ]
    }

    // MARK: - The Fourteen

    func testThereAreFourteenThemesInTheOrderSettingsListsThem() {
        XCTAssertEqual(YapKeyboardThemeID.allCases, [
            .systemGlass, .porcelainSculpt, .bramsOrange, .blank, .atelierBraun, .hhkbClassic, .leicaNoctilux,
            .editorialPaper, .matchaBotanical, .nordicSlate, .kyotoClay, .draftsmanMono, .graphiteBrass, .swissGrid
        ])
        XCTAssertEqual(YapKeyboardThemeID.allCases.count, 14)
        XCTAssertEqual(YapKeyboardThemeID.defaultTheme, .systemGlass)
        XCTAssertEqual(YapKeyboardThemeID.allCases.first, .systemGlass, "the default leads the list")

        // The raw values are what is saved: none may change.
        XCTAssertEqual(YapKeyboardThemeID.allCases.map(\.rawValue), [
            "systemGlass", "porcelainSculpt", "bramsOrange", "blank", "atelierBraun", "hhkbClassic", "leicaNoctilux",
            "editorialPaper", "matchaBotanical", "nordicSlate", "kyotoClay", "draftsmanMono", "graphiteBrass", "swissGrid"
        ])
        for theme in YapKeyboardThemeID.allCases {
            XCTAssertEqual(theme.id, theme.rawValue)
        }
    }

    func testEveryThemeIsNamedForThePicker() {
        XCTAssertEqual(YapKeyboardThemeID.allCases.map(\.displayName), [
            "System Glass", "Porcelain", "Analog Orange", "Blank", "Atelier", "Classic Topre", "Noctilux",
            "Editorial Paper", "Botanical", "Nordic Slate", "Kyoto Clay", "Blueprint", "Obsidian Brass", "Swiss Grid"
        ])
        XCTAssertEqual(Set(YapKeyboardThemeID.allCases.map(\.displayName)).count, 14)
        XCTAssertEqual(Set(YapKeyboardThemeID.allCases.map(\.summary)).count, 14)
        for theme in YapKeyboardThemeID.allCases {
            XCTAssertFalse(theme.summary.isEmpty, theme.rawValue)
            // One line under the name on a card half a phone wide.
            XCTAssertLessThanOrEqual(theme.summary.count, 24, theme.rawValue)
            XCTAssertFalse(theme.summary.hasSuffix("."), theme.rawValue)
        }
    }

    // MARK: - A Light and a Dark, Each Its Own

    func testEveryThemeHasItsOwnLightAndDark() {
        for theme in YapKeyboardThemeID.allCases {
            let light = Theme.variant(theme, isDark: false)
            let dark = Theme.variant(theme, isDark: true)
            XCTAssertEqual(light.themeID, theme)
            XCTAssertEqual(dark.themeID, theme)
            XCTAssertFalse(light.isDark, theme.rawValue)
            XCTAssertTrue(dark.isDark, theme.rawValue)

            // Not one palette under two names: the caps, their legends and the tray differ.
            XCTAssertNotEqual(light.alpha.fill, dark.alpha.fill, theme.rawValue)
            XCTAssertNotEqual(light.alpha.legend, dark.alpha.legend, theme.rawValue)
            XCTAssertNotEqual(light.modifier.fill, dark.modifier.fill, theme.rawValue)
            XCTAssertNotEqual(signature(light), signature(dark), theme.rawValue)
            if theme != .systemGlass {
                XCTAssertNotEqual(light.tray, dark.tray, theme.rawValue)
            }

            // And the Dark is the darker of the two, where it counts: the letter caps and
            // what they sit in.
            XCTAssertGreaterThan(light.alpha.fill.luminance, dark.alpha.fill.luminance, theme.rawValue)
            XCTAssertLessThan(dark.alpha.fill.luminance, 0.08, "\(theme.rawValue) dark letter caps are dark")
            if let lightTray = light.tray, let darkTray = dark.tray {
                XCTAssertGreaterThan(lightTray.luminance, darkTray.luminance, theme.rawValue)
                XCTAssertLessThan(darkTray.luminance, 0.02, "\(theme.rawValue) dark tray is near black")
            }
            // The same build in both: only colors change between a theme's two appearances.
            XCTAssertEqual(light.surface, dark.surface, theme.rawValue)
            XCTAssertEqual(light.cornerRadius, dark.cornerRadius, theme.rawValue)
            XCTAssertEqual(light.legendDesign, dark.legendDesign, theme.rawValue)
            XCTAssertEqual(light.hidesLetterLegends, dark.hidesLetterLegends, theme.rawValue)
            XCTAssertEqual(light.showsTopRowNumerals, dark.showsTopRowNumerals, theme.rawValue)
            XCTAssertEqual(light.accentsPlainReturn, dark.accentsPlainReturn, theme.rawValue)
        }
    }

    func testNoTwoThemesShareAPalette() {
        for isDark in [false, true] {
            let signatures = YapKeyboardThemeID.allCases.map { signature(Theme.variant($0, isDark: isDark)) }
            XCTAssertEqual(Set(signatures).count, 14, isDark ? "dark" : "light")
            // Not even the letter cap and its tray together.
            let pairs = YapKeyboardThemeID.allCases.map { theme -> [YapThemeColor?] in
                let variant = Theme.variant(theme, isDark: isDark)
                return [variant.alpha.fill, variant.tray]
            }
            XCTAssertEqual(Set(pairs).count, 14, isDark ? "dark" : "light")
        }
        // Twenty-eight variants, twenty-eight palettes.
        XCTAssertEqual(Set(everyVariant.map { signature($0) }).count, 28)
        XCTAssertEqual(Set(everyVariant).count, 28)
    }

    func testEveryLegendIsLegibleOnItsCap() {
        for variant in everyVariant {
            let name = "\(variant.themeID.rawValue) \(variant.isDark ? "dark" : "light")"
            // Letters and the words on 123 and Return: body text, 4.5 to 1.
            XCTAssertGreaterThanOrEqual(variant.alpha.legend.contrast(against: variant.alpha.fill), 4.5, name)
            XCTAssertGreaterThanOrEqual(variant.modifier.legend.contrast(against: variant.modifier.fill), 4.5, name)
            // The accent keys carry a symbol or a short word in large type: 3 to 1.
            for role in [YapKeycapRoleStyle.action, .space, .delete, .activeModifier] {
                let finish = variant.finish(role)
                XCTAssertGreaterThanOrEqual(finish.legend.contrast(against: finish.fill), 3, "\(name) \(role.rawValue)")
            }
            // What is written on the tray itself: the QuickType bar.
            if let tray = variant.tray {
                XCTAssertGreaterThanOrEqual(variant.trayInk.contrast(against: tray), 4.5, name)
                // And a cap can be told from the tray it sits in.
                XCTAssertNotEqual(variant.alpha.fill, tray, name)
            }
            // A pressed cap is a different color from one at rest.
            for role in [YapKeycapRoleStyle.alpha, .modifier, .action, .space, .delete] {
                XCTAssertNotEqual(variant.finish(role).pressedFill, variant.finish(role).fill, "\(name) \(role.rawValue)")
            }
            // Shift while on is told from Shift at rest.
            XCTAssertNotEqual(variant.activeModifier.fill, variant.modifier.fill, name)
            XCTAssertGreaterThanOrEqual(variant.activeModifier.fill.contrast(against: variant.modifier.fill), 1.9, name)
        }
    }

    func testSystemGlassLeavesTheSystemsMaterialAlone() {
        for isDark in [false, true] {
            let glass = Theme.variant(.systemGlass, isDark: isDark)
            XCTAssertEqual(glass.surface, .flatGlass)
            XCTAssertFalse(glass.surface.isSculpted)
            XCTAssertNil(glass.tray, "no tint over the system's keyboard material")
            XCTAssertNil(glass.trayFill(opaque: false))
            XCTAssertNil(glass.trayFill(opaque: true))
            XCTAssertNil(glass.stroke)
            XCTAssertFalse(glass.accentsPlainReturn, "a plain Return is a plain key, as on the system keyboard")
            XCTAssertEqual(glass.alpha.fill, glass.modifier.fill, "one flat fill for every key")
            XCTAssertEqual(glass.space, glass.alpha)
            XCTAssertEqual(glass.delete, glass.modifier)
            XCTAssertEqual(glass.legendDesign, .system)
            XCTAssertFalse(glass.printsCapitals)
            XCTAssertEqual(glass.trayIsDark, isDark)
        }
        // It is the only one built that way: every other theme draws its caps once, as images.
        for theme in YapKeyboardThemeID.allCases where theme != .systemGlass {
            for isDark in [false, true] {
                let variant = Theme.variant(theme, isDark: isDark)
                XCTAssertTrue(variant.surface.isSculpted, theme.rawValue)
                XCTAssertNotNil(variant.tray, theme.rawValue)
            }
        }
    }

    func testEachThemeIsBuiltTheWayItIsDescribed() {
        func surface(_ theme: YapKeyboardThemeID) -> YapKeycapSurfaceStyle {
            XCTAssertEqual(Theme.variant(theme, isDark: false).surface, Theme.variant(theme, isDark: true).surface)
            return Theme.variant(theme, isDark: false).surface
        }
        // Cushions with a dish and a lip.
        XCTAssertEqual(surface(.porcelainSculpt), .sculptedBevel)
        XCTAssertEqual(surface(.atelierBraun), .sculptedBevel)
        XCTAssertEqual(surface(.matchaBotanical), .sculptedBevel)
        XCTAssertEqual(surface(.kyotoClay), .sculptedBevel)
        // Physical keycaps with walls.
        XCTAssertEqual(surface(.bramsOrange), .pbtDish)
        XCTAssertEqual(surface(.blank), .pbtDish)
        XCTAssertEqual(surface(.hhkbClassic), .pbtDish)
        // Flat caps with a line round them.
        for theme in [YapKeyboardThemeID.leicaNoctilux, .editorialPaper, .nordicSlate, .draftsmanMono, .graphiteBrass, .swissGrid] {
            XCTAssertEqual(surface(theme), .hairline, theme.rawValue)
            XCTAssertNotNil(Theme.variant(theme, isDark: false).stroke, theme.rawValue)
            XCTAssertNotNil(Theme.variant(theme, isDark: true).stroke, theme.rawValue)
        }
        XCTAssertEqual(Set(YapKeycapSurfaceStyle.allCases.filter(\.isSculpted)), [.sculptedBevel, .pbtDish, .hairline])

        // Blueprint alone is set in the monospaced face.
        for theme in YapKeyboardThemeID.allCases {
            XCTAssertEqual(
                Theme.variant(theme, isDark: true).legendDesign,
                theme == .draftsmanMono ? .monospaced : .system,
                theme.rawValue
            )
        }

        // Porcelain: white caps on a silver tray, a blue Return on every field.
        let porcelain = Theme.variant(.porcelainSculpt, isDark: false)
        XCTAssertGreaterThan(porcelain.alpha.fill.luminance, 0.9)
        XCTAssertGreaterThan(porcelain.action.fill.blue, porcelain.action.fill.red + 0.4)
        XCTAssertTrue(porcelain.accentsPlainReturn)
        XCTAssertGreaterThan(Theme.variant(.porcelainSculpt, isDark: true).action.fill.blue, 0.8)

        // The two-tone deck: the modifiers are a different color from the letters, and
        // darker in both appearances.
        for isDark in [false, true] {
            let topre = Theme.variant(.hhkbClassic, isDark: isDark)
            XCTAssertLessThan(topre.modifier.fill.luminance, topre.alpha.fill.luminance)
        }
        // Noctilux, Editorial Paper and Swiss Grid keep one accent in both appearances.
        XCTAssertEqual(Theme.variant(.leicaNoctilux, isDark: false).action.fill, YapThemeColor(0xE2001A))
        XCTAssertEqual(Theme.variant(.leicaNoctilux, isDark: true).action.fill, YapThemeColor(0xE2001A))
        XCTAssertEqual(Theme.variant(.editorialPaper, isDark: false).action.fill, YapThemeColor(0xFF6B2C), "Yap's caret orange")
        XCTAssertEqual(Theme.variant(.editorialPaper, isDark: true).action.fill, YapThemeColor(0xFF6B2C))
        XCTAssertEqual(Theme.variant(.swissGrid, isDark: false).action.fill, Theme.variant(.swissGrid, isDark: true).action.fill)
    }

    // MARK: - Auto, Light, Dark

    func testTheAppearanceIsAutomaticUntilItIsSet() {
        XCTAssertEqual(YapKeyboardThemeAppearance.allCases, [.automatic, .light, .dark])
        XCTAssertEqual(YapKeyboardThemeAppearance.defaultAppearance, .automatic)
        XCTAssertEqual(YapKeyboardThemeAppearance.allCases.map(\.shortTitle), ["Auto", "Light", "Dark"])
        XCTAssertEqual(YapKeyboardThemeAppearance.allCases.map(\.rawValue), ["automatic", "light", "dark"])
    }

    func testAutomaticFollowsTheFieldAndThenTheSystem() {
        let auto = YapKeyboardThemeAppearance.automatic
        // A field that says nothing: the system decides.
        XCTAssertFalse(auto.isDark(field: .default, fallbackIsDark: false))
        XCTAssertTrue(auto.isDark(field: .default, fallbackIsDark: true))
        // A field that asks: it wins over the system, as it does for the system keyboard.
        XCTAssertTrue(auto.isDark(field: .dark, fallbackIsDark: false))
        XCTAssertFalse(auto.isDark(field: .light, fallbackIsDark: true))
    }

    func testLightAndDarkHoldTheThemeWhateverTheFieldAndTheSystemSay() {
        for field in YapKeyboardAppearanceMode.allCases {
            for systemIsDark in [false, true] {
                XCTAssertFalse(YapKeyboardThemeAppearance.light.isDark(field: field, fallbackIsDark: systemIsDark))
                XCTAssertTrue(YapKeyboardThemeAppearance.dark.isDark(field: field, fallbackIsDark: systemIsDark))
            }
        }
    }

    func testTheVariantDrawnIsTheOneTheAppearanceResolvesTo() {
        for theme in YapKeyboardThemeID.allCases {
            let light = Theme.variant(theme, isDark: false)
            let dark = Theme.variant(theme, isDark: true)
            XCTAssertEqual(Theme.variant(theme, appearance: .automatic, fallbackIsDark: false), light)
            XCTAssertEqual(Theme.variant(theme, appearance: .automatic, fallbackIsDark: true), dark)
            XCTAssertEqual(Theme.variant(theme, appearance: .automatic, field: .dark, fallbackIsDark: false), dark)
            XCTAssertEqual(Theme.variant(theme, appearance: .automatic, field: .light, fallbackIsDark: true), light)
            XCTAssertEqual(Theme.variant(theme, appearance: .light, field: .dark, fallbackIsDark: true), light)
            XCTAssertEqual(Theme.variant(theme, appearance: .dark, field: .light, fallbackIsDark: false), dark)

            // The keyboard asks its runtime settings, which answer the same.
            var settings = YapKeyboardRuntimeSettings(themeID: theme)
            XCTAssertEqual(settings.themeVariant(field: .default, fallbackIsDark: true), dark)
            XCTAssertEqual(settings.themeVariant(field: .light, fallbackIsDark: true), light)
            settings.themeAppearance = .light
            XCTAssertEqual(settings.themeVariant(field: .dark, fallbackIsDark: true), light)
            settings.themeAppearance = .dark
            XCTAssertEqual(settings.themeVariant(field: .light, fallbackIsDark: false), dark)
        }
    }

    // MARK: - Saved and Read Back

    func testPreferencesSavedBeforeThemesReadAsSystemGlass() throws {
        let decoder = JSONDecoder()
        // Nothing at all.
        let empty = try decoder.decode(YapKeyboardPreferences.self, from: json("{}"))
        XCTAssertEqual(empty.themeID, .systemGlass)
        XCTAssertEqual(empty.themeAppearance, .automatic)
        XCTAssertEqual(empty, .default)

        // Every setting a build before themes saved, each one changed. All of it is kept,
        // and the theme is the default one.
        let build10 = #"""
        {"autoCapitalization":false,"autoCorrection":false,"checkSpelling":false,"predictiveTextBar":false,
         "enableCapsLock":false,"smartPunctuation":false,"periodShortcut":false,"adaptiveHitboxes":false,
         "keyboardClicks":false,"hapticFeedbackEnabled":false,"hapticKeyPress":false,"hapticModifiers":false,
         "hapticTrackpad":false,"keyPressCallouts":false,"spacebarTrackpad":false,"longPressAlternates":false,
         "slideChords":false,"defaultDeckMode":"abc","autoListenOnKeyboardOpen":false,"showToolbarExtras":false,
         "autoReturnToLetters":false,"dictionaryResetGeneration":3}
        """#
        let older = try decoder.decode(YapKeyboardPreferences.self, from: json(build10))
        XCTAssertEqual(older.themeID, .systemGlass)
        XCTAssertEqual(older.themeAppearance, .automatic)
        XCTAssertEqual(older.defaultDeckMode, .abc)
        XCTAssertFalse(older.autoCorrection)
        XCTAssertFalse(older.slideChords)
        XCTAssertEqual(older.dictionaryResetGeneration, 3)
        XCTAssertEqual(
            YapKeyboardRuntimeSettings(preferences: older).themeID, .systemGlass,
            "and so is the keyboard it reaches"
        )
    }

    func testAThemeThisBuildDoesNotKnowReadsAsSystemGlass() throws {
        let decoder = JSONDecoder()
        // A later build's theme, and a later build's appearance: each falls back by itself
        // and costs nothing else.
        let newer = try decoder.decode(
            YapKeyboardPreferences.self,
            from: json(#"{"themeID":"holographicNeon","themeAppearance":"sunset","autoCorrection":false}"#)
        )
        XCTAssertEqual(newer.themeID, .systemGlass)
        XCTAssertEqual(newer.themeAppearance, .automatic)
        XCTAssertFalse(newer.autoCorrection)

        let half = try decoder.decode(
            YapKeyboardPreferences.self, from: json(#"{"themeID":"blank","themeAppearance":"sunset"}"#)
        )
        XCTAssertEqual(half.themeID, .blank)
        XCTAssertEqual(half.themeAppearance, .automatic)

        // Values of the wrong kind.
        let odd = try decoder.decode(
            YapKeyboardPreferences.self, from: json(#"{"themeID":7,"themeAppearance":true,"keyboardClicks":false}"#)
        )
        XCTAssertEqual(odd.themeID, .systemGlass)
        XCTAssertEqual(odd.themeAppearance, .automatic)
        XCTAssertFalse(odd.keyboardClicks)
    }

    func testEveryThemeAndAppearanceRoundTrips() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for theme in YapKeyboardThemeID.allCases {
            for appearance in YapKeyboardThemeAppearance.allCases {
                var preferences = YapKeyboardPreferences.default
                preferences.themeID = theme
                preferences.themeAppearance = appearance
                let data = try encoder.encode(preferences)
                let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                XCTAssertEqual(object["themeID"] as? String, theme.rawValue)
                XCTAssertEqual(object["themeAppearance"] as? String, appearance.rawValue)
                XCTAssertEqual(try decoder.decode(YapKeyboardPreferences.self, from: data), preferences)

                let runtime = YapKeyboardRuntimeSettings(preferences: preferences)
                XCTAssertEqual(runtime.themeID, theme)
                XCTAssertEqual(runtime.themeAppearance, appearance)
            }
        }
    }

    func testTheThemeIsASettingLikeTheOthers() {
        var preferences = YapKeyboardPreferences.default
        XCTAssertTrue(preferences.isAtDefaults)
        preferences.themeID = .kyotoClay
        XCTAssertFalse(preferences.isAtDefaults)
        preferences.themeID = .systemGlass
        preferences.themeAppearance = .dark
        XCTAssertFalse(preferences.isAtDefaults)

        // "Reset Keyboard Settings" puts both back; "Reset Keyboard Dictionary" leaves them.
        preferences.themeID = .swissGrid
        XCTAssertEqual(preferences.resettingSettings().themeID, .systemGlass)
        XCTAssertEqual(preferences.resettingSettings().themeAppearance, .automatic)
        XCTAssertEqual(preferences.resettingDictionary().themeID, .swissGrid)
        XCTAssertEqual(preferences.resettingDictionary().themeAppearance, .dark)

        // A new theme reaches a keyboard that is up as a change of settings, and neither
        // moves the deck nor makes it forget what it learned.
        var next = preferences
        next.themeID = .blank
        let update = YapKeyboardPreferenceUpdate.resolve(from: preferences, to: next)
        XCTAssertEqual(update.settings.themeID, .blank)
        XCTAssertNil(update.switchesToABC)
        XCTAssertFalse(update.forgetsLearning)
        XCTAssertNotEqual(update.settings, YapKeyboardRuntimeSettings(preferences: preferences))
    }

    func testTheThemeIsSavedInTheSharedStoreForTheKeyboardToRead() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("yap-theme-tests-\(UUID().uuidString)", isDirectory: true)
        let suite = "com.yap-dictate.tests.themes.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: folder)
            defaults.removePersistentDomain(forName: suite)
        }
        // The app writes it.
        let app = YapSharedStore(customContainerURL: folder, customDefaults: defaults)
        XCTAssertEqual(app.loadKeyboardPreferences().themeID, .systemGlass)
        let saved = app.updateKeyboardPreferences {
            $0.themeID = .bramsOrange
            $0.themeAppearance = .dark
        }
        XCTAssertEqual(saved.themeID, .bramsOrange)

        // The keyboard, another process on the same container, reads it.
        let keyboard = YapSharedStore(customContainerURL: folder, customDefaults: defaults)
        let loaded = keyboard.loadKeyboardPreferences()
        XCTAssertEqual(loaded.themeID, .bramsOrange)
        XCTAssertEqual(loaded.themeAppearance, .dark)
        XCTAssertEqual(
            YapKeyboardRuntimeSettings(preferences: loaded).themeVariant(field: .light, fallbackIsDark: false),
            Theme.variant(.bramsOrange, isDark: true)
        )
    }

    // MARK: - Blank

    func testBlankPrintsNoLettersAndKeepsEverythingElse() {
        for isDark in [false, true] {
            let blank = Theme.variant(.blank, isDark: isDark)
            XCTAssertTrue(blank.hidesLetterLegends)
            // Every letter of the deck, in either case, and the accented ones a long press
            // can put on a keycap.
            for letter in "abcdefghijklmnopqrstuvwxyz" {
                XCTAssertFalse(blank.showsLegend(forCharacterLabel: String(letter)), String(letter))
                XCTAssertFalse(blank.showsLegend(forCharacterLabel: String(letter).uppercased()), String(letter))
            }
            XCTAssertFalse(blank.showsLegend(forCharacterLabel: "é"))

            // The 123 and #+= layers, and the bottom row's punctuation: all still printed,
            // so a number, a symbol or a password can be typed by looking.
            for legend in ["1", "2", "0", "-", "/", ":", ";", "(", ")", "$", "&", "@", "\"", ".", ",", "?", "!", "'",
                           "[", "]", "{", "}", "#", "%", "^", "*", "+", "=", "_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"] {
                XCTAssertTrue(blank.showsLegend(forCharacterLabel: legend), legend)
            }
            // And a key that types more than one character is not a letter key.
            XCTAssertTrue(blank.showsLegend(forCharacterLabel: ".com"))
            XCTAssertTrue(blank.showsLegend(forCharacterLabel: "ABC"))
        }
    }

    func testBlankMarksTheTwoHomeKeys() {
        for isDark in [false, true] {
            let blank = Theme.variant(.blank, isDark: isDark)
            XCTAssertEqual(blank.homingKeys, ["f", "j"])
            XCTAssertTrue(blank.isHomingKey(output: "f"))
            XCTAssertTrue(blank.isHomingKey(output: "j"))
            XCTAssertTrue(blank.isHomingKey(output: "F"), "whatever Shift is doing")
            XCTAssertTrue(blank.isHomingKey(output: "J"))
            for letter in "abcdeghiklmnopqrstuvwxyz" {
                XCTAssertFalse(blank.isHomingKey(output: String(letter)), String(letter))
            }
            XCTAssertFalse(blank.isHomingKey(output: nil))
            XCTAssertFalse(blank.isHomingKey(output: "4"))
        }
        // No other theme hides a letter or marks a key.
        for variant in everyVariant where variant.themeID != .blank {
            XCTAssertFalse(variant.hidesLetterLegends, variant.themeID.rawValue)
            XCTAssertTrue(variant.homingKeys.isEmpty, variant.themeID.rawValue)
            XCTAssertFalse(variant.isHomingKey(output: "f"), variant.themeID.rawValue)
            XCTAssertTrue(variant.showsLegend(forCharacterLabel: "a"), variant.themeID.rawValue)
            XCTAssertEqual(variant.functionLegendOpacity, 1, variant.themeID.rawValue)
        }
    }

    func testBlankWhispersItsFunctionKeysAndSpeaksUpForIncreaseContrast() {
        for isDark in [false, true] {
            let blank = Theme.variant(.blank, isDark: isDark)
            XCTAssertEqual(blank.functionLegendOpacity, 0.35)
            XCTAssertEqual(blank.functionLegendOpacity(increaseContrast: false), 0.35)
            XCTAssertEqual(blank.functionLegendOpacity(increaseContrast: true), 1)
            // Quiet in color too: nothing on the deck is an accent, Return included.
            XCTAssertFalse(blank.accentsPlainReturn)
            XCTAssertEqual(blank.space, blank.alpha, "Space is one more blank cap")
            XCTAssertFalse(blank.showsTopRowNumerals)
            XCTAssertFalse(blank.printsCapitals)
        }
        XCTAssertGreaterThan(Theme.variant(.blank, isDark: false).alpha.fill.luminance, 0.75, "chalk")
        XCTAssertLessThan(Theme.variant(.blank, isDark: true).alpha.fill.luminance, 0.03, "obsidian")
    }

    // MARK: - Analog Orange

    func testAnalogOrangeNumbersTheTopRowOneToZero() {
        let topRow = ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"]
        for isDark in [false, true] {
            let orange = Theme.variant(.bramsOrange, isDark: isDark)
            XCTAssertTrue(orange.showsTopRowNumerals)
            XCTAssertEqual(
                topRow.map { orange.cornerNumeral(forOutput: $0) },
                ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
            )
            // The same key with Shift on.
            XCTAssertEqual(orange.cornerNumeral(forOutput: "Q"), "1")
            XCTAssertEqual(orange.cornerNumeral(forOutput: "P"), "0")
            // No other key has one.
            for letter in "asdfghjklzxcvbnm" {
                XCTAssertNil(orange.cornerNumeral(forOutput: String(letter)), String(letter))
            }
            for other in ["1", ".", ",", " ", ".com", ""] {
                XCTAssertNil(orange.cornerNumeral(forOutput: other), other)
            }
            XCTAssertNil(orange.cornerNumeral(forOutput: nil))
        }
        XCTAssertEqual(Theme.topRowNumerals.count, 10)
        XCTAssertEqual(Set(Theme.topRowNumerals.values), Set(["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]))

        // No other theme prints them.
        for variant in everyVariant where variant.themeID != .bramsOrange {
            XCTAssertFalse(variant.showsTopRowNumerals, variant.themeID.rawValue)
            XCTAssertNil(variant.cornerNumeral(forOutput: "q"), variant.themeID.rawValue)
            XCTAssertFalse(variant.showsShiftLamp, variant.themeID.rawValue)
        }
    }

    func testAnalogOrangeIsOrangeOnSpaceAndDeleteAndDarkOnItsModifiers() {
        for isDark in [false, true] {
            let orange = Theme.variant(.bramsOrange, isDark: isDark)
            // Space and Delete are the same vermilion, and nothing like a letter cap.
            XCTAssertEqual(orange.space.fill, orange.delete.fill)
            XCTAssertNotEqual(orange.space.fill, orange.alpha.fill)
            XCTAssertNotEqual(orange.delete.fill, orange.modifier.fill)
            let vermilion = orange.space.fill
            XCTAssertGreaterThan(vermilion.red, 0.8)
            XCTAssertGreaterThan(vermilion.red, vermilion.green + 0.35)
            XCTAssertGreaterThan(vermilion.green, vermilion.blue + 0.15)
            XCTAssertEqual(orange.accent, vermilion)

            // Shift, 123 and Return are dark caps beside the letters, in a chassis darker still.
            XCTAssertLessThan(orange.modifier.fill.luminance, orange.alpha.fill.luminance)
            XCTAssertLessThan(orange.modifier.fill.luminance, 0.05)
            XCTAssertFalse(orange.accentsPlainReturn, "Return is a dark modifier, as on the reference")
            let tray = try? XCTUnwrap(orange.tray)
            XCTAssertLessThan(tray?.luminance ?? 1, orange.modifier.fill.luminance)
            XCTAssertTrue(orange.trayIsDark, "a black chassis in Light as well: the bar over it is drawn for dark")

            // Printed like a keycap: capitals, with a lamp on Shift.
            XCTAssertTrue(orange.printsCapitals)
            XCTAssertEqual(orange.printedLegend(for: "q"), "Q")
            XCTAssertEqual(orange.printedLegend(for: "Q"), "Q")
            XCTAssertEqual(orange.printedLegend(for: "."), ".")
            XCTAssertEqual(orange.printedLegend(for: ".com"), ".com")
            XCTAssertTrue(orange.showsShiftLamp)
            XCTAssertEqual(orange.surface, .pbtDish)
        }
        // Light is chalk letter caps; Dark is graphite ones.
        XCTAssertGreaterThan(Theme.variant(.bramsOrange, isDark: false).alpha.fill.luminance, 0.8)
        XCTAssertLessThan(Theme.variant(.bramsOrange, isDark: true).alpha.fill.luminance, 0.06)
        // A theme that does not print capitals leaves a letter as the layout gives it.
        XCTAssertEqual(Theme.variant(.porcelainSculpt, isDark: false).printedLegend(for: "q"), "q")
    }

    // MARK: - The Tray

    func testTheTrayIsOpaqueForReduceTransparencyAndIncreaseContrast() {
        for variant in everyVariant where variant.themeID != .systemGlass {
            let tray = try? XCTUnwrap(variant.tray)
            XCTAssertEqual(tray?.alpha, 1, variant.themeID.rawValue)
            // Over the system's material it is a breath short of opaque, and fully opaque
            // when the user has asked for less transparency or more contrast.
            XCTAssertEqual(variant.trayFill(opaque: true)?.alpha, 1, variant.themeID.rawValue)
            let tinted = variant.trayFill(opaque: false)
            XCTAssertEqual(tinted?.alpha ?? 0, 0.94, accuracy: 0.001, variant.themeID.rawValue)
            XCTAssertEqual(tinted?.opacity(1), tray, variant.themeID.rawValue)
        }
        // The tray decides how the bar over it is drawn, not the variant's name.
        for variant in everyVariant where variant.themeID != .systemGlass && variant.themeID != .bramsOrange {
            XCTAssertEqual(variant.trayIsDark, variant.isDark, variant.themeID.rawValue)
        }
    }

    // MARK: - Colors

    func testThemeColorsMixAndMeasure() {
        XCTAssertEqual(YapThemeColor(0xFF6B2C), YapThemeColor(red: 1, green: 107.0 / 255, blue: 44.0 / 255))
        XCTAssertEqual(YapThemeColor(0x000000), .black)
        XCTAssertEqual(YapThemeColor(0xFFFFFF), .white)
        XCTAssertEqual(YapThemeColor.white.luminance, 1, accuracy: 0.0001)
        XCTAssertEqual(YapThemeColor.black.luminance, 0, accuracy: 0.0001)
        XCTAssertEqual(YapThemeColor.white.contrast(against: .black), 21, accuracy: 0.001)
        XCTAssertEqual(YapThemeColor.black.contrast(against: .white), 21, accuracy: 0.001)
        XCTAssertEqual(YapThemeColor(0x777777).contrast(against: YapThemeColor(0x777777)), 1, accuracy: 0.0001)

        let grey = YapThemeColor(0x808080)
        XCTAssertEqual(grey.mixed(with: .white, 0), grey)
        XCTAssertEqual(grey.mixed(with: .white, 1), .white)
        XCTAssertEqual(grey.mixed(with: .white, 5), .white, "clamped")
        XCTAssertGreaterThan(grey.lightened(0.2).luminance, grey.luminance)
        XCTAssertLessThan(grey.darkened(0.2).luminance, grey.luminance)
        XCTAssertEqual(grey.opacity(0.5).alpha, 0.5)
        XCTAssertEqual(grey.opacity(0.5).mixed(with: .black, 0.5).alpha, 0.5, "mixing keeps the alpha")

        // A pressed cap moves toward its legend when no pressed color is given.
        let lightCap = YapKeycapFinish(0xF0F0F0, legend: 0x111111)
        XCTAssertLessThan(lightCap.pressedFill.luminance, lightCap.fill.luminance)
        let darkCap = YapKeycapFinish(0x202020, legend: 0xEEEEEE)
        XCTAssertGreaterThan(darkCap.pressedFill.luminance, darkCap.fill.luminance)
    }

    // MARK: - The Deck Draws It

    func testThePaletteIsResolvedForTheThemeAndItsAppearance() throws {
        let palette = code(try source("Shared/Keyboard/YapKeyboardSurfacePalette.swift"))
        XCTAssertTrue(palette.contains("theme: YapKeyboardThemeID = .systemGlass,"))
        XCTAssertTrue(palette.contains("themeAppearance: YapKeyboardThemeAppearance = .automatic"))
        XCTAssertTrue(palette.contains("let dark = themeAppearance.isDark(field: appearance, fallbackIsDark: fallbackIsDark)"))
        // System Glass is the palette the keyboard had before themes, untouched.
        XCTAssertTrue(palette.contains("guard theme != .systemGlass else { return system }"))
        // Accessibility: an opaque tray, a line round every cap and legends at full strength.
        XCTAssertTrue(palette.contains("variant.trayFill(opaque: accessibility.reduceTransparency || contrast)"))
        XCTAssertTrue(palette.contains("variant.functionLegendOpacity(increaseContrast: contrast)"))
        XCTAssertTrue(palette.contains("palette.keyStroke = variant.trayIsDark ? UIColor(white: 1, alpha: 0.7) : UIColor(white: 0, alpha: 0.7)"))
        // No themed plate is glass: a callout is a keycap of the theme's own.
        XCTAssertTrue(palette.contains("palette.usesGlassPlates = false"))

        // The deck hands the session's theme to it, both times it resolves one.
        let deck = code(try source("Shared/Keyboard/YapKeyDeckSurfaceView.swift"))
        XCTAssertEqual(count(of: "theme: session.settings.themeID,", in: deck), 2)
        XCTAssertEqual(count(of: "themeAppearance: session.settings.themeAppearance", in: deck), 2)
        XCTAssertTrue(deck.contains("onPaletteChange?(resolved)"))
        // And a change of settings, the theme among them, reaches the deck as a field change.
        let session = code(try source("Shared/Keyboard/YapKeyboardTypingSession.swift"))
        XCTAssertTrue(session.contains("onFieldChange?(false)"))

        // The tray is painted behind the bar, the voice keyboard and the keys alike.
        let surface = code(try source("Shared/Keyboard/YapKeyboardSurfaceController.swift"))
        XCTAssertTrue(surface.contains("deck.onPaletteChange = { [weak self] palette in self?.paintTray(palette) }"))
        XCTAssertTrue(surface.contains("view.backgroundColor = palette.trayFill ?? .clear"))

        // The SwiftUI bar and voice keyboard take their colors from the same theme.
        let view = code(try source("Shared/YapKeyboardView.swift"))
        XCTAssertTrue(view.contains("YapKeyboardPalette.resolve(themeVariant)"))
        XCTAssertTrue(view.contains("typing.settings.themeVariant(field: typing.field.appearance, fallbackIsDark: colorScheme == .dark)"))
        XCTAssertTrue(view.contains("themeVariant.trayIsDark ? .dark : .light"))
        // The voice-only keyboard's Space, Delete and Return wear the theme's own caps
        // where it sets them apart: Analog Orange's vermilion, Porcelain's cobalt.
        XCTAssertTrue(view.contains("spaceTone: variant.space == variant.alpha ? nil : YapKeycapTone(variant.space),"))
        XCTAssertTrue(view.contains("deleteTone: variant.delete == variant.modifier ? nil : YapKeycapTone(variant.delete),"))
        XCTAssertTrue(view.contains("returnTone: variant.accentsPlainReturn ? YapKeycapTone(variant.action) : nil,"))
        XCTAssertTrue(view.contains("palette: palette, tone: palette.spaceTone, insets: cellInsets,"))
        XCTAssertTrue(view.contains("tone: palette.deleteTone,"))
        XCTAssertTrue(view.contains("palette: palette, isFunction: true, tone: palette.returnTone, insets: cellInsets,"))
        // System Glass is the system's own look, as it was before there were themes.
        XCTAssertTrue(view.contains("guard variant.themeID != .systemGlass, let tray = variant.tray else {"))
    }

    func testASculptedKeyIsOneStretchedImageAndAPressSwapsIt() throws {
        let renderer = code(try source("Shared/Keyboard/YapKeycapRenderer.swift"))
        // The cap is still a layer that never animates.
        XCTAssertTrue(renderer.contains("final class YapStaticLayer: CALayer {"))
        XCTAssertTrue(renderer.contains("let cap = YapStaticLayer()"))
        // Its image comes from the cache and stretches by its middle.
        XCTAssertTrue(renderer.contains("cap.contents = slot.isPressed ? sculpted.pressed.image : sculpted.rest.image"))
        XCTAssertTrue(renderer.contains("cap.contentsCenter = sculpted.rest.center"))
        XCTAssertTrue(renderer.contains("cap.contentsScale = state.displayScale"))
        XCTAssertTrue(renderer.contains("YapKeycapSculptor.shared.image(for: spec)"))
        // A sculpted cap has no shadow, border or mask of its own for the compositor.
        let sculptedBranch = try XCTUnwrap(renderer.range(of: "if let sculpted {"))
        let flatBranch = try XCTUnwrap(renderer.range(of: "} else {\n            slot.image = nil"))
        let sculpted = String(renderer[sculptedBranch.upperBound..<flatBranch.lowerBound])
        XCTAssertTrue(sculpted.contains("cap.shadowOpacity = 0"))
        XCTAssertTrue(sculpted.contains("cap.shadowPath = nil"))
        XCTAssertTrue(sculpted.contains("cap.borderWidth = 0"))
        XCTAssertFalse(sculpted.contains("CGPath("))
        XCTAssertFalse(renderer.contains("shouldRasterize"))
        XCTAssertFalse(renderer.contains("masksToBounds = true"))
        XCTAssertFalse(renderer.contains("CAGradientLayer"))
        XCTAssertFalse(renderer.contains("CAShapeLayer"))

        // A press touches one layer: its contents on a themed deck, its fill on a flat one.
        let press = try XCTUnwrap(renderer.range(of: "func setPressed(_ pressed: Bool, keyID: YapKeyID) {"))
        let pressEnd = try XCTUnwrap(renderer[press.upperBound...].range(of: "\n    }\n"))
        let pressed = String(renderer[press.upperBound..<pressEnd.lowerBound])
        XCTAssertTrue(pressed.contains("slot.cap.contents = pressed ? (slot.pressedImage ?? image) : image"))
        XCTAssertTrue(pressed.contains("slot.cap.backgroundColor = (pressed ? slot.pressedFill : slot.fill).cgColor"))
        XCTAssertFalse(pressed.contains("YapKeycapSculptor"), "nothing is drawn or looked up on a press")
        XCTAssertFalse(pressed.contains("render("))

        // Blank's letters and marks, and Analog Orange's numerals, are the theme's to say.
        XCTAssertTrue(renderer.contains("if theme.showsLegend(forCharacterLabel: label) {"))
        XCTAssertTrue(renderer.contains("isHoming = theme.isHomingKey(output: key.output)"))
        XCTAssertTrue(renderer.contains("numeral = theme.cornerNumeral(forOutput: key.output)"))
        XCTAssertTrue(renderer.contains("label = theme.printedLegend(for: label)"))
        XCTAssertTrue(renderer.contains("opacity *= palette.functionLegendOpacity"))
        XCTAssertTrue(renderer.contains("showLamp(theme.showsShiftLamp && key.role == .shift, isLit: isShiftOn"))
    }

    func testKeycapImagesAreDrawnOnceAndKeptSmall() throws {
        let sculptor = code(try source("Shared/Keyboard/YapKeycapSculptor.swift"))
        // One image per kind of cap, pressed or not, whatever key asks for it.
        XCTAssertTrue(sculptor.contains("struct YapKeycapImageSpec: Hashable {"))
        for field in ["var style: YapKeycapSurfaceStyle", "var fill: YapThemeColor", "var isPressed: Bool", "var scale: CGFloat"] {
            XCTAssertTrue(sculptor.contains(field), field)
        }
        XCTAssertTrue(sculptor.contains("if let cached = images[spec] { return cached }"))
        XCTAssertTrue(sculptor.contains("images[spec] = drawn"))
        // Small: 13 pt of cap at each edge and 2 pt of stretch, plus room for the shadow.
        XCTAssertTrue(sculptor.contains("static let capInset: CGFloat = 13"))
        XCTAssertTrue(sculptor.contains("static let stretch: CGFloat = 2"))
        XCTAssertTrue(sculptor.contains("static let bleed = UIEdgeInsets(top: 1, left: 2, bottom: 4, right: 2)"))
        // The keyboard extension keeps few of them, and lets them go when memory is short.
        XCTAssertTrue(sculptor.contains("private let capacity = YapKeyboardHost.isAppExtension ? 28 : 640"))
        XCTAssertTrue(sculptor.contains("if images.count >= capacity { images.removeAll(keepingCapacity: true) }"))
        let renderer = code(try source("Shared/Keyboard/YapKeycapRenderer.swift"))
        XCTAssertTrue(renderer.contains("YapKeycapSculptor.shared.purge()"))
        // Drawn with Core Graphics and nothing heavier.
        for banned in ["import SwiftUI", "import CoreImage", "import Metal", "import SpriteKit", "CIFilter", "UIVisualEffectView", "UIGlassEffect"] {
            XCTAssertFalse(sculptor.contains(banned), banned)
        }
        XCTAssertEqual(
            sculptor.components(separatedBy: .newlines).filter { $0.hasPrefix("import ") },
            ["import UIKit", "import YapCore"]
        )
    }

    // MARK: - Settings

    func testThePickerIsInTheAppAndTheKeycapsAreInBoth() throws {
        let app = try sources(ofTarget: "Yap")
        let keyboard = try sources(ofTarget: "YapKeyboard")
        let widgets = try sources(ofTarget: "YapLiveActivity")
        let camera = try sources(ofTarget: "YapLockedCameraCapture")
        let tests = try sources(ofTarget: "YapCoreTests")

        // The picker is a page of the app. No extension compiles it.
        XCTAssertTrue(app.contains("KeyboardThemePickerView.swift"))
        for (name, target) in [("YapKeyboard", keyboard), ("YapLiveActivity", widgets), ("YapLockedCameraCapture", camera)] {
            XCTAssertFalse(target.contains("KeyboardThemePickerView.swift"), name)
        }
        // The keycap images are the keyboard's, and the app's for the sandbox and the picker.
        XCTAssertTrue(app.contains("YapKeycapSculptor.swift"))
        XCTAssertTrue(keyboard.contains("YapKeycapSculptor.swift"))
        XCTAssertFalse(widgets.contains("YapKeycapSculptor.swift"))
        XCTAssertFalse(camera.contains("YapKeycapSculptor.swift"))
        XCTAssertTrue(tests.contains("YapKeyboardThemeTests.swift"))

        let project = try source("Yap.xcodeproj/project.pbxproj")
        XCTAssertEqual(count(of: "/* KeyboardThemePickerView.swift in Sources */,", in: project), 1)
        XCTAssertEqual(count(of: "/* YapKeycapSculptor.swift in Sources */,", in: project), 2)
        XCTAssertEqual(count(of: "/* YapKeyboardThemeTests.swift in Sources */,", in: project), 1)
        XCTAssertTrue(project.contains("path = \"Yap/Views/KeyboardThemePickerView.swift\";"))
        XCTAssertTrue(project.contains("path = \"Shared/Keyboard/YapKeycapSculptor.swift\";"))
        // The hosted keyboard tests compile the keyboard's sources by name, and put the
        // real controller in a theme: its tray, and every key drawn from a few images.
        XCTAssertTrue(try source("YapKeyboardTests/run-on-simulator.sh").contains("  Shared/Keyboard/YapKeycapSculptor.swift\n"))
        let hosted = code(try source("YapKeyboardTests/YapKeyboardHostedLayoutTests.swift"))
        XCTAssertTrue(hosted.contains("func testAThemedKeyboardPaintsItsTrayAndDrawsEveryKeyFromAFewImages() throws {"))
        XCTAssertTrue(hosted.contains("func testChangingTheThemeWhileUpRedrawsTheKeysAndTheTray() throws {"))
    }

    func testSettingsOpensThePickerAndThePickerSavesAtOnce() throws {
        // A "Theme" row in Settings → Keyboard, with the theme's name and a chip of its colors.
        let settings = code(try source("Yap/Views/KeyboardSettingsView.swift"))
        XCTAssertTrue(settings.contains("NavigationLink(value: YapSettingsRoute.keyboardThemes) {"))
        XCTAssertTrue(settings.contains("Text(prefs.themeID.displayName)"))
        XCTAssertTrue(settings.contains("KeyboardThemeChip(variant: YapKeyboardTheme.variant("))
        XCTAssertTrue(settings.contains(".accessibilityIdentifier(\"keyboard_theme_row\")"))
        let bridge = code(try source("Yap/Services/YapDictationBridge.swift"))
        XCTAssertTrue(bridge.contains("case keyboardThemes = \"keyboard-themes\""))
        XCTAssertTrue(bridge.contains("case .keyboardSandbox, .keyboardThemes: return [.keyboard, self]"))
        let hub = code(try source("Yap/Views/SettingsTabView.swift"))
        XCTAssertTrue(hub.contains("case .keyboardThemes:\n            KeyboardThemePickerView()"))

        let picker = code(try source("Yap/Views/KeyboardThemePickerView.swift"))
        // Auto | Light | Dark, saved like any other keyboard setting.
        XCTAssertTrue(picker.contains("Picker(\"Appearance\", selection: model.keyboardBinding(\\.themeAppearance)) {"))
        XCTAssertTrue(picker.contains("ForEach(YapKeyboardThemeAppearance.allCases) { appearance in"))
        XCTAssertTrue(picker.contains(".pickerStyle(.segmented)"))
        // Every theme, two to a row.
        XCTAssertTrue(picker.contains("ForEach(YapKeyboardThemeID.allCases) { theme in"))
        XCTAssertEqual(count(of: "GridItem(.flexible(), spacing: 12)", in: picker), 2)
        // A tap saves to the shared store through the model, which tells the keyboard.
        XCTAssertTrue(picker.contains("model.updateKeyboardPreferences { $0.themeID = theme }"))
        XCTAssertTrue(bridge.contains("store.saveKeyboardPreferences(next)"))
        // The preview and the swatches are the keyboard's own renderer and palette.
        XCTAssertTrue(picker.contains("private let renderer = YapKeycapRenderer()"))
        XCTAssertTrue(picker.contains("YapKeyboardSurfacePalette.resolve("))
        XCTAssertTrue(picker.contains("renderer.render(snapshot, state: YapKeycapRenderState("))
        XCTAssertTrue(picker.contains("KeyboardThemeDeck(theme: prefs.themeID, isDark: showsDark, style: .keyboard)"))
        XCTAssertTrue(picker.contains("KeyboardThemeDeck(theme: theme, isDark: showsDark, style: .swatch)"))
        // The swatch shows the home keys (Blank's marks) and the top row (the numerals).
        XCTAssertTrue(picker.contains("letters(\"qwerty\", in: 0, from: 0)"))
        XCTAssertTrue(picker.contains("letters(\"fghj\", in: 1, from: 1)"))

        // The sandbox paints the theme's tray, and takes a new theme as its switches do.
        let sandbox = code(try source("Yap/Views/KeyboardSandboxView.swift"))
        XCTAssertTrue(sandbox.contains("sandbox.session.settings.themeVariant(field: sandbox.appearance, fallbackIsDark: colorScheme == .dark)"))
        XCTAssertTrue(sandbox.contains(".onChange(of: model.keyboardPreferences) { _, preferences in"))
    }
}
