import SwiftUI
import YapCore

/// One meeting, wherever it was recorded: opened from the Meetings list, from Vibes, and
/// from a meeting's row on the Ambient timeline.
///
///   Crown     the cover washed across the top, behind the navigation bar
///   Hero      the sleeve, the title (tap it to change it), who and how long, the mood
///   Deck      the mood ribbon over the meeting's length, talk balance, sounds
///   Brief · Transcript · Moments & Notes
///
/// A meeting recorded here has its transcript, marks and photos. One from the Mac has what
/// the Mac sent with its Vibes: the summary, the highlights and the moods.
struct MeetingDetailView: View {
    let meetingID: String

    @EnvironmentObject private var model: YapAppModel
    @EnvironmentObject private var library: YapEditorialLibraryModel
    @ObservedObject private var visual = YapVisualCaptureService.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    enum Tab: String, CaseIterable, Identifiable {
        case brief = "Brief"
        case transcript = "Transcript"
        case moments = "Moments & Notes"

        var id: String { rawValue }
    }

    @State private var tab: Tab = .brief
    @State private var titleDraft = ""
    @FocusState private var titleFocused: Bool
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    /// Which of the search's matches the arrows are on.
    @State private var matchIndex = 0
    /// The turn a mark or a brief line led to: it gets the rail until another is chosen.
    @State private var focusedTurn: UUID?
    @State private var notesDraft = ""
    @FocusState private var notesFocused: Bool
    /// The notes on screen are this meeting's, and may be saved over what is stored.
    @State private var notesLoaded = false
    @State private var saveNotesTask: Task<Void, Never>?
    @State private var viewing: YapVisualMoment?
    @State private var isConfirmingDelete = false
    @State private var toast: String?

    private var isPrivacyLocked: Bool {
        model.settings.privacyLockEnabled
    }

    var body: some View {
        let entry = library.entry(meetingID)
        Group {
            if let entry, !entry.isLocked {
                page(entry)
            } else if entry != nil {
                // Locked while it was open: nothing of it stays on screen.
                ContentUnavailableView(
                    "Locked Moment",
                    systemImage: "lock.fill",
                    description: Text("This moment is kept private.")
                )
                .yapEditorialCanvas()
            } else {
                ContentUnavailableView(
                    "No Longer Here",
                    systemImage: "waveform",
                    description: Text("This meeting is not on this iPhone any more.")
                )
                .yapEditorialCanvas()
            }
        }
        .navigationTitle(entry?.isAmbient == true ? "Moment" : "Meeting")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("meeting_detail")
    }

    // MARK: - Page

    private func page(_ entry: YapMeetingLibraryEntry) -> some View {
        let tints = YapSpeakerPalette.tints(for: entry.speakers)
        return ScrollViewReader { scroller in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18, pinnedViews: [.sectionHeaders]) {
                    hero(entry, tints: tints)
                    deck(entry)

                    if isPrivacyLocked {
                        Label("What was said is hidden while Privacy Lock is on: the brief, the transcript and the notes.", systemImage: "lock.fill")
                            .font(.yap(14, relativeTo: .subheadline))
                            .foregroundStyle(.secondary)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .yapEditorialCard()
                            .accessibilityIdentifier("meeting_detail_locked_note")
                    } else {
                        // The three tabs stay under the bar while what they show scrolls.
                        Section {
                            switch tab {
                            case .brief:
                                MeetingBriefSection(entry: entry, photos: photos(of: entry), viewing: $viewing) { turn in
                                    jump(to: turn, scroller: scroller)
                                }
                            case .transcript:
                                transcript(entry, tints: tints, scroller: scroller)
                            case .moments:
                                momentsAndNotes(entry, scroller: scroller)
                            }
                        } header: {
                            tabBar
                        }
                    }
                }
                .padding(.horizontal, YapEditorialPalette.margin)
                .padding(.top, 6)
                .padding(.bottom, 36)
            }
            .coordinateSpace(name: Self.scrollSpace)
            .scrollDismissesKeyboard(.interactively)
        }
        .background(alignment: .top) {
            ZStack(alignment: .top) {
                YapEditorialPalette.canvas
                YapCoverCrownBackdrop(
                    seed: entry.id,
                    title: entry.title,
                    reference: entry.vibes?.artwork,
                    palette: entry.vibes?.palette
                )
            }
            .ignoresSafeArea()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                // While something is being typed, the way to finish; otherwise the menu.
                if titleFocused || searchFocused || notesFocused {
                    Button("Done") {
                        titleFocused = false
                        searchFocused = false
                        notesFocused = false
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("meeting_detail_done")
                } else {
                    menu(entry)
                }
            }
        }
        .overlay(alignment: .top) {
            if let toast {
                YapEditorialToast(message: toast)
                    .padding(.top, 6)
            }
        }
        .animation(.snappy(duration: 0.2), value: toast)
        .sheet(item: $viewing) { moment in
            YapVisualMomentDetailView(momentID: moment.id)
                .environmentObject(model)
        }
        .confirmationDialog("Delete Meeting?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
            Button("Delete Meeting", role: .destructive) {
                model.deleteMeeting(id: entry.id)
                dismiss()
            }
        } message: {
            Text("The meeting, its transcript and its marked moments are removed from this iPhone. This can't be undone.")
        }
        .onAppear {
            // Coming back from a photo's sheet must not put the stored notes over what
            // was typed a moment ago.
            if !titleFocused { titleDraft = entry.title }
            if !notesLoaded { loadNotes(entry) }
        }
        .onChange(of: entry.title) { _, title in
            if !titleFocused { titleDraft = title }
        }
        .onChange(of: titleFocused) { _, focused in
            if !focused { commitTitle(entry) }
        }
        .onChange(of: isPrivacyLocked) { _, locked in
            // The lock takes the notes off the screen; unlocked, they are read again.
            if locked {
                // What was typed a moment ago is saved before it is taken off the screen.
                saveNotesTask?.cancel()
                if notesLoaded {
                    model.setMeetingNotes(id: entry.id, notesDraft)
                }
                notesLoaded = false
                notesDraft = ""
            }
        }
        .onChange(of: entry.notes) { _, _ in
            if !notesLoaded { loadNotes(entry) }
        }
        .onDisappear {
            saveNotesTask?.cancel()
            saveNotes(entry.id)
        }
    }

    private static let scrollSpace = "meeting-detail-scroll"

    /// Brief, Transcript, Moments & Notes. Where it rests in the page it has nothing behind
    /// it; once it is held under the bar it gets the canvas, so what scrolls beneath it
    /// does not show through.
    private var tabBar: some View {
        Picker("Section", selection: $tab) {
            ForEach(Tab.allCases) { tab in
                Text(tab.rawValue).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .padding(.vertical, 8)
        .background {
            GeometryReader { proxy in
                let isHeld = proxy.frame(in: .named(Self.scrollSpace)).minY <= 1
                YapEditorialPalette.canvas
                    .opacity(isHeld ? 1 : 0)
                    .padding(.horizontal, -YapEditorialPalette.margin)
                    .overlay(alignment: .bottom) {
                        YapHairline(faint: true)
                            .opacity(isHeld ? 1 : 0)
                            .padding(.horizontal, -YapEditorialPalette.margin)
                    }
            }
        }
        .padding(.vertical, -8)
        .accessibilityIdentifier("meeting_detail_tabs")
    }

    private func photos(of entry: YapMeetingLibraryEntry) -> [YapVisualMoment] {
        guard !isPrivacyLocked, let uuid = entry.uuid else { return [] }
        return visual.moments.filter { $0.meetingId == uuid }.sorted { $0.capturedAt < $1.capturedAt }
    }

    private func show(_ message: String) {
        toast = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            if toast == message { toast = nil }
        }
    }

    // MARK: - Hero

    private func hero(_ entry: YapMeetingLibraryEntry, tints: [String: YapSpeakerTint]) -> some View {
        HStack(alignment: .top, spacing: 14) {
            YapEditorialCoverSleeve(
                seed: entry.id,
                title: entry.title,
                reference: entry.vibes?.artwork,
                palette: entry.vibes?.palette,
                style: .heroMedium,
                glyph: entry.isAmbient ? "waveform" : nil
            )

            VStack(alignment: .leading, spacing: 6) {
                TextField("Title", text: $titleDraft, axis: .vertical)
                    .font(.yap(22, .bold, relativeTo: .title2, limit: 1.3))
                    .tracking(-0.4)
                    .foregroundStyle(YapEditorialPalette.ink)
                    .lineLimit(1...3)
                    .submitLabel(.done)
                    .focused($titleFocused)
                    .onChange(of: titleDraft) { _, text in
                        // Return on a title that can wrap is Done, not a new line.
                        if text.contains("\n") {
                            titleDraft = text.replacingOccurrences(of: "\n", with: " ")
                            titleFocused = false
                        }
                    }
                    .accessibilityLabel("Meeting title")
                    .accessibilityHint("Double tap to rename")
                    .accessibilityIdentifier("meeting_detail_title")

                Text(meta(entry))
                    .font(.yap(12, relativeTo: .caption1).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if !entry.speakers.isEmpty, !isPrivacyLocked {
                    YapSpeakerLegend(speakers: entry.speakers, tints: tints)
                        .padding(.top, 1)
                }

                HStack(spacing: 6) {
                    if let mood = entry.vibeMood {
                        // The same color the mood has on the ribbon under it.
                        YapEditorialTag(
                            title: mood.label,
                            dot: YapEditorialPalette.meetingMood(mood, scheme).opacity(mood == .neutral ? 0.3 : 1)
                        )
                    }
                    if let chill = entry.vibes?.chillScore {
                        YapEditorialTag(title: "\(chill) Chill")
                            .accessibilityLabel("Chill score \(chill)")
                    }
                    YapEditorialTag(
                        title: entry.source == .mac ? "From Mac" : "This iPhone",
                        systemImage: entry.source == .mac ? "desktopcomputer" : "iphone"
                    )
                }
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 8)
    }

    /// "Dec 20, 2:15 PM · 24:10 · 3 speakers · 3,120 words".
    private func meta(_ entry: YapMeetingLibraryEntry) -> String {
        var parts = [entry.startedAt.formatted(.dateTime.month(.abbreviated).day().hour().minute())]
        if entry.durationSeconds > 0 { parts.append(YapEditorialFormat.clock(entry.durationSeconds)) }
        if entry.speakerCount > 0 { parts.append(YapEditorialFormat.count(entry.speakerCount, "speaker")) }
        if entry.wordCount > 0 { parts.append(YapEditorialFormat.words(entry.wordCount)) }
        return parts.joined(separator: " · ")
    }

    private func commitTitle(_ entry: YapMeetingLibraryEntry) {
        let name = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            titleDraft = entry.title
            return
        }
        if name != entry.title {
            model.renameMeeting(id: entry.id, to: name)
        }
    }

    private func menu(_ entry: YapMeetingLibraryEntry) -> some View {
        Menu {
            if !isPrivacyLocked {
                if !entry.brief.isEmpty {
                    Button {
                        model.copyToClipboard(entry.shareableBrief)
                        show("Brief Copied")
                    } label: {
                        Label("Copy Brief", systemImage: "doc.on.doc")
                    }
                }
                if entry.hasTranscript {
                    Button {
                        model.copyToClipboard(entry.transcriptText)
                        show("Transcript Copied")
                    } label: {
                        Label("Copy Transcript", systemImage: "text.quote")
                    }
                }
                if entry.hasTranscript || !entry.brief.isEmpty {
                    ShareLink(item: entry.hasTranscript
                        ? entry.shareableBrief + "\n\n" + entry.transcriptText
                        : entry.shareableBrief)
                }
            }
            Button {
                titleFocused = true
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            if entry.session != nil {
                Button(role: .destructive) {
                    isConfirmingDelete = true
                } label: {
                    Label("Delete Meeting", systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
        .accessibilityIdentifier("meeting_detail_menu")
    }

    // MARK: - Mood & Activity Deck

    private func bands(_ entry: YapMeetingLibraryEntry) -> [YapMoodBand] {
        if let vibes = entry.vibes {
            let timed = YapMoodRibbon.bands(samples: vibes.moodTimeline, duration: entry.durationSeconds)
            return timed.isEmpty ? YapMoodRibbon.bands(shares: vibes.moods) : timed
        }
        guard let first = entry.turns.first?.timestamp else { return [] }
        return YapMoodRibbon.bands(
            turns: entry.turns, start: first, end: first.addingTimeInterval(entry.durationSeconds)
        )
    }

    @ViewBuilder
    private func deck(_ entry: YapMeetingLibraryEntry) -> some View {
        let bands = bands(entry)
        let speaking = entry.vibes?.speakingSeconds ?? 0
        let listening = entry.vibes?.listeningSeconds ?? 0
        let sounds = entry.vibes?.sounds ?? []
        if !bands.isEmpty || speaking + listening > 0 || !sounds.isEmpty {
            // The card takes its wash from the cover: the painted one's own colors, or the
            // gradient the sleeve wears until there is one.
            let painted = entry.vibes?.artwork != nil ? entry.vibes?.palette : nil
            let palette = painted ?? YapCuratedCovers.triad(forID: entry.id, title: entry.title).palette
            // A painted cover lends its colors to the ribbon; without one the moods keep theirs.
            let tint: YapEditorialMoodRibbon.Tint = painted != nil ? .cover(palette) : .meeting
            VStack(alignment: .leading, spacing: 14) {
                if !bands.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        YapEditorialMoodRibbon(bands: bands, height: 8, tint: tint)
                        HStack {
                            Text(YapEditorialFormat.clock(0))
                            Spacer()
                            Text(YapEditorialFormat.clock(entry.durationSeconds))
                        }
                        .font(.yap(11, mono: true, relativeTo: .caption2, limit: 1.25))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                        if tint == .meeting {
                            YapMoodLegend(moods: bands.compactMap(\.mood), tint: .meeting)
                        } else if let shares = entry.vibes?.moods, !shares.isEmpty {
                            // The cover's colors say when, not which: the moods are named in words.
                            Text(shares.prefix(3).map { "\($0.label) \($0.fraction.formatted(.percent.precision(.fractionLength(0))))" }.joined(separator: " · "))
                                .font(.yap(12, relativeTo: .caption1).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Mood over the meeting")
                }

                if speaking + listening > 0 {
                    MeetingTalkBalance(speakingSeconds: speaking, listeningSeconds: listening)
                }

                if !sounds.isEmpty {
                    VibeFlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(sounds) { sound in
                            YapEditorialTag(
                                title: sound.count > 1 ? "\(sound.label) \(sound.count)" : sound.label,
                                systemImage: VibeFormat.symbol(for: sound)
                            )
                            .accessibilityLabel(sound.count > 1 ? "\(sound.label), heard \(sound.count) times" : sound.label)
                        }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .yapEditorialCard(wash: palette.dominant.color)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("meeting_detail_deck")
        }
    }

    // MARK: - Transcript

    private func matches(_ entry: YapMeetingLibraryEntry) -> [UUID] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        return entry.turns.filter {
            $0.text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                || $0.speaker.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }.map(\.id)
    }

    @ViewBuilder
    private func transcript(
        _ entry: YapMeetingLibraryEntry, tints: [String: YapSpeakerTint], scroller: ScrollViewProxy
    ) -> some View {
        if entry.hasTranscript {
            let found = matches(entry)
            let marked = Set(model.bookmarks
                .filter { $0.sessionId != nil && $0.sessionId == entry.uuid }
                .compactMap { YapMeetingLibrary.turn(for: $0, in: entry.turns)?.id })
            let start = entry.session?.startedAt ?? entry.turns.first?.timestamp ?? entry.startedAt

            VStack(alignment: .leading, spacing: 10) {
                YapEditorialSearchField(prompt: "Search this transcript", text: $query, isFocused: $searchFocused)
                    .accessibilityIdentifier("meeting_transcript_search")
                if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    HStack(spacing: 4) {
                        Text(found.isEmpty ? "No matches" : "\(min(matchIndex, found.count - 1) + 1) of \(found.count)")
                            .font(.yap(12, mono: true, relativeTo: .caption1, limit: 1.25))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            step(-1, in: found, scroller: scroller)
                        } label: {
                            Image(systemName: "chevron.up").frame(width: 40, height: 34)
                        }
                        .accessibilityLabel("Previous Match")
                        Button {
                            step(1, in: found, scroller: scroller)
                        } label: {
                            Image(systemName: "chevron.down").frame(width: 40, height: 34)
                        }
                        .accessibilityLabel("Next Match")
                    }
                    .buttonStyle(YapQuietActionStyle(emphasized: true))
                    .disabled(found.isEmpty)
                }
            }
            .onChange(of: query) { _, _ in
                matchIndex = 0
                focusedTurn = nil
            }

            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(entry.turns) { turn in
                    MeetingTurnRow(
                        turn: turn,
                        tint: YapSpeakerPalette.tint(for: turn.speaker, in: tints),
                        stamp: YapEditorialFormat.clock(turn.timestamp.timeIntervalSince(start)),
                        rail: rail(turn.id, found: found),
                        isMarked: marked.contains(turn.id),
                        onCopy: {
                            model.copyToClipboard(turn.text)
                            show("Copied")
                        }
                    )
                    .id(turn.id)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("meeting_transcript")
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Label {
                    Text(entry.source == .mac
                        ? "Full transcript lives on your Mac — showing synced summary, highlights & mood timeline."
                        : "This meeting's transcript is no longer on this iPhone. Its summary and moods are kept.")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: entry.source == .mac ? "desktopcomputer" : "clock.arrow.circlepath")
                }
                .font(.yap(14, relativeTo: .subheadline))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("meeting_transcript_on_mac_note")

                let highlights = entry.vibes?.highlights ?? []
                if !highlights.isEmpty {
                    YapHairline(faint: true)
                    YapEditorialSectionHeader(title: "Highlights", count: highlights.count)
                    ForEach(Array(highlights.enumerated()), id: \.offset) { _, highlight in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Circle()
                                .fill(Color.secondary.opacity(0.6))
                                .frame(width: 5, height: 5)
                                .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                                .accessibilityHidden(true)
                            Text(highlight)
                                .font(.yap(15, relativeTo: .subheadline))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .yapEditorialCard()
        }
    }

    private func rail(_ id: UUID, found: [UUID]) -> MeetingTurnRow.Rail? {
        if focusedTurn == id { return .focused }
        return found.contains(id) ? .match : nil
    }

    private func step(_ by: Int, in found: [UUID], scroller: ScrollViewProxy) {
        guard !found.isEmpty else { return }
        matchIndex = (min(matchIndex, found.count - 1) + by + found.count) % found.count
        focusedTurn = found[matchIndex]
        withAnimation(.snappy(duration: 0.25)) {
            scroller.scrollTo(found[matchIndex], anchor: .center)
        }
    }

    /// Opens the transcript on one turn: from a mark, or from a line of the brief.
    private func jump(to turn: UUID, scroller: ScrollViewProxy) {
        YapHaptics.light()
        query = ""
        tab = .transcript
        focusedTurn = turn
        Task { @MainActor in
            // The transcript has to be laid out before it can be scrolled.
            try? await Task.sleep(for: .milliseconds(120))
            withAnimation(.snappy(duration: 0.3)) {
                scroller.scrollTo(turn, anchor: .center)
            }
        }
    }

    // MARK: - Moments & Notes

    @ViewBuilder
    private func momentsAndNotes(_ entry: YapMeetingLibraryEntry, scroller: ScrollViewProxy) -> some View {
        let marks = model.bookmarks
            .filter { $0.sessionId != nil && $0.sessionId == entry.uuid }
            .sorted { $0.offsetSeconds < $1.offsetSeconds }
        let photos = photos(of: entry)

        // An Ambient moment's marks are on the Ambient timeline, on the moment itself.
        if !entry.isAmbient {
            VStack(alignment: .leading, spacing: 10) {
                YapEditorialSectionHeader(title: "Bookmarks", count: marks.isEmpty ? nil : marks.count)
                if marks.isEmpty {
                    Text(entry.source == .mac
                        ? "Moments marked on your Mac stay with the recording there."
                        : "Tap Bookmark while a meeting is recording to mark a moment worth coming back to.")
                        .font(.yap(14, relativeTo: .subheadline))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VibeFlowLayout(spacing: 8, lineSpacing: 8) {
                        ForEach(marks) { mark in
                            let turn = YapMeetingLibrary.turn(for: mark, in: entry.turns)
                            Button {
                                if let turn { jump(to: turn.id, scroller: scroller) }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "bookmark.fill")
                                        .imageScale(.small)
                                        .foregroundStyle(YapEditorialPalette.ochre)
                                    Text("[\(mark.offsetLabel)]")
                                        .font(.yap(13, .medium, mono: true, relativeTo: .footnote, limit: 1.25))
                                }
                            }
                            .buttonStyle(YapChipButtonStyle(selected: false))
                            .disabled(turn == nil)
                            .accessibilityLabel("Bookmark at \(mark.offsetLabel)")
                            .accessibilityHint(turn == nil ? "" : "Shows this moment in the transcript")
                            .contextMenu {
                                Button(role: .destructive) {
                                    model.deleteBookmark(mark)
                                } label: {
                                    Label("Remove Bookmark", systemImage: "bookmark.slash")
                                }
                            }
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("meeting_bookmarks")
                }
            }
        }

        if !photos.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                YapEditorialSectionHeader(title: "Whiteboards & Slides", count: photos.count)
                ForEach(photos) { photo in
                    MeetingVisualCard(moment: photo) { viewing = photo }
                }
            }
        }

        VStack(alignment: .leading, spacing: 8) {
            YapEditorialSectionHeader(title: "Notes")
            ZStack(alignment: .topLeading) {
                if notesDraft.isEmpty {
                    Text("Write anything worth keeping. It is saved as you type.")
                        .font(.yap(15, relativeTo: .subheadline))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 16)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $notesDraft)
                    .font(.yap(15, relativeTo: .subheadline))
                    .scrollContentBackground(.hidden)
                    .focused($notesFocused)
                    .frame(minHeight: 180)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .accessibilityLabel("Meeting notes")
                    .accessibilityIdentifier("meeting_notes_editor")
            }
            .yapEditorialCard()
            .onChange(of: notesDraft) { _, _ in
                guard notesLoaded else { return }
                saveNotesTask?.cancel()
                let id = entry.id
                saveNotesTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(600))
                    guard !Task.isCancelled else { return }
                    saveNotes(id)
                }
            }
            if entry.source == .mac {
                Text("Kept on this iPhone. Notes written here are not sent to your Mac.")
                    .font(.yap(12, relativeTo: .caption1))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func loadNotes(_ entry: YapMeetingLibraryEntry) {
        // Under the lock the entry has no notes in it; an empty editor saved over them
        // would erase what was written.
        guard !isPrivacyLocked else { return }
        notesDraft = entry.notes
        notesLoaded = true
    }

    private func saveNotes(_ id: String) {
        guard notesLoaded, !isPrivacyLocked else { return }
        model.setMeetingNotes(id: id, notesDraft)
    }
}

// MARK: - Talk Balance

/// How the time split between you and everyone else: one bar, both ends named. Your share
/// is the caret orange.
struct MeetingTalkBalance: View {
    let speakingSeconds: Double
    let listeningSeconds: Double

    var body: some View {
        let total = speakingSeconds + listeningSeconds
        VStack(spacing: 6) {
            GeometryReader { proxy in
                let share = total > 0 ? CGFloat(speakingSeconds / total) : 0.5
                let width = max(0, proxy.size.width - 2)
                HStack(spacing: 2) {
                    Capsule()
                        .fill(YapEditorialPalette.accent)
                        .frame(width: max(speakingSeconds > 0 ? 6 : 0, width * share))
                    Capsule()
                        .fill(YapEditorialPalette.control)
                }
            }
            .frame(height: 6)
            HStack {
                label("Speaking", speakingSeconds, .leading)
                Spacer(minLength: 12)
                label("Listening", listeningSeconds, .trailing)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Talk balance: speaking \(VibeFormat.duration(speakingSeconds)), listening \(VibeFormat.duration(listeningSeconds))")
    }

    private func label(_ title: String, _ seconds: Double, _ alignment: HorizontalAlignment) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .foregroundStyle(.secondary)
            Text(VibeFormat.duration(seconds))
                .fontWeight(.medium)
                .monospacedDigit()
        }
        .font(.yap(12, relativeTo: .caption1))
    }
}

// MARK: - Brief

/// The summary, what was decided, what there is to do, what is still open, and the photos
/// taken while it was being said.
private struct MeetingBriefSection: View {
    let entry: YapMeetingLibraryEntry
    let photos: [YapVisualMoment]
    @Binding var viewing: YapVisualMoment?
    /// Shows a line's turn in the transcript.
    let onOpenTurn: (UUID) -> Void

    @EnvironmentObject private var model: YapAppModel

    var body: some View {
        let brief = entry.brief
        if brief.isEmpty, photos.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Nothing to Brief Yet")
                    .font(.yap(16, .semibold, relativeTo: .headline))
                Text(entry.hasTranscript
                    ? "No decision, action item or open question was heard in this meeting. The transcript has everything that was said."
                    : "This meeting has no summary yet. It appears here once your Mac has written one and synced.")
                    .font(.yap(14, relativeTo: .subheadline))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .yapEditorialCard()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("meeting_brief_empty")
        } else {
            VStack(alignment: .leading, spacing: 20) {
                if let summary = brief.summary {
                    VStack(alignment: .leading, spacing: 8) {
                        YapEditorialSectionHeader(title: "Summary")
                        Text(summary)
                            .font(.yap(16, relativeTo: .body))
                            .lineSpacing(3)
                            .foregroundStyle(YapEditorialPalette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("meeting_brief_summary")
                    }
                }

                if !brief.decisions.isEmpty {
                    section("Decisions", count: brief.decisions.count) {
                        ForEach(brief.decisions) { item in
                            line(item) {
                                Image(systemName: "checkmark.seal.fill")
                                    .font(.yap(13, relativeTo: .footnote, limit: 1.2))
                                    .foregroundStyle(YapEditorialPalette.ink.opacity(0.7))
                            }
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("meeting_brief_decisions")
                }

                if !brief.actions.isEmpty {
                    let done = brief.actions.filter { model.isActionCompleted($0.id) }.count
                    section("Action Items", count: brief.actions.count, trailing: done > 0 ? "\(done) done" : nil) {
                        ForEach(brief.actions) { item in
                            MeetingActionRow(item: item, onOpenTurn: onOpenTurn)
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("meeting_brief_actions")
                }

                if !brief.questions.isEmpty {
                    section("Open Questions", count: brief.questions.count) {
                        ForEach(brief.questions) { item in
                            line(item) {
                                Circle()
                                    .strokeBorder(YapEditorialPalette.ochre, lineWidth: 1.5)
                                    .frame(width: 11, height: 11)
                            }
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("meeting_brief_questions")
                }

                if !brief.keyPoints.isEmpty {
                    section("Key Points", count: brief.keyPoints.count) {
                        ForEach(Array(brief.keyPoints.enumerated()), id: \.offset) { _, point in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Circle()
                                    .fill(Color.secondary.opacity(0.6))
                                    .frame(width: 5, height: 5)
                                    .frame(width: 16)
                                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                                    .accessibilityHidden(true)
                                Text(point)
                                    .font(.yap(15, relativeTo: .subheadline))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.vertical, 7)
                        }
                    }
                }

                if !photos.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        YapEditorialSectionHeader(title: "Whiteboards & Slides", count: photos.count)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(photos) { photo in
                                    Button {
                                        viewing = photo
                                    } label: {
                                        VStack(alignment: .leading, spacing: 5) {
                                            YapVisualThumbnail(moment: photo, side: 112, cornerRadius: 10)
                                            Text(photo.kind.displayLabel)
                                                .font(.yap(12, .medium, relativeTo: .caption1, limit: 1.2))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("\(photo.kind.displayLabel), \(photo.capturedAt.formatted(date: .omitted, time: .shortened))")
                                    .accessibilityHint("Shows the photo")
                                }
                            }
                        }
                        .scrollClipDisabled()
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("meeting_brief_visuals")
                }
            }
        }
    }

    private func section<Rows: View>(
        _ title: String, count: Int, trailing: String? = nil, @ViewBuilder rows: () -> Rows
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                YapEditorialSectionHeader(title: title, count: count)
                if let trailing {
                    Text(trailing)
                        .font(.yap(12, mono: true, relativeTo: .caption1, limit: 1.25))
                        .foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                rows()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .yapEditorialCard()
        }
    }

    /// A decision or a question: its mark, the words, and who said them. With the
    /// transcript here, a tap shows the turn it was read off.
    @ViewBuilder
    private func line<Mark: View>(_ item: YapBriefItem, @ViewBuilder mark: () -> Mark) -> some View {
        let row = HStack(alignment: .firstTextBaseline, spacing: 10) {
            mark()
                .frame(width: 16)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                .accessibilityHidden(true)
            MeetingBriefText(item: item, isDone: false)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        if let turn = item.turnID {
            Button {
                onOpenTurn(turn)
            } label: {
                row
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows it in the transcript")
        } else {
            row.accessibilityElement(children: .combine)
        }
    }
}

/// The words of a brief line, and who said them when that is known.
private struct MeetingBriefText: View {
    let item: YapBriefItem
    let isDone: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.text)
                .font(.yap(15, relativeTo: .subheadline))
                .strikethrough(isDone, color: .secondary)
                .foregroundStyle(isDone ? Color.secondary : YapEditorialPalette.ink)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            if let speaker = item.speaker, !YapEditorialFormat.isGenericSpeaker(speaker) {
                Text(speaker)
                    .font(.yap(12, relativeTo: .caption1))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One thing to do, with a box to tick. Ticked, it stays where it is and is struck through.
private struct MeetingActionRow: View {
    let item: YapBriefItem
    let onOpenTurn: (UUID) -> Void

    @EnvironmentObject private var model: YapAppModel

    var body: some View {
        let done = model.isActionCompleted(item.id)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button {
                model.toggleActionCompleted(item.id)
            } label: {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .font(.yap(20, relativeTo: .title3, limit: 1.2))
                    .foregroundStyle(done ? YapTheme.success : Color.secondary)
                    .frame(width: 30, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 12 }
            .accessibilityLabel(done ? "Done" : "Not done")
            .accessibilityHint("Double tap to change")
            .accessibilityIdentifier("meeting_action_checkbox")

            if let turn = item.turnID {
                Button {
                    onOpenTurn(turn)
                } label: {
                    MeetingBriefText(item: item, isDone: done)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows it in the transcript")
            } else {
                MeetingBriefText(item: item, isDone: done)
            }
        }
        .padding(.vertical, 3)
        .animation(.snappy(duration: 0.18), value: done)
    }
}

// MARK: - Transcript Turn

/// One turn of a transcript: the speaker's dot and name in their color, when it was said,
/// and the words. A turn a search or a mark points at carries a 2 pt rail down its side.
struct MeetingTurnRow: View {
    enum Rail {
        /// The search found it.
        case match
        /// The one a mark, a brief line or the search's arrows landed on.
        case focused
    }

    let turn: YapTranscriptTurn
    let tint: YapSpeakerTint
    /// "14:22", from the start of the meeting.
    let stamp: String
    var rail: Rail? = nil
    var isMarked = false
    var onCopy: (() -> Void)? = nil

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(railColor)
                .frame(width: 2)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Circle()
                        .fill(tint.fillColor)
                        .frame(width: 6, height: 6)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 3 }
                        .accessibilityHidden(true)
                    Text(turn.speaker)
                        .font(.yap(13, .semibold, relativeTo: .footnote))
                        .foregroundStyle(tint.textColor(scheme))
                    Text(stamp)
                        .font(.yap(11, mono: true, relativeTo: .caption2, limit: 1.25))
                        .foregroundStyle(.tertiary)
                    if isMarked {
                        Image(systemName: "bookmark.fill")
                            .font(.yap(10, relativeTo: .caption2, limit: 1.2))
                            .foregroundStyle(YapEditorialPalette.ochre)
                            .accessibilityLabel("Bookmarked")
                    }
                    Spacer(minLength: 0)
                }
                Text(turn.text)
                    .font(.yap(15, relativeTo: .subheadline))
                    .lineSpacing(2.5)
                    .foregroundStyle(YapEditorialPalette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 9)
        }
        .background(rail == .focused ? YapEditorialPalette.stage : Color.clear)
        .contentShape(Rectangle())
        .contextMenu {
            if let onCopy {
                Button(action: onCopy) {
                    Label("Copy", systemImage: "doc.on.doc")
                }
            }
            ShareLink(item: "\(turn.speaker): \(turn.text)")
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(turn.speaker), \(stamp). \(turn.text)")
        .accessibilityIdentifier("meeting_turn_row")
    }

    private var railColor: Color {
        switch rail {
        case .focused?: return YapEditorialPalette.ink
        case .match?: return YapEditorialPalette.ochre
        case nil: return .clear
        }
    }
}

// MARK: - A Photo In A Meeting

/// A whiteboard or a slide taken during the meeting: the photo, what it is, and what Yap
/// read in it.
struct MeetingVisualCard: View {
    let moment: YapVisualMoment
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(alignment: .top, spacing: 12) {
                YapVisualThumbnail(moment: moment, side: 72, cornerRadius: 10)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        YapEditorialTag(title: moment.kind.displayLabel, systemImage: moment.kind.symbolName)
                        Text(moment.capturedAt.formatted(date: .omitted, time: .shortened))
                            .font(.yap(11, mono: true, relativeTo: .caption2, limit: 1.25))
                            .foregroundStyle(.tertiary)
                    }
                    if let caption = moment.trimmedCaption {
                        Text(caption)
                            .font(.yap(15, relativeTo: .subheadline))
                            .foregroundStyle(YapEditorialPalette.ink)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    if let text = moment.trimmedOCRText {
                        Text(YapVisualOCRText.preview(text))
                            .font(.yap(13, relativeTo: .footnote))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .yapEditorialCard()
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows the photo")
        .accessibilityIdentifier("meeting_visual_card")
    }
}
