//
//  SceneBackground.swift
//  Shinkansleep — Features/Shared
//
//  The scenic Home background: a soft Mount Fuji with a generic, blue-striped
//  convenience store (konbini) in front of it, in a day and a night version.
//  Drawn with Canvas only (no image assets), scaled from a 390 × 812 reference
//  that is anchored to the top of the screen (like SVG "xMidYMin slice"). The
//  scenery fills roughly the top 280 pt; below it the sky colour simply continues.
//
//  The store is deliberately generic: no real brand name, logo or mark.
//

import SwiftUI

// MARK: - Mode

/// The user's background choice, persisted in `AppSettings`.
enum SceneMode: String, CaseIterable, Codable, Sendable {
    case auto, day, night, plain

    var label: String {
        switch self {
        case .auto: "Auto"
        case .day: "Day"
        case .night: "Night"
        case .plain: "Plain"
        }
    }

    /// What to actually draw at `date`. Auto is day from 6:00 to 17:59 local time, else night.
    func appearance(at date: Date, calendar: Calendar = .current) -> SceneAppearance {
        switch self {
        case .day: return .day
        case .night: return .night
        case .plain: return .plain
        case .auto:
            let hour = calendar.component(.hour, from: date)
            return (6..<18).contains(hour) ? .day : .night
        }
    }
}

/// A resolved background: what is on screen right now.
enum SceneAppearance: Equatable, Sendable {
    case day, night, plain

    var isNight: Bool { self == .night }
    var showsScenery: Bool { self != .plain }
}

extension EnvironmentValues {
    /// True while the night scene is behind the content, so text drawn straight on the
    /// background (headers, section titles) should be white. Cards stay white either way.
    @Entry var sceneIsNight: Bool = false
}

// MARK: - Background view

/// Full-screen background. Apply with `.background { SceneBackground(appearance:).ignoresSafeArea() }`.
struct SceneBackground: View {
    var appearance: SceneAppearance
    /// Draw the night sky's moon. Home turns it off because its Settings button is the moon.
    var showsMoon: Bool = true
    /// Rain, snow or heat drawn over the scene (see WeatherEffects.swift).
    var weather: WeatherEffect = .clear

    var body: some View {
        ZStack {
            switch appearance {
            case .day:
                SceneLayers(isNight: false, weather: weather)
                    .transition(.opacity)
            case .night:
                SceneLayers(isNight: true, showsMoon: showsMoon, weather: weather)
                    .transition(.opacity)
            case .plain:
                ZStack {
                    Theme.cream
                    WeatherSkyWash(effect: weather, isNight: false)
                }
                .transition(.opacity)
            }
            if weather != .clear {
                WeatherOverlay(effect: weather, isNight: appearance.isNight, showsScenery: appearance.showsScenery)
                    .id(weather)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.8), value: appearance)
        .animation(.easeInOut(duration: 0.8), value: weather)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Sky, then the moving bits (clouds or stars), the weather tint, then the scenery on top.
private struct SceneLayers: View {
    var isNight: Bool
    var showsMoon: Bool = true
    var weather: WeatherEffect = .clear
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Canvas { context, size in
                SceneArt.drawSky(in: &context, size: size, isNight: isNight, showsMoon: showsMoon)
            }
            TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: reduceMotion)) { timeline in
                Canvas { context, size in
                    let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                    if isNight {
                        SceneArt.drawStars(in: &context, size: size, time: time)
                    } else {
                        SceneArt.drawClouds(in: &context, size: size, time: time)
                    }
                }
            }
            WeatherSkyWash(effect: weather, isNight: isNight)
            Canvas { context, size in
                SceneArt.drawScenery(in: &context, size: size, isNight: isNight)
            }
        }
    }
}

// MARK: - Drawing

/// Maps reference coordinates (390 × 812, top-anchored, centred horizontally) to the view.
struct SceneMetrics {
    let scale: CGFloat
    let dx: CGFloat

    init(size: CGSize) {
        scale = max(size.width / 390, size.height / 812)
        dx = (size.width - 390 * scale) / 2
    }

    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: dx + x * scale, y: y * scale)
    }

    func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(x: dx + x * scale, y: y * scale, width: w * scale, height: h * scale)
    }

    func v(_ length: CGFloat) -> CGFloat { length * scale }
}

private enum SceneArt {
    // Palette
    static let daySkyTop = Color(hex: "#CFE3F7")
    static let nightSkyTop = Color(hex: "#0F2350")
    static let nightSkyMid = Color(hex: "#2A5CB0")
    static let nightSkyBottom = Color(hex: "#1F4FA0")
    static let warmLight = Color(hex: "#FFE9A8")

    // MARK: Sky

    static func drawSky(in context: inout GraphicsContext, size: CGSize, isNight: Bool, showsMoon: Bool) {
        let m = SceneMetrics(size: size)
        let full = Path(CGRect(origin: .zero, size: size))
        if isNight {
            let gradient = Gradient(stops: [
                .init(color: nightSkyTop, location: 0),
                .init(color: nightSkyMid, location: 0.33),
                .init(color: nightSkyBottom, location: 1),
            ])
            context.fill(full, with: .linearGradient(gradient, startPoint: m.p(0, 0), endPoint: m.p(0, 812)))
            if showsMoon {
                drawMoon(in: &context, metrics: m)
            }
        } else {
            let gradient = Gradient(stops: [
                .init(color: daySkyTop, location: 0),
                .init(color: Color(hex: "#E3ECF7"), location: 0.2),
                .init(color: Theme.cream, location: 0.34),
                .init(color: Theme.cream, location: 1),
            ])
            context.fill(full, with: .linearGradient(gradient, startPoint: m.p(0, 0), endPoint: m.p(0, 812)))
        }
    }

    static func drawMoon(in context: inout GraphicsContext, metrics m: SceneMetrics) {
        let disc = Path(ellipseIn: m.r(316, 52, 28, 28))
        let bite = Path(ellipseIn: m.r(324, 46, 26, 26))
        let crescent = disc.subtracting(bite)
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: m.v(8)))
            layer.opacity = 0.45
            layer.fill(crescent, with: .color(Color(hex: "#FFF3C9")))
        }
        context.fill(crescent, with: .color(Color(hex: "#FFF6DA")))
    }

    // MARK: Moving bits

    /// Two soft clouds drifting left to right very slowly, behind Fuji.
    static func drawClouds(in context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let m = SceneMetrics(size: size)
        let span: Double = 390 + 160
        let clouds: [(start: Double, y: CGFloat, width: CGFloat, speed: Double)] = [
            (40, 70, 70, 3.0),
            (300, 130, 54, 2.2),
        ]
        context.opacity = 0.75
        for cloud in clouds {
            let travelled = (cloud.start + time * cloud.speed).truncatingRemainder(dividingBy: span)
            let x = CGFloat(travelled) - 80
            drawCloud(in: &context, metrics: m, x: x, y: cloud.y, width: cloud.width)
        }
    }

    static func drawCloud(in context: inout GraphicsContext, metrics m: SceneMetrics,
                          x: CGFloat, y: CGFloat, width w: CGFloat) {
        var path = Path()
        path.addRoundedRect(in: m.r(x, y, w, w * 0.22), cornerSize: CGSize(width: m.v(w * 0.11), height: m.v(w * 0.11)))
        path.addEllipse(in: m.r(x + w * 0.15, y - w * 0.14, w * 0.36, w * 0.3))
        path.addEllipse(in: m.r(x + w * 0.42, y - w * 0.22, w * 0.34, w * 0.36))
        context.fill(path, with: .color(.white))
    }

    /// Fixed star field in the reference space: (x, y, radius, twinkle phase).
    static let stars: [(x: CGFloat, y: CGFloat, r: CGFloat, phase: Double)] = [
        (40, 120, 1.2, 0.0), (300, 90, 1.0, 1.3), (350, 200, 1.4, 2.1), (90, 60, 1.0, 0.7),
        (220, 160, 1.1, 2.9), (180, 40, 0.9, 1.8), (120, 150, 0.8, 4.0), (260, 30, 1.2, 3.3),
        (20, 30, 0.9, 5.1), (370, 130, 0.8, 0.4), (150, 95, 1.0, 2.5), (240, 75, 0.7, 4.6),
        (60, 190, 0.8, 3.7), (370, 40, 1.0, 1.0), (200, 110, 0.7, 5.6), (110, 20, 0.8, 0.9),
    ]

    static func drawStars(in context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let m = SceneMetrics(size: size)
        for star in stars {
            // Gentle twinkle between 0.3 and 0.75 opacity, each star on its own phase.
            let wave = 0.5 + 0.5 * sin(time * 1.1 + star.phase)
            let opacity = 0.3 + 0.45 * wave
            let rect = m.r(star.x - star.r, star.y - star.r, star.r * 2, star.r * 2)
            context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(opacity)))
        }
    }

    // MARK: Scenery

    static func drawScenery(in context: inout GraphicsContext, size: CGSize, isNight: Bool) {
        let m = SceneMetrics(size: size)
        context.drawLayer { layer in
            layer.opacity = isNight ? 0.85 : 0.7
            drawFuji(in: &layer, metrics: m, isNight: isNight)
        }
        context.drawLayer { layer in
            layer.opacity = isNight ? 0.95 : 0.85
            drawKonbini(in: &layer, metrics: m, isNight: isNight)
        }
    }

    static func drawFuji(in context: inout GraphicsContext, metrics m: SceneMetrics, isNight: Bool) {
        var mountain = Path()
        mountain.move(to: m.p(40, 262))
        mountain.addCurve(to: m.p(205, 150), control1: m.p(120, 250), control2: m.p(170, 200))
        mountain.addLine(to: m.p(224, 122))
        mountain.addQuadCurve(to: m.p(248, 122), control: m.p(236, 108))
        mountain.addLine(to: m.p(267, 150))
        mountain.addCurve(to: m.p(432, 262), control1: m.p(302, 200), control2: m.p(352, 250))
        mountain.addLine(to: m.p(432, 300))
        mountain.addLine(to: m.p(40, 300))
        mountain.closeSubpath()

        let body = isNight
            ? Gradient(colors: [Color(hex: "#2B4878"), Color(hex: "#3D5F99")])
            : Gradient(colors: [Color(hex: "#7F9CC9"), Color(hex: "#A9BFDF")])
        context.fill(mountain, with: .linearGradient(body, startPoint: m.p(0, 108), endPoint: m.p(0, 300)))

        var snow = Path()
        snow.move(to: m.p(205, 150))
        snow.addLine(to: m.p(224, 122))
        snow.addQuadCurve(to: m.p(248, 122), control: m.p(236, 108))
        snow.addLine(to: m.p(267, 150))
        snow.addLine(to: m.p(255, 160))
        snow.addLine(to: m.p(244, 148))
        snow.addLine(to: m.p(236, 162))
        snow.addLine(to: m.p(227, 149))
        snow.addLine(to: m.p(216, 162))
        snow.closeSubpath()
        if isNight {
            // Moonlit snow: a faint glow, then a cool off-white cap.
            context.drawLayer { layer in
                layer.addFilter(.blur(radius: m.v(4)))
                layer.opacity = 0.35
                layer.fill(snow, with: .color(.white))
            }
            context.fill(snow, with: .color(Color(hex: "#DCE6F6")))
        } else {
            context.fill(snow, with: .color(.white))
        }

        var foothills = Path()
        foothills.move(to: m.p(-20, 262))
        foothills.addCurve(to: m.p(220, 254), control1: m.p(80, 252), control2: m.p(160, 258))
        foothills.addCurve(to: m.p(420, 254), control1: m.p(300, 250), control2: m.p(340, 258))
        foothills.addLine(to: m.p(420, 300))
        foothills.addLine(to: m.p(-20, 300))
        foothills.closeSubpath()
        context.fill(foothills, with: .color(Color(hex: isNight ? "#24427A" : "#C4D3EA")))
    }

    static func drawKonbini(in context: inout GraphicsContext, metrics m: SceneMetrics, isNight: Bool) {
        let windows = [m.r(22, 218, 40, 44), m.r(69, 218, 40, 44), m.r(116, 218, 40, 44)]
        let lightStrips = [m.r(25, 222, 34, 6), m.r(72, 222, 34, 6), m.r(119, 222, 34, 6)]
        let fascia = m.r(14, 186, 150, 22)
        let lampHead = Path(roundedRect: m.r(168, 210, 19, 5), cornerRadius: m.v(2.5))

        // Building body
        context.fill(Path(roundedRect: m.r(14, 186, 150, 80), cornerRadius: m.v(3)),
                     with: .color(Color(hex: isNight ? "#2E4068" : "#EEF1F6")))

        // Warm glow spilling from the windows and the lit sign at night
        if isNight {
            context.drawLayer { layer in
                layer.addFilter(.blur(radius: m.v(10)))
                layer.opacity = 0.55
                for window in windows {
                    layer.fill(Path(window.insetBy(dx: -m.v(3), dy: -m.v(3))), with: .color(warmLight))
                }
                layer.fill(Path(fascia), with: .color(Color(hex: "#5A9BEF")))
                layer.fill(Path(ellipseIn: m.r(162, 206, 31, 14)), with: .color(warmLight))
            }
        }

        // Blue fascia with a white stripe and the generic sign text
        context.fill(Path(fascia), with: .color(Color(hex: isNight ? "#3B82DD" : "#2F6FC4")))
        context.fill(Path(m.r(14, 208, 150, 4)), with: .color(isNight ? Color(hex: "#F2F6FD") : .white))
        let sign = Text("コンビニ · 24h")
            .font(.system(size: m.v(11), weight: .heavy, design: .rounded))
            .kerning(m.v(1.5))
            .foregroundStyle(Color.white)
        context.draw(context.resolve(sign), at: m.p(89, 197), anchor: .center)

        // Windows
        let windowFill = Color(hex: isNight ? "#FFE9A8" : "#CFE0F3")
        let windowEdge = Color(hex: isNight ? "#C9A85E" : "#B8C6DA")
        let stripFill = Color(hex: isNight ? "#FFF8E6" : "#FFF6D8")
        for window in windows {
            context.fill(Path(window), with: .color(windowFill))
            context.stroke(Path(window), with: .color(windowEdge), lineWidth: m.v(1.5))
        }
        for strip in lightStrips {
            context.fill(Path(strip), with: .color(stripFill))
        }

        // Lamp post
        let postColor = Color(hex: isNight ? "#5B6B8A" : "#9AA6B8")
        context.fill(Path(m.r(176, 214, 3, 52)), with: .color(postColor))
        context.fill(lampHead, with: .color(isNight ? warmLight : postColor))

        // Pavement
        context.fill(Path(m.r(-10, 266, 420, 10)), with: .color(Color(hex: isNight ? "#2A3B61" : "#D8DDE6")))
    }
}

// MARK: - Previews

#Preview("Day") {
    SceneBackground(appearance: .day).ignoresSafeArea()
}

#Preview("Night") {
    SceneBackground(appearance: .night).ignoresSafeArea()
}
