//
//  WakePlannerTests.swift
//  ShinkansleepTests
//
//  Covers every product rule in docs/ARCHITECTURE.md. All dates are built in a
//  fixed gregorian calendar in Asia/Tokyo. 2026-12-14 is a Monday (weekday 2).
//

import Foundation
import Testing
@testable import Shinkansleep

// MARK: - Fixtures

private let tokyo: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
    calendar.locale = Locale(identifier: "en_US_POSIX")
    return calendar
}()

/// A date in Asia/Tokyo.
private func jst(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
    tokyo.date(from: DateComponents(year: year, month: month, day: day,
                                    hour: hour, minute: minute, second: second))!
}

/// Monday 2026-12-14, 06:00 JST normal wake, 07:05 departure, 45 min prep, cap 30.
private func makePlan(
    line: ShinkansenLine = .tohoku,
    wake: (Int, Int) = (6, 0),
    departure: (Int, Int) = (7, 5),
    prep: Int = 45,
    cap: Int = 30,
    weekdays: Set<Int> = TrainPlan.weekdaysMonToFri,
    enabled: Bool = true
) -> TrainPlan {
    TrainPlan(
        id: UUID(),
        label: "Test",
        line: line,
        departureStation: "Sendai",
        departureTime: DateComponents(hour: departure.0, minute: departure.1),
        weekdays: weekdays,
        normalWakeTime: DateComponents(hour: wake.0, minute: wake.1),
        prepMinutes: prep,
        maxExtraSleepMinutes: cap,
        isEnabled: enabled
    )
}

private let monday = jst(2026, 12, 14, 0, 0)
/// "now" a few hours before the alarm.
private let baseNow = jst(2026, 12, 14, 4, 30)

private func status(
    _ kind: LineStatusKind,
    delay: Int? = nil,
    line: ShinkansenLine = .tohoku,
    fetchedAt: Date = jst(2026, 12, 14, 4, 28)
) -> LineStatus {
    LineStatus(line: line, kind: kind, delayMinutes: delay, message: nil, source: "mock", fetchedAt: fetchedAt)
}

private func decide(_ plan: TrainPlan, _ status: LineStatus?, on date: Date = monday,
                    now: Date = baseNow) -> WakeDecision {
    WakePlanner.decide(plan: plan, status: status, on: date, now: now, calendar: tokyo)
}

/// Same, with the default sample-like plan from `makePlan()`.
private func decide(_ status: LineStatus?, on date: Date = monday, now: Date = baseNow) -> WakeDecision {
    decide(makePlan(), status, on: date, now: now)
}

private let normalWake = jst(2026, 12, 14, 6, 0)

// MARK: - Fail safe

@Suite("Fail safe")
struct FailSafeTests {
    @Test func nilStatusRingsAtNormalTime() {
        let d = decide(nil)
        #expect(d == WakeDecision(wakeAt: normalWake, extraSleepMinutes: 0, reason: .noData))
    }

    @Test func unknownStatusRingsAtNormalTime() {
        let d = decide(status(.unknown, delay: 40))
        #expect(d == WakeDecision(wakeAt: normalWake, extraSleepMinutes: 0, reason: .noData))
    }

    @Test func delayedWithoutNumberIsAmbiguous() {
        let d = decide(status(.delayed, delay: nil))
        #expect(d == WakeDecision(wakeAt: normalWake, extraSleepMinutes: 0, reason: .noData))
    }

    @Test func noticeIsTreatedAsNormal() {
        let d = decide(status(.notice, delay: 30))
        #expect(d.wakeAt == normalWake)
        #expect(d.extraSleepMinutes == 0)
        #expect(d.reason == .onTime)
    }

    @Test func normalStatusIsOnTime() {
        let d = decide(status(.normal))
        #expect(d == WakeDecision(wakeAt: normalWake, extraSleepMinutes: 0, reason: .onTime))
    }

    @Test func statusForAnotherLineIsIgnored() {
        let d = decide(status(.delayed, delay: 40, line: .tokaido))
        #expect(d == WakeDecision(wakeAt: normalWake, extraSleepMinutes: 0, reason: .noData))
    }

    @Test func staleAfterMoreThanTenMinutes() {
        let fetched = baseNow.addingTimeInterval(-(10 * 60 + 1))
        let d = decide(status(.delayed, delay: 30, fetchedAt: fetched))
        #expect(d == WakeDecision(wakeAt: normalWake, extraSleepMinutes: 0, reason: .stale))
    }

    @Test func exactlyTenMinutesOldIsStillFresh() {
        let fetched = baseNow.addingTimeInterval(-10 * 60)
        let d = decide(status(.delayed, delay: 30, fetchedAt: fetched))
        #expect(d.reason == .delayed(minutes: 30))
        #expect(d.extraSleepMinutes == 30)
    }

    @Test func fetchedFarInTheFutureIsTreatedAsStale() {
        let fetched = baseNow.addingTimeInterval(11 * 60)
        let d = decide(status(.delayed, delay: 30, fetchedAt: fetched))
        #expect(d.reason == .stale)
        #expect(d.wakeAt == normalWake)
    }

    @Test func staleBeatsSuspended() {
        let fetched = baseNow.addingTimeInterval(-60 * 60)
        let d = decide(status(.suspended, fetchedAt: fetched))
        #expect(d.reason == .stale)
        #expect(d.wakeAt == normalWake)
    }
}

// MARK: - Suspension

@Suite("Suspension")
struct SuspensionTests {
    @Test func suspendedRingsAtNormalTime() {
        let d = decide(status(.suspended, delay: 60))
        #expect(d == WakeDecision(wakeAt: normalWake, extraSleepMinutes: 0, reason: .suspended))
    }
}

// MARK: - Threshold & rounding

@Suite("Threshold and rounding")
struct ThresholdTests {
    @Test(arguments: [0, 1, 5, 9])
    func delaysUnderTenMinutesAreIgnored(delay: Int) {
        let d = decide(status(.delayed, delay: delay))
        #expect(d == WakeDecision(wakeAt: normalWake, extraSleepMinutes: 0, reason: .belowThreshold))
    }

    @Test func exactlyTenMinutesCounts() {
        let d = decide(status(.delayed, delay: 10))
        #expect(d == WakeDecision(wakeAt: jst(2026, 12, 14, 6, 10), extraSleepMinutes: 10,
                                  reason: .delayed(minutes: 10)))
    }

    @Test(arguments: [(10, 10), (11, 10), (14, 10), (15, 15), (23, 20), (25, 25), (29, 25), (30, 30)])
    func extraSleepRoundsDownToFiveMinutes(delay: Int, expected: Int) {
        let d = decide(status(.delayed, delay: delay))
        #expect(d.extraSleepMinutes == expected)
        #expect(d.reason == .delayed(minutes: delay))
        #expect(d.wakeAt == normalWake.addingTimeInterval(TimeInterval(expected * 60)))
    }

    @Test func extraSleepIsAlwaysMultipleOfFive() {
        let plan = makePlan(prep: 47, cap: 90)
        for delay in 0...120 {
            let d = decide(plan, status(.delayed, delay: delay))
            #expect(d.extraSleepMinutes % 5 == 0)
            #expect(d.extraSleepMinutes >= 0)
            #expect(d.extraSleepMinutes <= 90)
        }
    }
}

// MARK: - Bounds

@Suite("Bounds")
struct BoundsTests {
    @Test func cappedByMaxExtraSleep() {
        let d = decide(makePlan(cap: 30), status(.delayed, delay: 60))
        #expect(d == WakeDecision(wakeAt: jst(2026, 12, 14, 6, 30), extraSleepMinutes: 30, reason: .capped))
    }

    @Test func capOfZeroNeverShifts() {
        let d = decide(makePlan(cap: 0), status(.delayed, delay: 45))
        #expect(d == WakeDecision(wakeAt: normalWake, extraSleepMinutes: 0, reason: .capped))
    }

    @Test func capAboveNinetyIsClampedToNinety() {
        let plan = makePlan(departure: (9, 0), prep: 30, cap: 500)
        let d = decide(plan, status(.delayed, delay: 200))
        #expect(d.extraSleepMinutes == 90)
        #expect(d.reason == .capped)
    }

    @Test func unevenCapIsRoundedDown() {
        let d = decide(makePlan(cap: 32), status(.delayed, delay: 40))
        #expect(d.extraSleepMinutes == 30)
        #expect(d.reason == .capped)
    }

    @Test func delayEqualToCapIsNotCapped() {
        let d = decide(makePlan(cap: 30), status(.delayed, delay: 30))
        #expect(d.reason == .delayed(minutes: 30))
        #expect(d.extraSleepMinutes == 30)
    }

    @Test func neverPastLatestSafeWake() {
        // Wake 06:00, depart 06:40, prep 45 → with a 25 min delay the latest safe wake
        // is 06:40 + 25 − 45 = 06:20, so only 20 extra minutes.
        let plan = makePlan(departure: (6, 40), prep: 45, cap: 60)
        let d = decide(plan, status(.delayed, delay: 25))
        #expect(d == WakeDecision(wakeAt: jst(2026, 12, 14, 6, 20), extraSleepMinutes: 20, reason: .capped))
        let latestSafe = jst(2026, 12, 14, 6, 40).addingTimeInterval(TimeInterval((25 - 45) * 60))
        #expect(d.wakeAt <= latestSafe)
    }

    @Test func latestSafeWakeIsAlsoRoundedDown() {
        // latest safe = 06:40 + 25 − 43 = 06:22 → 22 min → 20.
        let plan = makePlan(departure: (6, 40), prep: 43, cap: 60)
        let d = decide(plan, status(.delayed, delay: 25))
        #expect(d.extraSleepMinutes == 20)
        #expect(d.reason == .capped)
    }

    @Test func latestSafeExactlyMatchingDelayIsNotCapped() {
        // Wake 06:00, depart 06:40, prep 40 → normal wake already at the edge; latest safe = 06:25.
        let plan = makePlan(departure: (6, 40), prep: 40, cap: 60)
        let d = decide(plan, status(.delayed, delay: 25))
        #expect(d == WakeDecision(wakeAt: jst(2026, 12, 14, 6, 25), extraSleepMinutes: 25,
                                  reason: .delayed(minutes: 25)))
    }

    @Test func userAlreadyTightOnTimeGetsNoExtraSleep() {
        // Prep longer than (departure − wake) + delay: latest safe wake is before normal wake.
        let plan = makePlan(departure: (6, 30), prep: 60, cap: 60)
        let d = decide(plan, status(.delayed, delay: 20))
        #expect(d == WakeDecision(wakeAt: normalWake, extraSleepMinutes: 0, reason: .capped))
    }

    @Test func negativePrepIsTreatedAsZero() {
        let plan = makePlan(departure: (6, 10), prep: -30, cap: 90)
        // latest safe = 06:10 + 40 − 0 = 06:50 → min(40, 90, 50) = 40.
        let d = decide(plan, status(.delayed, delay: 40))
        #expect(d.extraSleepMinutes == 40)
        #expect(d.reason == .delayed(minutes: 40))
    }
}

// MARK: - Time zone & midnight

@Suite("Time zone and midnight")
struct TimeZoneTests {
    @Test func wakeTimeIsInterpretedInAsiaTokyo() throws {
        let d = decide(nil)
        // 06:00 JST on 2026-12-14 == 21:00 UTC on 2026-12-13.
        let utc = try #require(ISO8601DateFormatter().date(from: "2026-12-13T21:00:00Z"))
        #expect(d.wakeAt == utc)
    }

    @Test func dateWithTimeOfDayUsesItsTokyoDay() {
        // 2026-12-13T23:30Z is 08:30 JST on the 14th: same Tokyo day as `monday`.
        let d = decide(nil, on: jst(2026, 12, 14, 8, 30))
        #expect(d.wakeAt == normalWake)
    }

    @Test func departureAfterMidnightRollsToNextDay() {
        // Late-night plan: wake 23:50, depart 00:30 (next day), prep 30, delay 20.
        // latest safe = 00:30 + 20 − 30 = 00:20 → 30 min of room, extra = 20.
        let plan = makePlan(wake: (23, 50), departure: (0, 30), prep: 30, cap: 60)
        let d = decide(plan, status(.delayed, delay: 20, fetchedAt: jst(2026, 12, 14, 22, 59)),
                       now: jst(2026, 12, 14, 23, 0))
        #expect(d == WakeDecision(wakeAt: jst(2026, 12, 15, 0, 10), extraSleepMinutes: 20,
                                  reason: .delayed(minutes: 20)))
    }

    @Test func departureResolvesToNextDayHelper() {
        let plan = makePlan(wake: (23, 50), departure: (0, 30))
        let wake = WakePlanner.wakeDate(for: plan, onDayOf: monday, calendar: tokyo)
        #expect(wake == jst(2026, 12, 14, 23, 50))
        #expect(WakePlanner.departureDate(for: plan, wakeDate: wake, calendar: tokyo) == jst(2026, 12, 15, 0, 30))
    }

    @Test func departureLaterSameDayStaysSameDay() {
        let plan = makePlan()
        let wake = WakePlanner.wakeDate(for: plan, onDayOf: monday, calendar: tokyo)
        #expect(WakePlanner.departureDate(for: plan, wakeDate: wake, calendar: tokyo) == jst(2026, 12, 14, 7, 5))
    }

    @Test func shiftCanCrossMidnight() {
        // Wake 23:45, depart 01:00, prep 30, delay 30 → wake 00:15 next day.
        let plan = makePlan(wake: (23, 45), departure: (1, 0), prep: 30, cap: 60)
        let d = decide(plan, status(.delayed, delay: 30, fetchedAt: jst(2026, 12, 14, 22, 59)),
                       now: jst(2026, 12, 14, 23, 0))
        #expect(d.wakeAt == jst(2026, 12, 15, 0, 15))
        #expect(d.extraSleepMinutes == 30)
    }
}

// MARK: - Next occurrence

@Suite("Next occurrence")
struct NextOccurrenceTests {
    @Test func laterTodayOnAWeekday() {
        let plan = makePlan()
        #expect(WakePlanner.nextOccurrence(of: plan, after: jst(2026, 12, 14, 5, 0), calendar: tokyo)
                == jst(2026, 12, 14, 6, 0))
    }

    @Test func exactlyAtWakeTimeMovesToNextWeekday() {
        let plan = makePlan()
        #expect(WakePlanner.nextOccurrence(of: plan, after: jst(2026, 12, 14, 6, 0), calendar: tokyo)
                == jst(2026, 12, 15, 6, 0))
    }

    @Test func fridayAfterWakeSkipsWeekend() {
        let plan = makePlan()
        // Fri 2026-12-18 07:00 → Mon 2026-12-21 06:00.
        #expect(WakePlanner.nextOccurrence(of: plan, after: jst(2026, 12, 18, 7, 0), calendar: tokyo)
                == jst(2026, 12, 21, 6, 0))
    }

    @Test func saturdayGoesToMonday() {
        let plan = makePlan()
        #expect(WakePlanner.nextOccurrence(of: plan, after: jst(2026, 12, 19, 3, 0), calendar: tokyo)
                == jst(2026, 12, 21, 6, 0))
    }

    @Test func weekendOnlyPlan() {
        let plan = makePlan(weekdays: [1, 7]) // Sun, Sat
        #expect(WakePlanner.nextOccurrence(of: plan, after: jst(2026, 12, 14, 5, 0), calendar: tokyo)
                == jst(2026, 12, 19, 6, 0))
    }

    @Test func singleWeekdayAfterItsTimeWaitsAWeek() {
        let plan = makePlan(weekdays: [2]) // Monday only
        #expect(WakePlanner.nextOccurrence(of: plan, after: jst(2026, 12, 14, 6, 1), calendar: tokyo)
                == jst(2026, 12, 21, 6, 0))
    }

    @Test func oneOffPlanIsTodayOrTomorrow() {
        let plan = makePlan(weekdays: [])
        #expect(WakePlanner.nextOccurrence(of: plan, after: jst(2026, 12, 19, 5, 0), calendar: tokyo)
                == jst(2026, 12, 19, 6, 0))
        #expect(WakePlanner.nextOccurrence(of: plan, after: jst(2026, 12, 19, 7, 0), calendar: tokyo)
                == jst(2026, 12, 20, 6, 0))
    }

    @Test func crossesYearBoundary() {
        let plan = makePlan(weekdays: [])
        #expect(WakePlanner.nextOccurrence(of: plan, after: jst(2026, 12, 31, 23, 0), calendar: tokyo)
                == jst(2027, 1, 1, 6, 0))
    }

    @Test func disabledPlanHasNoOccurrence() {
        let plan = makePlan(enabled: false)
        #expect(WakePlanner.nextOccurrence(of: plan, after: monday, calendar: tokyo) == nil)
    }

    @Test func occurrenceFeedsDecide() throws {
        let plan = makePlan()
        let day = try #require(WakePlanner.nextOccurrence(of: plan, after: jst(2026, 12, 18, 7, 0), calendar: tokyo))
        let d = WakePlanner.decide(plan: plan,
                                   status: status(.delayed, delay: 25, fetchedAt: jst(2026, 12, 21, 5, 0)),
                                   on: day, now: jst(2026, 12, 21, 5, 5), calendar: tokyo)
        #expect(d.wakeAt == jst(2026, 12, 21, 6, 25))
    }
}

// MARK: - Rescheduling

@Suite("Rescheduling")
struct RescheduleTests {
    @Test func underFiveMinutesIsNotWorthIt() {
        let current = jst(2026, 12, 14, 6, 0)
        #expect(!WakePlanner.shouldReschedule(current: current, new: current))
        #expect(!WakePlanner.shouldReschedule(current: current, new: current.addingTimeInterval(4 * 60 + 59)))
        #expect(!WakePlanner.shouldReschedule(current: current, new: current.addingTimeInterval(-4 * 60)))
    }

    @Test func fiveMinutesOrMoreEitherWay() {
        let current = jst(2026, 12, 14, 6, 0)
        #expect(WakePlanner.shouldReschedule(current: current, new: current.addingTimeInterval(5 * 60)))
        #expect(WakePlanner.shouldReschedule(current: current, new: current.addingTimeInterval(-5 * 60)))
    }

    @Test func delayMovesAlarmLater() {
        let current = normalWake
        let d = decide(status(.delayed, delay: 25))
        #expect(WakePlanner.rescheduleTarget(current: current, decision: d, now: baseNow) == jst(2026, 12, 14, 6, 25))
    }

    @Test func smallChangeKeepsAlarm() {
        // Already shifted to 06:25; new data says 28 min → still 06:25.
        let d = decide(status(.delayed, delay: 28))
        #expect(WakePlanner.rescheduleTarget(current: jst(2026, 12, 14, 6, 25), decision: d, now: baseNow) == nil)
    }

    @Test func delayClearsMovesAlarmBackEarlier() {
        let current = jst(2026, 12, 14, 6, 25)
        let d = decide(status(.normal))
        #expect(WakePlanner.rescheduleTarget(current: current, decision: d, now: baseNow) == normalWake)
    }

    @Test func staleDataAlsoMovesAlarmBack() {
        let current = jst(2026, 12, 14, 6, 25)
        let d = decide(status(.delayed, delay: 25, fetchedAt: jst(2026, 12, 14, 4, 0)))
        #expect(d.reason == .stale)
        #expect(WakePlanner.rescheduleTarget(current: current, decision: d, now: baseNow) == normalWake)
    }

    @Test func movingBackNeverEarlierThanNowPlusOneMinute() {
        // It's 06:10; alarm was pushed to 06:25; delay clears → normal 06:00 is in the past.
        let lateNow = jst(2026, 12, 14, 6, 10)
        let current = jst(2026, 12, 14, 6, 25)
        let d = decide(status(.normal, fetchedAt: lateNow), now: lateNow)
        #expect(d.wakeAt == normalWake)
        #expect(WakePlanner.rescheduleTarget(current: current, decision: d, now: lateNow) == jst(2026, 12, 14, 6, 11))
    }

    @Test func clampedTargetNotEarlierThanCurrentIsNoop() {
        // Alarm at 06:21, now 06:20 → clamp gives 06:21: nothing to do.
        let lateNow = jst(2026, 12, 14, 6, 20)
        let current = jst(2026, 12, 14, 6, 21)
        let d = decide(status(.normal, fetchedAt: lateNow), now: lateNow)
        #expect(WakePlanner.rescheduleTarget(current: current, decision: d, now: lateNow) == nil)
    }

    @Test func alarmThatAlreadyRangIsLeftAlone() {
        let lateNow = jst(2026, 12, 14, 6, 30)
        let d = decide(status(.delayed, delay: 40, fetchedAt: lateNow), now: lateNow)
        #expect(WakePlanner.rescheduleTarget(current: normalWake, decision: d, now: lateNow) == nil)
    }
}

// MARK: - Models

@Suite("Models")
struct ModelTests {
    @Test func displayNamesAreBilingual() {
        #expect(ShinkansenLine.tohoku.displayName == "Tōhoku · 東北")
        #expect(ShinkansenLine.tohoku.trainName == "Hayabusa")
        #expect(ShinkansenLine.tokaido.trainName == "Nozomi")
        for line in ShinkansenLine.allCases {
            #expect(line.displayName.contains(" · "))
            #expect(line.accentHex.count == 7)
            #expect(line.accentHex.hasPrefix("#"))
        }
    }

    @Test func rawValuesMatchApi() {
        #expect(ShinkansenLine.nishiKyushu.rawValue == "nishiKyushu")
        #expect(ShinkansenLine(rawValue: "tohoku") == .tohoku)
        #expect(ShinkansenLine(rawValue: "yamanote") == .yamanote)
        #expect(ShinkansenLine(rawValue: "metroGinza") == .metroGinza)
        #expect(ShinkansenLine(rawValue: "tokyuToyoko") == .tokyuToyoko)
        #expect(ShinkansenLine.allCases.count == 49)
    }

    @Test func commuterLinesReadNaturally() {
        #expect(ShinkansenLine.yamanote.fullName == "Yamanote Line")
        #expect(ShinkansenLine.tohoku.fullName == "Tōhoku Shinkansen")
        #expect(ShinkansenLine.tokaidoLine.fullName == "Tōkaidō Line")
        #expect(ShinkansenLine.yamanote.trainName == "Yamanote train")
        #expect(ShinkansenLine.yamanote.lineCode == "JY")
        #expect(ShinkansenLine.tohoku.lineCode == nil)
        #expect(ShinkansenLine.metroGinza.category == .subway)
        #expect(ShinkansenLine.keikyuMain.category == .privateRail)
        #expect(ShinkansenLine.saikyo.category == .jrEast)
        #expect(LineCategory.shinkansen.lines.count == 10)
        // Every line is in exactly one picker group.
        let grouped = LineCategory.allCases.flatMap(\.lines)
        #expect(grouped.count == ShinkansenLine.allCases.count)
    }

    @Test func trainPlanRoundTripsThroughJSON() throws {
        let plan = TrainPlan.sample()
        let data = try JSONEncoder().encode(plan)
        #expect(try JSONDecoder().decode(TrainPlan.self, from: data) == plan)
    }

    @Test func lineStatusDecodesBackendJSON() throws {
        let json = #"{"line":"tohoku","kind":"delayed","delayMinutes":25,"message":"Delay","source":"jreast","fetchedAt":"2026-12-14T21:49:30Z"}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let status = try decoder.decode(LineStatus.self, from: Data(json.utf8))
        #expect(status.line == .tohoku)
        #expect(status.kind == .delayed)
        #expect(status.delayMinutes == 25)
    }

    @Test func sampleIsSensible() {
        let plan = TrainPlan.sample()
        #expect(plan.isEnabled)
        #expect(plan.maxExtraSleepMinutes == 30)
        #expect(plan == plan.sanitized())
    }

    @Test func sanitizeClampsValues() {
        var plan = TrainPlan.sample()
        plan.maxExtraSleepMinutes = 200
        plan.prepMinutes = -5
        plan.weekdays = [0, 2, 8]
        let clean = plan.sanitized()
        #expect(clean.maxExtraSleepMinutes == 90)
        #expect(clean.prepMinutes == 0)
        #expect(clean.weekdays == [2])
    }
}

// MARK: - Stores

@Suite("Stores")
@MainActor
struct StoreTests {
    private func freshDefaults() -> UserDefaults {
        let name = "ShinkansleepTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func planStoreAddUpdateDeletePersists() {
        let defaults = freshDefaults()
        let store = PlanStore(defaults: defaults)
        #expect(store.plans.isEmpty)

        var plan = TrainPlan.sample()
        store.add(plan)
        #expect(store.plans == [plan])

        plan.label = "Renamed"
        plan.maxExtraSleepMinutes = 120
        #expect(store.update(plan))
        #expect(store.plan(id: plan.id)?.label == "Renamed")
        #expect(store.plan(id: plan.id)?.maxExtraSleepMinutes == 90)

        let reopened = PlanStore(defaults: defaults)
        #expect(reopened.plans.count == 1)
        #expect(reopened.plans.first?.label == "Renamed")

        store.delete(id: plan.id)
        #expect(store.plans.isEmpty)
        #expect(PlanStore(defaults: defaults).plans.isEmpty)
    }

    @Test func updatingUnknownPlanFails() {
        let store = PlanStore(defaults: freshDefaults())
        #expect(!store.update(TrainPlan.sample()))
    }

    @Test func deleteAtOffsets() {
        let store = PlanStore(defaults: freshDefaults())
        let a = TrainPlan.sample(), b = TrainPlan.sample(), c = TrainPlan.sample()
        store.add(a); store.add(b); store.add(c)
        store.delete(atOffsets: IndexSet([0, 2]))
        #expect(store.plans.map(\.id) == [b.id])
    }

    @Test func statusCacheKeepsNewestPerLineAndPersists() {
        let defaults = freshDefaults()
        let cache = StatusCache(defaults: defaults)
        let older = status(.delayed, delay: 20, fetchedAt: jst(2026, 12, 14, 4, 0))
        let newer = status(.normal, fetchedAt: jst(2026, 12, 14, 4, 20))
        cache.store([newer])
        cache.store([older])   // out of order: ignored
        #expect(cache.status(for: .tohoku) == newer)
        #expect(cache.status(for: .tokaido) == nil)

        let reopened = StatusCache(defaults: defaults)
        #expect(reopened.status(for: .tohoku) == newer)
        #expect(reopened.isStale(.tohoku, now: jst(2026, 12, 14, 4, 25)) == false)
        #expect(reopened.isStale(.tohoku, now: jst(2026, 12, 14, 4, 31)) == true)
        #expect(reopened.isStale(.tokaido, now: jst(2026, 12, 14, 4, 25)) == true)
    }
}
