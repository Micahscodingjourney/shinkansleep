//
//  WakePlanner.swift
//  Shinkansleep — Core
//
//  Pure decision logic. No I/O, no clocks, no singletons: every input is a
//  parameter so the rules in docs/ARCHITECTURE.md are fully unit-testable.
//

import Foundation

enum WakePlanner {

    // MARK: Tunables (from the product rules)

    /// Status older than this (by `now - fetchedAt`) is stale → normal time.
    static let staleAfter: TimeInterval = 10 * 60
    /// Delays below this many minutes are ignored.
    static let minimumDelayMinutes = 10
    /// Extra sleep is rounded down to multiples of this.
    static let stepMinutes = 5
    /// Alarm moves smaller than this are not worth a reschedule.
    static let rescheduleThreshold: TimeInterval = 5 * 60
    /// When moving an alarm back earlier, never schedule it sooner than now + this.
    static let minimumLeadTime: TimeInterval = 60

    // MARK: Decide

    /// Decides when the alarm for `plan` should ring on the day containing `date`.
    ///
    /// - `date`: any instant on the day the alarm rings (the *wake* day, in `calendar`).
    ///   Departure is resolved relative to the wake time: if the departure clock time
    ///   is earlier than the wake clock time, the train leaves the next day (midnight crossing).
    /// - `now`: used only to judge staleness of `status`.
    /// - Missing hour/minute components are treated as 0.
    ///
    /// Rules: nil / other line / `unknown` / `notice` / `normal` / delayed-without-number
    /// → normal time. Stale (fetchedAt more than 10 min before — or after — `now`) → normal time.
    /// `suspended` → normal time. Delays < 10 min → normal time. Otherwise extra sleep =
    /// min(delay, maxExtraSleep (clamped 0...90), latestSafeWake − normalWake), never negative,
    /// rounded down to 5 minutes; latestSafeWake = departure + delay − prep.
    static func decide(plan: TrainPlan, status: LineStatus?, on date: Date,
                       now: Date, calendar: Calendar) -> WakeDecision {
        let normalWake = wakeDate(for: plan, onDayOf: date, calendar: calendar)

        func normal(_ reason: WakeDecision.Reason) -> WakeDecision {
            WakeDecision(wakeAt: normalWake, extraSleepMinutes: 0, reason: reason)
        }

        guard let status, status.line == plan.line else { return normal(.noData) }
        guard abs(now.timeIntervalSince(status.fetchedAt)) <= staleAfter else { return normal(.stale) }

        switch status.kind {
        case .unknown:
            return normal(.noData)
        case .suspended:
            return normal(.suspended)
        case .normal, .notice:
            // `notice` is informational/ambiguous: fail safe, normal time.
            return normal(.onTime)
        case .delayed:
            break
        }

        guard let delay = status.delayMinutes else { return normal(.noData) }
        guard delay >= minimumDelayMinutes else { return normal(.belowThreshold) }

        let departure = departureDate(for: plan, wakeDate: normalWake, calendar: calendar)
        let prep = max(0, plan.prepMinutes)
        let latestSafeWake = departure.addingTimeInterval(TimeInterval((delay - prep) * 60))
        // Whole minutes between normal wake and the latest safe wake (floored).
        let safeMinutes = max(0, Int((latestSafeWake.timeIntervalSince(normalWake) / 60).rounded(.down)))
        let cap = min(max(plan.maxExtraSleepMinutes, TrainPlan.maxExtraSleepRange.lowerBound),
                      TrainPlan.maxExtraSleepRange.upperBound)

        let limit = min(cap, safeMinutes)
        let isCapped = limit < delay
        let unrounded = min(delay, limit)
        let extra = (unrounded / stepMinutes) * stepMinutes   // non-negative → integer division floors

        return WakeDecision(
            wakeAt: normalWake.addingTimeInterval(TimeInterval(extra * 60)),
            extraSleepMinutes: extra,
            reason: isCapped ? .capped : .delayed(minutes: delay)
        )
    }

    // MARK: Occurrences

    /// The next normal wake time strictly after `after` on which `plan` applies.
    /// Repeating plans only match their `weekdays` (Calendar weekday of the wake day) and,
    /// when `skipHolidays` is on, skip Japanese public holidays (`JapanHolidays`);
    /// one-off plans (empty weekdays) match the next occurrence of the wake time.
    /// Returns nil for disabled plans.
    static func nextOccurrence(of plan: TrainPlan, after: Date, calendar: Calendar) -> Date? {
        guard plan.isEnabled else { return nil }
        let startOfDay = calendar.startOfDay(for: after)
        // 0...7 covers a full week plus "today's time already passed"; holidays can push a
        // repeating plan further (e.g. a Monday-only plan in a run of Monday holidays).
        let horizon = plan.weekdays.isEmpty || !plan.skipHolidays ? 7 : 7 * 5
        for offset in 0...horizon {
            guard let day = calendar.date(byAdding: .day, value: offset, to: startOfDay) else { continue }
            guard applies(plan, onDayOf: day, calendar: calendar) else { continue }
            let wake = wakeDate(for: plan, onDayOf: day, calendar: calendar)
            if wake > after { return wake }
        }
        return nil
    }

    /// True when a repeating `plan` rings on the day containing `date`: the weekday is one
    /// of its `weekdays` and, with `skipHolidays`, the day is not a Japanese public holiday.
    /// One-off plans (empty weekdays) apply on any day.
    static func applies(_ plan: TrainPlan, onDayOf date: Date, calendar: Calendar) -> Bool {
        guard !plan.weekdays.isEmpty else { return true }
        let weekday = calendar.component(.weekday, from: date)
        guard plan.weekdays.contains(weekday) else { return false }
        if plan.skipHolidays, JapanHolidays.isHoliday(date, calendar: calendar) { return false }
        return true
    }

    // MARK: Rescheduling (doc: "How the app keeps the alarm current")

    /// True when two alarm times differ by at least 5 minutes (either direction).
    static func shouldReschedule(current: Date, new: Date) -> Bool {
        abs(new.timeIntervalSince(current)) >= rescheduleThreshold
    }

    /// Where the already-scheduled alarm (`current`) should move given a fresh decision,
    /// or nil to leave it alone.
    /// - Later: when `decision.wakeAt` is ≥ 5 min after `current`.
    /// - Earlier (delay cleared / data went stale): when ≥ 5 min before `current`,
    ///   clamped to no sooner than `now + 1 min`.
    /// - nil if `current` is not in the future (it already rang) or nothing changes.
    static func rescheduleTarget(current: Date, decision: WakeDecision, now: Date) -> Date? {
        guard current > now else { return nil }
        let new = decision.wakeAt
        guard shouldReschedule(current: current, new: new) else { return nil }
        if new > current { return new }
        let target = max(new, now.addingTimeInterval(minimumLeadTime))
        return target < current ? target : nil
    }

    // MARK: Helpers

    /// Normal wake time on the calendar day containing `date`.
    static func wakeDate(for plan: TrainPlan, onDayOf date: Date, calendar: Calendar) -> Date {
        time(plan.normalWakeTime, onDayOf: date, calendar: calendar)
    }

    /// Scheduled departure for the wake at `wakeDate`; rolls to the next day
    /// when the departure clock time is earlier than the wake clock time.
    static func departureDate(for plan: TrainPlan, wakeDate: Date, calendar: Calendar) -> Date {
        let sameDay = time(plan.departureTime, onDayOf: wakeDate, calendar: calendar)
        if sameDay >= wakeDate { return sameDay }
        let nextDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: wakeDate))
            ?? wakeDate.addingTimeInterval(24 * 60 * 60)
        return time(plan.departureTime, onDayOf: nextDay, calendar: calendar)
    }

    private static func time(_ components: DateComponents, onDayOf date: Date, calendar: Calendar) -> Date {
        var parts = calendar.dateComponents([.year, .month, .day], from: date)
        parts.hour = components.hour ?? 0
        parts.minute = components.minute ?? 0
        parts.second = 0
        return calendar.date(from: parts) ?? calendar.startOfDay(for: date)
    }
}
