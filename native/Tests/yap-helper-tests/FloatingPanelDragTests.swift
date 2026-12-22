import AppKit
import SwiftUI
import XCTest

@testable import yap_helper

/// Presses the floating panels where a person would: their title bar and bare chrome move the
/// window, their controls work on the first click and never move it, and drops still reach the card.
@MainActor
final class FloatingPanelDragTests: XCTestCase {
    private final class Panel: NSPanel {
        var drags = 0
        override var canBecomeKey: Bool { true }
        override func performDrag(with event: NSEvent) { drags += 1 }
    }

    private func panel<V: View>(_ view: V, size: CGSize) -> Panel {
        let host = FirstClickHostingView(rootView: view)
        host.sizingOptions = []
        let panel = Panel(
            contentRect: NSRect(origin: NSPoint(x: 60, y: 60), size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.alphaValue = 0.01
        panel.contentView = host
        panel.orderFrontRegardless()
        settle(0.4)
        return panel
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    /// One press and release at a point measured from the top left. True when it moved the window.
    private func press(_ panel: Panel, _ x: CGFloat, _ y: CGFloat) -> Bool {
        panel.drags = 0
        let point = NSPoint(x: x, y: panel.frame.height - y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
            else { XCTFail("No event"); return false }
            panel.sendEvent(event)
            settle(0.05)
        }
        return panel.drags > 0
    }

    // MARK: Quick Capture

    private static let quickSize = CGSize(width: QuickCaptureController.panelSize.width, height: QuickCaptureController.panelSize.height)

    private func quickCapture(
        picture: NSImage? = nil, close: @escaping () -> Void = {}, grab: @escaping () -> Void = {}
    ) -> (Panel, AppStore, QuickCaptureCamera) {
        let store = AppStore(config: Config(), state: DaemonState())
        store.attachments.applyPreview([], images: [:])
        let camera = QuickCaptureCamera()
        let view = QuickCapturePanelView(
            store: store, attachments: store.attachments, camera: camera, onClose: close, onGrabScreen: grab,
            previewFrame: picture)
        return (panel(view, size: Self.quickSize), store, camera)
    }

    func testQuickCaptureMovesByItsTitleBarAndBareChrome() {
        for picture in [nil, NSImage(size: NSSize(width: 64, height: 40), flipped: false) { NSColor.gray.setFill(); $0.fill(); return true }] {
            let (panel, _, _) = quickCapture(picture: picture)
            defer { panel.close() }
            XCTAssertTrue(press(panel, 242, 18), "the title")
            XCTAssertTrue(press(panel, 420, 18), "the title bar")
            XCTAssertTrue(press(panel, 120, 6), "above the title")
            XCTAssertTrue(press(panel, 242, 60), "where captures go")
            XCTAssertTrue(press(panel, 6, 300), "the margin")
            XCTAssertTrue(press(panel, 242, 290), "the viewfinder")
            XCTAssertTrue(press(panel, 170, 385), "between the shutter and the modes")
        }
    }

    func testQuickCaptureControlsTakeTheFirstClickAndNeverMoveIt() {
        var closed = 0, grabbed = 0
        let (panel, _, camera) = quickCapture(close: { closed += 1 }, grab: { grabbed += 1 })
        defer { panel.close() }
        XCTAssertEqual(panel.contentView?.acceptsFirstMouse(for: nil), true)
        XCTAssertFalse(press(panel, 19.5, 18))
        XCTAssertEqual(closed, 1)
        XCTAssertFalse(press(panel, 420, 385))
        XCTAssertEqual(grabbed, 1)
        XCTAssertEqual(camera.mode, .photo)
        XCTAssertFalse(press(panel, 108, 385))
        XCTAssertEqual(camera.mode, .video)
        // The camera menu, the shutter and the empty pocket belong to SwiftUI, not to the drag.
        for (x, y) in [(60.0, 99.0), (242.0, 385.0), (242.0, 550.0)] {
            let hit = panel.contentView?.hitTest(NSPoint(x: x, y: panel.frame.height - y))
            XCTAssertNotNil(hit)
            XCTAssertFalse(hit is WindowDragArea.DragView, "\(x), \(y)")
        }
    }

    func testTheDragSurfaceLeavesDropsToTheViewUnderIt() throws {
        let (panel, _, _) = quickCapture()
        defer { panel.close() }
        for (x, y) in [(242.0, 18.0), (6.0, 300.0), (242.0, 290.0), (242.0, 550.0)] {
            // A drop goes to the front view that takes any, whatever lies over it that does not.
            let point = NSPoint(x: x, y: panel.frame.height - y)
            let target = dropTarget(in: try XCTUnwrap(panel.contentView), at: point)
            XCTAssertNotNil(target, "\(x), \(y)")
            XCTAssertFalse(target is WindowDragArea.DragView)
        }
    }

    private func dropTarget(in view: NSView, at point: NSPoint) -> NSView? {
        guard !view.isHidden, view.bounds.contains(view.convert(point, from: nil)) else { return nil }
        for child in view.subviews.reversed() {
            if let found = dropTarget(in: child, at: point) { return found }
        }
        return view.registeredDraggedTypes.isEmpty ? nil : view
    }

    // MARK: Catch-Up and Speak an Image

    func testCatchUpMovesByItsHeaderAndClosesOnTheFirstClick() {
        let model = QuickRecapPanelModel()
        var closed = 0
        model.onDismiss = { closed += 1 }
        model.isLoading = true
        let panel = panel(QuickRecapPanelView(model: model), size: CGSize(width: 424, height: 132))
        defer { panel.close() }
        // The card is 116 points tall while loading, centred in the panel.
        XCTAssertTrue(press(panel, 80, 36), "the title")
        XCTAssertTrue(press(panel, 200, 14), "above the header")
        XCTAssertTrue(press(panel, 120, 95), "the loading line")
        XCTAssertFalse(press(panel, 398, 36))
        XCTAssertEqual(closed, 1)
    }

    func testSpeakImageMovesByItsCanvasAndClosesOnTheFirstClick() {
        let model = SpeakImageOverlayModel()
        var closed = 0
        model.onDismiss = { closed += 1 }
        model.phase = .generating
        let panel = panel(SpeakImageOverlayView(model: model), size: CGSize(width: 392, height: 500))
        defer { panel.close() }
        XCTAssertTrue(press(panel, 196, 330), "the canvas")
        XCTAssertTrue(press(panel, 40, 465), "the footer")
        XCTAssertFalse(press(panel, 355, 53))
        XCTAssertEqual(closed, 1)
    }
}
