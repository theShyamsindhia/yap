import Foundation

// Coming back to Yap.
//
// When Yap comes forward again it reads what the shared container holds, brings the
// microphone back if iOS took it, and asks the paired Macs what they are doing. All of that
// starts on the main thread, in the same moment the first touch arrives. Anything slow in
// it is a Yap that is on screen and does not answer.
//
// These are the rules that keep that moment short. They are here, away from UIKit and
// AVFoundation, so they can be tested:
//
// - what is stored is only taken over when it is not what Yap already has
//   (`YapStoredValue`), because taking it over rebuilds everything that is made from it;
// - a burst of "the store changed" notices is one reload (`YapBurstCoalescer`);
// - a microphone that was started off the main thread is only called running when nothing
//   stopped it or took it away while it was starting (`YapEngineStartLedger`);
// - a loop that waits by polling does not turn into a spin when its task is cancelled
//   (`YapPolling`).

// MARK: - Taking Over What Is Stored

public enum YapStoredValue {
    /// Hands `stored` to `adopt` when it is not what is already held, and only then.
    /// Returns whether it did.
    ///
    /// The app model's turns, dictations and marks are `@Published`, and a published value
    /// announces every assignment, the ones that change nothing included. Each of those
    /// announcements rebuilds Vibes, the Meetings library and the Ambient timeline, on
    /// the main thread, from every turn there is. Yap reads the shared container every
    /// time it comes forward and every time anything is saved, and nearly every time what
    /// it reads is what it has.
    @discardableResult
    public static func adopt<Value: Equatable>(
        _ stored: Value,
        over current: Value,
        _ adopt: (Value) -> Void
    ) -> Bool {
        guard stored != current else { return false }
        adopt(stored)
        return true
    }
}

// MARK: - A Burst Of Notices

/// Turns a burst of notices into one piece of work.
///
/// Every save posts `storeUpdated`, and a Darwin notification is delivered to the process
/// that posted it as well. A sync that merges dictations, turns and vocabulary saves three
/// times in one go; Yap coming forward after Yap Keyboard was used finds several notices
/// waiting. Each used to be a reload of its own, one after another on the main thread.
///
/// `note()` says whether work has to be scheduled for a notice. The scheduled work calls
/// `begin()` as its first step, before it reads anything: a notice that arrives after that
/// may be about something the work has already read past, so it gets work of its own.
/// Nothing is ever left unread, and a burst costs one reload instead of one each.
public final class YapBurstCoalescer: @unchecked Sendable {
    private let lock = NSLock()
    private var isScheduled = false

    public init() {}

    /// A notice arrived. `true` when the caller has to schedule the work; `false` when
    /// work that is scheduled and has not begun yet covers this notice too.
    public func note() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isScheduled else { return false }
        isScheduled = true
        return true
    }

    /// The scheduled work is starting. Call it before the first read.
    public func begin() {
        lock.lock()
        isScheduled = false
        lock.unlock()
    }
}

// MARK: - A Microphone Started Off The Main Thread

/// Says what a microphone start is worth by the time it reports back.
///
/// Activating the audio session and starting the audio engine block the thread they are
/// called on, sometimes for seconds (a Bluetooth route coming up, another app letting go
/// of the microphone). They are done on a queue of their own, one at a time and in the
/// order they were asked for. The main thread is free meanwhile, which means things can
/// happen there between a start being asked for and its answer:
///
/// - the engine is let go of (the dictation was cancelled, the bridge switched off). The
///   stop is queued behind the start and takes the engine down again, so the start's
///   "running" is already untrue when it arrives;
/// - iOS takes the microphone (a call begins, media services are reset). The start may
///   have gone through a moment before, and the engine is stopped all the same.
///
/// A start takes a ticket when it is asked for and shows it when it comes back.
public struct YapEngineStartLedger: Equatable, Sendable {
    public struct Ticket: Equatable, Sendable {
        fileprivate var stops: UInt64
        fileprivate var losses: UInt64
    }

    public enum Verdict: Equatable, Sendable {
        /// Nothing happened meanwhile: the engine is running.
        case stands
        /// The engine was let go of while it was starting. Nobody is to be told it runs.
        case stopped
        /// iOS took the microphone while it was starting. Whether the engine runs has to
        /// be looked at again before anybody is told so.
        case lost
    }

    private var stops: UInt64 = 0
    private var losses: UInt64 = 0

    public init() {}

    /// A start is being asked for.
    public func begin() -> Ticket {
        Ticket(stops: stops, losses: losses)
    }

    /// The engine was let go of: its stop has been queued.
    public mutating func engineStopped() {
        stops &+= 1
    }

    /// iOS took the microphone away.
    public mutating func engineLost() {
        losses &+= 1
    }

    /// What the start that took `ticket` is worth now. Being let go of counts before
    /// being taken away: an engine nobody wants is not looked at again.
    public func verdict(for ticket: Ticket) -> Verdict {
        if ticket.stops != stops { return .stopped }
        if ticket.losses != losses { return .lost }
        return .stands
    }
}

// MARK: - Waiting By Polling

public enum YapPolling {
    /// Waits `seconds`, whatever happens to the task that is waiting.
    ///
    /// `try? await Task.sleep(…)` returns at once in a task that has been cancelled. A
    /// loop that polls with it (`while !done, now < deadline { try? await Task.sleep(…) }`)
    /// then stops waiting and starts spinning: tens of thousands of turns a second, on the
    /// main actor when that is where the loop is, until its deadline. Everything else
    /// that wants the main actor in that time, the delivery the loop is waiting for
    /// included, has to get in between two turns of it. iOS can cancel an App Intent's
    /// task while the intent is still running.
    ///
    /// A loop that has to keep its promise after cancellation (a dictation that is being
    /// delivered) waits with this instead. One that may simply end checks
    /// `Task.isCancelled` in its condition.
    public static func pause(_ seconds: TimeInterval) async {
        let nanoseconds = UInt64(max(0, seconds) * 1_000_000_000)
        do {
            try await Task.sleep(nanoseconds: nanoseconds)
        } catch {
            // Cancelled. A task of its own is not, and waiting for it is not cut short.
            await Task.detached {
                try? await Task.sleep(nanoseconds: nanoseconds)
            }.value
        }
    }
}
