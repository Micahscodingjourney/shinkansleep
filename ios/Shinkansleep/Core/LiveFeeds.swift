//
//  LiveFeeds.swift
//  Shinkansleep — Core
//
//  Wire models and display rules for the optional live endpoints (docs/API.md):
//  the night-before forecast (`/v1/forecast`), the disruption analysis
//  (`/v1/disruptions/:line`) and crowd reports (`/v1/reports`, `/v1/crowd/:line`,
//  the `crowd` field of `/v1/status`). Everything here is information only: none of it
//  ever moves an alarm (ARCHITECTURE.md, AI.md 1.1).
//

import Foundation

// MARK: - Forecast (night before)

/// What the night-before card shows for a `DelayForecastWire`.
struct ForecastCard: Sendable, Equatable {
    enum Level: Int, Sendable, Comparable {
        case low, some, higher, high
        static func < (lhs: Level, rhs: Level) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    var level: Level
    /// "Higher chance than usual of delays"
    var headline: String
    /// "28% chance of a 15+ min delay" — only when the server's model passed its ship gate.
    var percentText: String?
    /// Up to 3 reasons from the server (`drivers`), in the user's language.
    var reasons: [String]
    /// The threshold the card talks about.
    var thresholdMinutes: Int

    /// Words only unless `source == "model"` (AI.md 3.8). Non-observable thresholds (JR East,
    /// JR Hokkaido only report 30+ min) are ignored. Nil when no threshold is usable.
    static func make(_ wire: DelayForecastWire, japanese: Bool) -> ForecastCard? {
        let usable = wire.thresholds.filter(\.observable)
        guard let pick = usable.first(where: { $0.minutes == 15 }) ?? usable.min(by: { $0.minutes < $1.minutes })
        else { return nil }
        let p = min(1, max(0, pick.p))
        let level = Self.level(p: p, thresholdMinutes: pick.minutes)
        let percent: String? = wire.source == "model"
            ? (japanese ? "\(pick.minutes)分以上遅れる確率 \(Int((p * 100).rounded()))%"
                        : "\(Int((p * 100).rounded()))% chance of a \(pick.minutes)+ min delay")
            : nil
        let reasons = wire.drivers.prefix(3).map { japanese ? $0.textJa : $0.text }.filter { !$0.isEmpty }
        return ForecastCard(level: level, headline: headline(level, japanese: japanese),
                            percentText: percent, reasons: Array(reasons), thresholdMinutes: pick.minutes)
    }

    /// Bands relative to a typical morning. 30-minute delays are rarer, so their bands are lower.
    static func level(p: Double, thresholdMinutes: Int) -> Level {
        let scale = thresholdMinutes >= 30 ? 0.5 : 1.0
        if p < 0.05 * scale { return .low }
        if p < 0.12 * scale { return .some }
        if p < 0.30 * scale { return .higher }
        return .high
    }

    static func headline(_ level: Level, japanese: Bool) -> String {
        switch (level, japanese) {
        case (.low, false): "Delays look unlikely tomorrow"
        case (.some, false): "A small chance of delays tomorrow"
        case (.higher, false): "Higher chance than usual of delays"
        case (.high, false): "Delays are quite likely tomorrow"
        case (.low, true): "明日は遅れの心配は少なそうです"
        case (.some, true): "明日は少し遅れる可能性があります"
        case (.higher, true): "いつもより遅れやすい見込みです"
        case (.high, true): "明日は遅れる可能性が高そうです"
        }
    }
}

// MARK: - Disruption analysis

/// `GET /v1/disruptions/:line` (200). Unknown extra fields are ignored.
struct DisruptionAnalysisWire: Codable, Sendable, Equatable {
    struct Clearance: Codable, Sendable, Equatable {
        var medianMin: Int?
        var p25Min: Int?
        var p75Min: Int?
        var n: Int
        var basis: String
    }
    struct Similar: Codable, Sendable, Equatable {
        var id: String
        var date: String
        var durationMin: Int?
        var place: String?
    }
    struct Option: Codable, Sendable, Equatable {
        var id: String
        var kind: String
        var textEn: String
        var textJa: String
    }
    var line: String
    var statusKind: String
    var cause: String
    var causeEvidence: [String]
    var clearance: Clearance
    var similar: [Similar]
    var options: [Option]
    var summaryEn: String
    var summaryJa: String
    var source: String
}

/// What the disruption card shows. Every line comes from a field of the analysis; nothing is
/// invented on the device.
struct DisruptionCard: Sendable, Equatable {
    var causeLabel: String
    var summary: String
    /// "Similar disruptions usually cleared in about 1 h (between 40 min and 1 h 30 min)."
    var clearance: String?
    var options: [String]
    /// "Why": the operator's own sentences the cause was read from, then the basis of the estimate.
    var why: [String]

    static func make(_ wire: DisruptionAnalysisWire, japanese: Bool) -> DisruptionCard {
        let clearanceText = Self.clearanceText(wire.clearance, japanese: japanese)
        var why = wire.causeEvidence.prefix(2).map { japanese ? "運行情報: 「\($0)」" : "Operator: “\($0)”" }
        if wire.clearance.n > 0 {
            why.append(japanese
                ? "過去\(wire.clearance.n)件の同様の事例（\(basisText(wire.clearance.basis, japanese: true))）からの推定です。"
                : "Estimated from \(wire.clearance.n) past disruptions (\(basisText(wire.clearance.basis, japanese: false))).")
        }
        return DisruptionCard(causeLabel: causeLabel(wire.cause, japanese: japanese),
                              summary: japanese ? wire.summaryJa : wire.summaryEn,
                              clearance: clearanceText,
                              options: wire.options.map { japanese ? $0.textJa : $0.textEn },
                              why: why)
    }

    static func clearanceText(_ c: DisruptionAnalysisWire.Clearance, japanese: Bool) -> String? {
        guard c.n > 0, let median = c.medianMin else { return nil }
        var text = japanese
            ? "同様の事例は約\(SleepBank.format(minutes: median, japanese: true))で平常に戻りました"
            : "Similar disruptions usually cleared in about \(SleepBank.format(minutes: median))"
        if let low = c.p25Min, let high = c.p75Min, low < high {
            text += japanese
                ? "（\(SleepBank.format(minutes: low, japanese: true))〜\(SleepBank.format(minutes: high, japanese: true))）"
                : " (between \(SleepBank.format(minutes: low)) and \(SleepBank.format(minutes: high)))"
        }
        return text + (japanese ? "。" : ".")
    }

    static func basisText(_ basis: String, japanese: Bool) -> String {
        switch (basis, japanese) {
        case ("line+cause", false): "same line and cause"
        case ("cause", false): "same cause, all lines"
        case ("line+cause", true): "同じ路線・同じ原因"
        case ("cause", true): "同じ原因・全路線"
        case (_, true): "全路線"
        default: "all lines"
        }
    }

    static func causeLabel(_ cause: String, japanese: Bool) -> String {
        let labels: [String: (String, String)] = [
            "signal": ("Signal problem", "信号トラブル"),
            "power": ("Power problem", "停電・電気設備"),
            "rolling_stock": ("Train fault", "車両故障"),
            "track": ("Track problem", "線路設備"),
            "snow": ("Snow", "雪"),
            "wind": ("Strong wind", "強風"),
            "rain": ("Heavy rain", "大雨"),
            "earthquake": ("Earthquake", "地震"),
            "person_injury": ("Accident", "人身事故"),
            "animal": ("Animal on the line", "動物との衝突"),
            "obstacle": ("Obstacle on the line", "支障物"),
            "inspection": ("Safety check", "安全確認・点検"),
            "congestion": ("Congestion", "混雑"),
        ]
        guard let pair = labels[cause] else { return japanese ? "その他" : "Other cause" }
        return japanese ? pair.1 : pair.0
    }
}

// MARK: - Crowd

/// The optional `crowd` object on a `/v1/status` line.
struct CrowdSnapshot: Codable, Sendable, Equatable {
    struct Counts: Codable, Sendable, Equatable {
        var notMoving: Int
        var slow: Int
        var crowded: Int
        var resumed: Int
        enum CodingKeys: String, CodingKey {
            case notMoving = "not_moving", slow, crowded, resumed
        }
    }
    var total: Int
    var counts: Counts
    var evidence: Double
    /// none, weak, moderate, strong
    var level: String
    /// ISO-8601 time of the latest report.
    var lastReportAt: String?
}

/// `GET /v1/crowd/:line`: rider reports fused with official data.
struct CrowdBelief: Codable, Sendable, Equatable {
    var line: String
    var pDisrupted: Double
    var officialPrior: Double
    var crowdLogOdds: Double
    var effectiveReporters: Int
    /// none, riders_report_delays, riders_report_normal
    var badge: String
}

/// The small "riders report…" badge. Always labelled unconfirmed.
enum CrowdBadge: Sendable, Equatable {
    case ridersReportDelays
    case ridersReportNormal
    /// Raw counts when there is no fused badge yet, e.g. "3 riders: not moving".
    case recentReports(total: Int, top: CrowdReportKind)

    /// The fused badge wins; otherwise a moderate+ summary of the last 30 min.
    static func make(belief: CrowdBelief?, snapshot: CrowdSnapshot?) -> CrowdBadge? {
        switch belief?.badge {
        case "riders_report_delays": return .ridersReportDelays
        case "riders_report_normal": return .ridersReportNormal
        default: break
        }
        guard let snapshot, snapshot.total > 0, snapshot.level == "moderate" || snapshot.level == "strong"
        else { return nil }
        let c = snapshot.counts
        let ranked: [(CrowdReportKind, Int)] = [(.notMoving, c.notMoving), (.slow, c.slow),
                                                (.crowded, c.crowded), (.resumed, c.resumed)]
        let top = ranked.max { $0.1 < $1.1 }?.0 ?? .slow
        return .recentReports(total: snapshot.total, top: top)
    }

    func text(japanese: Bool) -> String {
        switch (self, japanese) {
        case (.ridersReportDelays, false): "Riders report delays (unconfirmed)"
        case (.ridersReportNormal, false): "Riders report trains running (unconfirmed)"
        case (.ridersReportDelays, true): "利用者から遅れの報告があります（未確認）"
        case (.ridersReportNormal, true): "利用者から運転再開の報告があります（未確認）"
        case (.recentReports(let total, let top), false):
            "\(total) rider \(total == 1 ? "report" : "reports"): \(top.label.lowercased()) (unconfirmed)"
        case (.recentReports(let total, let top), true):
            "利用者の報告\(total)件: \(top.japaneseLabel)（未確認）"
        }
    }
}

extension CrowdReportKind {
    var japaneseLabel: String {
        switch self {
        case .notMoving: "止まっている"
        case .slow: "ゆっくり"
        case .crowded: "混雑"
        case .resumed: "動き出した"
        }
    }

    var symbol: String {
        switch self {
        case .notMoving: "pause.circle.fill"
        case .slow: "tortoise.fill"
        case .crowded: "person.3.fill"
        case .resumed: "play.circle.fill"
        }
    }
}

/// Client-side copy of the server's report limits (docs/API.md), so a button mash never
/// reaches the server: one report per line + kind per 10 min, a burst of 5 then one per
/// 2 min, at most 20 a day. Value type; persist `sent`.
struct CrowdReportLimiter: Codable, Sendable, Equatable {
    struct Sent: Codable, Sendable, Equatable {
        var line: ShinkansenLine
        var kind: CrowdReportKind
        var at: Date
    }

    private(set) var sent: [Sent] = []

    static let duplicateWindow: TimeInterval = 10 * 60
    static let burst = 5
    static let refillInterval: TimeInterval = 2 * 60
    static let dailyLimit = 20

    /// Seconds to wait before this report may be sent (0 = now).
    func waitTime(line: ShinkansenLine, kind: CrowdReportKind, now: Date) -> TimeInterval {
        var wait: TimeInterval = 0
        if let last = sent.last(where: { $0.line == line && $0.kind == kind }),
           now.timeIntervalSince(last.at) < Self.duplicateWindow {
            wait = max(wait, Self.duplicateWindow - now.timeIntervalSince(last.at))
        }
        let today = sent.filter { now.timeIntervalSince($0.at) < 24 * 3600 }
        if today.count >= Self.dailyLimit, let oldest = today.first {
            wait = max(wait, 24 * 3600 - now.timeIntervalSince(oldest.at))
        }
        // Token bucket: `burst` tokens, one back every `refillInterval`.
        var tokens = Double(Self.burst)
        var previous: Date?
        for item in sent {
            if let previous {
                tokens = min(Double(Self.burst), tokens + item.at.timeIntervalSince(previous) / Self.refillInterval)
            }
            tokens -= 1
            previous = item.at
        }
        if let previous {
            tokens = min(Double(Self.burst), tokens + now.timeIntervalSince(previous) / Self.refillInterval)
        }
        if tokens < 1 { wait = max(wait, (1 - tokens) * Self.refillInterval) }
        return max(0, wait)
    }

    func canSend(line: ShinkansenLine, kind: CrowdReportKind, now: Date) -> Bool {
        waitTime(line: line, kind: kind, now: now) <= 0
    }

    mutating func record(line: ShinkansenLine, kind: CrowdReportKind, at date: Date) {
        sent.append(Sent(line: line, kind: kind, at: date))
        sent.removeAll { date.timeIntervalSince($0.at) > 24 * 3600 }
    }
}
