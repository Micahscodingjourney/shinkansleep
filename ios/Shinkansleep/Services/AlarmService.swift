//
//  AlarmService.swift
//  Shinkansleep — Services
//
//  Wraps AlarmKit's AlarmManager.shared: authorization, one-off fixed-date alarms per
//  plan, cancel/reschedule, and observation of `alarmUpdates`.
//
//  Fail-safe rule: when rescheduling, the new alarm is scheduled *before* the old one is
//  cancelled, so a failure never leaves the user without an alarm.
//

import ActivityKit
import AlarmKit
import AppIntents
import Foundation
import Observation
import SwiftUI

// MARK: - Metadata & intents

// `ShinkansleepAlarmMetadata` lives in Shared/AlarmMetadata.swift (also used by the widget
// extension's snooze countdown Live Activity).

/// Secondary "Open" button on the alarm alert: launches the app.
struct OpenShinkansleepIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Open Shinkansleep"
    static let openAppWhenRun: Bool = true

    @Parameter(title: "Alarm ID")
    var alarmID: String

    init() {
        alarmID = ""
    }

    init(alarmID: String) {
        self.alarmID = alarmID
    }

    func perform() async throws -> some IntentResult {
        .result()
    }
}

// MARK: - Persisted mapping

/// What we scheduled with AlarmKit for one plan. Persisted (planId -> record).
struct ScheduledAlarm: Codable, Sendable, Equatable {
    var alarmID: UUID
    /// When the AlarmKit alarm will ring.
    var fireDate: Date
    /// The plan's normal (fail-safe) wake time for this occurrence.
    var normalWakeAt: Date
    /// fireDate - normalWakeAt, in minutes (0 when not shifted).
    var extraSleepMinutes: Int
    /// Short human explanation of the current wake time ("Hayabusa 25 min late").
    var note: String?
    /// Train-aware snooze on the alarm (SnoozePolicy); nil = no snooze, "Open app" instead.
    var snoozeMinutes: Int? = nil
}

// MARK: - AlarmKit bridge (nonisolated, Sendable inputs only)

/// All direct AlarmKit calls live here. Inputs/outputs are Sendable, so calls from the
/// main actor never send non-Sendable AlarmKit values across isolation boundaries.
enum AlarmKitBridge {
    enum Authorization: Sendable, Equatable { case notDetermined, authorized, denied }

    nonisolated static func currentAuthorization() -> Authorization {
        map(AlarmManager.shared.authorizationState)
    }

    nonisolated static func requestAuthorization() async throws -> Authorization {
        let state = try await AlarmManager.shared.requestAuthorization()
        return map(state)
    }

    /// Schedules a fixed-date alarm. With `metadata.snoozeMinutes`, the secondary button is a
    /// train-aware snooze (AlarmKit "countdown" behaviour: it rings again after `postAlert`);
    /// without it (no snooze fits before the train), the button opens the app instead.
    /// `soundFile` is a sound in the app bundle, with extension ("chime.caf"); nil = system sound.
    nonisolated static func schedule(
        id: UUID,
        at date: Date,
        title: String,
        metadata: ShinkansleepAlarmMetadata,
        soundFile: String? = nil
    ) async throws {
        let titleResource = LocalizedStringResource(String.LocalizationValue(title))
        // The stopButton initializer exists in every iOS 26 SDK (deprecated from 26.1, where
        // the system draws its own stop control). The stop-less init only exists in the
        // 26.1+ SDK, so referencing it would break builds with Xcode 26.0.
        let stopButton = AlarmButton(
            text: "Stop",
            textColor: .white,
            systemImageName: "stop.circle.fill"
        )
        let presentation: AlarmPresentation
        let countdown: Alarm.CountdownDuration?
        let secondaryIntent: (any LiveActivityIntent)?
        if let snooze = metadata.snoozeMinutes, snooze > 0 {
            let snoozeButton = AlarmButton(
                text: "Snooze \(snooze) min",
                textColor: .white,
                systemImageName: "moon.zzz.fill"
            )
            let alert = AlarmPresentation.Alert(
                title: titleResource,
                stopButton: stopButton,
                secondaryButton: snoozeButton,
                secondaryButtonBehavior: .countdown
            )
            presentation = AlarmPresentation(
                alert: alert,
                countdown: AlarmPresentation.Countdown(title: "Snoozing. You'll still make your train."),
                paused: nil
            )
            countdown = Alarm.CountdownDuration(preAlert: nil, postAlert: TimeInterval(snooze * 60))
            secondaryIntent = nil
        } else {
            let openButton = AlarmButton(
                text: "Open app",
                textColor: .white,
                systemImageName: "tram.fill"
            )
            let alert = AlarmPresentation.Alert(
                title: titleResource,
                stopButton: stopButton,
                secondaryButton: openButton,
                secondaryButtonBehavior: .custom
            )
            presentation = AlarmPresentation(alert: alert)
            countdown = nil
            secondaryIntent = OpenShinkansleepIntent(alarmID: id.uuidString)
        }

        let attributes = AlarmAttributes<ShinkansleepAlarmMetadata>(
            presentation: presentation,
            metadata: metadata,
            tintColor: Color(red: 0x1F / 255, green: 0x4F / 255, blue: 0xA0 / 255)
        )
        // AlarmKit plays a bundled file only when the name includes its extension.
        let sound: AlertConfiguration.AlertSound
        if let soundFile {
            sound = .named(soundFile)
        } else {
            sound = .default
        }

        let configuration = AlarmManager.AlarmConfiguration<ShinkansleepAlarmMetadata>(
            countdownDuration: countdown,
            schedule: .fixed(date),
            attributes: attributes,
            stopIntent: nil,
            secondaryIntent: secondaryIntent,
            sound: sound
        )

        _ = try await AlarmManager.shared.schedule(id: id, configuration: configuration)
    }

    nonisolated static func cancel(id: UUID) throws {
        try AlarmManager.shared.cancel(id: id)
    }

    /// IDs of alarms AlarmKit still holds for this app (scheduled or alerting).
    nonisolated static func currentAlarmIDs() -> Set<UUID>? {
        guard let alarms = try? AlarmManager.shared.alarms else { return nil }
        return Set(alarms.map(\.id))
    }

    /// Iterates `alarmUpdates` forever, delivering (all ids, alerting ids) to `handler`.
    nonisolated static func observeUpdates(
        _ handler: @escaping @MainActor @Sendable (Set<UUID>, Set<UUID>) -> Void
    ) async {
        for await alarms in AlarmManager.shared.alarmUpdates {
            let all = Set(alarms.map(\.id))
            let alerting = Set(alarms.filter { $0.state == .alerting }.map(\.id))
            await handler(all, alerting)
        }
    }

    private nonisolated static func map(_ state: AlarmManager.AuthorizationState) -> Authorization {
        switch state {
        case .authorized: .authorized
        case .denied: .denied
        case .notDetermined: .notDetermined
        @unknown default: .notDetermined
        }
    }
}

// MARK: - AlarmService

@MainActor
@Observable
final class AlarmService {
    private static let storageKey = "alarms.scheduledByPlan.v1"

    private(set) var authorization: AlarmKitBridge.Authorization = .notDetermined
    /// planId -> what is scheduled with AlarmKit.
    private(set) var scheduled: [UUID: ScheduledAlarm] = [:]
    /// AlarmKit ids currently ringing.
    private(set) var alertingAlarmIDs: Set<UUID> = []
    private(set) var lastError: String?

    /// Called with the plan ids whose alarm left AlarmKit (it rang and was stopped, or was
    /// removed by the system). The coordinator then schedules the next occurrence.
    @ObservationIgnored var onAlarmsFinished: (@MainActor ([UUID]) -> Void)?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var observeTask: Task<Void, Never>?
    /// Screenshot mode: keep records but never call AlarmKit (no permission prompt, no real alarms).
    @ObservationIgnored private let simulated: Bool

    init(defaults: UserDefaults = .standard, simulated: Bool = false) {
        self.defaults = defaults
        self.simulated = simulated
        scheduled = Self.load(from: defaults)
        authorization = simulated ? .authorized : AlarmKitBridge.currentAuthorization()
    }

    // MARK: Authorization

    var isAuthorized: Bool { authorization == .authorized }

    func refreshAuthorization() {
        guard !simulated else { return }
        authorization = AlarmKitBridge.currentAuthorization()
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        guard !simulated else { return true }
        do {
            authorization = try await AlarmKitBridge.requestAuthorization()
        } catch {
            lastError = "Alarm permission failed: \(error.localizedDescription)"
            authorization = AlarmKitBridge.currentAuthorization()
        }
        return authorization == .authorized
    }

    // MARK: Observation

    func startObserving() {
        guard observeTask == nil, !simulated else { return }
        // AlarmService lives for the whole app lifetime (owned by AppServices).
        observeTask = Task {
            await AlarmKitBridge.observeUpdates { [weak self] allIDs, alertingIDs in
                self?.handleUpdate(allIDs: allIDs, alertingIDs: alertingIDs)
            }
        }
    }

    private func handleUpdate(allIDs: Set<UUID>, alertingIDs: Set<UUID>) {
        alertingAlarmIDs = alertingIDs
        // A record whose alarm is no longer in AlarmKit has fired (or was removed).
        let finished = scheduled.filter { !allIDs.contains($0.value.alarmID) }.map(\.key)
        guard !finished.isEmpty else { return }
        for planID in finished { scheduled[planID] = nil }
        persist()
        onAlarmsFinished?(finished)
    }

    /// Drops records whose alarm AlarmKit no longer knows about (e.g. fired while the app
    /// was not running). Returns the affected plan ids.
    @discardableResult
    func pruneFinished() -> [UUID] {
        guard !simulated, let ids = AlarmKitBridge.currentAlarmIDs() else { return [] }
        let finished = scheduled.filter { !ids.contains($0.value.alarmID) }.map(\.key)
        for planID in finished { scheduled[planID] = nil }
        if !finished.isEmpty { persist() }
        return finished
    }

    // MARK: Scheduling

    func record(for planID: UUID) -> ScheduledAlarm? { scheduled[planID] }

    /// Schedules (or moves) the plan's alarm to `fireDate`. The previous alarm is only
    /// cancelled after the new one is accepted by AlarmKit.
    /// `decision` (when known) sets the train-aware snooze: `SnoozePolicy.alarmKitSnooze`.
    func schedule(
        plan: TrainPlan,
        fireDate: Date,
        normalWakeAt: Date,
        note: String? = nil,
        decision: WakeDecision? = nil
    ) async throws {
        // Wave 2 (evening): an evening plan never sets an AlarmKit wake alarm (belt and braces;
        // RefreshCoordinator already leaves evening plans out).
        guard plan.createsWakeAlarm else { throw EveningPlanError.noWakeAlarmForEveningPlan }
        if !isAuthorized {
            await requestAuthorization()
        }
        let previous = scheduled[plan.id]
        let newID = UUID()
        let extra = max(0, Int((fireDate.timeIntervalSince(normalWakeAt) / 60).rounded()))
        let title = extra > 0
            ? "Good morning! +\(extra) min sleep — \(plan.label)"
            : "Time to wake up — \(plan.label)"
        let ringDecision = WakeDecision(wakeAt: fireDate, extraSleepMinutes: extra,
                                        reason: decision?.reason ?? .onTime)
        let offer = SnoozePolicy.alarmKitSnooze(plan: plan, decision: ringDecision, calendar: .current)
        let snooze: Int? = if case .safe(let minutes) = offer { minutes } else { nil }
        let metadata = ShinkansleepAlarmMetadata(
            planID: plan.id,
            line: plan.line.rawValue,
            extraSleepMinutes: extra,
            snoozeMinutes: snooze
        )
        do {
            if !simulated {
                try await AlarmKitBridge.schedule(id: newID, at: fireDate, title: title, metadata: metadata,
                                                  soundFile: AlarmSound.current(defaults).fileName)
            }
        } catch {
            lastError = "Couldn't set the alarm: \(error.localizedDescription)"
            throw error
        }
        scheduled[plan.id] = ScheduledAlarm(
            alarmID: newID,
            fireDate: fireDate,
            normalWakeAt: normalWakeAt,
            extraSleepMinutes: extra,
            note: note,
            snoozeMinutes: snooze
        )
        persist()
        if let previous, !simulated {
            try? AlarmKitBridge.cancel(id: previous.alarmID)
        }
        lastError = nil
    }

    /// Alias kept for readability at call sites that move an existing alarm.
    func reschedule(plan: TrainPlan, to fireDate: Date, normalWakeAt: Date, note: String?,
                    decision: WakeDecision? = nil) async throws {
        try await schedule(plan: plan, fireDate: fireDate, normalWakeAt: normalWakeAt, note: note, decision: decision)
    }

    /// Re-creates pending alarms with the same times (e.g. after the alarm sound changed).
    /// Each new alarm is scheduled before its old one is cancelled.
    func refreshPresentation(plans: [TrainPlan], decisions: [UUID: WakeDecision], now: Date = Date()) async {
        for plan in plans {
            guard let record = scheduled[plan.id], record.fireDate > now.addingTimeInterval(60) else { continue }
            try? await schedule(plan: plan, fireDate: record.fireDate, normalWakeAt: record.normalWakeAt,
                                note: record.note, decision: decisions[plan.id])
        }
    }

    func cancel(planID: UUID) {
        guard let record = scheduled[planID] else { return }
        if !simulated { try? AlarmKitBridge.cancel(id: record.alarmID) }
        scheduled[planID] = nil
        persist()
    }

    /// Cancels alarms for plans that no longer exist.
    func cancelAll(except keep: Set<UUID>) {
        for planID in scheduled.keys where !keep.contains(planID) {
            cancel(planID: planID)
        }
    }

    // MARK: Persistence

    private func persist() {
        let byString = Dictionary(uniqueKeysWithValues: scheduled.map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder().encode(byString) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    private static func load(from defaults: UserDefaults) -> [UUID: ScheduledAlarm] {
        guard let data = defaults.data(forKey: storageKey),
              let byString = try? JSONDecoder().decode([String: ScheduledAlarm].self, from: data)
        else { return [:] }
        var result: [UUID: ScheduledAlarm] = [:]
        for (key, value) in byString {
            if let id = UUID(uuidString: key) { result[id] = value }
        }
        return result
    }
}
