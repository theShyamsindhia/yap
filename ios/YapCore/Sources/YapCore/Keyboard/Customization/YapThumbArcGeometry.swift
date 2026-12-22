import CoreGraphics
import Foundation

public enum YapThumbHand: String, CaseIterable, Codable, Hashable, Sendable {
    case left
    case right
}

/// The arc one thumb draws across the deck, from a single sweep of it.
///
/// The middle of the circle is about where the thumb joins the hand, under the deck. `apply`
/// is left to the layout engine: it asks `lift(atX:width:)` how high the thumb is over each
/// key and moves the key up by as much, so a row of letters bends the way the thumb does.
public struct YapThumbArcGeometry: Codable, Equatable, Hashable, Sendable {
    public static let minimumSamples = 5
    public static let radiusRange = 60.0...1_200.0
    /// The most the ends of a row hang below its highest key, in points.
    public static let maximumSag: CGFloat = 16
    /// A sweep that strays further than this from its circle, as a share of the radius, was
    /// not a sweep.
    static let maximumError = 0.12
    /// A sweep turns at least this far, or it says nothing of where the circle is.
    static let minimumSpan = 0.15

    public let centerX: Double
    public let centerY: Double
    public let radius: Double
    /// The sweep's two ends in radians, `startAngle` the lesser: 0 is to the right and -π/2
    /// is straight up, as in a view.
    public let startAngle: Double
    public let endAngle: Double
    public let hand: YapThumbHand
    /// How far the sweep strayed from the circle on average, in points.
    public let fitError: Double

    public var center: CGPoint { CGPoint(x: centerX, y: centerY) }
    public var angularSpan: Double { endAngle - startAngle }

    init(
        centerX: Double, centerY: Double, radius: Double, startAngle: Double, endAngle: Double,
        hand: YapThumbHand, fitError: Double = 0
    ) {
        self.centerX = centerX
        self.centerY = centerY
        self.radius = radius
        self.startAngle = startAngle
        self.endAngle = endAngle
        self.hand = hand
        self.fitError = fitError
    }

    /// The circle that fits a sweep best, by least squares.
    ///
    /// - Parameters:
    ///   - samples: where the thumb was, in the keyboard view's points and in order.
    ///   - deckWidth: the keyboard's width. A pivot in its right half is a right hand.
    /// - Returns: `nil` for a sweep too short, too straight or too ragged to be one, and for
    ///   one that bends the wrong way: a thumb's circle is never over the keys.
    public init?(samples: [CGPoint], deckWidth: CGFloat) {
        guard samples.count >= Self.minimumSamples, deckWidth.isFinite, deckWidth > 0,
              samples.allSatisfy({ abs($0.x) < 100_000 && abs($0.y) < 100_000 }) else { return nil }
        let count = Double(samples.count)
        let meanX = samples.reduce(0) { $0 + Double($1.x) } / count
        let meanY = samples.reduce(0) { $0 + Double($1.y) } / count
        // Kåsa's fit about the middle of the samples: u² + v² is linear in the centre.
        var suu = 0.0, svv = 0.0, suv = 0.0, suz = 0.0, svz = 0.0, sz = 0.0
        for sample in samples {
            let u = Double(sample.x) - meanX, v = Double(sample.y) - meanY
            let z = u * u + v * v
            suu += u * u
            svv += v * v
            suv += u * v
            suz += u * z
            svz += v * z
            sz += z
        }
        let determinant = suu * svv - suv * suv
        // Samples in a line, or all in one place, have no circle.
        guard sz > 0, determinant > 1e-9 * sz * sz else { return nil }
        let u = (suz * svv - svz * suv) / (2 * determinant)
        let v = (svz * suu - suz * suv) / (2 * determinant)
        let radius = (u * u + v * v + sz / count).squareRoot()
        let centerX = u + meanX, centerY = v + meanY
        guard radius.isFinite, Self.radiusRange.contains(radius), centerY > meanY else { return nil }

        var squares = 0.0
        var angle = 0.0, least = 0.0, greatest = 0.0
        for (index, sample) in samples.enumerated() {
            let dx = Double(sample.x) - centerX, dy = Double(sample.y) - centerY
            let off = (dx * dx + dy * dy).squareRoot() - radius
            squares += off * off
            let raw = atan2(dy, dx)
            if index == 0 {
                angle = raw
                least = raw
                greatest = raw
            } else {
                // Carried on from the last one, so a sweep over ±π has no jump in it.
                var step = raw - angle
                while step > .pi { step -= 2 * .pi }
                while step < -.pi { step += 2 * .pi }
                angle += step
                least = min(least, angle)
                greatest = max(greatest, angle)
            }
        }
        let error = (squares / count).squareRoot()
        guard error <= radius * Self.maximumError, greatest - least >= Self.minimumSpan else { return nil }
        self.init(
            centerX: centerX, centerY: centerY, radius: radius, startAngle: least, endAngle: greatest,
            hand: centerX >= Double(deckWidth) / 2 ? .right : .left, fitError: error
        )
    }

    /// The point of the arc at `fraction` of the way through the sweep.
    public func point(at fraction: Double) -> CGPoint {
        let angle = startAngle + angularSpan * min(max(fraction, 0), 1)
        return CGPoint(x: centerX + radius * cos(angle), y: centerY + radius * sin(angle))
    }

    /// How high the thumb is over `x`: 1 at the top of its arc and 0 at the end of the deck
    /// it reaches least.
    public func lift(atX x: CGFloat, width: CGFloat) -> Double {
        let span = drop(width: width)
        guard span.total > 0 else { return 0 }
        return min(max((span.low - depth(at: Double(x), reach: span.reach)) / span.total, 0), 1)
    }

    /// How far the ends of a row hang below its highest key on a deck this wide.
    public func sag(width: CGFloat) -> CGFloat {
        min(CGFloat(drop(width: width).total), Self.maximumSag)
    }

    /// How far below the top of the circle it is at `x`.
    private func depth(at x: Double, reach: Double) -> Double {
        let dx = x - centerX
        return reach - max(reach * reach - dx * dx, 0).squareRoot()
    }

    /// The circle is made wide enough to pass over the whole deck, so that no key hangs off
    /// its side and the slope from one key to the next stays gentle.
    private func drop(width: CGFloat) -> (low: Double, total: Double, reach: Double) {
        let width = Double(width)
        guard width.isFinite, width > 0 else { return (0, 0, radius) }
        let furthest = max(abs(centerX), abs(width - centerX))
        let reach = max(radius, furthest * 1.2)
        let low = depth(at: centerX + furthest, reach: reach)
        let high = depth(at: min(max(centerX, 0), width), reach: reach)
        return (low, low - high, reach)
    }

    private enum CodingKeys: String, CodingKey {
        case centerX, centerY, radius, startAngle, endAngle, hand, fitError
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let radius = try c.decode(Double.self, forKey: .radius)
        self.init(
            centerX: try c.decode(Double.self, forKey: .centerX), centerY: try c.decode(Double.self, forKey: .centerY),
            radius: radius, startAngle: try c.decode(Double.self, forKey: .startAngle),
            endAngle: try c.decode(Double.self, forKey: .endAngle), hand: try c.decode(YapThumbHand.self, forKey: .hand),
            fitError: c.value(.fitError, or: 0)
        )
        guard Self.radiusRange.contains(radius), abs(centerX) < 100_000, abs(centerY) < 100_000 else {
            throw DecodingError.dataCorruptedError(forKey: .radius, in: c, debugDescription: "not a thumb's arc")
        }
    }
}
