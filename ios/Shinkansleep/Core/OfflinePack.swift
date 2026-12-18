//
//  OfflinePack.swift
//  Shinkansleep — Core
//
//  Wave 3 (visitor, docs/WAVE3.md §5): the offline pack, so visitor mode keeps working without
//  data (underground, abroad on a roaming budget, on a train in a tunnel).
//
//  - `VisitorPack`: mirror of `GET /v1/visitor/pack?lines=` (docs/API.md): lines with their
//    stations in order, romaji + kanji station names, operators with certificate/status pages.
//  - `OfflinePack`: the pack plus what the device saved next to it (last-train answers for the
//    saved trips, from `GET /v1/last-train`) and when it was downloaded. Stored as one JSON file.
//  - `OfflineState`: the "Offline, last updated …" state the UI shows.
//
//  Information only: nothing here feeds `WakePlanner` (offline means no fresh status, and the
//  alarm then rings at the normal time, as always). Only line ids go to the server for the pack.
//  Pure Foundation: compiles and is tested on Linux.
//

import Foundation

// MARK: - Server pack

struct VisitorPack: Codable, Sendable, Equatable {
    struct Line: Codable, Sendable, Equatable {
        /// Line id (`ShinkansenLine` raw value when the app knows it).
        var id: String
        var name: String
        var nameJa: String
        /// "shinkansen", "jr", "subway" or "private".
        var kind: String
        /// Operator ids, keys of `VisitorPack.operators`.
        var operators: [String]
        /// Station slugs in line order.
        var stations: [String]

        var railLine: ShinkansenLine? { ShinkansenLine(rawValue: id) }
    }

    struct Operator: Codable, Sendable, Equatable {
        var name: String
        var url: String
        var urlEn: String?
        /// "certificate" or "status".
        var kind: String
    }

    var version: Int
    var catalogVersion: String
    var generatedAt: Date
    var lines: [Line]
    /// Station slug → [English, Japanese].
    var stations: [String: [String]]
    var operators: [String: Operator]
}

// MARK: - Saved last trains

/// A `/v1/last-train` answer saved for offline use.
struct SavedLastTrain: Codable, Sendable, Equatable {
    var from: String
    var to: String
    var connection: LastTrainConnection
    var fetchedAt: Date

    var key: String { OfflinePack.tripKey(from: from, to: to) }
}

// MARK: - Offline pack

struct OfflinePack: Codable, Sendable, Equatable {
    var pack: VisitorPack
    /// When the device downloaded the pack.
    var downloadedAt: Date
    var lastTrains: [SavedLastTrain] = []

    /// A pack older than this is offered for refresh (the catalog rarely changes; timetables do).
    static let refreshAfter: TimeInterval = 7 * 86_400
    /// Most saved last-train answers kept.
    static let maxLastTrains = 12

    static func tripKey(from: String, to: String) -> String { "\(from)>\(to)" }

    // MARK: Decoding

    /// Decodes a `/v1/visitor/pack` body. Throws on anything that isn't a version-1 pack.
    static func decodePack(_ data: Data) throws -> VisitorPack {
        let pack = try LastTrain.decoder.decode(VisitorPack.self, from: data)
        guard pack.version == 1 else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Unsupported pack version \(pack.version)"))
        }
        return pack
    }

    /// The stored file's bytes.
    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    /// Reads a stored file; nil when missing or unreadable (the app then just has no pack).
    static func decodeArchive(_ data: Data) -> OfflinePack? {
        try? LastTrain.decoder.decode(OfflinePack.self, from: data)
    }

    // MARK: Lookups

    /// Station slugs of `line` in order; empty when the pack doesn't have it.
    func stations(on line: ShinkansenLine) -> [String] {
        pack.lines.first { $0.id == line.rawValue }?.stations ?? []
    }

    /// Lines in the pack the app knows.
    var lines: [ShinkansenLine] { pack.lines.compactMap(\.railLine) }

    /// Romaji name of a station from the pack (macrons folded), falling back to the built-in catalog.
    func romajiName(_ stationID: String) -> String {
        if let en = pack.stations[stationID]?.first { return Romaji.plain(en) }
        return Romaji.name(stationID: stationID)
    }

    /// Japanese name of a station, nil when unknown.
    func japaneseName(_ stationID: String) -> String? {
        if let names = pack.stations[stationID], names.count > 1 { return names[1] }
        return StationCatalog.station(id: stationID)?.nameJa
    }

    /// Certificate or status pages for `line`, English page first when there is one.
    func certificateLinks(for line: ShinkansenLine) -> [(name: String, url: URL, isCertificate: Bool)] {
        guard let entry = pack.lines.first(where: { $0.id == line.rawValue }) else { return [] }
        return entry.operators.compactMap { id in
            guard let op = pack.operators[id], let url = URL(string: op.urlEn ?? op.url),
                  url.scheme == "https" else { return nil }
            return (op.name, url, op.kind == "certificate")
        }
    }

    /// The saved last train between two stations, if any.
    func lastTrain(from: String, to: String) -> SavedLastTrain? {
        lastTrains.first { $0.key == Self.tripKey(from: from, to: to) }
    }

    /// Saves (or replaces) a last-train answer; the newest `maxLastTrains` are kept.
    /// Inconsistent chains are ignored (fail safe: no advice from bad data).
    mutating func save(_ saved: SavedLastTrain) {
        guard saved.connection.isConsistent else { return }
        lastTrains.removeAll { $0.key == saved.key }
        lastTrains.insert(saved, at: 0)
        if lastTrains.count > Self.maxLastTrains { lastTrains.removeLast(lastTrains.count - Self.maxLastTrains) }
    }

    /// True when the pack should be downloaded again (older than `refreshAfter`, or the server
    /// says its catalog changed).
    func needsRefresh(now: Date, serverCatalogVersion: String? = nil) -> Bool {
        if let serverCatalogVersion, serverCatalogVersion != pack.catalogVersion { return true }
        return now.timeIntervalSince(downloadedAt) > Self.refreshAfter
    }

    /// True when every line in `wanted` is in the pack.
    func covers(_ wanted: [ShinkansenLine]) -> Bool {
        let have = Set(pack.lines.map(\.id))
        return wanted.allSatisfy { have.contains($0.rawValue) }
    }
}

// MARK: - Offline state

/// What the UI says about connectivity and saved data.
enum OfflineState: Sendable, Equatable {
    /// Online; `packUpdated` is when the pack was downloaded (nil: no pack yet).
    case online(packUpdated: Date?)
    /// Offline with a pack: "Offline, last updated …" (the newest of the pack and the last status).
    case offline(lastUpdated: Date)
    /// Offline and nothing saved: built-in stations and the nap alarm still work.
    case offlineNoData

    static func make(isOnline: Bool, pack: OfflinePack?, lastStatusAt: Date?) -> OfflineState {
        if isOnline { return .online(packUpdated: pack?.downloadedAt) }
        let candidates = [pack?.downloadedAt, lastStatusAt].compactMap { $0 }
        guard let newest = candidates.max() else { return .offlineNoData }
        return .offline(lastUpdated: newest)
    }

    var isOffline: Bool {
        if case .online = self { return false }
        return true
    }
}
