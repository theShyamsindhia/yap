import XCTest
@testable import YapCore

/// Build 10, a meeting recorded on this iPhone.
///
///   Speakers   voiceprints are grouped as they arrive and gone over when the meeting
///              stops; a speaker can be given a name, and the name is still there after a
///              relaunch
///   Voices     the model-free fingerprint tells a low voice from a high one and finds
///              nothing in noise
///   Covers     the same meeting always gets the same cover; six taps of "New Cover" show
///              six compositions; a cover is fills, glows and paths and nothing else
///   Which      the Mac's cover unless the user asked for another; a photo while it may
///              be shown; nothing for a meeting still being recorded
///   App        every turn of a meeting gets its speaker; nothing measured of a voice
///              outlives the meeting; the new files are in the app and only there
final class YapBuild10MeetingTests: XCTestCase {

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
            .appendingPathComponent("YapBuild10-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suiteName = "com.yap.tests.build10.\(UUID().uuidString)"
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
            customDefaults: UserDefaults(suiteName: "com.yap.tests.build10.reopen.\(UUID().uuidString)")!,
            enableDarwinNotifications: false
        )
    }

    private let noon = Date(timeIntervalSince1970: 1_766_318_400)

    /// What the speaker model would give for one of a few made-up people: a direction
    /// of their own in 64 dimensions, a little off it on every utterance.
    private func embedding(person: Int, take: Int, noise: Double = 0.35, seconds: Double = 4) -> YapVoiceprint {
        var base = YapCoverRandom(seed: UInt64(1000 + person))
        var wobble = YapCoverRandom(seed: UInt64(person * 7919 + take * 104_729 + 13))
        let vector = (0..<64).map { _ in Float(base.range(-1, 1) + noise * wobble.range(-1, 1)) }
        return YapVoiceprint(engine: .neural, vector: vector, speechSeconds: seconds)
    }

    /// Two seconds of something like a voice: a pulse train at `pitch` with three
    /// resonances that move the way vowels do. Not speech, but periodic the way speech is.
    private func voice(pitch: Double, formants: (Double, Double, Double), seconds: Double = 2.4, seed: UInt64 = 1) -> [Float] {
        var random = YapCoverRandom(seed: seed)
        let rate = 16_000.0
        let count = Int(seconds * rate)
        var samples = [Float](repeating: 0, count: count)
        var phase = 0.0
        let wander = (random.range(0.6, 1.4), random.range(0, 6))
        for index in 0..<count {
            let time = Double(index) / rate
            // The pitch drifts a little, as anybody's does.
            let frequency = pitch * (1 + 0.025 * sin(2 * .pi * 3.1 * time + wander.1))
            phase += frequency / rate
            // The mouth moves between vowels a few times a second.
            let move = sin(2 * .pi * wander.0 * time)
            let first = formants.0 * (1 + 0.18 * move)
            let second = formants.1 * (1 - 0.14 * move)
            var value = 0.0
            var harmonic = 1.0
            while harmonic * frequency < 5_500 {
                let hertz = harmonic * frequency
                func bump(_ center: Double, _ width: Double) -> Double {
                    exp(-pow((hertz - center) / width, 2))
                }
                let gain = bump(first, 160) + 0.7 * bump(second, 220) + 0.4 * bump(formants.2, 300) + 0.04
                value += gain / harmonic.squareRoot() * sin(2 * .pi * harmonic * phase)
                harmonic += 1
            }
            samples[index] = Float(0.12 * value + 0.002 * random.range(-1, 1))
        }
        return samples
    }

    private func turn(_ speaker: String, _ text: String, session: UUID?, at offset: TimeInterval, origin: YapTurnOrigin? = nil) -> YapTranscriptTurn {
        YapTranscriptTurn(
            speaker: speaker, text: text, timestamp: noon.addingTimeInterval(offset),
            source: session == nil ? .ambient : .meeting, sessionId: session, origin: origin
        )
    }

    // MARK: - Speakers: Clustering

    func testTwoVoicesBecomeTwoSpeakersInTheOrderTheyFirstSpoke() {
        var clusterer = YapMobileSpeakerClusterer(engine: .neural)
        // B speaks first, so B is "Speaker 1".
        let order = [1, 0, 1, 1, 0, 0, 1, 0, 0, 1, 0, 1]
        var live: [Int] = []
        var ids: [UUID] = []
        for (take, person) in order.enumerated() {
            let id = UUID()
            ids.append(id)
            live.append(clusterer.assign(embedding(person: person, take: take), turnID: id) ?? -1)
        }
        XCTAssertEqual(clusterer.speakerCount, 2)
        XCTAssertEqual(live, order.map { $0 == 1 ? 0 : 1 })
        let refined = clusterer.refined()
        XCTAssertEqual(refined.map(\.turnID), ids)
        XCTAssertEqual(refined.map(\.speaker), order.map { $0 == 1 ? 0 : 1 })
        XCTAssertEqual(YapSpeakerLabel.generated(0), "Speaker 1")
        XCTAssertEqual(YapSpeakerLabel.generated(1), "Speaker 2")
    }

    func testThreeVoicesAreThreeSpeakersWithEitherKindOfVoiceprint() {
        let order = [0, 1, 2, 0, 2, 1, 1, 0, 2, 2, 0, 1, 0, 1, 2, 2, 1, 0]
        for engine in YapSpeakerEngine.allCases {
            var clusterer = YapMobileSpeakerClusterer(engine: engine)
            var live: [Int] = []
            for (take, person) in order.enumerated() {
                let print = engine == .neural
                    ? embedding(person: person, take: take)
                    : YapVoiceFingerprint.scripted(voice: person, take: take)
                live.append(clusterer.assign(print, turnID: UUID()) ?? -1)
            }
            XCTAssertEqual(clusterer.speakerCount, 3, engine.rawValue)
            XCTAssertEqual(live, order, engine.rawValue)
            XCTAssertEqual(clusterer.refined().map(\.speaker), order, engine.rawValue)
        }
    }

    func testOneVoiceStaysOneSpeakerHoweverLongItTalks() {
        for engine in YapSpeakerEngine.allCases {
            var clusterer = YapMobileSpeakerClusterer(engine: engine)
            for take in 0..<60 {
                let print = engine == .neural
                    ? embedding(person: 4, take: take, seconds: Double(1 + take % 9))
                    : YapVoiceFingerprint.scripted(voice: 2, take: take, speechSeconds: Double(2 + take % 7))
                XCTAssertEqual(clusterer.assign(print, turnID: UUID()), 0, "\(engine.rawValue) take \(take)")
            }
            XCTAssertEqual(clusterer.speakerCount, 1, engine.rawValue)
            XCTAssertEqual(Set(clusterer.refined().map(\.speaker)), [0], engine.rawValue)
        }
    }

    func testCosineSimilarityAndFragmentsOfOneVoiceAreJoinedWhenTheMeetingStops() {
        XCTAssertEqual(YapMobileSpeakerClusterer.cosine([1, 0, 0], [1, 0, 0]), 1, accuracy: 1e-6)
        XCTAssertEqual(YapMobileSpeakerClusterer.cosine([1, 0, 0], [0, 1, 0]), 0, accuracy: 1e-6)
        XCTAssertEqual(YapMobileSpeakerClusterer.cosine([1, 0], [-1, 0]), -1, accuracy: 1e-6)
        XCTAssertEqual(YapMobileSpeakerClusterer.cosine([3, 4], [6, 8]), 1, accuracy: 1e-6)
        // Nothing to compare: not alike.
        XCTAssertEqual(YapMobileSpeakerClusterer.cosine([], []), 0)
        XCTAssertEqual(YapMobileSpeakerClusterer.cosine([1, 2], [1, 2, 3]), 0)
        XCTAssertEqual(YapMobileSpeakerClusterer.cosine([0, 0], [1, 1]), 0)
        // Length does not matter to an embedding; distance is what matters to a fingerprint.
        XCTAssertEqual(YapMobileSpeakerClusterer.similarity([2, 0], [9, 0], engine: .neural), 1, accuracy: 1e-6)
        XCTAssertEqual(YapMobileSpeakerClusterer.similarity([2, 0], [2, 0], engine: .acoustic), 1, accuracy: 1e-6)
        XCTAssertLessThan(YapMobileSpeakerClusterer.similarity([2, 0], [9, 0], engine: .acoustic), 0.001)

        // A listener that is too particular hears one person as several while the
        // meeting runs...
        let strict = YapMobileSpeakerClusterer.Config(joinSimilarity: 0.93, mergeSimilarity: 0.6, absorbSimilarity: 0.4)
        var clusterer = YapMobileSpeakerClusterer(engine: .neural, config: strict)
        let order = [0, 0, 1, 0, 1, 1, 0, 1, 0, 0, 1, 1]
        for (take, person) in order.enumerated() {
            clusterer.assign(embedding(person: person, take: take, noise: 0.5), turnID: UUID())
        }
        XCTAssertGreaterThan(clusterer.speakerCount, 2)
        // ...and puts them back together once it has heard everything.
        let refined = clusterer.refined().map(\.speaker)
        XCTAssertEqual(refined, order)
        XCTAssertEqual(Set(refined).count, 2)
    }

    func testAShortWordNeverStartsASpeakerAndAStrayGoesToWhoeverItSoundsLike() {
        var clusterer = YapMobileSpeakerClusterer(engine: .neural)
        XCTAssertEqual(clusterer.assign(embedding(person: 0, take: 0), turnID: UUID()), 0)
        XCTAssertEqual(clusterer.assign(embedding(person: 1, take: 1), turnID: UUID()), 1)
        // "Yeah." from somebody else entirely: too little to say who. It is counted with
        // one of the two there are.
        let short = clusterer.assign(embedding(person: 5, take: 2, seconds: 0.5), turnID: UUID())
        XCTAssertNotNil(short)
        XCTAssertEqual(clusterer.speakerCount, 2)
        // The very first utterance is somebody, however short.
        var fresh = YapMobileSpeakerClusterer(engine: .neural)
        XCTAssertEqual(fresh.assign(embedding(person: 3, take: 0, seconds: 0.4), turnID: UUID()), 0)

        // A voiceprint of the other kind, or an empty one, belongs to nobody.
        XCTAssertNil(clusterer.assign(YapVoiceFingerprint.scripted(voice: 0, take: 0), turnID: UUID()))
        XCTAssertNil(clusterer.assign(YapVoiceprint(engine: .neural, vector: [], speechSeconds: 3), turnID: UUID()))
        XCTAssertNil(clusterer.assign(YapVoiceprint(engine: .neural, vector: [.nan, 1], speechSeconds: 3), turnID: UUID()))
        XCTAssertNil(clusterer.assign(YapVoiceprint(engine: .neural, vector: [0, 0, 0], speechSeconds: 3), turnID: UUID()))
        XCTAssertEqual(clusterer.observationCount, 3)

        // Never more speakers than the room is allowed to hold, and never more
        // voiceprints kept than the limit.
        var crowded = YapMobileSpeakerClusterer(
            engine: .neural,
            config: .init(joinSimilarity: 0.46, mergeSimilarity: 0.58, absorbSimilarity: 0.36, maxSpeakers: 3, maxObservations: 10)
        )
        for person in 0..<9 {
            crowded.assign(embedding(person: person, take: person), turnID: UUID())
        }
        XCTAssertEqual(crowded.speakerCount, 3)
        for take in 0..<30 {
            crowded.assign(embedding(person: 0, take: 100 + take), turnID: UUID())
        }
        XCTAssertEqual(crowded.observationCount, 10)

        // A deleted turn is forgotten.
        var forgetful = YapMobileSpeakerClusterer(engine: .neural)
        let id = UUID()
        forgetful.assign(embedding(person: 0, take: 0), turnID: id)
        forgetful.remove(turnID: id)
        XCTAssertTrue(forgetful.isEmpty)
        XCTAssertEqual(forgetful.refined(), [])
    }

    // MARK: - Speakers: One Meeting

    func testAMeetingNamesItsSpeakersAndANameGivenMeanwhileIsKept() {
        let meeting = UUID()
        var session = YapMeetingSpeakerSession(meetingID: meeting)
        XCTAssertNil(session.engine)
        XCTAssertFalse(session.hasVoiceprints)
        // With nothing measured yet, a turn is still somebody's.
        XCTAssertEqual(session.speaker(for: nil, turnID: UUID()), "Speaker 1")

        var current: [UUID: String] = [:]
        func say(_ person: Int, _ take: Int) -> String {
            let id = UUID()
            let name = session.speaker(for: embedding(person: person, take: take), turnID: id)
            current[id] = name
            return name
        }
        XCTAssertEqual(say(0, 0), "Speaker 1")
        XCTAssertEqual(say(1, 1), "Speaker 2")
        XCTAssertEqual(say(0, 2), "Speaker 1")
        XCTAssertEqual(session.engine, .neural)
        XCTAssertEqual(session.speakerCount, 2)
        // Too short to measure: whoever spoke last.
        XCTAssertEqual(session.speaker(for: nil, turnID: UUID()), "Speaker 1")

        // Named while the meeting is still going: the next thing they say has the name.
        session.rename(from: "speaker 2", to: "  Raj \n")
        for (id, name) in current where name == "Speaker 2" { current[id] = "Raj" }
        XCTAssertEqual(say(1, 3), "Raj")
        XCTAssertEqual(say(2, 4), "Speaker 3")
        XCTAssertEqual(say(0, 5), "Speaker 1")

        // When it stops, Raj is still Raj, and the others are numbered round him in the
        // order they first spoke.
        let changed = session.refinedLabels(current: current)
        XCTAssertEqual(Set(changed.values), ["Speaker 2"], "only the third voice moves up a number")
        var settled = current
        for (id, name) in changed { settled[id] = name }
        XCTAssertEqual(Set(settled.values), ["Speaker 1", "Raj", "Speaker 2"])
        // A turn that is no longer in the transcript is not given a name.
        XCTAssertTrue(session.refinedLabels(current: [:]).isEmpty)
    }

    func testSpeakerNamesAreCleanedAndGeneratedOnesAreTold() {
        for name in ["Speaker", "speaker 1", " Speaker 12 ", "SPEAKER 3"] {
            XCTAssertTrue(YapSpeakerLabel.isGenerated(name), name)
        }
        for name in ["Raj", "Speaker Raj", "Speaker 1a", "You", "Remote", ""] {
            XCTAssertFalse(YapSpeakerLabel.isGenerated(name), name)
        }
        XCTAssertEqual(YapSpeakerLabel.cleaned("  Raj\nKumar  "), "Raj Kumar")
        XCTAssertNil(YapSpeakerLabel.cleaned("  \n "))
        XCTAssertEqual(YapSpeakerLabel.cleaned(String(repeating: "x", count: 90))?.count, YapSpeakerLabel.nameLimit)
    }

    // MARK: - Speakers: Renaming, Kept

    func testRenamingASpeakerChangesEveryTurnOfTheirsInThatMeetingAndIsThereAfterARelaunch() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        let meeting = UUID()
        let other = UUID()
        store.saveTurns([
            turn("Speaker 1", "Let's start.", session: meeting, at: 0),
            turn("Speaker 2", "Ready when you are.", session: meeting, at: 10),
            turn("Speaker 1", "First item is the launch date.", session: meeting, at: 20),
            turn("Speaker 1", "Another meeting altogether.", session: other, at: 30),
            turn("Speaker 1", "Heard by Ambient Listening.", session: nil, at: 40),
            turn("Speaker 1", "Heard on the Mac.", session: meeting, at: 50, origin: .mac),
        ])
        let id = YapMeetingLibrary.localID(meeting)

        XCTAssertEqual(store.renameSpeaker(inMeetingID: id, from: "speaker 1 ", to: " Raj "), 2)
        func speakers(_ store: YapSharedStore) -> [String] { store.loadTurns().map(\.speaker) }
        XCTAssertEqual(speakers(store), ["Raj", "Speaker 2", "Raj", "Speaker 1", "Speaker 1", "Speaker 1"])
        // A second launch reads the same names.
        XCTAssertEqual(speakers(reopened(store)), ["Raj", "Speaker 2", "Raj", "Speaker 1", "Speaker 1", "Speaker 1"])
        // Nothing but the name was touched.
        XCTAssertEqual(store.loadTurns().map(\.text).first, "Let's start.")

        // Done twice it changes nothing; an empty name changes nothing; a meeting that
        // is not one of this iPhone's has no turns here to rename.
        XCTAssertEqual(store.renameSpeaker(inMeetingID: id, from: "Speaker 1", to: "Raj"), 0)
        XCTAssertEqual(store.renameSpeaker(inMeetingID: id, from: "Raj", to: "   "), 0)
        XCTAssertEqual(store.renameSpeaker(inMeetingID: "sample-mac-customer-call", from: "Raj", to: "Ravi"), 0)
        XCTAssertEqual(speakers(store).first, "Raj")

        // Given the name somebody else in the meeting has, the two are one person.
        XCTAssertEqual(store.renameSpeaker(inMeetingID: id, from: "Speaker 2", to: "Raj"), 1)
        let entry = YapMeetingLibrary.entries(
            sessions: [YapMeetingSession(id: meeting, title: "Sync", startedAt: noon, endedAt: noon.addingTimeInterval(60), isActive: false)],
            vibes: [], turns: reopened(store).loadTurns()
        ).first
        XCTAssertEqual(entry?.speakers, ["Raj"])

        // What a meeting's speakers come to when it stops is written the same way.
        let turns = store.loadTurns()
        XCTAssertEqual(store.relabelSpeakers([turns[0].id: "Speaker 1", turns[1].id: "Raj", turns[3].id: "Speaker 2"]), 2)
        XCTAssertEqual(Array(speakers(reopened(store)).prefix(4)), ["Speaker 1", "Raj", "Raj", "Speaker 2"])
        XCTAssertEqual(store.relabelSpeakers([:]), 0)
    }

    func testTalkShareIsEachSpeakersPartOfTheWordsInTheOrderTheySpoke() {
        let meeting = UUID()
        let turns = [
            turn("Maya", "one two three four five six", session: meeting, at: 0),
            turn("You", "one two", session: meeting, at: 5),
            turn("maya", "one two", session: meeting, at: 9),
        ]
        let shares = YapMeetingSpeakers.shares(turns: turns)
        XCTAssertEqual(shares.map(\.speaker), ["Maya", "You"])
        XCTAssertEqual(shares.map(\.words), [8, 2])
        XCTAssertEqual(shares.map(\.turns), [2, 1])
        XCTAssertEqual(shares.map(\.fraction).reduce(0, +), 1, accuracy: 1e-9)
        XCTAssertEqual(shares.map(\.percentLabel), ["80%", "20%"])
        XCTAssertEqual(YapMeetingSpeakers.shares(turns: []), [])
        // Somebody who said one word in a thousand is not shown as having said nothing.
        let quiet = YapSpeakerTalkShare(speaker: "Priya", words: 1, turns: 1, fraction: 0.001)
        XCTAssertEqual(quiet.percentLabel, "1%")
    }

    func testAMeetingSavedBeforeSpeakersWereToldApartStillOpens() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        func session(_ extra: String) throws -> YapMeetingSession {
            let json = """
            {"id":"\(UUID().uuidString)","title":"Sync","startedAt":"2026-12-20T10:00:00Z","isActive":false,\
            "participants":["You"],"notes":"n"\(extra)}
            """
            return try decoder.decode(YapMeetingSession.self, from: Data(json.utf8))
        }
        XCTAssertNil(try session("").speakerEngine)
        XCTAssertEqual(try session(",\"speakerEngine\":\"acoustic\"").speakerEngine, .acoustic)
        XCTAssertEqual(try session(",\"speakerEngine\":\"neural\"").speakerEngine, .neural)
        // A kind of engine a later build knows and this one does not costs nothing.
        XCTAssertNil(try session(",\"speakerEngine\":\"quantum\"").speakerEngine)
        XCTAssertEqual(try session(",\"speakerEngine\":7").title, "Sync")

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let saved = YapMeetingSession(title: "A", startedAt: noon, speakerEngine: .neural)
        XCTAssertEqual(try decoder.decode(YapMeetingSession.self, from: encoder.encode(saved)), saved)
    }

    // MARK: - Voices

    func testTheFingerprintTellsALowVoiceFromAHighOneAndFindsNothingInNoise() throws {
        let low = (140.0, 620.0, 1_150.0)
        let high = (230.0, 780.0, 1_900.0)
        let lowOne = try XCTUnwrap(YapVoiceFingerprint.measure(samples: voice(pitch: 112, formants: (low.1, low.2, 2_500), seed: 1)))
        let lowTwo = try XCTUnwrap(YapVoiceFingerprint.measure(samples: voice(pitch: 114, formants: (low.1, low.2, 2_500), seed: 2)))
        let highOne = try XCTUnwrap(YapVoiceFingerprint.measure(samples: voice(pitch: 221, formants: (high.1, high.2, 2_900), seed: 3)))
        // The pitch is read to within a few percent, and not an octave off.
        XCTAssertEqual(lowOne.pitch, 112, accuracy: 6)
        XCTAssertEqual(lowTwo.pitch, 114, accuracy: 6)
        XCTAssertEqual(highOne.pitch, 221, accuracy: 10)
        XCTAssertGreaterThan(lowOne.voicedSeconds, 1.5)
        XCTAssertEqual(lowOne.cepstrum.count, 12)

        func alike(_ a: YapVoiceFingerprint.Measurement, _ b: YapVoiceFingerprint.Measurement) -> Float {
            YapMobileSpeakerClusterer.similarity(
                YapVoiceFingerprint.vector(a), YapVoiceFingerprint.vector(b), engine: .acoustic
            )
        }
        let config = YapMobileSpeakerClusterer.Config.acoustic
        XCTAssertGreaterThan(alike(lowOne, lowTwo), config.joinSimilarity)
        XCTAssertLessThan(alike(lowOne, highOne), config.absorbSimilarity)

        // And through the whole of it: two voices taking turns come out as two speakers.
        var clusterer = YapMobileSpeakerClusterer(engine: .acoustic)
        var heard: [Int] = []
        for take in 0..<6 {
            let isLow = take % 2 == 0
            let samples = voice(
                pitch: isLow ? 110 + Double(take) : 224 - Double(take),
                formants: isLow ? (low.1, low.2, 2_500) : (high.1, high.2, 2_900),
                seed: UInt64(20 + take)
            )
            let print = try XCTUnwrap(YapVoiceFingerprint.voiceprint(samples: samples))
            XCTAssertEqual(print.engine, .acoustic)
            XCTAssertEqual(print.vector.count, YapVoiceFingerprint.dimensions)
            heard.append(clusterer.assign(print, turnID: UUID()) ?? -1)
        }
        XCTAssertEqual(heard, [0, 1, 0, 1, 0, 1])

        // Nothing to measure in silence, in noise, in a click, or at another sample rate.
        XCTAssertNil(YapVoiceFingerprint.voiceprint(samples: []))
        XCTAssertNil(YapVoiceFingerprint.voiceprint(samples: [Float](repeating: 0, count: 32_000)))
        var random = YapCoverRandom(seed: 9)
        let noise = (0..<32_000).map { _ in Float(random.range(-0.2, 0.2)) }
        XCTAssertNil(YapVoiceFingerprint.voiceprint(samples: noise))
        XCTAssertNil(YapVoiceFingerprint.voiceprint(samples: Array(voice(pitch: 120, formants: (600, 1_200, 2_500)).prefix(1_200))))
        XCTAssertNil(YapVoiceFingerprint.voiceprint(samples: voice(pitch: 120, formants: (600, 1_200, 2_500)), sampleRate: 48_000))
    }

    func testAScriptedVoiceIsTheSameVoiceOnEveryTakeAndNotAnotherOnes() {
        let config = YapMobileSpeakerClusterer.Config.acoustic
        for voice in 0..<6 {
            let first = YapVoiceFingerprint.scripted(voice: voice, take: 1)
            XCTAssertEqual(first, YapVoiceFingerprint.scripted(voice: voice, take: 1))
            for take in 2..<12 {
                let again = YapVoiceFingerprint.scripted(voice: voice, take: take)
                XCTAssertGreaterThan(
                    YapMobileSpeakerClusterer.similarity(first.vector, again.vector, engine: .acoustic), config.joinSimilarity
                )
            }
            for other in 0..<6 where other != voice {
                let theirs = YapVoiceFingerprint.scripted(voice: other, take: 1)
                XCTAssertLessThan(
                    YapMobileSpeakerClusterer.similarity(first.vector, theirs.vector, engine: .acoustic), config.absorbSimilarity
                )
            }
        }
    }

    // MARK: - Covers: Recipes

    private let moods: [YapVibeMood?] = [.neutral, .happy, .surprised, .sad, .angry, nil]

    private func fingerprint(
        _ id: String = "iphone-0b8e6c0e-3f8f-4d0a-9c4e-1b6c2a7d9e10",
        mood: YapVibeMood? = .happy,
        speakers: Int = 3,
        duration: Double = 1_450,
        hour: Int = 14
    ) -> YapMeetingCoverFingerprint {
        YapMeetingCoverFingerprint(
            meetingID: id,
            title: "Design Review",
            dominantMood: mood,
            moodShares: mood.map { [($0, 0.6), (.neutral, 0.3), (.sad, 0.1)] } ?? [],
            speakerCount: speakers,
            durationSeconds: duration,
            hour: hour,
            sounds: ["Laughter", "Typing"]
        )
    }

    func testTheSameMeetingAlwaysGetsTheSameCover() {
        for mood in moods {
            for variant in 0..<8 {
                let first = YapMeetingCoverArt.recipe(for: fingerprint(mood: mood), variant: variant)
                let again = YapMeetingCoverArt.recipe(for: fingerprint(mood: mood), variant: variant)
                XCTAssertEqual(first, again, "\(mood?.rawValue ?? "none") \(variant)")
                XCTAssertEqual(first.signature, YapMeetingCoverArt.signature(for: fingerprint(mood: mood), variant: variant))
                XCTAssertEqual(first.style, YapMeetingCoverArt.style(for: fingerprint(mood: mood), variant: variant))
                XCTAssertEqual(first.palette, YapMeetingCoverArt.palette(for: fingerprint(mood: mood), variant: variant))
            }
        }
        // Another meeting, another cover; a minute more of the same meeting, the same one.
        let one = YapMeetingCoverArt.recipe(for: fingerprint("iphone-a"))
        let two = YapMeetingCoverArt.recipe(for: fingerprint("iphone-b"))
        XCTAssertNotEqual(one.signature, two.signature)
        XCTAssertNotEqual(one.passes, two.passes)
        XCTAssertEqual(fingerprint(duration: 1_450), fingerprint(duration: 1_510))
        XCTAssertNotEqual(
            YapMeetingCoverArt.signature(for: fingerprint(mood: .happy)), YapMeetingCoverArt.signature(for: fingerprint(mood: .angry))
        )
        XCTAssertNotEqual(
            YapMeetingCoverArt.signature(for: fingerprint(hour: 9)), YapMeetingCoverArt.signature(for: fingerprint(hour: 22))
        )
        // The title only stands in for an id that is missing: a rename keeps the cover.
        var renamed = fingerprint()
        renamed.title = "Design Review, Renamed"
        XCTAssertEqual(YapMeetingCoverArt.signature(for: renamed), YapMeetingCoverArt.signature(for: fingerprint()))
        XCTAssertNotEqual(
            YapMeetingCoverArt.signature(for: YapMeetingCoverFingerprint(meetingID: "", title: "A")),
            YapMeetingCoverArt.signature(for: YapMeetingCoverFingerprint(meetingID: "", title: "B"))
        )
        // A negative variant is the first cover.
        XCTAssertEqual(YapMeetingCoverArt.recipe(for: fingerprint(), variant: -3), YapMeetingCoverArt.recipe(for: fingerprint(), variant: 0))
    }

    func testSixTapsOfNewCoverShowSixCompositions() {
        XCTAssertGreaterThanOrEqual(YapMeetingCoverStyle.allCases.count, 6)
        XCTAssertEqual(Set(YapMeetingCoverStyle.allCases.map(\.displayName)).count, YapMeetingCoverStyle.allCases.count)
        XCTAssertEqual(YapMeetingCoverStyle.allCases.map(\.displayName), [
            "Optical Prism", "Nocturne Horizon", "Acoustic Rings", "Architectural Light", "Liquid Glass Caustics", "Botanical Shadow",
        ])
        for mood in moods {
            // Every style is on every mood's list, once.
            let order = YapMeetingCoverStyle.order(for: mood)
            XCTAssertEqual(order.count, YapMeetingCoverStyle.allCases.count)
            XCTAssertEqual(Set(order), Set(YapMeetingCoverStyle.allCases))
            for id in ["iphone-a", "iphone-b", "iphone-c", "sample-mac-investor-update"] {
                let print = fingerprint(id, mood: mood)
                let styles = (0..<6).map { YapMeetingCoverArt.style(for: print, variant: $0) }
                XCTAssertEqual(Set(styles), Set(YapMeetingCoverStyle.allCases), "\(mood?.rawValue ?? "none") \(id)")
                let signatures = (0..<12).map { YapMeetingCoverArt.signature(for: print, variant: $0) }
                XCTAssertEqual(Set(signatures).count, 12)
                // The first cover is one of the three that suit the mood best.
                XCTAssertTrue(order.prefix(3).contains(styles[0]))
                // Round the styles once, the colors have moved on.
                XCTAssertEqual(styles[0], YapMeetingCoverArt.style(for: print, variant: 6))
                XCTAssertNotEqual(
                    YapMeetingCoverArt.recipe(for: print, variant: 0).passes, YapMeetingCoverArt.recipe(for: print, variant: 6).passes
                )
            }
        }
        // Meetings in one mood do not all open on one composition.
        for mood in moods {
            let first = Set((0..<40).map { YapMeetingCoverArt.style(for: fingerprint("iphone-\($0)", mood: mood)) })
            XCTAssertEqual(first.count, 3, mood?.rawValue ?? "none")
        }
        // Different moods open on different compositions.
        XCTAssertGreaterThanOrEqual(Set(moods.map { YapMeetingCoverStyle.order(for: $0)[0] }).count, 5)
    }

    func testACoverIsFillsGlowsAndPathsFromEdgeToEdgeOnADarkGround() {
        var seen = Set<YapMeetingCoverStyle>()
        for mood in moods {
            for variant in 0..<6 {
                for (id, speakers, hour) in [("iphone-a", 1, 7), ("iphone-b", 6, 23), ("sample-mac-customer-call", 0, 18)] {
                    let recipe = YapMeetingCoverArt.recipe(
                        for: fingerprint(id, mood: mood, speakers: speakers, duration: Double(variant) * 900, hour: hour),
                        variant: variant
                    )
                    let name = "\(recipe.style.rawValue) \(mood?.rawValue ?? "none") \(id)"
                    seen.insert(recipe.style)
                    XCTAssertGreaterThanOrEqual(recipe.passes.count, 4, name)
                    XCTAssertLessThanOrEqual(recipe.passes.count, 60, name)
                    XCTAssertGreaterThanOrEqual(recipe.layerCount, 10, name)
                    XCTAssertLessThanOrEqual(recipe.layerCount, 400, name)

                    // Full bleed: the first thing drawn covers the whole square, opaquely.
                    let ground = recipe.passes[0]
                    XCTAssertEqual(ground.blend, .normal, name)
                    XCTAssertEqual(ground.blur, 0, name)
                    XCTAssertEqual(ground.opacity, 1, name)
                    XCTAssertEqual(ground.layers.first?.shape, .fill, name)
                    XCTAssertEqual(ground.layers.first?.stops.allSatisfy { $0.alpha == 1 }, true, name)
                    // Dark-grounded: what is under everything is nearly black, with a tint.
                    XCTAssertLessThan(recipe.palette.ground.luminance, 0.1, name)
                    XCTAssertGreaterThan(recipe.palette.spark.luminance, recipe.palette.body.luminance, name)
                    XCTAssertFalse(recipe.palette.tones.isEmpty, name)

                    XCTAssertTrue((0...1).contains(recipe.grain), name)
                    XCTAssertTrue((0...1).contains(recipe.vignette), name)
                    for pass in recipe.passes {
                        XCTAssertTrue((0...0.15).contains(pass.blur), name)
                        XCTAssertTrue((0...1).contains(pass.opacity) && pass.opacity > 0, name)
                        XCTAssertFalse(pass.layers.isEmpty, name)
                        for layer in pass.layers {
                            XCTAssertFalse(layer.stops.isEmpty, name)
                            for stop in layer.stops {
                                XCTAssertTrue((0...1).contains(stop.alpha) && (0...1).contains(stop.location), name)
                            }
                            XCTAssertEqual(layer.stops.map(\.location), layer.stops.map(\.location).sorted(), name)
                            // The whole vocabulary of a cover. There is no case for a
                            // letter, a face or a picture, and this switch would stop
                            // compiling the day one was added.
                            var points = [layer.from, layer.to]
                            switch layer.shape {
                            case .fill:
                                break
                            case .glow(let center, let radius):
                                points.append(center)
                                XCTAssertTrue(radius > 0 && radius < 2, name)
                            case .path(let path, _, let stroke, _):
                                XCTAssertGreaterThanOrEqual(path.count, 2, name)
                                points += path
                                if let stroke { XCTAssertTrue(stroke > 0 && stroke < 0.05, name) }
                            }
                            for point in points {
                                XCTAssertTrue(point.x.isFinite && point.y.isFinite, name)
                                XCTAssertTrue((-1.5...2.5).contains(point.x) && (-1.5...2.5).contains(point.y), name)
                            }
                        }
                    }
                }
            }
        }
        XCTAssertEqual(seen, Set(YapMeetingCoverStyle.allCases))
    }

    func testTheRendererDrawsShapesAndNothingElse() throws {
        let renderer = code(try source("Yap/Services/YapMeetingCoverRenderer.swift"))
        // Nothing that sets type, loads a picture, or looks for a person.
        for banned in [
            "import UIKit", "import SwiftUI", "import Vision", "import CoreText", "import AVFoundation", "import CoreML",
            "NSAttributedString", "CTLine", "CTFrame", "UIFont", "showText", "drawText", "UIImage", "contentsOfFile",
            "CGImageSourceCreate", "VNDetect", "CIDetector", "CIQRCode", "CITextImageGenerator", "CIAttributedText",
        ] {
            XCTAssertFalse(renderer.contains(banned), banned)
        }
        // What it is made with: Core Graphics for the shapes, Core Image for the light.
        for used in [
            "drawLinearGradient", "drawRadialGradient", "replacePathWithStrokedPath", "applyingGaussianBlur",
            "CIScreenBlendMode", "CIHardLightBlendMode", "CISoftLightBlendMode", "CIMultiplyBlendMode", "CIAdditionCompositing",
            "CIRadialGradient", "CIRandomGenerator", "CIColorControls", ".useSoftwareRenderer: software",
        ] {
            XCTAssertTrue(renderer.contains(used), used)
        }
        // Every blend a recipe can ask for is one the renderer knows.
        for blend in YapCoverPass.Blend.allCases {
            XCTAssertTrue(renderer.contains("case .\(blend.rawValue)"), blend.rawValue)
        }
        XCTAssertEqual(YapMeetingCoverArt.pixels, 1024)

        // The recipe itself is arithmetic: nothing in it can draw.
        let art = code(try source("YapCore/Sources/YapCore/YapMeetingCoverArt.swift"))
        XCTAssertTrue(art.hasPrefix("import Foundation"))
        XCTAssertEqual(art.components(separatedBy: "\nimport ").count - 1, 0)
    }

    func testACoversColorsFollowItsMoodAndItsHour() {
        let calm = YapMeetingCoverArt.palette(for: fingerprint(mood: .neutral))
        let heated = YapMeetingCoverArt.palette(for: fingerprint(mood: .angry))
        XCTAssertTrue(YapMeetingCoverArt.triadNames(for: .neutral).contains(calm.name))
        XCTAssertTrue(YapMeetingCoverArt.triadNames(for: .angry).contains(heated.name))
        XCTAssertNotEqual(calm.name, heated.name)
        // Every ground named is one of the ten curated ones.
        let curated = Set(YapCuratedCovers.triads.map(\.name))
        for mood in moods {
            XCTAssertTrue(Set(YapMeetingCoverArt.triadNames(for: mood)).isSubset(of: curated))
        }
        // The same meeting at night is darker than at noon.
        let noon = YapMeetingCoverArt.palette(for: fingerprint(hour: 12))
        let night = YapMeetingCoverArt.palette(for: fingerprint(hour: 23))
        XCTAssertEqual(noon.name, night.name)
        XCTAssertGreaterThan(noon.body.luminance, night.body.luminance)
        // One tone per tenth of the meeting, so a mood that was most of it is most of
        // the colors.
        XCTAssertEqual(calm.tones.count, 10)
        XCTAssertEqual(YapMeetingCoverArt.palette(for: fingerprint(mood: nil)).tones.count, 3)
        // As a Vibes palette: the body, the ground, the glow.
        XCTAssertEqual(calm.vibesPalette, YapVibesPalette(dominant: calm.body, secondary: calm.ground, accent: calm.glow))
        XCTAssertTrue(calm.vibesPalette.dominant.hex.hasPrefix("#"))

        // What it is made from is kept coarse.
        let print = fingerprint(speakers: 40, duration: 99_999, hour: 3)
        XCTAssertEqual(print.speakers, 6)
        XCTAssertEqual(print.length, 3)
        XCTAssertEqual(print.daypart, .night)
        XCTAssertEqual(print.sounds, ["laughter", "typing"])
        XCTAssertEqual(print.moods.map(\.tenths), [6, 3, 1])
        XCTAssertEqual(print.moods.first?.mood, .happy)
        XCTAssertEqual([5, 9, 16, 20].map { YapMeetingCoverFingerprint.Daypart(hour: $0) }, [.dawn, .day, .dusk, .night])
        XCTAssertLessThan(fingerprint(mood: .neutral).energy, fingerprint(mood: .angry).energy)
        XCTAssertTrue((0...1).contains(fingerprint(mood: .angry).energy))
    }

    func testEveryPointOfThePoolIsInExactlyOneCell() {
        var random = YapCoverRandom(seed: 5)
        let sites = (0..<25).map { _ in YapCoverPoint(random.range(-0.2, 1.2), random.range(-0.2, 1.2)) }
        func area(_ polygon: [YapCoverPoint]) -> Double {
            var sum = 0.0
            for index in polygon.indices {
                let a = polygon[index]
                let b = polygon[(index + 1) % polygon.count]
                sum += a.x * b.y - b.x * a.y
            }
            return abs(sum) / 2
        }
        var total = 0.0
        for index in sites.indices {
            let cell = YapCoverComposer.cell(of: index, in: sites)
            XCTAssertGreaterThanOrEqual(cell.count, 3)
            total += area(cell)
            // Every corner of a cell is at least as near its own site as any other.
            for corner in cell {
                let own = hypot(corner.x - sites[index].x, corner.y - sites[index].y)
                for other in sites {
                    XCTAssertLessThanOrEqual(own, hypot(corner.x - other.x, corner.y - other.y) + 1e-9)
                }
            }
        }
        // Together they are the square they were cut from: -0.6 to 1.6 each way.
        XCTAssertEqual(total, 2.2 * 2.2, accuracy: 1e-6)
    }

    // MARK: - Covers: Which One A Meeting Shows

    func testWhichCoverAMeetingShows() throws {
        let sample = YapSampleLibrary.make(now: noon)
        let entries = YapMeetingLibrary.entries(sessions: sample.sessions, vibes: sample.macMeetings, turns: sample.turns, now: noon)
        let local = try XCTUnwrap(entries.first { $0.title.hasPrefix("Design Review") })
        var mac = try XCTUnwrap(entries.first { $0.id == "sample-mac-investor-update" })

        // Recorded here, nothing chosen: a cover composed from the meeting.
        let composed = YapMeetingCover.resolve(entry: local, choice: nil, photos: [])
        XCTAssertEqual(composed.source, .generated)
        XCTAssertEqual(composed.variant, 0)
        XCTAssertFalse(composed.isChosen)
        XCTAssertNil(composed.localCoverURL, "the file is the app's to make")
        let print = YapMeetingCoverFingerprint(entry: local)
        XCTAssertEqual(print.meetingID, local.id)
        XCTAssertEqual(print.speakers, 3)
        XCTAssertEqual(composed.signature, YapMeetingCoverArt.signature(for: print))
        XCTAssertEqual(composed.style, YapMeetingCoverArt.style(for: print))
        XCTAssertEqual(composed.palette, YapMeetingCoverArt.palette(for: print).vibesPalette)
        XCTAssertEqual(local.cover, YapMeetingCover(), "nothing until the library works it out")
        XCTAssertNil(local.localCoverURL)

        // "New Cover" twice: the third of its covers.
        let third = YapMeetingCover.resolve(entry: local, choice: YapMeetingCoverChoice(variant: 2), photos: [])
        XCTAssertEqual(third.variant, 2)
        XCTAssertTrue(third.isChosen)
        XCTAssertNotEqual(third.signature, composed.signature)
        XCTAssertNotEqual(third.style, composed.style)

        // A photo taken during it, while it is here and may be shown.
        let photo = YapVisualMoment(capturedAt: noon, kind: .whiteboard, imageFilename: "a.jpg", dateKey: "2026-12-21", meetingId: local.uuid)
        let withPhoto = YapMeetingCoverChoice(variant: 2, photoID: photo.id)
        let shown = YapMeetingCover.resolve(entry: local, choice: withPhoto, photos: [photo])
        XCTAssertEqual(shown.source, .photo)
        XCTAssertEqual(shown.photoFilename, "a.jpg")
        XCTAssertEqual(shown.photoID, photo.id)
        // Privacy Lock hides the photos, or the photo was deleted: the cover composed
        // before it is back.
        let hidden = YapMeetingCover.resolve(entry: local, choice: withPhoto, photos: [])
        XCTAssertEqual(hidden.source, .generated)
        XCTAssertEqual(hidden.variant, 2)
        XCTAssertNil(hidden.photoFilename)

        // From the Mac with nothing painted: composed here too.
        XCTAssertEqual(YapMeetingCover.resolve(entry: mac, choice: nil, photos: []).source, .generated)
        // From the Mac with a painted cover: that one, until another is asked for.
        mac.vibes?.artworkId = String(repeating: "ab", count: 16)
        mac.vibes?.artworkEtag = "\"v1\""
        mac.vibes?.palette = YapVibesPalette(
            dominant: YapVibesRGBColor(r: 0.2, g: 0.3, b: 0.4), secondary: YapVibesRGBColor(r: 0, g: 0, b: 0),
            accent: YapVibesRGBColor(r: 1, g: 1, b: 1)
        )
        let painted = YapMeetingCover.resolve(entry: mac, choice: nil, photos: [])
        XCTAssertEqual(painted.source, .mac)
        XCTAssertEqual(painted.reference, YapArtworkReference(id: String(repeating: "ab", count: 16), etag: "\"v1\""))
        XCTAssertEqual(painted.palette, mac.vibes?.palette)
        XCTAssertFalse(painted.isChosen)
        let replaced = YapMeetingCover.resolve(entry: mac, choice: YapMeetingCoverChoice(variant: 0), photos: [])
        XCTAssertEqual(replaced.source, .generated)
        XCTAssertTrue(replaced.isChosen)
        XCTAssertNil(replaced.reference)

        // Still being recorded: no cover yet. Locked: nothing at all.
        var recording = local
        recording.isRecording = true
        XCTAssertEqual(YapMeetingCover.resolve(entry: recording, choice: YapMeetingCoverChoice(variant: 1), photos: []).source, .pending)
        var locked = mac
        locked.isLocked = true
        XCTAssertEqual(YapMeetingCover.resolve(entry: locked, choice: withPhoto, photos: [photo]), YapMeetingCover(source: .hidden))
    }

    func testTheCoverTheUserPickedIsKeptAndForgottenWithTheChoice() throws {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        let photo = UUID()
        XCTAssertTrue(store.loadMeetingAnnotations().covers.isEmpty)
        store.setMeetingCover(id: "iphone-a", YapMeetingCoverChoice(variant: 3))
        store.setMeetingCover(id: "sample-mac", YapMeetingCoverChoice(variant: 0, photoID: photo))
        let kept = reopened(store).loadMeetingAnnotations().covers
        XCTAssertEqual(kept["iphone-a"], YapMeetingCoverChoice(variant: 3))
        XCTAssertEqual(kept["sample-mac"], YapMeetingCoverChoice(variant: 0, photoID: photo))
        // Reset, or a choice with nothing in it: gone.
        store.setMeetingCover(id: "iphone-a", nil)
        store.setMeetingCover(id: "sample-mac", YapMeetingCoverChoice())
        XCTAssertTrue(reopened(store).loadMeetingAnnotations().covers.isEmpty)
        // What was there before covers is still read, and a cover saved wrongly costs
        // only itself.
        let old = try JSONDecoder().decode(YapMeetingAnnotations.self, from: Data(#"{"completedActions":["a"],"titles":{"m":"T"}}"#.utf8))
        XCTAssertEqual(old.completedActions, ["a"])
        XCTAssertTrue(old.covers.isEmpty)
        let odd = try JSONDecoder().decode(YapMeetingCoverChoice.self, from: Data(#"{"variant":-4,"photoID":"not-a-uuid"}"#.utf8))
        XCTAssertEqual(odd, YapMeetingCoverChoice(variant: 0))
        XCTAssertTrue(YapMeetingCoverChoice().isEmpty)
    }

    // MARK: - The Sample

    func testTheSampleHasAMeetingWhoseSpeakersAreStillToBeNamed() throws {
        let sample = YapSampleLibrary.make(now: noon)
        let entries = YapMeetingLibrary.entries(sessions: sample.sessions, vibes: sample.macMeetings, turns: sample.turns, now: noon)
        let standup = try XCTUnwrap(entries.first { $0.title.hasPrefix("Stand-up") })
        XCTAssertEqual(standup.speakers, ["You", "Speaker 2", "Speaker 3"])
        XCTAssertEqual(standup.speakerEngine, .acoustic)
        XCTAssertEqual(standup.speakers.filter(YapSpeakerLabel.isGenerated), ["Speaker 2", "Speaker 3"])
        // The two with no name yet are counted, in the row and in the summary.
        XCTAssertEqual(standup.speakerLine, "You +2")
        XCTAssertEqual(standup.brief.summary?.hasPrefix("You and 2 others · 9m · 7 turns."), true)
        XCTAssertEqual(entries.first { $0.title.hasPrefix("Design Review") }?.speakerLine, "Maya, Alex, You")
        let shares = YapMeetingSpeakers.shares(turns: standup.turns)
        XCTAssertEqual(shares.count, 3)
        XCTAssertEqual(shares.map(\.fraction).reduce(0, +), 1, accuracy: 1e-9)
        XCTAssertEqual(entries.first { $0.title.hasPrefix("Design Review") }?.speakerEngine, .neural)
        XCTAssertNil(entries.first { $0.title.hasPrefix("1:1") }?.speakerEngine)
        // Every one of them gets a cover of its own, and no two the same.
        let meetings = YapMeetingLibrary.filtered(entries)
        let covers = meetings.map { YapMeetingCover.resolve(entry: $0, choice: nil, photos: []) }
        XCTAssertTrue(covers.allSatisfy { $0.source == .generated })
        XCTAssertEqual(Set(covers.compactMap(\.signature)).count, meetings.count)
    }

    // MARK: - The App

    func testEveryTurnOfAMeetingGetsItsSpeakerAndNothingOfAVoiceOutlivesTheMeeting() throws {
        let model = code(try source("Yap/Services/YapDictationBridge.swift"))
        // Nobody is called "Speaker" any more by default.
        XCTAssertFalse(model.contains("speaker: \"Speaker\""))
        let captured = block(in: model, from: "private func appendCapturedTurn(")
        XCTAssertTrue(captured.contains("speakerName(for: acoustics.voiceprint, meeting: $0, turnID: turnID)"))
        XCTAssertTrue(captured.contains("?? YapSpeakerLabel.unknown"))
        // A turn that came to nothing is not counted as somebody's voice.
        XCTAssertTrue(captured.contains("speakerSessions[meetingId]?.remove(turnID: turnID)"))

        // A meeting has its speakers from the moment it starts...
        let begin = block(in: model, from: "private func beginMeetingRecording() -> Bool {")
        XCTAssertTrue(begin.contains("speakerSessions[meeting.id] = YapMeetingSpeakerSession(meetingID: meeting.id)"))
        // ...they are settled after its last words are in and before it is counted...
        let stop = block(in: model, from: "private func stopMeetingRecording(announces: Bool = true) -> Task<Void, Never>? {")
        let drained = try XCTUnwrap(stop.range(of: "awaitAmbientDrain(meetingId: meeting.id)"))
        let settled = try XCTUnwrap(stop.range(of: "await self.settleSpeakers(ofMeeting: meeting.id)"))
        let finished = try XCTUnwrap(stop.range(of: "self.finishMeetingRecording("))
        XCTAssertLessThan(drained.lowerBound, settled.lowerBound)
        XCTAssertLessThan(settled.lowerBound, finished.lowerBound)
        XCTAssertTrue(stop.contains("identifyingSpeakersMeetingID = meeting.id"))
        // ...and then everything measured is let go of, whatever came of it.
        let settle = block(in: model, from: "private func settleSpeakers(ofMeeting id: UUID) async {")
        let cleanup = block(in: settle, from: "defer {")
        XCTAssertTrue(cleanup.contains("speakerSessions[id] = nil"))
        XCTAssertTrue(cleanup.contains("identifyingSpeakersMeetingID = nil"))
        XCTAssertTrue(cleanup.contains("YapMobileDiarizer.shared.end(meeting: id)"))
        XCTAssertTrue(settle.contains("store.relabelSpeakers(labels)"))
        XCTAssertTrue(settle.contains("meetings[index].speakerEngine = session.engine"))

        // Deleting a meeting takes its voices, the cover picked for it and the cover made.
        let delete = block(in: model, from: "func deleteMeeting(id: String) {")
        XCTAssertTrue(delete.contains("speakerSessions[uuid] = nil"))
        XCTAssertTrue(delete.contains("store.setMeetingCover(id: id, nil)"))
        XCTAssertTrue(delete.contains("YapMeetingArtworkGenerator.shared.remove(meetingID: id)"))
        XCTAssertTrue(delete.contains("YapMobileDiarizer.shared.end(meeting: uuid)"))

        // A rename reaches the store, and the meeting still going on.
        let rename = block(in: model, from: "func renameSpeaker(inMeetingID id: String, from old: String, to new: String) {")
        XCTAssertTrue(rename.contains("speakerSessions[uuid]?.rename(from: old, to: name)"))
        XCTAssertTrue(rename.contains("store.renameSpeaker(inMeetingID: id, from: old, to: name)"))

        // What is logged: how many and which way. Never a name, a word or a number of a voice.
        // (Looked for in what each line logs, not in what the event is called.)
        for event in ["meeting.speakers", "meeting.speaker_renamed"] {
            let start = try XCTUnwrap(model.range(of: "yapLog(.app, \"\(event)\", ["))
            let end = try XCTUnwrap(model.range(of: "])", range: start.upperBound..<model.endIndex))
            let payload = String(model[start.upperBound..<end.lowerBound])
            // Counts and which engine, and nothing a person could be told by.
            for leak in ["name", "old", "new", "text", "vector", "voiceprint", "labels"] {
                XCTAssertFalse(payload.contains(leak), "\(event) logs \(leak)")
            }
            XCTAssertTrue(payload.contains("changed") || payload.contains(".count"), event)
        }

        // The microphone path measures the voice of a meeting's utterance and of nothing else.
        let speech = code(try source("Yap/Services/YapSpeechService.swift"))
        let measure = block(in: speech, from: "private nonisolated static func measureVoice(of captured: YapCapturedUtterance) async -> YapVoiceprint? {")
        XCTAssertTrue(measure.contains("guard let meeting = captured.meetingId else { return nil }"))
        XCTAssertTrue(speech.contains("YapTurnAcoustics(sounds: sounds, prosody: prosody, voiceprint: voiceprint)"))

        // The speaker model is read from disk and never fetched; it runs on the CPU, off
        // the main thread, against a deadline; no audio and no voiceprint is kept.
        let diarizer = code(try source("Yap/Services/YapMobileDiarizer.swift"))
        XCTAssertTrue(diarizer.contains("actor YapMobileDiarizer {"))
        XCTAssertTrue(diarizer.contains("DiarizerModels.load(\n                localSegmentationModel:"))
        XCTAssertFalse(diarizer.contains("DiarizerModels.download"))
        XCTAssertFalse(diarizer.contains("downloadIfNeeded"))
        XCTAssertTrue(diarizer.contains("configuration.computeUnits = .cpuOnly"))
        XCTAssertTrue(diarizer.contains("YapVoiceFingerprint.voiceprint(samples: samples)"))
        XCTAssertTrue(diarizer.contains("try? await Task.sleep(for: .seconds(Self.deadline))"))
        for kept in ["[Float]]", "var samples", "var voiceprints", "FileManager.default.createFile", ".write(to:"] {
            XCTAssertFalse(diarizer.contains(kept), kept)
        }
        XCTAssertFalse(diarizer.contains("@MainActor"))
    }

    func testTheMeetingPageKeepsItsNamesAndHidesWhoSpokeUnderPrivacyLock() throws {
        let detail = code(try source("Yap/Views/MeetingDetailView.swift"))
        for identifier in [
            "meeting_detail", "meeting_detail_title", "meeting_detail_tabs", "meeting_detail_deck", "meeting_detail_menu",
            "meeting_detail_locked_note", "meeting_detail_done", "meeting_transcript", "meeting_transcript_search",
            "meeting_transcript_on_mac_note", "meeting_bookmarks", "meeting_notes_editor", "meeting_brief_empty",
            "meeting_brief_summary", "meeting_brief_decisions", "meeting_brief_actions", "meeting_brief_questions",
            "meeting_brief_visuals", "meeting_action_checkbox", "meeting_turn_row", "meeting_visual_card",
            // New with this page.
            "meeting_detail_cover", "meeting_detail_actions", "meeting_detail_speakers", "meeting_detail_speaker_row",
            "meeting_detail_talk_share", "meeting_detail_identifying", "meeting_detail_install_speaker_model",
            "meeting_transcript_filter", "meeting_cover_sheet",
        ] {
            XCTAssertEqual(detail.components(separatedBy: ".accessibilityIdentifier(\"\(identifier)\")").count - 1, 1, identifier)
        }
        // The page is drawn with what iOS gives. Its section switcher is the system's
        // segmented control...
        let tabs = block(in: detail, from: "private var tabBar: some View {")
        XCTAssertTrue(tabs.contains("Picker(\"Section\", selection: $tab) {"))
        XCTAssertTrue(tabs.contains(".pickerStyle(.segmented)"))
        XCTAssertTrue(tabs.contains(".accessibilityIdentifier(\"meeting_detail_tabs\")"))
        // ...its actions the system's capsule buttons, glass where there is glass...
        let buttons = block(in: detail, from: "struct MeetingActionButtons: ViewModifier {")
        XCTAssertTrue(buttons.contains("if #available(iOS 26.0, *) {"))
        XCTAssertTrue(buttons.contains(".buttonStyle(.glass)"))
        XCTAssertTrue(buttons.contains(".buttonStyle(.bordered)"))
        XCTAssertEqual(buttons.components(separatedBy: ".buttonBorderShape(.capsule)").count - 1, 2)
        // ...its cards the grouped surface with dividers between rows, its empty state,
        // alert and sheet the system's, and its text the system's styles.
        for native in [
            "Color(.secondarySystemGroupedBackground)", "Divider()", "ContentUnavailableView {", "ProgressView(value:",
            ".alert(\"Rename Speaker\", isPresented: isRenamingSpeaker) {", ".presentationDetents([.medium, .large])",
            ".presentationDragIndicator(.visible)", "ShareLink(item:", ".contextMenu {", "Label(\"All Speakers\"",
            ".font(.title2.bold())", ".font(.headline)", ".font(.body)", ".font(.subheadline)", ".font(.footnote)",
        ] {
            XCTAssertTrue(detail.contains(native), native)
        }
        for ported in [
            ".font(.yap(", "YapMatteButtonStyle", "YapChipButtonStyle", "YapQuietActionStyle", "yapEditorialCard",
            "YapEditorialSectionHeader", "YapEditorialSearchField", "YapEditorialTag", "matchedGeometryEffect",
        ] {
            XCTAssertFalse(detail.contains(ported), ported)
        }
        // What stays Yap's own drawing: the cover, the talk-share bar, the mood ribbon.
        for bespoke in ["YapEditorialCoverSleeve(meeting:", "YapCoverCrownBackdrop(meeting:", "MeetingTalkShareBar(", "YapEditorialMoodRibbon("] {
            XCTAssertTrue(detail.contains(bespoke), bespoke)
        }
        // A row is forty-four points to hit.
        XCTAssertGreaterThanOrEqual(detail.components(separatedBy: "minHeight: 44").count - 1, 5)

        // Who spoke is on the page only while the lock is off...
        let page = block(in: detail, from: "private func page(_ entry: YapMeetingLibraryEntry) -> some View {")
        XCTAssertTrue(page.contains("if !isPrivacyLocked {\n                        speakersCard("))
        XCTAssertEqual(detail.components(separatedBy: "speakersCard(").count - 1, 2, "declared once, drawn once")
        // ...the lock takes down everything that names a speaker or quotes one...
        let locking = block(in: detail, from: ".onChange(of: isPrivacyLocked) { _, locked in")
        for cleared in ["speakerFilter = nil", "renamingSpeaker = nil", "speakerNameDraft = \"\"", "query = \"\"", "viewing = nil"] {
            XCTAssertTrue(locking.contains(cleared), cleared)
        }
        // ...and neither the line of facts nor the three actions say anything of it.
        let meta = block(in: detail, from: "private func meta(_ entry: YapMeetingLibraryEntry) -> String {")
        XCTAssertTrue(meta.contains("if !isPrivacyLocked {\n            if entry.speakerCount > 0"))
        let actions = block(in: detail, from: "private func actions(_ entry: YapMeetingLibraryEntry) -> some View {")
        XCTAssertTrue(actions.contains("if !isPrivacyLocked {\n                Button {\n                    if entry.brief.isEmpty {"))
        XCTAssertTrue(block(in: detail, from: "private func photos(of entry: YapMeetingLibraryEntry) -> [YapVisualMoment] {")
            .contains("guard !isPrivacyLocked, let uuid = entry.uuid else { return [] }"))

        // The library hides a photo chosen as a cover while the lock is on.
        let library = code(try source("Yap/Services/YapEditorialLibraryModel.swift"))
        XCTAssertTrue(library.contains("let photos = isPrivacyLocked ? [] : (entry.uuid.flatMap { photosByMeeting[$0] } ?? [])"))
        // Every row of the Meetings list wears the meeting's cover.
        XCTAssertTrue(code(try source("Yap/Views/MeetingsTabView.swift")).contains("YapEditorialCoverSleeve(meeting: entry, style: .crispThumb)"))
        XCTAssertTrue(detail.contains("YapEditorialCoverSleeve(meeting: entry, style: .heroLarge"))
        XCTAssertTrue(detail.contains("YapCoverCrownBackdrop(meeting: entry"))
    }

    func testTheNewFilesAreInTheAppAndOnlyThere() throws {
        let project = try source("Yap.xcodeproj/project.pbxproj")
        let lines = project.components(separatedBy: .newlines)
        for file in [
            "YapMobileDiarizer.swift", "YapMeetingArtworkGenerator.swift", "YapMeetingCoverRenderer.swift", "YapBuild10MeetingTests.swift",
        ] {
            let mentions = lines.filter { $0.contains("/* \(file)") }
            XCTAssertEqual(mentions.count, 4, file)
            // Ids of this track's own, so the project file merges with the other track's.
            for line in mentions {
                XCTAssertTrue(line.trimmingCharacters(in: .whitespaces).hasPrefix("DA10A"), line)
            }
        }
        // Compiled into Yap itself and into nothing else: not the keyboard, not the Live
        // Activity, not the Lock Screen camera.
        func sources(ofTarget name: String) throws -> String {
            let target = block(in: project, from: "/* \(name) */ = {\n\t\t\tisa = PBXNativeTarget;")
            let phase = try XCTUnwrap(target.range(of: #"[0-9A-F]{24} /\* Sources \*/"#, options: .regularExpression))
            let id = String(target[phase].prefix(24))
            return block(in: project, from: "\(id) /* Sources */ = {\n\t\t\tisa = PBXSourcesBuildPhase;")
        }
        let app = try sources(ofTarget: "Yap")
        for file in ["YapMobileDiarizer.swift", "YapMeetingArtworkGenerator.swift", "YapMeetingCoverRenderer.swift"] {
            XCTAssertTrue(app.contains("/* \(file) in Sources */"), file)
            for other in ["YapKeyboard", "YapLiveActivity", "YapLockedCameraCapture"] {
                XCTAssertFalse(try sources(ofTarget: other).contains(file), "\(file) in \(other)")
            }
        }
        // What the extensions do compile from YapCore stays free of what they may not
        // link: the new files there import Foundation and nothing else.
        for file in ["YapMobileSpeakerClusterer.swift", "YapVoiceFingerprint.swift", "YapMeetingCoverArt.swift"] {
            let imports = code(try source("YapCore/Sources/YapCore/\(file)"))
                .components(separatedBy: .newlines)
                .filter { $0.hasPrefix("import ") || $0.hasPrefix("@preconcurrency import ") }
            XCTAssertEqual(imports, ["import Foundation"], file)
        }
    }
}
