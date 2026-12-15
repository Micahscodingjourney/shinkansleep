import SwiftUI

// MARK: - Sunrise scene

/// Night turning into dawn over a Fuji silhouette, for the last minutes before the alarm.
/// `progress` 0 is deep night, 1 is sunrise: the sky gradient blends night → violet
/// pre-dawn → warm dawn, the stars fade, the sun rises behind the mountain, and when
/// `progress` passes `trainThreshold` a bullet train glides across the foreground once.
///
///     SunriseScene(progress: 0.4)
///     LiveSunriseScene(alarm: wakeAt)                 // drives progress from the clock
///     LiveSunriseScene(alarm: wakeAt, window: 15 * 60)
///
/// Reduce Motion: no twinkling; the train fades in and parks instead of crossing.
/// The train uses `\.shinkansenLivery`.
struct SunriseScene: View {
    var progress: Double
    var trainThreshold: Double
    var accent: Color

    init(progress: Double, trainThreshold: Double = 0.92, accent: Color = TrainPalette.green) {
        self.progress = min(max(progress, 0), 1)
        self.trainThreshold = trainThreshold
        self.accent = accent
    }

    /// Progress for `now` in the `window` seconds before `alarm` (0 before, 1 at/after).
    static func progress(now: Date, alarm: Date, window: TimeInterval = 600) -> Double {
        guard window > 0 else { return now >= alarm ? 1 : 0 }
        let remaining = alarm.timeIntervalSince(now)
        return min(max(1 - remaining / window, 0), 1)
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shinkansenLivery) private var livery
    @State private var crossingStart: Date?

    private static let crossingDuration: TimeInterval = 3.4

    var body: some View {
        let progress = self.progress
        let frozen = reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: frozen)) { timeline in
            let time = frozen ? 0 : timeline.date.timeIntervalSinceReferenceDate
            GeometryReader { proxy in
                let size = proxy.size
                ZStack(alignment: .topLeading) {
                    Canvas { context, canvasSize in
                        SunriseArt.draw(in: &context, size: canvasSize, progress: progress, time: time)
                    }
                    train(size: size, now: timeline.date)
                }
            }
        }
        .onChange(of: progress >= trainThreshold, initial: true) { _, reached in
            if reached, crossingStart == nil {
                withAnimation(.easeInOut(duration: 0.8)) { crossingStart = .now }
            } else if !reached {
                crossingStart = nil
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Sunrise over Mount Fuji"))
        .accessibilityValue(Text("\(Int((progress * 100).rounded())) percent to wake-up"))
    }

    @ViewBuilder
    private func train(size: CGSize, now: Date) -> some View {
        if let start = crossingStart {
            let height = max(18, size.height * 0.07)
            let width = height * TrainGeometry.aspectRatio(cars: 4)
            let railY = size.height * SunriseArt.railLevel
            let raw = now.timeIntervalSince(start) / Self.crossingDuration
            let t = min(max(raw, 0), 1)
            let eased = t * t * (3 - 2 * t)
            let x = reduceMotion
                ? (size.width - width) / 2
                : size.width - (size.width + width) * eased
            if reduceMotion || t < 1 {
                ShinkansenView(accent: accent, cars: 4, facing: .left, livery: livery)
                    .frame(width: width, height: height)
                    .offset(x: x, y: railY - height * (28.6 / TrainGeometry.height))
                    .transition(.opacity)
            }
        }
    }
}

/// A clock-driven `SunriseScene` (updates once a second).
///
///     LiveSunriseScene(alarm: wakeAt)
struct LiveSunriseScene: View {
    var alarm: Date
    var window: TimeInterval = 600
    var accent: Color = TrainPalette.green

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            SunriseScene(
                progress: SunriseScene.progress(now: timeline.date, alarm: alarm, window: window),
                accent: accent
            )
        }
    }
}

// MARK: - Drawing

/// Canvas drawing for the sunrise. Plain, non-isolated code; no per-frame allocations
/// beyond the paths themselves.
enum SunriseArt {
    /// Where the rail sits, as a fraction of the height.
    static let railLevel: CGFloat = 0.86
    /// The horizon behind Fuji, as a fraction of the height.
    static let horizonLevel: CGFloat = 0.72

    // Sky keyframes: top, middle, bottom.
    private static let night = [Color(hex: "#070E26"), Color(hex: "#13214A"), Color(hex: "#24376A")]
    private static let preDawn = [Color(hex: "#1A2456"), Color(hex: "#4E3F80"), Color(hex: "#B86A8C")]
    private static let dawn = [Color(hex: "#6E9BD6"), Color(hex: "#F2B48C"), Color(hex: "#FFE3B3")]

    /// Blends the sky keyframes for `progress`.
    static func skyColors(progress: Double) -> [Color] {
        let p = min(max(progress, 0), 1)
        if p < 0.5 {
            let f = p / 0.5
            return zip(night, preDawn).map { $0.mix(with: $1, by: f) }
        }
        let f = (p - 0.5) / 0.5
        return zip(preDawn, dawn).map { $0.mix(with: $1, by: f) }
    }

    static func draw(in context: inout GraphicsContext, size: CGSize, progress: Double, time: TimeInterval) {
        let w = size.width
        let h = size.height
        guard w > 0, h > 0 else { return }
        let horizon = h * horizonLevel

        // Sky.
        let sky = skyColors(progress: progress)
        context.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: sky[0], location: 0),
                    .init(color: sky[1], location: 0.55),
                    .init(color: sky[2], location: 0.75),
                ]),
                startPoint: .zero,
                endPoint: CGPoint(x: 0, y: horizon)
            )
        )

        // Stars fade out by about 70%.
        let starAlpha = max(0, 1 - progress / 0.7)
        if starAlpha > 0 {
            for i in 0..<70 {
                let x = TrainNoise.unit(i, 1) * w
                let y = TrainNoise.unit(i, 2) * horizon * 0.85
                let twinkle = 0.6 + 0.4 * sin(time * (1.2 + TrainNoise.unit(i, 3) * 2) + Double(i))
                let r = 0.6 + TrainNoise.unit(i, 4) * 1.2
                context.fill(
                    Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                    with: .color(.white.opacity(starAlpha * twinkle * 0.9))
                )
            }
        }

        // Sun rises from below the horizon to above Fuji's shoulder.
        let sunProgress = min(max((progress - 0.25) / 0.75, 0), 1)
        let eased = 1 - pow(1 - sunProgress, 2)
        let radius = min(w, h) * 0.09
        let sunCenter = CGPoint(x: w * 0.62, y: horizon + radius * 1.4 - (radius * 1.4 + h * 0.2) * eased)
        let sunColor = Color(hex: "#FF7A3D").mix(with: Color(hex: "#FFE38A"), by: eased)
        if sunProgress > 0 {
            context.drawLayer { layer in
                layer.addFilter(.blur(radius: radius * 1.2))
                layer.opacity = 0.65 * (0.4 + 0.6 * eased)
                let glow = radius * 2.6
                layer.fill(
                    Path(ellipseIn: CGRect(x: sunCenter.x - glow, y: sunCenter.y - glow, width: glow * 2, height: glow * 2)),
                    with: .color(sunColor)
                )
            }
            context.fill(
                Path(ellipseIn: CGRect(x: sunCenter.x - radius, y: sunCenter.y - radius, width: radius * 2, height: radius * 2)),
                with: .color(sunColor)
            )
        }

        // Fuji silhouette (lightens from ink to dusky violet as dawn comes).
        let mountainColor = Color(hex: "#0B1430").mix(with: Color(hex: "#5A5C8E"), by: progress)
        var fuji = Path()
        fuji.move(to: CGPoint(x: -w * 0.1, y: horizon + h * 0.04))
        fuji.addCurve(
            to: CGPoint(x: w * 0.45, y: horizon - h * 0.2),
            control1: CGPoint(x: w * 0.18, y: horizon),
            control2: CGPoint(x: w * 0.36, y: horizon - h * 0.1)
        )
        fuji.addQuadCurve(to: CGPoint(x: w * 0.55, y: horizon - h * 0.2), control: CGPoint(x: w * 0.5, y: horizon - h * 0.23))
        fuji.addCurve(
            to: CGPoint(x: w * 1.1, y: horizon + h * 0.04),
            control1: CGPoint(x: w * 0.64, y: horizon - h * 0.1),
            control2: CGPoint(x: w * 0.82, y: horizon)
        )
        fuji.addLine(to: CGPoint(x: w * 1.1, y: h))
        fuji.addLine(to: CGPoint(x: -w * 0.1, y: h))
        fuji.closeSubpath()
        context.fill(fuji, with: .color(mountainColor))

        // Snow cap catching the first light.
        var cap = Path()
        cap.move(to: CGPoint(x: w * 0.405, y: horizon - h * 0.165))
        cap.addLine(to: CGPoint(x: w * 0.45, y: horizon - h * 0.2))
        cap.addQuadCurve(to: CGPoint(x: w * 0.55, y: horizon - h * 0.2), control: CGPoint(x: w * 0.5, y: horizon - h * 0.23))
        cap.addLine(to: CGPoint(x: w * 0.595, y: horizon - h * 0.165))
        cap.addLine(to: CGPoint(x: w * 0.55, y: horizon - h * 0.15))
        cap.addLine(to: CGPoint(x: w * 0.5, y: horizon - h * 0.17))
        cap.addLine(to: CGPoint(x: w * 0.45, y: horizon - h * 0.15))
        cap.closeSubpath()
        let capColor = Color(hex: "#8E9BC4").mix(with: Color(hex: "#FFE6D2"), by: eased)
        context.fill(cap, with: .color(capColor.opacity(0.5 + 0.5 * progress)))

        // Foreground ground and rail.
        let groundColor = Color(hex: "#050A1C").mix(with: Color(hex: "#2C2B4A"), by: progress)
        let railY = h * railLevel
        context.fill(
            Path(CGRect(x: 0, y: railY - h * 0.02, width: w, height: h - railY + h * 0.02)),
            with: .color(groundColor)
        )
        context.fill(
            Path(CGRect(x: 0, y: railY, width: w, height: max(1.5, h * 0.004))),
            with: .color(TrainPalette.rail.opacity(0.5 + 0.5 * progress))
        )
    }
}

// MARK: - Bedside clock

/// A StandBy-style bedside clock: a huge, dim, red-shifted time on black that is easy on
/// sleepy eyes, the alarm time and an optional line-status note. The clock drifts a few
/// points every minute to avoid burn-in.
///
///     BedsideClockView(alarm: wakeAt)
///     BedsideClockView(alarm: wakeAt, status: "Hayabusa 12 min late — alarm moved", statusKind: .delayed)
///
/// Reduce Motion: no drift or numeric roll; the minute cross-fades.
struct BedsideClockView: View {
    var alarm: Date?
    var status: String?
    var statusKind: LineStatusKind?
    /// 0 (brightest) ... 1 (dimmest).
    var dimming: Double
    var calendar: Calendar

    init(
        alarm: Date? = nil,
        status: String? = nil,
        statusKind: LineStatusKind? = nil,
        dimming: Double = 0.4,
        calendar: Calendar = .current
    ) {
        self.alarm = alarm
        self.status = status
        self.statusKind = statusKind
        self.dimming = min(max(dimming, 0), 1)
        self.calendar = calendar
    }

    /// The red-shifted night palette (no blue light).
    enum NightPalette {
        static let time = Color(red: 1.0, green: 0.27, blue: 0.16)
        static let soft = Color(red: 0.85, green: 0.32, blue: 0.2)
        static let ember = Color(red: 0.55, green: 0.16, blue: 0.08)
        static let background = Color.black
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.everyMinute) { timeline in
            let now = timeline.date
            let text = SplitFlapDisplay.timeString(now, calendar: calendar)
            let minute = calendar.component(.minute, from: now)
            let drift = reduceMotion ? CGSize.zero : CGSize(
                width: (TrainNoise.unit(minute, 7) - 0.5) * 16,
                height: (TrainNoise.unit(minute, 8) - 0.5) * 12
            )
            GeometryReader { proxy in
                let fontSize = min(proxy.size.width * 0.34, proxy.size.height * 0.55)
                VStack(spacing: fontSize * 0.08) {
                    Text(verbatim: text)
                        .font(.system(size: fontSize, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(NightPalette.time)
                        .contentTransition(reduceMotion ? .opacity : .numericText())
                        .animation(reduceMotion ? .easeInOut(duration: 0.4) : .spring(duration: 0.6), value: text)
                        .shadow(color: NightPalette.time.opacity(0.35), radius: fontSize * 0.12)
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                    footer(fontSize: fontSize)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .offset(drift)
                .animation(.easeInOut(duration: 2), value: minute)
            }
        }
        .opacity(1 - dimming * 0.7)
        .background(NightPalette.background.ignoresSafeArea())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func footer(fontSize: CGFloat) -> some View {
        let small = max(14, fontSize * 0.16)
        VStack(spacing: small * 0.4) {
            if let alarm {
                Label {
                    Text(verbatim: SplitFlapDisplay.timeString(alarm, calendar: calendar))
                } icon: {
                    Image(systemName: "alarm.fill")
                }
                .font(.system(size: small, weight: .medium, design: .rounded))
                .foregroundStyle(NightPalette.soft)
                .accessibilityLabel(Text("Alarm at \(SplitFlapDisplay.timeString(alarm, calendar: calendar))"))
            }
            if let status {
                HStack(spacing: 6) {
                    if let statusKind {
                        Image(systemName: statusKind.symbol)
                    }
                    Text(status)
                }
                .font(.system(size: small * 0.8, weight: .regular, design: .rounded))
                .foregroundStyle(NightPalette.ember)
                .multilineTextAlignment(.center)
            }
        }
    }
}

// MARK: - Previews

#Preview("Sunrise progress") {
    @Previewable @State var progress = 0.3
    VStack(spacing: 0) {
        SunriseScene(progress: progress)
        Slider(value: $progress, in: 0...1)
            .padding()
            .background(.black)
    }
    .ignoresSafeArea(edges: .top)
}

#Preview("Bedside clock") {
    BedsideClockView(
        alarm: .now.addingTimeInterval(5 * 3600),
        status: "Hayabusa 12 min late · alarm moved",
        statusKind: .delayed
    )
}
