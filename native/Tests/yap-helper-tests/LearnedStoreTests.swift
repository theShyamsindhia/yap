import XCTest

@testable import yap_helper

final class LearnedStoreTests: XCTestCase {
    private func correction(
        _ wrong: String, _ right: String, _ kind: LearnedKind, before: [String] = [], after: [String] = []
    ) -> LearnedCorrection {
        LearnedCorrection(wrong: wrong, right: right, kind: kind, before: before, after: after)
    }

    // MARK: - Promotion

    func testShortLearnedTermNeedsLocalContextAndStrongAudio() {
        var store = LearnedStore()
        store.record(correction("file", "fal", .termFromWord, before: ["ask"], after: ["api"]), bundleID: "editor")
        let rules = LearnedRules(entries: store.entries)
        let screen = ScreenVocabulary(texts: ["fal"], always: rules.alwaysTerms)
        let key = LearnedRules.acousticKey(heard: "file", intended: "fal")
        for text in ["What is the file name?", "Save a file.", "The file asks a question.", "File ask", "Use fal."] {
            let result = rules.apply(to: text, screen: screen, bundleID: "editor", acoustic: [key: 1.5])
            XCTAssertEqual(result.text, text)
            XCTAssertTrue(result.hints.isEmpty)
        }
        for scores: [String: Float] in [[:], [key: 0.286], [key: -1.5]] {
            let result = rules.apply(to: "Ask file.", screen: screen, bundleID: "editor", acoustic: scores)
            XCTAssertEqual(result.text, "Ask file.")
            XCTAssertTrue(result.hints.isEmpty)
        }
        XCTAssertEqual(rules.apply(to: "Ask file.", acoustic: [key: 1.5]).text, "Ask fal.")
        XCTAssertEqual(rules.apply(to: "The file API.", acoustic: [key: 1.5]).text, "The fal API.")
        XCTAssertEqual(rules.apply(to: "File API.", acoustic: [key: 1.5]).text, "Fal API.")
    }

    func testRepeatedWordScoresCannotLeakBetweenOccurrences() {
        var store = LearnedStore()
        store.record(correction("file", "fal", .termFromWord, before: ["ask"]))
        let rules = LearnedRules(entries: store.entries)
        let text = "Ask file and ask file."
        let first = LearnedRules.acousticKey(heard: "file", intended: "fal", occurrence: 0, count: 2)
        let second = LearnedRules.acousticKey(heard: "file", intended: "fal", occurrence: 1, count: 2)
        XCTAssertEqual(rules.apply(to: text, acoustic: [first: -2, second: 2]).text, "Ask file and ask fal.")
        XCTAssertEqual(rules.apply(to: text, acoustic: [first: 2, second: -2]).text, "Ask fal and ask file.")
        XCTAssertEqual(rules.apply(to: text, acoustic: ["file→fal": 2]).text, text)
        XCTAssertEqual(rules.apply(to: "Ask file.", acoustic: [first: 2]).text, "Ask file.")
    }

    func testClassAPromotesOnFirstSighting() {
        var store = LearnedStore()
        let ania = store.record(correction("Ania", "Anya", .term))
        XCTAssertEqual(ania?.promoted, true)
        XCTAssertEqual(ania?.entry.status, .active)
        XCTAssertEqual(ania?.entry.id, "ania→Anya")

        let supabase = store.record(correction("super base", "Supabase", .spelling))
        XCTAssertEqual(supabase?.promoted, true)
    }

    func testTermFromWordPromotesOnFirstSightingInContextOnly() {
        var store = LearnedStore()
        let first = store.record(correction("yes", "Yash", .termFromWord, before: ["call", "need"]))
        XCTAssertEqual(first?.entry.status, .active)
        XCTAssertEqual(first?.promoted, true)

        // Immediately applies in the learned neighbour context, never on everyday "yes".
        let rules = LearnedRules(entries: store.entries)
        XCTAssertEqual(rules.apply(to: "Need to call Yes.").text, "Need to call Yash.")
        XCTAssertEqual(rules.apply(to: "Yes, sounds good.").text, "Yes, sounds good.")

        // A single revert immediately demotes it back to pending.
        XCTAssertTrue(store.recordRevert(id: "yes→Yash"))
        XCTAssertEqual(store.entry(id: "yes→Yash")?.status, .pending)
    }

    func testConfusionNeedsSharedContextOrThreeSightings() {
        var shared = LearnedStore()
        shared.record(correction("broad", "prod", .confusion, before: ["deploy"], after: ["tonight"]))
        let matched = shared.record(correction("broad", "prod", .confusion, before: ["deploy"]))
        XCTAssertEqual(matched?.promoted, true)

        var disjoint = LearnedStore()
        disjoint.record(correction("broad", "prod", .confusion, before: ["deploy"]))
        let second = disjoint.record(correction("broad", "prod", .confusion, before: ["ship"]))
        XCTAssertEqual(second?.entry.status, .pending)
        let third = disjoint.record(correction("broad", "prod", .confusion, before: ["push"]))
        XCTAssertEqual(third?.promoted, true)
    }

    func testContextsAreARingBufferOfEight() {
        var store = LearnedStore()
        for index in 0..<12 {
            store.record(correction("Ania", "Anya", .term, before: ["w\(index)"]))
        }
        let entry = store.entry(id: "ania→Anya")!
        XCTAssertEqual(entry.count, 12)
        XCTAssertEqual(entry.contexts.count, 8)
        XCTAssertEqual(entry.contexts.last?.left, ["w11"])
    }

    // MARK: - Forgetting & demotion

    func testForgottenEntriesAreTombstonesThatNeverComeBack() {
        var store = LearnedStore()
        store.record(correction("Ania", "Anya", .term))
        store.forget(id: "ania→Anya")
        XCTAssertNil(store.record(correction("Ania", "Anya", .term)))
        XCTAssertEqual(store.entry(id: "ania→Anya")?.status, .muted)
        XCTAssertTrue(store.visibleEntries.isEmpty)
        XCTAssertTrue(LearnedRules(entries: store.entries).isEmpty)

        store.record(correction("broad", "prod", .confusion))
        store.forgetAll()
        XCTAssertTrue(store.entries.allSatisfy { $0.status == .muted })
    }

    func testOneRevertDemotesASingleSightingRule() {
        var store = LearnedStore()
        store.record(correction("Ania", "Anya", .term))
        XCTAssertTrue(store.recordRevert(id: "ania→Anya"))
        XCTAssertEqual(store.entry(id: "ania→Anya")?.status, .pending)
    }

    func testClassBDemotesWhenRevertsPileUp() {
        var store = LearnedStore()
        for word in ["deploy", "ship", "push", "merge", "release", "tag"] {
            store.record(correction("broad", "prod", .confusion, before: [word]))
        }
        XCTAssertEqual(store.entry(id: "broad→prod")?.status, .active)
        XCTAssertFalse(store.recordRevert(id: "broad→prod"))
        XCTAssertTrue(store.recordRevert(id: "broad→prod"))
        XCTAssertEqual(store.entry(id: "broad→prod")?.status, .pending)

        // "Always" overrides the wait, and clears the reverts that held it back.
        store.promote(id: "broad→prod")
        XCTAssertEqual(store.entry(id: "broad→prod")?.status, .active)
    }

    func testKeptWordsProtectEverydayUsage() {
        var store = LearnedStore()
        let codingContexts: [([String], [String])] = [
            (["ask"], ["review"]), (["tell"], ["refactor"]), (["ask"], ["fix"]), (["have"], ["write"]),
            (["ask"], ["explain"]),
        ]
        for (before, after) in codingContexts {
            store.record(correction("cloud", "Claude", .termFromWord, before: before, after: after))
        }
        XCTAssertEqual(store.entry(id: "cloud→Claude")?.count, 5)
        var rules = LearnedRules(entries: store.entries)
        XCTAssertEqual(rules.apply(to: "Upload it to the cloud tonight.").text, "Upload it to the cloud tonight.")
        XCTAssertEqual(rules.apply(to: "Ask cloud to review this.").text, "Ask Claude to review this.")

        // The heard word kept many times in everyday use suppresses weak / out-of-context swaps
        // (same-app or screen-only hints), while an exact learned neighbour context still applies.
        for _ in 0..<6 { store.recordKeep(id: "cloud→Claude") }
        rules = LearnedRules(entries: store.entries)
        let weakAppOnly = rules.apply(to: "Upload it to the cloud tonight.", bundleID: "com.t3tools.t3code")
        XCTAssertEqual(weakAppOnly.text, "Upload it to the cloud tonight.")
        XCTAssertTrue(weakAppOnly.hints.isEmpty)
        XCTAssertEqual(rules.apply(to: "Ask cloud to review this.").text, "Ask Claude to review this.")
    }

    // MARK: - Persistence

    func testMigratesV1Sightings() throws {
        let json = #"{"sightings": {"ania→Anya": 1, "broad→prod": 1, "cloud→Claude": 2, "five→six": 3}}"#
        let store = try JSONDecoder.learned.decode(LearnedStore.self, from: Data(json.utf8))
        XCTAssertEqual(store.version, 2)
        XCTAssertEqual(store.entry(id: "ania→Anya")?.status, .active)
        XCTAssertEqual(store.entry(id: "ania→Anya")?.kind, .term)
        XCTAssertEqual(store.entry(id: "broad→prod")?.kind, .confusion)
        XCTAssertEqual(store.entry(id: "broad→prod")?.status, .pending)
        XCTAssertEqual(store.entry(id: "cloud→Claude")?.kind, .termFromWord)
        XCTAssertEqual(store.entry(id: "cloud→Claude")?.status, .active)
        XCTAssertNil(store.entry(id: "five→six"))
    }

    func testSavesAtomicallyWithOwnerOnlyPermissions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("learned.json")
        var store = LearnedStore()
        store.record(
            correction("Ania", "Anya", .term, before: ["tell"]), bundleID: "com.tinyspeck.slackmacgap",
            now: Date(timeIntervalSince1970: 1_800_000_000))

        let persistence = LearnedPersistence(url: url, delay: 0.01)
        persistence.schedule(store)
        persistence.flush()
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let loaded = LearnedStore.load(from: url)
        XCTAssertEqual(loaded, store)
        XCTAssertEqual(loaded.entries.first?.contexts.first?.bundleID, "com.tinyspeck.slackmacgap")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".tmp") }
        XCTAssertTrue(leftovers.isEmpty)
    }

    func testPrunesStalePendingAndCapsEntries() {
        let old = Date(timeIntervalSinceNow: -61 * 24 * 60 * 60)
        var store = LearnedStore()
        store.record(correction("broad", "prod", .confusion), now: old)
        store.record(correction("Ania", "Anya", .term), now: old)
        store.prune()
        XCTAssertNil(store.entry(id: "broad→prod"))
        XCTAssertNotNil(store.entry(id: "ania→Anya"))

        var big = LearnedStore()
        for index in 0..<(LearnedStore.maxEntries + 20) {
            big.record(correction("heard\(index)", "Term\(index)", .term))
        }
        XCTAssertEqual(big.entries.count, LearnedStore.maxEntries)
    }

    // MARK: - Rules

    func testClassARulesKeepCasePossessivesAndSkipURLs() {
        var store = LearnedStore()
        store.record(correction("Ania", "Anya", .term))
        store.record(correction("super base", "Supabase", .spelling))
        store.record(correction("clawd", "claude", .term))
        let rules = LearnedRules(entries: store.entries)

        XCTAssertEqual(rules.apply(to: "Tell Ania's team.").text, "Tell Anya's team.")
        XCTAssertEqual(rules.apply(to: "ania said hi").text, "Anya said hi")
        XCTAssertEqual(rules.apply(to: "Push the super base migration.").text, "Push the Supabase migration.")
        XCTAssertEqual(rules.apply(to: "Clawd wrote it.").text, "Claude wrote it.")
        XCTAssertEqual(rules.apply(to: "See https://ania.dev/docs now").text, "See https://ania.dev/docs now")
        XCTAssertEqual(rules.apply(to: "Mail ania@example.com today").text, "Mail ania@example.com today")
        XCTAssertEqual(rules.apply(to: "Ask Ania-bot").text, "Ask Ania-bot")

        let outcome = rules.apply(to: "Ania and Ania")
        XCTAssertEqual(outcome.text, "Anya and Anya")
        XCTAssertEqual(outcome.appliedRuleIDs, ["ania→Anya", "ania→Anya"])
    }

    func testClassBRulesNeedContext() {
        var store = LearnedStore()
        store.record(correction("broad", "prod", .confusion, before: ["deploy"], after: ["tonight"]))
        store.record(correction("broad", "prod", .confusion, before: ["deploy"]), bundleID: "com.t3tools.t3code")
        let rules = LearnedRules(entries: store.entries)

        let fixed = rules.apply(to: "Deploy it to broad now.")
        XCTAssertEqual(fixed.text, "Deploy it to prod now.")
        XCTAssertEqual(fixed.appliedRuleIDs, ["broad→prod"])

        let untouched = rules.apply(to: "We have a broad range of options.")
        XCTAssertEqual(untouched.text, "We have a broad range of options.")
        XCTAssertEqual(untouched.observed.map(\.id), ["broad→prod"])
        XCTAssertTrue(untouched.hints.isEmpty)

        // Weak evidence alone (same app) is a hint for the polish model, never an edit.
        let hinted = rules.apply(to: "We have a broad range of options.", bundleID: "com.t3tools.t3code")
        XCTAssertEqual(hinted.text, "We have a broad range of options.")
        XCTAssertEqual(hinted.hints, [LearnedHint(heard: "broad", intended: "prod")])

        // Actually on screen plus acoustic support is enough; static `always` vocabulary alone is not "on screen".
        let acoustic = [LearnedRules.acousticKey(heard: "broad", intended: "prod"): Float(1.5)]
        let staticOnly = ScreenVocabulary(texts: [], always: ["prod"])
        XCTAssertEqual(
            rules.apply(to: "Ship the broad build.", screen: staticOnly, acoustic: acoustic).text,
            "Ship the broad build.")
        let onScreen = ScreenVocabulary(texts: ["Deploying prod build now"], always: [])
        XCTAssertEqual(
            rules.apply(to: "Ship the broad build.", screen: onScreen, acoustic: acoustic).text,
            "Ship the prod build.")
    }

    func testStopWordRulesNeedBothNeighbours() {
        var store = LearnedStore()
        let fix = EditDiff.extractCorrections(original: "Open round or picker.", edited: "Open round org picker.")
        XCTAssertEqual(fix.count, 1)
        store.record(fix[0], userVocabulary: ["org"])
        let rules = LearnedRules(entries: store.entries)
        XCTAssertEqual(rules.apply(to: "Fix the round or picker.").text, "Fix the round org picker.")
        XCTAssertEqual(rules.apply(to: "Tea or coffee, round two.").text, "Tea or coffee, round two.")
    }

    func testPendingClassBIsWatchedButNeverApplied() {
        var store = LearnedStore()
        store.record(correction("broad", "prod", .confusion, before: ["deploy"]))
        let confusionRules = LearnedRules(entries: store.entries)
        let confusionOutcome = confusionRules.apply(to: "Deploy to broad tonight.")
        XCTAssertEqual(confusionOutcome.text, "Deploy to broad tonight.")
        XCTAssertEqual(confusionOutcome.observed.map(\.id), ["broad→prod"])
        XCTAssertTrue(confusionRules.classBTriggers.isEmpty)

        // Demoted (pending) `.termFromWord` is watched without applying, while keeping the canonical
        // unusual term (with NO alias) so non-everyday mishearings like "Yersh" → "yash" still snap.
        var reverted = LearnedStore()
        reverted.record(correction("cloud", "Claude", .termFromWord, before: ["ask"]))
        reverted.recordRevert(id: "cloud→Claude")
        let rules = LearnedRules(entries: reverted.entries)
        let outcome = rules.apply(to: "Ask cloud about it.")
        XCTAssertEqual(outcome.text, "Ask cloud about it.")
        XCTAssertEqual(outcome.observed.map(\.id), ["cloud→Claude"])
        XCTAssertEqual(rules.alwaysTerms, ["Claude"])
        XCTAssertEqual(rules.vocabSpecs, [VocabTermSpec(text: "Claude", aliases: [], minSimilarity: 0.5)])
        XCTAssertTrue(rules.classBTriggers.isEmpty)
        XCTAssertTrue(Vocabulary.looksLikeMishearing("Yersh", of: "yash"))
        XCTAssertEqual(Vocabulary.nearMisses(in: "Have to call Yersh.", terms: ["yash"]), ["yash"])
    }

    func testPromoteAlwaysClearsKeptCount() {
        var store = LearnedStore()
        store.record(correction("yes", "yash", .termFromWord, before: ["call"]))
        for _ in 0..<5 { store.recordKeep(id: "yes→yash") }
        XCTAssertEqual(store.entry(id: "yes→yash")?.kept, 5)
        store.promote(id: "yes→yash")
        XCTAssertEqual(store.entry(id: "yes→yash")?.status, .active)
        XCTAssertEqual(store.entry(id: "yes→yash")?.kept, 0)
    }

    func testCommonWordKeepsDoNotBlockExactNeighbourContext() {
        var store = LearnedStore()
        store.record(correction("yes", "yash", .termFromWord, before: ["call", "anya"]))
        store.record(correction("yes", "yash", .termFromWord, before: ["call"]))
        // User legitimately uses "yes" many times in unrelated sentences.
        for _ in 0..<15 { store.recordKeep(id: "yes→yash") }
        let rules = LearnedRules(entries: store.entries)

        // Everyday "yes" out of context stays untouched.
        XCTAssertEqual(rules.apply(to: "Yes, that sounds great.").text, "Yes, that sounds great.")
        // Exact learned neighbour context ("call", "anya") still applies.
        XCTAssertEqual(rules.apply(to: "Make Anya call yes.").text, "Make Anya call yash.")
    }

    func testDictationTextAppliesLearnedRules() {
        var store = LearnedStore()
        store.record(correction("Ania", "Anya", .term))
        let rules = LearnedRules(entries: store.entries)
        XCTAssertEqual(
            Dictation.text(from: "Ask Ania about the deploy.", format: false, screen: nil, learned: rules),
            "Ask Anya about the deploy.")
        let processed = Dictation.process(from: "Ask Ania about it.", format: false, screen: nil, learned: rules)
        XCTAssertEqual(processed.learned.appliedRuleIDs, ["ania→Anya"])
    }

    func testFiveHundredRulesApplyInUnderATenthOfAMillisecond() {
        var entries: [LearnedEntry] = []
        let now = Date()
        for index in 0..<400 {
            entries.append(
                LearnedEntry(heard: "heardterm\(index)", intended: "Term\(index)", kind: .term, status: .active, count: 1))
        }
        for index in 0..<100 {
            entries.append(
                LearnedEntry(
                    heard: "word\(index)", intended: "prod\(index)", kind: .confusion, status: .active, count: 3,
                    contexts: [.init(left: ["deploy"], right: ["tonight"], bundleID: nil, date: now)]))
        }
        entries.append(LearnedEntry(heard: "Ania", intended: "Anya", kind: .term, status: .active, count: 1))
        let rules = LearnedRules(entries: entries)
        let text = "Hey Ania, can you deploy word7 tonight and then check that the migration we wrote last week "
            + "still works with the new schema, because heardterm12 said the staging build was flaky again?"
        XCTAssertTrue(rules.apply(to: text).text.contains("Anya"))

        for _ in 0..<50 { _ = rules.apply(to: text) }
        let iterations = 1_000
        let started = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations { _ = rules.apply(to: text) }
        let perCallMs = (CFAbsoluteTimeGetCurrent() - started) * 1000 / Double(iterations)
        XCTAssertLessThan(perCallMs, 0.1, String(format: "%.4f ms per call", perCallMs))
    }
}

extension LearnedStoreTests {
    func testEditRekeysRuleAndPreservesPossessiveAfterReload() throws {
        var store = LearnedStore()
        let old = try XCTUnwrap(store.record(correction("Ania's", "anyas", .term)))
        try store.edit(id: old.entry.id, heard: " Ania's ", intended: " Anya's ")
        XCTAssertNil(store.entry(id: old.entry.id))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        store.save(to: file)
        let loaded = LearnedStore.load(from: file)
        XCTAssertEqual(loaded.visibleEntries.map(\.id), ["ania's→Anya's"])
        let rules = LearnedRules(entries: loaded.entries)
        XCTAssertEqual(rules.apply(to: "Find Ania’s notes.").text, "Find Anya's notes.")
        XCTAssertEqual(rules.exactAliases["ania's"], "Anya's")
        XCTAssertFalse(rules.alwaysTerms.contains("anyas"))
    }

    func testEditKeepsContextAndPendingState() throws {
        var store = LearnedStore()
        let old = try XCTUnwrap(store.record(correction("yes", "yash", .termFromWord, before: ["call"])))
        try store.edit(id: old.entry.id, heard: "yes", intended: "Yash")
        let updated = try XCTUnwrap(store.entry(id: "yes→Yash"))
        XCTAssertEqual(updated.contexts, old.entry.contexts)
        XCTAssertEqual(updated.count, old.entry.count)
        let rules = LearnedRules(entries: store.entries)
        XCTAssertEqual(rules.apply(to: "Call yes").text, "Call Yash")
        XCTAssertEqual(rules.apply(to: "Yes, of course").text, "Yes, of course")
        XCTAssertNil(rules.exactAliases["yes"])
        try store.edit(id: updated.id, heard: "Yesh", intended: "Yash")
        XCTAssertTrue(try XCTUnwrap(store.entry(id: "yesh→Yash")).kind.isContextual)
        store.record(correction("broad", "prod", .confusion, before: ["deploy"]))
        try store.edit(id: "broad→prod", heard: "broad", intended: "PROD")
        XCTAssertEqual(store.entry(id: "broad→PROD")?.status, .pending)
    }

    func testEditChangesHeardPhraseAndProtectsEverydayWords() throws {
        var store = LearnedStore()
        store.record(correction("Clawd", "Claude", .term, before: ["ask"]))
        try store.edit(id: "clawd→Claude", heard: "cloud", intended: "Claude")
        let rules = LearnedRules(entries: store.entries)
        XCTAssertEqual(rules.apply(to: "Ask cloud").text, "Ask Claude")
        XCTAssertEqual(rules.apply(to: "A cloud passed.").text, "A cloud passed.")
        XCTAssertEqual(rules.apply(to: "Ask Clawd").text, "Ask Clawd")
        XCTAssertTrue(rules.exactAliases.isEmpty)
    }

    func testInvalidAndStaleEditsDoNotMutateStore() throws {
        var store = LearnedStore()
        store.record(correction("Ania", "Anya", .term))
        store.record(correction("Clawd", "Claude", .term))
        let before = store
        for input in [("", "Anya"), ("Ania", "  "), ("A", "A"), ("clawd", "Other"),
                      ("two\nlines", "name"), ("Ania", "one\ntwo")] {
            XCTAssertThrowsError(try store.edit(id: "ania→Anya", heard: input.0, intended: input.1))
            XCTAssertEqual(store, before)
        }
        store.forget(id: "clawd→Claude")
        XCTAssertThrowsError(try store.edit(id: "clawd→Claude", heard: "Clawd", intended: "Claud"))
        try store.edit(id: "ania→Anya", heard: "Clawd", intended: "Claude")
        XCTAssertEqual(store.entries.map(\.id), ["clawd→Claude"])
        XCTAssertEqual(store.activeCount, 1)
    }
}

// MARK: - Global rules never rewrite ordinary words (dictation history audit)

extension LearnedStoreTests {
    /// The rule found live in `learned.json`: an everyday word stored as a Class A term.
    private func poisonedFileRule(kind: LearnedKind = .term, userPromoted: Bool = false) -> LearnedEntry {
        LearnedEntry(
            heard: "file", intended: "fal", kind: kind, status: .active, count: 1, kept: 0, applied: 6,
            contexts: [
                LearnedEntry.Context(left: ["ask"], right: ["api"], bundleID: "com.t3tools.t3code", date: Date())
            ],
            userPromoted: userPromoted)
    }

    func testPersistedEverydayWordRuleNoLongerRewritesEveryDictation() {
        // Whichever kind the stored rule carries.
        for kind in LearnedKind.allCases {
            let rules = LearnedRules(entries: [poisonedFileRule(kind: kind)])
            for said in ["What is the file name?", "take a file key", "Save the file.", "File it under notes."] {
                let outcome = rules.apply(to: said)
                XCTAssertEqual(outcome.text, said, "\(kind.rawValue): \(said)")
                XCTAssertTrue(outcome.applied.isEmpty, said)
            }
            // The exact alias would hand "file" to the decoder as a spelling of "fal".
            XCTAssertNil(rules.exactAliases["file"])
            XCTAssertFalse(rules.vocabSpecs.contains { $0.aliases.contains("file") })
            // Its strongest screen and app evidence is still not enough without the audio.
            let screen = ScreenVocabulary(texts: ["fal API key"], always: rules.alwaysTerms)
            XCTAssertEqual(
                rules.apply(to: "What is the file name?", screen: screen, bundleID: "com.t3tools.t3code").text,
                "What is the file name?")
        }
    }

    func testLoadingHealsAPersistedEverydayWordRule() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("learned.json")
        LearnedStore(entries: [
            poisonedFileRule(),
            LearnedEntry(heard: "Ania", intended: "Anya", kind: .term, status: .active, count: 2, applied: 9),
        ]).save(to: url)

        let loaded = LearnedStore.load(from: url)
        let healed = try XCTUnwrap(loaded.entry(id: "file→fal"))
        XCTAssertEqual(healed.kind, .termFromWord)
        XCTAssertTrue(healed.kind.isContextual)
        // Nothing learned about it is thrown away: it still applies where the audio and context agree.
        XCTAssertEqual(healed.applied, 6)
        XCTAssertEqual(healed.contexts.count, 1)
        XCTAssertEqual(loaded.entry(id: "ania→Anya")?.kind, .term)

        let rules = LearnedRules(entries: loaded.entries)
        XCTAssertEqual(rules.apply(to: "What is the file name?").text, "What is the file name?")
        XCTAssertEqual(rules.apply(to: "take a file key").text, "take a file key")
        let key = LearnedRules.acousticKey(heard: "file", intended: "fal")
        XCTAssertEqual(rules.apply(to: "Ask file.", acoustic: [key: 1.5]).text, "Ask fal.")
        // Loading leaves the file alone and heals every time; once saved, there is nothing left to heal.
        XCTAssertEqual(LearnedStore.load(from: url), loaded)
        loaded.save(to: url)
        let onDisk = try JSONDecoder.learned.decode(LearnedStore.self, from: Data(contentsOf: url))
        XCTAssertEqual(onDisk.entry(id: "file→fal")?.kind, .termFromWord)
        var again = LearnedStore.load(from: url)
        XCTAssertEqual(again, loaded)
        XCTAssertEqual(again.demoteRulesThatHijackOrdinaryWords(), 0)
    }

    func testEverydayHeardWordsNeverBecomeAGlobalRule() {
        // However the correction was classified when it was made (an older build, another device).
        for heard in ["file", "time", "know", "line", "code", "name", "text", "call", "send", "work", "list",
                      "view", "mode", "data", "test", "play", "stop", "open", "save"] {
            var store = LearnedStore()
            let recorded = store.record(correction(heard, "zqx", .term))
            XCTAssertEqual(recorded?.entry.kind.isContextual, true, heard)
            let rules = LearnedRules(entries: store.entries)
            let said = "Please \(heard) it again."
            XCTAssertEqual(rules.apply(to: said).text, said, heard)
            XCTAssertTrue(rules.exactAliases.isEmpty, heard)
        }
        // A phrase of everyday words is as ordinary as one of them.
        let phrase = LearnedEntry(heard: "this out", intended: "UUID", kind: .term, status: .active, count: 1)
        XCTAssertEqual(
            LearnedRules(entries: [phrase]).apply(to: "Let's plan this out.").text, "Let's plan this out.")
        // Sentence glue is never a global rule, even where the letters are the term's own.
        var glue = LearnedStore()
        glue.record(correction("to do", "TODO", .spelling, before: ["add"], after: ["comment"]))
        XCTAssertEqual(glue.entries[0].kind, .termFromWord)
        let glueRules = LearnedRules(entries: glue.entries)
        XCTAssertEqual(glueRules.apply(to: "I need to do this today.").text, "I need to do this today.")
        XCTAssertEqual(glueRules.apply(to: "Add a to do comment here.").text, "Add a TODO comment here.")
    }

    func testGenuineGlobalRulesAndPinnedRulesAreLeftAlone() {
        // `kept` only ever counts context-only rules, so it is 0 for every Class A rule however often
        // the rule was right. Many uses with no keeps is what a healthy spelling fix looks like.
        let entries = [
            LearnedEntry(heard: "Ania", intended: "Anya", kind: .term, status: .active, count: 1, kept: 0, applied: 40),
            LearnedEntry(
                heard: "super base", intended: "Supabase", kind: .spelling, status: .active, count: 1, kept: 0,
                applied: 12),
            LearnedEntry(heard: "github", intended: "GitHub", kind: .spelling, status: .active, count: 1, applied: 7),
        ]
        var store = LearnedStore(entries: entries)
        XCTAssertEqual(store.demoteRulesThatHijackOrdinaryWords(), 0)
        XCTAssertEqual(store.entries, entries)
        let rules = LearnedRules(entries: entries)
        XCTAssertEqual(
            rules.apply(to: "Ask Ania to move super base to github.").text, "Ask Anya to move Supabase to GitHub.")

        // "Always" is the user's explicit word for it: never demoted, on load or at apply.
        let pinned = poisonedFileRule(userPromoted: true)
        var pinnedStore = LearnedStore(entries: [pinned])
        XCTAssertEqual(pinnedStore.demoteRulesThatHijackOrdinaryWords(), 0)
        XCTAssertEqual(pinnedStore.entries, [pinned])
        XCTAssertEqual(LearnedRules(entries: [pinned]).apply(to: "What is the file name?").text, "What is the fal name?")
        // Forgotten entries stay forgotten.
        var muted = poisonedFileRule()
        muted.status = .muted
        var mutedStore = LearnedStore(entries: [muted])
        XCTAssertEqual(mutedStore.demoteRulesThatHijackOrdinaryWords(), 0)
    }

    func testADemotedConfusionWaitsForItsSightings() {
        // Two everyday words that are not even sound-alikes: as a contextual rule it needs the sightings
        // a confusion needs, so it stops applying until it has them.
        var store = LearnedStore(entries: [
            LearnedEntry(heard: "file", intended: "pile", kind: .term, status: .active, count: 1, applied: 4)
        ])
        XCTAssertEqual(store.demoteRulesThatHijackOrdinaryWords(), 1)
        XCTAssertEqual(store.entries[0].kind, .confusion)
        XCTAssertEqual(store.entries[0].status, .pending)
        XCTAssertEqual(LearnedRules(entries: store.entries).apply(to: "Open the file.").text, "Open the file.")
    }
}
