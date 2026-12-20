import AVFoundation
import Foundation
import Speech
import YapCore

// The audio-thread half of Ambient Listening and meeting recording on a real microphone.
// Nothing here is tied to the main actor: the tap calls in from the audio thread and the
// speech recognizer answers on its own queue.

/// One utterance cut out of the microphone stream.
struct YapCapturedUtterance: Sendable {
    var utterance: YapUtterance
    /// When it began being said.
    var startedAt: Date
}

/// Receives every microphone buffer while Ambient Listening or a meeting recording is on,
/// resamples it to 16 kHz and runs it through `YapUtteranceSegmenter`. Only speech is
/// kept, and only until it has been handed over, so memory stays flat for hours.
final class YapAmbientCaptureBox: @unchecked Sendable {
    /// Utterances waiting to be transcribed. If recognition ever falls this far behind,
    /// the oldest is dropped instead of letting audio pile up.
    private static let pendingLimit = 6

    private let config: YapUtteranceSegmenterConfig
    private let lock = NSLock()
    private var segmenter: YapUtteranceSegmenter
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private var inputSampleRate: Double = 48_000
    private var isRunning = false
    private var isSuspended = false
    private var continuation: AsyncStream<YapCapturedUtterance>.Continuation?

    init(config: YapUtteranceSegmenterConfig = YapUtteranceSegmenterConfig()) {
        self.config = config
        self.segmenter = YapUtteranceSegmenter(config: config)
    }

    /// Called before the tap is installed, so the converter matches the hardware format.
    @discardableResult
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

    /// Starts segmenting. The stream ends when `end()` is called.
    func begin() -> AsyncStream<YapCapturedUtterance> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: YapCapturedUtterance.self,
            bufferingPolicy: .bufferingNewest(Self.pendingLimit)
        )
        lock.lock()
        let previous = self.continuation
        self.continuation = continuation
        segmenter.reset()
        isRunning = true
        isSuspended = false
        lock.unlock()
        previous?.finish()
        return stream
    }

    /// Stops segmenting and hands over whatever was being said.
    func end() {
        lock.lock()
        let last = isRunning ? segmenter.finish() : nil
        let continuation = self.continuation
        self.continuation = nil
        isRunning = false
        isSuspended = false
        lock.unlock()
        if let last {
            continuation?.yield(Self.stamp(last, config: config))
        }
        continuation?.finish()
    }

    /// The microphone went away (a call, a route change): hand over what was being said
    /// and start clean when audio comes back.
    func flush() {
        lock.lock()
        let last = isRunning ? segmenter.finish() : nil
        let continuation = self.continuation
        lock.unlock()
        if let last {
            continuation?.yield(Self.stamp(last, config: config))
        }
    }

    /// While a dictation is using the microphone its words belong to the dictation, not to
    /// the conversation timeline.
    func setSuspended(_ suspended: Bool) {
        lock.lock()
        let changed = isSuspended != suspended
        isSuspended = suspended
        let last = (changed && suspended && isRunning) ? segmenter.finish() : nil
        let continuation = self.continuation
        lock.unlock()
        if let last {
            continuation?.yield(Self.stamp(last, config: config))
        }
    }

    /// Runs on the audio thread.
    func process(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let wanted = isRunning && !isSuspended
        let converter = self.converter
        let targetFormat = self.targetFormat
        let ratio = 16_000.0 / inputSampleRate
        lock.unlock()

        guard wanted, let converter, let targetFormat else { return }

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
        guard let data = output.floatChannelData?[0], output.frameLength > 0 else { return }
        let samples = UnsafeBufferPointer(start: data, count: Int(output.frameLength))

        lock.lock()
        // Capture may have stopped while this buffer was being converted.
        let finished = (isRunning && !isSuspended) ? segmenter.append(samples) : []
        let continuation = self.continuation
        lock.unlock()

        for utterance in finished {
            continuation?.yield(Self.stamp(utterance, config: config))
        }
    }

    /// Works out when the utterance began from the moment it was handed over.
    private static func stamp(_ utterance: YapUtterance, config: YapUtteranceSegmenterConfig) -> YapCapturedUtterance {
        // An utterance that ended on a pause is handed over once the pause has run its
        // length; the short pad of quiet kept at its end is already part of its duration.
        let waited = utterance.reason == .silence ? max(0, config.silenceToFlush - config.trailingPad) : 0
        return YapCapturedUtterance(
            utterance: utterance,
            startedAt: Date().addingTimeInterval(-(utterance.duration + waited))
        )
    }
}

/// Apple's speech recognizer for one finished utterance, strictly on-device. Used when
/// Parakeet is not on this iPhone, or fails.
enum YapUtteranceRecognizer {
    /// Resumes a continuation once, whichever of the recognizer and the timeout gets there first.
    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<String?, Never>?
        private var task: SFSpeechRecognitionTask?

        init(_ continuation: CheckedContinuation<String?, Never>) {
            self.continuation = continuation
        }

        func track(_ task: SFSpeechRecognitionTask) {
            lock.lock()
            self.task = task
            lock.unlock()
        }

        func give(_ text: String?) {
            lock.lock()
            let continuation = self.continuation
            self.continuation = nil
            task = nil
            lock.unlock()
            continuation?.resume(returning: text)
        }

        /// The recognizer took too long: stop it and answer with nothing.
        func giveUp() {
            lock.lock()
            let task = self.task
            lock.unlock()
            task?.cancel()
            give(nil)
        }
    }

    /// Whether utterances can be recognized without anything leaving the iPhone.
    static var isAvailable: Bool {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { return false }
        guard let recognizer = makeRecognizer() else { return false }
        return recognizer.isAvailable && recognizer.supportsOnDeviceRecognition
    }

    private static func makeRecognizer() -> SFSpeechRecognizer? {
        SFSpeechRecognizer(locale: Locale(identifier: "en-US")) ?? SFSpeechRecognizer()
    }

    /// Returns `nil` when on-device recognition is not available or nothing was recognized.
    static func transcribe(_ utterance: YapUtterance, timeout: TimeInterval = 20) async -> String? {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              let recognizer = makeRecognizer(),
              recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition,
              !utterance.samples.isEmpty,
              let format = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32,
                  sampleRate: utterance.sampleRate,
                  channels: 1,
                  interleaved: false
              ),
              let buffer = AVAudioPCMBuffer(
                  pcmFormat: format,
                  frameCapacity: AVAudioFrameCount(utterance.samples.count)
              ),
              let channel = buffer.floatChannelData?[0]
        else { return nil }

        utterance.samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress {
                channel.update(from: base, count: source.count)
            }
        }
        buffer.frameLength = AVAudioFrameCount(utterance.samples.count)

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        // Audio is never sent to Apple: if this iPhone cannot recognize it, it is skipped.
        request.requiresOnDeviceRecognition = true
        request.append(buffer)
        request.endAudio()

        let text = await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            let answer = Answer(continuation)
            answer.track(recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    answer.give(result.bestTranscription.formattedString)
                } else if error != nil {
                    // "No speech detected" lands here too.
                    answer.give(nil)
                }
            })
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                answer.giveUp()
            }
        }
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}
