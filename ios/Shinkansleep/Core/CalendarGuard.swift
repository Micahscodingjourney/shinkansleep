//
//  CalendarGuard.swift
//  Shinkansleep — Core
//
//  Extra context around the core wake decision: the user's first calendar event, an
//  advisory delay prediction, and a smart-wake choice. `WakePlanner.decide(..., context:)`
//  layers these on top of the unchanged `WakePlanner.decide(...)`; every layer can only
//  make the alarm *earlier* or keep it, except the opt-in predictive shift, which is
//  bounded by all of the product rules.
//

import Foundation

// MARK: - Inputs

/// The first commitment of the day (from the calendar, as plain values: no EventKit).
struct CalendarConstraint: Codable, Sendable, Equatable {
    /// Start of the first event at the destination.
    var firstEventStart: Date
    /// Scheduled ride from the departure station to the arrival station.
    var rideMinutes: Int
    /// From the arrival station to the event.
    var travelMinutesFromArrival: Int
    /// Wanted margin before the event.
    var bufferMinutes: Int
    /// e.g. "Design review". Used in the suggestion text.
    var title: String?

    init(firstEventStart: Date, rideMinutes: Int, travelMinutesFromArrival: Int,
         bufferMinutes: Int = 5, title: String? = nil) {
        self.firstEventStart = firstEventStart
        self.rideMinutes = rideMinutes
        self.travelMinutesFromArrival = travelMinutesFromArrival
        self.bufferMinutes = bufferMinutes
        self.title = title
    }
}

/// A model's forecast that the line will be delayed. Advisory only, unless the user opts in.
struct DelayPrediction: Codable, Sendable, Equatable {
    /// P(delay >= `thresholdMinutes`), 0...1.
    var probability: Double
    /// The delay size the probability refers to.
    var thresholdMinutes: Int
    /// How much the model trusts itself (calibration / data quality), 0...1.
    var confidence: Double
    /// Short human text from the model, e.g. "Heavy snow forecast in Niigata".
    var rationale: String?

    init(probability: Double, thresholdMinutes: Int, confidence: Double, rationale: String? = nil) {
        self.probability = probability
        self.thresholdMinutes = thresholdMinutes
        self.confidence = confidence
        self.rationale = rationale
    }
}

/// Everything beyond the line status that may influence the alarm.
struct WakeContext: Sendable, Equatable {
    var calendarConstraint: CalendarConstraint?
    var prediction: DelayPrediction?
    /// Opt-in: let a high-confidence prediction move the alarm before a delay is confirmed.
    var allowPredictiveShift: Bool
    /// A smart-wake choice (from `SmartWakeWindow`); may only ring earlier.
    var smartWake: SmartWakeChoice?

    init(calendarConstraint: CalendarConstraint? = nil, prediction: DelayPrediction? = nil,
         allowPredictiveShift: Bool = false, smartWake: SmartWakeChoice? = nil) {
        self.calendarConstraint = calendarConstraint
        self.prediction = prediction
        self.allowPredictiveShift = allowPredictiveShift
        self.smartWake = smartWake
    }

    /// No extra context: `decide(..., context: .empty)` matches the base decision.
    static let empty = WakeContext()
}

// MARK: - Calendar guard

/// Result of checking a decision against the first event.
struct CalendarGuardVerdict: Sendable, Equatable {
    /// True when the delayed train would make the user late for the event.
    var isAtRisk: Bool
    /// Minutes late (arrival at the event vs start − buffer), 0 when not at risk.
    var minutesLate: Int
    /// Extra sleep allowed after the guard (≤ the decision's extra sleep, multiple of 5).
    var allowedExtraSleepMinutes: Int
    /// One sentence for the user, when at risk.
    var suggestion: String?
}

enum CalendarGuard {
    /// Checks whether taking the (delayed) planned train gets the user to the event on time.
    ///
    /// Projected arrival at the event = scheduled departure + assumed delay + ride + travel.
    /// If that is after `firstEventStart − buffer`, the user is at risk: the shift is reduced
    /// by the minutes late (rounded down to 5; often to zero) so they wake with time to choose
    /// an earlier or alternative train, and a suggestion is produced. Events that start before
    /// the scheduled departure are not reachable by this train and are ignored.
    static func evaluate(constraint: CalendarConstraint, plan: TrainPlan, decision: WakeDecision,
                         calendar: Calendar) -> CalendarGuardVerdict {
        let extra = max(0, decision.extraSleepMinutes)
        let unchanged = CalendarGuardVerdict(isAtRisk: false, minutesLate: 0,
                                             allowedExtraSleepMinutes: extra, suggestion: nil)
        let scheduled = WakePlanner.scheduledDeparture(plan: plan, decision: decision, calendar: calendar)
        guard constraint.firstEventStart > scheduled else { return unchanged }

        let departure = WakePlanner.expectedDeparture(plan: plan, decision: decision, calendar: calendar)
        let arrival = departure.addingTimeInterval(TimeInterval(max(0, constraint.rideMinutes) * 60))
        let atEvent = arrival.addingTimeInterval(TimeInterval(max(0, constraint.travelMinutesFromArrival) * 60))
        let deadline = constraint.firstEventStart.addingTimeInterval(TimeInterval(-max(0, constraint.bufferMinutes) * 60))
        let lateSeconds = atEvent.timeIntervalSince(deadline)
        guard lateSeconds > 0 else { return unchanged }

        let minutesLate = Int((lateSeconds / 60).rounded(.up))
        let allowed = max(0, ((extra - minutesLate) / WakePlanner.stepMinutes) * WakePlanner.stepMinutes)
        let event = constraint.title.map { "“\($0)”" } ?? "your first event"
        let eventTime = SmartWakeWindow.clock(constraint.firstEventStart, calendar)
        let suggestion = "The delayed \(plan.line.trainName) gets you to \(event) at \(eventTime) about \(minutesLate) min late, so wake now and consider an earlier train."
        return CalendarGuardVerdict(isAtRisk: true, minutesLate: minutesLate,
                                    allowedExtraSleepMinutes: min(extra, allowed), suggestion: suggestion)
    }
}

// MARK: - Contextual decision

/// One change the context made to the base decision.
enum WakeAdjustment: Sendable, Equatable {
    /// Opt-in predictive shift of `minutes` based on `probability`.
    case predictiveShift(minutes: Int, probability: Double)
    /// The calendar guard reduced extra sleep.
    case calendarCapped(fromMinutes: Int, toMinutes: Int)
    /// Smart wake rang `minutes` earlier than the decided time.
    case smartWakeEarlier(minutes: Int)
}

/// The base decision plus what the context did to it.
struct ContextualWakeDecision: Sendable, Equatable {
    /// Exactly what `WakePlanner.decide(plan:status:on:now:calendar:)` returned.
    var base: WakeDecision
    /// The decision to schedule. `extraSleepMinutes` is the shift relative to the normal
    /// wake time (0 when smart wake rings before it).
    var decision: WakeDecision
    var adjustments: [WakeAdjustment]
    /// Calendar warning, when the event is at risk.
    var calendarSuggestion: String?
    /// Prediction text, e.g. "Delays look likely (80%) — we'll keep checking."
    var advisory: String?
    /// The one-sentence explanation of the final decision.
    var explanation: String
}

extension WakePlanner {
    /// Predictions must be at least this confident to move the alarm (when allowed).
    static let predictiveMinimumConfidence = 0.8
    /// …and at least this likely.
    static let predictiveMinimumProbability = 0.8
    /// Predictions are mentioned to the user from this probability.
    static let predictiveAdvisoryProbability = 0.5
    /// A predictive shift never exceeds this, whatever the plan's cap.
    static let predictiveMaxShiftMinutes = 15
    /// Smart wake may ring at most this much earlier than the decided time.
    static let smartWakeMaxEarlierMinutes = 45

    /// `decide(plan:status:on:now:calendar:)` plus context. The base decision is computed
    /// unchanged; then, in order:
    /// 1. Predictive shift — only if `allowPredictiveShift`, confidence and probability ≥ 0.8,
    ///    the base did not shift and its reason is `onTime`/`belowThreshold`/`noData`
    ///    (never on `suspended` or `stale`). It assumes a delay of `thresholdMinutes` and applies
    ///    every product rule: ≥ 10 min, cap, latest safe wake, 5-min rounding, plus a 15 min ceiling.
    /// 2. Calendar guard — may only reduce extra sleep; its suggestion is reported even when
    ///    there was no extra sleep to take away.
    /// 3. Smart wake — may only ring earlier (by at most 45 min), never later.
    static func decide(plan: TrainPlan, status: LineStatus?, on date: Date, now: Date,
                       calendar: Calendar, context: WakeContext) -> ContextualWakeDecision {
        let base = decide(plan: plan, status: status, on: date, now: now, calendar: calendar)
        let normalWake = wakeDate(for: plan, onDayOf: date, calendar: calendar)
        var decision = base
        var adjustments: [WakeAdjustment] = []
        var explanation = explain(base, plan: plan, calendar: calendar)

        // Advisory text.
        var advisory: String?
        if let p = context.prediction, p.probability >= predictiveAdvisoryProbability {
            let percent = Int((min(1, max(0, p.probability)) * 100).rounded())
            let why = p.rationale.map { " (\($0))" } ?? ""
            advisory = "A delay of \(p.thresholdMinutes)+ min looks likely (\(percent)%)\(why); your alarm only moves on a confirmed delay."
        }

        // 1. Predictive shift.
        let predictable: [WakeDecision.Reason] = [.onTime, .belowThreshold, .noData]
        if context.allowPredictiveShift, let p = context.prediction,
           p.confidence >= predictiveMinimumConfidence, p.probability >= predictiveMinimumProbability,
           base.extraSleepMinutes == 0,
           predictable.contains(base.reason),
           p.thresholdMinutes >= minimumDelayMinutes {
            let departure = departureDate(for: plan, wakeDate: normalWake, calendar: calendar)
            let latestSafe = departure.addingTimeInterval(TimeInterval((p.thresholdMinutes - max(0, plan.prepMinutes)) * 60))
            let safeMinutes = max(0, Int((latestSafe.timeIntervalSince(normalWake) / 60).rounded(.down)))
            let cap = min(max(plan.maxExtraSleepMinutes, TrainPlan.maxExtraSleepRange.lowerBound),
                          TrainPlan.maxExtraSleepRange.upperBound)
            let limit = min(p.thresholdMinutes, cap, safeMinutes, predictiveMaxShiftMinutes)
            let shift = (max(0, limit) / stepMinutes) * stepMinutes
            if shift > 0 {
                let percent = Int((p.probability * 100).rounded())
                decision = WakeDecision(wakeAt: normalWake.addingTimeInterval(TimeInterval(shift * 60)),
                                        extraSleepMinutes: shift, reason: base.reason)
                adjustments.append(.predictiveShift(minutes: shift, probability: p.probability))
                explanation = "A \(p.thresholdMinutes)+ min delay is \(percent)% likely, so you sleep \(shift) min more (you opted in to predictive shifts)."
            }
        }

        // 2. Calendar guard.
        var calendarSuggestion: String?
        if let constraint = context.calendarConstraint {
            let verdict = CalendarGuard.evaluate(constraint: constraint, plan: plan, decision: decision, calendar: calendar)
            if verdict.isAtRisk {
                calendarSuggestion = verdict.suggestion
                if verdict.allowedExtraSleepMinutes < decision.extraSleepMinutes {
                    let from = decision.extraSleepMinutes
                    let to = verdict.allowedExtraSleepMinutes
                    decision = WakeDecision(wakeAt: normalWake.addingTimeInterval(TimeInterval(to * 60)),
                                            extraSleepMinutes: to, reason: .capped)
                    adjustments.append(.calendarCapped(fromMinutes: from, toMinutes: to))
                    explanation = to == 0
                        ? "The delay would make you late for your first event, so the alarm stays at the normal time."
                        : "The delay would make you late for your first event, so extra sleep is limited to \(to) min."
                }
            }
        }

        // 3. Smart wake (earlier only).
        if let smart = context.smartWake, smart.kind != .planned, smart.wakeAt < decision.wakeAt {
            let earlier = Int((decision.wakeAt.timeIntervalSince(smart.wakeAt) / 60).rounded(.down))
            if earlier >= 1, earlier <= smartWakeMaxEarlierMinutes {
                let extra = max(0, Int((smart.wakeAt.timeIntervalSince(normalWake) / 60).rounded(.down)))
                decision = WakeDecision(wakeAt: smart.wakeAt,
                                        extraSleepMinutes: min(decision.extraSleepMinutes, extra),
                                        reason: decision.reason)
                adjustments.append(.smartWakeEarlier(minutes: earlier))
                explanation = smart.reason
            }
        }

        return ContextualWakeDecision(base: base, decision: decision, adjustments: adjustments,
                                      calendarSuggestion: calendarSuggestion, advisory: advisory,
                                      explanation: explanation)
    }

    /// One sentence explaining a base decision.
    static func explain(_ decision: WakeDecision, plan: TrainPlan, calendar: Calendar) -> String {
        let time = SmartWakeWindow.clock(decision.wakeAt, calendar)
        let train = plan.line.trainName
        switch decision.reason {
        case .onTime:
            return "Your \(train) is on time, so the alarm rings at \(time)."
        case .delayed(let minutes):
            return "Your \(train) is \(minutes) min late, so you sleep \(decision.extraSleepMinutes) min more until \(time)."
        case .capped:
            return decision.extraSleepMinutes > 0
                ? "Your \(train) is running late; extra sleep is limited to \(decision.extraSleepMinutes) min so you still make it, alarm at \(time)."
                : "Your \(train) is running late, but there is no room for extra sleep, so the alarm rings at \(time)."
        case .suspended:
            return "The \(plan.line.englishName) Shinkansen is suspended, so the alarm rings at the normal time (\(time)) for you to decide."
        case .noData:
            return "No reliable delay information, so the alarm rings at the normal time (\(time))."
        case .stale:
            return "Delay information is out of date, so the alarm rings at the normal time (\(time))."
        case .belowThreshold:
            return "Your \(train) is only slightly late, so the alarm rings at the normal time (\(time))."
        }
    }
}
