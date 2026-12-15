//
//  SnoozePolicy.swift
//  Shinkansleep — Core
//
//  "Can I snooze?" answered honestly: only as long as the user still makes the train.
//

import Foundation

/// What the alarm screen may offer when it is ringing.
enum SnoozeOffer: Sendable, Equatable {
    /// Snoozing `minutes` (a multiple of 5) still leaves the full prep time before departure.
    case safe(minutes: Int)
    /// No snooze fits; the train leaves in `minutesToDeparture` (rounded down, never negative).
    case unsafe(minutesToDeparture: Int)
}

extension SnoozeOffer {
    /// One-sentence copy for the alarm screen, e.g. "No snooze, train in 38 min".
    var message: String {
        switch self {
        case .safe(let minutes): "You can snooze \(minutes) min and still make your train."
        case .unsafe(let minutes): "No snooze, train in \(minutes) min."
        }
    }

    var isSafe: Bool {
        if case .safe = self { true } else { false }
    }
}

enum SnoozePolicy {
    /// Snoozes come in multiples of this.
    static let stepMinutes = WakePlanner.stepMinutes
    /// Default longest single snooze.
    static let defaultMaxSnoozeMinutes = 15

    /// The largest snooze (multiple of 5, at most `maxSnoozeMinutes`) that keeps the user on
    /// time, i.e. `now + snooze <= latest safe wake` where latest safe wake = scheduled
    /// departure + assumed delay − prep (see `WakePlanner.latestSafeWake`). Only a confirmed
    /// delay (or the capped extra sleep) counts; missing or stale data assumes on time.
    static func evaluate(plan: TrainPlan, decision: WakeDecision, now: Date, calendar: Calendar,
                         maxSnoozeMinutes: Int = defaultMaxSnoozeMinutes) -> SnoozeOffer {
        let latestSafe = WakePlanner.latestSafeWake(plan: plan, decision: decision, calendar: calendar)
        let departure = WakePlanner.expectedDeparture(plan: plan, decision: decision, calendar: calendar)
        let roomMinutes = Int((latestSafe.timeIntervalSince(now) / 60).rounded(.down))
        let limit = min(max(0, maxSnoozeMinutes), roomMinutes)
        let snooze = limit > 0 ? (limit / stepMinutes) * stepMinutes : 0
        if snooze >= stepMinutes { return .safe(minutes: snooze) }
        let toDeparture = max(0, Int((departure.timeIntervalSince(now) / 60).rounded(.down)))
        return .unsafe(minutesToDeparture: toDeparture)
    }
}
