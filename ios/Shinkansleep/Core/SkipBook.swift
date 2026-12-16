//
//  SkipBook.swift
//  Shinkansleep — Core
//
//  One store for "skip this morning", whoever asked: the widget / Control / Siri
//  "Tomorrow off" toggle, Home, and a confirmed Ask proposal all write `PlanOverrides`, and
//  RefreshCoordinator reads only that. So the three surfaces always agree.
//
//  Fail-safe rules:
//  - A skip names one morning. Skips made with a known normal wake time stop matching when the
//    plan's wake time is edited, so the alarm rings.
//  - Past skips and skips of deleted plans are pruned.
//  - Nothing here can make an alarm later; a skip only removes one morning.
//

import Foundation

extension PlanOverrides {
    /// True when `occurrence` (a normal wake time of `plan`) is skipped.
    func isSkipped(_ plan: TrainPlan, occurrence: Date, calendar: Calendar) -> Bool {
        let day = calendar.startOfDay(for: occurrence)
        guard let item = items.last(where: { $0.planID == plan.id && $0.day == day }), item.kind == .skip else {
            return false
        }
        guard let skipped = item.occurrence else { return true }
        return abs(skipped.timeIntervalSince(occurrence)) < 60
    }

    /// Skips the morning whose normal wake time is `occurrence` (replaces any other override
    /// for that plan and day).
    mutating func skip(planID: UUID, occurrence: Date, calendar: Calendar) {
        let day = calendar.startOfDay(for: occurrence)
        items.removeAll { $0.planID == planID && $0.day == day }
        items.append(PlanOverride(planID: planID, day: day, kind: .skip, occurrence: occurrence))
    }

    /// When a skip for `plan` rings next: its recorded occurrence, or the plan's normal wake
    /// on that day.
    func skipTime(_ item: PlanOverride, plan: TrainPlan, calendar: Calendar) -> Date {
        item.occurrence ?? WakePlanner.wakeDate(for: plan, onDayOf: item.day, calendar: calendar)
    }

    /// The earliest skipped morning of `plan` still ahead of `now`.
    func skippedOccurrence(for plan: TrainPlan, now: Date, calendar: Calendar) -> Date? {
        items.filter { $0.planID == plan.id && $0.kind == .skip }
            .map { skipTime($0, plan: plan, calendar: calendar) }
            .filter { $0 > now }
            .min()
    }

    /// Plan ids with a skip still ahead of `now`.
    func plansWithUpcomingSkips(plans: [TrainPlan], now: Date, calendar: Calendar) -> [UUID] {
        plans.filter { skippedOccurrence(for: $0, now: now, calendar: calendar) != nil }.map(\.id)
    }

    /// Turns every upcoming skip back on ("Tomorrow off" pressed again). Returns true if
    /// anything changed. One-off wake times from Ask are kept.
    @discardableResult
    mutating func removeUpcomingSkips(plans: [TrainPlan], now: Date, calendar: Calendar) -> Bool {
        let snapshot = self
        let kept = items.filter { item in
            guard item.kind == .skip else { return true }
            guard let plan = plans.first(where: { $0.id == item.planID }) else { return false }
            return snapshot.skipTime(item, plan: plan, calendar: calendar) <= now
        }
        guard kept.count != items.count else { return false }
        items = kept
        return true
    }

    /// Drops overrides for days before today and for plans that no longer exist.
    mutating func prune(now: Date, existingPlans: Set<UUID>, calendar: Calendar) {
        prune(before: now, calendar: calendar)
        items.removeAll { !existingPlans.contains($0.planID) }
    }

    /// Folds the old platform skip ledger (plan id → skipped normal wake) into the overrides.
    /// An override already set for that plan and day wins.
    mutating func mergeLegacySkips(_ legacy: [UUID: Date], calendar: Calendar) {
        for (planID, occurrence) in legacy.sorted(by: { $0.value < $1.value }) {
            let day = calendar.startOfDay(for: occurrence)
            guard !items.contains(where: { $0.planID == planID && $0.day == day }) else { continue }
            items.append(PlanOverride(planID: planID, day: day, kind: .skip, occurrence: occurrence))
        }
    }
}
