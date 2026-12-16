//
//  DelayAPIClient.swift
//  Shinkansleep — Services
//
//  Async client for the Shinkansleep delay backend (see docs/ARCHITECTURE.md).
//

import Foundation

struct DelayAPIClient: Sendable {
    enum APIError: LocalizedError, Sendable {
        case badStatus(Int)
        case notFound
        case invalidResponse

        var errorDescription: String? {
            switch self {
            case .badStatus(let code): "The delay server answered with status \(code)."
            case .notFound: "That line is unknown to the delay server."
            case .invalidResponse: "The delay server sent something unexpected."
            }
        }
    }

    struct StatusResponse: Sendable {
        var generatedAt: Date
        var lines: [LineStatus]
        /// Rider reports from the last 30 min, for lines that have any (informational only).
        var crowd: [ShinkansenLine: CrowdSnapshot] = [:]
    }

    struct DevicePlan: Encodable, Sendable {
        var planId: UUID
        var line: ShinkansenLine
        var normalWakeAt: Date
    }

    let baseURL: URL
    var session: URLSession = .shared
    var timeout: TimeInterval = 10

    init(baseURL: URL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    // MARK: Endpoints

    /// GET /v1/status
    func fetchStatus() async throws -> StatusResponse {
        let data = try await get(path: "v1/status")
        let wire = try Self.decoder.decode(WireStatusResponse.self, from: data)
        var crowd: [ShinkansenLine: CrowdSnapshot] = [:]
        if let extras = try? Self.decoder.decode(WireCrowdResponse.self, from: data) {
            for item in extras.lines.compactMap(\.value) {
                if let line = ShinkansenLine(rawValue: item.line), let snapshot = item.crowd { crowd[line] = snapshot }
            }
        }
        return StatusResponse(generatedAt: wire.generatedAt, lines: wire.lines.compactMap(\.value), crowd: crowd)
    }

    /// GET /v1/status/:line
    func fetchStatus(for line: ShinkansenLine) async throws -> LineStatus {
        let data = try await get(path: "v1/status/\(line.rawValue)")
        return try Self.decoder.decode(LineStatus.self, from: data)
    }

    /// POST /v1/devices
    func registerDevice(apnsToken: String, plans: [DevicePlan]) async throws {
        struct Body: Encodable { var apnsToken: String; var plans: [DevicePlan] }
        var request = makeRequest(path: "v1/devices")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try Self.encoder.encode(Body(apnsToken: apnsToken, plans: plans))
        let (_, response) = try await session.data(for: request)
        try Self.validate(response)
    }

    /// GET /healthz
    func healthCheck() async -> Bool {
        do {
            let data = try await get(path: "healthz")
            struct Health: Decodable { var ok: Bool }
            return try JSONDecoder().decode(Health.self, from: data).ok
        } catch {
            return false
        }
    }

    // MARK: Plumbing

    func makeRequest(path: String) -> URLRequest {
        var request = URLRequest(url: baseURL.appending(path: path))
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    func get(path: String) async throws -> Data {
        let (data, response) = try await session.data(for: makeRequest(path: path))
        try Self.validate(response)
        return data
    }

    static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        switch http.statusCode {
        case 200..<300: return
        case 404: throw APIError.notFound
        default: throw APIError.badStatus(http.statusCode)
        }
    }

    // MARK: Coding

    /// ISO-8601 with or without fractional seconds.
    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = try? Date(text, strategy: .iso8601) { return date }
            let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            if let date = try? fractional.parse(text) { return date }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Expected ISO-8601 date, got \(text)"
            )
        }
        return decoder
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    /// Response wrapper that skips lines the app doesn't know (e.g. a newer backend).
    private struct WireStatusResponse: Decodable {
        var generatedAt: Date
        var lines: [Lossy<LineStatus>]
    }

    /// The optional `crowd` objects of `/v1/status` (docs/API.md).
    private struct WireCrowdResponse: Decodable {
        struct Item: Decodable {
            var line: String
            var crowd: CrowdSnapshot?
        }
        var lines: [Lossy<Item>]
    }

    struct Lossy<Value: Decodable>: Decodable {
        var value: Value?
        init(from decoder: any Decoder) throws {
            value = try? Value(from: decoder)
        }
    }
}
