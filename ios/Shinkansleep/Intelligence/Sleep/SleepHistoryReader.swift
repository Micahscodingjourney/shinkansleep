//
//  SleepHistoryReader.swift
//  Shinkansleep — Intelligence
//
//  Reads the last 30 nights of sleep stages from HealthKit (docs/AI.md 8.3) to build the
//  light-sleep profile and the sleep-onset estimate. Read-only; nothing leaves the device.
//  Nights without stage data (e.g. only "in bed") are skipped, and the profile then stays
//  at its prior, so smart wake keeps ringing at the planned time.
//

import Foundation
@preconcurrency import HealthKit

/// Stateless: each call uses its own `HKHealthStore`, so nothing non-Sendable crosses actors.
struct SleepHistoryReader: Sendable {
    private var sleepType: HKCategoryType { HKCategoryType(.sleepAnalysis) }

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    func requestAccess() async -> Bool {
        guard isAvailable else { return false }
        let store = HKHealthStore()
        do {
            try await store.requestAuthorization(toShare: [], read: [sleepType])
            return true
        } catch {
            return false
        }
    }

    /// Nights (grouped by the morning they end on), each as stage samples, plus last night's
    /// asleep hours.
    func recentNights(days: Int = 30, now: Date = Date(), calendar: Calendar = .current) async -> (nights: [[SleepStageSample]], lastNightHours: Double?) {
        guard isAvailable, let start = calendar.date(byAdding: .day, value: -days, to: now) else { return ([], nil) }
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: sleepType, predicate: HKQuery.predicateForSamples(withStart: start, end: now))],
            sortDescriptors: [SortDescriptor(\.startDate)])
        let store = HKHealthStore()
        let samples: [HKCategorySample]
        do {
            samples = try await descriptor.result(for: store)
        } catch {
            return ([], nil)
        }
        var byMorning: [Date: [SleepStageSample]] = [:]
        for sample in samples {
            guard let stage = Self.stage(sample.value) else { continue }
            // Group by the day 12 h after the sample (a night belongs to the morning it ends on).
            let morning = calendar.startOfDay(for: sample.startDate.addingTimeInterval(12 * 3600))
            byMorning[morning, default: []].append(SleepStageSample(start: sample.startDate, end: sample.endDate, stage: stage))
        }
        let nights = byMorning.keys.sorted().compactMap { byMorning[$0] }
        let today = calendar.startOfDay(for: now)
        let last = byMorning[today].map { night in
            night.filter { $0.stage != .awake }.reduce(0.0) { $0 + $1.end.timeIntervalSince($1.start) } / 3600
        }
        return (nights, last)
    }

    /// HealthKit stage → Core stage. "Asleep (unspecified)" and "in bed" carry no stage → nil.
    private static func stage(_ raw: Int) -> SleepStage? {
        switch HKCategoryValueSleepAnalysis(rawValue: raw) {
        case .awake: .awake
        case .asleepREM: .rem
        case .asleepCore: .core
        case .asleepDeep: .deep
        default: nil
        }
    }
}
