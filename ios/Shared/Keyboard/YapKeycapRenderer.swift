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

    private struct TextCache: Equatable {
        var string: String = ""
        var pointSize: CGFloat = -1
        var weight: UIFont.Weight = .regular
        var color: UIColor = .clear
        var opacity: Float = -1
        var scale: CGFloat = -1
        var frame: CGRect = .null
        var kern: CGFloat = -1
        var isVisible = false
    }

    private struct IconCache: Equatable {
        var name: String = ""
        var pointSize: CGFloat = -1
        var weight: UIFont.Weight = .regular
        var scale: CGFloat = -1
        var color: UIColor = .clear
        var opacity: Float = -1
        var frame: CGRect = .null
        var isVisible = false
    }

    private struct FontKey: Hashable {
        var pointSize: CGFloat
        var weight: UIFont.Weight
    }

    private struct CachedFont {
        let uiFont: UIFont
        let ctFont: CTFont
        let lineHeight: CGFloat
    }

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

        // Dirty-checked CoreAnimation state so unchanged properties never trigger
        // unnecessary CALayer / CATextLayer re-rasterization on ProMotion frames.
        var capFrame: CGRect = .null
        var capCornerRadius: CGFloat = -1
        var capAppliedColor: UIColor?
        var capStrokeColor: UIColor?
        var capHasStroke = false
        var capShadowOpacity: Float = -1
        var capShadowSize: CGSize = .zero
        var capShadowRadius: CGFloat = -1
        var badgeVisible = false
        var badgeFrame: CGRect = .null
        var textCache = TextCache()
        var secondaryCache = TextCache()
        var iconCache = IconCache()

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
            badge.backgroundColor = YapKeyboardVoiceAccent.fill.cgColor
        }

        func setHidden(_ hidden: Bool) {
            if cap.isHidden != hidden { cap.isHidden = hidden }
            if hidden {
                if !text.isHidden { text.isHidden = true }
                textCache.isVisible = false
                if !secondary.isHidden { secondary.isHidden = true }
                secondaryCache.isVisible = false
                if !icon.isHidden { icon.isHidden = true }
                iconCache.isVisible = false
                if !badge.isHidden { badge.isHidden = true }
                badgeVisible = false
            }
        }
    }

    private var slots: [Slot] = []
    private var indexByKey: [YapKeyID: Int] = [:]
    private let symbols = YapKeycapSymbolCache()
    private var fontCache: [FontKey: CachedFont] = [:]
    private var labelsDimmed = false
    private var containerBounds: CGRect = .null

    init() {
        capsContainer.masksToBounds = false
        glyphContainer.masksToBounds = false
    }

    // MARK: Drawing

    /// Lays out and styles every key of `snapshot`.
    func render(_ snapshot: YapKeyLayoutSnapshot, state: YapKeycapRenderState) {
        let bounds = CGRect(origin: .zero, size: snapshot.size)
        if containerBounds != bounds {
            containerBounds = bounds
            capsContainer.frame = bounds
            glyphContainer.frame = bounds
        }
        indexByKey.removeAll(keepingCapacity: true)

        var count = 0
        for key in snapshot.keys where key.role != .blank {
            if count == slots.count {
                let slot = Slot()
                capsContainer.addSublayer(slot.cap)
                glyphContainer.addSublayer(slot.text)
                glyphContainer.addSublayer(slot.secondary)
                glyphContainer.addSublayer(slot.icon)
                glyphContainer.addSublayer(slot.badge)
                slots.append(slot)
            }
            indexByKey[key.id] = count
            configure(slots[count], key: key, snapshot: snapshot, state: state)
            count += 1
        }
        if count < slots.count {
            for idx in count..<slots.count {
                slots[idx].keyID = nil
                slots[idx].setHidden(true)
            }
        }
    }

    /// Fast partial update when only Shift state / letter case changed (e.g. one-shot Shift
    /// release after typing the first capital letter). Updates only Shift and letter labels
    /// without reconfiguring unrelated function keys, frames, shadows or badges.
    func updateShiftAndCase(_ snapshot: YapKeyLayoutSnapshot, state: YapKeycapRenderState) {
        if let shiftIndex = indexByKey[.shift], let shiftKey = snapshot.key(.shift) {
            configure(slots[shiftIndex], key: shiftKey, snapshot: snapshot, state: state)
        }
        let palette = state.palette
        let isLandscape = snapshot.isLandscape
        for keyIndex in snapshot.letterKeyIndices {
            let key = snapshot.keys[keyIndex]
            guard let slotIndex = indexByKey[key.id] else { continue }
            let slot = slots[slotIndex]
            let label = key.label(shifted: state.isUppercase)
            let style = YapKeycapTypography.style(for: key, label: label, isLandscape: isLandscape)
            place(
                label, in: slot.text, cache: &slot.textCache,
                style: style, frame: key.visualFrame, color: palette.label, opacity: 1, state: state
            )
        }
    }

    /// Fast partial update for a single key (e.g. Mic on `voicePhase` change or Return on
    /// `isReturnEnabled` change). Touches one slot instead of the whole deck.
    func updateKey(_ keyID: YapKeyID, in snapshot: YapKeyLayoutSnapshot, state: YapKeycapRenderState) {
        guard let slotIndex = indexByKey[keyID], let key = snapshot.key(keyID) else { return }
        configure(slots[slotIndex], key: key, snapshot: snapshot, state: state)
    }

    /// Shows `keyID` pressed or released. Touches one layer's fill and nothing else.
    func setPressed(_ pressed: Bool, keyID: YapKeyID) {
        guard let index = indexByKey[keyID] else { return }
        let slot = slots[index]
        guard slot.isPressed != pressed else { return }
        slot.isPressed = pressed
        let color = pressed ? slot.pressedFill : slot.fill
        slot.capAppliedColor = color
        slot.cap.backgroundColor = color.cgColor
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

    /// Drops the symbol masks and cached fonts. They are redrawn the next time the deck is.
    func purge() {
        symbols.purge()
        fontCache.removeAll()
        for slot in slots {
            slot.iconCache = IconCache()
            slot.iconMask.contents = nil
        }
    }

    private func cachedFont(pointSize: CGFloat, weight: UIFont.Weight) -> CachedFont {
        let key = FontKey(pointSize: pointSize, weight: weight)
        if let existing = fontCache[key] { return existing }
        let uiFont = UIFont.systemFont(ofSize: pointSize, weight: weight)
        let entry = CachedFont(uiFont: uiFont, ctFont: uiFont as CTFont, lineHeight: ceil(uiFont.lineHeight))
        fontCache[key] = entry
        return entry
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
        if slot.cap.isHidden { slot.cap.isHidden = false }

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
        let alignedFrame = frame.pixelAligned(toScale: state.displayScale)
        if slot.capFrame != alignedFrame {
            slot.capFrame = alignedFrame
            cap.frame = alignedFrame
        }
        let radius = min(palette.cornerRadius, frame.height / 2, frame.width / 2)
        if slot.capCornerRadius != radius {
            slot.capCornerRadius = radius
            cap.cornerRadius = radius
        }
        let targetColor = slot.isPressed ? slot.pressedFill : slot.fill
        if slot.capAppliedColor !== targetColor && slot.capAppliedColor != targetColor {
            slot.capAppliedColor = targetColor
            cap.backgroundColor = targetColor.cgColor
        }
        if let stroke = palette.keyStroke {
            if !slot.capHasStroke {
                slot.capHasStroke = true
                cap.borderWidth = 1
            }
            if slot.capStrokeColor !== stroke && slot.capStrokeColor != stroke {
                slot.capStrokeColor = stroke
                cap.borderColor = stroke.cgColor
            }
        } else if slot.capHasStroke {
            slot.capHasStroke = false
            slot.capStrokeColor = nil
            cap.borderWidth = 0
        }
        if palette.keyShadowOpacity > 0 {
            if slot.capShadowOpacity != palette.keyShadowOpacity {
                if slot.capShadowOpacity <= 0 {
                    cap.shadowColor = UIColor.black.cgColor
                    cap.shadowRadius = 0
                    cap.shadowOffset = CGSize(width: 0, height: 1)
                }
                slot.capShadowOpacity = palette.keyShadowOpacity
                cap.shadowOpacity = palette.keyShadowOpacity
            }
            if slot.capShadowSize != alignedFrame.size || slot.capShadowRadius != radius {
                slot.capShadowSize = alignedFrame.size
                slot.capShadowRadius = radius
                cap.shadowPath = CGPath(
                    roundedRect: CGRect(origin: .zero, size: alignedFrame.size),
                    cornerWidth: radius, cornerHeight: radius, transform: nil
                )
            }
        } else if slot.capShadowOpacity != 0 {
            slot.capShadowOpacity = 0
            slot.capShadowSize = .zero
            slot.capShadowRadius = -1
            cap.shadowOpacity = 0
            cap.shadowPath = nil
        }

        // The Mic key's corner dot: a tap opens Yap, or Settings, before anything is heard.
        if let mic, mic.showsAttentionDot {
            let side: CGFloat = 6
            let badgeFrame = CGRect(
                x: (alignedFrame.maxX - side - 5).rounded(toScale: state.displayScale),
                y: (alignedFrame.minY + 5).rounded(toScale: state.displayScale),
                width: side, height: side
            )
            if !slot.badgeVisible {
                slot.badgeVisible = true
                slot.badge.isHidden = false
                slot.badge.cornerRadius = side / 2
            }
            if slot.badgeFrame != badgeFrame {
                slot.badgeFrame = badgeFrame
                slot.badge.frame = badgeFrame
            }
        } else if slot.badgeVisible {
            slot.badgeVisible = false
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
            if slot.textCache.isVisible {
                slot.text.isHidden = true
                slot.textCache.isVisible = false
            }
            if slot.secondaryCache.isVisible {
                slot.secondary.isHidden = true
                slot.secondaryCache.isVisible = false
            }
            showIcon(
                symbol, in: slot, key: key, color: glyphColor, opacity: opacity,
                state: state, isLandscape: snapshot.isLandscape
            )
            return
        }
        if slot.iconCache.isVisible {
            slot.icon.isHidden = true
            slot.iconCache.isVisible = false
        }

        // The space bar carries no label on the flat iOS 26 keyboard.
        let label: String
        if key.role == .space {
            label = palette.isGlassEra ? "" : key.label
        } else {
            label = key.label(shifted: state.isUppercase)
        }
        let style = YapKeycapTypography.style(for: key, label: label, isLandscape: snapshot.isLandscape)
        let color = key.role == .space ? palette.secondaryLabel : glyphColor
        place(label, in: slot.text, cache: &slot.textCache, style: style, frame: frame, color: color, opacity: opacity, state: state)

        if let secondary = key.secondaryLabel, !secondary.isEmpty {
            var letters = YapKeycapTypography.keypadLetters
            if snapshot.isLandscape {
                letters.pointSize *= YapKeycapTypography.landscapeScale
                letters.baselineOffset *= YapKeycapTypography.landscapeScale
            }
            place(
                secondary, in: slot.secondary, cache: &slot.secondaryCache, style: letters, frame: frame,
                color: palette.label, opacity: opacity, state: state, weight: .semibold, kern: 1.6
            )
        } else if slot.secondaryCache.isVisible {
            slot.secondary.isHidden = true
            slot.secondaryCache.isVisible = false
        }
    }

    private func place(
        _ string: String,
        in layer: YapStaticTextLayer,
        cache: inout TextCache,
        style: YapKeycapLabelStyle,
        frame: CGRect,
        color: UIColor,
        opacity: Float,
        state: YapKeycapRenderState,
        weight: UIFont.Weight? = nil,
        kern: CGFloat = 0
    ) {
        guard !string.isEmpty else {
            if cache.isVisible {
                layer.isHidden = true
                cache.isVisible = false
            }
            return
        }
        let resolvedWeight = weight ?? state.palette.fontWeight
        let cached = cachedFont(pointSize: style.pointSize, weight: resolvedWeight)
        let targetFrame = CGRect(
            x: frame.minX,
            y: (frame.midY - cached.lineHeight / 2 + style.baselineOffset).rounded(toScale: state.displayScale),
            width: frame.width,
            height: cached.lineHeight
        )
        let next = TextCache(
            string: string,
            pointSize: style.pointSize,
            weight: resolvedWeight,
            color: color,
            opacity: opacity,
            scale: state.displayScale,
            frame: targetFrame,
            kern: kern,
            isVisible: true
        )
        if cache == next { return }

        if !cache.isVisible { layer.isHidden = false }
        if cache.scale != next.scale { layer.contentsScale = next.scale }
        if kern == 0 {
            if cache.pointSize != next.pointSize || cache.weight != next.weight || cache.kern != 0 {
                layer.font = cached.ctFont
                layer.fontSize = style.pointSize
            }
            if cache.color != next.color || cache.kern != 0 {
                layer.foregroundColor = color.cgColor
            }
            if cache.string != string || cache.kern != 0 {
                layer.string = string
            }
        } else if cache.string != string || cache.pointSize != next.pointSize || cache.weight != next.weight
                    || cache.color != next.color || cache.kern != kern {
            layer.string = NSAttributedString(string: string, attributes: [
                .font: cached.uiFont, .foregroundColor: color, .kern: kern
            ])
        }
        if cache.opacity != opacity { layer.opacity = opacity }
        if cache.frame != targetFrame { layer.frame = targetFrame }
        cache = next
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
        let scale = max(state.displayScale, 1)
        let weight = state.palette.fontWeight

        let maskChanged = !slot.iconCache.isVisible
            || slot.iconCache.name != name
            || slot.iconCache.pointSize != pointSize
            || slot.iconCache.weight != weight
            || slot.iconCache.scale != scale

        let frame = key.visualFrame
        let targetFrame: CGRect
        if maskChanged {
            guard let mask = symbols.mask(named: name, pointSize: pointSize, weight: weight, scale: scale) else {
                if slot.iconCache.isVisible {
                    slot.icon.isHidden = true
                    slot.iconCache.isVisible = false
                }
                return
            }
            let size = CGSize(width: CGFloat(mask.width) / scale, height: CGFloat(mask.height) / scale)
            targetFrame = CGRect(
                x: (frame.midX - size.width / 2).rounded(toScale: scale),
                y: (frame.midY - size.height / 2).rounded(toScale: scale),
                width: size.width,
                height: size.height
            )
            slot.iconMask.contents = mask
            slot.iconMask.contentsScale = scale
        } else {
            let size = slot.iconCache.frame.size
            targetFrame = CGRect(
                x: (frame.midX - size.width / 2).rounded(toScale: scale),
                y: (frame.midY - size.height / 2).rounded(toScale: scale),
                width: size.width,
                height: size.height
            )
        }

        let next = IconCache(
            name: name,
            pointSize: pointSize,
            weight: weight,
            scale: scale,
            color: color,
            opacity: opacity,
            frame: targetFrame,
            isVisible: true
        )
        if slot.iconCache == next { return }

        if !slot.iconCache.isVisible { slot.icon.isHidden = false }
        if slot.iconCache.opacity != opacity { slot.icon.opacity = opacity }
        if slot.iconCache.color != color { slot.icon.backgroundColor = color.cgColor }
        if slot.iconCache.frame != targetFrame {
            slot.icon.frame = targetFrame
            slot.iconMask.frame = CGRect(origin: .zero, size: targetFrame.size)
        }
        slot.iconCache = next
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
