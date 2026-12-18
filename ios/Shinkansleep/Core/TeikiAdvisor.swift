//
//  TeikiAdvisor.swift
//  Shinkansleep — Core
//
//  Wave 3 (report, docs/WAVE3.md §6): commuter pass (定期) or pay per ride with the IC card?
//  Pure. Fares come from `GET /v1/fares?from=&to=` (docs/API.md), one option per operator; the ride
//  count comes from the user's own wake journal (`CommuteReport.morningsByPlan`), two rides per
//  commuting day (there and back). Lateness for the parallel-route comparison is P(≥ 10 min late)
//  per line from the delay distributions, the same source for both routes so the comparison is fair.
//
//  Informational only: nothing here touches an alarm.
//

import Foundation

// MARK: - Wire types (GET /v1/fares)

/// One operator's fares between two stations.
struct FareQuote: Codable, Sendable, Equatable, Identifiable {
    struct CommuterPass: Codable, Sendable, Equatable {
        var oneMonth: Int
        var threeMonths: Int
        var sixMonths: Int
    }

    /// "jr-east", "tokyo-metro", "toei", …
    var id: String
    /// "JR-East", "TokyoMetro", "Toei", …
    var operatorName: String
    /// App line ids (raw `ShinkansenLine` values).
    var lines: [String]
    var ticketFare: Int
    var icFare: Int
    var commuterPass: CommuterPass?
    var distanceKm: Double?
    /// "odpt" or "table".
    var source: String
    /// True when a number comes from a hand-entered table: show "about ¥".
    var estimate: Bool
    var tableVersion: String?

    enum CodingKeys: String, CodingKey {
        case id, lines, ticketFare, icFare, commuterPass, distanceKm, source, estimate, tableVersion
        case operatorName = "operator"
    }

    /// The lines this app knows (unknown ids from a newer server are dropped).
    var appLines: [ShinkansenLine] { lines.compactMap(ShinkansenLine.init(rawValue:)) }
}

/// `GET /v1/fares` body.
struct FareTable: Codable, Sendable, Equatable {
    var from: String
    var to: String
    var options: [FareQuote]
    var notes: [String]
    var generatedAt: String

    static func decode(_ data: Data) throws -> FareTable {
        try JSONDecoder().decode(FareTable.self, from: data)
    }
}

// MARK: - Advice

enum PassTerm: String, Codable, Sendable, CaseIterable {
    case oneMonth, threeMonths, sixMonths

    var months: Int {
        switch self {
        case .oneMonth: 1
        case .threeMonths: 3
        case .sixMonths: 6
        }
    }
}

/// What one operator's route costs a month at the user's ride count.
struct TeikiCost: Sendable, Equatable {
    var option: FareQuote
    var ridesPerMonth: Int
    /// IC fare × rides.
    var payPerRideYen: Int
    /// The pass term with the lowest price per month, nil without pass prices.
    var bestTerm: PassTerm?
    /// That term's price divided by its months (rounded to the yen).
    var passPerMonthYen: Int?
    /// Rides a month from which the 1-month pass is cheaper than paying per ride.
    var breakEvenRides: Int?

    /// True when the best pass costs less than paying per ride this month.
    var passWins: Bool { passPerMonthYen.map { $0 < payPerRideYen } ?? false }

    /// The cheaper of the two ways to pay, per month.
    var bestMonthlyYen: Int { min(payPerRideYen, passPerMonthYen ?? payPerRideYen) }

    /// What the cheaper way saves over the other, per month (0 without pass prices).
    var monthlySavingYen: Int { passPerMonthYen.map { abs(payPerRideYen - $0) } ?? 0 }
}

/// "A pass on the parallel route costs ¥X less and is late Y% less often."
struct ParallelRouteComparison: Sendable, Equatable {
    var current: TeikiCost
    var alternative: TeikiCost
    /// current.bestMonthlyYen − alternative.bestMonthlyYen (positive: the alternative is cheaper).
    var monthlyCheaperYen: Int
    /// P(≥ 10 min late) of each route, when known.
    var currentLateRate: Double?
    var alternativeLateRate: Double?

    /// (current − alternative) late rate in percentage points, rounded; positive: the alternative is late less often.
    var lateLessPoints: Int? {
        guard let currentLateRate, let alternativeLateRate else { return nil }
        return Int(((currentLateRate - alternativeLateRate) * 100).rounded())
    }
}

struct TeikiAdvice: Sendable, Equatable {
    var ridesPerMonth: Int
    /// True when the ride count is the plan's schedule rather than recorded mornings.
    var ridesAreEstimated: Bool
    /// The operator the user rides now.
    var current: TeikiCost?
    /// The other operators between the same stations, cheapest first.
    var others: [TeikiCost]
    var parallel: ParallelRouteComparison?
    /// Any number from a hand-entered table.
    var isEstimate: Bool
}

enum TeikiAdvisor {
    static let ridesPerCommuteDay = 2

    /// Rides a month: the recorded commuting mornings when there are any, else the plan's scheduled
    /// weekdays in the month (holidays not removed). Returns the count and whether it is estimated.
    static func ridesPerMonth(recordedMornings: Int, plan: TrainPlan?, month: ReportMonth,
                              calendar: Calendar) -> (rides: Int, estimated: Bool) {
        if recordedMornings > 0 { return (recordedMornings * ridesPerCommuteDay, false) }
        guard let plan else { return (0, true) }
        return (scheduledDays(plan: plan, month: month, calendar: calendar) * ridesPerCommuteDay, true)
    }

    /// Days in `month` whose weekday the plan repeats on (0 for one-off plans).
    static func scheduledDays(plan: TrainPlan, month: ReportMonth, calendar: Calendar) -> Int {
        guard !plan.weekdays.isEmpty, let range = month.interval(calendar: calendar) else { return 0 }
        var count = 0
        var day = range.start
        while day < range.end {
            if plan.weekdays.contains(calendar.component(.weekday, from: day)) { count += 1 }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return count
    }

    static func cost(of option: FareQuote, ridesPerMonth: Int) -> TeikiCost {
        let rides = max(0, ridesPerMonth)
        let payPerRide = max(0, option.icFare) * rides
        var bestTerm: PassTerm?
        var perMonth: Int?
        if let pass = option.commuterPass {
            let terms: [(PassTerm, Int)] = [(.oneMonth, pass.oneMonth), (.threeMonths, pass.threeMonths), (.sixMonths, pass.sixMonths)]
            for (term, price) in terms where price > 0 {
                let monthly = Int((Double(price) / Double(term.months)).rounded())
                if perMonth == nil || monthly < perMonth! {
                    perMonth = monthly
                    bestTerm = term
                }
            }
        }
        var breakEven: Int?
        if let oneMonth = option.commuterPass?.oneMonth, oneMonth > 0, option.icFare > 0 {
            // Smallest n with n × IC fare > 1-month price.
            breakEven = oneMonth / option.icFare + 1
        }
        return TeikiCost(option: option, ridesPerMonth: rides, payPerRideYen: payPerRide, bestTerm: bestTerm,
                         passPerMonthYen: perMonth, breakEvenRides: breakEven)
    }

    /// The option the user rides now: the one serving most of the plan's lines; nil when none does.
    static func currentOption(in options: [FareQuote], userLines: [ShinkansenLine]) -> FareQuote? {
        let wanted = Set(userLines)
        let scored = options.map { option in (option, Set(option.appLines).intersection(wanted).count) }
        guard let best = scored.max(by: { $0.1 < $1.1 }), best.1 > 0 else { return nil }
        return best.0
    }

    /// P(≥ 10 min late) for a route: the worst of its lines we have a rate for (any late leg makes you late).
    static func lateRate(of lines: [ShinkansenLine], rates: [ShinkansenLine: Double]) -> Double? {
        let known = lines.compactMap { rates[$0] }.filter(\.isFinite)
        return known.max().map { min(1, max(0, $0)) }
    }

    /// The whole comparison. `userLines` are the plan's lines; `lateRates` P(≥ 10 min late) per line.
    static func advise(fares: [FareQuote], userLines: [ShinkansenLine], ridesPerMonth: Int,
                       ridesAreEstimated: Bool = false,
                       lateRates: [ShinkansenLine: Double] = [:]) -> TeikiAdvice {
        let currentQuote = currentOption(in: fares, userLines: userLines)
        let current = currentQuote.map { cost(of: $0, ridesPerMonth: ridesPerMonth) }
        let others = fares.filter { $0.id != currentQuote?.id }
            .map { cost(of: $0, ridesPerMonth: ridesPerMonth) }
            .sorted { ($0.bestMonthlyYen, $0.option.id) < ($1.bestMonthlyYen, $1.option.id) }

        var parallel: ParallelRouteComparison?
        if let current, let alternative = others.first(where: { $0.passPerMonthYen != nil }) ?? others.first {
            let currentLines = Set(current.option.appLines).intersection(userLines)
            parallel = ParallelRouteComparison(
                current: current, alternative: alternative,
                monthlyCheaperYen: current.bestMonthlyYen - alternative.bestMonthlyYen,
                currentLateRate: lateRate(of: currentLines.isEmpty ? current.option.appLines : Array(currentLines), rates: lateRates),
                alternativeLateRate: alternativeLate(alternative.option, rates: lateRates))
        }
        let estimate = ([current].compactMap { $0 } + others).contains { $0.option.estimate }
        return TeikiAdvice(ridesPerMonth: max(0, ridesPerMonth), ridesAreEstimated: ridesAreEstimated,
                           current: current, others: others, parallel: parallel, isEstimate: estimate)
    }

    /// The alternative's rider picks its best line, so the least-late line counts.
    private static func alternativeLate(_ option: FareQuote, rates: [ShinkansenLine: Double]) -> Double? {
        let known = option.appLines.compactMap { rates[$0] }.filter(\.isFinite)
        return known.min().map { min(1, max(0, $0)) }
    }
}
