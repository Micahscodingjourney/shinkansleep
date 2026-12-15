//
//  CommuteLearnerTests.swift
//  ShinkansleepTests
//

import Foundation
import Testing
@testable import Shinkansleep

private let base = Date(timeIntervalSinceReferenceDate: 800_000_000)

/// A morning: alarm at day offset, platform after `prep` minutes, home left `walk` minutes before.
private func morning(_ day: Int, prep: Double?, walk: Double? = nil) -> CommuteObservation {
    let dismissed = base.addingTimeInterval(TimeInterval(day * 86_400))
    let platform = prep.map { dismissed.addingTimeInterval($0 * 60) }
    let left = walk.flatMap { w in platform.map { $0.addingTimeInterval(-w * 60) } }
    return CommuteObservation(alarmDismissedAt: dismissed, leftHomeAt: left, reachedPlatformAt: platform)
}

private func learner(_ preps: [Double], walk: Double? = nil) -> CommuteLearner {
    var l = CommuteLearner()
    for (i, p) in preps.enumerated() { l.record(morning(i, prep: p, walk: walk)) }
    return l
}

@Suite("EWMA statistic")
struct EWMAStatisticTests {
    @Test func firstSampleSetsMean() {
        var s = EWMAStatistic(alpha: 0.2)
        s.add(40)
        #expect(s.mean == 40)
        #expect(s.variance == 0)
        #expect(s.count == 1)
    }

    @Test func incrementalUpdate() {
        var s = EWMAStatistic(alpha: 0.2)
        s.add(10)
        s.add(20)
        #expect(abs(s.mean - 12) < 1e-9)
        #expect(abs(s.variance - 16) < 1e-9)
        #expect(abs(s.standardDeviation - 4) < 1e-9)
        #expect(abs(s.upperQuantile(k: 2) - 20) < 1e-9)
        #expect(abs(s.upperQuantile(k: 2, minimumSD: 5) - 22) < 1e-9)
    }

    @Test func recentSamplesDominate() {
        var s = EWMAStatistic(alpha: 0.2)
        for _ in 0..<10 { s.add(30) }
        for _ in 0..<10 { s.add(50) }
        #expect(s.mean > 47)
        #expect(s.mean < 50)
    }

    @Test func nonFiniteIsIgnored() {
        var s = EWMAStatistic(alpha: 0.2)
        s.add(.nan)
        s.add(.infinity)
        #expect(s.count == 0)
    }

    @Test func alphaIsClamped() {
        #expect(EWMAStatistic(alpha: 5).alpha == 1)
        #expect(EWMAStatistic(alpha: -1).alpha == 0.01)
    }
}

@Suite("Commute learner")
struct CommuteLearnerTests {
    @Test func observationDurations() {
        let o = morning(0, prep: 42, walk: 12)
        #expect(o.prepMinutes == 42)
        #expect(o.walkMinutes == 12)
        #expect(morning(0, prep: nil).prepMinutes == nil)
        #expect(morning(0, prep: 42).walkMinutes == nil)
    }

    @Test func needsFiveMorningsBeforeChangingAnything() {
        let r = learner([30, 30, 30]).recommendation(current: 60)
        #expect(r == PrepRecommendation(minutes: 60, changed: false,
                                        reason: "Learning your routine: 2 more mornings before suggesting a prep time."))
        #expect(learner([30, 30, 30, 30]).recommendation(current: 60).reason.contains("1 more morning "))
    }

    @Test func steadyMorningsKeepAMargin() {
        // mean 40, sd floored at 2 → 40 + 1.645·2 = 43.3 → 45.
        let r = learner([40, 40, 40, 40, 40]).recommendation(current: 30)
        #expect(r.minutes == 45)
        #expect(r.changed)
        #expect(r.reason == "You typically need 40 min from alarm to platform, so 45 min (more than now) covers 95% of mornings.")
    }

    @Test func matchingSettingIsUnchanged() {
        let r = learner([40, 40, 40, 40, 40]).recommendation(current: 45)
        #expect(r == PrepRecommendation(minutes: 45, changed: false,
                                        reason: "Your 45 min prep time fits your mornings (typically 40 min)."))
    }

    @Test func decreasesAreLimitedToTenMinutesAtATime() {
        let r = learner([40, 40, 40, 40, 40]).recommendation(current: 70)
        #expect(r.minutes == 60)
        #expect(r.changed)
    }

    @Test func increasesAreNotLimited() {
        #expect(learner([80, 80, 80, 80, 80]).recommendation(current: 30).minutes == 85)
    }

    @Test func variableMorningsNeedMoreTime() {
        let steady = learner([40, 40, 40, 40, 40, 40]).recommendation(current: 40).minutes
        let noisy = learner([30, 50, 32, 48, 35, 45]).recommendation(current: 40).minutes
        #expect(noisy > steady)
        #expect(noisy % 5 == 0)
    }

    @Test func outliersAreRejected() {
        var l = learner([40, 40, 40, 40])
        let tooLong = l.record(morning(10, prep: 400))
        let tooShort = l.record(morning(11, prep: 1))
        let missing = l.record(morning(12, prep: nil))
        #expect(!tooLong)
        #expect(!tooShort)
        #expect(!missing)
        #expect(l.rejectedCount == 2)
        #expect(l.prep.count == 4)
        let accepted = l.record(morning(13, prep: 40))
        #expect(accepted)
        #expect(l.recommendation(current: 45).minutes == 45)
    }

    @Test func recommendationStaysInBounds() {
        #expect(learner([4, 4, 4, 4, 4]).recommendation(current: 10).minutes == 10)
        #expect(learner([230, 230, 230, 230, 230]).recommendation(current: 170).minutes == 180)
    }

    @Test func learnsWalkTime() {
        #expect(learner([40, 40, 40, 40], walk: 11.5).learnedWalkMinutes == nil)
        #expect(learner([40, 40, 40, 40, 40], walk: 11.5).learnedWalkMinutes == 12)
    }

    @Test func roundTripsThroughJSON() throws {
        let l = learner([30, 50, 32, 48, 35, 45], walk: 10)
        let data = try JSONEncoder().encode(l)
        #expect(try JSONDecoder().decode(CommuteLearner.self, from: data) == l)
    }
}
