//
//  SmartAlarmController.swift
//  ShinkansleepWatch
//
//  "Wake on my wrist": a watchOS smart-alarm extended runtime session (docs/AI.md 8.5).
//
//  What watchOS allows, and what we do with it:
//  - A smart-alarm session (`WKBackgroundModes` = `alarm`) can be *scheduled* with
//    `start(at:)` up to 36 hours ahead and runs in the background for at most 30 minutes.
//    It can only be scheduled while the watch app is active (in front), one at a time, and
//    re-scheduling means invalidating the current one first (also only while active).
//    So the app arms itself whenever it is opened and the phone's window changed.
//  - When the scheduled time comes, watchOS relaunches the app in the background and hands
//    the session to `WKApplicationDelegate.handle(_:)` (see WatchAppDelegate).
//  - During the session we read the accelerometer and heart rate, score each minute with
//    `WristWakeMonitor` (Core), and call `notifyUser(hapticType:repeatHandler:)` with
//    escalating haptics when it says so. watchOS shows its own alarm alert when the app is
//    not in front. The session must play a haptic before it ends, or watchOS warns the user,
//    so a session whose window no longer fits (the delay grew after arming) ends with one
//    soft click and lets the iPhone alarm do the work.
//  - The iPhone's AlarmKit alarm is never touched from here: it rings at the decided time as
//    the fail-safe. "I'm up" only stops it if it is ringing right then (on the phone side).
//

import Foundation
import Observation
import WatchKit

@MainActor
@Observable
final class SmartAlarmController: NSObject {
    static let shared = SmartAlarmController()

    enum Phase: Equatable {
        /// Nothing scheduled (off, no window, or not armed yet).
        case idle
        /// A session is scheduled for the window's start.
        case armed(WristWakeWindow)
        /// The session is running and the detector is listening.
        case listening(WristWakeWindow)
        /// Buzzing now.
        case waking(reason: String)
        /// Woke the user this morning.
        case done(reason: String)
    }

    private(set) var phase: Phase = .idle
    /// Last detector probability (shown while listening).
    private(set) var lastProbability: Double?
    /// Health access was refused or is unavailable (the detector then uses motion only).
    private(set) var healthLimited = false

    @ObservationIgnored private var session: WKExtendedRuntimeSession?
    @ObservationIgnored private var monitor: WristWakeMonitor?
    @ObservationIgnored private var arming: WatchWakeArming?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var wakeStartedAt: Date?
    @ObservationIgnored private let motion = MotionSampler()
    @ObservationIgnored private let heart = HeartRateStream()

    private static let armedKey = "watch.armedWindow.v1"

    // MARK: Arming (app in front only)

    /// The phone sent a new context.
    func contextChanged() {
        armIfPossible()
    }

    /// Schedules (or re-schedules) the session for the phone's current window. Only works
    /// while the app is active; otherwise the next launch arms it.
    func armIfPossible(now: Date = Date()) {
        guard WKApplication.shared().applicationState == .active else { return }
        switch phase {
        case .listening, .waking: return
        case .idle, .armed, .done: break
        }
        let context = WatchStore.shared.context
        guard let context, context.wristWakeEnabled, let arming = context.arming,
              arming.window.earliest > now.addingTimeInterval(60),
              arming.window.earliest < now.addingTimeInterval(36 * 3600) else {
            disarm()
            return
        }
        if case .armed(let current) = phase, current == arming.window, session != nil { return }
        session?.invalidate()
        let session = WKExtendedRuntimeSession()
        session.delegate = self
        session.start(at: arming.window.earliest)
        self.session = session
        self.arming = arming
        phase = .armed(arming.window)
        if let data = try? JSONEncoder().encode(arming.window) {
            AppGroup.defaults.set(data, forKey: Self.armedKey)
        }
        Task {
            let granted = await heart.requestAccess()
            healthLimited = !granted
        }
    }

    private func disarm() {
        if case .armed = phase {
            session?.invalidate()
            session = nil
        }
        if case .armed = phase { phase = .idle }
        AppGroup.defaults.removeObject(forKey: Self.armedKey)
    }

    /// The window scheduled last (for complications and the home screen after relaunch).
    static var armedWindow: WristWakeWindow? {
        guard let data = AppGroup.defaults.data(forKey: armedKey) else { return nil }
        return try? JSONDecoder().decode(WristWakeWindow.self, from: data)
    }

    // MARK: Session handed over by watchOS

    /// Called from `WKApplicationDelegate.handle(_:)` when watchOS relaunches the app for a
    /// scheduled session. The delegate must be set here or watchOS ends the session.
    func adopt(_ session: WKExtendedRuntimeSession) {
        session.delegate = self
        self.session = session
        if session.state == .running {
            beginListening()
        }
    }

    // MARK: Listening

    private func beginListening(now: Date = Date()) {
        guard monitor == nil else { return }
        let expiry = session?.expirationDate ?? now.addingTimeInterval(Double(WristWakeWindow.maximumSessionMinutes) * 60)
        let context = WatchStore.shared.context
        guard let context, context.wristWakeEnabled, let arming = context.arming,
              arming.window.latest > now else {
            // Turned off or the alarm passed since arming: one soft click (required) and stop.
            softFinish(reason: "Wrist wake was turned off or your plan changed.")
            return
        }
        // Never later than the phone's decision, never past the session's end.
        let latest = min(arming.window.latest, expiry.addingTimeInterval(-30))
        guard latest > now.addingTimeInterval(60) else {
            softFinish(reason: "Your alarm moved later after the watch was armed, so your iPhone alarm will wake you.")
            return
        }
        let window = WristWakeWindow(earliest: max(arming.window.earliest, now), latest: latest)
        self.arming = arming
        phase = .listening(window)
        motion.start()
        heart.start(from: now)
        let weights = context.weights
        loop = Task { [weak self] in
            // Baseline: the night's heart rate so far (up to 8 hours back).
            let night = await self?.heart.heartRates(from: now.addingTimeInterval(-8 * 3600), to: now) ?? []
            guard let self else { return }
            self.monitor = WristWakeMonitor(window: window, weights: weights, nightHeartRates: night)
            await self.runEpochs(start: now)
        }
    }

    private func runEpochs(start: Date) async {
        var epochStart = start
        while !Task.isCancelled, monitor != nil {
            let next = epochStart.addingTimeInterval(60)
            let wait = max(1, next.timeIntervalSinceNow)
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, var current = monitor else { return }
            let epoch = WristEpochBuilder.epoch(start: epochStart, accelerationMagnitudes: motion.buffer.drain(),
                                                heartRates: heart.buffer.drain())
            var verdict = current.ingest(epoch, prior: arming?.prior(at: epochStart))
            if !verdict.shouldWake, let deadline = current.check(now: Date()) { verdict = deadline }
            monitor = current
            lastProbability = verdict.probability
            if verdict.shouldWake {
                wake(verdict)
                return
            }
            epochStart = next
        }
    }

    // MARK: Waking

    private func wake(_ verdict: WristWakeVerdict) {
        stopSensors()
        let reason = verdict.reason ?? "Time to get up."
        phase = .waking(reason: reason)
        let started = Date()
        wakeStartedAt = started
        session?.notifyUser(hapticType: .directionUp, repeatHandler: Self.escalation(startedAt: started))
        sendLog(verdict, firedAt: started)
    }

    /// Escalating haptics (Core's `WristHapticLevel`), built outside the main actor because
    /// watchOS calls it from its own queue. Returning 0 stops the repeats.
    private nonisolated static func escalation(startedAt: Date)
        -> @Sendable (UnsafeMutablePointer<WKHapticType>) -> TimeInterval {
        { type in
            guard let level = WristHapticLevel.level(afterSeconds: Date().timeIntervalSince(startedAt)) else { return 0 }
            switch level {
            case .gentle: type.pointee = .directionUp
            case .firm: type.pointee = .notification
            case .urgent: type.pointee = .retry
            }
            return level.interval
        }
    }

    /// The session must play a haptic; play the softest one once and finish.
    private func softFinish(reason: String) {
        stopSensors()
        phase = .done(reason: reason)
        session?.notifyUser(hapticType: .click, repeatHandler: nil)
    }

    /// "I'm up": stop buzzing, tell the phone (it stops its alarm only if it is ringing).
    func confirmAwake() {
        let planID = arming?.planID
        stopSensors()
        if session?.state == .running || session?.state == .scheduled {
            session?.invalidate()
        }
        session = nil
        if case .waking(let reason) = phase {
            phase = .done(reason: reason)
        } else if case .listening = phase {
            phase = .done(reason: "You were up before your wrist alarm.")
        }
        WatchConnectivityClient.shared.send(WatchAction(kind: .imUp, at: Date(), planID: planID, sessionLog: nil))
    }

    func reachedPlatform() {
        let planID = arming?.planID ?? WatchStore.shared.snapshot?.nextAlarm(after: Date().addingTimeInterval(-3 * 3600))?.plan.id
        WatchConnectivityClient.shared.send(WatchAction(kind: .onPlatform, at: Date(), planID: planID, sessionLog: nil))
    }

    private func sendLog(_ verdict: WristWakeVerdict, firedAt: Date) {
        guard let arming, let monitor else { return }
        let log = WristSessionLog(planID: arming.planID, window: monitor.window, scores: monitor.scores,
                                  firedAt: firedAt, kind: verdict.kind, reason: verdict.reason)
        WatchConnectivityClient.shared.send(WatchAction(kind: .wristWoke, at: firedAt, planID: arming.planID, sessionLog: log))
    }

    private func stopSensors() {
        loop?.cancel()
        loop = nil
        motion.stop()
        heart.stop()
    }

    private func sessionEnded() {
        stopSensors()
        monitor = nil
        session = nil
        AppGroup.defaults.removeObject(forKey: Self.armedKey)
        switch phase {
        case .armed, .listening: phase = .idle
        case .waking(let reason): phase = .done(reason: reason)
        case .idle, .done: break
        }
    }

    private func sessionWillExpire() {
        // Last chance inside the session: wake now if we have not (never later than the window).
        guard case .listening = phase else { return }
        var current = monitor
        let verdict = current?.check(now: .distantFuture)
            ?? WristWakeVerdict(shouldWake: true, kind: .deadline, probability: 0,
                                reason: "Reached the end of your wake window, so your wrist woke you on time.")
        monitor = current
        wake(verdict)
    }
}

// MARK: - WKExtendedRuntimeSessionDelegate

extension SmartAlarmController: WKExtendedRuntimeSessionDelegate {
    nonisolated func extendedRuntimeSessionDidStart(_ extendedRuntimeSession: WKExtendedRuntimeSession) {
        Task { @MainActor in
            self.beginListening()
        }
    }

    nonisolated func extendedRuntimeSessionWillExpire(_ extendedRuntimeSession: WKExtendedRuntimeSession) {
        Task { @MainActor in
            self.sessionWillExpire()
        }
    }

    nonisolated func extendedRuntimeSession(_ extendedRuntimeSession: WKExtendedRuntimeSession,
                                            didInvalidateWith reason: WKExtendedRuntimeSessionInvalidationReason,
                                            error: (any Error)?) {
        Task { @MainActor in
            self.sessionEnded()
        }
    }
}
