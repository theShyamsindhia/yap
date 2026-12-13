import Foundation
import os

/// Invalidated synchronously by a privacy, focus or playback reset while
/// the hook queue rechecks its on-disk approval.
final class LylaRunPermit: Sendable {
    private let valid = OSAllocatedUnfairLock(initialState: true)
    func cancel() { valid.withLock { $0 = false } }
    func consume() -> Bool { valid.withLock { state in
        defer { state = false }
        return state
    } }
}

/// Only these scoped operations can be requested by hands-free commands.
/// The coordinator never chooses a new target for an existing draft.
protocol LylaTarget: Equatable, Sendable {
    associatedtype Button: Equatable
    var appLaunchOnly: Bool { get }
    func editorValue() -> String?
    func insert(_ body: String) -> Bool
    func sendButton() -> Button?
    func press(_ button: Button) -> Bool
    func visibleNarration() async -> String?
}

extension LylaTarget { var appLaunchOnly: Bool { false } }

protocol LylaPlayback: AnyObject {
    var playbackID: UInt64? { get }
    func readPrivately(_ text: String)
    func stopReading()
}

enum LylaNarrationStep: Sendable { case scan, play }

typealias LylaAssistant = LylaCoordinator<LylaFocus>

/// Called on the main thread. Async recognition and AX scans must revalidate their
/// original target and generation after suspension, even if cancellation was ignored.
final class LylaCoordinator<Target: LylaTarget>: @unchecked Sendable {
    private let speaker: LylaPlayback
    private let focus: () -> Target?
    private let transcribe: @MainActor ([Float]) async throws -> String?
    private let canRead: () -> Bool
    private let notify: (String) -> Void
    private let allowSend: Bool
    var customCommands: () -> [EventHook] = { [] }
    var runCommand: (EventHook, [EventHook], LylaRunPermit) -> Void = { _, _, _ in }
    var authorizeNarration: @MainActor (EventHook, [EventHook], LylaRunPermit, LylaNarrationStep) async -> Bool = { _, _, _, _ in false }
    private var permit: LylaRunPermit?
    private let clock: () -> TimeInterval
    private var gate = LylaUtterance()
    private var origin: Target?
    private var commands = LylaCommands<Target>()
    private var button: Target.Button?
    private var epoch = 0
    private var reading: UInt64?
    private var readingScreen = false
    private var listenFrom: TimeInterval = 0
    private var lastChunk: TimeInterval?
    private var monitor: Timer?
    private(set) var operation: Task<Void, Never>?

    init(speaker: LylaPlayback, allowSend: Bool, focus: @escaping () -> Target?,
         transcribe: @escaping @MainActor ([Float]) async throws -> String?, canRead: @escaping () -> Bool,
         notify: @escaping (String) -> Void, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.speaker = speaker
        self.focus = focus
        self.transcribe = transcribe
        self.canRead = canRead
        self.allowSend = allowSend
        self.notify = notify
        self.clock = clock
    }

    func reset() {
        permit?.cancel()
        permit = nil
        epoch &+= 1
        operation?.cancel()
        operation = nil
        gate = LylaUtterance()
        origin = nil
        lastChunk = nil
        commands = LylaCommands()
        button = nil
        monitor?.invalidate()
        monitor = nil
        if let reading, reading == speaker.playbackID { speaker.stopReading() }
        reading = nil
        readingScreen = false
        listenFrom = clock() + 1
    }

    func playbackChanged() {
        // Pause and rate changes preserve ownership. A replacement belongs to the user.
        if let reading, reading == speaker.playbackID { return }
        reset()
    }

    private func watch(_ target: Target) {
        origin = target
        monitor?.invalidate()
        let timer = Timer(timeInterval: 0.35, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.revalidate()
        }
        monitor = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func revalidate() {
        guard let origin, origin == focus(), reading == speaker.playbackID,
              !readingScreen || canRead() else { reset(); return }
        commands.invalidate(unless: origin, now: clock())
        if !commands.pending && reading == nil && operation == nil && !gate.active {
            button = nil
            self.origin = nil
            monitor?.invalidate()
            monitor = nil
        }
    }

    func ingest(_ samples: [Float], speech: Bool, blocked: Bool, suppressed: Bool, captured: TimeInterval) {
        let now = clock()
        guard !blocked, reading == speaker.playbackID, !suppressed || reading != nil else {
            reset()
            return
        }
        // HAL can deliver pre-roll in a batch. A stale quiet lead must never cancel
        // the next fresh wake phrase. A gap during a command discards the entire take.
        guard captured <= now, now - captured < 0.75 else {
            if gate.active || commands.pending || operation != nil { reset() }
            else { gate = LylaUtterance() }
            return
        }
        // The timestamp marks the end of the chunk. A follow-up cannot use any
        // speech queued before the insertion or the confirmation prompt finished.
        guard captured >= listenFrom + Double(samples.count) / 16000 else {
            if gate.active || (speech && commands.pending) { reset() }
            else { gate = LylaUtterance() }
            return
        }
        if operation != nil {
            if speech && reading == nil { reset() }
            return
        }
        if gate.active, let lastChunk, captured <= lastChunk || captured - lastChunk > 0.75 {
            reset()
            return
        }
        lastChunk = captured
        if speech && !gate.active {
            guard let target = focus(), origin == nil || target == origin else { reset(); return }
            commands.invalidate(unless: target, now: now)
            watch(target)
        }
        guard let pcm = gate.feed(samples, speech: speech, allowQuietAppLaunch: reading == nil && !commands.pending)
        else { return }
        guard let target = origin, target == focus() else { reset(); return }
        let singleWordOnly = gate.singleWordOnly
        let appOnly = gate.appLaunchOnly || target.appLaunchOnly
        if appOnly {
            guard reading == nil, !commands.pending, customCommands().contains(where: {
                singleWordOnly ? $0.lyla?.isSingleWordLauncher == true : $0.lyla?.action == .app
            })
            else { return }
        }
        let ticket = epoch
        let playback = reading
        operation = Task { @MainActor [weak self, transcribe] in
            guard !Task.isCancelled else { return }
            let transcript = try? await transcribe(pcm)
            guard let self, ticket == self.epoch, !Task.isCancelled else { return }
            defer { if ticket == self.epoch { self.operation = nil } }
            guard self.clock() - captured < 4, target == self.focus(), playback == self.speaker.playbackID else {
                self.reset()
                return
            }
            let intent = LylaIntent.admitted(transcript, duringPlayback: playback != nil)
            if playback != nil {
                if intent == .stop || intent == .cancel { self.reset() }
                return
            }
            // Built-in commands (especially dictate and confirm send) always win.
            // Never interpret a pending send response as a custom action.
            if intent == nil, !self.commands.pending, let transcript, !transcript.isEmpty {
                let commands = self.customCommands()
                if !commands.isEmpty {
                    let match = await Task.detached(priority: .userInitiated) {
                        LylaMatcher.match(transcript, rules: LylaTrigger.rules(commands))
                    }.value
                    guard ticket == self.epoch, !Task.isCancelled, self.clock() - captured < 4,
                          self.speaker.playbackID == nil, target == self.focus(),
                          self.customCommands() == commands else { return }
                    if let match, let selected = commands.first(where: { $0.id == match.id }),
                       !appOnly || (selected.lyla?.action == .app && match.score == 1),
                       !singleWordOnly || (selected.lyla?.isSingleWordLauncher == true &&
                           LylaMatcher.normalizedPhrase(transcript) == selected.lyla.flatMap { LylaMatcher.normalizedPhrase($0.phrase) }) {
                        if selected.lyla?.action.isNarration == true {
                            await self.narrate(target: target, ticket: ticket, command: selected,
                                               matching: commands, captured: captured)
                            return
                        }
                        self.reset()
                        let permit = LylaRunPermit()
                        self.permit = permit
                        self.runCommand(selected, commands, permit)
                        return
                    }
                }
            }
            if !appOnly { await self.perform(intent, target: target, ticket: ticket) }
        }
    }

    @MainActor private func perform(_ intent: LylaIntent?, target: Target, ticket: Int) async {
        let value: String?
        switch intent {
        case .dictate: value = target.editorValue()
        case .requestSend, .confirmSend:
            commands.invalidate(unless: target, now: clock())
            guard allowSend, commands.pending, button != nil else { reset(); return }
            value = target.editorValue()
        default: value = nil
        }
        let priorExpiry = commands.expiresAt
        let effect = commands.receive(intent, target: target, value: value, now: clock(), allowSend: allowSend)
        let armedButton = button
        button = nil
        switch effect {
        case .insert(let body):
            guard target.editorValue() == "", target == focus(), target.insert(body),
                  target == focus(), target.editorValue()?.utf8.elementsEqual(body.utf8) == true
            else { reset(); return }
            if allowSend { button = target.sendButton() }
            notify("Draft inserted")
            listenFrom = clock()
        case .ask:
            guard let armedButton, let priorExpiry, armedButton == target.sendButton(),
                  target == focus(), clock() < priorExpiry else { reset(); return }
            button = armedButton
            notify("Say “Hey Lyla, confirm send” within 8 seconds")
            listenFrom = clock()
        case .submit(let body):
            // AX round trips can outlast the remaining confirmation window.
            guard let armedButton, let priorExpiry, armedButton == target.sendButton(),
                  target.editorValue()?.utf8.elementsEqual(body.utf8) == true, target == focus(), clock() < priorExpiry
            else { reset(); return }
            if !target.press(armedButton) { notify("Couldn’t press Send") }
        case .read:
            await narrate(target: target, ticket: ticket)
        case .stop, .cancelled: reset()
        case .none: break
        }
    }

    @MainActor private func narrate(target: Target, ticket: Int, command: EventHook? = nil,
                                    matching snapshot: [EventHook] = [], captured: TimeInterval? = nil) async {
        let screen = command == nil || command?.lyla?.action == .narrateScreen
        func current() -> Bool {
            ticket == epoch && !Task.isCancelled && speaker.playbackID == nil &&
                (!screen || canRead()) && target == focus() &&
                (command == nil || customCommands() == snapshot) &&
                (captured.map { clock() - $0 < 4 } ?? true)
        }
        func authorized(_ step: LylaNarrationStep) async -> Bool {
            guard let command else { return true }
            let check = LylaRunPermit()
            permit = check
            defer { if permit === check { permit = nil } }
            return await authorizeNarration(command, snapshot, check, step)
        }

        let text: String
        if screen {
            guard canRead() else {
                if command != nil { notify("Enable “Use what’s on screen” in Dictation") }
                return
            }
            guard await authorized(.scan), current() else { return }
            let visible = await target.visibleNarration()
            guard current() else { return }
            guard let visible else { notify("No readable text in this window"); return }
            // Format once before either local voice sees the screen. Saved
            // messages below are literal, and neither path needs an LLM.
            text = await Task.detached(priority: .userInitiated) {
                SpeechFormatter.cleanScreen(visible)
            }.value
            guard current() else { return }
            guard !text.isEmpty else { notify("No readable text in this window"); return }
        } else {
            guard let trigger = command?.lyla, trigger.action == .speak else { return }
            text = trigger.value
        }
        guard await authorized(.play), current() else { return }
        speaker.readPrivately(text)
        reading = speaker.playbackID
        readingScreen = screen && reading != nil
    }
}
