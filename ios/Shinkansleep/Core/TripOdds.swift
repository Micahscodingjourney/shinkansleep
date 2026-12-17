//
//  TripOdds.swift
//  Shinkansleep — Core
//
//  Wave 1 (docs/WAVE1.md §3, feature A): turns a `TrainPlan` with transfer legs and an
//  optional "arrive by" into `ConnectionOdds` input for one day, and computes the odds.
//  Pure: every input is a parameter. Odds only inform (the decision card, the Live
//  Activity); they never move an alarm. `WakePlanner.decide` still looks at the first leg only.
//
//  Also here, so the Linux CI can test them: the wire shape of
//  `GET /v1/delay-distribution` and the small cache `DistributionStore` keeps.
//

import Foundation

enum TripOdds {
    /// A confirmed live delay is applied to a leg only when the status was fetched within
    /// this window around the leg's scheduled departure. Older (or much earlier) news says
    /// nothing about that train, so the forecast distribution is used instead.
    static let liveStatusWindow: TimeInterval = 2 * 60 * 60

    /// The legs of `plan` on the day of `day`, with times resolved to dates and a delay
    /// distribution per leg, ready for `ConnectionOdds.compute(legs:deadline:)`.
    ///
    /// - `day`: any instant on the *wake* day, as for `WakePlanner.decide(on:)`. The first
    ///   leg departs at `WakePlanner.departureDate` (rolls past midnight like the planner);
    ///   each later leg departs at the first matching clock time at or after the previous
    ///   leg's departure.
    /// - Arrival of the first leg = departure + `firstLegRideMinutes`. When that is unknown
    ///   and there is a next leg, the arrival is assumed to leave exactly the minimum
    ///   transfer time (a tight connection, conservative); with no next leg it is the
    ///   departure itself (so `odds` returns nil for a deadline it can't judge).
    /// - Delay per leg: a confirmed live delay from `statuses` (kind `.delayed` with minutes,
    ///   or `.suspended` → the 60+ bin), fetched within `liveStatusWindow` of the leg's
    ///   departure, beats the forecast `distributions[line]`; with neither, the leg uses
    ///   `DelayDistribution.fallback(line:)`.
    static func legs(for plan: TrainPlan, on day: Date,
                     distributions: [ShinkansenLine: DelayDistribution],
                     statuses: [ShinkansenLine: LineStatus],
                     calendar: Calendar) -> [OddsLeg] {
        let wake = WakePlanner.wakeDate(for: plan, onDayOf: day, calendar: calendar)
        let firstDeparture = WakePlanner.departureDate(for: plan, wakeDate: wake, calendar: calendar)

        // Departures of every leg, in order.
        var departures: [Date] = [firstDeparture]
        for leg in plan.transfers {
            let previous = departures[departures.count - 1]
            departures.append(time(leg.departureTime, onOrAfter: previous, calendar: calendar))
        }

        var result: [OddsLeg] = []
        let lines = plan.legLines
        for index in lines.indices {
            let line = lines[index]
            let departure = departures[index]
            let arrival: Date
            if index == 0 {
                if let ride = plan.firstLegRideMinutes {
                    arrival = departure.addingTimeInterval(TimeInterval(max(0, ride) * 60))
                } else if let next = plan.transfers.first {
                    let tight = departures[1].addingTimeInterval(-TimeInterval(max(0, next.minTransferMinutes) * 60))
                    arrival = max(departure, tight)
                } else {
                    arrival = departure
                }
            } else {
                let ride = plan.transfers[index - 1].rideMinutes
                arrival = departure.addingTimeInterval(TimeInterval(max(0, ride) * 60))
            }
            // The walk out of this leg is the next leg's transfer time.
            let transfer = index < plan.transfers.count ? plan.transfers[index].minTransferMinutes : 0
            let delay = delayDistribution(line: line, departure: departure,
                                          distributions: distributions, statuses: statuses)
            result.append(OddsLeg(line: line, scheduledDeparture: departure, scheduledArrival: arrival,
                                  delay: delay, minTransferMinutes: max(0, transfer)))
        }
        return result
    }

    /// "Will I make it?" for `plan` on the day of `day`; see `legs(for:on:distributions:statuses:calendar:)`.
    ///
    /// Returns nil when there is nothing to judge: a single-leg plan without `arriveBy`, or a
    /// single-leg plan whose ride time (`firstLegRideMinutes`) is unknown. The deadline is
    /// `arriveBy` at the first matching clock time at or after the first departure.
    static func odds(for plan: TrainPlan, on day: Date,
                     distributions: [ShinkansenLine: DelayDistribution],
                     statuses: [ShinkansenLine: LineStatus],
                     calendar: Calendar) -> JourneyOdds? {
        if plan.transfers.isEmpty {
            guard plan.arriveBy != nil, plan.firstLegRideMinutes != nil else { return nil }
        }
        let oddsLegs = Self.legs(for: plan, on: day, distributions: distributions, statuses: statuses,
                                 calendar: calendar)
        guard let first = oddsLegs.first else { return nil }
        let deadline = plan.arriveBy.map { Self.time($0, onOrAfter: first.scheduledDeparture, calendar: calendar) }
        return ConnectionOdds.compute(legs: oddsLegs, deadline: deadline)
    }

    /// The delay distribution for one leg: confirmed live news first, then the forecast,
    /// then the fail-safe fallback.
    static func delayDistribution(line: ShinkansenLine, departure: Date,
                                  distributions: [ShinkansenLine: DelayDistribution],
                                  statuses: [ShinkansenLine: LineStatus]) -> DelayDistribution {
        if let status = statuses[line], status.line == line,
           abs(departure.timeIntervalSince(status.fetchedAt)) <= liveStatusWindow {
            switch status.kind {
            case .delayed:
                if let minutes = status.delayMinutes {
                    return .known(line: line, delayMinutes: minutes)
                }
            case .suspended:
                return .known(line: line, delayMinutes: DelayDistribution.binLowerEdges[DelayDistribution.binLowerEdges.count - 1])
            case .normal, .notice, .unknown:
                break
            }
        }
        if let forecast = distributions[line], forecast.line == line { return forecast }
        return .fallback(line: line)
    }

    /// The first instant at or after `reference` whose clock time is `components` (hour, minute).
    static func time(_ components: DateComponents, onOrAfter reference: Date, calendar: Calendar) -> Date {
        func on(_ day: Date) -> Date {
            var parts = calendar.dateComponents([.year, .month, .day], from: day)
            parts.hour = components.hour ?? 0
            parts.minute = components.minute ?? 0
            parts.second = 0
            return calendar.date(from: parts) ?? calendar.startOfDay(for: day)
        }
        let sameDay = on(reference)
        if sameDay >= reference { return sameDay }
        let nextDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: reference))
            ?? reference.addingTimeInterval(24 * 60 * 60)
        return on(nextDay)
    }
}

// MARK: - Wire: GET /v1/delay-distribution

/// Response of `GET /v1/delay-distribution?line=&at=` (docs/WAVE1.md §4):
/// `{ line, at, bins:[0,5,10,15,30,60], probabilities:[6], source, coverage, modelVersion, generatedAt }`.
/// Dates stay strings here; the app only needs the distribution.
struct DelayDistributionWire: Decodable, Sendable, Equatable {
    var line: String
    var at: String?
    var bins: [Int]
    var probabilities: [Double]
    var source: String
    var coverage: Double?
    var modelVersion: String?
    var generatedAt: String?

    /// The distribution, or nil when the response doesn't fit the contract (other line,
    /// other bins, wrong count, no probability mass). Callers then use the fallback.
    func distribution(expecting expected: ShinkansenLine) -> DelayDistribution? {
        guard ShinkansenLine(rawValue: line) == expected,
              bins == DelayDistribution.binLowerEdges,
              probabilities.count == DelayDistribution.binLowerEdges.count,
              probabilities.allSatisfy({ $0.isFinite && $0 >= 0 }),
              probabilities.reduce(0, +) > 0
        else { return nil }
        let validCoverage = coverage.flatMap { $0.isFinite && (0...1).contains($0) ? $0 : nil }
        return DelayDistribution(line: expected, probabilities: probabilities, source: source,
                                 coverage: validCoverage)
    }

    /// Decodes and validates a response body; nil on any problem.
    static func parse(_ data: Data, expecting line: ShinkansenLine) -> DelayDistribution? {
        guard let wire = try? JSONDecoder().decode(DelayDistributionWire.self, from: data) else { return nil }
        return wire.distribution(expecting: line)
    }
}

// MARK: - Cache

/// The distributions fetched for (line, departure time), with when they were fetched.
/// Pure value type; `DistributionStore` owns one.
struct DistributionCache: Sendable, Equatable {
    struct Entry: Sendable, Equatable {
        var line: ShinkansenLine
        var at: Date
        var distribution: DelayDistribution
        var fetchedAt: Date
    }

    /// Don't refetch an entry younger than this.
    static let refreshAfter: TimeInterval = 30 * 60
    /// Serve an entry at most this long after it was fetched; older → fallback.
    static let serveFor: TimeInterval = 2 * 60 * 60
    /// A cached distribution answers for departures this close to the one it was fetched for.
    static let matchWindow: TimeInterval = 30 * 60

    private(set) var entries: [Entry] = []

    /// True when there is no entry for `line` near `at` younger than `refreshAfter`.
    func needsFetch(line: ShinkansenLine, at: Date, now: Date) -> Bool {
        guard let entry = closest(line: line, at: at) else { return true }
        return now.timeIntervalSince(entry.fetchedAt) >= Self.refreshAfter
            || entry.fetchedAt > now.addingTimeInterval(60) // clock moved back: refetch
    }

    /// The cached distribution for `line` around `at`, or `DelayDistribution.fallback(line:)`
    /// when there is none or it is older than `serveFor`.
    func distribution(for line: ShinkansenLine, at: Date, now: Date) -> DelayDistribution {
        guard let entry = closest(line: line, at: at),
              now.timeIntervalSince(entry.fetchedAt) < Self.serveFor
        else { return .fallback(line: line) }
        return entry.distribution
    }

    /// Stores (or replaces) the distribution for (line, at).
    mutating func store(_ distribution: DelayDistribution, line: ShinkansenLine, at: Date, fetchedAt: Date) {
        entries.removeAll { $0.line == line && abs($0.at.timeIntervalSince(at)) < 60 }
        entries.append(Entry(line: line, at: at, distribution: distribution, fetchedAt: fetchedAt))
    }

    /// Drops entries that can no longer be served.
    mutating func prune(now: Date) {
        entries.removeAll { now.timeIntervalSince($0.fetchedAt) >= Self.serveFor }
    }

    private func closest(line: ShinkansenLine, at: Date) -> Entry? {
        entries
            .filter { $0.line == line && abs($0.at.timeIntervalSince(at)) <= Self.matchWindow }
            .min { abs($0.at.timeIntervalSince(at)) < abs($1.at.timeIntervalSince(at)) }
    }
}
