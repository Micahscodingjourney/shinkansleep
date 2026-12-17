//
//  IntelligenceGrounding.swift
//  Shinkansleep — Core
//
//  Grounding for every on-device language-model output (docs/AI.md section 2.4).
//
//  "Numbers come from code, words from the model": the model writes delexicalized text that
//  refers to values only through `{slots}`; `SlotRenderer` fills the slots from a typed
//  `FactSheet`; `NumberConsistencyChecker` then extracts every numeric mention (ASCII and
//  full-width digits, clock forms, kanji numerals, English number words), every line/train
//  name and every forbidden claim from the final text and verifies each against the facts.
//  Anything unsupported sends the caller to its deterministic template.
//
//  Pure Foundation: compiled and tested on Linux.
//

import Foundation

// MARK: - Facts

/// Slot names. The raw value is the slot spelling, e.g. `{wakeTime}`.
enum FactID: String, Codable, Sendable, CaseIterable {
    case wakeTime, normalWakeTime, extraSleep, delay, departureTime, line, trainName, statusKind,
         delayProbability, delayThreshold, firstEventTime, firstEventTitle, marginMinutes, tempC,
         precipitation, expectedResumeTime
    /// Codable mirror of `WakeDecision.Reason` (`WakeOutcome.Reason.rawValue`). Added to the
    /// AI.md list so templates can be chosen from the fact sheet alone.
    case reason
    /// Operator notice text (Ask's `get_status` tool); its numbers are allowed.
    case operatorMessage
    // Wave 1 (polish): scheduled departure + live delay, for the "I'm late" message.
    case expectedDeparture
}

/// A typed value. Numbers are never free text.
enum FactValue: Codable, Sendable, Equatable {
    case int(Int)
    case clock(hour: Int, minute: Int)
    case minutes(Int)
    case percent(Int)
    case text(String)
    case line(ShinkansenLine)
}

struct Fact: Codable, Sendable, Equatable {
    let id: FactID
    let value: FactValue
}

/// All facts for one generation.
struct FactSheet: Codable, Sendable, Equatable {
    var facts: [Fact]
    /// "en" or "ja".
    var locale: String

    init(facts: [Fact] = [], locale: String = "en") {
        self.facts = facts
        self.locale = locale
    }

    subscript(id: FactID) -> FactValue? {
        get { facts.last { $0.id == id }?.value }
        set {
            facts.removeAll { $0.id == id }
            if let newValue { facts.append(Fact(id: id, value: newValue)) }
        }
    }

    var isJapanese: Bool { locale.hasPrefix("ja") }

    /// Convenience for `.text` facts.
    func text(_ id: FactID) -> String? {
        if case .text(let value)? = self[id] { return value }
        return nil
    }

    /// Convenience for `.minutes`/`.int`/`.percent` facts.
    func number(_ id: FactID) -> Int? {
        switch self[id] {
        case .int(let n)?, .minutes(let n)?, .percent(let n)?: return n
        default: return nil
        }
    }

    /// Every integer the final text may mention, with derived forms: clock times expand to
    /// hour (24 h and 12 h), minute and `hhmm`; minutes also as hours + minutes when >= 60.
    var allowedNumbers: Set<Int> {
        var allowed = Set<Int>()
        // The event title is stripped from drafts before checking, so digits inside it
        // ("Q3 review") must not license the same number elsewhere in the text.
        for fact in facts where fact.id != .firstEventTitle {
            switch fact.value {
            case .int(let n), .percent(let n):
                allowed.insert(abs(n))
            case .clock(let hour, let minute):
                allowed.insert(hour)
                allowed.insert(hour % 12 == 0 ? 12 : hour % 12)
                allowed.insert(minute)
                allowed.insert(hour * 100 + minute)
            case .minutes(let n):
                let m = abs(n)
                allowed.insert(m)
                if m >= 60 {
                    allowed.insert(m / 60)
                    if m % 60 != 0 { allowed.insert(m % 60) }
                }
            case .text(let text):
                for mention in NumberExtractor.mentions(in: text) { allowed.insert(mention.value) }
            case .line:
                break
            }
        }
        return allowed
    }

    /// Stable content hash (FNV-1a 64 over sorted-key JSON), used to reuse a pre-generated
    /// briefing only when the facts are unchanged.
    var stableHash: String {
        struct Canonical: Encodable { var locale: String; var facts: [Fact] }
        let sorted = facts.sorted { $0.id.rawValue < $1.id.rawValue }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(Canonical(locale: locale, facts: sorted))) ?? Data()
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: max(0, 16 - hex.count)) + hex
    }
}

// MARK: - Results

struct GroundingReport: Sendable, Equatable {
    var ok: Bool
    var unsupportedNumbers: [String]
    var unsupportedEntities: [String]
    var forbiddenClaims: [String]

    static let clean = GroundingReport(ok: true, unsupportedNumbers: [], unsupportedEntities: [], forbiddenClaims: [])
}

enum GroundingFailure: Error, Equatable, Sendable {
    case unknownSlot(String)
    case rawNumberInModelText(String)
    case unsupported(GroundingReport)
    case tooLong(Int)
    case wrongLanguage

    /// Short id for logs and eval reports.
    var code: String {
        switch self {
        case .unknownSlot: "unknownSlot"
        case .rawNumberInModelText: "rawNumber"
        case .unsupported: "unsupported"
        case .tooLong: "tooLong"
        case .wrongLanguage: "wrongLanguage"
        }
    }
}

// MARK: - Slot rendering

enum SlotRenderer {
    /// `{slotName}`.
    static let slotPattern = #"\{([A-Za-z]+)\}"#

    /// Slot names used in `template`, in order.
    static func slots(in template: String) -> [String] {
        GroundingText.matches(slotPattern, in: template).compactMap { $0.groups.first ?? nil }
    }

    /// Replaces every `{slot}` with its locale-formatted value ("7:12" / "7時12分").
    /// An unknown slot name, or a slot whose fact is missing, is a failure.
    static func render(_ template: String, facts: FactSheet, locale: Locale) -> Result<String, GroundingFailure> {
        let japanese = locale.identifier.hasPrefix("ja")
        var output = ""
        var cursor = template.startIndex
        for match in GroundingText.matches(slotPattern, in: template) {
            output += template[cursor..<match.range.lowerBound]
            let name = match.groups.first.flatMap { $0 } ?? ""
            guard let id = FactID(rawValue: name), let value = facts[id] else {
                return .failure(.unknownSlot(name))
            }
            output += format(value, japanese: japanese)
            cursor = match.range.upperBound
        }
        output += template[cursor...]
        return .success(output)
    }

    /// Locale formatting of one value.
    static func format(_ value: FactValue, japanese: Bool) -> String {
        switch value {
        case .int(let n):
            return "\(n)"
        case .clock(let hour, let minute):
            if japanese { return minute == 0 ? "\(hour)時" : "\(hour)時\(minute)分" }
            return "\(hour):\(minute < 10 ? "0" : "")\(minute)"
        case .minutes(let n):
            return duration(abs(n), japanese: japanese)
        case .percent(let n):
            return "\(n)%"
        case .text(let text):
            return text
        case .line(let line):
            return japanese ? line.japaneseFullName : line.fullName
        }
    }

    static func duration(_ minutes: Int, japanese: Bool) -> String {
        let hours = minutes / 60
        let rest = minutes % 60
        if japanese {
            if hours == 0 { return "\(rest)分" }
            return rest == 0 ? "\(hours)時間" : "\(hours)時間\(rest)分"
        }
        func unit(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
        if hours == 0 { return unit(rest, "minute") }
        return rest == 0 ? unit(hours, "hour") : "\(unit(hours, "hour")) \(unit(rest, "minute"))"
    }
}

// MARK: - Number extraction

/// One numeric mention found in text.
struct NumberMention: Sendable, Equatable {
    /// As written, e.g. "07", "十五", "twenty-five", "半".
    var text: String
    var value: Int
}

enum NumberExtractor {
    static let kanjiDigits: [Character: Int] = [
        "〇": 0, "零": 0, "一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
    ]
    static let kanjiMultipliers: [Character: Int] = ["十": 10, "百": 100, "千": 1000]

    /// Kanji compounds where 一 is not a number ("together", "for now", "best", "once more").
    static let kanjiIdioms = ["一緒", "一旦", "一応", "一番", "一層", "統一", "唯一"]

    static let units: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
        "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14,
        "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
    ]
    static let tens: [String: Int] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
    ]

    /// Every numeric mention: digit runs (full-width normalized, so "7:12" gives 7 and 12),
    /// kanji numerals up to 9999 ("二十五"), 半 after 時 (30), English words zero to
    /// ninety-nine ("twenty-five"), "half an hour"/"half past" (30) and "quarter" (15).
    static func mentions(in raw: String) -> [NumberMention] {
        let text = TicketTextParser.normalize(raw)
        var found: [NumberMention] = []

        // ASCII digits.
        for match in GroundingText.matches(#"\d+"#, in: text) {
            let digits = String(text[match.range])
            let value = Int(digits.suffix(9)) ?? Int.max
            found.append(NumberMention(text: digits, value: value))
        }

        // Kanji numerals.
        let chars = Array(text)
        var index = 0
        while index < chars.count {
            let c = chars[index]
            guard kanjiDigits[c] != nil || kanjiMultipliers[c] != nil else { index += 1; continue }
            var end = index
            while end < chars.count, kanjiDigits[chars[end]] != nil || kanjiMultipliers[chars[end]] != nil { end += 1 }
            let run = String(chars[index..<end])
            let following = end < chars.count ? String(chars[end]) : ""
            let preceding = index > 0 ? String(chars[index - 1]) : ""
            let isIdiom = kanjiIdioms.contains(run + following) || kanjiIdioms.contains(preceding + run)
            if !isIdiom, let value = kanjiValue(run) {
                found.append(NumberMention(text: run, value: value))
            }
            index = end
        }
        // 時半 = half past.
        for _ in GroundingText.matches("時半", in: text) {
            found.append(NumberMention(text: "半", value: 30))
        }

        // English number words.
        let lower = text.lowercased()
        let words = GroundingText.matches(#"[a-z]+"#, in: lower).map { (String(lower[$0.range]), $0.range) }
        var w = 0
        while w < words.count {
            let word = words[w].0
            if let ten = tens[word] {
                // "twenty five" / "twenty-five"
                if w + 1 < words.count, let unit = units[words[w + 1].0], unit > 0, unit < 10,
                   lower[words[w].1.upperBound..<words[w + 1].1.lowerBound].allSatisfy({ $0 == " " || $0 == "-" }) {
                    found.append(NumberMention(text: "\(word)-\(words[w + 1].0)", value: ten + unit))
                    w += 2
                    continue
                }
                found.append(NumberMention(text: word, value: ten))
            } else if let unit = units[word] {
                // "no one" is not a number.
                let previous = w > 0 ? words[w - 1].0 : ""
                if !(word == "one" && ["no", "every", "any", "some", "the", "this", "that", "each"].contains(previous)) {
                    found.append(NumberMention(text: word, value: unit))
                }
            } else if word == "half" {
                let next = w + 1 < words.count ? words[w + 1].0 : ""
                let after = w + 2 < words.count ? words[w + 2].0 : ""
                if next == "past" || next == "hour" || (next == "an" && after == "hour") {
                    found.append(NumberMention(text: "half", value: 30))
                }
            } else if word == "quarter" {
                found.append(NumberMention(text: word, value: 15))
            } else if word == "dozen" {
                found.append(NumberMention(text: word, value: 12))
            }
            w += 1
        }
        return found
    }

    /// Value of a kanji numeral run ("二十五" = 25, "三十" = 30, "千二百" = 1200, "二〇" = 20).
    static func kanjiValue(_ run: String) -> Int? {
        var total = 0
        var current = 0
        var sawDigit = false
        for c in run {
            if let d = kanjiDigits[c] {
                current = current * 10 + d
                sawDigit = true
            } else if let m = kanjiMultipliers[c] {
                total += max(current, 1) * m
                current = 0
                sawDigit = true
            } else {
                return nil
            }
        }
        guard sawDigit else { return nil }
        let value = total + current
        return value <= 9999 ? value : nil
    }
}

// MARK: - Entities

/// A line or train name mentioned in text.
struct EntityMention: Sendable, Equatable {
    enum Kind: Sendable, Equatable { case line(ShinkansenLine), train(String) }
    var text: String
    var kind: Kind
}

enum EntityExtractor {
    /// Service names that are also common words; matched only when not inside a kana word.
    static let ambiguousKanaNames: Set<String> = ["とき"]

    /// Line mentions ("Tōhoku Shinkansen", "Tokaido line", "東北新幹線", "東海道線") and train
    /// names ("Nozomi", "はやぶさ"). Longer mentions win (西九州 is not 九州).
    static func mentions(in raw: String) -> [EntityMention] {
        // Lowercasing leaves Japanese untouched, so one string serves both scripts and every
        // range below indexes the same string.
        let text = TicketTextParser.normalize(raw).lowercased()
        var spans: [(start: Int, end: Int, mention: EntityMention)] = []
        func add(_ pattern: String, _ kind: EntityMention.Kind) {
            for m in GroundingText.matches(pattern, in: text) {
                spans.append((text.distance(from: text.startIndex, to: m.range.lowerBound),
                              text.distance(from: text.startIndex, to: m.range.upperBound),
                              EntityMention(text: String(text[m.range]), kind: kind)))
            }
        }

        for line in ShinkansenLine.allCases where line.isShinkansen {
            let en = NSRegularExpression.escapedPattern(for: TicketTextParser.normalize(line.englishName).lowercased())
            let enPlain = en.replacingOccurrences(of: "'", with: "")
            for pattern in Set([en, enPlain]) {
                add("(?<![a-z])" + pattern + #"\s+(?:shinkansen|line)(?![a-z])"#, .line(line))
            }
            add(line.japaneseName + "(?:新幹線|線)", .line(line))
        }
        // Commuter lines by their full names ("yamanote line", "山手線"). The JR Tōkaidō Line
        // is left out: "Tokaido line" / "東海道線" already mean the Tōkaidō Shinkansen here.
        for line in ShinkansenLine.allCases where !line.isShinkansen && line != .tokaidoLine {
            let en = NSRegularExpression.escapedPattern(for: TicketTextParser.normalize(line.fullName).lowercased())
            add("(?<![a-z])" + en + "(?![a-z])", .line(line))
            add(NSRegularExpression.escapedPattern(for: line.japaneseName), .line(line))
        }
        for service in TicketTextParser.services {
            add("(?<![a-z])" + service.english.lowercased() + "(?![a-z])", .train(service.english))
            // Kana names are matched anywhere (Japanese puts particles right next to them:
            // "今朝のはやぶさは"), except とき, which is also the everyday word "when".
            let isCommonWord = ambiguousKanaNames.contains(service.japanese)
            add(isCommonWord ? "(?<![ぁ-ゟ])" + service.japanese + "(?![ぁ-ゟ])" : service.japanese, .train(service.english))
        }
        // Longer mentions win: "西九州新幹線" is not also "九州新幹線".
        return spans.filter { candidate in
            !spans.contains { other in
                other.start <= candidate.start && other.end >= candidate.end
                    && (other.end - other.start) > (candidate.end - candidate.start)
            }
        }
        .sorted { $0.start < $1.start }
        .map(\.mention)
    }
}

// MARK: - Checker

enum NumberConsistencyChecker {
    /// Words for suspension/cancellation: allowed only when `statusKind == suspended`.
    static let suspensionWords = ["suspend", "cancel", "運転見合わせ", "見合わせ", "運休"]
    /// Promises of arrival or safety: never allowed.
    static let promiseWords = ["guarantee", "definitely", "certainly", "promise", "必ず", "絶対", "確実"]

    /// Extracts every numeric mention, line/train name and forbidden claim and checks them
    /// against `facts`. The calendar title is removed first: it is user data inserted by code,
    /// not a claim by the model.
    static func check(_ text: String, against facts: FactSheet) -> GroundingReport {
        var body = text
        for fact in facts.facts {
            if fact.id == .firstEventTitle, case .text(let value) = fact.value, !value.isEmpty {
                body = body.replacingOccurrences(of: value, with: " ")
            }
        }

        let allowed = facts.allowedNumbers
        let unsupportedNumbers = NumberExtractor.mentions(in: body)
            .filter { !allowed.contains($0.value) }
            .map(\.text)

        var unsupportedEntities: [String] = []
        let factLine: ShinkansenLine? = if case .line(let l)? = facts[.line] { l } else { nil }
        // The fact may hold the English or the Japanese service name; compare canonical names.
        let factTrain = facts.text(.trainName).map { name in
            (TicketTextParser.services.first { $0.english.lowercased() == name.lowercased() || $0.japanese == name }?.english ?? name)
                .lowercased()
        }
        for mention in EntityExtractor.mentions(in: body) {
            switch mention.kind {
            case .line(let line):
                if line != factLine { unsupportedEntities.append(mention.text) }
            case .train(let name):
                if name.lowercased() != factTrain { unsupportedEntities.append(mention.text) }
            }
        }

        let lower = body.lowercased()
        var forbidden: [String] = []
        if facts.text(.statusKind) != LineStatusKind.suspended.rawValue {
            forbidden += suspensionWords.filter { lower.contains($0) }
        }
        forbidden += promiseWords.filter { lower.contains($0) }

        return GroundingReport(ok: unsupportedNumbers.isEmpty && unsupportedEntities.isEmpty && forbidden.isEmpty,
                               unsupportedNumbers: unsupportedNumbers,
                               unsupportedEntities: unsupportedEntities,
                               forbiddenClaims: forbidden)
    }

    /// The raw (pre-slot-filling) model text must not contain any number at all.
    static func rawNumber(in modelText: String) -> String? {
        let withoutSlots = GroundingText.replacing(SlotRenderer.slotPattern, in: modelText, with: " ")
        return NumberExtractor.mentions(in: withoutSlots).first?.text
    }
}

// MARK: - Text helpers

enum GroundingText {
    struct Match {
        var range: Range<String.Index>
        /// Capture groups 1...n.
        var groups: [String?]
    }

    static func matches(_ pattern: String, in text: String, caseInsensitive: Bool = false) -> [Match] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []) else {
            return []
        }
        let whole = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: whole).compactMap { result in
            guard let range = Range(result.range, in: text) else { return nil }
            let groups: [String?] = (0..<result.numberOfRanges).dropFirst().map { i in
                Range(result.range(at: i), in: text).map { String(text[$0]) }
            }
            return Match(range: range, groups: groups)
        }
    }

    static func replacing(_ pattern: String, in text: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let whole = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, range: whole, withTemplate: NSRegularExpression.escapedTemplate(for: replacement))
    }

    /// True when the text has any kana or kanji.
    static func containsJapanese(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) }
    }
}
