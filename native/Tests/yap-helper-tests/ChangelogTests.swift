import XCTest
@testable import yap_helper

final class ChangelogTests: XCTestCase {
    func testVersionHeadingsAndSearch() {
        let releases = ChangelogEntry.parse("""
        # Changelog

        ## Unreleased
        - Draft

        ## 2.0.0 · Dec 12, 2026
        - Improved Ambient playback.
          - Short turns work too.

        ## 1.0.0
        First release.
        """)
        XCTAssertEqual(releases.map(\.version), ["2.0.0", "1.0.0"])
        XCTAssertEqual(releases.first?.date, "Dec 12, 2026")
        XCTAssertNil(releases.last?.date)
        XCTAssertEqual(releases.filter { $0.matches("ambient") }.map(\.version), ["2.0.0"])
        XCTAssertEqual(releases.filter { $0.matches("v1.0") }.map(\.version), ["1.0.0"])
        XCTAssertEqual(releases.first?.lines.count, 2)
        XCTAssertTrue(ChangelogEntry.parse("").isEmpty)
    }

    func testShippedChangelogIsNewestFirstAndIncludesPackageVersion() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let notes = try String(contentsOf: root.appendingPathComponent("CHANGELOG.md"), encoding: .utf8)
        let entries = ChangelogEntry.parse(notes)
        let package = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("package.json"))) as? [String: Any]
        XCTAssertEqual(entries.first?.version, try XCTUnwrap(package?["version"] as? String))
        let versions = entries.compactMap { SemVer($0.version) }
        XCTAssertEqual(versions.count, entries.count)
        XCTAssertTrue(zip(versions, versions.dropFirst()).allSatisfy { $0 > $1 })
        XCTAssertEqual(entries.last?.version, "0.1.0")
    }
}
