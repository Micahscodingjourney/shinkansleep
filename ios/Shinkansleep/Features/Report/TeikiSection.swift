//
//  TeikiSection.swift
//  Shinkansleep — Features/Report
//
//  Wave 3 (report): "Should you buy a 定期?" under the monthly report. Fares from
//  `GET /v1/fares` (two station slugs leave the phone, nothing else), the ride count from the
//  user's own journal (`CommuteReport.morningsByPlan`), lateness P(≥ 10 min) from the delay
//  distributions for tomorrow's departure. The verdict is `TeikiAdvisor`'s; numbers come from code.
//

import SwiftUI

struct TeikiSection: View {
    var report: CommuteReport
    var plans: [TrainPlan]
    var calendar: Calendar
    var baseURL: URL

    private enum Phase: Equatable {
        case idle, loading, noRoute, noFares
        case ready(TeikiAdvice)
    }

    @State private var phase: Phase = .idle

    /// The morning plan with the most mornings this month that has both stations.
    private var plan: TrainPlan? {
        plans.filter { $0.kind == .morning && route(for: $0) != nil }
            .max { (report.morningsByPlan[$0.id] ?? 0) < (report.morningsByPlan[$1.id] ?? 0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Commuter pass (定期) or IC card?", systemImage: "creditcard.fill")
                .font(.system(.headline, design: .rounded))
                .foregroundStyle(Theme.ink)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .task(id: TaskKey(month: report.month, planID: plan?.id, mornings: report.mornings)) { await load() }
    }

    private struct TaskKey: Hashable {
        var month: ReportMonth
        var planID: UUID?
        var mornings: Int
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .idle, .loading:
            ProgressView()
                .frame(maxWidth: .infinity)
        case .noRoute:
            Text("Add a departure and an arrival station to a morning train to compare a commuter pass with paying by IC card.")
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        case .noFares:
            Text("No fares found for this route right now. Fares are known for JR East, Tokyo Metro, Toei and some private lines when one operator covers the whole trip.")
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        case .ready(let advice):
            adviceView(advice)
        }
    }

    // MARK: Advice

    @ViewBuilder
    private func adviceView(_ advice: TeikiAdvice) -> some View {
        if let plan, let route = route(for: plan) {
            Text("\(route.fromName) → \(route.toName) · ^[\(advice.ridesPerMonth) ride](inflect: true) a month")
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(Theme.secondaryInk)
        }
        if advice.ridesAreEstimated {
            Text("Ride count from your train's schedule, two rides a day.")
                .font(.system(.caption, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
        }
        if let current = advice.current {
            costRow(current, highlight: true)
            verdict(current)
        }
        if let parallel = advice.parallel {
            parallelView(parallel)
        } else if advice.current == nil {
            ForEach(advice.others, id: \.option.id) { costRow($0, highlight: false) }
        }
        Text(advice.isEstimate
             ? "Fares marked ≈ come from fare tables and may be a little off. Check at the station before you buy."
             : "Adult IC fares from ODPT. Check at the station before you buy.")
            .font(.system(.caption, design: .rounded))
            .foregroundStyle(Theme.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func costRow(_ cost: TeikiCost, highlight: Bool) -> some View {
        let mark = cost.option.estimate ? "≈ " : ""
        return VStack(alignment: .leading, spacing: 4) {
            Text(cost.option.operatorDisplayName)
                .font(.system(.subheadline, design: .rounded, weight: .bold))
                .foregroundStyle(highlight ? Theme.blue : Theme.ink)
            Text("IC card: \(mark)\(yen(cost.option.icFare)) × \(cost.ridesPerMonth) = \(mark)\(yen(cost.payPerRideYen)) a month")
                .font(.system(.footnote, design: .rounded))
                .foregroundStyle(Theme.ink)
            if let perMonth = cost.passPerMonthYen, let term = cost.bestTerm {
                Text("Pass: \(mark)\(yen(perMonth)) a month (\(term.label))")
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(Theme.ink)
            } else {
                Text("No commuter-pass price for this operator yet.")
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func verdict(_ cost: TeikiCost) -> some View {
        if cost.passPerMonthYen != nil {
            if cost.passWins, let term = cost.bestTerm {
                Label("A \(term.label) pass saves about \(yen(cost.monthlySavingYen)) a month.", systemImage: "checkmark.circle.fill")
                    .font(.system(.subheadline, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.green)
            } else {
                Label("Paying by IC card saves about \(yen(cost.monthlySavingYen)) a month.", systemImage: "creditcard")
                    .font(.system(.subheadline, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.blue)
            }
            if let rides = cost.breakEvenRides {
                Text("A 1-month pass pays off from \(rides) rides a month.")
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
            }
        }
    }

    @ViewBuilder
    private func parallelView(_ parallel: ParallelRouteComparison) -> some View {
        let name = parallel.alternative.option.operatorDisplayName
        VStack(alignment: .leading, spacing: 6) {
            Text("Parallel route")
                .font(.system(.caption, design: .rounded, weight: .bold))
                .foregroundStyle(Theme.secondaryInk)
                .textCase(.uppercase)
            costRow(parallel.alternative, highlight: false)
            Group {
                if parallel.monthlyCheaperYen > 0 {
                    Text("Riding \(name) costs \(yen(parallel.monthlyCheaperYen)) less a month.")
                } else if parallel.monthlyCheaperYen < 0 {
                    Text("Riding \(name) costs \(yen(-parallel.monthlyCheaperYen)) more a month.")
                } else {
                    Text("Riding \(name) costs the same.")
                }
            }
            .font(.system(.subheadline, design: .rounded, weight: .semibold))
            .foregroundStyle(Theme.ink)
            if let points = parallel.lateLessPoints {
                Group {
                    if points > 0 {
                        Text("It is 10+ min late \(points)% less often.")
                    } else if points < 0 {
                        Text("It is 10+ min late \(-points)% more often.")
                    } else {
                        Text("It is late about as often as your line.")
                    }
                }
                .font(.system(.footnote, design: .rounded))
                .foregroundStyle(points > 0 ? Theme.green : Theme.secondaryInk)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.cream, in: .rect(cornerRadius: 16))
    }

    // MARK: Loading

    private struct Route {
        var from: String
        var to: String
        var fromName: String
        var toName: String
    }

    private func route(for plan: TrainPlan) -> Route? {
        guard let from = StationCatalog.match(name: plan.departureStation),
              let arrival = plan.arrivalStation, let to = StationCatalog.match(name: arrival),
              from.id != to.id else { return nil }
        let japanese = ExperienceStore.prefersJapanese
        return Route(from: from.id, to: to.id, fromName: japanese ? from.nameJa : from.nameEn,
                     toName: japanese ? to.nameJa : to.nameEn)
    }

    private func load() async {
        guard let plan, let route = route(for: plan) else {
            phase = .noRoute
            return
        }
        phase = .loading
        guard let table = await FaresClient(baseURL: baseURL).fetch(from: route.from, to: route.to) else {
            phase = .noFares
            return
        }
        let rides = TeikiAdvisor.ridesPerMonth(recordedMornings: report.morningsByPlan[plan.id] ?? 0, plan: plan,
                                               month: report.month, calendar: calendar)
        let lines = Array(Set(table.options.flatMap(\.appLines) + plan.legLines)).prefix(6)
        let rates = await lateRates(lines: Array(lines), plan: plan)
        phase = .ready(TeikiAdvisor.advise(fares: table.options, userLines: plan.legLines, ridesPerMonth: rides.rides,
                                           ridesAreEstimated: rides.estimated, lateRates: rates))
    }

    /// P(≥ 10 min late) per line around tomorrow's departure (no live conditioning). Missing lines are left out.
    private func lateRates(lines: [ShinkansenLine], plan: TrainPlan) async -> [ShinkansenLine: Double] {
        let now = Date()
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) else { return [:] }
        let wake = WakePlanner.wakeDate(for: plan, onDayOf: tomorrow, calendar: calendar)
        let at = WakePlanner.departureDate(for: plan, wakeDate: wake, calendar: calendar)
        let client = DelayAPIClient(baseURL: baseURL)
        var rates: [ShinkansenLine: Double] = [:]
        for line in lines {
            if let distribution = try? await client.delayDistribution(line: line, at: at) {
                rates[line] = distribution.probability(atLeast: 10)
            }
        }
        return rates
    }

    private func yen(_ amount: Int) -> String {
        amount.formatted(.currency(code: "JPY").precision(.fractionLength(0)))
    }
}

extension PassTerm {
    var label: String {
        switch self {
        case .oneMonth: String(localized: "1-month")
        case .threeMonths: String(localized: "3-month")
        case .sixMonths: String(localized: "6-month")
        }
    }
}

extension FareQuote {
    /// "JR East", "Tokyo Metro", … (the operator name the rider knows).
    @MainActor var operatorDisplayName: String {
        let japanese = ExperienceStore.prefersJapanese
        switch id {
        case "jr-east": return japanese ? "JR東日本" : "JR East"
        case "tokyo-metro": return japanese ? "東京メトロ" : "Tokyo Metro"
        case "toei": return japanese ? "都営地下鉄" : "Toei Subway"
        case "tokyu": return japanese ? "東急" : "Tōkyū"
        case "keikyu": return japanese ? "京急" : "Keikyū"
        case "sotetsu": return japanese ? "相鉄" : "Sōtetsu"
        case "yokohama-municipal": return japanese ? "横浜市営地下鉄" : "Yokohama Subway"
        case "minatomirai": return japanese ? "みなとみらい線" : "Minatomirai Line"
        default: return operatorName
        }
    }
}
