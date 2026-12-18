//
//  LastTrain.swift
//  Shinkansleep — Core
//
//  Wave 2 (evening, docs/WAVE2.md §7): the app's mirror of `GET /v1/last-train` (docs/API.md):
//  tonight's real last connection between two stations, as a chain of legs, with the time to
//  be at the station (`leaveBy`) and the live situation (a delayed earlier leg can lose the
//  connection, which moves the chain to an earlier train).
//
//  Pure Foundation: compiles and is tested on Linux.
//

import Foundation

/// Tonight's last connection from one station to another.
struct LastTrainConnection: Codable, Sendable, Equatable {
    /// One train of the chain.
    struct Leg: Codable, Sendable, Equatable {
        /// Line id (`ShinkansenLine` raw value when the app knows it).
        var line: String
        /// Station slugs (`StationCatalog` ids).
        var from: String
        var to: String
        /// Scheduled times.
        var departs: Date
        var arrives: Date
        var trainNumber: String?
        /// Live delay the server assumed for this leg's arrival (minutes).
        var delayMin: Int = 0

        /// The line as the app knows it, if it does.
        var railLine: ShinkansenLine? { ShinkansenLine(rawValue: line) }
    }

    /// What live data changed.
    struct Live: Codable, Sendable, Equatable {
        var delayed: Bool
        /// Delays cost the timetable's last connection; the chain starts on an earlier train.
        var lostConnection: Bool = false
        /// The timetable's `leaveBy` when the live one is earlier.
        var scheduledLeaveBy: Date?
        /// A sentence from the server (English).
        var note: String?
    }

    var from: String
    var to: String
    var serviceDate: String?
    var legs: [Leg]
    /// Latest time to walk in at the first station (first departure minus the walk to the platform).
    var leaveBy: Date
    var source: String
    var live: Live
    var generatedAt: Date?
}

extension LastTrainConnection.Leg {
    enum CodingKeys: String, CodingKey { case line, from, to, departs, arrives, trainNumber, delayMin }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        line = try c.decode(String.self, forKey: .line)
        from = try c.decode(String.self, forKey: .from)
        to = try c.decode(String.self, forKey: .to)
        departs = try c.decode(Date.self, forKey: .departs)
        arrives = try c.decode(Date.self, forKey: .arrives)
        trainNumber = try c.decodeIfPresent(String.self, forKey: .trainNumber)
        delayMin = max(0, try c.decodeIfPresent(Int.self, forKey: .delayMin) ?? 0)
    }
}

extension LastTrainConnection.Live {
    enum CodingKeys: String, CodingKey { case delayed, lostConnection, scheduledLeaveBy, note }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        delayed = try c.decodeIfPresent(Bool.self, forKey: .delayed) ?? false
        lostConnection = try c.decodeIfPresent(Bool.self, forKey: .lostConnection) ?? false
        scheduledLeaveBy = try c.decodeIfPresent(Date.self, forKey: .scheduledLeaveBy)
        note = try c.decodeIfPresent(String.self, forKey: .note)
    }
}

extension LastTrainConnection {
    /// When the first train leaves. nil only for an (invalid) empty chain.
    var firstDeparture: Date? { legs.first?.departs }
    /// When the last train arrives.
    var finalArrival: Date? { legs.last?.arrives }
    /// Stations where the rider changes trains, in order.
    var changes: [String] { legs.dropFirst().map(\.from) }

    /// A chain the app can trust: at least one leg, joined up from `from` to `to`, each leg
    /// arriving after it leaves, each change leaving after the previous arrival, and `leaveBy`
    /// not after the first departure. Anything else is ignored (fail safe: no nudge from bad data).
    var isConsistent: Bool {
        guard let first = legs.first, let last = legs.last,
              first.from == from, last.to == to, leaveBy <= first.departs else { return false }
        for (index, leg) in legs.enumerated() {
            guard leg.arrives >= leg.departs else { return false }
            if index > 0 {
                let previous = legs[index - 1]
                guard previous.to == leg.from, leg.departs >= previous.arrives else { return false }
            }
        }
        return true
    }
}

enum LastTrain {
    /// Decodes a `/v1/last-train` body (ISO-8601 dates with or without fractional seconds).
    static func decode(_ data: Data) throws -> LastTrainConnection {
        try decoder.decode(LastTrainConnection.self, from: data)
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = parseDate(text) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected ISO-8601 date, got \(text)")
        }
        return decoder
    }

    static func parseDate(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }

    /// The station slug the backend expects for a typed station name, via the catalog.
    static func stationSlug(for name: String) -> String? {
        StationCatalog.match(name: name)?.id
    }

    /// English name of a station slug ("akasaka-mitsuke" → "Akasaka-mitsuke"), or the slug itself.
    static func stationName(_ slug: String) -> String {
        StationCatalog.station(id: slug)?.nameEn ?? slug
    }
}
