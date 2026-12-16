//
//  HomeBackdrop.swift
//  Shinkansleep — Features/Home
//
//  Everything behind Home, in one place:
//  - the Fuji + konbini scene with its drawn weather (`SceneBackground` + `WeatherEffects`),
//  - a Metal shader tied to the same live weather (rain on the glass, heat shimmer), applied to
//    the scene rather than drawing a second rain or heat layer,
//  - a short speed-lines streak while a train passes,
//  - gentle device-tilt parallax,
//  - the sunrise over Fuji during the last 10 minutes before the next alarm.
//  Every effect switches itself off under Reduce Motion (see Animations/).
//

import SwiftUI

struct HomeBackdrop: View {
    var appearance: SceneAppearance
    var weather: WeatherEffect
    /// The next alarm's fire date, if any.
    var nextAlarm: Date?
    var now: Date
    /// 0 when no train is passing.
    var speedLines: Double
    var speedDirection: TrainDirection

    /// Sunrise window before the alarm.
    static let sunriseWindow: TimeInterval = 10 * 60

    /// True while the sunrise replaces the scene.
    static func showsSunrise(nextAlarm: Date?, now: Date) -> Bool {
        guard let nextAlarm else { return false }
        let remaining = nextAlarm.timeIntervalSince(now)
        return remaining > 0 && remaining <= sunriseWindow
    }

    var body: some View {
        ZStack {
            SceneBackground(appearance: appearance, showsMoon: false, weather: weather)
                .modifier(WeatherShader(effect: weather))
                .speedLines(intensity: speedLines, direction: speedDirection)
                // Slightly oversized so the tilt never shows an edge.
                .scaleEffect(1.06)
                .parallax(depth: -6)

            if let nextAlarm, Self.showsSunrise(nextAlarm: nextAlarm, now: now) {
                LiveSunriseScene(alarm: nextAlarm, window: Self.sunriseWindow)
                    .scaleEffect(1.04)
                    .parallax(depth: -4)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 1.2), value: Self.showsSunrise(nextAlarm: nextAlarm, now: now))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Rain → raindrops refracting the scene; heat → shimmering air. Snow and clear: nothing
/// extra (the drawn weather already covers them).
private struct WeatherShader: ViewModifier {
    var effect: WeatherEffect

    func body(content: Content) -> some View {
        switch effect {
        case .rain: content.rainOnGlass(intensity: 0.55)
        case .heat: content.heatShimmer(intensity: 0.7)
        case .snow, .clear: content
        }
    }
}
