//
//  PlatformServices.swift
//  Shinkansleep — Services
//
//  Makes the app live where the user's eyes are in the morning: widgets (App Group snapshot),
//  the journey Live Activity, Control Center, Sleep Focus, calendar and location hints.
//  Owned by AppServices; runs after every RefreshCoordinator pass.
//
//  Every feature here is opt-in and display-only, with two narrow exceptions that both go
//  through RefreshCoordinator: the calendar context (CalendarGuard may only *reduce* extra
//  sleep) and "Tomorrow off" (skips one occurrence; never changes an alarm time).
//

import Foundation
import Observation
import UIKit

@MainActor
@Observable
final class PlatformServices {
    let skipLedger: SkipLedger
    let calendarService: CalendarService
    let location: LocationService

    /// A screen requested by a widget, control or intent ("status", "settings").
    var pendingRoute: String?
    /// Sleep Focus filter state (calm UI, quiet notifications).
    private(set) var sleepFocus: SleepFocusState

    @ObservationIgnored let journeys = JourneyActivityController()
    @ObservationIgnored private let publisher = SharedSnapshotPublisher()
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let planStore: PlanStore
    @ObservationIgnored private let statusCache: StatusCache
    @ObservationIgnored private let alarms: AlarmService
    @ObservationIgnored private let refresh: RefreshCoordinator
    @ObservationIgnored private let isScreenshotRun: Bool
    /// The occurrence (normal wake) for which the user already left home.
    @ObservationIgnored private var leftHomeFor: Date?

    private static let toggledOffOneOffKey = "platform.toggledOffOneOff.v1"
    @ObservationIgnored private let defaults: UserDefaults

    init(settings: AppSettings, planStore: PlanStore, statusCache: StatusCache, alarms: AlarmService,
         refresh: RefreshCoordinator, defaults: UserDefaults, isScreenshotRun: Bool) {
        self.settings = settings
        self.planStore = planStore
        self.statusCache = statusCache
        self.alarms = alarms
        self.refresh = refresh
        self.defaults = defaults
        self.isScreenshotRun = isScreenshotRun
        skipLedger = SkipLedger(defaults: defaults)
        calendarService = CalendarService()
        location = LocationService()
        sleepFocus = SharedSnapshotStore.sleepFocus
        WatchSyncService.shared.activate()

        refresh.skipLedger = skipLedger
        refresh.contextProvider = { [weak self] plan, occurrence in
            self?.context(for: plan, occurrence: occurrence)
        }
        location.onRegionEvent = { [weak self] region, inside in
            self?.handleRegion(region, inside: inside)
        }
    }

    // MARK: After every refresh

    func refreshFinished() async {
        guard !isScreenshotRun else { return }
        let now = Date()
        sleepFocus = SharedSnapshotStore.sleepFocus
        let snapshot = makeSnapshot(now: now)
        publisher.publish(snapshot, now: now)
        WatchSyncService.shared.publish(snapshot, now: now)
        let candidate = nextJourney(now: now)
        let canStart = UIApplication.shared.applicationState == .active
        await journeys.sync(settings.liveActivityEnabled ? candidate : nil, now: now, canStart: canStart)
        await syncLocation(candidate, now: now)
    }

    /// Settings changed something only the platform layer uses (no alarm change needed).
    func platformSettingsChanged() async {
        await refreshFinished()
    }

    // MARK: Calendar context

    private func context(for plan: TrainPlan, occurrence: Date) -> WakeContext? {
        guard settings.calendarAwarenessEnabled, calendarService.access == .granted,
              let constraint = calendarService.constraint(for: plan, occurrence: occurrence,
                                                          rideMinutes: settings.rideMinutes,
                                                          travelMinutes: settings.travelFromArrivalMinutes,
                                                          calendar: refresh.calendar)
        else { return nil }
        return WakeContext(calendarConstraint: constraint)
    }

    // MARK: Snapshot

    func makeSnapshot(now: Date) -> WidgetSnapshot {
        let toggledOff = toggledOffOneOff
        let plans = planStore.plans.map { plan -> SharedPlanEntry in
            let record = alarms.record(for: plan.id)
            let note = refresh.decisionNotes[plan.id]
            let decision = refresh.decisions[plan.id].map {
                SharedDecision($0, explanation: note?.explanation, calendarSuggestion: note?.calendarSuggestion)
            }
            var skipped = skipLedger.skippedOccurrence(for: plan.id, now: now)
            if skipped == nil, plan.isOneOff, !plan.isEnabled, toggledOff == plan.id {
                skipped = WakePlanner.nextOccurrence(of: TrainPlan.enabledCopy(plan), after: now, calendar: refresh.calendar)
            }
            return SharedPlanEntry(plan: plan, decision: decision,
                                   alarmAt: record.flatMap { $0.fireDate > now ? $0.fireDate : nil },
                                   normalWakeAt: record?.normalWakeAt, skippedOccurrence: skipped)
        }
        return WidgetSnapshot(generatedAt: now, plans: plans, statuses: statusCache.allStatuses,
                              lastRefreshAt: refresh.lastRefreshAt, fetchError: refresh.lastFetchError,
                              liveryID: settings.liveryID, sleepFocusActive: sleepFocus.isActive,
                              walkMinutes: settings.walkMinutes)
    }

    // MARK: Journey

    /// The journey to show: the one already running (until arrival), else the next alarm's.
    func nextJourney(now: Date) -> JourneyActivityInput? {
        let calendar = refresh.calendar
        if let active = journeys.activeJourney(),
           let plan = planStore.plan(id: active.planID), plan.isEnabled {
            let status = statusCache.status(for: plan.line)
            let decision: WakeDecision
            if let current = refresh.decisions[plan.id],
               abs(WakePlanner.normalWake(for: current).timeIntervalSince(active.normalWakeAt)) < 60 {
                decision = alarmDecision(plan: plan, fallback: current)
            } else {
                decision = WakePlanner.decide(plan: plan, status: status, on: active.normalWakeAt,
                                              now: now, calendar: calendar)
            }
            let end = NightBefore.journeyEnd(plan: plan, decision: decision, rideMinutes: settings.rideMinutes,
                                             calendar: calendar)
            if now < end { return input(plan: plan, decision: decision, status: status) }
        }
        let upcoming = alarms.scheduled
            .filter { $0.value.fireDate > now }
            .min { $0.value.fireDate < $1.value.fireDate }
        guard let upcoming, let plan = planStore.plan(id: upcoming.key), plan.isEnabled else { return nil }
        let reason = refresh.decisions[plan.id]?.reason ?? .noData
        let decision = WakeDecision(wakeAt: upcoming.value.fireDate,
                                    extraSleepMinutes: upcoming.value.extraSleepMinutes, reason: reason)
        return input(plan: plan, decision: decision, status: statusCache.status(for: plan.line))
    }

    /// The decision with the alarm's real fire time (AlarmKit is the truth for "when it rings").
    private func alarmDecision(plan: TrainPlan, fallback: WakeDecision) -> WakeDecision {
        guard let record = alarms.record(for: plan.id),
              abs(record.normalWakeAt.timeIntervalSince(WakePlanner.normalWake(for: fallback))) < 60
        else { return fallback }
        return WakeDecision(wakeAt: record.fireDate, extraSleepMinutes: record.extraSleepMinutes, reason: fallback.reason)
    }

    private func input(plan: TrainPlan, decision: WakeDecision, status: LineStatus?) -> JourneyActivityInput {
        let normal = WakePlanner.normalWake(for: decision)
        let forecast = NightBefore.forecast(plan: plan, status: status, occurrence: normal, calendar: refresh.calendar)
        let station = location.stationCoordinate(for: plan)
        let walk = location.walkMinutes(home: settings.homeCoordinate, station: station) ?? settings.walkMinutes
        return JourneyActivityInput(plan: plan, decision: decision, status: status, liveryID: settings.liveryID,
                                    walkMinutes: walk, rideMinutes: settings.rideMinutes,
                                    bedtime: settings.bedtime, forecast: forecast)
    }

    // MARK: Location

    private func syncLocation(_ journey: JourneyActivityInput?, now: Date) async {
        guard settings.locationTriggersEnabled else {
            await location.stop()
            NotificationService.cancel(identifiers: planStore.plans.map { Self.leaveID($0.id) })
            return
        }
        location.refreshAccess()
        let station = journey.flatMap { location.stationCoordinate(for: $0.plan) }
        await location.configure(home: settings.homeCoordinate, station: station)

        guard let journey else { return }
        let calendar = refresh.calendar
        let normal = WakePlanner.normalWake(for: journey.decision)
        let id = Self.leaveID(journey.plan.id)
        if let left = leftHomeFor, abs(left.timeIntervalSince(normal)) < 60 {
            NotificationService.cancel(identifiers: [id])
            return
        }
        let leaveAt = NightBefore.leaveAt(plan: journey.plan, decision: journey.decision,
                                          walkMinutes: journey.walkMinutes, calendar: calendar)
        let departure = WakePlanner.expectedDeparture(plan: journey.plan, decision: journey.decision, calendar: calendar)
        let delay = WakePlanner.assumedDelayMinutes(for: journey.decision)
        let late = delay > 0 ? " (about \(delay) min late)" : ""
        await NotificationService.schedule(
            title: "Time to leave 🚶",
            body: "\(journey.walkMinutes) min walk to \(journey.plan.departureStation). Your \(journey.plan.line.trainName) leaves at \(SmartWakeWindow.clock(departure, calendar))\(late).",
            at: leaveAt, identifier: id, essential: true, now: now)
    }

    private func handleRegion(_ region: LocationService.Region, inside: Bool) {
        let now = Date()
        guard let journey = nextJourney(now: now) else { return }
        let calendar = refresh.calendar
        let normal = WakePlanner.normalWake(for: journey.decision)
        let departure = WakePlanner.expectedDeparture(plan: journey.plan, decision: journey.decision, calendar: calendar)
        // Only on the journey's morning: between the alarm and departure.
        guard now >= journey.decision.wakeAt.addingTimeInterval(-30 * 60), now <= departure else { return }
        switch (region, inside) {
        case (.home, false):
            leftHomeFor = normal
            NotificationService.cancel(identifiers: [Self.leaveID(journey.plan.id)])
        case (.station, true):
            let delay = WakePlanner.assumedDelayMinutes(for: journey.decision)
            let late = delay > 0 ? ", about \(delay) min late" : ", on time"
            let body = "Your \(journey.plan.line.trainName) leaves at \(SmartWakeWindow.clock(departure, calendar))\(late). "
                + (journey.status?.message ?? "Check the departure board for your platform.")
            Task {
                await NotificationService.post(title: "You're at \(journey.plan.departureStation)",
                                               body: body, identifier: "station-\(journey.plan.id.uuidString)",
                                               essential: false)
            }
        default:
            break
        }
    }

    private static func leaveID(_ planID: UUID) -> String { "leave-\(planID.uuidString)" }

    // MARK: Sleep Focus

    func sleepFocusChanged() {
        sleepFocus = SharedSnapshotStore.sleepFocus
        publisher.publish(makeSnapshot(now: Date()))
    }

    // MARK: Intent actions

    /// "Tomorrow off" for the next alarm, or back on when something is already off.
    func toggleTomorrow(now: Date = Date()) async {
        // Back on: any upcoming skip, or a one-off plan this toggle switched off.
        let upcomingSkips = skipLedger.skipped.filter { $0.value > now }
        if !upcomingSkips.isEmpty {
            for planID in upcomingSkips.keys { skipLedger.unskip(planID: planID) }
            await refresh.refresh(trigger: .planChanged, fetch: false)
            return
        }
        if let id = toggledOffOneOff, let plan = planStore.plan(id: id), !plan.isEnabled {
            toggledOffOneOff = nil
            await AppServices.shared.setEnabled(true, planID: id)
            return
        }
        // Off: the next alarm.
        guard let next = alarms.scheduled.filter({ $0.value.fireDate > now })
                .min(by: { $0.value.fireDate < $1.value.fireDate }),
              let plan = planStore.plan(id: next.key)
        else { return }
        if plan.isOneOff {
            toggledOffOneOff = plan.id
            await AppServices.shared.setEnabled(false, planID: plan.id)
        } else {
            skipLedger.skip(planID: plan.id, occurrence: next.value.normalWakeAt)
            await refresh.refresh(trigger: .planChanged, fetch: false)
        }
    }

    private var toggledOffOneOff: UUID? {
        get { defaults.string(forKey: Self.toggledOffOneOffKey).flatMap(UUID.init(uuidString:)) }
        set { defaults.set(newValue?.uuidString, forKey: Self.toggledOffOneOffKey) }
    }

    /// Requests left in the App Group by the widget extension or a control.
    func consumePendingRequests() async {
        guard let request = SharedSnapshotStore.pendingRoute else { return }
        SharedSnapshotStore.pendingRoute = nil
        switch request {
        case "refresh":
            await refresh.refresh(trigger: .manual)
        case "toggleTomorrow":
            await toggleTomorrow()
        default:
            pendingRoute = request
        }
    }
}

private extension TrainPlan {
    static func enabledCopy(_ plan: TrainPlan) -> TrainPlan {
        var copy = plan
        copy.isEnabled = true
        return copy
    }
}
