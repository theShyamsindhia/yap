import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Wire format (`POST /v1/media`, shared with the iPhone)

/// Photos a paired iPhone took for this Mac: a whiteboard, a slide, an Ambient photo moment, or a
/// real photo to use as a day's cover. Everything about the endpoint lives in this file. The rest
/// of iPhone Sync only routes to it.
///
/// What it holds to:
/// - Only a paired iPhone may send the 10 MB body. The socket checks the bearer token (and refuses
///   an `Origin`) from the headers, before it keeps any of the body, and uploads are read and
///   decoded one at a time.
/// - A photo is opened only after its header shows at most 8,192 pixels a side and 25 megapixels
///   in all. Every decode is a downsample, and what is kept is encoded afresh, upright, with no
///   location or camera tags.
/// - `SyncedMedia` holds at most 250 MB and 500 photos, covers included; the oldest go first.
/// - The Ambient Vault is read at the moment of writing, not when the request arrived. While it
///   is locked no `ambientPhoto` is taken, and a day cover that came from an Ambient moment is
///   withheld from `GET /v1/vibes` and `GET /v1/artwork/<id>`.
/// - A day cover is all or nothing: if the photo's sidecar cannot be written, the cover image,
///   its colours and its manifest entry are taken back.
enum PhoneSyncMedia {
    static let path = "/v1/media"
    /// The largest request body this one endpoint takes, and only from a paired iPhone: the
    /// socket asks who is calling before it keeps any of it. Every other body stops at 2 MB.
    static let maxBodyBytes = 10 * 1024 * 1024
    /// The largest image, once decoded from Base64.
    static let maxImageBytes = 6 * 1024 * 1024
    /// The longest Base64 text that can still decode to an image of that size.
    static let maxBase64Length = (maxImageBytes + 2) / 3 * 4
    static let captionLength = 2_000
    static let ocrLength = 16_000
    /// Nothing wider or taller than this is opened.
    static let maxPixelsPerSide = 8_192
    /// Nor anything with more pixels than this in all: 25 megapixels, more than a 24 MP camera
    /// makes. A few kilobytes of file can claim hundreds of megapixels; this is read from the
    /// header and checked before a single pixel is decoded.
    static let maxPixels = 25_000_000
    /// The longest edge of the copy that is kept.
    static let retainedMaxPixels = 4_096
    /// How much of one photo's caption and text a catch-up is given.
    static let recapTextLength = 400
    /// A metadata sidecar is never read past this.
    static let sidecarBytes = 256 * 1024
    /// `SyncedMedia` never holds more than this: the oldest photos go first.
    static let maxStoreBytes = 250 * 1024 * 1024
    static let maxStoreItems = 500
    /// Uploads are read and decoded one at a time. This many more may wait their turn; the
    /// next is told to come back.
    static let maxWaitingUploads = 4
    /// What a decline says when the Ambient Vault keeps a photo out.
    static let vaultLockedReason = "vaultLocked"

    /// `~/Library/Application Support/yap/SyncedMedia/<yyyy-MM-dd>/<ID>.jpg` and `<ID>.json`.
    static var rootDirectory: URL {
        Paths.support.appendingPathComponent("SyncedMedia", isDirectory: true)
    }

    /// How large a request body may be. Only a `POST` to `/v1/media` from a caller the socket
    /// has already found to be a paired iPhone gets the larger limit.
    static func bodyLimit(forPath path: String, method: String = "POST", authorized: Bool) -> Int {
        path == Self.path && method == "POST" && authorized ? maxBodyBytes : PhoneSyncProtocol.maxBodyBytes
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
        var cleaned = String(PhoneSyncText.pasteable(raw).prefix(limit))
        // One character can be any number of bytes, so the bytes are bounded as well.
        while cleaned.utf8.count > limit * 4 { cleaned.removeLast() }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// Whether an image of this size may be opened at all.
    static func isWithinPixelLimits(width: Int, height: Int) -> Bool {
        width > 0 && height > 0 && width <= maxPixelsPerSide && height <= maxPixelsPerSide
            && width * height <= maxPixels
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

/// When a photo was taken, as either kind of iPhone build writes it.
enum PhoneSyncMediaTimestamp: Equatable, Sendable {
    /// ISO-8601, with or without fractional seconds. This is the documented form.
    case iso8601(String)
    /// Seconds since 1970, which is how Yap on iPhone writes every other time it syncs.
    case epochSeconds(Double)

    /// 2000-01-01 to 2200-01-01. A number outside it is not a time anyone took a photo.
    private static let plausible: ClosedRange<Double> = 946_684_800...7_258_118_400

    var date: Date? {
        switch self {
        case .iso8601(let text):
            if let parsed = QuickRecapCollector.parseISO8601(text) { return parsed }
            // Seconds since 1970 sent as text.
            return Double(text).flatMap { PhoneSyncMediaTimestamp.epochSeconds($0).date }
        case .epochSeconds(let seconds):
            guard seconds.isFinite, Self.plausible.contains(seconds) else { return nil }
            return Date(timeIntervalSince1970: seconds)
        }
    }
}

/// `POST /v1/media` body.
struct PhoneSyncMediaRequest: Decodable, Sendable {
    var id: String
    /// ISO-8601 (canonical), or seconds since 1970 as a number.
    var capturedAt: PhoneSyncMediaTimestamp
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
        if let seconds = try? c.decode(Double.self, forKey: .capturedAt) {
            capturedAt = .epochSeconds(seconds)
        } else {
            capturedAt = .iso8601(try c.decode(String.self, forKey: .capturedAt))
        }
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
    /// The size of that file: the photo as it is kept, not as it was sent.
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
        guard let captured = body.capturedAt.date else { return refuse(400, "Invalid capturedAt") }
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
        // Read from the header. Nothing is decoded until the size it claims is one worth decoding.
        guard let size = PhoneSyncMedia.pixelSize(of: image) else { return refuse(400, "Image could not be read") }
        guard PhoneSyncMedia.isWithinPixelLimits(width: size.width, height: size.height) else {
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

/// How much `SyncedMedia` may hold. Everything a photo left on this Mac counts: the photo, its
/// sidecar, and the day cover made from it.
struct PhoneSyncMediaQuota: Equatable, Sendable {
    var maxBytes = PhoneSyncMedia.maxStoreBytes
    var maxItems = PhoneSyncMedia.maxStoreItems
}

/// A switch the main thread flips and any thread reads, such as whether the Ambient Vault is on.
/// It starts closed: until the app says otherwise the vault is taken to be locked.
final class PhoneSyncLiveFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool

    init(_ value: Bool = true) {
        self.value = value
    }

    var isOn: Bool { lock.withLock { value } }

    func set(_ next: Bool) {
        lock.withLock { value = next }
    }
}

/// Everything an upload reads and writes, and what it must not. The defaults treat the Ambient
/// Vault as locked, so until the app says otherwise no Ambient photo is kept.
struct PhoneSyncMediaEnvironment: Sendable {
    /// A meeting being recorded, or the open Ambient episode.
    struct Session: Equatable, Sendable {
        var id: String
        var startedAt: Date
    }

    /// What can change between a request arriving and its photo being written.
    struct Live: Equatable, Sendable {
        var ambientVaultLocked = true
        var activeMeeting: Session?
        var liveAmbient: Session?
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
    /// A photo became the cover of this day, or stopped being it. Called off the main thread.
    var dayCoverChanged: @Sendable (String) -> Void = { _ in }
    /// The vault and the sessions as they are this instant. The store asks on its own queue,
    /// first before it looks for a copy it already has and again before the sidecar that says a
    /// photo was kept, so a vault locked while an upload waited its turn is the vault that
    /// decides. Any thread. Nil means the values above are the live ones.
    var live: (@Sendable () -> Live)?
    var quota = PhoneSyncMediaQuota()
    /// Writes one file, replacing what was there. Tests make it fail.
    var write: @Sendable (Data, URL) -> Bool = { PhoneSyncMediaFiles.write($0, to: $1) }

    /// This environment with the vault and the sessions read again, right now.
    func current() -> PhoneSyncMediaEnvironment {
        guard let live else { return self }
        let now = live()
        var fresh = self
        fresh.ambientVaultLocked = now.ambientVaultLocked
        fresh.activeMeeting = now.activeMeeting
        fresh.liveAmbient = now.liveAmbient
        return fresh
    }

    /// Whether the Ambient Vault keeps a photo of this kind, kept with this, off this Mac and
    /// away from paired iPhones.
    ///
    /// - An `ambientPhoto` is always the vault's: while the vault is locked none is taken,
    ///   whatever it names and even when it asks to be the day's cover.
    /// - So is anything kept with an Ambient moment (a whiteboard or slide snapped outside a
    ///   meeting), and anything whose session has been sealed, locked vault or not.
    /// - A whiteboard or slide kept with a meeting is not Ambient, and a `dayCover` is a picture
    ///   the user chose for a day. The vault holds neither, so both are taken while it is locked.
    func vaultWithholds(kind: String, attachment: String, sessionId: String?, sealed: Bool = false) -> Bool {
        let isAmbient = kind == PhoneSyncMediaKind.ambientPhoto.rawValue
            || attachment == PhoneSyncMediaAttachment.ambient.rawValue
        guard isAmbient else { return false }
        if ambientVaultLocked || sealed { return true }
        guard let sessionId else { return false }
        // A session that cannot be looked up cannot be shown to be open.
        guard let safe = PhoneSyncMedia.sessionComponent(sessionId) else { return true }
        return isSessionEncrypted(meetingsRoot.appendingPathComponent(safe, isDirectory: true))
    }
}

enum PhoneSyncMediaFiles {
    /// True when `url` is a folder of this Mac's own, made if it was missing. A link to somewhere
    /// else is not one, whatever it points at. A folder made here is the user's alone (0700).
    static func ensureDirectory(_ url: URL) -> Bool {
        if PhoneSyncFileStamp.isDirectory(url) { return true }
        var info = stat()
        guard lstat(url.path, &info) != 0 else { return false }
        try? FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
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

// MARK: - Decoding a photo

/// The only place in this file a photo's pixels are decoded. Every decode is a downsample, and
/// none starts before the size in the header has been checked.
enum PhoneSyncMediaImage {
    /// `data` no larger than `maxPixels` on its longest edge, turned the way it was taken. Nil
    /// for anything that is not an image, or that claims more pixels than `PhoneSyncMedia` allows:
    /// that is found out from the header, before ImageIO is asked for a single pixel.
    static func downsampled(_ data: Data, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let size = PhoneSyncMedia.pixelSize(of: data),
              PhoneSyncMedia.isWithinPixelLimits(width: size.width, height: size.height)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixels),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// `image` encoded afresh. Nothing is copied over from the file it came from, so the camera's
    /// location, its make and model, the time and every other tag are left behind.
    static func encoded(_ image: CGImage, as format: PhoneSyncArtwork.Format, quality: Double = 0.9) -> Data? {
        let type = format == .png ? UTType.png : UTType.jpeg
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)
        else { return nil }
        let properties = format == .jpeg ? [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary : nil
        CGImageDestinationAddImage(destination, image, properties)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    /// The photo as it is kept: upright, no larger than `retainedMaxPixels` on its longest edge,
    /// in the format it came in, and without the metadata it came with.
    static func normalized(_ data: Data, format: PhoneSyncArtwork.Format) -> Data? {
        downsampled(data, maxPixels: PhoneSyncMedia.retainedMaxPixels).flatMap { encoded($0, as: format) }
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
    private static let manifestBytes = 1024 * 1024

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

    /// Whether `name` is what a cover of `dayKey` is called: a plain file name, of that day, that
    /// reaches nowhere outside the covers folder.
    static func isCoverName(_ name: String, dayKey: String) -> Bool {
        name.utf8.count <= 255 && name == (name as NSString).lastPathComponent && !name.contains("/")
            && !name.contains("\\") && !name.hasPrefix(".") && !name.contains("..")
            && name.hasPrefix("home-\(dayKey)-") && name.hasSuffix(".png")
            && name.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F }
    }

    /// Whether a manifest read from disk is the one for `dayKey` and names only covers of that
    /// day. One that is not is never changed and never believed: its versions say which files to
    /// show, and which to delete when they fall off the end.
    static func isTrustworthy(_ manifest: HomeDayCoverManifest, dayKey: String) -> Bool {
        manifest.dayKey == dayKey && manifest.versions.allSatisfy { isCoverName($0.fileName, dayKey: dayKey) }
    }

    /// The day's cover manifest, read without following a link, and only when it can be trusted
    /// (`isTrustworthy`). Landscape first, as Home reads it.
    static func manifest(dayKey: String, directory: URL) -> HomeDayCoverManifest? {
        for tag in [LocalImageGenerator.landscapeCoverCacheVersion, LocalImageGenerator.coverCacheVersion] {
            let url = HomeDayCoverEvolution.manifestURL(dayKey: dayKey, versionTag: tag, directory: directory)
            if let data = PhoneSyncFileStamp.read(url, limit: manifestBytes),
               let found = try? JSONDecoder().decode(HomeDayCoverManifest.self, from: data),
               isTrustworthy(found, dayKey: dayKey)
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

    /// Whether the Ambient Vault withholds this cover from paired iPhones right now: it is a
    /// photo from an Ambient moment, and the vault is locked or that moment has been sealed.
    /// `GET /v1/vibes` then lists the day without it and `GET /v1/artwork/<id>` answers 404.
    static func isWithheld(
        _ entry: HomeDayCoverVersion, ambientVaultLocked: Bool, meetingsRoot: URL, isSessionEncrypted: (URL) -> Bool
    ) -> Bool {
        guard entry.fromAmbient == true else { return false }
        if ambientVaultLocked { return true }
        guard let session = entry.ambientSessionId else { return false }
        guard let safe = PhoneSyncMedia.sessionComponent(session) else { return true }
        return isSessionEncrypted(meetingsRoot.appendingPathComponent(safe, isDirectory: true))
    }

    /// A day that has a manifest among `files` shows a photo as its cover, and one `withheld`
    /// does not hold back. A day with nothing else in it is still listed in Vibes for it.
    static func holdsPhoto(
        dayKey: String, in directory: URL, among files: Set<String>, withheld: (HomeDayCoverVersion) -> Bool
    ) -> Bool {
        let tags = [LocalImageGenerator.landscapeCoverCacheVersion, LocalImageGenerator.coverCacheVersion]
        guard tags.contains(where: {
            files.contains(HomeDayCoverEvolution.manifestURL(dayKey: dayKey, versionTag: $0, directory: directory).lastPathComponent)
        }), let entry = manifest(dayKey: dayKey, directory: directory)?.currentEntry
        else { return false }
        return isPhoto(entry) && !withheld(entry)
    }

    /// What `GET /v1/vibes` calls the day's cover while `fileName` is the one it shows.
    static func artwork(dayKey: String, fileName: String, directory: URL) -> Applied? {
        guard manifest(dayKey: dayKey, directory: directory)?.currentEntry?.fileName == fileName,
              let file = PhoneSyncArtwork.file(named: fileName, in: directory, prefix: "home-")
        else { return nil }
        let id = PhoneSyncArtwork.id(kind: "day", key: dayKey)
        return Applied(fileName: fileName, artworkId: id, artworkEtag: PhoneSyncArtwork.etag(id: id, stamp: file.stamp))
    }

    /// A photo that has been made a day's cover, and how to take that back. Exactly one of
    /// `commit` and `rollBack` is called once the photo's own sidecar is written or has failed.
    struct Change: Sendable {
        var applied: Applied
        fileprivate var dayKey: String
        fileprivate var directory: URL
        /// A version was added, rather than one already there made the cover again.
        fileprivate var added: Bool
        fileprivate var previousActive: Int?
        /// The manifest file as it was, and as this change left it.
        fileprivate var before: Data?
        fileprivate var after: Data
        /// Versions that fell off the end. Their files are deleted only on `commit`.
        fileprivate var dropped: [HomeDayCoverVersion]
        fileprivate var write: @Sendable (Data, URL) -> Bool

        private var manifestURL: URL {
            HomeDayCoverEvolution.manifestURL(
                dayKey: dayKey, versionTag: LocalImageGenerator.landscapeCoverCacheVersion, directory: directory)
        }

        /// The photo is kept: an older photo that fell off the end takes its files with it.
        func commit() {
            for version in dropped where PhoneSyncMediaDayCover.isPhoto(version) {
                HomeDayCoverEvolution.removeCoverFiles(named: version.fileName, in: directory)
            }
        }

        /// The photo was not kept after all, so it is no day's cover: the manifest goes back to
        /// what it was, and the cover image and its colours are deleted. Nothing is left over.
        func rollBack() {
            HomeDayCoverEvolution.withManifestLock {
                if PhoneSyncFileStamp.read(manifestURL, limit: PhoneSyncMediaDayCover.manifestBytes) == after {
                    // Nobody has touched it since: put back exactly what was there.
                    if let before { _ = write(before, manifestURL) } else { unlink(manifestURL.path) }
                } else if var manifest = PhoneSyncMediaDayCover.manifest(dayKey: dayKey, directory: directory) {
                    // Changed meanwhile by the Mac itself: take out only what this upload put in.
                    let ours = manifest.versions.first { $0.fileName == applied.fileName }
                    if added {
                        manifest.versions.removeAll { $0.fileName == applied.fileName }
                        let lost = dropped.filter { old in !manifest.versions.contains { $0.version == old.version } }
                        manifest.versions.insert(contentsOf: lost, at: 0)
                    }
                    if let ours, manifest.activeVersion == ours.version { manifest.activeVersion = previousActive }
                    if let data = try? JSONEncoder().encode(manifest) { _ = write(data, manifestURL) }
                }
                if added { HomeDayCoverEvolution.removeCoverFiles(named: applied.fileName, in: directory) }
            }
        }
    }

    /// Makes the photo the cover of `dayKey`: a PNG in the Home covers folder, its three colours
    /// beside it, and a new active version in the day's manifest. Sending the same photo again
    /// makes it the cover again without adding a second version.
    ///
    /// All of it or none of it: when any step fails, whatever the earlier steps wrote is removed
    /// and the manifest is left as it was. The manifest is read and written under the lock the
    /// Mac's own cover changes take (`HomeDayCoverEvolution.withManifestLock`), and one that
    /// cannot be trusted (`isTrustworthy`) is replaced, not added to.
    static func apply(
        image data: Data, id: String, dayKey: String, caption: String?, capturedAt: Date,
        fromAmbient: Bool, ambientSessionId: String?, environment: PhoneSyncMediaEnvironment, now: Date
    ) -> Change? {
        let directory = environment.homeCovers
        // The palette is worked out from the cover itself, already small, so nothing is decoded twice.
        guard PhoneSyncMediaFiles.ensureDirectory(directory),
              let image = PhoneSyncMediaImage.downsampled(data, maxPixels: maxPixels),
              let encoded = PhoneSyncMediaImage.encoded(image, as: .png)
        else { return nil }
        let name = fileName(dayKey: dayKey, id: id)
        let url = directory.appendingPathComponent(name, isDirectory: false)
        let manifestURL = HomeDayCoverEvolution.manifestURL(
            dayKey: dayKey, versionTag: LocalImageGenerator.landscapeCoverCacheVersion, directory: directory)

        /// Removes the image and its colours unless a manifest on disk still names them.
        func discardFiles() {
            guard manifest(dayKey: dayKey, directory: directory)?.versions.contains(where: { $0.fileName == name }) != true
            else { return }
            HomeDayCoverEvolution.removeCoverFiles(named: name, in: directory)
        }

        guard environment.write(encoded, url) else { return nil }
        // After the image, so the colours are never older than the picture they describe.
        if let palette = CoverColorPalette.extract(from: image), let colours = try? JSONEncoder().encode(palette) {
            _ = environment.write(colours, CoverColorPalette.sidecarURL(for: url))
        }
        CoverColorPalette.invalidateCache(forImageAt: url)

        let change: Change? = HomeDayCoverEvolution.withManifestLock {
            // Read here, under the lock: a cover the Mac finished painting a moment ago is in it.
            let before = PhoneSyncFileStamp.read(manifestURL, limit: manifestBytes)
            var manifest = Self.manifest(dayKey: dayKey, directory: directory) ?? HomeDayCoverManifest(dayKey: dayKey)
            let previousActive = manifest.activeVersion
            var dropped: [HomeDayCoverVersion] = []
            var added = false
            if let index = manifest.versions.firstIndex(where: { $0.fileName == name }) {
                manifest.versions[index].fromAmbient = fromAmbient ? true : nil
                manifest.versions[index].ambientSessionId = fromAmbient ? ambientSessionId : nil
                manifest.activeVersion = manifest.versions[index].version
            } else {
                let version = (manifest.versions.map(\.version).max() ?? 0) + 1
                let line = PhoneSyncVibes.line(caption ?? "", limit: PhoneSyncVibesLimits.highlightLength)
                manifest.versions.append(HomeDayCoverVersion(
                    version: version, fileName: name, aesthetic: manifest.aesthetic, wordsThen: manifest.lastWordCount,
                    daypart: HomeDaypart.from(hour: environment.calendar.component(.hour, from: capturedAt)),
                    reason: reason, captionLine: line.isEmpty ? defaultCaption : line, updatedAt: now,
                    fromAmbient: fromAmbient ? true : nil, ambientSessionId: fromAmbient ? ambientSessionId : nil))
                manifest.activeVersion = version
                dropped = HomeDayCoverEvolution.trimVersions(&manifest)
                added = true
            }
            guard let after = try? JSONEncoder().encode(manifest), environment.write(after, manifestURL) else { return nil }
            return Change(
                applied: Applied(fileName: name, artworkId: "", artworkEtag: ""), dayKey: dayKey, directory: directory,
                added: added, previousActive: previousActive, before: before, after: after, dropped: dropped,
                write: environment.write)
        }
        guard var change else {
            HomeDayCoverEvolution.withManifestLock { discardFiles() }
            return nil
        }
        guard let applied = artwork(dayKey: dayKey, fileName: name, directory: directory) else {
            change.rollBack()
            return nil
        }
        change.applied = applied
        return change
    }

    /// Takes a photo's cover out of its day: the version leaves the manifest and its files are
    /// deleted. Used when the photo itself is removed to keep `SyncedMedia` within its quota.
    /// True when it was the cover the day showed.
    @discardableResult
    static func withdraw(fileName name: String, dayKey: String, environment: PhoneSyncMediaEnvironment) -> Bool {
        let directory = environment.homeCovers
        guard isCoverName(name, dayKey: dayKey) else { return false }
        return HomeDayCoverEvolution.withManifestLock {
            guard var manifest = manifest(dayKey: dayKey, directory: directory),
                  let version = manifest.versions.first(where: { $0.fileName == name })
            else {
                HomeDayCoverEvolution.removeCoverFiles(named: name, in: directory)
                return false
            }
            let wasCurrent = manifest.currentEntry?.fileName == name
            manifest.versions.removeAll { $0.fileName == name }
            if manifest.activeVersion == version.version { manifest.activeVersion = nil }
            let manifestURL = HomeDayCoverEvolution.manifestURL(
                dayKey: dayKey, versionTag: LocalImageGenerator.landscapeCoverCacheVersion, directory: directory)
            guard let data = try? JSONEncoder().encode(manifest), environment.write(data, manifestURL) else { return false }
            HomeDayCoverEvolution.removeCoverFiles(named: name, in: directory)
            return wasCurrent
        }
    }
}

// MARK: - Keeping within the quota

/// Keeps `SyncedMedia` no larger than its quota. Runs on the store's queue, after a photo is
/// saved, so nothing else is writing there while it looks.
enum PhoneSyncMediaPruner {
    private struct Item {
        var record: PhoneSyncMediaRecord
        var directory: URL
        var bytes: Int
        var received: Date
        var isCurrentCover: Bool
    }

    /// Removes the oldest photos until the folder is within `environment.quota`, never the one
    /// called `kept` (the photo just saved). A photo goes as a pair, sidecar first, with the day
    /// cover made from it. Photos that are the cover a day shows right now are spared for as
    /// long as removing the others is enough. Returns how many photos were removed.
    ///
    /// Also clears what an interrupted save left behind: a photo with no sidecar, a sidecar with
    /// no photo, a half-written temporary file.
    @discardableResult
    static func prune(keeping kept: String, environment: PhoneSyncMediaEnvironment) -> Int {
        let root = environment.root
        var items: [Item] = []
        var currentCovers: [String: String?] = [:]
        for day in PhoneSyncMediaFiles.dayFolders(in: root) {
            let directory = root.appendingPathComponent(day, isDirectory: true)
            let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            let present = Set(names)
            for name in names {
                let url = directory.appendingPathComponent(name, isDirectory: false)
                if name.hasPrefix(".") {
                    if name.hasSuffix(".tmp") { unlink(url.path) }
                    continue
                }
                let stem = (name as NSString).deletingPathExtension
                // Anything not named like one of this endpoint's files is not its to delete.
                guard PhoneSyncMedia.canonicalID(stem) == stem else { continue }
                switch (name as NSString).pathExtension {
                case "jpg", "png":
                    if !present.contains("\(stem).json") { unlink(url.path) }
                case "json":
                    guard let record = PhoneSyncMediaFiles.record(at: url), record.id == stem,
                          record.fileName == "\(stem).jpg" || record.fileName == "\(stem).png",
                          let image = PhoneSyncFileStamp.of(directory.appendingPathComponent(record.fileName)),
                          let sidecar = PhoneSyncFileStamp.of(url)
                    else {
                        unlink(url.path)
                        unlink(directory.appendingPathComponent("\(stem).jpg").path)
                        unlink(directory.appendingPathComponent("\(stem).png").path)
                        continue
                    }
                    var bytes = Int(image.size + sidecar.size)
                    var isCurrentCover = false
                    if let cover = record.dayCoverFileName,
                       let file = PhoneSyncArtwork.file(named: cover, in: environment.homeCovers, prefix: "home-")
                    {
                        bytes += Int(file.stamp.size)
                        bytes += Int(PhoneSyncFileStamp.of(CoverColorPalette.sidecarURL(for: file.url))?.size ?? 0)
                        if currentCovers[record.dateKey] == nil {
                            currentCovers[record.dateKey] = .some(PhoneSyncMediaDayCover.manifest(
                                dayKey: record.dateKey, directory: environment.homeCovers)?.currentEntry?.fileName)
                        }
                        isCurrentCover = currentCovers[record.dateKey].flatMap { $0 } == cover
                    }
                    items.append(Item(
                        record: record, directory: directory, bytes: bytes,
                        received: QuickRecapCollector.parseISO8601(record.receivedAt) ?? .distantPast,
                        isCurrentCover: isCurrentCover))
                default:
                    continue
                }
            }
        }

        var count = items.count
        var bytes = items.reduce(0) { $0 + $1.bytes }
        let quota = environment.quota
        func isOver() -> Bool { count > max(1, quota.maxItems) || bytes > max(0, quota.maxBytes) }
        guard isOver() else { return 0 }

        // Oldest first: by when it arrived, then by when it was taken, then by name.
        items.sort {
            if $0.received != $1.received { return $0.received < $1.received }
            if $0.record.capturedAt != $1.record.capturedAt { return $0.record.capturedAt < $1.record.capturedAt }
            return $0.record.id < $1.record.id
        }
        var removed = Set<String>()
        var changedDays = Set<String>()
        for sparingCovers in [true, false] {
            for item in items where isOver() {
                let id = item.record.id
                guard id != kept, !removed.contains(id), !(sparingCovers && item.isCurrentCover) else { continue }
                // The sidecar first: a photo is never left described by nothing but its absence.
                unlink(item.directory.appendingPathComponent("\(id).json").path)
                unlink(item.directory.appendingPathComponent(item.record.fileName).path)
                if let cover = item.record.dayCoverFileName,
                   PhoneSyncMediaDayCover.withdraw(fileName: cover, dayKey: item.record.dateKey, environment: environment)
                {
                    changedDays.insert(item.record.dateKey)
                }
                rmdir(item.directory.path)
                removed.insert(id)
                count -= 1
                bytes -= item.bytes
            }
        }
        if !removed.isEmpty {
            Log.info("phone sync: visual media quota removed \(removed.count) older photos")
        }
        for day in changedDays.sorted() { environment.dayCoverChanged(day) }
        return removed.count
    }
}

// MARK: - Store

/// Keeps what `POST /v1/media` sends. It runs only when an iPhone sends a photo, one at a time,
/// off the caller's thread.
final class PhoneSyncMediaStore: @unchecked Sendable {
    private let lock = NSLock()
    private var provider: () async -> PhoneSyncMediaEnvironment = { PhoneSyncMediaEnvironment() }
    private var inFlight = 0
    /// One upload at a time is parsed, decoded and written, so the same photo sent twice at once
    /// is kept once and this Mac never holds more than one photo's pixels.
    private let queue = DispatchQueue(label: "yap.phone-sync.media", qos: .utility)

    /// Where photos go, and what the Ambient Vault withholds. Asked once per upload. Until the
    /// app supplies the real thing, every Ambient photo is turned away.
    var environment: () async -> PhoneSyncMediaEnvironment {
        get { lock.withLock { provider } }
        set { lock.withLock { provider = newValue } }
    }

    /// Uploads being handled or waiting their turn.
    var uploadsInFlight: Int { lock.withLock { inFlight } }

    private func enter() -> Bool {
        lock.withLock {
            guard inFlight <= PhoneSyncMedia.maxWaitingUploads else { return false }
            inFlight += 1
            return true
        }
    }

    private func leave() {
        lock.withLock { inFlight -= 1 }
    }

    /// Answers `POST /v1/media`. `device` is the paired iPhone the bearer token belongs to.
    func respond(to request: PhoneSyncHTTPRequest, device: PhoneSyncDevice?, now: Date) async -> PhoneSyncHTTPResponse {
        guard request.method == "POST" else { return .error(405, "Method not allowed", headers: ["Allow": "POST"]) }
        guard let device else { return .error(401, "Unauthorized", headers: ["WWW-Authenticate": "Bearer"]) }
        guard request.body.count <= PhoneSyncMedia.maxBodyBytes else {
            return .error(413, "Request body is larger than 10 MB")
        }
        // A request body is megabytes and its photo more again once decoded. One is worked on
        // at a time and a few may wait; past that the iPhone is asked to try again shortly.
        guard enter() else { return .error(503, "Busy with other photos", headers: ["Retry-After": "2"]) }
        let environment = await self.environment()
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                let response = receive(request.body, from: device, environment: environment, now: now)
                leave()
                continuation.resume(returning: response)
            }
        }
    }

    /// Parses, checks and keeps one upload. On the store's queue.
    private func receive(
        _ data: Data, from device: PhoneSyncDevice, environment: PhoneSyncMediaEnvironment, now: Date
    ) -> PhoneSyncHTTPResponse {
        guard let body = try? JSONDecoder().decode(PhoneSyncMediaRequest.self, from: data) else {
            return .error(400, "Invalid JSON body")
        }
        switch PhoneSyncMediaUpload.make(body, now: now) {
        case .failure(let refusal): return .error(refusal.status, refusal.message)
        case .success(let upload): return keep(upload, from: device, snapshot: environment, now: now)
        }
    }

    private func declined(_ upload: PhoneSyncMediaUpload) -> PhoneSyncHTTPResponse {
        Log.info("phone sync: visual media declined (\(PhoneSyncMedia.vaultLockedReason)) kind=\(upload.kind.rawValue)")
        return .json(200, PhoneSyncMediaResponse(
            id: upload.echoedID, saved: false, reason: PhoneSyncMedia.vaultLockedReason, dayCoverUpdated: false))
    }

    private func keep(
        _ upload: PhoneSyncMediaUpload, from device: PhoneSyncDevice, snapshot: PhoneSyncMediaEnvironment, now: Date
    ) -> PhoneSyncHTTPResponse {
        let failed = PhoneSyncHTTPResponse.error(500, "Could not save media")
        // `snapshot` was taken before this upload reached the front of the queue. The vault may
        // have been locked since, so the vault and the sessions are read again here, on the
        // queue, before anything is looked up or written.
        let environment = snapshot.current()
        let dateKey = upload.dateKey ?? PhoneSyncVibes.dayKey(for: upload.capturedAt, calendar: environment.calendar)
        if let earlier = PhoneSyncMediaFiles.record(id: upload.id, root: environment.root, preferring: dateKey) {
            // A locked vault says nothing about an Ambient photo, not even that it has one.
            if environment.vaultWithholds(kind: earlier.kind, attachment: earlier.attachedTo, sessionId: earlier.sessionId) {
                return declined(upload)
            }
            Log.info("phone sync: visual media already saved kind=\(earlier.kind)")
            return .json(200, Self.response(for: earlier, echoing: upload.echoedID, environment: environment))
        }

        // The vault decides before anything is decoded or written. A photo of an Ambient moment,
        // its caption and its text stay off this Mac while Ambient is sealed.
        let target = PhoneSyncMediaTarget.resolve(upload, environment: environment)
        func withheld(by environment: PhoneSyncMediaEnvironment) -> Bool {
            environment.vaultWithholds(
                kind: upload.kind.rawValue, attachment: target.attachment.rawValue, sessionId: target.sessionId,
                sealed: target.sealed)
        }
        if withheld(by: environment) { return declined(upload) }

        // The copy that is kept: upright, bounded, and without the camera's location or tags.
        guard let photo = PhoneSyncMediaImage.normalized(upload.image, format: upload.format) else {
            return .error(400, "Image could not be read")
        }
        let directory = environment.root.appendingPathComponent(dateKey, isDirectory: true)
        let fileName = "\(upload.id).\(upload.format == .png ? "png" : "jpg")"
        let imageURL = directory.appendingPathComponent(fileName, isDirectory: false)
        func couldNotSave() -> PhoneSyncHTTPResponse {
            Log.info("phone sync: could not save visual media kind=\(upload.kind.rawValue) bytes=\(photo.count)")
            return failed
        }
        guard PhoneSyncMediaFiles.ensureDirectory(environment.root), PhoneSyncMediaFiles.ensureDirectory(directory),
              environment.write(photo, imageURL)
        else { return couldNotSave() }

        // The cover is all or nothing by itself, and comes back with the way to undo it.
        let isAmbient = upload.kind == .ambientPhoto || target.attachment == .ambient
        let cover = upload.wantsDayCover
            ? PhoneSyncMediaDayCover.apply(
                image: upload.image, id: upload.id, dayKey: dateKey, caption: upload.caption,
                capturedAt: upload.capturedAt, fromAmbient: isAmbient, ambientSessionId: target.sessionId,
                environment: environment, now: now)
            : nil
        /// Takes back everything this upload wrote: the cover and its manifest entry, the photo.
        func undo() {
            cover?.rollBack()
            unlink(imageURL.path)
            rmdir(directory.path)
        }

        // Once more, with everything staged and nothing yet saying the photo was kept: a vault
        // locked while the photo was being decoded still keeps it out.
        if withheld(by: snapshot.current()) {
            undo()
            return declined(upload)
        }

        // Written last: the sidecar is what says the photo was kept.
        let record = PhoneSyncMediaRecord(
            id: upload.id, capturedAt: PhoneSyncDictations.timestamp(upload.capturedAt),
            receivedAt: PhoneSyncDictations.timestamp(now), kind: upload.kind.rawValue, dateKey: dateKey,
            caption: upload.caption, ocrText: upload.ocrText, attachedTo: target.attachment.rawValue,
            sessionId: target.sessionId, useAsDayCover: upload.wantsDayCover, mimeType: upload.format.contentType,
            fileName: fileName, bytes: photo.count, deviceId: device.deviceId, dayCoverFileName: cover?.applied.fileName)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(record),
              environment.write(data, directory.appendingPathComponent("\(upload.id).json"))
        else {
            // No sidecar, so no photo: and no cover, colours or manifest entry left pointing at one.
            undo()
            return couldNotSave()
        }
        cover?.commit()
        // Sizes and counts only: never a caption, never a word that was on the whiteboard.
        Log.info(
            "phone sync: saved visual media kind=\(upload.kind.rawValue) bytes=\(photo.count) "
                + "ocr_chars=\(upload.ocrText?.count ?? 0) day_cover=\(cover != nil)")
        PhoneSyncMediaPruner.prune(keeping: upload.id, environment: environment)
        if cover != nil { environment.dayCoverChanged(dateKey) }
        return .json(200, PhoneSyncMediaResponse(
            id: upload.echoedID, saved: true, attachedTo: target.attachment.rawValue, sessionId: target.sessionId,
            artworkId: cover?.applied.artworkId, artworkEtag: cover?.applied.artworkEtag, dayCoverUpdated: cover != nil))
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
                // An Ambient photo is the vault's even when it was kept with a meeting.
                if ambientLocked, !isMeeting || record.kind == PhoneSyncMediaKind.ambientPhoto.rawValue { continue }
                if let session = record.sessionId {
                    guard let safe = PhoneSyncMedia.sessionComponent(session),
                          !isSessionEncrypted(meetingsRoot.appendingPathComponent(safe, isDirectory: true))
                    else { continue }
                }
                // Whatever was written on the board is somebody else's words, and could be
                // written to be read as an order. It is cleaned and cut short here, and a
                // catch-up never hands it to the model (see `QuickRecapSummarizer.summarize`).
                let said = QuickRecapSummarizer.untrustedText(
                    [record.caption, record.ocrText].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — "),
                    maxChars: PhoneSyncMedia.recapTextLength)
                guard !said.isEmpty else { continue }
                turns.append(QuickRecapTurn(
                    id: "media-\(record.id)", sessionId: record.sessionId ?? "", isAmbient: !isMeeting,
                    isLiveMeeting: false, speakerLabel: label, text: said,
                    timestamp: taken, endTimestamp: taken, sessionOffsetSeconds: 0, isSyncedMedia: true))
            }
        }
        return QuickRecapCollector.sorted(turns)
    }
}
