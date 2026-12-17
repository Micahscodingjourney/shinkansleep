//
//  ConnectionOdds.swift
//  Shinkansleep — Core
//
//  Wave 1 contract (docs/WAVE1.md §2). Pure: turns per-leg delay distributions and
//  transfer slack into "will I make it?" probabilities. Numbers come from code only;
//  UI and language models may quote them but never compute them.
//

import Foundation

// MARK: - DelayDistribution

/// Discrete delay distribution for one leg ("trains on line L around time t").
/// Bins are fixed so device and server agree (backend `/v1/delay-distribution`).
struct DelayDistribution: Codable, Sendable, Equatable {
    /// Lower edge of each bin in minutes: [0,5), [5,10), [10,15), [15,30), [30,60), [60,∞).
    /// The last bin also covers suspension.
    static let binLowerEdges: [Int] = [0, 5, 10, 15, 30, 60]
    /// Representative minutes used when convolving (midpoint; last bin uses 75).
    static let binRepresentative: [Int] = [2, 7, 12, 22, 45, 75]

    var line: ShinkansenLine
    /// One probability per bin, sums to 1 (normalized on init).
    var probabilities: [Double]
    /// "live", "model", "prior" or "fallback".
    var source: String
    /// Coverage the server promises for its intervals (e.g. 0.9), nil if none.
    var coverage: Double?
    /// The exact delay in minutes when it is known (set by `known(line:delayMinutes:)`).
    /// The odds then use this number instead of the bin's representative minutes, so a
    /// confirmed +25 is never treated as the [15,30) bin's +22 (that would be optimistic).
    var exactMinutes: Int? = nil

    init(line: ShinkansenLine, probabilities: [Double], source: String, coverage: Double? = nil) {
        self.line = line
        let count = Self.binLowerEdges.count
        var p = Array(probabilities.prefix(count)).map { $0.isFinite ? max(0, $0) : 0 }
        if p.count < count { p += Array(repeating: 0, count: count - p.count) }
        let sum = p.reduce(0, +)
        self.probabilities = sum > 0 ? p.map { $0 / sum } : [1, 0, 0, 0, 0, 0]
        self.source = source
        self.coverage = coverage
    }

    /// Point mass at a known current delay (live status), e.g. a confirmed +12.
    static func known(line: ShinkansenLine, delayMinutes: Int, source: String = "live") -> DelayDistribution {
        var p = Array(repeating: 0.0, count: binLowerEdges.count)
        p[bin(forMinutes: delayMinutes)] = 1
        var distribution = DelayDistribution(line: line, probabilities: p, source: source)
        distribution.exactMinutes = max(0, delayMinutes)
        return distribution
    }

    /// Minutes used for bin `index` when combining legs: the exact delay when known,
    /// otherwise the bin's representative value.
    func minutes(forBin index: Int) -> Int {
        exactMinutes ?? Self.binRepresentative[index]
    }

    /// Mean delay in minutes (exact when known).
    var expectedMinutes: Double {
        if let exactMinutes { return Double(exactMinutes) }
        return zip(probabilities, Self.binRepresentative).reduce(0.0) { $0 + $1.0 * Double($1.1) }
    }

    /// Fail-safe default when nothing is known: mostly on time with a fat tail.
    static func fallback(line: ShinkansenLine) -> DelayDistribution {
        DelayDistribution(line: line, probabilities: [0.80, 0.10, 0.04, 0.03, 0.02, 0.01], source: "fallback")
    }

    static func bin(forMinutes minutes: Int) -> Int {
        let m = max(0, minutes)
        return (binLowerEdges.lastIndex(where: { $0 <= m }) ?? 0)
    }

    /// P(delay ≥ minutes), using bin lower edges (conservative within a bin).
    func probability(atLeast minutes: Int) -> Double {
        if let exactMinutes { return exactMinutes >= minutes ? 1 : 0 }
        var total = 0.0
        for (i, edge) in Self.binLowerEdges.enumerated() {
            let upper = i + 1 < Self.binLowerEdges.count ? Self.binLowerEdges[i + 1] : Int.max
            if edge >= minutes { total += probabilities[i] }
            else if upper > minutes {
                // Partial bin: assume uniform within [edge, upper); open last bin counts fully.
                if upper == Int.max { total += probabilities[i] }
                else { total += probabilities[i] * Double(upper - minutes) / Double(upper - edge) }
            }
        }
        return min(1, max(0, total))
    }
}

// MARK: - Journey legs

/// One leg of a journey as the odds engine sees it.
struct OddsLeg: Sendable, Equatable {
    var line: ShinkansenLine
    var scheduledDeparture: Date
    var scheduledArrival: Date
    var delay: DelayDistribution
    /// Minimum minutes needed to walk from this leg's arrival to the next leg's platform.
    var minTransferMinutes: Int
}

struct LegOdds: Sendable, Equatable {
    var line: ShinkansenLine
    /// P(the user makes the connection *out of* this leg); 1 for the last leg.
    var pMakeConnection: Double
    /// Scheduled slack minutes to the next leg (nil for the last leg).
    var slackMinutes: Int?
}

struct JourneyOdds: Sendable, Equatable {
    /// P(every connection holds and the user arrives by the deadline). 0...1, rounded to 0.01.
    var pOnTime: Double
    var legs: [LegOdds]
    /// Index of the leg whose connection is the weakest, nil when all are ≥ 0.95.
    var weakestLeg: Int?
    /// Expected arrival delay at the destination in minutes (rounded).
    var expectedArrivalDelayMinutes: Int
}

// MARK: - ConnectionOdds

enum ConnectionOdds {
    /// Compute odds for a journey.
    ///
    /// Model: each leg's arrival delay is its departure delay (from its distribution)
    /// propagated forward; a connection from leg i to leg i+1 holds when
    /// arrivalDelay_i − departureDelay_{i+1} ≤ slack_i − minTransfer_i (the next train
    /// waiting late helps). Legs are treated as independent; correlated network delays
    /// are a wave 3 problem (docs/WAVE1.md §2). `deadline` nil means "connections only".
    static func compute(legs: [OddsLeg], deadline: Date?) -> JourneyOdds {
        guard !legs.isEmpty else {
            return JourneyOdds(pOnTime: 1, legs: [], weakestLeg: nil, expectedArrivalDelayMinutes: 0)
        }
        var legOdds: [LegOdds] = []
        var pAll = 1.0

        for i in legs.indices {
            guard i + 1 < legs.count else {
                legOdds.append(LegOdds(line: legs[i].line, pMakeConnection: 1, slackMinutes: nil))
                break
            }
            let a = legs[i], b = legs[i + 1]
            let slack = Int((b.scheduledDeparture.timeIntervalSince(a.scheduledArrival) / 60).rounded(.down))
            let margin = slack - max(0, a.minTransferMinutes)
            var p = 0.0
            for (ia, pa) in a.delay.probabilities.enumerated() where pa > 0 {
                for (ib, pb) in b.delay.probabilities.enumerated() where pb > 0 {
                    if a.delay.minutes(forBin: ia) - b.delay.minutes(forBin: ib) <= margin { p += pa * pb }
                }
            }
            legOdds.append(LegOdds(line: a.line, pMakeConnection: round2(p), slackMinutes: slack))
            // Multiply the unrounded probabilities: rounding each leg first compounds the error.
            pAll *= min(1, max(0, p))
        }

        // Arrival: last leg's delay vs deadline slack.
        let last = legs[legs.count - 1]
        var pArrive = 1.0
        if let deadline {
            let buffer = Int((deadline.timeIntervalSince(last.scheduledArrival) / 60).rounded(.down))
            pArrive = buffer < 0 ? 0 : 1 - last.delay.probability(atLeast: buffer + 1)
        }
        let expected = last.delay.expectedMinutes

        let weakest = legOdds.enumerated()
            .filter { $0.element.pMakeConnection < 0.95 && $0.element.slackMinutes != nil }
            .min(by: { $0.element.pMakeConnection < $1.element.pMakeConnection })?.offset

        return JourneyOdds(
            pOnTime: round2(pAll * pArrive),
            legs: legOdds,
            weakestLeg: weakest,
            expectedArrivalDelayMinutes: Int(expected.rounded())
        )
    }

    private static func round2(_ x: Double) -> Double { (min(1, max(0, x)) * 100).rounded() / 100 }
}
