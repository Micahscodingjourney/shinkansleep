//
//  JRPass.swift
//  Shinkansleep — Core
//
//  Wave 3 (visitor, docs/WAVE3.md §5): which trains the nationwide Japan Rail Pass covers, so
//  route suggestions can say "Covered by your pass" or "Extra ticket needed".
//
//  Rules as of 2026-12 (`JRPass.rulesAsOf`), from:
//  - Japan Rail Pass official site (JR Group), "About the pass" / "Where can I use it":
//    https://japanrailpass.net/en/ — valid on all JR Group (JR Hokkaido, JR East, JR Central,
//    JR West, JR Shikoku, JR Kyushu) Shinkansen, limited express, rapid and local trains, and on
//    the Tokyo Monorail (Hamamatsuchō – Haneda Airport). Not valid on subways, private railways
//    or (with a few pass-through exceptions far from Tokyo, e.g. parts of Aoimori Railway, IR
//    Ishikawa and Ainokaze Toyama) the third-sector lines that replaced JR track.
//  - JR Group press release on the pass revision effective 2023-10-01 (prices raised; Nozomi and
//    Mizuho allowed for the first time **with a separately bought supplementary ticket**, the
//    "Nozomi/Mizuho special ticket"; before that pass holders could not ride them at all).
//    Mirrored on JR Central's English site https://global.jr-central.co.jp/en/ and JR West's
//    https://www.westjr.co.jp/global/en/ ("Japan Rail Pass holders").
//  - All-reserved services (no unreserved cars): Hayabusa, Hayate, Komachi, Kagayaki (JR East /
//    JR Hokkaido service guides, https://www.jreast.co.jp/multi/en/). The pass covers them, but you
//    need a seat reservation first; reservations are free with the pass. JR East has been moving
//    the Tsubasa to all-reserved too, so it is treated the same way: a free reservation is the
//    safe advice either way.
//  - Gran Class (Tōhoku/Hokkaidō/Hokuriku top class) is never covered, not even by the Green pass.
//  - Through services: Saikyō Line trains that continue onto the Sōtetsu line (via Hazawa
//    yokohama-kokudai) and Jōban Local trains that continue onto the Tokyo Metro Chiyoda line
//    (from Ayase) leave JR track: that part needs a normal ticket or an IC card.
//
//  This is travel advice, not a fare engine: no prices (they change and we can't check them
//  here). Nothing here touches an alarm. Pure Foundation: compiles and is tested on Linux.
//

import Foundation

/// Which pass the visitor holds.
enum JRPassKind: String, Codable, CaseIterable, Sendable, Identifiable {
    /// No pass: no pass labels anywhere.
    case none
    /// Nationwide Japan Rail Pass, ordinary cars.
    case ordinary
    /// Nationwide Japan Rail Pass, Green (first-class) cars.
    case green

    var id: String { rawValue }

    var hasPass: Bool { self != .none }

    /// Picker label (English key; the String Catalog may translate it).
    var label: String {
        switch self {
        case .none: "No rail pass"
        case .ordinary: "JR Pass (Ordinary)"
        case .green: "JR Pass (Green)"
        }
    }
}

/// What the pass means for one train or line.
enum PassVerdict: String, Codable, Sendable, Equatable, CaseIterable {
    /// Ride with the pass, nothing else to do.
    case covered
    /// Covered, but every seat is reserved: get a (free) seat reservation first.
    case coveredReserveSeat
    /// The pass covers the base fare; buy a supplementary ticket too (Nozomi, Mizuho).
    case extraTicket
    /// Not a JR line: pay as usual (IC card such as Suica/PASMO, or a ticket).
    case notCovered

    /// True when the pass alone (plus a free reservation) is enough.
    var isCovered: Bool { self == .covered || self == .coveredReserveSeat }

    /// The label on route suggestions.
    var label: String { isCovered ? "Covered by your pass" : "Extra ticket needed" }

    /// SF Symbol for the badge.
    var symbol: String { isCovered ? "checkmark.seal.fill" : "ticket.fill" }

    /// Worse verdicts sort later.
    var rank: Int {
        switch self {
        case .covered: 0
        case .coveredReserveSeat: 1
        case .extraTicket: 2
        case .notCovered: 3
        }
    }
}

/// The pass verdict for one train (or a line when no train is named), with a plain-English why.
struct PassCheck: Sendable, Equatable {
    var line: ShinkansenLine
    /// Service name ("Nozomi"), nil for the line as a whole.
    var service: String?
    var verdict: PassVerdict
    /// One sentence, e.g. "The Nozomi needs an extra ticket on top of the pass."
    var why: String
}

/// What a pass holder should know about a whole line.
struct PassLineAdvice: Sendable, Equatable {
    var line: ShinkansenLine
    /// The best a pass holder can do on this line (covered if any covered train runs).
    var verdict: PassVerdict
    /// Named services the pass covers ("Hikari", "Kodama"), fastest first. Empty for commuter lines.
    var coveredServices: [String]
    /// Named services that need a supplementary ticket ("Nozomi").
    var extraTicketServices: [String]
    /// Named services that need a free seat reservation.
    var reserveSeatServices: [String]
    /// One or two plain-English sentences.
    var summary: String
}

enum JRPass {
    /// When these rules were last checked against the sources above.
    static let rulesAsOf = "2026-12"

    /// Services that need the Nozomi/Mizuho supplementary ticket (since 2023-10-01).
    static let supplementServices: Set<String> = ["Nozomi", "Mizuho"]

    /// Covered services with no unreserved cars.
    static let allReservedServices: Set<String> = ["Hayabusa", "Hayate", "Komachi", "Kagayaki", "Tsubasa"]

    /// True for lines run by a JR Group company, plus the Tokyo Monorail (JR East group, pass valid).
    static func isCoveredOperator(_ line: ShinkansenLine) -> Bool {
        switch line.category {
        case .shinkansen, .jrEast: true // .jrEast includes the Tokyo Monorail
        case .subway, .privateRail: false
        }
    }

    /// The verdict for `service` on `line` (nil: the line in general, see `advice(for:)`).
    static func check(line: ShinkansenLine, service: String? = nil) -> PassCheck {
        guard isCoveredOperator(line) else {
            let why = line.category == .subway
                ? "Subways aren't JR, so the pass doesn't cover the \(line.fullName). Use an IC card (Suica or PASMO) or buy a ticket."
                : "The \(line.fullName) is a private railway, not JR, so the pass doesn't cover it. Use an IC card (Suica or PASMO) or buy a ticket."
            return PassCheck(line: line, service: service, verdict: .notCovered, why: why)
        }
        guard let service = canonicalService(service) else {
            let lineAdvice = Self.advice(for: line)
            return PassCheck(line: line, service: nil, verdict: lineAdvice.verdict, why: lineAdvice.summary)
        }
        if supplementServices.contains(service) {
            return PassCheck(line: line, service: service, verdict: .extraTicket,
                             why: "The \(service) needs an extra ticket (the Nozomi/Mizuho supplement) on top of the pass.")
        }
        if allReservedServices.contains(service) {
            return PassCheck(line: line, service: service, verdict: .coveredReserveSeat,
                             why: "The pass covers the \(service). Every seat is reserved, so book a seat first: it's free with the pass.")
        }
        return PassCheck(line: line, service: service, verdict: .covered,
                         why: "The pass covers the \(service).")
    }

    /// What a pass holder should know about `line`.
    static func advice(for line: ShinkansenLine) -> PassLineAdvice {
        guard isCoveredOperator(line) else {
            let notCovered = Self.check(line: line, service: "")
            return PassLineAdvice(line: line, verdict: .notCovered, coveredServices: [], extraTicketServices: [],
                                  reserveSeatServices: [], summary: notCovered.why)
        }
        let services = LineSuggester.typicalTrains(for: line)
        guard !services.isEmpty else {
            return PassLineAdvice(line: line, verdict: .covered, coveredServices: [], extraTicketServices: [],
                                  reserveSeatServices: [], summary: commuterSummary(line))
        }
        let extra = services.filter { supplementServices.contains($0) }
        let covered = services.filter { !supplementServices.contains($0) }
        let reserve = covered.filter { allReservedServices.contains($0) }
        let verdict: PassVerdict
        if covered.isEmpty {
            verdict = .extraTicket
        } else if covered.allSatisfy({ allReservedServices.contains($0) }) {
            verdict = .coveredReserveSeat
        } else {
            verdict = .covered
        }

        var sentences: [String] = []
        if !covered.isEmpty {
            sentences.append("The pass covers the \(listed(covered)).")
        }
        if !extra.isEmpty {
            let need = extra.count == 1 ? "needs" : "need"
            sentences.append("The \(listed(extra)) \(need) an extra ticket on top of the pass.")
        }
        if !reserve.isEmpty {
            let are = reserve.count == 1 ? "is" : "are"
            sentences.append("The \(listed(reserve)) \(are) all-reserved: book a seat first, it's free with the pass.")
        }
        return PassLineAdvice(line: line, verdict: verdict, coveredServices: covered, extraTicketServices: extra,
                              reserveSeatServices: reserve, summary: sentences.joined(separator: " "))
    }

    /// The worst verdict over a trip's lines (a trip is only "covered" when every leg is).
    static func verdict(for lines: [ShinkansenLine]) -> PassVerdict {
        lines.map { advice(for: $0).verdict }.max { $0.rank < $1.rank } ?? .covered
    }

    /// The lines of a plan: first leg, then transfers.
    static func verdict(for plan: TrainPlan) -> PassVerdict {
        verdict(for: [plan.line] + plan.transfers.map(\.line))
    }

    // MARK: Helpers

    /// "nozomi", "Nozomi 225", "のぞみ" → "Nozomi". Unknown text is returned capitalised; empty → nil.
    static func canonicalService(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let japanese: [String: String] = [
            "のぞみ": "Nozomi", "みずほ": "Mizuho", "ひかり": "Hikari", "こだま": "Kodama", "さくら": "Sakura",
            "つばめ": "Tsubame", "はやぶさ": "Hayabusa", "はやて": "Hayate", "やまびこ": "Yamabiko",
            "なすの": "Nasuno", "こまち": "Komachi", "つばさ": "Tsubasa", "とき": "Toki", "たにがわ": "Tanigawa",
            "かがやき": "Kagayaki", "はくたか": "Hakutaka", "あさま": "Asama", "つるぎ": "Tsurugi", "かもめ": "Kamome",
        ]
        for (kana, name) in japanese where trimmed.hasPrefix(kana) { return name }
        let word = trimmed.split(whereSeparator: { $0 == " " || $0.isNumber }).first.map(String.init) ?? trimmed
        guard let first = word.first else { return nil }
        return first.uppercased() + word.dropFirst().lowercased()
    }

    private static func commuterSummary(_ line: ShinkansenLine) -> String {
        switch line {
        case .tokyoMonorail:
            "The pass covers the Tokyo Monorail between Hamamatsuchō and Haneda Airport."
        case .saikyo:
            "The pass covers the Saikyō Line. Trains that continue onto the Sōtetsu line leave JR there: that part needs a normal ticket."
        case .jobanLocal:
            "The pass covers the Jōban Local line on JR track. Trains that run on into the Chiyoda subway line need a normal ticket for that part."
        case .tokaidoLine, .yokosuka, .sobuRapid, .shonanShinjuku, .uenoTokyo, .utsunomiya, .takasaki,
             .jobanRapid, .chuoRapid:
            "The pass covers the \(line.fullName). Its Green (first-class) cars need a Green pass."
        default:
            "The pass covers the \(line.fullName)."
        }
    }

    /// "A", "A and B", "A, B and C".
    static func listed(_ items: [String]) -> String {
        switch items.count {
        case 0: ""
        case 1: items[0]
        default: items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
        }
    }
}
