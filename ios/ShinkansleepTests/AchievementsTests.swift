//
//  AchievementsTests.swift
//  ShinkansleepTests
//
//  Badges, streaks and livery unlocks.
//

import Foundation
import Testing
@testable import Shinkansleep

private let tokyo: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
    calendar.locale = Locale(identifier: "en_US_POSIX")
    return calendar
}()

/// 06:00 + `extra` on 2026-01-(day) JST (days past 31 roll over via DateComponents).
private func morning(_ day: Int, hour: Int = 6, extra: Int = 0) -> Date {
    tokyo.date(from: DateComponents(year: 2026, month: 1, day: day, hour: hour, minute: extra))!
}

private let planA = UUID()
private let planB = UUID()

private func outcome(day: Int, hour: Int = 6, extra: Int = 0, caught: Bool? = true,
                     cause: DisruptionCause? = nil, plan: UUID = planA) -> WakeOutcome {
    WakeOutcome(planId: plan, line: .tohoku, normalWakeAt: morning(day, hour: hour),
                rangAt: morning(day, hour: hour, extra: extra), extraSleepMinutes: extra,
                delayMinutes: extra > 0 ? extra : nil, reason: extra > 0 ? .delayed : .onTime,
                cause: cause, caughtTrain: caught)
}

private func evaluate(_ history: [WakeOutcome]) -> AchievementReport {
    Achievements.evaluate(history: history, calendar: tokyo)
}

@Suite("Achievements")
struct AchievementsTests {
    @Test func emptyHistoryHasNothing() {
        let r = evaluate([])
        #expect(r.awards.isEmpty)
        #expect(r.currentStreak == 0)
        #expect(r.longestStreak == 0)
        #expect(r.totalExtraSleepMinutes == 0)
    }

    @Test func firstExtraSleep() {
        let r = evaluate([outcome(day: 1), outcome(day: 2, extra: 15)])
        #expect(r.awards == [BadgeAward(badge: .firstExtraSleep, planId: nil, earnedAt: morning(2, extra: 15))])
    }

    @Test func snowDaySurvivorNeedsExtraSleepAndTheTrain() {
        #expect(!evaluate([outcome(day: 1, extra: 0, cause: .snow)]).has(.snowDaySurvivor))
        #expect(!evaluate([outcome(day: 1, extra: 20, caught: false, cause: .snow)]).has(.snowDaySurvivor))
        #expect(!evaluate([outcome(day: 1, extra: 20, caught: nil, cause: .snow)]).has(.snowDaySurvivor))
        #expect(evaluate([outcome(day: 1, extra: 20, cause: .snow)]).has(.snowDaySurvivor))
    }

    @Test func typhoonSleeperNeedsFifteenMinutes() {
        #expect(!evaluate([outcome(day: 1, extra: 10, cause: .typhoon)]).has(.typhoonSleeper))
        #expect(evaluate([outcome(day: 1, extra: 15, caught: nil, cause: .typhoon)]).has(.typhoonSleeper))
    }

    @Test func neverMissedIsPerPlan() {
        let history = (1...20).map { outcome(day: $0) } + (1...19).map { outcome(day: $0, plan: planB) }
        let r = evaluate(history)
        #expect(r.awards == [BadgeAward(badge: .neverMissed, planId: planA, earnedAt: morning(20))])
        #expect(Badge.neverMissed.isPerPlan)
    }

    @Test func aMissBeforeTwentyBlocksNeverMissed() {
        let history = [outcome(day: 1, caught: false)] + (2...30).map { outcome(day: $0) }
        #expect(!evaluate(history).has(.neverMissed))
    }

    @Test func unknownOutcomesDoNotCountTowardNeverMissed() {
        let history = (1...19).map { outcome(day: $0) } + [outcome(day: 20, caught: nil)]
        #expect(!evaluate(history).has(.neverMissed))
    }

    @Test func earlyBirdNeedsTenEarlyCatches() {
        let nine = (1...9).map { outcome(day: $0, hour: 5) }
        #expect(!evaluate(nine).has(.earlyBird))
        #expect(!evaluate(nine + [outcome(day: 10, hour: 6)]).has(.earlyBird))
        #expect(!evaluate(nine + [outcome(day: 10, hour: 5, caught: false)]).has(.earlyBird))
        let r = evaluate(nine + [outcome(day: 10, hour: 5)])
        #expect(r.awards.contains(BadgeAward(badge: .earlyBird, planId: nil, earnedAt: morning(10, hour: 5))))
    }

    @Test func sleepBankTenHours() {
        let history = (1...20).map { outcome(day: $0, extra: 30, caught: nil) }
        let r = evaluate(history)
        #expect(r.totalExtraSleepMinutes == 600)
        #expect(r.awards.last == BadgeAward(badge: .sleepBank10h, planId: nil, earnedAt: morning(20, extra: 30)))
        #expect(!evaluate(Array(history.dropLast())).has(.sleepBank10h))
    }

    @Test func streaksSkipUnknownAndResetOnMiss() {
        let r = evaluate([
            outcome(day: 1), outcome(day: 2), outcome(day: 3, caught: nil), outcome(day: 4),
            outcome(day: 5, caught: false),
            outcome(day: 6), outcome(day: 7),
        ])
        #expect(r.longestStreak == 3)
        #expect(r.currentStreak == 2)
    }

    @Test func orderAndDuplicatesDoNotMatter() {
        let history = [outcome(day: 3, extra: 20, cause: .snow), outcome(day: 1), outcome(day: 2, caught: false)]
        let shuffled = [history[1], history[0], history[2], history[0]]
        #expect(evaluate(history) == evaluate(shuffled))
        #expect(evaluate(shuffled).currentStreak == 1)
    }

    @Test func awardsAreInEarnedOrderAndUnique() {
        let r = evaluate([outcome(day: 1, extra: 20, cause: .typhoon), outcome(day: 2, extra: 20, cause: .snow),
                          outcome(day: 3, extra: 20, cause: .snow)])
        #expect(r.awards.map(\.badge) == [.firstExtraSleep, .typhoonSleeper, .snowDaySurvivor])
    }
}

@Suite("Liveries")
struct LiveryTests {
    @Test func classicIsAlwaysUnlocked() {
        #expect(TrainLivery.unlocked(by: evaluate([])) == [.classicBlueStripe])
        #expect(TrainLivery.default == .classicBlueStripe)
    }

    @Test func badgesUnlockLiveries() {
        let r = evaluate([outcome(day: 1, extra: 20, cause: .snow)])
        #expect(TrainLivery.unlocked(by: r) == [.classicBlueStripe, .auroraGreen, .snowOwl])
    }

    @Test func everyLiveryIsReachable() {
        let all = Set(Badge.allCases)
        let reachable = TrainLivery.allCases.allSatisfy { $0.isUnlocked(by: all) }
        #expect(reachable)
    }

    @Test func resolveFallsBackWhenLocked() {
        #expect(TrainLivery.resolve(selected: .kitsuneRed, badges: []) == .classicBlueStripe)
        #expect(TrainLivery.resolve(selected: .kitsuneRed, badges: [.typhoonSleeper]) == .kitsuneRed)
        #expect(TrainLivery.resolve(selected: nil, badges: [.typhoonSleeper]) == .classicBlueStripe)
    }

    @Test func colorsAreHex() {
        for livery in TrainLivery.allCases {
            for hex in [livery.bodyHex, livery.stripeHex, livery.accentHex] {
                #expect(hex.count == 7)
                #expect(hex.hasPrefix("#"))
                let isHex = hex.dropFirst().allSatisfy { $0.isHexDigit }
                #expect(isHex)
            }
            #expect(!livery.displayName.isEmpty)
        }
    }

    @Test func rawValuesAreStable() throws {
        #expect(TrainLivery(rawValue: "snowOwl") == .snowOwl)
        let data = try JSONEncoder().encode([TrainLivery.kitsuneRed])
        #expect(String(decoding: data, as: UTF8.self) == "[\"kitsuneRed\"]")
    }

    @Test func unlockHintNamesTheBadge() {
        #expect(TrainLivery.snowOwl.unlockHint.hasPrefix("Unlock by earning Snow Day Survivor"))
    }
}

@Suite("Outcome models")
struct OutcomeModelTests {
    @Test func crowdReportWireValues() throws {
        #expect(CrowdReportKind.allCases.map(\.rawValue) == ["not_moving", "slow", "crowded", "resumed"])
        let decoded = try JSONDecoder().decode([CrowdReportKind].self, from: Data("[\"not_moving\"]".utf8))
        #expect(decoded == [.notMoving])
    }

    @Test func outcomeFromDecision() {
        let plan = TrainPlan.sample()
        let decision = WakeDecision(wakeAt: morning(5, extra: 25), extraSleepMinutes: 25, reason: .delayed(minutes: 27))
        let o = WakeOutcome(plan: plan, decision: decision, cause: .snow)
        #expect(o.normalWakeAt == morning(5))
        #expect(o.rangAt == morning(5, extra: 25))
        #expect(o.delayMinutes == 27)
        #expect(o.reason == .delayed)
        #expect(o.planId == plan.id)
    }

    @Test func outcomeRoundTripsThroughJSON() throws {
        let o = outcome(day: 3, extra: 20, cause: .typhoon)
        let data = try JSONEncoder().encode(o)
        #expect(try JSONDecoder().decode(WakeOutcome.self, from: data) == o)
    }

    @Test func reasonMirrorsWakeDecision() {
        #expect(WakeOutcome.Reason(.capped) == .capped)
        #expect(WakeOutcome.Reason(.delayed(minutes: 12)) == .delayed)
    }
}
