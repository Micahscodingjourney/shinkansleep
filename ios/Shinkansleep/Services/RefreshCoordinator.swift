//
//  RefreshCoordinator.swift
//  Shinkansleep — Services
//
//  The single place that turns line status into alarm changes:
//    fetch status → StatusCache → WakePlanner.decide per enabled plan →
//    AlarmService (schedule / reschedule) → local notification explaining the change.
//
//  Every trigger (foreground, BGAppRefresh, silent push, plan edits, alarm finished)
//  goes through `refresh(trigger:)`. Runs are serialized.
//

import Foundation
import Observation

@MainActor
@Observable
final class RefreshCoordinator {
    enum Trigger: String, Sendable {
        case launch, foreground, background, push, planChanged, alarmFinished, manual, settings
    }

    /// Latest decision for each enabled plan (for the Home card).
    private(set) var decisions: [UUID: WakeDecision] = [:]
    private(set) var isRefreshing = false
    private(set) var lastRefreshAt: Date?
    /// Network problem from the last fetch; the app still works (fail-safe normal time).
    private(set) var lastFetchError: String?

    /// Explanation and calendar warning for each decision (widgets, Live Activity).
    private(set) var decisionNotes: [UUID: DecisionNote] = [:]
    /// Rider reports from the last `/v1/status` (informational; never used for the alarm).
    private(set) var crowd: [ShinkansenLine: CrowdSnapshot] = [:]

    /// Called after every refresh (BG refresh scheduling, push registration sync).
    @ObservationIgnored var onRefreshFinished: (@MainActor () async -> Void)?
    /// Intelligence hook (docs/AI.md 5.3, 8). nil = the base behaviour.
    /// Adjusts a base decision (confirmed one-off wake, opt-in smart wake). Args: plan, status,
    /// occurrence (normal wake), now, base decision.
    @ObservationIgnored var wakeAdjuster: (@MainActor (TrainPlan, LineStatus?, Date, Date, WakeDecision) -> WakeDecision)?

    /// Optional extra context for a plan's occurrence (e.g. tomorrow's first calendar event).
    /// When nil or when it returns nil, decisions are exactly `WakePlanner.decide(...)`.
    /// The context can only make the alarm earlier (`CalendarGuard`), never later on its own.
    @ObservationIgnored var contextProvider: (@MainActor (TrainPlan, Date) async -> WakeContext?)?

    /// The one skip store: "Tomorrow off" (widget, Control, Siri), Home and confirmed Ask
    /// skips all live here (`Core/SkipBook.swift`). nil = no skips.
    @ObservationIgnored var skipLedger: SkipLedger?
    /// Wave 1 (trips): per-leg delay distributions, fetched on each fetching refresh. nil = none.
    @ObservationIgnored var distributions: DistributionStore?

    @ObservationIgnored private let planStore: PlanStore
    @ObservationIgnored private let statusCache: StatusCache
    @ObservationIgnored private let alarms: AlarmService
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private var inFlight: Task<Void, Never>?
    @ObservationIgnored var calendar: Calendar = .current

    init(planStore: PlanStore, statusCache: StatusCache, alarms: AlarmService, settings: AppSettings) {
        self.planStore = planStore
        self.statusCache = statusCache
        self.alarms = alarms
        self.settings = settings
    }

    // MARK: Entry points

    /// Fetches fresh status (unless `fetch` is false) and re-evaluates every plan.
    /// Runs are strictly serialized (never two `applyPlans` interleaving, which could
    /// double-schedule an alarm). Plain status refreshes piggyback on a running one;
    /// plan/settings/push/alarm changes always get their own run afterwards.
    func refresh(trigger: Trigger, fetch: Bool = true) async {
        if let running = inFlight, !Self.alwaysRuns(trigger) {
            await running.value
            return
        }
        while let running = inFlight {
            await running.value
            // Clear a finished run ourselves: its owner may not have resumed yet, and
            // awaiting an already-completed task does not suspend (would spin forever).
            if inFlight == running { inFlight = nil }
        }
        // No suspension point between the loop exit and claiming `inFlight`.
        let task = Task<Void, Never> { [weak self] in
            await self?.performRefresh(trigger: trigger, fetch: fetch)
        }
        inFlight = task
        await task.value
        if inFlight == task { inFlight = nil }
    }

    /// How long after its fire date we assume a still-listed alarm may be ringing.
    private static let ringingGrace: TimeInterval = 2 * 60 * 60

    private static func alwaysRuns(_ trigger: Trigger) -> Bool {
        switch trigger {
        case .planChanged, .settings, .push, .alarmFinished: true
        case .launch, .foreground, .background, .manual: false
        }
    }

    /// A silent push carried a status: store it right away, then refresh.
    func ingestPush(_ status: LineStatus) async {
        statusCache.store(status)
        await refresh(trigger: .push)
    }

    /// Settings changed (demo delay toggled, backend URL edited). Turning the demo off
    /// drops the fake statuses so the alarm moves back on real data only.
    func settingsChanged() async {
        if !settings.demoDelayEnabled {
            statusCache.clear()
        }
        await refresh(trigger: .settings)
    }

    // MARK: Pipeline

    private func performRefresh(trigger: Trigger, fetch: Bool) async {
        isRefreshing = true
        defer { isRefreshing = false }

        // The demo delay is local and cheap, so it is applied even when not fetching.
        if fetch || settings.demoDelayEnabled {
            let fetched = await fetchStatuses()
            if !fetched.isEmpty { statusCache.store(fetched) }
        }
        await applyPlans(now: Date())
        // Wave 1 (trips): delay distributions for every leg (odds only; after the alarms, never moves one).
        if fetch { await distributions?.refresh(plans: planStore.enabledPlans, calendar: calendar) }
        // Wave 1 (decide): recompute journey odds on every refresh path (card, Live Activity,
        // band notifications). Read-only: it never moves an alarm.
        await JourneyOddsMonitor.shared.update(plans: planStore.enabledPlans, decisions: decisions, alarms: alarms,
                                               statuses: statusCache.statuses, rideMinutes: settings.rideMinutes,
                                               now: Date(), calendar: calendar)
        lastRefreshAt = Date()
        await onRefreshFinished?()
    }

    private func fetchStatuses() async -> [LineStatus] {
        if settings.demoDelayEnabled {
            lastFetchError = nil
            return demoStatuses(now: Date())
        }
        let client = DelayAPIClient(baseURL: settings.backendURL)
        do {
            let response = try await client.fetchStatus()
            lastFetchError = nil
            crowd = response.crowd
            return response.lines
        } catch {
            // Fail safe: no fresh data → WakePlanner sees stale/nil → normal time.
            lastFetchError = error.localizedDescription
            return []
        }
    }

    /// A fake 25 min delay on every line that has an enabled plan.
    private func demoStatuses(now: Date) -> [LineStatus] {
        let lines = Set(planStore.enabledPlans.map(\.line))
        return lines.map { line in
            LineStatus(
                line: line,
                kind: .delayed,
                delayMinutes: AppSettings.demoDelayMinutes,
                message: "Demo: about \(AppSettings.demoDelayMinutes) min delay",
                source: "mock",
                fetchedAt: now
            )
        }
    }

    /// Decides and (re)schedules alarms for every plan.
    private func applyPlans(now: Date) async {
        alarms.pruneFinished()
        // Wave 2 (evening): evening plans never get a wake alarm (any old one is cancelled below).
        let enabled = EveningPlanner.wakeAlarmPlans(planStore.enabledPlans)
        alarms.cancelAll(except: Set(enabled.map(\.id)))

        var newDecisions: [UUID: WakeDecision] = [:]
        var newNotes: [UUID: DecisionNote] = [:]
        skipLedger?.prune(now: now, existingPlans: Set(planStore.plans.map(\.id)), calendar: calendar)
        for plan in enabled {
            // An alarm that is ringing (or just rang and AlarmKit hasn't dropped it yet)
            // must not be touched: replacing it would cancel a ringing alarm.
            // `onAlarmsFinished` triggers the next occurrence once it is gone.
            if let record = alarms.record(for: plan.id),
               record.fireDate <= now,
               record.fireDate > now.addingTimeInterval(-Self.ringingGrace) {
                continue
            }
            var existing = validRecord(for: plan, now: now)
            // A skipped morning: forget the record. The alarm for the following morning replaces
            // it below, and AlarmService cancels the old one only after the new one is accepted.
            var skippedRecord = false
            if let record = existing, isSkipped(plan, record.normalWakeAt) {
                existing = nil
                skippedRecord = true
            }
            // A record for a *later* occurrence than the next one only exists after a skip;
            // once the skip is gone (turned back on), the earlier occurrence comes first again.
            if let record = existing, !plan.isOneOff,
               let next = nextOccurrence(of: plan, after: now),
               next < record.normalWakeAt.addingTimeInterval(-60) {
                existing = nil
            }
            guard let occurrence = existing?.normalWakeAt ?? nextOccurrence(of: plan, after: now) else {
                if skippedRecord { alarms.cancel(planID: plan.id) }
                continue
            }

            let status = statusCache.status(for: plan.line)
            let base: WakeDecision
            if let provider = contextProvider, let context = await provider(plan, occurrence) {
                let contextual = WakePlanner.decide(plan: plan, status: status, on: occurrence, now: now,
                                                    calendar: calendar, context: context)
                base = contextual.decision
                newNotes[plan.id] = DecisionNote(explanation: contextual.explanation,
                                                 calendarSuggestion: contextual.calendarSuggestion,
                                                 advisory: contextual.advisory)
            } else {
                base = WakePlanner.decide(plan: plan, status: status, on: occurrence,
                                          now: now, calendar: calendar)
                newNotes[plan.id] = DecisionNote(explanation: WakePlanner.explain(base, plan: plan, calendar: calendar),
                                                 calendarSuggestion: nil, advisory: nil)
            }
            let decision = wakeAdjuster?(plan, status, occurrence, now, base) ?? base
            if decision != base, let note = newNotes[plan.id] {
                newNotes[plan.id] = DecisionNote(explanation: WakePlanner.explain(decision, plan: plan, calendar: calendar),
                                                 calendarSuggestion: note.calendarSuggestion,
                                                 advisory: note.advisory)
            }
            newDecisions[plan.id] = decision

            if let existing {
                guard let target = WakePlanner.rescheduleTarget(current: existing.fireDate,
                                                                decision: decision, now: now)
                else {
                    await notifySuspensionIfNeeded(plan: plan, decision: decision, status: status, occurrence: occurrence)
                    continue
                }
                do {
                    try await alarms.reschedule(plan: plan, to: target, normalWakeAt: occurrence,
                                                note: note(for: decision, plan: plan, status: status),
                                                decision: decision)
                    await notifyMove(plan: plan, from: existing.fireDate, to: target,
                                     normalWake: occurrence, decision: decision, status: status)
                } catch {
                    // Old alarm is still in place (AlarmService cancels only after success).
                }
            } else {
                // First alarm for this occurrence. Never schedule in the past.
                let fireDate = max(decision.wakeAt, now.addingTimeInterval(WakePlanner.minimumLeadTime))
                do {
                    try await alarms.schedule(plan: plan, fireDate: fireDate, normalWakeAt: occurrence,
                                              note: note(for: decision, plan: plan, status: status),
                                              decision: decision)
                    if decision.isShifted {
                        await notifyMove(plan: plan, from: occurrence, to: fireDate,
                                         normalWake: occurrence, decision: decision, status: status)
                    }
                } catch {
                    // Surfaced through AlarmService.lastError.
                }
                await notifySuspensionIfNeeded(plan: plan, decision: decision, status: status, occurrence: occurrence)
            }
        }
        decisions = newDecisions
        decisionNotes = newNotes
    }

    /// The next morning of `plan` that is not skipped.
    private func nextOccurrence(of plan: TrainPlan, after now: Date) -> Date? {
        guard let skipLedger else { return WakePlanner.nextOccurrence(of: plan, after: now, calendar: calendar) }
        return skipLedger.overrides.nextOccurrence(of: plan, after: now, calendar: calendar)
    }

    private func isSkipped(_ plan: TrainPlan, _ occurrence: Date) -> Bool {
        skipLedger?.overrides.isSkipped(plan, occurrence: occurrence, calendar: calendar) ?? false
    }

    /// The stored alarm for `plan`, if it is still pending and still matches the plan's
    /// current wake time and weekdays (an edited plan gets a fresh occurrence).
    private func validRecord(for plan: TrainPlan, now: Date) -> ScheduledAlarm? {
        guard let record = alarms.record(for: plan.id), record.fireDate > now else { return nil }
        let expected = WakePlanner.wakeDate(for: plan, onDayOf: record.normalWakeAt, calendar: calendar)
        guard expected == record.normalWakeAt else { return nil }
        if !plan.weekdays.isEmpty {
            let weekday = calendar.component(.weekday, from: record.normalWakeAt)
            guard plan.weekdays.contains(weekday) else { return nil }
        }
        return record
    }

    // MARK: Copy

    /// Text that goes with a decision.
    struct DecisionNote: Sendable, Equatable {
        var explanation: String
        var calendarSuggestion: String?
        var advisory: String?
    }

    private func delayMinutes(_ decision: WakeDecision, _ status: LineStatus?) -> Int? {
        if case .delayed(let minutes) = decision.reason { return minutes }
        return status?.delayMinutes
    }

    private func note(for decision: WakeDecision, plan: TrainPlan, status: LineStatus?) -> String? {
        switch decision.reason {
        case .delayed, .capped:
            guard let delay = delayMinutes(decision, status) else { return nil }
            return "\(plan.line.trainName) \(delay) min late"
        case .suspended:
            return "\(plan.line.fullName) suspended"
        case .onTime, .noData, .stale, .belowThreshold:
            return nil
        }
    }

    private func notifyMove(plan: TrainPlan, from old: Date, to new: Date, normalWake: Date,
                            decision: WakeDecision, status: LineStatus?) async {
        let time = new.formatted(date: .omitted, time: .shortened)
        let title: String
        let body: String
        if new > old {
            let extra = max(0, Int(new.timeIntervalSince(normalWake) / 60))
            let delay = delayMinutes(decision, status).map { "\($0) min" } ?? "running"
            title = "+\(extra) min sleep 😴"
            body = "Your \(plan.line.trainName) is \(delay) late — sleep \(extra) more min. Alarm moved to \(time)."
        } else if decision.reason == .onTime {
            title = "Alarm moved back to \(time)"
            body = "Your \(plan.line.trainName) is back on schedule, so your alarm for \(plan.label) is earlier again."
        } else {
            title = "Alarm moved back to \(time)"
            body = "We can't confirm the delay on your \(plan.line.trainName) any more, so to be safe your alarm for \(plan.label) is earlier again."
        }
        // "More sleep" is good news that can wait during Sleep Focus; an earlier alarm is not.
        await NotificationService.post(title: title, body: body, identifier: "move-\(plan.id.uuidString)",
                                       essential: new <= old)
    }

    private func notifySuspensionIfNeeded(plan: TrainPlan, decision: WakeDecision,
                                          status: LineStatus?, occurrence: Date) async {
        guard decision.reason == .suspended else { return }
        let key = "notified.suspended.\(plan.id.uuidString).\(Int(occurrence.timeIntervalSince1970))"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let time = occurrence.formatted(date: .omitted, time: .shortened)
        let detail = status?.message.map { " (\($0))" } ?? ""
        await NotificationService.post(
            title: "\(plan.line.fullName) suspended",
            body: "Your alarm stays at \(time). Check your route before you leave\(detail).",
            identifier: "suspended-\(plan.id.uuidString)"
        )
    }
}
