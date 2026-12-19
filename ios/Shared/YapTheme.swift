import SwiftUI
import UIKit

/// Yap's warm editorial design system shared between the host iOS app and keyboard extension.
public enum YapTheme {
    /// Signature warm orange `#FF6B2C`.
    public static let accent = Color(red: 1.0, green: 0.420, blue: 0.173)
    public static let accentDeep = Color(red: 0.890, green: 0.322, blue: 0.090)
    public static let accentSoft = Color(red: 1.0, green: 0.420, blue: 0.173).opacity(0.14)

    public static let success = Color(red: 0.184, green: 0.686, blue: 0.443)
    public static let warning = Color(red: 0.941, green: 0.659, blue: 0.165)
    public static let danger = Color(red: 0.898, green: 0.255, blue: 0.239)

    public static let background = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.067, green: 0.063, blue: 0.059, alpha: 1.0) // #11100F
            : UIColor(red: 0.980, green: 0.973, blue: 0.961, alpha: 1.0) // #FAF8F5
    })

    public static let surface = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.110, green: 0.102, blue: 0.094, alpha: 1.0) // #1C1A18
            : UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)         // #FFFFFF
    })

    public static let surfaceElevated = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.153, green: 0.141, blue: 0.129, alpha: 1.0) // #272421
            : UIColor(red: 0.953, green: 0.937, blue: 0.914, alpha: 1.0) // #F3EFE9
    })

    public static let border = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.220, green: 0.200, blue: 0.180, alpha: 1.0)
            : UIColor(red: 0.902, green: 0.875, blue: 0.839, alpha: 1.0)
    })

    public static let textPrimary = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.965, green: 0.949, blue: 0.925, alpha: 1.0) // #F6F2EC
            : UIColor(red: 0.102, green: 0.090, blue: 0.082, alpha: 1.0) // #1A1715
    })

    public static let textSecondary = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.651, green: 0.620, blue: 0.584, alpha: 1.0) // #A69E95
            : UIColor(red: 0.427, green: 0.396, blue: 0.369, alpha: 1.0) // #6D655E
    })

    public static let accentGradient = LinearGradient(
        colors: [accent, accentDeep],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

/// Animated vertical audio bars used in the Dictate orb, Ambient banner, and Keyboard extension.
public struct YapWaveformView: View {
    public var level: Double
    public var isActive: Bool
    public var barCount: Int
    public var tint: Color
    public var maxBarHeight: CGFloat

    public init(
        level: Double,
        isActive: Bool,
        barCount: Int = 9,
        tint: Color = YapTheme.accent,
        maxBarHeight: CGFloat = 28
    ) {
        self.level = level
        self.isActive = isActive
        self.barCount = barCount
        self.tint = tint
        self.maxBarHeight = maxBarHeight
    }

    public var body: some View {
        TimelineView(.animation(minimumInterval: 0.08, paused: !isActive)) { timeline in
            let phase = timeline.date.timeIntervalSinceReferenceDate * 6.5
            HStack(alignment: .center, spacing: 3.5) {
                ForEach(0..<barCount, id: \.self) { index in
                    let center = Double(barCount - 1) / 2.0
                    let distance = abs(Double(index) - center) / max(1.0, center)
                    let envelope = max(0.28, 1.0 - distance * 0.65)
                    let wave = isActive
                        ? (0.35 + 0.65 * abs(sin(phase + Double(index) * 0.72)))
                        : 0.16
                    let dynamicLevel = isActive ? max(0.28, min(1.0, level * 1.15 + 0.25)) : 0.18
                    let height = max(4, maxBarHeight * CGFloat(envelope * wave * dynamicLevel))

                    Capsule()
                        .fill(tint.opacity(isActive ? 0.95 : 0.38))
                        .frame(width: 3.5, height: height)
                }
            }
            .frame(height: maxBarHeight)
        }
    }
}

public enum YapHaptics {
    public static func light() {
        let gen = UIImpactFeedbackGenerator(style: .light)
        gen.impactOccurred()
    }

    public static func medium() {
        let gen = UIImpactFeedbackGenerator(style: .medium)
        gen.impactOccurred()
    }

    public static func success() {
        let gen = UINotificationFeedbackGenerator()
        gen.notificationOccurred(.success)
    }
}
