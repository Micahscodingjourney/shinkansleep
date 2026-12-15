//
//  SnoozePolicyTests.swift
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

private func at(_ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
    tokyo.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: hour, minute: minute, second: second))!
}

/// Wake 06:00, depart 07:05, prep 45 → latest safe wake on time is 06:20.
private func makePlan(prep: Int = 45) -> TrainPlan {
    TrainPlan(id: UUID(), label: "Test", line: .tohoku, departureStation: "Sendai",
              departureTime: DateComponents(hour: 7, minute: 5), weekdays: [],
              normalWakeTime: DateComponents(hour: 6, minute: 0), prepMinutes: prep,
              maxExtraSleepMinutes: 30, isEnabled: true)
}

private let onTime = WakeDecision(wakeAt: at(6, 0), extraSleepMinutes: 0, reason: .onTime)

private func offer(_ now: Date, decision: WakeDecision = onTime, prep: Int = 45, max: Int = 15) -> SnoozeOffer {
    SnoozePolicy.evaluate(plan: makePlan(prep: prep), decision: decision, now: now, calendar: tokyo,
                          maxSnoozeMinutes: max)
}

@Suite("Snooze policy")
struct SnoozePolicyTests {
    @Test func plentyOfRoomOffersTheMaximum() {
        #expect(offer(at(6, 0)) == .safe(minutes: 15))
    }

    @Test func roomIsRoundedDownToFiveMinutes() {
        // 06:08 → 12 min of room → 10.
        #expect(offer(at(6, 8)) == .safe(minutes: 10))
    }

    @Test func exactlyFiveMinutesOfRoomIsSafe() {
        #expect(offer(at(6, 15)) == .safe(minutes: 5))
    }

    @Test func underFiveMinutesIsUnsafe() {
        #expect(offer(at(6, 16)) == .unsafe(minutesToDeparture: 49))
    }

    @Test func pastLatestSafeWakeIsUnsafe() {
        let o = offer(at(6, 27))
        #expect(o == .unsafe(minutesToDeparture: 38))
        #expect(o.message == "No snooze, train in 38 min.")
        #expect(!o.isSafe)
    }

    @Test func afterDepartureClampsToZero() {
        #expect(offer(at(7, 30)) == .unsafe(minutesToDeparture: 0))
    }

    @Test func confirmedDelayGivesMoreRoom() {
        let delayed = WakeDecision(wakeAt: at(6, 25), extraSleepMinutes: 25, reason: .delayed(minutes: 25))
        // latest safe = 07:30 − 45 = 06:45 → 20 min of room, max 15.
        #expect(offer(at(6, 25), decision: delayed) == .safe(minutes: 15))
        #expect(offer(at(6, 25), decision: delayed, max: 30) == .safe(minutes: 20))
    }

    @Test func staleDataAssumesOnTime() {
        let stale = WakeDecision(wakeAt: at(6, 0), extraSleepMinutes: 0, reason: .stale)
        #expect(offer(at(6, 12), decision: stale) == .safe(minutes: 5))
    }

    @Test func zeroMaxNeverSnoozes() {
        #expect(offer(at(6, 0), max: 0) == .unsafe(minutesToDeparture: 65))
    }

    @Test func snoozeNeverPassesLatestSafeWake() {
        for minute in 0..<60 {
            let now = at(6, 0).addingTimeInterval(TimeInterval(minute * 60 + 17))
            if case .safe(let m) = offer(now, max: 90) {
                #expect(m % 5 == 0)
                #expect(now.addingTimeInterval(TimeInterval(m * 60)) <= at(6, 20))
            }
        }
    }
}
