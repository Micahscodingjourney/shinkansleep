//
//  IntelligenceBandit.swift
//  Shinkansleep — Core
//
//  Contextual linear Thompson sampling over small *earlier-only* wake offsets
//  (docs/AI.md section 8.3). Bayesian linear regression with a Gaussian prior centred on
//  "ring at the decided time"; Sherman-Morrison keeps the inverse precision current in
//  O(d^2) per update; a Cholesky factor of the posterior covariance draws one weight vector
//  per morning (true Thompson sampling: the same draw scores every arm).
//
//  Safety: `WakeBanditPolicy.choose` removes every arm outside `WakeEnvelope` before
//  sampling, so the alarm can only ring between `envelope.earliest` and `envelope.latest`
//  (= the deterministic WakePlanner time, never later).
//
//  Names: AI.md calls the context and outcome `WakeContext`/`WakeOutcome`; Core already has
//  both (CalendarGuard.swift, Outcomes.swift), so here they are `BanditContext` and
//  `BanditOutcome`.
//

import Foundation

// MARK: - Arms and context

/// Minutes earlier than `envelope.latest`.
enum WakeArm: Int, Codable, Sendable, CaseIterable, CodingKeyRepresentable {
    case offset0 = 0, minus5 = 5, minus10 = 10, minus15 = 15, minus20 = 20

    var minutes: Int { rawValue }
}

struct BanditContext: Sendable, Equatable {
    var isWeekend: Bool
    var extraSleepMinutes: Int
    var sleptHoursLastNight: Double?
    /// P(light sleep or awake) at each arm's ring time, from `LightSleepProfile`.
    var pLightAtArm: [WakeArm: Double]

    static let dimension = 6
    /// Hours of sleep considered enough; the deficit feature is measured from it.
    static let targetSleepHours = 7.5

    /// d = 6: bias, pLight at the arm, extra sleep / 30, sleep deficit (h / 2, capped at 1),
    /// weekend, arm minutes / 20.
    func features(for arm: WakeArm) -> [Double] {
        let deficit = sleptHoursLastNight.map { min(1, max(0, Self.targetSleepHours - $0) / 2) } ?? 0
        return [
            1,
            min(1, max(0, pLightAtArm[arm] ?? 0.5)),
            Double(max(0, extraSleepMinutes)) / 30,
            deficit,
            isWeekend ? 1 : 0,
            Double(arm.minutes) / 20,
        ]
    }
}

// MARK: - Model

/// Bayesian linear regression r = θ·x + ε, ε ~ N(0, noise²), prior θ ~ N(m0, noise²/λ · I).
/// `A` is the precision (λI + Σ x xᵀ), `Ainv` its inverse, `b` = λ m0 + Σ r x, all row-major.
struct LinearThompsonBandit: Codable, Sendable, Equatable {
    var d: Int
    var A: [Double]
    var Ainv: [Double]
    var b: [Double]
    var noise: Double
    var updates: Int

    init(d: Int, priorMean: [Double], priorPrecision: Double = 4, noise: Double = 0.5) {
        precondition(priorMean.count == d && d > 0)
        let lambda = max(1e-6, priorPrecision)
        self.d = d
        var identity = [Double](repeating: 0, count: d * d)
        var inverse = [Double](repeating: 0, count: d * d)
        for i in 0..<d {
            identity[i * d + i] = lambda
            inverse[i * d + i] = 1 / lambda
        }
        self.A = identity
        self.Ainv = inverse
        self.b = priorMean.map { $0 * lambda }
        self.noise = noise
        self.updates = 0
    }

    /// The wake bandit's prior: zero reward for every arm plus a small penalty per minute
    /// earlier, so it starts by ringing at the deterministic time and moves only on evidence.
    static func wakeDefault() -> LinearThompsonBandit {
        LinearThompsonBandit(d: BanditContext.dimension, priorMean: [0, 0, 0, 0, 0, -0.15], priorPrecision: 4, noise: 0.5)
    }

    /// Posterior mean Ainv · b.
    var mean: [Double] {
        var result = [Double](repeating: 0, count: d)
        for i in 0..<d { for j in 0..<d { result[i] += Ainv[i * d + j] * b[j] } }
        return result
    }

    /// Expected reward under the posterior mean.
    func predict(x: [Double]) -> Double {
        Self.dot(mean, x)
    }

    /// Adds one observation (A += x xᵀ, Sherman-Morrison on Ainv, b += r x).
    mutating func update(x: [Double], reward: Double) {
        guard x.count == d, reward.isFinite, x.allSatisfy(\.isFinite) else { return }
        for i in 0..<d { for j in 0..<d { A[i * d + j] += x[i] * x[j] } }
        var v = [Double](repeating: 0, count: d)
        for i in 0..<d { for j in 0..<d { v[i] += Ainv[i * d + j] * x[j] } }
        var quadratic = 0.0
        for i in 0..<d { quadratic += x[i] * v[i] }
        let denominator = 1 + quadratic
        for i in 0..<d { for j in 0..<d { Ainv[i * d + j] -= v[i] * v[j] / denominator } }
        for i in 0..<d { b[i] += reward * x[i] }
        updates += 1
    }

    /// One posterior draw θ = mean + noise · L z with L Lᵀ = Ainv.
    func sampleTheta<R: RandomNumberGenerator>(using rng: inout R) -> [Double] {
        let m = mean
        guard let L = Self.cholesky(Ainv, d) else { return m }
        let z = (0..<d).map { _ in Self.standardNormal(using: &rng) }
        var theta = m
        for i in 0..<d {
            var correlated = 0.0
            for k in 0...i { correlated += L[i * d + k] * z[k] }
            theta[i] += noise * correlated
        }
        return theta
    }

    /// A sampled reward for one feature vector (AI.md signature; the policy uses
    /// `sampleTheta` once per decision instead).
    func sample<R: RandomNumberGenerator>(x: [Double], using rng: inout R) -> Double {
        Self.dot(sampleTheta(using: &rng), x)
    }

    static func dot(_ a: [Double], _ b: [Double]) -> Double {
        var sum = 0.0
        for i in 0..<min(a.count, b.count) { sum += a[i] * b[i] }
        return sum
    }

    /// Lower-triangular Cholesky factor of a symmetric positive-definite matrix (with a
    /// small jitter for round-off), or nil.
    static func cholesky(_ m: [Double], _ n: Int) -> [Double]? {
        var L = [Double](repeating: 0, count: n * n)
        for i in 0..<n {
            for j in 0...i {
                var sum = m[i * n + j] + (i == j ? 1e-10 : 0)
                for k in 0..<j { sum -= L[i * n + k] * L[j * n + k] }
                if i == j {
                    guard sum > 0 else { return nil }
                    L[i * n + i] = sum.squareRoot()
                } else {
                    L[i * n + j] = sum / L[j * n + j]
                }
            }
        }
        return L
    }

    /// Box-Muller.
    static func standardNormal<R: RandomNumberGenerator>(using rng: inout R) -> Double {
        let u1 = Double.random(in: Double.ulpOfOne..<1, using: &rng)
        let u2 = Double.random(in: 0..<1, using: &rng)
        let radius: Double = (-2 * log(u1)).squareRoot()
        let angle: Double = 2 * Double.pi * u2
        return radius * cos(angle)
    }
}

// MARK: - Policy

/// What the policy picked, with the facts for its one-sentence explanation.
struct BanditChoice: Sendable, Equatable {
    var arm: WakeArm
    var wakeAt: Date
    /// Arms that were inside the envelope.
    var eligible: [WakeArm]
    var pLight: Double?
}

enum WakeBanditPolicy {
    /// Thompson sampling restricted to arms inside the envelope (ties go to the later ring).
    static func choose<R: RandomNumberGenerator>(context: BanditContext, envelope: WakeEnvelope,
                                                 bandit: LinearThompsonBandit, rng: inout R) -> (arm: WakeArm, wakeAt: Date) {
        let choice = chooseDetailed(context: context, envelope: envelope, bandit: bandit, rng: &rng)
        return (choice.arm, choice.wakeAt)
    }

    static func chooseDetailed<R: RandomNumberGenerator>(context: BanditContext, envelope: WakeEnvelope,
                                                         bandit: LinearThompsonBandit, rng: inout R) -> BanditChoice {
        let eligible = WakeArm.allCases.filter { envelope.contains(envelope.latest.addingTimeInterval(TimeInterval(-$0.minutes * 60))) }
        guard !eligible.isEmpty else {
            return BanditChoice(arm: .offset0, wakeAt: envelope.latest, eligible: [], pLight: nil)
        }
        let theta = bandit.sampleTheta(using: &rng)
        var best = eligible[0]
        var bestScore = -Double.infinity
        for arm in eligible {
            let score = LinearThompsonBandit.dot(theta, context.features(for: arm))
            if score > bestScore { best = arm; bestScore = score }
        }
        return BanditChoice(arm: best, wakeAt: envelope.latest.addingTimeInterval(TimeInterval(-best.minutes * 60)),
                            eligible: eligible, pLight: context.pLightAtArm[best])
    }
}

// MARK: - Reward

/// What happened after a bandit-chosen ring.
struct BanditOutcome: Codable, Sendable, Equatable {
    /// 1...5 from the check-in (the 3-face check-in maps to 1, 3, 5); nil if skipped.
    var mood: Int?
    var snoozes: Int
    /// Minutes between ring and dismissal.
    var dismissedLateBy: Int
    var caughtTrain: Bool?

    init(mood: Int? = nil, snoozes: Int = 0, dismissedLateBy: Int = 0, caughtTrain: Bool? = nil) {
        self.mood = mood
        self.snoozes = snoozes
        self.dismissedLateBy = dismissedLateBy
        self.caughtTrain = caughtTrain
    }
}

enum WakeReward {
    /// (mood − 3)/2 − 0.3·min(snoozes, 3) − 1 if the train was missed; nil (no update) when
    /// there is neither a mood nor a snooze.
    static func score(_ o: BanditOutcome) -> Double? {
        guard o.mood != nil || o.snoozes > 0 || o.caughtTrain == false else { return nil }
        var reward = 0.0
        if let mood = o.mood { reward += Double(min(5, max(1, mood)) - 3) / 2 }
        reward -= 0.3 * Double(min(max(0, o.snoozes), 3))
        if o.caughtTrain == false { reward -= 1 }
        return reward
    }
}

/// A small seeded generator (SplitMix64) so choices are reproducible in tests and per morning.
struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
