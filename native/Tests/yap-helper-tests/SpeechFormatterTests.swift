import XCTest
@testable import yap_helper

final class SpeechFormatterTests: XCTestCase {
    func testFastPathAcceptsTinyAndCleanText() {
        XCTAssertTrue(SpeechFormatter.shouldFastPath("PostgreSQL"))
        XCTAssertTrue(SpeechFormatter.shouldFastPath("Can we ship v0.1.12 today? Latency dropped 122ms -> 11ms."))
    }

    func testFastPathRejectsCodeURLsMarkdownAndErrors() {
        XCTAssertFalse(
            SpeechFormatter.shouldFastPath(
                "ERR_CONN_REFUSED in RedisClient.connect() (src/cache/redis.ts:84) — retry backoff 500ms"))
        XCTAssertFalse(SpeechFormatter.shouldFastPath("Check https://github.com/FluidInference/FluidAudio/pull/938"))
        XCTAssertFalse(SpeechFormatter.shouldFastPath("## Fix race\n- Updated `prefillKVCache()`"))
        XCTAssertFalse(SpeechFormatter.shouldFastPath("```swift\nlet x = 1\n```"))
    }

    func testCleanHumanizesMarkdownURLsCodeAndUnits() {
        let raw = """
        ## Fix: race in `PocketTtsModelStore.loadIfNeeded()` (#938)
        - See https://github.com/FluidInference/FluidAudio/pull/938 (122ms -> 11.1ms)
        ```swift
        let session = try await manager.makeSession()
        ```
        TL;DR: ship v0.1.12 on `PostgreSQL`.
        """
        let cleaned = SpeechFormatter.clean(raw)
        XCTAssertFalse(cleaned.contains("```"))
        XCTAssertFalse(cleaned.contains("https://"))
        XCTAssertFalse(cleaned.contains("`"))
        XCTAssertTrue(cleaned.contains("a GitHub pull request"))
        XCTAssertTrue(cleaned.contains("122 milliseconds to 11.1 milliseconds"))
        XCTAssertTrue(cleaned.contains("There's a swift code snippet here."))
        XCTAssertTrue(cleaned.contains("version 0 point 1 point 12"))
        XCTAssertTrue(cleaned.contains("Postgres Q L"))
    }

    func testScreenCleanupPreservesContentAndStripsPresentationSyntax() {
        let raw = """
        ## **Yap 0.1.61**
        • Latency: 122ms → 11ms
        • [Release notes](https://example.com/a)
        • 25% faster!
        Ready?
        Test v0.1.60 in 1s
        """
        XCTAssertEqual(SpeechFormatter.cleanScreen(raw),
                       "Yap 0 point 1 point 61. Latency: 122 milliseconds to 11 milliseconds. Release notes. 25 percent faster! Ready? Test version 0 point 1 point 60 in 1 second")
        XCTAssertEqual(SpeechFormatter.cleanScreen("Don't send it. Is 11.1 enough?"), "Don't send it. Is 11.1 enough?")
        XCTAssertEqual(SpeechFormatter.cleanScreen("Check 192.168.3.8"), "Check 192.168.3.8")
        XCTAssertEqual(SpeechFormatter.cleanScreen("See https://example.com?next=1%20secret"), "See a link on example")
        XCTAssertEqual(SpeechFormatter.cleanScreen("Visit https://example.com#ignore"), "Visit a link on example")
        XCTAssertTrue(SpeechFormatter.cleanScreen(" \n•\n---").isEmpty)
    }

    func testScreenNarrationBoundsLatePunctuationWithoutDroppingWords() {
        let text = SpeechFormatter.cleanScreen(String(repeating: "a short phrase ", count: 60) + "at the very end. Next thought.")
        for maxWords in [1, 14, 26] {
            let chunks = SpeechFormatter.chunkForTTS(text, maxWords: maxWords)
            XCTAssertTrue(chunks.allSatisfy { $0.split(whereSeparator: \.isWhitespace).count <= maxWords })
            XCTAssertEqual(chunks.joined(separator: " "), text)
        }
    }

    func testFindSplitIndexProtectsDecimalsAndVersions() {
        let decimal = "Audio starts streaming in 11.1 milliseconds on M4 Max. "
        let split = SpeechFormatter.findSplitIndex(in: decimal, isFirstChunk: false)
        XCTAssertNotNil(split)
        if let split {
            let first = String(decimal[..<split])
            XCTAssertTrue(first.contains("11.1 milliseconds"))
        }
    }

    func testChunkForTTSBreaksLongPassages() {
        let longText = (1...60).map { "word\($0)" }.joined(separator: " ") + "."
        let chunks = SpeechFormatter.chunkForTTS(longText, maxWords: 20)
        XCTAssertGreaterThanOrEqual(chunks.count, 3)
        for chunk in chunks {
            XCTAssertLessThanOrEqual(chunk.split(separator: " ").count, 20)
        }
    }

    func testSpeakerRateCyclingAndFormatting() {
        XCTAssertEqual(Speaker.formatRate(1.0), "1×")
        XCTAssertEqual(Speaker.formatRate(1.25), "1.25×")
        XCTAssertEqual(Speaker.formatRate(1.5), "1.5×")
        XCTAssertEqual(Speaker.formatRate(1.75), "1.75×")
        XCTAssertEqual(Speaker.formatRate(2.0), "2×")

        var rate: Float = 1.0
        var sequence: [Float] = [rate]
        for _ in 0..<5 {
            rate = Speaker.nextRate(after: rate)
            sequence.append(rate)
        }
        XCTAssertEqual(sequence, [1.0, 1.25, 1.5, 1.75, 2.0, 1.0])
        XCTAssertEqual(Speaker.clampedRate(0.1), 0.5)
        XCTAssertEqual(Speaker.clampedRate(9.0), 2.5)
    }

    func testNarrationInterruptionTrackerAutoPausesAndResumesPlaying() {
        var tracker = NarrationInterruptionTracker()
        XCTAssertTrue(tracker.beginDictation(isSpeaking: true, isPaused: false))
        XCTAssertEqual(tracker.priorState, .wasPlaying)
        XCTAssertEqual(tracker.endDictation(isSpeaking: true), .resumePlaying)
        XCTAssertEqual(tracker.priorState, .none)
    }

    func testNarrationInterruptionTrackerPreservesAlreadyPausedState() {
        var tracker = NarrationInterruptionTracker()
        XCTAssertFalse(tracker.beginDictation(isSpeaking: true, isPaused: true))
        XCTAssertEqual(tracker.priorState, .wasPaused)
        XCTAssertEqual(tracker.endDictation(isSpeaking: true), .showPaused)
        XCTAssertEqual(tracker.priorState, .none)
    }

    func testNarrationInterruptionTrackerHandlesIdleMeetingPromotionAndStopMidDictation() {
        var tracker = NarrationInterruptionTracker()
        // Not speaking -> no pause, no restore.
        XCTAssertFalse(tracker.beginDictation(isSpeaking: false, isPaused: false))
        XCTAssertEqual(tracker.endDictation(isSpeaking: false), .none)

        // Playing -> dictation promoted to meeting -> stays paused rather than auto-resuming.
        XCTAssertTrue(tracker.beginDictation(isSpeaking: true, isPaused: false))
        tracker.keepPausedAfterDictation()
        XCTAssertEqual(tracker.endDictation(isSpeaking: true), .showPaused)

        // Playing -> narration stops while dictating -> nothing to restore.
        XCTAssertTrue(tracker.beginDictation(isSpeaking: true, isPaused: false))
        XCTAssertEqual(tracker.endDictation(isSpeaking: false), .none)
    }

    func testSpeechRewriterSplitsLongTextIntoFaithfulChunksPreservingCodeFences() {
        let short = "Just one short paragraph."
        XCTAssertEqual(SpeechRewriter.splitIntoChunks(short), [short])

        let section1 = "# Overview\n" + String(repeating: "This is an important detail about the architecture. ", count: 12)
        let codeBlock = "```swift\nfunc hello() {\n    print(\"world\")\n}\n```"
        let section2 = "# Next Steps\n" + String(repeating: "We must also verify every edge case carefully. ", count: 12)
        let combined = [section1, codeBlock, section2].joined(separator: "\n\n")

        let chunks = SpeechRewriter.splitIntoChunks(combined, targetChars: 550, maxChars: 900)
        XCTAssertGreaterThanOrEqual(chunks.count, 3)
        // Code fence stays atomic (never split across chunks).
        XCTAssertTrue(chunks.contains { $0.contains("```swift") && $0.contains("print(\"world\")") && $0.hasSuffix("```") })
        // First and last sections are both preserved intact.
        XCTAssertTrue(chunks.first?.contains("Overview") == true)
        XCTAssertTrue(chunks.last?.contains("Next Steps") == true)
    }
}
