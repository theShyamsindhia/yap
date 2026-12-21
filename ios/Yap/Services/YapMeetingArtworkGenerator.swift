import Foundation
import ImageIO
import UIKit
import YapCore

/// The covers Yap composes on this iPhone for meetings that have no painted one, made
/// once and kept in `Caches/meeting-covers/`.
///
/// Each cover is two files named after its meeting: `<meeting>.jpg`, 1024 pixels square,
/// and `<meeting>.sig`, which says which of the meeting's covers the picture is, names the
/// recipe it was made from (`YapMeetingCoverArt.signature`) and keeps its three colors. A meeting whose signature has changed (it got another
/// mood once its last words were in, or the user asked for a new cover) is composed again
/// over the old file.
///
/// The directory is in Caches: iOS may empty it when space is short, it is never part of
/// a backup, and a cover that is gone is simply made again the next time it is looked at.
/// Yap keeps it under `maxImages` covers and `maxBytes`, and removes a meeting's cover
/// when the meeting is deleted.
///
/// Nothing that was said is in a cover or in its name: a recipe is shapes and colors.
actor YapMeetingArtworkGenerator {
    static let shared = YapMeetingArtworkGenerator()

    static let directoryName = "meeting-covers"
    static let maxImages = 160
    static let maxBytes = 60 * 1024 * 1024

    nonisolated let directory: URL
    private let fileManager = FileManager.default
    private let state = SharedState()
    private var inFlight: [String: Task<URL?, Never>] = [:]
    /// The cover being drawn, or the last one that was. One at a time: a list of forty
    /// meetings is not forty megapixel canvases at once.
    private var lastDrawing: Task<URL?, Never>?

    /// What a view may read without waiting for the actor: the decoded covers, and which
    /// recipe each meeting's file was made from.
    private final class SharedState: @unchecked Sendable {
        private let lock = NSLock()
        private var signatures: [String: String?] = [:]
        private let images: NSCache<NSString, UIImage> = {
            let cache = NSCache<NSString, UIImage>()
            cache.countLimit = 96
            cache.totalCostLimit = 48 * 1024 * 1024
            return cache
        }()

        func signature(_ name: String, read: () -> String?) -> String? {
            lock.lock()
            defer { lock.unlock() }
            if let known = signatures[name] { return known }
            let found = read()
            signatures[name] = .some(found)
            return found
        }

        func setSignature(_ signature: String?, _ name: String) {
            lock.lock()
            signatures[name] = .some(signature)
            lock.unlock()
        }

        func forgetSignatures() {
            lock.lock()
            signatures.removeAll()
            lock.unlock()
        }

        func image(_ key: String) -> UIImage? {
            images.object(forKey: key as NSString)
        }

        func setImage(_ image: UIImage, _ key: String) {
            let pixels = Int(image.size.width * image.scale) * Int(image.size.height * image.scale)
            images.setObject(image, forKey: key as NSString, cost: max(1, pixels * 4))
        }

        func removeImages() {
            images.removeAllObjects()
        }
    }

    init(directory: URL? = nil) {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.directory = directory ?? caches.appendingPathComponent(Self.directoryName, isDirectory: true)
    }

    // MARK: - Names

    /// The file name a meeting's cover goes under. A meeting recorded here is
    /// `iphone-<uuid>`, which is a file name already; an id with anything else in it is
    /// named by its hash, so no id ever becomes a path.
    nonisolated static func fileName(for meetingID: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        if !meetingID.isEmpty, meetingID.count <= 80, meetingID.allSatisfy(allowed.contains) {
            return meetingID
        }
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in meetingID.utf8 {
            hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211
        }
        return "m-" + String(hash, radix: 16)
    }

    nonisolated func coverURL(for meetingID: String) -> URL {
        directory.appendingPathComponent(Self.fileName(for: meetingID) + ".jpg", isDirectory: false)
    }

    private nonisolated func signatureURL(for meetingID: String) -> URL {
        directory.appendingPathComponent(Self.fileName(for: meetingID) + ".sig", isDirectory: false)
    }

    // MARK: - Reading

    /// The cover a meeting has on disk.
    struct Stored: Equatable, Sendable {
        /// Which of the meeting's generated covers it is.
        var variant: Int
        /// The recipe it was made from.
        var signature: String
        /// Its own colors.
        var palette: YapVibesPalette

        /// `2:9f3ac01b22d4e611:#1B2A3C:#0A0C12:#D8A24A`.
        var record: String {
            "\(variant):\(signature):\(palette.dominant.hex):\(palette.secondary.hex):\(palette.accent.hex)"
        }

        init(variant: Int, signature: String, palette: YapVibesPalette) {
            self.variant = variant
            self.signature = signature
            self.palette = palette
        }

        init?(record: String) {
            let parts = record.split(separator: ":").map(String.init)
            guard parts.count == 5, let variant = Int(parts[0]), variant >= 0, !parts[1].isEmpty,
                  let dominant = YapVibesRGBColor(hex: parts[2]), let secondary = YapVibesRGBColor(hex: parts[3]),
                  let accent = YapVibesRGBColor(hex: parts[4]) else { return nil }
            self.init(
                variant: variant, signature: parts[1],
                palette: YapVibesPalette(dominant: dominant, secondary: secondary, accent: accent)
            )
        }
    }

    /// The cover on disk for a meeting, or `nil` when it has none. Read from disk once and
    /// remembered.
    nonisolated func storedCover(for meetingID: String) -> Stored? {
        let name = Self.fileName(for: meetingID)
        let text = state.signature(name) {
            guard FileManager.default.fileExists(atPath: coverURL(for: meetingID).path),
                  let data = try? Data(contentsOf: signatureURL(for: meetingID)), data.count <= 128,
                  let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
            return text
        }
        return text.flatMap(Stored.init(record:))
    }

    /// Where the cover for `signature` is, when it has been made.
    nonisolated func coverURL(for meetingID: String, signature: String) -> URL? {
        storedCover(for: meetingID)?.signature == signature ? coverURL(for: meetingID) : nil
    }

    private nonisolated static func imageKey(_ url: URL, _ signature: String, _ maxPixel: Int) -> String {
        "\(url.lastPathComponent)|\(signature)|\(maxPixel)"
    }

    /// A cover that is already decoded at this size, without waiting.
    nonisolated func memoryImage(at url: URL, signature: String, maxPixel: Int) -> UIImage? {
        state.image(Self.imageKey(url, signature, maxPixel))
    }

    /// The cover decoded no larger than `maxPixel` on a side: a row's sleeve does not
    /// need a megapixel.
    nonisolated func image(at url: URL, signature: String, maxPixel: Int) async -> UIImage? {
        let key = Self.imageKey(url, signature, maxPixel)
        if let ready = state.image(key) { return ready }
        let state = self.state
        return await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
                return nil
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: max(32, maxPixel),
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            let image = UIImage(cgImage: cgImage)
            state.setImage(image, key)
            return image
        }.value
    }

    // MARK: - Composing

    /// Makes the cover for a meeting if the one on disk is not it, and returns where it
    /// is. `nil` when it could not be drawn or saved; the sleeve keeps its gradient.
    ///
    /// - Parameter usesGPU: `false` while Yap is not in front.
    func cover(
        for fingerprint: YapMeetingCoverFingerprint,
        variant: Int,
        usesGPU: Bool
    ) async -> URL? {
        let meetingID = fingerprint.meetingID
        let signature = YapMeetingCoverArt.signature(for: fingerprint, variant: variant)
        if let ready = coverURL(for: meetingID, signature: signature) { return ready }
        // Several views asking for the same cover share one drawing of it.
        let key = "\(meetingID)|\(signature)"
        if let running = inFlight[key] {
            return await running.value
        }
        let url = coverURL(for: meetingID)
        let signatureURL = signatureURL(for: meetingID)
        let directory = self.directory
        let record = Stored(
            variant: max(0, variant), signature: signature,
            palette: YapMeetingCoverArt.palette(for: fingerprint, variant: variant).vibesPalette
        ).record
        let before = lastDrawing
        let task = Task.detached(priority: .utility) { () -> URL? in
            _ = await before?.value
            let startedAt = CFAbsoluteTimeGetCurrent()
            let recipe = YapMeetingCoverArt.recipe(for: fingerprint, variant: variant)
            guard let image = YapMeetingCoverRenderer.image(for: recipe, usesGPU: usesGPU),
                  let data = YapMeetingCoverRenderer.jpegData(image) else {
                yapLog(.app, "cover.failed", ["style": recipe.style.rawValue, "gpu": usesGPU])
                return nil
            }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                try Data(record.utf8).write(to: signatureURL, options: .atomic)
            } catch {
                return nil
            }
            // Which composition and how long it took. Never whose meeting it is.
            yapLog(.app, "cover.made", [
                "style": recipe.style.rawValue,
                "variant": recipe.variant,
                "bytes": data.count,
                "ms": Int((CFAbsoluteTimeGetCurrent() - startedAt) * 1000),
            ])
            return url
        }
        inFlight[key] = task
        lastDrawing = task
        let made = await task.value
        inFlight[key] = nil
        if made != nil {
            state.setSignature(record, Self.fileName(for: meetingID))
            // The picture under this name is another one now.
            state.removeImages()
            prune(keeping: Self.fileName(for: meetingID))
        }
        return made
    }

    // MARK: - Removing

    /// The meeting was deleted: its cover goes with it.
    func remove(meetingID: String) {
        try? fileManager.removeItem(at: coverURL(for: meetingID))
        try? fileManager.removeItem(at: signatureURL(for: meetingID))
        state.setSignature(nil, Self.fileName(for: meetingID))
        state.removeImages()
    }

    func removeAll() {
        try? fileManager.removeItem(at: directory)
        state.forgetSignatures()
        state.removeImages()
    }

    /// How many covers are on disk.
    func count() -> Int {
        let files = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        return files.filter { $0.hasSuffix(".jpg") }.count
    }

    /// Removes the covers looked at longest ago until at most `maxImages` and `maxBytes`
    /// are left. The one that was just made always stays.
    private func prune(keeping kept: String) {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else { return }
        var covers: [(name: String, used: Date, bytes: Int)] = []
        for file in files {
            let name = file.deletingPathExtension().lastPathComponent
            switch file.pathExtension {
            case "jpg":
                let values = try? file.resourceValues(forKeys: Set(keys))
                covers.append((name, values?.contentModificationDate ?? .distantPast, values?.fileSize ?? 0))
            case "sig":
                // A signature with no picture says nothing.
                if !fileManager.fileExists(atPath: directory.appendingPathComponent(name + ".jpg").path) {
                    try? fileManager.removeItem(at: file)
                }
            default:
                // Nothing but covers belongs here.
                try? fileManager.removeItem(at: file)
            }
        }
        guard covers.count > Self.maxImages || covers.reduce(0, { $0 + $1.bytes }) > Self.maxBytes else { return }
        covers.sort { $0.used > $1.used }
        var count = 0
        var bytes = 0
        for cover in covers {
            if cover.name == kept || (count < Self.maxImages && bytes + cover.bytes <= Self.maxBytes) {
                count += 1
                bytes += cover.bytes
            } else {
                try? fileManager.removeItem(at: directory.appendingPathComponent(cover.name + ".jpg"))
                try? fileManager.removeItem(at: directory.appendingPathComponent(cover.name + ".sig"))
                state.setSignature(nil, cover.name)
            }
        }
    }
}
