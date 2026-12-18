//
//  SeatAPI.swift
//  Shinkansleep — Features/Seats
//
//  Wave 2 (seats): `GET /v1/seats?line=&from=&to=&at=` and the "seat" / "standing" kinds of
//  `POST /v1/reports` (docs/API.md). Callers treat every error as "no seat card".
//

import Foundation

extension DelayAPIClient {
    /// GET /v1/seats for one ride. Throws `.notFound` for unsupported lines, unknown stations
    /// or lines without data yet.
    func seats(_ query: SeatQuery) async throws -> SeatsAnswer {
        guard var components = URLComponents(url: baseURL.appending(path: "v1/seats"),
                                             resolvingAgainstBaseURL: false) else { throw APIError.invalidResponse }
        components.queryItems = [URLQueryItem(name: "line", value: query.line.rawValue),
                                 URLQueryItem(name: "from", value: query.from),
                                 URLQueryItem(name: "to", value: query.to),
                                 URLQueryItem(name: "at", value: query.at.formatted(.iso8601))]
        guard let url = components.url else { throw APIError.invalidResponse }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        try Self.validate(response)
        return try JSONDecoder().decode(SeatsAnswer.self, from: data)
    }

    /// POST /v1/reports with kind "seat" or "standing" for a finished ride.
    func seatReport(ride: SeatQuery, kind: SeatReportKind, car: Int?, deviceID: String) async throws {
        struct Body: Encodable {
            var line: String
            var kind: String
            var station: String
            var to: String
            var car: Int?
            var at: String
            var deviceId: String
        }
        var request = makeRequest(path: "v1/reports")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Body(
            line: ride.line.rawValue, kind: kind.rawValue,
            station: String(ride.from.prefix(60)), to: String(ride.to.prefix(60)),
            car: car.flatMap { (1...20).contains($0) ? $0 : nil },
            at: ride.at.formatted(.iso8601), deviceId: deviceID))
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ReportError.failed }
        switch http.statusCode {
        case 200..<300:
            return
        case 409, 429:
            let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 1800
            throw ReportError.tooSoon(retryAfter: retry)
        default:
            throw ReportError.failed
        }
    }
}
