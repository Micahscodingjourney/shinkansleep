//
//  ExperienceStore.swift
//  Shinkansleep — Services
//
//  The fun, personal layer on top of the alarm: what happened each morning (wake journal →
//  Sleep Bank, badges, streaks, liveries), the live extras on Home (night-before forecast,
//  disruption analysis, rider reports) and commute buddies.
//
//  Nothing here changes an alarm. It listens to RefreshCoordinator and AlarmService through
//  chained hooks (like IntelligenceCoordinator) and fails quietly: no network, no extras.
//

import Foundation
import Observation

@MainActor
@Observable
final class ExperienceStore {
    static let shared = ExperienceStore()

    // MARK: Wake journal and what it unlocks

    private(set) var journal = WakeJournal()
    private(set) var report = AchievementReport(awards: [], currentStreak: 0, longestStreak: 0, totalExtraSleepMinutes: 0)
    private(set) var bank = SleepBank()
    /// A badge earned since the user last looked; Home celebrates it once.
    private(set) var celebration: Badge?

    // MARK: Live extras

    /// Night-before forecast per plan (only for the next alarm's plan).
    private(set) var forecast: (planID: UUID, card: ForecastCard)?
    /// Disruption analysis per disrupted line.
    private(set) var disruptions: [ShinkansenLine: DisruptionCard] = [:]
    /// Fused rider-report beliefs per line.
    private(set) var crowdBeliefs: [ShinkansenLine: CrowdBelief] = [:]
    /// Last report result, shown under the buttons.
    private(set) var reportMessage: String?

    // MARK: Buddies

    private(set) var buddies: [BuddyLine] = []
    /// A buddy link just opened (Home shows a confirmation).
    var incomingBuddy: BuddyLine?
    /// The rider-report sheet to show (Home button or the Live Activity link).
    var reportRequest: ShinkansenLine?

    @ObservationIgnored private weak var services: AppServices?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var limiter = CrowdReportLimiter()
    @ObservationIgnored private var lastLiveFetch: Date?
    @ObservationIgnored var calendar: Calendar = .current

    private enum Key {
        static let seenBadges = "experience.seenBadges.v1"
        static let reporterID = "experience.reporterID"
        static let limiter = "experience.reportLimiter.v1"
        static let buddies = "experience.buddies.v1"
    }

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        journal = Self.loadJournal() ?? WakeJournal()
        if let data = defaults.data(forKey: Key.limiter),
           let stored = try? JSONDecoder().decode(CrowdReportLimiter.self, from: data) {
            limiter = stored
        }
        if let data = defaults.data(forKey: Key.buddies),
           let stored = try? JSONDecoder().decode([BuddyLine].self, from: data) {
            buddies = stored
        }
        recompute(celebrate: false)
    }

    // MARK: Wiring

    func attach(to services: AppServices) {
        guard self.services == nil else { return }
        self.services = services
        let previousRefresh = services.refresh.onRefreshFinished
        services.refresh.onRefreshFinished = { [weak self] in
            await previousRefresh?()
            self?.captureRings()
            await self?.refreshLiveData()
        }
        let previousFinished = services.alarms.onAlarmsFinished
        services.alarms.onAlarmsFinished = { [weak self] ids in
            previousFinished?(ids)
            self?.settle()
        }
        settle()
    }

    /// App came to the front: a ring may have happened while it was closed.
    func appBecameActive() {
        settle()
    }

    // MARK: Journal

    /// Records the ring each scheduled alarm will produce (after every refresh).
    private func captureRings() {
        guard let services else { return }
        let now = Date()
        var rings: [PendingRing] = []
        for plan in services.planStore.enabledPlans {
            guard let record = services.alarms.record(for: plan.id), record.fireDate > now else { continue }
            rings.append(PendingRing(plan: plan, normalWakeAt: record.normalWakeAt, fireDate: record.fireDate,
                                     decision: services.refresh.decisions[plan.id],
                                     status: services.statusCache.status(for: plan.line)))
        }
        let before = journal
        journal.expect(rings, now: now)
        if journal != before { journalChanged() }
    }

    func settle(now: Date = Date()) {
        let recorded = journal.settle(now: now)
        if !recorded.isEmpty { journalChanged() }
    }

    /// "I'm on the platform" (Home check-in card, Live Activity link).
    func reachedPlatform(now: Date = Date()) {
        if journal.markCaught(now: now) { journalChanged() }
    }

    func dismissCelebration() {
        celebration = nil
    }

    private func journalChanged() {
        saveJournal()
        recompute(celebrate: true)
    }

    private func recompute(celebrate: Bool) {
        report = journal.achievements(calendar: calendar)
        bank = journal.sleepBank(calendar: calendar)
        let earned = Set(report.badges.map(\.rawValue))
        guard let seenRaw = defaults.stringArray(forKey: Key.seenBadges) else {
            // First run: whatever is already earned is not news.
            defaults.set(Array(earned), forKey: Key.seenBadges)
            return
        }
        let fresh = report.awards.map(\.badge).filter { !seenRaw.contains($0.rawValue) }
        defaults.set(Array(earned.union(seenRaw)), forKey: Key.seenBadges)
        if celebrate, let newest = fresh.last { celebration = newest }
    }

    // MARK: Liveries

    /// The livery to draw: the user's pick if unlocked, else the classic one.
    func resolvedLivery(selectedID: String) -> TrainLivery {
        TrainLivery.resolve(selected: TrainLivery(rawValue: selectedID), badges: report.badges)
    }

    // MARK: Live data (all optional)

    /// Forecast for the next alarm (the evening before), disruption analysis for disrupted
    /// lines, crowd beliefs for watched lines. At most every 2 minutes.
    func refreshLiveData(force: Bool = false) async {
        guard let services, !ScreenshotMode.isActive else { return }
        let now = Date()
        if !force, let last = lastLiveFetch, now.timeIntervalSince(last) < 120 { return }
        lastLiveFetch = now
        let client = DelayAPIClient(baseURL: services.settings.backendURL)
        let japanese = Self.prefersJapanese
        let lines = watchedLines()

        // Disruptions: only for lines that are delayed or suspended right now.
        var newDisruptions: [ShinkansenLine: DisruptionCard] = [:]
        for line in lines {
            guard let status = services.statusCache.status(for: line),
                  status.kind == .delayed || status.kind == .suspended else { continue }
            if let wire = try? await client.disruption(line: line) {
                newDisruptions[line] = DisruptionCard.make(wire, japanese: japanese)
            }
        }
        disruptions = newDisruptions

        var beliefs: [ShinkansenLine: CrowdBelief] = [:]
        for line in lines {
            if let belief = try? await client.crowd(line: line) { beliefs[line] = belief }
        }
        crowdBeliefs = beliefs

        await refreshForecast(client: client, now: now, japanese: japanese)
    }

    /// The night-before card: from 18:00 the evening before until the alarm.
    private func refreshForecast(client: DelayAPIClient, now: Date, japanese: Bool) async {
        guard let services else { return }
        let next = services.planStore.enabledPlans
            .compactMap { plan -> (TrainPlan, ScheduledAlarm)? in
                guard let record = services.alarms.record(for: plan.id), record.fireDate > now else { return nil }
                return (plan, record)
            }
            .min { $0.1.fireDate < $1.1.fireDate }
        guard let next, next.1.fireDate.timeIntervalSince(now) <= 14 * 3600 else {
            forecast = nil
            return
        }
        let plan = next.0
        let record = next.1
        let departure = WakePlanner.departureDate(for: plan, wakeDate: record.normalWakeAt, calendar: calendar)
        if let wire = try? await client.forecast(line: plan.line, departure: departure),
           let card = ForecastCard.make(wire, japanese: japanese) {
            forecast = (plan.id, card)
        } else {
            forecast = nil
        }
    }

    /// Lines from plans plus buddy lines.
    func watchedLines() -> [ShinkansenLine] {
        guard let services else { return [] }
        let wanted = Set(services.planStore.plans.map(\.line) + buddies.map(\.line))
        return ShinkansenLine.allCases.filter { wanted.contains($0) }
    }

    static var prefersJapanese: Bool {
        Locale.preferredLanguages.first?.hasPrefix("ja") ?? false
    }

    // MARK: Crowd reports

    /// The anonymous per-install id (a random UUID; not tied to the device or the user).
    var reporterID: String {
        if let id = defaults.string(forKey: Key.reporterID) { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: Key.reporterID)
        return id
    }

    func canReport(line: ShinkansenLine, kind: CrowdReportKind, now: Date = Date()) -> Bool {
        limiter.canSend(line: line, kind: kind, now: now)
    }

    func sendReport(line: ShinkansenLine, kind: CrowdReportKind, station: String?) async {
        guard let services else { return }
        let now = Date()
        let japanese = Self.prefersJapanese
        let wait = limiter.waitTime(line: line, kind: kind, now: now)
        guard wait <= 0 else {
            reportMessage = Self.waitMessage(wait, japanese: japanese)
            return
        }
        limiter.record(line: line, kind: kind, at: now)
        saveLimiter()
        do {
            try await DelayAPIClient(baseURL: services.settings.backendURL)
                .report(line: line, kind: kind, station: station, deviceID: reporterID)
            reportMessage = japanese ? "ありがとうございます。報告を送りました。" : "Thanks! Your report helps other riders."
            Haptics.success()
            lastLiveFetch = nil
            if let belief = try? await DelayAPIClient(baseURL: services.settings.backendURL).crowd(line: line) {
                crowdBeliefs[line] = belief
            }
        } catch DelayAPIClient.ReportError.tooSoon(let retry) {
            reportMessage = Self.waitMessage(retry, japanese: japanese)
        } catch {
            reportMessage = japanese ? "報告を送れませんでした。" : "Couldn't send the report."
        }
    }

    private static func waitMessage(_ seconds: TimeInterval, japanese: Bool) -> String {
        let minutes = max(1, Int((seconds / 60).rounded(.up)))
        return japanese ? "あと\(minutes)分で、もう一度報告できます。" : "You can report again in \(minutes) min."
    }

    // MARK: Buddies

    /// Handles `shinkansleep://buddy?...`. Returns true if it was a buddy link.
    @discardableResult
    func open(_ url: URL) -> Bool {
        guard let buddy = BuddyLine.parse(url, now: Date()) else { return false }
        incomingBuddy = buddy
        return true
    }

    func addBuddy(_ buddy: BuddyLine) {
        buddies = BuddyLine.adding(buddy, to: buddies)
        incomingBuddy = nil
        saveBuddies()
        Task { await services?.refresh.refresh(trigger: .manual) }
    }

    func removeBuddy(_ buddy: BuddyLine) {
        buddies.removeAll { $0.id == buddy.id }
        saveBuddies()
    }

    // MARK: Persistence

    private static var journalURL: URL? {
        guard let base = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true) else { return nil }
        let folder = base.appending(path: "Shinkansleep", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "wake-journal.json")
    }

    private static func loadJournal() -> WakeJournal? {
        guard !ScreenshotMode.isActive, let url = journalURL, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(WakeJournal.self, from: data)
    }

    private func saveJournal() {
        guard !ScreenshotMode.isActive, let url = Self.journalURL else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(journal) {
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    private func saveLimiter() {
        if let data = try? JSONEncoder().encode(limiter) { defaults.set(data, forKey: Key.limiter) }
    }

    private func saveBuddies() {
        if let data = try? JSONEncoder().encode(buddies) { defaults.set(data, forKey: Key.buddies) }
    }
}
