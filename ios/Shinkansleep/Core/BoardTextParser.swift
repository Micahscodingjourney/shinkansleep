//
//  BoardTextParser.swift
//  Shinkansleep — Core
//
//  Wave 3 (camera), docs/WAVE3.md §3: the departure-board reader's pure half.
//
//  The camera (Intelligence/BoardScan) turns a photo of a station departure board into OCR
//  lines with boxes. Everything after that lives here, deterministic and Linux-tested:
//
//  1. `assembleRows`: OCR fragments → board rows (fragments whose boxes overlap vertically by
//     at least half a line height are one row, read left to right).
//  2. `parse`: each row → `BoardRow` (scheduled time, train type, train number, destination,
//     platform, delay or suspension), Japanese and English boards, Shinkansen and commuter
//     lines. OCR noise is repaired only where the context makes it unambiguous: O/o/I/l/| next
//     to digits become 0/1 ("l4番線", "7:3O"); 0/1 glued to letters become o/i ("N0ZOMI").
//     Repaired fields keep a confidence below 0.8 so the card asks the user to check them.
//     Rows come back in departure order (midnight-safe), whatever order the OCR read them.
//  3. `BoardMatcher`: which row is "your train" (the plan's departure, else the next train
//     towards the plan's destination, else the next departure).
//  4. `BoardCandidates` / `BoardFieldFusion`: the optional on-device model may only fill a
//     low-confidence field of that row, choosing among values literally in the OCR text, and
//     its answer is re-checked against the text (same pattern as ticket scan, docs/AI.md §6).
//  5. `BoardCrossCheck`: the board against our line status and the user's plan.
//  6. `BoardCardText`: the card sentence, checked by `NumberConsistencyChecker` (every number
//     must come from the board text or from code).
//  7. `BoardPin` / `BoardNapHandoff`: "Use this for my plan" (a one-off note of today's train
//     and platform) and the hand-off to the nap alarm.
//
//  Nothing here can move an alarm: the board only informs. Pure Foundation (Linux-compiled).
//

import Foundation

// MARK: - OCR input

/// A box in normalized image coordinates, origin top-left, y growing downward.
struct BoardBox: Sendable, Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    var midY: Double { y + height / 2 }
    var maxY: Double { y + height }
}

/// One OCR observation: a text fragment, Vision's confidence and (when known) its box.
struct BoardOCRLine: Sendable, Equatable {
    var text: String
    /// 0...1.
    var confidence: Double
    /// nil when the text is already a whole row (fixtures, table cells).
    var box: BoardBox?

    init(_ text: String, confidence: Double = 1, box: BoardBox? = nil) {
        self.text = text
        self.confidence = confidence
        self.box = box
    }
}

/// One assembled board row (fragments joined left to right).
struct BoardTextRow: Sendable, Equatable {
    var text: String
    /// The lowest OCR confidence among its fragments.
    var confidence: Double
}

// MARK: - Output

/// A field of `BoardRow`, used to key confidences.
enum BoardField: String, Codable, Sendable, CaseIterable, CodingKeyRepresentable {
    case time, service, trainNumber, destination, platform, status, line
}

/// What the board says about one train.
enum BoardTrainStatus: Sendable, Equatable {
    case unknown
    case onTime
    /// minutes nil = "delayed" without a number.
    case delayed(minutes: Int?)
    case suspended
    case cancelled

    var delayMinutes: Int? {
        if case .delayed(let minutes) = self { return minutes }
        return nil
    }

    var isDelayed: Bool {
        if case .delayed = self { return true }
        return false
    }

    /// Suspended or cancelled.
    var isStopped: Bool { self == .suspended || self == .cancelled }

    /// Ranking when two readings disagree (higher wins).
    fileprivate var rank: Int {
        switch self {
        case .unknown: 0
        case .onTime: 1
        case .delayed(nil): 2
        case .delayed: 3
        case .suspended: 4
        case .cancelled: 5
        }
    }
}

/// A train type as printed on boards: a Shinkansen service name (のぞみ / Nozomi) or a
/// commuter type (快速 / Rapid, 各駅停車 / Local).
struct BoardService: Sendable, Equatable {
    enum Kind: String, Sendable { case shinkansen, commuter }

    /// Canonical English name, e.g. "Nozomi", "Special Rapid".
    var english: String
    /// Canonical Japanese name, e.g. "のぞみ", "特別快速".
    var japanese: String
    var kind: Kind
    /// Shinkansen lines the service runs on (primary first); empty for commuter types.
    var lines: [ShinkansenLine]
    /// Stops at every station (Kodama, Local): the nap alarm counts every stop.
    var stopsEverywhere: Bool
    /// Other spellings (Japanese as printed; English lowercased).
    var aliasesJa: [String] = []
    var aliasesEn: [String] = []

    var isShinkansen: Bool { kind == .shinkansen }
}

/// A clock time on the board.
struct BoardClock: Sendable, Equatable, Hashable, Comparable {
    var hour: Int
    var minute: Int

    init(hour: Int, minute: Int) {
        self.hour = hour
        self.minute = minute
    }

    /// Minutes after midnight.
    var minutes: Int { hour * 60 + minute }

    /// "7:33".
    var label: String { "\(hour):\(minute < 10 ? "0" : "")\(minute)" }

    var components: DateComponents { DateComponents(hour: hour, minute: minute) }

    static func < (lhs: BoardClock, rhs: BoardClock) -> Bool { lhs.minutes < rhs.minutes }

    /// Signed difference `self - other` in minutes on a 24 h circle, in -720..<720.
    func circularMinutes(since other: BoardClock) -> Int {
        BoardClock.circular(minutes - other.minutes)
    }

    static func circular(_ delta: Int) -> Int {
        var d = delta % 1440
        if d < -720 { d += 1440 }
        if d >= 720 { d -= 1440 }
        return d
    }
}

/// One departure read from the board. Every field is optional; `confidence` holds 0...1 per
/// filled field (absent = 0).
struct BoardRow: Sendable, Equatable {
    /// Scheduled departure.
    var time: BoardClock?
    /// "Expected" / 見込み time when the board shows one.
    var expectedTime: BoardClock?
    var service: BoardService?
    var trainNumber: Int?
    /// English station name (catalog spelling with macrons) or the raw text when unknown.
    var destination: String?
    /// Japanese station name when known.
    var destinationJa: String?
    /// `StationCatalog` id when the destination is a known station.
    var destinationID: String?
    var platform: Int?
    var status: BoardTrainStatus = .unknown
    var line: ShinkansenLine?
    var confidence: [BoardField: Double] = [:]
    /// The normalized row text (with digit repairs): the evidence every value must come from.
    var text: String = ""

    func confidence(for field: BoardField) -> Double { confidence[field] ?? 0 }

    /// Fields worth asking the model (or the user) about: below 0.8, or missing where a
    /// departure board normally has them.
    var weakFields: [BoardField] {
        var fields: [BoardField] = [.time, .service, .destination, .platform]
        if service?.isShinkansen == true { fields.append(.trainNumber) }
        if status.isDelayed, status.delayMinutes == nil || confidence(for: .status) < BoardFieldFusion.keepThreshold {
            fields.append(.status)
        }
        return fields.filter { confidence(for: $0) < BoardFieldFusion.keepThreshold }
    }

    /// "Nozomi 225", "Rapid", nil when the type is unknown.
    var trainLabel: String? {
        guard let service else { return trainNumber.map { "No. \($0)" } }
        return trainNumber.map { "\(service.english) \($0)" } ?? service.english
    }

    /// "のぞみ225号", "快速".
    var trainLabelJa: String? {
        guard let service else { return trainNumber.map { "\($0)号" } }
        return trainNumber.map { "\(service.japanese)\($0)号" } ?? service.japanese
    }

    /// Delay in minutes the board shows (explicit, or expected − scheduled); 0 when on time
    /// or unknown.
    var delayForTiming: Int { status.delayMinutes ?? 0 }
}

/// A board line that is not a departure but says something about the service
/// ("東海道新幹線は運転を見合わせています").
struct BoardNotice: Sendable, Equatable {
    var text: String
    var status: BoardTrainStatus
    var line: ShinkansenLine?
}

/// Everything read from one board photo.
struct BoardReading: Sendable, Equatable {
    /// Departures in departure order (midnight-safe).
    var rows: [BoardRow]
    /// The station the board is at, when a heading names it ("東京駅", "Tokyo Station") or
    /// the context gave one.
    var stationID: String?
    /// Lines named on the board (headings and rows).
    var lines: [ShinkansenLine]
    var notices: [BoardNotice]
    /// Mostly Japanese text.
    var isJapanese: Bool
    /// The assembled row texts (normalized), for the model prompt and evidence checks.
    var rowTexts: [String]

    var isEmpty: Bool { rows.isEmpty }
}

/// What the app already knows when reading: the user's station and lines (from the plan).
/// Only used to break ties (which Shinkansen line a Nozomi row is on at Tokyo).
struct BoardContext: Sendable, Equatable {
    var stationID: String?
    var lines: [ShinkansenLine]

    init(stationID: String? = nil, lines: [ShinkansenLine] = []) {
        self.stationID = stationID
        self.lines = lines
    }

    /// The plan's departure station and line.
    static func from(plan: TrainPlan?) -> BoardContext {
        guard let plan else { return BoardContext() }
        return BoardContext(stationID: StationCatalog.match(name: plan.departureStation)?.id, lines: [plan.line])
    }
}

// MARK: - Parser

enum BoardTextParser {
    /// Shinkansen services (from the ticket parser's table; one vocabulary for the app).
    static let shinkansenServices: [BoardService] = TicketTextParser.services.map { service in
        BoardService(english: service.english, japanese: service.japanese, kind: .shinkansen, lines: service.lines,
                     stopsEverywhere: ["Kodama", "Nasuno", "Tanigawa", "Tsurugi"].contains(service.english),
                     aliasesJa: [], aliasesEn: [])
    }

    /// Commuter train types as JR East, Tokyo Metro, Toei and the private lines print them.
    static let commuterServices: [BoardService] = [
        commuter("Local", "各駅停車", ja: ["各停", "普通"], en: ["local"], everywhere: true),
        commuter("Rapid", "快速", en: ["rapid", "rapid service"]),
        commuter("Special Rapid", "特別快速", ja: ["特快"], en: ["special rapid", "sp. rapid", "sp.rapid"]),
        commuter("Commuter Rapid", "通勤快速", en: ["commuter rapid"]),
        commuter("Commuter Special Rapid", "通勤特快", en: ["commuter special rapid", "commuter sp. rapid"]),
        commuter("Chūō Special Rapid", "中央特快", en: ["chuo special rapid", "chuo sp. rapid"]),
        commuter("Ōme Special Rapid", "青梅特快", en: ["ome special rapid"]),
        commuter("Special Rapid Service", "新快速", en: ["special rapid service"]),
        commuter("Section Rapid", "区間快速", en: ["section rapid"]),
        commuter("Express", "急行", en: ["express"]),
        commuter("Semi Express", "準急", en: ["semi express", "semi-express"]),
        commuter("Section Semi Express", "区間準急", en: ["section semi express", "section semi-express"]),
        commuter("Commuter Semi Express", "通勤準急", en: ["commuter semi express"]),
        commuter("Rapid Express", "快速急行", en: ["rapid express"]),
        commuter("Commuter Express", "通勤急行", en: ["commuter express"]),
        commuter("Limited Express", "特急", en: ["limited express", "ltd. exp.", "ltd. exp", "ltd.exp", "ltd exp"]),
        commuter("Commuter Limited Express", "通勤特急", en: ["commuter limited express", "commuter ltd. exp"]),
        commuter("Rapid Limited Express", "快特", ja: ["快速特急"], en: ["rapid limited express", "rapid ltd. exp"]),
        commuter("Airport Rapid Limited Express", "エアポート快特",
                 en: ["airport rapid limited express", "airport rapid ltd. exp", "airport rapid ltd.exp"]),
    ]

    static let allServices: [BoardService] = shinkansenServices + commuterServices

    private static func commuter(_ english: String, _ japanese: String, ja: [String] = [], en: [String] = [],
                                 everywhere: Bool = false) -> BoardService {
        BoardService(english: english, japanese: japanese, kind: .commuter, lines: [], stopsEverywhere: everywhere,
                     aliasesJa: ja, aliasesEn: en)
    }

    /// Every name the OCR should not "correct" away (Vision custom words).
    static var vocabulary: [String] {
        var words: [String] = []
        for service in allServices {
            words.append(service.english)
            words.append(service.japanese)
            words += service.aliasesJa
        }
        return words + ["番線", "遅れ", "運転見合わせ", "行先", "発車時刻", "Track", "Platform", "Delayed"]
    }

    // MARK: Entry points

    /// Parses board text given as whole rows (one string per row).
    static func parse(text rows: [String], context: BoardContext = BoardContext()) -> BoardReading {
        parse(lines: rows.map { BoardOCRLine($0) }, context: context)
    }

    /// Parses OCR fragments (with boxes, or already one per row).
    static func parse(lines: [BoardOCRLine], context: BoardContext = BoardContext()) -> BoardReading {
        let assembled = assembleRows(lines)

        // Pass 1: headings (station, lines, column names) and notices.
        var boardStation: String? = context.stationID
        var boardLines: [ShinkansenLine] = []
        var hasPlatformColumn = false
        var japaneseRows = 0
        for row in assembled {
            let text = normalize(row.text)
            if GroundingText.containsJapanese(text) { japaneseRows += 1 }
            for line in mentionedLines(in: text).map(\.line) where !boardLines.contains(line) {
                boardLines.append(line)
            }
            guard findTimes(in: Array(fixDigitNoise(text))).scheduled == nil else { continue }
            if isHeader(text), containsAny(text.lowercased(), ["番線", "のりば", "track", "platform"]) {
                hasPlatformColumn = true
            }
            if boardStation == nil, let station = headingStation(in: text) { boardStation = station }
        }

        // Pass 2: departures; fragments without a time continue the row above.
        var rows: [BoardRow] = []
        var notices: [BoardNotice] = []
        var previousWasDeparture = false
        let settings = RowSettings(boardStationID: boardStation, boardLines: boardLines, context: context,
                                   hasPlatformColumn: hasPlatformColumn)
        for row in assembled {
            let text = normalize(row.text)
            guard !text.isEmpty else { continue }
            var parsed = parseRow(text, settings: settings)
            if row.confidence < 0.5 {
                for (field, value) in parsed.confidence where field != .line { parsed.confidence[field] = min(value, 0.75) }
            }
            if parsed.time != nil {
                rows.append(parsed)
                previousWasDeparture = true
                continue
            }
            if isHeader(text) || headingStation(in: text) != nil {
                previousWasDeparture = false
                continue
            }
            // A short fragment below a departure is the rest of that row (OCR split it); a line
            // that names a line or reads like a sentence is a notice for everyone.
            let isNotice = !mentionedLines(in: text).isEmpty || text.count > 16
            if previousWasDeparture, !isNotice, let last = rows.indices.last,
               merge(fragment: parsed, into: &rows[last], settings: settings) {
                continue
            }
            previousWasDeparture = false
            if parsed.status != .unknown {
                notices.append(BoardNotice(text: text, status: parsed.status, line: mentionedLines(in: text).first?.line))
            }
        }

        return BoardReading(rows: departureOrder(deduplicated(rows)), stationID: boardStation, lines: boardLines,
                            notices: notices, isJapanese: japaneseRows * 2 >= max(assembled.count, 1),
                            rowTexts: assembled.map { fixDigitNoise(normalize($0.text)) })
    }

    // MARK: Rows from fragments

    /// Groups fragments into rows: sorted top to bottom, a fragment joins the current row
    /// when it overlaps the row's first fragment vertically by at least half the smaller
    /// height; each row reads left to right. Without boxes every line is a row, in order.
    static func assembleRows(_ lines: [BoardOCRLine]) -> [BoardTextRow] {
        let kept = lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let boxed: [(line: BoardOCRLine, box: BoardBox, index: Int)] = kept.enumerated().compactMap { item in
            item.element.box.map { (item.element, $0, item.offset) }
        }
        guard !kept.isEmpty, boxed.count == kept.count else {
            return kept.map { BoardTextRow(text: $0.text, confidence: $0.confidence) }
        }
        let sorted = boxed.sorted { a, b in
            a.box.midY != b.box.midY ? a.box.midY < b.box.midY : a.index < b.index
        }
        var groups: [[(line: BoardOCRLine, box: BoardBox, index: Int)]] = []
        for item in sorted {
            if let seed = groups.last?.first {
                let overlap = min(seed.box.maxY, item.box.maxY) - max(seed.box.y, item.box.y)
                let height = min(seed.box.height, item.box.height)
                if height > 0, overlap >= 0.5 * height {
                    groups[groups.count - 1].append(item)
                    continue
                }
            }
            groups.append([item])
        }
        return groups.map { group in
            let ordered = group.sorted { $0.box.x != $1.box.x ? $0.box.x < $1.box.x : $0.index < $1.index }
            return BoardTextRow(text: ordered.map(\.line.text).joined(separator: " "),
                                confidence: ordered.map(\.line.confidence).min() ?? 1)
        }
    }

    // MARK: Normalization and noise repair

    /// Ticket normalization (full-width → ASCII, dashes, macrons), "・" kept, whitespace
    /// collapsed to single spaces.
    static func normalize(_ raw: String) -> String {
        let folded = TicketTextParser.normalize(raw)
        var out = ""
        var lastWasSpace = true
        for character in folded {
            if character.isWhitespace {
                if !lastWasSpace { out.append(" ") }
                lastWasSpace = true
            } else {
                out.append(character)
                lastWasSpace = false
            }
        }
        if out.hasSuffix(" ") { out.removeLast() }
        return out
    }

    private static let digitLookalikes: [Character: Character] = ["O": "0", "o": "0", "I": "1", "l": "1", "|": "1"]

    private static func isASCIIDigit(_ c: Character) -> Bool { c.isASCII && c.isNumber }
    private static func isLatinLetter(_ c: Character) -> Bool { c.isASCII && c.isLetter }

    /// O/o/I/l/| that sit in a run with real digits (or form a clock "lO:OO") become 0/1.
    /// Letters glued to a word ("No1O" keeps "No") are left alone. Character count is kept.
    static func fixDigitNoise(_ text: String) -> String {
        let chars = Array(text)
        var out = chars
        var i = 0
        while i < chars.count {
            guard isASCIIDigit(chars[i]) || digitLookalikes[chars[i]] != nil else {
                i += 1
                continue
            }
            var j = i
            while j < chars.count, isASCIIDigit(chars[j]) || digitLookalikes[chars[j]] != nil || chars[j] == ":" {
                j += 1
            }
            var a = i
            var b = j
            if a > 0, isLatinLetter(chars[a - 1]) {
                while a < b, digitLookalikes[chars[a]] != nil { a += 1 }
            }
            if b < chars.count, isLatinLetter(chars[b]) {
                while b > a, digitLookalikes[chars[b - 1]] != nil { b -= 1 }
            }
            if a < b {
                let core = chars[a..<b]
                let hasDigit = core.contains { isASCIIDigit($0) }
                let clockShape = core.contains(":") && core.count >= 4
                if hasDigit || clockShape {
                    for k in a..<b { if let digit = digitLookalikes[chars[k]] { out[k] = digit } }
                }
            }
            i = j
        }
        return String(out)
    }

    /// 0/1 glued to Latin letters (and not to other digits) become o/i, for name matching
    /// only ("N0ZOMI" → "NoZOMI", "Hikar1" → "Hikari"). Character count is kept.
    static func fixLetterNoise(_ text: String) -> String {
        let chars = Array(text)
        var out = chars
        for k in chars.indices where chars[k] == "0" || chars[k] == "1" {
            let left: Character = k > 0 ? chars[k - 1] : " "
            let right: Character = k + 1 < chars.count ? chars[k + 1] : " "
            if (isLatinLetter(left) || isLatinLetter(right)), !isASCIIDigit(left), !isASCIIDigit(right) {
                out[k] = chars[k] == "0" ? "o" : "i"
            }
        }
        return String(out)
    }

    // MARK: One row

    fileprivate struct RowSettings {
        var boardStationID: String?
        var boardLines: [ShinkansenLine]
        var context: BoardContext
        var hasPlatformColumn: Bool
    }

    /// Working copy of a row: the original, digit-repaired and letter-repaired views (same
    /// length in Characters) plus a mask of characters already used by a field.
    fileprivate struct RowText {
        let base: [Character]
        let numeric: [Character]
        let lettered: [Character]
        var used: [Bool]

        init(_ text: String) {
            base = Array(text)
            numeric = Array(BoardTextParser.fixDigitNoise(text))
            lettered = Array(BoardTextParser.fixLetterNoise(text))
            used = Array(repeating: false, count: base.count)
        }

        enum View { case numeric, lettered }

        /// The view with used characters blanked out.
        func string(_ view: View) -> String {
            let chars = view == .numeric ? numeric : lettered
            return String(chars.indices.map { used[$0] ? " " : chars[$0] })
        }

        mutating func use(_ range: Range<Int>) {
            for k in range where k >= 0 && k < used.count { used[k] = true }
        }

        /// True when digit repair changed anything inside `range`.
        func repaired(_ range: Range<Int>) -> Bool {
            range.contains { $0 < base.count && base[$0] != numeric[$0] }
        }

        /// True when letter repair changed anything inside `range`.
        func letterRepaired(_ range: Range<Int>) -> Bool {
            range.contains { $0 < base.count && base[$0] != lettered[$0] }
        }

        static func offsets(_ range: Range<String.Index>, in s: String) -> Range<Int> {
            let lower = s.distance(from: s.startIndex, to: range.lowerBound)
            return lower..<(lower + s.distance(from: range.lowerBound, to: range.upperBound))
        }
    }

    private static func parseRow(_ text: String, settings: RowSettings) -> BoardRow {
        var row = BoardRow()
        var work = RowText(text)
        row.text = String(work.numeric)

        // 1. Line names ("山手線", "Tokaido Shinkansen", "JY"): masked so 中央線快速 is not "Rapid".
        let lineHits = mentionedLines(in: work.string(.lettered))
        for hit in lineHits { work.use(hit.range) }

        // 2. Times.
        let times = findTimes(in: Array(work.string(.numeric)))
        for range in times.ranges { work.use(range) }
        if let scheduled = times.scheduled {
            row.time = scheduled.clock
            row.confidence[.time] = work.repaired(scheduled.range) ? 0.75 : scheduled.confidence
        }
        row.expectedTime = times.expected?.clock

        // 3. Train type and number.
        let services = findServices(in: work)
        if let hit = services.first {
            row.service = hit.service
            row.confidence[.service] = hit.confidence
            work.use(hit.range)
            if hit.service.isShinkansen, let number = trainNumber(after: hit.range.upperBound, in: work) {
                row.trainNumber = number.value
                row.confidence[.trainNumber] = work.repaired(number.range) ? 0.75 : number.confidence
                work.use(number.range)
            }
        }
        for hit in services.dropFirst() { work.use(hit.range) }

        // 4. Delay / suspension.
        let status = findStatus(in: work, times: times)
        if status.status != .unknown {
            row.status = status.status
            row.confidence[.status] = status.confidence
        }
        for range in status.ranges { work.use(range) }

        // 5. Labelled platform.
        if let platform = labelledPlatform(in: work) {
            row.platform = platform.value
            row.confidence[.platform] = work.repaired(platform.range) ? 0.75 : platform.confidence
            work.use(platform.range)
        }

        // 6. Numbers that are not platforms: car counts, car numbers, 225号 without a service.
        if row.trainNumber == nil, let number = standaloneTrainNumber(in: work) {
            row.trainNumber = number.value
            row.confidence[.trainNumber] = 0.6
            work.use(number.range)
        }
        maskNonPlatformNumbers(&work)

        // 7. Destination.
        if let destination = findDestination(in: &work, settings: settings) {
            row.destination = destination.english
            row.destinationJa = destination.japanese
            row.destinationID = destination.stationID
            row.confidence[.destination] = destination.confidence
        }

        // 8. A bare number left over is most likely the platform column.
        if row.platform == nil, let bare = barePlatform(in: work) {
            row.platform = bare.value
            row.confidence[.platform] = settings.hasPlatformColumn ? (work.repaired(bare.range) ? 0.75 : 0.8) : 0.5
        }

        // 9. Line.
        if let line = lineHits.first?.line {
            row.line = line
            row.confidence[.line] = 0.95
        } else if let guess = inferLine(service: row.service, destinationID: row.destinationID, settings: settings) {
            row.line = guess.line
            row.confidence[.line] = guess.confidence
        }
        return row
    }

    /// Fills fields the departure row lacks from a time-less fragment just below it (an
    /// OCR line that split the row). Returns false when the fragment adds nothing.
    private static func merge(fragment: BoardRow, into row: inout BoardRow, settings: RowSettings) -> Bool {
        var changed = false
        if row.platform == nil, let platform = fragment.platform {
            row.platform = platform
            row.confidence[.platform] = fragment.confidence(for: .platform)
            changed = true
        }
        if row.destination == nil, let destination = fragment.destination {
            row.destination = destination
            row.destinationJa = fragment.destinationJa
            row.destinationID = fragment.destinationID
            row.confidence[.destination] = fragment.confidence(for: .destination)
            changed = true
        }
        if row.service == nil, let service = fragment.service {
            row.service = service
            row.confidence[.service] = fragment.confidence(for: .service)
            changed = true
        }
        if row.trainNumber == nil, let number = fragment.trainNumber {
            row.trainNumber = number
            row.confidence[.trainNumber] = fragment.confidence(for: .trainNumber)
            changed = true
        }
        if row.status == .unknown, fragment.status != .unknown {
            row.status = fragment.status
            row.confidence[.status] = fragment.confidence(for: .status)
            changed = true
        }
        if changed {
            row.text += " " + fragment.text
            if row.confidence(for: .line) < 0.9,
               let guess = inferLine(service: row.service, destinationID: row.destinationID, settings: settings),
               guess.confidence > row.confidence(for: .line) {
                row.line = guess.line
                row.confidence[.line] = guess.confidence
            }
        }
        return changed
    }

    // MARK: Times

    fileprivate struct TimeHit {
        var clock: BoardClock
        var range: Range<Int>
        var confidence: Double
        var expected: Bool
    }

    fileprivate struct TimesFound {
        var scheduled: TimeHit?
        var expected: TimeHit?
        var ranges: [Range<Int>]
    }

    private static let expectedLabels = ["見込", "予定", "変更", "exp", "est", "expected", "estimated", "now", "new"]

    /// Clock times ("7:33", "7時33分", "7.33" as a last resort). A time right after an
    /// "expected" label is the expected time; the first other one is the scheduled time.
    fileprivate static func findTimes(in chars: [Character]) -> TimesFound {
        let s = String(chars)
        var hits: [TimeHit] = []
        let colon = GroundingText.matches(#"(?<![\d:])(\d{1,2})\s?[:;]\s?(\d{2})(?!\d)|(?<!\d)(\d{1,2})\s?時\s?(\d{1,2})\s?分"#, in: s)
        let matches = colon.isEmpty
            ? GroundingText.matches(#"(?<![\d.])([01]?\d|2[0-3])\.(\d{2})(?![\d.])"#, in: s)
            : colon
        for m in matches {
            let hour = (m.groups[0] ?? m.groups[safe: 2] ?? nil).flatMap { Int($0) }
            let minute = (m.groups[1] ?? m.groups[safe: 3] ?? nil).flatMap { Int($0) }
            guard let hour, let minute, (0...23).contains(hour), (0...59).contains(minute) else { continue }
            let range = RowText.offsets(m.range, in: s)
            let before = String(chars[max(0, range.lowerBound - 12)..<range.lowerBound]).lowercased()
            let lastWord = before.split(whereSeparator: { !$0.isLetter }).last.map(String.init) ?? ""
            let expected = expectedLabels.contains { label in
                label.count > 3 || GroundingText.containsJapanese(label) ? before.contains(label) : lastWord.hasPrefix(label)
            }
            hits.append(TimeHit(clock: BoardClock(hour: hour, minute: minute), range: range,
                                confidence: colon.isEmpty ? 0.7 : 0.95, expected: expected))
        }
        var found = TimesFound(scheduled: hits.first { !$0.expected } ?? hits.first, expected: nil, ranges: hits.map(\.range))
        if let scheduled = found.scheduled {
            found.expected = hits.first { $0.expected && $0.range != scheduled.range }
        }
        return found
    }

    // MARK: Services

    fileprivate struct ServiceHit {
        var service: BoardService
        var range: Range<Int>
        var confidence: Double
    }

    /// (service, spelling, japanese?) pairs, longest spelling first, so 特別快速 wins over 快速
    /// and "limited express" over "express".
    private static let serviceSpellings: [(service: BoardService, spelling: [Character], japanese: Bool)] = {
        var list: [(service: BoardService, spelling: [Character], japanese: Bool)] = []
        for service in allServices {
            for ja in [service.japanese] + service.aliasesJa { list.append((service, Array(ja), true)) }
            for en in [service.english.lowercased()] + service.aliasesEn {
                list.append((service, Array(TicketTextParser.normalize(en).lowercased()), false))
            }
        }
        return list.sorted { $0.spelling.count > $1.spelling.count }
    }()

    private static func isHiragana(_ c: Character) -> Bool {
        c.unicodeScalars.first.map { (0x3041...0x309F).contains($0.value) } ?? false
    }

    private static func lowercasedChars(_ s: String) -> [Character] {
        Array(s).map { c in String(c).lowercased().first ?? c }
    }

    /// Every train type in the row, leftmost first.
    fileprivate static func findServices(in work: RowText) -> [ServiceHit] {
        var text = lowercasedChars(work.string(.lettered))
        var hits: [ServiceHit] = []
        for (service, spelling, japanese) in serviceSpellings where spelling.count <= text.count {
            var start = 0
            while start + spelling.count <= text.count {
                guard text[start] == spelling[0], Array(text[start..<(start + spelling.count)]) == spelling else {
                    start += 1
                    continue
                }
                let end = start + spelling.count
                let before: Character = start > 0 ? text[start - 1] : " "
                let after: Character = end < text.count ? text[end] : " "
                var ok: Bool
                if japanese {
                    ok = service.isShinkansen ? !isHiragana(before) && !isHiragana(after) : true
                    if spelling == Array("普通") && after == "車" { ok = false }
                } else {
                    ok = !isLatinLetter(before) && !isLatinLetter(after)
                }
                if ok {
                    let range = start..<end
                    var confidence = service.isShinkansen ? 0.95 : 0.9
                    if !japanese && work.letterRepaired(range) { confidence = 0.75 }
                    hits.append(ServiceHit(service: service, range: range, confidence: confidence))
                    for k in range { text[k] = " " }
                    start = end
                } else {
                    start += 1
                }
            }
        }
        if hits.isEmpty {
            // One typo in a long Shinkansen name ("Kodarna" is two; "Hikaru" is one).
            for token in tokens(in: work.string(.lettered))
            where token.word.count >= 5 && !stopWords.contains(token.word)
                && !englishNames.contains(where: { $0.joined == SearchKey.collapse(token.word) }) {
                if let service = shinkansenServices.first(where: { Fuzzy.distance(token.word, $0.english.lowercased()) <= 1 }) {
                    hits.append(ServiceHit(service: service, range: token.range, confidence: 0.7))
                    break
                }
            }
        }
        return hits.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// The number right after a Shinkansen name: "のぞみ225号", "のぞみ 225", "Nozomi No. 225",
    /// "NOZOMI 225". Not a clock ("Nozomi 7:33").
    private static func trainNumber(after offset: Int, in work: RowText) -> (value: Int, range: Range<Int>, confidence: Double)? {
        let s = work.string(.numeric)
        let chars = Array(s)
        guard offset <= chars.count else { return nil }
        let rest = String(chars[offset...])
        guard let m = GroundingText.matches(#"^\s?(?:no\.?\s?|#\s?)?(\d{1,4})(?![\d:;.])(\s?号(?!車))?"#, in: rest, caseInsensitive: true).first,
              let value = m.groups[0].flatMap({ Int($0) }), value > 0 else { return nil }
        let local = RowText.offsets(m.range, in: rest)
        let labelled = (m.groups[safe: 1] ?? nil) != nil || rest[m.range].lowercased().contains("no") || rest[m.range].contains("#")
        return (value, (offset + local.lowerBound)..<(offset + local.upperBound), labelled ? 0.95 : 0.85)
    }

    /// "225号" anywhere (not 号車).
    private static func standaloneTrainNumber(in work: RowText) -> (value: Int, range: Range<Int>)? {
        let s = work.string(.numeric)
        guard let m = GroundingText.matches(#"(?<!\d)(\d{1,4})\s?号(?!車)"#, in: s).first,
              let value = m.groups[0].flatMap({ Int($0) }), value > 0 else { return nil }
        return (value, RowText.offsets(m.range, in: s))
    }

    // MARK: Delay and status

    fileprivate struct StatusFound {
        var status: BoardTrainStatus
        var confidence: Double
        var ranges: [Range<Int>]
    }

    private static let delayPatterns: [String] = [
        #"(?:約\s?)?(\d{1,3})\s?分\s?(?:程度\s?)?(?:の\s?)?(?:遅れ|遅延|延着)"#,
        #"(?:遅れ|遅延)\s?[:]?\s?(?:約\s?)?(\d{1,3})\s?分"#,
        #"(?<![a-z])(?:delayed|delay|late)\s?(?:by\s?)?[:]?\s?(?:approx\.?\s?|about\s?|ca\.?\s?|~\s?)?(\d{1,3})\s?(?:min(?:ute)?s?|m)(?![a-z])"#,
        #"(?<!\d)(\d{1,3})\s?(?:min(?:ute)?s?|分)\s?(?:late|delay(?:ed)?|behind)(?![a-z])"#,
        #"\+\s?(\d{1,3})\s?(?:min(?:ute)?s?|分)?(?![\d:])"#,
    ]

    private static let statusWords: [(words: [String], status: BoardTrainStatus)] = [
        (["運転見合わせ", "見合わせ", "suspended", "suspension", "not running", "service halted"], .suspended),
        (["運休", "cancelled", "canceled", "cancellation"], .cancelled),
        (["遅れ", "遅延", "delayed", "delay", "late"], .delayed(minutes: nil)),
        (["定刻", "平常", "on time", "on schedule"], .onTime),
    ]

    fileprivate static func findStatus(in work: RowText, times: TimesFound) -> StatusFound {
        let s = work.string(.numeric)
        let lower = s.lowercased()
        var found = StatusFound(status: .unknown, confidence: 0, ranges: [])

        // Words first (also mask them so 遅れ is never read as a destination).
        for (words, status) in statusWords {
            for word in words {
                var search = lower.startIndex..<lower.endIndex
                while let r = lower.range(of: word, range: search) {
                    let before = r.lowerBound > lower.startIndex ? lower[lower.index(before: r.lowerBound)] : " "
                    let after = r.upperBound < lower.endIndex ? lower[r.upperBound] : " "
                    let isWord = GroundingText.containsJapanese(word) || (!isLatinLetter(before) && !isLatinLetter(after))
                    if isWord {
                        found.ranges.append(RowText.offsets(r, in: lower))
                        if status.rank > found.status.rank {
                            found.status = status
                            found.confidence = status == .onTime ? 0.9 : 0.95
                        }
                    }
                    search = r.upperBound..<lower.endIndex
                }
            }
        }

        // Minutes.
        if !found.status.isStopped {
            for pattern in delayPatterns {
                guard let m = GroundingText.matches(pattern, in: lower, caseInsensitive: true).first,
                      let minutes = m.groups[0].flatMap({ Int($0) }), (1...600).contains(minutes) else { continue }
                let range = RowText.offsets(m.range, in: lower)
                // "+5" alone needs nothing else; a bare "+" with no delay word is weaker.
                let plusOnly = pattern.hasPrefix(#"\+"#)
                found.status = .delayed(minutes: minutes)
                found.confidence = work.repaired(range) ? 0.75 : (plusOnly ? 0.85 : 0.95)
                found.ranges.append(range)
                break
            }
        }

        // Expected time later than scheduled.
        if found.status.delayMinutes == nil, !found.status.isStopped,
           let scheduled = times.scheduled?.clock, let expected = times.expected?.clock {
            let delta = expected.circularMinutes(since: scheduled)
            if delta > 0, delta <= 300 {
                found.status = .delayed(minutes: delta)
                found.confidence = 0.85
            } else if delta == 0, found.status == .unknown {
                found.status = .onTime
                found.confidence = 0.85
            }
        }
        return found
    }

    // MARK: Platform

    private static let platformPatterns: [(pattern: String, confidence: Double)] = [
        (#"(?<!\d)(\d{1,2})\s?番\s?線"#, 0.95),
        (#"(?<!\d)(\d{1,2})\s?番?\s?のりば"#, 0.95),
        (#"(?:番線|のりば)\s?[:]?\s?(\d{1,2})(?!\d)"#, 0.9),
        (#"(?<![a-z])(?:track|platform|plat\.?|pl\.?|trk\.?)\s?(?:no\.?\s?)?[:]?\s?(\d{1,2})(?![\d:])"#, 0.95),
        (#"(?<!\d)(\d{1,2})\s?番(?![線\d])"#, 0.85),
    ]

    private static func labelledPlatform(in work: RowText) -> (value: Int, range: Range<Int>, confidence: Double)? {
        let s = work.string(.numeric)
        for (pattern, confidence) in platformPatterns {
            if let m = GroundingText.matches(pattern, in: s, caseInsensitive: true).first,
               let value = m.groups[0].flatMap({ Int($0) }), (1...40).contains(value) {
                return (value, RowText.offsets(m.range, in: s), confidence)
            }
        }
        return nil
    }

    /// Masks car counts (16両, 15 cars), car numbers (1-3号車, Cars 1-3) and service numbers
    /// such as 1203M, so the bare-number platform fallback cannot pick them.
    private static func maskNonPlatformNumbers(_ work: inout RowText) {
        let patterns = [
            #"(?<!\d)\d{1,2}(?:\s?[-~〜]\s?\d{1,2})?\s?号車"#,
            #"(?<!\d)\d{1,2}\s?両"#,
            #"(?<![a-z])cars?\s?(?:no\.?\s?)?\d{1,2}(?:\s?[-~]\s?\d{1,2})?"#,
            #"(?<!\d)\d{1,2}\s?cars?(?![a-z])"#,
            #"(?<![\da-z])\d{3,4}[a-z](?![a-z])"#,
            #"(?<![a-z])no\.?\s?\d{1,4}"#,
        ]
        for pattern in patterns {
            let s = work.string(.numeric)
            for m in GroundingText.matches(pattern, in: s, caseInsensitive: true) { work.use(RowText.offsets(m.range, in: s)) }
        }
    }

    /// The rightmost standalone 1-2 digit number (the platform column is usually last).
    private static func barePlatform(in work: RowText) -> (value: Int, range: Range<Int>)? {
        let s = work.string(.numeric)
        let hits = GroundingText.matches(#"(?<![\d:.+#])(\d{1,2})(?![\d:])"#, in: s).compactMap { m -> (Int, Range<Int>)? in
            guard let value = m.groups[0].flatMap({ Int($0) }), (1...40).contains(value) else { return nil }
            return (value, RowText.offsets(m.range, in: s))
        }
        return hits.last.map { (value: $0.0, range: $0.1) }
    }

    // MARK: Destination

    fileprivate struct DestinationHit {
        var english: String
        var japanese: String?
        var stationID: String?
        var confidence: Double
    }

    fileprivate struct StationCandidate {
        var station: ShinkansenStation
        var range: Range<Int>
        var labelled: Bool
        var via: Bool
        var fuzzy: Bool
    }

    /// Catalog stations, Japanese names longest first (新横浜 before 横浜).
    private static let japaneseNames: [(station: ShinkansenStation, name: [Character])] = StationCatalog.all
        .filter { $0.nameJa.count >= 2 }
        .map { ($0, Array($0.nameJa)) }
        .sorted { $0.name.count > $1.name.count }

    /// Catalog stations as collapsed romaji words ("shin", "osaka"), longest first.
    private static let englishNames: [(station: ShinkansenStation, words: [String], joined: String)] = StationCatalog.all
        .map { station -> (station: ShinkansenStation, words: [String], joined: String) in
            let words = SearchKey.words(station.nameEn).map(SearchKey.collapse)
            return (station, words, words.joined())
        }
        .filter { !$0.joined.isEmpty }
        .sorted { $0.joined.count > $1.joined.count }

    /// Board vocabulary that must never fuzzy-match a station or service.
    private static let stopWords: Set<String> = [
        "track", "platform", "delayed", "delay", "minutes", "local", "rapid", "express", "limited", "special",
        "departure", "departures", "destination", "remarks", "train", "trains", "time", "service", "cancelled",
        "canceled", "suspended", "station", "approx", "about", "shinkansen", "line", "expected", "status", "cars",
        "section", "commuter", "airport", "semi", "for", "via", "bound",
    ]

    fileprivate struct Token {
        var word: String
        var range: Range<Int>
    }

    /// Lowercased ASCII letter/digit runs with their character offsets (apostrophes dropped).
    fileprivate static func tokens(in s: String) -> [Token] {
        var result: [Token] = []
        var word = ""
        var start = 0
        for (i, c) in Array(s).enumerated() {
            if c.isASCII && (c.isLetter || c.isNumber) {
                if word.isEmpty { start = i }
                word.append(Character(c.lowercased()))
            } else if (c == "'" || c == "’") && !word.isEmpty {
                continue
            } else if !word.isEmpty {
                result.append(Token(word: word, range: start..<i))
                word = ""
            }
        }
        if !word.isEmpty { result.append(Token(word: word, range: start..<s.count)) }
        return result
    }

    private static func findDestination(in work: inout RowText, settings: RowSettings) -> DestinationHit? {
        var candidates: [StationCandidate] = []

        // Japanese names.
        var text = Array(work.string(.lettered))
        for (station, name) in japaneseNames where name.count <= text.count {
            var start = 0
            while start + name.count <= text.count {
                guard text[start] == name[0], Array(text[start..<(start + name.count)]) == name else {
                    start += 1
                    continue
                }
                let end = start + name.count
                let after = String(text[end...]).trimmingCharacters(in: .whitespaces)
                let labelled = (after.hasPrefix("行") && !after.hasPrefix("行先")) || after.hasPrefix("ゆき") || after.hasPrefix("方面")
                let via = after.hasPrefix("経由")
                candidates.append(StationCandidate(station: station, range: start..<end, labelled: labelled, via: via, fuzzy: false))
                for k in start..<end { text[k] = " " }
                start = end
            }
        }

        // English names, as whole words ("Shin-Osaka", "SHIN OSAKA", "Shinosaka").
        let words = tokens(in: String(text)).map { Token(word: SearchKey.collapse($0.word), range: $0.range) }
        var taken = Array(repeating: false, count: words.count)
        func label(before index: Int) -> (labelled: Bool, via: Bool) {
            guard index > 0 else { return (false, false) }
            let previous = words[index - 1].word
            return (["for", "to", "dest", "destination", "bound"].contains(previous), previous == "via")
        }
        for (station, stationWords, joined) in englishNames {
            for i in words.indices where !taken[i] {
                var span: Range<Int>?
                if i + stationWords.count <= words.count,
                   (i..<(i + stationWords.count)).allSatisfy({ !taken[$0] }),
                   Array(words[i..<(i + stationWords.count)].map(\.word)) == stationWords {
                    span = i..<(i + stationWords.count)
                } else if stationWords.count > 1, words[i].word == joined {
                    span = i..<(i + 1)
                }
                guard let span else { continue }
                for k in span { taken[k] = true }
                let marks = label(before: span.lowerBound)
                candidates.append(StationCandidate(station: station,
                                                   range: words[span.lowerBound].range.lowerBound..<words[span.upperBound - 1].range.upperBound,
                                                   labelled: marks.labelled, via: marks.via, fuzzy: false))
            }
        }
        if candidates.isEmpty {
            // One OCR slip in a long romaji name ("Shin-0saka" is handled by letter repair;
            // "Sendal" here).
            for (i, token) in words.enumerated() where !taken[i] && token.word.count >= 5 && !stopWords.contains(token.word)
                && !token.word.allSatisfy(\.isNumber) {
                if let hit = englishNames.first(where: { $0.joined.count >= 5 && Fuzzy.distance(token.word, $0.joined) <= 1 }) {
                    let marks = label(before: i)
                    candidates.append(StationCandidate(station: hit.station, range: token.range, labelled: marks.labelled,
                                                       via: marks.via, fuzzy: true))
                    break
                }
            }
        }

        let ownStation = settings.boardStationID
        let usable = candidates.filter { !$0.via && $0.station.id != ownStation }
        var unique: [StationCandidate] = []
        for candidate in usable where !unique.contains(where: { $0.station.id == candidate.station.id }) {
            unique.append(candidate)
        }
        let pick = unique.first(where: \.labelled) ?? unique.first(where: { !$0.fuzzy }) ?? unique.first
        if let pick {
            for candidate in candidates { work.use(candidate.range) }
            let confidence: Double
            if pick.labelled { confidence = pick.fuzzy ? 0.75 : 0.95 }
            else if pick.fuzzy { confidence = 0.65 }
            else { confidence = unique.filter({ !$0.fuzzy }).count == 1 ? 0.85 : 0.6 }
            return DestinationHit(english: pick.station.nameEn, japanese: pick.station.nameJa, stationID: pick.station.id,
                                  confidence: confidence)
        }

        // Not in the catalog: "高尾行", "For Takao".
        let s = work.string(.lettered)
        if let m = GroundingText.matches(#"([\p{Han}\p{Hiragana}\p{Katakana}ー々ヶ・]{2,10})\s?(?:行き|ゆき|行)(?!先)"#, in: s).first,
           let name = m.groups[0], !name.hasSuffix("急"), !allServices.contains(where: { $0.japanese == name }) {
            work.use(RowText.offsets(m.range, in: s))
            return DestinationHit(english: name, japanese: name, stationID: nil, confidence: 0.7)
        }
        if let m = GroundingText.matches(#"(?<![A-Za-z])(?:[Ff]or|[Tt]o|FOR|TO)\s([A-Z][A-Za-z\-]{2,}(?:[ \-][A-Z][A-Za-z\-]+)?)"#, in: s).first,
           let name = m.groups[0], !stopWords.contains(name.lowercased()) {
            work.use(RowText.offsets(m.range, in: s))
            return DestinationHit(english: name, japanese: nil, stationID: nil, confidence: 0.6)
        }
        return nil
    }

    // MARK: Lines

    fileprivate struct LineHit {
        var line: ShinkansenLine
        var range: Range<Int>
    }

    /// Spellings of every line, longest first (東海道新幹線 before 東海道線).
    private static let lineSpellings: [(line: ShinkansenLine, spelling: [Character], latin: Bool)] = {
        var list: [(line: ShinkansenLine, spelling: [Character], latin: Bool)] = []
        for line in ShinkansenLine.allCases {
            // Full names only: short forms collide with stations (横須賀) and with each other.
            list.append((line, Array(line.japaneseFullName), false))
            var en = [line.fullName]
            if line.isShinkansen { en.append(line.englishName + "-Shinkansen") }
            for name in en {
                list.append((line, lowercasedChars(TicketTextParser.normalize(name)), true))
            }
        }
        return list.sorted { $0.spelling.count > $1.spelling.count }
    }()

    /// Lines named in the text (full names, and two-letter JR/private line codes like "JY").
    fileprivate static func mentionedLines(in s: String) -> [LineHit] {
        var text = lowercasedChars(s)
        var hits: [LineHit] = []
        for (line, spelling, latin) in lineSpellings where spelling.count <= text.count {
            var start = 0
            while start + spelling.count <= text.count {
                guard text[start] == spelling[0], Array(text[start..<(start + spelling.count)]) == spelling else {
                    start += 1
                    continue
                }
                let end = start + spelling.count
                let before: Character = start > 0 ? text[start - 1] : " "
                let after: Character = end < text.count ? text[end] : " "
                if !latin || (!isLatinLetter(before) && !isLatinLetter(after)) {
                    hits.append(LineHit(line: line, range: start..<end))
                    for k in start..<end { text[k] = " " }
                    start = end
                } else {
                    start += 1
                }
            }
        }
        // Two-letter codes, upper case, as whole words.
        let original = Array(s)
        for token in tokens(in: s) where token.word.count == 2 {
            let raw = String(original[token.range])
            guard raw == raw.uppercased(), let line = ShinkansenLine.allCases.first(where: { $0.lineCode == raw }),
                  !hits.contains(where: { $0.range.overlaps(token.range) }) else { continue }
            hits.append(LineHit(line: line, range: token.range))
        }
        return hits.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// Shinkansen through-running: a train on the first line also serves the second.
    static let throughPairs: Set<String> = ["tokaido-sanyo", "sanyo-kyushu", "tohoku-hokkaido", "tohoku-yamagata", "tohoku-akita"]

    /// True when a train shown as `a` can be the plan's `b` (same line or through-running).
    static func compatible(_ a: ShinkansenLine?, _ b: ShinkansenLine?) -> Bool {
        guard let a, let b else { return true }
        return a == b || throughPairs.contains("\(a.rawValue)-\(b.rawValue)") || throughPairs.contains("\(b.rawValue)-\(a.rawValue)")
    }

    private static func inferLine(service: BoardService?, destinationID: String?,
                                  settings: RowSettings) -> (line: ShinkansenLine, confidence: Double)? {
        let here = settings.boardStationID.flatMap(StationCatalog.station(id:))
        let destination = destinationID.flatMap(StationCatalog.station(id:))
        if let service, service.isShinkansen {
            if let here, let line = service.lines.first(where: { here.lines.contains($0) }) { return (line, 0.9) }
            if let line = service.lines.first(where: { settings.context.lines.contains($0) || settings.boardLines.contains($0) }) {
                return (line, 0.85)
            }
            if let destination, let line = service.lines.first(where: { destination.lines.contains($0) }) {
                return (line, service.lines.count == 1 ? 0.9 : 0.75)
            }
            return service.lines.first.map { ($0, service.lines.count == 1 ? 0.85 : 0.6) }
        }
        let allowed: (ShinkansenLine) -> Bool = { line in
            // A commuter type never runs on the Shinkansen.
            service == nil || !line.isShinkansen
        }
        let boardLines = settings.boardLines.filter(allowed)
        if boardLines.count == 1 { return (boardLines[0], 0.9) }
        if let destination {
            if let line = boardLines.first(where: { destination.lines.contains($0) }) { return (line, 0.8) }
            if let line = settings.context.lines.filter(allowed).first(where: { destination.lines.contains($0) }) {
                return (line, 0.75)
            }
            if let here {
                let shared = destination.lines.filter { here.lines.contains($0) && allowed($0) }
                if shared.count == 1 { return (shared[0], 0.7) }
            }
        }
        return nil
    }

    // MARK: Headings

    private static let headerWords = [
        "発車時刻", "時刻", "行先", "番線", "のりば", "種別", "列車名", "備考", "記事", "発車", "両数",
        "time", "destination", "track", "platform", "train", "departure", "departures", "remarks", "type",
        "status", "for", "cars", "dep",
    ]

    /// A column heading row: two or more heading words and nothing else that looks like data.
    static func isHeader(_ text: String) -> Bool {
        let lower = text.lowercased()
        var count = 0
        for word in headerWords {
            if GroundingText.containsJapanese(word) {
                if lower.contains(word) { count += 1 }
            } else if tokens(in: lower).contains(where: { $0.word == word }) {
                count += 1
            }
        }
        return count >= 2
    }

    /// "東京駅", "Tokyo Station", "Tokyo Sta." in a heading (the longest exact station name
    /// right before 駅 / Station).
    static func headingStation(in text: String) -> String? {
        for m in GroundingText.matches(#"([\p{Han}\p{Hiragana}\p{Katakana}ー々ヶ]{1,10})駅"#, in: text) {
            guard let name = m.groups[0] else { continue }
            let chars = Array(name)
            for start in chars.indices where chars.count - start >= 2 {
                if let station = exactStation(String(chars[start...])) { return station.id }
            }
        }
        let words = text.split(separator: " ").map(String.init)
        for (i, word) in words.enumerated()
        where ["station", "sta"].contains(word.lowercased().trimmingCharacters(in: .punctuationCharacters)) {
            for k in stride(from: min(3, i), through: 1, by: -1) {
                if let station = exactStation(words[(i - k)..<i].joined(separator: " ")) { return station.id }
            }
        }
        return nil
    }

    private static func exactStation(_ name: String) -> ShinkansenStation? {
        guard let station = StationCatalog.match(name: name), StationCatalog.matchKind(name, station) == .exact else { return nil }
        return station
    }

    private static func containsAny(_ text: String, _ words: [String]) -> Bool {
        words.contains { text.contains($0) }
    }

    // MARK: Order and duplicates

    /// Bilingual boards (and two photos of a flipping board) list a train twice: same time
    /// and the same train number or destination. Fields with higher confidence win.
    static func deduplicated(_ rows: [BoardRow]) -> [BoardRow] {
        var result: [BoardRow] = []
        for row in rows {
            if let i = result.firstIndex(where: { same($0, row) }) {
                result[i] = combined(result[i], row)
            } else {
                result.append(row)
            }
        }
        return result
    }

    private static func same(_ a: BoardRow, _ b: BoardRow) -> Bool {
        guard let ta = a.time, ta == b.time else { return false }
        if let na = a.trainNumber, let nb = b.trainNumber { return na == nb }
        if let da = a.destinationID, let db = b.destinationID {
            return da == db && (a.service == nil || b.service == nil || a.service?.english == b.service?.english)
        }
        return false
    }

    private static func combined(_ a: BoardRow, _ b: BoardRow) -> BoardRow {
        var out = a
        func better(_ field: BoardField) -> Bool { b.confidence(for: field) > a.confidence(for: field) }
        if better(.service) { out.service = b.service; out.confidence[.service] = b.confidence[.service] }
        if better(.trainNumber) { out.trainNumber = b.trainNumber; out.confidence[.trainNumber] = b.confidence[.trainNumber] }
        if better(.destination) {
            out.destination = b.destination
            out.destinationJa = b.destinationJa
            out.destinationID = b.destinationID
            out.confidence[.destination] = b.confidence[.destination]
        }
        if better(.platform) { out.platform = b.platform; out.confidence[.platform] = b.confidence[.platform] }
        if b.status.rank > a.status.rank || (b.status.rank == a.status.rank && better(.status)) {
            out.status = b.status
            out.confidence[.status] = b.confidence[.status]
        }
        if better(.line) { out.line = b.line; out.confidence[.line] = b.confidence[.line] }
        if out.expectedTime == nil { out.expectedTime = b.expectedTime }
        out.text = a.text + " / " + b.text
        return out
    }

    /// Departure order whatever order the OCR read the rows in: sorted by clock time, starting
    /// after the largest gap on the 24 h circle (so 23:50, 0:05 stays in that order).
    static func departureOrder(_ rows: [BoardRow]) -> [BoardRow] {
        let timed = rows.enumerated().compactMap { item -> (row: BoardRow, minutes: Int, index: Int)? in
            item.element.time.map { (item.element, $0.minutes, item.offset) }
        }
        .sorted { $0.minutes != $1.minutes ? $0.minutes < $1.minutes : $0.index < $1.index }
        guard timed.count > 1 else { return timed.map(\.row) }
        var start = 0
        var largestGap = timed[0].minutes + 1440 - timed[timed.count - 1].minutes
        for i in 1..<timed.count {
            let gap = timed[i].minutes - timed[i - 1].minutes
            if gap > largestGap {
                largestGap = gap
                start = i
            }
        }
        return (Array(timed[start...]) + Array(timed[..<start])).map(\.row)
    }
}

// MARK: - Which row is "your train"

struct BoardMatch: Sendable, Equatable {
    enum Reason: Sendable, Equatable {
        /// The plan's departure (same scheduled minute ± 2, compatible line).
        case plannedTrain
        /// The next train to the plan's destination (`exact`) or beyond it on the same line.
        case towardDestination(exact: Bool)
        /// No plan, or nothing matched it: the next departure.
        case nextDeparture
    }

    var rowIndex: Int
    var reason: Reason
    /// Minutes from now until it leaves (scheduled + the board's delay); negative = just left.
    var minutesUntil: Int
}

enum BoardMatcher {
    /// Picks the user's train. Cancelled trains and trains that left more than a minute ago
    /// are skipped (a delayed train counts from its delayed time).
    static func yourTrain(in reading: BoardReading, plan: TrainPlan?, now: Date, calendar: Calendar) -> BoardMatch? {
        let parts = calendar.dateComponents([.hour, .minute], from: now)
        let nowClock = BoardClock(hour: parts.hour ?? 0, minute: parts.minute ?? 0)
        func until(_ row: BoardRow) -> Int? {
            row.time.map { BoardClock.circular($0.minutes + row.delayForTiming - nowClock.minutes) }
        }
        let rows = reading.rows

        if let plan {
            let planned = BoardClock(hour: plan.departureTime.hour ?? 0, minute: plan.departureTime.minute ?? 0)
            let candidates = rows.indices.compactMap { i -> (Int, Int, Int)? in
                guard let time = rows[i].time, let wait = until(rows[i]), wait >= -2,
                      BoardTextParser.compatible(rows[i].line, plan.line),
                      towards(rows[i], plan: plan) != false else { return nil }
                let off = abs(time.circularMinutes(since: planned))
                return off <= 2 ? (i, off, wait) : nil
            }
            if let best = candidates.min(by: { $0.1 != $1.1 ? $0.1 < $1.1 : $0.2 < $1.2 }) {
                return BoardMatch(rowIndex: best.0, reason: .plannedTrain, minutesUntil: best.2)
            }
            let toward = rows.indices.compactMap { i -> (Int, Bool, Int)? in
                guard rows[i].status != .cancelled, let wait = until(rows[i]), wait >= -1,
                      BoardTextParser.compatible(rows[i].line, plan.line) else { return nil }
                if rows[i].destinationID != nil, rows[i].destinationID == StationCatalog.match(name: plan.arrivalStation ?? "")?.id {
                    return (i, true, wait)
                }
                return towards(rows[i], plan: plan) == true ? (i, false, wait) : nil
            }
            if let best = toward.min(by: { $0.2 < $1.2 }) {
                return BoardMatch(rowIndex: best.0, reason: .towardDestination(exact: best.1), minutesUntil: best.2)
            }
        }

        let next = rows.indices.compactMap { i -> (Int, Int, Bool)? in
            guard rows[i].status != .cancelled, let wait = until(rows[i]), wait >= -1 else { return nil }
            return (i, wait, plan.map { BoardTextParser.compatible(rows[i].line, $0.line) } ?? true)
        }
        let onPlanLine = next.filter { $0.2 }
        let preferred = onPlanLine.isEmpty ? next : onPlanLine
        return preferred.min(by: { $0.1 < $1.1 }).map { BoardMatch(rowIndex: $0.0, reason: .nextDeparture, minutesUntil: $0.1) }
    }

    /// True when the row's destination is the plan's destination or beyond it in the same
    /// direction on one line; false when it heads the other way; nil when unknown.
    static func towards(_ row: BoardRow, plan: TrainPlan) -> Bool? {
        guard let destID = row.destinationID,
              let from = StationCatalog.match(name: plan.departureStation),
              let to = StationCatalog.match(name: plan.arrivalStation ?? ""),
              let dest = StationCatalog.station(id: destID) else { return nil }
        if dest.id == to.id { return true }
        let lines = [row.line, plan.line].compactMap { $0 }
        for line in lines {
            guard let a = from.order[line], let b = to.order[line], let c = dest.order[line], a != b, a != c else { continue }
            let sameDirection = (b - a).signum() == (c - a).signum()
            if !sameDirection { return false }
            return abs(c - a) >= abs(b - a)
        }
        return nil
    }
}

// MARK: - Model fill (candidates, prompt, fusion)

/// Values that literally occur in the board text. The model may only choose among these.
struct BoardCandidates: Sendable, Equatable {
    var times: [String] = []
    var services: [String] = []
    var trainNumbers: [Int] = []
    var stations: [String] = []
    var platforms: [Int] = []
    var delays: [Int] = []

    var isEmpty: Bool {
        times.isEmpty && services.isEmpty && trainNumbers.isEmpty && stations.isEmpty && platforms.isEmpty && delays.isEmpty
    }

    static func extract(_ text: String) -> BoardCandidates {
        var c = BoardCandidates()
        func add<T: Equatable>(_ value: T, to list: inout [T]) { if !list.contains(value) { list.append(value) } }
        let numeric = BoardTextParser.fixDigitNoise(BoardTextParser.normalize(text))
        let lower = BoardTextParser.fixLetterNoise(numeric).lowercased()

        for m in GroundingText.matches(#"(?<![\d:])(\d{1,2})\s?[:;]\s?(\d{2})(?!\d)|(?<!\d)(\d{1,2})\s?時\s?(\d{1,2})\s?分"#, in: numeric) {
            let hour = (m.groups[0] ?? m.groups[safe: 2] ?? nil).flatMap { Int($0) }
            let minute = (m.groups[1] ?? m.groups[safe: 3] ?? nil).flatMap { Int($0) }
            if let hour, let minute, (0...23).contains(hour), (0...59).contains(minute) {
                add(BoardClock(hour: hour, minute: minute).label, to: &c.times)
            }
        }
        for service in BoardTextParser.allServices
        where BoardFieldFusion.serviceOccurs(service, lower: lower, text: numeric) {
            add(service.english, to: &c.services)
        }
        for m in GroundingText.matches(#"(?<![\d:])(\d{1,4})(?![\d:])"#, in: numeric) {
            guard let n = m.groups[0].flatMap({ Int($0) }), n > 0 else { continue }
            if n >= 1, n <= 40 { add(n, to: &c.platforms) }
            if n <= 600 { add(n, to: &c.delays) }
            add(n, to: &c.trainNumbers)
        }
        for station in StationCatalog.all where BoardFieldFusion.stationOccurs(station, lower: lower, text: numeric) {
            add(station.nameEn, to: &c.stations)
        }
        if !BoardFieldFusion.hasDelayWord(numeric) { c.delays = [] }
        return c
    }
}

/// What the model chose (each value a candidate or nil for "unknown").
struct BoardLLMFields: Sendable, Equatable {
    var service: String?
    var trainNumber: Int?
    var destination: String?
    var platform: Int?
    /// "H:MM".
    var time: String?
    var delayMinutes: Int?

    init(service: String? = nil, trainNumber: Int? = nil, destination: String? = nil, platform: Int? = nil,
         time: String? = nil, delayMinutes: Int? = nil) {
        self.service = service
        self.trainNumber = trainNumber
        self.destination = destination
        self.platform = platform
        self.time = time
        self.delayMinutes = delayMinutes
    }
}

enum BoardLLMPrompt {
    static let version = "board-v1"
    static let maxLines = 12
    /// The value the schema uses for "not on the board".
    static let unknown = "unknown"

    static let instructions = """
    You read one row of a Japanese railway departure board. Pick each field only from the \
    allowed values; answer unknown when the row does not say it clearly.
    """

    /// The row first, then a few neighbouring lines for context (headings).
    static func prompt(row: String, context: [String]) -> String {
        let others = context.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != row }
            .prefix(maxLines - 1)
        let numbered = others.enumerated().map { "\($0.offset + 1). \($0.element)" }
        return "Row to read:\n\(row)\n\nOther board lines:\n" + numbered.joined(separator: "\n")
    }
}

enum BoardFieldFusion {
    /// Parser fields at or above this are kept as they are.
    static let keepThreshold = 0.8
    /// Confidence given to an accepted, evidence-supported model value.
    static let modelConfidence = 0.7

    /// Per weak field: take the model's value only when the row text supports it; strong
    /// parser fields always win. Never invents a field the text does not contain.
    static func merge(row: BoardRow, llm: BoardLLMFields?, context: BoardContext = BoardContext()) -> BoardRow {
        guard let llm else { return row }
        var out = row
        let numeric = BoardTextParser.fixDigitNoise(BoardTextParser.normalize(row.text))
        let lower = BoardTextParser.fixLetterNoise(numeric).lowercased()
        func weak(_ field: BoardField) -> Bool { row.confidence(for: field) < keepThreshold }
        func standalone(_ n: Int) -> Bool {
            !GroundingText.matches("(?<![\\d:])\(n)(?![\\d:])", in: numeric).isEmpty
        }

        if weak(.service), let name = usable(llm.service),
           let service = BoardTextParser.allServices.first(where: {
               $0.english.lowercased() == name.lowercased() || $0.japanese == name
           }), serviceOccurs(service, lower: lower, text: numeric) {
            out.service = service
            out.confidence[.service] = modelConfidence
        }
        if weak(.trainNumber), let number = llm.trainNumber, (1...9999).contains(number), standalone(number) {
            out.trainNumber = number
            out.confidence[.trainNumber] = modelConfidence
        }
        if weak(.destination), let name = usable(llm.destination), let station = StationCatalog.match(name: name),
           stationOccurs(station, lower: lower, text: numeric) {
            out.destination = station.nameEn
            out.destinationJa = station.nameJa
            out.destinationID = station.id
            out.confidence[.destination] = modelConfidence
        }
        if weak(.platform), let platform = llm.platform, (1...40).contains(platform), standalone(platform),
           platform != out.trainNumber, !(out.time.map { $0.hour == platform || $0.minute == platform } ?? false) {
            out.platform = platform
            out.confidence[.platform] = modelConfidence
        }
        if weak(.time), let text = usable(llm.time), let time = TicketCandidates.parseTime(text),
           BoardCandidates.extract(row.text).times.contains(BoardClock(hour: time.hour, minute: time.minute).label) {
            out.time = BoardClock(hour: time.hour, minute: time.minute)
            out.confidence[.time] = modelConfidence
        }
        if weak(.status), let minutes = llm.delayMinutes, (1...600).contains(minutes), standalone(minutes),
           hasDelayWord(numeric), !out.status.isStopped {
            out.status = .delayed(minutes: minutes)
            out.confidence[.status] = modelConfidence
        }
        return out
    }

    /// The text says the train is late (遅れ, 遅延, "+N", delay, late).
    static func hasDelayWord(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["遅れ", "遅延", "+"].contains { text.contains($0) } || ["delay", "late"].contains { lower.contains($0) }
    }

    private static func usable(_ value: String?) -> String? {
        guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty,
              v.lowercased() != BoardLLMPrompt.unknown else { return nil }
        return v
    }

    /// The service's Japanese or English spelling occurs in the text (whole word for English).
    static func serviceOccurs(_ service: BoardService, lower: String, text: String) -> Bool {
        if ([service.japanese] + service.aliasesJa).contains(where: { text.contains($0) }) { return true }
        return ([service.english.lowercased()] + service.aliasesEn).contains { spelling in
            let escaped = NSRegularExpression.escapedPattern(for: TicketTextParser.normalize(spelling))
            return lower.range(of: "(?<![a-z])" + escaped + "(?![a-z])", options: .regularExpression) != nil
        }
    }

    /// The station's kanji, or its romaji as whole words, occurs in the text.
    static func stationOccurs(_ station: ShinkansenStation, lower: String, text: String) -> Bool {
        if station.nameJa.count >= 2, text.contains(station.nameJa) { return true }
        let words = SearchKey.words(station.nameEn).map(SearchKey.collapse)
        guard !words.isEmpty else { return false }
        let tokens = BoardTextParser.tokens(in: lower).map { SearchKey.collapse($0.word) }
        if words.count > 1, tokens.contains(words.joined()) { return true }
        guard tokens.count >= words.count else { return false }
        for i in 0...(tokens.count - words.count) where Array(tokens[i..<(i + words.count)]) == words { return true }
        return false
    }
}

// MARK: - Cross-check with our status and the plan

enum BoardCheck: Sendable, Equatable {
    /// The board and our feed say the same.
    case feedAgrees
    /// The board shows a delay (minutes when it gives them) while our feed says the line is normal.
    case boardShowsDelay(minutes: Int?)
    /// Our feed shows a delay the board does not show for this train.
    case feedShowsDelay(minutes: Int?)
    /// Both show a delay, at least 5 min apart.
    case delayDiffers(board: Int, feed: Int)
    /// The board says suspended or cancelled; our feed doesn't.
    case boardStopped
    /// Our feed says the line is suspended; the board still lists the train.
    case feedSuspended
    /// Our status is more than 10 min old.
    case feedStale
    /// We have no status for the line.
    case noFeed
    /// The plan's train leaves at a different time.
    case differentTrain(planned: BoardClock, board: BoardClock)
    /// The row is on another line than the plan.
    case otherLine(board: ShinkansenLine, plan: ShinkansenLine)
    /// The platform differs from the one saved earlier today.
    case platformChanged(from: Int, to: Int)
}

enum BoardCrossCheck {
    /// Compares the row with our line status and the user's plan. Information only: the
    /// board never moves an alarm (only `WakePlanner.decide` can, from our own feed).
    static func evaluate(row: BoardRow, status: LineStatus?, plan: TrainPlan?, pinnedPlatform: Int? = nil,
                         now: Date) -> [BoardCheck] {
        var checks: [BoardCheck] = []
        if let status, row.line == nil || BoardTextParser.compatible(row.line, status.line) {
            if abs(now.timeIntervalSince(status.fetchedAt)) > WakePlanner.staleAfter {
                checks.append(.feedStale)
            } else {
                checks += compare(row.status, status)
            }
        } else {
            checks.append(.noFeed)
        }
        if let plan {
            if let line = row.line, !BoardTextParser.compatible(line, plan.line) {
                checks.append(.otherLine(board: line, plan: plan.line))
            }
            if let time = row.time, let hour = plan.departureTime.hour, let minute = plan.departureTime.minute {
                let planned = BoardClock(hour: hour, minute: minute)
                if abs(time.circularMinutes(since: planned)) > 2 { checks.append(.differentTrain(planned: planned, board: time)) }
            }
        }
        if let pinnedPlatform, let platform = row.platform, pinnedPlatform != platform {
            checks.append(.platformChanged(from: pinnedPlatform, to: platform))
        }
        return checks
    }

    private static func compare(_ board: BoardTrainStatus, _ feed: LineStatus) -> [BoardCheck] {
        let feedDelay = feed.kind == .delayed ? feed.delayMinutes : nil
        switch (board, feed.kind) {
        case (.suspended, .suspended), (.cancelled, .suspended):
            return [.feedAgrees]
        case (.suspended, _), (.cancelled, _):
            return [.boardStopped]
        case (_, .suspended):
            return [.feedSuspended]
        case (.delayed(let minutes), .delayed):
            if let minutes, let feedDelay, abs(minutes - feedDelay) >= 5 { return [.delayDiffers(board: minutes, feed: feedDelay)] }
            return [.feedAgrees]
        case (.delayed(let minutes), _):
            return [.boardShowsDelay(minutes: minutes)]
        case (.onTime, .delayed), (.unknown, .delayed):
            return [.feedShowsDelay(minutes: feedDelay)]
        case (.onTime, _):
            return [.feedAgrees]
        default:
            return []
        }
    }
}

// MARK: - Card text

enum BoardCardText {
    /// "Platform 14, Nozomi 225 to Shin-Ōsaka, 3 min late" /
    /// "14番線 のぞみ225号 新大阪行き 3分遅れ".
    static func summary(_ row: BoardRow, japanese: Bool) -> String {
        if japanese {
            var parts: [String] = []
            if let platform = row.platform { parts.append("\(platform)番線") }
            if let label = row.trainLabelJa { parts.append(label) }
            if let destination = row.destinationJa ?? row.destination { parts.append("\(destination)行き") }
            if let status = statusText(row.status, japanese: true) { parts.append(status) }
            return parts.joined(separator: " ")
        }
        var parts: [String] = []
        if let platform = row.platform { parts.append("Platform \(platform)") }
        let train = row.trainLabel ?? (row.destination != nil ? "Train" : nil)
        if let train {
            parts.append(row.destination.map { "\(train) to \($0)" } ?? train)
        }
        if let status = statusText(row.status, japanese: false) { parts.append(status) }
        return parts.joined(separator: ", ")
    }

    static func statusText(_ status: BoardTrainStatus, japanese: Bool) -> String? {
        switch status {
        case .unknown: nil
        case .onTime: japanese ? "定刻" : "on time"
        case .delayed(let minutes?): japanese ? "\(minutes)分遅れ" : "\(minutes) min late"
        case .delayed: japanese ? "遅れ" : "delayed"
        case .suspended: japanese ? "運転見合わせ" : "service suspended"
        case .cancelled: japanese ? "運休" : "cancelled"
        }
    }

    /// Facts the card may state: the board text itself (its numbers are allowed), the
    /// station names and the delay computed from times.
    static func facts(for row: BoardRow, japanese: Bool) -> FactSheet {
        var facts: [Fact] = [Fact(id: .operatorMessage, value: .text(row.text))]
        let names = [row.destination, row.destinationJa].compactMap { $0 }.joined(separator: " ")
        if !names.isEmpty { facts.append(Fact(id: .operatorMessage, value: .text(names))) }
        if let time = row.time { facts.append(Fact(id: .departureTime, value: .clock(hour: time.hour, minute: time.minute))) }
        if let minutes = row.status.delayMinutes { facts.append(Fact(id: .delay, value: .minutes(minutes))) }
        if let service = row.service, service.isShinkansen { facts.append(Fact(id: .trainName, value: .text(service.english))) }
        if let line = row.line { facts.append(Fact(id: .line, value: .line(line))) }
        let kind: LineStatusKind = row.status.isStopped ? .suspended : (row.status.isDelayed ? .delayed : .normal)
        facts.append(Fact(id: .statusKind, value: .text(kind.rawValue)))
        return FactSheet(facts: facts, locale: japanese ? "ja" : "en")
    }

    /// The summary when every number in it is supported by the board (and no forbidden
    /// claim slipped in); otherwise a plain "check the board".
    static func groundedSummary(_ row: BoardRow, japanese: Bool) -> String {
        let text = summary(row, japanese: japanese)
        let report = NumberConsistencyChecker.check(text, against: facts(for: row, japanese: japanese))
        guard !text.isEmpty, report.unsupportedNumbers.isEmpty, report.forbiddenClaims.isEmpty else {
            return japanese ? "掲示板を確認してください" : "Check the board"
        }
        return text
    }
}

// MARK: - "Use this for my plan" and the nap hand-off

/// Today's train and platform from a board, saved for one plan on one day (one-off). It is a
/// note on the plan card: it never changes the plan or its alarm.
struct BoardPin: Codable, Sendable, Equatable {
    var planID: UUID
    var year: Int
    var month: Int
    var day: Int
    /// "Nozomi 225".
    var trainLabel: String?
    var platform: Int?
    /// "7:33".
    var departure: String?
    var destination: String?
    var savedAt: Date

    static func make(planID: UUID, row: BoardRow, now: Date, calendar: Calendar) -> BoardPin {
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        return BoardPin(planID: planID, year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0,
                        trainLabel: row.trainLabel, platform: row.platform, departure: row.time?.label,
                        destination: row.destination, savedAt: now)
    }

    /// True on the day it was saved.
    func isFor(_ date: Date, calendar: Calendar) -> Bool {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return parts.year == year && parts.month == month && parts.day == day
    }
}

/// What the nap alarm needs: line, boarding stop, stop to wake for, service type.
struct BoardNapHandoff: Sendable, Equatable {
    var line: ShinkansenLine
    var fromID: String
    var toID: String
    var allStations: Bool

    var destinationName: String { NapRoute.name(of: toID) }

    /// From the board's station (or the plan's) to the plan's destination when this train
    /// goes there, else to the train's destination. Nil when the nap alarm has no timetable
    /// for the ride.
    static func make(row: BoardRow, boardStationID: String?, plan: TrainPlan?) -> BoardNapHandoff? {
        let fromID = boardStationID ?? plan.flatMap { StationCatalog.match(name: $0.departureStation)?.id }
        guard let fromID else { return nil }
        let lines = [row.line, plan?.line].compactMap { $0 }.filter { LineStops.timetable(for: $0) != nil }
        for line in lines {
            let stops = LineStops.stationIDs(on: line)
            guard let a = stops.firstIndex(of: fromID) else { continue }
            let allStations = row.service?.stopsEverywhere == true && (LineStops.timetable(for: line)?.hasServiceChoice ?? false)
            let service: NapService = allStations ? .allStations : .fastest
            var targets: [String] = []
            if let plan, let arrival = StationCatalog.match(name: plan.arrivalStation ?? "")?.id {
                // Only when this train runs that way (or the board doesn't say where it goes).
                let destIndex = row.destinationID.flatMap { stops.firstIndex(of: $0) }
                if let b = stops.firstIndex(of: arrival),
                   destIndex.map({ ($0 - a).signum() == (b - a).signum() && abs($0 - a) >= abs(b - a) }) ?? true {
                    targets.append(arrival)
                }
            }
            if let dest = row.destinationID { targets.append(dest) }
            for toID in targets where toID != fromID && LineStops.route(line: line, from: fromID, to: toID, service: service) != nil {
                return BoardNapHandoff(line: line, fromID: fromID, toID: toID, allStations: allStations)
            }
        }
        return nil
    }
}

// MARK: - Helpers

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
