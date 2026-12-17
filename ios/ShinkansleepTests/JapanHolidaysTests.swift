//
//  JapanHolidaysTests.swift
//  ShinkansleepTests
//
//  Wave 1 F1: Japanese public holidays (port of backend/src/ml/calendar.ts), holiday skipping
//  in WakePlanner.nextOccurrence, and the wave 1 TrainPlan fields (decoding, wake from departure).
//

import Foundation
import Testing
@testable import Shinkansleep

private let holidayTokyo: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
    calendar.locale = Locale(identifier: "en_US_POSIX")
    return calendar
}()

private func hJST(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
    holidayTokyo.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

private func pairs(_ year: Int) -> [String] {
    JapanHolidays.holidays(in: year).map { String(format: "%02d-%02d", $0.month, $0.day) }
}

@Suite("Japan holidays")
struct JapanHolidaysTests {
    @Test func holidays2026MatchTheCabinetOfficeList() {
        #expect(pairs(2026) == ["01-01", "01-12", "02-11", "02-23", "03-20", "04-29", "05-03", "05-04",
                                "05-05", "05-06", "07-20", "08-11", "09-21", "09-22", "09-23", "10-12",
                                "11-03", "11-23"])
    }

    @Test func holidays2027() {
        #expect(pairs(2027) == ["01-01", "01-11", "02-11", "02-23", "03-21", "03-22", "04-29", "05-03",
                                "05-04", "05-05", "07-19", "08-11", "09-20", "09-23", "10-11", "11-03",
                                "11-23"])
    }

    @Test func holidays2030() {
        #expect(pairs(2030) == ["01-01", "01-14", "02-11", "02-23", "03-20", "04-29", "05-03", "05-04",
                                "05-05", "05-06", "07-15", "08-11", "08-12", "09-16", "09-23", "10-14",
                                "11-03", "11-04", "11-23"])
    }

    @Test func substituteHolidays() {
        // Constitution Day 2026-05-03 is a Sunday; 4 and 5 are holidays → substitute on the 6th.
        #expect(JapanHolidays.isHoliday(year: 2026, month: 5, day: 6))
        // Vernal Equinox 2027-03-21 is a Sunday → Monday 22nd.
        #expect(JapanHolidays.isHoliday(year: 2027, month: 3, day: 22))
        // New Year's Day 2028 is a Saturday: no substitute.
        #expect(!JapanHolidays.isHoliday(year: 2028, month: 1, day: 3))
    }

    @Test func citizensHoliday() {
        // Silver Week 2026: Respect for the Aged Day (21st) and the equinox (23rd) → 22nd.
        #expect(JapanHolidays.isHoliday(year: 2026, month: 9, day: 22))
        #expect(!JapanHolidays.isHoliday(year: 2027, month: 9, day: 21))
    }

    @Test func ordinaryDaysAreNotHolidays() {
        #expect(!JapanHolidays.isHoliday(year: 2026, month: 12, day: 14))
        #expect(!JapanHolidays.isHoliday(year: 2026, month: 12, day: 31))
        #expect(!JapanHolidays.isHoliday(year: 2026, month: 1, day: 2))
    }

    @Test func computedYearsBeyondTheTable() {
        // 2031: equinoxes 21 March and 23 September; Coming of Age Day 13 January.
        let equinox2031 = JapanHolidays.equinox(in: 2031)
        #expect(equinox2031.spring == 21)
        #expect(equinox2031.autumn == 23)
        #expect(JapanHolidays.isHoliday(year: 2031, month: 1, day: 13))
        // The formula agrees with the published table.
        for year in 2026...2030 {
            let y = Double(year - 1980)
            let shift = Double((year - 1980) / 4)
            #expect(Int((20.8431 + 0.242194 * y - shift).rounded(.down)) == JapanHolidays.publishedEquinox[year]?.spring)
            #expect(Int((23.2488 + 0.242194 * y - shift).rounded(.down)) == JapanHolidays.publishedEquinox[year]?.autumn)
        }
    }

    @Test func outsideTheSupportedRangeNothingIsAHoliday() {
        #expect(!JapanHolidays.isHoliday(year: 2150, month: 1, day: 1))
        #expect(JapanHolidays.holidays(in: 1900).isEmpty)
    }

    @Test func dateAndCalendar() {
        #expect(JapanHolidays.isHoliday(hJST(2027, 1, 1, 6, 0), calendar: holidayTokyo))
        #expect(!JapanHolidays.isHoliday(hJST(2027, 1, 2, 6, 0), calendar: holidayTokyo))
    }

    @Test func dayArithmetic() {
        #expect(JapanHolidays.ordinal(1970, 1, 1) == 0)
        #expect(JapanHolidays.weekday(ofOrdinal: 0) == 4) // Thursday
        #expect(JapanHolidays.weekday(ofOrdinal: JapanHolidays.ordinal(2026, 12, 14)) == 1) // Monday
        let ordinal = JapanHolidays.ordinal(2028, 2, 29)
        let leapDay = JapanHolidays.civil(fromOrdinal: ordinal)
        #expect(leapDay.year == 2028 && leapDay.month == 2 && leapDay.day == 29)
        let next = JapanHolidays.civil(fromOrdinal: ordinal + 1)
        #expect(next.year == 2028 && next.month == 3 && next.day == 1)
    }
}

// MARK: - nextOccurrence skips holidays

private func weekdayPlan(weekdays: Set<Int> = TrainPlan.weekdaysMonToFri, skipHolidays: Bool = true) -> TrainPlan {
    var plan = TrainPlan.sample()
    plan.weekdays = weekdays
    plan.skipHolidays = skipHolidays
    return plan
}

@Suite("Next occurrence — holidays")
struct HolidayOccurrenceTests {
    @Test func newYearIsSkipped() {
        // Thu 2026-12-31 07:00 → Fri 1 Jan is a holiday → Mon 4 Jan 2027.
        #expect(WakePlanner.nextOccurrence(of: weekdayPlan(), after: hJST(2026, 12, 31, 7, 0), calendar: holidayTokyo)
                == hJST(2027, 1, 4, 6, 0))
    }

    @Test func goldenWeekIsSkipped() {
        // Tue 2026-04-28 07:00 → 29 Apr holiday, Thu 30 Apr is a working day.
        #expect(WakePlanner.nextOccurrence(of: weekdayPlan(), after: hJST(2026, 4, 28, 7, 0), calendar: holidayTokyo)
                == hJST(2026, 4, 30, 6, 0))
        // Fri 1 May 07:00 → 4, 5, 6 May are holidays → Thu 7 May.
        #expect(WakePlanner.nextOccurrence(of: weekdayPlan(), after: hJST(2026, 5, 1, 7, 0), calendar: holidayTokyo)
                == hJST(2026, 5, 7, 6, 0))
    }

    @Test func optingOutRingsOnHolidays() {
        #expect(WakePlanner.nextOccurrence(of: weekdayPlan(skipHolidays: false), after: hJST(2026, 12, 31, 7, 0),
                                           calendar: holidayTokyo) == hJST(2027, 1, 1, 6, 0))
    }

    @Test func oneOffPlansIgnoreHolidays() {
        #expect(WakePlanner.nextOccurrence(of: weekdayPlan(weekdays: []), after: hJST(2026, 12, 31, 7, 0),
                                           calendar: holidayTokyo) == hJST(2027, 1, 1, 6, 0))
    }

    @Test func mondayOnlyPlanSkipsAMondayHoliday() {
        // Mon 2027-01-11 is Coming of Age Day → Mon 18 Jan.
        #expect(WakePlanner.nextOccurrence(of: weekdayPlan(weekdays: [2]), after: hJST(2027, 1, 5, 7, 0),
                                           calendar: holidayTokyo) == hJST(2027, 1, 18, 6, 0))
    }

    @Test func appliesMatchesWeekdayAndHoliday() {
        let plan = weekdayPlan()
        #expect(WakePlanner.applies(plan, onDayOf: hJST(2026, 12, 14), calendar: holidayTokyo))
        #expect(!WakePlanner.applies(plan, onDayOf: hJST(2026, 12, 19), calendar: holidayTokyo)) // Saturday
        #expect(!WakePlanner.applies(plan, onDayOf: hJST(2027, 1, 1), calendar: holidayTokyo))
        #expect(WakePlanner.applies(weekdayPlan(weekdays: []), onDayOf: hJST(2027, 1, 1), calendar: holidayTokyo))
    }
}

// MARK: - TrainPlan wave 1 fields

@Suite("TrainPlan — legs, arrive by, holidays")
struct TrainPlanWave1Tests {
    @Test func plansSavedBeforeWave1DecodeWithDefaults() throws {
        let json = """
        {"id":"5A3E0F3C-0000-4000-8000-000000000002","label":"Commute","line":"tohoku",
         "departureStation":"Sendai","departureTime":{"hour":7,"minute":5},"weekdays":[2,3],
         "normalWakeTime":{"hour":6,"minute":0},"prepMinutes":45,"maxExtraSleepMinutes":30,"isEnabled":true,
         "arrivalStation":"Tokyo"}
        """
        let plan = try JSONDecoder().decode(TrainPlan.self, from: Data(json.utf8))
        #expect(plan.transfers.isEmpty)
        #expect(plan.firstLegRideMinutes == nil)
        #expect(plan.arriveBy == nil)
        #expect(plan.skipHolidays)
        #expect(plan.arrivalStation == "Tokyo")
    }

    @Test func legsRoundTrip() throws {
        var plan = TrainPlan.sample()
        plan.arrivalStation = "Kyoto"
        plan.transfers = [PlanLeg(line: .tokaido, fromStation: "Tokyo",
                                  departureTime: DateComponents(hour: 8, minute: 30), rideMinutes: 135,
                                  minTransferMinutes: 8)]
        plan.firstLegRideMinutes = 90
        plan.arriveBy = DateComponents(hour: 11, minute: 0)
        plan.skipHolidays = false
        let decoded = try JSONDecoder().decode(TrainPlan.self, from: JSONEncoder().encode(plan))
        #expect(decoded == plan)
        #expect(decoded.legLines == [.tohoku, .tokaido])
        #expect(decoded.isMultiLeg)
    }

    @Test func legWithoutTransferMinutesDefaultsToFour() throws {
        let json = #"{"line":"yamanote","fromStation":"Tokyo","departureTime":{"hour":8,"minute":0},"rideMinutes":12}"#
        let leg = try JSONDecoder().decode(PlanLeg.self, from: Data(json.utf8))
        #expect(leg.minTransferMinutes == 4)
        #expect(leg.rideMinutes == 12)
    }

    @Test func memberwiseDefaults() {
        let plan = TrainPlan.sample()
        #expect(plan.transfers.isEmpty)
        #expect(plan.skipHolidays)
        #expect(!plan.isMultiLeg)
        #expect(PlanLeg(line: .yamanote, fromStation: "Tokyo", departureTime: DateComponents(hour: 8, minute: 0),
                        rideMinutes: 5).minTransferMinutes == 4)
    }

    @Test func sanitizedClampsLegs() {
        var plan = TrainPlan.sample()
        plan.firstLegRideMinutes = -5
        plan.transfers = [PlanLeg(line: .yamanote, fromStation: "Tokyo", departureTime: DateComponents(hour: 8, minute: 0),
                                  rideMinutes: -1, minTransferMinutes: 500)]
        let clean = plan.sanitized()
        #expect(clean.firstLegRideMinutes == 0)
        #expect(clean.transfers[0].rideMinutes == 0)
        #expect(clean.transfers[0].minTransferMinutes == 120)
    }

    @Test func autoLabel() {
        var plan = TrainPlan.sample()
        plan.departureStation = "Shinagawa"
        plan.arrivalStation = "Kyoto"
        #expect(plan.autoLabel == "Shinagawa → Kyoto")
        plan.arrivalStation = nil
        #expect(plan.autoLabel == "Shinagawa")
    }

    @Test func wakeFromDepartureMinusPrep() {
        #expect(TrainPlan.wakeTime(forDeparture: DateComponents(hour: 7, minute: 5), prepMinutes: 45)
                == DateComponents(hour: 6, minute: 20))
        #expect(TrainPlan.wakeTime(forDeparture: DateComponents(hour: 0, minute: 30), prepMinutes: 45)
                == DateComponents(hour: 23, minute: 45))
        #expect(TrainPlan.wakeTime(forDeparture: DateComponents(hour: 7, minute: 0), prepMinutes: -10)
                == DateComponents(hour: 7, minute: 0))
    }
}
