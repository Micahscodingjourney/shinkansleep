//
//  SleepBank.swift
//  Shinkansleep — Core
//
//  Every minute of extra sleep a delay gave the user, kept like a savings account,
//  plus the "Year in Sleep" recap.
//

import Foundation

// MARK: - SleepCredit

/// Extra sleep granted on one day for one plan.
struct SleepCredit: Codable, Sendable, Equatable, Identifiable {
    var id: UUID
    /// The wake day (any instant on it; the shifted wake time is a good choice).
    var date: Date
    var planId: UUID
    /// Extra minutes slept (> 0).
    var extraMinutes: Int
    /// One sentence explaining why, e.g. "Hayabusa 25 min late".
    var reason: String
    /// The confirmed delay behind the credit, if known.
    var delayMinutes: Int?
    /// Why the line was disrupted, if known.
    var cause: DisruptionCause?

    init(id: UUID = UUID(), date: Date, planId: UUID, extraMinutes: Int, reason: String,
         delayMinutes: Int? = nil, cause: DisruptionCause? = nil) {
        self.id = id
        self.date = date
        self.planId = planId
        self.extraMinutes = extraMinutes
        self.reason = reason
        self.delayMinutes = delayMinutes
        self.cause = cause
    }

    /// A credit for a recorded outcome, or nil when it granted no extra sleep.
    init?(outcome: WakeOutcome) {
        guard outcome.extraSleepMinutes > 0 else { return nil }
        let reason = if let delay = outcome.delayMinutes {
            "\(outcome.line.trainName) \(delay) min late"
        } else {
            "\(outcome.line.trainName) running late"
        }
        self.init(date: outcome.rangAt, planId: outcome.planId, extraMinutes: outcome.extraSleepMinutes,
                  reason: reason, delayMinutes: outcome.delayMinutes, cause: outcome.cause)
    }
}

// MARK: - YearInSleep

/// The "Year in Sleep" recap.
struct YearInSleep: Codable, Sendable, Equatable {
    /// One day of the recap.
    struct Day: Codable, Sendable, Equatable {
        /// Start of the day in the summary's calendar.
        var date: Date
        var extraMinutes: Int
        /// Largest confirmed delay that day, if any credit carried one.
        var delayMinutes: Int?
    }

    var year: Int
    var totalMinutes: Int
    /// Number of distinct days with extra sleep.
    var daysWithExtraSleep: Int
    /// The day with the largest delay (falls back to most extra minutes when no delays
    /// were recorded); earliest day wins ties. Nil for an empty year.
    var biggestDelayDay: Day?
    /// Extra minutes per month, index 0 = January … 11 = December.
    var monthlyMinutes: [Int]
    /// Longest run of consecutive calendar days with extra sleep.
    var longestStreakDays: Int
    /// First day of that run, nil when there is none.
    var longestStreakStart: Date?

    var totalHours: Double { Double(totalMinutes) / 60 }

    /// One-sentence headline, e.g. "In 2026 delays gave you 12 h 35 min of extra sleep over 31 days."
    var headline: String {
        guard totalMinutes > 0 else { return "No delay naps in \(year) — your trains were on time." }
        let dayWord = daysWithExtraSleep == 1 ? "day" : "days"
        return "In \(year) delays gave you \(SleepBank.format(minutes: totalMinutes)) of extra sleep over \(daysWithExtraSleep) \(dayWord)."
    }
}

// MARK: - SleepBank

/// Ledger of `SleepCredit`s. Value type; persist it as JSON.
struct SleepBank: Codable, Sendable, Equatable {
    /// Credits sorted by date (oldest first).
    private(set) var credits: [SleepCredit]

    init(credits: [SleepCredit] = []) {
        self.credits = credits
            .filter { $0.extraMinutes > 0 }
            .sorted { ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString) }
    }

    /// Adds a credit. Credits with no extra minutes are ignored. A credit for the same plan on
    /// the same calendar day replaces the earlier one (an alarm can be rescheduled several
    /// times in one morning; only the final shift counts).
    mutating func record(_ credit: SleepCredit, calendar: Calendar) {
        guard credit.extraMinutes > 0 else { return }
        credits.removeAll {
            $0.id == credit.id
                || ($0.planId == credit.planId && calendar.isDate($0.date, inSameDayAs: credit.date))
        }
        let index = credits.firstIndex { ($0.date, $0.id.uuidString) > (credit.date, credit.id.uuidString) }
        credits.insert(credit, at: index ?? credits.endIndex)
    }

    /// Removes every credit for a deleted plan.
    mutating func removeCredits(for planId: UUID) {
        credits.removeAll { $0.planId == planId }
    }

    var totalMinutes: Int { credits.reduce(0) { $0 + $1.extraMinutes } }

    func totalMinutes(for planId: UUID) -> Int {
        credits.filter { $0.planId == planId }.reduce(0) { $0 + $1.extraMinutes }
    }

    /// Recap for `year` in `calendar`.
    func yearSummary(year: Int, calendar: Calendar) -> YearInSleep {
        let inYear = credits.filter { calendar.component(.year, from: $0.date) == year }

        var monthly = Array(repeating: 0, count: 12)
        var byDay: [Date: YearInSleep.Day] = [:]
        for credit in inYear {
            let month = calendar.component(.month, from: credit.date)
            if (1...12).contains(month) { monthly[month - 1] += credit.extraMinutes }
            let day = calendar.startOfDay(for: credit.date)
            var entry = byDay[day] ?? YearInSleep.Day(date: day, extraMinutes: 0, delayMinutes: nil)
            entry.extraMinutes += credit.extraMinutes
            if let delay = credit.delayMinutes { entry.delayMinutes = max(entry.delayMinutes ?? delay, delay) }
            byDay[day] = entry
        }
        let days = byDay.values.sorted { $0.date < $1.date }

        let hasDelays = days.contains { $0.delayMinutes != nil }
        func weight(_ day: YearInSleep.Day) -> Int { hasDelays ? (day.delayMinutes ?? 0) : day.extraMinutes }
        // Sorted ascending, so the first maximum is the earliest day.
        let biggest = days.reduce(nil as YearInSleep.Day?) { best, day in
            guard let best else { return day }
            return weight(day) > weight(best) ? day : best
        }

        var longest = 0
        var longestStart: Date?
        var run = 0
        var runStart: Date?
        var previous: Date?
        for day in days {
            if let previous, let next = calendar.date(byAdding: .day, value: 1, to: previous),
               calendar.isDate(next, inSameDayAs: day.date) {
                run += 1
            } else {
                run = 1
                runStart = day.date
            }
            if run > longest {
                longest = run
                longestStart = runStart
            }
            previous = day.date
        }

        return YearInSleep(year: year, totalMinutes: inYear.reduce(0) { $0 + $1.extraMinutes },
                           daysWithExtraSleep: days.count, biggestDelayDay: biggest,
                           monthlyMinutes: monthly, longestStreakDays: longest,
                           longestStreakStart: longestStart)
    }

    /// "45 min", "2 h", "12 h 35 min".
    static func format(minutes: Int) -> String {
        let m = max(0, minutes)
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min"
    }

    /// `format(minutes:)`, or "45分", "2時間", "12時間35分" in Japanese.
    static func format(minutes: Int, japanese: Bool) -> String {
        guard japanese else { return format(minutes: minutes) }
        let m = max(0, minutes)
        if m < 60 { return "\(m)分" }
        return m % 60 == 0 ? "\(m / 60)時間" : "\(m / 60)時間\(m % 60)分"
    }
}
