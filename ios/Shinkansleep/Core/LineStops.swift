//
//  LineStops.swift
//  Shinkansleep — Core
//
//  Ordered stops with cumulative scheduled minutes, for the nap alarm (docs/WAVE1.md §6).
//  The 10 Shinkansen lines plus three Tokyo-area examples (Yamanote, Chūō Rapid, Tōkaidō Line).
//
//  Station ids are the `StationCatalog` slugs, in the catalog's own order for the line
//  (`StationCatalog.stations(on:)`), so a station picked anywhere in the app matches here.
//  The Gala-Yuzawa winter branch is left out (it is not on the way to anything).
//
//  Sources and accuracy: minutes are typical times of the fastest regular service
//  (Nozomi, Mizuho, Hayabusa, Kagayaki, Toki, Tsubasa, Komachi, Kamome; local trains on the
//  commuter lines), compiled from the operators' published timetables (JR Central and JR West
//  Tōkaidō/San'yō, JR Kyūshū, JR East, JR Hokkaidō; 2024-2025 editions) and the JTB timetable.
//  They were not fetched live. For stations the fastest service passes, the minute is the
//  passing time, interpolated from operating kilometres. Values are rounded to the minute and
//  real trains differ by a few minutes; the nap planner's conformal pad absorbs that error, and a
//  passing time that is too early only makes the alarm earlier, never later.
//
//  Pure Foundation: compiles and is tested on Linux.
//

import Foundation

/// One stop of a line timetable.
struct LineStop: Sendable, Equatable, Hashable {
    /// `StationCatalog` slug.
    var stationID: String
    /// Minutes from the line's first station for the fastest service (arrival, or passing time
    /// for stations it does not stop at).
    var minutes: Double
    /// True when the fastest regular service stops here.
    var fastStop: Bool
}

/// Which trains the user is on.
enum NapService: String, Codable, Sendable, CaseIterable, Hashable {
    /// Nozomi-type: only the big stops (the fewest stops; the safe default for stop counting).
    case fastest
    /// Kodama-type or local: every station.
    case allStations
}

/// A line's timetable for the nap alarm.
struct LineTimetable: Sendable, Equatable {
    var line: ShinkansenLine
    /// e.g. "Nozomi" (English, for the picker).
    var fastServiceName: String
    var stops: [LineStop]
    /// Minutes an all-stations train loses at each extra stop (braking, dwell, waiting to be
    /// overtaken). 0 for commuter lines, whose table already lists every stop.
    var extraMinutesPerAddedStop: Double
    /// Minutes from the last stop back to the first (loop lines only, e.g. the Yamanote).
    var loopClosingMinutes: Double?

    var isLoop: Bool { loopClosingMinutes != nil }
    /// True when an all-stations train differs from the fastest one.
    var hasServiceChoice: Bool { stops.contains { !$0.fastStop } }

    func index(of stationID: String) -> Int? { stops.firstIndex { $0.stationID == stationID } }
}

/// A ride from one stop to another, in travel order.
struct NapRoute: Codable, Sendable, Equatable, Hashable {
    var line: ShinkansenLine
    var service: NapService
    /// Stops the train makes, boarding station first, destination last.
    var stationIDs: [String]
    /// Scheduled minutes from the boarding station's departure to each stop (first is 0).
    var minutes: [Double]

    var originID: String { stationIDs.first ?? "" }
    var destinationID: String { stationIDs.last ?? "" }
    var totalMinutes: Double { minutes.last ?? 0 }
    /// Number of stops after boarding, destination included.
    var stopCount: Int { max(stationIDs.count - 1, 0) }

    /// Scheduled minutes of each segment (stop k to stop k+1), at least half a minute.
    var segmentMinutes: [Double] {
        guard minutes.count > 1 else { return [] }
        return (1..<minutes.count).map { max(minutes[$0] - minutes[$0 - 1], 0.5) }
    }

    /// English name of a stop (falls back to the slug).
    static func name(of stationID: String) -> String {
        StationCatalog.station(id: stationID)?.nameEn ?? stationID
    }

    var destinationName: String { Self.name(of: destinationID) }
    var originName: String { Self.name(of: originID) }
}

enum LineStops {
    /// Lines with a nap timetable, Shinkansen first.
    static let supportedLines: [ShinkansenLine] = [
        .tokaido, .sanyo, .kyushu, .nishiKyushu, .tohoku, .hokkaido, .yamagata, .akita, .joetsu, .hokuriku,
        .yamanote, .chuoRapid, .tokaidoLine,
    ]

    static func timetable(for line: ShinkansenLine) -> LineTimetable? { tables[line] }

    /// Stations of the line's timetable, in order.
    static func stationIDs(on line: ShinkansenLine) -> [String] {
        tables[line]?.stops.map(\.stationID) ?? []
    }

    /// The ride from `from` to `to`, or nil when either station is not on the line or they
    /// are the same. Loops (Yamanote) go the shorter way round. With `.fastest`, only the
    /// fastest service's stops are kept between the two ends (both ends always count).
    static func route(line: ShinkansenLine, from: String, to: String, service: NapService = .fastest) -> NapRoute? {
        guard let table = tables[line], from != to,
              let i = table.index(of: from), let j = table.index(of: to) else { return nil }
        let n = table.stops.count
        let path: [Int]
        if table.isLoop {
            let forward = Self.loopPath(from: i, to: j, count: n, step: 1)
            let backward = Self.loopPath(from: i, to: j, count: n, step: -1)
            let forwardMinutes = Self.pathMinutes(forward, table: table)
            let backwardMinutes = Self.pathMinutes(backward, table: table)
            path = forwardMinutes <= backwardMinutes ? forward : backward
        } else {
            path = i < j ? Array(i...j) : Array(stride(from: i, through: j, by: -1))
        }
        guard path.count >= 2 else { return nil }

        var ids: [String] = []
        var minutes: [Double] = []
        var elapsed = 0.0
        var added = 0
        for (position, index) in path.enumerated() {
            if position > 0 {
                elapsed += Self.legMinutes(from: path[position - 1], to: index, table: table)
            }
            let stop = table.stops[index]
            let isEnd = position == 0 || position == path.count - 1
            let keep = isEnd || service == .allStations || stop.fastStop
            guard keep else { continue }
            ids.append(stop.stationID)
            minutes.append(elapsed + Double(added) * table.extraMinutesPerAddedStop)
            if !isEnd && !stop.fastStop { added += 1 }
        }
        return NapRoute(line: line, service: service, stationIDs: ids, minutes: minutes)
    }

    // MARK: Path helpers

    private static func loopPath(from i: Int, to j: Int, count n: Int, step: Int) -> [Int] {
        var path = [i]
        var k = i
        while k != j && path.count <= n {
            k = ((k + step) % n + n) % n
            path.append(k)
        }
        return path
    }

    private static func pathMinutes(_ path: [Int], table: LineTimetable) -> Double {
        guard path.count > 1 else { return 0 }
        return (1..<path.count).reduce(0.0) { $0 + legMinutes(from: path[$1 - 1], to: path[$1], table: table) }
    }

    /// Minutes between two adjacent stops (either direction; across the loop seam too).
    private static func legMinutes(from a: Int, to b: Int, table: LineTimetable) -> Double {
        let n = table.stops.count
        if let closing = table.loopClosingMinutes, (a == n - 1 && b == 0) || (a == 0 && b == n - 1) {
            return closing
        }
        return abs(table.stops[b].minutes - table.stops[a].minutes)
    }

    // MARK: Data

    /// (station id, minutes, fastest service stops).
    private typealias Row = (String, Int, Bool)

    private static func make(_ line: ShinkansenLine, _ service: String, extra: Double, loop: Double? = nil,
                             _ rows: [Row]) -> LineTimetable {
        LineTimetable(line: line, fastServiceName: service,
                      stops: rows.map { LineStop(stationID: $0.0, minutes: Double($0.1), fastStop: $0.2) },
                      extraMinutesPerAddedStop: extra, loopClosingMinutes: loop)
    }

    private static let tables: [ShinkansenLine: LineTimetable] = {
        let all: [LineTimetable] = [
            // Tōkaidō: Nozomi Tokyo–Shin-Ōsaka about 2 h 25 min (JR Central timetable).
            make(.tokaido, "Nozomi", extra: 6, [
                ("tokyo", 0, true), ("shinagawa", 7, true), ("shin-yokohama", 18, true), ("odawara", 31, false),
                ("atami", 36, false), ("mishima", 40, false), ("shin-fuji", 46, false), ("shizuoka", 53, false),
                ("kakegawa", 64, false), ("hamamatsu", 71, false), ("toyohashi", 79, false),
                ("mikawa-anjo", 88, false), ("nagoya", 95, true), ("gifu-hashima", 103, false),
                ("maibara", 115, false), ("kyoto", 131, true), ("shin-osaka", 145, true),
            ]),
            // San'yō: Nozomi Shin-Ōsaka–Hakata about 2 h 30 min (JR West timetable).
            make(.sanyo, "Nozomi", extra: 6, [
                ("shin-osaka", 0, true), ("shin-kobe", 13, true), ("nishi-akashi", 21, false), ("himeji", 30, false),
                ("aioi", 38, false), ("okayama", 45, true), ("shin-kurashiki", 53, false), ("fukuyama", 59, false),
                ("shin-onomichi", 66, false), ("mihara", 70, false), ("higashi-hiroshima", 76, false),
                ("hiroshima", 84, true), ("shin-iwakuni", 97, false), ("tokuyama", 107, false),
                ("shin-yamaguchi", 116, false), ("asa", 123, false), ("shin-shimonoseki", 130, false),
                ("kokura", 136, true), ("hakata", 152, true),
            ]),
            // Kyūshū: Mizuho Hakata–Kagoshima-Chūō about 1 h 17 min (JR Kyūshū timetable).
            make(.kyushu, "Mizuho", extra: 4, [
                ("hakata", 0, true), ("shin-tosu", 10, false), ("kurume", 12, false),
                ("chikugo-funagoya", 16, false), ("shin-omuta", 20, false), ("shin-tamana", 25, false),
                ("kumamoto", 33, true), ("shin-yatsushiro", 43, false), ("shin-minamata", 53, false),
                ("izumi", 57, false), ("sendai-kagoshima", 64, false), ("kagoshima-chuo", 77, true),
            ]),
            // Nishi-Kyūshū: Kamome Takeo-Onsen–Nagasaki about 28 min (JR Kyūshū timetable).
            make(.nishiKyushu, "Kamome", extra: 2, [
                ("takeo-onsen", 0, true), ("ureshino-onsen", 7, false), ("shin-omura", 14, false),
                ("isahaya", 20, true), ("nagasaki", 28, true),
            ]),
            // Tōhoku: Hayabusa Tokyo–Sendai about 1 h 30 min, Shin-Aomori about 3 h 10 min (JR East).
            make(.tohoku, "Hayabusa", extra: 4, [
                ("tokyo", 0, true), ("ueno", 5, true), ("omiya", 24, true), ("oyama", 35, false),
                ("utsunomiya", 41, false), ("nasushiobara", 51, false), ("shin-shirakawa", 56, false),
                ("koriyama", 65, false), ("fukushima", 74, false), ("shiroishi-zao", 81, false),
                ("sendai", 90, true), ("furukawa", 100, false), ("kurikoma-kogen", 105, false),
                ("ichinoseki", 111, false), ("mizusawa-esashi", 116, false), ("kitakami", 120, false),
                ("shin-hanamaki", 123, false), ("morioka", 130, true), ("iwate-numakunai", 142, false),
                ("ninohe", 153, false), ("hachinohe", 163, false), ("shichinohe-towada", 175, false),
                ("shin-aomori", 190, true),
            ]),
            // Hokkaidō: Hayabusa Shin-Aomori–Shin-Hakodate-Hokuto about 1 h (JR Hokkaidō).
            make(.hokkaido, "Hayabusa", extra: 4, [
                ("shin-aomori", 0, true), ("okutsugaru-imabetsu", 15, false), ("kikonai", 45, false),
                ("shin-hakodate-hokuto", 60, true),
            ]),
            // Yamagata: Tsubasa Tokyo–Yamagata about 2 h 37 min, Shinjō about 3 h 23 min (JR East).
            make(.yamagata, "Tsubasa", extra: 2, [
                ("tokyo", 0, true), ("ueno", 6, true), ("omiya", 26, true), ("fukushima", 88, true),
                ("yonezawa", 124, true), ("takahata", 133, false), ("akayu", 138, true),
                ("kaminoyama-onsen", 148, true), ("yamagata", 157, true), ("tendo", 168, true),
                ("sakurambo-higashine", 174, true), ("murayama", 182, true), ("oishida", 190, false),
                ("shinjo", 203, true),
            ]),
            // Akita: Komachi Tokyo–Akita about 3 h 46 min (JR East).
            make(.akita, "Komachi", extra: 2, [
                ("tokyo", 0, true), ("ueno", 5, true), ("omiya", 24, true), ("sendai", 90, true),
                ("morioka", 130, true), ("shizukuishi", 148, false), ("tazawako", 163, true),
                ("kakunodate", 178, true), ("omagari", 192, true), ("akita", 226, true),
            ]),
            // Jōetsu: Toki Tokyo–Niigata about 1 h 46 min (JR East).
            make(.joetsu, "Toki", extra: 4, [
                ("tokyo", 0, true), ("ueno", 6, true), ("omiya", 25, true), ("kumagaya", 36, false),
                ("honjo-waseda", 41, false), ("takasaki", 47, false), ("jomo-kogen", 58, false),
                ("echigo-yuzawa", 70, false), ("urasa", 80, false), ("nagaoka", 89, true),
                ("tsubame-sanjo", 98, false), ("niigata", 106, true),
            ]),
            // Hokuriku: Kagayaki Tokyo–Kanazawa about 2 h 28 min, Tsuruga about 3 h 14 min (JR East/West).
            make(.hokuriku, "Kagayaki", extra: 4, [
                ("tokyo", 0, true), ("ueno", 6, true), ("omiya", 25, true), ("kumagaya", 37, false),
                ("honjo-waseda", 43, false), ("takasaki", 48, false), ("annaka-haruna", 54, false),
                ("karuizawa", 62, false), ("sakudaira", 69, false), ("ueda", 75, false), ("nagano", 79, true),
                ("iiyama", 90, false), ("joetsumyoko", 98, false), ("itoigawa", 110, false),
                ("kurobe-unazukionsen", 121, false), ("toyama", 127, true), ("shin-takaoka", 135, false),
                ("kanazawa", 148, true), ("komatsu", 159, false), ("kagaonsen", 164, false),
                ("awaraonsen", 170, false), ("fukui", 176, true), ("echizen-takefu", 184, false),
                ("tsuruga", 194, true),
            ]),
            // Yamanote: one loop about 61 min, 1-3 min between stations (JR East). Every train
            // stops everywhere; the catalog lists the loop from Tokyo via Ueno and Ikebukuro.
            make(.yamanote, "Yamanote", extra: 0, loop: 2, [
                ("tokyo", 0, true), ("kanda", 2, true), ("akihabara", 4, true), ("okachimachi", 5, true),
                ("ueno", 7, true), ("uguisudani", 9, true), ("nippori", 11, true), ("nishi-nippori", 12, true),
                ("tabata", 14, true), ("komagome", 16, true), ("sugamo", 18, true), ("otsuka", 20, true),
                ("ikebukuro", 23, true), ("mejiro", 25, true), ("takadanobaba", 27, true),
                ("shin-okubo", 29, true), ("shinjuku", 31, true), ("yoyogi", 33, true), ("harajuku", 35, true),
                ("shibuya", 37, true), ("ebisu", 40, true), ("meguro", 42, true), ("gotanda", 44, true),
                ("osaki", 46, true), ("shinagawa", 49, true), ("takanawa-gateway", 51, true),
                ("tamachi", 53, true), ("hamamatsucho", 55, true), ("shimbashi", 57, true),
                ("yurakucho", 59, true),
            ]),
            // Chūō Line (Rapid): Tokyo–Takao about 66 min (JR East). The catalog lists the main
            // stops; the train also stops at a few stations between them.
            make(.chuoRapid, "Rapid", extra: 0, [
                ("tokyo", 0, true), ("kanda", 2, true), ("ochanomizu", 4, true), ("yotsuya", 9, true),
                ("shinjuku", 14, true), ("nakano", 19, true), ("koenji", 21, true), ("asagaya", 23, true),
                ("ogikubo", 25, true), ("nishi-ogikubo", 27, true), ("kichijoji", 29, true),
                ("mitaka", 32, true), ("musashi-sakai", 35, true), ("kokubunji", 41, true),
                ("nishi-kokubunji", 43, true), ("tachikawa", 47, true), ("hachioji", 59, true),
                ("takao", 66, true),
            ]),
            // Tōkaidō Line (JR, local): Tokyo–Atami about 1 h 43 min (JR East). Main stops only.
            make(.tokaidoLine, "Local", extra: 0, [
                ("tokyo", 0, true), ("shimbashi", 3, true), ("shinagawa", 8, true), ("kawasaki", 17, true),
                ("yokohama", 25, true), ("totsuka", 35, true), ("ofuna", 41, true), ("fujisawa", 47, true),
                ("chigasaki", 54, true), ("hiratsuka", 60, true), ("odawara", 82, true), ("atami", 103, true),
            ]),
        ]
        return Dictionary(uniqueKeysWithValues: all.map { ($0.line, $0) })
    }()
}
