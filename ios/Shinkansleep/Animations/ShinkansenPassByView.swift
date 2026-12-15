import SwiftUI

// MARK: - Pass-by overlay

/// Full-width, non-interactive overlay: every time `trigger` changes, a bullet
/// train zooms across (~0.9 s, eases in then whooshes), with speed lines, a
/// trailing gust-of-wind wake and a light -> medium -> soft haptic sequence.
///
/// Usually you don't use this directly; use `.shinkansenPassBy(trigger:direction:accent:)`
/// or `.shinkansenSwipe(onSwipe:)`. Attach it as high in the hierarchy as you
/// can (the train crosses the bounds of the view it is attached to).
///
/// With Reduce Motion, a small train icon just fades in and out.
struct ShinkansenPassByView: View {
    var trigger: Int
    var direction: TrainDirection
    var accent: Color
    var cars: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shinkansenHapticsEnabled) private var hapticsEnabled

    @State private var run: PassRun?
    @State private var haptic = PassHaptic()

    /// App Store screenshots only (`-passBy <seconds>`, see ScreenshotMode): hold a
    /// right-bound train still at this moment of its run so the shot is repeatable.
    private static let frozenTime: Double? = ScreenshotMode.isActive
        ? ScreenshotMode.option("passBy").flatMap(Double.init)
        : nil

    init(trigger: Int, direction: TrainDirection = .right, accent: Color = TrainPalette.green, cars: Int = 3) {
        self.trigger = trigger
        self.direction = direction
        self.accent = accent
        self.cars = cars
    }

    /// Convenience for callers holding a counter in a `Binding`.
    init(trigger: Binding<Int>, direction: TrainDirection = .right, accent: Color = TrainPalette.green, cars: Int = 3) {
        self.init(trigger: trigger.wrappedValue, direction: direction, accent: accent, cars: cars)
    }

    var body: some View {
        let hapticsOn = hapticsEnabled
        GeometryReader { proxy in
            if let frozen = Self.frozenTime {
                fullFrame(t: frozen,
                          run: PassRun(id: UUID(), start: .now, direction: .right, reduced: false),
                          size: proxy.size)
            } else if let run {
                TimelineView(.animation) { timeline in
                    let t = timeline.date.timeIntervalSince(run.start)
                    if run.reduced {
                        reducedFrame(t: t, run: run, size: proxy.size)
                    } else {
                        fullFrame(t: t, run: run, size: proxy.size)
                    }
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: trigger) {
            run = PassRun(id: UUID(), start: .now, direction: direction, reduced: reduceMotion)
        }
        .task(id: run?.id) {
            guard let current = run else { return }
            await play(current)
        }
        .sensoryFeedback(trigger: haptic) { _, new in
            hapticsOn ? new.beat.feedback : nil
        }
    }

    // MARK: Lifecycle

    private func play(_ current: PassRun) async {
        if current.reduced {
            haptic = PassHaptic(count: haptic.count + 1, beat: .gentle)
            try? await Task.sleep(for: .seconds(PassByMath.reducedDuration))
        } else {
            var elapsed = 0.0
            for step in TrainHapticBeat.passBySequence {
                let wait = step.delay - elapsed
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                if Task.isCancelled { return }
                elapsed = step.delay
                haptic = PassHaptic(count: haptic.count + 1, beat: step.beat)
            }
            let rest = PassByMath.total - elapsed
            if rest > 0 { try? await Task.sleep(for: .seconds(rest)) }
        }
        if Task.isCancelled { return }
        if run?.id == current.id { run = nil }
    }

    // MARK: Frames

    @ViewBuilder
    private func fullFrame(t: Double, run: PassRun, size: CGSize) -> some View {
        let dir = run.direction
        let accent = self.accent
        let cars = self.cars
        let trainH = min(max(size.height * 0.16, 40), 76)
        let trainW = trainH * TrainGeometry.aspectRatio(cars: cars)
        let centerY = size.height * 0.5
        let minX = PassByMath.trainMinX(t: t, direction: dir, screenWidth: size.width, trainWidth: trainW)
        let speed = PassByMath.speed(t: t, screenWidth: size.width, trainWidth: trainW) // pt/s
        let blur = PassByMath.speedAmount(speed: speed, t: t)
        let bob = CGFloat(sin(t * 55)) * 0.8 * CGFloat(blur)

        ZStack(alignment: .topLeading) {
            // Speed lines behind the train.
            Canvas { context, canvasSize in
                PassByMath.drawSpeedLines(
                    in: &context, t: t, direction: dir, minX: minX,
                    trainWidth: trainW, trainHeight: trainH, centerY: centerY, amount: blur
                )
            }

            // A faint ghost for motion blur (cheap: just an offset copy).
            if blur > 0.05 {
                ShinkansenView(accent: accent, cars: cars, facing: dir)
                    .frame(width: trainW, height: trainH)
                    .position(
                        x: minX + trainW / 2 - dir.sign * min(CGFloat(speed) * 0.018, 46),
                        y: centerY + bob
                    )
                    .opacity(0.22 * blur)
            }

            ShinkansenView(accent: accent, cars: cars, facing: dir)
                .frame(width: trainW, height: trainH)
                .position(x: minX + trainW / 2, y: centerY + bob)

            // Gust-of-wind wake, drawn behind the hovering train.
            Canvas { context, canvasSize in
                PassByMath.drawWake(
                    in: &context, t: t, direction: dir, screenWidth: canvasSize.width,
                    trainWidth: trainW, trainHeight: trainH, centerY: centerY
                )
            }
        }
        .frame(width: size.width, height: size.height)
    }

    @ViewBuilder
    private func reducedFrame(t: Double, run: PassRun, size: CGSize) -> some View {
        let p = min(max(t / PassByMath.reducedDuration, 0), 1)
        ShinkansenView(accent: accent, cars: 1, facing: run.direction)
            .frame(width: 84)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .opacity(sin(p * .pi))
            .offset(x: run.direction.sign * CGFloat(p - 0.5) * 16)
            .position(x: size.width / 2, y: size.height * 0.5)
    }
}

// MARK: - Internals

struct PassRun: Equatable {
    var id: UUID
    var start: Date
    var direction: TrainDirection
    var reduced: Bool
}

struct PassHaptic: Equatable {
    var count = 0
    var beat: TrainHapticBeat = .silent
}

/// Timing curve and drawing for the pass-by. Non-isolated helpers usable from Canvas.
enum PassByMath {
    static let duration = 0.9
    static let wakeLife = 0.85
    static let reducedDuration = 1.2
    static var total: Double { duration + wakeLife }

    /// Eased 0...1 position: slow approach (ease-in), then a whoosh.
    static func progress(_ t: Double) -> Double {
        let p = min(max(t / duration, 0), 1)
        return p * p * (0.35 + 0.65 * p)
    }

    /// d(progress)/dt in 1/s.
    static func progressRate(_ t: Double) -> Double {
        guard t >= 0, t <= duration else { return 0 }
        let p = t / duration
        return (0.7 * p + 1.95 * p * p) / duration
    }

    static func distance(screenWidth: CGFloat, trainWidth: CGFloat) -> CGFloat {
        let peek = min(60, screenWidth * 0.15)
        return screenWidth + trainWidth + 24 - peek
    }

    static func trainMinX(t: Double, direction: TrainDirection, screenWidth: CGFloat, trainWidth: CGFloat) -> CGFloat {
        let peek = min(60, screenWidth * 0.15)
        let start: CGFloat
        let end: CGFloat
        switch direction {
        case .right:
            start = -trainWidth + peek
            end = screenWidth + 24
        case .left:
            start = screenWidth - peek
            end = -trainWidth - 24
        }
        return start + (end - start) * CGFloat(progress(t))
    }

    /// Tail x position (the back of the train) at time t.
    static func tailX(t: Double, direction: TrainDirection, screenWidth: CGFloat, trainWidth: CGFloat) -> CGFloat {
        let minX = trainMinX(t: t, direction: direction, screenWidth: screenWidth, trainWidth: trainWidth)
        return direction == .right ? minX : minX + trainWidth
    }

    static func speed(t: Double, screenWidth: CGFloat, trainWidth: CGFloat) -> Double {
        progressRate(t) * Double(distance(screenWidth: screenWidth, trainWidth: trainWidth))
    }

    /// 0...1 "how fast does it feel", fading out after the train has left.
    static func speedAmount(speed: Double, t: Double) -> Double {
        let base = min(speed / 2200, 1)
        if t <= duration { return base }
        return max(0, 1 - (t - duration) / 0.25) * min(1, base + 0.6)
    }

    static func drawSpeedLines(
        in context: inout GraphicsContext,
        t: Double,
        direction: TrainDirection,
        minX: CGFloat,
        trainWidth: CGFloat,
        trainHeight: CGFloat,
        centerY: CGFloat,
        amount: Double
    ) {
        guard amount > 0.02 else { return }
        let back = direction.opposite.sign
        let tail = direction == .right ? minX : minX + trainWidth
        for i in 0..<14 {
            let r1 = TrainNoise.unit(i, 11)
            let r2 = TrainNoise.unit(i, 12)
            let r3 = TrainNoise.unit(i, 13)
            let y = centerY + (CGFloat(r1) - 0.5) * trainHeight * 1.7
            // Lines run along and behind the train.
            let along = CGFloat(r3) * trainWidth * 1.1
            let x0 = tail + direction.sign * (trainWidth - along)
            let length = (50 + 190 * CGFloat(r2)) * CGFloat(amount)
            var path = Path()
            path.move(to: CGPoint(x: x0, y: y))
            path.addLine(to: CGPoint(x: x0 + back * length, y: y))
            context.stroke(
                path,
                with: .color(TrainPalette.speedLine.opacity(0.18 + 0.3 * amount * r2)),
                style: StrokeStyle(lineWidth: 1.2 + 1.6 * CGFloat(r1), lineCap: .round)
            )
        }
    }

    static func drawWake(
        in context: inout GraphicsContext,
        t: Double,
        direction: TrainDirection,
        screenWidth: CGFloat,
        trainWidth: CGFloat,
        trainHeight: CGFloat,
        centerY: CGFloat
    ) {
        // A gust of wind rushing off the tail: streaks born along the train's
        // path stretch out backwards, waver and fade. Some curl at the end.
        let gusts = 16
        let trail = direction.opposite
        let back = trail.sign
        for k in 0..<gusts {
            let born = duration * (0.08 + 0.92 * Double(k) / Double(gusts - 1))
            let age = t - born
            guard age >= 0, age <= wakeLife else { continue }
            let q = age / wakeLife
            let r1 = TrainNoise.unit(k, 21)
            let r2 = TrainNoise.unit(k, 22)
            let r3 = TrainNoise.unit(k, 23)
            let origin = tailX(t: born, direction: direction, screenWidth: screenWidth, trainWidth: trainWidth)
            let length = trainHeight * CGFloat(0.9 + 2.6 * (1 - pow(1 - q, 2))) * CGFloat(0.7 + 0.6 * r1)
            let x = origin
                + back * CGFloat(age) * 70
                + back * length / 2
            let y = centerY
                + trainHeight * (CGFloat(r2) - 0.5) * 0.9
                - CGFloat(age) * trainHeight * 0.12
            let opacity = pow(1 - q, 1.4) * 0.85 * min(age / 0.05, 1)
            WindPainter.gust(
                in: &context,
                center: CGPoint(x: x, y: y),
                length: length,
                thickness: max(1.2, trainHeight * 0.05) * CGFloat(0.7 + 0.6 * r3),
                opacity: opacity,
                trail: trail,
                curl: r3 > 0.55,
                wave: 0.06 + 0.06 * CGFloat(r1)
            )
        }
    }
}

// MARK: - Modifiers

private struct ShinkansenPassByModifier<Trigger: Equatable>: ViewModifier {
    let trigger: Trigger
    let direction: TrainDirection
    let accent: Color

    @Environment(\.shinkansenShakesContent) private var shakesContent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var count = 0
    @State private var shakeOffset: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .offset(x: shakeOffset)
            .overlay {
                ShinkansenPassByView(trigger: count, direction: direction, accent: accent)
            }
            .onChange(of: trigger) {
                count &+= 1
            }
            .task(id: count) {
                guard count > 0, shakesContent, !reduceMotion else { return }
                try? await Task.sleep(for: .milliseconds(380))
                // A short decaying wobble, timed to the whoosh.
                for x in [CGFloat(5), -4, 3, -2, 1, 0] {
                    if Task.isCancelled { break }
                    withAnimation(.easeInOut(duration: 0.06)) { shakeOffset = x }
                    try? await Task.sleep(for: .milliseconds(60))
                }
                if shakeOffset != 0 { shakeOffset = 0 }
            }
    }
}

private struct ShinkansenSwipeModifier: ViewModifier {
    let minimumDistance: CGFloat
    let accent: Color
    let onSwipe: (TrainDirection) -> Void

    @State private var count = 0
    @State private var direction: TrainDirection = .right

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 16)
                    .onEnded { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        let predicted = value.predictedEndTranslation.width
                        guard abs(dx) > abs(dy) * 1.4,
                              max(abs(dx), abs(predicted)) >= minimumDistance else { return }
                        let sign = abs(dx) >= 8 ? dx : predicted
                        let swiped: TrainDirection = sign > 0 ? .right : .left
                        direction = swiped
                        count &+= 1
                        onSwipe(swiped)
                    }
            )
            .shinkansenPassBy(trigger: count, direction: direction, accent: accent)
    }
}

private struct ShinkansenTapSideModifier: ViewModifier {
    let accent: Color
    let onTap: (TrainDirection) -> Void

    @State private var width: CGFloat = 0
    @State private var count = 0
    @State private var direction: TrainDirection = .right

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { newWidth in
                width = newWidth
            }
            .onTapGesture { location in
                let tapped: TrainDirection = location.x < width / 2 ? .left : .right
                direction = tapped
                count &+= 1
                onTap(tapped)
            }
            .shinkansenPassBy(trigger: count, direction: direction, accent: accent)
    }
}

extension View {
    /// Overlays a bullet train that zooms across every time `trigger` changes.
    ///
    ///     @State private var passes = 0
    ///     HomeView()
    ///         .shinkansenPassBy(trigger: passes, direction: .left)
    ///     // later: passes += 1
    func shinkansenPassBy<Trigger: Equatable>(
        trigger: Trigger,
        direction: TrainDirection = .right,
        accent: Color = TrainPalette.green
    ) -> some View {
        modifier(ShinkansenPassByModifier(trigger: trigger, direction: direction, accent: accent))
    }

    /// Detects a horizontal swipe, sends a train past in that direction and calls back.
    /// Runs simultaneously with other gestures (scrolling, buttons keep working).
    func shinkansenSwipe(
        minimumDistance: CGFloat = 44,
        accent: Color = TrainPalette.green,
        onSwipe: @escaping (TrainDirection) -> Void = { _ in }
    ) -> some View {
        modifier(ShinkansenSwipeModifier(minimumDistance: minimumDistance, accent: accent, onSwipe: onSwipe))
    }

    /// Tap on the left half -> train goes left; right half -> train goes right.
    /// Meant for non-button "modules" (cards); buttons should use `.trainTapStyle()`.
    func shinkansenTap(
        accent: Color = TrainPalette.green,
        onTap: @escaping (TrainDirection) -> Void = { _ in }
    ) -> some View {
        modifier(ShinkansenTapSideModifier(accent: accent, onTap: onTap))
    }
}
