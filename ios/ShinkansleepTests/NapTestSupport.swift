//
//  NapTestSupport.swift
//  ShinkansleepTests
//
//  Synthetic train rides for the nap alarm tests: a seeded generator of motion features per
//  5-second epoch (stopped, accelerating, cruising, braking, holding), with GNSS speed only
//  outside tunnels. The feature centres are the same physical values the HMM assumes; the
//  noise is independent, so the tests check the filter, not a copy of it.
//

import Foundation
@testable import Shinkansleep

/// SplitMix64: small, seedable, identical on every platform.
struct NapRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in [0, 1).
    mutating func uniform() -> Double { Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0) }

    /// Standard normal (Box-Muller).
    mutating func normal() -> Double {
        let u1 = max(uniform(), 1e-12)
        let u2 = uniform()
        return (-2 * log(u1)).squareRoot() * cos(2 * Double.pi * u2)
    }
}

struct NapHold {
    var segment: Int
    /// Where in the segment's cruise the train stops (0...1).
    var atFraction: Double
    var seconds: Double
}

enum NapTraceSimulator {
    struct Epoch {
        /// Seconds since the nap started (start of the epoch).
        var t: TimeInterval
        var phase: TrainPhase
        /// True segment (station stops made since boarding).
        var segment: Int
        var features: MotionFeatures
    }

    static let epoch: TimeInterval = 5
    static let noise = 0.3

    /// Typical sensor readings per phase: vibration (g), sustained horizontal accel (g), jerk (g/s).
    static func centre(_ phase: TrainPhase) -> (vibration: Double, sustained: Double, jerk: Double) {
        switch phase {
        case .stopped, .holding: return (vibration: 0.004, sustained: 0.003, jerk: 0.0005)
        case .accelerating: return (vibration: 0.015, sustained: 0.05, jerk: 0.003)
        case .cruising: return (vibration: 0.02, sustained: 0.006, jerk: 0.002)
        case .braking: return (vibration: 0.013, sustained: 0.06, jerk: 0.004)
        }
    }

    /// A ride over `segments` (minutes each, dwell at the segment's first stop included),
    /// ending with `lastDwell` seconds stopped at the destination.
    static func trace(segments: [Double], parameters p: ArrivalHMM.Parameters, seed: UInt64,
                      hold: NapHold? = nil, startStopped: Bool = true, lastDwell: TimeInterval = 60,
                      tunnel: @escaping (TimeInterval) -> Bool = { _ in true }) -> [Epoch] {
        var rng = NapRandom(seed: seed)
        var out: [Epoch] = []
        var t: TimeInterval = 0
        let vmax = p.cruiseSpeed

        func emit(_ phase: TrainPhase, _ seconds: Double, _ k: Int, _ speed: (Double, Double) -> (Double, Double)) {
            let n = Int((seconds / epoch).rounded())
            guard n > 0 else { return }
            for i in 0..<n {
                let x = (Double(i) + 0.5) / Double(n)
                let (v, dv) = speed(x, seconds)
                let c = centre(phase)
                let vibration = exp(log(c.vibration) + noise * rng.normal())
                let sustained = exp(log(c.sustained) + noise * rng.normal())
                let jerk = exp(log(c.jerk) + noise * rng.normal())
                var features = MotionFeatures(vibration: vibration, sustainedAcceleration: sustained, jerk: jerk)
                let speedNoise = rng.normal()
                let changeNoise = rng.normal()
                if !tunnel(t) {
                    features.speed = max(0, v + speedNoise * 0.5)
                    features.speedChange = dv + changeNoise * 0.05
                }
                out.append(Epoch(t: t, phase: phase, segment: k, features: features))
                t += epoch
            }
        }

        for (k, minutes) in segments.enumerated() {
            let total = minutes * 60
            var dwell = k == 0 ? p.boardingDwellSeconds : p.dwellSeconds
            if k == 0 && !startStopped { dwell = 0 }
            let run = total - dwell
            var accelerate = p.accelerationSeconds
            var brake = p.brakingSeconds
            var cruise = run - accelerate - brake
            if cruise < 0 {
                let scale = run / (accelerate + brake)
                accelerate *= scale
                brake *= scale
                cruise = 0
            }
            emit(.stopped, dwell, k) { _, _ in (0, 0) }
            emit(.accelerating, accelerate, k) { x, s in (vmax * x, vmax / s) }
            if let hold, hold.segment == k {
                let first = cruise * hold.atFraction
                emit(.cruising, first, k) { _, _ in (vmax, 0) }
                emit(.braking, brake, k) { x, s in (vmax * (1 - x), -vmax / s) }
                emit(.holding, hold.seconds, k) { _, _ in (0, 0) }
                emit(.accelerating, accelerate, k) { x, s in (vmax * x, vmax / s) }
                emit(.cruising, cruise - first, k) { _, _ in (vmax, 0) }
            } else {
                emit(.cruising, cruise, k) { _, _ in (vmax, 0) }
            }
            emit(.braking, brake, k) { x, s in (vmax * (1 - x), -vmax / s) }
        }
        emit(.stopped, lastDwell, segments.count) { _, _ in (0, 0) }
        return out
    }

    /// Runs the filter over a trace; returns the estimate after each epoch.
    static func run(_ filter: inout ArrivalHMM, _ trace: [Epoch]) -> [ArrivalHMM.Estimate] {
        trace.map { epoch in
            filter.step(epoch.features, dt: Self.epoch)
            return filter.estimate()
        }
    }
}
