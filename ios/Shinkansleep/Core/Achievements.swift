//
//  Achievements.swift
//  Shinkansleep — Core
//
//  Streaks and badges. Pure, deterministic rules over a history of `WakeOutcome`s:
//  the same history always produces the same awards, so they can be recomputed at any
//  time instead of being stored.
//

import Foundation

// MARK: - Badge

/// A collectible badge.
enum Badge: String, Codable, Sendable, CaseIterable {
    /// First morning a delay gave you extra sleep.
    case firstExtraSleep
    /// Slept in on a snow-delayed morning and still caught the train.
    case snowDaySurvivor
    /// Slept at least 15 extra minutes on a typhoon-delayed morning.
    case typhoonSleeper
    /// Caught the train on 20 recorded mornings of one plan without ever missing it.
    case neverMissed
    /// Caught the train on 10 mornings whose alarm rang before 06:00.
    case earlyBird
    /// 10 hours of extra sleep banked in total.
    case sleepBank10h

    var title: String {
        switch self {
        case .firstExtraSleep: "First Delay Nap"
        case .snowDaySurvivor: "Snow Day Survivor"
        case .typhoonSleeper: "Typhoon Sleeper"
        case .neverMissed: "Never Missed"
        case .earlyBird: "Early Bird"
        case .sleepBank10h: "10-Hour Sleep Bank"
        }
    }

    /// One sentence describing how to earn it.
    var rule: String {
        switch self {
        case .firstExtraSleep: "Get extra sleep from a confirmed delay."
        case .snowDaySurvivor: "Sleep in on a snowy delay and still catch your train."
        case .typhoonSleeper: "Sleep 15+ extra minutes on a typhoon delay."
        case .neverMissed: "Catch your train 20 times on one plan without missing it once."
        case .earlyBird: "Catch your train 10 times with an alarm before 6:00."
        case .sleepBank10h: "Bank 10 hours of extra sleep."
        }
    }

    /// True for badges earned per plan (`BadgeAward.planId` is set).
    var isPerPlan: Bool { self == .neverMissed }
}

// MARK: - Awards & report

/// A badge earned at a moment (the `rangAt` of the outcome that completed the rule).
struct BadgeAward: Codable, Sendable, Equatable, Hashable {
    var badge: Badge
    /// Set for per-plan badges.
    var planId: UUID?
    var earnedAt: Date
}

/// Result of evaluating a history.
struct AchievementReport: Sendable, Equatable {
    /// Awards in the order they were earned.
    var awards: [BadgeAward]
    /// Consecutive caught trains ending at the most recent known outcome.
    var currentStreak: Int
    var longestStreak: Int
    var totalExtraSleepMinutes: Int

    func has(_ badge: Badge) -> Bool { awards.contains { $0.badge == badge } }
    var badges: Set<Badge> { Set(awards.map(\.badge)) }
}

// MARK: - Achievements

enum Achievements {
    static let typhoonMinimumExtraMinutes = 15
    static let neverMissedCount = 20
    static let earlyBirdCount = 10
    /// Alarms ringing before this hour (in the evaluation calendar) count as early.
    static let earlyBirdHour = 6
    static let sleepBankTargetMinutes = 10 * 60

    /// Evaluates every rule over `history` (any order; duplicates by id are counted once).
    /// Outcomes are processed by `rangAt`, then id, so the result is deterministic.
    /// Streaks count outcomes with `caughtTrain == true`; a miss resets the streak and
    /// unknown (`nil`) outcomes are skipped without breaking it.
    static func evaluate(history: [WakeOutcome], calendar: Calendar) -> AchievementReport {
        var seen = Set<UUID>()
        let ordered = history
            .sorted { ($0.rangAt, $0.id.uuidString) < ($1.rangAt, $1.id.uuidString) }
            .filter { seen.insert($0.id).inserted }

        var awards: [BadgeAward] = []
        var earned = Set<Badge>()
        func award(_ badge: Badge, at date: Date) {
            guard earned.insert(badge).inserted else { return }
            awards.append(BadgeAward(badge: badge, planId: nil, earnedAt: date))
        }

        var bankedMinutes = 0
        var earlyCatches = 0
        var current = 0
        var longest = 0
        var perPlan: [UUID: (caught: Int, missed: Bool)] = [:]
        var neverMissedPlans = Set<UUID>()

        for outcome in ordered {
            let extra = max(0, outcome.extraSleepMinutes)
            let caught = outcome.caughtTrain

            if extra > 0 { award(.firstExtraSleep, at: outcome.rangAt) }
            if outcome.cause == .snow, extra > 0, caught == true { award(.snowDaySurvivor, at: outcome.rangAt) }
            if outcome.cause == .typhoon, extra >= typhoonMinimumExtraMinutes { award(.typhoonSleeper, at: outcome.rangAt) }

            bankedMinutes += extra
            if bankedMinutes >= sleepBankTargetMinutes { award(.sleepBank10h, at: outcome.rangAt) }

            if caught == true, calendar.component(.hour, from: outcome.rangAt) < earlyBirdHour {
                earlyCatches += 1
                if earlyCatches >= earlyBirdCount { award(.earlyBird, at: outcome.rangAt) }
            }

            switch caught {
            case true?:
                current += 1
                longest = max(longest, current)
            case false?:
                current = 0
            case nil:
                break
            }

            if let caught {
                var record = perPlan[outcome.planId] ?? (caught: 0, missed: false)
                if caught { record.caught += 1 } else { record.missed = true }
                perPlan[outcome.planId] = record
                if !record.missed, record.caught >= neverMissedCount,
                   neverMissedPlans.insert(outcome.planId).inserted {
                    awards.append(BadgeAward(badge: .neverMissed, planId: outcome.planId, earnedAt: outcome.rangAt))
                }
            }
        }

        return AchievementReport(awards: awards, currentStreak: current, longestStreak: longest,
                                 totalExtraSleepMinutes: bankedMinutes)
    }
}
