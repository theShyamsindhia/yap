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
        XCTAssertEqual(placed.map(\.lane), [0, 0, 0, 0])
        XCTAssertTrue(RotaryScrubMath.place([.init(id: "a", time: 1, kind: .mark)], duration: 0).isEmpty)
    }

    func testCrowdedPinsStepOut() {
        let placed = RotaryScrubMath.place(
            [.init(id: "a", time: 100, kind: .mark), .init(id: "b", time: 105, kind: .photo),
             .init(id: "c", time: 200, kind: .file)], duration: 600)
        XCTAssertEqual(placed.map(\.lane), [0, 1, 0])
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
        XCTAssertEqual(onDisk(), ["\(kept.id).json", "\(kept.id).pdf"].sorted())
        XCTAssertNotNil(UUID(uuidString: kept.id))
        XCTAssertEqual(try Data(contentsOf: kept.fileURL), Data("%PDF-1.4".utf8))
        XCTAssertEqual(load().visible, [kept])
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "The user's own file stays")
        let mode = try FileManager.default.attributesOfItem(atPath: kept.fileURL.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        let folderMode = try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? Int
        XCTAssertEqual(folderMode, 0o700)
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
        try FileManager.default.createSymbolicLink(at: root, withDestinationURL: elsewhere)
        let source = try file("a.txt")
        XCTAssertEqual(
            thrown { try AmbientLocalAttachmentStore.ingest(fileAt: source, as: .droppedFile, target: ambient, root: root) },
            .storeUnavailable)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path), [])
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
        let sidecar = root.appendingPathComponent("\(kept.id).json")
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
        XCTAssertEqual(onDisk(), ["\(second.id).json", "\(second.id).txt"].sorted())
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
        XCTAssertEqual(onDisk(), ["\(kept.id).json", "\(kept.id).txt", "notes.txt"].sorted())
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

    func testTheMacsOwnCameraIsPreferredUntilAnotherIsChosen() {
        let phone = QuickCaptureDevice(id: "p", name: "iPhone", isContinuity: true)
        let mac = QuickCaptureDevice(id: "m", name: "FaceTime", isContinuity: false)
        XCTAssertEqual(QuickCaptureCamera.preferred([phone, mac], remembered: nil), mac)
        XCTAssertEqual(QuickCaptureCamera.preferred([phone, mac], remembered: "p"), phone)
        XCTAssertEqual(QuickCaptureCamera.preferred([phone], remembered: "gone"), phone)
        XCTAssertNil(QuickCaptureCamera.preferred([], remembered: nil))
    }
}
