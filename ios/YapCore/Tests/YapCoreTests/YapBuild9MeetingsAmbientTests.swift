import XCTest
@testable import YapCore

/// Build 9, the Meetings and Ambient tabs.
///
///   Tabs        Ambient, Meetings, Vibes, Settings; Dictation is the second half of
///               Meetings, and every link lands on the right half
///   Speakers    "You" is the caret orange and nobody else comes near it
///   Covers      a meeting with no cover gets one of ten gradients, the same one every time
///   Ribbon      neighbouring moods are one band
///   Timeline    Ambient turns become moments, with quiet said out loud between them
///   Library     a meeting recorded here is joined to its Vibes; one from the Mac has no
///               transcript; Privacy Lock leaves nothing that was said
///   Notes       a title, notes and a ticked action item are still there after a relaunch
final class YapBuild9MeetingsAmbientTests: XCTestCase {

    // MARK: - Helpers

    private var ios: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOf: ios.appendingPathComponent(path), encoding: .utf8)
    }

    /// The source without its comments.
    private func code(_ source: String) -> String {
        source.components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    /// From `opening` to the brace that closes it.
    private func block(in code: String, from opening: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        guard let start = code.range(of: opening) else {
            XCTFail("\(opening) is missing", file: file, line: line)
            return ""
        }
        var depth = 1
        var index = start.upperBound
        while index < code.endIndex {
            if code[index] == "{" { depth += 1 }
            if code[index] == "}" { depth -= 1 }
            if depth == 0 { return String(code[start.lowerBound...index]) }
            index = code.index(after: index)
        }
        XCTFail("\(opening) is never closed", file: file, line: line)
        return ""
    }

    private func makeStore() -> (YapSharedStore, () -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("YapBuild9-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suiteName = "com.yap.tests.build9.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let store = YapSharedStore(customContainerURL: directory, customDefaults: defaults, enableDarwinNotifications: false)
        return (store, {
            try? FileManager.default.removeItem(at: directory)
            defaults.removePersistentDomain(forName: suiteName)
        })
    }

    /// The same files, as a second launch would open them.
    private func reopened(_ store: YapSharedStore) -> YapSharedStore {
        YapSharedStore(
            customContainerURL: store.containerURL,
            customDefaults: UserDefaults(suiteName: "com.yap.tests.build9.reopen.\(UUID().uuidString)")!,
            enableDarwinNotifications: false
        )
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }

    /// 2:00 PM on a Monday.
    private var afternoon: Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 14))!
    }

    private func turn(
        _ speaker: String, _ text: String, at date: Date,
        source: YapTurnSource = .ambient, session: UUID? = nil,
        tags: [YapSoundTag] = [], mood: YapMoodTag? = nil, origin: YapTurnOrigin? = nil
    ) -> YapTranscriptTurn {
        YapTranscriptTurn(
            speaker: speaker, text: text, timestamp: date, source: source, sessionId: session,
            soundTags: tags, moodTag: mood, origin: origin
        )
    }

    // MARK: - Tabs & Links

    func testTheTabBarIsAmbientMeetingsVibesSettings() throws {
        let model = code(try source("Yap/Services/YapDictationBridge.swift"))
        let tabs = block(in: model, from: "enum YapTab: Int, Hashable, CaseIterable {")
        XCTAssertTrue(tabs.contains("case meetings = 0"))
        XCTAssertFalse(tabs.contains("case dictate"))
        XCTAssertTrue(model.contains(
            "enum YapMeetingsSegment: String, Hashable, CaseIterable {\n    case meetings = \"Meetings\"\n    case dictation = \"Dictation\""
        ))
        XCTAssertTrue(model.contains("@Published var meetingsSegment: YapMeetingsSegment = .meetings"))

        let root = code(try source("Yap/Views/YapRootView.swift"))
        let order = ["AmbientTabView()", "MeetingsTabView()", "VibesTabView()", "SettingsTabView()"]
        let positions = try order.map { try XCTUnwrap(root.range(of: $0), $0).lowerBound }
        XCTAssertEqual(positions, positions.sorted())
        XCTAssertTrue(root.contains("Label(\"Meetings\", systemImage: \"person.2.wave.2\")"))
        XCTAssertFalse(root.contains("DictateTabView"))
        // Both tabs draw from one library, built once.
        XCTAssertTrue(root.contains(".environmentObject(model.library)"))
    }

    func testEveryLinkLandsOnTheRightHalfOfTheMeetingsTab() throws {
        let model = code(try source("Yap/Services/YapDictationBridge.swift"))
        let show = block(in: model, from: "func showMeetingsTab(_ segment: YapMeetingsSegment, route: YapMeetingsRoute? = nil) {")
        XCTAssertTrue(show.contains("selectedTab = .meetings\n        meetingsSegment = segment"))

        let links = block(in: model, from: "func handleIncomingURL(_ url: URL) {")
        // `yap://dictate` lands on Dictation. Yap Keyboard's wake (`wake=1`), from the
        // other Build 9 branch, is turned away first and switches nothing.
        let dictate = block(in: links, from: "case \"dictate\":")
        XCTAssertTrue(links.contains(
            "case \"dictate\":\n            if YapKeyboardWakeLink.request(from: url) == .wakeOnly {\n                handleKeyboardWake()\n                break\n            }\n            showMeetingsTab(.dictation)"
        ), dictate)
        XCTAssertTrue(links.contains("case \"meeting\", \"meetings\":"))
        XCTAssertTrue(links.contains("showMeetingsTab(.meetings, route: page == \"live\" && activeMeeting != nil ? .live : nil)"))
        XCTAssertTrue(links.contains("case \"keyboard\":\n            openSettings(.keyboard)"))

        // The Live Activity's own tap: a dictation to Dictation, a meeting to Meetings,
        // Ambient Listening to Ambient.
        let live = block(in: links, from: "case \"live-session\":")
        let dictation = try XCTUnwrap(live.range(of: "} else if islandDictation != nil {\n                showMeetingsTab(.dictation)"))
        let meeting = try XCTUnwrap(live.range(of: "} else if activeMeeting != nil {\n                showMeetingsTab(.meetings, route: .live)"))
        let ambient = try XCTUnwrap(live.range(of: "} else if isAmbientListening {\n                selectedTab = .ambient"))
        XCTAssertLessThan(dictation.lowerBound, meeting.lowerBound)
        XCTAssertLessThan(meeting.lowerBound, ambient.lowerBound)
        XCTAssertFalse(model.contains("selectedTab = .dictate"))

        // A meeting iOS brought Yap forward for is started on the Meetings tab.
        let foreground = block(in: model, from: "func startMeetingInForeground() {")
        XCTAssertTrue(foreground.contains("showMeetingsTab(.meetings)"))

        // The Recent Dictations widget.
        let open = block(in: model, from: "func open(_ destination: YapWidgetLink.Destination) {")
        XCTAssertTrue(open.contains("case .history:\n            selectedTab = .meetings\n            meetingsSegment = .dictation"))
    }

    func testTheMeetingsTabIsOneStackWithDictationInsideIt() throws {
        let tab = code(try source("Yap/Views/MeetingsTabView.swift"))
        XCTAssertEqual(tab.components(separatedBy: "NavigationStack").count - 1, 1)
        let body = block(in: tab, from: "struct MeetingsTabView: View {")
        XCTAssertTrue(body.contains("case .meetings:\n                    MeetingsLibraryView(path: $path)"))
        XCTAssertTrue(body.contains("case .dictation:\n                    DictateContentView()"))
        XCTAssertTrue(body.contains("Picker(\"Show\", selection: $model.meetingsSegment) {"))
        XCTAssertTrue(body.contains(".pickerStyle(.segmented)"))
        // A page asked for from outside is taken once, also when the tab is first drawn.
        let taking = block(in: body, from: ".onChange(of: model.meetingsRoute, initial: true) { _, route in")
        XCTAssertTrue(taking.contains("model.meetingsRoute = nil\n            path = [route]"))
        // The library is not a grouped settings list.
        XCTAssertFalse(tab.contains(".insetGrouped"))
        XCTAssertFalse(tab.contains("List {"))

        // Dictation brings no stack of its own, and still takes the widget's link.
        let dictate = code(try source("Yap/Views/DictateTabView.swift"))
        let content = block(in: dictate, from: "struct DictateContentView: View {")
        XCTAssertFalse(content.contains("NavigationStack"))
        XCTAssertTrue(content.contains("YapDictateOrb(isListening: isAppDictation)"))
        XCTAssertTrue(content.contains("guard case .history(let id) = destination else { return }"))
        XCTAssertTrue(content.contains(".navigationDestination(item: $openedDictationID) { id in"))
        XCTAssertTrue(content.contains(".accessibilityIdentifier(\"dictate_snippets_button\")"))

        // The Ambient tab is not a grouped list any more either.
        let ambient = code(try source("Yap/Views/AmbientTabView.swift"))
        XCTAssertFalse(ambient.contains(".insetGrouped"))
        XCTAssertFalse(ambient.contains("List {"))
        XCTAssertTrue(ambient.contains("AmbientDayScrubber("))
        XCTAssertTrue(ambient.contains("YapCoverCrownBackdrop("))

        // A meeting opens the same page from the Meetings list, from Vibes and from the rail.
        XCTAssertTrue(tab.contains("case .meeting(let id):\n                    MeetingDetailView(meetingID: id)"))
        XCTAssertTrue(code(try source("Yap/Views/VibesTabView.swift")).contains("case .meeting(let id):\n            MeetingDetailView(meetingID: id)"))
        XCTAssertTrue(ambient.contains("case .meeting(let id):\n                    MeetingDetailView(meetingID: id)"))

        // The guide says where the microphone is now.
        let onboarding = try source("Yap/Views/OnboardingFlowView.swift")
        XCTAssertFalse(onboarding.contains("Dictate tab"))
        XCTAssertTrue(onboarding.contains("open the Meetings tab and switch to Dictation at the top"))
    }

    func testTheNewFilesAreInTheAppAndCarryTheirOwnIDs() throws {
        let project = try source("Yap.xcodeproj/project.pbxproj")
        for file in [
            "YapEditorialDesign.swift", "MeetingsTabView.swift", "MeetingDetailView.swift", "LiveMeetingView.swift",
            "AmbientTimelineRows.swift", "QuickCatchUpSheetView.swift", "YapEditorialLibraryModel.swift",
            "YapBuild9MeetingsAmbientTests.swift",
        ] {
            let lines = project.components(separatedBy: .newlines).filter { $0.contains("/* \(file)") }
            XCTAssertEqual(lines.count, 4, file)
            // Ids of this branch's own, so the project file merges with the other track's.
            for line in lines {
                XCTAssertTrue(line.trimmingCharacters(in: .whitespaces).hasPrefix("D9B1"), line)
            }
        }
    }

    // MARK: - Speakers

    func testYouAreAlwaysTheCaretOrangeAndNobodyElseIsNearIt() {
        XCTAssertEqual(YapSpeakerPalette.youFill.hex, "#FF5A1F")
        for name in ["You", "you", " YOU ", "Me"] {
            XCTAssertEqual(YapSpeakerPalette.tint(for: name), YapSpeakerPalette.you, name)
        }
        XCTAssertEqual(YapSpeakerPalette.others.map(\.name), ["Cobalt", "Emerald", "Violet", "Amber", "Rose", "Teal"])
        for tint in YapSpeakerPalette.others {
            XCTAssertGreaterThan(
                YapSpeakerPalette.hueDistance(tint.fill, YapSpeakerPalette.youFill),
                YapSpeakerPalette.reservedHueDegrees, tint.name
            )
            // A name set small is readable on both canvases.
            XCTAssertGreaterThanOrEqual(YapSpeakerPalette.contrast(tint.textOnPaper, YapSpeakerPalette.paper), 4.5, tint.name)
            XCTAssertGreaterThanOrEqual(YapSpeakerPalette.contrast(tint.textOnCharcoal, YapSpeakerPalette.charcoal), 4.5, tint.name)
        }
        for name in ["Maya", "Alex", "Priya", "Speaker", "Speaker 2", "Remote", ""] {
            XCTAssertNotEqual(YapSpeakerPalette.tint(for: name), YapSpeakerPalette.you, name)
        }
    }

    func testASpeakerKeepsTheirColorAndARoomSharesNone() {
        XCTAssertEqual(YapSpeakerPalette.tint(for: "Maya"), YapSpeakerPalette.tint(for: " maya "))
        // The same on every launch: no hash that is seeded per process.
        XCTAssertEqual(YapSpeakerPalette.hash("maya"), 0x1b13_fbe2_b7c8_e8d0)
        XCTAssertEqual(YapSpeakerPalette.tint(for: "Maya").name, "Violet")
        XCTAssertEqual(YapSpeakerPalette.tint(for: "Priya").name, "Rose")

        let room = ["Maya", "You", "Alex", "Priya", "Sam", "Jo", "Lee"]
        let tints = YapSpeakerPalette.tints(for: room)
        XCTAssertEqual(YapSpeakerPalette.tint(for: "you", in: tints), YapSpeakerPalette.you)
        let others = room.filter { !YapSpeakerPalette.isYou($0) }.map { YapSpeakerPalette.tint(for: $0, in: tints).name }
        // Six people, six colors, each once.
        XCTAssertEqual(Set(others).count, 6)
        // The first to speak keeps the color they have everywhere else.
        XCTAssertEqual(YapSpeakerPalette.tint(for: "Maya", in: tints), YapSpeakerPalette.tint(for: "Maya"))
        // A seventh shares one; nobody gets the orange.
        let crowd = YapSpeakerPalette.tints(for: room + ["Kim"])
        XCTAssertNotEqual(YapSpeakerPalette.tint(for: "Kim", in: crowd), YapSpeakerPalette.you)
    }

    // MARK: - Covers

    func testAMeetingWithNoCoverGetsOneOfTenGradientsAndKeepsIt() {
        XCTAssertEqual(YapCuratedCovers.triads.count, 10)
        XCTAssertEqual(Set(YapCuratedCovers.triads.map(\.name)).count, 10)
        for triad in YapCuratedCovers.triads {
            // Dark-grounded: the ground is the darkest stop, and dark.
            XCTAssertLessThan(triad.ground.luminance, 0.16, triad.name)
            XCTAssertLessThan(triad.ground.luminance, triad.glow.luminance, triad.name)
        }
        let id = "iphone-0f2c1d6e-5b1a-4c57-9a43-2a7d0c1e9b10"
        XCTAssertEqual(YapCuratedCovers.triad(forID: id), YapCuratedCovers.triad(forID: id))
        // The title only decides when there is no id.
        XCTAssertEqual(YapCuratedCovers.index(forID: id, title: "A"), YapCuratedCovers.index(forID: id, title: "B"))
        XCTAssertEqual(YapCuratedCovers.index(forID: "", title: "Weekly Sync"), YapCuratedCovers.index(forID: "Weekly Sync"))
        // A week of days does not come out as seven of the same.
        let week = (14...20).map { YapCuratedCovers.index(forID: "2026-12-\($0)") }
        XCTAssertGreaterThanOrEqual(Set(week).count, 4)
        // Every one of the ten is reachable.
        let reached = Set((0..<400).map { YapCuratedCovers.index(forID: "meeting-\($0)") })
        XCTAssertEqual(reached.count, 10)
    }

    // MARK: - Mood Ribbon

    func testNeighbouringMoodsAreOneBand() {
        let samples = [
            YapVibesMoodSample(t: 0, mood: "neutral"), YapVibesMoodSample(t: 60, mood: "neutral"),
            YapVibesMoodSample(t: 120, mood: "happy"), YapVibesMoodSample(t: 180, mood: "happy"),
            YapVibesMoodSample(t: 240, mood: "angry"),
        ]
        let bands = YapMoodRibbon.bands(samples: samples, duration: 300)
        XCTAssertEqual(bands.map(\.mood), [.neutral, .happy, .angry])
        XCTAssertEqual(bands.first?.start, 0)
        XCTAssertEqual(try XCTUnwrap(bands.last?.end), 1, accuracy: 0.0001)
        XCTAssertEqual(bands[0].end, 0.4, accuracy: 0.0001)
        XCTAssertEqual(bands[1].end, 0.8, accuracy: 0.0001)
        for (earlier, later) in zip(bands, bands.dropFirst()) {
            XCTAssertEqual(earlier.end, later.start, accuracy: 0.0001)
        }

        // A first sample that comes late is read back to the start: no blank opening.
        let late = YapMoodRibbon.bands(samples: [YapVibesMoodSample(t: 90, mood: "sad")], duration: 180)
        XCTAssertEqual(late, [YapMoodBand(start: 0, end: 1, mood: .sad)])
        // A mood this build does not know is a gap, not a crash and not a guess.
        let unknown = YapMoodRibbon.bands(samples: [YapVibesMoodSample(t: 0, mood: "serene")], duration: 60)
        XCTAssertEqual(unknown.map(\.mood), [nil])
        XCTAssertTrue(YapMoodRibbon.bands(samples: [], duration: 60).isEmpty)
        // Samples past the stated length still fit the ribbon.
        let over = YapMoodRibbon.bands(samples: [YapVibesMoodSample(t: 0, mood: "happy"), YapVibesMoodSample(t: 500, mood: "sad")], duration: 60)
        XCTAssertTrue(over.allSatisfy { $0.start >= 0 && $0.end <= 1 && $0.end > $0.start })

        // Without a timeline: the shares, calm first, filling the ribbon.
        let shares = [
            YapVibesMoodShare(mood: "angry", label: "Heated", count: 1, fraction: 0.25),
            YapVibesMoodShare(mood: "neutral", label: "Calm", count: 3, fraction: 0.75),
        ]
        let split = YapMoodRibbon.bands(shares: shares)
        XCTAssertEqual(split.map(\.mood), [.neutral, .angry])
        XCTAssertEqual(split[0].end, 0.75, accuracy: 0.0001)
        XCTAssertEqual(split[1].end, 1, accuracy: 0.0001)
    }

    // MARK: - Formats

    func testTimesAreWrittenTheWayTheRailNeedsThem() {
        func at(_ hour: Int, _ minute: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: hour, minute: minute))!
        }
        XCTAssertEqual(YapEditorialFormat.railTime(at(10, 14), calendar: calendar), "10:14a")
        XCTAssertEqual(YapEditorialFormat.railTime(at(0, 5), calendar: calendar), "12:05a")
        XCTAssertEqual(YapEditorialFormat.railTime(at(12, 0), calendar: calendar), "12:00p")
        XCTAssertEqual(YapEditorialFormat.railTime(at(23, 59), calendar: calendar), "11:59p")
        XCTAssertEqual(YapEditorialFormat.hourLabel(at(8, 0), calendar: calendar), "8a")
        XCTAssertEqual(YapEditorialFormat.hourLabel(at(12, 0), calendar: calendar), "12p")
        XCTAssertEqual(YapEditorialFormat.hourLabel(at(16, 0), calendar: calendar), "4p")
        XCTAssertEqual(YapEditorialFormat.compactDuration(42), "42s")
        XCTAssertEqual(YapEditorialFormat.compactDuration(42 * 60), "42m")
        XCTAssertEqual(YapEditorialFormat.compactDuration(65 * 60), "1h 5m")
        XCTAssertEqual(YapEditorialFormat.compactDuration(120 * 60), "2h")
        XCTAssertEqual(YapEditorialFormat.clock(24 * 60 + 10), "24:10")
        XCTAssertEqual(YapEditorialFormat.clock(3750), "1:02:30")
        XCTAssertEqual(YapEditorialFormat.clock(-4), "0:00")
        XCTAssertEqual(YapEditorialFormat.words(3120), "3,120 words")
        XCTAssertEqual(YapEditorialFormat.words(1), "1 word")
        XCTAssertEqual(YapEditorialFormat.grouped(1_234_567), "1,234,567")
        XCTAssertEqual(YapEditorialFormat.grouped(999), "999")
        // Names nobody gave say how many, not who.
        XCTAssertEqual(YapEditorialFormat.namedSpeakers(["Speaker", "Maya", "Speaker 2", "You"]), "Maya, You")
        XCTAssertNil(YapEditorialFormat.namedSpeakers(["Speaker", "Remote"]))
    }

    // MARK: - What Was Meant

    func testADecisionAnActionAndAQuestionAreReadOffATurn() {
        XCTAssertEqual(YapTurnIntentReader.intents(text: "I'll send the Q4 deck by Friday."), [.action])
        XCTAssertEqual(YapTurnIntentReader.intents(text: "We decided to drop the beta label."), [.decision])
        XCTAssertEqual(YapTurnIntentReader.intents(text: "Who signs off the video?"), [.question])
        // A question is not also a promise.
        XCTAssertEqual(YapTurnIntentReader.intents(text: "Can you send it by Friday?"), [.question])
        XCTAssertEqual(YapTurnIntentReader.intents(text: "The noodle place has a line."), [])
        // The tags Yap gave the turn count, whatever the words.
        XCTAssertEqual(YapTurnIntentReader.intents(text: "Fine.", tags: [.decision, .actionItem]), [.decision, .action])
        // "will" inside a word is not a promise.
        XCTAssertEqual(YapTurnIntentReader.intents(text: "Goodwill is across the street."), [])

        XCTAssertEqual(YapTurnIntentReader.line("Next step: send the deck  to Maya."), "Send the deck to Maya.")
        XCTAssertEqual(YapTurnIntentReader.line("Plain sentence."), "Plain sentence.")
        let long = YapTurnIntentReader.line(String(repeating: "word ", count: 60), limit: 40)
        XCTAssertLessThanOrEqual(long.count, 40)
        XCTAssertTrue(long.hasSuffix("…"))
    }

    // MARK: - Ambient Timeline

    func testAmbientTurnsBecomeMomentsWithQuietBetweenThem() throws {
        let start = afternoon
        let meetingID = UUID()
        let turns = [
            turn("Maya", "Let's lock the launch date for the fourteenth.", at: start, tags: [.decision], mood: .focused),
            turn("You", "I'll send the Q4 deck by Friday.", at: start.addingTimeInterval(60), mood: .focused),
            turn("Maya", "Who signs off the video?", at: start.addingTimeInterval(120), mood: .tense),
            // Nine minutes on: the same moment. Ten minutes is the limit.
            turn("You", "Good question, nobody yet.", at: start.addingTimeInterval(120 + 9 * 60), mood: .calm),
            // 42 minutes of nothing, then another moment.
            turn("Alex", "The noodle place has a line around the block.", at: start.addingTimeInterval(11 * 60 + 42 * 60 + 10), mood: .upbeat),
            // A meeting in between is not a moment.
            turn("Priya", "Press kit is half done.", at: start.addingTimeInterval(20 * 60), source: .meeting, session: meetingID),
            turn("You", "I'll take the screenshots.", at: start.addingTimeInterval(21 * 60), source: .meeting, session: meetingID),
        ]
        let session = YapMeetingSession(
            id: meetingID, title: "Weekly Sync", startedAt: start.addingTimeInterval(19 * 60),
            endedAt: start.addingTimeInterval(24 * 60), isActive: false
        )
        let days = YapAmbientTimeline.days(turns: turns, sessions: [session], calendar: calendar)
        XCTAssertEqual(days.map(\.key), ["2026-12-14"])
        let day = try XCTUnwrap(days.first)
        XCTAssertEqual(day.momentCount, 2)

        // Newest first.
        let episodes = day.episodes
        XCTAssertEqual(episodes.map(\.speakers), [["Alex"], ["Maya", "You"]])
        let first = try XCTUnwrap(episodes.last)
        XCTAssertEqual(first.turns.count, 4)
        // Named after the decision in it, not after whatever was said first.
        XCTAssertEqual(first.headline, "Let's lock the launch date for the fourteenth.")
        XCTAssertFalse(first.preview.contains(first.headline))
        XCTAssertTrue(first.preview.hasPrefix("I'll send the Q4 deck by Friday."))
        XCTAssertEqual(first.decisions, ["Let's lock the launch date for the fourteenth."])
        // The promise is open; the question was answered by the turn after it.
        XCTAssertEqual(first.openLoops, ["I'll send the Q4 deck by Friday."])
        XCTAssertEqual(first.dominantMood, .neutral)
        XCTAssertEqual(first.wordCount, 8 + 7 + 5 + 4)
        XCTAssertTrue(first.metaLine.hasSuffix("2 speakers · Maya, You"), first.metaLine)
        XCTAssertEqual(first.id, "episode-" + turns[0].id.uuidString.lowercased())

        // The meeting is one row that leads to the meeting.
        let meeting = try XCTUnwrap(day.items.compactMap { item -> YapAmbientMeetingMarker? in
            if case .meeting(let marker) = item { return marker }
            return nil
        }.first)
        XCTAssertEqual(meeting.id, YapMeetingLibrary.localID(meetingID))
        XCTAssertEqual(meeting.title, "Weekly Sync")
        XCTAssertEqual(meeting.durationSeconds, 5 * 60)
        XCTAssertFalse(meeting.isRecording)
        XCTAssertEqual(day.statsLine.components(separatedBy: " · ").first, "2 moments")
        XCTAssertTrue(day.statsLine.hasSuffix("3 people · 1 meeting"), day.statsLine)

        // Quiet is said out loud, once it is long enough to be worth saying.
        let quiet = day.items.compactMap { item -> YapAmbientQuietGap? in
            if case .quiet(let gap) = item { return gap }
            return nil
        }
        XCTAssertEqual(quiet.count, 1)
        XCTAssertTrue(try XCTUnwrap(quiet.first).label.hasSuffix("quiet · nothing saved"))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(quiet.first).durationSeconds, YapAmbientTimeline.quietGap)
        // And sits between the two things it separates.
        let order = day.items.map { item -> String in
            switch item {
            case .episode: return "episode"
            case .meeting: return "meeting"
            case .quiet: return "quiet"
            default: return "other"
            }
        }
        XCTAssertEqual(order, ["episode", "quiet", "meeting", "episode"])

        // The meeting being recorded says so.
        let live = YapAmbientTimeline.days(turns: turns, sessions: [session], recordingMeeting: meetingID, calendar: calendar)
        XCTAssertTrue(live[0].items.contains { item in
            if case .meeting(let marker) = item { return marker.isRecording }
            return false
        })
    }

    func testAQuestionAskedLastIsLeftOpen() {
        let episode = YapAmbientTimeline.episode(of: [
            turn("Priya", "Legal came back and the footnote is fine.", at: afternoon),
            turn("You", "Who is signing off the final video, though?", at: afternoon.addingTimeInterval(40)),
        ])
        XCTAssertEqual(episode.openLoops, ["Who is signing off the final video, though?"])
        XCTAssertTrue(episode.decisions.isEmpty)
        // One sentence is not a moment of no length.
        let single = YapAmbientTimeline.episode(of: [turn("You", "Remind me to water the plants before we go.", at: afternoon)])
        XCTAssertGreaterThan(single.durationSeconds, 0)
        XCTAssertEqual(single.preview, "")
        XCTAssertEqual(single.openLoops.count, 1)
    }

    func testMarksAndPhotosSitOnTheDayAndTheFiltersFindThem() throws {
        let start = afternoon
        let turns = [
            turn("You", "The swipe typing demo is the part I'm least sure about.", at: start),
            turn("Maya", "Then let's put it second.", at: start.addingTimeInterval(50)),
            turn("Alex", "Tacos it is, I am not standing in the cold.", at: start.addingTimeInterval(3 * 3600)),
        ]
        let inside = YapMomentBookmark(timestamp: start.addingTimeInterval(30), source: .ambient)
        let loose = YapMomentBookmark(timestamp: start.addingTimeInterval(90 * 60), source: .ambient)
        let inMeeting = YapMomentBookmark(timestamp: start.addingTimeInterval(40), source: .meeting, sessionId: UUID())
        let photo = YapVisualMoment(
            capturedAt: start.addingTimeInterval(3 * 3600 + 20), kind: .whiteboard,
            caption: "Launch plan", ocrText: "Fourteenth: newsletter"
        )
        let yesterday = turn("You", "Leaving the laptop closed tonight.", at: start.addingTimeInterval(-20 * 3600))

        let days = YapAmbientTimeline.days(
            turns: turns + [yesterday], bookmarks: [inside, loose, inMeeting], visualMoments: [photo], calendar: calendar
        )
        XCTAssertEqual(days.map(\.key), ["2026-12-14", "2026-12-13"])
        let day = days[0]
        let marked = try XCTUnwrap(day.episodes.first { !$0.bookmarks.isEmpty })
        XCTAssertEqual(marked.bookmarks, [inside])
        XCTAssertEqual(marked.speakers, ["You", "Maya"])
        // A meeting's mark is the meeting's, not the day's.
        XCTAssertFalse(day.items.contains { $0.id == "mark-" + inMeeting.id.uuidString })
        XCTAssertTrue(day.items.contains { $0.id == "mark-" + loose.id.uuidString })
        XCTAssertEqual(day.bookmarkedCount, 2)
        XCTAssertEqual(day.visualCount, 1)

        let bookmarked = YapAmbientTimeline.filtered(day.items, by: .bookmarked)
        XCTAssertEqual(bookmarked.count, 2)
        XCTAssertFalse(bookmarked.contains(where: \.isQuiet))
        let visuals = YapAmbientTimeline.filtered(day.items, by: .visuals)
        XCTAssertEqual(visuals.map(\.id), ["visual-" + photo.id.uuidString])
        XCTAssertEqual(YapAmbientTimeline.filtered(day.items, by: .all), day.items)

        // Search reads what was said and what was written on a whiteboard.
        XCTAssertEqual(YapAmbientTimeline.search(day.items, for: "TACOS").count, 1)
        XCTAssertEqual(YapAmbientTimeline.search(day.items, for: "newsletter").map(\.id), ["visual-" + photo.id.uuidString])
        XCTAssertEqual(YapAmbientTimeline.search(day.items, for: "maya").count, 1)
        XCTAssertTrue(YapAmbientTimeline.search(day.items, for: "kubernetes").isEmpty)
        XCTAssertEqual(YapAmbientTimeline.search(day.items, for: "  "), day.items)
    }

    // MARK: - Meeting Library

    func testAMeetingRecordedHereIsJoinedToItsVibesAndListedOnce() throws {
        let start = afternoon
        let id = UUID()
        let session = YapMeetingSession(
            id: id, title: "Design Review", startedAt: start, endedAt: start.addingTimeInterval(24 * 60 + 10),
            isActive: false, notes: "[03:12] Darker rim in Light."
        )
        let turns = [
            turn("Maya", "The rim disappears on the paper background.", at: start.addingTimeInterval(10), source: .meeting, session: id, tags: [.focus], mood: .focused),
            turn("You", "We decided to keep one callout shape.", at: start.addingTimeInterval(90), source: .meeting, session: id, mood: .focused),
            turn("Alex", "I need to measure popup latency on the oldest phone.", at: start.addingTimeInterval(200), source: .meeting, session: id, tags: [.actionItem], mood: .calm),
            turn("Alex", "Do we ship the number row on by default?", at: start.addingTimeInterval(300), source: .meeting, session: id, mood: .calm),
            // Something overheard afterwards belongs to no meeting.
            turn("You", "Tacos, then.", at: start.addingTimeInterval(3600)),
        ]
        let vibes = YapLocalVibesBuilder.snapshot(
            mac: nil, turns: turns, dictations: [], sessions: [session], privacyLockEnabled: false,
            now: start.addingTimeInterval(7200), calendar: calendar
        )
        let localID = YapMeetingLibrary.localID(id)
        XCTAssertTrue(vibes.meetings.contains { $0.id == localID })

        let entries = YapMeetingLibrary.entries(sessions: [session], vibes: vibes.meetings, turns: turns)
        // Once, not once as a recording and once as a Vibes meeting.
        XCTAssertEqual(entries.filter { $0.id == localID }.count, 1)
        let entry = try XCTUnwrap(entries.first { $0.id == localID })
        XCTAssertEqual(entry.source, .iphone)
        XCTAssertEqual(entry.title, "Design Review")
        // Both halves: the recording's notes and transcript, and Vibes' moods and colors.
        XCTAssertEqual(entry.notes, "[03:12] Darker rim in Light.")
        XCTAssertEqual(entry.turns.count, 4)
        XCTAssertNotNil(entry.vibes?.palette)
        XCTAssertFalse(try XCTUnwrap(entry.vibes).moodTimeline.isEmpty)
        XCTAssertEqual(entry.uuid, id)
        XCTAssertEqual(entry.speakers, ["Maya", "You", "Alex"])
        // As long as it was recorded, not only from its first word to its last.
        XCTAssertEqual(entry.durationSeconds, 24 * 60 + 10)
        XCTAssertEqual(entry.wordCount, 7 + 7 + 10 + 9)

        XCTAssertEqual(entry.brief.decisions.map(\.text), ["We decided to keep one callout shape."])
        XCTAssertEqual(entry.brief.actions.map(\.text), ["I need to measure popup latency on the oldest phone."])
        XCTAssertEqual(entry.brief.questions.map(\.text), ["Do we ship the number row on by default?"])
        XCTAssertEqual(entry.brief.keyPoints, ["The rim disappears on the paper background."])
        XCTAssertEqual(entry.brief.actions.first?.turnID, turns[2].id)
        XCTAssertEqual(entry.brief.actions.first?.speaker, "Alex")
        XCTAssertEqual(entry.briefBadge, "1 action · 1 decision · 1 question")
        // It counts; it does not paraphrase what anybody said.
        XCTAssertEqual(entry.brief.summary, "Maya, You, Alex · 24m · 4 turns. It left 1 decision, 1 action item and 1 open question.")
        XCTAssertTrue(entry.shareableBrief.contains("Action Items\n• I need to measure popup latency on the oldest phone."))

        // The Ambient moment is in the library for Vibes to open, and not in the Meetings list.
        XCTAssertTrue(entries.contains { $0.isAmbient })
        XCTAssertEqual(YapMeetingLibrary.filtered(entries).map(\.id), [localID])
        XCTAssertEqual(YapMeetingLibrary.sessionID(fromLocalID: localID), id)
        XCTAssertNil(YapMeetingLibrary.sessionID(fromLocalID: "sample-mac-investor-update"))
    }

    func testAMeetingFromTheMacHasItsSummaryAndNoTranscript() throws {
        let mac = YapSampleLibrary.make(now: afternoon).macMeetings
        let entries = YapMeetingLibrary.entries(sessions: [], vibes: mac, turns: [])
        XCTAssertEqual(entries.count, 2)
        let entry = try XCTUnwrap(entries.first { $0.id == "sample-mac-investor-update" })
        XCTAssertEqual(entry.source, .mac)
        XCTAssertFalse(entry.hasTranscript)
        XCTAssertNil(entry.session)
        XCTAssertEqual(entry.speakerCount, 4)
        XCTAssertEqual(entry.speakerLine, "4 speakers")
        XCTAssertEqual(entry.wordCount, 3120)
        XCTAssertTrue(try XCTUnwrap(entry.brief.summary).hasPrefix("A full run of the quarterly update."))
        // The highlights are sorted into what they are, by the tag the Mac wrote on them.
        XCTAssertEqual(entry.brief.decisions.map(\.text), [
            "Open with the customer story, then the numbers.", "Cut the roadmap to one page.",
        ])
        XCTAssertEqual(entry.brief.decisions.map(\.speaker), [nil, "Maya"])
        XCTAssertEqual(entry.brief.actions.map(\.speaker), ["You", "Priya"])
        XCTAssertEqual(entry.brief.actions.first?.text, "Rebuild the retention slide around the 90-day number.")
        XCTAssertEqual(entry.brief.questions.map(\.text), ["Do we share the hiring plan or hold it for the next update?"])
        XCTAssertEqual(entry.brief.keyPoints, ["The growth chart read clearly from the back of the room."])
        XCTAssertNil(entry.brief.actions.first?.turnID)

        // The page says so, in these words.
        let detail = try source("Yap/Views/MeetingDetailView.swift")
        XCTAssertTrue(detail.contains("Full transcript lives on your Mac — showing synced summary, highlights & mood timeline."))
    }

    func testTheLibraryIsFilteredSearchedAndGroupedByDay() throws {
        let now = afternoon
        let sample = YapSampleLibrary.make(now: now)
        let entries = YapMeetingLibrary.entries(sessions: sample.sessions, vibes: sample.macMeetings, turns: sample.turns, now: now)
        let meetings = YapMeetingLibrary.filtered(entries)
        XCTAssertEqual(meetings.count, 5)
        XCTAssertEqual(YapMeetingLibrary.filtered(entries, filter: .recordedHere).count, 3)
        XCTAssertEqual(Set(YapMeetingLibrary.filtered(entries, filter: .fromMac).map(\.source)), [.mac])
        XCTAssertTrue(YapMeetingLibrary.filtered(entries, filter: .hasActions).allSatisfy { !$0.brief.actions.isEmpty })

        // Title, summary, highlights, speakers and what was said in a transcript.
        XCTAssertEqual(YapMeetingLibrary.filtered(entries, query: "design review").map(\.title), ["Design Review · Keyboard Deck"])
        XCTAssertEqual(YapMeetingLibrary.filtered(entries, query: "quarterly update").map(\.id), ["sample-mac-investor-update"])
        XCTAssertEqual(YapMeetingLibrary.filtered(entries, query: "shared snippets").map(\.id), ["sample-mac-customer-call"])
        XCTAssertEqual(YapMeetingLibrary.filtered(entries, query: "popup latency").map(\.title), ["Design Review · Keyboard Deck"])
        // A speaker of one, and a name in the highlights of another.
        XCTAssertEqual(
            Set(YapMeetingLibrary.filtered(entries, query: "priya").map(\.title)),
            ["Weekly Sync · Launch Plan", "Investor Update Rehearsal"]
        )
        XCTAssertTrue(YapMeetingLibrary.filtered(entries, query: "kubernetes").isEmpty)
        XCTAssertEqual(YapMeetingLibrary.filtered(entries, filter: .fromMac, query: "design review"), [])

        // What matched is shown under the row, unless it was the title.
        let review = try XCTUnwrap(entries.first { $0.title.hasPrefix("Design Review") })
        XCTAssertNil(YapMeetingLibrary.snippet(review, for: "design"))
        XCTAssertTrue(try XCTUnwrap(YapMeetingLibrary.snippet(review, for: "popup latency")).hasPrefix("Alex: "))
        XCTAssertNil(YapMeetingLibrary.snippet(review, for: ""))

        let days = YapMeetingLibrary.days(meetings, now: now, calendar: calendar)
        XCTAssertEqual(days.map(\.label), ["Today", "Yesterday", "Sat, Dec 12", "Fri, Dec 11"])
        XCTAssertEqual(days.reduce(0) { $0 + $1.entries.count }, meetings.count)
        for day in days {
            XCTAssertEqual(day.entries.map(\.startedAt), day.entries.map(\.startedAt).sorted(by: >))
        }
    }

    func testPrivacyLockLeavesNothingThatWasSaidInTheLibrary() throws {
        let now = afternoon
        let sample = YapSampleLibrary.make(now: now)
        let vibes = YapLocalVibesBuilder.snapshot(
            mac: nil, turns: sample.turns, dictations: [], sessions: sample.sessions, privacyLockEnabled: true,
            now: now, calendar: calendar
        )
        let entries = YapMeetingLibrary.entries(
            sessions: sample.sessions, vibes: vibes.meetings + sample.macMeetings, turns: sample.turns,
            annotations: YapMeetingAnnotations(notes: ["sample-mac-customer-call": "Call them back"]),
            privacyLockEnabled: true, now: now
        )
        XCTAssertFalse(entries.isEmpty)
        for entry in entries {
            XCTAssertTrue(entry.turns.isEmpty, entry.title)
            XCTAssertTrue(entry.brief.isEmpty, entry.title)
            XCTAssertEqual(entry.notes, "", entry.title)
            XCTAssertEqual(entry.transcriptText, "", entry.title)
        }
        // An Ambient moment is sealed altogether, as Vibes seals it.
        XCTAssertTrue(entries.filter(\.isAmbient).allSatisfy(\.isLocked))
        // A locked moment is found by nothing that was said in it.
        XCTAssertTrue(entries.filter(\.isLocked).allSatisfy { !YapMeetingLibrary.matches($0, "tacos") })
        // A meeting keeps its title, its length and how it felt.
        let review = try XCTUnwrap(entries.first { $0.title.hasPrefix("Design Review") })
        XCTAssertFalse(review.isLocked)
        XCTAssertGreaterThan(review.durationSeconds, 0)
        XCTAssertNotNil(review.vibes?.dominantMood)

        // The page does not save an empty editor over notes it was not allowed to read.
        let detail = code(try source("Yap/Views/MeetingDetailView.swift"))
        let load = block(in: detail, from: "private func loadNotes(_ entry: YapMeetingLibraryEntry) {")
        XCTAssertTrue(load.contains("guard !isPrivacyLocked else { return }"))
        let save = block(in: detail, from: "private func saveNotes(_ id: String) {")
        XCTAssertTrue(save.contains("guard notesLoaded, !isPrivacyLocked else { return }"))
    }

    func testTurnsFromTheMacAreNotAMeetingOfThisIPhone() {
        let id = UUID()
        let turns = [
            turn("Maya", "Heard on the Mac.", at: afternoon, source: .meeting, session: id, origin: .mac),
            turn("You", "Heard on the Mac too.", at: afternoon.addingTimeInterval(30), source: .meeting, session: id, origin: .mac),
        ]
        let session = YapMeetingSession(id: id, title: "From elsewhere", startedAt: afternoon, endedAt: afternoon.addingTimeInterval(60), isActive: false)
        let entry = YapMeetingLibrary.entries(sessions: [session], vibes: [], turns: turns).first
        XCTAssertEqual(entry?.turns.count, 0)
        XCTAssertEqual(entry?.hasTranscript, false)
    }

    func testAMarkPointsAtTheTurnThatWasBeingSaid() {
        let turns = [
            turn("Maya", "First.", at: afternoon),
            turn("You", "Second.", at: afternoon.addingTimeInterval(60)),
            turn("Alex", "Third.", at: afternoon.addingTimeInterval(120)),
        ]
        func pointed(_ offset: TimeInterval) -> String? {
            YapMeetingLibrary.turn(for: YapMomentBookmark(timestamp: afternoon.addingTimeInterval(offset)), in: turns)?.text
        }
        XCTAssertEqual(pointed(75), "Second.")
        XCTAssertEqual(pointed(120), "Third.")
        XCTAssertEqual(pointed(900), "Third.")
        // Marked before anything was said: the first thing that was.
        XCTAssertEqual(pointed(-5), "First.")
        XCTAssertNil(YapMeetingLibrary.turn(for: YapMomentBookmark(timestamp: afternoon), in: []))
    }

    // MARK: - Kept After A Relaunch

    func testATitleNotesAndATickedActionSurviveARelaunch() throws {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        let id = UUID()
        store.saveMeetings([YapMeetingSession(id: id, title: "Meeting · 2:00 PM", startedAt: afternoon, endedAt: afternoon.addingTimeInterval(600), isActive: false)])
        let localID = YapMeetingLibrary.localID(id)
        let macID = "sample-mac-customer-call"

        // A meeting recorded here is renamed itself, and keeps its own notes.
        store.renameMeeting(id: localID, to: "  Design Review  ")
        store.setMeetingNotes(id: localID, "Darker rim in Light.")
        // One from the Mac gets a title and notes here; the Mac's stay the Mac's.
        store.renameMeeting(id: macID, to: "Northwind")
        store.setMeetingNotes(id: macID, "Call them back")
        let key = YapMeetingLibrary.actionKey(meetingID: localID, text: "Measure popup latency.")
        store.setActionCompleted(key, true)
        store.setActionCompleted("other#1", true)
        store.setActionCompleted("other#1", false)

        let again = reopened(store)
        XCTAssertEqual(again.loadMeetings().first?.title, "Design Review")
        XCTAssertEqual(again.loadMeetings().first?.notes, "Darker rim in Light.")
        let annotations = again.loadMeetingAnnotations()
        XCTAssertEqual(annotations.titles, [macID: "Northwind"])
        XCTAssertEqual(annotations.notes, [macID: "Call them back"])
        XCTAssertEqual(again.completedActionKeys(), [key])
        // Nothing of a meeting recorded here is kept in a second place.
        XCTAssertNil(annotations.titles[localID])
        XCTAssertNil(annotations.notes[localID])

        // The library shows the title given here.
        let mac = YapSampleLibrary.make(now: afternoon).macMeetings
        let entries = YapMeetingLibrary.entries(sessions: again.loadMeetings(), vibes: mac, turns: [], annotations: annotations)
        XCTAssertEqual(entries.first { $0.id == macID }?.title, "Northwind")
        XCTAssertEqual(entries.first { $0.id == macID }?.notes, "Call them back")
        XCTAssertEqual(entries.first { $0.id == localID }?.title, "Design Review")

        // An empty title is not a title: the recording keeps its own, the Mac's comes back.
        again.renameMeeting(id: localID, to: "   ")
        again.renameMeeting(id: macID, to: "")
        again.setMeetingNotes(id: macID, "  \n")
        XCTAssertEqual(again.loadMeetings().first?.title, "Design Review")
        XCTAssertEqual(again.loadMeetingAnnotations().titles, [:])
        XCTAssertEqual(again.loadMeetingAnnotations().notes, [:])
    }

    func testAnActionIsRememberedByItsMeetingAndItsWords() {
        let a = YapMeetingLibrary.actionKey(meetingID: "iphone-a", text: "Send the Q4 deck by Friday.")
        XCTAssertEqual(a, YapMeetingLibrary.actionKey(meetingID: "iphone-a", text: "send the q4 deck — by friday"))
        XCTAssertNotEqual(a, YapMeetingLibrary.actionKey(meetingID: "iphone-b", text: "Send the Q4 deck by Friday."))
        XCTAssertNotEqual(a, YapMeetingLibrary.actionKey(meetingID: "iphone-a", text: "Send the Q3 deck by Friday."))
        XCTAssertTrue(a.hasPrefix("iphone-a#"))

        var annotations = YapMeetingAnnotations()
        annotations.setCompleted(a, true)
        annotations.setCompleted(a, true)
        XCTAssertEqual(annotations.completedActions, [a])
        annotations.setCompleted(a, false)
        XCTAssertTrue(annotations.completedActionKeys.isEmpty)
        // The list cannot grow without end: the oldest ticks go first.
        for index in 0..<(YapMeetingAnnotations.completedActionLimit + 5) {
            annotations.setCompleted("m#\(index)", true)
        }
        XCTAssertEqual(annotations.completedActions.count, YapMeetingAnnotations.completedActionLimit)
        XCTAssertEqual(annotations.completedActions.first, "m#5")

        // A file from a build that knew less still opens.
        let old = try? JSONDecoder().decode(YapMeetingAnnotations.self, from: Data("{\"completedActions\":[\"x#1\"]}".utf8))
        XCTAssertEqual(old?.completedActions, ["x#1"])
        XCTAssertEqual(old?.titles, [:])
    }

    func testDeletingAMeetingsTurnsKeepsThemFromComingBack() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        let id = UUID()
        let kept = turn("You", "Overheard.", at: afternoon)
        let gone = [
            turn("Maya", "In the meeting.", at: afternoon.addingTimeInterval(60), source: .meeting, session: id),
            turn("You", "Also in it.", at: afternoon.addingTimeInterval(90), source: .meeting, session: id),
        ]
        store.saveTurns([kept] + gone)
        store.deleteTurns(ids: gone.map(\.id))
        XCTAssertEqual(store.loadTurns().map(\.id), [kept.id])
        // Remembered, so a later sync with the Mac does not bring them back.
        let state = store.loadSyncState()
        XCTAssertTrue(gone.allSatisfy { (state.deletedTurnIds ?? []).contains($0.id) })
        store.deleteTurns(ids: [])
        XCTAssertEqual(store.loadTurns().count, 1)
    }

    // MARK: - The Sample

    func testTheSampleShowsEveryKindOfRow() throws {
        let now = afternoon
        let sample = YapSampleLibrary.make(now: now)
        XCTAssertEqual(sample.sessions.count, 3)
        XCTAssertEqual(sample.macMeetings.count, 2)
        XCTAssertLessThanOrEqual(sample.turns.count, 500)
        XCTAssertTrue(sample.turns.allSatisfy { $0.timestamp <= now })
        XCTAssertEqual(sample.turns.map(\.timestamp), sample.turns.map(\.timestamp).sorted())
        for session in sample.sessions {
            XCTAssertFalse(session.isActive)
            XCTAssertNotNil(session.endedAt)
            XCTAssertFalse(sample.turns.filter { $0.sessionId == session.id }.isEmpty, session.title)
            XCTAssertFalse(sample.bookmarks.filter { $0.sessionId == session.id }.isEmpty, session.title)
        }

        let days = YapAmbientTimeline.days(
            turns: sample.turns, bookmarks: sample.bookmarks, sessions: sample.sessions, calendar: calendar
        )
        XCTAssertEqual(days.count, 3)
        let today = try XCTUnwrap(days.first)
        XCTAssertEqual(today.momentCount, 4)
        XCTAssertTrue(today.items.contains(where: \.isQuiet))
        XCTAssertTrue(today.items.contains { item in
            if case .meeting = item { return true }
            return false
        })
        XCTAssertGreaterThanOrEqual(today.bookmarkedCount, 2)
        XCTAssertTrue(today.episodes.contains { !$0.openLoops.isEmpty })
        XCTAssertTrue(today.episodes.contains { !$0.decisions.isEmpty })
        XCTAssertGreaterThanOrEqual(today.people.count, 4)

        let entries = YapMeetingLibrary.entries(sessions: sample.sessions, vibes: sample.macMeetings, turns: sample.turns, now: now)
        for entry in YapMeetingLibrary.filtered(entries, filter: .recordedHere) {
            XCTAssertFalse(entry.brief.decisions.isEmpty, entry.title)
            XCTAssertFalse(entry.brief.actions.isEmpty, entry.title)
            XCTAssertTrue(entry.speakers.contains("You"), entry.title)
        }

        // Loaded from a Debug build's menu, and from nowhere else.
        let model = try source("Yap/Services/YapDictationBridge.swift")
        let seeding = try XCTUnwrap(model.range(of: "func seedSampleConversation() {"))
        let before = model[..<seeding.lowerBound]
        let opened = try XCTUnwrap(before.range(of: "#if DEBUG", options: .backwards))
        XCTAssertNil(before[opened.upperBound...].range(of: "#endif"))
        XCTAssertTrue(model.contains("let sample = YapSampleLibrary.make(now: Date())"))
        for file in ["Yap/Views/AmbientTabView.swift", "Yap/Views/MeetingsTabView.swift"] {
            let view = try source(file)
            for call in view.ranges(of: "model.seedSampleConversation()") {
                let above = view[..<call.lowerBound]
                let debug = try XCTUnwrap(above.range(of: "#if DEBUG", options: .backwards), file)
                XCTAssertNil(above[debug.upperBound...].range(of: "#endif"), file)
            }
        }
    }
}
