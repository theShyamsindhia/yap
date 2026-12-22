import SwiftUI

// MARK: - Hardware deck style (the look of Ambient, a live meeting and playback on the Mac)

/// Which piece of hardware the Mac's recording surfaces are drawn as. Chosen in Settings, kept in
/// `UserDefaults`, and read with `@AppStorage`, so every open window follows a change at once.
enum HardwareDeckStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    /// A black disc that keeps the hour, with a white hub and two lamp rings.
    case monolith
    /// A sampler: a black glass screen, a speaker grille and square keys.
    case teComposer
    /// A matte platter lit from its rim, a dot-matrix pill and a jog dial.
    case alabaster

    static let storageKey = "yap.hardwareDeckStyle"
    static let `default`: HardwareDeckStyle = .monolith

    var id: String { rawValue }

    var title: String {
        switch self {
        case .monolith: return "Monolith Disc"
        case .teComposer: return "TE Composer"
        case .alabaster: return "Alabaster"
        }
    }

    /// What VoiceOver says the style looks like, in place of the picture of it.
    var spokenDescription: String {
        switch self {
        case .monolith: return "A black hour platter, a white hub, two lamp rings and round keys"
        case .teComposer: return "A black glass screen, a speaker grille and square keys"
        case .alabaster: return "A matte platter lit from its rim, a dot-matrix pill and a jog dial"
        }
    }

    /// The style a stored value names. Anything this build does not know is the default.
    static func resolve(_ raw: String?) -> HardwareDeckStyle {
        raw.flatMap(HardwareDeckStyle.init(rawValue:)) ?? .default
    }

    /// The style kept in `defaults`.
    static func current(in defaults: UserDefaults = .standard) -> HardwareDeckStyle {
        resolve(defaults.string(forKey: storageKey))
    }

    /// Keeps `style` in `defaults`. `@AppStorage` readers of `storageKey` follow it.
    static func store(_ style: HardwareDeckStyle, in defaults: UserDefaults = .standard) {
        defaults.set(style.rawValue, forKey: storageKey)
    }
}

// MARK: - Theme

/// Every colour one hardware look uses, for one system appearance. Each style keeps what makes
/// it itself in both appearances: the Monolith's platter stays black with a white hub, the
/// Composer's screen stays black glass, and Alabaster's pill stays a black dot matrix.
struct DeckTheme: Equatable {
    let style: HardwareDeckStyle
    /// Whether the chassis is dark. Lamps, pockets and highlights are drawn for it.
    let dark: Bool
    let chassisTop: Color
    let chassisBottom: Color
    /// The recessed pane beside the chassis.
    let panel: Color
    let card: Color
    let cardStroke: Color
    let seamDark: Color
    let seamLight: Color
    let ink: Color
    let ink2: Color
    let ink3: Color
    /// The pocket a key sits in.
    let well: Color
    let keyTop: Color
    let keyBottom: Color
    let keyInk: Color
    /// Legends printed on the chassis.
    let engrave: Color

    var chassis: LinearGradient {
        LinearGradient(colors: [chassisTop, chassisBottom], startPoint: .top, endPoint: .bottom)
    }

    static func resolve(_ style: HardwareDeckStyle, scheme: ColorScheme) -> DeckTheme {
        switch (style, scheme == .dark) {
        case (.monolith, true): return monolithDark
        case (.monolith, false): return monolithLight
        case (.teComposer, true): return teDark
        case (.teComposer, false): return teLight
        case (.alabaster, true): return alabasterDark
        case (.alabaster, false): return alabasterLight
        }
    }

    /// Anodised black disc deck.
    static let monolithDark = DeckTheme(
        style: .monolith, dark: true,
        chassisTop: Color(deckHex: 0x202021), chassisBottom: Color(deckHex: 0x1A1A1B),
        panel: Color(deckHex: 0x131314), card: Color(deckHex: 0x1F1F20),
        cardStroke: Color.white.opacity(0.07),
        seamDark: Color(deckHex: 0x09090A), seamLight: Color.white.opacity(0.06),
        ink: Color(deckHex: 0xEDEDEA), ink2: Color(deckHex: 0xEDEDEA).opacity(0.62),
        ink3: Color(deckHex: 0xEDEDEA).opacity(0.38),
        well: Color(deckHex: 0x0C0C0D), keyTop: Color(deckHex: 0x29292A), keyBottom: Color(deckHex: 0x1F1F20),
        keyInk: Color(deckHex: 0xD8D8D5), engrave: Color(deckHex: 0x9A9A98))

    /// The same black disc set into bead-blasted silver.
    static let monolithLight = DeckTheme(
        style: .monolith, dark: false,
        chassisTop: Color(deckHex: 0xE9E9E7), chassisBottom: Color(deckHex: 0xDCDCDA),
        panel: Color(deckHex: 0xF5F5F3), card: Color.white,
        cardStroke: Color.black.opacity(0.08),
        seamDark: Color.black.opacity(0.14), seamLight: Color.white.opacity(0.95),
        ink: Color(deckHex: 0x141414), ink2: Color(deckHex: 0x141414).opacity(0.62),
        ink3: Color(deckHex: 0x141414).opacity(0.4),
        well: Color(deckHex: 0xC3C4C2), keyTop: Color.white, keyBottom: Color(deckHex: 0xECECEA),
        keyInk: Color(deckHex: 0x1C1C1C), engrave: Color(deckHex: 0x606163))

    /// Dark slate sampler.
    static let teDark = DeckTheme(
        style: .teComposer, dark: true,
        chassisTop: Color(deckHex: 0x2E3235), chassisBottom: Color(deckHex: 0x272A2D),
        panel: Color(deckHex: 0x1D2023), card: Color(deckHex: 0x2A2E31),
        cardStroke: Color.white.opacity(0.07),
        seamDark: Color(deckHex: 0x15171A), seamLight: Color.white.opacity(0.07),
        ink: Color(deckHex: 0xECEAE4), ink2: Color(deckHex: 0xECEAE4).opacity(0.64),
        ink3: Color(deckHex: 0xECEAE4).opacity(0.4),
        well: Color(deckHex: 0x17191B), keyTop: Color(deckHex: 0x383C40), keyBottom: Color(deckHex: 0x2C3033),
        keyInk: Color(deckHex: 0xDCDAD4), engrave: Color(deckHex: 0x9FA3A6))

    /// The sampler in its pale grey shell: the screen is still black glass.
    static let teLight = DeckTheme(
        style: .teComposer, dark: false,
        chassisTop: Color(deckHex: 0xDFE0DE), chassisBottom: Color(deckHex: 0xD2D3D1),
        panel: Color(deckHex: 0xF4F4F2), card: Color.white,
        cardStroke: Color.black.opacity(0.08),
        seamDark: Color.black.opacity(0.16), seamLight: Color.white.opacity(0.9),
        ink: Color(deckHex: 0x141414), ink2: Color(deckHex: 0x141414).opacity(0.62),
        ink3: Color(deckHex: 0x141414).opacity(0.4),
        well: Color(deckHex: 0xB9BAB8), keyTop: Color(deckHex: 0xF7F7F5), keyBottom: Color(deckHex: 0xE5E5E3),
        keyInk: Color(deckHex: 0x1C1C1C), engrave: Color(deckHex: 0x5A5B5D))

    /// Matte white with frosted panels.
    static let alabasterLight = DeckTheme(
        style: .alabaster, dark: false,
        chassisTop: Color(deckHex: 0xEDEDEB), chassisBottom: Color(deckHex: 0xE3E3E1),
        panel: Color(deckHex: 0xF6F6F4), card: Color.white,
        cardStroke: Color.black.opacity(0.08),
        seamDark: Color.black.opacity(0.13), seamLight: Color.white.opacity(0.95),
        ink: Color(deckHex: 0x141414), ink2: Color(deckHex: 0x141414).opacity(0.6),
        ink3: Color(deckHex: 0x141414).opacity(0.38),
        well: Color(deckHex: 0xC6C7C5), keyTop: Color.white, keyBottom: Color(deckHex: 0xEFEFED),
        keyInk: Color(deckHex: 0x1C1C1C), engrave: Color(deckHex: 0x626361))

    /// The same matte stone after dark: smoked graphite, with the rim still lit.
    static let alabasterDark = DeckTheme(
        style: .alabaster, dark: true,
        chassisTop: Color(deckHex: 0x2C2D2F), chassisBottom: Color(deckHex: 0x242527),
        panel: Color(deckHex: 0x1B1C1D), card: Color(deckHex: 0x292A2C),
        cardStroke: Color.white.opacity(0.07),
        seamDark: Color(deckHex: 0x111213), seamLight: Color.white.opacity(0.07),
        ink: Color(deckHex: 0xEFEEEA), ink2: Color(deckHex: 0xEFEEEA).opacity(0.62),
        ink3: Color(deckHex: 0xEFEEEA).opacity(0.38),
        well: Color(deckHex: 0x131415), keyTop: Color(deckHex: 0x434447), keyBottom: Color(deckHex: 0x313235),
        keyInk: Color(deckHex: 0xEAE9E5), engrave: Color(deckHex: 0xA6A7A9))
}

/// Yap's lamp colours on a deck.
enum DeckLamp {
    /// The caret orange from the app icon (`Palette.accent`).
    static let orange = Palette.accent
    static let orangeDeep = Color(red: 0.86, green: 0.27, blue: 0.07)
    static let amber = Color(red: 1, green: 0.66, blue: 0.2)
    static let green = Color(red: 0.25, green: 0.84, blue: 0.47)
    static let red = Color(red: 0.95, green: 0.22, blue: 0.2)
    /// Black glass.
    static let oled = Color(red: 0.02, green: 0.02, blue: 0.025)
    /// The ink a black glass screen is written in.
    static let screenInk = Color(deckHex: 0xF4F2EC)
    static let ivory = Color(deckHex: 0xEDEAE2)
}

extension Color {
    /// `0xRRGGBB`.
    init(deckHex hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

extension Font {
    static func deckUI(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    static func deckMono(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

// MARK: - Clock text

enum DeckClock {
    /// `42:18`, and `1:02:07` past the hour: what a deck's readout shows.
    static func elapsed(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
            : String(format: "%02d:%02d", s / 60, s % 60)
    }

    /// `MM:SS` only, for a readout with room for five characters: the minutes run past 59.
    static func minutes(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        return String(format: "%02d:%02d", min(999, s / 60), s % 60)
    }
}
