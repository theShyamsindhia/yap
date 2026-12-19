import Foundation
import XCTest

@testable import yap_helper

/// `AmbientSliceStateMachine.peekUncommittedAudioTail`: Quick Catch-Up reads the open slice
/// without changing what the machine seals next.
final class MeetingSliceEngineTests: XCTestCase {
    private let chunkN = TwoStageSpeechGate.chunkSamples

    /// A chunk whose every sample encodes its absolute position, so offsets can be checked exactly.
    private func chunk(_ index: Int) -> [Float] {
        (0..<chunkN).map { Self.sample(at: index * chunkN + $0) }
    }

    static func sample(at absolute: Int) -> Float {
        Float((absolute &* 7_919) % 2_000) / 2_000 * 0.4 + 0.05
    }

    private func config() -> AmbientSliceConfig {
        var c = AmbientSliceConfig()
        c.silenceSliceSeconds = 1.0
        c.longSilenceSealSeconds = 1.0
        c.minSliceSpeechSeconds = 0.5
        c.firstSliceSoftMaxSeconds = 600
        c.firstSliceHardMaxSeconds = 720
        return c
    }

    private func assertSameSlice(_ a: SealedAudioSlice?, _ b: SealedAudioSlice?, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a == nil, b == nil, file: file, line: line)
        guard let a, let b else { return }
        XCTAssertEqual(a.index, b.index, file: file, line: line)
        XCTAssertEqual(a.episodeIndex, b.episodeIndex, file: file, line: line)
        XCTAssertEqual(a.trigger, b.trigger, file: file, line: line)
        XCTAssertEqual(a.startSample, b.startSample, file: file, line: line)
        XCTAssertEqual(a.endSample, b.endSample, file: file, line: line)
        XCTAssertEqual(a.overlapPrefixSamples, b.overlapPrefixSamples, file: file, line: line)
        XCTAssertEqual(a.confirmedSpeechSeconds, b.confirmedSpeechSeconds, file: file, line: line)
        XCTAssertEqual(a.primarySamples, b.primarySamples, file: file, line: line)
    }

    func testPeekReturnsExactOpenSamplesAndOffsetsWithoutChangingWhatSealsNext() throws {
        // `peeked` is peeked after every chunk; `control` never is. They must seal identically.
        let peeked = AmbientSliceStateMachine(config: config())
        let control = AmbientSliceStateMachine(config: config())

        // 3 quiet, 8 speech, 4 quiet (seals slice 0), 3 quiet, 6 speech (slice 1 stays open).
        let speech: [Bool] =
            Array(repeating: false, count: 3) + Array(repeating: true, count: 8)
            + Array(repeating: false, count: 4) + Array(repeating: false, count: 3)
            + Array(repeating: true, count: 6)

        var sealedCount = 0
        for (i, isSpeech) in speech.enumerated() {
            XCTAssertNil(
                peeked.state == .idle ? peeked.peekUncommittedAudioTail() : nil,
                "No open slice while idle (the pre-roll is not speech)")
            let a = peeked.ingest(primary: chunk(i), stage1Awake: isSpeech, isSpeech: isSpeech)
            let b = control.ingest(primary: chunk(i), stage1Awake: isSpeech, isSpeech: isSpeech)
            assertSameSlice(a, b)
            if a != nil { sealedCount += 1 }

            // Peek twice: the second call must see exactly what the first saw.
            let first = peeked.peekUncommittedAudioTail()
            let second = peeked.peekUncommittedAudioTail()
            XCTAssertEqual(first?.primarySamples, second?.primarySamples)
            XCTAssertEqual(first?.startSample, second?.startSample)
            XCTAssertEqual(peeked.state, control.state)
            XCTAssertEqual(peeked.currentCursorSamples, control.currentCursorSamples)
            XCTAssertEqual(peeked.metrics, control.metrics)
        }
        XCTAssertEqual(sealedCount, 1, "Slice 0 sealed on silence; slice 1 is still open")
        XCTAssertEqual(peeked.state, .active)

        // Slice 1 opened at its speech onset (chunk 19) with the pre-roll since the seal.
        let tail = try XCTUnwrap(peeked.peekUncommittedAudioTail())
        let episodeStart = Int(peeked.currentEpisodeStartSample)
        let sliceStart = Int(peeked.currentSliceStartSample)
        XCTAssertEqual(episodeStart, 0, "The episode began with the first slice's pre-roll")
        XCTAssertGreaterThan(sliceStart, 0)
        XCTAssertEqual(Int(tail.startSample), sliceStart - episodeStart)
        XCTAssertEqual(Int(tail.endSample), speech.count * chunkN - episodeStart)
        XCTAssertEqual(tail.primarySamples.count, Int(tail.endSample - tail.startSample))
        XCTAssertEqual(tail.overlapPrefixSamples, 0)
        XCTAssertNil(tail.secondaryMicSamples)
        XCTAssertEqual(tail.episodeRelativeEndSeconds, Double(speech.count * chunkN) / 16_000, accuracy: 1e-9)
        for (offset, value) in tail.primarySamples.enumerated() where offset % 997 == 0 {
            XCTAssertEqual(value, Self.sample(at: sliceStart + offset), "sample \(offset)")
        }

        // Capped peek keeps only the newest audio and moves the start with it.
        let capped = try XCTUnwrap(peeked.peekUncommittedAudioTail(maxSeconds: 0.5))
        XCTAssertEqual(capped.primarySamples.count, 2 * chunkN)
        XCTAssertEqual(capped.endSample, tail.endSample)
        XCTAssertEqual(capped.startSample, tail.endSample - Int64(2 * chunkN))
        XCTAssertEqual(capped.primarySamples, Array(tail.primarySamples.suffix(2 * chunkN)))

        // Both machines keep going and seal the same slice 1, peeked or not.
        var a: SealedAudioSlice?
        var b: SealedAudioSlice?
        for i in speech.count..<(speech.count + 4) {
            a = peeked.ingest(primary: chunk(i), stage1Awake: false, isSpeech: false) ?? a
            b = control.ingest(primary: chunk(i), stage1Awake: false, isSpeech: false) ?? b
            _ = peeked.peekUncommittedAudioTail()
        }
        assertSameSlice(a, b)
        XCTAssertEqual(a?.index, 1)
        XCTAssertEqual(a?.startSample, tail.startSample)
        XCTAssertEqual(Array(a?.primarySamples.prefix(tail.primarySamples.count) ?? []), tail.primarySamples)
        XCTAssertNil(peeked.peekUncommittedAudioTail(), "Sealed: nothing is open any more")
        assertSameSlice(peeked.finish(), control.finish())
    }

    func testPeekAfterRollingCutReportsTheOverlapAlreadyHeldByThePreviousSlice() throws {
        var c = config()
        c.firstSliceSoftMaxSeconds = 3.0
        c.softMaxSliceSeconds = 3.0
        c.rollingPauseSeconds = 0.25
        c.rollingOverlapSeconds = 1.024 // 4 chunks
        let machine = AmbientSliceStateMachine(config: c)
        let control = AmbientSliceStateMachine(config: c)

        // 12 speech chunks (3.07 s) then one pause chunk: a rolling cut that keeps a 4-chunk tail.
        var sealed: SealedAudioSlice?
        for i in 0..<13 {
            let isSpeech = i < 12
            sealed = machine.ingest(primary: chunk(i), stage1Awake: isSpeech, isSpeech: isSpeech) ?? sealed
            _ = control.ingest(primary: chunk(i), stage1Awake: isSpeech, isSpeech: isSpeech)
            _ = machine.peekUncommittedAudioTail()
        }
        let first = try XCTUnwrap(sealed)
        XCTAssertEqual(first.trigger, .rollingPause)
        XCTAssertEqual(first.endSample, Int64(13 * chunkN))

        let tail = try XCTUnwrap(machine.peekUncommittedAudioTail())
        XCTAssertEqual(tail.overlapPrefixSamples, Int64(4 * chunkN))
        XCTAssertEqual(tail.startSample, first.endSample - Int64(4 * chunkN))
        XCTAssertEqual(tail.endSample, first.endSample)
        XCTAssertEqual(tail.primarySamples, Array(first.primarySamples.suffix(4 * chunkN)))

        // A peek shorter than the overlap reports only the overlap that is still in view.
        let capped = try XCTUnwrap(machine.peekUncommittedAudioTail(maxSeconds: 0.5))
        XCTAssertEqual(capped.overlapPrefixSamples, Int64(2 * chunkN))

        // The next slice still carries the full overlap, exactly as without any peek.
        var next: SealedAudioSlice?
        var controlNext: SealedAudioSlice?
        for i in 13..<27 {
            let isSpeech = i < 26
            next = machine.ingest(primary: chunk(i), stage1Awake: isSpeech, isSpeech: isSpeech) ?? next
            controlNext = control.ingest(primary: chunk(i), stage1Awake: isSpeech, isSpeech: isSpeech) ?? controlNext
            _ = machine.peekUncommittedAudioTail(maxSeconds: 1)
        }
        assertSameSlice(next, controlNext)
        XCTAssertEqual(next?.overlapPrefixSamples, Int64(4 * chunkN))
        XCTAssertEqual(next?.startSample, tail.startSample)
    }

    func testPeekKeepsBothChannelsAlignedInDualChannelMode() throws {
        let machine = AmbientSliceStateMachine(config: config(), isDualChannel: true)
        for i in 0..<6 {
            let secondary = chunk(i).map { -$0 }
            _ = machine.ingest(primary: chunk(i), secondaryMic: secondary, stage1Awake: true, isSpeech: true)
        }
        let tail = try XCTUnwrap(machine.peekUncommittedAudioTail())
        let secondary = try XCTUnwrap(tail.secondaryMicSamples)
        XCTAssertEqual(secondary.count, tail.primarySamples.count)
        XCTAssertEqual(secondary, tail.primarySamples.map { -$0 })
    }
}
