//
//  RiskClient.swift
//  Shinkansleep — Services
//
//  Wave 2 (risk), docs/WAVE2.md §4 K: fetches `GET /v1/risk/:line?at=` for each enabled plan
//  in its night before (`RiskAdvisor.fetchTargets`), caches the answers (`RiskCache`, refetch
//  after 20 min, serve for 3 h) and exposes them to `RiskCardView`. Fails soft: any error, 404
//  or body outside the contract leaves the card hidden. Only line ids and a time go to the
//  server; plans stay on the device. Information only: nothing here can move an alarm.
//

import Foundation
import Observation

@MainActor
@Observable
final class RiskClient {
    static let shared = RiskClient()

    private(set) var cache = RiskCache()
    /// When the last fetch pass finished, nil if never.
    private(set) var lastFetchedAt: Date?

    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private var isFetching = false

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// The freshest risk whose window covers the plan's departure, or nil.
    func risk(for context: RiskPlanContext, now: Date = Date()) -> SuspensionRisk? {
        cache.risk(for: context.line, covering: context.departure, now: now)
    }

    /// Fetches what the night-before plans need and isn't cached. Errors are swallowed.
    func refresh(contexts: [RiskPlanContext], baseURL: URL, now: Date = Date()) async {
        guard !isFetching else { return }
        cache.prune(now: now)
        let wanted = RiskAdvisor.fetchTargets(contexts, now: now)
            .filter { cache.needsFetch(line: $0.line, at: $0.at, now: now) }
        guard !wanted.isEmpty else { return }
        isFetching = true
        defer { isFetching = false }

        let client = DelayAPIClient(baseURL: baseURL, session: session)
        let results = await withTaskGroup(of: (ShinkansenLine, Date, SuspensionRisk?).self) { group in
            for item in wanted {
                group.addTask {
                    let risk = try? await client.suspensionRisk(line: item.line, at: item.at)
                    return (item.line, item.at, risk)
                }
            }
            var collected: [(ShinkansenLine, Date, SuspensionRisk?)] = []
            for await result in group { collected.append(result) }
            return collected
        }
        let fetchedAt = Date()
        for (line, at, risk) in results {
            guard let risk else { continue }
            cache.store(risk, line: line, at: at, fetchedAt: fetchedAt)
        }
        lastFetchedAt = fetchedAt
    }
}

extension DelayAPIClient {
    /// GET /v1/risk/<line>?at=<ISO-8601>: P(suspended or 30+ min late in the 12 h from `at`).
    /// Throws on a transport error, a non-2xx answer or a body outside the contract.
    func suspensionRisk(line: ShinkansenLine, at: Date) async throws -> SuspensionRisk {
        guard var components = URLComponents(url: baseURL.appending(path: "v1/risk/\(line.rawValue)"),
                                             resolvingAgainstBaseURL: false) else { throw APIError.invalidResponse }
        components.queryItems = [URLQueryItem(name: "at", value: at.formatted(.iso8601))]
        guard let url = components.url else { throw APIError.invalidResponse }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        try Self.validate(response)
        guard let risk = SuspensionRiskWire.parse(data, expecting: line) else { throw APIError.invalidResponse }
        return risk
    }
}
