//
//  IntelligenceTicketTests.swift
//  ShinkansleepTests
//
//  Ticket scan evals (docs/AI.md 6.3): 30 OCR-line fixtures (smartEX, EX app, paper ja,
//  bilingual paper, noisy receipt) through candidates, station matching and evidence-checked
//  fusion. Target: 100% of model values not present on the ticket rejected.
//

import Foundation
import Testing
@testable import Shinkansleep

@Suite("Intelligence ticket")
struct IntelligenceTicketTests {

    @Test func thirtyFixtures() {
        #expect(GoldenTicket.fixtures().count == 30)
    }

    @Test func stationMatching() {
        let exact = TicketStations.match("新大阪 10:27着").first
        #expect(exact?.station.english == "Shin-Osaka")
        #expect(exact?.score == 1.0)
        let romaji = TicketStations.match("Arr Shin Osaka").first
        #expect(romaji?.station.english == "Shin-Osaka")
        let fuzzy = TicketStations.match("Dep Sendal 07:36").first
        #expect(fuzzy?.station.english == "Sendai")
        #expect(fuzzy?.score == 0.9)
        #expect(TicketStations.match("Reservation").isEmpty)
        #expect(TicketStations.station(named: "shin-ōsaka")?.english == "Shin-Osaka")
        #expect(TicketStations.station(named: "仙台")?.english == "Sendai")
        #expect(TicketStations.levenshtein("kitten", "sitting") == 3)
    }

    @Test func candidatesComeFromTheText() {
        let fixture = GoldenTicket.fixtures()[0] // Nozomi smartEX
        let c = TicketCandidates.extract(fixture.lines)
        #expect(Set(c.stations) == ["Tokyo", "Shin-Osaka"])
        #expect(c.trainNames == ["Nozomi"])
        #expect(c.trainNumbers == [21])
        #expect(c.times == ["8:00", "10:27"])
        #expect(c.dates == ["12/18"])
    }

    @Test func fullWidthCandidates() {
        let fixture = GoldenTicket.fixtures()[2] // Nozomi paper ja, full-width digits
        let c = TicketCandidates.extract(fixture.lines)
        #expect(c.times == ["8:00", "10:27"])
        #expect(c.trainNumbers.contains(21))
        #expect(c.dates == ["12/18"])
    }

    @Test func adversarialModelValuesAreAlwaysRejected() {
        var accepted: [String] = []
        for fixture in GoldenTicket.fixtures() {
            let parsed = TicketTextParser.parse(lines: fixture.lines)
            // Pretend every field was uncertain so every model value is considered.
            var weak = parsed
            weak.confidence = weak.confidence.mapValues { min($0, 0.5) }
            let merged = TicketFieldFusion.merge(parsed: weak, llm: GoldenTicket.adversarial, ocrText: fixture.lines)
            if merged.trainName == "Hikari" { accepted.append("\(fixture.name): trainName") }
            if merged.trainNumber == 99 { accepted.append("\(fixture.name): trainNumber") }
            if merged.departureStation == "Nagoya" { accepted.append("\(fixture.name): from") }
            if merged.arrivalStation == "Kyoto" { accepted.append("\(fixture.name): to") }
            if merged.departureTime == DateComponents(hour: 7, minute: 58) { accepted.append("\(fixture.name): departure") }
        }
        #expect(accepted.isEmpty, "\(accepted.joined(separator: "\n"))")
    }

    @Test func supportedModelValuesFillWeakFields() {
        let fixture = GoldenTicket.fixtures()[4] // Nozomi receipt: unlabeled times
        var weak = TicketTextParser.parse(lines: fixture.lines)
        weak.departureTime = nil
        weak.confidence[.departureTime] = nil
        weak.departureStation = nil
        weak.confidence[.departureStation] = nil
        let merged = TicketFieldFusion.merge(parsed: weak, llm: GoldenTicket.correct(fixture.route), ocrText: fixture.lines)
        #expect(merged.departureTime == DateComponents(hour: 8, minute: 0))
        #expect(merged.confidence(for: .departureTime) == TicketFieldFusion.modelConfidence)
        #expect(merged.departureStation == "Tokyo")
    }

    @Test func confidentParserValuesAreKept() {
        var parsed = TicketDraft(trainName: "Nozomi", departureStation: "Tokyo", departureTime: DateComponents(hour: 8, minute: 0),
                                 line: .tokaido, confidence: [.trainName: 0.95, .departureStation: 0.9, .departureTime: 0.95, .line: 0.95])
        parsed.arrivalStation = nil
        let llm = TicketLLMFields(trainName: "Hikari", from: "Shinagawa", departure: "8:07")
        let lines = ["のぞみ 東京 8:00発", "ひかり 品川 8:07"]
        let merged = TicketFieldFusion.merge(parsed: parsed, llm: llm, ocrText: lines)
        #expect(merged.trainName == "Nozomi")
        #expect(merged.departureStation == "Tokyo")
        #expect(merged.departureTime == DateComponents(hour: 8, minute: 0))
    }

    @Test func planCorrectAfterFusion() {
        var correct = 0
        var parserOnly = 0
        var misses: [String] = []
        for fixture in GoldenTicket.fixtures() {
            let r = fixture.route
            let parsed = TicketTextParser.parse(lines: fixture.lines)
            let merged = TicketFieldFusion.merge(parsed: parsed, llm: GoldenTicket.correct(r), ocrText: fixture.lines)
            let time = DateComponents(hour: r.depart.0, minute: r.depart.1)
            func ok(_ d: TicketDraft) -> Bool { d.line == r.line && d.departureStation == r.fromEn && d.departureTime == time }
            if ok(merged) { correct += 1 } else { misses.append("\(fixture.name): \(String(describing: merged.line)) \(merged.departureStation ?? "-") \(String(describing: merged.departureTime))") }
            if ok(TicketFieldFusion.merge(parsed: parsed, llm: nil, ocrText: fixture.lines)) { parserOnly += 1 }
        }
        print("Ticket plan-correct: fused \(correct)/30, parser only \(parserOnly)/30")
        #expect(Double(correct) / 30 >= 0.8, "\(misses.joined(separator: "\n"))")
        #expect(correct >= parserOnly)
    }

    @Test func lineInference() {
        #expect(TicketFieldFusion.inferLine(trainName: "Nozomi", departure: "Tokyo", arrival: "Hakata")?.line == .tokaido)
        #expect(TicketFieldFusion.inferLine(trainName: "Sakura", departure: "Hakata", arrival: "Kagoshima-Chuo")?.line == .kyushu)
        #expect(TicketFieldFusion.inferLine(trainName: nil, departure: "Tokyo", arrival: "Hakata")?.line == .tokaido)
        #expect(TicketFieldFusion.inferLine(trainName: nil, departure: "Tokyo", arrival: "Hakata")?.confidence == 0.7)
        let conflict = TicketFieldFusion.inferLine(trainName: "Kagayaki", departure: "Sendai", arrival: nil)
        #expect(conflict?.confidence == TicketFieldFusion.conflictConfidence)
    }

    @Test func planDraftDropsSeatAndComputesWake() {
        let draft = TicketDraft(trainName: "Hayabusa", trainNumber: 5, departureStation: "Tokyo", arrivalStation: "Sendai",
                                departureTime: DateComponents(hour: 7, minute: 36), car: 7, seat: "12A", line: .tohoku,
                                confidence: [:])
        let plan = draft.toPlanDraft(calendar: Golden.tokyo)
        #expect(plan?.label == "Hayabusa 5 to Sendai")
        #expect(plan?.arrivalStation == "Sendai")
        #expect(plan?.hasRoute == true)
        #expect(plan?.normalWakeTime == DateComponents(hour: 6, minute: 36))
        #expect(plan?.weekdays.isEmpty == true)
        #expect(plan?.departureStation == "Tokyo")
        let early = TicketDraft(departureTime: DateComponents(hour: 0, minute: 30), line: .tokaido, confidence: [:])
        #expect(early.toPlanDraft(calendar: Golden.tokyo)?.normalWakeTime == DateComponents(hour: 23, minute: 30))
        #expect(draft.needsReview.count == 4)
    }

    @Test func promptIsNumberedAndCapped() {
        let lines = (1...50).map { "line \($0)" }
        let prompt = TicketLLMPrompt.prompt(lines: lines)
        #expect(prompt.contains("1. line 1"))
        #expect(prompt.contains("40. line 40"))
        #expect(!prompt.contains("41. line 41"))
    }
}
