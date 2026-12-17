//
//  NapPlanner.swift
//  Shinkansleep — Core
//
//  The nap alarm's arithmetic (docs/WAVE1.md §6). Pure Foundation: compiles and is tested on Linux.
//
//      ETA        = now + scheduled minutes left (ArrivalHMM position) + live delay still ahead
//      alarm      = ETA − margin − conformal pad
//      alarm     ≤ scheduled arrival − margin + confirmed delay        (never later)
//      alarm     ≥ now                                                  (else it rings now)
//
//  - "Scheduled arrival" is the boarding station's departure (when the nap started, minus the
//    minutes the user said the train had already run) + the route's scheduled minutes.
//  - "Confirmed delay" is how much the operator's delay for the line has *grown* since the nap
//    started, from a fresh status (≤ 10 min old) that says `delayed`. A delay the train already had
//    when the user boarded is in the departure time already. Stale, unknown, suspended: 0.
//  - "Live delay still ahead" is the confirmed delay minus the lag the HMM has already seen
//    (minutes the train is behind its schedule since boarding), never negative.
//  - The HMM can only make the alarm *earlier* than the schedule + confirmed delay: a train found
//    ahead of schedule (e.g. the user started the nap late) pulls it in; a train found behind
//    schedule without a confirmed delay changes the shown ETA but not the alarm.
//  - The pad is an adaptive conformal quantile (Gibbs & Candès 2021) of past ETA errors
//    (predicted − actual arrival), aiming at 99% "early enough"; 3 min until there is history.
//
//  The nap alarm is a separate one-off AlarmKit alarm. Nothing here touches TrainPlan alarms:
//  the morning alarm stays WakePlanner's alone.
//

import Foundation

// MARK: - Trip

/// One nap: the route, the margin and how it started.
struct NapTrip: Codable, Sendable, Equatable, Identifiable {
    var id: UUID
    var route: NapRoute
    /// Minutes before arrival to wake (clamped to `NapPlanner.marginRange`).
    var marginMinutes: Int
    var startedAt: Date
    /// True when the train was already moving when the nap started ("just left …").
    var startedMoving: Bool
    /// Minutes the train had already run since the boarding station when the nap started
    /// (0 when it started at the station).
    var minutesSinceDeparture: Double
    /// The line's confirmed delay when the nap started (already part of the departure time).
    var delayAtStartMinutes: Int

    init(id: UUID = UUID(), route: NapRoute, marginMinutes: Int = NapPlanner.defaultMarginMinutes,
         startedAt: Date, startedMoving: Bool = false, minutesSinceDeparture: Double = 0,
         delayAtStartMinutes: Int = 0) {
        self.id = id
        self.route = route
        self.marginMinutes = NapPlanner.clampMargin(marginMinutes)
        self.startedAt = startedAt
        self.startedMoving = startedMoving
        self.minutesSinceDeparture = startedMoving ? min(max(0, minutesSinceDeparture), route.totalMinutes) : 0
        self.delayAtStartMinutes = max(0, delayAtStartMinutes)
    }

    /// When the train left (or leaves) the boarding station, as far as we know.
    var departedAt: Date { startedAt.addingTimeInterval(-minutesSinceDeparture * 60) }

    /// Departure + the route's scheduled minutes.
    var scheduledArrival: Date { departedAt.addingTimeInterval(route.totalMinutes * 60) }

    var hmmStart: ArrivalHMM.Start {
        startedMoving ? .moving(minutesSinceDeparture: minutesSinceDeparture) : .atStation
    }

    /// A fresh filter for this trip.
    func makeFilter() -> ArrivalHMM { ArrivalHMM(route: route, start: hmmStart) }
}

// MARK: - Plan

/// What the nap alarm should do now.
struct NapPlan: Sendable, Equatable {
    enum Basis: Sendable, Equatable {
        /// Following the timetable.
        case onSchedule
        /// The train is further along than the timetable says (alarm pulled earlier).
        case aheadOfSchedule(minutes: Int)
        /// The operator confirmed extra delay since boarding (alarm moved later by at most this).
        case confirmedDelay(minutes: Int)
        /// The train looks behind schedule but nobody confirmed a delay: the ETA shows it, the
        /// alarm does not move later.
        case unconfirmedLag(minutes: Int)
        /// The destination stop was detected.
        case arrived
    }

    /// Best guess of the arrival (posterior mean), for display.
    var eta: Date
    /// Early-side arrival (10th percentile of the position), used for the alarm.
    var earlyETA: Date
    /// When the alarm should ring.
    var alarmAt: Date
    /// When the watch should tap (a minute before the alarm).
    var watchTapAt: Date
    /// The latest the alarm may ever ring: scheduled arrival − margin + confirmed delay.
    var latestAlarm: Date
    var padMinutes: Double
    var confirmedDelayMinutes: Int
    /// Minutes behind schedule since boarding (negative = ahead), from the early-side position.
    var lagMinutes: Double
    /// Scheduled minutes left (posterior mean).
    var remainingMinutes: Double
    /// 0...1 along the route.
    var progress: Double
    /// Station stops left, destination included (most likely segment).
    var stopsLeft: Int
    /// The next stop's station id.
    var nextStopID: String
    /// True when the alarm time has already come (ring now).
    var ringsNow: Bool
    var basis: Basis
}

// MARK: - Conformal pad

/// Adaptive conformal inference (Gibbs & Candès 2021) over past nap ETA errors.
/// Score = predicted − actual arrival, in minutes (positive means the prediction was too late,
/// so the alarm would have rung late without a pad). The pad is the ⌈(n+1)(1−α_t)⌉-th smallest
/// score; α_t moves by γ(α − miss) after each ride, so misses widen the pad and long runs of
/// covered rides narrow it, targeting 99% coverage ("woke early enough").
struct NapConformalPad: Codable, Sendable, Equatable {
    static let startMinutes = 3.0
    static let targetCoverage = 0.99
    static let learningRate = 0.005
    /// Below this many rides the pad is max(start, worst error seen).
    static let minimumScores = 20
    static let maximumScores = 200
    static let floorMinutes = 1.0
    static let capMinutes = 20.0

    private(set) var scores: [Double] = []
    /// ACI's working miscoverage level α_t.
    private(set) var alpha: Double = 1 - NapConformalPad.targetCoverage
    private(set) var rides: Int = 0
    private(set) var misses: Int = 0

    init() {}

    var padMinutes: Double {
        let quantile: Double
        if scores.count < Self.minimumScores {
            quantile = max(Self.startMinutes, scores.max() ?? 0)
        } else if alpha <= 0 {
            quantile = scores.max() ?? Self.startMinutes
        } else {
            let sorted = scores.sorted()
            let n = sorted.count
            let rank = Int((Double(n + 1) * (1 - alpha)).rounded(.up))
            quantile = rank > n ? sorted[n - 1] : sorted[max(rank, 1) - 1]
        }
        return min(Self.capMinutes, max(Self.floorMinutes, quantile))
    }

    /// Share of recorded rides whose error was within the pad in force at the time.
    var empiricalCoverage: Double? {
        rides > 0 ? 1 - Double(misses) / Double(rides) : nil
    }

    /// Adds one ride's error (predicted − actual, minutes) and updates α_t.
    mutating func record(errorMinutes: Double) {
        guard errorMinutes.isFinite else { return }
        let missed = errorMinutes > padMinutes
        rides += 1
        if missed { misses += 1 }
        let target = 1 - Self.targetCoverage
        alpha = min(0.5, max(0, alpha + Self.learningRate * (target - (missed ? 1 : 0))))
        scores.append(errorMinutes)
        if scores.count > Self.maximumScores { scores.removeFirst(scores.count - Self.maximumScores) }
    }

    mutating func record(predictedArrival: Date, actualArrival: Date) {
        record(errorMinutes: predictedArrival.timeIntervalSince(actualArrival) / 60)
    }

    // Tolerant decoding: missing keys fall back to the defaults.
    private enum CodingKeys: String, CodingKey { case scores, alpha, rides, misses }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        scores = try c.decodeIfPresent([Double].self, forKey: .scores) ?? []
        alpha = try c.decodeIfPresent(Double.self, forKey: .alpha) ?? 1 - Self.targetCoverage
        rides = try c.decodeIfPresent(Int.self, forKey: .rides) ?? 0
        misses = try c.decodeIfPresent(Int.self, forKey: .misses) ?? 0
    }
}

// MARK: - Planner

enum NapPlanner {
    static let defaultMarginMinutes = 5
    static let marginRange = 1...30
    /// Older statuses are ignored (same rule as WakePlanner).
    static let staleAfter: TimeInterval = 10 * 60
    static let maximumDelayMinutes = 180
    /// An alarm due within this many seconds rings now.
    static let ringNowLead: TimeInterval = 5
    /// The watch taps this long before the phone rings.
    static let watchLead: TimeInterval = 60
    /// Moves smaller than this are not worth re-scheduling.
    static let rescheduleThreshold: TimeInterval = 60
    /// An alarm this close to ringing is never moved later.
    static let freezeBeforeRing: TimeInterval = 120
    /// P(at the destination) that counts as arrived.
    static let arrivedThreshold = 0.8

    static func clampMargin(_ minutes: Int) -> Int {
        min(max(minutes, marginRange.lowerBound), marginRange.upperBound)
    }

    /// The line's confirmed delay right now (fresh `delayed` status), else 0.
    static func currentDelay(line: ShinkansenLine, status: LineStatus?, now: Date) -> Int {
        guard let status, status.line == line, status.kind == .delayed,
              now.timeIntervalSince(status.fetchedAt) <= staleAfter,
              status.fetchedAt.timeIntervalSince(now) <= 60 else { return 0 }
        return min(max(status.delayMinutes ?? 0, 0), maximumDelayMinutes)
    }

    /// Delay confirmed since the nap started (growth of the operator's delay), never negative.
    static func confirmedDelay(trip: NapTrip, status: LineStatus?, now: Date) -> Int {
        max(0, currentDelay(line: trip.route.line, status: status, now: now) - trip.delayAtStartMinutes)
    }

    static func plan(trip: NapTrip, estimate: ArrivalHMM.Estimate, status: LineStatus?,
                     padMinutes: Double, now: Date) -> NapPlan {
        let margin = Double(clampMargin(trip.marginMinutes))
        let pad = min(max(padMinutes.isFinite ? padMinutes : NapConformalPad.startMinutes, 0),
                      NapConformalPad.capMinutes)
        let delay = confirmedDelay(trip: trip, status: status, now: now)
        let ride = trip.route.totalMinutes
        let elapsed = now.timeIntervalSince(trip.departedAt) / 60

        // Early side (alarm).
        let earlyRemaining = max(0, estimate.remainingMinutesEarly)
        let lag = elapsed - (ride - earlyRemaining)
        let earlyAhead = max(0, Double(delay) - max(0, lag))
        let earlyETA = now.addingTimeInterval((earlyRemaining + earlyAhead) * 60)

        // Posterior mean (display).
        let meanRemaining = max(0, estimate.remainingMinutesMean)
        let meanLag = elapsed - (ride - meanRemaining)
        let meanAhead = max(0, Double(delay) - max(0, meanLag))
        let eta = now.addingTimeInterval((meanRemaining + meanAhead) * 60)

        let latest = trip.scheduledArrival.addingTimeInterval((Double(delay) - margin) * 60)
        var alarm = min(earlyETA.addingTimeInterval(-(margin + pad) * 60), latest)
        let arrived = estimate.arrivedProbability >= arrivedThreshold
        let earliest = now.addingTimeInterval(ringNowLead)
        let ringsNow = arrived || alarm <= earliest
        if ringsNow { alarm = earliest }
        let watch = max(now, alarm.addingTimeInterval(-watchLead))

        let basis: NapPlan.Basis
        if arrived {
            basis = .arrived
        } else if delay > 0 {
            basis = .confirmedDelay(minutes: delay)
        } else if lag >= 2 {
            basis = .unconfirmedLag(minutes: Int(lag.rounded()))
        } else if lag <= -2 {
            basis = .aheadOfSchedule(minutes: Int((-lag).rounded()))
        } else {
            basis = .onSchedule
        }

        let stops = trip.route.stopCount
        let segment = min(max(estimate.mostLikelySegment, 0), stops)
        let nextIndex = min(segment + 1, trip.route.stationIDs.count - 1)
        let progress = ride > 0 ? min(1, max(0, 1 - meanRemaining / ride)) : 1
        return NapPlan(eta: eta, earlyETA: earlyETA, alarmAt: alarm, watchTapAt: watch, latestAlarm: latest,
                       padMinutes: pad, confirmedDelayMinutes: delay, lagMinutes: lag,
                       remainingMinutes: meanRemaining, progress: progress, stopsLeft: max(0, stops - segment),
                       nextStopID: nextIndex >= 0 ? trip.route.stationIDs[nextIndex] : trip.route.destinationID,
                       ringsNow: ringsNow, basis: basis)
    }

    /// Whether to move the scheduled alarm from `current` to `proposed`. Earlier moves always
    /// happen (beyond a minute); later moves only while the alarm is not about to ring.
    static func shouldReschedule(current: Date?, proposed: Date, now: Date) -> Bool {
        guard let current else { return true }
        let shift = proposed.timeIntervalSince(current)
        guard abs(shift) >= rescheduleThreshold else { return false }
        if shift < 0 { return true }
        return current.timeIntervalSince(now) > freezeBeforeRing
    }
}

// MARK: - Watch cue

/// Phone → watch: tap the wrist at `tapAt` (nil cancels). Sent with `transferUserInfo`.
struct NapWatchCue: Codable, Sendable, Equatable {
    static let payloadKey = "shinkansleep.napCue.v1"

    var napID: UUID
    var tapAt: Date?
    /// English station name, e.g. "Kyōto".
    var destinationName: String
    var sentAt: Date

    func encoded() -> Data? { try? JSONEncoder().encode(self) }

    static func decode(_ data: Data) -> NapWatchCue? { try? JSONDecoder().decode(NapWatchCue.self, from: data) }
}
