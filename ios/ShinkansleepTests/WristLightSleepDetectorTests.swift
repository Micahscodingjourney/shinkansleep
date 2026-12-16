//
//  WristLightSleepDetectorTests.swift
//  ShinkansleepTests
//
//  The on-wrist light-sleep detector (docs/AI.md 8.5) and the watch sync payloads.
//  Window 06:10–06:30 Tokyo unless stated.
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

private func at(_ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
    tokyo.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: hour, minute: minute, second: second))!
}

private let window = WristWakeWindow(earliest: at(6, 10), latest: at(6, 30))
private let nightRates: [Double] = [54, 55, 56, 55, 54, 53, 55, 56, 54, 55, 57, 55]

private func quiet(_ minute: Int) -> WristEpoch {
    WristEpoch(start: at(6, minute), movement: 0.004, heartRate: 55, heartRateSD: 1.5)
}

private func restless(_ minute: Int) -> WristEpoch {
    WristEpoch(start: at(6, minute), movement: 0.007, heartRate: 60, heartRateSD: 3)
}

/// Runs epochs through a monitor and returns every verdict.
private func run(_ epochs: [WristEpoch], prior: Double? = nil) -> [WristWakeVerdict] {
    var monitor = WristWakeMonitor(window: window, nightHeartRates: nightRates)
    var verdicts: [WristWakeVerdict] = []
    for epoch in epochs {
        let verdict = monitor.ingest(epoch, prior: prior)
        verdicts.append(verdict)
    }
    return verdicts
}

private func firstWake(_ verdicts: [WristWakeVerdict]) -> Int? {
    verdicts.firstIndex { $0.shouldWake }
}

@Suite("Wrist light-sleep detector")
struct WristLightSleepDetectorTests {
    // MARK: Math

    @Test func sigmoidAndLogitAreInverse() {
        #expect(abs(WristLightSleepDetector.sigmoid(0) - 0.5) < 1e-12)
        let x = WristLightSleepDetector.logit(0.8)
        #expect(abs(WristLightSleepDetector.sigmoid(x) - 0.8) < 1e-9)
        #expect(WristLightSleepDetector.sigmoid(-800) >= 0)
        #expect(WristLightSleepDetector.sigmoid(800) <= 1)
        // Priors are clamped so the logit stays finite.
        #expect(WristLightSleepDetector.logit(1).isFinite)
        #expect(WristLightSleepDetector.logit(0).isFinite)
    }

    @Test func baselineFromNight() {
        let baseline = WristBaseline.make(nightHeartRates: nightRates, epochs: [])
        #expect(abs(baseline.heartRateMean - 54.9166) < 0.01)
        #expect(baseline.heartRateSD >= WristBaseline.minimumHeartRateSD)
        #expect(baseline.heartRateVariability >= WristBaseline.minimumVariability)
        // Implausible readings are ignored; too few readings fall back to neutral.
        let neutral = WristBaseline.make(nightHeartRates: [0, 300], epochs: [])
        #expect(neutral == .neutral)
    }

    @Test func featuresAreRelativeToBaselineAndClipped() {
        let baseline = WristBaseline.make(nightHeartRates: nightRates, epochs: [quiet(0), quiet(1), quiet(2)])
        let still = WristLightSleepDetector.features(for: quiet(3), baseline: baseline, prior: nil)
        #expect(still.count == WristDetectorWeights.featureCount)
        #expect(still[0] == 1)
        #expect(abs(still[1]) < 1e-9)
        #expect(still[4] == 0)
        let wild = WristEpoch(start: at(6, 4), movement: 5, heartRate: 200, heartRateSD: 80)
        let clipped = WristLightSleepDetector.features(for: wild, baseline: baseline, prior: 0.999)
        #expect(clipped[1] == WristLightSleepDetector.featureClip)
        #expect(clipped[2] == WristLightSleepDetector.featureClip)
        #expect(clipped[3] == WristLightSleepDetector.featureClip)
        // Missing heart data is neutral.
        let noHeart = WristEpoch(start: at(6, 5), movement: 0.004, heartRate: nil, heartRateSD: nil)
        let x = WristLightSleepDetector.features(for: noHeart, baseline: baseline, prior: nil)
        #expect(x[2] == 0)
        #expect(x[3] == 0)
    }

    @Test func restlessScoresHigherThanStill() {
        let baseline = WristBaseline.make(nightHeartRates: nightRates, epochs: [quiet(0), quiet(1), quiet(2)])
        let still = WristLightSleepDetector.score(quiet(5), baseline: baseline, prior: nil)
        let moving = WristLightSleepDetector.score(restless(5), baseline: baseline, prior: nil)
        #expect(still.probability < 0.5)
        #expect(moving.probability > 0.7)
        // A confident prior moves the score in its direction.
        let likely = WristLightSleepDetector.score(quiet(5), baseline: baseline, prior: 0.9)
        let unlikely = WristLightSleepDetector.score(quiet(5), baseline: baseline, prior: 0.1)
        #expect(likely.probability > still.probability)
        #expect(unlikely.probability < still.probability)
    }

    // MARK: Monitor

    @Test func stillNightWakesAtDeadline() {
        let verdicts = run((10..<30).map(quiet))
        let index = firstWake(verdicts)
        #expect(index == 19)
        #expect(verdicts.last?.kind == .deadline)
    }

    @Test func lightSleepNeedsConsecutiveEpochs() {
        // 3 quiet warm-up minutes, one restless minute, quiet, then two restless minutes.
        var epochs = (10..<13).map(quiet)
        epochs.append(restless(13))
        epochs.append(quiet(14))
        epochs.append(restless(15))
        epochs.append(restless(16))
        epochs += (17..<30).map(quiet)
        let verdicts = run(epochs)
        let index = firstWake(verdicts)
        #expect(index == 6)
        #expect(verdicts[6].kind == .lightSleep)
        let reason = verdicts[6].reason ?? ""
        #expect(reason.contains("Light sleep"))
    }

    @Test func clearMovementIsAStir() {
        var epochs = (10..<13).map(quiet)
        epochs.append(WristEpoch(start: at(6, 13), movement: 0.3, heartRate: 70, heartRateSD: 6))
        let verdicts = run(epochs)
        #expect(firstWake(verdicts) == 3)
        #expect(verdicts[3].kind == .stirring)
    }

    @Test func neverWakesBeforeEarliest() {
        // Session started early (06:00): movement before 06:10 must not trigger.
        var epochs = (0..<3).map(quiet)
        epochs += (3..<9).map { WristEpoch(start: at(6, $0), movement: 0.3, heartRate: 70, heartRateSD: 6) }
        let verdicts = run(epochs)
        let woke = verdicts.contains { $0.shouldWake }
        #expect(!woke)
    }

    @Test func neverLaterThanLatest() {
        var monitor = WristWakeMonitor(window: window, nightHeartRates: nightRates)
        _ = monitor.ingest(quiet(10), prior: nil)
        #expect(monitor.check(now: at(6, 20)) == nil)
        let verdict = monitor.check(now: at(6, 30))
        #expect(verdict?.shouldWake == true)
        #expect(verdict?.kind == .deadline)
        // Once fired, it stays fired.
        let again = monitor.ingest(restless(11), prior: nil)
        #expect(again.kind == .deadline)
    }

    @Test func windowComesFromEnvelope() {
        let decision = WakeDecision(wakeAt: at(6, 50), extraSleepMinutes: 20, reason: .delayed(minutes: 25))
        let made = WristWakeWindow.make(decision: decision, normalWake: at(6, 30), windowMinutes: 30)
        #expect(made?.latest == at(6, 50))
        // The envelope caps the window at 20 minutes.
        #expect(made?.earliest == at(6, 30))
        let noData = WakeDecision(wakeAt: at(6, 30), extraSleepMinutes: 0, reason: .noData)
        #expect(WristWakeWindow.make(decision: noData, normalWake: at(6, 30), windowMinutes: 20) == nil)
        #expect((made?.durationMinutes ?? 99) <= Double(WristWakeWindow.maximumSessionMinutes))
    }

    // MARK: Epoch building and haptics

    @Test func epochBuilder() {
        let epoch = WristEpochBuilder.epoch(start: at(6, 0), accelerationMagnitudes: [1.0, 1.02, 0.98, 1.0],
                                            heartRates: [50, 60, 0])
        #expect(abs(epoch.movement - 0.01) < 1e-9)
        #expect(epoch.heartRate == 55)
        #expect(abs((epoch.heartRateSD ?? 0) - 7.0710678) < 1e-6)
        let empty = WristEpochBuilder.epoch(start: at(6, 0), accelerationMagnitudes: [], heartRates: [])
        #expect(empty.movement == 0)
        #expect(empty.heartRate == nil)
    }

    @Test func hapticsEscalateThenStop() {
        #expect(WristHapticLevel.level(afterSeconds: 0) == .gentle)
        #expect(WristHapticLevel.level(afterSeconds: 45) == .firm)
        #expect(WristHapticLevel.level(afterSeconds: 120) == .urgent)
        #expect(WristHapticLevel.level(afterSeconds: 301) == nil)
        #expect(WristHapticLevel.urgent.interval < WristHapticLevel.gentle.interval)
    }

    // MARK: Training

    @Test func labelingUsesStageAtMidpoint() {
        let scores = [
            WristEpochScore(start: at(6, 10), features: [1, 0, 0, 0, 0], probability: 0.3),
            WristEpochScore(start: at(6, 11), features: [1, 1, 0, 0, 0], probability: 0.6),
            WristEpochScore(start: at(6, 40), features: [1, 1, 0, 0, 0], probability: 0.6),
        ]
        let stages = [
            SleepStageSample(start: at(6, 0), end: at(6, 11), stage: .deep),
            SleepStageSample(start: at(6, 11), end: at(6, 20), stage: .core),
        ]
        let labeled = WristDetectorTrainer.label(scores, stages: stages)
        #expect(labeled.count == 2)
        #expect(labeled.first?.label == 0)
        #expect(labeled.last?.label == 1)
    }

    @Test func trainingReducesLossOnTheUsersNights() {
        // This user's light sleep shows up mostly in heart-rate variability, not movement.
        var data: [LabeledWristEpoch] = []
        for i in 0..<40 {
            let light = i % 2 == 0
            let variability = light ? 1.5 + Double(i % 5) * 0.1 : -1.0 - Double(i % 3) * 0.1
            data.append(LabeledWristEpoch(features: [1, 0.1, 0, variability, 0], label: light ? 1 : 0))
        }
        let before = WristDetectorTrainer.logLoss(.handSet, on: data)
        let trained = WristDetectorTrainer.train(.handSet, on: data)
        let after = WristDetectorTrainer.logLoss(trained, on: data)
        #expect(after < before)
        #expect(trained.values[3] > WristDetectorWeights.handSet.values[3])
        #expect(trained.trainedNights == 1)
    }

    @Test func trainingNeedsEnoughEpochs() {
        let few = [LabeledWristEpoch(features: [1, 1, 1, 1, 1], label: 1)]
        let trained = WristDetectorTrainer.train(.handSet, on: few)
        #expect(trained == .handSet)
    }

    // MARK: Sync payloads

    @Test func contextRoundTripsAndArmingFollowsNextAlarm() throws {
        let plan = TrainPlan.sample()
        let decision = WakeDecision(wakeAt: at(6, 50), extraSleepMinutes: 20, reason: .delayed(minutes: 25))
        let snapshot = WidgetSnapshot(
            generatedAt: at(22, 0).addingTimeInterval(-86_400),
            plans: [SharedPlanEntry(plan: plan, decision: SharedDecision(decision), alarmAt: at(6, 50), normalWakeAt: at(6, 30))],
            statuses: []
        )
        var profile = LightSleepProfile()
        profile.add(night: [SleepStageSample(start: at(0, 0), end: at(7, 0), stage: .core)], onset: at(0, 0))
        let now = at(5, 0)
        let arming = WatchArmingPlanner.arming(snapshot: snapshot, now: now, windowMinutes: 15,
                                               profile: profile, onset: at(0, 0))
        #expect(arming?.planID == plan.id)
        #expect(arming?.window.latest == at(6, 50))
        #expect(arming?.window.earliest == at(6, 35))
        #expect(arming?.minutePriors.count == 15)
        #expect((arming?.prior(at: at(6, 36)) ?? 0) > 0.5)
        #expect(arming?.prior(at: at(7, 30)) == nil)

        let context = WatchContext(sentAt: now, snapshot: snapshot, wristWakeEnabled: true, arming: arming)
        let data = try #require(context.encoded())
        let decoded = WatchContext.decode(data)
        #expect(decoded == context)

        let action = WatchAction(kind: .imUp, at: now, planID: plan.id, sessionLog: nil)
        let actionData = try #require(action.encoded())
        #expect(WatchAction.decode(actionData) == action)

        // No arming after the alarm has passed.
        #expect(WatchArmingPlanner.arming(snapshot: snapshot, now: at(7, 0)) == nil)
    }
}
