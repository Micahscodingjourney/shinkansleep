//
//  PlatformIntents.swift
//  Shinkansleep — Shared (app + widget extension)
//
//  Platform-owned App Intents behind the interactive widget buttons, the Live Activity and
//  the Control Center control. (The AI agent's conversational intents and the single
//  AppShortcutsProvider live in `Intelligence/AppIntents/`; these are different intents.)
//
//  RefreshStatusIntent and ToggleTomorrowAlarmIntent are `LiveActivityIntent`s: when an intent
//  is compiled into both the app and the widget extension, the system runs a LiveActivityIntent
//  in the *app's* process. That matters because only the app can reschedule AlarmKit alarms.
//  The extension build (`WIDGET_EXTENSION`) has a fallback body that only leaves a request in
//  the App Group, picked up on the app's next launch.
//

import AppIntents
import Foundation

/// Fetches fresh delay data and re-evaluates every alarm (through `WakePlanner`).
struct RefreshStatusIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Refresh train status"
    static var description: IntentDescription? {
        IntentDescription("Fetches the latest Shinkansen delay information and updates your alarm and widgets.")
    }

    init() {}

    func perform() async throws -> some IntentResult {
        #if WIDGET_EXTENSION
        SharedSnapshotStore.pendingRoute = "refresh"
        #else
        await PlatformIntentActions.refresh()
        #endif
        return .result()
    }
}

/// Turns the next alarm ("tomorrow") off for that one day, or back on.
///
/// Repeating plans skip only that occurrence: the following day is scheduled as usual.
/// One-off plans are switched off/on. The alarm *time* is never changed here; that stays
/// with `WakePlanner`.
struct ToggleTomorrowAlarmIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Toggle tomorrow's alarm"
    static var description: IntentDescription? {
        IntentDescription("Turns your next Shinkansleep alarm off for that day, or back on.")
    }

    init() {}

    func perform() async throws -> some IntentResult {
        #if WIDGET_EXTENSION
        SharedSnapshotStore.pendingRoute = "toggleTomorrow"
        #else
        await PlatformIntentActions.toggleTomorrow()
        #endif
        return .result()
    }
}

/// Opens the app on the line status (Control Center control, Action button).
struct OpenStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Open train status"
    static var description: IntentDescription? {
        IntentDescription("Opens Shinkansleep on your line status.")
    }
    static let openAppWhenRun: Bool = true

    init() {}

    func perform() async throws -> some IntentResult {
        SharedSnapshotStore.pendingRoute = "status"
        #if !WIDGET_EXTENSION
        await PlatformIntentActions.openStatus()
        #endif
        return .result()
    }
}
