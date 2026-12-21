import UIKit
import YapCore

/// The system spell checker, behind the protocol the corrector asks.
///
/// One `UITextChecker` is made the first time a word is checked and kept. It is used from
/// two places: the serial queue that works out the QuickType bar, and the main thread at
/// the moment a word is finished by Space or punctuation. A gate lets only one of them in
/// at a time. The background queue waits as long as it must; the main thread waits no
/// longer than `mainThreadBudget`, and a word it could not check in that time is left as
/// typed. Typing is never held up by a dictionary lookup.
///
/// Answers are remembered for the last few words, so the check on Space is usually the one
/// the bar already made a moment earlier and costs nothing.
///
/// Nothing here is written to disk or logged: the words stay in memory and go when the
/// keyboard does.
public final class YapUITextCheckerAdapter: YapSpellChecking, @unchecked Sendable {
    /// The longest the main thread waits for the checker.
    public var mainThreadBudget: TimeInterval = 0.030
    /// How many words' answers are kept.
    public static let cacheLimit = 48

    private struct Answer {
        var isMisspelled: Bool?
        var guesses: [String]?
        var completions: [String]?
    }

    private let gate = DispatchSemaphore(value: 1)
    private let cacheLock = NSLock()
    private var enabled = true
    private var deferredRelease = false

    /// Off for the voice-only keyboard: no `UITextChecker` is made, and every question is
    /// answered "nothing to say". The checker and its dictionaries cost a keyboard
    /// extension 15 to 25 MB it has no use for when there are no letters to check.
    public var isEnabled: Bool {
        get {
            cacheLock.lock()
            defer { cacheLock.unlock() }
            return enabled
        }
        set {
            cacheLock.lock()
            enabled = newValue
            cacheLock.unlock()
        }
    }

    /// A `UITextChecker` exists right now.
    public var hasLoadedChecker: Bool {
        guard gate.wait(timeout: .now() + 0.005) == .success else { return true }
        defer { gate.signal() }
        return checker != nil
    }
    private var checker: UITextChecker?
    private var answers: [String: Answer] = [:]
    private var order: [String] = []
    private var resolvedLanguages: [String: String] = [:]
    /// Monotonic generation bumped on `forget()` so an in-flight background lookup cannot
    /// repopulate `answers` after a secure-field or disappear wipe.
    private var cacheGeneration: UInt64 = 0

    public init() {}

    // MARK: YapSpellChecking

    public func isMisspelled(_ word: String, language: String) -> Bool {
        let (cachedAnswer, generation) = cachedWithGeneration(word)
        if let cached = cachedAnswer?.isMisspelled { return cached }
        let result: Bool? = withChecker { checker, resolved in
            let range = NSRange(location: 0, length: (word as NSString).length)
            let found = checker.rangeOfMisspelledWord(
                in: word, range: range, startingAt: 0, wrap: false, language: resolved
            )
            return found.location != NSNotFound
        } forLanguage: { language }
        guard let result else { return false }
        remember(word, expectedGeneration: generation) { $0.isMisspelled = result }
        return result
    }

    public func guesses(forWord word: String, language: String) -> [String] {
        let (cachedAnswer, generation) = cachedWithGeneration(word)
        if let cached = cachedAnswer?.guesses { return cached }
        let result: [String]? = withChecker { checker, resolved in
            let range = NSRange(location: 0, length: (word as NSString).length)
            return checker.guesses(forWordRange: range, in: word, language: resolved) ?? []
        } forLanguage: { language }
        guard let result else { return [] }
        remember(word, expectedGeneration: generation) { $0.guesses = result }
        return result
    }

    public func completions(forPartialWord partial: String, language: String) -> [String] {
        let (cachedAnswer, generation) = cachedWithGeneration(partial)
        if let cached = cachedAnswer?.completions { return cached }
        let result: [String]? = withChecker { checker, resolved in
            let range = NSRange(location: 0, length: (partial as NSString).length)
            return checker.completions(forPartialWordRange: range, in: partial, language: resolved) ?? []
        } forLanguage: { language }
        guard let result else { return [] }
        remember(partial, expectedGeneration: generation) { $0.completions = result }
        return result
    }

    /// Pre-warms `UITextChecker` and resolves `language` on a background queue so the
    /// first Space or punctuation press never stalls the main thread on cold init.
    public func prewarm(language: String = "en_US") {
        guard isEnabled else { return }
        _ = withChecker({ _, _ in true }, forLanguage: { language })
    }

    // MARK: Memory

    /// Forgets every remembered answer. Call when the keyboard goes away or enters a secure field.
    public func forget() {
        cacheLock.lock()
        cacheGeneration &+= 1
        answers.removeAll()
        order.removeAll()
        cacheLock.unlock()
    }

    /// Lets the checker itself go, on a memory warning. The next word makes a new one.
    public func releaseChecker() {
        forget()
        // Never waits on the main thread: if a lookup is in flight, mark a deferred
        // release so it frees the checker immediately before releasing the gate.
        guard gate.wait(timeout: Thread.isMainThread ? .now() : .distantFuture) == .success else {
            cacheLock.lock()
            deferredRelease = true
            cacheLock.unlock()
            return
        }
        cacheLock.lock()
        deferredRelease = false
        cacheLock.unlock()
        checker = nil
        resolvedLanguages.removeAll()
        gate.signal()
    }

    // MARK: Internals

    /// Runs `body` with the checker, one caller at a time. Returns nil when the main
    /// thread could not get in within its budget.
    private func withChecker<T>(
        _ body: (UITextChecker, String) -> T,
        forLanguage language: () -> String
    ) -> T? {
        guard isEnabled else { return nil }
        let deadline: DispatchTime = Thread.isMainThread ? .now() + mainThreadBudget : .distantFuture
        guard gate.wait(timeout: deadline) == .success else { return nil }
        defer {
            cacheLock.lock()
            let shouldRelease = deferredRelease
            if shouldRelease { deferredRelease = false }
            cacheLock.unlock()
            if shouldRelease {
                self.checker = nil
                self.resolvedLanguages.removeAll()
            }
            gate.signal()
        }
        // Switched off while this caller was waiting its turn.
        guard isEnabled else { return nil }
        let checker = self.checker ?? UITextChecker()
        self.checker = checker
        return body(checker, resolve(language()))
    }

    /// The checker's own name for a language. `en_US` is used as it is when the device has
    /// it, then any English, then whatever the device checks first.
    private func resolve(_ language: String) -> String {
        if let resolved = resolvedLanguages[language] { return resolved }
        let available = UITextChecker.availableLanguages
        let wanted = language.replacingOccurrences(of: "-", with: "_")
        let prefix = wanted.split(separator: "_").first.map(String.init) ?? wanted
        let resolved = available.first { $0 == wanted }
            ?? available.first { $0.hasPrefix(prefix) }
            ?? available.first
            ?? wanted
        resolvedLanguages[language] = resolved
        return resolved
    }

    private func cachedWithGeneration(_ word: String) -> (Answer?, UInt64) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return (answers[word], cacheGeneration)
    }

    private func remember(
        _ word: String,
        expectedGeneration: UInt64,
        _ update: (inout Answer) -> Void
    ) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard cacheGeneration == expectedGeneration else { return }
        var answer = answers[word] ?? Answer()
        update(&answer)
        if answers[word] == nil {
            order.append(word)
            if order.count > Self.cacheLimit {
                answers[order.removeFirst()] = nil
            }
        }
        answers[word] = answer
    }
}

public extension YapSupplementaryLexiconEntry {
    /// The entries of a `UILexicon`: contact names, and text replacements with what they
    /// expand to. Held in memory only.
    static func entries(from lexicon: UILexicon) -> [YapSupplementaryLexiconEntry] {
        lexicon.entries.map {
            YapSupplementaryLexiconEntry(userInput: $0.userInput, documentText: $0.documentText)
        }
    }
}
