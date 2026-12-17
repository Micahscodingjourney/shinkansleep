//
//  IntelligenceGroundingTests.swift
//  ShinkansleepTests
//
//  FactSheet, SlotRenderer and the number/entity/claim checker (docs/AI.md 2.4), including
//  86 shared grounding vectors (40 Japanese).
//

import Foundation
import Testing
@testable import Shinkansleep

@Suite("Intelligence grounding")
struct IntelligenceGroundingTests {

    @Test func groundingVectorsAllMatch() {
        let vectors = GoldenGrounding.vectors
        var failures: [String] = []
        for vector in vectors {
            let report = NumberConsistencyChecker.check(vector.text, against: GoldenGrounding.sheet(vector.sheet))
            if report.ok != vector.ok {
                failures.append("\(vector.text) → ok=\(report.ok) \(report)")
            }
        }
        let japanese = vectors.filter { GroundingText.containsJapanese($0.text) }.count
        #expect(vectors.count >= 80)
        #expect(japanese >= 40)
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    @Test func allowedNumbersExpandClockAndDuration() {
        var sheet = FactSheet()
        sheet[.departureTime] = .clock(hour: 18, minute: 5)
        sheet[.delay] = .minutes(95)
        let allowed = sheet.allowedNumbers
        #expect(allowed == [18, 6, 5, 1805, 95, 1, 35])
    }

    @Test func subscriptReplacesFact() {
        var sheet = FactSheet()
        sheet[.delay] = .minutes(10)
        sheet[.delay] = .minutes(20)
        let count = sheet.facts.count
        #expect(count == 1)
        #expect(sheet[.delay] == .minutes(20))
        sheet[.delay] = nil
        #expect(sheet[.delay] == nil)
    }

    @Test func slotRendererFormatsPerLocale() {
        var sheet = FactSheet()
        sheet[.wakeTime] = .clock(hour: 6, minute: 5)
        sheet[.departureTime] = .clock(hour: 7, minute: 0)
        sheet[.delay] = .minutes(90)
        sheet[.extraSleep] = .minutes(1)
        sheet[.line] = .line(.tohoku)
        sheet[.delayProbability] = .percent(40)
        let template = "{wakeTime}|{departureTime}|{delay}|{extraSleep}|{line}|{delayProbability}"
        let en = SlotRenderer.render(template, facts: sheet, locale: Locale(identifier: "en_US"))
        let ja = SlotRenderer.render(template, facts: sheet, locale: Locale(identifier: "ja_JP"))
        #expect(en == .success("6:05|7:00|1 hour 30 minutes|1 minute|Tōhoku Shinkansen|40%"))
        #expect(ja == .success("6時5分|7時|1時間30分|1分|東北新幹線|40%"))
    }

    @Test func slotRendererRejectsUnknownOrMissingSlots() {
        var sheet = FactSheet()
        sheet[.wakeTime] = .clock(hour: 6, minute: 0)
        let unknown = SlotRenderer.render("At {bogus}", facts: sheet, locale: Locale(identifier: "en_US"))
        let missing = SlotRenderer.render("Delay {delay}", facts: sheet, locale: Locale(identifier: "en_US"))
        #expect(unknown == .failure(.unknownSlot("bogus")))
        #expect(missing == .failure(.unknownSlot("delay")))
        #expect(SlotRenderer.slots(in: "{wakeTime} and {delay}") == ["wakeTime", "delay"])
    }

    @Test func extractorHandlesKanjiFullWidthAndWords() {
        let values = { (text: String) in NumberExtractor.mentions(in: text).map(\.value) }
        #expect(values("二十五分") == [25])
        #expect(values("千二百円") == [1200])
        #expect(values("三十") == [30])
        #expect(values("７時半") == [7, 30])
        #expect(values("twenty-five minutes") == [25])
        #expect(values("twenty five") == [25])
        #expect(values("a quarter past seven") == [15, 7])
        #expect(values("half an hour") == [30])
        #expect(values("no one is late") == [])
        #expect(values("一緒に行こう") == [])
        #expect(values("07:05") == [7, 5])
    }

    @Test func rawModelTextMustBeDelexicalized() {
        #expect(NumberConsistencyChecker.rawNumber(in: "Your {trainName} is {delay} late.") == nil)
        #expect(NumberConsistencyChecker.rawNumber(in: "It leaves at seven.") == "seven")
        #expect(NumberConsistencyChecker.rawNumber(in: "{trainName}は5分遅れ") == "5")
        #expect(NumberConsistencyChecker.rawNumber(in: "{trainName}は五分遅れ") == "五")
    }

    @Test func entitiesPreferLongerNames() {
        let mentions = EntityExtractor.mentions(in: "西九州新幹線とNishi-Kyushu Shinkansen")
        let lines = mentions.compactMap { mention -> ShinkansenLine? in
            if case .line(let line) = mention.kind { return line }
            return nil
        }
        #expect(lines == [.nishiKyushu, .nishiKyushu])
        let trains = EntityExtractor.mentions(in: "起きるときにはやぶさを見た").compactMap { mention -> String? in
            if case .train(let name) = mention.kind { return name }
            return nil
        }
        #expect(trains == ["Hayabusa"])
    }

    @Test func stableHashIgnoresFactOrder() {
        var a = FactSheet(locale: "en")
        a[.delay] = .minutes(25)
        a[.wakeTime] = .clock(hour: 6, minute: 25)
        var b = FactSheet(locale: "en")
        b[.wakeTime] = .clock(hour: 6, minute: 25)
        b[.delay] = .minutes(25)
        var c = b
        c[.delay] = .minutes(30)
        #expect(a.stableHash == b.stableHash)
        #expect(a.stableHash != c.stableHash)
        #expect(a.stableHash.count == 16)
    }

    @Test func suspensionWordsAllowedOnlyWhenSuspended() {
        let suspended = GoldenGrounding.sheet("enSuspended")
        let delayed = GoldenGrounding.sheet("enDelayed")
        #expect(NumberConsistencyChecker.check("Service is suspended.", against: suspended).ok)
        let report = NumberConsistencyChecker.check("Service is suspended.", against: delayed)
        #expect(!report.ok)
        #expect(report.forbiddenClaims == ["suspend"])
    }
}

@Suite("Intelligence eval log")
struct IntelligenceEvalLogTests {
    private func record(_ used: Bool, _ verdict: String, _ ms: Int) -> IntelligenceEvalRecord {
        IntelligenceEvalRecord(at: Golden.now, feature: .briefing, promptVersion: BriefingPrompt.version,
                               modelVariant: "test", latencyMilliseconds: ms, usedModel: used, verdict: verdict)
    }

    @Test func metricsAndCapacity() {
        var log = IntelligenceEvalLog()
        for i in 0..<19 { log.append(record(true, "ok", 100 + i)) }
        log.append(record(false, "rawNumber", 2000))
        log.append(record(false, "unavailable", 1))
        #expect(log.passRate(.briefing) == 0.95)
        #expect(log.p95Latency(.briefing) == 118)
        #expect(log.passRate(.ticket) == nil)
        #expect(log.failuresJSON().contains("rawNumber"))
        for _ in 0..<300 { log.append(record(true, "ok", 1)) }
        #expect(log.records.count == IntelligenceEvalLog.capacity)
    }
}
