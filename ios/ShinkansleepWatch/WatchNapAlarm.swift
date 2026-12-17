//
//  WatchNapAlarm.swift
//  ShinkansleepWatch
//
//  The wrist tap for a train nap: the phone sends a `NapWatchCue` (Core/NapPlanner.swift) with
//  when to tap, a minute before the phone's nap alarm. The watch keeps one local notification
//  for it (a notification on the watch is a haptic tap). A cue with no time cancels it.
//  The phone's AlarmKit alarm is the real alarm; this is only a gentle first nudge.
//

import Foundation
import UserNotifications

@MainActor
enum WatchNapAlarm {
    private static let requestID = "shinkansleep.nap.tap"
    private static var lastSentAt: Date?

    /// Applies a cue from the phone. Older cues (delivered out of order) are ignored.
    static func apply(_ data: Data) {
        guard let cue = NapWatchCue.decode(data) else { return }
        if let lastSentAt, cue.sentAt < lastSentAt { return }
        lastSentAt = cue.sentAt
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [requestID])
        guard let tapAt = cue.tapAt, tapAt.timeIntervalSinceNow > 1 else { return }
        let destination = cue.destinationName
        Task {
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = String(localized: "Almost at \(destination)")
            content.body = String(localized: "Your nap alarm rings in a minute.")
            content.sound = .default
            content.interruptionLevel = .timeSensitive
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, tapAt.timeIntervalSinceNow),
                                                            repeats: false)
            try? await center.add(UNNotificationRequest(identifier: requestID, content: content, trigger: trigger))
        }
    }

    /// The `transferUserInfo` payload of a nap cue, if this is one.
    nonisolated static func cueData(in userInfo: [String: Any]) -> Data? {
        userInfo[NapWatchCue.payloadKey] as? Data
    }
}
