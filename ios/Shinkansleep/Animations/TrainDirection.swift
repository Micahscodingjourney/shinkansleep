import SwiftUI

/// Which way a train travels across the screen.
/// `.left` = the train moves toward the left edge (its nose points left).
enum TrainDirection: String, Sendable, Hashable, CaseIterable {
    case left
    case right

    /// -1 for `.left`, +1 for `.right`. Handy for offsets.
    var sign: CGFloat { self == .right ? 1 : -1 }

    var opposite: TrainDirection { self == .right ? .left : .right }
}

/// Colours used by the animation layer. Values follow the design language in
/// docs/ARCHITECTURE.md (cream, Shinkansen white, blue stripe, accent green).
/// The train itself is an original generic design, not any operator's livery.
enum TrainPalette {
    static let cream = Color(red: 247.0 / 255, green: 243.0 / 255, blue: 234.0 / 255)
    static let blue = Color(red: 31.0 / 255, green: 79.0 / 255, blue: 160.0 / 255)
    static let green = Color(red: 0.0, green: 166.0 / 255, blue: 138.0 / 255)
    static let amber = Color(red: 0.96, green: 0.65, blue: 0.14)
    static let red = Color(red: 0.86, green: 0.24, blue: 0.24)

    static let body = Color.white
    static let bodyShade = Color(red: 0.89, green: 0.91, blue: 0.94)
    static let outline = Color(red: 0.68, green: 0.72, blue: 0.79)
    static let window = Color(red: 0.11, green: 0.16, blue: 0.27)
    static let windowGlint = Color(red: 0.55, green: 0.70, blue: 0.92)
    static let skirt = Color(red: 0.80, green: 0.83, blue: 0.87)
    static let door = Color(red: 0.76, green: 0.80, blue: 0.85)
    /// Soft cyan glow under the hovering train (it has no wheels).
    static let hoverGlow = Color(red: 0.62, green: 0.85, blue: 1.0)
    /// Airy blue-grey used for the gust-of-wind streaks behind the train.
    static let wind = Color(red: 0.58, green: 0.70, blue: 0.85)
    static let gangway = Color(red: 0.33, green: 0.36, blue: 0.41)
    static let headlight = Color(red: 1.0, green: 0.96, blue: 0.76)
    static let taillight = Color(red: 0.93, green: 0.26, blue: 0.26)
    static let rail = Color(red: 0.45, green: 0.48, blue: 0.53)
    static let sleeper = Color(red: 0.62, green: 0.55, blue: 0.47)
    static let speedLine = Color(red: 0.45, green: 0.55, blue: 0.70)
    static let boardTile = Color(red: 0.11, green: 0.13, blue: 0.18)
}

extension EnvironmentValues {
    /// When true, `.shinkansenPassBy` / `.shinkansenSwipe` give the content behind the
    /// train a small shake as it whooshes past. Off by default. Set it with
    /// `.shinkansenScreenShake()`.
    @Entry var shinkansenShakesContent: Bool = false

    /// Lets the app turn the animation layer's haptics off (e.g. from Settings).
    @Entry var shinkansenHapticsEnabled: Bool = true
}

extension View {
    /// Enables (or disables) the small content shake used by the pass-by animation.
    func shinkansenScreenShake(_ enabled: Bool = true) -> some View {
        environment(\.shinkansenShakesContent, enabled)
    }

    /// Enables (or disables) haptics produced by the animation views.
    func shinkansenHaptics(_ enabled: Bool) -> some View {
        environment(\.shinkansenHapticsEnabled, enabled)
    }
}

/// Small deterministic pseudo-random numbers so particle effects need no state.
enum TrainNoise {
    /// Returns a stable value in 0..<1 for the given index and salt.
    static func unit(_ index: Int, _ salt: Int = 0) -> Double {
        var x = UInt64(truncatingIfNeeded: index) &* 0x9E37_79B9_7F4A_7C15
        x = x &+ UInt64(truncatingIfNeeded: salt) &* 0xBF58_476D_1CE4_E5B9
        x ^= x >> 30
        x = x &* 0xBF58_476D_1CE4_E5B9
        x ^= x >> 27
        x = x &* 0x94D0_49BB_1331_11EB
        x ^= x >> 31
        return Double(x >> 11) / 9_007_199_254_740_992.0 // 2^53
    }
}
