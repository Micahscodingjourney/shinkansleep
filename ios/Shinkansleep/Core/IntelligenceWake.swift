//
//  IntelligenceWake.swift
//  Shinkansleep — Core
//
//  Smart wake and commute learning (docs/AI.md sections 8.1, 8.2, 8.4).
//
//  - `WakeEnvelope`: the hard safety window. Nothing here can ring later than the
//    deterministic `WakePlanner` time or earlier than 20 min before it.
//  - `LightSleepProfile`: a per-user Beta-Bernoulli prior over "light sleep or awake" by
//    minutes since sleep onset, learned from past nights (HealthKit writes stages after the
//    night, so we learn from history instead of pretending to detect stages in real time).
//  - `SmartWakePlanner`: envelope + profile + `LinearThompsonBandit` → a `SmartWakeChoice`
//    that `WakePlanner.decide(..., context:)` already knows how to apply (earlier only).
//  - `PrepTimeEstimate`: Normal-Inverse-Gamma posterior over log prep minutes on top of
//    `CommuteLearner`, used only to *suggest* a prep time.
//

import Foundation

// MARK: - Safety envelope

struct WakeEnvelope: Sendable, Equatable {
    /// The `WakePlanner` decision time. Never later.
    let latest: Date
    let earliest: Date

    /// Window settings offered to the user.
    static let windowChoices = [0, 10, 15, 20]
    static let maxWindowMinutes = 20

    /// nil (no smart wake: ring at `decision.wakeAt`) for no data, stale data, suspension or a
    /// zero window. earliest = max(wakeAt − window, normalWake − window), window ≤ 20 min.
    static func make(decision: WakeDecision, normalWake: Date, windowMinutes: Int) -> WakeEnvelope? {
        switch decision.reason {
        case .noData, .stale, .suspended: return nil
        case .onTime, .delayed, .belowThreshold, .capped: break
        }
        let window = min(maxWindowMinutes, max(0, windowMinutes))
        guard window > 0 else { return nil }
        let span = TimeInterval(window * 60)
        let earliest = max(decision.wakeAt.addingTimeInterval(-span), normalWake.addingTimeInterval(-span))
        guard earliest <= decision.wakeAt else { return nil }
        return WakeEnvelope(latest: decision.wakeAt, earliest: earliest)
    }

    func contains(_ date: Date) -> Bool { date >= earliest && date <= latest }

    /// `date` moved into the envelope.
    func clamp(_ date: Date) -> Date { min(latest, max(earliest, date)) }
}

// MARK: - Light-sleep profile

struct BetaCounts: Codable, Sendable, Equatable {
    var light: Double
    var deep: Double

    static let prior = BetaCounts(light: 2, deep: 2)

    /// Posterior mean of P(light).
    var mean: Double { light / max(1e-9, light + deep) }
}

/// P(light sleep or awake) by minutes since sleep onset, 5-minute bins over 0...600 min.
struct LightSleepProfile: Codable, Sendable, Equatable {
    static let binMinutes = 5
    static let horizonMinutes = 600
    static var binCount: Int { horizonMinutes / binMinutes }

    var bins: [BetaCounts]
    var nights: Int

    init() {
        bins = Array(repeating: .prior, count: Self.binCount)
        nights = 0
    }

    /// First moment of sleep (first non-awake sample).
    static func onset(of night: [SleepStageSample]) -> Date? {
        night.filter { $0.stage != .awake && $0.end > $0.start }.map(\.start).min()
    }

    /// Adds one night. Awake, core and REM count as light (easy to wake from); deep counts
    /// against. Each sample adds (overlap minutes / 5) to every bin it covers.
    mutating func add(night: [SleepStageSample], onset: Date) {
        var added = false
        for sample in night where sample.end > sample.start {
            let start = sample.start.timeIntervalSince(onset) / 60
            let end = sample.end.timeIntervalSince(onset) / 60
            guard end > 0, start < Double(Self.horizonMinutes) else { continue }
            let first = max(0, Int(start) / Self.binMinutes)
            let last = min(Self.binCount - 1, Int(max(0, end - 0.0001)) / Self.binMinutes)
            guard first <= last else { continue }
            for bin in first...last {
                let binStart = Double(bin * Self.binMinutes)
                let overlap = min(end, binStart + Double(Self.binMinutes)) - max(start, binStart)
                guard overlap > 0 else { continue }
                let weight = overlap / Double(Self.binMinutes)
                if sample.stage == .deep { bins[bin].deep += weight } else { bins[bin].light += weight }
                added = true
            }
        }
        if added { nights += 1 }
    }

    /// Posterior mean for the bin containing `minutesSinceOnset` (0.5 outside the horizon).
    func pLight(minutesSinceOnset: Int) -> Double {
        guard minutesSinceOnset >= 0, minutesSinceOnset < Self.horizonMinutes else { return 0.5 }
        return bins[minutesSinceOnset / Self.binMinutes].mean
    }

    /// Averages `pLight` over onset ± `uncertaintyMinutes` (step 5) to account for not
    /// knowing tonight's exact onset.
    func pLight(at date: Date, onset: Date, uncertaintyMinutes: Int = 20) -> Double {
        let base = Int((date.timeIntervalSince(onset) / 60).rounded())
        let spread = max(0, uncertaintyMinutes)
        let offsets = stride(from: -spread, through: spread, by: Self.binMinutes)
        let values = offsets.map { pLight(minutesSinceOnset: base + $0) }
        return values.isEmpty ? pLight(minutesSinceOnset: base) : values.reduce(0, +) / Double(values.count)
    }
}

enum SleepOnsetEstimator {
    /// Median onset of the last 14 nights of the same type (weekday or weekend morning) as
    /// `wakeDay`, placed on the night before `wakeDay`. Falls back to all nights when fewer
    /// than 3 match. nil without history.
    static func estimate(onsets: [Date], wakeDay: Date, calendar: Calendar) -> Date? {
        func morning(of onset: Date) -> Date { calendar.startOfDay(for: onset.addingTimeInterval(12 * 3600)) }
        func isWeekend(_ day: Date) -> Bool { calendar.isDateInWeekend(day) }
        let targetWeekend = isWeekend(calendar.startOfDay(for: wakeDay))
        let sorted = onsets.sorted()
        var pool = sorted.filter { isWeekend(morning(of: $0)) == targetWeekend }.suffix(14)
        if pool.count < 3 { pool = sorted.suffix(14) }
        guard !pool.isEmpty else { return nil }
        let offsets = pool.map { $0.timeIntervalSince(morning(of: $0)) }.sorted()
        let middle = offsets.count / 2
        let upper: TimeInterval = offsets[middle]
        let lower: TimeInterval = offsets[max(0, middle - 1)]
        let median: TimeInterval = offsets.count % 2 == 1 ? upper : (lower + upper) / 2
        return calendar.startOfDay(for: wakeDay).addingTimeInterval(median)
    }
}

// MARK: - Smart wake planner

/// Everything a smart-wake morning decided, kept so the reward can be attributed later.
struct SmartWakePlan: Codable, Sendable, Equatable {
    var arm: WakeArm
    var wakeAt: Date
    /// Features of the chosen arm (the bandit is updated with exactly these).
    var features: [Double]
    var pLight: Double?
    /// One sentence for the ring-time card.
    var reason: String
}

enum SmartWakePlanner {
    /// Picks the ring time inside the envelope. Returns nil when smart wake does not apply
    /// (no envelope); a plan with `arm == .offset0` means "ring at the decided time".
    static func plan<R: RandomNumberGenerator>(decision: WakeDecision, normalWake: Date, windowMinutes: Int,
                                              profile: LightSleepProfile, onset: Date?, isWeekend: Bool,
                                              sleptHoursLastNight: Double?, bandit: LinearThompsonBandit,
                                              japanese: Bool = false, rng: inout R) -> SmartWakePlan? {
        guard let envelope = WakeEnvelope.make(decision: decision, normalWake: normalWake, windowMinutes: windowMinutes) else {
            return nil
        }
        var pLight: [WakeArm: Double] = [:]
        for arm in WakeArm.allCases {
            let ring = envelope.latest.addingTimeInterval(TimeInterval(-arm.minutes * 60))
            pLight[arm] = onset.map { profile.pLight(at: ring, onset: $0) } ?? 0.5
        }
        let context = BanditContext(isWeekend: isWeekend, extraSleepMinutes: decision.extraSleepMinutes,
                                    sleptHoursLastNight: sleptHoursLastNight, pLightAtArm: pLight)
        let choice = WakeBanditPolicy.chooseDetailed(context: context, envelope: envelope, bandit: bandit, rng: &rng)
        return SmartWakePlan(arm: choice.arm, wakeAt: choice.wakeAt, features: context.features(for: choice.arm),
                             pLight: choice.pLight, reason: explanation(arm: choice.arm, pLight: choice.pLight, japanese: japanese))
    }

    /// "Rang 10 min early: you're usually in light sleep then."
    static func explanation(arm: WakeArm, pLight: Double?, japanese: Bool) -> String {
        guard arm != .offset0 else {
            return japanese ? "決まった時刻に鳴りました。" : "Rang at the planned time."
        }
        let likely = (pLight ?? 0.5) >= 0.6
        if japanese {
            return likely ? "\(arm.minutes)分早く鳴りました。この時間はたいてい眠りが浅いためです。"
                          : "\(arm.minutes)分早く鳴りました。あなたに合う起床時刻を学習中です。"
        }
        return likely ? "Rang \(arm.minutes) min early: you're usually in light sleep then."
                      : "Rang \(arm.minutes) min early while learning your best wake moment."
    }

    /// The plan as Core's smart-wake input for `WakePlanner.decide(..., context:)`
    /// (nil for offset 0: nothing to change).
    static func smartWakeChoice(_ plan: SmartWakePlan) -> SmartWakeChoice? {
        guard plan.arm != .offset0 else { return nil }
        return SmartWakeChoice(wakeAt: plan.wakeAt, kind: .lightSleep, reason: plan.reason)
    }
}

// MARK: - Prep time (Bayesian, suggestion only)

/// Normal-Inverse-Gamma posterior over log(prep minutes).
struct PrepTimeEstimate: Codable, Sendable, Equatable {
    var mu: Double
    var kappa: Double
    var alpha: Double
    var beta: Double
    var count: Int

    /// Prior centred on the stated prep time: kappa = 3 pseudo-mornings, alpha = 3, and
    /// prior expected variance of log minutes 0.25² (about ±25%).
    init(statedPrepMinutes: Int) {
        mu = log(Double(max(5, statedPrepMinutes)))
        kappa = 3
        alpha = 3
        beta = 2 * 0.25 * 0.25
        count = 0
    }

    init(mu: Double, kappa: Double, alpha: Double, beta: Double, count: Int = 0) {
        self.mu = mu
        self.kappa = kappa
        self.alpha = alpha
        self.beta = beta
        self.count = count
    }

    /// Conjugate update with one observation.
    mutating func add(observedMinutes: Double) {
        guard observedMinutes.isFinite, observedMinutes > 0 else { return }
        let x: Double = log(observedMinutes)
        let newKappa: Double = kappa + 1
        let deviation: Double = x - mu
        let spread: Double = kappa * deviation * deviation
        beta += spread / (2 * newKappa)
        let weighted: Double = kappa * mu + x
        mu = weighted / newKappa
        kappa = newKappa
        alpha += 0.5
        count += 1
    }

    /// Posterior predictive scale (Student-t with 2·alpha degrees of freedom, log space).
    var predictiveScale: Double {
        let numerator: Double = beta * (kappa + 1)
        let denominator: Double = alpha * kappa
        return (numerator / denominator).squareRoot()
    }

    /// Posterior predictive quantile in minutes.
    func quantile(_ q: Double) -> Double {
        let clamped: Double = min(0.999999, max(0.000001, q))
        let t: Double = StudentT.quantile(clamped, degreesOfFreedom: 2 * alpha)
        let logValue: Double = mu + t * predictiveScale
        return exp(logValue)
    }

    /// A suggestion when there are at least 7 mornings and the p90 differs from the current
    /// prep time by at least 5 min. Uses p90 in both directions (conservative: less prep
    /// means more sleep and less margin). Rounded up to 5 min.
    func suggestion(currentPrepMinutes: Int, minimumObservations: Int = 7, minimumDifference: Int = 5) -> PrepSuggestion? {
        guard count >= minimumObservations else { return nil }
        let p90 = quantile(0.9)
        let rounded = Int((p90 / 5).rounded(.up)) * 5
        guard abs(rounded - currentPrepMinutes) >= minimumDifference else { return nil }
        return PrepSuggestion(minutes: rounded, current: currentPrepMinutes,
                              message: "Your mornings take about \(rounded) min; update prep time?")
    }
}

struct PrepSuggestion: Sendable, Equatable {
    var minutes: Int
    var current: Int
    var message: String
}

/// `CommuteLearner` (deterministic, from the Core agent) plus the Bayesian estimate, fed the
/// same accepted observations.
struct CommuteIntelligence: Codable, Sendable, Equatable {
    var learner: CommuteLearner
    var estimate: PrepTimeEstimate

    init(statedPrepMinutes: Int) {
        learner = CommuteLearner()
        estimate = PrepTimeEstimate(statedPrepMinutes: statedPrepMinutes)
    }

    /// Records a morning; the estimate only sees observations the learner accepted
    /// (same outlier rejection).
    @discardableResult
    mutating func record(_ observation: CommuteObservation) -> Bool {
        guard learner.record(observation), let prep = observation.prepMinutes else { return false }
        estimate.add(observedMinutes: prep)
        return true
    }
}

// MARK: - Student-t

enum StudentT {
    /// CDF via the regularized incomplete beta function.
    static func cdf(_ t: Double, degreesOfFreedom nu: Double) -> Double {
        let x = nu / (nu + t * t)
        let tail = 0.5 * regularizedIncompleteBeta(x, a: nu / 2, b: 0.5)
        return t >= 0 ? 1 - tail : tail
    }

    /// Inverse CDF by bisection (monotone, 200 steps on [-1e4, 1e4]).
    static func quantile(_ p: Double, degreesOfFreedom nu: Double) -> Double {
        if p == 0.5 { return 0 }
        var lo = -1e4, hi = 1e4
        for _ in 0..<200 {
            let mid = (lo + hi) / 2
            if cdf(mid, degreesOfFreedom: nu) < p { lo = mid } else { hi = mid }
        }
        return (lo + hi) / 2
    }

    /// I_x(a, b) with the Lentz continued fraction (Numerical Recipes `betai`).
    static func regularizedIncompleteBeta(_ x: Double, a: Double, b: Double) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        let lnBeta: Double = lgamma(a + b) - lgamma(a) - lgamma(b)
        let lnPowers: Double = a * log(x) + b * log(1 - x)
        let lnFront: Double = lnBeta + lnPowers
        let front = exp(lnFront)
        let split: Double = (a + 1) / (a + b + 2)
        if x < split {
            let fraction: Double = continuedFraction(x, a: a, b: b)
            return front * fraction / a
        }
        let fraction: Double = continuedFraction(1 - x, a: b, b: a)
        return 1 - front * fraction / b
    }

    private static func continuedFraction(_ x: Double, a: Double, b: Double) -> Double {
        let tiny = 1e-300
        var c = 1.0
        let firstTerm: Double = (a + b) * x / (a + 1)
        var d: Double = 1 - firstTerm
        if abs(d) < tiny { d = tiny }
        d = 1 / d
        var h = d
        for step in 1...300 {
            let m = Double(step)
            let m2 = 2 * m
            let evenDenominator: Double = (a + m2 - 1) * (a + m2)
            var aa: Double = m * (b - m) * x / evenDenominator
            d = 1 + aa * d
            if abs(d) < tiny { d = tiny }
            c = 1 + aa / c
            if abs(c) < tiny { c = tiny }
            d = 1 / d
            h *= d * c
            let oddNumerator: Double = -(a + m) * (a + b + m) * x
            let oddDenominator: Double = (a + m2) * (a + m2 + 1)
            aa = oddNumerator / oddDenominator
            d = 1 + aa * d
            if abs(d) < tiny { d = tiny }
            c = 1 + aa / c
            if abs(c) < tiny { c = tiny }
            d = 1 / d
            let delta = d * c
            h *= delta
            if abs(delta - 1) < 1e-15 { break }
        }
        return h
    }
}
