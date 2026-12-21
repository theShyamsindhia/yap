import AppIntents
import SwiftUI
import WidgetKit
import YapCore

/// "Ambient": a control next to Dictate, Record Meeting and Snap Whiteboard, wherever
/// controls can be put.
///
/// A toggle like Record Meeting. Off while idle; lit, as "Listening", while Ambient
/// Listening is on. Turning it on runs `YapSetAmbientIntent` in the Yap app: the Live
/// Activity comes up and Ambient Listening starts in the background. Turning it off
/// stops Ambient Listening and nothing else: a meeting that is being recorded on top of
/// it carries on, and has its own control.
///
/// Whether Ambient Listening is on is read from the App Group, where Yap writes it; Yap
/// asks for the control to be redrawn each time that changes.
///
/// App Store Connect rejects a build (ITMS-90626) whose intent or control names a product
/// or feature of the platform, so the words here stay generic.
@available(iOS 18.0, *)
struct YapAmbientControl: ControlWidget {
    static let kind = YapControlKind.ambient

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: Provider()) { isListening in
            ControlWidgetToggle(
                "Ambient",
                isOn: isListening,
                action: YapSetAmbientIntent()
            ) { isOn in
                Label(isOn ? "Listening" : "Ambient", systemImage: isOn ? "waveform.circle.fill" : "waveform.circle")
            }
            // Orange like Dictate, the other control that listens. Red is kept for a
            // recording: Record Meeting, and the dot in the Live Activity.
            .tint(.orange)
        }
        .displayName("Ambient")
        .description("Toggle Ambient Listening in a Live Activity without opening the app.")
    }

    struct Provider: ControlValueProvider {
        var previewValue: Bool { false }

        func currentValue() async throws -> Bool {
            YapSharedStore.shared.isControlActive(YapControlKind.ambient)
        }
    }
}
