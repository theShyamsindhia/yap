import Foundation

// MARK: - Backspace

/// The repeat timing of a held Backspace (spec section 3.7.1).
public enum YapBackspaceSchedule {
    /// From the touch-down delete to the first repeat.
    public static let initialDelay: TimeInterval = 0.400
    public static let characterInterval: TimeInterval = 0.090
    public static let fastestCharacterInterval: TimeInterval = 0.070
    /// The character interval starts to shorten after this many repeats.
    public static let characterAccelerationStart = 6
    /// After this many character repeats, whole words are deleted.
    public static let characterRepeatsBeforeWords = 11
    public static let wordInterval: TimeInterval = 0.185
    public static let fastestWordInterval: TimeInterval = 0.140
    /// The word interval starts to shorten after this many word deletes.
    public static let wordAccelerationStart = 5

    /// How long to wait before the next repeat, once `characterRepeats` character repeats and
    /// `wordDeletes` word deletes have run since the touch came down.
    public static func delay(afterCharacterRepeats characterRepeats: Int, wordDeletes: Int) -> TimeInterval {
        if characterRepeats <= 0, wordDeletes <= 0 { return initialDelay }
        if wordDeletes > 0 || characterRepeats >= characterRepeatsBeforeWords {
            let over = wordDeletes - wordAccelerationStart + 1
            guard over > 0 else { return wordInterval }
            return max(fastestWordInterval, wordInterval - Double(over) * 0.009)
        }
        let over = characterRepeats - characterAccelerationStart + 1
        guard over > 0 else { return characterInterval }
        return max(fastestCharacterInterval, characterInterval - Double(over) * 0.004)
    }
}

/// What one Backspace repeat tick should do.
public struct YapBackspaceStep: Equatable, Sendable {
    public enum Unit: String, Sendable {
        case grapheme
        case word
    }

    public enum StopReason: String, Sendable {
        /// There is nothing before the cursor.
        case emptyContext
        /// The host showed the same context for two ticks: deleting on would be blind.
        case staleProxy
        /// The host deleted part of a grapheme cluster. Deleting on could take too much.
        case splitGrapheme
        /// The touch ended or was cancelled.
        case cancelled
    }

    public var unit: Unit
    /// How many grapheme clusters to delete, one `deleteBackward()` each. Zero when stopped.
    public var graphemesToDelete: Int
    /// When to tick again. `nil` when the repeat has stopped.
    public var nextDelay: TimeInterval?
    public var stopReason: StopReason?
    /// This is the first whole-word delete of the hold. Worth one haptic.
    public var isWordTransition: Bool

    static func stopped(_ reason: StopReason) -> YapBackspaceStep {
        YapBackspaceStep(
            unit: .grapheme, graphemesToDelete: 0, nextDelay: nil, stopReason: reason, isWordTransition: false
        )
    }
}

/// The held-Backspace repeat: what each tick deletes, when the next one comes, and when to
/// stop. It owns no timer and deletes nothing itself.
public struct YapBackspaceEngine: Equatable, Sendable {
    public private(set) var isActive = false
    public private(set) var characterRepeats = 0
    public private(set) var wordDeletes = 0
    public private(set) var unchangedTicks = 0

    private var lastObserved: String?
    private var hasObservation = false
    private var lastDeletedGraphemes = 0

    public init() {}

    /// Backspace came down and the first delete (or undo) has run. Returns the delay before
    /// the first repeat.
    ///
    @discardableResult
    public mutating func begin() -> TimeInterval {
        isActive = true
        characterRepeats = 0
        wordDeletes = 0
        unchangedTicks = 0
        lastObserved = nil
        hasObservation = false
        lastDeletedGraphemes = 0
        return YapBackspaceSchedule.initialDelay
    }

    /// The touch ended or was cancelled.
    public mutating func end() {
        isActive = false
        lastObserved = nil
        hasObservation = false
        lastDeletedGraphemes = 0
    }

    /// One repeat tick.
    ///
    /// - Parameters:
    ///   - observedContext: What the host reports before the cursor right now. A tick that
    ///     sees what the tick before it saw, despite the delete in between, is an unchanged tick.
    ///   - hasText: The host's `hasText`.
    ///   - effectiveContext: The text to measure a word against, from the shadow engine.
    ///   - shadowHasContent: The shadow buffer still knows of text before the cursor.
    public mutating func repeatTick(
        observedContext: String?,
        hasText: Bool,
        effectiveContext: String,
        shadowHasContent: Bool
    ) -> YapBackspaceStep {
        guard isActive else { return .stopped(.cancelled) }

        if let observedContext {
            if observedContext.isEmpty, !shadowHasContent {
                return stop(.emptyContext)
            }
            if Self.isSplitGrapheme(
                previous: lastObserved, current: observedContext, deletedGraphemes: lastDeletedGraphemes
            ) {
                return stop(.splitGrapheme)
            }
            if hasObservation, lastObserved == observedContext {
                unchangedTicks += 1
                if unchangedTicks >= 2 { return stop(.staleProxy) }
            } else {
                unchangedTicks = 0
            }
        } else if !shadowHasContent, !hasText {
            // No context, nothing known locally, and the host says the field is empty.
            return stop(.emptyContext)
        }
        lastObserved = observedContext
        hasObservation = true

        let step: YapBackspaceStep
        if characterRepeats < YapBackspaceSchedule.characterRepeatsBeforeWords {
            characterRepeats += 1
            step = YapBackspaceStep(
                unit: .grapheme,
                graphemesToDelete: 1,
                nextDelay: YapBackspaceSchedule.delay(afterCharacterRepeats: characterRepeats, wordDeletes: 0),
                stopReason: nil,
                isWordTransition: false
            )
        } else {
            wordDeletes += 1
            step = YapBackspaceStep(
                unit: .word,
                graphemesToDelete: max(1, Self.wordDeletionLength(in: effectiveContext)),
                nextDelay: YapBackspaceSchedule.delay(afterCharacterRepeats: characterRepeats, wordDeletes: wordDeletes),
                stopReason: nil,
                isWordTransition: wordDeletes == 1
            )
        }
        lastDeletedGraphemes = step.graphemesToDelete
        return step
    }

    private mutating func stop(_ reason: YapBackspaceStep.StopReason) -> YapBackspaceStep {
        end()
        return .stopped(reason)
    }

    /// Whether the host took only part of a grapheme cluster on the last delete: its context
    /// lost some of the cluster's scalars but not all of them.
    static func isSplitGrapheme(previous: String?, current: String, deletedGraphemes: Int) -> Bool {
        guard let previous, deletedGraphemes > 0, previous.count >= deletedGraphemes else { return false }
        let expected = previous.dropLast(deletedGraphemes)
        let previousScalars = previous.unicodeScalars.count
        let expectedScalars = expected.unicodeScalars.count
        let currentScalars = current.unicodeScalars.count
        guard currentScalars > expectedScalars, currentScalars < previousScalars else { return false }
        return previous.unicodeScalars.starts(with: current.unicodeScalars)
    }

    /// How many grapheme clusters one whole-word delete removes from the end of `context`.
    ///
    /// Trailing spaces go first, then one run: letters, digits and apostrophes together, or
    /// punctuation together, or a single emoji. A newline is always one unit of its own, and
    /// no run crosses one.
    public static func wordDeletionLength(in context: String) -> Int {
        var index = context.endIndex
        func previous() -> Character? {
            index > context.startIndex ? context[context.index(before: index)] : nil
        }
        func step() {
            index = context.index(before: index)
        }

        guard let last = previous() else { return 0 }
        if last.isNewline { return 1 }

        var count = 0
        while let character = previous(), YapTextClass.isInlineSpace(character) {
            step()
            count += 1
        }
        guard let first = previous(), !first.isNewline else { return count }

        if YapTextClass.isEmoji(first) { return count + 1 }
        if YapTextClass.isWordCharacter(first) {
            while let character = previous(), YapTextClass.isWordCharacter(character) {
                step()
                count += 1
            }
            return count
        }
        while let character = previous(),
              !character.isWhitespace, !YapTextClass.isWordCharacter(character), !YapTextClass.isEmoji(character) {
            step()
            count += 1
        }
        return count
    }
}

// MARK: - Trackpad

/// One coalesced trackpad movement.
public struct YapTrackpadStep: Equatable, Sendable {
    /// Grapheme clusters moved: positive to the right.
    public var graphemeSteps: Int
    /// The same movement in UTF-16 units, for `adjustTextPosition(byCharacterOffset:)`.
    public var utf16Offset: Int
    /// Play one selection tick.
    public var firesSelectionHaptic: Bool
    /// The cursor reached an end of the document and some movement was dropped.
    public var clamped: Bool
    /// The text on the side the finger moved toward is not known, or is known only part of
    /// the way: the cursor stopped where the known text does, or did not move at all. The
    /// width of the next grapheme cluster cannot be guessed.
    public var stoppedForUnknownContext: Bool

    public static let none = YapTrackpadStep(
        graphemeSteps: 0, utf16Offset: 0, firesSelectionHaptic: false, clamped: false,
        stoppedForUnknownContext: false
    )
}

/// The spacebar trackpad: when a held Space becomes one, and how finger travel becomes
/// cursor travel (spec section 3.7.2). Horizontal only.
public struct YapTrackpadEngine: Equatable, Sendable {
    /// A Space touch held still this long becomes the trackpad.
    public static let holdDuration: TimeInterval = 0.380
    /// Moving further than this before the hold completes cancels it.
    public static let movementSlop = 12.0
    public static let slowVelocity = 120.0
    public static let fastVelocity = 400.0
    public static let slowPointsPerCharacter = 10.0
    public static let mediumPointsPerCharacter = 5.5
    public static let fastPointsPerCharacter = 3.5
    /// Selection ticks are at least this far apart.
    public static let hapticInterval: TimeInterval = 0.045
    /// Points of travel per character while the finger slides along Space: one fixed
    /// pitch at any speed, so the cursor keeps pace with the finger.
    public static let slidePointsPerCharacter = 8.5

    public enum Phase: String, Sendable {
        case idle
        /// A finger is on Space and may yet become the trackpad.
        case candidate
        case active
        /// The hold was broken. The touch is an ordinary Space again.
        case cancelled
    }

    public private(set) var phase: Phase = .idle

    private var beganAt: TimeInterval = 0
    private var beganX = 0.0
    private var beganY = 0.0
    private var lastEventAt: TimeInterval = 0
    private var lastVelocity = 0.0
    private var residual = 0.0
    private var lastHapticAt: TimeInterval?
    /// A fixed pitch for this activation, instead of one that follows the finger's speed.
    private var fixedPointsPerCharacter: Double?

    public init() {}

    // MARK: Activation

    /// A finger came down on Space.
    public mutating func beginCandidate(x: Double, y: Double, now: TimeInterval) {
        self = YapTrackpadEngine()
        phase = .candidate
        beganAt = now
        beganX = x
        beganY = y
    }

    /// The Space touch moved. Returns the phase afterwards: too much travel before the hold
    /// completes cancels it, and a hold that has lasted long enough activates.
    @discardableResult
    public mutating func candidateMoved(x: Double, y: Double, now: TimeInterval) -> Phase {
        guard phase == .candidate else { return phase }
        let dx = x - beganX
        let dy = y - beganY
        if (dx * dx + dy * dy).squareRoot() > Self.movementSlop {
            phase = .cancelled
            return phase
        }
        activateIfReady(now: now)
        return phase
    }

    /// Another touch began. A Space that has not become the trackpad yet never will.
    public mutating func secondTouchBegan() {
        if phase == .candidate { phase = .cancelled }
    }

    /// Activates once the hold has lasted long enough. Returns whether it is now active.
    @discardableResult
    public mutating func activateIfReady(now: TimeInterval) -> Bool {
        if phase == .candidate, now - beganAt >= Self.holdDuration {
            activate(now: now)
        }
        return phase == .active
    }

    /// Becomes the trackpad now.
    ///
    /// - Parameter pointsPerCharacter: A fixed pitch, for a finger sliding along Space.
    ///   `nil` for the held Space, whose pitch follows the finger's speed.
    public mutating func activate(now: TimeInterval, pointsPerCharacter: Double? = nil) {
        phase = .active
        lastEventAt = now
        lastVelocity = 0
        residual = 0
        lastHapticAt = nil
        fixedPointsPerCharacter = pointsPerCharacter.flatMap { $0 > 0 ? $0 : nil }
    }

    /// The touch ended or was cancelled. Returns whether it should insert a Space: only a
    /// touch that never became the trackpad does.
    @discardableResult
    public mutating func end() -> Bool {
        let insertsSpace = phase == .candidate || phase == .cancelled
        self = YapTrackpadEngine()
        return insertsSpace
    }

    // MARK: Movement

    /// Points of finger travel per character at a given speed: 10 below 120 pt/s, falling in
    /// a straight line to 5.5 at 400 pt/s, and 3.5 above that.
    public static func pointsPerCharacter(velocity: Double) -> Double {
        let speed = abs(velocity)
        if speed < slowVelocity { return slowPointsPerCharacter }
        if speed <= fastVelocity {
            let progress = (speed - slowVelocity) / (fastVelocity - slowVelocity)
            return slowPointsPerCharacter + (mediumPointsPerCharacter - slowPointsPerCharacter) * progress
        }
        return fastPointsPerCharacter
    }

    /// Adds horizontal travel and returns the cursor movement it amounts to.
    ///
    /// - Parameters:
    ///   - deltaX: Points moved since the last call. Positive is to the right.
    ///   - contextBefore: The text before the cursor. `nil` when it is not known, in which
    ///     case nothing moves left. Empty means the start of the document.
    ///   - contextAfter: The text after the cursor, with the same meaning for `nil` and empty.
    ///   - contextBeforeIsWindow: `contextBefore` is only the end of the text before the
    ///     cursor, and what lies before it is not known. Running out of it is then a stop at
    ///     unknown text, not the start of the document.
    public mutating func accumulate(
        deltaX: Double,
        now: TimeInterval,
        contextBefore: String?,
        contextAfter: String?,
        contextBeforeIsWindow: Bool = false
    ) -> YapTrackpadStep {
        guard phase == .active else { return .none }
        let elapsed = now - lastEventAt
        if elapsed > 0 {
            lastVelocity = abs(deltaX) / elapsed
        }
        lastEventAt = now
        residual += deltaX / (fixedPointsPerCharacter ?? Self.pointsPerCharacter(velocity: lastVelocity))

        let whole = Int(residual.rounded(.towardZero))
        guard whole != 0 else { return .none }
        residual -= Double(whole)

        let movement = Self.utf16Offset(
            graphemeSteps: whole, contextBefore: contextBefore, contextAfter: contextAfter
        )
        let dropped = movement.graphemeSteps != whole
        let unknown = whole > 0
            ? contextAfter == nil
            : contextBefore == nil || (dropped && contextBeforeIsWindow)
        if dropped {
            // Travel past an end of the document, or into text that is not known, is not
            // saved up for the way back.
            residual = 0
        }
        var fires = false
        if movement.graphemeSteps != 0,
           lastHapticAt.map({ now - $0 >= Self.hapticInterval }) ?? true {
            fires = true
            lastHapticAt = now
        }
        return YapTrackpadStep(
            graphemeSteps: movement.graphemeSteps,
            utf16Offset: movement.utf16Offset,
            firesSelectionHaptic: fires,
            clamped: dropped && !unknown,
            stoppedForUnknownContext: unknown
        )
    }

    /// Turns a number of grapheme clusters into the UTF-16 offset that crosses exactly those
    /// clusters, stopping at the end of what is known. An emoji is one step and as many
    /// UTF-16 units as it is wide.
    ///
    /// A `nil` context on the side being moved toward moves nothing. The next grapheme
    /// cluster may be one UTF-16 unit or eleven, and an offset that lands inside an emoji
    /// leaves the cursor where the next key would break it apart.
    public static func utf16Offset(
        graphemeSteps: Int,
        contextBefore: String?,
        contextAfter: String?
    ) -> (graphemeSteps: Int, utf16Offset: Int) {
        guard graphemeSteps != 0 else { return (0, 0) }
        if graphemeSteps > 0 {
            guard let contextAfter else { return (0, 0) }
            var moved = 0
            var offset = 0
            for character in contextAfter.prefix(graphemeSteps) {
                moved += 1
                offset += character.utf16.count
            }
            return (moved, offset)
        }
        guard let contextBefore else { return (0, 0) }
        var moved = 0
        var offset = 0
        for character in contextBefore.suffix(-graphemeSteps) {
            moved += 1
            offset += character.utf16.count
        }
        return (-moved, -offset)
    }
}
