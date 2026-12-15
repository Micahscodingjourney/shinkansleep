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

    /// Posts a notification right away. `identifier` lets a newer message replace an
    /// older one for the same plan instead of stacking up.
    nonisolated static func post(title: String, body: String, identifier: String = UUID().uuidString) async {
        // No banners on top of App Store screenshots.
        guard !ScreenshotMode.isActive else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = Category.alarmChange
        content.interruptionLevel = .active
        content.threadIdentifier = "shinkansleep.alarm-changes"
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}
