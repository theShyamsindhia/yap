import SwiftUI

// MARK: - Hardware deck parts (keys, lamps, grille, screen, dot matrix, dial drawing)

/// A silk-screened legend: small capitals in the monospaced face, letter-spaced.
struct DeckLegend: View {
    let text: String
    var size: CGFloat = 8.5
    var color: Color
    var weight: Font.Weight = .medium

    init(_ text: String, size: CGFloat = 8.5, color: Color, weight: Font.Weight = .medium) {
        self.text = text
        self.size = size
        self.color = color
        self.weight = weight
    }

    var body: some View {
        Text(text.uppercased())
            .font(.deckMono(size, weight))
            .tracking(size * 0.09)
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
            .shadow(color: on ? color.opacity(0.95) : .clear, radius: size * 0.6)
            .shadow(color: on ? color.opacity(0.5) : .clear, radius: size * 1.5)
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

enum DeckPadTone: Equatable { case plain, ivory, orange, grey, ink }

/// A square key in its pocket, with an optional lamp above and a legend below. It is a real
/// button: it travels when pressed, and dims when there is nothing for it to do.
struct DeckPad: View {
    let deck: DeckTheme
    let label: String
    var symbol: String? = nil
    var tone: DeckPadTone = .plain
    var led: Color? = nil
    var ledOn = false
    var sub: String? = nil
    var height: CGFloat = 62
    var help: String = ""
    var enabled = true
    let action: () -> Void

    var body: some View {
        VStack(spacing: 5) {
            if let led {
                DeckLED(deck: deck, color: led, on: ledOn && enabled).frame(height: 8)
            }
            Button(action: action) { EmptyView() }
                .buttonStyle(DeckPadButtonStyle(deck: deck, label: label, symbol: symbol, tone: tone, height: height))
                .disabled(!enabled)
                .help(help)
                .accessibilityLabel(label.replacingOccurrences(of: "\n", with: " ").capitalized)
            if let sub {
                DeckLegend(sub, size: 7.5, color: deck.engrave)
            }
        }
    }
}

struct DeckPadButtonStyle: ButtonStyle {
    let deck: DeckTheme
    let label: String
    var symbol: String? = nil
    var tone: DeckPadTone = .plain
    var height: CGFloat = 62

    @Environment(\.isEnabled) private var isEnabled

    private var top: Color {
        switch tone {
        case .plain: return deck.keyTop
        case .ivory: return Color(deckHex: 0xF3F0E8)
        case .orange: return Color(red: 1, green: 0.42, blue: 0.19)
        case .grey: return Color(deckHex: 0x8B8E91)
        case .ink: return Color(deckHex: 0x303030)
        }
    }

    private var bottom: Color {
        switch tone {
        case .plain: return deck.keyBottom
        case .ivory: return Color(deckHex: 0xDEDAD0)
        case .orange: return Color(red: 0.93, green: 0.3, blue: 0.08)
        case .grey: return Color(deckHex: 0x74777A)
        case .ink: return Color(deckHex: 0x1C1C1C)
        }
    }

    private var ink: Color {
        switch tone {
        case .plain: return deck.keyInk
        case .ivory: return Color(deckHex: 0x1C1C1C)
        case .orange, .grey, .ink: return .white
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(deck.well)
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(LinearGradient(colors: pressed ? [bottom, top] : [top, bottom], startPoint: .top, endPoint: .bottom))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(deck.dark ? 0.2 : 0.9), Color.white.opacity(0)],
                                startPoint: .top, endPoint: .center),
                            lineWidth: 1)
                        .opacity(pressed ? 0.4 : 1)
                )
                .shadow(color: .black.opacity(deck.dark ? 0.6 : 0.2), radius: pressed ? 0.4 : 1.2, y: pressed ? 0.4 : 1.6)
                .padding(3)
                .offset(y: pressed ? 0.8 : 0)
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(label.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                        DeckLegend(line, size: 8.5, color: ink, weight: .semibold)
                    }
                }
                Spacer(minLength: 0)
                if let symbol {
                    HStack {
                        Spacer(minLength: 0)
                        Image(systemName: symbol)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(ink.opacity(0.82))
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 9)
            .offset(y: pressed ? 0.8 : 0)
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .opacity(isEnabled ? 1 : 0.45)
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .animation(.easeOut(duration: 0.08), value: pressed)
    }
}

/// A round matte key in a recessed pocket, legend beneath.
struct DeckRoundKey: View {
    let deck: DeckTheme
    let label: String
    let symbol: String
    var led: Color? = nil
    var ledOn = false
    var size: CGFloat = 50
    var help: String = ""
    var enabled = true
    let action: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Button(action: action) { EmptyView() }
                .buttonStyle(DeckRoundKeyButtonStyle(deck: deck, symbol: symbol, size: size))
                .disabled(!enabled)
                .help(help)
                .accessibilityLabel(label.capitalized)
            HStack(spacing: 5) {
                if let led { DeckLED(deck: deck, color: led, on: ledOn && enabled, size: 4) }
                DeckLegend(label, size: 8.5, color: deck.engrave, weight: .semibold)
            }
        }
    }
}

struct DeckRoundKeyButtonStyle: ButtonStyle {
    let deck: DeckTheme
    let symbol: String
    var size: CGFloat = 50

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        return ZStack {
            Circle()
                .fill(deck.well)
                .frame(width: size + 10, height: size + 10)
                .overlay(
                    Circle().strokeBorder(
                        LinearGradient(
                            colors: [Color.black.opacity(deck.dark ? 0.7 : 0.22), Color.white.opacity(deck.dark ? 0.1 : 0.8)],
                            startPoint: .top, endPoint: .bottom),
                        lineWidth: 1)
                )
            Circle()
                .fill(
                    LinearGradient(
                        colors: pressed ? [deck.keyBottom, deck.keyTop] : [deck.keyTop, deck.keyBottom],
                        startPoint: .top, endPoint: .bottom)
                )
                .frame(width: size, height: size)
                .overlay(
                    Circle().strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(deck.dark ? 0.16 : 0.9), Color.white.opacity(0)],
                            startPoint: .top, endPoint: .center),
                        lineWidth: 1)
                    .opacity(pressed ? 0.4 : 1)
                )
                .shadow(color: .black.opacity(deck.dark ? 0.6 : 0.2), radius: pressed ? 0.6 : 2, y: pressed ? 0.5 : 2)
                .offset(y: pressed ? 0.8 : 0)
            Image(systemName: symbol)
                .font(.system(size: size * 0.3, weight: .medium))
                .foregroundStyle(deck.keyInk)
                .offset(y: pressed ? 0.8 : 0)
        }
        .frame(width: size + 10, height: size + 10)
        .opacity(isEnabled ? 1 : 0.45)
        .contentShape(Circle())
        .animation(.easeOut(duration: 0.08), value: pressed)
    }
}

/// A rotary knob: skirt, cap and one index line. It shows a level; it is not turned by hand.
struct DeckKnob: View {
    let deck: DeckTheme
    var tone: DeckPadTone = .plain
    var size: CGFloat = 50
    /// Where the index points, in degrees clockwise from twelve o'clock.
    var angle: Double = -40

    private var colors: [Color] {
        switch tone {
        case .orange: return [Color(red: 1, green: 0.45, blue: 0.22), Color(red: 0.9, green: 0.28, blue: 0.07)]
        case .ivory: return [Color(deckHex: 0xF7F5EF), Color(deckHex: 0xD9D5CB)]
        default: return deck.dark ? [Color(deckHex: 0x3D4145), Color(deckHex: 0x222528)] : [Color.white, Color(deckHex: 0xE2E2E0)]
        }
    }

    private var index: Color {
        switch tone {
        case .orange: return .white
        case .ivory: return Color(deckHex: 0x1C1C1C)
        default: return deck.dark ? Color(deckHex: 0xECEAE4) : Color(deckHex: 0x1C1C1C)
        }
    }

    var body: some View {
        ZStack {
            Circle().fill(deck.well).frame(width: size + 8, height: size + 8)
            Circle()
                .fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
                .frame(width: size, height: size)
                .shadow(color: .black.opacity(deck.dark ? 0.6 : 0.25), radius: 3, y: 3)
            Circle()
                .fill(LinearGradient(colors: [colors[0], colors[1]], startPoint: .bottom, endPoint: .top))
                .frame(width: size * 0.6, height: size * 0.6)
                .overlay(Circle().strokeBorder(Color.white.opacity(deck.dark ? 0.1 : 0.7), lineWidth: 0.5))
            Capsule()
                .fill(index)
                .frame(width: 2, height: size * 0.17)
                .offset(y: -size * 0.385)
                .rotationEffect(.degrees(angle))
        }
        .frame(width: size + 8, height: size + 8)
        .accessibilityHidden(true)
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

/// Lettering set around a circle, centred on `centre` degrees clockwise from twelve o'clock.
struct DeckArcText: View {
    let text: String
    let radius: CGFloat
    var centre: Double = 0
    var step: Double = 3.2
    var size: CGFloat = 7
    var color: Color

    var body: some View {
        let chars = Array(text.uppercased())
        let start = centre - step * Double(chars.count - 1) / 2
        ZStack {
            ForEach(0..<chars.count, id: \.self) { i in
                Text(String(chars[i]))
                    .font(.deckMono(size, .medium))
                    .foregroundStyle(color)
                    .fixedSize()
                    .offset(y: -radius)
                    .rotationEffect(.degrees(start + step * Double(i)))
            }
        }
        .frame(width: radius * 2, height: radius * 2)
        .accessibilityHidden(true)
    }
}

struct DeckStatusPill: View {
    let deck: DeckTheme
    let text: String
    var color: Color = DeckLamp.green
    var lit = true

    var body: some View {
        HStack(spacing: 4.5) {
            Circle()
                .fill(lit ? color : deck.ink3)
                .frame(width: 4.5, height: 4.5)
                .shadow(color: lit ? color.opacity(0.8) : .clear, radius: 2)
            DeckLegend(text, size: 7.5, color: deck.ink2, weight: .semibold)
        }
        .padding(.horizontal, 6.5)
        .padding(.vertical, 3.5)
        .background(Capsule().fill(deck.ink.opacity(deck.dark ? 0.08 : 0.06)))
        .overlay(Capsule().strokeBorder(deck.ink.opacity(0.08), lineWidth: 0.5))
        .fixedSize()
    }
}

/// Four solid corner marks, as on a viewfinder or a card pocket.
struct DeckCornerMarks: View {
    var color: Color
    var length: CGFloat = 12
    var width: CGFloat = 1.5
    var radius: CGFloat = 10

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            Path { p in
                for (cx, cy, sx, sy) in [(0.0, 0.0, 1.0, 1.0), (w, 0.0, -1.0, 1.0), (0.0, h, 1.0, -1.0), (w, h, -1.0, -1.0)] {
                    p.move(to: CGPoint(x: cx, y: cy + sy * (radius + length)))
                    p.addLine(to: CGPoint(x: cx, y: cy + sy * radius))
                    p.addQuadCurve(to: CGPoint(x: cx + sx * radius, y: cy), control: CGPoint(x: cx, y: cy))
                    p.addLine(to: CGPoint(x: cx + sx * (radius + length), y: cy))
                }
            }
            .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A slotted screw head.
struct DeckScrew: View {
    let deck: DeckTheme
    var size: CGFloat = 13

    var body: some View {
        Circle()
            .fill(
                LinearGradient(
                    colors: deck.dark ? [Color(deckHex: 0x8D9195), Color(deckHex: 0x5C6064)] : [Color.white, Color(deckHex: 0xCFD0CE)],
                    startPoint: .top, endPoint: .bottom)
            )
            .frame(width: size, height: size)
            .overlay(Circle().strokeBorder(Color.black.opacity(0.35), lineWidth: 0.5))
            .overlay(
                Image(systemName: "asterisk")
                    .font(.system(size: size * 0.55, weight: .heavy))
                    .foregroundStyle(Color.black.opacity(deck.dark ? 0.55 : 0.35))
            )
            .shadow(color: .black.opacity(0.4), radius: 0.5, y: 0.5)
            .accessibilityHidden(true)
    }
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

/// The capsule housing: a black dot-matrix pill beside a jog dial. The pill is black glass in
/// both appearances; the housing and the dial follow the chassis.
struct DeckPillAndDial: View {
    let deck: DeckTheme
    let text: String
    var pillWidth: CGFloat = 226
    var pitch: CGFloat = 2.5
    /// What the four sides of the jog dial do, and what its hub does.
    var dial: DeckJogDial.Actions

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Capsule().fill(Color.black)
                Capsule()
                    .strokeBorder(
                        LinearGradient(colors: [Color.white.opacity(0.22), Color.white.opacity(0.04)], startPoint: .top, endPoint: .bottom),
                        lineWidth: 1)
                DeckDotMatrix(text: text, pitch: pitch)
                    .shadow(color: Color.white.opacity(0.35), radius: 1.5)
            }
            .frame(width: pillWidth, height: 58)
            DeckJogDial(deck: deck, size: 66, actions: dial)
        }
        .padding(9)
        .background(
            Capsule()
                .fill(
                    LinearGradient(
                        colors: deck.dark
                            ? [Color(deckHex: 0x1E1F21), Color(deckHex: 0x17181A)]
                            : [Color(deckHex: 0xE2E3E1), Color(deckHex: 0xD6D7D5)],
                        startPoint: .top, endPoint: .bottom))
        )
        .overlay(
            Capsule().strokeBorder(
                LinearGradient(
                    colors: deck.dark
                        ? [Color.black.opacity(0.7), Color.white.opacity(0.1)]
                        : [Color.black.opacity(0.16), Color.white],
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
        let glyph = deck.dark ? Color.white.opacity(0.6) : Color.black.opacity(0.42)
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: deck.dark ? [Color(deckHex: 0x45464A), Color(deckHex: 0x2C2D30)] : [Color.white, Color(deckHex: 0xE9E9E7)],
                        startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(deck.dark ? 0.55 : 0.22), radius: 3, y: 2.5)
            Circle().strokeBorder(deck.dark ? Color.white.opacity(0.1) : Color.black.opacity(0.07), lineWidth: 0.75)
            ForEach(Array([actions.left, actions.up, actions.right, actions.down].enumerated()), id: \.offset) { i, side in
                Button(action: side.action) {
                    Image(systemName: side.symbol)
                        .font(.system(size: size * 0.1, weight: .bold))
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
                            .font(.system(size: size * 0.13, weight: .bold))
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

/// A row of meter lamps for one source.
struct DeckMeterRow: View {
    let deck: DeckTheme
    let name: String
    let symbol: String
    /// `0...1`.
    let level: Float
    var segments = 14
    /// Greyed, with no lamps lit: the source is not there.
    var present = true
    /// The top three lamps are red, as on a level that is too hot. A meter of something that
    /// cannot be too loud (how lately an iPhone synced) leaves them plain.
    var showsPeak = true

    var body: some View {
        let lit = present ? DeckLevelMath.litSegments(level, of: segments) : 0
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(deck.ink2)
                .frame(width: 16)
            DeckLegend(name, size: 8.5, color: deck.ink2, weight: .semibold)
            Spacer(minLength: 6)
            HStack(spacing: 2.5) {
                ForEach(0..<segments, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(i < lit ? (showsPeak && i >= segments - 3 ? DeckLamp.red : deck.ink) : deck.ink.opacity(0.1))
                        .frame(width: 5, height: 9)
                }
            }
        }
        .opacity(present ? 1 : 0.5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) level")
        .accessibilityValue(present ? "\(Int(level * 100)) percent" : "Not connected")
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
