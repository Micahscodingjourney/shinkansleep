//
//  ArrivalHMM.swift
//  Shinkansleep — Core
//
//  Where is the train on the ride? A hidden Markov model over phone motion, for the nap alarm
//  (docs/WAVE1.md §6). Pure Foundation: compiles and is tested on Linux.
//
//  Hidden state = (segment k, phase). Segment k means the train has made k station stops since
//  boarding (0 = still at or just after the boarding station, K = at the destination).
//  Phases are the four motion states of a train, `stopped`, `accelerating`, `cruising`,
//  `braking`, plus `holding`: stopped *between* stations (a signal, a tunnel hold). Holding looks
//  exactly like stopped to the sensors; only timing tells them apart, so a stop counts as a
//  station stop when it comes near the segment's scheduled running time.
//
//  Observations, one per epoch (5 s by default), from Core Motion and, when there is a fix, GNSS:
//  - vibration: standard deviation of the user-acceleration magnitude (g). A train at a
//    platform is very still; at speed it hums.
//  - sustained acceleration: magnitude of the window's mean horizontal user acceleration (g).
//    Braking and accelerating push steadily one way (about 0.05 g); cruising averages out.
//  - jerk: change of that mean between windows (g/s), when there is a previous window.
//  - GNSS speed and speed change, only when available. In a tunnel they are nil and the filter
//    simply runs on motion alone (the emission term is left out, i.e. marginalised).
//  Each log-density term is floored so one odd window (the phone moved in a pocket) cannot
//  overturn a well-supported state.
//
//  Transitions: stopped → accelerating → cruising → braking → stopped at the next station
//  (k + 1) or holding in this segment. The braking hazard and the "this stop is a station"
//  probability rise with the fraction of the segment's scheduled minutes already run, with a
//  timing slack that is wide for short segments. Per segment we track the expected running
//  seconds (time in the segment, holds excluded) as a posterior-weighted summary, which makes
//  the transitions time-inhomogeneous without a semi-Markov state space.
//
//  The forward filter runs in log space and renormalises every step. Without observations
//  (`advance(by:)`, e.g. after the app was suspended) it predicts from the schedule alone.
//
//  Safety: errors lean early. Counting a hold as a station makes the train look further along
//  (earlier ETA); a missed stop makes it look behind, but the planner never lets an unconfirmed
//  lag move the alarm later than the schedule + confirmed delay.
//

import Foundation

// MARK: - Phases and features

/// Motion state of the train.
enum TrainPhase: Int, CaseIterable, Sendable, Codable, Hashable {
    /// At a station.
    case stopped = 0
    case accelerating
    case cruising
    case braking
    /// Stopped between stations (signal, tunnel hold). Same sensor signature as `stopped`.
    case holding

    var isStill: Bool { self == .stopped || self == .holding }
}

/// A tiny 3-vector (no SIMD, so Core stays trivially portable).
struct Vector3: Sendable, Equatable, Codable {
    var x: Double
    var y: Double
    var z: Double

    static let zero = Vector3(x: 0, y: 0, z: 0)

    var length: Double { (x * x + y * y + z * z).squareRoot() }

    func dot(_ other: Vector3) -> Double { x * other.x + y * other.y + z * other.z }

    static func + (a: Vector3, b: Vector3) -> Vector3 { Vector3(x: a.x + b.x, y: a.y + b.y, z: a.z + b.z) }
    static func - (a: Vector3, b: Vector3) -> Vector3 { Vector3(x: a.x - b.x, y: a.y - b.y, z: a.z - b.z) }
    static func * (a: Vector3, s: Double) -> Vector3 { Vector3(x: a.x * s, y: a.y * s, z: a.z * s) }
}

/// One epoch of observations.
struct MotionFeatures: Sendable, Equatable, Codable {
    /// Std of |user acceleration| over the window, in g.
    var vibration: Double
    /// |mean horizontal user acceleration| over the window, in g.
    var sustainedAcceleration: Double
    /// |change of that mean| per second, in g/s (nil for the first window).
    var jerk: Double?
    /// GNSS speed in m/s (nil without a good fix, e.g. in a tunnel).
    var speed: Double?
    /// GNSS speed change in m/s² (nil without two good fixes).
    var speedChange: Double?
}

/// Turns raw device-motion samples into `MotionFeatures`.
enum MotionFeatureExtractor {
    struct Output: Sendable, Equatable {
        var features: MotionFeatures
        /// Mean horizontal user acceleration (g), to compute the next window's jerk.
        var horizontalMean: Vector3
    }

    /// Features for one window. `userAcceleration` and `gravity` are paired samples (g).
    /// Returns nil with fewer than 2 samples or a non-positive duration.
    static func features(userAcceleration: [Vector3], gravity: [Vector3], duration: TimeInterval,
                         previousHorizontalMean: Vector3? = nil, speed: Double? = nil,
                         previousSpeed: Double? = nil) -> Output? {
        let n = min(userAcceleration.count, gravity.count)
        guard n >= 2, duration > 0 else { return nil }
        var magnitudes: [Double] = []
        magnitudes.reserveCapacity(n)
        var horizontalSum = Vector3.zero
        var horizontalCount = 0
        for i in 0..<n {
            let a = userAcceleration[i]
            magnitudes.append(a.length)
            let g = gravity[i]
            let gLength = g.length
            guard gLength > 0.1 else { continue }
            let up = g * (1 / gLength)
            horizontalSum = horizontalSum + (a - up * a.dot(up))
            horizontalCount += 1
        }
        let mean = magnitudes.reduce(0.0, +) / Double(n)
        let variance = magnitudes.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) } / Double(n)
        let horizontalMean = horizontalCount > 0 ? horizontalSum * (1 / Double(horizontalCount)) : .zero
        let jerk = previousHorizontalMean.map { (horizontalMean - $0).length / duration }
        var speedChange: Double?
        if let speed, let previousSpeed { speedChange = (speed - previousSpeed) / duration }
        let features = MotionFeatures(vibration: variance.squareRoot(),
                                      sustainedAcceleration: horizontalMean.length,
                                      jerk: jerk, speed: speed, speedChange: speedChange)
        return Output(features: features, horizontalMean: horizontalMean)
    }
}

// MARK: - HMM

struct ArrivalHMM: Sendable, Equatable, Codable {
    /// Timing priors for a kind of train. Hand-set from typical rolling stock; documented so they
    /// can be refit from logged rides later.
    struct Parameters: Sendable, Equatable, Codable {
        /// Mean time to reach cruising speed, s.
        var accelerationSeconds: Double
        /// Mean braking time to a stop, s.
        var brakingSeconds: Double
        /// Mean station dwell, s.
        var dwellSeconds: Double
        /// Mean wait at the boarding station after the nap starts, s.
        var boardingDwellSeconds: Double
        /// Mean hold between stations, s.
        var holdSeconds: Double
        /// Typical cruising speed, m/s (for the GNSS term).
        var cruiseSpeed: Double
        /// Braking hazard anywhere in a segment (slowdowns, signals), per s.
        var backgroundBrakeRate: Double
        /// Extra braking hazard once the segment's scheduled time is nearly run, per s.
        var endBrakeRate: Double
        /// Share of braking that ends without a stop (speed restriction), relative to stopping.
        var coastFraction: Double
        /// Timetable uncertainty per segment, minutes.
        var timingSlackMinutes: Double
        /// Lower bound of the relative timing uncertainty.
        var minimumRelativeSlack: Double

        static let shinkansen = Parameters(
            accelerationSeconds: 150, brakingSeconds: 120, dwellSeconds: 60, boardingDwellSeconds: 120,
            holdSeconds: 120, cruiseSpeed: 70, backgroundBrakeRate: 1.0 / 1200, endBrakeRate: 1.0 / 300,
            coastFraction: 0.1, timingSlackMinutes: 1.0, minimumRelativeSlack: 0.06)

        static let commuter = Parameters(
            accelerationSeconds: 30, brakingSeconds: 25, dwellSeconds: 30, boardingDwellSeconds: 60,
            holdSeconds: 60, cruiseSpeed: 20, backgroundBrakeRate: 1.0 / 600, endBrakeRate: 1.0 / 60,
            coastFraction: 0.1, timingSlackMinutes: 0.5, minimumRelativeSlack: 0.06)

        static func forLine(_ line: ShinkansenLine) -> Parameters {
            line.isShinkansen ? .shinkansen : .commuter
        }
    }

    /// Where the ride starts.
    enum Start: Sendable, Equatable {
        /// On the train at the boarding station (doors may still be open).
        case atStation
        /// Already moving, this many minutes after leaving the boarding station.
        case moving(minutesSinceDeparture: Double)
    }

    /// What the filter believes now.
    struct Estimate: Sendable, Equatable {
        /// P(segment = k), k = 0...K (K = at the destination).
        var segmentPosterior: [Double]
        /// P(phase), summed over segments, indexed by `TrainPhase.rawValue`.
        var phasePosterior: [Double]
        var mostLikelySegment: Int
        var likelyPhase: TrainPhase
        /// Expected number of station stops made since boarding.
        var expectedStopsPassed: Double
        /// P(at the destination).
        var arrivedProbability: Double
        /// Scheduled minutes left (posterior mean).
        var remainingMinutesMean: Double
        /// Scheduled minutes left, 10th percentile: the train is at least this far along with 90%.
        var remainingMinutesEarly: Double

        func probability(of phase: TrainPhase) -> Double {
            phase.rawValue < phasePosterior.count ? phasePosterior[phase.rawValue] : 0
        }
    }

    static let phaseCount = TrainPhase.allCases.count
    /// Quantile used for `remainingMinutesEarly`.
    static let earlyQuantile = 0.1

    /// Scheduled minutes of each segment (k to k + 1).
    let segmentMinutes: [Double]
    let parameters: Parameters
    /// log P(state | observations so far), normalised. Index = k * phaseCount + phase.
    private(set) var logProbabilities: [Double]
    /// Expected running seconds in each segment (holds excluded).
    private(set) var runningSeconds: [Double]
    /// Seconds filtered so far.
    private(set) var elapsedSeconds: Double = 0
    private let cumulativeMinutes: [Double]
    private let startedMoving: Bool

    var segmentCount: Int { segmentMinutes.count }
    private var stateCount: Int { (segmentCount + 1) * Self.phaseCount }

    init(segmentMinutes: [Double], parameters: Parameters, start: Start = .atStation) {
        self.segmentMinutes = segmentMinutes.map { max($0, 0.5) }
        self.parameters = parameters
        var cumulative = [0.0]
        for minutes in self.segmentMinutes { cumulative.append(cumulative[cumulative.count - 1] + minutes) }
        cumulativeMinutes = cumulative
        let states = (segmentMinutes.count + 1) * Self.phaseCount
        var logs = [Double](repeating: -.infinity, count: states)
        var running = [Double](repeating: 0, count: segmentMinutes.count + 1)
        switch start {
        case .atStation:
            logs[TrainPhase.stopped.rawValue] = 0
            startedMoving = false
        case .moving(let minutes):
            logs[TrainPhase.accelerating.rawValue] = log(0.5)
            logs[TrainPhase.cruising.rawValue] = log(0.5)
            running[0] = max(0, minutes) * 60
            startedMoving = true
        }
        logProbabilities = logs
        runningSeconds = running
    }

    init(route: NapRoute, start: Start = .atStation) {
        self.init(segmentMinutes: route.segmentMinutes, parameters: .forLine(route.line), start: start)
    }

    // MARK: Filtering

    /// One forward step of `dt` seconds with (optional) observations.
    mutating func step(_ features: MotionFeatures?, dt: TimeInterval) {
        guard dt > 0 else { return }
        let K = segmentCount
        let p = parameters
        let probability = logProbabilities.map { exp($0) }
        var predicted = [Double](repeating: 0, count: stateCount)
        var inflow = [Double](repeating: 0, count: K + 1)

        func leave(_ meanSeconds: Double) -> Double { 1 - exp(-dt / max(meanSeconds, 1)) }

        for k in 0...K {
            let fraction = runFraction(k)
            let timing = timingCurve(k)
            let dwell = k == 0 ? p.boardingDwellSeconds : p.dwellSeconds

            // Stopped at station k.
            var mass = probability[index(k, .stopped)]
            var go = leave(dwell)
            predicted[index(k, .stopped)] += mass * (1 - go)
            predicted[index(k, .accelerating)] += mass * go

            // Accelerating.
            mass = probability[index(k, .accelerating)]
            let done = leave(p.accelerationSeconds)
            predicted[index(k, .accelerating)] += mass * (1 - done)
            predicted[index(k, .cruising)] += mass * done

            // Cruising.
            mass = probability[index(k, .cruising)]
            let rate = p.backgroundBrakeRate
                + p.endBrakeRate * Self.sigmoid((fraction - timing.brakeOnset) / timing.slack)
            let brake = 1 - exp(-dt * rate)
            predicted[index(k, .cruising)] += mass * (1 - brake)
            predicted[index(k, .braking)] += mass * brake

            // Braking.
            mass = probability[index(k, .braking)]
            let stop = leave(p.brakingSeconds)
            let coast = min(p.coastFraction * stop, 1 - stop)
            predicted[index(k, .braking)] += mass * (1 - stop - coast)
            predicted[index(k, .cruising)] += mass * coast
            if k < K {
                let station = Self.sigmoid((fraction - timing.stationOnset) / timing.slack)
                predicted[index(k + 1, .stopped)] += mass * stop * station
                inflow[k + 1] += mass * stop * station
                predicted[index(k, .holding)] += mass * stop * (1 - station)
            } else {
                // Past the destination there is nothing further to count.
                predicted[index(k, .stopped)] += mass * stop
            }

            // Holding between stations.
            mass = probability[index(k, .holding)]
            go = leave(p.holdSeconds)
            predicted[index(k, .holding)] += mass * (1 - go)
            predicted[index(k, .accelerating)] += mass * go
        }

        // Running time per segment: mass that stayed keeps its clock (+dt unless holding);
        // mass that just arrived at a station starts from 0.
        var running = runningSeconds
        for k in 0...K {
            var before = 0.0
            var after = 0.0
            for phase in 0..<Self.phaseCount {
                before += probability[k * Self.phaseCount + phase]
                after += predicted[k * Self.phaseCount + phase]
            }
            let stayed = max(after - inflow[k], 0)
            let movingShare = before > 1e-300 ? 1 - probability[index(k, .holding)] / before : 1
            running[k] = after > 1e-300 ? stayed * (runningSeconds[k] + dt * movingShare) / after : 0
        }
        runningSeconds = running

        var logs = [Double](repeating: -.infinity, count: stateCount)
        for k in 0...K {
            for phase in TrainPhase.allCases {
                let i = index(k, phase)
                guard predicted[i] > 0 else { continue }
                logs[i] = log(predicted[i]) + Self.logLikelihood(phase, features, parameters: p)
            }
        }
        let total = Self.logSumExp(logs)
        if total.isFinite {
            logProbabilities = logs.map { $0 - total }
        } else {
            // Every state impossible (cannot happen with floored emissions): keep the prediction.
            let sum = predicted.reduce(0, +)
            logProbabilities = predicted.map { sum > 0 && $0 > 0 ? log($0 / sum) : -.infinity }
        }
        elapsedSeconds += dt
    }

    /// Predicts `seconds` ahead without observations, in epochs of `epoch` seconds.
    mutating func advance(by seconds: TimeInterval, epoch: TimeInterval = 5) {
        guard seconds > 0, epoch > 0 else { return }
        var left = seconds
        while left > 1e-9 {
            let dt = min(epoch, left)
            step(nil, dt: dt)
            left -= dt
        }
    }

    // MARK: Estimate

    func estimate() -> Estimate {
        let K = segmentCount
        let probability = logProbabilities.map { exp($0) }
        var segments = [Double](repeating: 0, count: K + 1)
        var phases = [Double](repeating: 0, count: Self.phaseCount)
        for k in 0...K {
            for phase in 0..<Self.phaseCount {
                let value = probability[k * Self.phaseCount + phase]
                segments[k] += value
                phases[phase] += value
            }
        }
        let remaining = (0...K).map { remainingMinutes(segment: $0) }
        let mean = zip(segments, remaining).reduce(0.0) { $0 + $1.0 * $1.1 }
        let order = (0...K).sorted { remaining[$0] < remaining[$1] }
        var accumulated = 0.0
        var early = remaining[order[order.count - 1]]
        for k in order {
            accumulated += segments[k]
            if accumulated >= Self.earlyQuantile {
                early = remaining[k]
                break
            }
        }
        let mostLikely = (0...K).max { segments[$0] < segments[$1] } ?? 0
        let phaseIndex = (0..<Self.phaseCount).max { phases[$0] < phases[$1] } ?? 0
        let stops = segments.enumerated().reduce(0.0) { $0 + Double($1.offset) * $1.element }
        return Estimate(segmentPosterior: segments, phasePosterior: phases, mostLikelySegment: mostLikely,
                        likelyPhase: TrainPhase(rawValue: phaseIndex) ?? .cruising, expectedStopsPassed: stops,
                        arrivedProbability: segments[K], remainingMinutesMean: mean,
                        remainingMinutesEarly: early)
    }

    /// Scheduled minutes left if the train is in segment `k`.
    func remainingMinutes(segment k: Int) -> Double {
        let K = segmentCount
        guard k < K else { return 0 }
        let covered = cumulativeMinutes[k] + min(runningSeconds[k] / 60, segmentMinutes[k])
        return max(0, cumulativeMinutes[K] - covered)
    }

    // MARK: Model pieces

    private func index(_ k: Int, _ phase: TrainPhase) -> Int { k * Self.phaseCount + phase.rawValue }

    /// Share of segment k's scheduled minutes already run.
    private func runFraction(_ k: Int) -> Double {
        guard k < segmentCount else { return 1 }
        return runningSeconds[k] / max(segmentMinutes[k] * 60, 1)
    }

    /// Where the braking hazard and the station probability switch on, and how sharply.
    private func timingCurve(_ k: Int) -> (brakeOnset: Double, stationOnset: Double, slack: Double) {
        let minutes = k < segmentCount ? segmentMinutes[k] : 1
        let slack = max(parameters.minimumRelativeSlack, parameters.timingSlackMinutes / max(minutes, 0.1))
        var brakeOnset = 1 - 2 * slack
        var stationOnset = 1 - 4 * slack
        if k == 0 && startedMoving {
            // The user may have started the nap later than they said: be generous.
            brakeOnset *= 0.5
            stationOnset *= 0.5
        }
        return (brakeOnset, stationOnset, slack)
    }

    // Emission means are natural logs of g (vibration, sustained), g/s (jerk).
    private static let still = (vibration: log(0.004), sustained: log(0.003), jerk: log(0.0005))
    private static let accelerating = (vibration: log(0.015), sustained: log(0.05), jerk: log(0.003))
    private static let cruising = (vibration: log(0.02), sustained: log(0.006), jerk: log(0.002))
    private static let braking = (vibration: log(0.013), sustained: log(0.06), jerk: log(0.004))
    private static let spread = (vibration: 0.5, sustained: 0.7, jerk: 1.0)
    /// Lowest log-density term (z ≈ 3.5): one odd window cannot dominate.
    private static let floor = -6.0

    static func logLikelihood(_ phase: TrainPhase, _ features: MotionFeatures?, parameters: Parameters) -> Double {
        guard let f = features else { return 0 }
        let mean: (vibration: Double, sustained: Double, jerk: Double)
        switch phase {
        case .stopped, .holding: mean = still
        case .accelerating: mean = accelerating
        case .cruising: mean = cruising
        case .braking: mean = braking
        }
        var total = gauss(log(max(f.vibration, 1e-4)), mean.vibration, spread.vibration)
        total += gauss(log(max(f.sustainedAcceleration, 1e-4)), mean.sustained, spread.sustained)
        if let jerk = f.jerk {
            total += gauss(log(max(jerk, 1e-5)), mean.jerk, spread.jerk)
        }
        if let speed = f.speed {
            let v = parameters.cruiseSpeed
            switch phase {
            case .stopped, .holding: total += gauss(speed, 0, 1.0)
            case .cruising: total += gauss(speed, 0.85 * v, 0.25 * v)
            case .accelerating, .braking: total += gauss(speed, 0.45 * v, 0.3 * v)
            }
        }
        if let change = f.speedChange {
            switch phase {
            case .stopped, .holding: total += gauss(change, 0, 0.05)
            case .cruising: total += gauss(change, 0, 0.12)
            case .accelerating: total += gauss(change, 0.45, 0.25)
            case .braking: total += gauss(change, -0.55, 0.25)
            }
        }
        return total
    }

    private static func gauss(_ x: Double, _ mean: Double, _ sd: Double) -> Double {
        let z = (x - mean) / sd
        return max(-0.5 * z * z, floor) - log(sd)
    }

    static func sigmoid(_ x: Double) -> Double { 1 / (1 + exp(-x)) }

    // MARK: Persistence

    /// JSON that survives the -infinity log probabilities of impossible states.
    static func encode(_ filter: ArrivalHMM) -> Data? {
        let encoder = JSONEncoder()
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf",
                                                                      negativeInfinity: "-inf", nan: "nan")
        return try? encoder.encode(filter)
    }

    static func decode(_ data: Data) -> ArrivalHMM? {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf",
                                                                        negativeInfinity: "-inf", nan: "nan")
        return try? decoder.decode(ArrivalHMM.self, from: data)
    }

    static func logSumExp(_ values: [Double]) -> Double {
        guard let top = values.max(), top.isFinite else { return -.infinity }
        return top + log(values.reduce(0.0) { $0 + exp($1 - top) })
    }
}
