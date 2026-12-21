import Foundation

/// The files of the covers Yap composes for meetings: who may write one, and when it is
/// too late to.
///
/// Each cover is two files named after its meeting: `<meeting>.jpg`, the picture, and
/// `<meeting>.sig`, one line that says which picture it is. Drawing a cover takes a
/// moment and is done somewhere else. This is what makes sure that a cover whose meeting
/// was deleted in that moment is never written, and never put back:
///
/// - every meeting has a `Token`, and `remove` makes every token taken before it out of
///   date, at once and without waiting for anything;
/// - whoever wants a cover takes the token when it decides to (`token(for:)`), not when
///   the drawing gets its turn. A cover decided on before the meeting was deleted is too
///   late however long it took to get here;
/// - a cover is written only while the token it was asked for under still holds, and the
///   look at the token and the writing of the files are one step that `remove` waits for;
/// - a drawing that is still waiting its turn when its meeting goes never starts.
///
/// A cover asked for after a removal has a new token, and is drawn and kept.
public actor YapMeetingCoverFiles {
    public static let directoryName = "meeting-covers"
    public static let maxImages = 160
    public static let maxBytes = 60 * 1024 * 1024

    public nonisolated let directory: URL
    private nonisolated let ledger = Ledger()
    /// Held while the files of a cover are written or removed, so the two never overlap.
    private nonisolated let disk = NSLock()
    private var flights: [String: Flight] = [:]
    /// The cover being drawn, or the last one that was. One at a time, in the order they
    /// were asked for: a list of forty meetings is not forty megapixel canvases at once,
    /// and of two covers for one meeting the one asked for last is the one that stays.
    private var lastFlight: Task<URL?, Never>?
    private var flightCount = 0

    /// What a meeting's covers are made under. Out of date once the meeting's cover has
    /// been removed.
    public struct Token: Equatable, Sendable {
        let epoch: Int
        let generation: Int
    }

    private struct Flight {
        var number: Int
        var name: String
        var token: Token
        var task: Task<URL?, Never>
    }

    /// What is read without waiting for the actor: each meeting's token, and which
    /// picture its file is.
    private final class Ledger: @unchecked Sendable {
        private let lock = NSLock()
        private var epoch = 0
        private var generations: [String: Int] = [:]
        private var records: [String: String?] = [:]

        func token(_ name: String) -> Token {
            lock.withLock { Token(epoch: epoch, generation: generations[name] ?? 0) }
        }

        private func holds(_ token: Token, _ name: String) -> Bool {
            token.epoch == epoch && token.generation == (generations[name] ?? 0)
        }

        func isCurrent(_ token: Token, _ name: String) -> Bool {
            lock.withLock { holds(token, name) }
        }

        func ifCurrent(_ token: Token, _ name: String, _ body: () -> Void) -> Bool {
            lock.withLock {
                guard holds(token, name) else { return false }
                body()
                return true
            }
        }

        func record(_ name: String, read: () -> String?) -> String? {
            lock.withLock {
                if let known = records[name] { return known }
                let found = read()
                records[name] = .some(found)
                return found
            }
        }

        /// Notes which picture the file is now. Not for a cover that has been removed
        /// since `token`.
        func setRecord(_ record: String, _ name: String, under token: Token) {
            lock.withLock {
                if holds(token, name) { records[name] = .some(record) }
            }
        }

        func forgetRecord(_ name: String) {
            lock.withLock { records[name] = .some(nil) }
        }

        /// The meeting's cover is gone: whatever was started for it is too late, and it
        /// is known to have none.
        func invalidate(_ name: String) {
            lock.withLock {
                generations[name] = (generations[name] ?? 0) + 1
                records[name] = .some(nil)
            }
        }

        func invalidateAll() {
            lock.withLock {
                epoch += 1
                generations.removeAll()
                records.removeAll()
            }
        }
    }

    public init(directory: URL) {
        self.directory = directory
    }

    // MARK: - Names

    /// The file name a meeting's cover goes under. A meeting recorded here is
    /// `iphone-<uuid>`, which is a file name already; an id with anything else in it is
    /// named by its hash, so no id ever becomes a path. A file name is its own file name.
    public nonisolated static func fileName(for meetingID: String) -> String {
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

    public nonisolated func coverURL(for meetingID: String) -> URL {
        directory.appendingPathComponent(Self.fileName(for: meetingID) + ".jpg", isDirectory: false)
    }

    public nonisolated func recordURL(for meetingID: String) -> URL {
        directory.appendingPathComponent(Self.fileName(for: meetingID) + ".sig", isDirectory: false)
    }

    // MARK: - Reading

    /// The line that says which picture a meeting's cover is, or `nil` when it has no
    /// cover. Read from disk once and remembered.
    public nonisolated func record(for meetingID: String) -> String? {
        ledger.record(Self.fileName(for: meetingID)) {
            guard FileManager.default.fileExists(atPath: coverURL(for: meetingID).path),
                  let data = try? Data(contentsOf: recordURL(for: meetingID)), data.count <= 128,
                  let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
            return text
        }
    }

    // MARK: - Still Wanted

    /// Taken when something is to be made from a meeting's cover (the cover itself, or a
    /// decoded copy of it), and looked at again before what was made is kept.
    public nonisolated func token(for meetingID: String) -> Token {
        ledger.token(Self.fileName(for: meetingID))
    }

    public nonisolated func isCurrent(_ token: Token, for meetingID: String) -> Bool {
        ledger.isCurrent(token, Self.fileName(for: meetingID))
    }

    /// Runs `keep` only if the meeting's cover has not been removed since `token` was
    /// taken; a removal that comes while `keep` runs counts as coming after it. `keep`
    /// must be short, and must not ask this for anything.
    @discardableResult
    public nonisolated func ifCurrent(_ token: Token, for meetingID: String, _ keep: () -> Void) -> Bool {
        ledger.ifCurrent(token, Self.fileName(for: meetingID), keep)
    }

    // MARK: - Writing

    /// Draws a meeting's cover and keeps it, and returns where it is. `nil` when it could
    /// not be drawn or saved, or when the meeting's cover was removed after `token` was
    /// taken: then nothing was written.
    ///
    /// - Parameters:
    ///   - signature: which picture this is. Several asking for the same one share one
    ///     drawing of it.
    ///   - record: the line kept next to the picture.
    ///   - token: taken when the cover was decided on. Without one, it is decided on now.
    ///   - draw: the picture's bytes. Run off this actor; `Task.isCancelled` is true in
    ///     it once the cover is no longer wanted.
    public func make(
        meetingID: String,
        signature: String,
        record: String,
        token given: Token? = nil,
        draw: @escaping @Sendable () async -> Data?
    ) async -> URL? {
        let name = Self.fileName(for: meetingID)
        let token = given ?? ledger.token(name)
        guard ledger.isCurrent(token, name) else { return nil }
        let key = "\(name)|\(signature)"
        // A drawing started before a removal is not this cover's, though it has its name.
        if let running = flights[key], running.token == token {
            return await running.task.value
        }
        let before = lastFlight
        flightCount += 1
        let number = flightCount
        let task = Task<URL?, Never> {
            // The one before is drawn, and written, first.
            _ = await before?.value
            return await self.compose(name: name, token: token, record: record, draw: draw)
        }
        flights[key] = Flight(number: number, name: name, token: token, task: task)
        lastFlight = task
        let made = await task.value
        // Only its own entry: after a removal there may be a newer drawing under the key.
        if flights[key]?.number == number {
            flights[key] = nil
        }
        return made
    }

    private func compose(
        name: String,
        token: Token,
        record: String,
        draw: @escaping @Sendable () async -> Data?
    ) async -> URL? {
        // Removed while this waited its turn: it is not drawn at all.
        guard !Task.isCancelled, ledger.isCurrent(token, name) else { return nil }
        let drawing = Task.detached(priority: .utility) { await draw() }
        let data = await withTaskCancellationHandler {
            await drawing.value
        } onCancel: {
            drawing.cancel()
        }
        guard let data, let url = write(data, record: record, name: name, token: token) else { return nil }
        prune(keeping: name)
        return url
    }

    /// Writes a cover's two files, unless its meeting's cover was removed after `token`
    /// was taken. `remove` waits for this, and this for `remove`: a cover is either
    /// written and then removed, or not written.
    private nonisolated func write(_ data: Data, record: String, name: String, token: Token) -> URL? {
        disk.withLock {
            guard ledger.isCurrent(token, name) else { return nil }
            let url = directory.appendingPathComponent(name + ".jpg", isDirectory: false)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                try Data(record.utf8).write(
                    to: directory.appendingPathComponent(name + ".sig", isDirectory: false), options: .atomic
                )
            } catch {
                return nil
            }
            ledger.setRecord(record, name, under: token)
            return url
        }
    }

    // MARK: - Removing

    /// The meeting was deleted: its cover goes with it, now, and one that was asked for
    /// before this is never written, wherever its drawing has got to.
    public nonisolated func remove(meetingID: String) {
        let name = Self.fileName(for: meetingID)
        disk.withLock {
            // The files first, then the token: whoever takes a token after this finds
            // no file to read, and whoever took one before it is too late.
            try? FileManager.default.removeItem(at: coverURL(for: meetingID))
            try? FileManager.default.removeItem(at: recordURL(for: meetingID))
            ledger.invalidate(name)
        }
        // What is being drawn for it need not be finished. Nothing depends on this
        // getting there in time: the token is what keeps a late cover out.
        Task { await self.cancelStaleFlights() }
    }

    public nonisolated func removeAll() {
        disk.withLock {
            try? FileManager.default.removeItem(at: directory)
            ledger.invalidateAll()
        }
        Task { await self.cancelStaleFlights() }
    }

    private func cancelStaleFlights() {
        for (key, flight) in flights where !ledger.isCurrent(flight.token, flight.name) {
            flight.task.cancel()
            flights[key] = nil
        }
    }

    /// The drawings asked for and not finished yet.
    public func pendingCount() -> Int {
        flights.count
    }

    /// How many covers are on disk.
    public nonisolated func count() -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return files.filter { $0.hasSuffix(".jpg") }.count
    }

    /// Removes the covers looked at longest ago until at most `maxImages` and `maxBytes`
    /// are left. The one that was just made always stays.
    private nonisolated func prune(keeping kept: String) {
        disk.withLock {
            let fileManager = FileManager.default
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
                    ledger.forgetRecord(cover.name)
                }
            }
        }
    }
}
