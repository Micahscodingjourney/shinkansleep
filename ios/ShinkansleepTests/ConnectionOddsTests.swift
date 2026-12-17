//
//  ConnectionOddsTests.swift
//  ShinkansleepTests
//
//  Wave 1 (docs/WAVE1.md §2-3): DelayDistribution, ConnectionOdds, TripOdds, the
//  /v1/delay-distribution wire shape and the distribution cache.
//  Expected numbers were worked out by hand from the bin representatives
//  [2, 7, 12, 22, 45, 75] and the fallback [0.80, 0.10, 0.04, 0.03, 0.02, 0.01].
//

import Foundation
import Testing
@testable import Shinkansleep

private let oddsTokyo: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
    calendar.locale = Locale(identifier: "en_US_POSIX")
    return calendar
}()

private func oddsJST(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
    oddsTokyo.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

/// 07:00 on Monday 2026-12-14 plus `minutes`.
private func t(_ minutes: Int) -> Date {
    oddsJST(2026, 12, 14, 7, 0).addingTimeInterval(TimeInterval(minutes * 60))
}

private func leg(_ line: ShinkansenLine, departs: Int, arrives: Int,
                 delay: DelayDistribution? = nil, transfer: Int = 4) -> OddsLeg {
    OddsLeg(line: line, scheduledDeparture: t(departs), scheduledArrival: t(arrives),
            delay: delay ?? .fallback(line: line), minTransferMinutes: transfer)
}

// MARK: - DelayDistribution

@Suite("DelayDistribution")
struct DelayDistributionTests {
    @Test func normalizesAndCleansProbabilities() {
        let d = DelayDistribution(line: .tohoku, probabilities: [2, 2, -1, .nan, 0, 0], source: "model")
        #expect(d.probabilities == [0.5, 0.5, 0, 0, 0, 0])
    }

    @Test func padsShortAndTrimsLongInput() {
        #expect(DelayDistribution(line: .tohoku, probabilities: [1], source: "x").probabilities == [1, 0, 0, 0, 0, 0])
        #expect(DelayDistribution(line: .tohoku, probabilities: [0, 0, 0, 0, 0, 0, 5], source: "x").probabilities
                == [1, 0, 0, 0, 0, 0])
    }

    @Test func allZeroMeansOnTime() {
        let d = DelayDistribution(line: .tohoku, probabilities: [0, 0, 0, 0, 0, 0], source: "x")
        #expect(d.probabilities == [1, 0, 0, 0, 0, 0])
    }

    @Test func binsFollowLowerEdges() {
        #expect(DelayDistribution.bin(forMinutes: -3) == 0)
        #expect(DelayDistribution.bin(forMinutes: 0) == 0)
        #expect(DelayDistribution.bin(forMinutes: 4) == 0)
        #expect(DelayDistribution.bin(forMinutes: 5) == 1)
        #expect(DelayDistribution.bin(forMinutes: 14) == 2)
        #expect(DelayDistribution.bin(forMinutes: 15) == 3)
        #expect(DelayDistribution.bin(forMinutes: 59) == 4)
        #expect(DelayDistribution.bin(forMinutes: 60) == 5)
        #expect(DelayDistribution.bin(forMinutes: 500) == 5)
    }

    @Test func knownDelayIsAPointMassWithExactMinutes() {
        let d = DelayDistribution.known(line: .tokaido, delayMinutes: 25)
        #expect(d.probabilities == [0, 0, 0, 1, 0, 0])
        #expect(d.exactMinutes == 25)
        #expect(d.source == "live")
        #expect(d.probability(atLeast: 25) == 1)
        #expect(d.probability(atLeast: 26) == 0)
        #expect(d.expectedMinutes == 25)
    }

    @Test func fallbackIsMostlyOnTime() {
        let d = DelayDistribution.fallback(line: .yamanote)
        #expect(d.source == "fallback")
        #expect(abs(d.probabilities.reduce(0, +) - 1) < 1e-9)
        #expect(abs(d.probabilities[0] - 0.8) < 1e-9)
        #expect(abs(d.expectedMinutes - 5.09) < 1e-9)
    }

    @Test func probabilityAtLeast() {
        let d = DelayDistribution.fallback(line: .tohoku)
        #expect(d.probability(atLeast: 0) == 1)
        #expect(abs(d.probability(atLeast: 5) - 0.20) < 1e-9)
        #expect(abs(d.probability(atLeast: 60) - 0.01) < 1e-9)
        // Partial bin [10,15): 0.04 · 4/5 + everything from 15 up.
        #expect(abs(d.probability(atLeast: 11) - (0.04 * 0.8 + 0.06)) < 1e-9)
        // The open last bin always counts fully.
        #expect(abs(d.probability(atLeast: 500) - 0.01) < 1e-9)
    }

    @Test func decodesWithoutExactMinutes() throws {
        let json = #"{"line":"tohoku","probabilities":[1,0,0,0,0,0],"source":"model","coverage":0.9}"#
        let d = try JSONDecoder().decode(DelayDistribution.self, from: Data(json.utf8))
        #expect(d.exactMinutes == nil)
        #expect(d.coverage == 0.9)
    }
}

// MARK: - ConnectionOdds

@Suite("ConnectionOdds")
struct ConnectionOddsTests {
    @Test func noLegsIsCertain() {
        let odds = ConnectionOdds.compute(legs: [], deadline: nil)
        #expect(odds.pOnTime == 1)
        #expect(odds.legs.isEmpty)
        #expect(odds.weakestLeg == nil)
        #expect(odds.expectedArrivalDelayMinutes == 0)
    }

    @Test func singleLegWithoutDeadlineIsCertain() {
        let odds = ConnectionOdds.compute(legs: [leg(.tohoku, departs: 0, arrives: 90)], deadline: nil)
        #expect(odds.pOnTime == 1)
        #expect(odds.legs == [LegOdds(line: .tohoku, pMakeConnection: 1, slackMinutes: nil)])
        #expect(odds.weakestLeg == nil)
        #expect(odds.expectedArrivalDelayMinutes == 5)
    }

    @Test func fallbackConnectionWithSixMinutesMargin() {
        // Slack 10, transfer 4 → margin 6. P(rep_a − rep_b ≤ 6) = 0.9105.
        let odds = ConnectionOdds.compute(legs: [leg(.tohoku, departs: 0, arrives: 90),
                                                 leg(.yamanote, departs: 100, arrives: 120)],
                                          deadline: nil)
        #expect(odds.legs.count == 2)
        #expect(odds.legs[0].slackMinutes == 10)
        #expect(odds.legs[0].pMakeConnection == 0.91)
        #expect(odds.legs[1] == LegOdds(line: .yamanote, pMakeConnection: 1, slackMinutes: nil))
        #expect(odds.pOnTime == 0.91)
        #expect(odds.weakestLeg == 0)
    }

    @Test func zeroMarginAndNegativeMargin() {
        let tight = ConnectionOdds.compute(legs: [leg(.tohoku, departs: 0, arrives: 90),
                                                  leg(.yamanote, departs: 94, arrives: 120)],
                                           deadline: nil)
        #expect(tight.legs[0].pMakeConnection == 0.83) // 0.8265
        let impossible = ConnectionOdds.compute(legs: [leg(.tohoku, departs: 0, arrives: 90),
                                                       leg(.yamanote, departs: 93, arrives: 120)],
                                                deadline: nil)
        #expect(impossible.legs[0].pMakeConnection == 0.17) // 0.1735: only if the next train is late too
    }

    @Test func deadlineMultipliesIn() {
        // Connection 0.9105 × arrival P(delay ≤ 10) = 0.908 → 0.8267.
        let odds = ConnectionOdds.compute(legs: [leg(.tohoku, departs: 0, arrives: 90),
                                                 leg(.yamanote, departs: 100, arrives: 120)],
                                          deadline: t(130))
        #expect(odds.pOnTime == 0.83)
        #expect(odds.expectedArrivalDelayMinutes == 5)
    }

    @Test func deadlineBeforeArrivalIsHopeless() {
        let odds = ConnectionOdds.compute(legs: [leg(.tohoku, departs: 0, arrives: 90)], deadline: t(89))
        #expect(odds.pOnTime == 0)
    }

    @Test func deadlineExactlyAtArrivalNeedsAnOnTimeTrain() {
        // buffer 0 → P(delay < 1) = 0.8 · 1/5 = 0.16.
        let odds = ConnectionOdds.compute(legs: [leg(.tohoku, departs: 0, arrives: 90)], deadline: t(90))
        #expect(odds.pOnTime == 0.16)
    }

    @Test func confirmedDelayUsesExactMinutesNotTheBinMidpoint() {
        // +25 confirmed on the first train, next train on time (confirmed 0), margin 23.
        // With the [15,30) midpoint (22) this would look safe; 25 > 23 means a miss.
        let odds = ConnectionOdds.compute(
            legs: [leg(.tokaido, departs: 0, arrives: 60, delay: .known(line: .tokaido, delayMinutes: 25)),
                   leg(.yamanote, departs: 87, arrives: 100, delay: .known(line: .yamanote, delayMinutes: 0))],
            deadline: nil)
        #expect(odds.legs[0].pMakeConnection == 0)
        #expect(odds.pOnTime == 0)
        #expect(odds.weakestLeg == 0)
    }

    @Test func confirmedDelayWithinMarginHolds() {
        let odds = ConnectionOdds.compute(
            legs: [leg(.tokaido, departs: 0, arrives: 60, delay: .known(line: .tokaido, delayMinutes: 12)),
                   leg(.yamanote, departs: 80, arrives: 100, delay: .known(line: .yamanote, delayMinutes: 0))],
            deadline: t(100 + 15))
        #expect(odds.legs[0].pMakeConnection == 1)
        #expect(odds.pOnTime == 1)
        #expect(odds.weakestLeg == nil)
        #expect(odds.expectedArrivalDelayMinutes == 0)
    }

    @Test func lateNextTrainHelps() {
        // First train +12, next train +12 too: still connects with a 6 min margin.
        let odds = ConnectionOdds.compute(
            legs: [leg(.tokaido, departs: 0, arrives: 60, delay: .known(line: .tokaido, delayMinutes: 12)),
                   leg(.yamanote, departs: 70, arrives: 90, delay: .known(line: .yamanote, delayMinutes: 12))],
            deadline: nil)
        #expect(odds.legs[0].pMakeConnection == 1)
    }

    @Test func productUsesUnroundedLegProbabilities() {
        // Three fallback connections at margin 0: 0.8265³ = 0.5646 → 0.56. Multiplying the
        // rounded 0.83 per leg would give 0.5718 → 0.57.
        let odds = ConnectionOdds.compute(legs: [leg(.tohoku, departs: 0, arrives: 30),
                                                 leg(.yamanote, departs: 34, arrives: 60),
                                                 leg(.metroGinza, departs: 64, arrives: 80),
                                                 leg(.toeiOedo, departs: 84, arrives: 100)],
                                          deadline: nil)
        #expect(odds.legs.map(\.pMakeConnection) == [0.83, 0.83, 0.83, 1])
        #expect(odds.pOnTime == 0.56)
    }

    @Test func weakestLegIsTheLowest() {
        let odds = ConnectionOdds.compute(legs: [leg(.tohoku, departs: 0, arrives: 30),
                                                 leg(.yamanote, departs: 60, arrives: 70),
                                                 leg(.metroGinza, departs: 74, arrives: 80)],
                                          deadline: nil)
        #expect(odds.legs[0].pMakeConnection > 0.95)
        #expect(odds.weakestLeg == 1)
    }

    @Test func probabilitiesStayInRange() {
        let odds = ConnectionOdds.compute(legs: [leg(.tohoku, departs: 0, arrives: 30),
                                                 leg(.yamanote, departs: 300, arrives: 320)],
                                          deadline: t(10_000))
        // The open last bin (60+ or suspended) never "arrives in time", however late the deadline.
        #expect(odds.pOnTime == 0.99)
        #expect(odds.legs[0].pMakeConnection == 1)
    }
}

// MARK: - TripOdds

private func tripPlan(transfers: [PlanLeg] = [], firstRide: Int? = 95, arriveBy: DateComponents? = nil) -> TrainPlan {
    var plan = TrainPlan(id: UUID(), label: "Trip", line: .tokaido, departureStation: "Shinagawa",
                         departureTime: DateComponents(hour: 7, minute: 0), weekdays: TrainPlan.weekdaysMonToFri,
                         normalWakeTime: DateComponents(hour: 6, minute: 0), prepMinutes: 45,
                         maxExtraSleepMinutes: 30, isEnabled: true, arrivalStation: "Kyoto")
    plan.transfers = transfers
    plan.firstLegRideMinutes = firstRide
    plan.arriveBy = arriveBy
    return plan
}

private let kyotoLeg = PlanLeg(line: .sanyo, fromStation: "Shin-Osaka",
                               departureTime: DateComponents(hour: 8, minute: 45), rideMinutes: 30,
                               minTransferMinutes: 6)

private func liveStatus(_ line: ShinkansenLine, _ kind: LineStatusKind, delay: Int? = nil,
                        fetchedAt: Date = oddsJST(2026, 12, 14, 6, 30)) -> LineStatus {
    LineStatus(line: line, kind: kind, delayMinutes: delay, message: nil, source: "mock", fetchedAt: fetchedAt)
}

@Suite("TripOdds")
struct TripOddsTests {
    private let monday = oddsJST(2026, 12, 14, 0, 0)

    @Test func singleLegWithoutDeadlineHasNoOdds() {
        let odds = TripOdds.odds(for: tripPlan(), on: monday, distributions: [:], statuses: [:], calendar: oddsTokyo)
        #expect(odds == nil)
    }

    @Test func singleLegDeadlineNeedsRideTime() {
        let plan = tripPlan(firstRide: nil, arriveBy: DateComponents(hour: 9, minute: 0))
        #expect(TripOdds.odds(for: plan, on: monday, distributions: [:], statuses: [:], calendar: oddsTokyo) == nil)
    }

    @Test func singleLegWithDeadline() throws {
        // 07:00 + 95 = 08:35, deadline 08:45 → buffer 10 → 0.908.
        let plan = tripPlan(arriveBy: DateComponents(hour: 8, minute: 45))
        let odds = try #require(TripOdds.odds(for: plan, on: monday, distributions: [:], statuses: [:],
                                              calendar: oddsTokyo))
        #expect(odds.pOnTime == 0.91)
        #expect(odds.legs.count == 1)
    }

    @Test func legsResolveTimes() {
        let legs = TripOdds.legs(for: tripPlan(transfers: [kyotoLeg]), on: monday,
                                 distributions: [:], statuses: [:], calendar: oddsTokyo)
        #expect(legs.count == 2)
        #expect(legs[0].line == .tokaido)
        #expect(legs[0].scheduledDeparture == oddsJST(2026, 12, 14, 7, 0))
        #expect(legs[0].scheduledArrival == oddsJST(2026, 12, 14, 8, 35))
        #expect(legs[0].minTransferMinutes == 6) // the walk onto the next leg
        #expect(legs[1].line == .sanyo)
        #expect(legs[1].scheduledDeparture == oddsJST(2026, 12, 14, 8, 45))
        #expect(legs[1].scheduledArrival == oddsJST(2026, 12, 14, 9, 15))
        #expect(legs[1].minTransferMinutes == 0)
        #expect(legs.allSatisfy { $0.delay.source == "fallback" })
    }

    @Test func legPastMidnightRollsToNextDay() {
        var plan = tripPlan(transfers: [PlanLeg(line: .yamanote, fromStation: "Tokyo",
                                                departureTime: DateComponents(hour: 0, minute: 20), rideMinutes: 10)])
        plan.departureTime = DateComponents(hour: 23, minute: 30)
        plan.normalWakeTime = DateComponents(hour: 22, minute: 30)
        plan.firstLegRideMinutes = 40
        let legs = TripOdds.legs(for: plan, on: monday, distributions: [:], statuses: [:], calendar: oddsTokyo)
        #expect(legs[0].scheduledDeparture == oddsJST(2026, 12, 14, 23, 30))
        #expect(legs[1].scheduledDeparture == oddsJST(2026, 12, 15, 0, 20))
    }

    @Test func unknownFirstRideAssumesATightConnection() {
        let legs = TripOdds.legs(for: tripPlan(transfers: [kyotoLeg], firstRide: nil), on: monday,
                                 distributions: [:], statuses: [:], calendar: oddsTokyo)
        // 08:45 − 6 min transfer.
        #expect(legs[0].scheduledArrival == oddsJST(2026, 12, 14, 8, 39))
    }

    @Test func forecastIsUsedPerLine() {
        let forecast = DelayDistribution(line: .sanyo, probabilities: [0.5, 0.5, 0, 0, 0, 0], source: "model")
        let legs = TripOdds.legs(for: tripPlan(transfers: [kyotoLeg]), on: monday,
                                 distributions: [.sanyo: forecast], statuses: [:], calendar: oddsTokyo)
        #expect(legs[0].delay == .fallback(line: .tokaido))
        #expect(legs[1].delay == forecast)
    }

    @Test func confirmedLiveDelayBeatsForecast() {
        let forecast = DelayDistribution(line: .tokaido, probabilities: [1, 0, 0, 0, 0, 0], source: "model")
        let legs = TripOdds.legs(for: tripPlan(transfers: [kyotoLeg]), on: monday,
                                 distributions: [.tokaido: forecast],
                                 statuses: [.tokaido: liveStatus(.tokaido, .delayed, delay: 18)],
                                 calendar: oddsTokyo)
        #expect(legs[0].delay == .known(line: .tokaido, delayMinutes: 18))
    }

    @Test func suspensionIsTheWorstBin() {
        let legs = TripOdds.legs(for: tripPlan(transfers: [kyotoLeg]), on: monday, distributions: [:],
                                 statuses: [.sanyo: liveStatus(.sanyo, .suspended, fetchedAt: oddsJST(2026, 12, 14, 7, 30))],
                                 calendar: oddsTokyo)
        #expect(legs[1].delay.probabilities == [0, 0, 0, 0, 0, 1])
    }

    @Test func oldOrVagueNewsIsIgnored() {
        let forecast = DelayDistribution(line: .tokaido, probabilities: [0.9, 0.1, 0, 0, 0, 0], source: "model")
        // Fetched last night: too far from the 07:00 departure.
        let stale = TripOdds.legs(for: tripPlan(transfers: [kyotoLeg]), on: monday,
                                  distributions: [.tokaido: forecast],
                                  statuses: [.tokaido: liveStatus(.tokaido, .delayed, delay: 40,
                                                                  fetchedAt: oddsJST(2026, 12, 13, 22, 0))],
                                  calendar: oddsTokyo)
        #expect(stale[0].delay == forecast)
        // Delayed without a number and "normal" are not confirmed delays.
        let vague = TripOdds.legs(for: tripPlan(transfers: [kyotoLeg]), on: monday,
                                  distributions: [.tokaido: forecast],
                                  statuses: [.tokaido: liveStatus(.tokaido, .delayed)], calendar: oddsTokyo)
        #expect(vague[0].delay == forecast)
    }

    @Test func multiLegOddsFlagTheTightChange() throws {
        // 08:35 arrival, 08:45 departure, 6 min walk → margin 4.
        let plan = tripPlan(transfers: [kyotoLeg], arriveBy: DateComponents(hour: 9, minute: 30))
        let odds = try #require(TripOdds.odds(for: plan, on: monday, distributions: [:], statuses: [:],
                                              calendar: oddsTokyo))
        #expect(odds.legs.count == 2)
        #expect(odds.legs[0].slackMinutes == 10)
        #expect(odds.weakestLeg == 0)
        #expect(odds.pOnTime < odds.legs[0].pMakeConnection)
    }

    @Test func liveDelayBreaksTheConnection() throws {
        let plan = tripPlan(transfers: [kyotoLeg])
        let odds = try #require(TripOdds.odds(
            for: plan, on: monday, distributions: [:],
            statuses: [.tokaido: liveStatus(.tokaido, .delayed, delay: 30),
                       .sanyo: liveStatus(.sanyo, .normal)],
            calendar: oddsTokyo))
        // +30 against a 4 min margin; the Sanyo leg would have to be 26+ min late too.
        #expect(odds.legs[0].pMakeConnection < 0.1)
    }

    @Test func deadlineRollsPastMidnight() throws {
        var plan = tripPlan(firstRide: 60, arriveBy: DateComponents(hour: 0, minute: 45))
        plan.departureTime = DateComponents(hour: 23, minute: 30)
        plan.normalWakeTime = DateComponents(hour: 22, minute: 30)
        let odds = try #require(TripOdds.odds(for: plan, on: monday, distributions: [:], statuses: [:],
                                              calendar: oddsTokyo))
        // Arrives 00:30, deadline 00:45 the next day → buffer 15 → 1 − P(≥16).
        #expect(odds.pOnTime > 0.9)
    }
}

// MARK: - Wire and cache

@Suite("Delay distribution wire + cache")
struct DistributionWireTests {
    private let body = """
    {"line":"tokaido","at":"2026-12-14T22:00:00Z","bins":[0,5,10,15,30,60],
     "probabilities":[0.7,0.15,0.06,0.05,0.03,0.01],"source":"model","coverage":0.9,
     "modelVersion":"ordinal-2026-12-14","generatedAt":"2026-12-14T21:59:00Z"}
    """

    @Test func parsesTheSpecShape() throws {
        let d = try #require(DelayDistributionWire.parse(Data(body.utf8), expecting: .tokaido))
        #expect(d.line == .tokaido)
        #expect(d.source == "model")
        #expect(d.coverage == 0.9)
        #expect(abs(d.probabilities[0] - 0.7) < 1e-9)
    }

    @Test func nullCoverageIsFine() throws {
        let json = body.replacingOccurrences(of: "\"coverage\":0.9", with: "\"coverage\":null")
        let d = try #require(DelayDistributionWire.parse(Data(json.utf8), expecting: .tokaido))
        #expect(d.coverage == nil)
    }

    @Test func rejectsWhatBreaksTheContract() {
        #expect(DelayDistributionWire.parse(Data(body.utf8), expecting: .tohoku) == nil)
        let bins = body.replacingOccurrences(of: "[0,5,10,15,30,60]", with: "[0,10,20,30,60,90]")
        #expect(DelayDistributionWire.parse(Data(bins.utf8), expecting: .tokaido) == nil)
        let short = body.replacingOccurrences(of: "[0.7,0.15,0.06,0.05,0.03,0.01]", with: "[0.7,0.3]")
        #expect(DelayDistributionWire.parse(Data(short.utf8), expecting: .tokaido) == nil)
        let negative = body.replacingOccurrences(of: "[0.7,0.15,0.06,0.05,0.03,0.01]", with: "[0.7,-0.15,0,0,0,0]")
        #expect(DelayDistributionWire.parse(Data(negative.utf8), expecting: .tokaido) == nil)
        #expect(DelayDistributionWire.parse(Data(#"{"error":"unsupported_line"}"#.utf8), expecting: .tokaido) == nil)
        #expect(DelayDistributionWire.parse(Data("not json".utf8), expecting: .tokaido) == nil)
    }

    @Test func cacheServesNearbyFreshEntriesAndFallsBack() {
        var cache = DistributionCache()
        let at = oddsJST(2026, 12, 15, 7, 0)
        let now = oddsJST(2026, 12, 14, 22, 0)
        let model = DelayDistribution(line: .tokaido, probabilities: [0.5, 0.5, 0, 0, 0, 0], source: "model")
        #expect(cache.needsFetch(line: .tokaido, at: at, now: now))
        #expect(cache.distribution(for: .tokaido, at: at, now: now) == .fallback(line: .tokaido))

        cache.store(model, line: .tokaido, at: at, fetchedAt: now)
        #expect(!cache.needsFetch(line: .tokaido, at: at, now: now.addingTimeInterval(29 * 60)))
        #expect(cache.needsFetch(line: .tokaido, at: at, now: now.addingTimeInterval(30 * 60)))
        #expect(cache.distribution(for: .tokaido, at: at.addingTimeInterval(20 * 60), now: now) == model)
        #expect(cache.distribution(for: .tokaido, at: at.addingTimeInterval(45 * 60), now: now) == .fallback(line: .tokaido))
        #expect(cache.distribution(for: .tohoku, at: at, now: now) == .fallback(line: .tohoku))
        // Too old to serve.
        #expect(cache.distribution(for: .tokaido, at: at, now: now.addingTimeInterval(2 * 60 * 60))
                == .fallback(line: .tokaido))
    }

    @Test func storeReplacesAndPruneDrops() {
        var cache = DistributionCache()
        let at = oddsJST(2026, 12, 15, 7, 0)
        let now = oddsJST(2026, 12, 14, 22, 0)
        let a = DelayDistribution(line: .tokaido, probabilities: [1, 0, 0, 0, 0, 0], source: "model")
        let b = DelayDistribution(line: .tokaido, probabilities: [0, 1, 0, 0, 0, 0], source: "live")
        cache.store(a, line: .tokaido, at: at, fetchedAt: now)
        cache.store(b, line: .tokaido, at: at, fetchedAt: now.addingTimeInterval(60))
        #expect(cache.entries.count == 1)
        #expect(cache.distribution(for: .tokaido, at: at, now: now.addingTimeInterval(120)) == b)
        cache.prune(now: now.addingTimeInterval(3 * 60 * 60))
        #expect(cache.entries.isEmpty)
    }
}
