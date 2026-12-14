//
//  CelestialButton.swift
//  Shinkansleep — Features/Shared
//
//  The Settings button on Home: one gear that is also the sky's sun or moon. The outline
//  never changes. By day (and in Plain mode) it is warm gold, its teeth read as rays, a sun
//  sits in its hole and the whole gear turns slowly. By night it cools to moonlight silver,
//  stops turning, a shadow slides across the disc to leave a crescent, and a small star
//  twinkles by the top-right tooth. Switching modes cross-fades the colours and springs the
//  gear on by one tooth. Reduce Motion keeps it still and swaps with a short fade.
//

import SwiftUI

/// Colours shared by the button and the circular reveal it opens.
enum Celestial {
    static let sunCore = Color(hex: "#FFC94A")
    static let sunHalo = Color(hex: "#FFE7A3")
    static let moon = Color(hex: "#FFF6D8")

    static let dayGearTop = Color(hex: "#F5B83D")
    static let dayGearBottom = Color(hex: "#FFC94A")
    static let nightGearTop = Color(hex: "#DCE5F7")
    static let nightGearBottom = Color(hex: "#B9C9EA")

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

/// The sun/moon gear. Proportions are fractions of the side, so 44 pt gives an outer
/// radius of 22 and a hole of radius 11.
struct CelestialGear: View {
    var isNight: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Seconds for one idle turn by day.
    private static let turnDuration: Double = 24
    private static let degreesPerSecond = 360 / turnDuration

    /// Idle angle reached when the gear last stopped.
    @State private var restAngle: Double = 0
    /// When the current daytime spin started.
    @State private var spinStart = Date()
    /// Whether the idle spin is running (lags `isNight` by one update so it stops smoothly).
    @State private var spinning: Bool
    /// Mode changes so far; each one advances the gear by one tooth.
    @State private var modeSteps = 0

    init(isNight: Bool) {
        self.isNight = isNight
        _spinning = State(initialValue: !isNight)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            let now = timeline.date
            GeometryReader { proxy in
                let side = min(proxy.size.width, proxy.size.height)
                ZStack {
                    gear(side: side, idle: idleAngle(at: now))
                    star(side: side, time: now.timeIntervalSinceReferenceDate)
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .onChange(of: isNight) { _, night in
            let now = Date()
            if night {
                restAngle = idleAngle(at: now)
                spinning = false
            } else {
                spinStart = now
                spinning = true
            }
            withAnimation(.spring(duration: 0.7, bounce: 0.3)) {
                modeSteps += 1
            }
        }
        .accessibilityHidden(true)
    }

    private var fade: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .easeInOut(duration: 0.6)
    }

    private func idleAngle(at date: Date) -> Double {
        guard !reduceMotion else { return 0 }
        guard spinning else { return restAngle }
        return restAngle + date.timeIntervalSince(spinStart) * Self.degreesPerSecond
    }

    private func gear(side: CGFloat, idle: Double) -> some View {
        let ring = FillStyle(eoFill: true)
        let discSide = side * 0.38
        return ZStack {
            GearShape()
                .fill(LinearGradient(colors: [Celestial.dayGearTop, Celestial.dayGearBottom],
                                     startPoint: .topLeading, endPoint: .bottomTrailing), style: ring)
                .shadow(color: Celestial.sunCore.opacity(0.45), radius: side * 0.06)
                .opacity(isNight ? 0 : 1)
            GearShape()
                .fill(LinearGradient(colors: [Celestial.nightGearTop, Celestial.nightGearBottom],
                                     startPoint: .topLeading, endPoint: .bottomTrailing), style: ring)
                .shadow(color: Celestial.nightGearTop.opacity(0.45), radius: side * 0.06)
                .opacity(isNight ? 1 : 0)

            CelestialDisc(isNight: isNight, fade: fade)
                .frame(width: discSide, height: discSide)
        }
        .animation(fade, value: isNight)
        .rotationEffect(.degrees(idle))
        .rotationEffect(.degrees(reduceMotion ? 0 : Double(modeSteps) * 45))
    }

    /// A small four-point star inside the ring, beside the crescent, only at night (matches the owner's sketch).
    private func star(side: CGFloat, time: TimeInterval) -> some View {
        let wave = reduceMotion ? 1 : 0.5 + 0.5 * sin(time * 1.8)
        return TwinkleStar()
            .fill(Celestial.moon)
            .frame(width: side * 0.14, height: side * 0.14)
            .scaleEffect(reduceMotion ? 1 : 0.7 + 0.3 * wave)
            .opacity(isNight ? 0.4 + 0.6 * wave : 0)
            .animation(fade, value: isNight)
            .position(x: side * 0.60, y: side * 0.45)
    }
}

/// The disc in the gear's hole: a sun by day; by night a moon with a shadow slid across it.
private struct CelestialDisc: View {
    var isNight: Bool
    var fade: Animation

    var body: some View {
        GeometryReader { proxy in
            let d = min(proxy.size.width, proxy.size.height)
            // Shadow comes from the upper right: well clear by day, ~45% across by night.
            let reach = isNight ? 0.45 : 1.25
            ZStack {
                // Sun: halo with a warm core.
                ZStack {
                    Circle().fill(Celestial.sunHalo)
                    Circle()
                        .fill(RadialGradient(colors: [Celestial.sunHalo, Celestial.sunCore],
                                             center: UnitPoint(x: 0.4, y: 0.38),
                                             startRadius: 0, endRadius: d * 0.4))
                        .padding(d * 0.14)
                }
                .opacity(isNight ? 0 : 1)

                Circle()
                    .fill(Celestial.moon)
                    .opacity(isNight ? 1 : 0)

                Circle()
                    .fill(Color.black)
                    .offset(x: d * reach * 0.87, y: -d * reach * 0.5)
                    .blendMode(.destinationOut)
                    .animation(fade, value: isNight)
            }
            .animation(fade, value: isNight)
            .compositingGroup()
            .frame(width: d, height: d)
        }
    }
}

/// The shared gear silhouette: eight rounded teeth around a ring. Fill it with
/// `FillStyle(eoFill: true)` so the centre stays a hole.
struct GearShape: Shape {
    var teeth = 8
    /// Fractions of the outer radius.
    var rootRadius: CGFloat = 0.74
    var holeRadius: CGFloat = 0.5

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) / 2
        let root = outer * rootRadius
        let step = 2 * Double.pi / Double(teeth)
        let tipHalf = step * 0.2
        let baseHalf = step * 0.3

        func point(_ radius: CGFloat, _ angle: Double) -> CGPoint {
            CGPoint(x: center.x + radius * CGFloat(cos(angle)),
                    y: center.y + radius * CGFloat(sin(angle)))
        }

        // Corners in order with the rounding radius for each; teeth start at the top.
        var corners: [(point: CGPoint, rounding: CGFloat)] = []
        for index in 0..<teeth {
            let mid = -Double.pi / 2 + Double(index) * step
            corners.append((point(root, mid - baseHalf), outer * 0.06))
            corners.append((point(outer, mid - tipHalf), outer * 0.1))
            corners.append((point(outer, mid + tipHalf), outer * 0.1))
            corners.append((point(root, mid + baseHalf), outer * 0.06))
        }

        var path = Path()
        let count = corners.count
        let first = corners[0].point
        let last = corners[count - 1].point
        path.move(to: CGPoint(x: (first.x + last.x) / 2, y: (first.y + last.y) / 2))
        for index in 0..<count {
            let corner = corners[index]
            let next = corners[(index + 1) % count].point
            path.addArc(tangent1End: corner.point, tangent2End: next, radius: corner.rounding)
        }
        path.closeSubpath()

        let hole = outer * holeRadius
        path.addEllipse(in: CGRect(x: center.x - hole, y: center.y - hole, width: hole * 2, height: hole * 2))
        return path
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

#Preview("Sun and moon gear") {
    @Previewable @State var isNight = false
    VStack(spacing: 24) {
        CelestialButton(appearance: isNight ? .night : .day, size: 44) {}
            .padding(24)
            .background(isNight ? Color(hex: "#0F2350") : Color(hex: "#CFE3F7"), in: .rect(cornerRadius: 20))
        Toggle("Night", isOn: $isNight).padding(.horizontal, 60)
    }
}
