import CoreGraphics
import CoreText
import XCTest
@testable import YapCore
import YapVision

/// Visual capture: photos of whiteboards, slides and moments. How they are kept and thrown
/// away, how their text joins Quick Catch-Up and stays out of it under Privacy Lock, how a
/// photo becomes a day's cover in Vibes, how the text is read off a real image, and how a
/// photo is sent to the Mac.
final class YapVisualCaptureTests: XCTestCase {
    // MARK: - Helpers

    private func makeStore() -> (YapSharedStore, () -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("YapVisualCaptureTests-\(UUID().uuidString)", isDirectory: true)
        let suiteName = "com.yap.tests.visual.\(UUID().uuidString)"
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

    /// Whole seconds: the store writes dates as ISO 8601.
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func moment(
        _ kind: YapVisualMomentKind = .whiteboard,
        minutesAgo: Double = 1,
        ocr: String? = nil,
        caption: String? = nil,
        cover: Bool = false,
        palette: YapVibesPalette? = nil,
        meeting: UUID? = nil,
        id: UUID = UUID()
    ) -> YapVisualMoment {
        YapVisualMoment(
            id: id,
            capturedAt: now.addingTimeInterval(-minutesAgo * 60),
            kind: kind,
            meetingId: meeting,
            caption: caption,
            ocrText: ocr,
            useAsDayCover: cover,
            dominantPalette: palette,
            calendar: utc
        )
    }

    private func turn(_ text: String, minutesAgo: Double, speaker: String = "Maya", tags: [YapSoundTag] = []) -> YapTranscriptTurn {
        YapTranscriptTurn(
            speaker: speaker,
            text: text,
            timestamp: now.addingTimeInterval(-minutesAgo * 60),
            source: .meeting,
            soundTags: tags
        )
    }

    private let teal = YapVibesPalette(
        dominant: YapVibesRGBColor(r: 0.1, g: 0.6, b: 0.6),
        secondary: YapVibesRGBColor(r: 0.05, g: 0.3, b: 0.35),
        accent: YapVibesRGBColor(r: 0.9, g: 0.8, b: 0.2)
    )

    private func bytes(_ count: Int) -> Data {
        Data(repeating: 0x5A, count: count)
    }

    private static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

    private static func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor {
        CGColor(colorSpace: srgb, components: [r, g, b, 1])!
    }

    /// A whiteboard: an off-white board with lines of marker on it.
    private func renderWhiteboard(
        _ lines: [(text: String, color: CGColor)],
        width: Int = 1_600,
        height: Int = 1_000,
        fontSize: CGFloat = 76
    ) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: Self.srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        context.setFillColor(Self.color(0.96, 0.96, 0.94))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        for (index, line) in lines.enumerated() {
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): line.color,
            ]
            let text = CTLineCreateWithAttributedString(NSAttributedString(string: line.text, attributes: attributes))
            context.textPosition = CGPoint(x: 110, y: CGFloat(height) - 170 - CGFloat(index) * fontSize * 1.9)
            CTLineDraw(text, context)
        }
        return context.makeImage()!
    }

    /// A photo that compresses badly: every pixel different from its neighbours.
    private func renderNoise(width: Int, height: Int) -> CGImage {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            pixels[index] = UInt8(truncatingIfNeeded: state >> 33)
            pixels[index + 1] = UInt8(truncatingIfNeeded: state >> 41)
            pixels[index + 2] = UInt8(truncatingIfNeeded: state >> 49)
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: Self.srgb, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
    }

    // MARK: - The Model

    func testMomentNamesItsPhotoAndItsDay() {
        let id = UUID(uuidString: "0A1B2C3D-0000-4000-8000-00000000ABCD")!
        let made = YapVisualMoment(id: id, capturedAt: now, kind: .slide, calendar: utc)
        XCTAssertEqual(made.imageFilename, "0a1b2c3d-0000-4000-8000-00000000abcd.jpg")
        XCTAssertEqual(made.dateKey, YapVibesDates.dayKey(for: now, calendar: utc))
        XCTAssertFalse(made.useAsDayCover)
        XCTAssertNil(made.syncedToMacAt)
        XCTAssertFalse(made.hasText)
    }

    func testOnlyAPhotoNameIsAFilename() {
        XCTAssertTrue(YapVisualMoment.isValidImageFilename(YapVisualMoment.imageFilename(for: UUID())))
        for bad in ["", "photo.jpg", "../x.jpg", "a/b.jpg", "0a1b2c3d-0000-4000-8000-00000000abcd.png",
                    "../../../etc/0a1b2c3d-0000-4000-8000-00000000abcd.jpg", "0a1b2c3d-0000-4000-8000-00000000abcd.jpg/"] {
            XCTAssertFalse(YapVisualMoment.isValidImageFilename(bad), bad)
        }
    }

    func testMomentRoundTripsAndForgivesWhatItDoesNotKnow() throws {
        let original = moment(.whiteboard, ocr: "Ship Friday", caption: "Launch plan", cover: true, palette: teal, meeting: UUID())
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(YapVisualMoment.self, from: encoder.encode(original)), original)

        // A kind from a newer build, a file name that is a path, and fields left out.
        let id = UUID()
        let json = """
        {"id":"\(id.uuidString)","capturedAt":"2027-01-15T08:00:00Z","kind":"hologram","imageFilename":"../../secrets.jpg"}
        """
        let decoded = try decoder.decode(YapVisualMoment.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.kind, .ambientPhoto)
        XCTAssertEqual(decoded.imageFilename, YapVisualMoment.imageFilename(for: id))
        XCTAssertFalse(decoded.useAsDayCover)
        XCTAssertNil(decoded.ocrText)
    }

    func testKindsSayWhatTheyAre() {
        XCTAssertEqual(YapVisualMomentKind.allCases.map(\.displayLabel), ["Whiteboard", "Slide", "Photo", "Cover"])
        XCTAssertTrue(YapVisualMomentKind.whiteboard.readsText)
        XCTAssertTrue(YapVisualMomentKind.ambientPhoto.readsText)
        XCTAssertFalse(YapVisualMomentKind.dayCover.readsText)
        XCTAssertTrue(moment(.slide).showsWriting)
        XCTAssertTrue(moment(.ambientPhoto, ocr: "EXIT").showsWriting)
        XCTAssertFalse(moment(.ambientPhoto).showsWriting)
    }

    // MARK: - Persistence, Deletion and Cleanup

    func testAMomentIsStoredWithItsPhoto() throws {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        XCTAssertEqual(store.loadVisualMoments(), [])

        let saved = moment(.whiteboard, ocr: "Roadmap\nShip Friday", caption: "From standup", palette: teal)
        XCTAssertTrue(store.addVisualMoment(saved, jpegData: bytes(2_048)))

        XCTAssertEqual(store.loadVisualMoments(), [saved])
        let url = try XCTUnwrap(store.visualMomentImageURL(for: saved))
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "visual-moments")
        XCTAssertEqual(url.lastPathComponent, "\(saved.id.uuidString.lowercased()).jpg")
        XCTAssertEqual(try Data(contentsOf: url), bytes(2_048))
        XCTAssertEqual(store.visualMomentImageData(for: saved), bytes(2_048))
        XCTAssertEqual(store.visualMomentBytes(), 2_048)

        // A second store on the same container reads the same thing: it is on disk.
        let again = YapSharedStore(customContainerURL: store.containerURL, enableDarwinNotifications: false)
        XCTAssertEqual(again.loadVisualMoments(), [saved])
    }

    func testAChangeMadeByTheOtherProcessIsSeen() {
        let (app, cleanup) = makeStore()
        defer { cleanup() }
        // Yap Keyboard has its own store on the same container.
        let keyboard = YapSharedStore(customContainerURL: app.containerURL, enableDarwinNotifications: false)
        XCTAssertEqual(keyboard.loadVisualMoments(), [])

        let first = moment(.whiteboard, minutesAgo: 3, ocr: "Roadmap")
        app.addVisualMoment(first, jpegData: bytes(16))
        XCTAssertEqual(keyboard.loadVisualMoments(), [first])
        // Asked again with nothing changed: the same answer.
        XCTAssertEqual(keyboard.loadVisualMoments(), [first])

        // The same size on disk, different words: still noticed.
        let changed = app.updateVisualMoment(id: first.id) { $0.ocrText = "Roadmop" }
        XCTAssertEqual(keyboard.loadVisualMoments(), [changed].compactMap { $0 })
        XCTAssertEqual(keyboard.loadVisualMoments().first?.ocrText, "Roadmop")

        app.deleteVisualMoment(id: first.id)
        XCTAssertEqual(keyboard.loadVisualMoments(), [])
        XCTAssertEqual(app.loadVisualMoments(), [])
    }

    func testAMomentWithoutAPhotoIsNotStored() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        XCTAssertFalse(store.addVisualMoment(moment(), jpegData: Data()))
        var escaping = moment()
        escaping.imageFilename = "../outside.jpg"
        XCTAssertFalse(store.addVisualMoment(escaping, jpegData: bytes(10)))
        XCTAssertNil(store.visualMomentImageURL(filename: "../outside.jpg"))
        XCTAssertEqual(store.loadVisualMoments(), [])
    }

    func testMomentsComeBackOldestFirst() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        let newest = moment(minutesAgo: 1)
        let oldest = moment(minutesAgo: 30)
        let middle = moment(minutesAgo: 10)
        for item in [newest, oldest, middle] {
            store.addVisualMoment(item, jpegData: bytes(8))
        }
        XCTAssertEqual(store.loadVisualMoments().map(\.id), [oldest.id, middle.id, newest.id])
    }

    func testDeletingAMomentDeletesItsPhoto() throws {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        let kept = moment(minutesAgo: 5)
        let gone = moment(minutesAgo: 2)
        store.addVisualMoment(kept, jpegData: bytes(100))
        store.addVisualMoment(gone, jpegData: bytes(300))
        let goneURL = try XCTUnwrap(store.visualMomentImageURL(for: gone))
        XCTAssertTrue(FileManager.default.fileExists(atPath: goneURL.path))

        store.deleteVisualMoment(id: gone.id)

        XCTAssertEqual(store.loadVisualMoments(), [kept])
        XCTAssertFalse(FileManager.default.fileExists(atPath: goneURL.path))
        XCTAssertEqual(store.visualMomentBytes(), 100)
        // Deleting what is not there changes nothing.
        store.deleteVisualMoment(id: UUID())
        XCTAssertEqual(store.loadVisualMoments(), [kept])

        store.clearVisualMoments()
        XCTAssertEqual(store.loadVisualMoments(), [])
        XCTAssertEqual(store.visualMomentBytes(), 0)
    }

    func testTheOldestPhotosGoFirstWhenThereAreTooMany() throws {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        let items = (0..<6).map { moment(minutesAgo: Double(60 - $0 * 10)) } // oldest first
        for item in items {
            store.addVisualMoment(item, jpegData: bytes(1_000))
        }

        let removed = store.pruneVisualMoments(maxCount: 4)

        XCTAssertEqual(Set(removed), Set(items.prefix(2).map(\.id)))
        XCTAssertEqual(store.loadVisualMoments().map(\.id), items.suffix(4).map(\.id))
        for item in items.prefix(2) {
            let url = try XCTUnwrap(store.visualMomentImageURL(for: item))
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        }
        XCTAssertEqual(store.visualMomentBytes(), 4_000)
    }

    func testPhotosAreAlsoLimitedByTheRoomTheyTake() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        let items = (0..<5).map { moment(minutesAgo: Double(50 - $0 * 10)) }
        for item in items {
            store.addVisualMoment(item, jpegData: bytes(1_000))
        }
        store.pruneVisualMoments(maxBytes: 2_500)
        XCTAssertEqual(store.loadVisualMoments().map(\.id), items.suffix(2).map(\.id))
        XCTAssertLessThanOrEqual(store.visualMomentBytes(), 2_500)
    }

    func testACoverAndTheNewestPhotoOutlastTheCleanup() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        let cover = moment(.dayCover, minutesAgo: 600, cover: true)
        let old = moment(minutesAgo: 300)
        let recent = moment(minutesAgo: 20)
        for item in [cover, old, recent] {
            store.addVisualMoment(item, jpegData: bytes(500))
        }
        // The oldest photo of all is the cover, and it stays.
        store.pruneVisualMoments(maxCount: 2)
        XCTAssertEqual(Set(store.loadVisualMoments().map(\.id)), [cover.id, recent.id])

        // Adding one more with no room at all still keeps the one just added.
        let fresh = moment(minutesAgo: 1)
        store.addVisualMoment(fresh, jpegData: bytes(500))
        store.pruneVisualMoments(keeping: fresh.id, maxCount: 1)
        XCTAssertEqual(store.loadVisualMoments().map(\.id), [fresh.id])
    }

    func testAPhotoNoRecordNamesIsCleanedUp() throws {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        let kept = moment()
        store.addVisualMoment(kept, jpegData: bytes(64))
        let orphan = store.visualMomentsDirectory.appendingPathComponent(YapVisualMoment.imageFilename(for: UUID()))
        try bytes(64).write(to: orphan)

        XCTAssertEqual(store.pruneVisualMoments(), [])

        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertEqual(store.loadVisualMoments(), [kept])
        XCTAssertEqual(store.visualMomentBytes(), 64)
    }

    func testADayHasOneCover() throws {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        let first = moment(.ambientPhoto, minutesAgo: 30, cover: true)
        store.addVisualMoment(first, jpegData: bytes(8))
        store.markVisualMomentSynced(first, at: now)
        let second = moment(.ambientPhoto, minutesAgo: 5, cover: true)
        store.addVisualMoment(second, jpegData: bytes(8))

        var loaded = Dictionary(uniqueKeysWithValues: store.loadVisualMoments().map { ($0.id, $0) })
        XCTAssertEqual(loaded[first.id]?.useAsDayCover, false)
        XCTAssertEqual(loaded[second.id]?.useAsDayCover, true)
        // The Mac thinks the first is the cover, so it is sent again.
        XCTAssertNil(loaded[first.id]?.syncedToMacAt)

        // Choosing the older one again takes the cover back.
        store.updateVisualMoment(id: first.id) { $0.useAsDayCover = true }
        loaded = Dictionary(uniqueKeysWithValues: store.loadVisualMoments().map { ($0.id, $0) })
        XCTAssertEqual(loaded[first.id]?.useAsDayCover, true)
        XCTAssertEqual(loaded[second.id]?.useAsDayCover, false)

        // A cover on another day is left alone.
        let yesterday = moment(.ambientPhoto, minutesAgo: 60 * 30, cover: true)
        store.addVisualMoment(yesterday, jpegData: bytes(8))
        XCTAssertEqual(store.loadVisualMoments().filter(\.useAsDayCover).count, 2)
    }

    func testAChangedMomentGoesToTheMacAgain() throws {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        let item = moment(.slide, ocr: "Q3 targets")
        store.addVisualMoment(item, jpegData: bytes(8))
        XCTAssertEqual(store.pendingVisualMoments().map(\.id), [item.id])

        store.markVisualMomentSynced(item, at: now)
        XCTAssertEqual(store.loadVisualMoments().first?.syncedToMacAt, now)
        XCTAssertEqual(store.pendingVisualMoments(), [])

        // A caption added afterwards is news to the Mac.
        let captioned = try XCTUnwrap(store.updateVisualMoment(id: item.id) { $0.caption = "Budget slide" })
        XCTAssertNil(captioned.syncedToMacAt)
        XCTAssertEqual(store.pendingVisualMoments().map(\.id), [item.id])

        // An upload of the version before the caption must not mark the new one as sent.
        store.markVisualMomentSynced(item, at: now)
        XCTAssertEqual(store.pendingVisualMoments().map(\.id), [item.id])
        store.markVisualMomentSynced(captioned, at: now)
        XCTAssertEqual(store.pendingVisualMoments(), [])

        // A change that changes nothing does not send it again.
        store.updateVisualMoment(id: item.id) { $0.caption = "Budget slide" }
        XCTAssertEqual(store.pendingVisualMoments(), [])
        XCTAssertNil(store.updateVisualMoment(id: UUID()) { $0.caption = "nobody" })

        // After unpairing, the next Mac has none of them.
        store.resetVisualMomentSync()
        XCTAssertEqual(store.pendingVisualMoments().map(\.id), [item.id])
        XCTAssertEqual(store.loadVisualMoments().first?.caption, "Budget slide")
    }

    // MARK: - Text Read Off a Photo

    func testRecognizedLinesAreReadTopToBottomAndLeftToRight() {
        let lines = [
            YapRecognizedTextLine(text: "Ship Friday", confidence: 0.9, minX: 0.1, midY: 0.50, height: 0.06),
            YapRecognizedTextLine(text: "Owner: Maya", confidence: 0.9, minX: 0.6, midY: 0.51, height: 0.06),
            YapRecognizedTextLine(text: "LAUNCH PLAN", confidence: 1.0, minX: 0.1, midY: 0.85, height: 0.08),
            YapRecognizedTextLine(text: "QA sign-off", confidence: 0.8, minX: 0.1, midY: 0.30, height: 0.06),
            YapRecognizedTextLine(text: "xk#", confidence: 0.1, minX: 0.1, midY: 0.10, height: 0.06),
            YapRecognizedTextLine(text: "   ", confidence: 0.9, minX: 0.1, midY: 0.05, height: 0.06),
        ]
        XCTAssertEqual(
            YapVisualOCRText.assemble(lines),
            "LAUNCH PLAN\nShip Friday Owner: Maya\nQA sign-off"
        )
        XCTAssertNil(YapVisualOCRText.assemble([]))
        XCTAssertNil(YapVisualOCRText.clean("  \n \n"))
        XCTAssertEqual(YapVisualOCRText.clean(String(repeating: "a", count: 9_000))?.count, YapVisualOCRText.maxCharacters)
    }

    func testKeyLinesLoseTheirBulletsAndRepeats() {
        let text = """
        • Launch plan
        - Ship Friday
        2) QA sign-off
        10. Budget 42K
        ——
        x
        ship friday
        ✓ Hire two engineers
        """
        XCTAssertEqual(
            YapVisualOCRText.keyLines(text, limit: 10),
            ["Launch plan", "Ship Friday", "QA sign-off", "Budget 42K", "Hire two engineers"]
        )
        XCTAssertEqual(YapVisualOCRText.keyLines(text, limit: 2), ["Launch plan", "Ship Friday"])
        // A number that is not numbering stays.
        XCTAssertEqual(YapVisualOCRText.keyLines("2026 goals\n3.5x growth", limit: 5), ["2026 goals", "3.5x growth"])
        XCTAssertEqual(YapVisualOCRText.preview(text, lines: 2), "Launch plan · Ship Friday")
        XCTAssertLessThanOrEqual(YapVisualOCRText.preview(String(repeating: "word ", count: 200), limit: 60).count, 60)
    }

    // MARK: - Quick Catch-Up

    func testWhiteboardAndSlideTextJoinEveryCatchUpWindow() {
        let engine = YapQuickRecapEngine()
        let turns = [
            turn("Let's lock the launch scope so we can ship on Friday.", minutesAgo: 3, tags: [.decision]),
            turn("I will follow up with QA about the sign-off.", minutesAgo: 2, speaker: "Alex", tags: [.actionItem]),
        ]
        let board = moment(.whiteboard, minutesAgo: 4, ocr: "LAUNCH PLAN\n• Ship beta Friday\n• QA sign-off Thursday")
        let slide = moment(.slide, minutesAgo: 1, ocr: "Q3 Targets\nRevenue 42K", caption: "Budget slide")

        for window in YapCatchUpWindow.allCases {
            let summary = engine.summarize(turns: turns, window: window, now: now, visualMoments: [slide, board])
            XCTAssertFalse(summary.isPrivacyLocked)
            XCTAssertFalse(summary.isEmpty)
            XCTAssertEqual(summary.turnCount, 2)
            XCTAssertLessThanOrEqual(summary.bullets.count, 4)
            XCTAssertTrue(
                summary.bullets.contains("Whiteboard: LAUNCH PLAN · Ship beta Friday · QA sign-off Thursday"),
                "\(window): \(summary.bullets)"
            )
            XCTAssertTrue(
                summary.bullets.contains("Slide: Budget slide — Q3 Targets · Revenue 42K"),
                "\(window): \(summary.bullets)"
            )
            // What was said is still there, ahead of what was photographed.
            XCTAssertTrue(summary.bullets.first?.hasPrefix("Decision (Maya)") == true, "\(summary.bullets)")
            XCTAssertTrue(summary.headline.hasSuffix("· 2 visual notes"), summary.headline)
            XCTAssertTrue(summary.shareableText.contains("Ship beta Friday"))
        }
    }

    func testAPhotoIsOnlyInTheWindowsItWasTakenIn() {
        let engine = YapQuickRecapEngine()
        let board = moment(.whiteboard, minutesAgo: 12, ocr: "Architecture\nSync over Tailscale")
        let late = moment(.slide, minutesAgo: 20, ocr: "Too old for any window")
        let future = moment(.slide, minutesAgo: -5, ocr: "Clock went backwards")
        let moments = [board, late, future]

        XCTAssertTrue(engine.summarize(turns: [], window: .fiveMinutes, now: now, visualMoments: moments).isEmpty)
        XCTAssertTrue(engine.summarize(turns: [], window: .tenMinutes, now: now, visualMoments: moments).isEmpty)

        let fifteen = engine.summarize(turns: [], window: .fifteenMinutes, now: now, visualMoments: moments)
        XCTAssertEqual(fifteen.bullets, ["Whiteboard: Architecture · Sync over Tailscale"])
        // A summary of a photo alone, with nothing said, is not an empty one.
        XCTAssertFalse(fifteen.isEmpty)
        XCTAssertEqual(fifteen.turnCount, 0)
        XCTAssertEqual(fifteen.headline, "Visual notes · 1 whiteboard")
        XCTAssertTrue(fifteen.timeSpanDescription.hasPrefix("Last 15m · "), fifteen.timeSpanDescription)
    }

    func testAPhotoWithNothingToReadAddsNothing() {
        let engine = YapQuickRecapEngine()
        let blank = moment(.ambientPhoto, minutesAgo: 1)
        let spaces = moment(.whiteboard, minutesAgo: 1, ocr: "  \n ", caption: "  ")
        let summary = engine.summarize(turns: [], window: .tenMinutes, now: now, visualMoments: [blank, spaces])
        XCTAssertTrue(summary.isEmpty)
        XCTAssertEqual(summary.bullets, [])
        XCTAssertEqual(summary.headline, "Quiet last 10 min")
        XCTAssertNil(YapVisualCatchUp.bullet(for: blank))
    }

    func testAVoiceCaptionAloneMakesABullet() {
        let engine = YapQuickRecapEngine()
        let photo = moment(.ambientPhoto, minutesAgo: 2, caption: "  The new office\nlayout ")
        let summary = engine.summarize(turns: [], window: .fiveMinutes, now: now, visualMoments: [photo])
        XCTAssertEqual(summary.bullets, ["Photo: The new office layout"])
        XCTAssertEqual(summary.headline, "Visual notes · 1 photo")
    }

    func testPhotosNeverCrowdOutEverythingThatWasSaid() {
        let engine = YapQuickRecapEngine()
        let turns = (0..<8).map {
            turn("We decided to ship item number \($0) before the deadline on Friday.", minutesAgo: Double(9 - $0), tags: [.decision])
        }
        let boards = (0..<5).map { moment(.whiteboard, minutesAgo: Double(5 - $0), ocr: "Board \($0)\nItem \($0)") }
        let summary = engine.summarize(turns: turns, window: .tenMinutes, now: now, visualMoments: boards)
        XCTAssertEqual(summary.bullets.count, 4)
        XCTAssertEqual(summary.bullets.filter { $0.hasPrefix("Decision") }.count, 2)
        // The two newest boards, the older of them first.
        XCTAssertEqual(Array(summary.bullets.suffix(2)), ["Whiteboard: Board 3 · Item 3", "Whiteboard: Board 4 · Item 4"])
        XCTAssertTrue(summary.headline.hasSuffix("· 5 whiteboards"), summary.headline)
        for bullet in summary.bullets {
            XCTAssertLessThanOrEqual(bullet.count, 160)
        }

        let long = moment(.slide, minutesAgo: 1, ocr: String(repeating: "Quarterly revenue forecast ", count: 40))
        let bullet = YapVisualCatchUp.bullet(for: long)
        XCTAssertLessThanOrEqual(bullet?.count ?? .max, YapVisualCatchUp.bulletLength)
        XCTAssertTrue(bullet?.hasSuffix("…") == true)
    }

    func testPrivacyLockKeepsPhotosOutOfCatchUp() async {
        let asked = Counter()
        let secret = moment(.whiteboard, minutesAgo: 2, ocr: "ACQUISITION TARGET: NORTHWIND\nOffer 40M", caption: "Do not share")
        let engine = YapQuickRecapEngine(visualMomentSource: {
            asked.increment()
            return [secret]
        })
        let turns = [turn("We should keep this between us for now.", minutesAgo: 1)]

        for window in YapCatchUpWindow.allCases {
            let handed = engine.summarize(
                turns: turns, window: window, now: now, privacyLockEnabled: true, visualMoments: [secret]
            )
            let fetched = engine.summarize(turns: turns, window: window, now: now, privacyLockEnabled: true)
            let extractive = engine.summarizeExtractive(turns: turns, window: window, now: now, privacyLockEnabled: true)
            let rewritten = await engine.summarizeAsync(turns: turns, window: window, now: now, privacyLockEnabled: true)
            for summary in [handed, fetched, extractive, rewritten] {
                XCTAssertTrue(summary.isPrivacyLocked)
                XCTAssertEqual(summary.bullets, [])
                XCTAssertEqual(summary.headline, "Privacy Lock active")
                let everything = [summary.headline, summary.timeSpanDescription, summary.shareableText, summary.engineDescription]
                    .joined(separator: " ")
                for word in ["NORTHWIND", "40M", "Do not share", "Whiteboard", "visual"] {
                    XCTAssertFalse(everything.contains(word), "\(word) leaked into a locked \(window) summary")
                }
            }
        }
        // Locked, the photos were not even read.
        XCTAssertEqual(asked.value, 0)

        // The summary made while unlocked is not what a locked request gets from the cache.
        let open = engine.summarize(turns: turns, window: .fiveMinutes, now: now)
        XCTAssertTrue(open.bullets.contains { $0.contains("NORTHWIND") })
        XCTAssertEqual(asked.value, 1)
        let lockedAgain = engine.summarize(turns: turns, window: .fiveMinutes, now: now, privacyLockEnabled: true)
        XCTAssertEqual(lockedAgain.bullets, [])
        // And nothing is added to a summary that is already locked.
        XCTAssertEqual(YapVisualCatchUp.folding([secret], into: lockedAgain), lockedAgain)
    }

    func testTheEngineFetchesPhotosItIsNotHanded() {
        let box = MomentBox([moment(.slide, minutesAgo: 1, ocr: "Roadmap\nPhase one")])
        let engine = YapQuickRecapEngine(visualMomentSource: { box.value })
        let turns = [turn("Here is where we are on the roadmap this quarter.", minutesAgo: 2)]

        let first = engine.summarize(turns: turns, window: .fiveMinutes, now: now)
        XCTAssertTrue(first.bullets.contains("Slide: Roadmap · Phase one"), "\(first.bullets)")
        XCTAssertEqual(engine.summarizeExtractive(turns: turns, window: .fiveMinutes, now: now).bullets, first.bullets)

        // A caption added to the photo shows up: the cached summary is not reused.
        box.value[0].caption = "Next quarter"
        let second = engine.summarize(turns: turns, window: .fiveMinutes, now: now)
        XCTAssertTrue(second.bullets.contains("Slide: Next quarter — Roadmap · Phase one"), "\(second.bullets)")

        // The photo deleted: back to what was said alone.
        box.value = []
        let third = engine.summarize(turns: turns, window: .fiveMinutes, now: now)
        XCTAssertEqual(third.bullets.count, 1)
        XCTAssertFalse(third.headline.contains("slide"))

        // Photos handed over win over the ones the engine would fetch.
        box.value = [moment(.slide, minutesAgo: 1, ocr: "From the source")]
        let handed = engine.summarize(turns: turns, window: .fiveMinutes, now: now, visualMoments: [])
        XCTAssertFalse(handed.bullets.contains { $0.contains("From the source") })
    }

    func testAnEngineWithoutPhotosSummarizesAsBefore() {
        let turns = YapSharedStore.makeSampleConversation(now: now)
        let plain = YapQuickRecapEngine().summarize(turns: turns, window: .fifteenMinutes, now: now)
        let empty = YapQuickRecapEngine(visualMomentSource: { [] }).summarize(turns: turns, window: .fifteenMinutes, now: now)
        XCTAssertEqual(plain, empty)
        XCTAssertEqual(plain.bullets.count, 4)
        XCTAssertEqual(plain.turnCount, 6)
    }

    // MARK: - Real-Photo Day Covers

    func testACoverPhotoBecomesItsDaysAlbumArt() throws {
        let cover = moment(.dayCover, minutesAgo: 30, caption: "Sunset from the roof", cover: true, palette: teal)
        let other = moment(.ambientPhoto, minutesAgo: 10, palette: nil)
        let today = YapVibesDates.dayKey(for: now, calendar: utc)

        let snapshot = YapLocalVibesBuilder.snapshot(
            mac: nil,
            turns: [turn("We wrapped up the planning session nicely.", minutesAgo: 20)],
            dictations: [],
            visualMoments: [other, cover],
            privacyLockEnabled: false,
            now: now,
            calendar: utc
        )

        let day = try XCTUnwrap(snapshot.days.first { $0.date == today })
        XCTAssertEqual(day.localCoverFilename, cover.imageFilename)
        XCTAssertEqual(day.palette, teal)
        XCTAssertEqual(day.caption, "Sunset from the roof")
        // The rest of the day is what it was.
        XCTAssertEqual(day.turnCount, 1)
        XCTAssertEqual(day.meetingCount, 1)
    }

    func testADayWithNothingButACoverStillShowsIt() throws {
        let threeDaysAgo = moment(.dayCover, minutesAgo: 60 * 24 * 3, cover: true, palette: teal)
        let key = YapVibesDates.dayKey(for: threeDaysAgo.capturedAt, calendar: utc)

        let snapshot = YapLocalVibesBuilder.snapshot(
            mac: nil, turns: [], dictations: [], visualMoments: [threeDaysAgo],
            privacyLockEnabled: false, now: now, calendar: utc
        )

        XCTAssertEqual(snapshot.days.map(\.date), [key])
        let day = try XCTUnwrap(snapshot.days.first)
        XCTAssertEqual(day.localCoverFilename, threeDaysAgo.imageFilename)
        XCTAssertEqual(day.palette, teal)
        XCTAssertEqual(day.turnCount, 0)
        XCTAssertFalse(day.title.isEmpty)
        XCTAssertFalse(snapshot.isEmpty)
    }

    func testAPhotoThatIsNotACoverChangesNothing() {
        let plain = YapLocalVibesBuilder.snapshot(
            mac: nil, turns: [], dictations: [], privacyLockEnabled: false, now: now, calendar: utc
        )
        let withPhoto = YapLocalVibesBuilder.snapshot(
            mac: nil, turns: [], dictations: [], visualMoments: [moment(.whiteboard, ocr: "Notes", palette: teal)],
            privacyLockEnabled: false, now: now, calendar: utc
        )
        XCTAssertEqual(plain, withPhoto)
        XCTAssertTrue(withPhoto.days.isEmpty)
    }

    func testTheRealPhotoWinsOverTheMacsCoverForThatDay() throws {
        let today = YapVibesDates.dayKey(for: now, calendar: utc)
        let yesterdayDate = now.addingTimeInterval(-86_400)
        let yesterday = YapVibesDates.dayKey(for: yesterdayDate, calendar: utc)
        let macPalette = YapVibesPalette(
            dominant: YapVibesRGBColor(r: 0.8, g: 0.2, b: 0.2),
            secondary: YapVibesRGBColor(r: 0.4, g: 0.1, b: 0.1),
            accent: YapVibesRGBColor(r: 1, g: 0.6, b: 0.6)
        )
        let artwork = String(repeating: "ab", count: 16)
        let mac = YapVibesSnapshot(
            generatedAt: YapVibesDates.iso(now),
            macName: "Studio",
            timeZone: "UTC",
            days: [
                YapVibesDay(
                    date: today, title: "Mac Today", caption: "Painted by the Mac", chillScore: 71, turnCount: 12,
                    palette: macPalette, artworkId: artwork, artworkEtag: "v1", localCoverFilename: "not-a-photo"
                ),
                YapVibesDay(date: yesterday, title: "Mac Yesterday", palette: macPalette, artworkId: artwork),
            ]
        )
        let cover = moment(.ambientPhoto, minutesAgo: 15, caption: "Team lunch", cover: true, palette: teal)

        let snapshot = YapLocalVibesBuilder.snapshot(
            mac: mac, turns: [], dictations: [], visualMoments: [cover],
            privacyLockEnabled: false, now: now, calendar: utc
        )

        let day = try XCTUnwrap(snapshot.days.first { $0.date == today })
        XCTAssertEqual(day.localCoverFilename, cover.imageFilename)
        XCTAssertEqual(day.palette, teal)
        // Everything else about the day is still the Mac's, its own caption included.
        XCTAssertEqual(day.title, "Mac Today")
        XCTAssertEqual(day.caption, "Painted by the Mac")
        XCTAssertEqual(day.chillScore, 71)
        XCTAssertEqual(day.turnCount, 12)
        XCTAssertEqual(day.artworkId, artwork)

        // A day without a photo keeps the Mac's cover and colors, and names no local file.
        let other = try XCTUnwrap(snapshot.days.first { $0.date == yesterday })
        XCTAssertNil(other.localCoverFilename)
        XCTAssertEqual(other.palette, macPalette)
        XCTAssertEqual(other.artworkId, artwork)
        XCTAssertEqual(snapshot.days.map(\.date), [today, yesterday])
    }

    func testTheNewestCoverOfADayWinsAndOldOnesAreLeftOut() throws {
        let early = moment(.ambientPhoto, minutesAgo: 120, cover: true, palette: nil)
        let late = moment(.ambientPhoto, minutesAgo: 10, cover: true, palette: teal)
        let ancient = moment(.ambientPhoto, minutesAgo: 60 * 24 * 45, cover: true, palette: teal)

        let snapshot = YapLocalVibesBuilder.applyingDayCovers(
            to: YapVibesSnapshot(generatedAt: ""),
            moments: [late, early, ancient],
            privacyLockEnabled: false,
            now: now,
            calendar: utc
        )

        XCTAssertEqual(snapshot.days.count, 1)
        XCTAssertEqual(snapshot.days.first?.localCoverFilename, late.imageFilename)
        XCTAssertEqual(snapshot.days.first?.palette, teal)
    }

    func testPrivacyLockKeepsWritingOffTheCover() throws {
        let board = moment(.whiteboard, minutesAgo: 20, ocr: "Layoff plan", caption: "Keep quiet", cover: true, palette: teal)
        let locked = YapLocalVibesBuilder.snapshot(
            mac: nil, turns: [], dictations: [], visualMoments: [board],
            privacyLockEnabled: true, now: now, calendar: utc
        )
        let day = try XCTUnwrap(locked.days.first)
        XCTAssertNil(day.localCoverFilename)
        XCTAssertNil(day.caption)
        // The colors say nothing about what was written.
        XCTAssertEqual(day.palette, teal)

        // A picture with no writing in it is still a cover, without what was said about it.
        let view = moment(.dayCover, minutesAgo: 60 * 24, caption: "Do not show", cover: true, palette: teal)
        let lockedView = YapLocalVibesBuilder.snapshot(
            mac: nil, turns: [], dictations: [], visualMoments: [view],
            privacyLockEnabled: true, now: now, calendar: utc
        )
        XCTAssertEqual(lockedView.days.first?.localCoverFilename, view.imageFilename)
        XCTAssertNil(lockedView.days.first?.caption)

        // Unlocked, the whiteboard is the cover again.
        let open = YapLocalVibesBuilder.snapshot(
            mac: nil, turns: [], dictations: [], visualMoments: [board],
            privacyLockEnabled: false, now: now, calendar: utc
        )
        XCTAssertEqual(open.days.first?.localCoverFilename, board.imageFilename)
        XCTAssertEqual(open.days.first?.caption, "Keep quiet")
    }

    func testADayNeverNamesAFileOutsideThePhotos() throws {
        let json = """
        {"date":"2027-01-15","title":"A day","localCoverFilename":"../../Library/Preferences/x.jpg"}
        """
        XCTAssertNil(try JSONDecoder().decode(YapVibesDay.self, from: Data(json.utf8)).localCoverFilename)

        let name = YapVisualMoment.imageFilename(for: UUID())
        let good = """
        {"date":"2027-01-15","title":"A day","localCoverFilename":"\(name)"}
        """
        let day = try JSONDecoder().decode(YapVibesDay.self, from: Data(good.utf8))
        XCTAssertEqual(day.localCoverFilename, name)
        XCTAssertEqual(try JSONDecoder().decode(YapVibesDay.self, from: JSONEncoder().encode(day)), day)
    }

    // MARK: - Photo Processing

    func testAPhotoIsStoredSmallEnough() throws {
        let board = renderWhiteboard([("LAUNCH PLAN", Self.color(0.1, 0.1, 0.5))], width: 4_032, height: 3_024)
        let prepared = try XCTUnwrap(YapVisualImageProcessor.prepare(cgImage: board))

        XCTAssertEqual(max(prepared.pixelWidth, prepared.pixelHeight), YapVisualImageProcessor.maxLongEdge)
        XCTAssertEqual(prepared.pixelWidth, 1_600)
        XCTAssertEqual(prepared.pixelHeight, 1_200)
        XCTAssertLessThanOrEqual(prepared.jpegData.count, YapVisualImageProcessor.maxBytes)
        // A JPEG: FF D8 FF.
        XCTAssertEqual(Array(prepared.jpegData.prefix(3)), [0xFF, 0xD8, 0xFF])

        // From the file a camera would hand over, the result is the same size.
        let original = try XCTUnwrap(YapVisualImageProcessor.jpegData(board, quality: 0.95))
        let fromFile = try XCTUnwrap(YapVisualImageProcessor.prepare(imageData: original))
        XCTAssertEqual(fromFile.pixelWidth, 1_600)
        XCTAssertEqual(fromFile.pixelHeight, 1_200)
        XCTAssertLessThanOrEqual(fromFile.jpegData.count, YapVisualImageProcessor.maxBytes)

        // A small photo is not blown up.
        let small = try XCTUnwrap(YapVisualImageProcessor.prepare(cgImage: renderWhiteboard([], width: 640, height: 480)))
        XCTAssertEqual(small.pixelWidth, 640)
        XCTAssertEqual(small.pixelHeight, 480)

        XCTAssertNil(YapVisualImageProcessor.prepare(imageData: Data()))
        XCTAssertNil(YapVisualImageProcessor.prepare(imageData: Data("not an image".utf8)))
    }

    func testAPhotoThatCompressesBadlyStillFitsInAMegabyte() throws {
        let noise = renderNoise(width: 2_400, height: 1_800)
        // At full size and quality 0.80 this is well over the limit.
        let untouched = try XCTUnwrap(YapVisualImageProcessor.jpegData(noise, quality: 0.80))
        XCTAssertGreaterThan(untouched.count, YapVisualImageProcessor.maxBytes)

        let prepared = try XCTUnwrap(YapVisualImageProcessor.prepare(cgImage: noise))
        XCTAssertLessThanOrEqual(prepared.jpegData.count, YapVisualImageProcessor.maxBytes)
        XCTAssertLessThanOrEqual(max(prepared.pixelWidth, prepared.pixelHeight), YapVisualImageProcessor.maxLongEdge)

        // And its Base64, with text, fits the Mac's request limit.
        let upload = YapMediaUploadRequest(
            moment: moment(.whiteboard, ocr: String(repeating: "x", count: YapVisualOCRText.maxCharacters)),
            jpegData: prepared.jpegData
        )
        let body = try YapVisualMediaClient.httpRequest(token: "t", upload: upload).body
        XCTAssertLessThanOrEqual(body.count, YapMediaUploadRequest.maxBodyBytes)
    }

    func testAPhotosColorsAreItsOwn() throws {
        let board = renderWhiteboard([
            ("LAUNCH PLAN", Self.color(0.05, 0.15, 0.75)),
            ("SHIP FRIDAY", Self.color(0.05, 0.15, 0.75)),
            ("RISKS", Self.color(0.85, 0.1, 0.1)),
        ], fontSize: 150)
        let palette = try XCTUnwrap(YapVisualImageProcessor.palette(cgImage: board))
        // Most of a whiteboard is the board.
        XCTAssertGreaterThan(palette.dominant.luminance, 0.8)
        XCTAssertNotEqual(palette.secondary, palette.dominant)
        // The blue marker there is most of is the accent.
        XCTAssertGreaterThan(palette.accent.b, palette.accent.r + 0.3)
        // The same photo always gives the same colors, also after it has been stored.
        XCTAssertEqual(YapVisualImageProcessor.palette(cgImage: board), palette)
        let stored = try XCTUnwrap(YapVisualImageProcessor.prepare(cgImage: board))
        XCTAssertGreaterThan(try XCTUnwrap(YapVisualImageProcessor.palette(jpegData: stored.jpegData)).dominant.luminance, 0.8)

        // Half deep blue, a third orange, the rest dark: blue leads, orange is the accent, and
        // the dark is what is left.
        let context = CGContext(
            data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
            space: Self.srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        context.setFillColor(Self.color(0.08, 0.08, 0.1))
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        context.setFillColor(Self.color(0.1, 0.2, 0.8))
        context.fill(CGRect(x: 0, y: 0, width: 160, height: 200))
        context.setFillColor(Self.color(1.0, 0.5, 0.05))
        context.fill(CGRect(x: 160, y: 0, width: 90, height: 200))
        let blocks = try XCTUnwrap(YapVisualImageProcessor.palette(cgImage: context.makeImage()!))
        XCTAssertGreaterThan(blocks.dominant.b, 0.6)
        XCTAssertLessThan(blocks.dominant.r, 0.3)
        XCTAssertGreaterThan(blocks.accent.r, 0.8)
        XCTAssertLessThan(blocks.accent.b, 0.3)
        XCTAssertLessThan(blocks.secondary.luminance, 0.15)

        // One flat color still gives three, so a card is never a flat rectangle.
        context.setFillColor(Self.color(0.2, 0.2, 0.2))
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        let flat = try XCTUnwrap(YapVisualImageProcessor.palette(cgImage: context.makeImage()!))
        XCTAssertNotEqual(flat.secondary, flat.dominant)
        XCTAssertNotEqual(flat.accent, flat.secondary)
    }

    // MARK: - Reading a Real Whiteboard (Apple Vision)

    /// The whole way from a photo to Catch-Up, with the real recognizer: a whiteboard is
    /// drawn, stored as Yap stores a photo, read by Vision, and summarized.
    func testVisionReadsARenderedWhiteboardIntoCatchUp() throws {
        let board = renderWhiteboard([
            ("LAUNCH PLAN", Self.color(0.05, 0.1, 0.55)),
            ("Ship beta Friday", Self.color(0.1, 0.1, 0.1)),
            ("QA sign-off Thursday", Self.color(0.1, 0.1, 0.1)),
            ("Budget 42K approved", Self.color(0.75, 0.1, 0.1)),
        ])
        let stored = try XCTUnwrap(YapVisualImageProcessor.prepare(cgImage: board))

        let lines = try YapVisualTextRecognizer.recognizeLines(in: try XCTUnwrap(YapVisualImageProcessor.decode(stored.jpegData)))
        XCTAssertGreaterThanOrEqual(lines.count, 4)
        for line in lines {
            XCTAssertTrue((0...1).contains(line.midY) && (0...1).contains(line.minX), "\(line)")
        }

        let text = try XCTUnwrap(YapVisualTextRecognizer.recognizeText(jpegData: stored.jpegData))
        let read = text.components(separatedBy: "\n")
        XCTAssertEqual(read.count, 4, text)
        // Top to bottom, as written.
        for (line, expected) in zip(read, ["launch plan", "ship beta friday", "qa sign-off thursday", "budget 42k approved"]) {
            XCTAssertEqual(line.lowercased(), expected)
        }

        let captured = moment(
            .whiteboard, minutesAgo: 2, ocr: text, palette: YapVisualImageProcessor.palette(jpegData: stored.jpegData)
        )
        XCTAssertGreaterThan(try XCTUnwrap(captured.dominantPalette).dominant.luminance, 0.8)
        let summary = YapQuickRecapEngine().summarize(turns: [], window: .fiveMinutes, now: now, visualMoments: [captured])
        XCTAssertEqual(summary.bullets.count, 1)
        let bullet = try XCTUnwrap(summary.bullets.first).lowercased()
        XCTAssertTrue(bullet.hasPrefix("whiteboard: launch plan · ship beta friday"), bullet)
        XCTAssertTrue(bullet.contains("budget 42k approved"), bullet)

        // A board with nothing on it reads as nothing.
        let empty = try XCTUnwrap(YapVisualImageProcessor.prepare(cgImage: renderWhiteboard([])))
        XCTAssertNil(YapVisualTextRecognizer.recognizeText(jpegData: empty.jpegData))
        XCTAssertNil(YapVisualTextRecognizer.recognizeText(jpegData: Data("not a photo".utf8)))
    }

    // MARK: - `POST /v1/media`

    private final class ScriptedTransport: YapSyncTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var sent: [(request: YapHTTPRequest, endpoint: YapSyncEndpoint, timeout: TimeInterval)] = []
        private let script: @Sendable (YapSyncEndpoint) throws -> YapHTTPResponse

        init(script: @escaping @Sendable (YapSyncEndpoint) throws -> YapHTTPResponse) {
            self.script = script
        }

        var calls: [(request: YapHTTPRequest, endpoint: YapSyncEndpoint, timeout: TimeInterval)] {
            lock.lock()
            defer { lock.unlock() }
            return sent
        }

        private func record(_ request: YapHTTPRequest, _ endpoint: YapSyncEndpoint, _ timeout: TimeInterval) {
            lock.lock()
            sent.append((request, endpoint, timeout))
            lock.unlock()
        }

        func send(_ request: YapHTTPRequest, to endpoint: YapSyncEndpoint, timeout: TimeInterval) async throws -> YapHTTPResponse {
            record(request, endpoint, timeout)
            return try script(endpoint)
        }
    }

    private func json(_ text: String, status: Int = 200) -> YapHTTPResponse {
        YapHTTPResponse(status: status, body: Data(text.utf8))
    }

    func testTheMediaRequestIsExactlyWhatTheMacExpects() throws {
        let id = UUID(uuidString: "0A1B2C3D-0000-4000-8000-00000000ABCD")!
        let meeting = UUID(uuidString: "11111111-2222-4333-8444-555555555555")!
        let photo = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        let item = moment(.whiteboard, minutesAgo: 5, ocr: " Launch plan\nShip Friday ", caption: "From standup", cover: true, meeting: meeting, id: id)

        let upload = YapMediaUploadRequest(moment: item, jpegData: photo)
        let request = try YapVisualMediaClient.httpRequest(token: "secret-token", upload: upload)

        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.path, "/v1/media")
        XCTAssertEqual(request.headers["Authorization"], "Bearer secret-token")
        let wire = String(decoding: request.serialized(hostHeader: "mac.local:48391"), as: UTF8.self)
        XCTAssertTrue(wire.hasPrefix("POST /v1/media HTTP/1.1\r\n"))
        XCTAssertTrue(wire.contains("Content-Type: application/json\r\n"))
        XCTAssertTrue(wire.contains("Content-Length: \(request.body.count)\r\n"))

        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        XCTAssertEqual(
            Set(object.keys),
            ["id", "capturedAt", "kind", "dateKey", "meetingId", "caption", "ocrText", "useAsDayCover", "mimeType", "imageBase64"]
        )
        XCTAssertEqual(object["id"] as? String, "0A1B2C3D-0000-4000-8000-00000000ABCD")
        XCTAssertEqual(object["capturedAt"] as? Double, now.timeIntervalSince1970 - 300)
        XCTAssertEqual(object["kind"] as? String, "whiteboard")
        XCTAssertEqual(object["dateKey"] as? String, item.dateKey)
        XCTAssertEqual(object["meetingId"] as? String, "11111111-2222-4333-8444-555555555555")
        XCTAssertEqual(object["caption"] as? String, "From standup")
        XCTAssertEqual(object["ocrText"] as? String, "Launch plan\nShip Friday")
        XCTAssertEqual(object["useAsDayCover"] as? Bool, true)
        XCTAssertEqual(object["mimeType"] as? String, "image/jpeg")
        XCTAssertEqual(object["imageBase64"] as? String, photo.base64EncodedString())
        XCTAssertEqual(Data(base64Encoded: upload.imageBase64), photo)
        XCTAssertEqual(try JSONDecoder().decode(YapMediaUploadRequest.self, from: request.body), upload)
    }

    func testWhatAPhotoDoesNotHaveIsLeftOutOfTheRequest() throws {
        let plain = moment(.ambientPhoto, ocr: "  ", caption: nil)
        let body = try YapVisualMediaClient.httpRequest(
            token: "t", upload: YapMediaUploadRequest(moment: plain, jpegData: bytes(4))
        ).body
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(
            Set(object.keys),
            ["id", "capturedAt", "kind", "dateKey", "useAsDayCover", "mimeType", "imageBase64"]
        )
        XCTAssertEqual(object["kind"] as? String, "ambientPhoto")
        XCTAssertEqual(object["useAsDayCover"] as? Bool, false)
        XCTAssertEqual(YapMediaUploadRequest(moment: moment(.dayCover), jpegData: bytes(1)).kind, "dayCover")
        XCTAssertEqual(YapMediaUploadRequest(moment: moment(.slide), jpegData: bytes(1)).kind, "slide")

        let wordy = moment(.slide, caption: String(repeating: "c", count: 2_000))
        XCTAssertEqual(
            YapMediaUploadRequest(moment: wordy, jpegData: bytes(1)).caption?.count,
            YapMediaUploadRequest.maxCaptionCharacters
        )
    }

    func testTheMacsAnswerIsRead() throws {
        let decoder = JSONDecoder()
        XCTAssertEqual(
            try decoder.decode(YapMediaUploadResponse.self, from: Data(#"{"saved":true}"#.utf8)),
            YapMediaUploadResponse(saved: true)
        )
        XCTAssertEqual(
            try decoder.decode(YapMediaUploadResponse.self, from: Data(#"{"saved":false,"vaultLocked":true}"#.utf8)),
            YapMediaUploadResponse(saved: false, vaultLocked: true)
        )
        let byReason = try decoder.decode(YapMediaUploadResponse.self, from: Data(#"{"saved":false,"reason":"vaultLocked"}"#.utf8))
        XCTAssertTrue(byReason.vaultLocked)
        XCTAssertFalse(byReason.saved)
        // An answer with nothing in it saved nothing.
        XCTAssertEqual(try decoder.decode(YapMediaUploadResponse.self, from: Data("{}".utf8)), YapMediaUploadResponse(saved: false))

        XCTAssertEqual(YapVisualMediaClient.outcome(for: json(#"{"saved":true}"#)), .saved)
        XCTAssertEqual(YapVisualMediaClient.outcome(for: json(#"{"saved":true,"macName":"Studio","extra":1}"#)), .saved)
        XCTAssertEqual(YapVisualMediaClient.outcome(for: json(#"{"saved":false,"vaultLocked":true}"#)), .vaultLocked)
        XCTAssertEqual(YapVisualMediaClient.outcome(for: json(#"{"saved":false,"reason":"vaultLocked"}"#)), .vaultLocked)
        XCTAssertEqual(YapVisualMediaClient.outcome(for: json(#"{"vaultLocked":true}"#, status: 423)), .vaultLocked)
        XCTAssertEqual(YapVisualMediaClient.outcome(for: json(#"{"error":"Vault is locked"}"#, status: 423)), .vaultLocked)
        XCTAssertEqual(YapVisualMediaClient.outcome(for: json(#"{"saved":false,"reason":"tooLarge"}"#)), .rejected(reason: "tooLarge"))
        XCTAssertEqual(YapVisualMediaClient.outcome(for: json("<html>", status: 200)), .rejected(reason: "badResponse"))
        XCTAssertEqual(YapVisualMediaClient.outcome(for: json(#"{"error":"Unauthorized"}"#, status: 401)), .unauthorized)
        XCTAssertEqual(YapVisualMediaClient.outcome(for: json("", status: 403)), .unauthorized)
        XCTAssertEqual(YapVisualMediaClient.outcome(for: json(#"{"error":"Not found"}"#, status: 404)), .unsupported)
        XCTAssertEqual(YapVisualMediaClient.outcome(for: json("", status: 500)), .rejected(reason: "http_500"))

        XCTAssertTrue(YapMediaUploadOutcome.saved.didSave)
        XCTAssertFalse(YapMediaUploadOutcome.saved.shouldRetry)
        // A locked vault is not a failure: the photo waits and goes again.
        XCTAssertFalse(YapMediaUploadOutcome.vaultLocked.didSave)
        XCTAssertTrue(YapMediaUploadOutcome.vaultLocked.shouldRetry)
        XCTAssertTrue(YapMediaUploadOutcome.unreachable.shouldRetry)
        XCTAssertTrue(YapMediaUploadOutcome.unsupported.shouldRetry)
        XCTAssertFalse(YapMediaUploadOutcome.rejected(reason: "tooLarge").shouldRetry)
        XCTAssertFalse(YapMediaUploadOutcome.unauthorized.shouldRetry)
    }

    func testAPhotoIsSentToTheFirstAddressThatAnswers() async throws {
        let away = YapSyncEndpoint(host: "10.0.0.9", port: 48_391)
        let home = YapSyncEndpoint(host: "studio.local", port: 48_391)
        let never = YapSyncEndpoint(host: "unused.local", port: 48_391)
        let transport = ScriptedTransport { endpoint in
            if endpoint == away { throw YapPeerSyncError.unreachable("down") }
            return YapHTTPResponse(status: 200, body: Data(#"{"saved":true}"#.utf8))
        }
        let client = YapVisualMediaClient(transport: transport, timeout: 20)
        let item = moment(.slide, ocr: "Roadmap")
        let upload = YapMediaUploadRequest(moment: item, jpegData: bytes(32))

        let result = await client.upload(upload, candidates: [away, home, never], token: "tok")

        XCTAssertEqual(result.outcome, .saved)
        XCTAssertEqual(result.reached, home)
        XCTAssertEqual(transport.calls.map(\.endpoint), [away, home])
        XCTAssertEqual(transport.calls.map(\.timeout), [20, 20])
        XCTAssertEqual(transport.calls.last?.request.path, "/v1/media")
        XCTAssertEqual(try JSONDecoder().decode(YapMediaUploadRequest.self, from: try XCTUnwrap(transport.calls.last?.request.body)), upload)

        // Nothing answers: unreachable, and the photo stays pending.
        let dead = ScriptedTransport { _ in throw YapPeerSyncError.timedOut }
        let none = await YapVisualMediaClient(transport: dead).upload(upload, candidates: [away, home], token: "tok")
        XCTAssertEqual(none.outcome, .unreachable)
        XCTAssertNil(none.reached)
        XCTAssertEqual(dead.calls.count, 2)
        let nowhere = await YapVisualMediaClient(transport: dead).upload(upload, candidates: [], token: "tok")
        XCTAssertEqual(nowhere.outcome, .unreachable)
    }

    func testALockedVaultStopsAtTheMacThatSaidSo() async {
        let first = YapSyncEndpoint(host: "studio.local", port: 48_391)
        let second = YapSyncEndpoint(host: "100.64.0.2", port: 48_391)
        let transport = ScriptedTransport { _ in
            YapHTTPResponse(status: 200, body: Data(#"{"saved":false,"vaultLocked":true}"#.utf8))
        }
        let upload = YapMediaUploadRequest(moment: moment(), jpegData: bytes(8))
        let result = await YapVisualMediaClient(transport: transport).upload(upload, candidates: [first, second], token: "tok")
        XCTAssertEqual(result.outcome, .vaultLocked)
        XCTAssertEqual(result.reached, first)
        // The Mac answered: the other address is the same Mac and is not asked.
        XCTAssertEqual(transport.calls.count, 1)
    }

    func testARequestOverTheMacsLimitIsNeverSent() async throws {
        let transport = ScriptedTransport { _ in YapHTTPResponse(status: 200, body: Data(#"{"saved":true}"#.utf8)) }
        let huge = YapMediaUploadRequest(moment: moment(), jpegData: bytes(1_700_000))
        let outcome = try await YapVisualMediaClient(transport: transport)
            .upload(huge, to: YapSyncEndpoint(host: "studio.local", port: 48_391), token: "tok")
        XCTAssertEqual(outcome, .rejected(reason: "tooLarge"))
        XCTAssertTrue(transport.calls.isEmpty)
    }

    func testTheUploadLogSaysNothingThatWasWrittenOrSaid() {
        let secret = moment(.whiteboard, ocr: "ACQUISITION TARGET NORTHWIND", caption: "Board only", cover: true)
        let fields = YapMediaUploadLog.fields(moment: secret, bytes: 412_345, outcome: .saved, milliseconds: 180)
        let values = Dictionary(uniqueKeysWithValues: fields.map { ($0.key, $0.value) })
        XCTAssertEqual(fields.map(\.key), ["kind", "bytes", "ocr_chars", "caption_chars", "cover", "saved", "outcome", "ms"])
        XCTAssertEqual(values["kind"] as? String, "whiteboard")
        XCTAssertEqual(values["bytes"] as? Int, 412_345)
        XCTAssertEqual(values["ocr_chars"] as? Int, 28)
        XCTAssertEqual(values["caption_chars"] as? Int, 10)
        XCTAssertEqual(values["saved"] as? Bool, true)

        let line = fields.map { "\($0.key)=\($0.value.map { "\($0)" } ?? "")" }.joined(separator: " ")
        for word in ["NORTHWIND", "ACQUISITION", "Board only", secret.imageFilename, secret.id.uuidString] {
            XCTAssertFalse(line.contains(word), "\(word) is in the log line: \(line)")
        }
        XCTAssertTrue(line.hasPrefix("kind=whiteboard bytes=412345 ocr_chars=28 "), line)

        let locked = YapMediaUploadLog.fields(moment: secret, bytes: 1, outcome: .vaultLocked)
        let lockedValues = Dictionary(uniqueKeysWithValues: locked.map { ($0.key, $0.value) })
        XCTAssertEqual(lockedValues["saved"] as? Bool, false)
        XCTAssertEqual(lockedValues["outcome"] as? String, "vault_locked")
    }
}

// MARK: - Test Doubles

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private final class MomentBox: @unchecked Sendable {
    private let lock = NSLock()
    private var moments: [YapVisualMoment]

    init(_ moments: [YapVisualMoment]) {
        self.moments = moments
    }

    var value: [YapVisualMoment] {
        get {
            lock.lock()
            defer { lock.unlock() }
            return moments
        }
        set {
            lock.lock()
            moments = newValue
            lock.unlock()
        }
    }
}
