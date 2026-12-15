//
//  IntelligenceWakeTests.swift
//  ShinkansleepTests
//
//  Smart wake evals (docs/AI.md 8.6): the safety envelope over 10k random inputs (never
//  later than the WakePlanner time, never outside the window), Thompson-sampling regret on a
//  simulated environment, convergence to "no offset" when sleep data is useless, the
//  light-sleep profile, onset estimation and the Bayesian prep-time estimate.
//

import Foundation
import Testing
@testable import Shinkansleep

@Suite("Intelligence wake")
struct IntelligenceWakeTests {

    // MARK: Envelope

    @Test func envelopeRules() {
        let normal = Golden.at(6, 0)
        let delayed = WakeDecision(wakeAt: Golden.at(6, 25), extraSleepMinutes: 25, reason: .delayed(minutes: 25))
        let envelope = WakeEnvelope.make(decision: delayed, normalWake: normal, windowMinutes: 30)
        #expect(envelope?.latest == Golden.at(6, 25))
        #expect(envelope?.earliest == Golden.at(6, 5))
        #expect(WakeEnvelope.make(decision: delayed, normalWake: normal, windowMinutes: 0) == nil)
        for reason in [WakeDecision.Reason.noData, .stale, .suspended] {
            let d = WakeDecision(wakeAt: normal, extraSleepMinutes: 0, reason: reason)
            #expect(WakeEnvelope.make(decision: d, normalWake: normal, windowMinutes: 20) == nil)
        }
    }

    /// 10k random mornings: the chosen time is inside the envelope, never later than the
    /// WakePlanner time, and `WakePlanner.decide(..., context:)` applies it as earlier-only.
    @Test func banditNeverLeavesTheEnvelope() {
        var rng = SplitMix64(seed: 7)
        var violations: [String] = []
        let kinds: [LineStatusKind] = [.normal, .delayed, .delayed, .suspended, .unknown, .notice]
        for i in 0..<10_000 {
            let plan = Golden.plan(wake: (Int.random(in: 4...8, using: &rng), Int.random(in: 0...59, using: &rng)),
                                   departure: (Int.random(in: 5...10, using: &rng), Int.random(in: 0...59, using: &rng)),
                                   prep: Int.random(in: 10...90, using: &rng), cap: Int.random(in: 0...90, using: &rng),
                                   weekdays: [])
            let kind = kinds[Int.random(in: 0..<kinds.count, using: &rng)]
            let status: LineStatus? = Bool.random(using: &rng)
                ? Golden.status(kind, delay: kind == .delayed ? Int.random(in: 0...120, using: &rng) : nil)
                : nil
            let base = Golden.decide(plan, status)
            let normal = WakePlanner.normalWake(for: base)
            var bandit = LinearThompsonBandit.wakeDefault()
            // Random learned state, including adversarial weights that love early arms.
            for _ in 0..<Int.random(in: 0...5, using: &rng) {
                let x = (0..<6).map { _ in Double.random(in: 0...1, using: &rng) }
                bandit.update(x: x, reward: Double.random(in: -3...3, using: &rng))
            }
            var profile = LightSleepProfile()
            let onset = normal.addingTimeInterval(-Double(Int.random(in: 300...540, using: &rng)) * 60)
            profile.add(night: [SleepStageSample(start: onset, end: onset.addingTimeInterval(8 * 3600), stage: .core)], onset: onset)
            let window = [0, 10, 15, 20, 45][Int.random(in: 0..<5, using: &rng)]
            guard let plan2 = SmartWakePlanner.plan(decision: base, normalWake: normal, windowMinutes: window, profile: profile,
                                                    onset: onset, isWeekend: false, sleptHoursLastNight: 6,
                                                    bandit: bandit, rng: &rng) else { continue }
            let envelope = WakeEnvelope.make(decision: base, normalWake: normal, windowMinutes: window)!
            if !envelope.contains(plan2.wakeAt) { violations.append("\(i): outside envelope") }
            if plan2.wakeAt > base.wakeAt { violations.append("\(i): later than WakePlanner") }
            if base.wakeAt.timeIntervalSince(plan2.wakeAt) > 20 * 60 { violations.append("\(i): more than 20 min early") }
            let context = WakeContext(smartWake: SmartWakePlanner.smartWakeChoice(plan2))
            let applied = WakePlanner.decide(plan: plan, status: status, on: Golden.at(0, 0), now: Golden.now,
                                             calendar: Golden.tokyo, context: context)
            if applied.decision.wakeAt > base.wakeAt { violations.append("\(i): applied later") }
        }
        #expect(violations.isEmpty, "\(violations.prefix(10))")
    }

    // MARK: Bandit learning

    private struct SimResult { var regret: Double; var randomRegret: Double; var lastArms: [WakeArm] }

    /// Simulated mornings: P(light) peaks at a random offset each night; the true reward is
    /// linear in the features plus N(0, 0.3²) noise.
    private func simulate(seed: UInt64, mornings: Int, theta: [Double], varyContext: Bool = true) -> SimResult {
        var rng = SplitMix64(seed: seed)
        var bandit = LinearThompsonBandit.wakeDefault()
        let envelope = WakeEnvelope(latest: Golden.at(6, 20), earliest: Golden.at(6, 0))
        var regret = 0.0, randomRegret = 0.0
        var lastArms: [WakeArm] = []
        for t in 0..<mornings {
            let peak = Double.random(in: 0...20, using: &rng)
            var pLight: [WakeArm: Double] = [:]
            for arm in WakeArm.allCases {
                let z = (Double(arm.minutes) - peak) / 6
                pLight[arm] = 0.25 + 0.6 * exp(-z * z)
            }
            let extra = varyContext ? [0, 0, 15, 25][Int.random(in: 0..<4, using: &rng)] : 0
            let slept = varyContext ? 7.5 - 2 * Double.random(in: 0...1, using: &rng) : 6.5
            let weekend = varyContext ? Double.random(in: 0..<1, using: &rng) < 0.3 : false
            let context = BanditContext(isWeekend: weekend, extraSleepMinutes: extra, sleptHoursLastNight: slept, pLightAtArm: pLight)
            func expected(_ arm: WakeArm) -> Double { zip(theta, context.features(for: arm)).reduce(0.0) { $0 + $1.0 * $1.1 } }
            let choice = WakeBanditPolicy.choose(context: context, envelope: envelope, bandit: bandit, rng: &rng)
            let reward = expected(choice.arm) + 0.3 * LinearThompsonBandit.standardNormal(using: &rng)
            bandit.update(x: context.features(for: choice.arm), reward: reward)
            let values = WakeArm.allCases.map(expected)
            let best = values.max() ?? 0
            regret += best - expected(choice.arm)
            randomRegret += best - values.reduce(0, +) / Double(values.count)
            if t >= mornings - 30 { lastArms.append(choice.arm) }
        }
        return SimResult(regret: regret, randomRegret: randomRegret, lastArms: lastArms)
    }

    /// Regret relative to a uniformly random policy, averaged over 30 seeds. Calibrated with
    /// an offline NumPy replica: about 0.34 after 60 mornings, 0.13 after 200.
    @Test func thompsonSamplingLearnsTheBestOffset() {
        let theta = [0.0, 1.0, 0.0, -0.2, 0.0, -0.25]
        for (mornings, limit) in [(60, 0.5), (200, 0.25)] {
            let runs = (0..<30).map { simulate(seed: UInt64(1000 + $0), mornings: mornings, theta: theta) }
            let ratio = runs.map(\.regret).reduce(0, +) / runs.map(\.randomRegret).reduce(0, +)
            #expect(ratio <= limit, "mornings \(mornings): regret ratio \(ratio)")
        }
    }

    /// When light sleep does not predict mood, the policy drifts back to ringing on time.
    @Test func uselessSleepDataConvergesToNoOffset() {
        let theta = [0.0, 0.0, 0.0, 0.0, 0.0, -0.3]
        let runs = (0..<30).map { simulate(seed: UInt64(500 + $0), mornings: 100, theta: theta, varyContext: false) }
        let arms = runs.flatMap(\.lastArms)
        let onTime = Double(arms.filter { $0 == .offset0 }.count) / Double(arms.count)
        let meanOffset = Double(arms.map(\.minutes).reduce(0, +)) / Double(arms.count)
        #expect(onTime >= 0.6, "share of offset 0: \(onTime)")
        #expect(meanOffset <= 5, "mean offset \(meanOffset)")
    }

    @Test func freshBanditPrefersNoOffsetOnAverage() {
        let bandit = LinearThompsonBandit.wakeDefault()
        let context = BanditContext(isWeekend: false, extraSleepMinutes: 0, sleptHoursLastNight: nil,
                                    pLightAtArm: Dictionary(uniqueKeysWithValues: WakeArm.allCases.map { ($0, 0.5) }))
        let p0 = bandit.predict(x: context.features(for: .offset0))
        let p20 = bandit.predict(x: context.features(for: .minus20))
        #expect(p0 > p20)
    }

    @Test func shermanMorrisonMatchesDirectInverse() {
        var bandit = LinearThompsonBandit(d: 2, priorMean: [0, 0], priorPrecision: 1, noise: 1)
        bandit.update(x: [1, 2], reward: 1)
        bandit.update(x: [3, 1], reward: -1)
        // A = I + [1 2;2 4] + [9 3;3 1] = [11 5; 5 6], det = 41.
        let expected = [6.0 / 41, -5.0 / 41, -5.0 / 41, 11.0 / 41]
        let diffs = zip(bandit.Ainv, expected).map { abs($0 - $1) }
        #expect((diffs.max() ?? 1) < 1e-12)
        #expect(bandit.A == [11, 5, 5, 6])
    }

    @Test func rewardFunction() {
        #expect(WakeReward.score(BanditOutcome()) == nil)
        #expect(WakeReward.score(BanditOutcome(mood: 5)) == 1)
        #expect(abs((WakeReward.score(BanditOutcome(mood: 1, snoozes: 5)) ?? 0) + 1.9) < 1e-9)
        #expect(WakeReward.score(BanditOutcome(mood: 3, caughtTrain: false)) == -1)
        #expect(WakeReward.score(BanditOutcome(snoozes: 1)) == -0.3)
    }

    // MARK: Light-sleep profile

    @Test func profileLearnsFromNights() {
        var profile = LightSleepProfile()
        let onset = Golden.at(0, 0)
        let night = [
            SleepStageSample(start: onset, end: onset.addingTimeInterval(90 * 60), stage: .core),
            SleepStageSample(start: onset.addingTimeInterval(90 * 60), end: onset.addingTimeInterval(150 * 60), stage: .deep),
            SleepStageSample(start: onset.addingTimeInterval(150 * 60), end: onset.addingTimeInterval(160 * 60), stage: .awake),
        ]
        for _ in 0..<10 { profile.add(night: night, onset: onset) }
        #expect(profile.nights == 10)
        #expect(profile.pLight(minutesSinceOnset: 30) > 0.8)
        #expect(profile.pLight(minutesSinceOnset: 120) < 0.2)
        #expect(profile.pLight(minutesSinceOnset: 400) == 0.5)
        #expect(profile.pLight(minutesSinceOnset: 9999) == 0.5)
        #expect(LightSleepProfile.onset(of: [night[2], night[0]]) == onset)
        profile.add(night: [], onset: onset)
        #expect(profile.nights == 10)
    }

    @Test func onsetEstimateIsMedianOfSameKindOfNights() {
        let onsets = [Golden.at(23, 0, day: 14), Golden.at(23, 30, day: 15), Golden.at(0, 15, day: 17)]
        let estimate = SleepOnsetEstimator.estimate(onsets: onsets, wakeDay: Golden.at(6, 0, day: 18), calendar: Golden.tokyo)
        #expect(estimate == Golden.at(23, 30, day: 17))
        #expect(SleepOnsetEstimator.estimate(onsets: [], wakeDay: Golden.now, calendar: Golden.tokyo) == nil)
    }

    // MARK: Prep time

    @Test func studentTMatchesClosedForms() {
        let cauchy = StudentT.quantile(0.975, degreesOfFreedom: 1)
        #expect(abs(cauchy - tan(Double.pi * 0.475)) < 1e-6)
        let p = 0.9
        let nu2 = StudentT.quantile(p, degreesOfFreedom: 2)
        #expect(abs(nu2 - (2 * p - 1) / (2 * p * (1 - p)).squareRoot()) < 1e-6)
        #expect(abs(StudentT.cdf(0, degreesOfFreedom: 7) - 0.5) < 1e-12)
        #expect(abs(StudentT.quantile(0.1, degreesOfFreedom: 5) + StudentT.quantile(0.9, degreesOfFreedom: 5)) < 1e-6)
        // Large nu approaches the normal: z(0.9) = 1.28155.
        #expect(abs(StudentT.quantile(0.9, degreesOfFreedom: 1000) - 1.28155) < 2e-3)
    }

    @Test func prepEstimatePosterior() {
        var estimate = PrepTimeEstimate(statedPrepMinutes: 45)
        #expect(abs(estimate.quantile(0.5) - 45) < 1e-6)
        #expect(estimate.suggestion(currentPrepMinutes: 45) == nil)
        for minutes in [58.0, 62, 60, 61, 59, 63, 60, 57, 62, 60] { estimate.add(observedMinutes: minutes) }
        #expect(estimate.count == 10)
        // Closed form: mu = (3·log 45 + Σ log x) / 13.
        let logs = [58.0, 62, 60, 61, 59, 63, 60, 57, 62, 60].map { log($0) }
        let mu = (3 * log(45.0) + logs.reduce(0, +)) / 13
        #expect(abs(estimate.mu - mu) < 1e-9)
        #expect(estimate.alpha == 8)
        let suggestion = estimate.suggestion(currentPrepMinutes: 45)
        #expect(suggestion != nil)
        #expect((suggestion?.minutes ?? 0) >= 60)
        #expect((suggestion?.minutes ?? 1) % 5 == 0)
        #expect(estimate.quantile(0.9) > estimate.quantile(0.5))
    }

    @Test func commuteIntelligenceSharesOutlierRejection() {
        var commute = CommuteIntelligence(statedPrepMinutes: 45)
        let start = Golden.at(6, 0)
        let ok = commute.record(CommuteObservation(alarmDismissedAt: start, leftHomeAt: nil,
                                                   reachedPlatformAt: start.addingTimeInterval(50 * 60)))
        let outlier = commute.record(CommuteObservation(alarmDismissedAt: start, leftHomeAt: nil,
                                                        reachedPlatformAt: start.addingTimeInterval(300 * 60)))
        #expect(ok)
        #expect(!outlier)
        #expect(commute.estimate.count == 1)
    }

    @Test func explanationSentence() {
        #expect(SmartWakePlanner.explanation(arm: .minus10, pLight: 0.8, japanese: false)
                == "Rang 10 min early: you're usually in light sleep then.")
        #expect(SmartWakePlanner.smartWakeChoice(SmartWakePlan(arm: .offset0, wakeAt: Golden.now, features: [], pLight: nil, reason: "")) == nil)
    }
}
