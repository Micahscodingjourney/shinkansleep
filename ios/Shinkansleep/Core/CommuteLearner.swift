//
//  CommuteLearner.swift
//  Shinkansleep — Core
//
//  Learns how long the user really needs from alarm to platform, and recommends a
//  conservative `prepMinutes`. Online statistics: exponentially weighted mean and
//  variance (recent mornings count more, old habits fade), a one-sided upper quantile
//  (mean + k·sd) so the recommendation covers ~95% of mornings, and guard rails:
//  minimum sample count, bounds, outlier rejection, and slow decreases.
//

import Foundation

// MARK: - Observation

/// Timestamps of one morning. Any of the later ones may be missing.
struct CommuteObservation: Codable, Sendable, Equatable {
    var alarmDismissedAt: Date
    var leftHomeAt: Date?
    var reachedPlatformAt: Date?

    /// Alarm dismissed → on the platform, in minutes.
    var prepMinutes: Double? {
        reachedPlatformAt.map { $0.timeIntervalSince(alarmDismissedAt) / 60 }
    }

    /// Left home → on the platform, in minutes.
    var walkMinutes: Double? {
        guard let leftHomeAt, let reachedPlatformAt else { return nil }
        return reachedPlatformAt.timeIntervalSince(leftHomeAt) / 60
    }
}

// MARK: - EWMA statistics

/// Exponentially weighted running mean and variance (West / Finch incremental form).
struct EWMAStatistic: Codable, Sendable, Equatable {
    /// Weight of each new sample, 0 < alpha <= 1.
    var alpha: Double
    private(set) var mean: Double = 0
    private(set) var variance: Double = 0
    private(set) var count: Int = 0

    init(alpha: Double) {
        self.alpha = min(1, max(0.01, alpha))
    }

    var standardDeviation: Double { variance.squareRoot() }

    /// Folds in one sample. The first sample sets the mean with zero variance.
    mutating func add(_ x: Double) {
        guard x.isFinite else { return }
        if count == 0 {
            mean = x
            variance = 0
        } else {
            let diff = x - mean
            let increment = alpha * diff
            mean += increment
            variance = (1 - alpha) * (variance + diff * increment)
        }
        count += 1
    }

    /// One-sided upper quantile estimate: mean + k·sd, with sd at least `minimumSD`.
    func upperQuantile(k: Double, minimumSD: Double = 0) -> Double {
        mean + k * max(standardDeviation, minimumSD)
    }
}

// MARK: - Recommendation

/// What the learner suggests for `prepMinutes`.
struct PrepRecommendation: Sendable, Equatable {
    /// Suggested prep minutes (equals the current value when nothing should change).
    var minutes: Int
    /// True when `minutes` differs from the current setting.
    var changed: Bool
    /// One sentence for the UI.
    var reason: String
}

// MARK: - CommuteLearner

/// Learner state for one plan. Value type; persist it as JSON.
struct CommuteLearner: Codable, Sendable, Equatable {
    /// Tunables, stored so a persisted learner keeps behaving the same way.
    struct Configuration: Codable, Sendable, Equatable {
        /// EWMA weight: 0.2 ≈ the last ~9 mornings carry most of the weight.
        var alpha: Double = 0.2
        /// z for the one-sided 95th percentile of a normal distribution.
        var k: Double = 1.645
        /// Sd floor so a few identical mornings don't produce a zero-margin estimate.
        var minimumSD: Double = 2
        /// Samples needed before any recommendation.
        var minimumSamples: Int = 5
        /// The recommendation never leaves this range.
        var bounds: ClosedRange<Int> = 10...180
        /// Observations outside this range (minutes) are rejected as outliers
        /// (e.g. a forgotten tap, going back to bed).
        var plausible: ClosedRange<Double> = 3...240
        /// The largest decrease applied in one recommendation (increases are never limited:
        /// being late is worse than waking early).
        var maxDecreasePerStep: Int = 10
        /// Recommendations are rounded up to this step.
        var stepMinutes: Int = 5
    }

    var configuration: Configuration
    private(set) var prep: EWMAStatistic
    private(set) var walk: EWMAStatistic
    /// Observations rejected as implausible.
    private(set) var rejectedCount: Int = 0

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
        self.prep = EWMAStatistic(alpha: configuration.alpha)
        self.walk = EWMAStatistic(alpha: configuration.alpha)
    }

    /// Folds in one morning. Returns false when the prep time was missing or implausible.
    @discardableResult
    mutating func record(_ observation: CommuteObservation) -> Bool {
        if let w = observation.walkMinutes, configuration.plausible.contains(w) {
            walk.add(w)
        }
        guard let p = observation.prepMinutes else { return false }
        guard configuration.plausible.contains(p) else {
            rejectedCount += 1
            return false
        }
        prep.add(p)
        return true
    }

    /// Learned walking time (home → platform) rounded up to a minute, once enough samples exist.
    var learnedWalkMinutes: Int? {
        guard walk.count >= configuration.minimumSamples else { return nil }
        return Int(walk.mean.rounded(.up))
    }

    /// Recommends `prepMinutes` given the plan's current value.
    func recommendation(current: Int) -> PrepRecommendation {
        let config = configuration
        guard prep.count >= config.minimumSamples else {
            let remaining = config.minimumSamples - prep.count
            return PrepRecommendation(minutes: current, changed: false,
                                      reason: "Learning your routine: \(remaining) more \(remaining == 1 ? "morning" : "mornings") before suggesting a prep time.")
        }

        let quantile = prep.upperQuantile(k: config.k, minimumSD: config.minimumSD)
        let step = max(1, config.stepMinutes)
        var target = Int((quantile / Double(step)).rounded(.up)) * step
        target = min(max(target, config.bounds.lowerBound), config.bounds.upperBound)
        if target < current {
            target = max(target, current - max(0, config.maxDecreasePerStep))
        }

        let typical = Int(prep.mean.rounded())
        guard target != current else {
            return PrepRecommendation(minutes: current, changed: false,
                                      reason: "Your \(current) min prep time fits your mornings (typically \(typical) min).")
        }
        let direction = target > current ? "more" : "less"
        return PrepRecommendation(minutes: target, changed: true,
                                  reason: "You typically need \(typical) min from alarm to platform, so \(target) min (\(direction) than now) covers 95% of mornings.")
    }
}
