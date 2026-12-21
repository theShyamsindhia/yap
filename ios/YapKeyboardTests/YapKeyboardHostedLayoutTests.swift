import SwiftUI
import UIKit
import XCTest
import YapCore

/// Yap Keyboard's real controller, laid out the way the keyboard's host lays it out.
///
/// What the host does was read off the running extension on iOS 27.3: it puts the
/// controller's input view in a plain view, gives it that view's bounds as its frame and
/// a width-and-height autoresizing mask, and adds no constraint of its own. The keyboard
/// asks for its height with one constraint just under required, and the host sizes itself
/// to that.
///
/// A text view that returns the controller as its `inputViewController` does not do the
/// same. That host pins the input view with constraints, so a root with no width of its
/// own is still given one, which is how Build 9's keyboard looked right in an app and was
/// zero wide in the extension. `KeyboardHost` below stands in for the real one.
///
/// These run on a simulator: `run-on-simulator.sh`, next to this file, compiles them
/// with the keyboard's sources and runs them. They cannot be in the YapCore package's
/// tests, which run on the Mac and have no UIKit.
///
/// Every keyboard here is made on a store of the test's own. A process started on a
/// simulator is handed the simulator's real App Group when it asks for one, entitled or
/// not, so Yap's shared store in this process is the one the Yap installed there keeps
/// its settings in. Nothing in this file names it, and the script checks that those
/// settings are what they were once the tests have run.
///
/// What still leaves the process is the Darwin notification a save posts. It is how the
/// keyboard hears of a change, and the same for every process on the simulator: a Yap
/// that is running reads its own settings again and finds them as they were.
@MainActor
final class YapKeyboardHostedLayoutTests: XCTestCase {
    /// The widths the keyboard is given on an iPhone 16 Pro and an iPhone 18 Pro.
    private static let widths: [CGFloat] = [390, 393, 402]

    /// The keyboard's store for one test: a folder and defaults nothing else uses.
    private var store: YapSharedStore!
    private var storeFolder: URL!
    private var defaultsSuite: String!

    override func setUp() async throws {
        try await super.setUp()
        let id = UUID().uuidString
        // The script names a folder that goes when the run ends, however it ends.
        let parent = ProcessInfo.processInfo.environment["YAP_KEYBOARD_TESTS_STORES"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
        let folder = parent.appendingPathComponent("yap-keyboard-hosted-store-\(id)", isDirectory: true)
        let suite = "com.yap-dictate.ios.keyboard-tests.\(id)"
        storeFolder = folder
        defaultsSuite = suite
        store = YapSharedStore(
            customContainerURL: folder,
            customDefaults: try XCTUnwrap(UserDefaults(suiteName: suite))
        )
        XCTAssertFalse(store.isUsingAppGroupContainer)
        XCTAssertEqual(store.containerURL, folder)
    }

    override func tearDown() async throws {
        store = nil
        if let defaultsSuite {
            UserDefaults.standard.removePersistentDomain(forName: defaultsSuite)
        }
        if let storeFolder {
            try? FileManager.default.removeItem(at: storeFolder)
        }
        try await super.tearDown()
    }

    // MARK: - The Host

    /// The keyboard's host, as far as layout goes: a frame and a mask, and the height the
    /// keyboard asks for.
    @MainActor
    private final class KeyboardHost {
        let controller: KeyboardViewController
        let container = UIView(frame: .zero)
        let root: UIView

        /// - Parameters:
        ///   - store: the store the keyboard is made on.
        ///   - laidOutByConstraintsAlone: Build 9's root, for the control at the end of
        ///     this file.
        init(store: YapSharedStore, laidOutByConstraintsAlone: Bool = false) {
            controller = KeyboardViewController(store: store)
            // `loadView` and `viewDidLoad` run here, with no width to be had yet.
            root = controller.view
            if laidOutByConstraintsAlone {
                root.translatesAutoresizingMaskIntoConstraints = false
            }
            container.addSubview(root)
            root.frame = container.bounds
            root.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.layoutIfNeeded()
        }

        /// The one constraint the keyboard sizes itself with.
        var heightConstraints: [NSLayoutConstraint] {
            root.constraints.filter {
                $0.firstItem === root && $0.firstAttribute == .height && $0.secondItem == nil
                    && $0.relation == .equal && $0.priority == UILayoutPriority(999)
            }
        }

        var askedHeight: CGFloat {
            heightConstraints.first?.constant ?? 0
        }

        /// Gives the keyboard `width` and the height it asks for. Twice: the keyboard
        /// works its height out from the width it finds itself at, so it may ask again.
        func layOut(width: CGFloat) {
            for _ in 0..<2 {
                container.frame = CGRect(x: 0, y: 0, width: width, height: askedHeight)
                container.setNeedsLayout()
                container.layoutIfNeeded()
            }
        }

        var surface: YapKeyboardSurfaceController? {
            controller.children.compactMap { $0 as? YapKeyboardSurfaceController }.first
        }

        /// The SwiftUI bar and voice keyboard.
        var chrome: UIView? {
            surface?.children.first?.view
        }
    }

    /// A keyboard on this test's store, in a host that has not laid it out yet.
    private func makeHost(laidOutByConstraintsAlone: Bool = false) -> KeyboardHost {
        KeyboardHost(store: store, laidOutByConstraintsAlone: laidOutByConstraintsAlone)
    }

    /// Settings → Keyboard, as Yap would save it: into this test's store.
    private func save(_ mode: YapKeyboardDeckMode) {
        var preferences = YapKeyboardPreferences.default
        preferences.defaultDeckMode = mode
        XCTAssertTrue(store.saveKeyboardPreferences(preferences))
    }

    /// Lets the main queue run until `condition` holds, for at most two seconds.
    private func wait(until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(2)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    /// The root, the surface and its three layers are all the host's size.
    private func assertFillsHost(
        _ host: KeyboardHost, width: CGFloat, height: CGFloat,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let size = CGSize(width: width, height: height)
        let bounds = CGRect(origin: .zero, size: size)
        XCTAssertEqual(host.root.frame, bounds, "root", file: file, line: line)
        let surface = try XCTUnwrap(host.surface, file: file, line: line)
        XCTAssertEqual(surface.view.frame, bounds, "surface", file: file, line: line)
        XCTAssertEqual(try XCTUnwrap(host.chrome, file: file, line: line).frame, bounds, "chrome", file: file, line: line)
        XCTAssertEqual(surface.deck.frame, bounds, "deck", file: file, line: line)
        XCTAssertEqual(surface.overlay.frame, bounds, "overlay", file: file, line: line)
    }

    /// The letters are laid out for the deck's whole width and every one has a keycap.
    private func assertShowsEveryKey(
        _ deck: YapKeyDeckSurfaceView, width: CGFloat,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertFalse(deck.isHidden, file: file, line: line)
        let snapshot = deck.snapshot
        XCTAssertFalse(snapshot.isCollapsed, file: file, line: line)
        XCTAssertEqual(snapshot.size, deck.bounds.size, file: file, line: line)
        XCTAssertEqual(snapshot.rows.map(\.count), [10, 9, 9, 5], file: file, line: line)
        for letter in "qwertyuiopasdfghjklzxcvbnm" {
            XCTAssertNotNil(snapshot.key(typing: String(letter)), "\(letter)", file: file, line: line)
        }
        // Edge to edge: the first key is touched from the left side, the last to the right.
        XCTAssertEqual(snapshot.keys.map(\.hitFrame.minX).min(), 0, file: file, line: line)
        XCTAssertEqual(snapshot.keys.map(\.hitFrame.maxX).max() ?? 0, width, accuracy: 0.01, file: file, line: line)
        for key in snapshot.keys {
            XCTAssertTrue(deck.bounds.contains(key.visualFrame), "\(key.id)", file: file, line: line)
        }
        // Drawn, not only measured: a keycap on screen for each of them.
        let caps = (deck.layer.sublayers?.first?.sublayers ?? []).filter {
            !$0.isHidden && $0.frame.width > 1 && deck.bounds.intersects($0.frame)
        }
        XCTAssertGreaterThanOrEqual(caps.count, snapshot.keys.count, file: file, line: line)
        XCTAssertEqual(deck.accessibilityElements?.count, snapshot.keys.count, file: file, line: line)
    }

    // MARK: - The Root

    func testTheRootIsTheOneInputViewAndTakesItsWidthFromTheHost() throws {
        save(.voice)
        let host = makeHost()
        XCTAssertTrue(host.root is YapAudibleInputView)
        XCTAssertTrue(host.controller.inputView === host.root)
        // The host says how wide the keyboard is through the root's frame, and Auto
        // Layout only reads a frame with this on.
        XCTAssertTrue(host.root.translatesAutoresizingMaskIntoConstraints)
        XCTAssertTrue((host.root as? UIInputView)?.allowsSelfSizing == true)
        // One height of the keyboard's own, just under required.
        XCTAssertEqual(host.heightConstraints.count, 1)
        XCTAssertEqual(host.askedHeight, YapKeyboardMetrics.voiceDeckHeight)
    }

    func testTheKeyboardReadsAndWritesTheStoreItIsMadeOn() throws {
        save(.abc)
        // Saved where the test said, and nowhere under an App Group.
        let saved = storeFolder.appendingPathComponent("\(YapSharedStore.keyboardPreferencesKey).json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: saved.path))
        XCTAssertFalse(saved.path.contains("/AppGroup/"))

        // The keyboard opens on what that store says, here and on a second store that
        // says otherwise: neither is the one the process would be given by default.
        XCTAssertFalse(try XCTUnwrap(makeHost().surface).deck.isHidden)
        let otherFolder = storeFolder.appendingPathComponent("other", isDirectory: true)
        let other = YapSharedStore(customContainerURL: otherFolder, customDefaults: UserDefaults(suiteName: defaultsSuite))
        var voice = YapKeyboardPreferences.default
        voice.defaultDeckMode = .voice
        XCTAssertTrue(other.saveKeyboardPreferences(voice))
        let host = KeyboardHost(store: other)
        XCTAssertTrue(try XCTUnwrap(host.surface).deck.isHidden)
        XCTAssertEqual(host.askedHeight, YapKeyboardMetrics.voiceDeckHeight)
    }

    // MARK: - Voice-Only

    func testTheVoiceKeyboardFillsTheHostFromNoWidthAtAll() throws {
        save(.voice)
        let host = makeHost()
        // Before the host has laid it out there is no width, and that is not kept.
        XCTAssertEqual(host.root.frame.width, 0)
        XCTAssertEqual(host.askedHeight, YapKeyboardMetrics.voiceDeckHeight)

        for width in Self.widths {
            host.layOut(width: width)
            try assertFillsHost(host, width: width, height: YapKeyboardMetrics.voiceDeckHeight)
            XCTAssertTrue(try XCTUnwrap(host.surface).deck.isHidden)
        }
        // And narrower again: nothing is left at an earlier size.
        host.layOut(width: 320)
        try assertFillsHost(host, width: 320, height: YapKeyboardMetrics.voiceDeckHeight)
    }

    // MARK: - Native Keyboard

    func testNativeKeyboardHasEveryKeyOnceTheHostGivesItsWidth() throws {
        save(.abc)
        let host = makeHost()
        let deck = try XCTUnwrap(host.surface).deck
        // Chosen in Settings, so the letters are what the keyboard opens on.
        XCTAssertFalse(deck.isHidden)
        // With no width there is nothing to lay out: this is all Build 9 ever reached.
        XCTAssertTrue(deck.snapshot.isCollapsed)
        XCTAssertTrue(deck.snapshot.keys.isEmpty)

        for width in Self.widths {
            host.layOut(width: width)
            let height = YapKeyLayoutEngine.preferredHeight(availableWidth: width, isCompactLandscape: false)
            XCTAssertEqual(host.askedHeight, height, "\(width)")
            try assertFillsHost(host, width: width, height: height)
            assertShowsEveryKey(deck, width: width)
        }
    }

    func testSwitchingModeWhileUpChangesTheKeysAndTheHeight() throws {
        save(.voice)
        let host = makeHost()
        let width: CGFloat = 402
        host.layOut(width: width)
        let deck = try XCTUnwrap(host.surface).deck
        XCTAssertTrue(deck.isHidden)

        // Native Keyboard is chosen in Yap while this keyboard is up.
        let letters = YapKeyLayoutEngine.preferredHeight(availableWidth: width, isCompactLandscape: false)
        save(.abc)
        wait { !deck.isHidden && host.askedHeight == letters }
        XCTAssertEqual(host.askedHeight, letters)
        host.layOut(width: width)
        try assertFillsHost(host, width: width, height: letters)
        assertShowsEveryKey(deck, width: width)

        // And back.
        save(.voice)
        wait { deck.isHidden && host.askedHeight == YapKeyboardMetrics.voiceDeckHeight }
        XCTAssertTrue(deck.isHidden)
        host.layOut(width: width)
        try assertFillsHost(host, width: width, height: YapKeyboardMetrics.voiceDeckHeight)
    }

    // MARK: - Themes

    /// Settings → Keyboard → Theme, as Yap would save it: into this test's store.
    private func save(theme: YapKeyboardThemeID, appearance: YapKeyboardThemeAppearance) {
        var preferences = YapKeyboardPreferences.default
        preferences.defaultDeckMode = .abc
        preferences.themeID = theme
        preferences.themeAppearance = appearance
        XCTAssertTrue(store.saveKeyboardPreferences(preferences))
    }

    /// The keycap layers that are on screen: the first container the deck draws into.
    private func keycaps(of deck: YapKeyDeckSurfaceView) -> [CALayer] {
        (deck.layer.sublayers?.first?.sublayers ?? []).filter { !$0.isHidden }
    }

    /// How many different images those keycaps show between them.
    private func imageCount(_ caps: [CALayer]) -> Int {
        Set(caps.compactMap { $0.contents.map { ObjectIdentifier($0 as AnyObject) } }).count
    }

    /// The real controller, as the extension makes it, wearing a theme: the tray is painted
    /// behind all three layers, and every key is one of a handful of images drawn once.
    func testAThemedKeyboardPaintsItsTrayAndDrawsEveryKeyFromAFewImages() throws {
        YapKeycapSculptor.shared.purge()
        save(theme: .bramsOrange, appearance: .dark)
        let host = makeHost()
        let width: CGFloat = 402
        host.layOut(width: width)
        let surface = try XCTUnwrap(host.surface)
        let deck = surface.deck
        assertShowsEveryKey(deck, width: width)

        let variant = YapKeyboardTheme.variant(.bramsOrange, isDark: true)
        XCTAssertEqual(deck.palette.theme, variant)
        XCTAssertEqual(deck.palette.surfaceStyle, .pbtDish)
        XCTAssertTrue(deck.palette.isDark)
        // The tray: the theme's own, over the system's keyboard material.
        let tray = YapThemeColor(try XCTUnwrap(surface.view.backgroundColor))
        let wanted = try XCTUnwrap(variant.tray)
        XCTAssertEqual(tray.red, wanted.red, accuracy: 0.004)
        XCTAssertEqual(tray.green, wanted.green, accuracy: 0.004)
        XCTAssertEqual(tray.blue, wanted.blue, accuracy: 0.004)
        XCTAssertGreaterThanOrEqual(tray.alpha, 0.93)

        // One layer a key, showing an image stretched by its middle: no fill, border,
        // shadow or mask of its own for the compositor to work out.
        let caps = keycaps(of: deck)
        XCTAssertEqual(caps.count, deck.snapshot.keys.filter { $0.role != .blank }.count)
        for cap in caps {
            XCTAssertNotNil(cap.contents)
            XCTAssertNil(cap.backgroundColor)
            XCTAssertNil(cap.shadowPath)
            XCTAssertEqual(cap.shadowOpacity, 0)
            XCTAssertEqual(cap.borderWidth, 0)
            XCTAssertNil(cap.mask)
            XCTAssertFalse(cap.shouldRasterize)
            XCTAssertGreaterThan(cap.contentsCenter.width, 0)
            XCTAssertLessThan(cap.contentsCenter.width, 0.2)
        }
        // Letters, modifiers, the vermilion of Space and Delete, and Shift while it is
        // armed for the first capital: thirty-odd keys, at most five images.
        let shown = imageCount(caps)
        XCTAssertGreaterThanOrEqual(shown, 3)
        XCTAssertLessThanOrEqual(shown, 5)
        // Held with them, drawn as the theme went up and not yet on any key: each one's
        // pressed twin, Shift at rest, and the microphone while it is live. Nothing else.
        let reachable = YapKeycapRenderer.reachableCapSpecs(
            palette: deck.palette, displayScale: max(deck.traitCollection.displayScale, 1)
        )
        XCTAssertEqual(YapKeycapSculptor.shared.count, reachable.count)
        XCTAssertLessThanOrEqual(reachable.count, 10)
        let image = try XCTUnwrap(caps.first?.contents.map { $0 as! CGImage })
        XCTAssertLessThanOrEqual(image.width * image.height * 4, 48 * 1024, "one keycap image is under 48 KB")

        // Laid out again at another width, nothing new is drawn: the same images stretch.
        let drawn = YapKeycapSculptor.shared.count
        host.layOut(width: 390)
        host.layOut(width: 402)
        XCTAssertEqual(YapKeycapSculptor.shared.count, drawn)
        XCTAssertEqual(imageCount(keycaps(of: deck)), shown)
    }

    func testChangingTheThemeWhileUpRedrawsTheKeysAndTheTray() throws {
        save(theme: .porcelainSculpt, appearance: .light)
        let host = makeHost()
        let width: CGFloat = 402
        host.layOut(width: width)
        let surface = try XCTUnwrap(host.surface)
        let deck = surface.deck
        XCTAssertEqual(deck.palette.theme, YapKeyboardTheme.variant(.porcelainSculpt, isDark: false))
        XCTAssertEqual(deck.palette.surfaceStyle, .sculptedBevel)
        XCTAssertNotNil(surface.view.backgroundColor)
        let height = host.askedHeight

        // Held to Dark in Yap while this keyboard is up.
        save(theme: .porcelainSculpt, appearance: .dark)
        wait { deck.palette.isDark }
        XCTAssertEqual(deck.palette.theme, YapKeyboardTheme.variant(.porcelainSculpt, isDark: true))
        XCTAssertLessThan(YapThemeColor(try XCTUnwrap(surface.view.backgroundColor)).luminance, 0.02)

        // Blank: the letters lose their legends, and nothing about the layout moves.
        save(theme: .blank, appearance: .dark)
        wait { deck.palette.theme.themeID == .blank }
        XCTAssertTrue(deck.palette.theme.hidesLetterLegends)
        // The symbols on its function keys are whispered, and no fainter than can be read.
        XCTAssertEqual(
            Double(deck.palette.functionLegendOpacity),
            YapKeyboardTheme.variant(.blank, isDark: true).functionLegendOpacity, accuracy: 0.001
        )
        XCTAssertLessThan(deck.palette.functionLegendOpacity, 1)
        XCTAssertGreaterThan(deck.palette.functionLegendOpacity, 0.5)
        XCTAssertEqual(host.askedHeight, height)
        assertShowsEveryKey(deck, width: width)

        // Back to System Glass: flat fills on the system's own material, and no tray.
        save(theme: .systemGlass, appearance: .automatic)
        wait { deck.palette.theme.themeID == .systemGlass }
        XCTAssertEqual(deck.palette.surfaceStyle, .flatGlass)
        XCTAssertEqual(surface.view.backgroundColor, .clear)
        for cap in keycaps(of: deck) {
            XCTAssertNil(cap.contents)
            XCTAssertNotNil(cap.backgroundColor)
        }
        XCTAssertEqual(host.askedHeight, height)
    }

    // MARK: - Nothing Drawn While Typing

    /// A palette for `theme` as the extension resolves one, over the system's material.
    private func palette(
        _ theme: YapKeyboardThemeID, isDark: Bool, increaseContrast: Bool = false
    ) -> YapKeyboardSurfacePalette {
        YapKeyboardSurfacePalette.resolve(
            appearance: isDark ? .dark : .light,
            fallbackIsDark: isDark,
            overSystemBackdrop: true,
            accessibility: YapKeyboardAccessibility(increaseContrast: increaseContrast),
            theme: theme
        )
    }

    /// The letters, numbers and symbols of a 402 pt keyboard with a Mic key, and the
    /// letters again for a field whose Return is Go.
    private func layouts() -> [YapKeyLayoutSnapshot] {
        var all = [YapKeyboardLayer.letters, .numbers, .symbols].map {
            YapKeyLayoutEngine.layout(YapKeyLayoutRequest(availableWidth: 402, layer: $0, showsGlobe: true, showsMic: true))
        }
        all.append(YapKeyLayoutEngine.layout(
            YapKeyLayoutRequest(availableWidth: 402, layer: .letters, returnKeyType: .go, showsMic: true)
        ))
        return all
    }

    private func state(
        _ palette: YapKeyboardSurfacePalette, shift: YapShiftState = .off, isShiftHeld: Bool = false,
        voice: YapKeyboardVoicePhase = .ready
    ) -> YapKeycapRenderState {
        YapKeycapRenderState(
            palette: palette, shiftState: shift, isShiftHeld: isShiftHeld,
            isUppercase: isShiftHeld || shift.isUppercase, pressed: [], displayScale: 3, voicePhase: voice
        )
    }

    /// The keycap layer a renderer draws `role` on, in a snapshot it has just rendered.
    private func cap(of role: YapKeyRole, in snapshot: YapKeyLayoutSnapshot, _ renderer: YapKeycapRenderer) throws -> CALayer {
        let keys = snapshot.keys.filter { $0.role != .blank }
        let index = try XCTUnwrap(keys.firstIndex { $0.role == role })
        return try XCTUnwrap(renderer.capsContainer.sublayers)[index]
    }

    /// Everything a keyboard does to its keys between coming up and going away: every
    /// state of Shift, held and not, on every layer; every voice phase; a named Return;
    /// and a finger on every key.
    private func typeEverything(
        on renderer: YapKeycapRenderer, palette: YapKeyboardSurfacePalette, layouts: [YapKeyLayoutSnapshot]
    ) {
        let phases: [YapKeyboardVoicePhase] = [
            .ready, .connecting, .listening(hold: false), .listening(hold: true), .processing,
            .needsWake, .needsFullAccess
        ]
        for snapshot in layouts {
            for shift in YapShiftState.allCases {
                for isHeld in [false, true] {
                    renderer.render(snapshot, state: state(palette, shift: shift, isShiftHeld: isHeld))
                    for key in snapshot.keys {
                        renderer.setPressed(true, keyID: key.id)
                        renderer.setPressed(false, keyID: key.id)
                    }
                }
            }
            for phase in phases {
                renderer.render(snapshot, state: state(palette, voice: phase))
                for key in snapshot.keys where key.role == .mic {
                    renderer.setPressed(true, keyID: key.id)
                    renderer.setPressed(false, keyID: key.id)
                }
            }
        }
    }

    /// Round 1 of the review: Shift's white cap was drawn the first time Shift was tapped,
    /// between two keystrokes. Now a theme's caps are all drawn when it is first put up,
    /// and nothing a key can turn into is left to draw afterwards.
    func testOnceAThemeIsUpShiftAndEveryOtherKeyDrawNothingNew() throws {
        let sculptor = YapKeycapSculptor.shared
        let layouts = layouts()
        let letters = layouts[0]
        for theme in YapKeyboardThemeID.allCases where theme != .systemGlass {
            for isDark in [false, true] {
                for increaseContrast in [false, true] {
                    let name = "\(theme.rawValue) \(isDark ? "dark" : "light")\(increaseContrast ? " increased" : "")"
                    let palette = palette(theme, isDark: isDark, increaseContrast: increaseContrast)
                    XCTAssertTrue(palette.surfaceStyle.isSculpted, name)
                    sculptor.purge()
                    XCTAssertEqual(sculptor.count, 0)

                    // The keyboard comes up: letters, Shift off, a plain Return, a cold Mic.
                    let renderer = YapKeycapRenderer()
                    renderer.render(letters, state: state(palette))
                    let caps = sculptor.drawCount
                    let symbols = renderer.symbolDrawCount
                    let held = sculptor.count
                    // Seven kinds of cap at the outside, each at rest and pressed.
                    XCTAssertEqual(held, renderer.warmedCaps.count, name)
                    XCTAssertGreaterThanOrEqual(held, 6, name)
                    XCTAssertLessThanOrEqual(held, 14, name)
                    XCTAssertEqual(Set(renderer.warmedCaps).count, held, "\(name): no image twice")
                    let atRest = try XCTUnwrap(cap(of: .shift, in: letters, renderer).contents) as AnyObject

                    // Shift is tapped: its cap is another image, and it was already there.
                    renderer.render(letters, state: state(palette, shift: .manualOnce))
                    let on = try XCTUnwrap(cap(of: .shift, in: letters, renderer).contents) as AnyObject
                    XCTAssertFalse(on === atRest, "\(name): Shift while on wears a cap of its own")
                    XCTAssertEqual(sculptor.drawCount, caps, "\(name): the first Shift drew a cap")
                    XCTAssertEqual(renderer.symbolDrawCount, symbols, "\(name): the first Shift drew a symbol")
                    // Twice for Caps Lock, and off again.
                    renderer.render(letters, state: state(palette, shift: .capsLock))
                    let locked = try XCTUnwrap(cap(of: .shift, in: letters, renderer).contents) as AnyObject
                    XCTAssertTrue(locked === on, name)
                    renderer.render(letters, state: state(palette))
                    XCTAssertTrue(try XCTUnwrap(cap(of: .shift, in: letters, renderer).contents) as AnyObject === atRest, name)
                    XCTAssertEqual(sculptor.drawCount, caps, name)
                    XCTAssertEqual(renderer.symbolDrawCount, symbols, name)

                    // And everything else a keyboard does while it is up.
                    typeEverything(on: renderer, palette: palette, layouts: layouts)
                    XCTAssertEqual(sculptor.drawCount, caps, "\(name): a cap was drawn while typing")
                    XCTAssertEqual(renderer.symbolDrawCount, symbols, "\(name): a symbol was drawn while typing")
                    XCTAssertEqual(sculptor.count, held, name)

                    // Memory runs short: the theme that is up is kept, so the next key
                    // still draws nothing.
                    renderer.purge()
                    XCTAssertEqual(sculptor.count, held, name)
                    renderer.render(letters, state: state(palette, shift: .manualOnce))
                    XCTAssertEqual(sculptor.drawCount, caps, name)
                }
            }
        }

        // System Glass has no images at all, and its Shift symbols are warmed the same.
        sculptor.purge()
        let glass = palette(.systemGlass, isDark: true)
        let renderer = YapKeycapRenderer()
        renderer.render(letters, state: state(glass))
        XCTAssertTrue(renderer.warmedCaps.isEmpty)
        let drawn = sculptor.drawCount
        let symbols = renderer.symbolDrawCount
        typeEverything(on: renderer, palette: glass, layouts: [letters])
        XCTAssertEqual(sculptor.drawCount, drawn)
        XCTAssertEqual(sculptor.count, 0)
        XCTAssertEqual(renderer.symbolDrawCount, symbols)
    }

    /// The control for the test above: with warming off, as Round 1 had it, the first
    /// Shift does draw. If this stops holding, the counters no longer tell the two apart.
    func testWithoutWarmingTheFirstShiftDrawsItsCap() throws {
        let sculptor = YapKeycapSculptor.shared
        let letters = layouts()[0]
        for theme in [YapKeyboardThemeID.bramsOrange, .porcelainSculpt, .swissGrid] {
            sculptor.purge()
            let palette = palette(theme, isDark: true)
            let renderer = YapKeycapRenderer()
            renderer.prewarms = false
            renderer.render(letters, state: state(palette))
            XCTAssertTrue(renderer.warmedCaps.isEmpty)
            let caps = sculptor.drawCount
            let symbols = renderer.symbolDrawCount
            renderer.render(letters, state: state(palette, shift: .manualOnce))
            XCTAssertGreaterThan(sculptor.drawCount, caps, theme.rawValue)
            XCTAssertGreaterThan(renderer.symbolDrawCount, symbols, theme.rawValue)
        }
        sculptor.purge()
    }

    /// The real controller, as the extension makes it: every cap of its theme is held
    /// once it is laid out, and typing, the microphone and a memory warning draw nothing.
    func testTheRealKeyboardWarmsEveryCapWhenAThemeGoesUp() throws {
        let sculptor = YapKeycapSculptor.shared
        sculptor.purge()
        save(theme: .bramsOrange, appearance: .dark)
        let host = makeHost()
        let width: CGFloat = 402
        host.layOut(width: width)
        let deck = try XCTUnwrap(host.surface).deck
        assertShowsEveryKey(deck, width: width)

        let reachable = YapKeycapRenderer.reachableCapSpecs(
            palette: deck.palette, displayScale: max(deck.traitCollection.displayScale, 1)
        )
        // Letters, modifiers, vermilion Space and Delete, Return as a plain key and as
        // Go, Shift while on, and the live microphone.
        XCTAssertEqual(sculptor.count, reachable.count)
        XCTAssertGreaterThanOrEqual(reachable.count, 10)
        XCTAssertLessThanOrEqual(reachable.count, 14)
        let drawn = sculptor.drawCount

        func redraw() {
            deck.setNeedsLayout()
            deck.layoutIfNeeded()
        }
        // A letter is typed, which spends a Shift that was armed for the first capital.
        let before = deck.session.shiftState
        _ = deck.session.character("a", isShiftChord: false, now: YapKeyboardTypingSession.now())
        redraw()
        if before.isUppercase {
            XCTAssertFalse(deck.session.shiftState.isUppercase)
        }
        XCTAssertEqual(sculptor.drawCount, drawn)
        // The microphone goes live and comes back.
        deck.session.voicePhase = .listening(hold: false)
        redraw()
        deck.session.voicePhase = .processing
        redraw()
        deck.session.voicePhase = .ready
        redraw()
        XCTAssertEqual(sculptor.drawCount, drawn)
        // Another width: the same images stretch.
        host.layOut(width: 390)
        host.layOut(width: width)
        XCTAssertEqual(sculptor.drawCount, drawn)
        // A memory warning keeps the caps that are up.
        deck.purgeCaches()
        redraw()
        XCTAssertEqual(sculptor.drawCount, drawn)
        XCTAssertEqual(sculptor.count, reachable.count)

        // Another theme is the one time more are drawn: all of its own, at once, and the
        // table holds no more than two themes' worth.
        save(theme: .porcelainSculpt, appearance: .light)
        wait { deck.palette.theme.themeID == .porcelainSculpt }
        redraw()
        let porcelain = YapKeycapRenderer.reachableCapSpecs(
            palette: deck.palette, displayScale: max(deck.traitCollection.displayScale, 1)
        )
        XCTAssertEqual(sculptor.drawCount, drawn + porcelain.count)
        XCTAssertLessThanOrEqual(sculptor.count, 28)
        let afterSwitch = sculptor.drawCount
        _ = deck.session.character("b", isShiftChord: false, now: YapKeyboardTypingSession.now())
        redraw()
        XCTAssertEqual(sculptor.drawCount, afterSwitch)
        sculptor.purge()
    }

    // MARK: - Blank, As It Is Drawn

    /// Where a point along one side of a stretched keycap layer falls in its image, in
    /// pixels: the two ends keep their size and the middle is stretched between them.
    private func imagePixel(_ position: CGFloat, length: CGFloat, image: Int, lead: CGFloat, trail: CGFloat) -> Int {
        let size = CGFloat(image)
        let pixel: CGFloat
        if position < lead {
            pixel = position
        } else if position > length - trail {
            pixel = size - (length - position)
        } else {
            pixel = lead + (position - lead) / max(length - lead - trail, 1) * (size - lead - trail)
        }
        return min(max(Int(pixel), 0), image - 1)
    }

    /// The color of a keycap image in the middle, or under `point` of the layer showing
    /// it: the face a legend is printed on, as the sculptor shaded it, which is not quite
    /// the fill it was asked for.
    private func face(of cap: CALayer, at point: CGPoint? = nil) throws -> YapThemeColor {
        let image = try XCTUnwrap(cap.contents.map { $0 as! CGImage })
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        var x = Int(cap.contentsCenter.midX * CGFloat(image.width))
        var y = Int(cap.contentsCenter.midY * CGFloat(image.height))
        if let point {
            let scale = cap.contentsScale
            let center = cap.contentsCenter
            let width = CGFloat(image.width)
            let height = CGFloat(image.height)
            x = imagePixel(
                point.x * scale, length: cap.bounds.width * scale, image: image.width,
                lead: center.minX * width, trail: (1 - center.maxX) * width
            )
            // The bitmap's first row is the top of the cap.
            y = imagePixel(
                point.y * scale, length: cap.bounds.height * scale, image: image.height,
                lead: center.minY * height, trail: (1 - center.maxY) * height
            )
        }
        let at = (y * image.width + x) * 4
        XCTAssertEqual(pixels[at + 3], 255, "the face is opaque")
        return YapThemeColor(
            red: Double(pixels[at]) / 255, green: Double(pixels[at + 1]) / 255, blue: Double(pixels[at + 2]) / 255
        )
    }

    /// What is printed on each key the renderer has just drawn, opacity and all, by key.
    /// A renderer makes four glyph layers a key, in order, before any other: the legend,
    /// the keypad letters, the symbol and the Mic key's dot.
    private func legends(
        in snapshot: YapKeyLayoutSnapshot, _ renderer: YapKeycapRenderer
    ) throws -> [(key: YapKeySpec, cap: CALayer, ink: YapThemeColor?)] {
        let keys = snapshot.keys.filter { $0.role != .blank }
        let caps = try XCTUnwrap(renderer.capsContainer.sublayers)
        let glyphs = try XCTUnwrap(renderer.glyphContainer.sublayers)
        XCTAssertGreaterThanOrEqual(glyphs.count, keys.count * 4)
        return try keys.enumerated().map { index, key in
            let text = try XCTUnwrap(glyphs[index * 4] as? CATextLayer)
            let symbol = glyphs[index * 4 + 2]
            var ink: YapThemeColor?
            if !symbol.isHidden, let color = symbol.backgroundColor {
                let printed = YapThemeColor(UIColor(cgColor: color))
                ink = printed.opacity(printed.alpha * Double(symbol.opacity))
            } else if !text.isHidden, let color = text.foregroundColor {
                let printed = YapThemeColor(UIColor(cgColor: color))
                ink = printed.opacity(printed.alpha * Double(text.opacity))
            }
            return (key, caps[index], ink)
        }
    }

    /// Round 1 of the review: Blank printed Delete, Shift, 123 and Return at 35%, which
    /// came out at 1.65 to 1 on its chalk caps and 2.18 on its obsidian ones. Round 2: the
    /// dash on F and J was 3.34 on Dark's cap as it is drawn, whose top is lighter than
    /// its fill, and 14.91 with Increase Contrast on. Measured here off the layers and
    /// the keycap image the real renderer draws: 3.5 to 1 for every whispered symbol and
    /// both dashes, and 15 to 1 with Increase Contrast on.
    func testBlanksSymbolsReadOnTheCapAsItIsDrawn() throws {
        let layouts = layouts()
        for isDark in [false, true] {
            for increaseContrast in [false, true] {
                let name = "blank \(isDark ? "dark" : "light")\(increaseContrast ? " increased" : "")"
                let palette = palette(.blank, isDark: isDark, increaseContrast: increaseContrast)
                let variant = palette.theme
                // The whispered symbols and the dashes; a Return the field has named is an
                // accent cap of its own, printed in full, and held to what any symbol is.
                let whisperFloor = increaseContrast ? 15.0 : 3.5
                let accentFloor = increaseContrast ? YapKeyboardLegibility.text : YapKeyboardLegibility.symbol
                var functionKeys = 0
                var dashes = 0
                var lowest = Double.infinity
                for snapshot in layouts {
                    // A renderer of its own for each layout, so its layers are in order.
                    let renderer = YapKeycapRenderer()
                    renderer.render(snapshot, state: state(palette))
                    let drawn = try legends(in: snapshot, renderer)
                    for (key, cap, ink) in drawn {
                        let face = try face(of: cap)
                        switch key.role {
                        case .character:
                            let isLetter = key.label.count == 1 && key.label.first?.isLetter == true
                            if isLetter {
                                XCTAssertNil(ink, "\(name): \(key.label) is blank")
                                // What YapCore says a letter cap's top is, is what is drawn.
                                let said = variant.legendBackdrop(.alpha, increaseContrast: increaseContrast)
                                for (drawn, model) in [(face.red, said.red), (face.green, said.green), (face.blue, said.blue)] {
                                    XCTAssertEqual(drawn, model, accuracy: 2.0 / 255, "\(name) \(key.label)")
                                }
                            } else {
                                // Numbers and punctuation print in full.
                                let printed = try XCTUnwrap(ink, "\(name) \(key.label)")
                                XCTAssertGreaterThanOrEqual(printed.compositedContrast(on: face), 4.5, "\(name) \(key.label)")
                            }
                        case .space, .blank:
                            XCTAssertNil(ink, name)
                        default:
                            // Shift, Delete, 123, Globe, the microphone and Return.
                            let printed = try XCTUnwrap(ink, "\(name) \(key.role)")
                            let isWhispered = snapshot.returnKey.type == .default || key.role != .return
                            let contrast = printed.compositedContrast(on: face)
                            XCTAssertGreaterThanOrEqual(
                                contrast, isWhispered ? whisperFloor : accentFloor, "\(name) \(key.role)"
                            )
                            if isWhispered {
                                lowest = min(lowest, contrast)
                                if !increaseContrast {
                                    // Still a whisper: not the ink at full strength.
                                    XCTAssertLessThan(printed.alpha, 0.85, "\(name) \(key.role)")
                                }
                            }
                            functionKeys += 1
                        }
                    }

                    // The dashes: every layer the renderer made after the four a key.
                    let glyphs = try XCTUnwrap(renderer.glyphContainer.sublayers)
                    let marks = glyphs.dropFirst(drawn.count * 4).filter { !$0.isHidden }
                    XCTAssertEqual(marks.count, snapshot.layer == .letters ? 2 : 0, name)
                    for mark in marks {
                        let middle = CGPoint(x: mark.frame.midX, y: mark.frame.midY)
                        let home = try XCTUnwrap(drawn.first { $0.cap.frame.contains(middle) }, name)
                        XCTAssertTrue(["f", "j"].contains(home.key.output ?? ""), "\(name): \(home.key.label)")
                        let color = try XCTUnwrap(mark.backgroundColor, name)
                        let printed = YapThemeColor(UIColor(cgColor: color))
                        let ink = printed.opacity(printed.alpha * Double(mark.opacity))
                        // On the cap where the dash is, and where a symbol would be.
                        let under = try face(
                            of: home.cap, at: home.cap.convert(middle, from: renderer.glyphContainer)
                        )
                        for backdrop in [under, try face(of: home.cap)] {
                            let contrast = ink.compositedContrast(on: backdrop)
                            XCTAssertGreaterThanOrEqual(contrast, whisperFloor, "\(name) \(home.key.label)")
                            lowest = min(lowest, contrast)
                        }
                        dashes += 1
                    }
                }
                XCTAssertGreaterThanOrEqual(functionKeys, 20, name)
                XCTAssertEqual(dashes, 4, "\(name): F and J, on both letter layouts")
                // What Round 2 asked of Dark, with room: 3.6 and 15.5 at the least.
                if isDark {
                    XCTAssertGreaterThanOrEqual(lowest, increaseContrast ? 15.5 : 3.6, name)
                }
            }
        }
        YapKeycapSculptor.shared.purge()
    }

    // MARK: - A Layer With a Transform

    /// A layer that is scaled keeps the host's size as its own and stays in the middle.
    ///
    /// Sized by its frame, it would be given bounds twice the host's to make a box of the
    /// host's size once halved, and the letters would be laid out for 804 pt.
    func testALayerWithATransformIsStillTheHostsSize() throws {
        save(.abc)
        let host = makeHost()
        let surface = try XCTUnwrap(host.surface)
        let chrome = try XCTUnwrap(host.chrome)
        let half = CGAffineTransform(scaleX: 0.5, y: 0.5)
        let layers: [UIView] = [chrome, surface.deck, surface.overlay]
        for layer in layers {
            layer.transform = half
        }

        for width in Self.widths {
            host.layOut(width: width)
            let height = YapKeyLayoutEngine.preferredHeight(availableWidth: width, isCompactLandscape: false)
            let size = CGSize(width: width, height: height)
            XCTAssertEqual(surface.view.bounds.size, size, "\(width)")
            for layer in layers {
                XCTAssertEqual(layer.bounds.size, size, "\(width) \(type(of: layer))")
                XCTAssertEqual(layer.center, CGPoint(x: width / 2, y: height / 2), "\(width) \(type(of: layer))")
                XCTAssertEqual(layer.transform, half)
            }
            // The letters are laid out for the width the keyboard has.
            XCTAssertEqual(surface.deck.snapshot.size, size, "\(width)")
            XCTAssertEqual(surface.deck.snapshot.rows.map(\.count), [10, 9, 9, 5], "\(width)")
        }

        // Back at the identity each is the host's bounds again, with nothing left over.
        for layer in layers {
            layer.transform = .identity
        }
        host.layOut(width: 402)
        let height = YapKeyLayoutEngine.preferredHeight(availableWidth: 402, isCompactLandscape: false)
        try assertFillsHost(host, width: 402, height: height)
        assertShowsEveryKey(surface.deck, width: 402)
    }

    // MARK: - Control

    /// Build 9's one line, put back on a keyboard that is otherwise today's: the root is
    /// laid out by constraints alone, has none for its width, and is zero wide.
    ///
    /// This is here to show that the tests above can fail. If it stops holding, the host
    /// model in this file no longer tells the two apart and needs another look.
    func testARootLaidOutByConstraintsAloneIsZeroWide() throws {
        save(.abc)
        let host = makeHost(laidOutByConstraintsAlone: true)
        host.layOut(width: 402)
        XCTAssertEqual(host.root.frame.width, 0)
        XCTAssertEqual(host.root.frame.height, host.askedHeight)
        let deck = try XCTUnwrap(host.surface).deck
        XCTAssertTrue(deck.snapshot.isCollapsed)
        XCTAssertTrue(deck.snapshot.keys.isEmpty)
    }
}
