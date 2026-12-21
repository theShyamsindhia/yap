import XCTest
@testable import YapCore

/// Coming back to Yap: "if I leave the app and come back it seems to be frozen and does not
/// respond to anything".
///
/// What ran on the main thread as Yap came forward, and every time anything was saved, is
/// held in place here: nothing is taken over that Yap already has, a burst of store
/// notices is one reload, a microphone started off the main thread is only called running
/// when it still is, and a polling wait does not spin when its task is cancelled.
final class YapForegroundResumeTests: XCTestCase {
    // MARK: - Helpers

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeStore() -> (YapSharedStore, () -> Void) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("YapForegroundResumeTests-\(UUID().uuidString)", isDirectory: true)
        let suiteName = "com.yap.tests.resume.\(UUID().uuidString)"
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

    private func turn(_ text: String, at offset: TimeInterval) -> YapTranscriptTurn {
        YapTranscriptTurn(
            speaker: "You",
            text: text,
            // With a fraction of a second, as `Date()` has and the stored JSON has not.
            timestamp: now.addingTimeInterval(offset + 0.4321),
            source: .ambient
        )
    }

    /// What the app model does with its timeline: holds it, and counts every time it is
    /// published. Each publication rebuilds Vibes, the library and the Ambient days.
    private struct Timeline {
        var turns: [YapTranscriptTurn] = []
        var history: [YapDictationItem] = []
        var bookmarks: [YapMomentBookmark] = []
        var publications = 0

        /// `YapAppModel.adoptStoredTimeline`.
        mutating func adopt(from store: YapSharedStore) {
            var published = 0
            YapStoredValue.adopt(store.loadTurns(), over: turns) { turns = $0; published += 1 }
            YapStoredValue.adopt(store.loadHistory(), over: history) { history = $0; published += 1 }
            YapStoredValue.adopt(store.loadBookmarks(), over: bookmarks) { bookmarks = $0; published += 1 }
            publications += published
        }
    }

    /// ios/YapCore/Tests/YapCoreTests/<this file> → ios
    private var ios: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// An app source file without its comments. The app is compiled where no test target
    /// reaches, so what it does when Yap comes forward is read from the source.
    private func code(_ path: String) throws -> String {
        try String(contentsOf: ios.appendingPathComponent(path), encoding: .utf8)
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    /// From `opening` to the brace that closes it.
    private func block(in code: String, from opening: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        guard let start = code.range(of: opening) else {
            XCTFail("\(opening) is missing", file: file, line: line)
            return ""
        }
        var depth = 1
        var index = start.upperBound
        while index < code.endIndex {
            if code[index] == "{" { depth += 1 }
            if code[index] == "}" { depth -= 1 }
            if depth == 0 { return String(code[start.lowerBound...index]) }
            index = code.index(after: index)
        }
        XCTFail("\(opening) is never closed", file: file, line: line)
        return ""
    }

    private func count(of needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    // MARK: - Nothing Is Taken Over That Yap Already Has

    func testAdoptingWhatIsAlreadyHeldDoesNothing() {
        var adopted: [[Int]] = []
        XCTAssertFalse(YapStoredValue.adopt([1, 2, 3], over: [1, 2, 3]) { adopted.append($0) })
        XCTAssertTrue(adopted.isEmpty)

        XCTAssertTrue(YapStoredValue.adopt([1, 2, 3, 4], over: [1, 2, 3]) { adopted.append($0) })
        XCTAssertEqual(adopted, [[1, 2, 3, 4]])

        // Empty over empty is the launch of someone who has not used Yap yet.
        XCTAssertFalse(YapStoredValue.adopt([Int](), over: []) { adopted.append($0) })
        XCTAssertEqual(adopted.count, 1)
    }

    /// Yap comes forward ten times with nothing new in the shared container: not one
    /// publication, where there used to be thirty.
    func testComingForwardWithNothingNewPublishesNothing() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        store.saveTurns((0..<40).map { turn("Turn \($0)", at: TimeInterval($0) * 30) })
        store.saveHistory((0..<12).map {
            YapDictationItem(rawText: "raw \($0)", formattedText: "Formatted \($0).", createdAt: now)
        })
        store.appendBookmark(YapMomentBookmark(timestamp: now, source: .ambient))

        var timeline = Timeline()
        timeline.adopt(from: store)
        XCTAssertEqual(timeline.publications, 3, "the first read takes all three over")
        XCTAssertEqual(timeline.turns.count, 40)

        for _ in 0..<10 {
            timeline.adopt(from: store)
        }
        XCTAssertEqual(timeline.publications, 3, "what is stored is what Yap has: nothing is published again")
    }

    /// Only the part that changed is published. A dictation synced from the Mac does not
    /// rebuild what is made from the turns and the marks.
    func testOnlyWhatChangedIsPublished() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        store.saveTurns([turn("One", at: 0), turn("Two", at: 30)])
        var timeline = Timeline()
        timeline.adopt(from: store)
        XCTAssertEqual(timeline.publications, 1, "there were no dictations and no marks to take over")

        store.appendDictation(YapDictationItem(rawText: "from the mac", formattedText: "From the Mac."))
        let turnsBefore = timeline.turns
        timeline.adopt(from: store)
        XCTAssertEqual(timeline.publications, 2)
        XCTAssertEqual(timeline.history.count, 1)
        XCTAssertEqual(timeline.turns, turnsBefore)
    }

    /// A turn Yap records itself is saved and read back, and the notice of that save comes
    /// back to Yap a moment later. What Yap holds by then is what is stored, so the notice
    /// costs a read and publishes nothing: the stored turn has lost its fraction of a
    /// second, and Yap holds the stored one.
    func testTheEchoOfYapsOwnSavePublishesNothing() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        var timeline = Timeline()

        let said = turn("Said just now", at: 0)
        // `YapAppModel.recordTurn`.
        store.appendTurn(said)
        timeline.turns = store.loadTurns()
        timeline.publications += 1
        XCTAssertNotEqual(timeline.turns.first?.timestamp, said.timestamp, "stored to the second")

        // `storeUpdated`, delivered back to the app that posted it.
        timeline.adopt(from: store)
        XCTAssertEqual(timeline.publications, 1)
    }

    // MARK: - A Burst Of Notices Is One Reload

    func testABurstOfNoticesSchedulesOneReload() {
        let burst = YapBurstCoalescer()
        var scheduled = 0
        for _ in 0..<10 where burst.note() {
            scheduled += 1
        }
        XCTAssertEqual(scheduled, 1, "ten notices before the reload began are one reload")

        // The reload begins: it reads the store from here on.
        burst.begin()
        XCTAssertTrue(burst.note(), "a notice after the reload began may be about something it read past")
        XCTAssertFalse(burst.note())
        burst.begin()
        XCTAssertTrue(burst.note())
    }

    /// The whole of it, as the app model does it: ten saves post ten notices, the main
    /// actor gets to them afterwards, and the store is read once. A save made after that
    /// is read as well.
    @MainActor
    func testTenNoticesAtOnceAreReadOnceAndNothingIsLeftUnread() async {
        let burst = YapBurstCoalescer()
        var reloads = 0
        var stored = 0
        var seen = 0
        var pending: [Task<Void, Never>] = []

        func notice() {
            guard burst.note() else { return }
            pending.append(Task { @MainActor in
                burst.begin()
                reloads += 1
                seen = stored
            })
        }

        for _ in 0..<10 {
            stored += 1
            notice()
        }
        for task in pending { await task.value }
        XCTAssertEqual(reloads, 1)
        XCTAssertEqual(seen, 10, "the one reload saw the last save")

        stored += 1
        notice()
        for task in pending { await task.value }
        XCTAssertEqual(reloads, 2)
        XCTAssertEqual(seen, 11)
    }

    func testNoticesFromManyThreadsNeverScheduleTwoReloadsAtOnce() {
        let burst = YapBurstCoalescer()
        let lock = NSLock()
        var scheduled = 0
        DispatchQueue.concurrentPerform(iterations: 400) { _ in
            if burst.note() {
                lock.withLock { scheduled += 1 }
            }
        }
        XCTAssertEqual(scheduled, 1)
    }

    // MARK: - A Microphone Started Off The Main Thread

    func testAStartNothingHappenedToStands() {
        let ledger = YapEngineStartLedger()
        let ticket = ledger.begin()
        XCTAssertEqual(ledger.verdict(for: ticket), .stands)
    }

    /// The dictation was cancelled, or the bridge switched off, while the audio session
    /// was coming up. The stop is queued behind the start: nobody is told the engine runs.
    func testAStartTheEngineWasLetGoOfDuringIsStopped() {
        var ledger = YapEngineStartLedger()
        let ticket = ledger.begin()
        ledger.engineStopped()
        XCTAssertEqual(ledger.verdict(for: ticket), .stopped)

        // The start asked for after the stop is a new one, and stands.
        let next = ledger.begin()
        XCTAssertEqual(ledger.verdict(for: next), .stands)
        XCTAssertEqual(ledger.verdict(for: ticket), .stopped, "the earlier one stays stopped")
    }

    /// A call began while the engine was starting. The start may have gone through; the
    /// engine is not called running until it has been looked at again.
    func testAStartTheMicrophoneWasTakenDuringIsLost() {
        var ledger = YapEngineStartLedger()
        let ticket = ledger.begin()
        ledger.engineLost()
        XCTAssertEqual(ledger.verdict(for: ticket), .lost)
        XCTAssertEqual(ledger.verdict(for: ledger.begin()), .stands)
    }

    func testBeingLetGoOfCountsBeforeBeingTakenAway() {
        var ledger = YapEngineStartLedger()
        let ticket = ledger.begin()
        ledger.engineLost()
        ledger.engineStopped()
        XCTAssertEqual(ledger.verdict(for: ticket), .stopped, "an engine nobody wants is not looked at again")
    }

    /// Yap comes forward while a start is already on its way (the keyboard's link and the
    /// scene becoming active arrive together): both starts stand, and neither undoes the
    /// other.
    func testTwoStartsAtOnceBothStand() {
        let ledger = YapEngineStartLedger()
        let first = ledger.begin()
        let second = ledger.begin()
        XCTAssertEqual(ledger.verdict(for: first), .stands)
        XCTAssertEqual(ledger.verdict(for: second), .stands)
    }

    // MARK: - A Polling Wait Does Not Spin

    func testAPauseLastsAsLongAsItSays() async {
        let began = Date()
        await YapPolling.pause(0.05)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(began), 0.045)
    }

    /// The sleep a cancelled task gets from `Task.sleep` is no sleep at all. The pause
    /// still is one.
    func testAPauseInACancelledTaskStillWaits() async {
        let task = Task { () -> TimeInterval in
            // Cancelled before it waits, as an intent's task is when iOS gives up on it.
            withUnsafeCurrentTask { $0?.cancel() }
            let began = Date()
            await YapPolling.pause(0.05)
            return Date().timeIntervalSince(began)
        }
        let waited = await task.value
        XCTAssertGreaterThanOrEqual(waited, 0.045, "returned after \(waited) s")
    }

    /// The wait an App Intent does for a dictation to be delivered, in a task that has
    /// been cancelled: it polls at its pace until the time is up. It used to ask
    /// `isPending` tens of thousands of times in those 200 ms, on the main actor.
    @MainActor
    func testTheDeliveryWaitDoesNotSpinWhenItsTaskIsCancelled() async {
        var polls = 0
        let task = Task { @MainActor () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            return await YapIslandDeliveryWait.run(cap: 0.2, poll: 0.02) {
                polls += 1
                return true
            }
        }
        let timedOut = await task.value
        XCTAssertTrue(timedOut, "still pending when the time ran out")
        XCTAssertGreaterThan(polls, 1)
        XCTAssertLessThan(polls, 40, "asked \(polls) times in 200 ms at 20 ms a poll")
    }

    /// And it still delivers: cancelled or not, a delivery that comes in is not given up on.
    @MainActor
    func testTheDeliveryWaitStillDeliversInACancelledTask() async {
        var left = 4
        let task = Task { @MainActor () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            return await YapIslandDeliveryWait.run(cap: 5, poll: 0.01) {
                left -= 1
                return left > 0
            }
        }
        let timedOut = await task.value
        XCTAssertFalse(timedOut)
    }

    // MARK: - The App, As It Is Written

    /// Coming forward reads the store and asks for the microphone back, and waits for
    /// neither the audio session nor the engine.
    func testComingForwardDoesNotWaitForTheMicrophone() throws {
        let model = try code("Yap/Services/YapDictationBridge.swift")
        let active = block(in: model, from: "func sceneDidBecomeActive() {")
        XCTAssertTrue(active.contains("reloadFromStore()"))
        XCTAssertTrue(active.contains("reviveMicrophoneIfLost()"))
        XCTAssertFalse(active.contains("speechService.reviveEngineIfNeeded()"), "the engine is not started in the scene's turn")
        XCTAssertFalse(active.contains("speechService.interruptionEnded("))

        let revive = block(in: model, from: "private func reviveMicrophoneIfLost() {")
        XCTAssertTrue(revive.contains("guard !isRevivingMicrophone else { return }"), "one at a time")
        XCTAssertTrue(revive.contains("await self.speechService.interruptionEnded(systemAllowsResume: true)"))
        XCTAssertTrue(revive.contains("await self.speechService.reviveEngineIfNeeded()"))

        let speech = try code("Yap/Services/YapSpeechService.swift")
        XCTAssertTrue(speech.contains("func reviveEngineIfNeeded() async -> Bool {"))
        XCTAssertTrue(speech.contains("func interruptionEnded(systemAllowsResume: Bool) async -> Bool {"))
    }

    /// Everything that waits on the audio hardware is asked for on the audio queue: the
    /// session is activated and let go of, and the engine made, started and stopped, in
    /// `YapAudioEngineHost` and nowhere else.
    func testTheAudioSessionAndTheEngineAreOnlyTouchedOnTheAudioQueue() throws {
        let speech = try code("Yap/Services/YapSpeechService.swift")
        let host = block(in: speech, from: "private final class YapAudioEngineHost: @unchecked Sendable {")
        let service = speech.replacingOccurrences(of: host, with: "")
        XCTAssertNotEqual(service, speech)

        for call in ["setActive(", "setCategory(", "AVAudioEngine()", ".inputNode", "installTap(", "removeTap("] {
            XCTAssertGreaterThanOrEqual(count(of: call, in: host), 1, call)
            XCTAssertEqual(count(of: call, in: service), 0, "\(call) outside the audio queue")
        }
        XCTAssertEqual(count(of: "engine.start()", in: host), 1)
        XCTAssertEqual(count(of: "engine.stop()", in: host), 2, "let go of, and replaced")

        // The engine is started in one place, and every way to it goes through the queue.
        let start = block(in: host, from: "func start(box: YapCaptureBox, ambient: YapAmbientCaptureBox) async -> StartResult {")
        XCTAssertTrue(start.contains("await onQueue {"))
        XCTAssertEqual(count(of: "self.startOnQueue(", in: host), 1)
        let stop = block(in: host, from: "func stop() {")
        XCTAssertTrue(stop.contains("queue.async {"))

        // A start reports back to the main actor, where its ticket says what it is worth.
        let once = block(in: service, from: "private func startEngineOnce() async -> EngineAttempt {")
        XCTAssertTrue(once.contains("let ticket = engineStarts.begin()"))
        XCTAssertTrue(once.contains("switch engineStarts.verdict(for: ticket) {"))
        XCTAssertTrue(block(in: service, from: "private func stopEngine() {").contains("engineStarts.engineStopped()"))
        XCTAssertTrue(block(in: service, from: "private func engineWasLost() {").contains("engineStarts.engineLost()"))
    }

    /// A background task is handed back before its expiration handler returns, and every
    /// one of them has such a handler: one that is still open when the time is up gets
    /// Yap ended, and what the user comes back to is a Yap that starts from nothing.
    func testEveryBackgroundTaskIsHandedBackWhenItsTimeIsUp() throws {
        let services = ["YapDictationBridge", "YapSyncManager", "YapVisualMediaSync", "YapBackgroundTaskManager"]
        var begun = 0
        for name in services {
            let source = try code("Yap/Services/\(name).swift")
            var rest = Substring(source)
            while let call = rest.range(of: "beginBackgroundTask(withName: ") {
                begun += 1
                let after = rest[call.upperBound...]
                let line = after.prefix { $0 != "\n" }
                XCTAssertTrue(line.hasSuffix("{") || line.hasSuffix("in"), "\(name): no expiration handler: \(line)")
                let handler = block(in: String(after), from: "{")
                XCTAssertFalse(handler.contains("Task {"), "\(name): ended in a task of its own, after the handler returned")
                XCTAssertTrue(handler.contains("end()") || handler.contains("releaseIslandBackgroundTime()"), name)
                rest = after
            }
        }
        XCTAssertEqual(begun, 3, "the dictation's result, a job's grace period, and `YapBackgroundHold`")

        // A sync and a photo upload hold their background time through the one that does.
        XCTAssertTrue(try code("Yap/Services/YapSyncManager.swift").contains("YapBackgroundHold(name: \"YapSync\")"))
        XCTAssertTrue(try code("Yap/Services/YapVisualMediaSync.swift").contains("YapBackgroundHold(name: \"YapMediaSync\")"))
    }

    /// The waits that poll on the main actor from an App Intent keep their pace when the
    /// intent's task is cancelled.
    func testThePollingWaitsOfAnIntentDoNotUseACancellableSleep() throws {
        let model = try code("Yap/Services/YapDictationBridge.swift")
        let islandStart = block(in: model, from: "func startIslandDictation(autoStops: Bool = true) async -> YapIslandStartGate.StartResult {")
        XCTAssertTrue(islandStart.contains("await YapPolling.pause(0.04)"))
        let insert = block(in: model, from: "private func insertThroughKeyboard(_ item: YapDictationItem, documentID: String) async -> Bool {")
        XCTAssertTrue(insert.contains("await YapPolling.pause(0.03)"))
        XCTAssertFalse(insert.contains("try? await Task.sleep"))

        // A pull-to-refresh that waits for the Vibes request already under way.
        let vibes = block(in: try code("Yap/Services/YapSyncManager.swift"), from: "while isFetchingVibes {")
        XCTAssertTrue(vibes.contains("await YapPolling.pause(0.12)"))

        let intents = try code("Shared/YapLiveActivityAttributes.swift")
        XCTAssertEqual(count(of: "await YapPolling.pause(0.025)", in: intents), 2)
        XCTAssertFalse(intents.contains("try? await Task.sleep"))

        let wait = block(in: try code("YapCore/Sources/YapCore/YapControlSafety.swift"), from: "public enum YapIslandDeliveryWait {")
        XCTAssertTrue(wait.contains("await YapPolling.pause("))
        XCTAssertFalse(wait.contains("Task.sleep"))
    }
}
