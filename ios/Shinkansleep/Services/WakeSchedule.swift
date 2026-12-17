//
//  WakeSchedule.swift
//  Shinkansleep — Services
//
//  Small calendar helpers for the UI (time pickers, labels). Occurrence and
//  reschedule math lives in Core's WakePlanner.
//

import Foundation

enum WakeSchedule {
    /// Date for "hour:minute" components, today, for pickers.
    static func date(from components: DateComponents, calendar: Calendar = .current) -> Date {
        calendar.date(bySettingHour: components.hour ?? 0, minute: components.minute ?? 0, second: 0, of: Date()) ?? Date()
    }

    /// Hour/minute components of a picker date.
    static func components(from date: Date, calendar: Calendar = .current) -> DateComponents {
        calendar.dateComponents([.hour, .minute], from: date)
    }

    /// "06:00"-style label for hour/minute components.
    static func label(for components: DateComponents) -> String {
        String(format: "%02d:%02d", components.hour ?? 0, components.minute ?? 0)
    }

    /// Short weekday names in Calendar order (index 0 = Sunday = weekday 1).
    static var shortWeekdaySymbols: [String] { Calendar.current.veryShortWeekdaySymbols }
    static var weekdaySymbols: [String] { Calendar.current.weekdaySymbols }

    /// "Mon–Fri", "Every day", "Once", or "Mon, Wed".
    static func summary(for weekdays: Set<Int>) -> String {
        // Wave 1 (polish): localized (String Catalog).
        if weekdays.isEmpty { return String(localized: "Once") }
        if weekdays.count == 7 { return String(localized: "Every day") }
        if weekdays == TrainPlan.weekdaysMonToFri { return String(localized: "Weekdays") }
        if weekdays == [1, 7] { return String(localized: "Weekends") }
        let symbols = Calendar.current.shortWeekdaySymbols
        return weekdays.sorted().compactMap { (1...7).contains($0) ? symbols[$0 - 1] : nil }.joined(separator: ", ")
    }
}
