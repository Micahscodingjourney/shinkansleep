//
//  Journey.swift
//  Shinkansleep — Core
//
//  The morning as a timeline, from sleeping to arriving. Pure: the Live Activity /
//  Dynamic Island asks `JourneyTimeline.compute` for a snapshot whenever it refreshes.
//

import Foundation

// MARK: - Shared timing helpers

extension WakePlanner {
    /// Delay minutes that a decision lets us rely on: the confirmed delay for `.delayed`,
    /// the granted extra sleep for `.capped` (the true delay is at least that, so this is
    /// the conservative estimate), and 0 for every other reason.
    static func assumedDelayMinutes(for decision: WakeDecision) -> Int {
        switch decision.reason {
        case .delayed(let minutes): max(0, minutes)
        case .capped: max(0, decision.extraSleepMinutes)
        case .onTime, .suspended, .noData, .stale, .belowThreshold: 0
        }
    }

    /// The plan's normal wake time for the day of `decision` (its wake time minus extra sleep).
    static func normalWake(for decision: WakeDecision) -> Date {
        decision.wakeAt.addingTimeInterval(TimeInterval(-max(0, decision.extraSleepMinutes) * 60))
    }

    /// Scheduled departure for the day of `decision`.
    static func scheduledDeparture(plan: TrainPlan, decision: WakeDecision, calendar: Calendar) -> Date {
        departureDate(for: plan, wakeDate: normalWake(for: decision), calendar: calendar)
    }

    /// Departure the user should plan around: scheduled departure + assumed delay.
    static func expectedDeparture(plan: TrainPlan, decision: WakeDecision, calendar: Calendar) -> Date {
        scheduledDeparture(plan: plan, decision: decision, calendar: calendar)
            .addingTimeInterval(TimeInterval(assumedDelayMinutes(for: decision) * 60))
    }

    /// Latest moment the user can wake and still make the train:
    /// expected departure − prep minutes.
    static func latestSafeWake(plan: TrainPlan, decision: WakeDecision, calendar: Calendar) -> Date {
        expectedDeparture(plan: plan, decision: decision, calendar: calendar)
            .addingTimeInterval(TimeInterval(-max(0, plan.prepMinutes) * 60))
    }
}

// MARK: - JourneyPhase

/// Where the user is in their morning, in order.
enum JourneyPhase: String, Codable, Sendable, CaseIterable, Comparable {
    /// Before the wake window opens.
    case sleeping
    /// The last minutes before the alarm, when a smart wake may ring early.
    case wakeWindow
    /// Alarm has rung; getting ready at home.
    case gettingReady
    /// Left home, heading to the station.
    case walkingToStation
    /// On the platform waiting for the train.
    case onPlatform
    /// On the train.
    case onboard
    /// At the destination.
    case arrived

    static func < (lhs: JourneyPhase, rhs: JourneyPhase) -> Bool {
        let order = JourneyPhase.allCases
        return (order.firstIndex(of: lhs) ?? 0) < (order.firstIndex(of: rhs) ?? 0)
    }

    /// Short English title, e.g. for the Dynamic Island.
    var title: String {
        switch self {
        case .sleeping: "Sleeping"
        case .wakeWindow: "Waking soon"
        case .gettingReady: "Getting ready"
        case .walkingToStation: "Heading to the station"
        case .onPlatform: "On the platform"
        case .onboard: "On board"
        case .arrived: "Arrived"
        }
    }
}

// MARK: - Milestone & snapshot

/// A moment on the timeline at which a phase begins.
struct JourneyMilestone: Sendable, Equatable {
    /// The phase that begins at `at`.
    var phase: JourneyPhase
    var at: Date
    /// e.g. "Alarm", "Leave home", "Train departs".
    var title: String
}

/// Everything the Live Activity needs at one instant.
struct JourneySnapshot: Sendable, Equatable {
    var phase: JourneyPhase
    /// Whole minutes until the expected departure, rounded up; 0 once departed.
    var minutesToDeparture: Int
    /// 0 at the alarm, 1 at departure (clamped).
    var progress: Double
    /// 0 at departure, 1 at arrival (clamped).
    var rideProgress: Double
    /// The next phase change, or nil once arrived.
    var nextMilestone: JourneyMilestone?
    /// All milestones in order (useful for a timeline view).
    var milestones: [JourneyMilestone]
    var wakeAt: Date
    var expectedDeparture: Date
    var expectedArrival: Date
}

// MARK: - JourneyTimeline

enum JourneyTimeline {
    /// Length of the wake window shown before the alarm.
    static let wakeWindowMinutes = 30
    /// Default buffer on the platform before departure.
    static let defaultPlatformMinutes = 5
    /// Ride length used when the caller does not know it.
    static let defaultRideMinutes = 90

    /// Computes where the user is at `now`.
    ///
    /// Timeline (all clamped so they never run backwards):
    /// wake window opens = wakeAt − 30 min → alarm (`decision.wakeAt`) → leave home =
    /// platform time − `walkMinutes` → on platform = expected departure − `platformMinutes` →
    /// departure (scheduled + assumed delay, see `WakePlanner.assumedDelayMinutes`) →
    /// arrival = departure + `rideMinutes`.
    static func compute(plan: TrainPlan, decision: WakeDecision, now: Date, calendar: Calendar,
                        walkMinutes: Int, platformMinutes: Int = defaultPlatformMinutes,
                        rideMinutes: Int = defaultRideMinutes) -> JourneySnapshot {
        let wakeAt = decision.wakeAt
        let departure = max(wakeAt, WakePlanner.expectedDeparture(plan: plan, decision: decision, calendar: calendar))
        let platformAt = max(wakeAt, departure.addingTimeInterval(TimeInterval(-max(0, platformMinutes) * 60)))
        let leaveAt = max(wakeAt, platformAt.addingTimeInterval(TimeInterval(-max(0, walkMinutes) * 60)))
        let windowAt = wakeAt.addingTimeInterval(TimeInterval(-wakeWindowMinutes * 60))
        let arrival = departure.addingTimeInterval(TimeInterval(max(0, rideMinutes) * 60))

        let milestones = [
            JourneyMilestone(phase: .wakeWindow, at: windowAt, title: "Wake window"),
            JourneyMilestone(phase: .gettingReady, at: wakeAt, title: "Alarm"),
            JourneyMilestone(phase: .walkingToStation, at: leaveAt, title: "Leave home"),
            JourneyMilestone(phase: .onPlatform, at: platformAt, title: "On the platform"),
            JourneyMilestone(phase: .onboard, at: departure, title: "Train departs"),
            JourneyMilestone(phase: .arrived, at: arrival, title: "Arrive"),
        ]

        // Latest milestone reached; ties (zero-length phases) resolve to the later phase.
        let phase = milestones.last(where: { $0.at <= now })?.phase ?? .sleeping
        let next = milestones.first(where: { $0.at > now })

        let secondsToDeparture = departure.timeIntervalSince(now)
        let minutesToDeparture = secondsToDeparture > 0 ? Int((secondsToDeparture / 60).rounded(.up)) : 0

        return JourneySnapshot(
            phase: phase,
            minutesToDeparture: minutesToDeparture,
            progress: fraction(now, from: wakeAt, to: departure),
            rideProgress: fraction(now, from: departure, to: arrival),
            nextMilestone: next,
            milestones: milestones,
            wakeAt: wakeAt,
            expectedDeparture: departure,
            expectedArrival: arrival
        )
    }

    /// Position of `now` in [start, end] as 0...1; a zero-length span is 0 before and 1 after.
    static func fraction(_ now: Date, from start: Date, to end: Date) -> Double {
        let span = end.timeIntervalSince(start)
        guard span > 0 else { return now >= end ? 1 : 0 }
        return min(1, max(0, now.timeIntervalSince(start) / span))
    }
}
