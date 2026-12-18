//
//  CommuteReportTests.swift
//  ShinkansleepTests
//
//  Wave 3 (report): the monthly commute report.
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

private func jst(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 6, _ minute: Int = 0) -> Date {
    tokyo.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

private let idA = UUID()
private let idB = UUID()

/// Plan A: wake 06:00, departs 07:05 (slot 07:00). Plan B: wake 06:20, departs 07:25 (slot 07:20).
private let planA: TrainPlan = {
    var plan = TrainPlan.sample(id: idA)
    plan.line = .chuoRapid
    plan.departureTime = DateComponents(hour: 7, minute: 5)
    plan.normalWakeTime = DateComponents(hour: 6, minute: 0)
    return plan
}()

private let planB: TrainPlan = {
    var plan = TrainPlan.sample(id: idB)
    plan.line = .yamanote
    plan.departureTime = DateComponents(hour: 7, minute: 25)
    plan.normalWakeTime = DateComponents(hour: 6, minute: 20)
    return plan
}()

private func morning(_ plan: TrainPlan, _ month: Int, _ day: Int, _ reason: WakeOutcome.Reason,
                     delay: Int? = nil, extra: Int = 0, caught: Bool? = nil, year: Int = 2026) -> WakeOutcome {
    let wake = jst(year, month, day, plan.normalWakeTime.hour!, plan.normalWakeTime.minute!)
    return WakeOutcome(planId: plan.id, line: plan.line, normalWakeAt: wake,
                       rangAt: wake.addingTimeInterval(TimeInterval(extra * 60)), extraSleepMinutes: extra,
                       delayMinutes: delay, reason: reason, caughtTrain: caught)
}

/// November 2026 (Nov 2 is a Monday), plus late October and June mornings for the slot window.
private let history: [WakeOutcome] = [
    morning(planB, 6, 1, .delayed, delay: 30, extra: 20), // outside the 90-day slot window
    morning(planB, 10, 26, .onTime), morning(planB, 10, 27, .onTime), morning(planB, 10, 28, .onTime),
    morning(planA, 11, 2, .delayed, delay: 25, extra: 20),
    morning(planA, 11, 3, .onTime), morning(planA, 11, 4, .onTime), morning(planA, 11, 5, .onTime),
    morning(planA, 11, 6, .noData),
    morning(planA, 11, 9, .delayed, delay: 15, extra: 10),
    morning(planA, 11, 10, .suspended),
    morning(planA, 11, 11, .belowThreshold), morning(planA, 11, 12, .onTime, caught: true),
    morning(planB, 11, 16, .onTime), morning(planB, 11, 17, .onTime), morning(planB, 11, 18, .onTime),
    morning(planB, 11, 19, .onTime), morning(planB, 11, 20, .onTime),
    morning(planB, 11, 23, .capped, delay: 40, extra: 30),
    morning(planB, 11, 24, .delayed, delay: 12, extra: 5),
    morning(planA, 12, 1, .delayed, delay: 50, extra: 30), // next month: not in November
]

private let november = ReportMonth(year: 2026, month: 11)

@Suite("Commute report")
struct CommuteReportTests {
    private func report() -> CommuteReport {
        CommuteReport.build(outcomes: history.shuffled(), plans: [planA, planB], month: november, calendar: tokyo)
    }

    @Test func countsTheMonthOnly() {
        let r = report()
        #expect(r.mornings == 16)
        #expect(r.smoothMornings == 10)
        #expect(r.disruptedMornings == 5)
        #expect(r.unknownMornings == 1)
        #expect(r.suspendedMornings == 1)
        #expect(r.commuteDays == 16)
        #expect(r.caughtTrains == 1)
        #expect(r.morningsByPlan[idA] == 9)
        #expect(r.morningsByPlan[idB] == 7)
        #expect(!r.isEmpty)
    }

    @Test func delayAndSleepMinutes() {
        let r = report()
        #expect(r.delayMinutes == 25 + 15 + 40 + 12)
        #expect(r.extraSleepMinutes == 20 + 10 + 30 + 5)
        #expect(r.minutesLost == 92 - 65)
        #expect(r.biggestDelay?.minutes == 40)
        #expect(r.biggestDelay?.line == .yamanote)
        #expect(r.biggestDelay.map { tokyo.component(.day, from: $0.date) } == 23)
    }

    @Test func smoothRateIgnoresUnknownMornings() {
        let r = report()
        #expect(r.smoothRate.successes == 10)
        #expect(r.smoothRate.trials == 15)
    }

    @Test func slotsUseTheLookbackWindowAndWilson() {
        let r = report()
        #expect(r.slots.map(\.label) == ["07:00", "07:20"])
        let a = r.slots[0].reliability
        let b = r.slots[1].reliability
        #expect(a.successes == 5 && a.trials == 8) // the noData morning is left out
        #expect(b.successes == 8 && b.trials == 10) // 3 October mornings in, June out
        #expect(abs(b.lower - 0.4902) < 0.001)
        #expect(abs(b.upper - 0.9433) < 0.001)
        #expect(r.bestSlot?.startMinute == 7 * 60 + 20)
        #expect(r.slotLookbackDays == 90)
    }

    @Test func bestSlotNeedsEnoughTrials() {
        let one = CommuteReport.SlotStat(startMinute: 400, reliability: .compute(successes: 1, trials: 1))
        let many = CommuteReport.SlotStat(startMinute: 420, reliability: .compute(successes: 9, trials: 10))
        let two = CommuteReport.SlotStat(startMinute: 440, reliability: .compute(successes: 2, trials: 2))
        #expect(CommuteReport.bestSlot([one, many, two])?.startMinute == 420)
        #expect(CommuteReport.bestSlot([one, two]) == nil)
        // Equal bounds: more trials, then the earlier slot.
        let early = CommuteReport.SlotStat(startMinute: 400, reliability: .compute(successes: 3, trials: 3))
        let late = CommuteReport.SlotStat(startMinute: 460, reliability: .compute(successes: 3, trials: 3))
        #expect(CommuteReport.bestSlot([late, early])?.startMinute == 400)
    }

    @Test func worstWeekdayIsMonday() {
        let r = report()
        #expect(r.worstWeekday?.weekday == 2)
        #expect(r.worstWeekday?.mornings == 4)
        #expect(r.worstWeekday?.disrupted == 3)
        #expect(r.worstWeekday?.delayMinutes == 80)
        let friday = r.weekdays.first { $0.weekday == 6 }
        #expect(friday?.mornings == 1) // the noData Friday is not a known morning
    }

    @Test func streaks() {
        let r = report()
        // Nov 11, 12, 16-20: unknown mornings and weekends don't break a run.
        #expect(r.longestSmoothStreak == 7)
        #expect(r.longestNapStreak == 2) // Nov 23 and 24
    }

    @Test func persona() {
        #expect(report().persona == .sleepBanker)
        let calm = (3...14).map { morning(planA, 11, $0, .onTime) }
        let calmReport = CommuteReport.build(outcomes: calm, plans: [planA], month: november, calendar: tokyo)
        #expect(calmReport.persona == .smoothOperator)
        let stormy = [morning(planA, 11, 2, .delayed, delay: 15, extra: 5), morning(planA, 11, 3, .suspended),
                      morning(planA, 11, 4, .delayed, delay: 20, extra: 10), morning(planA, 11, 5, .onTime)]
        #expect(CommuteReport.build(outcomes: stormy, plans: [planA], month: november, calendar: tokyo).persona == .stormRider)
        let few = [morning(planA, 11, 2, .onTime)]
        #expect(CommuteReport.build(outcomes: few, plans: [planA], month: november, calendar: tokyo).persona == .warmingUp)
    }

    @Test func emptyMonth() {
        let r = CommuteReport.build(outcomes: history, plans: [planA, planB], month: ReportMonth(year: 2026, month: 8), calendar: tokyo)
        #expect(r.isEmpty)
        #expect(r.worstWeekday == nil)
        #expect(r.biggestDelay == nil)
        #expect(r.persona == .warmingUp)
        #expect(r.smoothRate.trials == 0)
    }

    @Test func deletedPlansCountButHaveNoSlot() {
        let r = CommuteReport.build(outcomes: history, plans: [planA], month: november, calendar: tokyo)
        #expect(r.mornings == 16)
        #expect(r.slots.map(\.label) == ["07:00"])
    }

    @Test func teaserOnlyOnTheFirst() {
        #expect(CommuteReport.teaserMonth(now: jst(2026, 12, 1, 7), calendar: tokyo) == november)
        #expect(CommuteReport.teaserMonth(now: jst(2026, 12, 2, 7), calendar: tokyo) == nil)
        #expect(CommuteReport.teaserMonth(now: jst(2027, 1, 1, 0, 5), calendar: tokyo) == ReportMonth(year: 2026, month: 12))
    }

    @Test func monthArithmetic() {
        #expect(ReportMonth(year: 2027, month: 0) == ReportMonth(year: 2026, month: 12))
        #expect(ReportMonth(year: 2026, month: 13) == ReportMonth(year: 2027, month: 1))
        #expect(november.previous == ReportMonth(year: 2026, month: 10))
        #expect(november.next.next == ReportMonth(year: 2027, month: 1))
        #expect(november < november.next)
        #expect(ReportMonth.containing(jst(2026, 11, 30, 23, 59), calendar: tokyo) == november)
        let interval = november.interval(calendar: tokyo)!
        #expect(interval.start == jst(2026, 11, 1, 0, 0))
        #expect(interval.end == jst(2026, 12, 1, 0, 0))
    }

    @Test func clockLabels() {
        #expect(CommuteReport.clock(0) == "00:00")
        #expect(CommuteReport.clock(7 * 60 + 5) == "07:05")
        #expect(CommuteReport.clock(23 * 60 + 50) == "23:50")
        #expect(CommuteReport.clock(1440 + 30) == "00:30")
    }
}

@Suite("Wilson interval")
struct WilsonIntervalTests {
    @Test func knownValues() {
        let w = WilsonInterval.compute(successes: 8, trials: 10)
        #expect(abs(w.lower - 0.4902) < 0.0005)
        #expect(abs(w.upper - 0.9433) < 0.0005)
        #expect(w.estimate == 0.8)
        let one = WilsonInterval.compute(successes: 1, trials: 1)
        #expect(abs(one.lower - 0.2065) < 0.0005)
        #expect(one.upper == 1)
        let none = WilsonInterval.compute(successes: 0, trials: 5)
        #expect(none.lower == 0)
        #expect(abs(none.upper - 0.4345) < 0.0005)
    }

    @Test func edgeCases() {
        let empty = WilsonInterval.compute(successes: 0, trials: 0)
        #expect(empty.lower == 0 && empty.upper == 1 && empty.estimate == 0)
        let clamped = WilsonInterval.compute(successes: 12, trials: 10)
        #expect(clamped.successes == 10)
        #expect(clamped.lower <= clamped.estimate && clamped.estimate <= clamped.upper)
    }

    @Test func moreEvidenceNarrows() {
        let small = WilsonInterval.compute(successes: 9, trials: 10)
        let large = WilsonInterval.compute(successes: 90, trials: 100)
        #expect(large.upper - large.lower < small.upper - small.lower)
        #expect(large.lower > small.lower)
    }
}
