import AppIntents
import SwiftUI
import WidgetKit
import YapCore

/// "Record Meeting": a control for Control Center and the Lock Screen's bottom corners.
///
/// A toggle like Dictate. Off while idle; lit, as "Recording", while a meeting is
/// being recorded. Turning it on runs `YapSetMeetingIntent` in the Yap app: the meeting's
/// Live Activity comes up and recording starts in the background. Turning it off stops
/// the meeting and saves it, and the Live Activity says so.
///
/// Whether a meeting is running is read from the App Group, where Yap writes it; Yap asks
/// for the control to be redrawn each time that changes.
@available(iOS 18.0, *)
struct YapMeetingControl: ControlWidget {
    static let kind = YapControlKind.meeting

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: Provider()) { isRecording in
            ControlWidgetToggle(
                "Record Meeting",
                isOn: isRecording,
                action: YapSetMeetingIntent()
            ) { isOn in
                Label(isOn ? "Recording" : "Meeting", systemImage: isOn ? "record.circle.fill" : "record.circle")
            }
            // Red is what recording looks like everywhere else in Yap's Live Activity.
            .tint(.red)
        }
        .displayName("Record Meeting")
        .description("Record a meeting from a Live Activity without opening the app. Turn it off to stop and save it.")
    }

    struct Provider: ControlValueProvider {
        var previewValue: Bool { false }

        func currentValue() async throws -> Bool {
            YapSharedStore.shared.isControlActive(YapControlKind.meeting)
        }
    }
}
