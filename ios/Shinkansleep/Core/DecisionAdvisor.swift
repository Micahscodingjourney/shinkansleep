//
//  DecisionAdvisor.swift
//  Shinkansleep — Core
//
//  Wave 1 (decide), docs/WAVE1.md §5 B and C. Pure: turns the odds of the user's journey
//  (`ConnectionOdds`) into a short ranked list of choices — stay with the plan, leave N
//  minutes earlier, or plan on a later train — each with its own on-time odds, expected
//  lateness and a one-sentence `why` built from numbers computed here (never model text).
//
//  Safety (docs/AI.md §1): nothing here moves an alarm. "Leave earlier" only becomes an
//  *earlier* one-off wake after the user confirms it (`ProposedAction.setOneOffWake`, the
//  same path Ask uses); "later train" is advice only and never touches the alarm.
//
//  Dependencies: only `ConnectionOdds.swift` types plus the plan model. How a plan becomes
//  `[OddsLeg]` sits behind `JourneyOddsProviding`; the default `SingleLegOddsProvider` uses
//  the plan's first leg and its live `LineStatus`. The integrator points the app at a
//  `TripOdds`-backed provider (multi-leg plans, `arriveBy`, server distributions).
//

import Foundation

// MARK: - Journey input

/// The legs and deadline the odds engine needs for one occurrence of a plan.
struct OddsJourney: Sendable, Equatable {
    var legs: [OddsLeg]
    /// "Arrive by"; nil when the plan has none (odds are then about the connections only).
    var deadline: Date?

    /// True when there is a question the odds can answer: a connection or an arrive-by time.
    /// A single leg without a deadline always has `pOnTime == 1`, so no card is shown.
    var hasConnectionsOrDeadline: Bool { legs.count > 1 || deadline != nil }

    var firstDeparture: Date? { legs.first?.scheduledDeparture }
    var lastArrival: Date? { legs.last?.scheduledArrival }
}

/// Glue that turns a plan occurrence into legs for the odds engine.
///
/// Wave 1 contract for the integrator: implement this with
/// `TripOdds.legs(for: plan, on: occurrence, distributions: distributions, statuses: statuses, calendar: calendar)`
/// and `plan.arriveBy` as the deadline, then set `JourneyOddsMonitor.shared.provider`.
/// Return nil when the occurrence cannot be described (no departure).
protocol JourneyOddsProviding {
    /// - Parameters:
    ///   - occurrence: the plan's normal wake time for this morning (any instant on the wake day works).
    ///   - statuses: latest live status per line (may be stale; check `fetchedAt`).
    ///   - distributions: forecast delay distribution per line (empty until a store provides them).
    ///   - defaultRideMinutes: ride length to assume when the plan does not say.
    func journey(for plan: TrainPlan, occurrence: Date, statuses: [ShinkansenLine: LineStatus],
                 distributions: [ShinkansenLine: DelayDistribution], defaultRideMinutes: Int,
                 now: Date, calendar: Calendar) -> OddsJourney?
}

/// Default provider: one leg from the plan's departure, no deadline. A fresh confirmed delay
/// (or suspension) becomes `DelayDistribution.known`; otherwise the forecast for the line, or
/// the fail-safe `fallback`.
struct SingleLegOddsProvider: JourneyOddsProviding {
    func journey(for plan: TrainPlan, occurrence: Date, statuses: [ShinkansenLine: LineStatus],
                 distributions: [ShinkansenLine: DelayDistribution], defaultRideMinutes: Int,
                 now: Date, calendar: Calendar) -> OddsJourney? {
        let normalWake = WakePlanner.wakeDate(for: plan, onDayOf: occurrence, calendar: calendar)
        let departure = WakePlanner.departureDate(for: plan, wakeDate: normalWake, calendar: calendar)
        let ride = max(1, defaultRideMinutes)
        let leg = OddsLeg(line: plan.line,
                          scheduledDeparture: departure,
                          scheduledArrival: departure.addingTimeInterval(TimeInterval(ride * 60)),
                          delay: Self.distribution(for: plan.line, status: statuses[plan.line],
                                                   forecast: distributions[plan.line], now: now),
                          minTransferMinutes: 0)
        return OddsJourney(legs: [leg], deadline: nil)
    }

    /// A confirmed live delay beats a forecast (docs/WAVE1.md §3). Stale statuses are ignored.
    static func distribution(for line: ShinkansenLine, status: LineStatus?, forecast: DelayDistribution?,
                             now: Date) -> DelayDistribution {
        if let status, status.line == line, abs(now.timeIntervalSince(status.fetchedAt)) <= WakePlanner.staleAfter {
            switch status.kind {
            case .delayed:
                if let minutes = status.delayMinutes {
                    return .known(line: line, delayMinutes: minutes)
                }
                // Delayed, but the operator gave no number: assume a real but unknown delay.
                return DelayDistribution(line: line, probabilities: [0, 0.3, 0.3, 0.25, 0.1, 0.05], source: "live")
            case .suspended:
                return .known(line: line, delayMinutes: 60)
            case .normal, .notice, .unknown:
                break
            }
        }
        return forecast ?? .fallback(line: line)
    }
}

// MARK: - Options

/// One choice on the decision card.
struct DecisionOption: Sendable, Equatable, Identifiable {
    enum Kind: Sendable, Equatable, Hashable {
        case stay
        case leaveEarlier(minutes: Int)
        case laterTrain(minutes: Int)
    }

    var kind: Kind
    /// P(arrive on time / make every connection), 0...1.
    var pOnTime: Double
    /// Expected minutes late (vs the deadline, or a missed connection when there is none).
    var expectedLateMinutes: Int
    /// Minutes this choice costs up front (leaving earlier, waiting for a later train).
    var waitMinutes: Int
    /// `U = −w·P(late)·latePenalty − (1−w)·waitMinutes`; higher is better.
    var utility: Double
    /// One sentence built from the numbers above.
    var why: String
    /// For `leaveEarlier`: the last leg moved earlier (0 = only the first train).
    var shiftedThroughLeg: Int?

    var id: Kind { kind }

    var isStay: Bool { kind == .stay }
}

/// Room for "leave earlier" right now.
struct EarlierRoom: Sendable, Equatable {
    /// How many minutes earlier the user can still leave (multiple of 5, 0...30).
    var minutes: Int
    /// True while the alarm has not rung: leaving earlier means an earlier one-off alarm.
    var viaAlarm: Bool
}

enum DecisionAdvisor {
    /// Settings default: lateness matters more than waiting, but not absolutely.
    static let defaultLatenessWeight = 0.7
    /// UserDefaults key of the lateness weight (0...1).
    static let latenessWeightKey = "settings.decide.latenessWeight"
    /// Being late counts like this many minutes of waiting at w = 0.5.
    static let latePenaltyMinutes = 60.0
    /// "Leave N min earlier" values tried.
    static let earlierCandidates = [5, 10, 15, 20, 30]
    static let maxEarlierMinutes = 30
    /// How many later trains to try ("the next one", "the one after").
    static let laterTrainsTried = 3
    /// At or above these odds (and with no live delay) the journey is "all clear".
    static let allClearOdds = 0.9
    /// An alternative must improve the odds by at least this much to be offered.
    static let minimumGain = 0.01

    // MARK: Settings

    static func storedLatenessWeight(_ defaults: UserDefaults) -> Double {
        guard let value = defaults.object(forKey: latenessWeightKey) as? Double else { return defaultLatenessWeight }
        return clampWeight(value)
    }

    static func clampWeight(_ weight: Double) -> Double {
        weight.isFinite ? min(1, max(0, weight)) : defaultLatenessWeight
    }

    // MARK: Building blocks

    /// Expected utility: `U = −w·P(late)·latePenalty − (1−w)·waitMinutes`.
    static func utility(pOnTime: Double, waitMinutes: Int, weight: Double,
                        latePenaltyMinutes: Double = DecisionAdvisor.latePenaltyMinutes) -> Double {
        let w = clampWeight(weight)
        let pLate = 1 - min(1, max(0, pOnTime.isFinite ? pOnTime : 0))
        return -w * pLate * latePenaltyMinutes - (1 - w) * Double(max(0, waitMinutes))
    }

    /// Rough minutes to the next train (Shinkansen vs commuter lines).
    static func headwayMinutes(for line: ShinkansenLine) -> Int { line.isShinkansen ? 15 : 5 }

    /// A confirmed delay of 5 min or more on this leg (live data, not a forecast).
    static func hasLiveDelay(_ delay: DelayDistribution) -> Bool {
        delay.source == "live" && (delay.probabilities.first ?? 1) < 0.999
    }

    /// Not "all clear": odds below 90 %, or a live delay on any leg.
    static func needsAttention(_ odds: JourneyOdds, legs: [OddsLeg]) -> Bool {
        odds.pOnTime < allClearOdds || legs.contains { hasLiveDelay($0.delay) }
    }

    /// Moves the legs in `range` by `minutes` (negative = earlier).
    static func shifted(_ legs: [OddsLeg], range: ClosedRange<Int>, minutes: Int) -> [OddsLeg] {
        var out = legs
        let delta = TimeInterval(minutes * 60)
        for index in range where out.indices.contains(index) {
            out[index].scheduledDeparture = out[index].scheduledDeparture.addingTimeInterval(delta)
            out[index].scheduledArrival = out[index].scheduledArrival.addingTimeInterval(delta)
        }
        return out
    }

    /// Expected minutes late. With a deadline: E[max(0, arrival delay − buffer)], where a missed
    /// connection adds one headway. Without one: the expected wait from missed connections.
    static func expectedLateMinutes(legs: [OddsLeg], odds: JourneyOdds, deadline: Date?, headwayMinutes: Int) -> Int {
        guard let last = legs.last else { return 0 }
        let pConnections = odds.legs.reduce(1.0) { $0 * $1.pMakeConnection }
        let headway = Double(max(0, headwayMinutes))
        guard let deadline else {
            return Int(((1 - pConnections) * headway).rounded())
        }
        let buffer = (deadline.timeIntervalSince(last.scheduledArrival) / 60).rounded(.down)
        let reps = DelayDistribution.binRepresentative
        var expected = 0.0
        for (index, p) in last.delay.probabilities.enumerated() where index < reps.count && p > 0 {
            let delay = Double(reps[index])
            expected += p * (pConnections * max(0, delay - buffer)
                             + (1 - pConnections) * max(0, delay + headway - buffer))
        }
        return Int(expected.rounded())
    }

    // MARK: Ranking

    /// The ranked choices for a journey (best first). Always contains `.stay` when `legs` is
    /// not empty; alternatives appear only when they improve the odds.
    ///
    /// - "Leave N min earlier" moves the first legs earlier by N (an earlier train), up to the
    ///   weakest connection (more transfer slack) or all legs (more buffer before the deadline),
    ///   whichever is better. `maxEarlierMinutes` caps N (time left before the alarm).
    /// - "Later train" keeps the first legs and plans on a later train after the weakest
    ///   connection (1-3 headways later). Offered only for a weak connection.
    static func options(legs: [OddsLeg], deadline: Date?, latenessWeight: Double,
                        maxEarlierMinutes: Int = DecisionAdvisor.maxEarlierMinutes,
                        headwayMinutes: Int? = nil,
                        latePenaltyMinutes: Double = DecisionAdvisor.latePenaltyMinutes,
                        calendar: Calendar, japanese: Bool = false) -> [DecisionOption] {
        guard !legs.isEmpty else { return [] }
        let weight = clampWeight(latenessWeight)
        let base = ConnectionOdds.compute(legs: legs, deadline: deadline)
        let lastIndex = legs.count - 1
        let weakest = base.weakestLeg
        let missHeadway = headwayMinutes
            ?? headwayFor(legs: legs, after: weakest)

        func option(_ kind: DecisionOption.Kind, _ moved: [OddsLeg], _ odds: JourneyOdds, wait: Int,
                    through: Int?) -> DecisionOption {
            let late = expectedLateMinutes(legs: moved, odds: odds, deadline: deadline, headwayMinutes: missHeadway)
            let text = DecisionWhy.text(kind: kind, legs: moved, odds: odds, base: base, expectedLate: late,
                                        deadline: deadline, through: through, calendar: calendar, japanese: japanese)
            return DecisionOption(kind: kind, pOnTime: odds.pOnTime, expectedLateMinutes: late, waitMinutes: wait,
                                  utility: utility(pOnTime: odds.pOnTime, waitMinutes: wait, weight: weight,
                                                   latePenaltyMinutes: latePenaltyMinutes),
                                  why: text, shiftedThroughLeg: through)
        }

        var result = [option(.stay, legs, base, wait: 0, through: nil)]

        // Leave earlier.
        let room = min(Self.maxEarlierMinutes, max(0, maxEarlierMinutes))
        let ranges = Array(Set([weakest, lastIndex].compactMap { $0 })).sorted()
        var bestEarlier: DecisionOption?
        for minutes in earlierCandidates where minutes <= room {
            for through in ranges {
                let moved = shifted(legs, range: 0...through, minutes: -minutes)
                let odds = ConnectionOdds.compute(legs: moved, deadline: deadline)
                guard odds.pOnTime >= base.pOnTime + minimumGain - 1e-9 else { continue }
                let candidate = option(.leaveEarlier(minutes: minutes), moved, odds, wait: minutes, through: through)
                if bestEarlier == nil || candidate.utility > bestEarlier!.utility + 1e-9 {
                    bestEarlier = candidate
                }
            }
        }
        if let bestEarlier { result.append(bestEarlier) }

        // A later train after the weakest connection.
        if let weak = weakest, weak < lastIndex {
            let headway = max(1, headwayMinutes ?? Self.headwayMinutes(for: legs[weak + 1].line))
            var bestLater: DecisionOption?
            for trains in 1...laterTrainsTried {
                let minutes = headway * trains
                let moved = shifted(legs, range: (weak + 1)...lastIndex, minutes: minutes)
                let odds = ConnectionOdds.compute(legs: moved, deadline: deadline)
                guard odds.pOnTime >= base.pOnTime + minimumGain - 1e-9 else { continue }
                let candidate = option(.laterTrain(minutes: minutes), moved, odds, wait: minutes, through: weak)
                if bestLater == nil || candidate.utility > bestLater!.utility + 1e-9 {
                    bestLater = candidate
                }
            }
            if let bestLater { result.append(bestLater) }
        }

        return result.sorted { a, b in
            if abs(a.utility - b.utility) > 1e-9 { return a.utility > b.utility }
            return order(a.kind) < order(b.kind)
        }
    }

    private static func order(_ kind: DecisionOption.Kind) -> Int {
        switch kind {
        case .stay: 0
        case .leaveEarlier(let minutes): 1_000 + minutes
        case .laterTrain(let minutes): 2_000 + minutes
        }
    }

    private static func headwayFor(legs: [OddsLeg], after weakest: Int?) -> Int {
        if let weakest, weakest + 1 < legs.count { return headwayMinutes(for: legs[weakest + 1].line) }
        return headwayMinutes(for: legs[legs.count - 1].line)
    }

    // MARK: Leave earlier → earlier one-off alarm

    /// How much earlier the user can still leave at `now`. Before the alarm (the earlier of the
    /// scheduled alarm and the normal wake), the room is what an earlier one-off alarm can take
    /// (at least `ProposedAction.minimumLeadMinutes` from now, after rounding down to 5 min).
    /// After it, until the first departure, it is advice only.
    static func earlierRoom(now: Date, alarmAt: Date?, normalWake: Date, firstDeparture: Date?) -> EarlierRoom {
        let anchor = min(alarmAt ?? normalWake, normalWake)
        if anchor > now {
            let minutes = Int(anchor.timeIntervalSince(now) / 60) - ProposedAction.minimumLeadMinutes - 4
            return EarlierRoom(minutes: floor5(min(maxEarlierMinutes, minutes)), viaAlarm: true)
        }
        if let firstDeparture, firstDeparture > now {
            let minutes = Int(firstDeparture.timeIntervalSince(now) / 60) - 5
            return EarlierRoom(minutes: floor5(min(maxEarlierMinutes, minutes)), viaAlarm: false)
        }
        return EarlierRoom(minutes: 0, viaAlarm: false)
    }

    /// The one-off wake for "leave `minutes` earlier": that much before the earlier of the
    /// scheduled alarm and the normal wake, rounded down to 5 min. Always strictly earlier than
    /// both, so it can never move the alarm later.
    static func earlierWake(alarmAt: Date?, normalWake: Date, minutes: Int, calendar: Calendar) -> Date {
        let anchor = min(alarmAt ?? normalWake, normalWake)
        let raw = anchor.addingTimeInterval(TimeInterval(-max(1, minutes) * 60))
        var parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: raw)
        parts.minute = ((parts.minute ?? 0) / 5) * 5
        parts.second = 0
        guard let floored = calendar.date(from: parts) else { return raw }
        return min(floored, raw)
    }

    private static func floor5(_ minutes: Int) -> Int { max(0, minutes) / 5 * 5 }

    // MARK: Short text (Live Activity, notifications)

    /// "Leave 10 min earlier · 92%" for the top option; nil when staying is best.
    static func suggestion(for option: DecisionOption?, japanese: Bool = false) -> String? {
        guard let option else { return nil }
        let percent = DecisionWhy.percent(option.pOnTime)
        switch option.kind {
        case .stay:
            return nil
        case .leaveEarlier(let minutes):
            return japanese ? "\(minutes)分早く出発 · \(percent)%" : "Leave \(minutes) min earlier · \(percent)%"
        case .laterTrain(let minutes):
            return japanese ? "\(minutes)分後の列車 · \(percent)%" : "Later train (+\(minutes) min) · \(percent)%"
        }
    }

    /// The line of the train after the weakest connection (the one the user may miss).
    static func weakestLegLine(odds: JourneyOdds, legs: [OddsLeg]) -> ShinkansenLine? {
        guard let weak = odds.weakestLeg, weak + 1 < legs.count else { return nil }
        return legs[weak + 1].line
    }
}

// MARK: - Why

/// Deterministic one-sentence explanations. Every number comes from the arguments.
enum DecisionWhy {
    static func percent(_ p: Double) -> Int { Int((min(1, max(0, p.isFinite ? p : 0)) * 100).rounded()) }

    private static let delayRanges = ["0–5", "5–10", "10–15", "15–30", "30–60", "60+"]

    /// The most likely delay bin of a live distribution, e.g. "15–30".
    static func delayRange(_ delay: DelayDistribution) -> String {
        let best = delay.probabilities.enumerated().max { $0.element < $1.element }?.offset ?? 0
        return delayRanges[min(max(0, best), delayRanges.count - 1)]
    }

    static func text(kind: DecisionOption.Kind, legs: [OddsLeg], odds: JourneyOdds, base: JourneyOdds,
                     expectedLate: Int, deadline: Date?, through: Int?, calendar: Calendar, japanese: Bool) -> String {
        let now = percent(odds.pOnTime)
        let before = percent(base.pOnTime)
        let deadlineClock = deadline.map { SmartWakeWindow.clock($0, calendar) }

        switch kind {
        case .stay:
            var parts: [String] = []
            if let deadlineClock {
                parts.append(japanese ? "\(deadlineClock)までに着く確率は\(now)%。"
                                      : "\(now)% chance of arriving by \(deadlineClock).")
            } else {
                parts.append(japanese ? "すべての乗り換えに間に合う確率は\(now)%。"
                                      : "\(now)% chance of making every connection.")
            }
            if let weak = odds.weakestLeg, weak + 1 < legs.count, let slack = odds.legs[weak].slackMinutes {
                let next = legs[weak + 1].line
                let connection = percent(odds.legs[weak].pMakeConnection)
                parts.append(japanese
                    ? "いちばん危ないのは\(next.japaneseFullName)への乗り換え（\(slack)分、\(connection)%）。"
                    : "Weakest link: \(slack) min to change to the \(next.fullName) (\(connection)%).")
            }
            for leg in legs where DecisionAdvisor.hasLiveDelay(leg.delay) {
                let range = delayRange(leg.delay)
                parts.append(japanese ? "\(leg.line.japaneseFullName)は\(range)分の遅れ。"
                                      : "The \(leg.line.fullName) is running \(range) min late.")
            }
            if deadline != nil, expectedLate > 0 {
                parts.append(japanese ? "平均で約\(expectedLate)分の遅れ。" : "On average about \(expectedLate) min late.")
            }
            return parts.joined(separator: " ")

        case .leaveEarlier(let minutes):
            var text = japanese ? "\(minutes)分早く出ると\(before)% → \(now)%。"
                                : "Leave \(minutes) min earlier: \(before)% → \(now)%."
            if let through, through + 1 < legs.count, let slack = odds.legs[through].slackMinutes {
                let next = legs[through + 1].line
                text += japanese ? " \(next.japaneseFullName)への乗り換えに\(slack)分。"
                                 : " That gives \(slack) min to change to the \(next.fullName)."
            } else if let deadline, let deadlineClock, let last = legs.last {
                let spare = Int((deadline.timeIntervalSince(last.scheduledArrival) / 60).rounded(.down))
                if spare > 0 {
                    text += japanese ? " \(deadlineClock)まで\(spare)分の余裕。"
                                     : " That leaves \(spare) min to spare before \(deadlineClock)."
                }
            }
            return text

        case .laterTrain(let minutes):
            guard let through, through + 1 < legs.count else {
                return japanese ? "後の列車にすると\(before)% → \(now)%。" : "A later train: \(before)% → \(now)%."
            }
            let next = legs[through + 1].line
            let slack = odds.legs[through].slackMinutes ?? 0
            var text = japanese
                ? "\(next.japaneseFullName)を約\(minutes)分後の列車にすると\(before)% → \(now)%、乗り換えに\(slack)分。"
                : "Plan on a later \(next.trainName) (about \(minutes) min later): \(before)% → \(now)%, with \(slack) min to change."
            if deadline != nil {
                text += japanese ? " 到着は約\(minutes)分遅くなります。" : " You arrive about \(minutes) min later."
            }
            return text
        }
    }
}

// MARK: - Notification bands (C)

/// What was last notified for one plan's journey.
struct OddsBandState: Codable, Sendable, Equatable {
    /// The plan's normal wake for the journey these notifications are about.
    var occurrence: Date
    /// Last notified 10-point band (10 = 100 %, the baseline before any notification).
    var band: Int
    var lastNotifiedAt: Date?
    var count: Int
}

/// One local notification per 10-point band change of the on-time odds, rate-limited and
/// quiet before the normal wake time unless the alarm is about to ring.
enum OddsBandNotifier {
    static let minimumInterval: TimeInterval = 15 * 60
    /// "About to ring": this long before the scheduled alarm.
    static let alarmSoonWindow: TimeInterval = 15 * 60
    static let maxPerJourney = 6
    /// Bands at or above this are "all clear": moving between them is not news.
    static let clearBand = 9

    struct Verdict: Sendable, Equatable {
        var notify: Bool
        var previousBand: Int
        var band: Int
        /// The state to store (changed only when `notify`).
        var state: OddsBandState
    }

    /// 0...10: 0.62 → 6, 0.9 → 9, 1 → 10.
    static func band(for pOnTime: Double) -> Int {
        let p = pOnTime.isFinite ? min(1, max(0, pOnTime)) : 0
        return Int((p * 10 + 1e-9).rounded(.down))
    }

    /// The end of the quiet period: the normal wake, or 15 min before an earlier alarm.
    static func quietUntil(occurrence: Date, alarmAt: Date?) -> Date {
        guard let alarmAt else { return occurrence }
        return min(occurrence, alarmAt.addingTimeInterval(-alarmSoonWindow))
    }

    static func evaluate(pOnTime: Double, state: OddsBandState?, occurrence: Date, alarmAt: Date?,
                         now: Date) -> Verdict {
        var current: OddsBandState
        if let state, abs(state.occurrence.timeIntervalSince(occurrence)) < 60 {
            current = state
        } else {
            current = OddsBandState(occurrence: occurrence, band: 10, lastNotifiedAt: nil, count: 0)
        }
        let band = band(for: pOnTime)
        let previous = current.band
        let silent = Verdict(notify: false, previousBand: previous, band: band, state: current)

        guard band != previous, min(band, previous) < clearBand else { return silent }
        guard now >= quietUntil(occurrence: occurrence, alarmAt: alarmAt) else { return silent }
        if let last = current.lastNotifiedAt, now.timeIntervalSince(last) < minimumInterval { return silent }
        guard current.count < maxPerJourney else { return silent }

        current.band = band
        current.lastNotifiedAt = now
        current.count += 1
        return Verdict(notify: true, previousBand: previous, band: band, state: current)
    }
}
