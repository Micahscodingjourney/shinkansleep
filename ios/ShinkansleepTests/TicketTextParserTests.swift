//
//  TicketTextParserTests.swift
//  ShinkansleepTests
//
//  Realistic OCR samples of Japanese and English Shinkansen tickets.
//

import Foundation
import Testing
@testable import Shinkansleep

private func hm(_ hour: Int, _ minute: Int) -> DateComponents { DateComponents(hour: hour, minute: minute) }

@Suite("Ticket text parser — Japanese")
struct TicketParserJapaneseTests {
    @Test func paperTicketWithFareZones() {
        let d = TicketTextParser.parse(lines: [
            "乗車券・新幹線特急券",
            "東京都区内 → 仙台市内",
            "12月15日（７：１２発）（８：４４着）",
            "はやぶさ　５号　７号車　１２番Ａ席",
        ])
        #expect(d.trainName == "Hayabusa")
        #expect(d.trainNumber == 5)
        #expect(d.departureStation == "Tokyo")
        #expect(d.arrivalStation == "Sendai")
        #expect(d.departureTime == hm(7, 12))
        #expect(d.arrivalTime == hm(8, 44))
        #expect(d.car == 7)
        #expect(d.seat == "12A")
        #expect(d.line == .tohoku)
        #expect(d.confidence(for: .trainName) == 0.95)
        #expect(d.confidence(for: .departureTime) == 0.95)
        #expect(d.confidence(for: .departureStation) == 0.8)
        #expect(d.confidence(for: .line) == 0.95)
        #expect(d.isUsable)
        #expect(d.trainLabel == "Hayabusa 5")
    }

    @Test func fullWidthNozomi() {
        let d = TicketTextParser.parse(lines: ["のぞみ２２５号", "東京→新大阪", "１０：３３発　１３：００着", "３号車　１５番Ｅ席"])
        #expect(d.trainName == "Nozomi")
        #expect(d.trainNumber == 225)
        #expect(d.departureStation == "Tokyo")
        #expect(d.arrivalStation == "Shin-Osaka")
        #expect(d.departureTime == hm(10, 33))
        #expect(d.arrivalTime == hm(13, 0))
        #expect(d.car == 3)
        #expect(d.seat == "15E")
        #expect(d.line == .tokaido)
    }

    @Test func kanjiClockTimesAndLabelledStations() {
        let d = TicketTextParser.parse(lines: ["とき３２５号", "東京発 ７時０４分", "新潟着 ９時０２分", "１０号車 ３番Ｃ席"])
        #expect(d.trainName == "Toki")
        #expect(d.trainNumber == 325)
        #expect(d.departureStation == "Tokyo")
        #expect(d.arrivalStation == "Niigata")
        #expect(d.confidence(for: .departureStation) == 0.9)
        #expect(d.departureTime == hm(7, 4))
        #expect(d.arrivalTime == hm(9, 2))
        #expect(d.car == 10)
        #expect(d.seat == "3C")
        #expect(d.line == .joetsu)
    }

    @Test func timesLabelledAfterStations() {
        let d = TicketTextParser.parse(lines: ["やまびこ 51号", "東京 7:12発 → 仙台 9:20着"])
        #expect(d.departureTime == hm(7, 12))
        #expect(d.arrivalTime == hm(9, 20))
        #expect(d.departureStation == "Tokyo")
        #expect(d.arrivalStation == "Sendai")
        #expect(d.line == .tohoku)
    }

    @Test func bareSeatNextToCar() {
        let d = TicketTextParser.parse(lines: ["かもめ21号 武雄温泉 → 長崎", "7号車 3A"])
        #expect(d.trainName == "Kamome")
        #expect(d.trainNumber == 21)
        #expect(d.car == 7)
        #expect(d.seat == "3A")
        #expect(d.confidence(for: .seat) == 0.75)
        #expect(d.line == .nishiKyushu)
    }

    @Test func throughServiceUsesTheDepartureSegment() {
        let d = TicketTextParser.parse(lines: ["みずほ601号 新大阪→鹿児島中央"])
        #expect(d.trainName == "Mizuho")
        #expect(d.arrivalStation == "Kagoshima-Chuo")
        #expect(d.line == .sanyo)
        let fromHakata = TicketTextParser.parse(lines: ["さくら401号 博多→熊本"])
        #expect(fromHakata.line == .kyushu)
        let nozomiWest = TicketTextParser.parse(lines: ["のぞみ1号 新大阪→博多"])
        #expect(nozomiWest.line == .sanyo)
    }

    @Test func shortKanaNameInsideAWordIsIgnored() {
        let d = TicketTextParser.parse(lines: ["ときわ台", "東京→仙台"])
        #expect(d.trainName == nil)
        #expect(d.line == .tohoku)
        #expect(d.confidence(for: .line) == 0.75)
    }

    @Test func carNumberIsNotATrainNumber() {
        let d = TicketTextParser.parse(lines: ["こまち", "5号車 2番D席"])
        #expect(d.trainName == "Komachi")
        #expect(d.trainNumber == nil)
        #expect(d.car == 5)
        #expect(d.line == .akita)
    }

    @Test func standaloneTrainNumber() {
        let d = TicketTextParser.parse(lines: ["はくたか", "563号", "長野→金沢"])
        #expect(d.trainName == "Hakutaka")
        #expect(d.trainNumber == 563)
        #expect(d.confidence(for: .trainNumber) == 0.6)
        #expect(d.line == .hokuriku)
    }

    @Test func issueTimestampIsNotADepartureLabel() {
        let d = TicketTextParser.parse(lines: ["つばさ131号 東京→山形", "6:28 → 9:01", "発行 14:33"])
        #expect(d.departureTime == hm(6, 28))
        #expect(d.arrivalTime == hm(9, 1))
    }
}

@Suite("Ticket text parser — English")
struct TicketParserEnglishTests {
    @Test func eTicketWithArrow() {
        let d = TicketTextParser.parse(lines: ["Shinkansen Ticket", "HAYABUSA 5", "Tokyo 07:12 → Sendai 08:44", "Car 7  Seat 12-A"])
        #expect(d.trainName == "Hayabusa")
        #expect(d.trainNumber == 5)
        #expect(d.departureStation == "Tokyo")
        #expect(d.arrivalStation == "Sendai")
        #expect(d.departureTime == hm(7, 12))
        #expect(d.arrivalTime == hm(8, 44))
        #expect(d.confidence(for: .departureTime) == 0.6)
        #expect(d.car == 7)
        #expect(d.seat == "12A")
        #expect(d.line == .tohoku)
    }

    @Test func labelledReservation() {
        let d = TicketTextParser.parse(lines: [
            "Reservation details",
            "Train: Nozomi 23",
            "Departure: Shin-Osaka 10:21",
            "Arrival: Hakata 12:49",
            "Car No. 8, Seat No. 5E",
        ])
        #expect(d.trainName == "Nozomi")
        #expect(d.trainNumber == 23)
        #expect(d.departureStation == "Shin-Osaka")
        #expect(d.arrivalStation == "Hakata")
        #expect(d.confidence(for: .departureStation) == 0.9)
        #expect(d.departureTime == hm(10, 21))
        #expect(d.arrivalTime == hm(12, 49))
        #expect(d.confidence(for: .arrivalTime) == 0.95)
        #expect(d.car == 8)
        #expect(d.seat == "5E")
        #expect(d.line == .sanyo)
    }

    @Test func fromToAndDepArrOnOneLine() {
        let d = TicketTextParser.parse(text: "From Tokyo to Kanazawa\nKagayaki No.501  Dep 06:16 Arr 08:46")
        #expect(d.departureStation == "Tokyo")
        #expect(d.arrivalStation == "Kanazawa")
        #expect(d.trainNumber == 501)
        #expect(d.departureTime == hm(6, 16))
        #expect(d.arrivalTime == hm(8, 46))
        #expect(d.line == .hokuriku)
    }

    @Test func macronsAndSpacedStationNames() {
        let d = TicketTextParser.parse(lines: ["Hikari 641", "Tōkyō → Shin Ōsaka"])
        #expect(d.departureStation == "Tokyo")
        #expect(d.arrivalStation == "Shin-Osaka")
        #expect(d.line == .tokaido)
    }

    @Test func lineNamesAreNotStations() {
        let d = TicketTextParser.parse(lines: ["Yamagata Shinkansen", "Tsubasa 131", "Tokyo → Yamagata"])
        #expect(d.departureStation == "Tokyo")
        #expect(d.arrivalStation == "Yamagata")
        #expect(d.line == .yamagata)
    }

    @Test func clockTimeIsNotATrainNumber() {
        let d = TicketTextParser.parse(lines: ["Hayabusa 7:12"])
        #expect(d.trainName == "Hayabusa")
        #expect(d.trainNumber == nil)
        #expect(d.departureTime == hm(7, 12))
        #expect(d.confidence(for: .trainName) == 0.8)
    }

    @Test func tokyoIsNotToki() {
        #expect(TicketTextParser.parse(lines: ["Tokyo"]).trainName == nil)
    }

    @Test func invalidTimesAreIgnored() {
        let d = TicketTextParser.parse(lines: ["25:10 → 7:75"])
        #expect(d.departureTime == nil)
        #expect(d.arrivalTime == nil)
    }
}

@Suite("Ticket text parser — draft")
struct TicketDraftTests {
    @Test func unrelatedTextIsEmpty() {
        let d = TicketTextParser.parse(lines: ["Hello world", "", "Have a nice trip"])
        #expect(d == TicketDraft())
        #expect(d.missingFields == TicketField.allCases)
        #expect(!d.isUsable)
        #expect(d.trainLabel == nil)
    }

    @Test func uncertainFieldsForAnLLMPass() {
        let d = TicketTextParser.parse(lines: ["HAYABUSA 5", "Tokyo 07:12 → Sendai 08:44"])
        #expect(d.uncertainFields(below: 0.7) == [.departureTime, .arrivalTime, .car, .seat])
    }

    @Test func normalizesFullWidthText() {
        #expect(TicketTextParser.normalize("１２：３４　Ｃａｒ　３") == "12:34 Car 3")
        #expect(TicketTextParser.normalize("Tōhoku") == "Tohoku")
        #expect(TicketTextParser.normalize("東京") == "東京")
    }

    @Test func roundTripsThroughJSON() throws {
        let d = TicketTextParser.parse(lines: ["のぞみ２２５号", "東京→新大阪"])
        let data = try JSONEncoder().encode(d)
        #expect(try JSONDecoder().decode(TicketDraft.self, from: data) == d)
        let json = String(decoding: data, as: UTF8.self)
        #expect(json.contains("\"trainName\":0.95"))
    }

    @Test func vocabularyIsConsistent() {
        #expect(TicketTextParser.services.count == 19)
        #expect(Set(TicketTextParser.services.map(\.english)).count == 19)
        #expect(Set(TicketTextParser.stations.map(\.japanese)).count == TicketTextParser.stations.count)
        let linesWithStations = Set(TicketTextParser.stations.flatMap(\.lines))
        #expect(linesWithStations == Set(ShinkansenLine.allCases.filter(\.isShinkansen)))
    }
}
