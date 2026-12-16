//
//  SleepBankTests.swift
//  ShinkansleepTests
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

private func jst(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 6, _ minute: Int = 20) -> Date {
    tokyo.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

private let planA = UUID()
private let planB = UUID()

private func credit(_ date: Date, _ minutes: Int, plan: UUID = planA, delay: Int? = nil) -> SleepCredit {
    SleepCredit(date: date, planId: plan, extraMinutes: minutes, reason: "test", delayMinutes: delay)
}

private func bank(_ credits: [SleepCredit]) -> SleepBank {
    var bank = SleepBank()
    for c in credits { bank.record(c, calendar: tokyo) }
    return bank
}

@Suite("Sleep bank")
struct SleepBankTests {
    @Test func totalsAcrossPlans() {
        let b = bank([credit(jst(2026, 1, 5), 20), credit(jst(2026, 1, 6), 15, plan: planB)])
        #expect(b.totalMinutes == 35)
        #expect(b.totalMinutes(for: planA) == 20)
        #expect(b.totalMinutes(for: planB) == 15)
    }

    @Test func zeroMinuteCreditsAreIgnored() {
        let b = bank([credit(jst(2026, 1, 5), 0), credit(jst(2026, 1, 6), -5)])
        #expect(b.credits.isEmpty)
        #expect(SleepBank(credits: [credit(jst(2026, 1, 5), 0)]).credits.isEmpty)
    }

    @Test func samePlanSameDayKeepsOnlyTheLatestShift() {
        let b = bank([credit(jst(2026, 1, 5, 6, 10), 10), credit(jst(2026, 1, 5, 6, 25), 25)])
        #expect(b.credits.count == 1)
        #expect(b.totalMinutes == 25)
    }

    @Test func differentPlansSameDayBothCount() {
        let b = bank([credit(jst(2026, 1, 5), 10), credit(jst(2026, 1, 5), 20, plan: planB)])
        #expect(b.totalMinutes == 30)
    }

    @Test func creditsStaySortedByDate() {
        let b = bank([credit(jst(2026, 3, 1), 10), credit(jst(2026, 1, 1), 10), credit(jst(2026, 2, 1), 10)])
        #expect(b.credits.map(\.date) == [jst(2026, 1, 1), jst(2026, 2, 1), jst(2026, 3, 1)])
    }

    @Test func removeCreditsForPlan() {
        var b = bank([credit(jst(2026, 1, 5), 10), credit(jst(2026, 1, 6), 20, plan: planB)])
        b.removeCredits(for: planA)
        #expect(b.totalMinutes == 20)
    }

    @Test func roundTripsThroughJSON() throws {
        let b = bank([credit(jst(2026, 1, 5), 20, delay: 25)])
        let data = try JSONEncoder().encode(b)
        #expect(try JSONDecoder().decode(SleepBank.self, from: data) == b)
    }

    @Test func creditFromOutcome() throws {
        let outcome = WakeOutcome(planId: planA, line: .tohoku, normalWakeAt: jst(2026, 1, 5, 6, 0),
                                  rangAt: jst(2026, 1, 5, 6, 25), extraSleepMinutes: 25, delayMinutes: 25,
                                  reason: .delayed, cause: .snow)
        let c = try #require(SleepCredit(outcome: outcome))
        #expect(c.extraMinutes == 25)
        #expect(c.reason == "Hayabusa 25 min late")
        #expect(c.cause == .snow)
        var noShift = outcome
        noShift.extraSleepMinutes = 0
        #expect(SleepCredit(outcome: noShift) == nil)
    }
}

@Suite("Year in Sleep")
struct YearInSleepTests {
    private let sample = bank([
        credit(jst(2025, 12, 31), 30, delay: 40),           // previous year: excluded
        credit(jst(2026, 1, 13), 20, delay: 20),
        credit(jst(2026, 1, 14), 25, delay: 60),
        credit(jst(2026, 1, 15), 10, delay: 10),
        credit(jst(2026, 1, 15), 5, plan: planB, delay: 12),
        credit(jst(2026, 2, 2), 30, delay: 60),              // ties 60 → earlier day wins
        credit(jst(2026, 12, 31, 23, 50), 15),
    ])

    @Test func totalsAndMonths() {
        let y = sample.yearSummary(year: 2026, calendar: tokyo)
        #expect(y.totalMinutes == 105)
        #expect(y.daysWithExtraSleep == 5)
        #expect(y.monthlyMinutes == [60, 30, 0, 0, 0, 0, 0, 0, 0, 0, 0, 15])
        #expect(y.monthlyMinutes.count == 12)
        #expect(y.totalHours == 1.75)
    }

    @Test func biggestDelayDay() {
        let y = sample.yearSummary(year: 2026, calendar: tokyo)
        #expect(y.biggestDelayDay == YearInSleep.Day(date: tokyo.startOfDay(for: jst(2026, 1, 14)),
                                                     extraMinutes: 25, delayMinutes: 60))
    }

    @Test func biggestDayFallsBackToExtraMinutesWithoutDelays() {
        let b = bank([credit(jst(2026, 5, 1), 10), credit(jst(2026, 5, 9), 25)])
        #expect(b.yearSummary(year: 2026, calendar: tokyo).biggestDelayDay?.extraMinutes == 25)
    }

    @Test func longestStreakOfConsecutiveDays() {
        let y = sample.yearSummary(year: 2026, calendar: tokyo)
        #expect(y.longestStreakDays == 3)
        #expect(y.longestStreakStart == tokyo.startOfDay(for: jst(2026, 1, 13)))
    }

    @Test func streakCrossesMonthBoundaries() {
        let b = bank([credit(jst(2026, 3, 30), 10), credit(jst(2026, 3, 31), 10),
                      credit(jst(2026, 4, 1), 10), credit(jst(2026, 4, 2), 10)])
        #expect(b.yearSummary(year: 2026, calendar: tokyo).longestStreakDays == 4)
    }

    @Test func emptyYear() {
        let y = sample.yearSummary(year: 2030, calendar: tokyo)
        #expect(y.totalMinutes == 0)
        #expect(y.biggestDelayDay == nil)
        #expect(y.longestStreakDays == 0)
        #expect(y.longestStreakStart == nil)
        #expect(y.headline == "No delay naps in 2030 — your trains were on time.")
    }

    @Test func headline() {
        let y = sample.yearSummary(year: 2026, calendar: tokyo)
        #expect(y.headline == "In 2026 delays gave you 1 h 45 min of extra sleep over 5 days.")
    }

    @Test(arguments: [(0, "0 min"), (45, "45 min"), (60, "1 h"), (755, "12 h 35 min")])
    func formatsMinutes(minutes: Int, text: String) {
        #expect(SleepBank.format(minutes: minutes) == text)
    }
}
