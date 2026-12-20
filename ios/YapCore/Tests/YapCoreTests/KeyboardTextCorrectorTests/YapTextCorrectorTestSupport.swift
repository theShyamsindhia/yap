import XCTest
@testable import YapCore

/// A spell checker with a fixed dictionary, so every correction test is deterministic.
final class MockSpellChecker: YapSpellChecking {
    var validWords: Set<String>
    var guessTable: [String: [String]]
    var completionTable: [String: [String]]
    private(set) var misspelledCalls = 0
    private(set) var guessCalls = 0
    private(set) var completionCalls = 0

    static let commonWords: Set<String> = [
        "a", "about", "am", "and", "are", "at", "be", "cat", "come", "do", "going", "good",
        "great", "have", "he", "hell", "hello", "help", "her", "here", "home", "how", "i",
        "i'm", "id", "ill", "in", "is", "it", "it's", "its", "just", "know", "like", "mark",
        "me", "meeting", "morning", "my", "no", "not", "of", "on", "said", "see", "she", "shed",
        "shell", "so", "that", "the", "their", "then", "there", "they", "this", "to", "today",
        "tomorrow", "was", "we", "wed", "well", "went", "were", "what", "with", "word", "world",
        "would", "yes", "you", "your", "don't", "can't", "won't", "received", "because",
        "definitely", "friend", "really", "thanks", "tea", "ten", "bat", "bet", "left", "right"
    ]

    init(
        validWords: Set<String> = MockSpellChecker.commonWords,
        guesses: [String: [String]] = [:],
        completions: [String: [String]] = [:]
    ) {
        self.validWords = validWords
        guessTable = [
            "teh": ["the", "tea", "ten"],
            "thr": ["the", "thy"],
            "wprld": ["world", "word"],
            "helo": ["hello", "help"],
            "recieved": ["received"],
            "bst": ["bat", "bet"],
            "freind": ["friend"],
            "zzxq": ["jazz"]
        ].merging(guesses) { _, new in new }
        completionTable = [
            "hel": ["hello", "help"],
            "mor": ["morning"],
            "th": ["the", "that", "this"]
        ].merging(completions) { _, new in new }
    }

    func isMisspelled(_ word: String, language: String) -> Bool {
        misspelledCalls += 1
        return !validWords.contains(word.lowercased().replacingOccurrences(of: "’", with: "'"))
    }

    func guesses(forWord word: String, language: String) -> [String] {
        guessCalls += 1
        return guessTable[word.lowercased()] ?? []
    }

    func completions(forPartialWord partial: String, language: String) -> [String] {
        completionCalls += 1
        return completionTable[partial.lowercased()] ?? []
    }
}

/// A host whose reported context is not the truth, the way WhatsApp, Safari and web views
/// behave. Edits always reach the real document; only what is read back is wrong.
final class StaleHostBridge: YapTextInputBridge {
    enum Reporting {
        /// The host reports the truth.
        case live
        /// The host reports the document as it was `actions` keyboard actions ago.
        case lagging(actions: Int)
        /// The host reports whatever it showed when it froze, and never updates.
        case frozen
        /// The host reports no context before the cursor at all.
        case nilContext
        /// The host reports only the last few grapheme clusters.
        case window(Int)
        /// The host reports something of its own.
        case fixed(String?)
    }

    let real: YapInMemoryTextBridge
    var reporting: Reporting = .live {
        didSet {
            if case .frozen = reporting { frozenSnapshot = snapshot() }
        }
    }

    private struct Snapshot {
        var before: String
        var after: String
        var hasText: Bool
    }

    private var history: [Snapshot] = []
    private var frozenSnapshot: Snapshot?

    init(text: String = "", documentIdentifier: String? = "stale-host-document") {
        real = YapInMemoryTextBridge(text: text, documentIdentifier: documentIdentifier)
        history = [snapshot()]
    }

    /// The truth, whatever the host reports.
    var text: String { real.text }

    /// Marks the end of one keyboard action. A lagging host is this many actions behind.
    func endAction() {
        history.append(snapshot())
        if history.count > 32 { history.removeFirst(history.count - 32) }
    }

    /// The host calls back with the truth: nothing is behind any more.
    func catchUp() {
        history = [snapshot()]
        frozenSnapshot = snapshot()
    }

    private func snapshot() -> Snapshot {
        Snapshot(before: real.textBeforeCursor, after: real.textAfterCursor, hasText: real.hasText)
    }

    private var reported: Snapshot {
        switch reporting {
        case .live, .nilContext, .window, .fixed:
            return snapshot()
        case .lagging(let actions):
            return history[max(0, history.count - 1 - actions)]
        case .frozen:
            return frozenSnapshot ?? snapshot()
        }
    }

    var documentContextBeforeInput: String? {
        switch reporting {
        case .nilContext: return nil
        case .window(let size): return String(real.textBeforeCursor.suffix(size))
        case .fixed(let value): return value
        case .live, .lagging, .frozen: return reported.before
        }
    }

    var documentContextAfterInput: String? {
        if case .nilContext = reporting { return nil }
        return reported.after
    }

    var selectedText: String? { real.selectedText }

    var hasText: Bool {
        switch reporting {
        case .nilContext, .window, .fixed, .live: return real.hasText
        case .lagging, .frozen: return reported.hasText
        }
    }

    var documentIdentifier: String? { real.documentIdentifier }

    func insertText(_ text: String) { real.insertText(text) }
    func deleteBackward() { real.deleteBackward() }
    func adjustTextPosition(byCharacterOffset offset: Int) { real.adjustTextPosition(byCharacterOffset: offset) }
}

/// A host that ignores some inserts without saying so, the way a full field or one that
/// filters its input does. Deletes and cursor moves always go through, and what it reports
/// is always the truth: the dropped text simply never shows up.
final class DroppingHostBridge: YapTextInputBridge {
    let real: YapInMemoryTextBridge
    /// How many of the next `insertText` calls are ignored.
    var insertsToDrop = 0
    /// Every insert is ignored.
    var dropsEveryInsert = false
    /// Report no context on either side of the cursor, as a host that shows nothing does.
    var reportsNoContext = false
    private(set) var droppedInserts: [String] = []

    init(text: String = "", documentIdentifier: String? = "dropping-host-document") {
        real = YapInMemoryTextBridge(text: text, documentIdentifier: documentIdentifier)
    }

    var text: String { real.text }

    var documentContextBeforeInput: String? { reportsNoContext ? nil : real.documentContextBeforeInput }
    var documentContextAfterInput: String? { reportsNoContext ? nil : real.documentContextAfterInput }
    var selectedText: String? { real.selectedText }
    var hasText: Bool { real.hasText }
    var documentIdentifier: String? { real.documentIdentifier }

    func insertText(_ text: String) {
        if dropsEveryInsert {
            droppedInserts.append(text)
        } else if insertsToDrop > 0 {
            insertsToDrop -= 1
            droppedInserts.append(text)
        } else {
            real.insertText(text)
        }
    }

    func deleteBackward() { real.deleteBackward() }
    func adjustTextPosition(byCharacterOffset offset: Int) { real.adjustTextPosition(byCharacterOffset: offset) }
}

/// Drives a coordinator the way the key deck does, with a clock the test controls.
final class TypingHarness {
    let coordinator: YapTypingSessionCoordinator
    let bridge: any YapTextInputBridge
    let checker: MockSpellChecker
    private let staleHost: StaleHostBridge?
    private let droppingHost: DroppingHostBridge?
    private(set) var now: TimeInterval
    /// Seconds between key presses.
    var keyInterval: TimeInterval = 0.12

    init(
        text: String = "",
        traits: YapTextFieldTraits = YapTextFieldTraits(),
        checker: MockSpellChecker = MockSpellChecker(),
        lexicon: [YapSupplementaryLexiconEntry] = [],
        learned: [YapLearnedCorrection] = [],
        staleHost: StaleHostBridge? = nil,
        droppingHost: DroppingHostBridge? = nil,
        startingAt start: TimeInterval = 100
    ) {
        self.checker = checker
        self.staleHost = staleHost
        self.droppingHost = droppingHost
        let bridge: any YapTextInputBridge
        if let staleHost {
            bridge = staleHost
        } else if let droppingHost {
            bridge = droppingHost
        } else {
            bridge = YapInMemoryTextBridge(text: text)
        }
        self.bridge = bridge
        now = start
        coordinator = YapTypingSessionCoordinator(
            bridge: bridge,
            spellChecker: checker,
            traits: traits,
            lexicon: lexicon,
            learnedCorrections: learned,
            now: start
        )
    }

    /// The real document, whatever the host reports.
    var text: String {
        memory.text
    }

    var memory: YapInMemoryTextBridge {
        staleHost?.real ?? droppingHost?.real ?? (bridge as! YapInMemoryTextBridge)
    }

    func advance(_ seconds: TimeInterval) {
        now += seconds
    }

    private func step(_ action: (TimeInterval) -> YapTypingResult) -> YapTypingResult {
        now += keyInterval
        let result = action(now)
        staleHost?.endAction()
        return result
    }

    /// Types a string one key at a time: a space is the Space key, a newline is Return.
    @discardableResult
    func type(_ string: String) -> YapTypingResult {
        var last: YapTypingResult?
        for character in string {
            if character == " " {
                last = space()
            } else if character == "\n" {
                last = step { self.coordinator.handleReturn(now: $0) }
            } else {
                last = key(String(character))
            }
        }
        return last ?? coordinator.handleBackspaceUp(now: now)
    }

    @discardableResult
    func key(_ string: String, isShiftChord: Bool = false) -> YapTypingResult {
        step { self.coordinator.handleCharacter(string, now: $0, isShiftChord: isShiftChord) }
    }

    @discardableResult
    func space() -> YapTypingResult {
        step { self.coordinator.handleSpace(now: $0) }
    }

    @discardableResult
    func returnKey() -> YapTypingResult {
        step { self.coordinator.handleReturn(now: $0) }
    }

    /// One Backspace tap: down, then up.
    @discardableResult
    func backspace() -> YapTypingResult {
        let result = step { self.coordinator.handleBackspaceDown(now: $0) }
        coordinator.handleBackspaceUp(now: now)
        return result
    }

    @discardableResult
    func shiftTap() -> YapTypingResult {
        now += keyInterval
        return coordinator.handleShiftTap(now: now)
    }

    @discardableResult
    func suggestion(slot: Int) -> YapTypingResult {
        step { self.coordinator.handleSuggestionTap(slot: slot, now: $0) }
    }

    /// The host calls back, as `textDidChange` does.
    @discardableResult
    func hostCallback() -> YapTypingResult {
        coordinator.handleHostCallback(now: now)
    }
}
