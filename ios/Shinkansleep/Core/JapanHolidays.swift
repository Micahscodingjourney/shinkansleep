//
//  JapanHolidays.swift
//  Shinkansleep — Core
//
//  Japanese national holidays (国民の祝日), a port of backend/src/ml/calendar.ts so the
//  device and the server agree on which days are holidays. Pure Foundation, no I/O.
//
//  Rules (Act on National Holidays): fixed dates, "Happy Monday" holidays, the spring and
//  autumn equinox days, substitute holidays (振替休日: a holiday on a Sunday moves to the next
//  day that is not a holiday) and citizens' holidays (国民の休日: a weekday that is not a
//  Sunday and sits between two holidays). The equinox days for 2026-2030 are the published
//  ones (same table as the backend); other years 1980-2099 use the standard approximation.
//  Years outside that range have no holidays (the alarm then simply rings: fail safe).
//

import Foundation

enum JapanHolidays {
    /// Published equinox days (spring = March, autumn = September), as in calendar.ts.
    static let publishedEquinox: [Int: (spring: Int, autumn: Int)] = [
        2026: (20, 23),
        2027: (21, 23),
        2028: (20, 22),
        2029: (20, 23),
        2030: (20, 23),
    ]

    /// Years the rules are computed for.
    static let supportedYears: ClosedRange<Int> = 1980...2099

    /// True when year-month-day (a Japanese calendar date) is a national holiday.
    static func isHoliday(year: Int, month: Int, day: Int) -> Bool {
        guard supportedYears.contains(year) else { return false }
        return holidayOrdinals(in: year).contains(ordinal(year, month, day))
    }

    /// True when the day containing `date`, read in `calendar` (its time zone), is a holiday.
    /// Pass a calendar in Asia/Tokyo for Japan dates; the app's planner calendar is used for
    /// alarms because that's the day the alarm rings on.
    static func isHoliday(_ date: Date, calendar: Calendar) -> Bool {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return false }
        return isHoliday(year: year, month: month, day: day)
    }

    /// Every holiday of `year` as (month, day), sorted. Empty outside `supportedYears`.
    static func holidays(in year: Int) -> [(month: Int, day: Int)] {
        guard supportedYears.contains(year) else { return [] }
        return holidayOrdinals(in: year).sorted().map { ordinal in
            let (_, month, day) = civil(fromOrdinal: ordinal)
            return (month, day)
        }
    }

    /// (spring, autumn) equinox day of month for `year`.
    static func equinox(in year: Int) -> (spring: Int, autumn: Int) {
        if let published = publishedEquinox[year] { return published }
        // Standard approximation, valid 1980-2099.
        let y = Double(year - 1980)
        let leapShift = Double((year - 1980) / 4)
        let spring = Int((20.8431 + 0.242194 * y - leapShift).rounded(.down))
        let autumn = Int((23.2488 + 0.242194 * y - leapShift).rounded(.down))
        return (spring, autumn)
    }

    // MARK: Rules

    /// Holidays of `year` as day ordinals (days since 1970-01-01).
    private static func holidayOrdinals(in year: Int) -> Set<Int> {
        let eq = equinox(in: year)
        let base: [(Int, Int)] = [
            (1, 1), (1, nthMonday(year, 1, 2)), (2, 11), (2, 23), (3, eq.spring), (4, 29),
            (5, 3), (5, 4), (5, 5), (7, nthMonday(year, 7, 3)), (8, 11), (9, nthMonday(year, 9, 3)),
            (9, eq.autumn), (10, nthMonday(year, 10, 2)), (11, 3), (11, 23),
        ]
        let baseOrdinals = base.map { ordinal(year, $0.0, $0.1) }
        var set = Set(baseOrdinals)
        // Citizens' holiday: a non-Sunday day sandwiched between two holidays.
        for day in baseOrdinals {
            let mid = day + 1
            if set.contains(day + 2), !set.contains(mid), weekday(ofOrdinal: mid) != 0 {
                set.insert(mid)
            }
        }
        // Substitute holiday: a holiday on Sunday moves to the next day that is not a holiday.
        for day in baseOrdinals where weekday(ofOrdinal: day) == 0 {
            var next = day + 1
            while set.contains(next) { next += 1 }
            set.insert(next)
        }
        return set
    }

    /// Day of month of the n-th Monday of `month`.
    private static func nthMonday(_ year: Int, _ month: Int, _ n: Int) -> Int {
        let first = weekday(ofOrdinal: ordinal(year, month, 1))   // 0 = Sunday … 6 = Saturday
        return 1 + ((8 - first) % 7) + (n - 1) * 7
    }

    // MARK: Day arithmetic (proleptic Gregorian, no time zones)

    /// Days since 1970-01-01 (H. Hinnant's days_from_civil).
    static func ordinal(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    /// Inverse of `ordinal`.
    static func civil(fromOrdinal days: Int) -> (year: Int, month: Int, day: Int) {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        let year = yoe + era * 400 + (month <= 2 ? 1 : 0)
        return (year, month, day)
    }

    /// 0 = Sunday … 6 = Saturday (1970-01-01 was a Thursday).
    static func weekday(ofOrdinal days: Int) -> Int {
        let w = (days + 4) % 7
        return w >= 0 ? w : w + 7
    }
}
