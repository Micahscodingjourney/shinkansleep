//
//  NapPlannerTests.swift
//  ShinkansleepTests
//
//  ETA, alarm time and clamps for the nap alarm, the adaptive conformal pad, and end-to-end
//  rides (HMM + planner) on synthetic motion: on time, a 20-minute delay held in a tunnel (with
//  and without a confirmed delay) and a nap started later than the user said.
//

import XCTest
@testable import Shinkansleep

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

/// Tokyo → Kyoto by Nozomi: 131 scheduled minutes, 4 stops.
private let tokyoKyoto = LineStops.route(line: .tokaido, from: "tokyo", to: "kyoto")!

private func makeTrip(margin: Int = 5, delayAtStart: Int = 0, startedMoving: Bool = false,
                      minutesSinceDeparture: Double = 0, route: NapRoute = tokyoKyoto) -> NapTrip {
    NapTrip(route: route, marginMinutes: margin, startedAt: t0, startedMoving: startedMoving,
            minutesSinceDeparture: minutesSinceDeparture, delayAtStartMinutes: delayAtStart)
}

private func estimate(early: Double, mean: Double? = nil, arrived: Double = 0, segment: Int = 0,
                      stops: Int = 4) -> ArrivalHMM.Estimate {
    var segments = [Double](repeating: 0, count: stops + 1)
    segments[segment] += 1 - arrived
    segments[stops] += arrived
    return ArrivalHMM.Estimate(segmentPosterior: segments, phasePosterior: [0, 0, 1, 0, 0],
                               mostLikelySegment: segment, likelyPhase: .cruising,
                               expectedStopsPassed: Double(segment), arrivedProbability: arrived,
                               remainingMinutesMean: mean ?? early, remainingMinutesEarly: early)
}

private func status(_ kind: LineStatusKind, _ minutes: Int?, fetched: Date, line: ShinkansenLine = .tokaido) -> LineStatus {
    LineStatus(line: line, kind: kind, delayMinutes: minutes, message: nil, source: "mock", fetchedAt: fetched)
}

private func assertDate(_ actual: Date, _ expected: Date, accuracy: TimeInterval = 1,
                        file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(actual.timeIntervalSince1970, expected.timeIntervalSince1970, accuracy: accuracy,
                   file: file, line: line)
}

final class NapPlannerTests: XCTestCase {
    // MARK: Basic arithmetic

    func testAtTheStartTheAlarmIsScheduleMinusMarginMinusPad() {
        let plan = NapPlanner.plan(trip: makeTrip(), estimate: estimate(early: 131), status: nil, padMinutes: 3, now: t0)
        assertDate(plan.eta, at(131))
        assertDate(plan.earlyETA, at(131))
        assertDate(plan.alarmAt, at(123))
        assertDate(plan.latestAlarm, at(126))
        assertDate(plan.watchTapAt, at(122))
        XCTAssertFalse(plan.ringsNow)
        XCTAssertEqual(plan.basis, .onSchedule)
        XCTAssertEqual(plan.stopsLeft, 4)
        XCTAssertEqual(plan.nextStopID, "shinagawa")
        XCTAssertEqual(plan.progress, 0, accuracy: 1e-9)
    }

    func testAConfirmedDelayMovesTheAlarmLaterByAtMostTheDelay() {
        let plan = NapPlanner.plan(trip: makeTrip(), estimate: estimate(early: 131),
                                   status: status(.delayed, 20, fetched: t0), padMinutes: 3, now: t0)
        XCTAssertEqual(plan.confirmedDelayMinutes, 20)
        assertDate(plan.eta, at(151))
        assertDate(plan.alarmAt, at(143))
        assertDate(plan.latestAlarm, at(146))
        XCTAssertEqual(plan.basis, .confirmedDelay(minutes: 20))
    }

    func testOnlyFreshDelayedStatusesForTheLineCount() {
        let trip = makeTrip()
        XCTAssertEqual(NapPlanner.confirmedDelay(trip: trip, status: nil, now: t0), 0)
        XCTAssertEqual(NapPlanner.confirmedDelay(trip: trip, status: status(.delayed, 20, fetched: at(-11)), now: t0), 0)
        XCTAssertEqual(NapPlanner.confirmedDelay(trip: trip, status: status(.delayed, 20, fetched: at(-9)), now: t0), 20)
        XCTAssertEqual(NapPlanner.confirmedDelay(trip: trip, status: status(.delayed, 20, fetched: at(5)), now: t0), 0)
        XCTAssertEqual(NapPlanner.confirmedDelay(trip: trip, status: status(.suspended, 60, fetched: t0), now: t0), 0)
        XCTAssertEqual(NapPlanner.confirmedDelay(trip: trip, status: status(.unknown, 20, fetched: t0), now: t0), 0)
        XCTAssertEqual(NapPlanner.confirmedDelay(trip: trip, status: status(.delayed, nil, fetched: t0), now: t0), 0)
        XCTAssertEqual(NapPlanner.confirmedDelay(trip: trip, status: status(.delayed, 20, fetched: t0, line: .tohoku),
                                                 now: t0), 0)
        XCTAssertEqual(NapPlanner.confirmedDelay(trip: trip, status: status(.delayed, 999, fetched: t0), now: t0), 180)
    }

    func testOnlyTheGrowthOfTheDelaySinceBoardingCounts() {
        let trip = makeTrip(delayAtStart: 15)
        XCTAssertEqual(NapPlanner.confirmedDelay(trip: trip, status: status(.delayed, 35, fetched: t0), now: t0), 20)
        XCTAssertEqual(NapPlanner.confirmedDelay(trip: trip, status: status(.delayed, 10, fetched: t0), now: t0), 0)
    }

    func testAnUnconfirmedLagShowsInTheETAButNeverMovesTheAlarmLater() {
        // One hour in, the train has covered only 31 scheduled minutes (held somewhere).
        let plan = NapPlanner.plan(trip: makeTrip(), estimate: estimate(early: 100, segment: 2), status: nil,
                                   padMinutes: 3, now: at(60))
        assertDate(plan.eta, at(160))
        assertDate(plan.alarmAt, at(126))
        assertDate(plan.alarmAt, plan.latestAlarm)
        XCTAssertEqual(plan.basis, .unconfirmedLag(minutes: 29))
    }

    func testATrainAheadOfTheScheduleMovesTheAlarmEarlier() {
        let plan = NapPlanner.plan(trip: makeTrip(), estimate: estimate(early: 50, segment: 3), status: nil,
                                   padMinutes: 3, now: at(60))
        assertDate(plan.earlyETA, at(110))
        assertDate(plan.alarmAt, at(102))
        XCTAssertEqual(plan.basis, .aheadOfSchedule(minutes: 21))
        XCTAssertEqual(plan.stopsLeft, 1)
        XCTAssertEqual(plan.nextStopID, "kyoto")
    }

    func testLagAlreadySeenIsTakenOffTheConfirmedDelay() {
        let delayed = status(.delayed, 20, fetched: at(80))
        // Behind by 25 min already: none of the 20 confirmed minutes is still ahead.
        let held = NapPlanner.plan(trip: makeTrip(), estimate: estimate(early: 76, segment: 2), status: delayed,
                                   padMinutes: 3, now: at(80))
        XCTAssertEqual(held.lagMinutes, 25, accuracy: 1e-9)
        assertDate(held.earlyETA, at(156))
        assertDate(held.alarmAt, at(146))
        // Behind by 10: the other 10 are still ahead.
        let partly = NapPlanner.plan(trip: makeTrip(), estimate: estimate(early: 81, segment: 2),
                                     status: status(.delayed, 20, fetched: at(60)), padMinutes: 3, now: at(60))
        assertDate(partly.earlyETA, at(151))
        assertDate(partly.alarmAt, at(143))
    }

    func testRingsNowWhenTheDestinationIsDetectedOrTheTimeHasCome() {
        let arrived = NapPlanner.plan(trip: makeTrip(), estimate: estimate(early: 0, arrived: 0.9, segment: 4),
                                      status: nil, padMinutes: 3, now: at(131))
        XCTAssertTrue(arrived.ringsNow)
        XCTAssertEqual(arrived.basis, .arrived)
        assertDate(arrived.alarmAt, at(131).addingTimeInterval(NapPlanner.ringNowLead))

        let late = NapPlanner.plan(trip: makeTrip(), estimate: estimate(early: 3, segment: 3), status: nil,
                                   padMinutes: 3, now: at(125))
        XCTAssertTrue(late.ringsNow)
        assertDate(late.alarmAt, at(125).addingTimeInterval(NapPlanner.ringNowLead))
        assertDate(late.watchTapAt, at(125))
    }

    func testAShortRideRingsRightAway() throws {
        let route = try XCTUnwrap(LineStops.route(line: .yamanote, from: "tokyo", to: "yurakucho"))
        let plan = NapPlanner.plan(trip: makeTrip(route: route), estimate: estimate(early: 2, stops: 1),
                                   status: nil, padMinutes: 3, now: t0)
        XCTAssertTrue(plan.ringsNow)
    }

    func testMarginIsClampedAndUsed() {
        XCTAssertEqual(makeTrip(margin: 0).marginMinutes, 1)
        XCTAssertEqual(makeTrip(margin: 99).marginMinutes, 30)
        let plan = NapPlanner.plan(trip: makeTrip(margin: 15), estimate: estimate(early: 131), status: nil,
                                   padMinutes: 3, now: t0)
        assertDate(plan.alarmAt, at(113))
        assertDate(plan.latestAlarm, at(116))
    }

    func testPadIsSanitised() {
        let wide = NapPlanner.plan(trip: makeTrip(), estimate: estimate(early: 131), status: nil, padMinutes: 7, now: t0)
        assertDate(wide.alarmAt, at(119))
        let nan = NapPlanner.plan(trip: makeTrip(), estimate: estimate(early: 131), status: nil, padMinutes: .nan, now: t0)
        assertDate(nan.alarmAt, at(123))
        let negative = NapPlanner.plan(trip: makeTrip(), estimate: estimate(early: 131), status: nil, padMinutes: -4,
                                       now: t0)
        assertDate(negative.alarmAt, at(126))
    }

    func testAMovingStartAnchorsTheScheduleAtTheDeparture() {
        let trip = makeTrip(startedMoving: true, minutesSinceDeparture: 10)
        assertDate(trip.departedAt, at(-10))
        assertDate(trip.scheduledArrival, at(121))
        XCTAssertEqual(trip.hmmStart, .moving(minutesSinceDeparture: 10))
        XCTAssertEqual(makeTrip(minutesSinceDeparture: 10).minutesSinceDeparture, 0)
        XCTAssertEqual(makeTrip().hmmStart, .atStation)
    }

    func testTheAlarmNeverPassesTheLatestAllowedTime() {
        for delay in [0, 5, 20, 45] {
            for nowMinutes in stride(from: 0.0, through: 130, by: 10) {
                for early in stride(from: 0.0, through: 140, by: 7) {
                    for pad in [0.0, 1, 3, 9] {
                        let plan = NapPlanner.plan(trip: makeTrip(), estimate: estimate(early: early, mean: early + 2),
                                                   status: status(.delayed, delay, fetched: at(nowMinutes)),
                                                   padMinutes: pad, now: at(nowMinutes))
                        if plan.ringsNow {
                            assertDate(plan.alarmAt, at(nowMinutes).addingTimeInterval(NapPlanner.ringNowLead))
                        } else {
                            XCTAssertLessThanOrEqual(plan.alarmAt, plan.latestAlarm)
                            XCTAssertLessThanOrEqual(plan.alarmAt, at(131 + Double(delay) - 5))
                            XCTAssertGreaterThan(plan.alarmAt, at(nowMinutes))
                        }
                        XCTAssertLessThanOrEqual(plan.watchTapAt, plan.alarmAt)
                    }
                }
            }
        }
    }

    // MARK: Re-scheduling

    func testRescheduleRules() {
        let now = at(60)
        XCTAssertTrue(NapPlanner.shouldReschedule(current: nil, proposed: at(100), now: now))
        XCTAssertFalse(NapPlanner.shouldReschedule(current: at(100), proposed: at(100.5), now: now))
        XCTAssertTrue(NapPlanner.shouldReschedule(current: at(100), proposed: at(95), now: now))
        XCTAssertTrue(NapPlanner.shouldReschedule(current: at(100), proposed: at(110), now: now))
        // About to ring: earlier yes, later no.
        XCTAssertFalse(NapPlanner.shouldReschedule(current: at(61), proposed: at(80), now: now))
        XCTAssertTrue(NapPlanner.shouldReschedule(current: at(61.5), proposed: at(60.2), now: now))
    }

    // MARK: Conformal pad

    func testPadStartsAtThreeMinutes() {
        var pad = NapConformalPad()
        XCTAssertEqual(pad.padMinutes, 3)
        XCTAssertNil(pad.empiricalCoverage)
        for _ in 0..<10 { pad.record(errorMinutes: 0.5) }
        XCTAssertEqual(pad.padMinutes, 3)
        pad.record(errorMinutes: 7)
        XCTAssertEqual(pad.padMinutes, 7)
    }

    func testPadNarrowsToTheErrorsOnceThereIsHistory() {
        var pad = NapConformalPad()
        for i in 0..<100 { pad.record(errorMinutes: Double(i % 10) * 0.1) }
        XCTAssertEqual(pad.padMinutes, NapConformalPad.floorMinutes)
        var wide = NapConformalPad()
        for i in 0..<100 { wide.record(errorMinutes: Double(i % 50) * 0.1) }
        XCTAssertGreaterThanOrEqual(wide.padMinutes, 4.9 - 1e-9)
        XCTAssertLessThanOrEqual(wide.padMinutes, 5)
    }

    func testPadReachesNinetyNinePercentCoverage() {
        var rng = NapRandom(seed: 99)
        var pad = NapConformalPad()
        var covered = 0
        let rounds = 3000
        for _ in 0..<rounds {
            // Heavy-ish tail: mostly ±1 min, sometimes a few minutes late.
            let error = rng.normal() + (rng.uniform() < 0.05 ? 3 * abs(rng.normal()) : 0)
            if error <= pad.padMinutes { covered += 1 }
            pad.record(errorMinutes: error)
        }
        let coverage = Double(covered) / Double(rounds)
        XCTAssertGreaterThanOrEqual(coverage, 0.975)
        XCTAssertEqual(pad.empiricalCoverage ?? 0, coverage, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(pad.padMinutes, NapConformalPad.capMinutes)
        XCTAssertEqual(pad.scores.count, NapConformalPad.maximumScores)
    }

    func testPadAdaptsAfterTheErrorsShift() {
        var rng = NapRandom(seed: 7)
        var pad = NapConformalPad()
        for _ in 0..<300 { pad.record(errorMinutes: 0.5 * rng.normal()) }
        let before = pad.padMinutes
        var covered = 0
        for i in 0..<600 {
            let error = 4 + rng.normal()
            if i >= 300, error <= pad.padMinutes { covered += 1 }
            pad.record(errorMinutes: error)
        }
        XCTAssertGreaterThan(pad.padMinutes, before + 2)
        XCTAssertGreaterThanOrEqual(Double(covered) / 300, 0.95)
    }

    func testMissesWidenThePad() {
        var pad = NapConformalPad()
        for _ in 0..<50 { pad.record(errorMinutes: 0.2) }
        let alpha = pad.alpha
        pad.record(errorMinutes: 12)
        XCTAssertLessThan(pad.alpha, alpha)
        pad.record(errorMinutes: .nan)
        XCTAssertEqual(pad.rides, 51)
    }

    func testPadRoundTripsAndDecodesOldData() throws {
        var pad = NapConformalPad()
        for i in 0..<30 { pad.record(errorMinutes: Double(i) / 10) }
        let decoded = try JSONDecoder().decode(NapConformalPad.self, from: JSONEncoder().encode(pad))
        XCTAssertEqual(decoded, pad)
        let empty = try JSONDecoder().decode(NapConformalPad.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, NapConformalPad())
    }

    func testRecordUsesPredictedMinusActual() {
        var pad = NapConformalPad()
        pad.record(predictedArrival: at(10), actualArrival: at(6))
        XCTAssertEqual(pad.scores, [4])
    }

    // MARK: Watch cue

    func testWatchCueRoundTrips() throws {
        let cue = NapWatchCue(napID: UUID(), tapAt: at(120), destinationName: "Kyōto", sentAt: t0)
        XCTAssertEqual(NapWatchCue.decode(try XCTUnwrap(cue.encoded())), cue)
        XCTAssertNil(NapWatchCue.decode(Data("nope".utf8)))
    }

    // MARK: End to end (synthetic rides)

    private struct Ride {
        var plans: [(now: Date, plan: NapPlan, segment: Int)]
        var arrival: Date
    }

    /// Runs filter + planner over a trace. `dropMinutes` skips the start of the ride (the user
    /// started the nap later than they said).
    private func ride(route: NapRoute, trip: NapTrip, trace: [NapTraceSimulator.Epoch], dropMinutes: Double = 0,
                      status: (Double) -> LineStatus? = { _ in nil }) -> Ride {
        let skip = dropMinutes * 60
        let epochs = trace.filter { $0.t >= skip }
        var filter = trip.makeFilter()
        var plans: [(now: Date, plan: NapPlan, segment: Int)] = []
        let arrivalEpoch = epochs.first { $0.segment == route.stopCount }!
        let arrival = at((arrivalEpoch.t - skip) / 60)
        for epoch in epochs {
            filter.step(epoch.features, dt: NapTraceSimulator.epoch)
            let minutes = (epoch.t - skip + NapTraceSimulator.epoch) / 60
            let now = at(minutes)
            guard now < arrival else { break }
            let plan = NapPlanner.plan(trip: trip, estimate: filter.estimate(), status: status(minutes),
                                       padMinutes: 3, now: now)
            plans.append((now, plan, epoch.segment))
        }
        return Ride(plans: plans, arrival: arrival)
    }

    /// The alarm time came (the plan switched to "ring now") at least the margin before arrival.
    private func assertRangInTime(_ ride: Ride, margin: Double = 5, file: StaticString = #filePath, line: UInt = #line) {
        guard let first = ride.plans.first(where: { $0.plan.ringsNow }) else {
            return XCTFail("the alarm never came due before arrival", file: file, line: line)
        }
        XCTAssertLessThanOrEqual(first.now, ride.arrival.addingTimeInterval(-margin * 60 + NapTraceSimulator.epoch),
                                 file: file, line: line)
        for step in ride.plans where step.now >= first.now {
            XCTAssertTrue(step.plan.ringsNow, file: file, line: line)
        }
    }

    func testOnTimeRideInTunnelsWakesInTimeAndNotTooEarly() {
        let trace = NapTraceSimulator.trace(segments: tokyoKyoto.segmentMinutes, parameters: .shinkansen, seed: 31)
        let result = ride(route: tokyoKyoto, trip: makeTrip(), trace: trace)
        assertDate(result.arrival, at(131))
        for step in result.plans where !step.plan.ringsNow {
            XCTAssertLessThanOrEqual(step.plan.alarmAt, result.arrival.addingTimeInterval(-5 * 60 + 1))
        }
        assertRangInTime(result)
        let approach = result.plans.last { $0.now <= result.arrival.addingTimeInterval(-12 * 60) }!
        XCTAssertGreaterThanOrEqual(approach.plan.alarmAt, result.arrival.addingTimeInterval(-9 * 60))
        XCTAssertEqual(approach.plan.basis, .onSchedule)
    }

    func testATwentyMinuteDelayInATunnelMovesTheAlarmLaterOnlyOnceConfirmed() {
        let hold = NapHold(segment: 2, atFraction: 0.4, seconds: 20 * 60)
        let trace = NapTraceSimulator.trace(segments: tokyoKyoto.segmentMinutes, parameters: .shinkansen, seed: 41,
                                            hold: hold, tunnel: { _ in true })
        let trip = makeTrip()

        // Nobody confirms the delay: the ETA shows the lag, the alarm stays on the schedule.
        let silent = ride(route: tokyoKyoto, trip: trip, trace: trace)
        XCTAssertGreaterThan(silent.arrival, at(150))
        for step in silent.plans where !step.plan.ringsNow {
            XCTAssertLessThanOrEqual(step.plan.alarmAt, trip.scheduledArrival.addingTimeInterval(-5 * 60 + 1))
        }
        assertRangInTime(silent)
        let silentApproach = silent.plans.last { $0.now <= silent.arrival.addingTimeInterval(-12 * 60) }!
        XCTAssertGreaterThan(silentApproach.plan.eta, at(145))
        if case .unconfirmedLag(let minutes) = silentApproach.plan.basis {
            XCTAssertGreaterThanOrEqual(minutes, 20)
        } else {
            XCTFail("expected an unconfirmed lag, got \(silentApproach.plan.basis)")
        }

        // The operator confirms 20 minutes from minute 40: the alarm follows, still in time.
        let confirmed = ride(route: tokyoKyoto, trip: trip, trace: trace) { minutes in
            minutes >= 40 ? status(.delayed, 20, fetched: at(minutes)) : status(.normal, nil, fetched: at(minutes))
        }
        for step in confirmed.plans where !step.plan.ringsNow {
            XCTAssertLessThanOrEqual(step.plan.alarmAt, confirmed.arrival.addingTimeInterval(-5 * 60 + 1))
            XCTAssertLessThanOrEqual(step.plan.alarmAt, step.plan.latestAlarm)
        }
        assertRangInTime(confirmed)
        let approach = confirmed.plans.last { $0.now <= confirmed.arrival.addingTimeInterval(-12 * 60) }!
        XCTAssertGreaterThanOrEqual(approach.plan.alarmAt, at(131 + 20 - 5 - 3 - 1))
        XCTAssertEqual(approach.plan.confirmedDelayMinutes, 20)
    }

    func testANapStartedLateIsCorrectedAtTheNextStop() throws {
        let route = try XCTUnwrap(LineStops.route(line: .tokaido, from: "shin-yokohama", to: "kyoto"))
        XCTAssertEqual(route.segmentMinutes, [77, 36])
        // The train left Shin-Yokohama 8 minutes before the user said "just left".
        let trace = NapTraceSimulator.trace(segments: route.segmentMinutes, parameters: .shinkansen, seed: 51,
                                            startStopped: false)
        let trip = makeTrip(startedMoving: true, minutesSinceDeparture: 0, route: route)
        let result = ride(route: route, trip: trip, trace: trace, dropMinutes: 8)
        assertDate(result.arrival, at(105))
        let atNagoya = try XCTUnwrap(result.plans.first { $0.segment == 1 })
        for step in result.plans where step.now >= atNagoya.now.addingTimeInterval(5 * 60) && !step.plan.ringsNow {
            XCTAssertLessThanOrEqual(step.plan.alarmAt, result.arrival.addingTimeInterval(-5 * 60 + 1))
        }
        assertRangInTime(result)
        let approach = result.plans.last { $0.now <= result.arrival.addingTimeInterval(-12 * 60) }!
        if case .aheadOfSchedule(let minutes) = approach.plan.basis {
            XCTAssertTrue(abs(minutes - 8) <= 1, "ahead by \(minutes) min")
        } else {
            XCTFail("expected ahead of schedule, got \(approach.plan.basis)")
        }
    }
}
