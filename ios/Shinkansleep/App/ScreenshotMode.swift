//
//  ScreenshotMode.swift
//  Shinkansleep — App
//
//  A launch mode for the App Store screenshot UI tests (fastlane snapshot, see ios/fastlane).
//  The UI test launches the app with `-ShinkansleepScreenshots` plus a few options:
//
//    -scene day|night|plain|auto     Home background (default day)
//    -weather off|rain|snow|heat     Weather effect (default off; never "live", so shots are stable)
//    -onboarding                     Start on the intro instead of Home
//
//  In this mode the app keeps everything in its own UserDefaults suite that is wiped and
//  re-seeded on every launch (two sample trains, Demo delay on), and alarms are recorded
//  without calling AlarmKit, so no permission prompt covers the screen. Normal launches
//  never touch any of this.
//

import Foundation

enum ScreenshotMode {
    static let launchArgument = "-ShinkansleepScreenshots"
    static let suiteName = "com.shinkansleep.app.screenshots"

    nonisolated static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains(launchArgument)
    }

    /// The value after `-name` in the launch arguments, e.g. `-scene night` → "night".
    nonisolated static func option(_ name: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-\(name)"), args.indices.contains(index + 1) else { return nil }
        return args[index + 1]
    }

    nonisolated static func flag(_ name: String) -> Bool {
        ProcessInfo.processInfo.arguments.contains("-\(name)")
    }

    /// A fresh, seeded UserDefaults for this launch.
    @MainActor
    static func makeDefaults() -> UserDefaults {
        UserDefaults().removePersistentDomain(forName: suiteName)
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard

        let settings = AppSettings(defaults: defaults)
        settings.hasCompletedOnboarding = !flag("onboarding")
        settings.demoDelayEnabled = true
        settings.sceneMode = option("scene").flatMap(SceneMode.init(rawValue:)) ?? .day
        let weather = option("weather").flatMap(WeatherMode.init(rawValue:)) ?? .off
        settings.weatherMode = weather == .live ? .off : weather

        if !flag("onboarding") {
            let plans = PlanStore(defaults: defaults)
            for plan in samplePlans { plans.add(plan) }
        }
        return defaults
    }

    /// The trains shown in screenshots. Fixed ids so the UI tests can find them.
    static let samplePlans: [TrainPlan] = [
        TrainPlan(
            id: UUID(uuidString: "5A3E0F3C-0000-4000-8000-000000000001")!,
            label: "Commute to Tokyo",
            line: .tohoku,
            departureStation: "Sendai",
            departureTime: DateComponents(hour: 7, minute: 5),
            weekdays: TrainPlan.weekdaysMonToFri,
            normalWakeTime: DateComponents(hour: 6, minute: 0),
            prepMinutes: 45,
            maxExtraSleepMinutes: 30,
            isEnabled: true
        ),
        TrainPlan(
            id: UUID(uuidString: "5A3E0F3C-0000-4000-8000-000000000002")!,
            label: "Weekend in Kyoto",
            line: .tokaido,
            departureStation: "Shinagawa",
            departureTime: DateComponents(hour: 8, minute: 30),
            weekdays: [7],
            normalWakeTime: DateComponents(hour: 7, minute: 15),
            prepMinutes: 50,
            maxExtraSleepMinutes: 30,
            isEnabled: true
        ),
    ]
}
