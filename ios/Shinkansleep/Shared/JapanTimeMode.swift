//
//  JapanTimeMode.swift
//  Shinkansleep — Shared (app + widget extension)
//
//  "Japan time" mode for trying the app from outside Japan. When it is on, the process's
//  default time zone is Asia/Tokyo, so every `Calendar.current` / `TimeZone.current` in the
//  app works in JST: plan times are entered and shown in Japan time, and wake decisions are
//  made against the real Japanese departures. Alarms are scheduled with AlarmKit as fixed
//  absolute dates, so they still ring at the matching moment on the phone
//  (8:30 JST = 6:30 PM in New York in winter).
//
//  The switch lives in the App Group so the widgets and Live Activity follow it too.
//

import Foundation

enum JapanTimeMode {
    static let storageKey = "settings.japanTimeMode"

    /// Japan Standard Time (no daylight saving).
    static let tokyo: TimeZone = TimeZone(identifier: "Asia/Tokyo") ?? TimeZone(secondsFromGMT: 9 * 3600) ?? .current

    static var isEnabled: Bool { AppGroup.defaults.bool(forKey: storageKey) }

    /// The phone's real time zone, whatever the mode.
    static var deviceTimeZone: TimeZone {
        NSTimeZone.resetSystemTimeZone()
        return NSTimeZone.system
    }

    /// Stores the switch and applies it to this process right away.
    static func setEnabled(_ enabled: Bool) {
        AppGroup.defaults.set(enabled, forKey: storageKey)
        apply()
    }

    /// Makes `TimeZone.current` (and so `Calendar.current`) follow the stored mode.
    /// Call at process start, before any calendar is captured.
    static func apply() {
        NSTimeZone.default = isEnabled ? tokyo : deviceTimeZone
    }
}
