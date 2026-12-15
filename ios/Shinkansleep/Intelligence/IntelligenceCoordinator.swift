//
//  IntelligenceCoordinator.swift
//  Shinkansleep — Intelligence
//
//  Wires the on-device AI features into the app (docs/AI.md 4, 5, 8):
//  - RefreshCoordinator hooks: confirmed skips/one-off wakes (from Ask) and opt-in smart wake
//    (bandit arm inside the safe envelope, applied through Core's `decide(..., context:)`,
//    which may only ring earlier).
//  - Ring tracking (what rang, when) for the morning briefing, the mood check-in (bandit
//    reward) and commute learning.
//  - The morning briefing: generated + validated, spoken once per ring within 45 min.
//

import Foundation
import Observation

@MainActor
@Observable
final class IntelligenceCoordinator {
    static let shared = IntelligenceCoordinator()

    let store = IntelligenceStore()
    let availability = IntelligenceAvailability.shared
    let speaker = BriefingSpeaker.shared
    let sleepReader = SleepHistoryReader()
    let calendarReader = CalendarEventReader()

    /// The briefing shown on Home for the current ring (also spoken).
    private(set) var briefing: BriefingResult?
    private(set) var isPreparingBriefing = false

    @ObservationIgnored private(set) var services: AppServices?
    @ObservationIgnored private var askService: AskService?

    /// How long after a ring the briefing is still played.
    static let briefingWindow: TimeInterval = 45 * 60
    /// Smart wake needs this many nights of stage data.
    static let minimumNights = 3

    var ask: AskService? { askService }

    // MARK: Setup

    func attach(to services: AppServices) {
        guard self.services == nil else { return }
        self.services = services
        askService = AskService(services: services, store: store)
        availability.userEnabled = { [weak self] in self?.store.smartFeaturesEnabled ?? false }
        availability.refresh()

        let refresh = services.refresh
        refresh.occurrenceProvider = { [weak self] plan, now in
            guard let self else { return WakePlanner.nextOccurrence(of: plan, after: now, calendar: refresh.calendar) }
            return self.store.overrides.nextOccurrence(of: plan, after: now, calendar: refresh.calendar)
        }
        refresh.isSkipped = { [weak self] plan, occurrence in
            self?.store.overrides.isSkipped(plan.id, onDayOf: occurrence, calendar: refresh.calendar) ?? false
        }
        refresh.wakeAdjuster = { [weak self] plan, status, occurrence, now, base in
            self?.adjust(plan: plan, status: status, occurrence: occurrence, now: now, base: base) ?? base
        }
        let previous = services.alarms.onAlarmsFinished
        services.alarms.onAlarmsFinished = { [weak self] ids in
            previous?(ids)
            self?.alarmsFinished(ids)
        }
        store.pruneOverrides(now: Date(), calendar: refresh.calendar)
        Task { await refreshSleepHistory() }
    }

    /// App became active: catch rings that happened while the app was not running, then play
    /// the briefing if one is due.
    func appBecameActive(now: Date = Date()) {
        availability.refresh()
        detectMissedRings(now: now)
        Task { await playBriefingIfDue(now: now) }
    }

    // MARK: Wake adjustment (called from RefreshCoordinator.applyPlans)

    func adjust(plan: TrainPlan, status: LineStatus?, occurrence: Date, now: Date, base: WakeDecision) -> WakeDecision {
        guard let services else { return base }
        let calendar = services.refresh.calendar
        let key = IntelligenceStore.occurrenceKey(planID: plan.id, normalWake: occurrence)
        var decision = base

        if let wake = store.overrides.wakeTime(for: plan, normalWake: occurrence, calendar: calendar) {
            // A one-off wake the user confirmed in Ask (validated ≤ latest safe wake).
            let extra = max(0, Int(wake.timeIntervalSince(occurrence) / 60))
            decision = WakeDecision(wakeAt: wake, extraSleepMinutes: extra, reason: base.reason)
        } else if store.smartWakeEnabled, store.profile.nights >= Self.minimumNights {
            decision = smartWake(plan: plan, status: status, occurrence: occurrence, now: now, base: base,
                                 key: key, calendar: calendar)
        }
        store.setScheduledRing(RingEvent(planID: plan.id, rangAt: decision.wakeAt, normalWakeAt: occurrence, occurrenceKey: key))
        return decision
    }

    private func smartWake(plan: TrainPlan, status: LineStatus?, occurrence: Date, now: Date, base: WakeDecision,
                           key: String, calendar: Calendar) -> WakeDecision {
        let window = store.smartWakeWindowMinutes
        // One arm per morning (the bandit samples once); later refreshes re-anchor it to the
        // current envelope, so a delay update moves the whole window.
        var chosen = store.smartPlan(for: key)
        if chosen == nil {
            var rng = SystemRandomNumberGenerator()
            let onset = SleepOnsetEstimator.estimate(onsets: store.onsets, wakeDay: occurrence, calendar: calendar)
            chosen = SmartWakePlanner.plan(decision: base, normalWake: occurrence, windowMinutes: window,
                                           profile: store.profile, onset: onset,
                                           isWeekend: calendar.isDateInWeekend(occurrence),
                                           sleptHoursLastNight: store.lastNightHours, bandit: store.bandit,
                                           japanese: Locale.current.identifier.hasPrefix("ja"), rng: &rng)
            if let chosen { store.storeSmartPlan(chosen, for: key) }
        }
        guard var smart = chosen,
              let envelope = WakeEnvelope.make(decision: base, normalWake: occurrence, windowMinutes: window) else {
            return base
        }
        smart.wakeAt = envelope.clamp(envelope.latest.addingTimeInterval(TimeInterval(-smart.arm.minutes * 60)))
        guard let choice = SmartWakePlanner.smartWakeChoice(smart) else { return base }
        return WakePlanner.decide(plan: plan, status: status, on: occurrence, now: now, calendar: calendar,
                                  context: WakeContext(smartWake: choice)).decision
    }

    /// The smart-wake explanation for an occurrence, when smart wake moved it.
    func smartWakeReason(planID: UUID, normalWake: Date) -> String? {
        guard store.smartWakeEnabled,
              let plan = store.smartPlan(for: IntelligenceStore.occurrenceKey(planID: planID, normalWake: normalWake)),
              plan.arm != .offset0 else { return nil }
        return plan.reason
    }

    // MARK: Sleep history

    func refreshSleepHistory() async {
        guard store.smartWakeEnabled, sleepReader.isAvailable else { return }
        let history = await sleepReader.recentNights()
        store.updateSleepHistory(nights: history.nights, lastNightHours: history.lastNightHours)
    }

    func enableSmartWake(_ enabled: Bool) async {
        store.smartWakeEnabled = enabled
        if enabled {
            _ = await sleepReader.requestAccess()
            await refreshSleepHistory()
        }
        await services?.refresh.refresh(trigger: .settings, fetch: false)
    }

    func enableCalendar(_ enabled: Bool) async {
        store.calendarEnabled = enabled ? await calendarReader.requestAccess() : false
    }

    // MARK: Rings

    private func alarmsFinished(_ planIDs: [UUID]) {
        let now = Date()
        for id in planIDs {
            guard let ring = store.scheduledRings[id] else { continue }
            store.recordRing(RingEvent(planID: id, rangAt: min(now, ring.rangAt), normalWakeAt: ring.normalWakeAt,
                                       occurrenceKey: ring.occurrenceKey))
        }
        Task { await playBriefingIfDue(now: now) }
    }

    private func detectMissedRings(now: Date) {
        var recent: RingEvent?
        for ring in store.scheduledRings.values where ring.rangAt <= now && now.timeIntervalSince(ring.rangAt) < 3 * 3600 {
            if recent == nil || ring.rangAt > recent!.rangAt { recent = ring }
        }
        if let recent, store.lastRing?.occurrenceKey != recent.occurrenceKey {
            store.recordRing(recent)
        }
    }

    /// Mood check-in (one tap). Feeds the bandit reward when smart wake chose this ring.
    func checkIn(mood: Int?) {
        store.checkIn(mood: mood, now: Date())
    }

    /// "I'm on the platform": one commute observation for the plan that rang.
    func reachedPlatform(now: Date = Date()) {
        guard let ring = store.lastRing, let plan = services?.planStore.plan(id: ring.planID) else { return }
        store.recordCommute(CommuteObservation(alarmDismissedAt: ring.rangAt, leftHomeAt: nil, reachedPlatformAt: now),
                            plan: plan)
    }

    // MARK: Briefing

    func playBriefingIfDue(now: Date = Date()) async {
        guard store.briefingEnabled, let ring = store.lastRing,
              now >= ring.rangAt, now.timeIntervalSince(ring.rangAt) <= Self.briefingWindow,
              store.briefingPlayedFor != ring.occurrenceKey else { return }
        guard let result = await prepareBriefing(for: ring, now: now) else { return }
        store.markBriefingPlayed(ring.occurrenceKey)
        speak(result.text)
    }

    func speak(_ text: String) {
        let japanese = GroundingText.containsJapanese(text)
        speaker.speak(text, locale: Locale(identifier: japanese ? "ja_JP" : "en_US"), voiceIdentifier: store.briefingVoiceIdentifier)
    }

    /// Builds the fact sheet and generates (or reuses) the briefing for `ring`.
    @discardableResult
    func prepareBriefing(for ring: RingEvent, now: Date = Date()) async -> BriefingResult? {
        guard let services, let plan = services.planStore.plan(id: ring.planID) else { return nil }
        isPreparingBriefing = true
        defer { isPreparingBriefing = false }
        let calendar = services.refresh.calendar
        let locale = Locale.current
        let japanese = locale.identifier.hasPrefix("ja")
        let status = services.statusCache.status(for: plan.line)
        let decision = services.refresh.decisions[plan.id]
            ?? WakePlanner.decide(plan: plan, status: status, on: ring.normalWakeAt, now: now, calendar: calendar)
        let departure = WakePlanner.departureDate(for: plan, wakeDate: ring.normalWakeAt, calendar: calendar)
        let prediction = await ForecastClient(baseURL: services.settings.backendURL)
            .prediction(line: plan.line, departure: departure, japanese: japanese)
        let event = store.calendarEnabled
            ? calendarReader.firstEvent(onDayOf: ring.normalWakeAt, notBefore: now, calendar: calendar) : nil
        let weather = services.weather.reading.map { (tempC: Int($0.temperature.rounded()), precipitation: $0.code >= 51) }
        let facts = BriefingFactsBuilder.build(plan: plan, decision: decision, status: status, prediction: prediction,
                                               firstEvent: event.map { (title: $0.title, start: $0.start) },
                                               weather: weather, now: now, calendar: calendar, locale: locale)
        let hash = facts.stableHash
        if let cached = store.briefingCache, cached.factsHash == hash {
            let result = BriefingResult(text: cached.text, usedModel: cached.usedModel, failure: nil, latency: .zero, modelVariant: nil)
            briefing = result
            return result
        }
        let result = await BriefingGenerator().generate(facts: facts, style: store.briefingStyle)
        store.storeBriefing(CachedBriefing(factsHash: hash, text: result.text, usedModel: result.usedModel, createdAt: now))
        store.log(IntelligenceEvalRecord(at: now, feature: .briefing, promptVersion: BriefingGenerator.promptVersion,
                                         modelVariant: result.modelVariant ?? "template",
                                         latencyMilliseconds: Int(result.latency.components.seconds * 1000
                                            + result.latency.components.attoseconds / 1_000_000_000_000_000),
                                         usedModel: result.usedModel, verdict: result.failure ?? "ok"))
        briefing = result
        return result
    }

    /// Preview from Settings: the briefing for the next alarm, spoken now.
    func previewBriefing() async {
        guard let services else { return }
        let now = Date()
        let calendar = services.refresh.calendar
        var next: (id: UUID, wake: Date)?
        for plan in services.planStore.enabledPlans {
            guard let wake = store.overrides.nextOccurrence(of: plan, after: now, calendar: calendar) else { continue }
            if next == nil || wake < next!.wake { next = (id: plan.id, wake: wake) }
        }
        guard let next else { return }
        let ring = RingEvent(planID: next.id, rangAt: now, normalWakeAt: next.wake,
                             occurrenceKey: IntelligenceStore.occurrenceKey(planID: next.id, normalWake: next.wake))
        if let result = await prepareBriefing(for: ring, now: now) { speak(result.text) }
    }
}
