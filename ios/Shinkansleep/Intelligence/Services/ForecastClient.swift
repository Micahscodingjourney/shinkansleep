//
//  ForecastClient.swift
//  Shinkansleep — Intelligence
//
//  Fetches the delay forecast (`GET /v1/forecast`, docs/AI.md 3.6) for Ask and the briefing.
//  Short timeout; any error (including a backend without the endpoint yet) → nil, and the
//  features answer without a forecast.
//

import Foundation

struct ForecastClient: Sendable {
    let baseURL: URL
    var timeout: TimeInterval = 2

    func prediction(line: ShinkansenLine, departure: Date, japanese: Bool) async -> DelayPrediction? {
        guard var components = URLComponents(url: baseURL.appendingPathComponent("v1/forecast"),
                                             resolvingAgainstBaseURL: false) else { return nil }
        let iso = ISO8601DateFormatter()
        components.queryItems = [URLQueryItem(name: "line", value: line.rawValue),
                                 URLQueryItem(name: "departure", value: iso.string(from: departure))]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return try JSONDecoder().decode(DelayForecastWire.self, from: data).prediction(japanese: japanese)
        } catch {
            return nil
        }
    }
}
