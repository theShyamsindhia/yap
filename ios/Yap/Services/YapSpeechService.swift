import Foundation
import AVFoundation
import CoreML
import Speech
import FluidAudio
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
            return "Ready to download (~600 MB)"
        case .downloading(let progress, let message):
            let pct = Int(max(0, min(100, progress * 100)))
            return "\(message) (\(pct)%)"
        case .ready:
            return "Cached on-device (ANE)"
        case .failed(let reason):
            return "Fallback active · \(reason)"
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

/// Coordinates real on-device dictation (FluidAudio Parakeet or Apple On-Device SFSpeechRecognizer)
/// with automatic Simulator live audio harness support when running without physical mic hardware.
@MainActor
final class YapSpeechService: NSObject, ObservableObject {
    @Published var parakeetStatus: ParakeetModelStatus = .notDownloaded
    @Published var isSpeakingCatchUp: Bool = false

    private let parakeetEngine = ParakeetLocalEngine()
    private let synthesizer = AVSpeechSynthesizer()

    // Live audio capture state
    private let audioEngine = AVAudioEngine()
    private var capturedSamples: [Float] = []
    private let samplesLock = NSLock()
    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var activeDemoTask: Task<Void, Never>?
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
        Task {
            await refreshParakeetStatus()
        }
    }

    func refreshParakeetStatus() async {
        let cached = await parakeetEngine.isModelCached()
        parakeetStatus = cached ? .ready : .notDownloaded
    }

    func warmUpParakeet() async {
        parakeetStatus = .downloading(progress: 0.05, message: "Preparing Parakeet")
        do {
            try await parakeetEngine.prepare { [weak self] progress, message in
                Task { @MainActor [weak self] in
                    self?.parakeetStatus = .downloading(progress: progress, message: message)
                }
            }
            parakeetStatus = .ready
        } catch {
            parakeetStatus = .failed("On-device fallback ready")
        }
    }

    // MARK: - AVAudioSession Configuration (Supports Background Keyboard Bridge)

    func configureAudioSessionForDictation() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers]
            )
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            // Non-fatal on Simulator if audio hardware is unavailable.
        }
    }

    func deactivateAudioSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - Dictation Lifecycle

    var isRunningOnSimulator: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    func startDictation(
        preferredEngine: YapSpeechEngine,
        onPartial: @escaping @MainActor (String, Double) -> Void,
        onComplete: @escaping @MainActor (String, YapSpeechEngine) -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) {
        stopActiveCaptureOnly()

        if isRunningOnSimulator {
            startSimulatorDemoStream(
                preferredEngine: preferredEngine,
                onPartial: onPartial,
                onComplete: onComplete
            )
            return
        }

        configureAudioSessionForDictation()

        switch preferredEngine {
        case .parakeetLocal:
            if parakeetStatus.isReady {
                startPCMRecording(onPartial: onPartial, onError: onError)
            } else {
                // Automatic fallback to Apple On-Device Speech if Parakeet model isn't cached yet.
                startAppleOnDeviceSpeech(onPartial: onPartial, onComplete: onComplete, onError: onError)
            }
        case .appleOnDevice:
            startAppleOnDeviceSpeech(onPartial: onPartial, onComplete: onComplete, onError: onError)
        }
    }

    func stopDictation(
        preferredEngine: YapSpeechEngine,
        onComplete: @escaping @MainActor (String, YapSpeechEngine) -> Void
    ) {
        if let task = activeDemoTask {
            task.cancel()
            activeDemoTask = nil
            let index = max(0, (demoCounter - 1) % simulatorPhrases.count)
            onComplete(simulatorPhrases[index].raw, preferredEngine)
            return
        }

        if recognitionTask != nil {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
            recognitionRequest?.endAudio()
            recognitionTask = nil
            recognitionRequest = nil
            deactivateAudioSession()
            return
        }

        // Parakeet local PCM flush
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        deactivateAudioSession()

        samplesLock.lock()
        let samples = capturedSamples
        capturedSamples.removeAll()
        samplesLock.unlock()

        guard !samples.isEmpty else {
            onComplete("", preferredEngine)
            return
        }

        Task {
            do {
                let text = try await parakeetEngine.transcribe(samples: samples)
                await MainActor.run {
                    onComplete(text, .parakeetLocal)
                }
            } catch {
                await MainActor.run {
                    onComplete("", .parakeetLocal)
                }
            }
        }
    }

    private func stopActiveCaptureOnly() {
        activeDemoTask?.cancel()
        activeDemoTask = nil
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil
    }

    // MARK: - Simulator Live Audio Harness

    private func startSimulatorDemoStream(
        preferredEngine: YapSpeechEngine,
        onPartial: @escaping @MainActor (String, Double) -> Void,
        onComplete: @escaping @MainActor (String, YapSpeechEngine) -> Void
    ) {
        let phrase = simulatorPhrases[demoCounter % simulatorPhrases.count]
        demoCounter += 1

        activeDemoTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let levels: [Double] = [0.42, 0.78, 0.64, 0.88]
            for (idx, partial) in phrase.partials.enumerated() {
                if Task.isCancelled { return }
                onPartial(partial, levels[idx % levels.count])
                try? await Task.sleep(for: .milliseconds(550))
            }
            if Task.isCancelled { return }
            self.activeDemoTask = nil
            onComplete(phrase.raw, preferredEngine)
        }
    }

    // MARK: - Device 16 kHz PCM Recording for FluidAudio Parakeet

    private func startPCMRecording(
        onPartial: @escaping @MainActor (String, Double) -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) {
        samplesLock.lock()
        capturedSamples.removeAll()
        samplesLock.unlock()

        let inputNode = audioEngine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        ), let converter = AVAudioConverter(from: hwFormat, to: targetFormat) else {
            onError("Could not initialize 16 kHz audio capture.")
            return
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { [weak self] buffer, _ in
            guard let self else { return }
            let ratio = 16_000.0 / max(1.0, hwFormat.sampleRate)
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
            guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }

            var error: NSError?
            var consumed = false
            converter.convert(to: converted, error: &error) { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return buffer
            }

            if let data = converted.floatChannelData?[0] {
                let count = Int(converted.frameLength)
                let chunk = Array(UnsafeBufferPointer(start: data, count: count))
                let rms = Self.computeRMS(chunk)

                self.samplesLock.lock()
                self.capturedSamples.append(contentsOf: chunk)
                self.samplesLock.unlock()

                Task { @MainActor in
                    onPartial("Listening locally with Parakeet…", rms)
                }
            }
        }

        do {
            audioEngine.prepare()
            try audioEngine.start()
        } catch {
            onError("Microphone unavailable: \(error.localizedDescription)")
        }
    }

    // MARK: - Apple On-Device Speech Recognizer Fallback

    private func startAppleOnDeviceSpeech(
        onPartial: @escaping @MainActor (String, Double) -> Void,
        onComplete: @escaping @MainActor (String, YapSpeechEngine) -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) {
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")) ?? SFSpeechRecognizer()
        guard let recognizer, recognizer.isAvailable else {
            onError("On-device Speech Recognizer is not available on this device.")
            return
        }
        self.speechRecognizer = recognizer

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        self.recognitionRequest = request

        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
            if let ch = buffer.floatChannelData?[0] {
                let count = Int(buffer.frameLength)
                let rms = Self.computeRMS(Array(UnsafeBufferPointer(start: ch, count: min(count, 512))))
                Task { @MainActor in
                    onPartial("", rms)
                }
            }
        }

        recognitionTask = recognizer.recognitionTask(with: request) { result, error in
            Task { @MainActor in
                if let result {
                    let transcript = result.bestTranscription.formattedString
                    onPartial(transcript, 0.6)
                    if result.isFinal {
                        onComplete(transcript, .appleOnDevice)
                    }
                } else if let error {
                    onError(error.localizedDescription)
                }
            }
        }

        do {
            audioEngine.prepare()
            try audioEngine.start()
        } catch {
            onError("Could not start microphone: \(error.localizedDescription)")
        }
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
    }

    func stopReadAloud() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        isSpeakingCatchUp = false
    }

    private nonisolated static func computeRMS(_ samples: [Float]) -> Double {
        guard !samples.isEmpty else { return 0 }
        let sumSquares = samples.reduce(0.0) { $0 + Double($1 * $1) }
        let rms = sqrt(sumSquares / Double(samples.count))
        return min(1.0, max(0.05, rms * 6.0))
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
