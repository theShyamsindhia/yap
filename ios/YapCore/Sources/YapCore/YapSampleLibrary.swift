import Foundation

// A scripted three days for looking at the Meetings and Ambient tabs with something in
// them: Ambient moments with quiet stretches between them, three meetings with decisions,
// things to do and open questions, and a few marked moments. Loaded from a Debug build's
// menu only (`YapAppModel.seedSampleConversation`); nothing in a release build calls it.

public struct YapSampleLibrary: Equatable, Sendable {
    public var turns: [YapTranscriptTurn]
    public var sessions: [YapMeetingSession]
    public var bookmarks: [YapMomentBookmark]

    /// What a paired Mac would have sent: two meetings with a summary and highlights and
    /// no transcript, for the rows and the page a meeting from the Mac gets.
    public var macMeetings: [YapVibesMeeting]

    private struct Line {
        var speaker: String
        var text: String
        var tags: [YapSoundTag] = []
        var mood: YapMoodTag = .calm
    }

    public static func make(now: Date = Date()) -> YapSampleLibrary {
        var turns: [YapTranscriptTurn] = []
        var sessions: [YapMeetingSession] = []
        var bookmarks: [YapMomentBookmark] = []

        /// Lines said `spacing` seconds apart, starting `minutesAgo` before now.
        func say(_ lines: [Line], minutesAgo: Double, spacing: Double, source: YapTurnSource, session: UUID?) {
            let start = now.addingTimeInterval(-minutesAgo * 60)
            for (index, line) in lines.enumerated() {
                turns.append(YapTranscriptTurn(
                    speaker: line.speaker,
                    text: line.text,
                    timestamp: start.addingTimeInterval(Double(index) * spacing),
                    source: source,
                    sessionId: session,
                    soundTags: line.tags,
                    moodTag: line.mood,
                    moodConfidence: 0.7
                ))
            }
        }

        func meeting(
            _ title: String, minutesAgo: Double, minutes: Double, notes: String, marks: [Double],
            speakers engine: YapSpeakerEngine? = nil, _ lines: [Line]
        ) {
            let id = UUID()
            let start = now.addingTimeInterval(-minutesAgo * 60)
            sessions.append(YapMeetingSession(
                id: id,
                title: title,
                startedAt: start,
                endedAt: start.addingTimeInterval(minutes * 60),
                isActive: false,
                participants: Array(Set(lines.map(\.speaker))).sorted(),
                notes: notes,
                speakerEngine: engine
            ))
            say(lines, minutesAgo: minutesAgo, spacing: minutes * 60 / Double(max(1, lines.count)), source: .meeting, session: id)
            for offset in marks {
                bookmarks.append(YapMomentBookmark(
                    timestamp: start.addingTimeInterval(offset), source: .meeting, sessionId: id, offsetSeconds: offset
                ))
            }
        }

        // Two days ago. A stand-up as an iPhone without the speaker model leaves it: the
        // voices told apart by pitch and timbre, one of them named by hand since, the
        // other two still waiting for a name.
        meeting(
            "Stand-up · Sprint 14", minutesAgo: 2 * 24 * 60 + 420, minutes: 9,
            notes: "",
            marks: [201],
            speakers: .acoustic,
            [
                Line(speaker: "You", text: "Quick round. I finished the cover renderer and it draws a cover in under a tenth of a second.", tags: [.focus], mood: .upbeat),
                Line(speaker: "Speaker 2", text: "Nice. I'm still on the sync conflict from yesterday, the timestamps disagree by a few seconds.", mood: .tense),
                Line(speaker: "Speaker 3", text: "I can pair with you on that after lunch. I'll bring the logs from the test phone.", tags: [.actionItem], mood: .focused),
                Line(speaker: "Speaker 2", text: "That would help. Did we agree which clock wins when they disagree?", tags: [.question]),
                Line(speaker: "You", text: "We decided the phone's clock wins for anything recorded on the phone.", tags: [.decision], mood: .focused),
                Line(speaker: "Speaker 3", text: "Then it is a one-line fix. Ha, famous last words.", tags: [.laughter], mood: .upbeat),
                Line(speaker: "You", text: "I'll write up the cover styles and send screenshots to the channel today.", tags: [.actionItem], mood: .focused),
            ]
        )

        meeting(
            "1:1 with Maya", minutesAgo: 2 * 24 * 60 + 190, minutes: 18,
            notes: "Maya wants the onboarding numbers before we talk headcount.",
            marks: [372],
            [
                Line(speaker: "Maya", text: "How are you feeling about the pace since the keyboard work landed?", tags: [.question]),
                Line(speaker: "You", text: "Better. The corrector is finally something I'd use all day, and the crash reports dropped off.", mood: .upbeat),
                Line(speaker: "Maya", text: "Good. I want to make sure you're not carrying the release alone again.", mood: .reflective),
                Line(speaker: "You", text: "I'll hand the changelog and the screenshots to Alex this time.", tags: [.actionItem], mood: .focused),
                Line(speaker: "Maya", text: "Agreed, and we decided to keep Fridays free of meetings through the launch.", tags: [.decision], mood: .focused),
                Line(speaker: "You", text: "That would help a lot. Can we revisit headcount once the onboarding numbers are in?", tags: [.question]),
                Line(speaker: "Maya", text: "Yes. Send me the funnel by Wednesday and we'll look at it together.", tags: [.actionItem], mood: .focused),
                Line(speaker: "You", text: "Will do. Thanks for making the time.", mood: .upbeat),
            ]
        )

        // Yesterday.
        meeting(
            "Weekly Sync · Launch Plan", minutesAgo: 24 * 60 + 135, minutes: 31,
            notes: "[04:10] Press kit owner still open.\n[19:45] Ask legal about the trademark line.",
            marks: [250, 1185],
            [
                Line(speaker: "Alex", text: "The site copy is in review and the launch video cut is ninety seconds, down from two minutes.", tags: [.focus], mood: .focused),
                Line(speaker: "Priya", text: "Press kit is half done. Who owns the screenshots for the App Store page?", tags: [.question]),
                Line(speaker: "You", text: "I'll take the App Store screenshots and have them in the folder by Thursday.", tags: [.actionItem], mood: .focused),
                Line(speaker: "Maya", text: "Let's lock the launch date for the fourteenth so marketing can book the newsletter.", tags: [.decision], mood: .energetic),
                Line(speaker: "Alex", text: "That gives us nine working days. Tight, but the build has been stable for a week.", mood: .calm),
                Line(speaker: "Priya", text: "We need to confirm the trademark line with legal before anything goes out.", tags: [.actionItem], mood: .urgent),
                Line(speaker: "You", text: "The pricing page still says beta. Is that intentional?", tags: [.question]),
                Line(speaker: "Maya", text: "No, good catch. We decided to drop the beta label everywhere on launch day.", tags: [.decision], mood: .upbeat),
                Line(speaker: "Alex", text: "Ha, I had that on a sticky note for a month.", tags: [.laughter], mood: .upbeat),
                Line(speaker: "Priya", text: "Then the open item is who signs off the final video. Do we have a name yet?", tags: [.question], mood: .tense),
            ]
        )
        say([
            Line(speaker: "Speaker", text: "Did you see the build went green on the first try tonight?", mood: .upbeat),
            Line(speaker: "You", text: "I did. I'm leaving the laptop closed until tomorrow.", mood: .calm),
            Line(speaker: "Speaker", text: "Good call. Remind me to water the plants before we go.", tags: [.actionItem], mood: .calm),
        ], minutesAgo: 24 * 60 - 210, spacing: 38, source: .ambient, session: nil)

        // Today.
        say([
            Line(speaker: "You", text: "Coffee first, then I want to walk through the keyboard deck before the review.", mood: .calm),
            Line(speaker: "Maya", text: "Works for me. I'll send you the Q4 deck by Friday so you have the numbers.", tags: [.actionItem], mood: .focused),
            Line(speaker: "You", text: "Perfect. The swipe typing demo is the part I'm least sure about.", mood: .reflective),
            Line(speaker: "Maya", text: "Then let's put it second, while everyone is still fresh.", tags: [.decision], mood: .focused),
        ], minutesAgo: 380, spacing: 52, source: .ambient, session: nil)

        meeting(
            "Design Review · Keyboard Deck", minutesAgo: 270, minutes: 24,
            notes: "[03:12] Callout style needs a darker rim in Light.\n[14:22] Alex to measure key popup latency.",
            marks: [192, 862],
            speakers: .neural,
            [
                Line(speaker: "Maya", text: "Let's start with the key callouts. They feel right in Dark, but the rim disappears on the paper background.", tags: [.focus], mood: .focused),
                Line(speaker: "Alex", text: "I can darken the hairline in Light without touching Dark. It is one color.", mood: .calm),
                Line(speaker: "You", text: "Do it. We decided to keep one callout shape for letters and for accents.", tags: [.decision], mood: .focused),
                Line(speaker: "Maya", text: "What happens to the popup when the key is at the screen edge?", tags: [.question]),
                Line(speaker: "Alex", text: "It shifts inward and keeps its tail on the key. Nothing clips.", mood: .calm),
                Line(speaker: "You", text: "Swipe typing next. The path preview is honest about what it will type, and that is new.", tags: [.focus], mood: .upbeat),
                Line(speaker: "Maya", text: "This is the part people will show each other. It is really good.", tags: [.applause], mood: .energetic),
                Line(speaker: "Alex", text: "I need to measure popup latency on the oldest phone we support before we promise anything.", tags: [.actionItem], mood: .focused),
                Line(speaker: "You", text: "I'll record the demo video with the new deck once Alex has the numbers.", tags: [.actionItem], mood: .focused),
                Line(speaker: "Maya", text: "Agreed. Let's lock the deck layout today and only take bug fixes from here.", tags: [.decision], mood: .focused),
                Line(speaker: "Alex", text: "One open thing: do we ship the number row on by default?", tags: [.question], mood: .calm),
                Line(speaker: "You", text: "My vote is off by default, with the switch on the first page of settings.", mood: .calm),
                Line(speaker: "Maya", text: "Let's go with off by default and look at the numbers after two weeks.", tags: [.decision], mood: .upbeat),
                Line(speaker: "Alex", text: "Ha, that was the fastest design review we have ever had.", tags: [.laughter], mood: .upbeat),
            ]
        )

        say([
            Line(speaker: "Alex", text: "The noodle place has a line around the block again.", tags: [.crowd], mood: .upbeat),
            Line(speaker: "You", text: "Ha, then tacos. I am not standing in the cold for forty minutes.", tags: [.laughter], mood: .upbeat),
            Line(speaker: "Priya", text: "Tacos it is. Did anyone book the room for the three o'clock?", tags: [.question], mood: .calm),
            Line(speaker: "Alex", text: "I booked it this morning, the big one with the whiteboard.", mood: .calm),
            Line(speaker: "You", text: "Great. I'll bring the printouts so we can mark them up.", tags: [.actionItem], mood: .focused),
        ], minutesAgo: 168, spacing: 44, source: .ambient, session: nil)
        bookmarks.append(YapMomentBookmark(
            timestamp: now.addingTimeInterval(-166 * 60), source: .ambient, offsetSeconds: 2 * 60
        ))

        say([
            Line(speaker: "Priya", text: "Legal came back. The trademark line is fine as long as we keep the footnote.", tags: [.focus], mood: .upbeat),
            Line(speaker: "You", text: "That is a relief. We decided to keep the footnote on every page, not only pricing.", tags: [.decision], mood: .focused),
            Line(speaker: "Priya", text: "I'll update the press kit tonight and send the link around.", tags: [.actionItem], mood: .focused),
            Line(speaker: "You", text: "Who is signing off the final video, though?", tags: [.question], mood: .tense),
        ], minutesAgo: 56, spacing: 47, source: .ambient, session: nil)

        say([
            Line(speaker: "Maya", text: "Let's lock the TestFlight scope for Friday so we ship a rock-solid keyboard first.", tags: [.decision], mood: .focused),
            Line(speaker: "Alex", text: "Parakeet is running completely offline in the app while the keyboard stays under 25 MB.", tags: [.focus, .laughter], mood: .upbeat),
            Line(speaker: "You", text: "We should verify the 5, 10 and 15 minute Quick Catch-Up strip right inside the keyboard tray.", tags: [.actionItem], mood: .energetic),
            Line(speaker: "Maya", text: "Did we double-check that Privacy Lock hides Catch-Up summaries in the app and the keyboard?", tags: [.question, .typing], mood: .calm),
            Line(speaker: "Alex", text: "Yes. Privacy Lock empties the summary before anything reaches the screen.", tags: [.doorbell], mood: .upbeat),
            Line(speaker: "You", text: "Next step: I will run a full pass on the newest iPhone and share screenshots with the team.", tags: [.actionItem], mood: .focused),
        ], minutesAgo: 12.5, spacing: 126, source: .ambient, session: nil)
        bookmarks.append(YapMomentBookmark(
            timestamp: now.addingTimeInterval(-7 * 60), source: .ambient, offsetSeconds: 5.5 * 60
        ))

        return YapSampleLibrary(
            turns: turns.sorted { $0.timestamp < $1.timestamp },
            sessions: sessions.sorted { $0.startedAt > $1.startedAt },
            bookmarks: bookmarks.sorted { $0.timestamp < $1.timestamp },
            macMeetings: macMeetings(now: now)
        )
    }

    private static func macMeetings(now: Date) -> [YapVibesMeeting] {
        func mood(_ mood: YapVibeMood, _ count: Int, _ fraction: Double) -> YapVibesMoodShare {
            YapVibesMoodShare(mood: mood.rawValue, label: mood.label, count: count, fraction: fraction)
        }
        func timeline(_ moods: [YapVibeMood], every seconds: Double) -> [YapVibesMoodSample] {
            moods.enumerated().map { YapVibesMoodSample(t: Double($0.offset) * seconds, mood: $0.element.rawValue) }
        }
        let first = now.addingTimeInterval(-(24 * 60 + 320) * 60)
        let second = now.addingTimeInterval(-(3 * 24 * 60 + 95) * 60)
        return [
            YapVibesMeeting(
                id: "sample-mac-investor-update",
                title: "Investor Update Rehearsal",
                createdAt: YapVibesDates.iso(first),
                durationSeconds: 2540,
                dominantMood: YapVibeMood.happy.rawValue,
                dominantMoodLabel: YapVibeMood.happy.label,
                chillScore: 71,
                moods: [mood(.happy, 14, 0.44), mood(.neutral, 12, 0.38), mood(.surprised, 6, 0.18)],
                moodTimeline: timeline(
                    [.neutral, .neutral, .happy, .happy, .surprised, .happy, .neutral, .happy, .happy, .neutral],
                    every: 254
                ),
                sounds: [
                    YapVibesSoundTag(label: "Laughter", category: "reaction", count: 4),
                    YapVibesSoundTag(label: "Applause", category: "reaction", count: 1),
                    YapVibesSoundTag(label: "Typing", category: "activity", count: 3),
                ],
                speakerCount: 4,
                turnCount: 96,
                wordCount: 3120,
                speakingSeconds: 910,
                listeningSeconds: 1630,
                summary: "A full run of the quarterly update. The growth slide lands; the retention slide needs one clear number instead of three. The team agreed to open with the customer story and to cut the roadmap to a single page.",
                highlights: [
                    "Decision: Open with the customer story, then the numbers.",
                    "Decision (Maya): Cut the roadmap to one page.",
                    "Action (You): Rebuild the retention slide around the 90-day number.",
                    "Action (Priya): Send the rehearsal recording to the board liaison.",
                    "Open Q: Do we share the hiring plan or hold it for the next update?",
                    "The growth chart read clearly from the back of the room.",
                ]
            ),
            YapVibesMeeting(
                id: "sample-mac-customer-call",
                title: "Customer Call · Northwind",
                createdAt: YapVibesDates.iso(second),
                durationSeconds: 1450,
                dominantMood: YapVibeMood.neutral.rawValue,
                dominantMoodLabel: YapVibeMood.neutral.label,
                chillScore: 84,
                moods: [mood(.neutral, 20, 0.66), mood(.happy, 7, 0.24), mood(.sad, 3, 0.10)],
                moodTimeline: timeline([.neutral, .neutral, .happy, .neutral, .sad, .neutral, .happy, .neutral], every: 181),
                sounds: [YapVibesSoundTag(label: "Typing", category: "activity", count: 5)],
                speakerCount: 3,
                turnCount: 58,
                wordCount: 1876,
                speakingSeconds: 420,
                listeningSeconds: 1030,
                summary: "Northwind's support team uses dictation for ticket replies and wants shared snippets across the team. They are happy with accuracy and asked about an admin view.",
                highlights: [
                    "Action: Send Northwind the shared snippets preview by Friday.",
                    "Open Q: Can snippets be locked so only an admin edits them?",
                    "They dictate about forty replies a day per agent.",
                ]
            ),
        ]
    }
}
