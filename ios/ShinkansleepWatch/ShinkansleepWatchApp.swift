//
//  ShinkansleepWatchApp.swift
//  ShinkansleepWatch
//
//  The Apple Watch companion: a glanceable next alarm, the line status, the morning journey,
//  an "I'm up" button and the opt-in "Wake on my wrist" smart alarm. Everything comes from
//  the iPhone over WatchConnectivity; the watch never decides or moves the alarm time.
//

import SwiftUI
import WatchKit

@main
struct ShinkansleepWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            WatchRootView()
        }
    }
}

@MainActor
final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        WatchConnectivityClient.shared.activate()
    }

    func applicationDidBecomeActive() {
        WatchConnectivityClient.shared.activate()
        // watchOS only lets an app in front schedule its smart-alarm session.
        SmartAlarmController.shared.armIfPossible()
    }

    /// watchOS relaunched us for the scheduled smart-alarm session.
    func handle(_ extendedRuntimeSession: WKExtendedRuntimeSession) {
        WatchConnectivityClient.shared.activate()
        SmartAlarmController.shared.adopt(extendedRuntimeSession)
    }
}
