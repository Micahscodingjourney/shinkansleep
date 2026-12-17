//
//  BackgroundRefresh.swift
//  Shinkansleep — Services
//
//  BGAppRefreshTask "com.shinkansleep.app.refresh", requested for T-90, T-45 and T-20
//  minutes before the next wake. Only one request per identifier can be pending, so we
//  always ask for the earliest upcoming slot and request the following one after each run.
//
//  The handler is attached in ShinkansleepApp with SwiftUI's
//  `.backgroundTask(.appRefresh(BackgroundRefresh.taskIdentifier))`.
//
//  Before each background refresh a warm-up request (25 s timeout) wakes the hosted backend,
//  so a Render cold start doesn't make the critical refresh fail.
//

import BackgroundTasks
import Foundation

enum BackgroundRefresh {
    static let taskIdentifier = "com.shinkansleep.app.refresh"

    /// Minutes before the wake time at which we want fresh data.
    static let leadMinutes: [Int] = [90, 45, 20]

    /// How long the warm-up request may wait for a sleeping server (Render's free plan spins
    /// instances down; a cold start takes 20-50 s, longer than the 10 s status fetch allows).
    static let warmUpTimeout: TimeInterval = 25

    /// Runs inside the SwiftUI app-refresh background task.
    @MainActor
    static func handleAppRefresh() async {
        let services = AppServices.shared
        // Wake the backend first so the critical status fetch doesn't time out on a cold
        // start. The result doesn't matter: if the server stays unreachable, the refresh
        // fails safe (normal alarm) and the bedtime line says so.
        if !services.settings.demoDelayEnabled {
            _ = await warmUp(baseURL: services.settings.backendURL)
        }
        await services.refresh.refresh(trigger: .background)
        // refresh(...) ends by calling scheduleNext via onRefreshFinished.
    }

    /// GET /healthz with a long timeout. True when the server answered healthy.
    static func warmUp(baseURL: URL, timeout: TimeInterval = warmUpTimeout) async -> Bool {
        var client = DelayAPIClient(baseURL: baseURL)
        client.timeout = timeout
        return await client.healthCheck()
    }

    /// Picks the earliest future slot (T-90/T-45/T-20) before `wake` and submits it.
    /// Cancels any pending request when there is nothing to wake for.
    @MainActor
    static func scheduleNext(before wake: Date?, now: Date = Date()) {
        let scheduler = BGTaskScheduler.shared
        guard let wake else {
            scheduler.cancel(taskRequestWithIdentifier: taskIdentifier)
            return
        }
        let slots = leadMinutes
            .map { wake.addingTimeInterval(-TimeInterval($0 * 60)) }
            .filter { $0 > now.addingTimeInterval(60) }
        guard let earliest = slots.min() else {
            // Inside the last 20 minutes: silent push / foreground refresh take over.
            scheduler.cancel(taskRequestWithIdentifier: taskIdentifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = earliest
        scheduler.cancel(taskRequestWithIdentifier: taskIdentifier)
        do {
            try scheduler.submit(request)
        } catch {
            // Simulator / Background App Refresh disabled: foreground + push still work.
        }
    }

    /// The wake time background refreshes should target: the earliest pending normal
    /// wake (data matters most before it), or the alarm itself if that already passed.
    @MainActor
    static func referenceWake(from scheduled: [ScheduledAlarm], now: Date = Date()) -> Date? {
        scheduled
            .filter { $0.fireDate > now }
            .map { $0.normalWakeAt > now ? $0.normalWakeAt : $0.fireDate }
            .min()
    }
}
