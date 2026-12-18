//
//  NetworkModels.swift
//  Shinkansleep — Core
//
//  Wave 2 (networkui), docs/WAVE2.md §2-3: the live line map and the unofficial-signal card.
//
//  - `PositionsSnapshot` / `TrainPosition`: Codable mirror of `GET /v1/positions/:line`
//    `{ line, observedAt, trains: TrainPosition[], stations: string[] }`.
//  - `AnomalyResponse` / `AnomalySignal`: mirror of `GET /v1/anomalies/:line`
//    `{ line, generatedAt, signal: null | { p, kind, segment:{from,to}, sinceMin, evidence, label } }`.
//  - `NetworkMap`: pure layout of trains between stations (`layout`) and "your train is N
//    stations away" (`stationsAway`), plus the small helpers the views need.
//
//  Information only: nothing here can move an alarm (docs/AI.md §1). Unofficial signals never
//  add sleep. Decoding is lenient and fails soft (`decode` returns nil, malformed trains are
//  skipped). Pure Foundation: compiles and is tested on Linux.
//

import Foundation

// MARK: - /v1/positions/:line

/// One train on a line (`TrainPosition` in docs/WAVE2.md §2).
/// `toStation == nil` means the train is at `fromStation`; otherwise it is between the two.
struct TrainPosition: Codable, Sendable, Equatable, Hashable {
    /// Line id (`ShinkansenLine` raw value).
    var line: String
    var trainNumber: String
    /// The operator's direction label as the server sends it (e.g. "InnerLoop", "Northbound",
    /// "up"). Its meaning differs per line; `NetworkMap` infers the travel sense from the trains.
    var direction: String
    var fromStation: String
    var toStation: String?
    /// Delay in seconds; nil when the feed gives none.
    var delaySec: Int?
    var observedAt: Date

    init(line: String, trainNumber: String, direction: String, fromStation: String,
         toStation: String? = nil, delaySec: Int? = nil, observedAt: Date) {
        self.line = line
        self.trainNumber = trainNumber
        self.direction = direction
        self.fromStation = fromStation
        self.toStation = toStation
        self.delaySec = delaySec
        self.observedAt = observedAt
    }

    private enum CodingKeys: String, CodingKey {
        case line, trainNumber, direction, fromStation, toStation, delaySec, observedAt
    }

    /// Lenient: numbers where strings are expected (and the reverse) are accepted.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        line = try c.decode(String.self, forKey: .line)
        trainNumber = try NetworkWire.lenientString(c, .trainNumber) ?? ""
        let rawDirection: String? = try? c.decodeIfPresent(String.self, forKey: .direction)
        direction = rawDirection ?? ""
        fromStation = try c.decode(String.self, forKey: .fromStation)
        let to: String? = try? c.decodeIfPresent(String.self, forKey: .toStation)
        toStation = to.flatMap { $0.isEmpty ? nil : $0 }
        delaySec = NetworkWire.lenientInt(c, .delaySec)
        observedAt = try c.decode(Date.self, forKey: .observedAt)
    }

    /// Whole minutes late (rounded to the nearest minute, never negative); nil without data.
    var delayMinutes: Int? {
        guard let delaySec else { return nil }
        return max(0, Int((Double(delaySec) / 60).rounded()))
    }

    /// The known `ShinkansenLine`, nil for an id this app version doesn't know.
    var railLine: ShinkansenLine? { ShinkansenLine(rawValue: line) }
}

/// `GET /v1/positions/:line`.
struct PositionsSnapshot: Codable, Sendable, Equatable {
    var line: String
    var observedAt: Date
    var trains: [TrainPosition]
    /// Station ids in line order (`StationCatalog` slugs).
    var stations: [String]
    /// "odpt" from the backend; absent in older fixtures.
    var source: String?

    init(line: String, observedAt: Date, trains: [TrainPosition], stations: [String], source: String? = "odpt") {
        self.line = line
        self.observedAt = observedAt
        self.trains = trains
        self.stations = stations
        self.source = source
    }

    private enum CodingKeys: String, CodingKey { case line, observedAt, trains, stations, source }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        line = try c.decode(String.self, forKey: .line)
        observedAt = try c.decode(Date.self, forKey: .observedAt)
        // One malformed train must not hide the others.
        let lossy: [NetworkWire.Lossy<TrainPosition>] =
            (try? c.decodeIfPresent([NetworkWire.Lossy<TrainPosition>].self, forKey: .trains)) ?? []
        trains = lossy.compactMap(\.value)
        let stationList: [NetworkWire.Lossy<String>] =
            (try? c.decodeIfPresent([NetworkWire.Lossy<String>].self, forKey: .stations)) ?? []
        stations = stationList.compactMap(\.value).filter { !$0.isEmpty }
        let rawSource: String? = try? c.decodeIfPresent(String.self, forKey: .source)
        source = rawSource
    }

    /// Decodes a response body; nil on anything unexpected (fail soft).
    static func decode(_ data: Data) -> PositionsSnapshot? {
        try? NetworkWire.decoder().decode(PositionsSnapshot.self, from: data)
    }
}

// MARK: - /v1/anomalies/:line

/// What the early-trouble detector saw.
enum AnomalyKind: String, Codable, Sendable, Equatable {
    /// Trains haven't moved between the same two stations for unusually long.
    case stalled
    /// Unusually long since the last train passed.
    case gap
    /// A kind this app version doesn't know (shown with generic wording).
    case other

    init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AnomalyKind(rawValue: raw) ?? .other
    }
}

/// An unofficial early-trouble signal. Never an official announcement; never moves an alarm.
struct AnomalySignal: Codable, Sendable, Equatable {
    struct Segment: Codable, Sendable, Equatable, Hashable {
        var from: String
        var to: String?
    }

    /// Calibrated P(disruption), 0...1.
    var p: Double
    var kind: AnomalyKind
    var segment: Segment
    /// Minutes since the anomaly started.
    var sinceMin: Double
    /// Short evidence lines from the server ("3 trains stopped between Kamata and Kawasaki").
    var evidence: [String]
    /// Always "unofficial" from the backend.
    var label: String

    init(p: Double, kind: AnomalyKind, segment: Segment, sinceMin: Double, evidence: [String] = [],
         label: String = "unofficial") {
        self.p = p
        self.kind = kind
        self.segment = segment
        self.sinceMin = sinceMin
        self.evidence = evidence
        self.label = label
    }

    private enum CodingKeys: String, CodingKey { case p, kind, segment, sinceMin, evidence, label }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        p = try c.decode(Double.self, forKey: .p)
        kind = (try? c.decode(AnomalyKind.self, forKey: .kind)) ?? .other
        segment = try c.decode(Segment.self, forKey: .segment)
        sinceMin = (try? c.decode(Double.self, forKey: .sinceMin)) ?? 0
        let lines: [NetworkWire.Lossy<String>] =
            (try? c.decodeIfPresent([NetworkWire.Lossy<String>].self, forKey: .evidence)) ?? []
        evidence = lines.compactMap(\.value).filter { !$0.isEmpty }
        let rawLabel: String? = try? c.decodeIfPresent(String.self, forKey: .label)
        label = rawLabel ?? "unofficial"
    }

    /// Whole minutes since it started (never negative).
    var minutes: Int { sinceMin.isFinite ? max(0, Int(sinceMin.rounded())) : 0 }
}

/// `GET /v1/anomalies/:line`.
struct AnomalyResponse: Codable, Sendable, Equatable {
    var line: String
    var generatedAt: Date
    var signal: AnomalySignal?

    init(line: String, generatedAt: Date, signal: AnomalySignal?) {
        self.line = line
        self.generatedAt = generatedAt
        self.signal = signal
    }

    private enum CodingKeys: String, CodingKey { case line, generatedAt, signal }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        line = try c.decode(String.self, forKey: .line)
        generatedAt = try c.decode(Date.self, forKey: .generatedAt)
        // A malformed signal is no signal (fail soft).
        let decoded: AnomalySignal? = try? c.decodeIfPresent(AnomalySignal.self, forKey: .signal)
        signal = decoded
    }

    /// Decodes a response body; nil on anything unexpected (fail soft).
    static func decode(_ data: Data) -> AnomalyResponse? {
        try? NetworkWire.decoder().decode(AnomalyResponse.self, from: data)
    }

    /// The signal if it is worth a Home card at `now`: valid probability at or above the
    /// server's emit threshold and generated recently. Otherwise nil.
    func showableSignal(now: Date) -> AnomalySignal? {
        guard let signal, signal.p.isFinite, signal.p >= AnomalyResponse.minimumP, signal.p <= 1,
              now.timeIntervalSince(generatedAt) <= AnomalyResponse.maxAge,
              generatedAt.timeIntervalSince(now) <= 5 * 60 else { return nil }
        return signal
    }

    /// The backend emits at P ≥ 0.7 (docs/WAVE2.md §2); the app re-checks.
    static let minimumP = 0.7
    /// Older signals are hidden (seconds).
    static let maxAge: TimeInterval = 15 * 60
}

// MARK: - Wire helpers

enum NetworkWire {
    /// JSON decoder for the positions/anomalies routes: ISO-8601 dates with or without
    /// fractional seconds.
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = NetworkWire.parseDate(text) { return date }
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

    static func lenientString<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) throws -> String? {
        if let text = try? c.decodeIfPresent(String.self, forKey: key) { return text }
        if let number = try? c.decodeIfPresent(Int.self, forKey: key) { return String(number) }
        return nil
    }

    static func lenientInt<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Int? {
        if let number = try? c.decodeIfPresent(Int.self, forKey: key) { return number }
        if let number = try? c.decodeIfPresent(Double.self, forKey: key), number.isFinite,
           abs(number) < 1_000_000 { return Int(number.rounded()) }
        if let text = try? c.decodeIfPresent(String.self, forKey: key) { return Int(text) }
        return nil
    }

    struct Lossy<Value: Decodable>: Decodable {
        var value: Value?
        init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
    }
}

// MARK: - Map layout

/// Travel sense along the map's station list: `.ascending` towards later stations
/// (drawn moving right), `.descending` towards earlier ones (moving left).
enum MapDirection: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case ascending, descending

    var opposite: MapDirection { self == .ascending ? .descending : .ascending }
}

/// One train placed on the map.
struct MapTrain: Sendable, Equatable, Hashable, Identifiable {
    /// Stable across snapshots (train number + direction label), so views can animate it.
    var id: String
    var trainNumber: String
    /// Position in station-index units: 3 = at station 3, 3.5 = between stations 3 and 4.
    /// On a loop line, a train between the last and the first station sits at `count - 0.5`.
    var position: Double
    /// nil when it can't be inferred.
    var heading: MapDirection?
    var fromStation: String
    /// nil when at `fromStation`.
    var toStation: String?
    var delayMinutes: Int?
    /// Stations until it reaches the user's station (in its own heading); nil when it won't.
    var stationsAway: Int?
    /// True for the next train towards the user's direction.
    var isUsersNextTrain: Bool

    var isBetweenStations: Bool { toStation != nil }
}

/// One station slot: the station and the trains at it or on the way to the next station.
struct MapSlot: Sendable, Equatable, Hashable, Identifiable {
    var index: Int
    var stationID: String
    var isUserStation: Bool
    /// Trains standing at this station.
    var trainsAt: [MapTrain]
    /// Trains between this station and the next one (the first one, on a loop's last slot).
    var trainsAfter: [MapTrain]

    var id: String { "\(index)-\(stationID)" }
    var allTrains: [MapTrain] { trainsAt + trainsAfter }
}

enum NetworkMap {
    /// Positions older than this are "out of date": the map says so and the Live Activity
    /// leaves "N stations away" out.
    static let freshFor: TimeInterval = 3 * 60

    /// Lines drawn as a loop (the last station connects back to the first).
    static func isLoop(_ line: ShinkansenLine?) -> Bool { line == .yamanote }

    /// Lays out `trains` on `stations` (ids in line order). Trains whose station isn't on the
    /// list are left out. `direction` marks the user's next train (with `userStation`).
    static func layout(stations: [String], trains: [TrainPosition], userStation: String?,
                       direction: MapDirection?, loop: Bool = false) -> [MapSlot] {
        let stations = cleaned(stations)
        let n = stations.count
        guard n > 0 else { return [] }
        let user = userStation.flatMap { index(of: $0, in: stations) }
        var placed = place(trains, stations: stations, loop: loop)
        if let user {
            for i in placed.indices {
                placed[i].stationsAway = away(placed[i], user: user, count: n, loop: loop)
            }
            let next = nextTrainIndex(placed, direction: direction)
            if let next { placed[next].isUsersNextTrain = true }
        }
        var slots = stations.enumerated().map { index, id in
            MapSlot(index: index, stationID: id, isUserStation: index == user, trainsAt: [], trainsAfter: [])
        }
        for train in placed {
            let base = Int(train.position.rounded(.down))
            guard base >= 0, base < n else { continue }
            if train.position == Double(base) {
                slots[base].trainsAt.append(train)
            } else {
                slots[base].trainsAfter.append(train)
            }
        }
        for i in slots.indices {
            slots[i].trainsAt.sort { $0.id < $1.id }
            slots[i].trainsAfter.sort { $0.id < $1.id }
        }
        return slots
    }

    /// "Your train is N stations away": stations until the next train heading `direction`
    /// reaches `userStation` (0 = at the user's station now). With `direction` nil, the nearest
    /// train either way. nil when the station is unknown or no train is on its way.
    static func stationsAway(stations: [String], trains: [TrainPosition], userStation: String,
                             direction: MapDirection?, loop: Bool = false) -> Int? {
        let stations = cleaned(stations)
        guard let user = index(of: userStation, in: stations) else { return nil }
        var placed = place(trains, stations: stations, loop: loop)
        for i in placed.indices {
            placed[i].stationsAway = away(placed[i], user: user, count: stations.count, loop: loop)
        }
        return nextTrainIndex(placed, direction: direction).flatMap { placed[$0].stationsAway }
    }

    /// The user's direction along `stations` from `from` towards `to` (shorter way round on a
    /// loop); nil when either is unknown or they're the same station.
    static func direction(stations: [String], from: String, to: String?, loop: Bool = false) -> MapDirection? {
        let stations = cleaned(stations)
        guard let to, let a = index(of: from, in: stations), let b = index(of: to, in: stations), a != b else {
            return nil
        }
        if loop {
            let forward = (b - a + stations.count) % stations.count
            return forward <= stations.count - forward ? .ascending : .descending
        }
        return b > a ? .ascending : .descending
    }

    /// The first leg of `plan`: line, boarding station and where that leg goes (the first
    /// transfer station, else the destination).
    static func firstLeg(of plan: TrainPlan) -> (line: ShinkansenLine, from: String, to: String?) {
        (plan.line, plan.departureStation, plan.transfers.first?.fromStation ?? plan.arrivalStation)
    }

    /// Station list to draw for `line` when the server sent none: the catalog's order.
    static func catalogStations(for line: ShinkansenLine) -> [String] {
        StationCatalog.stations(on: line).map(\.id)
    }

    /// English display name for a station id ("oimachi" → "Ōimachi" from the catalog, or a
    /// tidied slug for ids the catalog doesn't know).
    static func stationName(_ id: String, japanese: Bool = false) -> String {
        if let station = StationCatalog.station(id: id) ?? foldedCatalog[foldKey(id)].flatMap(StationCatalog.station(id:)) {
            return japanese ? station.nameJa : station.nameEn
        }
        let tail = id.split(separator: ".").last.map(String.init) ?? id
        return tail.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: "-")
    }

    /// True when `observedAt` is recent enough to trust at `now`.
    static func isFresh(_ observedAt: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(observedAt)
        return age <= freshFor && age >= -5 * 60
    }

    // MARK: Station matching

    /// Index of `id` in `stations`: exact first, then by a folded key, so "Oimachi",
    /// "odpt.Station:JR-East.KeihinTohokuNegishi.Oimachi" and "oimachi" all match.
    static func index(of id: String, in stations: [String]) -> Int? {
        if let exact = stations.firstIndex(of: id) { return exact }
        let key = foldKey(id)
        guard !key.isEmpty else { return nil }
        return stations.firstIndex { foldKey($0) == key }
    }

    /// Lowercase letters and digits only, macrons folded, ODPT prefixes dropped.
    static func foldKey(_ id: String) -> String {
        let tail = id.split(separator: ".").last.map(String.init) ?? id
        let folded = tail.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return String(folded.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII }
            .map(Character.init))
    }

    // MARK: Internals

    /// Station list without empty or repeated ids (a loop listed with its first station again
    /// at the end keeps one copy).
    private static func cleaned(_ stations: [String]) -> [String] {
        var seen = Set<String>()
        return stations.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Catalog ids by folded key ("shinyokohama" → "shin-yokohama").
    private static let foldedCatalog: [String: String] = {
        var result: [String: String] = [:]
        for station in StationCatalog.all {
            for key in [NetworkMap.foldKey(station.id), NetworkMap.foldKey(station.nameEn)] where result[key] == nil { result[key] = station.id }
        }
        return result
    }()

    private static func place(_ trains: [TrainPosition], stations: [String], loop: Bool) -> [MapTrain] {
        let n = stations.count
        struct Raw { var train: TrainPosition; var from: Int; var to: Int? }
        var raws: [Raw] = []
        for train in trains {
            guard let from = index(of: train.fromStation, in: stations) else { continue }
            let to = train.toStation.flatMap { index(of: $0, in: stations) }
            raws.append(Raw(train: train, from: from, to: to == from ? nil : to))
        }
        // Learn what each direction label means on this line from the moving trains.
        var votes: [String: (asc: Int, desc: Int)] = [:]
        for raw in raws {
            guard let sense = travelSense(from: raw.from, to: raw.to, count: n, loop: loop) else { continue }
            var vote = votes[raw.train.direction] ?? (asc: 0, desc: 0)
            if sense == .ascending { vote.asc += 1 } else { vote.desc += 1 }
            votes[raw.train.direction] = vote
        }
        var seenIDs = Set<String>()
        var result: [MapTrain] = []
        for raw in raws {
            var sense = travelSense(from: raw.from, to: raw.to, count: n, loop: loop)
            if sense == nil, let vote = votes[raw.train.direction], vote.asc != vote.desc {
                sense = vote.asc > vote.desc ? .ascending : .descending
            }
            if sense == nil { sense = labelHeading(raw.train) }
            let position: Double
            if let to = raw.to {
                if loop, abs(to - raw.from) == n - 1, n > 2 {
                    position = Double(n) - 0.5
                } else {
                    position = Double(raw.from + to) / 2
                }
            } else {
                position = Double(raw.from)
            }
            var id = "\(raw.train.trainNumber)|\(raw.train.direction)"
            if raw.train.trainNumber.isEmpty || !seenIDs.insert(id).inserted {
                id += "|\(raw.from)-\(raw.to ?? raw.from)"
                seenIDs.insert(id)
            }
            result.append(MapTrain(id: id, trainNumber: raw.train.trainNumber, position: position, heading: sense,
                                   fromStation: stations[raw.from], toStation: raw.to.map { stations[$0] },
                                   delayMinutes: raw.train.delayMinutes, stationsAway: nil, isUsersNextTrain: false))
        }
        return result
    }

    private static func travelSense(from: Int, to: Int?, count: Int, loop: Bool) -> MapDirection? {
        guard let to, to != from else { return nil }
        if loop, abs(to - from) > count / 2 {
            return to < from ? .ascending : .descending
        }
        return to > from ? .ascending : .descending
    }

    /// Shinkansen-style labels: station lists start at the Tokyo end, so "up" (towards Tokyo)
    /// runs to earlier stations.
    private static func labelHeading(_ train: TrainPosition) -> MapDirection? {
        guard train.railLine?.isShinkansen == true else { return nil }
        let label = train.direction.lowercased()
        if label.hasSuffix("up") || label.hasSuffix("inbound") { return .descending }
        if label.hasSuffix("down") || label.hasSuffix("outbound") { return .ascending }
        return nil
    }

    private static func away(_ train: MapTrain, user: Int, count: Int, loop: Bool) -> Int? {
        guard let heading = train.heading else { return nil }
        var distance = heading == .ascending ? Double(user) - train.position : train.position - Double(user)
        if loop {
            distance = distance.truncatingRemainder(dividingBy: Double(count))
            if distance < 0 { distance += Double(count) }
        }
        guard distance >= 0 else { return nil }
        return Int(distance.rounded(.up))
    }

    /// The train with the fewest stations to go in `direction` (either way when nil); ties go
    /// to the train that is further along (between stations beats at the previous station).
    private static func nextTrainIndex(_ trains: [MapTrain], direction: MapDirection?) -> Int? {
        var best: (index: Int, away: Int, position: Double)?
        for (i, train) in trains.enumerated() {
            guard let away = train.stationsAway, let heading = train.heading else { continue }
            if let direction, heading != direction { continue }
            let progress = heading == .ascending ? train.position : -train.position
            if let current = best {
                if away < current.away || (away == current.away && progress > current.position) {
                    best = (i, away, progress)
                }
            } else {
                best = (i, away, progress)
            }
        }
        return best?.index
    }
}
