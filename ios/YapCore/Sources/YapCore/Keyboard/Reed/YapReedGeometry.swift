import CoreGraphics
import Foundation

// Reed: the whole letter deck folded into one strip a thumb's width tall. The three rows keep
// the x of every key and give up nearly all of their height, so a tap says well which column it
// was meant for and only roughly which row. `YapReedDecoder` settles the rest.

/// How tall each part of the Reed keyboard is, in points.
public struct YapReedMetrics: Equatable, Sendable {
    /// The strip over the letters: candidates, the Exact lamp, the Loupe.
    public var barHeight: CGFloat
    /// The height of each row of letters in the strip, the top row first. A single height is
    /// `ReedFlat`: every letter on one line, told apart by x alone.
    public var tierHeights: [CGFloat]
    public var topPadding: CGFloat
    public var bottomPadding: CGFloat

    public init(barHeight: CGFloat, tierHeights: [CGFloat], topPadding: CGFloat = 4, bottomPadding: CGFloat = 4) {
        let heights = tierHeights.filter { $0.isFinite && $0 > 0 }
        self.barHeight = barHeight
        self.tierHeights = heights.isEmpty ? [60] : heights
        self.topPadding = topPadding
        self.bottomPadding = bottomPadding
    }

    /// 40 + 4 + 3 × 20 + 4 = 108 pt.
    public static let portrait = YapReedMetrics(barHeight: 40, tierHeights: [20, 20, 20])
    /// 32 + 4 + 3 × 16 + 4 = 88 pt.
    public static let landscape = YapReedMetrics(barHeight: 32, tierHeights: [16, 16, 16])
    /// `ReedFlat`: the same strip with no rows in it.
    public static let flat = YapReedMetrics(barHeight: 40, tierHeights: [60])

    public static func resolve(isLandscape: Bool) -> YapReedMetrics { isLandscape ? landscape : portrait }

    public var stripHeight: CGFloat { tierHeights.reduce(0, +) }
    public var stripTop: CGFloat { barHeight + topPadding }
    public var totalHeight: CGFloat { stripTop + stripHeight + bottomPadding }
    public var isFlat: Bool { tierHeights.count == 1 }
}

/// Where the 26 letters are on the Reed strip, in the keyboard view's points: the bar starts at
/// `y = 0` and the strip sits under it.
public struct YapReedGeometry: Equatable, Sendable {
    /// Every distance is measured in key widths, but a thumb does not grow with the deck: past
    /// this many points, the unit stays where it is. It matters in landscape.
    public static let maximumUnit: CGFloat = 40
    /// Two letters this close in x stand on one stop.
    static let stopTolerance: CGFloat = 0.75

    public let metrics: YapReedMetrics
    public let width: CGFloat
    /// The middle of each letter, `a` to `z`.
    public let centers: [CGPoint]
    /// The row of the strip each letter is in, from the top.
    public let tiers: [Int]
    /// From the middle of one letter to the middle of the next in its row.
    public let keyPitch: CGFloat
    /// The different x the letters stand at, left to right: 19 on QWERTY.
    public let stops: [CGFloat]

    /// What drift and spread are measured in.
    public var unit: CGFloat { min(keyPitch, Self.maximumUnit) }
    public var isFlat: Bool { metrics.isFlat }

    /// The strip under the letter deck of `snapshot`: each letter at the x of its own keycap,
    /// to the pixel. The letters may be arranged in any way, as long as `a` to `z` are all
    /// there. `nil` for a deck without them.
    ///
    /// - Parameter metrics: `nil` for the ones that go with the deck's orientation.
    public init?(snapshot: YapKeyLayoutSnapshot, metrics: YapReedMetrics? = nil) {
        guard snapshot.layer == .letters, !snapshot.isCollapsed else { return nil }
        var found: [Character: CGPoint] = [:]
        for index in snapshot.letterKeyIndices {
            let key = snapshot.keys[index]
            guard let letter = key.output?.first else { continue }
            found[letter] = CGPoint(x: key.visualFrame.midX, y: key.visualFrame.midY)
        }
        self.init(
            letterCenters: found, width: snapshot.size.width,
            metrics: metrics ?? .resolve(isLandscape: snapshot.isLandscape)
        )
    }

    /// The strip under any deck, from where its letters are. Letters at one height are a row,
    /// and the rows become the strip's tiers from the top down. Letters beyond `a` to `z` are
    /// left out; `nil` if one of those is missing.
    public init?(letterCenters: [Character: CGPoint], width: CGFloat, metrics: YapReedMetrics = .portrait) {
        var full = [CGPoint](repeating: .zero, count: 26)
        for index in 0..<26 {
            let letter = Character(UnicodeScalar(UInt8(97 + index)))
            guard let center = letterCenters[letter], center.x.isFinite, center.y.isFinite else { return nil }
            full[index] = center
        }

        // The nearest pair in any row is one key apart.
        var pitch = CGFloat.infinity
        var rowTops: [CGFloat] = []
        for center in full.sorted(by: { $0.y < $1.y }) where rowTops.last.map({ center.y - $0 > 1 }) ?? true {
            rowTops.append(center.y)
        }
        let rowOf = full.map { center in rowTops.lastIndex { $0 <= center.y } ?? 0 }
        for row in rowTops.indices {
            let xs = full.indices.filter { rowOf[$0] == row }.map { full[$0].x }.sorted()
            for (left, right) in zip(xs, xs.dropFirst()) { pitch = min(pitch, right - left) }
        }
        guard pitch.isFinite, pitch > 1 else { return nil }

        let tierCount = metrics.tierHeights.count
        var tierMiddles: [CGFloat] = []
        var top = metrics.stripTop
        for height in metrics.tierHeights {
            tierMiddles.append(top + height / 2)
            top += height
        }
        // More rows than tiers share the last one.
        let tiers = rowOf.map { min($0, tierCount - 1) }
        self.metrics = metrics
        self.width = width
        self.tiers = tiers
        centers = full.indices.map { CGPoint(x: full[$0].x, y: tierMiddles[tiers[$0]]) }
        keyPitch = pitch
        var stops: [CGFloat] = []
        for x in full.map(\.x).sorted() where stops.last.map({ x - $0 > Self.stopTolerance }) ?? true {
            stops.append(x)
        }
        self.stops = stops
    }

    // MARK: Areas

    public var stripFrame: CGRect {
        CGRect(x: 0, y: metrics.stripTop, width: width, height: metrics.stripHeight)
    }

    /// Where a touch belongs to the strip: everything under the bar.
    public var touchFrame: CGRect {
        CGRect(x: 0, y: metrics.barHeight, width: width, height: metrics.totalHeight - metrics.barHeight)
    }

    public func center(of letter: Character) -> CGPoint? {
        YapEnglishLetterModel.index(of: letter).map { centers[$0] }
    }

    // MARK: Reading a touch

    /// The letters nearest `point`, nearest first: what the Loupe offers to pin.
    ///
    /// Both directions are measured in tiers and key widths of their own, so that a thumb on
    /// `s` is offered `z` before `f`.
    public func nearestKeys(at point: CGPoint, limit: Int = 7) -> [Character] {
        guard limit > 0, point.x.isFinite, point.y.isFinite else { return [] }
        let tier = metrics.stripHeight / CGFloat(metrics.tierHeights.count)
        let ranked = centers.indices.map { index -> (index: Int, distance: CGFloat) in
            let dx = (point.x - centers[index].x) / keyPitch
            let dy = isFlat ? 0 : (point.y - centers[index].y) / tier
            return (index, dx * dx + 0.8 * dy * dy)
        }
        return ranked
            .sorted { $0.distance != $1.distance ? $0.distance < $1.distance : $0.index < $1.index }
            .prefix(limit)
            .map { Character(UnicodeScalar(UInt8(97 + $0.index))) }
    }

    /// How likely a thumb aimed at `letter` lands at `point`, as a natural logarithm. Zero is a
    /// thumb of ordinary spread dead on its key; only differences mean anything.
    public func logLikelihood(of letter: Character, at point: CGPoint, model: YapReedTouchModel = .neutral) -> Double {
        guard let index = YapEnglishLetterModel.index(of: letter) else { return -.infinity }
        return -Double(costs(at: point, model: model)[index])
    }

    /// The same for all 26, negated: what each letter would cost at `point`.
    func costs(at point: CGPoint, model: YapReedTouchModel) -> [Float] {
        let table = model.current
        let x = Double(point.x), y = Double(point.y)
        let scale = 1 / Double(unit)
        return centers.indices.map { index in
            let spread = table.spread(at: index)
            let dx = ((x - Double(centers[index].x)) * scale - Double(table.dx[index])) / spread.sigmaX
            var cost = 0.5 * dx * dx + log(spread.sigmaX / YapReedTouchTable.defaultSigmaX)
            if !isFlat {
                let dy = ((y - Double(centers[index].y)) * scale - Double(table.dy[index])) / spread.sigmaY
                cost += 0.5 * dy * dy + log(spread.sigmaY / YapReedTouchTable.defaultSigmaY)
            }
            return Float(cost)
        }
    }
}
