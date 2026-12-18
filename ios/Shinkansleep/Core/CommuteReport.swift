//
//  CommuteReport.swift
//  Shinkansleep — Core
//
//  Wave 3 (report, docs/WAVE3.md §6): the monthly commute report, computed on device from the
//  wake journal the app already keeps (`WakeOutcome`s, which also feed the Sleep Bank).
//  Pure and deterministic: every number on the report screen comes from here.
//
//  What a morning counts as:
//  - smooth: the decision was on time or the delay stayed under the 10-minute threshold;
//  - disrupted: a confirmed delay (also when the extra sleep was capped) or a suspension;
//  - unknown: no data or stale data (the alarm rang at the normal time); left out of every rate.
//
//  Departure-slot reliability uses the Wilson score interval (Wilson 1927), which behaves well for
//  the small counts one person's commute gives. "Most reliable" = the highest lower bound, so a
//  slot that was smooth 9 times out of 10 beats one that was smooth once out of once.
//

import Foundation

// MARK: - Wilson interval

/// Wilson score interval for a binomial proportion (successes out of trials).
struct WilsonInterval: Codable, Sendable, Equatable {
    var successes: Int
    var trials: Int
    var lower: Double
    var upper: Double

    /// The plain proportion (0 when there are no trials).
    var estimate: Double { trials > 0 ? Double(successes) / Double(trials) : 0 }

    /// z for a two-sided 95% interval.
    static let z95 = 1.959964

    static func compute(successes: Int, trials: Int, z: Double = WilsonInterval.z95) -> WilsonInterval {
        guard trials > 0 else { return WilsonInterval(successes: 0, trials: 0, lower: 0, upper: 1) }
        let s = min(max(0, successes), trials)
        let n = Double(trials)
        let p = Double(s) / n
        let z2 = z * z
        let denominator = 1 + z2 / n
        let centre = (p + z2 / (2 * n)) / denominator
        let half = z * (p * (1 - p) / n + z2 / (4 * n * n)).squareRoot() / denominator
        // At p = 0 or 1 the bound is exactly 0 or 1; don't let rounding leave it a hair inside.
        return WilsonInterval(successes: s, trials: trials,
                              lower: s == 0 ? 0 : max(0, centre - half),
                              upper: s == trials ? 1 : min(1, centre + half))
    }
}

// MARK: - Month

/// A calendar month, e.g. November 2026.
struct ReportMonth: Codable, Sendable, Hashable, Comparable {
    var year: Int
    /// 1 = January … 12 = December.
    var month: Int

    init(year: Int, month: Int) {
        // Normalise month overflow (0 → December of the year before, 13 → January after).
        let zeroBased = year * 12 + (month - 1)
        self.year = Int((Double(zeroBased) / 12).rounded(.down))
        self.month = zeroBased - self.year * 12 + 1
    }

    static func containing(_ date: Date, calendar: Calendar) -> ReportMonth {
        let parts = calendar.dateComponents([.year, .month], from: date)
        return ReportMonth(year: parts.year ?? 2000, month: parts.month ?? 1)
    }

    var previous: ReportMonth { ReportMonth(year: year, month: month - 1) }
    var next: ReportMonth { ReportMonth(year: year, month: month + 1) }

    /// [first instant, first instant of the next month) in `calendar`.
    func interval(calendar: Calendar) -> DateInterval? {
        guard let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let end = calendar.date(byAdding: .month, value: 1, to: start) else { return nil }
        return DateInterval(start: start, end: end)
    }

    /// First day of the month (for formatting).
    func firstDay(calendar: Calendar) -> Date? { interval(calendar: calendar)?.start }

    static func < (lhs: ReportMonth, rhs: ReportMonth) -> Bool {
        (lhs.year, lhs.month) < (rhs.year, rhs.month)
    }
}

// MARK: - Report

struct CommuteReport: Codable, Sendable, Equatable {
    enum MorningKind: String, Codable, Sendable {
        case smooth, disrupted, unknown
    }

    /// Reliability of one 10-minute departure slot.
    struct SlotStat: Codable, Sendable, Equatable, Identifiable {
        /// Minutes after midnight at the start of the slot, e.g. 440 = 07:20.
        var startMinute: Int
        /// Smooth mornings out of smooth + disrupted ones.
        var reliability: WilsonInterval
        var id: Int { startMinute }

        /// "07:20".
        var label: String { CommuteReport.clock(startMinute) }
    }

    /// One weekday over the month.
    struct WeekdayStat: Codable, Sendable, Equatable, Identifiable {
        /// Calendar weekday, 1 = Sunday … 7 = Saturday.
        var weekday: Int
        /// Mornings with known data.
        var mornings: Int
        var disrupted: Int
        /// Confirmed delay minutes on this weekday.
        var delayMinutes: Int
        var id: Int { weekday }
    }

    struct BiggestDelay: Codable, Sendable, Equatable {
        var date: Date
        var minutes: Int
        var line: ShinkansenLine
    }

    /// A playful title for the month, picked from the numbers.
    enum Persona: String, Codable, Sendable, CaseIterable {
        /// Fewer than 3 mornings: not enough to judge.
        case warmingUp
        /// At least an hour of extra sleep from delays.
        case sleepBanker
        /// 3 or more disrupted mornings.
        case stormRider
        /// At least 90% smooth over 5+ mornings.
        case smoothOperator
        /// Anything else.
        case steadyCommuter
    }

    var month: ReportMonth
    /// Every recorded morning (one per plan and day).
    var mornings: Int
    var smoothMornings: Int
    var disruptedMornings: Int
    var unknownMornings: Int
    /// Disrupted mornings where the line was suspended.
    var suspendedMornings: Int
    /// Sum of confirmed delays on disrupted mornings, minutes.
    var delayMinutes: Int
    /// Extra sleep the delays gave (same numbers as the Sleep Bank), minutes.
    var extraSleepMinutes: Int
    var biggestDelay: BiggestDelay?
    /// Mornings the user said "I'm on the platform".
    var caughtTrains: Int
    /// Distinct calendar days with at least one morning.
    var commuteDays: Int
    /// Mornings per plan this month (the real ride count for the 定期 advisor).
    var morningsByPlan: [UUID: Int]
    /// Smooth share of the known mornings this month.
    var smoothRate: WilsonInterval
    /// Departure slots over the lookback window ending with this month, earliest first.
    var slots: [SlotStat]
    /// The slot with the highest Wilson lower bound among slots with enough trials.
    var bestSlot: SlotStat?
    /// Days of the lookback window behind `slots`.
    var slotLookbackDays: Int
    /// Weekdays with mornings this month, Sunday first.
    var weekdays: [WeekdayStat]
    /// The weekday with the highest disruption rate (Wilson lower bound), nil when nothing was disrupted.
    var worstWeekday: WeekdayStat?
    /// Longest run of smooth mornings in a row (unknown mornings neither break nor extend it).
    var longestSmoothStreak: Int
    /// Longest run of consecutive calendar days with extra sleep.
    var longestNapStreak: Int
    var persona: Persona

    /// Delay minutes the extra sleep did not make up for (never negative).
    var minutesLost: Int { max(0, delayMinutes - extraSleepMinutes) }

    var isEmpty: Bool { mornings == 0 }

    // MARK: Tunables

    static let slotMinutes = 10
    static let defaultSlotLookbackDays = 90
    /// A slot needs this many known mornings before it can be "most reliable".
    static let minSlotTrials = 3

    // MARK: Build

    /// The report for `month` from the wake journal's outcomes. `plans` supply each outcome's scheduled
    /// departure (outcomes of deleted plans still count, but have no slot).
    static func build(outcomes: [WakeOutcome], plans: [TrainPlan], month: ReportMonth, calendar: Calendar,
                      slotLookbackDays: Int = defaultSlotLookbackDays) -> CommuteReport {
        let planByID = Dictionary(plans.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let range = month.interval(calendar: calendar)
        let inMonth = outcomes
            .filter { outcome in range.map { $0.start <= outcome.normalWakeAt && outcome.normalWakeAt < $0.end } ?? false }
            .sorted { $0.normalWakeAt < $1.normalWakeAt }

        var smooth = 0, disrupted = 0, unknown = 0, suspended = 0, delay = 0, extra = 0, caught = 0
        var biggest: BiggestDelay?
        var byPlan: [UUID: Int] = [:]
        var days = Set<Date>()
        var napDays = Set<Date>()
        var weekdayStats: [Int: WeekdayStat] = [:]
        var streak = 0, longestStreak = 0

        for outcome in inMonth {
            let kind = outcome.reportKind
            let day = calendar.startOfDay(for: outcome.normalWakeAt)
            days.insert(day)
            byPlan[outcome.planId, default: 0] += 1
            extra += max(0, outcome.extraSleepMinutes)
            if outcome.extraSleepMinutes > 0 { napDays.insert(day) }
            if outcome.caughtTrain == true { caught += 1 }

            let weekday = calendar.component(.weekday, from: outcome.normalWakeAt)
            var stat = weekdayStats[weekday] ?? WeekdayStat(weekday: weekday, mornings: 0, disrupted: 0, delayMinutes: 0)
            switch kind {
            case .smooth:
                smooth += 1
                stat.mornings += 1
                streak += 1
                longestStreak = max(longestStreak, streak)
            case .disrupted:
                disrupted += 1
                stat.mornings += 1
                stat.disrupted += 1
                streak = 0
                if outcome.reason == .suspended { suspended += 1 }
                if let minutes = outcome.delayMinutes, minutes > 0 {
                    delay += minutes
                    stat.delayMinutes += minutes
                    if biggest == nil || minutes > biggest!.minutes {
                        biggest = BiggestDelay(date: outcome.normalWakeAt, minutes: minutes, line: outcome.line)
                    }
                }
            case .unknown:
                unknown += 1
            }
            weekdayStats[weekday] = stat
        }

        let weekdays = weekdayStats.values.filter { $0.mornings > 0 }.sorted { $0.weekday < $1.weekday }
        let worst = worstWeekday(weekdays)

        // Slots: the lookback window ending with the month (a month alone is too few mornings per slot).
        var slotOutcomes: [WakeOutcome] = []
        if let range, let windowStart = calendar.date(byAdding: .day, value: -max(0, slotLookbackDays), to: range.end) {
            slotOutcomes = outcomes.filter { windowStart <= $0.normalWakeAt && $0.normalWakeAt < range.end }
        }
        let slots = slotStats(slotOutcomes, plans: planByID, calendar: calendar)

        let total = inMonth.count
        let smoothRate = WilsonInterval.compute(successes: smooth, trials: smooth + disrupted)
        let persona: Persona
        if total < 3 { persona = .warmingUp }
        else if extra >= 60 { persona = .sleepBanker }
        else if disrupted >= 3 { persona = .stormRider }
        else if smooth + disrupted >= 5, smoothRate.estimate >= 0.9 { persona = .smoothOperator }
        else { persona = .steadyCommuter }

        return CommuteReport(
            month: month, mornings: total, smoothMornings: smooth, disruptedMornings: disrupted,
            unknownMornings: unknown, suspendedMornings: suspended, delayMinutes: delay,
            extraSleepMinutes: extra, biggestDelay: biggest, caughtTrains: caught, commuteDays: days.count,
            morningsByPlan: byPlan, smoothRate: smoothRate, slots: slots, bestSlot: bestSlot(slots),
            slotLookbackDays: max(0, slotLookbackDays), weekdays: weekdays, worstWeekday: worst,
            longestSmoothStreak: longestStreak, longestNapStreak: longestRun(of: napDays, calendar: calendar),
            persona: persona)
    }

    /// Per 10-minute slot of the scheduled departure (known mornings only).
    static func slotStats(_ outcomes: [WakeOutcome], plans: [UUID: TrainPlan], calendar: Calendar) -> [SlotStat] {
        var counts: [Int: (smooth: Int, trials: Int)] = [:]
        for outcome in outcomes {
            let kind = outcome.reportKind
            guard kind != .unknown, let plan = plans[outcome.planId] else { continue }
            let departure = WakePlanner.departureDate(for: plan, wakeDate: outcome.normalWakeAt, calendar: calendar)
            let parts = calendar.dateComponents([.hour, .minute], from: departure)
            let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            let slot = minute / slotMinutes * slotMinutes
            var entry = counts[slot] ?? (0, 0)
            entry.trials += 1
            if kind == .smooth { entry.smooth += 1 }
            counts[slot] = entry
        }
        return counts.keys.sorted().map { slot in
            let entry = counts[slot]!
            return SlotStat(startMinute: slot, reliability: .compute(successes: entry.smooth, trials: entry.trials))
        }
    }

    /// Highest Wilson lower bound among slots with at least `minSlotTrials`; ties go to more trials, then earlier.
    static func bestSlot(_ slots: [SlotStat]) -> SlotStat? {
        slots.filter { $0.reliability.trials >= minSlotTrials }.min { a, b in
            if a.reliability.lower != b.reliability.lower { return a.reliability.lower > b.reliability.lower }
            if a.reliability.trials != b.reliability.trials { return a.reliability.trials > b.reliability.trials }
            return a.startMinute < b.startMinute
        }
    }

    /// Highest disruption rate by Wilson lower bound; ties go to more delay minutes, then the earlier weekday.
    static func worstWeekday(_ weekdays: [WeekdayStat]) -> WeekdayStat? {
        let candidates = weekdays.filter { $0.disrupted > 0 }
        func lower(_ w: WeekdayStat) -> Double { WilsonInterval.compute(successes: w.disrupted, trials: w.mornings).lower }
        return candidates.min { a, b in
            let la = lower(a), lb = lower(b)
            if la != lb { return la > lb }
            if a.delayMinutes != b.delayMinutes { return a.delayMinutes > b.delayMinutes }
            return a.weekday < b.weekday
        }
    }

    /// Longest run of consecutive calendar days in `days` (start-of-day dates).
    static func longestRun(of days: Set<Date>, calendar: Calendar) -> Int {
        let sorted = days.sorted()
        var longest = 0, run = 0
        var previous: Date?
        for day in sorted {
            if let previous, let next = calendar.date(byAdding: .day, value: 1, to: previous),
               calendar.isDate(next, inSameDayAs: day) {
                run += 1
            } else {
                run = 1
            }
            longest = max(longest, run)
            previous = day
        }
        return longest
    }

    /// "07:05".
    static func clock(_ minuteOfDay: Int) -> String {
        let m = ((minuteOfDay % 1440) + 1440) % 1440
        let h = m / 60, mm = m % 60
        return (h < 10 ? "0\(h)" : "\(h)") + ":" + (mm < 10 ? "0\(mm)" : "\(mm)")
    }

    // MARK: Home teaser

    /// On the 1st of a month: last month (whose report is now complete). Nil on any other day.
    static func teaserMonth(now: Date, calendar: Calendar) -> ReportMonth? {
        guard calendar.component(.day, from: now) == 1 else { return nil }
        return ReportMonth.containing(now, calendar: calendar).previous
    }
}

extension WakeOutcome {
    /// How the commute report counts this morning.
    var reportKind: CommuteReport.MorningKind {
        switch reason {
        case .onTime, .belowThreshold: .smooth
        case .delayed, .suspended, .capped: .disrupted
        case .noData, .stale: .unknown
        }
    }
}
