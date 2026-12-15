//
//  NotificationService.swift
//  Shinkansleep — Services
//
//  Quiet local notifications that explain alarm changes ("Your Hayabusa is 25 min
//  late — sleep 20 more min 😴"). All UserNotifications calls take Sendable inputs only.
//

import Foundation
import UserNotifications

enum NotificationService {
    enum Category {
        static let alarmChange = "ALARM_CHANGE"
    }

    /// Asks for alert + sound permission. Returns whether alerts are allowed.
    @discardableResult
    nonisolated static func requestAuthorization() async -> Bool {
        do {
            return try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            return false
        }
    }

    nonisolated static func isAuthorized() async -> Bool {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        case .denied, .notDetermined: return false
        @unknown default: return false
        }
    }

    /// Focus filter criteria (see `SleepFocusFilter`): with "quiet non-essential notifications"
    /// on, only notifications tagged `essential` break through Sleep Focus.
    enum Criteria {
        static let essential = "essential"
        static let routine = "routine"
    }

    /// Posts a notification right away. `identifier` lets a newer message replace an
    /// older one for the same plan instead of stacking up. Non-essential notifications are
    /// delivered quietly (passive) while the Sleep Focus filter asks for quiet.
    nonisolated static func post(title: String, body: String, identifier: String = UUID().uuidString,
                                 essential: Bool = true) async {
        // No banners on top of App Store screenshots.
        guard !ScreenshotMode.isActive else { return }
        let content = makeContent(title: title, body: body, essential: essential)
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }

    /// Schedules a notification for `date` (replacing any pending one with `identifier`).
    /// Dates in the past are ignored.
    nonisolated static func schedule(title: String, body: String, at date: Date, identifier: String,
                                     essential: Bool = false, now: Date = Date()) async {
        guard !ScreenshotMode.isActive, date > now else { return }
        let content = makeContent(title: title, body: body, essential: essential)
        let interval = max(1, date.timeIntervalSince(now))
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        try? await UNUserNotificationCenter.current().add(request)
    }

    nonisolated static func cancel(identifiers: [String]) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    private nonisolated static func makeContent(title: String, body: String, essential: Bool) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = Category.alarmChange
        content.threadIdentifier = "shinkansleep.alarm-changes"
        content.filterCriteria = essential ? Criteria.essential : Criteria.routine
        let quiet = !essential && SharedSnapshotStore.sleepFocus.quietNotifications
        content.interruptionLevel = quiet ? .passive : .active
        if quiet { content.sound = nil }
        return content
    }
}
