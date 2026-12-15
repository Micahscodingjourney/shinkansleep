//
//  NightBefore.swift
//  Shinkansleep — Core
//
//  Pure rules for the "journey mode" Live Activity and the location hints:
//  when the night-before state starts, the "Alarm 6:30, may shift to 6:50 if delays hold"
//  sentence, when the activity ends, and walking time from a straight-line distance.
//
//  Every alarm time here comes from `WakePlanner`; nothing in this file schedules or moves
//  an alarm. The forecast is display-only.
//

import Foundation

enum NightBefore {
    /// The night-before state starts at the latest when the next alarm is this close.
    static let showWithinHours = 10
    /// Bedtime counts only if the alarm is at most this far after it (so an afternoon
    /// "bedtime" check never starts the activity a day early).
    static let bedtimeLookaheadHours = 16

    // MARK: When to show

    /// True when the night-before / journey state should be visible: the next alarm is within
    /// 10 hours, or `now` is after the user's usual bedtime on the evening before the alarm.
    /// Never before `now` reaches bedtime − 0 and never after the alarm has passed by more than
    /// `afterAlarmHours` (the journey phases take over).
    static func shouldShow(now: Date, nextAlarm: Date, bedtime: DateComponents?, calendar: Calendar,
                           afterAlarmHours: Int = 4) -> Bool {
        let untilAlarm = nextAlarm.timeIntervalSince(now)
        if untilAlarm < -Double(afterAlarmHours * 3600) { return false }
        if untilAlarm <= Double(showWithinHours * 3600) { return true }
        guard let bedtime, let start = lastBedtime(before: nextAlarm, bedtime: bedtime, calendar: calendar) else {
            return false
        }
        return now >= start
    }

    /// The latest instant at the `bedtime` clock time that is before `alarm` and at most
    /// `bedtimeLookaheadHours` before it, or nil.
    static func lastBedtime(before alarm: Date, bedtime: DateComponents, calendar: Calendar) -> Date? {
        let startOfAlarmDay = calendar.startOfDay(for: alarm)
        for offset in [0, -1] {
            guard let day = calendar.date(byAdding: .day, value: offset, to: startOfAlarmDay) else { continue }
            var parts = calendar.dateComponents([.year, .month, .day], from: day)
            parts.hour = bedtime.hour ?? 23
            parts.minute = bedtime.minute ?? 0
            parts.second = 0
            guard let candidate = calendar.date(from: parts), candidate < alarm else { continue }
            if alarm.timeIntervalSince(candidate) <= Double(bedtimeLookaheadHours * 3600) {
                return candidate
            }
        }
        return nil
    }

    // MARK: Forecast

    /// What `WakePlanner` would decide at wake time if the line's *current* delay still held
    /// then. The status is treated as freshly fetched at the normal wake time, so every product
    /// rule (threshold, cap, latest safe wake, 5-minute rounding) applies unchanged.
    /// Suspended / unknown / missing statuses give the normal time. Display only.
    static func forecast(plan: TrainPlan, status: LineStatus?, occurrence: Date, calendar: Calendar) -> WakeDecision {
        let normalWake = WakePlanner.wakeDate(for: plan, onDayOf: occurrence, calendar: calendar)
        guard var assumed = status, assumed.line == plan.line, assumed.kind == .delayed else {
            return WakePlanner.decide(plan: plan, status: nil, on: occurrence, now: normalWake, calendar: calendar)
        }
        assumed.fetchedAt = normalWake
        return WakePlanner.decide(plan: plan, status: assumed, on: occurrence, now: normalWake, calendar: calendar)
    }

    /// The Lock Screen sentence for the night before, e.g.
    /// "Alarm 6:30, may shift to 6:50 if delays hold" or "Alarm 6:30 · moves later only on a confirmed delay".
    static func note(plan: TrainPlan, current: WakeDecision, forecast: WakeDecision, calendar: Calendar) -> String {
        let normal = WakePlanner.normalWake(for: current)
        let normalText = SmartWakeWindow.clock(normal, calendar)
        if current.reason == .suspended || forecast.reason == .suspended {
            return "Alarm \(normalText) · \(plan.line.englishName) suspended, check your route"
        }
        let target = max(current.wakeAt, forecast.wakeAt)
        if target > normal.addingTimeInterval(59) {
            return "Alarm \(normalText), may shift to \(SmartWakeWindow.clock(target, calendar)) if delays hold"
        }
        return "Alarm \(normalText) · moves later only on a confirmed delay"
    }

    // MARK: Journey end

    /// When the journey activity should end: expected departure + ride.
    static func journeyEnd(plan: TrainPlan, decision: WakeDecision, rideMinutes: Int, calendar: Calendar) -> Date {
        WakePlanner.expectedDeparture(plan: plan, decision: decision, calendar: calendar)
            .addingTimeInterval(TimeInterval(max(0, rideMinutes) * 60))
    }

    // MARK: Walking

    /// Average walking speed in metres per minute (about 4.8 km/h).
    static let walkingMetresPerMinute = 80.0
    /// Streets are longer than the straight line.
    static let detourFactor = 1.3

    /// Walking minutes for a straight-line `distance` in metres, rounded up, 1...180.
    static func walkMinutes(straightLineMetres distance: Double) -> Int {
        guard distance.isFinite, distance > 0 else { return 1 }
        let minutes = (distance * detourFactor / walkingMetresPerMinute).rounded(.up)
        return Int(min(180, max(1, minutes)))
    }

    /// When to leave home: the journey's "Leave home" milestone for `walkMinutes`.
    static func leaveAt(plan: TrainPlan, decision: WakeDecision, walkMinutes: Int, calendar: Calendar) -> Date {
        let snapshot = JourneyTimeline.compute(plan: plan, decision: decision, now: decision.wakeAt,
                                               calendar: calendar, walkMinutes: walkMinutes)
        return snapshot.milestones.first { $0.phase == .walkingToStation }?.at ?? decision.wakeAt
    }
}
