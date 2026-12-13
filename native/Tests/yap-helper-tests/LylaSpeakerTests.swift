import XCTest
@testable import yap_helper

final class LylaSpeakerTests: XCTestCase {
    private func unit(_ x: Float) -> [Float] {
        [x, sqrt(1 - x * x)] + Array(repeating: 0, count: 254)
    }

    func testPinRoleAndIdentityAlongWithClearWinner() throws {
        let me = LylaSpeaker.Profile(id: "legacy", name: "Sam", centroid: unit(1), isSelf: true)
        let other = LylaSpeaker.Profile(name: "Sam", centroid: unit(0))
        let speaker = LylaSpeaker(me)
        let profiles = LylaSpeaker.available(in: [me, other])
        XCTAssertTrue(speaker.matches(unit(1), against: profiles, seconds: 1))
        XCTAssertTrue(LylaSpeaker(other).matches(unit(0), against: profiles, seconds: 1))
        XCTAssertFalse(speaker.matches(unit(0), against: profiles, seconds: 1))
        XCTAssertFalse(speaker.matches(unit(1), against: profiles, seconds: 0.30))
        XCTAssertFalse(speaker.matches(unit(0.7), against: [me], seconds: 1))
        XCTAssertTrue(speaker.matches(unit(0.7), against: [me], seconds: 2))
        XCTAssertFalse(speaker.matches(unit(1), against: [me, .init(name: "Kim", centroid: unit(0.94))], seconds: 3))
        XCTAssertFalse(speaker.matches([.nan], against: profiles, seconds: 1))
        var changed = me
        changed.isSelf = nil
        XCTAssertNil(speaker.resolve(in: [changed]))
        XCTAssertNil(speaker.resolve(in: [other]))
        XCTAssertTrue(LylaSpeaker.available(in: [me, me, .init(name: "Empty")]).isEmpty)
        let stale = LylaSpeaker.Profile(name: "Old", samples: [.init(label: "a", embedding: unit(1), modelVersion: "old")])
        XCTAssertTrue(LylaSpeaker.available(in: [stale]).isEmpty)
    }

    func testQuietTimeDoesNotSubstituteForSpeech() {
        let quiet = Array(repeating: Float(0), count: 16_000)
        let voice = Array(repeating: Float(0.04), count: 5120)
        XCTAssertNil(LylaSpeakerVerifier.voiceSpan(quiet + voice.dropLast(320) + quiet))
        XCTAssertEqual(LylaSpeakerVerifier.voiceSpan(quiet + voice + quiet)?.samples, 16000..<21120)
        XCTAssertNil(LylaSpeakerVerifier.voiceSpan(voice + [.nan]))
    }

    func testProfileDeletionRevokesProof() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let entry = LylaSpeaker.Profile(name: "Sam", centroid: unit(1))
        SpeakerVoiceprintStore.save([entry], root: root)
        let speaker = LylaSpeaker(entry)
        let proof = LylaVoiceProof(speaker: speaker, revision: try XCTUnwrap(LylaVoiceProof.currentRevision(root: root)))
        XCTAssertTrue(proof.allows(speaker, root: root))
        XCTAssertFalse(proof.allows(LylaSpeaker(.init(name: "Sam")), root: root))
        try FileManager.default.removeItem(at: SpeakerVoiceprintStore.fileURL(root: root))
        XCTAssertFalse(proof.allows(speaker, root: root))
    }

    // Opt in with a folder of mono 16 kHz PCM16 synthetic fixtures. A separate
    // sentence from Samantha enrolls her. Daniel reads the same command as her.
    func testLocalModel() async throws {
        guard let dir = ProcessInfo.processInfo.environment["LYLA_SPEAKER_FIXTURES"] else {
            throw XCTSkip("Requires local WeSpeaker and synthetic speech fixtures")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func audio(_ name: String) throws -> [Float] {
            try PCM16WAVFile.readFloats(from: URL(fileURLWithPath: dir).appendingPathComponent(name + ".wav"))
        }
        let verifier = LylaSpeakerVerifier()
        let speech = try audio("enroll")
        let span = try XCTUnwrap(LylaSpeakerVerifier.voiceSpan(speech))
        let vectors = try await verifier.embeddings(speech, spans: [span.samples])
        let center = try XCTUnwrap(vectors.first)
        XCTAssertEqual(center.count, 256)
        let entry = LylaSpeaker.Profile(name: "Sam", centroid: center, isSelf: true)
        SpeakerVoiceprintStore.save([entry], root: root)
        let speaker = LylaSpeaker(entry)
        for name in ["Samantha", "Daniel"] {
            let pcm = try audio(name)
            let result = await verifier.verify(speaker, pcm: pcm, root: root)
            switch result {
            case .verified(let proof):
                XCTAssertEqual(name, "Samantha")
                XCTAssertTrue(proof.allows(speaker, root: root))
            case .mismatch: XCTAssertEqual(name, "Daniel")
            default: XCTFail("No verification result for synthetic input")
            }
        }
    }
}
