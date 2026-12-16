//
//  ShinkansleepApp.swift
//  Shinkansleep — App
//
//  Shinkansen + sleep: an alarm that lets you sleep a little longer when your
//  Shinkansen is confirmed late. See docs/ARCHITECTURE.md.
//

import SwiftUI

@main
struct ShinkansleepApp: App {
    @UIApplicationDelegateAdaptor(ShinkansleepAppDelegate.self) private var appDelegate
    @State private var services = AppServices.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(services)
                .environment(IntelligenceCoordinator.shared)
                .environment(ExperienceStore.shared)
                // Re-renders every date when "Japan time" is switched.
                .environment(\.timeZone, services.settings.japanTimeMode ? JapanTimeMode.tokyo : JapanTimeMode.deviceTimeZone)
        }
        .backgroundTask(.appRefresh(BackgroundRefresh.taskIdentifier)) {
            await BackgroundRefresh.handleAppRefresh()
        }
    }
}
