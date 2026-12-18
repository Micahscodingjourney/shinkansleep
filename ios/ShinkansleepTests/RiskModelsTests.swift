//
//  RiskModelsTests.swift
//  ShinkansleepTests
//
//  Wave 2 (risk): decoding `GET /v1/risk/:line`, the risk cache, and the night-before card
//  rules (when it shows, which window answers which plan, and that "Leave earlier?" only ever
//  proposes an earlier wake). Asia/Tokyo calendar.
//

import Foundation
import Testing
@testable import Shinkansleep

private let riskCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
    calendar.locale = Locale(identifier: "en_US_POSIX")
    return calendar
}()

/// 2026-12-18 (evening) / 2026-12-19 (morning) in Tokyo.
private func jst(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    riskCalendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
}

private let planID = UUID(uuidString: "00000000-0000-0000-0000-00000000A11E")!

private func keiyoJSON(p: Double = 0.73, level: String = "high", at: String = "2026-12-18T13:00:00.000Z",
                       generatedAt: String = "2026-12-18T12:00:00.000Z", line: String = "keiyo",
                       gust: String = "22", quake: String = "null") -> Data {
    """
    {"line":"\(line)","at":"\(at)","p":\(p),"level":"\(level)",
     "drivers":[{"text":"Gusts up to 22 m/s forecast (trains slow at 20 m/s and stop at 25 m/s)",
                 "textJa":"最大瞬間風速22m/sの予報（20m/sで徐行、25m/sで運転見合わせ）"},
                {"text":"JMA strong wind advisory in effect (Chiba)","textJa":"気象庁の強風注意報が発表中（千葉県）"}],
     "warnings":["Strong wind advisory (Chiba)"],"quake":\(quake),"generatedAt":"\(generatedAt)",
     "source":"prior","modelVersion":"risk-prior-v1",
     "weather":{"gustMaxMs":\(gust),"rainMaxMmH":0,"snowMaxCmH":0,"gustPeakAt":"2026-12-18T21:00:00.000Z"}}
    """.data(using: .utf8)!
}

private func risk(_ json: Data = keiyoJSON()) -> SuspensionRisk {
    SuspensionRiskWire.parse(json, expecting: .keiyo)!
}

/// Normal wake 6:00, train 7:00, alarm still at 6:00; it is 21:00 the night before.
private func context(alarmAt: Date? = jst(19, 6), occurrence: Date = jst(19, 6), departure: Date = jst(19, 7),
                     line: ShinkansenLine = .keiyo) -> RiskPlanContext {
    RiskPlanContext(planID: planID, line: line, occurrence: occurrence, alarmAt: alarmAt, departure: departure)
}

private let evening = jst(18, 21)

@Suite("RiskModels")
struct RiskModelsTests {

    // MARK: Decoding

    @Test func decodesTheContract() {
        let r = risk()
        #expect(r.line == .keiyo)
        #expect(r.at == jst(18, 22))
        #expect(r.level == .high)
        #expect(r.percent == 73)
        #expect(r.drivers.count == 2)
        #expect(r.drivers[0].localized(japanese: true).hasPrefix("最大瞬間風速22m/s"))
        #expect(r.drivers[1].localized(japanese: false) == "JMA strong wind advisory in effect (Chiba)")
        #expect(r.warnings == ["Strong wind advisory (Chiba)"])
        #expect(r.quake == nil)
        #expect(r.weather?.gustMaxMs == 22)
        #expect(r.windowEnd == jst(19, 10))
    }

    @Test func decodesAQuake() {
        let r = risk(keiyoJSON(quake: #"{"maxShindo":"5-","epicenter":"千葉県北西部","at":"2026-12-18T11:30:00.000Z"}"#))
        #expect(r.quake == RiskQuake(maxShindo: "5-", epicenter: "千葉県北西部", at: jst(18, 20, 30)))
        #expect(RiskAdvisor.shindoText("5-", japanese: false) == "5 lower")
        #expect(RiskAdvisor.shindoText("6+", japanese: true) == "6強")
        #expect(RiskAdvisor.shindoText("4", japanese: true) == "4")
    }

    @Test func rejectsBodiesOutsideTheContract() {
        #expect(SuspensionRiskWire.parse(keiyoJSON(line: "yamanote"), expecting: .keiyo) == nil)
        #expect(SuspensionRiskWire.parse(keiyoJSON(p: 1.5), expecting: .keiyo) == nil)
        #expect(SuspensionRiskWire.parse(keiyoJSON(level: "extreme"), expecting: .keiyo) == nil)
        #expect(SuspensionRiskWire.parse(keiyoJSON(at: "tomorrow"), expecting: .keiyo) == nil)
        #expect(SuspensionRiskWire.parse(Data("{}".utf8), expecting: .keiyo) == nil)
        // Plain ISO-8601 without fractional seconds is fine, and missing optional fields too.
        let minimal = Data(#"{"line":"keiyo","at":"2026-12-18T13:00:00Z","p":0.3,"level":"medium","generatedAt":"2026-12-18T12:00:00Z","quake":null}"#.utf8)
        let r = SuspensionRiskWire.parse(minimal, expecting: .keiyo)
        #expect(r?.drivers == [])
        #expect(r?.weather == nil)
        #expect(r?.level == .medium)
    }

    // MARK: Cache

    @Test func cacheMatchesNearbyWindowsAndExpires() {
        var cache = RiskCache()
        #expect(cache.needsFetch(line: .keiyo, at: jst(18, 22), now: evening))
        cache.store(risk(), line: .keiyo, at: jst(18, 22), fetchedAt: evening)
        #expect(cache.risk(for: .keiyo, at: jst(18, 22, 30), now: evening) != nil)
        #expect(cache.risk(for: .keiyo, at: jst(19, 1), now: evening) == nil)
        #expect(cache.risk(for: .yamanote, at: jst(18, 22), now: evening) == nil)
        #expect(!cache.needsFetch(line: .keiyo, at: jst(18, 22), now: evening.addingTimeInterval(10 * 60)))
        #expect(cache.needsFetch(line: .keiyo, at: jst(18, 22), now: evening.addingTimeInterval(21 * 60)))
        #expect(cache.risk(for: .keiyo, at: jst(18, 22), now: evening.addingTimeInterval(4 * 3600)) == nil)
        // By departure: the 22:00-10:00 window covers a 7:00 train, not a 10:30 one.
        #expect(cache.risk(for: .keiyo, covering: jst(19, 7), now: evening) != nil)
        #expect(cache.risk(for: .keiyo, covering: jst(19, 10, 30), now: evening) == nil)
        #expect(cache.risk(for: .keiyo, covering: jst(19, 7), now: evening.addingTimeInterval(4 * 3600)) == nil)
        cache.prune(now: evening.addingTimeInterval(4 * 3600))
        #expect(cache.entries.isEmpty)
    }

    // MARK: When to fetch

    @Test func queryTimeCoversTheDepartureAndNeverStartsInThePast() {
        #expect(RiskAdvisor.queryTime(departure: jst(19, 7), now: evening) == evening)
        #expect(RiskAdvisor.queryTime(departure: jst(19, 12), now: evening) == jst(19, 1))
        let at = RiskAdvisor.queryTime(departure: jst(19, 12), now: evening)
        #expect(at.addingTimeInterval(SuspensionRisk.window) > jst(19, 12))
    }

    @Test func fetchesOnlyInTheNightBeforeAndOncePerLineWindow() {
        let a = context()
        var b = context()
        b.planID = UUID()
        var far = context(alarmAt: jst(20, 6), occurrence: jst(20, 6), departure: jst(20, 7))
        far.planID = UUID()
        let targets = RiskAdvisor.fetchTargets([a, b, far], now: evening)
        #expect(targets.count == 1)
        #expect(targets.first?.line == .keiyo)
        #expect(targets.first?.at == evening)
        #expect(RiskAdvisor.fetchTargets([a], now: jst(19, 6, 30)).isEmpty) // the alarm has rung
    }

    // MARK: The card

    @Test func highRiskProposesThirtyMinutesEarlierThroughTheAlarm() throws {
        let card = try #require(RiskAdvisor.card(for: context(), risk: risk(), now: evening, calendar: riskCalendar))
        #expect(card.level == .high)
        #expect(card.percent == 73)
        #expect(card.gustMs == 22)
        #expect(!card.alreadyEarlier)
        let earlier = try #require(card.earlier)
        #expect(earlier.minutes == 30)
        #expect(earlier.wake == jst(19, 5, 30))
        #expect(earlier.hour == 5 && earlier.minute == 30)
    }

    @Test func mediumRiskProposesFifteenMinutes() throws {
        let medium = risk(keiyoJSON(p: 0.31, level: "medium", gust: "12"))
        let card = try #require(RiskAdvisor.card(for: context(), risk: medium, now: evening, calendar: riskCalendar))
        #expect(card.earlier?.minutes == 15)
        #expect(card.earlier?.wake == jst(19, 5, 45))
        #expect(card.gustMs == nil) // 12 m/s is not headline material
    }

    @Test func neverProposesALaterWake() {
        // Whatever the alarm is doing (normal, already earlier, shifted later by a delay),
        // the proposal is strictly before both the scheduled alarm and the normal wake.
        let alarms: [Date?] = [nil, jst(19, 6), jst(19, 5, 50), jst(19, 6, 25), jst(19, 5, 10)]
        for alarm in alarms {
            for level in ["medium", "high"] {
                let r = risk(keiyoJSON(p: level == "high" ? 0.7 : 0.3, level: level))
                let card = RiskAdvisor.card(for: context(alarmAt: alarm), risk: r, now: evening, calendar: riskCalendar)
                if let wake = card?.earlier?.wake {
                    #expect(wake < jst(19, 6))
                    if let alarm { #expect(wake < alarm) }
                }
            }
        }
    }

    @Test func neverCrossesMidnight() {
        // A 0:10 wake: 30 min earlier would be 23:40 the day before, which a one-off wake can't say.
        let ctx = context(alarmAt: jst(19, 0, 10), occurrence: jst(19, 0, 10), departure: jst(19, 1))
        let card = RiskAdvisor.card(for: ctx, risk: risk(), now: evening, calendar: riskCalendar)
        #expect(card != nil)
        #expect(card?.earlier == nil)
    }

    @Test func alarmAlreadyEarlierMeansNoNewProposal() throws {
        let card = try #require(RiskAdvisor.card(for: context(alarmAt: jst(19, 5, 30)), risk: risk(), now: evening,
                                                 calendar: riskCalendar))
        #expect(card.alreadyEarlier)
        #expect(card.earlier == nil)
    }

    @Test func noRoomLeftMeansAdviceOnly() throws {
        // 5:55 for a 6:00 alarm: too late to move it (5 min lead + margin).
        let fresh = risk(keiyoJSON(generatedAt: "2026-12-18T20:30:00.000Z"))
        let card = try #require(RiskAdvisor.card(for: context(), risk: fresh, now: jst(19, 5, 55), calendar: riskCalendar))
        #expect(card.earlier == nil)
    }

    @Test func hiddenWhenLowStaleOtherLineOutsideTheWindowOrNotTonight() {
        let ctx = context()
        #expect(RiskAdvisor.card(for: ctx, risk: risk(keiyoJSON(p: 0.08, level: "low")), now: evening, calendar: riskCalendar) == nil)
        #expect(RiskAdvisor.card(for: ctx, risk: nil, now: evening, calendar: riskCalendar) == nil)
        // Older than 3 h.
        #expect(RiskAdvisor.card(for: ctx, risk: risk(), now: jst(18, 21).addingTimeInterval(3 * 3600 + 60),
                                 calendar: riskCalendar) == nil)
        // Risk for another line.
        #expect(RiskAdvisor.card(for: context(line: .yamanote), risk: risk(), now: evening, calendar: riskCalendar) == nil)
        // The window (22:00-10:00) does not cover a 10:30 departure.
        #expect(RiskAdvisor.card(for: context(occurrence: jst(19, 9), departure: jst(19, 10, 30)), risk: risk(),
                                 now: evening, calendar: riskCalendar) == nil)
        // More than 14 h before the wake.
        #expect(RiskAdvisor.card(for: ctx, risk: risk(keiyoJSON(generatedAt: "2026-12-18T03:00:00.000Z")),
                                 now: jst(18, 12), calendar: riskCalendar) == nil)
    }

    @Test func topCardPrefersTheHigherRisk() {
        let yamanoteID = UUID()
        var yamanote = context(line: .yamanote)
        yamanote.planID = yamanoteID
        let yamanoteRisk = SuspensionRiskWire.parse(keiyoJSON(p: 0.3, level: "medium", line: "yamanote"), expecting: .yamanote)
        let top = RiskAdvisor.topCard(contexts: [yamanote, context()], risk: { $0.line == .keiyo ? risk() : yamanoteRisk },
                                      now: evening, calendar: riskCalendar)
        #expect(top?.planID == planID)
        #expect(top?.line == .keiyo)
    }

    @Test func suggestedMinutesByLevel() {
        #expect(RiskAdvisor.suggestedMinutes(for: .low) == 0)
        #expect(RiskAdvisor.suggestedMinutes(for: .medium) == 15)
        #expect(RiskAdvisor.suggestedMinutes(for: .high) == 30)
        #expect(RiskLevel.high > RiskLevel.medium && RiskLevel.medium > RiskLevel.low)
    }
}
