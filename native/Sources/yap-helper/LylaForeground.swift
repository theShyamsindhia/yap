import Foundation

/// A second look at a short, noisy take. Keep every sample, including pre-roll,
/// pauses and the end. Never extract a command from a longer recognized sentence.
enum LylaForeground {
    /// These isolated decodes may be Helium. Never execute an alias. Retry
    /// once with 40 ms of leading silence and require the exact approved name.
    static func heliumRetry(_ first: String, commands: [EventHook], count: Int) -> String? {
        guard count <= 6 * TwoStageSpeechGate.chunkSamples,
              let word = LylaMatcher.normalizedPhrase(first),
              ["илим", "илем", "ilium", "iliam", "hilium", "hillium"].contains(word) else { return nil }
        return commands.first {
            guard let t = $0.lyla, t.isSingleWordLauncher, t.speaker != nil else { return false }
            return t.phrase.lowercased() == "helium" && t.value.lowercased() == "helium"
        }?.id
    }

    static func canRetry(_ first: String) -> Bool {
        let word = first.trimmingCharacters(in: .whitespacesAndNewlines)
        if word.isEmpty { return true }
        guard let normalized = LylaMatcher.normalizedPhrase(word) else { return false }
        return !normalized.contains(" ") && !["nope", "negative", "cancel", "halt", "abort"].contains(normalized)
    }

    static func accepts(_ trigger: LylaTrigger, transcript: String) -> Bool {
        guard trigger.mode == .exact, !trigger.requiresWake,
              let phrase = LylaMatcher.normalizedPhrase(trigger.phrase),
              phrase == LylaMatcher.normalizedPhrase(transcript) else { return false }
        return trigger.isSingleWordLauncher ||
            (trigger.action == .narrateScreen && phrase.split(separator: " ").count == 2)
    }

    /// Downward expansion, only with sustained background AND a distinct foreground.
    /// Use the adjacent frames to preserve weak consonants and ramp gain over 20 ms.
    static func enhance(_ samples: [Float]) -> [Float]? {
        guard (8_000...64_000).contains(samples.count) else { return nil }
        let frame = 320
        let levels: [Float] = stride(from: 0, to: samples.count, by: frame).map { start in
            let part = samples[start..<min(start + frame, samples.count)]
            return sqrt(part.reduce(Float(0)) { $0 + $1 * $1 } / Float(part.count))
        }
        guard levels.allSatisfy(\.isFinite) else { return nil }
        let sorted = levels.sorted()
        let floor = sorted[sorted.count / 3]
        let peak = sorted[sorted.count * 95 / 100]
        guard floor > 0.002, peak >= max(floor * 2.8, 0.015) else { return nil }
        let threshold = max(floor * 2.2, peak * 0.55)
        var output = samples
        var last: Float = 0.1
        for i in levels.indices {
            let loudest = levels[max(i - 1, 0)...min(i + 1, levels.count - 1)].max() ?? 0
            let ratio = loudest / threshold
            let gain = max(0.1, min(1, ratio * ratio * ratio))
            for j in i * frame..<min((i + 1) * frame, samples.count) {
                output[j] *= last + (gain - last) * Float(j % frame) / Float(frame)
            }
            last = gain
        }
        return output
    }
}
