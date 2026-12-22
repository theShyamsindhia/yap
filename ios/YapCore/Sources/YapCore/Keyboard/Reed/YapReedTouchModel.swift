import CoreGraphics
import Foundation

/// Where one kind of finger lands on Reed's letters: how far off each one on average, and how
/// widely around that. In key widths; right and down are positive.
///
/// Every part of it is bounded, as in `YapThumbDriftProfile`: a touch moves an average by a
/// twentieth of its distance, one too far off to have been aimed at the letter is ignored, and
/// neither drift nor spread leaves its range whatever is typed or read from disk.
public struct YapReedTouchTable: Codable, Equatable, Sendable {
    /// What a thumb is taken to do until it is known better: sloppy along the strip, where it
    /// travels, and closer across it. In portrait that is 15.6 pt and 11 pt, over rows of 20.
    /// Nobody has measured it on Reed yet; the table learns each user's own.
    public static let defaultSigmaX = 0.40
    public static let defaultSigmaY = 0.28
    public static let sigmaRange: ClosedRange<Double> = 0.15...0.60
    /// The furthest a letter's middle is ever moved.
    public static let driftLimit = 0.35
    public static let smoothing = 0.05
    /// Wider than on the full deck: people aim at Reed far less carefully.
    public static let outlierDistance = 1.3
    /// As many touches as this user's spread over all letters is worth against that over one.
    static let priorTouches = 24.0
    /// And as many as the default is worth against what was measured over all of them.
    static let priorTouchesOverall = 100.0
    /// Spread is slower to change than drift: it takes many touches to see at all.
    static let slowestLetterRate = 0.01
    static let slowestOverallRate = 0.002

    private(set) var dx: [Float]
    private(set) var dy: [Float]
    private(set) var varianceX: [Float]
    private(set) var varianceY: [Float]
    private(set) var touches: [UInt16]
    /// The spread over all letters together, x and then y.
    private(set) var overall: [Float]
    private(set) var totalTouches: Int

    public init() {
        dx = [Float](repeating: 0, count: 26)
        dy = dx
        varianceX = [Float](repeating: Float(Self.defaultSigmaX * Self.defaultSigmaX), count: 26)
        varianceY = [Float](repeating: Float(Self.defaultSigmaY * Self.defaultSigmaY), count: 26)
        touches = [UInt16](repeating: 0, count: 26)
        overall = [varianceX[0], varianceY[0]]
        totalTouches = 0
    }

    private enum CodingKeys: String, CodingKey {
        case dx, dy, varianceX, varianceY, touches, overall, totalTouches
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func list(_ key: CodingKeys, within range: ClosedRange<Double>, count: Int = 26) throws -> [Float] {
            let list = try values.decode([Float].self, forKey: key)
            guard list.count == count, list.allSatisfy(\.isFinite) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: values, debugDescription: "Not the numbers there should be")
            }
            return list.map { min(max($0, Float(range.lowerBound)), Float(range.upperBound)) }
        }
        let drift = -Self.driftLimit...Self.driftLimit
        let variance = 0...(Self.outlierDistance * Self.outlierDistance * 4)
        dx = try list(.dx, within: drift)
        dy = try list(.dy, within: drift)
        varianceX = try list(.varianceX, within: variance)
        varianceY = try list(.varianceY, within: variance)
        overall = try list(.overall, within: variance, count: 2)
        totalTouches = max(0, min(try values.decode(Int.self, forKey: .totalTouches), 1_000_000))
        touches = try values.decode([UInt16].self, forKey: .touches)
        guard touches.count == 26 else {
            throw DecodingError.dataCorruptedError(forKey: .touches, in: values, debugDescription: "Not one number for each letter")
        }
    }

    public var isNeutral: Bool { touches.allSatisfy { $0 == 0 } }

    public func drift(for letter: Character) -> YapThumbDrift {
        guard let index = YapEnglishLetterModel.index(of: letter) else { return .zero }
        return YapThumbDrift(dx: Double(dx[index]), dy: Double(dy[index]))
    }

    public func sigma(for letter: Character) -> (x: Double, y: Double) {
        guard let index = YapEnglishLetterModel.index(of: letter) else { return (Self.defaultSigmaX, Self.defaultSigmaY) }
        let spread = spread(at: index)
        return (spread.sigmaX, spread.sigmaY)
    }

    /// The spread measured over this letter, weighed against that over all of them by how much
    /// there is of it.
    func spread(at index: Int) -> (sigmaX: Double, sigmaY: Double) {
        let count = Double(touches[index])
        func sigma(_ measured: Float, _ overall: Float) -> Double {
            let variance = (count * Double(measured) + Self.priorTouches * Double(overall)) / (count + Self.priorTouches)
            return min(max(variance.squareRoot(), Self.sigmaRange.lowerBound), Self.sigmaRange.upperBound)
        }
        return (sigma(varianceX[index], overall[0]), sigma(varianceY[index], overall[1]))
    }

    /// Takes in one touch, measured from the letter's own middle, never from where the drift
    /// has already moved it. Returns whether it counted.
    @discardableResult
    public mutating func record(_ touch: YapThumbDrift, for letter: Character) -> Bool {
        guard let index = YapEnglishLetterModel.index(of: letter), touch.isFinite,
              abs(touch.dx) <= Self.outlierDistance, abs(touch.dy) <= Self.outlierDistance
        else { return false }
        if touches[index] < .max { touches[index] += 1 }
        totalTouches = min(totalTouches + 1, 1_000_000)
        // An average of all there were, until there are so many that the latest count for more.
        let letterRate = max(1 / Double(touches[index]), Self.slowestLetterRate)
        let overallRate = max(1 / (Double(totalTouches) + Self.priorTouchesOverall), Self.slowestOverallRate)
        func take(_ value: Double, mean: inout Float, variance: inout Float, overall: inout Float) {
            let off = value - Double(mean)
            let limit = Self.driftLimit
            mean = Float(min(max(Double(mean) + Self.smoothing * off, -limit), limit))
            variance += Float(letterRate * (off * off - Double(variance)))
            overall += Float(overallRate * (off * off - Double(overall)))
        }
        take(touch.dx, mean: &dx[index], variance: &varianceX[index], overall: &overall[0])
        take(touch.dy, mean: &dy[index], variance: &varianceY[index], overall: &overall[1])
        return true
    }
}

/// What Reed has learned of how this user taps its strip.
///
/// Reed keeps its own. Its taps are sloppy on purpose, and a full deck that learned from them
/// would move its keys and widen its slivers for someone who hits them squarely. Nothing here
/// is read by `YapThumbDriftProfile`, `YapAdaptiveHitboxEngine` or the glide decoder, and
/// nothing of theirs is read here. A thumb and a fingertip have a table each, as with
/// `YapStrideOffsetProfile` on the full deck.
///
/// Feed it only words that stood (`YapReedDecoder.touches(for:)`), and only where
/// `YapKeyboardPrivacyPolicy.allowsLearning` is true.
public struct YapReedTouchModel: Codable, Equatable, Sendable {
    public static let neutral = YapReedTouchModel()

    public private(set) var thumb = YapReedTouchTable()
    public private(set) var fingertip = YapReedTouchTable()
    /// Which of the two is in use. How the phone is held now, so it is not saved.
    public var profile = YapStrideOffsetProfile.thumb

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case thumb, fingertip
    }

    public var current: YapReedTouchTable {
        profile == .thumb ? thumb : fingertip
    }

    public var isNeutral: Bool { thumb.isNeutral && fingertip.isNeutral }

    /// Takes in where the taps of a finished word landed. Returns how many counted.
    @discardableResult
    public mutating func record(_ touches: [YapReedTouch]) -> Int {
        touches.reduce(0) { count, touch in
            let counted = profile == .thumb
                ? thumb.record(touch.offset, for: touch.letter)
                : fingertip.record(touch.offset, for: touch.letter)
            return count + (counted ? 1 : 0)
        }
    }

    public mutating func reset() {
        thumb = YapReedTouchTable()
        fingertip = YapReedTouchTable()
    }
}

/// One tap, and the letter it turned out to be for.
public struct YapReedTouch: Equatable, Sendable {
    public var letter: Character
    /// From the middle of the letter, in key widths.
    public var offset: YapThumbDrift

    public init(letter: Character, offset: YapThumbDrift) {
        self.letter = letter
        self.offset = offset
    }
}

/// Keeps `YapReedTouchModel` in a file of its own in the App Group, locked with the phone.
public struct YapReedTouchModelStore: Sendable {
    static let folderName = "Reed"
    static let fileName = "touch-model.v1.json"
    /// About 4 KB as it is written.
    static let maximumBytes = 64 * 1_024

    private let file: YapProtectedJSONFile<YapReedTouchModel>

    /// - Parameter containerURL: the shared store's folder, `YapSharedStore.containerURL`.
    public init(containerURL: URL) {
        self.init(folder: YapDrawerFolder(root: containerURL, name: Self.folderName, isExcludedFromBackup: true))
    }

    init(folder: YapDrawerFolder) {
        file = YapProtectedJSONFile(folder: folder, name: Self.fileName, maximumBytes: Self.maximumBytes)
    }

    /// Neutral when nothing was saved yet. Throws when there is a file and it cannot be used,
    /// so that nobody saves an empty model over it.
    public func load() throws -> YapReedTouchModel {
        try file.load() ?? .neutral
    }

    /// Adds the touches of finished words to what is saved, and returns what is there now.
    @discardableResult
    public func record(_ touches: [YapReedTouch], profile: YapStrideOffsetProfile) throws -> YapReedTouchModel {
        var updated = try file.update(default: .neutral) { model in
            model.profile = profile
            model.record(touches)
            // Not part of what is saved: left on, a file would never compare as unchanged.
            model.profile = .thumb
        }
        updated.profile = profile
        return updated
    }

    /// Forgets everything. A file that cannot be read is deleted.
    public func reset() throws {
        try file.reset { $0.reset() }
    }
}
