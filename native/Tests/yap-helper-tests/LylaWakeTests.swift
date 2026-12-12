import FluidAudio
import XCTest
@testable import yap_helper

/// Synthetic speech stays in memory. No mic, playback, AX, user vocabulary or live commands.
@available(macOS 15.0, *)
final class LylaWakeTests: XCTestCase {
    func testOptInSuppressesFluidAudioTranscriptLogs() {
        let prior = AppLogger.minimumLevel
        defer { AppLogger.minimumLevel = prior }
        AppLogger.minimumLevel = .debug
        Speaker.configureLylaLogging(environment: [:])
        XCTAssertEqual(AppLogger.minimumLevel, .debug)
        for flag in ["YAP_LYLA_VOICE", "YAP_LYLA_HANDSFREE"] {
            AppLogger.minimumLevel = .info
            Speaker.configureLylaLogging(environment: [flag: "1"])
            XCTAssertEqual(AppLogger.minimumLevel, .warning)
            AppLogger.minimumLevel = .error
            Speaker.configureLylaLogging(environment: [flag: "1"])
            XCTAssertEqual(AppLogger.minimumLevel, .error)
        }
    }

    private func detectedTakes(_ rendered: [Float]) -> [[Float]] {
        let resampler = StreamingResampler(targetSampleRate: 16_000)
        let detector = TwoStageSpeechGate()
        var gate = LylaUtterance()
        let size = TwoStageSpeechGate.chunkSamples
        let quiet = [Float](repeating: 0, count: size)
        let pcm = resampler.process(rendered, sampleRate: Double(PocketTtsConstants.audioSampleRate))
        let audio = quiet + pcm + resampler.flush() + quiet + quiet + quiet
        var takes = [[Float]]()
        for start in stride(from: 0, through: audio.count - size, by: size) {
            let chunk = Array(audio[start..<(start + size)])
            let speech = detector.analyzeDSP(chunk).isSpeech
            if let take = gate.feed(chunk, speech: speech) { takes.append(take) }
        }
        return takes
    }

    func testInstalledRecognizerWithSyntheticWakePhrases() async throws {
        guard ProcessInfo.processInfo.environment["LYLA_TEST_LOCAL_WAKE"] == "1",
              ModelID.fluidPro.isCached else { throw XCTSkip("optional offline speech recognition probe") }
        let prior = AppLogger.minimumLevel
        defer { AppLogger.minimumLevel = prior }
        Speaker.configureLylaLogging(environment: ["YAP_LYLA_HANDSFREE": "1"])
        let voice = PocketTtsSmallManager(model: .phonon31m)
        try await Speaker.loadLocalPhonon(voice, roots: .live)
        let recognizer = Transcriber(model: .fluidPro)
        try await recognizer.load()
        let scripts: [(String, LylaIntent?)] = [
            ("Hey Lyla, dictate I'll be there in ten minutes.", .dictate("I'll be there in ten minutes.")),
            ("Hey Lyla, send message.", .requestSend),
            ("Hey Lyla, confirm send.", .confirmSend),
            ("Hey Lyla, stop.", .stop),
            ("Hey Lyla, cancel.", .cancel),
            ("Hey Lyla, what's going on?", .read),
            ("Hey Lyla, read this.", .read),
            ("Confirm send.", nil),
            ("I said hey Lyla, send message.", nil),
            ("Hey Lyla, don't send message.", nil),
            ("Hey Lyla, confirm send later.", nil)
        ]
        for (text, expected) in scripts {
            let rendered = try await voice.synthesizeSamples(text: text, voice: "en_us_Everly", seed: 42)
            let takes = detectedTakes(rendered)
            XCTAssertEqual(takes.count, 1, text)
            XCTAssertTrue(detectedTakes(rendered.map { $0 * 0.01 }).isEmpty, text)
            var transcripts = [String]()
            for take in takes { transcripts.append(try await recognizer.transcribe(take)) }
            let intents = transcripts.compactMap(LylaIntent.init)
            XCTAssertEqual(intents, expected.map { [$0] } ?? [], text)
            for transcript in transcripts {
                let interruption = expected == .stop || expected == .cancel ? expected : nil
                XCTAssertEqual(LylaIntent.admitted(transcript, duringPlayback: true), interruption, text)
            }
        }
    }
}
