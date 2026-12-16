import SwiftUI

/// A small train looping along a track, for loading states.
/// Reduce Motion: the train sits still in the middle of the track.
///
///     TrackLoadingView()                              // 36 pt tall, fills width
///     TrackLoadingView(label: "Checking the line…")
///         .frame(width: 220)
struct TrackLoadingView: View {
    var accent: Color
    var label: LocalizedStringKey?
    var height: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(accent: Color = TrainPalette.green, label: LocalizedStringKey? = nil, height: CGFloat = 36) {
        self.accent = accent
        self.label = label
        self.height = height
    }

    var body: some View {
        VStack(spacing: 6) {
            track
                .frame(height: height)
                .frame(minWidth: 80, idealWidth: 200, maxWidth: .infinity)
                .clipped()
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: 0.12),
                            .init(color: .black, location: 0.88),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                }
            if let label {
                Text(label)
                    .font(.footnote.weight(.semibold))
                    .fontDesign(.rounded)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label.map { Text($0) } ?? Text("Loading"))
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var track: some View {
        let accent = self.accent
        let frozen = reduceMotion
        return GeometryReader { proxy in
            let size = proxy.size
            let trainH = size.height * 0.62
            let trainW = trainH * TrainGeometry.aspectRatio(cars: 2)
            let trainTop = size.height * 0.08
            let railY = trainTop + trainH * (28.6 / TrainGeometry.height)

            TimelineView(.animation(paused: frozen)) { timeline in
                let t = frozen ? 0 : timeline.date.timeIntervalSinceReferenceDate
                let period = 2.4
                let raw = t / period
                let p = raw - raw.rounded(.down)
                let x = frozen
                    ? (size.width - trainW) / 2
                    : -trainW + (size.width + trainW) * CGFloat(p)
                let bob = frozen ? 0 : CGFloat(sin(t * 18)) * 0.5

                ZStack(alignment: .topLeading) {
                    Canvas { context, canvasSize in
                        // Sleepers.
                        let spacing: CGFloat = 9
                        var sx: CGFloat = 2
                        while sx < canvasSize.width {
                            context.fill(
                                Path(roundedRect: CGRect(x: sx, y: railY + 1, width: 5, height: 3), cornerRadius: 1),
                                with: .color(TrainPalette.sleeper.opacity(0.7))
                            )
                            sx += spacing
                        }
                        // Rail.
                        context.fill(
                            Path(roundedRect: CGRect(x: 0, y: railY - 0.5, width: canvasSize.width, height: 2), cornerRadius: 1),
                            with: .color(TrainPalette.rail)
                        )
                        // A few wind streaks behind the moving train.
                        if !frozen {
                            for i in 0..<3 {
                                let age = (p * period + Double(i) * 0.16)
                                    .truncatingRemainder(dividingBy: 0.5) / 0.5
                                let len = trainH * CGFloat(0.8 + 1.2 * age)
                                WindPainter.gust(
                                    in: &context,
                                    center: CGPoint(
                                        x: x - CGFloat(age) * 18 - len / 2 - 2,
                                        y: trainTop + trainH * (0.25 + 0.25 * CGFloat(i))
                                    ),
                                    length: len,
                                    thickness: 1.2,
                                    opacity: (1 - age) * 0.8,
                                    trail: .left,
                                    curl: i == 1
                                )
                            }
                        }
                    }

                    ShinkansenView(accent: accent, cars: 2)
                        .frame(width: trainW, height: trainH)
                        .offset(x: x, y: trainTop + bob)
                }
            }
        }
    }
}
