//
//  CalendarGuardTests.swift
//  ShinkansleepTests
//
//  CalendarGuard and WakePlanner.decide(..., context:). Default plan: wake 06:00, depart
//  07:05, prep 45, cap 30 (Hayabusa). With a 30 min delay: depart 07:35, ride 90 → 09:05,
//  +15 min to the office → 09:20.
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

private func at(_ hour: Int, _ minute: Int) -> Date {
    tokyo.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: hour, minute: minute))!
}

private let now = at(4, 30)

private func makePlan(departure: (Int, Int) = (7, 5), prep: Int = 45, cap: Int = 30) -> TrainPlan {
    TrainPlan(id: UUID(), label: "Test", line: .tohoku, departureStation: "Sendai",
              departureTime: DateComponents(hour: departure.0, minute: departure.1),
              weekdays: TrainPlan.weekdaysMonToFri, normalWakeTime: DateComponents(hour: 6, minute: 0),
              prepMinutes: prep, maxExtraSleepMinutes: cap, isEnabled: true)
}

private func status(_ kind: LineStatusKind, delay: Int? = nil, fetchedAt: Date = at(4, 28)) -> LineStatus {
    LineStatus(line: .tohoku, kind: kind, delayMinutes: delay, message: nil, source: "mock", fetchedAt: fetchedAt)
}

private func event(_ hour: Int, _ minute: Int, title: String? = "Standup") -> CalendarConstraint {
    CalendarConstraint(firstEventStart: at(hour, minute), rideMinutes: 90, travelMinutesFromArrival: 15,
                       bufferMinutes: 5, title: title)
}

private func decide(_ status: LineStatus?, plan: TrainPlan = makePlan(),
                    _ context: WakeContext) -> ContextualWakeDecision {
    WakePlanner.decide(plan: plan, status: status, on: at(0, 0), now: now, calendar: tokyo, context: context)
}

private let explanationCases: [(LineStatusKind, Int?, String)] = [
    (.normal, nil, "Your Hayabusa is on time, so the alarm rings at 6:00."),
    (.suspended, nil, "The Tōhoku Shinkansen is suspended, so the alarm rings at the normal time (6:00) for you to decide."),
    (.unknown, nil, "No reliable delay information, so the alarm rings at the normal time (6:00)."),
    (.delayed, 5, "Your Hayabusa is only slightly late, so the alarm rings at the normal time (6:00)."),
    (.delayed, 60, "Your Hayabusa is running late; extra sleep is limited to 30 min so you still make it, alarm at 6:30."),
]

private let likely = DelayPrediction(probability: 0.85, thresholdMinutes: 20, confidence: 0.9)

@Suite("Calendar guard")
struct CalendarGuardTests {
    private let delayed30 = WakeDecision(wakeAt: at(6, 30), extraSleepMinutes: 30, reason: .delayed(minutes: 30))

    private func verdict(_ constraint: CalendarConstraint, _ decision: WakeDecision? = nil) -> CalendarGuardVerdict {
        CalendarGuard.evaluate(constraint: constraint, plan: makePlan(), decision: decision ?? delayed30, calendar: tokyo)
    }

    @Test func plentyOfTimeIsNotAtRisk() {
        #expect(verdict(event(10, 0)) == CalendarGuardVerdict(isAtRisk: false, minutesLate: 0,
                                                             allowedExtraSleepMinutes: 30, suggestion: nil))
        #expect(!verdict(event(9, 25)).isAtRisk)   // deadline 09:20 == arrival
    }

    @Test func slightlyLateReducesTheShift() {
        let v = verdict(event(9, 20))
        #expect(v.isAtRisk)
        #expect(v.minutesLate == 5)
        #expect(v.allowedExtraSleepMinutes == 25)
        #expect(v.suggestion == "The delayed Hayabusa gets you to “Standup” at 9:20 about 5 min late, so wake now and consider an earlier train.")
    }

    @Test func allowedShiftIsRoundedDownToFive() {
        #expect(verdict(event(9, 13)).allowedExtraSleepMinutes == 15)   // 12 min late → 18 → 15
    }

    @Test func veryLateRemovesTheShift() {
        let v = verdict(event(8, 30), nil)
        #expect(v.minutesLate == 55)
        #expect(v.allowedExtraSleepMinutes == 0)
    }

    @Test func untitledEvent() {
        #expect(verdict(event(9, 0, title: nil)).suggestion?.contains("your first event at 9:00") == true)
    }

    @Test func eventBeforeDepartureIsIgnored() {
        #expect(!verdict(event(6, 30)).isAtRisk)
    }
}

@Suite("Contextual wake decision")
struct ContextualDecisionTests {
    @Test func emptyContextMatchesTheBaseDecision() {
        let s = status(.delayed, delay: 30)
        let d = decide(s, .empty)
        let base = WakePlanner.decide(plan: makePlan(), status: s, on: at(0, 0), now: now, calendar: tokyo)
        #expect(d.decision == base)
        #expect(d.base == base)
        #expect(d.adjustments.isEmpty)
        #expect(d.advisory == nil)
        #expect(d.explanation == "Your Hayabusa is 30 min late, so you sleep 30 min more until 6:30.")
    }

    @Test func calendarCapsTheShift() {
        let d = decide(status(.delayed, delay: 30), WakeContext(calendarConstraint: event(9, 20)))
        #expect(d.decision == WakeDecision(wakeAt: at(6, 25), extraSleepMinutes: 25, reason: .capped))
        #expect(d.adjustments == [.calendarCapped(fromMinutes: 30, toMinutes: 25)])
        #expect(d.calendarSuggestion != nil)
        #expect(d.explanation == "The delay would make you late for your first event, so extra sleep is limited to 25 min.")
    }

    @Test func calendarCanKeepTheNormalTime() {
        let d = decide(status(.delayed, delay: 30), WakeContext(calendarConstraint: event(8, 30)))
        #expect(d.decision == WakeDecision(wakeAt: at(6, 0), extraSleepMinutes: 0, reason: .capped))
        #expect(d.explanation == "The delay would make you late for your first event, so the alarm stays at the normal time.")
    }

    @Test func calendarWarnsEvenWithoutAShift() {
        // On time: arrive 08:35 + 15 = 08:50, event 08:00 → at risk, nothing to cap.
        let d = decide(status(.normal), WakeContext(calendarConstraint: event(8, 0)))
        #expect(d.decision == d.base)
        #expect(d.adjustments.isEmpty)
        #expect(d.calendarSuggestion != nil)
    }

    @Test func predictionIsAdvisoryByDefault() {
        let d = decide(status(.normal), WakeContext(prediction: likely))
        #expect(d.decision == WakeDecision(wakeAt: at(6, 0), extraSleepMinutes: 0, reason: .onTime))
        #expect(d.advisory == "A delay of 20+ min looks likely (85%); your alarm only moves on a confirmed delay.")
    }

    @Test func unlikelyPredictionHasNoAdvisory() {
        let d = decide(status(.normal), WakeContext(prediction: DelayPrediction(probability: 0.3, thresholdMinutes: 20, confidence: 0.9)))
        #expect(d.advisory == nil)
    }

    @Test func optInPredictiveShiftIsBounded() {
        let d = decide(status(.normal), WakeContext(prediction: likely, allowPredictiveShift: true))
        #expect(d.decision == WakeDecision(wakeAt: at(6, 15), extraSleepMinutes: 15, reason: .onTime))
        #expect(d.adjustments == [.predictiveShift(minutes: 15, probability: 0.85)])
        #expect(d.explanation == "A 20+ min delay is 85% likely, so you sleep 15 min more (you opted in to predictive shifts).")
    }

    @Test func predictiveShiftRespectsLatestSafeWake() {
        // Depart 06:50, prep 45, assumed delay 10 → latest safe 06:15 → min(10, 30, 15, 15) = 10.
        let p = DelayPrediction(probability: 0.95, thresholdMinutes: 10, confidence: 0.95)
        let d = decide(status(.normal), plan: makePlan(departure: (6, 50)), WakeContext(prediction: p, allowPredictiveShift: true))
        #expect(d.decision.extraSleepMinutes == 10)
        let tight = decide(status(.normal), plan: makePlan(departure: (6, 40)), WakeContext(prediction: p, allowPredictiveShift: true))
        #expect(tight.decision.extraSleepMinutes == 5)
    }

    @Test func predictiveShiftRequiresHighConfidence() {
        let shaky = DelayPrediction(probability: 0.9, thresholdMinutes: 20, confidence: 0.5)
        #expect(decide(status(.normal), WakeContext(prediction: shaky, allowPredictiveShift: true)).decision.extraSleepMinutes == 0)
        let small = DelayPrediction(probability: 0.9, thresholdMinutes: 5, confidence: 0.9)
        #expect(decide(status(.normal), WakeContext(prediction: small, allowPredictiveShift: true)).decision.extraSleepMinutes == 0)
    }

    @Test func predictiveShiftNeverOverridesSuspensionOrStaleData() {
        let ctx = WakeContext(prediction: likely, allowPredictiveShift: true)
        #expect(decide(status(.suspended), ctx).decision.extraSleepMinutes == 0)
        #expect(decide(status(.delayed, delay: 30, fetchedAt: at(3, 0)), ctx).decision.extraSleepMinutes == 0)
    }

    @Test func predictiveShiftDoesNotStackOnAConfirmedDelay() {
        let d = decide(status(.delayed, delay: 10), WakeContext(prediction: likely, allowPredictiveShift: true))
        #expect(d.decision.extraSleepMinutes == 10)
        #expect(d.adjustments.isEmpty)
    }

    @Test func zeroCapBlocksPredictiveShift() {
        let d = decide(status(.normal), plan: makePlan(cap: 0), WakeContext(prediction: likely, allowPredictiveShift: true))
        #expect(d.decision.extraSleepMinutes == 0)
    }

    @Test func smartWakeRingsEarlier() {
        let smart = SmartWakeChoice(wakeAt: at(6, 20), kind: .lightSleep, reason: "You were in light sleep at 6:20, the easiest moment to wake.")
        let d = decide(status(.delayed, delay: 30), WakeContext(smartWake: smart))
        #expect(d.decision == WakeDecision(wakeAt: at(6, 20), extraSleepMinutes: 20, reason: .delayed(minutes: 30)))
        #expect(d.adjustments == [.smartWakeEarlier(minutes: 10)])
        #expect(d.explanation == smart.reason)
    }

    @Test func smartWakeBeforeTheNormalTime() {
        let smart = SmartWakeChoice(wakeAt: at(5, 50), kind: .stirring, reason: "x")
        let d = decide(status(.normal), WakeContext(smartWake: smart))
        #expect(d.decision == WakeDecision(wakeAt: at(5, 50), extraSleepMinutes: 0, reason: .onTime))
    }

    @Test func smartWakeIsIgnoredWhenLaterPlannedOrTooEarly() {
        let later = SmartWakeChoice(wakeAt: at(6, 40), kind: .lightSleep, reason: "x")
        let planned = SmartWakeChoice(wakeAt: at(6, 10), kind: .planned, reason: "x")
        let tooEarly = SmartWakeChoice(wakeAt: at(5, 0), kind: .lightSleep, reason: "x")
        for smart in [later, planned, tooEarly] {
            let d = decide(status(.delayed, delay: 30), WakeContext(smartWake: smart))
            #expect(d.decision == d.base)
        }
    }

    @Test func contextNeverWakesLaterThanBaseWithoutOptIn() {
        let smart = SmartWakeChoice(wakeAt: at(6, 12), kind: .lightSleep, reason: "x")
        for delay in stride(from: 0, through: 90, by: 7) {
            for constraint in [event(8, 0), event(9, 10), event(11, 0)] {
                let d = decide(status(.delayed, delay: delay),
                               WakeContext(calendarConstraint: constraint, prediction: likely, smartWake: smart))
                #expect(d.decision.wakeAt <= d.base.wakeAt)
                #expect(d.decision.extraSleepMinutes <= d.base.extraSleepMinutes)
            }
        }
    }

    @Test(arguments: explanationCases)
    func explanations(kind: LineStatusKind, delay: Int?, text: String) {
        #expect(decide(status(kind, delay: delay), .empty).explanation == text)
    }

    @Test func staleExplanation() {
        let d = decide(status(.delayed, delay: 30, fetchedAt: at(3, 0)), .empty)
        #expect(d.explanation == "Delay information is out of date, so the alarm rings at the normal time (6:00).")
    }
}
