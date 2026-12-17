//
//  LineSuggesterJapanese.swift
//  Shinkansleep — Core
//
//  Japanese for `LineSuggester`'s reasons and notes (docs/WAVE1.md §7 F5). The suggester
//  builds its English sentences from a small, fixed set of patterns; each pattern maps to one
//  Japanese sentence with the line, station and train names swapped for their Japanese names.
//  A sentence that doesn't match a known pattern (or names something we can't map) stays in
//  English, so a new English reason never turns into a broken Japanese one; a test walks the
//  station catalog to make sure every reason it produces today is covered.
//
//  Pure Foundation: tested on Linux.
//

import Foundation

enum LineSuggesterJapanese {
    /// The suggestion with its reason and note in Japanese where a pattern matches.
    static func translated(_ suggestion: LineSuggestion) -> LineSuggestion {
        var copy = suggestion
        copy.reason = translate(suggestion.reason) ?? suggestion.reason
        copy.note = suggestion.note.map { translate($0) ?? $0 }
        return copy
    }

    /// Japanese for one English sentence from `LineSuggester`, or nil when it isn't covered.
    static func translate(_ english: String) -> String? {
        for rule in rules {
            guard let match = GroundingText.matches(rule.pattern, in: english).first else { continue }
            let groups = match.groups
            return rule.build(groups)
        }
        return nil
    }

    // MARK: Rules

    private struct Rule: Sendable {
        var pattern: String
        var build: @Sendable ([String?]) -> String?
    }

    private static let rules: [Rule] = [
        Rule(pattern: #"^Shinkansen don't run between midnight and 5 a\.m\., so double-check that departure time\.$"#) { _ in
            "新幹線は0時から5時までは走っていません。出発時刻をもう一度確かめてください。"
        },
        Rule(pattern: #"^(.+) is only on the (.+)\.$"#) { g in
            guard let station = stationJa(g, 0), let line = lineJa(g, 1) else { return nil }
            return "\(station)を通るのは\(line)だけです。"
        },
        Rule(pattern: #"^Trains on the (.+) lines( \(and more\))? leave from (.+)\. Add where you're going and I'll be sure\.$"#) { g in
            guard let names = g[safe: 0] ?? nil, let station = stationJa(g, 2) else { return nil }
            let parts = names.components(separatedBy: ", ").flatMap { $0.components(separatedBy: " and ") }
            let lines = parts.map { lineName($0) }
            guard !lines.isEmpty, lines.allSatisfy({ $0 != nil }) else { return nil }
            let more = (g[safe: 1] ?? nil) != nil ? "など" : ""
            return "\(station)からは\(lines.compactMap { $0 }.joined(separator: "・"))\(more)が出ています。行き先を入れると確実に選べます。"
        },
        Rule(pattern: #"^The (.+) also stops at (.+)\.$"#) { g in
            guard let line = lineJa(g, 0), let station = stationJa(g, 1) else { return nil }
            return "\(line)も\(station)に停まります。"
        },
        Rule(pattern: #"^(.+) trains for the (.+) also stop here\.$"#) { g in
            guard let line = lineJa(g, 1) else { return nil }
            if let train = trainsJa(g, 0) { return "\(line)の\(train)もここに停まります。" }
            return "\(line)の列車もここに停まります。"
        },
        Rule(pattern: #"^The (.+) runs straight from (.+) to (.+)\.$"#) { g in
            guard let line = lineJa(g, 0), let from = stationJa(g, 1), let to = stationJa(g, 2) else { return nil }
            return "\(line)なら\(from)から\(to)まで乗り換えなしで行けます。"
        },
        Rule(pattern: #"^Some (.+) trains on the (.+) make this trip too\.$"#) { g in
            guard let line = lineJa(g, 1) else { return nil }
            if let train = trainsJa(g, 0) { return "\(line)の\(train)にも、この区間を走る列車があります。" }
            return "\(line)にも、この区間を走る列車があります。"
        },
        Rule(pattern: #"^The (.+) makes this trip too\.$"#) { g in
            guard let line = lineJa(g, 0) else { return nil }
            return "\(line)でもこの区間を移動できます。"
        },
        Rule(pattern: #"^(.+) trains run through onto the (.+), but your alarm follows the (.+) you board at (.+)\.$"#) { g in
            guard let through = trainsJa(g, 0), let next = lineJa(g, 1), let first = lineJa(g, 2), let from = stationJa(g, 3) else {
                return nil
            }
            return "\(through)は\(next)に直通しますが、アラームは\(from)から乗る\(first)に合わせます。"
        },
        Rule(pattern: #"^You'll change to the (.+) on the way; the (.+) leg is the one your alarm follows\.$"#) { g in
            guard let next = lineJa(g, 0), let first = lineJa(g, 1) else { return nil }
            return "途中で\(next)に乗り換えます。アラームは\(first)の区間に合わせます。"
        },
        Rule(pattern: #"^You'll change to the (.+) at (.+); the (.+) leg is the one your alarm follows\.$"#) { g in
            guard let next = lineJa(g, 0), let transfer = stationJa(g, 1), let first = lineJa(g, 2) else { return nil }
            return "\(transfer)で\(next)に乗り換えます。アラームは\(first)の区間に合わせます。"
        },
        Rule(pattern: #"^(.+) is on the (.+), if you'd rather follow that leg\.$"#) { g in
            guard let to = stationJa(g, 0), let line = lineJa(g, 1) else { return nil }
            return "\(to)は\(line)の駅です。そちらの区間に合わせることもできます。"
        },
        Rule(pattern: #"^The Kamome to (.+) leaves from Takeo-Onsen, where the Relay Kamome from Hakata connects\.$"#) { g in
            guard let to = stationJa(g, 0) else { return nil }
            return "\(to)へのかもめは武雄温泉から出ます。博多からのリレーかもめが武雄温泉で接続します。"
        },
        Rule(pattern: #"^Your trip starts on the (.+) from (.+)\.$"#) { g in
            guard let line = lineJa(g, 0), let from = stationJa(g, 1) else { return nil }
            return "\(from)から\(line)で出発します。"
        },
        Rule(pattern: #"^You'll board the Kamome at (.+), then change to the Relay Kamome at Takeo-Onsen\.$"#) { g in
            guard let from = stationJa(g, 0) else { return nil }
            return "\(from)でかもめに乗り、武雄温泉でリレーかもめに乗り換えます。"
        },
    ]

    // MARK: Names

    /// English line names as the suggester writes them (full name, "Tōhoku line", short name).
    private static let linesByEnglishName: [String: ShinkansenLine] = {
        var map: [String: ShinkansenLine] = [:]
        for line in ShinkansenLine.allCases where map[line.fullName] == nil { map[line.fullName] = line }
        for line in ShinkansenLine.allCases where map[LineSuggester.lineWord(line)] == nil {
            map[LineSuggester.lineWord(line)] = line
        }
        for line in ShinkansenLine.allCases where map[line.englishName] == nil { map[line.englishName] = line }
        return map
    }()

    private static let stationsByEnglishName: [String: String] = {
        var map: [String: String] = [:]
        for station in StationCatalog.all where map[station.nameEn] == nil { map[station.nameEn] = station.nameJa }
        return map
    }()

    /// "東北新幹線", "山手線".
    static func lineName(_ english: String) -> String? {
        linesByEnglishName[english]?.japaneseFullName
    }

    static func stationName(_ english: String) -> String? {
        stationsByEnglishName[english]
    }

    /// "Nozomi and Hikari" → "のぞみ・ひかり"; nil when any name isn't a known service.
    static func trainNames(_ english: String) -> String? {
        let names = english.components(separatedBy: " and ").flatMap { $0.components(separatedBy: ", ") }
        let japanese = names.map { name in
            TicketTextParser.services.first { $0.english == name }?.japanese
        }
        guard !japanese.isEmpty, japanese.allSatisfy({ $0 != nil }) else { return nil }
        return japanese.compactMap { $0 }.joined(separator: "・")
    }

    private static func lineJa(_ groups: [String?], _ index: Int) -> String? {
        (groups[safe: index] ?? nil).flatMap(lineName)
    }

    private static func stationJa(_ groups: [String?], _ index: Int) -> String? {
        (groups[safe: index] ?? nil).flatMap(stationName)
    }

    private static func trainsJa(_ groups: [String?], _ index: Int) -> String? {
        (groups[safe: index] ?? nil).flatMap(trainNames)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
