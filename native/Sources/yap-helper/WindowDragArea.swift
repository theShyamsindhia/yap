import AppKit
import SwiftUI

/// A clear surface that moves its window when it is dragged, for a floating panel drawn in SwiftUI.
///
/// `isMovableByWindowBackground` does nothing for such a panel: `NSHostingView` reports everything
/// SwiftUI draws as content, and a card that fills its window leaves no background to drag.
///
/// Put it above the card's fill and below its controls. Whatever is drawn over it and is not a
/// control needs `.allowsHitTesting(false)`, so that the press reaches it.
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}

    final class DragView: NSView {
        /// The press is handled here, and only here: AppKit is not to start a move of its own too.
        override var mouseDownCanMoveWindow: Bool { false }
        /// Works on the first press, while another app is in front.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func isAccessibilityElement() -> Bool { false }
    }
}
