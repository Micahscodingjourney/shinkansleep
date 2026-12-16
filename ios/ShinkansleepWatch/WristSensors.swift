//
//  WristSensors.swift
//  ShinkansleepWatch
//
//  Raw sensor input for the wrist light-sleep detector, collected only while the smart-alarm
//  session runs (at most 30 minutes):
//  - accelerometer magnitudes at 10 Hz (CMMotionManager; low rate keeps CPU use small, which
//    the system requires of extended runtime sessions),
//  - heart rate from HealthKit: the night so far (baseline) with a one-shot query, then new
//    samples as the watch writes them (HKAnchoredObjectQuery). Without a workout session the
//    watch samples heart rate every few minutes during sleep, so some epochs have none; the
//    detector treats a missing reading as neutral.
//
//  Both buffers are lock-protected and drained once per one-minute epoch.
//

import CoreMotion
import Foundation
@preconcurrency import HealthKit

/// Thread-safe sample buffer.
final class SampleBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []

    func append(_ value: Double) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    func append(contentsOf more: [Double]) {
        lock.lock()
        values.append(contentsOf: more)
        lock.unlock()
    }

    func drain() -> [Double] {
        lock.lock()
        defer { lock.unlock() }
        let drained = values
        values.removeAll(keepingCapacity: true)
        return drained
    }
}

// MARK: - Motion

final class MotionSampler: @unchecked Sendable {
    static let hz = 10.0

    let buffer = SampleBuffer()
    private let manager = CMMotionManager()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "shinkansleep.motion"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()

    var isAvailable: Bool { manager.isAccelerometerAvailable }

    func start() {
        guard manager.isAccelerometerAvailable, !manager.isAccelerometerActive else { return }
        manager.accelerometerUpdateInterval = 1 / Self.hz
        let buffer = self.buffer
        manager.startAccelerometerUpdates(to: queue, withHandler: Self.handler(buffer))
    }

    func stop() {
        manager.stopAccelerometerUpdates()
    }

    /// Built outside any actor so the handler is not main-actor isolated (it runs on `queue`).
    private nonisolated static func handler(_ buffer: SampleBuffer) -> CMAccelerometerHandler {
        { data, _ in
            guard let a = data?.acceleration else { return }
            buffer.append((a.x * a.x + a.y * a.y + a.z * a.z).squareRoot())
        }
    }
}

// MARK: - Heart rate

final class HeartRateStream: @unchecked Sendable {
    let buffer = SampleBuffer()
    private let store = HKHealthStore()
    private let lock = NSLock()
    private var query: HKAnchoredObjectQuery?

    static var heartRateType: HKQuantityType { HKQuantityType(.heartRate) }
    static var sleepType: HKCategoryType { HKCategoryType(.sleepAnalysis) }

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    /// Asks for read access to heart rate and sleep (shown once, from the app in front).
    func requestAccess() async -> Bool {
        guard isAvailable else { return false }
        do {
            try await store.requestAuthorization(toShare: [], read: [Self.heartRateType, Self.sleepType])
            return true
        } catch {
            return false
        }
    }

    /// Heart rates (bpm) between `start` and `end`, oldest first. Empty without access.
    func heartRates(from start: Date, to end: Date) async -> [Double] {
        guard isAvailable else { return [] }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: Self.heartRateType, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate)],
            limit: 2000
        )
        guard let samples = try? await descriptor.result(for: store) else { return [] }
        return samples.map { Self.bpm($0) }
    }

    /// Streams new heart-rate samples written after `start` into `buffer`.
    func start(from start: Date) {
        lock.lock()
        defer { lock.unlock() }
        guard query == nil, isAvailable else { return }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: nil)
        let handler = Self.handler(buffer)
        let query = HKAnchoredObjectQuery(type: Self.heartRateType, predicate: predicate, anchor: nil,
                                          limit: HKObjectQueryNoLimit, resultsHandler: handler)
        query.updateHandler = handler
        self.query = query
        store.execute(query)
    }

    func stop() {
        lock.lock()
        let running = query
        query = nil
        lock.unlock()
        if let running { store.stop(running) }
    }

    private nonisolated static func handler(_ buffer: SampleBuffer)
        -> @Sendable (HKAnchoredObjectQuery, [HKSample]?, [HKDeletedObject]?, HKQueryAnchor?, (any Error)?) -> Void {
        { _, samples, _, _, _ in
            let rates = (samples ?? []).compactMap { $0 as? HKQuantitySample }.map { bpm($0) }
            buffer.append(contentsOf: rates)
        }
    }

    private nonisolated static func bpm(_ sample: HKQuantitySample) -> Double {
        sample.quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
    }
}
