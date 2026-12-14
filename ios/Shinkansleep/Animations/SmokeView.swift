import SwiftUI

/// A continuous stream of soft smoke / wind puffs, drawn with `Canvas` inside a
/// `TimelineView`. Puffs are born near the edge the train is heading toward,
/// expand, drift the opposite way and fade out. Stateless: every frame is
/// computed from the clock, so it is cheap and never accumulates particles.
///
/// Put it behind the tail of a train:
///
///     HStack(spacing: 0) {
///         SmokeView(direction: .right, intensity: 0.7).frame(width: 120)
///         ShinkansenView(cars: 1)
///     }
///
/// `intensity` is 0...1 (0 draws nothing). With Reduce Motion the puffs are
/// frozen in a static pose.
struct SmokeView: View {
    var direction: TrainDirection
    var intensity: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(direction: TrainDirection = .right, intensity: Double = 0.6) {
        self.direction = direction
        self.intensity = min(max(intensity, 0), 1)
    }

    var body: some View {
        let direction = self.direction
        let intensity = self.intensity
        let frozen = reduceMotion

        TimelineView(.animation(paused: frozen || intensity <= 0)) { timeline in
            let time = frozen ? 0.65 : timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                SmokePainter.drawStream(
                    in: &context,
                    size: size,
                    time: time,
                    direction: direction,
                    intensity: intensity
                )
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Shared puff drawing used by `SmokeView`, the pass-by trail and the loading view.
enum SmokePainter {
    /// One soft puff: a faint halo, a body and a highlight. No blur filters.
    static func puff(
        in context: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        opacity: Double,
        tone: Double = 0.9
    ) {
        guard opacity > 0.005, radius > 0.1 else { return }
        let base = Color(white: tone)
        func circle(_ c: CGPoint, _ r: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        }
        context.fill(circle(center, radius * 1.35), with: .color(base.opacity(opacity * 0.30)))
        context.fill(circle(center, radius), with: .color(base.opacity(opacity * 0.65)))
        context.fill(
            circle(CGPoint(x: center.x - radius * 0.28, y: center.y - radius * 0.28), radius * 0.55),
            with: .color(Color.white.opacity(opacity * 0.55))
        )
    }

    static func drawStream(
        in context: inout GraphicsContext,
        size: CGSize,
        time: Double,
        direction: TrainDirection,
        intensity: Double
    ) {
        guard intensity > 0, size.width > 0, size.height > 0 else { return }
        let count = Int(4 + 22 * intensity)
        let life = 1.3
        let emitX = direction == .right ? size.width * 0.92 : size.width * 0.08
        let emitY = size.height * 0.6
        let drift = direction.opposite.sign

        for i in 0..<count {
            let offset = Double(i) / Double(count) * life + TrainNoise.unit(i, 7) * 0.15
            let local = time + offset
            let cycle = Int((local / life).rounded(.down))
            let p = (local - Double(cycle) * life) / life // 0...1 age
            let seed = i &+ cycle &* 131
            let r1 = TrainNoise.unit(seed, 1)
            let r2 = TrainNoise.unit(seed, 2)
            let r3 = TrainNoise.unit(seed, 3)
            let r4 = TrainNoise.unit(seed, 4)

            let eased = 1 - (1 - p) * (1 - p)
            let travel = size.width * (0.55 + 0.4 * r1) * eased
            let x = emitX + drift * CGFloat(travel)
            let y = emitY
                - size.height * 0.25 * CGFloat(p * (0.4 + r2))
                + (CGFloat(r3) - 0.5) * size.height * 0.3 * CGFloat(p)
            let radius = size.height * CGFloat(0.06 + 0.22 * p) * CGFloat(0.7 + 0.6 * r4)
            let fadeIn = min(p / 0.12, 1)
            let opacity = fadeIn * pow(1 - p, 1.4) * (0.35 + 0.45 * intensity)

            puff(
                in: &context,
                center: CGPoint(x: x, y: y),
                radius: radius,
                opacity: opacity,
                tone: 0.80 + 0.17 * r2
            )
        }
    }
}
