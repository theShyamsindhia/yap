import CoreGraphics
import XCTest
@testable import YapCore

/// Build 8 (0.1.87), Track A1: where the keys are, and that every point of the deck
/// belongs to exactly one of them.
final class YapKeyLayoutGeometryTests: XCTestCase {
    private func layout(
        _ width: CGFloat, type: YapKeyboardType = .default, layer: YapKeyboardLayer? = nil,
        globe: Bool = false, mic: Bool = false
    ) -> YapKeyLayoutSnapshot {
        YapKeyLayoutEngine.layout(YapKeyLayoutRequest(
            availableWidth: width, keyboardType: type, layer: layer, showsGlobe: globe, showsMic: mic
        ))
    }

    /// Every request the tiling tests run over: each portrait width and landscape deck,
    /// each keyboard type, each of its layers, with and without Globe and Mic.
    private func everyRequest() -> [YapKeyLayoutRequest] {
        var bases = yapPortraitWidths.map { YapKeyLayoutRequest(availableWidth: $0) }
        bases += yapLandscapeRequests
        var requests: [YapKeyLayoutRequest] = []
        for base in bases {
            for type in YapKeyboardType.allCases {
                for layer in type.availableLayers {
                    for extras in [false, true] {
                        var request = base
                        request.keyboardType = type
                        request.layer = layer
                        request.showsGlobe = extras
                        request.showsMic = extras
                        requests.append(request)
                    }
                }
            }
        }
        return requests
    }

    // MARK: - Measurements

    func testStandardPortraitUsesTheMeasuredGeometry() {
        let snapshot = layout(390)
        XCTAssertEqual(snapshot.metrics.widthClass, .standardPortrait)
        XCTAssertEqual(snapshot.metrics.accessoryBarHeight, 42)
        XCTAssertEqual(snapshot.metrics.topReserve, 6)
        XCTAssertEqual(snapshot.metrics.keyHeight, 43)
        XCTAssertEqual(snapshot.metrics.rowGap, 11)
        XCTAssertEqual(snapshot.metrics.keyGap, 7)
        XCTAssertEqual(snapshot.metrics.rowsHeight, 205)

        // Row 0 starts 48 pt down, right under the bar and its reserve.
        let q = snapshot.typing("q")
        XCTAssertEqual(q.visualFrame.minY, 48)
        XCTAssertEqual(q.visualFrame.height, 43)
        XCTAssertEqual(q.visualFrame.width, 32, accuracy: 0.001)
        XCTAssertEqual(snapshot.typing("w").visualFrame.minX - q.visualFrame.maxX, 7, accuracy: 0.001)
        XCTAssertEqual(snapshot.typing("a").visualFrame.minY - q.visualFrame.maxY, 11, accuracy: 0.001)
        XCTAssertEqual(snapshot.accessoryBarFrame, CGRect(x: 0, y: 0, width: 390, height: 42))
        XCTAssertEqual(snapshot.deckTop, 42)
        XCTAssertEqual(snapshot.size.height, snapshot.metrics.naturalHeight)
    }

    func testEachWidthClassHasItsOwnMeasurements() {
        for width in [CGFloat(320), 375, 380] {
            let metrics = YapKeyboardMetrics.resolve(availableWidth: width, isCompactLandscape: false)
            XCTAssertEqual(metrics.widthClass, .compactPortrait, "\(width)")
            XCTAssertEqual([metrics.accessoryBarHeight, metrics.topReserve, metrics.keyHeight, metrics.rowGap, metrics.keyGap, metrics.sideGutter], [38, 4, 42, 11, 6, 3])
        }
        for width in [CGFloat(381), 390, 402, 427] {
            let metrics = YapKeyboardMetrics.resolve(availableWidth: width, isCompactLandscape: false)
            XCTAssertEqual(metrics.widthClass, .standardPortrait, "\(width)")
            XCTAssertEqual([metrics.accessoryBarHeight, metrics.topReserve, metrics.keyHeight, metrics.rowGap, metrics.keyGap], [42, 6, 43, 11, 7])
            XCTAssertTrue((3.5...4).contains(metrics.sideGutter))
        }
        for width in [CGFloat(428), 430, 440] {
            let metrics = YapKeyboardMetrics.resolve(availableWidth: width, isCompactLandscape: false)
            XCTAssertEqual(metrics.widthClass, .largePortrait, "\(width)")
            XCTAssertEqual([metrics.accessoryBarHeight, metrics.topReserve, metrics.keyHeight, metrics.rowGap, metrics.keyGap, metrics.sideGutter], [42, 6, 45, 12, 7, 4])
        }
        let landscape = YapKeyboardMetrics.resolve(availableWidth: 844, isCompactLandscape: true)
        XCTAssertEqual(landscape.widthClass, .compactLandscape)
        XCTAssertEqual([landscape.accessoryBarHeight, landscape.topReserve, landscape.keyHeight, landscape.rowGap, landscape.keyGap], [32, 3, 34, 7, 6])
    }

    func testRowsAreTenNineAndSevenLettersCentred() {
        for width in yapPortraitWidths {
            let snapshot = layout(width)
            XCTAssertEqual(snapshot.rows.map(\.count), [10, 9, 9, 3], "\(width)")
            XCTAssertEqual(snapshot.keys(inRow: 0).compactMap(\.output).joined(), "qwertyuiop")
            XCTAssertEqual(snapshot.keys(inRow: 1).compactMap(\.output).joined(), "asdfghjkl")
            XCTAssertEqual(snapshot.keys(inRow: 2).compactMap(\.output).joined(), "zxcvbnm")

            let unit = snapshot.typing("q").visualFrame.width
            for key in snapshot.keys where key.isLetter {
                XCTAssertEqual(key.visualFrame.width, unit, accuracy: 0.001, "\(width) \(key.id)")
            }
            // Each row is centred on the deck.
            for row in 0..<3 {
                let keys = snapshot.keys(inRow: row)
                let left = keys.first!.visualFrame.minX
                let right = width - keys.last!.visualFrame.maxX
                XCTAssertEqual(left, right, accuracy: 0.001, "\(width) row \(row)")
            }
        }
    }

    func testShiftAndDeleteAreAboutOneAndAThirdLettersWide() {
        for width in yapPortraitWidths {
            let snapshot = layout(width)
            let unit = snapshot.typing("q").visualFrame.width
            let shift = snapshot.required(.shift)
            let delete = snapshot.required(.delete)
            XCTAssertEqual(shift.visualFrame.width, delete.visualFrame.width, accuracy: 0.001)
            XCTAssertTrue((1.25...1.45).contains(shift.visualFrame.width / unit), "\(width): \(shift.visualFrame.width / unit)")
        }
    }

    // MARK: - No dead zones

    func testTouchAreasTileTheDeckExactly() {
        for request in everyRequest() {
            let snapshot = YapKeyLayoutEngine.layout(request)
            let name = "\(request.availableWidth) \(request.keyboardType) \(snapshot.layer) extras=\(request.showsGlobe)"
            XCTAssertFalse(snapshot.keys.isEmpty, name)

            // The areas add up to the deck, so nothing is uncovered and nothing overlaps.
            let covered = snapshot.keys.reduce(CGFloat(0)) { $0 + $1.hitFrame.width * $1.hitFrame.height }
            XCTAssertEqual(covered, snapshot.deckFrame.width * snapshot.deckFrame.height, accuracy: 0.01, name)

            for key in snapshot.keys {
                XCTAssertTrue(key.hitFrame.width > 0 && key.hitFrame.height > 0, "\(name) \(key.id)")
                XCTAssertTrue(
                    key.hitFrame.insetBy(dx: -0.001, dy: -0.001).contains(key.visualFrame),
                    "\(name) \(key.id) is drawn outside its own touch area"
                )
                XCTAssertTrue(snapshot.deckFrame.insetBy(dx: -0.001, dy: -0.001).contains(key.hitFrame), "\(name) \(key.id)")
            }

            // Every row runs from one side of the deck to the other.
            for (index, row) in snapshot.rows.enumerated() {
                let keys = row.compactMap { snapshot.key($0) }
                XCTAssertEqual(keys.first?.hitFrame.minX, 0, "\(name) row \(index)")
                XCTAssertEqual(keys.last!.hitFrame.maxX, snapshot.size.width, accuracy: 0.0001, "\(name) row \(index)")
                XCTAssertTrue(keys.first!.edgeFlags.contains(.left))
                XCTAssertTrue(keys.last!.edgeFlags.contains(.right))
                for (left, right) in zip(keys, keys.dropFirst()) {
                    XCTAssertEqual(left.hitFrame.maxX, right.hitFrame.minX, accuracy: 0.0001, "\(name) \(left.id)|\(right.id)")
                }
            }
            // The top row starts at the bar and the bottom row ends at the deck's bottom.
            for key in snapshot.keys(inRow: 0) {
                XCTAssertEqual(key.hitFrame.minY, snapshot.deckTop, accuracy: 0.0001, name)
            }
            for key in snapshot.keys(inRow: snapshot.rows.count - 1) {
                XCTAssertEqual(key.hitFrame.maxY, snapshot.deckBottom, accuracy: 0.0001, name)
                XCTAssertTrue(key.edgeFlags.contains(.bottom))
            }
        }
    }

    func testEveryPointOfTheDeckResolvesToOneKey() {
        var requests = yapPortraitWidths.map { YapKeyLayoutRequest(availableWidth: $0) }
        requests += yapLandscapeRequests
        for base in requests {
            for layer in [YapKeyboardLayer.letters, .numbers, .symbols] {
                var request = base
                request.layer = layer
                let snapshot = YapKeyLayoutEngine.layout(request)
                var y = snapshot.deckTop
                while y < snapshot.deckBottom {
                    var x: CGFloat = 0
                    while x < snapshot.size.width {
                        let point = CGPoint(x: x, y: y)
                        let owners = snapshot.keys.filter { $0.hitFrame.contains(point) }
                        XCTAssertEqual(owners.count, 1, "\(request.availableWidth) \(layer) \(point)")
                        XCTAssertEqual(snapshot.hitKey(at: point)?.id, owners.first?.id)
                        x += 2.9
                    }
                    y += 2.3
                }
            }
        }
    }

    func testOuterKeysAreReachableAtTheScreenEdge() {
        for width in yapPortraitWidths {
            let snapshot = layout(width)
            let leftEdge: [(YapKeyID, String)] = [(.character("q"), "Q"), (.character("a"), "A"), (.shift, "Shift"), (.layerToggle, "123")]
            let rightEdge: [(YapKeyID, String)] = [(.character("p"), "P"), (.character("l"), "L"), (.delete, "Delete"), (.return, "Return")]
            for (id, name) in leftEdge {
                let key = snapshot.required(id)
                for x in [CGFloat(0), 0.5, 2, -6] {
                    XCTAssertEqual(snapshot.hitKey(at: CGPoint(x: x, y: key.visualFrame.midY))?.id, id, "\(width) \(name) at x=\(x)")
                }
            }
            for (id, name) in rightEdge {
                let key = snapshot.required(id)
                for x in [width - 0.01, width - 2, width, width + 6] {
                    XCTAssertEqual(snapshot.hitKey(at: CGPoint(x: x, y: key.visualFrame.midY))?.id, id, "\(width) \(name) at x=\(x)")
                }
            }
        }
    }

    func testTheSideMarginsOfTheHomeRowBelongToAAndL() {
        // The nine-key row leaves about 23 pt at each side at 390 pt. It all counts as A or L.
        let snapshot = layout(390)
        let a = snapshot.typing("a")
        let l = snapshot.typing("l")
        XCTAssertEqual(a.visualFrame.minX, 23, accuracy: 0.001)
        XCTAssertEqual(a.hitFrame.minX, 0)
        XCTAssertEqual(l.hitFrame.maxX, 390, accuracy: 0.0001)
        for x in stride(from: CGFloat(0), through: 22.6, by: 1.13) {
            XCTAssertEqual(snapshot.hitKey(at: CGPoint(x: x, y: a.visualFrame.midY))?.id, a.id, "x=\(x)")
            XCTAssertEqual(snapshot.hitKey(at: CGPoint(x: 389.99 - x, y: l.visualFrame.midY))?.id, l.id, "x=\(389.99 - x)")
        }
    }

    func testTheWideGapBesideShiftAndDeleteGoesSixtyFortyToTheLetters() {
        let snapshot = layout(390)
        let shift = snapshot.required(.shift)
        let delete = snapshot.required(.delete)
        let z = snapshot.typing("z")
        let m = snapshot.typing("m")
        XCTAssertEqual(z.visualFrame.minX - shift.visualFrame.maxX, 14, accuracy: 0.001)
        XCTAssertEqual(delete.visualFrame.minX - m.visualFrame.maxX, 14, accuracy: 0.001)

        XCTAssertEqual(shift.hitFrame.maxX, shift.visualFrame.maxX + 0.4 * 14, accuracy: 0.001)
        XCTAssertEqual(z.hitFrame.minX, z.visualFrame.minX - 0.6 * 14, accuracy: 0.001)
        XCTAssertEqual(m.hitFrame.maxX, m.visualFrame.maxX + 0.6 * 14, accuracy: 0.001)
        XCTAssertEqual(delete.hitFrame.minX, delete.visualFrame.minX - 0.4 * 14, accuracy: 0.001)

        // The same split holds at every width and on the numbers and symbols layers.
        for width in yapPortraitWidths {
            for layer in [YapKeyboardLayer.letters, .numbers, .symbols] {
                let keys = layout(width, layer: layer).keys(inRow: 2)
                let gutter = keys[1].visualFrame.minX - keys[0].visualFrame.maxX
                XCTAssertEqual(keys[0].hitFrame.maxX - keys[0].visualFrame.maxX, 0.4 * gutter, accuracy: 0.001, "\(width) \(layer)")
                let last = keys.count - 1
                let rightGutter = keys[last].visualFrame.minX - keys[last - 1].visualFrame.maxX
                XCTAssertEqual(keys[last - 1].hitFrame.maxX - keys[last - 1].visualFrame.maxX, 0.6 * rightGutter, accuracy: 0.001, "\(width) \(layer)")
            }
        }
    }

    func testRowGapsAreSplitBetweenTheRowsAboveAndBelow() {
        let snapshot = layout(390)
        let q = snapshot.typing("q")
        let a = snapshot.typing("a")
        XCTAssertEqual(q.hitFrame.maxY, q.visualFrame.maxY + 5.5, accuracy: 0.001)
        XCTAssertEqual(a.hitFrame.minY, a.visualFrame.minY - 5.5, accuracy: 0.001)
        // The reserve above the top row is part of the top row.
        XCTAssertEqual(q.hitFrame.minY, 42)
        XCTAssertEqual(snapshot.hitKey(at: CGPoint(x: q.visualFrame.midX, y: 43))?.id, q.id)
    }

    func testKeycapsNeverOverlap() {
        for request in everyRequest() {
            let keys = YapKeyLayoutEngine.layout(request).keys
            for (index, key) in keys.enumerated() {
                for other in keys[(index + 1)...] {
                    XCTAssertFalse(
                        key.visualFrame.insetBy(dx: 0.01, dy: 0.01).intersects(other.visualFrame.insetBy(dx: 0.01, dy: 0.01)),
                        "\(request.availableWidth) \(request.keyboardType) \(key.id) overlaps \(other.id)"
                    )
                }
            }
        }
    }

    // MARK: - Landscape

    func testLandscapeKeepsKeycapsInsideTheSafeArea() {
        for request in yapLandscapeRequests {
            for layer in [YapKeyboardLayer.letters, .numbers, .symbols] {
                var layered = request
                layered.layer = layer
                let snapshot = YapKeyLayoutEngine.layout(layered)
                XCTAssertEqual(snapshot.metrics.widthClass, .compactLandscape)
                XCTAssertEqual(snapshot.metrics.keyHeight, 34)
                XCTAssertEqual(snapshot.typing(layer == .letters ? "q" : (layer == .numbers ? "1" : "[")).visualFrame.minY, 35)
                for key in snapshot.keys {
                    XCTAssertGreaterThanOrEqual(key.visualFrame.minX, request.safeAreaLeft, "\(key.id)")
                    XCTAssertLessThanOrEqual(key.visualFrame.maxX, request.availableWidth - request.safeAreaRight + 0.001, "\(key.id)")
                }
                // The touch areas still reach the glass on both sides.
                for row in snapshot.rows {
                    XCTAssertEqual(snapshot.key(row.first!)?.hitFrame.minX, 0)
                    XCTAssertEqual(snapshot.key(row.last!)!.hitFrame.maxX, request.availableWidth, accuracy: 0.0001)
                }
            }
        }
    }

    func testPortraitIgnoresSideInsets() {
        let plain = layout(390)
        let inset = YapKeyLayoutEngine.layout(YapKeyLayoutRequest(availableWidth: 390, safeAreaLeft: 30, safeAreaRight: 30))
        XCTAssertEqual(plain.keys.map(\.visualFrame), inset.keys.map(\.visualFrame))
    }

    // MARK: - Height from the host

    func testATallerViewGivesTheExtraToTheBottomRow() {
        let natural = layout(390)
        let tall = YapKeyLayoutEngine.layout(YapKeyLayoutRequest(availableWidth: 390, availableHeight: natural.size.height + 20))
        XCTAssertEqual(tall.typing("q").visualFrame, natural.typing("q").visualFrame)
        XCTAssertEqual(tall.required(.space).hitFrame.maxY, natural.size.height + 20)
        XCTAssertEqual(tall.deckBottom, natural.size.height + 20)
    }

    func testAShorterViewSqueezesTheRowsToFit() {
        let snapshot = YapKeyLayoutEngine.layout(YapKeyLayoutRequest(availableWidth: 390, availableHeight: 200))
        XCTAssertFalse(snapshot.isCollapsed)
        XCTAssertEqual(snapshot.rows.count, 4)
        for key in snapshot.keys {
            XCTAssertLessThanOrEqual(key.visualFrame.maxY, 200.001)
            XCTAssertLessThanOrEqual(key.hitFrame.maxY, 200.001)
        }
        XCTAssertLessThan(snapshot.metrics.keyHeight, 43)
    }

    func testUnderAHundredPointsOnlyTheBarIsLeft() {
        let snapshot = YapKeyLayoutEngine.layout(YapKeyLayoutRequest(availableWidth: 390, availableHeight: 80))
        XCTAssertTrue(snapshot.isCollapsed)
        XCTAssertTrue(snapshot.keys.isEmpty)
        XCTAssertNil(snapshot.hitKey(at: CGPoint(x: 100, y: 60)))
        XCTAssertEqual(snapshot.accessoryBarFrame.height, 42)
        XCTAssertEqual(snapshot.deckFrame.height, 0)
    }

    func testLayoutIsDeterministic() {
        for request in everyRequest().prefix(40) {
            XCTAssertEqual(YapKeyLayoutEngine.layout(request), YapKeyLayoutEngine.layout(request))
        }
    }

    // MARK: - Callouts

    func testTopRowCalloutsStayInsideTheKeyboard() {
        for width in yapPortraitWidths {
            for layer in [YapKeyboardLayer.letters, .numbers, .symbols] {
                let snapshot = layout(width, layer: layer)
                for key in snapshot.keys(inRow: 0) {
                    guard let callout = YapKeyLayoutEngine.calloutGeometry(for: key, in: snapshot) else {
                        XCTFail("\(width) \(key.id) has no callout")
                        continue
                    }
                    let bubble = callout.bubbleFrame
                    XCTAssertTrue(callout.isTopRow)
                    XCTAssertGreaterThanOrEqual(bubble.minY, 2, "\(width) \(key.id)")
                    XCTAssertTrue((44...46).contains(bubble.height), "\(width) \(key.id): \(bubble.height)")
                    XCTAssertTrue((52...60).contains(bubble.width), "\(width) \(key.id): \(bubble.width)")
                    XCTAssertGreaterThanOrEqual(bubble.minX, 4, "\(width) \(key.id)")
                    XCTAssertLessThanOrEqual(bubble.maxX, width - 4 + 0.001, "\(width) \(key.id)")
                    // It rises over the accessory bar and never leaves the view.
                    XCTAssertLessThan(bubble.minY, snapshot.accessoryBarFrame.maxY)
                    XCTAssertTrue(CGRect(origin: .zero, size: snapshot.size).contains(bubble))
                }
            }
        }
    }

    func testStandardTopRowCalloutSitsExactlyTwoPointsFromTheTop() {
        let snapshot = layout(390)
        for output in ["q", "t", "p"] {
            let bubble = YapKeyLayoutEngine.calloutGeometry(for: snapshot.typing(output), in: snapshot)!.bubbleFrame
            XCTAssertEqual(bubble.minY, 2, accuracy: 0.001)
            XCTAssertEqual(bubble.height, 44, accuracy: 0.001)
        }
        // Q and P are pushed in from the sides; T is centred on its key.
        let q = YapKeyLayoutEngine.calloutGeometry(for: snapshot.typing("q"), in: snapshot)!
        let t = YapKeyLayoutEngine.calloutGeometry(for: snapshot.typing("t"), in: snapshot)!
        let p = YapKeyLayoutEngine.calloutGeometry(for: snapshot.typing("p"), in: snapshot)!
        XCTAssertEqual(q.bubbleFrame.minX, 4, accuracy: 0.001)
        XCTAssertEqual(p.bubbleFrame.maxX, 386, accuracy: 0.001)
        XCTAssertEqual(t.bubbleFrame.midX, t.keyFrame.midX, accuracy: 0.001)
    }

    func testLowerRowCalloutsSitAboveTheirKey() {
        for width in yapPortraitWidths {
            let snapshot = layout(width)
            for key in snapshot.keys where key.role == .character && key.row > 0 {
                let callout = YapKeyLayoutEngine.calloutGeometry(for: key, in: snapshot)!
                XCTAssertFalse(callout.isTopRow)
                XCTAssertTrue((44...57).contains(callout.bubbleFrame.height), "\(width) \(key.id)")
                XCTAssertTrue((52...60).contains(callout.bubbleFrame.width), "\(width) \(key.id)")
                XCTAssertLessThanOrEqual(callout.bubbleFrame.maxY, key.visualFrame.minY, "\(width) \(key.id)")
                XCTAssertGreaterThanOrEqual(callout.bubbleFrame.minX, 4)
                XCTAssertLessThanOrEqual(callout.bubbleFrame.maxX, width - 4 + 0.001)
                XCTAssertEqual(callout.cornerRadius, 14)
                XCTAssertTrue((34...36).contains(callout.glyphPointSize))
            }
        }
    }

    func testSpaceFunctionKeysWideKeysAndLandscapeHaveNoCallout() {
        let snapshot = layout(390, globe: true, mic: true)
        for id in [YapKeyID.space, .shift, .delete, .layerToggle, .return, .globe, .mic] {
            XCTAssertNil(YapKeyLayoutEngine.calloutGeometry(for: snapshot.required(id), in: snapshot), "\(id)")
        }
        let url = layout(390, type: .URL)
        XCTAssertNil(YapKeyLayoutEngine.calloutGeometry(for: url.required(.bottomRow(".com")), in: url))
        XCTAssertNotNil(YapKeyLayoutEngine.calloutGeometry(for: url.required(.bottomRow("/")), in: url))

        let landscape = YapKeyLayoutEngine.layout(yapLandscapeRequests[0])
        XCTAssertNil(YapKeyLayoutEngine.calloutGeometry(for: landscape.typing("q"), in: landscape))
        let pad = layout(390, type: .numberPad)
        XCTAssertNil(YapKeyLayoutEngine.calloutGeometry(for: pad.typing("5"), in: pad))
    }

    // MARK: - Alternates

    func testTheUSEnglishAlternatesAreAllThere() {
        let expected: [String: String] = [
            "a": "aàáâäæãåā", "c": "cçćč", "e": "eèéêëēėę", "i": "iîïíīįì", "l": "lł", "n": "nñń",
            "o": "oôöòóœøōõ", "s": "sßśš", "u": "uûüùúū", "y": "yÿ", "z": "zžźż",
            "0": "0°", "-": "-–—•", "/": "/\\", "$": "$₽¥€¢£₩", "&": "&§",
            "\"": "\"«»„“”", "'": "'`‘’", ".": ".…", "?": "?¿", "!": "!¡", "%": "%‰"
        ]
        for (base, row) in expected {
            XCTAssertEqual(YapKeyAlternates.alternates(for: base).joined(), row, base)
        }
        XCTAssertEqual(YapKeyAlternates.alternates(for: ".com"), [".com", ".net", ".org", ".edu", ".us"])
        XCTAssertEqual(YapKeyAlternates.alternates(for: "q"), [])

        // Each one is on the key that types its base, on whichever layer that key lives.
        let letters = layout(390)
        for base in ["a", "c", "e", "i", "l", "n", "o", "s", "u", "y", "z"] {
            let key = letters.typing(base)
            XCTAssertEqual(key.alternates.first, base)
            XCTAssertEqual(key.defaultAlternateIndex, 0)
            XCTAssertTrue(key.hasAlternates)
        }
        for base in ["q", "w", "r", "t", "p", "d", "f", "g", "h", "j", "k", "x", "v", "b", "m"] {
            XCTAssertFalse(letters.typing(base).hasAlternates, base)
        }
        let numbers = layout(390, layer: .numbers)
        for base in ["0", "-", "/", "$", "&", "\"", "'", ".", "?", "!"] {
            XCTAssertEqual(numbers.typing(base).alternates, YapKeyAlternates.alternates(for: base), base)
        }
        XCTAssertEqual(layout(390, layer: .symbols).typing("%").alternates, ["%", "‰"])
    }

    func testAlternatesAreCapitalsWhileShiftIsOn() {
        let snapshot = layout(390)
        XCTAssertEqual(snapshot.typing("e").alternates(shifted: true).joined(), "EÈÉÊËĒĖĘ")
        XCTAssertEqual(snapshot.typing("e").alternates(shifted: false).joined(), "eèéêëēėę")
        // One key still types one character.
        XCTAssertEqual(snapshot.typing("s").alternates(shifted: true), ["S", "ẞ", "Ś", "Š"])
        XCTAssertEqual(snapshot.typing("e").output(shifted: true), "E")
        XCTAssertEqual(snapshot.typing("e").label(shifted: true), "E")

        // Shift changes letters only.
        let numbers = layout(390, layer: .numbers)
        XCTAssertEqual(numbers.typing("$").alternates(shifted: true), numbers.typing("$").alternates)
        XCTAssertEqual(numbers.typing("1").output(shifted: true), "1")
        let url = layout(390, type: .URL)
        XCTAssertEqual(url.required(.bottomRow(".com")).alternates(shifted: true), [".com", ".net", ".org", ".edu", ".us"])
    }

    func testEveryRowOfAlternatesFitsAndPointsAwayFromItsEdge() {
        var requests = yapPortraitWidths.map { YapKeyLayoutRequest(availableWidth: $0) }
        requests += yapLandscapeRequests
        var checked = 0
        for base in requests {
            for type in [YapKeyboardType.default, .URL, .emailAddress] {
                for layer in [YapKeyboardLayer.letters, .numbers, .symbols] {
                    var request = base
                    request.keyboardType = type
                    request.layer = layer
                    let snapshot = YapKeyLayoutEngine.layout(request)
                    let width = snapshot.size.width
                    let insetLeft = request.isCompactLandscape ? request.safeAreaLeft : 0
                    let insetRight = request.isCompactLandscape ? request.safeAreaRight : 0
                    for key in snapshot.keys where key.hasAlternates {
                        for shifted in [false, true] {
                            let name = "\(width) \(type) \(layer) \(key.id) shifted=\(shifted)"
                            guard let ribbon = YapKeyLayoutEngine.alternateRibbonGeometry(for: key, in: snapshot, shifted: shifted) else {
                                XCTFail("no row for \(name)")
                                continue
                            }
                            checked += 1
                            XCTAssertGreaterThanOrEqual(ribbon.frame.minX, insetLeft + 4 - 0.001, name)
                            XCTAssertLessThanOrEqual(ribbon.frame.maxX, width - insetRight - 4 + 0.001, name)
                            XCTAssertGreaterThanOrEqual(ribbon.frame.minY, 2, name)
                            XCTAssertTrue((46...48).contains(ribbon.frame.height), name)
                            XCTAssertTrue((12...14).contains(ribbon.cornerRadius))
                            XCTAssertEqual(ribbon.items.count, key.alternates.count, name)
                            XCTAssertEqual(ribbon.cellFrames.count, ribbon.items.count, name)
                            XCTAssertEqual(ribbon.verticalTolerance, 90)
                            XCTAssertTrue((12...16).contains(ribbon.cancelMargin))

                            for (item, cell) in zip(ribbon.items, ribbon.cellFrames) {
                                let range: ClosedRange<CGFloat> = YapKeyAlternates.isDomain(item) ? 54...62 : 34...40
                                XCTAssertTrue(range.contains(cell.width + 0.0001) || range.contains(cell.width - 0.0001), "\(name) \(item): \(cell.width)")
                            }
                            XCTAssertEqual(ribbon.cellFrames.first!.minX, ribbon.frame.minX, accuracy: 0.001)
                            XCTAssertEqual(ribbon.cellFrames.last!.maxX, ribbon.frame.maxX, accuracy: 0.001)

                            // Left half grows right, right half grows left, and the default
                            // is always the base character.
                            let leftHalf = key.visualFrame.midX <= width / 2
                            XCTAssertEqual(ribbon.expandsRight, leftHalf, name)
                            XCTAssertEqual(ribbon.items[ribbon.defaultIndex], key.alternates(shifted: shifted)[0], name)
                            XCTAssertEqual(Set(ribbon.items), Set(key.alternates(shifted: shifted)), name)
                            // On the ordinary deck from 375 pt up nothing has to wrap: the
                            // default is the cell at the key's end of the row.
                            if type == .default, width >= 375 {
                                XCTAssertEqual(ribbon.defaultIndex, leftHalf ? 0 : ribbon.items.count - 1, name)
                            }
                            // The default cell is over the key it came from, so the finger
                            // that opened the row is already on it.
                            let defaultCell = ribbon.cellFrames[ribbon.defaultIndex]
                            XCTAssertTrue(
                                defaultCell.minX <= key.visualFrame.midX && key.visualFrame.midX <= defaultCell.maxX,
                                "\(name): default cell \(defaultCell) is not over \(key.visualFrame)"
                            )
                            XCTAssertEqual(ribbon.selectedIndex(at: CGPoint(x: key.visualFrame.midX, y: key.visualFrame.midY)), ribbon.defaultIndex, name)
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(checked, 500)
    }

    func testAnUnclampedRowCentresItsDefaultOnTheKey() {
        let snapshot = layout(390)
        let e = snapshot.typing("e")
        let left = YapKeyLayoutEngine.alternateRibbonGeometry(for: e, in: snapshot, shifted: false)!
        XCTAssertTrue(left.expandsRight)
        XCTAssertEqual(left.cellFrames[0].midX, e.visualFrame.midX, accuracy: 0.001)
        XCTAssertEqual(left.items.joined(), "eèéêëēėę")

        let o = snapshot.typing("o")
        let right = YapKeyLayoutEngine.alternateRibbonGeometry(for: o, in: snapshot, shifted: false)!
        XCTAssertFalse(right.expandsRight)
        XCTAssertEqual(right.cellFrames.last!.midX, o.visualFrame.midX, accuracy: 0.001)
        XCTAssertEqual(right.items.last, "o")
        XCTAssertEqual(right.items.joined(), "õōøœóòöôo")
        XCTAssertLessThan(right.frame.minX, o.visualFrame.minX)

        // The top row's alternates sit over the accessory bar, 2 pt down at the least.
        XCTAssertEqual(left.frame.minY, 2, accuracy: 0.001)
        // A row lower, the row of alternates clears the key by 4 pt.
        let a = snapshot.typing("a")
        let lower = YapKeyLayoutEngine.alternateRibbonGeometry(for: a, in: snapshot, shifted: false)!
        XCTAssertEqual(lower.frame.maxY, a.visualFrame.minY - 4, accuracy: 0.001)
    }

    func testDomainRowsUseWideCells() {
        let url = layout(390, type: .URL)
        let com = url.required(.bottomRow(".com"))
        let ribbon = YapKeyLayoutEngine.alternateRibbonGeometry(for: com, in: url, shifted: false)!
        XCTAssertEqual(Set(ribbon.items), [".com", ".net", ".org", ".edu", ".us"])
        XCTAssertEqual(ribbon.items[ribbon.defaultIndex], ".com")
        for cell in ribbon.cellFrames {
            XCTAssertTrue((54...62).contains(cell.width))
        }

        // The dot in an email field leads its domains with a narrow cell of its own.
        let email = layout(320, type: .emailAddress)
        let dot = email.required(.bottomRow("."))
        XCTAssertEqual(dot.alternates, [".", ".com", ".net", ".org", ".edu", ".us"])
        let emailRibbon = YapKeyLayoutEngine.alternateRibbonGeometry(for: dot, in: email, shifted: false)!
        XCTAssertGreaterThanOrEqual(emailRibbon.frame.minX, 4)
        XCTAssertLessThanOrEqual(emailRibbon.frame.maxX, 316.001)
        XCTAssertEqual(emailRibbon.items[emailRibbon.defaultIndex], ".")

        // There is no room to the dot's left for five domains, so the dot moves in from
        // the end of the row to stay under the finger and the last domain wraps round.
        let wide = layout(390, type: .emailAddress)
        let wideDot = wide.required(.bottomRow("."))
        let wrapped = YapKeyLayoutEngine.alternateRibbonGeometry(for: wideDot, in: wide, shifted: false)!
        XCTAssertFalse(wrapped.expandsRight)
        XCTAssertEqual(wrapped.items, [".edu", ".org", ".net", ".com", ".", ".us"])
        XCTAssertEqual(wrapped.cellFrames[wrapped.defaultIndex].midX, wideDot.visualFrame.midX, accuracy: 0.001)
    }

    func testSlidingAlongTheRowPicksEachCellAndLeavingItPicksNone() {
        let snapshot = layout(390)
        let ribbon = YapKeyLayoutEngine.alternateRibbonGeometry(for: snapshot.typing("e"), in: snapshot, shifted: false)!
        let fingerY = snapshot.typing("e").visualFrame.midY
        for (index, cell) in ribbon.cellFrames.enumerated() {
            XCTAssertEqual(ribbon.selectedIndex(at: CGPoint(x: cell.midX, y: fingerY)), index)
            XCTAssertEqual(ribbon.selectedIndex(at: CGPoint(x: cell.minX, y: ribbon.frame.midY)), index)
        }
        // Just past an end still counts as the end cell. Far past it is a cancel.
        XCTAssertEqual(ribbon.selectedIndex(at: CGPoint(x: ribbon.frame.minX - 13, y: fingerY)), 0)
        XCTAssertNil(ribbon.selectedIndex(at: CGPoint(x: ribbon.frame.minX - 15, y: fingerY)))
        XCTAssertEqual(ribbon.selectedIndex(at: CGPoint(x: ribbon.frame.maxX + 13, y: fingerY)), ribbon.items.count - 1)
        XCTAssertNil(ribbon.selectedIndex(at: CGPoint(x: ribbon.frame.maxX + 15, y: fingerY)))
        // 90 pt of vertical wander is fine. More is a cancel.
        XCTAssertEqual(ribbon.selectedIndex(at: CGPoint(x: ribbon.cellFrames[2].midX, y: ribbon.frame.maxY + 89)), 2)
        XCTAssertNil(ribbon.selectedIndex(at: CGPoint(x: ribbon.cellFrames[2].midX, y: ribbon.frame.maxY + 91)))
        XCTAssertEqual(ribbon.selectedIndex(at: CGPoint(x: ribbon.cellFrames[2].midX, y: ribbon.frame.minY - 89)), 2)
        XCTAssertNil(ribbon.selectedIndex(at: CGPoint(x: ribbon.cellFrames[2].midX, y: ribbon.frame.minY - 91)))
    }

    func testKeysWithoutAlternatesHaveNoRow() {
        let snapshot = layout(390)
        XCTAssertNil(YapKeyLayoutEngine.alternateRibbonGeometry(for: snapshot.typing("q"), in: snapshot, shifted: false))
        XCTAssertNil(YapKeyLayoutEngine.alternateRibbonGeometry(for: snapshot.required(.space), in: snapshot, shifted: false))
        XCTAssertNil(YapKeyLayoutEngine.alternateRibbonGeometry(for: snapshot.required(.shift), in: snapshot, shifted: false))
    }
}
