import XCTest

@testable import yap_helper

final class FileTranscriptionTests: XCTestCase {
    func testConfiguredAndExtraHintsWithLearnedGuardsAndNoScreen() throws {
        var config = Config()
        config.vocabulary = ["Helium", "Supabase", "RE-727"]
        let rules = LearnedRules(entries: [
            LearnedEntry(heard: "supa base", intended: "Supabase", kind: .term, status: .active),
            LearnedEntry(heard: "cloud", intended: "Claude", kind: .termFromWord, status: .active)
        ])
        let profile = FileTranscription(
            config: config, arguments: [], extra: ["Figma", "helium"], loadLearned: { rules },
            loadSpeakers: { ["Priya"] }, loadPersonal: { ["Notion"] })
        let context = try XCTUnwrap(profile.vocabulary)
        XCTAssertTrue(context.visibleTerms.isEmpty)
        XCTAssertEqual(context.personalTerms, ["Notion"])
        XCTAssertTrue(context.terms.contains("RE-727"))
        XCTAssertFalse(profile.specs.contains { $0.text == "RE-727" })
        for term in ["Helium", "Supabase", "Figma", "Priya", "Notion"] {
            XCTAssertEqual(profile.specs.filter { $0.text.lowercased() == term.lowercased() }.count, 1)
        }
        XCTAssertEqual(profile.specs.first { $0.text == "Supabase" }?.aliases, ["supa base"])
        XCTAssertTrue(try XCTUnwrap(profile.specs.first { $0.text == "Claude" }).contextOnly)
        XCTAssertFalse(profile.learned.classBTriggers.isEmpty)
        XCTAssertNotNil(profile.names?.candidate(for: "Ilium"))
    }

    func testRawSkipsPersonalSourcesAndReplacementsButHonorsExplicitHints() {
        var config = Config()
        config.vocabulary = ["Supabase"]
        config.replacements = ["hello": "world"]
        for hints in [[], ["Figma"]] {
            let profile = FileTranscription(
                config: config, arguments: ["--raw"], extra: hints,
                loadLearned: { XCTFail(); return .empty }, loadSpeakers: { XCTFail(); return [] },
                loadPersonal: { XCTFail(); return [] })
            XCTAssertEqual(profile.specs.map(\.text), hints)
            XCTAssertEqual(profile.vocabulary == nil, hints.isEmpty)
            XCTAssertEqual(profile.replacements.apply(to: "hello"), "hello")
        }
    }

    func testNoLearnedAndNoPersonalSourcesWhenDisabled() {
        var config = Config()
        config.screenContext = false
        let profile = FileTranscription(
            config: config, arguments: ["--no-learned"], extra: ["Figma"],
            loadLearned: { XCTFail(); return .empty }, loadSpeakers: { XCTFail(); return [] },
            loadPersonal: { XCTFail(); return [] })
        XCTAssertEqual(profile.specs.map(\.text), ["Figma"])
        config.vocabulary = ["Helium"]
        let enabled = FileTranscription(
            config: config, arguments: ["--no-learned"], extra: [],
            loadLearned: { XCTFail(); return .empty }, loadSpeakers: { [] }, loadPersonal: { [] })
        XCTAssertTrue(enabled.specs.contains { $0.text == "Helium" })
    }

    func testReplacementsAreLiteralAndLongestFirst() {
        let rules = DictationReplacements(["my code": "$123", "code": "name", "": "ignored"])
        XCTAssertEqual(rules.apply(to: "MY CODE, code, codec."), "$123, name, codec.")
    }
}
