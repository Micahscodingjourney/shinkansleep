//
//  BuddyLink.swift
//  Shinkansleep — Core
//
//  Commute buddies without accounts: "Share my line" sends a link such as
//  `shinkansleep://buddy?line=tokaido&station=Shinagawa&name=Aiko`. Opening it adds the line
//  to a private "buddy lines" watch list on the receiver's iPhone. Nothing is sent to a server
//  and nothing is tracked: the link carries only what the sender chose to share.
//

import Foundation

struct BuddyLine: Codable, Sendable, Equatable, Identifiable, Hashable {
    var line: ShinkansenLine
    /// Station the buddy boards at (free text, optional).
    var station: String?
    /// What the sender called themselves (optional, at most 30 characters).
    var name: String?
    var addedAt: Date

    var id: String { "\(line.rawValue)|\(station ?? "")|\(name ?? "")" }

    static let scheme = "shinkansleep"
    static let host = "buddy"
    static let maxNameLength = 30
    static let maxStationLength = 60
    /// A watch list, not a social network.
    static let maxBuddies = 8

    /// `shinkansleep://buddy?line=…[&station=…][&name=…]`
    static func url(line: ShinkansenLine, station: String?, name: String?) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        var items = [URLQueryItem(name: "line", value: line.rawValue)]
        if let station = clean(station, max: maxStationLength) { items.append(URLQueryItem(name: "station", value: station)) }
        if let name = clean(name, max: maxNameLength) { items.append(URLQueryItem(name: "name", value: name)) }
        components.queryItems = items
        return components.url ?? URL(string: "\(scheme)://\(host)?line=\(line.rawValue)")!
    }

    /// Parses a buddy link. Nil for other links or an unknown line.
    static func parse(_ url: URL, now: Date) -> BuddyLine? {
        guard url.scheme?.lowercased() == scheme, url.host?.lowercased() == host,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let raw = value("line"), let line = ShinkansenLine(rawValue: raw) else { return nil }
        return BuddyLine(line: line, station: clean(value("station"), max: maxStationLength),
                         name: clean(value("name"), max: maxNameLength), addedAt: now)
    }

    /// Trimmed, control characters removed, cut to `max`; nil when empty.
    static func clean(_ text: String?, max: Int) -> String? {
        guard let text else { return nil }
        let filtered = String(String.UnicodeScalarView(text.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0)
        }))
        let trimmed = filtered.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(max))
    }

    /// Adds `buddy` to `list`: an identical entry is replaced (moved to the end), and the
    /// oldest entries drop off past `maxBuddies`.
    static func adding(_ buddy: BuddyLine, to list: [BuddyLine]) -> [BuddyLine] {
        var result = list.filter { $0.id != buddy.id }
        result.append(buddy)
        if result.count > maxBuddies { result.removeFirst(result.count - maxBuddies) }
        return result
    }
}
