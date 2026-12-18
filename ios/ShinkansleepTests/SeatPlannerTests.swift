//
//  SeatPlannerTests.swift
//  ShinkansleepTests
//
//  Wave 2 (seats): the car chooser (sleep vs fast exit), the headline built from numbers,
//  the ride query for a plan, the "got a seat?" window after the ride and wire decoding.
//  Asia/Tokyo calendar.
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

/// Wednesday 2026-12-16 in Tokyo.
private func at(_ hour: Int, _ minute: Int, day: Int = 16) -> Date {
    tokyo.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
}

private func car(_ n: Int, _ p: Double, exit nearExit: Bool = false) -> SeatCarOdds {
    SeatCarOdds(car: n, pSeat: p, nearExit: nearExit, note: nil)
}

/// Car 1 has the best seat odds; car 4 stops by the Karasuma exit with poor odds.
private let cars = [car(1, 0.62), car(2, 0.55), car(3, 0.40), car(4, 0.20, exit: true)]
private let karasuma = SeatsAnswer.ExitCar(car: 4, exitName: "Karasuma")

private func commute(line: ShinkansenLine = .metroTozai, to: String? = "Otemachi", ride: Int? = 25) -> TrainPlan {
    var plan = TrainPlan(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000AB")!, label: "Work",
                         line: line, departureStation: "Kasai",
                         departureTime: DateComponents(hour: 7, minute: 40),
                         weekdays: [2, 3, 4, 5, 6], normalWakeTime: DateComponents(hour: 7, minute: 0),
                         prepMinutes: 30, maxExtraSleepMinutes: 30, isEnabled: true)
    plan.arrivalStation = to
    plan.firstLegRideMinutes = ride
    return plan
}

@Suite("Seat planner: choosing a car")
struct SeatChooserTests {
    @Test func sleepPicksTheBestSeat() throws {
        let choice = try #require(SeatPlanner.choose(cars: cars, exitCar: karasuma, preference: .sleep))
        #expect(choice.car == 1)
        #expect(choice.percent == 62)
        #expect(choice.why == .bestSeat)
        #expect(choice.exitName == nil)
    }

    @Test func fastExitTradesSeatOddsForTheExit() throws {
        let choice = try #require(SeatPlanner.choose(cars: cars, exitCar: karasuma, preference: .fastExit))
        #expect(choice.car == 4)
        #expect(choice.nearExit)
        #expect(choice.exitName == "Karasuma")
        #expect(choice.why == .byExit(seatPointsGivenUp: 42))
    }

    @Test func noTradeOffWhenTheBestSeatIsByTheExit() throws {
        let both = [car(1, 0.3), car(2, 0.7, exit: true), car(3, 0.5)]
        let exitCar = SeatsAnswer.ExitCar(car: 2, exitName: "West")
        for preference in SeatPreference.allCases {
            let choice = try #require(SeatPlanner.choose(cars: both, exitCar: exitCar, preference: preference))
            #expect(choice.car == 2)
            #expect(choice.why == .bestSeatByExit)
        }
    }

    @Test func withoutExitDataBothPreferencesPickTheBestSeat() throws {
        let shinkansen = [car(1, 0.6), car(2, 0.56), car(3, 0.53)]
        #expect(SeatPlanner.choose(cars: shinkansen, exitCar: nil, preference: .fastExit)?.car == 1)
        #expect(SeatPlanner.choose(cars: shinkansen, exitCar: nil, preference: .sleep)?.car == 1)
    }

    @Test func tiesGoToTheLowerCarAndJunkIsIgnored() throws {
        let tied = [car(5, 0.4), car(2, 0.4), car(0, 0.99), SeatCarOdds(car: 3, pSeat: .nan, nearExit: false)]
        #expect(SeatPlanner.choose(cars: tied, exitCar: nil, preference: .sleep)?.car == 2)
        #expect(SeatPlanner.choose(cars: [], exitCar: nil, preference: .sleep) == nil)
    }

    @Test func exitClosenessFallsOffOverHalfTheTrain() {
        let ten = (1...10).map { car($0, 0.5) }
        let exitCar = SeatsAnswer.ExitCar(car: 3, exitName: "A1")
        #expect(SeatPlanner.exitCloseness(car: ten[2], exitCar: exitCar, carCount: 10) == 1)
        #expect(SeatPlanner.exitCloseness(car: ten[3], exitCar: exitCar, carCount: 10) == 0.8)
        #expect(SeatPlanner.exitCloseness(car: ten[9], exitCar: exitCar, carCount: 10) == 0)
        #expect(SeatPlanner.exitCloseness(car: ten[9], exitCar: nil, carCount: 10) == 0)
    }
}

@Suite("Seat planner: words")
struct SeatWordsTests {
    @Test func headlineUsesTheChoiceNumbers() throws {
        let fast = try #require(SeatPlanner.choose(cars: [car(3, 0.6), car(4, 0.2)], exitCar: SeatsAnswer.ExitCar(car: 3, exitName: "Karasuma"),
                                                   preference: .sleep))
        #expect(SeatPlanner.headline(fast) == "Car 3: 60% chance of a seat, stops by the Karasuma exit")
        #expect(SeatPlanner.headline(fast, japanese: true) == "3号車：座れる確率60%、Karasumaの出口のそば")
        let plain = try #require(SeatPlanner.choose(cars: cars, exitCar: karasuma, preference: .sleep))
        #expect(SeatPlanner.headline(plain) == "Car 1: 62% chance of a seat")
        #expect(SeatPlanner.tradeOff(plain) == nil)
        let traded = try #require(SeatPlanner.choose(cars: cars, exitCar: karasuma, preference: .fastExit))
        #expect(SeatPlanner.tradeOff(traded) == "42 points lower seat odds, but you're first off.")
    }

    @Test func percentIsClampedAndRounded() {
        #expect(SeatPlanner.percent(0.625) == 63)
        #expect(SeatPlanner.percent(1.4) == 100)
        #expect(SeatPlanner.percent(-1) == 0)
        #expect(SeatPlanner.percent(.infinity) == 0)
    }
}

@Suite("Seat planner: plans and reports")
struct SeatPlanTests {
    @Test func supportedLines() {
        #expect(SeatPlanner.supports(.tokaido))
        #expect(SeatPlanner.supports(.metroTozai))
        #expect(SeatPlanner.supports(.toeiOedo))
        #expect(!SeatPlanner.supports(.tohoku))
        #expect(!SeatPlanner.supports(.yamanote))
    }

    @Test func queryIsTheNextRideOfTheFirstLeg() throws {
        let q = try #require(SeatPlanner.query(for: commute(), after: at(6, 0), calendar: tokyo))
        #expect(q.line == .metroTozai)
        #expect(q.at == at(7, 40))
        #expect(q.from == "kasai")
        #expect(q.to == "otemachi")
        // After today's departure: tomorrow's ride.
        let later = try #require(SeatPlanner.query(for: commute(), after: at(9, 0), calendar: tokyo))
        #expect(later.at == at(7, 40, day: 17))
    }

    @Test func queryStopsAtTheFirstChange() throws {
        var plan = commute(to: "Shibuya")
        plan.transfers = [PlanLeg(line: .metroHanzomon, fromStation: "Otemachi",
                                  departureTime: DateComponents(hour: 8, minute: 10), rideMinutes: 15)]
        #expect(SeatPlanner.firstLegDestination(of: plan) == "Otemachi")
    }

    @Test func noQueryForUnsupportedOrIncompletePlans() {
        #expect(SeatPlanner.query(for: commute(line: .yamanote), after: at(6, 0), calendar: tokyo) == nil)
        #expect(SeatPlanner.query(for: commute(to: nil), after: at(6, 0), calendar: tokyo) == nil)
        var off = commute()
        off.isEnabled = false
        #expect(SeatPlanner.query(for: off, after: at(6, 0), calendar: tokyo) == nil)
    }

    @Test func stationParameterPrefersCatalogIds() {
        #expect(SeatPlanner.stationParameter("Shinagawa") == "shinagawa")
        #expect(SeatPlanner.stationParameter("Zzyzx Qwerty · 存在しない") == "Zzyzx Qwerty")
    }

    @Test func reportWindowOpensAfterTheRideForThreeHours() throws {
        let plan = commute()
        // Departs 7:40, 25 min ride: ask from 8:05 to 11:05.
        #expect(SeatPlanner.reportWindow(for: plan, now: at(8, 0), calendar: tokyo) == nil)
        let open = try #require(SeatPlanner.reportWindow(for: plan, now: at(8, 30), calendar: tokyo))
        #expect(open.ride.at == at(7, 40))
        #expect(open.window.start == at(8, 5))
        #expect(open.window.end == at(11, 5))
        #expect(SeatPlanner.reportWindow(for: plan, now: at(11, 30), calendar: tokyo) == nil)
        // Saturday: the weekday plan doesn't run.
        #expect(SeatPlanner.reportWindow(for: plan, now: at(8, 30, day: 19), calendar: tokyo) == nil)
        // Unknown ride length: 20 minutes.
        let unknown = try #require(SeatPlanner.reportWindow(for: commute(ride: nil), now: at(8, 30), calendar: tokyo))
        #expect(unknown.window.start == at(8, 0))
    }

    @Test func rideKeysDifferPerDeparture() {
        let id = UUID()
        #expect(SeatPlanner.rideKey(planID: id, departure: at(7, 40)) != SeatPlanner.rideKey(planID: id, departure: at(7, 40, day: 17)))
        #expect(SeatPlanner.rideKey(planID: id, departure: at(7, 40)) == SeatPlanner.rideKey(planID: id, departure: at(7, 40)))
    }

    @Test func preferenceDefaultsAndWeights() {
        #expect(SeatPreference.default == .sleep)
        #expect(SeatPreference.sleep.exitWeight < SeatPreference.fastExit.exitWeight)
        #expect(SeatReportKind.allCases.map(\.rawValue) == ["seat", "standing"])
    }
}

@Suite("Seat planner: wire")
struct SeatWireTests {
    @Test func decodesTheServerAnswer() throws {
        let json = """
        {"line":"metroTozai","from":"kasai","to":"otemachi","at":"2026-12-15T23:10:00.000Z",
         "cars":[{"car":1,"pSeat":0.13,"nearExit":false,"note":"Fewer people board here"},
                 {"car":3,"pSeat":0.07,"nearExit":true,"note":null}],
         "best":{"car":1,"pSeat":0.13,"reason":"Best seat odds of the 10 cars."},
         "exitCar":{"car":3,"exitName":"丸の内北口"},"source":"odpt+crowd","reports":5.2,
         "modelVersion":"seats-bb-v1","generatedAt":"2026-12-15T22:00:00.000Z"}
        """
        let answer = try JSONDecoder().decode(SeatsAnswer.self, from: Data(json.utf8))
        #expect(answer.cars.count == 2)
        #expect(answer.cars[1].note == nil)
        #expect(answer.exitCar?.exitName == "丸の内北口")
        #expect(answer.usesRiderReports)
        #expect(answer.reports == 5.2)
        let noExit = try JSONDecoder().decode(SeatsAnswer.self, from: Data("""
        {"cars":[],"best":{"car":1,"pSeat":0.6,"reason":"x"},"exitCar":null,"source":"prior"}
        """.utf8))
        #expect(noExit.exitCar == nil)
        #expect(!noExit.usesRiderReports)
    }
}
