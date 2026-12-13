import CoreML
import FluidAudio
import Foundation

/// Part of a command's approval seal. "Only me" pins the enrolled profile as
/// well as its role, so changing who is marked as me cannot redirect a command.
struct LylaSpeaker: Codable, Hashable, Sendable {
    typealias Profile = SpeakerVoiceprintStore.Entry
    let id: String
    let isSelf: Bool

    init(_ profile: Profile) {
        id = profile.id
        isSelf = profile.isSelfProfile
    }

    static func available(in profiles: [Profile]) -> [Profile] {
        let groups = Dictionary(grouping: profiles, by: \.id)
        let selfCount = profiles.filter(\.isSelfProfile).count
        return profiles.filter { profile in
            (!profile.isSelfProfile || selfCount == 1) &&
            !profile.id.isEmpty && groups[profile.id]?.count == 1 && profile.hasVoiceprint &&
            profile.centroid.count == SpeakerVoiceprintStore.weSpeakerDimension &&
            profile.centroid.allSatisfy(\.isFinite) && !SpeakerVoiceprintStore.normalize(profile.centroid).isEmpty &&
            profile.samples.allSatisfy {
                $0.resolvedModelVersion == SpeakerVoiceprintStore.currentModelVersion &&
                $0.embedding.count == SpeakerVoiceprintStore.weSpeakerDimension && $0.embedding.allSatisfy(\.isFinite)
            }
        }
    }

    func resolve(in profiles: [Profile]) -> Profile? {
        let matching = profiles.filter { $0.id == id }
        guard matching.count == 1, let profile = matching.first, profile.isSelfProfile == isSelf,
              !isSelf || profiles.filter(\.isSelfProfile).count == 1 else { return nil }
        return profile
    }

    /// This is deliberately separate from dictation attribution, where an
    /// inconclusive match is allowed to default to the owner.
    func matches(_ embedding: [Float], against profiles: [Profile], seconds: Double) -> Bool {
        guard seconds >= 0.32, seconds.isFinite, embedding.count == SpeakerVoiceprintStore.weSpeakerDimension,
              embedding.allSatisfy(\.isFinite), let selected = resolve(in: profiles) else { return false }
        let unit = SpeakerVoiceprintStore.normalize(embedding)
        guard !unit.isEmpty else { return false }
        func score(_ profile: Profile) -> Float {
            let center = SpeakerVoiceprintStore.cosine(unit, SpeakerVoiceprintStore.normalize(profile.centroid))
            let best = profile.samples.reduce(center) { value, sample in
                max(value, SpeakerVoiceprintStore.cosine(unit, SpeakerVoiceprintStore.normalize(sample.embedding)))
            }
            // One stray meeting sample cannot override the profile as a whole.
            return min(best, center + 0.08)
        }
        let own = score(selected)
        let threshold = seconds < 1.5 ? SpeakerMatchSensitivity.strict : .balanced
        guard own >= threshold.confidentCosine else { return false }
        return profiles.allSatisfy { $0.id == id || own - score($0) >= 0.10 }
    }
}

/// A short-lived receipt for this take only. Recheck the Voice ID file on the
/// hook queue, including after a slow screen scan. No voice vectors in permits.
struct LylaVoiceProof: Sendable {
    let speaker: LylaSpeaker
    let revision: Date

    static func currentRevision(root: URL = MeetingStore.rootDirectory) -> Date? {
        try? SpeakerVoiceprintStore.fileURL(root: root).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    func allows(_ expected: LylaSpeaker?, root: URL = MeetingStore.rootDirectory) -> Bool {
        expected == speaker && Self.currentRevision(root: root) == revision
    }
}

enum LylaSpeakerResult: Sendable {
    case verified(LylaVoiceProof)
    case tooShort, unavailable, mismatch
}

/// Only runs after a complete text match. No independent microphone, speaker
/// history, model downloads or changes to the user's enrolled profiles.
actor LylaSpeakerVerifier {
    static let shared = LylaSpeakerVerifier()
    private var manager: OfflineDiarizerManager?
    private var eviction: Task<Void, Never>?

    private func unload() { manager = nil }

    private func readyManager() throws -> OfflineDiarizerManager {
        if let manager { return manager }
        // prepareModels() may purge and download on failure. Load only the
        // installed bundles. embedSpans uses FBank and Embedding, never PLDA.
        let root = OfflineDiarizerModels.defaultModelsDirectory().appendingPathComponent("speaker-diarization")
        let config = MLModelConfiguration()
        config.computeUnits = .cpuOnly
        func load(_ file: String) throws -> MLModel {
            try MLModel(contentsOf: root.appendingPathComponent(file), configuration: config)
        }
        typealias Names = ModelNames.OfflineDiarizer
        let models = try OfflineDiarizerModels(
            segmentationModel: load(Names.segmentationFile), fbankModel: load(Names.fbankFile),
            embeddingModel: load(Names.embeddingFile), pldaRhoModel: load(Names.pldaRhoFile),
            pldaPsi: [], compilationDuration: 0)
        let created = OfflineDiarizerManager()
        created.initialize(models: models)
        manager = created
        return created
    }

    /// Count real speech energy, not the pre-roll or the two quiet endpoint blocks.
    static func voiceSpan(_ pcm: [Float]) -> (samples: Range<Int>, seconds: Double)? {
        let frame = 320
        guard (frame...240_000).contains(pcm.count), pcm.allSatisfy(\.isFinite) else { return nil }
        var first: Int?, end = 0, voiced = 0
        for start in stride(from: 0, through: pcm.count - frame, by: frame) {
            let energy = pcm[start..<(start + frame)].reduce(Float(0)) { $0 + $1 * $1 }
            if energy >= 0.006 * 0.006 * Float(frame) {
                if first == nil { first = start }
                end = start + frame
                voiced += frame
            }
        }
        guard let first, voiced >= 5120 else { return nil }
        return (first..<end, Double(voiced) / 16000)
    }

    func embeddings(_ pcm: [Float], spans: [Range<Int>]) async throws -> [[Float]] {
        try Task.checkCancellation()
        // Avoid the known BNNS crash on the macOS 14 CPU path.
        guard #available(macOS 15, *) else { return [] }
        let model = try readyManager()
        eviction?.cancel()
        eviction = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            await self?.unload()
        }
        let times = spans.map { Double($0.lowerBound) / 16000 ..< Double($0.upperBound) / 16000 }
        let result = try await model.embedSpans(audioSource: ArrayAudioSampleSource(samples: pcm), spans: times)
        guard result.count == spans.count else { return [] }
        return result
    }

    func verify(_ speaker: LylaSpeaker, pcm: [Float], root: URL = MeetingStore.rootDirectory) async -> LylaSpeakerResult {
        guard let span = Self.voiceSpan(pcm)?.samples else { return .tooShort }
        // Require independent evidence throughout a long utterance. Don't
        // borrow voiced duration from a different part of the recording.
        let count = (span.count + 38_399) / 38_400 // at most 2.4 seconds each
        var spans = [Range<Int>]()
        var durations = [Double]()
        for i in 0..<count {
            let start = span.lowerBound + i * span.count / count
            let end = span.lowerBound + (i + 1) * span.count / count
            guard let part = Self.voiceSpan(Array(pcm[start..<end])) else { return .tooShort }
            spans.append((start + part.samples.lowerBound)..<(start + part.samples.upperBound))
            durations.append(part.seconds)
        }
        guard let revision = LylaVoiceProof.currentRevision(root: root) else { return .unavailable }
        let profiles = LylaSpeaker.available(in: SpeakerVoiceprintStore.load(root: root))
        guard speaker.resolve(in: profiles) != nil,
              let vectors = try? await embeddings(pcm, spans: spans), vectors.count == count,
              !Task.isCancelled, revision == LylaVoiceProof.currentRevision(root: root) else { return .unavailable }
        guard zip(vectors, durations).allSatisfy({ speaker.matches($0, against: profiles, seconds: $1) })
        else { return .mismatch }
        return .verified(LylaVoiceProof(speaker: speaker, revision: revision))
    }
}
