import SwiftUI
import UIKit
import WidgetKit
import YapCore

// What every one of Yap's widgets is built from: its colors, the two backgrounds, the
// locked and the empty state, cover art, and the small marks (a live dot, a pill, a
// mood ribbon) that have to look the same on all seven.
//
// A widget is neutral: the system's own label colors on the system's own background, so
// it follows light, dark, tinted and clear appearances and the dimmed night display by
// itself. Orange marks what is selected and nothing else. Red means the microphone is
// being recorded and nothing else.

// MARK: - Colors

enum YapWidgetTheme {
    /// Yap's orange, `#FF6B2C`. A selection mark and the arc of the main number, never a fill.
    static let accent = Color(red: 1.0, green: 0.420, blue: 0.173)
    /// The microphone is being recorded. Used for nothing else.
    static let recording = Color.red
    /// How strongly the selected pill is filled with the accent.
    static let selectionFillOpacity = 0.14
    /// How dark the bottom of a picture gets under white text.
    static let scrimOpacity = 0.62

    static let tileCornerRadius: CGFloat = 14
    static let coverCornerRadius: CGFloat = 16
    static let liveDotSize: CGFloat = 6
}

extension YapVibesRGBColor {
    var widgetColor: Color {
        Color(.sRGB, red: r, green: g, blue: b, opacity: 1)
    }
}

extension YapVibeMood {
    /// Calm first, heated last: the order of the ribbon.
    static let widgetScaleOrder: [YapVibeMood] = [.neutral, .happy, .sad, .surprised, .angry]

    /// One cool-to-warm scale with a neutral middle, the same steps the Vibes tab uses,
    /// each with its own value for a light and a dark background.
    var widgetScaleColor: Color {
        let (light, dark): (UInt32, UInt32)
        switch self {
        case .neutral: (light, dark) = (0x1B64BE, 0x84B9F3)
        case .happy: (light, dark) = (0x6AABF1, 0x2370CD)
        case .sad: (light, dark) = (0x9A9AA0, 0x6E6E73)
        case .surprised: (light, dark) = (0xF08A84, 0xB84645)
        case .angry: (light, dark) = (0xC9302F, 0xFF8D89)
        }
        return Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        })
    }

    /// How strongly a mood is drawn where there is only one color to draw with.
    var widgetMonochromeOpacity: Double {
        switch self {
        case .neutral: return 1.0
        case .happy: return 0.8
        case .sad: return 0.6
        case .surprised: return 0.42
        case .angry: return 0.26
        }
    }
}

/// The symbol for a sound in a day's Vibes.
enum YapWidgetSoundSymbol {
    static func name(for sound: YapVibesSoundTag) -> String {
        if let tag = YapSoundTag.allCases.first(where: {
            $0.isAcoustic && $0.displayLabel.caseInsensitiveCompare(sound.label) == .orderedSame
        }) {
            return tag.symbolName
        }
        switch sound.category.lowercased() {
        case "reaction": return "face.smiling"
        case "music": return "music.note"
        case "alert": return "bell"
        case "animal": return "pawprint"
        case "speech": return "bubble.left"
        default: return "waveform"
        }
    }
}

// MARK: - Backgrounds

extension View {
    /// The background of a widget made of text and controls. The system takes it away by
    /// itself where a widget has none: on the dimmed night display and in the clear and
    /// tinted appearances.
    func yapWidgetCardBackground() -> some View {
        containerBackground(.fill.tertiary, for: .widget)
    }

    /// The background of a widget that is a picture from edge to edge. Pair it with
    /// `contentMarginsDisabled()` on the widget's configuration.
    func yapWidgetArtBackground() -> some View {
        containerBackground(for: .widget) { Color.clear }
    }
}

extension Image {
    /// A picture in the tinted and clear appearances, where one left alone is a flat
    /// white block. A cover keeps its colors, as the sleeve of a record does. A photo is
    /// shown in grays: its brightness as opacity, so the dark of it is clear. Before
    /// iOS 18 there is no such appearance.
    @ViewBuilder
    func yapAccentedRendering(keepsColor: Bool) -> some View {
        if #available(iOS 18.0, *) {
            self.widgetAccentedRenderingMode(keepsColor ? .fullColor : .desaturated)
        } else {
            self
        }
    }
}

/// A soft gradient in a cover's own colors: what a day without a cover is drawn as, and
/// one whose cover could not be read. For full color only: in the tinted and clear
/// appearances it comes out as one flat white block, so ask `widgetRenderingMode` first.
struct YapWidgetPaletteGradient: View {
    let palette: YapVibesPalette

    var body: some View {
        let dominant = palette.dominant.widgetColor
        let secondary = palette.secondary.widgetColor
        let accent = palette.accent.widgetColor
        if #available(iOS 18.0, *) {
            MeshGradient(
                width: 3,
                height: 3,
                points: [
                    [0, 0], [0.5, 0], [1, 0],
                    [0, 0.5], [0.62, 0.42], [1, 0.5],
                    [0, 1], [0.5, 1], [1, 1],
                ],
                colors: [
                    accent, dominant, dominant,
                    dominant, dominant, secondary,
                    dominant, secondary, secondary,
                ]
            )
        } else {
            LinearGradient(
                colors: [accent, dominant, secondary],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }
}

/// Darkens the bottom of a picture so white text on it can be read.
struct YapWidgetScrim: View {
    var opacity: Double = YapWidgetTheme.scrimOpacity

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: .black.opacity(0), location: 0.35),
                .init(color: .black.opacity(opacity), location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .accessibilityHidden(true)
    }
}

/// A cover or a photo, filling whatever frame it is given; clip it to a shape outside.
///
/// The file is read through `YapWidgetImageLoader`, never at its full size. With no file,
/// or one that cannot be read, the palette's gradient is drawn instead.
///
/// In the tinted and clear appearances the system keeps how opaque a thing is and nothing
/// else about it. Whatever is opaque comes out as one flat white block, a gradient as
/// much as a color, and a picture shown in grays is its brightness as opacity. So nothing
/// opaque is ever under a picture (the gradient was, and the whole cover was a white
/// square), and the gradient is only drawn in full color. What is drawn there instead is
/// a faint tile: under a picture so a dark one in grays still has its square, and with
/// the glyph on it where there is no picture.
struct YapWidgetArtworkView: View {
    let fileURL: URL?
    let palette: YapVibesPalette
    var maxPixelSize: Int = YapWidgetImageLoader.grid
    /// Drawn where there is no picture, so a tile without one is not blank.
    var glyph: String?
    /// A cover: in the tinted and clear appearances it keeps its colors. A photo is left
    /// in grays there.
    var keepsColorInAccentedMode = false

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let isFullColor = renderingMode == .fullColor
        ZStack {
            if !isFullColor {
                // By name: inside a link, a style like "quaternary" is the link's tint.
                Rectangle().fill(Color.primary.opacity(0.14))
            }
            if let image = YapWidgetImageLoader.thumbnail(at: fileURL, maxPixelSize: maxPixelSize) {
                Color.clear.overlay {
                    Image(uiImage: image)
                        .resizable()
                        .yapAccentedRendering(keepsColor: keepsColorInAccentedMode)
                        .aspectRatio(contentMode: .fill)
                }
                .clipped()
            } else {
                if isFullColor {
                    YapWidgetPaletteGradient(palette: palette)
                }
                if let glyph {
                    Image(systemName: glyph)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(isFullColor ? Color.white.opacity(0.85) : Color.primary)
                        .widgetAccentable()
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Locked And Empty

/// What a widget shows in place of anything Privacy Lock hides: a lock and "Locked in
/// Yap", laid out for the family it is in. It is handed no private value at all.
struct YapWidgetLockedView: View {
    /// One more line under the title where there is room: "Privacy Lock is active".
    var detail: String?
    /// The short form for the one-line family: "Catch-Up locked".
    var inlineTitle: String?

    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryInline:
            Label(inlineTitle ?? YapWidgetPrivacy.lockedTitle, systemImage: "lock.fill")
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "lock.fill")
                    .font(.title3.weight(.semibold))
                    .widgetAccentable()
            }
            .accessibilityLabel(YapWidgetPrivacy.lockedTitle)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Label(YapWidgetPrivacy.lockedTitle, systemImage: "lock.fill")
                    .font(.headline)
                    .widgetAccentable()
                if let detail {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            VStack(spacing: 6) {
                Image(systemName: "lock.fill")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .widgetAccentable()
                Text(YapWidgetPrivacy.lockedTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                if let detail {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// A widget with nothing to show yet: a symbol, a title and a line saying how to change
/// that, with room for one button under them.
struct YapWidgetEmptyView<Action: View>: View {
    let symbolName: String
    let title: String
    var detail: String?
    @ViewBuilder var action: () -> Action

    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryInline:
            Label(title, systemImage: symbolName)
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: symbolName)
                    .font(.title3.weight(.semibold))
                    .widgetAccentable()
            }
            .accessibilityLabel(title)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Label(title, systemImage: symbolName)
                    .font(.headline)
                    .widgetAccentable()
                if let detail {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            VStack(spacing: 6) {
                Image(systemName: symbolName)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .widgetAccentable()
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                if let detail, family != .systemSmall {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }
                action()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

extension YapWidgetEmptyView where Action == EmptyView {
    init(symbolName: String, title: String, detail: String? = nil) {
        self.init(symbolName: symbolName, title: title, detail: detail) { EmptyView() }
    }
}

// MARK: - Small Marks

/// The dot that says the microphone is being recorded. Still, never pulsing: a widget is
/// a picture, not something that moves.
struct YapWidgetLiveDot: View {
    var size: CGFloat = YapWidgetTheme.liveDotSize

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        Circle()
            .fill(renderingMode == .fullColor ? AnyShapeStyle(YapWidgetTheme.recording) : AnyShapeStyle(.primary))
            .frame(width: size, height: size)
            .widgetAccentable()
            .accessibilityLabel("Live")
    }
}

/// A capsule with a title, a symbol, or both: the label of a button on a widget, and the
/// static badge where there is no button. Selected, it carries the accent.
struct YapWidgetPill: View {
    var title: String?
    var systemImage: String?
    var isSelected = false
    /// The capsule behind it. Off for a pill that sits inside another capsule.
    var showsBackground = true

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage {
                Image(systemName: systemImage)
            }
            if let title {
                Text(title)
            }
        }
        .font(.caption2.weight(isSelected ? .bold : .semibold))
        .monospacedDigit()
        .lineLimit(1)
        .foregroundStyle(foreground)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background {
            if showsBackground || isSelected {
                Capsule().fill(background)
            }
        }
        .widgetAccentable(isSelected)
    }

    private var foreground: AnyShapeStyle {
        guard isSelected else { return AnyShapeStyle(.secondary) }
        return renderingMode == .fullColor ? AnyShapeStyle(YapWidgetTheme.accent) : AnyShapeStyle(.primary)
    }

    private var background: AnyShapeStyle {
        guard isSelected, renderingMode == .fullColor else { return AnyShapeStyle(.quaternary) }
        return AnyShapeStyle(YapWidgetTheme.accent.opacity(YapWidgetTheme.selectionFillOpacity))
    }
}

/// A rounded tile behind an action on a widget.
struct YapWidgetTileBackground: View {
    var isRecording = false
    var cornerRadius: CGFloat = YapWidgetTheme.tileCornerRadius

    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.showsWidgetContainerBackground) private var showsBackground

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if isRecording, renderingMode == .fullColor {
            shape.fill(YapWidgetTheme.recording.opacity(0.16))
        } else if showsBackground {
            shape.fill(.quaternary)
        } else {
            // Where the system has taken the widget's background away, a tile is an outline.
            shape.strokeBorder(.quaternary, lineWidth: 1)
        }
    }
}

/// How the moods of a day or a week divide up, as one rounded bar. In full color each
/// mood has its place on the scale; with one color to draw in, each has its own strength.
struct YapWidgetMoodRibbon: View {
    let shares: [YapVibesMoodShare]
    var height: CGFloat = 6

    @Environment(\.widgetRenderingMode) private var renderingMode

    private var segments: [(mood: YapVibeMood, fraction: Double)] {
        YapVibeMood.widgetScaleOrder.compactMap { mood in
            let fraction = shares.first(where: { $0.vibeMood == mood })?.fraction ?? 0
            return fraction > 0 ? (mood, fraction) : nil
        }
    }

    var body: some View {
        let segments = segments
        let total = segments.reduce(0) { $0 + $1.fraction }
        GeometryReader { proxy in
            HStack(spacing: 1) {
                ForEach(segments, id: \.mood) { segment in
                    Rectangle()
                        .fill(style(for: segment.mood))
                        .frame(width: max(2, proxy.size.width * segment.fraction / max(total, 0.0001) - 1))
                }
            }
            .frame(width: proxy.size.width, alignment: .leading)
        }
        .frame(height: height)
        .background(.quaternary)
        .clipShape(Capsule())
        .widgetAccentable()
        .accessibilityHidden(true)
    }

    private func style(for mood: YapVibeMood) -> AnyShapeStyle {
        renderingMode == .fullColor
            ? AnyShapeStyle(mood.widgetScaleColor)
            : AnyShapeStyle(Color.primary.opacity(mood.widgetMonochromeOpacity))
    }
}

/// An open ring: how much of a goal is met. The arc is the accent in full color and the
/// tint elsewhere.
struct YapWidgetProgressRing: View {
    /// 0…1.
    let progress: Double
    var lineWidth: CGFloat = 10

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        ZStack {
            Circle()
                .stroke(.quaternary, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(1, max(0, progress)))
                .stroke(
                    renderingMode == .fullColor ? AnyShapeStyle(YapWidgetTheme.accent) : AnyShapeStyle(.primary),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .widgetAccentable()
        }
        .padding(lineWidth / 2)
        .accessibilityHidden(true)
    }
}
