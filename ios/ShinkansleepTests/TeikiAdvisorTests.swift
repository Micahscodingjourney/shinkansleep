//
//  TeikiAdvisorTests.swift
//  ShinkansleepTests
//
//  Wave 3 (report): commuter pass (定期) vs IC pay-per-ride, and the parallel route.
//

import Foundation
import Testing
@testable import Shinkansleep

private let tokyo: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
    return calendar
}()

/// The body GET /v1/fares?from=shibuya&to=ueno answers (backend/test/fares.test.ts fixture).
private let faresJSON = """
{"from":"shibuya","to":"ueno","options":[
 {"id":"tokyo-metro","operator":"TokyoMetro","lines":["metroGinza"],"ticketFare":260,"icFare":252,
  "commuterPass":{"oneMonth":9590,"threeMonths":27330,"sixMonths":51780},"distanceKm":null,"source":"odpt","estimate":true,
  "tableVersion":"tokyo-subway-2026-estimate"},
 {"id":"jr-east","operator":"JR-East","lines":["yamanote","futureLine"],"ticketFare":260,"icFare":253,
  "commuterPass":{"oneMonth":7700,"threeMonths":21940,"sixMonths":41580},"distanceKm":12.2,"source":"table","estimate":true,
  "tableVersion":"jreast-kansen-2026-03-estimate"}
],"notes":["JR East fares are estimates from a fare-band table on the shortest route."],"generatedAt":"2026-12-18T12:00:00.000Z"}
"""

private func table() throws -> FareTable { try FareTable.decode(Data(faresJSON.utf8)) }

private func quote(_ id: String, ic: Int, pass: FareQuote.CommuterPass?, lines: [String], estimate: Bool = false) -> FareQuote {
    FareQuote(id: id, operatorName: id, lines: lines, ticketFare: ic, icFare: ic, commuterPass: pass, distanceKm: nil,
              source: "odpt", estimate: estimate, tableVersion: nil)
}

@Suite("Teiki advisor")
struct TeikiAdvisorTests {
    @Test func decodesTheFaresBody() throws {
        let t = try table()
        #expect(t.options.count == 2)
        #expect(t.options[0].operatorName == "TokyoMetro")
        #expect(t.options[0].distanceKm == nil)
        #expect(t.options[1].distanceKm == 12.2)
        #expect(t.options[1].appLines == [.yamanote]) // unknown ids are dropped
        #expect(t.options[1].commuterPass?.oneMonth == 7700)
    }

    @Test func costAndBreakEven() {
        let q = quote("jr", ic: 200, pass: FareQuote.CommuterPass(oneMonth: 6000, threeMonths: 17100, sixMonths: 32400), lines: ["yamanote"])
        let few = TeikiAdvisor.cost(of: q, ridesPerMonth: 20)
        #expect(few.payPerRideYen == 4000)
        #expect(few.bestTerm == .sixMonths)
        #expect(few.passPerMonthYen == 5400)
        #expect(few.breakEvenRides == 31) // 30 rides = 6000, the pass wins from the 31st
        #expect(!few.passWins)
        #expect(few.bestMonthlyYen == 4000)
        #expect(few.monthlySavingYen == 1400)

        let many = TeikiAdvisor.cost(of: q, ridesPerMonth: 42)
        #expect(many.passWins)
        #expect(many.bestMonthlyYen == 5400)
        #expect(many.monthlySavingYen == 8400 - 5400)
    }

    @Test func noPassPriceMeansPayPerRide() {
        let q = quote("tokyu", ic: 230, pass: nil, lines: ["tokyuToyoko"])
        let c = TeikiAdvisor.cost(of: q, ridesPerMonth: 40)
        #expect(c.bestTerm == nil && c.passPerMonthYen == nil && c.breakEvenRides == nil)
        #expect(!c.passWins)
        #expect(c.bestMonthlyYen == 9200)
        #expect(c.monthlySavingYen == 0)
    }

    @Test func picksTheUsersOperatorAndTheParallelRoute() throws {
        let t = try table()
        let advice = TeikiAdvisor.advise(fares: t.options, userLines: [.metroGinza], ridesPerMonth: 40,
                                         lateRates: [.metroGinza: 0.08, .yamanote: 0.05])
        #expect(advice.current?.option.id == "tokyo-metro")
        #expect(advice.others.map(\.option.id) == ["jr-east"])
        let parallel = try #require(advice.parallel)
        // Metro: 40 × 252 = 10080 vs 6-month 51780 / 6 = 8630 → 8630. JR: 41580 / 6 = 6930.
        #expect(parallel.current.bestMonthlyYen == 8630)
        #expect(parallel.alternative.bestMonthlyYen == 6930)
        #expect(parallel.monthlyCheaperYen == 1700)
        #expect(parallel.lateLessPoints == 3)
        #expect(advice.isEstimate)
        #expect(advice.ridesPerMonth == 40)
    }

    @Test func noCurrentOptionWhenNoLineMatches() throws {
        let advice = TeikiAdvisor.advise(fares: try table().options, userLines: [.keikyuMain], ridesPerMonth: 20)
        #expect(advice.current == nil)
        #expect(advice.parallel == nil)
        #expect(advice.others.count == 2)
        #expect(advice.others.first?.option.id == "tokyo-metro") // cheapest first at 20 rides (5040 vs 5060)
    }

    @Test func lateRatesAreOptional() throws {
        let advice = TeikiAdvisor.advise(fares: try table().options, userLines: [.yamanote], ridesPerMonth: 20)
        #expect(advice.current?.option.id == "jr-east")
        #expect(advice.parallel?.lateLessPoints == nil)
        #expect(advice.parallel?.alternative.option.id == "tokyo-metro")
    }

    @Test func lateRateOfARoute() {
        #expect(TeikiAdvisor.lateRate(of: [.yamanote, .metroGinza], rates: [.yamanote: 0.1, .metroGinza: 0.3]) == 0.3)
        #expect(TeikiAdvisor.lateRate(of: [.yamanote], rates: [:]) == nil)
        #expect(TeikiAdvisor.lateRate(of: [.yamanote], rates: [.yamanote: 1.7]) == 1)
    }

    @Test func ridesFromTheJournalOrTheSchedule() {
        var plan = TrainPlan.sample()
        plan.weekdays = TrainPlan.weekdaysMonToFri
        let november = ReportMonth(year: 2026, month: 11)
        let recorded = TeikiAdvisor.ridesPerMonth(recordedMornings: 18, plan: plan, month: november, calendar: tokyo)
        #expect(recorded.rides == 36 && !recorded.estimated)
        // November 2026 has 21 weekdays (Mon 2 … Mon 30).
        #expect(TeikiAdvisor.scheduledDays(plan: plan, month: november, calendar: tokyo) == 21)
        let scheduled = TeikiAdvisor.ridesPerMonth(recordedMornings: 0, plan: plan, month: november, calendar: tokyo)
        #expect(scheduled.rides == 42 && scheduled.estimated)
        plan.weekdays = []
        #expect(TeikiAdvisor.scheduledDays(plan: plan, month: november, calendar: tokyo) == 0)
        #expect(TeikiAdvisor.ridesPerMonth(recordedMornings: 0, plan: nil, month: november, calendar: tokyo).rides == 0)
    }
}
