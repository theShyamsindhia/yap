import SwiftUI
import YapCore

/// Settings → Ambient & Meetings: the Catch-Up window, when Ambient Listening starts by
/// itself, whether a meeting's audio is kept, what a paired Mac's session shows here,
/// alerts, and Privacy Lock.
struct AmbientSettingsView: View {
    @EnvironmentObject private var model: YapAppModel
    @EnvironmentObject private var sync: YapSyncManager

    var body: some View {
        Form {
            captureSection
            meetingAudioSection
            interruptionSection
            continuitySection
            alertsSection
            privacySection
        }
        .navigationTitle("Ambient & Meetings")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Capture & Catch-Up

    private var captureSection: some View {
        Section {
            Picker("Default Catch-Up Window", selection: Binding(
                get: { model.settings.defaultCatchUpWindow },
                set: { model.setDefaultCatchUpWindow($0) }
            )) {
                ForEach(YapCatchUpWindow.allCases) { window in
                    Text(window.displayTitle).tag(window)
                }
            }
            .accessibilityIdentifier("ambient_settings_catchup_window")

            Toggle("Auto-Start on App Open", isOn: model.settingBinding(\.autoStartAmbientOnLaunch))
                .accessibilityIdentifier("ambient_settings_auto_start")
        } header: {
            Text("Capture & Catch-Up")
        } footer: {
            Text("Quick Catch-Up sums up the last 5, 10 or 15 minutes, here, in Yap Keyboard and in the Live Activity. Ambient Listening waits while you dictate and carries on when you are done.")
        }
    }

    // MARK: - Meeting Audio

    /// Whether a meeting's audio is kept, so its page can play it back. A section of its
    /// own, so the line under the switch is about this switch alone.
    private var meetingAudioSection: some View {
        Section {
            Toggle("Keep Meeting Audio", isOn: model.settingBinding(\.keepMeetingAudio))
                .accessibilityIdentifier("ambient_settings_keep_meeting_audio")
        } header: {
            Text("Meeting Playback")
        } footer: {
            Text("Keeps the audio of each meeting you record on this iPhone, so its page can play it back from any point. The audio stays on this iPhone: it is never synced, sent to a Mac or included in a backup, and it is deleted with its meeting. Off, a meeting is kept as its transcript alone. Changing this affects meetings recorded from then on.")
                .accessibilityIdentifier("ambient_settings_keep_meeting_audio_footer")
        }
    }

    // MARK: - Calls & Interruptions

    /// A section of its own, so the line under the switch is about this switch alone. It is
    /// about calls and other interruptions by iOS. Dictating is not one: Ambient Listening
    /// always carries on after a dictation, whichever way this is set.
    private var interruptionSection: some View {
        Section {
            Toggle(
                YapAmbientResumePolicy.settingTitle,
                isOn: model.settingBinding(\.autoResumeAmbientAfterInterruption)
            )
            .accessibilityIdentifier("ambient_settings_auto_resume")
        } header: {
            Text("Calls & Interruptions")
        } footer: {
            Text(YapAmbientResumePolicy.settingExplanation)
                .accessibilityIdentifier("ambient_settings_auto_resume_footer")
        }
    }

    // MARK: - Paired Mac Continuity

    private var continuitySection: some View {
        Section {
            Toggle("Mac Remote Live Activity Mirroring", isOn: model.settingBinding(\.mirrorMacLiveActivity))
                .accessibilityIdentifier("ambient_settings_mac_mirror")
        } header: {
            Text("Paired Mac Continuity")
        } footer: {
            Text(sync.isPaired
                ? "Shows a Live Activity on your Lock Screen and in the Dynamic Island while a paired Mac is listening or recording a meeting."
                : "With a paired Mac, a Live Activity on your Lock Screen and in the Dynamic Island shows when that Mac is listening or recording a meeting.")
        }
    }

    // MARK: - Alerts & Mentions

    private var alertsSection: some View {
        Section {
            NavigationLink {
                AmbientAlertsView()
            } label: {
                LabeledContent {
                    Text(alertsSummary)
                } label: {
                    YapRowLabel("Sound & Mention Notifications", systemImage: "bell.badge")
                }
            }
            .accessibilityIdentifier("settings_ambient_alerts")
        } header: {
            Text("Alerts & Mentions")
        } footer: {
            Text("A notification when your name or a sound like the doorbell is heard while Yap is listening.")
        }
    }

    private var alertsSummary: String {
        let alerts = model.settings.ambientAlerts
        switch (alerts.mentionAlertsEnabled, alerts.soundAlertsEnabled) {
        case (true, true): return "On"
        case (true, false): return "Mentions"
        case (false, true): return "Sounds"
        case (false, false): return "Off"
        }
    }

    // MARK: - Privacy

    private var privacySection: some View {
        Section {
            // The same switch as in Privacy & Data. It goes through the model, which stops
            // a summary being read aloud and redraws Live Activities the moment it is on.
            Toggle("Privacy Lock", isOn: Binding(
                get: { model.settings.privacyLockEnabled },
                set: { model.setPrivacyLockEnabled($0) }
            ))
            .accessibilityIdentifier("ambient_settings_privacy_lock")

            NavigationLink(value: YapSettingsRoute.privacy) {
                YapRowLabel("Privacy & Data", systemImage: "lock.shield")
            }
            .accessibilityIdentifier("ambient_settings_privacy_link")
        } header: {
            Text("Privacy")
        } footer: {
            Text(YapPrivacyLock.explanation)
        }
    }
}
