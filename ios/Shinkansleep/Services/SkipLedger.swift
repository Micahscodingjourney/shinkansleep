//
//  SkipLedger.swift
//  Shinkansleep — Services
//
//  The one store for skipped mornings and one-off wake times (`PlanOverrides`, rules in
//  `Core/SkipBook.swift`). Writers: "Tomorrow off" (ToggleTomorrowAlarmIntent from the widget,
//  Control Center and Siri), Home, and proposals the user confirmed in Ask
//  (`IntelligenceStore.apply`). Reader: `RefreshCoordinator`. So "skip tomorrow" means the
//  same thing everywhere.
//
//  Before this store, the platform layer kept `platform.skippedOccurrences.v1` and the AI
//  layer kept `intelligence.overrides.v1`; both are merged in on first launch.
//

import Foundation
import Observation

@MainActor
@Observable
final class SkipLedger {
    private static let storageKey = "plan.overrides.v2"
    private static let legacyPlatformKey = "platform.skippedOccurrences.v1"
    private static let legacyIntelligenceKey = "intelligence.overrides.v1"

    private(set) var overrides: PlanOverrides
    /// The state before the last confirmed Ask proposal (one-step undo).
    private(set) var undoState: PlanOverrides?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored var calendar: Calendar = .current

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey),
           let stored = try? JSONDecoder().decode(PlanOverrides.self, from: data) {
            overrides = stored
        } else {
            overrides = Self.migrate(defaults: defaults, calendar: .current)
            save()
        }
    }

    /// Merges the two old stores into one.
    private static func migrate(defaults: UserDefaults, calendar: Calendar) -> PlanOverrides {
        var merged = PlanOverrides()
        if let data = defaults.data(forKey: legacyIntelligenceKey),
           let old = try? JSONDecoder().decode(PlanOverrides.self, from: data) {
            merged = old
        }
        if let data = defaults.data(forKey: legacyPlatformKey),
           let decoded = try? JSONDecoder().decode([String: Date].self, from: data) {
            var legacy: [UUID: Date] = [:]
            for (key, value) in decoded {
                if let id = UUID(uuidString: key) { legacy[id] = value }
            }
            merged.mergeLegacySkips(legacy, calendar: calendar)
        }
        return merged
    }

    // MARK: Skips (Tomorrow off, Home)

    func isSkipped(_ plan: TrainPlan, occurrence: Date) -> Bool {
        overrides.isSkipped(plan, occurrence: occurrence, calendar: calendar)
    }

    func skippedOccurrence(for plan: TrainPlan, now: Date) -> Date? {
        overrides.skippedOccurrence(for: plan, now: now, calendar: calendar)
    }

    func skip(planID: UUID, occurrence: Date) {
        overrides.skip(planID: planID, occurrence: occurrence, calendar: calendar)
        save()
    }

    /// Turns every upcoming skip back on. Returns true if there was one.
    @discardableResult
    func unskipAll(plans: [TrainPlan], now: Date) -> Bool {
        guard overrides.removeUpcomingSkips(plans: plans, now: now, calendar: calendar) else { return false }
        save()
        return true
    }

    func hasUpcomingSkips(plans: [TrainPlan], now: Date) -> Bool {
        !overrides.plansWithUpcomingSkips(plans: plans, now: now, calendar: calendar).isEmpty
    }

    // MARK: Confirmed Ask proposals

    /// Applies a validated proposal and remembers the state before it for undo.
    func apply(_ action: ProposedAction) {
        undoState = overrides.apply(action, calendar: calendar)
        save()
    }

    func undo() {
        guard let previous = undoState else { return }
        overrides = previous
        undoState = nil
        save()
    }

    // MARK: Housekeeping

    /// Drops past overrides and those of deleted plans.
    func prune(now: Date, existingPlans: Set<UUID>, calendar: Calendar) {
        let before = overrides
        overrides.prune(now: now, existingPlans: existingPlans, calendar: calendar)
        if overrides != before { save() }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(overrides) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}
