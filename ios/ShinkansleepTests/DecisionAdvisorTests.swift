//
//  DecisionAdvisorTests.swift
//  ShinkansleepTests
//
//  Wave 1 (decide): DecisionAdvisor ranking, expected lateness, the "leave earlier" alarm
//  helpers (never later), the single-leg provider and the band notifier. Asia/Tokyo calendar.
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

private func leg(_ line: ShinkansenLine, _ dep: (Int, Int), _ arr: (Int, Int),
                 delay: DelayDistribution? = nil, transfer: Int = 4) -> OddsLeg {
    OddsLeg(line: line, scheduledDeparture: at(dep.0, dep.1), scheduledArrival: at(arr.0, arr.1),
            delay: delay ?? .fallback(line: line), minTransferMinutes: transfer)
}

/// Nozomi 12 min late into Shinagawa at 8:00, Yamanote out at 8:05 (4 min to change).
private func tightConnection() -> [OddsLeg] {
    [leg(.tokaido, (6, 30), (8, 0), delay: .known(line: .tokaido, delayMinutes: 12)),
     leg(.yamanote, (8, 5), (8, 20))]
}

private extension DecisionOption.Kind {
    var isLaterTrain: Bool {
        if case .laterTrain = self { return true }
        return false
    }

    var isLeaveEarlier: Bool {
        if case .leaveEarlier = self { return true }
        return false
    }
}

@Suite("DecisionAdvisor")
struct DecisionAdvisorTests {

    @Test func emptyLegsGiveNoOptions() {
        #expect(DecisionAdvisor.options(legs: [], deadline: nil, latenessWeight: 0.7, calendar: tokyo).isEmpty)
    }

    @Test func utilityFollowsTheFormula() {
        // U = −w·P(late)·60 − (1−w)·wait
        let u = DecisionAdvisor.utility(pOnTime: 0.8, waitMinutes: 10, weight: 0.7)
        #expect(abs(u - (-0.7 * 0.2 * 60 - 0.3 * 10)) < 1e-9)
        #expect(DecisionAdvisor.utility(pOnTime: 1, waitMinutes: 0, weight: 0.7) == 0)
        // Weight is clamped to 0...1.
        #expect(DecisionAdvisor.utility(pOnTime: 0.5, waitMinutes: 0, weight: 5)
                == DecisionAdvisor.utility(pOnTime: 0.5, waitMinutes: 0, weight: 1))
    }

    @Test func comfortableJourneyOnlyOffersStay() {
        let legs = [leg(.tohoku, (7, 5), (8, 40))]
        let options = DecisionAdvisor.options(legs: legs, deadline: at(9, 40), latenessWeight: 0.7, calendar: tokyo)
        #expect(options.count == 1)
        #expect(options[0].kind == .stay)
        #expect(options[0].pOnTime >= 0.9)
        #expect(options[0].why.contains("arriving by 9:40"))
    }

    @Test func tightConnectionPrefersLeavingEarlier() {
        let legs = tightConnection()
        let options = DecisionAdvisor.options(legs: legs, deadline: nil, latenessWeight: 0.7, calendar: tokyo)
        let stay = options.first { $0.kind == .stay }
        #expect(stay?.pOnTime == 0.1)
        #expect(options.first?.kind == .leaveEarlier(minutes: 10))
        #expect(options.first?.pOnTime == 1)
        #expect(options.first?.shiftedThroughLeg == 0)
        #expect(options.last?.kind == .stay)
        #expect(options.contains { $0.kind.isLaterTrain })
        // The why quotes the computed numbers only.
        #expect(stay?.why.contains("10% chance of making every connection") == true)
        #expect(stay?.why.contains("Weakest link: 5 min to change to the Yamanote Line (10%)") == true)
        #expect(stay?.why.contains("running 10–15 min late") == true)
        #expect(options.first?.why.hasPrefix("Leave 10 min earlier: 10% → 100%.") == true)
        // Sorted best first.
        #expect(zip(options, options.dropFirst()).allSatisfy { $0.utility >= $1.utility })
    }

    @Test func weightZeroMeansNeverWaitWeightOneMeansBestOdds() {
        let legs = tightConnection()
        let relaxed = DecisionAdvisor.options(legs: legs, deadline: nil, latenessWeight: 0, calendar: tokyo)
        #expect(relaxed.first?.kind == .stay)
        let strict = DecisionAdvisor.options(legs: legs, deadline: nil, latenessWeight: 1, calendar: tokyo)
        #expect(strict.first?.pOnTime == strict.map(\.pOnTime).max())
        #expect(strict.first?.kind != .stay)
    }

    @Test func noRoomMeansNoLeaveEarlier() {
        let options = DecisionAdvisor.options(legs: tightConnection(), deadline: nil, latenessWeight: 0.7,
                                              maxEarlierMinutes: 0, calendar: tokyo)
        #expect(!options.contains { $0.kind.isLeaveEarlier })
    }

    @Test func deadlineDrivesLeaveEarlierAndExpectedLateness() {
        // 25 min late, arrival exactly at the deadline.
        let legs = [leg(.tohoku, (7, 0), (8, 30), delay: .known(line: .tohoku, delayMinutes: 25))]
        let options = DecisionAdvisor.options(legs: legs, deadline: at(8, 30), latenessWeight: 0.7, calendar: tokyo)
        let stay = options.first { $0.kind == .stay }
        #expect(stay?.pOnTime == 0)
        #expect(stay?.expectedLateMinutes == 22)
        #expect(options.first?.kind == .leaveEarlier(minutes: 30))
        #expect(options.first?.pOnTime == 1)
        #expect(options.first?.expectedLateMinutes == 0)
        #expect(options.first?.why.contains("30 min to spare before 8:30") == true)
        // A single leg has no connection, so no later-train option.
        #expect(!options.contains { $0.kind.isLaterTrain })
    }

    @Test func laterTrainHelpsAHopelessConnection() {
        // 30-60 min late into a 5 min change; a later Shinkansen fixes it, leaving earlier is capped.
        let legs = [leg(.tokaido, (6, 0), (7, 0), delay: .known(line: .tokaido, delayMinutes: 40)),
                    leg(.sanyo, (7, 5), (9, 0))]
        let options = DecisionAdvisor.options(legs: legs, deadline: nil, latenessWeight: 0.7,
                                              maxEarlierMinutes: 5, calendar: tokyo)
        let later = options.first { $0.kind.isLaterTrain }
        #expect(later != nil)
        #expect((later?.pOnTime ?? 0) > (options.first { $0.kind == .stay }?.pOnTime ?? 1))
        #expect(later?.why.contains("Plan on a later Hikari") == true)
    }

    @Test func japaneseWhyHasTheSameNumbers() {
        let options = DecisionAdvisor.options(legs: tightConnection(), deadline: nil, latenessWeight: 0.7,
                                              calendar: tokyo, japanese: true)
        let stay = options.first { $0.kind == .stay }
        #expect(stay?.why.contains("10%") == true)
        #expect(stay?.why.contains("5分") == true)
    }

    @Test func expectedLateWithoutDeadlineCountsMissedConnections() {
        let legs = tightConnection()
        let odds = ConnectionOdds.compute(legs: legs, deadline: nil)
        #expect(DecisionAdvisor.expectedLateMinutes(legs: legs, odds: odds, deadline: nil, headwayMinutes: 5)
                == Int((0.9 * 5.0).rounded()))
    }

    @Test func needsAttentionOnLowOddsOrLiveDelay() {
        let calm = [leg(.tohoku, (7, 5), (8, 40))]
        #expect(!DecisionAdvisor.needsAttention(ConnectionOdds.compute(legs: calm, deadline: nil), legs: calm))
        let late = [leg(.tohoku, (7, 5), (8, 40), delay: .known(line: .tohoku, delayMinutes: 15))]
        #expect(DecisionAdvisor.needsAttention(ConnectionOdds.compute(legs: late, deadline: nil), legs: late))
        let small = [leg(.tohoku, (7, 5), (8, 40), delay: .known(line: .tohoku, delayMinutes: 2))]
        #expect(!DecisionAdvisor.needsAttention(ConnectionOdds.compute(legs: small, deadline: nil), legs: small))
        let tight = tightConnection()
        #expect(DecisionAdvisor.needsAttention(ConnectionOdds.compute(legs: tight, deadline: nil), legs: tight))
    }

    @Test func shiftedMovesOnlyTheRange() {
        let legs = tightConnection()
        let moved = DecisionAdvisor.shifted(legs, range: 0...0, minutes: -10)
        #expect(moved[0].scheduledDeparture == at(6, 20))
        #expect(moved[0].scheduledArrival == at(7, 50))
        #expect(moved[1] == legs[1])
    }

    @Test func suggestionText() {
        let option = DecisionOption(kind: .leaveEarlier(minutes: 10), pOnTime: 0.92, expectedLateMinutes: 0,
                                    waitMinutes: 10, utility: 0, why: "", shiftedThroughLeg: 0)
        #expect(DecisionAdvisor.suggestion(for: option) == "Leave 10 min earlier · 92%")
        #expect(DecisionAdvisor.suggestion(for: option, japanese: true) == "10分早く出発 · 92%")
        var stay = option
        stay.kind = .stay
        #expect(DecisionAdvisor.suggestion(for: stay) == nil)
    }

    @Test func storedWeightDefaultsAndClamps() {
        let defaults = UserDefaults(suiteName: "DecisionAdvisorTests.\(UUID().uuidString)")!
        #expect(DecisionAdvisor.storedLatenessWeight(defaults) == 0.7)
        defaults.set(1.5, forKey: DecisionAdvisor.latenessWeightKey)
        #expect(DecisionAdvisor.storedLatenessWeight(defaults) == 1)
        defaults.set(0.25, forKey: DecisionAdvisor.latenessWeightKey)
        #expect(DecisionAdvisor.storedLatenessWeight(defaults) == 0.25)
    }
}

@Suite("Leave earlier is never later")
struct LeaveEarlierAlarmTests {

    @Test func earlierWakeIsBeforeAlarmAndNormalWake() {
        // Alarm moved later to 6:20 by a delay; normal wake 6:00.
        let wake = DecisionAdvisor.earlierWake(alarmAt: at(6, 20), normalWake: at(6, 0), minutes: 10, calendar: tokyo)
        #expect(wake == at(5, 50))
        // Smart wake put the alarm at 5:53: anchor on it and round down.
        let smart = DecisionAdvisor.earlierWake(alarmAt: at(5, 53), normalWake: at(6, 0), minutes: 10, calendar: tokyo)
        #expect(smart == at(5, 40))
        for minutes in DecisionAdvisor.earlierCandidates {
            for alarm in [at(5, 47), at(6, 0), at(6, 33), nil] as [Date?] {
                let w = DecisionAdvisor.earlierWake(alarmAt: alarm, normalWake: at(6, 0), minutes: minutes, calendar: tokyo)
                #expect(w < at(6, 0))
                if let alarm { #expect(w < alarm) }
            }
        }
    }

    @Test func roomBeforeAndAfterTheAlarm() {
        // 2 h before the alarm: full 30 min, via the alarm.
        #expect(DecisionAdvisor.earlierRoom(now: at(4, 0), alarmAt: at(6, 0), normalWake: at(6, 0),
                                            firstDeparture: at(7, 5)) == EarlierRoom(minutes: 30, viaAlarm: true))
        // 20 min before: 20 − 5 lead − 4 rounding = 11 → 10.
        #expect(DecisionAdvisor.earlierRoom(now: at(5, 40), alarmAt: at(6, 0), normalWake: at(6, 0),
                                            firstDeparture: at(7, 5)) == EarlierRoom(minutes: 10, viaAlarm: true))
        // After the alarm, before departure: advice only.
        #expect(DecisionAdvisor.earlierRoom(now: at(6, 50), alarmAt: nil, normalWake: at(6, 0),
                                            firstDeparture: at(7, 5)) == EarlierRoom(minutes: 10, viaAlarm: false))
        // After departure: nothing.
        #expect(DecisionAdvisor.earlierRoom(now: at(7, 10), alarmAt: nil, normalWake: at(6, 0),
                                            firstDeparture: at(7, 5)).minutes == 0)
    }

    @Test func proposalFromRoomValidates() {
        let plan = TrainPlan.sample()
        let now = at(4, 0)
        let room = DecisionAdvisor.earlierRoom(now: now, alarmAt: at(6, 0), normalWake: at(6, 0), firstDeparture: at(7, 5))
        let wake = DecisionAdvisor.earlierWake(alarmAt: at(6, 0), normalWake: at(6, 0), minutes: room.minutes, calendar: tokyo)
        let parts = tokyo.dateComponents([.hour, .minute], from: wake)
        let action = ProposedAction.setOneOffWake(planID: plan.id, date: at(6, 0), hour: parts.hour!, minute: parts.minute!)
        #expect(action.validate(plans: [plan], now: now, calendar: tokyo) == .success(action))
    }
}

@Suite("SingleLegOddsProvider")
struct SingleLegOddsProviderTests {
    private func status(_ kind: LineStatusKind, delay: Int? = nil, fetchedAt: Date) -> LineStatus {
        LineStatus(line: .tohoku, kind: kind, delayMinutes: delay, message: nil, source: "mock", fetchedAt: fetchedAt)
    }

    @Test func buildsOneLegFromThePlan() throws {
        let plan = TrainPlan.sample()
        let journey = try #require(SingleLegOddsProvider().journey(
            for: plan, occurrence: at(6, 0), statuses: [:], distributions: [:], defaultRideMinutes: 90,
            now: at(4, 0), calendar: tokyo))
        #expect(journey.legs.count == 1)
        #expect(journey.deadline == nil)
        #expect(!journey.hasConnectionsOrDeadline)
        #expect(journey.legs[0].scheduledDeparture == at(7, 5))
        #expect(journey.legs[0].scheduledArrival == at(8, 35))
        #expect(journey.legs[0].delay.source == "fallback")
    }

    @Test func freshDelayIsKnownStaleIsIgnored() {
        let fresh = SingleLegOddsProvider.distribution(for: .tohoku, status: status(.delayed, delay: 25, fetchedAt: at(4, 0)),
                                                       forecast: nil, now: at(4, 5))
        #expect(fresh == .known(line: .tohoku, delayMinutes: 25))
        let stale = SingleLegOddsProvider.distribution(for: .tohoku, status: status(.delayed, delay: 25, fetchedAt: at(3, 0)),
                                                       forecast: nil, now: at(4, 5))
        #expect(stale == .fallback(line: .tohoku))
        let suspended = SingleLegOddsProvider.distribution(for: .tohoku, status: status(.suspended, fetchedAt: at(4, 0)),
                                                           forecast: nil, now: at(4, 1))
        #expect(suspended.probabilities.last == 1)
        let forecast = DelayDistribution(line: .tohoku, probabilities: [0.5, 0.5, 0, 0, 0, 0], source: "model")
        let normal = SingleLegOddsProvider.distribution(for: .tohoku, status: status(.normal, fetchedAt: at(4, 0)),
                                                        forecast: forecast, now: at(4, 1))
        #expect(normal == forecast)
    }
}

@Suite("OddsBandNotifier")
struct OddsBandNotifierTests {
    private let wake = at(6, 0)

    @Test func bands() {
        #expect(OddsBandNotifier.band(for: 0.62) == 6)
        #expect(OddsBandNotifier.band(for: 0.9) == 9)
        #expect(OddsBandNotifier.band(for: 1) == 10)
        #expect(OddsBandNotifier.band(for: 0) == 0)
    }

    @Test func quietBeforeTheNormalWake() {
        let v = OddsBandNotifier.evaluate(pOnTime: 0.6, state: nil, occurrence: wake, alarmAt: wake, now: at(3, 0))
        #expect(!v.notify)
        #expect(v.state.count == 0)
    }

    @Test func alarmAboutToRingEndsTheQuiet() {
        let v = OddsBandNotifier.evaluate(pOnTime: 0.6, state: nil, occurrence: wake, alarmAt: wake, now: at(5, 50))
        #expect(v.notify)
        #expect(v.previousBand == 10)
        #expect(v.band == 6)
    }

    @Test func allClearChangesAreNotNews() {
        let v = OddsBandNotifier.evaluate(pOnTime: 0.93, state: nil, occurrence: wake, alarmAt: wake, now: at(6, 30))
        #expect(!v.notify)
    }

    @Test func oneNotificationPerBandAndRateLimited() {
        let first = OddsBandNotifier.evaluate(pOnTime: 0.75, state: nil, occurrence: wake, alarmAt: nil, now: at(6, 30))
        #expect(first.notify)
        let same = OddsBandNotifier.evaluate(pOnTime: 0.71, state: first.state, occurrence: wake, alarmAt: nil, now: at(7, 0))
        #expect(!same.notify)
        let tooSoon = OddsBandNotifier.evaluate(pOnTime: 0.5, state: first.state, occurrence: wake, alarmAt: nil, now: at(6, 40))
        #expect(!tooSoon.notify)
        #expect(tooSoon.state == first.state)
        let later = OddsBandNotifier.evaluate(pOnTime: 0.5, state: first.state, occurrence: wake, alarmAt: nil, now: at(6, 50))
        #expect(later.notify)
        #expect(later.previousBand == 7)
        // Back to all clear is news once.
        let recovered = OddsBandNotifier.evaluate(pOnTime: 0.95, state: later.state, occurrence: wake, alarmAt: nil, now: at(7, 10))
        #expect(recovered.notify)
        #expect(recovered.state.count == 3)
    }

    @Test func newJourneyResetsTheState() {
        let old = OddsBandState(occurrence: at(6, 0).addingTimeInterval(-86_400), band: 5, lastNotifiedAt: at(5, 0), count: 6)
        let v = OddsBandNotifier.evaluate(pOnTime: 0.5, state: old, occurrence: wake, alarmAt: nil, now: at(6, 10))
        #expect(v.notify)
        #expect(v.previousBand == 10)
        #expect(v.state.count == 1)
    }
}
