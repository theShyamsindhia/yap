import SwiftUI
import UIKit
import YapCore

// The keyboard as the Studio has it set, drawn while it is being set.
//
// Where the keys are comes from the keyboard's own `YapKeyLayoutEngine`, and what they are
// made of from `YapKeycapCraftConfig.variant`, so a choice is seen here as soon as it is made.
// It is a drawing and not the keyboard: nothing typed on it goes anywhere.

// MARK: - What Is Drawn

/// Something the preview acts out for a moment, because it cannot be seen on a keyboard that
/// is only lying there.
enum YapStudioDemo: Equatable {
    /// A key goes down: the callout, the ink.
    case press
    /// The microphone is live: the meter, the glow, the line on Space.
    case voice
    /// The keyboard by its red safelight.
    case safelight
}

/// Everything the preview is drawn from that does not change from frame to frame.
struct YapStudioLook: Equatable {
    var customization = YapKeyboardCustomization.default
    var theme = YapKeyboardThemeID.defaultTheme
    var isDark = false
    var trail = YapGlideTrailStyle.default
    var canvas = YapBlankCanvasMode.clean
    var showsNumberRow = false
    var wear = YapKeycapWear()
    var posture = YapVoiceKeyBlend.Posture.fullQwerty
    /// Today's Vibes colors, for the wash. The accent's own when there are none.
    var wash: [YapThemeColor] = []

    /// The layout with the number row, which is kept apart from the rest of it.
    var layoutOptions: YapKeyLayoutOptions {
        var options = customization.layoutOptions()
        if showsNumberRow {
            options.extraRows.insert(.pinned((1...9).map(String.init) + ["0"]), at: 0)
        }
        return options
    }
}

/// What does change from frame to frame.
struct YapStudioMoment {
    var time: TimeInterval = 0
    var pressed: YapKeyID?
    /// The key pressed last, and how long ago.
    var inked: (key: YapKeyID, age: TimeInterval)?
    var isListening = false
    var isSafelit = false
    /// Where a finger has been on the preview, oldest first.
    var finger: [(point: CGPoint, time: TimeInterval)] = []
    /// The preview slides a word by itself.
    var showsGlide = false
    var holdsStill = false
}

// MARK: - The Painter

struct YapStudioPainter {
    /// An iPhone 16 Pro, and a Pro Max for a deck that has to be that wide to be split.
    static let width: CGFloat = 402
    static let wideWidth: CGFloat = 440
    /// The word the preview slides. Every layout has its letters.
    private static let glideWord = ["v", "o", "i", "c", "e"]
    private static let glideDuration = 1.5
    private static let glideCycle = 2.6

    let look: YapStudioLook
    let variant: YapKeyboardThemeVariant
    let snapshot: YapKeyLayoutSnapshot
    let isSafelit: Bool

    init(look: YapStudioLook, width: CGFloat? = nil, isSafelit: Bool = false) {
        self.look = look
        self.isSafelit = isSafelit
        let options = look.layoutOptions
        variant = look.customization.craft.variant(theme: look.theme, isDark: look.isDark)
        snapshot = YapKeyLayoutEngine.layout(YapKeyLayoutRequest(
            availableWidth: width ?? (options.splitsDeck ? Self.wideWidth : Self.width), options: options
        ))
    }

    private var craft: YapKeycapCraftConfig { look.customization.craft }

    var size: CGSize {
        switch look.posture {
        case .fullQwerty: return CGSize(width: snapshot.size.width, height: snapshot.size.height + 6)
        case .reed: return CGSize(width: snapshot.size.width, height: 112)
        case .voiceOnly: return CGSize(width: snapshot.size.width, height: 212)
        }
    }

    // MARK: Colors

    func color(_ color: YapThemeColor) -> Color {
        let color = isSafelit ? YapDarkroomSchedule.safelit(color) : color
        return Color(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: color.alpha)
    }

    var trayColor: Color { color(variant.trayBackdrop) }

    // MARK: Drawing

    func draw(in context: inout GraphicsContext, moment: YapStudioMoment, trail: YapGlideTrailGeometry) {
        drawTray(in: &context)
        switch look.posture {
        case .fullQwerty:
            drawBar(in: &context, frame: snapshot.accessoryBarFrame, moment: moment)
            drawUnderglow(in: &context, moment: moment)
            drawCanvas(in: &context, moment: moment)
            for key in snapshot.keys { drawKey(key, in: &context, moment: moment) }
            drawTrail(in: &context, moment: moment, geometry: trail)
            drawCallout(in: &context, moment: moment)
        case .reed:
            drawBar(in: &context, frame: CGRect(x: 0, y: 2, width: size.width, height: 40), moment: moment)
            drawReed(in: &context)
        case .voiceOnly:
            drawVoicePad(in: &context, moment: moment)
        }
    }

    private func drawTray(in context: inout GraphicsContext) {
        let whole = CGRect(origin: .zero, size: size)
        context.fill(Path(whole), with: .color(trayColor))
        guard let frost = craft.seams.frostTint else { return }
        // More of the tray's own color as it is turned up, and more of the light behind it as
        // it is turned down.
        let veil = variant.trayIsDark ? YapThemeColor.white : YapThemeColor.white.mixed(with: variant.accent, 0.12)
        context.fill(Path(whole), with: .linearGradient(
            Gradient(colors: [color(veil.opacity((1 - frost) * 0.3)), color(veil.opacity(0))]),
            startPoint: .zero, endPoint: CGPoint(x: 0, y: whole.maxY)
        ))
    }

    // MARK: The bar

    /// The modules in their order, with every one of them having something to show.
    private func drawBar(in context: inout GraphicsContext, frame: CGRect, moment: YapStudioMoment) {
        let bar = look.customization.commandBar
        let everything = YapCommandBarLayout.Context(canUndo: true, hasMathResult: true, hasClipboard: true)
        let ink = color(variant.trayLabel(increaseContrast: false))
        let quiet = color(variant.traySecondaryLabel(increaseContrast: false))
        for place in bar.placements(in: everything, size: frame.size) {
            let rect = place.frame.offsetBy(dx: frame.minX, dy: frame.minY)
            switch place.module {
            case .suggestions:
                if moment.isListening {
                    drawInstrument(bar.waveform, in: rect.insetBy(dx: 14, dy: 7), context: &context, time: moment.time)
                } else {
                    drawSuggestions(in: rect, context: &context)
                }
            case .mic: drawMic(at: rect, context: &context, moment: moment)
            case .tapeUndo: symbol("arrow.uturn.backward", at: rect, size: 15, ink: ink, context: &context)
            case .snippets: symbol("text.badge.plus", at: rect, size: 15, ink: ink, context: &context)
            case .catchUp: symbol("clock.arrow.circlepath", at: rect, size: 15, ink: ink, context: &context)
            case .cursorNudge: symbol("arrow.left.and.right", at: rect, size: 15, ink: ink, context: &context)
            case .toneDial:
                let tone = look.customization.fusion.tone ?? .clean
                text(tone.title, at: CGPoint(x: rect.midX, y: rect.midY), font: .system(size: 12, weight: .semibold), ink: quiet, context: &context)
            case .mathResult:
                text("= 42", at: CGPoint(x: rect.midX, y: rect.midY), font: .system(size: 14, weight: .medium).monospacedDigit(), ink: ink, context: &context)
            case .clipboardPeek:
                symbol("doc.on.clipboard", at: rect, size: 14, ink: quiet, context: &context)
            }
        }
    }

    private func drawSuggestions(in rect: CGRect, context: inout GraphicsContext) {
        let words = ["Yap", "keyboard", "yours"]
        let cell = rect.width / CGFloat(words.count)
        let ink = color(variant.trayLabel(increaseContrast: false))
        let quiet = color(variant.candidateLabel(increaseContrast: false))
        for (index, word) in words.enumerated() {
            let area = CGRect(x: rect.minX + CGFloat(index) * cell, y: rect.minY, width: cell, height: rect.height)
                .insetBy(dx: 3, dy: 7)
            let isMain = index == 1
            let shown = craft.suggestionDress.display(word)
            let center = CGPoint(x: area.midX, y: area.midY)
            switch craft.suggestionDress {
            case .pills:
                if isMain { context.fill(Path(roundedRect: area, cornerRadius: area.height / 2), with: .color(ink.opacity(0.1))) }
                text(shown, at: center, font: .system(size: 15), ink: isMain ? ink : quiet, context: &context, fitting: area.width - 8)
            case .underlines:
                text(shown, at: center, font: .system(size: 15), ink: isMain ? ink : quiet, context: &context, fitting: area.width - 8)
                let line = CGRect(x: area.midX - 18, y: area.maxY - 3, width: 36, height: isMain ? 2 : 1)
                context.fill(Path(line), with: .color(isMain ? color(variant.accent) : quiet.opacity(0.4)))
            case .embossedLabelMaker:
                let tape = area.insetBy(dx: 1, dy: 3)
                context.fill(Path(roundedRect: tape, cornerRadius: 2), with: .color(color(isMain ? YapThemeColor(0xB3261E) : YapThemeColor(0x22252B))))
                text(shown, at: center, font: .system(size: 12, weight: .bold, design: .monospaced), ink: .white, context: &context, fitting: tape.width - 6)
            }
        }
    }

    private func drawMic(at rect: CGRect, context: inout GraphicsContext, moment: YapStudioMoment) {
        let phase: YapKeyboardVoicePhase = moment.isListening ? .listening(hold: false) : .ready
        let level = Self.voiceLevel(at: moment.time)
        let side = min(rect.width, rect.height, 34)
        let disc = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
        let ink = color(variant.trayLabel(increaseContrast: false))
        let material = craft.artisans.mic
        if material != .none { drawArtisan(material, in: disc, radius: side / 2, context: &context) }
        guard let personality = look.customization.fusion.micCap else {
            let live = moment.isListening
            if live { context.fill(Path(ellipseIn: disc), with: .color(color(YapThemeColor(0xFF6B2C)))) }
            symbol("mic.fill", at: disc, size: 15, ink: live ? .white : ink, context: &context)
            return
        }
        let lamp = personality.lamp(phase: phase, level: level)
        switch personality {
        case .recButton:
            context.stroke(Path(ellipseIn: disc.insetBy(dx: 2, dy: 2)), with: .color(ink.opacity(0.35)), lineWidth: 1.5)
            let red = YapThemeColor(0xE5342B).mixed(with: .black, 0.25 * (1 - lamp))
            context.fill(Path(ellipseIn: disc.insetBy(dx: 7, dy: 7)), with: .color(color(red)))
        case .shutterRelease:
            context.fill(Path(ellipseIn: disc.insetBy(dx: 2, dy: 2)), with: .linearGradient(
                Gradient(colors: [color(YapThemeColor(0xF0F1F3)), color(YapThemeColor(0x9A9DA3))]),
                startPoint: CGPoint(x: disc.midX, y: disc.minY), endPoint: CGPoint(x: disc.midX, y: disc.maxY)
            ))
            context.stroke(
                Path(ellipseIn: disc.insetBy(dx: 7, dy: 7)),
                with: .color(lamp > 0 ? color(YapThemeColor(0xE5342B)).opacity(lamp + 0.3) : .black.opacity(0.25)), lineWidth: 1.5
            )
        case .warmthLampRing:
            let warm = color(YapThemeColor(0xFFA24A))
            context.stroke(Path(ellipseIn: disc.insetBy(dx: 2, dy: 2)), with: .color(warm.opacity(0.2 + 0.8 * lamp)), lineWidth: 3)
            symbol("mic.fill", at: disc, size: 13, ink: ink, context: &context)
        }
    }

    // MARK: Behind the keys

    private func drawUnderglow(in context: inout GraphicsContext, moment: YapStudioMoment) {
        guard moment.isListening, let glow = craft.underglow.glow(
            phase: .listening(hold: false), isDark: variant.trayIsDark, time: moment.time,
            level: Self.voiceLevel(at: moment.time), reducesMotion: moment.holdsStill
        ) else { return }
        let deck = snapshot.deckFrame
        context.fill(Path(deck), with: .radialGradient(
            Gradient(colors: [color(glow.color.opacity(glow.intensity * 0.9)), color(glow.color.opacity(0))]),
            center: CGPoint(x: deck.midX, y: deck.maxY - 20), startRadius: 0, endRadius: deck.width * 0.62
        ))
    }

    /// The letters' part of the deck: what a blank keyboard leaves open.
    private var openSpace: CGRect {
        snapshot.keys.filter(\.isLetter).reduce(CGRect.null) { $0.union($1.visualFrame) }
    }

    private func drawCanvas(in context: inout GraphicsContext, moment: YapStudioMoment) {
        guard variant.hidesLetterLegends, look.canvas != .clean else { return }
        let frame = openSpace
        guard !frame.isNull else { return }
        drawCanvasMode(look.canvas, in: frame, context: &context, time: moment.time, isLive: moment.isListening)
    }

    /// One of the canvas modes, also for the cards it is chosen from. `emphasis` makes what is
    /// meant to be hardly there visible at the size of a card.
    func drawCanvasMode(
        _ mode: YapBlankCanvasMode, in frame: CGRect, context: inout GraphicsContext, time: TimeInterval,
        isLive: Bool, emphasis: Double = 1
    ) {
        let ink = color(variant.alpha.legend.opacity(1))
        let strength = min((isLive ? mode.liveOpacity : mode.restOpacity) * emphasis, 1)
        func path(_ points: [CGPoint], closed: Bool = false) -> Path {
            var path = Path()
            path.addLines(points.map { CGPoint(x: frame.minX + $0.x, y: frame.minY + $0.y) })
            if closed { path.closeSubpath() }
            return path
        }
        switch mode {
        case .clean:
            break
        case .voiceWave:
            let points = YapBlankCanvasGeometry.wave(
                in: frame.size, level: isLive ? Self.voiceLevel(at: time) : (emphasis > 1 ? 0.35 : 0), phase: isLive ? time * 7 : 1
            )
            context.stroke(path(points), with: .color((isLive ? color(YapThemeColor(0xFF6B2C)) : ink).opacity(strength)), lineWidth: 1)
        case .topographic:
            context.drawLayer { layer in
                layer.clip(to: Path(frame))
                for contour in YapBlankCanvasGeometry.contours(in: frame.size) {
                    layer.stroke(path(contour, closed: true), with: .color(ink.opacity(strength)), lineWidth: 0.75)
                }
            }
        case .vibesWash:
            let colors = look.wash.isEmpty ? [variant.accent] : look.wash
            for (index, wash) in colors.prefix(3).enumerated() {
                // As the keyboard places them: each has faded out by the edge of its own part, so
                // there is no line where the wash ends.
                let part = colors.count == 1 ? CGRect(x: 0, y: 0, width: 1, height: 1) : [
                    CGRect(x: 0, y: 0, width: 0.68, height: 1), CGRect(x: 0.32, y: 0, width: 0.68, height: 1),
                    CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.8)
                ][index]
                var stretched = context
                stretched.translateBy(x: frame.minX + frame.width * part.midX, y: frame.minY + frame.height * part.midY)
                stretched.scaleBy(x: frame.width * part.width / 2, y: frame.height * part.height / 2)
                stretched.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)), with: .radialGradient(
                    Gradient(colors: [color(wash.opacity(strength)), color(wash.opacity(strength / 2)), color(wash.opacity(0))]),
                    center: .zero, startRadius: 0, endRadius: 1
                ))
            }
        case .minimalClock:
            let clock = YapBlankCanvasClock(), now = Date()
            text(clock.timeText(now), at: CGPoint(x: frame.midX, y: frame.midY - frame.height * 0.14),
                 font: .system(size: frame.height * 0.32, weight: .thin).monospacedDigit(), ink: ink.opacity(strength), context: &context)
            text(clock.dayText(now), at: CGPoint(x: frame.midX, y: frame.midY + frame.height * 0.2),
                 font: .system(size: max(frame.height * 0.09, 6), weight: .medium), ink: ink.opacity(strength), context: &context, fitting: frame.width - 8)
        case .rhythmPulse:
            let count = 9, pitch = min(14, frame.width / 11)
            for index in 0..<count {
                let distance = abs(index - count / 2)
                let lit = isLive || emphasis > 1 ? max(0, 1 - Double(distance) * 0.24) : 0
                let opacity = (mode.restOpacity + (mode.liveOpacity - mode.restOpacity) * lit) * emphasis
                let x = frame.midX + CGFloat(index - count / 2) * pitch
                let height = min(12, frame.height * 0.3)
                context.fill(
                    Path(roundedRect: CGRect(x: x - 0.75, y: frame.minY + frame.height * 0.62 - height / 2, width: 1.5, height: height), cornerRadius: 0.75),
                    with: .color(ink.opacity(min(opacity, 1)))
                )
            }
        }
    }

    // MARK: Keys

    private func role(of key: YapKeySpec) -> YapKeycapRoleStyle {
        switch key.role {
        case .character: return .alpha
        case .space: return .space
        case .delete: return .delete
        case .return: return variant.accentsPlainReturn ? .action : .modifier
        case .shift, .layerToggle, .globe, .mic, .blank: return .modifier
        }
    }

    /// Counted from the first row of letters: the rows over them are less than 0.
    private func letterRow(of key: YapKeySpec) -> Int { key.row - (snapshot.rows.count - 4) }

    func drawKey(_ key: YapKeySpec, in context: inout GraphicsContext, moment: YapStudioMoment) {
        guard key.role != .blank || key.action != nil else { return }
        let isPressed = moment.pressed == key.id
        let role = role(of: key)
        var frame = key.visualFrame
        if isPressed { frame.origin.y += craft.callout.keyTravel }
        let finish = variant.finish(role)
        let material = craft.artisans.material(for: key.role)

        if key.role == .mic {
            drawCap(in: frame, finish: finish, isPressed: isPressed, letterRow: 1, context: &context)
            let mic = CGRect(x: frame.midX - 22, y: frame.midY - 22, width: 44, height: 44)
            drawMic(at: mic, context: &context, moment: moment)
            return
        }
        if !(variant.hidesKeycaps && role == .alpha && !isPressed) {
            drawCap(in: frame, finish: finish, isPressed: isPressed, letterRow: letterRow(of: key), context: &context)
        }
        if material != .none {
            drawArtisan(material, in: frame, radius: min(CGFloat(variant.cornerRadius), frame.height / 2), context: &context)
        }
        if craft.patinaEnabled, key.role == .character || key.role == .space {
            drawShine(shine(of: key), in: frame, context: &context)
        }
        let legend = material == .none ? finish.legend : Self.legend(on: material)
        if key.isLetter {
            drawLetter(key, in: frame, ink: legend, isPressed: isPressed, context: &context, moment: moment)
        } else {
            drawFunction(key, in: frame, ink: material == .none ? variant.functionLegend(role, increaseContrast: false) : legend, context: &context, moment: moment)
        }
    }

    /// A keycap by itself, also for the tiles the shapes are chosen from.
    func drawCap(in frame: CGRect, finish: YapKeycapFinish, isPressed: Bool, letterRow: Int, context: inout GraphicsContext) {
        let fill = isPressed ? finish.pressedFill : finish.fill
        let radius = min(CGFloat(variant.cornerRadius), min(frame.width, frame.height) / 2)
        let cap = Path(roundedRect: frame, cornerRadius: radius, style: .continuous)
        func vertical(_ colors: [YapThemeColor], in rect: CGRect) -> GraphicsContext.Shading {
            .linearGradient(
                Gradient(colors: colors.map(color)), startPoint: CGPoint(x: rect.midX, y: rect.minY),
                endPoint: CGPoint(x: rect.midX, y: rect.maxY)
            )
        }
        let isPale = YapKeycapDishTop.isPale(fill)
        switch variant.surface {
        case .flatGlass:
            if fill.alpha > 0.9 {
                context.fill(cap.offsetBy(dx: 0, dy: 1), with: .color(.black.opacity(0.22)))
            }
            context.fill(cap, with: .color(color(fill)))
        case .sculptedBevel:
            context.fill(cap.offsetBy(dx: 0, dy: isPressed ? 0.5 : 2), with: .color(color(fill.darkened(isPale ? 0.28 : 0.5).opacity(1))))
            context.fill(cap, with: vertical([fill.lightened(isPale ? 0.5 : 0.16), fill.darkened(0.1)], in: frame))
            let dish = frame.insetBy(dx: 2, dy: 2)
            context.fill(
                Path(roundedRect: dish, cornerRadius: max(radius - 2, 0), style: .continuous),
                with: vertical([fill.darkened(0.03), fill.lightened(isPale ? 0.35 : 0.06)], in: dish)
            )
        case .pbtDish:
            context.fill(cap.offsetBy(dx: 0, dy: isPressed ? 0 : 1), with: .color(.black.opacity(0.35)))
            context.fill(cap, with: vertical([fill.darkened(isPale ? 0.08 : 0.12), fill.darkened(isPale ? 0.2 : 0.4)], in: frame))
            let top = CGRect(x: frame.minX + 3, y: frame.minY + 1.5, width: max(frame.width - 6, 1), height: max(frame.height - 9, 1))
            let dish = YapKeycapDishTop(fill: fill)
            context.fill(
                Path(roundedRect: top, cornerRadius: max(radius - 1.5, 0), style: .continuous),
                with: vertical([dish.upper, dish.lower], in: top)
            )
        case .hairline:
            context.fill(cap, with: .color(color(fill)))
            let stroke = variant.stroke ?? finish.legend.opacity(0.28)
            context.stroke(
                Path(roundedRect: frame.insetBy(dx: 0.375, dy: 0.375), cornerRadius: radius, style: .continuous),
                with: .color(color(stroke)), lineWidth: 0.75
            )
        }
        // A cap that leans takes the light on one edge and loses it on the other.
        let lean = craft.rowSculpt.shading(letterRow: letterRow)
        guard abs(lean) > 0.01, !(variant.hidesKeycaps && fill.alpha == 0) else { return }
        let light = Color.white.opacity(0.34 * abs(lean)), shade = Color.black.opacity(0.26 * abs(lean))
        context.fill(cap, with: .linearGradient(
            Gradient(colors: lean > 0 ? [light, .clear, shade] : [shade, .clear, light]),
            startPoint: CGPoint(x: frame.midX, y: frame.minY), endPoint: CGPoint(x: frame.midX, y: frame.maxY)
        ))
    }

    // MARK: Legends

    private func font(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        guard let pack = craft.legendFont else {
            return .system(size: size, weight: weight, design: variant.legendDesign == .monospaced ? .monospaced : .default)
        }
        if let name = pack.fontName { return .custom(name, fixedSize: size * pack.sizeFactor) }
        let design: Font.Design
        switch pack {
        case .system, .condensedDIN: design = .default
        case .monospaced: design = .monospaced
        case .rounded: design = .rounded
        case .serif: design = .serif
        }
        return .system(size: size, weight: weight, design: design)
    }

    private var shape: YapKeycapProfile {
        craft.profile ?? YapKeycapProfile.allCases.first { $0.surface == variant.surface } ?? .flatGlass
    }

    private func drawLetter(
        _ key: YapKeySpec, in frame: CGRect, ink: YapThemeColor, isPressed: Bool,
        context: inout GraphicsContext, moment: YapStudioMoment
    ) {
        guard let letter = key.output else { return }
        guard variant.showsLegend(forCharacterLabel: letter) else {
            // The marks go under the index fingers, whichever letters are there.
            guard look.customization.layout.alphaLayout.homingKeys.contains(letter) else { return }
            let mark = color(variant.homingMark(increaseContrast: false))
            switch variant.homingMarkShape {
            case .dot:
                context.fill(Path(ellipseIn: CGRect(x: frame.midX - 2, y: frame.midY - 2, width: 4, height: 4)), with: .color(mark))
            case .dash, .hairline:
                let height: CGFloat = variant.homingMarkShape == .dash ? 2 : 1
                context.fill(Path(CGRect(x: frame.midX - 6, y: frame.maxY - 9, width: 12, height: height)), with: .color(mark))
            }
            return
        }
        let style = (craft.legendStyle ?? .centered).resolved(for: shape)
        let printed: (text: String, scale: Double) = craft.caseBehavior?.legend(for: letter, isShifted: false)
            ?? (variant.printedLegend(for: letter), 1)
        let opacity = style == .graduatedBlank ? fade(of: letter) : 1
        let point = CGPoint(x: frame.minX + frame.width * style.anchor.x, y: frame.minY + frame.height * style.anchor.y)
        // The front wall is in the shade: what is printed there is a step lighter or darker.
        let size = 22.5 * style.scale * printed.scale
        let legend = Font.Weight.regular
        text(printed.text, at: point, font: font(size, weight: variant.usesMediumLegends ? .medium : legend),
             ink: color(ink).opacity(opacity), context: &context)

        if let inked = moment.inked, inked.key == key.id {
            let strength = craft.reactiveInk.intensity(at: inked.age)
            if strength > 0 {
                context.drawLayer { layer in
                    layer.addFilter(.blur(radius: craft.reactiveInk == .inkBleed ? 1 + 3 * strength : 4))
                    layer.opacity = strength
                    var glow = layer
                    text(printed.text, at: point, font: font(size, weight: .semibold),
                         ink: craft.reactiveInk == .inkBleed ? color(ink) : color(variant.accent), context: &glow)
                }
            }
        }
        drawSubLegend(for: letter, in: frame, ink: ink, isPressed: isPressed, context: &context)
    }

    private func drawSubLegend(for letter: String, in frame: CGRect, ink: YapThemeColor, isPressed: Bool, context: inout GraphicsContext) {
        let alpha = look.customization.layout.alphaLayout
        let mark: String?
        if let density = craft.subLegends {
            mark = density.isShown(isHeld: isPressed) ? alpha.flickSymbol(for: letter) : nil
        } else {
            mark = variant.showsTopRowNumerals ? alpha.topRowNumeral(for: letter) : nil
        }
        guard let mark else { return }
        text(mark, at: CGPoint(x: frame.maxX - 7.5, y: frame.minY + 8.5), font: font(9, weight: .medium),
             ink: color(ink).opacity(0.6), context: &context)
    }

    private func drawFunction(
        _ key: YapKeySpec, in frame: CGRect, ink: YapThemeColor, context: inout GraphicsContext, moment: YapStudioMoment
    ) {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        switch key.role {
        case .shift: symbol("shift", at: frame, size: 17, ink: color(ink), context: &context)
        case .delete: symbol("delete.left", at: frame, size: 17, ink: color(ink), context: &context)
        case .globe: symbol("globe", at: frame, size: 17, ink: color(ink), context: &context)
        case .return: symbol("return", at: frame, size: 16, ink: color(ink), context: &context)
        case .layerToggle: text(key.label, at: center, font: font(16), ink: color(ink), context: &context)
        case .space:
            let engraved = craft.spacebar
            if let legend = engraved.legend(language: Locale.current.identifier) {
                text(legend, at: center, font: font(13), ink: color(ink).opacity(0.7), context: &context, fitting: frame.width - 12)
            }
            let phase: YapKeyboardVoicePhase = moment.isListening ? .listening(hold: false) : .ready
            if let share = engraved.hairline(level: Self.voiceLevel(at: moment.time), phase: phase) {
                let line = CGRect(x: frame.midX - frame.width * share / 2, y: frame.midY - 0.75, width: frame.width * share, height: 1.5)
                context.fill(Path(roundedRect: line, cornerRadius: 0.75), with: .color(moment.isListening ? color(YapThemeColor(0xFF6B2C)) : color(ink).opacity(0.5)))
            }
        case .character:
            let label = key.output ?? key.label
            text(label, at: center, font: font(label.count > 1 ? 13 : 20), ink: color(ink), context: &context, fitting: frame.width - 4)
        case .blank:
            guard let action = key.action else { return }
            if let name = action.studioSymbol {
                symbol(name, at: frame, size: 15, ink: color(ink), context: &context)
            } else {
                text(action.label, at: center, font: font(13), ink: color(ink), context: &context, fitting: frame.width - 4)
            }
        case .mic: break
        }
    }

    // MARK: Wear

    /// How often each letter is typed in English, against the most common. What the keys are
    /// shown worn by before this iPhone has counted any of its own.
    private static let usage: [String: Double] = [
        "e": 1, "t": 0.72, "a": 0.65, "o": 0.6, "i": 0.56, "n": 0.54, "s": 0.5, "h": 0.49, "r": 0.48, "d": 0.34,
        "l": 0.32, "c": 0.22, "u": 0.22, "m": 0.19, "w": 0.19, "f": 0.18, "g": 0.16, "y": 0.16, "p": 0.15, "b": 0.12,
        "v": 0.08, "k": 0.06, "j": 0.01, "x": 0.01, "q": 0.01, "z": 0.01
    ]

    private func shine(of key: YapKeySpec) -> Double {
        if look.wear.patina.counts.isEmpty {
            return key.role == .space ? 0.9 : Self.usage[key.output ?? ""] ?? 0
        }
        var patina = look.wear.patina
        patina.isEnabled = true
        return patina.shine(for: key.role == .space ? "space" : key.output ?? "")
    }

    private func fade(of letter: String) -> Double {
        guard look.wear.accuracy.records.isEmpty else {
            return YapGraduatedBlankCalculator.opacity(for: look.wear.accuracy.record(for: letter))
        }
        return 1 - min((Self.usage[letter] ?? 0) * 1.5, 0.94)
    }

    private func drawShine(_ shine: Double, in frame: CGRect, context: inout GraphicsContext) {
        guard shine > 0.02 else { return }
        let spot = CGRect(
            x: frame.midX - min(frame.width * 0.42, 60), y: frame.minY + frame.height * 0.1,
            width: min(frame.width * 0.84, 120), height: frame.height * 0.62
        )
        context.drawLayer { layer in
            layer.clip(to: Path(roundedRect: frame, cornerRadius: CGFloat(variant.cornerRadius), style: .continuous))
            layer.fill(Path(ellipseIn: spot), with: .radialGradient(
                Gradient(colors: [
                    Color.white.opacity((YapKeycapDishTop.isPale(variant.alpha.fill) ? 0.85 : 0.3) * shine), .white.opacity(0)
                ]),
                center: CGPoint(x: spot.midX, y: spot.midY), startRadius: 0, endRadius: spot.width / 2
            ))
        }
    }

    // MARK: Artisans

    private static func legend(on material: YapArtisanMaterial) -> YapThemeColor {
        switch material {
        case .none, .shutterButton: return YapThemeColor(0x33363B)
        case .knurledBrass: return YapThemeColor(0x3A2A08)
        case .resin: return .white
        }
    }

    func drawArtisan(_ material: YapArtisanMaterial, in frame: CGRect, radius: CGFloat, context: inout GraphicsContext) {
        let cap = Path(roundedRect: frame, cornerRadius: radius, style: .continuous)
        func across(_ colors: [UInt32]) -> GraphicsContext.Shading {
            .linearGradient(
                Gradient(colors: colors.map { color(YapThemeColor($0)) }),
                startPoint: CGPoint(x: frame.minX, y: frame.minY), endPoint: CGPoint(x: frame.maxX, y: frame.maxY)
            )
        }
        switch material {
        case .none: break
        case .knurledBrass:
            context.fill(cap, with: across([0xF3D98B, 0xC79A3B, 0xE9C76E, 0xA87A24]))
            context.drawLayer { layer in
                layer.clip(to: cap)
                var knurl = Path()
                for x in stride(from: frame.minX - frame.height, to: frame.maxX, by: 4) {
                    knurl.move(to: CGPoint(x: x, y: frame.maxY))
                    knurl.addLine(to: CGPoint(x: x + frame.height, y: frame.minY))
                    knurl.move(to: CGPoint(x: x, y: frame.minY))
                    knurl.addLine(to: CGPoint(x: x + frame.height, y: frame.maxY))
                }
                layer.stroke(knurl, with: .color(.black.opacity(0.14)), lineWidth: 0.6)
            }
        case .resin:
            context.fill(cap, with: across([0x1B5F6B, 0x3FA7A0, 0x7C5BB0, 0x2B3F7A]))
            context.fill(
                Path(roundedRect: CGRect(x: frame.minX + 2, y: frame.minY + 2, width: frame.width - 4, height: frame.height * 0.36), cornerRadius: max(radius - 2, 0)),
                with: .color(.white.opacity(0.22))
            )
        case .shutterButton:
            context.fill(cap, with: across([0xF4F5F6, 0xB9BCC1, 0xE3E5E8, 0x8F9298]))
            let ring = CGRect(x: frame.midX - 13, y: frame.midY - 13, width: 26, height: 26)
            context.stroke(Path(ellipseIn: ring), with: .color(.black.opacity(0.22)), lineWidth: 1)
        }
        context.stroke(cap, with: .color(.white.opacity(0.35)), lineWidth: 0.5)
    }

    // MARK: Callout

    func drawCallout(in context: inout GraphicsContext, moment: YapStudioMoment) {
        guard let id = moment.pressed, let key = snapshot.key(id), key.isLetter, craft.callout.showsCallout,
              variant.showsCallout(forLabel: key.label), let letter = key.output else { return }
        let cap = key.visualFrame
        let shown = craft.caseBehavior?.legend(for: letter, isShifted: false).text ?? variant.printedLegend(for: letter)
        let side: CGFloat = 46
        let x = min(max(cap.midX, side / 2 + 4), snapshot.size.width - side / 2 - 4)
        let bubble = CGRect(x: x - side / 2, y: max(cap.minY - side - 4, 2), width: side, height: side)
        let center = CGPoint(x: bubble.midX, y: bubble.midY)
        var shadowed = context
        shadowed.addFilter(.shadow(color: .black.opacity(0.28), radius: 5, y: 2))
        let fill = color(variant.alpha.fill.composited(over: variant.trayBackdrop))
        switch craft.callout {
        case .noneDeepTravel: break
        case .balloon:
            shadowed.fill(Path(roundedRect: bubble, cornerRadius: 12, style: .continuous), with: .color(fill))
            text(shown, at: center, font: font(30), ink: color(variant.alpha.legend), context: &context)
        case .roundLoupe:
            shadowed.fill(Path(ellipseIn: bubble), with: .color(fill))
            context.stroke(Path(ellipseIn: bubble.insetBy(dx: 1, dy: 1)), with: .color(color(variant.alpha.legend).opacity(0.3)), lineWidth: 2)
            text(shown, at: center, font: font(28), ink: color(variant.alpha.legend), context: &context)
        case .splitFlap:
            shadowed.fill(Path(roundedRect: bubble, cornerRadius: 5), with: .color(color(YapThemeColor(0x1C1D20))))
            text(shown.uppercased(), at: center, font: .system(size: 30, weight: .semibold), ink: color(YapThemeColor(0xF4EFE3)), context: &context)
            context.fill(Path(CGRect(x: bubble.minX, y: bubble.midY - 0.75, width: bubble.width, height: 1.5)), with: .color(.black))
        case .nixie:
            shadowed.fill(Path(roundedRect: bubble, cornerRadius: 16, style: .continuous), with: .color(color(YapThemeColor(0x1A100B))))
            let glow = color(YapThemeColor(0xFF7A2E))
            context.drawLayer { layer in
                layer.addFilter(.blur(radius: 5))
                var soft = layer
                text(shown, at: center, font: .system(size: 30, weight: .light), ink: glow, context: &soft)
            }
            text(shown, at: center, font: .system(size: 30, weight: .thin), ink: color(YapThemeColor(0xFFC58F)), context: &context)
        }
    }

    // MARK: The trail

    private var glidePlaces: [CGPoint] {
        Self.glideWord.compactMap { letter in
            snapshot.key(typing: letter).map { CGPoint(x: $0.visualFrame.midX, y: $0.visualFrame.midY) }
        }
    }

    /// The place `share` of the way through the word, on a curve through its letters.
    private static func place(_ share: Double, along points: [CGPoint]) -> CGPoint {
        let position = min(max(share, 0), 1) * Double(points.count - 1)
        let index = min(Int(position), points.count - 2)
        let t = CGFloat(position - Double(index))
        let p1 = points[index], p2 = points[index + 1]
        let p0 = index > 0 ? points[index - 1] : p1
        let p3 = index + 2 < points.count ? points[index + 2] : p2
        func curve(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
            0.5 * (2 * b + (c - a) * t + (2 * a - 5 * b + 4 * c - d) * t * t + (3 * b - a - 3 * c + d) * t * t * t)
        }
        return CGPoint(x: curve(p0.x, p1.x, p2.x, p3.x), y: curve(p0.y, p1.y, p2.y, p3.y))
    }

    private func drawTrail(in context: inout GraphicsContext, moment: YapStudioMoment, geometry: YapGlideTrailGeometry) {
        geometry.reset()
        geometry.lifetime = look.trail.lifetime
        geometry.reducesMotion = moment.holdsStill
        let now: TimeInterval
        if moment.finger.count > 1 {
            now = moment.time
            for sample in moment.finger where now - sample.time <= geometry.lifetime * 1.2 {
                geometry.append(sample.point, at: sample.time)
            }
        } else if moment.showsGlide {
            let places = glidePlaces
            guard places.count == Self.glideWord.count else { return }
            // Far enough along to be seen whole when it does not move.
            now = moment.holdsStill ? 1.05 : moment.time.truncatingRemainder(dividingBy: Self.glideCycle)
            let life = geometry.lifetime
            guard now <= Self.glideDuration + life else { return }
            func share(_ time: TimeInterval) -> Double { min(time / Self.glideDuration, 1) }
            for time in stride(from: max(0, now - life), through: min(now, Self.glideDuration), by: 1.0 / 100) {
                geometry.append(Self.place(share(time), along: places), at: time)
            }
            if craft.glideTrailNodes { drawNodes(at: places, share: share(now), context: &context) }
        } else {
            return
        }
        geometry.update(style: look.trail, now: now)
        draw(geometry, in: &context)
    }

    /// A ring opens at each letter as the finger comes to it.
    private func drawNodes(at places: [CGPoint], share: Double, context: inout GraphicsContext) {
        let ink = color(variant.accent)
        for (index, place) in places.enumerated() {
            let age = (share - Double(index) / Double(places.count - 1)) / 0.35
            guard age >= 0, age < 1 else { continue }
            let radius = 5 + 10 * age
            context.stroke(
                Path(ellipseIn: CGRect(x: place.x - radius, y: place.y - radius, width: 2 * radius, height: 2 * radius)),
                with: .color(ink.opacity(0.7 * (1 - age))), lineWidth: 1.5
            )
        }
    }

    /// The trail as `YapGlideTrailGeometry` has it, in the colors the keyboard gives it.
    func draw(_ geometry: YapGlideTrailGeometry, in context: inout GraphicsContext) {
        let style = look.trail
        let palette = YapGlideTrailPalette(
            color: style.color, accent: variant.glideTrail(increaseContrast: false),
            cap: variant.legendBackdrop(.alpha, increaseContrast: false), isDark: variant.isDark
        )
        func polygon(_ points: [CGPoint]) -> Path {
            var path = Path()
            path.addLines(points)
            path.closeSubpath()
            return path
        }
        context.drawLayer { layer in
            layer.opacity = style.renderedOpacity
            if style.shape.edgeSoftness > 0 { layer.addFilter(.blur(radius: style.shape.edgeSoftness)) }
            if style.shape.isContinuous {
                let isLaser = style.shape == .laser
                if palette.ramp.count == 1 {
                    let ink = color(palette.ramp[0])
                    layer.fill(polygon(geometry.outline), with: .color(isLaser ? ink.opacity(YapGlideTrailGeometry.laserGlowAlpha) : ink))
                    if isLaser { layer.fill(polygon(geometry.core), with: .color(ink)) }
                } else {
                    let nodes = geometry.nodes
                    for index in nodes.indices.dropFirst() {
                        var step = Path()
                        step.move(to: nodes[index - 1].center)
                        step.addLine(to: nodes[index].center)
                        let ink = color(palette.color(for: nodes[index]))
                        layer.stroke(step, with: .color(ink), style: StrokeStyle(
                            lineWidth: max(nodes[index].halfWidth * (isLaser ? 0.8 : 2), 0.5), lineCap: .round
                        ))
                    }
                }
            } else {
                for mark in geometry.marks {
                    var line = Path()
                    line.move(to: mark.start)
                    line.addLine(to: CGPoint(x: mark.end.x + 0.01, y: mark.end.y))
                    layer.stroke(line, with: .color(color(palette.color(for: mark.node)).opacity(mark.alpha)), style: StrokeStyle(
                        lineWidth: 2 * mark.halfWidth, lineCap: .round
                    ))
                }
            }
        }
    }

    // MARK: Reed and Voice-Only

    /// Reed: the letters stay over one another where the thumb knows them, in one row's height.
    private func drawReed(in context: inout GraphicsContext) {
        let strip = CGRect(x: 6, y: 46, width: size.width - 12, height: 60)
        drawCap(in: strip, finish: variant.alpha.fill.alpha == 0 ? variant.modifier : variant.alpha, isPressed: false, letterRow: 1, context: &context)
        let ink = color(variant.alpha.legend)
        for tier in 1...2 {
            let y = strip.minY + CGFloat(tier) * 20
            context.fill(Path(CGRect(x: strip.minX + 10, y: y - 0.25, width: strip.width - 20, height: 0.5)), with: .color(ink.opacity(0.1)))
        }
        for key in snapshot.keys where key.isLetter {
            guard let letter = key.output, variant.showsLegend(forCharacterLabel: letter) else { continue }
            let shown = craft.caseBehavior?.legend(for: letter, isShifted: false).text ?? variant.printedLegend(for: letter)
            text(shown, at: CGPoint(x: key.visualFrame.midX, y: strip.minY + 10 + CGFloat(letterRow(of: key)) * 20),
                 font: font(13, weight: .medium), ink: ink, context: &context)
        }
    }

    private func drawVoicePad(in context: inout GraphicsContext, moment: YapStudioMoment) {
        let pad = CGRect(x: 10, y: 10, width: size.width - 20, height: 142)
        let ink = color(variant.trayLabel(increaseContrast: false))
        context.fill(Path(roundedRect: pad, cornerRadius: 22, style: .continuous), with: .color(ink.opacity(0.06)))
        drawInstrument(
            look.customization.commandBar.waveform, in: CGRect(x: pad.midX - 80, y: pad.maxY - 48, width: 160, height: 30),
            context: &context, time: moment.time, isListening: moment.isListening
        )
        drawMic(at: CGRect(x: pad.midX - 24, y: pad.minY + 26, width: 48, height: 48), context: &context, moment: moment)
        var x: CGFloat = 6
        for (label, share, role) in [
            (",", 0.11, YapKeycapRoleStyle.alpha), ("?", 0.11, .alpha), ("space", 0.44, .space), ("return", 0.17, .action), ("delete", 0.17, .delete)
        ] {
            let width = (size.width - 12 - 4 * 6) * share
            let frame = CGRect(x: x, y: 162, width: width, height: 43)
            let role = role == .action && !variant.accentsPlainReturn ? .modifier : role
            let finish = variant.finish(role)
            drawCap(in: frame, finish: finish, isPressed: false, letterRow: 3, context: &context)
            switch label {
            case "return": symbol("return", at: frame, size: 16, ink: color(finish.legend), context: &context)
            case "delete": symbol("delete.left", at: frame, size: 17, ink: color(finish.legend), context: &context)
            case "space": break
            default: text(label, at: CGPoint(x: frame.midX, y: frame.midY), font: font(20), ink: color(finish.legend), context: &context)
            }
            x += width + 6
        }
    }

    // MARK: Instruments

    /// A voice that is not there: rises and falls as one does.
    static func voiceLevel(at time: TimeInterval) -> Double {
        let time = time.truncatingRemainder(dividingBy: 1_000)
        return min(max(0.48 + 0.3 * sin(time * 5.3) * sin(time * 1.9) + 0.18 * sin(time * 11.7), 0.05), 1)
    }

    /// One of the voice meters. `nil` is the waveform the bar has always had.
    func drawInstrument(
        _ instrument: YapWaveformInstrument?, in rect: CGRect, context: inout GraphicsContext,
        time: TimeInterval, isListening: Bool = true
    ) {
        var meter = YapInstrumentMeter()
        for step in 0..<YapInstrumentMeter.historyLength {
            let then = time - Double(YapInstrumentMeter.historyLength - step) / 30
            meter.advance(level: isListening ? Self.voiceLevel(at: then) : 0.04, by: 1.0 / 30)
        }
        let ink = color(variant.trayLabel(increaseContrast: false))
        let hot = color(YapThemeColor(0xFF6B2C))
        switch instrument {
        case nil:
            let count = 24, pitch = rect.width / CGFloat(count)
            for (index, level) in meter.history.suffix(count).enumerated() {
                let height = max(rect.height * level, 2)
                context.fill(
                    Path(roundedRect: CGRect(x: rect.minX + CGFloat(index) * pitch, y: rect.midY - height / 2, width: min(pitch * 0.5, 3), height: height), cornerRadius: 1.5),
                    with: .color(ink.opacity(0.8))
                )
            }
        case .vuNeedle:
            let pivot = CGPoint(x: rect.midX, y: rect.maxY + rect.height * 0.25)
            let reach = rect.height * 1.15
            func tip(_ degrees: Double, _ length: CGFloat) -> CGPoint {
                let angle = (degrees - 90) * .pi / 180
                let across = CGFloat(cos(angle))
                let down = CGFloat(sin(angle))
                return CGPoint(x: pivot.x + across * length, y: pivot.y + down * length)
            }
            for step in 0...10 {
                let degrees = -45 + 9 * Double(step)
                var tick = Path()
                tick.move(to: tip(degrees, reach))
                tick.addLine(to: tip(degrees, reach - (step % 5 == 0 ? 6 : 3.5)))
                context.stroke(tick, with: .color(step > 7 ? hot : ink.opacity(0.55)), lineWidth: 1)
            }
            var needle = Path()
            needle.move(to: tip(meter.needleAngle, reach * 0.24))
            needle.addLine(to: tip(meter.needleAngle, reach - 2))
            context.stroke(needle, with: .color(ink), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        case .ledLadder:
            let count = 14, pitch = rect.width / CGFloat(count)
            let ladder = meter.ladder(of: count)
            for index in 0..<count {
                let lamp = CGRect(x: rect.minX + CGFloat(index) * pitch + 1, y: rect.midY - rect.height * 0.28, width: max(pitch - 2.5, 1), height: rect.height * 0.56)
                let isLit = index < ladder.lit || index == ladder.peak
                let tint = index > 11 ? YapThemeColor(0xE5342B) : index > 8 ? YapThemeColor(0xF7A531) : YapThemeColor(0x35B46A)
                context.fill(Path(roundedRect: lamp, cornerRadius: 1.5), with: .color(isLit ? color(tint) : ink.opacity(0.12)))
            }
        case .dotMatrix:
            let rows = 5, pitch = min(rect.height / CGFloat(rows), rect.width / 12)
            let columns = max(Int(rect.width / pitch), 1)
            for (column, lit) in meter.matrix(columns: columns, rows: rows).enumerated() {
                for row in 0..<rows {
                    let dot = CGRect(
                        x: rect.minX + CGFloat(column) * pitch, y: rect.midY + pitch * (CGFloat(rows) / 2 - CGFloat(row + 1)),
                        width: pitch * 0.66, height: pitch * 0.66
                    )
                    context.fill(Path(ellipseIn: dot), with: .color(row < lit ? hot : ink.opacity(0.14)))
                }
            }
        case .oscilloscope:
            let trace = meter.trace(points: 90)
            var line = Path()
            line.addLines(trace.enumerated().map { index, value in
                CGPoint(x: rect.minX + rect.width * CGFloat(index) / CGFloat(max(trace.count - 1, 1)), y: rect.midY - rect.height / 2 * value)
            })
            context.stroke(line, with: .color(color(YapThemeColor(0x35B46A))), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        case .spinningPlatter:
            let side = min(rect.height, rect.width)
            let disc = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
            context.fill(Path(ellipseIn: disc), with: .color(color(YapThemeColor(0x1B1C1F))))
            for groove in 1...3 {
                context.stroke(Path(ellipseIn: disc.insetBy(dx: side * 0.08 * CGFloat(groove), dy: side * 0.08 * CGFloat(groove))), with: .color(.white.opacity(0.14)), lineWidth: 0.5)
            }
            context.fill(Path(ellipseIn: disc.insetBy(dx: side * 0.33, dy: side * 0.33)), with: .color(hot))
            let turn = (time * 200).truncatingRemainder(dividingBy: 360) * .pi / 180
            let across = CGFloat(cos(turn))
            let down = CGFloat(sin(turn))
            var marker = Path()
            marker.move(to: CGPoint(x: disc.midX + across * side * 0.2, y: disc.midY + down * side * 0.2))
            marker.addLine(to: CGPoint(x: disc.midX + across * side * 0.46, y: disc.midY + down * side * 0.46))
            context.stroke(marker, with: .color(.white.opacity(0.7)), lineWidth: 1)
        }
    }

    // MARK: Words and symbols

    private func text(
        _ string: String, at point: CGPoint, font: Font, ink: Color, context: inout GraphicsContext, fitting width: CGFloat? = nil
    ) {
        let resolved = context.resolve(Text(verbatim: string).font(font).foregroundColor(ink))
        let measured = resolved.measure(in: CGSize(width: 1_000, height: 200))
        guard let width, measured.width > width, width > 0 else {
            context.draw(resolved, at: point)
            return
        }
        // Smaller, rather than cut short or broken over two lines.
        var scaled = context
        let scale = width / measured.width
        scaled.translateBy(x: point.x, y: point.y)
        scaled.scaleBy(x: scale, y: scale)
        scaled.draw(resolved, at: .zero)
    }

    private func symbol(_ name: String, at rect: CGRect, size: CGFloat, ink: Color, context: inout GraphicsContext) {
        text(Text(Image(systemName: name)), at: CGPoint(x: rect.midX, y: rect.midY), font: .system(size: size), ink: ink, context: &context)
    }

    private func text(_ text: Text, at point: CGPoint, font: Font, ink: Color, context: inout GraphicsContext) {
        context.draw(context.resolve(text.font(font).foregroundColor(ink)), at: point)
    }
}

extension YapKeyAction {
    /// The symbol for a key that is better drawn than spelled out.
    var studioSymbol: String? {
        switch self {
        case .emoji: return "face.smiling"
        case .undo: return "arrow.uturn.backward"
        case .snippet: return "text.badge.plus"
        case .timestamp: return "clock"
        default: return nil
        }
    }
}

// MARK: - The Preview

/// As wide as there is room for, and no taller than `maxHeight`. It takes up no more than it
/// fills: Reed's one row is one row here too.
private struct YapStudioFit: Layout {
    let size: CGSize
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = max(proposal.replacingUnspecifiedDimensions(by: size).width, 1)
        let scale = min(width / max(size.width, 1), maxHeight / max(size.height, 1))
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Keeps the trail's storage from one frame to the next.
private final class YapStudioTrail {
    let geometry = YapGlideTrailGeometry()
}

/// The keyboard over every page of the Studio. Press a key for its callout, or slide across
/// the letters for the trail.
struct YapStudioDeckPreview: View {
    let look: YapStudioLook
    var demo: YapStudioDemo?
    /// Slides a word over and over, for the page the trail is chosen on.
    var showsGlide = false
    var maxHeight: CGFloat = 230
    var isInteractive = true
    /// A key went down.
    var onPress: ((YapKeySpec, YapKeyLayoutSnapshot) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var trail = YapStudioTrail()
    @State private var finger: [(point: CGPoint, time: TimeInterval)] = []
    @State private var origin: CGPoint?
    @State private var pressed: YapKeyID?
    @State private var inked: (key: YapKeyID, time: TimeInterval)?

    var body: some View {
        let painter = YapStudioPainter(look: look, isSafelit: demo == .safelight)
        let size = painter.size
        YapStudioFit(size: size, maxHeight: maxHeight) {
            GeometryReader { place in
                let scale = place.size.width / max(size.width, 1)
                // Still while there is nothing to see move.
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !isMoving)) { timeline in
                    Canvas { context, _ in
                        context.scaleBy(x: scale, y: scale)
                        painter.draw(in: &context, moment: moment(at: timeline.date, painter), trail: trail.geometry)
                    }
                }
                .contentShape(Rectangle())
                .gesture(isInteractive ? touch(scale: scale, painter: painter) : nil)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color(uiColor: .separator).opacity(0.6), lineWidth: 1 / 3)
        }
        .task(id: inked?.time) {
            guard inked != nil else { return }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            inked = nil
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(.isImage)
    }

    private var isMoving: Bool {
        if origin != nil || inked != nil { return true }
        return !reduceMotion && (demo == .voice || demo == .press || showsGlide)
    }

    private func moment(at date: Date, _ painter: YapStudioPainter) -> YapStudioMoment {
        let now = date.timeIntervalSinceReferenceDate
        var moment = YapStudioMoment(
            time: now, pressed: pressed, isListening: demo == .voice, isSafelit: demo == .safelight,
            finger: finger, showsGlide: showsGlide, holdsStill: reduceMotion
        )
        if let inked { moment.inked = (inked.key, max(now - inked.time, 0)) }
        if demo == .press, pressed == nil {
            // Down for half of each beat, so both what rises and what lingers are seen.
            let beat = now.truncatingRemainder(dividingBy: 1.4)
            let key = YapKeyID.character("g")
            if reduceMotion || beat < 0.6 { moment.pressed = key }
            moment.inked = (key, reduceMotion ? 0.15 : beat)
        }
        return moment
    }

    private func touch(scale: CGFloat, painter: YapStudioPainter) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let point = CGPoint(x: value.location.x / scale, y: value.location.y / scale)
                let time = value.time.timeIntervalSinceReferenceDate
                if origin == nil {
                    origin = point
                    finger = []
                    guard look.posture == .fullQwerty, let key = painter.snapshot.visualKey(at: point) else { return }
                    pressed = key.id
                    inked = (key.id, time)
                    YapHaptics.light()
                    onPress?(key, painter.snapshot)
                }
                guard look.posture == .fullQwerty, let origin else { return }
                if hypot(point.x - origin.x, point.y - origin.y) > 14 { pressed = nil }
                finger.append((point, time))
                if finger.count > 160 { finger.removeFirst(finger.count - 160) }
            }
            .onEnded { _ in
                origin = nil
                pressed = nil
                finger = []
            }
    }

    private var accessibilityLabel: String {
        let keyboard: String
        switch look.posture {
        case .fullQwerty: keyboard = look.customization.layout.alphaLayout.title
        case .reed: keyboard = "Reed"
        case .voiceOnly: keyboard = "Voice-Only"
        }
        return "Keyboard preview, \(look.theme.displayName), \(keyboard), \(look.isDark ? "dark" : "light")"
    }
}
