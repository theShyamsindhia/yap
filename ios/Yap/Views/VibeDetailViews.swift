import SwiftUI
import YapCore

// A day and a meeting, opened from the Vibes tab. Both read the current Vibes each time they
// draw, so a sync, or Privacy Lock being switched on, shows on a page that is already open.

/// The large cover at the top of a detail page, with a glow in its own color.
private struct VibeDetailCover: View {
    let reference: YapArtworkReference?
    let palette: YapVibesPalette
    let glyph: String
    var localCoverFilename: String?

    var body: some View {
        VibeCover(
            reference: reference,
            palette: palette,
            glyph: glyph,
            glyphSize: 84,
            cornerRadius: 26,
            localCoverFilename: localCoverFilename
        )
            .frame(maxWidth: 300)
            .shadow(color: palette.dominant.color.opacity(0.34), radius: 26, y: 14)
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
    }
}

/// A mood and a chill score, side by side under a title.
private struct VibeMoodChips: View {
    let mood: YapVibeMood?
    let label: String?
    let chillScore: Int?

    var body: some View {
        if label != nil || chillScore != nil {
            HStack(spacing: 8) {
                if let label {
                    HStack(spacing: 6) {
                        VibeMoodDot(mood: mood)
                        Text(label)
                    }
                    .modifier(VibeChip())
                }
                if let chillScore {
                    Text("\(chillScore) Chill")
                        .monospacedDigit()
                        .modifier(VibeChip())
                        .accessibilityLabel("Chill score \(chillScore)")
                }
            }
        }
    }
}

private struct VibeChip: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
    }
}

/// A card with a small title above what is in it.
private struct VibeTitledCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VibeCard {
            VStack(alignment: .leading, spacing: 14) {
                Text(title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                content
            }
        }
    }
}

// MARK: - Day

struct VibeDayDetailView: View {
    @ObservedObject var vibes: YapVibesModel
    let date: String

    var body: some View {
        let snapshot = vibes.snapshot
        Group {
            if let day = snapshot.days.first(where: { $0.date == date }) {
                ScrollView {
                    content(day, snapshot: snapshot)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 28)
                }
            } else {
                ContentUnavailableView(
                    "Nothing for This Day",
                    systemImage: "calendar",
                    description: Text("There are no Vibes for this day any more.")
                )
            }
        }
        .background(YapTheme.background)
        .navigationTitle(VibeFormat.dayLabel(date, in: snapshot))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("vibes_day_detail")
    }

    private func content(_ day: YapVibesDay, snapshot: YapVibesSnapshot) -> some View {
        let meetings = snapshot.meetings(onDay: day.date)
        return VStack(alignment: .leading, spacing: 20) {
            VStack(spacing: 14) {
                VibeDetailCover(
                    reference: day.artwork,
                    palette: day.displayPalette,
                    glyph: day.glyph,
                    localCoverFilename: day.localCoverFilename
                )
                VStack(spacing: 6) {
                    Text(day.title)
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                    if let caption = day.caption {
                        Text(caption)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                VibeMoodChips(mood: day.vibeMood, label: day.dominantMoodLabel, chillScore: day.chillScore)
            }
            .frame(maxWidth: .infinity)

            // The photos taken that day, the one on the cover among them.
            YapVisualMomentStrip(day: day.date, calendar: VibeFormat.calendar(for: snapshot))

            if let archetype = day.archetype {
                VibeTitledCard(title: archetype.title) {
                    if !archetype.summary.isEmpty {
                        Text(archetype.summary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if !day.moods.isEmpty {
                VibeTitledCard(title: "Your Mood") {
                    VibeMoodBreakdown(shares: day.moods)
                }
                .accessibilityIdentifier("vibes_day_your_mood")
            }
            if !day.conversationMoods.isEmpty {
                VibeTitledCard(title: "In the Room") {
                    VibeMoodBreakdown(shares: day.conversationMoods)
                }
                .accessibilityIdentifier("vibes_day_room_mood")
            }
            if !day.topSounds.isEmpty {
                VibeTitledCard(title: "Sounds") {
                    VibeSoundPills(sounds: day.topSounds)
                }
            }

            VibeTitledCard(title: "Activity") {
                if day.speakingMinutes > 0 || day.listeningMinutes > 0 {
                    VibeTalkBalance(
                        speakingSeconds: day.speakingMinutes * 60,
                        listeningSeconds: day.listeningMinutes * 60
                    )
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), spacing: 14) {
                    VibeStatTile(value: "\(day.turnCount)", title: "Turns")
                    VibeStatTile(value: "\(day.dictationCount)", title: "Dictations")
                    VibeStatTile(value: "\(day.wordCount)", title: "Words")
                    VibeStatTile(value: "\(day.meetingCount)", title: "Meetings")
                    VibeStatTile(value: "\(day.ambientCount)", title: "Ambient")
                    if day.lockedCount > 0 {
                        VibeStatTile(value: "\(day.lockedCount)", title: "Locked")
                    }
                }
            }

            if !meetings.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    VibeSectionHeader("Meetings & Moments")
                    VibeMeetingList(meetings: meetings)
                }
                .padding(.top, 6)
            }
        }
    }
}

// MARK: - Meeting

struct VibeMeetingDetailView: View {
    @ObservedObject var vibes: YapVibesModel
    let id: String

    @EnvironmentObject private var model: YapAppModel

    var body: some View {
        let meeting = vibes.snapshot.meetings.first { $0.id == id }
        Group {
            if let meeting, !meeting.isLocked {
                ScrollView {
                    content(meeting)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 28)
                }
            } else if meeting != nil {
                // Locked while it was open: nothing of it stays on screen.
                ContentUnavailableView(
                    "Locked Moment",
                    systemImage: "lock.fill",
                    description: Text("This moment is kept private.")
                )
            } else {
                ContentUnavailableView(
                    "No Longer Here",
                    systemImage: "waveform",
                    description: Text("This meeting is not part of your Vibes any more.")
                )
            }
        }
        .background(YapTheme.background)
        .navigationTitle(meeting?.isAmbient == true ? "Moment" : "Meeting")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("vibes_meeting_detail")
    }

    private func content(_ meeting: YapVibesMeeting) -> some View {
        let segments = VibeMoodSegment.segments(for: meeting)
        return VStack(alignment: .leading, spacing: 20) {
            VStack(spacing: 14) {
                VibeDetailCover(reference: meeting.artwork, palette: meeting.displayPalette, glyph: meeting.glyph)
                VStack(spacing: 6) {
                    Text(meeting.title)
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                    Text(subtitle(meeting))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if let caption = meeting.caption {
                        Text(caption)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                VibeMoodChips(mood: meeting.vibeMood, label: meeting.dominantMoodLabel, chillScore: meeting.chillScore)
            }
            .frame(maxWidth: .infinity)

            if !segments.isEmpty {
                VibeTitledCard(title: "Mood") {
                    VStack(alignment: .leading, spacing: 8) {
                        VibeMoodRibbon(segments: segments, height: 12)
                        if !meeting.moodTimeline.isEmpty, meeting.durationSeconds > 0 {
                            HStack {
                                Text(VibeFormat.clock(0))
                                Spacer()
                                Text(VibeFormat.clock(meeting.durationSeconds))
                            }
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        }
                    }
                    if !meeting.moods.isEmpty {
                        VibeMoodBreakdown(shares: meeting.moods)
                    }
                    // Every color on the ribbon is named: the breakdown names most, and
                    // this names any mood that is on the ribbon and not in the breakdown.
                    let unnamed = segments.compactMap(\.mood).filter { mood in
                        !meeting.moods.contains { $0.vibeMood == mood }
                    }
                    if !unnamed.isEmpty {
                        VibeMoodLegend(moods: unnamed)
                    }
                }
                .accessibilityIdentifier("vibes_meeting_mood")
            }

            if let summary = meeting.summary {
                VibeTitledCard(title: "Summary") {
                    Text(summary)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("vibes_meeting_summary")
            }
            if !meeting.highlights.isEmpty {
                VibeTitledCard(title: "Highlights") {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(meeting.highlights.enumerated()), id: \.offset) { _, highlight in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Circle()
                                    .fill(Color(uiColor: .tertiaryLabel))
                                    .frame(width: 5, height: 5)
                                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                                    .accessibilityHidden(true)
                                Text(highlight)
                                    .font(.subheadline)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .accessibilityIdentifier("vibes_meeting_highlights")
            }
            if model.settings.privacyLockEnabled {
                Label("The summary and highlights are hidden while Privacy Lock is on.", systemImage: "lock.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if !meeting.sounds.isEmpty {
                VibeTitledCard(title: "Sounds") {
                    VibeSoundPills(sounds: meeting.sounds)
                }
            }

            VibeTitledCard(title: "Activity") {
                if meeting.speakingSeconds > 0 || meeting.listeningSeconds > 0 {
                    VibeTalkBalance(
                        speakingSeconds: meeting.speakingSeconds,
                        listeningSeconds: meeting.listeningSeconds
                    )
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), spacing: 14) {
                    VibeStatTile(value: "\(meeting.speakerCount)", title: meeting.speakerCount == 1 ? "Speaker" : "Speakers")
                    VibeStatTile(value: "\(meeting.turnCount)", title: "Turns")
                    VibeStatTile(value: "\(meeting.wordCount)", title: "Words")
                }
            }
        }
    }

    private func subtitle(_ meeting: YapVibesMeeting) -> String {
        var parts = [VibeFormat.momentLabel(meeting)]
        if meeting.durationSeconds > 0 { parts.append(VibeFormat.duration(meeting.durationSeconds)) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
