import UIKit
import YapCore

/// A layer that never animates by itself. Keycaps change fill on the frame a finger lands;
/// Core Animation's quarter-second implicit fade would make every press look late.
final class YapStaticLayer: CALayer {
    override func action(forKey event: String) -> CAAction? {
        NSNull()
    }
}

final class YapStaticTextLayer: CATextLayer {
    override func action(forKey event: String) -> CAAction? {
        NSNull()
    }
}

/// Everything the renderer needs to draw one frame of the deck.
struct YapKeycapRenderState {
    var palette: YapKeyboardSurfacePalette
    var shiftState: YapShiftState
    var isShiftHeld: Bool
    /// Letters show as capitals.
    var isUppercase: Bool
    var pressed: Set<YapKeyID>
    var displayScale: CGFloat
    /// What the voice key is doing: the Mic keycap is drawn for it.
    var voicePhase: YapKeyboardVoicePhase = .ready
}

/// Draws the key deck with a small pool of layers: one keycap and one glyph per key.
///
/// Keycaps live in one container and their labels and icons in another, so the trackpad
/// can fade every label with a single animation while the caps stay put. Layers are reused
/// between layouts and layers, never rebuilt per press: a press changes one fill.
@MainActor
final class YapKeycapRenderer {
    /// Keycap fills, under the glyphs.
    let capsContainer = YapStaticLayer()
    /// Labels and icons.
    let glyphContainer = YapStaticLayer()

    private final class Slot {
        let cap = YapStaticLayer()
        let text = YapStaticTextLayer()
        let secondary = YapStaticTextLayer()
        let icon = YapStaticLayer()
        let iconMask = YapStaticLayer()
        /// The dot in the Mic key's corner while a tap would leave this app.
        let badge = YapStaticLayer()
        var keyID: YapKeyID?
        var fill: UIColor = .clear
        var pressedFill: UIColor = .clear
        var isPressed = false

        init() {
            cap.cornerCurve = .continuous
            for layer in [text, secondary] {
                layer.alignmentMode = .center
                layer.truncationMode = .none
                layer.isWrapped = false
            }
            icon.mask = iconMask
            iconMask.contentsGravity = .resizeAspect
            badge.isHidden = true
        }

        func setHidden(_ hidden: Bool) {
            cap.isHidden = hidden
            text.isHidden = hidden
            secondary.isHidden = hidden
            icon.isHidden = hidden
            if hidden { badge.isHidden = true }
        }
    }

    private var slots: [Slot] = []
    private var indexByKey: [YapKeyID: Int] = [:]
    private let symbols = YapKeycapSymbolCache()
    private var labelsDimmed = false

    init() {
        capsContainer.masksToBounds = false
        glyphContainer.masksToBounds = false
    }

    // MARK: Drawing

    /// Lays out and styles every key of `snapshot`.
    func render(_ snapshot: YapKeyLayoutSnapshot, state: YapKeycapRenderState) {
        let bounds = CGRect(origin: .zero, size: snapshot.size)
        capsContainer.frame = bounds
        glyphContainer.frame = bounds
        indexByKey.removeAll(keepingCapacity: true)

        let keys = snapshot.keys.filter { $0.role != .blank }
        while slots.count < keys.count {
            let slot = Slot()
            capsContainer.addSublayer(slot.cap)
            glyphContainer.addSublayer(slot.text)
            glyphContainer.addSublayer(slot.secondary)
            glyphContainer.addSublayer(slot.icon)
            glyphContainer.addSublayer(slot.badge)
            slots.append(slot)
        }
        for (index, key) in keys.enumerated() {
            indexByKey[key.id] = index
            configure(slots[index], key: key, snapshot: snapshot, state: state)
        }
        for slot in slots[keys.count...] {
            slot.keyID = nil
            slot.setHidden(true)
        }
    }

    /// Shows `keyID` pressed or released. Touches one layer's fill and nothing else.
    func setPressed(_ pressed: Bool, keyID: YapKeyID) {
        guard let index = indexByKey[keyID] else { return }
        let slot = slots[index]
        guard slot.isPressed != pressed else { return }
        slot.isPressed = pressed
        slot.cap.backgroundColor = (pressed ? slot.pressedFill : slot.fill).cgColor
    }

    /// Fades every label and icon out for the trackpad, or back in.
    func setLabelsDimmed(_ dimmed: Bool, duration: TimeInterval) {
        guard dimmed != labelsDimmed else { return }
        labelsDimmed = dimmed
        let target: Float = dimmed ? 0 : 1
        let current = glyphContainer.presentation()?.opacity ?? glyphContainer.opacity
        glyphContainer.removeAnimation(forKey: "yap.labels")
        glyphContainer.opacity = target
        guard duration > 0 else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = current
        fade.toValue = target
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        glyphContainer.add(fade, forKey: "yap.labels")
    }

    /// Drops the symbol masks. They are redrawn the next time the deck is.
    func purge() {
        symbols.purge()
    }

    // MARK: One key

    private func configure(
        _ slot: Slot,
        key: YapKeySpec,
        snapshot: YapKeyLayoutSnapshot,
        state: YapKeycapRenderState
    ) {
        let palette = state.palette
        let frame = key.visualFrame
        slot.keyID = key.id
        slot.cap.isHidden = false

        // Fill.
        let isShiftOn = key.role == .shift && (state.isShiftHeld || state.shiftState.isUppercase)
        let isAction = key.role == .return && snapshot.returnKey.fill == .systemBlue
        let mic: YapMicKeyAppearance? = key.role == .mic ? state.voicePhase.micKey : nil
        let glyphColor: UIColor
        switch key.role {
        case .mic where mic?.isAccentFilled == true:
            // Live: the one key on the deck that is ever the accent color.
            slot.fill = YapKeyboardVoiceAccent.fill
            slot.pressedFill = YapKeyboardVoiceAccent.pressedFill
            glyphColor = YapKeyboardVoiceAccent.glyph
        case .character, .space:
            slot.fill = palette.keyFill
            slot.pressedFill = palette.keyPressedFill
            glyphColor = palette.label
        case .return where isAction:
            slot.fill = palette.actionFill
            slot.pressedFill = palette.actionPressedFill
            glyphColor = palette.actionLabel
        case .shift where isShiftOn:
            slot.fill = palette.activeModifierFill
            slot.pressedFill = palette.activeModifierFill
            glyphColor = palette.activeModifierGlyph
        default:
            slot.fill = palette.functionFill
            slot.pressedFill = palette.functionPressedFill
            glyphColor = palette.label
        }
        slot.isPressed = state.pressed.contains(key.id)

        // Each edge on a whole device pixel. A letter key is a fraction of a pixel wide of
        // a whole number, and drawn as measured its sides would be soft and the gap beside
        // it would look wider than it is. Snapped, keys are 98 or 99 px with 20 px between.
        let cap = slot.cap
        cap.frame = frame.pixelAligned(toScale: state.displayScale)
        cap.cornerRadius = min(palette.cornerRadius, frame.height / 2, frame.width / 2)
        cap.backgroundColor = (slot.isPressed ? slot.pressedFill : slot.fill).cgColor
        if let stroke = palette.keyStroke {
            cap.borderWidth = 1
            cap.borderColor = stroke.cgColor
        } else {
            cap.borderWidth = 0
        }
        if palette.keyShadowOpacity > 0 {
            cap.shadowColor = UIColor.black.cgColor
            cap.shadowOpacity = palette.keyShadowOpacity
            cap.shadowRadius = 0
            cap.shadowOffset = CGSize(width: 0, height: 1)
            cap.shadowPath = CGPath(
                roundedRect: cap.bounds, cornerWidth: cap.cornerRadius, cornerHeight: cap.cornerRadius, transform: nil
            )
        } else {
            cap.shadowOpacity = 0
            cap.shadowPath = nil
        }

        // The Mic key's corner dot: a tap opens Yap, or Settings, before anything is heard.
        if let mic, mic.showsAttentionDot {
            let side: CGFloat = 6
            slot.badge.isHidden = false
            slot.badge.backgroundColor = YapKeyboardVoiceAccent.fill.cgColor
            slot.badge.cornerRadius = side / 2
            slot.badge.frame = CGRect(
                x: (cap.frame.maxX - side - 5).rounded(toScale: state.displayScale),
                y: (cap.frame.minY + 5).rounded(toScale: state.displayScale),
                width: side, height: side
            )
        } else {
            slot.badge.isHidden = true
        }

        // Glyph. A disabled Return keeps its place and fades its label, and so does a Mic
        // key that is busy starting or formatting.
        var opacity: Float = key.role == .return ? Float(snapshot.returnKey.labelOpacity) : 1
        if mic?.emphasis == .dimmed { opacity = 0.4 }
        let symbol = YapKeycapTypography.symbolName(
            for: key.role, shiftState: state.shiftState, isShiftHeld: state.isShiftHeld,
            returnKeyType: snapshot.returnKey.type, voicePhase: state.voicePhase
        )
        if let symbol {
            slot.text.isHidden = true
            slot.secondary.isHidden = true
            showIcon(
                symbol, in: slot, key: key, color: glyphColor, opacity: opacity,
                state: state, isLandscape: snapshot.isLandscape
            )
            return
        }
        slot.icon.isHidden = true

        // The space bar carries no label on the flat iOS 26 keyboard.
        let label: String
        if key.role == .space {
            label = palette.isGlassEra ? "" : key.label
        } else {
            label = key.label(shifted: state.isUppercase)
        }
        let style = YapKeycapTypography.style(for: key, label: label, isLandscape: snapshot.isLandscape)
        let color = key.role == .space ? palette.secondaryLabel : glyphColor
        place(label, in: slot.text, style: style, frame: frame, color: color, opacity: opacity, state: state)

        if let secondary = key.secondaryLabel, !secondary.isEmpty {
            var letters = YapKeycapTypography.keypadLetters
            if snapshot.isLandscape {
                letters.pointSize *= YapKeycapTypography.landscapeScale
                letters.baselineOffset *= YapKeycapTypography.landscapeScale
            }
            place(
                secondary, in: slot.secondary, style: letters, frame: frame,
                color: palette.label, opacity: opacity, state: state, weight: .semibold, kern: 1.6
            )
        } else {
            slot.secondary.isHidden = true
        }
    }

    private func place(
        _ string: String,
        in layer: YapStaticTextLayer,
        style: YapKeycapLabelStyle,
        frame: CGRect,
        color: UIColor,
        opacity: Float,
        state: YapKeycapRenderState,
        weight: UIFont.Weight? = nil,
        kern: CGFloat = 0
    ) {
        guard !string.isEmpty else {
            layer.isHidden = true
            return
        }
        let font = UIFont.systemFont(ofSize: style.pointSize, weight: weight ?? state.palette.fontWeight)
        let lineHeight = ceil(font.lineHeight)
        layer.isHidden = false
        layer.contentsScale = state.displayScale
        if kern == 0 {
            layer.font = font as CTFont
            layer.fontSize = style.pointSize
            layer.foregroundColor = color.cgColor
            if (layer.string as? String) != string {
                layer.string = string
            }
        } else {
            layer.string = NSAttributedString(string: string, attributes: [
                .font: font, .foregroundColor: color, .kern: kern
            ])
        }
        layer.opacity = opacity
        layer.frame = CGRect(
            x: frame.minX,
            y: (frame.midY - lineHeight / 2 + style.baselineOffset).rounded(toScale: state.displayScale),
            width: frame.width,
            height: lineHeight
        )
    }

    private func showIcon(
        _ name: String,
        in slot: Slot,
        key: YapKeySpec,
        color: UIColor,
        opacity: Float,
        state: YapKeycapRenderState,
        isLandscape: Bool
    ) {
        var pointSize = YapKeycapTypography.symbolPointSize(for: key.role)
        if isLandscape { pointSize *= YapKeycapTypography.landscapeScale }
        guard let mask = symbols.mask(
            named: name, pointSize: pointSize, weight: state.palette.fontWeight, scale: state.displayScale
        ) else {
            slot.icon.isHidden = true
            return
        }
        let scale = max(state.displayScale, 1)
        let size = CGSize(width: CGFloat(mask.width) / scale, height: CGFloat(mask.height) / scale)
        let frame = key.visualFrame
        slot.icon.isHidden = false
        slot.icon.opacity = opacity
        slot.icon.backgroundColor = color.cgColor
        slot.icon.frame = CGRect(
            x: (frame.midX - size.width / 2).rounded(toScale: scale),
            y: (frame.midY - size.height / 2).rounded(toScale: scale),
            width: size.width,
            height: size.height
        )
        slot.iconMask.frame = slot.icon.bounds
        slot.iconMask.contents = mask
        slot.iconMask.contentsScale = scale
    }
}

extension CGRect {
    /// The rectangle with each of its four edges moved to the nearest device pixel.
    func pixelAligned(toScale scale: CGFloat) -> CGRect {
        let left = minX.rounded(toScale: scale)
        let top = minY.rounded(toScale: scale)
        return CGRect(
            x: left, y: top,
            width: maxX.rounded(toScale: scale) - left,
            height: maxY.rounded(toScale: scale) - top
        )
    }
}

extension CGFloat {
    /// Rounds to a whole device pixel, so a text layer never lands between two and blurs.
    func rounded(toScale scale: CGFloat) -> CGFloat {
        let scale = Swift.max(scale, 1)
        return (self * scale).rounded() / scale
    }
}
