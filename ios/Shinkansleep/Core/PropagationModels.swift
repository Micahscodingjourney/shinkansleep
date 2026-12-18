//
//  PropagationModels.swift
//  Shinkansleep — Core
//
//  Wave 3 (graph), docs/WAVE3.md §2 O: delay propagation across the Tokyo network.
//  `GET /v1/propagation?line=` answers "how likely is this line to show a 10+ min delay in
//  15 / 30 / 60 min, given the whole network right now", from a small graph neural network
//  when it passed the server's backtest, else from a transparent diffusion baseline, plus the
//  delayed lines upstream and the station where their delay would arrive.
//
//  `PropagationAdvisor` is the pure "should we tell the user" rule: p ≥ 0.5 at 30 min while the
//  user's line is still running normally (fresh official status), on a fresh forecast.
//
//  Safety (docs/AI.md §1): information only. Nothing here schedules or moves an alarm; the
//  alarm keeps following the official status through `WakePlanner.decide`.
//

import Foundation

// MARK: - Wire model

/// Where the probabilities came from.
enum PropagationSource: String, Codable, Sendable, Equatable {
    /// The spatio-temporal graph neural network (served only after it beat the baseline).
    case gnn
    /// Delay "mass" spreading along through-running and transfer links, with decay.
    case diffusion
}

/// A delayed (or suspended) line whose delay can reach the asked line.
struct PropagationUpstream: Sendable, Equatable, Hashable {
    var line: ShinkansenLine
    /// Minutes late on that line; nil when suspended or the source gives no number.
    var delayMinutes: Int?
    /// Station id (StationCatalog) on the asked line where the delay arrives.
    var via: String
}

struct PropagationForecast: Sendable, Equatable {
    struct Horizon: Sendable, Equatable {
        /// 15, 30 or 60.
        var minutes: Int
        /// 0...1
        var p: Double
    }

    var line: ShinkansenLine
    var generatedAt: Date
    var source: PropagationSource
    /// Ascending by minutes.
    var horizons: [Horizon]
    /// Strongest first.
    var upstream: [PropagationUpstream]
    var modelVersion: String

    /// P(10+ min delay) at `minutes`, nil when the answer has no such horizon.
    func p(at minutes: Int) -> Double? {
        horizons.first { $0.minutes == minutes }?.p
    }
}

/// The JSON body of `GET /v1/propagation?line=` (docs/API.md). Decoded leniently, then validated.
struct PropagationWire: Decodable, Sendable, Equatable {
    struct Horizon: Decodable, Sendable, Equatable {
        var min: Int
        var p: Double
    }

    struct Upstream: Decodable, Sendable, Equatable {
        var line: String
        var delayMin: Int?
        var via: String
    }

    var line: String
    var generatedAt: String
    var source: String
    var horizons: [Horizon]
    var upstream: [Upstream]?
    var modelVersion: String

    /// The forecast, or nil when the body doesn't fit the contract (other line, bad date, unknown
    /// source, a p outside 0...1, no horizons). Upstream lines this app doesn't know are skipped.
    func forecast(expecting expected: ShinkansenLine) -> PropagationForecast? {
        guard ShinkansenLine(rawValue: line) == expected,
              let generatedAt = PropagationDates.parse(generatedAt),
              let source = PropagationSource(rawValue: source),
              !horizons.isEmpty,
              horizons.allSatisfy({ $0.p.isFinite && (0...1).contains($0.p) && $0.min > 0 })
        else { return nil }
        let ups: [PropagationUpstream] = (upstream ?? []).compactMap { item in
            guard let upLine = ShinkansenLine(rawValue: item.line), upLine != expected, !item.via.isEmpty else { return nil }
            return PropagationUpstream(line: upLine, delayMinutes: item.delayMin.map { max(0, $0) }, via: item.via)
        }
        return PropagationForecast(
            line: expected,
            generatedAt: generatedAt,
            source: source,
            horizons: horizons.map { PropagationForecast.Horizon(minutes: $0.min, p: $0.p) }.sorted { $0.minutes < $1.minutes },
            upstream: ups,
            modelVersion: modelVersion
        )
    }

    /// Decodes and validates a response body; nil on any problem (the banner then stays hidden).
    static func parse(_ data: Data, expecting line: ShinkansenLine) -> PropagationForecast? {
        guard let wire = try? JSONDecoder().decode(PropagationWire.self, from: data) else { return nil }
        return wire.forecast(expecting: line)
    }
}

/// ISO-8601 with or without fractional seconds (the backend writes `2026-12-18T07:05:00.000Z`).
enum PropagationDates {
    static func parse(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }
}

// MARK: - The "should we tell the user" rule

/// What the banner says, as facts; the words are built in the UI from these.
struct PropagationAlert: Sendable, Equatable, Identifiable {
    /// The user's line (still normal now).
    var line: ShinkansenLine
    /// P(10+ min delay) in 30 min.
    var p30: Double
    /// "in about N min": the first horizon whose p reaches the threshold (15 or 30).
    var minutes: Int
    /// The strongest delayed line upstream, if the server named one.
    var upstream: PropagationUpstream?
    var source: PropagationSource

    var id: ShinkansenLine { line }

    var percent: Int { Int((min(1, max(0, p30)) * 100).rounded()) }
}

enum PropagationAdvisor {
    /// Tell the user when P(10+ min delay in 30 min) is at least this.
    static let threshold = 0.5
    /// The horizon the rule reads (docs/WAVE3.md §2).
    static let ruleHorizon = 30
    /// A forecast or status older than this is stale (docs/ARCHITECTURE.md: 10 min).
    static let freshFor: TimeInterval = 10 * 60

    /// True when `date` is recent at `now` (allowing a little clock skew into the future).
    static func isFresh(_ date: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(date)
        return age <= freshFor && age >= -5 * 60
    }

    /// The rule: a fresh forecast with p ≥ 0.5 at 30 min, and the line currently running normally
    /// by a fresh official status. Unknown, stale, notice, delayed or suspended → don't tell
    /// (the official status already says it, or we can't be sure the line is fine now).
    static func shouldTell(_ forecast: PropagationForecast, status: LineStatus?, now: Date) -> Bool {
        guard let status, status.line == forecast.line, status.kind == .normal,
              isFresh(status.fetchedAt, now: now), isFresh(forecast.generatedAt, now: now),
              let p30 = forecast.p(at: ruleHorizon), p30.isFinite
        else { return false }
        return p30 >= threshold
    }

    /// The alert for one line, or nil when the rule says no.
    static func alert(_ forecast: PropagationForecast, status: LineStatus?, now: Date) -> PropagationAlert? {
        guard shouldTell(forecast, status: status, now: now), let p30 = forecast.p(at: ruleHorizon) else { return nil }
        let first = forecast.horizons.first { $0.minutes <= ruleHorizon && $0.p >= threshold }?.minutes ?? ruleHorizon
        return PropagationAlert(line: forecast.line, p30: p30, minutes: first,
                                upstream: forecast.upstream.first, source: forecast.source)
    }

    /// Alerts for the user's lines, most likely first (ties: the lines' order in `lines`).
    static func alerts(lines: [ShinkansenLine], forecasts: [ShinkansenLine: PropagationForecast],
                       statuses: [ShinkansenLine: LineStatus], now: Date) -> [PropagationAlert] {
        var seen = Set<ShinkansenLine>()
        let ordered = lines.filter { seen.insert($0).inserted }
        var found: [(index: Int, alert: PropagationAlert)] = []
        for (index, line) in ordered.enumerated() {
            guard let forecast = forecasts[line], let item = alert(forecast, status: statuses[line], now: now) else { continue }
            found.append((index, item))
        }
        return found.sorted { $0.alert.p30 != $1.alert.p30 ? $0.alert.p30 > $1.alert.p30 : $0.index < $1.index }.map(\.alert)
    }
}

// MARK: - Cache

/// Fetched forecasts per line. Pure value type; the banner's client owns one.
struct PropagationCache: Sendable, Equatable {
    /// Don't refetch a line younger than this (the server caches 60 s).
    static let refreshAfter: TimeInterval = 2 * 60

    private(set) var forecasts: [ShinkansenLine: PropagationForecast] = [:]
    private(set) var fetchedAt: [ShinkansenLine: Date] = [:]

    func needsFetch(_ line: ShinkansenLine, now: Date) -> Bool {
        guard let at = fetchedAt[line] else { return true }
        return now.timeIntervalSince(at) >= Self.refreshAfter || now < at
    }

    mutating func store(_ forecast: PropagationForecast, fetchedAt date: Date) {
        forecasts[forecast.line] = forecast
        fetchedAt[forecast.line] = date
    }

    /// A failed fetch drops the old answer: the banner hides rather than show something stale.
    mutating func markFailed(_ line: ShinkansenLine, at date: Date) {
        forecasts[line] = nil
        fetchedAt[line] = date
    }

    /// Forget lines the user no longer rides.
    mutating func keep(only lines: Set<ShinkansenLine>) {
        forecasts = forecasts.filter { lines.contains($0.key) }
        fetchedAt = fetchedAt.filter { lines.contains($0.key) }
    }
}
