//
//  JourneyActivityAttributes.swift
//  Shinkansleep — Shared (app + widget extension)
//
//  The "journey mode" Live Activity: from the night before (sleeping) through the alarm,
//  the walk and the platform until the train has arrived. The app starts, updates and ends it
//  (`Services/JourneyActivityController.swift`); the widget extension draws it
//  (`ShinkansleepWidgets/JourneyLiveActivity.swift`).
//

import ActivityKit
import Foundation

struct JourneyActivityAttributes: ActivityAttributes, Sendable, Hashable {
    /// Everything that changes during the journey.
    struct ContentState: Codable, Sendable, Hashable {
        var phase: JourneyPhase
        /// When the alarm rings (after any delay shift).
        var wakeAt: Date
        /// The plan's normal wake time for this occurrence.
        var normalWakeAt: Date
        /// Scheduled departure + confirmed delay.
        var expectedDeparture: Date
        /// Arrival at the destination (expected departure + ride).
        var expectedArrival: Date
        /// Confirmed delay in minutes (0 when on time / unknown).
        var delayMinutes: Int
        var statusKind: LineStatusKind
        /// 0 at the alarm, 1 at departure.
        var progress: Double
        /// e.g. "Leave home 7:10".
        var nextMilestoneText: String
        var nextMilestoneAt: Date?
        /// Night-before sentence: "Alarm 6:30, may shift to 6:50 if delays hold".
        var nightNote: String?
        /// e.g. "Platform in 12 min" or the operator message.
        var platformHint: String?
        /// When the app last had fresh data (shown when the content goes stale).
        var updatedAt: Date
        /// Wave 1 (decide): P(on time) for journeys with a connection or an arrive-by time
        /// (`ConnectionOdds`, recomputed on every refresh); nil when there is nothing to ask.
        var pOnTime: Double? = nil
        /// The line of the train the user is most likely to miss, display name ("Yamanote").
        var weakestLegLine: String? = nil
        /// The best alternative when it beats staying, e.g. "Leave 10 min earlier · 92%".
        var suggestion: String? = nil
        /// Wave 2 (networkui): stations until the next train towards the user's direction
        /// reaches their station (live positions, walking/platform phases only); nil when unknown.
        var stationsAway: Int? = nil

        /// Minutes until the expected departure at `now` (rounded up, never negative).
        func minutesToDeparture(at now: Date) -> Int {
            let seconds = expectedDeparture.timeIntervalSince(now)
            return seconds > 0 ? Int((seconds / 60).rounded(.up)) : 0
        }

        /// True before the alarm rings (night-before state).
        var isNight: Bool { phase < .gettingReady }

        /// 0...100 for display, nil without odds.
        var percentOnTime: Int? {
            guard let pOnTime, pOnTime.isFinite else { return nil }
            return Int((min(1, max(0, pOnTime)) * 100).rounded())
        }
    }

    var planID: UUID
    var planLabel: String
    var line: ShinkansenLine
    var departureStation: String
    /// `TrainLivery` / `TrainLiveryStyle` id.
    var liveryID: String
}
