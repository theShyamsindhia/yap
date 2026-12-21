import Foundation

// MARK: - Injected sources

/// The spell checker the corrector asks. The extension plugs the system text checker in
/// here; tests use a fixed dictionary so every result is deterministic.
public protocol YapSpellChecking {
    func isMisspelled(_ word: String, language: String) -> Bool
    /// Likely intended words, most likely first.
    func guesses(forWord word: String, language: String) -> [String]
    /// Words that begin with `partial`, most likely first.
    func completions(forPartialWord partial: String, language: String) -> [String]
}

/// One `UILexicon` entry: a contact name, or a text replacement and what it expands to.
public struct YapSupplementaryLexiconEntry: Equatable, Hashable, Sendable {
    public var userInput: String
    public var documentText: String

    public init(userInput: String, documentText: String) {
        self.userInput = userInput
        self.documentText = documentText
    }
}

// MARK: - QuickType bar

/// One candidate in the QuickType bar.
public struct YapQuickTypeCandidate: Equatable, Hashable, Sendable {
    public enum Kind: String, Sendable {
        /// What was typed, kept exactly as it is.
        case verbatim
        /// The word an automatic replacement took the place of.
        case undo
        case correction
        case completion
        case contraction
        case textReplacement
        case learnedTerm
        case nextWord
        /// A word a swipe could have been. The one that went in is marked
        /// `willAutoApply`; a tap on another puts it in that one's place.
        case glide
        /// The Undo pill after a swipe left from Delete: `text` is everything the swipe
        /// took out, and a tap puts it back.
        case restoreDeleted
    }

    /// What tapping the candidate puts in the text.
    public var text: String
    /// What the bar shows. The verbatim candidate is shown in quotation marks.
    public var displayText: String
    public var kind: Kind
    /// Space or punctuation will apply this candidate. The bar highlights it.
    public var willAutoApply: Bool

    public init(text: String, displayText: String? = nil, kind: Kind, willAutoApply: Bool = false) {
        self.text = text
        self.displayText = displayText ?? text
        self.kind = kind
        self.willAutoApply = willAutoApply
    }
}

/// The three slots of the QuickType bar (spec section 3.6.1).
public struct YapQuickTypeBarState: Equatable, Sendable {
    /// Always three: verbatim or undo, the top candidate, the second candidate or next word.
    public var slots: [YapQuickTypeCandidate?]
    /// Predictions are not allowed in this field. The bar shows Yap's own controls instead.
    public var isSuppressed: Bool

    public init(
        verbatim: YapQuickTypeCandidate? = nil,
        primary: YapQuickTypeCandidate? = nil,
        secondary: YapQuickTypeCandidate? = nil,
        isSuppressed: Bool = false
    ) {
        slots = [verbatim, primary, secondary]
        self.isSuppressed = isSuppressed
    }

    /// Slot 0: the typed token, or the word to restore.
    public var verbatim: YapQuickTypeCandidate? { slots[0] }
    /// Slot 1: the best correction or completion.
    public var primary: YapQuickTypeCandidate? { slots[1] }
    /// Slot 2: the second candidate, or a next-word prediction.
    public var secondary: YapQuickTypeCandidate? { slots[2] }

    public var isEmpty: Bool {
        slots.allSatisfy { $0 == nil }
    }

    /// A bar the typing engine put up by itself, not one worked out from the text: a
    /// swiped word's alternates, or the Undo pill after a Delete swipe.
    public var isPinned: Bool {
        slots.contains { $0?.kind == .glide || $0?.kind == .restoreDeleted }
    }

    /// The Undo pill, when that is what the bar is showing.
    public var restoreCandidate: YapQuickTypeCandidate? {
        slots.compactMap { $0 }.first { $0.kind == .restoreDeleted }
    }

    public static let empty = YapQuickTypeBarState()
    public static let suppressed = YapQuickTypeBarState(isSuppressed: true)
}

/// What the accessory bar above the keys shows: QuickType, or Yap's own controls.
///
/// Yap's Voice, Catch-Up and Snippets controls take the bar over only while they have
/// something to show, or where there is nothing to predict (spec section 3.6.1).
public enum YapAccessoryBarContent: Equatable, Sendable {
    /// What Yap's own surfaces are doing.
    public enum Activity: String, Sendable {
        case idle
        /// Recording a dictation.
        case capturing
        /// Waiting for a transcript or a result.
        case pending
        /// Showing a result the user has not dismissed.
        case result
    }

    public enum Reason: String, Sendable {
        case capturing
        case pending
        case result
        /// A secure or restricted field: nothing is predicted and nothing typed is read.
        case privacyRestricted
        /// Predictions are allowed here but there are none to show.
        case noPredictions
    }

    /// The three QuickType slots, with a compact Yap toggle at the edge of the bar.
    case quickType(YapQuickTypeBarState)
    /// Yap's controls across the whole bar.
    case yapControls(Reason)

    /// Decides what the bar shows. Capture comes first, then a pending request, then a
    /// result; after those a field that allows no predictions, and an empty bar.
    public static func resolve(
        activity: Activity,
        quickType: YapQuickTypeBarState,
        policy: YapKeyboardPrivacyPolicy
    ) -> YapAccessoryBarContent {
        switch activity {
        case .capturing: return .yapControls(.capturing)
        case .pending: return .yapControls(.pending)
        case .result: return .yapControls(.result)
        case .idle: break
        }
        if policy.isRestricted { return .yapControls(.privacyRestricted) }
        if !policy.allowsPredictions || quickType.isSuppressed || quickType.isEmpty {
            return .yapControls(.noPredictions)
        }
        return .quickType(quickType)
    }

    /// The compact Yap toggle stays at the edge of the bar while QuickType has the rest.
    public var showsCompactYapToggle: Bool {
        if case .quickType = self { return true }
        return false
    }
}

// MARK: - Correction inputs and outputs

/// The run of letters and apostrophes that ends at the cursor.
public struct YapTypedToken: Equatable, Sendable {
    public var text: String
    /// Everything before the token.
    public var prefix: String

    public var precedingCharacter: Character? { prefix.last }
}

/// What the corrector needs to know about the moment a word is finished or a bar is drawn.
public struct YapCorrectorContext: Sendable {
    /// The effective text before the cursor.
    public var contextBefore: String
    /// The first character of `contextBefore` is the first character of the field.
    public var startsAtFieldStart: Bool
    public var isCapsLockActive: Bool
    /// Contractions are written with `’` rather than `'`.
    public var prefersCurlyApostrophe: Bool
    public var traits: YapTextFieldTraits
    public var policy: YapKeyboardPrivacyPolicy
    /// The automatic replacement the next Backspace would take back, if any.
    public var pendingUndo: LastAutoReplacement?

    public init(
        contextBefore: String,
        startsAtFieldStart: Bool = false,
        isCapsLockActive: Bool = false,
        prefersCurlyApostrophe: Bool = false,
        traits: YapTextFieldTraits = YapTextFieldTraits(),
        policy: YapKeyboardPrivacyPolicy? = nil,
        pendingUndo: LastAutoReplacement? = nil
    ) {
        self.contextBefore = contextBefore
        self.startsAtFieldStart = startsAtFieldStart
        self.isCapsLockActive = isCapsLockActive
        self.prefersCurlyApostrophe = prefersCurlyApostrophe
        self.traits = traits
        self.policy = policy ?? traits.policy
        self.pendingUndo = pendingUndo
    }
}

/// A replacement that will be applied when the word is finished.
public struct YapCorrectionDecision: Equatable, Sendable {
    public enum Source: String, Sendable {
        case textReplacement
        case standaloneI
        /// A name or brand term typed in lowercase, restored to its own capitals.
        case lexiconCasing
        case contraction
        case spellChecker
    }

    public var original: String
    public var replacement: String
    public var source: Source
    public var score: Double
    public var margin: Double

    public var replacementKind: LastAutoReplacement.ReplacementKind {
        source == .textReplacement ? .textReplacement : .correction
    }
}

// MARK: - Keyboard-aware edit distance

/// A weighted edit distance over the QWERTY layout (spec section 3.6.3).
///
/// A slip onto a neighbouring key costs far less than a substitution across the keyboard,
/// and a missing apostrophe costs almost nothing.
public enum YapKeyboardEditDistance {
    public static let adjacentSubstitutionCost = 0.45
    public static let transpositionCost = 0.55
    public static let insertionOrDeletionCost = 0.75
    public static let distantSubstitutionCost = 1.40
    public static let apostropheInsertionCost = 0.20

    /// An automatic correction needs at least this score.
    public static let autoApplyScore = 0.90
    /// Twitter fields ask for more.
    public static let conservativeAutoApplyScore = 0.95
    /// The best guess must beat the runner-up by at least this much.
    public static let autoApplyMargin = 0.20
    /// Only the checker's first guesses are considered, weighted by rank.
    public static let rankFactors = [1.0, 0.85, 0.72]

    private static let keyCenters: [Character: (x: Double, y: Double)] = {
        var centers: [Character: (x: Double, y: Double)] = [:]
        // Each row is centred under the ten keys of the top row.
        let rows: [(keys: String, offset: Double)] = [
            ("qwertyuiop", 0.5), ("asdfghjkl", 1.0), ("zxcvbnm", 2.0)
        ]
        for (row, entry) in rows.enumerated() {
            for (column, key) in entry.keys.enumerated() {
                centers[key] = (Double(column) + entry.offset, Double(row))
            }
        }
        return centers
    }()

    /// Whether two letters sit on neighbouring keys.
    public static func areAdjacent(_ first: Character, _ second: Character) -> Bool {
        guard first != second,
              let a = keyCenters[Character(first.lowercased())],
              let b = keyCenters[Character(second.lowercased())]
        else { return false }
        let dx = a.x - b.x
        let dy = a.y - b.y
        return dx * dx + dy * dy <= 1.45 * 1.45
    }

    /// The cost of turning what was typed into `candidate`. Case and apostrophe style are
    /// ignored.
    public static func cost(typed: String, candidate: String) -> Double {
        let a = Array(normalized(typed))
        let b = Array(normalized(candidate))
        if a == b { return 0 }

        func insertion(_ character: Character) -> Double {
            character == "'" ? apostropheInsertionCost : insertionOrDeletionCost
        }

        var table = Array(repeating: Array(repeating: 0.0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { table[i][0] = Double(i) * insertionOrDeletionCost }
        for j in stride(from: 1, through: b.count, by: 1) {
            table[0][j] = table[0][j - 1] + insertion(b[j - 1])
        }
        for i in stride(from: 1, through: a.count, by: 1) {
            for j in stride(from: 1, through: b.count, by: 1) {
                let typedCharacter = a[i - 1]
                let wanted = b[j - 1]
                let substitution: Double
                if typedCharacter == wanted {
                    substitution = 0
                } else if areAdjacent(typedCharacter, wanted) {
                    substitution = adjacentSubstitutionCost
                } else {
                    substitution = distantSubstitutionCost
                }
                var best = min(
                    table[i - 1][j] + insertionOrDeletionCost,
                    table[i][j - 1] + insertion(wanted),
                    table[i - 1][j - 1] + substitution
                )
                if i > 1, j > 1, typedCharacter == b[j - 2], a[i - 2] == wanted, typedCharacter != wanted {
                    best = min(best, table[i - 2][j - 2] + transpositionCost)
                }
                table[i][j] = best
            }
        }
        return table[a.count][b.count]
    }

    /// The most edit cost a word of this length may carry and still be corrected automatically.
    public static func editLimit(forLength length: Int) -> Double {
        switch length {
        case ..<2: return 0
        case 2: return 0.20
        case 3: return 0.60
        case 4...6: return 0.80
        case 7...9: return 1.25
        default: return 1.50
        }
    }

    /// Confidence from 0 to 1 that a guess is what was meant. It reaches the auto-apply
    /// score only for the checker's first guess, at or under the edit limit for the length.
    public static func score(cost: Double, length: Int, rank: Int) -> Double {
        let limit = editLimit(forLength: length)
        guard limit > 0, rank >= 0, rank < rankFactors.count else { return 0 }
        let ratio = cost / limit
        let spatial = 1 / (1 + 0.11 * ratio * ratio * ratio * ratio)
        return spatial * rankFactors[rank]
    }

    static func normalized(_ word: String) -> String {
        word.lowercased().replacingOccurrences(of: "’", with: "'")
    }
}

// MARK: - Engine

/// The QuickType candidates, the autocorrection gate and the session's suppressed words
/// (spec section 3.6).
///
/// It never touches the text: it says what should replace what, and the session coordinator
/// applies it after checking the shadow buffer. It holds no large lexicon, no embedding and
/// no model. Its sources are the injected spell checker, the supplementary lexicon, Yap's
/// learned corrections (read-only), and two small static tables.
/// The corrector's vocabulary: the supplementary lexicon and Yap's learned corrections,
/// keyed the way the corrector looks them up.
///
/// Built once when either source changes and never changed afterwards, so one instance is
/// shared by the corrector on the main thread and by every copy of it the QuickType queue
/// is handed: a copy of the corrector is one reference, however many names it knows.
final class YapCorrectorTables: Sendable {
    /// Lowercased shortcut to expansion ("omw" to "On my way!").
    let textReplacements: [String: String]
    /// Lowercased name to the name as the user's contacts write it.
    let lexiconTerms: [String: String]
    /// Lowercased intended term to the term as Yap learned it.
    let learnedTerms: [String: String]
    /// Lowercased heard word to the term it stands for, offered but never forced.
    let learnedRewrites: [String: String]

    static let empty = YapCorrectorTables(
        textReplacements: [:], lexiconTerms: [:], learnedTerms: [:], learnedRewrites: [:]
    )

    init(
        textReplacements: [String: String],
        lexiconTerms: [String: String],
        learnedTerms: [String: String],
        learnedRewrites: [String: String]
    ) {
        self.textReplacements = textReplacements
        self.lexiconTerms = lexiconTerms
        self.learnedTerms = learnedTerms
        self.learnedRewrites = learnedRewrites
    }
}

public struct YapKeyboardCorrectorEngine {
    public var spellChecker: any YapSpellChecking
    public var language: String

    /// Everything the corrector knows that does not change from key to key. Replaced whole
    /// when a source changes, never edited in place.
    private var tables = YapCorrectorTables.empty
    /// Words the user restored after a correction. Never corrected again this session.
    public private(set) var sessionSuppressed: Set<String> = []
    private var recentlyAccepted: [String] = []

    private var textReplacements: [String: String] { tables.textReplacements }
    private var lexiconTerms: [String: String] { tables.lexiconTerms }
    private var learnedTerms: [String: String] { tables.learnedTerms }
    private var learnedRewrites: [String: String] { tables.learnedRewrites }

    public init(
        spellChecker: any YapSpellChecking,
        language: String = "en_US",
        lexicon: [YapSupplementaryLexiconEntry] = [],
        learnedCorrections: [YapLearnedCorrection] = []
    ) {
        self.spellChecker = spellChecker
        self.language = language
        updateSupplementaryLexicon(lexicon)
        updateLearnedCorrections(learnedCorrections)
    }

    // MARK: Sources

    /// Replaces the supplementary lexicon: contact names and text replacements.
    public mutating func updateSupplementaryLexicon(_ entries: [YapSupplementaryLexiconEntry]) {
        var textReplacements: [String: String] = [:]
        var lexiconTerms: [String: String] = [:]
        for entry in entries {
            let input = entry.userInput.trimmingCharacters(in: .whitespacesAndNewlines)
            let output = entry.documentText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !input.isEmpty, !output.isEmpty else { continue }
            if Self.normalized(input) == Self.normalized(output) {
                // A name: every word of it is vocabulary, with its own capitals.
                for word in Self.words(in: output) {
                    lexiconTerms[Self.normalized(word)] = word
                }
            } else if !input.contains(where: \.isWhitespace) {
                textReplacements[Self.normalized(input)] = output
            }
        }
        tables = YapCorrectorTables(
            textReplacements: textReplacements,
            lexiconTerms: lexiconTerms,
            learnedTerms: tables.learnedTerms,
            learnedRewrites: tables.learnedRewrites
        )
    }

    /// Replaces Yap's learned corrections. They are only read: the terms the user means are
    /// protected from correction and keep their capitals. Nothing is learned or stored here.
    public mutating func updateLearnedCorrections(_ corrections: [YapLearnedCorrection]) {
        var learnedTerms: [String: String] = [:]
        var learnedRewrites: [String: String] = [:]
        for correction in corrections where correction.isUsable {
            let intended = correction.intended.trimmingCharacters(in: .whitespacesAndNewlines)
            let heard = correction.heard.trimmingCharacters(in: .whitespacesAndNewlines)
            let intendedWords = Self.words(in: intended)
            for word in intendedWords {
                learnedTerms[Self.normalized(word)] = word
            }
            let isSingleWordPair = intendedWords.count == 1 && Self.words(in: heard).count == 1
            if isSingleWordPair, !correction.isContextual,
               correction.confidence >= correction.applyConfidence,
               Self.normalized(heard) != Self.normalized(intended) {
                learnedRewrites[Self.normalized(heard)] = intendedWords[0]
            }
        }
        tables = YapCorrectorTables(
            textReplacements: tables.textReplacements,
            lexiconTerms: tables.lexiconTerms,
            learnedTerms: learnedTerms,
            learnedRewrites: learnedRewrites
        )
    }

    /// The names and terms the user's own vocabulary adds to the dictionary, each as it is
    /// written: contact names and the words Yap has learned. For the glide decoder.
    public var vocabularyTerms: [String] {
        Array(tables.lexiconTerms.values) + Array(tables.learnedTerms.values)
    }

    /// Whether the QuickType queue's copy and this one share one set of tables.
    func sharesTables(with other: YapKeyboardCorrectorEngine) -> Bool {
        tables === other.tables
    }

    // MARK: Session

    /// The user restored this word. It is not corrected again until the session resets.
    public mutating func suppress(_ word: String) {
        let key = Self.normalized(word)
        guard !key.isEmpty else { return }
        sessionSuppressed.insert(key)
    }

    public func isSuppressed(_ word: String) -> Bool {
        sessionSuppressed.contains(Self.normalized(word))
    }

    /// The user accepted this candidate. It is kept in RAM and ranks first among completions.
    public mutating func noteAccepted(_ word: String) {
        let key = Self.normalized(word)
        guard !key.isEmpty else { return }
        recentlyAccepted.removeAll { $0 == key }
        recentlyAccepted.append(key)
        if recentlyAccepted.count > 32 {
            recentlyAccepted.removeFirst(recentlyAccepted.count - 32)
        }
    }

    /// Forgets the suppressed and recently accepted words. Called when the keyboard
    /// disappears and when the document changes.
    public mutating func resetSession() {
        sessionSuppressed = []
        recentlyAccepted = []
    }

    /// Whether a word is one the keyboard should leave alone: in the dictionary, a contact
    /// name, a learned term, a text replacement, or restored by the user.
    public func isKnownWord(_ word: String) -> Bool {
        let key = Self.normalized(word)
        guard !key.isEmpty else { return false }
        if sessionSuppressed.contains(key) || lexiconTerms[key] != nil || learnedTerms[key] != nil
            || textReplacements[key] != nil {
            return true
        }
        return !spellChecker.isMisspelled(word, language: language)
    }

    // MARK: Autocorrection

    /// The replacement to apply now that the word before the cursor is finished, or `nil` to
    /// leave it as typed.
    public func autoCorrection(in context: YapCorrectorContext) -> YapCorrectionDecision? {
        guard let token = Self.trailingToken(in: context.contextBefore) else { return nil }
        return evaluate(token, in: context, includingCandidates: false).decision
    }

    // MARK: QuickType

    /// The three slots for the current text.
    public func barState(in context: YapCorrectorContext) -> YapQuickTypeBarState {
        guard context.policy.allowsPredictions else { return .suppressed }

        if let token = Self.trailingToken(in: context.contextBefore) {
            let evaluation = evaluate(token, in: context, includingCandidates: true)
            let verbatim = YapQuickTypeCandidate(
                text: token.text, displayText: "“\(token.text)”", kind: .verbatim
            )
            return YapQuickTypeBarState(
                verbatim: verbatim,
                primary: evaluation.candidates.first,
                secondary: evaluation.candidates.dropFirst().first
            )
        }

        var undo: YapQuickTypeCandidate?
        if let pending = context.pendingUndo, pending.kind != .suggestion {
            undo = YapQuickTypeCandidate(text: pending.original, kind: .undo)
        }
        let predictions = nextWordCandidates(in: context)
        return YapQuickTypeBarState(
            verbatim: undo ?? predictions.dropFirst(2).first,
            primary: predictions.first,
            secondary: predictions.dropFirst().first
        )
    }

    /// Next-word candidates after a space, from the static table. Empty in a field where
    /// predictions are not allowed, and when the cursor does not follow a space.
    public func nextWordCandidates(in context: YapCorrectorContext) -> [YapQuickTypeCandidate] {
        guard context.policy.allowsNextWordPrediction else { return [] }
        let text = context.contextBefore
        if let last = text.last, !last.isWhitespace { return [] }

        let words: [String]
        if YapAutoCapEvaluator.isSentenceStart(
            contextBefore: text, startsAtFieldStart: context.startsAtFieldStart
        ) {
            words = YapNextWordTable.sentenceStarters
        } else {
            let trimmed = String(text.reversed().drop(while: YapTextClass.isInlineSpace).reversed())
            let previous = Self.trailingToken(in: trimmed)?.text ?? ""
            let known = previous.isEmpty ? [] : YapNextWordTable.predictions(after: previous)
            words = known.isEmpty ? YapNextWordTable.fallback : known
        }
        return words.prefix(3).map { word in
            var shaped = context.isCapsLockActive ? word.uppercased() : word
            shaped = Self.apostrophe(shaped, curly: context.prefersCurlyApostrophe)
            return YapQuickTypeCandidate(text: shaped, kind: .nextWord)
        }
    }

    // MARK: Evaluation

    private struct Evaluation {
        var decision: YapCorrectionDecision?
        var candidates: [YapQuickTypeCandidate] = []
    }

    private struct ScoredGuess {
        var word: String
        var score: Double
    }

    private func evaluate(
        _ token: YapTypedToken,
        in context: YapCorrectorContext,
        includingCandidates: Bool
    ) -> Evaluation {
        let text = token.text
        let key = Self.normalized(text)
        let pattern = Self.casePattern(of: text)
        let policy = context.policy

        var cachedMisspelled: Bool?
        func misspelled() -> Bool {
            if let cachedMisspelled { return cachedMisspelled }
            let value = spellChecker.isMisspelled(text, language: language)
            cachedMisspelled = value
            return value
        }
        var cachedGuesses: [ScoredGuess]?
        func guesses() -> [ScoredGuess] {
            if let cachedGuesses { return cachedGuesses }
            let value = scoredGuesses(for: text)
            cachedGuesses = value
            return value
        }
        func shaped(_ word: String) -> String {
            Self.apostrophe(Self.applying(pattern, to: word), curly: context.prefersCurlyApostrophe)
        }

        let isCorrectable = Self.isCorrectable(token)
            && !YapSmartPunctuationEngine.isCodeLike(contextBefore: context.contextBefore, traits: context.traits)
        let isCapsContext = context.isCapsLockActive
            || context.traits.resolvedAutocapitalization == .allCharacters
            || Self.endsWithAllCapsWord(token.prefix)

        func decide() -> YapCorrectionDecision? {
            guard policy.allowsAutocorrection, isCorrectable, !sessionSuppressed.contains(key) else {
                return nil
            }
            func make(_ replacement: String, _ source: YapCorrectionDecision.Source,
                      score: Double = 1, margin: Double = 1) -> YapCorrectionDecision? {
                guard replacement != text else { return nil }
                return YapCorrectionDecision(
                    original: text, replacement: replacement, source: source, score: score, margin: margin
                )
            }

            if let expansion = textReplacements[key] {
                return make(expansion, .textReplacement)
            }
            // Mixed case is deliberate ("iPhone"), and capitals outside Caps Lock are an acronym.
            if pattern == .mixed { return nil }
            if pattern == .upper, !isCapsContext { return nil }
            if text == "i" { return make("I", .standaloneI) }

            if let canonical = learnedTerms[key] ?? lexiconTerms[key] {
                // A known term is never corrected to something else. Typed in lowercase, and
                // not a word in its own right, it gets its capitals back.
                if pattern == .lower, canonical != text, misspelled() {
                    return make(canonical, .lexiconCasing)
                }
                return nil
            }

            if let contraction = Self.contractions[key] {
                return make(shaped(contraction), .contraction)
            }
            if Self.ambiguousContractions[key] != nil { return nil }
            // Yap knows a term for this word. It is offered in the bar; the checker's guess
            // is not allowed to replace the word with something else in the meantime.
            if learnedRewrites[key] != nil { return nil }

            guard policy.allowsSpellcheckCorrection, text.count >= 3, misspelled() else { return nil }
            // A capitalised word in the middle of a sentence is probably a name.
            if pattern == .title,
               !YapAutoCapEvaluator.isSentenceStart(
                   contextBefore: token.prefix, startsAtFieldStart: context.startsAtFieldStart
               ) {
                return nil
            }

            let ranked = guesses().sorted { $0.score > $1.score }
            guard let best = ranked.first else { return nil }
            let runnerUp = ranked.dropFirst().first?.score ?? 0
            let margin = best.score - runnerUp
            let threshold = policy.usesConservativeCorrection
                ? YapKeyboardEditDistance.conservativeAutoApplyScore
                : YapKeyboardEditDistance.autoApplyScore
            guard best.score >= threshold, margin >= YapKeyboardEditDistance.autoApplyMargin else {
                return nil
            }
            return make(shaped(best.word), .spellChecker, score: best.score, margin: margin)
        }

        var evaluation = Evaluation(decision: decide())
        guard includingCandidates, policy.allowsPredictions else { return evaluation }

        var seen: Set<String> = [text]
        func add(_ word: String, _ kind: YapQuickTypeCandidate.Kind, willAutoApply: Bool = false) {
            guard !word.isEmpty, seen.insert(word).inserted else { return }
            evaluation.candidates.append(
                YapQuickTypeCandidate(text: word, kind: kind, willAutoApply: willAutoApply)
            )
        }

        if let decision = evaluation.decision {
            let kind: YapQuickTypeCandidate.Kind
            switch decision.source {
            case .textReplacement: kind = .textReplacement
            case .contraction: kind = .contraction
            case .lexiconCasing: kind = .learnedTerm
            case .standaloneI, .spellChecker: kind = .correction
            }
            add(decision.replacement, kind, willAutoApply: true)
        }
        if isCorrectable {
            if let expansion = textReplacements[key] { add(expansion, .textReplacement) }
            if let ambiguous = Self.ambiguousContractions[key] { add(shaped(ambiguous), .contraction) }
            if let contraction = Self.contractions[key] { add(shaped(contraction), .contraction) }
            if let canonical = learnedTerms[key] ?? lexiconTerms[key] { add(canonical, .learnedTerm) }
            if let rewrite = learnedRewrites[key] { add(rewrite, .learnedTerm) }
            if context.traits.spellCheckingEnabled, text.count >= 2, misspelled() {
                for guess in guesses().sorted(by: { $0.score > $1.score }) {
                    add(shaped(guess.word), .correction)
                }
            }
        }
        if evaluation.candidates.count < 2 {
            var completions = spellChecker.completions(forPartialWord: text, language: language)
                .filter { $0.count > text.count }
            let recent = recentlyAccepted
            // Recently accepted words first; the checker's order otherwise.
            completions = completions.enumerated().sorted { first, second in
                let a = recent.contains(Self.normalized(first.element))
                let b = recent.contains(Self.normalized(second.element))
                return a == b ? first.offset < second.offset : a
            }.map(\.element)
            for completion in completions.prefix(4) {
                add(shaped(completion), .completion)
            }
        }
        return evaluation
    }

    /// The checker's first three guesses that are single words, scored by keyboard distance
    /// and rank.
    private func scoredGuesses(for text: String) -> [ScoredGuess] {
        let all = spellChecker.guesses(forWord: text, language: language)
        var result: [ScoredGuess] = []
        for (rank, guess) in all.prefix(YapKeyboardEditDistance.rankFactors.count).enumerated() {
            guard !guess.isEmpty,
                  guess.allSatisfy({ $0.isLetter || YapTextClass.isApostrophe($0) }),
                  guess.contains(where: \.isLetter)
            else { continue }
            let cost = YapKeyboardEditDistance.cost(typed: text, candidate: guess)
            result.append(ScoredGuess(
                word: guess,
                score: YapKeyboardEditDistance.score(cost: cost, length: text.count, rank: rank)
            ))
        }
        return result
    }

    // MARK: Tokens and case

    /// The run of letters and apostrophes that ends at the cursor. A leading apostrophe is an
    /// opening quote and is left out. `nil` when the cursor does not follow a letter.
    public static func trailingToken(in text: String) -> YapTypedToken? {
        var start = text.endIndex
        while start > text.startIndex {
            let previous = text.index(before: start)
            let character = text[previous]
            guard character.isLetter || YapTextClass.isApostrophe(character) else { break }
            start = previous
        }
        while start < text.endIndex, YapTextClass.isApostrophe(text[start]) {
            start = text.index(after: start)
        }
        guard start < text.endIndex else { return nil }
        return YapTypedToken(text: String(text[start...]), prefix: String(text[..<start]))
    }

    /// Characters a token may not follow and still be corrected: it is then part of a handle,
    /// a hashtag, a path, a web address or an identifier.
    private static let protectedPrefixes: Set<Character> = [
        "@", "#", "/", "\\", ".", "_", ":", "=", "&", "$", "~", "+", "*", "^", "|", "<", ">", "`"
    ]

    static func isCorrectable(_ token: YapTypedToken) -> Bool {
        guard let last = token.text.last, !YapTextClass.isApostrophe(last),
              token.text.contains(where: \.isLetter)
        else { return false }
        if let preceding = token.precedingCharacter,
           protectedPrefixes.contains(preceding) || preceding.isNumber {
            return false
        }
        return true
    }

    enum CasePattern {
        case lower
        case title
        case upper
        case mixed
    }

    static func casePattern(of word: String) -> CasePattern {
        let letters = word.filter(\.isLetter)
        guard let first = letters.first else { return .lower }
        if letters.allSatisfy(\.isLowercase) { return .lower }
        if letters.count > 1, letters.allSatisfy(\.isUppercase) { return .upper }
        if first.isUppercase, letters.dropFirst().allSatisfy(\.isLowercase) { return .title }
        return .mixed
    }

    static func applying(_ pattern: CasePattern, to word: String) -> String {
        switch pattern {
        case .lower, .mixed:
            return word
        case .upper:
            return word.uppercased()
        case .title:
            guard let first = word.first else { return word }
            return first.uppercased() + word.dropFirst()
        }
    }

    static func apostrophe(_ word: String, curly: Bool) -> String {
        curly
            ? word.replacingOccurrences(of: "'", with: "’")
            : word.replacingOccurrences(of: "’", with: "'")
    }

    static func normalized(_ word: String) -> String {
        YapKeyboardEditDistance.normalized(word)
    }

    /// The words of a name or term, without the punctuation around them.
    static func words(in text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).compactMap { piece in
            let word = piece.trimmingCharacters(in: .punctuationCharacters)
            return word.isEmpty ? nil : word
        }
    }

    /// Whether the last word before the token is written in capitals: the user is shouting,
    /// so capitals here are not an acronym.
    static func endsWithAllCapsWord(_ prefix: String) -> Bool {
        guard let word = prefix.split(whereSeparator: \.isWhitespace).last else { return false }
        let letters = word.filter(\.isLetter)
        return letters.count >= 2 && letters.allSatisfy(\.isUppercase)
    }

    // MARK: Contractions

    /// Apostrophe-drop forms that mean one thing only. Always corrected.
    public static let contractions: [String: String] = [
        "im": "I'm", "ive": "I've", "dont": "don't", "cant": "can't", "wont": "won't",
        "didnt": "didn't", "doesnt": "doesn't", "isnt": "isn't", "arent": "aren't",
        "wasnt": "wasn't", "werent": "weren't", "hasnt": "hasn't", "havent": "haven't",
        "hadnt": "hadn't", "couldnt": "couldn't", "wouldnt": "wouldn't", "shouldnt": "shouldn't",
        "mustnt": "mustn't", "youre": "you're", "theyre": "they're", "thats": "that's",
        "whats": "what's", "heres": "here's", "theres": "there's", "wheres": "where's",
        "youve": "you've", "theyve": "they've", "weve": "we've", "youll": "you'll",
        "theyll": "they'll", "itll": "it'll", "youd": "you'd", "theyd": "they'd",
        "couldve": "could've", "wouldve": "would've", "shouldve": "should've", "aint": "ain't"
    ]

    /// Forms that are words in their own right. Offered in the bar, never applied unasked.
    public static let ambiguousContractions: [String: String] = [
        "its": "it's", "were": "we're", "well": "we'll", "ill": "I'll", "id": "I'd",
        "shell": "she'll", "hell": "he'll", "wed": "we'd", "shed": "she'd", "lets": "let's"
    ]
}
