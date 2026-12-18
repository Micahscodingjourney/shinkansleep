//
//  EveningGuardian.swift
//  Shinkansleep — Features/Evening
//
//  Wave 2 (evening, docs/WAVE2.md §7 N): the last-train guardian. For each evening plan active
//  tonight it fetches the real last connection (`/v1/last-train`, live delays included), works
//  out when to walk out (`EveningPlanner`) and schedules rate-limited local notifications:
//  a heads-up, "leave now" and, when a delay costs the connection, "your last train changed".
//
//  Location (only when the user allowed it and turned on leave reminders, never asked for
//  here): near the leave time, one fix from the existing `LocationService` tells whether the
//  rider is already home (inside the home geofence: nudges are cancelled) and, when the
//  station's coordinates are known, how long the walk to it really is.
//
//  Runs after every refresh (foreground, background refresh, silent push) and every minute
//  while the evening card is on screen. Never touches an alarm: evening plans have none.
//

import Foundation
import Observation

@MainActor
@Observable
final class EveningGuardian {
    static let shared = EveningGuardian()

    /// What we know about tonight for one evening plan.
    struct Tonight: Equatable {
        var connection: LastTrainConnection?
        /// True when the server said the last train has left (or there is no way home).
        var noConnection = false
        var fetchedAt: Date
        var walkMinutes: Int
        var isHome = false
    }

    private(set) var tonight: [UUID: Tonight] = [:]

    @ObservationIgnored private weak var services: AppServices?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var lastFix: (at: Date, point: EveningPlanner.GeoPoint)?
    @ObservationIgnored private let defaults: UserDefaults = .standard

    private static let logKey = "evening.nudgeLogs.v1"
    /// A location fix is taken at most this often, and only this close to the leave time.
    private static let fixInterval: TimeInterval = 10 * 60
    private static let fixWindow: TimeInterval = 45 * 60

    /// Hooks into the app's refresh cycle (called once from `AppServices.start()`).
    func attach(to services: AppServices) {
        guard self.services == nil else { return }
        self.services = services
        let previous = services.refresh.onRefreshFinished
        services.refresh.onRefreshFinished = { [weak self] in
            await previous?()
            await self?.refresh()
        }
    }

    /// The evening plan to show on Home right now, with what we know about it.
    func cardItem(now: Date) -> (plan: TrainPlan, tonight: Tonight)? {
        guard let services else { return nil }
        let calendar = services.refresh.calendar
        guard EveningPlanner.showsCard(now: now, calendar: calendar) else { return nil }
        return EveningPlanner.plansToGuard(services.planStore.plans, now: now, calendar: calendar)
            .compactMap { plan in tonight[plan.id].map { (plan: plan, tonight: $0) } }
            .first
    }

    // MARK: Refresh

    func refresh(now: Date = Date()) async {
        guard let services, !running, !ScreenshotMode.isActive else { return }
        running = true
        defer { running = false }
        let calendar = services.refresh.calendar
        let plans = EveningPlanner.plansToGuard(services.planStore.plans, now: now, calendar: calendar)
        let active = Set(plans.map(\.id))

        // Plans no longer guarded tonight (edited, turned off, morning again): drop their nudges.
        for id in Array(tonight.keys) where !active.contains(id) {
            tonight[id] = nil
            NotificationService.cancel(identifiers: Self.identifiers(id))
        }
        for plan in services.planStore.plans where !active.contains(plan.id) && plan.isEvening {
            NotificationService.cancel(identifiers: Self.identifiers(plan.id))
        }

        for plan in plans {
            await guardPlan(plan, services: services, now: now, calendar: calendar)
        }
    }

    private func guardPlan(_ plan: TrainPlan, services: AppServices, now: Date, calendar: Calendar) async {
        guard let from = LastTrain.stationSlug(for: plan.departureStation),
              let to = plan.arrivalStation.flatMap(LastTrain.stationSlug(for:)), from != to else {
            tonight[plan.id] = nil
            return
        }
        var state = tonight[plan.id]
        let leaveGuess = state?.connection.map { EveningPlanner.leaveTime(for: $0, walkMinutes: state?.walkMinutes ?? plan.prepMinutes) }
        if EveningPlanner.shouldFetch(lastFetch: state?.fetchedAt, leaveAt: leaveGuess, now: now) {
            let client = LastTrainClient(baseURL: services.settings.backendURL)
            switch await client.fetch(from: from, to: to, at: now) {
            case .connection(let connection):
                state = Tonight(connection: connection, fetchedAt: now, walkMinutes: state?.walkMinutes ?? plan.prepMinutes,
                                isHome: state?.isHome ?? false)
            case .noConnection:
                state = Tonight(connection: nil, noConnection: true, fetchedAt: now, walkMinutes: plan.prepMinutes)
            case .unavailable:
                // Fail soft: keep what we had (it is still tonight's timetable); try again next time.
                if state == nil { return }
            }
        }
        guard var current = state else { return }

        // Walk minutes: the plan's "walk to the station"; the rider's position when allowed.
        current.walkMinutes = plan.prepMinutes
        if let connection = current.connection {
            let leaveAt = EveningPlanner.leaveTime(for: connection, walkMinutes: plan.prepMinutes)
            if let fix = await locationFix(services: services, near: leaveAt, now: now) {
                let home = services.settings.homeCoordinate.map {
                    EveningPlanner.GeoPoint(latitude: $0.latitude, longitude: $0.longitude)
                }
                let station = services.platform.location.stationCoordinate(for: plan).map {
                    EveningPlanner.GeoPoint(latitude: $0.latitude, longitude: $0.longitude)
                }
                current.isHome = EveningPlanner.isAtHome(fix: fix, home: home, radiusMetres: LocationService.homeRadius)
                current.walkMinutes = EveningPlanner.walkMinutes(fix: fix, station: station, fallback: plan.prepMinutes)
            }
        }
        tonight[plan.id] = current
        await scheduleNudges(plan: plan, state: current, now: now, calendar: calendar)
    }

    /// One fix near the leave time, only with location already allowed and leave reminders on.
    private func locationFix(services: AppServices, near leaveAt: Date, now: Date) async -> EveningPlanner.GeoPoint? {
        let location = services.platform.location
        location.refreshAccess()
        guard services.settings.locationTriggersEnabled,
              location.access == .whenInUse || location.access == .always,
              abs(leaveAt.timeIntervalSince(now)) <= Self.fixWindow else { return nil }
        if let lastFix, now.timeIntervalSince(lastFix.at) < Self.fixInterval { return lastFix.point }
        guard let coordinate = await location.currentLocation() else { return lastFix?.point }
        let point = EveningPlanner.GeoPoint(latitude: coordinate.latitude, longitude: coordinate.longitude)
        lastFix = (now, point)
        return point
    }

    // MARK: Notifications

    private func scheduleNudges(plan: TrainPlan, state: Tonight, now: Date, calendar: Calendar) async {
        let day = EveningPlanner.eveningDay(containing: now, calendar: calendar)
        var logs = loadLogs()
        var log = EveningPlanner.NudgeLog.tonight(logs[plan.id.uuidString], eveningDay: day)
        let candidates = state.connection.map {
            EveningPlanner.nudges(connection: $0, walkMinutes: state.walkMinutes, now: now,
                                  previousLeaveAt: log.leaveAt, isHome: state.isHome)
        } ?? []
        let admitted = log.admit(candidates, now: now)
        // Replace every pending evening notification for this plan with the admitted ones.
        NotificationService.cancel(identifiers: Self.identifiers(plan.id))
        for nudge in admitted {
            guard let connection = state.connection else { break }
            let text = Self.text(for: nudge, connection: connection, plan: plan, calendar: calendar)
            // "Changed" goes out right away (a few seconds out, so it is a scheduled request too).
            let fireAt = max(nudge.fireAt, now.addingTimeInterval(5))
            await NotificationService.schedule(title: text.title, body: text.body, at: fireAt,
                                               identifier: Self.identifier(plan.id, nudge.kind),
                                               essential: nudge.kind != .headsUp, now: now)
        }
        log.commit(admitted, now: now)
        logs[plan.id.uuidString] = log
        saveLogs(logs)
    }

    static func identifier(_ planID: UUID, _ kind: EveningPlanner.NudgeKind) -> String {
        "evening-\(kind.rawValue)-\(planID.uuidString)"
    }

    static func identifiers(_ planID: UUID) -> [String] {
        EveningPlanner.NudgeKind.allCases.map { identifier(planID, $0) }
    }

    static func text(for nudge: EveningPlanner.Nudge, connection: LastTrainConnection, plan: TrainPlan,
                     calendar: Calendar) -> (title: String, body: String) {
        let train = SmartWakeWindow.clock(nudge.lastTrain, calendar)
        let leave = SmartWakeWindow.clock(nudge.leaveAt, calendar)
        let station = LastTrain.stationName(connection.from)
        let home = LastTrain.stationName(connection.to)
        switch nudge.kind {
        case .headsUp:
            return (String(localized: "Last train tonight \(train)"),
                    String(localized: "Leave by \(leave) to catch it at \(station) and get home to \(home)."))
        case .leaveNow:
            return (String(localized: "Time to head for the station 🚶"),
                    String(localized: "Leave now for the \(train) from \(station), your last train to \(home)."))
        case .changed:
            return (String(localized: "Your last train changed"),
                    String(localized: "Delays mean the later train may miss its connection. Take the \(train) from \(station): leave by \(leave)."))
        }
    }

    // MARK: Persistence

    private func loadLogs() -> [String: EveningPlanner.NudgeLog] {
        guard let data = defaults.data(forKey: Self.logKey),
              let logs = try? JSONDecoder().decode([String: EveningPlanner.NudgeLog].self, from: data) else { return [:] }
        return logs
    }

    private func saveLogs(_ logs: [String: EveningPlanner.NudgeLog]) {
        // Keep only the last couple of evenings' logs.
        let cutoff = Date().addingTimeInterval(-2 * 86_400)
        let kept = logs.filter { $0.value.eveningDay >= cutoff }
        if let data = try? JSONEncoder().encode(kept) { defaults.set(data, forKey: Self.logKey) }
    }
}
