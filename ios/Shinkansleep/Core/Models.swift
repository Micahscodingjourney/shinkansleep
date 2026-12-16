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

/// A Shinkansen line. Raw values are the line ids used by the backend API.
enum ShinkansenLine: String, Codable, CaseIterable, Sendable {
    case tokaido, sanyo, kyushu, tohoku, yamagata, akita, joetsu, hokuriku, hokkaido, nishiKyushu
}

extension ShinkansenLine: Identifiable {
    var id: String { rawValue }
}

extension ShinkansenLine {
    /// Romanized English name, e.g. "Tōhoku".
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
        }
    }

    /// Japanese name, e.g. "東北".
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
        }
    }

    /// English + Japanese, e.g. "Tōhoku · 東北".
    var displayName: String { "\(englishName) · \(japaneseName)" }

    /// A representative service name for the line, e.g. "Hayabusa", "Nozomi".
    /// Used in copy like "Your Hayabusa is 25 min late".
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
        }
    }

    /// Brand-ish accent color as "#RRGGBB". UI converts it to a Color.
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
    /// Where the user is going (optional, added later). Helps suggest the line; old
    /// saved plans decode with nil.
    var arrivalStation: String? = nil
}

extension TrainPlan {
    enum CodingKeys: String, CodingKey {
        case id, label, line, departureStation, departureTime, weekdays, normalWakeTime, prepMinutes
        case maxExtraSleepMinutes, isEnabled, arrivalStation
    }

    /// Backward compatible: plans saved before `arrivalStation` existed still decode.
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
        return copy
    }

    /// "Sendai → Tokyo", or just "Sendai" without a destination.
    var routeLabel: String {
        guard let arrival = arrivalStation, !arrival.isEmpty else { return departureStation }
        return "\(departureStation) → \(arrival)"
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
