//
//  SmartWakeWindow.swift
//  Shinkansleep — Core
//
//  Picks a gentle moment to ring inside a window, using sleep-stage samples (mirrors
//  HealthKit's sleep analysis categories without importing HealthKit). Smart wake only
//  ever rings *earlier* than planned, never after the latest safe wake.
//

import Foundation

// MARK: - Samples

/// Sleep stage, mirroring HealthKit's `HKCategoryValueSleepAnalysis` asleep stages.
enum SleepStage: String, Codable, Sendable, CaseIterable {
    case awake, rem, core, deep

    /// How pleasant it is to be woken from this stage (higher is better). Waking from
    /// light (core) sleep is easiest, REM is fine, deep sleep causes grogginess and is
    /// never chosen.
    var wakeScore: Double? {
        switch self {
        case .awake: 3
        case .core: 2
        case .rem: 1.5
        case .deep: nil
        }
    }
}

/// One interval of one sleep stage.
struct SleepStageSample: Codable, Sendable, Equatable {
    var start: Date
    var end: Date
    var stage: SleepStage
}

// MARK: - Choice

/// The moment the smart alarm picked, with a one-sentence reason.
struct SmartWakeChoice: Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable {
        /// Already awake (or just surfacing to awake from light sleep).
        case stirring
        /// In light (core) sleep.
        case lightSleep
        /// In REM sleep.
        case rem
        /// No usable data or no good moment: ring at the planned time.
        case planned
    }

    var wakeAt: Date
    var kind: Kind
    var reason: String
}

// MARK: - SmartWakeWindow

enum SmartWakeWindow {
    /// Bonus for the exact moment light/REM sleep turns into awake.
    static let transitionBonus = 0.5
    /// Score lost per minute of sleep given up by ringing before the planned time
    /// (so a brief stir 40 min early does not beat light sleep at the planned time).
    static let earlinessPenaltyPerMinute = 0.05
    /// Default window length before the planned time.
    static let defaultWindowMinutes = 30

    /// Chooses when to ring.
    ///
    /// Candidates lie in [`earliest`, min(`planned`, `latestSafe`)] (smart wake never makes the
    /// user sleep longer than planned) and are the first and last whole minute of every
    /// sample clipped to that range. Deep-sleep moments and moments without data are never
    /// chosen. Score = stage score (+ transition bonus) − earliness penalty; ties go to the
    /// later moment. With no samples overlapping the window, or no acceptable candidate,
    /// the answer is the planned time (clamped to `latestSafe`).
    static func choose(samples: [SleepStageSample], earliest: Date, planned: Date, latestSafe: Date,
                       calendar: Calendar) -> SmartWakeChoice {
        let limit = floorToMinute(min(planned, latestSafe))
        let fallbackTime = min(planned, latestSafe)
        let start = ceilToMinute(min(earliest, limit))

        let valid = samples.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        let overlapping = valid.filter { $0.end > start && $0.start <= limit }
        guard !overlapping.isEmpty else {
            return SmartWakeChoice(wakeAt: fallbackTime, kind: .planned,
                                   reason: "No sleep data for the wake window, so the alarm rings at \(clock(fallbackTime, calendar))."
            )
        }

        struct Candidate {
            var time: Date
            var stage: SleepStage
            var isTransition: Bool
            var score: Double
        }
        var best: Candidate?

        for (index, sample) in valid.enumerated() {
            guard let base = sample.stage.wakeScore, sample.end > start, sample.start <= limit else { continue }
            let first = ceilToMinute(max(sample.start, start))
            // The sample's last whole minute that is still inside it.
            let last = min(floorToMinute(sample.end.addingTimeInterval(-1)), limit)
            guard first <= last else { continue }

            let previous = index > 0 ? valid[index - 1] : nil
            let isTransition = sample.stage == .awake
                && first == sample.start
                && previous.map { ($0.stage == .core || $0.stage == .rem) && $0.end >= sample.start } == true

            for (time, transition) in [(first, isTransition), (last, false)] {
                let minutesEarly = max(0, limit.timeIntervalSince(time) / 60)
                let score = base + (transition ? transitionBonus : 0) - earlinessPenaltyPerMinute * minutesEarly
                let candidate = Candidate(time: time, stage: sample.stage, isTransition: transition, score: score)
                if let current = best {
                    if score > current.score || (score == current.score && time > current.time) { best = candidate }
                } else {
                    best = candidate
                }
            }
        }

        guard let best else {
            return SmartWakeChoice(wakeAt: fallbackTime, kind: .planned,
                                   reason: "No light-sleep moment in the wake window, so the alarm rings at \(clock(fallbackTime, calendar)).")
        }

        let time = clock(best.time, calendar)
        switch best.stage {
        case .awake:
            return SmartWakeChoice(wakeAt: best.time, kind: .stirring,
                                   reason: "You were already stirring at \(time), so we woke you then.")
        case .core:
            return SmartWakeChoice(wakeAt: best.time, kind: .lightSleep,
                                   reason: "You were in light sleep at \(time), the easiest moment to wake.")
        case .rem, .deep:
            return SmartWakeChoice(wakeAt: best.time, kind: .rem,
                                   reason: "You were in REM sleep at \(time), avoiding deep sleep.")
        }
    }

    /// Convenience: the window is the `windowMinutes` before `planned`.
    static func choose(samples: [SleepStageSample], planned: Date, latestSafe: Date,
                       windowMinutes: Int = defaultWindowMinutes, calendar: Calendar) -> SmartWakeChoice {
        choose(samples: samples, earliest: planned.addingTimeInterval(TimeInterval(-max(0, windowMinutes) * 60)),
               planned: planned, latestSafe: latestSafe, calendar: calendar)
    }

    // MARK: Helpers

    static func floorToMinute(_ date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
    }

    static func ceilToMinute(_ date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 60).rounded(.up) * 60)
    }

    /// "6:42" in `calendar`'s time zone.
    static func clock(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minute = parts.minute ?? 0
        return "\(parts.hour ?? 0):\(minute < 10 ? "0" : "")\(minute)"
    }
}
