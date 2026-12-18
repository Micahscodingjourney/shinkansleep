//
//  DelayCertificatesTests.swift
//  ShinkansleepTests
//
//  Delay certificate kit (docs/WAVE1.md §7 G): the operator → certificate page table covers
//  every line with an official https page, "delayed today" picks the right lines, and the
//  "I'm late" message keeps its numbers grounded (template and any reworded version).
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

/// 2026-12-17 is a Thursday (Calendar weekday 5).
private func jst(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    tokyo.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
}

private func plan(_ line: ShinkansenLine, depart hour: Int = 7, _ minute: Int = 5,
                  weekdays: Set<Int> = TrainPlan.weekdaysMonToFri, enabled: Bool = true) -> TrainPlan {
    TrainPlan(id: UUID(), label: "Commute", line: line, departureStation: "Sendai",
              departureTime: DateComponents(hour: hour, minute: minute), weekdays: weekdays,
              normalWakeTime: DateComponents(hour: 6, minute: 0), prepMinutes: 45,
              maxExtraSleepMinutes: 30, isEnabled: enabled)
}

private func status(_ line: ShinkansenLine, _ kind: LineStatusKind, _ minutes: Int? = nil, at date: Date) -> LineStatus {
    LineStatus(line: line, kind: kind, delayMinutes: minutes, message: nil, source: "test", fetchedAt: date)
}

private func delayed(_ line: ShinkansenLine, _ minutes: Int?, suspended: Bool = false,
                     depart hour: Int = 7, _ minute: Int = 5) -> DelayedLine {
    DelayedLine(line: line, delayMinutes: minutes, suspended: suspended, plan: plan(line, depart: hour, minute),
                operators: DelayCertificates.operators(for: line))
}

@Suite("Delay certificates — operator table")
struct DelayCertificateTableTests {
    @Test func everyLineHasAnOperator() {
        for line in ShinkansenLine.allCases {
            #expect(!DelayCertificates.operators(for: line).isEmpty, "\(line)")
        }
        #expect(ShinkansenLine.allCases.count == 49)
    }

    @Test func everyOperatorRunsSomeLine() {
        let used = Set(ShinkansenLine.allCases.flatMap { DelayCertificates.operators(for: $0) })
        #expect(used == Set(CertificateOperator.allCases))
        #expect(CertificateOperator.allCases.count == 13)
    }

    @Test func everyPageIsHTTPSOnTheOperatorsOwnDomain() {
        for op in CertificateOperator.allCases {
            let page = op.certificatePage
            for url in [page.japaneseURL] + (page.englishURL.map { [$0] } ?? []) {
                #expect(url.scheme == "https", "\(op): \(url)")
                let host = url.host ?? ""
                #expect(host == op.officialDomain || host.hasSuffix("." + op.officialDomain), "\(op): \(url)")
            }
        }
    }

    @Test func knownCertificatePages() {
        #expect(CertificateOperator.jrEast.certificatePage.kind == .certificate)
        #expect(CertificateOperator.jrEast.certificatePage.url(japanese: true).absoluteString
                == "https://traininfo.jreast.co.jp/delay_certificate/")
        #expect(CertificateOperator.jrEast.certificatePage.url(japanese: false).absoluteString
                == "https://traininfo.jreast.co.jp/delay_certificate/e/")
        #expect(CertificateOperator.minatomirai.certificatePage.kind == .certificate)
        // No English page: English falls back to the Japanese one.
        let keikyu = CertificateOperator.keikyu.certificatePage
        #expect(keikyu.url(japanese: false) == keikyu.url(japanese: true))
    }

    /// Pages verified on 2026-12-18 by following each operator's status page (docs/WAVE2.md §8).
    @Test func verifiedCertificatePages() {
        let expected: [CertificateOperator: String] = [
            .jrEast: "https://traininfo.jreast.co.jp/delay_certificate/",
            .jrWest: "https://delay.trafficinfo.westjr.co.jp/",
            .tokyu: "https://www.tokyu.co.jp/railway/delay/",
            .keikyu: "https://delay.keikyu.co.jp/delay/",
            .sotetsu: "https://www.sotetsu.co.jp/train/status/certificate/",
            .minatomirai: "https://www.mm21railway.co.jp/service/delay/",
        ]
        for (op, url) in expected {
            #expect(op.certificatePage.kind == .certificate, "\(op)")
            #expect(op.certificatePage.japaneseURL.absoluteString == url, "\(op)")
        }
    }

    /// JR Central's and JR Kyushu's web certificates cover conventional lines only, and the app
    /// follows only their Shinkansen; JR Hokkaido links none. Those keep the status page.
    @Test func shinkansenOnlyOperatorsKeepTheStatusPage() {
        for op in [CertificateOperator.jrCentral, .jrKyushu, .jrHokkaido] {
            #expect(op.certificatePage.kind == .statusPage, "\(op)")
        }
        #expect(CertificateOperator.jrCentral.certificatePage.japaneseURL.absoluteString
                == "https://traininfo.jr-central.co.jp/shinkansen/sp/ja/index.html")
        #expect(CertificateOperator.jrKyushu.certificatePage.japaneseURL.absoluteString
                == "https://www.jrkyushu.co.jp/trains/info/")
        // Every line these operators run is a Shinkansen.
        for line in ShinkansenLine.allCases {
            let ops = DelayCertificates.operators(for: line)
            if ops.contains(.jrCentral) || ops.contains(.jrKyushu) || ops.contains(.jrHokkaido) {
                #expect(line.category == .shinkansen, "\(line)")
            }
        }
    }

    @Test func operatorsMatchTheLines() {
        #expect(DelayCertificates.operators(for: .tokaido) == [.jrCentral])
        #expect(DelayCertificates.operators(for: .sanyo) == [.jrWest])
        #expect(DelayCertificates.operators(for: .hokuriku) == [.jrEast, .jrWest])
        #expect(DelayCertificates.operators(for: .yamanote) == [.jrEast])
        #expect(DelayCertificates.operators(for: .metroGinza) == [.tokyoMetro])
        #expect(DelayCertificates.operators(for: .toeiOedo) == [.toei])
        #expect(DelayCertificates.operators(for: .tokyuToyoko) == [.tokyu])
        #expect(DelayCertificates.operators(for: .keikyuMain) == [.keikyu])
        #expect(DelayCertificates.operators(for: .sotetsuMain) == [.sotetsu])
        #expect(DelayCertificates.operators(for: .minatomirai) == [.minatomirai])
        #expect(DelayCertificates.operators(for: .yokohamaBlue) == [.yokohamaMunicipal])
        #expect(DelayCertificates.operators(for: .kyushu) == [.jrKyushu])
        #expect(DelayCertificates.operators(for: .hokkaido) == [.jrHokkaido])
        #expect(DelayCertificates.operators(for: .tokyoMonorail) == [.tokyoMonorail])
    }

    @Test func namesInBothLanguages() {
        for op in CertificateOperator.allCases {
            #expect(!op.name(japanese: false).isEmpty)
            #expect(GroundingText.containsJapanese(op.name(japanese: true)), "\(op)")
        }
    }
}

@Suite("Delay certificates — delayed today")
struct DelayedTodayTests {
    let now = jst(17, 9, 30)

    @Test func delayedStatusTodayIsListed() {
        let p = plan(.tohoku)
        let result = DelayCertificates.delayedToday(plans: [p], statuses: [status(.tohoku, .delayed, 25, at: jst(17, 6, 10))],
                                                    outcomes: [], now: now, calendar: tokyo)
        #expect(result.count == 1)
        #expect(result.first?.line == .tohoku)
        #expect(result.first?.delayMinutes == 25)
        #expect(result.first?.suspended == false)
        #expect(result.first?.operators == [.jrEast])
        #expect(result.first?.plan == p)
    }

    @Test func yesterdaysStatusAndNormalLinesAreNot() {
        let plans = [plan(.tohoku), plan(.yamanote)]
        let statuses = [status(.tohoku, .delayed, 25, at: jst(16, 8)), status(.yamanote, .normal, at: jst(17, 9))]
        #expect(DelayCertificates.delayedToday(plans: plans, statuses: statuses, outcomes: [], now: now, calendar: tokyo).isEmpty)
    }

    @Test func clearedDelayStillCountsFromThisMorningsOutcome() {
        let p = plan(.tokaido)
        let outcome = WakeOutcome(planId: p.id, line: .tokaido, normalWakeAt: jst(17, 6), rangAt: jst(17, 6, 20),
                                  extraSleepMinutes: 20, delayMinutes: 30, reason: .delayed)
        let result = DelayCertificates.delayedToday(plans: [p], statuses: [status(.tokaido, .normal, at: jst(17, 9))],
                                                    outcomes: [outcome], now: now, calendar: tokyo)
        #expect(result.map(\.line) == [.tokaido])
        #expect(result.first?.delayMinutes == 30)
    }

    @Test func suspensionIsFlagged() {
        let p = plan(.joetsu)
        let result = DelayCertificates.delayedToday(plans: [p], statuses: [status(.joetsu, .suspended, at: jst(17, 7))],
                                                    outcomes: [], now: now, calendar: tokyo)
        #expect(result.first?.suspended == true)
        #expect(result.first?.delayMinutes == nil)
    }

    @Test func largestDelayWins() {
        let p = plan(.yamanote)
        let outcome = WakeOutcome(planId: p.id, line: .yamanote, normalWakeAt: jst(17, 6), rangAt: jst(17, 6, 10),
                                  extraSleepMinutes: 10, delayMinutes: 15, reason: .capped)
        let result = DelayCertificates.delayedToday(plans: [p], statuses: [status(.yamanote, .delayed, 40, at: jst(17, 8))],
                                                    outcomes: [outcome], now: now, calendar: tokyo)
        #expect(result.first?.delayMinutes == 40)
    }

    @Test func plansNotRidingTodayAreSkippedAndLinesListedOnce() {
        let weekend = plan(.tohoku, weekdays: [1, 7])
        let off = plan(.tokaido, enabled: false)
        let first = plan(.yamanote, depart: 8, 0)
        let second = plan(.yamanote, depart: 9, 0)
        let statuses = [status(.tohoku, .delayed, 20, at: jst(17, 7)), status(.tokaido, .delayed, 20, at: jst(17, 7)),
                        status(.yamanote, .delayed, 10, at: jst(17, 7))]
        let result = DelayCertificates.delayedToday(plans: [weekend, off, first, second], statuses: statuses,
                                                    outcomes: [], now: now, calendar: tokyo)
        #expect(result.map(\.line) == [.yamanote])
        #expect(result.first?.plan == first)
    }

    @Test func oneOffPlanRidesToday() {
        let p = plan(.metroGinza, weekdays: [])
        let result = DelayCertificates.delayedToday(plans: [p], statuses: [status(.metroGinza, .delayed, nil, at: jst(17, 8))],
                                                    outcomes: [], now: now, calendar: tokyo)
        #expect(result.map(\.line) == [.metroGinza])
        #expect(result.first?.delayMinutes == nil)
    }
}

@Suite("Delay certificates — I'm late message")
struct LateNoteTests {
    @Test func englishDelayedMessageFillsTimes() {
        let note = LateNoteTemplate.make(for: delayed(.tohoku, 25), japanese: false)
        #expect(note.text == "Sorry, I'm running late this morning. The Tōhoku Shinkansen is delayed by about 25 minutes: "
                + "my train was due at 7:05 and now looks like 7:30. I'll be there as soon as I can.")
    }

    @Test func japaneseDelayedMessageFillsTimes() {
        let note = LateNoteTemplate.make(for: delayed(.yamanote, 25), japanese: true)
        #expect(note.text == "申し訳ありません、今朝は遅れます。山手線が約25分遅れていて、7時5分発の列車は7時30分頃の発車になりそうです。できるだけ早く向かいます。")
    }

    @Test func expectedDepartureWrapsPastMidnightAndHours() {
        let facts = LateNoteTemplate.facts(for: delayed(.tohoku, 90, depart: 23, 50), japanese: false)
        #expect(facts[.expectedDeparture] == .clock(hour: 1, minute: 20))
        #expect(facts[.delay] == .minutes(90))
        #expect(LateNoteTemplate.make(for: delayed(.tohoku, 90, depart: 23, 50), japanese: false).text
                .contains("about 1 hour 30 minutes"))
    }

    @Test func suspendedAndUnknownDelayMessages() {
        let suspended = LateNoteTemplate.make(for: delayed(.joetsu, nil, suspended: true), japanese: false)
        #expect(suspended.text.contains("suspended"))
        #expect(suspended.facts[.delay] == nil)
        let suspendedJa = LateNoteTemplate.make(for: delayed(.joetsu, nil, suspended: true), japanese: true)
        #expect(suspendedJa.text.contains("見合わせ"))
        let unknown = LateNoteTemplate.make(for: delayed(.metroGinza, nil), japanese: false)
        #expect(unknown.text.contains("my 7:05 train is delayed"))
        #expect(!unknown.text.contains("{"))
    }

    @Test func everyTemplateIsGrounded() {
        // The Tōkaidō Line reads as the Tōkaidō Shinkansen to the entity checker, and Japanese
        // names with kanji numerals (九州, 三田, 千代田) read as numbers; their templates are
        // still correct, only a model rewording of them is never accepted.
        let numeralKanji: Set<Character> = ["一", "二", "三", "四", "五", "六", "七", "八", "九", "十", "百", "千"]
        var failures: [String] = []
        for line in ShinkansenLine.allCases where line != .tokaidoLine {
            for japanese in [false, true] {
                if japanese, line.japaneseFullName.contains(where: { numeralKanji.contains($0) }) { continue }
                for item in [delayed(line, 25), delayed(line, nil), delayed(line, nil, suspended: true), delayed(line, 75, depart: 6, 48)] {
                    let note = LateNoteTemplate.make(for: item, japanese: japanese)
                    let report = NumberConsistencyChecker.check(note.text, against: note.facts)
                    let languageOK = GroundingText.containsJapanese(note.text) == japanese
                    if !report.ok || !languageOK || note.text.contains("{") || note.sentenceTemplates.count != 3 {
                        failures.append("\(line) ja=\(japanese): \(note.text) \(report)")
                    }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    @Test func rewordingThatKeepsTheSlotsIsAccepted() {
        let note = LateNoteTemplate.make(for: delayed(.tohoku, 25), japanese: false)
        let draft = ["I'm so sorry, I'm going to be late this morning.",
                     "The {line} is running about {delay} behind: my {departureTime} train now looks like {expectedDeparture}.",
                     "I'll get there as soon as I can."]
        let text = LateNoteTemplate.validatePolish(draft, note: note)
        #expect(text == "I'm so sorry, I'm going to be late this morning. The Tōhoku Shinkansen is running about 25 minutes behind: "
                + "my 7:05 train now looks like 7:30. I'll get there as soon as I can.")
    }

    @Test func japaneseRewordingIsAccepted() {
        let note = LateNoteTemplate.make(for: delayed(.yamanote, 25), japanese: true)
        let draft = ["大変申し訳ありません。", "{line}が約{delay}遅れており、{departureTime}発の電車は{expectedDeparture}頃の発車になる見込みです。",
                     "できるだけ早く向かいます。"]
        #expect(LateNoteTemplate.validatePolish(draft, note: note) != nil)
    }

    @Test func rewordingsThatBreakTheFactsAreRejected() {
        let note = LateNoteTemplate.make(for: delayed(.tohoku, 25), japanese: false)
        let bad: [(String, [String])] = [
            ("raw number", ["The {line} is {delay} late, about 25 minutes, due {departureTime}, now {expectedDeparture}."]),
            ("dropped slot", ["The {line} is late; my {departureTime} train now looks like {expectedDeparture}."]),
            ("extra slot", ["The {line} is {delay} late; due {departureTime}, now {expectedDeparture}, waking {wakeTime}."]),
            ("other line", ["The {line} is {delay} late because of the Tōkaidō Shinkansen; due {departureTime}, now {expectedDeparture}."]),
            ("promise", ["The {line} is {delay} late; due {departureTime}, now {expectedDeparture}. I promise to be there."]),
            ("number word", ["The {line} is {delay} late; due {departureTime}, now {expectedDeparture}, about ten stops away."]),
            ("wrong language", ["{line}が{delay}遅れています。{departureTime}発、{expectedDeparture}頃です。"]),
            ("suspension claim", ["The {line} is suspended, {delay} late; due {departureTime}, now {expectedDeparture}."]),
            ("unknown slot", ["The {line} is {delay} late; due {departureTime}, now {expectedDeparture} {station}."]),
        ]
        for (name, draft) in bad {
            #expect(LateNoteTemplate.validatePolish(draft, note: note) == nil, "\(name)")
        }
    }

    @Test func promptCarriesSlotsNotNumbers() {
        let note = LateNoteTemplate.make(for: delayed(.tohoku, 25), japanese: false)
        let prompt = LateNoteTemplate.polishPrompt(note)
        #expect(prompt.contains("{delay}"))
        #expect(prompt.contains("{expectedDeparture}"))
        #expect(NumberConsistencyChecker.rawNumber(in: prompt) == nil)
        let japanese = LateNoteTemplate.make(for: delayed(.yamanote, 25), japanese: true)
        #expect(NumberConsistencyChecker.rawNumber(in: LateNoteTemplate.polishPrompt(japanese)) == nil)
    }
}
