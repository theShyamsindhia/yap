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
///
/// A theme with sculpted keys changes none of that. Its keycap is the same one layer,
/// showing an image `YapKeycapSculptor` drew once and stretches by its middle; a press
/// swaps that layer's `contents` for the pressed image. No key has a shadow path, a mask
/// or a gradient of its own.
///
/// Nothing is drawn for the first time while typing. Every cap a key can turn into, and
/// every symbol Shift and the microphone can show, is drawn when a theme is first put up
/// (`warm`): Shift going white, Caps Lock, a Return that becomes Go, the microphone going
/// live. After that a tap only ever finds what is already there.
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
        /// The sculpted cap at rest and pressed. Nil on a flat theme, which uses the fills.
        var image: CGImage?
        var pressedImage: CGImage?
        var isPressed = false
        /// Made for the few keys that have them: a corner numeral, a homing mark, a lamp.
        var corner: YapStaticTextLayer?
        var mark: YapStaticLayer?
        var lamp: YapStaticLayer?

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
            if hidden {
                badge.isHidden = true
                corner?.isHidden = true
                mark?.isHidden = true
                lamp?.isHidden = true
            }
        }
    }

    private var slots: [Slot] = []
    private var indexByKey: [YapKeyID: Int] = [:]
    private let symbols = YapKeycapSymbolCache()
    private var labelsDimmed = false

    /// Draws every cap and symbol the deck can come to show before a key asks for one.
    /// On for a deck that is typed on. A swatch in the theme picker only ever shows what
    /// it is first drawn with, and a page of fourteen has no use for the rest.
    var prewarms = true
    /// The caps of the palette that is up, all of them held by the sculptor.
    private(set) var warmedCaps: [YapKeycapImageSpec] = []
    /// How many symbol masks have ever been drawn. For the tests.
    var symbolDrawCount: Int { symbols.drawCount }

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
        if prewarms {
            warm(for: snapshot, state: state)
        }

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
        if let image = slot.image {
            slot.cap.contents = pressed ? (slot.pressedImage ?? image) : image
        } else {
            slot.cap.backgroundColor = (pressed ? slot.pressedFill : slot.fill).cgColor
        }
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

    /// Memory is short. Drops the symbol masks, which are redrawn the next time the deck
    /// is, and every keycap image but those of the theme that is up.
    func purge() {
        symbols.purge()
        YapKeycapSculptor.shared.purge(keeping: warmedCaps)
    }

    // MARK: Warming

    /// The symbols Shift shows across its states: outline, filled, Caps Lock.
    static let shiftSymbols: [String] = {
        var names: [String] = []
        for state in YapShiftState.allCases {
            for isHeld in [false, true] {
                guard let name = YapKeycapTypography.symbolName(for: .shift, shiftState: state, isShiftHeld: isHeld),
                      !names.contains(name) else { continue }
                names.append(name)
            }
        }
        return names
    }()

    /// The symbols the Mic key shows across the voice phases.
    static let micSymbols: [String] = {
        let phases: [YapKeyboardVoicePhase] = [
            .ready, .connecting, .listening(hold: false), .listening(hold: true), .processing,
            .needsWake, .needsFullAccess
        ]
        var names: [String] = []
        for phase in phases where !names.contains(phase.micKey.symbolName) {
            names.append(phase.micKey.symbolName)
        }
        return names
    }()

    /// The image a cap of these two fills is drawn from, at rest and pressed. The one
    /// place a spec is made, so that what is warmed is exactly what a key asks for.
    static func capSpecs(
        fill: UIColor, pressedFill: UIColor, palette: YapKeyboardSurfacePalette, displayScale: CGFloat
    ) -> (rest: YapKeycapImageSpec, pressed: YapKeycapImageSpec) {
        let rest = YapKeycapImageSpec(
            style: palette.surfaceStyle,
            fill: YapThemeColor(fill),
            stroke: palette.keyStroke.map { YapThemeColor($0) },
            cornerRadius: palette.cornerRadius,
            isPressed: false,
            onDarkTray: palette.theme.trayIsDark,
            scale: displayScale
        )
        var pressed = rest
        pressed.fill = YapThemeColor(pressedFill)
        pressed.isPressed = true
        return (rest, pressed)
    }

    /// Every keycap image `palette` can put on a key while the keyboard is up: each kind
    /// of cap at rest and pressed (letters, modifiers, Return as the accent and as a
    /// plain key, Space, Delete, Shift while it is on or locked) and the microphone while
    /// it is live. Kinds that share a color share an image. None for a flat theme.
    static func reachableCapSpecs(
        palette: YapKeyboardSurfacePalette, displayScale: CGFloat
    ) -> [YapKeycapImageSpec] {
        guard palette.surfaceStyle.isSculpted else { return [] }
        var fills = YapKeycapRoleStyle.allCases.map { role -> (UIColor, UIColor) in
            let finish = palette.finish(role)
            return (finish.fill, finish.pressedFill)
        }
        fills.append((YapKeyboardVoiceAccent.fill, YapKeyboardVoiceAccent.pressedFill))
        var specs: [YapKeycapImageSpec] = []
        for (fill, pressedFill) in fills {
            let pair = capSpecs(fill: fill, pressedFill: pressedFill, palette: palette, displayScale: displayScale)
            for spec in [pair.rest, pair.pressed] where !specs.contains(spec) {
                specs.append(spec)
            }
        }
        return specs
    }

    /// Draws what the deck is not showing yet and may: the caps above, and the symbols
    /// Shift and the microphone turn into. It runs with every redraw and draws only when
    /// the theme, its appearance, the screen's scale or the text weight has changed, which
    /// is when a keyboard comes up and never between two keystrokes.
    private func warm(for snapshot: YapKeyLayoutSnapshot, state: YapKeycapRenderState) {
        warmedCaps = Self.reachableCapSpecs(palette: state.palette, displayScale: state.displayScale)
        YapKeycapSculptor.shared.warm(warmedCaps)

        for key in snapshot.keys {
            let names: [String]
            switch key.role {
            case .shift: names = Self.shiftSymbols
            case .mic: names = Self.micSymbols
            default: continue
            }
            var pointSize = YapKeycapTypography.symbolPointSize(for: key.role)
            if snapshot.isLandscape { pointSize *= YapKeycapTypography.landscapeScale }
            for name in names {
                _ = symbols.mask(
                    named: name, pointSize: pointSize, weight: state.palette.fontWeight, scale: state.displayScale
                )
            }
        }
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
        let theme = palette.theme
        let isShiftOn = key.role == .shift && (state.isShiftHeld || state.shiftState.isUppercase)
        // Return is the accent when the field has named it, and on a theme that accents a
        // plain one as well. A Return that is switched off is never the accent.
        let isAction = key.role == .return && (
            snapshot.returnKey.fill == .systemBlue
                || (palette.accentsPlainReturn && snapshot.returnKey.type == .default && snapshot.returnKey.isEnabled)
        )
        let mic: YapMicKeyAppearance? = key.role == .mic ? state.voicePhase.micKey : nil
        let role = Self.roleStyle(for: key.role, isAction: isAction, isShiftOn: isShiftOn)
        let glyphColor: UIColor
        switch key.role {
        case .mic where mic?.isAccentFilled == true:
            // Live: the one key on the deck that is ever the accent color.
            slot.fill = YapKeyboardVoiceAccent.fill
            slot.pressedFill = YapKeyboardVoiceAccent.pressedFill
            glyphColor = YapKeyboardVoiceAccent.glyph
        default:
            let finish = palette.finish(role)
            slot.fill = finish.fill
            slot.pressedFill = finish.pressedFill
            glyphColor = finish.label
        }
        slot.isPressed = state.pressed.contains(key.id)

        // Each edge on a whole device pixel. A letter key is a fraction of a pixel wide of
        // a whole number, and drawn as measured its sides would be soft and the gap beside
        // it would look wider than it is. Snapped, keys are 98 or 99 px with 20 px between.
        let cap = slot.cap
        let capFrame = frame.pixelAligned(toScale: state.displayScale)
        let sculpted = palette.surfaceStyle.isSculpted
            ? sculptedCap(fill: slot.fill, pressedFill: slot.pressedFill, state: state)
            : nil
        if let sculpted {
            // One image, drawn once for every key of this kind, stretched by its middle.
            slot.image = sculpted.rest.image
            slot.pressedImage = sculpted.pressed.image
            cap.frame = YapKeycapSculptor.layerFrame(for: capFrame)
            cap.contentsScale = state.displayScale
            cap.contentsCenter = sculpted.rest.center
            cap.contents = slot.isPressed ? sculpted.pressed.image : sculpted.rest.image
            cap.backgroundColor = nil
            cap.cornerRadius = 0
            cap.borderWidth = 0
            cap.shadowOpacity = 0
            cap.shadowPath = nil
        } else {
            slot.image = nil
            slot.pressedImage = nil
            cap.contents = nil
            cap.frame = capFrame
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
        }
        // Legends are centred on the cap's face, which sits a little above the middle of
        // a key that has walls or a lip under it.
        let face = frame.offsetBy(dx: 0, dy: -YapKeycapSculptor.faceLift(for: palette.surfaceStyle))

        // The Mic key's corner dot: a tap opens Yap, or Settings, before anything is heard.
        if let mic, mic.showsAttentionDot {
            let side: CGFloat = 6
            slot.badge.isHidden = false
            slot.badge.backgroundColor = YapKeyboardVoiceAccent.fill.cgColor
            slot.badge.cornerRadius = side / 2
            slot.badge.frame = CGRect(
                x: (capFrame.maxX - side - 5).rounded(toScale: state.displayScale),
                y: (capFrame.minY + 5).rounded(toScale: state.displayScale),
                width: side, height: side
            )
        } else {
            slot.badge.isHidden = true
        }
        showLamp(theme.showsShiftLamp && key.role == .shift, isLit: isShiftOn, in: slot, face: face, state: state)

        // Glyph. A disabled Return keeps its place and fades its label, and so does a Mic
        // key that is busy starting or formatting.
        var opacity: Float = key.role == .return ? Float(snapshot.returnKey.labelOpacity) : 1
        if mic?.emphasis == .dimmed { opacity = 0.4 }
        // Blank whispers the symbols on its function keys, at no less than 3 to 1 on the
        // cap. A key that is saying something right now (Shift on, a named Return, the
        // live microphone) says it out loud.
        if role == .modifier || role == .delete, mic?.isAccentFilled != true {
            opacity *= palette.functionLegendOpacity
        }
        let symbol = YapKeycapTypography.symbolName(
            for: key.role, shiftState: state.shiftState, isShiftHeld: state.isShiftHeld,
            returnKeyType: snapshot.returnKey.type, voicePhase: state.voicePhase
        )
        if let symbol {
            slot.text.isHidden = true
            slot.secondary.isHidden = true
            slot.corner?.isHidden = true
            slot.mark?.isHidden = true
            showIcon(
                symbol, in: slot, frame: face, role: key.role, color: glyphColor, opacity: opacity,
                state: state, isLandscape: snapshot.isLandscape
            )
            return
        }
        slot.icon.isHidden = true

        // The space bar carries no label on the flat iOS 26 keyboard, nor on a themed one.
        var label: String
        if key.role == .space {
            label = palette.isGlassEra || palette.surfaceStyle.isSculpted ? "" : key.label
        } else {
            label = key.label(shifted: state.isUppercase)
        }
        var isHoming = false
        var numeral: String?
        if key.role == .character {
            if theme.showsLegend(forCharacterLabel: label) {
                // A physical keycap is printed in capitals, whatever Shift is doing.
                label = theme.printedLegend(for: label)
            } else {
                // Blank: no letter. The two home keys carry a mark to find by touch.
                label = ""
                isHoming = theme.isHomingKey(output: key.output)
            }
            numeral = theme.cornerNumeral(forOutput: key.output)
        }
        let style = YapKeycapTypography.style(for: key, label: label, isLandscape: snapshot.isLandscape)
        // The letter gives the numeral in its corner a little room.
        let legendFrame = numeral == nil ? face : face.offsetBy(dx: 0, dy: 1.5)
        place(label, in: slot.text, style: style, frame: legendFrame, color: glyphColor, opacity: opacity, state: state)
        showHomingMark(isHoming, in: slot, face: face, state: state)
        showCornerNumeral(numeral, in: slot, face: face, state: state, isLandscape: snapshot.isLandscape)

        if let secondary = key.secondaryLabel, !secondary.isEmpty {
            var letters = YapKeycapTypography.keypadLetters
            if snapshot.isLandscape {
                letters.pointSize *= YapKeycapTypography.landscapeScale
                letters.baselineOffset *= YapKeycapTypography.landscapeScale
            }
            place(
                secondary, in: slot.secondary, style: letters, frame: face,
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
        let font = state.palette.legendFont(ofSize: style.pointSize, weight: weight)
        let lineHeight = ceil(font.lineHeight)
        layer.isHidden = false
        layer.contentsScale = state.displayScale
        if kern == 0 {
            layer.font = font as CTFont
            layer.fontSize = font.pointSize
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
        frame: CGRect,
        role: YapKeyRole,
        color: UIColor,
        opacity: Float,
        state: YapKeycapRenderState,
        isLandscape: Bool
    ) {
        var pointSize = YapKeycapTypography.symbolPointSize(for: role)
        if isLandscape { pointSize *= YapKeycapTypography.landscapeScale }
        guard let mask = symbols.mask(
            named: name, pointSize: pointSize, weight: state.palette.fontWeight, scale: state.displayScale
        ) else {
            slot.icon.isHidden = true
            return
        }
        let scale = max(state.displayScale, 1)
        let size = CGSize(width: CGFloat(mask.width) / scale, height: CGFloat(mask.height) / scale)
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

    // MARK: What a theme adds

    /// Which of a theme's keycaps a key wears.
    static func roleStyle(for role: YapKeyRole, isAction: Bool, isShiftOn: Bool) -> YapKeycapRoleStyle {
        switch role {
        case .character, .blank: return .alpha
        case .space: return .space
        case .delete: return .delete
        case .return: return isAction ? .action : .modifier
        case .shift: return isShiftOn ? .activeModifier : .modifier
        case .layerToggle, .globe, .mic: return .modifier
        }
    }

    /// The images for a cap of these two fills, from the sculptor's cache. Nil when one
    /// could not be drawn, and the key falls back to a flat fill.
    private func sculptedCap(
        fill: UIColor, pressedFill: UIColor, state: YapKeycapRenderState
    ) -> (rest: YapKeycapImage, pressed: YapKeycapImage)? {
        let specs = Self.capSpecs(
            fill: fill, pressedFill: pressedFill, palette: state.palette, displayScale: state.displayScale
        )
        guard let rest = YapKeycapSculptor.shared.image(for: specs.rest),
              let pressed = YapKeycapSculptor.shared.image(for: specs.pressed) else { return nil }
        return (rest, pressed)
    }

    /// Blank's mark on F and J: a short dash low on the cap, where a real one has a ridge.
    private func showHomingMark(
        _ shows: Bool, in slot: Slot, face: CGRect, state: YapKeycapRenderState
    ) {
        guard shows else {
            slot.mark?.isHidden = true
            return
        }
        let mark = slot.mark ?? {
            let layer = YapStaticLayer()
            glyphContainer.addSublayer(layer)
            slot.mark = layer
            return layer
        }()
        let size = CGSize(width: 9, height: 2)
        mark.isHidden = false
        mark.cornerRadius = size.height / 2
        mark.backgroundColor = state.palette.homingMarkFill.cgColor
        mark.frame = CGRect(
            x: (face.midX - size.width / 2).rounded(toScale: state.displayScale),
            y: (face.midY + face.height * 0.2).rounded(toScale: state.displayScale),
            width: size.width, height: size.height
        )
    }

    /// Analog Orange's numerals: `1` to `0` in the corners of the top letter row.
    private func showCornerNumeral(
        _ numeral: String?, in slot: Slot, face: CGRect,
        state: YapKeycapRenderState, isLandscape: Bool
    ) {
        guard let numeral else {
            slot.corner?.isHidden = true
            return
        }
        let corner = slot.corner ?? {
            let layer = YapStaticTextLayer()
            layer.alignmentMode = .right
            layer.truncationMode = .none
            layer.isWrapped = false
            glyphContainer.addSublayer(layer)
            slot.corner = layer
            return layer
        }()
        let pointSize: CGFloat = isLandscape ? 8.5 : 9.5
        let font = state.palette.legendFont(ofSize: pointSize, weight: .medium)
        let lineHeight = ceil(font.lineHeight)
        corner.isHidden = false
        corner.contentsScale = state.displayScale
        corner.font = font as CTFont
        corner.fontSize = font.pointSize
        corner.foregroundColor = state.palette.cornerNumeralLabel.cgColor
        if (corner.string as? String) != numeral {
            corner.string = numeral
        }
        let width: CGFloat = 12
        corner.frame = CGRect(
            x: (face.maxX - width - 5).rounded(toScale: state.displayScale),
            y: (face.minY + 3.5).rounded(toScale: state.displayScale),
            width: width, height: lineHeight
        )
    }

    /// Analog Orange's lamp in the corner of Shift: lit while Shift is on.
    private func showLamp(
        _ shows: Bool, isLit: Bool, in slot: Slot, face: CGRect, state: YapKeycapRenderState
    ) {
        guard shows else {
            slot.lamp?.isHidden = true
            return
        }
        let lamp = slot.lamp ?? {
            let layer = YapStaticLayer()
            glyphContainer.addSublayer(layer)
            slot.lamp = layer
            return layer
        }()
        let side: CGFloat = 4
        lamp.isHidden = false
        lamp.cornerRadius = side / 2
        lamp.backgroundColor = (isLit ? state.palette.lampOnFill : state.palette.lampOffFill).cgColor
        lamp.frame = CGRect(
            x: (face.maxX - side - 7).rounded(toScale: state.displayScale),
            y: (face.minY + 7).rounded(toScale: state.displayScale),
            width: side, height: side
        )
    }
}

extension YapThemeColor {
    /// A UIKit color's four numbers, in sRGB. A color with none to give reads as clear.
    init(_ color: UIColor) {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        if color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
            self.init(red: Double(red), green: Double(green), blue: Double(blue), alpha: Double(alpha))
        } else {
            self.init(red: 0, green: 0, blue: 0, alpha: 0)
        }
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
