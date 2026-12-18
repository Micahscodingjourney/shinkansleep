//
//  RiskModels.swift
//  Shinkansleep — Core
//
//  Wave 2 (risk), docs/WAVE2.md §4 K: the weather and quake suspension risk of a line from
//  `GET /v1/risk/:line?at=` ("P(suspended or 30+ min late in the 12 h from `at`)"), and the pure
//  rules for the night-before card: when it shows, which risk answers which plan, and how much
//  earlier "Leave earlier?" proposes.
//
//  Safety: nothing here schedules an alarm. The card's proposal is an *earlier* one-off wake
//  (`DecisionAdvisor.earlierWake`, strictly before both the scheduled alarm and the normal wake)
//  that the user confirms through the same path as the decision card. A risk forecast never
//  adds sleep: only `WakePlanner.decide` moves an alarm later.
//

import Foundation

// MARK: - Wire model

enum RiskLevel: String, Codable, Sendable, Equatable, Comparable, CaseIterable {
    case low, medium, high

    private var rank: Int {
        switch self {
        case .low: 0
        case .medium: 1
        case .high: 2
        }
    }

    static func < (lhs: RiskLevel, rhs: RiskLevel) -> Bool { lhs.rank < rhs.rank }
}

/// One reason behind the risk, written by the server from numbers (never model text).
struct RiskDriver: Codable, Sendable, Equatable, Hashable {
    var text: String
    var textJa: String

    func localized(japanese: Bool) -> String {
        japanese && !textJa.isEmpty ? textJa : text
    }
}

/// A shindo 4+ quake on the line's prefectures within 2 h: trains are likely held for inspection.
/// Reported minutes after the shaking: this is not an earthquake early warning.
struct RiskQuake: Sendable, Equatable {
    /// JMA shindo: "4", "5-", "5+", "6-", "6+", "7".
    var maxShindo: String
    var epicenter: String
    var at: Date
}

/// Forecast maxima behind the risk (nil = no forecast).
struct RiskWeather: Sendable, Equatable {
    var gustMaxMs: Double?
    var rainMaxMmH: Double?
    var snowMaxCmH: Double?
}

struct SuspensionRisk: Sendable, Equatable {
    var line: ShinkansenLine
    /// Start of the 12 h window.
    var at: Date
    /// 0...1
    var p: Double
    var level: RiskLevel
    var drivers: [RiskDriver]
    /// "Strong wind advisory (Chiba)"
    var warnings: [String]
    var quake: RiskQuake?
    var generatedAt: Date
    var source: String?
    var modelVersion: String?
    var weather: RiskWeather?

    /// The 12 h the risk covers.
    static let window: TimeInterval = 12 * 3600

    var windowEnd: Date { at.addingTimeInterval(Self.window) }

    var percent: Int { Int((min(1, max(0, p)) * 100).rounded()) }
}

/// The JSON body of `GET /v1/risk/:line` (docs/API.md). Decoded leniently, then validated.
struct SuspensionRiskWire: Decodable, Sendable, Equatable {
    struct Quake: Decodable, Sendable, Equatable {
        var maxShindo: String
        var epicenter: String?
        var at: String
    }

    struct Weather: Decodable, Sendable, Equatable {
        var gustMaxMs: Double?
        var rainMaxMmH: Double?
        var snowMaxCmH: Double?
    }

    var line: String
    var at: String
    var p: Double
    var level: String
    var drivers: [RiskDriver]?
    var warnings: [String]?
    var quake: Quake?
    var generatedAt: String
    var source: String?
    var modelVersion: String?
    var weather: Weather?

    /// The risk, or nil when the body doesn't fit the contract (other line, bad dates, p outside 0...1).
    func risk(expecting expected: ShinkansenLine) -> SuspensionRisk? {
        guard ShinkansenLine(rawValue: line) == expected,
              let at = RiskDates.parse(at),
              let generatedAt = RiskDates.parse(generatedAt),
              p.isFinite, (0...1).contains(p),
              let level = RiskLevel(rawValue: level)
        else { return nil }
        var quakeValue: RiskQuake?
        if let quake, let quakeAt = RiskDates.parse(quake.at), !quake.maxShindo.isEmpty {
            quakeValue = RiskQuake(maxShindo: quake.maxShindo, epicenter: quake.epicenter ?? "", at: quakeAt)
        }
        let finite: (Double?) -> Double? = { value in value.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } }
        return SuspensionRisk(
            line: expected, at: at, p: p, level: level,
            drivers: Array((drivers ?? []).prefix(4)),
            warnings: Array((warnings ?? []).prefix(6)),
            quake: quakeValue, generatedAt: generatedAt, source: source, modelVersion: modelVersion,
            weather: weather.map { RiskWeather(gustMaxMs: finite($0.gustMaxMs), rainMaxMmH: finite($0.rainMaxMmH),
                                               snowMaxCmH: finite($0.snowMaxCmH)) })
    }

    /// Decodes and validates a response body; nil on any problem (the card then stays hidden).
    static func parse(_ data: Data, expecting line: ShinkansenLine) -> SuspensionRisk? {
        guard let wire = try? JSONDecoder().decode(SuspensionRiskWire.self, from: data) else { return nil }
        return wire.risk(expecting: line)
    }
}

/// ISO-8601 with or without fractional seconds (the backend writes `2026-12-18T12:00:00.000Z`).
enum RiskDates {
    static func parse(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }

    static func string(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

// MARK: - Cache

/// Fetched risks per (line, window start). Pure value type; `RiskClient` owns one.
struct RiskCache: Sendable, Equatable {
    struct Entry: Sendable, Equatable {
        var line: ShinkansenLine
        var at: Date
        var risk: SuspensionRisk
        var fetchedAt: Date
    }

    /// Don't refetch an entry younger than this.
    static let refreshAfter: TimeInterval = 20 * 60
    /// Serve an entry at most this long after it was fetched.
    static let serveFor: TimeInterval = 3 * 3600
    /// A cached risk answers for window starts this close to the one it was fetched for.
    static let matchWindow: TimeInterval = 45 * 60

    private(set) var entries: [Entry] = []

    func risk(for line: ShinkansenLine, at: Date, now: Date) -> SuspensionRisk? {
        entry(line: line, at: at)
            .flatMap { now.timeIntervalSince($0.fetchedAt) <= Self.serveFor ? $0.risk : nil }
    }

    /// The freshest risk for `line` whose window covers `departure` (window start at most an hour
    /// after it), served for `serveFor` after the fetch. This is what the card reads.
    func risk(for line: ShinkansenLine, covering departure: Date, now: Date) -> SuspensionRisk? {
        entries
            .filter { entry in
                entry.line == line && now.timeIntervalSince(entry.fetchedAt) <= Self.serveFor
                    && entry.risk.at <= departure.addingTimeInterval(3600) && departure < entry.risk.windowEnd
            }
            .max { $0.fetchedAt < $1.fetchedAt }?
            .risk
    }

    func needsFetch(line: ShinkansenLine, at: Date, now: Date) -> Bool {
        guard let entry = entry(line: line, at: at) else { return true }
        return now.timeIntervalSince(entry.fetchedAt) >= Self.refreshAfter
    }

    mutating func store(_ risk: SuspensionRisk, line: ShinkansenLine, at: Date, fetchedAt: Date) {
        entries.removeAll { $0.line == line && abs($0.at.timeIntervalSince(at)) < Self.matchWindow }
        entries.append(Entry(line: line, at: at, risk: risk, fetchedAt: fetchedAt))
    }

    mutating func prune(now: Date) {
        entries.removeAll { now.timeIntervalSince($0.fetchedAt) > Self.serveFor }
    }

    private func entry(line: ShinkansenLine, at: Date) -> Entry? {
        entries
            .filter { $0.line == line && abs($0.at.timeIntervalSince(at)) < Self.matchWindow }
            .min { abs($0.at.timeIntervalSince(at)) < abs($1.at.timeIntervalSince(at)) }
    }
}

// MARK: - Night-before card rules

/// One plan's next morning, as the card sees it.
struct RiskPlanContext: Sendable, Equatable {
    var planID: UUID
    var line: ShinkansenLine
    /// The plan's normal (fail-safe) wake for this occurrence.
    var occurrence: Date
    /// The alarm as scheduled now (may already be earlier or later than `occurrence`), if pending.
    var alarmAt: Date?
    var departure: Date
}

/// "Wake me at 5:40": an earlier one-off wake the user confirms.
struct RiskEarlierWake: Sendable, Equatable {
    var minutes: Int
    var wake: Date
    var hour: Int
    var minute: Int
}

struct RiskCardModel: Sendable, Equatable {
    var planID: UUID
    var line: ShinkansenLine
    var level: RiskLevel
    var percent: Int
    var departure: Date
    var occurrence: Date
    /// Rounded forecast gust (m/s) for the headline, when gusts are a real factor.
    var gustMs: Int?
    var quake: RiskQuake?
    var drivers: [RiskDriver]
    var warnings: [String]
    /// nil when there is no room left before the alarm (or the alarm is already earlier).
    var earlier: RiskEarlierWake?
    /// True when the alarm already rings at least `suggestedMinutes` before the normal wake.
    var alreadyEarlier: Bool
}

enum RiskAdvisor {
    /// The card shows from this long before the (earlier of scheduled and normal) wake.
    static let nightBeforeHours = 14
    /// A risk older than this is not shown.
    static let maxAge: TimeInterval = 3 * 3600
    /// Gusts below this are not worth a headline number.
    static let headlineGustMs = 15.0
    /// Most risks fetched in one refresh.
    static let maxFetches = 6

    /// How much earlier to propose: 15 min for "medium", 30 min for "high".
    static func suggestedMinutes(for level: RiskLevel) -> Int {
        switch level {
        case .low: 0
        case .medium: 15
        case .high: 30
        }
    }

    /// The window start to ask for: the 12 h window must reach past the departure (with an hour
    /// to spare) and may not start in the past.
    static func queryTime(departure: Date, now: Date) -> Date {
        max(now, departure.addingTimeInterval(-(SuspensionRisk.window - 3600)))
    }

    /// The earlier of the scheduled alarm and the normal wake: what "earlier" is measured from.
    static func anchor(_ context: RiskPlanContext) -> Date {
        min(context.alarmAt ?? context.occurrence, context.occurrence)
    }

    /// True during the night before: the wake is ahead and at most `nightBeforeHours` away.
    static func isNightBefore(_ context: RiskPlanContext, now: Date) -> Bool {
        let until = anchor(context).timeIntervalSince(now)
        return until > 0 && until <= Double(nightBeforeHours * 3600)
    }

    /// Which (line, window start) pairs to fetch: one per plan in its night before, deduplicated
    /// by line and window, at most `maxFetches`.
    static func fetchTargets(_ contexts: [RiskPlanContext], now: Date) -> [(line: ShinkansenLine, at: Date)] {
        var targets: [(line: ShinkansenLine, at: Date)] = []
        for context in contexts.sorted(by: { $0.departure < $1.departure })
        where isNightBefore(context, now: now) && context.departure > now {
            let at = queryTime(departure: context.departure, now: now)
            if !targets.contains(where: { $0.line == context.line && abs($0.at.timeIntervalSince(at)) < RiskCache.matchWindow }) {
                targets.append((line: context.line, at: at))
            }
        }
        return Array(targets.prefix(maxFetches))
    }

    /// The card for one plan, or nil when it should not show: no fresh risk for the plan's line
    /// whose window covers the departure, level below medium, or not the night before.
    static func card(for context: RiskPlanContext, risk: SuspensionRisk?, now: Date, calendar: Calendar) -> RiskCardModel? {
        guard let risk, risk.line == context.line, risk.level >= .medium,
              now.timeIntervalSince(risk.generatedAt) <= maxAge,
              risk.at <= context.departure.addingTimeInterval(3600), context.departure < risk.windowEnd,
              context.departure > now, isNightBefore(context, now: now)
        else { return nil }

        let suggested = suggestedMinutes(for: risk.level)
        let alreadyEarlier = context.alarmAt.map {
            $0 <= context.occurrence.addingTimeInterval(TimeInterval(-suggested * 60 + 60))
        } ?? false

        var earlier: RiskEarlierWake?
        let room = DecisionAdvisor.earlierRoom(now: now, alarmAt: context.alarmAt, normalWake: context.occurrence,
                                               firstDeparture: context.departure)
        let minutes = min(suggested, room.minutes)
        if !alreadyEarlier, room.viaAlarm, minutes >= 5 {
            let wake = DecisionAdvisor.earlierWake(alarmAt: context.alarmAt, normalWake: context.occurrence,
                                                   minutes: minutes, calendar: calendar)
            // Belt and braces: strictly before both the scheduled alarm and the normal wake, and on
            // the wake's own day (a one-off wake is a clock time on that day).
            if wake < anchor(context), wake > now, calendar.isDate(wake, inSameDayAs: context.occurrence) {
                let parts = calendar.dateComponents([.hour, .minute], from: wake)
                earlier = RiskEarlierWake(minutes: minutes, wake: wake, hour: parts.hour ?? 0, minute: parts.minute ?? 0)
            }
        }

        let gust = risk.weather?.gustMaxMs.flatMap { $0 >= headlineGustMs ? Int($0.rounded()) : nil }
        return RiskCardModel(planID: context.planID, line: context.line, level: risk.level, percent: risk.percent,
                             departure: context.departure, occurrence: context.occurrence, gustMs: gust,
                             quake: risk.quake, drivers: risk.drivers, warnings: risk.warnings,
                             earlier: earlier, alreadyEarlier: alreadyEarlier)
    }

    /// The most urgent card among the plans: highest level, then highest risk, then earliest departure.
    static func topCard(contexts: [RiskPlanContext], risk: (RiskPlanContext) -> SuspensionRisk?, now: Date,
                        calendar: Calendar) -> RiskCardModel? {
        contexts
            .compactMap { card(for: $0, risk: risk($0), now: now, calendar: calendar) }
            .min { lhs, rhs in
                if lhs.level != rhs.level { return lhs.level > rhs.level }
                if lhs.percent != rhs.percent { return lhs.percent > rhs.percent }
                return lhs.departure < rhs.departure
            }
    }

    /// "5-" → "5 lower" / "5弱".
    static func shindoText(_ shindo: String, japanese: Bool) -> String {
        if shindo.hasSuffix("-") {
            let base = String(shindo.dropLast())
            return japanese ? "\(base)弱" : "\(base) lower"
        }
        if shindo.hasSuffix("+") {
            let base = String(shindo.dropLast())
            return japanese ? "\(base)強" : "\(base) upper"
        }
        return shindo
    }
}
