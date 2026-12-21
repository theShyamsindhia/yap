import XCTest

@testable import yap_helper

/// `rawBeforePolish` in `history.jsonl`: the formatted text local AI polish rewrote, so a wrong word in
/// a pasted dictation can be traced to the step that put it there.
final class HistoryPolishTraceTests: XCTestCase {
    private var url: URL!

    override func setUpWithError() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yap-history-trace-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("history.jsonl")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    private func lines() throws -> [[String: Any]] {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
    }

    func testCodableRoundTripKeepsTheField() throws {
        let entry = HistoryEntry(
            at: "2026-12-20T10:00:00Z", text: "Ship it on Friday.", raw: "ship it on friday", audioSeconds: 2.5,
            transcribeMs: 80, delivery: "pasted", model: "fluid-speech-pro",
            rawBeforePolish: "Ship it on friday.")
        let data = try JSONEncoder().encode(entry)
        let decoded = try JSONDecoder().decode(HistoryEntry.self, from: data)
        XCTAssertEqual(decoded, entry)
        XCTAssertEqual(decoded.rawBeforePolish, "Ship it on friday.")

        // Without polish the key is not written at all.
        let plain = HistoryEntry(
            at: "2026-12-20T10:00:00Z", text: "Ship it on Friday.", raw: nil, audioSeconds: 2.5, transcribeMs: 80,
            delivery: "pasted")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as? [String: Any])
        XCTAssertNil(object["rawBeforePolish"])
        XCTAssertNil(try JSONDecoder().decode(HistoryEntry.self, from: JSONEncoder().encode(plain)).rawBeforePolish)
    }

    func testEntriesWrittenBeforeTheFieldStillDecode() throws {
        // Lines as 0.1.84 and earlier wrote them: the oldest shape, and one with every optional key.
        let legacy = [
            #"{"at":"2026-12-06T08:00:00Z","audioSeconds":1.2,"delivery":"pasted","text":"Hello there.","transcribeMs":41}"#,
            #"{"appBundleID":"com.t3tools.t3code","asrMs":30.5,"at":"2026-12-19T09:30:00Z","audioSeconds":4.25,"delivery":"pasted","emotion":"neutral","emotionScore":0.91,"formatMs":2.1,"handsFree":false,"insertMs":8,"isYou":true,"keyUpMs":52.4,"lowLatencyAudio":true,"model":"fluid-speech-pro","path":"speculated","raw":"what is the file name","sent":false,"text":"What is the file name?","transcribeMs":44}"#,
        ]
        try Data((legacy.joined(separator: "\n") + "\n").utf8).write(to: url)

        let entries = History.entries(from: url)
        XCTAssertEqual(entries.count, 2)
        XCTAssertTrue(entries.allSatisfy { $0.rawBeforePolish == nil })
        XCTAssertEqual(entries.first?.text, "What is the file name?")
        XCTAssertEqual(entries.first?.raw, "what is the file name")
        XCTAssertEqual(History.recent(2, from: url), ["What is the file name?", "Hello there."])

        // A new line next to old ones, and an unknown key from a later build, read back the same way.
        History.append(
            text: "Send it to Sarah.", raw: "send it to sara", audioSeconds: 2, transcribeMs: 50, delivery: "pasted",
            rawBeforePolish: "Send it to Sara.", to: url)
        let mixed = History.entries(from: url)
        XCTAssertEqual(mixed.map(\.rawBeforePolish), ["Send it to Sara.", nil, nil])
    }

    func testAppendWritesTheFieldOnlyWhenPolishChangedTheText() throws {
        History.append(
            text: "Send it to Sarah.", raw: "send it to sara", audioSeconds: 2, transcribeMs: 50, delivery: "pasted",
            rawBeforePolish: "Send it to Sara.", to: url)
        // Polish ran and returned its input: nothing to trace.
        History.append(
            text: "Send it to Sara.", raw: "send it to sara", audioSeconds: 2, transcribeMs: 50, delivery: "pasted",
            rawBeforePolish: "Send it to Sara.", to: url)
        // Polish did not run.
        History.append(
            text: "Send it to Sara.", raw: "send it to sara", audioSeconds: 2, transcribeMs: 50, delivery: "pasted",
            to: url)

        let written = try lines()
        XCTAssertEqual(written.count, 3)
        XCTAssertEqual(written[0]["rawBeforePolish"] as? String, "Send it to Sara.")
        XCTAssertEqual(written[0]["raw"] as? String, "send it to sara")
        XCTAssertNil(written[1]["rawBeforePolish"])
        XCTAssertNil(written[2]["rawBeforePolish"])
    }

    func testTheFieldSurvivesALaterTagUpdate() throws {
        let at = History.append(
            text: "Send it to Sarah.", raw: nil, audioSeconds: 2, transcribeMs: 50, delivery: "pasted",
            rawBeforePolish: "Send it to Sara.", to: url)
        History.updateTags(at: at, text: "Send it to Sarah.", emotion: "happy", score: 0.8, in: url)
        let entry = try XCTUnwrap(History.entries(from: url).first)
        XCTAssertEqual(entry.emotion, "happy")
        XCTAssertEqual(entry.rawBeforePolish, "Send it to Sara.")
    }

    func testTraceOnlyReportsPolishThatChangedTheText() {
        // Polish switched on but declined, timed out or rejected: `rawBeforePolish` is set, nothing changed.
        var trace = DictationTrace(rawBeforePolish: "Send it to Sara.")
        XCTAssertNil(trace.polishedFrom)
        trace.polishChanged = true
        XCTAssertEqual(trace.polishedFrom, "Send it to Sara.")
        XCTAssertNil(DictationTrace.none.polishedFrom)
    }

    func testFinalizeWithoutPolishLeavesNoTrace() async {
        let output = await Dictation.finalizeDetailed(
            from: "send it to sara on friday", format: true, localPolish: false, useFDT: false, screen: nil)
        XCTAssertNil(output.trace.rawBeforePolish)
        XCTAssertFalse(output.trace.polishChanged)
        XCTAssertNil(output.trace.polishedFrom)
    }
}
