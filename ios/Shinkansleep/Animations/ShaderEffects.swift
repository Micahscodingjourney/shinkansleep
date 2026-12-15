import SwiftUI

// SwiftUI wrappers for the Metal effects in Shaders/Effects.metal.
//
//     SceneBackground(appearance: .day).heatShimmer(intensity: 0.8)
//     windowView.rainOnGlass(intensity: 1)
//     trailView.speedLines(intensity: 1, direction: .left)
//     badge.glowPulse(color: Theme.green, intensity: 0.7)
//
// Each effect is driven by a `TimelineView(.animation)` and switches itself off when
// `intensity` is 0 or Reduce Motion is on (the view is then drawn untouched, apart from
// a still soft glow for `glowPulse`). Intensities are 0...1 (values above 1 exaggerate).
// Shaders are compiled at build time from Effects.metal; `ShaderEffects.precompile()`
// warms them up to avoid a first-frame hitch.

/// Namespace for shader helpers.
enum ShaderEffects {
    /// Seconds since a fixed point, wrapped to keep float precision in the shaders.
    static func time(_ date: Date) -> Float {
        Float(date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3_600))
    }

    /// Compiles the kit's shaders ahead of first use (call early, e.g. on launch).
    @MainActor
    static func precompile() async {
        let shaders: [(Shader, Shader.UsageType)] = [
            (ShaderLibrary.heatShimmer(.float(0), .float(1), .boundingRect), .distortionEffect),
            (ShaderLibrary.rainOnGlass(.float(0), .float(1), .boundingRect), .layerEffect),
            (ShaderLibrary.speedLines(.float(0), .float(1), .float(1), .boundingRect), .layerEffect),
            (ShaderLibrary.glowPulse(.float(0), .float(1), .color(.white), .boundingRect), .colorEffect),
        ]
        for (shader, usage) in shaders {
            try? await shader.compile(as: usage)
        }
    }
}

// MARK: - Heat shimmer

private struct HeatShimmerModifier: ViewModifier {
    var intensity: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion || intensity <= 0 {
            content
        } else {
            let strength = Float(intensity)
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                content.distortionEffect(
                    ShaderLibrary.heatShimmer(
                        .float(ShaderEffects.time(timeline.date)),
                        .float(strength),
                        .boundingRect
                    ),
                    maxSampleOffset: CGSize(width: 3 * intensity, height: 1.2 * intensity)
                )
            }
        }
    }
}

// MARK: - Rain on glass

private struct RainOnGlassModifier: ViewModifier {
    var intensity: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion || intensity <= 0 {
            content
        } else {
            let strength = Float(intensity)
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                content.layerEffect(
                    ShaderLibrary.rainOnGlass(
                        .float(ShaderEffects.time(timeline.date)),
                        .float(strength),
                        .boundingRect
                    ),
                    maxSampleOffset: CGSize(width: 12 * intensity, height: 12 * intensity)
                )
            }
        }
    }
}

// MARK: - Speed lines

private struct SpeedLinesModifier: ViewModifier {
    var intensity: Double
    var direction: TrainDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion || intensity <= 0 {
            content
        } else {
            let strength = Float(intensity)
            let sign = Float(direction.sign)
            TimelineView(.animation) { timeline in
                content.layerEffect(
                    ShaderLibrary.speedLines(
                        .float(ShaderEffects.time(timeline.date)),
                        .float(strength),
                        .float(sign),
                        .boundingRect
                    ),
                    maxSampleOffset: CGSize(width: 25 * intensity, height: 0)
                )
            }
        }
    }
}

// MARK: - Glow pulse

private struct GlowPulseModifier: ViewModifier {
    var color: Color
    var intensity: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if intensity <= 0 {
            content
        } else if reduceMotion {
            content.shadow(color: color.opacity(0.35 * min(intensity, 1)), radius: 8)
        } else {
            let strength = Float(intensity)
            let glow = color
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                let time = ShaderEffects.time(timeline.date)
                let pulse = 0.5 + 0.5 * sin(Double(time) * 2.4)
                content
                    .colorEffect(
                        ShaderLibrary.glowPulse(.float(time), .float(strength), .color(glow), .boundingRect)
                    )
                    .shadow(color: glow.opacity(0.25 + 0.35 * pulse * min(intensity, 1)), radius: 6 + 10 * pulse)
            }
        }
    }
}

// MARK: - Public modifiers

extension View {
    /// Wavy hot-air distortion, strongest at the bottom. For heat-wave weather.
    func heatShimmer(intensity: Double = 1) -> some View {
        modifier(HeatShimmerModifier(intensity: intensity))
    }

    /// Water streaks and beads refracting the view, like looking out of a rainy window.
    func rainOnGlass(intensity: Double = 1) -> some View {
        modifier(RainOnGlassModifier(intensity: intensity))
    }

    /// Horizontal motion smear with bright streaks, e.g. behind a passing train.
    /// Animate `intensity` from 0 to 1 and back around the pass.
    func speedLines(intensity: Double = 1, direction: TrainDirection = .right) -> some View {
        modifier(SpeedLinesModifier(intensity: intensity, direction: direction))
    }

    /// A soft breathing glow toward `color` (brightening plus a pulsing halo).
    func glowPulse(color: Color = Theme.green, intensity: Double = 1) -> some View {
        modifier(GlowPulseModifier(color: color, intensity: intensity))
    }
}

// MARK: - Previews

#Preview("Shader effects") {
    ScrollView {
        VStack(spacing: 24) {
            SceneBackground(appearance: .day)
                .frame(height: 220)
                .heatShimmer(intensity: 1)
                .clipShape(.rect(cornerRadius: 20))
            SceneBackground(appearance: .night)
                .frame(height: 220)
                .rainOnGlass(intensity: 1)
                .clipShape(.rect(cornerRadius: 20))
            ZStack {
                Theme.cream
                ShinkansenView(cars: 2).frame(width: 220)
            }
            .frame(height: 120)
            .speedLines(intensity: 1, direction: .right)
            .clipShape(.rect(cornerRadius: 20))
            Text("+20 min sleep")
                .font(.system(.title2, design: .rounded, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(Theme.green, in: .capsule)
                .glowPulse(color: Color(hex: "#9CFFE0"), intensity: 0.8)
        }
        .padding()
    }
    .background(Theme.cream)
}
