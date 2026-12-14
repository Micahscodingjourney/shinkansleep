//
//  WeatherService.swift
//  Shinkansleep — Services
//
//  Keeps Tokyo's current weather for the Home background. Fetches at most every 20 min,
//  keeps the last reading across launches, and simply shows the plain scene when it has
//  no fresh reading. Weather is decoration only: it never touches alarms.
//

import Foundation
import Observation

@MainActor
@Observable
final class WeatherService {
    private(set) var reading: TokyoWeatherReading?
    private(set) var isFetching = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private static let cacheKey = "weather.tokyo.lastReading"
    static let minimumInterval: TimeInterval = 20 * 60

    init(defaults: UserDefaults = .standard, session: URLSession = .shared) {
        self.defaults = defaults
        self.session = session
        if let data = defaults.data(forKey: Self.cacheKey) {
            reading = try? JSONDecoder().decode(TokyoWeatherReading.self, from: data)
        }
    }

    /// The live effect, or nil when there is no fresh reading.
    func liveEffect(at now: Date = .now) -> WeatherEffect? {
        guard let reading, reading.isFresh(at: now) else { return nil }
        return reading.effect
    }

    /// Fetch unless the last reading is younger than `minimumInterval` (or `force`).
    func refresh(force: Bool = false) async {
        let now = Date.now
        if isFetching { return }
        if !force, let reading, now.timeIntervalSince(reading.fetchedAt) < Self.minimumInterval { return }
        isFetching = true
        defer { isFetching = false }

        var request = URLRequest(url: OpenMeteo.currentWeatherURL)
        request.timeoutInterval = 15
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return }
            let fresh = try OpenMeteo.decode(data, fetchedAt: .now)
            reading = fresh
            if let encoded = try? JSONEncoder().encode(fresh) {
                defaults.set(encoded, forKey: Self.cacheKey)
            }
        } catch {
            // Offline or a bad response: keep the old reading until it goes stale.
        }
    }
}
