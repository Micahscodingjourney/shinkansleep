//
//  WatchSyncService.swift
//  Shinkansleep — Services
//
//  The iPhone side of the Apple Watch companion (WatchConnectivity):
//  - After every refresh, sends a `WatchContext` (the widget snapshot, the "Wake on my wrist"
//    arming window and the detector weights) with `updateApplicationContext`. The system keeps
//    only the latest context and delivers it when the watch next wakes, which is what we want.
//  - Receives watch actions ("I'm up", "On the platform", the wrist session log) and feeds
//    the existing hooks: AlarmKit stop for an alarm that is ringing right now, the ring event
//    and commute learning in `IntelligenceCoordinator`, and self-supervised training of the
//    wrist detector from next-morning HealthKit sleep stages.
//
//  Opt-in: nothing is armed on the watch unless Settings > Apple Watch > Wake on my wrist is
//  on. The phone's AlarmKit alarm is never cancelled from the watch: it stays the fail-safe.
//

import AlarmKit
import Foundation
import Observation
import WatchConnectivity

@MainActor
@Observable
final class WatchSyncService: NSObject {
    static let shared = WatchSyncService()

    private enum Key {
        static let enabled = "watch.wristWakeEnabled"
        static let window = "watch.wristWindowMinutes"
        static let weights = "watch.detectorWeights.v1"
        static let logs = "watch.pendingSessionLogs.v1"
        static let lastWrist = "watch.lastWristWake.v1"
    }

    /// Settings > Apple Watch > Wake on my wrist.
    var wristWakeEnabled: Bool {
        didSet {
            defaults.set(wristWakeEnabled, forKey: Key.enabled)
            resend()
        }
    }

    /// Minutes before the decided wake time the wrist may buzz (capped by `WakeEnvelope`).
    var wristWindowMinutes: Int {
        didSet {
            defaults.set(wristWindowMinutes, forKey: Key.window)
            resend()
        }
    }

    static let windowChoices = [10, 15, 20]

    private(set) var isPaired = false
    private(set) var isWatchAppInstalled = false
    private(set) var weights: WristDetectorWeights
    /// The last time the wrist woke the user, with its one-sentence reason.
    private(set) var lastWristWake: WristSessionLog?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var pendingLogs: [WristSessionLog]
    @ObservationIgnored private var lastSnapshot: WidgetSnapshot?
    @ObservationIgnored private var activated = false
    @ObservationIgnored private var isTraining = false

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        wristWakeEnabled = defaults.bool(forKey: Key.enabled)
        let window = defaults.object(forKey: Key.window) as? Int ?? WatchArmingPlanner.defaultWindowMinutes
        wristWindowMinutes = Self.windowChoices.contains(window) ? window : WatchArmingPlanner.defaultWindowMinutes
        weights = Self.load(WristDetectorWeights.self, defaults, Key.weights) ?? .handSet
        pendingLogs = Self.load([WristSessionLog].self, defaults, Key.logs) ?? []
        lastWristWake = Self.load(WristSessionLog.self, defaults, Key.lastWrist)
        super.init()
    }

    // MARK: Session

    /// Activates WatchConnectivity once. Safe to call often.
    func activate() {
        guard !activated, WCSession.isSupported() else { return }
        activated = true
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    private func updateWatchState() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        isPaired = session.isPaired
        isWatchAppInstalled = session.isWatchAppInstalled
    }

    // MARK: Phone → watch

    /// Called after each refresh with the snapshot the widgets just got.
    func publish(_ snapshot: WidgetSnapshot, now: Date = Date()) {
        activate()
        lastSnapshot = snapshot
        send(snapshot, now: now)
        Task { await trainIfPossible(now: now) }
    }

    private func resend() {
        guard let lastSnapshot else { return }
        send(lastSnapshot, now: Date())
    }

    private func send(_ snapshot: WidgetSnapshot, now: Date) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        updateWatchState()
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        let context = makeContext(snapshot, now: now)
        guard let data = context.encoded() else { return }
        try? session.updateApplicationContext([WatchContext.payloadKey: data])
    }

    func makeContext(_ snapshot: WidgetSnapshot, now: Date) -> WatchContext {
        var arming: WatchWakeArming?
        if wristWakeEnabled {
            let store = IntelligenceCoordinator.shared.store
            let calendar = Calendar.current
            let wakeDay = snapshot.nextAlarm(after: now)?.normalWakeAt ?? now
            let onset = SleepOnsetEstimator.estimate(onsets: store.onsets, wakeDay: wakeDay, calendar: calendar)
            arming = WatchArmingPlanner.arming(snapshot: snapshot, now: now, windowMinutes: wristWindowMinutes,
                                               profile: store.profile, onset: onset)
        }
        return WatchContext(sentAt: now, snapshot: snapshot, wristWakeEnabled: wristWakeEnabled,
                            arming: arming, weights: weights)
    }

    // MARK: Watch → phone

    func handle(_ action: WatchAction) {
        let intelligence = IntelligenceCoordinator.shared
        switch action.kind {
        case .imUp:
            // A queued "I'm up" from long ago must not stop a later alarm.
            guard Date().timeIntervalSince(action.at) < 10 * 60 else { return }
            stopRingingAlarms()
        case .onPlatform:
            intelligence.reachedPlatform(now: action.at)
        case .wristWoke:
            guard let log = action.sessionLog else { return }
            lastWristWake = log
            save(log, Key.lastWrist)
            pendingLogs.append(log)
            if pendingLogs.count > 14 { pendingLogs.removeFirst(pendingLogs.count - 14) }
            save(pendingLogs, Key.logs)
            // The wrist rang first: that is this morning's ring for the check-in and commute learning.
            if let fired = log.firedAt, let ring = intelligence.store.scheduledRings[log.planID] {
                intelligence.store.recordRing(RingEvent(planID: ring.planID, rangAt: min(fired, ring.rangAt),
                                                        normalWakeAt: ring.normalWakeAt, occurrenceKey: ring.occurrenceKey))
            }
        }
    }

    /// "I'm up" while the phone is ringing: stop the alerting alarm (same as pressing Stop).
    /// An alarm that has not rung yet is left alone: it is the fail-safe.
    private func stopRingingAlarms() {
        for id in AppServices.shared.alarms.alertingAlarmIDs {
            try? AlarmManager.shared.stop(id: id)
        }
    }

    // MARK: Self-supervised training

    /// Labels logged wrist epochs with the stages HealthKit wrote after the night and refines
    /// the detector (needs the smart-wake Health permission). Logs older than 3 days without
    /// stage data are dropped.
    func trainIfPossible(now: Date) async {
        guard !isTraining, !pendingLogs.isEmpty else { return }
        let reader = IntelligenceCoordinator.shared.sleepReader
        guard reader.isAvailable else { return }
        isTraining = true
        defer { isTraining = false }
        // HealthKit writes stages once the sleep session ends; wait an hour after the window.
        let ready = pendingLogs.filter { now.timeIntervalSince($0.window.latest) > 3600 }
        guard !ready.isEmpty else { return }
        let history = await reader.recentNights(days: 4, now: now)
        let stages = history.nights.flatMap { $0 }
        var updated = weights
        var used: Set<Date> = []
        for log in ready {
            let labeled = WristDetectorTrainer.label(log.scores, stages: stages)
            if !labeled.isEmpty {
                updated = WristDetectorTrainer.train(updated, on: labeled)
                used.insert(log.window.latest)
            } else if now.timeIntervalSince(log.window.latest) > 3 * 86_400 {
                used.insert(log.window.latest)
            }
        }
        guard !used.isEmpty else { return }
        pendingLogs.removeAll { used.contains($0.window.latest) }
        save(pendingLogs, Key.logs)
        if updated != weights {
            weights = updated
            save(weights, Key.weights)
            resend()
        }
    }

    func resetLearning() {
        weights = .handSet
        pendingLogs = []
        defaults.removeObject(forKey: Key.weights)
        defaults.removeObject(forKey: Key.logs)
        resend()
    }

    // MARK: Persistence

    private func save<T: Encodable>(_ value: T, _ key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    private static func load<T: Decodable>(_ type: T.Type, _ defaults: UserDefaults, _ key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

// MARK: - WCSessionDelegate

extension WatchSyncService: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: (any Error)?) {
        Task { @MainActor in
            self.updateWatchState()
            self.resend()
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        // The user switched watches: activate again for the new one.
        WCSession.default.activate()
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.updateWatchState()
            self.resend()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        receive(message[WatchContext.payloadKey] as? Data)
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        receive(message[WatchContext.payloadKey] as? Data)
        replyHandler(["ok": true])
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        receive(userInfo[WatchContext.payloadKey] as? Data)
    }

    private nonisolated func receive(_ data: Data?) {
        guard let data, let action = WatchAction.decode(data) else { return }
        Task { @MainActor in
            self.handle(action)
        }
    }
}
