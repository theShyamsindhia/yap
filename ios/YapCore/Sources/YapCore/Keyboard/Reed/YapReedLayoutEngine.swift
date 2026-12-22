import CoreGraphics
import Foundation

/// Which of Yap's looks Reed is drawn in.
public enum YapReedVisualStyle: String, CaseIterable, Sendable {
    case systemGlass
    case glassBlank
    case phantom
    case teComposer
    case monolith
    case alabaster

    /// The glass themes have a look of their own here, and so does Blank, which is Glass Blank.
    /// Under any other theme Reed is a piece of the hardware chosen in Appearance.
    public init(theme: YapKeyboardThemeID, deck: YapHardwareDeckStyle = .default) {
        switch theme {
        case .systemGlass: self = .systemGlass
        case .glassBlank, .blank: self = .glassBlank
        case .phantomGlass: self = .phantom
        default:
            switch deck {
            case .monolith: self = .monolith
            case .teComposer: self = .teComposer
            case .alabaster: self = .alabaster
            }
        }
    }

    /// Drawn on the system's keyboard glass, with nothing of Yap's behind it.
    public var isGlass: Bool {
        switch self {
        case .systemGlass, .glassBlank, .phantom: return true
        case .teComposer, .monolith, .alabaster: return false
        }
    }

    public var showsLetters: Bool { self != .glassBlank && self != .phantom }
    /// Hairlines between the three rows. Phantom has nothing on it at all.
    public var showsTierLines: Bool { self != .phantom }
}

/// One key of the numbers strip.
public struct YapReedSymbolKey: Equatable, Sendable {
    public var output: String
    public var frame: CGRect
}

/// Every frame of the Reed keyboard, in the keyboard view's points. The frames of the bar do
/// not overlap, and neither do those of the strip.
public struct YapReedLayout: Equatable, Sendable {
    public var size: CGSize
    public var barFrame: CGRect
    /// The Exact lamp, at the left end of the bar.
    public var lampFrame: CGRect
    /// Room for three words, in the order they are offered.
    public var candidateFrames: [CGRect]
    public var deleteFrame: CGRect
    public var stripFrame: CGRect
    /// The rows of the strip, from the top.
    public var tierFrames: [CGRect]
    /// Where each letter is drawn, `a` to `z`.
    public var letterFrames: [CGRect]
    public var symbolKeys: [YapReedSymbolKey]
    public var geometry: YapReedGeometry

    public var stripTouchFrame: CGRect { geometry.touchFrame }

    /// The number or mark at `point`. Whatever is nearest: there is no word to guess from.
    public func symbol(at point: CGPoint) -> YapReedSymbolKey? {
        symbolKeys.min {
            YapKeyLayoutSnapshot.distanceSquared(from: point, to: $0.frame)
                < YapKeyLayoutSnapshot.distanceSquared(from: point, to: $1.frame)
        }
    }
}

/// Lays out the Reed keyboard. A pure function of the full deck it folds up.
public enum YapReedLayoutEngine {
    static let lampWidth: CGFloat = 44
    static let deleteWidth: CGFloat = 44
    static let ribbonInset: CGFloat = 4
    static let numbers = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
    static let marks = [".", ",", "?", "!", "'", "\"", "-", ":", "@", "$"]

    public static func preferredHeight(isLandscape: Bool) -> CGFloat {
        YapReedMetrics.resolve(isLandscape: isLandscape).totalHeight
    }

    /// `nil` for a deck that is not showing its letters.
    public static func layout(_ snapshot: YapKeyLayoutSnapshot, metrics: YapReedMetrics? = nil) -> YapReedLayout? {
        guard let geometry = YapReedGeometry(snapshot: snapshot, metrics: metrics) else { return nil }
        let metrics = geometry.metrics
        // The keys already keep clear of the notch in landscape. What the bar holds does too.
        let request = snapshot.request
        let left = snapshot.isLandscape ? max(request.safeAreaLeft, 0) : 0
        let right = geometry.width - (snapshot.isLandscape ? max(request.safeAreaRight, 0) : 0)

        let lamp = CGRect(x: left, y: 0, width: lampWidth, height: metrics.barHeight)
        let delete = CGRect(x: right - deleteWidth, y: 0, width: deleteWidth, height: metrics.barHeight)
        let slot = (delete.minX - lamp.maxX) / 3
        let candidates = (0..<3).map {
            CGRect(x: lamp.maxX + CGFloat($0) * slot, y: 0, width: slot, height: metrics.barHeight)
        }

        var tiers: [CGRect] = []
        var top = metrics.stripTop
        for height in metrics.tierHeights {
            tiers.append(CGRect(x: 0, y: top, width: geometry.width, height: height))
            top += height
        }
        let letters = geometry.centers.indices.map { index -> CGRect in
            let tier = tiers[geometry.tiers[index]]
            return CGRect(
                x: geometry.centers[index].x - geometry.keyPitch / 2, y: tier.minY,
                width: geometry.keyPitch, height: tier.height
            )
        }

        let strip = geometry.stripFrame
        let cell = CGSize(width: (right - left) / 10, height: strip.height / 2)
        let symbols = [numbers, marks].enumerated().flatMap { row, outputs in
            outputs.enumerated().map { column, output in
                YapReedSymbolKey(output: output, frame: CGRect(
                    x: left + CGFloat(column) * cell.width, y: strip.minY + CGFloat(row) * cell.height,
                    width: cell.width, height: cell.height
                ))
            }
        }
        return YapReedLayout(
            size: CGSize(width: geometry.width, height: metrics.totalHeight),
            barFrame: CGRect(x: 0, y: 0, width: geometry.width, height: metrics.barHeight),
            lampFrame: lamp, candidateFrames: candidates, deleteFrame: delete,
            stripFrame: strip, tierFrames: tiers, letterFrames: letters, symbolKeys: symbols, geometry: geometry
        )
    }

    /// The cells of the Loupe's ribbon, across the bar: one for each letter, all as wide, and
    /// centred over the finger as far as the sides allow.
    public static func loupeRibbon(_ loupe: YapReedLoupe, in layout: YapReedLayout) -> [CGRect] {
        guard !loupe.letters.isEmpty else { return [] }
        let count = CGFloat(loupe.letters.count)
        let low = layout.lampFrame.minX + ribbonInset, high = layout.deleteFrame.maxX - ribbonInset
        let width = min(44, (high - low) / count)
        let middle = loupe.origin.x - (CGFloat(loupe.selectedIndex) + 0.5) * width
        let start = max(low, min(middle, high - count * width))
        return loupe.letters.indices.map {
            CGRect(x: start + CGFloat($0) * width, y: layout.barFrame.minY, width: width, height: layout.barFrame.height)
        }
    }
}
