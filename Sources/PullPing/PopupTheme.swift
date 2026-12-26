import AppKit
import SwiftUI

// Pop-up kit, part 1 of 2: themes. App-neutral (no app types), so it can move into a shared vendored kit unchanged.
// A new theme is one more `static let` below, added to `all`; the shapes (PopupStyles.swift) read only these tokens.

/// How much a pop-up asks of the user; the theme gives each level its hue. Always shown with a symbol and a word too.
/// `waiting`: someone else's turn (the open pop-up's lists only; no notification asks for that).
enum PopupLevel: CaseIterable, Sendable { case needsYou, good, bad, merged, neutral, info, waiting }

/// What an item is: its word, and the tile's colour, shape and icon. A kind's colour is never a state's (`PopupLevel`), and the
/// shape, icon and word say the same without it.
struct PopupKind: Equatable {
    /// The tile's outline: a circle, a rounded square, a speech bubble.
    enum Outline { case circle, square, bubble }
    let word: String
    /// The word in a long list, where each item has one line.
    var short: String?
    let symbol: String
    let outline: Outline
    /// The word's colour on a card.
    let hue: Color
    /// The tile, and the icon on it.
    let tile: Color
    let tileInk: Color
}

/// Every colour, font, radius and stroke a pop-up shape draws with. Colours are dynamic (light and dark).
struct PopupTheme: Identifiable {
    /// A level's three colours: words and symbols, the pill behind them, and the circle.
    struct Tone {
        var hue: Color
        var pill: Color
        var pastel: Color
    }

    let id: String
    let name: String

    // Surfaces. The Island, the group block and the open pop-up's header take the gradient, the rest the plain card.
    var window: Color
    var surface: Color
    var heroTop: Color
    var heroBottom: Color
    /// The ring's empty part, on the header's gradient.
    var track: Color
    /// Quotes, detail panels, soft buttons, filters.
    var soft: Color
    /// The card's edge: neutral, never a level hue.
    var stroke: Color
    var strokeWidth: CGFloat
    var shadow: Color

    // Text and symbols.
    var ink: Color
    var secondaryInk: Color
    /// The icon in a circle, the same in light and dark (the circles are).
    var circleInk: Color
    /// The filled button, selection and links, and the text on it.
    var primary: Color
    var onPrimary: Color
    /// Text on a fill in a level's hue.
    var onSignal: Color
    var needsYou: Tone
    var good: Tone
    var bad: Tone
    var merged: Tone
    var neutral: Tone
    var info: Tone
    var waiting: Tone

    // Type (nothing under 11 pt).
    var stateFont: Font
    /// The plain sentence that says what happened.
    var headlineFont: Font
    var titleFont: Font
    var rowTitleFont: Font
    var metaFont: Font
    var smallFont: Font
    var buttonFont: Font
    var iconFont: Font
    /// A branch name.
    var monoFont: Font

    // Radii.
    var cardRadius: CGFloat
    var capsuleRadius: CGFloat
    var islandRadius: CGFloat
    var innerRadius: CGFloat

    private func tone(_ level: PopupLevel) -> Tone {
        switch level {
        case .needsYou: needsYou
        case .good: good
        case .bad: bad
        case .merged: merged
        case .neutral: neutral
        case .info: info
        case .waiting: waiting
        }
    }
    func hue(_ level: PopupLevel) -> Color { tone(level).hue }
    func pill(_ level: PopupLevel) -> Color { tone(level).pill }
    func pastel(_ level: PopupLevel) -> Color { tone(level).pastel }

    private static func tone(_ hue: (UInt32, UInt32), _ pill: (UInt32, UInt32), _ pastel: UInt32) -> Tone {
        Tone(hue: dyn(hue.0, hue.1), pill: dyn(pill.0, pill.1), pastel: dyn(pastel, pastel))
    }

    private static func rounded(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font { .system(size: size, weight: weight, design: .rounded) }

    /// The app's look: a soft sky header, white rounded cards, one pastel per state. Text is at least 4.5:1 on what it sits on.
    static let soft = PopupTheme(
        id: "soft", name: "Soft",
        window: dyn(0xFFFFFF, 0x151B2B), surface: dyn(0xFFFFFF, 0x1D253A),
        heroTop: dyn(0xCFE6FB, 0x1C2540), heroBottom: dyn(0xFFE6D9, 0x443C5C),
        track: dyn(0xF6FAFF, 0x3D4869), soft: dyn(0xF4F9FE, 0x263049), stroke: dyn(0xE0EAF5, 0x35415F), strokeWidth: 1, shadow: .black.opacity(0.22),
        ink: dyn(0x2B3857, 0xEDF2FB), secondaryInk: dyn(0x55617D, 0xB4BFD6), circleInk: dyn(0x2B3857, 0x2B3857),
        primary: dyn(0x2F66A8, 0xA3CBF5), onPrimary: dyn(0xFFFFFF, 0x151B2B), onSignal: dyn(0xFFFFFF, 0x151B2B),
        needsYou: tone((0x775614, 0xF8DDA3), (0xFFF4DC, 0x483D25), 0xF6C445),  // amber: your turn
        good: tone((0x1B6345, 0xA8EBC8), (0xE0F6EA, 0x1D4635), 0x86DDB0),      // mint: ready, and far from the blue of "not you" for every eye
        bad: tone((0x99452D, 0xFCC9BA), (0xFFECE6, 0x503430), 0xF4856F),       // coral: fix it
        merged: tone((0x5F4A99, 0xD6C8F5), (0xF0EBFB, 0x383252), 0xBFADE6),    // lavender: over
        neutral: tone((0x55617D, 0xB4BFD6), (0xEDF1F7, 0x2C3650), 0xCBD5E4),   // slate: nothing to do
        info: tone((0x2F66A8, 0xA3CBF5), (0xE3F0FC, 0x26314C), 0x95AEF5),      // blue: news
        waiting: tone((0x355A99, 0xBFD4F8), (0xE7EFFC, 0x2A3A5C), 0x95AEF5),   // periwinkle: someone else's turn
        stateFont: rounded(11.5, .semibold), headlineFont: rounded(17, .bold), titleFont: rounded(14, .bold),
        rowTitleFont: rounded(13, .semibold), metaFont: rounded(12), smallFont: rounded(11),
        buttonFont: rounded(12, .bold), iconFont: .system(size: 11, weight: .bold),
        monoFont: .system(size: 11, weight: .medium, design: .monospaced),
        cardRadius: 16, capsuleRadius: 28, islandRadius: 20, innerRadius: 10)

    /// Every theme; renders and the contrast test loop over it.
    static let all: [PopupTheme] = [soft]

    /// A dynamic colour from a light/dark pair (Increase Contrast uses the pair too).
    static func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) {
            $0.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
                .map { [.darkAqua, .accessibilityHighContrastDarkAqua].contains($0) } == true ? rgb(dark) : rgb(light)
        })
    }

    static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

private struct PopupThemeKey: EnvironmentKey {
    static let defaultValue = PopupTheme.soft
}

extension EnvironmentValues {
    /// The pop-up theme the shapes draw with.
    var popupTheme: PopupTheme {
        get { self[PopupThemeKey.self] }
        set { self[PopupThemeKey.self] = newValue }
    }
}
