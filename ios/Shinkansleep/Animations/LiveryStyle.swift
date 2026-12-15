import SwiftUI

/// The paint scheme of the mascot train: body, stripe, pinstripe accent and window colours.
///
/// Liveries are original designs keyed by a stable `String` id, so the Core layer can store
/// the user's choice (e.g. as the raw value of an enum) without importing SwiftUI:
///
///     ShinkansenView(livery: .sakuraPink)
///     ShinkansenView(livery: TrainLiveryStyle.style(for: savedID))
///
/// `classicBlueStripe` is today's look (white body, blue stripe) and the default everywhere.
/// When a style's `accent` is `nil`, the train uses the `accent:` colour passed to the view
/// (usually the line colour), exactly as before.
struct TrainLiveryStyle: Sendable, Hashable, Identifiable {
    /// Stable identifier, e.g. "classicBlueStripe". Matches the Core livery raw values.
    let id: String
    /// Short display name for pickers.
    let name: String
    /// Main body colour (top of the car).
    let body: Color
    /// Body colour at the bottom edge (a soft shade).
    let bodyShade: Color
    /// The wide stripe along the car.
    let stripe: Color
    /// The thin pinstripe above the main stripe; `nil` means "use the view's accent".
    let accent: Color?
    /// Skirt band along the bottom.
    let skirt: Color
    /// Window glass.
    let window: Color
    /// Small highlight on each window.
    let windowGlint: Color
    /// Door and body outlines.
    let outline: Color
    /// Maglev-style glow under the floating train.
    let hoverGlow: Color

    /// The pinstripe colour to paint, given the view's accent.
    func resolvedAccent(fallback: Color) -> Color { accent ?? fallback }
}

extension TrainLiveryStyle {
    /// Today's look: white body, deep blue stripe, line-coloured pinstripe.
    static let classicBlueStripe = TrainLiveryStyle(
        id: "classicBlueStripe",
        name: "Classic",
        body: TrainPalette.body,
        bodyShade: TrainPalette.bodyShade,
        stripe: TrainPalette.blue,
        accent: nil,
        skirt: TrainPalette.skirt,
        window: TrainPalette.window,
        windowGlint: TrainPalette.windowGlint,
        outline: TrainPalette.outline,
        hoverGlow: TrainPalette.hoverGlow
    )

    /// Pale mint body with a teal-to-aurora green stripe and a lilac pinstripe.
    static let auroraGreen = TrainLiveryStyle(
        id: "auroraGreen",
        name: "Aurora",
        body: Color(hex: "#F4FBF8"),
        bodyShade: Color(hex: "#D5E9E2"),
        stripe: Color(hex: "#0E8C76"),
        accent: Color(hex: "#9C8CF0"),
        skirt: Color(hex: "#BFD8CF"),
        window: Color(hex: "#123A3A"),
        windowGlint: Color(hex: "#7FE3C8"),
        outline: Color(hex: "#8FB7AA"),
        hoverGlow: Color(hex: "#7CF2C9")
    )

    /// Blossom white with a soft pink stripe and a plum pinstripe.
    static let sakuraPink = TrainLiveryStyle(
        id: "sakuraPink",
        name: "Sakura",
        body: Color(hex: "#FFF8FA"),
        bodyShade: Color(hex: "#F3DDE5"),
        stripe: Color(hex: "#E07A9A"),
        accent: Color(hex: "#8E3B66"),
        skirt: Color(hex: "#EBCBD6"),
        window: Color(hex: "#3A1F33"),
        windowGlint: Color(hex: "#F7B6CB"),
        outline: Color(hex: "#C9A1B1"),
        hoverGlow: Color(hex: "#FFC4D8")
    )

    /// Night-navy body with a warm gold stripe, for the late trains.
    static let midnightGold = TrainLiveryStyle(
        id: "midnightGold",
        name: "Midnight",
        body: Color(hex: "#24304D"),
        bodyShade: Color(hex: "#151D33"),
        stripe: Color(hex: "#D9A93B"),
        accent: Color(hex: "#F3E3B0"),
        skirt: Color(hex: "#0F1526"),
        window: Color(hex: "#0A0F1C"),
        windowGlint: Color(hex: "#F6D27A"),
        outline: Color(hex: "#3E4C70"),
        hoverGlow: Color(hex: "#FFD77A")
    )

    /// Snowy white with an icy blue-grey stripe and a pale ice pinstripe.
    static let snowOwl = TrainLiveryStyle(
        id: "snowOwl",
        name: "Snow Owl",
        body: Color(hex: "#FFFFFF"),
        bodyShade: Color(hex: "#E6ECF2"),
        stripe: Color(hex: "#8DA3B8"),
        accent: Color(hex: "#CFE6F7"),
        skirt: Color(hex: "#D7DEE6"),
        window: Color(hex: "#2B3440"),
        windowGlint: Color(hex: "#E3F2FF"),
        outline: Color(hex: "#B5C1CE"),
        hoverGlow: Color(hex: "#DDF1FF")
    )

    /// Warm cream body with a fox-red stripe and a gold pinstripe.
    static let kitsuneRed = TrainLiveryStyle(
        id: "kitsuneRed",
        name: "Kitsune",
        body: Color(hex: "#FFF9F0"),
        bodyShade: Color(hex: "#F0E2CF"),
        stripe: Color(hex: "#D2502E"),
        accent: Color(hex: "#E8B04A"),
        skirt: Color(hex: "#E5D3BC"),
        window: Color(hex: "#2A1A14"),
        windowGlint: Color(hex: "#FFC88A"),
        outline: Color(hex: "#C9AE90"),
        hoverGlow: Color(hex: "#FFB27A")
    )

    /// Every livery, classic first. Order is the picker order.
    static let all: [TrainLiveryStyle] = [
        .classicBlueStripe, .auroraGreen, .sakuraPink, .midnightGold, .snowOwl, .kitsuneRed,
    ]

    /// Looks a livery up by id. Unknown ids fall back to `classicBlueStripe`.
    static func style(for id: String) -> TrainLiveryStyle {
        all.first { $0.id == id } ?? .classicBlueStripe
    }
}

extension EnvironmentValues {
    /// Livery used by trains in the animation kit that do not take an explicit style
    /// (pass-bys, reveals). Defaults to the classic look.
    @Entry var shinkansenLivery: TrainLiveryStyle = .classicBlueStripe
}

extension View {
    /// Sets the livery for kit trains inside this view (see `TrainLiveryStyle`).
    func shinkansenLivery(_ style: TrainLiveryStyle) -> some View {
        environment(\.shinkansenLivery, style)
    }
}

#Preview("Liveries") {
    ScrollView {
        VStack(spacing: 18) {
            ForEach(TrainLiveryStyle.all) { style in
                VStack(alignment: .leading, spacing: 4) {
                    Text(style.name)
                        .font(.system(.headline, design: .rounded))
                    ShinkansenView(cars: 2, livery: style)
                        .frame(height: 44)
                }
            }
        }
        .padding()
    }
    .background(Theme.cream)
}
