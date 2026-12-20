import Foundation

// What three of the switches in Settings decide: whether Ambient Listening starts when Yap
// is opened, whether it is picked up again after iOS took the microphone, and whether a
// photo taken in Yap may be copied to the Photos library. Plain logic with no audio and no Photos in it, so each rule is unit
// tested; the speech service, the app model and the capture service are built on them.
//
// "Real-Photo Day Covers" is decided where the covers are put on their days:
// `YapLocalVibesBuilder.applyingDayCovers`.

// MARK: - Auto-Start on App Open

/// "Auto-Start on App Open" (`YapSettings.autoStartAmbientOnLaunch`): Ambient Listening
/// comes on when Yap is opened, once per launch.
///
/// It is asked at launch, or once the setup guide is off the screen when the guide was
/// shown first. Asking again is safe: the first time the switch is on is the one look
/// there is, and nothing is started that is already on.
public struct YapAmbientAutoStart: Equatable, Sendable {
    /// The one look has been had this launch.
    public private(set) var wasConsidered = false

    public init() {}

    /// Returns whether Ambient Listening is to be started now.
    ///
    /// - Parameter isMicrophoneOrScreenTaken: a dictation is running or about to, or the
    ///   Action Button's sheet is up. The look is used up all the same: Ambient Listening
    ///   does not come on by itself a while into using Yap.
    public mutating func consider(
        isEnabled: Bool,
        isAmbientListening: Bool,
        isMeetingActive: Bool,
        isMicrophoneOrScreenTaken: Bool
    ) -> Bool {
        guard isEnabled, !wasConsidered else { return false }
        wasConsidered = true
        return !isAmbientListening && !isMeetingActive && !isMicrophoneOrScreenTaken
    }
}

// MARK: - Resume After Calls

/// "Resume After Calls & Dictation" (`YapSettings.autoResumeAmbientAfterInterruption`),
/// for the moment iOS gives the microphone back: a call is over, Siri is done, another
/// app stopped recording.
///
/// With the switch off, Ambient Listening is not left paused: it ends, the way it does
/// when it is turned off by hand, and the user starts it again. Paused, it would have no
/// button to resume it, and anything that brings the microphone back for another reason
/// would start it listening again.
///
/// The switch is about Ambient Listening only. A meeting that is being recorded carries
/// on after the call, and so does the keyboard's voice bridge.
public enum YapAmbientResumePolicy {
    public struct Decision: Equatable, Sendable {
        /// Turn Ambient Listening off. It was on, and it is not to be picked up again.
        public var endsAmbientListening: Bool
        /// Bring the audio engine back now, for whatever still needs it.
        public var revivesEngine: Bool

        public init(endsAmbientListening: Bool, revivesEngine: Bool) {
            self.endsAmbientListening = endsAmbientListening
            self.revivesEngine = revivesEngine
        }
    }

    /// - Parameters:
    ///   - autoResume: the switch.
    ///   - isMeetingActive: a meeting is being recorded, with or without Ambient
    ///     Listening underneath it.
    ///   - keepsBridgeWarm: Yap Keyboard's voice bridge is on.
    ///   - systemAllowsResume: iOS said the audio may be resumed (`.shouldResume`). When
    ///     it did not, nothing is started here; Ambient Listening still ends with the
    ///     switch off, so that coming back to Yap does not start it either.
    public static func afterInterruption(
        autoResume: Bool,
        isAmbientListening: Bool,
        isMeetingActive: Bool,
        keepsBridgeWarm: Bool,
        systemAllowsResume: Bool
    ) -> Decision {
        let ends = isAmbientListening && !autoResume
        let stillListening = isAmbientListening && !ends
        let needsEngine = stillListening || isMeetingActive || keepsBridgeWarm
        return Decision(endsAmbientListening: ends, revivesEngine: systemAllowsResume && needsEngine)
    }

    /// Shown on the Ambient tab after Ambient Listening ended this way.
    public static let stoppedMessage = "Ambient Listening ended when something else took the microphone."
}

// MARK: - Save Snaps to Photos

/// "Save Snaps to Photos" (`YapSettings.saveSnapsToPhotos`) and Privacy Lock: a photo taken
/// in Yap is copied to the Photos library only with the switch on and the lock off.
public enum YapPhotosSavePolicy {
    /// Why a photo is not copied to Photos. The raw value is what the log says.
    public enum Refusal: String, Equatable, Sendable, CaseIterable {
        case settingOff = "setting_off"
        /// While Privacy Lock is on, a photo taken in Yap stays in Yap.
        case privacyLock = "privacy_lock"
        /// The save was under way when Privacy Lock came on.
        case cancelled
    }

    /// The lock is named first: it is the reason that matters when both hold.
    public static func refusal(saveSnapsToPhotos: Bool, privacyLockEnabled: Bool) -> Refusal? {
        if privacyLockEnabled { return .privacyLock }
        if !saveSnapsToPhotos { return .settingOff }
        return nil
    }

    public static func refusal(for settings: YapSettings) -> Refusal? {
        refusal(saveSnapsToPhotos: settings.saveSnapsToPhotos, privacyLockEnabled: settings.privacyLockEnabled)
    }
}

/// The copies to Photos that are under way, and the one place that says whether one of
/// them may still go on.
///
/// Saving takes three steps with a wait before each: iOS asks for permission, the change
/// is handed to the Photos library, and the library runs it. Privacy Lock can come on
/// during any of them. So a save is asked again before each step, the last time inside the
/// library's own change block, and each time it is told no when
///
///   - Privacy Lock came on while it was under way (`cancelAll`), even if the lock has
///     been turned off again since: a save that was called off stays called off; or
///   - the settings, read afresh, have the lock on or the switch off.
///
/// Asked from any thread: the Photos library runs its change block on a queue of its own.
public final class YapPhotoSaveGate: @unchecked Sendable {
    /// One save that is under way.
    public struct Ticket: Hashable, Sendable {
        fileprivate let id: UUID
    }

    private let lock = NSLock()
    private var pending: Set<UUID> = []
    private let settings: () -> YapSettings

    /// - Parameter settings: the settings as they are saved right now, not a copy taken
    ///   when the photo was: `YapSharedStore.loadSettings`.
    public init(settings: @escaping () -> YapSettings) {
        self.settings = settings
    }

    public var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return pending.count
    }

    /// A photo was taken. Returns the ticket its save carries from here on, or `nil` when
    /// it is not to be saved at all.
    public func begin() -> Ticket? {
        guard YapPhotosSavePolicy.refusal(for: settings()) == nil else { return nil }
        let ticket = Ticket(id: UUID())
        lock.lock()
        pending.insert(ticket.id)
        lock.unlock()
        return ticket
    }

    /// Why this save must stop here, or `nil` when it may take its next step.
    public func refusal(for ticket: Ticket) -> YapPhotosSavePolicy.Refusal? {
        lock.lock()
        let isPending = pending.contains(ticket.id)
        lock.unlock()
        guard isPending else { return .cancelled }
        return YapPhotosSavePolicy.refusal(for: settings())
    }

    /// The save is over, saved or not.
    public func finish(_ ticket: Ticket) {
        lock.lock()
        pending.remove(ticket.id)
        lock.unlock()
    }

    /// Privacy Lock came on: every save that is under way is called off. Returns how many.
    @discardableResult
    public func cancelAll() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let count = pending.count
        pending.removeAll()
        return count
    }
}
