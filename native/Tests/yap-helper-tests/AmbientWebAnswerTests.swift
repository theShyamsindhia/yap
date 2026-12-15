import SwiftUI
import XCTest
@testable import yap_helper

final class AmbientWebAnswerTests: XCTestCase {
    private let question = "how many moons does mars have"
    private let source = AmbientWebAnswer.Source(title: "Moons of Mars",
        passage: "The two moons of Mars are Phobos and Deimos. They are small.",
        url: URL(string: "https://en.wikipedia.org/wiki/Moons_of_Mars")!)

    func testClickOnlyConsentNeverUpgrades() throws {
        for json in ["{}", #"{"ambientWebSearch":true}"#, #"{"ambientWebAnswers":true}"#,
                     #"{"ambientWebSearch":true,"ambientWebAnswers":"true"}"#] {
            var config = try JSONDecoder().decode(Config.self, from: Data(json.utf8))
            XCTAssertFalse(config.ambientWebAnswers)
            config.ambientWebSearch = true
            config.ambientWebAnswers = true
            config = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(config))
            XCTAssertTrue(config.ambientWebAnswers)
            config.ambientWebSearch = false
            config.ambientWebSearch = true
            XCTAssertFalse(config.ambientWebAnswers)
        }
    }

    func testAutomaticUsesOnlyStablePublicQuestions() throws {
        func hit(_ text: String, _ engine: AmbientWebEngine? = .duckDuckGo) -> AmbientSearchHit? {
            var search = AmbientLiveSearch(webEngine: engine, localAnswers: true, webAnswers: true, lookup: { _ in nil })
            XCTAssertNil(search.feed(text, at: 1))
            return search.feed(text, at: 1.6)
        }
        let publicHit = try XCTUnwrap(hit("What's a lunar eclipse?"))
        XCTAssertFalse(publicHit.detail.isEmpty)
        XCTAssertEqual(publicHit.prompt, .init(text: "what is a lunar eclipse", engine: .duckDuckGo, askModel: true, automatic: true))
        XCTAssertEqual(hit(question, nil)?.prompt?.automatic, false)
        XCTAssertEqual(hit("Anyway, " + question)?.prompt?.automatic, true)
        for text in ["what is my password", "where is their office", "what is the weather today",
                     "where is alice’s meeting", "yesterday we discussed what is a lunar eclipse",
                     "remember what is photosynthesis", "what is the price of gold", "who is his doctor",
                     "what is the code", "look up binary search", "what is a secret", "what is foo@bar",
                     "how much is 123", "what is the phone number", "how to cook pasta", "what is the name"] {
            XCTAssertNotEqual(hit(text)?.prompt?.automatic, true, text)
        }
        let memory = AmbientSearchHit(title: "Saved", detail: "", source: "Ambient",
                                      bookmark: .init(session: "abc", time: 1, revision: []))
        let text = "what is the blue lantern festival"
        var saved = AmbientLiveSearch(passages: [.init(text, hit: memory)], webEngine: .brave,
                                      localAnswers: true, webAnswers: true)
        _ = saved.feed(text, at: 0)
        XCTAssertEqual(saved.feed(text, at: 1), memory)
    }

    func testBoundedSourcesAndRelevance() throws {
        typealias Provider = AmbientWebAnswer.Provider
        for provider in Provider.allCases {
            let url = try XCTUnwrap(provider.url(question))
            XCTAssertEqual(url.scheme, "https")
            XCTAssertEqual(url.host, provider == .wikipedia ? "en.wikipedia.org" : "api.duckduckgo.com")
            XCTAssertTrue(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.value == question }) == true)
            XCTAssertNil(provider.url(String(repeating: "a", count: 121)))
            XCTAssertTrue(provider.parse(Data(repeating: 32, count: 131073)).isEmpty)
            XCTAssertTrue(provider.parse(Data("not JSON".utf8)).isEmpty)
        }
        func instant(_ link: String) throws -> [AmbientWebAnswer.Source] {
            Provider.duckDuckGo.parse(try JSONSerialization.data(withJSONObject: [
                "Heading": source.title, "AbstractText": source.passage, "AbstractURL": link]))
        }
        XCTAssertEqual(try instant(source.url.absoluteString), [source])
        for url in ["https://unrelated.test/wiki/Page", "https://en.wikipedia.org@other.test/wiki/Page",
                    "https://en.wikipedia.org/w/index.php", "file:///Users/example"] {
            XCTAssertTrue(try instant(url).isEmpty)
        }
        let pages = Provider.wikipedia.parse(Data(#"{"query":{"pages":[{"pageid":2,"index":2,"title":"Mars","extract":"A novel set on the planet Mars."},{"pageid":1,"index":1,"title":"Moons of Mars","extract":"The two moons of Mars are Phobos and Deimos."}]}}"#.utf8))
        XCTAssertEqual(pages.map(\.title), ["Moons of Mars", "Mars"])
        XCTAssertEqual(AmbientWebAnswer.relevant([source] + pages, to: question), [source])
        XCTAssertTrue(AmbientWebAnswer.relevant(pages, to: "how many moons does saturn have").isEmpty)
    }

    func testGeneratedClaimsMustMatchOneSource() {
        func validate(_ answer: String, _ passage: String? = nil) -> String? {
            let record = AmbientWebAnswer.Source(title: source.title, passage: passage ?? source.passage, url: source.url)
            return AmbientWebAnswer.validated(answer, question: question, sources: [record])?.summary
        }
        XCTAssertEqual(validate("[1] Mars has two moons."), "Mars has two moons.")
        for raw in ["UNKNOWN", "[1] UNKNOWN.", "[2] Mars has two moons.", "[1] Mars has 12 moons.",
                    "[1] Mars has no moons.", "[1] Mars has two small moons.", "Mars has two moons.",
                    "[1] Mars has two moons. https://example.com."] {
            XCTAssertNil(validate(raw), raw)
        }
        XCTAssertNil(validate("[1] Mars has two moons.", "Mars does not have two moons."))
        XCTAssertNil(validate("[1] Mars has two moons.", "Mars might have two moons."))
        XCTAssertNil(validate("[1] Mars is 10 degrees.", "Mars is −10 degrees."))
        XCTAssertNil(validate("[1] They are small."))
    }

    @MainActor
    func testSearchFirstAndNoUngroundedFallback() async throws {
        for local in [true, false] {
            let answer = AmbientLocalAnswer()
            let done = expectation(description: "No result")
            let prompt = AmbientSearchPrompt(text: question, engine: .google, askModel: local, automatic: true)
            answer.request(prompt, allowed: { true }, generate: { _ in XCTFail(); return nil }, web: { text, summarize in
                XCTAssertEqual(text, prompt.text)
                XCTAssertEqual(summarize, local)
                return nil
            }, refresh: { done.fulfill() })
            XCTAssertEqual(answer.state, .searching)
            await fulfillment(of: [done], timeout: 3)
            XCTAssertEqual(answer.state, .unavailable)
        }
    }

    @MainActor
    func testRevocationCancelsPendingAndDiscardsLateAnswers() async throws {
        let prompt = AmbientSearchPrompt(text: question, engine: .duckDuckGo, askModel: true, automatic: true)
        let answer = AmbientLocalAnswer()
        answer.request(prompt, allowed: { false }, web: { _, _ in XCTFail(); return nil }, refresh: { XCTFail() })
        try await Task.sleep(for: .milliseconds(450))
        let started = expectation(description: "Started")
        var finish: CheckedContinuation<AmbientWebAnswer?, Never>?
        answer.request(prompt, allowed: { true }, web: { _, _ in
            await withCheckedContinuation { finish = $0; started.fulfill() }
        }, refresh: { XCTFail() })
        await fulfillment(of: [started], timeout: 3)
        answer.cancel()
        finish?.resume(returning: .init(source: source, summary: nil))
        await Task.yield()
        XCTAssertEqual(answer.state, .idle)
    }

    @MainActor
    func testWebCardLayout() throws {
        let hit = AmbientSearchHit(title: question, detail: "", source: "Web search",
            prompt: .init(text: question, engine: .duckDuckGo, askModel: true, automatic: true))
        for state in [AmbientLocalAnswer.State.searching, .unavailable, .web(.init(source: source, summary: nil)),
                      .web(.init(source: source, summary: "Mars has two moons."))] {
            for expanded in [false, true] {
                let view = AmbientSearchCard(hit: hit, expanded: expanded, toggle: {}, close: {}, open: {}, answer: state)
                let image = try XCTUnwrap(ImageRenderer(content: view).cgImage)
                XCTAssertEqual(image.width, 348)
                XCTAssertTrue((65...420).contains(image.height))
            }
        }
    }

    func testPublicWebAndLocalSummary() async throws {
        guard ProcessInfo.processInfo.environment["YAP_TEST_WEB_ANSWERS"] == "1" else {
            throw XCTSkip("Opt-in public web and cached model test")
        }
        let result = await AmbientWebAnswer.search(question, summarize: true)
        await SpeechRewriter.shared.shutdown()
        let hit = try XCTUnwrap(result)
        print("web probe", hit.source.title, hit.summary ?? "(excerpt only)")
        XCTAssertTrue(hit.source.passage.contains("Phobos"))
        XCTAssertTrue(try XCTUnwrap(hit.summary).lowercased().contains("two"))
    }
}
