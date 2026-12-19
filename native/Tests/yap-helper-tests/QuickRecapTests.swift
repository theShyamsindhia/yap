import CoreGraphics
import Foundation
import XCTest

@testable import yap_helper

final class QuickRecapTests: XCTestCase {
    private let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    // MARK: - 1. Config Serialization & Backwards-Compatibility

    func testConfigBackwardsCompatibleDefaultsAndWindowClamping() throws {
        // Legacy config without recap keys decodes with defaults: recapHotkey = nil, recapWindowMinutes = 5.
        let legacy = try JSONDecoder().decode(Config.self, from: Data("{}".utf8))
        XCTAssertNil(legacy.recapHotkey)
        XCTAssertEqual(legacy.recapWindowMinutes, 5)

        // Valid presets decode verbatim.
        for valid in [5, 10, 15] {
            let data = Data(#"{"recapWindowMinutes": \#(valid)}"#.utf8)
            let decoded = try JSONDecoder().decode(Config.self, from: data)
            XCTAssertEqual(decoded.recapWindowMinutes, valid)
        }

        // Invalid / out-of-range values clamp cleanly to [5, 10, 15].
        XCTAssertEqual(Config.clampedRecapWindowMinutes(-10), 5)
        XCTAssertEqual(Config.clampedRecapWindowMinutes(0), 5)
        XCTAssertEqual(Config.clampedRecapWindowMinutes(7), 5)
        XCTAssertEqual(Config.clampedRecapWindowMinutes(8), 10)
        XCTAssertEqual(Config.clampedRecapWindowMinutes(12), 10)
        XCTAssertEqual(Config.clampedRecapWindowMinutes(13), 15)
        XCTAssertEqual(Config.clampedRecapWindowMinutes(99), 15)

        let badWindow = try JSONDecoder().decode(
            Config.self, from: Data(#"{"recapWindowMinutes": 42, "recapHotkey": "  double:middle_click  "}"#.utf8))
        XCTAssertEqual(badWindow.recapWindowMinutes, 15)
        XCTAssertEqual(badWindow.recapHotkey, "double:middle_click")

        let malformed = try JSONDecoder().decode(
            Config.self, from: Data(#"{"recapWindowMinutes": "ten", "recapHotkey": "   "}"#.utf8))
        XCTAssertEqual(malformed.recapWindowMinutes, 5)
        XCTAssertNil(malformed.recapHotkey)
    }

    func testConfigSaveAndLoadRoundTripWithRecapSettings() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("yap-recap-cfg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let file = tempDir.appendingPathComponent("config.json")

        var cfg = Config()
        cfg.recapHotkey = "cmd+opt+r"
        cfg.recapWindowMinutes = 10
        cfg.save(to: file)

        let loaded = Config.load(from: file)
        XCTAssertEqual(loaded.recapHotkey, "cmd+opt+r")
        XCTAssertEqual(loaded.recapWindowMinutes, 10)

        // Clearing recapHotkey persists explicit null and stays nil on reload.
        var cleared = loaded
        cleared.recapHotkey = nil
        cleared.recapWindowMinutes = 15
        cleared.save(to: file)

        let reloaded = Config.load(from: file)
        XCTAssertNil(reloaded.recapHotkey)
        XCTAssertEqual(reloaded.recapWindowMinutes, 15)
    }

    // MARK: - 2. HotkeySpec Parsing, Firing & Conflict Detection

    func testRecapHotkeySpecsParseAndFireInHotkeyMonitor() throws {
        // 1. Single chord: cmd+opt+r
        let chordSpec = try HotkeySpec.parse("cmd+opt+r")
        XCTAssertEqual(chordSpec.displayName, "⌘⌥R")
        let chordMonitor = HotkeyMonitor(specs: [try HotkeySpec.parse("fn")], recapSpec: chordSpec)
        var chordTriggers = 0
        chordMonitor.onRecapToggle = { chordTriggers += 1 }
        let cmdOpt = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | CGEventFlags.maskAlternate.rawValue)
        let rDown = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 15, keyDown: true))
        rDown.flags = cmdOpt
        let rUp = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 15, keyDown: false))
        rUp.flags = cmdOpt
        XCTAssertTrue(chordMonitor.handle(type: .keyDown, event: rDown))
        XCTAssertTrue(chordMonitor.handle(type: .keyUp, event: rUp))
        XCTAssertEqual(chordTriggers, 1)

        // 2. Double modifier tap: double:right_option
        let doubleModSpec = try HotkeySpec.parse("double:right_option")
        XCTAssertEqual(doubleModSpec.displayName, "2× Right ⌥")
        let modMonitor = HotkeyMonitor(specs: [try HotkeySpec.parse("fn")], recapSpec: doubleModSpec)
        var clock: TimeInterval = 10.0
        modMonitor.now = { clock }
        var modTriggers = 0
        modMonitor.onRecapToggle = { modTriggers += 1 }

        let optRightFlags = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x40)
        func tapRightOption(at t: TimeInterval) throws {
            clock = t
            let down = try XCTUnwrap(CGEvent(source: nil))
            down.flags = optRightFlags
            _ = modMonitor.handle(type: .flagsChanged, event: down)
            clock = t + 0.05
            let up = try XCTUnwrap(CGEvent(source: nil))
            up.flags = CGEventFlags(rawValue: 0)
            _ = modMonitor.handle(type: .flagsChanged, event: up)
        }
        try tapRightOption(at: 10.0)
        XCTAssertEqual(modTriggers, 0, "Single tap must not fire double:right_option")
        try tapRightOption(at: 10.2)
        XCTAssertEqual(modTriggers, 1, "Second tap within window must fire double:right_option")

        // 3. Double mouse click: double:middle_click
        let doubleClickSpec = try HotkeySpec.parse("double:middle_click")
        XCTAssertEqual(doubleClickSpec.displayName, "2× Middle Click")
        XCTAssertEqual(doubleClickSpec.mouseButton, 2)
        let mouseMonitor = HotkeyMonitor(specs: [try HotkeySpec.parse("fn")], recapSpec: doubleClickSpec)
        var mouseClock: TimeInterval = 20.0
        mouseMonitor.now = { mouseClock }
        var mouseTriggers = 0
        mouseMonitor.onRecapToggle = { mouseTriggers += 1 }

        func middleClick(at t: TimeInterval) throws {
            mouseClock = t
            let down = try XCTUnwrap(CGEvent(
                mouseEventSource: nil, mouseType: .otherMouseDown, mouseCursorPosition: .zero, mouseButton: .center))
            down.setIntegerValueField(.mouseEventButtonNumber, value: 2)
            _ = mouseMonitor.handle(type: .otherMouseDown, event: down)
            let up = try XCTUnwrap(CGEvent(
                mouseEventSource: nil, mouseType: .otherMouseUp, mouseCursorPosition: .zero, mouseButton: .center))
            up.setIntegerValueField(.mouseEventButtonNumber, value: 2)
            _ = mouseMonitor.handle(type: .otherMouseUp, event: up)
        }
        try middleClick(at: 20.0)
        XCTAssertEqual(mouseTriggers, 0, "Single click must not fire double:middle_click")
        try middleClick(at: 20.18)
        XCTAssertEqual(mouseTriggers, 1, "Double click within window must fire double:middle_click")
    }

    func testRecapHotkeyConflictDetection() {
        var cfg = Config()
        cfg.hotkey = "fn"
        cfg.meetingHotkey = "double:right_option"
        cfg.readClipboardHotkey = "right_option"
        cfg.meetingBookmarkHotkey = "right_command"
        cfg.meetingNoteHotkey = "double:right_command"
        cfg.speakImageHotkey = "option+shift+i"
        cfg.recapHotkey = "cmd+opt+r"

        // Conflict checks against every other aux hotkey.
        XCTAssertEqual(
            AppStore.auxHotkeyConflict("double:right_option", in: cfg, ignoring: \.recapHotkey),
            "the meeting toggle"
        )
        XCTAssertEqual(
            AppStore.auxHotkeyConflict("right_option", in: cfg, ignoring: \.recapHotkey),
            "reading the clipboard"
        )
        XCTAssertEqual(
            AppStore.auxHotkeyConflict("right_command", in: cfg, ignoring: \.recapHotkey),
            "instant bookmarks"
        )
        XCTAssertEqual(
            AppStore.auxHotkeyConflict("double:right_command", in: cfg, ignoring: \.recapHotkey),
            "bookmark + note"
        )
        XCTAssertEqual(
            AppStore.auxHotkeyConflict("option+shift+i", in: cfg, ignoring: \.recapHotkey),
            "Speak-an-Image"
        )
        // Reverse check: another shortcut trying to claim recapHotkey sees Quick Catch-Up conflict.
        XCTAssertEqual(
            AppStore.auxHotkeyConflict("command+option+r", in: cfg, ignoring: \.meetingHotkey),
            "Quick Catch-Up"
        )
        // Same physical key with different tap count does NOT conflict!
        XCTAssertNil(
            AppStore.auxHotkeyConflict("triple:right_option", in: cfg, ignoring: \.recapHotkey)
        )
        XCTAssertNil(
            AppStore.auxHotkeyConflict("double:middle_click", in: cfg, ignoring: \.recapHotkey)
        )

        // AppStore.setRecapHotkey rejects dictation & aux conflicts and accepts clean shortcuts.
        let store = AppStore(config: cfg, state: DaemonState())
        store.setRecapHotkey("fn")
        XCTAssertNotNil(store.hotkeyError)
        XCTAssertEqual(store.config.recapHotkey, "cmd+opt+r")

        store.setRecapHotkey("double:right_option")
        XCTAssertNotNil(store.hotkeyError)
        XCTAssertEqual(store.config.recapHotkey, "cmd+opt+r")

        store.setRecapHotkey("double:middle_click")
        XCTAssertNil(store.hotkeyError)
        XCTAssertEqual(store.config.recapHotkey, "double:middle_click")
        XCTAssertEqual(store.recapHotkeyDisplay, "2× Middle Click")

        store.clearRecapHotkey()
        XCTAssertNil(store.config.recapHotkey)
        XCTAssertNil(store.recapHotkeyDisplay)
    }

    // MARK: - 3. Window Filtering, Chronological Merge & Deduplication

    func testWindowBoundaries5And10And15MinutesAndDeduplication() throws {
        let root = makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_780_000_000)

        // Saved Ambient session spanning -20m .. -1m with turns at -18m, -12m, -7m, -2m.
        let ambientStart = now.addingTimeInterval(-20 * 60)
        let ambientDoc = MeetingTranscriptDocument(
            id: "ambient-today",
            title: "Ambient chat",
            createdAt: iso.string(from: ambientStart),
            endedAt: iso.string(from: now.addingTimeInterval(-60)),
            status: .completed,
            captureMode: .singleMic,
            speakers: [
                MeetingSpeaker(id: "S0", displayName: "Alex", isYou: false),
                MeetingSpeaker(id: "S1", displayName: "You", isYou: true),
            ],
            segments: [
                MeetingSegment(id: "a1", speakerId: "S0", speakerLabel: "Alex", start: 2 * 60, end: 2 * 60 + 6, text: "Old topic from eighteen minutes ago."),
                MeetingSegment(id: "a2", speakerId: "S0", speakerLabel: "Alex", start: 8 * 60, end: 8 * 60 + 8, text: "Twelve minutes ago we reviewed the onboarding copy."),
                MeetingSegment(id: "a3", speakerId: "S1", speakerLabel: "You", start: 13 * 60, end: 13 * 60 + 5, text: "Seven minutes ago we agreed to test the dark mode contrast."),
                // Overlaps closely with the active meeting turn at -2m to verify cross-source dedup.
                MeetingSegment(id: "a4", speakerId: "S0", speakerLabel: "Alex", start: 18 * 60 + 1, end: 18 * 60 + 7, text: "Can you deploy the Quick Catch-Up patch before Friday?"),
                // Peer-muted redacted turn must be ignored.
                MeetingSegment.peerMutedPlaceholder(id: "a5", peerName: "Sam", start: 18 * 60 + 20, end: 18 * 60 + 25),
            ],
            metrics: MeetingQualityMetadata(durationSeconds: 19 * 60),
            isAmbient: true
        )
        try writeSession(ambientDoc, in: root)

        // Active live meeting running for the last 4 minutes with turns at -2m and -30s.
        let activeMeeting = LiveMeetingRecapInput(
            sessionId: "mtg-live",
            title: "Product Sync",
            startedAt: now.addingTimeInterval(-4 * 60),
            baseSeconds: 0,
            currentSessionSeconds: 4 * 60,
            segments: [
                MeetingSegment(id: "m1", speakerId: "M1", speakerLabel: "Priya", start: 2 * 60, end: 2 * 60 + 6, text: "Can you deploy the Quick Catch-Up patch before Friday?"),
                MeetingSegment(id: "m2", speakerId: "M0", speakerLabel: "You", start: 3 * 60 + 30, end: 3 * 60 + 35, text: "Yes, I'll run the release verification tonight."),
            ]
        )

        // 5-minute window: only the 2 active meeting turns (duplicate Ambient turn a4 dropped!).
        let snap5 = QuickRecapCollector.collect(
            window: .five,
            now: now,
            activeMeeting: activeMeeting,
            liveAmbient: LiveAmbientRecapInput(isEnabled: true, isVaultLocked: false, hasActiveLockedEpisode: false, activeDocument: nil),
            meetingsRoot: root
        )
        XCTAssertEqual(snap5.turns.count, 2)
        XCTAssertEqual(snap5.sourceKind, .activeMeeting)
        XCTAssertEqual(snap5.speakerCount, 2) // Priya + You
        XCTAssertEqual(snap5.turns.map(\.speakerLabel), ["Priya", "You"])
        XCTAssertTrue(snap5.turns[0].timestamp < snap5.turns[1].timestamp)

        // 10-minute window: adds Ambient turn a3 (-7m) + 2 meeting turns = 3 turns, mixed source.
        let snap10 = QuickRecapCollector.collect(
            window: .ten,
            now: now,
            activeMeeting: activeMeeting,
            liveAmbient: LiveAmbientRecapInput(isEnabled: true, isVaultLocked: false, hasActiveLockedEpisode: false, activeDocument: nil),
            meetingsRoot: root
        )
        XCTAssertEqual(snap10.turns.count, 3)
        XCTAssertEqual(snap10.sourceKind, .mixed)
        XCTAssertTrue(snap10.turns[0].text.contains("Seven minutes ago"))
        XCTAssertTrue(snap10.turns[1].timestamp <= snap10.turns[2].timestamp)

        // 15-minute window: adds Ambient turn a2 (-12m), still excludes a1 (-18m).
        let snap15 = QuickRecapCollector.collect(
            window: .fifteen,
            now: now,
            activeMeeting: activeMeeting,
            liveAmbient: LiveAmbientRecapInput(isEnabled: true, isVaultLocked: false, hasActiveLockedEpisode: false, activeDocument: nil),
            meetingsRoot: root
        )
        XCTAssertEqual(snap15.turns.count, 4)
        XCTAssertEqual(snap15.speakerCount, 3) // Alex, You, Priya
        XCTAssertFalse(snap15.turns.contains(where: { $0.text.contains("eighteen minutes ago") }))
        XCTAssertTrue(snap15.turns.first?.text.contains("Twelve minutes ago") == true)
    }

    // MARK: - 4. Extractive Fallback, LLM Parsing & Empty Window

    func testEmptyWindowAndExtractiveFallbackSummary() async {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let summarizer = QuickRecapSummarizer(llmComplete: { _, _, _ in nil })

        // Empty window returns clean empty state.
        let emptyRoot = makeTempDir()
        defer { try? FileManager.default.removeItem(at: emptyRoot) }
        let emptySnap = QuickRecapCollector.collect(
            window: .five,
            now: now,
            liveAmbient: LiveAmbientRecapInput(isEnabled: false, isVaultLocked: false, hasActiveLockedEpisode: false, activeDocument: nil),
            meetingsRoot: emptyRoot
        )
        let emptyResult = await summarizer.summarize(emptySnap, now: now)
        XCTAssertEqual(emptyResult.state, .empty(ambientEnabled: false, meetingRecording: false))

        // Non-empty window with LLM unavailable falls back to deterministic high-signal extractive bullets.
        let turns = [
            QuickRecapTurn(id: "t1", sessionId: "s1", isAmbient: true, isLiveMeeting: false, speakerLabel: "You", text: "Yeah.", timestamp: now.addingTimeInterval(-240), endTimestamp: now.addingTimeInterval(-239), sessionOffsetSeconds: 10),
            QuickRecapTurn(id: "t2", sessionId: "s1", isAmbient: true, isLiveMeeting: false, speakerLabel: "Maya", text: "We decided to move the v0.1.80 release deadline to Friday morning.", timestamp: now.addingTimeInterval(-200), endTimestamp: now.addingTimeInterval(-194), sessionOffsetSeconds: 50),
            QuickRecapTurn(id: "t3", sessionId: "s1", isAmbient: true, isLiveMeeting: false, speakerLabel: "You", text: "Okay.", timestamp: now.addingTimeInterval(-170), endTimestamp: now.addingTimeInterval(-169), sessionOffsetSeconds: 80),
            QuickRecapTurn(id: "t4", sessionId: "s1", isAmbient: true, isLiveMeeting: false, speakerLabel: "Maya", text: "Can you check the Quick Catch-Up shortcut conflict tests before we merge?", timestamp: now.addingTimeInterval(-110), endTimestamp: now.addingTimeInterval(-104), sessionOffsetSeconds: 140),
            QuickRecapTurn(id: "t5", sessionId: "s1", isAmbient: true, isLiveMeeting: false, speakerLabel: "You", text: "I'll run the full swift test suite and build the release app today.", timestamp: now.addingTimeInterval(-45), endTimestamp: now.addingTimeInterval(-40), sessionOffsetSeconds: 205),
        ]
        let snap = QuickRecapActivitySnapshot(
            window: .five,
            collectedAt: now,
            windowStart: now.addingTimeInterval(-300),
            turns: turns,
            sourceKind: .ambient,
            speakerCount: 2,
            primarySessionId: "s1",
            primarySessionIsAmbient: true,
            primarySessionJumpSeconds: 205,
            hasLockedAmbientSessions: false,
            lockedAmbientSessionCount: 0,
            ambientIsEnabled: true,
            meetingIsRecording: false
        )

        let result = await summarizer.summarize(snap, now: now)
        guard case .ready(let summary) = result.state else {
            XCTFail("Expected ready summary, got \(result.state)")
            return
        }
        XCTAssertFalse(summary.usedLocalLLM)
        XCTAssertGreaterThanOrEqual(summary.bullets.count, 2)
        XCTAssertLessThanOrEqual(summary.bullets.count, 4)
        // High-signal turns beat bare filler turns like "Yeah." / "Okay."
        XCTAssertTrue(summary.bullets.contains(where: { $0.contains("Friday morning") }))
        XCTAssertTrue(summary.bullets.contains(where: { $0.contains("shortcut conflict tests") }))
        XCTAssertFalse(summary.bullets.contains(where: { $0 == "You: Yeah." || $0 == "You: Okay." }))
        XCTAssertTrue(summary.markdownForCopy(snapshot: snap).contains("Catch-Up (5 min)"))
        XCTAssertFalse(summary.plainTextForSpeech.isEmpty)
    }

    func testLLMBulletParserCleansFormattingAndRejectsRefusals() {
        let raw = """
        Here is a summary:
        - **Decided** to ship the Quick Catch-Up panel on Friday.
        2. Priya asked you to verify Touch ID vault privacy gating.
        • As an AI language model I cannot verify external links.
        - **Decided** to ship the Quick Catch-Up panel on Friday.
        """
        let parsed = QuickRecapSummarizer.parseLLMBullets(raw)
        XCTAssertEqual(parsed, [
            "Decided to ship the Quick Catch-Up panel on Friday.",
            "Priya asked you to verify Touch ID vault privacy gating.",
        ])
    }

    // MARK: - 5. Privacy-Lock Gating (Ambient Vault / Touch ID)

    func testPrivacyLockNeverExposesLockedAmbientTranscript() async throws {
        let root = makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let secretText = "Top secret salary number 999888777"
        let doc = MeetingTranscriptDocument(
            id: "ambient-secret",
            title: "Private Conversation",
            createdAt: iso.string(from: now.addingTimeInterval(-180)),
            endedAt: iso.string(from: now.addingTimeInterval(-30)),
            status: .completed,
            captureMode: .singleMic,
            speakers: [MeetingSpeaker(id: "S0", displayName: "You", isYou: true)],
            segments: [
                MeetingSegment(id: "s1", speakerId: "S0", speakerLabel: "You", start: 10, end: 20, text: secretText),
            ],
            metrics: MeetingQualityMetadata(durationSeconds: 150),
            isAmbient: true
        )
        let dir = try writeSession(doc, in: root)
        let backend = SoftwareVaultBackend()
        _ = try AmbientVault.sealSession(in: dir, doc: doc, existingDEK: nil, backend: backend)

        // 1. Encrypted disk Ambient session + vault locked -> returns .locked, zero turns/text leaked!
        let lockedSnap = QuickRecapCollector.collect(
            window: .five,
            now: now,
            liveAmbient: LiveAmbientRecapInput(
                isEnabled: true,
                isVaultLocked: true,
                hasActiveLockedEpisode: true,
                activeDocument: doc // Even if mistakenly supplied, vault lock must refuse it!
            ),
            meetingsRoot: root,
            ambientVaultEnabled: true
        )
        XCTAssertTrue(lockedSnap.turns.isEmpty)
        XCTAssertTrue(lockedSnap.hasLockedAmbientSessions)
        XCTAssertGreaterThanOrEqual(lockedSnap.lockedAmbientSessionCount, 1)

        let summarizer = QuickRecapSummarizer(llmComplete: { _, _, _ in
            XCTFail("LLM must never be invoked for locked Ambient sessions")
            return nil
        })
        let lockedResult = await summarizer.summarize(lockedSnap, now: now)
        guard case .locked(let count) = lockedResult.state else {
            XCTFail("Expected .locked state, got \(lockedResult.state)")
            return
        }
        XCTAssertGreaterThanOrEqual(count, 1)

        // 2. Active non-ambient meeting alongside locked Ambient -> summarizes ONLY meeting, excludes secret Ambient.
        let liveMeeting = LiveMeetingRecapInput(
            sessionId: "mtg-open",
            title: "Design Review",
            startedAt: now.addingTimeInterval(-120),
            baseSeconds: 0,
            currentSessionSeconds: 120,
            segments: [
                MeetingSegment(id: "m1", speakerId: "M0", speakerLabel: "Raj", start: 60, end: 66, text: "Let's keep the Quick Catch-Up header compact."),
            ]
        )
        let mixedLockedSnap = QuickRecapCollector.collect(
            window: .five,
            now: now,
            activeMeeting: liveMeeting,
            liveAmbient: LiveAmbientRecapInput(isEnabled: true, isVaultLocked: true, hasActiveLockedEpisode: true, activeDocument: doc),
            meetingsRoot: root,
            ambientVaultEnabled: true
        )
        XCTAssertEqual(mixedLockedSnap.turns.count, 1)
        XCTAssertTrue(mixedLockedSnap.hasLockedAmbientSessions)
        XCTAssertFalse(mixedLockedSnap.turns.contains(where: { $0.text.contains("999888777") }))
    }

    // MARK: - 6. Summary Caching & Invalidation

    func testSummaryCachingAndInvalidationOnNewTurnOrWindowChange() async {
        final class AtomicCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func next() -> Int {
                lock.withLock {
                    value += 1
                    return value
                }
            }
            var current: Int { lock.withLock { value } }
        }

        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let counter = AtomicCounter()

        let summarizer = QuickRecapSummarizer(
            llmComplete: { _, _, _ in
                let n = counter.next()
                return "- Summary pass \(n): agreed on the catch-up design."
            },
            modelLabelProvider: { "Gemma 4 E2B" }
        )

        let t1 = QuickRecapTurn(
            id: "t1", sessionId: "s1", isAmbient: true, isLiveMeeting: false,
            speakerLabel: "Raj", text: "Let's add a 5, 10, and 15 minute catch-up panel.",
            timestamp: now.addingTimeInterval(-120), endTimestamp: now.addingTimeInterval(-115),
            sessionOffsetSeconds: 10
        )
        let snap5 = QuickRecapActivitySnapshot(
            window: .five, collectedAt: now, windowStart: now.addingTimeInterval(-300),
            turns: [t1], sourceKind: .ambient, speakerCount: 1,
            primarySessionId: "s1", primarySessionIsAmbient: true, primarySessionJumpSeconds: 10,
            hasLockedAmbientSessions: false, lockedAmbientSessionCount: 0,
            ambientIsEnabled: true, meetingIsRecording: false
        )

        // First call computes via LLM.
        let r1 = await summarizer.summarize(snap5, now: now)
        XCTAssertEqual(counter.current, 1)
        guard case .ready(let s1) = r1.state else { return XCTFail("Expected ready") }
        XCTAssertTrue(s1.usedLocalLLM)
        XCTAssertEqual(s1.bullets, ["Summary pass 1: agreed on the catch-up design."])

        // Switching to 10m computes fresh entry (different window key).
        var snap10 = snap5
        snap10.window = .ten
        let r10 = await summarizer.summarize(snap10, now: now.addingTimeInterval(2))
        XCTAssertEqual(counter.current, 2)
        guard case .ready(let s10) = r10.state else { return XCTFail("Expected ready") }
        XCTAssertEqual(s10.bullets, ["Summary pass 2: agreed on the catch-up design."])

        // Switching back to 5m hits cache immediately (no new LLM call).
        let r5Again = await summarizer.summarize(snap5, now: now.addingTimeInterval(4))
        XCTAssertEqual(counter.current, 2)
        guard case .ready(let s5Again) = r5Again.state else { return XCTFail("Expected ready") }
        XCTAssertEqual(s5Again.bullets, s1.bullets)

        // New turn arriving invalidates cache and triggers fresh summarization.
        let t2 = QuickRecapTurn(
            id: "t2", sessionId: "s1", isAmbient: true, isLiveMeeting: false,
            speakerLabel: "Maya", text: "Also add a Read Aloud button in the footer.",
            timestamp: now.addingTimeInterval(-20), endTimestamp: now.addingTimeInterval(-15),
            sessionOffsetSeconds: 110
        )
        var snap5Updated = snap5
        snap5Updated.turns = [t1, t2]
        let rUpdated = await summarizer.summarize(snap5Updated, now: now.addingTimeInterval(6))
        XCTAssertEqual(counter.current, 3)
        guard case .ready(let sUpdated) = rUpdated.state else { return XCTFail("Expected ready") }
        XCTAssertEqual(sUpdated.bullets, ["Summary pass 3: agreed on the catch-up design."])

        // Explicit cache clear forces fresh summarization even for unchanged snapshot.
        summarizer.clearCache()
        _ = await summarizer.summarize(snap5Updated, now: now.addingTimeInterval(8))
        XCTAssertEqual(counter.current, 4)
    }

    // MARK: - Helpers

    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("yap-recap-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    private func writeSession(_ doc: MeetingTranscriptDocument, in root: URL) throws -> URL {
        let dir = root.appendingPathComponent(doc.id, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try MeetingStore.saveTranscript(doc, in: dir)
        let summary = MeetingStore.summaryRecord(for: doc, directoryPath: dir.path)
        try MeetingStore.saveSummary(summary, in: dir)
        return dir
    }
}
