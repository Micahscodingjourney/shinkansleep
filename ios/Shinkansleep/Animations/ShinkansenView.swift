import SwiftUI

// MARK: - Public view

/// The Shinkansleep mascot: an original, generic bullet train drawn entirely with
/// paths (no image assets). White body, blue stripe, an accent pinstripe, windows,
/// cab window and a long aerodynamic nose. It has no wheels: it hovers a little above its
/// shadow on a soft glow, bobbing gently (still under Reduce Motion).
///
/// The train faces right by default. Pass `facing: .left` (or use it inside
/// `ShinkansenPassByView`, which does this for you) to mirror it.
///
///     ShinkansenView()                                   // 3 cars, green accent
///     ShinkansenView(accent: .pink, cars: 1, isSleeping: true)
///         .frame(width: 160)
///     ShinkansenView(cars: 2, livery: .sakuraPink)       // see LiveryStyle.swift
///
/// The view keeps its own aspect ratio (`.fit`), so give it a width *or* a height.
struct ShinkansenView: View {
    var accent: Color
    var cars: Int
    var isSleeping: Bool
    var facing: TrainDirection
    /// Paint scheme. nil (the default) follows `\.shinkansenLivery`, the user's pick in the
    /// app (classic blue stripe when nothing is set).
    var livery: TrainLiveryStyle?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shinkansenLivery) private var environmentLivery

    init(
        accent: Color = TrainPalette.green,
        cars: Int = 3,
        isSleeping: Bool = false,
        facing: TrainDirection = .right,
        livery: TrainLiveryStyle? = nil
    ) {
        self.accent = accent
        self.cars = min(max(cars, 1), 8)
        self.isSleeping = isSleeping
        self.facing = facing
        self.livery = livery
    }

    var body: some View {
        let cars = self.cars
        let accent = self.accent
        let facing = self.facing
        let livery = self.livery ?? environmentLivery
        let unitWidth = TrainGeometry.width(cars: cars)
        let label: LocalizedStringKey = isSleeping ? "Sleeping bullet train" : "Bullet train"

        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let hover = reduceMotion ? TrainGeometry.hoverRest : TrainGeometry.hoverRest + TrainGeometry.hoverAmplitude * sin(t * 2.2)
            Canvas { context, size in
                TrainRenderer.draw(
                    in: &context, size: size, cars: cars, accent: accent, facing: facing, hover: hover, livery: livery
                )
            }
        }
        .aspectRatio(unitWidth / TrainGeometry.height, contentMode: .fit)
        .overlay(alignment: .topLeading) {
            if isSleeping {
                GeometryReader { proxy in
                    let scale = proxy.size.width / unitWidth
                    let cab = TrainGeometry.cabPoint(cars: cars)
                    let x = facing == .right ? cab.x : unitWidth - cab.x
                    SleepyZsView(
                        fontSize: max(9, proxy.size.height * 0.28),
                        drift: facing.opposite.sign
                    )
                    .position(x: x * scale, y: cab.y * scale)
                }
                .allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
    }
}

// MARK: - Reusable silhouette shape

/// The lead-car profile (nose to the right) as a `Shape`, stretched to the rect.
/// Useful for icons, masks or tab-bar glyphs.
struct ShinkansenSilhouette: Shape {
    func path(in rect: CGRect) -> Path {
        let unit = TrainShapes.noseCarBody
        let sx = rect.width / TrainGeometry.carLength
        let sy = rect.height / TrainGeometry.bodyHeight
        return unit.applying(
            CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: sx, y: sy)
        )
    }
}

// MARK: - Geometry (unit space)

/// All train drawing happens in a unit space: each car is 100 x 22 units for the
/// body, hovering above its shadow (no wheels); the whole train is 30 units tall.
enum TrainGeometry {
    static let carLength: CGFloat = 100
    static let bodyHeight: CGFloat = 22
    static let gap: CGFloat = 2.5
    static let height: CGFloat = 30
    /// Car bodies start 1 unit below the top so strokes are not clipped.
    static let bodyTop: CGFloat = 1
    /// How far the train floats up from its resting place, in units, and how much it bobs.
    static let hoverRest: CGFloat = 0.6
    static let hoverAmplitude: CGFloat = 0.6

    static func width(cars: Int) -> CGFloat {
        let n = CGFloat(max(cars, 1))
        return n * carLength + (n - 1) * gap
    }

    static func aspectRatio(cars: Int) -> CGFloat {
        width(cars: cars) / height
    }

    /// The top of the cab window of the lead car (train facing right), unit space.
    static func cabPoint(cars: Int) -> CGPoint {
        CGPoint(x: width(cars: cars) - carLength + 74, y: bodyTop + 1.5)
    }
}

enum TrainShapes {
    /// Lead car body, nose to the right, in car-local units (0...100 x 0...22).
    static var noseCarBody: Path {
        var p = Path()
        p.move(to: CGPoint(x: 0, y: 20))
        p.addLine(to: CGPoint(x: 0, y: 4))
        p.addQuadCurve(to: CGPoint(x: 4, y: 0), control: CGPoint(x: 0, y: 0))
        p.addLine(to: CGPoint(x: 50, y: 0))
        // Long, gently falling aerodynamic nose.
        p.addCurve(
            to: CGPoint(x: 100, y: 16.5),
            control1: CGPoint(x: 74, y: 0),
            control2: CGPoint(x: 96, y: 7.5)
        )
        // Rounded tip and chin.
        p.addQuadCurve(to: CGPoint(x: 95, y: 22), control: CGPoint(x: 101.5, y: 21.5))
        p.addLine(to: CGPoint(x: 2, y: 22))
        p.addQuadCurve(to: CGPoint(x: 0, y: 20), control: CGPoint(x: 0, y: 22))
        p.closeSubpath()
        return p
    }

    static var middleCarBody: Path {
        Path(roundedRect: CGRect(x: 0, y: 0, width: 100, height: 22), cornerRadius: 3.5, style: .continuous)
    }

    /// Wrap-around cab window on the nose, car-local units.
    static var cabWindow: Path {
        var p = Path()
        p.move(to: CGPoint(x: 67, y: 3.0))
        p.addQuadCurve(to: CGPoint(x: 83.5, y: 6.9), control: CGPoint(x: 77, y: 3.2))
        p.addLine(to: CGPoint(x: 82, y: 9.0))
        p.addQuadCurve(to: CGPoint(x: 66.5, y: 6.4), control: CGPoint(x: 73.5, y: 8.6))
        p.closeSubpath()
        return p
    }
}

// MARK: - Renderer

/// Draws the train into a `GraphicsContext`. Plain (non-isolated) code so it can be
/// called from any Canvas renderer.
enum TrainRenderer {
    enum CarKind { case lead, middle, tail }

    static func draw(
        in context: inout GraphicsContext,
        size: CGSize,
        cars: Int,
        accent: Color,
        facing: TrainDirection,
        hover: CGFloat = 0,
        livery: TrainLiveryStyle = .classicBlueStripe
    ) {
        let cars = max(cars, 1)
        let w = TrainGeometry.width(cars: cars)
        let h = TrainGeometry.height
        let scale = min(size.width / w, size.height / h)
        guard scale > 0, scale.isFinite else { return }

        var ctx = context
        ctx.translateBy(x: (size.width - w * scale) / 2, y: (size.height - h * scale) / 2)
        ctx.scaleBy(x: scale, y: scale)
        if facing == .left {
            ctx.translateBy(x: w, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        }

        let length = TrainGeometry.carLength
        let gap = TrainGeometry.gap
        let top = TrainGeometry.bodyTop

        // Soft ground shadow: it stays put and fades a touch as the train floats higher.
        let lift = max(0, hover)
        ctx.fill(
            Path(ellipseIn: CGRect(x: 6 + lift * 2, y: 28.3, width: w - 12 - lift * 4, height: 1.6)),
            with: .color(.black.opacity(0.11 - Double(lift) * 0.02))
        )

        // Everything above the shadow floats.
        ctx.translateBy(x: 0, y: -hover)

        // Gangways between cars.
        if cars > 1 {
            for i in 0..<(cars - 1) {
                let x = CGFloat(i) * (length + gap) + length
                ctx.fill(
                    Path(roundedRect: CGRect(x: x - 0.6, y: top + 4, width: gap + 1.2, height: 15), cornerRadius: 0.6),
                    with: .color(TrainPalette.gangway)
                )
            }
        }

        for i in 0..<cars {
            let kind: CarKind
            if i == cars - 1 {
                kind = .lead
            } else if i == 0 {
                kind = .tail
            } else {
                kind = .middle
            }
            var car = ctx
            let originX = CGFloat(i) * (length + gap)
            if kind == .tail {
                car.translateBy(x: originX + length, y: top)
                car.scaleBy(x: -1, y: 1)
            } else {
                car.translateBy(x: originX, y: top)
            }
            drawCar(in: &car, kind: kind, accent: livery.resolvedAccent(fallback: accent), livery: livery)
        }
    }

    private static func drawCar(in ctx: inout GraphicsContext, kind: CarKind, accent: Color, livery: TrainLiveryStyle) {
        let hasNose = kind != .middle
        let body = hasNose ? TrainShapes.noseCarBody : TrainShapes.middleCarBody

        // Maglev-style hover glow under the body instead of wheels.
        var glow = ctx
        glow.addFilter(.blur(radius: 1.1))
        glow.fill(
            Path(roundedRect: CGRect(x: 9, y: 21.8, width: 80, height: 3.0), cornerRadius: 1.5),
            with: .color(livery.hoverGlow.opacity(0.55))
        )
        ctx.fill(
            Path(roundedRect: CGRect(x: 12, y: 22.4, width: 74, height: 1.0), cornerRadius: 0.5),
            with: .color(livery.hoverGlow.opacity(0.9))
        )

        // Body with a subtle bottom shade.
        ctx.fill(
            body,
            with: .linearGradient(
                Gradient(colors: [livery.body, livery.body, livery.bodyShade]),
                startPoint: CGPoint(x: 0, y: 0),
                endPoint: CGPoint(x: 0, y: 22)
            )
        )

        // Livery, clipped to the body so it follows the nose.
        var stripes = ctx
        stripes.clip(to: body)
        stripes.fill(Path(CGRect(x: -1, y: 12.0, width: 103, height: 0.9)), with: .color(accent))
        stripes.fill(Path(CGRect(x: -1, y: 13.5, width: 103, height: 3.0)), with: .color(livery.stripe))
        stripes.fill(Path(CGRect(x: -1, y: 20.0, width: 103, height: 2.5)), with: .color(livery.skirt))

        // Doors.
        let doors: [CGFloat] = hasNose ? [2.6] : [2.6, 93.6]
        for dx in doors {
            ctx.stroke(
                Path(roundedRect: CGRect(x: dx, y: 3.5, width: 3.8, height: 16), cornerRadius: 0.8),
                with: .color(TrainPalette.door),
                lineWidth: 0.35
            )
        }

        // Passenger windows.
        let lastWindow: CGFloat = hasNose ? 47.6 : 88.6
        for wx in stride(from: CGFloat(9), through: lastWindow, by: 5.5) {
            let rect = CGRect(x: wx, y: 5.5, width: 3.6, height: 3.4)
            ctx.fill(Path(roundedRect: rect, cornerRadius: 0.9), with: .color(livery.window))
            ctx.fill(
                Path(roundedRect: CGRect(x: wx + 0.5, y: 5.9, width: 1.1, height: 0.7), cornerRadius: 0.3),
                with: .color(livery.windowGlint.opacity(0.8))
            )
        }

        if hasNose {
            // Cab window with a little glint.
            let cab = TrainShapes.cabWindow
            ctx.fill(
                cab,
                with: .linearGradient(
                    Gradient(colors: [livery.window, livery.window.opacity(0.85)]),
                    startPoint: CGPoint(x: 67, y: 3),
                    endPoint: CGPoint(x: 83, y: 9)
                )
            )
            var glint = Path()
            glint.move(to: CGPoint(x: 70, y: 4.0))
            glint.addQuadCurve(to: CGPoint(x: 79, y: 5.0), control: CGPoint(x: 75, y: 3.7))
            ctx.stroke(glint, with: .color(livery.windowGlint.opacity(0.9)), lineWidth: 0.5)

            // Headlight (lead) / tail light (rear car).
            let light = kind == .lead ? TrainPalette.headlight : TrainPalette.taillight
            ctx.fill(
                Path(ellipseIn: CGRect(x: 93, y: 17.4, width: 3.6, height: 1.6)),
                with: .color(light)
            )
        }

        ctx.stroke(body, with: .color(livery.outline), lineWidth: 0.35)
    }
}

// MARK: - Sleepy "z z" bubbles

/// Little "z" bubbles that float up and fade. Static when Reduce Motion is on.
struct SleepyZsView: View {
    var fontSize: CGFloat
    /// -1 drifts left as they rise, +1 drifts right.
    var drift: CGFloat = -1

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                HStack(alignment: .bottom, spacing: fontSize * 0.2) {
                    bubble("z", size: fontSize * 0.8)
                    bubble("z", size: fontSize)
                        .offset(y: -fontSize * 0.6)
                }
                .offset(x: drift * fontSize * 0.6, y: -fontSize * 0.9)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    ZStack {
                        ForEach(0..<3, id: \.self) { i in
                            let raw = t / 2.4 + Double(i) / 3.0
                            let p = raw - raw.rounded(.down)
                            let cp = CGFloat(p)
                            let wobble = CGFloat(sin(p * .pi * 2)) * fontSize * 0.25
                            let dx: CGFloat = drift * cp * fontSize * 1.1 + wobble
                            let dy: CGFloat = -cp * fontSize * 2.8
                            bubble("z", size: fontSize)
                                .scaleEffect(0.55 + 0.6 * cp)
                                .offset(x: dx, y: dy)
                                .opacity(sin(p * .pi))
                        }
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func bubble(_ text: String, size: CGFloat) -> some View {
        Text(text)
            .font(.system(size: size, weight: .heavy, design: .rounded))
            .foregroundStyle(TrainPalette.blue)
            .padding(size * 0.18)
            .background(Circle().fill(.white.opacity(0.9)))
            .overlay(Circle().stroke(TrainPalette.blue.opacity(0.25), lineWidth: 1))
    }
}
