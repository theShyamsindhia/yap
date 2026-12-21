import XCTest
@testable import YapCore

/// The hardware decks: which style is drawn and that it is remembered, the lens dial and
/// the scrub platter's angles, the camera's readouts, video clips as visual moments, and
/// the timeline of a meeting's kept audio.
final class YapHardwareDeckTests: XCTestCase {
    private func makeStore() -> (YapSharedStore, () -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("YapHardwareDeckTests-\(UUID().uuidString)", isDirectory: true)
        let suiteName = "com.yap.tests.decks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let store = YapSharedStore(
            customContainerURL: directory,
            customDefaults: defaults,
            enableDarwinNotifications: false
        )
        return (store, {
            try? FileManager.default.removeItem(at: directory)
            defaults.removePersistentDomain(forName: suiteName)
        })
    }

    // MARK: - Style

    func testMonolithIsTheDefaultStyle() {
        XCTAssertEqual(YapHardwareDeckStyle.default, .monolith)
        XCTAssertEqual(YapSettings().hardwareDeckStyle, .monolith)
        XCTAssertEqual(YapHardwareDeckStyle.allCases, [.monolith, .teComposer, .alabaster])
    }

    func testStyleNames() {
        XCTAssertEqual(YapHardwareDeckStyle.monolith.displayName, "Monolith Disc")
        XCTAssertEqual(YapHardwareDeckStyle.teComposer.displayName, "TE Composer")
        XCTAssertEqual(YapHardwareDeckStyle.alabaster.displayName, "Alabaster")
        for style in YapHardwareDeckStyle.allCases {
            XCTAssertFalse(style.tagline.isEmpty)
        }
    }

    func testANewStoreReadsTheDefaultStyle() {
        let (store, cleanUp) = makeStore()
        defer { cleanUp() }
        XCTAssertEqual(store.hardwareDeckStyle, .monolith)
        XCTAssertEqual(store.loadSettings().hardwareDeckStyle, .monolith)
    }

    func testStyleIsKeptAcrossStores() {
        let (store, cleanUp) = makeStore()
        defer { cleanUp() }
        for style in [YapHardwareDeckStyle.teComposer, .alabaster, .monolith] {
            store.saveHardwareDeckStyle(style)
            XCTAssertEqual(store.hardwareDeckStyle, style)
            // Read again from the same container, as the next launch does.
            let reopened = YapSharedStore(customContainerURL: store.containerURL, enableDarwinNotifications: false)
            XCTAssertEqual(reopened.hardwareDeckStyle, style)
        }
    }

    func testSavingTheStyleLeavesTheOtherSettingsAlone() {
        let (store, cleanUp) = makeStore()
        defer { cleanUp() }
        var settings = store.loadSettings()
        settings.privacyLockEnabled = true
        settings.saveSnapsToPhotos = true
        store.saveSettings(settings)
        store.saveHardwareDeckStyle(.alabaster)
        let loaded = store.loadSettings()
        XCTAssertEqual(loaded.hardwareDeckStyle, .alabaster)
        XCTAssertTrue(loaded.privacyLockEnabled)
        XCTAssertTrue(loaded.saveSnapsToPhotos)
    }

    func testSettingsFromBeforeTheDecksReadAsMonolith() throws {
        let encoded = try JSONEncoder().encode(YapSettings(hardwareDeckStyle: .teComposer))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(object["hardwareDeckStyle"] as? String, "teComposer")
        object.removeValue(forKey: "hardwareDeckStyle")
        object.removeValue(forKey: "keepMeetingAudio")
        let old = try JSONDecoder().decode(YapSettings.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(old.hardwareDeckStyle, .monolith)
        XCTAssertFalse(old.keepMeetingAudio)
    }

    func testAStyleFromANewerBuildReadsAsTheDefaultAndKeepsTheSettings() throws {
        let encoded = try JSONEncoder().encode(YapSettings(privacyLockEnabled: true))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["hardwareDeckStyle"] = "brassValve"
        let loaded = try JSONDecoder().decode(YapSettings.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(loaded.hardwareDeckStyle, .monolith)
        XCTAssertTrue(loaded.privacyLockEnabled)
        XCTAssertEqual(
            try JSONDecoder().decode([YapHardwareDeckStyle].self, from: Data(#"["alabaster","nope"]"#.utf8)),
            [.alabaster, .monolith]
        )
    }

    // MARK: - Angles

    func testAngleIsClockwiseFromTwelve() {
        XCTAssertEqual(YapRotary.angle(x: 50, y: 0, centreX: 50, centreY: 50), 0, accuracy: 0.001)
        XCTAssertEqual(YapRotary.angle(x: 100, y: 50, centreX: 50, centreY: 50), 90, accuracy: 0.001)
        XCTAssertEqual(YapRotary.angle(x: 50, y: 100, centreX: 50, centreY: 50), 180, accuracy: 0.001)
        XCTAssertEqual(YapRotary.angle(x: 0, y: 50, centreX: 50, centreY: 50), 270, accuracy: 0.001)
        XCTAssertEqual(YapRotary.angle(x: 100, y: 0, centreX: 50, centreY: 50), 45, accuracy: 0.001)
        // The centre itself has no direction.
        XCTAssertEqual(YapRotary.angle(x: 50, y: 50, centreX: 50, centreY: 50), 0)
        XCTAssertEqual(YapRotary.distance(x: 53, y: 54, centreX: 50, centreY: 50), 5, accuracy: 0.001)
    }

    func testSignedAngleAndShortestWayRound() {
        XCTAssertEqual(YapRotary.signed(350), -10, accuracy: 0.001)
        XCTAssertEqual(YapRotary.signed(-190), 170, accuracy: 0.001)
        XCTAssertEqual(YapRotary.signed(720 + 30), 30, accuracy: 0.001)
        XCTAssertEqual(YapRotary.delta(from: 350, to: 10), 20, accuracy: 0.001)
        XCTAssertEqual(YapRotary.delta(from: 10, to: 350), -20, accuracy: 0.001)
        XCTAssertEqual(YapRotary.signed(.nan), 0)
    }

    func testADragAddsUpAcrossTwelveOClock() {
        var drag = YapRotaryDrag(startAngle: 300)
        XCTAssertEqual(drag.move(to: 340), 40, accuracy: 0.001)
        XCTAssertEqual(drag.move(to: 20), 80, accuracy: 0.001)
        XCTAssertEqual(drag.move(to: 100), 160, accuracy: 0.001)
        // And back the other way, past where it started.
        XCTAssertEqual(drag.move(to: 350), 50, accuracy: 0.001)
        XCTAssertEqual(drag.move(to: 280), -20, accuracy: 0.001)
        // More than once round.
        var spin = YapRotaryDrag(startAngle: 0)
        for angle in stride(from: 30.0, through: 720.0, by: 30.0) {
            spin.move(to: angle.truncatingRemainder(dividingBy: 360))
        }
        XCTAssertEqual(spin.turned, 720, accuracy: 0.001)
    }

    // MARK: - Lens Dial

    /// The back camera of an iPhone 16 Pro: the ultra-wide, the main lens, and a 5× telephoto.
    private var proSetup: YapCameraZoomSetup {
        YapCameraZoomSetup(hasUltraWide: true, switchOverZoomFactors: [2, 10], minZoom: 1, maxZoom: 189)
    }

    func testTheDialIsEngravedWithThePlannersStops() {
        let dial = YapLensDial(options: proSetup.options)
        XCTAssertEqual(dial.stops.map(\.label), ["0.5×", "1×", "2×", "5×"])
        XCTAssertEqual(dial.stops.map(\.rawZoom), [1, 2, 4, 10])
        XCTAssertEqual(dial.stops.map(\.angle), [-57, -19, 19, 57])
        XCTAssertEqual(dial.range, -57...57)
    }

    func testDialsWithFewerAndMoreStops() {
        XCTAssertEqual(YapLensDial.angles(count: 0), [])
        XCTAssertEqual(YapLensDial.angles(count: 1), [0])
        XCTAssertEqual(YapLensDial.angles(count: 2), [-19, 19])
        XCTAssertEqual(YapLensDial.angles(count: 3), [-38, 0, 38])
        // Six stops would run off the upper half at the standard spacing: they close up.
        let six = YapLensDial.angles(count: 6)
        XCTAssertEqual(six.first!, -YapLensDial.maximumReach, accuracy: 0.001)
        XCTAssertEqual(six.last!, YapLensDial.maximumReach, accuracy: 0.001)

        // A camera with a single lens: 1× and its 2× crop.
        let single = YapCameraZoomSetup(hasUltraWide: false, switchOverZoomFactors: [], minZoom: 1, maxZoom: 16)
        XCTAssertEqual(YapLensDial(options: single.options).stops.map(\.label), ["1×", "2×"])
        // The front camera has no picker, and so no dial.
        XCTAssertTrue(YapLensDial(options: YapCameraZoomSetup.none.options).isEmpty)
        XCTAssertEqual(YapLensDial(options: []).angle(forRawZoom: 3), 0)
        XCTAssertEqual(YapLensDial(options: []).rawZoom(forAngle: 30), 1)
    }

    func testEachStopsAngleAndZoomAgree() {
        let dial = YapLensDial(options: proSetup.options)
        for stop in dial.stops {
            XCTAssertEqual(dial.angle(forRawZoom: stop.rawZoom), stop.angle, accuracy: 0.0001)
            XCTAssertEqual(dial.rawZoom(forAngle: stop.angle), stop.rawZoom, accuracy: 0.0001)
        }
    }

    func testBetweenStopsTheDialIsEvenToTheEye() {
        let dial = YapLensDial(options: proSetup.options)
        // Halfway round from 1× to 2× is 1.4×: the square root of two times the main lens.
        XCTAssertEqual(dial.rawZoom(forAngle: 0), 2 * 2.0.squareRoot(), accuracy: 0.0001)
        XCTAssertEqual(dial.angle(forRawZoom: 2 * 2.0.squareRoot()), 0, accuracy: 0.0001)
        // An angle and the zoom it stands for give each other back all the way round.
        for angle in stride(from: -57.0, through: 57.0, by: 3.5) {
            XCTAssertEqual(dial.angle(forRawZoom: dial.rawZoom(forAngle: angle)), angle, accuracy: 0.0001)
        }
        // It only ever goes up.
        let zooms = stride(from: -57.0, through: 57.0, by: 1).map(dial.rawZoom(forAngle:))
        XCTAssertEqual(zooms, zooms.sorted())
    }

    func testTheDialStopsAtItsEnds() {
        let dial = YapLensDial(options: proSetup.options)
        XCTAssertEqual(dial.rawZoom(forAngle: -120), 1)
        XCTAssertEqual(dial.rawZoom(forAngle: 120), 10)
        XCTAssertEqual(dial.rawZoom(forAngle: .nan), 1)
        // A pinch past the last lens leaves the index on it.
        XCTAssertEqual(dial.angle(forRawZoom: 20), 57)
        XCTAssertEqual(dial.angle(forRawZoom: 0.2), -57)
        XCTAssertEqual(dial.angle(forRawZoom: .nan), -57)
        XCTAssertEqual(dial.clamped(90), 57)
    }

    func testAnIndexLetGoNearAStopSettlesOnIt() {
        let dial = YapLensDial(options: proSetup.options)
        XCTAssertEqual(dial.settled(-16), -19)
        XCTAssertEqual(dial.settled(22.5), 19)
        // Between two stops it stays where it was left.
        XCTAssertEqual(dial.settled(0), 0)
        XCTAssertEqual(dial.settled(90), 57)
        XCTAssertEqual(dial.stop(near: -50, tolerance: 12)?.label, "0.5×")
        XCTAssertNil(dial.stop(near: 0, tolerance: 12))
    }

    func testTheDialClicksAsItPassesAStop() {
        let dial = YapLensDial(options: proSetup.options)
        XCTAssertEqual(dial.detent(from: -25, to: -15)?.label, "1×")
        XCTAssertEqual(dial.detent(from: -15, to: -25)?.label, "1×")
        // Arriving on a stop is a click; leaving it is not, and neither is standing still.
        XCTAssertEqual(dial.detent(from: 10, to: 19)?.label, "2×")
        XCTAssertNil(dial.detent(from: 19, to: 25))
        XCTAssertNil(dial.detent(from: 19, to: 19))
        XCTAssertNil(dial.detent(from: -10, to: 10))
        // A fast turn over several stops clicks once, for the one it ends up nearest.
        XCTAssertEqual(dial.detent(from: -57, to: 30)?.label, "2×")
    }

    // MARK: - Readouts

    func testFocalLengthOfEachLens() {
        XCTAssertEqual(YapCameraReadout.focalLength(forDisplayFactor: 0.5), "13MM")
        XCTAssertEqual(YapCameraReadout.focalLength(forDisplayFactor: 1), "24MM")
        XCTAssertEqual(YapCameraReadout.focalLength(forDisplayFactor: 2), "48MM")
        XCTAssertEqual(YapCameraReadout.focalLength(forDisplayFactor: 3), "77MM")
        XCTAssertEqual(YapCameraReadout.focalLength(forDisplayFactor: 5), "120MM")
        // Between lenses it follows the zoom.
        XCTAssertEqual(YapCameraReadout.focalLength(forDisplayFactor: 1.5), "36MM")
        XCTAssertEqual(YapCameraReadout.focalLength(forDisplayFactor: 10), "240MM")
        XCTAssertEqual(YapCameraReadout.focalLength(forDisplayFactor: 0), "24MM")
        XCTAssertEqual(YapCameraReadout.focalLength(forDisplayFactor: .nan), "24MM")
    }

    func testFocalLengthFollowsThePlannersStops() {
        let setup = proSetup
        let lengths = setup.options.map { YapCameraReadout.focalLength(forDisplayFactor: $0.displayFactor) }
        XCTAssertEqual(lengths, ["13MM", "24MM", "48MM", "120MM"])
    }

    func testTheReadoutNamesTheLensAndWhatIsRecorded() {
        XCTAssertEqual(
            YapCameraReadout.line(displayFactor: 1, isVideo: true, videoQuality: .uhd4K, photoFormat: "HEIF"),
            "24MM · 4K"
        )
        XCTAssertEqual(
            YapCameraReadout.line(displayFactor: 5, isVideo: false, videoQuality: .uhd4K, photoFormat: "HEIF"),
            "120MM · HEIF"
        )
        XCTAssertEqual(
            YapCameraReadout.line(displayFactor: 0.5, isVideo: true, videoQuality: .hd1080, photoFormat: "JPEG"),
            "13MM · HD"
        )
        XCTAssertEqual(
            YapCameraReadout.line(displayFactor: nil, isVideo: false, videoQuality: .hd1080, photoFormat: "JPEG"),
            "FRONT · JPEG"
        )
        XCTAssertEqual(YapCameraReadout.VideoQuality(shortSide: 2_160), .uhd4K)
        XCTAssertEqual(YapCameraReadout.VideoQuality(shortSide: 1_080), .hd1080)
        XCTAssertEqual(YapCameraReadout.VideoQuality(shortSide: 720), .hd720)
    }

    func testCounterAndClock() {
        XCTAssertEqual(YapCameraReadout.counter(0), "N° 000")
        XCTAssertEqual(YapCameraReadout.counter(1), "N° 001")
        XCTAssertEqual(YapCameraReadout.counter(12), "N° 012")
        XCTAssertEqual(YapCameraReadout.counter(4_000), "N° 999")
        XCTAssertEqual(YapCameraReadout.counter(-3), "N° 000")
        XCTAssertEqual(YapCameraReadout.clock(0), "0:00")
        XCTAssertEqual(YapCameraReadout.clock(14.9), "0:14")
        XCTAssertEqual(YapCameraReadout.clock(725), "12:05")
        XCTAssertEqual(YapCameraReadout.clock(-4), "0:00")
        XCTAssertEqual(YapCameraReadout.clock(.infinity), "0:00")
    }

    // MARK: - Scrub Platter

    func testOnceRoundThePlatterIsTheWholeRecording() {
        XCTAssertEqual(YapPlaybackScrub.angle(forTime: 0, duration: 2_300), 0)
        XCTAssertEqual(YapPlaybackScrub.angle(forTime: 767, duration: 2_300), 120.05, accuracy: 0.01)
        XCTAssertEqual(YapPlaybackScrub.angle(forTime: 2_300, duration: 2_300), 360)
        XCTAssertEqual(YapPlaybackScrub.angle(forTime: 9_000, duration: 2_300), 360)
        XCTAssertEqual(YapPlaybackScrub.angle(forTime: -5, duration: 2_300), 0)
        XCTAssertEqual(YapPlaybackScrub.time(forAngle: 90, duration: 2_300), 575, accuracy: 0.001)
        XCTAssertEqual(YapPlaybackScrub.time(forAngle: 400, duration: 2_300), 2_300)
        XCTAssertEqual(YapPlaybackScrub.time(forAngle: -10, duration: 2_300), 0)
        // A recording with no length has nowhere to seek to.
        XCTAssertEqual(YapPlaybackScrub.angle(forTime: 10, duration: 0), 0)
        XCTAssertEqual(YapPlaybackScrub.time(forAngle: 180, duration: 0), 0)
        XCTAssertEqual(YapPlaybackScrub.time(forAngle: .nan, duration: 60), 0)
    }

    func testAnAngleAndItsTimeGiveEachOtherBack() {
        for seconds in stride(from: 0.0, through: 2_300, by: 115) {
            let angle = YapPlaybackScrub.angle(forTime: seconds, duration: 2_300)
            XCTAssertEqual(YapPlaybackScrub.time(forAngle: angle, duration: 2_300), seconds, accuracy: 0.0001)
        }
    }

    func testDraggingThePlayheadStopsAtEitherEnd() {
        XCTAssertEqual(YapPlaybackScrub.angle(startAngle: 120, turned: 30), 150)
        XCTAssertEqual(YapPlaybackScrub.angle(startAngle: 120, turned: -200), 0)
        // Dragged on past the end, it stays at the end and does not start again.
        XCTAssertEqual(YapPlaybackScrub.angle(startAngle: 300, turned: 90), 360)
        XCTAssertEqual(YapPlaybackScrub.angle(startAngle: 300, turned: 500), 360)

        // A finger that goes from eleven o'clock over twelve to one o'clock.
        var drag = YapRotaryDrag(startAngle: 330)
        let start = YapPlaybackScrub.angle(forTime: 2_200, duration: 2_300)
        drag.move(to: 0)
        drag.move(to: 30)
        XCTAssertEqual(YapPlaybackScrub.angle(startAngle: start, turned: drag.turned), 360)
    }

    func testTheTurnUnderThePlayhead() {
        let starts = [0.0, 12.5, 40, 71]
        XCTAssertNil(YapPlaybackScrub.activeIndex(at: -1, starts: starts))
        XCTAssertEqual(YapPlaybackScrub.activeIndex(at: 0, starts: starts), 0)
        XCTAssertEqual(YapPlaybackScrub.activeIndex(at: 12.4, starts: starts), 0)
        XCTAssertEqual(YapPlaybackScrub.activeIndex(at: 12.5, starts: starts), 1)
        XCTAssertEqual(YapPlaybackScrub.activeIndex(at: 500, starts: starts), 3)
        XCTAssertNil(YapPlaybackScrub.activeIndex(at: 5, starts: []))
        // Two turns that began together: the later one in the transcript.
        XCTAssertEqual(YapPlaybackScrub.activeIndex(at: 13, starts: [0, 12.5, 12.5]), 2)
    }

    func testPinsThatWouldOverlapAreMovedApart() {
        let placed = YapPlaybackScrub.pinAngles([100, 102, 104, 250], minimumSeparation: 18)
        XCTAssertEqual(placed.count, 4)
        XCTAssertEqual(placed[0], 100)
        XCTAssertEqual(placed[1], 118)
        XCTAssertEqual(placed[2], 136)
        XCTAssertEqual(placed[3], 250)
        // They come back in the order they went in, whatever order that was.
        let shuffled = YapPlaybackScrub.pinAngles([250, 104, 100, 102], minimumSeparation: 18)
        XCTAssertEqual(shuffled, [250, 136, 100, 118])
        // Nothing to move.
        XCTAssertEqual(YapPlaybackScrub.pinAngles([10, 200], minimumSeparation: 18), [10, 200])
        XCTAssertEqual(YapPlaybackScrub.pinAngles([], minimumSeparation: 18), [])
        XCTAssertEqual(YapPlaybackScrub.pinAngles([400], minimumSeparation: 18), [360])
    }

    func testPinsAtTheEndOfTheRecordingStayInsideIt() {
        let placed = YapPlaybackScrub.pinAngles([350, 355, 358], minimumSeparation: 18)
        XCTAssertEqual(placed.last!, 351, accuracy: 0.001)
        XCTAssertEqual(placed[1], 333, accuracy: 0.001)
        XCTAssertEqual(placed[0], 315, accuracy: 0.001)
        // More pins than fit at that spacing are spread, in order, and none leaves the platter.
        let many = YapPlaybackScrub.pinAngles(Array(repeating: 180.0, count: 30), minimumSeparation: 18)
        XCTAssertEqual(many, many.sorted())
        XCTAssertTrue(many.allSatisfy { $0 >= 0 && $0 <= 360 })
        XCTAssertGreaterThan(many[1] - many[0], 5)
    }

    func testAConversationLaidOutAlongItsLength() {
        let timeline = YapPlaybackTimeline(
            duration: 100,
            turns: [(offset: 0, words: 26), (offset: 5, words: 13), (offset: 60, words: 2)],
            others: [30]
        )
        XCTAssertEqual(timeline.span, 100)
        XCTAssertEqual(timeline.starts, [0, 5, 60])
        // The first turn would take ten seconds to say, and the second began after five.
        XCTAssertEqual(timeline.turns[0].end, 5, accuracy: 0.001)
        XCTAssertEqual(timeline.turns[1].end, 10.5, accuracy: 0.001)
        XCTAssertEqual(timeline.activeIndex(at: 7), 1)
        XCTAssertEqual(timeline.activeIndex(at: 59), 1)
        XCTAssertEqual(timeline.activeIndex(at: 60), 2)

        let density = timeline.density(buckets: 10)
        XCTAssertEqual(density.count, 10)
        XCTAssertEqual(density[0], 1, accuracy: 0.001)
        XCTAssertGreaterThan(density[6], 0)
        XCTAssertEqual(density[3], 0)
        XCTAssertTrue(density.allSatisfy { $0 >= 0 && $0 <= 1 })
        XCTAssertEqual(timeline.density(buckets: 0), [])
    }

    func testAConversationIsNeverShorterThanWhatIsInIt() {
        // Saved as five seconds long, with a photo taken after ninety.
        let late = YapPlaybackTimeline(duration: 5, turns: [(offset: 2, words: 4)], others: [90, .nan])
        XCTAssertEqual(late.span, 90)
        // And with a turn that takes longer to say than the conversation is said to last.
        let long = YapPlaybackTimeline(duration: 1, turns: [(offset: 0, words: 52)])
        XCTAssertEqual(long.span, 20.5, accuracy: 0.001)
        // Nothing in it at all.
        let empty = YapPlaybackTimeline(duration: 0, turns: [])
        XCTAssertEqual(empty.span, 0)
        XCTAssertNil(empty.activeIndex(at: 3))
        XCTAssertEqual(empty.density(buckets: 4), [0, 0, 0, 0])
        XCTAssertEqual(YapPlaybackTimeline(duration: .nan, turns: [(offset: .nan, words: 0)]).starts, [0])
    }

    // MARK: - Levels

    func testLevelHistoryKeepsTheNewest() {
        var history = YapDeckLevelHistory(capacity: 4)
        XCTAssertEqual(history.bars(3), [0, 0, 0])
        for level in [0.1, 0.2, 0.3, 0.4, 0.5, 7, -2, .nan] {
            history.push(level)
        }
        XCTAssertEqual(history.levels, [0.5, 1, 0, 0])
        XCTAssertEqual(history.bars(2), [0, 0])
        XCTAssertEqual(history.bars(6), [0, 0, 0.5, 1, 0, 0])
        XCTAssertEqual(history.bars(0), [])
        history.reset()
        XCTAssertTrue(history.levels.isEmpty)
    }

    func testTheHourRingLightsWhereSomethingWasHeard() {
        var ring = YapDeckHourRing(lamps: 60)
        let topOfHour = Date(timeIntervalSince1970: 3_600 * 480_000)
        ring.record(level: 0.6, at: topOfHour.addingTimeInterval(30))
        ring.record(level: 0.9, at: topOfHour.addingTimeInterval(45))
        ring.record(level: 0.4, at: topOfHour.addingTimeInterval(30 * 60))
        XCTAssertEqual(ring.buckets[0], 0.9)
        XCTAssertEqual(ring.buckets[30], 0.4)
        XCTAssertEqual(ring.buckets.filter { $0 > 0 }.count, 2)
        XCTAssertEqual(YapDeckHourRing.sweep(at: topOfHour.addingTimeInterval(30 * 60)), 180, accuracy: 0.001)
        XCTAssertEqual(YapDeckHourRing.sweep(at: topOfHour), 0, accuracy: 0.001)
        // The next hour starts with every lamp out.
        ring.record(level: 0.5, at: topOfHour.addingTimeInterval(3_600 + 5))
        XCTAssertEqual(ring.buckets.filter { $0 > 0 }.count, 1)
        XCTAssertEqual(ring.buckets[0], 0.5)
    }

    // MARK: - Video Moments

    private let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0xFF, 0xD9])

    /// A file standing in for a recorded movie, where the camera leaves it.
    private func makeMovie(bytes: Int = 4_096) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("yap-clip-\(UUID().uuidString).mov")
        try Data(repeating: 7, count: bytes).write(to: url)
        return url
    }

    private func clip(
        id: UUID = UUID(),
        at date: Date = Date(),
        kind: YapVisualMomentKind = .whiteboard,
        meeting: UUID? = nil,
        seconds: Double = 14.2,
        bytes: Int = 4_096
    ) -> YapVisualMoment {
        YapVisualMoment(
            id: id,
            capturedAt: date,
            kind: kind,
            meetingId: meeting,
            video: YapVisualVideo(
                filename: YapVisualVideo.filename(for: id),
                durationSeconds: seconds,
                pixelWidth: 3_840,
                pixelHeight: 2_160,
                hasAudio: false,
                byteCount: bytes
            )
        )
    }

    func testAClipIsAVisualMomentWithAVideo() {
        let photo = YapVisualMoment(kind: .whiteboard)
        XCTAssertFalse(photo.isVideo)
        XCTAssertTrue(photo.goesToMac)
        XCTAssertEqual(photo.displayLabel, "Whiteboard")
        XCTAssertEqual(photo.filenames, [photo.imageFilename])

        let moment = clip()
        XCTAssertTrue(moment.isVideo)
        XCTAssertFalse(moment.goesToMac)
        XCTAssertEqual(moment.displayLabel, "Whiteboard Clip")
        XCTAssertEqual(clip(kind: .ambientPhoto).displayLabel, "Clip")
        XCTAssertEqual(moment.video?.durationLabel, "0:14")
        XCTAssertEqual(moment.filenames, [moment.imageFilename, YapVisualVideo.filename(for: moment.id)])
        XCTAssertTrue(YapVisualVideo.isValidFilename(YapVisualVideo.filename(for: moment.id)))
        XCTAssertFalse(YapVisualVideo.isValidFilename("../\(moment.id.uuidString.lowercased()).mov"))
        XCTAssertFalse(YapVisualVideo.isValidFilename(moment.imageFilename))
        XCTAssertFalse(YapVisualVideo.isValidFilename("clip.mov"))
    }

    func testAClipIsReadBackAsItWasSaved() throws {
        let (store, cleanUp) = makeStore()
        defer { cleanUp() }
        let meeting = UUID()
        let moment = clip(meeting: meeting)
        let movie = try makeMovie()
        XCTAssertTrue(store.addVisualMoment(moment, posterJPEG: jpeg, movieAt: movie))

        // The movie was moved into the photos' directory, beside its poster.
        XCTAssertFalse(FileManager.default.fileExists(atPath: movie.path))
        let stored = try XCTUnwrap(store.visualMomentVideoURL(for: moment))
        XCTAssertEqual(stored.deletingLastPathComponent().lastPathComponent, YapSharedStore.visualMomentsDirectoryName)
        XCTAssertEqual(try Data(contentsOf: stored).count, 4_096)
        XCTAssertEqual(store.visualMomentImageData(for: moment), jpeg)

        let reopened = YapSharedStore(customContainerURL: store.containerURL, enableDarwinNotifications: false)
        let loaded = try XCTUnwrap(reopened.loadVisualMoments().first)
        XCTAssertEqual(loaded, moment)
        XCTAssertEqual(loaded.video?.durationSeconds, 14.2)
        XCTAssertEqual(loaded.video?.pixelWidth, 3_840)
        XCTAssertEqual(loaded.meetingId, meeting)
        XCTAssertEqual(loaded.kind, .whiteboard)
    }

    func testUndoingAClipRemovesItsMovieAndItsPoster() throws {
        let (store, cleanUp) = makeStore()
        defer { cleanUp() }
        let photo = YapVisualMoment(capturedAt: Date().addingTimeInterval(-60), kind: .slide)
        XCTAssertTrue(store.addVisualMoment(photo, jpegData: jpeg))
        let moment = clip()
        XCTAssertTrue(store.addVisualMoment(moment, posterJPEG: jpeg, movieAt: try makeMovie()))
        let movie = try XCTUnwrap(store.visualMomentVideoURL(for: moment))
        let poster = try XCTUnwrap(store.visualMomentImageURL(for: moment))
        XCTAssertTrue(FileManager.default.fileExists(atPath: movie.path))

        // Undo in the camera, and Delete anywhere, end here.
        store.deleteVisualMoment(id: moment.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: movie.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: poster.path))
        // The photo beside it is untouched.
        XCTAssertEqual(store.loadVisualMoments().map(\.id), [photo.id])
        XCTAssertNotNil(store.visualMomentImageData(for: photo))
    }

    func testAClipThatCannotBeSavedLeavesNothingBehind() throws {
        let (store, cleanUp) = makeStore()
        defer { cleanUp() }
        // No poster: the clip is not kept, and neither is its movie.
        let moment = clip()
        let movie = try makeMovie()
        XCTAssertFalse(store.addVisualMoment(moment, posterJPEG: Data(), movieAt: movie))
        XCTAssertFalse(FileManager.default.fileExists(atPath: movie.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(store.visualMomentVideoURL(for: moment)).path))
        XCTAssertTrue(store.loadVisualMoments().isEmpty)

        // A moment that is not a clip is not saved as one.
        let other = try makeMovie()
        XCTAssertFalse(store.addVisualMoment(YapVisualMoment(kind: .slide), posterJPEG: jpeg, movieAt: other))
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.path))
        XCTAssertTrue(store.loadVisualMoments().isEmpty)
    }

    func testAClipNeverGoesToTheMacAndPhotosStillDo() throws {
        let (store, cleanUp) = makeStore()
        defer { cleanUp() }
        let photo = YapVisualMoment(capturedAt: Date().addingTimeInterval(-30), kind: .whiteboard)
        XCTAssertTrue(store.addVisualMoment(photo, jpegData: jpeg))
        let moment = clip()
        XCTAssertTrue(store.addVisualMoment(moment, posterJPEG: jpeg, movieAt: try makeMovie()))

        XCTAssertEqual(store.loadVisualMoments().map(\.id), [photo.id, moment.id])
        XCTAssertEqual(store.pendingVisualMoments().map(\.id), [photo.id])
        // Nothing was sent, so nothing has to be taken back when it is deleted.
        XCTAssertFalse(YapVisualMediaRemoval.macMayHave(moment, wasSent: false))
    }

    func testClearingTheTimelineRemovesClipsToo() throws {
        let (store, cleanUp) = makeStore()
        defer { cleanUp() }
        let moment = clip()
        XCTAssertTrue(store.addVisualMoment(moment, posterJPEG: jpeg, movieAt: try makeMovie()))
        let movie = try XCTUnwrap(store.visualMomentVideoURL(for: moment))
        store.clearVisualMoments()
        XCTAssertFalse(FileManager.default.fileExists(atPath: movie.path))
        XCTAssertTrue(store.loadVisualMoments().isEmpty)
    }

    func testPruningPhotosKeepsAClipsMovie() throws {
        let (store, cleanUp) = makeStore()
        defer { cleanUp() }
        let moment = clip(at: Date().addingTimeInterval(-120))
        XCTAssertTrue(store.addVisualMoment(moment, posterJPEG: jpeg, movieAt: try makeMovie(bytes: 500_000)))
        let movie = try XCTUnwrap(store.visualMomentVideoURL(for: moment))
        // Every photo saved afterwards prunes the directory. The movie is not a stray file.
        for offset in 0..<3 {
            let photo = YapVisualMoment(capturedAt: Date().addingTimeInterval(Double(offset)), kind: .slide)
            XCTAssertTrue(store.addVisualMoment(photo, jpegData: jpeg))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: movie.path))
        XCTAssertEqual(store.loadVisualMoments().count, 4)
        // Nor does a movie count against the room photos have: half a megabyte of clip
        // does not push a photo out of a budget of a kilobyte.
        XCTAssertEqual(store.pruneVisualMoments(maxBytes: 1_024), [])
        XCTAssertEqual(store.loadVisualMoments().count, 4)
    }

    func testTheOldestClipsGoWhenThereAreTooMany() throws {
        let (store, cleanUp) = makeStore()
        defer { cleanUp() }
        var clips: [YapVisualMoment] = []
        for index in 0..<4 {
            let moment = clip(at: Date().addingTimeInterval(Double(index) * 10 - 100), bytes: 2_000)
            XCTAssertTrue(store.addVisualMoment(moment, posterJPEG: jpeg, movieAt: try makeMovie(bytes: 2_000)))
            clips.append(moment)
        }
        let photo = YapVisualMoment(capturedAt: Date().addingTimeInterval(-500), kind: .slide)
        XCTAssertTrue(store.addVisualMoment(photo, jpegData: jpeg))

        // Room for two clips: the two oldest go, movie and poster, and the photo stays
        // although it is older than all of them.
        let removed = store.pruneVisualMoments(maxVideoCount: 2)
        XCTAssertEqual(Set(removed), Set(clips.prefix(2).map(\.id)))
        for gone in clips.prefix(2) {
            XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(store.visualMomentVideoURL(for: gone)).path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(store.visualMomentImageURL(for: gone)).path))
        }
        for kept in clips.suffix(2) {
            XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(store.visualMomentVideoURL(for: kept)).path))
        }
        XCTAssertEqual(Set(store.loadVisualMoments().map(\.id)), Set(clips.suffix(2).map(\.id) + [photo.id]))

        // And by size: 2,000 bytes each, room for 3,000.
        XCTAssertEqual(store.pruneVisualMoments(maxVideoBytes: 3_000), [clips[2].id])
    }

    func testARecordFromBeforeClipsIsAPhoto() throws {
        let photo = YapVisualMoment(kind: .slide, caption: "Roadmap")
        let data = try JSONEncoder().encode(photo)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("video"))
        XCTAssertEqual(try JSONDecoder().decode(YapVisualMoment.self, from: data), photo)

        // A clip's record that names a file that is not a clip's is read as its poster.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(clip())) as? [String: Any])
        var video = try XCTUnwrap(object["video"] as? [String: Any])
        video["filename"] = "../../secrets.mov"
        object["video"] = video
        let loaded = try JSONDecoder().decode(YapVisualMoment.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(loaded.video)
        XCTAssertFalse(loaded.isVideo)

        // And one with only its file name keeps the clip.
        object["video"] = ["filename": YapVisualVideo.filename(for: UUID())]
        let bare = try JSONDecoder().decode(YapVisualMoment.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(bare.video?.durationSeconds, 0)
        XCTAssertTrue(bare.isVideo)
    }

    // MARK: - A Clip's Sound

    func testAClipTakesNoMicrophoneWhileYapIsRecording() {
        // Ambient Listening or a meeting has the microphone: the clip is the picture alone.
        XCTAssertEqual(
            YapClipAudio.track(isMicrophoneInUse: true, isMicrophoneAuthorized: true),
            .pictureOnly(.recorderHasMicrophone)
        )
        XCTAssertEqual(
            YapClipAudio.track(isMicrophoneInUse: true, isMicrophoneAuthorized: false),
            .pictureOnly(.recorderHasMicrophone)
        )
        XCTAssertEqual(
            YapClipAudio.track(isMicrophoneInUse: false, isMicrophoneAuthorized: false),
            .pictureOnly(.microphoneDenied)
        )
        XCTAssertEqual(YapClipAudio.track(isMicrophoneInUse: false, isMicrophoneAuthorized: true), .sound)
        XCTAssertNil(YapClipAudio.notice(for: .sound))
        XCTAssertNotNil(YapClipAudio.notice(for: .pictureOnly(.recorderHasMicrophone)))
        XCTAssertNotNil(YapClipAudio.notice(for: .pictureOnly(.microphoneDenied)))
    }

    func testTheCameraOnlyGivesBackAnAudioSessionItSwitchedOn() {
        XCTAssertTrue(YapClipAudio.releasesAudioSession(activatedByClip: true, isMicrophoneInUse: false))
        // A meeting started while the clip was running has the session now.
        XCTAssertFalse(YapClipAudio.releasesAudioSession(activatedByClip: true, isMicrophoneInUse: true))
        // A clip without sound never touched it.
        XCTAssertFalse(YapClipAudio.releasesAudioSession(activatedByClip: false, isMicrophoneInUse: false))
        XCTAssertFalse(YapClipAudio.releasesAudioSession(activatedByClip: false, isMicrophoneInUse: true))
    }

    func testCaptureMedia() {
        XCTAssertEqual(YapCaptureMedia.allCases.map(\.title), ["Photo", "Video"])
        XCTAssertGreaterThan(YapClipAudio.maximumSeconds, YapClipAudio.minimumSeconds)
    }

    // MARK: - A Meeting's Audio

    func testAudioRecordedWithoutABreakIsOneStretch() {
        var timeline = YapMeetingAudioTimeline()
        XCTAssertTrue(timeline.isEmpty)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for buffer in 1...50 {
            timeline.append(seconds: 0.1, endingAt: start.addingTimeInterval(Double(buffer) * 0.1))
        }
        XCTAssertEqual(timeline.segments.count, 1)
        XCTAssertEqual(timeline.duration, 5, accuracy: 0.0001)
        XCTAssertEqual(timeline.audioTime(for: start.addingTimeInterval(2)), 2, accuracy: 0.0001)
        XCTAssertEqual(timeline.audioTime(for: start.addingTimeInterval(-9)), 0)
        XCTAssertEqual(timeline.audioTime(for: start.addingTimeInterval(90)), 5, accuracy: 0.0001)
    }

    func testAPausedMeetingHasNoGapInItsAudio() throws {
        var timeline = YapMeetingAudioTimeline()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        // A minute recorded, five minutes paused, another half a minute.
        timeline.append(seconds: 60, endingAt: start.addingTimeInterval(60))
        timeline.append(seconds: 30, endingAt: start.addingTimeInterval(390))
        XCTAssertEqual(timeline.segments.count, 2)
        XCTAssertEqual(timeline.duration, 90, accuracy: 0.0001)
        // Something said twenty seconds after the pause is at 1:20 of the audio.
        XCTAssertEqual(timeline.audioTime(for: start.addingTimeInterval(380)), 80, accuracy: 0.0001)
        // A photo taken during the pause sits where the audio picks up again.
        XCTAssertEqual(timeline.audioTime(for: start.addingTimeInterval(200)), 60, accuracy: 0.0001)
        // And back: 1:20 of the audio was recorded twenty seconds after the pause.
        XCTAssertEqual(try XCTUnwrap(timeline.date(forAudioTime: 80)), start.addingTimeInterval(380))
        XCTAssertEqual(try XCTUnwrap(timeline.date(forAudioTime: 30)), start.addingTimeInterval(30))
        XCTAssertEqual(try XCTUnwrap(timeline.date(forAudioTime: 900)), start.addingTimeInterval(390))
        XCTAssertNil(YapMeetingAudioTimeline().date(forAudioTime: 3))

        let data = try JSONEncoder().encode(timeline)
        XCTAssertEqual(try JSONDecoder().decode(YapMeetingAudioTimeline.self, from: data), timeline)
        // Nothing of nothing.
        timeline.append(seconds: 0, endingAt: start.addingTimeInterval(999))
        timeline.append(seconds: .nan, endingAt: start.addingTimeInterval(999))
        XCTAssertEqual(timeline.segments.count, 2)
    }

    func testAudioFilesAreNamedAfterTheirMeeting() {
        let meeting = UUID()
        XCTAssertEqual(YapMeetingAudioFiles.meeting(ofFilename: YapMeetingAudioFiles.audioFilename(for: meeting)), meeting)
        XCTAssertEqual(YapMeetingAudioFiles.meeting(ofFilename: YapMeetingAudioFiles.timelineFilename(for: meeting)), meeting)
        XCTAssertNil(YapMeetingAudioFiles.meeting(ofFilename: "notes.m4a"))
        XCTAssertNil(YapMeetingAudioFiles.meeting(ofFilename: "\(meeting.uuidString).mov"))
        XCTAssertNil(YapMeetingAudioFiles.meeting(ofFilename: ".DS_Store"))
    }

    func testAudioOfDeletedMeetingsGoesAndThenTheOldest() {
        let now = Date()
        let old = UUID(), middle = UUID(), new = UUID(), deleted = UUID()
        let stored = [
            YapMeetingAudioFiles.Stored(meeting: old, bytes: 400, modified: now.addingTimeInterval(-3_000)),
            YapMeetingAudioFiles.Stored(meeting: middle, bytes: 400, modified: now.addingTimeInterval(-2_000)),
            YapMeetingAudioFiles.Stored(meeting: new, bytes: 400, modified: now.addingTimeInterval(-1_000)),
            YapMeetingAudioFiles.Stored(meeting: deleted, bytes: 400, modified: now)
        ]
        let all: Set<UUID> = [old, middle, new]
        // Room for everything: only the audio of the meeting that is gone goes.
        XCTAssertEqual(
            YapMeetingAudioFiles.evictions(stored: stored, meetings: all, recording: nil, budget: 10_000),
            [deleted]
        )
        // Room for two: the oldest goes as well.
        XCTAssertEqual(
            YapMeetingAudioFiles.evictions(stored: stored, meetings: all, recording: nil, budget: 800),
            [deleted, old]
        )
        // The meeting being recorded is never the one that goes, however old its file.
        XCTAssertEqual(
            YapMeetingAudioFiles.evictions(stored: stored, meetings: all, recording: old, budget: 800),
            [deleted, middle]
        )
        // Nor is it taken for a deleted one before it has been saved as a meeting.
        XCTAssertEqual(
            YapMeetingAudioFiles.evictions(stored: stored, meetings: [], recording: deleted, budget: 10_000),
            [old, middle, new]
        )
    }

    func testMeetingAudioIsKeptOnlyOnceItIsSwitchedOn() throws {
        XCTAssertFalse(YapSettings().keepMeetingAudio)
        let on = try JSONDecoder().decode(
            YapSettings.self, from: JSONEncoder().encode(YapSettings(keepMeetingAudio: true))
        )
        XCTAssertTrue(on.keepMeetingAudio)
    }
}
