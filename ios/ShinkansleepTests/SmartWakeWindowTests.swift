//
//  SmartWakeWindowTests.swift
//  ShinkansleepTests
//
//  Planned 06:30, window 06:00–06:30, latest safe 06:45 unless stated.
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

private func at(_ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
    tokyo.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: hour, minute: minute, second: second))!
}

private func s(_ start: Date, _ end: Date, _ stage: SleepStage) -> SleepStageSample {
    SleepStageSample(start: start, end: end, stage: stage)
}

private func choose(_ samples: [SleepStageSample], planned: Date = at(6, 30),
                    latestSafe: Date = at(6, 45)) -> SmartWakeChoice {
    SmartWakeWindow.choose(samples: samples, planned: planned, latestSafe: latestSafe, calendar: tokyo)
}

@Suite("Smart wake window")
struct SmartWakeWindowTests {
    @Test func noDataFallsBackToPlanned() {
        let c = choose([])
        #expect(c.wakeAt == at(6, 30))
        #expect(c.kind == .planned)
        #expect(c.reason == "No sleep data for the wake window, so the alarm rings at 6:30.")
    }

    @Test func dataOutsideTheWindowFallsBack() {
        #expect(choose([s(at(1, 0), at(5, 0), .core)]).kind == .planned)
    }

    @Test func invalidSamplesAreIgnored() {
        #expect(choose([s(at(6, 10), at(6, 10), .awake), s(at(6, 20), at(6, 15), .core)]).kind == .planned)
    }

    @Test func picksLightSleepBeforeDeepSleep() {
        let c = choose([s(at(5, 50), at(6, 20), .core), s(at(6, 20), at(6, 40), .deep)])
        #expect(c.wakeAt == at(6, 19))
        #expect(c.kind == .lightSleep)
        #expect(c.reason == "You were in light sleep at 6:19, the easiest moment to wake.")
    }

    @Test func prefersTheLightToAwakeTransition() {
        let c = choose([s(at(5, 30), at(6, 10), .deep), s(at(6, 10), at(6, 25), .core),
                        s(at(6, 25), at(6, 27), .awake), s(at(6, 27), at(6, 40), .core)])
        #expect(c.wakeAt == at(6, 25))
        #expect(c.kind == .stirring)
        #expect(c.reason == "You were already stirring at 6:25, so we woke you then.")
    }

    @Test func briefEarlyStirDoesNotStealHalfAnHour() {
        let c = choose([s(at(5, 30), at(6, 0), .core), s(at(6, 0), at(6, 1), .awake), s(at(6, 1), at(6, 40), .core)])
        #expect(c.wakeAt == at(6, 30))
        #expect(c.kind == .lightSleep)
    }

    @Test func deepSleepThroughoutFallsBack() {
        let c = choose([s(at(5, 0), at(7, 0), .deep)])
        #expect(c.wakeAt == at(6, 30))
        #expect(c.kind == .planned)
    }

    @Test func remIsAcceptable() {
        let c = choose([s(at(5, 50), at(6, 40), .rem)])
        #expect(c.wakeAt == at(6, 30))
        #expect(c.kind == .rem)
    }

    @Test func neverRingsAfterPlannedEvenWithRoomToLatestSafe() {
        let c = choose([s(at(6, 0), at(7, 0), .core)])
        #expect(c.wakeAt == at(6, 30))
    }

    @Test func latestSafeBeforePlannedWins() {
        let c = choose([s(at(5, 0), at(7, 0), .core)], latestSafe: at(6, 20))
        #expect(c.wakeAt == at(6, 20))
        let fallback = choose([], latestSafe: at(6, 20))
        #expect(fallback.wakeAt == at(6, 20))
    }

    @Test func secondsAreAlignedToWholeMinutesInsideTheSample() {
        let c = choose([s(at(6, 10, 30), at(6, 20, 30), .core), s(at(6, 20, 30), at(6, 50), .deep)])
        #expect(c.wakeAt == at(6, 20))
        #expect(c.wakeAt >= at(6, 10, 30))
    }

    @Test func choiceIsNeverAfterLatestSafe() {
        let stages: [SleepStage] = [.core, .deep, .rem, .awake, .core, .deep, .awake]
        var samples: [SleepStageSample] = []
        var t = at(5, 41, 13)
        for (i, stage) in stages.enumerated() {
            let end = t.addingTimeInterval(TimeInterval((7 + i * 3) * 60 + 11))
            samples.append(s(t, end, stage))
            t = end
        }
        for safeMinute in 0..<50 {
            let latestSafe = at(6, 0).addingTimeInterval(TimeInterval(safeMinute * 60))
            let c = choose(samples, latestSafe: latestSafe)
            #expect(c.wakeAt <= latestSafe)
            #expect(c.wakeAt <= at(6, 30))
        }
    }
}
