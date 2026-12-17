//
//  BedtimeConfidence.swift
//  Shinkansleep — Core
//
//  The bedtime confidence line (docs/WAVE1.md §7 F4): the night before an alarm, Home and the
//  Lock Screen widget say whether the app could check the line: "Checked 22:40 ✓", or
//  "Couldn't reach the server, the alarm stays 6:00". The alarm time shown is the one already
//  scheduled, which is the fail-safe: without fresh data nothing moves it later.
//
//  Information only; nothing here changes an alarm. Pure Foundation: tested on Linux.
//

import Foundation

struct BedtimeConfidence: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        /// The last refresh reached the server.
        case checked(at: Date)
        /// The last refresh failed (or none ran yet): the scheduled alarm stays.
        case unreachable(alarmAt: Date)
        /// The last good check is old (the app hasn't refreshed for a while).
        case notRecent(lastCheckedAt: Date, alarmAt: Date)
    }

    var kind: Kind

    /// Show the line once the next alarm is this close (the evening before a morning alarm).
    static let window: TimeInterval = 14 * 60 * 60
    /// A successful check older than this is reported as "last checked".
    static let recentEnough: TimeInterval = 3 * 60 * 60

    /// nil when there is no alarm within `window`.
    static func evaluate(now: Date, nextAlarmAt: Date?, lastRefreshAt: Date?, fetchError: String?) -> BedtimeConfidence? {
        guard let alarm = nextAlarmAt, alarm > now, alarm.timeIntervalSince(now) <= window else { return nil }
        guard fetchError == nil, let checked = lastRefreshAt else {
            return BedtimeConfidence(kind: .unreachable(alarmAt: alarm))
        }
        if now.timeIntervalSince(checked) > recentEnough {
            return BedtimeConfidence(kind: .notRecent(lastCheckedAt: checked, alarmAt: alarm))
        }
        return BedtimeConfidence(kind: .checked(at: checked))
    }

    /// True when the user may want to look (the server couldn't be reached or the check is old).
    var isWarning: Bool {
        if case .checked = kind { return false }
        return true
    }

    /// The line, in English or Japanese, with times in `calendar`'s time zone ("6:00").
    func text(japanese: Bool, calendar: Calendar) -> String {
        func clock(_ date: Date) -> String { SmartWakeWindow.clock(date, calendar) }
        switch kind {
        case .checked(let at):
            return japanese ? "\(clock(at))に確認済み ✓" : "Checked \(clock(at)) ✓"
        case .unreachable(let alarm):
            return japanese
                ? "サーバーに接続できませんでした。アラームは\(clock(alarm))のままです"
                : "Couldn't reach the server, the alarm stays \(clock(alarm))"
        case .notRecent(let checked, let alarm):
            return japanese
                ? "最終確認 \(clock(checked))・アラームは\(clock(alarm))のままです"
                : "Last checked \(clock(checked)) · the alarm stays \(clock(alarm))"
        }
    }

    /// SF Symbol for the line.
    var symbol: String {
        switch kind {
        case .checked: "checkmark.seal.fill"
        case .unreachable: "wifi.exclamationmark"
        case .notRecent: "clock.arrow.circlepath"
        }
    }
}
