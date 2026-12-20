import XCTest
@testable import YapCore

/// Regression tests for the round 1 review of build 7 (0.1.86): eleven major findings and
/// five minor ones in the Live Activity, the capture boxes and the controls. Each section
/// names the finding it holds in place.
final class YapRecordingSafetyTests: XCTestCase {
    // MARK: - Helpers

    private typealias Content = YapLiveActivityContent

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let rate = 16_000.0

    private func makeStore() -> (YapSharedStore, () -> Void) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("YapRecordingSafetyTests-\(UUID().uuidString)", isDirectory: true)
        let suiteName = "com.yap.tests.safety.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let store = YapSharedStore(
            customContainerURL: tempDir,
            customDefaults: defaults,
            enableDarwinNotifications: false
        )
        return (store, {
            try? FileManager.default.removeItem(at: tempDir)
            defaults.removePersistentDomain(forName: suiteName)
        })
    }

    private func json(_ content: Content) throws -> String {
        String(decoding: try JSONEncoder().encode(content), as: UTF8.self)
    }

    private func silence(_ seconds: Double) -> [Float] {
        [Float](repeating: 0, count: Int(seconds * rate))
    }

    private func tone(_ seconds: Double, amplitude: Float = 0.3) -> [Float] {
        (0..<Int(seconds * rate)).map { amplitude * sin(Float($0) * 2 * .pi * 220 / Float(rate)) }
    }

    /// Speech-like audio: syllables with short gaps between them.
    private func talking(_ seconds: Double) -> [Float] {
        var samples: [Float] = []
        let total = Int(seconds * rate)
        while samples.count < total {
            samples += tone(0.28)
            samples += silence(0.08)
        }
        return Array(samples.prefix(total))
    }

    /// Feeds `samples` in buffers the size the microphone tap delivers.
    private func feed(_ core: inout YapAmbientCaptureCore, _ samples: [Float]) -> [YapAmbientCaptureCore.Captured] {
        var found: [YapAmbientCaptureCore.Captured] = []
        var index = 0
        while index < samples.count {
            let end = min(samples.count, index + 341)
            found += core.append(Array(samples[index..<end]), level: 0.4)
            index = end
        }
        return found
    }

    /// Lets every task that is ready run, so a test can look at where they stopped.
    private func settle(_ turns: Int = 20) async {
        for _ in 0..<turns {
            await Task.yield()
        }
    }

    private func waitUntil(
        _ what: String,
        timeout: TimeInterval = 5,
        _ condition: @MainActor () async -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("Timed out waiting for \(what)")
    }

    // MARK: - MAJOR 1: Privacy Lock Leaks Nothing About A Result

    private var everyCompletion: [YapDictationCompletion] {
        let text = "ship the keyboard build at four today"
        return [
            YapDictationCompletion(outcome: nil, text: text),
            YapDictationCompletion(outcome: .pasted(appName: "Messages", macName: "Raj's MacBook Pro"), text: text),
            YapDictationCompletion(outcome: .unreachable, text: text),
            .insertedInKeyboard(text: text),
            .meetingSaved(turnCount: 12, duration: 302),
            .meetingEnded(turnCount: 0, duration: 0),
            .nothingHeard,
            .failed("Messages on Raj's MacBook Pro refused 7 words")
        ]
    }

    func testLockedCompletionSaysWhatHappenedAndNothingElse() {
        let expected: [YapDictationCompletion.Kind: String] = [
            .copied: "Copied",
            .pastedOnMac: "Pasted",
            .insertedInKeyboard: "Inserted",
            .meetingSaved: "Meeting saved",
            .nothingHeard: "Nothing heard",
            .failed: "Couldn't dictate"
        ]
        for completion in everyCompletion {
            let locked = completion.redactedForPrivacyLock()
            XCTAssertEqual(locked.kind, completion.kind, "the symbol still says how it went")
            XCTAssertEqual(locked.title, expected[completion.kind])
            XCTAssertNil(locked.appName)
            XCTAssertNil(locked.macName)
            XCTAssertEqual(locked.wordCount, 0)
            for text in [locked.title, locked.detail] {
                XCTAssertNil(text.rangeOfCharacter(from: .decimalDigits), "no counts or durations: \(text)")
                for leak in ["Messages", "Raj", "MacBook", "word", "turn"] {
                    XCTAssertFalse(text.contains(leak), "\(text) leaks \(leak)")
                }
            }
        }
        XCTAssertEqual(expected.count, 6, "every kind of result has locked words of its own")
    }

    /// The whole content state, as ActivityKit stores it: no app, no computer, no count.
    func testLockedContentStateJSONLeaksNoAppNameComputerNameOrCount() throws {
        for completion in everyCompletion {
            let snapshot = YapLiveSessionSnapshot.completed(
                startedAt: now,
                text: "ship the keyboard build at four today",
                completion: completion,
                privacyLockEnabled: true
            )
            let content = Content(snapshot)
            let encoded = try json(content)

            for leak in ["Messages", "Raj", "MacBook", "keyboard build", "words", "turns", "5:02"] {
                XCTAssertFalse(encoded.contains(leak), "\(completion.kind): the state leaks \(leak): \(encoded)")
            }
            XCTAssertFalse(encoded.contains("appName"), "\(completion.kind): no app name is stored at all")
            XCTAssertFalse(encoded.contains("macName"), "\(completion.kind): no computer name is stored at all")
            XCTAssertTrue(encoded.contains(#""wordCount":0"#), encoded)
            XCTAssertTrue(encoded.contains(#""turnCount":0"#), encoded)

            XCTAssertTrue(content.isPrivacyLocked)
            XCTAssertEqual(content.turnCount, 0)
            XCTAssertEqual(content.completion?.wordCount, 0)
            XCTAssertNil(content.completion?.appName)
            XCTAssertNil(content.completion?.macName)
            XCTAssertEqual(content.completion, completion.redactedForPrivacyLock())
            // What the widget draws comes from the same redacted state.
            XCTAssertEqual(content.titleText, completion.redactedForPrivacyLock().title)
            XCTAssertEqual(content.bodyText.contains("Messages"), false)
        }
    }

    func testAnUnlockedResultStillSaysWhereTheTextWent() throws {
        let completion = YapDictationCompletion(
            outcome: .pasted(appName: "Messages", macName: "Raj's MacBook Pro"),
            text: "one two three"
        )
        let content = Content(.completed(startedAt: now, text: "one two three", completion: completion))
        XCTAssertFalse(content.isPrivacyLocked)
        XCTAssertEqual(content.titleText, "Pasted into Messages on Raj's MacBook Pro")
        XCTAssertEqual(content.completion?.appName, "Messages")
        XCTAssertEqual(content.completion?.wordCount, 3)
        XCTAssertEqual(content.turnCount, 3)
    }

    /// The banner's words go to the system as well (and to an Apple Watch).
    func testLockedBannerLeaksNothingEither() {
        for completion in everyCompletion {
            let alert = YapLiveActivityAlert(completion: completion, privacyLockEnabled: true)
            let locked = completion.redactedForPrivacyLock()
            XCTAssertEqual(alert.title, locked.title)
            XCTAssertEqual(alert.body, locked.detail)
            for text in [alert.title, alert.body] {
                XCTAssertNil(text.rangeOfCharacter(from: .decimalDigits), text)
                XCTAssertFalse(text.contains("Messages"), text)
                XCTAssertFalse(text.contains("Raj"), text)
            }
        }
    }

    // MARK: - MAJOR 2: A Pause Pressed Before The Microphone Is Up

    func testADictationPausedBeforeItBeginsRecordsNothingUntilResumed() {
        var capture = YapGatedSampleBuffer()
        // Pause arrives while the microphone is still coming up: there is no capture yet.
        XCTAssertFalse(capture.setPaused(true), "nothing to pause before the capture is open")

        // The capture opens with the pause it was asked for, in one step.
        let generation = capture.begin(paused: true)
        XCTAssertFalse(capture.admitsAudio)
        XCTAssertTrue(capture.isPaused)

        let buffer = tone(0.02)
        for _ in 0..<500 {
            XCTAssertFalse(capture.append(buffer, generation: generation))
        }
        XCTAssertEqual(capture.samples.count, 0, "every sample that came in while paused was dropped")
        XCTAssertEqual(capture.droppedSampleCount, 500 * buffer.count)

        XCTAssertTrue(capture.setPaused(false))
        XCTAssertTrue(capture.append(buffer, generation: generation))
        XCTAssertEqual(capture.samples.count, buffer.count, "recording starts with Resume")
        XCTAssertEqual(capture.end().count, buffer.count)
    }

    func testADictationThatBeginsUnpausedRecordsAtOnceAndKeepsWhatCameBeforeAPause() {
        var capture = YapGatedSampleBuffer()
        let generation = capture.begin(paused: false)
        let buffer = tone(0.1)
        XCTAssertTrue(capture.append(buffer, generation: generation))
        XCTAssertTrue(capture.setPaused(true))
        XCTAssertFalse(capture.setPaused(true), "pausing twice changes nothing")
        XCTAssertFalse(capture.append(buffer, generation: generation))
        XCTAssertTrue(capture.setPaused(false))
        XCTAssertTrue(capture.append(buffer, generation: generation))
        XCTAssertEqual(capture.samples.count, buffer.count * 2, "what came before the pause is still there")
    }

    func testAnEarlierCapturesAudioNeverReachesTheNextOne() {
        var capture = YapGatedSampleBuffer()
        let first = capture.begin(paused: false)
        _ = capture.end()
        let second = capture.begin(paused: true)
        XCTAssertNotEqual(first, second)
        // A buffer that was being converted when the first capture ended.
        XCTAssertFalse(capture.append(tone(0.1), generation: first))
        // And the new capture does not start out unpaused because the old one was.
        XCTAssertFalse(capture.append(tone(0.1), generation: second))
        XCTAssertEqual(capture.samples.count, 0)
    }

    func testAMeetingPausedBeforeItBeginsTakesNothingInUntilResumed() {
        var core = YapAmbientCaptureCore()
        // Paused before the microphone is up: there is nothing to pause yet.
        XCTAssertNil(core.setPaused(true, reason: .user))
        XCTAssertFalse(core.gate.isPaused)

        core.begin(pausedFor: [.user])
        XCTAssertFalse(core.admitsAudio)
        let spoken = feed(&core, silence(0.5) + talking(3) + silence(2))
        XCTAssertEqual(spoken.count, 0, "nothing said while paused becomes an utterance")
        XCTAssertEqual(core.ingestedSampleCount, 0, "not one sample reached the segmenter")
        XCTAssertEqual(core.takeLevel(), 0)

        XCTAssertNil(core.setPaused(false, reason: .user), "nothing was being said to hand over")
        XCTAssertTrue(core.admitsAudio)
        let after = feed(&core, silence(0.5) + talking(2) + silence(2))
        XCTAssertEqual(after.count, 1)
        XCTAssertGreaterThan(core.ingestedSampleCount, 0)
    }

    func testACaptureThatBeginsDuringADictationStartsSuspended() {
        var core = YapAmbientCaptureCore()
        core.begin(pausedFor: [.dictation])
        XCTAssertEqual(feed(&core, talking(2) + silence(2)).count, 0)
        XCTAssertEqual(core.ingestedSampleCount, 0)

        // Paused for two reasons, it stays paused until both are gone.
        _ = core.setPaused(true, reason: .user)
        _ = core.setPaused(false, reason: .dictation)
        XCTAssertFalse(core.admitsAudio)
        XCTAssertEqual(feed(&core, talking(2) + silence(2)).count, 0)
        _ = core.setPaused(false, reason: .user)
        XCTAssertTrue(core.admitsAudio)
    }

    func testPausingHandsOverWhatWasBeingSaid() {
        var core = YapAmbientCaptureCore()
        core.begin()
        XCTAssertEqual(feed(&core, silence(0.5) + talking(2)).count, 0, "still talking")
        let cut = core.setPaused(true, reason: .user)
        XCTAssertNotNil(cut, "the sentence in progress is handed over, not thrown away")
        XCTAssertNil(core.setPaused(true, reason: .user))
    }

    // MARK: - MAJOR 3: A Dictation Stopped While Parakeet Is Still Loading

    private actor LoadGate {
        private var isOpen = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private(set) var loads = 0

        func enter() async {
            loads += 1
            guard !isOpen else { return }
            await withCheckedContinuation { waiting.append($0) }
        }

        func open() {
            isOpen = true
            for continuation in waiting {
                continuation.resume()
            }
            waiting = []
        }
    }

    private struct ModelFailure: Error {}

    /// Run a hundred times over: every caller that waited for a load under way gets the
    /// model back from the wait, and the model is loaded once.
    func testEveryoneWaitingOnAColdLoadGetsTheModel() async throws {
        for round in 0..<100 {
            let loader = YapSharedLoader<String, String>()
            let gate = LoadGate()
            let load: @Sendable () async throws -> String = {
                await gate.enter()
                return "managers-\(round)"
            }

            // The warm-up starts the load as the dictation starts…
            let warmUp = Task { try await loader.value(for: "ane", load: load) }
            await waitUntil("the load to start") { await gate.loads == 1 }
            // …and Stop arrives while it is still loading: the final transcription (and
            // whoever else) now waits on the same load.
            let waiters = (0..<8).map { _ in
                Task { try await loader.value(for: "ane", load: load) }
            }
            await settle()
            let isLoaded = await loader.isLoaded("ane")
            XCTAssertFalse(isLoaded, "still loading")

            await gate.open()
            for waiter in waiters {
                let value = try await waiter.value
                XCTAssertEqual(value, "managers-\(round)", "a waiter came back without the model")
            }
            let warmed = try await warmUp.value
            XCTAssertEqual(warmed, "managers-\(round)")
            let loads = await gate.loads
            XCTAssertEqual(loads, 1, "loaded once, however many asked")
            let stored = await loader.loadedValue("ane")
            XCTAssertEqual(stored, "managers-\(round)")
        }
    }

    func testAFailedLoadThrowsToEveryWaiterAndCanBeTriedAgain() async throws {
        let loader = YapSharedLoader<String, String>()
        let gate = LoadGate()
        let failing: @Sendable () async throws -> String = {
            await gate.enter()
            throw ModelFailure()
        }
        let first = Task { try await loader.value(for: "ane", load: failing) }
        await waitUntil("the load to start") { await gate.loads == 1 }
        let second = Task { try await loader.value(for: "ane", load: failing) }
        await settle()
        await gate.open()

        for task in [first, second] {
            do {
                _ = try await task.value
                XCTFail("a load that failed must throw, never come back empty")
            } catch {
                XCTAssertTrue(error is ModelFailure)
            }
        }
        let isLoaded = await loader.isLoaded("ane")
        XCTAssertFalse(isLoaded)
        let isLoading = await loader.isLoading("ane")
        XCTAssertFalse(isLoading, "a failed load does not block the next one")

        let recovered = try await loader.value(for: "ane") { "managers" }
        XCTAssertEqual(recovered, "managers")
    }

    func testUnloadingDuringALoadStillAnswersTheWaiterButKeepsNothing() async throws {
        let loader = YapSharedLoader<String, String>()
        let gate = LoadGate()
        let waiter = Task {
            try await loader.value(for: "cpu") {
                await gate.enter()
                return "managers"
            }
        }
        await waitUntil("the load to start") { await gate.loads == 1 }
        await loader.unload("cpu")
        await gate.open()
        let value = try await waiter.value
        XCTAssertEqual(value, "managers", "whoever waited still gets what they waited for")
        let isLoaded = await loader.isLoaded("cpu")
        XCTAssertFalse(isLoaded, "unloaded means unloaded: the files may be about to be deleted")
    }

    func testReplacingOnlyReplacesWhatIsLoaded() async throws {
        let loader = YapSharedLoader<String, String>()
        await loader.replace("ane", with: "fresh")
        var isLoaded = await loader.isLoaded("ane")
        XCTAssertFalse(isLoaded)
        _ = try await loader.value(for: "ane") { "old" }
        await loader.replace("ane", with: "fresh")
        let value = await loader.loadedValue("ane")
        XCTAssertEqual(value, "fresh")
        await loader.unload()
        isLoaded = await loader.isLoaded("ane")
        XCTAssertFalse(isLoaded)
    }

    /// A recognizer whose model is missing fails; it does not answer "nothing was said".
    @MainActor
    func testAMissingModelHandsOnInsteadOfEndingAsNothingHeard() async {
        var tried: [YapTranscriptionPath] = []
        let result = await YapTranscriptionChain.run(
            paths: [.neuralEngine, .cpu, .system, .liveTranscript],
            liveTranscript: ""
        ) { path in
            tried.append(path)
            switch path {
            case .neuralEngine: return .failed
            case .cpu: return .answered("ship it at four")
            default: return .answered("never reached")
            }
        }
        XCTAssertEqual(result.text, "ship it at four")
        XCTAssertEqual(result.path, .cpu)
        XCTAssertEqual(tried, [.neuralEngine, .cpu])
    }

    @MainActor
    func testTheChainFallsThroughToAppleAndThenToTheLiveTranscript() async {
        var tried: [YapTranscriptionPath] = []
        let apple = await YapTranscriptionChain.run(
            paths: [.neuralEngine, .cpu, .system, .liveTranscript],
            liveTranscript: "live words"
        ) { path in
            tried.append(path)
            switch path {
            case .neuralEngine: return .timedOut
            case .cpu: return .failed
            default: return .answered("from apple")
            }
        }
        XCTAssertEqual(apple.text, "from apple")
        XCTAssertEqual(apple.path, .system)
        XCTAssertEqual(tried, [.neuralEngine, .cpu, .system])

        let live = await YapTranscriptionChain.run(
            paths: [.neuralEngine, .system, .liveTranscript],
            liveTranscript: "live words"
        ) { path in
            path == .system ? .skipped : .failed
        }
        XCTAssertEqual(live.text, "live words")
        XCTAssertEqual(live.path, .liveTranscript)
    }

    @MainActor
    func testARecognizerThatAnswersWithNothingSettlesIt() async {
        var tried = 0
        let result = await YapTranscriptionChain.run(
            paths: [.neuralEngine, .cpu, .system, .liveTranscript],
            liveTranscript: "stale"
        ) { _ in
            tried += 1
            return .answered("")
        }
        XCTAssertEqual(result.text, "")
        XCTAssertEqual(result.path, .neuralEngine)
        XCTAssertEqual(tried, 1)
        XCTAssertEqual(YapTranscriptionAttempt.answered("x").answer, "x")
        XCTAssertNil(YapTranscriptionAttempt.failed.answer)
    }

    func testLoadingIsNotTimedAsTranscribing() {
        // A cold load gets a wait of its own, longer than the recognizer's deadline in
        // the background, where a stall is otherwise the expected failure.
        XCTAssertGreaterThan(
            YapTranscriptionPlan.modelLoadDeadline(inBackground: true),
            YapTranscriptionPlan.neuralEngineDeadline(audioSeconds: 5, inBackground: true)
        )
        XCTAssertGreaterThanOrEqual(
            YapTranscriptionPlan.modelLoadDeadline(inBackground: false),
            YapTranscriptionPlan.modelLoadDeadline(inBackground: true)
        )
        XCTAssertLessThanOrEqual(
            YapTranscriptionPlan.modelLoadDeadline(inBackground: false),
            YapIslandDictationTiming.finishSafetyCap
        )
    }

    // MARK: - MAJOR 4: A Meeting Stopped While Its Microphone Is Coming Up

    @MainActor
    private final class StartProbe {
        var commits = 0
        var rollbacks = 0
        var enginesStarted = 0
        var log: [String] = []
    }

    private typealias Startup = YapStartCoordinator<String>

    @MainActor
    func testStoppingDuringStartupNeverOpensTheMicrophone() async {
        let coordinator = Startup()
        let probe = StartProbe()
        let permission = YapOneAnswer<Bool>()

        let start = Task { @MainActor in
            await coordinator.start(
                steps: [
                    { _ in
                        probe.log.append("permission")
                        _ = await permission.wait()
                        return nil
                    },
                    { _ in
                        probe.enginesStarted += 1
                        return nil
                    }
                ],
                rollback: { probe.rollbacks += 1 },
                commit: { probe.commits += 1 }
            )
        }
        await waitUntil("the start to reach the permission prompt") { probe.log == ["permission"] }
        XCTAssertTrue(coordinator.isStarting)
        let generation = coordinator.generation

        // Stop arrives while the prompt is up.
        XCTAssertFalse(coordinator.stop(), "nothing was running yet")
        XCTAssertGreaterThan(coordinator.generation, generation, "the generation only goes up")
        permission.give(true)

        let outcome = await start.value
        XCTAssertEqual(outcome, .cancelled, "called off is not a failure")
        XCTAssertEqual(probe.commits, 0, "the capture was never opened")
        XCTAssertEqual(probe.enginesStarted, 0, "and the engine never started: the next step did not run")
        XCTAssertEqual(probe.rollbacks, 1, "what the start set up was let go of")
        XCTAssertEqual(coordinator.phase, .idle)
    }

    /// The engine's own waits (its retry backoff) are covered too: the step is handed a
    /// way to ask, and an engine it started anyway is rolled back.
    @MainActor
    func testStoppingDuringTheEngineRetryRollsTheEngineBack() async {
        let coordinator = Startup()
        let probe = StartProbe()
        let backoff = YapOneAnswer<Bool>()

        let start = Task { @MainActor in
            await coordinator.start(
                steps: [
                    { _ in nil },
                    { isWanted in
                        probe.log.append("backoff")
                        _ = await backoff.wait()
                        guard isWanted() else {
                            probe.log.append("gave up")
                            return nil
                        }
                        probe.enginesStarted += 1
                        return nil
                    }
                ],
                rollback: { probe.rollbacks += 1 },
                commit: { probe.commits += 1 }
            )
        }
        await waitUntil("the engine step to be waiting") { probe.log == ["backoff"] }
        coordinator.stop()
        backoff.give(true)

        let outcome = await start.value
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(probe.log, ["backoff", "gave up"], "the step saw that it was no longer wanted")
        XCTAssertEqual(probe.enginesStarted, 0)
        XCTAssertEqual(probe.commits, 0)
        XCTAssertEqual(probe.rollbacks, 1)
    }

    @MainActor
    func testAStartThatIsNotStoppedCommitsOnce() async {
        let coordinator = Startup()
        let probe = StartProbe()
        let outcome = await coordinator.start(
            steps: [{ _ in nil }, { _ in nil }, { _ in nil }],
            rollback: { probe.rollbacks += 1 },
            commit: { probe.commits += 1 }
        )
        XCTAssertEqual(outcome, .started)
        XCTAssertEqual(probe.commits, 1)
        XCTAssertEqual(probe.rollbacks, 0)
        XCTAssertTrue(coordinator.isRunning)

        // Asked again while running: nothing to do.
        let again = await coordinator.start(steps: [{ _ in "never" }], rollback: {}, commit: { probe.commits += 1 })
        XCTAssertEqual(again, .started)
        XCTAssertEqual(probe.commits, 1)

        XCTAssertTrue(coordinator.stop(), "something was running")
        XCTAssertEqual(coordinator.phase, .idle)
    }

    @MainActor
    func testAFailedStepRollsBackAndSkipsTheRest() async {
        let coordinator = Startup()
        let probe = StartProbe()
        let outcome = await coordinator.start(
            steps: [
                { _ in "microphone denied" },
                { _ in
                    probe.enginesStarted += 1
                    return nil
                }
            ],
            rollback: { probe.rollbacks += 1 },
            commit: { probe.commits += 1 }
        )
        XCTAssertEqual(outcome, .failed("microphone denied"))
        XCTAssertEqual(probe.enginesStarted, 0)
        XCTAssertEqual(probe.commits, 0)
        XCTAssertEqual(probe.rollbacks, 1)
        XCTAssertEqual(coordinator.phase, .idle)
    }

    @MainActor
    func testASecondRequestJoinsTheStartThatIsUnderWay() async {
        let coordinator = Startup()
        let probe = StartProbe()
        let prompt = YapOneAnswer<Bool>()

        let first = Task { @MainActor in
            await coordinator.start(
                steps: [{ _ in
                    probe.log.append("first")
                    _ = await prompt.wait()
                    return nil
                }],
                rollback: { probe.rollbacks += 1 },
                commit: { probe.commits += 1 }
            )
        }
        await waitUntil("the first start to be waiting") { probe.log == ["first"] }
        let second = Task { @MainActor in
            await coordinator.start(
                steps: [{ _ in
                    probe.log.append("second")
                    return nil
                }],
                rollback: { probe.rollbacks += 1 },
                commit: { probe.commits += 1 }
            )
        }
        await settle()
        prompt.give(true)

        let firstOutcome = await first.value
        let secondOutcome = await second.value
        XCTAssertEqual(firstOutcome, .started)
        XCTAssertEqual(secondOutcome, .started)
        XCTAssertEqual(probe.log, ["first"], "the second request ran no steps of its own")
        XCTAssertEqual(probe.commits, 1, "one capture, not two")
    }

    @MainActor
    func testStoppingAnswersWhoeverJoinedAndANewStartIsNotUndoneByTheOldOne() async {
        let coordinator = Startup()
        let probe = StartProbe()
        let oldPrompt = YapOneAnswer<Bool>()

        let old = Task { @MainActor in
            await coordinator.start(
                steps: [{ _ in
                    probe.log.append("old")
                    _ = await oldPrompt.wait()
                    return nil
                }],
                rollback: { probe.log.append("old rollback") },
                commit: { probe.log.append("old commit") }
            )
        }
        await waitUntil("the old start to be waiting") { probe.log == ["old"] }
        let joined = Task { @MainActor in
            await coordinator.start(steps: [], rollback: {}, commit: {})
        }
        await settle()
        coordinator.stop()
        let joinedOutcome = await joined.value
        XCTAssertEqual(joinedOutcome, .cancelled)

        // Started again straight away, while the old start is still stuck in its prompt.
        let fresh = await coordinator.start(
            steps: [{ _ in nil }],
            rollback: { probe.log.append("new rollback") },
            commit: { probe.log.append("new commit") }
        )
        XCTAssertEqual(fresh, .started)

        // The old one comes back to find a newer capture running.
        oldPrompt.give(true)
        let oldOutcome = await old.value
        XCTAssertEqual(oldOutcome, .cancelled)
        XCTAssertEqual(probe.log, ["old", "new commit"], "it neither commits nor tears down the engine the new one uses")
        XCTAssertTrue(coordinator.isRunning)
    }

    // MARK: - MAJOR 5: A Control Asking For Off Never Starts A Recording

    func testOffNeverContinuesInTheForegroundWhateverTheOutcome() {
        let outcomes: [YapDictationIntentOutcome] = [
            .started, .finished, .openedInApp, .unchanged, .microphoneUnavailable, .appNotReady
        ]
        for outcome in outcomes {
            XCTAssertNotEqual(
                YapControlIntentPolicy.followUp(requestedOn: false, outcome: outcome),
                .continueInForeground,
                "off must never start a recording (\(outcome))"
            )
        }
    }

    func testColdLaunchOffClearsTheFlagAndColdLaunchOnComesForward() {
        // A process iOS has only just launched: there is no app model to ask.
        XCTAssertEqual(YapControlIntentPolicy.followUp(requestedOn: false, outcome: .appNotReady), .clearStaleFlag)
        XCTAssertEqual(YapControlIntentPolicy.followUp(requestedOn: true, outcome: .appNotReady), .continueInForeground)
        XCTAssertEqual(
            YapControlIntentPolicy.followUp(requestedOn: true, outcome: .microphoneUnavailable),
            .continueInForeground
        )
        for outcome in [YapDictationIntentOutcome.started, .finished, .openedInApp, .unchanged] {
            XCTAssertEqual(YapControlIntentPolicy.followUp(requestedOn: true, outcome: outcome), .none)
            XCTAssertEqual(YapControlIntentPolicy.followUp(requestedOn: false, outcome: outcome), .none)
            XCTAssertFalse(outcome.needsForeground)
        }
    }

    /// Both controls, end to end as far as the App Group goes: a flag left on by a
    /// process that is gone is cleared, nothing is started, and doing it again is the same.
    func testColdLaunchOffIsIdempotentOnBothControls() {
        for kind in [YapControlKind.dictate, YapControlKind.meeting] {
            let (store, cleanup) = makeStore()
            defer { cleanup() }
            XCTAssertTrue(store.setControlActive(kind, true, now: now))
            XCTAssertTrue(store.isControlActive(kind, now: now))

            for press in 1...3 {
                let followUp = YapControlIntentPolicy.followUp(requestedOn: false, outcome: .appNotReady)
                XCTAssertEqual(followUp, .clearStaleFlag)
                let changed = store.setControlActive(kind, false, now: now.addingTimeInterval(Double(press)))
                XCTAssertEqual(changed, press == 1, "only the first press has anything to clear")
                XCTAssertFalse(store.isControlActive(kind, now: now.addingTimeInterval(Double(press))))
            }
            // The other control was not touched.
            let other = kind == YapControlKind.dictate ? YapControlKind.meeting : YapControlKind.dictate
            XCTAssertFalse(store.isControlActive(other, now: now))
        }
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        XCTAssertFalse(store.setControlActive("com.yap-dictate.ios.control.unknown", true, now: now))
    }

    // MARK: - MAJOR 6: Presses While A Dictation Is Still Starting

    func testADuplicateOnWhileStartingChangesNothing() {
        var gate = YapIslandStartGate()
        XCTAssertEqual(gate.decide(wantsActive: true, isRecording: false), .start)
        let id = gate.begin()
        XCTAssertTrue(gate.isStarting)
        XCTAssertTrue(gate.isRunning(isRecording: false), "running from the press that asked for it")

        // The Live Activity is still being requested when the control is pressed again.
        XCTAssertEqual(gate.decide(wantsActive: true, isRecording: false), .unchanged)
        XCTAssertTrue(gate.isPending(id), "the first start is untouched")

        // The activity is up, the microphone starts, and the start comes off the record.
        XCTAssertTrue(gate.finish(id))
        XCTAssertFalse(gate.isStarting)
        XCTAssertEqual(gate.decide(wantsActive: true, isRecording: true), .unchanged)
    }

    func testOffWhileStartingCallsTheStartOff() {
        var gate = YapIslandStartGate()
        let id = gate.begin()
        XCTAssertEqual(gate.decide(wantsActive: false, isRecording: false), .cancelPendingStart)
        XCTAssertTrue(gate.cancel())

        // The start comes back from its wait and finds that it is no longer wanted.
        XCTAssertFalse(gate.isPending(id))
        XCTAssertFalse(gate.finish(id))
        let result = YapIslandStartGate.StartResult.cancelled
        XCTAssertEqual(result.intentOutcome, .unchanged, "called off is not a microphone that failed")
        XCTAssertFalse(result.intentOutcome.needsForeground)
        XCTAssertEqual(
            YapControlIntentPolicy.followUp(requestedOn: true, outcome: result.intentOutcome),
            .none,
            "so Yap is not brought forward to record after all"
        )

        XCTAssertFalse(gate.isRunning(isRecording: false))
        XCTAssertEqual(gate.decide(wantsActive: false, isRecording: false), .unchanged, "off twice is off")
        XCTAssertFalse(gate.cancel())
    }

    func testOnlyARealMicrophoneFailureAsksForTheForeground() {
        XCTAssertEqual(YapIslandStartGate.StartResult.started.intentOutcome, .started)
        XCTAssertEqual(YapIslandStartGate.StartResult.microphoneUnavailable.intentOutcome, .microphoneUnavailable)
        XCTAssertTrue(YapIslandStartGate.StartResult.microphoneUnavailable.intentOutcome.needsForeground)
    }

    func testOffWhileRecordingFinishesAndAReplacedStartKnowsIt() {
        var gate = YapIslandStartGate()
        XCTAssertEqual(gate.decide(wantsActive: false, isRecording: true), .finish)
        XCTAssertEqual(gate.decide(wantsActive: false, isRecording: false), .unchanged)

        let first = gate.begin()
        let second = gate.begin()
        XCTAssertFalse(gate.isPending(first), "replaced")
        XCTAssertTrue(gate.isPending(second))
        XCTAssertFalse(gate.finish(first))
        XCTAssertTrue(gate.isStarting, "finishing the old one does not take the new one off the record")
    }

    // MARK: - MAJOR 7: The Control's Flag Through A Long, Paused Dictation

    func testAPausedDictationLongerThanElevenMinutesStaysActiveAndCleansUp() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        var control = YapControlActivityPublisher()
        var reloads = 0
        func publish(_ isActive: Bool, at time: Date) {
            let changed = store.setDictationActive(isActive, now: time)
            if control.publish(isActive, storeChanged: changed, now: time) {
                reloads += 1
            }
        }

        // Without a heartbeat the flag runs out during a long pause: the bug.
        store.setDictationActive(true, now: now)
        XCTAssertFalse(store.isDictationActive(now: now.addingTimeInterval(YapDictationActivityState.lifetime + 1)))

        // With one: started, paused at 2 min, resumed at 7, paused at 9, resumed at 14,
        // finished at 20. The app looks every thirty seconds and writes when it is due.
        publish(true, at: now)
        XCTAssertEqual(reloads, 1)
        let transitions: Set<Int> = [120, 420, 540, 840]
        let finishedAt = 1_200
        for seconds in stride(from: 30, through: finishedAt, by: 30) {
            let time = now.addingTimeInterval(TimeInterval(seconds))
            if transitions.contains(seconds) || control.isRenewalDue(now: time) {
                publish(true, at: time)
            }
            XCTAssertTrue(store.isDictationActive(now: time), "the control went dark at \(seconds) s")
        }
        XCTAssertEqual(reloads, 1, "renewing a flag that is still good redraws nothing")

        publish(false, at: now.addingTimeInterval(20 * 60))
        XCTAssertEqual(reloads, 2)
        XCTAssertFalse(store.isDictationActive(now: now.addingTimeInterval(20 * 60)))
        XCTAssertFalse(control.isRenewalDue(now: now.addingTimeInterval(21 * 60)), "nothing to renew once it is over")
    }

    func testCleanupRedrawsTheControlEvenWhenTheFlagHadRunOut() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        var control = YapControlActivityPublisher()
        XCTAssertTrue(control.publish(true, storeChanged: store.setDictationActive(true, now: now), now: now))

        // The heartbeat was missed (Yap was suspended) and the flag ran out.
        let later = now.addingTimeInterval(YapDictationActivityState.lifetime + 60)
        XCTAssertFalse(store.isDictationActive(now: later))
        let changed = store.setDictationActive(false, now: later)
        XCTAssertFalse(changed, "the store sees no change: it already read as off")
        XCTAssertTrue(
            control.publish(false, storeChanged: changed, now: later),
            "the control was last told on, so it is redrawn regardless"
        )
        XCTAssertFalse(control.publish(false, storeChanged: false, now: later), "once is enough")
    }

    func testRenewingAFlagThatRanOutRedrawsTheControl() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        var control = YapControlActivityPublisher()
        _ = control.publish(true, storeChanged: store.setDictationActive(true, now: now), now: now)
        let later = now.addingTimeInterval(YapDictationActivityState.lifetime + 60)
        XCTAssertTrue(control.isRenewalDue(now: later))
        let changed = store.setDictationActive(true, now: later)
        XCTAssertTrue(changed, "it had gone dark, and is lit again")
        XCTAssertTrue(control.publish(true, storeChanged: changed, now: later))
        XCTAssertTrue(store.isDictationActive(now: later))
    }

    func testTheHeartbeatIsWellInsideTheFlagsLifetime() {
        XCTAssertLessThan(YapControlActivityPublisher.renewalInterval * 5, YapDictationActivityState.lifetime)
        XCTAssertLessThan(YapControlActivityPublisher.renewalInterval * 5, YapMeetingActivityState.lifetime)
        // A pause can last this long, twice over, inside one dictation.
        XCTAssertGreaterThan(YapIslandDictationTiming.pauseLimit * 2 + 10 * 60, YapDictationActivityState.lifetime)

        var control = YapControlActivityPublisher()
        XCTAssertFalse(control.isRenewalDue(now: now), "nothing has been published yet")
        XCTAssertTrue(control.publish(false, storeChanged: false, now: now), "a fresh launch tells the control once")
        _ = control.publish(true, storeChanged: true, now: now)
        XCTAssertFalse(control.isRenewalDue(now: now.addingTimeInterval(59)))
        XCTAssertTrue(control.isRenewalDue(now: now.addingTimeInterval(60)))
    }

    // MARK: - MAJOR 8: Record-First Never Streams To A Recognizer

    func testRecordFirstIsBufferOnlyWhicheverEngineIsInUse() {
        for usesParakeet in [true, false] {
            let mode = YapDictationCaptureMode.resolve(livePartials: false, usesParakeet: usesParakeet)
            XCTAssertTrue(mode.isBufferOnly)
            XCTAssertFalse(mode.streamsLiveRecognition, "nothing is recognized while the user talks")
            XCTAssertEqual(mode.usesParakeet, usesParakeet)
        }
        XCTAssertEqual(YapDictationCaptureMode.resolve(livePartials: false, usesParakeet: false), .bufferedSystem)
        XCTAssertEqual(YapDictationCaptureMode.resolve(livePartials: false, usesParakeet: true), .bufferedParakeet)
    }

    func testTheDictateTabAndTheKeyboardKeepTheirLiveWords() {
        let apple = YapDictationCaptureMode.resolve(livePartials: true, usesParakeet: false)
        XCTAssertEqual(apple, .liveSystem)
        XCTAssertTrue(apple.streamsLiveRecognition)
        XCTAssertFalse(apple.isBufferOnly)

        let parakeet = YapDictationCaptureMode.resolve(livePartials: true, usesParakeet: true)
        XCTAssertEqual(parakeet, .liveParakeet)
        XCTAssertFalse(parakeet.streamsLiveRecognition, "Parakeet decodes on this iPhone; nothing is streamed")
        XCTAssertFalse(parakeet.isBufferOnly)
    }

    func testAppleGetsLongerToReadAWholeRecordingThanAsAFallback() {
        for seconds in [0.0, 5, 30, 120, 600] {
            XCTAssertGreaterThanOrEqual(
                YapTranscriptionPlan.bufferedSystemDeadline(audioSeconds: seconds),
                YapTranscriptionPlan.systemDeadline(audioSeconds: seconds)
            )
        }
        XCTAssertEqual(YapTranscriptionPlan.bufferedSystemDeadline(audioSeconds: 0), 6, accuracy: 0.001)
        XCTAssertEqual(YapTranscriptionPlan.bufferedSystemDeadline(audioSeconds: 600), 45, accuracy: 0.001)
    }

    // MARK: - MAJOR 9: Who Has The Microphone, And What The Clock Says

    func testAMeetingIsNotStartedWhileADictationHasTheMicrophone() {
        XCTAssertEqual(YapMicrophoneOwnership.meetingStart(isDictating: true), .rejectedWhileDictating)
        XCTAssertEqual(YapMicrophoneOwnership.meetingStart(isDictating: false), .start)
        XCTAssertFalse(YapMicrophoneOwnership.dictatingMessage.isEmpty)
    }

    func testADictationDuringAMeetingStopsTheMeetingsClock() {
        var clock = YapRecordingClock(startedAt: now)
        // 60 s of meeting, then a 30 s dictation, then 60 s more of meeting.
        XCTAssertTrue(clock.pause(at: now.addingTimeInterval(60), reason: .dictation))
        XCTAssertTrue(clock.isPaused)
        XCTAssertFalse(clock.isPausedByUser, "nobody pressed Pause")
        XCTAssertEqual(clock.elapsed(at: now.addingTimeInterval(80)), 60, accuracy: 0.001, "the clock stands still")
        XCTAssertEqual(clock.frozenElapsed, 60)

        XCTAssertTrue(clock.resume(at: now.addingTimeInterval(90), reason: .dictation))
        XCTAssertFalse(clock.isPaused)
        XCTAssertEqual(clock.elapsed(at: now.addingTimeInterval(150)), 120, accuracy: 0.001)
        XCTAssertEqual(clock.pausedTotal, 30, accuracy: 0.001)
    }

    func testAPhoneCallStopsTheClockToo() {
        var clock = YapRecordingClock(startedAt: now)
        clock.pause(at: now.addingTimeInterval(100), reason: .interruption)
        XCTAssertEqual(clock.elapsed(at: now.addingTimeInterval(400)), 100, accuracy: 0.001, "wall time is not recorded time")
        clock.resume(at: now.addingTimeInterval(400), reason: .interruption)
        XCTAssertEqual(clock.elapsed(at: now.addingTimeInterval(410)), 110, accuracy: 0.001)
    }

    func testTheClockOnlyRunsAgainWhenEveryReasonIsGone() {
        var clock = YapRecordingClock(startedAt: now)
        clock.pause(at: now.addingTimeInterval(10), reason: .user)
        clock.pause(at: now.addingTimeInterval(20), reason: .dictation)
        clock.pause(at: now.addingTimeInterval(30), reason: .interruption)
        XCTAssertEqual(clock.pauseReasons, [.user, .dictation, .interruption])
        XCTAssertFalse(clock.pause(at: now.addingTimeInterval(31), reason: .dictation), "already paused for that")

        // The dictation ends and the call ends; the meeting is still paused by its button.
        XCTAssertTrue(clock.resume(at: now.addingTimeInterval(40), reason: .dictation))
        XCTAssertTrue(clock.resume(at: now.addingTimeInterval(50), reason: .interruption))
        XCTAssertTrue(clock.isPaused)
        XCTAssertTrue(clock.isPausedByUser)
        XCTAssertEqual(clock.elapsed(at: now.addingTimeInterval(60)), 10, accuracy: 0.001)
        XCTAssertFalse(clock.resume(at: now.addingTimeInterval(60), reason: .dictation), "not paused for that any more")

        XCTAssertTrue(clock.resume(at: now.addingTimeInterval(70), reason: .user))
        XCTAssertFalse(clock.isPaused)
        XCTAssertTrue(clock.pauseReasons.isEmpty)
        XCTAssertEqual(clock.pausedTotal, 60, accuracy: 0.001, "one pause, from the first reason to the last")
        XCTAssertEqual(clock.elapsed(at: now.addingTimeInterval(80)), 20, accuracy: 0.001)
    }

    func testTheClockRoundTripsWithItsReasonsAndReadsAnOlderOne() throws {
        var clock = YapRecordingClock(startedAt: now)
        clock.pause(at: now.addingTimeInterval(5), reason: .dictation)
        let decoded = try JSONDecoder().decode(YapRecordingClock.self, from: JSONEncoder().encode(clock))
        XCTAssertEqual(decoded, clock)

        // Stored before pauses had reasons: a paused clock was paused by the button.
        let older = #"{"startedAt":0,"pausedAt":42,"pausedTotal":3}"#
        var legacy = try JSONDecoder().decode(YapRecordingClock.self, from: Data(older.utf8))
        XCTAssertTrue(legacy.isPaused)
        XCTAssertEqual(legacy.pauseReasons, [.user])
        XCTAssertTrue(legacy.resume(at: Date(timeIntervalSinceReferenceDate: 52)))
        XCTAssertFalse(legacy.isPaused)
        XCTAssertEqual(legacy.pausedTotal, 13, accuracy: 0.001)
    }

    func testAMeetingWithNoAudioIsNotAnnouncedAsSaved() {
        // Stopped having spent its whole length in a dictation: nothing was recorded.
        let empty = YapDictationCompletion.meetingEnded(turnCount: 0, duration: 0.2)
        XCTAssertEqual(empty.kind, .nothingHeard)
        XCTAssertEqual(empty.title, "Nothing Recorded")
        XCTAssertFalse(empty.isSuccess)
        XCTAssertNotEqual(empty.title, YapDictationCompletion.meetingSavedTitle)
        let alert = YapLiveActivityAlert(completion: empty)
        XCTAssertEqual(alert.title, "Nothing Recorded")
        XCTAssertEqual(alert.body, "The meeting had no audio to save")

        let real = YapDictationCompletion.meetingEnded(turnCount: 3, duration: 95)
        XCTAssertEqual(real, .meetingSaved(turnCount: 3, duration: 95))
        // Recorded, even if nothing in it was speech.
        XCTAssertEqual(YapDictationCompletion.meetingEnded(turnCount: 0, duration: 40).kind, .meetingSaved)
        // And a turn that made it in counts, however short the meeting.
        XCTAssertEqual(YapDictationCompletion.meetingEnded(turnCount: 1, duration: 0.5).kind, .meetingSaved)
    }

    /// The activity of a meeting that a dictation has paused shows it as paused, with
    /// the clock standing still.
    func testAHeldMeetingShowsAFrozenClock() {
        var clock = YapRecordingClock(startedAt: now)
        clock.pause(at: now.addingTimeInterval(75), reason: .dictation)
        let content = Content(YapLiveSessionSnapshot(
            mode: .meeting,
            startedAt: now,
            isPaused: true,
            isListening: false,
            clock: clock
        ))
        XCTAssertEqual(content.frozenElapsedText, "1:15")
        XCTAssertFalse(content.showsLiveDot)
        XCTAssertFalse(content.pausedByUser, "the button still says Pause: nobody pressed it")
        XCTAssertFalse(content.isSavingMeeting)
    }

    // MARK: - MAJOR 10: The Last Words Go To The Meeting They Were Said In

    func testEveryUtteranceIsStampedWithTheMeetingItWasSaidIn() {
        let first = UUID()
        let second = UUID()
        var core = YapAmbientCaptureCore()
        XCTAssertNil(core.setMeeting(first), "set before the microphone is up: nothing to cut yet")
        core.begin()

        let inFirst = feed(&core, silence(0.5) + talking(2) + silence(2))
        XCTAssertEqual(inFirst.map(\.meetingId), [first])

        // Somebody is still talking when the meeting is stopped…
        XCTAssertEqual(feed(&core, talking(2)).count, 0)
        let lastWords = core.setMeeting(nil)
        XCTAssertEqual(lastWords?.meetingId, first, "the sentence in progress is the first meeting's last utterance")
        XCTAssertEqual(lastWords?.utterance.reason, .endOfStream)

        // …and a new one is started straight away. It gets none of the first one's words.
        XCTAssertNil(core.setMeeting(second))
        let inSecond = feed(&core, silence(0.5) + talking(2) + silence(2))
        XCTAssertEqual(inSecond.map(\.meetingId), [second])
        XCTAssertFalse(inSecond.contains { $0.meetingId == first })
    }

    func testAnUtteranceNeverSpansAmbientAndAMeeting() {
        let meeting = UUID()
        var core = YapAmbientCaptureCore()
        core.begin()
        XCTAssertEqual(feed(&core, silence(0.5) + talking(2)).count, 0)
        // "Meeting" is pressed mid-sentence: what was said so far stays Ambient's.
        let before = core.setMeeting(meeting)
        XCTAssertNotNil(before)
        XCTAssertNil(before?.meetingId)
        XCTAssertNil(core.setMeeting(meeting), "the same meeting again cuts nothing")

        XCTAssertEqual(feed(&core, talking(2)).count, 0)
        let atEnd = core.end()
        XCTAssertEqual(atEnd?.meetingId, meeting)
        XCTAssertEqual(core.meetingId, meeting, "the tag outlives the capture until it is changed")
    }

    func testSavingWaitsForTheLastWords() async {
        let meeting: UUID? = UUID()
        let tracker = YapDrainTracker<UUID?>()
        // Two utterances cut and not transcribed yet.
        tracker.begin(meeting)
        tracker.begin(meeting)
        XCTAssertEqual(tracker.pendingCount(meeting), 2)

        let saved = YapOneAnswer<Bool>()
        let save = Task {
            let drained = await tracker.waitUntilDrained(meeting, timeout: 5)
            saved.give(drained)
            return drained
        }
        await settle()
        XCTAssertFalse(saved.isAnswered, "not saved while a turn is still on its way")

        tracker.end(meeting)
        await settle()
        XCTAssertFalse(saved.isAnswered, "one is in, one is not")

        tracker.end(meeting)
        let drained = await save.value
        XCTAssertTrue(drained)
        XCTAssertEqual(tracker.pendingCount(meeting), 0)
    }

    func testTheWaitIsBoundedAndALateTurnIsStillCountedOut() async {
        let meeting: UUID? = UUID()
        let tracker = YapDrainTracker<UUID?>()
        tracker.begin(meeting)

        let startedAt = Date()
        let drained = await tracker.waitUntilDrained(meeting, timeout: 0.05)
        XCTAssertFalse(drained, "transcription is taking too long: the save goes ahead")
        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 2)
        XCTAssertEqual(tracker.pendingCount(meeting), 1)

        // The turn arrives after all. It is counted out, and nothing is left waiting.
        tracker.end(meeting)
        XCTAssertEqual(tracker.pendingCount(meeting), 0)
        let again = await tracker.waitUntilDrained(meeting, timeout: 0.05)
        XCTAssertTrue(again)
    }

    func testDrainingOneMeetingDoesNotWaitForAnother() async {
        let ending: UUID? = UUID()
        let next: UUID? = UUID()
        let tracker = YapDrainTracker<UUID?>()
        tracker.begin(next)
        tracker.begin(nil)
        // Nothing of the ending meeting is on its way: no waiting at all.
        let drained = await tracker.waitUntilDrained(ending, timeout: 5)
        XCTAssertTrue(drained)
        XCTAssertEqual(tracker.pendingCount(next), 1)
        XCTAssertEqual(tracker.pendingCount(nil), 1)
        tracker.end(ending)
        XCTAssertEqual(tracker.pendingCount(ending), 0, "counting out more than came in stays at zero")
    }

    func testTheSaveWaitFitsInBackgroundTime() {
        XCTAssertGreaterThanOrEqual(YapMeetingTiming.drainTimeout, 4)
        XCTAssertLessThanOrEqual(YapMeetingTiming.drainTimeout, 5)
    }

    /// While it waits, the activity says so: not listening, not paused, nothing to press.
    func testAMeetingBeingSavedShowsThatItIs() {
        var clock = YapRecordingClock(startedAt: now)
        clock.pause(at: now.addingTimeInterval(125))
        let content = Content(YapLiveSessionSnapshot(
            mode: .meeting,
            startedAt: now,
            isPaused: false,
            isListening: false,
            turnCount: 4,
            clock: clock
        ))
        XCTAssertTrue(content.isSavingMeeting)
        XCTAssertTrue(content.isWorking)
        XCTAssertEqual(content.titleText, "Saving Meeting…")
        XCTAssertFalse(content.showsLiveDot)
        XCTAssertEqual(content.frozenElapsedText, "2:05", "the clock stands where the recording ended")

        let recording = Content(YapLiveSessionSnapshot(mode: .meeting, startedAt: now))
        XCTAssertFalse(recording.isSavingMeeting)
        XCTAssertFalse(recording.isWorking)
        let paused = Content(YapLiveSessionSnapshot(
            mode: .meeting, startedAt: now, isPaused: true, isListening: false, pausedByUser: true
        ))
        XCTAssertFalse(paused.isSavingMeeting)
        XCTAssertEqual(paused.titleText, "Meeting Paused")
        let transcribing = Content(.dictating(startedAt: now, isListening: false))
        XCTAssertTrue(transcribing.isWorking)
        XCTAssertFalse(transcribing.isSavingMeeting)
    }

    // MARK: - MAJOR 11: The Content State Fits In ActivityKit's 4 KB

    /// One character, 25 bytes.
    private let family = "👨‍👩‍👧‍👦"

    func testTheWorstCaseStateStaysUnderTheByteCeiling() throws {
        XCTAssertEqual(family.count, 1)
        XCTAssertEqual(family.utf8.count, 25)
        // 140 characters, as the character limit allows: 3.5 KB of snippet by itself.
        let snippet = String(repeating: family, count: 140)
        XCTAssertEqual(snippet.count, 140)
        XCTAssertEqual(snippet.utf8.count, 3_500)
        let speaker = String(repeating: family, count: 60)
        let bullet = String(repeating: family, count: 95)
        let name = String(repeating: family, count: 40)

        var clock = YapRecordingClock(startedAt: now)
        clock.pause(at: now.addingTimeInterval(4_000))
        let snapshot = YapLiveSessionSnapshot(
            mode: .meeting,
            startedAt: now,
            isPaused: true,
            isListening: false,
            turnCount: 9_999,
            latestSpeaker: speaker,
            latestText: snippet,
            completion: YapDictationCompletion(outcome: .pasted(appName: name, macName: name), text: snippet),
            pausedByUser: true,
            waveform: YapWaveformBars(levels: Array(repeating: 1, count: 16)),
            clock: clock
        )
        let catchUp = YapLiveActivityCatchUp(
            bullets: [bullet, bullet, bullet, bullet],
            window: .fifteenMinutes,
            privacyLockEnabled: false
        )
        let state = Content(snapshot, bookmarkCount: 999, catchUp: catchUp)

        XCTAssertLessThanOrEqual(try JSONEncoder().encode(state).count, 3_200)
        XCTAssertLessThanOrEqual(YapLiveActivityPayload.encodedSize(state), YapLiveActivityPayload.maximumBytes)

        // Everything is still there, cut to size: nothing had to be given up.
        XCTAssertEqual(state.catchUpBullets.count, 3)
        XCTAssertNotNil(state.latestSnippet)
        XCTAssertNotNil(state.latestSpeaker)
        XCTAssertNotNil(state.waveform)
        XCTAssertNotNil(state.completion)
        XCTAssertLessThanOrEqual(state.latestSnippet?.utf8.count ?? 0, YapLiveActivityPayload.maximumSnippetBytes)
        XCTAssertLessThanOrEqual(state.latestSpeaker?.utf8.count ?? 0, YapLiveActivityPayload.maximumSpeakerBytes)
        for line in state.catchUpBullets {
            XCTAssertLessThanOrEqual(line.utf8.count, YapLiveActivityPayload.maximumBulletBytes)
        }
        XCTAssertLessThanOrEqual(state.completion?.title.utf8.count ?? 0, YapLiveActivityPayload.maximumTitleBytes)
        XCTAssertLessThanOrEqual(state.completion?.detail.utf8.count ?? 0, YapLiveActivityPayload.maximumDetailBytes)
        XCTAssertLessThanOrEqual(state.completion?.appName?.utf8.count ?? 0, YapLiveActivityPayload.maximumNameBytes)
        XCTAssertLessThanOrEqual(state.completion?.macName?.utf8.count ?? 0, YapLiveActivityPayload.maximumNameBytes)

        // And it is still a state the widget can read.
        let decoded = try JSONDecoder().decode(Content.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(decoded, state)
    }

    func testEveryModeFitsWithTheHeaviestTextThereIs() throws {
        let heavy = String(repeating: family + " ", count: 400)
        let name = String(repeating: family, count: 200)
        let completions: [YapDictationCompletion] = [
            YapDictationCompletion(outcome: .pasted(appName: name, macName: name), text: heavy),
            YapDictationCompletion(outcome: nil, text: heavy),
            .insertedInKeyboard(text: heavy),
            .failed(heavy)
        ]
        for mode in YapLiveSessionMode.allCases {
            for completion in completions {
                let snapshot = YapLiveSessionSnapshot(
                    mode: mode,
                    startedAt: now,
                    turnCount: 12,
                    latestSpeaker: name,
                    latestText: heavy,
                    completion: completion,
                    waveform: YapWaveformBars(levels: Array(repeating: 0.5, count: 16)),
                    clock: YapRecordingClock(startedAt: now)
                )
                let catchUp = YapLiveActivityCatchUp(
                    bullets: [heavy, heavy, heavy],
                    window: .tenMinutes,
                    privacyLockEnabled: false
                )
                let state = Content(snapshot, bookmarkCount: 3, catchUp: catchUp)
                XCTAssertLessThanOrEqual(
                    try JSONEncoder().encode(state).count,
                    3_200,
                    "\(mode) with \(completion.kind)"
                )
            }
        }
    }

    /// Text that grows when it is encoded: JSON writes a quotation mark as two bytes and
    /// a control character as six. The limits on each string are not enough for that, so
    /// the encoded size is measured and what was said is given up until it fits.
    func testTextThatGrowsWhenEncodedIsCutUntilTheStateFits() throws {
        let quotes = String(repeating: "\"", count: 480)
        let controls = String(repeating: "\u{01}", count: 380)
        let raw = Content(
            mode: .meeting,
            startedAt: now,
            turnCount: 3,
            latestSpeaker: String(repeating: "\\", count: 96),
            latestSnippet: quotes,
            completion: YapDictationCompletion(outcome: .pasted(appName: quotes, macName: quotes), text: "one"),
            showingCatchUp: true,
            catchUpWindowMinutes: 15,
            catchUpBullets: [controls, controls, controls],
            waveform: YapWaveformBars(levels: Array(repeating: 1, count: 16))
        )
        XCTAssertGreaterThan(try JSONEncoder().encode(raw).count, 4_096, "as built, ActivityKit would refuse it")

        let fitted = raw.fittedToPayload()
        XCTAssertLessThanOrEqual(try JSONEncoder().encode(fitted).count, 3_200)
        // What is not text is untouched: the session, its clock and its buttons.
        XCTAssertEqual(fitted.mode, .meeting)
        XCTAssertEqual(fitted.startedAt, now)
        XCTAssertEqual(fitted.turnCount, 3)
        XCTAssertEqual(fitted.waveform, raw.waveform)
        XCTAssertEqual(fitted.actions, raw.actions)
        XCTAssertEqual(fitted.completion?.kind, .pastedOnMac)

        // A tighter ceiling still holds, down to a state with no text left in it.
        let tiny = raw.fittedToPayload(maximumBytes: 700)
        XCTAssertLessThanOrEqual(try JSONEncoder().encode(tiny).count, 700)
    }

    func testAStateThatAlreadyFitsIsLeftAsItIs() throws {
        let snapshot = YapLiveSessionSnapshot(
            mode: .meeting,
            startedAt: now,
            turnCount: 4,
            latestSpeaker: "Maya",
            latestText: "We need to keep all transcription on-device.",
            waveform: YapWaveformBars(levels: [0.2, 0.6, 0.9])
        )
        let state = Content(snapshot, bookmarkCount: 1)
        XCTAssertEqual(state.latestSnippet, "We need to keep all transcription on-device.")
        XCTAssertEqual(state.latestSpeaker, "Maya")
        XCTAssertEqual(state.fittedToPayload(), state)
        XCTAssertLessThan(try JSONEncoder().encode(state).count, 600)
    }

    func testClippingCountsBytesAndNeverSplitsACharacter() {
        func clip(_ text: String, _ maxBytes: Int, keepsTail: Bool = false) -> String {
            YapLiveActivityPayload.clip(text, maxBytes: maxBytes, keepsTail: keepsTail)
        }
        XCTAssertEqual(clip("short", 480), "short")

        // 19 families are 475 bytes; with the ellipsis that is 478 of the 480 allowed.
        let families: String = String(repeating: family, count: 140)
        let cut: String = clip(families, 480)
        let nineteen: String = String(repeating: family, count: 19)
        XCTAssertLessThanOrEqual(cut.utf8.count, 480)
        XCTAssertEqual(cut, nineteen + "…")
        XCTAssertEqual(cut.count, 20, "whole characters only")

        // Three bytes a character: Japanese is cut by its bytes too, not at 140 characters.
        let japanese: String = String(repeating: "会議の記録", count: 60)
        let cutJapanese: String = clip(japanese, 96)
        let keptJapanese: String = String(cutJapanese.dropLast())
        XCTAssertLessThanOrEqual(cutJapanese.utf8.count, 96)
        XCTAssertTrue(cutJapanese.hasSuffix("…"))
        XCTAssertTrue(japanese.hasPrefix(keptJapanese))

        // A dictation keeps its newest words.
        let middle: String = String(repeating: family, count: 40)
        let long: String = "old words " + middle + " newest"
        let tail: String = clip(long, 96, keepsTail: true)
        XCTAssertLessThanOrEqual(tail.utf8.count, 96)
        XCTAssertTrue(tail.hasPrefix("…"))
        XCTAssertTrue(tail.hasSuffix("newest"))

        // A character larger than the whole allowance leaves only the ellipsis.
        let marks: String = String(repeating: "\u{0301}", count: 2_000)
        let stacked: String = "a" + marks
        XCTAssertEqual(clip(stacked, 96), "…")
        XCTAssertEqual(clip("anything", 2), "")
    }

    func testTheLatestLineIsHeldToItsBytesAsWellAsItsCharacters() {
        let line = YapLiveActivityLine(
            speaker: String(repeating: family, count: 60),
            text: String(repeating: family, count: 140),
            privacyLockEnabled: false
        )
        XCTAssertLessThanOrEqual(line.snippet?.utf8.count ?? 0, YapLiveActivityPayload.maximumSnippetBytes)
        XCTAssertLessThanOrEqual(line.speaker?.utf8.count ?? 0, YapLiveActivityPayload.maximumSpeakerBytes)

        // Ordinary speech is not touched by any of it.
        let plain = YapLiveActivityLine(speaker: "Alex", text: "Let's ship it at four.", privacyLockEnabled: false)
        XCTAssertEqual(plain.snippet, "Let's ship it at four.")
        XCTAssertEqual(plain.speaker, "Alex")
    }

    func testTheBannerIsHeldToItsBytesToo() {
        let name = String(repeating: family, count: 60)
        let alert = YapLiveActivityAlert(
            completion: YapDictationCompletion(outcome: .pasted(appName: name, macName: name), text: "one")
        )
        XCTAssertLessThanOrEqual(alert.title.utf8.count, YapLiveActivityPayload.maximumTitleBytes)
        XCTAssertLessThanOrEqual(alert.body.utf8.count, YapLiveActivityPayload.maximumDetailBytes)
    }

    // MARK: - MINOR 1: Only The Newest Waveform Update Waits

    func testWaveformUpdatesWaitingBehindOneInFlightCollapseToTheNewest() {
        var queue = YapCoalescingQueue<String>()
        for bar in 1...40 {
            queue.enqueue("bars-\(bar)", coalesces: true)
        }
        XCTAssertEqual(queue.count, 1, "forty redraws waiting are one redraw")
        XCTAssertEqual(queue.next(), "bars-40")
        XCTAssertNil(queue.next())
        XCTAssertTrue(queue.isEmpty)
    }

    func testAResultAndTheEndOfTheActivityAreNeverDropped() {
        var queue = YapCoalescingQueue<String>()
        queue.enqueue("bars-1", coalesces: true)
        queue.enqueue("bars-2", coalesces: true)
        queue.enqueue("result+alert", coalesces: false)
        queue.enqueue("bars-3", coalesces: true)
        queue.enqueue("bars-4", coalesces: true)
        queue.enqueue("end", coalesces: false)
        queue.enqueue("end-leftovers", coalesces: false)

        var sent: [String] = []
        while let next = queue.next() {
            sent.append(next)
        }
        XCTAssertEqual(sent, ["bars-2", "result+alert", "bars-4", "end", "end-leftovers"])
    }

    // MARK: - MINOR 2: Durations And Bookmarks Leave The Pauses Out

    func testADictationsDurationIsTheAudioThatWasRecorded() {
        // Ten seconds of audio, however long the pauses and the transcription took.
        XCTAssertEqual(YapDictationDuration.recorded(capturedSamples: 160_000), 10, accuracy: 0.0001)
        XCTAssertEqual(YapDictationDuration.recorded(capturedSamples: 0), 0)
        XCTAssertEqual(YapDictationDuration.recorded(capturedSamples: -5), 0)
        XCTAssertEqual(YapDictationDuration.recorded(capturedSamples: 16_000, sampleRate: 0), 0)

        XCTAssertEqual(YapDictationDuration.saved(10), 10)
        XCTAssertEqual(YapDictationDuration.saved(0.1), YapDictationDuration.minimum)
        XCTAssertEqual(YapDictationDuration.saved(.nan), YapDictationDuration.minimum)
    }

    func testWithoutSamplesTheDurationStillLeavesThePausesOut() {
        // Started, 30 s paused in the middle, stopped at 50 s.
        XCTAssertEqual(
            YapDictationDuration.recorded(
                startedAt: now,
                stoppedAt: now.addingTimeInterval(50),
                pausedTotal: 30,
                pausedAt: nil
            ),
            20,
            accuracy: 0.0001
        )
        // Stopped while paused: the pause it was in does not count either.
        XCTAssertEqual(
            YapDictationDuration.recorded(
                startedAt: now,
                stoppedAt: now.addingTimeInterval(300),
                pausedTotal: 5,
                pausedAt: now.addingTimeInterval(15)
            ),
            10,
            accuracy: 0.0001
        )
    }

    func testABookmarkIsPlacedByTheMeetingsClock() {
        var clock = YapRecordingClock(startedAt: now)
        // One minute in, a five-minute pause; the mark is made thirty seconds after it.
        clock.pause(at: now.addingTimeInterval(60))
        clock.resume(at: now.addingTimeInterval(360))
        let markedAt = now.addingTimeInterval(390)
        let bookmark = YapMomentBookmark(
            timestamp: markedAt,
            source: .meeting,
            sessionId: UUID(),
            offsetSeconds: clock.elapsed(at: markedAt)
        )
        XCTAssertEqual(bookmark.offsetSeconds, 90, accuracy: 0.0001)
        XCTAssertEqual(bookmark.offsetLabel, "1:30")
        XCTAssertNotEqual(bookmark.offsetSeconds, markedAt.timeIntervalSince(now), "not the time on the wall")
    }

    // MARK: - MINOR 3: The Simulator's Countdown And A Pause

    func testAPauseDuringTheLastSecondDoesNotFinishTheDictation() {
        var quiet = YapSimulatedSilence(limit: 7)
        var last = YapSimulatedSilence.Step.waiting(countdown: nil)
        for _ in 0..<34 {
            last = quiet.advance(by: 0.2, isPaused: false)
        }
        XCTAssertEqual(last, .waiting(countdown: 1), "6.8 s of quiet: one second to go")

        // Pause is pressed during the final wait. It is looked at after the wait.
        XCTAssertEqual(quiet.advance(by: 0.2, isPaused: true), .waiting(countdown: nil))
        for _ in 0..<100 {
            XCTAssertEqual(quiet.advance(by: 0.2, isPaused: true), .waiting(countdown: nil), "paused: it never finishes")
        }
    }

    func testResumingStartsTheQuietFromTheBeginning() {
        var quiet = YapSimulatedSilence(limit: 7)
        for _ in 0..<30 {
            _ = quiet.advance(by: 0.2, isPaused: false)
        }
        _ = quiet.advance(by: 0.2, isPaused: true)
        XCTAssertEqual(quiet.quietFor, 0)

        // The whole seven seconds again, counted down over the last three.
        var steps: [YapSimulatedSilence.Step] = []
        for _ in 0..<35 {
            steps.append(quiet.advance(by: 0.2, isPaused: false))
        }
        XCTAssertEqual(steps.first, .waiting(countdown: nil))
        XCTAssertEqual(steps[18], .waiting(countdown: nil), "3.8 s in: more than three seconds to go")
        XCTAssertEqual(steps[19], .waiting(countdown: 3), "4 s in: the last three seconds are counted down")
        XCTAssertEqual(steps[33], .waiting(countdown: 1))
        XCTAssertEqual(steps[34], .finished, "seven seconds of quiet, not six and not eight")
    }
}
