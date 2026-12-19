import Foundation
import YapCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Stage 5 of the dictation pipeline: Apple's on-device language model, asked to lightly
/// polish a dictation with exactly the prompt and few-shot examples Yap for Mac uses
/// (`YapDictationRewriter`).
///
/// It only produces an answer. Whether the answer is used is decided in YapCore, by
/// `YapDictationRewriter.validate`: anything but `.accept` and the text from the earlier
/// stages is kept as it was. Nothing leaves the iPhone, and nothing that was said is logged.
enum YapOnDeviceRewriter {
    /// A dictation is never held up longer than this waiting for the model.
    static let timeout: TimeInterval = 2.5

    /// Whether the model can be used right now, for Settings and the diagnostic log.
    static var availability: YapLanguageModelAvailability {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return .available
            case .unavailable(.deviceNotEligible):
                return .deviceNotEligible
            case .unavailable(.appleIntelligenceNotEnabled):
                return .notEnabled
            case .unavailable(.modelNotReady):
                return .modelNotReady
            @unknown default:
                return .unknown
            }
        }
        #endif
        return .unsupportedOS
    }

    /// Gets the model into memory while the user is still talking, so the polish at the end
    /// starts from a warm model. Returns at once; does nothing when there is no model.
    static func prewarm() {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            guard case .available = SystemLanguageModel.default.availability else { return }
            Task.detached(priority: .utility) {
                let session = makeSession(system: YapDictationRewriter.systemPrompt, examples: YapDictationRewriter.fewShotMessages)
                session.prewarm()
                // Held briefly: the model is released again when nothing is using it.
                try? await Task.sleep(for: .seconds(20))
                withExtendedLifetime(session) {}
            }
        }
        #endif
    }

    /// Asks the model for its answer to `request`, giving up after `timeout`.
    static func respond(to request: YapDictationRewriter.Request) async -> YapRewriteResponse {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            guard case .available = SystemLanguageModel.default.availability else { return .unavailable }
            return await race(request)
        }
        #endif
        return .unavailable
    }

    #if canImport(FoundationModels)
    /// The Mac's chat transcript, turn for turn: the system prompt as instructions, then each
    /// few-shot example as a prompt and the answer it should get.
    @available(iOS 26.0, *)
    private static func makeSession(system: String, examples: [[String: String]]) -> LanguageModelSession {
        var entries: [Transcript.Entry] = [
            .instructions(Transcript.Instructions(
                segments: [.text(Transcript.TextSegment(content: system))],
                toolDefinitions: []
            ))
        ]
        for example in examples {
            guard let content = example["content"] else { continue }
            let segment = Transcript.Segment.text(Transcript.TextSegment(content: content))
            if example["role"] == "assistant" {
                entries.append(.response(Transcript.Response(assetIDs: [], segments: [segment])))
            } else {
                entries.append(.prompt(Transcript.Prompt(segments: [segment])))
            }
        }
        return LanguageModelSession(model: .default, tools: [], transcript: Transcript(entries: entries))
    }

    /// Whichever comes first: the model's answer, or the timeout.
    @available(iOS 26.0, *)
    private static func race(_ request: YapDictationRewriter.Request) async -> YapRewriteResponse {
        let answer = OneAnswer()
        let generation = Task.detached(priority: .userInitiated) {
            let session = makeSession(system: request.system, examples: request.examples)
            // Greedy decoding: the Mac asks for temperature 0. The same text always gets the
            // same polish, and the model has no room to be creative.
            let options = GenerationOptions(
                samplingMode: .greedy,
                temperature: nil,
                maximumResponseTokens: request.maxTokens
            )
            do {
                let response = try await session.respond(to: request.prompt, options: options)
                answer.give(.text(response.content))
            } catch {
                answer.give(Task.isCancelled ? .timedOut : .failed)
            }
        }
        let timer = Task.detached {
            try? await Task.sleep(for: .milliseconds(Int(timeout * 1000)))
            guard !Task.isCancelled else { return }
            answer.give(.timedOut)
            generation.cancel()
        }
        let response = await withTaskCancellationHandler {
            await answer.wait()
        } onCancel: {
            generation.cancel()
            answer.give(.timedOut)
        }
        timer.cancel()
        return response
    }
    #endif
}

/// Hands over the first answer it is given and ignores the rest, so the model and the
/// timeout can both try to finish the same wait.
private final class OneAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var value: YapRewriteResponse?
    private var continuation: CheckedContinuation<YapRewriteResponse, Never>?

    func give(_ response: YapRewriteResponse) {
        lock.lock()
        guard value == nil else {
            lock.unlock()
            return
        }
        value = response
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(returning: response)
    }

    func wait() async -> YapRewriteResponse {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let value {
                lock.unlock()
                continuation.resume(returning: value)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }
}
