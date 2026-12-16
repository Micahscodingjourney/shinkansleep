//
//  ExperienceTests.swift
//  ShinkansleepTests
//
//  Wake journal, unified skips, live-feed display rules, crowd limiter, buddy links and the
//  AlarmKit snooze length.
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

private func at(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
    tokyo.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
}

/// Weekdays (Mon–Fri), wake 06:00, depart 07:05, prep 45.
private func makePlan(weekdays: Set<Int> = [2, 3, 4, 5, 6]) -> TrainPlan {
    TrainPlan(id: UUID(), label: "Commute", line: .tohoku, departureStation: "Sendai",
              departureTime: DateComponents(hour: 7, minute: 5), weekdays: weekdays,
              normalWakeTime: DateComponents(hour: 6, minute: 0), prepMinutes: 45,
              maxExtraSleepMinutes: 30, isEnabled: true)
}

// MARK: - Wake journal

@Suite struct WakeJournalTests {
    @Test func settlesPassedRingsOnce() {
        let plan = makePlan()
        // Tue 15 Dec 2026: alarm moved from 06:00 to 06:20.
        let ring = PendingRing(planId: plan.id, line: .tohoku, normalWakeAt: at(15, 6, 0), fireDate: at(15, 6, 20),
                               extraSleepMinutes: 20, delayMinutes: 25, reason: .delayed, cause: .snow)
        var journal = WakeJournal()
        let none = journal.expect([ring], now: at(14, 23, 0))
        #expect(none.isEmpty)
        #expect(journal.pending.count == 1)

        let recorded = journal.settle(now: at(15, 6, 30))
        #expect(recorded.count == 1)
        #expect(journal.outcomes.count == 1)
        #expect(journal.outcomes.first?.extraSleepMinutes == 20)
        #expect(journal.pending.isEmpty)

        // The same morning again (e.g. a refresh re-expects it) is not recorded twice.
        journal.expect([ring], now: at(15, 5, 0))
        let again = journal.settle(now: at(15, 7, 0))
        #expect(again.isEmpty)
        #expect(journal.outcomes.count == 1)
    }

    @Test func expectDropsFutureRingsThatWereCancelled() {
        let plan = makePlan()
        let ring = PendingRing(planId: plan.id, line: .tohoku, normalWakeAt: at(15, 6, 0), fireDate: at(15, 6, 0),
                               extraSleepMinutes: 0, reason: .onTime)
        var journal = WakeJournal()
        journal.expect([ring], now: at(14, 22, 0))
        // Plan switched off the night before: the next refresh expects nothing.
        journal.expect([], now: at(14, 23, 0))
        let recorded = journal.settle(now: at(15, 8, 0))
        #expect(recorded.isEmpty)
        #expect(journal.outcomes.isEmpty)
    }

    @Test func platformTapMarksTheMorningCaught() {
        let plan = makePlan()
        let ring = PendingRing(planId: plan.id, line: .tohoku, normalWakeAt: at(15, 6, 0), fireDate: at(15, 6, 0),
                               extraSleepMinutes: 0, reason: .onTime)
        var journal = WakeJournal()
        journal.expect([ring], now: at(14, 22, 0))
        let caught = journal.markCaught(now: at(15, 7, 0))
        #expect(caught)
        #expect(journal.outcomes.first?.caughtTrain == true)
        // Too late in the day: nothing to attach to.
        var later = journal
        let lateTap = later.markCaught(now: at(15, 12, 0))
        #expect(!lateTap)
    }

    @Test func sleepBankAndBadgesFollowOutcomes() {
        let plan = makePlan()
        var journal = WakeJournal()
        journal.expect([PendingRing(planId: plan.id, line: .tohoku, normalWakeAt: at(15, 6, 0), fireDate: at(15, 6, 25),
                                    extraSleepMinutes: 25, delayMinutes: 30, reason: .delayed)], now: at(14, 22, 0))
        journal.settle(now: at(15, 9, 0))
        let bank = journal.sleepBank(calendar: tokyo)
        #expect(bank.totalMinutes == 25)
        let report = journal.achievements(calendar: tokyo)
        #expect(report.has(.firstExtraSleep))
    }

    @Test func ringFromDecisionCarriesDelayAndCause() {
        let plan = makePlan()
        let decision = WakeDecision(wakeAt: at(15, 6, 20), extraSleepMinutes: 20, reason: .delayed(minutes: 25))
        let status = LineStatus(line: .tohoku, kind: .delayed, delayMinutes: 25, message: "Delays due to heavy snow",
                                source: "jreast", fetchedAt: at(15, 5, 0))
        let ring = PendingRing(plan: plan, normalWakeAt: at(15, 6, 0), fireDate: at(15, 6, 20),
                               decision: decision, status: status)
        #expect(ring.extraSleepMinutes == 20)
        #expect(ring.delayMinutes == 25)
        #expect(ring.reason == .delayed)
        #expect(ring.cause == .snow)
    }

    @Test func classifiesCauses() {
        #expect(DisruptionCause.classify(nil) == nil)
        #expect(DisruptionCause.classify("台風の影響で運転を見合わせています") == .typhoon)
        #expect(DisruptionCause.classify("Strong winds between Omagari and Akita") == .strongWind)
        #expect(DisruptionCause.classify("信号トラブルの影響") == .equipment)
        #expect(DisruptionCause.classify("Earthquake inspection") == .earthquake)
        #expect(DisruptionCause.classify("Running late") == .other)
    }
}

// MARK: - Unified skips

@Suite struct SkipBookTests {
    @Test func widgetSkipAndAskSkipAgree() {
        let plan = makePlan()
        var overrides = PlanOverrides()
        // Widget / Siri: skip Tuesday's 06:00.
        overrides.skip(planID: plan.id, occurrence: at(15, 6, 0), calendar: tokyo)
        #expect(overrides.isSkipped(plan, occurrence: at(15, 6, 0), calendar: tokyo))
        // Ask's day-level check sees the same skip.
        #expect(overrides.isSkipped(plan.id, onDayOf: at(15, 12, 0), calendar: tokyo))
        // And the next occurrence moves to Wednesday.
        let next = overrides.nextOccurrence(of: plan, after: at(14, 22, 0), calendar: tokyo)
        #expect(next == at(16, 6, 0))
    }

    @Test func editingTheWakeTimeDropsAWidgetSkip() {
        var plan = makePlan()
        var overrides = PlanOverrides()
        overrides.skip(planID: plan.id, occurrence: at(15, 6, 0), calendar: tokyo)
        plan.normalWakeTime = DateComponents(hour: 5, minute: 30)
        // The new 05:30 occurrence is not the skipped 06:00 one: the alarm rings (fail safe).
        #expect(!overrides.isSkipped(plan, occurrence: at(15, 5, 30), calendar: tokyo))
        let next = overrides.nextOccurrence(of: plan, after: at(14, 22, 0), calendar: tokyo)
        #expect(next == at(15, 5, 30))
    }

    @Test func askSkipIsDayLevel() {
        let plan = makePlan()
        var overrides = PlanOverrides()
        overrides.apply(.skip(planID: plan.id, date: at(15, 9, 0)), calendar: tokyo)
        #expect(overrides.isSkipped(plan, occurrence: at(15, 6, 0), calendar: tokyo))
        #expect(overrides.skippedOccurrence(for: plan, now: at(14, 22, 0), calendar: tokyo) == at(15, 6, 0))
    }

    @Test func toggleBackOnRemovesUpcomingSkipsOnly() {
        let plan = makePlan()
        var overrides = PlanOverrides()
        overrides.skip(planID: plan.id, occurrence: at(15, 6, 0), calendar: tokyo)
        overrides.apply(.setOneOffWake(planID: plan.id, date: at(16, 0, 0), hour: 5, minute: 50), calendar: tokyo)
        let changed = overrides.removeUpcomingSkips(plans: [plan], now: at(14, 22, 0), calendar: tokyo)
        #expect(changed)
        #expect(!overrides.isSkipped(plan, occurrence: at(15, 6, 0), calendar: tokyo))
        #expect(overrides.items.count == 1)
    }

    @Test func pruneAndLegacyMerge() {
        let plan = makePlan()
        let gone = UUID()
        var overrides = PlanOverrides()
        overrides.mergeLegacySkips([plan.id: at(15, 6, 0), gone: at(15, 6, 0)], calendar: tokyo)
        #expect(overrides.items.count == 2)
        overrides.prune(now: at(14, 22, 0), existingPlans: [plan.id], calendar: tokyo)
        #expect(overrides.items.count == 1)
        overrides.prune(now: at(16, 1, 0), existingPlans: [plan.id], calendar: tokyo)
        #expect(overrides.items.isEmpty)
    }
}

// MARK: - Live feeds

@Suite struct LiveFeedTests {
    private func forecast(source: String, observable: Bool = true) throws -> DelayForecastWire {
        let json = """
        { "line": "tokaido", "departureAt": "2026-12-15T22:00:00.000Z", "generatedAt": "2026-12-15T12:00:00.000Z",
          "horizonMinutes": 600,
          "thresholds": [
            { "minutes": 10, "p": 0.31, "interval": [0.2, 0.4], "observable": \(observable) },
            { "minutes": 15, "p": 0.22, "interval": [0.1, 0.3], "observable": \(observable) },
            { "minutes": 30, "p": 0.04, "interval": [0, 0.1], "observable": true } ],
          "drivers": [ { "feature": "wind", "direction": "up", "text": "Strong wind forecast.", "textJa": "強風の予報です。" } ],
          "source": "\(source)", "modelVersion": "x", "trainedThrough": null }
        """
        return try JSONDecoder().decode(DelayForecastWire.self, from: Data(json.utf8))
    }

    @Test func priorShowsWordsOnly() throws {
        let card = try #require(ForecastCard.make(try forecast(source: "prior"), japanese: false))
        #expect(card.percentText == nil)
        #expect(card.level == .higher)
        #expect(card.headline == "Higher chance than usual of delays")
        #expect(card.reasons == ["Strong wind forecast."])
    }

    @Test func modelShowsPercent() throws {
        let card = try #require(ForecastCard.make(try forecast(source: "model"), japanese: false))
        #expect(card.percentText == "22% chance of a 15+ min delay")
        let ja = try #require(ForecastCard.make(try forecast(source: "model"), japanese: true))
        #expect(ja.reasons == ["強風の予報です。"])
    }

    @Test func censoredLinesUseThirtyMinutes() throws {
        let card = try #require(ForecastCard.make(try forecast(source: "prior", observable: false), japanese: false))
        #expect(card.thresholdMinutes == 30)
        #expect(card.level == .some)
    }

    @Test func disruptionCardUsesOnlyServerFields() throws {
        let json = """
        { "line": "tokaido", "statusKind": "delayed", "statusHash": "1e55", "cause": "signal",
          "causeEvidence": ["小田原駅構内での信号トラブルの影響で、列車に最大25分の遅れが出ています。"],
          "clearance": { "medianMin": 60, "p25Min": 40, "p75Min": 90, "n": 10, "basis": "line+cause" },
          "similar": [ { "id": "a", "date": "2026-12-01", "durationMin": 35, "place": "Odawara" } ],
          "options": [ { "id": "wait_update", "kind": "wait", "textEn": "Wait for the next update.", "textJa": "次の発表を待ちましょう。" } ],
          "summaryEn": "Trains are running up to 25 min late because of a signal problem.",
          "summaryJa": "信号トラブルの影響で、最大25分の遅れが出ています。",
          "promptVersion": "analyst-v1", "generatedAt": "2026-12-15T22:00:00.000Z", "source": "rules", "model": null }
        """
        let wire = try JSONDecoder().decode(DisruptionAnalysisWire.self, from: Data(json.utf8))
        let card = DisruptionCard.make(wire, japanese: false)
        #expect(card.causeLabel == "Signal problem")
        #expect(card.clearance == "Similar disruptions usually cleared in about 1 h (between 40 min and 1 h 30 min).")
        #expect(card.options == ["Wait for the next update."])
        #expect(card.why.count == 2)
        let empty = DisruptionAnalysisWire.Clearance(medianMin: nil, p25Min: nil, p75Min: nil, n: 0, basis: "all")
        #expect(DisruptionCard.clearanceText(empty, japanese: false) == nil)
    }

    @Test func crowdBadges() throws {
        let belief = CrowdBelief(line: "tokaido", pDisrupted: 0.8, officialPrior: 0.04, crowdLogOdds: 2,
                                 effectiveReporters: 3, badge: "riders_report_delays")
        #expect(CrowdBadge.make(belief: belief, snapshot: nil) == .ridersReportDelays)
        let json = """
        { "total": 3, "counts": { "not_moving": 2, "slow": 1, "crowded": 0, "resumed": 0 },
          "evidence": 0.52, "level": "moderate", "lastReportAt": "2026-12-15T06:28:10.000Z" }
        """
        let snapshot = try JSONDecoder().decode(CrowdSnapshot.self, from: Data(json.utf8))
        let badge = CrowdBadge.make(belief: nil, snapshot: snapshot)
        #expect(badge == .recentReports(total: 3, top: .notMoving))
        #expect(badge?.text(japanese: false) == "3 rider reports: not moving (unconfirmed)")
        var weak = snapshot
        weak.level = "weak"
        #expect(CrowdBadge.make(belief: nil, snapshot: weak) == nil)
    }

    @Test func reportLimiter() {
        var limiter = CrowdReportLimiter()
        let start = at(15, 7, 0)
        #expect(limiter.canSend(line: .tokaido, kind: .slow, now: start))
        limiter.record(line: .tokaido, kind: .slow, at: start)
        // Same line + kind within 10 min: blocked.
        let duplicate = limiter.canSend(line: .tokaido, kind: .slow, now: start.addingTimeInterval(60))
        #expect(!duplicate)
        // Burst of 5 different reports, then wait.
        for (i, kind) in [CrowdReportKind.notMoving, .crowded, .resumed, .notMoving].enumerated() {
            limiter.record(line: i == 3 ? .sanyo : .tokaido, kind: kind, at: start.addingTimeInterval(Double(i + 1)))
        }
        let sixth = limiter.canSend(line: .tohoku, kind: .slow, now: start.addingTimeInterval(10))
        #expect(!sixth)
        let afterRefill = limiter.canSend(line: .tohoku, kind: .slow, now: start.addingTimeInterval(130))
        #expect(afterRefill)
    }
}

// MARK: - Buddy links

@Suite struct BuddyLinkTests {
    @Test func roundTrip() throws {
        let url = BuddyLine.url(line: .tokaido, station: "Shin-Yokohama", name: "Aiko")
        #expect(url.scheme == "shinkansleep")
        let buddy = try #require(BuddyLine.parse(url, now: at(15, 7, 0)))
        #expect(buddy.line == .tokaido)
        #expect(buddy.station == "Shin-Yokohama")
        #expect(buddy.name == "Aiko")
    }

    @Test func rejectsOtherLinks() {
        #expect(BuddyLine.parse(URL(string: "shinkansleep://status")!, now: at(15, 7, 0)) == nil)
        #expect(BuddyLine.parse(URL(string: "shinkansleep://buddy?line=maglev")!, now: at(15, 7, 0)) == nil)
        #expect(BuddyLine.parse(URL(string: "https://buddy?line=tokaido")!, now: at(15, 7, 0)) == nil)
    }

    @Test func cleansAndCaps() throws {
        let long = String(repeating: "a", count: 80)
        let url = try #require(URL(string: "shinkansleep://buddy?line=tohoku&name=\(long)&station=%20%20"))
        let buddy = try #require(BuddyLine.parse(url, now: at(15, 7, 0)))
        #expect(buddy.name?.count == BuddyLine.maxNameLength)
        #expect(buddy.station == nil)
        var list: [BuddyLine] = []
        for i in 0..<10 {
            list = BuddyLine.adding(BuddyLine(line: .tohoku, station: "S\(i)", name: nil, addedAt: at(15, 7, 0)), to: list)
        }
        #expect(list.count == BuddyLine.maxBuddies)
        #expect(list.first?.station == "S2")
    }
}

// MARK: - Snooze on the AlarmKit alarm

@Suite struct AlarmKitSnoozeTests {
    @Test func halvesTheRoomSoTwoSnoozesFit() {
        let plan = makePlan()
        // Ring 06:00, latest safe wake 06:20 → room 20 → 10 min snoozes.
        let decision = WakeDecision(wakeAt: at(15, 6, 0), extraSleepMinutes: 0, reason: .onTime)
        #expect(SnoozePolicy.alarmKitSnooze(plan: plan, decision: decision, calendar: tokyo) == .safe(minutes: 10))
    }

    @Test func noSnoozeWhenTight() {
        let plan = makePlan()
        // Ring 06:15, latest safe 06:20: room 5 → halved 0 → no snooze.
        let decision = WakeDecision(wakeAt: at(15, 6, 15), extraSleepMinutes: 15, reason: .onTime)
        let offer = SnoozePolicy.alarmKitSnooze(plan: plan, decision: decision, calendar: tokyo)
        #expect(!offer.isSafe)
    }
}
