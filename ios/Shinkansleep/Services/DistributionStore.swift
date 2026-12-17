//
//  DistributionStore.swift
//  Shinkansleep — Services
//
//  Wave 1 (docs/WAVE1.md §3): the delay distributions for every leg of the enabled plans,
//  fetched from `GET /v1/delay-distribution` during the normal refresh and cached for 30 min.
//  Missing, failed or stale → `DelayDistribution.fallback(line:)`. Information only: nothing
//  here can move an alarm (only `WakePlanner.decide` does that, from the first leg's status).
//  Only line ids and departure times go to the server; plans stay on the device.
//

import Foundation
import Observation

@MainActor
@Observable
final class DistributionStore {
    /// Most requests in one refresh (many plans × legs shouldn't hammer the server).
    static let maxRequestsPerRefresh = 12

    /// Cached distributions per (line, departure time). Observed so views update after a fetch.
    private(set) var cache = DistributionCache()
    /// When the last fetch pass finished, nil if never.
    private(set) var lastFetchedAt: Date?

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let session: URLSession

    init(settings: AppSettings, session: URLSession = .shared) {
        self.settings = settings
        self.session = session
    }

    // MARK: Reading (used by the decision card and TripOdds callers)

    /// The delay distribution for trains on `line` around `at` (a leg's scheduled departure).
    /// Never fails: returns `DelayDistribution.fallback(line:)` when nothing fresh is cached.
    func distribution(for line: ShinkansenLine, at: Date) -> DelayDistribution {
        cache.distribution(for: line, at: at, now: Date())
    }

    /// The distributions for every leg of `plan` on the day of `day` (the wake day, as for
    /// `TripOdds`), keyed by line, ready to pass to `TripOdds.odds(for:on:distributions:statuses:calendar:)`.
    /// When two legs share a line, the first leg's departure wins.
    func distributions(for plan: TrainPlan, on day: Date, calendar: Calendar) -> [ShinkansenLine: DelayDistribution] {
        var result: [ShinkansenLine: DelayDistribution] = [:]
        for leg in Self.legTimes(for: plan, on: day, calendar: calendar) where result[leg.line] == nil {
            result[leg.line] = distribution(for: leg.line, at: leg.at)
        }
        return result
    }

    // MARK: Fetching

    /// Fetches the distributions for every leg of each plan's next occurrence that isn't
    /// cached (younger than 30 min). Errors are swallowed: those legs use the fallback.
    func refresh(plans: [TrainPlan], now: Date = Date(), calendar: Calendar) async {
        // Demo mode has no server distributions; the demo delay comes through the status.
        guard !settings.demoDelayEnabled else { return }
        cache.prune(now: now)
        var wanted: [(line: ShinkansenLine, at: Date)] = []
        for plan in plans where plan.isEnabled {
            guard let wake = WakePlanner.nextOccurrence(of: plan, after: now, calendar: calendar) else { continue }
            for leg in Self.legTimes(for: plan, on: wake, calendar: calendar)
            where cache.needsFetch(line: leg.line, at: leg.at, now: now)
                && !wanted.contains(where: { $0.line == leg.line && abs($0.at.timeIntervalSince(leg.at)) < 60 }) {
                wanted.append((line: leg.line, at: leg.at))
            }
        }
        guard !wanted.isEmpty else { return }

        let client = DelayAPIClient(baseURL: settings.backendURL, session: session)
        let results = await withTaskGroup(of: (ShinkansenLine, Date, DelayDistribution?).self) { group in
            for item in wanted.prefix(Self.maxRequestsPerRefresh) {
                group.addTask {
                    let distribution = try? await client.delayDistribution(line: item.line, at: item.at)
                    return (item.line, item.at, distribution)
                }
            }
            var collected: [(ShinkansenLine, Date, DelayDistribution?)] = []
            for await result in group { collected.append(result) }
            return collected
        }
        let fetchedAt = Date()
        for (line, at, distribution) in results {
            guard let distribution else { continue } // error or 404 → fallback when read
            cache.store(distribution, line: line, at: at, fetchedAt: fetchedAt)
        }
        lastFetchedAt = fetchedAt
    }

    /// (line, scheduled departure) of each leg of `plan` on the day of `day`.
    static func legTimes(for plan: TrainPlan, on day: Date, calendar: Calendar) -> [(line: ShinkansenLine, at: Date)] {
        TripOdds.legs(for: plan, on: day, distributions: [:], statuses: [:], calendar: calendar)
            .map { (line: $0.line, at: $0.scheduledDeparture) }
    }
}
