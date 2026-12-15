//
//  WidgetSnapshot.swift
//  Shinkansleep — Core
//
//  What the app hands to its widgets, Live Activity and controls: plans, latest statuses,
//  latest decisions and the next alarm, as plain Codable values. Pure Foundation, so the
//  encode/decode round trip is tested on Linux. The App Group storage lives in
//  `Shared/SharedSnapshotStore.swift` (iOS only).
//
//  Widgets only *display* this. Nothing in it can move an alarm: alarm times are decided by
//  `WakePlanner` in the app and scheduled with AlarmKit there.
//

import Foundation

// MARK: - Decision mirror

/// `WakeDecision` as a Codable value (the Core type is deliberately not Codable).
struct SharedDecision: Codable, Sendable, Equatable {
    var wakeAt: Date
    var extraSleepMinutes: Int
    /// "onTime", "delayed", "suspended", "noData", "stale", "belowThreshold", "capped".
    var reason: String
    /// Minutes for `delayed`, nil otherwise.
    var delayMinutes: Int?
    /// One sentence for the user (from `WakePlanner.explain` or the contextual decision).
    var explanation: String?
    /// Calendar warning, when the first event is at risk.
    var calendarSuggestion: String?

    init(_ decision: WakeDecision, explanation: String? = nil, calendarSuggestion: String? = nil) {
        wakeAt = decision.wakeAt
        extraSleepMinutes = decision.extraSleepMinutes
        switch decision.reason {
        case .onTime: reason = "onTime"; delayMinutes = nil
        case .delayed(let minutes): reason = "delayed"; delayMinutes = minutes
        case .suspended: reason = "suspended"; delayMinutes = nil
        case .noData: reason = "noData"; delayMinutes = nil
        case .stale: reason = "stale"; delayMinutes = nil
        case .belowThreshold: reason = "belowThreshold"; delayMinutes = nil
        case .capped: reason = "capped"; delayMinutes = nil
        }
        self.explanation = explanation
        self.calendarSuggestion = calendarSuggestion
    }

    /// Back to the Core type. Unknown reasons decode as `.noData` (fail safe).
    var wakeDecision: WakeDecision {
        let parsed: WakeDecision.Reason
        switch reason {
        case "onTime": parsed = .onTime
        case "delayed": parsed = .delayed(minutes: delayMinutes ?? 0)
        case "suspended": parsed = .suspended
        case "stale": parsed = .stale
        case "belowThreshold": parsed = .belowThreshold
        case "capped": parsed = .capped
        default: parsed = .noData
        }
        return WakeDecision(wakeAt: wakeAt, extraSleepMinutes: extraSleepMinutes, reason: parsed)
    }
}

// MARK: - Plan entry

/// One plan with what the app last decided for it.
struct SharedPlanEntry: Codable, Sendable, Equatable, Identifiable {
    var plan: TrainPlan
    /// Latest decision for the plan's next occurrence (nil when the plan is disabled).
    var decision: SharedDecision?
    /// When the AlarmKit alarm is scheduled to ring, if one is scheduled.
    var alarmAt: Date?
    /// The plan's normal (fail-safe) wake time for that occurrence.
    var normalWakeAt: Date?
    /// The occurrence the user skipped ("tomorrow off"), if any.
    var skippedOccurrence: Date?

    var id: UUID { plan.id }
}

// MARK: - Snapshot

/// Everything widgets need, written by the app after every refresh.
struct WidgetSnapshot: Codable, Sendable, Equatable {
    /// Bump when the shape changes incompatibly; readers ignore other versions.
    static let currentVersion = 1

    var version: Int
    var generatedAt: Date
    var plans: [SharedPlanEntry]
    var statuses: [LineStatus]
    /// When the app last finished a refresh.
    var lastRefreshAt: Date?
    /// Network problem from the last fetch (the alarm still rings at the normal time).
    var fetchError: String?
    /// `TrainLivery` raw value for the mascot.
    var liveryID: String
    /// Sleep Focus (with the Shinkansleep filter) is on: widgets go calm.
    var sleepFocusActive: Bool
    /// Minutes from home to the platform (Settings), for "leave by" times.
    var walkMinutes: Int

    init(version: Int = WidgetSnapshot.currentVersion, generatedAt: Date, plans: [SharedPlanEntry],
         statuses: [LineStatus], lastRefreshAt: Date? = nil, fetchError: String? = nil,
         liveryID: String = TrainLivery.default.rawValue, sleepFocusActive: Bool = false,
         walkMinutes: Int = 10) {
        self.version = version
        self.generatedAt = generatedAt
        self.plans = plans
        self.statuses = statuses
        self.lastRefreshAt = lastRefreshAt
        self.fetchError = fetchError
        self.liveryID = liveryID
        self.sleepFocusActive = sleepFocusActive
        self.walkMinutes = walkMinutes
    }

    static let empty = WidgetSnapshot(generatedAt: Date(timeIntervalSince1970: 0), plans: [], statuses: [])

    // MARK: Queries

    func status(for line: ShinkansenLine) -> LineStatus? {
        statuses.first { $0.line == line }
    }

    /// Lines of enabled plans first (in plan order, no duplicates), then other lines that have a
    /// non-normal status. Falls back to every line with a status when there are no plans.
    var watchedLines: [ShinkansenLine] {
        var seen = Set<ShinkansenLine>()
        var result: [ShinkansenLine] = []
        for entry in plans where entry.plan.isEnabled && !seen.contains(entry.plan.line) {
            seen.insert(entry.plan.line)
            result.append(entry.plan.line)
        }
        if result.isEmpty {
            return statuses.map(\.line)
        }
        return result
    }

    /// The soonest scheduled alarm after `now`.
    func nextAlarm(after now: Date) -> SharedPlanEntry? {
        plans
            .filter { $0.plan.isEnabled && ($0.alarmAt ?? .distantPast) > now }
            .min { ($0.alarmAt ?? .distantFuture) < ($1.alarmAt ?? .distantFuture) }
    }

    /// The status shown for a line at `now`: nil when missing; `unknown` when older than
    /// `WakePlanner.staleAfter` (widgets must not show old delays as live).
    func displayStatus(for line: ShinkansenLine, now: Date) -> LineStatus? {
        guard var status = status(for: line) else { return nil }
        if abs(now.timeIntervalSince(status.fetchedAt)) > WakePlanner.staleAfter * 3 {
            status.kind = .unknown
            status.delayMinutes = nil
        }
        return status
    }
}

// MARK: - Short copy shared by widgets and the Live Activity

enum PlatformCopy {
    /// "+25 min", "On time", "Suspended", "No data".
    static func statusShort(_ status: LineStatus?) -> String {
        guard let status else { return "No data" }
        switch status.kind {
        case .normal: return "On time"
        case .delayed:
            if let minutes = status.delayMinutes, minutes > 0 { return "+\(minutes) min" }
            return "Delayed"
        case .suspended: return "Suspended"
        case .notice: return "Notice"
        case .unknown: return "No data"
        }
    }
}
