import SwiftUI
import YapCore

/// The meeting being recorded, as a place to work in while it runs.
///
///   Header       the clock, the microphone's level, Pause and Stop
///   Title        tap it to change it; under it, where the audio goes
///   Transcript | Notes
///   Action bar   + 12:34 (a timestamp into the notes), Bookmark, Snap
///
/// Stop saves the meeting and puts its page where this one was.
struct LiveMeetingView: View {
    @Binding var path: [YapMeetingsRoute]

    @EnvironmentObject private var model: YapAppModel
    @ObservedObject private var visual = YapVisualCaptureService.shared
    @Environment(\.colorScheme) private var scheme

    enum Tab: String, CaseIterable, Identifiable {
        case transcript = "Transcript"
        case notes = "Notes"

        var id: String { rawValue }
    }

    @State private var tab: Tab = .transcript
    @State private var titleDraft = ""
    @FocusState private var titleFocused: Bool
    @State private var notesDraft = ""
    @FocusState private var notesFocused: Bool
    @State private var saveNotesTask: Task<Void, Never>?
    /// The meeting this page is for, kept so its saved page can be opened when it stops.
    @State private var meetingID: UUID?

    private static let bottomAnchor = "live-bottom"

    var body: some View {
        Group {
            if let meeting = model.activeMeeting {
                workspace(meeting)
            } else {
                // Stopped from somewhere else: its saved page takes this one's place.
                ContentUnavailableView(
                    "Meeting Saved",
                    systemImage: "checkmark.circle",
                    description: Text("It is in your Meetings.")
                )
                .yapEditorialCanvas()
            }
        }
        .navigationTitle("Live Meeting")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            // Once per meeting: coming back from the camera keeps what was typed.
            guard let meeting = model.activeMeeting, meetingID != meeting.id else { return }
            meetingID = meeting.id
            titleDraft = meeting.title
            notesDraft = meeting.notes
        }
        .onChange(of: model.activeMeeting?.id) { _, active in
            guard active == nil, let meetingID else { return }
            path = [.meeting(YapMeetingLibrary.localID(meetingID))]
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("live_meeting")
    }

    private func workspace(_ meeting: YapMeetingSession) -> some View {
        let id = YapMeetingLibrary.localID(meeting.id)
        let turns = model.turns.filter { $0.sessionId == meeting.id }
        let marks = model.bookmarks.filter { $0.sessionId == meeting.id }.count
        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                header
                titleBlock(meeting)
                Picker("Section", selection: $tab) {
                    ForEach(Tab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("live_meeting_tabs")
            }
            .padding(.horizontal, YapEditorialPalette.margin)
            .padding(.top, 10)
            .padding(.bottom, 12)

            YapHairline(faint: true)

            switch tab {
            case .transcript:
                transcript(turns, start: meeting.startedAt)
            case .notes:
                notes(id)
            }
        }
        .yapEditorialCanvas()
        .safeAreaInset(edge: .bottom, spacing: 0) {
            actionBar(id: id, marks: marks)
        }
        .toolbar {
            // Done is in the bar, not over the keyboard: there it would sit on the action bar.
            if titleFocused || notesFocused {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        titleFocused = false
                        notesFocused = false
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("live_meeting_done")
                }
            }
        }
        .onChange(of: titleFocused) { _, focused in
            if !focused { commitTitle(meeting) }
        }
        .onChange(of: meeting.title) { _, title in
            if !titleFocused { titleDraft = title }
        }
        // "+ 12:34" writes into the notes from outside the editor.
        .onChange(of: meeting.notes) { _, stored in
            // Never over what is being typed: the editor is ahead of what is stored.
            if !notesFocused, stored != notesDraft { notesDraft = stored }
        }
        .onDisappear {
            saveNotesTask?.cancel()
            if model.activeMeeting?.id == meeting.id {
                model.setMeetingNotes(id: id, notesDraft)
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                YapPulsingDot(isActive: !model.isMeetingPaused)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(YapEditorialFormat.clock(model.meetingElapsed(at: context.date) ?? 0))
                        .font(.yap(17, .semibold, mono: true, relativeTo: .headline, limit: 1.2))
                        .foregroundStyle(YapEditorialPalette.ink)
                }
            }
            .padding(.horizontal, 11)
            .frame(minHeight: 36)
            .background(YapEditorialPalette.accent.opacity(scheme == .dark ? 0.18 : 0.12), in: Capsule())
            .overlay { Capsule().strokeBorder(YapEditorialPalette.accent.opacity(0.34), lineWidth: 0.6) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.isMeetingPaused ? "Paused" : "Recording")
            .accessibilityValue(YapEditorialFormat.clock(model.meetingElapsed() ?? 0))
            .accessibilityIdentifier("live_meeting_clock")

            YapLiveLevelBar(level: model.audioLevel, isActive: !model.isMeetingPaused, segments: 12)

            Spacer(minLength: 4)

            Button {
                YapHaptics.light()
                model.setMeetingPaused(!model.isMeetingPaused)
            } label: {
                Image(systemName: model.isMeetingPaused ? "play.fill" : "pause.fill")
                    .frame(width: 20)
            }
            .buttonStyle(YapMatteButtonStyle(height: 40))
            .accessibilityLabel(model.isMeetingPaused ? "Resume" : "Pause")
            .accessibilityIdentifier("meeting_pause_button")

            Button {
                YapHaptics.medium()
                model.toggleMeetingRecording()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "stop.fill")
                        .imageScale(.small)
                    Text("Stop")
                }
                .font(.yap(15, .semibold, relativeTo: .subheadline, limit: 1.2))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(minHeight: 40)
                .background(YapEditorialPalette.stop, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("End and Save Meeting")
            .accessibilityIdentifier("meeting_toggle_button")
        }
        .animation(.snappy(duration: 0.2), value: model.isMeetingPaused)
    }

    // MARK: - Title

    private func titleBlock(_ meeting: YapMeetingSession) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            TextField("Meeting title", text: $titleDraft)
                .font(.yap(22, .bold, relativeTo: .title2, limit: 1.3))
                .tracking(-0.4)
                .foregroundStyle(YapEditorialPalette.ink)
                .submitLabel(.done)
                .focused($titleFocused)
                .onSubmit { titleFocused = false }
                .accessibilityLabel("Meeting title")
                .accessibilityIdentifier("meeting_title_button")
            Text(routeCaption)
                .font(.yap(12, relativeTo: .caption1))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let message = model.ambientStatusMessage {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.yap(12, relativeTo: .caption1))
                    .foregroundStyle(YapTheme.danger)
            }
        }
    }

    private func commitTitle(_ meeting: YapMeetingSession) {
        let name = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            titleDraft = meeting.title
        } else {
            model.renameActiveMeeting(name)
        }
    }

    /// Where the audio goes: this iPhone's own recognizer, or a paired Mac. What is true of
    /// the connection and nothing more.
    private var routeCaption: String {
        if model.isMeetingPaused { return "Paused · nothing is being recorded" }
        if let mac = model.ambientStreamingMacName {
            return "Streaming to \(mac) over your own network"
        }
        switch model.effectiveSpeechEngine {
        case .parakeetLocal: return "On device · Parakeet · never uploaded"
        case .appleOnDevice: return "On device · Apple Speech · never uploaded"
        }
    }

    // MARK: - Transcript

    @ViewBuilder
    private func transcript(_ turns: [YapTranscriptTurn], start: Date) -> some View {
        if model.settings.privacyLockEnabled {
            VStack(spacing: 8) {
                Image(systemName: "lock.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("Hidden by Privacy Lock")
                    .font(.yap(16, .semibold, relativeTo: .headline))
                Text("The meeting is still being recorded. Its transcript is on its page once the lock is off.")
                    .font(.yap(14, relativeTo: .subheadline))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("live_meeting_locked")
        } else {
            let tints = YapSpeakerPalette.tints(for: turns.map(\.speaker))
            ScrollViewReader { scroller in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(turns) { turn in
                            MeetingTurnRow(
                                turn: turn,
                                tint: YapSpeakerPalette.tint(for: turn.speaker, in: tints),
                                stamp: YapEditorialFormat.clock(turn.timestamp.timeIntervalSince(start)),
                                onCopy: { model.copyToClipboard(turn.text) }
                            )
                        }
                        // What is being said has no words yet: it is written down when the
                        // sentence ends.
                        HStack(spacing: 8) {
                            YapAmbientCaret(animate: !model.isMeetingPaused)
                            Text(model.isMeetingPaused
                                ? "Paused"
                                : (turns.isEmpty ? "Listening. What's said shows up here." : "Listening…"))
                                .font(.yap(15, relativeTo: .subheadline))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.leading, 12)
                        .padding(.vertical, 14)
                        .id(Self.bottomAnchor)
                        .accessibilityIdentifier("live_meeting_provisional")
                    }
                    .padding(.horizontal, YapEditorialPalette.margin - 12)
                    .padding(.trailing, 12)
                }
                .onChange(of: turns.count) { _, _ in
                    withAnimation(.snappy(duration: 0.25)) {
                        scroller.scrollTo(Self.bottomAnchor, anchor: .bottom)
                    }
                }
                .onAppear {
                    scroller.scrollTo(Self.bottomAnchor, anchor: .bottom)
                }
            }
        }
    }

    // MARK: - Notes

    private func notes(_ id: String) -> some View {
        ZStack(alignment: .topLeading) {
            if notesDraft.isEmpty {
                Text("Notes for this meeting. Tap + \(YapEditorialFormat.clock(model.meetingElapsed() ?? 0)) below to start a line at the current time.")
                    .font(.yap(16, relativeTo: .body))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, YapEditorialPalette.margin + 5)
                    .padding(.vertical, 18)
                    .allowsHitTesting(false)
            }
            TextEditor(text: $notesDraft)
                .font(.yap(16, relativeTo: .body))
                .scrollContentBackground(.hidden)
                .focused($notesFocused)
                .padding(.horizontal, YapEditorialPalette.margin)
                .padding(.vertical, 10)
                .accessibilityLabel("Meeting notes")
                .accessibilityIdentifier("live_meeting_notes")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: notesDraft) { _, text in
            saveNotesTask?.cancel()
            saveNotesTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                model.setMeetingNotes(id: id, text)
            }
        }
    }

    // MARK: - Action Bar

    private func actionBar(id: String, marks: Int) -> some View {
        HStack(spacing: 8) {
            Button {
                // What is typed and not yet saved goes in first, so the stamp lands after it.
                saveNotesTask?.cancel()
                model.setMeetingNotes(id: id, notesDraft)
                if let stamped = model.stampActiveMeetingNotes() {
                    notesDraft = stamped
                }
                tab = .notes
                notesFocused = true
            } label: {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Label {
                        Text(YapEditorialFormat.clock(model.meetingElapsed(at: context.date) ?? 0))
                            .font(.yap(14, .medium, mono: true, relativeTo: .subheadline, limit: 1.2))
                    } icon: {
                        Image(systemName: "plus")
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(YapMatteButtonStyle(height: 44))
            .accessibilityLabel("Add timestamp to notes")
            .accessibilityIdentifier("live_meeting_stamp_button")

            Button {
                model.markMoment()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: marks > 0 ? "bookmark.fill" : "bookmark")
                    Text("Bookmark")
                    if marks > 0 {
                        Text("\(marks)")
                            .font(.yap(12, .semibold, mono: true, relativeTo: .caption1, limit: 1.2))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(YapEditorialPalette.ink.opacity(0.1), in: Capsule())
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(YapMatteButtonStyle(height: 44))
            .accessibilityLabel(marks > 0 ? "Bookmark, \(marks) so far" : "Bookmark")
            .accessibilityIdentifier("ambient_mark_moment_button")

            Button {
                visual.openCamera(from: .meetingsTab)
            } label: {
                Label("Snap", systemImage: "camera.viewfinder")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(YapMatteButtonStyle(height: 44))
            .accessibilityLabel("Snap Whiteboard")
            .accessibilityIdentifier("live_meeting_snap_button")
        }
        .padding(.horizontal, YapEditorialPalette.margin)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(.bar)
        .overlay(alignment: .top) { YapHairline() }
    }
}
