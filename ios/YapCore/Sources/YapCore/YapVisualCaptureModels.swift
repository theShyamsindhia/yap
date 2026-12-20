import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(ImageIO)
import ImageIO
#endif

// Visual Moments: a photo of a whiteboard, a slide or a moment, taken in Yap.
//
//   Record      `YapVisualMoment`, kept by `YapSharedStore` next to turns and bookmarks
//   Photo       `visual-moments/<id>.jpg` in the App Group: at most 1600 pixels on the long
//               edge, JPEG quality 0.80, never over 1 MB, with no location or camera metadata
//   Text        read off the photo on this iPhone (Apple Vision, in the `YapVision` target)
//   Catch-Up    a photo's text and voice caption join Quick Catch-Up (`YapVisualCatchUp`)
//   Vibes       a photo chosen as the day's cover becomes that day's album art
//   Mac         `POST /v1/media`, `Authorization: Bearer <token>` (`YapVisualMediaClient`)
//
// With Privacy Lock on, nothing that was written in a photo or said about it is shown: not
// in Catch-Up, and not as a day's cover when the photo has writing in it.

// MARK: - Model

public enum YapVisualMomentKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case whiteboard
    case slide
    case ambientPhoto
    case dayCover

    public var id: String { rawValue }

    /// The pill on a photo in the timeline.
    public var displayLabel: String {
        switch self {
        case .whiteboard: return "Whiteboard"
        case .slide: return "Slide"
        case .ambientPhoto: return "Photo"
        case .dayCover: return "Cover"
        }
    }

    public var symbolName: String {
        switch self {
        case .whiteboard: return "pencil.and.scribble"
        case .slide: return "rectangle.on.rectangle"
        case .ambientPhoto: return "photo"
        case .dayCover: return "sparkles"
        }
    }

    /// Whether Yap reads the text in a photo of this kind. A cover is a picture, not a note.
    public var readsText: Bool {
        self != .dayCover
    }

    /// A photo of something written down for a room to read.
    public var isMeetingMaterial: Bool {
        self == .whiteboard || self == .slide
    }

    /// An unknown kind from a newer build is still a photo.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = YapVisualMomentKind(rawValue: raw) ?? .ambientPhoto
    }
}

public struct YapVisualMoment: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var capturedAt: Date
    public var kind: YapVisualMomentKind
    /// `<id>.jpg` inside `visual-moments/`. Never a path.
    public var imageFilename: String
    /// `yyyy-MM-dd` on this iPhone when the photo was taken.
    public var dateKey: String
    /// The meeting that was being recorded.
    public var meetingId: UUID?
    /// What the user said about the photo.
    public var caption: String?
    /// What Yap read in it.
    public var ocrText: String?
    public var useAsDayCover: Bool
    public var dominantPalette: YapVibesPalette?
    /// When the paired Mac saved this version of the moment. `nil` while it still has to go.
    public var syncedToMacAt: Date?

    public init(
        id: UUID = UUID(),
        capturedAt: Date = Date(),
        kind: YapVisualMomentKind,
        imageFilename: String? = nil,
        dateKey: String? = nil,
        meetingId: UUID? = nil,
        caption: String? = nil,
        ocrText: String? = nil,
        useAsDayCover: Bool = false,
        dominantPalette: YapVibesPalette? = nil,
        syncedToMacAt: Date? = nil,
        calendar: Calendar = .current
    ) {
        self.id = id
        self.capturedAt = capturedAt
        self.kind = kind
        self.imageFilename = imageFilename ?? Self.imageFilename(for: id)
        self.dateKey = dateKey ?? YapVibesDates.dayKey(for: capturedAt, calendar: calendar)
        self.meetingId = meetingId
        self.caption = caption
        self.ocrText = ocrText
        self.useAsDayCover = useAsDayCover
        self.dominantPalette = dominantPalette
        self.syncedToMacAt = syncedToMacAt
    }

    /// A record with a field missing or unreadable keeps the rest.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        capturedAt = try c.decode(Date.self, forKey: .capturedAt)
        kind = (try? c.decodeIfPresent(YapVisualMomentKind.self, forKey: .kind)) ?? .ambientPhoto
        let filename = c.yapString(.imageFilename) ?? ""
        imageFilename = Self.isValidImageFilename(filename) ? filename : Self.imageFilename(for: id)
        dateKey = c.yapString(.dateKey) ?? YapVibesDates.dayKey(for: capturedAt, calendar: .current)
        meetingId = try? c.decodeIfPresent(UUID.self, forKey: .meetingId)
        caption = c.yapString(.caption)
        ocrText = c.yapString(.ocrText)
        useAsDayCover = c.yapBool(.useAsDayCover) ?? false
        dominantPalette = try? c.decodeIfPresent(YapVibesPalette.self, forKey: .dominantPalette)
        syncedToMacAt = try? c.decodeIfPresent(Date.self, forKey: .syncedToMacAt)
    }

    public static func imageFilename(for id: UUID) -> String {
        "\(id.uuidString.lowercased()).jpg"
    }

    /// A UUID and `.jpg`, nothing else: no slash, no dot-dot. Anything else never becomes
    /// part of a file path.
    public static func isValidImageFilename(_ filename: String) -> Bool {
        guard filename.hasSuffix(".jpg"), filename.utf8.count == 40 else { return false }
        return UUID(uuidString: String(filename.dropLast(4))) != nil
    }

    public var trimmedCaption: String? {
        Self.nonEmpty(caption)
    }

    public var trimmedOCRText: String? {
        Self.nonEmpty(ocrText)
    }

    /// There is something to read: a caption, or text in the photo.
    public var hasText: Bool {
        trimmedCaption != nil || trimmedOCRText != nil
    }

    /// The photo itself shows words, so Privacy Lock keeps it off a day's cover.
    public var showsWriting: Bool {
        kind.isMeetingMaterial || trimmedOCRText != nil
    }

    public var isSyncedToMac: Bool {
        syncedToMacAt != nil
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

// MARK: - Text Read Off a Photo

/// One line of text found in a photo, where it was found. Coordinates run from 0 to 1 with
/// the origin at the bottom left, as Vision reports them.
public struct YapRecognizedTextLine: Equatable, Sendable {
    public var text: String
    public var confidence: Double
    public var minX: Double
    public var midY: Double
    public var height: Double

    public init(text: String, confidence: Double = 1, minX: Double = 0, midY: Double = 0, height: Double = 0) {
        self.text = text
        self.confidence = confidence
        self.minX = minX
        self.midY = midY
        self.height = height
    }
}

public enum YapVisualOCRText {
    /// The most text kept for one photo.
    public static let maxCharacters = 6_000
    /// A line the recognizer was less sure of than this is left out.
    public static let minimumConfidence = 0.3

    /// The lines in reading order: top to bottom, and left to right where two share a row.
    /// `nil` when nothing readable was found.
    public static func assemble(_ lines: [YapRecognizedTextLine]) -> String? {
        let kept = lines
            .filter { $0.confidence >= minimumConfidence }
            .sorted { $0.midY != $1.midY ? $0.midY > $1.midY : $0.minX < $1.minX }

        var rows: [[YapRecognizedTextLine]] = []
        for line in kept {
            if let last = rows.last, let anchor = last.first,
               abs(anchor.midY - line.midY) < 0.5 * max(0.004, min(anchor.height, line.height)) {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        let text = rows
            .map { row in row.sorted { $0.minX < $1.minX }.map(\.text).joined(separator: " ") }
            .joined(separator: "\n")
        return clean(text)
    }

    /// One trimmed line per line, blank lines gone, at most `maxCharacters`.
    public static func clean(_ text: String?) -> String? {
        guard let text else { return nil }
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }
        let joined = String(lines.joined(separator: "\n").prefix(maxCharacters))
        return joined.isEmpty ? nil : joined
    }

    /// The first `limit` lines that say something, each once, with their bullet marks and
    /// numbering removed: "• Ship Friday" and "2) Ship Friday" both read "Ship Friday".
    public static func keyLines(_ text: String, limit: Int) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = strippingListMarker(raw.trimmingCharacters(in: .whitespaces))
            guard line.unicodeScalars.filter({ CharacterSet.alphanumerics.contains($0) }).count >= 2 else { continue }
            guard seen.insert(line.lowercased()).inserted else { continue }
            result.append(line)
            if result.count >= limit { break }
        }
        return result
    }

    /// One line for a card in the timeline.
    public static func preview(_ text: String, lines: Int = 3, limit: Int = 160) -> String {
        shortened(keyLines(text, limit: lines).joined(separator: " · "), limit: limit)
    }

    static func shortened(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let cut = text.prefix(max(1, limit - 3))
        if let lastSpace = cut.lastIndex(of: " ") {
            return String(cut[..<lastSpace]) + "…"
        }
        return String(cut) + "…"
    }

    private static let listMarkers = CharacterSet(charactersIn: "•·-–—*▪◦○●■□>→✓✔☐☑")

    private static func strippingListMarker(_ line: String) -> String {
        var rest = Substring(line)
        // "1." and "2)" at the start of a line are numbering.
        let digits = rest.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 2 {
            let after = rest.dropFirst(digits.count)
            if let mark = after.first, mark == "." || mark == ")", after.dropFirst().first?.isWhitespace == true {
                rest = after.dropFirst()
            }
        }
        while let first = rest.unicodeScalars.first,
              listMarkers.contains(first) || CharacterSet.whitespaces.contains(first) {
            rest = rest.dropFirst()
        }
        return String(rest).trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - Quick Catch-Up

/// What a photo adds to Quick Catch-Up: one bullet for what was on the whiteboard or the
/// slide, and what was said about it.
///
/// `YapQuickRecapEngine` calls this only when Privacy Lock is off. Locked, it never asks
/// for the photos at all.
public enum YapVisualCatchUp {
    /// Out of the four bullets a summary has, at most this many are about photos.
    public static let maxBullets = 2
    public static let bulletLength = 135
    static let linesPerBullet = 4

    /// The photos taken within `[now - window, now]` that have something to read, oldest first.
    public static func recent(
        _ moments: [YapVisualMoment],
        window: YapCatchUpWindow,
        now: Date
    ) -> [YapVisualMoment] {
        let cutoff = now.addingTimeInterval(-window.seconds)
        return moments
            .filter { $0.capturedAt >= cutoff && $0.capturedAt <= now.addingTimeInterval(2) && $0.hasText }
            .sorted { $0.capturedAt != $1.capturedAt ? $0.capturedAt < $1.capturedAt : $0.id.uuidString < $1.id.uuidString }
    }

    /// "Whiteboard: Launch plan · Ship Friday · QA sign-off", or `nil` for a photo with
    /// nothing to read.
    public static func bullet(for moment: YapVisualMoment) -> String? {
        let lines = moment.trimmedOCRText.map { YapVisualOCRText.keyLines($0, limit: linesPerBullet) } ?? []
        let written = lines.joined(separator: " · ")
        let said = moment.trimmedCaption?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
        let body: String
        switch (said.isEmpty, written.isEmpty) {
        case (true, true): return nil
        case (false, true): body = said
        case (true, false): body = written
        case (false, false): body = "\(said) — \(written)"
        }
        let label = moment.kind.displayLabel
        return "\(label): \(YapVisualOCRText.shortened(body, limit: bulletLength - label.count - 2))"
    }

    /// The photos that get a bullet: the newest `maxBullets`, oldest first.
    static func featured(_ recent: [YapVisualMoment]) -> [(moment: YapVisualMoment, bullet: String)] {
        let withBullets = recent.compactMap { moment in bullet(for: moment).map { (moment, $0) } }
        return Array(withBullets.suffix(maxBullets))
    }

    /// "1 whiteboard", "2 slides", "3 visual notes".
    public static func countLabel(_ moments: [YapVisualMoment]) -> String {
        let count = moments.count
        let kinds = Set(moments.map(\.kind))
        guard kinds.count == 1, let kind = kinds.first else {
            return count == 1 ? "1 visual note" : "\(count) visual notes"
        }
        let noun: String
        switch kind {
        case .whiteboard: noun = "whiteboard"
        case .slide: noun = "slide"
        case .ambientPhoto, .dayCover: noun = "photo"
        }
        return count == 1 ? "1 \(noun)" : "\(count) \(noun)s"
    }

    /// Adds the photos' bullets to a summary of the turns. `recent` is what `recent(_:window:now:)`
    /// returned. The summary keeps four bullets at most.
    public static func folding(
        _ recent: [YapVisualMoment],
        into summary: YapCatchUpSummary,
        bulletLimit: Int = 4
    ) -> YapCatchUpSummary {
        // A locked summary stays empty whatever it is handed.
        guard !summary.isPrivacyLocked else { return summary }
        let picked = featured(recent)
        guard !picked.isEmpty else { return summary }

        var folded = summary
        let spoken = summary.bullets.prefix(max(0, bulletLimit - picked.count))
        folded.bullets = Array(spoken) + picked.map(\.bullet)
        let label = countLabel(recent)
        if summary.turnCount == 0 {
            folded.headline = "Visual notes · \(label)"
            if let last = picked.last?.moment.capturedAt {
                let formatter = DateFormatter()
                formatter.timeStyle = .short
                formatter.dateStyle = .none
                folded.timeSpanDescription = "Last \(summary.window.shortLabel) · \(formatter.string(from: last))"
            }
        } else {
            folded.headline = "\(summary.headline) · \(label)"
        }
        return folded
    }

    static func hash(_ recent: [YapVisualMoment], into hasher: inout Hasher) {
        hasher.combine(recent.count)
        for moment in recent {
            hasher.combine(moment.id)
            hasher.combine(moment.kind)
            hasher.combine(moment.caption)
            hasher.combine(moment.ocrText)
        }
    }
}

// MARK: - Persistence

public extension YapSharedStore {
    static let visualMomentsDirectoryName = "visual-moments"
    /// The most photos kept. Past it the oldest go, and a day's cover goes last.
    static let visualMomentLimit = 240
    static let visualMomentByteLimit = 160 * 1024 * 1024

    /// Where the photos are: `visual-moments/` in the shared container.
    var visualMomentsDirectory: URL {
        containerURL.appendingPathComponent(Self.visualMomentsDirectoryName, isDirectory: true)
    }

    /// The file a photo is in. `nil` for a name that is not a photo's.
    func visualMomentImageURL(filename: String) -> URL? {
        guard YapVisualMoment.isValidImageFilename(filename) else { return nil }
        return visualMomentsDirectory.appendingPathComponent(filename, isDirectory: false)
    }

    func visualMomentImageURL(for moment: YapVisualMoment) -> URL? {
        visualMomentImageURL(filename: moment.imageFilename)
    }

    func visualMomentImageData(for moment: YapVisualMoment) -> Data? {
        visualMomentImageURL(for: moment).flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
    }

    /// Oldest first, like turns.
    func loadVisualMoments() -> [YapVisualMoment] {
        loadVisualMomentRecords().sorted {
            $0.capturedAt != $1.capturedAt ? $0.capturedAt < $1.capturedAt : $0.id.uuidString < $1.id.uuidString
        }
    }

    /// Photos the paired Mac does not have yet, or has an older version of. Oldest first.
    func pendingVisualMoments() -> [YapVisualMoment] {
        loadVisualMoments().filter { !$0.isSyncedToMac }
    }

    /// Saves a photo and its record. The photo is written first, so a record never points at
    /// a file that is not there. Returns `false` when the photo could not be written.
    @discardableResult
    func addVisualMoment(_ moment: YapVisualMoment, jpegData: Data) -> Bool {
        guard !jpegData.isEmpty, let url = visualMomentImageURL(for: moment) else { return false }
        do {
            try FileManager.default.createDirectory(at: visualMomentsDirectory, withIntermediateDirectories: true)
            try jpegData.write(to: url, options: .atomic)
        } catch {
            return false
        }
        var moments = loadVisualMomentRecords().filter { $0.id != moment.id }
        moments.append(moment)
        saveVisualMomentRecords(Self.keepingOneCoverADay(moments, preferring: moment))
        pruneVisualMoments(keeping: moment.id)
        return true
    }

    /// Replaces the record with the same id. Returns `false` when there is none.
    @discardableResult
    func updateVisualMoment(_ moment: YapVisualMoment) -> Bool {
        var moments = loadVisualMomentRecords()
        guard let index = moments.firstIndex(where: { $0.id == moment.id }) else { return false }
        moments[index] = moment
        saveVisualMomentRecords(Self.keepingOneCoverADay(moments, preferring: moment))
        return true
    }

    /// Changes one record in place. What the Mac has is then out of date, so the moment is
    /// sent again, unless `keepsSyncState` says the change is not one the Mac needs.
    @discardableResult
    func updateVisualMoment(
        id: UUID,
        keepsSyncState: Bool = false,
        _ change: (inout YapVisualMoment) -> Void
    ) -> YapVisualMoment? {
        guard var moment = loadVisualMomentRecords().first(where: { $0.id == id }) else { return nil }
        let before = moment
        change(&moment)
        guard moment != before else { return moment }
        if !keepsSyncState {
            moment.syncedToMacAt = nil
        }
        updateVisualMoment(moment)
        return moment
    }

    /// The Mac answered `saved`. Left alone when the moment was changed while the upload
    /// was under way: that newer version still has to go.
    func markVisualMomentSynced(_ uploaded: YapVisualMoment, at date: Date = Date()) {
        var moments = loadVisualMomentRecords()
        guard let index = moments.firstIndex(where: { $0.id == uploaded.id }) else { return }
        var current = moments[index]
        var sent = uploaded
        current.syncedToMacAt = nil
        sent.syncedToMacAt = nil
        guard current == sent else { return }
        moments[index].syncedToMacAt = date
        saveVisualMomentRecords(moments)
    }

    /// Unpaired: whichever Mac is paired next has none of the photos, so all of them are
    /// pending again.
    func resetVisualMomentSync() {
        let moments = loadVisualMomentRecords()
        guard moments.contains(where: \.isSyncedToMac) else { return }
        saveVisualMomentRecords(moments.map { moment in
            var moment = moment
            moment.syncedToMacAt = nil
            return moment
        })
    }

    /// Removes the record and deletes its photo.
    func deleteVisualMoment(id: UUID) {
        var moments = loadVisualMomentRecords()
        let removed = moments.filter { $0.id == id }
        guard !removed.isEmpty else { return }
        moments.removeAll { $0.id == id }
        saveVisualMomentRecords(moments)
        removed.forEach(removeVisualMomentImage)
    }

    func clearVisualMoments() {
        saveVisualMomentRecords([])
        try? FileManager.default.removeItem(at: visualMomentsDirectory)
    }

    /// How much room the photos take.
    func visualMomentBytes() -> Int {
        visualMomentFiles().reduce(0) { $0 + $1.bytes }
    }

    /// Keeps at most `maxCount` photos and `maxBytes` of them. The ones taken longest ago go
    /// first; a photo that is a day's cover outlasts the ones that are not, and `kept` always
    /// stays. Files in the directory that no record names are removed too. Returns the ids
    /// of the moments that were removed.
    @discardableResult
    func pruneVisualMoments(
        keeping kept: UUID? = nil,
        maxCount: Int = YapSharedStore.visualMomentLimit,
        maxBytes: Int = YapSharedStore.visualMomentByteLimit
    ) -> [UUID] {
        let moments = loadVisualMomentRecords()
        let files = visualMomentFiles()
        let sizes = Dictionary(files.map { ($0.name, $0.bytes) }, uniquingKeysWith: { first, _ in first })

        // Most worth keeping first: the one just saved, then covers, then the newest.
        let ranked = moments.sorted { a, b in
            if (a.id == kept) != (b.id == kept) { return a.id == kept }
            if a.useAsDayCover != b.useAsDayCover { return a.useAsDayCover }
            if a.capturedAt != b.capturedAt { return a.capturedAt > b.capturedAt }
            return a.id.uuidString < b.id.uuidString
        }
        var survivors = Set<UUID>()
        var removed: [YapVisualMoment] = []
        var bytes = 0
        for moment in ranked {
            let size = sizes[moment.imageFilename] ?? 0
            let fits = survivors.count < max(0, maxCount) && bytes + size <= max(0, maxBytes)
            if moment.id == kept || fits {
                survivors.insert(moment.id)
                bytes += size
            } else {
                removed.append(moment)
            }
        }
        if !removed.isEmpty {
            saveVisualMomentRecords(moments.filter { survivors.contains($0.id) })
        }
        let named = Set(moments.filter { survivors.contains($0.id) }.map(\.imageFilename))
        for file in files where !named.contains(file.name) {
            try? FileManager.default.removeItem(at: visualMomentsDirectory.appendingPathComponent(file.name))
        }
        return removed.map(\.id)
    }

    private func removeVisualMomentImage(_ moment: YapVisualMoment) {
        guard let url = visualMomentImageURL(for: moment) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func visualMomentFiles() -> [(name: String, bytes: Int)] {
        let keys: [URLResourceKey] = [.fileSizeKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: visualMomentsDirectory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        )) ?? []
        return urls.map { url in
            (url.lastPathComponent, (try? url.resourceValues(forKeys: Set(keys)))?.fileSize ?? 0)
        }
    }

    /// A day has one cover. When `preferred` is one, it replaces any other on its day;
    /// otherwise the newest of a day's covers stays.
    private static func keepingOneCoverADay(
        _ moments: [YapVisualMoment],
        preferring preferred: YapVisualMoment
    ) -> [YapVisualMoment] {
        var winners: [String: YapVisualMoment] = [:]
        for moment in moments where moment.useAsDayCover {
            guard let current = winners[moment.dateKey] else {
                winners[moment.dateKey] = moment
                continue
            }
            let momentWins: Bool
            if moment.id == preferred.id {
                momentWins = true
            } else if current.id == preferred.id {
                momentWins = false
            } else {
                momentWins = moment.capturedAt > current.capturedAt
            }
            if momentWins { winners[moment.dateKey] = moment }
        }
        return moments.map { moment in
            guard moment.useAsDayCover, winners[moment.dateKey]?.id != moment.id else { return moment }
            var demoted = moment
            demoted.useAsDayCover = false
            // The Mac has to hear that this photo is no longer the cover.
            demoted.syncedToMacAt = nil
            return demoted
        }
    }
}

// MARK: - Real-Photo Day Covers

public extension YapLocalVibesBuilder {
    /// Puts the photos chosen as covers on their days, so the Vibes tab shows them at once,
    /// with or without a Mac.
    ///
    /// The photo and its colors replace the day's own. A day with nothing else in it still
    /// gets its cover. Days are counted in `calendar`, which is the Mac's time zone when
    /// there is a Mac, so a cover lands on the same day the Mac files it under.
    ///
    /// With Privacy Lock on, a photo with writing in it is not shown: the day keeps its
    /// colors and loses the picture and the caption.
    static func applyingDayCovers(
        to snapshot: YapVibesSnapshot,
        moments: [YapVisualMoment],
        privacyLockEnabled: Bool,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> YapVibesSnapshot {
        var copy = snapshot
        // Only this function names a local cover.
        copy.days = copy.days.map { day in
            var day = day
            day.localCoverFilename = nil
            return day
        }

        let today = calendar.startOfDay(for: now)
        let window = Set((0..<dayLimit).compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: today).map {
                YapVibesDates.dayKey(for: $0, calendar: calendar)
            }
        })
        var covers: [String: YapVisualMoment] = [:]
        for moment in moments where moment.useAsDayCover {
            let key = YapVibesDates.dayKey(for: moment.capturedAt, calendar: calendar)
            guard window.contains(key) else { continue }
            if let current = covers[key], current.capturedAt >= moment.capturedAt { continue }
            covers[key] = moment
        }
        guard !covers.isEmpty else { return copy }

        for (key, moment) in covers {
            let hidden = privacyLockEnabled && moment.showsWriting
            var day: YapVibesDay
            if let index = copy.days.firstIndex(where: { $0.date == key }) {
                day = copy.days.remove(at: index)
            } else {
                let date = YapVibesDates.date(fromDayKey: key, calendar: calendar)
                day = YapVibesDay(
                    date: key,
                    title: date.map { YapVibesDates.dayTitle(for: $0, calendar: calendar) } ?? key
                )
            }
            if let palette = moment.dominantPalette {
                day.palette = palette
            }
            if !hidden {
                day.localCoverFilename = moment.imageFilename
                if day.caption == nil, !privacyLockEnabled {
                    day.caption = moment.trimmedCaption.map { line($0, limit: highlightLength) }
                }
            }
            copy.days.append(day)
        }
        copy.days.sort { $0.date > $1.date }
        copy.days = Array(copy.days.prefix(dayLimit))
        return copy
    }
}

// MARK: - Photo Processing

#if canImport(ImageIO) && canImport(CoreGraphics)
/// Turns what the camera took into the photo Yap keeps, and reads its colors.
public enum YapVisualImageProcessor {
    /// The long edge of a stored photo, in pixels.
    public static let maxLongEdge = 1_600
    public static let jpegQuality = 0.80
    /// No stored photo is larger. Its Base64 then fits the Mac's 2 MB request limit with
    /// room for the text.
    public static let maxBytes = 1_000_000

    public struct Prepared: Equatable, Sendable {
        public var jpegData: Data
        public var pixelWidth: Int
        public var pixelHeight: Int
    }

    private static let fallbackEdges = [1_600, 1_280, 1_024, 800]
    private static let fallbackQualities = [0.80, 0.70, 0.60, 0.50, 0.40]

    /// From the camera's own file (HEIC or JPEG): turned upright, scaled down to
    /// `maxLongEdge`, and encoded again as JPEG at `jpegQuality`. Encoding from pixels
    /// leaves the location and camera metadata behind. A photo that is still over
    /// `maxBytes` is compressed harder, then made smaller, until it fits.
    public static func prepare(imageData: Data) -> Prepared? {
        guard !imageData.isEmpty,
              let source = CGImageSourceCreateWithData(
                  imageData as CFData, [kCGImageSourceShouldCache: false] as CFDictionary
              ),
              CGImageSourceGetCount(source) > 0 else { return nil }
        return fit { edge in
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: edge,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
    }

    /// As above, for an image that is already decoded and upright.
    public static func prepare(cgImage: CGImage) -> Prepared? {
        fit { edge in scaled(cgImage, longEdge: edge) }
    }

    private static func fit(_ image: (Int) -> CGImage?) -> Prepared? {
        for edge in fallbackEdges {
            guard let scaled = image(edge) else { return nil }
            for quality in fallbackQualities {
                guard let data = jpegData(scaled, quality: quality) else { continue }
                if data.count <= maxBytes {
                    return Prepared(jpegData: data, pixelWidth: scaled.width, pixelHeight: scaled.height)
                }
            }
        }
        // Nothing fit. Not something a photo does at 800 pixels; refuse it instead of
        // storing more than the limit.
        return nil
    }

    public static func jpegData(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        let options = [kCGImageDestinationLossyCompressionQuality: min(1, max(0, quality))] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// Decoded at most `maxPixel` on the long edge, upright. For thumbnails and for reading.
    public static func decode(_ data: Data, maxPixel: Int = maxLongEdge) -> CGImage? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixel),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func scaled(_ image: CGImage, longEdge: Int) -> CGImage? {
        let long = max(image.width, image.height)
        guard long > longEdge, long > 0 else { return image }
        let scale = Double(longEdge) / Double(long)
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    // MARK: Colors

    /// The photo's own colors for its Vibes card: the color there is most of, the most vivid
    /// one, and the most common of the rest.
    ///
    /// Worked out from a 40 × 40 copy of the photo sorted into a histogram of 512 bins, so
    /// it takes about a millisecond and always gives the same answer for the same photo.
    public static func palette(jpegData: Data) -> YapVibesPalette? {
        decode(jpegData, maxPixel: 160).flatMap(palette(cgImage:))
    }

    public static func palette(cgImage: CGImage) -> YapVibesPalette? {
        let side = 40
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                      data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                      bytesPerRow: side * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                  ) else { return false }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }

        struct Bin {
            var count = 0
            var r = 0.0
            var g = 0.0
            var b = 0.0

            var color: YapVibesRGBColor {
                let n = Double(max(1, count))
                return YapVibesRGBColor(r: r / n, g: g / n, b: b / n)
            }
        }
        var bins = [Bin](repeating: Bin(), count: 512)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let r = pixels[index], g = pixels[index + 1], b = pixels[index + 2]
            let bin = (Int(r >> 5) << 6) | (Int(g >> 5) << 3) | Int(b >> 5)
            bins[bin].count += 1
            bins[bin].r += Double(r) / 255
            bins[bin].g += Double(g) / 255
            bins[bin].b += Double(b) / 255
        }
        // Most pixels first; the bin number settles a tie, so the answer never changes.
        let filled = bins.enumerated()
            .filter { $0.element.count > 0 }
            .sorted { $0.element.count != $1.element.count ? $0.element.count > $1.element.count : $0.offset < $1.offset }
            .map(\.element)
        // One color that happens to sit on the edge between two bins is still one color:
        // bins that are nearly the same are counted together.
        var merged: [Bin] = []
        for bin in filled {
            if let index = merged.firstIndex(where: { distance($0.color, bin.color) < 0.1 }) {
                merged[index].count += bin.count
                merged[index].r += bin.r
                merged[index].g += bin.g
                merged[index].b += bin.b
            } else {
                merged.append(bin)
            }
        }
        let ranked = merged.enumerated()
            .sorted { $0.element.count != $1.element.count ? $0.element.count > $1.element.count : $0.offset < $1.offset }
            .map(\.element)
        guard let first = ranked.first else { return nil }
        let dominant = first.color

        // The accent is the most vivid color that is clearly not the dominant one. It has to
        // cover a little of the photo to count: one stray pixel is not an accent.
        let floor = max(2, side * side / 400)
        var vivid: YapVibesRGBColor?
        var best = 0.25
        for bin in ranked.dropFirst() where bin.count >= floor {
            let color = bin.color
            guard distance(color, dominant) >= 0.18 else { continue }
            let score = vividness(color) * (1 + log2(Double(bin.count)))
            if score > best {
                best = score
                vivid = color
            }
        }
        // The secondary is the most common color that is neither of those two.
        let common = ranked.dropFirst().first { bin in
            let color = bin.color
            guard distance(color, dominant) >= 0.22 else { return false }
            return vivid.map { distance(color, $0) >= 0.12 } ?? true
        }?.color
        let secondary = common ?? shifted(dominant, towardWhite: dominant.luminance < 0.5, amount: 0.32)
        return YapVibesPalette(
            dominant: dominant,
            secondary: secondary,
            accent: vivid ?? shifted(secondary, towardWhite: secondary.luminance < 0.5, amount: 0.28)
        )
    }

    private static func distance(_ a: YapVibesRGBColor, _ b: YapVibesRGBColor) -> Double {
        let dr = a.r - b.r, dg = a.g - b.g, db = a.b - b.b
        return (dr * dr + dg * dg + db * db).squareRoot()
    }

    /// Saturation weighed by brightness: a deep red beats a murky brown.
    private static func vividness(_ color: YapVibesRGBColor) -> Double {
        let high = max(color.r, color.g, color.b)
        let low = min(color.r, color.g, color.b)
        guard high > 0 else { return 0 }
        return (high - low) / high * (0.35 + 0.65 * high)
    }

    private static func shifted(_ color: YapVibesRGBColor, towardWhite: Bool, amount: Double) -> YapVibesRGBColor {
        let target = towardWhite ? 1.0 : 0.0
        return YapVibesRGBColor(
            r: color.r + (target - color.r) * amount,
            g: color.g + (target - color.g) * amount,
            b: color.b + (target - color.b) * amount
        )
    }
}
#endif

// MARK: - Mac Sync (`POST /v1/media`)

/// Body of `POST /v1/media`: one photo and what Yap knows about it, for the paired Mac to
/// keep with the day's Vibes. Timestamps are seconds since 1970, as everywhere in Yap Sync.
public struct YapMediaUploadRequest: Codable, Equatable, Sendable {
    /// Uppercase UUID of the moment. Sending it again replaces what the Mac has.
    public var id: String
    public var capturedAt: Double
    /// `whiteboard`, `slide`, `ambientPhoto` or `dayCover`.
    public var kind: String
    /// `yyyy-MM-dd` on the iPhone when the photo was taken.
    public var dateKey: String
    /// Uppercase UUID of the meeting that was being recorded.
    public var meetingId: String?
    public var caption: String?
    public var ocrText: String?
    public var useAsDayCover: Bool
    public var mimeType: String
    public var imageBase64: String

    public static let jpegMimeType = "image/jpeg"
    /// The Mac reads at most this much of a request (`PhoneSyncProtocol.maxBodyBytes`).
    public static let maxBodyBytes = 2 * 1024 * 1024
    public static let maxCaptionCharacters = 500

    public init(
        id: String,
        capturedAt: Double,
        kind: String,
        dateKey: String,
        meetingId: String? = nil,
        caption: String? = nil,
        ocrText: String? = nil,
        useAsDayCover: Bool = false,
        mimeType: String = YapMediaUploadRequest.jpegMimeType,
        imageBase64: String
    ) {
        self.id = id
        self.capturedAt = capturedAt
        self.kind = kind
        self.dateKey = dateKey
        self.meetingId = meetingId
        self.caption = caption
        self.ocrText = ocrText
        self.useAsDayCover = useAsDayCover
        self.mimeType = mimeType
        self.imageBase64 = imageBase64
    }

    public init(moment: YapVisualMoment, jpegData: Data) {
        self.init(
            id: YapSyncID.string(from: moment.id),
            capturedAt: moment.capturedAt.timeIntervalSince1970,
            kind: moment.kind.rawValue,
            dateKey: moment.dateKey,
            meetingId: moment.meetingId.map(YapSyncID.string(from:)),
            caption: moment.trimmedCaption.map { String($0.prefix(Self.maxCaptionCharacters)) },
            ocrText: moment.trimmedOCRText.map { String($0.prefix(YapVisualOCRText.maxCharacters)) },
            useAsDayCover: moment.useAsDayCover,
            imageBase64: jpegData.base64EncodedString()
        )
    }
}

/// Body the Mac answers `POST /v1/media` with.
public struct YapMediaUploadResponse: Codable, Equatable, Sendable {
    public var saved: Bool
    /// The Mac's vault is locked: it cannot file a photo right now, and will take it later.
    public var vaultLocked: Bool
    /// Why nothing was saved, for example `vaultLocked`.
    public var reason: String?

    public init(saved: Bool, vaultLocked: Bool = false, reason: String? = nil) {
        self.saved = saved
        self.vaultLocked = vaultLocked
        self.reason = reason
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        saved = c.yapBool(.saved) ?? false
        reason = c.yapString(.reason)
        vaultLocked = (c.yapBool(.vaultLocked) ?? false) || reason?.lowercased() == "vaultlocked"
    }
}

/// How sending one photo to the Mac ended.
public enum YapMediaUploadOutcome: Equatable, Sendable {
    /// `200 { "saved": true }`: the Mac has it.
    case saved
    /// The Mac's vault is locked. Nothing is wrong; the photo goes again later.
    case vaultLocked
    /// The Mac answered and did not take it.
    case rejected(reason: String?)
    /// 401 / 403: this iPhone is no longer paired. The next sync deals with that.
    case unauthorized
    /// 404 / 405: a Mac from before photos were synced.
    case unsupported
    /// No address answered.
    case unreachable

    public var didSave: Bool {
        self == .saved
    }

    /// Worth sending the same photo again later.
    public var shouldRetry: Bool {
        switch self {
        case .vaultLocked, .unsupported, .unreachable: return true
        case .saved, .rejected, .unauthorized: return false
        }
    }

    /// For the diagnostic log.
    public var diagnosticName: String {
        switch self {
        case .saved: return "saved"
        case .vaultLocked: return "vault_locked"
        case .rejected: return "rejected"
        case .unauthorized: return "unauthorized"
        case .unsupported: return "unsupported"
        case .unreachable: return "unreachable"
        }
    }
}

public enum YapMediaUploadLog {
    /// What `media.sync` logs about an upload: the kind, sizes and the outcome. Never the
    /// caption, never the text read off the photo, never a file name.
    public static func fields(
        moment: YapVisualMoment,
        bytes: Int,
        outcome: YapMediaUploadOutcome,
        milliseconds: Int? = nil
    ) -> KeyValuePairs<String, Any?> {
        [
            "kind": moment.kind.rawValue,
            "bytes": bytes,
            "ocr_chars": moment.trimmedOCRText?.count ?? 0,
            "caption_chars": moment.trimmedCaption?.count ?? 0,
            "cover": moment.useAsDayCover,
            "saved": outcome.didSave,
            "outcome": outcome.diagnosticName,
            "ms": milliseconds,
        ]
    }
}

/// Sends photos to the paired Mac.
public struct YapVisualMediaClient: Sendable {
    private let transport: YapSyncTransport
    private let timeout: TimeInterval

    /// A photo is over a megabyte of Base64, so it gets longer than a sync does.
    public init(transport: YapSyncTransport, timeout: TimeInterval = 20) {
        self.transport = transport
        self.timeout = timeout
    }

    #if canImport(Network)
    public init(timeout: TimeInterval = 20) {
        self.init(transport: YapNetworkTransport(), timeout: timeout)
    }
    #endif

    public static func httpRequest(token: String, upload: YapMediaUploadRequest) throws -> YapHTTPRequest {
        YapHTTPRequest(
            method: "POST",
            path: "/v1/media",
            headers: ["Authorization": "Bearer \(token)"],
            body: try JSONEncoder().encode(upload)
        )
    }

    /// What the Mac's answer means. Its body is read whatever the status, so a locked vault
    /// is recognized whether it comes as a `200` or as a `423`.
    public static func outcome(for response: YapHTTPResponse) -> YapMediaUploadOutcome {
        let decoded = try? JSONDecoder().decode(YapMediaUploadResponse.self, from: response.body)
        if decoded?.vaultLocked == true {
            return .vaultLocked
        }
        switch response.status {
        case 200..<300:
            guard let decoded else { return .rejected(reason: "badResponse") }
            return decoded.saved ? .saved : .rejected(reason: decoded.reason)
        case 401, 403:
            return .unauthorized
        case 404, 405:
            return .unsupported
        case 423:
            return .vaultLocked
        default:
            return .rejected(reason: decoded?.reason ?? "http_\(response.status)")
        }
    }

    /// One `POST /v1/media` to one address. Throws only when that address could not be
    /// reached, so another can be tried.
    public func upload(
        _ upload: YapMediaUploadRequest,
        to endpoint: YapSyncEndpoint,
        token: String
    ) async throws -> YapMediaUploadOutcome {
        let request = try Self.httpRequest(token: token, upload: upload)
        guard request.body.count <= YapMediaUploadRequest.maxBodyBytes else {
            return .rejected(reason: "tooLarge")
        }
        let response = try await transport.send(request, to: endpoint, timeout: timeout)
        return Self.outcome(for: response)
    }

    /// Tries each address in turn; only an address that cannot be reached moves on to the
    /// next. Returns which one answered.
    public func upload(
        _ upload: YapMediaUploadRequest,
        candidates: [YapSyncEndpoint],
        token: String
    ) async -> (outcome: YapMediaUploadOutcome, reached: YapSyncEndpoint?) {
        for candidate in candidates {
            do {
                return (try await self.upload(upload, to: candidate, token: token), candidate)
            } catch let error as YapPeerSyncError {
                switch error {
                case .unreachable, .timedOut, .invalidEndpoint:
                    continue
                default:
                    return (.rejected(reason: error.diagnosticCode), candidate)
                }
            } catch {
                return (.rejected(reason: nil), candidate)
            }
        }
        return (.unreachable, nil)
    }
}
