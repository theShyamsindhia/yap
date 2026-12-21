import SwiftUI
import YapCore

// The three platters: the white halo disc, the black disc with its lamp rings, and the
// slate scrub wheel. Each is drawn from what is really there: the microphone's level, how
// far into the hour a session is, who spoke when, where the playhead stands.

// MARK: - Alabaster · Halo Disc

/// The white housing's platter: white on white, lit from its rim.
///
/// Listening, its ring of marks is the microphone's level over the last while, the newest
/// in orange. Playing, it is a scrub wheel: the whole recording once round, dark up to the
/// playhead.
struct YapDeckHaloDisc<Centre: View>: View {
    let deck: YapDeck
    var size: CGFloat = 262
    var label: String?
    /// Listening: the newest levels, oldest first, at most 112 of them. Playing: how much
    /// was said in each of 120 parts of the recording.
    var levels: [Double]
    /// Where the playhead is, 0 to 1. `nil` while this is a listening platter.
    var progress: Double?
    /// The ring is live: the newest marks are lit orange.
    var isLive = true
    @ViewBuilder var centre: Centre

    var body: some View {
        let k = size / 296
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color.white, Color.white.opacity(0)],
                        center: .center, startRadius: 118 * k, endRadius: 148 * k)
                )
            Circle()
                .fill(LinearGradient(colors: [Color(hex: 0xC9CAC8), Color(hex: 0xE9E9E7)], startPoint: .top, endPoint: .bottom))
                .frame(width: 262 * k, height: 262 * k)
                .shadow(color: .black.opacity(0.2), radius: 14 * k, y: 10 * k)
            Circle()
                .fill(LinearGradient(colors: [Color.white, Color(hex: 0xF3F3F1)], startPoint: .top, endPoint: .bottom))
                .frame(width: 252 * k, height: 252 * k)
                .overlay(Circle().strokeBorder(Color.white, lineWidth: 3).shadow(color: .white, radius: 5))
                .shadow(color: Color.white.opacity(0.95), radius: 13 * k)
            Canvas { ctx, canvas in
                marks(ctx, canvas, k)
            }
            Circle()
                .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.75)
                .frame(width: 118 * k, height: 118 * k)
            centre
            if let label {
                YapDeckLegend(label, size: 8.5, color: deck.ink2, weight: .semibold)
                    .offset(y: 78 * k)
            }
        }
        .frame(width: size, height: size)
    }

    private func marks(_ ctx: GraphicsContext, _ canvas: CGSize, _ k: CGFloat) {
        let dial = YapDeckDial(ctx: ctx, centre: CGPoint(x: canvas.width / 2, y: canvas.height / 2))
        let rim = 112 * k
        if let progress {
            for i in 0..<120 {
                let level = YapDeckLevelBars.level(at: i, of: 120, in: levels, live: false)
                let length = (3 + CGFloat(level) * 15) * k
                let color = Double(i) / 120 <= progress ? Color.black.opacity(0.74) : Color.black.opacity(0.17)
                dial.tick(Double(i) * 3, from: rim - length, to: rim, color, width: 1.6)
            }
            let angle = progress * 360
            dial.tick(angle, from: 62 * k, to: rim + 5 * k, YapDeckInk.orange, width: 2)
            let knob = dial.point(76 * k, angle)
            let ring = Path(ellipseIn: CGRect(x: knob.x - 6, y: knob.y - 6, width: 12, height: 12))
            ctx.fill(ring, with: .color(.white))
            ctx.stroke(ring, with: .color(YapDeckInk.orange), lineWidth: 2)
        } else {
            // 112 marks of level and a gap of eight before the ring comes round again.
            for i in 0..<120 {
                let level = i < 112 ? YapDeckLevelBars.level(at: i, of: 112, in: levels, live: true) : 0
                var length = (3 + CGFloat(level) * 15) * k
                let color: Color
                if i >= 112 {
                    length = 2
                    color = Color.black.opacity(0.12)
                } else if i >= 104, isLive, level > 0.07 {
                    color = YapDeckInk.orange
                } else {
                    color = Color.black.opacity(0.2 + 0.25 * level)
                }
                dial.tick(Double(i) * 3, from: rim - length, to: rim, color, width: 1.6)
            }
            for a in [45.0, 135, 225, 315] {
                dial.dot(a, radius: 36 * k, size: 3.5, Color.black.opacity(0.16))
            }
            for a in [62.0, 240, 300] {
                dial.tick(a, from: 66 * k, to: 76 * k, Color.black.opacity(0.55), width: 1.6)
            }
        }
    }
}

/// The small pin at the middle of the halo disc while it listens.
struct YapDeckHaloPin: View {
    var body: some View {
        Circle()
            .fill(LinearGradient(colors: [Color(hex: 0xFDFDFC), Color(hex: 0xE4E4E2)], startPoint: .top, endPoint: .bottom))
            .frame(width: 13, height: 13)
            .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
    }
}

/// The raised button at the middle of the halo disc while it plays.
struct YapDeckHaloHub<Content: View>: View {
    var diameter: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        ZStack {
            Circle()
                .fill(LinearGradient(colors: [Color.white, Color(hex: 0xEBEBE9)], startPoint: .top, endPoint: .bottom))
                .frame(width: diameter, height: diameter)
                .shadow(color: .black.opacity(0.18), radius: 4, y: 3)
                .overlay(Circle().strokeBorder(Color.black.opacity(0.07), lineWidth: 0.75))
            content
        }
    }
}

// MARK: - Monolith · Black Disc

/// The black housing's platter: a recessed black disc with a luminous white hub. The tick
/// ring is lit as far as `sweep`, clockwise from twelve o'clock, and so are its two rings
/// of lamps wherever there was something to light them for.
struct YapDeckMonoPlatter<Hub: View>: View {
    let deck: YapDeck
    var size: CGFloat = 312
    var sweep: Double
    /// The white hub's diameter.
    var hub: CGFloat = 100
    var quarters: [String]? = ["00", "15", "30", "45"]
    var arc: String?
    /// The outer ring of 90 lamps: how much there was in each part, 0 to 1.
    var outer: [Double]
    /// The inner ring of 72 lamps, lit amber.
    var inner: [Double]
    /// Lamps past the sweep that have something to show are lit faintly, not left dark:
    /// on a scrub platter the whole recording is there, played or not.
    var showsAhead = false
    @ViewBuilder var content: Hub

    var body: some View {
        let k = size / 348
        let well = hub + 18
        let seamInner = well / 2 + 4
        let band = seamInner + 30 * k
        ZStack {
            Circle().fill(Color.black)
                .overlay(
                    Circle().strokeBorder(
                        LinearGradient(colors: [Color.black, Color.white.opacity(0.14)], startPoint: .top, endPoint: .bottom),
                        lineWidth: 1.25)
                )
            Circle()
                .fill(LinearGradient(colors: [Color(hex: 0x29292A), Color(hex: 0x1B1B1C)], startPoint: .top, endPoint: .bottom))
                .padding(5)
                .overlay(
                    Circle()
                        .strokeBorder(
                            LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0.02)], startPoint: .top, endPoint: .bottom),
                            lineWidth: 1)
                        .padding(5)
                )
            Canvas { ctx, canvas in
                engrave(ctx, canvas, k, seamInner: seamInner, band: band)
            }
            if let quarters {
                ForEach(Array(quarters.enumerated()), id: \.offset) { i, label in
                    Text(label)
                        .font(.deckMono(7.5))
                        .foregroundStyle(deck.engrave)
                        .offset(x: [0.0, 110, 0, -110][i] * k, y: [-110.0, 0, 110, 0][i] * k)
                }
            }
            if let arc {
                YapDeckArcText(text: arc, radius: (seamInner + band) / 2 + 3, centre: 0, step: 3.3, size: 6.5, color: deck.engrave)
            }
            Circle().fill(Color.black).frame(width: well, height: well)
                .overlay(
                    Circle().strokeBorder(
                        LinearGradient(colors: [Color.black, Color.white.opacity(0.16)], startPoint: .top, endPoint: .bottom),
                        lineWidth: 1)
                )
            Circle()
                .fill(RadialGradient(colors: [Color.white, Color(hex: 0xE6E6E2)], center: .center, startRadius: hub * 0.1, endRadius: hub * 0.52))
                .frame(width: hub, height: hub)
                .shadow(color: Color.white.opacity(0.34), radius: 14)
            content
        }
        .frame(width: size, height: size)
    }

    private func engrave(_ ctx: GraphicsContext, _ canvas: CGSize, _ k: CGFloat, seamInner: CGFloat, band: CGFloat) {
        let dial = YapDeckDial(ctx: ctx, centre: CGPoint(x: canvas.width / 2, y: canvas.height / 2))
        let seam = Color.black.opacity(0.75)
        for a in [62.0, 298] {
            dial.tick(a, from: seamInner, to: 168 * k, seam, width: 1)
            dial.tick(a + 0.35, from: seamInner, to: 168 * k, Color.white.opacity(0.05), width: 0.5)
        }
        dial.tick(180, from: seamInner, to: band, seam, width: 1)
        dial.arc(radius: band, from: 0, to: 360, seam, width: 1)
        for i in 0..<120 {
            let a = Double(i) * 3
            let major = i % 10 == 0
            let heard = a <= sweep
            dial.tick(
                a, from: (major ? 150 : 155) * k, to: 162 * k,
                Color.white.opacity(heard ? (major ? 0.9 : 0.55) : (major ? 0.3 : 0.16)), width: major ? 1.4 : 1)
        }
        dial.tick(sweep, from: 144 * k, to: 165 * k, YapDeckInk.orange, width: 2)
        let lamp = max(2, 2.6 * k)
        for i in 0..<90 {
            let a = Double(i) * 4
            let level = outer.isEmpty ? 0 : outer[min(outer.count - 1, i * outer.count / 90)]
            dial.dot(a, radius: 136 * k, size: lamp, lampColor(YapDeckInk.lamp, level: level, threshold: 0.1, angle: a))
        }
        for i in 0..<72 {
            let a = Double(i) * 5
            let level = inner.isEmpty ? 0 : inner[min(inner.count - 1, i * inner.count / 72)]
            dial.dot(a, radius: 124 * k, size: lamp, lampColor(YapDeckInk.amber, level: level, threshold: 0.1, angle: a))
        }
    }

    private func lampColor(_ color: Color, level: Double, threshold: Double, angle: Double) -> Color {
        guard level > threshold else { return Color.white.opacity(0.1) }
        if angle <= sweep { return color }
        return showsAhead ? color.opacity(0.3) : Color.white.opacity(0.1)
    }
}

// MARK: - TE Composer · Slate Wheel

/// A stretch one person spoke for, as angles round the slate wheel.
struct YapDeckVoiceArc: Equatable {
    var from: Double
    var to: Double
    var color: Color
}

/// The sampler's scrub platter: a slate wheel with a knurled rim, who spoke when as
/// coloured arcs, an orange playhead, and an ivory cap in the middle.
struct YapDeckSlatePlatter<Cap: View>: View {
    let deck: YapDeck
    var size: CGFloat = 208
    /// Where the playhead is, 0 to 1.
    var progress: Double
    var voices: [YapDeckVoiceArc]
    @ViewBuilder var cap: Cap

    var body: some View {
        let r = size / 2
        ZStack {
            Circle().fill(deck.well)
                .overlay(
                    Circle().strokeBorder(
                        LinearGradient(colors: [Color.black.opacity(0.8), Color.white.opacity(0.12)], startPoint: .top, endPoint: .bottom),
                        lineWidth: 1)
                )
            Circle()
                .fill(LinearGradient(colors: [Color(hex: 0x363A3E), Color(hex: 0x1D2023)], startPoint: .top, endPoint: .bottom))
                .padding(4)
                .overlay(
                    Circle()
                        .strokeBorder(
                            LinearGradient(colors: [Color.white.opacity(0.2), Color.white.opacity(0.02)], startPoint: .top, endPoint: .bottom),
                            lineWidth: 1)
                        .padding(4)
                )
                .shadow(color: .black.opacity(0.5), radius: 6, y: 5)
            Canvas { ctx, canvas in
                let dial = YapDeckDial(ctx: ctx, centre: CGPoint(x: canvas.width / 2, y: canvas.height / 2))
                let at = progress * 360
                for i in 0..<120 {
                    let a = Double(i) * 3
                    let major = i % 10 == 0
                    dial.tick(
                        a, from: r - (major ? 17 : 13), to: r - 8,
                        Color.white.opacity(a <= at ? (major ? 0.9 : 0.5) : (major ? 0.32 : 0.17)), width: major ? 1.4 : 1)
                }
                for ring in [0.66, 0.56, 0.46] {
                    dial.arc(radius: r * ring, from: 0, to: 360, Color.black.opacity(0.45), width: 1)
                }
                for voice in voices where voice.to > voice.from {
                    dial.arc(
                        radius: r * 0.76, from: voice.from, to: voice.to,
                        voice.color.opacity(voice.from <= at ? 1 : 0.42), width: 3)
                }
                dial.tick(at, from: r * 0.3, to: r - 6, YapDeckInk.orange, width: 2)
                let knob = dial.point(r * 0.76, at)
                let ring = Path(ellipseIn: CGRect(x: knob.x - 6.5, y: knob.y - 6.5, width: 13, height: 13))
                ctx.fill(ring, with: .color(Color(hex: 0x1D2023)))
                ctx.stroke(ring, with: .color(YapDeckInk.orange), lineWidth: 2)
            }
            cap
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Pins Round a Scrub Platter

/// A mark or a photo pinned to its place in a recording.
struct YapDeckPin: Identifiable, Equatable {
    enum Kind: Equatable {
        case mark
        case visual(YapVisualMoment)
    }

    let id: String
    /// Where in the recording it belongs, in seconds.
    var time: Double
    var kind: Kind
}

/// Marks and photos standing off the rim of a platter, each tied to its place on the rim by
/// a hairline. Two that belong almost at the same place stand side by side, and their
/// hairlines still end where each belongs.
struct YapDeckPinRing: View {
    let deck: YapDeck
    /// The platter's radius.
    let radius: CGFloat
    var reach: CGFloat = 24
    var pin: CGFloat = 28
    let pins: [YapDeckPin]
    /// How long the recording is, in seconds.
    let duration: Double
    var onTap: (YapDeckPin) -> Void

    /// The most pins a ring shows. A recording with more keeps the ones spread furthest
    /// across it, and all of them are listed under Moments.
    static let limit = 14

    var body: some View {
        let orbit = radius + reach
        let shown = Self.shown(pins)
        let angles = shown.map { YapPlaybackScrub.angle(forTime: $0.time, duration: duration) }
        // Far enough apart that two badges do not touch.
        let separation = Double(pin + 4) / Double(orbit) * 180 / .pi
        let placed = YapPlaybackScrub.pinAngles(angles, minimumSeparation: separation)
        ZStack {
            Canvas { ctx, canvas in
                let dial = YapDeckDial(ctx: ctx, centre: CGPoint(x: canvas.width / 2, y: canvas.height / 2))
                for index in shown.indices {
                    var line = Path()
                    line.move(to: dial.point(radius - 1, angles[index]))
                    line.addLine(to: dial.point(orbit - pin / 2, placed[index]))
                    ctx.stroke(line, with: .color(deck.ink.opacity(0.38)), style: StrokeStyle(lineWidth: 1, lineCap: .round))
                }
            }
            .allowsHitTesting(false)
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                let a = (placed[index] - 90) * .pi / 180
                Button {
                    YapHaptics.light()
                    onTap(item)
                } label: {
                    badge(item.kind)
                        .frame(width: pin, height: pin)
                        // A finger needs more than twenty-eight points.
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                }
                .buttonStyle(YapDeckPressStyle())
                .offset(x: orbit * CGFloat(cos(a)), y: orbit * CGFloat(sin(a)))
                .accessibilityLabel(label(item))
                .accessibilityHint("Moves the playhead here")
                .accessibilityIdentifier("playback_pin")
            }
        }
        .frame(width: 2 * orbit + pin, height: 2 * orbit + pin)
    }

    /// The pins that are shown: all of them, or `limit` spread evenly through them.
    static func shown(_ pins: [YapDeckPin]) -> [YapDeckPin] {
        let sorted = pins.sorted { $0.time < $1.time }
        guard sorted.count > limit else { return sorted }
        return (0..<limit).map { sorted[$0 * (sorted.count - 1) / (limit - 1)] }
    }

    private func label(_ item: YapDeckPin) -> String {
        let at = YapCameraReadout.clock(item.time)
        switch item.kind {
        case .mark: return "Mark at \(at)"
        case .visual(let moment): return "\(moment.displayLabel) at \(at)"
        }
    }

    @ViewBuilder
    private func badge(_ kind: YapDeckPin.Kind) -> some View {
        switch kind {
        case .mark:
            Circle()
                .fill(deck.dark ? Color(hex: 0x2E3134) : Color.white)
                .overlay(Circle().strokeBorder(deck.dark ? Color.white.opacity(0.22) : Color.black.opacity(0.1), lineWidth: 0.75))
                .overlay(
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: pin * 0.42, weight: .semibold))
                        .foregroundStyle(YapDeckInk.orange)
                )
                .shadow(color: .black.opacity(deck.dark ? 0.6 : 0.2), radius: 3, y: 2)
        case .visual(let moment):
            YapDeckVisualThumb(moment: moment, width: pin, height: pin, radius: pin / 2, showsDuration: false)
                .overlay(Circle().strokeBorder(Color.white.opacity(deck.dark ? 0.9 : 1), lineWidth: 1.75))
                .overlay(alignment: .bottomTrailing) {
                    if moment.isVideo {
                        Image(systemName: "video.fill")
                            .font(.system(size: 6.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 13, height: 13)
                            .background(Color.black.opacity(0.8), in: Circle())
                            .offset(x: 3, y: 3)
                    }
                }
                .shadow(color: .black.opacity(deck.dark ? 0.6 : 0.25), radius: 3, y: 2)
        }
    }
}

// MARK: - Scrubbing

/// Makes a platter something to scrub with: a touch on it moves the playhead to where the
/// finger is, and a finger going round it takes the playhead along, stopping at either
/// end of the recording. The middle of the platter is left to whatever button is there.
struct YapDeckScrubSurface: ViewModifier {
    /// The platter's diameter.
    let size: CGFloat
    /// Touches nearer the centre than this are the hub's.
    let hubRadius: CGFloat
    /// Where the playhead is, 0 to 1.
    let progress: Double
    let duration: Double
    /// The playhead is wanted at this many seconds. `true` while a finger is still down.
    let onScrub: (Double, Bool) -> Void

    @State private var drag: YapRotaryDrag?
    @State private var startAngle: Double = 0
    /// The touch began on the hub or off the platter, and is not a scrub.
    @State private var isIgnoring = false
    @State private var lastDetent = -1

    func body(content: Content) -> some View {
        content
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        guard duration > 0, !isIgnoring else { return }
                        let centre = Double(size) / 2
                        let x = Double(value.location.x)
                        let y = Double(value.location.y)
                        let angle = YapRotary.angle(x: x, y: y, centreX: centre, centreY: centre)
                        if var current = drag {
                            // Close to the centre a small movement is a large angle.
                            guard YapRotary.distance(x: x, y: y, centreX: centre, centreY: centre) > Double(hubRadius) * 0.5 else { return }
                            current.move(to: angle)
                            drag = current
                            seek(to: YapPlaybackScrub.angle(startAngle: startAngle, turned: current.turned), isDragging: true)
                        } else {
                            let reach = YapRotary.distance(x: x, y: y, centreX: centre, centreY: centre)
                            guard reach > Double(hubRadius), reach <= centre + 8 else {
                                isIgnoring = true
                                return
                            }
                            drag = YapRotaryDrag(startAngle: angle)
                            startAngle = angle
                            YapHaptics.light()
                            seek(to: angle, isDragging: true)
                        }
                    }
                    .onEnded { _ in
                        if let drag {
                            seek(to: YapPlaybackScrub.angle(startAngle: startAngle, turned: drag.turned), isDragging: false)
                        }
                        drag = nil
                        isIgnoring = false
                        lastDetent = -1
                    }
            )
            .accessibilityElement(children: .contain)
    }

    private func seek(to angle: Double, isDragging: Bool) {
        // A soft click every thirty degrees, as a wheel with detents gives.
        let detent = Int(angle / 30)
        if isDragging, lastDetent >= 0, detent != lastDetent {
            YapHaptics.light()
        }
        lastDetent = detent
        onScrub(YapPlaybackScrub.time(forAngle: angle, duration: duration), isDragging)
    }
}

extension View {
    func yapDeckScrubSurface(
        size: CGFloat,
        hubRadius: CGFloat,
        progress: Double,
        duration: Double,
        onScrub: @escaping (Double, Bool) -> Void
    ) -> some View {
        modifier(YapDeckScrubSurface(size: size, hubRadius: hubRadius, progress: progress, duration: duration, onScrub: onScrub))
    }
}
