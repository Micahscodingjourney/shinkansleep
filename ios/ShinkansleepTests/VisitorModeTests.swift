//
//  VisitorModeTests.swift
//  ShinkansleepTests
//
//  Wave 3 (visitor): settings persistence, romaji names, the Tokyo → Kyoto quick trip and its
//  plain-English explanation (numbers from code, honest odds wording).
//

import Foundation
import Testing
@testable import Shinkansleep

struct VisitorModeTests {
    private func freshDefaults() -> UserDefaults {
        let name = "visitor-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    // MARK: Settings

    @Test func settingsRoundTripAndMirrorEnglishFirst() {
        let defaults = freshDefaults()
        #expect(VisitorSettings.load(from: defaults) == VisitorSettings())
        #expect(!VisitorMode.forcesEnglish(defaults))

        let settings = VisitorSettings(isOn: true, pass: .ordinary, englishFirst: true)
        settings.save(to: defaults)
        #expect(VisitorSettings.load(from: defaults) == settings)
        #expect(VisitorMode.forcesEnglish(defaults))
        #expect(settings.showsPassLabels)

        VisitorSettings(isOn: false, pass: .ordinary, englishFirst: true).save(to: defaults)
        #expect(!VisitorMode.forcesEnglish(defaults))
        VisitorSettings(isOn: true, pass: .none, englishFirst: false).save(to: defaults)
        #expect(!VisitorMode.forcesEnglish(defaults))
        #expect(!VisitorSettings.load(from: defaults).showsPassLabels)
    }

    @Test func settingsDecodeLeniently() throws {
        let data = Data(#"{"isOn":true,"pass":"rainbow"}"#.utf8)
        let settings = try JSONDecoder().decode(VisitorSettings.self, from: data)
        #expect(settings.isOn)
        #expect(settings.pass == JRPassKind.none)
        #expect(settings.englishFirst)
    }

    @Test func packLinesAddThePlansLines() {
        var plan = TrainPlan.visitorSample(line: .tokyuToyoko)
        plan.transfers = [PlanLeg(line: .minatomirai, fromStation: "Yokohama",
                                  departureTime: DateComponents(hour: 8, minute: 30), rideMinutes: 10)]
        let lines = VisitorMode.packLines(plans: [plan])
        #expect(lines.contains(.tokaido))
        #expect(lines.contains(.tokyoMonorail))
        #expect(lines.contains(.tokyuToyoko))
        #expect(lines.contains(.minatomirai))
        #expect(lines == ShinkansenLine.allCases.filter(lines.contains))
        #expect(VisitorMode.packLines(plans: []).count == VisitorMode.defaultPackLines.count)
    }

    // MARK: Romaji

    @Test func romajiFoldsMacronsLikeStationSigns() throws {
        #expect(Romaji.plain("Shin-Ōsaka") == "Shin-Osaka")
        #expect(Romaji.plain("Kyōto") == "Kyoto")
        #expect(Romaji.plain("Tōkaidō Shinkansen") == "Tokaido Shinkansen")
        #expect(Romaji.plain("Kyūshū") == "Kyushu")
        #expect(Romaji.name(stationID: "shin-osaka") == "Shin-Osaka")
        #expect(Romaji.name(stationID: "nowhere") == "nowhere")
        let kyoto = try #require(StationCatalog.station(id: "kyoto"))
        #expect(Romaji.label(kyoto) == "Kyoto (京都)")
        #expect(Romaji.label(kyoto, withKanji: false) == "Kyoto")
        #expect(Romaji.lineName(.tokaido) == "Tokaido Shinkansen")
    }

    // MARK: Quick trip

    @Test func tokyoKyotoUsesTheTimetable() throws {
        let trip = QuickTrip.tokyoKyoto
        let route = try #require(trip.napRoute)
        #expect(route.originID == "tokyo")
        #expect(route.destinationID == "kyoto")
        #expect(route.service == .fastest)
        #expect(trip.fastServiceMinutes == Int(route.totalMinutes.rounded()))
        #expect(trip.passServiceMinutes > trip.fastServiceMinutes!)
        #expect(trip.suggestedService(pass: .ordinary) == "Hikari")
        #expect(trip.suggestedService(pass: .none) == "Nozomi")
        #expect(trip.fromName == "Tokyo")
        #expect(trip.toName == "Kyoto")
        // The suggested train for pass holders really is covered; the fast one isn't.
        #expect(JRPass.check(line: trip.line, service: trip.passService).verdict.isCovered)
        #expect(JRPass.check(line: trip.line, service: trip.fastService).verdict == .extraTicket)
    }

    @Test func durationsAndOddsPhrases() {
        #expect(VisitorTripExplainer.duration(45) == "45 min")
        #expect(VisitorTripExplainer.duration(120) == "2 h")
        #expect(VisitorTripExplainer.duration(131) == "2 h 11 min")
        #expect(VisitorTripExplainer.duration(-3) == "0 min")
        #expect(VisitorTripExplainer.oddsPhrase(0.99) == "nearly all")
        #expect(VisitorTripExplainer.oddsPhrase(0.97) == "about 9 in 10") // rounded down, never rosier
        #expect(VisitorTripExplainer.oddsPhrase(0.5) == "about 5 in 10")
        #expect(VisitorTripExplainer.oddsPhrase(0.05) == "fewer than 1 in 10")
        #expect(VisitorTripExplainer.oddsPhrase(.nan) == "fewer than 1 in 10")
    }

    @Test func explanationForAPassHolder() {
        let trip = QuickTrip.tokyoKyoto
        let status = LineStatus(line: .tokaido, kind: .delayed, delayMinutes: 15, message: nil, source: "jrcentral",
                                fetchedAt: Date(timeIntervalSince1970: 0))
        let steps = VisitorTripExplainer.steps(QuickTripFacts(trip: trip, pass: .ordinary, pOnTime: 0.93,
                                                              oddsSource: "model", status: status))
        #expect(steps[0].hasPrefix("Take a Hikari from Tokyo to Kyoto: your pass covers it and it takes about 2 h 40 min."))
        #expect(steps[0].contains("The Nozomi is quicker (about \(VisitorTripExplainer.duration(trip.fastServiceMinutes!)))"))
        #expect(steps[1] == "At Tokyo, Tokaido Shinkansen trains leave from platforms 14-19.")
        #expect(steps[2] == "About 9 in 10 trains at this time reach Kyoto within 10 min of the timetable (based on recent delays).")
        #expect(steps[3] == "Right now the Tokaido Shinkansen is running about 15 min late.")
        #expect(steps[4].contains("Nap until Kyoto"))
        #expect(steps[4].contains("about 5 min before Kyoto"))
        #expect(steps[4].contains("never changes your morning alarm"))
        #expect(steps.last!.contains("bags ready"))
    }

    @Test func explanationWithoutPassOfflineAndFallbackOdds() {
        let trip = QuickTrip.tokyoKyoto
        let steps = VisitorTripExplainer.steps(QuickTripFacts(trip: trip, pass: .none, pOnTime: 0.8,
                                                              oddsSource: "fallback", isOffline: true))
        #expect(steps[0].hasPrefix("Take a Nozomi from Tokyo to Kyoto: it's the fastest"))
        #expect(steps.contains { $0.contains("a rough guess") })
        #expect(steps.contains { $0.hasPrefix("You're offline") })
        #expect(!steps.contains { $0.hasPrefix("Right now") })
    }

    @Test func explanationSaysWhenTheLineIsSuspended() {
        let status = LineStatus(line: .tokaido, kind: .suspended, delayMinutes: nil, message: nil, source: "jrcentral",
                                fetchedAt: Date(timeIntervalSince1970: 0))
        let steps = VisitorTripExplainer.steps(QuickTripFacts(trip: .tokyoKyoto, pass: .green, status: status))
        #expect(steps.contains("Right now the Tokaido Shinkansen is suspended. Check the departure boards before you go."))
        // No odds sentence without odds.
        #expect(!steps.contains { $0.contains("in 10") })
    }

    @Test func everyNumberInTheExplanationComesFromTheFacts() {
        let trip = QuickTrip.tokyoKyoto
        let facts = QuickTripFacts(trip: trip, pass: .ordinary, pOnTime: 0.72, oddsSource: "prior",
                                   lateToleranceMinutes: 10, napMarginMinutes: 7)
        let text = VisitorTripExplainer.steps(facts).joined(separator: " ")
        let fast = trip.fastServiceMinutes!
        let allowed: Set<Int> = [trip.passServiceMinutes / 60, trip.passServiceMinutes % 60, fast / 60, fast % 60,
                                 7, 10, 1, 14, 19]
        let numbers = text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        for number in numbers { #expect(allowed.contains(number), "\(number) is not from the facts") }
    }
}

extension TrainPlan {
    static func visitorSample(line: ShinkansenLine) -> TrainPlan {
        TrainPlan(id: UUID(), label: "Sightseeing", line: line, departureStation: "Shibuya",
                  departureTime: DateComponents(hour: 8, minute: 0), weekdays: [],
                  normalWakeTime: DateComponents(hour: 7, minute: 0), prepMinutes: 40,
                  maxExtraSleepMinutes: 30, isEnabled: true)
    }
}
