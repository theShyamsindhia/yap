import CoreGraphics
import Foundation

// Turns raw finger events on the key deck into the things the keyboard should do, in the
// order it should do them. No views, no timers, no haptics: the surface feeds in touches and
// clock ticks and carries out the effects it gets back.
//
// The rule that keeps two-thumb typing in order: a key shows it is pressed the moment a
// finger lands, and types when the finger lifts, unless another finger lands first. Then the
// older key types at once, before the new finger is dealt with.
//
// The arbiter knows gestures, not text. It reports that Shift was held or tapped and leaves
// what that does to the Shift state, to capitals and to the cursor with whoever owns the
// text: it is only told how Shift stands (`shiftMode`) so callouts and alternates show the
// right case.

/// One finger event, as UIKit reports it.
public struct YapTouchEvent: Equatable, Sendable {
    /// Stable for the life of one finger contact.
    public var touchID: UInt64
    /// In the keyboard view's coordinates, the same space as the layout.
    public var point: CGPoint
    /// `UITouch.timestamp`.
    public var timestamp: TimeInterval

    public init(touchID: UInt64, point: CGPoint, timestamp: TimeInterval) {
        self.touchID = touchID
        self.point = point
        self.timestamp = timestamp
    }
}

public enum YapTouchRole: Equatable, Sendable {
    case character
    /// Shift, held or about to be tapped.
    case shiftChord
    /// `123`, `ABC` or `#+=`, held or about to be tapped. `origin` is the layer to go back to.
    case layerChord(origin: YapKeyboardLayer)
    case spacebar(isTrackpad: Bool)
    case backspace
    /// A character key whose row of alternates is open.
    case alternatePicker
    /// Return, Globe or Mic.
    case action(YapKeyID)
}

/// One finger that is down on the deck.
public struct YapActiveTouch: Equatable, Sendable {
    public let id: UInt64
    public let beganAt: TimeInterval
    /// Order of arrival, for fingers that land at the same instant.
    public let sequence: UInt64
    public let beganPoint: CGPoint
    public internal(set) var currentPoint: CGPoint
    public internal(set) var startKey: YapKeyID?
    public internal(set) var role: YapTouchRole
    /// What this finger had to type has been typed.
    public internal(set) var committed = false
    /// This finger will type nothing.
    public internal(set) var cancelled = false
    /// Something was typed while this Shift or layer key was held.
    public internal(set) var modifierConsumed = false
    public internal(set) var alternateOpened = false

    /// The character key this finger would type on lift.
    var currentSpec: YapKeySpec?
    /// The key whose touch area the finger is in, and that area, for slide hysteresis.
    var regionID: YapKeyID?
    var regionFrame: CGRect?
    var highlightedKey: YapKeyID?
    var calloutVisible = false
    /// Whether this finger's letter is a capital, settled when it landed.
    var uppercase = false
    var alternateDeadline: TimeInterval?
    var trackpadDeadline: TimeInterval?
    var longPressDeadline: TimeInterval?
    var ribbon: YapAlternateRibbonGeometry?
    var ribbonSelection: Int?
    var ribbonAnchor: CGPoint = .zero
    var ribbonTracking = false
    var insideTarget = true
    var backspaceEnded = false
    var trackpadLastX: CGFloat = 0

    /// The character key this finger is on.
    public var currentKey: YapKeyID? {
        currentSpec?.id
    }

    var isPendingCharacter: Bool {
        !committed && !cancelled && (role == .character || role == .alternatePicker)
    }

    var isLayerChord: Bool {
        if case .layerChord = role { return true }
        return false
    }
}

/// Which click a key makes. The surface plays one input click and one light tap for any.
public enum YapKeyFeedbackKind: String, Sendable {
    case character
    case space
    case delete
    /// Shift, `123`, Return, Globe, Mic.
    case modifier
}

public enum YapTouchFeedback: Equatable, Sendable {
    /// A key went down: click and light haptic, once.
    case keyDown(YapKeyFeedbackKind)
    /// Space turned into a trackpad: medium haptic, no click.
    case trackpadActivated
    /// A different alternate is selected: selection haptic, no click.
    case alternateSelectionChanged
}

/// How Shift stands, as far as the keys' labels go. Whoever owns the Shift state sets it on
/// the arbiter after every change.
public enum YapTouchShiftMode: String, Sendable {
    case off
    /// On for the next letter only.
    case once
    /// Caps Lock.
    case locked
}

/// One character to type.
public struct YapCharacterCommit: Equatable, Sendable {
    public var touchID: UInt64
    public var key: YapKeyID
    /// The character in the case the arbiter showed for it: for a host that applies no
    /// Shift of its own.
    public var text: String
    /// The key's character without Shift, or the alternate exactly as it was picked: for a
    /// host whose typing engine applies Shift itself.
    public var base: String
    /// The key was reached by sliding off Shift.
    public var isShiftChord: Bool
    /// Picked from a row of alternates.
    public var isAlternate: Bool

    public init(
        touchID: UInt64, key: YapKeyID, text: String, base: String,
        isShiftChord: Bool = false, isAlternate: Bool = false
    ) {
        self.touchID = touchID
        self.key = key
        self.text = text
        self.base = base
        self.isShiftChord = isShiftChord
        self.isAlternate = isAlternate
    }
}

public enum YapLayerChangeCause: String, Sendable {
    /// A layer key went down.
    case toggle
    /// A held layer key was let go after typing.
    case chordEnded
    /// Space, Return or an apostrophe sent the deck back to letters.
    case autoReturn
    case cancelled
    case external
}

/// One thing for the keyboard surface to do. Effects come back in the order to do them.
public enum YapTouchEffect: Equatable, Sendable {
    case feedback(YapTouchFeedback)
    /// Draw `key` pressed for this finger, or nothing pressed when nil.
    case highlight(touchID: UInt64, key: YapKeyID?)
    case showCallout(touchID: UInt64, geometry: YapCalloutGeometry, label: String)
    /// The finger slid to another key: move its callout. No click.
    case updateCallout(touchID: UInt64, geometry: YapCalloutGeometry, label: String)
    /// Remove this finger's callout after `linger` seconds: 0.065 on an ordinary lift, 0
    /// when another finger took over or the touch was cancelled.
    case dismissCallout(touchID: UInt64, linger: TimeInterval)
    case openAlternates(touchID: UInt64, geometry: YapAlternateRibbonGeometry, selectedIndex: Int)
    /// A different cell is selected, or none once the finger has left the row.
    case updateAlternates(touchID: UInt64, selectedIndex: Int?)
    case dismissAlternates(touchID: UInt64)
    case commitCharacter(YapCharacterCommit)
    case commitSpace(touchID: UInt64)
    case commitReturn(touchID: UInt64)
    /// A finger came down on Shift. Letters are capitals while it stays.
    case shiftHoldBegan(touchID: UInt64)
    /// The finger left Shift. With `wasChord` false nothing was typed meanwhile: a tap.
    case shiftHoldEnded(touchID: UInt64, wasChord: Bool)
    /// The Shift touch was cancelled. Not a tap.
    case shiftHoldCancelled(touchID: UInt64)
    /// Show this layer. `YapTouchArbiter.snapshot` already holds its layout.
    case layerChanged(YapKeyboardLayer, cause: YapLayerChangeCause)
    /// Delete once now and start repeating.
    case backspaceDown(touchID: UInt64)
    /// Stop repeating.
    case backspaceUp(touchID: UInt64)
    case trackpadBegan(touchID: UInt64)
    /// The finger moved `deltaX` points sideways since the last report.
    case trackpadMoved(touchID: UInt64, deltaX: CGFloat)
    case trackpadEnded(touchID: UInt64)
    /// Fade keycap labels out for the trackpad, or back in.
    case keycapLabelsDimmed(Bool)
    case globeTap(touchID: UInt64)
    /// Show the input-mode list from the Globe key at `keyFrame`.
    case globeLongPress(touchID: UInt64, keyFrame: CGRect)
    case micTap(touchID: UInt64)
}

public extension Sequence where Element == YapTouchEffect {
    /// The text these effects type, in order: characters, spaces and newlines.
    var committedText: String {
        var text = ""
        for effect in self {
            switch effect {
            case .commitCharacter(let commit): text += commit.text
            case .commitSpace: text += " "
            case .commitReturn: text += "\n"
            default: break
            }
        }
        return text
    }
}

public struct YapTouchArbiter: Sendable {
    // MARK: Constants

    /// Fingers tracked at once. A fifth is ignored.
    public static let maximumTouches = 4
    /// How long a key is held before its alternates open.
    public static let alternateDelay: TimeInterval = 0.375
    /// How long Space is held still before it becomes a trackpad.
    public static let trackpadDelay: TimeInterval = 0.380
    /// How far a finger on Space may drift and still count as still.
    public static let trackpadSlop: CGFloat = 12
    /// How long Globe is held before the input-mode list opens. Not in the spec; fixed here.
    public static let globeLongPressDelay: TimeInterval = 0.5
    /// How long keycap labels take to fade out when the trackpad starts, and back in after.
    public static let trackpadLabelFadeOut: TimeInterval = 0.150
    public static let trackpadLabelFadeIn: TimeInterval = 0.120
    /// How long a callout stays after an ordinary lift.
    public static let calloutLinger: TimeInterval = 0.065
    /// How far past a key's touch area a sliding finger must go before the next key takes it.
    public static let retargetHysteresis: CGFloat = 4
    /// A finger this far above the deck has left the keyboard.
    public static let cancelAbove: CGFloat = 28
    /// A finger this far below the deck has left the keyboard.
    public static let cancelBelow: CGFloat = 36

    // MARK: State

    public private(set) var layoutRequest: YapKeyLayoutRequest
    /// The layout touches are resolved against. Redraw from this after `.layerChanged`.
    public private(set) var snapshot: YapKeyLayoutSnapshot
    /// What the hitbox engine may use. Update the previous character and word state after
    /// every edit; they are read once per touch-down.
    public var hitboxContext: YapAdaptiveHitboxContext
    /// How Shift stands. Set it from the Shift state after every change. Within one event
    /// the arbiter works out for itself that a letter uses up `.once`.
    public var shiftMode: YapTouchShiftMode = .off
    /// Fingers that are down, in the order they landed.
    public private(set) var touches: [YapActiveTouch] = []

    private var nextSequence: UInt64 = 0
    /// A layer to show once the keys still held on the current one are let go.
    private var pendingLayer: YapKeyboardLayer?
    private var pendingLayerCause: YapLayerChangeCause = .autoReturn

    public init(layout request: YapKeyLayoutRequest, hitboxContext: YapAdaptiveHitboxContext? = nil) {
        var resolved = request
        resolved.layer = request.keyboardType.resolvedLayer(request.layer)
        self.layoutRequest = resolved
        self.snapshot = YapKeyLayoutEngine.layout(resolved)
        self.hitboxContext = hitboxContext ?? YapAdaptiveHitboxContext(keyboardType: request.keyboardType)
    }

    public var layer: YapKeyboardLayer {
        snapshot.layer
    }

    public var isShiftHeld: Bool {
        touches.contains { $0.role == .shiftChord && !$0.cancelled }
    }

    /// Whether letters are capitals right now: Shift is on, or a finger is holding it.
    public var isUppercase: Bool {
        isShiftHeld || shiftMode != .off
    }

    public var isTrackpadActive: Bool {
        touches.contains { $0.role == .spacebar(isTrackpad: true) && !$0.cancelled }
    }

    /// When `tick(now:)` next has something to do. Schedule one timer for this.
    public var nextDeadline: TimeInterval? {
        var earliest: TimeInterval?
        for touch in touches where !touch.cancelled && !touch.committed {
            for deadline in [touch.alternateDeadline, touch.trackpadDeadline, touch.longPressDeadline] {
                if let deadline, earliest.map({ deadline < $0 }) ?? true {
                    earliest = deadline
                }
            }
        }
        return earliest
    }

    // MARK: Events

    /// Fingers that landed in one `touchesBegan`. They are taken oldest first; fingers
    /// with the same timestamp keep the order UIKit delivered them in.
    public mutating func touchesBegan(_ events: [YapTouchEvent]) -> [YapTouchEffect] {
        let ordered = events.enumerated().sorted { left, right in
            left.element.timestamp != right.element.timestamp
                ? left.element.timestamp < right.element.timestamp
                : left.offset < right.offset
        }
        var effects: [YapTouchEffect] = []
        for entry in ordered {
            effects += touchBegan(entry.element)
        }
        return effects
    }

    public mutating func touchBegan(_ event: YapTouchEvent) -> [YapTouchEffect] {
        var effects = fireTimers(now: event.timestamp)
        effects += began(event)
        effects += settle()
        return effects
    }

    public mutating func touchMoved(_ event: YapTouchEvent) -> [YapTouchEffect] {
        var effects = fireTimers(now: event.timestamp)
        if let index = index(of: event.touchID) {
            effects += moved(at: index, event: event)
        }
        effects += settle()
        return effects
    }

    public mutating func touchEnded(_ event: YapTouchEvent) -> [YapTouchEffect] {
        var effects = fireTimers(now: event.timestamp)
        if let index = index(of: event.touchID) {
            // Where the finger lifted counts, even if no move reported it.
            if touches[index].currentPoint != event.point {
                effects += moved(at: index, event: event)
            }
            effects += ended(at: index)
        }
        effects += settle()
        return effects
    }

    /// The system took one finger away. It types nothing.
    public mutating func touchCancelled(_ event: YapTouchEvent) -> [YapTouchEffect] {
        var effects: [YapTouchEffect] = []
        if let index = index(of: event.touchID) {
            effects += cancelTouch(at: index)
            touches.remove(at: index)
        }
        effects += settle()
        return effects
    }

    /// The clock reached `now`: open alternates, start the trackpad, or fire a Globe long
    /// press that has come due.
    public mutating func tick(now: TimeInterval) -> [YapTouchEffect] {
        var effects = fireTimers(now: now)
        effects += settle()
        return effects
    }

    /// The keyboard went away, the field changed, or the layout changed: every finger is
    /// dropped and nothing is typed.
    public mutating func cancelAll() -> [YapTouchEffect] {
        var effects = cancelTouches()
        effects += settle()
        return effects
    }

    // MARK: Layout and layer from outside

    /// New bounds or field traits. Fingers are dropped only when keys actually move: a
    /// change to Return's label or to whether it is enabled leaves them alone. A nil
    /// `layer` keeps the current layer, or picks the field's initial one for a new
    /// keyboard type.
    public mutating func updateLayout(_ request: YapKeyLayoutRequest) -> [YapTouchEffect] {
        var effects: [YapTouchEffect] = []
        let typeChanged = request.keyboardType != layoutRequest.keyboardType
        var probe = request
        probe.layer = request.layer ?? (typeChanged ? nil : snapshot.layer)
        var current = snapshot.layer
        if !probe.hasSameGeometry(as: layoutRequest) {
            effects += cancelTouches()
            // A layer key that was cancelled just now hands back the layer it came from.
            current = pendingLayer ?? snapshot.layer
            pendingLayer = nil
        }

        var resolved = request
        resolved.layer = request.keyboardType.resolvedLayer(request.layer ?? (typeChanged ? nil : current))
        let previousLayer = snapshot.layer
        layoutRequest = resolved
        snapshot = YapKeyLayoutEngine.layout(resolved)
        hitboxContext.keyboardType = request.keyboardType
        if snapshot.layer != previousLayer {
            effects.append(.layerChanged(snapshot.layer, cause: .external))
        }
        return effects
    }

    /// Shows `layer`, dropping any fingers that are down.
    public mutating func setLayer(_ layer: YapKeyboardLayer) -> [YapTouchEffect] {
        var effects = cancelTouches()
        pendingLayer = nil
        effects += applyLayer(layoutRequest.keyboardType.resolvedLayer(layer), cause: .external)
        return effects
    }

    /// Asks for the letters layer the way Space does: now if no key is waiting to type,
    /// otherwise as soon as the keys still held have typed, and when a held `123` lifts.
    /// Safe to call for a typing engine's own "back to letters" verdict; it never drops a
    /// finger.
    public mutating func requestReturnToLetters() -> [YapTouchEffect] {
        requestLetters()
        return settle()
    }

    // MARK: Down

    private mutating func began(_ event: YapTouchEvent) -> [YapTouchEffect] {
        guard !snapshot.isCollapsed, index(of: event.touchID) == nil else { return [] }
        guard touches.count < Self.maximumTouches else { return [] }
        // While Space is a trackpad the keycaps are blank and nothing else is typed.
        guard !isTrackpadActive else { return [] }

        // The finger aimed at the layout that was on screen, so resolve the key before
        // anything an older finger commits can change it.
        let point = snapshot.clampedToDeck(event.point)
        let resolution = YapAdaptiveHitboxEngine.resolveTouchDown(at: point, in: snapshot, context: hitboxContext)
        guard let key = resolution.key, key.role != .blank else { return [] }
        // A disabled Return is not a key press at all: no click, no haptic, no effect.
        if key.role == .return, !key.isEnabled { return [] }

        var effects = commitPending()
        let isAlone = touches.isEmpty
        let touchID = event.touchID
        for index in touches.indices {
            // A second finger means Space is being typed, not held.
            touches[index].trackpadDeadline = nil
            if touches[index].role == .backspace, !touches[index].backspaceEnded, !touches[index].cancelled {
                touches[index].backspaceEnded = true
                effects.append(.backspaceUp(touchID: touches[index].id))
            }
        }

        nextSequence += 1
        var touch = YapActiveTouch(
            id: touchID, beganAt: event.timestamp, sequence: nextSequence,
            beganPoint: event.point, currentPoint: event.point, startKey: key.id, role: .character
        )
        touch.regionID = key.id
        touch.regionFrame = key.hitFrame

        let isModifier = key.role == .shift || key.role.isLayerToggle
        if !isModifier {
            // Anything pressed under a held Shift or layer key makes that hold a chord.
            for index in touches.indices where !touches[index].cancelled {
                if touches[index].role == .shiftChord || touches[index].isLayerChord {
                    touches[index].modifierConsumed = true
                }
            }
        }

        switch key.role {
        case .character:
            touch.role = .character
            touch.currentSpec = key
            touch.uppercase = isUppercase
            effects.append(.feedback(.keyDown(.character)))
            effects.append(.highlight(touchID: touchID, key: key.id))
            touch.highlightedKey = key.id
            effects += presentCallout(for: &touch, key: key)
            touch.alternateDeadline = key.hasAlternates ? event.timestamp + Self.alternateDelay : nil
            insert(touch)

        case .shift:
            touch.role = .shiftChord
            touch.highlightedKey = key.id
            insert(touch)
            effects.append(.feedback(.keyDown(.modifier)))
            effects.append(.highlight(touchID: touchID, key: key.id))
            effects.append(.shiftHoldBegan(touchID: touchID))

        case .layerToggle(let target):
            let origin = pendingLayer ?? snapshot.layer
            pendingLayer = nil
            touch.role = .layerChord(origin: origin)
            effects.append(.feedback(.keyDown(.modifier)))
            effects += applyLayer(target, cause: .toggle)
            // The key under the finger now belongs to the new layer.
            let under = snapshot.hitKey(at: point)
            touch.regionID = under?.id
            touch.regionFrame = under?.hitFrame
            touch.highlightedKey = under?.id
            effects.append(.highlight(touchID: touchID, key: under?.id))
            insert(touch)

        case .space:
            touch.role = .spacebar(isTrackpad: false)
            touch.highlightedKey = key.id
            touch.trackpadDeadline = isAlone ? event.timestamp + Self.trackpadDelay : nil
            effects.append(.feedback(.keyDown(.space)))
            effects.append(.highlight(touchID: touchID, key: key.id))
            insert(touch)

        case .delete:
            touch.role = .backspace
            touch.highlightedKey = key.id
            effects.append(.feedback(.keyDown(.delete)))
            effects.append(.highlight(touchID: touchID, key: key.id))
            effects.append(.backspaceDown(touchID: touchID))
            insert(touch)

        case .return, .globe, .mic:
            touch.role = .action(key.id)
            touch.highlightedKey = key.id
            if key.role == .globe {
                touch.longPressDeadline = event.timestamp + Self.globeLongPressDelay
            }
            effects.append(.feedback(.keyDown(.modifier)))
            effects.append(.highlight(touchID: touchID, key: key.id))
            insert(touch)

        case .blank:
            break
        }
        return effects
    }

    /// Keeps `touches` in landing order: by timestamp, then by arrival.
    private mutating func insert(_ touch: YapActiveTouch) {
        let position = touches.firstIndex { $0.beganAt > touch.beganAt } ?? touches.count
        touches.insert(touch, at: position)
    }

    /// The rollover rule. Everything older fingers were about to type is typed now, oldest
    /// first, so a new finger can never get ahead of them.
    ///
    /// - Parameter charactersOnly: Leave Space and Return waiting for their own lift.
    private mutating func commitPending(charactersOnly: Bool = false) -> [YapTouchEffect] {
        var effects: [YapTouchEffect] = []
        for index in touches.indices where !touches[index].committed && !touches[index].cancelled {
            switch touches[index].role {
            case .character, .shiftChord, .layerChord:
                if touches[index].currentSpec != nil {
                    effects += commitCharacter(at: index, linger: 0)
                }
            case .alternatePicker:
                effects += commitAlternate(at: index)
            case .spacebar(isTrackpad: false) where !charactersOnly:
                effects += commitSpace(at: index)
            case .action(.return) where !charactersOnly:
                if touches[index].insideTarget {
                    effects += commitReturn(at: index)
                }
            default:
                break
            }
        }
        return effects
    }

    // MARK: Move

    private func hasLeftKeyboard(_ point: CGPoint) -> Bool {
        point.y < snapshot.deckTop - Self.cancelAbove || point.y > snapshot.deckBottom + Self.cancelBelow
    }

    private mutating func moved(at index: Int, event: YapTouchEvent) -> [YapTouchEffect] {
        touches[index].currentPoint = event.point
        guard !touches[index].cancelled else { return [] }
        switch touches[index].role {
        case .character, .shiftChord, .layerChord:
            guard !touches[index].committed else { return [] }
            return retarget(at: index, event: event)

        case .alternatePicker:
            guard !touches[index].committed, let ribbon = touches[index].ribbon else { return [] }
            if !touches[index].ribbonTracking {
                // The finger rests on the key, not on the row. Wait for a real slide.
                let anchor = touches[index].ribbonAnchor
                let travel = ((event.point.x - anchor.x) * (event.point.x - anchor.x)
                    + (event.point.y - anchor.y) * (event.point.y - anchor.y)).squareRoot()
                guard travel >= Self.retargetHysteresis else { return [] }
                touches[index].ribbonTracking = true
            }
            let selection = ribbon.selectedIndex(at: event.point)
            guard selection != touches[index].ribbonSelection else { return [] }
            touches[index].ribbonSelection = selection
            var effects: [YapTouchEffect] = [.updateAlternates(touchID: touches[index].id, selectedIndex: selection)]
            if selection != nil {
                effects.append(.feedback(.alternateSelectionChanged))
            }
            return effects

        case .spacebar(isTrackpad: true):
            let deltaX = event.point.x - touches[index].trackpadLastX
            guard deltaX != 0 else { return [] }
            touches[index].trackpadLastX = event.point.x
            return [.trackpadMoved(touchID: touches[index].id, deltaX: deltaX)]

        case .spacebar(isTrackpad: false):
            guard !touches[index].committed else { return [] }
            if hasLeftKeyboard(event.point) { return cancelTouch(at: index) }
            let began = touches[index].beganPoint
            let travel = ((event.point.x - began.x) * (event.point.x - began.x)
                + (event.point.y - began.y) * (event.point.y - began.y)).squareRoot()
            if travel > Self.trackpadSlop {
                touches[index].trackpadDeadline = nil
            }
            return []

        case .backspace:
            return []

        case .action(let keyID):
            guard !touches[index].committed else { return [] }
            if hasLeftKeyboard(event.point) { return cancelTouch(at: index) }
            guard let frame = touches[index].regionFrame else { return [] }
            let inside = frame.insetBy(dx: -Self.retargetHysteresis, dy: -Self.retargetHysteresis)
                .contains(snapshot.clampedToDeck(event.point))
            guard inside != touches[index].insideTarget else { return [] }
            touches[index].insideTarget = inside
            touches[index].highlightedKey = inside ? keyID : nil
            if !inside { touches[index].longPressDeadline = nil }
            return [.highlight(touchID: touches[index].id, key: inside ? keyID : nil)]
        }
    }

    /// Follows a sliding finger from key to key. A character finger picks up whatever
    /// character it slides onto; a Shift or layer finger does the same and types it on lift.
    private mutating func retarget(at index: Int, event: YapTouchEvent) -> [YapTouchEffect] {
        // Far above or below the deck the finger has left. Past the sides it has only
        // reached the bezel, and still counts as on the edge key.
        if hasLeftKeyboard(event.point) { return cancelTouch(at: index) }
        let point = snapshot.clampedToDeck(event.point)
        if let frame = touches[index].regionFrame,
           frame.insetBy(dx: -Self.retargetHysteresis, dy: -Self.retargetHysteresis).contains(point) {
            return []
        }
        guard let target = snapshot.hitKey(at: point) else { return [] }
        let changed = target.id != touches[index].regionID
        touches[index].regionID = target.id
        touches[index].regionFrame = target.hitFrame
        guard changed else { return [] }

        let touchID = touches[index].id
        var effects: [YapTouchEffect] = []
        if target.role == .character {
            touches[index].currentSpec = target
            touches[index].highlightedKey = target.id
            effects.append(.highlight(touchID: touchID, key: target.id))
            var touch = touches[index]
            effects += presentCallout(for: &touch, key: target)
            touches[index] = touch
            // A new key starts its own wait for alternates. Chords never open them.
            touches[index].alternateDeadline = touches[index].role == .character && target.hasAlternates
                ? event.timestamp + Self.alternateDelay
                : nil
        } else {
            // On a function key there is nothing to type, until the finger slides back.
            touches[index].currentSpec = nil
            touches[index].alternateDeadline = nil
            let ownKey: Bool
            switch touches[index].role {
            case .shiftChord: ownKey = target.role == .shift
            case .layerChord: ownKey = target.role.isLayerToggle
            default: ownKey = false
            }
            touches[index].highlightedKey = ownKey ? target.id : nil
            effects.append(.highlight(touchID: touchID, key: ownKey ? target.id : nil))
            if touches[index].calloutVisible {
                touches[index].calloutVisible = false
                effects.append(.dismissCallout(touchID: touchID, linger: 0))
            }
        }
        return effects
    }

    // MARK: Up

    private mutating func ended(at index: Int) -> [YapTouchEffect] {
        let touch = touches[index]
        var effects: [YapTouchEffect] = []
        guard !touch.cancelled else {
            touches.remove(at: index)
            return effects
        }

        switch touch.role {
        case .character:
            if !touch.committed {
                effects += touch.currentSpec != nil
                    ? commitCharacter(at: index, linger: Self.calloutLinger)
                    : clearPresentation(at: index, linger: 0)
            }
            touches.remove(at: index)

        case .alternatePicker:
            if !touch.committed {
                effects += commitAlternate(at: index)
            }
            touches.remove(at: index)

        case .shiftChord:
            if !touch.committed, touch.currentSpec != nil {
                effects += commitCharacter(at: index, linger: Self.calloutLinger)
            }
            // A letter pressed under Shift and still down is typed now, while Shift counts.
            effects += commitPending(charactersOnly: true)
            effects += clearPresentation(at: index, linger: 0)
            let wasChord = touches[index].modifierConsumed
            touches.remove(at: index)
            if wasChord, shiftMode == .once {
                // Typing under a held Shift uses up a one-letter Shift as well.
                shiftMode = .off
            }
            effects.append(.shiftHoldEnded(touchID: touch.id, wasChord: wasChord))

        case .layerChord:
            if !touch.committed, touch.currentSpec != nil {
                effects += commitCharacter(at: index, linger: Self.calloutLinger)
            }
            effects += clearPresentation(at: index, linger: 0)
            let wasChord = touches[index].modifierConsumed
            // Read the origin now: an apostrophe typed under the hold may have changed it.
            var origin = snapshot.layer
            if case .layerChord(let stored) = touches[index].role { origin = stored }
            touches.remove(at: index)
            if wasChord {
                pendingLayer = origin
                pendingLayerCause = .chordEnded
            }

        case .spacebar(isTrackpad: true):
            touches.remove(at: index)
            effects.append(.trackpadEnded(touchID: touch.id))
            effects.append(.keycapLabelsDimmed(false))

        case .spacebar(isTrackpad: false):
            if !touch.committed {
                effects += commitSpace(at: index)
            }
            touches.remove(at: index)

        case .backspace:
            effects += clearPresentation(at: index, linger: 0)
            if !touch.backspaceEnded {
                effects.append(.backspaceUp(touchID: touch.id))
            }
            touches.remove(at: index)

        case .action(let keyID):
            if !touch.committed, touch.insideTarget {
                switch keyID {
                case .return:
                    effects += commitReturn(at: index)
                case .globe:
                    effects.append(.globeTap(touchID: touch.id))
                case .mic:
                    effects.append(.micTap(touchID: touch.id))
                default:
                    break
                }
            }
            effects += clearPresentation(at: index, linger: 0)
            touches.remove(at: index)
        }
        return effects
    }

    // MARK: Commit

    private mutating func commitCharacter(at index: Int, linger: TimeInterval) -> [YapTouchEffect] {
        guard let key = touches[index].currentSpec, let base = key.output else { return [] }
        let touch = touches[index]
        let isShiftChord = touch.role == .shiftChord
        // A finger sliding off Shift types a capital. Any other finger types what it
        // showed when it landed.
        let shifted: Bool
        switch touch.role {
        case .shiftChord: shifted = true
        case .layerChord: shifted = isUppercase
        default: shifted = touch.uppercase
        }
        let text = key.output(shifted: shifted) ?? base

        var effects: [YapTouchEffect] = [.commitCharacter(YapCharacterCommit(
            touchID: touch.id, key: key.id, text: text, base: base, isShiftChord: isShiftChord
        ))]
        effects += clearPresentation(at: index, linger: linger)
        touches[index].committed = true
        touches[index].alternateDeadline = nil
        if isShiftChord || touch.isLayerChord {
            touches[index].modifierConsumed = true
            touches[index].currentSpec = nil
        }
        afterTyping(text)
        return effects
    }

    private mutating func commitAlternate(at index: Int) -> [YapTouchEffect] {
        let touch = touches[index]
        var effects: [YapTouchEffect] = []
        var typed: String?
        if let ribbon = touch.ribbon, let selection = touch.ribbonSelection, ribbon.items.indices.contains(selection) {
            let item = ribbon.items[selection]
            typed = item
            effects.append(.commitCharacter(YapCharacterCommit(
                touchID: touch.id, key: ribbon.keyID, text: item, base: item, isAlternate: true
            )))
        }
        effects += clearPresentation(at: index, linger: 0)
        touches[index].committed = true
        if let typed {
            afterTyping(typed)
        }
        return effects
    }

    private mutating func commitSpace(at index: Int) -> [YapTouchEffect] {
        var effects: [YapTouchEffect] = [.commitSpace(touchID: touches[index].id)]
        effects += clearPresentation(at: index, linger: 0)
        touches[index].committed = true
        touches[index].trackpadDeadline = nil
        requestLetters()
        return effects
    }

    private mutating func commitReturn(at index: Int) -> [YapTouchEffect] {
        // Return may have been disabled since the finger landed.
        guard snapshot.returnKey.isEnabled else {
            touches[index].committed = true
            return clearPresentation(at: index, linger: 0)
        }
        var effects: [YapTouchEffect] = [.commitReturn(touchID: touches[index].id)]
        effects += clearPresentation(at: index, linger: 0)
        touches[index].committed = true
        requestLetters()
        return effects
    }

    private mutating func afterTyping(_ text: String) {
        // A letter uses up a one-letter Shift, unless a finger is holding Shift down.
        if shiftMode == .once, !isShiftHeld, text.count == 1, text.first?.isLetter == true {
            shiftMode = .off
        }
        if text == "'" || text == "’" || text == "‘" {
            requestLetters()
        }
    }

    /// Space, Return and an apostrophe send the numbers and symbols layers back to letters.
    /// A held layer key goes back to letters when it lifts instead.
    private mutating func requestLetters() {
        guard layoutRequest.keyboardType.returnsToLettersAutomatically else { return }
        if let held = touches.firstIndex(where: { $0.isLayerChord && !$0.cancelled }) {
            touches[held].role = .layerChord(origin: .letters)
            touches[held].modifierConsumed = true
        } else if snapshot.layer != .letters {
            pendingLayer = .letters
            pendingLayerCause = .autoReturn
        }
    }

    // MARK: Timers

    private mutating func fireTimers(now: TimeInterval) -> [YapTouchEffect] {
        var effects: [YapTouchEffect] = []
        for index in touches.indices where !touches[index].cancelled && !touches[index].committed {
            let touchID = touches[index].id
            if let deadline = touches[index].alternateDeadline, deadline <= now {
                touches[index].alternateDeadline = nil
                if touches[index].role == .character, let key = touches[index].currentSpec,
                   let ribbon = YapKeyLayoutEngine.alternateRibbonGeometry(
                       for: key, in: snapshot, shifted: touches[index].uppercase
                   ) {
                    if touches[index].calloutVisible {
                        touches[index].calloutVisible = false
                        effects.append(.dismissCallout(touchID: touchID, linger: 0))
                    }
                    touches[index].role = .alternatePicker
                    touches[index].alternateOpened = true
                    touches[index].ribbon = ribbon
                    touches[index].ribbonSelection = ribbon.defaultIndex
                    touches[index].ribbonAnchor = touches[index].currentPoint
                    touches[index].ribbonTracking = false
                    effects.append(.openAlternates(touchID: touchID, geometry: ribbon, selectedIndex: ribbon.defaultIndex))
                }
            }
            if let deadline = touches[index].trackpadDeadline, deadline <= now {
                touches[index].trackpadDeadline = nil
                if touches[index].role == .spacebar(isTrackpad: false) {
                    touches[index].role = .spacebar(isTrackpad: true)
                    touches[index].trackpadLastX = touches[index].currentPoint.x
                    touches[index].highlightedKey = nil
                    effects.append(.feedback(.trackpadActivated))
                    effects.append(.highlight(touchID: touchID, key: nil))
                    effects.append(.keycapLabelsDimmed(true))
                    effects.append(.trackpadBegan(touchID: touchID))
                }
            }
            if let deadline = touches[index].longPressDeadline, deadline <= now {
                touches[index].longPressDeadline = nil
                if touches[index].role == .action(.globe), touches[index].insideTarget {
                    touches[index].committed = true
                    touches[index].highlightedKey = nil
                    effects.append(.globeLongPress(touchID: touchID, keyFrame: snapshot.key(.globe)?.visualFrame ?? .zero))
                    effects.append(.highlight(touchID: touchID, key: nil))
                }
            }
        }
        return effects
    }

    // MARK: Cancel

    /// Drops one finger: whatever it was showing goes away at once and it types nothing.
    /// The record stays until the finger lifts.
    private mutating func cancelTouch(at index: Int) -> [YapTouchEffect] {
        guard !touches[index].cancelled else { return [] }
        let touch = touches[index]
        var effects = clearPresentation(at: index, linger: 0)
        touches[index].cancelled = true
        touches[index].currentSpec = nil
        touches[index].alternateDeadline = nil
        touches[index].trackpadDeadline = nil
        touches[index].longPressDeadline = nil

        switch touch.role {
        case .backspace:
            if !touch.backspaceEnded {
                touches[index].backspaceEnded = true
                effects.append(.backspaceUp(touchID: touch.id))
            }
        case .spacebar(isTrackpad: true):
            effects.append(.trackpadEnded(touchID: touch.id))
            effects.append(.keycapLabelsDimmed(false))
        case .layerChord(let origin):
            // The layer changed when the key went down. Cancelling takes that back.
            pendingLayer = origin
            pendingLayerCause = .cancelled
        case .shiftChord:
            effects.append(.shiftHoldCancelled(touchID: touch.id))
        default:
            break
        }
        return effects
    }

    private mutating func cancelTouches() -> [YapTouchEffect] {
        var effects: [YapTouchEffect] = []
        for index in touches.indices {
            effects += cancelTouch(at: index)
        }
        touches.removeAll()
        return effects
    }

    // MARK: Helpers

    private func index(of touchID: UInt64) -> Int? {
        touches.firstIndex { $0.id == touchID }
    }

    /// Shows or moves a finger's callout. Keys with no callout (landscape, `.com`) hide it.
    private func presentCallout(for touch: inout YapActiveTouch, key: YapKeySpec) -> [YapTouchEffect] {
        guard let geometry = YapKeyLayoutEngine.calloutGeometry(for: key, in: snapshot) else {
            guard touch.calloutVisible else { return [] }
            touch.calloutVisible = false
            return [.dismissCallout(touchID: touch.id, linger: 0)]
        }
        let shifted = touch.role == .shiftChord ? true : (touch.role == .character ? touch.uppercase : isUppercase)
        let label = key.label(shifted: shifted)
        defer { touch.calloutVisible = true }
        return touch.calloutVisible
            ? [.updateCallout(touchID: touch.id, geometry: geometry, label: label)]
            : [.showCallout(touchID: touch.id, geometry: geometry, label: label)]
    }

    /// Takes down a finger's highlight, callout and alternates.
    private mutating func clearPresentation(at index: Int, linger: TimeInterval) -> [YapTouchEffect] {
        let touchID = touches[index].id
        var effects: [YapTouchEffect] = []
        if touches[index].highlightedKey != nil {
            touches[index].highlightedKey = nil
            effects.append(.highlight(touchID: touchID, key: nil))
        }
        if touches[index].calloutVisible {
            touches[index].calloutVisible = false
            effects.append(.dismissCallout(touchID: touchID, linger: linger))
        }
        if touches[index].ribbon != nil {
            touches[index].ribbon = nil
            touches[index].ribbonSelection = nil
            effects.append(.dismissAlternates(touchID: touchID))
        }
        return effects
    }

    private mutating func applyLayer(_ layer: YapKeyboardLayer, cause: YapLayerChangeCause) -> [YapTouchEffect] {
        guard layer != snapshot.layer else { return [] }
        layoutRequest.layer = layer
        snapshot = YapKeyLayoutEngine.layout(layoutRequest)
        // Keys moved under any finger still down, so each finds its place afresh.
        for index in touches.indices where touches[index].role == .character {
            touches[index].regionID = nil
            touches[index].regionFrame = nil
        }
        return [.layerChanged(layer, cause: cause)]
    }

    /// Shows a layer that was waiting for held keys to lift. A key pressed on the numbers
    /// layer still types its number even though Space, pressed just before it, has asked
    /// for letters.
    private mutating func settle() -> [YapTouchEffect] {
        guard let layer = pendingLayer else { return [] }
        if touches.contains(where: { $0.isPendingCharacter }) { return [] }
        pendingLayer = nil
        return applyLayer(layer, cause: pendingLayerCause)
    }
}
