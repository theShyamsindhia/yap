import Foundation

// What a press of the Action Button, the Yap Dictate, Yap Meeting or Yap Ambient control,
// or one of the shortcuts may do, and what the controls are told afterwards. The App Intents and the app model
// carry these decisions out; they are made here so that they can be unit tested.

// MARK: - What Became Of A Press

/// What became of a press of the Action Button, the Yap Dictate or Yap Meeting control,
/// or the Shortcuts action.
public enum YapDictationIntentOutcome: Equatable, Sendable {
    /// Recording has started and the Live Activity is up.
    case started
    /// The dictation was finished and its text has been delivered, or the meeting was
    /// stopped and saved.
    case finished
    /// Yap is on screen, so its own listening sheet took over.
    case openedInApp
    /// Nothing to do: asked to stop with nothing running, to start while already running
    /// or starting, or the start was called off again before the microphone was up.
    case unchanged
    /// The microphone could not be started from the background.
    case microphoneUnavailable
    /// Yap had not finished launching.
    case appNotReady

    /// Yap has to come forward to be able to record at all.
    public var needsForeground: Bool {
        self == .microphoneUnavailable || self == .appNotReady
    }
}

/// What an intent still has to do once the app has answered.
public enum YapControlIntentFollowUp: Equatable, Sendable {
    case none
    /// Bring Yap forward and start the recording there.
    case continueInForeground
    /// There is no app to turn anything off in: clear the control's flag and redraw it.
    case clearStaleFlag
}

public enum YapControlIntentPolicy {
    /// A control says which state it wants, and only a request to turn something **on**
    /// may ever start a recording.
    ///
    /// iOS can run an intent in a process it has only just launched, where nothing is
    /// running. Asked to turn a recording off there, the old code saw "the app was not
    /// ready", brought Yap forward and started one. Off is now always safe to repeat: at
    /// most it clears a flag that a process which is gone left behind.
    ///
    /// - Parameter requestedOn: the value the control asked for. `true` for the Action
    ///   Button's toggle too: with nothing running, a press means start.
    public static func followUp(
        requestedOn: Bool,
        outcome: YapDictationIntentOutcome
    ) -> YapControlIntentFollowUp {
        guard outcome.needsForeground else { return .none }
        return requestedOn ? .continueInForeground : .clearStaleFlag
    }
}

// MARK: - Starting A Dictation In The Dynamic Island

/// Keeps track of a Dynamic Island dictation that has been asked for and is not recording
/// yet.
///
/// The Live Activity comes first, all the way into ActivityKit, and only then the
/// microphone. For that moment nothing is recording, and a second press used to find
/// "nothing running": another On started a second session, and Off did nothing while the
/// first went on to open the microphone. The start is now on record from before the wait.
public struct YapIslandStartGate: Equatable, Sendable {
    public enum Decision: Equatable, Sendable {
        /// Already where it was asked to be.
        case unchanged
        case start
        /// Off, while the start is still on its way: call it off.
        case cancelPendingStart
        /// Off, while recording: finish and deliver.
        case finish
    }

    /// How a start ended.
    public enum StartResult: Equatable, Sendable {
        case started
        /// Called off, or replaced, before the microphone was touched.
        case cancelled
        case microphoneUnavailable

        /// What the intent that asked for it reports. A start that was called off is not
        /// a microphone that failed: Yap is not brought forward for it.
        public var intentOutcome: YapDictationIntentOutcome {
            switch self {
            case .started: return .started
            case .cancelled: return .unchanged
            case .microphoneUnavailable: return .microphoneUnavailable
            }
        }
    }

    /// The start that is on its way; `nil` when none is.
    public private(set) var pendingID: UUID?

    public init() {}

    public var isStarting: Bool {
        pendingID != nil
    }

    /// A dictation counts as running from the press that asked for it.
    public func isRunning(isRecording: Bool) -> Bool {
        isRecording || pendingID != nil
    }

    public func decide(wantsActive: Bool, isRecording: Bool) -> Decision {
        if wantsActive {
            return isRunning(isRecording: isRecording) ? .unchanged : .start
        }
        if isRecording {
            return .finish
        }
        return pendingID != nil ? .cancelPendingStart : .unchanged
    }

    /// A start begins. Whatever was pending before is replaced, and will find that out.
    public mutating func begin(id: UUID = UUID()) -> UUID {
        pendingID = id
        return id
    }

    /// Asked after every wait: is this start still the one that is wanted?
    public func isPending(_ id: UUID) -> Bool {
        pendingID == id
    }

    /// The start is over, one way or the other. Returns whether it was still wanted.
    @discardableResult
    public mutating func finish(_ id: UUID) -> Bool {
        guard pendingID == id else { return false }
        pendingID = nil
        return true
    }

    /// Calls off the start that is on its way. Returns whether there was one.
    @discardableResult
    public mutating func cancel() -> Bool {
        guard pendingID != nil else { return false }
        pendingID = nil
        return true
    }
}

// MARK: - Finishing A Dictation In The Dynamic Island

/// An Action Button dictation that shows only in the Dynamic Island and on the Lock Screen.
public enum YapIslandDictation: Equatable, Sendable {
    case listening(startedAt: Date)
    /// Stopped: the words are being transcribed, cleaned up and sent to the Mac.
    case finishing(startedAt: Date, text: String)
    case completed(startedAt: Date, text: String, completion: YapDictationCompletion)

    public var startedAt: Date {
        switch self {
        case .listening(let startedAt), .finishing(let startedAt, _), .completed(let startedAt, _, _):
            return startedAt
        }
    }

    public var isFinishing: Bool {
        if case .finishing = self { return true }
        return false
    }

    public var isCompleted: Bool {
        if case .completed = self { return true }
        return false
    }

    /// What a dictation that is still being finished turns into when the time there is
    /// for it has run out: a result, so that the Live Activity never stays on
    /// "Transcribing…". `nil` for one that is not being finished: there is nothing to
    /// give up on while it is still recording, and a result stays the result it is.
    ///
    /// - Parameter savedText: the dictation's words, when they are already in history
    ///   and on the clipboard and only the paste was still on its way. The result then
    ///   says "Copied", which is true. `nil` when the words never came back: the result
    ///   says that it did not work.
    public func timedOut(savedText: String?) -> YapIslandDictation? {
        guard case .finishing(let startedAt, _) = self else { return nil }
        let text = savedText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else {
            return .completed(startedAt: startedAt, text: "", completion: .timedOut)
        }
        return .completed(
            startedAt: startedAt,
            text: text,
            completion: YapDictationCompletion(outcome: nil, text: text)
        )
    }
}

/// The wait an App Intent does for a stopped dictation to be delivered.
public enum YapIslandDeliveryWait {
    public enum Outcome: Equatable, Sendable {
        /// Nothing is pending any more.
        case delivered
        /// The time ran out with the delivery still pending. The caller has to give up on
        /// it (`YapIslandDictation.timedOut`): iOS may suspend Yap the moment the intent
        /// returns, and nothing would ever finish it.
        case timedOut
        /// The task that was waiting was cancelled with the delivery still pending. The
        /// delivery is still wanted; it is the intent nobody waits for any more. The
        /// caller sees the delivery through in a task of its own.
        case cancelled
    }

    /// Waits until `isPending` says no, until `cap` seconds have passed, or until the
    /// task that is waiting is cancelled, whichever comes first.
    ///
    /// A cancelled wait ends at once (`YapPolling.pause`). It used to go on to the end of
    /// `cap` without ever sleeping, asking `isPending` on the main actor all the while.
    @MainActor
    public static func run(
        cap: TimeInterval = YapIslandDictationTiming.finishSafetyCap,
        poll: TimeInterval = 0.05,
        isPending: @MainActor () -> Bool
    ) async -> Outcome {
        let deadline = Date().addingTimeInterval(max(0, cap))
        while isPending() {
            guard Date() < deadline else { return .timedOut }
            guard await YapPolling.pause(max(0.001, poll)) else {
                return .cancelled
            }
        }
        return .delivered
    }
}

// MARK: - Ambient Listening And Meetings From A Shortcut

/// What a shortcut asks of Ambient Listening or of a meeting recording.
public enum YapSessionToggleAction: String, CaseIterable, Sendable {
    /// Start it if it is not running, stop it if it is.
    case toggle
    case start
    case stop

    /// Whether it should be running once the shortcut has run.
    public func wantsActive(isRunning: Bool) -> Bool {
        switch self {
        case .toggle: return !isRunning
        case .start: return true
        case .stop: return false
        }
    }

    /// What it asks for in a process iOS has only just launched, where nothing is running:
    /// a toggle there means start. This is what `YapControlIntentPolicy.followUp` is told,
    /// so a stop never brings Yap forward and never starts anything.
    public var wantsActiveFromCold: Bool {
        wantsActive(isRunning: false)
    }
}

/// Ambient Listening and a meeting recording, as the controls and shortcuts see them.
///
/// The two share one microphone. A meeting is recorded on top of Ambient Listening when
/// that is on: the Live Activity shows the meeting, and goes back to Ambient when the
/// meeting is stopped. Each has its own control, and each control only ever speaks for
/// its own session.
public struct YapSessionControlState: Equatable, Sendable {
    public var isAmbientListening: Bool
    public var isMeetingRecording: Bool

    public static let idle = YapSessionControlState(isAmbientListening: false, isMeetingRecording: false)

    public init(isAmbientListening: Bool, isMeetingRecording: Bool) {
        self.isAmbientListening = isAmbientListening
        self.isMeetingRecording = isMeetingRecording
    }

    /// The microphone is taking the conversation in, for either of them.
    public var isCapturing: Bool {
        isAmbientListening || isMeetingRecording
    }

    /// What the control of `kind` shows. Yap Ambient stays lit under a meeting: Ambient
    /// Listening is still on, and is what is left when the meeting is stopped.
    public func isControlOn(_ kind: String) -> Bool {
        switch kind {
        case YapControlKind.ambient: return isAmbientListening
        case YapControlKind.meeting: return isMeetingRecording
        default: return false
        }
    }
}

/// The one thing a press does to Ambient Listening or to a meeting recording.
public enum YapSessionControlStep: Equatable, Sendable {
    /// Ambient Listening comes on. Under a meeting that is being recorded it joins the
    /// microphone the meeting already has.
    case startAmbient
    /// Ambient Listening goes off, and nothing else: a meeting on top of it keeps the
    /// microphone and goes on recording.
    case stopAmbient
    /// A meeting is recorded from nothing: the Live Activity first, then the microphone.
    case startMeeting
    /// Ambient Listening already has the microphone: the meeting starts on it at once,
    /// like "Meeting" on the Ambient Live Activity.
    case promoteAmbientToMeeting
    /// The meeting is stopped and saved. Ambient Listening underneath, if on, carries on.
    case stopMeeting
}

public enum YapSessionControlPolicy {
    /// What `action` does to Ambient Listening; `nil` when it is already where it was
    /// asked to be. Never a step that touches the meeting.
    public static func ambient(
        _ action: YapSessionToggleAction,
        in state: YapSessionControlState
    ) -> YapSessionControlStep? {
        let wantsActive = action.wantsActive(isRunning: state.isAmbientListening)
        guard wantsActive != state.isAmbientListening else { return nil }
        return wantsActive ? .startAmbient : .stopAmbient
    }

    /// What `action` does to the meeting recording; `nil` when it is already where it was
    /// asked to be. Never a step that turns Ambient Listening off.
    public static func meeting(
        _ action: YapSessionToggleAction,
        in state: YapSessionControlState
    ) -> YapSessionControlStep? {
        let wantsActive = action.wantsActive(isRunning: state.isMeetingRecording)
        guard wantsActive != state.isMeetingRecording else { return nil }
        guard wantsActive else { return .stopMeeting }
        return state.isAmbientListening ? .promoteAmbientToMeeting : .startMeeting
    }

    /// What is running once `step` has been carried out.
    public static func applying(
        _ step: YapSessionControlStep,
        to state: YapSessionControlState
    ) -> YapSessionControlState {
        var next = state
        switch step {
        case .startAmbient: next.isAmbientListening = true
        case .stopAmbient: next.isAmbientListening = false
        case .startMeeting, .promoteAmbientToMeeting: next.isMeetingRecording = true
        case .stopMeeting: next.isMeetingRecording = false
        }
        return next
    }

    /// Whether the microphone may be let go once `step` has been carried out: only when
    /// neither Ambient Listening nor a meeting is left to hear with it.
    public static func releasesMicrophone(
        after step: YapSessionControlStep,
        in state: YapSessionControlState
    ) -> Bool {
        state.isCapturing && !applying(step, to: state).isCapturing
    }
}

// MARK: - Telling The Controls

/// Remembers what a control was last told, so that it is renewed while a recording lasts
/// and redrawn when the recording ends.
///
/// The flag in the App Group carries the time it was written, and one that is too old is
/// read as left behind by a crash. A dictation with pauses in it can outlast that. So the
/// flag is written again every minute while the dictation is recording *or paused*, and at
/// the end the control is redrawn even if the flag had already run out: iOS keeps showing
/// the value it was last given until it is told to ask again.
public struct YapControlActivityPublisher: Equatable, Sendable {
    /// How often the flag is written again while a recording lasts.
    public static let renewalInterval: TimeInterval = 60

    /// What the control was last told; `nil` before it was told anything.
    public private(set) var lastPublished: Bool?
    public private(set) var lastRenewedAt: Date?

    public init() {}

    /// Notes that the flag has just been written as `isActive`. Returns whether the
    /// control has to be redrawn.
    ///
    /// - Parameter storeChanged: writing it changed what the store reads as. Also true
    ///   when an active flag is renewed after it had run out.
    public mutating func publish(_ isActive: Bool, storeChanged: Bool, now: Date = Date()) -> Bool {
        let needsReload = storeChanged || lastPublished != isActive
        lastPublished = isActive
        lastRenewedAt = isActive ? now : nil
        return needsReload
    }

    /// The recording is still going and its flag has not been written for a while.
    public func isRenewalDue(now: Date = Date()) -> Bool {
        guard lastPublished == true, let lastRenewedAt else { return false }
        return now.timeIntervalSince(lastRenewedAt) >= Self.renewalInterval - 0.001
    }
}

// MARK: - Updates Waiting For ActivityKit

/// What is waiting to be sent while an update is on its way.
///
/// The waveform asks for an update several times a second, and each one waits for the
/// one before it. When ActivityKit is slow they pile up, and a result ("Pasted into
/// Notes") is then shown only after a row of bars nobody needs any more. Of updates that
/// only redraw, the newest replaces the one still waiting; anything that must happen (a
/// result with its alert, the end of the activity) keeps its place.
public struct YapCoalescingQueue<Element> {
    private var waiting: [(element: Element, coalesces: Bool)] = []

    public init() {}

    public var count: Int {
        waiting.count
    }

    public var isEmpty: Bool {
        waiting.isEmpty
    }

    /// - Parameter coalesces: only the newest of these is worth sending.
    public mutating func enqueue(_ element: Element, coalesces: Bool) {
        if coalesces, let last = waiting.last, last.coalesces {
            waiting[waiting.count - 1] = (element, true)
        } else {
            waiting.append((element, coalesces))
        }
    }

    /// The next one to send, oldest first.
    public mutating func next() -> Element? {
        waiting.isEmpty ? nil : waiting.removeFirst().element
    }
}
