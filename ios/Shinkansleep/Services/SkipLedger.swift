//
//  SkipLedger.swift
//  Shinkansleep — Services
//
//  "Tomorrow off": occurrences of repeating plans the user turned off for one day
//  (ToggleTomorrowAlarmIntent, the widget button). Keyed by plan id + the occurrence's
//  normal wake time, so editing the plan's wake time silently drops the skip (fail safe:
//  the alarm rings). Entries expire once their day has passed.
//

import Foundation
import Observation

@MainActor
@Observable
final class SkipLedger {
    private static let storageKey = "platform.skippedOccurrences.v1"

    /// plan id → skipped occurrence (normal wake time).
    private(set) var skipped: [UUID: Date]

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var loaded: [UUID: Date] = [:]
        if let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([String: Date].self, from: data) {
            for (key, value) in decoded {
                if let id = UUID(uuidString: key) { loaded[id] = value }
            }
        }
        skipped = loaded
    }

    func isSkipped(planID: UUID, occurrence: Date) -> Bool {
        guard let date = skipped[planID] else { return false }
        return abs(date.timeIntervalSince(occurrence)) < 60
    }

    func skippedOccurrence(for planID: UUID, now: Date) -> Date? {
        guard let date = skipped[planID], date > now else { return nil }
        return date
    }

    func skip(planID: UUID, occurrence: Date) {
        skipped[planID] = occurrence
        save()
    }

    func unskip(planID: UUID) {
        guard skipped.removeValue(forKey: planID) != nil else { return }
        save()
    }

    /// Drops skips whose occurrence is in the past and skips of plans that no longer exist.
    func prune(now: Date, existingPlans: Set<UUID>) {
        let before = skipped.count
        skipped = skipped.filter { $0.value > now.addingTimeInterval(-60) && existingPlans.contains($0.key) }
        if skipped.count != before { save() }
    }

    private func save() {
        let byString = Dictionary(uniqueKeysWithValues: skipped.map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder().encode(byString) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}
