import UIKit
import YapCore

/// Which process the keyboard's code is running in.
public enum YapKeyboardHost {
    /// True in `YapKeyboard.appex`, false in the Yap app's sandbox. An extension has a
    /// fraction of an app's memory, so a few things are done more cheaply there.
    public static let isAppExtension: Bool = Bundle.main.bundleURL.pathExtension == "appex"
}

/// The one accent on the keys: Yap's orange `#FF6B2C`, and only for what is live. A Mic
/// key that is listening is filled with it; nothing else on the deck ever is.
public enum YapKeyboardVoiceAccent {
    public static let fill = UIColor(red: 1.0, green: 0.420, blue: 0.173, alpha: 1)
    public static let pressedFill = UIColor(red: 0.90, green: 0.36, blue: 0.13, alpha: 1)
    /// The glyph on the accent.
    public static let glyph = UIColor.white
}


/// The accessibility settings the key deck draws differently for. A plain value so a
/// palette can be resolved for any combination, not only the one the device is in.
public struct YapKeyboardAccessibility: Equatable, Sendable {
    public var reduceTransparency: Bool
    public var increaseContrast: Bool
    public var boldText: Bool
    public var reduceMotion: Bool

    public init(
        reduceTransparency: Bool = false,
        increaseContrast: Bool = false,
        boldText: Bool = false,
        reduceMotion: Bool = false
    ) {
        self.reduceTransparency = reduceTransparency
        self.increaseContrast = increaseContrast
        self.boldText = boldText
        self.reduceMotion = reduceMotion
    }

    /// What the device is set to right now.
    @MainActor
    public static var current: YapKeyboardAccessibility {
        YapKeyboardAccessibility(
            reduceTransparency: UIAccessibility.isReduceTransparencyEnabled,
            increaseContrast: UIAccessibility.isDarkerSystemColorsEnabled,
            boldText: UIAccessibility.isBoldTextEnabled,
            reduceMotion: UIAccessibility.isReduceMotionEnabled
        )
    }
}

/// Every color and radius the UIKit key deck and its callouts draw with.
///
/// Light or dark comes from the field first: `keyboardAppearance` of `.dark` or `.light`
/// wins over the app's color scheme, which only decides for `.default`. On iOS 26 and later
/// the system keyboard draws every key in one flat fill with no drop shadow; earlier
/// systems use lighter character keys, darker function keys and a 1 px bottom shadow.
public struct YapKeyboardSurfacePalette: Equatable {
    /// The radius of a keycap on iOS 26 and later.
    ///
    /// Measured against the system keyboard on an iPhone 16 Pro on iOS 27, the two
    /// keyboards photographed one after the other: with 7 pt here the system's corner was
    /// the rounder at every row of pixels through the curve, by about a quarter, which
    /// puts it at 8 to 8.5 pt. Keycaps are drawn with a continuous corner curve.
    public static let glassEraKeycapCornerRadius: CGFloat = 8.5

    /// What the keyboard's root is filled with in the extension: nothing the eye or a
    /// screenshot can see, and not nothing.
    ///
    /// A keyboard extension is not sent a touch that lands where it has drawn nothing at
    /// all. With a clear root, a tap in the gap between two keycaps, or between two rows,
    /// never reached the keyboard: the key was not typed, and no code of Yap's ran to
    /// know it. An alpha of one part in a thousand is under half a step of an 8-bit
    /// channel, so it changes no pixel, and it is enough for the touch to be delivered.
    public static let touchCatchingClear = UIColor(white: 0, alpha: 0.001)

    /// The keys over the system's keyboard glass, as the system keyboard fills its own.
    ///
    /// On an iPhone 16 Pro on iOS 27 in Dark Mode the glass sheet under the keys reads
    /// `RGB(32, 32, 32)` and a system keycap on it `RGB(68, 68, 68)`: white at 16%
    /// (`32 + 0.16 × 223 = 67.7`). Yap's keys, at 24%, read 86 there and stood out as
    /// brighter and more solid than the system's. In Light Mode the keys are white let
    /// through a little, so the glass still tints them.
    public enum GlassKeyFill {
        public static let dark = UIColor(white: 1, alpha: 0.16)
        public static let darkPressed = UIColor(white: 1, alpha: 0.30)
        public static let light = UIColor(white: 1, alpha: 0.78)
        public static let lightPressed = UIColor(white: 0.76, alpha: 0.72)
    }

    public var isDark: Bool
    /// iOS 26 or later: one flat fill, corners that read as 8.5 pt, no key shadow.
    public var isGlassEra: Bool
    public var accessibility: YapKeyboardAccessibility

    /// What the in-app sandbox paints behind the keys. The extension paints nothing, so
    /// the system's keyboard material shows through.
    public var sandboxBackdrop: UIColor

    public var keyFill: UIColor
    public var keyPressedFill: UIColor
    public var functionFill: UIColor
    public var functionPressedFill: UIColor
    /// Shift while it is on, and Caps Lock: a white keycap with a dark glyph in both modes.
    public var activeModifierFill: UIColor
    public var activeModifierGlyph: UIColor
    /// Return when it is Go, Search, Send and the like.
    public var actionFill: UIColor
    public var actionPressedFill: UIColor
    public var actionLabel: UIColor

    public var label: UIColor
    public var secondaryLabel: UIColor
    /// A hairline around every keycap, for Increase Contrast. Nil otherwise.
    public var keyStroke: UIColor?
    /// Opacity of the 1 px shadow under a keycap. Zero on iOS 26 and later.
    public var keyShadowOpacity: Float
    public var cornerRadius: CGFloat

    /// Callout bubble and alternate row: the solid fill, the tint laid over glass, the
    /// hairline round them and how dark their shadow is.
    public var plateFill: UIColor
    public var plateGlassTint: UIColor
    public var plateStroke: UIColor
    public var plateShadowOpacity: Float
    /// Whether the bubble and the row sit on the system glass material.
    public var usesGlassPlates: Bool
    public var selectionFill: UIColor
    public var selectionLabel: UIColor

    public var fontWeight: UIFont.Weight

    private static func gray(_ value: CGFloat, alpha: CGFloat = 1) -> UIColor {
        UIColor(red: value / 255, green: value / 255, blue: value / 255, alpha: alpha)
    }

    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, alpha: CGFloat = 1) -> UIColor {
        UIColor(red: r / 255, green: g / 255, blue: b / 255, alpha: alpha)
    }

    /// Whether this system draws the flat iOS 26 keyboard.
    public static var runsGlassEra: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }

    /// - Parameters:
    ///   - appearance: the field's `keyboardAppearance`.
    ///   - fallbackIsDark: the app's own color scheme, used only for `.default`.
    ///   - overSystemBackdrop: true in the extension, where the keys sit on the system's
    ///     keyboard material; false in the sandbox, which paints `sandboxBackdrop`.
    public static func resolve(
        appearance: YapKeyboardAppearanceMode,
        fallbackIsDark: Bool,
        overSystemBackdrop: Bool,
        accessibility: YapKeyboardAccessibility,
        isGlassEra: Bool = YapKeyboardSurfacePalette.runsGlassEra
    ) -> YapKeyboardSurfacePalette {
        let dark = appearance.isDark(fallbackIsDark: fallbackIsDark)
        // Translucent fills only make sense over the system material, and not when the
        // user has asked for less transparency or more contrast.
        let translucent = overSystemBackdrop && !accessibility.reduceTransparency && !accessibility.increaseContrast
        let systemBlue = UIColor.systemBlue.resolvedColor(
            with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        )
        let stroke: UIColor? = accessibility.increaseContrast
            ? (dark ? UIColor(white: 1, alpha: 0.45) : UIColor(white: 0, alpha: 0.4))
            : nil

        if isGlassEra {
            let fill: UIColor
            let pressed: UIColor
            if translucent {
                // Over the system's glass: let through as much as the system's own keys
                // are, pressed ones included, so nothing on the deck is a solid slab.
                fill = dark ? GlassKeyFill.dark : GlassKeyFill.light
                pressed = dark ? GlassKeyFill.darkPressed : GlassKeyFill.lightPressed
            } else {
                // The sandbox, Reduce Transparency and Increase Contrast: solid fills.
                fill = dark ? gray(0x44) : .white
                pressed = dark ? gray(0x62) : rgb(0xCD, 0xCF, 0xD6)
            }
            return YapKeyboardSurfacePalette(
                isDark: dark,
                isGlassEra: true,
                accessibility: accessibility,
                sandboxBackdrop: dark ? gray(0x20) : rgb(0xE2, 0xE3, 0xE8),
                keyFill: fill,
                keyPressedFill: pressed,
                functionFill: fill,
                functionPressedFill: pressed,
                activeModifierFill: .white,
                activeModifierGlyph: gray(0x1C),
                actionFill: systemBlue,
                actionPressedFill: systemBlue.withAlphaComponent(0.72),
                actionLabel: .white,
                label: dark ? .white : .black,
                secondaryLabel: dark ? UIColor(white: 1, alpha: 0.6) : UIColor(white: 0, alpha: 0.62),
                keyStroke: stroke,
                keyShadowOpacity: 0,
                cornerRadius: glassEraKeycapCornerRadius,
                plateFill: dark ? gray(0x6B) : .white,
                plateGlassTint: dark ? UIColor(white: 1, alpha: 0.16) : UIColor(white: 1, alpha: 0.62),
                plateStroke: dark ? UIColor(white: 1, alpha: 0.16) : UIColor(white: 0, alpha: 0.07),
                plateShadowOpacity: dark ? 0.5 : 0.22,
                usesGlassPlates: translucent,
                selectionFill: systemBlue,
                selectionLabel: .white,
                fontWeight: accessibility.boldText ? .semibold : .regular
            )
        }

        return YapKeyboardSurfacePalette(
            isDark: dark,
            isGlassEra: false,
            accessibility: accessibility,
            sandboxBackdrop: dark ? rgb(0x1C, 0x1C, 0x1E) : rgb(0xD1, 0xD3, 0xD9),
            keyFill: dark ? rgb(0x5A, 0x5A, 0x5E) : .white,
            keyPressedFill: dark ? rgb(0x3A, 0x3A, 0x3C) : rgb(0xAE, 0xB3, 0xBE),
            functionFill: dark ? rgb(0x3A, 0x3A, 0x3C) : rgb(0xAE, 0xB3, 0xBE),
            functionPressedFill: dark ? rgb(0x5A, 0x5A, 0x5E) : .white,
            activeModifierFill: .white,
            activeModifierGlyph: gray(0x1C),
            actionFill: systemBlue,
            actionPressedFill: systemBlue.withAlphaComponent(0.72),
            actionLabel: .white,
            label: dark ? .white : .black,
            secondaryLabel: dark ? UIColor(white: 1, alpha: 0.6) : UIColor(white: 0, alpha: 0.6),
            keyStroke: stroke,
            keyShadowOpacity: 0.28,
            cornerRadius: 5,
            plateFill: dark ? rgb(0x6B, 0x6B, 0x6F) : .white,
            plateGlassTint: .clear,
            plateStroke: dark ? UIColor(white: 1, alpha: 0.12) : UIColor(white: 0, alpha: 0.1),
            plateShadowOpacity: dark ? 0.5 : 0.25,
            usesGlassPlates: false,
            selectionFill: systemBlue,
            selectionLabel: .white,
            fontWeight: accessibility.boldText ? .semibold : .regular
        )
    }
}

// MARK: - QuickType bar

/// The colors of the three QuickType slots, as the system keyboard draws them on iOS 27.
///
/// The candidate that Space or punctuation will put in sits in a neutral capsule with the
/// label color on it, not a blue one. The other candidates are a step quieter than a key's
/// label.
extension YapKeyboardSurfacePalette {
    /// The capsule behind the candidate that will be applied.
    ///
    /// - Parameter translucent: the bar sits on the system's keyboard glass and the user
    ///   has not asked for less transparency or more contrast. The capsule is then a tint
    ///   of the glass, not a flat gray laid over it.
    public static func quickTypeActiveFill(isDark: Bool, translucent: Bool = false) -> UIColor {
        if translucent {
            return isDark ? UIColor(white: 1, alpha: 0.16) : UIColor(white: 0, alpha: 0.08)
        }
        return isDark ? rgb(115, 115, 115) : rgb(235, 237, 240)
    }

    /// The candidate that will be applied.
    public static func quickTypeActiveLabel(isDark: Bool) -> UIColor {
        isDark ? .white : .black
    }

    /// Every other candidate.
    public static func quickTypeLabel(isDark: Bool) -> UIColor {
        isDark ? rgb(162, 162, 162) : rgb(74, 74, 76)
    }
}

// MARK: - Typography

/// How one keycap's label is set. Sizes are fixed: the system keyboard does not follow
/// Dynamic Type, and a key that grew its label would clip it.
public struct YapKeycapLabelStyle: Equatable {
    public var pointSize: CGFloat
    /// Moves the label up (negative) or down so it looks centred, not just measures so.
    public var baselineOffset: CGFloat

    public init(pointSize: CGFloat, baselineOffset: CGFloat = 0) {
        self.pointSize = pointSize
        self.baselineOffset = baselineOffset
    }
}

public enum YapKeycapTypography {
    /// Lowercase letters. They sit low in their line box, so they are nudged up.
    public static let lowercase = YapKeycapLabelStyle(pointSize: 25, baselineOffset: -1.5)
    public static let uppercase = YapKeycapLabelStyle(pointSize: 23)
    public static let numeral = YapKeycapLabelStyle(pointSize: 22.5)
    /// `Go`, `Search`, `Done`, and keys that type more than one character.
    public static let function = YapKeycapLabelStyle(pointSize: 16)
    /// `123`, `ABC` and `#+=`, all one size. At 18 pt `123` is 82 by 40 px at 3x, the size
    /// the system keyboard draws it on iOS 27, and its line box centres it on the keycap.
    public static let layerToggle = YapKeycapLabelStyle(pointSize: 18)
    /// The digits of the number pads, and the letters under them.
    public static let keypadDigit = YapKeycapLabelStyle(pointSize: 25, baselineOffset: -5)
    public static let keypadLetters = YapKeycapLabelStyle(pointSize: 10, baselineOffset: 13)
    /// Landscape keys are 34 pt tall instead of 43.
    public static let landscapeScale: CGFloat = 0.88

    /// The style for a keycap that shows `label`.
    public static func style(for key: YapKeySpec, label: String, isLandscape: Bool) -> YapKeycapLabelStyle {
        var style: YapKeycapLabelStyle
        if key.role.isLayerToggle {
            style = layerToggle
        } else if key.role != .character {
            style = function
        } else if key.secondaryLabel != nil {
            style = keypadDigit
        } else if label.count != 1 {
            style = function
        } else if let character = label.first, character.isLetter {
            style = character.isLowercase ? lowercase : uppercase
        } else {
            style = numeral
        }
        if isLandscape {
            style.pointSize = (style.pointSize * landscapeScale * 2).rounded() / 2
            style.baselineOffset *= landscapeScale
        }
        return style
    }

    /// The glyph inside a callout bubble or a cell of the alternate row.
    public static func plateStyle(for label: String, pointSize: CGFloat) -> YapKeycapLabelStyle {
        guard label.count == 1, let character = label.first else {
            return YapKeycapLabelStyle(pointSize: 16)
        }
        let lowers = character.isLetter && character.isLowercase
        return YapKeycapLabelStyle(pointSize: pointSize, baselineOffset: lowers ? -pointSize * 0.06 : 0)
    }

    /// The SF Symbol a function key shows, or nil for a key that shows text.
    ///
    /// - Parameter returnKeyType: the type Return is drawn as. A plain Return shows the
    ///   system's return arrow, as it does on iOS 27; one a field has named (`Go`,
    ///   `Search`, `Send`, `Done`, `Next`, `Join`, `Route`) keeps its word. Nil for a
    ///   caller that only asks about the other keys.
    ///   - voicePhase: what the voice key is doing. The Mic keycap shows it: a microphone
    ///     when a hold dictates right here, an arrow out of the app when a tap first has to
    ///     open Yap, a waveform while it is listening (`YapKeyboardVoicePhase.micKey`).
    public static func symbolName(
        for role: YapKeyRole,
        shiftState: YapShiftState,
        isShiftHeld: Bool,
        returnKeyType: YapReturnKeyType? = nil,
        voicePhase: YapKeyboardVoicePhase = .ready
    ) -> String? {
        switch role {
        case .shift:
            if shiftState == .capsLock { return "capslock.fill" }
            return isShiftHeld || shiftState.isUppercase ? "shift.fill" : "shift"
        case .delete: return "delete.left"
        case .globe: return "globe"
        case .mic: return voicePhase.micKey.symbolName
        case .return: return returnKeyType == .default ? "return" : nil
        default: return nil
        }
    }

    public static func symbolPointSize(for role: YapKeyRole) -> CGFloat {
        switch role {
        case .delete: return 21
        case .mic: return 19
        case .return: return 18
        default: return 20
        }
    }
}

// MARK: - Symbol masks

/// SF Symbols drawn once into small alpha masks. A keycap tints a mask with a plain
/// background color, so changing Shift from outline to filled never redraws a glyph.
/// At most a handful of entries, each a few kilobytes.
@MainActor
final class YapKeycapSymbolCache {
    /// Upper bound on cached alpha masks so changing display scale, bold-text or voice
    /// phases across a long session never grows extension memory unboundedly.
    private static let maxEntries = 32

    private struct Key: Hashable {
        var name: String
        var pointSize: CGFloat
        var weight: UIFont.Weight
        var scale: CGFloat
    }

    private var images: [Key: CGImage] = [:]
    private var order: [Key] = []

    func mask(named name: String, pointSize: CGFloat, weight: UIFont.Weight, scale: CGFloat) -> CGImage? {
        let key = Key(name: name, pointSize: pointSize, weight: weight, scale: scale)
        if let cached = images[key] { return cached }
        let configuration = UIImage.SymbolConfiguration(pointSize: pointSize, weight: Self.symbolWeight(weight))
        guard let symbol = UIImage(systemName: name, withConfiguration: configuration) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(scale, 1)
        format.opaque = false
        // Standard 8-bit range avoids 16-bit extended-range backing stores on wide-gamut displays.
        format.preferredRange = .standard
        let rendered = UIGraphicsImageRenderer(size: symbol.size, format: format).image { _ in
            symbol.withTintColor(.black, renderingMode: .alwaysOriginal).draw(at: .zero)
        }
        guard let image = rendered.cgImage else { return nil }
        if images.count >= Self.maxEntries, !order.isEmpty {
            let evicted = order.removeFirst()
            images.removeValue(forKey: evicted)
        }
        images[key] = image
        order.append(key)
        return image
    }

    func purge() {
        images.removeAll()
        order.removeAll()
    }

    private static func symbolWeight(_ weight: UIFont.Weight) -> UIImage.SymbolWeight {
        weight == .semibold ? .semibold : .regular
    }
}
