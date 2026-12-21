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
        // Each with its pressed twin, and nothing else is held.
        XCTAssertLessThanOrEqual(YapKeycapSculptor.shared.count, 10)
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
        XCTAssertEqual(deck.palette.functionLegendOpacity, 0.35, accuracy: 0.001)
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
