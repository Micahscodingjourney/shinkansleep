//
//  IntelligenceTicket.swift
//  Shinkansleep — Core
//
//  Ticket scan, pure half (docs/AI.md section 6). After Vision OCR and the deterministic
//  `TicketTextParser`, the on-device model is asked only about low-confidence fields, with
//  a schema constrained to candidates found in the OCR text. `TicketFieldFusion` then accepts
//  a model value only when the OCR text itself supports it (evidence check), because a
//  constrained schema is not a guarantee (the Foundation Models forums report `anyOf`
//  values outside the list). The user always confirms the result in the editor.
//

import Foundation

// MARK: - Stations

/// Station lookup and fuzzy matching over `StationCatalog` (every Shinkansen station on all
/// 10 lines, with kanji). English names are folded to plain ASCII ("Shin-Ōsaka" → "Shin-Osaka")
/// because OCR and the parser work on folded text; the editor matches either form.
enum TicketStations {
    /// Shinkansen stations only: tickets are for Shinkansen trips, and the Tokyo commuter
    /// stations in the catalog would only add false matches.
    static let all: [StationInfo] = StationCatalog.all.compactMap { station in
        let lines = station.lines.filter(\.isShinkansen)
        guard !lines.isEmpty else { return nil }
        return StationInfo(english: TicketTextParser.normalize(station.nameEn), japanese: station.nameJa,
                           lines: lines)
    }

    /// Every English and Japanese station name (for Vision `customWords`).
    static var allNames: [String] { all.flatMap { [$0.english, $0.japanese] } }

    /// Comparison key: normalized, lowercased, without spaces, hyphens and apostrophes.
    static func key(_ text: String) -> String {
        TicketTextParser.normalize(text).lowercased().filter { !" -'・".contains($0) }
    }

    /// A station by canonical English or Japanese name (case/macron/hyphen-insensitive).
    static func station(named name: String) -> StationInfo? {
        let k = key(name)
        guard !k.isEmpty else { return nil }
        return all.first { key($0.english) == k || $0.japanese == name.trimmingCharacters(in: .whitespaces) || key($0.japanese) == k }
    }

    /// Stations mentioned in `text`, best first: exact kanji or romaji = 1.0; a romaji word
    /// (or two adjacent words) within edit distance 1 of a name of at least 3 letters = 0.9.
    static func match(_ text: String) -> [(station: StationInfo, score: Double)] {
        let normalized = TicketTextParser.normalize(text)
        let compact = key(text)
        var scores: [String: (StationInfo, Double)] = [:]
        func record(_ station: StationInfo, _ score: Double) {
            if (scores[station.english]?.1 ?? 0) < score { scores[station.english] = (station, score) }
        }
        let lower = normalized.lowercased()
        let words: [String] = GroundingText.matches("[a-z]+", in: lower).map { (m: GroundingText.Match) -> String in
            String(lower[m.range])
        }
        var tokens: [String] = words
        if words.count > 1 {
            for i in 0..<(words.count - 1) {
                let pair: String = words[i] + words[i + 1]
                tokens.append(pair)
            }
        }
        if words.count > 2 {
            for i in 0..<(words.count - 2) {
                let triple: String = words[i] + words[i + 1] + words[i + 2]
                tokens.append(triple)
            }
        }

        for station in all {
            let english = key(station.english)
            if normalized.contains(station.japanese) {
                record(station, 1.0)
            } else if tokens.contains(english) {
                record(station, 1.0)
            } else if english.count >= 3, compact.contains(english), english.count >= 6 {
                // Long names glued to other text ("shinosaka→tokyo").
                record(station, 1.0)
            } else if english.count >= 3, tokens.contains(where: { abs($0.count - english.count) <= 1 && levenshtein($0, english) <= 1 }) {
                record(station, 0.9)
            }
        }
        return scores.values.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.english < $1.0.english }
            .map { (station: $0.0, score: $0.1) }
    }

    /// Edit distance (insert, delete, substitute), two-row DP.
    static func levenshtein(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var previous = Array(0...y.count)
        var current = Array(repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            current[0] = i
            for j in 1...y.count {
                let cost = x[i - 1] == y[j - 1] ? 0 : 1
                let deletion: Int = previous[j] + 1
                let insertion: Int = current[j - 1] + 1
                let substitution: Int = previous[j - 1] + cost
                current[j] = min(deletion, insertion, substitution)
            }
            swap(&previous, &current)
        }
        return previous[y.count]
    }
}

// MARK: - Candidates

/// Values that actually occur in the OCR text. The model may only choose among these.
struct TicketCandidates: Sendable, Equatable {
    var stations: [String] = []
    var trainNames: [String] = []
    var trainNumbers: [Int] = []
    /// "H:MM".
    var times: [String] = []
    /// "M/D".
    var dates: [String] = []

    var isEmpty: Bool { stations.isEmpty && trainNames.isEmpty && trainNumbers.isEmpty && times.isEmpty }

    static func extract(_ lines: [String]) -> TicketCandidates {
        var c = TicketCandidates()
        func add<T: Equatable>(_ value: T, to list: inout [T]) { if !list.contains(value) { list.append(value) } }

        for raw in lines {
            let line = TicketTextParser.normalize(raw)
            let lower = line.lowercased()
            for match in TicketStations.match(line) where match.score >= 0.9 {
                add(match.station.english, to: &c.stations)
            }
            for service in TicketTextParser.services
            where lower.range(of: "(?<![a-z])" + service.english.lowercased() + "(?![a-z])", options: .regularExpression) != nil
                || line.contains(service.japanese) {
                add(service.english, to: &c.trainNames)
            }
            for m in GroundingText.matches(#"(?<!\d)(\d{1,4})\s*号(?!車)"#, in: line) {
                if let n = m.groups[0].flatMap({ Int($0) }) { add(n, to: &c.trainNumbers) }
            }
            for m in GroundingText.matches(#"(?<![a-z])(?:no\.?|#)\s*(\d{1,4})(?!\d)"#, in: lower) {
                if let n = m.groups[0].flatMap({ Int($0) }) { add(n, to: &c.trainNumbers) }
            }
            for time in times(in: line) { add(time, to: &c.times) }
            for m in GroundingText.matches(#"(?<!\d)(\d{1,2})\s*月\s*(\d{1,2})\s*日"#, in: line) {
                if let month = m.groups[0].flatMap({ Int($0) }), let day = m.groups[1].flatMap({ Int($0) }),
                   (1...12).contains(month), (1...31).contains(day) {
                    add("\(month)/\(day)", to: &c.dates)
                }
            }
        }
        return c
    }

    /// "7:05" / "7時5分" → "7:05" (valid clock times only).
    static func times(in line: String) -> [String] {
        GroundingText.matches(#"(?<!\d)(\d{1,2})\s*(?::\s*(\d{2})|時\s*(\d{1,2})\s*分)(?!\d)"#, in: line).compactMap { m in
            guard let hour = m.groups[0].flatMap({ Int($0) }),
                  let minute = m.groups[1].flatMap({ Int($0) }) ?? m.groups[2].flatMap({ Int($0) }),
                  (0...23).contains(hour), (0...59).contains(minute) else { return nil }
            return format(hour: hour, minute: minute)
        }
    }

    static func format(hour: Int, minute: Int) -> String {
        "\(hour):\(minute < 10 ? "0" : "")\(minute)"
    }

    /// "7:05", "07:05", "7時5分" → (7, 5).
    static func parseTime(_ text: String) -> (hour: Int, minute: Int)? {
        guard let first = times(in: TicketTextParser.normalize(text)).first else { return nil }
        let parts = first.split(separator: ":").compactMap { Int($0) }
        return parts.count == 2 ? (parts[0], parts[1]) : nil
    }
}

// MARK: - Model fields

/// What the on-device model extracted (every value constrained to a candidate or "unknown").
struct TicketLLMFields: Sendable, Equatable {
    var trainName: String?
    var trainNumber: Int?
    var from: String?
    var to: String?
    /// "M/D". `TicketDraft` has no date yet, so fusion does not use it.
    var date: String?
    /// "H:MM".
    var departure: String?

    init(trainName: String? = nil, trainNumber: Int? = nil, from: String? = nil, to: String? = nil,
         date: String? = nil, departure: String? = nil) {
        self.trainName = trainName
        self.trainNumber = trainNumber
        self.from = from
        self.to = to
        self.date = date
        self.departure = departure
    }
}

enum TicketLLMPrompt {
    static let version = "ticket-v1"
    static let maxLines = 40

    static let instructions = """
    You read the text of a Japanese Shinkansen ticket or booking screen. Pick each field only \
    from the allowed values; answer unknown when the text does not say it clearly.
    """

    /// The OCR lines, numbered (at most 40).
    static func prompt(lines: [String]) -> String {
        let kept = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(maxLines)
        let numbered = kept.enumerated().map { "\($0.offset + 1). \($0.element)" }
        return "Ticket text:\n" + numbered.joined(separator: "\n")
    }

    /// The value the schema uses for "not on the ticket".
    static let unknown = "unknown"
}

// MARK: - Fusion

enum TicketFieldFusion {
    /// Parser fields at or above this are kept as they are.
    static let keepThreshold = 0.8
    /// Confidence given to an accepted, evidence-supported model value.
    static let modelConfidence = 0.7
    /// Line confidence when the sources disagree.
    static let conflictConfidence = 0.3

    /// Per field: keep the parser value if confident; else take the model value only if the
    /// OCR text supports it; else keep the parser value with its low confidence. Then infer
    /// the line from train name and stations.
    static func merge(parsed: TicketDraft, llm: TicketLLMFields?, ocrText: [String]) -> TicketDraft {
        var draft = parsed
        let lines = ocrText.map(TicketTextParser.normalize)
        let joined = lines.joined(separator: "\n")
        let lower = joined.lowercased()
        func weak(_ field: TicketField) -> Bool { parsed.confidence(for: field) < keepThreshold }
        func usable(_ value: String?) -> String? {
            guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty,
                  v.lowercased() != TicketLLMPrompt.unknown else { return nil }
            return v
        }

        if let llm {
            if weak(.trainName), let name = usable(llm.trainName), let service = supportedService(name, lower: lower, text: joined) {
                draft.trainName = service.english
                draft.confidence[.trainName] = modelConfidence
            }
            if weak(.trainNumber), let number = llm.trainNumber, (1...9999).contains(number),
               !GroundingText.matches("(?<!\\d)\(number)(?!\\d)", in: joined).isEmpty {
                draft.trainNumber = number
                draft.confidence[.trainNumber] = modelConfidence
            }
            if weak(.departureStation), let name = usable(llm.from), let station = supportedStation(name, lines: lines) {
                draft.departureStation = station.english
                draft.confidence[.departureStation] = modelConfidence
            }
            if weak(.arrivalStation), let name = usable(llm.to), let station = supportedStation(name, lines: lines),
               station.english != draft.departureStation {
                draft.arrivalStation = station.english
                draft.confidence[.arrivalStation] = modelConfidence
            }
            if weak(.departureTime), let text = usable(llm.departure), let time = TicketCandidates.parseTime(text),
               lines.contains(where: { TicketCandidates.times(in: $0).contains(TicketCandidates.format(hour: time.hour, minute: time.minute)) }) {
                draft.departureTime = DateComponents(hour: time.hour, minute: time.minute)
                draft.confidence[.departureTime] = modelConfidence
            }
        }

        if let inferred = inferLine(trainName: draft.trainName, departure: draft.departureStation, arrival: draft.arrivalStation),
           draft.confidence(for: .line) < keepThreshold, inferred.confidence >= draft.confidence(for: .line) {
            draft.line = inferred.line
            draft.confidence[.line] = inferred.confidence
        }
        return draft
    }

    /// The service if its English or Japanese name occurs in the OCR text.
    static func supportedService(_ name: String, lower: String, text: String) -> TrainService? {
        guard let service = TicketTextParser.services.first(where: {
            $0.english.lowercased() == name.lowercased() || $0.japanese == name
        }) else { return nil }
        let english = lower.range(of: "(?<![a-z])" + service.english.lowercased() + "(?![a-z])", options: .regularExpression) != nil
        return english || text.contains(service.japanese) ? service : nil
    }

    /// The station if some OCR line matches it with score >= 0.9.
    static func supportedStation(_ name: String, lines: [String]) -> StationInfo? {
        guard let station = TicketStations.station(named: name) else { return nil }
        let found = lines.contains { line in
            TicketStations.match(line).contains { $0.station.english == station.english && $0.score >= 0.9 }
        }
        return found ? station : nil
    }

    /// Through services: a ticket from a station on the first line to one on the second is
    /// served by a train departing on the first.
    static let throughPairs: [(ShinkansenLine, ShinkansenLine)] = [
        (.tokaido, .sanyo), (.sanyo, .tokaido), (.sanyo, .kyushu), (.kyushu, .sanyo),
        (.tohoku, .hokkaido), (.hokkaido, .tohoku), (.tohoku, .yamagata), (.yamagata, .tohoku),
        (.tohoku, .akita), (.akita, .tohoku),
    ]

    /// Line from train name and stations. Train name and departure station agreeing = 0.85
    /// (0.9 with the arrival too); stations only = 0.75 (unique) / 0.5; through service = 0.7;
    /// conflicts = 0.3.
    static func inferLine(trainName: String?, departure: String?, arrival: String?) -> (line: ShinkansenLine, confidence: Double)? {
        let service = trainName.flatMap { name in TicketTextParser.services.first { $0.english == name } }
        let dep = departure.flatMap(TicketStations.station(named:))
        let arr = arrival.flatMap(TicketStations.station(named:))

        if let service, let dep {
            let shared = service.lines.filter { dep.lines.contains($0) }
            // Prefer the shared line the arrival is also on (Sakura Hakata → Kagoshima-Chūō is Kyūshū).
            if let first = shared.first(where: { line in arr?.lines.contains(line) ?? false }) ?? shared.first {
                let arrivalAgrees = arr.map { a in service.lines.contains { a.lines.contains($0) } } ?? false
                return (first, arrivalAgrees ? 0.9 : 0.85)
            }
            return (dep.lines.first ?? service.lines[0], conflictConfidence)
        }
        if let service {
            if let arr, let shared = service.lines.first(where: { arr.lines.contains($0) }) {
                return (shared, service.lines.count == 1 ? 0.8 : 0.6)
            }
            return (service.lines[0], service.lines.count == 1 ? 0.75 : 0.5)
        }
        if let dep, let arr {
            let shared = dep.lines.filter { arr.lines.contains($0) }
            if let first = shared.first { return (first, shared.count == 1 ? 0.75 : 0.5) }
            for l in dep.lines {
                if throughPairs.contains(where: { $0.0 == l && arr.lines.contains($0.1) }) { return (l, 0.7) }
            }
            return (dep.lines.first ?? .tokaido, conflictConfidence)
        }
        if let dep, let first = dep.lines.first {
            return (first, dep.lines.count == 1 ? 0.6 : conflictConfidence)
        }
        return nil
    }
}

// MARK: - Draft helpers

extension TicketDraft {
    /// Fields that set up the alarm.
    static let requiredFields: [TicketField] = [.line, .departureStation, .departureTime, .trainName]

    /// Required fields to highlight in the review sheet (confidence < 0.8).
    var needsReview: [TicketField] {
        Self.requiredFields.filter { confidence(for: $0) < TicketFieldFusion.keepThreshold }
    }

    /// A one-off plan prefilled from the ticket (seat and car are dropped: never saved).
    /// Normal wake = departure − prep − 15 min of slack.
    func toPlanDraft(calendar: Calendar, prepMinutes: Int = 45, id: UUID = UUID()) -> TrainPlan? {
        guard let line, let departureTime, let hour = departureTime.hour, let minute = departureTime.minute else { return nil }
        let departureMinutes = hour * 60 + minute
        let raw = (departureMinutes - prepMinutes - 15) % 1440
        let wakeTotal = raw < 0 ? raw + 1440 : raw
        let label: String
        if let arrivalStation {
            label = "\(trainLabel ?? line.trainName) to \(arrivalStation)"
        } else if let departureStation {
            label = "\(trainLabel ?? line.trainName) from \(departureStation)"
        } else {
            label = trainLabel ?? "\(line.englishName) trip"
        }
        return TrainPlan(id: id, label: label, line: line, departureStation: departureStation ?? "",
                         departureTime: DateComponents(hour: hour, minute: minute), weekdays: [],
                         normalWakeTime: DateComponents(hour: wakeTotal / 60, minute: wakeTotal % 60),
                         prepMinutes: prepMinutes, maxExtraSleepMinutes: TrainPlan.defaultMaxExtraSleepMinutes,
                         isEnabled: true, arrivalStation: arrivalStation)
    }
}
