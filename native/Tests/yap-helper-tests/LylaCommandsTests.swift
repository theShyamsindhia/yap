import XCTest
@testable import yap_helper

final class LylaCommandsTests: XCTestCase {
    func testAssistantIsOptInAndDisablingRevokesVoiceSend() throws {
        let decoder = JSONDecoder()
        for json in ["{}", #"{"ambientEnabled":true}"#, #"{"lylaEnabled":"on","lylaAllowSend":true}"#] {
            let config = try decoder.decode(Config.self, from: Data(json.utf8))
            XCTAssertFalse(config.lylaEnabled)
            XCTAssertFalse(config.lylaAllowSend)
        }
        var config = Config()
        config.lylaEnabled = true
        XCTAssertFalse(config.ambientEnabled)
        XCTAssertFalse(config.lylaAllowSend)
        config.lylaAllowSend = true
        config = try decoder.decode(Config.self, from: JSONEncoder().encode(config))
        XCTAssertTrue(config.lylaEnabled && config.lylaAllowSend)
        config.lylaEnabled = false
        XCTAssertFalse(config.lylaAllowSend)
    }

    func testIntentIsAnchoredAndPayloadRemainsLiteral() {
        for text in ["send message", "I said hey Lyla, send message", "Hey Lyla confirm send please",
                     "Lyla cancel", "Hey Lyla dictate", "Hey Lyla send message confirm send",
                     "Hey Lily stop", "Hey Lylaa send message", "Hey Lilac confirm send", "Lila stop",
                     "They said Hey Lila, confirm send", "Hey Lila don't send message"] {
            XCTAssertNil(LylaIntent(text))
        }
        XCTAssertEqual(LylaIntent("Hey, Lyla. What’s going on?"), .read)
        XCTAssertEqual(LylaIntent("Hey Lila, confirm send."), .confirmSend)
        XCTAssertEqual(LylaIntent("Hey Lila, dictate Ask Lila."), .dictate("Ask Lila."))
        XCTAssertEqual(LylaIntent("Hey Lyla, dictate Don't send message."), .dictate("Don't send message."))
        XCTAssertEqual(LylaIntent("Hey Lyla, stop!"), .stop)
        XCTAssertEqual(LylaIntent("Hey Lyla cancel."), .cancel)
    }

    func testPlaybackAllowsOnlyInterruption() {
        for text in ["Hey Lyla dictate yes", "Hey Lyla confirm send", "Hey Lyla send message", "Hey Lyla read this"] {
            XCTAssertNil(LylaIntent.admitted(text, duringPlayback: true))
            XCTAssertNotNil(LylaIntent.admitted(text, duringPlayback: false))
        }
        XCTAssertEqual(LylaIntent.admitted("Hey Lyla stop", duringPlayback: true), .stop)
        XCTAssertEqual(LylaIntent.admitted("Hey Lyla cancel", duringPlayback: true), .cancel)
    }

    func testFreshSeparateConfirmationIsSingleUse() {
        var c = LylaCommands<Int>()
        XCTAssertEqual(c.receive(.dictate("hello"), target: 3, value: "", now: 1, allowSend: true), .insert("hello"))
        XCTAssertEqual(c.receive(.requestSend, target: 3, value: "hello", now: 2, allowSend: true), .ask)
        XCTAssertEqual(c.receive(.confirmSend, target: 3, value: "hello", now: 3, allowSend: true), .submit("hello"))
        XCTAssertEqual(c.receive(.confirmSend, target: 3, value: "hello", now: 4, allowSend: true), .none)
    }

    func testBlockedDraftAndInvalidation() {
        for value in [nil, "pre-existing"] as [String?] {
            var c = LylaCommands<Int>()
            XCTAssertEqual(c.receive(.dictate("hello"), target: 3, value: value, now: 1, allowSend: true), .none)
        }
        for scenario in 0...8 {
            var c = LylaCommands<Int>()
            _ = c.receive(.dictate("hello"), target: 3, value: "", now: 1, allowSend: scenario != 0)
            if scenario != 1 {
                _ = c.receive(.requestSend, target: 3, value: "hello", now: 2, allowSend: true)
            }
            if scenario == 2 { c.invalidate(unless: nil, now: 3) }
            if scenario == 3 { _ = c.receive(.cancel, target: 3, value: nil, now: 3, allowSend: true) }
            if scenario == 4 { _ = c.receive(nil, target: 3, value: nil, now: 3, allowSend: true) }
            XCTAssertEqual(c.receive(.confirmSend, target: scenario == 5 ? 2 : 3,
                                      value: scenario == 6 ? "edited" : "hello",
                                      now: scenario == 7 ? 10 : 4, allowSend: scenario != 8), .none)
            XCTAssertFalse(c.pending)
        }
    }

    func testLevelNoiseAndLengthVeto() {
        func capture(_ level: Float, floor: Float = 0, count: Int = 3) -> [Float]? {
            var gate = LylaUtterance()
            for _ in 0..<12 { _ = gate.feed(Array(repeating: floor, count: 4096), speech: false) }
            for _ in 0..<count { _ = gate.feed(Array(repeating: level, count: 4096), speech: true) }
            _ = gate.feed(Array(repeating: 0, count: 4096), speech: false)
            return gate.feed(Array(repeating: 0, count: 4096), speech: false)
        }
        XCTAssertNotNil(capture(0.03))
        XCTAssertNil(capture(0.003))
        XCTAssertNil(capture(0.03, floor: 0.02))
        XCTAssertNil(capture(0.1, count: 1))
        XCTAssertNil(capture(0.1, count: 65))
    }

    func testLatestMeaningfulAnswerFromItsBeginning() {
        let root = LylaNode(.container, "", [
            LylaNode(.answer, "", [LylaNode(.content, "previous")]),
            LylaNode(.answer, "", [LylaNode(.content, "First line"), LylaNode(.content, "Second line")]),
            LylaNode(.answer, "", [LylaNode(.excluded, "", [LylaNode(.content, "password")])]),
            LylaNode(.content, "footer")
        ])
        XCTAssertEqual(root.narration(), "First line\nSecond line")
        let log = LylaNode(.conversation, "", ["older", "newest"].map { LylaNode(.message, "", [LylaNode(.content, $0)]) })
        XCTAssertEqual(log.narration(), "newest")
        let groups = LylaNode(.conversation, "", [
            LylaNode(.container, "", [LylaNode(.content, "older")]),
            LylaNode(.container, "", [LylaNode(.content, "Start"), LylaNode(.content, "Finish")]),
            LylaNode(.container, "", [LylaNode(.excluded, "Copy")])])
        XCTAssertEqual(groups.narration(), "Start\nFinish")
        let page = LylaNode(.container, "", [LylaNode(.content, "top nav"),
            LylaNode(.main, "", [LylaNode(.content, "Heading"), LylaNode(.content, "Details")])])
        XCTAssertEqual(page.narration(), "Heading\nDetails")
        XCTAssertNil(LylaNode(.excluded, "", [root]).narration())
        for role in ["AXTextArea", "AXTextField", "AXSecureTextField", "AXToolbar", "AXButton"] {
            XCTAssertEqual(LylaNode.classify(role: role, semantics: "", protected: false), .excluded)
        }
        XCTAssertEqual(LylaNode.classify(role: "AXGroup", semantics: "AXLandmarkMain", protected: false), .main)
        XCTAssertEqual(LylaNode.classify(role: "AXGroup", semantics: "assistant", protected: true), .excluded)
    }

    func testSessionFailsClosed() {
        var session = ["kCGSSessionOnConsoleKey": true, "kCGSessionLoginDoneKey": true]
        XCTAssertTrue(LylaFocus.allowed(session: session, trusted: true, secureInput: false))
        XCTAssertFalse(LylaFocus.allowed(session: nil, trusted: true, secureInput: false))
        XCTAssertFalse(LylaFocus.allowed(session: session, trusted: false, secureInput: false))
        XCTAssertFalse(LylaFocus.allowed(session: session, trusted: true, secureInput: true))
        session["CGSSessionScreenIsLocked"] = true
        XCTAssertFalse(LylaFocus.allowed(session: session, trusted: true, secureInput: false))
    }
}

extension LylaCommandsTests {
    func testOneSyllableNeedsSustainedSpeechAndCanStraddleChunks() {
        let silent = [Float](repeating: 0, count: 4096)
        func classify(_ lead: [Float], _ speech: [Float]) -> Bool {
            var gate = LylaUtterance()
            _ = gate.feed(lead, speech: false, allowQuietAppLaunch: true)
            _ = gate.feed(speech, speech: true, allowQuietAppLaunch: true)
            _ = gate.feed(silent, speech: false, allowQuietAppLaunch: true)
            let pcm = gate.feed(silent, speech: false, allowQuietAppLaunch: true)
            return pcm != nil && gate.singleWordOnly && gate.appLaunchOnly
        }
        var a = silent, b = silent
        for i in 0..<1200 { a[4095 - i] = 0.04; b[i] = 0.04 }
        XCTAssertTrue(classify(a, b))
        XCTAssertFalse(classify(silent, b))
        var click = silent
        for i in 500..<560 { click[i] = 0.4 }
        XCTAssertFalse(classify(silent, click))
        XCTAssertFalse(classify(silent, Array(repeating: 0.008, count: 4096)))
        XCTAssertFalse(classify(Array(repeating: 0.08, count: 4096), b))
    }
}
