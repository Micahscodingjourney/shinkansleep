//
//  BedtimeConfidenceTests.swift
//  ShinkansleepTests
//
//  The bedtime confidence line (docs/WAVE1.md §7 F4).
//

import Foundation
import Testing
@testable import Shinkansleep

private let tokyo: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
    calendar.locale = Locale(identifier: "en_US_POSIX")
    return calendar
}()

private func jst(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    tokyo.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
}

@Suite("Bedtime confidence")
struct BedtimeConfidenceTests {
    let alarm = jst(18, 6, 0)

    @Test func checkedTonight() {
        let line = BedtimeConfidence.evaluate(now: jst(17, 22, 45), nextAlarmAt: alarm, lastRefreshAt: jst(17, 22, 40), fetchError: nil)
        #expect(line?.kind == .checked(at: jst(17, 22, 40)))
        #expect(line?.isWarning == false)
        #expect(line?.text(japanese: false, calendar: tokyo) == "Checked 22:40 ✓")
        #expect(line?.text(japanese: true, calendar: tokyo) == "22:40に確認済み ✓")
    }

    @Test func serverUnreachableKeepsTheScheduledAlarm() {
        let line = BedtimeConfidence.evaluate(now: jst(17, 22, 45), nextAlarmAt: alarm, lastRefreshAt: jst(17, 22, 40),
                                              fetchError: "The request timed out.")
        #expect(line?.kind == .unreachable(alarmAt: alarm))
        #expect(line?.isWarning == true)
        #expect(line?.text(japanese: false, calendar: tokyo) == "Couldn't reach the server, the alarm stays 6:00")
        #expect(line?.text(japanese: true, calendar: tokyo) == "サーバーに接続できませんでした。アラームは6:00のままです")
    }

    @Test func neverRefreshedCountsAsUnreachable() {
        let line = BedtimeConfidence.evaluate(now: jst(17, 23), nextAlarmAt: alarm, lastRefreshAt: nil, fetchError: nil)
        #expect(line?.kind == .unreachable(alarmAt: alarm))
    }

    @Test func oldCheckIsReported() {
        let line = BedtimeConfidence.evaluate(now: jst(17, 23), nextAlarmAt: alarm, lastRefreshAt: jst(17, 18, 5), fetchError: nil)
        #expect(line?.kind == .notRecent(lastCheckedAt: jst(17, 18, 5), alarmAt: alarm))
        #expect(line?.text(japanese: false, calendar: tokyo) == "Last checked 18:05 · the alarm stays 6:00")
    }

    @Test func hiddenWithoutAnAlarmSoon() {
        #expect(BedtimeConfidence.evaluate(now: jst(17, 12), nextAlarmAt: alarm, lastRefreshAt: jst(17, 12), fetchError: nil) == nil)
        #expect(BedtimeConfidence.evaluate(now: jst(17, 22), nextAlarmAt: nil, lastRefreshAt: jst(17, 22), fetchError: nil) == nil)
        #expect(BedtimeConfidence.evaluate(now: jst(18, 6, 1), nextAlarmAt: alarm, lastRefreshAt: jst(18, 6), fetchError: nil) == nil)
    }

    @Test func showsFromFourteenHoursBefore() {
        #expect(BedtimeConfidence.evaluate(now: jst(17, 16), nextAlarmAt: alarm, lastRefreshAt: jst(17, 16), fetchError: nil) != nil)
        #expect(BedtimeConfidence.evaluate(now: jst(17, 15, 59), nextAlarmAt: alarm, lastRefreshAt: jst(17, 15), fetchError: nil) == nil)
    }
}
