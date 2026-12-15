//
//  AlarmMetadata.swift
//  Shinkansleep — Shared
//
//  Metadata attached to every Shinkansleep AlarmKit alarm. Shared with the widget extension,
//  which draws the alarm's snooze countdown Live Activity (AlarmKit needs one when an alarm
//  has a countdown presentation).
//

import AlarmKit
import Foundation

struct ShinkansleepAlarmMetadata: AlarmMetadata {
    var planID: UUID
    var line: String
    var extraSleepMinutes: Int
    /// The train-aware snooze configured on this alarm (nil = no snooze, "Open app" instead).
    var snoozeMinutes: Int?
}
