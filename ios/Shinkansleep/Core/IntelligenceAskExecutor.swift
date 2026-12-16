//
//  IntelligenceAskExecutor.swift
//  Shinkansleep — Core
//
//  Deterministic execution of an `AskIntent` (docs/AI.md 5.1): resolves the plan and day the
//  question is about, runs the feasibility math, builds a validated `ProposedAction` for
//  mutations and renders the answer from facts. The model never computes an answer here; it
//  only picks the intent (stage 2) or phrases tool results (agent), both checked elsewhere.
//  Pure Foundation: compiled and tested on Linux.
//

import Foundation

/// Everything an Ask answer may use, captured once per question (Sendable, so tools can read
/// it off the main actor).
struct AskSnapshot: Sendable {
    var now: Date
    var calendar: Calendar
    var locale: Locale
    var plans: [TrainPlan]
    /// Latest decisions from `RefreshCoordinator` (may be missing for a plan).
    var decisions: [UUID: WakeDecision]
    var statuses: [ShinkansenLine: LineStatus]
    /// Forecast for the primary plan's line, when the backend has one.
    var prediction: DelayPrediction?
    /// First calendar event of the next wake day (read-only, only with permission).
    var firstEvent: AskEvent?
    var extras: [UUID: PlanExtras]
    var overrides: PlanOverrides

    var japanese: Bool { locale.identifier.hasPrefix("ja") }

    /// Enabled plans by next (non-skipped) occurrence.
    var upcoming: [(plan: TrainPlan, occurrence: Date)] {
        var result: [(plan: TrainPlan, occurrence: Date)] = []
        for plan in plans where plan.isEnabled {
            if let next = overrides.nextOccurrence(of: plan, after: now, calendar: calendar) {
                result.append((plan: plan, occurrence: next))
            }
        }
        return result.sorted { $0.occurrence < $1.occurrence }
    }

    /// The plan whose alarm rings next.
    var primary: (plan: TrainPlan, occurrence: Date)? { upcoming.first }

    /// The decision for `plan` on the day of `occurrence`: the coordinator's when it is for the
    /// same day, else recomputed with the cached status.
    func decision(for plan: TrainPlan, occurrence: Date) -> WakeDecision {
        let normal = WakePlanner.wakeDate(for: plan, onDayOf: occurrence, calendar: calendar)
        if let stored = decisions[plan.id],
           calendar.isDate(stored.wakeAt.addingTimeInterval(-TimeInterval(stored.extraSleepMinutes * 60)),
                           inSameDayAs: normal) {
            return stored
        }
        return WakePlanner.decide(plan: plan, status: statuses[plan.line], on: normal, now: now, calendar: calendar)
    }

    /// The first plan that rings on `day` (`nextAlarm` = the next alarm), with its normal wake.
    func target(for day: AskDay) -> (plan: TrainPlan, occurrence: Date)? {
        switch day {
        case .nextAlarm:
            return primary
        case .today, .tomorrow:
            let offset = day == .today ? 0 : 1
            guard let date = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) else { return nil }
            let weekday = calendar.component(.weekday, from: date)
            var best: (plan: TrainPlan, occurrence: Date)?
            for plan in plans where plan.isEnabled && (plan.weekdays.isEmpty || plan.weekdays.contains(weekday)) {
                let wake = WakePlanner.wakeDate(for: plan, onDayOf: date, calendar: calendar)
                guard day == .tomorrow || wake > now else { continue }
                if best == nil || wake < best!.occurrence { best = (plan: plan, occurrence: wake) }
            }
            return best
        }
    }
}

struct AskEvent: Codable, Sendable, Equatable {
    var title: String
    var start: Date
}

/// The result of one question.
struct AskOutcome: Sendable, Equatable {
    enum Source: String, Sendable, Equatable { case rules, modelRouter, agent, fallback }

    var text: String
    var intent: AskIntent
    /// Set for mutations: shown with Confirm / Cancel. Already validated against the snapshot.
    var proposal: ProposedAction?
    /// True when `canIMakeIt` needs the travel time from boarding to the event.
    var needsTravelMinutes: Bool = false
    var source: Source = .rules
    /// Why a model path fell back (eval log).
    var failure: String?
}

enum AskExecutor {
    static func execute(_ intent: AskIntent, snapshot s: AskSnapshot) -> AskOutcome {
        let ja = s.japanese
        switch intent {
        case .canIMakeIt(let eventTime):
            guard let target = s.primary else {
                return AskOutcome(text: AskAnswerTemplate.noPlan(ja: ja), intent: intent)
            }
            let (plan, occurrence) = target
            let decision = s.decision(for: plan, occurrence: occurrence)
            // Event start: the time the user said (on the wake day), else the first calendar event.
            var eventStart: Date?
            var spoken = eventTime
            if let parts = eventTime, let hour = parts.hour {
                eventStart = ProposedAction.wakeDate(hour: hour, minute: parts.minute ?? 0, plan: plan,
                                                     day: s.calendar.startOfDay(for: occurrence), calendar: s.calendar)
            } else if let event = s.firstEvent, s.calendar.isDate(event.start, inSameDayAs: occurrence) {
                eventStart = event.start
                spoken = s.calendar.dateComponents([.hour, .minute], from: event.start)
            }
            let resolved = AskIntent.canIMakeIt(eventTime: spoken)
            guard let eventStart else {
                return AskOutcome(text: render(resolved, nil, decision, plan, s), intent: resolved)
            }
            guard let travel = s.extras[plan.id]?.travelToEventMinutes else {
                return AskOutcome(text: render(resolved, nil, decision, plan, s), intent: resolved, needsTravelMinutes: true)
            }
            let verdict = CommuteFeasibility.evaluate(plan: plan, decision: decision, status: s.statuses[plan.line],
                                                      prediction: s.prediction, eventStart: eventStart,
                                                      minutesFromDepartureToEvent: travel, now: s.now,
                                                      calendar: s.calendar, locale: s.locale)
            return AskOutcome(text: render(resolved, verdict, decision, plan, s), intent: resolved)

        case .skipNext(let day):
            guard let target = s.target(for: day) else {
                return AskOutcome(text: s.plans.isEmpty ? AskAnswerTemplate.noPlan(ja: ja) : noAlarm(ja: ja), intent: intent)
            }
            let (plan, occurrence) = target
            let action = ProposedAction.skip(planID: plan.id, date: occurrence)
            switch action.validate(plans: s.plans, now: s.now, calendar: s.calendar) {
            case .success(let valid):
                let text = render(intent, nil, nil, plan, s) + " " + occurrenceLine(plan: plan, occurrence: occurrence, s)
                return AskOutcome(text: text, intent: intent, proposal: valid)
            case .failure(let error):
                return AskOutcome(text: message(for: error, plan: plan, occurrence: occurrence, s), intent: intent)
            }

        case .setWake(let day, let hour, let minute):
            guard let target = s.target(for: day) else {
                return AskOutcome(text: s.plans.isEmpty ? AskAnswerTemplate.noPlan(ja: ja) : noAlarm(ja: ja), intent: intent)
            }
            let (plan, occurrence) = target
            let action = ProposedAction.setOneOffWake(planID: plan.id, date: occurrence, hour: hour, minute: minute)
            switch action.validate(plans: s.plans, now: s.now, calendar: s.calendar) {
            case .success(let valid):
                return AskOutcome(text: render(intent, nil, nil, plan, s), intent: intent, proposal: valid)
            case .failure(let error):
                return AskOutcome(text: message(for: error, plan: plan, occurrence: occurrence, s), intent: intent)
            }

        case .whyAlarmMoved:
            guard let target = s.primary else {
                return AskOutcome(text: AskAnswerTemplate.noPlan(ja: ja), intent: intent)
            }
            let (plan, occurrence) = target
            return AskOutcome(text: render(intent, nil, s.decision(for: plan, occurrence: occurrence), plan, s), intent: intent)

        case .lineStatus(let line):
            let plan = s.primary?.plan
            let status = (line ?? plan?.line).flatMap { s.statuses[$0] }
            return AskOutcome(text: AskAnswerTemplate.render(intent: intent, verdict: nil, decision: nil, status: status,
                                                             plan: plan, locale: s.locale, calendar: s.calendar),
                              intent: intent)

        case .delayChance(let line):
            let plan = s.primary?.plan
            let prediction = (line == nil || line == plan?.line) ? s.prediction : nil
            return AskOutcome(text: AskAnswerTemplate.render(intent: intent, verdict: nil, decision: nil, status: nil,
                                                             plan: plan, prediction: prediction, locale: s.locale,
                                                             calendar: s.calendar),
                              intent: intent)

        case .openQuestion, .unsupported:
            return AskOutcome(text: AskAnswerTemplate.help(ja: ja), intent: intent, source: .fallback)
        }
    }

    private static func render(_ intent: AskIntent, _ verdict: FeasibilityVerdict?, _ decision: WakeDecision?,
                               _ plan: TrainPlan?, _ s: AskSnapshot) -> String {
        AskAnswerTemplate.render(intent: intent, verdict: verdict, decision: decision,
                                 status: plan.flatMap { s.statuses[$0.line] }, plan: plan, prediction: s.prediction,
                                 locale: s.locale, calendar: s.calendar)
    }

    private static func noAlarm(ja: Bool) -> String {
        ja ? "その日に鳴るアラームはありません。" : "No alarm rings that day."
    }

    private static func fill(_ template: String, _ facts: FactSheet, _ s: AskSnapshot) -> String {
        switch SlotRenderer.render(template, facts: facts, locale: s.locale) {
        case .success(let text): return text
        case .failure: return AskAnswerTemplate.help(ja: s.japanese)
        }
    }

    /// "(Normally 6:00.)" so the user sees which alarm the proposal is about.
    private static func occurrenceLine(plan: TrainPlan, occurrence: Date, _ s: AskSnapshot) -> String {
        var facts = FactSheet(locale: s.japanese ? "ja" : "en")
        let parts = s.calendar.dateComponents([.hour, .minute], from: occurrence)
        facts[.normalWakeTime] = .clock(hour: parts.hour ?? 0, minute: parts.minute ?? 0)
        facts[.trainName] = .text(BriefingFactsBuilder.trainName(for: plan.line, japanese: s.japanese))
        return fill(s.japanese ? "（{trainName}の{normalWakeTime}のアラーム）" : "(Your {normalWakeTime} alarm for the {trainName}.)", facts, s)
    }

    /// Why a proposal cannot be made, with the safe limit when relevant.
    static func message(for error: AskActionError, plan: TrainPlan, occurrence: Date, _ s: AskSnapshot) -> String {
        let ja = s.japanese
        switch error {
        case .laterThanSafeWake:
            let safe = ProposedAction.latestSafeWake(plan: plan, day: s.calendar.startOfDay(for: occurrence), calendar: s.calendar)
            let parts = s.calendar.dateComponents([.hour, .minute], from: safe)
            var facts = FactSheet(locale: ja ? "ja" : "en")
            facts[.wakeTime] = .clock(hour: parts.hour ?? 0, minute: parts.minute ?? 0)
            return fill(ja ? "それでは列車に間に合いません。遅くとも{wakeTime}に起きる必要があります。"
                           : "That's too late to make your train. The latest safe wake is {wakeTime}.", facts, s)
        case .tooSoon:
            return ja ? "その時刻はもうすぐなので設定できません。" : "That time is too soon to set an alarm for."
        case .invalidTime:
            return ja ? "時刻がわかりませんでした。" : "I couldn't understand that time."
        case .notScheduledThatDay, .outOfRange:
            return noAlarm(ja: ja)
        case .planDisabled, .planNotFound:
            return AskAnswerTemplate.noPlan(ja: ja)
        }
    }
}
