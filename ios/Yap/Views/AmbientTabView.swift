import SwiftUI
import YapCore

/// The Ambient tab, where Yap opens: listening and meetings first.
///
///   A paired Mac's session   only while one is running
///   Capture                  what Yap is doing, and the two or three things to do next
///   Quick tools              Quick Catch-Up for 5, 10 or 15 minutes, and the camera
///   Recent Meetings          the last three that were saved
///   Recent Moments           the timeline: turns, marked moments and photos
struct AmbientTabView: View {
    @EnvironmentObject private var model: YapAppModel
    /// Photos taken in Yap. They sit in the timeline between the turns.
    @ObservedObject private var visual = YapVisualCaptureService.shared

    @State private var path = NavigationPath()
    @State private var isConfirmingClear = false
    @State private var isRenamingMeeting = false
    @State private var meetingTitleDraft = ""
    #if DEBUG
    @State private var isConfirmingSample = false
    #endif
    /// The photo the Visual Notes widget was tapped on.
    @State private var openedPhoto: OpenedPhoto?

    private struct OpenedPhoto: Identifiable {
        let id: UUID
    }

    private var hasTimeline: Bool {
        !model.turns.isEmpty || !model.bookmarks.isEmpty || !visual.moments.isEmpty
    }

    /// The More menu only exists while it has something in it. In a release build that is
    /// Clear Timeline alone, and only once there is a timeline to clear.
    private var showsMoreMenu: Bool {
        #if DEBUG
        return true
        #else
        return hasTimeline
        #endif
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollViewReader { scroller in
                timelineList
                    // `yap://ambient?section=visuals`, and `&id=` for one photo. Asked for
                    // again when this tab is first drawn: a link that launched Yap got here
                    // before the tab did.
                    .onChange(of: model.widgetDestination, initial: true) { _, destination in
                        guard case .visualNotes(let id) = destination else { return }
                        model.widgetDestination = nil
                        open(photo: id, scroller: scroller)
                    }
            }
            // A link that leads to another tab is not left behind the photo one opened.
            .onChange(of: model.selectedTab) { _, tab in
                if tab != .ambient {
                    openedPhoto = nil
                }
            }
            // The same sheet a photo's row opens.
            .sheet(item: $openedPhoto) { photo in
                YapVisualMomentDetailView(momentID: photo.id)
                    .environmentObject(model)
            }
            .navigationDestination(for: VibeRoute.self) { route in
                switch route {
                case .day(let date):
                    VibeDayDetailView(vibes: model.vibes, date: date)
                case .meeting(let id):
                    VibeMeetingDetailView(vibes: model.vibes, id: id)
                case .allDays:
                    VibeAllDaysView(vibes: model.vibes)
                case .allMeetings:
                    VibeAllMeetingsView(vibes: model.vibes)
                case .pairMac:
                    MacSyncView()
                }
            }
            .alert("Meeting Title", isPresented: $isRenamingMeeting) {
                TextField("Title", text: $meetingTitleDraft)
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    model.renameActiveMeeting(meetingTitleDraft)
                }
            }
        }
    }

    /// Shows the photo a widget's link named. One that has been deleted since the widget
    /// was drawn, or none, brings the timeline to its newest photo.
    private func open(photo id: UUID?, scroller: ScrollViewProxy) {
        if let moment = visual.moment(id) {
            openedPhoto = OpenedPhoto(id: moment.id)
            return
        }
        openedPhoto = nil
        if let newest = visual.moments.first {
            withAnimation {
                scroller.scrollTo(newest.id, anchor: .top)
            }
        }
    }

    private var timelineList: some View {
        List {
            remoteSessionSection
            captureSection
            quickToolsSection
            AmbientRecentMeetingsSection(vibes: model.vibes, path: $path)
            timelineSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Ambient")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    visual.openCamera(from: .ambientTab)
                } label: {
                    Image(systemName: "camera.viewfinder")
                }
                .accessibilityLabel("Snap Whiteboard")
                .accessibilityIdentifier("ambient_camera_button")
            }
            if showsMoreMenu {
                ToolbarItem(placement: .topBarTrailing) {
                    moreMenu
                }
            }
        }
        .sheet(isPresented: $model.isShowingCatchUpSheet) {
            QuickCatchUpSheetView()
                .environmentObject(model)
                .presentationDetents([.medium, .large])
        }
    }

    private var moreMenu: some View {
        Menu {
            #if DEBUG
            // Debug builds only. It replaces the timeline, so it asks first when there is one.
            Button {
                if hasTimeline {
                    isConfirmingSample = true
                } else {
                    model.seedSampleConversation()
                }
            } label: {
                Label("Load Sample Conversation", systemImage: "text.bubble")
            }
            // Debug builds only: the card a paired Mac's session shows, to look at.
            Button {
                model.setSampleRemoteMacSession(model.remoteMacSession == nil ? .debugSample : nil)
            } label: {
                Label(
                    model.remoteMacSession == nil ? "Show Sample Mac Session" : "Hide Sample Mac Session",
                    systemImage: "desktopcomputer"
                )
            }
            #endif
            if hasTimeline {
                Button(role: .destructive) {
                    isConfirmingClear = true
                } label: {
                    Label("Clear Timeline", systemImage: "trash")
                }
            }
        } label: {
            // The toolbar draws its own circle around the item.
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
        .accessibilityIdentifier("ambient_more_menu")
        .confirmationDialog(
            "Clear Timeline?",
            isPresented: $isConfirmingClear,
            titleVisibility: .visible
        ) {
            Button("Clear Timeline", role: .destructive) {
                model.clearAmbientTurns()
                visual.clearTimelinePhotos()
            }
        } message: {
            Text(visual.moments.isEmpty
                ? "Every turn and marked moment is removed from this iPhone. This can't be undone."
                : "Every turn, marked moment and photo is removed from this iPhone. This can't be undone.")
        }
        #if DEBUG
        .confirmationDialog(
            "Replace Timeline with Sample?",
            isPresented: $isConfirmingSample,
            titleVisibility: .visible
        ) {
            Button("Replace Timeline", role: .destructive) {
                model.seedSampleConversation()
            }
        } message: {
            Text("The turns captured so far are overwritten by a scripted conversation. Debug builds only.")
        }
        #endif
    }

    // MARK: - A Paired Mac's Session

    /// Shown only while a paired Mac says it is listening or recording.
    @ViewBuilder
    private var remoteSessionSection: some View {
        if let remote = model.remoteMacSession {
            Section {
                RemoteMacSessionBanner(
                    session: remote,
                    privacyLockEnabled: model.settings.privacyLockEnabled,
                    mirrorState: model.remoteMacMirrorState,
                    transport: model.remoteMacTransport,
                    pendingButton: model.remoteMacPendingButton,
                    // The sample session of a debug build has no Mac to send anything to.
                    onButton: model.canControlRemoteMac ? { model.sendRemoteMacButton($0) } : nil,
                    onShowLiveActivity: model.canControlRemoteMac ? { model.showRemoteMacLiveActivity() } : nil
                )
            }
        }
    }

    // MARK: - Capture

    /// What Yap is doing, which decides what the card shows and offers.
    private enum CaptureState: Equatable {
        case idle
        case ambient
        case meeting
    }

    private var captureState: CaptureState {
        if model.activeMeeting != nil { return .meeting }
        return model.isAmbientListening ? .ambient : .idle
    }

    private var captureSection: some View {
        Section {
            VStack(spacing: 16) {
                captureStatus
                captureControls
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .animation(.snappy(duration: 0.2), value: captureState)
            .animation(.snappy(duration: 0.2), value: model.isMeetingPaused)
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if let message = model.ambientStatusMessage {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(YapTheme.danger)
                        .accessibilityIdentifier("ambient_status_message")
                }
                Text(privacyLine)
            }
        }
    }

    /// Where the audio really goes right now.
    ///
    /// It says what is true of the connection: straight to the paired Mac, over the user's
    /// own network. Yap Sync is plain HTTP with a pairing token on the local network (it is
    /// only encrypted where Tailscale carries it), so this does not call it encrypted.
    private var privacyLine: String {
        if let mac = model.ambientStreamingMacName {
            return "Streaming live audio straight to \(mac) over your own network. Falls back to this iPhone if it goes offline."
        }
        return "Audio is processed on this iPhone and is never uploaded."
    }

    // MARK: Status

    /// The glyph or the waveform, the line that says what is happening, and a quiet
    /// caption. The top slot keeps its height, so nothing jumps when the waveform arrives.
    private var captureStatus: some View {
        VStack(spacing: 6) {
            ZStack {
                switch captureState {
                case .idle:
                    Image(systemName: "waveform")
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(.secondary)
                        .transition(.opacity)
                case .ambient:
                    YapWaveformView(
                        level: model.audioLevel,
                        isActive: !model.speechService.isAmbientCapturePaused,
                        barCount: 21,
                        tint: YapTheme.textPrimary,
                        maxBarHeight: 30
                    )
                    .transition(.opacity)
                case .meeting:
                    YapWaveformView(
                        level: model.audioLevel,
                        isActive: !model.isMeetingPaused,
                        barCount: 21,
                        tint: YapTheme.textPrimary,
                        maxBarHeight: 30
                    )
                    .transition(.opacity)
                }
            }
            .frame(height: 34)
            .accessibilityHidden(true)

            switch captureState {
            case .idle:
                Text("Ready to Listen")
                    .font(.title3.weight(.semibold))
                Text(routeCaption)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            case .ambient:
                Text("Ambient Listening")
                    .font(.title3.weight(.semibold))
                ambientCaption
            case .meeting:
                meetingStatus
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    /// "On device · Parakeet", or the Mac the audio is streamed to.
    private var routeCaption: String {
        if let mac = model.ambientStreamingMacName {
            return "Streaming · \(mac)"
        }
        switch model.effectiveSpeechEngine {
        case .parakeetLocal: return "On device · Parakeet"
        case .appleOnDevice: return "On device · Apple Speech"
        }
    }

    @ViewBuilder
    private var ambientCaption: some View {
        if model.speechService.isAmbientCapturePaused {
            Text("Paused while the microphone is in use")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else if let since = model.ambientListeningSince {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text("Listening · \(YapElapsedFormat.clock(context.date.timeIntervalSince(since)))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        } else {
            Text("Listening")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// The red dot, the meeting's clock, and its title. The title can be tapped to change it.
    @ViewBuilder
    private var meetingStatus: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(YapTheme.recording)
                .frame(width: 9, height: 9)
                .opacity(model.isMeetingPaused ? 0.35 : 1)
                .accessibilityHidden(true)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(YapElapsedFormat.clock(model.meetingElapsed(at: context.date) ?? 0))
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
            }
            if model.isMeetingPaused {
                Text("Paused")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                    .transition(.opacity)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(model.isMeetingPaused ? "Meeting paused" : "Recording meeting")

        if let meeting = model.activeMeeting {
            Button {
                meetingTitleDraft = meeting.title
                isRenamingMeeting = true
            } label: {
                HStack(spacing: 4) {
                    Text(meeting.title)
                        .lineLimit(1)
                    Image(systemName: "pencil")
                        .imageScale(.small)
                        .accessibilityHidden(true)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Renames the meeting")
            .accessibilityIdentifier("meeting_title_button")
        }
    }

    // MARK: Controls

    /// Never more than three things to do, and the main one first.
    @ViewBuilder
    private var captureControls: some View {
        VStack(spacing: 10) {
            switch captureState {
            case .idle:
                Button {
                    YapHaptics.light()
                    model.toggleAmbientListening()
                } label: {
                    Label("Start Ambient Listening", systemImage: "waveform")
                }
                .buttonStyle(YapPrimaryButtonStyle())
                .accessibilityIdentifier("ambient_toggle_button")

                Button {
                    YapHaptics.light()
                    model.toggleMeetingRecording()
                } label: {
                    Label("Start Meeting", systemImage: "record.circle")
                }
                .buttonStyle(YapSecondaryButtonStyle())
                .accessibilityIdentifier("meeting_toggle_button")

            case .ambient:
                // Ambient Listening has the microphone and carries on underneath, so the
                // meeting starts without a gap in what is heard.
                Button {
                    YapHaptics.medium()
                    model.startMeetingFromAmbient()
                } label: {
                    Label("Promote to Meeting", systemImage: "record.circle")
                }
                .buttonStyle(YapPrimaryButtonStyle())
                .accessibilityIdentifier("meeting_toggle_button")

                HStack(spacing: 10) {
                    Button {
                        model.markMoment()
                    } label: {
                        Label("Mark Moment", systemImage: "bookmark")
                    }
                    .buttonStyle(YapSecondaryButtonStyle())
                    .accessibilityIdentifier("ambient_mark_moment_button")

                    Button {
                        YapHaptics.light()
                        model.toggleAmbientListening()
                    } label: {
                        Label("Stop Ambient", systemImage: "stop.fill")
                    }
                    .buttonStyle(YapSecondaryButtonStyle())
                    .accessibilityIdentifier("ambient_toggle_button")
                }

            case .meeting:
                HStack(spacing: 10) {
                    // The same Pause the meeting's Live Activity has.
                    Button {
                        YapHaptics.light()
                        model.setMeetingPaused(!model.isMeetingPaused)
                    } label: {
                        Label(
                            model.isMeetingPaused ? "Resume" : "Pause",
                            systemImage: model.isMeetingPaused ? "play.fill" : "pause.fill"
                        )
                    }
                    .buttonStyle(YapSecondaryButtonStyle())
                    .accessibilityIdentifier("meeting_pause_button")

                    Button {
                        model.markMoment()
                    } label: {
                        Label("Mark Moment", systemImage: "bookmark")
                    }
                    .buttonStyle(YapSecondaryButtonStyle())
                    .accessibilityIdentifier("ambient_mark_moment_button")
                }

                Button {
                    YapHaptics.medium()
                    model.toggleMeetingRecording()
                } label: {
                    Label {
                        Text("End & Save Meeting")
                    } icon: {
                        // The red stop square iOS uses for a recording; the button stays neutral.
                        Image(systemName: "stop.fill")
                            .foregroundStyle(YapTheme.recording)
                    }
                }
                .buttonStyle(YapSecondaryButtonStyle())
                .accessibilityIdentifier("meeting_toggle_button")
            }
        }
    }

    // MARK: - Quick Catch-Up & Snap

    private var quickToolsSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    YapRowLabel("Quick Catch-Up", systemImage: "sparkles")
                    Spacer(minLength: 8)
                    // Switching the window here redraws the line below in place: no sheet first.
                    Picker("Window", selection: Binding(
                        get: { model.selectedCatchUpWindow },
                        set: { model.setCatchUpWindow($0) }
                    )) {
                        ForEach(YapCatchUpWindow.allCases) { window in
                            Text(window.shortLabel).tag(window)
                        }
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .fixedSize()
                    .accessibilityIdentifier("ambient_catchup_window")
                }

                // Opens a sheet, so it is a plain button: no chevron promising a push.
                Button {
                    model.refreshCatchUp()
                    model.isShowingCatchUpSheet = true
                } label: {
                    Text(catchUpDetail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the full summary")
                .accessibilityIdentifier("ambient_open_catchup_button")
            }
            .padding(.vertical, 2)

            Button {
                visual.openCamera(from: .ambientTab)
            } label: {
                LabeledContent {
                    Text("OCR + timeline")
                } label: {
                    YapRowLabel("Snap Whiteboard or Slide", systemImage: "camera.viewfinder")
                        .foregroundStyle(YapTheme.textPrimary)
                }
            }
            .accessibilityIdentifier("ambient_snap_button")
        }
    }

    private var catchUpDetail: String {
        let summary = model.catchUpSummary
        if summary.isPrivacyLocked { return "Hidden by Privacy Lock" }
        if summary.isEmpty { return "Summarize the last 5, 10 or 15 minutes" }
        return summary.headline
    }

    // MARK: - Timeline

    /// Turns, marked moments and photos in one list, newest first.
    private enum TimelineEntry: Identifiable {
        case turn(YapTranscriptTurn)
        case bookmark(YapMomentBookmark)
        case photo(YapVisualMoment)

        var id: UUID {
            switch self {
            case .turn(let turn): return turn.id
            case .bookmark(let bookmark): return bookmark.id
            case .photo(let moment): return moment.id
            }
        }

        var date: Date {
            switch self {
            case .turn(let turn): return turn.timestamp
            case .bookmark(let bookmark): return bookmark.timestamp
            case .photo(let moment): return moment.capturedAt
            }
        }
    }

    private var timeline: [TimelineEntry] {
        (model.turns.map(TimelineEntry.turn)
            + model.bookmarks.map(TimelineEntry.bookmark)
            + visual.moments.map(TimelineEntry.photo))
            .sorted { $0.date > $1.date }
    }

    @ViewBuilder
    private var timelineSection: some View {
        if !hasTimeline {
            Section {
                emptyState
            }
        } else {
            Section {
                ForEach(timeline) { entry in
                    switch entry {
                    case .turn(let turn):
                        turnRow(turn)
                    case .bookmark(let bookmark):
                        bookmarkRow(bookmark)
                    case .photo(let moment):
                        YapVisualMomentRow(moment: moment)
                    }
                }
            } header: {
                HStack {
                    Text("Recent Moments")
                    Spacer()
                    Text("\(model.turns.count) turns")
                        .monospacedDigit()
                }
            }
        }
    }

    private var isCapturing: Bool {
        model.isAmbientListening || model.activeMeeting != nil
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Conversation Yet", systemImage: "waveform")
        } description: {
            Text(isCapturing
                ? "Yap is listening. What's said shows up here."
                : "Start Ambient Listening or a meeting. What's said shows up here.")
        } actions: {
            if !isCapturing {
                Button("Start Ambient Listening") {
                    YapHaptics.light()
                    model.toggleAmbientListening()
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("ambient_empty_turn_on")
            }
        }
        .accessibilityIdentifier("ambient_empty_state")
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
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                model.deleteBookmark(bookmark)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .contextMenu {
            Button(role: .destructive) {
                model.deleteBookmark(bookmark)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private func turnRow(_ turn: YapTranscriptTurn) -> some View {
        let quote = "\(turn.speaker): \(turn.text)"
        return VStack(alignment: .leading, spacing: 4) {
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

            if turn.moodTag != nil || !turn.soundTags.isEmpty {
                YapTurnPills(turn: turn)
                    .padding(.top, 2)
            }
        }
        .padding(.vertical, 2)
        .accessibilityIdentifier("ambient_turn_row")
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                model.deleteTurn(turn)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .swipeActions(edge: .leading) {
            Button {
                model.copyToClipboard(turn.text)
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
            .tint(Color(uiColor: .systemGray))
        }
        .contextMenu {
            Button {
                model.copyToClipboard(turn.text)
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
            ShareLink(item: quote)
            Button(role: .destructive) {
                model.deleteTurn(turn)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }
}

// MARK: - Recent Meetings

/// The last few meetings that were saved, with a way to all of them. Not shown until there
/// is one. A view of its own, so it follows the Vibes model and nothing else redraws for it.
private struct AmbientRecentMeetingsSection: View {
    @ObservedObject var vibes: YapVibesModel
    @Binding var path: NavigationPath

    private static let limit = 3

    /// Meetings only: an Ambient session is a moment, and is in Vibes with the others.
    private var meetings: [YapVibesMeeting] {
        vibes.snapshot.meetings.filter { !$0.isAmbient }
    }

    var body: some View {
        let meetings = meetings
        if !meetings.isEmpty {
            Section {
                ForEach(Array(meetings.prefix(Self.limit).enumerated()), id: \.element.id) { index, meeting in
                    if meeting.isLocked {
                        VibeMeetingRow(meeting: meeting)
                            .listRowInsets(EdgeInsets())
                            .accessibilityIdentifier("ambient_recent_meeting_locked")
                    } else {
                        Button {
                            path.append(VibeRoute.meeting(meeting.id))
                        } label: {
                            VibeMeetingRow(meeting: meeting)
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets())
                        .accessibilityIdentifier("ambient_recent_meeting_\(index)")
                    }
                }
            } header: {
                HStack {
                    Text("Recent Meetings")
                    Spacer()
                    if meetings.count > Self.limit {
                        Button("See All") {
                            path.append(VibeRoute.allMeetings)
                        }
                        .font(.footnote)
                        .textCase(nil)
                        .accessibilityIdentifier("ambient_recent_meetings_see_all")
                    }
                }
            }
        }
    }
}

#if DEBUG
extension YapRemoteMacSession {
    /// A session to look at the card with. Debug builds only.
    static var debugSample: YapRemoteMacSession {
        YapRemoteMacSession(
            macID: UUID(),
            macName: "Mac Studio",
            status: YapRemoteMacStatus(
                macName: "Mac Studio",
                mode: .meeting,
                startedAt: Date().addingTimeInterval(-862).timeIntervalSince1970,
                markCount: 2,
                recentLine: "Let's lock the scope for Friday and ship the keyboard first.",
                updatedAt: Date().timeIntervalSince1970
            )
        )
    }
}
#endif

// MARK: - Mood & Sound Pills

/// The mood read off a turn and the sounds heard with it, as small gray capsules under the
/// text. Deliberately quiet: system fill, secondary text, no color.
struct YapTurnPills: View {
    let turn: YapTranscriptTurn

    var body: some View {
        YapFlowLayout(spacing: 6) {
            if let mood = turn.moodTag {
                pill(mood.displayLabel, systemImage: mood.symbolName)
                    .accessibilityLabel(moodAccessibilityLabel(mood))
                    .accessibilityIdentifier("ambient_mood_pill")
            }
            ForEach(turn.soundTags) { tag in
                pill(tag.displayLabel, systemImage: tag.symbolName)
                    .accessibilityLabel(tag.isAcoustic ? "Sound: \(tag.displayLabel)" : tag.displayLabel)
                    .accessibilityIdentifier(tag.isAcoustic ? "ambient_sound_pill" : "ambient_tag_pill")
            }
        }
    }

    private func moodAccessibilityLabel(_ mood: YapMoodTag) -> String {
        guard let confidence = turn.moodConfidence else { return "Mood: \(mood.displayLabel)" }
        return "Mood: \(mood.displayLabel), \(Int((confidence * 100).rounded())) percent sure"
    }

    private func pill(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .imageScale(.small)
            Text(title)
                .lineLimit(1)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        .accessibilityElement(children: .ignore)
    }
}

/// Lays its children out left to right and wraps onto another line when they run out of
/// room, so a turn with several pills never pushes one off the edge at larger text sizes.
struct YapFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(
            width: proposal.width ?? rows.map(\.width).max() ?? 0,
            height: rows.last.map { $0.y + $0.height } ?? 0
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(subviews, width: bounds.width) {
            for item in row.items {
                subviews[item.index].place(
                    at: CGPoint(x: bounds.minX + item.x, y: bounds.minY + row.y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(item.size)
                )
            }
        }
    }

    private struct Row {
        var items: [(index: Int, x: CGFloat, size: CGSize)] = []
        var y: CGFloat = 0
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            let x = current.items.isEmpty ? 0 : current.width + spacing
            if !current.items.isEmpty, x + size.width > width {
                rows.append(current)
                current = Row(y: current.y + current.height + spacing)
                current.items.append((index, 0, size))
                current.width = size.width
                current.height = size.height
            } else {
                current.items.append((index, x, size))
                current.width = x + size.width
                current.height = max(current.height, size.height)
            }
        }
        if !current.items.isEmpty {
            rows.append(current)
        }
        return rows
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
