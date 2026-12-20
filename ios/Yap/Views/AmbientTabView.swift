import SwiftUI
import YapCore

struct AmbientTabView: View {
    @EnvironmentObject private var model: YapAppModel
    /// Photos taken in Yap. They sit in the timeline between the turns.
    @ObservedObject private var visual = YapVisualCaptureService.shared

    @State private var isConfirmingClear = false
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
        NavigationStack {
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
            controlsSection
            catchUpSection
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
                    Image(systemName: "camera")
                }
                .accessibilityLabel("Open Camera")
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
                controlLabel("Ambient Listening", detail: ambientDetail, systemImage: "ear")
            }
            .accessibilityIdentifier("ambient_toggle_button")

            // The same kind of control as the one above: on while a meeting is being recorded.
            Toggle(isOn: Binding(
                get: { model.activeMeeting != nil },
                set: { newValue in
                    if newValue != (model.activeMeeting != nil) {
                        YapHaptics.light()
                        model.toggleMeetingRecording()
                    }
                }
            )) {
                controlLabel("Record Meeting", detail: meetingDetail, systemImage: "record.circle")
            }
            .accessibilityIdentifier("meeting_toggle_button")

            if model.activeMeeting != nil {
                // The same Pause the meeting's Live Activity has.
                Button {
                    model.setMeetingPaused(!model.isMeetingPaused)
                } label: {
                    controlLabel(
                        model.isMeetingPaused ? "Resume Meeting" : "Pause Meeting",
                        detail: model.isMeetingPaused ? "Nothing is being recorded" : "Stops recording until you resume",
                        systemImage: model.isMeetingPaused ? "play.fill" : "pause.fill"
                    )
                }
                .accessibilityIdentifier("meeting_pause_button")
            }

            if model.canMarkMoment {
                Button {
                    model.markMoment()
                } label: {
                    controlLabel(
                        "Mark This Moment",
                        detail: "Adds a bookmark to the timeline",
                        systemImage: "bookmark"
                    )
                }
                .accessibilityIdentifier("ambient_mark_moment_button")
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

    /// A title over a line of detail, with a quiet symbol. Used by every row in the section
    /// so switches and buttons line up.
    private func controlLabel(_ title: String, detail: String, systemImage: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(YapTheme.textPrimary)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
        }
    }

    private var ambientDetail: String {
        guard model.isAmbientListening else { return "Keeps a rolling record of what's said" }
        return model.speechService.isAmbientCapturePaused ? "Paused while the microphone is in use" : "Listening"
    }

    private var meetingDetail: String {
        guard let meeting = model.activeMeeting else { return "Saves what's said as a meeting" }
        if model.isMeetingPaused { return "Paused" }
        return "Recording since \(meeting.startedAt.formatted(date: .omitted, time: .shortened))"
    }

    // MARK: - Quick Catch-Up

    private var catchUpSection: some View {
        Section {
            // Opens a sheet, so it is a plain button row: no chevron promising a push.
            Button {
                model.refreshCatchUp()
                model.isShowingCatchUpSheet = true
            } label: {
                controlLabel("Quick Catch-Up", detail: catchUpDetail, systemImage: "sparkles")
            }
            .accessibilityIdentifier("ambient_open_catchup_button")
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
                    Text("Recent")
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
                : "Turn on Ambient Listening or record a meeting. What's said shows up here.")
        } actions: {
            if !isCapturing {
                Button("Turn On Ambient Listening") {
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
