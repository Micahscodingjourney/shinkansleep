//
//  LineSuggester.swift
//  Shinkansleep — Core
//
//  Suggests which line (Shinkansen or Tokyo-area commuter line) a plan is on from the
//  departure station, an optional
//  destination and the departure time. The line matters because it's the line whose
//  delays move the alarm, so for a trip that crosses lines we suggest the line of the
//  first leg (the train you board) and say so.
//
//  Rule-based and honest: no timetable data, so the departure time is only used for
//  hints we're sure about (no Shinkansen runs in the small hours). Train numbers are
//  never invented.
//

import Foundation

/// A suggested line for a plan.
struct LineSuggestion: Sendable, Equatable, Identifiable {
    var line: ShinkansenLine
    /// 0...1.
    var confidence: Double
    /// One friendly sentence explaining the pick.
    var reason: String
    /// Service names that run on this line, e.g. ["Nozomi", "Hikari", "Kodama"].
    var typicalTrains: [String]
    /// Where you'd change trains, for a trip that crosses lines.
    var transferStation: ShinkansenStation? = nil
    /// An extra, optional hint (e.g. about the departure time).
    var note: String? = nil

    var id: ShinkansenLine { line }
}

enum LineSuggester {
    /// Suggestions, best first. Empty only if the station serves no line (never for
    /// catalog stations).
    static func suggest(from: ShinkansenStation, to: ShinkansenStation?,
                        departure: DateComponents?) -> [LineSuggestion] {
        let note = timeHint(for: departure)
        var result: [LineSuggestion]
        if let to, to.id != from.id {
            result = suggestTrip(from: from, to: to)
        } else {
            result = suggestFromStation(from)
        }
        if let note, !result.isEmpty { result[0].note = note }
        // Wave 1 (polish): reasons in Japanese when the app runs in Japanese.
        if AppLanguage.isJapanese { result = result.map(LineSuggesterJapanese.translated) }
        return result
    }

    /// Named services per line, fastest first.
    static func typicalTrains(for line: ShinkansenLine) -> [String] {
        switch line {
        case .tokaido: ["Nozomi", "Hikari", "Kodama"]
        case .sanyo: ["Nozomi", "Mizuho", "Sakura", "Hikari", "Kodama"]
        case .kyushu: ["Mizuho", "Sakura", "Tsubame"]
        case .nishiKyushu: ["Kamome"]
        case .tohoku: ["Hayabusa", "Yamabiko", "Nasuno"]
        case .hokkaido: ["Hayabusa", "Hayate"]
        case .yamagata: ["Tsubasa"]
        case .akita: ["Komachi"]
        case .joetsu: ["Toki", "Tanigawa"]
        case .hokuriku: ["Kagayaki", "Hakutaka", "Asama", "Tsurugi"]
        default: [] // commuter lines have no named services
        }
    }

    /// A hint about the departure time, only when we're sure: Shinkansen don't run
    /// between midnight and 5 a.m. (track maintenance hours).
    static func timeHint(for departure: DateComponents?) -> String? {
        guard let hour = departure?.hour, (0..<5).contains(hour) else { return nil }
        return "Shinkansen don't run between midnight and 5 a.m., so double-check that departure time."
    }

    // MARK: - One station

    private static func suggestFromStation(_ station: ShinkansenStation) -> [LineSuggestion] {
        let lines = station.lines
        guard let first = lines.first else { return [] }
        if lines.count == 1 {
            return [LineSuggestion(line: first, confidence: 0.95,
                                   reason: "\(station.nameEn) is only on the \(first.fullName).",
                                   typicalTrains: typicalTrains(for: first))]
        }
        let own = lines.filter { station.isOnOwnTrack(of: $0) }
        let names = lines.prefix(4).map(\.englishName)
        let more = lines.count > 4 ? " (and more)" : ""
        return lines.enumerated().map { index, line in
            let isOwn = own.contains(line)
            let confidence = max(0.1, (isOwn ? 0.55 : 0.3) - Double(index) * 0.05)
            let reason: String
            if index == 0 {
                reason = "Trains on the \(listed(names)) lines\(more) leave from \(station.nameEn). Add where you're going and I'll be sure."
            } else if isOwn {
                reason = "The \(line.fullName) also stops at \(station.nameEn)."
            } else {
                reason = "\(typicalTrains(for: line).first ?? line.trainName) trains for the \(lineWord(line)) also stop here."
            }
            return LineSuggestion(line: line, confidence: confidence, reason: reason,
                                  typicalTrains: typicalTrains(for: line))
        }
    }

    // MARK: - A trip

    private static func suggestTrip(from: ShinkansenStation, to: ShinkansenStation) -> [LineSuggestion] {
        let shared = from.lines.filter { to.lines.contains($0) }
        if !shared.isEmpty {
            return directSuggestions(from: from, to: to, shared: shared)
        }
        if let route = shortestRoute(from: from, to: to) {
            return transferSuggestions(from: from, to: to, route: route)
        }
        return unconnectedSuggestions(from: from, to: to)
    }

    /// "Tōhoku line" for a Shinkansen, "Yamanote Line" for a commuter line.
    static func lineWord(_ line: ShinkansenLine) -> String {
        line.isShinkansen ? "\(line.englishName) line" : line.fullName
    }

    /// Stops between two stations along `line`, or nil if either isn't on it.
    static func hops(_ line: ShinkansenLine, _ a: ShinkansenStation, _ b: ShinkansenStation) -> Int? {
        guard let x = a.order[line], let y = b.order[line] else { return nil }
        return abs(x - y)
    }

    /// Both stations are on one or more common lines.
    private static func directSuggestions(from: ShinkansenStation, to: ShinkansenStation,
                                          shared: [ShinkansenLine]) -> [LineSuggestion] {
        // A short hop inside Tokyo (e.g. Shinagawa → Tokyo, one Shinkansen stop) is a commuter
        // trip: when a commuter line connects the two stations and every shared Shinkansen is
        // at most two stops, the commuter lines go first.
        let commuterTrip = shared.contains { !$0.isShinkansen }
            && shared.filter(\.isShinkansen).allSatisfy { (hops($0, from, to) ?? 0) <= 2 }
        // Prefer the line whose own track reaches the destination, then the departure,
        // then the busier line.
        func score(_ line: ShinkansenLine) -> Int {
            var value = 0
            if commuterTrip && !line.isShinkansen { value += 100 }
            if to.isOnOwnTrack(of: line) { value += 20 }
            if from.isOnOwnTrack(of: line) { value += 10 }
            value -= StationCatalog.linePriority.firstIndex(of: line) ?? 9
            return value
        }
        let ranked = shared.sorted { score($0) > score($1) }
        return ranked.enumerated().map { index, line in
            let trains = typicalTrains(for: line)
            if index == 0 {
                return LineSuggestion(
                    line: line, confidence: ranked.count == 1 ? 0.95 : 0.85,
                    reason: "The \(line.fullName) runs straight from \(from.nameEn) to \(to.nameEn).",
                    typicalTrains: trains)
            }
            return LineSuggestion(
                line: line, confidence: 0.35,
                reason: line.isShinkansen
                    ? "Some \(trains.first ?? line.trainName) trains on the \(lineWord(line)) make this trip too."
                    : "The \(line.fullName) makes this trip too.",
                typicalTrains: trains)
        }
    }

    /// The trip crosses lines: suggest the first leg's line.
    private static func transferSuggestions(from: ShinkansenStation, to: ShinkansenStation,
                                            route: [ShinkansenLine]) -> [LineSuggestion] {
        let first = route[0]
        let next = route[1]
        let transfer = junction(first, next)
        let through = throughService(first, next)
        let reason: String
        if let through {
            reason = "\(through) trains run through onto the \(lineWord(next)), but your alarm follows the \(first.fullName) you board at \(from.nameEn)."
        } else if let transfer {
            reason = "You'll change to the \(next.fullName) at \(transfer.nameEn); the \(first.englishName) leg is the one your alarm follows."
        } else {
            reason = "You'll change to the \(next.fullName) on the way; the \(first.englishName) leg is the one your alarm follows."
        }
        var suggestions = [LineSuggestion(line: first, confidence: 0.85, reason: reason,
                                          typicalTrains: typicalTrains(for: first), transferStation: transfer)]
        // The destination's line as a lower-ranked alternative, for people who'd rather
        // follow the train they ride most of the way.
        if let last = route.last, last != first {
            suggestions.append(LineSuggestion(
                line: last, confidence: 0.3,
                reason: "\(to.nameEn) is on the \(last.fullName), if you'd rather follow that leg.",
                typicalTrains: typicalTrains(for: last)))
        }
        return suggestions
    }

    /// No Shinkansen route (the Nishi-Kyūshū line isn't joined to the network yet).
    private static func unconnectedSuggestions(from: ShinkansenStation, to: ShinkansenStation) -> [LineSuggestion] {
        let first = from.primaryLine
        if to.lines.contains(.nishiKyushu) {
            return [
                LineSuggestion(line: .nishiKyushu, confidence: 0.6,
                               reason: "The Kamome to \(to.nameEn) leaves from Takeo-Onsen, where the Relay Kamome from Hakata connects.",
                               typicalTrains: typicalTrains(for: .nishiKyushu),
                               transferStation: StationCatalog.station(id: "takeo-onsen")),
                LineSuggestion(line: first, confidence: 0.4,
                               reason: "Your trip starts on the \(first.fullName) from \(from.nameEn).",
                               typicalTrains: typicalTrains(for: first)),
            ]
        }
        if from.lines.contains(.nishiKyushu) {
            return [LineSuggestion(line: .nishiKyushu, confidence: 0.8,
                                   reason: "You'll board the Kamome at \(from.nameEn), then change to the Relay Kamome at Takeo-Onsen.",
                                   typicalTrains: typicalTrains(for: .nishiKyushu),
                                   transferStation: StationCatalog.station(id: "takeo-onsen"))]
        }
        return [LineSuggestion(line: first, confidence: 0.5,
                               reason: "Your trip starts on the \(first.fullName) from \(from.nameEn).",
                               typicalTrains: typicalTrains(for: first))]
    }

    // MARK: - Network

    /// Lines that share at least one station.
    private static let neighbours: [ShinkansenLine: Set<ShinkansenLine>] = {
        var result: [ShinkansenLine: Set<ShinkansenLine>] = [:]
        for station in StationCatalog.all {
            for line in station.lines {
                result[line, default: []].formUnion(station.lines.filter { $0 != line })
            }
        }
        return result
    }()

    /// Fewest-changes route as a list of lines, first leg first. Ties go to the
    /// departure station's own-track lines, then to its primary line.
    static func shortestRoute(from: ShinkansenStation, to: ShinkansenStation) -> [ShinkansenLine]? {
        let starts = from.lines.sorted { a, b in
            let ownA = from.isOnOwnTrack(of: a), ownB = from.isOnOwnTrack(of: b)
            if ownA != ownB { return ownA }
            return (from.lines.firstIndex(of: a) ?? 0) < (from.lines.firstIndex(of: b) ?? 0)
        }
        let targets = Set(to.lines)
        var best: [ShinkansenLine]?
        for start in starts {
            guard let path = bfs(from: start, to: targets) else { continue }
            if best == nil || path.count < best!.count { best = path }
        }
        return best
    }

    private static func bfs(from start: ShinkansenLine, to targets: Set<ShinkansenLine>) -> [ShinkansenLine]? {
        if targets.contains(start) { return [start] }
        var queue: [[ShinkansenLine]] = [[start]]
        var seen: Set<ShinkansenLine> = [start]
        while !queue.isEmpty {
            let path = queue.removeFirst()
            let next = (neighbours[path[path.count - 1]] ?? []).sorted {
                (StationCatalog.linePriority.firstIndex(of: $0) ?? 0) < (StationCatalog.linePriority.firstIndex(of: $1) ?? 0)
            }
            for line in next where !seen.contains(line) {
                let extended = path + [line]
                if targets.contains(line) { return extended }
                seen.insert(line)
                queue.append(extended)
            }
        }
        return nil
    }

    /// Where you change from `a` to `b`: a station on both lines' own track if there is
    /// one, else the shared stop furthest along `a`.
    static func junction(_ a: ShinkansenLine, _ b: ShinkansenLine) -> ShinkansenStation? {
        let shared = StationCatalog.stations(on: a).filter { $0.lines.contains(b) }
        if let both = shared.first(where: { $0.isOnOwnTrack(of: a) && $0.isOnOwnTrack(of: b) }) {
            return both
        }
        return shared.last
    }

    /// Named trains that run from `a` straight onto `b`.
    static func throughService(_ a: ShinkansenLine, _ b: ShinkansenLine) -> String? {
        switch (a, b) {
        case (.tokaido, .sanyo), (.sanyo, .tokaido): "Nozomi and Hikari"
        case (.sanyo, .kyushu), (.kyushu, .sanyo): "Mizuho and Sakura"
        case (.tohoku, .hokkaido), (.hokkaido, .tohoku): "Hayabusa"
        case (.tohoku, .yamagata), (.yamagata, .tohoku): "Tsubasa"
        case (.tohoku, .akita), (.akita, .tohoku): "Komachi"
        default: nil
        }
    }

    // MARK: - Text

    /// "A", "A and B", "A, B and C".
    static func listed(_ items: [String]) -> String {
        switch items.count {
        case 0: ""
        case 1: items[0]
        default: items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
        }
    }
}
