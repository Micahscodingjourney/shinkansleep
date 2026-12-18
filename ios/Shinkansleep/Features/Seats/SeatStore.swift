//
//  SeatStore.swift
//  Shinkansleep — Features/Seats
//
//  Wave 2 (seats), docs/WAVE2.md §6: fetches `GET /v1/seats` for the plans on Home (cached
//  30 min, failures back off 10 min), keeps the user's sleep / fast-exit preference, and
//  sends the one-tap "got a seat / standing" report after a ride (`POST /v1/reports`).
//
//  Information only: nothing here can touch an alarm. The server sees the line, two station
//  names, a departure time, the car and the anonymous per-install reporter id; the plans and
//  the preference stay on the device.
//

import Foundation
import Observation

@MainActor
@Observable
final class SeatStore {
    static let shared = SeatStore()

    struct Entry: Equatable {
        var answer: SeatsAnswer
        var fetchedAt: Date
    }

    enum ReportOutcome: Equatable {
        case sent(SeatReportKind)
        case tooSoon(minutes: Int)
        case failed
    }

    static let freshFor: TimeInterval = 30 * 60
    static let retryAfterFailure: TimeInterval = 10 * 60
    static let maxEntries = 24

    private(set) var entries: [SeatQuery: Entry] = [:]
    /// Rides already answered or dismissed (ride key → when), so each ride is asked about once.
    private(set) var answeredRides: [String: Date]

    var preference: SeatPreference {
        didSet { defaults.set(preference.rawValue, forKey: SeatPreference.defaultsKey) }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var inflight: Set<SeatQuery> = []
    @ObservationIgnored private var failedAt: [SeatQuery: Date] = [:]

    private static let answeredKey = "seats.answeredRides"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        preference = defaults.string(forKey: SeatPreference.defaultsKey).flatMap(SeatPreference.init(rawValue:)) ?? .default
        let stored = defaults.dictionary(forKey: Self.answeredKey) as? [String: Double] ?? [:]
        answeredRides = stored.mapValues { Date(timeIntervalSince1970: $0) }
    }

    // MARK: Reading

    func answer(for query: SeatQuery) -> SeatsAnswer? {
        entries[query]?.answer
    }

    /// The chosen car for `plan`'s next ride, from the cache (nil until loaded).
    func choice(for plan: TrainPlan, now: Date = Date(), calendar: Calendar = .current) -> (query: SeatQuery, answer: SeatsAnswer, choice: SeatChoice)? {
        guard let query = SeatPlanner.query(for: plan, after: now, calendar: calendar),
              let answer = answer(for: query),
              let choice = SeatPlanner.choose(answer, preference: preference) else { return nil }
        return (query, answer, choice)
    }

    // MARK: Fetching

    /// Loads the odds for `plan`'s next ride unless they are cached, in flight or recently failed.
    func load(plan: TrainPlan, now: Date = Date(), calendar: Calendar = .current) async {
        guard let query = SeatPlanner.query(for: plan, after: now, calendar: calendar) else { return }
        await load(query, now: now)
    }

    func load(_ query: SeatQuery, now: Date = Date()) async {
        guard !ScreenshotMode.isActive else { return }
        if let entry = entries[query], now.timeIntervalSince(entry.fetchedAt) < Self.freshFor { return }
        if let failed = failedAt[query], now.timeIntervalSince(failed) < Self.retryAfterFailure { return }
        guard !inflight.contains(query) else { return }
        inflight.insert(query)
        defer { inflight.remove(query) }
        do {
            let answer = try await client.seats(query)
            entries[query] = Entry(answer: answer, fetchedAt: Date())
            failedAt[query] = nil
            prune()
        } catch {
            // 404 (unsupported line, unknown station, no data yet) or offline: no card.
            failedAt[query] = Date()
        }
    }

    private func prune() {
        guard entries.count > Self.maxEntries else { return }
        let oldest = entries.sorted { $0.value.fetchedAt < $1.value.fetchedAt }.prefix(entries.count - Self.maxEntries)
        for (key, _) in oldest { entries[key] = nil }
    }

    private var client: DelayAPIClient {
        DelayAPIClient(baseURL: AppServices.shared.settings.backendURL)
    }

    // MARK: After the ride

    /// The ride of `plan` to ask about now, unless it was already answered or dismissed.
    func pendingRide(for plan: TrainPlan, now: Date = Date(), calendar: Calendar = .current) -> SeatQuery? {
        guard let found = SeatPlanner.reportWindow(for: plan, now: now, calendar: calendar) else { return nil }
        let ride = found.ride
        let key = SeatPlanner.rideKey(planID: plan.id, departure: ride.at)
        return answeredRides[key] == nil ? ride : nil
    }

    /// The car we suggested for this ride, when we had odds for it.
    func suggestedCar(for ride: SeatQuery) -> Int? {
        guard let answer = answer(for: ride) else { return nil }
        return SeatPlanner.choose(answer, preference: preference)?.car
    }

    func dismiss(planID: UUID, ride: SeatQuery, now: Date = Date()) {
        markAnswered(SeatPlanner.rideKey(planID: planID, departure: ride.at), now: now)
    }

    /// Sends "got a seat" / "standing" for the ride. The ride is marked answered either way,
    /// so the question never nags twice.
    func report(_ kind: SeatReportKind, planID: UUID, ride: SeatQuery, car: Int?, deviceID: String) async -> ReportOutcome {
        markAnswered(SeatPlanner.rideKey(planID: planID, departure: ride.at), now: Date())
        do {
            try await client.seatReport(ride: ride, kind: kind, car: car, deviceID: deviceID)
            // The next fetch should include this report.
            entries = entries.filter { $0.key.line != ride.line }
            return .sent(kind)
        } catch DelayAPIClient.ReportError.tooSoon(let retry) {
            return .tooSoon(minutes: max(1, Int((retry / 60).rounded(.up))))
        } catch {
            return .failed
        }
    }

    private func markAnswered(_ key: String, now: Date) {
        answeredRides[key] = now
        // Keep a week: older rides can never be asked about again anyway.
        answeredRides = answeredRides.filter { now.timeIntervalSince($0.value) < 7 * 24 * 60 * 60 }
        defaults.set(answeredRides.mapValues(\.timeIntervalSince1970), forKey: Self.answeredKey)
    }
}
