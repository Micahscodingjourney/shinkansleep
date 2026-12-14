//
//  PlanStore.swift
//  Shinkansleep — Core
//
//  Persists [TrainPlan] as JSON in an injected UserDefaults (pass an App Group
//  suite, `UserDefaults(suiteName:)`, to share with extensions; `.standard` otherwise).
//

import Foundation
import Observation

@Observable
@MainActor
final class PlanStore {
    nonisolated static let defaultKey = "shinkansleep.plans.v1"

    /// All plans, in insertion order.
    private(set) var plans: [TrainPlan]

    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = PlanStore.defaultKey) {
        self.defaults = defaults
        self.key = key
        self.plans = Self.load(from: defaults, key: key)
    }

    var enabledPlans: [TrainPlan] { plans.filter(\.isEnabled) }

    func plan(id: UUID) -> TrainPlan? {
        plans.first { $0.id == id }
    }

    /// Appends a plan (sanitized). If a plan with the same id exists it is replaced instead.
    func add(_ plan: TrainPlan) {
        let clean = plan.sanitized()
        if let index = plans.firstIndex(where: { $0.id == clean.id }) {
            plans[index] = clean
        } else {
            plans.append(clean)
        }
        save()
    }

    /// Replaces the plan with the same id. Returns false if no such plan exists.
    @discardableResult
    func update(_ plan: TrainPlan) -> Bool {
        guard let index = plans.firstIndex(where: { $0.id == plan.id }) else { return false }
        plans[index] = plan.sanitized()
        save()
        return true
    }

    func delete(id: UUID) {
        let before = plans.count
        plans.removeAll { $0.id == id }
        if plans.count != before { save() }
    }

    /// Deletes plans at the given positions (e.g. from a List's onDelete).
    func delete(atOffsets offsets: IndexSet) {
        let ids = offsets.compactMap { plans.indices.contains($0) ? plans[$0].id : nil }
        guard !ids.isEmpty else { return }
        plans.removeAll { ids.contains($0.id) }
        save()
    }

    func setEnabled(_ isEnabled: Bool, id: UUID) {
        guard var existing = plan(id: id) else { return }
        existing.isEnabled = isEnabled
        update(existing)
    }

    /// Reloads from storage (e.g. after an extension wrote to the shared suite).
    func reload() {
        plans = Self.load(from: defaults, key: key)
    }

    // MARK: Persistence

    private func save() {
        guard let data = try? JSONEncoder().encode(plans) else { return }
        defaults.set(data, forKey: key)
    }

    private static func load(from defaults: UserDefaults, key: String) -> [TrainPlan] {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([TrainPlan].self, from: data)
        else { return [] }
        return decoded
    }
}
