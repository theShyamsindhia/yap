import Foundation

// What the keys show of how they have been used: a shine where they are pressed most, and
// legends that fade as they are learned. Counts only. Which letter followed which is never
// kept, so nothing typed can be read back from them.

// MARK: - Shine

/// How worn each keycap is. Off until the user turns it on; it counts nothing while it is.
public struct YapKeycapPatinaTracker: Codable, Equatable, Sendable {
    /// Presses that take a new key about two thirds of the way to a full shine.
    public static let pressesToWear = 4_000.0
    /// No key is counted past this.
    static let maximumCount = 1_000_000

    /// Turning it off keeps what is there, unseen. `reset` is what forgets it.
    public var isEnabled: Bool
    public private(set) var counts: [String: Int]

    public init(isEnabled: Bool = false, counts: [String: Int] = [:]) {
        self.isEnabled = isEnabled
        self.counts = counts.filter { $0.value > 0 }.mapValues { min($0, Self.maximumCount) }
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, counts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(isEnabled: c.value(.isEnabled, or: false), counts: c.value(.counts, or: [:]))
    }

    /// A key was pressed. Nothing is counted in a field for a password, a code or a card.
    public mutating func recordPress(_ key: String, times: Int = 1, isSensitiveField: Bool) {
        guard isEnabled, !isSensitiveField, times > 0, !key.isEmpty, key.count <= YapExtraKeyRow.maximumPinnedLength else { return }
        let name = key.lowercased()
        // A few dozen keys and what is pinned: a keyboard has no more than this.
        guard counts[name] != nil || counts.count < 128 else { return }
        counts[name] = min((counts[name] ?? 0) + min(times, Self.maximumCount), Self.maximumCount)
    }

    /// Takes the words this user types most as presses already made, so the keys are not new
    /// on the day this is turned on. Only while nothing has been counted yet.
    ///
    /// - Parameter weights: a word and how often it is typed: `YapPersonalKeyboardModel`'s
    ///   `frequentWords` and `weight`.
    public mutating func seed(from weights: [String: Double]) {
        guard isEnabled, counts.isEmpty else { return }
        var sums: [String: Double] = [:]
        for (word, weight) in weights where weight.isFinite && weight > 0 {
            for letter in word.lowercased() where letter.isLetter { sums[String(letter), default: 0] += weight }
        }
        for (key, sum) in sums {
            let count = Int(min(sum.rounded(), Double(Self.maximumCount)))
            if count > 0 { counts[key] = count }
        }
    }

    public mutating func seed(from model: YapPersonalKeyboardModel, limit: Int = 200) {
        let words = model.frequentWords(limit: limit)
        seed(from: Dictionary(words.map { ($0, model.weight(of: $0)) }) { first, _ in first })
    }

    /// 0 for a new keycap to 1 for one worn smooth.
    public func shine(for key: String) -> Double {
        guard isEnabled, let count = counts[key.lowercased()] else { return 0 }
        return 1 - exp(-Double(count) / Self.pressesToWear)
    }

    /// New keycaps. The switch stays as it is.
    public mutating func reset() {
        counts = [:]
    }
}

// MARK: - Accuracy

/// How often each key is hit and missed. Old presses count for less and less, so a key that
/// is relearned is soon seen to be.
public struct YapKeyAccuracyHistory: Codable, Equatable, Sendable {
    public struct Record: Codable, Equatable, Sendable {
        public internal(set) var presses: Double
        public internal(set) var misses: Double

        public init(presses: Double, misses: Double) {
            let presses = YapBounds.clamp(presses, to: 0...YapKeyAccuracyHistory.memory, or: 0)
            self.presses = presses
            self.misses = YapBounds.clamp(misses, to: 0...presses, or: 0)
        }

        private enum CodingKeys: String, CodingKey {
            case presses, misses
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(presses: c.value(.presses, or: 0), misses: c.value(.misses, or: 0))
        }

        public var missRate: Double { presses > 0 ? misses / presses : 0 }
        public var accuracy: Double { 1 - missRate }
    }

    /// How many presses of a key are remembered, more or less.
    public static let memory = 600.0

    public private(set) var records: [String: Record]

    public init(records: [String: Record] = [:]) {
        self.records = records
    }

    /// - Parameters:
    ///   - key: the letter that was meant.
    ///   - missed: another key was hit, and the letter had to be put right.
    public mutating func record(_ key: String, missed: Bool, isSensitiveField: Bool) {
        let name = key.lowercased()
        guard !isSensitiveField, name.count == 1, name.first?.isLetter == true,
              records[name] != nil || records.count < 64 else { return }
        var record = records[name] ?? Record(presses: 0, misses: 0)
        if record.presses >= Self.memory {
            let kept = (Self.memory - 1) / record.presses
            record.presses *= kept
            record.misses *= kept
        }
        record.presses += 1
        if missed { record.misses += 1 }
        records[name] = record
    }

    public func record(for key: String) -> Record? { records[key.lowercased()] }

    public mutating func reset() {
        records = [:]
    }
}

// MARK: - Graduated Blank

/// How much of each legend is left on a keyboard that goes blank as it is learned.
public enum YapGraduatedBlankCalculator {
    /// A key pressed fewer times than this is still new, and is legible.
    public static let minimumPresses = 60.0
    /// A key with this much of its fading ahead of it has all the presses it needs.
    static let masteredPresses = 400.0
    /// Missed no more often than this, a key is mastered; more often than the second, it has
    /// not begun to be.
    static let masteredMissRate = 0.015
    static let learningMissRate = 0.09

    /// 1 for a key that is all there, down to `floor` for one that is mastered.
    public static func opacity(for record: YapKeyAccuracyHistory.Record?, floor: Double = 0) -> Double {
        guard let record, record.presses >= minimumPresses else { return 1 }
        let practice = YapBounds.smoothstep(record.presses, from: minimumPresses, to: masteredPresses)
        let accuracy = 1 - YapBounds.smoothstep(record.missRate, from: masteredMissRate, to: learningMissRate)
        return 1 - practice * accuracy * (1 - YapBounds.clamp(floor, to: 0...1, or: 0))
    }

    /// The legends of a whole layout: letter to opacity.
    public static func opacities(
        history: YapKeyAccuracyHistory, layout: YapKeyboardAlphaLayout = .qwerty, floor: Double = 0
    ) -> [String: Double] {
        var opacities: [String: Double] = [:]
        for key in layout.rows.joined() where key.first?.isLetter == true {
            opacities[key] = opacity(for: history.record(for: key), floor: floor)
        }
        return opacities
    }
}

// MARK: - On disk

/// What a keyboard shows of its use, kept on this iPhone and nowhere else.
public struct YapKeycapWear: Codable, Equatable, Sendable {
    public var patina: YapKeycapPatinaTracker
    public var accuracy: YapKeyAccuracyHistory

    public init(
        patina: YapKeycapPatinaTracker = YapKeycapPatinaTracker(), accuracy: YapKeyAccuracyHistory = YapKeyAccuracyHistory()
    ) {
        self.patina = patina
        self.accuracy = accuracy
    }

    private enum CodingKeys: String, CodingKey {
        case patina, accuracy
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        patina = c.value(.patina, or: YapKeycapPatinaTracker())
        accuracy = c.value(.accuracy, or: YapKeyAccuracyHistory())
    }

    public mutating func reset() {
        patina.reset()
        accuracy.reset()
    }
}

public extension YapSharedStore {
    private var keycapWearFile: YapProtectedJSONFile<YapKeycapWear> {
        YapProtectedJSONFile(
            folder: YapDrawerFolder(root: containerURL, name: "KeyboardWear", isExcludedFromBackup: true),
            name: "keycap-wear.json", maximumBytes: 64_000
        )
    }

    /// New keycaps when there is no file, or none that can be read.
    func loadKeycapWear() -> YapKeycapWear {
        (try? keycapWearFile.load()) ?? YapKeycapWear()
    }

    /// Reads, changes and saves in one step. Throws, with nothing changed, when it cannot.
    @discardableResult
    func updateKeycapWear(_ change: (inout YapKeycapWear) -> Void) throws -> YapKeycapWear {
        try keycapWearFile.update(default: YapKeycapWear(), change)
    }

    /// Puts new keycaps on. A file that cannot be read is deleted.
    func resetKeycapWear() throws {
        try keycapWearFile.reset { $0.reset() }
    }
}
