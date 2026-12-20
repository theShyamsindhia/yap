import Foundation
import ImageIO
import UIKit
import YapCore

/// Cover art from the paired Mac (`GET /v1/artwork/<id>`), kept on disk so the Vibes tab
/// shows its covers at once and away from the Mac.
///
/// Each cover is two files in `Caches/vibes-artwork/`: the image as the Mac sent it, and the
/// validator (`ETag`) it came with. A cover already on disk is asked for with
/// `If-None-Match`, and a `304` costs no bytes. The directory is in Caches, so iOS may empty
/// it when space is short and it is never part of a backup; Yap itself keeps it under
/// `maxImages` covers and `maxBytes`, removing the ones looked at longest ago.
actor YapArtworkCache {
    static let shared = YapArtworkCache()

    static let directoryName = "vibes-artwork"
    static let maxImages = 80
    static let maxBytes = 40 * 1024 * 1024
    /// No cover is decoded larger than this on its longest side. The Mac sends 1024 at most.
    static let maxPixels = 1024

    /// Asks the Mac for a cover. `nil` means it could not be reached.
    typealias Fetcher = @Sendable (_ id: String, _ cachedEtag: String?) async -> YapArtworkResponse?

    enum Policy: Sendable {
        /// Use what is on disk when it is the version the Vibes named; ask the Mac otherwise.
        case ifStale
        /// Always ask the Mac, conditionally. Pull-to-refresh.
        case revalidate
    }

    /// What became of one request, for the diagnostic log.
    enum Outcome: String, Sendable {
        /// Already on disk in the right version; the Mac was not asked.
        case cached
        /// `304 Not Modified`.
        case notModified = "not_modified"
        /// `200 OK`, saved.
        case downloaded
        /// The Mac could not be reached or sent something that is not an image.
        case failed
    }

    private let directory: URL
    private let fileManager = FileManager.default
    private let memory = Memory()
    private var inFlight: [String: Task<(UIImage?, Outcome), Never>] = [:]
    /// Goes up when the cache is emptied, so a download that was under way is not kept.
    private var generation = 0

    /// Decoded covers. `NSCache` is safe to use from any thread, which is what lets a view
    /// read one without waiting for the actor.
    private final class Memory: @unchecked Sendable {
        private let cache: NSCache<NSString, UIImage> = {
            let cache = NSCache<NSString, UIImage>()
            cache.countLimit = 48
            cache.totalCostLimit = 64 * 1024 * 1024
            return cache
        }()

        func image(_ id: String) -> UIImage? {
            cache.object(forKey: id as NSString)
        }

        func set(_ image: UIImage, id: String) {
            let pixels = Int(image.size.width * image.scale) * Int(image.size.height * image.scale)
            cache.setObject(image, forKey: id as NSString, cost: max(1, pixels * 4))
        }

        func remove(_ id: String) {
            cache.removeObject(forKey: id as NSString)
        }

        func removeAll() {
            cache.removeAllObjects()
        }
    }

    init(directory: URL? = nil) {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.directory = directory ?? caches.appendingPathComponent(Self.directoryName, isDirectory: true)
    }

    // MARK: - Reading

    /// A cover that is already decoded, without waiting.
    nonisolated func memoryImage(for id: String) -> UIImage? {
        memory.image(id)
    }

    /// The cover on disk, whatever its version, without asking the Mac.
    func cachedImage(for id: String) -> UIImage? {
        guard YapArtwork.isValidID(id) else { return nil }
        if let image = memory.image(id) { return image }
        return loadFromDisk(id)
    }

    /// Whether the cover on disk is the version `reference` names.
    func isCurrent(_ reference: YapArtworkReference) -> Bool {
        guard YapArtwork.isValidID(reference.id), fileManager.fileExists(atPath: imageURL(reference.id).path) else {
            return false
        }
        guard let wanted = reference.etag else { return true }
        return storedEtag(reference.id) == wanted
    }

    /// The cover for `reference`: from disk when that is good enough, from the Mac otherwise.
    /// When the Mac cannot be reached, whatever is on disk is still returned.
    func image(for reference: YapArtworkReference, policy: Policy = .ifStale, fetch: Fetcher?) async -> UIImage? {
        await load(reference, policy: policy, fetch: fetch).0
    }

    /// As `image(for:)`, and says what happened.
    func load(
        _ reference: YapArtworkReference,
        policy: Policy = .ifStale,
        fetch: Fetcher?
    ) async -> (UIImage?, Outcome) {
        let id = reference.id
        // An id that is not 32 lowercase hex characters never becomes a file name or a path.
        guard YapArtwork.isValidID(id) else { return (nil, .failed) }

        if policy == .ifStale, isCurrent(reference), let image = cachedImage(for: id) {
            return (image, .cached)
        }
        guard let fetch else {
            let image = cachedImage(for: id)
            return (image, image == nil ? .failed : .cached)
        }
        // Several views asking for the same cover share one request.
        if let running = inFlight[id] {
            return await running.value
        }
        let task = Task { await self.download(id, fetch: fetch) }
        inFlight[id] = task
        let result = await task.value
        inFlight[id] = nil
        return result
    }

    private func download(_ id: String, fetch: Fetcher) async -> (UIImage?, Outcome) {
        let onDisk = fileManager.fileExists(atPath: imageURL(id).path)
        // Only a cover that is really there may be answered with "not modified".
        let etag = onDisk ? storedEtag(id) : nil
        let startedIn = generation
        let response = await fetch(id, etag)
        // Emptied while the request was under way (unpaired): this cover is not wanted.
        guard startedIn == generation else { return (nil, .failed) }
        switch response {
        case .notModified?:
            touch(id)
            if let image = cachedImage(for: id) { return (image, .notModified) }
            // The file went missing between the two: nothing to show this time.
            removeFiles(id)
            return (nil, .failed)
        case .image(let data, let newEtag)?:
            guard let image = Self.decode(data) else { return (cachedImage(for: id), .failed) }
            store(data, etag: newEtag, id: id)
            memory.set(image, id: id)
            return (image, .downloaded)
        case nil:
            return (cachedImage(for: id), .failed)
        }
    }

    // MARK: - Disk

    private func imageURL(_ id: String) -> URL {
        directory.appendingPathComponent("\(id).img", isDirectory: false)
    }

    private func etagURL(_ id: String) -> URL {
        directory.appendingPathComponent("\(id).etag", isDirectory: false)
    }

    private func storedEtag(_ id: String) -> String? {
        guard let data = try? Data(contentsOf: etagURL(id)), data.count <= 256,
              let text = String(data: data, encoding: .utf8), YapArtwork.isValidEtag(text) else { return nil }
        return text
    }

    private func loadFromDisk(_ id: String) -> UIImage? {
        guard let data = try? Data(contentsOf: imageURL(id), options: .mappedIfSafe) else { return nil }
        guard let image = Self.decode(data) else {
            // Not an image any more: forget it so it is downloaded again.
            removeFiles(id)
            return nil
        }
        memory.set(image, id: id)
        touch(id)
        return image
    }

    private func store(_ data: Data, etag: String?, id: String) {
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            try data.write(to: imageURL(id), options: .atomic)
        } catch {
            return
        }
        if let etag, YapArtwork.isValidEtag(etag) {
            try? Data(etag.utf8).write(to: etagURL(id), options: .atomic)
        } else {
            try? fileManager.removeItem(at: etagURL(id))
        }
        prune(keeping: id)
    }

    private func removeFiles(_ id: String) {
        try? fileManager.removeItem(at: imageURL(id))
        try? fileManager.removeItem(at: etagURL(id))
        memory.remove(id)
    }

    /// Marks a cover as just used, which is what the pruning goes by.
    private func touch(_ id: String) {
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: imageURL(id).path)
    }

    /// Removes the covers used longest ago until at most `maxImages` and `maxBytes` are left.
    /// The cover that was just saved always stays.
    private func prune(keeping kept: String) {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else { return }

        var covers: [(id: String, used: Date, bytes: Int)] = []
        for file in files {
            let id = file.deletingPathExtension().lastPathComponent
            guard YapArtwork.isValidID(id) else {
                // Nothing but covers belongs here.
                try? fileManager.removeItem(at: file)
                continue
            }
            guard file.pathExtension == "img" else {
                if !fileManager.fileExists(atPath: imageURL(id).path) { try? fileManager.removeItem(at: file) }
                continue
            }
            let values = try? file.resourceValues(forKeys: Set(keys))
            covers.append((id, values?.contentModificationDate ?? .distantPast, values?.fileSize ?? 0))
        }
        covers.sort { $0.used > $1.used }

        var count = 0
        var bytes = 0
        for cover in covers {
            let fits = count < Self.maxImages && bytes + cover.bytes <= Self.maxBytes
            if cover.id == kept || fits {
                count += 1
                bytes += cover.bytes
            } else {
                removeFiles(cover.id)
            }
        }
    }

    /// How many covers are on disk.
    func count() -> Int {
        let files = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        return files.filter { $0.hasSuffix(".img") }.count
    }

    /// Unpairing: the covers belonged to that Mac.
    func removeAll() {
        generation += 1
        inFlight.removeAll()
        memory.removeAll()
        try? fileManager.removeItem(at: directory)
    }

    // MARK: - Decoding

    /// Decodes at most `maxPixels` on the longest side, ready to draw. `nil` for anything
    /// that is not an image.
    private static func decode(_ data: Data) -> UIImage? {
        guard !data.isEmpty, data.count <= YapArtwork.maxBytes,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
