//
//  TripOddsProvider.swift
//  Shinkansleep — Core
//
//  Wave 1 integration: the decision card and Live Activity (`JourneyOddsMonitor`) ask a
//  `JourneyOddsProviding` for the journey; this one uses the plan's changes of train and
//  "arrive by" (`TripOdds`). Plans with neither fall back to `SingleLegOddsProvider`.
//  Read-only: it never moves an alarm.
//

import Foundation

struct TripOddsProvider: JourneyOddsProviding {
    func journey(for plan: TrainPlan, occurrence: Date, statuses: [ShinkansenLine: LineStatus],
                 distributions: [ShinkansenLine: DelayDistribution], defaultRideMinutes: Int,
                 now: Date, calendar: Calendar) -> OddsJourney? {
        guard !plan.transfers.isEmpty || plan.arriveBy != nil else {
            return SingleLegOddsProvider().journey(for: plan, occurrence: occurrence, statuses: statuses,
                                                   distributions: distributions,
                                                   defaultRideMinutes: defaultRideMinutes,
                                                   now: now, calendar: calendar)
        }
        var legs = TripOdds.legs(for: plan, on: occurrence, distributions: distributions,
                                 statuses: statuses, calendar: calendar)
        guard !legs.isEmpty else { return nil }
        // A single leg with an unknown ride time: assume the app-wide ride length so an
        // "arrive by" can still be judged.
        if legs.count == 1, plan.firstLegRideMinutes == nil {
            legs[0].scheduledArrival = legs[0].scheduledDeparture
                .addingTimeInterval(TimeInterval(max(1, defaultRideMinutes) * 60))
        }
        let deadline = plan.arriveBy.map {
            TripOdds.time($0, onOrAfter: legs[0].scheduledDeparture, calendar: calendar)
        }
        return OddsJourney(legs: legs, deadline: deadline)
    }
}
