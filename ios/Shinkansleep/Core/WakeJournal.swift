//
//  WakeJournal.swift
//  Shinkansleep — Core
//
//  The record of what actually happened each morning. The app tells the journal which ring it
//  expects for every plan after each refresh (`expect`); once that ring's time has passed, the
//  journal turns it into a `WakeOutcome` (`settle`). Signals that the user was up and going
//  ("I'm on the platform", the morning check-in) then fill in `caughtTrain`.
//  Sleep Bank credits and Achievements are pure functions of `outcomes`.
//

import Foundation

/// An alarm the app has scheduled and expects to ring.
struct PendingRing: Codable, Sendable, Equatable {
    var planId: UUID
    var line: ShinkansenLine
    /// The plan's normal wake time for this occurrence (identifies the morning).
    var normalWakeAt: Date
    /// When the alarm is set to ring.
    var fireDate: Date
    var extraSleepMinutes: Int
    var delayMinutes: Int?
    var reason: WakeOutcome.Reason
    var cause: DisruptionCause?

    init(planId: UUID, line: ShinkansenLine, normalWakeAt: Date, fireDate: Date, extraSleepMinutes: Int,
         delayMinutes: Int? = nil, reason: WakeOutcome.Reason, cause: DisruptionCause? = nil) {
        self.planId = planId
        self.line = line
        self.normalWakeAt = normalWakeAt
        self.fireDate = fireDate
        self.extraSleepMinutes = max(0, extraSleepMinutes)
        self.delayMinutes = delayMinutes
        self.reason = reason
        self.cause = cause
    }

    /// The ring for a scheduled alarm and the decision behind it.
    init(plan: TrainPlan, normalWakeAt: Date, fireDate: Date, decision: WakeDecision?, status: LineStatus?) {
        let extra = max(0, Int((fireDate.timeIntervalSince(normalWakeAt) / 60).rounded()))
        var delay: Int?
        if case .delayed(let minutes)? = decision?.reason { delay = minutes }
        if delay == nil, decision?.reason == .capped { delay = status?.delayMinutes }
        let disrupted = decision.map { $0.reason != .onTime && $0.reason != .noData && $0.reason != .stale } ?? false
        self.init(planId: plan.id, line: plan.line, normalWakeAt: normalWakeAt, fireDate: fireDate,
                  extraSleepMinutes: extra, delayMinutes: delay,
                  reason: decision.map { WakeOutcome.Reason($0.reason) } ?? .noData,
                  cause: disrupted ? DisruptionCause.classify(status?.message) : nil)
    }
}

struct WakeJournal: Codable, Sendable, Equatable {
    /// Oldest first.
    private(set) var outcomes: [WakeOutcome] = []
    /// Upcoming ring per plan.
    private(set) var pending: [UUID: PendingRing] = [:]

    /// A ring that passed more than this long ago without the app noticing still counts
    /// (AlarmKit rang it), but signals such as "on the platform" only attach within this window.
    static let morningWindow: TimeInterval = 4 * 60 * 60
    /// Outcomes kept (about two years of weekday commutes).
    static let maxOutcomes = 600

    init(outcomes: [WakeOutcome] = [], pending: [UUID: PendingRing] = [:]) {
        self.outcomes = outcomes.sorted { $0.rangAt < $1.rangAt }
        self.pending = pending
    }

    /// Replaces the expected rings after a refresh. Rings whose time already passed are
    /// settled first, so a refresh right after the alarm never loses the morning.
    /// Returns the outcomes recorded by this call.
    @discardableResult
    mutating func expect(_ rings: [PendingRing], now: Date) -> [WakeOutcome] {
        let recorded = settle(now: now)
        pending = [:]
        for ring in rings where ring.fireDate > now {
            pending[ring.planId] = ring
        }
        return recorded
    }

    /// Turns every pending ring whose time has passed into an outcome (once per plan and
    /// morning). Returns the new outcomes.
    @discardableResult
    mutating func settle(now: Date) -> [WakeOutcome] {
        var recorded: [WakeOutcome] = []
        for (planId, ring) in pending where ring.fireDate <= now {
            pending[planId] = nil
            guard !hasOutcome(planId: planId, normalWakeAt: ring.normalWakeAt) else { continue }
            let outcome = WakeOutcome(planId: ring.planId, line: ring.line, normalWakeAt: ring.normalWakeAt,
                                      rangAt: ring.fireDate, extraSleepMinutes: ring.extraSleepMinutes,
                                      delayMinutes: ring.delayMinutes, reason: ring.reason, cause: ring.cause)
            recorded.append(outcome)
        }
        recorded.sort { $0.rangAt < $1.rangAt }
        guard !recorded.isEmpty else { return [] }
        outcomes.append(contentsOf: recorded)
        outcomes.sort { $0.rangAt < $1.rangAt }
        if outcomes.count > Self.maxOutcomes { outcomes.removeFirst(outcomes.count - Self.maxOutcomes) }
        return recorded
    }

    func hasOutcome(planId: UUID, normalWakeAt: Date) -> Bool {
        outcomes.contains { $0.planId == planId && abs($0.normalWakeAt.timeIntervalSince(normalWakeAt)) < 60 }
    }

    /// The most recent outcome that rang within `morningWindow` before `now`.
    func latestMorning(now: Date) -> WakeOutcome? {
        outcomes.last { $0.rangAt <= now && now.timeIntervalSince($0.rangAt) <= Self.morningWindow }
    }

    /// "I'm on the platform": the user caught this morning's train. Settles first (the tap may
    /// come before the app saw the ring). Returns false when no ring happened this morning.
    @discardableResult
    mutating func markCaught(now: Date) -> Bool {
        settle(now: now)
        guard let latest = latestMorning(now: now),
              let index = outcomes.firstIndex(where: { $0.id == latest.id }) else { return false }
        outcomes[index].caughtTrain = true
        return true
    }

    /// Drops everything about a deleted plan.
    mutating func removePlan(_ planId: UUID) {
        outcomes.removeAll { $0.planId == planId }
        pending[planId] = nil
    }

    /// The Sleep Bank built from the outcomes (one credit per plan and morning).
    func sleepBank(calendar: Calendar) -> SleepBank {
        var bank = SleepBank()
        for outcome in outcomes {
            if let credit = SleepCredit(outcome: outcome) { bank.record(credit, calendar: calendar) }
        }
        return bank
    }

    func achievements(calendar: Calendar) -> AchievementReport {
        Achievements.evaluate(history: outcomes, calendar: calendar)
    }
}

// MARK: - Cause from operator text

extension DisruptionCause {
    /// A best-effort cause from the operator's message (English or Japanese). Nil when there
    /// is no message; `.other` when it names no known cause.
    static func classify(_ message: String?) -> DisruptionCause? {
        guard let raw = message?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let text = raw.lowercased()
        func has(_ words: [String]) -> Bool { words.contains { text.contains($0) } }
        if has(["typhoon", "台風"]) { return .typhoon }
        if has(["snow", "雪"]) { return .snow }
        if has(["earthquake", "seismic", "地震"]) { return .earthquake }
        if has(["strong wind", "high wind", "gust", "強風", "突風"]) { return .strongWind }
        if has(["heavy rain", "rainfall", "rain", "大雨", "雨"]) { return .heavyRain }
        if has(["signal", "power", "equipment", "vehicle", "inspection", "overhead line", "malfunction",
                "信号", "停電", "車両", "点検", "架線", "設備", "故障"]) { return .equipment }
        return .other
    }
}
