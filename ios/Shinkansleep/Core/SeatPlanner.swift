//
//  SeatPlanner.swift
//  Shinkansleep — Core
//
//  Wave 2 (seats), docs/WAVE2.md §6 M: the sleep-seat planner. Mirrors the `GET /v1/seats`
//  answer and picks the car to board, trading the server's seat odds against how close the
//  car stops to the exit at the destination, by the user's preference ("sleep" = seat first,
//  "fast exit" = by the stairs). Also: which ride a plan is about (`query`), when to ask
//  "got a seat?" after it (`reportWindow`), and the one-line headline built from numbers.
//
//  Information only: nothing here can touch an alarm. Only line ids, station names and a
//  departure time go to the server; the preference and the plans stay on the device.
//
//  Pure Foundation: compiles and is tested on Linux.
//

import Foundation

// MARK: - Wire types (GET /v1/seats)

/// One car's odds from the server.
struct SeatCarOdds: Codable, Sendable, Equatable, Hashable {
    var car: Int
    /// P(seat within the first stops after boarding), 0...1.
    var pSeat: Double
    /// The car stops by stairs to an exit at the destination.
    var nearExit: Bool
    /// Short English note from the server ("Change for Hanzomon at Otemachi"), optional.
    var note: String?
}

/// `GET /v1/seats?line=&from=&to=&at=`.
struct SeatsAnswer: Codable, Sendable, Equatable {
    struct Best: Codable, Sendable, Equatable {
        var car: Int
        var pSeat: Double
        var reason: String
    }

    struct ExitCar: Codable, Sendable, Equatable {
        var car: Int
        var exitName: String
    }

    var cars: [SeatCarOdds]
    var best: Best
    var exitCar: ExitCar?
    /// "odpt", "prior", with "+crowd" when rider reports moved the odds.
    var source: String
    /// Effective rider reports behind the answer (optional, additive field).
    var reports: Double?

    /// True when rider reports contributed.
    var usesRiderReports: Bool { source.hasSuffix("+crowd") }
}

/// The one-tap report after a ride (`POST /v1/reports` kinds).
enum SeatReportKind: String, Codable, Sendable, CaseIterable {
    case seat
    case standing
}

// MARK: - Preference

/// What the user wants from the car they board.
enum SeatPreference: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Seat odds first: nap on the way.
    case sleep
    /// Stop by the exit at the destination, even if it means standing.
    case fastExit

    var id: String { rawValue }

    /// How much exit nearness counts against seat odds (0 = seat only, 1 = exit only).
    var exitWeight: Double {
        switch self {
        case .sleep: 0.15
        case .fastExit: 0.6
        }
    }

    /// UserDefaults key for the stored preference.
    static let defaultsKey = "settings.seats.preference"
    static let `default`: SeatPreference = .sleep
}

// MARK: - Choice

/// The car the planner suggests.
struct SeatChoice: Sendable, Equatable {
    enum Why: Sendable, Equatable {
        /// Best seat odds (and nothing better by the exit).
        case bestSeat
        /// Best odds and stops by the exit: no trade-off.
        case bestSeatByExit
        /// Gave up some seat odds to stop by the exit.
        case byExit(seatPointsGivenUp: Int)
    }

    var car: Int
    var pSeat: Double
    var nearExit: Bool
    /// The named exit at the destination, when this is the server's exit car.
    var exitName: String?
    var why: Why

    /// Seat odds as a whole percent, 0...100.
    var percent: Int { SeatPlanner.percent(pSeat) }
}

/// What to ask the server for a plan's ride.
struct SeatQuery: Sendable, Equatable, Hashable {
    var line: ShinkansenLine
    var from: String
    var to: String
    /// Scheduled departure of the first leg.
    var at: Date
}

// MARK: - Planner

enum SeatPlanner {
    /// Lines `/v1/seats` serves: Shinkansen with non-reserved cars and the Tokyo subway.
    static func supports(_ line: ShinkansenLine) -> Bool {
        switch line {
        case .tokaido, .sanyo, .kyushu: true
        default: line.category == .subway
        }
    }

    static func percent(_ p: Double) -> Int {
        guard p.isFinite else { return 0 }
        return Int((min(1, max(0, p)) * 100).rounded())
    }

    /// 0...1 exit closeness for `car`: 1 at the exit car or a car flagged near an exit,
    /// falling off linearly over half the train; 0 when the server knows no exit.
    static func exitCloseness(car: SeatCarOdds, exitCar: SeatsAnswer.ExitCar?, carCount: Int) -> Double {
        if car.nearExit || car.car == exitCar?.car { return 1 }
        guard let exitCar, carCount > 1 else { return 0 }
        let span = max(1, Double(carCount) / 2)
        return max(0, 1 - Double(abs(car.car - exitCar.car)) / span)
    }

    /// The car to board: maximises (1 − w)·pSeat + w·exitCloseness with w from the
    /// preference. Ties go to the higher seat odds, then the exit side, then the lower car.
    /// nil when there are no cars.
    static func choose(cars: [SeatCarOdds], exitCar: SeatsAnswer.ExitCar?, preference: SeatPreference) -> SeatChoice? {
        let valid = cars.filter { $0.pSeat.isFinite && $0.car > 0 }
        guard !valid.isEmpty else { return nil }
        let w = preference.exitWeight
        func closeness(_ c: SeatCarOdds) -> Double { exitCloseness(car: c, exitCar: exitCar, carCount: valid.count) }
        func score(_ c: SeatCarOdds) -> Double { (1 - w) * min(1, max(0, c.pSeat)) + w * closeness(c) }
        let ranked = valid.sorted { a, b in
            let sa = score(a), sb = score(b)
            if abs(sa - sb) > 1e-9 { return sa > sb }
            if a.pSeat != b.pSeat { return a.pSeat > b.pSeat }
            if closeness(a) != closeness(b) { return closeness(a) > closeness(b) }
            return a.car < b.car
        }
        let pick = ranked[0]
        let bestSeat = valid.map(\.pSeat).max() ?? pick.pSeat
        let byExit = closeness(pick) >= 1
        let why: SeatChoice.Why
        if percent(pick.pSeat) >= percent(bestSeat) {
            why = byExit ? .bestSeatByExit : .bestSeat
        } else {
            why = .byExit(seatPointsGivenUp: percent(bestSeat) - percent(pick.pSeat))
        }
        let exitName = pick.car == exitCar?.car ? exitCar?.exitName : nil
        return SeatChoice(car: pick.car, pSeat: pick.pSeat, nearExit: byExit, exitName: exitName, why: why)
    }

    static func choose(_ answer: SeatsAnswer, preference: SeatPreference) -> SeatChoice? {
        choose(cars: answer.cars, exitCar: answer.exitCar, preference: preference)
    }

    // MARK: Words (numbers come from the choice, never from a model)

    /// "Car 3: 60% chance of a seat, stops by the Karasuma exit".
    static func headline(_ choice: SeatChoice, japanese: Bool = false) -> String {
        let base = japanese
            ? "\(choice.car)号車：座れる確率\(choice.percent)%"
            : "Car \(choice.car): \(choice.percent)% chance of a seat"
        guard choice.nearExit else { return base }
        if let exit = choice.exitName, !exit.isEmpty {
            return japanese ? "\(base)、\(exit)の出口のそば" : "\(base), stops by the \(exit) exit"
        }
        return japanese ? "\(base)、出口のそば" : "\(base), stops by the exit"
    }

    /// One short line on the trade-off, or nil when there is none worth saying.
    static func tradeOff(_ choice: SeatChoice, japanese: Bool = false) -> String? {
        switch choice.why {
        case .bestSeat:
            return nil
        case .bestSeatByExit:
            return japanese ? "一番座りやすく、出口にも近い車両です。" : "Best seat odds and closest to the exit."
        case .byExit(let points):
            return japanese
                ? "出口に近い分、座れる確率は\(points)ポイント低め。"
                : "\(points) points lower seat odds, but you're first off."
        }
    }

    // MARK: Plans

    /// Where the first train of `plan` ends: the first change, else the destination.
    static func firstLegDestination(of plan: TrainPlan) -> String? {
        let raw = plan.transfers.first?.fromStation ?? plan.arrivalStation
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// Station text for the server: the catalog id when it resolves ("monzen-nakacho"),
    /// else the typed name without the "· kanji" part.
    static func stationParameter(_ name: String) -> String {
        if let station = StationCatalog.match(name: name) { return station.id }
        let head = name.split(separator: "·").first.map(String.init) ?? name
        return head.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The ride to ask about for `plan`: its next occurrence after `now` (first leg only).
    /// nil for disabled plans, unsupported lines or a missing destination.
    static func query(for plan: TrainPlan, after now: Date, calendar: Calendar) -> SeatQuery? {
        guard supports(plan.line), let to = firstLegDestination(of: plan),
              let wake = WakePlanner.nextOccurrence(of: plan, after: now, calendar: calendar) else { return nil }
        let from = plan.departureStation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !from.isEmpty else { return nil }
        let departure = WakePlanner.departureDate(for: plan, wakeDate: wake, calendar: calendar)
        return SeatQuery(line: plan.line, from: stationParameter(from), to: stationParameter(to), at: departure)
    }

    /// Minutes on the first train when the plan doesn't say (a typical commute leg).
    static let defaultRideMinutes = 20
    /// How long after arriving the "got a seat?" question stays up.
    static let reportWindowLength: TimeInterval = 3 * 60 * 60

    /// When to ask "got a seat or standing?" for the most recent ride of `plan` around `now`:
    /// from the first leg's arrival (departure + ride minutes) for 3 hours. nil when `now`
    /// is outside every such window, the plan is disabled or the line is unsupported.
    /// `departure` of the returned ride identifies it (one question per ride).
    static func reportWindow(for plan: TrainPlan, now: Date, calendar: Calendar) -> (ride: SeatQuery, window: DateInterval)? {
        guard supports(plan.line), let to = firstLegDestination(of: plan) else { return nil }
        let ride = TimeInterval(max(1, plan.firstLegRideMinutes ?? defaultRideMinutes) * 60)
        // The ride that could have ended in the last 3 h started at most this long ago.
        let lookback = reportWindowLength + ride + 24 * 60 * 60
        guard let wake = WakePlanner.nextOccurrence(of: plan, after: now.addingTimeInterval(-lookback), calendar: calendar) else { return nil }
        var candidate: Date? = wake
        // Walk forward through occurrences until one starts after now (at most a few steps).
        for _ in 0..<4 {
            guard let w = candidate else { break }
            let departure = WakePlanner.departureDate(for: plan, wakeDate: w, calendar: calendar)
            let window = DateInterval(start: departure.addingTimeInterval(ride), duration: reportWindowLength)
            if window.contains(now) {
                let from = plan.departureStation.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !from.isEmpty else { return nil }
                return (SeatQuery(line: plan.line, from: stationParameter(from), to: stationParameter(to), at: departure), window)
            }
            if departure > now { break }
            candidate = WakePlanner.nextOccurrence(of: plan, after: w, calendar: calendar)
        }
        return nil
    }

    /// Stable id of one ride, so each ride is asked about once.
    static func rideKey(planID: UUID, departure: Date) -> String {
        "\(planID.uuidString)|\(Int(departure.timeIntervalSince1970 / 60))"
    }
}
