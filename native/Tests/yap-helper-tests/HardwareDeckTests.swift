import SwiftUI
import UniformTypeIdentifiers
import XCTest

@testable import yap_helper

// MARK: - Style

final class HardwareDeckStyleTests: XCTestCase {
    private func scratchDefaults() throws -> UserDefaults {
        let suite = "yap-hw-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testMonolithIsTheDefault() throws {
        XCTAssertEqual(HardwareDeckStyle.default, .monolith)
        XCTAssertEqual(HardwareDeckStyle.current(in: try scratchDefaults()), .monolith)
        XCTAssertEqual(HardwareDeckStyle.storageKey, "yap.hardwareDeckStyle")
        XCTAssertEqual(HardwareDeckStyle.allCases.map(\.title), ["Monolith Disc", "TE Composer", "Alabaster"])
    }

    func testEveryStyleIsKeptAndReadBack() throws {
        let defaults = try scratchDefaults()
        for style in HardwareDeckStyle.allCases {
            HardwareDeckStyle.store(style, in: defaults)
            XCTAssertEqual(HardwareDeckStyle.current(in: defaults), style)
        }
    }

    func testAnUnknownStoredValueIsTheDefault() throws {
        let defaults = try scratchDefaults()
        defaults.set("walnut", forKey: HardwareDeckStyle.storageKey)
        XCTAssertEqual(HardwareDeckStyle.current(in: defaults), .monolith)
        XCTAssertEqual(HardwareDeckStyle.resolve(nil), .monolith)
        XCTAssertEqual(HardwareDeckStyle.resolve(""), .monolith)
    }

    func testStylesRoundTripThroughCodable() throws {
        let data = try JSONEncoder().encode(HardwareDeckStyle.allCases)
        XCTAssertEqual(try JSONDecoder().decode([HardwareDeckStyle].self, from: data), HardwareDeckStyle.allCases)
        XCTAssertEqual(String(data: data, encoding: .utf8), #"["monolith","teComposer","alabaster"]"#)
    }

    func testEachStyleHasItsOwnThemeInLightAndDark() {
        for style in HardwareDeckStyle.allCases {
            let dark = DeckTheme.resolve(style, scheme: .dark), light = DeckTheme.resolve(style, scheme: .light)
            XCTAssertEqual(dark.style, style)
            XCTAssertEqual(light.style, style)
            XCTAssertTrue(dark.dark)
            XCTAssertFalse(light.dark)
        }
    }

    func testChoosingAStyleInSettingsIsKeptAndCanBeUndone() throws {
        let defaults = try scratchDefaults()
        let store = AppStore(config: Config(), state: DaemonState())
        store.setHardwareDeckStyle(.alabaster, defaults: defaults)
        XCTAssertEqual(HardwareDeckStyle.current(in: defaults), .alabaster)
        store.undoManager.undo()
        XCTAssertEqual(HardwareDeckStyle.current(in: defaults), .monolith)
    }

    /// A key says one word on the deck and the whole thing to VoiceOver.
    func testKeysArePrintedShortAndSpokenInFull() {
        var content = AmbientDeckContent(status: .capturing)
        let actions = AmbientDeckActions()
        content.marksToday = 2
        let keys = [
            content.snapKey(actions), content.regionKey(actions), content.attachKey(actions), content.markKey(actions),
            content.catchUpKey(actions), content.meetingKey(actions), content.muteKey(actions),
        ]
        XCTAssertEqual(keys.map(\.label), ["Snap", "Region", "Attach", "Mark", "Catch Up", "Meeting", "Mute"])
        XCTAssertEqual(
            keys.map(\.spoken),
            ["Snap a photo or clip", "Capture a region of the screen", "Attach files", "Mark, 2 today",
             "Quick Catch-Up", "Start recording a meeting", "Mute Ambient"])
        XCTAssertTrue(keys.allSatisfy { !$0.lit }, "No lamp is lit for something that is not happening")
        content.isRecordingMeeting = true
        XCTAssertTrue(content.meetingKey(actions).lit)
        content.status = .muted
        XCTAssertTrue(content.muteKey(actions).lit)
        XCTAssertFalse(content.markKey(actions).enabled)
    }

    func testTheReadoutIsQuietWhenThereIsNothingToCountAndSaysNothingWhileLocked() {
        var content = AmbientDeckContent(status: .capturing)
        let now = Date(timeIntervalSince1970: 1_766_300_000)
        XCTAssertNil(content.stats)
        XCTAssertEqual(content.clock(at: now), "--:--")
        content.listeningSince = now.addingTimeInterval(-2538)
        (content.voices, content.words) = (3, 148)
        XCTAssertEqual(content.stats, "3 voices · 148 words")
        XCTAssertEqual(content.spoken(at: now), "42:18 elapsed, 3 voices, 148 words")
        content.vaultLocked = true
        XCTAssertNil(content.stats)
        XCTAssertEqual(content.spoken(at: now), "42:18 elapsed, locked in the Ambient Vault")
    }

    func testQuickCaptureShortcutYieldsToOneOfYapsOwn() {
        XCTAssertTrue(QuickCaptureShortcut.isFree(among: ["fn", "option+space"]))
        XCTAssertFalse(QuickCaptureShortcut.isFree(among: ["fn", "command+option+c"]))
    }
}

// MARK: - Rotary scrubber

final class RotaryScrubMathTests: XCTestCase {
    private let centre = CGPoint(x: 100, y: 100)

    func testAnglesRunClockwiseFromTwelve() {
        XCTAssertEqual(RotaryScrubMath.angle(of: CGPoint(x: 100, y: 20), around: centre), 0, accuracy: 1e-9)
        XCTAssertEqual(RotaryScrubMath.angle(of: CGPoint(x: 180, y: 100), around: centre), 90, accuracy: 1e-9)
        XCTAssertEqual(RotaryScrubMath.angle(of: CGPoint(x: 100, y: 180), around: centre), 180, accuracy: 1e-9)
        XCTAssertEqual(RotaryScrubMath.angle(of: CGPoint(x: 20, y: 100), around: centre), 270, accuracy: 1e-9)
        XCTAssertEqual(RotaryScrubMath.angle(of: centre, around: centre), 0)
    }

    func testAnglesWrapIntoOneTurn() {
        XCTAssertEqual(RotaryScrubMath.normalized(360), 0)
        XCTAssertEqual(RotaryScrubMath.normalized(-90), 270)
        XCTAssertEqual(RotaryScrubMath.normalized(725), 5, accuracy: 1e-9)
        XCTAssertEqual(RotaryScrubMath.normalized(-1e-14), 0)
        XCTAssertEqual(RotaryScrubMath.normalized(.nan), 0)
    }

    func testTimeAndAngleAreInverses() {
        for time in stride(from: 0.0, to: 2540, by: 127) {
            let angle = RotaryScrubMath.angle(forTime: time, duration: 2540)
            XCTAssertEqual(RotaryScrubMath.time(forAngle: angle, duration: 2540), time, accuracy: 1e-6)
        }
        XCTAssertEqual(RotaryScrubMath.time(forAngle: 0, duration: 600), 0)
        XCTAssertEqual(RotaryScrubMath.time(forAngle: 90, duration: 600), 150)
    }

    func testTimesOutsideTheRecordingAreClamped() {
        XCTAssertEqual(RotaryScrubMath.angle(forTime: -5, duration: 600), 0)
        XCTAssertEqual(RotaryScrubMath.angle(forTime: 900, duration: 600), 360)
        XCTAssertEqual(RotaryScrubMath.angle(forTime: 10, duration: 0), 0)
        XCTAssertEqual(RotaryScrubMath.time(forAngle: 180, duration: 0), 0)
    }

    func testARecordingWithoutARealLengthReadsAsItsStart() {
        let pins: [RotaryScrubMath.Pin] = [
            .init(id: "a", time: 0, kind: .mark), .init(id: "b", time: 30, kind: .photo),
        ]
        for duration in [Double.infinity, -.infinity, .nan, 0, -1] {
            for time in [0.0, 30] {
                XCTAssertEqual(RotaryScrubMath.angle(forTime: time, duration: duration), 0, "\(duration)")
            }
            for degrees in [0.0, 180] {
                XCTAssertEqual(RotaryScrubMath.time(forAngle: degrees, duration: duration), 0, "\(duration)")
                XCTAssertEqual(
                    RotaryScrubMath.dragTime(toAngle: degrees, from: 30, duration: duration), 0, "\(duration)")
            }
            XCTAssertEqual(RotaryScrubMath.place(pins, duration: duration), [], "\(duration)")
        }
    }

    func testALevelThatIsNotANumberReadsAsSilence() {
        for level in [Float.infinity, -.infinity, .nan, 0] {
            XCTAssertEqual(DeckLevelMath.decibels(level), -60, "\(level)")
        }
        XCTAssertEqual(DeckLevelMath.decibels(1), 0)
        XCTAssertEqual(DeckLevelMath.decibels(0.1), -20)
    }

    func testADragStopsAtBothEndsInsteadOfJumpingAcrossTwelve() {
        // Clockwise past twelve near the end: held at the end, not sent to the start.
        XCTAssertEqual(RotaryScrubMath.dragTime(toAngle: 8, from: 590, duration: 600), 600, accuracy: 1e-9)
        // Anticlockwise past twelve near the start: held at the start.
        XCTAssertEqual(RotaryScrubMath.dragTime(toAngle: 350, from: 5, duration: 600), 0, accuracy: 1e-9)
        // An ordinary drag goes where the pointer is, both ways.
        XCTAssertEqual(RotaryScrubMath.dragTime(toAngle: 100, from: 150, duration: 600), 600 * 100 / 360, accuracy: 1e-9)
        XCTAssertEqual(RotaryScrubMath.dragTime(toAngle: 80, from: 150, duration: 600), 600 * 80 / 360, accuracy: 1e-9)
        // From the very end, back the other way.
        XCTAssertEqual(RotaryScrubMath.dragTime(toAngle: 350, from: 600, duration: 600), 600 * 350 / 360, accuracy: 1e-9)
    }

    func testPointsOnTheRimReadBackAsTheirAngle() {
        for degrees in stride(from: 0.0, to: 360, by: 15) {
            let point = RotaryScrubMath.point(radius: 80, degrees: degrees, centre: centre)
            XCTAssertEqual(RotaryScrubMath.angle(of: point, around: centre), degrees, accuracy: 1e-6)
        }
    }

    func testPinsStandAtTheirTimes() {
        let placed = RotaryScrubMath.place(
            [
                .init(id: "late", time: 450, kind: .file), .init(id: "early", time: 150, kind: .mark),
                .init(id: "past", time: 999, kind: .photo), .init(id: "before", time: -4, kind: .mark),
            ], duration: 600)
        XCTAssertEqual(placed.map(\.id), ["before", "early", "late", "past"])
        XCTAssertEqual(placed.map(\.degrees), [0, 90, 270, 359.5])
        XCTAssertEqual(placed[1].shown, 90, accuracy: 1e-9)
        XCTAssertEqual(placed[2].shown, 270, accuracy: 1e-9)
        // The two at twelve o'clock step apart across it, evenly.
        XCTAssertEqual(placed[0].shown, 8.25, accuracy: 1e-9)
        XCTAssertEqual(placed[3].shown, 351.25, accuracy: 1e-9)
        XCTAssertTrue(RotaryScrubMath.place([.init(id: "a", time: 1, kind: .mark)], duration: 0).isEmpty)
    }

    /// The gaps between neighbours all the way round, across twelve o'clock too.
    private func gaps(_ placed: [RotaryScrubMath.PlacedPin]) -> [Double] {
        placed.indices.map { i in
            RotaryScrubMath.normalized(placed[(i + 1) % placed.count].shown - placed[i].shown)
        }
    }

    func testCrowdedPinsSpreadApartAndKeepTheirOrder() {
        // Three within a minute, one well clear of them.
        let placed = RotaryScrubMath.place(
            [.init(id: "a", time: 100, kind: .mark), .init(id: "b", time: 105, kind: .photo),
             .init(id: "c", time: 110, kind: .file), .init(id: "d", time: 400, kind: .file)], duration: 600)
        XCTAssertEqual(placed.map(\.id), ["a", "b", "c", "d"])
        XCTAssertEqual(placed.map { $0.degrees.rounded() }, [60, 63, 66, 240], "Each still says its own time")
        XCTAssertEqual(placed[1].shown, 63, accuracy: 1e-9, "The middle one stays put")
        XCTAssertEqual(placed[0].shown, 63 - RotaryScrubMath.pinSeparation, accuracy: 1e-9)
        XCTAssertEqual(placed[2].shown, 63 + RotaryScrubMath.pinSeparation, accuracy: 1e-9)
        XCTAssertEqual(placed[3].shown, 240, accuracy: 1e-9, "One with room does not move")
    }

    func testPinsNeverOverlapHoweverManyThereAre() {
        for count in [2, 7, 21, 22, 60] {
            for spread in [1.0, 90, 600] {
                let pins = (0..<count).map { i in
                    RotaryScrubMath.Pin(id: String(format: "%03d", i), time: spread * Double(i) / Double(count), kind: .mark)
                }
                let placed = RotaryScrubMath.place(pins, duration: 600)
                let separation = RotaryScrubMath.separation(count: count)
                XCTAssertEqual(placed.map(\.id), pins.map(\.id))
                XCTAssertGreaterThanOrEqual(gaps(placed).min() ?? 0, separation - 1e-6, "\(count) pins over \(spread) s")
                XCTAssertEqual(gaps(placed).reduce(0, +), 360, accuracy: 1e-6, "In order, once round")
                // Drawn at this size, neighbours have air between them.
                let chord = 2 * PlaybackScrubPlatter.pinRadius * CGFloat(sin(separation / 2 * .pi / 180))
                XCTAssertLessThan(PlaybackScrubPlatter.pinSize(separation: separation), chord)
            }
        }
    }

    func testAPinsTimeClearsThePinBesideIt() {
        // Times are printed only where there is room for them: the widest, `1:02:07`, never
        // reaches a neighbouring pin or its time.
        let label = CGSize(width: 38, height: 12)
        let separation = PlaybackScrubPlatter.labelSeparation
        let half = PlaybackScrubPlatter.pinSize(separation: separation) / 2
        for degrees in stride(from: 0.0, to: 360, by: 3) {
            let own = RotaryScrubMath.point(radius: PlaybackScrubPlatter.labelRadius(degrees), degrees: degrees)
            let box = CGRect(
                x: own.x - label.width / 2, y: own.y - label.height / 2, width: label.width, height: label.height)
            for neighbour in [degrees - separation, degrees + separation] {
                let pin = RotaryScrubMath.point(radius: PlaybackScrubPlatter.pinRadius, degrees: neighbour)
                let nearest = CGPoint(x: min(box.maxX, max(box.minX, pin.x)), y: min(box.maxY, max(box.minY, pin.y)))
                XCTAssertGreaterThan(hypot(nearest.x - pin.x, nearest.y - pin.y), half, "at \(degrees)°")
                let other = RotaryScrubMath.point(
                    radius: PlaybackScrubPlatter.labelRadius(neighbour), degrees: neighbour)
                XCTAssertFalse(
                    box.intersects(CGRect(
                        x: other.x - label.width / 2, y: other.y - label.height / 2, width: label.width,
                        height: label.height)), "times at \(degrees)° and \(neighbour)°")
            }
        }
    }

    func testTheSpeedReadsPlainly() {
        XCTAssertEqual([1, 1.25, 1.5, 2].map(PlaybackHardwareDeck.rateText), ["1×", "1.25×", "1.5×", "2×"])
    }

    func testTheHourPlatterTurnsOnceAnHour() {
        XCTAssertEqual(HourPlatterMath.sweep(elapsed: 900), 90)
        XCTAssertEqual(HourPlatterMath.sweep(elapsed: 3600 + 1800), 180)
        XCTAssertEqual(HourPlatterMath.sweep(elapsed: -4), 0)
        let start = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(
            HourPlatterMath.turnStart(listeningSince: start, now: start.addingTimeInterval(4000)),
            start.addingTimeInterval(3600))
        let lit = HourPlatterMath.litLamps(
            count: 60, turnStart: start, now: start.addingTimeInterval(600),
            spans: [start.addingTimeInterval(120)...start.addingTimeInterval(9000)])
        XCTAssertEqual(lit.indices.filter { lit[$0] }, Array(2...10))
    }

    func testTheAmbientLevelRisesAtOnceAndGoesStale() {
        let meter = AmbientLevelMeter()
        XCTAssertEqual(meter.current(at: 0), 0)
        meter.note([Float](repeating: 0.05, count: 160), at: 10)
        XCTAssertEqual(meter.current(at: 10.1), 0.4, accuracy: 0.001)
        meter.note([Float](repeating: 0, count: 160), at: 10.2)
        XCTAssertEqual(meter.current(at: 10.2), 0.28, accuracy: 0.001)
        XCTAssertEqual(meter.current(at: 11), 0)
        XCTAssertEqual(AmbientLevelMeter.level(of: []), 0)
    }
}

// MARK: - Attachments

final class AmbientLocalAttachmentStoreTests: XCTestCase {
    private var folder: URL!
    private var root: URL { folder.appendingPathComponent("attachments", isDirectory: true) }
    private let now = Date(timeIntervalSince1970: 1_766_300_000)
    private let ambient = AmbientLocalAttachment.Target.ambient(sessionId: nil)
    private let locked = AmbientLocalAttachmentPrivacy(ambientVaultLocked: true, unlockedSessionId: nil)

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("yap-mac-hw-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func file(_ name: String, _ text: String = "hello") throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func onDisk() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).sorted()
    }

    private func load(_ privacy: AmbientLocalAttachmentPrivacy = .open, sealed: Set<String> = [])
        -> AmbientLocalAttachmentStore.Loaded
    {
        AmbientLocalAttachmentStore.load(
            root: root, meetingsRoot: folder, privacy: privacy,
            isSessionEncrypted: { sealed.contains($0.lastPathComponent) })
    }

    private func thrown(_ body: () throws -> Void) -> AmbientLocalAttachmentError? {
        do { try body() } catch { return error as? AmbientLocalAttachmentError }
        return nil
    }

    // MARK: Ingest

    func testAFileIsKeptUnderAUUIDAndReadBack() throws {
        let source = try file("Q4 Roadmap.PDF", "%PDF-1.4")
        let kept = try AmbientLocalAttachmentStore.ingest(
            fileAt: source, as: .droppedFile, target: .meeting(id: "m-1", timestampSeconds: 62.5), capturedAt: now,
            root: root)
        XCTAssertEqual(kept.displayName, "Q4 Roadmap.PDF")
        XCTAssertEqual(kept.media, .pdf)
        XCTAssertEqual(kept.bytes, 8)
        XCTAssertEqual(kept.meetingId, "m-1")
        XCTAssertEqual(kept.timestampSeconds, 62.5)
        XCTAssertEqual(onDisk(), ["\(kept.id).meta.json", "\(kept.id).pdf"].sorted())
        XCTAssertNotNil(UUID(uuidString: kept.id))
        XCTAssertEqual(try Data(contentsOf: kept.fileURL), Data("%PDF-1.4".utf8))
        XCTAssertEqual(load().visible, [kept])
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "The user's own file stays")
        let mode = try FileManager.default.attributesOfItem(atPath: kept.fileURL.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        let folderMode = try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? Int
        XCTAssertEqual(folderMode, 0o700)
    }

    func testADroppedJSONFileAndItsSidecarAreKeptApart() throws {
        // It even looks like a sidecar, and is named like one.
        let payload = #"{"id":"not-a-sidecar","source":"droppedFile","version":1}"#
        for name in ["settings.json", "\(UUID().uuidString).meta.json"] {
            let kept = try AmbientLocalAttachmentStore.ingest(
                fileAt: try file(name, payload), as: .droppedFile, target: .meeting(id: "m-1", timestampSeconds: 4),
                capturedAt: now, root: root)
            let sidecar = try XCTUnwrap(AmbientLocalAttachmentStore.sidecarURL(id: kept.id, root: root))
            XCTAssertEqual(kept.fileURL.lastPathComponent, "\(kept.id).json")
            XCTAssertEqual(sidecar.lastPathComponent, "\(kept.id).meta.json")
            XCTAssertEqual(onDisk(), ["\(kept.id).json", "\(kept.id).meta.json"].sorted())
            XCTAssertEqual(try Data(contentsOf: kept.fileURL), Data(payload.utf8))
            let record = try JSONDecoder().decode(
                AmbientLocalAttachmentRecord.self, from: try Data(contentsOf: sidecar))
            XCTAssertEqual(record.id, kept.id)
            XCTAssertEqual(record.name, name)
            XCTAssertEqual(record.bytes, payload.utf8.count)
            XCTAssertEqual(load().visible, [kept])

            // Moving it rewrites the sidecar alone, and a sweep takes neither.
            XCTAssertEqual(AmbientLocalAttachmentStore.moveMeetings(offsets: ["m-1": 10], to: "m-2", root: root), 1)
            XCTAssertEqual(AmbientLocalAttachmentStore.sweep(root: root, now: Date().addingTimeInterval(7200)), 0)
            XCTAssertEqual(try Data(contentsOf: kept.fileURL), Data(payload.utf8))
            XCTAssertEqual(load().visible.map(\.timestampSeconds), [14])

            XCTAssertTrue(AmbientLocalAttachmentStore.remove(id: kept.id, root: root))
            XCTAssertEqual(onDisk(), [])
        }
    }

    private func mode(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    func testAFolderOthersCouldReadIsTightened() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        XCTAssertEqual(chmod(root.path, 0o755), 0)
        XCTAssertEqual(try mode(root), 0o755)
        _ = try AmbientLocalAttachmentStore.ingest(
            fileAt: try file("a.txt"), as: .droppedFile, target: ambient, root: root)
        XCTAssertEqual(try mode(root), 0o700)

        XCTAssertEqual(chmod(root.path, 0o755), 0)
        AmbientLocalAttachmentStore.sweep(root: root)
        XCTAssertEqual(try mode(root), 0o700, "Put right at launch, before anything is attached")
    }

    func testLinksAndFoldersAreRefused() throws {
        let secret = try file("secret.txt")
        let link = folder.appendingPathComponent("innocent.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: secret)
        for url in [link, folder!, folder.appendingPathComponent("missing.txt")] {
            XCTAssertEqual(
                thrown { try AmbientLocalAttachmentStore.ingest(fileAt: url, as: .droppedFile, target: ambient, root: root) },
                .notARegularFile)
        }
        XCTAssertEqual(onDisk(), [])
    }

    func testALinkInPlaceOfTheFolderIsRefused() throws {
        let elsewhere = folder.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        XCTAssertEqual(chmod(elsewhere.path, 0o755), 0)
        try FileManager.default.createSymbolicLink(at: root, withDestinationURL: elsewhere)
        let source = try file("a.txt")
        XCTAssertEqual(
            thrown { try AmbientLocalAttachmentStore.ingest(fileAt: source, as: .droppedFile, target: ambient, root: root) },
            .storeUnavailable)
        XCTAssertThrowsError(try AmbientLocalAttachmentStore.prepareRoot(root))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path), [])
        XCTAssertEqual(try mode(elsewhere), 0o755, "What the link points at is not touched")
    }

    func testAStoredFileSwappedForALinkIsNeverShown() throws {
        let kept = try AmbientLocalAttachmentStore.ingest(
            fileAt: try file("a.txt"), as: .droppedFile, target: ambient, root: root)
        let secret = try file("secret.txt")
        try FileManager.default.removeItem(at: kept.fileURL)
        try FileManager.default.createSymbolicLink(at: kept.fileURL, withDestinationURL: secret)
        XCTAssertEqual(load().visible, [])
        XCTAssertNil(AmbientAttachmentThumbnailCache.source(for: kept, privacy: .open))
    }

    func testNoNameOrIdReachesOutsideTheFolder() throws {
        let id = UUID().uuidString
        for bad in ["../\(id)", "..", "", "\(id)/../x", id.lowercased(), "/etc/passwd"] {
            XCTAssertNil(AmbientLocalAttachmentStore.fileURL(id: bad, fileExtension: "png", root: root), bad)
            XCTAssertNil(AmbientLocalAttachmentStore.sidecarURL(id: bad, root: root), bad)
            XCTAssertFalse(AmbientLocalAttachmentStore.remove(id: bad, root: root), bad)
        }
        XCTAssertNil(AmbientLocalAttachmentStore.fileURL(id: id, fileExtension: "../x", root: root))
        XCTAssertNotNil(AmbientLocalAttachmentStore.fileURL(id: id, fileExtension: "png", root: root))
        XCTAssertEqual(AmbientLocalAttachmentStore.sanitizedExtension("P/../NG"), "bin")
        XCTAssertEqual(AmbientLocalAttachmentStore.sanitizedExtension("PNG"), "png")
        XCTAssertEqual(AmbientLocalAttachmentStore.displayName("../../etc/pass\u{0}wd\n", fallback: "File"), "passwd")
        XCTAssertEqual(AmbientLocalAttachmentStore.displayName("..", fallback: "File"), "File")

        let kept = try AmbientLocalAttachmentStore.ingest(
            data: Data("x".utf8), fileExtension: "../../sh", as: .droppedFile, target: ambient,
            displayName: "../../../evil", root: root)
        XCTAssertEqual(kept.displayName, "evil")
        XCTAssertEqual(kept.fileURL.lastPathComponent, "\(kept.id).bin")
        XCTAssertTrue(AmbientLocalAttachmentStore.isInside(kept.fileURL, root: root))
    }

    func testASidecarThatPointsElsewhereIsIgnored() throws {
        let kept = try AmbientLocalAttachmentStore.ingest(
            fileAt: try file("a.txt"), as: .droppedFile, target: ambient, root: root)
        let sidecar = root.appendingPathComponent("\(kept.id).meta.json")
        let text = try String(contentsOf: sidecar, encoding: .utf8)
        try text.replacingOccurrences(of: #""fileExtension":"txt""#, with: #""fileExtension":"txt/../../secret""#)
            .write(to: sidecar, atomically: true, encoding: .utf8)
        XCTAssertEqual(load(), .init())
    }

    func testTheSizeLimitIsHeld() throws {
        XCTAssertEqual(AmbientLocalAttachmentStore.maxBytes, 100 * 1024 * 1024)
        let source = try file("big.bin", String(repeating: "x", count: 65))
        XCTAssertEqual(
            thrown {
                try AmbientLocalAttachmentStore.ingest(fileAt: source, as: .droppedFile, target: ambient, root: root, limit: 64)
            }, .tooLarge(limit: 64))
        XCTAssertEqual(
            thrown {
                try AmbientLocalAttachmentStore.ingest(
                    data: Data(count: 65), fileExtension: "jpg", as: .cameraPhoto, target: ambient, root: root, limit: 64)
            }, .tooLarge(limit: 64))
        XCTAssertEqual(
            thrown {
                try AmbientLocalAttachmentStore.ingest(
                    fileAt: try file("empty.txt", ""), as: .droppedFile, target: ambient, root: root)
            }, .empty)
        XCTAssertEqual(onDisk(), [])
        XCTAssertNoThrow(
            try AmbientLocalAttachmentStore.ingest(fileAt: source, as: .droppedFile, target: ambient, root: root, limit: 65))
    }

    func testTestsNeverWriteIntoARealInstall() throws {
        let source = try file("a.txt")
        XCTAssertEqual(
            thrown { try AmbientLocalAttachmentStore.ingest(fileAt: source, as: .droppedFile, target: ambient) }, .refused)
    }

    // MARK: Vault

    func testALockedVaultWithholdsNamesFilesAndThumbnails() throws {
        let hidden = try AmbientLocalAttachmentStore.ingest(
            fileAt: try file("private.txt"), as: .droppedFile, target: .ambient(sessionId: "amb-1"), root: root)
        let meeting = try AmbientLocalAttachmentStore.ingest(
            fileAt: try file("agenda.txt"), as: .droppedFile, target: .meeting(id: "m-1", timestampSeconds: 0), root: root)
        let loaded = load(locked)
        XCTAssertEqual(loaded.visible.map(\.id), [meeting.id])
        XCTAssertEqual(loaded.withheld, 1)
        XCTAssertNil(AmbientAttachmentThumbnailCache.source(for: hidden, privacy: locked))
        XCTAssertNil(AmbientAttachmentThumbnailCache.cached(hidden, privacy: locked))
        XCTAssertNotNil(AmbientAttachmentThumbnailCache.source(for: hidden, privacy: .open))

        let unlocked = AmbientLocalAttachmentPrivacy(ambientVaultLocked: true, unlockedSessionId: "amb-1")
        XCTAssertEqual(load(unlocked).withheld, 0)
    }

    func testASealedMomentKeepsItsAttachmentsWithTheVaultSwitchedOff() throws {
        _ = try AmbientLocalAttachmentStore.ingest(
            fileAt: try file("private.txt"), as: .droppedFile, target: .ambient(sessionId: "amb-1"), root: root)
        XCTAssertEqual(load(.open, sealed: ["amb-1"]), .init(visible: [], withheld: 1))
    }

    func testSomethingAttachedDuringASealedMomentIsLockedWithIt() throws {
        let kept = try AmbientLocalAttachmentStore.ingest(
            fileAt: try file("private.txt"), as: .droppedFile, target: ambient, capturedAt: now, root: root)
        let iso = ISO8601DateFormatter()
        let record = MeetingSessionRecord(
            id: "amb-1", title: "", createdAt: iso.string(from: now.addingTimeInterval(-60)),
            endedAt: iso.string(from: now.addingTimeInterval(60)), status: .completed, captureMode: .singleMic,
            languageMode: .auto, durationSeconds: 120, speakerCount: 1, wordCount: 1, asrEngine: "", diarizerEngine: "",
            previewText: "", directoryPath: "/nonexistent/amb-1", speakerNames: [], soundLabels: [], searchIndexText: "",
            isPinned: false, isAmbient: true, momentCount: 0, isEncrypted: true)
        let sealed = AmbientLocalAttachmentPrivacy.current(
            ambientVaultLocked: false, unlockedSessionId: nil, sessions: [record])
        XCTAssertFalse(sealed.allows(kept))
        let open = AmbientLocalAttachmentPrivacy.current(
            ambientVaultLocked: true, unlockedSessionId: "amb-1", sessions: [record])
        XCTAssertTrue(open.allows(kept))
    }

    @MainActor
    func testNothingIsShownUntilTheVaultIsKnownAndLockingHidesAtOnce() async throws {
        let model = LocalAttachmentsModel()
        model.root = root
        model.meetingsRoot = folder
        XCTAssertTrue(model.privacy.ambientVaultLocked)
        let kept = try AmbientLocalAttachmentStore.ingest(
            fileAt: try file("private.txt"), as: .droppedFile, target: ambient, root: root)
        model.reload(privacy: .open)
        for _ in 0..<500 where model.visible.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(model.visible.map(\.id), [kept.id])
        model.reload(privacy: locked)
        XCTAssertEqual(model.visible, [], "Gone in the same turn, before the folder is read again")
        XCTAssertEqual(model.withheld, 1)
    }

    // MARK: Removal

    func testRemovingLeavesNothingBehind() throws {
        let first = try AmbientLocalAttachmentStore.ingest(
            fileAt: try file("a.txt"), as: .droppedFile, target: ambient, root: root)
        let second = try AmbientLocalAttachmentStore.ingest(
            fileAt: try file("b.txt"), as: .droppedFile, target: ambient, root: root)
        XCTAssertTrue(AmbientLocalAttachmentStore.remove(id: first.id, root: root))
        XCTAssertFalse(AmbientLocalAttachmentStore.remove(id: first.id, root: root))
        XCTAssertEqual(onDisk(), ["\(second.id).meta.json", "\(second.id).txt"].sorted())
    }

    func testForgetTakesWhatItCoversAndLeavesMeetingsAlone() throws {
        func keep(_ target: AmbientLocalAttachment.Target, _ offset: TimeInterval) throws -> String {
            try AmbientLocalAttachmentStore.ingest(
                data: Data("x".utf8), fileExtension: "txt", as: .droppedFile, target: target,
                capturedAt: now.addingTimeInterval(offset), root: root).id
        }
        let session = try keep(.ambient(sessionId: "amb-1"), -5000)
        let loose = try keep(ambient, -3000)
        let recent = try keep(ambient, -10)
        let other = try keep(.ambient(sessionId: "amb-2"), -3000)
        let meeting = try keep(.meeting(id: "m-1", timestampSeconds: 1), -10)
        func left() -> Set<String> { Set(load().visible.map(\.id)) }

        XCTAssertEqual(AmbientLocalAttachmentStore.prune(root: root), 0)
        XCTAssertEqual(AmbientLocalAttachmentStore.prune(sessionIds: ["amb-1"], root: root), 1)
        XCTAssertFalse(left().contains(session))
        AmbientLocalAttachmentStore.prune(
            within: now.addingTimeInterval(-3100)...now.addingTimeInterval(-2900), root: root)
        XCTAssertFalse(left().contains(loose))
        XCTAssertTrue(left().contains(other), "Another moment's stays")
        AmbientLocalAttachmentStore.prune(since: now.addingTimeInterval(-60), root: root)
        XCTAssertFalse(left().contains(recent))
        XCTAssertEqual(left(), [other, meeting])
        AmbientLocalAttachmentStore.prune(since: .distantPast, root: root)
        XCTAssertEqual(left(), [meeting])
        XCTAssertTrue(AmbientLocalAttachmentStore.hasAttachments(meetingId: "m-1", root: root))
        XCTAssertEqual(AmbientLocalAttachmentStore.pruneMeeting(id: "m-1", root: root), 1)
        XCTAssertFalse(AmbientLocalAttachmentStore.hasAttachments(meetingId: "m-1", root: root))
        XCTAssertEqual(onDisk(), [])
    }

    func testCombiningMeetingsMovesAttachmentsAlongTheClock() throws {
        let kept = try AmbientLocalAttachmentStore.ingest(
            fileAt: try file("a.txt"), as: .droppedFile, target: .meeting(id: "m-2", timestampSeconds: 30), root: root)
        XCTAssertEqual(
            AmbientLocalAttachmentStore.moveMeetings(offsets: ["m-1": 0, "m-2": 600], to: "m-3", root: root), 1)
        let moved = try XCTUnwrap(load().visible.first)
        XCTAssertEqual(moved.id, kept.id)
        XCTAssertEqual(moved.meetingId, "m-3")
        XCTAssertEqual(moved.timestampSeconds, 630)
    }

    func testTheSweepClearsOnlyLeftovers() throws {
        let kept = try AmbientLocalAttachmentStore.ingest(
            fileAt: try file("a.txt"), as: .droppedFile, target: ambient, root: root)
        let stray = UUID().uuidString
        for name in [".\(stray).partial", "\(stray).png", "notes.txt"] {
            try Data("x".utf8).write(to: root.appendingPathComponent(name))
        }
        XCTAssertEqual(AmbientLocalAttachmentStore.sweep(root: root), 0, "Something being written now is left alone")
        XCTAssertEqual(AmbientLocalAttachmentStore.sweep(root: root, now: Date().addingTimeInterval(7200)), 2)
        XCTAssertEqual(onDisk(), ["\(kept.id).meta.json", "\(kept.id).txt", "notes.txt"].sorted())
    }

    // MARK: Drops and captures

    func testADropIsReadAsFilesOrAsContent() {
        XCTAssertEqual(
            AttachmentDrop.contentType(among: ["public.url", UTType.png.identifier, UTType.tiff.identifier]), .png)
        XCTAssertEqual(AttachmentDrop.contentType(among: [UTType.pdf.identifier]), .pdf)
        XCTAssertNil(AttachmentDrop.contentType(among: ["public.url", UTType.utf8PlainText.identifier]))
        let text = NSItemProvider(object: "just text" as NSString)
        XCTAssertFalse(AttachmentDrop.handle([text]) { _ in XCTFail("Text is not an attachment") })
    }

    func testAPictureDraggedOutOfAnAppBecomesATemporaryFile() throws {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { done in
            done(Data("png bytes".utf8), nil)
            return nil
        }
        let read = expectation(description: "read")
        var urls: [URL] = []
        XCTAssertTrue(AttachmentDrop.handle([provider]) { found in
            urls = found
            read.fulfill()
        })
        wait(for: [read], timeout: 20)
        let url = try XCTUnwrap(urls.first)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(QuickCaptureScratch.holds(url))
        XCTAssertEqual(url.pathExtension, "png")
        XCTAssertEqual(try Data(contentsOf: url), Data("png bytes".utf8))
        XCTAssertFalse(QuickCaptureScratch.holds(folder.appendingPathComponent("a.png")))
    }

    func testACancelledScreenGrabLeavesNothing() throws {
        let output = folder.appendingPathComponent("grab.png")
        XCTAssertEqual(ScreenRegionGrabber.outcome(exitStatus: 1, output: output), .cancelled)
        XCTAssertEqual(ScreenRegionGrabber.outcome(exitStatus: 9, output: output), .failed)
        try Data("png".utf8).write(to: output)
        XCTAssertEqual(ScreenRegionGrabber.outcome(exitStatus: 0, output: output), .captured(output))
        XCTAssertEqual(ScreenRegionGrabber.arguments(output: output), ["-i", "-x", "-t", "png", output.path])
    }

    // MARK: Quick Capture's temporary folder

    func testTheScratchFolderIsThisUsersOwnAndPrivate() throws {
        let directory = try XCTUnwrap(QuickCaptureScratch.directory)
        XCTAssertFalse(directory.resolvingSymlinksInPath().path.hasPrefix("/tmp/"))
        XCTAssertFalse(directory.path.hasPrefix("/private/tmp/"))
        let parent = directory.deletingLastPathComponent()
        XCTAssertEqual(try mode(parent), 0o700)

        let scratch = folder.appendingPathComponent("scratch", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        XCTAssertEqual(chmod(scratch.path, 0o777), 0)
        let output = try XCTUnwrap(QuickCaptureScratch.url(extension: "png", in: scratch))
        XCTAssertEqual(try mode(scratch), 0o700)
        XCTAssertTrue(QuickCaptureScratch.holds(output, in: scratch))
    }

    func testWithoutASystemTemporaryFolderCapturesAreRefused() throws {
        XCTAssertNil(QuickCaptureScratch.folder(inTemporary: nil))
        XCTAssertNil(QuickCaptureScratch.folder(inTemporary: ""))
        XCTAssertEqual(
            QuickCaptureScratch.folder(inTemporary: folder.path)?.path,
            folder.appendingPathComponent("yap-quick-capture").path)

        let file = folder.appendingPathComponent("mine.png")
        try Data("mine".utf8).write(to: file)
        XCTAssertNil(QuickCaptureScratch.url(extension: "png", in: nil))
        XCTAssertFalse(QuickCaptureScratch.holds(file, in: nil))
        QuickCaptureScratch.remove(file, in: nil)
        XCTAssertEqual(QuickCaptureScratch.sweep(in: nil), 0)
        XCTAssertEqual(try Data(contentsOf: file), Data("mine".utf8))
    }

    func testALinkInPlaceOfTheScratchFolderIsRefused() throws {
        let target = folder.appendingPathComponent("target", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        XCTAssertEqual(chmod(target.path, 0o755), 0)
        let precious = target.appendingPathComponent("precious.mov")
        try Data("keep".utf8).write(to: precious)
        let scratch = folder.appendingPathComponent("scratch", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: scratch, withDestinationURL: target)

        XCTAssertNil(QuickCaptureScratch.url(extension: "mov", in: scratch))
        XCTAssertEqual(QuickCaptureScratch.sweep(in: scratch), 0)
        QuickCaptureScratch.remove(scratch.appendingPathComponent("precious.mov"), in: scratch)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), ["precious.mov"])
        XCTAssertEqual(try Data(contentsOf: precious), Data("keep".utf8))
        XCTAssertEqual(try mode(target), 0o755)

        // A dangling link is not a way to have a folder made somewhere else, either.
        let missing = folder.appendingPathComponent("missing", isDirectory: true)
        try FileManager.default.removeItem(at: scratch)
        try FileManager.default.createSymbolicLink(at: scratch, withDestinationURL: missing)
        XCTAssertNil(QuickCaptureScratch.url(extension: "mov", in: scratch))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }

    func testTheScratchSweepTakesOnlyRegularFiles() throws {
        let scratch = folder.appendingPathComponent("scratch", isDirectory: true)
        let output = try XCTUnwrap(QuickCaptureScratch.url(extension: "png", in: scratch))
        try Data("png".utf8).write(to: output)
        let secret = try file("secret.txt")
        let link = scratch.appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: secret)
        try FileManager.default.createDirectory(
            at: scratch.appendingPathComponent("inner"), withIntermediateDirectories: true)
        XCTAssertEqual(QuickCaptureScratch.sweep(in: scratch), 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: scratch.path).sorted(), ["inner", "link.png"])
        XCTAssertEqual(try Data(contentsOf: secret), Data("hello".utf8))
    }

    // MARK: The camera

    /// A camera whose permission prompt is answered by the test, on a Mac with no camera.
    private final class PendingPermission {
        var answers: [(Bool) -> Void] = []
        /// How often the hardware was looked for: only opening the camera does that.
        var opened = 0

        func makeCamera() -> QuickCaptureCamera {
            QuickCaptureCamera(system: QuickCaptureCameraSystem(
                isSupported: { true }, authorization: { .notDetermined },
                requestAccess: { self.answers.append($0) },
                discover: {
                    self.opened += 1
                    return []
                }))
        }
    }

    @MainActor
    private func settle() async throws { try await Task.sleep(nanoseconds: 200_000_000) }

    @MainActor
    func testPermissionGrantedAfterQuickCaptureClosedDoesNotStartTheCamera() async throws {
        let prompt = PendingPermission()
        let camera = prompt.makeCamera()
        let controller = QuickCaptureController(camera: camera)
        camera.start()
        XCTAssertEqual(camera.availability, .needsPermission)
        controller.hide()
        XCTAssertEqual(prompt.answers.count, 1)
        prompt.answers[0](true)
        try await settle()
        XCTAssertEqual(prompt.opened, 0)
        XCTAssertEqual(camera.availability, .idle)
        XCTAssertFalse(camera.session.isRunning)

        // Opened again: the first prompt's answer is stale, and only the second one counts.
        camera.start()
        prompt.answers[0](true)
        try await settle()
        XCTAssertEqual(prompt.opened, 0)
        prompt.answers[1](true)
        for _ in 0..<500 where camera.availability != .noCamera { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(prompt.opened, 1, "While the panel is open, permission does open the camera")
        XCTAssertEqual(camera.availability, .noCamera)
        camera.stop()
    }

    func testTheMacsOwnCameraIsPreferredUntilAnotherIsChosen() {
        let phone = QuickCaptureDevice(id: "p", name: "iPhone", isContinuity: true)
        let mac = QuickCaptureDevice(id: "m", name: "FaceTime", isContinuity: false)
        XCTAssertEqual(QuickCaptureCamera.preferred([phone, mac], remembered: nil), mac)
        XCTAssertEqual(QuickCaptureCamera.preferred([phone, mac], remembered: "p"), phone)
        XCTAssertEqual(QuickCaptureCamera.preferred([phone], remembered: "gone"), phone)
        XCTAssertNil(QuickCaptureCamera.preferred([], remembered: nil))
    }
}
