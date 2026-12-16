//
//  JourneyTests.swift
//  ShinkansleepTests
//
//  JourneyTimeline phases, countdown, progress and milestones. Asia/Tokyo calendar.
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

private func jst(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
    tokyo.date(from: DateComponents(year: year, month: month, day: day,
                                    hour: hour, minute: minute, second: second))!
}

private func at(_ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
    jst(2026, 12, 14, hour, minute, second)
}

/// Wake 06:00, depart 07:05, prep 45.
private func makePlan(departure: (Int, Int) = (7, 5)) -> TrainPlan {
    TrainPlan(id: UUID(), label: "Test", line: .tohoku, departureStation: "Sendai",
              departureTime: DateComponents(hour: departure.0, minute: departure.1),
              weekdays: TrainPlan.weekdaysMonToFri, normalWakeTime: DateComponents(hour: 6, minute: 0),
              prepMinutes: 45, maxExtraSleepMinutes: 30, isEnabled: true)
}

private let onTime = WakeDecision(wakeAt: at(6, 0), extraSleepMinutes: 0, reason: .onTime)

private func snapshot(_ now: Date, decision: WakeDecision = onTime, walk: Int = 10) -> JourneySnapshot {
    JourneyTimeline.compute(plan: makePlan(), decision: decision, now: now, calendar: tokyo, walkMinutes: walk)
}

@Suite("Journey timeline")
struct JourneyTimelineTests {
    @Test func sleepingBeforeTheWakeWindow() {
        let s = snapshot(at(5, 0))
        #expect(s.phase == .sleeping)
        #expect(s.nextMilestone == JourneyMilestone(phase: .wakeWindow, at: at(5, 30), title: "Wake window"))
        #expect(s.minutesToDeparture == 125)
        #expect(s.progress == 0)
    }

    @Test func wakeWindowIsTheHalfHourBeforeTheAlarm() {
        let s = snapshot(at(5, 45))
        #expect(s.phase == .wakeWindow)
        #expect(s.nextMilestone?.phase == .gettingReady)
        #expect(s.nextMilestone?.at == at(6, 0))
    }

    @Test func gettingReadyAfterTheAlarm() {
        let s = snapshot(at(6, 30))
        #expect(s.phase == .gettingReady)
        #expect(s.nextMilestone == JourneyMilestone(phase: .walkingToStation, at: at(6, 50), title: "Leave home"))
        #expect(abs(s.progress - 30.0 / 65.0) < 1e-9)
    }

    @Test func alarmInstantStartsGettingReady() {
        #expect(snapshot(at(6, 0)).phase == .gettingReady)
    }

    @Test func walkingToTheStation() {
        let s = snapshot(at(6, 55))
        #expect(s.phase == .walkingToStation)
        #expect(s.nextMilestone?.phase == .onPlatform)
        #expect(s.nextMilestone?.at == at(7, 0))
    }

    @Test func onThePlatformCountsDown() {
        let s = snapshot(at(7, 2))
        #expect(s.phase == .onPlatform)
        #expect(s.minutesToDeparture == 3)
    }

    @Test func partialMinutesRoundUp() {
        #expect(snapshot(at(7, 4, 30)).minutesToDeparture == 1)
    }

    @Test func onboardAfterDeparture() {
        let s = snapshot(at(7, 50))
        #expect(s.phase == .onboard)
        #expect(s.minutesToDeparture == 0)
        #expect(s.progress == 1)
        #expect(abs(s.rideProgress - 45.0 / 90.0) < 1e-9)
        #expect(s.nextMilestone?.phase == .arrived)
        #expect(s.expectedArrival == at(8, 35))
    }

    @Test func arrivedHasNoNextMilestone() {
        let s = snapshot(at(9, 0))
        #expect(s.phase == .arrived)
        #expect(s.nextMilestone == nil)
        #expect(s.rideProgress == 1)
    }

    @Test func confirmedDelayMovesDeparture() {
        let delayed = WakeDecision(wakeAt: at(6, 25), extraSleepMinutes: 25, reason: .delayed(minutes: 25))
        let s = snapshot(at(7, 10), decision: delayed)
        #expect(s.expectedDeparture == at(7, 30))
        #expect(s.minutesToDeparture == 20)
        #expect(s.phase == .gettingReady)   // leave home at 07:15
        #expect(s.nextMilestone?.at == at(7, 15))
    }

    @Test func cappedDecisionAssumesOnlyTheGrantedMinutes() {
        let capped = WakeDecision(wakeAt: at(6, 30), extraSleepMinutes: 30, reason: .capped)
        #expect(snapshot(at(7, 0), decision: capped).expectedDeparture == at(7, 35))
    }

    @Test func noDataUsesScheduledDeparture() {
        let noData = WakeDecision(wakeAt: at(6, 0), extraSleepMinutes: 0, reason: .noData)
        #expect(snapshot(at(6, 0), decision: noData).expectedDeparture == at(7, 5))
    }

    @Test func milestonesAreOrderedAndNeverBeforeTheAlarm() {
        // Walk longer than the whole morning: leave-home clamps to the alarm.
        let s = snapshot(at(6, 0), walk: 120)
        let times = s.milestones.map(\.at)
        #expect(times == times.sorted())
        #expect(s.milestones[2].at == at(6, 0))
        #expect(s.phase == .walkingToStation)
    }

    @Test func phasesAreComparable() {
        #expect(JourneyPhase.sleeping < .arrived)
        #expect(JourneyPhase.onPlatform > .walkingToStation)
    }

    @Test func fractionHandlesZeroSpan() {
        #expect(JourneyTimeline.fraction(at(6, 0), from: at(6, 0), to: at(6, 0)) == 1)
        #expect(JourneyTimeline.fraction(at(5, 0), from: at(6, 0), to: at(6, 0)) == 0)
    }

    @Test func latestSafeWakeHelper() {
        let delayed = WakeDecision(wakeAt: at(6, 25), extraSleepMinutes: 25, reason: .delayed(minutes: 25))
        #expect(WakePlanner.latestSafeWake(plan: makePlan(), decision: delayed, calendar: tokyo) == at(6, 45))
        #expect(WakePlanner.normalWake(for: delayed) == at(6, 0))
    }
}
