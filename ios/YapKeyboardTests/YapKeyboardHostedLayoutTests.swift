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

    /// The root paints nothing the eye can see behind the keys, catches every touch, and
    /// still clicks.
    ///
    /// It stays a `.keyboard` input view. On an iPhone 16 Pro on iOS 27 the glass sheet
    /// behind Yap's keys and behind the system keyboard's measured the same to the pixel,
    /// so the style lays nothing over the system's glass; what the root must not do is
    /// paint a color of its own there.
    ///
    /// Nor may it be perfectly clear. A keyboard extension is not sent a touch that lands
    /// where it has drawn nothing: with a clear root, in the iOS 27.3 Simulator, a tap in
    /// the 6.7 pt between two keycaps or the 11 pt between two rows typed nothing at all.
    func testTheRootIsClearAndStillPlaysInputClicks() throws {
        for mode in [YapKeyboardDeckMode.voice, .abc] {
            save(mode)
            let host = makeHost()
            host.layOut(width: 402)
            let root = try XCTUnwrap(host.root as? YapAudibleInputView)
            XCTAssertEqual(root.inputViewStyle, .keyboard)
            XCTAssertFalse(root.isOpaque)
            let fill = try XCTUnwrap(root.backgroundColor).cgColor.alpha
            XCTAssertGreaterThan(fill, 0, "a touch between two keys has to be delivered")
            // Under half a step of an 8-bit channel: no pixel is changed by it.
            XCTAssertLessThan(fill * 255, 0.5)
            XCTAssertEqual(root.backgroundColor, YapKeyboardSurfacePalette.touchCatchingClear)
            // What `UIDevice.playInputClick()` asks of the input view before it sounds.
            XCTAssertTrue(root.enableInputClicksWhenVisible)
            XCTAssertTrue((root as UIView) is UIInputViewAudioFeedback)
            XCTAssertTrue(root.allowsSelfSizing)
            // Nor does anything between the root and the keys paint one.
            let surface = try XCTUnwrap(host.surface)
            XCTAssertEqual(surface.view.backgroundColor?.cgColor.alpha ?? 0, 0)
            XCTAssertEqual(surface.deck.backgroundColor?.cgColor.alpha ?? 0, 0)
            XCTAssertFalse(surface.deck.isOpaque)
            XCTAssertEqual(surface.overlay.backgroundColor?.cgColor.alpha ?? 0, 0)
        }
    }

    /// What each input view style brings with it, for the record: printed, not asserted,
    /// since it is the system's to change. Neither paints over a clear root.
    func testWhatEachInputViewStyleAddsOfItsOwn() {
        for (name, style) in [("keyboard", UIInputView.Style.keyboard), ("default", .default)] {
            let view = YapAudibleInputView(frame: CGRect(x: 0, y: 0, width: 402, height: 237), inputViewStyle: style)
            view.backgroundColor = .clear
            view.isOpaque = false
            view.layoutIfNeeded()
            let subviews = view.subviews.map { String(describing: type(of: $0)) }
            let sublayers = (view.layer.sublayers ?? []).map { String(describing: type(of: $0)) }
            print("UIInputView style .\(name): layer \(type(of: view.layer)), subviews \(subviews), sublayers \(sublayers), "
                + "background alpha \(view.backgroundColor?.cgColor.alpha ?? 0), clicks \(view.enableInputClicksWhenVisible)")
            XCTAssertEqual(view.backgroundColor?.cgColor.alpha ?? 0, 0, name)
        }
    }

    // MARK: - Glass

    private func alpha(_ color: UIColor) -> CGFloat {
        var white: CGFloat = 0
        var alpha: CGFloat = 0
        color.getWhite(&white, alpha: &alpha)
        return alpha
    }

    private func white(_ color: UIColor) -> CGFloat {
        var white: CGFloat = 0
        var alpha: CGFloat = 0
        color.getWhite(&white, alpha: &alpha)
        return white
    }

    /// Over the system's glass the keys are filled as the system keyboard's are.
    ///
    /// Measured on an iPhone 16 Pro on iOS 27 in Dark Mode: the glass under the keys is
    /// `RGB(32, 32, 32)` and a system key on it `RGB(68, 68, 68)`. Yap's read 86.
    func testKeysOverTheSystemsGlassAreAsTranslucentAsTheSystems() {
        let dark = YapKeyboardSurfacePalette.resolve(
            appearance: .dark, fallbackIsDark: true, overSystemBackdrop: true,
            accessibility: YapKeyboardAccessibility(), isGlassEra: true
        )
        XCTAssertEqual(alpha(dark.keyFill), 0.16, accuracy: 0.001)
        XCTAssertEqual(white(dark.keyFill), 1, accuracy: 0.001)
        // What that fill reads as over the sheet: the system key's own gray.
        let overSheet = 32 + alpha(dark.keyFill) * (255 - 32)
        XCTAssertEqual(overSheet, 68, accuracy: 0.5)
        XCTAssertEqual(32 + 0.24 * (255 - 32), 86, accuracy: 0.6, "what it was, and read")
        XCTAssertEqual(dark.functionFill, dark.keyFill, "one fill for every key")
        // A pressed key is brighter glass, not a solid slab.
        XCTAssertEqual(alpha(dark.keyPressedFill), 0.30, accuracy: 0.001)
        XCTAssertEqual(dark.functionPressedFill, dark.keyPressedFill)

        let light = YapKeyboardSurfacePalette.resolve(
            appearance: .light, fallbackIsDark: false, overSystemBackdrop: true,
            accessibility: YapKeyboardAccessibility(), isGlassEra: true
        )
        XCTAssertEqual(alpha(light.keyFill), 0.78, accuracy: 0.001)
        XCTAssertEqual(white(light.keyFill), 1, accuracy: 0.001)
        XCTAssertEqual(alpha(light.keyPressedFill), 0.72, accuracy: 0.001)
        XCTAssertEqual(white(light.keyPressedFill), 0.76, accuracy: 0.001)
        XCTAssertEqual(light.functionFill, light.keyFill)

        // The candidate that will be applied sits in tinted glass too.
        XCTAssertEqual(alpha(YapKeyboardSurfacePalette.quickTypeActiveFill(isDark: true, translucent: true)), 0.16, accuracy: 0.001)
        XCTAssertEqual(alpha(YapKeyboardSurfacePalette.quickTypeActiveFill(isDark: false, translucent: true)), 0.08, accuracy: 0.001)
        XCTAssertEqual(white(YapKeyboardSurfacePalette.quickTypeActiveFill(isDark: false, translucent: true)), 0, accuracy: 0.001)

        XCTAssertEqual(dark.cornerRadius, 8.5)
        XCTAssertEqual(YapKeyboardSurfacePalette.glassEraKeycapCornerRadius, 8.5)
        XCTAssertEqual(dark.keyShadowOpacity, 0)
        XCTAssertNil(dark.keyStroke)
    }

    /// Solid everywhere transparency is not wanted or there is no glass to show.
    func testKeysAreSolidInTheSandboxAndForAnyoneWhoAsksForLessTransparency() {
        let asks: [(String, Bool, YapKeyboardAccessibility)] = [
            ("sandbox", false, YapKeyboardAccessibility()),
            ("reduce transparency", true, YapKeyboardAccessibility(reduceTransparency: true)),
            ("increase contrast", true, YapKeyboardAccessibility(increaseContrast: true))
        ]
        for (name, overSystem, accessibility) in asks {
            for isDark in [true, false] {
                let palette = YapKeyboardSurfacePalette.resolve(
                    appearance: isDark ? .dark : .light, fallbackIsDark: isDark,
                    overSystemBackdrop: overSystem, accessibility: accessibility, isGlassEra: true
                )
                XCTAssertEqual(alpha(palette.keyFill), 1, "\(name), dark \(isDark)")
                XCTAssertEqual(alpha(palette.keyPressedFill), 1, "\(name), dark \(isDark)")
                XCTAssertEqual(alpha(palette.functionFill), 1, "\(name), dark \(isDark)")
                XCTAssertFalse(palette.usesGlassPlates, name)
                XCTAssertEqual(alpha(palette.sandboxBackdrop), 1)
            }
        }
        XCTAssertNotNil(YapKeyboardSurfacePalette.resolve(
            appearance: .dark, fallbackIsDark: true, overSystemBackdrop: true,
            accessibility: YapKeyboardAccessibility(increaseContrast: true), isGlassEra: true
        ).keyStroke)
        XCTAssertEqual(alpha(YapKeyboardSurfacePalette.quickTypeActiveFill(isDark: true)), 1)
        XCTAssertEqual(alpha(YapKeyboardSurfacePalette.quickTypeActiveFill(isDark: false)), 1)
        // Before iOS 26 nothing is glass.
        let older = YapKeyboardSurfacePalette.resolve(
            appearance: .dark, fallbackIsDark: true, overSystemBackdrop: true,
            accessibility: YapKeyboardAccessibility(), isGlassEra: false
        )
        XCTAssertEqual(alpha(older.keyFill), 1)
        XCTAssertEqual(older.cornerRadius, 5)
    }

    /// The letters ask for the system keyboard's height.
    ///
    /// On an iPhone 16 Pro on iOS 27 Yap's sheet came up 21 pt further than the system's.
    /// At 236 pt the two sheets are the same height: 328 pt from the bottom of the screen
    /// to the rim, measured with the real extension in the iOS 27.3 Simulator.
    func testNativeKeyboardAsksForTheSystemKeyboardsHeight() throws {
        save(.abc)
        let host = makeHost()
        host.layOut(width: 402)
        XCTAssertEqual(host.askedHeight, 236)
        XCTAssertEqual(host.askedHeight, 42 + 6 + 205 + 4 - 21)
        // The whole of it takes touches, the gaps between the keycaps included.
        XCTAssertTrue(host.root.point(inside: CGPoint(x: 60.7, y: 100), with: nil))
        try assertFillsHost(host, width: 402, height: 236)
        let deck = try XCTUnwrap(host.surface).deck
        assertShowsEveryKey(deck, width: 402)
        // The bottom row reaches the keyboard's own bottom edge, and the bar is 30 pt.
        let space = try XCTUnwrap(deck.snapshot.key(.space))
        XCTAssertEqual(space.visualFrame.maxY, host.root.bounds.height, accuracy: 0.001)
        XCTAssertEqual(deck.snapshot.accessoryBarFrame.height, 30)
        XCTAssertEqual(try XCTUnwrap(deck.snapshot.key(typing: "q")).visualFrame.minY, 31)
        // The keys' touch plane starts a little inside the bar: a thumb that lands just
        // over the top row types, and does not tap a suggestion.
        XCTAssertTrue(deck.point(inside: CGPoint(x: 100, y: 26), with: nil))
        XCTAssertFalse(deck.point(inside: CGPoint(x: 100, y: 25), with: nil))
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

    // MARK: - Slide to Type's Word List

    /// The parsed word list and the decoder made with it are only kept where a word can
    /// be glided: short memory, a password field, Slide to Type switched off, the
    /// voice-only keyboard and the keyboard going away each let them go, and the next
    /// glide reads the list again.
    func testTheGlideWordListIsLetGoWhereverNothingIsGlidedAndReadAgainByTheNextGlide() throws {
        YapGlideLexicon.purgeCache()
        var settings = YapKeyboardRuntimeSettings.default
        settings.defaultToABC = true
        let bridge = YapInMemoryTextBridge(text: "")
        let session = YapKeyboardTypingSession(bridge: bridge, settings: settings)
        let prose = YapKeyboardFieldContext()
        let password = YapKeyboardFieldContext(traits: YapTextFieldTraits(isSecureTextEntry: true))
        session.begin(field: prose)

        let snapshot = YapTouchArbiter(layout: YapKeyLayoutRequest(availableWidth: 402)).snapshot
        let geometry = try XCTUnwrap(YapGlideKeyboardGeometry(snapshot: snapshot))
        func glide(_ word: String) -> Bool {
            session.glide(points: geometry.idealPath(for: word), snapshot: snapshot, now: YapKeyboardTypingSession.now())
        }
        func assertLetGo(_ what: String, line: UInt = #line) {
            XCTAssertFalse(session.holdsGlideDecoder, what, line: line)
            XCTAssertFalse(YapGlideLexicon.isEnglishCached, what, line: line)
        }
        func assertReadAgain(_ what: String, line: UInt = #line) {
            wait { YapGlideLexicon.isEnglishCached }
            XCTAssertTrue(YapGlideLexicon.isEnglishCached, what, line: line)
        }

        // Nothing is read until it is wanted.
        assertLetGo("before the first glide")
        XCTAssertTrue(glide("hello"))
        XCTAssertEqual(bridge.text.lowercased(), "hello")
        XCTAssertTrue(session.holdsGlideDecoder)
        XCTAssertTrue(YapGlideLexicon.isEnglishCached)

        // Short memory: the list and the decoder go, and what was typed is forgotten.
        weak var list: YapGlideLexicon?
        list = YapGlideLexicon.english
        XCTAssertNotNil(list)
        session.handleMemoryWarning()
        assertLetGo("short memory")
        XCTAssertNil(list, "freed, not only forgotten")
        XCTAssertEqual(session.coordinator.shadowEngine.shadow.tail, "")
        // The keyboard is still up. A finger starts to glide: the list is read while it
        // travels, and the word is typed when it lifts.
        session.glideBegan()
        XCTAssertTrue(glide("world"))
        XCTAssertEqual(bridge.text.lowercased(), "hello world")
        XCTAssertTrue(session.holdsGlideDecoder)
        XCTAssertTrue(YapGlideLexicon.isEnglishCached)

        // A warm-up still waiting its turn when memory runs short does not undo it.
        session.warmGlide()
        session.handleMemoryWarning()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        assertLetGo("a warm-up overtaken by short memory")

        // The field becomes a password field: nothing is glided there, and nothing kept.
        XCTAssertTrue(glide("thanks"))
        session.hostDidChange(field: password)
        assertLetGo("a password field")
        let typed = bridge.text
        XCTAssertFalse(session.allowsGlide)
        XCTAssertFalse(glide("apple"))
        session.glideBegan()
        session.warmGlide()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(bridge.text, typed)
        assertLetGo("still a password field")
        XCTAssertEqual(session.coordinator.shadowEngine.shadow.tail, "")
        // An ordinary field again: the list is read ahead of the first glide.
        session.hostDidChange(field: prose)
        assertReadAgain("out of the password field")

        // Slide to Type switched off in Settings, and on again.
        session.settings.glideTyping = false
        assertLetGo("Slide to Type off")
        session.settings.glideTyping = true
        assertReadAgain("Slide to Type on")

        // The voice-only keyboard has no letters to glide over.
        session.isDeckActive = false
        assertLetGo("voice-only")
        session.isDeckActive = true
        assertReadAgain("the letters again")

        // The keyboard goes away.
        XCTAssertTrue(glide("quick"))
        XCTAssertTrue(session.holdsGlideDecoder)
        session.end()
        assertLetGo("the keyboard gone")
        XCTAssertEqual(session.coordinator.shadowEngine.shadow.tail, "")
    }

    /// A warm-up is asked for and, before it has run, the keyboard stops being somewhere
    /// a word can be glided. Nothing is in memory yet, so there is nothing to free, but
    /// the warm-up must still be stopped: carried out late, it would read the word list
    /// in a password field, with Slide to Type off, or on the voice-only keyboard.
    func testAWarmUpStillWaitingWhenGlidingStopsNeverReadsTheWordList() throws {
        YapGlideLexicon.purgeCache()
        var settings = YapKeyboardRuntimeSettings.default
        settings.defaultToABC = true
        let session = YapKeyboardTypingSession(bridge: YapInMemoryTextBridge(text: ""), settings: settings)
        let prose = YapKeyboardFieldContext()
        let password = YapKeyboardFieldContext(traits: YapTextFieldTraits(isSecureTextEntry: true))
        // Warm-ups wait here until the test carries them out, as one does on a busy queue.
        var waiting: [@Sendable () -> Void] = []
        session.scheduleGlideWarmUp = { waiting.append($0) }
        func carryOutWhatWaits() {
            let late = waiting
            waiting = []
            late.forEach { $0() }
        }
        session.begin(field: prose)
        carryOutWhatWaits()
        YapGlideLexicon.purgeCache()

        let stops: [(what: String, stop: () -> Void, resume: () -> Void)] = [
            ("a password field", { session.hostDidChange(field: password) }, { session.hostDidChange(field: prose) }),
            ("Slide to Type off", { session.settings.glideTyping = false }, { session.settings.glideTyping = true }),
            ("voice-only", { session.isDeckActive = false }, { session.isDeckActive = true }),
        ]
        for (what, stop, resume) in stops {
            session.warmGlide()
            XCTAssertEqual(waiting.count, 1, what)
            XCTAssertFalse(YapGlideLexicon.isEnglishCached, what)
            XCTAssertFalse(session.holdsGlideDecoder, what)

            stop()
            XCTAssertEqual(waiting.count, 1, "nothing new is asked for: \(what)")
            carryOutWhatWaits()
            XCTAssertFalse(YapGlideLexicon.isEnglishCached, "read after gliding stopped: \(what)")
            // And asking again there does nothing.
            session.warmGlide()
            session.glideBegan()
            XCTAssertTrue(waiting.isEmpty, what)

            // Gliding is possible again: the list is asked for afresh, and this time read.
            resume()
            XCTAssertFalse(waiting.isEmpty, "after \(what)")
            carryOutWhatWaits()
            XCTAssertTrue(YapGlideLexicon.isEnglishCached, "after \(what)")
            YapGlideLexicon.purgeCache()
        }

        // The same with the real queue: asked for and overtaken in the same turn.
        let real = YapKeyboardTypingSession(bridge: YapInMemoryTextBridge(text: ""), settings: settings)
        real.begin(field: prose)
        for _ in 0..<50 {
            real.hostDidChange(field: prose)
            real.warmGlide()
            real.hostDidChange(field: password)
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            XCTAssertFalse(YapGlideLexicon.isEnglishCached)
        }
        real.end()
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
