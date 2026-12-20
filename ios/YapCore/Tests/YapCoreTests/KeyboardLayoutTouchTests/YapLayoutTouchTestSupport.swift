import CoreGraphics
import Foundation
import XCTest
@testable import YapCore

/// The portrait widths Build 8 is measured at.
let yapPortraitWidths: [CGFloat] = [320, 375, 390, 402, 430]

/// iPhone landscape decks: with a sensor inset on both sides, with none, and lopsided.
let yapLandscapeRequests: [YapKeyLayoutRequest] = [
    YapKeyLayoutRequest(availableWidth: 844, isCompactLandscape: true, safeAreaLeft: 47, safeAreaRight: 47),
    YapKeyLayoutRequest(availableWidth: 667, isCompactLandscape: true),
    YapKeyLayoutRequest(availableWidth: 932, isCompactLandscape: true, safeAreaLeft: 59, safeAreaRight: 0)
]

extension YapKeyLayoutRequest {
    /// The same deck for another kind of field.
    func with(_ keyboardType: YapKeyboardType) -> YapKeyLayoutRequest {
        var request = self
        request.keyboardType = keyboardType
        return request
    }
}

extension YapKeyLayoutSnapshot {
    /// The key that types `output`, or a test failure.
    func typing(_ output: String, file: StaticString = #filePath, line: UInt = #line) -> YapKeySpec {
        guard let key = key(typing: output) else {
            XCTFail("no key types \(output)", file: file, line: line)
            return keys[0]
        }
        return key
    }

    func required(_ id: YapKeyID, file: StaticString = #filePath, line: UInt = #line) -> YapKeySpec {
        guard let key = key(id) else {
            XCTFail("no key \(id)", file: file, line: line)
            return keys[0]
        }
        return key
    }

    func center(_ output: String, file: StaticString = #filePath, line: UInt = #line) -> CGPoint {
        let frame = typing(output, file: file, line: line).visualFrame
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    func center(of id: YapKeyID, file: StaticString = #filePath, line: UInt = #line) -> CGPoint {
        let frame = required(id, file: file, line: line).visualFrame
        return CGPoint(x: frame.midX, y: frame.midY)
    }
}

/// Plays fingers onto a `YapTouchArbiter` by key name and keeps everything it answered.
struct YapTouchScript {
    var arbiter: YapTouchArbiter
    /// Every effect so far, in order.
    private(set) var log: [YapTouchEffect] = []
    private var lastPoint: [UInt64: CGPoint] = [:]

    init(_ request: YapKeyLayoutRequest = YapKeyLayoutRequest(availableWidth: 390)) {
        arbiter = YapTouchArbiter(layout: request)
    }

    var snapshot: YapKeyLayoutSnapshot { arbiter.snapshot }
    /// Everything typed so far.
    var text: String { log.committedText }

    private mutating func record(_ effects: [YapTouchEffect]) -> [YapTouchEffect] {
        log += effects
        return effects
    }

    @discardableResult
    mutating func down(_ id: UInt64, at point: CGPoint, time: TimeInterval) -> [YapTouchEffect] {
        lastPoint[id] = point
        return record(arbiter.touchBegan(YapTouchEvent(touchID: id, point: point, timestamp: time)))
    }

    /// Lands on the middle of the key that types `output`.
    @discardableResult
    mutating func down(_ id: UInt64, _ output: String, time: TimeInterval) -> [YapTouchEffect] {
        down(id, at: snapshot.center(output), time: time)
    }

    @discardableResult
    mutating func down(_ id: UInt64, key: YapKeyID, time: TimeInterval) -> [YapTouchEffect] {
        down(id, at: snapshot.center(of: key), time: time)
    }

    @discardableResult
    mutating func move(_ id: UInt64, to point: CGPoint, time: TimeInterval) -> [YapTouchEffect] {
        lastPoint[id] = point
        return record(arbiter.touchMoved(YapTouchEvent(touchID: id, point: point, timestamp: time)))
    }

    @discardableResult
    mutating func move(_ id: UInt64, toKey output: String, time: TimeInterval) -> [YapTouchEffect] {
        move(id, to: snapshot.center(output), time: time)
    }

    /// Lifts where the finger last was.
    @discardableResult
    mutating func up(_ id: UInt64, time: TimeInterval) -> [YapTouchEffect] {
        let point = lastPoint[id] ?? .zero
        lastPoint[id] = nil
        return record(arbiter.touchEnded(YapTouchEvent(touchID: id, point: point, timestamp: time)))
    }

    @discardableResult
    mutating func tick(_ time: TimeInterval) -> [YapTouchEffect] {
        record(arbiter.tick(now: time))
    }

    @discardableResult
    mutating func cancelAll() -> [YapTouchEffect] {
        lastPoint.removeAll()
        return record(arbiter.cancelAll())
    }

    /// A finger down and up on one key.
    @discardableResult
    mutating func tap(_ id: UInt64, _ output: String, time: TimeInterval) -> [YapTouchEffect] {
        down(id, output, time: time) + up(id, time: time + 0.05)
    }

    @discardableResult
    mutating func tap(_ id: UInt64, key: YapKeyID, time: TimeInterval) -> [YapTouchEffect] {
        down(id, key: key, time: time) + up(id, time: time + 0.05)
    }
}

extension YapTouchEffect {
    /// A character commit. `base` defaults to `text`, which is right whenever Shift is off.
    static func typed(
        _ text: String, key: YapKeyID, touchID: UInt64,
        base: String? = nil, chord: Bool = false, alternate: Bool = false
    ) -> YapTouchEffect {
        .commitCharacter(YapCharacterCommit(
            touchID: touchID, key: key, text: text, base: base ?? text, isShiftChord: chord, isAlternate: alternate
        ))
    }

    var isKeyDownFeedback: Bool {
        if case .feedback(.keyDown) = self { return true }
        return false
    }

    var characterCommit: YapCharacterCommit? {
        if case .commitCharacter(let commit) = self { return commit }
        return nil
    }
}

extension Array where Element == YapTouchEffect {
    /// Character commits, in order.
    var characterCommits: [YapCharacterCommit] {
        compactMap(\.characterCommit)
    }

    var hasClick: Bool {
        contains { effect in
            if case .feedback(.keyDown) = effect { return true }
            return false
        }
    }

    var hasCommit: Bool {
        contains { effect in
            switch effect {
            case .commitCharacter, .commitSpace, .commitReturn: return true
            default: return false
            }
        }
    }

    /// Linger of each callout dismissal, in order.
    var calloutLingers: [TimeInterval] {
        compactMap { effect in
            if case .dismissCallout(_, let linger) = effect { return linger }
            return nil
        }
    }

    /// Layers shown, in order.
    var layerChanges: [YapKeyboardLayer] {
        compactMap { effect in
            if case .layerChanged(let layer, _) = effect { return layer }
            return nil
        }
    }

    /// Position of the first effect matching `predicate`.
    func position(where predicate: (YapTouchEffect) -> Bool) -> Int? {
        firstIndex(where: predicate)
    }
}
