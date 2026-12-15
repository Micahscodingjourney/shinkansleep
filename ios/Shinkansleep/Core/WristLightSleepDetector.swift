//
//  WristLightSleepDetector.swift
//  Shinkansleep — Core
//
//  Real-time light-sleep detection on Apple Watch (docs/AI.md 8.5). Pure Foundation, so
//  every number here is tested on Linux; the watch only feeds it sensor epochs.
//
//  How it decides, in one paragraph: during the smart-alarm session the watch turns the
//  accelerometer and heart rate into one-minute epochs. Each epoch becomes four features,
//  all relative to *this night's* baseline (so a high resting heart rate or a restless
//  sleeper is not "always awake"):
//    1. movement z-score (log activity vs. the night's median, in robust units),
//    2. heart-rate z-score (epoch mean vs. the night's mean and SD),
//    3. heart-rate variability z-score (SD of beats-per-minute inside the epoch; heart rate
//       wanders more in light/REM sleep and wakefulness than in deep sleep),
//    4. the learned prior: logit of `LightSleepProfile.pLight` at that minute (from past
//       nights, computed on the phone and sent with the plan).
//  A logistic model `p = σ(w·x)` turns them into P(light sleep or awake). Weights start
//  hand-set (movement counts most, the prior counts as much as one strong signal) and are
//  refined on the phone from the user's own nights: HealthKit writes last night's stages
//  the next morning, which label every epoch the watch logged (self-supervised, no data
//  leaves the device). The watch buzzes after `requiredConsecutive` epochs above the
//  threshold, immediately on a clear stir, and always at the window's latest time.
//
//  Safety: the window is `WakeEnvelope` (never later than the phone's decision, at most
//  20 min earlier). The phone's AlarmKit alarm stays scheduled as the fail-safe.
//

import Foundation

// MARK: - Window

/// When the wrist may buzz. Built only from `WakeEnvelope`, so it inherits its guarantees.
struct WristWakeWindow: Codable, Sendable, Equatable {
    var earliest: Date
    var latest: Date

    /// The watch's smart-alarm session runs at most 30 minutes.
    static let maximumSessionMinutes = 30

    init(earliest: Date, latest: Date) {
        self.earliest = min(earliest, latest)
        self.latest = latest
    }

    init(_ envelope: WakeEnvelope) {
        self.init(earliest: envelope.earliest, latest: envelope.latest)
    }

    /// nil when smart wake does not apply (no data, stale, suspended, zero window).
    static func make(decision: WakeDecision, normalWake: Date, windowMinutes: Int) -> WristWakeWindow? {
        WakeEnvelope.make(decision: decision, normalWake: normalWake, windowMinutes: windowMinutes).map(WristWakeWindow.init)
    }

    func contains(_ date: Date) -> Bool { date >= earliest && date <= latest }

    var durationMinutes: Double { latest.timeIntervalSince(earliest) / 60 }
}

// MARK: - Epochs and baseline

/// One minute of wrist data.
struct WristEpoch: Codable, Sendable, Equatable {
    var start: Date
    /// Activity index: mean |‖a‖ − 1 g| over the epoch, in g (0 when perfectly still).
    var movement: Double
    /// Mean heart rate in the epoch (bpm), nil when no sample arrived.
    var heartRate: Double?
    /// SD of the heart-rate samples in the epoch (bpm), nil with fewer than 2 samples.
    var heartRateSD: Double?
}

/// This night's reference values. Everything is scored relative to it.
struct WristBaseline: Codable, Sendable, Equatable {
    var heartRateMean: Double
    var heartRateSD: Double
    var heartRateVariability: Double
    var movementMedian: Double
    var movementSpread: Double

    /// Floors so a very regular night does not turn small changes into huge z-scores.
    static let minimumHeartRateSD = 2.0
    static let minimumVariability = 1.0
    static let minimumMovement = 0.002
    static let minimumMovementSpread = 0.35

    /// A neutral baseline for when the night gave us nothing (adult sleeping values).
    static let neutral = WristBaseline(heartRateMean: 58, heartRateSD: 4, heartRateVariability: 2,
                                       movementMedian: 0.004, movementSpread: 0.5)

    /// Builds the baseline from the night's heart-rate samples (bpm, e.g. HealthKit samples
    /// from sleep onset to the window) and the first epochs' movement. Missing parts fall
    /// back to `neutral`.
    static func make(nightHeartRates: [Double], epochs: [WristEpoch]) -> WristBaseline {
        var baseline = neutral
        let rates = nightHeartRates.filter { $0 > 25 && $0 < 220 }
        if rates.count >= 3 {
            baseline.heartRateMean = mean(rates)
            baseline.heartRateSD = max(minimumHeartRateSD, sd(rates))
            // Successive differences approximate how much the rate wanders sample to sample.
            let diffs = zip(rates.dropFirst(), rates).map { abs($0 - $1) }
            baseline.heartRateVariability = max(minimumVariability, mean(diffs))
        }
        let movements = epochs.map(\.movement).filter { $0 >= 0 }
        if movements.count >= 3 {
            let logs = movements.map { log(max(minimumMovement, $0)) }
            let center = median(logs)
            baseline.movementMedian = exp(center)
            // Median absolute deviation, scaled to SD units for a normal distribution.
            let mad = median(logs.map { abs($0 - center) }) * 1.4826
            baseline.movementSpread = max(minimumMovementSpread, mad)
        }
        return baseline
    }

    static func mean(_ values: [Double]) -> Double {
        values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
    }

    static func sd(_ values: [Double]) -> Double {
        guard values.count > 1 else { return 0 }
        let m = mean(values)
        return (values.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(values.count - 1)).squareRoot()
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }
}

// MARK: - Model

/// Logistic model over [bias, movement z, heart-rate z, variability z, prior logit].
struct WristDetectorWeights: Codable, Sendable, Equatable {
    static let featureCount = 5
    static let featureNames = ["bias", "movement", "heartRate", "variability", "prior"]

    var values: [Double]
    /// Mornings of labelled epochs this model has learned from (0 = hand-set).
    var trainedNights: Int

    /// Hand-set starting point. Bias −1.0 means "assume deep-ish sleep" (σ(−1) ≈ 0.27) until
    /// signals say otherwise; movement is the strongest single sign of light sleep/waking;
    /// a rising heart rate and a wandering heart rate add to it; the prior counts at full
    /// weight (it is already a log-odds).
    static let handSet = WristDetectorWeights(values: [-1.0, 1.2, 0.7, 0.5, 1.0], trainedNights: 0)

    init(values: [Double], trainedNights: Int = 0) {
        var v = Array(values.prefix(Self.featureCount))
        while v.count < Self.featureCount { v.append(0) }
        self.values = v
        self.trainedNights = trainedNights
    }

    func probability(_ features: [Double]) -> Double {
        WristLightSleepDetector.sigmoid(zip(values, features).map { $0 * $1 }.reduce(0, +))
    }
}

/// One scored epoch (also what the watch logs for training).
struct WristEpochScore: Codable, Sendable, Equatable {
    var start: Date
    var features: [Double]
    var probability: Double
}

// MARK: - Detector math

enum WristLightSleepDetector {
    /// z-scores are clipped so one wild reading (strap shift) cannot dominate.
    static let featureClip = 4.0
    /// Prior probabilities are kept inside [0.02, 0.98] before taking the logit.
    static let priorClamp = 0.02

    static func sigmoid(_ x: Double) -> Double {
        if x >= 0 { return 1 / (1 + exp(-x)) }
        let e = exp(x)
        return e / (1 + e)
    }

    static func logit(_ p: Double) -> Double {
        let q = min(1 - priorClamp, max(priorClamp, p))
        return log(q / (1 - q))
    }

    static func clip(_ x: Double) -> Double { min(featureClip, max(-featureClip, x)) }

    /// Feature vector for one epoch. Missing heart data contributes 0 (neutral); a missing
    /// prior is 0.5 (logit 0).
    static func features(for epoch: WristEpoch, baseline: WristBaseline, prior: Double?) -> [Double] {
        let movement = log(max(WristBaseline.minimumMovement, epoch.movement))
        let zMovement = (movement - log(max(WristBaseline.minimumMovement, baseline.movementMedian))) / baseline.movementSpread
        let zHeart = epoch.heartRate.map { ($0 - baseline.heartRateMean) / max(WristBaseline.minimumHeartRateSD, baseline.heartRateSD) } ?? 0
        let zVariability = epoch.heartRateSD.map {
            ($0 - baseline.heartRateVariability) / max(WristBaseline.minimumVariability, baseline.heartRateVariability)
        } ?? 0
        return [1, clip(zMovement), clip(zHeart), clip(zVariability), logit(prior ?? 0.5)]
    }

    static func score(_ epoch: WristEpoch, baseline: WristBaseline, prior: Double?,
                      weights: WristDetectorWeights = .handSet) -> WristEpochScore {
        let x = features(for: epoch, baseline: baseline, prior: prior)
        return WristEpochScore(start: epoch.start, features: x, probability: weights.probability(x))
    }

    /// The one-sentence explanation shown on the watch and phone.
    static func explanation(_ score: WristEpochScore, kind: WristWakeVerdict.Kind) -> String {
        switch kind {
        case .stirring: return "You were already moving, so your wrist woke you then."
        case .lightSleep:
            let percent = Int((score.probability * 100).rounded())
            let driver = strongestSignal(score.features)
            return "Light sleep (\(percent)% sure, mostly from \(driver)), so your wrist woke you gently."
        case .deadline: return "Reached the end of your wake window, so your wrist woke you on time."
        }
    }

    /// The feature that pushed the score up most (for the explanation).
    static func strongestSignal(_ features: [Double], weights: WristDetectorWeights = .handSet) -> String {
        let labels = ["", "movement", "heart rate", "heart-rate variability", "your usual sleep pattern"]
        var best = (index: 4, value: -Double.infinity)
        for index in 1..<min(features.count, weights.values.count) {
            let contribution = features[index] * weights.values[index]
            if contribution > best.value { best = (index, contribution) }
        }
        return labels[best.index]
    }
}

// MARK: - Monitor (the stateful part the watch drives)

/// What to do after an epoch.
struct WristWakeVerdict: Sendable, Equatable {
    enum Kind: String, Codable, Sendable {
        /// Clear movement: the user is surfacing on their own.
        case stirring
        /// The model is confident they are in light sleep.
        case lightSleep
        /// The window's latest time: wake now regardless.
        case deadline
    }

    var shouldWake: Bool
    var kind: Kind?
    var probability: Double
    var reason: String?

    static func keepSleeping(_ probability: Double) -> WristWakeVerdict {
        WristWakeVerdict(shouldWake: false, kind: nil, probability: probability, reason: nil)
    }
}

struct WristWakeMonitor: Sendable {
    let window: WristWakeWindow
    var weights: WristDetectorWeights
    var baseline: WristBaseline
    /// P(light) needed on consecutive epochs.
    var threshold = 0.7
    var requiredConsecutive = 2
    /// A movement z-score this high (with the model agreeing a little) is a stir.
    var stirringMovementZ = 3.0
    /// Epochs used to learn the movement baseline before anything can trigger.
    var warmUpEpochs = 3

    private(set) var scores: [WristEpochScore] = []
    private(set) var epochs: [WristEpoch] = []
    private(set) var consecutive = 0
    private(set) var fired: WristWakeVerdict?
    private var nightHeartRates: [Double]

    init(window: WristWakeWindow, weights: WristDetectorWeights = .handSet, nightHeartRates: [Double] = []) {
        self.window = window
        self.weights = weights
        self.nightHeartRates = nightHeartRates
        self.baseline = WristBaseline.make(nightHeartRates: nightHeartRates, epochs: [])
    }

    /// Feeds one epoch. `prior` is P(light) from the learned profile for that minute.
    /// Never wakes before `window.earliest`; always wakes at or after `window.latest`.
    mutating func ingest(_ epoch: WristEpoch, prior: Double?) -> WristWakeVerdict {
        if let fired { return fired }
        epochs.append(epoch)
        if epochs.count <= warmUpEpochs {
            // Learn this night's movement level from the first quiet minutes.
            baseline = WristBaseline.make(nightHeartRates: nightHeartRates, epochs: epochs)
        }
        let score = WristLightSleepDetector.score(epoch, baseline: baseline, prior: prior, weights: weights)
        scores.append(score)
        let end = epoch.start.addingTimeInterval(60)

        if end >= window.latest {
            return fire(.deadline, score)
        }
        guard epochs.count > warmUpEpochs, end >= window.earliest else {
            consecutive = 0
            return .keepSleeping(score.probability)
        }
        if score.features[1] >= stirringMovementZ && score.probability >= 0.5 {
            return fire(.stirring, score)
        }
        consecutive = score.probability >= threshold ? consecutive + 1 : 0
        if consecutive >= requiredConsecutive {
            return fire(.lightSleep, score)
        }
        return .keepSleeping(score.probability)
    }

    /// The deadline check between epochs (time passes even without sensor data).
    mutating func check(now: Date) -> WristWakeVerdict? {
        if let fired { return fired }
        guard now >= window.latest else { return nil }
        let last = scores.last ?? WristEpochScore(start: now, features: [1, 0, 0, 0, 0], probability: 0)
        return fire(.deadline, last)
    }

    private mutating func fire(_ kind: WristWakeVerdict.Kind, _ score: WristEpochScore) -> WristWakeVerdict {
        let verdict = WristWakeVerdict(shouldWake: true, kind: kind, probability: score.probability,
                                       reason: WristLightSleepDetector.explanation(score, kind: kind))
        fired = verdict
        return verdict
    }
}

// MARK: - Epoch building from raw samples

enum WristEpochBuilder {
    /// Activity index from accelerometer magnitudes (in g): mean |‖a‖ − 1|.
    static func movement(magnitudes: [Double]) -> Double {
        guard !magnitudes.isEmpty else { return 0 }
        return magnitudes.map { abs($0 - 1) }.reduce(0, +) / Double(magnitudes.count)
    }

    /// One epoch from the raw samples that fell inside it.
    static func epoch(start: Date, accelerationMagnitudes: [Double], heartRates: [Double]) -> WristEpoch {
        let rates = heartRates.filter { $0 > 25 && $0 < 220 }
        return WristEpoch(start: start,
                          movement: movement(magnitudes: accelerationMagnitudes),
                          heartRate: rates.isEmpty ? nil : WristBaseline.mean(rates),
                          heartRateSD: rates.count >= 2 ? WristBaseline.sd(rates) : nil)
    }
}

// MARK: - Escalating haptics

/// How hard to buzz, by seconds since the wake began. The watch maps levels to WKHapticType.
enum WristHapticLevel: String, Codable, Sendable, CaseIterable {
    case gentle, firm, urgent

    /// Seconds between repeats at this level.
    var interval: TimeInterval {
        switch self {
        case .gentle: 4
        case .firm: 3
        case .urgent: 2
        }
    }

    static let gentleSeconds: TimeInterval = 30
    static let firmSeconds: TimeInterval = 90
    /// After this the wrist stops; the phone's alarm is the fail-safe.
    static let maximumSeconds: TimeInterval = 5 * 60

    /// nil when the wrist should stop buzzing.
    static func level(afterSeconds elapsed: TimeInterval) -> WristHapticLevel? {
        guard elapsed >= 0, elapsed < maximumSeconds else { return nil }
        if elapsed < gentleSeconds { return .gentle }
        if elapsed < firmSeconds { return .firm }
        return .urgent
    }
}

// MARK: - Self-supervised training (runs on the phone)

/// One epoch with the stage HealthKit later recorded for it.
struct LabeledWristEpoch: Codable, Sendable, Equatable {
    var features: [Double]
    /// 1 = light sleep, REM or awake (easy to wake); 0 = deep sleep.
    var label: Double
}

enum WristDetectorTrainer {
    /// Labels each logged epoch with the stage that covered its midpoint. Epochs with no
    /// stage (HealthKit had a gap) are dropped.
    static func label(_ scores: [WristEpochScore], stages: [SleepStageSample]) -> [LabeledWristEpoch] {
        scores.compactMap { score in
            let mid = score.start.addingTimeInterval(30)
            guard let stage = stages.first(where: { $0.start <= mid && $0.end > mid })?.stage else { return nil }
            return LabeledWristEpoch(features: score.features, label: stage == .deep ? 0 : 1)
        }
    }

    /// Logistic regression by full-batch gradient descent with an L2 pull toward the
    /// hand-set weights (a Gaussian prior), so one odd night cannot flip the model.
    /// Returns `weights` unchanged with fewer than `minimumEpochs` labelled epochs.
    static func train(_ weights: WristDetectorWeights, on data: [LabeledWristEpoch],
                      prior: WristDetectorWeights = .handSet, learningRate: Double = 0.1,
                      l2: Double = 0.05, iterations: Int = 200, minimumEpochs: Int = 8) -> WristDetectorWeights {
        let rows = data.filter { $0.features.count == WristDetectorWeights.featureCount }
        guard rows.count >= minimumEpochs else { return weights }
        var w = weights.values
        let n = Double(rows.count)
        for _ in 0..<max(0, iterations) {
            var gradient = Array(repeating: 0.0, count: w.count)
            for row in rows {
                let p = WristLightSleepDetector.sigmoid(zip(w, row.features).map { $0 * $1 }.reduce(0, +))
                let error = p - row.label
                for j in gradient.indices { gradient[j] += error * row.features[j] / n }
            }
            for j in w.indices {
                gradient[j] += l2 * (w[j] - prior.values[j])
                w[j] -= learningRate * gradient[j]
            }
        }
        return WristDetectorWeights(values: w, trainedNights: weights.trainedNights + 1)
    }

    /// Mean log-loss (lower is better), for tests and the eval log.
    static func logLoss(_ weights: WristDetectorWeights, on data: [LabeledWristEpoch]) -> Double {
        guard !data.isEmpty else { return 0 }
        let total = data.map { row -> Double in
            let p = min(1 - 1e-9, max(1e-9, weights.probability(row.features)))
            return -(row.label * log(p) + (1 - row.label) * log(1 - p))
        }.reduce(0, +)
        return total / Double(data.count)
    }
}
