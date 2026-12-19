import SwiftUI
import YapCore

struct AmbientTabView: View {
    @EnvironmentObject private var model: YapAppModel
    @State private var showCatchUpSheet: Bool = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    controlDeckCard
                    catchUpTriggerBar
                    timelineSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .background(YapTheme.background.ignoresSafeArea())
            .navigationTitle("Ambient & Meetings")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            model.seedSampleConversation()
                        } label: {
                            Label("Load Sample Conversation", systemImage: "sparkles")
                        }
                        if !model.turns.isEmpty {
                            Button(role: .destructive) {
                                model.clearAmbientTurns()
                            } label: {
                                Label("Clear Timeline", systemImage: "trash")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(YapTheme.accent)
                    }
                }
            }
            .sheet(isPresented: $showCatchUpSheet) {
                QuickCatchUpSheetView()
                    .environmentObject(model)
                    .presentationDetents([.medium, .large])
            }
        }
    }

    // MARK: - Live Controls & Privacy

    private var controlDeckCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "lock.shield.fill")
                    .foregroundStyle(YapTheme.success)
                Text("100% Local-Only Audio · Never Uploaded")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(YapTheme.textPrimary)
                Spacer()
                if model.isAmbientListening || model.activeMeeting != nil {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(YapTheme.accent)
                            .frame(width: 7, height: 7)
                        Text("LIVE")
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(YapTheme.accent)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(YapTheme.accentSoft, in: Capsule())
                }
            }

            HStack(spacing: 10) {
                Button {
                    YapHaptics.medium()
                    model.toggleAmbientListening()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: model.isAmbientListening ? "waveform.circle.fill" : "ear.badge.waveform")
                            .font(.headline)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.isAmbientListening ? "Stop Ambient" : "Start Ambient")
                                .font(.subheadline.weight(.bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Text(model.isAmbientListening ? "Listening locally" : "Rolling buffer")
                                .font(.caption2)
                                .lineLimit(1)
                                .opacity(0.85)
                        }
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(model.isAmbientListening ? .white : YapTheme.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 62)
                    .background(
                        model.isAmbientListening ? YapTheme.accent : YapTheme.surfaceElevated,
                        in: RoundedRectangle(cornerRadius: 14)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("ambient_toggle_button")

                Button {
                    YapHaptics.medium()
                    model.toggleMeetingRecording()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: model.activeMeeting != nil ? "stop.circle.fill" : "record.circle")
                            .font(.headline)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.activeMeeting != nil ? "End Meeting" : "Record Meeting")
                                .font(.subheadline.weight(.bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Text(model.activeMeeting != nil ? "Session active" : "Speaker notes")
                                .font(.caption2)
                                .lineLimit(1)
                                .opacity(0.85)
                        }
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(model.activeMeeting != nil ? .white : YapTheme.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 62)
                    .background(
                        model.activeMeeting != nil ? YapTheme.danger : YapTheme.surfaceElevated,
                        in: RoundedRectangle(cornerRadius: 14)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("meeting_toggle_button")
            }

            Toggle(isOn: Binding(
                get: { model.settings.privacyLockEnabled },
                set: { newValue in
                    model.settings.privacyLockEnabled = newValue
                    model.saveSettings()
                }
            )) {
                HStack(spacing: 8) {
                    Image(systemName: model.settings.privacyLockEnabled ? "lock.fill" : "lock.open")
                        .foregroundStyle(model.settings.privacyLockEnabled ? YapTheme.warning : YapTheme.textSecondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Privacy Lock")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(YapTheme.textPrimary)
                        Text("Redacts Catch-Up summaries on Home & Keyboard")
                            .font(.caption2)
                            .foregroundStyle(YapTheme.textSecondary)
                    }
                }
            }
            .tint(YapTheme.accent)
        }
        .padding(14)
        .background(YapTheme.surface, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(YapTheme.border, lineWidth: 1))
    }

    // MARK: - One-Tap Quick Catch-Up Launcher

    private var catchUpTriggerBar: some View {
        Button {
            YapHaptics.light()
            model.refreshCatchUp()
            showCatchUpSheet = true
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(YapTheme.accentSoft)
                        .frame(width: 40, height: 40)
                    Image(systemName: "sparkles")
                        .font(.headline)
                        .foregroundStyle(YapTheme.accent)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Quick Catch-Up · 5 / 10 / 15m")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(YapTheme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                    Text(model.catchUpSummary.isEmpty ? "Tap to summarize recent spoken turns" : model.catchUpSummary.headline)
                        .font(.caption)
                        .foregroundStyle(YapTheme.textSecondary)
                        .lineLimit(1)
                }

                Spacer()

                Text("Open")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(YapTheme.accent, in: Capsule())
            }
            .padding(12)
            .background(YapTheme.surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(YapTheme.accent.opacity(0.35), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("ambient_open_catchup_button")
    }

    // MARK: - Timeline

    private var timelineSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Recent Spoken Turns")
                    .font(.headline)
                    .foregroundStyle(YapTheme.textPrimary)
                Spacer()
                Text("\(model.turns.count) turns")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(YapTheme.textSecondary)
            }

            if model.turns.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "waveform.and.mic")
                        .font(.largeTitle)
                        .foregroundStyle(YapTheme.accent)
                    Text("No Ambient or Meeting Turns Yet")
                        .font(.headline)
                        .foregroundStyle(YapTheme.textPrimary)
                    Text("Start Ambient Listening, record a meeting, or load a sample multi-speaker conversation to test 5 / 10 / 15 min Quick Catch-Up immediately.")
                        .font(.footnote)
                        .foregroundStyle(YapTheme.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    Button {
                        model.seedSampleConversation()
                    } label: {
                        Label("Try Sample Conversation", systemImage: "sparkles.rectangle.stack")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 11)
                            .background(YapTheme.accentGradient, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("ambient_seed_sample_button")
                }
                .padding(22)
                .frame(maxWidth: .infinity)
                .background(YapTheme.surface, in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(YapTheme.border, lineWidth: 1))
            } else {
                ForEach(model.turns.reversed()) { turn in
                    turnCard(turn)
                }
            }
        }
    }

    private func turnCard(_ turn: YapTranscriptTurn) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(speakerColor(turn.speaker))
                    .frame(width: 26, height: 26)
                    .overlay(
                        Text(String(turn.speaker.prefix(1)).uppercased())
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                    )

                Text(turn.speaker)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(YapTheme.textPrimary)

                Text(turn.source == .meeting ? "Meeting" : "Ambient")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(YapTheme.textSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(YapTheme.surfaceElevated, in: Capsule())

                Spacer()

                Text(turn.timestamp, style: .time)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(YapTheme.textSecondary)
            }

            Text(turn.text)
                .font(.subheadline)
                .foregroundStyle(YapTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            if !turn.soundTags.isEmpty {
                HStack(spacing: 6) {
                    ForEach(turn.soundTags) { tag in
                        Label(tag.displayLabel, systemImage: tag.symbolName)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(YapTheme.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(YapTheme.accentSoft, in: Capsule())
                    }
                }
            }
        }
        .padding(12)
        .background(YapTheme.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(YapTheme.border, lineWidth: 1))
    }

    private func speakerColor(_ speaker: String) -> Color {
        switch speaker.lowercased() {
        case "you": return YapTheme.accent
        case "maya": return Color(red: 0.25, green: 0.52, blue: 0.92)
        case "alex": return YapTheme.success
        default: return Color(red: 0.56, green: 0.38, blue: 0.84)
        }
    }
}

// MARK: - Quick Catch-Up Detail Sheet

struct QuickCatchUpSheetView: View {
    @EnvironmentObject private var model: YapAppModel
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("Lookback Window", selection: Binding(
                        get: { model.selectedCatchUpWindow },
                        set: { model.setCatchUpWindow($0) }
                    )) {
                        ForEach(YapCatchUpWindow.allCases) { window in
                            Text(window.displayTitle).tag(window)
                        }
                    }
                    .pickerStyle(.segmented)

                    let summary = model.catchUpSummary

                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(summary.headline)
                                .font(.headline)
                                .foregroundStyle(YapTheme.textPrimary)
                            Spacer()
                            Text(summary.window.shortLabel)
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(YapTheme.accent, in: Capsule())
                        }

                        Text("\(summary.timeSpanDescription) · \(summary.engineDescription)")
                            .font(.caption)
                            .foregroundStyle(YapTheme.textSecondary)

                        if summary.isPrivacyLocked {
                            Label("Privacy Lock is enabled. Turn it off to view summary bullets.", systemImage: "lock.fill")
                                .font(.subheadline)
                                .foregroundStyle(YapTheme.warning)
                        } else if summary.isEmpty {
                            Text("No spoken turns found within the last \(summary.window.displayTitle).")
                                .font(.subheadline)
                                .foregroundStyle(YapTheme.textSecondary)
                        } else {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(Array(summary.bullets.enumerated()), id: \.offset) { _, bullet in
                                    HStack(alignment: .top, spacing: 8) {
                                        Circle()
                                            .fill(YapTheme.accent)
                                            .frame(width: 6, height: 6)
                                            .padding(.top, 7)
                                        Text(bullet)
                                            .font(.body)
                                            .foregroundStyle(YapTheme.textPrimary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                        }

                        if !summary.speakers.isEmpty {
                            HStack(spacing: 6) {
                                Text("Speakers:")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(YapTheme.textSecondary)
                                ForEach(summary.speakers, id: \.self) { speaker in
                                    Text(speaker)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(YapTheme.textPrimary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(YapTheme.surfaceElevated, in: Capsule())
                                }
                            }
                            .padding(.top, 4)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(YapTheme.surface, in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(YapTheme.border, lineWidth: 1))

                    HStack(spacing: 10) {
                        Button {
                            model.copyToClipboard(model.catchUpSummary.shareableText)
                            copied = true
                        } label: {
                            Label(copied ? "Copied!" : "Copy Summary", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(YapTheme.accent, in: RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)

                        Button {
                            model.toggleReadAloudCatchUp()
                        } label: {
                            Label(
                                model.speechService.isSpeakingCatchUp ? "Stop Audio" : "Read Aloud",
                                systemImage: model.speechService.isSpeakingCatchUp ? "speaker.slash.fill" : "speaker.wave.2.fill"
                            )
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(YapTheme.textPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(YapTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
            .background(YapTheme.background.ignoresSafeArea())
            .navigationTitle("Quick Catch-Up")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }
}
