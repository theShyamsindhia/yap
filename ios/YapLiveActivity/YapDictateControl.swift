import AppIntents
import SwiftUI
import WidgetKit
import YapCore

/// "Dictate": a control for the Action Button (Settings → Action Button → Controls),
/// Control Center and the Lock Screen's bottom corners, where it sits like the flashlight.
///
/// A toggle, so it shows what Yap is doing: off while idle, lit while a dictation is being
/// recorded. Turning it on runs `YapSetDictationIntent`, which iOS performs in the Yap
/// app: recording starts there in the background and only the Live Activity shows it.
/// Turning it off finishes the dictation: it is transcribed, copied and pasted, and the
/// Live Activity opens with where it went.
///
/// Whether a dictation is running is read from the App Group, where Yap writes it; Yap
/// asks for the control to be redrawn each time that changes.
///
/// The system lists it under Yap, so its name does not say Yap again. App Store Connect
/// rejects a build (ITMS-90626) whose intent or control names a product or feature of the
/// platform, so the words here stay generic.
@available(iOS 18.0, *)
struct YapDictateControl: ControlWidget {
    static let kind = YapControlKind.dictate

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: Provider()) { isDictating in
            ControlWidgetToggle(
                "Dictate",
                isOn: isDictating,
                action: YapSetDictationIntent()
            ) { isOn in
                // An outline while off and filled in while on, like the system's own
                // toggles; the tint is what lights it up.
                Label(isOn ? "Listening" : "Dictate", systemImage: isOn ? "mic.fill" : "mic")
            }
            .tint(.orange)
        }
        .displayName("Dictate")
        .description("Dictate from a Live Activity without opening the app. Turn it off to finish: the text is copied and pasted on your paired computer.")
    }

    struct Provider: ControlValueProvider {
        var previewValue: Bool { false }

        func currentValue() async throws -> Bool {
            YapSharedStore.shared.isControlActive(YapControlKind.dictate)
        }
    }
}
