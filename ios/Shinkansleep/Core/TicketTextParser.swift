//
//  TicketTextParser.swift
//  Shinkansleep — Core
//
//  Deterministic extraction of a Shinkansen ticket from OCR'd text lines (Japanese or
//  English). This is the rule-based first pass: fast, offline, explainable and fully
//  tested. An LLM layer can run on top of it — use `TicketDraft.confidence` to decide
//  which fields need the model, and `TicketTextParser.services` / `.stations` as the
//  closed vocabulary to validate the model's answers against.
//
//  Pipeline: normalize each line (full-width → ASCII, macrons → plain vowels) →
//  find train service + number → times (departure/arrival by 発/着 or Dep/Arr labels,
//  else by order) → car/seat → stations (labels, else order) → line guess (train
//  service lines scored against the stations' lines).
//

import Foundation

// MARK: - Draft

/// A field of `TicketDraft`, used to key confidences.
enum TicketField: String, Codable, Sendable, CaseIterable, CodingKeyRepresentable {
    case trainName, trainNumber, departureStation, arrivalStation, departureTime, arrivalTime, car, seat, line
}

/// What the parser could read from a ticket. Every field is optional; `confidence` holds a
/// 0...1 score per field that was filled (absent = 0).
struct TicketDraft: Codable, Sendable, Equatable {
    /// Canonical English service name, e.g. "Hayabusa".
    var trainName: String?
    /// e.g. 5 for "はやぶさ5号".
    var trainNumber: Int?
    /// Canonical English station names, e.g. "Tokyo", "Shin-Osaka".
    var departureStation: String?
    var arrivalStation: String?
    /// hour, minute.
    var departureTime: DateComponents?
    var arrivalTime: DateComponents?
    var car: Int?
    /// e.g. "12A".
    var seat: String?
    /// Best guess of the line the departure station is on.
    var line: ShinkansenLine?
    var confidence: [TicketField: Double]

    init(trainName: String? = nil, trainNumber: Int? = nil, departureStation: String? = nil,
         arrivalStation: String? = nil, departureTime: DateComponents? = nil, arrivalTime: DateComponents? = nil,
         car: Int? = nil, seat: String? = nil, line: ShinkansenLine? = nil, confidence: [TicketField: Double] = [:]) {
        self.trainName = trainName
        self.trainNumber = trainNumber
        self.departureStation = departureStation
        self.arrivalStation = arrivalStation
        self.departureTime = departureTime
        self.arrivalTime = arrivalTime
        self.car = car
        self.seat = seat
        self.line = line
        self.confidence = confidence
    }

    /// Confidence for `field`, 0 when it was not found.
    func confidence(for field: TicketField) -> Double { confidence[field] ?? 0 }

    /// Fields that were not found.
    var missingFields: [TicketField] { TicketField.allCases.filter { confidence[$0] == nil } }

    /// Fields below `threshold` (including missing ones): candidates for an LLM pass or a
    /// question to the user.
    func uncertainFields(below threshold: Double) -> [TicketField] {
        TicketField.allCases.filter { confidence(for: $0) < threshold }
    }

    /// e.g. "Hayabusa 5".
    var trainLabel: String? {
        guard let trainName else { return nil }
        return trainNumber.map { "\(trainName) \($0)" } ?? trainName
    }

    /// Enough to prefill a plan: a line and a departure time.
    var isUsable: Bool { line != nil && departureTime != nil }
}

// MARK: - Vocabulary

/// A Shinkansen service (train name).
struct TrainService: Sendable, Equatable {
    var english: String
    var japanese: String
    /// Lines the service runs on, primary first.
    var lines: [ShinkansenLine]
}

/// A major Shinkansen station.
struct StationInfo: Sendable, Equatable {
    var english: String
    var japanese: String
    /// Lines serving the station (including through-running services).
    var lines: [ShinkansenLine]
}

// MARK: - Parser

enum TicketTextParser {
    /// Every Shinkansen service name.
    static let services: [TrainService] = [
        TrainService(english: "Nozomi", japanese: "のぞみ", lines: [.tokaido, .sanyo]),
        TrainService(english: "Hikari", japanese: "ひかり", lines: [.tokaido, .sanyo]),
        TrainService(english: "Kodama", japanese: "こだま", lines: [.tokaido, .sanyo]),
        TrainService(english: "Hayabusa", japanese: "はやぶさ", lines: [.tohoku, .hokkaido]),
        TrainService(english: "Hayate", japanese: "はやて", lines: [.tohoku, .hokkaido]),
        TrainService(english: "Yamabiko", japanese: "やまびこ", lines: [.tohoku]),
        TrainService(english: "Nasuno", japanese: "なすの", lines: [.tohoku]),
        TrainService(english: "Komachi", japanese: "こまち", lines: [.akita]),
        TrainService(english: "Tsubasa", japanese: "つばさ", lines: [.yamagata]),
        TrainService(english: "Toki", japanese: "とき", lines: [.joetsu]),
        TrainService(english: "Tanigawa", japanese: "たにがわ", lines: [.joetsu]),
        TrainService(english: "Kagayaki", japanese: "かがやき", lines: [.hokuriku]),
        TrainService(english: "Hakutaka", japanese: "はくたか", lines: [.hokuriku]),
        TrainService(english: "Asama", japanese: "あさま", lines: [.hokuriku]),
        TrainService(english: "Tsurugi", japanese: "つるぎ", lines: [.hokuriku]),
        TrainService(english: "Mizuho", japanese: "みずほ", lines: [.sanyo, .kyushu]),
        TrainService(english: "Sakura", japanese: "さくら", lines: [.sanyo, .kyushu]),
        TrainService(english: "Tsubame", japanese: "つばめ", lines: [.kyushu]),
        TrainService(english: "Kamome", japanese: "かもめ", lines: [.nishiKyushu]),
    ]

    private static let eastTrunk: [ShinkansenLine] = [.tohoku, .yamagata, .akita, .joetsu, .hokuriku]

    /// Major stations (ja + en) and the lines that serve them.
    static let stations: [StationInfo] = [
        StationInfo(english: "Tokyo", japanese: "東京", lines: [.tokaido] + eastTrunk),
        StationInfo(english: "Ueno", japanese: "上野", lines: eastTrunk),
        StationInfo(english: "Omiya", japanese: "大宮", lines: eastTrunk),
        StationInfo(english: "Shinagawa", japanese: "品川", lines: [.tokaido]),
        StationInfo(english: "Shin-Yokohama", japanese: "新横浜", lines: [.tokaido]),
        StationInfo(english: "Odawara", japanese: "小田原", lines: [.tokaido]),
        StationInfo(english: "Shizuoka", japanese: "静岡", lines: [.tokaido]),
        StationInfo(english: "Hamamatsu", japanese: "浜松", lines: [.tokaido]),
        StationInfo(english: "Nagoya", japanese: "名古屋", lines: [.tokaido]),
        StationInfo(english: "Kyoto", japanese: "京都", lines: [.tokaido]),
        StationInfo(english: "Shin-Osaka", japanese: "新大阪", lines: [.tokaido, .sanyo]),
        StationInfo(english: "Shin-Kobe", japanese: "新神戸", lines: [.sanyo]),
        StationInfo(english: "Okayama", japanese: "岡山", lines: [.sanyo]),
        StationInfo(english: "Hiroshima", japanese: "広島", lines: [.sanyo]),
        StationInfo(english: "Kokura", japanese: "小倉", lines: [.sanyo]),
        StationInfo(english: "Hakata", japanese: "博多", lines: [.sanyo, .kyushu]),
        StationInfo(english: "Kumamoto", japanese: "熊本", lines: [.kyushu]),
        StationInfo(english: "Kagoshima-Chuo", japanese: "鹿児島中央", lines: [.kyushu]),
        StationInfo(english: "Takeo-Onsen", japanese: "武雄温泉", lines: [.nishiKyushu]),
        StationInfo(english: "Nagasaki", japanese: "長崎", lines: [.nishiKyushu]),
        StationInfo(english: "Utsunomiya", japanese: "宇都宮", lines: [.tohoku]),
        StationInfo(english: "Koriyama", japanese: "郡山", lines: [.tohoku]),
        StationInfo(english: "Fukushima", japanese: "福島", lines: [.tohoku, .yamagata]),
        StationInfo(english: "Sendai", japanese: "仙台", lines: [.tohoku]),
        StationInfo(english: "Morioka", japanese: "盛岡", lines: [.tohoku, .akita]),
        StationInfo(english: "Shin-Aomori", japanese: "新青森", lines: [.tohoku, .hokkaido]),
        StationInfo(english: "Shin-Hakodate-Hokuto", japanese: "新函館北斗", lines: [.hokkaido]),
        StationInfo(english: "Yamagata", japanese: "山形", lines: [.yamagata]),
        StationInfo(english: "Shinjo", japanese: "新庄", lines: [.yamagata]),
        StationInfo(english: "Akita", japanese: "秋田", lines: [.akita]),
        StationInfo(english: "Takasaki", japanese: "高崎", lines: [.joetsu, .hokuriku]),
        StationInfo(english: "Echigo-Yuzawa", japanese: "越後湯沢", lines: [.joetsu]),
        StationInfo(english: "Niigata", japanese: "新潟", lines: [.joetsu]),
        StationInfo(english: "Karuizawa", japanese: "軽井沢", lines: [.hokuriku]),
        StationInfo(english: "Nagano", japanese: "長野", lines: [.hokuriku]),
        StationInfo(english: "Toyama", japanese: "富山", lines: [.hokuriku]),
        StationInfo(english: "Kanazawa", japanese: "金沢", lines: [.hokuriku]),
        StationInfo(english: "Fukui", japanese: "福井", lines: [.hokuriku]),
        StationInfo(english: "Tsuruga", japanese: "敦賀", lines: [.hokuriku]),
    ]

    // MARK: Entry points

    /// Parses a whole OCR result (split on newlines).
    static func parse(text: String) -> TicketDraft {
        parse(lines: text.components(separatedBy: .newlines))
    }

    /// Parses ticket text, one OCR line per element.
    static func parse(lines rawLines: [String]) -> TicketDraft {
        let lines = rawLines.map(normalize)
        var draft = TicketDraft()

        let service = findService(in: lines)
        if let service {
            draft.trainName = service.service.english
            draft.confidence[.trainName] = service.confidence
            if let number = service.number {
                draft.trainNumber = number
                draft.confidence[.trainNumber] = service.numberConfidence
            }
        }
        if draft.trainNumber == nil, let number = findStandaloneTrainNumber(in: lines) {
            draft.trainNumber = number
            draft.confidence[.trainNumber] = 0.6
        }

        let times = findTimes(in: lines)
        if let dep = times.departure {
            draft.departureTime = DateComponents(hour: dep.hour, minute: dep.minute)
            draft.confidence[.departureTime] = dep.confidence
        }
        if let arr = times.arrival {
            draft.arrivalTime = DateComponents(hour: arr.hour, minute: arr.minute)
            draft.confidence[.arrivalTime] = arr.confidence
        }

        if let car = findCar(in: lines) {
            draft.car = car.value
            draft.confidence[.car] = car.confidence
        }
        if let seat = findSeat(in: lines) {
            draft.seat = seat.value
            draft.confidence[.seat] = seat.confidence
        }

        let route = findStations(in: lines)
        if let dep = route.departure {
            draft.departureStation = dep.station.english
            draft.confidence[.departureStation] = dep.confidence
        }
        if let arr = route.arrival {
            draft.arrivalStation = arr.station.english
            draft.confidence[.arrivalStation] = arr.confidence
        }

        if let guess = guessLine(service: service?.service, departure: route.departure?.station,
                                 arrival: route.arrival?.station) {
            draft.line = guess.line
            draft.confidence[.line] = guess.confidence
        }
        return draft
    }

    // MARK: Normalization

    /// Full-width ASCII (０-９, Ａ-Ｚ, ：, etc.) → ASCII, ideographic space → space, dashes →
    /// "-", macron vowels (ō, ū, …) → plain vowels. Japanese text is kept as is.
    static func normalize(_ line: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in line.unicodeScalars {
            switch scalar.value {
            case 0xFF01...0xFF5E:
                if let ascii = Unicode.Scalar(scalar.value - 0xFEE0) { scalars.append(ascii) }
            case 0x3000:
                scalars.append(" ")
            case 0x2010...0x2015, 0x2212:
                scalars.append("-")
            default:
                if let plain = macrons[scalar] { scalars.append(plain) } else { scalars.append(scalar) }
            }
        }
        return String(scalars)
    }

    private static let macrons: [Unicode.Scalar: Unicode.Scalar] = [
        "ā": "a", "ē": "e", "ī": "i", "ō": "o", "ū": "u", "â": "a", "ô": "o", "û": "u",
        "Ā": "A", "Ē": "E", "Ī": "I", "Ō": "O", "Ū": "U", "Ô": "O", "Û": "U",
    ]

    // MARK: Train service

    private struct ServiceMatch {
        var service: TrainService
        var number: Int?
        var confidence: Double
        var numberConfidence: Double
        var lineIndex: Int
        var position: Int
    }

    private static func findService(in lines: [String]) -> ServiceMatch? {
        var best: ServiceMatch?
        func consider(_ match: ServiceMatch) {
            guard let current = best else { best = match; return }
            if match.confidence > current.confidence
                || (match.confidence == current.confidence
                    && (match.lineIndex, match.position) < (current.lineIndex, current.position)) {
                best = match
            }
        }

        for (index, line) in lines.enumerated() {
            for service in services {
                // Japanese: the kana name, not inside a longer hiragana word, optionally "123号".
                for range in allRanges(of: service.japanese, in: line)
                where !isHiragana(before: range.lowerBound, in: line) && !isHiragana(at: range.upperBound, in: line) {
                    let rest = String(line[range.upperBound...])
                    let number = find(#"^\s*(\d{1,4})\s*号(?!車)"#, in: rest).first.flatMap { int(rest, $0.groups[0]) }
                    let shortName = service.japanese.count <= 2
                    consider(ServiceMatch(service: service, number: number,
                                          confidence: number != nil ? 0.95 : (shortName ? 0.6 : 0.8),
                                          numberConfidence: 0.95, lineIndex: index,
                                          position: line.distance(from: line.startIndex, to: range.lowerBound)))
                }
                // English: whole word, optionally followed by "No. 5" / "#5" / "5".
                let pattern = "(?<![a-z])" + service.english
                    + #"(?![a-z])(?:\s*(?:no\.?|#|number)?\s*(\d{1,4})(?![\d:]))?"#
                for match in find(pattern, in: line) {
                    let number = int(line, match.groups[0])
                    consider(ServiceMatch(service: service, number: number,
                                          confidence: number != nil ? 0.95 : 0.8, numberConfidence: 0.9,
                                          lineIndex: index,
                                          position: line.distance(from: line.startIndex, to: match.range.lowerBound)))
                }
            }
        }
        return best
    }

    /// "123号" (not 号車) or "Train No. 123" anywhere.
    private static func findStandaloneTrainNumber(in lines: [String]) -> Int? {
        for line in lines {
            if let m = find(#"(?<!\d)(\d{1,4})\s*号(?!車)"#, in: line).first, let n = int(line, m.groups[0]) { return n }
            if let m = find(#"(?<![a-z])train\s*(?:no\.?|#|number)\s*(\d{1,4})(?!\d)"#, in: line).first,
               let n = int(line, m.groups[0]) { return n }
        }
        return nil
    }

    // MARK: Times

    private struct TimeMatch {
        var hour: Int
        var minute: Int
        var confidence: Double
    }

    private static func findTimes(in lines: [String]) -> (departure: TimeMatch?, arrival: TimeMatch?) {
        var departure: TimeMatch?
        var arrival: TimeMatch?
        var unlabeled: [TimeMatch] = []

        for line in lines {
            var previousEnd = line.startIndex
            for match in find(#"(?<!\d)(\d{1,2})\s*(?::\s*(\d{2})|時\s*(\d{1,2})\s*分)(?!\d)"#, in: line) {
                defer { previousEnd = match.range.upperBound }
                guard let hour = int(line, match.groups[0]),
                      let minute = int(line, match.groups[1]) ?? int(line, match.groups[2]),
                      (0...23).contains(hour), (0...59).contains(minute) else { continue }
                let role = suffixRole(line[match.range.upperBound...])
                    ?? prefixRole(line[previousEnd..<match.range.lowerBound], bareJapanese: true, fromTo: false)
                switch role {
                case .departure?:
                    if departure == nil { departure = TimeMatch(hour: hour, minute: minute, confidence: 0.95) }
                case .arrival?:
                    if arrival == nil { arrival = TimeMatch(hour: hour, minute: minute, confidence: 0.95) }
                case nil:
                    unlabeled.append(TimeMatch(hour: hour, minute: minute, confidence: 0))
                }
            }
        }

        // Tickets print departure before arrival.
        var rest = unlabeled[...]
        if departure == nil, let first = rest.popFirst() {
            departure = TimeMatch(hour: first.hour, minute: first.minute, confidence: 0.6)
        }
        if arrival == nil, let next = rest.popFirst() {
            arrival = TimeMatch(hour: next.hour, minute: next.minute, confidence: 0.5)
        }
        return (departure, arrival)
    }

    // MARK: Car & seat

    private static func findCar(in lines: [String]) -> (value: Int, confidence: Double)? {
        for pattern in [#"(?<!\d)(\d{1,2})\s*号車"#, #"(?<![a-z])car\s*(?:no\.?\s*)?(\d{1,2})(?!\d)"#] {
            for line in lines {
                if let m = find(pattern, in: line).first, let car = int(line, m.groups[0]), car > 0 {
                    return (car, 0.95)
                }
            }
        }
        return nil
    }

    private static func findSeat(in lines: [String]) -> (value: String, confidence: Double)? {
        let labeled: [(String, Double)] = [
            (#"(?<!\d)(\d{1,2})\s*番\s*([a-e])(?![a-z])"#, 0.95),
            (#"(?<![a-z])seat\s*(?:no\.?\s*)?(\d{1,2})\s*-?\s*([a-e])(?![a-z])"#, 0.95),
            (#"(?<!\d)(\d{1,2})\s*([a-e])\s*席"#, 0.9),
        ]
        for (pattern, confidence) in labeled {
            for line in lines {
                if let m = find(pattern, in: line).first, let seat = seatString(line, m) { return (seat, confidence) }
            }
        }
        // A bare "12A": more believable next to a car number.
        for line in lines {
            if let m = find(#"(?<![0-9A-Za-z])(\d{1,2})([A-E])(?![0-9A-Za-z])"#, in: line, caseInsensitive: false).first,
               let seat = seatString(line, m) {
                let hasCar = !find(#"号車|(?<![a-z])car(?![a-z])"#, in: line).isEmpty
                return (seat, hasCar ? 0.75 : 0.5)
            }
        }
        return nil
    }

    private static func seatString(_ line: String, _ match: RegexMatch) -> String? {
        guard let row = int(line, match.groups[0]), row > 0, let letter = text(line, match.groups[1]) else { return nil }
        return "\(row)\(letter.uppercased())"
    }

    // MARK: Stations

    private struct StationMention {
        var station: StationInfo
        var lineIndex: Int
        var range: Range<String.Index>
        var role: Role?
    }

    private struct StationPick {
        var station: StationInfo
        var confidence: Double
    }

    private static func findStations(in lines: [String]) -> (departure: StationPick?, arrival: StationPick?) {
        var mentions: [StationMention] = []
        for (index, line) in lines.enumerated() {
            var found: [(StationInfo, Range<String.Index>)] = []
            for station in stations {
                for range in allRanges(of: station.japanese, in: line) { found.append((station, range)) }
                let english = "(?<![a-z])" + station.english.split(separator: "-").joined(separator: "[- ]?") + "(?![a-z])"
                for match in find(english, in: line) { found.append((station, match.range)) }
            }
            // Leftmost first, longer first; drop overlaps (東京都 → 東京, not 京都) and line names
            // such as "山形新幹線" / "Yamagata Shinkansen".
            found.sort {
                $0.1.lowerBound != $1.1.lowerBound
                    ? $0.1.lowerBound < $1.1.lowerBound
                    : line.distance(from: $0.1.lowerBound, to: $0.1.upperBound) > line.distance(from: $1.1.lowerBound, to: $1.1.upperBound)
            }
            var previousEnd = line.startIndex
            for (station, range) in found where range.lowerBound >= previousEnd {
                let after = line[range.upperBound...].drop(while: { $0 == " " })
                if after.hasPrefix("新幹線") || after.lowercased().hasPrefix("shinkansen") { continue }
                let role = prefixRole(line[previousEnd..<range.lowerBound], bareJapanese: false, fromTo: true)
                    ?? suffixRole(line[range.upperBound...])
                mentions.append(StationMention(station: station, lineIndex: index, range: range, role: role))
                previousEnd = range.upperBound
            }
        }

        var departure = mentions.first { $0.role == .departure }.map { StationPick(station: $0.station, confidence: 0.9) }
        var arrival = mentions.first { $0.role == .arrival && $0.station != departure?.station }
            .map { StationPick(station: $0.station, confidence: 0.9) }

        // Unlabeled: first distinct station departs, the next distinct one arrives.
        var depMention: StationMention?
        if departure == nil, let first = mentions.first(where: { $0.role == nil && $0.station != arrival?.station }) {
            departure = StationPick(station: first.station, confidence: 0.6)
            depMention = first
        }
        func isAfterDeparture(_ mention: StationMention) -> Bool {
            guard let dep = depMention else { return true }
            if mention.lineIndex != dep.lineIndex { return mention.lineIndex > dep.lineIndex }
            return mention.range.lowerBound > dep.range.lowerBound
        }
        if arrival == nil,
           let next = mentions.first(where: { mention in
               mention.role == nil && mention.station != departure?.station && isAfterDeparture(mention)
           }) {
            var confidence = 0.6
            if let dep = depMention, dep.lineIndex == next.lineIndex {
                let between = lines[dep.lineIndex][dep.range.upperBound..<next.range.lowerBound]
                if ["→", "->", "⇒", "=>", "~", "〜", "▶", "➡"].contains(where: { between.contains($0) }) {
                    confidence = 0.8
                    departure?.confidence = 0.8
                }
            }
            arrival = StationPick(station: next.station, confidence: confidence)
        }
        if arrival == nil, depMention != nil { departure?.confidence = 0.4 }
        return (departure, arrival)
    }

    // MARK: Line guess

    /// Scores candidate lines: departure station +2, arrival station +1. Candidates are the
    /// service's lines (primary first) or, without a service, every line.
    private static func guessLine(service: TrainService?, departure: StationInfo?,
                                  arrival: StationInfo?) -> (line: ShinkansenLine, confidence: Double)? {
        let candidates = service?.lines ?? ShinkansenLine.allCases.filter(\.isShinkansen)
        func score(_ line: ShinkansenLine) -> Int {
            (departure?.lines.contains(line) == true ? 2 : 0) + (arrival?.lines.contains(line) == true ? 1 : 0)
        }
        var bestLine: ShinkansenLine?
        var bestScore = -1
        for line in candidates where score(line) > bestScore {
            bestLine = line
            bestScore = score(line)
        }
        guard let line = bestLine else { return nil }

        if service != nil {
            return (line, bestScore == 3 ? 0.95 : (bestScore > 0 ? 0.85 : 0.75))
        }
        guard bestScore > 0 else { return nil }
        let tied = candidates.filter { score($0) == bestScore }.count
        if bestScore == 3 { return (line, tied == 1 ? 0.75 : 0.5) }
        return (line, tied == 1 ? 0.5 : 0.3)
    }

    // MARK: Roles

    enum Role: Sendable, Equatable { case departure, arrival }

    /// A Japanese label directly after a match: "7:12発", "東京 着", "(発)". (English labels
    /// precede their value — "Dep 7:12" — so they are only read by `prefixRole`; reading them
    /// as suffixes would misread "Dep 06:16 Arr 08:46".)
    static func suffixRole(_ text: Substring) -> Role? {
        let rest = text.drop(while: { $0 == " " || $0 == "(" || $0 == "（" })
        if rest.hasPrefix("発行") || rest.hasPrefix("発売") { return nil }
        if rest.hasPrefix("発") { return .departure }
        if rest.hasPrefix("着") { return .arrival }
        return nil
    }

    /// The last role keyword in the text before a match ("Departure: ", "From ", "着駅 ").
    /// `bareJapanese` also accepts a lone 発/着; `fromTo` also accepts from/to.
    static func prefixRole(_ text: Substring, bareJapanese: Bool, fromTo: Bool) -> Role? {
        let s = String(text).replacingOccurrences(of: "発行", with: "  ").replacingOccurrences(of: "発売", with: "  ")
        var depWords = ["発駅", "乗車駅", "出発", "発車"]
        var arrWords = ["着駅", "降車駅", "到着"]
        if bareJapanese {
            depWords.append("発")
            arrWords.append("着")
        }
        var depPattern = #"(?<![a-z])(?:dep(?:art(?:ure|s)?)?|leaves?)(?![a-z])"#
        var arrPattern = #"(?<![a-z])(?:arr(?:ival|ives?)?)(?![a-z])"#
        if fromTo {
            depPattern = #"(?<![a-z])(?:dep(?:art(?:ure|s)?)?|leaves?|from)(?![a-z])"#
            arrPattern = #"(?<![a-z])(?:arr(?:ival|ives?)?|to)(?![a-z])"#
        }
        let dep = lastPosition(of: depWords, pattern: depPattern, in: s)
        let arr = lastPosition(of: arrWords, pattern: arrPattern, in: s)
        switch (dep, arr) {
        case (nil, nil): return nil
        case (.some, nil): return .departure
        case (nil, .some): return .arrival
        case let (d?, a?): return d > a ? .departure : .arrival
        }
    }

    private static func lastPosition(of words: [String], pattern: String, in s: String) -> String.Index? {
        var last: String.Index?
        for word in words {
            if let r = s.range(of: word, options: .backwards), last.map({ r.lowerBound > $0 }) ?? true {
                last = r.lowerBound
            }
        }
        if let m = find(pattern, in: s).last, last.map({ m.range.lowerBound > $0 }) ?? true {
            last = m.range.lowerBound
        }
        return last
    }

    // MARK: Text helpers

    private struct RegexMatch {
        var range: Range<String.Index>
        /// Capture groups 1...n (index 0 = group 1); nil when a group did not participate.
        var groups: [Range<String.Index>?]
    }

    private static func find(_ pattern: String, in text: String, caseInsensitive: Bool = true) -> [RegexMatch] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []) else {
            return []
        }
        let whole = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: whole).compactMap { result in
            guard let range = Range(result.range, in: text) else { return nil }
            let groups = (0..<result.numberOfRanges).dropFirst().map { Range(result.range(at: $0), in: text) }
            return RegexMatch(range: range, groups: Array(groups) + Array(repeating: nil, count: 3))
        }
    }

    private static func text(_ line: String, _ range: Range<String.Index>?) -> String? {
        range.map { String(line[$0]) }
    }

    private static func int(_ line: String, _ range: Range<String.Index>?) -> Int? {
        text(line, range).flatMap { Int($0) }
    }

    private static func allRanges(of needle: String, in haystack: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var start = haystack.startIndex
        while start < haystack.endIndex, let r = haystack.range(of: needle, range: start..<haystack.endIndex) {
            ranges.append(r)
            start = r.upperBound
        }
        return ranges
    }

    private static func isHiragana(_ character: Character) -> Bool {
        character.unicodeScalars.first.map { (0x3041...0x309F).contains($0.value) } ?? false
    }

    private static func isHiragana(before index: String.Index, in s: String) -> Bool {
        index > s.startIndex && isHiragana(s[s.index(before: index)])
    }

    private static func isHiragana(at index: String.Index, in s: String) -> Bool {
        index < s.endIndex && isHiragana(s[index])
    }
}
