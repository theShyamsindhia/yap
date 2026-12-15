import AVFoundation
import FluidAudio
import SwiftUI
import XCTest
@testable import yap_helper

final class AmbientLiveSearchTests: XCTestCase {
    func testDefaultsOffAndIndependentFromAssistant() throws {
        var config = try JSONDecoder().decode(Config.self, from: Data("{}".utf8))
        XCTAssertFalse(config.ambientLiveSearch)
        XCTAssertTrue(config.ambientSearchOwnerID.isEmpty)
        config.ambientLiveSearch = true
        config.ambientSearchOwnerID = "abc"
        let decoded = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(config))
        XCTAssertTrue(decoded.ambientLiveSearch)
        XCTAssertEqual(decoded.ambientSearchOwnerID, "abc")
        XCTAssertFalse(decoded.lylaEnabled)
    }

    func testSpeechWithoutWakePersistsCorrectsAndExpires() {
        var search = AmbientLiveSearch(lookup: { _ in nil })
        XCTAssertNil(search.feed("we saw a lunar", at: 0))
        XCTAssertNil(search.feed("we saw a lunar eclipse", at: 0.26))
        XCTAssertNil(search.feed("we saw a lunar eclipse", at: 0.35))
        XCTAssertEqual(search.feed("we saw a lunar eclipse and the shadow", at: 0.52)?.title, "Lunar eclipse")
        let correction = "we saw a lunar eclipse actually I meant a solar eclipse"
        XCTAssertNil(search.feed(correction, at: 2.2))
        XCTAssertEqual(search.feed(correction, at: 2.5)?.title, "Solar eclipse")
        XCTAssertNil(search.feed(correction, at: 5.6))
    }

    func testUncertainMatchAndChatterAbstain() {
        var search = AmbientLiveSearch(lookup: { _ in nil })
        for i in 0...10 {
            XCTAssertNil(search.feed("did we ever decide when to leave", at: Double(i)))
        }
        let first = AmbientSearchHit(title: "One", detail: "", source: "")
        let second = AmbientSearchHit(title: "Two", detail: "", source: "")
        search = AmbientLiveSearch(passages: [.init("garden poster", hit: first), .init("garden poster", hit: second)])
        XCTAssertNil(search.feed("garden poster", at: 1))
        XCTAssertNil(search.feed("garden poster", at: 2))
    }

    func testDictionaryUsesOnlyAdjacentContentWords() {
        let q = AmbientLiveSearch.Query("I remember our project and machine learning 2026")
        XCTAssertEqual(q.phrases, ["machine learning"])
        var search = AmbientLiveSearch(passages: [], lookup: { term in
            .init(title: term, detail: "Offline", source: "Test")
        })
        XCTAssertNil(search.feed("machine", at: 1))
        XCTAssertNil(search.feed("machine learning", at: 2))
        XCTAssertEqual(search.feed("machine learning", at: 2.25)?.title, "machine learning")
    }

    func testCaptureGateRejectsPreRollStallsGapsAndReplays() {
        var gate = AmbientSearchStream.Gate(after: 10)
        XCTAssertFalse(gate.accepts(end: 10.1, now: 10.3, count: 4096))
        XCTAssertFalse(gate.accepts(end: .nan, now: 11, count: 4096))
        XCTAssertFalse(gate.accepts(end: 11, now: 12, count: 4096))
        XCTAssertFalse(gate.accepts(end: 11, now: 11, count: 0))
        XCTAssertTrue(gate.accepts(end: 11, now: 11.1, count: 4096))
        XCTAssertTrue(gate.accepts(end: 11.256, now: 11.5, count: 4096))
        XCTAssertFalse(gate.accepts(end: 11.256, now: 11.5, count: 4096))
        XCTAssertFalse(gate.accepts(end: 11.8, now: 11.9, count: 4096))
    }

    func testOwnerRejectionPreventsRecognitionAndPublishing() async throws {
        let model = StreamingEouAsrManager(chunkSize: .ms160) // Intentionally unloaded
        let (stream, input) = AsyncStream<AmbientSearchStream.Block>.makeStream()
        for i in 1...5 { input.yield(.init(audio: Array(repeating: 0, count: 4096), end: Double(i) * 0.256)) }
        input.finish()
        var checked = false
        do {
            try await AmbientSearchStream.run(stream, model: model, owner: LylaSpeaker(ownerID: "test"), ids: [],
                                              verify: { speaker, pcm in
                XCTAssertTrue(speaker.isSelf)
                XCTAssertEqual(pcm.count, 5 * 4096)
                checked = true
                return .mismatch
            }, publish: { _, _, _ in XCTFail("No output allowed") })
            XCTFail("The stream should stop")
        } catch is CancellationError {}
        XCTAssertTrue(checked)
    }

    func testSavedEvidenceHonorsBookmarksAndRevocation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let id = UUID().uuidString.lowercased()
        let dir = MeetingStore.sessionDirectory(id: id, root: root)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let stamp = "2026-12-10T12:00:00Z"
        var record = MeetingSessionRecord(id: id, title: "", createdAt: stamp, status: .completed,
            captureMode: .singleMic, languageMode: .auto, durationSeconds: 30, speakerCount: 1, wordCount: 10,
            asrEngine: "", diarizerEngine: "", previewText: "", directoryPath: dir.path, isAmbient: true)
        var doc = MeetingTranscriptDocument(id: id, title: "", createdAt: stamp, segments: [
            MeetingSegment(speakerId: "a", start: 1, end: 4, text: "garden poster colors"),
            MeetingSegment(speakerId: "a", start: 4, end: 7, text: "paper weight"),
            MeetingSegment(speakerId: "a", start: 7, end: 9, text: "unfinished idea", isProvisional: true)
        ], isAmbient: true)
        let file = dir.appendingPathComponent("transcript.json")
        func write() throws {
            try MeetingStore.saveSummary(record, in: dir)
            try JSONEncoder().encode(doc).write(to: file, options: .atomic)
        }
        func results() -> [AmbientLiveSearch.Passage] { AmbientLiveSearch.saved([id], root: root) }
        try write()
        XCTAssertTrue(results().isEmpty)
        let bookmark = MeetingMoment(timestampSeconds: 1, segmentId: doc.segments[0].id)
        try JSONEncoder().encode([bookmark]).write(to: MeetingStore.momentsURL(for: dir))
        record.momentCount = 1
        try write()
        let passages = results()
        XCTAssertEqual(passages.count, 1)
        var search = AmbientLiveSearch(passages: passages, lookup: { _ in nil })
        XCTAssertNil(search.feed("remember the garden poster", at: 1))
        let hit = try XCTUnwrap(search.feed("remember the garden poster", at: 1.3))
        XCTAssertFalse((hit.title + hit.detail).contains("garden"))
        let target = try XCTUnwrap(hit.bookmark)
        XCTAssertTrue(target.valid(root: root))
        try FileManager.default.removeItem(at: MeetingStore.momentsURL(for: dir))
        XCTAssertFalse(target.valid(root: root))
        XCTAssertTrue(results().isEmpty)
        record.isPinned = true
        try write()
        XCTAssertEqual(results().count, 2)
        let before = try XCTUnwrap(results().first?.hit.bookmark)
        doc.segments[0].isPeerMutedRedaction = true
        try write()
        XCTAssertFalse(before.valid(root: root))
        XCTAssertTrue(results().isEmpty)
        doc.segments[0].isPeerMutedRedaction = false
        try write()
        try Data().write(to: dir.appendingPathComponent("vault.json"))
        XCTAssertTrue(results().isEmpty)
    }

    @MainActor
    func testResultFitsCollapsedAndExpanded() throws {
        let hit = AmbientSearchHit(title: "Solar eclipse", detail: String(repeating: "A local definition. ", count: 20), source: "Mac dictionary")
        for scheme in [ColorScheme.light, .dark] {
            var height: CGFloat = 0
            for expanded in [false, true] {
                let view = AmbientSearchCard(hit: hit, expanded: expanded, toggle: {}, close: {}, open: {})
                    .environment(\.colorScheme, scheme)
                let image = try XCTUnwrap(ImageRenderer(content: view).cgImage)
                XCTAssertEqual(image.width, 348)
                XCTAssertGreaterThan(CGFloat(image.height), height)
                height = CGFloat(image.height)
            }
        }
    }

    /// Opt-in integration test. The supplied WAV is a fictional local TTS fixture.
    @MainActor
    func testOfflineStreamingFixture() async throws {
        guard let path = ProcessInfo.processInfo.environment["YAP_TEST_LIVE_SEARCH_WAV"] else { throw XCTSkip("No synthetic speech fixture") }
        let audio = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        XCTAssertEqual(audio.processingFormat.sampleRate, 16000)
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length)))
        try audio.read(into: pcm)
        let samples = try XCTUnwrap(pcm.floatChannelData?[0])
        let model = StreamingEouAsrManager(chunkSize: .ms160)
        try await model.loadModels(from: AmbientSearchModel.directory)
        let (stream, input) = AsyncStream<AmbientSearchStream.Block>.makeStream()
        for start in stride(from: 0, through: Int(audio.length) - 4096, by: 4096) {
            input.yield(.init(audio: Array(UnsafeBufferPointer(start: samples + start, count: 4096)), end: Double(start + 4096) / 16000))
        }
        input.finish()
        var first: Double?
        try await AmbientSearchStream.run(stream, model: model, owner: nil, ids: []) { hit, _, time in
            if first == nil && hit?.title == "Binary search" { first = time }
        }
        XCTAssertLessThan(try XCTUnwrap(first), Double(audio.length) / 16_000 - 0.5)
    }
}
