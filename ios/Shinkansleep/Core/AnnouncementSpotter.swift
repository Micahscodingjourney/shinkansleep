//
//  AnnouncementSpotter.swift
//  Shinkansleep — Core
//
//  Wave 3 (listen), docs/WAVE3.md §4: turns an on-device transcript of a station or on-board
//  announcement into typed `AnnouncementEvent`s. Pure Foundation, deterministic, tested on Linux
//  with transcript fixtures (ShinkansleepTests/AnnouncementSpotterTests.swift).
//
//  Pipeline
//  1. Normalise (`AnnouncementText`): full-width → ASCII, katakana → hiragana, lowercase, macrons
//     folded, spaces and punctuation dropped (so "十五 番線" and "１５番線" look alike), numbers
//     written in kanji or kana in front of a counter turned into digits (十五番線, じゅうごばんせん
//     → 15番線; 二十分 → 20分), and the usual ASR homophones repaired (15晩線, 15番戦 → 15番線).
//     Numerals that are not followed by a counter stay as they are, so station and line names
//     such as 九州, 三田線 or 八王子 survive.
//  2. Spot anchor phrases (番線に変更, 運転を見合わせ, 遅れ, 到着, 次は, 停車駅, 乗り換え, 振替輸送 and
//     a few English ones) with approximate substring matching (Sellers' edit distance: one edit
//     allowed from 5 characters, two from 8; shorter anchors must match exactly), plus known ASR mistakes as extra surface forms
//     (送れ for 遅れ, 月は for 次は, 振り返え for 振替).
//  3. Fill slots near the anchor: platform number, minutes (clock times like 10時15分 are not
//     minutes), station (catalog names in kanji, kana or English; "東京行き" is a direction, not a
//     stop) and line (longest alias first, so 京浜東北線 is not the Tōhoku Shinkansen).
//  4. Confidence = anchor similarity × slot completeness. Events under `reportThreshold` are dropped.
//
//  Safety (docs/AI.md §1): events are information. The only action they can drive is
//  `AnnouncementNapRule`, which can make a running nap alarm ring *earlier*, never later. A
//  disruption the feed does not show is labelled "unconfirmed" (`AnnouncementFeed`). Audio never
//  reaches this file; transcripts live in memory only.
//

import Foundation

// MARK: - Event

/// What an announcement said.
enum AnnouncementKind: String, Codable, Sendable, CaseIterable {
    /// 番線変更: the train leaves from another platform.
    case platformChange
    /// 運転を見合わせ: service suspended.
    case suspended
    /// 遅れ: a delay.
    case delay
    /// まもなく / 到着: arriving at a station.
    case arriving
    /// 次は: the next stop.
    case nextStop
    /// 停車駅: the stops this train makes.
    case stops
    /// 乗り換え: lines to change to here.
    case transfer
    /// 振替輸送: other lines accept tickets for a disrupted one.
    case substituteTransport

    /// Kinds our status feed can confirm or contradict.
    var isDisruption: Bool { self == .delay || self == .suspended || self == .substituteTransport }
}

/// How an event compares with our own status feed.
enum AnnouncementFeedCheck: String, Codable, Sendable {
    /// The feed has nothing to say about this kind (platforms, stops).
    case notApplicable
    /// The feed also shows trouble on the line.
    case confirmed
    /// The feed shows the line running normally: show the event as "unconfirmed".
    case unconfirmed
    /// No fresh status for the line (or no line known).
    case noData
}

/// One thing heard in an announcement.
struct AnnouncementEvent: Codable, Sendable, Hashable, Identifiable {
    var kind: AnnouncementKind
    /// New platform (番線).
    var platform: Int?
    /// Platform the train was moved from, when the announcement said so.
    var previousPlatform: Int?
    /// Minutes of delay.
    var minutes: Int?
    /// The station (catalog id) for arriving / next stop.
    var stationID: String?
    /// Stations listed (stops).
    var stationIDs: [String]
    /// The line the announcement is about (delay, suspended, substitute transport).
    var line: ShinkansenLine?
    /// Lines named (transfer, substitute transport).
    var lines: [ShinkansenLine]
    /// 0...1.
    var confidence: Double
    /// The transcript the event came from (text only, never audio), trimmed.
    var transcript: String
    var feedCheck: AnnouncementFeedCheck

    init(kind: AnnouncementKind, platform: Int? = nil, previousPlatform: Int? = nil, minutes: Int? = nil,
         stationID: String? = nil, stationIDs: [String] = [], line: ShinkansenLine? = nil,
         lines: [ShinkansenLine] = [], confidence: Double, transcript: String = "",
         feedCheck: AnnouncementFeedCheck = .notApplicable) {
        self.kind = kind
        self.platform = platform
        self.previousPlatform = previousPlatform
        self.minutes = minutes
        self.stationID = stationID
        self.stationIDs = stationIDs
        self.line = line
        self.lines = lines
        self.confidence = min(max(confidence, 0), 1)
        self.transcript = transcript
        self.feedCheck = feedCheck
    }

    /// Same kind and slots = the same news (used to de-duplicate repeats).
    var key: String {
        var parts: [String] = [kind.rawValue]
        parts.append(platform.map { String($0) } ?? "")
        parts.append(previousPlatform.map { String($0) } ?? "")
        parts.append(minutes.map { String($0) } ?? "")
        parts.append(stationID ?? "")
        parts.append(stationIDs.joined(separator: ","))
        parts.append(line?.rawValue ?? "")
        parts.append(lines.map { $0.rawValue }.joined(separator: ","))
        return parts.joined(separator: "|")
    }

    var id: String { key }
}

// MARK: - Spotter

enum AnnouncementSpotter {
    /// An event and where in the transcript it was said.
    typealias Found = (position: Int, event: AnnouncementEvent)

    /// Events below this confidence are not reported.
    static let reportThreshold = 0.45
    /// Longest transcript kept on an event.
    static let transcriptLimit = 160

    struct Context: Sendable, Equatable {
        /// The line the user is on or waiting for (helps nothing but ranking today; kept for the
        /// feed check by the caller).
        var line: ShinkansenLine?

        init(line: ShinkansenLine? = nil) { self.line = line }
    }

    /// Events in one transcript, in the order they were said.
    static func spot(_ transcript: String, context: Context = Context()) -> [AnnouncementEvent] {
        let text = AnnouncementText(transcript)
        guard !text.chars.isEmpty else { return [] }
        let scan = AnnouncementScan(text: text)
        var found: [Found] = []
        found += platformChanges(scan)
        found += delays(scan)
        found += suspensions(scan)
        found += arrivals(scan)
        found += nextStops(scan)
        found += stops(scan)
        found += transfers(scan)
        found += substituteTransport(scan)

        // A list of stops that only repeats the next stop is not news of its own.
        let named = Set(found.filter { $0.event.kind == .nextStop || $0.event.kind == .arriving }
            .compactMap { $0.event.stationID })
        found.removeAll { $0.event.kind == .stops && Set($0.event.stationIDs).isSubset(of: named) }

        // Same news twice in one transcript ("まもなく京都に到着します"): keep the surer one.
        var best: [String: Found] = [:]
        for item in found where item.event.confidence >= reportThreshold {
            if let existing = best[item.event.key], existing.event.confidence >= item.event.confidence { continue }
            best[item.event.key] = item
        }
        let trimmed = trim(transcript)
        return best.values
            .sorted { a, b in
                a.position != b.position ? a.position < b.position : a.event.kind.rawValue < b.event.kind.rawValue
            }
            .map { item in
                var event = item.event
                event.transcript = trimmed
                return event
            }
    }

    static func trim(_ transcript: String) -> String {
        let clean = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count > transcriptLimit else { return clean }
        return String(clean.prefix(transcriptLimit)) + "…"
    }

    // MARK: Anchors

    static let platformChangeForms = ["変更", "へんこう", "変わります", "変わりました",
                                      "platformchange", "trackchange", "changedtotrack", "changedtoplatform"]
    static let delayForms = ["遅れ", "おくれ", "送れ", "後れ", "遅延", "ちえん", "delay", "minuteslate", "minutesbehind"]
    static let suspensionForms = ["運転を見合わせ", "運転見合わせ", "見合わせ", "見合せ", "みあわせ", "運休", "うんきゅう", "運転を中止",
                                  "不通", "suspended"]
    static let arrivalForms = ["まもなく", "間もなく", "到着", "とうちゃく", "willsoonarrive", "willsoonbearriving",
                               "arrivingat", "willsoonmakeabriefstop"]
    static let nextStopForms = ["次は", "つぎは", "次の停車駅は", "つぎのていしゃえきは", "月は", "つきは",
                                "nextstationis", "nextstopis", "nextstation", "nextstop"]
    /// Forms that are ASR mistakes of another word: a little less sure.
    static let misheardForms: Set<String> = ["送れ", "後れ", "月は", "つきは", "振り返え輸送", "振り返り輸送"]
    static let stopsForms = ["停車駅", "ていしゃえき", "止まります", "停まります", "とまります", "停車いたします", "停車します",
                             "willstopat"]
    static let transferForms = ["乗り換え", "乗換え", "乗換", "のりかえ", "乗りかえ", "transfer"]
    static let substituteForms = ["振替輸送", "振り替え輸送", "振替え輸送", "振替", "振り替え", "ふりかえゆそう",
                                  "振り返え輸送", "振り返り輸送", "substitutetransport", "alternativetransport"]

    // MARK: Detectors

    private static func platformChanges(_ s: AnnouncementScan) -> [Found] {
        var out: [Found] = []
        for hit in s.hits(platformChangeForms) {
            // English boards say it later in the sentence ("…will now depart from track 12").
            let window = s.platforms.filter { $0.end > hit.start - 18 && $0.start < hit.end + 40 }
            let mentionsPlatform = s.contains(["番線", "のりば", "ほーむ", "track", "platform"],
                                              from: hit.start - 18, to: hit.end + 40)
            guard !window.isEmpty || mentionsPlatform else { continue }
            var platform: Int?
            var previous: Int?
            let toward = window.filter { s.text.has(["に", "へ"], at: $0.end) }
            if let target = nearest(toward, to: hit) {
                platform = target.value
                previous = window.filter { $0.end <= target.start && s.text.has(["から"], at: $0.end) }.last?.value
            } else if let after = window.filter({ $0.start >= hit.end }).first {
                platform = after.value
            } else if let before = window.filter({ $0.end <= hit.start }).last {
                platform = before.value
            }
            if previous == platform { previous = nil }
            let score = hit.score * (platform == nil ? 0.6 : 0.97)
            out.append((hit.start, AnnouncementEvent(kind: .platformChange, platform: platform,
                                                     previousPlatform: previous, confidence: score)))
        }
        return out
    }

    private static func delays(_ s: AnnouncementScan) -> [Found] {
        var out: [Found] = []
        for hit in s.hits(delayForms) {
            // お乗り遅れのないよう… is not a delay; neither is 遅れはありません.
            if s.text.endsWith(["乗り", "のり", "乗"], before: hit.start) { continue }
            if s.contains(["ありません", "おりません", "ないよう", "のないよう"], from: hit.end, to: hit.end + 7)
                || s.text.has(["なく", "ない"], at: hit.end) { continue }
            // …遅れが出ていましたが、現在は平常通り: over.
            if s.contains(["平常", "へいじょう", "回復", "ていましたが"], from: hit.end, to: hit.end + 30) { continue }
            let minutes = nearest(s.minutes.filter { $0.end > hit.start - 16 && $0.start < hit.end + 14 }, to: hit)
            let line = s.line(before: hit.start, within: 40) ?? s.lines.first
            let score = hit.score * (minutes != nil || line != nil ? 1 : 0.8)
            out.append((hit.start, AnnouncementEvent(kind: .delay, minutes: minutes?.value, line: line?.line,
                                                     confidence: score)))
        }
        return out
    }

    private static func suspensions(_ s: AnnouncementScan) -> [Found] {
        var out: [Found] = []
        for hit in s.hits(suspensionForms) {
            // …見合わせていましたが、運転を再開しました: it's running again.
            if s.contains(["再開", "さいかい", "resumed", "ていましたが", "ておりましたが"], from: hit.end, to: hit.end + 30) {
                continue
            }
            let line = s.line(before: hit.start, within: 40) ?? s.lines.first
            let score = hit.score * (line != nil ? 1 : 0.85)
            out.append((hit.start, AnnouncementEvent(kind: .suspended, line: line?.line, confidence: score)))
        }
        return out
    }

    private static func arrivals(_ s: AnnouncementScan) -> [Found] {
        // まもなく1番線に電車が参ります: a train coming into the platform, not our arrival.
        if s.contains(["参ります", "まいります", "参りました", "まいりました"], from: 0, to: s.text.chars.count) { return [] }
        var out: [Found] = []
        for hit in s.hits(arrivalForms) {
            let candidates = s.stations.filter { !$0.isDirection && $0.end > hit.start - 14 && $0.start < hit.end + 16 }
            guard let station = nearest(candidates, to: hit) else { continue }
            let gap = distance(station, hit)
            let score = hit.score * (gap <= 3 ? 1 : 0.85)
            out.append((hit.start, AnnouncementEvent(kind: .arriving, stationID: station.id, confidence: score)))
        }
        return out
    }

    private static func nextStops(_ s: AnnouncementScan) -> [Found] {
        var out: [Found] = []
        for hit in s.hits(nextStopForms) {
            guard let station = s.stations.first(where: { !$0.isDirection && $0.start >= hit.end && $0.start <= hit.end + 12 })
            else { continue }
            let gap = station.start - hit.end
            let score = hit.score * (gap <= 2 ? 1 : 0.85)
            out.append((hit.start, AnnouncementEvent(kind: .nextStop, stationID: station.id, confidence: score)))
        }
        return out
    }

    private static func stops(_ s: AnnouncementScan) -> [Found] {
        var out: [Found] = []
        for hit in s.hits(stopsForms) {
            // 次の停車駅は… is a next-stop announcement.
            if s.text.endsWith(["次の", "つぎの"], before: hit.start) { continue }
            let listsAfter = s.text.has(["は"], at: hit.end) || hit.form.hasPrefix("停車駅") || hit.form == "ていしゃえき"
                || hit.form == "willstopat"
            let range = listsAfter ? (hit.end, hit.end + 80) : (hit.start - 80, hit.start)
            var ids: [String] = []
            for station in s.stations where !station.isDirection && station.start >= range.0 && station.end <= range.1 {
                if !ids.contains(station.id) { ids.append(station.id) }
            }
            guard !ids.isEmpty else { continue }
            let score = hit.score * (ids.count >= 2 ? 1 : 0.8)
            out.append((hit.start, AnnouncementEvent(kind: .stops, stationIDs: ids, confidence: score)))
        }
        return out
    }

    private static func transfers(_ s: AnnouncementScan) -> [Found] {
        var out: [Found] = []
        for hit in s.hits(transferForms) {
            var lines: [ShinkansenLine] = []
            for mention in s.lines where mention.end > hit.start - 60 && mention.start < hit.end + 30 {
                if !lines.contains(mention.line) { lines.append(mention.line) }
            }
            guard !lines.isEmpty else { continue }
            let station = s.stations.last { !$0.isDirection && $0.end <= hit.start && $0.end > hit.start - 20 }
            out.append((hit.start, AnnouncementEvent(kind: .transfer, stationID: station?.id, lines: lines,
                                                     confidence: hit.score)))
        }
        return out
    }

    private static func substituteTransport(_ s: AnnouncementScan) -> [Found] {
        guard let hit = s.hits(substituteForms).first else { return [] }
        var lines: [ShinkansenLine] = []
        for mention in s.lines where !lines.contains(mention.line) { lines.append(mention.line) }
        // The line named first is the one in trouble ("山手線の運転見合わせに伴い、京浜東北線で…").
        let affected = lines.first
        return [(hit.start, AnnouncementEvent(kind: .substituteTransport, line: affected, lines: lines,
                                              confidence: hit.score))]
    }

    // MARK: Helpers

    /// Characters between two spans (0 when they touch or overlap).
    static func distance(_ a: some AnnouncementSpan, _ b: some AnnouncementSpan) -> Int {
        if a.end <= b.start { return b.start - a.end }
        if b.end <= a.start { return a.start - b.end }
        return 0
    }

    /// The span closest to `anchor`; on a tie, the one said first.
    static func nearest<T: AnnouncementSpan>(_ items: [T], to anchor: some AnnouncementSpan) -> T? {
        var best: T?
        var bestDistance = Int.max
        for item in items {
            let d = distance(item, anchor)
            if d < bestDistance {
                best = item
                bestDistance = d
            }
        }
        return best
    }
}

// MARK: - Spans

protocol AnnouncementSpan {
    /// Character offsets in the normalised text.
    var start: Int { get }
    var end: Int { get }
}

struct AnnouncementAnchorHit: AnnouncementSpan, Sendable, Equatable {
    var start: Int
    var end: Int
    var score: Double
    /// The normalised surface form that matched.
    var form: String
}

struct AnnouncementNumber: AnnouncementSpan, Sendable, Equatable {
    var value: Int
    var start: Int
    var end: Int
}

struct AnnouncementStationMention: AnnouncementSpan, Sendable, Equatable {
    var id: String
    var start: Int
    var end: Int
    /// "東京行き", "新宿方面": where a train goes, not where it is.
    var isDirection: Bool
}

struct AnnouncementLineMention: AnnouncementSpan, Sendable, Equatable {
    var line: ShinkansenLine
    var start: Int
    var end: Int
}

/// The mentions of one transcript, found once.
struct AnnouncementScan {
    let text: AnnouncementText
    let platforms: [AnnouncementNumber]
    let minutes: [AnnouncementNumber]
    let lines: [AnnouncementLineMention]
    let stations: [AnnouncementStationMention]

    init(text: AnnouncementText) {
        self.text = text
        platforms = AnnouncementSlots.platforms(in: text.chars)
        minutes = AnnouncementSlots.minutes(in: text.chars)
        let lines = AnnouncementSlots.lines(in: text.chars)
        self.lines = lines
        stations = AnnouncementSlots.stations(in: text.chars, excluding: lines)
    }

    /// Anchor hits for any of `forms` (raw; normalised here), best first, not overlapping.
    func hits(_ forms: [String]) -> [AnnouncementAnchorHit] {
        var all: [AnnouncementAnchorHit] = []
        for form in forms {
            let pattern = AnnouncementText.normalize(form)
            guard !pattern.isEmpty else { continue }
            let allowed = AnnouncementText.allowedEdits(pattern.count)
            let penalty = AnnouncementSpotter.misheardForms.contains(form) ? 0.9 : 1
            for match in AnnouncementFuzzy.find(pattern, in: text.chars, maxDistance: allowed) {
                let score = (1 - Double(match.distance) / Double(pattern.count + 1)) * penalty
                all.append(AnnouncementAnchorHit(start: match.start, end: match.end, score: score, form: String(pattern)))
            }
        }
        all.sort(by: Self.isBetter)
        var kept: [AnnouncementAnchorHit] = []
        for hit in all where !kept.contains(where: { $0.start < hit.end && hit.start < $0.end }) {
            kept.append(hit)
        }
        return kept.sorted { $0.start < $1.start }
    }

    /// Higher score first, then the longer span, then the earlier one.
    private static func isBetter(_ a: AnnouncementAnchorHit, _ b: AnnouncementAnchorHit) -> Bool {
        if a.score != b.score { return a.score > b.score }
        let lengthA = a.end - a.start
        let lengthB = b.end - b.start
        if lengthA != lengthB { return lengthA > lengthB }
        return a.start < b.start
    }

    /// True when any of `needles` (raw) occurs between the two offsets.
    func contains(_ needles: [String], from: Int, to: Int) -> Bool {
        let lower = max(0, from), upper = min(text.chars.count, to)
        guard lower < upper else { return false }
        let slice = Array(text.chars[lower..<upper])
        return needles.contains { needle in
            let pattern = AnnouncementText.normalize(needle)
            return !pattern.isEmpty && AnnouncementText.indexOf(pattern, in: slice) != nil
        }
    }

    /// The last line named before `offset`, at most `within` characters back.
    func line(before offset: Int, within: Int) -> AnnouncementLineMention? {
        lines.last { $0.end <= offset && $0.end >= offset - within }
    }
}

// MARK: - Normalised text

struct AnnouncementText: Sendable, Equatable {
    let chars: [Character]

    init(_ raw: String) { chars = Self.normalize(raw) }

    var string: String { String(chars) }

    /// Edits allowed when matching a pattern of `length` characters.
    static func allowedEdits(_ length: Int) -> Int { length >= 8 ? 2 : length >= 5 ? 1 : 0 }

    static func normalize(_ raw: String) -> [Character] {
        let folded = SearchKey.foldJapanese(raw).lowercased()
        var kept: [Character] = []
        kept.reserveCapacity(folded.count)
        for ch in folded {
            if let plain = macrons[ch] {
                kept.append(plain)
            } else if keeps(ch) {
                kept.append(ch)
            }
        }
        return repairHomophones(AnnouncementNumerals.normalize(kept))
    }

    private static func keeps(_ ch: Character) -> Bool {
        if ch.isWhitespace { return false }
        if ch.isASCII { return ch.isLetter || ch.isNumber }
        if ch == "ー" || ch == "々" { return true }
        guard let scalar = ch.unicodeScalars.first else { return false }
        return scalar.properties.isAlphabetic
    }

    private static let macrons: [Character: Character] = [
        "ā": "a", "ē": "e", "ī": "i", "ō": "o", "ū": "u", "â": "a", "ê": "e", "î": "i", "ô": "o", "û": "u",
        // Small ヶ/ヵ (市ヶ谷, 霞ヶ関) as ASR often writes them: ケ/カ.
        "ゖ": "け", "ゕ": "か",
    ]

    /// After a digit: ばん/晩 → 番, ふん/ぷん → 分, じかん → 時間, ごう → 号. Then 番 + せん/戦/船/… → 番線.
    static func repairHomophones(_ input: [Character]) -> [Character] {
        var digitsFixed: [Character] = []
        digitsFixed.reserveCapacity(input.count)
        var i = 0
        outer: while i < input.count {
            if let previous = digitsFixed.last, previous.isASCII, previous.isNumber {
                for (wrong, right) in afterDigit where has(Array(wrong), in: input, at: i) {
                    digitsFixed.append(contentsOf: right)
                    i += wrong.count
                    continue outer
                }
            }
            digitsFixed.append(input[i])
            i += 1
        }
        var out: [Character] = []
        out.reserveCapacity(digitsFixed.count)
        i = 0
        outer2: while i < digitsFixed.count {
            out.append(digitsFixed[i])
            if digitsFixed[i] == "番" {
                for wrong in afterBan where has(Array(wrong), in: digitsFixed, at: i + 1) {
                    out.append("線")
                    i += 1 + wrong.count
                    continue outer2
                }
            }
            i += 1
        }
        return out
    }

    private static let afterDigit: [(String, String)] = [
        ("ばん", "番"), ("晩", "番"), ("ふん", "分"), ("ぷん", "分"), ("じかん", "時間"), ("ごう", "号"),
    ]
    /// Heard after 番 where 線 (platform) was meant.
    private static let afterBan = ["のりば", "乗り場", "乗場", "ほーむ", "せん", "戦", "船", "選", "専", "銭", "腺"]

    static func has(_ pattern: [Character], in chars: [Character], at index: Int) -> Bool {
        guard index >= 0, index + pattern.count <= chars.count, !pattern.isEmpty else { return false }
        for k in 0..<pattern.count where chars[index + k] != pattern[k] { return false }
        return true
    }

    static func indexOf(_ pattern: [Character], in chars: [Character]) -> Int? {
        guard !pattern.isEmpty, pattern.count <= chars.count else { return nil }
        for i in 0...(chars.count - pattern.count) where has(pattern, in: chars, at: i) { return i }
        return nil
    }

    /// True when the text at `index` starts with one of `prefixes` (raw).
    func has(_ prefixes: [String], at index: Int) -> Bool {
        prefixes.contains { Self.has(Self.normalize($0), in: chars, at: index) }
    }

    /// True when the text just before `index` ends with one of `suffixes` (raw).
    func endsWith(_ suffixes: [String], before index: Int) -> Bool {
        suffixes.contains { suffix in
            let pattern = Self.normalize(suffix)
            return Self.has(pattern, in: chars, at: index - pattern.count)
        }
    }
}

// MARK: - Numbers

/// Kanji and kana numerals in front of a counter → ASCII digits.
enum AnnouncementNumerals {
    enum Token: Equatable, Sendable {
        case digit(Int)
        case multiplier(Int)
    }

    static let kanji: [Character: Token] = [
        "〇": .digit(0), "零": .digit(0), "一": .digit(1), "二": .digit(2), "三": .digit(3), "四": .digit(4),
        "五": .digit(5), "六": .digit(6), "七": .digit(7), "八": .digit(8), "九": .digit(9),
        "十": .multiplier(10), "百": .multiplier(100), "千": .multiplier(1000),
    ]

    /// Kana numerals as ASR writes them, longest first.
    static let kana: [(text: [Character], token: Token)] = {
        let table: [(String, Token)] = [
            ("きゅう", .digit(9)), ("じゅう", .multiplier(10)), ("じゅっ", .multiplier(10)), ("ひゃく", .multiplier(100)),
            ("びゃく", .multiplier(100)), ("ぴゃく", .multiplier(100)), ("ぜろ", .digit(0)), ("れい", .digit(0)),
            ("いち", .digit(1)), ("いっ", .digit(1)), ("さん", .digit(3)), ("よん", .digit(4)), ("ろく", .digit(6)),
            ("ろっ", .digit(6)), ("なな", .digit(7)), ("しち", .digit(7)), ("はち", .digit(8)), ("はっ", .digit(8)),
            ("じっ", .multiplier(10)), ("に", .digit(2)), ("し", .digit(4)), ("よ", .digit(4)), ("ご", .digit(5)),
            ("く", .digit(9)),
        ]
        return table.map { (text: Array($0.0), token: $0.1) }.sorted { $0.text.count > $1.text.count }
    }()

    /// Counters that make a numeral a number we care about (raw spellings, before repairs).
    static let counters: [[Character]] = ["番", "ばん", "晩", "分", "ふん", "ぷん", "時間", "じかん", "号", "ごう", "両", "りょう"]
        .map { Array($0) }

    /// The value of a run of numeral tokens: 十五 → 15, 二十 → 20, 百二十 → 120, 1,5 → 15.
    static func value(_ tokens: [Token]) -> Int? {
        guard !tokens.isEmpty, tokens.count <= 8 else { return nil }
        var total = 0
        var pending = 0
        var hasPending = false
        for token in tokens {
            switch token {
            case .digit(let d):
                pending = pending * 10 + d
                hasPending = true
            case .multiplier(let m):
                total += (hasPending ? pending : 1) * m
                pending = 0
                hasPending = false
            }
        }
        return total + pending
    }

    static func normalize(_ chars: [Character]) -> [Character] {
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var i = 0
        while i < chars.count {
            var tokens: [(start: Int, length: Int, token: Token)] = []
            var j = i
            while j < chars.count, tokens.count < 8, let next = token(in: chars, at: j) {
                tokens.append((j, next.length, next.token))
                j += next.length
            }
            if !tokens.isEmpty, let counter = counterLength(in: chars, at: j),
               !isIdiom(chars, runStart: i, runEnd: j, counterLength: counter) {
                var first = 0
                // まもなくにばんせん: the く belongs to まもなく. Kana numbers are never read digit by
                // digit, so a kana digit followed by another digit starts with the tail of a word.
                while first < tokens.count - 1, isHiragana(chars[tokens[first].start]),
                      case .digit = tokens[first].token, case .digit = tokens[first + 1].token {
                    first += 1
                }
                if let number = value(tokens[first...].map { $0.token }) {
                    out.append(contentsOf: chars[i..<tokens[first].start])
                    out.append(contentsOf: Array(String(number)))
                    i = j
                    continue
                }
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    private static func token(in chars: [Character], at index: Int) -> (length: Int, token: Token)? {
        let ch = chars[index]
        if ch.isASCII, let d = ch.wholeNumberValue { return (1, .digit(d)) }
        if let token = kanji[ch] { return (1, token) }
        for entry in kana where AnnouncementText.has(entry.text, in: chars, at: index) {
            return (entry.text.count, entry.token)
        }
        return nil
    }

    private static func counterLength(in chars: [Character], at index: Int) -> Int? {
        counters.first { AnnouncementText.has($0, in: chars, at: index) }?.count
    }

    /// 十分ご注意ください ("enough"), 一番前 ("the very front") are words, not numbers.
    private static func isIdiom(_ chars: [Character], runStart: Int, runEnd: Int, counterLength: Int) -> Bool {
        let run = String(chars[runStart..<runEnd])
        let counter = String(chars[runEnd..<(runEnd + counterLength)])
        let next: Character? = runEnd + counterLength < chars.count ? chars[runEnd + counterLength] : nil
        if run == "十", counter == "分", let next, "ごに注なでおお気".contains(next) { return true }
        if run == "一", counter == "番", let next, "前後先近奥端最う".contains(next) { return true }
        if run == "に", counter == "分", next == "か" { return true } // 二手に分かれて
        return false
    }

    static func isHiragana(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        return (0x3041...0x309F).contains(scalar.value)
    }
}

// MARK: - Slots

enum AnnouncementSlots {
    /// "15番線", "15番", "track 15", "platform 15" (1...40).
    static func platforms(in chars: [Character]) -> [AnnouncementNumber] {
        var out: [AnnouncementNumber] = []
        var i = 0
        while i < chars.count {
            guard let run = digitRun(chars, at: i) else { i += 1; continue }
            defer { i = run.end }
            guard run.end < chars.count, chars[run.end] == "番", (1...40).contains(run.value) else { continue }
            let next: Character? = run.end + 1 < chars.count ? chars[run.end + 1] : nil
            if let next, "目手前後人台組地".contains(next) { continue }
            let end = next == "線" ? run.end + 2 : run.end + 1
            out.append(AnnouncementNumber(value: run.value, start: run.start, end: end))
        }
        for word in ["tracknumber", "platformnumber", "track", "platform"] {
            let pattern = Array(word)
            var k = 0
            while let found = AnnouncementText.indexOf(pattern, in: Array(chars[k...])) {
                let after = k + found + pattern.count
                if let run = digitRun(chars, at: after), (1...40).contains(run.value),
                   !out.contains(where: { $0.start <= k + found && k + found < $0.end }) {
                    out.append(AnnouncementNumber(value: run.value, start: k + found, end: run.end))
                }
                k = after
                if k >= chars.count { break }
            }
        }
        return out.sorted { $0.start < $1.start }
    }

    /// Durations: "20分", "1時間20分", "1時間", "20minutes" (1...600). Clock times (10時15分, 15分発) are not.
    static func minutes(in chars: [Character]) -> [AnnouncementNumber] {
        var out: [AnnouncementNumber] = []
        var i = 0
        while i < chars.count {
            guard let run = digitRun(chars, at: i) else { i += 1; continue }
            i = run.end
            if AnnouncementText.has(Array("時間"), in: chars, at: run.end) {
                var total = run.value * 60
                var end = run.end + 2
                if let rest = digitRun(chars, at: end), rest.end < chars.count, chars[rest.end] == "分" {
                    total += rest.value
                    end = rest.end + 1
                }
                i = end
                if (1...600).contains(total) { out.append(AnnouncementNumber(value: total, start: run.start, end: end)) }
            } else if run.end < chars.count, chars[run.end] == "分" {
                let clock = run.start >= 2 && chars[run.start - 1] == "時" && chars[run.start - 2].isNumber
                let next: Character? = run.end + 1 < chars.count ? chars[run.end + 1] : nil
                if clock || next == "発" || next == "着" { continue }
                if (1...600).contains(run.value) {
                    out.append(AnnouncementNumber(value: run.value, start: run.start, end: run.end + 1))
                }
            } else if AnnouncementText.has(Array("min"), in: chars, at: run.end), (1...600).contains(run.value) {
                let end = AnnouncementText.has(Array("minute"), in: chars, at: run.end) ? run.end + 6 : run.end + 3
                out.append(AnnouncementNumber(value: run.value, start: run.start, end: end))
            }
        }
        return out
    }

    /// ASCII digits at `index` (at most 4).
    static func digitRun(_ chars: [Character], at index: Int) -> (value: Int, start: Int, end: Int)? {
        var j = index
        var value = 0
        while j < chars.count, j - index < 4, chars[j].isASCII, let d = chars[j].wholeNumberValue {
            value = value * 10 + d
            j += 1
        }
        guard j > index else { return nil }
        // A longer number (a train number, a year) is not a platform or a delay.
        if j < chars.count, chars[j].isASCII, chars[j].isNumber { return nil }
        if index > 0, chars[index - 1].isASCII, chars[index - 1].isNumber { return nil }
        return (value, index, j)
    }

    // MARK: Lines

    /// Line names, longest first at each position, so 京浜東北線 is not 東北 and 東海道新幹線 is not 東海道線.
    static func lines(in chars: [Character]) -> [AnnouncementLineMention] {
        var out: [AnnouncementLineMention] = []
        var i = 0
        while i < chars.count {
            if let candidates = lineIndex[chars[i]],
               let match = candidates.first(where: { AnnouncementText.has($0.form, in: chars, at: i) }) {
                out.append(AnnouncementLineMention(line: match.line, start: i, end: i + match.form.count))
                i += match.form.count
            } else {
                i += 1
            }
        }
        return out
    }

    /// Extra names people and announcers use.
    static let lineAliases: [ShinkansenLine: [String]] = [
        .yamanote: ["やまのてせん"],
        .keihinTohoku: ["けいひんとうほくせん", "京浜東北根岸線"],
        .chuoRapid: ["中央線", "中央線快速", "中央快速線", "ちゅうおうせん"],
        .chuoSobuLocal: ["総武線各駅停車", "中央総武線", "総武線", "そうぶせん"],
        .sobuRapid: ["総武線快速", "総武快速線"],
        .jobanRapid: ["常磐線", "常磐快速線", "常磐線快速"],
        .jobanLocal: ["常磐線各駅停車", "常磐緩行線"],
        .shonanShinjuku: ["湘南新宿"],
        .uenoTokyo: ["上野東京"],
        .tokyoMonorail: ["モノレール"],
        .metroMarunouchi: ["丸の内線"],
        .toeiAsakusa: ["浅草線"],
        .toeiMita: ["三田線"],
        .toeiShinjuku: ["新宿線"],
        .toeiOedo: ["大江戸線"],
        .tokyuToyoko: ["東横線"],
        .tokyuMeguro: ["目黒線"],
        .tokyuDenEnToshi: ["田園都市線"],
        .keikyuMain: ["京急線"],
        .sotetsuMain: ["相鉄線"],
        .yokohamaBlue: ["市営地下鉄ブルーライン"],
        .tokaido: ["とうかいどうしんかんせん"],
        .tohoku: ["とうほくしんかんせん"],
    ]

    private static let lineIndex: [Character: [(form: [Character], line: ShinkansenLine)]] = {
        var forms: [(form: [Character], line: ShinkansenLine)] = []
        var seen: Set<String> = []
        for line in ShinkansenLine.allCases {
            var names = [line.japaneseFullName, line.fullName]
            if !line.isShinkansen { names.append(line.japaneseName) }
            names += lineAliases[line] ?? []
            for name in names {
                let form = AnnouncementText.normalize(name)
                // Too short to be safe in running text ("ginzaline" is fine, "線" alone is not).
                guard form.count >= 3, seen.insert(String(form)).inserted else { continue }
                forms.append((form, line))
            }
        }
        var index: [Character: [(form: [Character], line: ShinkansenLine)]] = [:]
        for entry in forms { index[entry.form[0], default: []].append(entry) }
        return index.mapValues { $0.sorted { $0.form.count > $1.form.count } }
    }()

    // MARK: Stations

    /// Catalog stations named in the text (kanji, kana readings of 4+ characters, English names of
    /// 4+ letters), longest first, skipping text that is part of a line name (新宿線 is not 新宿).
    static func stations(in chars: [Character], excluding lines: [AnnouncementLineMention] = []) -> [AnnouncementStationMention] {
        var out: [AnnouncementStationMention] = []
        var i = 0
        while i < chars.count {
            if let line = lines.first(where: { $0.start <= i && i < $0.end }) {
                i = line.end
                continue
            }
            if let candidates = stationIndex[chars[i]],
               let match = candidates.first(where: { AnnouncementText.has($0.form, in: chars, at: i) }) {
                let end = i + match.form.count
                let isDirection = ["行", "ゆき", "いき", "方面", "bound", "方"].contains {
                    AnnouncementText.has(Array($0), in: chars, at: end)
                } || AnnouncementText.has(Array("駅行"), in: chars, at: end)
                    || AnnouncementText.has(Array("boundfor"), in: chars, at: i - 8)
                out.append(AnnouncementStationMention(id: match.id, start: i, end: end, isDirection: isDirection))
                i = end
            } else {
                i += 1
            }
        }
        return out
    }

    private static let stationIndex: [Character: [(form: [Character], id: String)]] = {
        var forms: [(form: [Character], id: String)] = []
        var seen: Set<String> = []
        for station in StationCatalog.all {
            let japanese = AnnouncementText.normalize(station.nameJa)
            let kana = AnnouncementText.normalize(station.kana)
            let english = AnnouncementText.normalize(station.nameEn)
            for (form, minimum) in [(japanese, 2), (kana, 4), (english, 4)] where form.count >= minimum {
                if seen.insert(String(form)).inserted { forms.append((form, station.id)) }
            }
        }
        var index: [Character: [(form: [Character], id: String)]] = [:]
        for entry in forms { index[entry.form[0], default: []].append(entry) }
        return index.mapValues { $0.sorted { $0.form.count > $1.form.count } }
    }()
}

// MARK: - Fuzzy substring search

/// Approximate substring matching (Sellers 1980): every place in `text` where `pattern` occurs
/// with at most `maxDistance` edits (insert, delete, substitute).
enum AnnouncementFuzzy {
    struct Match: Equatable, Sendable {
        var start: Int
        var end: Int
        var distance: Int
    }

    /// Non-overlapping matches, the closest ones kept, in text order.
    static func find(_ pattern: [Character], in text: [Character], maxDistance: Int) -> [Match] {
        let m = pattern.count, n = text.count
        guard m > 0, n > 0 else { return [] }
        var previousCost = Array(0...m)
        var previousStart = [Int](repeating: 0, count: m + 1)
        var candidates: [Match] = []
        for j in 1...n {
            var cost = [Int](repeating: 0, count: m + 1)
            var start = [Int](repeating: 0, count: m + 1)
            start[0] = j
            for i in 1...m {
                var best = previousCost[i - 1] + (pattern[i - 1] == text[j - 1] ? 0 : 1)
                var from = previousStart[i - 1]
                if cost[i - 1] + 1 < best {
                    best = cost[i - 1] + 1
                    from = start[i - 1]
                }
                if previousCost[i] + 1 < best {
                    best = previousCost[i] + 1
                    from = previousStart[i]
                }
                cost[i] = best
                start[i] = from
            }
            if cost[m] <= maxDistance, start[m] < j {
                candidates.append(Match(start: start[m], end: j, distance: cost[m]))
            }
            previousCost = cost
            previousStart = start
        }
        candidates.sort { a, b in
            if a.distance != b.distance { return a.distance < b.distance }
            let offA: Int = abs(a.end - a.start - m)
            let offB: Int = abs(b.end - b.start - m)
            if offA != offB { return offA < offB }
            return a.start < b.start
        }
        var kept: [Match] = []
        for match in candidates where !kept.contains(where: { $0.start < match.end && match.start < $0.end }) {
            kept.append(match)
        }
        return kept.sorted { $0.start < $1.start }
    }
}

// MARK: - De-duplication

/// Announcements repeat (Japanese, then English; every few minutes). The same news within
/// `window` seconds is reported once.
struct AnnouncementDeduper: Sendable {
    var window: TimeInterval = 180
    private var lastSeen: [String: Date] = [:]

    init(window: TimeInterval = 180) { self.window = window }

    /// True when `event` is news at `now` (and remembers it).
    mutating func admit(_ event: AnnouncementEvent, at now: Date) -> Bool {
        lastSeen = lastSeen.filter { now.timeIntervalSince($0.value) < window }
        if lastSeen[event.key] != nil { return false }
        lastSeen[event.key] = now
        return true
    }
}

// MARK: - Feed cross-check

enum AnnouncementFeed {
    /// Older statuses say nothing (same rule as WakePlanner).
    static let staleAfter: TimeInterval = 10 * 60

    /// The line an event is about: its own, else the line the user is on.
    static func line(of event: AnnouncementEvent, contextLine: ShinkansenLine?) -> ShinkansenLine? {
        event.line ?? contextLine
    }

    /// A delay we hear for a line our feed shows as normal is "unconfirmed".
    static func check(_ event: AnnouncementEvent, statuses: [ShinkansenLine: LineStatus],
                      contextLine: ShinkansenLine?, now: Date) -> AnnouncementFeedCheck {
        guard event.kind.isDisruption else { return .notApplicable }
        guard let line = line(of: event, contextLine: contextLine), let status = statuses[line], status.line == line,
              now.timeIntervalSince(status.fetchedAt) <= staleAfter,
              status.fetchedAt.timeIntervalSince(now) <= 60 else { return .noData }
        switch status.kind {
        case .delayed, .suspended: return .confirmed
        case .normal: return .unconfirmed
        case .notice, .unknown: return .noData
        }
    }
}

// MARK: - Nap: earlier only

/// What a heard announcement may do to a running nap alarm: ring sooner, never later.
enum AnnouncementNapRule {
    /// Only fairly sure events touch an alarm.
    static let minimumConfidence = 0.7

    /// The latest time the nap alarm should ring given `event`, or nil when the event says
    /// nothing about waking up.
    /// - "まもなく<your stop>" or a stop past yours: now.
    /// - "次は<your stop>": the train has just left the stop before, so it arrives in about that
    ///   leg's scheduled minutes; ring the user's margin before that.
    static func wakeCap(for event: AnnouncementEvent, trip: NapTrip, now: Date) -> Date? {
        guard event.confidence >= minimumConfidence, event.kind == .arriving || event.kind == .nextStop,
              let station = event.stationID else { return nil }
        let route = trip.route
        if station == route.destinationID {
            if event.kind == .arriving { return now }
            let leg: Double = route.segmentMinutes.last ?? 0
            let lead = max(0, leg - Double(NapPlanner.clampMargin(trip.marginMinutes)))
            return now.addingTimeInterval(lead * 60)
        }
        if isPastDestination(station, route: route) { return now }
        return nil
    }

    /// True when `stationID` lies beyond the destination in the direction of travel.
    static func isPastDestination(_ stationID: String, route: NapRoute) -> Bool {
        guard !route.stationIDs.contains(stationID),
              let o = StationCatalog.station(id: route.originID)?.order[route.line],
              let d = StationCatalog.station(id: route.destinationID)?.order[route.line],
              let x = StationCatalog.station(id: stationID)?.order[route.line], o != d else { return false }
        return (d - o) * (x - d) > 0
    }

    /// `plan` with its alarm pulled in to `cap` when that is earlier. Never later.
    static func applying(cap: Date?, to plan: NapPlan, now: Date) -> NapPlan {
        guard let cap else { return plan }
        let earliest = now.addingTimeInterval(NapPlanner.ringNowLead)
        let target = max(cap, earliest)
        guard target < plan.alarmAt else { return plan }
        var capped = plan
        capped.alarmAt = target
        capped.watchTapAt = min(plan.watchTapAt, max(now, target.addingTimeInterval(-NapPlanner.watchLead)))
        if target <= earliest { capped.ringsNow = true }
        return capped
    }
}

// MARK: - Wording

/// Card text from templates (numbers from the event's fields), never from a translation.
enum AnnouncementWording {
    static func stationName(_ id: String, japanese: Bool) -> String {
        guard let station = StationCatalog.station(id: id) else { return id }
        return japanese ? station.nameJa : station.nameEn
    }

    static func headline(_ event: AnnouncementEvent, japanese: Bool) -> String {
        let lineName = event.line.map { $0.localizedFullName(japanese: japanese) }
        switch event.kind {
        case .platformChange:
            guard let platform = event.platform else { return japanese ? "番線変更のお知らせ" : "Platform change announced" }
            if let previous = event.previousPlatform {
                return japanese ? "\(previous)番線から\(platform)番線に変更" : "Platform changed from \(previous) to \(platform)"
            }
            return japanese ? "\(platform)番線に変更" : "Platform changed to \(platform)"
        case .delay:
            switch (lineName, event.minutes) {
            case let (name?, minutes?):
                return japanese ? "\(name)：約\(minutes)分の遅れ" : "\(name): about \(minutes) min delay announced"
            case let (name?, nil):
                return japanese ? "\(name)に遅れ" : "Delay announced on the \(name)"
            case let (nil, minutes?):
                return japanese ? "約\(minutes)分の遅れ" : "About \(minutes) min delay announced"
            case (nil, nil):
                return japanese ? "遅れのお知らせ" : "Delay announced"
            }
        case .suspended:
            guard let lineName else { return japanese ? "運転見合わせ" : "Service suspended" }
            return japanese ? "\(lineName)：運転見合わせ" : "\(lineName) suspended"
        case .arriving:
            let name = event.stationID.map { stationName($0, japanese: japanese) } ?? ""
            return japanese ? "まもなく\(name)" : "Arriving at \(name) soon"
        case .nextStop:
            let name = event.stationID.map { stationName($0, japanese: japanese) } ?? ""
            return japanese ? "次は\(name)" : "Next stop: \(name)"
        case .stops:
            let names = event.stationIDs.map { stationName($0, japanese: japanese) }
            return japanese ? "停車駅：\(names.joined(separator: "、"))" : "Stops: \(names.joined(separator: ", "))"
        case .transfer:
            let names = event.lines.map { $0.localizedFullName(japanese: japanese) }
            return japanese ? "乗り換え：\(names.joined(separator: "、"))" : "Change here for: \(names.joined(separator: ", "))"
        case .substituteTransport:
            let names = event.lines.filter { $0 != event.line }.map { $0.localizedFullName(japanese: japanese) }
            if names.isEmpty {
                return japanese ? "振替輸送を実施中" : "Other lines accept your ticket (振替輸送)"
            }
            return japanese ? "振替輸送：\(names.joined(separator: "、"))"
                            : "Other lines accept your ticket: \(names.joined(separator: ", "))"
        }
    }

    /// The feed comparison in one line, nil when there is nothing to say.
    static func feedNote(_ event: AnnouncementEvent, contextLine: ShinkansenLine?, japanese: Bool) -> String? {
        let line = AnnouncementFeed.line(of: event, contextLine: contextLine)
        let name = line?.localizedFullName(japanese: japanese)
        switch event.feedCheck {
        case .notApplicable:
            return nil
        case .confirmed:
            guard let name else { return nil }
            return japanese ? "運行情報でも\(name)の乱れを確認しています" : "Our feed also shows trouble on the \(name)"
        case .unconfirmed:
            guard let name else { return japanese ? "未確認" : "Unconfirmed" }
            return japanese ? "未確認：運行情報では\(name)は平常運転です"
                            : "Unconfirmed: our feed shows the \(name) running normally"
        case .noData:
            return japanese ? "運行情報とは照合できていません" : "Not checked against our feed yet"
        }
    }
}
