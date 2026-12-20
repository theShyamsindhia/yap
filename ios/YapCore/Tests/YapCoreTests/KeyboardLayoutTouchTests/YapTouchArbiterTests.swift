import CoreGraphics
import XCTest
@testable import YapCore

/// Build 8 (0.1.87), Track A1: finger timelines through the touch arbiter. Every key shows
/// it is pressed on the way down, types on the way up, and types early only when another
/// finger lands first.
final class YapTouchArbiterTests: XCTestCase {
    // MARK: - One finger

    func testATapClicksOnTheWayDownAndTypesOnTheWayUp() {
        var script = YapTouchScript()
        let key = script.snapshot.typing("t")
        let callout = YapKeyLayoutEngine.calloutGeometry(for: key, in: script.snapshot)!

        let down = script.down(1, "t", time: 0)
        XCTAssertEqual(down, [
            .feedback(.keyDown(.character)),
            .highlight(touchID: 1, key: key.id),
            .showCallout(touchID: 1, geometry: callout, label: "t")
        ])
        XCTAssertFalse(down.hasCommit)
        XCTAssertEqual(script.arbiter.touches.count, 1)
        XCTAssertEqual(script.arbiter.touches[0].currentKey, key.id)
        XCTAssertEqual(script.arbiter.touches[0].role, .character)

        let up = script.up(1, time: 0.08)
        XCTAssertEqual(up, [
            .typed("t", key: key.id, touchID: 1),
            .highlight(touchID: 1, key: nil),
            .dismissCallout(touchID: 1, linger: 0.065)
        ])
        XCTAssertFalse(up.hasClick)
        XCTAssertEqual(script.text, "t")
        XCTAssertTrue(script.arbiter.touches.isEmpty)
    }

    func testEveryKindOfKeyClicksExactlyOnceOnTheWayDown() {
        var script = YapTouchScript(YapKeyLayoutRequest(availableWidth: 390, showsGlobe: true, showsMic: true))
        let kinds: [(YapKeyID, YapKeyFeedbackKind)] = [
            (.character("a"), .character), (.space, .space), (.delete, .delete), (.shift, .modifier),
            (.return, .modifier), (.globe, .modifier), (.mic, .modifier), (.layerToggle, .modifier)
        ]
        var id: UInt64 = 1
        var time: TimeInterval = 0
        for (key, kind) in kinds {
            let down = script.down(id, key: key, time: time)
            XCTAssertEqual(down.filter { $0 == .feedback(.keyDown(kind)) }.count, 1, "\(key)")
            XCTAssertEqual(down.filter { if case .feedback = $0 { return true } else { return false } }.count, 1, "\(key)")
            XCTAssertFalse(script.up(id, time: time + 0.05).hasClick, "\(key)")
            id += 1
            time += 1
        }
    }

    func testTheLiftPointCountsEvenWithoutAMove() {
        var arbiter = YapTouchArbiter(layout: YapKeyLayoutRequest(availableWidth: 390))
        let snapshot = arbiter.snapshot
        _ = arbiter.touchBegan(YapTouchEvent(touchID: 1, point: snapshot.center("e"), timestamp: 0))
        let up = arbiter.touchEnded(YapTouchEvent(touchID: 1, point: snapshot.center("r"), timestamp: 0.1))
        XCTAssertEqual(up.committedText, "r")
    }

    func testCalloutShowsACapitalWhileShiftIsOn() {
        for (mode, expected) in [(YapTouchShiftMode.off, "k"), (.once, "K"), (.locked, "K")] {
            var script = YapTouchScript()
            script.arbiter.shiftMode = mode
            let down = script.down(2, "k", time: 1)
            guard case .showCallout(_, _, let label)? = down.last else { return XCTFail("no callout") }
            XCTAssertEqual(label, expected)
        }
    }

    // MARK: - Rollover

    func testTwoThumbRolloverTypesInTouchDownOrder() {
        var script = YapTouchScript()
        let t = script.snapshot.typing("t")
        let h = script.snapshot.typing("h")

        script.down(1, "t", time: 0)
        let second = script.down(2, "h", time: 0.030)
        // T is typed and its callout goes at once, before H so much as highlights.
        XCTAssertEqual(Array(second.prefix(3)), [
            .typed("t", key: t.id, touchID: 1),
            .highlight(touchID: 1, key: nil),
            .dismissCallout(touchID: 1, linger: 0)
        ])
        XCTAssertEqual(second[3], .feedback(.keyDown(.character)))
        XCTAssertEqual(second[4], .highlight(touchID: 2, key: h.id))
        XCTAssertEqual(script.text, "t")
        XCTAssertTrue(script.arbiter.touches[0].committed)
        XCTAssertFalse(script.arbiter.touches[1].committed)

        let hUp = script.up(2, time: 0.080)
        XCTAssertEqual(hUp.committedText, "h")
        XCTAssertEqual(hUp.calloutLingers, [0.065])
        // T lifting last types nothing more.
        XCTAssertEqual(script.up(1, time: 0.100), [])
        XCTAssertEqual(script.text, "th")
        XCTAssertTrue(script.arbiter.touches.isEmpty)
    }

    func testRolloverKeepsOrderWhicheverFingerLiftsFirst() {
        for liftOrder in [[1, 2, 3], [3, 2, 1], [2, 3, 1], [1, 3, 2], [3, 1, 2], [2, 1, 3]] as [[UInt64]] {
            var script = YapTouchScript()
            script.down(1, "t", time: 0)
            script.down(2, "h", time: 0.02)
            script.down(3, "e", time: 0.04)
            var time = 0.06
            for id in liftOrder {
                script.up(id, time: time)
                time += 0.02
            }
            XCTAssertEqual(script.text, "the", "\(liftOrder)")
        }
    }

    func testALetterIsTypedBeforeTheSpaceThatFollowsIt() {
        var script = YapTouchScript()
        script.down(1, "a", time: 0)
        let spaceDown = script.down(2, key: .space, time: 0.03)
        XCTAssertEqual(spaceDown.committedText, "a")
        XCTAssertEqual(spaceDown.calloutLingers, [0])
        XCTAssertTrue(spaceDown.contains(.feedback(.keyDown(.space))))
        XCTAssertEqual(script.up(2, time: 0.06).committedText, " ")
        XCTAssertEqual(script.up(1, time: 0.09), [])
        XCTAssertEqual(script.text, "a ")
    }

    func testASpaceThatLandsBesideAnotherFingerNeverBecomesATrackpad() {
        var script = YapTouchScript()
        script.down(1, "t", time: 0)
        script.down(2, key: .space, time: 0.03)
        XCTAssertNil(script.arbiter.nextDeadline)
        script.up(1, time: 0.05)
        XCTAssertEqual(script.tick(1), [])
        XCTAssertEqual(script.up(2, time: 1.1).committedText, " ")
        XCTAssertEqual(script.text, "t ")
    }

    func testSpaceIsTypedBeforeTheLetterThatFollowsItAndLosesItsTrackpadTimer() {
        var script = YapTouchScript()
        script.down(1, key: .space, time: 0)
        XCTAssertEqual(script.arbiter.nextDeadline, 0.380)

        let letterDown = script.down(2, "a", time: 0.10)
        XCTAssertEqual(Array(letterDown.prefix(2)), [.commitSpace(touchID: 1), .highlight(touchID: 1, key: nil)])
        XCTAssertNil(script.arbiter.touches[0].trackpadDeadline)

        // Still holding Space long past 380 ms: no trackpad.
        XCTAssertFalse(script.tick(0.60).contains(.trackpadBegan(touchID: 1)))
        XCTAssertFalse(script.arbiter.isTrackpadActive)
        script.up(2, time: 0.70)
        XCTAssertEqual(script.up(1, time: 0.80), [])
        XCTAssertEqual(script.text, " a")
    }

    func testALetterIsTypedBeforeTheReturnThatFollowsIt() {
        var script = YapTouchScript()
        script.down(1, "a", time: 0)
        let returnDown = script.down(2, key: .return, time: 0.03)
        XCTAssertEqual(returnDown.committedText, "a")
        XCTAssertTrue(returnDown.contains(.feedback(.keyDown(.modifier))))
        XCTAssertEqual(script.up(2, time: 0.06).committedText, "\n")
        script.up(1, time: 0.09)
        XCTAssertEqual(script.text, "a\n")
    }

    func testALetterIsTypedBeforeTheBackspaceThatFollowsIt() {
        var script = YapTouchScript()
        script.down(1, "a", time: 0)
        let deleteDown = script.down(2, key: .delete, time: 0.03)
        let commit = deleteDown.position { $0 == .typed("a", key: .character("a"), touchID: 1) }
        let delete = deleteDown.position { $0 == .backspaceDown(touchID: 2) }
        XCTAssertNotNil(commit)
        XCTAssertNotNil(delete)
        XCTAssertLessThan(commit!, delete!)
        XCTAssertEqual(deleteDown.filter { $0 == .backspaceDown(touchID: 2) }.count, 1)
        XCTAssertEqual(script.up(2, time: 0.06), [.highlight(touchID: 2, key: nil), .backspaceUp(touchID: 2)])
        XCTAssertEqual(script.up(1, time: 0.09), [])
        XCTAssertEqual(script.text, "a")
    }

    func testAHeldBackspaceStopsRepeatingWhenALetterBegins() {
        var script = YapTouchScript()
        XCTAssertEqual(script.down(1, key: .delete, time: 0), [
            .feedback(.keyDown(.delete)), .highlight(touchID: 1, key: .delete), .backspaceDown(touchID: 1)
        ])
        let letterDown = script.down(2, "a", time: 0.6)
        XCTAssertEqual(letterDown.first, .backspaceUp(touchID: 1))
        // Lifting Backspace later does not stop it a second time.
        XCTAssertEqual(script.up(1, time: 0.7), [.highlight(touchID: 1, key: nil)])
        script.up(2, time: 0.8)
        XCTAssertEqual(script.text, "a")
        XCTAssertEqual(script.log.filter { $0 == .backspaceUp(touchID: 1) }.count, 1)
    }

    func testBackspaceDoesNotChangeRoleWhenItSlides() {
        var script = YapTouchScript()
        script.down(1, key: .delete, time: 0)
        XCTAssertEqual(script.move(1, toKey: "m", time: 0.1), [])
        XCTAssertEqual(script.arbiter.touches[0].role, .backspace)
        XCTAssertEqual(script.up(1, time: 0.2), [.highlight(touchID: 1, key: nil), .backspaceUp(touchID: 1)])
        XCTAssertEqual(script.text, "")
    }

    func testAOneLetterShiftCapitalisesOnlyTheFirstOfTwoRolledLetters() {
        var script = YapTouchScript()
        script.arbiter.shiftMode = .once
        script.down(2, "t", time: 1.00)
        // T is typed by rollover and uses Shift up, so H already lands lowercase.
        let second = script.down(3, "h", time: 1.03)
        XCTAssertEqual(second.first, .typed("T", key: .character("t"), touchID: 2, base: "t"))
        guard case .showCallout(3, _, "h")? = second.last else { return XCTFail("\(second)") }
        XCTAssertEqual(script.arbiter.shiftMode, .off)
        script.up(3, time: 1.06)
        script.up(2, time: 1.09)
        XCTAssertEqual(script.text, "Th")
        // The engine that applies Shift itself gets the plain keys, in order.
        XCTAssertEqual(script.log.characterCommits.map(\.base), ["t", "h"])
    }

    // MARK: - Shift

    func testAHeldShiftCapitalisesEveryLetterUntilItLifts() {
        var script = YapTouchScript()
        XCTAssertEqual(script.down(1, key: .shift, time: 0), [
            .feedback(.keyDown(.modifier)),
            .highlight(touchID: 1, key: .shift),
            .shiftHoldBegan(touchID: 1)
        ])
        XCTAssertTrue(script.arbiter.isShiftHeld)
        XCTAssertTrue(script.arbiter.isUppercase)

        let a = script.tap(2, "a", time: 0.1)
        XCTAssertEqual(a.characterCommits, [YapCharacterCommit(touchID: 2, key: .character("a"), text: "A", base: "a")])
        script.tap(3, "b", time: 0.3)
        // Rolled over under the hold, still capitals and still in order.
        script.down(4, "t", time: 0.5)
        script.down(5, "h", time: 0.52)
        script.up(5, time: 0.55)
        script.up(4, time: 0.58)
        XCTAssertEqual(script.text, "ABTH")

        XCTAssertEqual(script.up(1, time: 0.7), [
            .highlight(touchID: 1, key: nil),
            .shiftHoldEnded(touchID: 1, wasChord: true)
        ])
        XCTAssertFalse(script.arbiter.isUppercase)
        script.tap(6, "c", time: 1)
        XCTAssertEqual(script.text, "ABTHc")
    }

    func testALetterStillDownWhenShiftLiftsIsTypedAsACapitalFirst() {
        var script = YapTouchScript()
        script.down(1, key: .shift, time: 0)
        script.down(2, "t", time: 0.1)
        let lift = script.up(1, time: 0.2)
        XCTAssertEqual(lift, [
            .typed("T", key: .character("t"), touchID: 2, base: "t"),
            .highlight(touchID: 2, key: nil),
            .dismissCallout(touchID: 2, linger: 0),
            .highlight(touchID: 1, key: nil),
            .shiftHoldEnded(touchID: 1, wasChord: true)
        ])
        XCTAssertEqual(script.up(2, time: 0.3), [])
        XCTAssertEqual(script.text, "T")
    }

    func testSpaceStillDownWhenShiftLiftsWaitsForItsOwnLift() {
        var script = YapTouchScript()
        script.down(1, key: .shift, time: 0)
        script.down(2, key: .space, time: 0.1)
        script.down(3, key: .return, time: 0.15)
        XCTAssertEqual(script.text, " ")
        // Return is still down. Shift lifting does not press it.
        XCTAssertFalse(script.up(1, time: 0.2).hasCommit)
        XCTAssertEqual(script.up(3, time: 0.3).committedText, "\n")
        script.up(2, time: 0.35)
        XCTAssertEqual(script.text, " \n")
    }

    func testSlidingFromShiftToALetterTypesOneCapital() {
        var script = YapTouchScript()
        let d = script.snapshot.typing("d")
        script.down(1, key: .shift, time: 0)
        let slide = script.move(1, toKey: "d", time: 0.1)
        XCTAssertEqual(slide.first, .highlight(touchID: 1, key: d.id))
        guard case .showCallout(1, _, "D")? = slide.last else { return XCTFail("no capital callout: \(slide)") }
        XCTAssertFalse(slide.hasClick)
        XCTAssertFalse(slide.hasCommit)

        let lift = script.up(1, time: 0.2)
        XCTAssertEqual(lift.first, .typed("D", key: d.id, touchID: 1, base: "d", chord: true))
        XCTAssertEqual(lift.calloutLingers, [0.065])
        XCTAssertEqual(lift.last, .shiftHoldEnded(touchID: 1, wasChord: true))
        XCTAssertFalse(script.arbiter.isUppercase)
        script.tap(2, "a", time: 1)
        XCTAssertEqual(script.text, "Da")
    }

    func testSlidingFromShiftAndBackIsJustATap() {
        var script = YapTouchScript()
        script.down(1, key: .shift, time: 0)
        script.move(1, toKey: "z", time: 0.05)
        script.move(1, to: script.snapshot.center(of: .shift), time: 0.10)
        let lift = script.up(1, time: 0.15)
        XCTAssertFalse(lift.hasCommit)
        XCTAssertEqual(lift.last, .shiftHoldEnded(touchID: 1, wasChord: false))
    }

    func testAShiftTapIsReportedAndLeftToTheShiftStateToInterpret() {
        var script = YapTouchScript()
        let tap = script.tap(1, key: .shift, time: 0)
        XCTAssertEqual(tap, [
            .feedback(.keyDown(.modifier)),
            .highlight(touchID: 1, key: .shift),
            .shiftHoldBegan(touchID: 1),
            .highlight(touchID: 1, key: nil),
            .shiftHoldEnded(touchID: 1, wasChord: false)
        ])
        // What a tap means (once, Caps Lock, off) is not the arbiter's to decide.
        XCTAssertEqual(script.arbiter.shiftMode, .off)

        // Told that Shift is on for one letter, it capitalises one letter.
        script.arbiter.shiftMode = .once
        script.tap(2, "a", time: 1)
        XCTAssertEqual(script.arbiter.shiftMode, .off)
        script.tap(3, "b", time: 2)
        XCTAssertEqual(script.text, "Ab")
        // Digits and punctuation do not use it up.
        script.arbiter.shiftMode = .once
        script.tap(4, key: .space, time: 3)
        XCTAssertEqual(script.arbiter.shiftMode, .once)
        script.tap(5, "c", time: 4)
        XCTAssertEqual(script.text, "Ab C")
    }

    func testCapsLockOutlastsLettersAndChords() {
        var script = YapTouchScript()
        script.arbiter.shiftMode = .locked
        script.tap(1, "a", time: 0)
        script.tap(2, "b", time: 1)
        XCTAssertEqual(script.arbiter.shiftMode, .locked)

        // Holding Shift over a letter in Caps Lock leaves Caps Lock on.
        script.down(3, key: .shift, time: 2)
        script.tap(4, "c", time: 2.1)
        XCTAssertEqual(script.up(3, time: 2.3).last, .shiftHoldEnded(touchID: 3, wasChord: true))
        XCTAssertEqual(script.arbiter.shiftMode, .locked)
        script.tap(5, "d", time: 3)
        XCTAssertEqual(script.text, "ABCD")
        XCTAssertEqual(script.log.characterCommits.map(\.base), ["a", "b", "c", "d"])
    }

    func testAChordUsesUpAOneLetterShift() {
        var script = YapTouchScript()
        script.arbiter.shiftMode = .once
        script.down(1, key: .shift, time: 0)
        script.tap(2, "a", time: 0.1)
        // Still held: the letter did not use it up yet.
        XCTAssertEqual(script.arbiter.shiftMode, .once)
        script.up(1, time: 0.3)
        XCTAssertEqual(script.arbiter.shiftMode, .off)
        script.tap(3, "b", time: 1)
        XCTAssertEqual(script.text, "Ab")
    }

    // MARK: - Layers

    func testThe123KeyChangesLayerOnTheWayDownAndASlideTypesOneSymbol() {
        var script = YapTouchScript()
        let down = script.down(1, key: .layerToggle, time: 0)
        XCTAssertEqual(down, [
            .feedback(.keyDown(.modifier)),
            .layerChanged(.numbers, cause: .toggle),
            .highlight(touchID: 1, key: .layerToggle)
        ])
        XCTAssertEqual(script.arbiter.layer, .numbers)
        XCTAssertEqual(script.snapshot.required(.layerToggle).label, "ABC")

        let five = script.snapshot.typing("5")
        let slide = script.move(1, toKey: "5", time: 0.15)
        XCTAssertEqual(slide.first, .highlight(touchID: 1, key: five.id))
        XCTAssertFalse(slide.hasClick)
        XCTAssertFalse(slide.hasCommit)

        let lift = script.up(1, time: 0.30)
        XCTAssertEqual(lift.committedText, "5")
        XCTAssertEqual(lift.last, .layerChanged(.letters, cause: .chordEnded))
        XCTAssertEqual(script.arbiter.layer, .letters)
        XCTAssertEqual(script.text, "5")
        script.tap(2, "a", time: 1)
        XCTAssertEqual(script.text, "5a")
    }

    func testA123TapStaysOnNumbersUntilSpaceReturnOrApostrophe() {
        var script = YapTouchScript()
        script.tap(1, key: .layerToggle, time: 0)
        XCTAssertEqual(script.arbiter.layer, .numbers)
        // Digits and ordinary punctuation stay on the layer.
        script.tap(2, "1", time: 1)
        script.tap(3, "?", time: 2)
        script.tap(4, "$", time: 3)
        XCTAssertEqual(script.arbiter.layer, .numbers)

        let space = script.tap(5, key: .space, time: 4)
        XCTAssertEqual(space.layerChanges, [.letters])
        XCTAssertTrue(space.contains(.layerChanged(.letters, cause: .autoReturn)))
        XCTAssertEqual(script.text, "1?$ ")

        script.tap(6, key: .layerToggle, time: 5)
        let enter = script.tap(7, key: .return, time: 6)
        XCTAssertEqual(enter.layerChanges, [.letters])

        script.tap(8, key: .layerToggle, time: 7)
        let apostrophe = script.tap(9, "'", time: 8)
        XCTAssertEqual(apostrophe.committedText, "'")
        XCTAssertEqual(apostrophe.layerChanges, [.letters])
        XCTAssertEqual(script.text, "1?$ \n'")

        // `ABC` goes back by hand.
        script.tap(10, key: .layerToggle, time: 9)
        XCTAssertEqual(script.arbiter.layer, .numbers)
        script.tap(11, key: .layerToggle, time: 10)
        XCTAssertEqual(script.arbiter.layer, .letters)
    }

    func testTheSymbolsKeyAndItsSlide() {
        var script = YapTouchScript()
        script.tap(1, key: .layerToggle, time: 0)
        script.tap(2, key: .symbolToggle, time: 1)
        XCTAssertEqual(script.arbiter.layer, .symbols)
        script.tap(3, "[", time: 2)
        // An apostrophe on the symbols layer also goes back to letters.
        XCTAssertEqual(script.tap(4, "'", time: 3).layerChanges, [.letters])

        // From numbers, a slide off `#+=` types one symbol and comes back to numbers.
        script.tap(5, key: .layerToggle, time: 4)
        script.down(6, key: .symbolToggle, time: 5)
        XCTAssertEqual(script.arbiter.layer, .symbols)
        script.move(6, toKey: "{", time: 5.1)
        let lift = script.up(6, time: 5.2)
        XCTAssertEqual(lift.committedText, "{")
        XCTAssertEqual(lift.layerChanges, [.numbers])
        XCTAssertEqual(script.text, "['{")
    }

    func testAHeld123TypesSymbolsAndReturnsToLettersWhenItLifts() {
        var script = YapTouchScript()
        script.down(1, key: .layerToggle, time: 0)
        script.tap(2, "1", time: 0.2)
        script.tap(3, "2", time: 0.4)
        // Space under the hold does not flip the layer early.
        XCTAssertEqual(script.tap(4, key: .space, time: 0.6).layerChanges, [])
        XCTAssertEqual(script.arbiter.layer, .numbers)
        script.tap(5, "3", time: 0.8)
        let lift = script.up(1, time: 1.0)
        XCTAssertEqual(lift.layerChanges, [.letters])
        XCTAssertEqual(script.text, "12 3")
    }

    func testASymbolStillHeldWhen123LiftsIsTypedBeforeTheLayerGoesBack() {
        var script = YapTouchScript()
        script.down(1, key: .layerToggle, time: 0)
        script.down(2, "7", time: 0.1)
        XCTAssertEqual(script.up(1, time: 0.2).layerChanges, [])
        XCTAssertEqual(script.arbiter.layer, .numbers)
        let lift = script.up(2, time: 0.3)
        XCTAssertEqual(lift.committedText, "7")
        XCTAssertEqual(lift.layerChanges, [.letters])
        XCTAssertEqual(script.text, "7")
    }

    func testADigitPressedRightAfterSpaceIsStillADigit() {
        var script = YapTouchScript()
        script.tap(1, key: .layerToggle, time: 0)
        script.down(2, key: .space, time: 1)
        // Space is typed by rollover and wants letters, but this finger aimed at "4".
        let digit = script.down(3, "4", time: 1.03)
        XCTAssertEqual(digit.committedText, " ")
        XCTAssertEqual(digit.layerChanges, [])
        script.up(2, time: 1.06)
        XCTAssertEqual(script.up(3, time: 1.09).layerChanges, [.letters])
        XCTAssertEqual(script.text, " 4")
    }

    func testAFieldThatOpensOnNumbersStaysThereAfterSpace() {
        var script = YapTouchScript(YapKeyLayoutRequest(availableWidth: 390, keyboardType: .numbersAndPunctuation))
        XCTAssertEqual(script.arbiter.layer, .numbers)
        script.tap(1, "1", time: 0)
        XCTAssertEqual(script.tap(2, key: .space, time: 1).layerChanges, [])
        XCTAssertEqual(script.tap(3, "'", time: 2).layerChanges, [])
        script.tap(4, "2", time: 3)
        XCTAssertEqual(script.text, "1 '2")
        XCTAssertEqual(script.arbiter.layer, .numbers)
    }

    // MARK: - Slide retargeting

    func testSlidingFromEToRTypesOnlyR() {
        var script = YapTouchScript()
        let r = script.snapshot.typing("r")
        script.down(1, "e", time: 0)
        XCTAssertEqual(script.arbiter.nextDeadline, 0.375)

        let slide = script.move(1, toKey: "r", time: 0.20)
        XCTAssertEqual(slide, [
            .highlight(touchID: 1, key: r.id),
            .updateCallout(touchID: 1, geometry: YapKeyLayoutEngine.calloutGeometry(for: r, in: script.snapshot)!, label: "r")
        ])
        XCTAssertFalse(slide.hasClick)
        // E's alternates never open: its timer went with it.
        XCTAssertNil(script.arbiter.nextDeadline)
        XCTAssertEqual(script.tick(0.40), [])

        XCTAssertEqual(script.up(1, time: 0.45).committedText, "r")
        XCTAssertEqual(script.text, "r")
    }

    func testRetargetingRestartsTheAlternatesTimer() {
        var script = YapTouchScript()
        script.down(1, "a", time: 0)
        script.move(1, toKey: "s", time: 0.25)
        XCTAssertEqual(script.arbiter.nextDeadline, 0.625)
        // 375 ms after landing on A, nothing: the finger is on S now.
        XCTAssertEqual(script.tick(0.40), [])
        XCTAssertEqual(script.tick(0.624), [])
        let open = script.tick(0.625)
        guard case .openAlternates(1, let ribbon, _)? = open.last else { return XCTFail("\(open)") }
        XCTAssertEqual(ribbon.keyID, .character("s"))
        XCTAssertEqual(script.up(1, time: 0.8).committedText, "s")
    }

    func testAFingerMustCrossTheBoundaryByFourPointsToRetarget() {
        var script = YapTouchScript()
        let e = script.snapshot.typing("e")
        let r = script.snapshot.typing("r")
        let y = e.visualFrame.midY
        script.down(1, "e", time: 0)
        // 2 pt into R's side: still E.
        XCTAssertEqual(script.move(1, to: CGPoint(x: e.hitFrame.maxX + 2, y: y), time: 0.02), [])
        XCTAssertEqual(script.arbiter.touches[0].currentKey, e.id)
        XCTAssertEqual(script.move(1, to: CGPoint(x: e.hitFrame.maxX + 3.9, y: y), time: 0.04), [])
        // 4.5 pt in: R.
        XCTAssertFalse(script.move(1, to: CGPoint(x: e.hitFrame.maxX + 4.5, y: y), time: 0.06).isEmpty)
        XCTAssertEqual(script.arbiter.touches[0].currentKey, r.id)
        // And the same going back: 2 pt onto E's side is still R.
        XCTAssertEqual(script.move(1, to: CGPoint(x: r.hitFrame.minX - 2, y: y), time: 0.08), [])
        XCTAssertEqual(script.arbiter.touches[0].currentKey, r.id)
        XCTAssertFalse(script.move(1, to: CGPoint(x: r.hitFrame.minX - 4.5, y: y), time: 0.10).isEmpty)
        XCTAssertEqual(script.arbiter.touches[0].currentKey, e.id)
        XCTAssertEqual(script.up(1, time: 0.12).committedText, "e")
        XCTAssertFalse(script.log.dropFirst(3).contains { if case .feedback = $0 { return true } else { return false } })
        XCTAssertTrue((3...5).contains(YapTouchArbiter.retargetHysteresis))
    }

    func testASlidingFingerIsFollowedByGeometryNotByLanguage() {
        var script = YapTouchScript()
        script.arbiter.hitboxContext.previousCharacter = "t"
        let g = script.snapshot.typing("g")
        let h = script.snapshot.typing("h")
        let sliver = CGPoint(x: h.visualFrame.minX - 4, y: g.visualFrame.midY)

        // Landing in the sliver after "t" is H.
        script.down(1, at: sliver, time: 0)
        XCTAssertEqual(script.arbiter.touches[0].currentKey, h.id)
        XCTAssertEqual(script.up(1, time: 0.05).committedText, "h")

        // Sliding into the same sliver is G: where the finger is, nothing more.
        script.down(2, "f", time: 1)
        script.move(2, to: sliver, time: 1.05)
        XCTAssertEqual(script.arbiter.touches[0].currentKey, g.id)
        XCTAssertEqual(script.up(2, time: 1.1).committedText, "g")
    }

    func testSlidingOntoAFunctionKeyTypesNothingUnlessTheFingerComesBack() {
        var script = YapTouchScript()
        script.down(1, "a", time: 0)
        let onto = script.move(1, to: script.snapshot.center(of: .shift), time: 0.05)
        XCTAssertEqual(onto, [.highlight(touchID: 1, key: nil), .dismissCallout(touchID: 1, linger: 0)])
        XCTAssertNil(script.arbiter.touches[0].currentKey)
        XCTAssertEqual(script.up(1, time: 0.10), [])
        XCTAssertEqual(script.text, "")
        // Shift did not act: the finger started on a letter.
        XCTAssertFalse(script.log.contains(.shiftHoldBegan(touchID: 1)))

        script.down(2, "a", time: 1)
        script.move(2, to: script.snapshot.center(of: .shift), time: 1.05)
        let back = script.move(2, toKey: "z", time: 1.10)
        guard case .showCallout(2, _, "z")? = back.last else { return XCTFail("\(back)") }
        XCTAssertFalse(back.hasClick)
        XCTAssertEqual(script.up(2, time: 1.15).committedText, "z")
        XCTAssertEqual(script.text, "z")
    }

    // MARK: - Drag-off

    func testDraggingFarAboveTheDeckCancels() {
        var script = YapTouchScript()
        let q = script.snapshot.typing("q")
        let top = script.snapshot.deckTop

        // Up to 28 pt above, the finger is still on the top row.
        script.down(1, "q", time: 0)
        XCTAssertEqual(script.move(1, to: CGPoint(x: q.visualFrame.midX, y: top - 28), time: 0.05), [])
        XCTAssertFalse(script.arbiter.touches[0].cancelled)
        XCTAssertEqual(script.up(1, time: 0.1).committedText, "q")

        // A hair further and it has left.
        script.down(2, "q", time: 1)
        let escape = script.move(2, to: CGPoint(x: q.visualFrame.midX, y: top - 28.5), time: 1.05)
        XCTAssertEqual(escape, [.highlight(touchID: 2, key: nil), .dismissCallout(touchID: 2, linger: 0)])
        XCTAssertTrue(script.arbiter.touches[0].cancelled)
        // Coming back does not revive it.
        XCTAssertEqual(script.move(2, toKey: "q", time: 1.10), [])
        XCTAssertEqual(script.up(2, time: 1.15), [])
        XCTAssertEqual(script.text, "q")
        XCTAssertTrue(script.arbiter.touches.isEmpty)
    }

    func testDraggingFarBelowTheDeckCancels() {
        var script = YapTouchScript()
        let bottom = script.snapshot.deckBottom
        let x = script.snapshot.center("a").x

        script.down(1, "a", time: 0)
        script.move(1, to: CGPoint(x: x, y: bottom + 36), time: 0.05)
        XCTAssertFalse(script.arbiter.touches[0].cancelled)
        script.move(1, toKey: "a", time: 0.10)
        XCTAssertEqual(script.up(1, time: 0.15).committedText, "a")

        script.down(2, "a", time: 1)
        script.move(2, to: CGPoint(x: x, y: bottom + 36.5), time: 1.05)
        XCTAssertTrue(script.arbiter.touches[0].cancelled)
        script.move(2, toKey: "a", time: 1.10)
        XCTAssertEqual(script.up(2, time: 1.15), [])
        XCTAssertEqual(script.text, "a")
        XCTAssertEqual(YapTouchArbiter.cancelAbove, 28)
        XCTAssertEqual(YapTouchArbiter.cancelBelow, 36)
    }

    func testOvershootingIntoTheBezelStaysOnTheEdgeKey() {
        var script = YapTouchScript()
        let p = script.snapshot.typing("p")
        script.down(1, "p", time: 0)
        XCTAssertEqual(script.move(1, to: CGPoint(x: 390 + 40, y: p.visualFrame.midY), time: 0.05), [])
        XCTAssertEqual(script.arbiter.touches[0].currentKey, p.id)
        XCTAssertEqual(script.up(1, time: 0.1).committedText, "p")

        // A finger that lands on the bezel beside A or L is A or L.
        let a = script.snapshot.typing("a")
        script.down(2, at: CGPoint(x: -8, y: a.visualFrame.midY), time: 1)
        XCTAssertEqual(script.up(2, time: 1.05).committedText, "a")
        script.down(3, at: CGPoint(x: 398, y: a.visualFrame.midY), time: 2)
        XCTAssertEqual(script.up(3, time: 2.05).committedText, "l")
        // And one sliding from S out past the left side ends on A.
        script.down(4, "s", time: 3)
        script.move(4, to: CGPoint(x: -30, y: a.visualFrame.midY), time: 3.05)
        XCTAssertEqual(script.up(4, time: 3.1).committedText, "a")
        XCTAssertEqual(script.text, "pala")
    }

    func testAChordThatLeavesTheKeyboardIsUndone() {
        var script = YapTouchScript()
        script.down(1, key: .layerToggle, time: 0)
        XCTAssertEqual(script.arbiter.layer, .numbers)
        let escape = script.move(1, to: CGPoint(x: 20, y: script.snapshot.deckTop - 40), time: 0.1)
        XCTAssertTrue(escape.contains(.layerChanged(.letters, cause: .cancelled)))
        XCTAssertEqual(script.up(1, time: 0.2), [])
        XCTAssertEqual(script.arbiter.layer, .letters)

        script.down(2, key: .shift, time: 1)
        let shiftEscape = script.move(2, to: CGPoint(x: 20, y: script.snapshot.deckTop - 40), time: 1.1)
        XCTAssertEqual(shiftEscape.last, .shiftHoldCancelled(touchID: 2))
        XCTAssertFalse(script.arbiter.isShiftHeld)
        // A cancelled Shift is not a tap.
        XCTAssertEqual(script.up(2, time: 1.2), [])
        XCTAssertEqual(script.text, "")
    }

    // MARK: - Alternates

    func testAlternatesOpenAfter375Milliseconds() {
        var script = YapTouchScript()
        let e = script.snapshot.typing("e")
        script.down(1, "e", time: 0)
        XCTAssertEqual(script.tick(0.374), [])
        let open = script.tick(0.375)
        let ribbon = YapKeyLayoutEngine.alternateRibbonGeometry(for: e, in: script.snapshot, shifted: false)!
        XCTAssertEqual(open, [
            .dismissCallout(touchID: 1, linger: 0),
            .openAlternates(touchID: 1, geometry: ribbon, selectedIndex: 0)
        ])
        XCTAssertEqual(script.arbiter.touches[0].role, .alternatePicker)
        XCTAssertTrue(script.arbiter.touches[0].alternateOpened)
        XCTAssertNil(script.arbiter.nextDeadline)
        XCTAssertEqual(script.tick(1), [])

        // Lifting without sliding types the base character, once.
        let lift = script.up(1, time: 1.2)
        XCTAssertEqual(lift, [
            .typed("e", key: e.id, touchID: 1, alternate: true),
            .highlight(touchID: 1, key: nil),
            .dismissAlternates(touchID: 1)
        ])
        XCTAssertEqual(script.text, "e")
        XCTAssertEqual(YapTouchArbiter.alternateDelay, 0.375)
    }

    func testSlidingAlongTheAlternatesPicksOne() {
        var script = YapTouchScript()
        let e = script.snapshot.typing("e")
        script.down(1, "e", time: 0)
        guard case .openAlternates(_, let ribbon, _)? = script.tick(0.4).last else { return XCTFail("did not open") }
        XCTAssertEqual(ribbon.items.joined(), "eèéêëēėę")
        let y = e.visualFrame.midY

        // A wobble of the resting finger changes nothing.
        XCTAssertEqual(script.move(1, to: CGPoint(x: e.visualFrame.midX + 2, y: y + 2), time: 0.45), [])

        let toThird = script.move(1, to: CGPoint(x: ribbon.cellFrames[2].midX, y: y), time: 0.5)
        XCTAssertEqual(toThird, [.updateAlternates(touchID: 1, selectedIndex: 2), .feedback(.alternateSelectionChanged)])
        XCTAssertFalse(toThird.hasClick)
        // Moving within the same cell says nothing more.
        XCTAssertEqual(script.move(1, to: CGPoint(x: ribbon.cellFrames[2].midX + 3, y: y - 20), time: 0.55), [])
        script.move(1, to: CGPoint(x: ribbon.cellFrames[5].midX, y: y), time: 0.6)

        let lift = script.up(1, time: 0.7)
        XCTAssertEqual(lift.committedText, "ē")
        XCTAssertTrue(lift.contains(.dismissAlternates(touchID: 1)))
        XCTAssertEqual(script.text, "ē")
        XCTAssertEqual(script.log.characterCommits, [YapCharacterCommit(touchID: 1, key: e.id, text: "ē", base: "ē", isAlternate: true)])
        XCTAssertEqual(script.log.filter { $0 == .feedback(.keyDown(.character)) }.count, 1)
    }

    func testLeavingTheAlternatesTypesNothing() {
        var script = YapTouchScript()
        let e = script.snapshot.typing("e")
        script.down(1, "e", time: 0)
        guard case .openAlternates(_, let ribbon, _)? = script.tick(0.4).last else { return XCTFail("did not open") }

        // Past the end by more than the margin.
        let away = script.move(1, to: CGPoint(x: ribbon.frame.maxX + 20, y: e.visualFrame.midY), time: 0.5)
        XCTAssertEqual(away, [.updateAlternates(touchID: 1, selectedIndex: nil)])
        // Back on a cell it selects again.
        XCTAssertEqual(script.move(1, to: CGPoint(x: ribbon.cellFrames[1].midX, y: e.visualFrame.midY), time: 0.55).first, .updateAlternates(touchID: 1, selectedIndex: 1))
        // More than 90 pt below the row.
        script.move(1, to: CGPoint(x: ribbon.cellFrames[1].midX, y: ribbon.frame.maxY + 95), time: 0.6)
        let lift = script.up(1, time: 0.7)
        XCTAssertEqual(lift, [.highlight(touchID: 1, key: nil), .dismissAlternates(touchID: 1)])
        XCTAssertEqual(script.text, "")
    }

    func testAlternatesAreCapitalsUnderShiftAndCapsLockSurvives() {
        var script = YapTouchScript()
        script.arbiter.shiftMode = .once
        script.down(2, "e", time: 1)
        guard case .openAlternates(_, let ribbon, _)? = script.tick(1.4).last else { return XCTFail("did not open") }
        XCTAssertEqual(ribbon.items.joined(), "EÈÉÊËĒĖĘ")
        script.move(2, to: CGPoint(x: ribbon.cellFrames[1].midX, y: ribbon.keyFrame.midY), time: 1.5)
        let lift = script.up(2, time: 1.6)
        // The alternate goes out exactly as picked, already a capital.
        XCTAssertEqual(lift.characterCommits, [YapCharacterCommit(touchID: 2, key: .character("e"), text: "È", base: "È", isAlternate: true)])
        // The one-letter Shift is used up.
        XCTAssertEqual(script.arbiter.shiftMode, .off)

        script.arbiter.shiftMode = .locked
        script.down(5, "o", time: 4)
        guard case .openAlternates(_, let capsRibbon, let selected)? = script.tick(4.4).last else { return XCTFail("did not open") }
        XCTAssertEqual(capsRibbon.items[selected], "O")
        script.move(5, to: CGPoint(x: capsRibbon.cellFrames[selected - 1].midX, y: capsRibbon.keyFrame.midY), time: 4.5)
        XCTAssertEqual(script.up(5, time: 4.6).committedText, "Ô")
        XCTAssertEqual(script.arbiter.shiftMode, .locked)
        XCTAssertEqual(script.text, "ÈÔ")
    }

    func testAnotherFingerTypesTheSelectedAlternateFirst() {
        var script = YapTouchScript()
        script.down(1, "e", time: 0)
        guard case .openAlternates(_, let ribbon, _)? = script.tick(0.4).last else { return XCTFail("did not open") }
        script.move(1, to: CGPoint(x: ribbon.cellFrames[2].midX, y: ribbon.keyFrame.midY), time: 0.5)
        let second = script.down(2, "r", time: 0.6)
        XCTAssertEqual(second.committedText, "é")
        XCTAssertTrue(second.contains(.dismissAlternates(touchID: 1)))
        script.up(2, time: 0.7)
        XCTAssertEqual(script.up(1, time: 0.8), [])
        XCTAssertEqual(script.text, "ér")
    }

    func testPunctuationAndDomainAlternates() {
        // `$` is in the right half: its row grows left and the default is its last cell.
        var script = YapTouchScript()
        script.tap(1, key: .layerToggle, time: 0)
        script.down(2, "$", time: 1)
        guard case .openAlternates(_, let ribbon, let selected)? = script.tick(1.4).last else { return XCTFail("did not open") }
        XCTAssertFalse(ribbon.expandsRight)
        XCTAssertEqual(selected, ribbon.items.count - 1)
        XCTAssertEqual(ribbon.items[selected], "$")
        let euro = ribbon.items.firstIndex(of: "€")!
        script.move(2, to: CGPoint(x: ribbon.cellFrames[euro].midX, y: ribbon.keyFrame.midY), time: 1.5)
        XCTAssertEqual(script.up(2, time: 1.6).committedText, "€")
        // A currency sign is not an apostrophe: the layer stays.
        XCTAssertEqual(script.arbiter.layer, .numbers)

        var url = YapTouchScript(YapKeyLayoutRequest(availableWidth: 390, keyboardType: .URL))
        let down = url.down(1, key: .bottomRow(".com"), time: 0)
        // A wide key has no callout.
        XCTAssertEqual(down, [.feedback(.keyDown(.character)), .highlight(touchID: 1, key: .bottomRow(".com"))])
        guard case .openAlternates(_, let domains, _)? = url.tick(0.4).last else { return XCTFail("did not open") }
        let net = domains.items.firstIndex(of: ".net")!
        url.move(1, to: CGPoint(x: domains.cellFrames[net].midX, y: domains.keyFrame.midY), time: 0.5)
        XCTAssertEqual(url.up(1, time: 0.6).committedText, ".net")
        // A quick tap is `.com`.
        XCTAssertEqual(url.tap(2, key: .bottomRow(".com"), time: 2).committedText, ".com")
        XCTAssertEqual(url.text, ".net.com")
    }

    func testChordsNeverOpenAlternates() {
        var script = YapTouchScript()
        script.down(1, key: .shift, time: 0)
        script.move(1, toKey: "e", time: 0.1)
        XCTAssertNil(script.arbiter.nextDeadline)
        XCTAssertEqual(script.tick(1), [])
        XCTAssertEqual(script.up(1, time: 1.1).committedText, "E")
    }

    func testTheRowOfAlternatesKeepsTheCaseItOpenedIn() {
        // Shift is used up by another key's rollover while the row is open: the row does
        // not change under the finger.
        var script = YapTouchScript()
        script.down(1, key: .shift, time: 0)
        script.down(2, "e", time: 0.1)
        guard case .openAlternates(_, let ribbon, _)? = script.tick(0.5).last else { return XCTFail("did not open") }
        XCTAssertEqual(ribbon.items.first, "E")
    }

    // MARK: - Trackpad

    func testHoldingSpaceStillFor380MillisecondsMakesItATrackpad() {
        var script = YapTouchScript()
        let start = script.snapshot.center(of: .space)
        XCTAssertEqual(script.down(1, key: .space, time: 0), [.feedback(.keyDown(.space)), .highlight(touchID: 1, key: .space)])
        XCTAssertEqual(script.tick(0.379), [])
        XCTAssertEqual(script.tick(0.380), [
            .feedback(.trackpadActivated),
            .highlight(touchID: 1, key: nil),
            .keycapLabelsDimmed(true),
            .trackpadBegan(touchID: 1)
        ])
        XCTAssertTrue(script.arbiter.isTrackpadActive)
        XCTAssertEqual(script.arbiter.touches[0].role, .spacebar(isTrackpad: true))

        XCTAssertEqual(
            script.move(1, to: CGPoint(x: start.x + 30, y: start.y), time: 0.50),
            [.trackpadMoved(touchID: 1, deltaX: 30)]
        )
        XCTAssertEqual(
            script.move(1, to: CGPoint(x: start.x - 12, y: start.y + 8), time: 0.55),
            [.trackpadMoved(touchID: 1, deltaX: -42)]
        )
        script.move(1, to: CGPoint(x: start.x + 30, y: start.y), time: 0.58)
        // Vertical movement moves nothing.
        XCTAssertEqual(script.move(1, to: CGPoint(x: start.x + 30, y: start.y - 60), time: 0.60), [])

        XCTAssertEqual(script.up(1, time: 0.70), [.trackpadEnded(touchID: 1), .keycapLabelsDimmed(false)])
        // No Space, on activation or on lift.
        XCTAssertEqual(script.text, "")
        XCTAssertFalse(script.log.hasCommit)
        XCTAssertFalse(script.arbiter.isTrackpadActive)
        XCTAssertEqual(YapTouchArbiter.trackpadDelay, 0.380)
        XCTAssertEqual(YapTouchArbiter.trackpadSlop, 12)
    }

    func testTwelvePointsOfDriftStillCountsAsStill() {
        var script = YapTouchScript()
        let start = script.snapshot.center(of: .space)
        script.down(1, key: .space, time: 0)
        XCTAssertEqual(script.move(1, to: CGPoint(x: start.x + 12, y: start.y), time: 0.2), [])
        XCTAssertTrue(script.tick(0.38).contains(.trackpadBegan(touchID: 1)))
        // The drift before activation is not cursor movement.
        XCTAssertEqual(
            script.move(1, to: CGPoint(x: start.x + 32, y: start.y), time: 1.38),
            [.trackpadMoved(touchID: 1, deltaX: 20)]
        )
        script.up(1, time: 1.5)
        XCTAssertEqual(script.text, "")
    }

    func testDraggingSpaceMoreThanTwelvePointsIsJustASpace() {
        var script = YapTouchScript()
        let start = script.snapshot.center(of: .space)
        script.down(1, key: .space, time: 0)
        XCTAssertEqual(script.move(1, to: CGPoint(x: start.x + 12.5, y: start.y), time: 0.2), [])
        XCTAssertNil(script.arbiter.nextDeadline)
        XCTAssertEqual(script.tick(0.6), [])
        // Coming back does not re-arm it.
        script.move(1, to: start, time: 0.7)
        XCTAssertEqual(script.tick(1.5), [])
        XCTAssertEqual(script.up(1, time: 1.6), [.commitSpace(touchID: 1), .highlight(touchID: 1, key: nil)])
        XCTAssertEqual(script.text, " ")
    }

    func testNothingElseIsTypedWhileTheTrackpadIsActive() {
        var script = YapTouchScript()
        script.down(1, key: .space, time: 0)
        script.tick(0.4)
        XCTAssertEqual(script.down(2, "a", time: 0.6), [])
        XCTAssertEqual(script.arbiter.touches.count, 1)
        XCTAssertEqual(script.up(2, time: 0.7), [])
        XCTAssertTrue(script.arbiter.isTrackpadActive)
        script.up(1, time: 0.8)
        XCTAssertEqual(script.text, "")
        // And the deck types again afterwards.
        script.tap(3, "a", time: 1)
        XCTAssertEqual(script.text, "a")
    }

    func testTrackpadDeltasAddUpToTheFingersTravel() {
        var script = YapTouchScript()
        let start = script.snapshot.center(of: .space)
        script.down(1, key: .space, time: 0)
        script.tick(0.38)
        var x = start.x
        var time = 0.4
        var generator = YapTestRandom(seed: 42)
        for _ in 0..<200 {
            x += CGFloat(generator.next(41)) - 20
            time += 0.008
            // Far past the keyboard's sides too: a trackpad finger is never clamped or dropped.
            script.move(1, to: CGPoint(x: x, y: start.y + CGFloat(generator.next(300)) - 150), time: time)
        }
        var total: CGFloat = 0
        for effect in script.log {
            if case .trackpadMoved(1, let deltaX) = effect { total += deltaX }
        }
        XCTAssertEqual(total, x - start.x, accuracy: 0.0001)
        XCTAssertTrue(script.arbiter.isTrackpadActive)
        XCTAssertEqual(script.up(1, time: time + 0.1), [.trackpadEnded(touchID: 1), .keycapLabelsDimmed(false)])
        XCTAssertEqual(script.text, "")
    }

    // MARK: - Return, Globe, Mic

    func testADisabledReturnDoesNothingAtAll() {
        var script = YapTouchScript(YapKeyLayoutRequest(availableWidth: 390, returnKeyType: .send, returnKeyEnabled: false))
        XCTAssertEqual(script.down(1, key: .return, time: 0), [])
        XCTAssertTrue(script.arbiter.touches.isEmpty)
        XCTAssertEqual(script.tick(1), [])
        XCTAssertEqual(script.up(1, time: 1.1), [])

        // It does not even count as a second finger for a letter that is down.
        script.down(2, "a", time: 2)
        XCTAssertEqual(script.down(3, key: .return, time: 2.05), [])
        XCTAssertEqual(script.up(3, time: 2.1), [])
        XCTAssertEqual(script.up(2, time: 2.15).calloutLingers, [0.065])
        XCTAssertEqual(script.text, "a")
        XCTAssertFalse(script.log.contains { if case .commitReturn = $0 { return true } else { return false } })
        XCTAssertEqual(script.log.filter(\.isKeyDownFeedback).count, 1)
    }

    func testReturnTypesOnlyWhileTheFingerIsStillOnIt() {
        var script = YapTouchScript()
        XCTAssertEqual(script.down(1, key: .return, time: 0), [.feedback(.keyDown(.modifier)), .highlight(touchID: 1, key: .return)])
        XCTAssertEqual(script.up(1, time: 0.1), [.commitReturn(touchID: 1), .highlight(touchID: 1, key: nil)])

        script.down(2, key: .return, time: 1)
        XCTAssertEqual(script.move(2, toKey: "g", time: 1.1), [.highlight(touchID: 2, key: nil)])
        XCTAssertEqual(script.up(2, time: 1.2), [])

        // Off and back on again is still a Return.
        script.down(3, key: .return, time: 2)
        script.move(3, toKey: "g", time: 2.1)
        XCTAssertEqual(script.move(3, to: script.snapshot.center(of: .return), time: 2.2), [.highlight(touchID: 3, key: .return)])
        XCTAssertEqual(script.up(3, time: 2.3).committedText, "\n")
        XCTAssertEqual(script.text, "\n\n")
    }

    func testReturnDisabledWhileHeldTypesNothing() {
        var script = YapTouchScript(YapKeyLayoutRequest(availableWidth: 390, returnKeyType: .search))
        script.down(1, key: .return, time: 0)
        // The field emptied under the finger. Nothing moved, so the touch is kept.
        var request = script.arbiter.layoutRequest
        request.returnKeyEnabled = false
        XCTAssertEqual(script.arbiter.updateLayout(request), [])
        XCTAssertEqual(script.arbiter.touches.count, 1)
        XCTAssertEqual(script.up(1, time: 0.1), [.highlight(touchID: 1, key: nil)])
        XCTAssertEqual(script.text, "")
    }

    func testGlobeTapAndLongPress() {
        var script = YapTouchScript(YapKeyLayoutRequest(availableWidth: 390, showsGlobe: true, showsMic: true))
        let globe = script.snapshot.required(.globe)
        XCTAssertEqual(script.down(1, key: .globe, time: 0), [.feedback(.keyDown(.modifier)), .highlight(touchID: 1, key: .globe)])
        XCTAssertEqual(script.up(1, time: 0.1), [.globeTap(touchID: 1), .highlight(touchID: 1, key: nil)])

        script.down(2, key: .globe, time: 1)
        XCTAssertEqual(script.arbiter.nextDeadline, 1.5)
        XCTAssertEqual(script.tick(1.49), [])
        XCTAssertEqual(script.tick(1.5), [.globeLongPress(touchID: 2, keyFrame: globe.visualFrame), .highlight(touchID: 2, key: nil)])
        // Lifting after the list has opened is not also a tap.
        XCTAssertEqual(script.up(2, time: 2), [])

        XCTAssertEqual(script.tap(3, key: .mic, time: 3).filter { $0 == .micTap(touchID: 3) }.count, 1)
        XCTAssertEqual(script.text, "")
    }

    // MARK: - Callout linger

    func testCalloutLingersOnlyOnAnOrdinaryLift() {
        // Ordinary lift: 65 ms.
        var script = YapTouchScript()
        script.down(1, "g", time: 0)
        XCTAssertEqual(script.up(1, time: 0.1).calloutLingers, [0.065])
        // Rollover: gone at once.
        script.down(2, "g", time: 1)
        XCTAssertEqual(script.down(3, "h", time: 1.05).calloutLingers, [0])
        script.up(3, time: 1.1)
        script.up(2, time: 1.15)
        // Dragged off: gone at once.
        script.down(4, "g", time: 2)
        XCTAssertEqual(script.move(4, to: CGPoint(x: 100, y: -100), time: 2.05).calloutLingers, [0])
        script.up(4, time: 2.1)
        // Cancelled by the system: gone at once.
        script.down(5, "g", time: 3)
        XCTAssertEqual(script.cancelAll().calloutLingers, [0])
        // Alternates opening replaces it at once.
        script.down(6, "e", time: 4)
        XCTAssertEqual(script.tick(4.4).calloutLingers, [0])
        script.up(6, time: 4.5)
        XCTAssertEqual(YapTouchArbiter.calloutLinger, 0.065)
    }

    func testLandscapeAndKeypadsTypeWithoutCallouts() {
        var landscape = YapTouchScript(yapLandscapeRequests[0])
        let down = landscape.down(1, "q", time: 0)
        XCTAssertEqual(down, [.feedback(.keyDown(.character)), .highlight(touchID: 1, key: .character("q"))])
        XCTAssertEqual(landscape.up(1, time: 0.1), [.typed("q", key: .character("q"), touchID: 1), .highlight(touchID: 1, key: nil)])

        var pad = YapTouchScript(YapKeyLayoutRequest(availableWidth: 390, keyboardType: .numberPad))
        pad.tap(1, "5", time: 0)
        pad.tap(2, "0", time: 1)
        // The empty corner is not a key.
        XCTAssertEqual(pad.down(3, key: .blank, time: 2), [])
        XCTAssertEqual(pad.up(3, time: 2.1), [])
        XCTAssertEqual(pad.down(4, key: .delete, time: 3).last, .backspaceDown(touchID: 4))
        pad.up(4, time: 3.1)
        XCTAssertEqual(pad.text, "50")
        XCTAssertFalse(pad.log.contains { if case .showCallout = $0 { return true } else { return false } })

        var decimal = YapTouchScript(YapKeyLayoutRequest(availableWidth: 390, keyboardType: .decimalPad, decimalSeparator: ","))
        decimal.tap(1, "3", time: 0)
        decimal.tap(2, ",", time: 1)
        decimal.tap(3, "5", time: 2)
        XCTAssertEqual(decimal.text, "3,5")
    }

    // MARK: - Cancellation

    func testCancelAllDropsEverythingAndTypesNothing() {
        var script = YapTouchScript()
        script.down(1, key: .shift, time: 0)
        script.down(2, key: .delete, time: 0.1)
        script.down(3, "t", time: 0.2)
        XCTAssertEqual(script.arbiter.touches.count, 3)

        let before = script.log.count
        let cancelled = script.cancelAll()
        XCTAssertFalse(cancelled.hasCommit)
        XCTAssertFalse(cancelled.hasClick)
        XCTAssertTrue(cancelled.contains(.dismissCallout(touchID: 3, linger: 0)))
        XCTAssertTrue(cancelled.contains(.highlight(touchID: 1, key: nil)))
        XCTAssertTrue(cancelled.contains(.highlight(touchID: 2, key: nil)))
        XCTAssertTrue(cancelled.contains(.highlight(touchID: 3, key: nil)))
        XCTAssertTrue(cancelled.contains(.shiftHoldCancelled(touchID: 1)))
        XCTAssertFalse(cancelled.contains { if case .shiftHoldEnded = $0 { return true } else { return false } })
        XCTAssertTrue(script.arbiter.touches.isEmpty)
        XCTAssertNil(script.arbiter.nextDeadline)
        XCTAssertFalse(script.arbiter.isShiftHeld)

        // Fingers still on the glass lift into nothing, and no timer is left to fire.
        XCTAssertEqual(script.up(3, time: 0.5), [])
        XCTAssertEqual(script.up(1, time: 0.6), [])
        XCTAssertEqual(script.up(2, time: 0.7), [])
        XCTAssertEqual(script.tick(5), [])
        XCTAssertEqual(script.text, "")
        XCTAssertEqual(script.log.count, before + cancelled.count)
        // Backspace was already stopped by the letter that landed after it.
        XCTAssertEqual(script.log.filter { $0 == .backspaceUp(touchID: 2) }.count, 1)
        // A second cancel is a no-op.
        XCTAssertEqual(script.cancelAll(), [])
    }

    func testCancelAllStopsARepeatingBackspace() {
        var script = YapTouchScript()
        script.down(1, key: .delete, time: 0)
        XCTAssertEqual(script.cancelAll(), [.highlight(touchID: 1, key: nil), .backspaceUp(touchID: 1)])
    }

    func testCancelAllClosesAlternatesTrackpadAndAHeldLayer() {
        var alternates = YapTouchScript()
        alternates.down(1, "e", time: 0)
        alternates.tick(0.4)
        XCTAssertEqual(alternates.cancelAll(), [.highlight(touchID: 1, key: nil), .dismissAlternates(touchID: 1)])
        XCTAssertEqual(alternates.text, "")

        var trackpad = YapTouchScript()
        trackpad.down(1, key: .space, time: 0)
        trackpad.tick(0.4)
        XCTAssertEqual(trackpad.cancelAll(), [.trackpadEnded(touchID: 1), .keycapLabelsDimmed(false)])
        XCTAssertFalse(trackpad.arbiter.isTrackpadActive)
        XCTAssertEqual(trackpad.text, "")

        // Space that had not become a trackpad yet is not typed either.
        var space = YapTouchScript()
        space.down(1, key: .space, time: 0)
        XCTAssertEqual(space.cancelAll(), [.highlight(touchID: 1, key: nil)])
        XCTAssertEqual(space.tick(1), [])

        var layer = YapTouchScript()
        layer.down(1, key: .layerToggle, time: 0)
        layer.move(1, toKey: "5", time: 0.1)
        let cancelled = layer.cancelAll()
        XCTAssertFalse(cancelled.hasCommit)
        XCTAssertEqual(cancelled.layerChanges, [.letters])
        XCTAssertEqual(layer.arbiter.layer, .letters)
    }

    func testOneCancelledFingerLeavesTheOthersAlone() {
        var script = YapTouchScript()
        script.down(1, "t", time: 0)
        script.down(2, "h", time: 0.03)
        let cancelled = script.arbiter.touchCancelled(YapTouchEvent(touchID: 2, point: .zero, timestamp: 0.05))
        XCTAssertEqual(cancelled, [.highlight(touchID: 2, key: nil), .dismissCallout(touchID: 2, linger: 0)])
        XCTAssertEqual(script.arbiter.touches.map(\.id), [1])
        script.up(1, time: 0.1)
        XCTAssertEqual(script.text, "t")
    }

    func testALayoutChangeCancelsTouchesButARelabelDoesNot() {
        var script = YapTouchScript()
        script.down(1, "a", time: 0)
        // Return's label changing moves no key.
        var relabel = script.arbiter.layoutRequest
        relabel.returnKeyType = .send
        XCTAssertEqual(script.arbiter.updateLayout(relabel), [])
        XCTAssertEqual(script.arbiter.snapshot.returnKey.label, "Send")
        XCTAssertEqual(script.up(1, time: 0.1).committedText, "a")

        // A new width moves every key.
        script.down(2, "a", time: 1)
        var wider = relabel
        wider.availableWidth = 430
        let effects = script.arbiter.updateLayout(wider)
        XCTAssertEqual(effects, [.highlight(touchID: 2, key: nil), .dismissCallout(touchID: 2, linger: 0)])
        XCTAssertTrue(script.arbiter.touches.isEmpty)
        XCTAssertEqual(script.arbiter.snapshot.size.width, 430)
        XCTAssertEqual(script.text, "a")
    }

    func testANewFieldTypeOpensOnItsOwnLayer() {
        var script = YapTouchScript()
        script.tap(1, key: .layerToggle, time: 0)
        XCTAssertEqual(script.arbiter.layer, .numbers)

        // The same field resizing keeps the layer the user is on.
        var resized = YapKeyLayoutRequest(availableWidth: 430)
        XCTAssertEqual(script.arbiter.updateLayout(resized), [])
        XCTAssertEqual(script.arbiter.layer, .numbers)

        resized.keyboardType = .numberPad
        XCTAssertEqual(script.arbiter.updateLayout(resized), [.layerChanged(.numberPad, cause: .external)])
        XCTAssertFalse(YapAdaptiveHitboxEngine.isEnabled(context: script.arbiter.hitboxContext, snapshot: script.arbiter.snapshot))

        resized.keyboardType = .emailAddress
        XCTAssertEqual(script.arbiter.updateLayout(resized), [.layerChanged(.letters, cause: .external)])
        XCTAssertEqual(script.arbiter.hitboxContext.keyboardType, .emailAddress)

        XCTAssertEqual(script.arbiter.setLayer(.symbols), [.layerChanged(.symbols, cause: .external)])
        XCTAssertEqual(script.arbiter.setLayer(.symbols), [])
        // A layer the field cannot show falls back to its own.
        XCTAssertEqual(script.arbiter.setLayer(.numberPad), [.layerChanged(.letters, cause: .external)])
    }

    func testACollapsedKeyboardTakesNoTouches() {
        var script = YapTouchScript(YapKeyLayoutRequest(availableWidth: 390, availableHeight: 60))
        XCTAssertEqual(script.down(1, at: CGPoint(x: 100, y: 50), time: 0), [])
        XCTAssertEqual(script.up(1, time: 0.1), [])
    }

    // MARK: - Ordering and capacity

    func testFingersAreTakenInTouchDownOrder() {
        // Delivered newest first; processed oldest first.
        var arbiter = YapTouchArbiter(layout: YapKeyLayoutRequest(availableWidth: 390))
        let snapshot = arbiter.snapshot
        var effects = arbiter.touchesBegan([
            YapTouchEvent(touchID: 2, point: snapshot.center("h"), timestamp: 0.020),
            YapTouchEvent(touchID: 1, point: snapshot.center("t"), timestamp: 0.010)
        ])
        XCTAssertEqual(arbiter.touches.map(\.id), [1, 2])
        XCTAssertEqual(effects.committedText, "t")
        effects += arbiter.touchEnded(YapTouchEvent(touchID: 1, point: snapshot.center("t"), timestamp: 0.05))
        effects += arbiter.touchEnded(YapTouchEvent(touchID: 2, point: snapshot.center("h"), timestamp: 0.06))
        XCTAssertEqual(effects.committedText, "th")

        // The same instant: the order UIKit delivered them in.
        var tie = YapTouchArbiter(layout: YapKeyLayoutRequest(availableWidth: 390))
        var tied = tie.touchesBegan([
            YapTouchEvent(touchID: 7, point: snapshot.center("o"), timestamp: 1),
            YapTouchEvent(touchID: 3, point: snapshot.center("k"), timestamp: 1)
        ])
        XCTAssertEqual(tie.touches.map(\.id), [7, 3])
        XCTAssertLessThan(tie.touches[0].sequence, tie.touches[1].sequence)
        tied += tie.touchEnded(YapTouchEvent(touchID: 3, point: snapshot.center("k"), timestamp: 1.05))
        tied += tie.touchEnded(YapTouchEvent(touchID: 7, point: snapshot.center("o"), timestamp: 1.06))
        XCTAssertEqual(tied.committedText, "ok")
    }

    func testAFifthFingerIsIgnoredWithoutDisturbingTheFour() {
        var script = YapTouchScript()
        script.down(1, "q", time: 0)
        script.down(2, "w", time: 0.01)
        script.down(3, "e", time: 0.02)
        script.down(4, "r", time: 0.03)
        XCTAssertEqual(script.arbiter.touches.count, 4)
        XCTAssertEqual(script.text, "qwe")

        // R is still waiting to be typed, and a fifth finger does not hurry it.
        XCTAssertEqual(script.down(5, "t", time: 0.04), [])
        XCTAssertEqual(script.arbiter.touches.map(\.id), [1, 2, 3, 4])
        XCTAssertFalse(script.arbiter.touches[3].committed)
        XCTAssertEqual(script.up(5, time: 0.05), [])

        for id in [1, 2, 3, 4] as [UInt64] {
            script.up(id, time: 0.1 + Double(id) * 0.01)
        }
        XCTAssertEqual(script.text, "qwer")
        XCTAssertEqual(YapTouchArbiter.maximumTouches, 4)
        // Room again.
        script.tap(6, "t", time: 1)
        XCTAssertEqual(script.text, "qwert")
    }

    func testTheSameTouchBeginningTwiceIsIgnored() {
        var script = YapTouchScript()
        script.down(1, "a", time: 0)
        XCTAssertEqual(script.down(1, "b", time: 0.01), [])
        XCTAssertEqual(script.arbiter.touches.count, 1)
        // Events for a finger the arbiter never saw are ignored too.
        XCTAssertEqual(script.move(9, toKey: "c", time: 0.02), [])
        XCTAssertEqual(script.up(9, time: 0.03), [])
    }

    // MARK: - Exactly once

    func testRandomTapTimelinesTypeEveryLetterOnceInTouchDownOrder() {
        var generator = YapTestRandom(seed: 0x5EED_CAFE)
        let letters = Array("qwertyuiopasdfghjklzxcvbnm")
        for _ in 0..<60 {
            var script = YapTouchScript()
            var expected = ""
            var active: [UInt64] = []
            var nextID: UInt64 = 1
            var time: TimeInterval = 0
            for _ in 0..<80 {
                time += 0.004 + Double(generator.next(20)) / 1000
                if active.count < 4, active.isEmpty || generator.next(3) > 0 {
                    let letter = letters[generator.next(letters.count)]
                    script.down(nextID, String(letter), time: time)
                    expected.append(letter)
                    active.append(nextID)
                    nextID += 1
                } else {
                    script.up(active.remove(at: generator.next(active.count)), time: time)
                }
            }
            for id in active {
                time += 0.01
                script.up(id, time: time)
            }
            XCTAssertEqual(script.text, expected)
            XCTAssertEqual(script.log.filter(\.isKeyDownFeedback).count, expected.count)
            XCTAssertTrue(script.arbiter.touches.isEmpty)
        }
    }

    func testRandomTimelinesNeverTypeTwiceForOneFinger() {
        var generator = YapTestRandom(seed: 0xB01D_FACE)
        let targets: [YapKeyID] = Array("qwertyuiopasdfghjklzxcvbnm").map { .character(String($0)) }
            + [.space, .space, .return, .delete, .shift, .layerToggle]
        var exercised = (commits: 0, alternates: 0, layers: 0, trackpads: 0)
        for round in 0..<80 {
            var script = YapTouchScript()
            // The host's Shift state, as far as these timelines go: whatever it was told last.
            script.arbiter.shiftMode = [.off, .once, .locked][round % 3]
            var active: [UInt64] = []
            var nextID: UInt64 = 1
            var time: TimeInterval = 0
            var accepted = 0
            for _ in 0..<120 {
                time += Double(generator.next(140)) / 1000
                let width = script.snapshot.size.width
                let deck = script.snapshot.deckFrame
                switch generator.next(10) {
                case 0...3 where active.isEmpty && generator.next(6) == 0:
                    // A lone finger resting on Space long enough to become the trackpad.
                    if let space = script.snapshot.key(.space) {
                        script.down(nextID, at: CGPoint(x: space.visualFrame.midX, y: space.visualFrame.midY), time: time)
                        accepted += 1
                        active.append(nextID)
                        nextID += 1
                        time += 0.4
                        script.tick(time)
                    }
                case 0...3 where active.count < 5:
                    // By position, so the same finger aims at whatever layer is showing.
                    let key = script.snapshot.key(targets[generator.next(targets.count)])
                    let point = key.map { CGPoint(x: $0.visualFrame.midX, y: $0.visualFrame.midY) }
                        ?? CGPoint(x: CGFloat(generator.next(Int(width))), y: deck.minY + CGFloat(generator.next(Int(deck.height))))
                    script.down(nextID, at: point, time: time)
                    if script.arbiter.touches.contains(where: { $0.id == nextID }) { accepted += 1 }
                    active.append(nextID)
                    nextID += 1
                case 4...5 where !active.isEmpty:
                    let point = CGPoint(
                        x: CGFloat(generator.next(Int(width) + 60)) - 30,
                        y: deck.minY - 50 + CGFloat(generator.next(Int(deck.height) + 110))
                    )
                    script.move(active[generator.next(active.count)], to: point, time: time)
                case 6...8 where !active.isEmpty:
                    script.up(active.remove(at: generator.next(active.count)), time: time)
                case 9:
                    if generator.next(12) == 0 {
                        script.cancelAll()
                        active.removeAll()
                    } else {
                        script.tick(time)
                    }
                default:
                    script.tick(time)
                }
                XCTAssertLessThanOrEqual(script.arbiter.touches.count, 4)
            }
            for id in active {
                time += 0.01
                script.up(id, time: time)
            }
            script.tick(time + 5)

            // No finger types twice, and nothing is typed without a finger having clicked.
            var commits: [UInt64: Int] = [:]
            for effect in script.log {
                switch effect {
                case .commitCharacter(let commit):
                    commits[commit.touchID, default: 0] += 1
                case .commitSpace(let id), .commitReturn(let id):
                    commits[id, default: 0] += 1
                default:
                    break
                }
            }
            XCTAssertTrue(commits.values.allSatisfy { $0 == 1 }, "round \(round): \(commits)")
            XCTAssertLessThanOrEqual(commits.count, accepted, "round \(round)")
            XCTAssertEqual(script.log.filter(\.isKeyDownFeedback).count, accepted, "round \(round)")

            // Everything that was put up is taken down again.
            XCTAssertTrue(script.arbiter.touches.isEmpty, "round \(round)")
            XCTAssertNil(script.arbiter.nextDeadline, "round \(round)")
            XCTAssertFalse(script.arbiter.isTrackpadActive, "round \(round)")
            var callouts: [UInt64: Int] = [:]
            var ribbons: [UInt64: Int] = [:]
            var highlighted: [UInt64: YapKeyID] = [:]
            var backspaces = 0
            var trackpads = 0
            var shiftHolds = 0
            var dimmed = false
            for effect in script.log {
                switch effect {
                case .showCallout(let id, _, _): callouts[id, default: 0] += 1
                case .dismissCallout(let id, _): callouts[id, default: 0] -= 1
                case .openAlternates(let id, _, _): ribbons[id, default: 0] += 1
                case .dismissAlternates(let id): ribbons[id, default: 0] -= 1
                case .highlight(let id, let key): highlighted[id] = key
                case .backspaceDown: backspaces += 1
                case .backspaceUp: backspaces -= 1
                case .trackpadBegan: trackpads += 1
                case .trackpadEnded: trackpads -= 1
                case .shiftHoldBegan: shiftHolds += 1
                case .shiftHoldEnded, .shiftHoldCancelled: shiftHolds -= 1
                case .keycapLabelsDimmed(let value): dimmed = value
                default: break
                }
            }
            XCTAssertTrue(callouts.values.allSatisfy { $0 == 0 }, "round \(round): callouts \(callouts)")
            XCTAssertTrue(ribbons.values.allSatisfy { $0 == 0 }, "round \(round): alternates \(ribbons)")
            XCTAssertTrue(highlighted.isEmpty, "round \(round): still highlighted \(highlighted)")
            XCTAssertEqual(backspaces, 0, "round \(round)")
            XCTAssertEqual(trackpads, 0, "round \(round)")
            XCTAssertEqual(shiftHolds, 0, "round \(round)")
            XCTAssertFalse(dimmed, "round \(round)")
            exercised.commits += commits.count
            exercised.alternates += ribbons.count
            exercised.layers += script.log.layerChanges.count
            exercised.trackpads += script.log.filter { if case .trackpadBegan = $0 { return true } else { return false } }.count
        }
        // The timelines really did reach the interesting states.
        XCTAssertGreaterThan(exercised.commits, 500)
        XCTAssertGreaterThan(exercised.alternates, 5)
        XCTAssertGreaterThan(exercised.layers, 50)
        XCTAssertGreaterThan(exercised.trackpads, 2)
    }
}

/// A small fixed-seed generator, so the random timelines are the same on every run.
struct YapTestRandom {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    /// A number in `0..<upperBound`.
    mutating func next(_ upperBound: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 33) % UInt64(max(upperBound, 1)))
    }
}
