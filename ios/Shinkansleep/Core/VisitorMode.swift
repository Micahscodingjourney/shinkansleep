//
//  VisitorMode.swift
//  Shinkansleep — Core
//
//  Wave 3 (visitor, docs/WAVE3.md §5): visitor mode for people travelling in Japan.
//  - `VisitorSettings`: the switch (onboarding / Settings), the rail pass, English-first.
//  - `Romaji`: station names as they appear on station signs ("Kyoto", "Shin-Osaka"), with the
//    kanji kept beside them so the name can be matched with a board.
//  - `QuickTrip` + `VisitorTripExplainer`: the "Tokyo → Kyoto" quick trip on the visitor home,
//    explained in plain English. Every number in the text comes from code (`LineStops`,
//    `ConnectionOdds`, the live status); nothing here moves an alarm. The nap alarm the trip hands
//    off to is the wave 1 one (`NapPlanner`), which only ever rings before the stop.
//
//  Pure Foundation: compiles and is tested on Linux.
//

import Foundation

// MARK: - Settings

struct VisitorSettings: Codable, Sendable, Equatable {
    /// Visitor mode on: visitor home card, pass labels, offline pack.
    var isOn = false
    /// The rail pass the visitor holds.
    var pass: JRPassKind = .none
    /// Show the app in English even when the phone's language is Japanese.
    var englishFirst = true

    /// UserDefaults key of the encoded settings.
    static let defaultsKey = "visitor.settings"
    /// Plain Bool mirror read on hot paths (`AppLanguage.isJapanese`).
    static let forcesEnglishKey = "visitor.forcesEnglish"

    /// True when the UI should be English regardless of the phone's language.
    var forcesEnglish: Bool { isOn && englishFirst }

    /// True when route suggestions should carry pass labels.
    var showsPassLabels: Bool { isOn && pass.hasPass }

    init(isOn: Bool = false, pass: JRPassKind = .none, englishFirst: Bool = true) {
        self.isOn = isOn
        self.pass = pass
        self.englishFirst = englishFirst
    }

    enum CodingKeys: String, CodingKey { case isOn, pass, englishFirst }

    /// Missing or unknown fields fall back to the defaults (settings from a newer app still load).
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isOn = (try? c.decodeIfPresent(Bool.self, forKey: .isOn)) ?? false
        pass = (try? c.decodeIfPresent(String.self, forKey: .pass)).flatMap(JRPassKind.init(rawValue:)) ?? JRPassKind.none
        englishFirst = (try? c.decodeIfPresent(Bool.self, forKey: .englishFirst)) ?? true
    }

    static func load(from defaults: UserDefaults) -> VisitorSettings {
        guard let data = defaults.data(forKey: defaultsKey),
              let settings = try? JSONDecoder().decode(VisitorSettings.self, from: data) else { return VisitorSettings() }
        return settings
    }

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
        defaults.set(forcesEnglish, forKey: Self.forcesEnglishKey)
    }
}

enum VisitorMode {
    /// True when visitor mode wants English (read by `AppLanguage.isJapanese`). Cheap: one Bool.
    static func forcesEnglish(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: VisitorSettings.forcesEnglishKey)
    }

    /// Lines in the offline pack when the visitor has no plans yet: every Shinkansen, the JR lines
    /// visitors ride most (Yamanote, Chūō, Keihin-Tōhoku, the airport links) and the subway lines
    /// through the sights (Ginza for Asakusa/Ueno, Hibiya, Marunouchi, Ōedo, Asakusa for Haneda/Narita).
    static let defaultPackLines: [ShinkansenLine] = LineCategory.shinkansen.lines + [
        .yamanote, .chuoRapid, .keihinTohoku, .tokaidoLine, .tokyoMonorail, .sobuRapid,
        .metroGinza, .metroHibiya, .metroMarunouchi, .toeiOedo, .toeiAsakusa, .keikyuMain,
    ]

    /// The default lines plus every line in the user's plans, in `ShinkansenLine` order.
    static func packLines(plans: [TrainPlan]) -> [ShinkansenLine] {
        var wanted = Set(defaultPackLines)
        for plan in plans {
            wanted.insert(plan.line)
            for leg in plan.transfers { wanted.insert(leg.line) }
        }
        return ShinkansenLine.allCases.filter { wanted.contains($0) }
    }
}

// MARK: - Romaji station names

enum Romaji {
    /// Macrons folded the way most station signs and ticket machines spell names:
    /// "Shin-Ōsaka" → "Shin-Osaka", "Kyōto" → "Kyoto", "Ōmiya" → "Omiya".
    static func plain(_ text: String) -> String {
        let map: [Character: String] = [
            "ā": "a", "ē": "e", "ī": "i", "ō": "o", "ū": "u",
            "Ā": "A", "Ē": "E", "Ī": "I", "Ō": "O", "Ū": "U",
            "â": "a", "ê": "e", "î": "i", "ô": "o", "û": "u",
            "Â": "A", "Ê": "E", "Î": "I", "Ô": "O", "Û": "U",
        ]
        var out = ""
        out.reserveCapacity(text.count)
        for character in text {
            if let replacement = map[character] { out += replacement } else { out.append(character) }
        }
        return out
    }

    /// Romaji name of a catalog station ("Shin-Osaka"); the id itself when unknown.
    static func name(stationID: String) -> String {
        guard let station = StationCatalog.station(id: stationID) else { return stationID }
        return plain(station.nameEn)
    }

    /// "Kyoto (京都)": romaji first, kanji to match the station boards.
    static func label(_ station: ShinkansenStation, withKanji: Bool = true) -> String {
        withKanji ? "\(plain(station.nameEn)) (\(station.nameJa))" : plain(station.nameEn)
    }

    /// Line name for visitors: "Tokaido Shinkansen", "Yamanote Line".
    static func lineName(_ line: ShinkansenLine) -> String { plain(line.fullName) }
}

// MARK: - Quick trip

/// A ready-made trip on the visitor home.
struct QuickTrip: Sendable, Equatable, Identifiable {
    var id: String { "\(from)-\(to)" }
    /// Station slugs.
    var from: String
    var to: String
    var line: ShinkansenLine
    /// Fastest train (may need an extra ticket with a pass).
    var fastService: String
    /// Fastest train a pass covers.
    var passService: String
    /// Typical minutes of `passService` between the two stations.
    var passServiceMinutes: Int
    /// Platforms at the boarding station, for the plain-English steps (nil: not shown).
    var boardingPlatforms: String?

    /// Tokyo → Kyoto on the Tōkaidō Shinkansen. Nozomi minutes come from `LineStops` (131);
    /// a Hikari typically takes about 2 h 40 (JR Central timetable; it makes a few more stops than
    /// the Nozomi, which ones depends on the train), so 160 min. Tōkaidō Shinkansen trains leave Tokyo from platforms 14-19.
    static let tokyoKyoto = QuickTrip(from: "tokyo", to: "kyoto", line: .tokaido, fastService: "Nozomi",
                                      passService: "Hikari", passServiceMinutes: 160, boardingPlatforms: "14-19")

    /// The fastest train's ride (`LineStops`, `.fastest`), the one the nap alarm counts stops on.
    /// Counting the Nozomi's few stops is the safe choice: a Hikari makes more, so the nap alarm
    /// sees "arrived" early rather than late.
    var napRoute: NapRoute? { LineStops.route(line: line, from: from, to: to, service: .fastest) }

    /// Fastest train's scheduled minutes, nil when the timetable doesn't have the stations.
    var fastServiceMinutes: Int? { napRoute.map { Int($0.totalMinutes.rounded()) } }

    /// The train to suggest for this pass: the covered one with a pass, the fastest without.
    func suggestedService(pass: JRPassKind) -> String { pass.hasPass ? passService : fastService }

    /// Ride minutes of the suggested train.
    func suggestedMinutes(pass: JRPassKind) -> Int? { pass.hasPass ? passServiceMinutes : fastServiceMinutes }

    var fromName: String { Romaji.name(stationID: from) }
    var toName: String { Romaji.name(stationID: to) }
}

// MARK: - Plain-English explanation

/// The facts the explanation is built from. All numbers come from code.
struct QuickTripFacts: Sendable, Equatable {
    var trip: QuickTrip
    var pass: JRPassKind
    /// Odds of reaching the destination within `lateToleranceMinutes` of the timetable
    /// (`ConnectionOdds` on the line's delay distribution); nil when not computed.
    var pOnTime: Double?
    /// Where those odds came from: "live", "model", "prior" or "fallback".
    var oddsSource: String?
    /// Minutes counted as "on time".
    var lateToleranceMinutes: Int = 10
    /// The line's live status, nil when unknown.
    var status: LineStatus?
    /// True when the phone is offline.
    var isOffline: Bool = false
    /// Nap alarm warning before the stop.
    var napMarginMinutes: Int = NapPlanner.defaultMarginMinutes
}

enum VisitorTripExplainer {
    /// "2 h 11 min", "45 min".
    static func duration(_ minutes: Int) -> String {
        let m = max(0, minutes)
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min"
    }

    /// "about 9 in 10" (rounded down, so never rosier than the number), "nearly all", "about 1 in 10".
    static func oddsPhrase(_ p: Double) -> String {
        let clamped = min(1, max(0, p.isFinite ? p : 0))
        if clamped >= 0.98 { return "nearly all" }
        let tenths = Int((clamped * 10).rounded(.down))
        if tenths <= 0 { return "fewer than 1 in 10" }
        return "about \(tenths) in 10"
    }

    /// The steps, in order: which train, how reliable, what's happening now, the nap, getting off.
    static func steps(_ facts: QuickTripFacts) -> [String] {
        let trip = facts.trip
        var steps: [String] = []

        // 1. Which train.
        let fast = trip.fastServiceMinutes
        if facts.pass.hasPass {
            var sentence = "Take a \(trip.passService) from \(trip.fromName) to \(trip.toName): your pass covers it and it takes about \(duration(trip.passServiceMinutes))."
            if let fast {
                sentence += " The \(trip.fastService) is quicker (about \(duration(fast))) but needs an extra ticket."
            }
            steps.append(sentence)
        } else if let fast {
            steps.append("Take a \(trip.fastService) from \(trip.fromName) to \(trip.toName): it's the fastest, about \(duration(fast)). Buy a ticket at a machine, a ticket office or online.")
        } else {
            steps.append("Take a \(trip.line.fullName) train from \(trip.fromName) to \(trip.toName).")
        }
        if let platforms = trip.boardingPlatforms {
            steps.append("At \(trip.fromName), \(Romaji.lineName(trip.line)) trains leave from platforms \(platforms).")
        }

        // 2. How reliable (odds from code).
        if let p = facts.pOnTime {
            let basis: String
            switch facts.oddsSource {
            case "live": basis = "with today's delays"
            case "model", "prior": basis = "based on recent delays"
            default: basis = "a rough guess, as we have no fresh data"
            }
            steps.append("\(oddsPhrase(p).capitalizedFirst) trains at this time reach \(trip.toName) within \(facts.lateToleranceMinutes) min of the timetable (\(basis)).")
        }

        // 3. Right now.
        let lineName = Romaji.lineName(trip.line)
        if facts.isOffline {
            steps.append("You're offline, so we can't see live delays. Check the departure boards at the station.")
        } else if let status = facts.status {
            switch status.kind {
            case .delayed:
                if let minutes = status.delayMinutes, minutes > 0 {
                    steps.append("Right now the \(lineName) is running about \(minutes) min late.")
                } else {
                    steps.append("Right now the \(lineName) has delays.")
                }
            case .suspended:
                steps.append("Right now the \(lineName) is suspended. Check the departure boards before you go.")
            case .normal:
                steps.append("Right now the \(lineName) is running normally.")
            case .notice, .unknown:
                break
            }
        }

        // 4. The nap alarm.
        steps.append("Once the train is moving, tap “Nap until \(trip.toName)”. Your iPhone follows the train and wakes you about \(facts.napMarginMinutes) min before \(trip.toName), earlier if it's unsure. It works offline and never changes your morning alarm.")

        // 5. Getting off.
        steps.append("Trains stop at \(trip.toName) for only about a minute, so have your bags ready when the alarm rings.")
        return steps
    }
}

private extension String {
    var capitalizedFirst: String {
        guard let first else { return self }
        return first.uppercased() + dropFirst()
    }
}
