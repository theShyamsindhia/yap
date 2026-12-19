import Foundation

/// Shared live/file biasing. A file has no frontmost app, screen text or voice-command actions.
extension ScreenVocabulary {
    static func alwaysTerms(configured: [String], speakers: [String], learned: LearnedRules) -> [String] {
        Vocabulary.appendingSpeakerNames(speakers + learned.alwaysTerms, to: configured)
    }

    func acousticSpecs(learned: LearnedRules) -> [VocabTermSpec] {
        // Preserve learned aliases and context-only guards even if the same term is also configured.
        let learnedSpecs = Array(learned.vocabSpecs.suffix(40))
        let keys = Set(learnedSpecs.map { $0.text.lowercased() })
        let others = terms.filter { !keys.contains($0.lowercased()) }
            .prefix(max(0, Vocabulary.maxTerms - learnedSpecs.count))
            .map { VocabTermSpec(text: $0) }
        return learnedSpecs + others
    }
}

struct FileTranscription {
    let learned: LearnedRules
    let vocabulary: ScreenVocabulary?
    let specs: [VocabTermSpec]
    let names: IsolatedName?
    let replacements: DictationReplacements

    init(config: Config, arguments: [String], extra: [String],
         loadLearned: () -> LearnedRules = {
             var store = LearnedStore.load()
             store.prune()
             return LearnedRules(entries: store.entries)
         },
         loadSpeakers: () -> [String] = {
             Vocabulary.speakerNameTerms(from: SpeakerVoiceprintStore.load().map(\.name))
         },
         loadPersonal: () -> [String] = { PersonalVocabularyCache.shared.reloadNow() }) {
        let raw = arguments.contains("--raw")
        let rules = raw || arguments.contains("--no-learned") ? LearnedRules.empty : loadLearned()
        learned = rules
        replacements = DictationReplacements(raw ? [:] : config.effectiveReplacements)
        // Match live dictation's opt-out. Supplying a hint alone must not turn on personal sources.
        let inherit = !raw && (config.usesVocabulary || !rules.vocabSpecs.isEmpty)
        let configured = Vocabulary.appendingSpeakerNames(raw ? [] : config.vocabulary, to: extra)
        names = configured.isEmpty ? nil : IsolatedName(vocabulary: configured, commands: [])
        guard inherit || !extra.isEmpty else {
            vocabulary = nil
            specs = []
            return
        }
        let always = ScreenVocabulary.alwaysTerms(
            configured: configured, speakers: inherit ? loadSpeakers() : [], learned: rules)
        let context = ScreenVocabulary(texts: [], always: always, personal: inherit ? loadPersonal() : [])
        vocabulary = context
        // Explicit-only invocations retain their previous acoustic hint set, including --raw --vocab.
        specs = inherit ? context.acousticSpecs(learned: rules).filter { !$0.text.contains(where: \.isNumber) }
            : extra.filter { !$0.contains(where: \.isNumber) }.prefix(Vocabulary.maxTerms).map { VocabTermSpec(text: $0) }
    }
}

/// Compile once for repeated takes or benchmark runs. Replacements are literal, longest phrase first.
struct DictationReplacements {
    let source: [String: String]
    private let compiled: [(NSRegularExpression, String)]

    init(_ replacements: [String: String]) {
        source = replacements
        compiled = replacements.filter { !$0.key.isEmpty }.sorted { $0.key.count > $1.key.count }
            .compactMap { phrase, replacement in
                let pattern = "\\b" + NSRegularExpression.escapedPattern(for: phrase) + "\\b"
                guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
                return (regex, NSRegularExpression.escapedTemplate(for: replacement))
            }
    }

    func apply(to input: String) -> String {
        compiled.reduce(input) { text, entry in
            entry.0.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: entry.1)
        }
    }
}
