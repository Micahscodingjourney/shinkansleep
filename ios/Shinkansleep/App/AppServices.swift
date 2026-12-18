//
//  AppServices.swift
//  Shinkansleep — App
//
//  The app's object graph. One instance, shared by SwiftUI (via .environment), the
//  UIApplicationDelegate (push) and the background-refresh handler.
//

import Foundation
import Observation

@MainActor
@Observable
final class AppServices {
    static let shared = AppServices()

    let settings: AppSettings
    let planStore: PlanStore
    let statusCache: StatusCache
    let alarms: AlarmService
    let refresh: RefreshCoordinator
    let push: PushService
    let weather: WeatherService
    /// Widgets, Live Activity, Control Center, Focus, calendar and location (all opt-in).
    let platform: PlatformServices
    /// Wave 1 (trips): delay distributions per leg (`TripOdds`, decision card).
    let distributions: DistributionStore

    @ObservationIgnored private var started = false

    private init() {
        // Before anything captures a calendar: "Japan time" testing mode sets the process time zone.
        JapanTimeMode.apply()
        // Screenshot UI tests get their own seeded storage and simulated alarms.
        let screenshots = ScreenshotMode.isActive
        let defaults = screenshots ? ScreenshotMode.makeDefaults() : .standard
        let settings = AppSettings(defaults: defaults)
        let planStore = PlanStore(defaults: defaults)
        let statusCache = StatusCache(defaults: defaults)
        let alarms = AlarmService(defaults: defaults, simulated: screenshots)
        let refresh = RefreshCoordinator(planStore: planStore, statusCache: statusCache,
                                         alarms: alarms, settings: settings)
        let push = PushService(settings: settings, planStore: planStore, alarms: alarms, refresh: refresh)
        self.settings = settings
        self.planStore = planStore
        self.statusCache = statusCache
        self.alarms = alarms
        self.refresh = refresh
        self.push = push
        self.weather = WeatherService(defaults: defaults)
        let platform = PlatformServices(settings: settings, planStore: planStore, statusCache: statusCache,
                                        alarms: alarms, refresh: refresh, defaults: defaults,
                                        isScreenshotRun: screenshots)
        self.platform = platform
        // Wave 1 (trips): per-leg delay distributions for the connection odds.
        let distributions = DistributionStore(settings: settings)
        self.distributions = distributions
        refresh.distributions = distributions
        // Wave 1 (integration): the decision card and Live Activity use the trip's legs and
        // the fetched distributions for each plan's next occurrence.
        JourneyOddsMonitor.shared.provider = TripOddsProvider()
        JourneyOddsMonitor.shared.distributions = { [weak distributions, weak planStore, weak refresh] in
            guard let distributions, let planStore else { return [:] }
            let calendar = refresh?.calendar ?? Calendar.current
            let now = Date()
            var merged: [ShinkansenLine: DelayDistribution] = [:]
            for plan in planStore.enabledPlans {
                let day = WakePlanner.nextOccurrence(of: plan, after: now, calendar: calendar) ?? now
                merged.merge(distributions.distributions(for: plan, on: day, calendar: calendar)) { current, _ in current }
            }
            return merged
        }

        // After every refresh: queue the next BG refresh and tell the backend our wake times.
        refresh.onRefreshFinished = { [weak alarms, weak push, weak platform] in
            guard let alarms, let push else { return }
            // Screenshot runs schedule no background work (PushService skips them too).
            guard !screenshots else { return }
            BackgroundRefresh.scheduleNext(before: BackgroundRefresh.referenceWake(from: Array(alarms.scheduled.values)))
            // Widgets, Live Activity and location hints follow every decision.
            await platform?.refreshFinished()
            await push.syncRegistration()
        }
        // An alarm rang and was stopped → schedule the plan's next occurrence.
        alarms.onAlarmsFinished = { [weak refresh] _ in
            guard let refresh else { return }
            Task { await refresh.refresh(trigger: .alarmFinished, fetch: false) }
        }
    }

    /// "Japan time" was switched in Settings: re-apply the time zone, give every service a
    /// fresh calendar and recompute (existing alarms are rescheduled to the JST wake times).
    func clockModeChanged() async {
        JapanTimeMode.apply()
        let calendar = Calendar.current
        refresh.calendar = calendar
        push.calendar = calendar
        platform.skipLedger.calendar = calendar
        platform.journeys.calendar = calendar
        ExperienceStore.shared.calendar = calendar
        await refresh.settingsChanged()
    }

    /// Call once when the UI appears.
    func start() {
        guard !started else { return }
        started = true
        IntelligenceCoordinator.shared.attach(to: self)
        ExperienceStore.shared.attach(to: self)
        EveningGuardian.shared.attach(to: self) // Wave 2 (evening): last-train guardian after every refresh
        alarms.refreshAuthorization()
        alarms.startObserving()
        // Wave 1 (nap): pick up a nap alarm that was running before a relaunch.
        NapAlarmService.shared.resumeIfNeeded()
        Task {
            await platform.consumePendingRequests()
            await refresh.refresh(trigger: .launch)
        }
        Task { await weather.refresh() }
    }

    // MARK: Plan actions used by the UI

    func save(_ plan: TrainPlan) async {
        if planStore.plan(id: plan.id) != nil {
            planStore.update(plan)
        } else {
            planStore.add(plan)
        }
        if !alarms.isAuthorized {
            await alarms.requestAuthorization()
        }
        await refresh.refresh(trigger: .planChanged, fetch: false)
    }

    func delete(planID: UUID) async {
        alarms.cancel(planID: planID)
        planStore.delete(id: planID)
        await refresh.refresh(trigger: .planChanged, fetch: false)
    }

    func setEnabled(_ isEnabled: Bool, planID: UUID) async {
        planStore.setEnabled(isEnabled, id: planID)
        if !isEnabled { alarms.cancel(planID: planID) }
        await refresh.refresh(trigger: .planChanged, fetch: false)
    }
}
