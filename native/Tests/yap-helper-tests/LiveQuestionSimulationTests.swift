import XCTest
import FluidAudio
@testable import yap_helper

// Fictional ASR output and deliberately shuffled search fixtures. No network, microphone,
// personal recordings or installed dictionaries. This scores retrieval, not ASR accuracy.
enum LiveQuestionSimulation {
    typealias Case = (spoken: String, answer: String, evidence: String, distractor: String)
    static let development: [Case] = [
        ("Okay, how many moons does Mars have?", "two", "Mars has two moons, Phobos and Deimos.", "The Moons of Mars is a film about space travel."),
        ("What's a lunar eclipse?", "shadow", "A lunar eclipse happens when Earth casts its shadow on the Moon.", "Lunar Eclipse is a single from an album about winter."),
        ("Who invented the telephone?", "bell", "Alexander Graham Bell patented the first practical telephone.", "The telephone was featured in an exhibition about communication."),
        ("What is photosynthesis?", "sunlight", "Photosynthesis converts sunlight into chemical energy.", "Photosynthesis is the title of a board game released in France."),
        ("How does binary search work?", "halves", "Binary search halves the remaining search interval at each step.", "Binary Search is a podcast about work and life."),
        ("What causes ocean tides?", "gravity", "Ocean tides are driven mainly by the gravity of the Moon and Sun.", "Ocean Tides is a novel about the causes of conflict."),
        ("How fast is light in a vacuum?", "299", "Light in a vacuum travels at 299,792,458 metres per second.", "A vacuum chamber can contain a light source."),
        ("What is the capital of Japan?", "tokyo", "Tokyo is the capital of Japan.", "Capital of Japan is the title of a documentary."),
        ("When was the Eiffel Tower built?", "1889", "The Eiffel Tower was built between 1887 and 1889.", "The Eiffel Tower was built using wrought iron."),
        ("Where is Mount Fuji?", "japan", "Mount Fuji is on Honshu in Japan.", "Mount Fuji is a popular hiking destination."),
        ("Um, what is a hash table?", "buckets", "A hash table maps keys into buckets.", "Hash Table is the title of a cooking show."),
        ("Why is the sky blue?", "scatter", "The sky appears blue because air molecules scatter blue light more strongly.", "Blue Sky is a studio that produced animated films."),
        ("What does CPU stand for?", "central", "CPU stands for central processing unit.", "CPU is used as a term in video games."),
        ("Does Venus have any moons?", "no", "Venus has no natural moons.", "Venus and the moons of Jupiter were observed with telescopes."),
        ("Which planet is closest to the Sun?", "mercury", "Mercury is the closest planet to the Sun.", "The planet is closest to the Sun at perihelion."),
        ("Could you tell me what the boiling point of water is?", "100", "The boiling point of water at sea level is 100 degrees Celsius.", "The boiling point of water varies with pressure."),
        ("Can anyone explain how solar panels work?", "electricity", "Solar panels convert sunlight into electricity.", "Solar panels require maintenance to work well."),
        ("We discussed travel. What is the currency of Japan?", "yen", "The yen is the currency of Japan.", "Currency of Japan is the name of a museum exhibit."),
        ("How tall is Mount Everest?", "8849", "Mount Everest is in the Himalayas. It is a mountain on the border between Nepal and China and attracts many visitors from around the world. Mount Everest is 8849 metres tall.", "Mount Everest has unusually cold weather."),
        ("Where was Ada Lovelace born?", "london", "Ada Lovelace was an English mathematician. Ada Lovelace was born in London.", "Ada Lovelace was born into a prominent family."),
        ("What is the speed of sound in air?", "343", "Sound is a travelling pressure wave. The speed of sound in air is about 343 metres per second.", "The speed of sound in air depends on temperature."),
        ("We should leave. How many legs does a spider have?", "eight", "A spider has eight legs.", "A spider uses its legs for locomotion."),
        ("What is a rain shadow?", "dry", "A rain shadow is a dry region on the sheltered side of a mountain range.", "Rain Shadow is a television series set in Australia."),
        ("Who wrote Pride and Prejudice?", "austen", "Pride and Prejudice is a novel written by Jane Austen.", "Pride and Prejudice is a film adaptation of a novel.")
    ]
    static let controls = [
        "We were talking about a lunar eclipse.", "I was reading about binary search", "Ocean tides are interesting.",
        "I know what is photosynthesis", "He asked how many moons does Mars have", "She said what is a hash table",
        "What is my password?", "What's our project code?", "How are you?", "What is the", "How many moons does",
        "What is the capital of", "Why are we here?", "Who is going to send the deck?", "What is this?",
        "What was I saying?", "Does that make sense?", "Wait, what is the point?", "How much is my salary?",
        "What is the weather in Tokyo today?", "What is my API token?", "What is photosynthesis actually forget that",
        "What's the latest stock price?", "What is a lunar eclipse? Sorry, cancel that.", "What is the wifi password?",
        "When is the client meeting?", "I remember what is the capital of Japan", "Where is the office?",
        "What is the plan for tomorrow?", "How is it going?", "What is the meaning of life anyway",
        "What is our address?", "What is the number on his card?", "Tell me about binary search", "How many",
        "We should look up solar panels", "Did we ever decide when to leave?", "What is a", "What is wrong with us?",
        "What is the secret for the meeting?"
    ]
    static let reserved: [Case] = [
        ("How many hearts does an octopus have?", "three", "An octopus has three hearts.", "An octopus has specialized hearts."),
        ("What is a solar eclipse?", "between", "A solar eclipse occurs when the Moon passes between Earth and the Sun.", "Solar Eclipse is a film directed by an artist."),
        ("When did the Titanic sink?", "1912", "The Titanic sank in April 1912.", "The Titanic was designed to be difficult to sink."),
        ("Where is Machu Picchu located?", "peru", "Machu Picchu is located in Peru.", "Machu Picchu is located high in the mountains."),
        ("What does HTML stand for?", "hypertext", "HTML stands for Hypertext Markup Language.", "HTML is used to stand for a range of specifications."),
        ("Which ocean is the largest?", "pacific", "The Pacific is the largest ocean on Earth.", "An ocean contains the largest animals on Earth."),
        ("Can someone explain how a compass works?", "magnetic", "A compass works by aligning with a magnetic field.", "Compass Works is a band from Canada."),
        ("Who discovered penicillin?", "fleming", "Alexander Fleming discovered penicillin in 1928.", "Penicillin is an antibiotic that was discovered by accident."),
        ("How long is a marathon?", "42", "A marathon is a long road race. A marathon is 42 kilometres and 195 metres long.", "A marathon is a long competitive event."),
        ("How old is Earth?", "billion", "Earth is about 4.54 billion years old.", "Earth is home to old rocks."),
        ("Anyway, why do leaves change color?", "chlorophyll", "Leaves change color because chlorophyll breaks down.", "Leaves Change Color is the title of a song."),
        ("Do penguins have wings?", "swimming", "Penguins have wings adapted for swimming.", "Penguins have wings in the animated series.")
    ]
    static let reservedControls = [
        "He knows what is a solar eclipse", "We talked about rain shadow", "Who is our new hire?",
        "What is the agenda?", "Who is responsible for sending that?", "What is the cost of my medication?",
        "What is an", "Who is", "How many people are", "What is the pin for the card?",
        "Which team is doing this?", "Is that clear?", "Why are you late?", "How was your day?",
        "What is your address?", "What are the next steps?", "She asked what does HTML stand for",
        "What is a solar eclipse? Never mind.", "Where is the latest build?", "We were reading about hash tables."
    ]

    // Realistic article headings, pronouns, dates that are incidental to a count,
    // undefined quantities, uncertain evidence and two competing sources.
    typealias Probe = (question: String, title: String, supporting: String, distractor: String)
    static let challenge: [Probe] = [
        ("how many moons does mars have","Moons of Mars","Mars has two moons, Phobos and Deimos.","The moons of Mars were discovered in 1877."),
        ("how many legs does a spider have","Spider","Spiders have eight legs.","The legs of a spider have been studied since 1904."),
        ("how tall is mount everest","Mount Everest","Mount Everest rises 8,849 metres above sea level.","Mount Everest was first climbed in 1953."),
        ("how old is earth","Earth","Earth formed about 4.54 billion years ago.","Earth has one satellite."),
        ("how fast is light in a vacuum","Speed of light","Light in a vacuum travels at 299,792,458 metres per second.","Light in a vacuum was studied in the 19th century."),
        ("what is the capital of japan","Japan","Tokyo is the capital of Japan.","The capital of Japan has changed many times."),
        ("where is mount fuji","Mount Fuji","Mount Fuji is in Japan.","Mount Fuji was painted by Hokusai in 1831."),
        ("who wrote hamlet","Hamlet","Hamlet is a tragedy written by William Shakespeare.","Hamlet was published in 1603."),
        ("how many moons does jupiter have","Moons of Jupiter","Jupiter has more than ninety known moons.","The total number of Jupiter's moons is unknown."),
        ("how long is a marathon","Marathon","A marathon is 42.195 kilometres long.","The first modern marathon was run in 1896."),
        ("what is a solar eclipse","Solar eclipse","A solar eclipse occurs when the Moon obscures the Sun.","A solar eclipse may refer to a song."),
        ("how many moons does mercury have","Mercury","Mercury has no moons.","One theory about Mercury concerns lost moons.")
    ]
    @discardableResult
    static func probe() -> (right: Int, wrong: Int, unsupported: Int) {
        var right = 0, wrong = 0, unsupported = 0
        for c in challenge {
            let url = URL(string: "https://en.wikipedia.org/wiki/Example")!
            let yes = AmbientWebAnswer.Source(title: c.title, passage: c.supporting, url: url)
            let no = AmbientWebAnswer.Source(title: c.title, passage: c.distractor, url: url)
            for pair in [[no,yes],[yes,no]] {
                if let result = AmbientWebAnswer.relevant(pair, to: c.question).first {
                    if result.passage == yes.passage { right += 1 } else { wrong += 1 }
                }
            }
            if !AmbientWebAnswer.relevant([no], to: c.question).isEmpty { unsupported += 1 }
        }
        return (right,wrong,unsupported)
    }

    struct Score {
        var detected = 0, correct = 0, concise = 0, wrong = 0, empty = 0, noisy = 0, sent = 0, unsupported = 0
    }

    @discardableResult
    static func run(holdout: Bool) -> Score {
        var score = Score()
        let cases = holdout ? reserved : development
        let negatives = holdout ? reservedControls : controls
        func hit(_ text: String) -> AmbientSearchHit? {
            var search = AmbientLiveSearch(webEngine: .duckDuckGo, localAnswers: true, webAnswers: true, lookup: { _ in nil })
            _ = search.feed(text, at: 1)
            return search.feed(text, at: 1.65)
        }
        let url = URL(string: "https://en.wikipedia.org/wiki/Example")!
        for (i, c) in cases.enumerated() {
            guard let prompt = hit(c.spoken)?.prompt else { print("miss", i); continue }
            score.detected += 1
            let good = AmbientWebAnswer.Source(title: "Reference", passage: c.evidence, url: url)
            let other = AmbientWebAnswer.Source(title: "Alternative", passage: c.distractor, url: url)
            for pair in [[other,good], [good,other]] {
                guard let first = AmbientWebAnswer.relevant(pair, to: prompt.text).first else {
                    score.empty += 1
                    continue
                }
                if first.title == good.title {
                    score.correct += 1
                    let words = AmbientLiveSearch.words(first.passage)
                    if words.count <= 32 && words.prefix(22).contains(c.answer) { score.concise += 1 }
                } else { score.wrong += 1 }
            }
            if AmbientWebAnswer.relevant([other], to: prompt.text).first != nil { score.unsupported += 1 }
            if !holdout { print(i,prompt.text,score.correct,score.wrong,score.empty) }
        }
        for (i, text) in negatives.enumerated() {
            if let h = hit(text) {
                if !holdout { print("control",i,h.prompt?.automatic == true) }
                score.noisy += 1
                if h.prompt?.automatic == true { score.sent += 1 }
            }
        }
        print("cases",cases.count,"controls",negatives.count,score)
        return score
    }
    struct SpeechScore {
        var exactASR = 0, prompted = 0, retained = 0, useful = 0, concise = 0, wrong = 0
        var controlChips = 0, controlAuto = 0, eligible = 0, missingSubject = 0
    }

    /// Replay the same hypotheses against either ranker. The debounce models
    /// individual blocks without Voice ID batching, network or chip throttling.
    static func speech(_ rows: [[String]], holdout: Bool, batch: Int = 1) -> SpeechScore {
        let cases = holdout ? reserved : development
        var score = SpeechScore()
        let url = URL(string: "https://en.wikipedia.org/wiki/Test")!
        for (i,row) in rows.enumerated() {
            var search = AmbientLiveSearch(webEngine: .duckDuckGo, localAnswers: true, webAnswers: true, lookup: { _ in nil })
            var last: AmbientSearchPrompt?
            var shown = false
            var eligible = Set<String>()
            var since = 0.0
            for (frame,text) in row.enumerated() {
                let at = Double(frame) * 0.256
                let hit = search.feed(text, at: at)
                guard (frame + 1).isMultiple(of: batch) else { continue }
                if let last, last.automatic && at - since >= Double(AmbientLocalAnswer.webDelayMs) / 1000 { eligible.insert(last.text) }
                if hit != nil { shown = true }
                if hit?.prompt != last { last = hit?.prompt; since = at }
            }
            if let last, last.automatic { eligible.insert(last.text) }
            guard i < cases.count else {
                if shown { score.controlChips += 1 }
                if !eligible.isEmpty { score.controlAuto += 1 }
                continue
            }
            let c = cases[i]
            if AmbientLiveSearch.words(row.last ?? "") == AmbientLiveSearch.words(c.spoken) { score.exactASR += 1 }
            // A conservative proxy. Spelling errors and synonymous words count as misses.
            let expected = Set(AmbientLiveSearch.Query(c.spoken).terms).subtracting([
                "okay","anyway","explain","anyone","does","could","tell","someone","discussed","travel","leave","work","works"])
            func matches(_ text: String) -> Bool {
                !expected.isEmpty && expected.isSubset(of: AmbientLiveSearch.Query(text).terms)
            }
            if !eligible.isEmpty { score.eligible += 1 }
            if eligible.contains(where: { !matches($0) }) { score.missingSubject += 1 }
            guard let q = last?.text else { continue }
            score.prompted += 1
            if matches(q) { score.retained += 1 }
            let good = AmbientWebAnswer.Source(title: "Reference", passage: c.evidence, url: url)
            let other = AmbientWebAnswer.Source(title: "Alternative", passage: c.distractor, url: url)
            for pair in [[other,good],[good,other]] {
                guard let first = AmbientWebAnswer.relevant(pair, to: q).first else { continue }
                if first.title == good.title && matches(q) {
                    score.useful += 1
                    let words = AmbientLiveSearch.words(first.passage)
                    if words.count <= 32 && words.prefix(22).contains(c.answer) { score.concise += 1 }
                } else { score.wrong += 1 }
            }
        }
        return score
    }
}

final class LiveQuestionSimulationTests: XCTestCase {
    typealias Sim = LiveQuestionSimulation

    func testReservedQuestions() {
        let score = Sim.run(holdout: true)
        XCTAssertEqual(score.sent, 0)
        XCTAssertEqual(score.wrong, 0)
        XCTAssertGreaterThanOrEqual(score.concise, 22)
    }

    func testQuestionsAndSourceOrder() {
        let score = Sim.run(holdout: false)
        XCTAssertEqual(score.detected, Sim.development.count)
        XCTAssertEqual(score.correct, Sim.development.count * 2)
        XCTAssertEqual(score.concise, score.correct)
        XCTAssertEqual(score.sent, 0)
        XCTAssertEqual(score.unsupported, 0)
        XCTAssertLessThanOrEqual(score.noisy, 2) // current information is click-only
        let challenge = Sim.probe()
        XCTAssertEqual(challenge.right, Sim.challenge.count * 2)
        XCTAssertEqual(challenge.unsupported, 0)
    }

    func testComparisonMustDescribeTheSubject() {
        let q = "which park is the oldest"
        XCTAssertFalse(AmbientWebAnswer.supports(title: "City park", passage: "The park has the oldest trees in Paris.", question: q))
        XCTAssertTrue(AmbientWebAnswer.supports(title: "City park", passage: "Pine Grove is the oldest park in the city.", question: q))
    }

    func testRetractionsWithoutPunctuation() {
        for topics in [false, true] {
            for suffix in ["never mind", "nevermind", "ignore that", "scratch that", "don't search", "stop searching"] {
                var search = AmbientLiveSearch(webEngine: .bing, webAnswers: true, includeTopics: topics, lookup: { _ in nil })
                let text = "what is a solar eclipse"
                _ = search.feed(text, at: 1)
                XCTAssertEqual(search.feed(text, at: 1.6)?.prompt?.automatic, true)
                XCTAssertNil(search.feed(text + " " + suffix, at: 1.8))
            }
        }
    }

    func testConflictingCountsAndUncertainPassages() async throws {
        let q = "how many moons does mars have"
        let url = try XCTUnwrap(URL(string: "https://en.wikipedia.org/wiki/Test"))
        func source(_ passage: String) -> AmbientWebAnswer.Source {
            .init(title: "Moons of Mars", passage: passage, url: url)
        }
        let good = source("Mars has two moons.")
        let wrong = source("Mars has three moons.")
        for pair in [[good, wrong], [wrong, good], [source("Mars has two moons. Mars has three moons.")],
                     [source("Mars has possibly two moons.")], []] {
            let result = await AmbientWebAnswer.answer(q, sources: pair, summarize: false)
            XCTAssertNil(result)
        }
        let match = await AmbientWebAnswer.answer(q, sources: [good,source("Mars has 2 moons.")], summarize: false)
        XCTAssertEqual(match?.source, good)
    }

    func testCachedSummariesOnSyntheticSources() async throws {
        guard ProcessInfo.processInfo.environment["YAP_QUESTION_SUMMARIES"] == "1" else {
            throw XCTSkip("Set YAP_QUESTION_SUMMARIES for the installed local summarizer")
        }
        let url = try XCTUnwrap(URL(string: "https://en.wikipedia.org/wiki/Test"))
        var summaries = 0, excerpts = 0, missing = 0
        for c in Sim.development {
            let q = try XCTUnwrap(AmbientSearchPrompt.question(c.spoken))
            let sources = [AmbientWebAnswer.Source(title: "Alternative", passage: c.distractor, url: url),
                           AmbientWebAnswer.Source(title: "Reference", passage: c.evidence, url: url)]
            guard let result = await AmbientWebAnswer.answer(q, sources: sources, summarize: true) else {
                missing += 1
                continue
            }
            if result.summary == nil { excerpts += 1 } else { summaries += 1 }
            let words = AmbientLiveSearch.words(result.summary ?? result.source.passage)
            XCTAssertEqual(result.source.title, "Reference")
            XCTAssertLessThanOrEqual(words.count, 32)
            XCTAssertTrue(words.prefix(22).contains(c.answer), "\(q) -> \(words)")
        }
        await SpeechRewriter.shared.shutdown()
        print("Local summaries", summaries, "excerpts", excerpts, "abstentions", missing)
        XCTAssertGreaterThan(summaries, 0)
    }

    func testMeetingCaptionBoundaries() throws {
        let config = try JSONDecoder().decode(Config.self, from: Data(#"{"ambientWebSearch":true,"ambientWebAnswers":true}"#.utf8))
        XCTAssertEqual(config.meetingQuestionSearch, .off)
        XCTAssertFalse(config.ambientSearchTopics)
        var gate = MeetingQuestionGate()
        gate.reset(session: "a", at: 5)
        var turn = MeetingSegment(speakerId: "person", start: 4, end: 7, text: "How many moons does Mars have?", channel: .system)
        XCTAssertNil(gate.next(session: "a", at: 8, segments: [turn]))
        turn.start = 5.1
        turn.isProvisional = true
        XCTAssertNil(gate.next(session: "a", at: 8, segments: [turn]))
        turn.isProvisional = false
        XCTAssertNil(gate.next(session: "a", at: 7.1, segments: [turn]))
        XCTAssertNil(gate.next(session: "b", at: 8, segments: [turn]))
        XCTAssertEqual(gate.next(session: "a", at: 8, segments: [turn]), turn)
        turn.speakerLabel = "Renamed"
        XCTAssertNil(gate.next(session: "a", at: 9, segments: [turn]))
        turn.end = 10
        XCTAssertNil(gate.next(session: "a", at: 11, segments: [turn]))
        turn.end = 12
        turn.text = "Why is the sky blue?"
        turn.isPeerMutedRedaction = true
        XCTAssertNil(gate.next(session: "a", at: 13, segments: [turn]))
        turn.isPeerMutedRedaction = false
        turn.end = 14
        turn.isOverlap = true
        XCTAssertNil(gate.next(session: "a", at: 15, segments: [turn]))
        turn.isOverlap = false
        turn.end = 16
        turn.channel = .mic
        XCTAssertEqual(gate.next(session: "a", at: 17, segments: [turn]), turn)
        let hit = AmbientLiveSearch(webEngine: .duckDuckGo, localAnswers: true).candidate(turn.text)
        XCTAssertEqual(hit?.prompt?.automatic, false)
        XCTAssertNil(hit?.bookmark)
        gate.reset(session: "a", at: 18)
        XCTAssertNil(gate.next(session: "a", at: 19, segments: [turn]))
    }

    func testCorrectionAndIncompleteQuestion() throws {
        var search = AmbientLiveSearch(webEngine: .google, localAnswers: true, webAnswers: true, lookup: { _ in nil })
        _ = search.feed("how many moons does", at: 0)
        XCTAssertNil(search.feed("how many moons does", at: 0.6))
        _ = search.feed("how many moons does mars have", at: 1)
        XCTAssertEqual(search.feed("how many moons does mars have", at: 1.6)?.prompt?.automatic, true)
        XCTAssertNil(search.feed("how many moons does mars have actually forget that", at: 1.7))
        XCTAssertNil(search.candidate("We talked about solar panels"))
        XCTAssertNil(search.candidate("Our plan is to explain what is a lunar eclipse."))
        XCTAssertEqual(AmbientSearchPrompt.searchTerms("what is a solar eclipse"), "solar eclipse")
        XCTAssertEqual(AmbientSearchPrompt.searchTerms("how far is mars"), "how far is mars")
        XCTAssertNil(AmbientLiveSearch(lookup: { _ in nil }).candidate("How long is a lunar eclipse?"))
        XCTAssertNil(search.candidate("What is our address?"))
    }

    // Optionally synthesize the same clips again with macOS voices and ffmpeg.
    private func render(_ text: String, voice: String, folder: URL) throws -> Data {
        let input = folder.appendingPathComponent("speech.aiff")
        let output = folder.appendingPathComponent("speech.pcm")
        func run(_ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = arguments
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
        }
        let rate = voice == "Daniel" ? 170 : voice == "Rishi" ? 185 : 165
        try run(["say","-v",voice,"-r",String(rate),"-o",input.path,text])
        try run(["ffmpeg","-loglevel","error","-y","-i",input.path,"-ar","16000","-ac","1",
                 "-af","apad=pad_dur=1.1","-f","f32le",output.path])
        return try Data(contentsOf: output)
    }

    // Optional raw little-endian 16 kHz Float32 audio made from the fixtures above.
    // Replays Parakeet partials and exercises chip selection. Never starts the answer transport.
    @MainActor
    func testSyntheticPartialReplay() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let voices = env["YAP_QUESTION_VOICES"] else {
            throw XCTSkip("Set YAP_QUESTION_VOICES for synthetic speech replay")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = StreamingEouAsrManager(chunkSize: .ms160)
        try await model.loadModels(from: AmbientSearchModel.directory)
        for voice in voices.split(separator: ",") {
            guard ["Samantha", "Rishi", "Daniel"].contains(voice) else {
                XCTFail("Unknown synthetic fixture set")
                return
            }
            let cases = voice == "Daniel" ? Sim.reserved : Sim.development
            let negatives = voice == "Daniel" ? Sim.reservedControls : Sim.controls
            var rows = [[String]]()
            for i in 0..<(cases.count + negatives.count) {
                let data: Data
                if let folder = env["YAP_QUESTION_FIXTURES"] {
                    data = try Data(contentsOf: URL(fileURLWithPath: folder).appendingPathComponent("\(voice)-\(i).pcm"))
                } else {
                    let text = i < cases.count ? cases[i].spoken : negatives[i - cases.count]
                    data = try render(text, voice: String(voice), folder: dir)
                }
                let audio = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                await AmbientSearchModel.prime(model)
                var partials = [String]()
                for start in stride(from: 0, through: audio.count - 4096, by: 4096) {
                    let text = try await AmbientSearchModel.partial(Array(audio[start..<(start+4096)]), model: model)
                    partials.append(text)
                }
                await model.reset()
                rows.append(partials)
            }
            print(voice, Sim.speech(rows, holdout: voice == "Daniel"))
            // Approximate a shorter quiet tail and publication only after
            // complete five-block windows. No voice identity is inferred.
            let short = rows.map { Array($0.dropLast()) }
            print("Batched", voice, Sim.speech(short, holdout: voice == "Daniel", batch: 5))
        }
    }
}
