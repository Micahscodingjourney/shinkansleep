//
//  IntelligenceAsk.swift
//  Shinkansleep — Core
//
//  "Ask Shinkansleep", pure half (docs/AI.md section 5): the closed intent set, a
//  deterministic en/ja keyword parser (the fallback for the on-device intent model), commute
//  feasibility, proposed actions with their validator, per-day plan overrides that apply a
//  confirmed proposal (with undo), and templated answers.
//
//  Safety: anything that would change an alarm is only ever a `ProposedAction`. Code
//  validates it (never later than the latest safe wake), the user confirms it, code applies it.
//

import Foundation

// MARK: - Intent

enum AskDay: String, Codable, Sendable, CaseIterable {
    case today, tomorrow, nextAlarm
}

enum AskIntent: Codable, Sendable, Equatable {
    case canIMakeIt(eventTime: DateComponents?)
    case skipNext(day: AskDay)
    case whyAlarmMoved
    case lineStatus(ShinkansenLine?)
    case delayChance(ShinkansenLine?)
    case setWake(day: AskDay, hour: Int, minute: Int)
    case openQuestion(String)
    case unsupported

    /// True for intents that would change an alarm (and so become a `ProposedAction`).
    var isMutation: Bool {
        switch self {
        case .skipNext, .setWake: true
        default: false
        }
    }

    /// Short id for logs and eval reports.
    var kindName: String {
        switch self {
        case .canIMakeIt: "canIMakeIt"
        case .skipNext: "skipNext"
        case .whyAlarmMoved: "whyAlarmMoved"
        case .lineStatus: "lineStatus"
        case .delayChance: "delayChance"
        case .setWake: "setWake"
        case .openQuestion: "openQuestion"
        case .unsupported: "unsupported"
        }
    }
}

// MARK: - Keyword parser (deterministic fallback)

enum AskKeywordParser {
    /// Parses an English or Japanese request. Rules are ordered so that the most specific
    /// meaning wins; mutations need explicit wording, and any negation near a mutation word
    /// yields `.unsupported` (never a wrong change).
    static func parse(_ utterance: String, locale: Locale, now: Date, calendar: Calendar) -> AskIntent {
        let text = AskText.prepare(utterance)
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return .unsupported }

        let day = AskText.day(in: text)
        let time = AskText.time(in: text)
        let line = AskText.line(in: text)

        // 1. Why did the alarm move?
        if AskText.any(text, ["why", "なぜ", "なんで", "どうして", "何で"]),
           AskText.any(text, ["alarm", "ring", "rang", "move", "moved", "later", "earlier", "wake", "woke", "early", "late",
                              "shift", "change", "アラーム", "目覚まし", "鳴", "起こ", "遅", "早", "変", "ずれ"]) {
            return .whyAlarmMoved
        }

        // 2. Set a wake time: needs a time and an explicit set/wake verb.
        let setVerb = AskText.matches(text, #"(?<![a-z])(wake me|get me up|wake up at|set (?:my |the |an )?alarm|alarm (?:for|to|at)|change (?:my |the )?alarm|move (?:my |the )?alarm|ring at|ring me)(?![a-z])"#)
            || AskText.any(text, ["起こして", "おこして", "に設定", "にセット", "に変更", "に変えて", "にして", "起きたい", "鳴らして"])
        if let time, setVerb {
            if AskText.isNegated(text, verbs: "wake|set|change|move|ring") { return .unsupported }
            return .setWake(day: day, hour: time.hour, minute: time.minute)
        }

        // 3. Skip.
        let skipEnglish = AskText.matches(text, #"(?<![a-z])(skip(?: (?:my|the|tomorrow'?s|today'?s|next|this|it))*\s*(?:alarm|alarms|wake|wake-up|tomorrow|today|it|morning|day|monday|tuesday|wednesday|thursday|friday|saturday|sunday)|^skip$|^skip (?:please|pls)$|day off|don'?t wake me|do not wake me|i'?m off|i am off|off work|no alarm|don'?t need (?:an |my |the )?alarm|turn off (?:my |the |tomorrow'?s |today'?s )?alarm|cancel (?:my |the |tomorrow'?s |today'?s )?alarm|not going (?:in|to work)|work(?:ing)? from home|wfh|holiday|vacation)(?![a-z])"#)
        let skipJapanese = AskText.any(text, ["休み", "休暇", "スキップ", "起こさないで", "起こさなくて", "在宅", "有給", "休日",
                                              "アラームはいらない", "アラームいらない", "アラームを止めて", "アラームをオフ", "アラームを消して",
                                              "アラームなし", "アラーム不要", "目覚ましはいらない"])
        if skipEnglish || skipJapanese {
            // "Is the line on a holiday schedule?" is not a skip request.
            if AskText.any(text, ["schedule", "ダイヤ", "timetable"]) { return .lineStatus(line) }
            if AskText.isNegated(text, verbs: "skip|cancel|turn off|take") { return .unsupported }
            // "Don't wake me at 6" names a time: ambiguous between skipping and moving.
            if time != nil, AskText.any(text, ["起こさないで", "起こさなくて", "don't wake", "dont wake", "do not wake"]) {
                return .unsupported
            }
            // A skip is only a mutation when the user did not ask a question about it.
            if text.hasPrefix("did ") || text.hasPrefix("was ") || AskText.any(text, ["skipped", "スキップされ"]) {
                return .unsupported
            }
            return .skipNext(day: day)
        }

        // 4. Can I make it?
        let makeItEnglish = AskText.matches(text, #"(?<![a-z])(make it|make my|make the|be late for|late for|get there|arrive (?:on time|in time|by)|in time for|on time for|meeting|appointment|interview|class|standup|stand-up|shift starts|i have a|o'?clock in|will i make|can i make|can i still)(?![a-z])"#)
        let makeItJapanese = AskText.any(text, ["間に合", "まにあ", "遅刻", "会議", "打ち合わせ", "ミーティング", "予定", "約束", "面接", "授業", "着ける", "着くか", "着きますか"])
        if makeItEnglish || makeItJapanese {
            return .canIMakeIt(eventTime: time.map { DateComponents(hour: $0.hour, minute: $0.minute) })
        }

        // 5. Delay chance (before status: "chance of delays" mentions delays).
        if AskText.matches(text, #"(?<![a-z])(chance|chances|likely|likelihood|probability|odds|forecast|predict|prediction|risk|going to be (?:late|delayed)|will (?:it|the|my)(?: \w+){0,3} be (?:late|delayed)|expect(?:ed)? delays?)(?![a-z])"#)
            || AskText.any(text, ["確率", "可能性", "遅れそう", "見込み", "予想", "予報", "予測", "恐れ", "リスク", "遅れるかな", "遅れますか"]) {
            return .delayChance(line)
        }

        // 6. Line status.
        if AskText.matches(text, #"(?<![a-z])(status|running|delay|delays|delayed|late|on time|on schedule|problem|problems|disruption|disruptions|stopped|suspended|moving|service|how is|how's)(?![a-z])"#)
            || AskText.any(text, ["遅れ", "遅延", "運行", "状況", "止まって", "動いて", "見合わせ", "運休", "ダイヤ", "平常", "定刻", "動いてる"]) {
            return .lineStatus(line)
        }

        if line != nil, text.count <= 20 { return .lineStatus(line) }
        return .openQuestion(utterance.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// Text helpers shared by the parser and tests.
enum AskText {
    /// Full-width → ASCII, lowercase, kanji numerals → digits, curly apostrophes → '.
    static func prepare(_ utterance: String) -> String {
        let normalized = TicketTextParser.normalize(utterance)
            .replacingOccurrences(of: "’", with: "'")
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return arabicize(normalized)
    }

    /// Replaces kanji numerals with digits ("九時半" → "9時半"), keeping idioms (一緒, 一番).
    static func arabicize(_ text: String) -> String {
        let chars = Array(text)
        var out = ""
        var index = 0
        while index < chars.count {
            let c = chars[index]
            guard NumberExtractor.kanjiDigits[c] != nil || NumberExtractor.kanjiMultipliers[c] != nil else {
                out.append(c)
                index += 1
                continue
            }
            var end = index
            while end < chars.count,
                  NumberExtractor.kanjiDigits[chars[end]] != nil || NumberExtractor.kanjiMultipliers[chars[end]] != nil {
                end += 1
            }
            let run = String(chars[index..<end])
            let following = end < chars.count ? String(chars[end]) : ""
            let preceding = index > 0 ? String(chars[index - 1]) : ""
            let isIdiom = NumberExtractor.kanjiIdioms.contains(run + following)
                || NumberExtractor.kanjiIdioms.contains(preceding + run)
            if !isIdiom, let value = NumberExtractor.kanjiValue(run) { out += "\(value)" } else { out += run }
            index = end
        }
        return out
    }

    static func any(_ text: String, _ needles: [String]) -> Bool {
        needles.contains { text.contains($0) }
    }

    static func matches(_ text: String, _ pattern: String) -> Bool {
        !GroundingText.matches(pattern, in: text).isEmpty
    }

    /// "don't skip", "never cancel", "スキップしないで", "休みじゃない": a mutation verb under negation.
    static func isNegated(_ text: String, verbs: String) -> Bool {
        if matches(text, #"(?<![a-z])(don'?t|do not|never|not|no need to)\s+(?:"# + verbs + ")") { return true }
        let japanese = ["しないで", "しなくていい", "じゃない", "ではない", "じゃなく", "やめて", "やめない"]
        return any(text, japanese)
    }

    static func day(in text: String) -> AskDay {
        if any(text, ["tomorrow", "明日", "あした", "あす"]) { return .tomorrow }
        if any(text, ["today", "this morning", "今日", "今朝", "きょう"]) { return .today }
        return .nextAlarm
    }

    /// A clock time: "9:30", "9am", "9 pm", "9 o'clock", "at 6", "9時", "9時半", "9時30分", "午後3時".
    static func time(in text: String) -> (hour: Int, minute: Int)? {
        func valid(_ h: Int, _ m: Int) -> (hour: Int, minute: Int)? {
            (0...23).contains(h) && (0...59).contains(m) ? (h, m) : nil
        }
        func meridiem(_ hour: Int, _ marker: String?) -> Int {
            guard let marker else { return hour }
            let pm = marker.hasPrefix("p") || marker == "午後"
            if pm { return hour < 12 ? hour + 12 : hour }
            return hour == 12 ? 0 : hour
        }
        if let m = GroundingText.matches(#"(午前|午後)?\s*(\d{1,2})\s*時(?!間)\s*(?:(半)|(\d{1,2})\s*分)?"#, in: text).first,
           let hour = m.groups[1].flatMap({ Int($0) }) {
            let minute = m.groups[2] != nil ? 30 : (m.groups[3].flatMap { Int($0) } ?? 0)
            return valid(meridiem(hour, m.groups[0]), minute)
        }
        if let m = GroundingText.matches(#"(?<!\d)(\d{1,2}):(\d{2})\s*(a\.?m\.?|p\.?m\.?)?(?![\d])"#, in: text).first,
           let hour = m.groups[0].flatMap({ Int($0) }), let minute = m.groups[1].flatMap({ Int($0) }) {
            return valid(meridiem(hour, m.groups[2]), minute)
        }
        if let m = GroundingText.matches(#"(?<![\d:])(\d{1,2})\s*(a\.?m\.?|p\.?m\.?)(?![a-z])"#, in: text).first,
           let hour = m.groups[0].flatMap({ Int($0) }) {
            return valid(meridiem(hour, m.groups[1]), 0)
        }
        if let m = GroundingText.matches(#"(?<![\d:])(\d{1,2})\s*o'?clock"#, in: text).first,
           let hour = m.groups[0].flatMap({ Int($0) }) {
            return valid(hour, 0)
        }
        if let m = GroundingText.matches(#"(?<![a-z])(?:at|for|to|by)\s+(\d{1,2})(?![\d:]|\s*(?:min|minute|hour|%))"#, in: text).first,
           let hour = m.groups[0].flatMap({ Int($0) }) {
            return valid(hour, 0)
        }
        return nil
    }

    /// A line named directly ("Tohoku", "東北新幹線") or through a train name ("Nozomi" → Tōkaidō).
    static func line(in text: String) -> ShinkansenLine? {
        let compact = text.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "-", with: "")
        // Commuter lines first, by full name only ("yamanote line", "山手線"), so "京浜東北線"
        // isn't read as the Tōhoku Shinkansen and a station name like "Ginza" alone isn't a line.
        // The JR Tōkaidō Line is skipped: "Tokaido line" means the Shinkansen here.
        for line in ShinkansenLine.allCases where !line.isShinkansen && line != .tokaidoLine {
            let english = TicketTextParser.normalize(line.fullName).lowercased()
                .replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "-", with: "")
            if compact.contains(english) || text.contains(line.japaneseName) { return line }
        }
        // Longest names first so 西九州 wins over 九州.
        let lines = ShinkansenLine.allCases.filter(\.isShinkansen)
            .sorted { $0.japaneseName.count > $1.japaneseName.count }
        for line in lines {
            let english = TicketTextParser.normalize(line.englishName).lowercased()
                .replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "-", with: "")
            if compact.contains(english) || text.contains(line.japaneseName) {
                // "九州" inside "西九州" belongs to Nishi-Kyūshū (checked first, so reaching here
                // with kyushu means the longer name was absent).
                return line
            }
        }
        for service in TicketTextParser.services {
            if text.contains(service.english.lowercased()) || text.contains(service.japanese),
               let first = service.lines.first {
                return first
            }
        }
        return nil
    }
}

// MARK: - Feasibility

struct FeasibilityVerdict: Sendable, Equatable {
    enum Kind: String, Sendable, Equatable { case comfortable, tight, unlikely, unknown }
    var kind: Kind
    /// Minutes between the projected arrival and the event start (negative = late).
    var marginMinutes: Int?
    var facts: FactSheet
}

enum CommuteFeasibility {
    /// Margins under this are tight.
    static let tightMarginMinutes = 10

    /// Can the user reach an event starting at `eventStart`? Projected arrival = scheduled
    /// departure + assumed delay (`WakePlanner.assumedDelayMinutes`) + `minutesFromDepartureToEvent`.
    /// `unknown` on stale/no data; `unlikely` when suspended or late; `tight` when the margin
    /// is under 10 min or a delay of 15+ min is at least 30% likely.
    static func evaluate(plan: TrainPlan, decision: WakeDecision, status: LineStatus?, prediction: DelayPrediction?,
                         eventStart: Date, minutesFromDepartureToEvent: Int, now: Date, calendar: Calendar,
                         locale: Locale = Locale(identifier: "en_US")) -> FeasibilityVerdict {
        let japanese = locale.identifier.hasPrefix("ja")
        var facts = BriefingFactsBuilder.build(plan: plan, decision: decision, status: status, prediction: prediction,
                                               firstEvent: nil, weather: nil, now: now, calendar: calendar, locale: locale)
        let eventParts = calendar.dateComponents([.hour, .minute], from: eventStart)
        facts[.firstEventTime] = .clock(hour: eventParts.hour ?? 0, minute: eventParts.minute ?? 0)
        facts.locale = japanese ? "ja" : "en"

        switch decision.reason {
        case .noData, .stale:
            return FeasibilityVerdict(kind: .unknown, marginMinutes: nil, facts: facts)
        case .suspended:
            return FeasibilityVerdict(kind: .unlikely, marginMinutes: nil, facts: facts)
        case .onTime, .delayed, .belowThreshold, .capped:
            break
        }

        let departure = WakePlanner.expectedDeparture(plan: plan, decision: decision, calendar: calendar)
        let arrival = departure.addingTimeInterval(TimeInterval(max(0, minutesFromDepartureToEvent) * 60))
        let margin = Int((eventStart.timeIntervalSince(arrival) / 60).rounded(.down))
        facts[.marginMinutes] = .minutes(abs(margin))

        let likelyDelay = prediction.map { $0.thresholdMinutes >= 15 && $0.probability >= 0.3 } ?? false
        let kind: FeasibilityVerdict.Kind
        if margin < 0 {
            kind = .unlikely
        } else if margin < tightMarginMinutes || likelyDelay {
            kind = .tight
        } else {
            kind = .comfortable
        }
        return FeasibilityVerdict(kind: kind, marginMinutes: margin, facts: facts)
    }
}

// MARK: - Proposed actions

enum AskActionError: Error, Equatable, Sendable {
    case planNotFound, planDisabled, outOfRange, notScheduledThatDay, invalidTime, laterThanSafeWake, tooSoon
}

/// A change to an alarm that the user must confirm. `date` is any instant on the wake day.
enum ProposedAction: Codable, Sendable, Equatable {
    case skip(planID: UUID, date: Date)
    case setOneOffWake(planID: UUID, date: Date, hour: Int, minute: Int)
    case restoreNormal(planID: UUID, date: Date)

    static let maxDaysAhead = 7
    static let minimumLeadMinutes = 5

    var planID: UUID {
        switch self {
        case .skip(let id, _), .setOneOffWake(let id, _, _, _), .restoreNormal(let id, _): id
        }
    }

    var date: Date {
        switch self {
        case .skip(_, let date), .setOneOffWake(_, let date, _, _), .restoreNormal(_, let date): date
        }
    }

    /// Checks the plan exists and is on, the day is within 7 days and the plan rings that day,
    /// and a set wake is no later than the latest safe wake for that day (departure − prep,
    /// assuming no delay) and at least 5 min from now.
    func validate(plans: [TrainPlan], now: Date, calendar: Calendar) -> Result<ProposedAction, AskActionError> {
        guard let plan = plans.first(where: { $0.id == planID }) else { return .failure(.planNotFound) }
        guard plan.isEnabled else { return .failure(.planDisabled) }
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        guard let offset = calendar.dateComponents([.day], from: today, to: day).day,
              (0...Self.maxDaysAhead).contains(offset) else { return .failure(.outOfRange) }
        if !plan.weekdays.isEmpty, !plan.weekdays.contains(calendar.component(.weekday, from: day)) {
            return .failure(.notScheduledThatDay)
        }
        let normalWake = WakePlanner.wakeDate(for: plan, onDayOf: day, calendar: calendar)

        switch self {
        case .skip:
            guard normalWake > now else { return .failure(.outOfRange) }
        case .restoreNormal:
            break
        case .setOneOffWake(_, _, let hour, let minute):
            guard (0...23).contains(hour), (0...59).contains(minute) else { return .failure(.invalidTime) }
            guard let wake = Self.wakeDate(hour: hour, minute: minute, plan: plan, day: day, calendar: calendar) else {
                return .failure(.invalidTime)
            }
            if wake > Self.latestSafeWake(plan: plan, day: day, calendar: calendar) { return .failure(.laterThanSafeWake) }
            if wake < now.addingTimeInterval(TimeInterval(Self.minimumLeadMinutes * 60)) { return .failure(.tooSoon) }
        }
        return .success(self)
    }

    /// Departure − prep on `day`, assuming the train is on time.
    static func latestSafeWake(plan: TrainPlan, day: Date, calendar: Calendar) -> Date {
        let normalWake = WakePlanner.wakeDate(for: plan, onDayOf: day, calendar: calendar)
        let departure = WakePlanner.departureDate(for: plan, wakeDate: normalWake, calendar: calendar)
        return departure.addingTimeInterval(TimeInterval(-max(0, plan.prepMinutes) * 60))
    }

    /// The requested clock time on the wake day.
    static func wakeDate(hour: Int, minute: Int, plan: TrainPlan, day: Date, calendar: Calendar) -> Date? {
        var parts = calendar.dateComponents([.year, .month, .day], from: day)
        parts.hour = hour
        parts.minute = minute
        parts.second = 0
        return calendar.date(from: parts)
    }
}

// MARK: - Overrides (how a confirmed proposal is applied)

/// A per-day change to one plan, created only from a confirmed `ProposedAction`.
struct PlanOverride: Codable, Sendable, Equatable {
    enum Kind: Codable, Sendable, Equatable {
        case skip
        case wake(hour: Int, minute: Int)
    }
    var planID: UUID
    /// Start of the wake day.
    var day: Date
    var kind: Kind
    /// For skips made from the widget, Siri or Home: the normal wake time that was skipped.
    /// If the plan's wake time is edited afterwards the skip no longer matches and the alarm
    /// rings (fail safe). Nil for day-level skips (Ask) and older saved data.
    var occurrence: Date? = nil
}

/// All overrides. Value type: keep the previous value to undo.
struct PlanOverrides: Codable, Sendable, Equatable {
    var items: [PlanOverride] = []

    /// Applies a validated action. Returns the state before, for undo.
    @discardableResult
    mutating func apply(_ action: ProposedAction, calendar: Calendar) -> PlanOverrides {
        let before = self
        let day = calendar.startOfDay(for: action.date)
        items.removeAll { $0.planID == action.planID && $0.day == day }
        switch action {
        case .skip:
            items.append(PlanOverride(planID: action.planID, day: day, kind: .skip))
        case .setOneOffWake(_, _, let hour, let minute):
            items.append(PlanOverride(planID: action.planID, day: day, kind: .wake(hour: hour, minute: minute)))
        case .restoreNormal:
            break
        }
        return before
    }

    func override(for planID: UUID, onDayOf date: Date, calendar: Calendar) -> PlanOverride.Kind? {
        let day = calendar.startOfDay(for: date)
        return items.last { $0.planID == planID && $0.day == day }?.kind
    }

    func isSkipped(_ planID: UUID, onDayOf date: Date, calendar: Calendar) -> Bool {
        override(for: planID, onDayOf: date, calendar: calendar) == .skip
    }

    /// `WakePlanner.nextOccurrence`, skipping days the user chose to skip.
    func nextOccurrence(of plan: TrainPlan, after: Date, calendar: Calendar) -> Date? {
        var cursor = after
        for _ in 0..<16 {
            guard let next = WakePlanner.nextOccurrence(of: plan, after: cursor, calendar: calendar) else { return nil }
            if !isSkipped(plan, occurrence: next, calendar: calendar) { return next }
            cursor = next
        }
        return nil
    }

    /// The user's one-off wake time for the occurrence whose normal wake is `normalWake`.
    func wakeTime(for plan: TrainPlan, normalWake: Date, calendar: Calendar) -> Date? {
        guard case .wake(let hour, let minute)? = override(for: plan.id, onDayOf: normalWake, calendar: calendar) else {
            return nil
        }
        return ProposedAction.wakeDate(hour: hour, minute: minute, plan: plan,
                                       day: calendar.startOfDay(for: normalWake), calendar: calendar)
    }

    /// Drops overrides for days before `date`'s day.
    mutating func prune(before date: Date, calendar: Calendar) {
        let today = calendar.startOfDay(for: date)
        items.removeAll { $0.day < today }
    }
}

/// Per-plan data Ask needs (AI.md 5.1). Stored by the app, keyed by plan id.
struct PlanExtras: Codable, Sendable, Equatable {
    /// Train ride + walk from the departure station to the event.
    var travelToEventMinutes: Int?
}

// MARK: - Answers

enum AskAnswerTemplate {
    /// Deterministic answer for an intent. Every value goes through `SlotRenderer`.
    static func render(intent: AskIntent, verdict: FeasibilityVerdict?, decision: WakeDecision?, status: LineStatus?,
                       plan: TrainPlan?, prediction: DelayPrediction? = nil, locale: Locale, calendar: Calendar) -> String {
        let ja = locale.identifier.hasPrefix("ja")
        func fill(_ template: String, _ facts: FactSheet) -> String {
            switch SlotRenderer.render(template, facts: facts, locale: locale) {
            case .success(let text): return text
            case .failure: return help(ja: ja)
            }
        }
        func baseFacts() -> FactSheet {
            guard let plan else { return FactSheet(locale: ja ? "ja" : "en") }
            if let decision {
                return BriefingFactsBuilder.build(plan: plan, decision: decision, status: status, prediction: prediction,
                                                  firstEvent: nil, weather: nil, now: decision.wakeAt, calendar: calendar,
                                                  locale: locale)
            }
            var facts = FactSheet(locale: ja ? "ja" : "en")
            facts[.line] = .line(plan.line)
            facts[.trainName] = .text(BriefingFactsBuilder.trainName(for: plan.line, japanese: ja))
            return facts
        }

        switch intent {
        case .canIMakeIt(let eventTime):
            guard let verdict else {
                if plan == nil { return noPlan(ja: ja) }
                return eventTime == nil
                    ? (ja ? "予定の開始時刻を教えてください。" : "Tell me what time your event starts and I'll check.")
                    : (ja ? "移動時間がわからないため判断できません。" : "I need your travel time from boarding to the event first.")
            }
            let facts = verdict.facts
            switch verdict.kind {
            case .comfortable:
                return fill(ja ? "間に合いそうです。{trainName}なら{firstEventTime}の予定まで約{marginMinutes}の余裕があります。"
                               : "Yes. Your {trainName} should get you there with about {marginMinutes} to spare before {firstEventTime}.", facts)
            case .tight:
                return fill(ja ? "ぎりぎりです。{trainName}だと余裕は約{marginMinutes}です。早めの列車も検討してください。"
                               : "It's tight: about {marginMinutes} to spare with your {trainName}. Consider an earlier train.", facts)
            case .unlikely:
                if verdict.marginMinutes == nil {
                    return fill(ja ? "{line}は運転を見合わせています。別の経路を確認してください。"
                                   : "The {line} is suspended, so I can't count on your train. Check other routes.", facts)
                }
                return fill(ja ? "難しそうです。{trainName}だと約{marginMinutes}遅れて着きます。早めの列車を検討してください。"
                               : "Probably not: your {trainName} gets you there about {marginMinutes} late. Consider an earlier train.", facts)
            case .unknown:
                return fill(ja ? "最新の遅延情報がないため判断できません。定刻なら{departureTime}発です。"
                               : "I don't have fresh delay information, so I can't tell. On time, your train leaves at {departureTime}.", facts)
            }

        case .skipNext:
            guard plan != nil else { return noPlan(ja: ja) }
            return ja ? "次のアラームをスキップしますか？確認するまで何も変わりません。"
                      : "Skip your next alarm? Nothing changes until you confirm."

        case .setWake(_, let hour, let minute):
            guard plan != nil else { return noPlan(ja: ja) }
            var facts = baseFacts()
            facts[.wakeTime] = .clock(hour: hour, minute: minute)
            return fill(ja ? "{wakeTime}に今回だけアラームを設定しますか？確認するまで何も変わりません。"
                           : "Set a one-time alarm at {wakeTime}? Nothing changes until you confirm.", facts)

        case .whyAlarmMoved:
            guard let plan, let decision else {
                return ja ? "まだアラームの判断がありません。" : "There's no alarm decision yet, so nothing has moved."
            }
            return explain(decision: decision, plan: plan, facts: baseFacts(), ja: ja, fill: fill)

        case .lineStatus(let asked):
            let line = asked ?? plan?.line
            guard let line else { return noPlan(ja: ja) }
            var facts = FactSheet(locale: ja ? "ja" : "en")
            facts[.line] = .line(line)
            guard let status, status.line == line else {
                return fill(ja ? "{line}の最新の運行情報がありません。" : "I don't have a recent status for the {line}.", facts)
            }
            facts[.statusKind] = .text(status.kind.rawValue)
            switch status.kind {
            case .normal:
                return fill(ja ? "{line}は平常どおり運行しています。" : "The {line} is running normally.", facts)
            case .delayed:
                if let minutes = status.delayMinutes {
                    facts[.delay] = .minutes(minutes)
                    return fill(ja ? "{line}は約{delay}遅れています。" : "The {line} is running about {delay} late.", facts)
                }
                return fill(ja ? "{line}に遅れが出ています。" : "The {line} is running late.", facts)
            case .suspended:
                return fill(ja ? "{line}は運転を見合わせています。" : "The {line} is suspended.", facts)
            case .notice:
                return fill(ja ? "{line}にお知らせが出ています。" : "There's a service notice for the {line}.", facts)
            case .unknown:
                return fill(ja ? "{line}の状況は不明です。" : "The {line}'s status is unknown right now.", facts)
            }

        case .delayChance(let asked):
            let line = asked ?? plan?.line
            guard let line else { return noPlan(ja: ja) }
            var facts = FactSheet(locale: ja ? "ja" : "en")
            facts[.line] = .line(line)
            if let prediction, line == plan?.line || asked == nil {
                facts[.delayProbability] = .percent(Int((min(1, max(0, prediction.probability)) * 100).rounded()))
                facts[.delayThreshold] = .minutes(prediction.thresholdMinutes)
                return fill(ja ? "{line}で{delayThreshold}以上遅れる可能性は約{delayProbability}です。予測なので、アラームは確定した遅れでしか動きません。"
                               : "There's about a {delayProbability} chance of a {delayThreshold}+ delay on the {line}. It's a forecast: your alarm only moves on a confirmed delay.", facts)
            }
            return fill(ja ? "{line}の遅延予測は今ありません。" : "I don't have a delay forecast for the {line} right now.", facts)

        case .openQuestion, .unsupported:
            return help(ja: ja)
        }
    }

    static func help(ja: Bool) -> String {
        ja ? "うまく答えられません。「間に合う？」「なぜアラームが変わった？」「新幹線は遅れてる？」と聞いてみてください。"
           : "I can't answer that reliably. Try: \"Can I make my meeting?\", \"Why did my alarm move?\" or \"Is my train late?\""
    }

    static func noPlan(ja: Bool) -> String {
        ja ? "まだ列車が登録されていません。まず列車を追加してください。" : "You haven't added a train yet. Add one first."
    }

    /// One sentence for a decision, en (Core's `WakePlanner.explain`) or ja.
    private static func explain(decision: WakeDecision, plan: TrainPlan, facts: FactSheet, ja: Bool,
                                fill: (String, FactSheet) -> String) -> String {
        guard ja else { return fill(englishExplanation(decision), facts) }
        switch decision.reason {
        case .onTime: return fill("{trainName}は定刻どおりなので、アラームは{wakeTime}です。", facts)
        case .delayed: return fill("{trainName}が{delay}遅れているため、{extraSleep}長く眠れるよう{wakeTime}に鳴ります。", facts)
        case .capped:
            return decision.extraSleepMinutes > 0
                ? fill("{trainName}が遅れていますが、間に合うように延長は{extraSleep}まで、アラームは{wakeTime}です。", facts)
                : fill("{trainName}が遅れていますが、余裕がないためアラームは{wakeTime}のままです。", facts)
        case .suspended: return fill("{line}が運転見合わせのため、判断できるようにいつもの{wakeTime}に鳴ります。", facts)
        case .noData: return fill("信頼できる遅延情報がないため、いつもの{wakeTime}に鳴ります。", facts)
        case .stale: return fill("遅延情報が古いため、いつもの{wakeTime}に鳴ります。", facts)
        case .belowThreshold: return fill("{trainName}の遅れは少しだけなので、いつもの{wakeTime}に鳴ります。", facts)
        }
    }

    /// Slot form of `WakePlanner.explain` (same wording), so the answer is rendered from facts
    /// in the user's calendar rather than a fixed one.
    private static func englishExplanation(_ decision: WakeDecision) -> String {
        switch decision.reason {
        case .onTime: "Your {trainName} is on time, so the alarm rings at {wakeTime}."
        case .delayed: "Your {trainName} is {delay} late, so you sleep {extraSleep} more until {wakeTime}."
        case .capped:
            decision.extraSleepMinutes > 0
                ? "Your {trainName} is running late; extra sleep is limited to {extraSleep} so you still make it, alarm at {wakeTime}."
                : "Your {trainName} is running late, but there is no room for extra sleep, so the alarm rings at {wakeTime}."
        case .suspended: "The {line} is suspended, so the alarm rings at the normal time ({wakeTime}) for you to decide."
        case .noData: "No reliable delay information, so the alarm rings at the normal time ({wakeTime})."
        case .stale: "Delay information is out of date, so the alarm rings at the normal time ({wakeTime})."
        case .belowThreshold: "Your {trainName} is only slightly late, so the alarm rings at the normal time ({wakeTime})."
        }
    }
}
