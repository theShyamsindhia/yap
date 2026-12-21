import Foundation

/// What is pushed in one tab's navigation stack, and how often the tab was asked for from
/// its top.
///
/// A tab that keeps its pushed pages to itself cannot be told to let go of them: a link to
/// the tab (`yap://meetings`, `yap://ambient`, the Live Activity's tap) brought it forward
/// with whatever meeting or day had been open there still on top. Kept on the app model,
/// the pages are replaced by the link that asks for the tab.
public struct YapTabNavigation<Route: Hashable>: Equatable {
    /// The pages pushed on the tab's first one, the page on screen last.
    public var path: [Route]
    /// Moves each time the tab is asked for from its top. The path is emptied here; what a
    /// tab's view keeps for itself over its first page (a dictation that was opened, a
    /// photo's sheet) it takes down when this moves.
    public private(set) var rootResetToken = 0

    public init(path: [Route] = []) {
        self.path = path
    }

    /// A link asks for the tab: on `route`, with nothing under it but the tab's first
    /// page, or from its top for `nil`. Whatever was pushed before is replaced either way.
    public mutating func show(_ route: Route? = nil) {
        let next = route.map { [$0] } ?? []
        if path != next {
            path = next
        }
        if route == nil {
            rootResetToken &+= 1
        }
    }
}

extension YapTabNavigation: Sendable where Route: Sendable {}
