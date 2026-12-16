import SwiftUI

/// A continuous gust of wind: thin, wavy air streaks (some ending in a little
/// curl) that rush away from the edge the train is heading toward, stretch out
/// and fade. Drawn with `Canvas` inside a `TimelineView`. Stateless: every
/// frame is computed from the clock, so it is cheap and never accumulates
/// particles. A Shinkansen leaves wind behind it, not exhaust.
///
/// Put it behind the tail of a train:
///
///     HStack(spacing: 0) {
///         GustView(direction: .right, intensity: 0.7).frame(width: 120)
///         ShinkansenView(cars: 1)
///     }
///
/// `intensity` is 0...1 (0 draws nothing). With Reduce Motion the streaks are
/// frozen in a static pose.
struct GustView: View {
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
                WindPainter.drawStream(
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

/// Shared wind drawing used by `GustView`, the pass-by wake and the loading view.
enum WindPainter {
    /// One streak of moving air centred on `center`, `length` long, trailing
    /// toward `trail` (the direction the air is blown, opposite to the train).
    /// A gentle wave runs along it; with `curl` the trailing end rolls up into
    /// a small swirl. Two strokes (a soft halo and a crisp core), no blur.
    static func gust(
        in context: inout GraphicsContext,
        center: CGPoint,
        length: CGFloat,
        thickness: CGFloat,
        opacity: Double,
        trail: TrainDirection,
        curl: Bool = false,
        wave: CGFloat = 0.10
    ) {
        guard opacity > 0.005, length > 0.5, thickness > 0.05 else { return }
        let s = trail.sign
        let head = CGPoint(x: center.x - s * length / 2, y: center.y)
        let amp = length * wave

        var path = Path()
        path.move(to: head)
        let steps = 14
        for i in 1...steps {
            let u = CGFloat(i) / CGFloat(steps)
            path.addLine(to: CGPoint(
                x: head.x + s * length * u,
                y: center.y - amp * sin(u * .pi * 1.6)
            ))
        }
        if curl {
            // Roll the end up into a shrinking loop, continuing the same way.
            let end = path.currentPoint ?? center
            let r = max(length * 0.14, thickness * 2)
            let cy = end.y - r
            let turns = 24
            for i in 1...turns {
                let theta = CGFloat(i) / CGFloat(turns) * .pi * 1.7
                let rad = r * (1 - theta / (.pi * 2.6))
                path.addLine(to: CGPoint(x: end.x + s * rad * sin(theta), y: cy + rad * cos(theta)))
            }
        }

        context.stroke(
            path,
            with: .color(Color.white.opacity(opacity * 0.45)),
            style: StrokeStyle(lineWidth: thickness * 2.6, lineCap: .round, lineJoin: .round)
        )
        context.stroke(
            path,
            with: .color(TrainPalette.wind.opacity(opacity)),
            style: StrokeStyle(lineWidth: thickness, lineCap: .round, lineJoin: .round)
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
        let count = Int(3 + 9 * intensity)
        let life = 1.1
        let emitX = direction == .right ? size.width * 0.95 : size.width * 0.05
        let trail = direction.opposite
        let drift = trail.sign

        for i in 0..<count {
            let offset = Double(i) / Double(count) * life + TrainNoise.unit(i, 7) * 0.15
            let local = time + offset
            let cycle = Int((local / life).rounded(.down))
            let p = (local - Double(cycle) * life) / life // 0...1 age
            let seed = i &+ cycle &* 131
            let r1 = TrainNoise.unit(seed, 1)
            let r2 = TrainNoise.unit(seed, 2)
            let r3 = TrainNoise.unit(seed, 3)

            let eased = 1 - (1 - p) * (1 - p)
            let length = size.width * CGFloat(0.12 + 0.30 * eased) * CGFloat(0.7 + 0.6 * r1)
            let x = emitX + drift * (size.width * 0.75 * CGFloat(eased) + length / 2)
            let y = size.height * CGFloat(0.22 + 0.62 * r2) - size.height * 0.06 * CGFloat(p)
            let fadeIn = min(p / 0.15, 1)
            let opacity = fadeIn * pow(1 - p, 1.3) * (0.45 + 0.45 * intensity)

            gust(
                in: &context,
                center: CGPoint(x: x, y: y),
                length: length,
                thickness: max(1, size.height * 0.035) * CGFloat(0.7 + 0.6 * r3),
                opacity: opacity,
                trail: trail,
                curl: r3 > 0.62
            )
        }
    }
}
