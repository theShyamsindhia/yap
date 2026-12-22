import SwiftUI
import XCTest

@testable import yap_helper

/// Short labels and counts stay on one line however little room they are given, and the Ambient
/// header never squeezes what is in it. Both broke at the app's own default window size.
@MainActor
final class OneLineLayoutTests: XCTestCase {
    private func size<V: View>(_ view: V, width: CGFloat) -> CGSize {
        NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 1000))
    }

    private func assertOneLine<V: View>(_ view: V, _ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let natural = size(view, width: 1000)
        XCTAssertGreaterThan(natural.width, 0, name, file: file, line: line)
        let squeezed = size(view, width: 6)
        XCTAssertEqual(squeezed.height, natural.height, accuracy: 0.5, "\(name) wrapped", file: file, line: line)
        XCTAssertEqual(squeezed.width, natural.width, accuracy: 0.5, "\(name) was cut short", file: file, line: line)
    }

    /// The Vocabulary count drew `19` as a `1` over a `9`.
    func testSidebarCountsStayOnOneLineBesideTheLongestTitle() {
        let width = SettingsSidebarRow.columnWidth - 16  // 8 pt on each side
        for category in AppStore.SettingsCategory.allCases {
            for selected in [false, true] {
                func row(_ count: Int?) -> CGSize {
                    size(SettingsSidebarRow(
                        category: category, selected: selected, badgeCount: count, showAttentionDot: false) {}, width: width)
                }
                let plain = row(nil)
                for count in [1, 19, 120, 999, 12_345] {
                    let counted = row(count)
                    XCTAssertEqual(counted.height, plain.height, accuracy: 1, "\(category) \(count) made its row taller")
                    if count <= 999 {
                        XCTAssertLessThanOrEqual(counted.width, width + 0.5, "\(category) \(count) runs out of the sidebar")
                    }
                }
            }
        }
    }

    func testShortControlsAreNeverSqueezed() {
        assertOneLine(AmbientFilterToggle(title: "All", count: nil, selected: true) {}, "All")
        assertOneLine(AmbientFilterToggle(title: "Saved", count: 0, selected: false) {}, "Saved 0")
        assertOneLine(AmbientFilterToggle(title: "Saved", count: 128, selected: true) {}, "Saved 128")
        assertOneLine(Button("Resume") {}.buttonStyle(MatteButtonStyle()), "Matte button")
        assertOneLine(Button("Online Call") {}.buttonStyle(ChipButtonStyle(selected: true)), "Chip")
        assertOneLine(Button("Save 2m") {}.buttonStyle(TimelineActionStyle()), "Timeline action")
    }

    // MARK: Ambient header

    private typealias Header = AmbientHeaderLayout

    /// Sizes close to the real ones: the least each part can do with, and all it would like.
    private static func measure(
        date: CGFloat, chip: Bool
    ) -> (Header.Part, CGFloat?) -> CGSize {
        { part, width in
            func flexible(_ least: CGFloat, _ most: CGFloat, _ height: CGFloat) -> CGSize {
                CGSize(width: (width ?? .infinity) >= most ? most : least, height: height)
            }
            switch part {
            case .date: return CGSize(width: date, height: 44)
            case .stats: return CGSize(width: 212, height: 13)
            case .status: return flexible(118, 196, 20)
            case .filter: return CGSize(width: 86, height: 17)
            case .actions: return flexible(142, 226, 20)
            case .chip: return chip ? CGSize(width: 134, height: 17) : .zero
            }
        }
    }

    func testAmbientHeaderFitsEveryPaneWithoutOverlap() {
        // 356 pt is a 400 pt pane beside a full deck; a wider window goes up to 1280.
        for width in stride(from: CGFloat(340), through: 1240, by: 4) {
            for date in [CGFloat(116), 190] {
                for chip in [false, true] {
                    let measure = Self.measure(date: date, chip: chip)
                    let header = Header.arrange(width: width, gap: 10, sideTop: 13, dateSpacing: 4, measure: measure)
                    let shown = header.placements.filter { $0.frame.width > 0 }
                    for item in shown {
                        let label = "\(item.part) at \(width), date \(date), chip \(chip)"
                        XCTAssertGreaterThanOrEqual(item.frame.minX, -0.5, label)
                        XCTAssertLessThanOrEqual(item.frame.maxX, width + 0.5, label)
                        XCTAssertLessThanOrEqual(item.frame.maxY, header.height + 0.5, label)
                        XCTAssertGreaterThanOrEqual(item.frame.width, measure(item.part, 0).width - 0.5, "\(label) squeezed")
                        for other in shown where other.part != item.part {
                            XCTAssertFalse(
                                item.frame.insetBy(dx: 0.5, dy: 0.5).intersects(other.frame.insetBy(dx: 0.5, dy: 0.5)),
                                "\(label) runs into \(other.part)")
                        }
                    }
                }
            }
        }
    }

    func testAmbientHeaderKeepsItsDateInTheMiddleOfAWidePane() throws {
        let measure = Self.measure(date: 190, chip: true)
        let wide = Header.arrange(width: 900, gap: 10, sideTop: 13, dateSpacing: 4, measure: measure)
        XCTAssertTrue(wide.isWide)
        XCTAssertEqual(try XCTUnwrap(wide.placements.first { $0.part == .date }).frame.midX, 450, accuracy: 0.5)
        XCTAssertFalse(Header.arrange(width: 356, gap: 10, sideTop: 13, dateSpacing: 4, measure: measure).isWide)
    }
}
