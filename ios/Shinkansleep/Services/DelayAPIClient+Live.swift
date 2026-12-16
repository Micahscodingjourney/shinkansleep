//
//  DelayAPIClient+Live.swift
//  Shinkansleep — Services
//
//  The optional live endpoints (docs/API.md): forecast, disruption analysis, crowd belief and
//  rider reports. Callers treat every error as "no extra information": none of these can
//  change an alarm, and the app works the same without them.
//

import Foundation

extension DelayAPIClient {
    enum ReportError: Error, Equatable, Sendable {
        /// 409 duplicate / 429 rate limited: try again after this many seconds.
        case tooSoon(retryAfter: TimeInterval)
        case failed
    }

    /// GET /v1/forecast?line=&departure=
    func forecast(line: ShinkansenLine, departure: Date) async throws -> DelayForecastWire {
        guard var components = URLComponents(url: baseURL.appending(path: "v1/forecast"),
                                             resolvingAgainstBaseURL: false) else { throw APIError.invalidResponse }
        components.queryItems = [URLQueryItem(name: "line", value: line.rawValue),
                                 URLQueryItem(name: "departure", value: departure.formatted(.iso8601))]
        guard let url = components.url else { throw APIError.invalidResponse }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        try Self.validate(response)
        return try JSONDecoder().decode(DelayForecastWire.self, from: data)
    }

    /// GET /v1/disruptions/:line — nil when the line is running normally (204).
    func disruption(line: ShinkansenLine) async throws -> DisruptionAnalysisWire? {
        let (data, response) = try await session.data(for: makeRequest(path: "v1/disruptions/\(line.rawValue)"))
        try Self.validate(response)
        if (response as? HTTPURLResponse)?.statusCode == 204 || data.isEmpty { return nil }
        return try JSONDecoder().decode(DisruptionAnalysisWire.self, from: data)
    }

    /// GET /v1/crowd/:line
    func crowd(line: ShinkansenLine) async throws -> CrowdBelief {
        let data = try await get(path: "v1/crowd/\(line.rawValue)")
        return try JSONDecoder().decode(CrowdBelief.self, from: data)
    }

    /// POST /v1/reports with the anonymous per-install id.
    func report(line: ShinkansenLine, kind: CrowdReportKind, station: String?, deviceID: String) async throws {
        struct Body: Encodable {
            var line: String
            var kind: String
            var station: String?
            var deviceId: String
        }
        var request = makeRequest(path: "v1/reports")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let trimmed = station.flatMap { BuddyLine.clean($0, max: 60) }
        request.httpBody = try JSONEncoder().encode(Body(line: line.rawValue, kind: kind.rawValue,
                                                         station: trimmed, deviceId: deviceID))
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ReportError.failed }
        switch http.statusCode {
        case 200..<300:
            return
        case 409, 429:
            let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 600
            throw ReportError.tooSoon(retryAfter: retry)
        default:
            throw ReportError.failed
        }
    }
}
