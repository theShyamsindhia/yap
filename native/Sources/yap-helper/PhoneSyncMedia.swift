import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Wire format (`POST /v1/media`, shared with the iPhone)

/// Photos a paired iPhone took for this Mac: a whiteboard, a slide, an Ambient photo moment, or a
/// real photo to use as a day's cover. Everything about the endpoint lives in this file. The rest
/// of iPhone Sync only routes to it.
enum PhoneSyncMedia {
    static let path = "/v1/media"
    /// The largest request body this one endpoint takes. Every other endpoint stops at 2 MB.
    static let maxBodyBytes = 10 * 1024 * 1024
    /// The largest image, once decoded from Base64.
    static let maxImageBytes = 6 * 1024 * 1024
    /// The longest Base64 text that can still decode to an image of that size.
    static let maxBase64Length = (maxImageBytes + 2) / 3 * 4
    static let captionLength = 2_000
    static let ocrLength = 20_000
    /// Nothing wider or taller than this is kept. No phone camera comes close.
    static let maxPixelsPerSide = 16_384
    /// How much of one photo's caption and text a catch-up is given.
    static let recapTextLength = 900
    /// A metadata sidecar is never read past this.
    static let sidecarBytes = 256 * 1024
    /// What a decline says when the Ambient Vault keeps a photo out.
    static let vaultLockedReason = "vaultLocked"

    /// `~/Library/Application Support/yap/SyncedMedia/<yyyy-MM-dd>/<ID>.jpg` and `<ID>.json`.
    static var rootDirectory: URL {
        Paths.support.appendingPathComponent("SyncedMedia", isDirectory: true)
    }

    /// How large a request body may be, by the path it is sent to.
    static func bodyLimit(forPath path: String) -> Int {
        path == Self.path ? maxBodyBytes : PhoneSyncProtocol.maxBodyBytes
    }

    /// `raw` as `UUID().uuidString` writes it, or nil when it is not exactly a UUID. A photo's
    /// identifier names its files, so nothing but 32 hex digits and four hyphens gets through.
    static func canonicalID(_ raw: String) -> String? {
        let bytes = Array(raw.utf8)
        guard bytes.count == 36 else { return nil }
        for (index, byte) in bytes.enumerated() {
            let isHyphen = index == 8 || index == 13 || index == 18 || index == 23
            let isHex = (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x46) || (byte >= 0x61 && byte <= 0x66)
            guard isHyphen ? byte == 0x2D : isHex else { return nil }
        }
        return UUID(uuidString: raw)?.uuidString
    }

    /// `yyyy-MM-dd` naming a real day, and nothing else: it names a folder.
    static func isDateKey(_ raw: String) -> Bool {
        let bytes = Array(raw.utf8)
        guard bytes.count == 10 else { return false }
        for (index, byte) in bytes.enumerated() {
            let isHyphen = index == 4 || index == 7
            guard isHyphen ? byte == 0x2D : (byte >= 0x30 && byte <= 0x39) else { return false }
        }
        guard let year = Int(raw.prefix(4)), let month = Int(raw.dropFirst(5).prefix(2)), let day = Int(raw.suffix(2)),
              (2000...2199).contains(year), (1...12).contains(month), day >= 1
        else { return false }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        return day <= [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
    }

    /// A meeting or Ambient session identifier that is safe to look up as a folder name.
    static func sessionComponent(_ raw: String) -> String? {
        guard !raw.isEmpty, raw.utf8.count <= PhoneSyncLimits.identifierLength, !raw.hasPrefix("."), !raw.contains(".."),
              raw.utf8.allSatisfy({ byte in
                  (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                      || byte == 0x2D || byte == 0x5F || byte == 0x2E
              })
        else { return nil }
        return raw
    }

    /// A caption or recognised text fit to keep: no control characters apart from newline and
    /// tab, no blank edges, at most `limit` characters. Nil when nothing is left.
    static func text(_ raw: String?, limit: Int) -> String? {
        guard let raw else { return nil }
        let cleaned = String(PhoneSyncText.pasteable(raw).prefix(limit)).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// The pixel size of an image ImageIO can open, read from its header without decoding it.
    static func pixelSize(of data: Data) -> (width: Int, height: Int)? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
        else { return nil }
        return (width, height)
    }
}

enum PhoneSyncMediaKind: String, Codable, CaseIterable, Sendable {
    case whiteboard
    case slide
    case ambientPhoto
    case dayCover

    /// How a catch-up names one. A day cover is a picture, not something that was shown or said.
    var recapLabel: String? {
        switch self {
        case .whiteboard: return "[Whiteboard]"
        case .slide: return "[Slide]"
        case .ambientPhoto: return "[Photo]"
        case .dayCover: return nil
        }
    }
}

/// What a photo was kept with: a meeting, an Ambient moment, or a day as its cover.
enum PhoneSyncMediaAttachment: String, Codable, Sendable {
    case meeting
    case ambient
    case dayCover
}

/// `POST /v1/media` body.
struct PhoneSyncMediaRequest: Decodable, Sendable {
    var id: String
    /// ISO-8601.
    var capturedAt: String
    /// `whiteboard`, `slide`, `ambientPhoto` or `dayCover`.
    var kind: String
    /// `yyyy-MM-dd`. Left out, the day is worked out from `capturedAt` in this Mac's time zone.
    var dateKey: String?
    /// The meeting or Ambient session the photo belongs to, when the iPhone knows.
    var meetingId: String?
    var caption: String?
    /// Text the iPhone recognised in the photo.
    var ocrText: String?
    /// Also make this photo the day's cover.
    var useAsDayCover: Bool
    /// `image/jpeg` or `image/png`.
    var mimeType: String
    var imageBase64: String

    enum CodingKeys: String, CodingKey {
        case id, capturedAt, kind, dateKey, meetingId, caption, ocrText, useAsDayCover, mimeType, imageBase64
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        capturedAt = try c.decode(String.self, forKey: .capturedAt)
        kind = try c.decode(String.self, forKey: .kind)
        dateKey = try? c.decodeIfPresent(String.self, forKey: .dateKey)
        meetingId = try? c.decodeIfPresent(String.self, forKey: .meetingId)
        caption = try? c.decodeIfPresent(String.self, forKey: .caption)
        ocrText = try? c.decodeIfPresent(String.self, forKey: .ocrText)
        useAsDayCover = (try? c.decodeIfPresent(Bool.self, forKey: .useAsDayCover)) ?? false
        mimeType = try c.decode(String.self, forKey: .mimeType)
        imageBase64 = try c.decode(String.self, forKey: .imageBase64)
    }
}

/// `POST /v1/media` reply. A photo the Ambient Vault keeps out is still a 200: `saved` is false
/// and `reason` says why. Whatever does not apply is left out.
struct PhoneSyncMediaResponse: Codable, Equatable, Sendable {
    /// The identifier as the iPhone sent it.
    var id: String
    var saved: Bool
    /// `vaultLocked`, when the photo was not kept.
    var reason: String?
    /// `meeting`, `ambient` or `dayCover`.
    var attachedTo: String?
    var sessionId: String?
    /// The day's cover as `GET /v1/vibes` lists it and `GET /v1/artwork/<id>` serves it.
    var artworkId: String?
    var artworkEtag: String?
    var dayCoverUpdated: Bool
}

/// `<ID>.json`, beside the photo it describes.
struct PhoneSyncMediaRecord: Codable, Equatable, Sendable {
    var version = 1
    /// Uppercase, as `UUID().uuidString` writes it.
    var id: String
    /// ISO-8601, never later than when the photo arrived.
    var capturedAt: String
    var receivedAt: String
    var kind: String
    var dateKey: String
    var caption: String?
    var ocrText: String?
    var attachedTo: String
    var sessionId: String?
    var useAsDayCover: Bool
    var mimeType: String
    /// The photo's file, in the same folder.
    var fileName: String
    var bytes: Int
    /// The paired iPhone that sent it.
    var deviceId: String?
    /// The day cover made from this photo, in the Home covers folder.
    var dayCoverFileName: String?
}

// MARK: - Checking an upload

struct PhoneSyncMediaRefusal: Error, Equatable, Sendable {
    var status: Int
    var message: String
}

/// A request that passed every check, with its image decoded.
struct PhoneSyncMediaUpload: Sendable {
    /// Uppercase UUID: what the files are named.
    var id: String
    /// The identifier as it was sent, for the reply.
    var echoedID: String
    var capturedAt: Date
    var kind: PhoneSyncMediaKind
    var dateKey: String?
    var meetingId: String?
    var caption: String?
    var ocrText: String?
    var useAsDayCover: Bool
    var format: PhoneSyncArtwork.Format
    var image: Data

    var wantsDayCover: Bool { kind == .dayCover || useAsDayCover }

    static func make(_ body: PhoneSyncMediaRequest, now: Date) -> Result<PhoneSyncMediaUpload, PhoneSyncMediaRefusal> {
        func refuse(_ status: Int, _ message: String) -> Result<PhoneSyncMediaUpload, PhoneSyncMediaRefusal> {
            .failure(PhoneSyncMediaRefusal(status: status, message: message))
        }
        guard let id = PhoneSyncMedia.canonicalID(body.id) else { return refuse(400, "Invalid id") }
        guard let kind = PhoneSyncMediaKind(rawValue: body.kind) else { return refuse(400, "Invalid kind") }
        let declared: PhoneSyncArtwork.Format
        switch body.mimeType {
        case "image/jpeg": declared = .jpeg
        case "image/png": declared = .png
        default: return refuse(400, "Invalid mimeType")
        }
        guard let captured = QuickRecapCollector.parseISO8601(body.capturedAt) else {
            return refuse(400, "Invalid capturedAt")
        }
        var dateKey: String?
        if let given = body.dateKey, !given.isEmpty {
            guard PhoneSyncMedia.isDateKey(given) else { return refuse(400, "Invalid dateKey") }
            dateKey = given
        }
        var meetingId: String?
        if let given = body.meetingId, !given.isEmpty {
            guard let safe = PhoneSyncMedia.sessionComponent(given) else { return refuse(400, "Invalid meetingId") }
            meetingId = safe
        }
        // Checked before decoding, so an oversized image is never held twice.
        guard body.imageBase64.utf8.count <= PhoneSyncMedia.maxBase64Length else {
            return refuse(413, "Image is larger than 6 MB")
        }
        guard let image = Data(base64Encoded: body.imageBase64), !image.isEmpty else {
            return refuse(400, "Invalid imageBase64")
        }
        guard image.count <= PhoneSyncMedia.maxImageBytes else { return refuse(413, "Image is larger than 6 MB") }
        guard let format = PhoneSyncArtwork.format(of: image) else { return refuse(400, "Image is not a JPEG or PNG") }
        guard format == declared else { return refuse(400, "Image does not match mimeType") }
        guard let size = PhoneSyncMedia.pixelSize(of: image) else { return refuse(400, "Image could not be read") }
        guard max(size.width, size.height) <= PhoneSyncMedia.maxPixelsPerSide else {
            return refuse(400, "Image has too many pixels")
        }
        return .success(PhoneSyncMediaUpload(
            id: id, echoedID: body.id,
            // A phone whose clock runs ahead must not plant a photo in the future.
            capturedAt: min(captured, now), kind: kind, dateKey: dateKey, meetingId: meetingId,
            caption: PhoneSyncMedia.text(body.caption, limit: PhoneSyncMedia.captionLength),
            ocrText: PhoneSyncMedia.text(body.ocrText, limit: PhoneSyncMedia.ocrLength),
            useAsDayCover: body.useAsDayCover, format: format, image: image))
    }
}

// MARK: - Where photos are kept

/// Everything an upload reads and writes, and what it must not. The defaults treat the Ambient
/// Vault as locked, so until the app says otherwise no Ambient photo is kept.
struct PhoneSyncMediaEnvironment: Sendable {
    /// A meeting being recorded, or the open Ambient episode.
    struct Session: Equatable, Sendable {
        var id: String
        var startedAt: Date
    }

    var root: URL = PhoneSyncMedia.rootDirectory
    var meetingsRoot: URL = MeetingStore.rootDirectory
    var homeCovers: URL = PhoneSyncVibes.coversDirectory("home")
    /// The Ambient Vault is on, or the live Ambient session reports it locked.
    var ambientVaultLocked = true
    var activeMeeting: Session?
    var liveAmbient: Session?
    var calendar: Calendar = .current
    var isSessionEncrypted: @Sendable (URL) -> Bool = { AmbientVault.isSessionEncrypted(in: $0) }
    /// A photo became the cover of this day. Called off the main thread.
    var dayCoverChanged: @Sendable (String) -> Void = { _ in }
}

enum PhoneSyncMediaFiles {
    /// True when `url` is a folder of this Mac's own, made if it was missing. A link to somewhere
    /// else is not one, whatever it points at.
    static func ensureDirectory(_ url: URL, isPrivate: Bool = true) -> Bool {
        if PhoneSyncFileStamp.isDirectory(url) { return true }
        var info = stat()
        guard lstat(url.path, &info) != 0 else { return false }
        try? FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: isPrivate ? [.posixPermissions: 0o700] : nil)
        return PhoneSyncFileStamp.isDirectory(url)
    }

    /// Replaces `url` with `data`: atomic, private (0600), and never over anything but a file.
    static func write(_ data: Data, to url: URL) -> Bool {
        var info = stat()
        if lstat(url.path, &info) == 0, info.st_mode & S_IFMT != S_IFREG { return false }
        return PhoneSyncFiles.writePrivate(data, to: url)
    }

    static func record(at url: URL) -> PhoneSyncMediaRecord? {
        PhoneSyncFileStamp.read(url, limit: PhoneSyncMedia.sidecarBytes)
            .flatMap { try? JSONDecoder().decode(PhoneSyncMediaRecord.self, from: $0) }
    }

    /// The day folders under `root`, as their names.
    static func dayFolders(in root: URL) -> [String] {
        guard PhoneSyncFileStamp.isDirectory(root) else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter {
            PhoneSyncMedia.isDateKey($0) && PhoneSyncFileStamp.isDirectory(root.appendingPathComponent($0, isDirectory: true))
        }
    }

    /// The record of a photo already kept, whichever day it was filed under.
    static func record(id: String, root: URL, preferring dateKey: String) -> PhoneSyncMediaRecord? {
        let days = dayFolders(in: root)
        for day in days.filter({ $0 == dateKey }) + days.filter({ $0 != dateKey }).sorted(by: >) {
            let url = root.appendingPathComponent(day, isDirectory: true).appendingPathComponent("\(id).json")
            if let found = record(at: url), found.id == id { return found }
        }
        return nil
    }
}

/// Which meeting or Ambient moment a photo belongs to.
struct PhoneSyncMediaTarget: Equatable, Sendable {
    var attachment: PhoneSyncMediaAttachment
    var sessionId: String?
    /// The session is sealed by the Ambient Vault.
    var sealed = false

    static func resolve(_ upload: PhoneSyncMediaUpload, environment: PhoneSyncMediaEnvironment) -> PhoneSyncMediaTarget {
        guard upload.kind != .dayCover else { return PhoneSyncMediaTarget(attachment: .dayCover) }
        let root = environment.meetingsRoot
        if let wanted = upload.meetingId {
            if let active = environment.activeMeeting, PhoneSyncText.sameID(active.id, wanted) {
                return PhoneSyncMediaTarget(attachment: .meeting, sessionId: active.id)
            }
            if let live = environment.liveAmbient, PhoneSyncText.sameID(live.id, wanted) {
                return PhoneSyncMediaTarget(attachment: .ambient, sessionId: live.id)
            }
            let directory = root.appendingPathComponent(wanted, isDirectory: true)
            if PhoneSyncFileStamp.isDirectory(directory) {
                if environment.isSessionEncrypted(directory) {
                    return PhoneSyncMediaTarget(attachment: .ambient, sessionId: wanted, sealed: true)
                }
                // A folder that does not say what it is counts as Ambient, so the vault decides.
                guard let summary = MeetingStore.loadSummary(in: directory) else {
                    return PhoneSyncMediaTarget(attachment: .ambient, sessionId: wanted)
                }
                return PhoneSyncMediaTarget(
                    attachment: summary.isAmbient || summary.isEncrypted ? .ambient : .meeting, sessionId: summary.id,
                    sealed: summary.isEncrypted)
            }
        }

        // Nothing named, or nothing by that name: go by when the photo was taken.
        let taken = upload.capturedAt
        let slack: TimeInterval = 60
        if let active = environment.activeMeeting, taken >= active.startedAt.addingTimeInterval(-slack) {
            return PhoneSyncMediaTarget(attachment: .meeting, sessionId: active.id)
        }
        var ambient: PhoneSyncMediaTarget?
        if let live = environment.liveAmbient, taken >= live.startedAt.addingTimeInterval(-slack) {
            ambient = PhoneSyncMediaTarget(attachment: .ambient, sessionId: live.id)
        }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] where !name.hasPrefix(".") {
            let directory = root.appendingPathComponent(name, isDirectory: true)
            guard PhoneSyncFileStamp.isDirectory(directory), let summary = MeetingStore.loadSummary(in: directory),
                  let start = QuickRecapCollector.parseISO8601(summary.createdAt)
            else { continue }
            var end = QuickRecapCollector.parseISO8601(summary.endedAt) ?? start
            if summary.durationSeconds > 0 { end = max(end, start.addingTimeInterval(summary.durationSeconds)) }
            guard taken >= start.addingTimeInterval(-slack), taken <= end.addingTimeInterval(slack) else { continue }
            let sealed = summary.isEncrypted || environment.isSessionEncrypted(directory)
            // A meeting wins over the Ambient moment that overheard it.
            guard sealed || summary.isAmbient else { return PhoneSyncMediaTarget(attachment: .meeting, sessionId: summary.id) }
            if ambient == nil || (ambient?.sealed == true && !sealed) {
                ambient = PhoneSyncMediaTarget(attachment: .ambient, sessionId: summary.id, sealed: sealed)
            }
        }
        return ambient ?? PhoneSyncMediaTarget(attachment: .ambient)
    }
}

// MARK: - Real-photo day covers

/// A photo as a day's cover. It is kept as one more version of that day's Home cover, so Home,
/// History, `GET /v1/vibes` and `GET /v1/artwork/<id>` all show it without knowing it is a photo.
enum PhoneSyncMediaDayCover {
    /// What the version says it came from, in the cover's popover.
    static let reason = "Photo from iPhone"
    static let defaultCaption = "A photo from your iPhone."
    /// The longest edge of the cover made from a photo.
    static let maxPixels = 1_280
    private static let marker = "-photo-"

    struct Applied: Equatable, Sendable {
        var fileName: String
        var artworkId: String
        var artworkEtag: String
    }

    static func fileName(dayKey: String, id: String) -> String {
        "home-\(dayKey)\(marker)\(id.lowercased().replacingOccurrences(of: "-", with: "")).png"
    }

    /// A cover version made from a photo rather than painted.
    static func isPhoto(_ entry: HomeDayCoverVersion?) -> Bool {
        entry?.fileName.contains(marker) == true
    }

    /// The day's cover manifest, read without following a link. Landscape first, as Home reads it.
    static func manifest(dayKey: String, directory: URL) -> HomeDayCoverManifest? {
        for tag in [LocalImageGenerator.landscapeCoverCacheVersion, LocalImageGenerator.coverCacheVersion] {
            let url = HomeDayCoverEvolution.manifestURL(dayKey: dayKey, versionTag: tag, directory: directory)
            if let data = PhoneSyncFileStamp.read(url, limit: 1024 * 1024),
               let found = try? JSONDecoder().decode(HomeDayCoverManifest.self, from: data)
            {
                return found
            }
        }
        return nil
    }

    /// The cover this day shows right now is a photo.
    static func currentIsPhoto(dayKey: String, directory: URL = LocalImageGenerator.homeCoversDirectory) -> Bool {
        isPhoto(manifest(dayKey: dayKey, directory: directory)?.currentEntry)
    }

    /// The same, for a day that has a manifest among `files`. A day with nothing else in it is
    /// still listed in Vibes when a photo is its cover.
    static func holdsPhoto(dayKey: String, in directory: URL, among files: Set<String>) -> Bool {
        let tags = [LocalImageGenerator.landscapeCoverCacheVersion, LocalImageGenerator.coverCacheVersion]
        guard tags.contains(where: {
            files.contains(HomeDayCoverEvolution.manifestURL(dayKey: dayKey, versionTag: $0, directory: directory).lastPathComponent)
        }) else { return false }
        return currentIsPhoto(dayKey: dayKey, directory: directory)
    }

    /// What `GET /v1/vibes` calls the day's cover while `fileName` is the one it shows.
    static func artwork(dayKey: String, fileName: String, directory: URL) -> Applied? {
        guard manifest(dayKey: dayKey, directory: directory)?.currentEntry?.fileName == fileName,
              let file = PhoneSyncArtwork.file(named: fileName, in: directory, prefix: "home-")
        else { return nil }
        let id = PhoneSyncArtwork.id(kind: "day", key: dayKey)
        return Applied(fileName: fileName, artworkId: id, artworkEtag: PhoneSyncArtwork.etag(id: id, stamp: file.stamp))
    }

    /// `data` no larger than `maxPixels` on its longest edge, turned the way it was taken.
    static func downsampled(_ data: Data, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// A PNG of `image`. Encoding it again leaves the camera's location and other tags behind.
    static func png(from image: CGImage) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    /// Makes the photo the cover of `dayKey`: a PNG in the Home covers folder, its three colours
    /// beside it, and a new active version in the day's manifest. Sending the same photo again
    /// makes it the cover again without adding a second version. Nil when it could not be done.
    static func apply(
        image data: Data, id: String, dayKey: String, caption: String?, capturedAt: Date,
        environment: PhoneSyncMediaEnvironment, now: Date
    ) -> Applied? {
        let directory = environment.homeCovers
        guard PhoneSyncMediaFiles.ensureDirectory(directory, isPrivate: false),
              let image = downsampled(data, maxPixels: maxPixels), let encoded = png(from: image)
        else { return nil }
        let name = fileName(dayKey: dayKey, id: id)
        let url = directory.appendingPathComponent(name, isDirectory: false)
        guard PhoneSyncMediaFiles.write(encoded, to: url) else { return nil }
        // After the image, so the colours are never older than the picture they describe.
        if let palette = CoverColorPalette.extract(from: image), let colours = try? JSONEncoder().encode(palette) {
            _ = PhoneSyncMediaFiles.write(colours, to: CoverColorPalette.sidecarURL(for: url))
        }
        CoverColorPalette.invalidateCache(forImageAt: url)

        var manifest = Self.manifest(dayKey: dayKey, directory: directory) ?? HomeDayCoverManifest(dayKey: dayKey)
        if let existing = manifest.versions.first(where: { $0.fileName == name }) {
            manifest.activeVersion = existing.version
        } else {
            let version = (manifest.versions.map(\.version).max() ?? 0) + 1
            let line = PhoneSyncVibes.line(caption ?? "", limit: PhoneSyncVibesLimits.highlightLength)
            manifest.versions.append(HomeDayCoverVersion(
                version: version, fileName: name, aesthetic: manifest.aesthetic, wordsThen: manifest.lastWordCount,
                daypart: HomeDaypart.from(hour: environment.calendar.component(.hour, from: capturedAt)),
                reason: reason, captionLine: line.isEmpty ? defaultCaption : line, updatedAt: now))
            manifest.activeVersion = version
            let extra = manifest.versions.count - HomeDayCoverEvolution.maxVersionsPerDay
            if extra > 0 {
                // An older photo that falls off the end takes its files with it.
                for dropped in manifest.versions.prefix(extra) where isPhoto(dropped) {
                    guard let file = PhoneSyncArtwork.file(named: dropped.fileName, in: directory, prefix: "home-")
                    else { continue }
                    unlink(CoverColorPalette.sidecarURL(for: file.url).path)
                    unlink(file.url.path)
                }
                manifest.versions.removeFirst(extra)
            }
        }
        let manifestURL = HomeDayCoverEvolution.manifestURL(
            dayKey: dayKey, versionTag: LocalImageGenerator.landscapeCoverCacheVersion, directory: directory)
        guard let saved = try? JSONEncoder().encode(manifest), PhoneSyncMediaFiles.write(saved, to: manifestURL) else {
            return nil
        }
        return artwork(dayKey: dayKey, fileName: name, directory: directory)
    }
}

// MARK: - Store

/// Keeps what `POST /v1/media` sends. It runs only when an iPhone sends a photo, one at a time,
/// off the caller's thread.
final class PhoneSyncMediaStore: @unchecked Sendable {
    private let lock = NSLock()
    private var provider: () async -> PhoneSyncMediaEnvironment = { PhoneSyncMediaEnvironment() }
    /// One upload at a time touches the disk, so the same photo sent twice at once is kept once.
    private let queue = DispatchQueue(label: "yap.phone-sync.media", qos: .utility)

    /// Where photos go, and what the Ambient Vault withholds. Asked once per upload. Until the
    /// app supplies the real thing, every Ambient photo is turned away.
    var environment: () async -> PhoneSyncMediaEnvironment {
        get { lock.withLock { provider } }
        set { lock.withLock { provider = newValue } }
    }

    /// Answers `POST /v1/media`. `device` is the paired iPhone the bearer token belongs to.
    func respond(to request: PhoneSyncHTTPRequest, device: PhoneSyncDevice?, now: Date) async -> PhoneSyncHTTPResponse {
        guard request.method == "POST" else { return .error(405, "Method not allowed", headers: ["Allow": "POST"]) }
        guard let device else { return .error(401, "Unauthorized", headers: ["WWW-Authenticate": "Bearer"]) }
        guard request.body.count <= PhoneSyncMedia.maxBodyBytes else {
            return .error(413, "Request body is larger than 10 MB")
        }
        guard let body = try? JSONDecoder().decode(PhoneSyncMediaRequest.self, from: request.body) else {
            return .error(400, "Invalid JSON body")
        }
        let upload: PhoneSyncMediaUpload
        switch PhoneSyncMediaUpload.make(body, now: now) {
        case .failure(let refusal): return .error(refusal.status, refusal.message)
        case .success(let made): upload = made
        }
        let environment = await self.environment()
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: keep(upload, from: device, environment: environment, now: now))
            }
        }
    }

    private func keep(
        _ upload: PhoneSyncMediaUpload, from device: PhoneSyncDevice, environment: PhoneSyncMediaEnvironment, now: Date
    ) -> PhoneSyncHTTPResponse {
        let failed = PhoneSyncHTTPResponse.error(500, "Could not save media")
        let dateKey = upload.dateKey ?? PhoneSyncVibes.dayKey(for: upload.capturedAt, calendar: environment.calendar)
        if let earlier = PhoneSyncMediaFiles.record(id: upload.id, root: environment.root, preferring: dateKey) {
            Log.info("phone sync: visual media already saved kind=\(earlier.kind)")
            return .json(200, Self.response(for: earlier, echoing: upload.echoedID, environment: environment))
        }

        // The vault decides before anything is written. A photo of an Ambient moment, its
        // caption and its text stay off this Mac while Ambient is sealed.
        let target = PhoneSyncMediaTarget.resolve(upload, environment: environment)
        if target.attachment == .ambient, environment.ambientVaultLocked || target.sealed {
            Log.info("phone sync: visual media declined (\(PhoneSyncMedia.vaultLockedReason)) kind=\(upload.kind.rawValue)")
            return .json(200, PhoneSyncMediaResponse(
                id: upload.echoedID, saved: false, reason: PhoneSyncMedia.vaultLockedReason, dayCoverUpdated: false))
        }

        let directory = environment.root.appendingPathComponent(dateKey, isDirectory: true)
        let fileName = "\(upload.id).\(upload.format == .png ? "png" : "jpg")"
        let imageURL = directory.appendingPathComponent(fileName, isDirectory: false)
        guard PhoneSyncMediaFiles.ensureDirectory(environment.root), PhoneSyncMediaFiles.ensureDirectory(directory),
              PhoneSyncMediaFiles.write(upload.image, to: imageURL)
        else {
            Log.info("phone sync: could not save visual media kind=\(upload.kind.rawValue) bytes=\(upload.image.count)")
            return failed
        }
        let cover = upload.wantsDayCover
            ? PhoneSyncMediaDayCover.apply(
                image: upload.image, id: upload.id, dayKey: dateKey, caption: upload.caption,
                capturedAt: upload.capturedAt, environment: environment, now: now)
            : nil

        // Written last: the sidecar is what says the photo was kept.
        let record = PhoneSyncMediaRecord(
            id: upload.id, capturedAt: PhoneSyncDictations.timestamp(upload.capturedAt),
            receivedAt: PhoneSyncDictations.timestamp(now), kind: upload.kind.rawValue, dateKey: dateKey,
            caption: upload.caption, ocrText: upload.ocrText, attachedTo: target.attachment.rawValue,
            sessionId: target.sessionId, useAsDayCover: upload.wantsDayCover, mimeType: upload.format.contentType,
            fileName: fileName, bytes: upload.image.count, deviceId: device.deviceId, dayCoverFileName: cover?.fileName)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(record),
              PhoneSyncMediaFiles.write(data, to: directory.appendingPathComponent("\(upload.id).json"))
        else {
            unlink(imageURL.path)
            Log.info("phone sync: could not save visual media kind=\(upload.kind.rawValue) bytes=\(upload.image.count)")
            return failed
        }
        // Sizes and counts only: never a caption, never a word that was on the whiteboard.
        Log.info(
            "phone sync: saved visual media kind=\(upload.kind.rawValue) bytes=\(upload.image.count) "
                + "ocr_chars=\(upload.ocrText?.count ?? 0) day_cover=\(cover != nil)")
        if cover != nil { environment.dayCoverChanged(dateKey) }
        return .json(200, PhoneSyncMediaResponse(
            id: upload.echoedID, saved: true, attachedTo: target.attachment.rawValue, sessionId: target.sessionId,
            artworkId: cover?.artworkId, artworkEtag: cover?.artworkEtag, dayCoverUpdated: cover != nil))
    }

    /// The reply for a photo that was already kept. Its artwork is named only while the photo
    /// is still the cover the day shows.
    private static func response(
        for record: PhoneSyncMediaRecord, echoing id: String, environment: PhoneSyncMediaEnvironment
    ) -> PhoneSyncMediaResponse {
        let cover = record.dayCoverFileName.flatMap {
            PhoneSyncMediaDayCover.artwork(dayKey: record.dateKey, fileName: $0, directory: environment.homeCovers)
        }
        return PhoneSyncMediaResponse(
            id: id, saved: true, attachedTo: record.attachedTo, sessionId: record.sessionId,
            artworkId: cover?.artworkId, artworkEtag: cover?.artworkEtag,
            dayCoverUpdated: record.dayCoverFileName != nil)
    }
}

// MARK: - Quick Catch-Up

/// Whiteboards, slides and photos as turns of a catch-up: what the caption says and what the
/// iPhone read in the picture, at the moment it was taken.
enum PhoneSyncMediaRecap {
    /// The photos taken in the last `windowSeconds`, oldest first. A photo of an Ambient moment
    /// is left out while the Ambient Vault is on, and so is one whose session has been sealed.
    static func turns(
        root: URL = PhoneSyncMedia.rootDirectory,
        windowSeconds: TimeInterval,
        now: Date = Date(),
        ambientLocked: Bool,
        meetingsRoot: URL = MeetingStore.rootDirectory,
        isSessionEncrypted: (URL) -> Bool = { AmbientVault.isSessionEncrypted(in: $0) },
        calendar: Calendar = .current
    ) -> [QuickRecapTurn] {
        let windowStart = now.addingTimeInterval(-windowSeconds)
        let upperSlack = now.addingTimeInterval(30)
        // A day either side, so a day named in the iPhone's time zone is still found.
        let margin: TimeInterval = 36 * 3600
        let earliest = PhoneSyncVibes.dayKey(for: windowStart.addingTimeInterval(-margin), calendar: calendar)
        let latest = PhoneSyncVibes.dayKey(for: now.addingTimeInterval(margin), calendar: calendar)

        var turns: [QuickRecapTurn] = []
        for day in PhoneSyncMediaFiles.dayFolders(in: root) where day >= earliest && day <= latest {
            let directory = root.appendingPathComponent(day, isDirectory: true)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            where name.hasSuffix(".json") && !name.hasPrefix(".") {
                guard let record = PhoneSyncMediaFiles.record(at: directory.appendingPathComponent(name)),
                      let label = PhoneSyncMediaKind(rawValue: record.kind)?.recapLabel,
                      let taken = QuickRecapCollector.parseISO8601(record.capturedAt),
                      taken >= windowStart, taken <= upperSlack
                else { continue }
                let isMeeting = record.attachedTo == PhoneSyncMediaAttachment.meeting.rawValue
                if !isMeeting, ambientLocked { continue }
                if let session = record.sessionId {
                    guard let safe = PhoneSyncMedia.sessionComponent(session),
                          !isSessionEncrypted(meetingsRoot.appendingPathComponent(safe, isDirectory: true))
                    else { continue }
                }
                let said = [record.caption, record.ocrText]
                    .compactMap { $0?.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
                    .filter { !$0.isEmpty }
                    .joined(separator: " — ")
                guard !said.isEmpty else { continue }
                turns.append(QuickRecapTurn(
                    id: "media-\(record.id)", sessionId: record.sessionId ?? "", isAmbient: !isMeeting,
                    isLiveMeeting: false, speakerLabel: label,
                    text: QuickRecapSummarizer.clipText(said, maxChars: PhoneSyncMedia.recapTextLength),
                    timestamp: taken, endTimestamp: taken, sessionOffsetSeconds: 0, isSyncedMedia: true))
            }
        }
        return QuickRecapCollector.sorted(turns)
    }
}
