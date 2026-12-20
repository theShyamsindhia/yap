import AppIntents
import SwiftUI
import WidgetKit
import YapCore

/// "Yap Snap": a control for Control Center, the Lock Screen's bottom corners and the
/// Action Button, next to Yap Dictate and Yap Meeting.
///
/// A button, where the other two are toggles: there is nothing to show as on or off. It
/// runs `YapCaptureVisualNoteIntent`, which opens Yap straight into its camera, ready to
/// snap a whiteboard, a slide or a moment. iOS performs that intent in the Yap app, which
/// is where the camera is; the extension only holds the control and the intent's type
/// (`Shared/YapCameraCaptureIntent.swift`, which imports nothing the extension must not
/// have: no AVFoundation, no Vision, no CoreML).
///
/// App Store Connect rejects a build (ITMS-90626) whose intent or control names a product
/// or feature of the platform, so the words here stay generic.
@available(iOS 18.0, *)
struct YapCameraControl: ControlWidget {
    static let kind = YapControlKind.camera

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: YapCaptureVisualNoteIntent()) {
                Label("Snap Note", systemImage: "camera.viewfinder")
            }
        }
        .displayName("Yap Snap")
        .description("Open Yap to capture a whiteboard, slide, or ambient moment with text recognition.")
    }
}
