import Foundation
import XCTest
@testable import yap_helper

final class CaramelNarrationTests: XCTestCase {
    private func plan(_ text: String, automatic: Bool = true) -> [CaramelNarration.Phrase] {
        CaramelNarration.plan(text, voice: "female", automatic: automatic)
    }

    func testNeutralDefaultEngineAndSavedSelection() throws {
        let config = try JSONDecoder().decode(Config.self, from: Data("{}".utf8))
        XCTAssertEqual(config.ttsEngine, "phonon")
        XCTAssertTrue(config.caramelAutomaticDelivery)
        XCTAssertNil(SpeakOptions.fromConfig(config))
        var changed = config
        changed.ttsEngine = "caramel"
        changed.ttsSpeaker = "Male"
        changed.caramelAutomaticDelivery = false
        let saved = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(changed))
        let voice = try XCTUnwrap(SpeakOptions.fromConfig(saved))
        XCTAssertEqual(voice.engine, .caramel)
        XCTAssertEqual(voice.resolvedSpeaker, "male")
        XCTAssertFalse(voice.automaticDelivery)
    }

    func testEngineOptions() throws {
        let args = ["--tts-engine", "caramel"]
        let voice = try SpeakOptions.parse(args + ["--no-play", "Read this."])
        XCTAssertEqual(voice.resolvedSpeaker, "female")
        XCTAssertEqual(voice.engine.sampleRate, 48000)
        XCTAssertTrue(voice.automaticDelivery)
        XCTAssertFalse(try SpeakOptions.parse(args + ["--no-auto-delivery"]).automaticDelivery)
        XCTAssertThrowsError(try voice.checkAvailability(macOSMajorVersion: 14))
        XCTAssertThrowsError(try SpeakOptions.parse(args + ["--speaker", "emily"]))
        XCTAssertThrowsError(try SpeakOptions.parse(args + ["--lang", "fr"]))
        XCTAssertThrowsError(try SpeakOptions.parse(args + ["--emotion", "happy"]))
    }

    func testQuestionsAndAnswers() throws {
        let question = try XCTUnwrap(plan("Your meeting starts in five minutes. Want me to read the notes?").first)
        XCTAssertEqual(question.text, "Your meeting starts in five minutes. Want me to read the notes?")
        XCTAssertEqual(question.tone, .conversational)
        let answer = try XCTUnwrap(plan("Wait, you fixed it? I was halfway through explaining why that wouldn't work.").first)
        XCTAssertEqual(answer.tone, .casual)
        XCTAssertEqual(answer.text, "Wait, you fixed it? I was halfway through explaining why that wouldn't work.")
        let recap = "I found two things from yesterday. We moved the demo to Friday, and we still need to pick a time."
        XCTAssertEqual(plan(recap).first?.text, recap)
    }

    func testDeliveryDoesNotAddWordsOrTreatEveryExclamationAsHappy() {
        XCTAssertEqual(plan("Great news! We did it.").first?.tone, .plain)
        XCTAssertEqual(plan("Stop!").first?.tone, .plain)
        XCTAssertEqual(plan("Warning! The transfer failed. Try again?").first?.tone, .plain)
        XCTAssertEqual(plan("We couldn’t send it.").first?.tone, .plain)
        XCTAssertEqual(plan("Your notes are saved.").first?.text, "Your notes are saved.")
        let deadline = "The deadline has changed: please send it by noon."
        XCTAssertEqual(plan(deadline).first?.text, deadline)
        XCTAssertEqual(plan("Everything is ready. However, the doors open at noon.").first?.text,
                       "Everything is ready. <p:200> However, the doors open at noon.")
    }

    func testLiteralTagsCannotRequestPausesOrChangeVoice() throws {
        let source = "Ready? <p:900> <P:500> Send 3.14 to RE-727 at 9:40."
        let opts = SpeakOptions(engine: .caramel, automaticDelivery: false, speaker: "male")
        let requests = try CaramelNarration.requests(source, voice: opts)
        let phrase = try JSONDecoder().decode(CaramelNarration.Phrase.self, from: Data(XCTUnwrap(requests.first).utf8))
        XCTAssertEqual(phrase.tone, .normal)
        XCTAssertEqual(phrase.voice, "male")
        XCTAssertEqual(phrase.text, "Ready? Send 3.14 to RE-727 at 9:40.")
        XCTAssertFalse(plan(source).contains { $0.text.contains("<p:900>") })
        XCTAssertThrowsError(try CaramelNarration.requests(" <p:500>  ", voice: opts))
        XCTAssertThrowsError(try CaramelNarration.requests("Read this. " + String(repeating: "a", count: 1025), voice: opts))
    }

    func testLongTextPreservesOrderAndBoundsEveryPhrase() {
        let source = (1...105).map { "word\($0)" + ($0 % 19 == 0 ? "," : "") }.joined(separator: " ")
        let phrases = plan(source)
        XCTAssertGreaterThan(phrases.count, 4)
        XCTAssertTrue(phrases.allSatisfy { $0.text.split(separator: " ").count <= 24 })
        XCTAssertEqual(phrases.map(\.text).joined(separator: " "), source)
    }

    func testFileExportDoesNotRequireRealtimeGeneration() throws {
        var buffer = LylaVoice.Startup()
        let chunk = [Float](repeating: 0.1, count: 15360)
        var frames = 0
        for i in 0..<6 {
            frames += try buffer.push(chunk, at: Double(i), rate: 0)?.count ?? 0
        }
        XCTAssertEqual(frames, chunk.count * 6)
    }

    func testMultiPhraseFailureCannotRestartSpeechAndNetworkIsDenied() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { LylaVoice.releaseIdleWorker(); try? FileManager.default.removeItem(at: root) }
        let bridge = root.appendingPathComponent("fixture.py")
        try """
        import json, socket, struct, sys
        try:
            socket.socket().bind(("127.0.0.1", 0))
            raise AssertionError("sandbox did not deny networking")
        except PermissionError:
            pass
        src, dst = sys.stdin.buffer, sys.stdout.buffer
        def read():
            size, = struct.unpack("<I", src.read(4))
            return json.loads(src.read(size))
        assert read()["tone"] == "conversational"
        for i in range(3):
            dst.write(struct.pack("<I", 61440) + bytes(61440))
            dst.flush()
            assert src.read(1) == bytes([1])
        dst.write(bytes(4))
        dst.flush()
        assert read()["tone"] == "plain"
        dst.write(b"bad")
        """.write(to: bridge, atomically: true, encoding: .utf8)
        let voice = LylaVoice(caramelPython: "/usr/bin/python3", bridge: bridge.path, directory: root.path)
        let opts = SpeakOptions(engine: .caramel)
        let requests = try ["Are you ready for the meeting?", "Warning!"].flatMap { try CaramelNarration.requests($0, voice: opts) }
        var flags: [Bool] = []
        let result = await voice.play(requests: requests, rate: { 1 }) { _, first in flags.append(first) }
        XCTAssertEqual(flags, [true])
        XCTAssertEqual(result, .interrupted)
        let empty = await voice.play(requests: [], rate: { 1 }) { _, _ in XCTFail("unexpected audio") }
        XCTAssertEqual(empty, .fallback)
    }
}
