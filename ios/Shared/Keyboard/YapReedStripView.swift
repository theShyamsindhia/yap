import UIKit
import YapCore

/// Reed, as it is drawn: a bar with three words in it over one strip with all 26 letters.
///
/// It fills the key deck, which passes its touches on to `YapReedController`, and decides
/// nothing: every frame is `YapReedLayoutEngine`'s and every color the palette's, so it wears
/// whatever theme the whole deck does. What a hardware theme's strip is made of comes from the
/// deck chosen in Appearance (`YapReedVisualStyle`).
///
/// The microphone in the bar is the SwiftUI layer's, underneath, and so is the whole bar while
/// that has something to say. This view then draws none of it and takes no touch there.
@MainActor
public final class YapReedStripView: UIView {
    private let controller: YapReedController
    private unowned let session: YapKeyboardTypingSession

    var palette: YapKeyboardSurfacePalette {
        didSet { if palette != oldValue { restyle() } }
    }
    /// The hardware chosen in Appearance.
    public var deckStyle = YapHardwareDeckStyle.default {
        didSet { if deckStyle != oldValue { restyle() } }
    }
    /// The SwiftUI bar has a recording, a waiting dictation or a note to show.
    public var yieldsBar = false {
        didSet { if yieldsBar != oldValue { refresh() } }
    }

    private var style: YapReedVisualStyle {
        YapReedVisualStyle(theme: palette.theme.themeID, deck: deckStyle)
    }

    // The strip.
    private let plate = YapStaticLayer()
    private let guides = CAShapeLayer()
    private let tierLines = CAShapeLayer()
    private let marks = CAShapeLayer()
    private let touchGlow = YapStaticLayer()
    private var letters: [YapStaticTextLayer] = []
    private var symbols: [YapStaticTextLayer] = []
    // The bar.
    private let grip = YapStaticLayer()
    private let lamp = YapStaticLayer()
    private let deleteIcon = UIImageView()
    private var words: [UILabel] = []
    private let chosen = YapStaticLayer()
    private var ribbon: [YapStaticTextLayer] = []
    private let ribbonPlate = YapStaticLayer()

    private var drawnLayout: YapReedLayout?
    private var accessibilityCache: [UIAccessibilityElement]?

    init(session: YapKeyboardTypingSession, palette: YapKeyboardSurfacePalette) {
        self.session = session
        self.palette = palette
        controller = session.reed
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        // The deck has the touches: one plane, whichever keyboard is on it.
        isUserInteractionEnabled = false
        plate.cornerCurve = .continuous
        chosen.cornerCurve = .continuous
        ribbonPlate.cornerCurve = .continuous
        for line in [guides, tierLines, marks] {
            line.fillColor = nil
            line.actions = ["path": NSNull(), "strokeColor": NSNull(), "hidden": NSNull(), "lineWidth": NSNull()]
        }
        for sublayer in [plate, guides, tierLines, marks, touchGlow, chosen, grip, lamp, ribbonPlate] {
            layer.addSublayer(sublayer)
        }
        touchGlow.opacity = 0
        ribbonPlate.isHidden = true
        letters = (0..<26).map { _ in makeGlyph() }
        words = (0..<3).map { _ in
            let label = UILabel()
            label.textAlignment = .center
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.7
            label.isAccessibilityElement = false
            addSubview(label)
            return label
        }
        deleteIcon.contentMode = .center
        deleteIcon.isAccessibilityElement = false
        addSubview(deleteIcon)
        controller.view = self
        restyle()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func makeGlyph() -> YapStaticTextLayer {
        let glyph = YapStaticTextLayer()
        glyph.alignmentMode = .center
        glyph.truncationMode = .none
        layer.addSublayer(glyph)
        return glyph
    }

    private var scale: CGFloat { max(traitCollection.displayScale, 1) }

    // MARK: Touches

    /// Whether a touch at `point` is Reed's: all of the strip, and the bar but for the
    /// microphone, or for all of it while the SwiftUI bar has it.
    func claims(_ point: CGPoint) -> Bool {
        guard let layout = controller.layout, bounds.contains(point) else { return false }
        if point.y >= layout.barFrame.maxY { return true }
        return !yieldsBar && !controller.micFrame.contains(point)
    }

    // MARK: Layout

    public override func layoutSubviews() {
        super.layoutSubviews()
        place()
        refresh()
    }

    private func place() {
        guard let layout = controller.layout, layout != drawnLayout else { return }
        drawnLayout = layout
        accessibilityCache = nil
        let strip = layout.stripFrame
        plate.frame = strip.insetBy(dx: 3, dy: 0)
        let hairline = 1 / scale

        // Soft guides between the columns, so the eye has something to aim a thumb by.
        let columns = CGMutablePath()
        let stops = layout.geometry.stops
        for (left, right) in zip(stops, stops.dropFirst()) {
            let x = ((left + right) / 2).rounded(toScale: scale)
            columns.move(to: CGPoint(x: x, y: strip.minY + 5))
            columns.addLine(to: CGPoint(x: x, y: strip.maxY - 5))
        }
        guides.path = columns
        guides.lineWidth = hairline
        let rows = CGMutablePath()
        for tier in layout.tierFrames.dropFirst() {
            rows.move(to: CGPoint(x: strip.minX + 10, y: tier.minY))
            rows.addLine(to: CGPoint(x: strip.maxX - 10, y: tier.minY))
        }
        tierLines.path = rows
        tierLines.lineWidth = hairline
        marks.path = Self.hardwareMarks(style, strip: plate.frame)

        for (letter, frame) in zip(letters, layout.letterFrames) { set(letter, in: frame) }
        while symbols.count < layout.symbolKeys.count { symbols.append(makeGlyph()) }
        for (symbol, key) in zip(symbols, layout.symbolKeys) {
            symbol.string = key.output
            set(symbol, in: key.frame)
        }

        for (label, frame) in zip(words, layout.candidateFrames) { label.frame = frame.insetBy(dx: 6, dy: 0) }
        deleteIcon.frame = layout.deleteFrame
        lamp.frame = CGRect(x: layout.lampFrame.midX - 4, y: layout.lampFrame.midY - 4, width: 8, height: 8)
        lamp.cornerRadius = 4
        grip.frame = CGRect(x: layout.barFrame.midX - 18, y: 3, width: 36, height: 3)
        grip.cornerRadius = 1.5
    }

    private func set(_ glyph: YapStaticTextLayer, in frame: CGRect) {
        let font = palette.legendFont(ofSize: glyphSize(in: frame))
        glyph.font = font as CTFont
        glyph.fontSize = font.pointSize
        glyph.contentsScale = scale
        let height = ceil(font.lineHeight)
        glyph.frame = CGRect(
            x: frame.minX, y: (frame.midY - height / 2).rounded(toScale: scale), width: frame.width, height: height
        )
    }

    private func glyphSize(in frame: CGRect) -> CGFloat { min(15, max(10, frame.height * 0.7)) }

    /// What the hardware has on it besides letters: the Composer's ruler of ticks, and the
    /// Alabaster's row of dots. The Monolith has nothing, which is the point of it.
    private static func hardwareMarks(_ style: YapReedVisualStyle, strip: CGRect) -> CGPath? {
        let path = CGMutablePath()
        switch style {
        case .teComposer:
            for step in 1..<20 {
                let x = strip.minX + strip.width * CGFloat(step) / 20
                path.move(to: CGPoint(x: x, y: strip.maxY - (step % 5 == 0 ? 3 : 1.5)))
                path.addLine(to: CGPoint(x: x, y: strip.maxY))
            }
        case .alabaster:
            for step in 1..<24 {
                let x = strip.minX + strip.width * CGFloat(step) / 24
                path.addEllipse(in: CGRect(x: x - 0.75, y: strip.minY + 2, width: 1.5, height: 1.5))
            }
        case .monolith, .systemGlass, .glassBlank, .phantom: return nil
        }
        return path
    }

    // MARK: Colors

    private func restyle() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let style = style
        let contrast = palette.accessibility.increaseContrast
        // Phantom has no key to see. With Increase Contrast it is given its outline, as its
        // letter keys are.
        plate.backgroundColor = (style == .phantom && !contrast ? UIColor.clear : palette.keyFill).cgColor
        plate.cornerRadius = style == .teComposer ? min(palette.cornerRadius, 4) : palette.cornerRadius
        plate.borderColor = palette.keyStroke?.cgColor
        plate.borderWidth = palette.keyStroke == nil ? 0 : palette.keyStrokeWidth
        plate.shadowColor = UIColor.black.cgColor
        plate.shadowOffset = CGSize(width: 0, height: 1)
        plate.shadowRadius = 1.5
        plate.shadowOpacity = style.isGlass ? 0 : (palette.isDark ? 0.5 : 0.2)
        guides.strokeColor = palette.label.withAlphaComponent(contrast ? 0.4 : 0.08).cgColor
        tierLines.strokeColor = palette.label.withAlphaComponent(contrast ? 0.5 : 0.14).cgColor
        tierLines.isHidden = !style.showsTierLines && !contrast
        guides.isHidden = tierLines.isHidden
        marks.strokeColor = (style == .teComposer ? palette.selectionFill : palette.label.withAlphaComponent(0.3)).cgColor
        marks.lineWidth = 1
        touchGlow.backgroundColor = palette.keyPressedFill.cgColor
        grip.backgroundColor = barLabel.withAlphaComponent(contrast ? 0.8 : 0.28).cgColor
        chosen.backgroundColor = palette.functionFill.cgColor
        ribbonPlate.backgroundColor = palette.selectionFill.cgColor
        deleteIcon.image = UIImage(
            systemName: "delete.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        )
        deleteIcon.tintColor = barLabel
        for symbol in symbols { symbol.foregroundColor = palette.label.cgColor }
        drawnLayout = nil
        setNeedsLayout()
    }

    /// What is written on the bar is written on the tray, not on a key.
    private var barLabel: UIColor {
        style.isGlass ? palette.label
            : UIColor(palette.theme.trayLabel(increaseContrast: palette.accessibility.increaseContrast))
    }

    // MARK: State

    /// Draws what the controller and the typing engine say now.
    func refresh() {
        guard let layout = controller.layout, let state = controller.state else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        accessibilityCache = nil

        let isNumbers = state.layer == .numbers
        let isUppercase = session.coordinator.isUppercaseActive
        let showsLetters = style.showsLetters || palette.accessibility.increaseContrast || UIAccessibility.isVoiceOverRunning
        for (index, letter) in letters.enumerated() {
            letter.isHidden = isNumbers || !showsLetters
            let text = String(UnicodeScalar(UInt8(97 + index)))
            let wanted = isUppercase || palette.theme.printsCapitals ? text.uppercased() : text
            if letter.string as? String != wanted { letter.string = wanted }
            letter.foregroundColor = palette.label.cgColor
        }
        for symbol in symbols {
            symbol.isHidden = !isNumbers
            symbol.foregroundColor = palette.label.cgColor
        }

        let loupe = yieldsBar ? nil : controller.loupe
        show(loupe, in: layout)
        let hidesBar = yieldsBar || loupe != nil
        deleteIcon.isHidden = hidesBar
        lamp.isHidden = hidesBar
        grip.isHidden = yieldsBar
        lamp.backgroundColor = state.isExactLampLit ? palette.selectionFill.cgColor : UIColor.clear.cgColor
        lamp.borderColor = barLabel.withAlphaComponent(state.isExactLampLit ? 0 : 0.35).cgColor
        lamp.borderWidth = state.isExactLampLit ? 0 : 1
        showWords(isHidden: hidesBar, isUppercase: isUppercase, in: layout)
    }

    private func showWords(isHidden: Bool, isUppercase: Bool, in layout: YapReedLayout) {
        let isComposing = controller.isComposing
        let slots = session.quickType.slots
        chosen.isHidden = true
        for (place, label) in words.enumerated() {
            var text: String?
            var isChosen = false
            if isComposing {
                text = controller.candidates.indices.contains(place)
                    ? shaped(controller.candidates[place], isUppercase: isUppercase) : nil
                isChosen = place == 0 && text != nil
            } else if slots.indices.contains(place), let slot = slots[place] {
                text = slot.displayText
                isChosen = slot.willAutoApply
            }
            label.text = text
            label.isHidden = isHidden || text == nil
            label.font = palette.legendFont(ofSize: 16, weight: isChosen ? .medium : .regular)
            label.textColor = isChosen ? palette.functionLabel : barLabel
            if isChosen, !isHidden, layout.candidateFrames.indices.contains(place) {
                let frame = layout.candidateFrames[place].insetBy(dx: 3, dy: 5)
                chosen.frame = frame
                chosen.cornerRadius = frame.height / 2
                chosen.isHidden = false
            }
        }
    }

    /// A word in the case it will be typed in.
    private func shaped(_ word: String, isUppercase: Bool) -> String {
        if session.shiftState == .capsLock { return word.uppercased() }
        return isUppercase ? word.prefix(1).uppercased() + word.dropFirst() : word
    }

    /// The Loupe: the letters under the thumb, spread over the bar, with the chosen one large.
    private func show(_ loupe: YapReedLoupe?, in layout: YapReedLayout) {
        guard let loupe else {
            for cell in ribbon { cell.isHidden = true }
            ribbonPlate.isHidden = true
            return
        }
        let cells = YapReedLayoutEngine.loupeRibbon(loupe, in: layout)
        while ribbon.count < cells.count { ribbon.append(makeGlyph()) }
        for (index, cell) in ribbon.enumerated() {
            guard index < cells.count else { cell.isHidden = true; continue }
            let isChosen = index == loupe.selectedIndex
            let font = palette.legendFont(ofSize: isChosen ? 26 : 19, weight: isChosen ? .semibold : .regular)
            cell.string = String(loupe.letters[index])
            cell.font = font as CTFont
            cell.fontSize = font.pointSize
            cell.contentsScale = scale
            cell.foregroundColor = (isChosen ? palette.selectionLabel : barLabel).cgColor
            let height = ceil(font.lineHeight)
            cell.frame = CGRect(x: cells[index].minX, y: cells[index].midY - height / 2, width: cells[index].width, height: height)
            cell.isHidden = false
            if isChosen {
                ribbonPlate.frame = cells[index].insetBy(dx: 2, dy: 3)
                ribbonPlate.cornerRadius = 8
                ribbonPlate.isHidden = false
            }
        }
    }

    /// A little light where a tap landed: there is no key to see going down.
    func glow(at point: CGPoint) {
        guard let strip = controller.layout?.stripFrame else { return }
        let side: CGFloat = 34
        touchGlow.frame = CGRect(
            x: point.x - side / 2, y: min(max(point.y, strip.minY + 12), strip.maxY - 12) - side / 2, width: side, height: side
        )
        touchGlow.cornerRadius = side / 2
        touchGlow.removeAllAnimations()
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.9
        fade.toValue = 0
        fade.duration = palette.accessibility.reduceMotion ? 0.12 : 0.26
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        touchGlow.add(fade, forKey: "yap.reed.glow")
    }

    // MARK: Accessibility

    public override var isAccessibilityElement: Bool {
        get { false }
        set {}
    }

    /// The letters one by one, the three words, Delete and the lamp. A letter activated this way
    /// is tapped in its very middle.
    public override var accessibilityElements: [Any]? {
        get {
            if let accessibilityCache { return accessibilityCache }
            guard let layout = controller.layout, let state = controller.state else { return nil }
            var elements: [UIAccessibilityElement] = []
            func add(_ label: String, _ identifier: String, _ frame: CGRect, traits: UIAccessibilityTraits = .button) {
                let element = YapReedAccessibilityElement(accessibilityContainer: self)
                element.accessibilityLabel = label
                element.accessibilityIdentifier = identifier
                element.accessibilityFrameInContainerSpace = frame
                element.accessibilityTraits = traits
                element.activate = { [weak self] in self?.press(at: CGPoint(x: frame.midX, y: frame.midY)) }
                elements.append(element)
            }
            if !yieldsBar {
                add(
                    "Exact Mode", "yap_reed_lamp", layout.lampFrame,
                    traits: state.isExactLampLit ? [.button, .selected] : .button
                )
                for (place, label) in words.enumerated() where label.isHidden == false {
                    add(label.text ?? "", "yap_reed_word_\(place)", layout.candidateFrames[place])
                }
                add("Delete", "yap_reed_delete", layout.deleteFrame)
            }
            if state.layer == .numbers {
                for key in layout.symbolKeys { add(key.output, "yap_reed_key_\(key.output)", key.frame, traits: .keyboardKey) }
            } else {
                for (index, frame) in layout.letterFrames.enumerated() {
                    let letter = String(UnicodeScalar(UInt8(97 + index)))
                    add(letter, "yap_reed_key_\(letter)", frame, traits: .keyboardKey)
                }
            }
            accessibilityCache = elements
            return elements
        }
        set {}
    }

    private var pressID: UInt64 = .max / 2

    private func press(at point: CGPoint) {
        pressID += 1
        let now = YapKeyboardTypingSession.now()
        controller.touch(pressID, .began, at: point, time: now)
        controller.touch(pressID, .ended, at: point, time: now + 0.02)
    }
}

private final class YapReedAccessibilityElement: UIAccessibilityElement {
    var activate: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        guard let activate else { return false }
        activate()
        return true
    }
}
