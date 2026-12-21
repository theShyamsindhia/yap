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
@MainActor
final class YapKeyboardHostedLayoutTests: XCTestCase {
    /// The widths the keyboard is given on an iPhone 16 Pro and an iPhone 18 Pro.
    private static let widths: [CGFloat] = [390, 393, 402]

    private var savedPreferences: YapKeyboardPreferences?

    override func setUp() async throws {
        try await super.setUp()
        savedPreferences = YapSharedStore.shared.loadKeyboardPreferences()
    }

    override func tearDown() async throws {
        if let savedPreferences {
            YapSharedStore.shared.saveKeyboardPreferences(savedPreferences)
        }
        try await super.tearDown()
    }

    // MARK: - The Host

    /// The keyboard's host, as far as layout goes: a frame and a mask, and the height the
    /// keyboard asks for.
    @MainActor
    private final class KeyboardHost {
        let controller = KeyboardViewController()
        let container = UIView(frame: .zero)
        let root: UIView

        /// - Parameter laidOutByConstraintsAlone: Build 9's root, for the control at the
        ///   end of this file.
        init(laidOutByConstraintsAlone: Bool = false) {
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

    private func save(_ mode: YapKeyboardDeckMode) {
        var preferences = YapKeyboardPreferences.default
        preferences.defaultDeckMode = mode
        XCTAssertTrue(YapSharedStore.shared.saveKeyboardPreferences(preferences))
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
        let host = KeyboardHost()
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

    // MARK: - Voice-Only

    func testTheVoiceKeyboardFillsTheHostFromNoWidthAtAll() throws {
        save(.voice)
        let host = KeyboardHost()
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
        let host = KeyboardHost()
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
        let host = KeyboardHost()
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

    // MARK: - Control

    /// Build 9's one line, put back on a keyboard that is otherwise today's: the root is
    /// laid out by constraints alone, has none for its width, and is zero wide.
    ///
    /// This is here to show that the tests above can fail. If it stops holding, the host
    /// model in this file no longer tells the two apart and needs another look.
    func testARootLaidOutByConstraintsAloneIsZeroWide() throws {
        save(.abc)
        let host = KeyboardHost(laidOutByConstraintsAlone: true)
        host.layOut(width: 402)
        XCTAssertEqual(host.root.frame.width, 0)
        XCTAssertEqual(host.root.frame.height, host.askedHeight)
        let deck = try XCTUnwrap(host.surface).deck
        XCTAssertTrue(deck.snapshot.isCollapsed)
        XCTAssertTrue(deck.snapshot.keys.isEmpty)
    }
}
