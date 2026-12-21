import SwiftUI

// MARK: - Settings: the hardware deck style picker

/// Three cards, one for each hardware look, each with a small drawing of its deck in the
/// appearance the system is in. Choosing one changes every open window at once.
struct HardwareDeckStylePicker: View {
    @Binding var selection: HardwareDeckStyle

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ForEach(HardwareDeckStyle.allCases) { style in
                HardwareDeckStyleCard(style: style, selected: selection == style) {
                    withAnimation(.snappy(duration: 0.2)) { selection = style }
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Hardware deck style")
    }
}

private struct HardwareDeckStyleCard: View {
    let style: HardwareDeckStyle
    let selected: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HardwareDeckMiniature(style: style)
                    .frame(height: 104)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(style.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        if style == .default {
                            Text("Default")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize()
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.accent)
                            .opacity(selected ? 1 : 0)
                    }
                    Text(style.subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(3, reservesSpace: true)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                shape.fill(
                    selected
                        ? Palette.accent.opacity(scheme == .dark ? 0.11 : 0.07)
                        : Surface.card(scheme).opacity(hovering ? 1 : 0.86)
                )
            )
            .overlay(
                shape.strokeBorder(
                    selected ? Palette.accent.opacity(0.75) : Surface.hairline(scheme),
                    lineWidth: selected ? 1.25 : 0.5)
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("\(style.title)\(style == .default ? ", default" : "")")
        .accessibilityHint(style.subtitle)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

/// A deck drawn small: enough of its chassis, its readout and its keys to tell the three apart,
/// in the colours it has in the appearance the system is in.
struct HardwareDeckMiniature: View {
    let style: HardwareDeckStyle

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let deck = DeckTheme.resolve(style, scheme: scheme)
        Canvas { ctx, size in
            let chassis = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 7)
            ctx.fill(
                chassis,
                with: .linearGradient(
                    Gradient(colors: [deck.chassisTop, deck.chassisBottom]),
                    startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            switch style {
            case .monolith: Self.monolith(ctx, size, deck)
            case .teComposer: Self.composer(ctx, size, deck)
            case .alabaster: Self.alabaster(ctx, size, deck)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(deck.dark ? Color.white.opacity(0.1) : Color.black.opacity(0.12), lineWidth: 0.5)
        )
        .accessibilityHidden(true)
    }

    private static func disc(_ ctx: GraphicsContext, _ centre: CGPoint, _ radius: CGFloat, _ shading: GraphicsContext.Shading) {
        ctx.fill(
            Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2)),
            with: shading)
    }

    /// A black platter with a white hub, an orange sweep and four round keys beneath.
    private static func monolith(_ ctx: GraphicsContext, _ size: CGSize, _ deck: DeckTheme) {
        let centre = CGPoint(x: size.width / 2, y: size.height * 0.4)
        let radius = min(size.width * 0.34, size.height * 0.34)
        disc(ctx, centre, radius + 1.5, .color(.black))
        disc(ctx, centre, radius, .linearGradient(
            Gradient(colors: [Color(deckHex: 0x2B2B2C), Color(deckHex: 0x171718)]),
            startPoint: CGPoint(x: centre.x, y: centre.y - radius), endPoint: CGPoint(x: centre.x, y: centre.y + radius)))
        let dial = DeckDial(ctx: ctx, centre: centre)
        for i in 0..<48 {
            let a = Double(i) * 7.5
            dial.tick(a, from: radius * 0.88, to: radius * 0.96, Color.white.opacity(a <= 250 ? 0.75 : 0.2), width: 0.8)
        }
        for i in 0..<36 {
            let a = Double(i) * 10
            dial.dot(a, radius: radius * 0.76, size: 1.4, a <= 250 && i % 3 != 1 ? Color(deckHex: 0xF2F2EE) : Color.white.opacity(0.12))
            dial.dot(a, radius: radius * 0.65, size: 1.4, a > 120 && a <= 250 && i % 2 == 0 ? DeckLamp.amber : Color.white.opacity(0.12))
        }
        dial.tick(250, from: radius * 0.82, to: radius, DeckLamp.orange, width: 1.4)
        disc(ctx, centre, radius * 0.4, .color(.black))
        disc(ctx, centre, radius * 0.33, .color(Color(deckHex: 0xF4F4F1)))
        disc(ctx, CGPoint(x: centre.x, y: centre.y - radius * 0.1), 1.3, .color(DeckLamp.orange))
        ctx.fill(
            Path(roundedRect: CGRect(x: centre.x - radius * 0.17, y: centre.y + radius * 0.04, width: radius * 0.34, height: 1.6), cornerRadius: 0.8),
            with: .color(Color(deckHex: 0x1C1C1C)))
        let y = size.height * 0.86
        for i in 0..<4 {
            let x = size.width * (0.2 + 0.2 * CGFloat(i))
            disc(ctx, CGPoint(x: x, y: y), 6, .color(deck.well))
            disc(ctx, CGPoint(x: x, y: y), 4.6, .linearGradient(
                Gradient(colors: [deck.keyTop, deck.keyBottom]),
                startPoint: CGPoint(x: x, y: y - 4.6), endPoint: CGPoint(x: x, y: y + 4.6)))
        }
    }

    /// A black glass screen with a clock and a waveform, a grille, and two rows of square keys.
    private static func composer(_ ctx: GraphicsContext, _ size: CGSize, _ deck: DeckTheme) {
        let screen = CGRect(x: 7, y: 7, width: size.width - 14, height: size.height * 0.42)
        ctx.fill(Path(roundedRect: screen.insetBy(dx: -1, dy: -1), cornerRadius: 5), with: .color(.black))
        ctx.fill(Path(roundedRect: screen, cornerRadius: 4), with: .color(DeckLamp.oled))
        disc(ctx, CGPoint(x: screen.minX + 6, y: screen.minY + 6.5), 1.3, .color(DeckLamp.orange))
        ctx.fill(
            Path(roundedRect: CGRect(x: screen.minX + 10, y: screen.minY + 5.5, width: 22, height: 2), cornerRadius: 1),
            with: .color(DeckLamp.orange))
        ctx.fill(
            Path(roundedRect: CGRect(x: screen.minX + 5, y: screen.minY + 12, width: 26, height: 7), cornerRadius: 1.2),
            with: .color(DeckLamp.screenInk))
        let bars = Int((screen.width - 10) / 3)
        for i in 0..<bars {
            let level = 0.2 + 0.8 * abs(sin(Double(i) * 0.7) * cos(Double(i) * 0.23))
            let h = max(1.5, CGFloat(level) * 9)
            ctx.fill(
                Path(roundedRect: CGRect(x: screen.minX + 5 + CGFloat(i) * 3, y: screen.maxY - 9 - h / 2, width: 1.4, height: h), cornerRadius: 0.7),
                with: .color(i >= bars - 3 ? DeckLamp.orange : DeckLamp.screenInk.opacity(0.3 + 0.7 * Double(i) / Double(bars))))
        }
        let grilleTop = screen.maxY + 5
        let hole = deck.dark ? Color.black.opacity(0.66) : Color.black.opacity(0.26)
        for r in 0..<2 {
            for c in 0..<Int((size.width - 14) / 4) {
                disc(ctx, CGPoint(x: 9 + CGFloat(c) * 4, y: grilleTop + 2 + CGFloat(r) * 4), 1, .color(hole))
            }
        }
        let keysTop = grilleTop + 12
        let gap: CGFloat = 4
        let keyW = (size.width - 14 - gap * 2) / 3
        let keyH = (size.height - keysTop - 7 - gap) / 2
        for r in 0..<2 {
            for c in 0..<3 {
                let rect = CGRect(
                    x: 7 + CGFloat(c) * (keyW + gap), y: keysTop + CGFloat(r) * (keyH + gap), width: keyW, height: keyH)
                if r == 1, c == 2 {
                    let centre = CGPoint(x: rect.midX, y: rect.midY)
                    disc(ctx, centre, min(keyW, keyH) / 2, .color(deck.well))
                    disc(ctx, centre, min(keyW, keyH) / 2 - 1.5, .color(Color(deckHex: 0xEFECE4)))
                    DeckDial(ctx: ctx, centre: centre).tick(
                        38, from: min(keyW, keyH) / 2 - 5, to: min(keyW, keyH) / 2 - 2.5, Color(deckHex: 0x1C1C1C), width: 1)
                    continue
                }
                ctx.fill(Path(roundedRect: rect, cornerRadius: 2.6), with: .color(deck.well))
                let top: Color = r == 0 && c == 0 ? Color(red: 1, green: 0.42, blue: 0.19)
                    : (r == 0 && c == 2 ? Color(deckHex: 0xF3F0E8) : deck.keyTop)
                let bottom: Color = r == 0 && c == 0 ? Color(red: 0.93, green: 0.3, blue: 0.08)
                    : (r == 0 && c == 2 ? Color(deckHex: 0xDEDAD0) : deck.keyBottom)
                ctx.fill(
                    Path(roundedRect: rect.insetBy(dx: 1.2, dy: 1.2), cornerRadius: 1.8),
                    with: .linearGradient(
                        Gradient(colors: [top, bottom]), startPoint: CGPoint(x: rect.midX, y: rect.minY),
                        endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
            }
        }
    }

    /// A pale platter with a ring of level marks, and a black dot-matrix pill beside a jog dial.
    private static func alabaster(_ ctx: GraphicsContext, _ size: CGSize, _ deck: DeckTheme) {
        let centre = CGPoint(x: size.width / 2, y: size.height * 0.36)
        let radius = min(size.width * 0.3, size.height * 0.3)
        let ink = deck.dark ? Color.white : Color.black
        disc(ctx, CGPoint(x: centre.x, y: centre.y + 2), radius + 2, .color(Color.black.opacity(deck.dark ? 0.4 : 0.14)))
        disc(ctx, centre, radius + 1.5, .color(deck.dark ? Color(deckHex: 0x1C1C1D) : Color(deckHex: 0xCDCECC)))
        disc(ctx, centre, radius, .linearGradient(
            Gradient(colors: deck.dark ? [Color(deckHex: 0x3F4042), Color(deckHex: 0x303133)] : [Color.white, Color(deckHex: 0xF1F1EF)]),
            startPoint: CGPoint(x: centre.x, y: centre.y - radius), endPoint: CGPoint(x: centre.x, y: centre.y + radius)))
        let dial = DeckDial(ctx: ctx, centre: centre)
        for i in 0..<60 {
            let level = 0.15 + 0.85 * abs(sin(Double(i) * 0.55) * cos(Double(i) * 0.19))
            let quiet = i >= 54
            let length = quiet ? 1.2 : 1.5 + CGFloat(level) * 5
            dial.tick(
                Double(i) * 6, from: radius * 0.9 - length, to: radius * 0.9,
                i >= 50 && !quiet ? DeckLamp.orange : ink.opacity(quiet ? 0.14 : 0.24 + 0.24 * level), width: 0.9)
        }
        disc(ctx, centre, 2, .color(deck.dark ? Color(deckHex: 0x5A5B5D) : Color(deckHex: 0xE6E6E4)))
        let pill = CGRect(x: size.width * 0.14, y: size.height * 0.76, width: size.width * 0.52, height: 13)
        let housing = CGRect(x: pill.minX - 3, y: pill.minY - 3, width: size.width * 0.72 + 6, height: 19)
        ctx.fill(
            Path(roundedRect: housing, cornerRadius: 9.5),
            with: .color(deck.dark ? Color(deckHex: 0x1A1B1D) : Color(deckHex: 0xDADBD9)))
        ctx.fill(Path(roundedRect: pill, cornerRadius: 6.5), with: .color(.black))
        for i in 0..<Int((pill.width - 10) / 2.4) where i % 5 != 4 {
            for row in 0..<3 where (i + row) % 3 != 0 {
                disc(ctx, CGPoint(x: pill.minX + 6 + CGFloat(i) * 2.4, y: pill.minY + 4.2 + CGFloat(row) * 2.3), 0.7, .color(.white))
            }
        }
        let jog = CGPoint(x: housing.maxX - 9.5, y: housing.midY)
        disc(ctx, jog, 6.5, .color(deck.dark ? Color(deckHex: 0x45464A) : .white))
        disc(ctx, jog, 2.8, .color(deck.dark ? Color(deckHex: 0x2C2D30) : Color(deckHex: 0xEDEDEB)))
    }
}
