//
//  Outcomes.swift
//  Shinkansleep — Core
//
//  Persisted records of what actually happened on a wake day, plus small
//  shared value types used by the history-driven features (Sleep Bank,
//  Achievements, Liveries) and by the backend crowd-report API.
//

import Foundation

// MARK: - WakeOutcome.Reason

extension WakeOutcome {
    /// Codable mirror of `WakeDecision.Reason` (which carries an associated value and is
    /// not persisted). The delay itself is stored in `WakeOutcome.delayMinutes`.
    enum Reason: String, Codable, Sendable, CaseIterable {
        case onTime, delayed, suspended, noData, stale, belowThreshold, capped

        init(_ reason: WakeDecision.Reason) {
            switch reason {
            case .onTime: self = .onTime
            case .delayed: self = .delayed
            case .suspended: self = .suspended
            case .noData: self = .noData
            case .stale: self = .stale
            case .belowThreshold: self = .belowThreshold
            case .capped: self = .capped
            }
        }
    }
}

// MARK: - DisruptionCause

/// Why the line was disrupted, when the operator (or weather data) says so.
/// Drives the themed badges ("Snow Day Survivor", "Typhoon Sleeper").
enum DisruptionCause: String, Codable, Sendable, CaseIterable {
    case snow, typhoon, heavyRain, strongWind, earthquake, equipment, other
}

// MARK: - WakeOutcome

/// What happened for one plan on one wake day. Written by the app after the alarm rang
/// (and, when known, after the user reached the platform). Achievements and the Sleep
/// Bank are pure functions over a list of these.
struct WakeOutcome: Codable, Sendable, Equatable, Identifiable {
    var id: UUID
    var planId: UUID
    var line: ShinkansenLine
    /// The plan's normal wake time on that day (identifies the day).
    var normalWakeAt: Date
    /// When the alarm actually rang (normal time, shifted time or smart-wake time).
    var rangAt: Date
    /// Extra minutes of sleep granted (0 when not shifted).
    var extraSleepMinutes: Int
    /// Confirmed delay the decision was based on, if any.
    var delayMinutes: Int?
    var reason: Reason
    /// Why the line was disrupted, if known.
    var cause: DisruptionCause?
    /// Whether the user made the planned train; nil when unknown.
    var caughtTrain: Bool?
    /// How many times the user snoozed.
    var snoozeCount: Int

    init(id: UUID = UUID(), planId: UUID, line: ShinkansenLine, normalWakeAt: Date, rangAt: Date,
         extraSleepMinutes: Int, delayMinutes: Int? = nil, reason: Reason, cause: DisruptionCause? = nil,
         caughtTrain: Bool? = nil, snoozeCount: Int = 0) {
        self.id = id
        self.planId = planId
        self.line = line
        self.normalWakeAt = normalWakeAt
        self.rangAt = rangAt
        self.extraSleepMinutes = extraSleepMinutes
        self.delayMinutes = delayMinutes
        self.reason = reason
        self.cause = cause
        self.caughtTrain = caughtTrain
        self.snoozeCount = snoozeCount
    }

    /// Builds an outcome from the decision that scheduled the alarm.
    init(id: UUID = UUID(), plan: TrainPlan, decision: WakeDecision, cause: DisruptionCause? = nil,
         caughtTrain: Bool? = nil, snoozeCount: Int = 0) {
        let delay: Int? = if case .delayed(let minutes) = decision.reason { minutes } else { nil }
        self.init(id: id, planId: plan.id, line: plan.line,
                  normalWakeAt: decision.wakeAt.addingTimeInterval(TimeInterval(-decision.extraSleepMinutes * 60)),
                  rangAt: decision.wakeAt, extraSleepMinutes: max(0, decision.extraSleepMinutes),
                  delayMinutes: delay, reason: Reason(decision.reason), cause: cause,
                  caughtTrain: caughtTrain, snoozeCount: snoozeCount)
    }
}

// MARK: - CrowdReportKind

/// A passenger's one-tap report from the platform or the train. Raw values are the
/// wire ids used by the backend API.
enum CrowdReportKind: String, Codable, Sendable, CaseIterable {
    case notMoving = "not_moving"
    case slow
    case crowded
    case resumed
}

extension CrowdReportKind {
    /// Short English label for buttons.
    var label: String {
        switch self {
        case .notMoving: "Not moving"
        case .slow: "Running slow"
        case .crowded: "Very crowded"
        case .resumed: "Moving again"
        }
    }
}
