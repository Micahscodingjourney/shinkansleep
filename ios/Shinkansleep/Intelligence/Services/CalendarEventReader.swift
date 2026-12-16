//
//  CalendarEventReader.swift
//  Shinkansleep — Intelligence
//
//  Read-only access to the user's first event of a day (EventKit), for the briefing and Ask's
//  `get_first_event`. Asked for only when the user turns on "Use my calendar"; never writes.
//

@preconcurrency import EventKit
import Foundation

/// Stateless: each call uses its own `EKEventStore`, so nothing non-Sendable crosses actors.
struct CalendarEventReader: Sendable {
    var isAuthorized: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    /// Shows the system prompt (NSCalendarsFullAccessUsageDescription).
    func requestAccess() async -> Bool {
        let store = EKEventStore()
        return (try? await store.requestFullAccessToEvents()) ?? false
    }

    /// First timed (non all-day) event starting on the day of `day`, at or after `notBefore`.
    func firstEvent(onDayOf day: Date, notBefore: Date, calendar: Calendar) -> AskEvent? {
        guard isAuthorized else { return nil }
        let store = EKEventStore()
        let start = calendar.startOfDay(for: day)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
        let predicate = store.predicateForEvents(withStart: max(start, notBefore), end: end, calendars: nil)
        let event = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.startDate >= notBefore }
            .min { $0.startDate < $1.startDate }
        guard let event else { return nil }
        return AskEvent(title: event.title ?? "Event", start: event.startDate)
    }
}
