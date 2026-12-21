import Foundation

// What Yap's app and its locked camera extension agree on. The extension runs while the
// phone is locked: it cannot reach the shared container or the network, so everything it
// has to say goes through two narrow channels. The capture intent's app context carries
// what the camera should open on, and the names of the files it leaves in its session
// folder carry what each photo is.

/// What the camera opens on. Shared between the capture intent in the app and the locked
/// camera extension: the app writes it, the extension reads it before it shows a frame.
public struct YapCameraCaptureContext: Codable, Equatable, Sendable {
    /// The kind of photo the shutter takes first.
    public var preferredKind: YapVisualMomentKind
    /// A meeting was being recorded when the context was written: photos belong to it.
    public var isMeetingActive: Bool

    public init(preferredKind: YapVisualMomentKind = .whiteboard, isMeetingActive: Bool = false) {
        self.preferredKind = preferredKind
        self.isMeetingActive = isMeetingActive
    }

    public init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        // None written, or not a string: a whiteboard, the camera's first mode. A kind from
        // a newer build reads as a photo, which is `YapVisualMomentKind`'s own rule.
        preferredKind = (try? container?.decodeIfPresent(YapVisualMomentKind.self, forKey: .preferredKind)) ?? .whiteboard
        isMeetingActive = (try? container?.decodeIfPresent(Bool.self, forKey: .isMeetingActive)) ?? false
    }

    /// The kinds the locked camera offers. A day's cover is chosen in Yap, with the day in
    /// front of the user, so it is not one of them.
    public static let lockedKinds: [YapVisualMomentKind] = [.whiteboard, .slide, .ambientPhoto]

    /// The kind the locked camera starts on: the preferred one when it is offered there.
    public var lockedKind: YapVisualMomentKind {
        Self.lockedKinds.contains(preferredKind) ? preferredKind : .whiteboard
    }
}

/// A photo the locked camera left for Yap to pick up, as its file name says it.
///
/// `yap-snap_<kind>_<milliseconds since 1970>_<uuid>.jpg`. The name is all there is: the
/// extension writes no index and no sidecar, so a session folder is read with a directory
/// listing and nothing else.
public struct YapLockedCaptureFile: Equatable, Sendable {
    public static let prefix = "yap-snap"
    public static let fileExtension = "jpg"

    public var kind: YapVisualMomentKind
    public var capturedAt: Date
    public var id: UUID

    public init(kind: YapVisualMomentKind, capturedAt: Date = Date(), id: UUID = UUID()) {
        self.kind = kind
        self.capturedAt = capturedAt
        self.id = id
    }

    public var fileName: String {
        let milliseconds = Int64((capturedAt.timeIntervalSince1970 * 1000).rounded())
        return "\(Self.prefix)_\(kind.rawValue)_\(milliseconds)_\(id.uuidString).\(Self.fileExtension)"
    }

    /// Reads a name written by `fileName`. `nil` for anything else in the folder.
    public init?(fileName: String) {
        let url = URL(fileURLWithPath: fileName)
        guard url.pathExtension.lowercased() == Self.fileExtension else { return nil }
        let parts = url.deletingPathExtension().lastPathComponent.components(separatedBy: "_")
        guard parts.count == 4, parts[0] == Self.prefix,
              let kind = YapVisualMomentKind(rawValue: parts[1]),
              let milliseconds = Int64(parts[2]), milliseconds > 0,
              let id = UUID(uuidString: parts[3]) else { return nil }
        self.kind = kind
        self.capturedAt = Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
        self.id = id
    }

    /// The photos in a session folder, oldest first. Files that are not Yap's are skipped.
    public static func photos(inDirectoryListing names: [String]) -> [YapLockedCaptureFile] {
        names.compactMap(YapLockedCaptureFile.init(fileName:))
            .sorted { $0.capturedAt != $1.capturedAt ? $0.capturedAt < $1.capturedAt : $0.id.uuidString < $1.id.uuidString }
    }
}

/// The activity the locked camera hands over to Yap with ("Open Yap").
public enum YapLockedCameraHandoffActivity {
    /// The value of `NSUserActivityTypeLockedCameraCapture`, spelled out.
    ///
    /// The app must not name that constant. Its header gives it no availability, so a
    /// reference to it is a strong one, and a single strong reference makes the linker
    /// load `LockedCameraCapture.framework` unconditionally: on iOS 17, where the
    /// framework does not exist, Yap would not launch. Everything else the app uses from
    /// the framework is marked iOS 18 and is weakly linked. The locked camera extension,
    /// which only runs on iOS 18, uses the constant itself.
    ///
    /// Checked against the iOS 27.3 SDK: the constant's value is its own name.
    public static let type = "NSUserActivityTypeLockedCameraCapture"
}

/// Which locked-camera photos Yap has already taken in, so one is never imported twice.
///
/// A session folder is announced when the app starts and again as files are added, and
/// the app may be asked to continue a capture while an import is still under way. Every
/// path that finds a photo asks here first.
public struct YapLockedCaptureLedger: Equatable, Sendable {
    public private(set) var claimed: Set<UUID> = []

    public init() {}

    /// Marks `file` as being imported. `false` when it already was.
    public mutating func claim(_ file: YapLockedCaptureFile) -> Bool {
        claimed.insert(file.id).inserted
    }

    /// The import failed and the file is still there: it may be tried again.
    public mutating func release(_ file: YapLockedCaptureFile) {
        claimed.remove(file.id)
    }
}
