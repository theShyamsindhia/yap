import Foundation

/// Local-first dictation formatter and disfluency cleaner for Yap iOS.
/// Performs filler removal, spoken self-repair cleanup, vocabulary normalization,
/// snippet expansion, smart punctuation, and sentence capitalization offline.
public struct YapTextFormatter: Sendable {
    public init() {}

    public func format(
        _ rawText: String,
        config: YapFormattingConfig = YapFormattingConfig(),
        vocabulary: [YapVocabularyEntry] = [],
        snippets: [YapSnippet] = []
    ) -> String {
        var text = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !text.isEmpty else { return "" }

        // Deleted entries are kept as sync tombstones and must never be applied.
        let vocabulary = vocabulary.filter { !$0.isDeleted }
        let snippets = snippets.filter { !$0.isDeleted }

        // 1. Exact snippet trigger match takes priority before other rewrites.
        if let expanded = matchWholeSnippet(text, snippets: snippets) {
            return expanded
        }

        // 2. Spoken self-repair cleanup ("meet at 3 wait no 4" -> "meet at 4").
        if config.cleanSelfRepairs {
            text = applySelfRepairs(text)
        }

        // 3. Disfluency & filler word removal.
        if config.removeFillerWords {
            text = removeFillers(text)
            text = collapseStutters(text)
        }

        // 4. Inline snippet replacements for multi-word triggers inside a sentence.
        text = applyInlineSnippets(text, snippets: snippets)

        // 5. Personal vocabulary normalization.
        text = applyVocabulary(text, vocabulary: vocabulary)

        // 6. Clean whitespace & punctuation spacing.
        text = normalizeWhitespaceAndPunctuation(text)

        guard !text.isEmpty else { return "" }

        // 7. Auto-capitalization.
        if config.autoCapitalize {
            text = applyAutoCapitalization(text)
        }

        // 8. Smart terminal punctuation.
        if config.smartPunctuation {
            text = applySmartPunctuation(text)
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Snippets

    private func matchWholeSnippet(_ text: String, snippets: [YapSnippet]) -> String? {
        let normalized = text
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .lowercased()
        guard !normalized.isEmpty else { return nil }

        for snippet in snippets {
            let trigger = snippet.trigger
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if !trigger.isEmpty && normalized == trigger {
                return snippet.expansion
            }
        }
        return nil
    }

    private func applyInlineSnippets(_ text: String, snippets: [YapSnippet]) -> String {
        var output = text
        let sorted = snippets
            .filter { !$0.trigger.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.trigger.count > $1.trigger.count }

        for snippet in sorted {
            let escaped = NSRegularExpression.escapedPattern(for: snippet.trigger.trimmingCharacters(in: .whitespacesAndNewlines))
            let pattern = #"(?i)\b"# + escaped + #"\b"#
            output = replaceRegex(pattern, in: output, with: snippet.expansion)
        }
        return output
    }

    // MARK: - Self Repairs

    private func applySelfRepairs(_ text: String) -> String {
        var output = text

        // Full restart markers: drop everything in the current sentence before the marker.
        let restartMarkers = [
            "scratch that",
            "never mind",
            "nevermind",
            "forget that",
            "start over"
        ]
        for marker in restartMarkers {
            let pattern = #"(?i)(?:^|[.!?]\s+)[^.!?]*?\b"# + NSRegularExpression.escapedPattern(for: marker) + #"\b[,:\s-]*"#
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(output.startIndex..., in: output)
                let matches = regex.matches(in: output, range: range)
                for match in matches.reversed() {
                    guard let swiftRange = Range(match.range, in: output) else { continue }
                    let matchedText = String(output[swiftRange])
                    let leadingPunctuation = matchedText.first.flatMap { ".!?".contains($0) ? "\($0) " : nil } ?? ""
                    output.replaceSubrange(swiftRange, with: leadingPunctuation)
                }
            }
        }

        // Local correction markers: "at 3 pm wait no 4 pm" -> "at 4 pm", "send to Bob I meant Sarah" -> "send to Sarah"
        let localMarkers = [
            "wait no",
            "no wait",
            "actually no",
            "i meant",
            "or rather"
        ]
        for marker in localMarkers {
            let escaped = NSRegularExpression.escapedPattern(for: marker)
            // Replace the 1-2 words (including numbers/times like "3 pm") immediately preceding the marker.
            let pattern = #"(?i)\b(?:\d+(?::\d+)?\s*(?:am|pm)|[a-z0-9'-]+(?:\s+(?:am|pm))?)[,\s]+(?:\b"# + escaped + #"\b)[,:\s-]*"#
            output = replaceRegex(pattern, in: output, with: "")
            // If marker still remains at start or after punctuation, strip marker cleanly.
            let leftoverPattern = #"(?i)\b"# + escaped + #"\b[,:\s-]*"#
            output = replaceRegex(leftoverPattern, in: output, with: "")
        }

        return output
    }

    // MARK: - Filler Removal & Stutters

    private func removeFillers(_ text: String) -> String {
        var output = text

        // Multi-word hesitation phrases.
        let multiWordFillers = [
            "you know",
            "i mean",
            "kind of like",
            "sort of like"
        ]
        for phrase in multiWordFillers {
            let escaped = NSRegularExpression.escapedPattern(for: phrase)
            let pattern = #"(?i)(?:^|(?<=[\s,]))"# + escaped + #"(?:,\s*|\s+|$)"#
            output = replaceRegex(pattern, in: output, with: " ")
        }

        // Pure vocal fillers.
        let vocalPattern = #"(?i)(?:^|(?<=[\s,(\-]))(?:u+m+|u+h+|e+r+m*|a+h+|h+m+)(?:[,\s]+|$)"#
        output = replaceRegex(vocalPattern, in: output, with: " ")

        // Hesitant filler "like" surrounded by commas, at sentence start followed by comma, or before another filler/pause.
        output = replaceRegex(#"(?i)(?:^|(?<=[.!?]\s))like,\s+"#, in: output, with: "")
        output = replaceRegex(#"(?i),\s*like,\s*"#, in: output, with: ", ")
        output = replaceRegex(#"(?i)\s+like,\s+"#, in: output, with: " ")

        return output
    }

    private func collapseStutters(_ text: String) -> String {
        // Collapse immediate consecutive duplicate words ("the the", "I I", "we we").
        var output = text
        let pattern = #"(?i)\b([a-z']+)\s+\1\b"#
        for _ in 0..<3 {
            let next = replaceRegex(pattern, in: output, with: "$1")
            if next == output { break }
            output = next
        }
        return output
    }

    // MARK: - Vocabulary

    private func applyVocabulary(_ text: String, vocabulary: [YapVocabularyEntry]) -> String {
        var output = text
        let sorted = vocabulary
            .filter {
                !$0.spokenForm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                !$0.replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            .sorted { $0.spokenForm.count > $1.spokenForm.count }

        for entry in sorted {
            let spoken = entry.spokenForm.trimmingCharacters(in: .whitespacesAndNewlines)
            let escaped = NSRegularExpression.escapedPattern(for: spoken)
            let pattern = #"(?i)\b"# + escaped + #"\b"#
            output = replaceRegex(pattern, in: output, with: entry.replacement)
        }
        return output
    }

    // MARK: - Whitespace, Capitalization & Punctuation

    private func normalizeWhitespaceAndPunctuation(_ text: String) -> String {
        var output = text
        output = replaceRegex(#"[ \t]{2,}"#, in: output, with: " ")
        output = replaceRegex(#"\s+([,.;:!?])"#, in: output, with: "$1")
        // Insert missing space after comma/semicolon/exclamation/question, preserving emails/URLs/domains.
        output = replaceRegex(#"([,;!?])([^\s\d.,!?;:'"\)\]\/])"#, in: output, with: "$1 $2")
        output = replaceRegex(#"^[,;:\s]+"#, in: output, with: "")
        output = replaceRegex(#",\s*([.!?])"#, in: output, with: "$1")
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func applyAutoCapitalization(_ text: String) -> String {
        var chars = Array(text)
        var shouldCapitalize = true

        for i in chars.indices {
            let ch = chars[i]
            if shouldCapitalize && ch.isLetter {
                let upper = String(ch).uppercased()
                if let first = upper.first {
                    chars[i] = first
                }
                shouldCapitalize = false
            } else if ch == "!" || ch == "?" || ch == "\n" {
                shouldCapitalize = true
            } else if ch == "." {
                // Only capitalize after a period if followed by whitespace/newline (not inside emails/URLs).
                let nextIndex = i + 1
                if nextIndex < chars.count && (chars[nextIndex].isWhitespace || chars[nextIndex].isNewline) {
                    shouldCapitalize = true
                }
            } else if !ch.isWhitespace && ch != "\"" && ch != "'" && ch != "(" {
                shouldCapitalize = false
            }
        }

        var output = String(chars)
        // Capitalize standalone pronoun "i" and contractions "i'm", "i'll", "i've", "i'd".
        output = replaceRegex(#"\bi\b"#, in: output, with: "I")
        output = replaceRegex(#"\bi'(m|ll|ve|d)\b"#, in: output, with: "I'$1")
        return output
    }

    private func applySmartPunctuation(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return "" }
        if ".!?\"')]:".contains(last) {
            return trimmed
        }

        // Check if the final sentence looks like a question.
        let lastSentence = trimmed
            .components(separatedBy: CharacterSet(charactersIn: ".!?\n"))
            .last?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? trimmed.lowercased()

        let questionStarters = [
            "who ", "what ", "where ", "when ", "why ", "how ",
            "is ", "are ", "was ", "were ", "can ", "could ",
            "would ", "should ", "do ", "does ", "did ", "will ", "have ", "has "
        ]
        if questionStarters.contains(where: { lastSentence.hasPrefix($0) }) {
            return trimmed + "?"
        }

        // Only add a period if there are at least 3 words (avoid over-punctuating single-word inputs).
        let words = trimmed.split(whereSeparator: { $0.isWhitespace })
        if words.count >= 3 {
            return trimmed + "."
        }
        return trimmed
    }

    private func replaceRegex(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return text
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }
}
