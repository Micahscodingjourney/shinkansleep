//
//  CelestialButton.swift
//  Shinkansleep — Features/Shared
//
//  The Settings button on Home, drawn as part of the sky: a warm sun by day (and in
//  Plain mode), a crescent moon with a few twinkling stars by night. The sun's rays turn
//  slowly and it breathes a little; switching day/night spins one body out and the other in.
//  Reduce Motion keeps it still.
//

import SwiftUI

/// Colours shared by the button and the circular reveal it opens.
enum Celestial {
    static let sunCore = Color(hex: "#FFC94A")
    static let sunHalo = Color(hex: "#FFE7A3")
    static let moon = Color(hex: "#FFF6D8")

    /// The colour of the body shown for `appearance` (the reveal starts in this colour).
    static func color(for appearance: SceneAppearance) -> Color {
        appearance.isNight ? moon : sunCore
    }
}

struct CelestialButton: View {
    var appearance: SceneAppearance
    var size: CGFloat = 48
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            CelestialIcon(isNight: appearance.isNight)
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

// MARK: - Icon

/// Sun or moon, with a spin-and-fade between them when the scene flips.
struct CelestialIcon: View {
    var isNight: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            ZStack {
                if isNight {
                    MoonBody(side: side)
                        .transition(reduceMotion ? AnyTransition.opacity : AnyTransition(CelestialSwap()))
                } else {
                    SunBody(side: side)
                        .transition(reduceMotion ? AnyTransition.opacity : AnyTransition(CelestialSwap()))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.3) : .spring(duration: 0.7, bounce: 0.25), value: isNight)
        .accessibilityHidden(true)
    }
}

/// The outgoing body spins away and shrinks; the incoming one spins in from the other side.
private struct CelestialSwap: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .rotationEffect(.degrees(phase.value * 120))
            .scaleEffect(phase.isIdentity ? 1 : 0.3)
            .opacity(phase.isIdentity ? 1 : 0)
    }
}

// MARK: Sun

private struct SunBody: View {
    var side: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Seconds for one full turn of the rays.
    private let turnDuration: Double = 20
    /// Seconds for one breath of the pulse.
    private let pulseDuration: Double = 3

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            let angle = (time / turnDuration).truncatingRemainder(dividingBy: 1) * 360
            let pulse = 1 + 0.06 * sin(time * 2 * .pi / pulseDuration)

            ZStack {
                // Soft halo
                Circle()
                    .fill(Celestial.sunHalo)
                    .frame(width: side * 0.66, height: side * 0.66)
                    .blur(radius: side * 0.08)
                    .opacity(0.9)
                    .scaleEffect(pulse)

                // Eight rays
                ZStack {
                    ForEach(0..<8, id: \.self) { index in
                        Capsule()
                            .fill(Celestial.sunCore)
                            .frame(width: side * 0.07, height: side * 0.15)
                            .offset(y: -side * 0.38)
                            .rotationEffect(.degrees(Double(index) * 45))
                    }
                }
                .rotationEffect(.degrees(angle))

                // Core
                Circle()
                    .fill(RadialGradient(colors: [Celestial.sunHalo, Celestial.sunCore],
                                         center: UnitPoint(x: 0.38, y: 0.35),
                                         startRadius: 0, endRadius: side * 0.26))
                    .frame(width: side * 0.46, height: side * 0.46)
                    .scaleEffect(1 + (pulse - 1) * 0.5)
                    .shadow(color: Celestial.sunCore.opacity(0.55), radius: side * 0.06)
            }
            .frame(width: side, height: side)
        }
    }
}

// MARK: Moon

private struct MoonBody: View {
    var side: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Tiny stars around the moon: position as a fraction of the button, size, twinkle phase.
    private let stars: [(x: CGFloat, y: CGFloat, size: CGFloat, phase: Double)] = [
        (0.16, 0.22, 0.16, 0.0),
        (0.84, 0.74, 0.12, 2.1),
        (0.22, 0.84, 0.10, 4.0),
    ]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: reduceMotion)) { timeline in
            let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate

            ZStack {
                // Glow
                CrescentShape()
                    .fill(Celestial.moon)
                    .frame(width: side * 0.56, height: side * 0.56)
                    .blur(radius: side * 0.09)
                    .opacity(0.55)

                CrescentShape()
                    .fill(Celestial.moon)
                    .frame(width: side * 0.56, height: side * 0.56)
                    .shadow(color: Celestial.moon.opacity(0.6), radius: side * 0.04)

                ForEach(stars.indices, id: \.self) { index in
                    let star = stars[index]
                    let wave = 0.5 + 0.5 * sin(time * 1.6 + star.phase)
                    TwinkleStar()
                        .fill(Color.white)
                        .frame(width: side * star.size, height: side * star.size)
                        .scaleEffect(reduceMotion ? 1 : 0.7 + 0.3 * wave)
                        .opacity(reduceMotion ? 0.85 : 0.35 + 0.6 * wave)
                        .position(x: side * star.x, y: side * star.y)
                }
            }
            .frame(width: side, height: side)
        }
    }
}

/// A crescent opening to the upper right, like the one the night scene used to draw.
struct CrescentShape: Shape {
    func path(in rect: CGRect) -> Path {
        let disc = Path(ellipseIn: rect)
        let bite = Path(ellipseIn: rect
            .offsetBy(dx: rect.width * 0.32, dy: -rect.height * 0.22)
            .insetBy(dx: rect.width * 0.04, dy: rect.height * 0.04))
        return disc.subtracting(bite)
    }
}

/// A four-pointed twinkle.
private struct TwinkleStar: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) / 2
        let inner = outer * 0.28
        var path = Path()
        for index in 0..<8 {
            let radius = index.isMultiple(of: 2) ? outer : inner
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

#Preview("Sun and moon") {
    @Previewable @State var isNight = false
    VStack(spacing: 24) {
        CelestialButton(appearance: isNight ? .night : .day) {}
            .padding(24)
            .background(isNight ? Color(hex: "#0F2350") : Color(hex: "#CFE3F7"), in: .rect(cornerRadius: 20))
        Toggle("Night", isOn: $isNight).padding(.horizontal, 60)
    }
}
