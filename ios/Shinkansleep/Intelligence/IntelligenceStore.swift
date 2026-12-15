//
//  IntelligenceStore.swift
//  Shinkansleep — Intelligence
//
//  On-device state of the AI features, persisted as small JSON blobs in UserDefaults:
//  settings, per-day plan overrides (applied only from confirmed proposals, with undo), Ask
//  per-plan extras, the smart-wake bandit and light-sleep profile, the mood log, the cached
//  briefing and the eval log. Nothing here leaves the device.
//

import Foundation
import Observation

/// One tap on the after-wake check-in.
struct MoodEntry: Codable, Sendable, Equatable {
    var date: Date
    var planID: UUID
    /// 1, 3 or 5 (the three faces).
    var mood: Int
    var arm: WakeArm?
}

/// What rang, so the check-in and briefing can refer to it.
struct RingEvent: Codable, Sendable, Equatable {
    var planID: UUID
    var rangAt: Date
    var normalWakeAt: Date
    var occurrenceKey: String
}

struct CachedBriefing: Codable, Sendable, Equatable {
    var factsHash: String
    var text: String
    var usedModel: Bool
    var createdAt: Date
}

@MainActor
@Observable
final class IntelligenceStore {
    private enum Key {
        static let smartFeatures = "intelligence.smartFeatures"
        static let briefing = "intelligence.briefingEnabled"
        static let briefingVoice = "intelligence.briefingVoice"
        static let briefingStyle = "intelligence.briefingStyle"
        static let smartWake = "intelligence.smartWakeEnabled"
        static let smartWakeWindow = "intelligence.smartWakeWindow"
        static let overrides = "intelligence.overrides.v1"
        static let extras = "intelligence.planExtras.v1"
        static let bandit = "intelligence.bandit.v1"
        static let profile = "intelligence.sleepProfile.v1"
        static let onsets = "intelligence.sleepOnsets.v1"
        static let lastNightHours = "intelligence.lastNightHours"
        static let smartPlans = "intelligence.smartWakePlans.v1"
        static let moods = "intelligence.moods.v1"
        static let ring = "intelligence.lastRing.v1"
        static let checkInDone = "intelligence.checkInDone"
        static let briefingCache = "intelligence.briefingCache.v1"
        static let briefingPlayed = "intelligence.briefingPlayed"
        static let evalLog = "intelligence.evalLog.v1"
        static let commute = "intelligence.commute.v1"
        static let scheduledRings = "intelligence.scheduledRings.v1"
        static let calendarEnabled = "intelligence.calendarEnabled"
    }

    @ObservationIgnored private let defaults: UserDefaults

    // MARK: Settings

    /// Settings > Smart features (default on). Off forces every feature to its template.
    var smartFeaturesEnabled: Bool { didSet { defaults.set(smartFeaturesEnabled, forKey: Key.smartFeatures) } }
    /// Settings > Morning briefing.
    var briefingEnabled: Bool { didSet { defaults.set(briefingEnabled, forKey: Key.briefing) } }
    /// AVSpeechSynthesisVoice identifier, nil = best installed voice for the language.
    var briefingVoiceIdentifier: String? { didSet { defaults.set(briefingVoiceIdentifier, forKey: Key.briefingVoice) } }
    var briefingStyle: BriefingStyle { didSet { defaults.set(briefingStyle.rawValue, forKey: Key.briefingStyle) } }
    /// Settings > Smart wake (opt-in): may ring up to `smartWakeWindowMinutes` earlier, never later.
    var smartWakeEnabled: Bool { didSet { defaults.set(smartWakeEnabled, forKey: Key.smartWake) } }
    var smartWakeWindowMinutes: Int { didSet { defaults.set(smartWakeWindowMinutes, forKey: Key.smartWakeWindow) } }
    /// Settings > Use my calendar (read-only first event for the briefing and Ask).
    var calendarEnabled: Bool { didSet { defaults.set(calendarEnabled, forKey: Key.calendarEnabled) } }

    // MARK: State

    private(set) var overrides: PlanOverrides
    private(set) var extras: [UUID: PlanExtras]
    private(set) var bandit: LinearThompsonBandit
    private(set) var profile: LightSleepProfile
    private(set) var onsets: [Date]
    private(set) var lastNightHours: Double?
    /// Smart-wake plans keyed by `occurrenceKey`.
    private(set) var smartPlans: [String: SmartWakePlan]
    private(set) var moods: [MoodEntry]
    private(set) var lastRing: RingEvent?
    private(set) var checkInDoneFor: String?
    private(set) var briefingCache: CachedBriefing?
    private(set) var briefingPlayedFor: String?
    private(set) var evalLog: IntelligenceEvalLog
    private(set) var commute: [UUID: CommuteIntelligence]
    /// The ring each plan's scheduled alarm will produce (to recognise it after it rang).
    private(set) var scheduledRings: [UUID: RingEvent]
    /// The state before the last applied proposal (one-step undo).
    private(set) var undoOverrides: PlanOverrides?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        smartFeaturesEnabled = defaults.object(forKey: Key.smartFeatures) as? Bool ?? true
        briefingEnabled = defaults.object(forKey: Key.briefing) as? Bool ?? true
        briefingVoiceIdentifier = defaults.string(forKey: Key.briefingVoice)
        briefingStyle = defaults.string(forKey: Key.briefingStyle).flatMap(BriefingStyle.init(rawValue:)) ?? .calm
        smartWakeEnabled = defaults.bool(forKey: Key.smartWake)
        smartWakeWindowMinutes = defaults.object(forKey: Key.smartWakeWindow) as? Int ?? 10
        overrides = Self.load(PlanOverrides.self, defaults, Key.overrides) ?? PlanOverrides()
        extras = Self.load([UUID: PlanExtras].self, defaults, Key.extras) ?? [:]
        bandit = Self.load(LinearThompsonBandit.self, defaults, Key.bandit) ?? .wakeDefault()
        profile = Self.load(LightSleepProfile.self, defaults, Key.profile) ?? LightSleepProfile()
        onsets = Self.load([Date].self, defaults, Key.onsets) ?? []
        lastNightHours = defaults.object(forKey: Key.lastNightHours) as? Double
        smartPlans = Self.load([String: SmartWakePlan].self, defaults, Key.smartPlans) ?? [:]
        moods = Self.load([MoodEntry].self, defaults, Key.moods) ?? []
        lastRing = Self.load(RingEvent.self, defaults, Key.ring)
        checkInDoneFor = defaults.string(forKey: Key.checkInDone)
        briefingCache = Self.load(CachedBriefing.self, defaults, Key.briefingCache)
        briefingPlayedFor = defaults.string(forKey: Key.briefingPlayed)
        evalLog = Self.load(IntelligenceEvalLog.self, defaults, Key.evalLog) ?? IntelligenceEvalLog()
        commute = Self.load([UUID: CommuteIntelligence].self, defaults, Key.commute) ?? [:]
        scheduledRings = Self.load([UUID: RingEvent].self, defaults, Key.scheduledRings) ?? [:]
        calendarEnabled = defaults.bool(forKey: Key.calendarEnabled)
    }

    func setScheduledRing(_ ring: RingEvent) {
        guard scheduledRings[ring.planID] != ring else { return }
        scheduledRings[ring.planID] = ring
        save(scheduledRings, Key.scheduledRings)
    }

    static func occurrenceKey(planID: UUID, normalWake: Date) -> String {
        "\(planID.uuidString)|\(Int(normalWake.timeIntervalSince1970))"
    }

    // MARK: Overrides (confirmed proposals)

    /// Applies a proposal the user confirmed (re-validated here). Returns false if invalid.
    @discardableResult
    func apply(_ action: ProposedAction, plans: [TrainPlan], now: Date, calendar: Calendar) -> Bool {
        guard case .success(let valid) = action.validate(plans: plans, now: now, calendar: calendar) else { return false }
        undoOverrides = overrides.apply(valid, calendar: calendar)
        save(overrides, Key.overrides)
        return true
    }

    var canUndo: Bool { undoOverrides != nil }

    func undo() {
        guard let previous = undoOverrides else { return }
        overrides = previous
        undoOverrides = nil
        save(overrides, Key.overrides)
    }

    func pruneOverrides(now: Date, calendar: Calendar) {
        let before = overrides
        overrides.prune(before: now, calendar: calendar)
        if overrides != before { save(overrides, Key.overrides) }
    }

    func setTravelMinutes(_ minutes: Int, for planID: UUID) {
        extras[planID, default: PlanExtras()].travelToEventMinutes = max(0, minutes)
        save(extras, Key.extras)
    }

    // MARK: Smart wake

    func smartPlan(for key: String) -> SmartWakePlan? { smartPlans[key] }

    func storeSmartPlan(_ plan: SmartWakePlan, for key: String) {
        smartPlans[key] = plan
        // Keep the last 30 mornings.
        if smartPlans.count > 30 {
            let oldest = smartPlans.sorted { $0.value.wakeAt < $1.value.wakeAt }.prefix(smartPlans.count - 30)
            for (k, _) in oldest { smartPlans[k] = nil }
        }
        save(smartPlans, Key.smartPlans)
    }

    func updateSleepHistory(nights: [[SleepStageSample]], lastNightHours: Double?) {
        var fresh = LightSleepProfile()
        var newOnsets: [Date] = []
        for night in nights {
            guard let onset = LightSleepProfile.onset(of: night) else { continue }
            fresh.add(night: night, onset: onset)
            newOnsets.append(onset)
        }
        profile = fresh
        onsets = newOnsets
        self.lastNightHours = lastNightHours
        save(profile, Key.profile)
        save(onsets, Key.onsets)
        defaults.set(lastNightHours, forKey: Key.lastNightHours)
    }

    func resetLearning() {
        bandit = .wakeDefault()
        profile = LightSleepProfile()
        onsets = []
        smartPlans = [:]
        moods = []
        commute = [:]
        save(bandit, Key.bandit)
        save(profile, Key.profile)
        save(onsets, Key.onsets)
        save(smartPlans, Key.smartPlans)
        save(moods, Key.moods)
        save(commute, Key.commute)
    }

    // MARK: Ring, check-in, reward

    func recordRing(_ event: RingEvent) {
        lastRing = event
        save(event, Key.ring)
    }

    /// Check-in is offered for 3 hours after a ring, once.
    func pendingCheckIn(now: Date) -> RingEvent? {
        guard let ring = lastRing, checkInDoneFor != ring.occurrenceKey,
              now >= ring.rangAt, now.timeIntervalSince(ring.rangAt) < 3 * 3600 else { return nil }
        return ring
    }

    /// One tap: logs the mood locally and, if smart wake chose this ring, updates the bandit
    /// with the reward (`WakeReward.score`).
    func checkIn(mood: Int?, snoozes: Int = 0, caughtTrain: Bool? = nil, now: Date) {
        guard let ring = lastRing else { return }
        checkInDoneFor = ring.occurrenceKey
        defaults.set(ring.occurrenceKey, forKey: Key.checkInDone)
        let plan = smartPlans[ring.occurrenceKey]
        if let mood {
            moods.append(MoodEntry(date: now, planID: ring.planID, mood: mood, arm: plan?.arm))
            if moods.count > 365 { moods.removeFirst(moods.count - 365) }
            save(moods, Key.moods)
        }
        let outcome = BanditOutcome(mood: mood, snoozes: snoozes,
                                    dismissedLateBy: max(0, Int(now.timeIntervalSince(ring.rangAt) / 60)),
                                    caughtTrain: caughtTrain)
        if let plan, let reward = WakeReward.score(outcome) {
            bandit.update(x: plan.features, reward: reward)
            save(bandit, Key.bandit)
        }
    }

    func skipCheckIn() {
        guard let ring = lastRing else { return }
        checkInDoneFor = ring.occurrenceKey
        defaults.set(ring.occurrenceKey, forKey: Key.checkInDone)
    }

    /// Mean mood per arm (field metric in AI.md 8.6).
    var meanMoodByArm: [WakeArm: Double] {
        var sums: [WakeArm: (Double, Int)] = [:]
        for entry in moods {
            let arm = entry.arm ?? .offset0
            let current = sums[arm] ?? (0, 0)
            sums[arm] = (current.0 + Double(entry.mood), current.1 + 1)
        }
        return sums.mapValues { $0.0 / Double($0.1) }
    }

    // MARK: Commute learning

    func recordCommute(_ observation: CommuteObservation, plan: TrainPlan) {
        var state = commute[plan.id] ?? CommuteIntelligence(statedPrepMinutes: plan.prepMinutes)
        state.record(observation)
        commute[plan.id] = state
        save(commute, Key.commute)
    }

    func prepSuggestion(for plan: TrainPlan) -> PrepSuggestion? {
        commute[plan.id]?.estimate.suggestion(currentPrepMinutes: plan.prepMinutes)
    }

    // MARK: Briefing

    func storeBriefing(_ briefing: CachedBriefing) {
        briefingCache = briefing
        save(briefing, Key.briefingCache)
    }

    func markBriefingPlayed(_ key: String) {
        briefingPlayedFor = key
        defaults.set(key, forKey: Key.briefingPlayed)
    }

    // MARK: Eval log

    func log(_ record: IntelligenceEvalRecord) {
        evalLog.append(record)
        save(evalLog, Key.evalLog)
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
