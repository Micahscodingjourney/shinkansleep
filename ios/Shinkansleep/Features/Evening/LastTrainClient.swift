//
//  LastTrainClient.swift
//  Shinkansleep — Features/Evening
//
//  Wave 2 (evening): `GET /v1/last-train?from=&to=&at=` (docs/API.md). Only station slugs and
//  a time go to the server. Fails soft: any error, 404 (`no_timetable`, `no_connection`) or an
//  inconsistent chain is nil, and the evening card just stays hidden.
//

import Foundation

struct LastTrainClient: Sendable {
    let baseURL: URL
    var session: URLSession = .shared
    var timeout: TimeInterval = 12

    /// What the server said.
    enum Outcome: Sendable, Equatable {
        case connection(LastTrainConnection)
        /// 404 `no_connection`: the last train has left (or a suspension leaves no way home).
        case noConnection
        /// 404 `no_timetable`, a network problem or anything unexpected.
        case unavailable
    }

    func fetch(from: String, to: String, at: Date) async -> Outcome {
        guard var components = URLComponents(url: baseURL.appending(path: "v1/last-train"),
                                             resolvingAgainstBaseURL: false) else { return .unavailable }
        components.queryItems = [
            URLQueryItem(name: "from", value: from),
            URLQueryItem(name: "to", value: to),
            URLQueryItem(name: "at", value: at.formatted(.iso8601)),
        ]
        guard let url = components.url else { return .unavailable }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .unavailable }
            if http.statusCode == 404 {
                struct Failure: Decodable { var error: String }
                let failure = try? JSONDecoder().decode(Failure.self, from: data)
                return failure?.error == "no_connection" ? .noConnection : .unavailable
            }
            guard (200..<300).contains(http.statusCode) else { return .unavailable }
            let connection = try LastTrain.decode(data)
            return connection.isConsistent ? .connection(connection) : .unavailable
        } catch {
            return .unavailable
        }
    }
}
