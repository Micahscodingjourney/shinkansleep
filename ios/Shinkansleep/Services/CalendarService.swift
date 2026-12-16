//
//  CalendarService.swift
//  Shinkansleep — Services
//
//  Opt-in calendar awareness (Settings → "Check my first meeting"). Reads the first timed
//  event on the day of an alarm occurrence and turns it into a Core `CalendarConstraint`.
//  `WakePlanner.decide(..., context:)` then runs `CalendarGuard`, which can only *reduce*
//  extra sleep when the delayed train would make the user late; it never moves an alarm later.
//
//  Uses iOS 17's full-access API (`requestFullAccessToEvents`). Event details never leave
//  the device and are not stored; only the start time and title are used.
//

import EventKit
import Foundation
import Observation

@MainActor
@Observable
final class CalendarService {
    enum Access: Sendable, Equatable { case notDetermined, granted, denied }

    private(set) var access: Access

    @ObservationIgnored private var store = EKEventStore()

    init() {
        access = Self.currentAccess()
    }

    static func currentAccess() -> Access {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .granted
        case .notDetermined: .notDetermined
        case .denied, .restricted, .writeOnly: .denied
        @unknown default: .denied
        }
    }

    func refreshAccess() {
        access = Self.currentAccess()
    }

    /// Asks for full access to events. Returns whether it was granted.
    @discardableResult
    func requestAccess() async -> Bool {
        let granted = await Self.requestFullAccess()
        access = granted ? .granted : Self.currentAccess()
        // A store created before access was granted may not see events.
        if granted { store = EKEventStore() }
        return granted
    }

    /// Uses its own store so no non-Sendable value crosses the main actor.
    private nonisolated static func requestFullAccess() async -> Bool {
        let store = EKEventStore()
        return (try? await store.requestFullAccessToEvents()) ?? false
    }

    /// The first timed (not all-day) event that starts on the day of `day`, after `notBefore`.
    func firstEvent(onDayOf day: Date, notBefore: Date, calendar: Calendar) -> CalendarFirstEvent? {
        guard access == .granted else { return nil }
        let start = calendar.startOfDay(for: day)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let events = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.startDate >= notBefore && $0.status != .canceled }
            .sorted { $0.startDate < $1.startDate }
        guard let first = events.first else { return nil }
        return CalendarFirstEvent(start: first.startDate, title: first.title)
    }

    /// Builds the constraint for `plan`'s occurrence on `occurrence`'s day, or nil when there is
    /// no event after the scheduled departure (or access is missing).
    func constraint(for plan: TrainPlan, occurrence: Date, rideMinutes: Int, travelMinutes: Int,
                    calendar: Calendar) -> CalendarConstraint? {
        let departure = WakePlanner.departureDate(for: plan, wakeDate: occurrence, calendar: calendar)
        guard let event = firstEvent(onDayOf: departure, notBefore: departure, calendar: calendar) else { return nil }
        return CalendarConstraint(firstEventStart: event.start, rideMinutes: rideMinutes,
                                  travelMinutesFromArrival: travelMinutes, title: event.title)
    }
}

/// The parts of an event we use (plain values, Sendable).
struct CalendarFirstEvent: Sendable, Equatable {
    var start: Date
    var title: String?
}
