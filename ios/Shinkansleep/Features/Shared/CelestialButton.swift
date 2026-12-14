//
//  CelestialButton.swift
//  Shinkansleep — Features/Shared
//
//  The Settings button on Home: one soft, rounded gear that is also the sky's sun or moon.
//  The silhouette never changes. By day (and in Plain mode) the gear is gold, a big warm sun
//  fills its middle and the whole gear turns slowly. By night it cools to lavender and stops
//  turning, settling half a lobe on; a navy ring opens round the disc, the disc shrinks to a
//  pale moon, a shadow slides across it to leave a crescent and a small star pops in beside
//  it and twinkles. Reduce Motion keeps it still and swaps with a short fade.
//
//  Geometry is in a 60-unit box centred on 0 (matching the web preview's SVG viewBox
//  "-30 -30 60 60") and scaled to the button's size.
//

import SwiftUI

/// Colours shared by the button and the circular reveal it opens.
enum Celestial {
    // Day: the sun.
    static let dayGearTop = Color(hex: "#F2C25C")
    static let dayGearBottom = Color(hex: "#D98F2B")
    static let sunCore = Color(hex: "#EDB84A")
    static let sunHalo = Color(hex: "#FBE7A1")

    // Night: the moon.
    static let nightGearTop = Color(hex: "#A9B6F2")
    static let nightGearBottom = Color(hex: "#6F7FD0")
    static let nightRing = Color(hex: "#101845")
    static let moon = Color(hex: "#DCE1FA")
    static let moonGlow = Color(hex: "#8C9BDF")
    static let star = Color(hex: "#E6EAFF")

    /// The colour the circular reveal starts in for `appearance`: gold by day, lavender at night.
    static func color(for appearance: SceneAppearance) -> Color {
        appearance.isNight ? moonGlow : sunCore
    }

    /// The lighter partner of `color(for:)` (the sun's highlight or the moon's face).
    static func highlight(for appearance: SceneAppearance) -> Color {
        appearance.isNight ? moon : sunHalo
    }
}

struct CelestialButton: View {
    var appearance: SceneAppearance
    var size: CGFloat = 48
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            CelestialGear(isNight: appearance.isNight)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(CelestialPressStyle())
        .accessibilityLabel("Settings")
        .accessibilityHint("Opens settings")
    }
}

/// Squashes slightly while pressed.
private struct CelestialPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .animation(.spring(duration: 0.25, bounce: 0.4), value: configuration.isPressed)
    }
}

// MARK: - Gear

/// The sun/moon gear, drawn in a 60-unit box scaled to the view's side.
struct CelestialGear: View {
    var isNight: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Size of the design box the numbers below are in.
    private static let box: CGFloat = 60
    /// Seconds for one idle turn by day.
    private static let turnDuration: Double = 30
    private static let degreesPerSecond = 360 / turnDuration
    /// Where the gear settles at night, past wherever its spin stopped (half a lobe).
    private static let nightSettle: Double = 22.5

    private static let sunRadius: CGFloat = 12
    private static let moonRadius: CGFloat = 9.4
    private static let ringRadius: CGFloat = 12.6
    private static let shadowRadius: CGFloat = 7
    private static let shadowNight = CGSize(width: 3.6, height: -2.6)
    /// By day the shadow waits off the disc, up and to the right.
    private static let shadowDay = CGSize(width: 21.6, height: -20.6)
    private static let starCenter = CGPoint(x: 5.6, y: -2.9)
    private static let starRadius: CGFloat = 3.7
    /// Seconds for one twinkle.
    private static let twinklePeriod: Double = 2.4

    /// Idle angle reached when the gear last stopped.
    @State private var restAngle: Double = 0
    /// When the current daytime spin started.
    @State private var spinStart = Date()
    /// Whether the idle spin is running.
    @State private var spinning: Bool
    /// When the star finished popping in (twinkling starts after this).
    @State private var twinkleStart = Date.distantPast

    init(isNight: Bool) {
        self.isNight = isNight
        _spinning = State(initialValue: !isNight)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            let now = timeline.date
            GeometryReader { proxy in
                let side = min(proxy.size.width, proxy.size.height)
                let unit = side / Self.box
                ZStack {
                    gear(side: side, idle: idleAngle(at: now))
                    disc(unit: unit)
                    star(unit: unit, now: now)
                }
                .frame(width: side, height: side)
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .onChange(of: isNight) { _, night in
            let now = Date()
            if night {
                restAngle = idleAngle(at: now)
                spinning = false
                twinkleStart = now.addingTimeInterval(1)
            } else {
                restAngle = idleAngle(at: now)
                spinStart = now
                spinning = true
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: Timing

    private var fade: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .easeInOut(duration: 0.6)
    }

    /// Disc radius and shadow: material-style ease, the shadow a beat behind.
    private var discMotion: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .timingCurve(0.4, 0, 0.2, 1, duration: 0.6)
    }

    private var shadowMotion: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .timingCurve(0.4, 0, 0.2, 1, duration: 0.6).delay(0.1)
    }

    private var starMotion: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.5, bounce: 0.45).delay(0.35)
    }

    private var settleMotion: Animation {
        .spring(duration: 0.7, bounce: 0.35)
    }

    private func idleAngle(at date: Date) -> Double {
        guard !reduceMotion else { return 0 }
        guard spinning else { return restAngle }
        return restAngle + date.timeIntervalSince(spinStart) * Self.degreesPerSecond
    }

    // MARK: Layers

    /// The gear: day and night gradients layered and cross-faded.
    private func gear(side: CGFloat, idle: Double) -> some View {
        ZStack {
            SoftGearShape()
                .fill(LinearGradient(colors: [Celestial.dayGearTop, Celestial.dayGearBottom],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .opacity(isNight ? 0 : 1)
            SoftGearShape()
                .fill(LinearGradient(colors: [Celestial.nightGearTop, Celestial.nightGearBottom],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .opacity(isNight ? 1 : 0)
        }
        .animation(fade, value: isNight)
        .rotationEffect(.degrees(idle))
        .rotationEffect(.degrees(!reduceMotion && isNight ? Self.nightSettle : 0))
        .animation(reduceMotion ? nil : settleMotion, value: isNight)
        .frame(width: side, height: side)
    }

    /// The navy ring, then the sun or moon with the shadow that makes the crescent.
    private func disc(unit: CGFloat) -> some View {
        let radius = (isNight ? Self.moonRadius : Self.sunRadius) * unit
        let shadow = isNight ? Self.shadowNight : Self.shadowDay
        let sunGradient = RadialGradient(colors: [Celestial.sunHalo, Celestial.sunCore],
                                         center: UnitPoint(x: 0.4, y: 0.35),
                                         startRadius: 0, endRadius: Self.sunRadius * 2 * 0.75 * unit)
        return ZStack {
            Circle()
                .fill(Celestial.nightRing)
                .frame(width: Self.ringRadius * 2 * unit, height: Self.ringRadius * 2 * unit)
                .opacity(isNight ? 1 : 0)
                .animation(reduceMotion ? fade : .easeInOut(duration: 0.5), value: isNight)

            ZStack {
                ZStack {
                    Circle().fill(Celestial.moon)
                    Circle().fill(sunGradient)
                        .opacity(isNight ? 0 : 1)
                        .animation(fade, value: isNight)
                }
                .frame(width: radius * 2, height: radius * 2)
                .animation(discMotion, value: isNight)

                Circle()
                    .fill(Color.black)
                    .frame(width: Self.shadowRadius * 2 * unit, height: Self.shadowRadius * 2 * unit)
                    .offset(x: shadow.width * unit, y: shadow.height * unit)
                    .blendMode(.destinationOut)
                    .animation(shadowMotion, value: isNight)
            }
            .frame(width: Self.box * unit, height: Self.box * unit)
            .compositingGroup()
        }
    }

    /// The four-point star beside the crescent: pops in with a spring, then twinkles.
    private func star(unit: CGFloat, now: Date) -> some View {
        // 0 at rest, 1 at the dimmest point of a twinkle (ease in and out, like the preview).
        let elapsed = now.timeIntervalSince(twinkleStart)
        let dip = reduceMotion || !isNight || elapsed < 0
            ? 0
            : 0.5 - 0.5 * cos(elapsed / Self.twinklePeriod * 2 * .pi)
        let side = Self.starRadius * 2 * unit
        return TwinkleStar()
            .fill(Celestial.star)
            .frame(width: side, height: side)
            .scaleEffect(1 - 0.3 * dip)
            .opacity(1 - 0.65 * dip)
            .scaleEffect(isNight || reduceMotion ? 1 : 0.2)
            .opacity(isNight ? 1 : 0)
            .animation(starMotion, value: isNight)
            .offset(x: Self.starCenter.x * unit, y: Self.starCenter.y * unit)
    }
}

/// The shared gear silhouette: a soft, rounded gear with eight lobes and no hole.
/// In a 60-unit box the radius at angle θ (from straight up) is
/// 20.5 + 3.6 · tanh(2.6 · cos 8θ) / tanh 2.6, so it reaches 24.1 at a lobe and 16.9 between.
struct SoftGearShape: Shape {
    var lobes = 8
    var samples = 240

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 60
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let norm = tanh(2.6)
        var path = Path()
        for index in 0..<samples {
            let theta = Double(index) / Double(samples) * 2 * .pi
            let radius = 20.5 + 3.6 * tanh(2.6 * cos(Double(lobes) * theta)) / norm
            let point = CGPoint(x: center.x + CGFloat(radius * sin(theta)) * scale,
                                y: center.y - CGFloat(radius * cos(theta)) * scale)
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

/// A four-pointed twinkle (points reach the frame's edges, waist at 38% of its radius, as in the preview).
private struct TwinkleStar: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) / 2
        let inner = outer * 0.382
        var path = Path()
        for index in 0..<8 {
            let isPoint = index.isMultiple(of: 2)
            let radius = isPoint ? outer : inner
            let angle = Double(index) * .pi / 4 - .pi / 2
            let point = CGPoint(x: center.x + radius * CGFloat(cos(angle)),
                                y: center.y + radius * CGFloat(sin(angle)))
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

// MARK: - Previews

#Preview("Sun and moon gear") {
    @Previewable @State var isNight = false
    VStack(spacing: 24) {
        CelestialButton(appearance: isNight ? .night : .day, size: 44) {}
            .padding(24)
            .background(isNight ? Color(hex: "#0F2350") : Color(hex: "#CFE3F7"), in: .rect(cornerRadius: 20))
        Toggle("Night", isOn: $isNight).padding(.horizontal, 60)
    }
}
