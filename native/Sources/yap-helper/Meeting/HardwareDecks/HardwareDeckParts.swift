import SwiftUI

// MARK: - Hardware deck parts (keys, lamps, grille, screen, dot matrix, dial drawing)

/// A legend printed on a deck: a short word in the system face, digits in fixed widths.
struct DeckLegend: View {
    let text: String
    var size: CGFloat = 10.5
    var color: Color
    var weight: Font.Weight = .medium

    init(_ text: String, size: CGFloat = 10.5, color: Color, weight: Font.Weight = .medium) {
        self.text = text
        self.size = size
        self.color = color
        self.weight = weight
    }

    var body: some View {
        Text(text)
            .font(.deckUI(size, weight).monospacedDigit())
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
    }
}

/// An engraved hairline: a dark cut with a lit far lip.
struct DeckSeam: View {
    let deck: DeckTheme
    var vertical = false

    var body: some View {
        if vertical {
            HStack(spacing: 0) {
                Rectangle().fill(deck.seamDark).frame(width: 1)
                Rectangle().fill(deck.seamLight).frame(width: 0.5)
            }
            .accessibilityHidden(true)
        } else {
            VStack(spacing: 0) {
                Rectangle().fill(deck.seamDark).frame(height: 1)
                Rectangle().fill(deck.seamLight).frame(height: 0.5)
            }
            .accessibilityHidden(true)
        }
    }
}

/// A shallow pocket milled into the chassis: shaded under its upper edge, lit along its lower one.
struct DeckInset: View {
    let deck: DeckTheme
    var radius: CGFloat = 12

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape
            .fill(Color.black.opacity(deck.dark ? 0.2 : 0.035))
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: deck.dark
                            ? [Color.black.opacity(0.5), Color.white.opacity(0.09)]
                            : [Color.black.opacity(0.13), Color.white.opacity(0.95)],
                        startPoint: .top, endPoint: .bottom),
                    lineWidth: 1)
            )
            .accessibilityHidden(true)
    }
}

/// A lamp. It is lit only by something that is happening now: recording, muted, paused.
struct DeckLED: View {
    let deck: DeckTheme
    var color: Color = DeckLamp.orange
    var on = true
    var size: CGFloat = 5

    var body: some View {
        Circle()
            .fill(on ? color : (deck.dark ? Color.white.opacity(0.17) : Color.black.opacity(0.17)))
            .frame(width: size, height: size)
            .overlay(
                Circle()
                    .fill(Color.white.opacity(on ? 0.6 : 0))
                    .frame(width: size * 0.34, height: size * 0.34)
                    .offset(x: -size * 0.13, y: -size * 0.13)
            )
            .shadow(color: on ? color.opacity(0.7) : .clear, radius: size * 0.6)
            .accessibilityHidden(true)
    }
}

/// A perforated speaker grille: round holes on a square pitch, each with a lit lower lip.
struct DeckGrille: View {
    let deck: DeckTheme
    var pitch: CGFloat = 6
    var dot: CGFloat = 3.2

    var body: some View {
        Canvas { ctx, size in
            let cols = max(1, Int((size.width - dot) / pitch) + 1)
            let rows = max(1, Int((size.height - dot) / pitch) + 1)
            let ox = (size.width - (CGFloat(cols - 1) * pitch + dot)) / 2
            let oy = (size.height - (CGFloat(rows - 1) * pitch + dot)) / 2
            let hole = deck.dark ? Color.black.opacity(0.66) : Color.black.opacity(0.26)
            for r in 0..<rows {
                for c in 0..<cols {
                    let rect = CGRect(x: ox + CGFloat(c) * pitch, y: oy + CGFloat(r) * pitch, width: dot, height: dot)
                    ctx.fill(Path(ellipseIn: rect.offsetBy(dx: 0, dy: 0.7)), with: .color(deck.seamLight))
                    ctx.fill(Path(ellipseIn: rect), with: .color(hole))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// One key of a deck, however the deck in use draws it: what is printed on it, what VoiceOver
/// says for it, and what it does. The printed word is short; the spoken one says the whole thing.
struct DeckKey {
    let label: String
    let spoken: String
    let symbol: String
    /// A value shown on the key in place of its symbol, such as the playback speed.
    var face: String? = nil
    let help: String
    /// Backlit: what this key switches is happening right now.
    var lit = false
    var enabled = true
    /// How many times it was used, shown quietly on a square key. Zero shows nothing.
    var count = 0
    let action: () -> Void
}

private struct DeckKeyGlyph: View {
    let key: DeckKey
    let size: CGFloat
    let ink: Color

    var body: some View {
        Group {
            if let face = key.face {
                Text(face).font(.deckUI(size * 0.94, .semibold).monospacedDigit()).fixedSize()
            } else {
                Image(systemName: key.symbol).font(.system(size: size, weight: .medium))
            }
        }
        .foregroundStyle(key.lit ? DeckLamp.orange : ink)
        .shadow(color: key.lit ? DeckLamp.orange.opacity(0.55) : .clear, radius: 4)
    }
}

private extension View {
    func deckKeyBehaviour(_ key: DeckKey) -> some View {
        disabled(!key.enabled).help(key.help).accessibilityLabel(key.spoken)
    }
}

/// A square key in its pocket. It is a real button: it travels when pressed, and dims when there
/// is nothing for it to do. One key of a deck may be the orange one.
struct DeckPad: View {
    let deck: DeckTheme
    let key: DeckKey
    var accent = false
    var height: CGFloat = 64

    var body: some View {
        Button(action: key.action) { EmptyView() }
            .buttonStyle(DeckPadButtonStyle(deck: deck, key: key, accent: accent, height: height))
            .deckKeyBehaviour(key)
    }
}

private struct DeckPadButtonStyle: ButtonStyle {
    let deck: DeckTheme
    let key: DeckKey
    let accent: Bool
    let height: CGFloat

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let top = accent ? Color(red: 1, green: 0.42, blue: 0.19) : deck.keyTop
        let bottom = accent ? Color(red: 0.93, green: 0.3, blue: 0.08) : deck.keyBottom
        let ink = accent ? Color.white : deck.keyInk
        return ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(deck.well)
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(LinearGradient(colors: pressed ? [bottom, top] : [top, bottom], startPoint: .top, endPoint: .bottom))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(accent ? 0.35 : (deck.dark ? 0.16 : 0.9)), Color.white.opacity(0)],
                                startPoint: .top, endPoint: .center),
                            lineWidth: 1)
                        .opacity(pressed ? 0.4 : 1)
                )
                .shadow(color: .black.opacity(deck.dark ? 0.5 : 0.16), radius: pressed ? 0.4 : 1.2, y: pressed ? 0.4 : 1.4)
                .padding(2.5)
                .offset(y: pressed ? 0.8 : 0)
            VStack(alignment: .leading, spacing: 0) {
                DeckLegend(key.label, size: 11, color: ink, weight: .semibold)
                Spacer(minLength: 0)
                HStack(alignment: .lastTextBaseline, spacing: 0) {
                    if key.count > 0 { DeckLegend("\(key.count)", size: 11, color: ink.opacity(0.6)) }
                    Spacer(minLength: 0)
                    DeckKeyGlyph(key: key, size: 13.5, ink: ink.opacity(0.85))
                }
            }
            .padding(10)
            .offset(y: pressed ? 0.8 : 0)
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .opacity(isEnabled ? 1 : 0.45)
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .animation(.easeOut(duration: 0.08), value: pressed)
    }
}

/// A round matte key in a recessed pocket, its legend beneath.
struct DeckRoundKey: View {
    let deck: DeckTheme
    let key: DeckKey
    var size: CGFloat = 50

    var body: some View {
        VStack(spacing: 7) {
            Button(action: key.action) { EmptyView() }
                .buttonStyle(DeckRoundKeyButtonStyle(deck: deck, key: key, size: size))
                .deckKeyBehaviour(key)
            DeckLegend(key.label, color: deck.engrave)
                .opacity(key.enabled ? 1 : 0.5)
                .accessibilityHidden(true)
        }
    }
}

/// Round keys in equal columns, so rows line up whatever their legends say.
struct DeckRoundKeyRow: View {
    let deck: DeckTheme
    let keys: [DeckKey]
    var size: CGFloat = 50

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                DeckRoundKey(deck: deck, key: key, size: size).frame(maxWidth: .infinity)
            }
        }
    }
}

private struct DeckRoundKeyButtonStyle: ButtonStyle {
    let deck: DeckTheme
    let key: DeckKey
    let size: CGFloat

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        return ZStack {
            Circle()
                .fill(deck.well)
                .overlay(
                    Circle().strokeBorder(
                        LinearGradient(
                            colors: [Color.black.opacity(deck.dark ? 0.6 : 0.16), Color.white.opacity(deck.dark ? 0.08 : 0.8)],
                            startPoint: .top, endPoint: .bottom),
                        lineWidth: 0.75)
                )
            Circle()
                .fill(
                    LinearGradient(
                        colors: pressed ? [deck.keyBottom, deck.keyTop] : [deck.keyTop, deck.keyBottom],
                        startPoint: .top, endPoint: .bottom)
                )
                .overlay(
                    Circle().strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(deck.dark ? 0.14 : 0.9), Color.white.opacity(0)],
                            startPoint: .top, endPoint: .center),
                        lineWidth: 1)
                    .opacity(pressed ? 0.4 : 1)
                )
                .shadow(color: .black.opacity(deck.dark ? 0.5 : 0.16), radius: pressed ? 0.6 : 1.8, y: pressed ? 0.5 : 1.8)
                .padding(3.5)
                .offset(y: pressed ? 0.8 : 0)
            DeckKeyGlyph(key: key, size: size * 0.31, ink: deck.keyInk)
                .offset(y: pressed ? 0.8 : 0)
        }
        .frame(width: size + 7, height: size + 7)
        .opacity(isEnabled ? 1 : 0.45)
        .contentShape(Circle())
        .animation(.easeOut(duration: 0.08), value: pressed)
    }
}

/// A small key for a deck folded to a rail: round on the disc decks, square on the sampler.
struct DeckRailKey: View {
    let deck: DeckTheme
    let key: DeckKey

    var body: some View {
        Button(action: key.action) { EmptyView() }
            .buttonStyle(DeckRailKeyButtonStyle(deck: deck, key: key))
            .deckKeyBehaviour(key)
    }
}

private struct DeckRailKeyButtonStyle: ButtonStyle {
    let deck: DeckTheme
    let key: DeckKey

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let radius: CGFloat = deck.style == .teComposer ? 6 : 17
        return ZStack {
            RoundedRectangle(cornerRadius: radius + 2, style: .continuous).fill(deck.well)
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: pressed ? [deck.keyBottom, deck.keyTop] : [deck.keyTop, deck.keyBottom],
                        startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(deck.dark ? 0.5 : 0.16), radius: pressed ? 0.4 : 1.2, y: pressed ? 0.3 : 1.2)
                .padding(2.5)
                .offset(y: pressed ? 0.6 : 0)
            DeckKeyGlyph(key: key, size: 11.5, ink: deck.keyInk)
                .offset(y: pressed ? 0.6 : 0)
        }
        .frame(width: 36, height: 36)
        .opacity(isEnabled ? 1 : 0.45)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.08), value: pressed)
    }
}

/// Opens a folded deck again.
struct DeckExpandButton: View {
    let deck: DeckTheme
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "sidebar.left")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(deck.engrave)
                .frame(width: 30, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(DeckGlyphButtonStyle())
        .help("Open the \(deck.style.title) deck")
        .accessibilityLabel("Open deck")
    }
}

/// A black glass screen set into the chassis. Black in both appearances.
struct DeckOLED<Content: View>: View {
    var radius: CGFloat = 14
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(DeckLamp.oled))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.04), .clear],
                            startPoint: .topLeading, endPoint: UnitPoint(x: 0.6, y: 0.6))
                    )
                    .allowsHitTesting(false)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.15), Color.white.opacity(0.04)],
                            startPoint: .top, endPoint: .bottom),
                        lineWidth: 1)
                    .allowsHitTesting(false)
            )
            .padding(2.5)
            .background(RoundedRectangle(cornerRadius: radius + 2.5, style: .continuous).fill(Color.black))
            // What is on the glass is always light on black, whatever the system appearance.
            .environment(\.colorScheme, .dark)
    }
}

/// A level trace drawn as bars, from real levels in `0...1`, oldest first.
/// Live: older bars fade and the newest are accented. Played: bars up to `played` are solid.
struct DeckLevelBars: View {
    let levels: [Float]
    var color: Color = .white
    var accent: Color = DeckLamp.orange
    var dim: Color = Color.white.opacity(0.22)
    var barWidth: CGFloat = 2
    var gap: CGFloat = 2
    var accentCount = 4
    /// `0...1` through a saved recording, or nil for a live trace.
    var played: Double? = nil

    var body: some View {
        Canvas { ctx, size in
            let n = max(1, Int((size.width + gap) / (barWidth + gap)))
            let shown = Self.resample(levels, to: n, live: played == nil)
            for i in 0..<n {
                let h = max(2, CGFloat(shown[i]) * size.height)
                let rect = CGRect(
                    x: CGFloat(i) * (barWidth + gap), y: (size.height - h) / 2, width: barWidth, height: h)
                let t = Double(i) / Double(max(1, n - 1))
                let c: Color
                if let played {
                    c = t <= played ? color : dim
                } else {
                    c = i >= n - accentCount ? accent : color.opacity(0.28 + 0.72 * t)
                }
                ctx.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2), with: .color(c))
            }
        }
        .accessibilityHidden(true)
    }

    /// `levels` as exactly `count` bars. A live trace keeps its newest values at the trailing
    /// edge; a saved one is spread across the whole width, each bar the loudest it covers.
    static func resample(_ levels: [Float], to count: Int, live: Bool) -> [Float] {
        guard count > 0 else { return [] }
        guard !levels.isEmpty else { return Array(repeating: 0, count: count) }
        if live {
            let recent = levels.suffix(count)
            return Array(repeating: 0, count: count - recent.count) + recent.map { min(1, max(0, $0)) }
        }
        return (0..<count).map { i in
            let lo = i * levels.count / count
            let hi = max(lo + 1, (i + 1) * levels.count / count)
            return min(1, max(0, levels[lo..<min(levels.count, hi)].max() ?? 0))
        }
    }
}

/// Text on a 5×7 dot matrix, unlit dots faintly visible.
struct DeckDotMatrix: View {
    let text: String
    var pitch: CGFloat = 2
    var lit: Color = .white
    var unlit: Color = Color.white.opacity(0.075)

    var body: some View {
        let cols = Self.columns(for: text)
        Canvas { ctx, _ in
            let d = pitch * 0.8
            for (x, col) in cols.enumerated() {
                for y in 0..<7 {
                    let r = CGRect(
                        x: CGFloat(x) * pitch + (pitch - d) / 2, y: CGFloat(y) * pitch + (pitch - d) / 2,
                        width: d, height: d)
                    ctx.fill(Path(ellipseIn: r), with: .color(col[y] ? lit : unlit))
                }
            }
        }
        .frame(width: CGFloat(cols.count) * pitch, height: 7 * pitch)
        .accessibilityLabel(text)
    }

    /// The lit dots of `text`, column by column. A character with no glyph is a space.
    static func columns(for text: String) -> [[Bool]] {
        var out: [[Bool]] = [Array(repeating: false, count: 7)]
        for ch in text.uppercased() {
            let rows = (glyphs[ch] ?? glyphs[" "] ?? []).map { Array($0) }
            guard let width = rows.first?.count else { continue }
            for x in 0..<width {
                out.append(rows.map { $0[x] == "1" })
            }
            out.append(Array(repeating: false, count: 7))
        }
        return out
    }

    static let glyphs: [Character: [String]] = [
        "A": ["01110", "10001", "10001", "11111", "10001", "10001", "10001"],
        "B": ["11110", "10001", "10001", "11110", "10001", "10001", "11110"],
        "C": ["01110", "10001", "10000", "10000", "10000", "10001", "01110"],
        "D": ["11110", "10001", "10001", "10001", "10001", "10001", "11110"],
        "E": ["11111", "10000", "10000", "11110", "10000", "10000", "11111"],
        "F": ["11111", "10000", "10000", "11110", "10000", "10000", "10000"],
        "G": ["01110", "10001", "10000", "10111", "10001", "10001", "01111"],
        "H": ["10001", "10001", "10001", "11111", "10001", "10001", "10001"],
        "I": ["111", "010", "010", "010", "010", "010", "111"],
        "J": ["00111", "00010", "00010", "00010", "00010", "10010", "01100"],
        "K": ["10001", "10010", "10100", "11000", "10100", "10010", "10001"],
        "L": ["10000", "10000", "10000", "10000", "10000", "10000", "11111"],
        "M": ["10001", "11011", "10101", "10101", "10001", "10001", "10001"],
        "N": ["10001", "11001", "10101", "10011", "10001", "10001", "10001"],
        "O": ["01110", "10001", "10001", "10001", "10001", "10001", "01110"],
        "P": ["11110", "10001", "10001", "11110", "10000", "10000", "10000"],
        "Q": ["01110", "10001", "10001", "10001", "10101", "10010", "01101"],
        "R": ["11110", "10001", "10001", "11110", "10100", "10010", "10001"],
        "S": ["01111", "10000", "10000", "01110", "00001", "00001", "11110"],
        "T": ["11111", "00100", "00100", "00100", "00100", "00100", "00100"],
        "U": ["10001", "10001", "10001", "10001", "10001", "10001", "01110"],
        "V": ["10001", "10001", "10001", "10001", "10001", "01010", "00100"],
        "W": ["10001", "10001", "10001", "10101", "10101", "11011", "10001"],
        "X": ["10001", "10001", "01010", "00100", "01010", "10001", "10001"],
        "Y": ["10001", "10001", "01010", "00100", "00100", "00100", "00100"],
        "Z": ["11111", "00001", "00010", "00100", "01000", "10000", "11111"],
        "0": ["01110", "10001", "10011", "10101", "11001", "10001", "01110"],
        "1": ["00100", "01100", "00100", "00100", "00100", "00100", "01110"],
        "2": ["01110", "10001", "00001", "00010", "00100", "01000", "11111"],
        "3": ["11110", "00001", "00001", "01110", "00001", "00001", "11110"],
        "4": ["00010", "00110", "01010", "10010", "11111", "00010", "00010"],
        "5": ["11111", "10000", "11110", "00001", "00001", "10001", "01110"],
        "6": ["00110", "01000", "10000", "11110", "10001", "10001", "01110"],
        "7": ["11111", "00001", "00010", "00100", "01000", "01000", "01000"],
        "8": ["01110", "10001", "10001", "01110", "10001", "10001", "01110"],
        "9": ["01110", "10001", "10001", "01111", "00001", "00010", "01100"],
        ":": ["0", "0", "1", "0", "1", "0", "0"],
        "·": ["000", "000", "000", "010", "000", "000", "000"],
        " ": ["00", "00", "00", "00", "00", "00", "00"],
        "-": ["0000", "0000", "0000", "1111", "0000", "0000", "0000"],
        "/": ["00001", "00001", "00010", "00100", "01000", "10000", "10000"],
        ".": ["0", "0", "0", "0", "0", "0", "1"],
    ]
}

/// Ticks, arcs and dot rings drawn about a centre. Angles are clockwise from twelve o'clock.
struct DeckDial {
    let ctx: GraphicsContext
    let centre: CGPoint

    func point(_ radius: CGFloat, _ degrees: Double) -> CGPoint {
        RotaryScrubMath.point(radius: radius, degrees: degrees, centre: centre)
    }

    func tick(_ degrees: Double, from r1: CGFloat, to r2: CGFloat, _ color: Color, width: CGFloat = 1) {
        var p = Path()
        p.move(to: point(r1, degrees))
        p.addLine(to: point(r2, degrees))
        ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
    }

    func dot(_ degrees: Double, radius: CGFloat, size: CGFloat, _ color: Color) {
        let c = point(radius, degrees)
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - size / 2, y: c.y - size / 2, width: size, height: size)), with: .color(color))
    }

    func arc(radius: CGFloat, from a1: Double, to a2: Double, _ color: Color, width: CGFloat = 1.5) {
        guard a2 > a1 else { return }
        var p = Path()
        p.addArc(center: centre, radius: radius, startAngle: .degrees(a1 - 90), endAngle: .degrees(a2 - 90), clockwise: false)
        ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
    }
}

/// The capsule housing: a black dot-matrix pill, with a jog dial beside it where a deck has one.
/// The pill is black glass in both appearances; the housing and the dial follow the chassis.
struct DeckPill: View {
    let deck: DeckTheme
    let text: String
    var pillWidth: CGFloat = 226
    var pitch: CGFloat = 3
    /// What the four sides of the jog dial do, and what its hub does.
    var dial: DeckJogDial.Actions? = nil

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Capsule().fill(Color.black)
                Capsule()
                    .strokeBorder(
                        LinearGradient(colors: [Color.white.opacity(0.18), Color.white.opacity(0.04)], startPoint: .top, endPoint: .bottom),
                        lineWidth: 1)
                DeckDotMatrix(text: text, pitch: pitch)
            }
            .frame(width: pillWidth, height: 58)
            if let dial { DeckJogDial(deck: deck, size: 66, actions: dial) }
        }
        .padding(dial == nil ? 6 : 9)
        .background(
            Capsule()
                .fill(
                    LinearGradient(
                        colors: deck.dark
                            ? [Color(deckHex: 0x161718), Color(deckHex: 0x1F2022)]
                            : [Color(deckHex: 0xCDCECC), Color(deckHex: 0xDBDCDA)],
                        startPoint: .top, endPoint: .bottom))
        )
        .overlay(
            Capsule().strokeBorder(
                LinearGradient(
                    colors: deck.dark
                        ? [Color.black.opacity(0.7), Color.white.opacity(0.14)]
                        : [Color.black.opacity(0.14), Color.white],
                    startPoint: .top, endPoint: .bottom),
                lineWidth: 1)
        )
    }
}

/// A four-way jog dial with a hub. Each side and the hub is a button.
struct DeckJogDial: View {
    struct Side {
        var symbol: String
        var help: String
        var enabled = true
        var action: () -> Void
    }

    struct Actions {
        var left: Side
        var up: Side
        var right: Side
        var down: Side
        var hub: Side
    }

    let deck: DeckTheme
    var size: CGFloat = 66
    let actions: Actions

    var body: some View {
        let glyph = deck.dark ? Color.white.opacity(0.82) : Color.black.opacity(0.55)
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: deck.dark ? [Color(deckHex: 0x4A4B4F), Color(deckHex: 0x333437)] : [Color.white, Color(deckHex: 0xE9E9E7)],
                        startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(deck.dark ? 0.55 : 0.22), radius: 3, y: 2.5)
            Circle().strokeBorder(
                LinearGradient(
                    colors: deck.dark
                        ? [Color.white.opacity(0.24), Color.white.opacity(0.03)]
                        : [Color.black.opacity(0.05), Color.black.opacity(0.1)],
                    startPoint: .top, endPoint: .bottom),
                lineWidth: 0.75)
            ForEach(Array([actions.left, actions.up, actions.right, actions.down].enumerated()), id: \.offset) { i, side in
                Button(action: side.action) {
                    Image(systemName: side.symbol)
                        .font(.system(size: size * 0.115, weight: .semibold))
                        .foregroundStyle(glyph)
                        .frame(width: size * 0.3, height: size * 0.3)
                        .contentShape(Rectangle())
                }
                .buttonStyle(DeckGlyphButtonStyle())
                .disabled(!side.enabled)
                .help(side.help)
                .accessibilityLabel(side.help)
                .offset(
                    x: [-1.0, 0, 1, 0][i] * size * 0.36,
                    y: [0.0, -1, 0, 1][i] * size * 0.36)
            }
            Button(action: actions.hub.action) {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: deck.dark ? [Color(deckHex: 0x2A2B2D), Color(deckHex: 0x3C3D40)] : [Color(deckHex: 0xEDEDEB), Color.white],
                            startPoint: .top, endPoint: .bottom))
                    .frame(width: size * 0.46, height: size * 0.46)
                    .overlay(Circle().strokeBorder(deck.dark ? Color.white.opacity(0.12) : Color.black.opacity(0.1), lineWidth: 0.75))
                    .overlay(
                        Image(systemName: actions.hub.symbol)
                            .font(.system(size: size * 0.16, weight: .medium))
                            .foregroundStyle(glyph)
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(DeckGlyphButtonStyle())
            .disabled(!actions.hub.enabled)
            .help(actions.hub.help)
            .accessibilityLabel(actions.hub.help)
        }
        .frame(width: size, height: size)
    }
}

/// A glyph that sinks and dims a little when pressed, and fades when it can do nothing.
struct DeckGlyphButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.55 : 1) : 0.35)
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

/// A row of meter lamps: how loud something is right now.
struct DeckMeter: View {
    let deck: DeckTheme
    /// `0...1`.
    let level: Float
    var segments = 14

    var body: some View {
        let lit = DeckLevelMath.litSegments(level, of: segments)
        HStack(spacing: 2.5) {
            ForEach(0..<segments, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i < lit ? (i >= segments - 3 ? DeckLamp.red : deck.ink) : deck.ink.opacity(0.12))
                    .frame(width: 5, height: 9)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Something a deck listens to: its glyph, its name, and how it is doing at the trailing edge.
struct DeckSourceRow<Trailing: View>: View {
    let deck: DeckTheme
    let name: String
    let symbol: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(deck.engrave)
                .frame(width: 16)
            DeckLegend(name, size: 11.5, color: deck.ink2)
            Spacer(minLength: 6)
            trailing
        }
        .frame(height: 16)
        .accessibilityElement(children: .ignore)
    }
}

/// A rounded chassis: the body a deck is built on, with its edge catching the light.
struct DeckChassis<Content: View>: View {
    let deck: DeckTheme
    var radius: CGFloat = 14
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(deck.chassis)
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: deck.dark
                            ? [Color.white.opacity(0.14), Color.black.opacity(0.5)]
                            : [Color.white.opacity(0.9), Color.black.opacity(0.16)],
                        startPoint: .top, endPoint: .bottom),
                    lineWidth: 1)
                .allowsHitTesting(false)
            )
            .shadow(color: .black.opacity(deck.dark ? 0.35 : 0.14), radius: 10, y: 5)
    }
}

/// Draws a deck built for `design` at whatever size it is given: scaled down, never up, so the
/// lettering and the hairlines keep their proportions. Extra height is handed to the deck itself.
struct DeckScaledToFit<Content: View>: View {
    let design: CGSize
    var minimumScale: CGFloat = 0.6
    @ViewBuilder var content: (_ height: CGFloat) -> Content

    /// The scale a deck is drawn at in a space of this height.
    static func scale(designHeight: CGFloat, available: CGFloat, minimum: CGFloat) -> CGFloat {
        guard designHeight > 0, available > 0 else { return minimum }
        return min(1, max(minimum, available / designHeight))
    }

    var body: some View {
        GeometryReader { geo in
            let scale = DeckScaledToFit<EmptyView>.scale(
                designHeight: design.height, available: geo.size.height, minimum: minimumScale)
            let height = max(design.height, geo.size.height / scale)
            content(height)
                .frame(width: design.width, height: height)
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: design.width * scale, height: geo.size.height, alignment: .topLeading)
        }
    }
}
