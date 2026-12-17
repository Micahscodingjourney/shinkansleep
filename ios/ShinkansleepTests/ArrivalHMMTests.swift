//
//  ArrivalHMMTests.swift
//  ShinkansleepTests
//
//  The motion HMM on synthetic rides: stop counting with and without GPS (tunnels), a 20-minute
//  hold between stations, commuter hops, prediction without observations, numerical stability.
//

import XCTest
@testable import Shinkansleep

final class ArrivalHMMTests: XCTestCase {
    private let tokyoKyoto = LineStops.route(line: .tokaido, from: "tokyo", to: "kyoto")!

    private func accuracy(_ trace: [NapTraceSimulator.Epoch], _ estimates: [ArrivalHMM.Estimate]) -> Double {
        let hits = zip(trace, estimates).filter { $0.0.segment == $0.1.mostLikelySegment }.count
        return Double(hits) / Double(max(trace.count, 1))
    }

    // MARK: Stop counting

    func testCountsEveryStopOnANozomiRideEntirelyInTunnels() {
        for seed: UInt64 in [1, 2, 3] {
            let trace = NapTraceSimulator.trace(segments: tokyoKyoto.segmentMinutes, parameters: .shinkansen,
                                                seed: seed, tunnel: { _ in true })
            XCTAssertTrue(trace.allSatisfy { $0.features.speed == nil })
            var filter = ArrivalHMM(route: tokyoKyoto)
            let estimates = NapTraceSimulator.run(&filter, trace)
            XCTAssertGreaterThan(accuracy(trace, estimates), 0.97, "seed \(seed)")
            let last = estimates[estimates.count - 1]
            XCTAssertGreaterThan(last.arrivedProbability, 0.9)
            XCTAssertEqual(last.expectedStopsPassed, 4, accuracy: 0.2)
            XCTAssertEqual(last.mostLikelySegment, 4)
        }
    }

    func testCountsEveryStopWithGPSComingAndGoing() {
        let trace = NapTraceSimulator.trace(segments: tokyoKyoto.segmentMinutes, parameters: .shinkansen, seed: 11,
                                            tunnel: { t in Int(t / 300) % 2 == 1 })
        XCTAssertTrue(trace.contains { $0.features.speed != nil })
        XCTAssertTrue(trace.contains { $0.features.speed == nil })
        var filter = ArrivalHMM(route: tokyoKyoto)
        let estimates = NapTraceSimulator.run(&filter, trace)
        XCTAssertGreaterThan(accuracy(trace, estimates), 0.97)
        XCTAssertGreaterThan(estimates[estimates.count - 1].arrivedProbability, 0.9)
    }

    func testEarlyRemainingNeverRunsBehindTheTrueRide() {
        let trace = NapTraceSimulator.trace(segments: tokyoKyoto.segmentMinutes, parameters: .shinkansen, seed: 5)
        var filter = ArrivalHMM(route: tokyoKyoto)
        let estimates = NapTraceSimulator.run(&filter, trace)
        let total = tokyoKyoto.totalMinutes
        for (epoch, estimate) in zip(trace, estimates) {
            let now = (epoch.t + NapTraceSimulator.epoch) / 60
            guard now < total else { break }
            let trueRemaining = total - now
            // The early quantile may say "closer than it is" but not "further away" (beyond 30 s).
            XCTAssertLessThanOrEqual(estimate.remainingMinutesEarly, trueRemaining + 0.5, "at \(now) min")
            XCTAssertLessThanOrEqual(estimate.remainingMinutesEarly, estimate.remainingMinutesMean + 1e-9)
        }
    }

    // MARK: A 20-minute hold in a tunnel

    func testATwentyMinuteHoldInATunnelIsNotCountedAsAStation() {
        let hold = NapHold(segment: 2, atFraction: 0.4, seconds: 20 * 60)
        let trace = NapTraceSimulator.trace(segments: tokyoKyoto.segmentMinutes, parameters: .shinkansen, seed: 3,
                                            hold: hold, tunnel: { _ in true })
        var filter = ArrivalHMM(route: tokyoKyoto)
        let estimates = NapTraceSimulator.run(&filter, trace)
        XCTAssertGreaterThan(accuracy(trace, estimates), 0.97)

        let holding = zip(trace, estimates).filter { $0.0.phase == .holding }.map(\.1)
        XCTAssertGreaterThan(holding.count, 200)
        // After the first half minute of stillness the filter is sure it is a hold, in segment 2.
        for estimate in holding.dropFirst(6) {
            XCTAssertGreaterThan(estimate.probability(of: .holding), 0.9)
            XCTAssertEqual(estimate.mostLikelySegment, 2)
        }
        // The scheduled minutes left stay put while the train waits.
        let first = holding[6].remainingMinutesMean
        let last = holding[holding.count - 1].remainingMinutesMean
        XCTAssertEqual(first, last, accuracy: 0.5)
        XCTAssertGreaterThan(estimates[estimates.count - 1].arrivedProbability, 0.9)
    }

    // MARK: Commuter

    func testYamanoteHopsAreCounted() throws {
        let route = try XCTUnwrap(LineStops.route(line: .yamanote, from: "shinjuku", to: "shinagawa"))
        XCTAssertEqual(route.stopCount, 8)
        let trace = NapTraceSimulator.trace(segments: route.segmentMinutes, parameters: .commuter, seed: 21)
        var filter = ArrivalHMM(route: route)
        let estimates = NapTraceSimulator.run(&filter, trace)
        XCTAssertGreaterThan(accuracy(trace, estimates), 0.95)
        XCTAssertGreaterThan(estimates[estimates.count - 1].arrivedProbability, 0.8)
    }

    // MARK: Without observations

    func testPredictsFromTheScheduleWhenThereAreNoObservations() {
        var filter = ArrivalHMM(route: tokyoKyoto)
        XCTAssertEqual(filter.estimate().remainingMinutesMean, 131, accuracy: 1e-9)
        filter.advance(by: 30 * 60)
        let estimate = filter.estimate()
        XCTAssertEqual(filter.elapsedSeconds, 30 * 60, accuracy: 1e-6)
        XCTAssertEqual(estimate.segmentPosterior.reduce(0, +), 1, accuracy: 1e-9)
        XCTAssertTrue(estimate.remainingMinutesMean.isFinite)
        // Time passed, so the train is assumed further along, but never more than the elapsed time.
        XCTAssertLessThan(estimate.remainingMinutesMean, 131)
        XCTAssertGreaterThanOrEqual(estimate.remainingMinutesMean, 131 - 30 - 1e-6)
        XCTAssertLessThanOrEqual(estimate.remainingMinutesEarly, estimate.remainingMinutesMean + 1e-9)
    }

    func testAMovingStartBeginsPartWayIntoTheFirstSegment() throws {
        let route = try XCTUnwrap(LineStops.route(line: .tokaido, from: "shin-yokohama", to: "kyoto"))
        let filter = ArrivalHMM(route: route, start: .moving(minutesSinceDeparture: 10))
        let estimate = filter.estimate()
        XCTAssertEqual(estimate.remainingMinutesMean, route.totalMinutes - 10, accuracy: 1e-9)
        XCTAssertEqual(estimate.probability(of: .stopped), 0, accuracy: 1e-12)
    }

    func testStaysFiniteAndNormalisedOverALongStill() {
        var filter = ArrivalHMM(route: tokyoKyoto)
        let still = MotionFeatures(vibration: 0.004, sustainedAcceleration: 0.003, jerk: 0.0005, speed: 0,
                                   speedChange: 0)
        let odd = MotionFeatures(vibration: 2, sustainedAcceleration: 1.5, jerk: 9, speed: 300, speedChange: -40)
        for i in 0..<(4 * 720) {
            filter.step(i % 97 == 0 ? odd : still, dt: 5)
        }
        let estimate = filter.estimate()
        XCTAssertTrue(filter.logProbabilities.allSatisfy { !$0.isNaN && $0 <= 1e-9 })
        XCTAssertEqual(estimate.segmentPosterior.reduce(0, +), 1, accuracy: 1e-9)
        XCTAssertEqual(estimate.phasePosterior.reduce(0, +), 1, accuracy: 1e-9)
        XCTAssertTrue(estimate.remainingMinutesMean.isFinite)
    }

    func testSurvivesAJSONRoundTrip() throws {
        var filter = ArrivalHMM(route: tokyoKyoto)
        filter.advance(by: 600)
        XCTAssertTrue(filter.logProbabilities.contains { $0 == -.infinity })
        let data = try XCTUnwrap(ArrivalHMM.encode(filter))
        let decoded = try XCTUnwrap(ArrivalHMM.decode(data))
        XCTAssertEqual(decoded, filter)
        XCTAssertEqual(decoded.estimate(), filter.estimate())
        XCTAssertNil(ArrivalHMM.decode(Data("{}".utf8)))
    }

    func testZeroOrNegativeStepsAreIgnored() {
        var filter = ArrivalHMM(route: tokyoKyoto)
        let before = filter
        filter.step(nil, dt: 0)
        filter.step(nil, dt: -5)
        filter.advance(by: 0)
        XCTAssertEqual(filter, before)
    }

    // MARK: Emissions and features

    func testEmissionsPreferTheMatchingPhase() {
        let p = ArrivalHMM.Parameters.shinkansen
        let still = MotionFeatures(vibration: 0.004, sustainedAcceleration: 0.003, jerk: 0.0005)
        let cruise = MotionFeatures(vibration: 0.02, sustainedAcceleration: 0.006, jerk: 0.002, speed: 65)
        let brake = MotionFeatures(vibration: 0.013, sustainedAcceleration: 0.06, jerk: 0.004, speed: 30,
                                   speedChange: -0.6)
        func ll(_ phase: TrainPhase, _ f: MotionFeatures?) -> Double { ArrivalHMM.logLikelihood(phase, f, parameters: p) }
        XCTAssertGreaterThan(ll(.stopped, still), ll(.cruising, still))
        XCTAssertEqual(ll(.stopped, still), ll(.holding, still))
        XCTAssertGreaterThan(ll(.cruising, cruise), ll(.braking, cruise))
        XCTAssertGreaterThan(ll(.cruising, cruise), ll(.stopped, cruise))
        XCTAssertGreaterThan(ll(.braking, brake), ll(.accelerating, brake))
        XCTAssertGreaterThan(ll(.braking, brake), ll(.cruising, brake))
        XCTAssertEqual(ll(.cruising, nil), 0)
    }

    func testFeatureExtractorSeparatesStillFromBraking() throws {
        var rng = NapRandom(seed: 9)
        let gravity = Array(repeating: Vector3(x: 0, y: 0, z: -1), count: 250)
        let still = (0..<250).map { _ in
            Vector3(x: 0.002 * rng.normal(), y: 0.002 * rng.normal(), z: 0.002 * rng.normal())
        }
        let braking = (0..<250).map { _ in
            Vector3(x: -0.06 + 0.01 * rng.normal(), y: 0.01 * rng.normal(), z: 0.01 * rng.normal())
        }
        let a = try XCTUnwrap(MotionFeatureExtractor.features(userAcceleration: still, gravity: gravity, duration: 5))
        let b = try XCTUnwrap(MotionFeatureExtractor.features(userAcceleration: braking, gravity: gravity, duration: 5,
                                                              previousHorizontalMean: a.horizontalMean,
                                                              speed: 40, previousSpeed: 43))
        XCTAssertLessThan(a.features.sustainedAcceleration, 0.002)
        XCTAssertEqual(b.features.sustainedAcceleration, 0.06, accuracy: 0.005)
        XCTAssertNil(a.features.jerk)
        XCTAssertEqual(try XCTUnwrap(b.features.jerk), 0.06 / 5, accuracy: 0.002)
        XCTAssertEqual(try XCTUnwrap(b.features.speedChange), -0.6, accuracy: 1e-9)
        // Vertical bumps do not count as horizontal push.
        let bumps = (0..<250).map { i in Vector3(x: 0, y: 0, z: i % 2 == 0 ? 0.05 : -0.05) }
        let c = try XCTUnwrap(MotionFeatureExtractor.features(userAcceleration: bumps, gravity: gravity, duration: 5))
        XCTAssertEqual(c.features.sustainedAcceleration, 0, accuracy: 1e-12)
        XCTAssertNil(MotionFeatureExtractor.features(userAcceleration: [.zero], gravity: [gravity[0]], duration: 5))
    }
}
