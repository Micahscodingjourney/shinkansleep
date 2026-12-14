//
//  WeatherEffects.swift
//  Shinkansleep — Features/Shared
//
//  Weather drawn over the Fuji + konbini scene, following Tokyo's live weather:
//    • Rain: grey clouds, slanted rain and little splashes on the pavement.
//    • Snow: drifting flakes, snow on the konbini roof, lamp and pavement.
//    • Sweltering: a hot haze, heat waves rising, potted plants wilting and going
//      brown (with a bead of sweat), and a tumbleweed bouncing past, Western-comedy style.
//  Canvas only, in the same 390 × 812 top-anchored reference space as SceneBackground.
//  With Reduce Motion on, everything is drawn as a still frame.
//

import SwiftUI

// MARK: - Views

/// The tint that goes over the sky, under Fuji and the konbini.
struct WeatherSkyWash: View {
    var effect: WeatherEffect
    var isNight: Bool

    var body: some View {
        Canvas { context, size in
            WeatherArt.drawWash(in: &context, size: size, effect: effect, isNight: isNight)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The moving weather, drawn over the scenery (but still behind Home's cards).
struct WeatherOverlay: View {
    var effect: WeatherEffect
    var isNight: Bool
    /// False for the plain background: no roof, plants or pavement to decorate.
    var showsScenery: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion || effect == .clear)) { timeline in
            Canvas { context, size in
                // A fixed moment for Reduce Motion that has the tumbleweed in view.
                let time = reduceMotion ? 2.6 : timeline.date.timeIntervalSinceReferenceDate
                WeatherArt.draw(in: &context, size: size, effect: effect, isNight: isNight,
                                showsScenery: showsScenery, time: time)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Drawing

enum WeatherArt {
    static func draw(in context: inout GraphicsContext, size: CGSize, effect: WeatherEffect,
                     isNight: Bool, showsScenery: Bool, time: TimeInterval) {
        let m = SceneMetrics(size: size)
        switch effect {
        case .clear:
            break
        case .rain:
            drawRainClouds(in: &context, metrics: m, isNight: isNight, time: time)
            drawRain(in: &context, size: size, metrics: m, isNight: isNight, time: time)
            if showsScenery { drawSplashes(in: &context, metrics: m, isNight: isNight, time: time) }
        case .snow:
            if showsScenery { drawSnowCover(in: &context, metrics: m) }
            drawSnow(in: &context, size: size, metrics: m, isNight: isNight, time: time)
        case .heat:
            drawHeatWaves(in: &context, size: size, metrics: m, isNight: isNight, time: time)
            if showsScenery {
                drawWiltingPlants(in: &context, metrics: m, time: time)
                drawTumbleweed(in: &context, metrics: m, time: time)
            }
        }
    }

    // MARK: Wash

    static func drawWash(in context: inout GraphicsContext, size: CGSize, effect: WeatherEffect, isNight: Bool) {
        let m = SceneMetrics(size: size)
        let full = Path(CGRect(origin: .zero, size: size))
        let stops: [Gradient.Stop]
        switch effect {
        case .clear:
            return
        case .rain:
            stops = isNight
                ? [.init(color: Color(hex: "#0A1630").opacity(0.45), location: 0),
                   .init(color: Color(hex: "#0A1630").opacity(0.25), location: 1)]
                : [.init(color: Color(hex: "#8E9DB3").opacity(0.6), location: 0),
                   .init(color: Color(hex: "#B7C1CF").opacity(0.35), location: 0.3),
                   .init(color: Color(hex: "#B7C1CF").opacity(0), location: 0.42)]
        case .snow:
            stops = isNight
                ? [.init(color: Color(hex: "#9FB2D1").opacity(0.22), location: 0),
                   .init(color: Color(hex: "#9FB2D1").opacity(0.1), location: 1)]
                : [.init(color: Color(hex: "#D3DBE6").opacity(0.75), location: 0),
                   .init(color: Color(hex: "#E6EBF1").opacity(0.4), location: 0.3),
                   .init(color: Color(hex: "#E6EBF1").opacity(0), location: 0.42)]
        case .heat:
            stops = isNight
                ? [.init(color: Color(hex: "#FF8A4C").opacity(0.12), location: 0),
                   .init(color: Color(hex: "#FF8A4C").opacity(0.2), location: 0.33),
                   .init(color: Color(hex: "#FF8A4C").opacity(0.06), location: 1)]
                : [.init(color: Color(hex: "#FFB066").opacity(0.55), location: 0),
                   .init(color: Color(hex: "#FFD8A0").opacity(0.4), location: 0.3),
                   .init(color: Color(hex: "#FFE7C2").opacity(0.15), location: 0.5),
                   .init(color: Color(hex: "#FFE7C2").opacity(0), location: 0.7)]
        }
        context.fill(full, with: .linearGradient(Gradient(stops: stops),
                                                 startPoint: m.p(0, 0), endPoint: m.p(0, 812)))
    }

    // MARK: Rain

    static func drawRainClouds(in context: inout GraphicsContext, metrics m: SceneMetrics,
                               isNight: Bool, time: TimeInterval) {
        let clouds: [(start: Double, y: CGFloat, width: CGFloat, speed: Double)] = [
            (20, 46, 120, 4.0), (230, 80, 100, 3.0), (380, 30, 90, 5.0),
        ]
        let span: Double = 390 + 240
        let color = Color(hex: isNight ? "#3A4A6B" : "#9AA6B8")
        context.drawLayer { layer in
            layer.opacity = isNight ? 0.7 : 0.75
            for cloud in clouds {
                let x = CGFloat((cloud.start + time * cloud.speed).truncatingRemainder(dividingBy: span)) - 120
                layer.fill(puffyCloud(metrics: m, x: x, y: cloud.y, width: cloud.width), with: .color(color))
            }
        }
    }

    static func drawRain(in context: inout GraphicsContext, size: CGSize, metrics m: SceneMetrics,
                         isNight: Bool, time: TimeInterval) {
        let slant: CGFloat = 0.2 // sideways per unit of fall: a light breeze from the right
        let count = 120
        for i in 0..<count {
            let depth = rnd(i, 1)
            let length = CGFloat(11 + 12 * depth) * m.scale
            let speed = (520 + 420 * depth) * Double(m.scale)
            let height = Double(size.height + length)
            let y = CGFloat((rnd(i, 2) * height + time * speed).truncatingRemainder(dividingBy: height)) - length
            let x = CGFloat(rnd(i, 3)) * (size.width + slant * size.height) - slant * y
            var drop = Path()
            drop.move(to: CGPoint(x: x, y: y))
            drop.addLine(to: CGPoint(x: x - slant * length, y: y + length))
            let opacity = isNight ? 0.2 + 0.3 * depth : 0.3 + 0.35 * depth
            context.stroke(drop,
                           with: .color((isNight ? Color.white : Color(hex: "#5F7FAE")).opacity(opacity)),
                           style: StrokeStyle(lineWidth: CGFloat(0.8 + 0.9 * depth) * m.scale, lineCap: .round))
        }
    }

    /// Rings that pop up and fade on the pavement in front of the konbini.
    static func drawSplashes(in context: inout GraphicsContext, metrics m: SceneMetrics,
                             isNight: Bool, time: TimeInterval) {
        for i in 0..<16 {
            let period = 0.55 + 0.5 * rnd(i, 10)
            let k = fraction(time / period + rnd(i, 11))
            let cycle = floor(time / period + rnd(i, 11))
            // A new spot each time it splashes.
            let x = CGFloat(rnd(i &+ Int(cycle) &* 31, 12)) * 400 - 5
            let y = 267 + CGFloat(rnd(i, 13)) * 7
            let radius = 1 + CGFloat(k) * 6
            let ring = Path(ellipseIn: m.r(x - radius, y - radius * 0.35, radius * 2, radius * 0.7))
            let color = isNight ? Color.white : Color(hex: "#5F7FAE")
            context.stroke(ring, with: .color(color.opacity(0.55 * (1 - k))), lineWidth: m.v(0.8))
        }
    }

    // MARK: Snow

    static func drawSnow(in context: inout GraphicsContext, size: CGSize, metrics m: SceneMetrics,
                         isNight: Bool, time: TimeInterval) {
        let count = 80
        for i in 0..<count {
            let depth = rnd(i, 1)
            let radius = CGFloat(1.2 + 2.6 * depth) * m.scale
            let speed = (16 + 36 * depth) * Double(m.scale)
            let height = Double(size.height + radius * 2 + 20)
            let y = CGFloat((rnd(i, 2) * height + time * speed).truncatingRemainder(dividingBy: height)) - radius - 10
            let sway = CGFloat(sin(time * (0.5 + 0.8 * rnd(i, 3)) + rnd(i, 4) * 2 * .pi) * (5 + 10 * depth)) * m.scale
            let x = CGFloat(rnd(i, 5)) * size.width + sway
            let flake = Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
            context.fill(flake, with: .color(.white.opacity(0.6 + 0.4 * depth)))
            if !isNight {
                // An outline so flakes still show against the cream lower half.
                context.stroke(flake, with: .color(Color(hex: "#A9BCD8").opacity(0.7)), lineWidth: 0.6 * m.scale)
            }
        }
    }

    /// Snow piled on the konbini roof, the lamp and the pavement.
    static func drawSnowCover(in context: inout GraphicsContext, metrics m: SceneMetrics) {
        var roof = Path(roundedRect: m.r(10, 181, 158, 7), cornerRadius: m.v(3.5))
        roof.addEllipse(in: m.r(24, 178, 26, 8))
        roof.addEllipse(in: m.r(70, 177, 34, 9))
        roof.addEllipse(in: m.r(126, 178, 28, 8))
        roof.addRoundedRect(in: m.r(166, 206, 23, 5), cornerSize: CGSize(width: m.v(2.5), height: m.v(2.5)))
        roof.addRoundedRect(in: m.r(-10, 263, 420, 5), cornerSize: CGSize(width: m.v(2), height: m.v(2)))
        context.drawLayer { layer in
            layer.addFilter(.shadow(color: Color(hex: "#7F9CC9").opacity(0.35), radius: m.v(1.5), y: m.v(1)))
            layer.fill(roof, with: .color(.white))
        }
    }

    // MARK: Heat

    /// Wavy lines that rise off the pavement and fade, like heat haze.
    static func drawHeatWaves(in context: inout GraphicsContext, size: CGSize, metrics m: SceneMetrics,
                              isNight: Bool, time: TimeInterval) {
        let color = Color(hex: isNight ? "#FFB27A" : "#F0A050")
        for i in 0..<6 {
            let k = fraction(time * 0.22 + Double(i) / 6)
            let baseY = 262 - CGFloat(k) * 90
            let opacity = sin(k * .pi) * (isNight ? 0.25 : 0.45)
            var wave = Path()
            let startX: CGFloat = CGFloat(rnd(i, 20)) * 120 - 20
            let width: CGFloat = 150 + CGFloat(rnd(i, 21)) * 120
            var first = true
            for step in stride(from: CGFloat(0), through: width, by: 4) {
                let x = startX + step
                let y = baseY + CGFloat(sin(Double(x) * 0.09 + time * 3 + Double(i))) * 2.2
                if first { wave.move(to: m.p(x, y)); first = false } else { wave.addLine(to: m.p(x, y)) }
            }
            context.stroke(wave, with: .color(color.opacity(opacity)),
                           style: StrokeStyle(lineWidth: m.v(1.4), lineCap: .round, lineJoin: .round))
        }
    }

    /// Two potted plants by the lamp post, drooping and going brown in the heat, then
    /// perking up a little, over and over. Each has a bead of sweat and a wisp of steam.
    static func drawWiltingPlants(in context: inout GraphicsContext, metrics m: SceneMetrics, time: TimeInterval) {
        let pots: [(x: CGFloat, phase: Double, lean: CGFloat)] = [(198, 0, 1), (224, 1.7, -1)]
        for pot in pots {
            // 0 = perky and green, 1 = flopped over and crispy.
            let wilt = 0.55 + 0.45 * sin(time * 0.9 + pot.phase)
            let top: CGFloat = 253
            let leafColor = mix("#5FA857", "#C98F3A", wilt)

            // Stem bending over towards one side.
            let tip = CGPoint(x: pot.x + pot.lean * CGFloat(4 + 13 * wilt), y: top - CGFloat(24 - 15 * wilt))
            var stem = Path()
            stem.move(to: m.p(pot.x, top))
            stem.addQuadCurve(to: m.p(tip.x, tip.y), control: m.p(pot.x, top - 22))
            context.stroke(stem, with: .color(mix("#3F7F3A", "#9A6A2C", wilt)),
                           style: StrokeStyle(lineWidth: m.v(2), lineCap: .round))

            // Leaves along the stem, hanging lower the more it wilts.
            let leaves: [(t: CGFloat, side: CGFloat)] = [(0.35, -1), (0.6, 1), (1, pot.lean)]
            for leaf in leaves {
                let p = quadPoint(CGPoint(x: pot.x, y: top), CGPoint(x: pot.x, y: top - 22), tip, leaf.t)
                // Leaves point out sideways, then swing down as the plant wilts.
                let sag = 20 + 75 * wilt
                let droop = Angle.degrees(leaf.side > 0 ? sag : 180 - sag)
                var c = context
                c.translateBy(x: m.p(p.x, p.y).x, y: m.p(p.x, p.y).y)
                c.rotate(by: droop)
                c.fill(Path(ellipseIn: CGRect(x: 0, y: -m.v(2.5), width: m.v(10), height: m.v(5))),
                       with: .color(leafColor))
            }

            // Bead of sweat falling off the tip.
            let k = fraction(time * 0.7 + pot.phase)
            let drop = Path(ellipseIn: m.r(tip.x - 1.2, tip.y + 2 + CGFloat(k) * 14, 2.4, 3.2))
            context.fill(drop, with: .color(Color(hex: "#7DB7F0").opacity(0.9 * (1 - k))))

            // Steam wisp rising from the soil.
            let s = fraction(time * 0.5 + pot.phase * 0.3)
            var wisp = Path()
            let baseY = top - 4 - CGFloat(s) * 26
            wisp.move(to: m.p(pot.x - 6, baseY + 8))
            wisp.addCurve(to: m.p(pot.x - 6, baseY - 8), control1: m.p(pot.x - 10, baseY + 3), control2: m.p(pot.x - 2, baseY - 3))
            context.stroke(wisp, with: .color(.white.opacity(0.7 * sin(s * .pi))),
                           style: StrokeStyle(lineWidth: m.v(1.4), lineCap: .round))

            // Terracotta pot.
            var body = Path()
            body.move(to: m.p(pot.x - 8, top + 1))
            body.addLine(to: m.p(pot.x + 8, top + 1))
            body.addLine(to: m.p(pot.x + 6, 266))
            body.addLine(to: m.p(pot.x - 6, 266))
            body.closeSubpath()
            context.fill(body, with: .color(Color(hex: "#C8734A")))
            context.fill(Path(roundedRect: m.r(pot.x - 9.5, top - 2, 19, 4), cornerRadius: m.v(1.5)),
                         with: .color(Color(hex: "#B5633D")))
        }
    }

    /// A tumbleweed bouncing across the pavement left to right every 12 s, with dust puffs.
    static func drawTumbleweed(in context: inout GraphicsContext, metrics m: SceneMetrics, time: TimeInterval) {
        let cycle = 12.0
        let rollTime = 6.5
        let t = time.truncatingRemainder(dividingBy: cycle)
        guard t < rollTime else { return }
        let k = t / rollTime
        let radius: CGFloat = 11
        let x = -30 + CGFloat(k) * 460
        let hop = abs(sin(k * .pi * 5)) * (1 - 0.4 * k)
        let groundY: CGFloat = 266
        let y = groundY - radius - CGFloat(hop) * 18

        // Shadow on the pavement, smaller while in the air.
        let shadowWidth = radius * 2 * (1 - 0.4 * CGFloat(hop))
        context.fill(Path(ellipseIn: m.r(x - shadowWidth / 2, groundY + 1, shadowWidth, 3)),
                     with: .color(Color(hex: "#8A6A3A").opacity(0.25)))

        // Dust kicked up each time it lands.
        if hop < 0.25 {
            let puff = 1 - CGFloat(hop) / 0.25
            for j in 1...3 {
                let jx = x - CGFloat(j) * 7
                let r = CGFloat(2 + j) * puff
                context.fill(Path(ellipseIn: m.r(jx - r, groundY - r * 1.2, r * 2, r * 2)),
                             with: .color(Color(hex: "#D9C29A").opacity(0.5 * Double(puff) / Double(j))))
            }
        }

        // The tumbleweed itself: a scribbly ball of twigs, rolling as it goes.
        var c = context
        let center = m.p(x, y)
        c.translateBy(x: center.x, y: center.y)
        c.rotate(by: .radians(Double(x / radius)))
        let r = m.v(radius)
        var twigs = Path()
        twigs.addEllipse(in: CGRect(x: -r, y: -r, width: r * 2, height: r * 2))
        twigs.addEllipse(in: CGRect(x: -r * 0.9, y: -r * 0.55, width: r * 1.8, height: r * 1.1))
        twigs.addEllipse(in: CGRect(x: -r * 0.5, y: -r * 0.95, width: r * 1.0, height: r * 1.9))
        for i in 0..<9 {
            let a = CGFloat(rnd(i, 30) * 2 * .pi)
            let b = a + 1.2 + CGFloat(rnd(i, 31) * 1.8)
            let ra = r * CGFloat(0.3 + 0.7 * rnd(i, 32))
            let rb = r * CGFloat(0.3 + 0.7 * rnd(i, 33))
            twigs.move(to: CGPoint(x: cos(a) * ra, y: sin(a) * ra))
            twigs.addQuadCurve(to: CGPoint(x: cos(b) * rb, y: sin(b) * rb),
                               control: CGPoint(x: cos((a + b) / 2) * r * 1.15, y: sin((a + b) / 2) * r * 1.15))
        }
        c.stroke(twigs, with: .color(Color(hex: "#A07A44")), style: StrokeStyle(lineWidth: m.v(1.2), lineCap: .round))
        var spikes = Path()
        for i in 0..<10 {
            let a = CGFloat(Double(i) / 10 * 2 * .pi + rnd(i, 34) * 0.4)
            spikes.move(to: CGPoint(x: cos(a) * r * 0.9, y: sin(a) * r * 0.9))
            spikes.addLine(to: CGPoint(x: cos(a) * r * 1.2, y: sin(a) * r * 1.2))
        }
        c.stroke(spikes, with: .color(Color(hex: "#7E5C2E")), style: StrokeStyle(lineWidth: m.v(1), lineCap: .round))
    }

    // MARK: Helpers

    static func puffyCloud(metrics m: SceneMetrics, x: CGFloat, y: CGFloat, width w: CGFloat) -> Path {
        var path = Path()
        path.addRoundedRect(in: m.r(x, y, w, w * 0.24), cornerSize: CGSize(width: m.v(w * 0.12), height: m.v(w * 0.12)))
        path.addEllipse(in: m.r(x + w * 0.1, y - w * 0.12, w * 0.32, w * 0.3))
        path.addEllipse(in: m.r(x + w * 0.34, y - w * 0.22, w * 0.36, w * 0.4))
        path.addEllipse(in: m.r(x + w * 0.6, y - w * 0.1, w * 0.28, w * 0.28))
        return path
    }

    static func quadPoint(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        let u = 1 - t
        return CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x,
                       y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
    }

    static func fraction(_ value: Double) -> Double {
        value - floor(value)
    }

    /// Blend two hex colours, `t` from 0 (first) to 1 (second).
    static func mix(_ from: String, _ to: String, _ t: Double) -> Color {
        func rgb(_ hex: String) -> (Double, Double, Double) {
            let value = UInt32(hex.dropFirst(), radix: 16) ?? 0
            return (Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
        }
        let a = rgb(from), b = rgb(to)
        let k = min(max(t, 0), 1)
        return Color(red: a.0 + (b.0 - a.0) * k, green: a.1 + (b.1 - a.1) * k, blue: a.2 + (b.2 - a.2) * k)
    }

    /// Stable pseudo-random number in [0, 1) for particle `i`, so the scene is the same every frame.
    static func rnd(_ i: Int, _ salt: Int) -> Double {
        var x = UInt64(truncatingIfNeeded: i &* 73_856_093 ^ salt &* 19_349_663) &+ 0x9E37_79B9_7F4A_7C15
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        x ^= x >> 31
        return Double(x >> 11) / Double(UInt64(1) << 53)
    }
}

// MARK: - Previews

#Preview("Rain · day") {
    SceneBackground(appearance: .day, weather: .rain).ignoresSafeArea()
}

#Preview("Snow · night") {
    SceneBackground(appearance: .night, weather: .snow).ignoresSafeArea()
}

#Preview("Sweltering · day") {
    SceneBackground(appearance: .day, weather: .heat).ignoresSafeArea()
}
