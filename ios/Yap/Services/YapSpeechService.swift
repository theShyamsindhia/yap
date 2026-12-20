import Foundation
import AVFoundation
import CoreML
import Speech
import FluidAudio
import UIKit
import YapCore
import os

/// Status of the local Parakeet Core ML model managed by FluidAudio 0.18.7.
enum ParakeetModelStatus: Equatable {
    case notDownloaded
    case downloading(progress: Double, message: String)
    case ready
    case failed(String)

    var label: String {
        switch self {
        case .notDownloaded:
            return "Not downloaded"
        case .downloading(let progress, let message):
            let pct = Int(max(0, min(100, progress * 100)))
            return "\(message) (\(pct)%)"
        case .ready:
            return "On this iPhone"
        case .failed(let reason):
            return reason
        }
    }

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

/// On-device Parakeet ASR actor backed by FluidAudio 0.18.7.
///
/// The model can be loaded twice: for the Neural Engine, which is what dictation normally
/// runs on, and for the CPU, which is slower but which iOS lets run while Yap is in the
/// background. Each has two managers sharing one set of weights, one for the live
/// transcript and one for the final transcription, so the final never waits behind a live
/// one that is still decoding.
actor ParakeetLocalEngine {
    enum Units: String {
        case neuralEngine = "ane"
        case cpu
    }

    enum Purpose {
        case final
        case partial
    }

    private struct Loaded {
        var models: AsrModels
        var final: AsrManager
        var partial: AsrManager
    }

    enum EngineError: Error {
        /// The CPU fallback never downloads: it only exists once Parakeet is on this iPhone.
        case notDownloaded
    }

    private static let minimumSamples = 16_000
    private var loaded: [Units: Loaded] = [:]
    private var loading: [Units: Task<Loaded, Error>] = [:]

    func isModelCached() -> Bool {
        AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .v3), version: .v3)
    }

    func isLoaded(_ units: Units) -> Bool {
        loaded[units] != nil
    }

    func prepare(
        _ units: Units = .neuralEngine,
        progress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws {
        if loaded[units] != nil { return }
        if let underway = loading[units] {
            _ = try await underway.value
            return
        }
        if units == .cpu, !isModelCached() {
            throw EngineError.notDownloaded
        }
        let task = Task { try await Self.load(units, progress: progress) }
        loading[units] = task
        do {
            let value = try await task.value
            loading[units] = nil
            loaded[units] = value
        } catch {
            loading[units] = nil
            throw error
        }
    }

    private static func load(
        _ units: Units,
        progress: (@Sendable (Double, String) -> Void)?
    ) async throws -> Loaded {
        let handler: ProgressHandler = { update in
            let message: String
            switch update.phase {
            case .listing: message = "Preparing Parakeet"
            case .downloading: message = "Downloading Parakeet"
            case .compiling: message = "Optimizing for Neural Engine"
            }
            progress?(update.fractionCompleted, message)
        }

        let models: AsrModels
        switch units {
        case .neuralEngine:
            models = try await AsrModels.downloadAndLoad(
                version: .v3,
                encoderComputeUnits: .cpuAndNeuralEngine,
                progressHandler: handler
            )
        case .cpu:
            let configuration = AsrModels.defaultConfiguration()
            configuration.computeUnits = .cpuOnly
            models = try await AsrModels.loadFromCache(
                configuration: configuration,
                version: .v3,
                encoderComputeUnits: .cpuOnly
            )
        }
        return Loaded(
            models: models,
            final: try await makeManager(models),
            partial: try await makeManager(models)
        )
    }

    private static func makeManager(_ models: AsrModels) async throws -> AsrManager {
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        return manager
    }

    /// Lets go of the loaded models, so their files can be deleted. With `units`, only that
    /// copy: the CPU one is dropped again when memory is short.
    func unload(_ units: Units? = nil) {
        if let units {
            loaded[units] = nil
        } else {
            loaded.removeAll()
        }
    }

    /// A prediction iOS has suspended keeps its manager busy until Yap comes forward again.
    /// New managers over the same weights are free straight away.
    func replaceManagers(_ units: Units) async {
        guard let current = loaded[units] else { return }
        guard let final = try? await Self.makeManager(current.models),
              let partial = try? await Self.makeManager(current.models) else { return }
        loaded[units] = Loaded(models: current.models, final: final, partial: partial)
    }

    func transcribe(
        samples: [Float],
        units: Units = .neuralEngine,
        purpose: Purpose = .final
    ) async throws -> String {
        try await prepare(units)
        guard let set = loaded[units] else { return "" }
        let manager = purpose == .final ? set.final : set.partial

        var padded = samples
        if padded.count < Self.minimumSamples {
            padded.append(contentsOf: [Float](repeating: 0, count: Self.minimumSamples - padded.count))
        }

        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(padded, decoderState: &state)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// FluidAudio's Silero voice activity model, pinned to the CPU so it runs the same in the
/// foreground and in the background. It says whether a 256 ms chunk of audio has a voice
/// in it, which a level meter cannot: a fan is loud and a quiet speaker is not.
actor YapVoiceActivityModel {
    private var manager: VadManager?
    private var loading: Task<VadManager?, Never>?

    /// Where FluidAudio keeps the model once it has been fetched.
    private static var modelURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("FluidAudio", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
            .appendingPathComponent(Repo.vad.folderName, isDirectory: true)
            .appendingPathComponent(ModelNames.VAD.sileroVadFile, isDirectory: true)
    }

    static var isCached: Bool {
        guard let modelURL else { return false }
        return FileManager.default.fileExists(atPath: modelURL.path)
    }

    /// Loads the model. With `allowDownload` it is fetched first if it is not on this
    /// iPhone (about 2 MB); without, a missing model simply means there is none yet.
    @discardableResult
    func prepare(allowDownload: Bool) async -> Bool {
        if manager != nil { return true }
        guard allowDownload || Self.isCached else { return false }
        if let underway = loading {
            return await underway.value != nil
        }
        let task = Task<VadManager?, Never> {
            let config = VadConfig(
                defaultThreshold: YapSpeechActivityTracker.speechProbability,
                computeUnits: .cpuOnly
            )
            do {
                return try await VadManager(config: config)
            } catch {
                yapLog(.audio, "vad.load_failed", ["code": YapDiagnosticLog.code(for: error)])
                return nil
            }
        }
        loading = task
        let value = await task.value
        loading = nil
        if let value, manager == nil {
            manager = value
            yapLog(.audio, "vad.ready")
        }
        return manager != nil
    }

    func makeState() async -> VadStreamState? {
        await manager?.makeStreamState()
    }

    /// The probability that `chunk` (4096 samples at 16 kHz) has a voice in it.
    func score(_ chunk: [Float], state: VadStreamState) async -> (probability: Float, state: VadStreamState)? {
        guard let manager, let result = try? await manager.processStreamingChunk(chunk, state: state) else {
            return nil
        }
        return (result.probability, result.state)
    }
}

/// State shared with the audio render thread. While `mode` is `.idle` every buffer is
/// dropped untouched: nothing is stored, measured or recognized.
///
/// While a dictation runs, every buffer is resampled to 16 kHz and kept until the dictation
/// ends, whichever recognizer is listening. That is what lets the audio be transcribed a
/// second time when the first recognizer has nothing to say, and what lets a capture carry
/// on across a change of audio route: the converter is swapped, the samples stay.
private final class YapCaptureBox: @unchecked Sendable {
    enum Mode {
        case idle
        case parakeet
        case apple
    }

    struct Snapshot {
        var level: Double
        var heardSpeech: Bool
        /// Seconds of audio since speech was last detected.
        var silence: TimeInterval
        var sampleCount: Int
        /// Seconds of audio captured so far.
        var elapsed: TimeInterval
        var isPaused: Bool
    }

    static let sampleRate = 16_000.0

    private let lock = NSLock()
    private var mode: Mode = .idle
    private var samples: [Float] = []
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private var inputSampleRate: Double = 48_000
    private var level: Double = 0
    private var tracker = YapSpeechActivityTracker()
    /// The voice activity model is scoring this capture, so levels are no longer consulted.
    private var usesModel = false
    /// Pause was pressed: buffers are dropped until Resume, and the samples so far stay.
    private var isPaused = false
    /// Counts captures, so work started for one never touches the next.
    private var generation = 0

    /// Called before the tap is installed, so the converter matches the hardware format.
    /// Called again when the route changes mid-capture: what was captured so far is kept.
    func configure(inputFormat: AVAudioFormat) -> Bool {
        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.sampleRate,
            channels: 1,
            interleaved: false
        ), let converter = AVAudioConverter(from: inputFormat, to: target) else {
            return false
        }
        lock.lock()
        self.converter = converter
        self.targetFormat = target
        self.inputSampleRate = max(1, inputFormat.sampleRate)
        lock.unlock()
        return true
    }

    @discardableResult
    func begin(mode: Mode, request: SFSpeechAudioBufferRecognitionRequest? = nil) -> Int {
        lock.lock()
        defer { lock.unlock() }
        self.mode = mode
        self.request = request
        samples.removeAll(keepingCapacity: true)
        level = 0
        tracker = YapSpeechActivityTracker()
        usesModel = false
        isPaused = false
        generation += 1
        return generation
    }

    /// Stops adding to the recording, or carries on with it. Nothing captured so far is
    /// lost, and what comes after a pause is appended to what came before.
    func setPaused(_ paused: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard mode != .idle, isPaused != paused else { return }
        isPaused = paused
        level = 0
        if !paused {
            tracker.noteResumed(at: Double(samples.count) / Self.sampleRate)
        }
    }

    /// Stops collecting and returns everything that was captured.
    @discardableResult
    func end() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        mode = .idle
        request = nil
        level = 0
        usesModel = false
        isPaused = false
        generation += 1
        let captured = samples
        samples.removeAll()
        return captured
    }

    var currentMode: Mode {
        lock.lock()
        defer { lock.unlock() }
        return mode
    }

    func isCurrent(_ generation: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return self.generation == generation && mode != .idle
    }

    func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        let elapsed = Double(samples.count) / Self.sampleRate
        return Snapshot(
            level: level,
            heardSpeech: tracker.heardSpeech,
            silence: tracker.silence(at: elapsed),
            sampleCount: samples.count,
            elapsed: elapsed,
            isPaused: isPaused
        )
    }

    /// Everything captured from `start` on, for the live transcript.
    func samples(from start: Int) -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        guard start < samples.count else { return [] }
        return Array(samples[max(0, start)...])
    }

    /// Exactly `count` samples from `start`, or `nil` while that much has not come in yet.
    func chunk(from start: Int, count: Int, generation: Int) -> [Float]? {
        lock.lock()
        defer { lock.unlock() }
        guard self.generation == generation, start >= 0, start + count <= samples.count else { return nil }
        return Array(samples[start..<(start + count)])
    }

    var sampleCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return samples.count
    }

    /// The voice activity model takes over from the level meter, or hands back to it.
    func setUsesModel(_ uses: Bool, generation: Int) {
        lock.lock()
        if self.generation == generation {
            usesModel = uses
        }
        lock.unlock()
    }

    func ingest(vadProbability: Float, endSample: Int, generation: Int) {
        lock.lock()
        if self.generation == generation {
            tracker.ingest(vadProbability: vadProbability, frameEnd: Double(endSample) / Self.sampleRate)
        }
        lock.unlock()
    }

    /// The live transcript got longer: proof that somebody is talking.
    func notePartialTextGrew() {
        lock.lock()
        tracker.notePartialTextGrew(at: Double(samples.count) / Self.sampleRate)
        lock.unlock()
    }

    /// Runs on the audio thread.
    func process(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let mode = self.mode
        let request = self.request
        let converter = self.converter
        let targetFormat = self.targetFormat
        let ratio = Self.sampleRate / inputSampleRate
        let generation = self.generation
        let isPaused = self.isPaused
        lock.unlock()

        // Paused audio is dropped here, before anything is measured or converted.
        guard mode != .idle, !isPaused else { return }

        var rms: Double = 0
        if let channel = buffer.floatChannelData?[0] {
            let count = Int(buffer.frameLength)
            if count > 0 {
                var sum: Double = 0
                for i in 0..<count {
                    let value = Double(channel[i])
                    sum += value * value
                }
                rms = (sum / Double(count)).squareRoot()
            }
        }

        guard let converter, let targetFormat else { return }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }
        var error: NSError?
        var consumed = false
        converter.convert(to: output, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        var converted: [Float] = []
        if let data = output.floatChannelData?[0] {
            converted = Array(UnsafeBufferPointer(start: data, count: Int(output.frameLength)))
        }
        // Apple's recognizer gets the 16 kHz audio too. Its format then never changes,
        // whatever the route does underneath.
        if mode == .apple, output.frameLength > 0 {
            request?.append(output)
        }

        lock.lock()
        // The dictation may have ended, or been paused, while this buffer was being converted.
        if self.generation == generation, self.mode == mode, !self.isPaused {
            if !converted.isEmpty {
                samples.append(contentsOf: converted)
            }
            level = min(1.0, max(0.05, rms * 6.0))
            if !usesModel {
                tracker.ingest(
                    rms: rms,
                    duration: Double(converted.count) / Self.sampleRate,
                    frameEnd: Double(samples.count) / Self.sampleRate
                )
            }
        }
        lock.unlock()
    }
}

/// Why Ambient Listening or a meeting recording could not start taking in audio.
enum YapAmbientCaptureFailure: Equatable {
    case microphoneDenied
    /// Parakeet is not downloaded and Apple's on-device recognizer is not allowed or not available.
    case noRecognizer
    case microphoneUnavailable

    var message: String {
        switch self {
        case .microphoneDenied:
            return "Microphone access is off. Turn it on in Settings → Yap."
        case .noRecognizer:
            return "Download Parakeet in Settings, or allow Speech Recognition, so Yap can transcribe on this iPhone."
        case .microphoneUnavailable:
            return "The microphone isn't available right now."
        }
    }
}

/// On-device dictation (FluidAudio Parakeet, or Apple's on-device recognizer), the warm
/// microphone engine behind the keyboard voice bridge, and the continuous capture behind
/// Ambient Listening and meeting recordings.
///
/// iOS refuses to *start* a mixable recording from the background, so a keyboard in another
/// app can only get audio from Yap if Yap's audio engine is already running. While the bridge
/// is kept warm the engine stays up (iOS shows the microphone indicator) and every buffer is
/// thrown away until a dictation begins.
@MainActor
final class YapSpeechService: NSObject, ObservableObject {
    @Published var parakeetStatus: ParakeetModelStatus = .notDownloaded
    @Published var isSpeakingCatchUp: Bool = false
    /// The audio engine is running and ready to capture immediately.
    @Published private(set) var isEngineHot: Bool = false

    /// Called when iOS takes the engine away (a call, another app recording, a media-services reset).
    var onEngineLost: (() -> Void)?

    /// Keep the engine running between dictations. Set by the voice bridge.
    private(set) var keepsEngineWarm = false

    /// Ambient Listening or a meeting recording is taking in the microphone.
    @Published private(set) var isAmbientCapturing = false

    private struct ActiveDictation {
        let id = UUID()
        var engine: YapSpeechEngine
        var onPartial: @MainActor (String, Double) -> Void
        var onComplete: @MainActor (String, YapSpeechEngine) -> Void
        var onError: @MainActor (String) -> Void
        var onCaptureStarted: (@MainActor () -> Void)?
        var onFinishing: (@MainActor () -> Void)?
        var onCountdown: (@MainActor (Int?) -> Void)?
        var autoStopAfterSilence: TimeInterval?
        var giveUpIfSilentFor: TimeInterval?
        /// Live words while the user talks. Off for a dictation nobody is watching: it
        /// only records, and is transcribed once, when it is stopped.
        var livePartials = true
        /// When Pause was pressed; `nil` while the dictation is recording.
        var pausedAt: Date?
        /// The pauses that are over, added up.
        var pausedTotal: TimeInterval = 0
        var levelTicks = 0
        var startedAt = Date()
        var latestText = ""
        var simulatedLevel: Double = 0.3
        var simulatedRaw: String?
        var isStopping = false
        /// What "Finishing in 3…" last said, so it is only reported when it changes.
        var countdown: Int?
        /// Apple's recognizer has given its last answer, or given up.
        var recognizerFinished = false
        /// It did so during a pause, with the dictation still open. What it heard is only
        /// the part before the pause, so the whole recording is read again at the end.
        var recognizerEndedEarly = false
    }

    /// Longest single dictation; keeps a forgotten hands-free session from running for hours.
    private static let maximumDuration: TimeInterval = 10 * 60

    /// The least memory that has to be free before Parakeet is loaded a second time, for
    /// the CPU. Short of it, Apple's recognizer is the fallback instead.
    private static let cpuFallbackHeadroom: UInt64 = 900 * 1024 * 1024
    /// The CPU copy is dropped again this long after it was last needed.
    private static let cpuFallbackIdleTime: TimeInterval = 180

    private let parakeetEngine = ParakeetLocalEngine()
    private let voiceActivity = YapVoiceActivityModel()
    private let synthesizer = AVSpeechSynthesizer()
    /// Replaced by a new one every time the engine is started from cold: an engine that
    /// was stopped, interrupted or suspended does not reliably start again.
    private var audioEngine = AVAudioEngine()
    private var engineHasRun = false
    private let box = YapCaptureBox()
    private let ambientBox = YapAmbientCaptureBox()
    private var ambientTask: Task<Void, Never>?
    private var tapInstalled = false
    private var vadTask: Task<Void, Never>?
    private var cpuFallbackRelease: Task<Void, Never>?

    private var active: ActiveDictation?
    private var levelTimer: Timer?
    private var partialTask: Task<Void, Never>?
    private var demoTask: Task<Void, Never>?
    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var demoCounter: Int = 0

    private let simulatorPhrases: [(raw: String, partials: [String])] = [
        (
            raw: "um let's ship the fluid audio keyboard build at 3 pm wait no 4 pm today",
            partials: [
                "um let's ship",
                "um let's ship the fluid audio keyboard",
                "um let's ship the fluid audio keyboard build at 3 pm",
                "um let's ship the fluid audio keyboard build at 3 pm wait no 4 pm today"
            ]
        ),
        (
            raw: "uh quick update, you know, Parakeet is running locally and the Quick Catch-Up strip feels super fast",
            partials: [
                "uh quick update",
                "uh quick update, you know, Parakeet is running locally",
                "uh quick update, you know, Parakeet is running locally and the Quick Catch-Up strip feels super fast"
            ]
        ),
        (
            raw: "can i test tail scale sync with mac studio scratch that can i verify the 10 minute catch up in the keyboard",
            partials: [
                "can i test tail scale sync",
                "can i test tail scale sync with mac studio scratch that",
                "can i test tail scale sync with mac studio scratch that can i verify the 10 minute catch up in the keyboard"
            ]
        )
    ]

    override init() {
        super.init()
        synthesizer.delegate = self
        observeAudioSystem()
        Task {
            await refreshParakeetStatus()
            // Someone who already has Parakeet gets the small voice activity model too,
            // quietly. Until it is there, dictation uses the level-based detector.
            if parakeetStatus.isReady, !YapVoiceActivityModel.isCached {
                await voiceActivity.prepare(allowDownload: true)
            }
        }
    }

    var isDictating: Bool {
        active != nil
    }

    var isRunningOnSimulator: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    // MARK: - Parakeet Model

    func refreshParakeetStatus() async {
        let cached = await parakeetEngine.isModelCached()
        parakeetStatus = cached ? .ready : .notDownloaded
    }

    /// Downloads Parakeet if needed and loads it. Returns `false` when it failed or the
    /// surrounding task was cancelled; a cancelled download can be resumed later.
    @discardableResult
    func warmUpParakeet(onProgress: (@MainActor (Double, String) -> Void)? = nil) async -> Bool {
        parakeetStatus = .downloading(progress: 0.02, message: "Preparing Parakeet")
        do {
            try await parakeetEngine.prepare { [weak self] progress, message in
                Task { @MainActor [weak self] in
                    // Ignore a callback that arrives after the download finished or was cancelled.
                    guard let self, case .downloading = self.parakeetStatus else { return }
                    self.parakeetStatus = .downloading(progress: progress, message: message)
                    onProgress?(progress, message)
                }
            }
            try Task.checkCancellation()
            parakeetStatus = .ready
            yapLog(.audio, "parakeet.ready")
            // The voice activity model rides along with the download. Not waited for.
            Task { [voiceActivity] in
                await voiceActivity.prepare(allowDownload: true)
            }
            return true
        } catch {
            if Task.isCancelled || error is CancellationError {
                yapLog(.audio, "parakeet.cancelled")
                await parakeetEngine.unload()
                await refreshParakeetStatus()
            } else {
                yapLog(.audio, "parakeet.failed", ["code": YapDiagnosticLog.code(for: error)])
                parakeetStatus = .failed("Couldn't download Parakeet")
            }
            return false
        }
    }

    /// Unloads Parakeet before its cached weights are deleted.
    func releaseParakeet() async {
        await parakeetEngine.unload()
        parakeetStatus = .notDownloaded
    }

    // MARK: - Permissions

    private func requestMicrophoneAccess() async -> Bool {
        if isRunningOnSimulator { return true }
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return true
        case .denied:
            return false
        case .undetermined:
            return await AVAudioApplication.requestRecordPermission()
        @unknown default:
            return false
        }
    }

    private nonisolated static func requestSpeechAuthorization() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        default:
            return false
        }
    }

    // MARK: - Audio Session & Warm Engine

    /// `.default` mode, not `.measurement`: measurement switches off automatic gain, which
    /// crushed quiet speech, and it rules out high-quality Bluetooth input, which left
    /// AirPods on the narrowband phone-call microphone.
    private func configureSession() throws {
        let session = AVAudioSession.sharedInstance()
        let options: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers]
        var isConfigured = false
        if #available(iOS 26.0, *) {
            // AirPods record in full bandwidth where they can; HFP stays as the fallback.
            do {
                try session.setCategory(
                    .playAndRecord,
                    mode: .default,
                    options: options.union(.bluetoothHighQualityRecording)
                )
                isConfigured = true
            } catch {
                yapLog(.audio, "session.hq_bluetooth_refused", ["code": YapDiagnosticLog.code(for: error)])
            }
        }
        if !isConfigured {
            try session.setCategory(.playAndRecord, mode: .default, options: options)
        }
        // Without this iOS mutes haptics for as long as the microphone is open.
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try session.setActive(true, options: [])
    }

    private nonisolated static func makeTap(
        for box: YapCaptureBox,
        ambient: YapAmbientCaptureBox
    ) -> AVAudioNodeTapBlock {
        { buffer, _ in
            box.process(buffer)
            ambient.process(buffer)
        }
    }

    private enum EngineError: LocalizedError {
        case noInput
        case converter

        var errorDescription: String? {
            switch self {
            case .noInput: return "No microphone is available right now."
            case .converter: return "Could not prepare 16 kHz audio capture."
            }
        }
    }

    /// "MicrophoneBuiltIn>Speaker": the kinds of port in use, never a device's name.
    private static var routeDescription: String {
        let route = AVAudioSession.sharedInstance().currentRoute
        let inputs = route.inputs.map(\.portType.rawValue).joined(separator: "+")
        let outputs = route.outputs.map(\.portType.rawValue).joined(separator: "+")
        return "\(inputs.isEmpty ? "none" : inputs)>\(outputs.isEmpty ? "none" : outputs)"
    }

    private static var appStateDescription: String {
        switch UIApplication.shared.applicationState {
        case .active: return "active"
        case .inactive: return "inactive"
        case .background: return "background"
        @unknown default: return "unknown"
        }
    }

    private var isInBackground: Bool {
        UIApplication.shared.applicationState == .background
    }

    /// Throws away the current engine and makes a new one.
    private func replaceEngine() {
        if tapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine = AVAudioEngine()
        engineHasRun = false
    }

    /// One attempt at getting the engine running with the tap in place.
    private func startEngineOnce() throws {
        let startedAt = Date()
        try configureSession()

        // Never start an engine that has run before: after a teardown, an interruption or
        // a suspension it can fail, or start and deliver nothing.
        if engineHasRun || tapInstalled {
            replaceEngine()
        }

        let input = audioEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw EngineError.noInput
        }
        // Mid-capture this swaps the converters and keeps what was captured so far.
        guard box.configure(inputFormat: format), ambientBox.configure(inputFormat: format) else {
            throw EngineError.converter
        }
        input.installTap(
            onBus: 0,
            bufferSize: 1024,
            format: format,
            block: Self.makeTap(for: box, ambient: ambientBox)
        )
        tapInstalled = true

        audioEngine.prepare()
        engineHasRun = true
        try audioEngine.start()
        isEngineHot = true
        yapLog(.audio, "engine.started", [
            "ms": Int(Date().timeIntervalSince(startedAt) * 1000),
            "rate": Int(format.sampleRate),
            "channels": Int(format.channelCount),
            "route": Self.routeDescription
        ])
    }

    /// Takes down what a failed start left behind, so the next attempt begins clean.
    /// Returns the error from deactivating the session, if there was one.
    private func tearDownFailedStart() -> String? {
        replaceEngine()
        isEngineHot = false
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            return nil
        } catch {
            return YapDiagnosticLog.code(for: error)
        }
    }

    /// What went wrong and in what circumstances: codes and port kinds, nothing private.
    private func logStartFailure(_ error: Error, attempt: Int, deactivateError: String?) {
        let nsError = error as NSError
        yapLog(.audio, "engine.start_failed", [
            "attempt": attempt,
            "domain": nsError.domain,
            "code": nsError.code,
            "route": Self.routeDescription,
            "app_state": Self.appStateDescription,
            "other_audio": AVAudioSession.sharedInstance().isOtherAudioPlaying,
            "deactivate_err": deactivateError
        ])
    }

    /// Gets the engine running, trying up to three times. Between attempts the audio
    /// session is cycled and a new engine is built: the first start after another app let
    /// go of the microphone, or from the background, often fails once and then works.
    private func ensureEngineRunning() async throws {
        if isRunningOnSimulator {
            isEngineHot = true
            return
        }
        if audioEngine.isRunning, tapInstalled {
            isEngineHot = true
            return
        }

        var lastError: Error = EngineError.noInput
        for attempt in 1...YapEngineStartLadder.attempts {
            let delay = YapEngineStartLadder.delay(beforeAttempt: attempt)
            if delay > 0 {
                try? await Task.sleep(for: .milliseconds(Int(delay * 1000)))
                // Something else may have started it while this waited.
                if audioEngine.isRunning, tapInstalled {
                    isEngineHot = true
                    return
                }
            }
            do {
                try startEngineOnce()
                if attempt > 1 {
                    yapLog(.audio, "engine.recovered", ["attempt": attempt])
                }
                return
            } catch {
                lastError = error
                let deactivateError = tearDownFailedStart()
                logStartFailure(error, attempt: attempt, deactivateError: deactivateError)
            }
        }
        yapLog(.audio, "engine.start_gave_up", ["attempts": YapEngineStartLadder.attempts])
        throw lastError
    }

    private func stopEngine() {
        if isRunningOnSimulator {
            isEngineHot = false
            return
        }
        if tapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        if audioEngine.isRunning {
            audioEngine.stop()
            yapLog(.audio, "engine.stopped")
        }
        isEngineHot = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func releaseEngineIfIdle() {
        guard !keepsEngineWarm, !isAmbientCapturing, active == nil else { return }
        stopEngine()
    }

    /// Starts the engine and keeps it running between dictations. Must be called while Yap is
    /// in the foreground. Returns `false` when the microphone is unavailable or not allowed.
    @discardableResult
    func beginKeepingWarm() async -> Bool {
        guard await requestMicrophoneAccess() else {
            yapLog(.audio, "microphone.denied", ["for": "bridge"])
            return false
        }
        keepsEngineWarm = true
        do {
            try await ensureEngineRunning()
            return true
        } catch {
            keepsEngineWarm = false
            return false
        }
    }

    /// Tries to bring a lost engine back, for example when Yap returns to the foreground.
    /// One attempt, made at once: the callers cannot wait.
    @discardableResult
    func reviveEngineIfNeeded() -> Bool {
        guard keepsEngineWarm || isAmbientCapturing else { return false }
        if isRunningOnSimulator || (audioEngine.isRunning && tapInstalled) {
            isEngineHot = true
            return true
        }
        do {
            try startEngineOnce()
            return true
        } catch {
            logStartFailure(error, attempt: 1, deactivateError: tearDownFailedStart())
            return false
        }
    }

    func stopKeepingWarm() {
        keepsEngineWarm = false
        releaseEngineIfIdle()
    }

    private func observeAudioSystem() {
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(handleInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )
        // For any engine: the one in use is replaced from time to time.
        center.addObserver(
            self,
            selector: #selector(handleEngineConfigurationChange(_:)),
            name: .AVAudioEngineConfigurationChange,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleMemoryWarning(_:)),
            name: UIApplication.didReceiveMemoryWarningNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleMediaServicesReset(_:)),
            name: AVAudioSession.mediaServicesWereResetNotification,
            object: nil
        )
    }

    @objc private nonisolated func handleInterruption(_ notification: Notification) {
        let info = notification.userInfo
        let rawType = info?[AVAudioSessionInterruptionTypeKey] as? UInt
        let rawOptions = info?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        Task { @MainActor in
            guard let rawType, let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
            switch type {
            case .began:
                yapLog(.audio, "interruption.began", ["engine_hot": self.isEngineHot])
                self.engineWasLost()
            case .ended:
                let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
                let revived = options.contains(.shouldResume) ? self.reviveEngineIfNeeded() : false
                yapLog(.audio, "interruption.ended", [
                    "should_resume": options.contains(.shouldResume),
                    "revived": revived
                ])
            @unknown default:
                break
            }
        }
    }

    @objc private nonisolated func handleEngineConfigurationChange(_ notification: Notification) {
        let source = (notification.object as? AVAudioEngine).map(ObjectIdentifier.init)
        Task { @MainActor in
            // The route changed (AirPods, CarPlay…): the engine stopped and its format may differ.
            guard source == nil || source == ObjectIdentifier(self.audioEngine) else { return }
            guard self.keepsEngineWarm || self.isAmbientCapturing || self.active != nil else { return }
            guard !self.audioEngine.isRunning else { return }
            let dictating = self.active != nil
            yapLog(.audio, "route.changed", ["dictating": dictating, "route": Self.routeDescription])
            do {
                // A new engine on the new route. A dictation in progress carries on into
                // the same buffer: connecting AirPods no longer ends it.
                try await self.ensureEngineRunning()
                if dictating {
                    yapLog(.audio, "route.capture_continued", ["samples": self.box.sampleCount])
                }
            } catch {
                if self.active != nil {
                    self.stopDictation(reason: .route)
                }
                self.engineWasLost()
            }
        }
    }

    @objc private nonisolated func handleMediaServicesReset(_ notification: Notification) {
        Task { @MainActor in
            yapLog(.audio, "media_services.reset")
            self.tapInstalled = false
            self.engineHasRun = true
            self.engineWasLost()
        }
    }

    @objc private nonisolated func handleMemoryWarning(_ notification: Notification) {
        Task { @MainActor in
            // The second copy of Parakeet is the first thing to go.
            guard await self.parakeetEngine.isLoaded(.cpu), self.active == nil else { return }
            await self.parakeetEngine.unload(.cpu)
            yapLog(.audio, "parakeet.cpu_released", ["why": "memory"])
        }
    }

    private func engineWasLost() {
        guard !isRunningOnSimulator else { return }
        let wasHot = isEngineHot
        // Deliver whatever was captured before the microphone went away.
        if active != nil {
            stopDictation(reason: .route)
        }
        // The same goes for a sentence Ambient or a meeting was in the middle of.
        ambientBox.flush()
        isEngineHot = false
        if wasHot {
            yapLog(.audio, "engine.lost", ["warm": keepsEngineWarm, "ambient": isAmbientCapturing])
            onEngineLost?()
        }
    }

    // MARK: - Ambient & Meeting Capture

    /// Ambient or a meeting is on, but iOS has taken the microphone (a call, another app).
    var isAmbientCapturePaused: Bool {
        isAmbientCapturing && !isEngineHot
    }

    /// The Pause button of a meeting recording: nothing is taken in until Resume. The
    /// engine keeps running, as it does for a paused dictation, so Resume works from the
    /// Lock Screen.
    func setAmbientCaptureHeld(_ held: Bool) {
        ambientBox.setHeld(held)
        yapLog(.audio, held ? "ambient.capture_paused" : "ambient.capture_resumed")
    }

    /// The loudest the microphone has been since this was last asked, for the meeting's
    /// waveform. Zero while nothing is being taken in.
    func takeAmbientLevel() -> Double {
        ambientBox.takeLevel()
    }

    private func canUseParakeet(_ preferred: YapSpeechEngine) -> Bool {
        preferred == .parakeetLocal && parakeetStatus.isReady
    }

    /// Starts the continuous capture behind Ambient Listening and meeting recordings: the
    /// microphone runs through an energy-based voice activity detector, and each finished
    /// utterance is transcribed on this iPhone and handed to `onTurn` in the order it was said.
    ///
    /// Has to be called while Yap is in the foreground; after that the `audio` background
    /// mode keeps it going with the screen locked. Returns `nil` once audio is being taken in.
    func startAmbientCapture(
        preferredEngine: @escaping @MainActor () -> YapSpeechEngine,
        onTurn: @escaping @MainActor (_ text: String, _ saidAt: Date, _ acoustics: YapTurnAcoustics) -> Void,
        onSound: @escaping @MainActor (_ sounds: [YapDetectedSound], _ heardAt: Date) -> Void
    ) async -> YapAmbientCaptureFailure? {
        if isAmbientCapturing { return nil }
        guard await requestMicrophoneAccess() else {
            yapLog(.audio, "microphone.denied", ["for": "ambient"])
            return .microphoneDenied
        }

        // Apple's recognizer is the fallback, so ask for it now: iOS cannot show the
        // prompt later, when an utterance needs it in the background.
        if !canUseParakeet(preferredEngine()) {
            _ = await Self.requestSpeechAuthorization()
            guard YapUtteranceRecognizer.isAvailable || canUseParakeet(preferredEngine()) else {
                yapLog(.audio, "ambient.no_recognizer")
                return .noRecognizer
            }
        }
        if isAmbientCapturing { return nil }

        isAmbientCapturing = true
        do {
            try await ensureEngineRunning()
        } catch {
            isAmbientCapturing = false
            releaseEngineIfIdle()
            return .microphoneUnavailable
        }
        yapLog(.audio, "ambient.capture_started", [
            "parakeet": canUseParakeet(preferredEngine()),
            "sound_tagger": YapSoundEventDetector.shared.isAvailable
        ])
        YapNeuralPipeline.prewarmForConversation()

        let utterances = ambientBox.begin()
        ambientBox.setSuspended(active != nil)
        ambientTask = Task { @MainActor [weak self] in
            // One at a time, so turns reach the timeline in the order they were said. The
            // loop ends by itself after `stopAmbientCapture()`, once the last words are in.
            for await captured in utterances {
                guard let self else { return }
                // The sound tagger listens to the same audio while the words are recognized.
                async let heard = Self.detectSounds(in: captured.utterance)
                let text = await self.transcribe(captured.utterance, preferred: preferredEngine())
                let sounds = await heard
                if let text, !text.isEmpty {
                    let prosody = await Self.measureProsody(of: captured.utterance, text: text)
                    onTurn(text, captured.startedAt, YapTurnAcoustics(sounds: sounds, prosody: prosody))
                } else if !sounds.isEmpty {
                    // A doorbell with nobody talking is still worth knowing about.
                    onSound(sounds, captured.startedAt)
                }
            }
        }
        return nil
    }

    /// Runs the sound tagger on one utterance, off the main thread. Empty when the model is
    /// not in this build.
    private nonisolated static func detectSounds(in utterance: YapUtterance) async -> [YapDetectedSound] {
        guard YapSoundEventDetector.shared.isAvailable else { return [] }
        let startedAt = CFAbsoluteTimeGetCurrent()
        let sounds = YapSoundEventDetector.shared.detect(samples16k: utterance.samples)
        if !sounds.isEmpty {
            // Which sounds and how long it took. Never the audio.
            yapLog(.audio, "sound_tagger.heard", [
                "count": sounds.count,
                "top": sounds.first?.tag.rawValue,
                "ms": Int((CFAbsoluteTimeGetCurrent() - startedAt) * 1000)
            ])
        }
        return sounds
    }

    /// How loud, how even and how fast the utterance was, for the mood analyzer.
    private nonisolated static func measureProsody(of utterance: YapUtterance, text: String) async -> YapProsody? {
        YapProsody.measure(
            samples: utterance.samples,
            sampleRate: utterance.sampleRate,
            speechDuration: utterance.speechDuration,
            wordCount: text.split(whereSeparator: { $0.isWhitespace }).count
        )
    }

    func stopAmbientCapture() {
        guard isAmbientCapturing else { return }
        isAmbientCapturing = false
        yapLog(.audio, "ambient.capture_stopped")
        // Hands over whatever was being said and ends the stream `ambientTask` is reading.
        ambientBox.end()
        ambientTask = nil
        releaseEngineIfIdle()
        YapNeuralPipeline.releaseConversationModels()
    }

    /// Parakeet when its model is on this iPhone, otherwise (or if it fails) Apple's
    /// recognizer, on-device only.
    private func transcribe(_ utterance: YapUtterance, preferred: YapSpeechEngine) async -> String? {
        if canUseParakeet(preferred) {
            // The same deadlines and fallbacks as a dictation: Ambient runs for hours in
            // the background, and one stalled utterance would hold up every one after it.
            let result = await transcribeWithParakeet(utterance.samples, liveTranscript: "", allowsSystem: false)
            if !result.text.isEmpty {
                return result.text
            }
        }
        return await YapUtteranceRecognizer.transcribe(utterance)
    }

    // MARK: - Dictation Lifecycle

    /// - Parameters:
    ///   - autoStopAfterSilence: finish on its own after this much quiet following speech.
    ///   - giveUpIfSilentFor: stop listening if nobody speaks at all for this long. What
    ///     was captured is still transcribed: the detector may have been wrong.
    ///   - onCountdown: the seconds left before a quiet dictation finishes by itself, for
    ///     its last few seconds; `nil` when it is not about to.
    ///   - livePartials: transcribe again and again while the user talks, to show the
    ///     words so far. `false` records first and transcribes afterwards: the microphone
    ///     is captured and metered, and Parakeet runs once, on the whole recording, when
    ///     the dictation is stopped. `onPartial` then only ever carries the level.
    func startDictation(
        preferredEngine: YapSpeechEngine,
        autoStopAfterSilence: TimeInterval? = nil,
        giveUpIfSilentFor: TimeInterval? = nil,
        livePartials: Bool = true,
        onCaptureStarted: (@MainActor () -> Void)? = nil,
        onFinishing: (@MainActor () -> Void)? = nil,
        onCountdown: (@MainActor (Int?) -> Void)? = nil,
        onPartial: @escaping @MainActor (String, Double) -> Void,
        onComplete: @escaping @MainActor (String, YapSpeechEngine) -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) {
        discardActiveDictation()

        let dictation = ActiveDictation(
            engine: preferredEngine,
            onPartial: onPartial,
            onComplete: onComplete,
            onError: onError,
            onCaptureStarted: onCaptureStarted,
            onFinishing: onFinishing,
            onCountdown: onCountdown,
            autoStopAfterSilence: autoStopAfterSilence,
            giveUpIfSilentFor: giveUpIfSilentFor,
            livePartials: livePartials
        )
        active = dictation
        let id = dictation.id

        if isRunningOnSimulator {
            isEngineHot = true
            // The scripted phrase stands in for whichever engine a real dictation would use.
            active?.engine = canUseParakeet(preferredEngine) ? .parakeetLocal : .appleOnDevice
            startSimulatorDemoStream(id: id)
            startLevelTimer()
            onCaptureStarted?()
            return
        }

        Task { @MainActor in
            guard await self.requestMicrophoneAccess() else {
                yapLog(.audio, "microphone.denied", ["for": "dictation"])
                self.fail(id: id, message: "Microphone access is off. Turn it on in Settings → Yap.")
                return
            }
            guard self.active?.id == id, self.active?.isStopping == false else { return }

            let useParakeet = preferredEngine == .parakeetLocal && self.parakeetStatus.isReady
            if !useParakeet {
                guard await Self.requestSpeechAuthorization() else {
                    yapLog(.audio, "speech_recognition.denied")
                    self.fail(id: id, message: "Speech Recognition is off. Turn it on in Settings → Yap, or download Parakeet.")
                    return
                }
                guard self.active?.id == id, self.active?.isStopping == false else { return }
            }

            do {
                try await self.ensureEngineRunning()
            } catch {
                self.fail(id: id, message: "Open Yap to turn the microphone on.")
                return
            }
            // Stopped or replaced while the engine was coming up.
            guard self.active?.id == id, self.active?.isStopping == false else {
                self.releaseEngineIfIdle()
                return
            }

            let generation: Int
            if useParakeet {
                self.active?.engine = .parakeetLocal
                generation = self.box.begin(mode: .parakeet)
                if livePartials {
                    self.startParakeetPartials(id: id)
                } else {
                    // Record first, transcribe afterwards: no decoding while the user talks.
                    self.startRecordFirstWarmUp(id: id)
                }
                self.prepareCPUFallbackIfLikelyNeeded()
            } else {
                self.active?.engine = .appleOnDevice
                guard let begun = self.startAppleRecognition(id: id) else { return }
                generation = begun
            }
            self.startVoiceActivityLoop(generation: generation)
            // These words are a dictation, not part of the conversation being captured.
            self.ambientBox.setSuspended(true)
            self.startLevelTimer()
            yapLog(.audio, "capture.started", [
                "engine": useParakeet ? "parakeet" : "apple",
                "live_partials": livePartials,
                "app_state": Self.appStateDescription,
                "route": Self.routeDescription,
                "vad": YapVoiceActivityModel.isCached
            ])
            onCaptureStarted?()
        }
    }

    /// Finishes the current dictation; the text arrives through its `onComplete`.
    ///
    /// Whatever the reason, the audio captured so far goes to the recognizer. Only
    /// `cancelDictation()` throws it away.
    func stopDictation(reason: YapCaptureStopReason = .user) {
        guard let dictation = active, !dictation.isStopping else { return }
        active?.isStopping = true
        let id = dictation.id
        stopLevelTimer()
        // Nothing may still be decoding live words when the final transcription starts.
        partialTask?.cancel()
        partialTask = nil
        vadTask?.cancel()
        vadTask = nil

        let snapshot = box.snapshot()
        yapLog(.audio, "capture.stop_requested", [
            "reason": reason.rawValue,
            "ms": Int(Date().timeIntervalSince(dictation.startedAt) * 1000),
            "heard_speech": snapshot.heardSpeech,
            "audio_ms": Int(snapshot.elapsed * 1000),
            "app_state": Self.appStateDescription
        ])
        if dictation.countdown != nil {
            active?.countdown = nil
            dictation.onCountdown?(nil)
        }
        dictation.onFinishing?()

        if isRunningOnSimulator {
            demoTask?.cancel()
            demoTask = nil
            complete(id: id, text: dictation.simulatedRaw ?? dictation.latestText, engine: dictation.engine)
            return
        }

        let mode = box.currentMode
        let samples = box.end()
        switch mode {
        case .apple:
            recognitionRequest?.endAudio()
            finishAppleRecognition(id: id, samples: samples)
        case .parakeet:
            guard samples.count >= 1_600 else {
                complete(id: id, text: "", engine: .parakeetLocal)
                return
            }
            let liveTranscript = dictation.latestText
            Task { @MainActor in
                let result = await self.transcribeWithParakeet(samples, liveTranscript: liveTranscript, allowsSystem: true)
                self.complete(id: id, text: result.text, engine: result.engine, path: result.path)
            }
        case .idle:
            // Stopped before capture began (still waiting on a permission prompt).
            complete(id: id, text: "", engine: dictation.engine)
        }
    }

    /// Pauses the dictation, or carries on with it. While it is paused nothing is added to
    /// the recording and the silence safety net stands still; the session, the engine and
    /// everything recorded so far stay as they are, so Resume appends to the same
    /// recording and stopping transcribes all of it together.
    ///
    /// The engine is left running on purpose. One that was stopped could not be started
    /// again from the Lock Screen: iOS refuses to start recording from the background.
    ///
    /// Returns whether anything changed.
    @discardableResult
    func setDictationPaused(_ paused: Bool) -> Bool {
        guard let dictation = active, !dictation.isStopping, (dictation.pausedAt != nil) != paused else {
            return false
        }
        let now = Date()
        if paused {
            active?.pausedAt = now
            if dictation.countdown != nil {
                active?.countdown = nil
                dictation.onCountdown?(nil)
            }
        } else {
            active?.pausedTotal += now.timeIntervalSince(dictation.pausedAt ?? now)
            active?.pausedAt = nil
        }
        box.setPaused(paused)
        yapLog(.audio, paused ? "capture.paused" : "capture.resumed", [
            "audio_ms": Int(box.snapshot().elapsed * 1000),
            "app_state": Self.appStateDescription
        ])
        dictation.onPartial(dictation.livePartials ? dictation.latestText : "", 0)
        return true
    }

    /// Stops listening and throws the audio away. No callback fires.
    func cancelDictation() {
        if let dictation = active {
            yapLog(.audio, "capture.stop_requested", [
                "reason": YapCaptureStopReason.cancel.rawValue,
                "ms": Int(Date().timeIntervalSince(dictation.startedAt) * 1000)
            ])
        }
        discardActiveDictation()
        releaseEngineIfIdle()
    }

    private func discardActiveDictation() {
        stopLevelTimer()
        partialTask?.cancel()
        partialTask = nil
        vadTask?.cancel()
        vadTask = nil
        demoTask?.cancel()
        demoTask = nil
        box.end()
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil
        active = nil
        ambientBox.setSuspended(false)
    }

    private func complete(
        id: UUID,
        text: String,
        engine: YapSpeechEngine,
        path: YapTranscriptionPath? = nil
    ) {
        guard let dictation = active, dictation.id == id else { return }
        discardActiveDictation()
        releaseEngineIfIdle()
        // How long and whether anything was heard. Never the words.
        yapLog(.audio, "capture.finished", [
            "engine": engine == .parakeetLocal ? "parakeet" : "apple",
            "path": path?.rawValue,
            "ms": Int(Date().timeIntervalSince(dictation.startedAt) * 1000),
            "empty": text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ])
        dictation.onComplete(text.trimmingCharacters(in: .whitespacesAndNewlines), engine)
    }

    private func fail(id: UUID, message: String) {
        guard let dictation = active, dictation.id == id else { return }
        discardActiveDictation()
        releaseEngineIfIdle()
        dictation.onError(message)
    }

    // MARK: - Final Transcription

    /// Whether an earlier background run on the Neural Engine failed to come back. iOS
    /// suspends Neural Engine work for an app in the background that does not hold the
    /// background inference entitlement; the CPU carries on. Remembered for a week per
    /// iOS version, then tried again: an update may have changed it.
    private static var neuralEngineStallsInBackground: Bool {
        get {
            let stamp = UserDefaults.standard.double(forKey: stallKey)
            return stamp > 0 && Date().timeIntervalSince1970 - stamp < 7 * 24 * 3600
        }
        set {
            if newValue {
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: stallKey)
            } else {
                UserDefaults.standard.removeObject(forKey: stallKey)
            }
        }
    }

    private static var stallKey: String {
        "yap.parakeet.aneBackgroundStall.\(UIDevice.current.systemVersion)"
    }

    /// The Neural Engine answered in the background not long ago, so a dictation that
    /// only records does not have to ask again. Remembered for a day per iOS version.
    private static var neuralEngineAnswersInBackground: Bool {
        get {
            let stamp = UserDefaults.standard.double(forKey: answersKey)
            return stamp > 0 && Date().timeIntervalSince1970 - stamp < 24 * 3600
        }
        set {
            if newValue {
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: answersKey)
            } else {
                UserDefaults.standard.removeObject(forKey: answersKey)
            }
        }
    }

    private static var answersKey: String {
        "yap.parakeet.aneBackgroundAnswers.\(UIDevice.current.systemVersion)"
    }

    /// There is room to load Parakeet a second time, or it already is.
    private func canUseCPUFallback() async -> Bool {
        if await parakeetEngine.isLoaded(.cpu) { return true }
        guard await parakeetEngine.isModelCached() else { return false }
        return UInt64(os_proc_available_memory()) >= Self.cpuFallbackHeadroom
    }

    /// Starts loading the CPU copy while the user is still talking, when experience says
    /// it will be needed: Yap is in the background and the Neural Engine stalls there.
    private func prepareCPUFallbackIfLikelyNeeded() {
        guard isInBackground, Self.neuralEngineStallsInBackground else { return }
        Task { @MainActor in
            guard await self.canUseCPUFallback(), !(await self.parakeetEngine.isLoaded(.cpu)) else { return }
            let startedAt = CFAbsoluteTimeGetCurrent()
            do {
                try await self.parakeetEngine.prepare(.cpu)
                yapLog(.audio, "parakeet.cpu_ready", ["ms": Int((CFAbsoluteTimeGetCurrent() - startedAt) * 1000)])
            } catch {
                yapLog(.audio, "parakeet.cpu_failed", ["code": YapDiagnosticLog.code(for: error)])
            }
        }
    }

    /// Lets go of the CPU copy once nothing has needed it for a while.
    private func scheduleCPUFallbackRelease() {
        cpuFallbackRelease?.cancel()
        cpuFallbackRelease = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.cpuFallbackIdleTime))
            guard !Task.isCancelled, let self, self.active == nil, !self.isAmbientCapturing else { return }
            guard await self.parakeetEngine.isLoaded(.cpu) else { return }
            await self.parakeetEngine.unload(.cpu)
            yapLog(.audio, "parakeet.cpu_released", ["why": "idle"])
        }
    }

    /// The Neural Engine did not answer in time. In the background that is remembered, so
    /// the next dictation there goes to the CPU without waiting; its managers are replaced
    /// either way, because the one that is stuck stays stuck.
    private func neuralEngineTimedOut(inBackground: Bool, during what: String) async {
        yapLog(.audio, "parakeet.ane_timeout", ["background": inBackground, "during": what])
        if inBackground {
            Self.neuralEngineStallsInBackground = true
            Self.neuralEngineAnswersInBackground = false
        }
        await parakeetEngine.replaceManagers(.neuralEngine)
    }

    /// Turns captured audio into text with Parakeet, never waiting indefinitely.
    ///
    /// The recognizers are tried in the order `YapTranscriptionPlan` gives, each against a
    /// deadline: the Neural Engine, then the CPU, then Apple's recognizer on the same
    /// audio, and last the live transcript. A recognizer that answers, even with nothing,
    /// settles it; only one that fails or runs out of time hands on to the next.
    private func transcribeWithParakeet(
        _ samples: [Float],
        liveTranscript: String,
        allowsSystem: Bool
    ) async -> (text: String, path: YapTranscriptionPath, engine: YapSpeechEngine) {
        let audioSeconds = Double(samples.count) / YapCaptureBox.sampleRate
        let inBackground = isInBackground
        let paths = YapTranscriptionPlan.paths(
            inBackground: inBackground,
            neuralEngineStallsInBackground: Self.neuralEngineStallsInBackground,
            cpuAvailable: await canUseCPUFallback()
        )
        let engine = parakeetEngine

        for path in paths {
            let startedAt = CFAbsoluteTimeGetCurrent()
            var answer: String?
            var timedOut = false

            switch path {
            case .neuralEngine:
                let deadline = YapTranscriptionPlan.neuralEngineDeadline(
                    audioSeconds: audioSeconds,
                    inBackground: inBackground
                )
                let result = await yapWithDeadline(deadline) {
                    try? await engine.transcribe(samples: samples, units: .neuralEngine, purpose: .final)
                }
                if let result {
                    answer = result
                } else {
                    timedOut = true
                    await neuralEngineTimedOut(inBackground: isInBackground, during: "final")
                }
            case .cpu:
                let result = await yapWithDeadline(YapTranscriptionPlan.cpuDeadline(audioSeconds: audioSeconds)) {
                    try? await engine.transcribe(samples: samples, units: .cpu, purpose: .final)
                }
                if let result {
                    answer = result
                } else {
                    timedOut = true
                    await engine.replaceManagers(.cpu)
                }
                scheduleCPUFallbackRelease()
            case .system:
                guard allowsSystem else { continue }
                let utterance = YapUtterance(samples: samples, sampleRate: YapCaptureBox.sampleRate)
                let deadline = YapTranscriptionPlan.systemDeadline(audioSeconds: audioSeconds)
                let result = await yapWithDeadline(deadline) {
                    await YapUtteranceRecognizer.transcribe(utterance, timeout: deadline, prefersModern: true)
                }
                if let result {
                    answer = result
                } else {
                    timedOut = true
                }
            case .liveTranscript:
                answer = liveTranscript
            }

            // Which recognizer answered and how fast. Never what it heard.
            yapLog(.audio, "transcribe.path", [
                "path": path.rawValue,
                "ms": Int((CFAbsoluteTimeGetCurrent() - startedAt) * 1000),
                "audio_ms": Int(audioSeconds * 1000),
                "answered": answer != nil,
                "timed_out": timedOut,
                "background": inBackground
            ])
            if let answer {
                let isParakeet = path == .neuralEngine || path == .cpu || path == .liveTranscript
                return (answer, path, isParakeet ? .parakeetLocal : .appleOnDevice)
            }
        }
        return (liveTranscript, .liveTranscript, .parakeetLocal)
    }

    /// Apple's recognizer has been told the audio is over. Its final answer is used when
    /// it comes; on iOS 26 and later the buffered audio is also read by the newer
    /// on-device dictation model, seeded with the user's vocabulary, and that answer is
    /// preferred when it is there in time. If neither has anything, nothing was said.
    private func finishAppleRecognition(id: UUID, samples: [Float]) {
        let audioSeconds = Double(samples.count) / YapCaptureBox.sampleRate
        let utterance = YapUtterance(samples: samples, sampleRate: YapCaptureBox.sampleRate)
        let hasAudio = samples.count >= 1_600

        Task { @MainActor in
            // Both read the same audio at once. Neither is waited for longer than it takes.
            async let modern = Self.modernReading(of: utterance, hasAudio: hasAudio)

            // The classic recognizer normally answers with a final result well inside this.
            let waitUntil = Date().addingTimeInterval(1.5)
            while Date() < waitUntil, let current = self.active, current.id == id, !current.recognizerFinished {
                try? await Task.sleep(for: .milliseconds(40))
            }
            let modernText = await modern
            guard let current = self.active, current.id == id else { return }

            let heard = current.latestText.trimmingCharacters(in: .whitespacesAndNewlines)
            // A recognizer that stopped during a pause only heard what came before it.
            let classic = current.recognizerEndedEarly ? "" : heard
            if let chosen = YapUtteranceRecognizer.preferred(modern: modernText, classic: classic) {
                self.complete(id: id, text: chosen.text, engine: .appleOnDevice, path: .system)
                yapLog(.audio, "transcribe.path", [
                    "path": chosen.isModern ? "speech_analyzer" : "sf_speech",
                    "audio_ms": Int(audioSeconds * 1000)
                ])
                return
            }

            // Nothing from either. The audio is still here: one more, unhurried, reading
            // before this is called silence.
            var text = ""
            if hasAudio {
                let deadline = YapTranscriptionPlan.systemDeadline(audioSeconds: audioSeconds)
                let reading = await yapWithDeadline(deadline) {
                    await YapUtteranceRecognizer.transcribe(utterance, timeout: deadline, prefersModern: true)
                }
                text = (reading ?? nil) ?? ""
                guard self.active?.id == id else { return }
            }
            if text.isEmpty {
                // Part of a dictation is better than none of it.
                text = heard
            }
            self.complete(id: id, text: text, engine: .appleOnDevice, path: .system)
        }
    }

    /// The newer dictation model's reading of the audio, if it has one soon enough to be
    /// worth waiting for.
    private nonisolated static func modernReading(of utterance: YapUtterance, hasAudio: Bool) async -> String? {
        guard hasAudio else { return nil }
        let deadline = min(2.5, YapTranscriptionPlan.systemDeadline(audioSeconds: utterance.duration))
        let reading = await yapWithDeadline(deadline) {
            await YapUtteranceRecognizer.transcribeModern(utterance)
        }
        return reading ?? nil
    }

    // MARK: - Level Updates, Silence Detection

    private func startLevelTimer() {
        stopLevelTimer()
        levelTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.levelTick()
            }
        }
    }

    private func stopLevelTimer() {
        levelTimer?.invalidate()
        levelTimer = nil
    }

    private func levelTick() {
        guard let dictation = active, !dictation.isStopping else { return }

        if let pausedAt = dictation.pausedAt {
            // Nothing is being recorded, so nothing is measured and nothing counts down.
            // A dictation forgotten in a pause is finished with what it has.
            if Date().timeIntervalSince(pausedAt) >= YapIslandDictationTiming.pauseLimit {
                stopDictation(reason: .pausedTooLong)
            }
            return
        }
        // A dictation that only records reports its level and never any words.
        let text = dictation.livePartials ? dictation.latestText : ""

        if isRunningOnSimulator {
            // The scripted level, made to move like a voice so the waveform has a shape.
            active?.levelTicks += 1
            let phase = Double(dictation.levelTicks)
            // Slow enough that neighboring bars differ: words, and the gaps between them.
            let wobble = 0.12 + 0.88 * abs(sin(phase * 0.21) * sin(phase * 0.057 + 1))
            dictation.onPartial(text, dictation.simulatedLevel * wobble)
            return
        }

        let snapshot = box.snapshot()
        dictation.onPartial(text, snapshot.level)

        let countdown = YapIslandDictationTiming.countdown(
            heardSpeech: snapshot.heardSpeech,
            silence: snapshot.silence,
            autoStopAfterSilence: dictation.autoStopAfterSilence
        )
        if countdown != dictation.countdown {
            active?.countdown = countdown
            dictation.onCountdown?(countdown)
        }

        // Quiet is measured in audio that actually arrived, so a route change that pauses
        // the microphone for a moment is not counted as silence.
        let reason = YapCaptureStopLogic.reason(
            elapsed: snapshot.elapsed,
            heardSpeech: snapshot.heardSpeech,
            silence: snapshot.silence,
            autoStopAfterSilence: dictation.autoStopAfterSilence,
            giveUpIfSilentFor: dictation.giveUpIfSilentFor,
            maximumDuration: Self.maximumDuration
        )
        if let reason {
            stopDictation(reason: reason)
        } else if Date().timeIntervalSince(dictation.startedAt) - dictation.pausedTotal >= Self.maximumDuration {
            stopDictation(reason: .maxDuration)
        }
    }

    // MARK: - Voice Activity

    /// Scores the capture with the voice activity model, 256 ms at a time, off the audio
    /// thread. Until the model is loaded (and if it never is) the capture box goes by
    /// levels instead.
    private func startVoiceActivityLoop(generation: Int) {
        vadTask?.cancel()
        let box = self.box
        let model = voiceActivity
        vadTask = Task.detached(priority: .userInitiated) {
            guard await model.prepare(allowDownload: false), var state = await model.makeState() else { return }
            // From here on: audio that came in before the model was ready was already
            // judged by level. Never from the very start, though: the start haptic lands
            // in the first quarter second, and no chunk the model scores may contain it.
            let masked = Int(YapSpeechActivityTracker.startMask * YapCaptureBox.sampleRate)
            var cursor = max(box.sampleCount, masked)
            box.setUsesModel(true, generation: generation)
            while !Task.isCancelled, box.isCurrent(generation) {
                guard let chunk = box.chunk(from: cursor, count: VadManager.chunkSize, generation: generation) else {
                    try? await Task.sleep(for: .milliseconds(60))
                    continue
                }
                guard let scored = await model.score(chunk, state: state) else {
                    // The model failed mid-capture: levels take over again.
                    box.setUsesModel(false, generation: generation)
                    return
                }
                cursor += chunk.count
                state = scored.state
                box.ingest(vadProbability: scored.probability, endSample: cursor, generation: generation)
            }
        }
    }

    // MARK: - Simulator Harness

    /// The Simulator has no usable microphone, so dictation there replays a scripted phrase
    /// word group by word group. A session with silence auto-stop ends on its own, like the
    /// real thing, counting down its last seconds; any other session keeps "listening"
    /// until it is stopped.
    private func startSimulatorDemoStream(id: UUID) {
        let phrase = simulatorPhrases[demoCounter % simulatorPhrases.count]
        demoCounter += 1
        active?.simulatedRaw = phrase.raw

        demoTask = Task { @MainActor [weak self] in
            let levels: [Double] = [0.42, 0.78, 0.64, 0.88]
            for (index, partial) in phrase.partials.enumerated() {
                try? await Task.sleep(for: .milliseconds(index == 0 ? 350 : 550))
                guard !Task.isCancelled, let self, self.active?.id == id else { return }
                self.active?.latestText = partial
                self.active?.simulatedLevel = levels[index % levels.count]
            }
            guard let self, self.active?.id == id else { return }
            guard let silence = self.active?.autoStopAfterSilence else {
                // Held open until Done: the voice carries on, so the waveform keeps moving.
                var index = phrase.partials.count
                while !Task.isCancelled, self.active?.id == id {
                    self.active?.simulatedLevel = levels[index % levels.count]
                    index += 1
                    try? await Task.sleep(for: .milliseconds(700))
                }
                return
            }
            self.active?.simulatedLevel = 0.08
            let window = min(silence, YapIslandDictationTiming.countdownWindow)
            try? await Task.sleep(for: .milliseconds(Int((silence - window) * 1000)))
            var remaining = Int(window.rounded(.up))
            while remaining > 0 {
                guard !Task.isCancelled, let current = self.active, current.id == id, !current.isStopping else { return }
                if current.pausedAt != nil {
                    // Paused: the countdown waits, as the real one does.
                    try? await Task.sleep(for: .milliseconds(200))
                    continue
                }
                self.active?.countdown = remaining
                current.onCountdown?(remaining)
                try? await Task.sleep(for: .seconds(1))
                remaining -= 1
            }
            guard !Task.isCancelled, self.active?.id == id else { return }
            self.stopDictation(reason: .silence)
        }
    }

    // MARK: - Parakeet Live Partials

    /// One live transcription of `samples`, or `nil` when there is none this time.
    ///
    /// In the background the first Neural Engine run is also a test: if it does not come
    /// back, the Neural Engine is suspended there, and the live words and the final
    /// transcription both move to the CPU before the user has finished talking.
    private func partialText(_ samples: [Float]) async -> String? {
        let engine = parakeetEngine
        let inBackground = isInBackground
        if inBackground, Self.neuralEngineStallsInBackground {
            guard await engine.isLoaded(.cpu) else {
                // Still loading (or no room for it): no live words, the final still works.
                prepareCPUFallbackIfLikelyNeeded()
                return nil
            }
            return try? await engine.transcribe(samples: samples, units: .cpu, purpose: .partial)
        }
        guard inBackground else {
            return try? await engine.transcribe(samples: samples, units: .neuralEngine, purpose: .partial)
        }
        // Loading is not what is being timed.
        guard (try? await engine.prepare(.neuralEngine)) != nil else { return nil }
        let result = await yapWithDeadline(YapTranscriptionPlan.backgroundCanaryDeadline) {
            try? await engine.transcribe(samples: samples, units: .neuralEngine, purpose: .partial)
        }
        if let result {
            return result
        }
        // It only counts as a stall if Yap was in the background the whole time, and the
        // wait was not simply called off because the dictation was stopped.
        if isInBackground, !Task.isCancelled {
            await neuralEngineTimedOut(inBackground: true, during: "partial")
            prepareCPUFallbackIfLikelyNeeded()
        }
        return nil
    }

    /// For a dictation that only records: gets Parakeet ready while the user talks, so
    /// the one transcription at the end starts at once.
    ///
    /// With live words, the first of them did this as a side effect. Without them nothing
    /// would touch the model until the dictation was stopped, and loading it would then
    /// count against the transcription's deadline, with the user watching.
    ///
    /// Nothing is decoded for its words. In the background there is one short run, at
    /// most once a day, to learn whether the Neural Engine answers there at all: where iOS
    /// suspends it, the final transcription would otherwise be the one to find out, by
    /// waiting out its deadline. If it does not come back, the CPU copy is loaded in time
    /// and the final goes straight to it.
    private func startRecordFirstWarmUp(id: UUID) {
        partialTask?.cancel()
        // Known to stall here: the CPU copy is being loaded instead, and nothing is asked
        // of the Neural Engine.
        guard !(isInBackground && Self.neuralEngineStallsInBackground) else { return }
        let engine = parakeetEngine
        partialTask = Task { @MainActor [weak self] in
            let startedAt = CFAbsoluteTimeGetCurrent()
            guard (try? await engine.prepare(.neuralEngine)) != nil else { return }
            yapLog(.audio, "parakeet.warm", ["ms": Int((CFAbsoluteTimeGetCurrent() - startedAt) * 1000)])

            // About a second of audio is enough to run the model once.
            while !Task.isCancelled {
                guard let self, self.active?.id == id, self.active?.isStopping == false else { return }
                guard self.isInBackground, !Self.neuralEngineAnswersInBackground else { return }
                guard self.box.sampleCount >= 16_000 else {
                    try? await Task.sleep(for: .milliseconds(300))
                    continue
                }
                let checkStartedAt = CFAbsoluteTimeGetCurrent()
                let answered = await self.partialText(Array(self.box.samples(from: 0).prefix(24_000))) != nil
                if answered, self.isInBackground {
                    Self.neuralEngineAnswersInBackground = true
                }
                yapLog(.audio, "parakeet.background_check", [
                    "answered": answered,
                    "ms": Int((CFAbsoluteTimeGetCurrent() - checkStartedAt) * 1000)
                ])
                return
            }
        }
    }

    /// Parakeet transcribes a whole buffer at once, so live words come from transcribing
    /// the recent audio again about once a second while the dictation runs.
    ///
    /// The audio is cut at a pause every so often (`YapPartialTranscript`): what is before
    /// the cut is transcribed once and kept, and only the rest is transcribed again. So
    /// each run stays short however long the dictation gets, and the live transcript
    /// covers all of it, not just the last half minute.
    ///
    /// It runs on its own manager and stops the moment the dictation is stopped, so the
    /// final transcription never waits for it.
    private func startParakeetPartials(id: UUID) {
        partialTask?.cancel()
        partialTask = Task { @MainActor [weak self] in
            var transcript = YapPartialTranscript()
            var lastCount = 0
            var lastWordCount = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(900))
                guard !Task.isCancelled, let self, self.active?.id == id, self.active?.isStopping == false else { return }
                let count = self.box.sampleCount
                guard count >= 12_800, count != lastCount else { continue }
                lastCount = count

                var tail = self.box.samples(from: transcript.committedSamples)
                if let cut = YapPartialTranscript.cutOffset(tail: tail) {
                    guard let committed = await self.partialText(Array(tail[..<cut])) else { continue }
                    guard !Task.isCancelled, self.active?.id == id, self.active?.isStopping == false else { return }
                    transcript.commit(text: committed, upTo: cut)
                    tail = Array(tail[cut...])
                }
                guard let text = await self.partialText(tail) else { continue }
                guard !Task.isCancelled, self.active?.id == id, self.active?.isStopping == false else { return }
                transcript.setTail(text)

                let full = transcript.text
                guard !full.isEmpty else { continue }
                let wordCount = YapLiveActivityFormat.wordCount(full)
                if wordCount > lastWordCount {
                    // New words are the best evidence there is that somebody is talking.
                    self.box.notePartialTextGrew()
                }
                lastWordCount = wordCount
                self.active?.latestText = full
            }
        }
    }

    // MARK: - Apple On-Device Speech Recognizer

    private nonisolated static func makeRecognitionHandler(
        _ deliver: @escaping @MainActor (String?, Bool, String?) -> Void
    ) -> (SFSpeechRecognitionResult?, Error?) -> Void {
        { result, error in
            let transcript = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let message = error?.localizedDescription
            Task { @MainActor in
                deliver(transcript, isFinal, message)
            }
        }
    }

    /// Returns the capture's generation, or `nil` when the recognizer could not be started.
    private func startAppleRecognition(id: UUID) -> Int? {
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")) ?? SFSpeechRecognizer()
        guard let recognizer, recognizer.isAvailable else {
            yapLog(.audio, "speech_recognition.unavailable")
            fail(id: id, message: "On-device speech recognition isn't available right now.")
            return nil
        }
        speechRecognizer = recognizer

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        // Punctuated like Parakeet's output, which is what the formatting stages expect.
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        // The words the user taught Yap, so the recognizer leans toward them.
        request.contextualStrings = YapSpeechVocabulary.shared.strings
        recognitionRequest = request
        let generation = box.begin(mode: .apple, request: request)

        recognitionTask = recognizer.recognitionTask(
            with: request,
            resultHandler: Self.makeRecognitionHandler { [weak self] transcript, isFinal, errorMessage in
                guard let self, let current = self.active, current.id == id else { return }
                if let transcript {
                    if YapLiveActivityFormat.wordCount(transcript) > YapLiveActivityFormat.wordCount(current.latestText) {
                        self.box.notePartialTextGrew()
                    }
                    self.active?.latestText = transcript
                }
                guard isFinal || errorMessage != nil else { return }
                // Its last word, or it gave up ("No speech detected" and the one-minute
                // limit both land here). Either way the buffered audio is finished off
                // by `stopDictation`, which never ends on an empty answer without a
                // second reading.
                self.active?.recognizerFinished = true
                if current.pausedAt != nil, !current.isStopping {
                    // Given nothing to listen to for a while, it has called it a day. The
                    // dictation is only paused: it stays open, and keeps recording.
                    self.active?.recognizerEndedEarly = true
                    yapLog(.audio, "speech_recognition.ended_in_pause")
                    return
                }
                if !current.isStopping {
                    self.stopDictation(reason: isFinal ? .silence : .giveUp)
                }
            }
        )
        return generation
    }

    // MARK: - Read Aloud (Quick Catch-Up)

    func toggleReadAloud(text: String) {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
            isSpeakingCatchUp = false
            return
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.03
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        isSpeakingCatchUp = true
        synthesizer.speak(utterance)
        yapLog(.audio, "read_aloud.start")
    }

    /// Stops a summary that is being read out. Called when Privacy Lock is turned on.
    func stopReadAloud() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
            yapLog(.audio, "read_aloud.stop")
        }
        isSpeakingCatchUp = false
    }
}

extension YapSpeechService: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.isSpeakingCatchUp = false
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.isSpeakingCatchUp = false
        }
    }
}
