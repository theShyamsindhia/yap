import CoreGraphics
import Foundation

/// How much of the keyboard is up.
public enum YapReedPosture: String, CaseIterable, Codable, Sendable {
    /// The whole deck: QWERTY, or the keypad in a field that wants one.
    case full
    /// One strip, and the bar over it.
    case reed
    case dismissed
}

/// What a field lets the keyboard be.
public enum YapReedFieldVerdict: String, CaseIterable, Sendable {
    /// Ordinary writing: Reed may guess.
    case reedAllowed
    /// Every character counts and none can be guessed: passwords, addresses, codes.
    case requiresQWERTY
    /// Numbers only.
    case requiresKeypad

    /// Reed is allowed where predictions are, and nowhere else.
    public init(traits: YapTextFieldTraits) {
        if traits.policy.allowsPredictions {
            self = .reedAllowed
        } else {
            // The name and phone pad has letters on it.
            self = traits.keyboardKind.isNumericPad || traits.keyboardKind == .phonePad ? .requiresKeypad : .requiresQWERTY
        }
    }
}

/// What the strip has on it.
public enum YapReedStripLayer: String, CaseIterable, Sendable {
    case letters
    /// Numbers and punctuation, for one character.
    case numbers
}

/// The Loupe: the letters under the thumb, spread out over the bar to choose one from.
public struct YapReedLoupe: Equatable, Sendable {
    /// Left to right as they stand in the ribbon.
    public var letters: [Character]
    public var selectedIndex: Int
    /// Where the finger came down.
    public var origin: CGPoint

    public init(letters: [Character], selectedIndex: Int, origin: CGPoint) {
        self.letters = letters
        self.selectedIndex = selectedIndex
        self.origin = origin
    }

    /// The letters around `point`, in the order they have on the strip, with the nearest
    /// chosen. `nil` where there are none.
    public init?(at point: CGPoint, in geometry: YapReedGeometry, limit: Int = 7) {
        let nearest = geometry.nearestKeys(at: point, limit: limit)
        guard let first = nearest.first else { return nil }
        letters = nearest.sorted { one, other in
            guard let a = geometry.center(of: one), let b = geometry.center(of: other) else { return one < other }
            // Letters of one stop stand one over the other: the upper goes first.
            return abs(a.x - b.x) > YapReedGeometry.stopTolerance ? a.x < b.x : a.y < b.y
        }
        selectedIndex = letters.firstIndex(of: first) ?? 0
        origin = point
    }

    public var selected: Character { letters[selectedIndex] }
}

/// Reed's keyboard changes height once, when the finger lifts.
public struct YapReedHeightTransition: Equatable, Sendable {
    public var from: YapReedPosture
    public var to: YapReedPosture
    /// For the one change of the height constraint. 0 when the keyboard is dismissed.
    public var height: CGFloat
}

/// What `YapReedGestureArbiter` knows between two touches.
public struct YapReedState: Equatable, Sendable {
    public internal(set) var posture: YapReedPosture
    /// What the user chose. A password field shows the whole deck and leaves this alone, so
    /// the field after it is back in Reed.
    public internal(set) var prefersReed: Bool
    public internal(set) var layer = YapReedStripLayer.letters
    public internal(set) var field = YapReedFieldVerdict.reedAllowed
    /// The user tapped the Exact lamp: every touch on the strip opens the Loupe.
    public internal(set) var isExactMode = false
    /// Taps of the word being typed.
    public internal(set) var tapCount = 0
    /// Taps a sweep took away, for sliding back.
    public internal(set) var sweptTapCount = 0
    /// Shift as flicks up have it. The coordinator has the last word on capitals: it knows
    /// where a sentence starts.
    public internal(set) var shift = YapShiftEngine()

    public init(posture: YapReedPosture = .reed) {
        self.posture = posture
        prefersReed = posture == .reed
    }

    public var isComposing: Bool { tapCount > 0 }
    public var isReedAllowed: Bool { field == .reedAllowed }
    /// Lit in Exact mode, and in a field where every key is exact whatever the user chose.
    public var isExactLampLit: Bool { isExactMode || !isReedAllowed }
}
