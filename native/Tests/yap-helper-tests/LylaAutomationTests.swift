import XCTest
@testable import yap_helper

final class LylaAutomationTests: XCTestCase {
    private var root: URL!
    private var store: HookStore!
    private let calendar = LylaTrigger(phrase: "open Calendar", mode: .semantic, threshold: 0.94,
                                       action: .app, value: "Calendar")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = HookStore(url: root.appendingPathComponent("commands.json"), keyProvider: InMemoryHookKeyProvider())
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func cli(_ args: String...) throws -> [String: Any] {
        try LylaCLI.perform(args, store: store)
    }

    func testAgentProposalAndDryRunNeverLaunchTheAction() throws {
        let marker = root.appendingPathComponent("marker")
        let proposed = try cli("add", "--phrase", "open Calendar", "--id", "cal", "--cmd",
                               "/usr/bin/touch '\(marker.path)'", "--match", "semantic", "--threshold", "0.94")
        XCTAssertEqual(proposed["approval"] as? String, "pending")
        let listed = try XCTUnwrap(try cli("list")["commands"] as? [[String: Any]])
        XCTAssertEqual(listed.count, 1)
        XCTAssertEqual(listed[0]["match"] as? String, "semantic")
        XCTAssertEqual(listed[0]["requiresWake"] as? Bool, false)
        let result = try cli("test", "launch Calendar")
        XCTAssertEqual(result["id"] as? String, "cal")
        XCTAssertEqual(result["dryRun"] as? Bool, true)
        XCTAssertEqual(result["approval"] as? String, "pending")
        XCTAssertEqual(result["score"] as? Double, 0.94)
        for sentence in ["I said launch Calendar", "launch the calendar", "don't open Calendar"] {
            XCTAssertEqual(try cli("test", sentence)["matched"] as? Bool, false)
        }
        try cli("disable", "cal")
        XCTAssertEqual(try cli("test", "Hey Lyla open calendar")["matched"] as? Bool, false)
        try cli("enable", "cal")
        let original = try XCTUnwrap(store.load().document.hooks.first)
        XCTAssertEqual(store.approvalStatus(for: original), .pending)
        try store.saveLyla(XCTUnwrap(original.lyla), id: "cal", replacing: original, approve: true)
        XCTAssertEqual(try cli("test", "Hey Lyla open calendar")["approval"] as? String, "approved")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        try cli("add", "--id", "cal", "--phrase", "open Calendar", "--app", "Calendar", "--replace", "--require-wake")
        XCTAssertEqual(try cli("test", "open Calendar")["matched"] as? Bool, false)
        XCTAssertEqual(try cli("test", "Hey Lyla open Calendar")["approval"] as? String, "pending")
        XCTAssertEqual(try cli("test", "Hey Lyla launch Calendar")["matched"] as? Bool, false)
        try cli("remove", "cal")
        XCTAssertTrue(store.load().document.hooks.isEmpty)
    }

    func testRejectsAmbiguousAndUnsafeInputs() throws {
        let prefix = ["add", "--id", "cal", "--phrase", "open Calendar"]
        for flags in [["--app", "Calendar", "--url", "https://example.com"], ["--shortcut", "-x"],
                      ["--cmd", "a\nb"], ["--url", "file:///tmp/x"], ["--url", "https://user:pw@example.com"],
                      ["--app", "a", "--app", "b"], ["--app", "a", "--threshold", "0.94"],
                      ["--app", "a", "--approve"], ["--app", "a", "--match", "similar"]] {
            XCTAssertThrowsError(try LylaCLI.perform(prefix + flags, store: store))
        }
        for number in ["nan", "0.1", "1.1", "0.949"] {
            XCTAssertThrowsError(try LylaCLI.perform(prefix + ["--app", "a", "--match", "semantic",
                                                               "--threshold", number], store: store))
        }
        XCTAssertThrowsError(try cli("approve", "cal"))
        XCTAssertThrowsError(try cli("add", "--id", "cal", "--phrase", "read this", "--app", "Calendar"))
        XCTAssertThrowsError(try cli("add", "--id", "x", "--phrase", "blue sky", "--app", "x", "--match", "semantic"))
        try store.saveLyla(calendar, id: "cal", replacing: nil, approve: false)
        XCTAssertThrowsError(try cli("add", "--id", "two", "--phrase", "OPEN  CALENDAR.", "--app", "Notes"))
        XCTAssertThrowsError(try cli("add", "--id", "cal", "--phrase", "open Notes", "--app", "Notes"))
    }

    func testReviewPinsTriggerAndActionIncludingStaleEdits() throws {
        try store.saveLyla(calendar, id: "cal", replacing: nil, approve: true)
        let approved = try XCTUnwrap(store.load().document.hooks.first)
        XCTAssertEqual(store.approvalStatus(for: approved), .approved)
        for key in ["phrase", "threshold", "mode", "wake", "target", "command", "removed"] {
            var tampered = approved
            switch key {
            case "phrase": tampered.lyla?.phrase = "open Notes"
            case "threshold": tampered.lyla?.threshold = 0.90
            case "mode": tampered.lyla?.mode = .exact
            case "wake": tampered.lyla?.requiresWake = true
            case "target": tampered.lyla?.value = "Notes"
            case "command": tampered.command = "true"
            default: tampered.lyla = nil
            }
            XCTAssertEqual(store.approvalStatus(for: tampered), .invalidSeal, key)
        }
        try cli("add", "--id", "cal", "--phrase", "open Notes", "--app", "Notes", "--replace")
        XCTAssertThrowsError(try store.saveLyla(calendar, id: "cal", replacing: approved, approve: true))
        let current = try XCTUnwrap(store.load().document.hooks.first)
        XCTAssertEqual(current.lyla?.value, "Notes")
        XCTAssertEqual(store.approvalStatus(for: current), .pending)
    }

    func testActionNamesAreOneQuotedArgument() throws {
        var t = calendar
        t.value = "Sam's $(echo hello)"
        XCTAssertEqual(try t.hook(id: "a").command, #"/usr/bin/open -a 'Sam'\''s $(echo hello)'"#)
        t.action = .shortcut
        XCTAssertEqual(try t.hook(id: "a").command, #"/usr/bin/shortcuts run 'Sam'\''s $(echo hello)' </dev/null"#)
        t.action = .url
        t.value = "https://example.com/?a=1&b=2"
        XCTAssertEqual(try t.hook(id: "a").command, "/usr/bin/open 'https://example.com/?a=1&b=2'")
    }

    func testDispatchOnlySelectedApprovedRuleOnceAndRedactsOutput() throws {
        let history = HookRunHistory(url: root.appendingPathComponent("history"))
        let engine = HookEngine(store: store, history: history, watchFilesystem: false)
        defer { engine.stop() }
        let marker = root.appendingPathComponent("runs")
        for id in ["one", "two", "pending"] {
            let rule = LylaTrigger(phrase: "open project " + id, action: .shell,
                                   value: "echo \(id) >> '\(marker.path)' && echo out && echo err >&2")
            try store.saveLyla(rule, id: id, replacing: nil, approve: id != "pending")
        }
        engine.start(hooksEnabled: true, historyEnabled: false)
        let snapshot = engine.currentSnapshot
        let commands = snapshot.activeLylaCommands
        XCTAssertEqual(commands.map(\.id), ["one", "two"])
        let pending = try XCTUnwrap(snapshot.pendingHooks.first)
        let invalid = LylaRunPermit()
        invalid.cancel()
        engine.emitLyla(pending, matching: commands + [pending], permit: .init())
        engine.emitLyla(commands[0], matching: commands, permit: invalid)
        engine.emitLyla(commands[0], matching: [commands[0]], permit: .init())
        engine.emit(HookEvent(type: .voiceCommand, data: [:]))
        engine.emitLyla(commands[1], matching: commands, permit: .init())
        XCTAssertTrue(engine.waitUntilIdle(timeout: 5))
        engine.emitLyla(commands[1], matching: commands, permit: .init())
        try cli("disable", "one")
        engine.emitLyla(commands[0], matching: commands, permit: .init())
        XCTAssertTrue(engine.waitUntilIdle(timeout: 5))
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "two\n")
        let runs = history.recent(limit: 5)
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs.first?.status, .succeeded)
        XCTAssertNil(runs.first?.stdoutSnippet)
        XCTAssertNil(runs.first?.stderrSnippet)
        try Data("{".utf8).write(to: store.url)
        engine.reload()
        XCTAssertTrue(engine.currentSnapshot.activeLylaCommands.isEmpty)
        XCTAssertThrowsError(try cli("list"))
    }
}

extension LylaAutomationTests {
    func testAppSpellingsAreWholeRequestsAndVetoCollisions() throws {
        let app = LylaTrigger(phrase: "T3", action: .app, value: "T3 Code (Nightly)")
        let cal = LylaTrigger(phrase: "open my calendar", action: .app, value: "Calendar")
        let rules = [app.rule(id: "app"), cal.rule(id: "cal")]
        for spoken in ["T three.", "T 3", "T3", "Hey Lyla, T three"] {
            XCTAssertEqual(LylaMatcher.match(spoken, rules: rules)?.id, "app")
        }
        XCTAssertEqual(LylaMatcher.match("Open my calendars.", rules: rules)?.id, "cal")
        for spoken in ["open calendars", "open my calendars today", "T four", "T three and run", "T three. T three."] {
            XCTAssertNil(LylaMatcher.match(spoken, rules: rules))
        }
        let other = LylaTrigger(phrase: "T three", action: .shortcut, value: "Other")
        XCTAssertNil(LylaMatcher.match("T three", rules: rules + [other.rule(id: "other")]))
        var wake = app
        wake.requiresWake = true
        XCTAssertNil(LylaMatcher.match("T three", rules: [wake.rule(id: "wake")]))
        for action in [LylaTrigger.Action.shortcut, .shell, .url] {
            var restricted = cal
            restricted.action = action
            XCTAssertNil(LylaMatcher.match("Open my calendars", rules: [restricted.rule(id: "other")]))
        }
    }

    @MainActor func testUnknownAppNameCannotBeApprovedInEditor() {
        let session = LylaCommandSheet.Session(commands: store)
        session.editor.draft = LylaTrigger(phrase: "open test", action: .app, value: UUID().uuidString)
        session.save(reload: nil)
        XCTAssertTrue(session.error?.contains("App not found") == true)
        XCTAssertTrue(store.load().document.hooks.isEmpty)
    }
}

extension LylaAutomationTests {
    func testEditingLauncherReplacesOnlyItsTriggerInRunningEngine() throws {
        let engine = HookEngine(store: store, history: HookRunHistory(url: root.appendingPathComponent("runs")),
                                watchFilesystem: false)
        defer { engine.stop() }
        var launcher = LylaTrigger(phrase: "T3", action: .app, value: "T3 Code (Nightly)")
        try store.saveLyla(launcher, id: "editor", replacing: nil, approve: true)
        try store.saveLyla(calendar, id: "calendar", replacing: nil, approve: true)
        engine.start(hooksEnabled: true, historyEnabled: false)
        let before = engine.currentSnapshot.activeLylaCommands
        let prior = try XCTUnwrap(before.first { $0.id == "editor" })
        XCTAssertEqual(LylaMatcher.match("T three.", rules: LylaTrigger.rules(before))?.id, "editor")
        launcher.phrase = "code"
        try store.saveLyla(launcher, id: prior.id, replacing: prior, approve: true)
        engine.reload()
        let after = engine.currentSnapshot.activeLylaCommands
        XCTAssertEqual(after.count, 2)
        let rules = LylaTrigger.rules(after)
        XCTAssertNil(LylaMatcher.match("T3", rules: rules))
        XCTAssertNil(LylaMatcher.match("T three.", rules: rules))
        XCTAssertEqual(LylaMatcher.match("Code.", rules: rules)?.id, "editor")
        XCTAssertEqual(LylaMatcher.match("Open calendar.", rules: rules)?.id, "calendar")
    }
}

extension LylaAutomationTests {
    func testNarrationProposalsMatchWholeRequestsAndSealLiteralText() throws {
        try cli("add", "--id", "screen", "--phrase", "what is this", "--narrate-screen")
        let matched = try cli("test", "What is this?")
        XCTAssertEqual(matched["id"] as? String, "screen")
        XCTAssertEqual(matched["approval"] as? String, "pending")
        XCTAssertEqual(try cli("test", "What is this about?")["matched"] as? Bool, false)
        XCTAssertThrowsError(try cli("add", "--id", "other", "--phrase", "another phrase", "--narrate-screen", "--speak", "test"))
        XCTAssertThrowsError(try cli("add", "--id", "other", "--phrase", "another phrase", "--speak", "  "))
        XCTAssertThrowsError(try LylaTrigger(phrase: "another phrase", action: .narrateScreen, value: "extra").hook(id: "other"))
        let literal = "Hello, world.\n$(date)"
        try cli("add", "--id", "fixed", "--phrase", "packing checklist", "--speak", literal, "--require-wake")
        XCTAssertEqual(try cli("test", "packing checklist")["matched"] as? Bool, false)
        XCTAssertEqual(try cli("test", "Hey Lyla, packing checklist.")["id"] as? String, "fixed")
        let proposed = try XCTUnwrap(store.load().document.hooks.last)
        XCTAssertEqual(proposed.command, ":")
        XCTAssertEqual(proposed.lyla?.value, literal)
        try store.saveLyla(XCTUnwrap(proposed.lyla), id: "fixed", replacing: proposed, approve: true)
        var edited = try XCTUnwrap(store.load().document.hooks.last)
        XCTAssertEqual(store.approvalStatus(for: edited), .approved)
        edited.lyla?.value = "Changed"
        XCTAssertEqual(store.approvalStatus(for: edited), .invalidSeal)
    }

    func testNativeNarrationChecksDiskAndCooldownWithoutShellDispatch() async throws {
        let history = HookRunHistory(url: root.appendingPathComponent("history"))
        let engine = HookEngine(store: store, history: history, watchFilesystem: false)
        defer { engine.stop() }
        let screen = LylaTrigger(phrase: "what is this", action: .narrateScreen)
        try store.saveLyla(screen, id: "screen", replacing: nil, approve: true)
        try store.saveLyla(calendar, id: "calendar", replacing: nil, approve: true)
        engine.start(hooksEnabled: true, historyEnabled: false)
        let commands = engine.currentSnapshot.activeLylaCommands
        engine.updateSettings(hooksEnabled: false, historyEnabled: false)
        XCTAssertTrue(engine.currentSnapshot.activeLylaCommands.isEmpty)
        let hook = try XCTUnwrap(commands.first)
        func check(_ step: LylaNarrationStep, _ allowed: Bool, permit: LylaRunPermit = .init()) async {
            let result = await engine.authorizeLylaNarration(hook, matching: commands, permit: permit, step: step)
            XCTAssertEqual(result, allowed)
        }
        await check(.scan, false)
        engine.updateSettings(hooksEnabled: true, historyEnabled: false)
        let cancelled = LylaRunPermit()
        cancelled.cancel()
        await check(.scan, false, permit: cancelled)
        engine.emitLyla(hook, matching: commands, permit: .init())
        XCTAssertTrue(engine.waitUntilIdle(timeout: 2))
        XCTAssertTrue(history.recent(limit: 5).isEmpty)
        let permit = LylaRunPermit()
        await check(.scan, true, permit: permit)
        await check(.play, false, permit: permit)
        try cli("disable", "screen")
        await check(.play, false)
        try cli("enable", "screen")
        await check(.play, true)
        await check(.scan, false)
        await check(.play, false)
        XCTAssertTrue(history.recent(limit: 5).isEmpty)
    }
}

extension LylaAutomationTests {
    func testAgentSpeakerProposalsAreExplicitAndSealed() throws {
        let v = Array(repeating: Float(0.1), count: 256)
        let me = LylaSpeaker.Profile(name: "Sam", centroid: v, isSelf: true)
        let other = LylaSpeaker.Profile(name: "Sam", centroid: v)
        func run(_ args: [String]) throws -> [String: Any] {
            try LylaCLI.perform(args, store: store, profiles: { [me, other, .init(name: "Empty")] })
        }
        let speakers = try XCTUnwrap(try run(["speakers"])["speakers"] as? [[String: Any]])
        XCTAssertEqual(speakers.count, 2)
        XCTAssertEqual(Set(speakers[0].keys), ["name", "id", "isSelf"])
        let add = ["add", "--id", "cal", "--phrase", "open my calendar", "--app", "Calendar"]
        XCTAssertThrowsError(try run(add + ["--speaker", "Sam"]))
        XCTAssertThrowsError(try run(add + ["--speaker", "missing"]))
        XCTAssertThrowsError(try run(add + ["--speaker", "me", "--speaker", "anyone"]))
        XCTAssertEqual(try run(add + ["--speaker", "me"])["approval"] as? String, "pending")
        let proposed = try XCTUnwrap(store.load().document.hooks.first)
        XCTAssertEqual(proposed.lyla?.speaker, LylaSpeaker(me))
        let dry = try run(["test", "open my calendar"])
        XCTAssertEqual(dry["speakerRequired"] as? Bool, true)
        XCTAssertEqual(dry["speakerVerified"] as? Bool, false)
        try store.saveLyla(XCTUnwrap(proposed.lyla), id: "cal", replacing: proposed, approve: true)
        let sealed = try XCTUnwrap(store.load().document.hooks.first)
        XCTAssertEqual(store.approvalStatus(for: sealed), .approved)
        var tampered = sealed
        tampered.lyla?.speaker = nil
        XCTAssertEqual(store.approvalStatus(for: tampered), .invalidSeal)
        tampered.lyla?.speaker = LylaSpeaker(other)
        XCTAssertEqual(store.approvalStatus(for: tampered), .invalidSeal)
        let replace = add + ["--replace"]
        _ = try run(replace)
        XCTAssertEqual(store.load().document.hooks.first?.lyla?.speaker, LylaSpeaker(me))
        _ = try run(replace + ["--speaker", other.id])
        XCTAssertEqual(store.load().document.hooks.first?.lyla?.speaker, LylaSpeaker(other))
        _ = try run(replace + ["--speaker", "anyone"])
        XCTAssertNil(store.load().document.hooks.first?.lyla?.speaker)
        XCTAssertEqual(try run(["test", "open my calendar"])["approval"] as? String, "pending")
    }

    func testRestrictedCommandsRejectMissingOrStaleProofOnHookQueue() async throws {
        let speaker = LylaSpeaker(.init(name: "Sam"))
        let marker = root.appendingPathComponent("ran")
        let action = LylaTrigger(phrase: "open my project", action: .shell,
                                 value: "/usr/bin/touch '\(marker.path)'", speaker: speaker)
        let read = LylaTrigger(phrase: "what is this", action: .narrateScreen, speaker: speaker)
        try store.saveLyla(action, id: "act", replacing: nil, approve: true)
        try store.saveLyla(read, id: "read", replacing: nil, approve: true)
        let engine = HookEngine(store: store, history: .init(url: root.appendingPathComponent("history")), watchFilesystem: false)
        defer { engine.stop() }
        engine.start(hooksEnabled: true, historyEnabled: false)
        let commands = engine.currentSnapshot.activeLylaCommands
        let a = try XCTUnwrap(commands.first { $0.id == "act" })
        let b = try XCTUnwrap(commands.first { $0.id == "read" })
        for proof in [nil, LylaVoiceProof(speaker: speaker, revision: .distantPast)] {
            engine.emitLyla(a, matching: commands, permit: .init(voiceProof: proof))
            for step in [LylaNarrationStep.scan, .play] {
                let allowed = await engine.authorizeLylaNarration(b, matching: commands, permit: .init(voiceProof: proof), step: step)
                XCTAssertFalse(allowed)
            }
        }
        XCTAssertTrue(engine.waitUntilIdle(timeout: 5))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }
}
