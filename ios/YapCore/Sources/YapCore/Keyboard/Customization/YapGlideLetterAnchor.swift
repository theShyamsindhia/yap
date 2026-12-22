import CoreGraphics
import Foundation

/// Where a gliding finger answers to one letter of the word it spelled: a trail can bloom a
/// node there.
public struct YapGlideLetterAnchor: Equatable, Sendable {
    /// Lowercase. A doubled letter is one anchor: the finger passed its key once.
    public var letter: Character
    /// The middle of the letter's keycap.
    public var keyCenter: CGPoint
    /// The place on the finger's own path.
    public var pathPoint: CGPoint
    /// How far along the path that is, 0 to 1.
    public var progress: Double

    /// The anchors of `word` along `path`, first letter to last.
    ///
    /// The first is where the finger came down and the last where it lifted. The others are
    /// spread between in order, each as near its key as the order allows, so a key passed
    /// twice is matched at the right pass.
    static func anchors(
        of word: String, along path: [CGPoint], geometry: YapGlideKeyboardGeometry
    ) -> [YapGlideLetterAnchor] {
        guard let keys = YapGlideLexicon.keyPath(of: word)?.map(Int.init), keys.count > 1, path.count > 1 else { return [] }
        // Enough points to be exact to a fraction of a key, and few enough to be free.
        let points = thinned(path, limit: max(96, keys.count))
        guard points.count >= keys.count else { return [] }

        var travelled = [0.0]
        for index in 1..<points.count {
            let dx = Double(points[index].x - points[index - 1].x), dy = Double(points[index].y - points[index - 1].y)
            travelled.append(travelled[index - 1] + (dx * dx + dy * dy).squareRoot())
        }
        let total = travelled[points.count - 1]
        guard total.isFinite, total > 0 else { return [] }

        func miss(_ key: Int, _ point: Int) -> Double {
            let center = geometry.centers[keys[key]]
            let dx = Double(points[point].x - center.x), dy = Double(points[point].y - center.y)
            return dx * dx + dy * dy
        }
        // The cheapest way to have placed the keys so far with the last of them at or before
        // each point, and where that one is.
        let width = points.count
        var cost = [Double](repeating: .infinity, count: width)
        cost[0] = miss(0, 0)
        var places = [[Int]]()
        for key in 1..<keys.count {
            var next = [Double](repeating: .infinity, count: width)
            var from = [Int](repeating: 0, count: width)
            var best = Double.infinity, bestAt = 0
            for point in 1..<width {
                if cost[point - 1] < best {
                    best = cost[point - 1]
                    bestAt = point - 1
                }
                next[point] = best + miss(key, point)
                from[point] = bestAt
            }
            cost = next
            places.append(from)
        }
        var found = [Int](repeating: 0, count: keys.count)
        found[keys.count - 1] = width - 1
        for key in stride(from: keys.count - 1, to: 0, by: -1) {
            found[key - 1] = places[key - 1][found[key]]
        }
        return keys.enumerated().map { index, key in
            YapGlideLetterAnchor(
                letter: Character(UnicodeScalar(UInt8(key) + 97)), keyCenter: geometry.centers[key],
                pathPoint: points[found[index]], progress: travelled[found[index]] / total
            )
        }
    }

    private static func thinned(_ path: [CGPoint], limit: Int) -> [CGPoint] {
        guard path.count > limit else { return path }
        let step = Double(path.count - 1) / Double(limit - 1)
        return (0..<limit).map { path[min(Int((Double($0) * step).rounded()), path.count - 1)] }
    }
}

extension YapLetterKeyMap {
    /// The letters where a laid-out deck has them. `nil` unless it is the letters layer with
    /// all 26 on it.
    public init?(snapshot: YapKeyLayoutSnapshot) {
        guard let geometry = YapGlideKeyboardGeometry(snapshot: snapshot) else { return nil }
        self.init(geometry: geometry)
    }

    public init?(geometry: YapGlideKeyboardGeometry) {
        guard geometry.keyPitch > 0, geometry.rowPitch > 0 else { return nil }
        self.init(centers: geometry.centers.map {
            (x: Double($0.x / geometry.keyPitch), y: Double($0.y / geometry.rowPitch))
        })
    }
}
