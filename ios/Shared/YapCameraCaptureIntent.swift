import AppIntents
import Foundation
import YapCore

// Compiled into Yap, into the YapLiveActivity widget extension, where the Snap Whiteboard
// control (`YapCameraControl`) runs it, and into the YapLockedCameraCapture extension,
// which reads its app context. It may import nothing but AppIntents, Foundation and
// YapCore: no AVFoundation, no Vision, no CoreML, and nothing that only the app has. The
// widget extension has to stay small.

/// "Snap Whiteboard": opens straight into Yap's camera, ready to snap a whiteboard, a
/// slide or a moment.
///
/// It is a plain `AppIntent` on iOS 17, so it works from Shortcuts, Spotlight and the Action
/// Button there. From iOS 18 it is also a `CameraCaptureIntent` (below), which is what tells
/// iOS that Yap is an app that opens into a camera.
///
/// It opens the app (`openAppWhenRun`) and asks `YapCameraLaunchRequests` for the camera.
/// The app answers that; a request made before the app has built its model is kept until it
/// has. Nothing here knows how the camera is made.
///
/// What that does and does not get Yap, checked against the iOS 27.3 SDK:
///
///   - `CameraCaptureIntent` (AppIntents, iOS 18.0+, iOS only) can be adopted in the app
///     target. It needs no entitlement and no extension to compile, only
///     `NSCameraUsageDescription` in Info.plist to run, and the build exports it with the
///     `CameraCapture` system protocol in `Metadata.appintents`.
///   - iOS launches a capture app from Control Center, the Lock Screen and the Camera
///     Control (Settings → Camera → Camera Control → Launch Camera) through a control whose
///     action is such an intent. A control is a `ControlWidget`, which lives in the widget
///     extension (`YapLiveActivity`), next to Dictate: `YapCameraControl`, "Snap
///     Whiteboard". This file only supplies the intent.
///   - Launching while the iPhone is locked needs a Locked Camera Capture extension as
///     well (`LockedCameraCapture`, iOS 18.0+): a separate ExtensionKit target whose
///     Info.plist names the `com.apple.securecapture` extension point, with a
///     `LockedCameraCaptureExtension` as its entry point. That is `YapLockedCameraCapture`.
///     It shares its `AppContext` (`YapCameraCaptureContext`) with this intent and hands
///     over to the app with `openApplication(for:)`. With both in the bundle, Yap is one
///     of the apps offered for the hardware capture button in the system's camera
///     settings. Unlocked, the intent opens Yap as written here.
///
/// Inside the camera, the Camera Control and the volume buttons are the shutter on iOS 17.2
/// and later whatever launched it (`AVCaptureEventInteraction`, in `YapCameraCaptureView`).
///
/// App Store Connect rejects a build (ITMS-90626) when an App Intent's title or description
/// names a product or feature of the platform, so these words stay generic.
struct YapCaptureVisualNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Snap Whiteboard"
    static let description = IntentDescription(
        "Opens the camera to snap a whiteboard, a slide or a moment. Text in the photo is read on device and added to Catch-Up.",
        categoryName: "Capture"
    )
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        YapCameraLaunchRequests.shared.open()
        return .result()
    }
}

/// Marks Yap as an app that opens into a camera.
///
/// The app context is what the app and its locked camera extension share: what the camera
/// should open on. The app writes it (`updateAppContext`); the extension, which cannot
/// reach the shared container while the phone is locked, reads it before its first frame.
@available(iOS 18.0, *)
extension YapCaptureVisualNoteIntent: CameraCaptureIntent {
    typealias AppContext = YapCameraCaptureContext
}
