import AppIntents
import SwiftUI
import WidgetKit

/// "Yap Dictate": a button for the Action Button (Settings → Action Button → Controls),
/// Control Center and the Lock Screen's bottom corners.
///
/// Pressing it runs `YapQuickDictateIntent`, which iOS performs in the Yap app: recording
/// starts there in the background and only the Dynamic Island shows it. Pressing it again
/// finishes the dictation.
@available(iOS 18.0, *)
struct YapDictateControl: ControlWidget {
    static let kind = "com.yap-dictate.ios.control.dictate"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: YapQuickDictateIntent()) {
                // The microphone a dictation shows in the Dynamic Island once this is pressed.
                Label("Yap Dictate", systemImage: "mic.fill")
            }
        }
        .displayName("Yap Dictate")
        .description("Dictate from a Live Activity without opening Yap. The text is copied and pasted on your paired computer.")
    }
}
