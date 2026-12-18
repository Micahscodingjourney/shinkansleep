//
//  Models.swift
//  Shinkansleep — Core
//
//  Shared domain model. This file is the Swift side of the contract in
//  docs/ARCHITECTURE.md ("Shared domain model"). Do not redefine these types
//  elsewhere. Core is pure Foundation: no SwiftUI/UIKit (colors are hex strings).
//

import Foundation

// MARK: - ShinkansenLine

/// A line the app can follow. Raw values are the line ids used by the backend API
/// (backend/src/types.ts `LINES`).
///
/// The app started with the Shinkansen only, hence the type name. It now also covers the
/// Tokyo-area JR East lines (Yamanote, Keihin-Tōhoku, Saikyō, Shōnan-Shinjuku, …), the
/// Tokyo Metro and Toei subway, and the private lines between Yokohama and Tokyo. Old saved
/// plans still decode because the Shinkansen raw values never changed.
enum ShinkansenLine: String, Codable, CaseIterable, Sendable {
    // Shinkansen
    case tokaido, sanyo, kyushu, tohoku, yamagata, akita, joetsu, hokuriku, hokkaido, nishiKyushu
    // JR East, Tokyo area
    case yamanote, keihinTohoku, saikyo, shonanShinjuku, uenoTokyo, tokaidoLine, yokosuka
    case chuoRapid, chuoSobuLocal, sobuRapid, keiyo, musashino, nambu, yokohamaLine
    case jobanRapid, jobanLocal, utsunomiya, takasaki, tokyoMonorail
    // Tokyo Metro + Toei
    case metroGinza, metroMarunouchi, metroHibiya, metroTozai, metroChiyoda, metroYurakucho
    case metroHanzomon, metroNamboku, metroFukutoshin
    case toeiAsakusa, toeiMita, toeiShinjuku, toeiOedo
    // Private lines between Yokohama and Tokyo
    case tokyuToyoko, tokyuMeguro, tokyuDenEnToshi, keikyuMain, minatomirai, sotetsuMain, yokohamaBlue
}

/// Any line the app follows (the enum kept its first name).
typealias RailLine = ShinkansenLine

extension ShinkansenLine: Identifiable {
    var id: String { rawValue }
}

/// How lines are grouped in pickers.
enum LineCategory: String, CaseIterable, Sendable, Identifiable {
    case shinkansen, jrEast, subway, privateRail

    var id: String { rawValue }

    var title: String {
        switch self {
        case .shinkansen: "Shinkansen"
        case .jrEast: "JR Tokyo area"
        case .subway: "Tokyo Metro & Toei"
        case .privateRail: "Yokohama ⇄ Tokyo private lines"
        }
    }

    /// Segmented-control label.
    var shortTitle: String {
        switch self {
        case .shinkansen: "Shinkansen"
        case .jrEast: "JR"
        case .subway: "Subway"
        case .privateRail: "Private"
        }
    }

    /// Lines in this group, in picker order.
    var lines: [ShinkansenLine] { ShinkansenLine.allCases.filter { $0.category == self } }
}

extension ShinkansenLine {
    var category: LineCategory {
        switch self {
        case .tokaido, .sanyo, .kyushu, .tohoku, .yamagata, .akita, .joetsu, .hokuriku, .hokkaido, .nishiKyushu:
            .shinkansen
        case .yamanote, .keihinTohoku, .saikyo, .shonanShinjuku, .uenoTokyo, .tokaidoLine, .yokosuka,
             .chuoRapid, .chuoSobuLocal, .sobuRapid, .keiyo, .musashino, .nambu, .yokohamaLine,
             .jobanRapid, .jobanLocal, .utsunomiya, .takasaki, .tokyoMonorail:
            .jrEast
        case .metroGinza, .metroMarunouchi, .metroHibiya, .metroTozai, .metroChiyoda, .metroYurakucho,
             .metroHanzomon, .metroNamboku, .metroFukutoshin, .toeiAsakusa, .toeiMita, .toeiShinjuku, .toeiOedo:
            .subway
        case .tokyuToyoko, .tokyuMeguro, .tokyuDenEnToshi, .keikyuMain, .minatomirai, .sotetsuMain, .yokohamaBlue:
            .privateRail
        }
    }

    var isShinkansen: Bool { category == .shinkansen }

    /// The line's letter code as shown on station signs (JY, G, TY…); nil when it has none.
    var lineCode: String? {
        switch self {
        case .tokaido, .sanyo, .kyushu, .tohoku, .yamagata, .akita, .joetsu, .hokuriku, .hokkaido, .nishiKyushu,
             .uenoTokyo:
            nil
        case .yamanote: "JY"
        case .keihinTohoku: "JK"
        case .saikyo: "JA"
        case .shonanShinjuku: "JS"
        case .tokaidoLine: "JT"
        case .yokosuka, .sobuRapid: "JO"
        case .chuoRapid: "JC"
        case .chuoSobuLocal: "JB"
        case .keiyo: "JE"
        case .musashino: "JM"
        case .nambu: "JN"
        case .yokohamaLine: "JH"
        case .jobanRapid: "JJ"
        case .jobanLocal: "JL"
        case .utsunomiya, .takasaki: "JU"
        case .tokyoMonorail: "MO"
        case .metroGinza: "G"
        case .metroMarunouchi: "M"
        case .metroHibiya: "H"
        case .metroTozai: "T"
        case .metroChiyoda: "C"
        case .metroYurakucho: "Y"
        case .metroHanzomon: "Z"
        case .metroNamboku: "N"
        case .metroFukutoshin: "F"
        case .toeiAsakusa: "A"
        case .toeiMita: "I"
        case .toeiShinjuku: "S"
        case .toeiOedo: "E"
        case .tokyuToyoko: "TY"
        case .tokyuMeguro: "MG"
        case .tokyuDenEnToshi: "DT"
        case .keikyuMain: "KK"
        case .minatomirai: "MM"
        case .sotetsuMain: "SO"
        case .yokohamaBlue: "B"
        }
    }

    /// Short romanized name, e.g. "Tōhoku" or "Yamanote". Shinkansen names leave out
    /// "Shinkansen"; commuter names leave out "Line" (except the JR Tōkaidō Line, so it
    /// can't be mistaken for the Shinkansen). Use `fullName` in sentences.
    var englishName: String {
        switch self {
        case .tokaido: "Tōkaidō"
        case .sanyo: "San'yō"
        case .kyushu: "Kyūshū"
        case .tohoku: "Tōhoku"
        case .yamagata: "Yamagata"
        case .akita: "Akita"
        case .joetsu: "Jōetsu"
        case .hokuriku: "Hokuriku"
        case .hokkaido: "Hokkaidō"
        case .nishiKyushu: "Nishi-Kyūshū"
        case .yamanote: "Yamanote"
        case .keihinTohoku: "Keihin-Tōhoku"
        case .saikyo: "Saikyō"
        case .shonanShinjuku: "Shōnan-Shinjuku"
        case .uenoTokyo: "Ueno-Tōkyō"
        case .tokaidoLine: "Tōkaidō Line"
        case .yokosuka: "Yokosuka"
        case .chuoRapid: "Chūō Rapid"
        case .chuoSobuLocal: "Chūō-Sōbu Local"
        case .sobuRapid: "Sōbu Rapid"
        case .keiyo: "Keiyō"
        case .musashino: "Musashino"
        case .nambu: "Nambu"
        case .yokohamaLine: "Yokohama Line"
        case .jobanRapid: "Jōban Rapid"
        case .jobanLocal: "Jōban Local"
        case .utsunomiya: "Utsunomiya"
        case .takasaki: "Takasaki"
        case .tokyoMonorail: "Tokyo Monorail"
        case .metroGinza: "Ginza"
        case .metroMarunouchi: "Marunouchi"
        case .metroHibiya: "Hibiya"
        case .metroTozai: "Tōzai"
        case .metroChiyoda: "Chiyoda"
        case .metroYurakucho: "Yūrakuchō"
        case .metroHanzomon: "Hanzōmon"
        case .metroNamboku: "Namboku"
        case .metroFukutoshin: "Fukutoshin"
        case .toeiAsakusa: "Asakusa"
        case .toeiMita: "Mita"
        case .toeiShinjuku: "Shinjuku"
        case .toeiOedo: "Ōedo"
        case .tokyuToyoko: "Tōkyū Tōyoko"
        case .tokyuMeguro: "Tōkyū Meguro"
        case .tokyuDenEnToshi: "Den-en-toshi"
        case .keikyuMain: "Keikyū"
        case .minatomirai: "Minatomirai"
        case .sotetsuMain: "Sōtetsu"
        case .yokohamaBlue: "Blue Line"
        }
    }

    /// Name for sentences: "Tōhoku Shinkansen", "Yamanote Line", "Tokyo Monorail".
    var fullName: String {
        if isShinkansen { return "\(englishName) Shinkansen" }
        switch self {
        case .tokaidoLine, .yokohamaLine, .tokyoMonorail: return englishName
        case .yokohamaBlue: return "Yokohama Blue Line"
        case .chuoRapid: return "Chūō Line (Rapid)"
        case .chuoSobuLocal: return "Chūō-Sōbu Line (Local)"
        case .sobuRapid: return "Sōbu Line (Rapid)"
        case .jobanRapid: return "Jōban Line (Rapid)"
        case .jobanLocal: return "Jōban Line (Local)"
        case .keikyuMain: return "Keikyū Main Line"
        case .sotetsuMain: return "Sōtetsu Main Line"
        case .tokyuDenEnToshi: return "Tōkyū Den-en-toshi Line"
        case .toeiAsakusa, .toeiMita, .toeiShinjuku, .toeiOedo: return "Toei \(englishName) Line"
        default: return "\(englishName) Line"
        }
    }

    /// Japanese name, e.g. "東北" (Shinkansen) or "山手線".
    var japaneseName: String {
        switch self {
        case .tokaido: "東海道"
        case .sanyo: "山陽"
        case .kyushu: "九州"
        case .tohoku: "東北"
        case .yamagata: "山形"
        case .akita: "秋田"
        case .joetsu: "上越"
        case .hokuriku: "北陸"
        case .hokkaido: "北海道"
        case .nishiKyushu: "西九州"
        case .yamanote: "山手線"
        case .keihinTohoku: "京浜東北線"
        case .saikyo: "埼京線"
        case .shonanShinjuku: "湘南新宿ライン"
        case .uenoTokyo: "上野東京ライン"
        case .tokaidoLine: "東海道線"
        case .yokosuka: "横須賀線"
        case .chuoRapid: "中央線快速"
        case .chuoSobuLocal: "中央・総武線各駅停車"
        case .sobuRapid: "総武快速線"
        case .keiyo: "京葉線"
        case .musashino: "武蔵野線"
        case .nambu: "南武線"
        case .yokohamaLine: "横浜線"
        case .jobanRapid: "常磐線快速"
        case .jobanLocal: "常磐線各駅停車"
        case .utsunomiya: "宇都宮線"
        case .takasaki: "高崎線"
        case .tokyoMonorail: "東京モノレール"
        case .metroGinza: "銀座線"
        case .metroMarunouchi: "丸ノ内線"
        case .metroHibiya: "日比谷線"
        case .metroTozai: "東西線"
        case .metroChiyoda: "千代田線"
        case .metroYurakucho: "有楽町線"
        case .metroHanzomon: "半蔵門線"
        case .metroNamboku: "南北線"
        case .metroFukutoshin: "副都心線"
        case .toeiAsakusa: "都営浅草線"
        case .toeiMita: "都営三田線"
        case .toeiShinjuku: "都営新宿線"
        case .toeiOedo: "都営大江戸線"
        case .tokyuToyoko: "東急東横線"
        case .tokyuMeguro: "東急目黒線"
        case .tokyuDenEnToshi: "東急田園都市線"
        case .keikyuMain: "京急本線"
        case .minatomirai: "みなとみらい線"
        case .sotetsuMain: "相鉄本線"
        case .yokohamaBlue: "ブルーライン"
        }
    }

    /// Japanese name for sentences: "東北新幹線", "山手線".
    var japaneseFullName: String { isShinkansen ? "\(japaneseName)新幹線" : japaneseName }

    /// English + Japanese, e.g. "Tōhoku · 東北" or "Yamanote · 山手線".
    var displayName: String { "\(englishName) · \(japaneseName)" }

    /// What to call the user's train in copy: a Shinkansen service name ("Hayabusa"), or
    /// "<line> train" for commuter lines ("Yamanote train"), as in "Your Yamanote train is 25 min late".
    var trainName: String {
        switch self {
        case .tokaido: "Nozomi"
        case .sanyo: "Hikari"
        case .kyushu: "Sakura"
        case .tohoku: "Hayabusa"
        case .yamagata: "Tsubasa"
        case .akita: "Komachi"
        case .joetsu: "Toki"
        case .hokuriku: "Kagayaki"
        case .hokkaido: "Hayabusa"
        case .nishiKyushu: "Kamome"
        case .tokyoMonorail: "monorail"
        default: "\(englishName) train"
        }
    }

    /// Official line color as "#RRGGBB". UI converts it to a Color.
    var accentHex: String {
        switch self {
        case .tokaido: "#0072BC"
        case .sanyo: "#004EA2"
        case .kyushu: "#E60012"
        case .tohoku: "#00A68A"
        case .yamagata: "#7B4FA0"
        case .akita: "#C8102E"
        case .joetsu: "#E85298"
        case .hokuriku: "#B08D57"
        case .hokkaido: "#9B6BB0"
        case .nishiKyushu: "#A6192E"
        case .yamanote: "#80C241"
        case .keihinTohoku: "#00B2E5"
        case .saikyo: "#00AC9A"
        case .shonanShinjuku: "#E21F26"
        case .uenoTokyo: "#91278F"
        case .tokaidoLine: "#F68B1E"
        case .yokosuka: "#1069B4"
        case .chuoRapid: "#F15A22"
        case .chuoSobuLocal: "#FFD400"
        case .sobuRapid: "#1069B4"
        case .keiyo: "#C9242F"
        case .musashino: "#F15A22"
        case .nambu: "#FFD400"
        case .yokohamaLine: "#A0C846"
        case .jobanRapid: "#00B261"
        case .jobanLocal: "#868686"
        case .utsunomiya: "#F68B1E"
        case .takasaki: "#F68B1E"
        case .tokyoMonorail: "#0081C8"
        case .metroGinza: "#FF9500"
        case .metroMarunouchi: "#F62E36"
        case .metroHibiya: "#B5B5AC"
        case .metroTozai: "#009BBF"
        case .metroChiyoda: "#00BB85"
        case .metroYurakucho: "#C1A470"
        case .metroHanzomon: "#8F76D6"
        case .metroNamboku: "#00AC9B"
        case .metroFukutoshin: "#9C5E31"
        case .toeiAsakusa: "#EC6E65"
        case .toeiMita: "#006AB8"
        case .toeiShinjuku: "#B0C124"
        case .toeiOedo: "#CE045B"
        case .tokyuToyoko: "#DA0442"
        case .tokyuMeguro: "#009CD2"
        case .tokyuDenEnToshi: "#20A288"
        case .keikyuMain: "#E5171F"
        case .minatomirai: "#09357F"
        case .sotetsuMain: "#2A4B9C"
        case .yokohamaBlue: "#0070C0"
        }
    }

    /// Operator that publishes status for the line (informational only).
    var operatorName: String {
        switch self {
        case .tokaido: "JR Central"
        case .sanyo: "JR West"
        case .kyushu, .nishiKyushu: "JR Kyushu"
        case .tohoku, .yamagata, .akita, .joetsu, .hokuriku: "JR East"
        case .hokkaido: "JR Hokkaido"
        case .tokyoMonorail: "Tokyo Monorail"
        case .metroGinza, .metroMarunouchi, .metroHibiya, .metroTozai, .metroChiyoda, .metroYurakucho,
             .metroHanzomon, .metroNamboku, .metroFukutoshin:
            "Tokyo Metro"
        case .toeiAsakusa, .toeiMita, .toeiShinjuku, .toeiOedo: "Toei Subway"
        case .tokyuToyoko, .tokyuMeguro, .tokyuDenEnToshi: "Tokyu"
        case .keikyuMain: "Keikyu"
        case .minatomirai: "Yokohama Minatomirai Railway"
        case .sotetsuMain: "Sotetsu"
        case .yokohamaBlue: "Yokohama Municipal Subway"
        default: "JR East"
        }
    }
}

// MARK: - LineStatus

enum LineStatusKind: String, Codable, Sendable {
    case normal, delayed, suspended, notice, unknown
}

struct LineStatus: Codable, Sendable, Equatable {
    var line: ShinkansenLine
    var kind: LineStatusKind
    /// Best estimate; nil when the source gives no number.
    var delayMinutes: Int?
    /// Human text from the operator (EN if available).
    var message: String?
    /// "jreast", "jrcentral", "odpt", "mock" (the app may also use "push").
    var source: String
    /// When the backend fetched it.
    var fetchedAt: Date
}

// MARK: - TrainPlan

struct TrainPlan: Codable, Sendable, Identifiable, Equatable {
    var id: UUID
    /// e.g. "Commute to Shinagawa".
    var label: String
    var line: ShinkansenLine
    var departureStation: String
    /// hour, minute (local time of the planner's Calendar).
    var departureTime: DateComponents
    /// 1=Sun … 7=Sat (Calendar weekday); empty = one-off.
    var weekdays: Set<Int>
    /// hour, minute.
    var normalWakeTime: DateComponents
    /// Time needed from wake to being on the platform.
    var prepMinutes: Int
    /// Cap on extra sleep, default 30, valid range 0...90.
    var maxExtraSleepMinutes: Int
    var isEnabled: Bool
    /// Where the user is going. Required by the editor for new and edited plans (see
    /// `hasRoute`); still optional here so plans saved before it existed decode with nil.
    var arrivalStation: String? = nil

    // Wave 1 (docs/WAVE1.md §3): multi-leg trips. The first leg stays `line` /
    // `departureStation` / `departureTime`, so `WakePlanner` and the device-registration
    // payload are unchanged. All of these decode with defaults so older plans still load.

    /// Legs after the first (changes of train), in travel order. Empty = a single train.
    /// Only the first leg can ever move the alarm later; these legs are information only.
    var transfers: [PlanLeg] = []
    /// Minutes on the first train until the first change (or the destination). nil = unknown.
    var firstLegRideMinutes: Int? = nil
    /// When the user needs to be at the destination (hour, minute). nil = no deadline.
    var arriveBy: DateComponents? = nil
    /// Repeating plans don't ring on Japanese public holidays (`JapanHolidays`).
    var skipHolidays: Bool = true
    // Wave 2 (evening): morning (wake alarm) or evening (last-train guardian, never a wake alarm).
    var kind: PlanKind = .morning
}

/// A leg after the first: where the user changes trains, which line, when it leaves,
/// how long the ride is and how many minutes the change needs.
struct PlanLeg: Codable, Sendable, Equatable, Hashable {
    var line: ShinkansenLine
    /// Station where this leg starts (where the user changes onto it).
    var fromStation: String
    /// Scheduled departure of this leg (hour, minute).
    var departureTime: DateComponents
    /// Minutes on this train.
    var rideMinutes: Int
    /// Minutes needed to walk from the previous train to this one's platform.
    var minTransferMinutes: Int = 4

    static let defaultMinTransferMinutes = 4
    static let rideRange: ClosedRange<Int> = 0...(24 * 60)
    static let transferRange: ClosedRange<Int> = 0...120
}

extension PlanLeg {
    enum CodingKeys: String, CodingKey {
        case line, fromStation, departureTime, rideMinutes, minTransferMinutes
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        line = try c.decode(ShinkansenLine.self, forKey: .line)
        fromStation = try c.decode(String.self, forKey: .fromStation)
        departureTime = try c.decode(DateComponents.self, forKey: .departureTime)
        rideMinutes = try c.decodeIfPresent(Int.self, forKey: .rideMinutes) ?? 0
        minTransferMinutes = try c.decodeIfPresent(Int.self, forKey: .minTransferMinutes)
            ?? Self.defaultMinTransferMinutes
    }
}

extension TrainPlan {
    enum CodingKeys: String, CodingKey {
        case id, label, line, departureStation, departureTime, weekdays, normalWakeTime, prepMinutes
        case maxExtraSleepMinutes, isEnabled, arrivalStation
        case transfers, firstLegRideMinutes, arriveBy, skipHolidays
        case kind // Wave 2 (evening)
    }

    /// Backward compatible: plans saved before `arrivalStation` or the wave 1 fields
    /// (`transfers`, `firstLegRideMinutes`, `arriveBy`, `skipHolidays`) existed still decode.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        label = try c.decode(String.self, forKey: .label)
        line = try c.decode(ShinkansenLine.self, forKey: .line)
        departureStation = try c.decode(String.self, forKey: .departureStation)
        departureTime = try c.decode(DateComponents.self, forKey: .departureTime)
        weekdays = try c.decode(Set<Int>.self, forKey: .weekdays)
        normalWakeTime = try c.decode(DateComponents.self, forKey: .normalWakeTime)
        prepMinutes = try c.decode(Int.self, forKey: .prepMinutes)
        maxExtraSleepMinutes = try c.decode(Int.self, forKey: .maxExtraSleepMinutes)
        isEnabled = try c.decode(Bool.self, forKey: .isEnabled)
        arrivalStation = try c.decodeIfPresent(String.self, forKey: .arrivalStation)
        transfers = try c.decodeIfPresent([PlanLeg].self, forKey: .transfers) ?? []
        firstLegRideMinutes = try c.decodeIfPresent(Int.self, forKey: .firstLegRideMinutes)
        arriveBy = try c.decodeIfPresent(DateComponents.self, forKey: .arriveBy)
        skipHolidays = try c.decodeIfPresent(Bool.self, forKey: .skipHolidays) ?? true
        // Wave 2 (evening): plans saved before evening mode, or with an unknown kind, are morning plans.
        kind = (try? c.decodeIfPresent(PlanKind.self, forKey: .kind)) ?? .morning
    }
}

extension TrainPlan {
    static let defaultMaxExtraSleepMinutes = 30
    static let maxExtraSleepRange: ClosedRange<Int> = 0...90

    /// Mon–Fri in Calendar weekday numbering.
    static let weekdaysMonToFri: Set<Int> = [2, 3, 4, 5, 6]

    /// A realistic sample: Hayabusa from Sendai, weekdays, wake 06:00, depart 07:05.
    static func sample(id: UUID = UUID()) -> TrainPlan {
        TrainPlan(
            id: id,
            label: "Commute to Tokyo",
            line: .tohoku,
            departureStation: "Sendai",
            departureTime: DateComponents(hour: 7, minute: 5),
            weekdays: weekdaysMonToFri,
            normalWakeTime: DateComponents(hour: 6, minute: 0),
            prepMinutes: 45,
            maxExtraSleepMinutes: defaultMaxExtraSleepMinutes,
            isEnabled: true
        )
    }

    /// Copy with values clamped to valid ranges (cap 0...90, prep >= 0,
    /// weekdays within 1...7). PlanStore saves sanitized plans.
    func sanitized() -> TrainPlan {
        var copy = self
        copy.maxExtraSleepMinutes = min(max(maxExtraSleepMinutes, Self.maxExtraSleepRange.lowerBound),
                                        Self.maxExtraSleepRange.upperBound)
        copy.prepMinutes = max(0, prepMinutes)
        copy.weekdays = weekdays.filter { (1...7).contains($0) }
        copy.firstLegRideMinutes = firstLegRideMinutes.map { min(max($0, PlanLeg.rideRange.lowerBound), PlanLeg.rideRange.upperBound) }
        copy.transfers = transfers.map { leg in
            var leg = leg
            leg.rideMinutes = min(max(leg.rideMinutes, PlanLeg.rideRange.lowerBound), PlanLeg.rideRange.upperBound)
            leg.minTransferMinutes = min(max(leg.minTransferMinutes, PlanLeg.transferRange.lowerBound),
                                         PlanLeg.transferRange.upperBound)
            return leg
        }
        return copy
    }

    /// True when the trip has at least one change of train.
    var isMultiLeg: Bool { !transfers.isEmpty }

    /// Lines of every leg in travel order (first leg first). May repeat a line.
    var legLines: [ShinkansenLine] { [line] + transfers.map(\.line) }

    /// The automatic name for a trip without one: "Shinagawa → Kyoto" (or just the
    /// departure station when there's no destination yet).
    var autoLabel: String {
        let from = departureStation.trimmingCharacters(in: .whitespacesAndNewlines)
        let to = (arrivalStation ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if to.isEmpty { return from }
        if from.isEmpty { return to }
        return "\(from) → \(to)"
    }

    /// Wake time that leaves exactly `prepMinutes` before `departure` (wraps past midnight).
    /// The editor uses it to derive the normal wake time from the departure (F3).
    static func wakeTime(forDeparture departure: DateComponents, prepMinutes: Int) -> DateComponents {
        let day = 24 * 60
        let departureMinutes = (departure.hour ?? 0) * 60 + (departure.minute ?? 0)
        let raw = (departureMinutes - max(0, prepMinutes)) % day
        let total = raw >= 0 ? raw : raw + day
        return DateComponents(hour: total / 60, minute: total % 60)
    }

    /// "Sendai → Tokyo", or just "Sendai" without a destination.
    var routeLabel: String {
        guard let arrival = arrivalStation, !arrival.isEmpty else { return departureStation }
        return "\(departureStation) → \(arrival)"
    }

    /// True when both the departure and the arrival station are filled in. The editor
    /// won't save a trip without them.
    var hasRoute: Bool {
        let from = departureStation.trimmingCharacters(in: .whitespacesAndNewlines)
        let to = (arrivalStation ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return !from.isEmpty && !to.isEmpty
    }

    /// True when the plan has no weekdays (rings once).
    var isOneOff: Bool { weekdays.isEmpty }
}

// MARK: - WakeDecision

struct WakeDecision: Sendable, Equatable {
    enum Reason: Equatable, Sendable {
        case onTime
        case delayed(minutes: Int)
        case suspended
        case noData
        case stale
        case belowThreshold
        case capped
    }

    var wakeAt: Date
    var extraSleepMinutes: Int
    var reason: Reason
}

extension WakeDecision {
    /// True when the alarm was pushed later than the normal wake time.
    var isShifted: Bool { extraSleepMinutes > 0 }
}
