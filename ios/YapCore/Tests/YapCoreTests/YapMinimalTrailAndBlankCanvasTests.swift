import CoreGraphics
import Foundation
import XCTest
@testable import YapCore

/// The quiet trail shapes and their physics, Phantom's buttons, and what the open space of a
/// keyboard with no letters shows.
final class YapMinimalTrailAndBlankCanvasTests: XCTestCase {
    private let quiet: [YapGlideTrailShape] = [.hairline, .mist, .whisperDots, .keyWake, .graphite]

    private func trail(_ style: YapGlideTrailStyle, step: CGFloat = 8) -> (geometry: YapGlideTrailGeometry, now: TimeInterval) {
        let geometry = YapGlideTrailGeometry(lifetime: style.lifetime)
        for index in 0..<30 {
            geometry.append(CGPoint(x: 20 + CGFloat(index) * step, y: 60), at: Double(index) / 120)
        }
        let now = 29.0 / 120
        geometry.update(style: style, now: now)
        return (geometry, now)
    }

    private func temporaryStore() -> (store: YapSharedStore, folder: URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("yap-canvas-\(UUID().uuidString)")
        return (YapSharedStore(customContainerURL: folder, enableDarwinNotifications: false), folder)
    }

    // MARK: - Trail

    func testTheShapesThatWereThereKeepTheirNamesAndLooks() throws {
        XCTAssertEqual(
            YapGlideTrailShape.allCases.map(\.rawValue),
            ["ribbon", "ink", "laser", "bead", "spark", "hairline", "mist", "whisperDots", "keyWake", "graphite"]
        )
        XCTAssertEqual(YapGlideTrailShape.allCases.filter(\.isMinimal), quiet)
        // A style saved before there were physics is drawn as it always was.
        let old = Data(#"{"shape":"ink","color":"ocean","width":"bold"}"#.utf8)
        let style = try JSONDecoder().decode(YapGlideTrailStyle.self, from: old)
        XCTAssertEqual(style, YapGlideTrailStyle(shape: .ink, color: .ocean, width: .bold))
        XCTAssertEqual(style.renderedOpacity, 1)
        XCTAssertEqual(style.lifetime, YapGlideTrailGeometry.defaultLifetime)
        for shape in YapGlideTrailShape.allCases where !shape.isMinimal {
            for width in YapGlideTrailWidth.allCases {
                XCTAssertEqual(YapGlideTrailStyle(shape: shape, width: width).headHalfWidth, width.headHalfWidth)
            }
        }
    }

    func testEveryQuietShapeIsFaintAtAnyOpacity() {
        let limits: [YapGlideTrailShape: ClosedRange<Double>] = [
            .hairline: 0.32...0.45, .mist: 0.14...0.22, .whisperDots: 0.2...0.5, .keyWake: 0.05...0.15, .graphite: 0.3...0.6
        ]
        for shape in quiet {
            for opacity in [0.15, 0.4, 1] {
                let style = YapGlideTrailStyle(shape: shape, physics: YapGlideTrailPhysics(opacity: opacity))
                let drawn = style.renderedOpacity
                XCTAssertTrue(limits[shape]!.contains((drawn * 1e6).rounded() / 1e6), "\(shape) \(drawn)")
            }
        }
        XCTAssertEqual(YapGlideTrailStyle(physics: .subtle).renderedOpacity, YapGlideTrailPhysics.subtle.opacity)
    }

    func testTheQuietShapesAreAsFineAsTheySay() throws {
        XCTAssertEqual(try XCTUnwrap(trail(YapGlideTrailStyle(shape: .hairline)).geometry.nodes.last).halfWidth * 2, 1.25, accuracy: 0.001)
        XCTAssertGreaterThan(try XCTUnwrap(trail(YapGlideTrailStyle(shape: .mist)).geometry.nodes.last).halfWidth * 2, 14)

        let dots = trail(YapGlideTrailStyle(shape: .whisperDots)).geometry.marks
        XCTAssertGreaterThan(dots.count, 3)
        for dot in dots { XCTAssertTrue((0...3).contains(dot.halfWidth * 2)) }
        for (a, b) in zip(dots.dropLast(), dots.dropLast().dropFirst()) {
            XCTAssertEqual(b.start.x - a.start.x, 10, accuracy: 0.1, "far enough apart to be dots")
        }

        // Half as wide as the finger's own spot only a little way behind it.
        let wake = trail(YapGlideTrailStyle(shape: .keyWake)).geometry
        let head = try XCTUnwrap(wake.nodes.last)
        for node in wake.nodes where head.distance - node.distance > 32 {
            XCTAssertLessThan(node.halfWidth, head.halfWidth / 2)
        }
        XCTAssertLessThan(YapGlideTrailStyle(shape: .keyWake).lifetime, 0.08)
    }

    func testGraphitesGrainLiesStillAsTheTrailMovesOn() {
        let style = YapGlideTrailStyle(shape: .graphite, physics: YapGlideTrailPhysics(taper: 0))
        let (geometry, now) = trail(style)
        let before = geometry.nodes
        XCTAssertGreaterThan(Set(before.map { ($0.halfWidth * 1_000).rounded() }).count, 5, "never the same width twice")
        geometry.update(style: style, now: now + 0.02)
        for node in geometry.nodes.dropFirst().dropLast() {
            guard let same = before.first(where: { abs($0.distance - node.distance) < 0.001 }) else { continue }
            XCTAssertEqual(node.halfWidth, same.halfWidth, accuracy: 0.001)
        }
    }

    func testPhysicsStayInRangeAndSurviveStorage() throws {
        var physics = YapGlideTrailPhysics(opacity: 9, decaySeconds: -1, taper: .nan)
        XCTAssertEqual(physics, YapGlideTrailPhysics(opacity: 1, decaySeconds: 0.12, taper: 0.5))
        physics.opacity = 0
        physics.decaySeconds = 4
        physics.taper = 2
        XCTAssertEqual([physics.opacity, physics.decaySeconds, physics.taper], [0.15, 0.70, 1])
        physics.taper = .infinity
        XCTAssertEqual(physics.taper, 1, "what is not a number changes nothing")

        let subtle = YapGlideTrailStyle.subtle
        XCTAssertEqual(try JSONDecoder().decode(YapGlideTrailStyle.self, from: JSONEncoder().encode(subtle)), subtle)
        let odd = Data(#"{"shape":"mist","physics":{"opacity":"loud","decaySeconds":99}}"#.utf8)
        let read = try JSONDecoder().decode(YapGlideTrailStyle.self, from: odd)
        XCTAssertEqual(read.physics, YapGlideTrailPhysics(decaySeconds: 0.70))
        XCTAssertEqual(read.shape, .mist)
    }

    func testTaperAndDecayChangeTheTrail() throws {
        func tail(_ taper: Double) throws -> CGFloat {
            let nodes = trail(YapGlideTrailStyle(physics: YapGlideTrailPhysics(taper: taper))).geometry.nodes
            return nodes[nodes.count / 4].halfWidth
        }
        XCTAssertEqual(try tail(0), 4.5, accuracy: 0.001)
        XCTAssertGreaterThan(try tail(0.5), try tail(1))
        let short = trail(YapGlideTrailStyle(physics: YapGlideTrailPhysics(decaySeconds: 0.12))).geometry.bounds.width
        let long = trail(YapGlideTrailStyle(physics: YapGlideTrailPhysics(decaySeconds: 0.7))).geometry.bounds.width
        XCTAssertGreaterThan(long, short * 1.5)
        let geometry = YapGlideTrailGeometry()
        geometry.lifetime = .nan
        XCTAssertEqual(geometry.lifetime, YapGlideTrailGeometry.defaultLifetime)
    }

    func testAFrameOfAnyPhysicsMakesNoNewStorage() {
        let geometry = YapGlideTrailGeometry(lifetime: 0.7)
        let before = geometry.capacities
        for shape in quiet {
            let style = YapGlideTrailStyle(shape: shape, physics: YapGlideTrailPhysics(decaySeconds: 0.7, taper: 0.9))
            for index in 0..<1_000 {
                let t = Double(index) / 240
                geometry.append(CGPoint(x: 400 * sin(t * 40), y: 300 * cos(t * 31)), at: t)
                geometry.update(style: style, now: t)
            }
            geometry.reset()
        }
        XCTAssertEqual(geometry.capacities, before)
    }

    // MARK: - Phantom

    func testPhantomIsGlassBlankWithoutItsLetterKeys() {
        for isDark in [false, true] {
            let phantom = YapKeyboardTheme.variant(.phantomGlass, isDark: isDark)
            let blank = YapKeyboardTheme.variant(.glassBlank, isDark: isDark)
            for role in [YapKeycapRoleStyle.modifier, .action, .space, .delete] {
                XCTAssertEqual(phantom.finish(role), blank.finish(role), "\(role)")
            }
            XCTAssertEqual(phantom.cornerRadius, blank.cornerRadius)
            XCTAssertEqual(phantom.functionLegendOpacity, blank.functionLegendOpacity)
            XCTAssertEqual(phantom.accentsPlainReturn, blank.accentsPlainReturn)
            XCTAssertEqual(phantom.stroke, blank.stroke)
            XCTAssertEqual(phantom.alpha.fill, YapKeyboardThemeVariant.systemBackdrop(isDark: isDark), "nothing but the glass")
            XCTAssertTrue(phantom.hidesKeycaps && !blank.hidesKeycaps)
            XCTAssertEqual(phantom.homingKeys, ["f", "j"])
        }
    }

    // MARK: - Canvas

    func testTheModesAreNamedAndQuiet() {
        XCTAssertEqual(
            YapBlankCanvasMode.allCases.map(\.rawValue),
            ["clean", "voiceWave", "vibesWash", "minimalClock", "rhythmPulse", "topographic"]
        )
        XCTAssertEqual(YapBlankCanvasMode.allCases.map(\.title), [
            "Pure Blank", "Voice Hairline", "Vibes Cover Wash", "Minimal Clock", "Typing Rhythm", "Topographic Grain"
        ])
        for mode in YapBlankCanvasMode.allCases {
            XCTAssertLessThanOrEqual(mode.restOpacity, 0.16)
            XCTAssertLessThanOrEqual(mode.liveOpacity, 0.55)
            XCTAssertGreaterThanOrEqual(mode.liveOpacity, mode.restOpacity)
            XCTAssertFalse(mode.summary.isEmpty)
        }
    }

    func testTheChoiceIsKept() throws {
        let (store, folder) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(store.loadBlankCanvasStyle(), .default)
        XCTAssertEqual(store.blankCanvasMode, .clean)
        for mode in YapBlankCanvasMode.allCases {
            store.blankCanvasMode = mode
            XCTAssertEqual(YapSharedStore(customContainerURL: folder, enableDarwinNotifications: false).blankCanvasMode, mode)
        }
        let file = folder.appendingPathComponent("\(YapSharedStore.blankCanvasStyleKey).json")
        for text in [#"{"mode":"lava lamp"}"#, "{}", "not json"] {
            try Data(text.utf8).write(to: file)
            XCTAssertEqual(store.blankCanvasMode, .clean, text)
        }
    }

    func testTheVoiceLineIsCalmAndCanBeAnimated() {
        let size = CGSize(width: 390, height: 150)
        func height(_ level: Double) -> CGFloat {
            let y = YapBlankCanvasGeometry.wave(in: size, level: level, phase: 0.4).map(\.y)
            return y.max()! - y.min()!
        }
        XCTAssertLessThan(height(0), 7)
        XCTAssertGreaterThan(height(0), 0.5)
        XCTAssertGreaterThan(height(1), height(0.3))
        XCTAssertLessThan(height(.infinity), 7)
        for (level, phase) in [(0.0, 0.0), (1, 40), (0.5, .nan)] {
            let line = YapBlankCanvasGeometry.wave(in: size, level: level, phase: phase)
            XCTAssertEqual(line.count, YapBlankCanvasGeometry.wave(in: size, level: 0, phase: 0).count)
            XCTAssertEqual(line.first!.y, 75, accuracy: 0.001)
            XCTAssertEqual(line.last!.y, 75, accuracy: 0.001)
            XCTAssertTrue(line.allSatisfy { CGRect(origin: .zero, size: size).insetBy(dx: -0.001, dy: 0).contains($0) })
        }
        XCTAssertTrue(YapBlankCanvasGeometry.wave(in: .zero, level: 1, phase: 0).isEmpty)
    }

    func testContoursNeverCross() {
        let size = CGSize(width: 390, height: 150)
        let rings = YapBlankCanvasGeometry.contours(in: size)
        XCTAssertEqual(rings.count, 9)
        XCTAssertEqual(rings, YapBlankCanvasGeometry.contours(in: size), "the same every time")
        // Seen from their middle, with the zone made round, each is outside the last all the way.
        func reach(_ point: CGPoint) -> CGFloat {
            hypot((point.x / size.width - 0.46) / 0.66, (point.y / size.height - 0.54) / 0.72)
        }
        for (inner, outer) in zip(rings, rings.dropFirst()) {
            for (a, b) in zip(inner, outer) { XCTAssertGreaterThan(reach(b), reach(a) + 0.02) }
        }
        XCTAssertTrue(YapBlankCanvasGeometry.contours(in: CGSize(width: CGFloat.nan, height: 4)).isEmpty)
    }

    func testCadenceCountsKeysAndForgetsARunThatIsOver() {
        var cadence = YapTypingCadence()
        XCTAssertEqual(cadence.litTicks(of: 9, at: 0), 0)
        cadence.note(at: 10)
        XCTAssertEqual(cadence.wordsPerMinute(at: 10), 0)
        XCTAssertEqual(cadence.litTicks(of: 9, at: 10), 1)
        for key in 1...30 { cadence.note(at: 10 + Double(key) * 0.2) }
        // Five keys a second is a word a second.
        XCTAssertEqual(cadence.wordsPerMinute(at: 16), 60, accuracy: 0.01)
        XCTAssertEqual(cadence.litTicks(of: 9, at: 16), 7)
        XCTAssertEqual(cadence.wordsPerMinute(at: 18.5), 0)
        XCTAssertEqual(cadence.litTicks(of: 9, at: 18.5), 0)
        cadence.note(at: 30)
        XCTAssertEqual(cadence.litTicks(of: 9, at: 30), 1, "a new run")
        cadence.note(at: .nan)
        cadence.note(at: 5)
        XCTAssertEqual(cadence.litTicks(of: 9, at: 5), 1, "a clock that went back starts again")
        for key in 1...200 { cadence.note(at: 5 + Double(key) * 0.01) }
        XCTAssertEqual(cadence.litTicks(of: 9, at: 7), 9, "never more than there are")
    }

    func testTheClockIsRedrawnOnceAMinute() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let clock = YapBlankCanvasClock(locale: Locale(identifier: "en_GB"), timeZone: zone)
        // 2026-12-22 09:41:20 in Los Angeles.
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-22T17:41:20Z"))
        XCTAssertEqual(clock.timeText(date), "09:41")
        let american = YapBlankCanvasClock(locale: Locale(identifier: "en_US"), timeZone: zone)
        XCTAssertEqual(american.timeText(date), "9:41", "no AM")
        XCTAssertEqual(american.timeText(date.addingTimeInterval(6 * 3_600)), "3:41")
        XCTAssertTrue(clock.dayText(date).contains("22 December"), clock.dayText(date))
        XCTAssertEqual(clock.nextMinute(after: date).timeIntervalSince(date), 40, accuracy: 0.01)
        let whole = date.addingTimeInterval(40)
        XCTAssertEqual(clock.nextMinute(after: whole).timeIntervalSince(whole), 60, accuracy: 0.01)
    }

    func testTheWashIsTodaysCoverAndNoOtherDays() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-22T20:00:00Z"))
        let color = YapVibesRGBColor(r: 0.2, g: 0.4, b: 0.6)
        let palette = YapVibesPalette(dominant: color, secondary: YapVibesRGBColor(r: 1, g: 0, b: 0), accent: color)
        func snapshot(_ day: String, _ palette: YapVibesPalette?) -> YapVibesSnapshot {
            YapVibesSnapshot(
                generatedAt: "", timeZone: "America/Los_Angeles", days: [YapVibesDay(date: day, title: "", palette: palette)]
            )
        }
        XCTAssertEqual(
            YapBlankCanvasWash.colors(from: snapshot("2026-12-22", palette), now: now)?.first,
            YapThemeColor(red: 0.2, green: 0.4, blue: 0.6)
        )
        XCTAssertNil(YapBlankCanvasWash.colors(from: snapshot("2026-12-21", palette), now: now))
        XCTAssertNil(YapBlankCanvasWash.colors(from: snapshot("2026-12-22", nil), now: now))
        XCTAssertNil(YapBlankCanvasWash.colors(from: nil, now: now))
    }
}
