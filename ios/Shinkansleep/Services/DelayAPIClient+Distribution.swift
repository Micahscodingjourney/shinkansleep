//
//  DelayAPIClient+Distribution.swift
//  Shinkansleep — Services
//
//  Wave 1 (docs/WAVE1.md §3-4): GET /v1/delay-distribution?line=&at=. Callers fall back to
//  `DelayDistribution.fallback(line:)` on any error (404 `unsupported_line` included):
//  the odds only inform and never move an alarm.
//

import Foundation

extension DelayAPIClient {
    /// GET /v1/delay-distribution?line=<id>&at=<ISO-8601>: the delay distribution for trains
    /// on `line` around `at`. Throws on a transport error, a non-2xx answer (`.notFound` for
    /// 404) or a body that doesn't fit the contract (other line, other bins).
    func delayDistribution(line: ShinkansenLine, at: Date) async throws -> DelayDistribution {
        guard var components = URLComponents(url: baseURL.appending(path: "v1/delay-distribution"),
                                             resolvingAgainstBaseURL: false) else { throw APIError.invalidResponse }
        components.queryItems = [URLQueryItem(name: "line", value: line.rawValue),
                                 URLQueryItem(name: "at", value: at.formatted(.iso8601))]
        guard let url = components.url else { throw APIError.invalidResponse }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        try Self.validate(response)
        guard let distribution = DelayDistributionWire.parse(data, expecting: line) else {
            throw APIError.invalidResponse
        }
        return distribution
    }
}
