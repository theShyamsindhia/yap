import Foundation
import AVFoundation
import CoreML
import Speech
import FluidAudio
import UIKit
import YapCore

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
actor ParakeetLocalEngine {
    private static let minimumSamples = 16_000
    private var manager: AsrManager?

    func isModelCached() -> Bool {
        AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .v3), version: .v3)
    }

    func prepare(progress: (@Sendable (Double, String) -> Void)? = nil) async throws {
        if manager != nil { return }

        let handler: ProgressHandler = { update in
            let message: String
            switch update.phase {
            case .listing: message = "Preparing Parakeet"
            case .downloading: message = "Downloading Parakeet"
            case .compiling: message = "Optimizing for Neural Engine"
            }
            progress?(update.fractionCompleted, message)
        }

        let models = try await AsrModels.downloadAndLoad(
            version: .v3,
            encoderComputeUnits: .cpuAndNeuralEngine,
            progressHandler: handler
        )
        let asr = AsrManager(config: .default)
        try await asr.loadModels(models)
        self.manager = asr
    }

    /// Lets go of the loaded models, so their files can be deleted.
    func unload() {
        manager = nil
    }

    func transcribe(samples: [Float]) async throws -> String {
        if manager == nil {
            try await prepare()
        }
        guard let manager else { return "" }

        var padded = samples
        if padded.count < Self.minimumSamples {
            padded.append(contentsOf: [Float](repeating: 0, count: Self.minimumSamples - padded.count))
        }

        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(padded, decoderState: &state)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// State shared with the audio render thread. While `mode` is `.idle` every buffer is
/// dropped untouched: nothing is stored, measured or recognized.
private final class YapCaptureBox: @unchecked Sendable {
    enum Mode {
        case idle
        case parakeet
        case apple
    }

    struct Snapshot {
        var level: Double
        var heardSpeech: Bool
        /// Seconds since the last buffer that contained speech.
        var silence: TimeInterval
        var sampleCount: Int
    }

    /// Raw RMS above this counts as speech (about -36 dBFS).
    private static let speechThreshold: Double = 0.016

    private let lock = NSLock()
    private var mode: Mode = .idle
    private var samples: [Float] = []
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private var inputSampleRate: Double = 48_000
    private var level: Double = 0
    private var heardSpeech = false
    private var lastVoiceAt = CFAbsoluteTimeGetCurrent()

    /// Called before the tap is installed, so the converter matches the hardware format.
    func configure(inputFormat: AVAudioFormat) -> Bool {
        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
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

    func begin(mode: Mode, request: SFSpeechAudioBufferRecognitionRequest? = nil) {
        lock.lock()
        self.mode = mode
        self.request = request
        samples.removeAll(keepingCapacity: true)
        level = 0
        heardSpeech = false
        lastVoiceAt = CFAbsoluteTimeGetCurrent()
        lock.unlock()
    }

    /// Stops collecting and returns what was captured for Parakeet.
    @discardableResult
    func end() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        mode = .idle
        request = nil
        level = 0
        let captured = samples
        samples.removeAll()
        return captured
    }

    var currentMode: Mode {
        lock.lock()
        defer { lock.unlock() }
        return mode
    }

    func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return Snapshot(
            level: level,
            heardSpeech: heardSpeech,
            silence: CFAbsoluteTimeGetCurrent() - lastVoiceAt,
            sampleCount: samples.count
        )
    }

    /// The most recent `limit` samples, for a live partial transcript.
    func recentSamples(limit: Int) -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        return samples.count > limit ? Array(samples.suffix(limit)) : samples
    }

    /// Runs on the audio thread.
    func process(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let mode = self.mode
        let request = self.request
        let converter = self.converter
        let targetFormat = self.targetFormat
        let ratio = 16_000.0 / inputSampleRate
        lock.unlock()

        guard mode != .idle else { return }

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

        var converted: [Float] = []
        switch mode {
        case .idle:
            return
        case .apple:
            request?.append(buffer)
        case .parakeet:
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
            if let data = output.floatChannelData?[0] {
                converted = Array(UnsafeBufferPointer(start: data, count: Int(output.frameLength)))
            }
        }

        lock.lock()
        // The dictation may have ended while this buffer was being converted.
        if self.mode == mode {
            if !converted.isEmpty {
                samples.append(contentsOf: converted)
            }
            level = min(1.0, max(0.05, rms * 6.0))
            if rms > Self.speechThreshold {
                heardSpeech = true
                lastVoiceAt = CFAbsoluteTimeGetCurrent()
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
        var autoStopAfterSilence: TimeInterval?
        var giveUpIfSilentFor: TimeInterval?
        var startedAt = Date()
        var latestText = ""
        var simulatedLevel: Double = 0.3
        var simulatedRaw: String?
        var isStopping = false
    }

    /// Longest single dictation; keeps a forgotten hands-free session from running for hours.
    private static let maximumDuration: TimeInterval = 10 * 60

    private let parakeetEngine = ParakeetLocalEngine()
    private let synthesizer = AVSpeechSynthesizer()
    private let audioEngine = AVAudioEngine()
    private let box = YapCaptureBox()
    private let ambientBox = YapAmbientCaptureBox()
    private var ambientTask: Task<Void, Never>?
    private var tapInstalled = false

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

    private func configureSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord,
            mode: .measurement,
            options: [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers]
        )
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

    private func ensureEngineRunning() throws {
        if isRunningOnSimulator {
            isEngineHot = true
            return
        }
        if audioEngine.isRunning, tapInstalled {
            isEngineHot = true
            return
        }

        let startedAt = Date()
        do {
            try configureSession()
        } catch {
            // Usually: asked for from the background, or another app holds the microphone.
            yapLog(.audio, "session.error", [
                "code": YapDiagnosticLog.code(for: error),
                "foreground": UIApplication.shared.applicationState == .active
            ])
            throw error
        }

        let input = audioEngine.inputNode
        if tapInstalled {
            input.removeTap(onBus: 0)
            tapInstalled = false
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            yapLog(.audio, "engine.no_input")
            throw EngineError.noInput
        }
        guard box.configure(inputFormat: format), ambientBox.configure(inputFormat: format) else {
            yapLog(.audio, "engine.converter_failed", ["rate": Int(format.sampleRate)])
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
        do {
            try audioEngine.start()
        } catch {
            input.removeTap(onBus: 0)
            tapInstalled = false
            yapLog(.audio, "engine.start_failed", ["code": YapDiagnosticLog.code(for: error)])
            throw error
        }
        isEngineHot = true
        yapLog(.audio, "engine.started", [
            "ms": Int(Date().timeIntervalSince(startedAt) * 1000),
            "rate": Int(format.sampleRate),
            "channels": Int(format.channelCount)
        ])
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
            try ensureEngineRunning()
            return true
        } catch {
            keepsEngineWarm = false
            return false
        }
    }

    /// Tries to bring a lost engine back, for example when Yap returns to the foreground.
    @discardableResult
    func reviveEngineIfNeeded() -> Bool {
        guard keepsEngineWarm || isAmbientCapturing else { return false }
        do {
            try ensureEngineRunning()
            return true
        } catch {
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
        center.addObserver(
            self,
            selector: #selector(handleEngineConfigurationChange(_:)),
            name: .AVAudioEngineConfigurationChange,
            object: audioEngine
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
        Task { @MainActor in
            // The route changed (AirPods, CarPlay…): the engine stopped and its format may differ.
            guard self.keepsEngineWarm || self.isAmbientCapturing || self.active != nil else { return }
            guard !self.audioEngine.isRunning else { return }
            yapLog(.audio, "route.changed", ["dictating": self.active != nil])
            if self.active != nil {
                self.stopDictation()
            }
            do {
                try self.ensureEngineRunning()
            } catch {
                self.engineWasLost()
            }
        }
    }

    @objc private nonisolated func handleMediaServicesReset(_ notification: Notification) {
        Task { @MainActor in
            yapLog(.audio, "media_services.reset")
            self.tapInstalled = false
            self.engineWasLost()
        }
    }

    private func engineWasLost() {
        guard !isRunningOnSimulator else { return }
        let wasHot = isEngineHot
        // Deliver whatever was captured before the microphone went away.
        if active != nil {
            stopDictation()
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
            try ensureEngineRunning()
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
            if let text = try? await parakeetEngine.transcribe(samples: utterance.samples), !text.isEmpty {
                return text
            }
        }
        return await YapUtteranceRecognizer.transcribe(utterance)
    }

    // MARK: - Dictation Lifecycle

    /// - Parameters:
    ///   - autoStopAfterSilence: finish on its own after this much quiet following speech.
    ///   - giveUpIfSilentFor: end with an empty result if nobody speaks at all for this long.
    func startDictation(
        preferredEngine: YapSpeechEngine,
        autoStopAfterSilence: TimeInterval? = nil,
        giveUpIfSilentFor: TimeInterval? = nil,
        onCaptureStarted: (@MainActor () -> Void)? = nil,
        onFinishing: (@MainActor () -> Void)? = nil,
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
            autoStopAfterSilence: autoStopAfterSilence,
            giveUpIfSilentFor: giveUpIfSilentFor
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
                try self.ensureEngineRunning()
            } catch {
                self.fail(id: id, message: "Open Yap to turn the microphone on.")
                return
            }

            if useParakeet {
                self.active?.engine = .parakeetLocal
                self.box.begin(mode: .parakeet)
                self.startParakeetPartials(id: id)
            } else {
                self.active?.engine = .appleOnDevice
                guard self.startAppleRecognition(id: id) else { return }
            }
            // These words are a dictation, not part of the conversation being captured.
            self.ambientBox.setSuspended(true)
            self.startLevelTimer()
            yapLog(.audio, "capture.started", ["engine": useParakeet ? "parakeet" : "apple"])
            onCaptureStarted?()
        }
    }

    /// Finishes the current dictation; the text arrives through its `onComplete`.
    func stopDictation() {
        guard let dictation = active, !dictation.isStopping else { return }
        active?.isStopping = true
        let id = dictation.id
        stopLevelTimer()
        partialTask?.cancel()
        partialTask = nil
        dictation.onFinishing?()

        if isRunningOnSimulator {
            demoTask?.cancel()
            demoTask = nil
            complete(id: id, text: dictation.simulatedRaw ?? dictation.latestText, engine: dictation.engine)
            return
        }

        switch box.currentMode {
        case .apple:
            box.end()
            recognitionRequest?.endAudio()
            // The recognizer normally answers with a final result; do not wait on it forever.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1500))
                guard let current = self.active, current.id == id else { return }
                self.complete(id: id, text: current.latestText, engine: .appleOnDevice)
            }
        case .parakeet:
            let samples = box.end()
            guard samples.count >= 1_600 else {
                complete(id: id, text: "", engine: .parakeetLocal)
                return
            }
            let fallback = dictation.latestText
            Task { @MainActor in
                let text = (try? await self.parakeetEngine.transcribe(samples: samples)) ?? fallback
                self.complete(id: id, text: text, engine: .parakeetLocal)
            }
        case .idle:
            // Stopped before capture began (still waiting on a permission prompt).
            complete(id: id, text: "", engine: dictation.engine)
        }
    }

    /// Stops listening and throws the audio away. No callback fires.
    func cancelDictation() {
        discardActiveDictation()
        releaseEngineIfIdle()
    }

    private func discardActiveDictation() {
        stopLevelTimer()
        partialTask?.cancel()
        partialTask = nil
        demoTask?.cancel()
        demoTask = nil
        box.end()
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil
        active = nil
        ambientBox.setSuspended(false)
    }

    private func complete(id: UUID, text: String, engine: YapSpeechEngine) {
        guard let dictation = active, dictation.id == id else { return }
        discardActiveDictation()
        releaseEngineIfIdle()
        // How long and whether anything was heard. Never the words.
        yapLog(.audio, "capture.finished", [
            "engine": engine == .parakeetLocal ? "parakeet" : "apple",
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
        let elapsed = Date().timeIntervalSince(dictation.startedAt)

        if isRunningOnSimulator {
            dictation.onPartial(dictation.latestText, dictation.simulatedLevel)
            return
        }

        let snapshot = box.snapshot()
        dictation.onPartial(dictation.latestText, snapshot.level)

        if let limit = dictation.autoStopAfterSilence, snapshot.heardSpeech, snapshot.silence >= limit {
            stopDictation()
        } else if let limit = dictation.giveUpIfSilentFor, !snapshot.heardSpeech, elapsed >= limit {
            complete(id: dictation.id, text: "", engine: dictation.engine)
        } else if elapsed >= Self.maximumDuration {
            stopDictation()
        }
    }

    // MARK: - Simulator Harness

    /// The Simulator has no usable microphone, so dictation there replays a scripted phrase
    /// word group by word group. A session with silence auto-stop ends on its own, like the
    /// real thing; any other session keeps "listening" until it is stopped.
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
            guard let self, let silence = self.active?.autoStopAfterSilence, self.active?.id == id else { return }
            self.active?.simulatedLevel = 0.08
            try? await Task.sleep(for: .milliseconds(Int(silence * 1000)))
            guard !Task.isCancelled, self.active?.id == id else { return }
            self.stopDictation()
        }
    }

    // MARK: - Parakeet Live Partials

    /// Parakeet transcribes a whole buffer at once, so live words come from re-transcribing
    /// the recent audio about once a second while the dictation runs.
    private func startParakeetPartials(id: UUID) {
        partialTask?.cancel()
        partialTask = Task { @MainActor [weak self] in
            var lastCount = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(900))
                guard !Task.isCancelled, let self, self.active?.id == id else { return }
                let count = self.box.snapshot().sampleCount
                guard count >= 12_800, count != lastCount else { continue }
                lastCount = count
                let samples = self.box.recentSamples(limit: 16_000 * 30)
                guard let text = try? await self.parakeetEngine.transcribe(samples: samples), !text.isEmpty else {
                    continue
                }
                guard !Task.isCancelled, self.active?.id == id, self.active?.isStopping == false else { return }
                self.active?.latestText = text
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

    private func startAppleRecognition(id: UUID) -> Bool {
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")) ?? SFSpeechRecognizer()
        guard let recognizer, recognizer.isAvailable else {
            yapLog(.audio, "speech_recognition.unavailable")
            fail(id: id, message: "On-device speech recognition isn't available right now.")
            return false
        }
        speechRecognizer = recognizer

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        // Punctuated like Parakeet's output, which is what the formatting stages expect.
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        recognitionRequest = request
        box.begin(mode: .apple, request: request)

        recognitionTask = recognizer.recognitionTask(
            with: request,
            resultHandler: Self.makeRecognitionHandler { [weak self] transcript, isFinal, errorMessage in
                guard let self, let current = self.active, current.id == id else { return }
                if let transcript {
                    self.active?.latestText = transcript
                    if isFinal {
                        self.complete(id: id, text: transcript, engine: .appleOnDevice)
                    }
                } else if errorMessage != nil {
                    // "No speech detected" and the one-minute limit both land here.
                    self.complete(id: id, text: current.latestText, engine: .appleOnDevice)
                }
            }
        )
        return true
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
