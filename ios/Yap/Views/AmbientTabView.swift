import SwiftUI
import YapCore

struct AmbientTabView: View {
    @EnvironmentObject private var model: YapAppModel

    var body: some View {
        NavigationStack {
            List {
                controlsSection
                catchUpSection
                timelineSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Ambient & Meetings")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            model.seedSampleConversation()
                        } label: {
                            Label("Load Sample Conversation", systemImage: "text.bubble")
                        }
                        if !model.turns.isEmpty || !model.bookmarks.isEmpty {
                            Button(role: .destructive) {
                                model.clearAmbientTurns()
                            } label: {
                                Label("Clear Timeline", systemImage: "trash")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("More")
                }
            }
            .sheet(isPresented: $model.isShowingCatchUpSheet) {
                QuickCatchUpSheetView()
                    .environmentObject(model)
                    .presentationDetents([.medium, .large])
            }
        }
    }

    // MARK: - Controls

    private var controlsSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { model.isAmbientListening },
                set: { newValue in
                    if newValue != model.isAmbientListening {
                        YapHaptics.light()
                        model.toggleAmbientListening()
                    }
                }
            )) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ambient Listening")
                        Text(ambientDetail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "ear")
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("ambient_toggle_button")

            Button {
                YapHaptics.light()
                model.toggleMeetingRecording()
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.activeMeeting != nil ? "End Meeting" : "Record Meeting")
                            .foregroundStyle(model.activeMeeting != nil ? YapTheme.danger : YapTheme.textPrimary)
                        if let meeting = model.activeMeeting {
                            Text("Started \(meeting.startedAt.formatted(date: .omitted, time: .shortened))")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: model.activeMeeting != nil ? "stop.circle.fill" : "record.circle")
                        .foregroundStyle(YapTheme.danger)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("meeting_toggle_button")

            if model.canMarkMoment {
                Button {
                    model.markMoment()
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Mark This Moment")
                                .foregroundStyle(YapTheme.textPrimary)
                            Text("Drops a bookmark you can find in the timeline")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "bookmark")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("ambient_mark_moment_button")
            }

            Toggle(isOn: Binding(
                get: { model.settings.privacyLockEnabled },
                set: { newValue in
                    model.settings.privacyLockEnabled = newValue
                    model.saveSettings()
                }
            )) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Privacy Lock")
                        Text("Hides summaries in Yap and Yap Keyboard")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: model.settings.privacyLockEnabled ? "lock.fill" : "lock.open")
                        .foregroundStyle(.secondary)
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if let message = model.ambientStatusMessage {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(YapTheme.danger)
                        .accessibilityIdentifier("ambient_status_message")
                }
                Text("Audio is processed on this iPhone and is never uploaded.")
            }
        }
    }

    private var ambientDetail: String {
        guard model.isAmbientListening else { return "Keeps a rolling record of what's said" }
        return model.speechService.isAmbientCapturePaused ? "Paused while the microphone is in use" : "Listening"
    }

    // MARK: - Quick Catch-Up

    private var catchUpSection: some View {
        Section {
            Button {
                model.refreshCatchUp()
                model.isShowingCatchUpSheet = true
            } label: {
                HStack {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Quick Catch-Up")
                                .foregroundStyle(YapTheme.textPrimary)
                            Text(catchUpDetail)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    } icon: {
                        Image(systemName: "sparkles")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("ambient_open_catchup_button")
        }
    }

    private var catchUpDetail: String {
        let summary = model.catchUpSummary
        if summary.isPrivacyLocked { return "Locked" }
        if summary.isEmpty { return "Summarize the last 5, 10 or 15 minutes" }
        return summary.headline
    }

    // MARK: - Timeline

    /// Turns and marked moments in one list, newest first.
    private enum TimelineEntry: Identifiable {
        case turn(YapTranscriptTurn)
        case bookmark(YapMomentBookmark)

        var id: UUID {
            switch self {
            case .turn(let turn): return turn.id
            case .bookmark(let bookmark): return bookmark.id
            }
        }

        var date: Date {
            switch self {
            case .turn(let turn): return turn.timestamp
            case .bookmark(let bookmark): return bookmark.timestamp
            }
        }
    }

    private var timeline: [TimelineEntry] {
        (model.turns.map(TimelineEntry.turn) + model.bookmarks.map(TimelineEntry.bookmark))
            .sorted { $0.date > $1.date }
    }

    @ViewBuilder
    private var timelineSection: some View {
        if model.turns.isEmpty && model.bookmarks.isEmpty {
            Section {
                VStack(spacing: 12) {
                    Image(systemName: "waveform")
                        .font(.system(size: 34))
                        .foregroundStyle(.secondary)
                    Text("No Conversation Yet")
                        .font(.headline)
                    Text("Turn on Ambient Listening or record a meeting. What's said shows up here.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Load Sample Conversation") {
                        model.seedSampleConversation()
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("ambient_seed_sample_button")
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
            }
        } else {
            Section {
                ForEach(timeline) { entry in
                    switch entry {
                    case .turn(let turn):
                        turnRow(turn)
                    case .bookmark(let bookmark):
                        bookmarkRow(bookmark)
                    }
                }
            } header: {
                HStack {
                    Text("Recent")
                    Spacer()
                    Text("\(model.turns.count) turns")
                        .monospacedDigit()
                }
            }
        }
    }

    private func bookmarkRow(_ bookmark: YapMomentBookmark) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "bookmark.fill")
                .imageScale(.small)
            Text("Marked at \(bookmark.offsetLabel)")
                .font(.subheadline.weight(.medium))
                .monospacedDigit()
            Spacer()
            Text("\(bookmark.source == .meeting ? "Meeting" : "Ambient") · \(bookmark.timestamp.formatted(date: .omitted, time: .shortened))")
                .font(.footnote)
        }
        .foregroundStyle(.secondary)
        .padding(.vertical, 1)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("ambient_bookmark_row")
    }

    private func turnRow(_ turn: YapTranscriptTurn) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(turn.speaker)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(turn.source == .meeting ? "Meeting" : "Ambient") · \(turn.timestamp.formatted(date: .omitted, time: .shortened))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Text(turn.text)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)

            if !turn.soundTags.isEmpty {
                HStack(spacing: 10) {
                    ForEach(turn.soundTags) { tag in
                        HStack(spacing: 4) {
                            Image(systemName: tag.symbolName)
                                .imageScale(.small)
                            Text(tag.displayLabel)
                        }
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Quick Catch-Up Detail Sheet

struct QuickCatchUpSheetView: View {
    @EnvironmentObject private var model: YapAppModel
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Window", selection: Binding(
                        get: { model.selectedCatchUpWindow },
                        set: {
                            copied = false
                            model.setCatchUpWindow($0)
                        }
                    )) {
                        ForEach(YapCatchUpWindow.allCases) { window in
                            Text(window.displayTitle).tag(window)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                let summary = model.catchUpSummary

                Section {
                    if summary.isPrivacyLocked {
                        Label("Privacy Lock is on. Turn it off to see the summary.", systemImage: "lock.fill")
                            .foregroundStyle(.secondary)
                    } else if summary.isEmpty {
                        Text("Nothing was said in the last \(summary.window.displayTitle).")
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(summary.headline)
                                .font(.headline)
                            ForEach(Array(summary.bullets.enumerated()), id: \.offset) { _, bullet in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text("•")
                                        .foregroundStyle(.secondary)
                                    Text(bullet)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                } footer: {
                    if !summary.isPrivacyLocked, !summary.isEmpty {
                        Text(footer(for: summary))
                    }
                }

                if !summary.isPrivacyLocked, !summary.isEmpty {
                    Section {
                        Button {
                            model.copyToClipboard(summary.shareableText)
                            copied = true
                        } label: {
                            Label(copied ? "Copied" : "Copy Summary", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }

                        Button {
                            model.toggleReadAloudCatchUp()
                        } label: {
                            Label(
                                model.speechService.isSpeakingCatchUp ? "Stop Reading" : "Read Aloud",
                                systemImage: model.speechService.isSpeakingCatchUp ? "stop.circle" : "speaker.wave.2"
                            )
                        }

                        ShareLink(item: summary.shareableText) {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Quick Catch-Up")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func footer(for summary: YapCatchUpSummary) -> String {
        var parts = [summary.timeSpanDescription]
        if !summary.speakers.isEmpty {
            parts.append(summary.speakers.joined(separator: ", "))
        }
        parts.append(summary.engineDescription)
        return parts.joined(separator: " · ")
    }
}
