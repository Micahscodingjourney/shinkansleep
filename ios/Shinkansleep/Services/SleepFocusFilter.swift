//
//  SleepFocusFilter.swift
//  Shinkansleep — Services
//
//  A Focus filter: Settings → Focus → Sleep → Add Filter → Shinkansleep.
//  - "Calm interface": no haptics or decorative motion in the app; widgets go quiet.
//  - "Quiet non-essential notifications": only notifications tagged `essential` (an alarm that
//    moved *earlier*, a suspended line, time to leave) break through; "+20 min sleep" news and
//    station hints are delivered silently to Notification Center.
//
//  Honest limits: apps cannot turn Sleep Focus on or off or change when it ends (the user's
//  Sleep schedule in Health / Settings decides that). AlarmKit alarms ring regardless of Focus.
//  When the Focus ends, the system runs this intent again with the parameters' default values
//  (both off), which switches the calm mode off.
//

import AppIntents
import Foundation

struct SleepFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Shinkansleep while sleeping"
    static var description: IntentDescription? {
        IntentDescription("Keep Shinkansleep calm during Sleep Focus. Your alarm still rings.")
    }

    @Parameter(title: "Calm interface", default: false)
    var calmInterface: Bool

    @Parameter(title: "Quiet non-essential notifications", default: false)
    var quietNotifications: Bool

    init() {}

    var displayRepresentation: DisplayRepresentation {
        var parts: [String] = []
        if calmInterface { parts.append("Calm interface") }
        if quietNotifications { parts.append("Quiet notifications") }
        let subtitle = parts.isEmpty ? "No changes" : parts.joined(separator: " · ")
        return DisplayRepresentation(title: "Shinkansleep", subtitle: "\(subtitle)")
    }

    var appContext: FocusFilterAppContext {
        let predicate: NSPredicate? = quietNotifications
            ? NSPredicate(format: "SELF IN %@", [NotificationService.Criteria.essential])
            : nil
        return FocusFilterAppContext(notificationFilterPredicate: predicate)
    }

    func perform() async throws -> some IntentResult {
        SharedSnapshotStore.sleepFocus = SleepFocusState(calmInterface: calmInterface,
                                                         quietNotifications: quietNotifications,
                                                         updatedAt: Date())
        await MainActor.run {
            AppServices.shared.platform.sleepFocusChanged()
        }
        return .result()
    }
}
