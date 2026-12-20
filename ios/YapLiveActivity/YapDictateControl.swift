import AppIntents
import SwiftUI
import WidgetKit
import YapCore

/// "Yap Dictate": a control for the Action Button (Settings → Action Button → Controls),
/// Control Center and the Lock Screen's bottom corners.
///
/// A toggle, so it shows what Yap is doing: off while idle, on while a dictation is being
/// recorded. Turning it on runs `YapSetDictationIntent`, which iOS performs in the Yap
/// app: recording starts there in the background and only the Live Activity shows it.
/// Turning it off finishes the dictation.
///
/// Whether a dictation is running is read from the App Group, where Yap writes it; Yap
/// asks for the control to be redrawn each time that changes.
@available(iOS 18.0, *)
struct YapDictateControl: ControlWidget {
    static let kind = YapControlKind.dictate

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: Provider()) { isDictating in
            ControlWidgetToggle(
                "Yap Dictate",
                isOn: isDictating,
                action: YapSetDictationIntent()
            ) { isOn in
                // The microphone a dictation shows in its Live Activity once this is on.
                Label(isOn ? "Listening" : "Dictate", systemImage: isOn ? "mic.fill" : "mic")
            }
            .tint(.orange)
        }
        .displayName("Yap Dictate")
        .description("Dictate from a Live Activity without opening Yap. The text is copied and pasted on your paired computer.")
    }

    struct Provider: ControlValueProvider {
        var previewValue: Bool { false }

        func currentValue() async throws -> Bool {
            YapSharedStore.shared.isDictationActive()
        }
    }
}
