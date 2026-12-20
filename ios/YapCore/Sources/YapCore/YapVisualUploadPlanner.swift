import Foundation

/// Decides which photos go to the paired Mac now, and when one that did not go through is
/// tried again. `YapVisualMediaSync` asks it before every pass and tells it how each upload
/// ended; nothing here touches the network, so all of it can be unit tested.
///
///   - Privacy Lock on: nothing goes. A private whiteboard stays on this iPhone until the
///     lock is off again.
///   - The Mac refused a photo (400, 413, 415, 422): that version is not offered again.
///   - It failed for now (408, 425, 429, 5xx, a broken answer): tried again after 4, 8, 16,
///     32 and 64 seconds, then left until Yap starts again.
///   - The Mac's vault is locked, or it has no `/v1/media`: everything waits a while.
///   - No address answered: tried again a few times, then left for the next sync.
///
/// Everything is counted per version of a moment (`YapVisualMoment.uploadId`). A moment
/// that was changed since is a new version and starts over.
public struct YapVisualUploadPlanner: Equatable, Sendable {
    /// The most photos sent in one pass, so a long backlog does not hold the radio for minutes.
    public static let batchLimit = 6
    /// How often a photo that failed is sent again before it is left alone.
    public static let maxRetries = 5
    public static let retryBaseDelay: TimeInterval = 4
    public static let retryMaxDelay: TimeInterval = 120
    public static let vaultLockedPause: TimeInterval = 10 * 60
    public static let unsupportedPause: TimeInterval = 60 * 60

    /// What a pass does after an upload.
    public enum Step: Equatable, Sendable {
        /// On to the next photo.
        case carryOn
        /// Nothing more goes in this pass.
        case stop
    }

    private struct Failure: Equatable, Sendable {
        var count: Int
        var retryAt: Date
    }

    /// Nothing is sent before this: the Mac said its vault is locked, or has no `/v1/media`.
    public private(set) var pausedUntil: Date?
    /// Versions the Mac refused, or whose file is gone.
    private var refused = Set<UUID>()
    private var failures: [UUID: Failure] = [:]
    /// Passes in a row in which no address answered.
    private var unreachableStreak = 0

    public init() {}

    /// How long to wait before retry number `retry` (1 is the first): 4, 8, 16, 32, 64
    /// seconds, never more than `retryMaxDelay`.
    public static func retryDelay(afterFailure retry: Int) -> TimeInterval {
        guard retry > 0 else { return 0 }
        return min(retryMaxDelay, retryBaseDelay * pow(2, Double(min(retry, 16) - 1)))
    }

    /// The photos to send now, oldest first: none while Privacy Lock is on or the Mac asked
    /// for a pause, and never one that was refused, has used up its retries, or is still
    /// waiting for its next one.
    public func batch(from pending: [YapVisualMoment], privacyLockEnabled: Bool, now: Date) -> [YapVisualMoment] {
        guard !privacyLockEnabled else { return [] }
        if let pausedUntil, now < pausedUntil { return [] }
        return Array(pending.lazy.filter { isDue($0, now: now) }.prefix(Self.batchLimit))
    }

    private func isDue(_ moment: YapVisualMoment, now: Date) -> Bool {
        guard !refused.contains(moment.uploadId) else { return false }
        guard let failure = failures[moment.uploadId] else { return true }
        return failure.count <= Self.maxRetries && now >= failure.retryAt
    }

    /// The photo's file is gone: there is nothing to send.
    public mutating func markUnsendable(_ moment: YapVisualMoment) {
        refused.insert(moment.uploadId)
    }

    /// Takes in how an upload ended, and says whether the pass goes on.
    @discardableResult
    public mutating func record(_ outcome: YapMediaUploadOutcome, for moment: YapVisualMoment, now: Date) -> Step {
        switch outcome {
        case .saved:
            failures[moment.uploadId] = nil
            unreachableStreak = 0
            return .carryOn
        case .rejected:
            refused.insert(moment.uploadId)
            failures[moment.uploadId] = nil
            unreachableStreak = 0
            return .carryOn
        case .transientFailure:
            let count = (failures[moment.uploadId]?.count ?? 0) + 1
            failures[moment.uploadId] = Failure(
                count: count,
                retryAt: now.addingTimeInterval(Self.retryDelay(afterFailure: count))
            )
            unreachableStreak = 0
            // Whatever is wrong with the Mac is not helped by five more photos.
            return .stop
        case .vaultLocked:
            // Not an error: the Mac takes photos again once it is unlocked.
            pausedUntil = now.addingTimeInterval(Self.vaultLockedPause)
            return .stop
        case .unsupported:
            pausedUntil = now.addingTimeInterval(Self.unsupportedPause)
            return .stop
        case .unauthorized:
            // The next sync finds out the pairing is gone.
            return .stop
        case .unreachable:
            unreachableStreak += 1
            return .stop
        }
    }

    /// A sync with the Mac went through: it is in reach again.
    public mutating func macWasReached() {
        unreachableStreak = 0
    }

    /// How long until another pass is worth it without anything else happening. `nil` when
    /// nothing is waiting on a timer: every photo went, or what is left waits for the lock to
    /// come off, for the Mac's pause to end, or for the next sync.
    public func retryDelay(for pending: [YapVisualMoment], privacyLockEnabled: Bool, now: Date) -> TimeInterval? {
        guard !privacyLockEnabled else { return nil }
        if let pausedUntil, now < pausedUntil { return nil }
        var soonest: TimeInterval?
        var soonestRetry: TimeInterval?
        // What could still go: not refused, and not out of retries.
        for moment in pending where !refused.contains(moment.uploadId) {
            guard let failure = failures[moment.uploadId] else {
                soonest = 0
                continue
            }
            guard failure.count <= Self.maxRetries else { continue }
            let wait = max(0, failure.retryAt.timeIntervalSince(now))
            soonest = min(soonest ?? wait, wait)
            soonestRetry = min(soonestRetry ?? wait, wait)
        }
        guard let soonest else { return nil }

        if unreachableStreak > 0 {
            guard unreachableStreak <= Self.maxRetries else { return nil }
            return max(soonest, Self.retryDelay(afterFailure: unreachableStreak))
        }
        // A photo that never failed is not waiting on a timer: it goes with the next pass.
        return soonestRetry.map { max(0.5, $0) }
    }

    /// Unpaired: the next Mac has seen none of this.
    public mutating func reset() {
        self = YapVisualUploadPlanner()
    }
}
