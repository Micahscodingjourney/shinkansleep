//
//  NightBeforeTests.swift
//  ShinkansleepTests
//
//  Night-before rules for the journey Live Activity, the widget snapshot round trip,
//  and walking time. Asia/Tokyo calendar.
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

private func jst(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
    tokyo.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
}

/// Wake 06:30, depart 07:30, prep 45, cap 30.
private func makePlan() -> TrainPlan {
    TrainPlan(id: UUID(), label: "Commute", line: .tohoku, departureStation: "Sendai",
              departureTime: DateComponents(hour: 7, minute: 30),
              weekdays: TrainPlan.weekdaysMonToFri, normalWakeTime: DateComponents(hour: 6, minute: 30),
              prepMinutes: 45, maxExtraSleepMinutes: 30, isEnabled: true)
}

private func status(_ kind: LineStatusKind, _ delay: Int?, fetchedAt: Date) -> LineStatus {
    LineStatus(line: .tohoku, kind: kind, delayMinutes: delay, message: nil, source: "mock", fetchedAt: fetchedAt)
}

@Suite("NightBefore")
struct NightBeforeTests {
    @Test func showsWithinTenHoursOfTheAlarm() {
        let alarm = jst(15, 6, 30)
        #expect(NightBefore.shouldShow(now: jst(14, 20, 31), nextAlarm: alarm, bedtime: nil, calendar: tokyo))
        #expect(!NightBefore.shouldShow(now: jst(14, 20, 29), nextAlarm: alarm, bedtime: nil, calendar: tokyo))
    }

    @Test func showsAfterBedtimeOnTheEveningBefore() {
        let alarm = jst(15, 6, 30)
        let bedtime = DateComponents(hour: 19, minute: 0)
        #expect(NightBefore.shouldShow(now: jst(14, 19, 5), nextAlarm: alarm, bedtime: bedtime, calendar: tokyo))
        #expect(!NightBefore.shouldShow(now: jst(14, 18, 55), nextAlarm: alarm, bedtime: bedtime, calendar: tokyo))
    }

    @Test func bedtimeMoreThanSixteenHoursAheadIsIgnored() {
        // Bedtime 13:00 is 17.5 h before a 06:30 alarm: too early to count.
        #expect(NightBefore.lastBedtime(before: jst(15, 6, 30), bedtime: DateComponents(hour: 13, minute: 0),
                                        calendar: tokyo) == nil)
    }

    @Test func hidesLongAfterTheAlarm() {
        #expect(!NightBefore.shouldShow(now: jst(15, 11, 0), nextAlarm: jst(15, 6, 30), bedtime: nil, calendar: tokyo))
    }

    @Test func forecastAssumesTheCurrentDelayHolds() {
        let plan = makePlan()
        // A 20 min delay reported at 23:00 the night before (stale by morning).
        let night = status(.delayed, 20, fetchedAt: jst(14, 23, 0))
        let forecast = NightBefore.forecast(plan: plan, status: night, occurrence: jst(15, 6, 30), calendar: tokyo)
        #expect(forecast.wakeAt == jst(15, 6, 50))
        #expect(forecast.extraSleepMinutes == 20)

        let current = WakePlanner.decide(plan: plan, status: night, on: jst(15, 6, 30), now: jst(14, 23, 30), calendar: tokyo)
        #expect(current.wakeAt == jst(15, 6, 30))
        #expect(NightBefore.note(plan: plan, current: current, forecast: forecast, calendar: tokyo)
                == "Alarm 6:30, may shift to 6:50 if delays hold")
    }

    @Test func forecastNeverExceedsTheCap() {
        let plan = makePlan()
        let night = status(.delayed, 70, fetchedAt: jst(14, 23, 0))
        let forecast = NightBefore.forecast(plan: plan, status: night, occurrence: jst(15, 6, 30), calendar: tokyo)
        #expect(forecast.extraSleepMinutes == 30)
    }

    @Test func onTimeNote() {
        let plan = makePlan()
        let decision = WakeDecision(wakeAt: jst(15, 6, 30), extraSleepMinutes: 0, reason: .onTime)
        let forecast = NightBefore.forecast(plan: plan, status: status(.normal, nil, fetchedAt: jst(14, 23, 0)),
                                            occurrence: jst(15, 6, 30), calendar: tokyo)
        #expect(forecast.wakeAt == jst(15, 6, 30))
        #expect(NightBefore.note(plan: plan, current: decision, forecast: forecast, calendar: tokyo)
                == "Alarm 6:30 · moves later only on a confirmed delay")
    }

    @Test func suspendedNoteKeepsTheNormalTime() {
        let plan = makePlan()
        let decision = WakeDecision(wakeAt: jst(15, 6, 30), extraSleepMinutes: 0, reason: .suspended)
        let note = NightBefore.note(plan: plan, current: decision, forecast: decision, calendar: tokyo)
        #expect(note.hasPrefix("Alarm 6:30"))
        #expect(note.contains("suspended"))
    }

    @Test func walkingMinutes() {
        #expect(NightBefore.walkMinutes(straightLineMetres: 800) == 13)
        #expect(NightBefore.walkMinutes(straightLineMetres: 0) == 1)
        #expect(NightBefore.walkMinutes(straightLineMetres: 1_000_000) == 180)
    }

    @Test func leaveAtUsesTheJourneyTimeline() {
        let plan = makePlan()
        let decision = WakeDecision(wakeAt: jst(15, 6, 30), extraSleepMinutes: 0, reason: .onTime)
        // Departure 07:30, platform 5 min before, walk 15 → leave 07:10.
        #expect(NightBefore.leaveAt(plan: plan, decision: decision, walkMinutes: 15, calendar: tokyo) == jst(15, 7, 10))
    }

    @Test func journeyEndsAfterTheRide() {
        let plan = makePlan()
        let decision = WakeDecision(wakeAt: jst(15, 6, 45), extraSleepMinutes: 15, reason: .delayed(minutes: 15))
        #expect(NightBefore.journeyEnd(plan: plan, decision: decision, rideMinutes: 90, calendar: tokyo) == jst(15, 9, 15))
    }
}

@Suite("WidgetSnapshot")
struct WidgetSnapshotTests {
    @Test func decisionRoundTrip() {
        let reasons: [WakeDecision.Reason] = [.onTime, .delayed(minutes: 25), .suspended, .noData, .stale, .belowThreshold, .capped]
        for reason in reasons {
            let decision = WakeDecision(wakeAt: jst(15, 6, 50), extraSleepMinutes: 20, reason: reason)
            #expect(SharedDecision(decision).wakeDecision == decision)
        }
    }

    @Test func snapshotCodableRoundTrip() throws {
        let plan = makePlan()
        let decision = WakeDecision(wakeAt: jst(15, 6, 50), extraSleepMinutes: 20, reason: .delayed(minutes: 25))
        let snapshot = WidgetSnapshot(
            generatedAt: jst(14, 23, 0),
            plans: [SharedPlanEntry(plan: plan, decision: SharedDecision(decision, explanation: "x"),
                                    alarmAt: jst(15, 6, 50), normalWakeAt: jst(15, 6, 30))],
            statuses: [status(.delayed, 25, fetchedAt: jst(14, 23, 0))],
            liveryID: "sakuraPink", walkMinutes: 12
        )
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: data)
        #expect(decoded == snapshot)
        #expect(decoded.nextAlarm(after: jst(14, 23, 0))?.plan.id == plan.id)
        #expect(decoded.nextAlarm(after: jst(15, 7, 0)) == nil)
        #expect(decoded.watchedLines == [.tohoku])
    }

    @Test func oldStatusesShowAsUnknown() {
        let snapshot = WidgetSnapshot(generatedAt: jst(14, 23, 0), plans: [],
                                      statuses: [status(.delayed, 25, fetchedAt: jst(14, 23, 0))])
        #expect(snapshot.displayStatus(for: .tohoku, now: jst(14, 23, 20))?.kind == .delayed)
        #expect(snapshot.displayStatus(for: .tohoku, now: jst(15, 1, 0))?.kind == .unknown)
        #expect(PlatformCopy.statusShort(snapshot.displayStatus(for: .tohoku, now: jst(14, 23, 1))) == "+25 min")
    }
}
