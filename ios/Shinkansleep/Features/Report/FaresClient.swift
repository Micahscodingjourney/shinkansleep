//
//  FaresClient.swift
//  Shinkansleep — Features/Report
//
//  Wave 3 (report): `GET /v1/fares?from=&to=` (docs/API.md). Only two station slugs go to the
//  server; the ride count and the journal stay on the phone. Fails soft: any error or 404 is nil
//  and the 定期 section explains that no fares were found.
//

import Foundation

struct FaresClient: Sendable {
    let baseURL: URL
    var session: URLSession = .shared
    var timeout: TimeInterval = 15

    func fetch(from: String, to: String) async -> FareTable? {
        guard var components = URLComponents(url: baseURL.appending(path: "v1/fares"),
                                             resolvingAgainstBaseURL: false) else { return nil }
        components.queryItems = [URLQueryItem(name: "from", value: from), URLQueryItem(name: "to", value: to)]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            let table = try FareTable.decode(data)
            return table.options.isEmpty ? nil : table
        } catch {
            return nil
        }
    }
}
