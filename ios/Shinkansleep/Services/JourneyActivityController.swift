//
//  JourneyActivityController.swift
//  Shinkansleep — Services
//
//  Starts, updates and ends the "journey mode" Live Activity (JourneyActivityAttributes).
//
//  - Night before: from the user's bedtime, or once the next alarm is within 10 hours, the
//    Lock Screen shows "Alarm 6:30, may shift to 6:50 if delays hold" (NightBefore.note).
//  - Morning: every refresh pushes a new JourneyTimeline snapshot (phase, departure, delay,
//    progress, next milestone).
//  - Ends after departure + ride, or right away when the plan is disabled / the feature is off.
//
//  Limits (ActivityKit):
//  - A Live Activity can only be *started* while the app is in the foreground (or by a
//    push-to-start token). Updates and ends work from background refresh and silent pushes.
//  - The system ends an activity after 8 hours; an activity started more than 8 hours before
//    arrival may be ended early. The next foreground (e.g. tapping "Open app" on the alarm)
//    starts a fresh one.
//
//  Push updates: set `onPushToken` to receive each activity's APNs push token (hex). Sending
//  it to the backend (and the backend sending `liveactivity` pushes with a ContentState JSON)
//  is not implemented yet; with no hook set, activities are requested without push.
//
//  All ActivityKit calls live in the nonisolated `JourneyActivityBridge`, with Sendable inputs.
//
//  Wave 1 (decide), self-replanning: `JourneyOddsMonitor` (below) recomputes the journey's
//  on-time odds on every refresh (foreground, BGAppRefresh, silent push all go through
//  `RefreshCoordinator.refresh`), feeds the decision card on Home and the odds fields of the
//  Live Activity, and posts one local notification per 10-point band change
//  (`OddsBandNotifier`: rate-limited, quiet before the normal wake unless the alarm is about
//  to ring). It never moves an alarm; "leave earlier" is a proposal the user confirms.
//

import ActivityKit
import Foundation

/// Everything needed to show one journey.
struct JourneyActivityInput: Sendable, Equatable {
    var plan: TrainPlan
    var decision: WakeDecision
    var status: LineStatus?
    var liveryID: String
    var walkMinutes: Int
    var rideMinutes: Int
    var bedtime: DateComponents?
    /// Display-only "if delays hold" forecast for the night-before sentence.
    var forecast: WakeDecision
}

@MainActor
final class JourneyActivityController {
    /// Receives (plan id, hex push token) for each activity. See the file header.
    var onPushToken: (@MainActor @Sendable (UUID, String) -> Void)?

    var calendar: Calendar = .current

    /// The plan id and normal wake time of the running journey, if any.
    func activeJourney() -> (planID: UUID, normalWakeAt: Date)? {
        JourneyActivityBridge.running().first
    }

    /// Brings the Live Activity in line with `input` (nil = end everything).
    /// `canStart` is false in background contexts, where ActivityKit cannot start activities.
    func sync(_ input: JourneyActivityInput?, now: Date, canStart: Bool) async {
        guard let input else {
            await JourneyActivityBridge.endAll(except: nil)
            return
        }
        let snapshot = JourneyTimeline.compute(plan: input.plan, decision: input.decision, now: now,
                                               calendar: calendar, walkMinutes: input.walkMinutes,
                                               rideMinutes: input.rideMinutes)
        let end = NightBefore.journeyEnd(plan: input.plan, decision: input.decision,
                                         rideMinutes: input.rideMinutes, calendar: calendar)
        let odds = JourneyOddsMonitor.shared.liveOdds(for: input.plan.id,
                                                      onDayOf: WakePlanner.normalWake(for: input.decision),
                                                      now: now, calendar: calendar)
        var state = Self.contentState(input: input, snapshot: snapshot, now: now, calendar: calendar, odds: odds)
        // Wave 2 (networkui): "N stations away" from live positions (information only; fails soft to nil).
        state.stationsAway = await PositionsClient.shared.stationsAway(for: input.plan, phase: snapshot.phase, now: now)

        if now >= end {
            await JourneyActivityBridge.endAll(except: nil, final: state)
            return
        }
        let visible = snapshot.phase >= .gettingReady
            || NightBefore.shouldShow(now: now, nextAlarm: input.decision.wakeAt,
                                      bedtime: input.bedtime, calendar: calendar)
        let attributes = JourneyActivityAttributes(planID: input.plan.id, planLabel: input.plan.label,
                                                   line: input.plan.line,
                                                   departureStation: input.plan.departureStation,
                                                   liveryID: input.liveryID)
        let stale = snapshot.nextMilestone?.at ?? end
        let relevance: Double = snapshot.phase >= .gettingReady ? 100 : 50

        await JourneyActivityBridge.endAll(except: input.plan.id)
        let tokenHandler: (@MainActor @Sendable (UUID, String) -> Void)? = onPushToken
        await JourneyActivityBridge.upsert(attributes: attributes, state: state, staleDate: stale,
                                           relevance: relevance, dismissAt: end,
                                           start: visible && canStart, wantsPush: tokenHandler != nil,
                                           onToken: tokenHandler)
    }

    // MARK: Content

    static func contentState(input: JourneyActivityInput, snapshot: JourneySnapshot, now: Date,
                             calendar: Calendar, odds: JourneyLiveOdds? = nil) -> JourneyActivityAttributes.ContentState {
        let delay = WakePlanner.assumedDelayMinutes(for: input.decision)
        let kind = input.status?.kind ?? .unknown
        let isNight = snapshot.phase < .gettingReady
        let nightNote = isNight
            ? NightBefore.note(plan: input.plan, current: input.decision, forecast: input.forecast, calendar: calendar)
            : nil
        let nextText: String
        if let next = snapshot.nextMilestone {
            nextText = "\(AppLanguage.localized(next.title)) \(SmartWakeWindow.clock(next.at, calendar))"
        } else {
            nextText = String(localized: "Arrived")
        }
        let platformHint: String?
        switch snapshot.phase {
        case .walkingToStation, .gettingReady:
            let platform = snapshot.milestones.first { $0.phase == .onPlatform }?.at
            platformHint = platform.map { String(localized: "Be on the platform by \(SmartWakeWindow.clock($0, calendar))") }
        case .onPlatform:
            platformHint = kind == .delayed && delay > 0 ? String(localized: "Running about \(delay) min late") : String(localized: "Your train leaves soon")
        default:
            platformHint = input.status?.message
        }
        return JourneyActivityAttributes.ContentState(
            phase: snapshot.phase,
            wakeAt: input.decision.wakeAt,
            normalWakeAt: WakePlanner.normalWake(for: input.decision),
            expectedDeparture: snapshot.expectedDeparture,
            expectedArrival: snapshot.expectedArrival,
            delayMinutes: delay,
            statusKind: kind,
            progress: snapshot.progress,
            nextMilestoneText: nextText,
            nextMilestoneAt: snapshot.nextMilestone?.at,
            nightNote: nightNote,
            platformHint: platformHint,
            updatedAt: now,
            pOnTime: odds?.pOnTime,
            weakestLegLine: odds?.weakestLegLine,
            suggestion: odds?.suggestion
        )
    }
}

// MARK: - ActivityKit bridge

/// The only place that touches `Activity`. Nonisolated, Sendable inputs only.
enum JourneyActivityBridge {
    typealias State = JourneyActivityAttributes.ContentState

    nonisolated static var isEnabledBySystem: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    /// (plan id, normal wake) of every activity still on screen.
    nonisolated static func running() -> [(planID: UUID, normalWakeAt: Date)] {
        Activity<JourneyActivityAttributes>.activities
            .filter { $0.activityState == .active || $0.activityState == .stale }
            .map { (planID: $0.attributes.planID, normalWakeAt: $0.content.state.normalWakeAt) }
    }

    /// Ends every journey activity except the one for `planID`.
    nonisolated static func endAll(except planID: UUID?, final: State? = nil) async {
        for activity in Activity<JourneyActivityAttributes>.activities where activity.attributes.planID != planID {
            let content = final.map { ActivityContent(state: $0, staleDate: nil) }
            await activity.end(content, dismissalPolicy: final == nil ? .immediate : .default)
        }
    }

    /// Updates the plan's activity, or starts one when `start` is true and none is running.
    nonisolated static func upsert(attributes: JourneyActivityAttributes, state: State, staleDate: Date,
                                   relevance: Double, dismissAt: Date, start: Bool, wantsPush: Bool,
                                   onToken: (@MainActor @Sendable (UUID, String) -> Void)?) async {
        let content = ActivityContent(state: state, staleDate: staleDate, relevanceScore: relevance)
        let existing = Activity<JourneyActivityAttributes>.activities.filter {
            $0.attributes.planID == attributes.planID
                && ($0.activityState == .active || $0.activityState == .stale)
        }
        if let activity = existing.first {
            await activity.update(content)
            return
        }
        guard start, isEnabledBySystem else { return }
        do {
            let activity = try Activity.request(attributes: attributes, content: content,
                                                pushType: wantsPush ? .token : nil)
            if wantsPush, let onToken {
                let planID = attributes.planID
                Task {
                    for await data in activity.pushTokenUpdates {
                        let hex = data.map { String(format: "%02x", $0) }.joined()
                        await onToken(planID, hex)
                    }
                }
            }
        } catch {
            // Not allowed now (background, user turned Live Activities off, too many): try next time.
        }
    }
}

// MARK: - Journey odds (Wave 1 decide, docs/WAVE1.md §5 B + C)

/// The odds fields of the Live Activity for one journey.
struct JourneyLiveOdds: Sendable, Equatable {
    var pOnTime: Double
    var weakestLegLine: String?
    var suggestion: String?
}

/// Recomputes each enabled plan's journey odds on every refresh and keeps them for the
/// decision card (Home) and the Journey Live Activity. Display and proposals only: it never
/// schedules, moves or cancels an alarm.
///
/// Integration seam: set `provider` to a `TripOdds`-backed `JourneyOddsProviding` and
/// `distributions` to the `DistributionStore` snapshot; the defaults use the plan's first leg
/// and live status only (`SingleLegOddsProvider`).
@MainActor
@Observable
final class JourneyOddsMonitor {
    static let shared = JourneyOddsMonitor()

    /// One plan's next (or running) journey.
    struct Report: Equatable {
        var plan: TrainPlan
        /// The plan's normal wake time for this journey.
        var occurrence: Date
        /// The pending alarm for this occurrence; nil once it has rung.
        var alarmAt: Date?
        /// Legs and deadline, with a confirmed "leave earlier" already applied.
        var journey: OddsJourney
        var odds: JourneyOdds
        /// How much earlier the user can still leave, and whether that is an alarm change.
        var room: EarlierRoom
        /// Minutes earlier the user already chose to leave (0 = none).
        var leftEarlierMinutes: Int
        /// After this the journey is over and the report is dropped.
        var end: Date
        var computedAt: Date

        var needsAttention: Bool { DecisionAdvisor.needsAttention(odds, legs: journey.legs) }
        /// The decision card shows only for journeys with a connection or an arrive-by time
        /// that are not all clear (odds < 90 % or a live delay on any leg).
        var showsCard: Bool { journey.hasConnectionsOrDeadline && needsAttention }
    }

    /// A "leave earlier" the user confirmed, so the odds assume the earlier train.
    struct EarlierChoice: Codable, Sendable, Equatable {
        var minutes: Int
        /// Last leg moved earlier (`DecisionOption.shiftedThroughLeg`).
        var through: Int
        var occurrence: Date
    }

    private(set) var reports: [UUID: Report] = [:]
    /// 0...1, Settings ("lateness weight", default 0.7).
    private(set) var latenessWeight: Double

    @ObservationIgnored var provider: any JourneyOddsProviding = SingleLegOddsProvider()
    /// Forecast distributions per line (empty until the integrator wires `DistributionStore`).
    @ObservationIgnored var distributions: @MainActor () -> [ShinkansenLine: DelayDistribution] = { [:] }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var bandStates: [String: OddsBandState]
    @ObservationIgnored private var earlierChoices: [String: EarlierChoice]

    private static let bandsKey = "decide.oddsBands.v1"
    private static let choicesKey = "decide.leaveEarlier.v1"
    /// A journey stays current this long after its last arrival (or deadline).
    private static let afterArrival: TimeInterval = 30 * 60

    nonisolated static var japanese: Bool { Locale.current.identifier.hasPrefix("ja") }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        latenessWeight = DecisionAdvisor.storedLatenessWeight(defaults)
        bandStates = Self.load([String: OddsBandState].self, defaults, Self.bandsKey) ?? [:]
        earlierChoices = Self.load([String: EarlierChoice].self, defaults, Self.choicesKey) ?? [:]
    }

    // MARK: Settings

    func setLatenessWeight(_ weight: Double) {
        let clamped = DecisionAdvisor.clampWeight(weight)
        guard clamped != latenessWeight else { return }
        latenessWeight = clamped
        defaults.set(clamped, forKey: DecisionAdvisor.latenessWeightKey)
    }

    // MARK: Refresh (called by RefreshCoordinator after every pass)

    func update(plans: [TrainPlan], decisions: [UUID: WakeDecision], alarms: AlarmService,
                statuses: [ShinkansenLine: LineStatus], rideMinutes: Int, now: Date, calendar: Calendar) async {
        let forecasts = distributions()
        let running = JourneyActivityBridge.running()
        var fresh: [UUID: Report] = [:]
        var toNotify: [Report] = []

        for plan in plans {
            for occurrence in candidateOccurrences(for: plan, decisions: decisions, alarms: alarms,
                                                   running: running, now: now, calendar: calendar) {
                guard let report = makeReport(plan: plan, occurrence: occurrence, alarms: alarms, statuses: statuses,
                                              forecasts: forecasts, rideMinutes: rideMinutes, now: now,
                                              calendar: calendar)
                else { continue }
                fresh[plan.id] = report
                if report.journey.hasConnectionsOrDeadline { toNotify.append(report) }
                break
            }
        }
        reports = fresh
        pruneChoices(now: now)

        let japanese = Self.japanese
        for report in toNotify {
            await notifyIfBandChanged(report, now: now, calendar: calendar, japanese: japanese)
        }
    }

    /// The running journey first (until it ends), then the next alarm's morning.
    private func candidateOccurrences(for plan: TrainPlan, decisions: [UUID: WakeDecision], alarms: AlarmService,
                                      running: [(planID: UUID, normalWakeAt: Date)], now: Date,
                                      calendar: Calendar) -> [Date] {
        var result: [Date] = []
        func add(_ date: Date?) {
            guard let date else { return }
            // An edited plan (other wake time) starts over.
            guard WakePlanner.wakeDate(for: plan, onDayOf: date, calendar: calendar) == date else { return }
            if !result.contains(where: { abs($0.timeIntervalSince(date)) < 60 }) { result.append(date) }
        }
        if let previous = reports[plan.id], now < previous.end { add(previous.occurrence) }
        for journey in running where journey.planID == plan.id { add(journey.normalWakeAt) }
        add(alarms.record(for: plan.id)?.normalWakeAt)
        if let decision = decisions[plan.id] { add(WakePlanner.normalWake(for: decision)) }
        return result
    }

    private func makeReport(plan: TrainPlan, occurrence: Date, alarms: AlarmService,
                            statuses: [ShinkansenLine: LineStatus], forecasts: [ShinkansenLine: DelayDistribution],
                            rideMinutes: Int, now: Date, calendar: Calendar) -> Report? {
        guard var journey = provider.journey(for: plan, occurrence: occurrence, statuses: statuses,
                                             distributions: forecasts, defaultRideMinutes: rideMinutes,
                                             now: now, calendar: calendar),
              !journey.legs.isEmpty
        else { return nil }

        var alarmAt: Date?
        if let record = alarms.record(for: plan.id), record.fireDate > now,
           abs(record.normalWakeAt.timeIntervalSince(occurrence)) < 60 {
            alarmAt = record.fireDate
        }

        var leftEarlier = 0
        let key = Self.key(plan.id, occurrence)
        if let choice = earlierChoices[key], Self.choiceApplies(choice, alarmAt: alarmAt, occurrence: occurrence) {
            let through = min(max(0, choice.through), journey.legs.count - 1)
            journey.legs = DecisionAdvisor.shifted(journey.legs, range: 0...through, minutes: -choice.minutes)
            leftEarlier = choice.minutes
        }

        let lastArrival = journey.lastArrival ?? occurrence
        let end = max(lastArrival, journey.deadline ?? lastArrival).addingTimeInterval(Self.afterArrival)
        guard now < end else { return nil }

        let odds = ConnectionOdds.compute(legs: journey.legs, deadline: journey.deadline)
        let room = DecisionAdvisor.earlierRoom(now: now, alarmAt: alarmAt, normalWake: occurrence,
                                               firstDeparture: journey.firstDeparture)
        return Report(plan: plan, occurrence: occurrence, alarmAt: alarmAt, journey: journey, odds: odds,
                      room: room, leftEarlierMinutes: leftEarlier, end: end, computedAt: now)
    }

    /// Still true while the earlier alarm is in place, or once it has rung (we assume the user
    /// followed it). If the alarm is back at or after its old time, the choice is ignored.
    private static func choiceApplies(_ choice: EarlierChoice, alarmAt: Date?, occurrence: Date) -> Bool {
        guard let alarmAt else { return true }
        return alarmAt <= occurrence.addingTimeInterval(TimeInterval(-choice.minutes * 60) + 60)
    }

    // MARK: Reading

    /// Ranked options for a report with the current lateness weight.
    func options(for report: Report, calendar: Calendar, japanese: Bool = JourneyOddsMonitor.japanese) -> [DecisionOption] {
        DecisionAdvisor.options(legs: report.journey.legs, deadline: report.journey.deadline,
                                latenessWeight: latenessWeight, maxEarlierMinutes: report.room.minutes,
                                calendar: calendar, japanese: japanese)
    }

    /// The journey the decision card is about: the soonest one that is not all clear.
    func cardReport(now: Date) -> Report? {
        reports.values
            .filter { $0.showsCard && now < $0.end }
            .min { $0.occurrence < $1.occurrence }
    }

    /// Odds for the Live Activity of `planID` on the day of `normalWake`; nil when the journey
    /// has neither a connection nor an arrive-by time (a single leg is always "100 %").
    func liveOdds(for planID: UUID, onDayOf normalWake: Date, now: Date, calendar: Calendar) -> JourneyLiveOdds? {
        guard let report = reports[planID], now < report.end, report.journey.hasConnectionsOrDeadline,
              calendar.isDate(report.occurrence, inSameDayAs: normalWake)
        else { return nil }
        let japanese = Self.japanese
        let top = options(for: report, calendar: calendar, japanese: japanese).first
        let weakest = DecisionAdvisor.weakestLegLine(odds: report.odds, legs: report.journey.legs)
        return JourneyLiveOdds(pOnTime: report.odds.pOnTime,
                               weakestLegLine: weakest.map { japanese ? $0.japaneseName : $0.englishName },
                               suggestion: DecisionAdvisor.suggestion(for: top, japanese: japanese))
    }

    // MARK: Leave earlier

    /// Remember a confirmed "leave earlier" so the odds assume the earlier train from now on.
    func recordLeaveEarlier(planID: UUID, occurrence: Date, minutes: Int, through: Int) {
        earlierChoices[Self.key(planID, occurrence)] = EarlierChoice(minutes: max(0, minutes), through: max(0, through),
                                                                     occurrence: occurrence)
        save(earlierChoices, Self.choicesKey)
    }

    func clearLeaveEarlier(planID: UUID, occurrence: Date) {
        guard earlierChoices.removeValue(forKey: Self.key(planID, occurrence)) != nil else { return }
        save(earlierChoices, Self.choicesKey)
    }

    private func pruneChoices(now: Date) {
        let before = earlierChoices.count
        earlierChoices = earlierChoices.filter { now.timeIntervalSince($0.value.occurrence) < 24 * 60 * 60 }
        if earlierChoices.count != before { save(earlierChoices, Self.choicesKey) }
    }

    // MARK: Notifications (C)

    private func notifyIfBandChanged(_ report: Report, now: Date, calendar: Calendar, japanese: Bool) async {
        let id = report.plan.id.uuidString
        let verdict = OddsBandNotifier.evaluate(pOnTime: report.odds.pOnTime, state: bandStates[id],
                                                occurrence: report.occurrence, alarmAt: report.alarmAt, now: now)
        guard verdict.notify else { return }
        bandStates[id] = verdict.state
        save(bandStates, Self.bandsKey)

        let ranked = options(for: report, calendar: calendar, japanese: japanese)
        let percent = DecisionWhy.percent(report.odds.pOnTime)
        let worse = verdict.band < verdict.previousBand
        let title: String
        if japanese {
            title = worse ? "間に合う確率が\(percent)%に低下" : "間に合う確率が\(percent)%に回復"
        } else {
            title = worse ? "Your odds dropped to \(percent)%" : "Your odds are back up to \(percent)%"
        }
        var body = ranked.first(where: \.isStay)?.why ?? ""
        if let suggestion = DecisionAdvisor.suggestion(for: ranked.first, japanese: japanese) {
            body += japanese ? " おすすめ: \(suggestion)" : " Best bet: \(suggestion)."
        }
        // Worse odds are worth breaking through Sleep Focus once awake; better odds can wait.
        await NotificationService.post(title: title, body: body, identifier: "odds-\(id)", essential: worse)
    }

    // MARK: Storage

    private static func key(_ planID: UUID, _ occurrence: Date) -> String {
        "\(planID.uuidString)|\(Int(occurrence.timeIntervalSince1970))"
    }

    private static func load<T: Decodable>(_ type: T.Type, _ defaults: UserDefaults, _ key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }
}
