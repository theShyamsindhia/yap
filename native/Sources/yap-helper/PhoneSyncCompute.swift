import AVFoundation
import Foundation

// Compute offload: a paired iPhone sends its audio (or text) to this Mac's speech models and
// local LLM and gets the transcript back. Nothing an iPhone sends is kept: audio lives in
// memory, a compressed file only for the moment it takes to open it, and `yap.log` hears counts
// and timings, never words.

// MARK: - Wire types (shared with the iPhone's `YapPeerSyncClient`)

enum PhoneSyncComputeRoute {
    static let capabilities = "/v1/compute/capabilities"
    static let transcribe = "/v1/compute/transcribe"
    static let polish = "/v1/compute/polish"
}

/// How `audioBase64` in a transcribe request is encoded.
enum PhoneSyncAudioFormat: String, CaseIterable, Sendable {
    /// AAC in an MPEG-4 file.
    case m4a
    case wav
    /// Raw 16 kHz mono little-endian Int16 samples, no header.
    case pcm16k
}

/// What the app knows about its models right now. Gathered when an iPhone asks, never cached.
struct PhoneSyncComputeStatus: Equatable, Sendable {
    var macModel = PhoneSyncComputeStatus.thisMacModel
    var asrModel = ""
    var asrReady = false
    var formatterReady = false
    var repairReady = false
    var llmModel: String?
    var llmRunning = false
    var llmInstalled = false
    /// "Local AI Polish" is on in this Mac's settings. Off, this Mac polishes for nobody.
    var llmEnabled = false

    /// The chip this Mac runs on ("Apple M4 Max"), which is what tells two Macs apart.
    static let thisMacModel: String = {
        var size = 0
        if sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 1 {
            var buffer = [CChar](repeating: 0, count: size)
            if sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 {
                let name = PhoneSyncText.clean(String(cString: buffer), limit: 64)
                if !name.isEmpty { return name }
            }
        }
        #if arch(arm64)
            return "Apple Silicon Mac"
        #else
            return "Intel Mac"
        #endif
    }()
}

/// `GET /v1/compute/capabilities`, and `compute` in a `/v1/sync` reply.
struct PhoneSyncComputeCapabilities: Codable, Equatable, Sendable {
    /// "Allow iPhone compute offload" is on. Off, the other compute endpoints answer 403.
    var enabled: Bool
    var macName: String
    var macModel: String
    var asrModel: String
    var asrReady: Bool
    /// The neural filler tagger (`YapFormatter-65M`) is installed.
    var formatterReady: Bool
    /// The neural sentence repairer (`YapRepair-22M`) is installed.
    var repairReady: Bool
    /// The local LLM this Mac polishes with, nil when it has none.
    var llmModel: String?
    var llmRunning: Bool
    /// The engine and the model's weights are both on disk, so polishing downloads nothing.
    var llmInstalled: Bool
    var llmEnabled: Bool
    var supportsAudioFormats: [String]
    /// This Mac is dictating, or already working for an iPhone, so a request sent now would
    /// hear `busy`. Left out by a Mac from before it said so.
    var busy: Bool?

    init(enabled: Bool, macName: String, status: PhoneSyncComputeStatus, busy: Bool = false) {
        self.enabled = enabled
        self.macName = macName
        self.busy = busy
        macModel = status.macModel
        asrModel = status.asrModel
        asrReady = status.asrReady
        formatterReady = status.formatterReady
        repairReady = status.repairReady
        llmModel = status.llmModel
        llmRunning = status.llmRunning
        llmInstalled = status.llmInstalled
        llmEnabled = status.llmEnabled
        supportsAudioFormats = PhoneSyncAudioFormat.allCases.map(\.rawValue)
    }

    /// Whether a transcription sent now would be taken.
    var available: Bool { enabled && asrReady && busy != true }

    /// Writes `llmModel` as `null` rather than leaving it out.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(macName, forKey: .macName)
        try c.encode(macModel, forKey: .macModel)
        try c.encode(asrModel, forKey: .asrModel)
        try c.encode(asrReady, forKey: .asrReady)
        try c.encode(formatterReady, forKey: .formatterReady)
        try c.encode(repairReady, forKey: .repairReady)
        try c.encode(llmModel, forKey: .llmModel)
        try c.encode(llmRunning, forKey: .llmRunning)
        try c.encode(llmInstalled, forKey: .llmInstalled)
        try c.encode(llmEnabled, forKey: .llmEnabled)
        try c.encode(supportsAudioFormats, forKey: .supportsAudioFormats)
        try c.encode(busy ?? false, forKey: .busy)
    }
}

/// `POST /v1/compute/transcribe` body. Only `format` and `audioBase64` are required.
struct PhoneSyncTranscribeRequest: Decodable, Equatable, Sendable {
    var requestId: String?
    var format: String
    var sampleRate: Double?
    var audioBase64: String
    var style: String?
    var removeFillers: Bool?
    var cleanRestarts: Bool?
    var smartPunctuation: Bool?
    var autoCapitalization: Bool?
    var enablePolish: Bool?

    var options: PhoneSyncComputeOptions {
        PhoneSyncComputeOptions(
            style: style.flatMap { DictationStyle(rawValue: $0.lowercased()) } ?? .standard,
            formatting: Formatter.Options(
                removeFillers: removeFillers ?? true, cleanRestarts: cleanRestarts ?? true,
                spokenPunctuation: smartPunctuation ?? true, capitalizeSentences: autoCapitalization ?? true),
            enablePolish: enablePolish ?? true)
    }
}

/// `POST /v1/compute/transcribe` reply.
struct PhoneSyncTranscribeResponse: Codable, Equatable, Sendable {
    struct Timings: Codable, Equatable, Sendable {
        /// Base64 and audio decoding, to 16 kHz mono samples.
        var decode: Int
        /// The recognizer, with its vocabulary check.
        var asr: Int
        /// Everything between the recognizer and the LLM: the formatter, the neural filler
        /// tagger and sentence repairer, vocabulary, learned corrections, replacements.
        var neural: Int
        /// The local LLM, waiting for it to warm included. Zero when it was not asked.
        var polish: Int
        /// From the request reaching the engine to the reply being ready.
        var total: Int
    }

    /// The request's `requestId`, when it sent one.
    var requestId: String?
    var rawText: String
    var formattedText: String
    var macName: String
    var asrModel: String
    var llmModel: String?
    var polishApplied: Bool
    var audioSeconds: Double
    var timingsMs: Timings

    /// Writes `llmModel` as `null` rather than leaving it out.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(requestId, forKey: .requestId)
        try c.encode(rawText, forKey: .rawText)
        try c.encode(formattedText, forKey: .formattedText)
        try c.encode(macName, forKey: .macName)
        try c.encode(asrModel, forKey: .asrModel)
        try c.encode(llmModel, forKey: .llmModel)
        try c.encode(polishApplied, forKey: .polishApplied)
        try c.encode(audioSeconds, forKey: .audioSeconds)
        try c.encode(timingsMs, forKey: .timingsMs)
    }
}

/// `POST /v1/compute/polish` body.
struct PhoneSyncPolishRequest: Decodable, Equatable, Sendable {
    var text: String
    var style: String?
}

/// `POST /v1/compute/polish` reply. `polished` false means `formattedText` is the text sent.
struct PhoneSyncPolishResponse: Codable, Equatable, Sendable {
    var formattedText: String
    var polished: Bool
    var macName: String
    var llmModel: String?
    var ms: Int

    /// Writes `llmModel` as `null` rather than leaving it out.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(formattedText, forKey: .formattedText)
        try c.encode(polished, forKey: .polished)
        try c.encode(macName, forKey: .macName)
        try c.encode(llmModel, forKey: .llmModel)
        try c.encode(ms, forKey: .ms)
    }
}

/// What a compute endpoint says when it turns a request down. `code` is for the iPhone to act
/// on (`busy` and `unavailable` mean try another Mac or work on the device), `error` to show.
struct PhoneSyncComputeError: Codable, Equatable, Sendable {
    var error: String
    var code: String
}

extension PhoneSyncHTTPResponse {
    static func computeError(_ status: Int, _ message: String, code: String) -> PhoneSyncHTTPResponse {
        json(status, PhoneSyncComputeError(error: message, code: code))
    }
}

// MARK: - Jobs

/// What an iPhone asked for, once its switches are read.
struct PhoneSyncComputeOptions: Equatable, Sendable {
    var style = DictationStyle.standard
    var formatting = Formatter.Options.all
    var enablePolish = true

    /// The LLM punctuates, capitalizes and removes fillers, so it only runs while the iPhone
    /// wants all three: a polish that undid a switch that is off would be a bug. The same rule
    /// the iPhone applies to its own rewrite.
    var wantsPolish: Bool {
        enablePolish && formatting.removeFillers && formatting.spokenPunctuation && formatting.capitalizeSentences
    }
}

struct PhoneSyncTranscribeJob: Sendable {
    /// 16 kHz mono.
    var samples: [Float]
    var options = PhoneSyncComputeOptions()
    /// Asked before each step that takes the recognizer or the LLM. Throws when the job was
    /// stopped or a dictation has started on this Mac, so the step is never entered.
    var checkpoint: @Sendable () async throws -> Void = {}
}

struct PhoneSyncTranscribeOutput: Equatable, Sendable {
    var rawText: String
    var formattedText: String
    var asrModel: String
    var llmModel: String?
    var polishApplied = false
    var asrMs = 0
    var neuralMs = 0
    var polishMs = 0
}

struct PhoneSyncPolishJob: Equatable, Sendable {
    var text: String
    var style = DictationStyle.standard
}

struct PhoneSyncPolishOutput: Equatable, Sendable {
    var text: String
    var polished = false
    var llmModel: String?
}

/// Why this Mac could not do the work. Either way the iPhone falls back cleanly.
enum PhoneSyncComputeFailure: Error, Equatable {
    /// A dictation on this Mac has the recognizer.
    case busy
    /// The speech model is not loaded, or cannot take a second job.
    case unavailable
}

/// The app's side of compute offload. Until the app supplies the real thing, an engine has no
/// models and says so.
struct PhoneSyncComputeHost {
    /// The speech model is loaded. Cheap: `/v1/ping` asks.
    var isReady: @MainActor () -> Bool = { false }
    var status: () async -> PhoneSyncComputeStatus = { PhoneSyncComputeStatus() }
    /// A dictation is being recorded or transcribed on this Mac right now.
    var isInteractiveDictationActive: @MainActor () -> Bool = { false }
    /// The whole dictation pipeline for one take. Throws `PhoneSyncComputeFailure`, or
    /// `CancellationError` when a dictation on this Mac cut it short.
    var transcribe: (PhoneSyncTranscribeJob) async throws -> PhoneSyncTranscribeOutput = { _ in
        throw PhoneSyncComputeFailure.unavailable
    }
    var polish: (PhoneSyncPolishJob) async throws -> PhoneSyncPolishOutput = { job in
        PhoneSyncPolishOutput(text: job.text)
    }
    /// How long a request waits for this Mac to stop dictating before it is told `busy`.
    var busyWait: TimeInterval = PhoneSyncProtocol.computeBusyWait
    /// Where a compressed file is put for the moment it takes to open it.
    var temporaryDirectory: URL = FileManager.default.temporaryDirectory
}

/// The compute work in flight. There is one slot, shared by transcriptions and polishes: an
/// iPhone's job never runs beside another one, so two of them cannot hold the recognizer and
/// the LLM against a dictation on this Mac. The job in the slot is stopped the moment such a
/// dictation starts.
final class PhoneSyncComputeJobs: @unchecked Sendable {
    enum Kind: Hashable, Sendable {
        case transcribe
        case polish
    }

    private let lock = NSLock()
    private var running: (id: UUID, kind: Kind)?
    private var cancel: (() -> Void)?
    private var stopped = false

    /// Takes the slot, or nil when a job of either kind holds it.
    func begin(_ kind: Kind) -> UUID? {
        lock.lock()
        defer { lock.unlock() }
        guard running == nil else { return nil }
        let id = UUID()
        running = (id, kind)
        cancel = nil
        stopped = false
        return id
    }

    /// How to stop the job. Called at once when the job was already told to stop.
    func attach(_ id: UUID, cancel: @escaping () -> Void) {
        lock.lock()
        let holds = running?.id == id
        let already = holds && stopped
        if holds, !already { self.cancel = cancel }
        lock.unlock()
        if already { cancel() }
    }

    /// Frees the slot. True when the job was stopped for a dictation on this Mac.
    @discardableResult
    func end(_ id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard running?.id == id else { return false }
        let wasStopped = stopped
        running = nil
        cancel = nil
        stopped = false
        return wasStopped
    }

    /// The job was told to stop and has not let go of the slot yet.
    func isStopped(_ id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return running?.id == id && stopped
    }

    /// Stops the job in flight and returns how many jobs that was. The slot stays taken until
    /// the job has really let go of the recognizer and the LLM.
    @discardableResult
    func cancelAll() -> Int {
        lock.lock()
        guard running != nil, !stopped else {
            lock.unlock()
            return 0
        }
        stopped = true
        let stop = cancel
        cancel = nil
        lock.unlock()
        stop?()
        return 1
    }

    /// The kind of job in the slot, nil when it is free.
    var current: Kind? {
        lock.lock()
        defer { lock.unlock() }
        return running?.kind
    }

    var isIdle: Bool { current == nil }
    var isBusy: Bool { current != nil }
}

// MARK: - Audio

/// Turns what an iPhone sent into 16 kHz mono samples.
enum PhoneSyncAudioDecoder {
    enum Failure: Error, Equatable {
        /// Not audio this Mac can read.
        case invalid
        case tooShort
        case tooLong
        /// The temporary file could not be written. This Mac's problem, not the iPhone's.
        case storage
    }

    static let sampleRate = 16_000.0
    static let minSeconds = 0.05
    static let maxSeconds = PhoneSyncProtocol.maxComputeAudioSeconds
    /// The sample rates a file may claim. Outside these it is not a recording of speech, and a
    /// rate of 1 Hz would ask for a gigabyte to hold one block of it at 16 kHz.
    static let sourceSampleRates = 8_000.0...192_000.0
    /// The most frames one block of a conversion holds, on either side of it: 256 KB a channel.
    static let maxChunkFrames: AVAudioFrameCount = 65_536
    /// The most room set aside for samples before any are decoded: a minute. A file's header
    /// says how long it is, and a header can say anything.
    static let maxReservedSamples = 60 * 16_000

    /// How many frames to read and to write in one block of a conversion from `sourceRate` to
    /// 16 kHz. Neither is ever more than `maxChunkFrames`, whatever the rate, so no buffer is
    /// sized by a number that came out of a file.
    static func chunkFrames(sourceRate: Double) -> (input: AVAudioFrameCount, output: AVAudioFrameCount) {
        let slack = 1_024.0
        let ceiling = Double(maxChunkFrames)
        guard sourceRate.isFinite, sourceRate > 0 else { return (1, maxChunkFrames) }
        let ratio = sampleRate / sourceRate
        let input = min(16_384, max(1, ((ceiling - slack) / ratio).rounded(.down)))
        let output = min(ceiling, (input * ratio).rounded(.up) + slack)
        return (AVAudioFrameCount(input), AVAudioFrameCount(output))
    }

    static func decode(
        _ data: Data, format: PhoneSyncAudioFormat, temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) throws -> [Float] {
        switch format {
        case .pcm16k: return try pcm16k(data)
        case .m4a, .wav: return try file(data, pathExtension: format.rawValue, directory: temporaryDirectory)
        }
    }

    private static func check(frames: Int, sampleRate: Double) throws {
        let seconds = Double(frames) / sampleRate
        guard seconds >= minSeconds else { throw Failure.tooShort }
        guard seconds <= maxSeconds else { throw Failure.tooLong }
    }

    /// Raw little-endian Int16 at 16 kHz mono: straight to samples, nothing touches the disk.
    static func pcm16k(_ data: Data) throws -> [Float] {
        guard data.count % 2 == 0 else { throw Failure.invalid }
        let count = data.count / 2
        try check(frames: count, sampleRate: sampleRate)
        var words = [Int16](repeating: 0, count: count)
        _ = words.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return words.map { Float(Int16(littleEndian: $0)) / 32768 }
    }

    /// A compressed or WAV file. `AVAudioFile` reads from a path, so the bytes go into a file
    /// only this user can read, and its name is removed as soon as the file is open: nothing
    /// an iPhone said is left on disk, whichever way this returns and even if Yap is killed
    /// halfway through. `written` is told where the file is while it still has a name (tests).
    static func file(
        _ data: Data, pathExtension: String, directory: URL, written: (URL) -> Void = { _ in }
    ) throws -> [Float] {
        let url = directory.appendingPathComponent("yap-compute-\(UUID().uuidString).\(pathExtension)")
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Failure.storage }
        defer { unlink(url.path) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            try? handle.close()
            throw Failure.storage
        }
        written(url)
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw Failure.invalid
        }
        unlink(url.path)
        return try resample(file)
    }

    /// What the converter's input block shares with the loop around it.
    private final class Feed {
        var ended = false
        var failed = false
    }

    /// Reads `file` to the end as 16 kHz mono, a block at a time.
    static func resample(_ file: AVAudioFile) throws -> [Float] {
        let source = file.processingFormat
        let channels = Int(source.channelCount)
        // Before anything is allocated: the rate decides how big every buffer below is.
        guard sourceSampleRates.contains(source.sampleRate), (1...2).contains(channels), file.length >= 0 else {
            throw Failure.invalid
        }
        // The length is known before anything is decoded, so ten hours is refused at once.
        try check(frames: Int(file.length), sampleRate: source.sampleRate)
        // The rate changes here and the channels are averaged below, so a stereo file is the
        // mean of its two sides and never just the left one.
        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: source.channelCount, interleaved: false),
            let converter = AVAudioConverter(from: source, to: target)
        else { throw Failure.invalid }

        let ratio = sampleRate / source.sampleRate
        let (inputFrames, outputFrames) = chunkFrames(sourceRate: source.sampleRate)
        let limit = Int(maxSeconds * sampleRate) + Int(sampleRate)
        var samples: [Float] = []
        samples.reserveCapacity(min(maxReservedSamples, Int((Double(file.length) * ratio).rounded(.up)) + 1_024))
        let feed = Feed()
        while true {
            // A job stopped for a dictation on this Mac stops decoding too.
            try Task.checkCancellation()
            guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: outputFrames) else {
                throw Failure.invalid
            }
            var problem: NSError?
            let status = converter.convert(to: output, error: &problem) { _, inputStatus in
                guard !feed.ended, let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: inputFrames) else {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                do {
                    try file.read(into: input, frameCount: inputFrames)
                } catch {
                    // Reading past the end throws on some files; anything else is a broken one.
                    feed.failed = file.framePosition < file.length
                    feed.ended = true
                }
                guard !feed.ended, input.frameLength > 0 else {
                    feed.ended = true
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                inputStatus.pointee = .haveData
                return input
            }
            guard status != .error, problem == nil, !feed.failed else { throw Failure.invalid }
            let frames = Int(output.frameLength)
            if frames > 0, let data = output.floatChannelData {
                if channels == 1 {
                    samples.append(contentsOf: UnsafeBufferPointer(start: data[0], count: frames))
                } else {
                    let left = UnsafeBufferPointer(start: data[0], count: frames)
                    let right = UnsafeBufferPointer(start: data[1], count: frames)
                    samples.append(contentsOf: zip(left, right).map { ($0 + $1) / 2 })
                }
            }
            // A file that holds more than its header said is still held to the limit, a block
            // at a time: it is never decoded whole and measured afterwards.
            guard samples.count <= limit else { throw Failure.tooLong }
            if status == .endOfStream || (status == .inputRanDry && feed.ended) || (frames == 0 && feed.ended) { break }
        }
        try check(frames: samples.count, sampleRate: sampleRate)
        return samples
    }
}

// MARK: - The pipeline on this Mac

/// Runs an iPhone's take through what a dictation on this Mac goes through: the warm
/// recognizer with this Mac's vocabulary, the formatter, the neural filler tagger and sentence
/// repairer, learned corrections, the local LLM, then replacements and snippets. The Mac's
/// screen plays no part: it has nothing to do with what was said to an iPhone.
enum PhoneSyncComputePipeline {
    /// What a job needs from the app, read in one turn of the main thread as the job starts.
    struct Context {
        var transcriber: Transcriber
        var config: Config
        var learned: LearnedRules
        var speakerTerms: [String]
        var personalTerms: [String]
    }

    /// The most words one LLM pass is given when a long text is polished a piece at a time.
    static let polishPieceWords = 300
    /// How long polishing a long text may take in all. What is left when it runs out stays as sent.
    static let longPolishBudget: TimeInterval = 20
    /// Where an iPhone's request waits in the local LLM's queue: behind everything this Mac
    /// asks for itself. `low` is the lowest `yap-mlx` knows (its name for `speculative`); a
    /// label it does not know, `background` among them, would count as `normal`.
    static let llmPriority = "low"

    static func milliseconds(since date: Date) -> Int {
        max(0, Int((Date().timeIntervalSince(date) * 1000).rounded()))
    }

    /// What `yap.log` hears about a transcription. It is given numbers and nothing else, so
    /// nothing that was said can be in it.
    static func transcribeLogLine(
        audioSeconds: Double, words: Int, totalMs: Int, decodeMs: Int, asrMs: Int, neuralMs: Int, polishMs: Int
    ) -> String {
        "phone sync: compute transcribe \(String(format: "%.1f", audioSeconds))s audio → \(words) words in "
            + "\(totalMs)ms (decode=\(decodeMs)ms, asr=\(asrMs)ms, neural=\(neuralMs)ms, polish=\(polishMs)ms)"
    }

    /// The same for a polish.
    static func polishLogLine(words: Int, ms: Int, polished: Bool) -> String {
        "phone sync: compute polish \(words) words in \(ms)ms (\(polished ? "polished" : "unchanged"))"
    }

    static func status(model: ModelID?, asrReady: Bool, localPolish: Bool) async -> PhoneSyncComputeStatus {
        let configured = SpeechRewriter.currentBackend
        let active = await SpeechRewriter.shared.activeBackend
        return PhoneSyncComputeStatus(
            asrModel: model?.displayName ?? "", asrReady: asrReady,
            formatterReady: DisfluencyCleaner.shared.isAvailable, repairReady: SentenceRepairer.shared.isAvailable,
            llmModel: (active ?? configured)?.label, llmRunning: active != nil,
            llmInstalled: configured != nil && SpeechRewriter.isModelCachedOnDisk, llmEnabled: localPolish)
    }

    static func transcribe(_ job: PhoneSyncTranscribeJob, context: Context) async throws -> PhoneSyncTranscribeOutput {
        let config = context.config
        let learned = context.learned
        let profile = FileTranscription(
            config: config, arguments: [], extra: [], loadLearned: { learned },
            loadSpeakers: { context.speakerTerms }, loadPersonal: { context.personalTerms })
        let transcriber = context.transcriber

        let asrStarted = Date()
        var plan: VocabularyPlan?
        if !profile.specs.isEmpty, await transcriber.supportsVocabulary {
            plan = await transcriber.prepareVocabulary(
                specs: profile.specs, classBTriggers: profile.learned.classBTriggers)
        }
        try Task.checkCancellation()
        try await job.checkpoint()
        let transcript: Transcriber.Transcript
        do {
            transcript = try await transcriber.transcribeDetached(job.samples, plan: plan, names: profile.names)
        } catch is Transcriber.BusyWithLiveTake {
            throw PhoneSyncComputeFailure.busy
        }
        var output = PhoneSyncTranscribeOutput(
            rawText: transcript.text, formattedText: "", asrModel: transcriber.model.displayName,
            asrMs: milliseconds(since: asrStarted))
        try Task.checkCancellation()
        try await job.checkpoint()

        let neuralStarted = Date()
        let formatted = format(transcript, profile: profile, itn: config.enableITN, options: job.options.formatting)
        var text = formatted.text
        output.neuralMs = milliseconds(since: neuralStarted)
        try Task.checkCancellation()

        if job.options.wantsPolish, config.localPolish, !text.isEmpty {
            try await job.checkpoint()
            let polishStarted = Date()
            let polished = await polish(text, style: job.options.style, hints: formatted.hints)
            output.polishApplied = polished != text
            text = polished
            output.polishMs = milliseconds(since: polishStarted)
            try Task.checkCancellation()
        }
        if config.localPolish { output.llmModel = await llmLabel() }

        // Replacements and snippets go last, as in a dictation on this Mac, so the LLM never
        // sees or rewrites an expansion.
        let replaceStarted = Date()
        output.formattedText = profile.replacements.apply(to: text)
        output.neuralMs += milliseconds(since: replaceStarted)
        return output
    }

    /// The text steps between the recognizer and the LLM.
    static func format(
        _ transcript: Transcriber.Transcript, profile: FileTranscription, itn: Bool, options: Formatter.Options
    ) -> (text: String, hints: [(heard: String, intended: String)]) {
        let processed = Dictation.process(
            from: transcript.text, format: true, screen: profile.vocabulary, inlineCode: false,
            learned: profile.learned, acoustic: transcript.acoustic, itn: itn, options: options)
        return (processed.text, processed.learned.hints.map { (heard: $0.heard, intended: $0.intended) })
    }

    /// The local LLM this Mac would polish with, running or not.
    static func llmLabel() async -> String? {
        if let active = await SpeechRewriter.shared.activeBackend { return active.label }
        return SpeechRewriter.currentBackend?.label
    }

    /// One guarded LLM pass. A cold engine is started and waited for, for at most `wait`
    /// seconds; it keeps warming after that, so the next request finds it ready. The text comes
    /// back unchanged when there is no engine, when its weights would have to be downloaded,
    /// or when the edit fails the rewriter's checks.
    static func polish(
        _ text: String, style: DictationStyle, hints: [(heard: String, intended: String)] = [],
        wait: TimeInterval = PhoneSyncProtocol.computePolishWait
    ) async -> String {
        guard !Task.isCancelled, SpeechRewriter.isEngineAvailable, SpeechRewriter.isModelCachedOnDisk else {
            return text
        }
        let started = Date()
        guard await SpeechRewriter.shared.ensureReady(maxWaitSeconds: wait), !Task.isCancelled else { return text }
        let left = max(1.5, wait - Date().timeIntervalSince(started))
        return await DictationRewriter.polish(
            text, style: style, hints: hints, timeoutSeconds: left, priority: llmPriority,
            logsRejectedWords: false)
    }

    /// `POST /v1/compute/polish`: the same guarded pass over text an iPhone already has, a
    /// piece at a time when it is longer than one pass takes.
    static func polish(_ job: PhoneSyncPolishJob, localPolish: Bool) async -> PhoneSyncPolishOutput {
        guard localPolish else { return PhoneSyncPolishOutput(text: job.text) }
        let result = await polishLong(job.text, budget: longPolishBudget) { piece in
            await polish(piece, style: job.style)
        }
        return PhoneSyncPolishOutput(text: result.text, polished: result.changed, llmModel: await llmLabel())
    }

    /// Polishes text of any length: line by line, and a long line a few sentences at a time,
    /// so line breaks stay where they were. Stops asking when `budget` runs out or the task is
    /// cancelled; what was not reached stays as it was sent.
    static func polishLong(
        _ text: String, budget: TimeInterval, pieceWords: Int = polishPieceWords,
        polish: (String) async -> String
    ) async -> (text: String, changed: Bool) {
        let deadline = Date().addingTimeInterval(budget)
        var changed = false
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            guard line.contains(where: { !$0.isWhitespace }) else {
                lines.append(line)
                continue
            }
            var done: [String] = []
            for piece in pieces(of: line, limit: pieceWords) {
                guard Date() < deadline, !Task.isCancelled else {
                    done.append(piece)
                    continue
                }
                let polished = await polish(piece)
                if polished != piece { changed = true }
                done.append(polished)
            }
            lines.append(done.joined(separator: " "))
        }
        return (lines.joined(separator: "\n"), changed)
    }

    /// `line` whole when it is short enough, otherwise cut after the last sentence that ends
    /// within every `limit` words (or at `limit` words, when a sentence runs longer than that).
    static func pieces(of line: String, limit: Int) -> [String] {
        let words = line.split(whereSeparator: \.isWhitespace)
        guard limit > 0, words.count > limit else { return [line] }
        var pieces: [String] = []
        var start = 0
        while words.count - start > limit {
            let window = words[start..<(start + limit)]
            let sentenceEnd = window.lastIndex { word in word.last.map { ".!?…".contains($0) } ?? false }
            let cut = sentenceEnd.map { $0 + 1 } ?? (start + limit)
            pieces.append(words[start..<cut].joined(separator: " "))
            start = cut
        }
        if start < words.count { pieces.append(words[start...].joined(separator: " ")) }
        return pieces
    }
}
