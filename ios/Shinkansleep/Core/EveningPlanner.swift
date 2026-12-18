//
//  EveningPlanner.swift
//  Shinkansleep — Core
//
//  Wave 2 (evening, docs/WAVE2.md §7 N): evening mode and the last-train guardian.
//
//  - `PlanKind`: a plan is a morning plan (the wake alarm, as always) or an evening plan
//    ("get me home on the last train"). Evening plans never create AlarmKit wake alarms:
//    `EveningPlanner.wakeAlarmPlans` is the filter the alarm pipeline uses.
//  - When to nudge: from tonight's last connection (`LastTrainConnection`), the walk to the
//    station and live delays, a "heads up", a "leave now" and, when a delay costs the
//    connection, a "your last train changed" notification, rate limited per evening.
//  - Where the rider is: a straight-line distance to home (inside the home geofence = already
//    home, no nudges) and to the station (walk minutes), when location is allowed.
//
//  Nothing here touches an alarm. Pure Foundation: compiles and is tested on Linux.
//

import Foundation

// MARK: - PlanKind

/// What a plan is for. Older saved plans decode as `.morning`.
enum PlanKind: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Wake alarm before the train (the app's original job).
    case morning
    /// Last train home: "leave now" notifications, never a wake alarm.
    case evening

    var id: String { rawValue }
}

extension TrainPlan {
    var isEvening: Bool { kind == .evening }

    /// Only morning plans get an AlarmKit wake alarm.
    var createsWakeAlarm: Bool { kind == .morning }
}

// MARK: - EveningPlanner

enum EveningPlanner {
    /// The evening card shows from 21:00.
    static let cardFromHour = 21
    /// Fetching starts a little earlier, so a heads-up for an early last train is on time.
    static let fetchFromHour = 20
    /// An evening lasts until 03:00 the next morning (the railway service day).
    static let eveningEndsHour = 3
    /// "Heads up" this long before it's time to leave.
    static let headsUpMinutes = 20
    /// A "leave now" still goes out this long after the leave time (the rider may be running late).
    static let leaveNowGraceMinutes = 5
    /// A delay that moves the leave time earlier by at least this much is worth a notification.
    static let changedThresholdMinutes = 3
    /// At most this many evening notifications per plan and evening...
    static let maxNudgesPerEvening = 3
    /// ...at least this far apart.
    static let minNudgeSpacing: TimeInterval = 10 * 60
    /// Refetch every 15 min, every 5 min within 45 min of the leave time.
    static let refetchInterval: TimeInterval = 15 * 60
    static let closeRefetchInterval: TimeInterval = 5 * 60
    static let closeWindow: TimeInterval = 45 * 60

    // MARK: Plans

    /// The plans that may get a wake alarm: every plan except evening plans.
    static func wakeAlarmPlans(_ plans: [TrainPlan]) -> [TrainPlan] {
        plans.filter(\.createsWakeAlarm)
    }

    /// Start of the day the evening of `now` belongs to (before 03:00 counts as last night).
    static func eveningDay(containing now: Date, calendar: Calendar) -> Date {
        let shifted = calendar.date(byAdding: .hour, value: -eveningEndsHour, to: now) ?? now
        return calendar.startOfDay(for: shifted)
    }

    /// True between `fromHour`:00 and 03:00.
    static func isEvening(_ now: Date, fromHour: Int, calendar: Calendar) -> Bool {
        let hour = calendar.component(.hour, from: now)
        return hour >= fromHour || hour < eveningEndsHour
    }

    /// An enabled evening plan whose weekdays include tonight (no weekdays = every evening).
    static func isActiveTonight(_ plan: TrainPlan, now: Date, calendar: Calendar) -> Bool {
        guard plan.isEvening, plan.isEnabled else { return false }
        if plan.weekdays.isEmpty { return true }
        let weekday = calendar.component(.weekday, from: eveningDay(containing: now, calendar: calendar))
        return plan.weekdays.contains(weekday)
    }

    /// Evening plans to guard right now (fetch window, from 20:00).
    static func plansToGuard(_ plans: [TrainPlan], now: Date, calendar: Calendar) -> [TrainPlan] {
        guard isEvening(now, fromHour: fetchFromHour, calendar: calendar) else { return [] }
        return plans.filter { isActiveTonight($0, now: now, calendar: calendar) }
    }

    /// Time to fetch `/v1/last-train` again?
    static func shouldFetch(lastFetch: Date?, leaveAt: Date?, now: Date) -> Bool {
        guard let lastFetch else { return true }
        let age = now.timeIntervalSince(lastFetch)
        if age < 0 { return true }
        if let leaveAt, abs(leaveAt.timeIntervalSince(now)) <= closeWindow { return age >= closeRefetchInterval }
        return age >= refetchInterval
    }

    // MARK: Leave time

    /// When to walk out: the connection's `leaveBy` minus the walk to the station.
    static func leaveTime(for connection: LastTrainConnection, walkMinutes: Int) -> Date {
        connection.leaveBy.addingTimeInterval(-TimeInterval(max(0, walkMinutes) * 60))
    }

    /// What the evening card says.
    enum CardState: Sendable, Equatable {
        /// "Last train tonight 23:41, leave by 23:20" (`minutesLeft` until the leave time).
        case upcoming(lastTrain: Date, leaveAt: Date, minutesLeft: Int)
        /// The leave time has come (until the train leaves).
        case leaveNow(lastTrain: Date, leaveAt: Date)
        /// The last train has left.
        case gone(lastTrain: Date)
    }

    static func cardState(connection: LastTrainConnection, walkMinutes: Int, now: Date) -> CardState? {
        guard connection.isConsistent, let first = connection.firstDeparture else { return nil }
        let leaveAt = leaveTime(for: connection, walkMinutes: walkMinutes)
        if now >= first { return .gone(lastTrain: first) }
        if now >= leaveAt { return .leaveNow(lastTrain: first, leaveAt: leaveAt) }
        let minutes = Int((leaveAt.timeIntervalSince(now) / 60).rounded(.down))
        return .upcoming(lastTrain: first, leaveAt: leaveAt, minutesLeft: minutes)
    }

    /// Show the card now? From 21:00 until 03:00, for a consistent connection.
    static func showsCard(now: Date, calendar: Calendar) -> Bool {
        isEvening(now, fromHour: cardFromHour, calendar: calendar)
    }

    // MARK: Nudges

    enum NudgeKind: String, Codable, Sendable, CaseIterable {
        case headsUp, leaveNow, changed

        /// Higher goes first when the rate limit has to drop one.
        var priority: Int {
            switch self {
            case .leaveNow: 3
            case .changed: 2
            case .headsUp: 1
            }
        }
    }

    struct Nudge: Sendable, Equatable {
        var kind: NudgeKind
        var fireAt: Date
        var leaveAt: Date
        var lastTrain: Date
    }

    /// Nudges for tonight, before rate limiting.
    /// - `previousLeaveAt`: the leave time we last told the rider (or scheduled), if any.
    /// - `isHome`: the rider is already inside the home geofence: nothing to nudge.
    static func nudges(connection: LastTrainConnection, walkMinutes: Int, now: Date,
                       previousLeaveAt: Date?, isHome: Bool) -> [Nudge] {
        guard !isHome, connection.isConsistent, let first = connection.firstDeparture, now < first else { return [] }
        let leaveAt = leaveTime(for: connection, walkMinutes: walkMinutes)
        var out: [Nudge] = []
        if let previousLeaveAt,
           leaveAt <= previousLeaveAt.addingTimeInterval(-TimeInterval(changedThresholdMinutes * 60)),
           now < leaveAt {
            out.append(Nudge(kind: .changed, fireAt: now, leaveAt: leaveAt, lastTrain: first))
        }
        let headsUp = leaveAt.addingTimeInterval(-TimeInterval(headsUpMinutes * 60))
        if headsUp > now {
            out.append(Nudge(kind: .headsUp, fireAt: headsUp, leaveAt: leaveAt, lastTrain: first))
        }
        if now <= leaveAt.addingTimeInterval(TimeInterval(leaveNowGraceMinutes * 60)) {
            out.append(Nudge(kind: .leaveNow, fireAt: max(leaveAt, now), leaveAt: leaveAt, lastTrain: first))
        }
        return out.sorted { $0.fireAt < $1.fireAt }
    }

    /// Per plan and evening: what was scheduled (fire dates in the past count as delivered).
    struct NudgeLog: Codable, Sendable, Equatable {
        var eveningDay: Date
        var fireDates: [Date] = []
        /// The leave time the scheduled nudges were built for.
        var leaveAt: Date?

        func delivered(now: Date) -> [Date] { fireDates.filter { $0 <= now } }

        /// The candidates that fit the limits: at most `maxNudgesPerEvening` including those
        /// already delivered tonight, each at least `minNudgeSpacing` from every other one.
        /// Higher priority wins; the result is in time order.
        func admit(_ candidates: [Nudge], now: Date) -> [Nudge] {
            var taken = delivered(now: now)
            var accepted: [Nudge] = []
            let ordered = candidates.sorted {
                $0.kind.priority != $1.kind.priority ? $0.kind.priority > $1.kind.priority : $0.fireAt < $1.fireAt
            }
            for nudge in ordered {
                guard taken.count < EveningPlanner.maxNudgesPerEvening else { break }
                let clear = taken.allSatisfy { abs($0.timeIntervalSince(nudge.fireAt)) >= EveningPlanner.minNudgeSpacing }
                guard clear else { continue }
                taken.append(nudge.fireAt)
                accepted.append(nudge)
            }
            return accepted.sorted { $0.fireAt < $1.fireAt }
        }

        /// Keeps what was delivered and replaces the pending ones with `admitted`.
        mutating func commit(_ admitted: [Nudge], now: Date) {
            fireDates = delivered(now: now) + admitted.map(\.fireAt)
            leaveAt = admitted.last?.leaveAt ?? leaveAt
        }

        /// The log for tonight: this one if it is tonight's, a fresh one otherwise.
        static func tonight(_ stored: NudgeLog?, eveningDay: Date) -> NudgeLog {
            if let stored, stored.eveningDay == eveningDay { return stored }
            return NudgeLog(eveningDay: eveningDay)
        }
    }

    // MARK: Where the rider is

    struct GeoPoint: Codable, Sendable, Equatable {
        var latitude: Double
        var longitude: Double
    }

    /// Great-circle distance in metres (haversine).
    static func distanceMetres(_ a: GeoPoint, _ b: GeoPoint) -> Double {
        let radius = 6_371_000.0
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let dLat = lat2 - lat1
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * radius * asin(min(1, sqrt(h)))
    }

    /// Inside the home geofence (same radius as `LocationService.homeRadius`).
    static func isAtHome(fix: GeoPoint?, home: GeoPoint?, radiusMetres: Double) -> Bool {
        guard let fix, let home else { return false }
        return distanceMetres(fix, home) <= radiusMetres
    }

    /// Walk to the station from the rider's position when both are known; otherwise `fallback`.
    /// Never less than the fallback's floor of 1 min.
    static func walkMinutes(fix: GeoPoint?, station: GeoPoint?, fallback: Int) -> Int {
        guard let fix, let station else { return max(0, fallback) }
        return NightBefore.walkMinutes(straightLineMetres: distanceMetres(fix, station))
    }
}

/// Thrown when something tries to give an evening plan a wake alarm.
enum EveningPlanError: Error, Sendable, Equatable {
    case noWakeAlarmForEveningPlan
}
