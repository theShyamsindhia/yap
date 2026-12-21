import XCTest
@testable import YapCore

/// The Yap Ambient control, and the Ambient Listening and Meeting Notes shortcuts.
///
/// What a press does is decided in YapCore (`YapSessionControlPolicy`) and tested here as
/// it is. What the intents, the control and the shortcuts *say* is compiled into the app
/// and the widget extension, where no test target reaches, so that part is read from the
/// source: the words exported with a build may not name a product or feature of the
/// platform's maker (ITMS-90626).
final class YapShortcutsAndAmbientControlTests: XCTestCase {
    // MARK: - Helpers

    private func makeStore() -> (YapSharedStore, () -> Void) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("YapShortcutsAndAmbientControlTests-\(UUID().uuidString)", isDirectory: true)
        let suiteName = "com.yap.tests.ambient-control.\(UUID().uuidString)"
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

    /// What the app model does with a step, cut down to what the controls are told: the
    /// flags in the App Group, and whether each control is redrawn.
    private struct Controls {
        let store: YapSharedStore
        var state = YapSessionControlState.idle
        var ambient = YapControlActivityPublisher()
        var meeting = YapControlActivityPublisher()
        var now = Date(timeIntervalSince1970: 1_800_000_000)

        /// Carries `step` out and tells both controls, as the app does. Returns the
        /// kinds that were redrawn.
        @discardableResult
        mutating func carryOut(_ step: YapSessionControlStep?) -> Set<String> {
            if let step {
                state = YapSessionControlPolicy.applying(step, to: state)
            }
            var redrawn: Set<String> = []
            let ambientChanged = store.setControlActive(YapControlKind.ambient, state.isAmbientListening, now: now)
            if ambient.publish(state.isAmbientListening, storeChanged: ambientChanged, now: now) {
                redrawn.insert(YapControlKind.ambient)
            }
            let meetingChanged = store.setControlActive(YapControlKind.meeting, state.isMeetingRecording, now: now)
            if meeting.publish(state.isMeetingRecording, storeChanged: meetingChanged, now: now) {
                redrawn.insert(YapControlKind.meeting)
            }
            return redrawn
        }

        func shows(_ kind: String) -> Bool {
            store.isControlActive(kind, now: now)
        }
    }

    /// ios/YapCore/Tests/YapCoreTests/<this file> → ios
    private var ios: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOf: ios.appendingPathComponent(path), encoding: .utf8)
    }

    /// The source without its comments: they explain, among other things, which words
    /// may not be used, and are not exported with a build.
    private func code(_ source: String) -> String {
        source.components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    /// From `opening` to the bracket that closes it. `opening` must end with `open`.
    private func block(
        in code: String,
        from opening: String,
        open: Character = "{",
        close: Character = "}",
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> String {
        guard let start = code.range(of: opening) else {
            XCTFail("\(opening) is missing", file: file, line: line)
            return ""
        }
        var depth = 1
        var index = start.upperBound
        while index < code.endIndex {
            let character = code[index]
            if character == open { depth += 1 }
            if character == close { depth -= 1 }
            if depth == 0 {
                return String(code[start.lowerBound...index])
            }
            index = code.index(after: index)
        }
        XCTFail("\(opening) is never closed", file: file, line: line)
        return ""
    }

    /// Every `AppShortcut(…)` of the provider, in order.
    private func appShortcuts(in code: String) -> [String] {
        var found: [String] = []
        var rest = code[...]
        while let start = rest.range(of: "AppShortcut(\n") {
            let entry = block(in: String(rest[start.lowerBound...]), from: "AppShortcut(", open: "(", close: ")")
            found.append(entry)
            rest = rest[start.upperBound...]
        }
        return found
    }

    /// What is between double quotes: titles, descriptions, phrases, labels.
    private func stringLiterals(in code: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: #""((?:[^"\\\n]|\\.)*)""#)
        let range = NSRange(code.startIndex..., in: code)
        return regex.matches(in: code, range: range).compactMap { match in
            Range(match.range(at: 1), in: code).map { String(code[$0]) }
        }
    }

    /// Products and features of the platform's maker that App Store Connect turns a
    /// build down for when an intent, a control or a shortcut names them.
    private static let forbiddenWords = [
        "Mac", "iPhone", "iPad", "Siri", "Apple", "Dynamic Island",
        "Control Center", "Lock Screen", "Action Button", "Watch"
    ]

    /// The forbidden words in `text`, as whole words in any case: "Mac", not "machine".
    private func forbiddenWords(in text: String) -> [String] {
        Self.forbiddenWords.filter { word in
            let pattern = "\\b" + NSRegularExpression.escapedPattern(for: word) + "\\b"
            return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }

    private func assertNoForbiddenWords(
        _ code: String,
        _ what: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let literals = stringLiterals(in: code)
        XCTAssertFalse(literals.isEmpty, "\(what) says nothing at all", file: file, line: line)
        for literal in literals {
            XCTAssertEqual(forbiddenWords(in: literal), [], "\(what): \"\(literal)\"", file: file, line: line)
        }
    }

    private func imports(of source: String) -> Set<String> {
        Set(source.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("import ") || $0.hasPrefix("@preconcurrency import ") }
            .compactMap { $0.components(separatedBy: " ").last })
    }

    // MARK: - The Control's Kind And Its Flag

    func testYapAmbientHasItsOwnKindNextToTheOtherControls() {
        XCTAssertEqual(YapControlKind.ambient, "com.yap-dictate.ios.control.ambient")
        let kinds = [YapControlKind.dictate, YapControlKind.meeting, YapControlKind.camera, YapControlKind.ambient]
        XCTAssertEqual(Set(kinds).count, 4)
        for kind in kinds {
            XCTAssertTrue(kind.hasPrefix("com.yap-dictate.ios.control."), kind)
        }
    }

    func testTheAmbientFlagIsReadAndWrittenByKindAndIsNobodyElses() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }

        XCTAssertFalse(store.isControlActive(YapControlKind.ambient))
        XCTAssertTrue(store.setControlActive(YapControlKind.ambient, true))
        XCTAssertTrue(store.isControlActive(YapControlKind.ambient))
        XCTAssertTrue(store.isAmbientActive())
        // Written again: nothing changed, so nothing is redrawn for it.
        XCTAssertFalse(store.setControlActive(YapControlKind.ambient, true))

        // It says nothing about a meeting or a dictation.
        XCTAssertFalse(store.isControlActive(YapControlKind.meeting))
        XCTAssertFalse(store.isControlActive(YapControlKind.dictate))

        // And turning it off leaves a meeting's flag where it is.
        XCTAssertTrue(store.setControlActive(YapControlKind.meeting, true))
        XCTAssertTrue(store.setControlActive(YapControlKind.ambient, false))
        XCTAssertFalse(store.isControlActive(YapControlKind.ambient))
        XCTAssertTrue(store.isControlActive(YapControlKind.meeting))
        XCTAssertFalse(store.setControlActive(YapControlKind.ambient, false))
    }

    func testAnAmbientFlagThatIsNeverRenewedIsTakenForOneLeftBehind() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        store.setAmbientActive(true, now: start)
        XCTAssertTrue(store.isAmbientActive(now: start.addingTimeInterval(YapAmbientActivityState.lifetime - 1)))
        XCTAssertFalse(store.isAmbientActive(now: start.addingTimeInterval(YapAmbientActivityState.lifetime)))
        // Written by a clock that was ahead: not believed either.
        XCTAssertFalse(store.isAmbientActive(now: start.addingTimeInterval(-60)))

        // Renewed, it lasts from the renewal.
        let later = start.addingTimeInterval(YapAmbientActivityState.lifetime - 1)
        XCTAssertFalse(store.setAmbientActive(true, now: later))
        XCTAssertTrue(store.isAmbientActive(now: later.addingTimeInterval(YapAmbientActivityState.lifetime - 1)))

        // An off flag is off however fresh it is.
        XCTAssertFalse(YapAmbientActivityState(isListening: false, updatedAt: start).isActive(now: start))
        // A call can take the microphone for hours; the flag outlasts it.
        XCTAssertGreaterThanOrEqual(YapAmbientActivityState.lifetime, 60 * 60)
        XCTAssertGreaterThan(YapAmbientActivityState.lifetime, YapControlActivityPublisher.renewalInterval * 10)
    }

    // MARK: - Idle → Ambient → Meeting → Stop

    func testTheControlsFollowAmbientListeningThroughAMeetingAndBack() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        var controls = Controls(store: store)

        // A process that has only just started: both are told "off", once.
        XCTAssertEqual(controls.carryOut(nil), [YapControlKind.ambient, YapControlKind.meeting])
        XCTAssertEqual(controls.carryOut(nil), [])
        XCTAssertFalse(controls.shows(YapControlKind.ambient))

        // Idle → Ambient.
        let start = YapSessionControlPolicy.ambient(.start, in: controls.state)
        XCTAssertEqual(start, .startAmbient)
        XCTAssertEqual(controls.carryOut(start), [YapControlKind.ambient])
        XCTAssertTrue(controls.shows(YapControlKind.ambient))
        XCTAssertFalse(controls.shows(YapControlKind.meeting))

        // Ambient → a meeting on top of it. Ambient Listening is still on underneath.
        let promote = YapSessionControlPolicy.meeting(.start, in: controls.state)
        XCTAssertEqual(promote, .promoteAmbientToMeeting)
        XCTAssertEqual(controls.carryOut(promote), [YapControlKind.meeting])
        XCTAssertTrue(controls.shows(YapControlKind.ambient))
        XCTAssertTrue(controls.shows(YapControlKind.meeting))

        // The meeting is paused and carried on with: both are told again, neither redrawn.
        controls.now.addTimeInterval(45)
        XCTAssertEqual(controls.carryOut(nil), [])
        XCTAssertTrue(controls.shows(YapControlKind.ambient))

        // The meeting is stopped: back to Ambient Listening.
        let stopMeeting = YapSessionControlPolicy.meeting(.stop, in: controls.state)
        XCTAssertEqual(stopMeeting, .stopMeeting)
        XCTAssertEqual(controls.carryOut(stopMeeting), [YapControlKind.meeting])
        XCTAssertTrue(controls.shows(YapControlKind.ambient))
        XCTAssertFalse(controls.shows(YapControlKind.meeting))

        // And Ambient Listening is stopped.
        let stop = YapSessionControlPolicy.ambient(.stop, in: controls.state)
        XCTAssertEqual(stop, .stopAmbient)
        XCTAssertEqual(controls.carryOut(stop), [YapControlKind.ambient])
        XCTAssertFalse(controls.shows(YapControlKind.ambient))
        XCTAssertEqual(controls.state, .idle)
    }

    func testTurningAmbientOffNeverStopsAMeetingThatIsBeingRecorded() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        var controls = Controls(store: store)
        controls.carryOut(YapSessionControlPolicy.ambient(.start, in: controls.state))
        controls.carryOut(YapSessionControlPolicy.meeting(.start, in: controls.state))
        XCTAssertEqual(controls.state, YapSessionControlState(isAmbientListening: true, isMeetingRecording: true))

        // The Yap Ambient control is turned off in the middle of the meeting.
        let off = YapSessionControlPolicy.ambient(.stop, in: controls.state)
        XCTAssertEqual(off, .stopAmbient)
        // The meeting still needs the microphone: it is not let go.
        XCTAssertFalse(YapSessionControlPolicy.releasesMicrophone(after: .stopAmbient, in: controls.state))
        XCTAssertEqual(controls.carryOut(off), [YapControlKind.ambient])
        XCTAssertTrue(controls.state.isMeetingRecording)
        XCTAssertTrue(controls.state.isCapturing)
        XCTAssertFalse(controls.shows(YapControlKind.ambient))
        XCTAssertTrue(controls.shows(YapControlKind.meeting))

        // Off again changes nothing, and a toggle now turns Ambient on, not the meeting off.
        XCTAssertNil(YapSessionControlPolicy.ambient(.stop, in: controls.state))
        XCTAssertEqual(YapSessionControlPolicy.ambient(.toggle, in: controls.state), .startAmbient)

        // The meeting ends on its own terms, and only then is the microphone let go.
        XCTAssertTrue(YapSessionControlPolicy.releasesMicrophone(after: .stopMeeting, in: controls.state))
        XCTAssertEqual(controls.carryOut(YapSessionControlPolicy.meeting(.stop, in: controls.state)), [YapControlKind.meeting])
        XCTAssertEqual(controls.state, .idle)
    }

    func testTurningAmbientOnDuringAMeetingKeepsTheMeeting() {
        let recording = YapSessionControlState(isAmbientListening: false, isMeetingRecording: true)
        XCTAssertEqual(YapSessionControlPolicy.ambient(.start, in: recording), .startAmbient)
        XCTAssertEqual(YapSessionControlPolicy.ambient(.toggle, in: recording), .startAmbient)
        let both = YapSessionControlPolicy.applying(.startAmbient, to: recording)
        XCTAssertEqual(both, YapSessionControlState(isAmbientListening: true, isMeetingRecording: true))
        // The meeting is not started a second time on top of itself.
        XCTAssertNil(YapSessionControlPolicy.meeting(.start, in: both))
        // Stopped, it leaves Ambient Listening on, with the microphone.
        XCTAssertFalse(YapSessionControlPolicy.releasesMicrophone(after: .stopMeeting, in: both))
        XCTAssertEqual(
            YapSessionControlPolicy.applying(.stopMeeting, to: both),
            YapSessionControlState(isAmbientListening: true, isMeetingRecording: false)
        )
    }

    func testNoPressOfOneEverChangesTheOther() {
        let states = [
            YapSessionControlState.idle,
            YapSessionControlState(isAmbientListening: true, isMeetingRecording: false),
            YapSessionControlState(isAmbientListening: false, isMeetingRecording: true),
            YapSessionControlState(isAmbientListening: true, isMeetingRecording: true)
        ]
        for state in states {
            for action in YapSessionToggleAction.allCases {
                let ambientStep = YapSessionControlPolicy.ambient(action, in: state)
                let afterAmbient = ambientStep.map { YapSessionControlPolicy.applying($0, to: state) } ?? state
                XCTAssertEqual(afterAmbient.isMeetingRecording, state.isMeetingRecording, "\(action) \(state)")
                XCTAssertEqual(afterAmbient.isAmbientListening, action.wantsActive(isRunning: state.isAmbientListening))
                XCTAssertTrue([nil, .startAmbient, .stopAmbient].contains(ambientStep), "\(action) \(state)")

                let meetingStep = YapSessionControlPolicy.meeting(action, in: state)
                let afterMeeting = meetingStep.map { YapSessionControlPolicy.applying($0, to: state) } ?? state
                XCTAssertEqual(afterMeeting.isAmbientListening, state.isAmbientListening, "\(action) \(state)")
                XCTAssertEqual(afterMeeting.isMeetingRecording, action.wantsActive(isRunning: state.isMeetingRecording))
                XCTAssertTrue(
                    [nil, .startMeeting, .promoteAmbientToMeeting, .stopMeeting].contains(meetingStep),
                    "\(action) \(state)"
                )
                // A step is only ever given when it changes something.
                if let ambientStep { XCTAssertNotEqual(YapSessionControlPolicy.applying(ambientStep, to: state), state) }
                if let meetingStep { XCTAssertNotEqual(YapSessionControlPolicy.applying(meetingStep, to: state), state) }
            }
        }
    }

    // MARK: - Toggle, Start, Stop

    func testAShortcutsActionSaysWhatShouldBeRunningAfterwards() {
        XCTAssertEqual(YapSessionToggleAction.allCases.map(\.rawValue), ["toggle", "start", "stop"])
        XCTAssertTrue(YapSessionToggleAction.toggle.wantsActive(isRunning: false))
        XCTAssertFalse(YapSessionToggleAction.toggle.wantsActive(isRunning: true))
        XCTAssertTrue(YapSessionToggleAction.start.wantsActive(isRunning: false))
        XCTAssertTrue(YapSessionToggleAction.start.wantsActive(isRunning: true))
        XCTAssertFalse(YapSessionToggleAction.stop.wantsActive(isRunning: false))
        XCTAssertFalse(YapSessionToggleAction.stop.wantsActive(isRunning: true))
    }

    func testAMeetingStartedDuringAmbientListeningIsPromotedAndOtherwiseStartedFromNothing() {
        let ambient = YapSessionControlState(isAmbientListening: true, isMeetingRecording: false)
        XCTAssertEqual(YapSessionControlPolicy.meeting(.start, in: ambient), .promoteAmbientToMeeting)
        XCTAssertEqual(YapSessionControlPolicy.meeting(.toggle, in: ambient), .promoteAmbientToMeeting)
        XCTAssertEqual(YapSessionControlPolicy.meeting(.start, in: .idle), .startMeeting)
        XCTAssertEqual(YapSessionControlPolicy.meeting(.toggle, in: .idle), .startMeeting)
        // Nothing to stop.
        XCTAssertNil(YapSessionControlPolicy.meeting(.stop, in: .idle))
        XCTAssertNil(YapSessionControlPolicy.meeting(.stop, in: ambient))
        XCTAssertNil(YapSessionControlPolicy.ambient(.stop, in: .idle))
        XCTAssertNil(YapSessionControlPolicy.ambient(.start, in: ambient))

        let meeting = YapSessionControlPolicy.applying(.promoteAmbientToMeeting, to: ambient)
        XCTAssertEqual(YapSessionControlPolicy.meeting(.toggle, in: meeting), .stopMeeting)
        XCTAssertEqual(YapSessionControlPolicy.meeting(.stop, in: meeting), .stopMeeting)
        XCTAssertTrue(meeting.isControlOn(YapControlKind.ambient))
        XCTAssertTrue(meeting.isControlOn(YapControlKind.meeting))
        XCTAssertFalse(meeting.isControlOn(YapControlKind.dictate))
        XCTAssertFalse(meeting.isControlOn("com.example.unknown"))
    }

    func testAStopInAProcessThatHasOnlyJustStartedNeverStartsAnything() {
        // No app to ask: a toggle or a start means start, and Yap may come forward for it.
        for action in [YapSessionToggleAction.toggle, .start] {
            XCTAssertTrue(action.wantsActiveFromCold)
            XCTAssertEqual(
                YapControlIntentPolicy.followUp(requestedOn: action.wantsActiveFromCold, outcome: .appNotReady),
                .continueInForeground
            )
            XCTAssertEqual(
                YapControlIntentPolicy.followUp(requestedOn: action.wantsActiveFromCold, outcome: .microphoneUnavailable),
                .continueInForeground
            )
        }
        // A stop only clears the flag a process that is gone left behind.
        XCTAssertFalse(YapSessionToggleAction.stop.wantsActiveFromCold)
        XCTAssertEqual(
            YapControlIntentPolicy.followUp(requestedOn: YapSessionToggleAction.stop.wantsActiveFromCold, outcome: .appNotReady),
            .clearStaleFlag
        )
        // And whatever was asked, an answer from the app is the end of it.
        for action in YapSessionToggleAction.allCases {
            for outcome in [YapDictationIntentOutcome.started, .finished, .unchanged, .openedInApp] {
                XCTAssertEqual(
                    YapControlIntentPolicy.followUp(requestedOn: action.wantsActiveFromCold, outcome: outcome),
                    YapControlIntentFollowUp.none
                )
            }
        }
    }

    func testAStaleAmbientFlagIsClearedWithoutTouchingTheMeetingsFlag() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        // Left behind by a process that is gone.
        store.setAmbientActive(true)
        store.setMeetingActive(true)
        // What an Off does when there is no app to ask.
        XCTAssertTrue(store.setControlActive(YapControlKind.ambient, false))
        XCTAssertFalse(store.isControlActive(YapControlKind.ambient))
        XCTAssertTrue(store.isControlActive(YapControlKind.meeting))
    }

    // MARK: - Renewing The Flag

    func testTheAmbientControlIsRenewedWhileListeningAndRedrawnWhenItEnds() {
        let (store, cleanup) = makeStore()
        defer { cleanup() }
        var publisher = YapControlActivityPublisher()
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        XCTAssertTrue(publisher.publish(true, storeChanged: store.setAmbientActive(true, now: start), now: start))
        XCTAssertFalse(publisher.isRenewalDue(now: start.addingTimeInterval(30)))
        XCTAssertTrue(publisher.isRenewalDue(now: start.addingTimeInterval(YapControlActivityPublisher.renewalInterval)))

        // Renewed a minute later: written again, not redrawn.
        let minute = start.addingTimeInterval(60)
        XCTAssertFalse(publisher.publish(true, storeChanged: store.setAmbientActive(true, now: minute), now: minute))
        XCTAssertFalse(publisher.isRenewalDue(now: minute.addingTimeInterval(30)))

        // Yap was suspended for longer than the flag lasts (a long call). Back again, the
        // flag reads as off, so writing it changes the store and the control is redrawn.
        let muchLater = minute.addingTimeInterval(YapAmbientActivityState.lifetime + 60)
        XCTAssertFalse(store.isAmbientActive(now: muchLater))
        XCTAssertTrue(publisher.publish(true, storeChanged: store.setAmbientActive(true, now: muchLater), now: muchLater))

        // Stopped after the flag had run out again: the store says nothing changed, and
        // the control is redrawn all the same, or it would go on showing "Listening".
        let end = muchLater.addingTimeInterval(YapAmbientActivityState.lifetime + 60)
        let changed = store.setAmbientActive(false, now: end)
        XCTAssertFalse(changed)
        XCTAssertTrue(publisher.publish(false, storeChanged: changed, now: end))
        XCTAssertFalse(publisher.isRenewalDue(now: end.addingTimeInterval(600)))
    }

    // MARK: - What The Intents Say (ITMS-90626)

    func testTheForbiddenWordCheckFindsWholeWordsOnly() {
        XCTAssertEqual(forbiddenWords(in: "Pastes it on your Mac."), ["Mac"])
        XCTAssertEqual(forbiddenWords(in: "Shows in the dynamic island and on the lock screen"), ["Dynamic Island", "Lock Screen"])
        XCTAssertEqual(forbiddenWords(in: "Press the action button on your iphone"), ["iPhone", "Action Button"])
        XCTAssertEqual(forbiddenWords(in: "Ask siri, or your watch"), ["Siri", "Watch"])
        XCTAssertEqual(forbiddenWords(in: "An Apple a day, from Control Center, on iPad"), ["iPad", "Apple", "Control Center"])
        // Not names: a machine, a stopwatch, an island, a lock, an action, a button.
        XCTAssertEqual(forbiddenWords(in: "A machine with a stopwatch on an island, a lock, an action and a button"), [])
        XCTAssertEqual(stringLiterals(in: #"Label(isOn ? "Listening" : "Ambient", systemImage: "waveform.circle")"#),
                       ["Listening", "Ambient", "waveform.circle"])
    }

    func testTheNewIntentsNameNoProductOrFeatureOfThePlatform() throws {
        let shared = code(try source("Shared/YapLiveActivityAttributes.swift"))
        let declarations = [
            "struct YapSetAmbientIntent: SetValueIntent, LiveActivityIntent, AudioRecordingIntent {",
            "enum YapToggleActionOption: String, AppEnum {",
            "struct YapToggleAmbientIntent: LiveActivityIntent {",
            "struct YapToggleMeetingIntent: LiveActivityIntent {"
        ]
        for declaration in declarations {
            assertNoForbiddenWords(block(in: shared, from: declaration), declaration)
        }

        let control = code(try source("YapLiveActivity/YapAmbientControl.swift"))
        assertNoForbiddenWords(control, "YapAmbientControl")

        let shortcuts = appShortcuts(in: code(try source("Yap/Intents/YapActionButtonIntents.swift")))
        let added = shortcuts.filter { $0.contains("YapToggleAmbientIntent()") || $0.contains("YapToggleMeetingIntent()") }
        XCTAssertEqual(added.count, 2)
        for shortcut in added {
            assertNoForbiddenWords(shortcut, "AppShortcut")
        }
    }

    func testTheAmbientControlsIntentRunsInTheBackgroundAndKeepsTheMicrophone() throws {
        let shared = code(try source("Shared/YapLiveActivityAttributes.swift"))
        let intent = block(
            in: shared,
            from: "struct YapSetAmbientIntent: SetValueIntent, LiveActivityIntent, AudioRecordingIntent {"
        )
        XCTAssertTrue(shared.contains("@available(iOS 18.0, *)\nstruct YapSetAmbientIntent:"))
        XCTAssertTrue(intent.contains("static let openAppWhenRun: Bool = false"))
        XCTAssertTrue(intent.contains("static let isDiscoverable: Bool = false"))
        XCTAssertTrue(intent.contains("var value: Bool"))
        // On starts, off stops, and only the value asked for may bring Yap forward.
        XCTAssertTrue(intent.contains("center.runAmbient(requestedOn ? .start : .stop)"))
        XCTAssertTrue(intent.contains("requestedOn: requestedOn, kind: YapControlKind.ambient"))
        // It never goes through anything that speaks for a meeting.
        for meetingOnly in ["setMeeting", "runMeeting", "stopSession", "YapControlKind.meeting"] {
            XCTAssertFalse(intent.contains(meetingOnly), meetingOnly)
        }
    }

    func testTheShortcutsIntentsRunInTheBackgroundAndKeepTheMicrophone() throws {
        let shared = code(try source("Shared/YapLiveActivityAttributes.swift"))

        let ambient = block(in: shared, from: "struct YapToggleAmbientIntent: LiveActivityIntent {")
        XCTAssertTrue(ambient.contains(#"static let title: LocalizedStringResource = "Ambient Listening""#))
        XCTAssertTrue(ambient.contains(
            #""Starts, stops, or toggles Ambient Listening in the background with a Live Activity.""#
        ))
        XCTAssertTrue(ambient.contains(#"categoryName: "Ambient""#))
        XCTAssertTrue(ambient.contains(#"Summary("\(\.$action) Ambient Listening")"#))
        XCTAssertTrue(ambient.contains("center.runAmbient(requested)"))
        XCTAssertTrue(ambient.contains("kind: YapControlKind.ambient"))
        XCTAssertFalse(ambient.contains("runMeeting"))

        let meeting = block(in: shared, from: "struct YapToggleMeetingIntent: LiveActivityIntent {")
        XCTAssertTrue(meeting.contains(#"static let title: LocalizedStringResource = "Record Meeting""#))
        XCTAssertTrue(meeting.contains(
            #""Starts, stops, or toggles meeting recording and notes in the background with a Live Activity.""#
        ))
        XCTAssertTrue(meeting.contains(#"categoryName: "Meetings""#))
        XCTAssertTrue(meeting.contains(#"Summary("\(\.$action) Meeting Recording")"#))
        XCTAssertTrue(meeting.contains("center.runMeeting(requested)"))
        XCTAssertTrue(meeting.contains("kind: YapControlKind.meeting"))
        XCTAssertFalse(meeting.contains("runAmbient"))

        for (name, intent) in [("YapToggleAmbientIntent", ambient), ("YapToggleMeetingIntent", meeting)] {
            XCTAssertTrue(intent.contains("static let openAppWhenRun: Bool = false"), name)
            XCTAssertTrue(intent.contains("static let isDiscoverable: Bool = true"), name)
            XCTAssertTrue(intent.contains("@Parameter(title: \"Action\", default: .toggle)\n    var action: YapToggleActionOption"), name)
            // A stop never starts anything, whatever the app answers.
            XCTAssertTrue(intent.contains("requestedOn: requested.wantsActiveFromCold"), name)
            // The app's deployment target is older than `AudioRecordingIntent`, so the
            // conformance is an extension of its own, like `YapQuickDictateIntent`'s.
            XCTAssertTrue(shared.contains("@available(iOS 18.0, *)\nextension \(name): AudioRecordingIntent {}"), name)
            XCTAssertTrue(intent.contains("@available(iOS 26.0, *)\n    static var supportedModes: IntentModes {"), name)
        }

        let option = block(in: shared, from: "enum YapToggleActionOption: String, AppEnum {")
        XCTAssertEqual(
            stringLiterals(in: option),
            ["Action", "Toggle", "Start", "Stop"]
        )
        for mapping in ["case .toggle: return .toggle", "case .start: return .start", "case .stop: return .stop"] {
            XCTAssertTrue(option.contains(mapping), mapping)
        }
    }

    func testBothShortcutsAreOfferedWithoutAnySetup() throws {
        let intents = code(try source("Yap/Intents/YapActionButtonIntents.swift"))
        XCTAssertTrue(intents.contains("struct YapAppShortcuts: AppShortcutsProvider"))
        let shortcuts = appShortcuts(in: intents)
        // At most ten are allowed for one app.
        XCTAssertEqual(shortcuts.count, 6)
        XCTAssertLessThanOrEqual(shortcuts.count, 10)

        // The short title, and the words every one of its phrases says. For the meeting
        // those differ: "Record Meeting" names the shortcut, and a phrase that starts with
        // the action reads "Start Meeting Recording", not "Start Record Meeting".
        let expected = [
            ("YapToggleAmbientIntent()", "Ambient Listening", "waveform.circle", "Ambient Listening"),
            ("YapToggleMeetingIntent()", "Record Meeting", "record.circle", "Meeting")
        ]
        for (intent, title, symbol, spoken) in expected {
            let matching = shortcuts.filter { $0.contains("intent: \(intent)") }
            XCTAssertEqual(matching.count, 1, intent)
            guard let shortcut = matching.first else { continue }
            XCTAssertTrue(shortcut.contains("shortTitle: \"\(title)\""), intent)
            XCTAssertTrue(shortcut.contains("systemImageName: \"\(symbol)\""), intent)
            let phrases = stringLiterals(in: block(in: shortcut, from: "phrases: [", open: "[", close: "]"))
            XCTAssertGreaterThanOrEqual(phrases.count, 2, intent)
            XCTAssertEqual(Set(phrases).count, phrases.count, intent)
            for phrase in phrases {
                // Every phrase has to name the app, and exactly once.
                XCTAssertEqual(phrase.components(separatedBy: #"\(.applicationName)"#).count - 1, 1, phrase)
                XCTAssertTrue(phrase.contains(spoken), phrase)
            }
            // One that says which of the three: "Start …", "Stop …", "Toggle …".
            XCTAssertTrue(phrases.contains { $0.contains(#"\(\.$action)"#) }, intent)
        }
    }

    // MARK: - The Control In The Widget Extension

    func testYapAmbientIsAToggleInTheWidgetExtension() throws {
        let file = try source("YapLiveActivity/YapAmbientControl.swift")
        // Nothing the extension must not link.
        XCTAssertEqual(imports(of: file), ["AppIntents", "SwiftUI", "WidgetKit", "YapCore"])
        let control = code(file)
        XCTAssertTrue(control.contains("@available(iOS 18.0, *)\nstruct YapAmbientControl: ControlWidget {"))
        XCTAssertTrue(control.contains("static let kind = YapControlKind.ambient"))
        XCTAssertTrue(control.contains("\"Ambient\",\n                isOn: isListening,\n                action: YapSetAmbientIntent()"))
        XCTAssertTrue(control.contains(
            #"Label(isOn ? "Listening" : "Ambient", systemImage: isOn ? "waveform.circle.fill" : "waveform.circle")"#
        ))
        XCTAssertTrue(control.contains(".tint(.orange)"))
        XCTAssertTrue(control.contains(#".displayName("Ambient")"#))
        XCTAssertTrue(control.contains(
            #".description("Toggle Ambient Listening in a Live Activity without opening the app.")"#
        ))
        XCTAssertTrue(control.contains("YapSharedStore.shared.isControlActive(YapControlKind.ambient)"))

        // The controls are a bundle of their own inside the extension's: with the seven
        // widgets there are more than one bundle's body takes.
        let bundle = code(try source("YapLiveActivity/YapLiveActivityWidget.swift"))
        let registered = block(in: bundle, from: "struct YapControlsWidgetBundle: WidgetBundle {")
        for control in ["YapDictateControl()", "YapMeetingControl()", "YapAmbientControl()", "YapCameraControl()"] {
            XCTAssertTrue(registered.contains(control), control)
        }
        // Controls are newer than the app's deployment target.
        XCTAssertTrue(bundle.contains("@available(iOS 18.0, *)\nstruct YapControlsWidgetBundle: WidgetBundle {"))
        let main = block(in: bundle, from: "struct YapLiveActivityWidgetBundle: WidgetBundle {")
        let guarded = block(in: main, from: "if #available(iOS 18.0, *) {")
        XCTAssertTrue(guarded.contains("YapControlsWidgetBundle().body"))
    }

    func testTheWidgetExtensionStaysSmall() throws {
        // Everything the extension compiles of the new code imports nothing heavy.
        let heavy: Set<String> = ["FluidAudio", "CoreML", "Vision", "AVFoundation", "AVFAudio", "Speech"]
        XCTAssertEqual(
            imports(of: try source("Shared/YapLiveActivityAttributes.swift")),
            ["ActivityKit", "AppIntents", "Foundation", "WidgetKit", "YapCore"]
        )
        for path in ["Shared/YapLiveActivityAttributes.swift", "YapLiveActivity/YapAmbientControl.swift",
                     "YapLiveActivity/YapLiveActivityWidget.swift"] {
            XCTAssertTrue(imports(of: try source(path)).isDisjoint(with: heavy), path)
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: ios.appendingPathComponent("YapLiveActivity").path)
        XCTAssertTrue(files.contains("YapAmbientControl.swift"))
        XCTAssertEqual(files.filter { $0.hasSuffix(".mlmodelc") || $0.hasSuffix(".mlpackage") || $0.hasSuffix(".mlmodel") }, [])
    }

    func testYapAmbientControlIsCompiledIntoTheWidgetExtensionOnly() throws {
        let project = try source("Yap.xcodeproj/project.pbxproj")
        XCTAssertEqual(project.components(separatedBy: "/* YapAmbientControl.swift in Sources */,").count - 1, 1)
        XCTAssertEqual(project.components(separatedBy: "/* YapAmbientControl.swift in Sources */ = {isa = PBXBuildFile;").count - 1, 1)
        XCTAssertTrue(project.contains(#"path = "YapLiveActivity/YapAmbientControl.swift";"#))

        // In the same Sources phase as Yap Meeting and Yap Dictate: the extension's.
        let phases = project.components(separatedBy: "isa = PBXSourcesBuildPhase;").dropFirst().map {
            $0.components(separatedBy: "runOnlyForDeploymentPostprocessing").first ?? ""
        }
        let withAmbient = phases.filter { $0.contains("YapAmbientControl.swift in Sources") }
        XCTAssertEqual(withAmbient.count, 1)
        let extensionPhase = withAmbient.first ?? ""
        for neighbour in ["YapMeetingControl.swift", "YapDictateControl.swift", "YapCameraControl.swift",
                          "YapLiveActivityWidget.swift", "YapLiveActivityAttributes.swift"] {
            XCTAssertTrue(extensionPhase.contains("\(neighbour) in Sources"), neighbour)
        }
        // The app's own sources are not in that phase: it is not the app target's.
        XCTAssertFalse(extensionPhase.contains("YapDictationBridge.swift in Sources"))
    }

    // MARK: - The App Tells The Control

    func testTheAppPublishesAmbientListeningLikeItPublishesAMeeting() throws {
        let model = code(try source("Yap/Services/YapDictationBridge.swift"))
        XCTAssertTrue(model.contains("private var ambientControl = YapControlActivityPublisher()"))
        let publish = block(
            in: model,
            from: "private func publishAmbientActivity(_ isListening: Bool, forcesReload: Bool = false) {"
        )
        XCTAssertTrue(publish.contains("store.setAmbientActive(isListening)"))
        XCTAssertTrue(publish.contains("ambientControl.publish(isListening, storeChanged: changed)"))
        XCTAssertTrue(publish.contains("ControlCenter.shared.reloadControls(ofKind: YapControlKind.ambient)"))

        // Started, stopped, and cleared in a process that has only just launched.
        XCTAssertTrue(block(in: model, from: "private func beginAmbientListening() {").contains("publishAmbientActivity(true)"))
        let end = block(in: model, from: "private func endAmbientListening() {")
        XCTAssertTrue(end.contains("publishAmbientActivity(false)"))
        XCTAssertTrue(model.contains("publishMeetingActivity(false)\n        publishAmbientActivity(false)\n        notifier.activate()"))
        // Turning Ambient off goes nowhere near the meeting.
        for meetingOnly in ["stopMeetingRecording", "toggleMeetingRecording", "activeMeeting = nil", "stopLiveSession"] {
            XCTAssertFalse(end.contains(meetingOnly), meetingOnly)
        }
        XCTAssertTrue(end.contains("stopConversationCaptureIfIdle()"))

        // Told again when a meeting starts on top of it, is paused or carried on with,
        // or is stopped, and when the microphone is taken for a call or given back.
        let renew = "renewAmbientActivity(force: true)"
        for transition in [
            "private func beginMeetingRecording() -> Bool {",
            "private func stopMeetingRecording(announces: Bool = true) -> Task<Void, Never>? {",
            "func setMeetingPaused(_ paused: Bool) {",
            "speechService.onAmbientCapturePausedChanged = { [weak self] paused in"
        ] {
            XCTAssertTrue(block(in: model, from: transition).contains(renew), transition)
        }

        // What the control and the shortcuts run decides through the policy tested above.
        let runAmbient = block(
            in: model,
            from: "func runAmbientListening(_ action: YapSessionToggleAction) async -> YapDictationIntentOutcome {"
        )
        XCTAssertTrue(runAmbient.contains("YapSessionControlPolicy.ambient(action, in: sessionControlState)"))
        XCTAssertFalse(runAmbient.contains("stopMeetingRecording"))
        XCTAssertFalse(runAmbient.contains("toggleMeetingRecording"))
        let runMeeting = block(
            in: model,
            from: "func runMeetingRecording(_ action: YapSessionToggleAction) async -> YapDictationIntentOutcome {"
        )
        XCTAssertTrue(runMeeting.contains("YapSessionControlPolicy.meeting(action, in: state)"))
        // Promoted on the same path as "Meeting" on the Ambient Live Activity.
        XCTAssertTrue(runMeeting.contains("case .promoteAmbientToMeeting:\n            startMeetingFromAmbient()"))
        XCTAssertTrue(runMeeting.contains("await setMeetingRecording(active: false)"))
        XCTAssertFalse(runMeeting.contains("endAmbientListening"))
        XCTAssertFalse(runMeeting.contains("toggleAmbientListening"))

        for wiring in ["YapLiveActivityActionCenter.shared.ambientRunner = ",
                       "YapLiveActivityActionCenter.shared.meetingRunner = ",
                       "YapLiveActivityActionCenter.shared.foregroundAmbient = "] {
            XCTAssertTrue(model.contains(wiring), wiring)
        }
    }
}
