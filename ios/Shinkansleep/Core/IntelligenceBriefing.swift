//
//  IntelligenceBriefing.swift
//  Shinkansleep — Core
//
//  Morning briefing, pure half (docs/AI.md section 4): a deterministic fact sheet, the
//  prompt that refers to facts only by slot name (values are never in the prompt, so the
//  model cannot copy or mangle them), the validator for model drafts, and the bilingual
//  template that is the fallback for every failure.
//

import Foundation

enum BriefingStyle: String, Codable, Sendable, CaseIterable {
    case calm, cheerful, brief
}

// MARK: - Facts

enum BriefingFactsBuilder {
    /// Maximum characters of a calendar title passed on (user data, on device only).
    static let maxTitleCharacters = 40

    static func build(plan: TrainPlan, decision: WakeDecision, status: LineStatus?, prediction: DelayPrediction?,
                      firstEvent: (title: String, start: Date)?, weather: (tempC: Int, precipitation: Bool)?,
                      now: Date, calendar: Calendar, locale: Locale) -> FactSheet {
        let japanese = locale.identifier.hasPrefix("ja")
        var sheet = FactSheet(locale: japanese ? "ja" : "en")
        func clock(_ date: Date) -> FactValue {
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            return .clock(hour: parts.hour ?? 0, minute: parts.minute ?? 0)
        }

        sheet[.reason] = .text(WakeOutcome.Reason(decision.reason).rawValue)
        sheet[.wakeTime] = clock(decision.wakeAt)
        sheet[.normalWakeTime] = clock(WakePlanner.normalWake(for: decision))
        if decision.extraSleepMinutes > 0 { sheet[.extraSleep] = .minutes(decision.extraSleepMinutes) }
        if case .delayed(let minutes) = decision.reason {
            sheet[.delay] = .minutes(minutes)
        } else if let status, status.line == plan.line, status.kind == .delayed, let minutes = status.delayMinutes,
                  decision.reason != .stale {
            sheet[.delay] = .minutes(minutes)
        }
        sheet[.departureTime] = clock(WakePlanner.scheduledDeparture(plan: plan, decision: decision, calendar: calendar))
        sheet[.line] = .line(plan.line)
        sheet[.trainName] = .text(trainName(for: plan.line, japanese: japanese))
        let kind: LineStatusKind = decision.reason == .suspended ? .suspended
            : (status?.line == plan.line ? status?.kind ?? .unknown : .unknown)
        sheet[.statusKind] = .text(kind.rawValue)
        if let prediction, prediction.probability >= 0.3, prediction.thresholdMinutes > 0 {
            sheet[.delayProbability] = .percent(Int((min(1, prediction.probability) * 100).rounded()))
            sheet[.delayThreshold] = .minutes(prediction.thresholdMinutes)
        }
        if let firstEvent, firstEvent.start > now {
            sheet[.firstEventTime] = clock(firstEvent.start)
            let title = firstEvent.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty { sheet[.firstEventTitle] = .text(String(title.prefix(maxTitleCharacters))) }
        }
        if let weather {
            sheet[.tempC] = .int(weather.tempC)
            sheet[.precipitation] = .text(weather.precipitation ? "wet" : "dry")
        }
        return sheet
    }

    /// The plan's representative service name in the briefing language ("Hayabusa" / "はやぶさ").
    static func trainName(for line: ShinkansenLine, japanese: Bool) -> String {
        guard japanese else { return line.trainName }
        if !line.isShinkansen { return "\(line.japaneseName)の電車" }
        return TicketTextParser.services.first { $0.english == line.trainName }?.japanese ?? line.trainName
    }
}

// MARK: - Policy

enum BriefingPolicy {
    static let maxCharactersEnglish = 220
    static let maxCharactersJapanese = 120

    static func maxCharacters(for facts: FactSheet) -> Int {
        facts.isJapanese ? maxCharactersJapanese : maxCharactersEnglish
    }

    /// Safety messages (no data, stale data, suspension) are always the exact template.
    static func modelAllowed(for facts: FactSheet) -> Bool {
        let reason = facts.text(.reason).flatMap(WakeOutcome.Reason.init(rawValue:))
        switch reason {
        case .noData?, .stale?, .suspended?, nil: return false
        case .onTime?, .delayed?, .belowThreshold?, .capped?: return true
        }
    }
}

// MARK: - Prompt

/// The prompt shown to the on-device model. It names slots and qualitative flags only.
enum BriefingPrompt {
    static let version = "briefing-v1"

    static func instructions(style: BriefingStyle, japanese: Bool) -> String {
        if japanese {
            let tone = switch style {
            case .calm: "落ち着いた"
            case .cheerful: "明るい"
            case .brief: "簡潔な"
            }
            return """
            新幹線で通勤する人のための朝の音声ブリーフィングを書きます。与えられた情報だけを使ってください。\
            値は必ず{wakeTime}のようなスロットで書き、数字や数を表す言葉は絶対に書かないでください。\
            アラームがこれから変わるとは言わないでください。口調は\(tone)感じで、文は最大三つまでです。
            """
        }
        return """
        You write a wake-up briefing for a Shinkansen commuter. Use only the facts given. \
        Refer to every value with its slot, like {wakeTime}. Never write digits or number words. \
        Never say the alarm will change. Tone: \(style.rawValue). At most three short sentences.
        """
    }

    static let slotDescriptions: [FactID: (en: String, ja: String)] = [
        .wakeTime: ("when the alarm rang", "アラームが鳴った時刻"),
        .normalWakeTime: ("the usual alarm time", "いつものアラーム時刻"),
        .extraSleep: ("how much longer they slept", "長く眠れた時間"),
        .delay: ("how late the train is", "列車の遅れ"),
        .departureTime: ("scheduled departure time", "出発予定時刻"),
        .line: ("the train line name", "路線名"),
        .trainName: ("the train's name", "列車名"),
        .firstEventTime: ("start of their first event", "最初の予定の開始時刻"),
        .firstEventTitle: ("name of their first event", "最初の予定の名前"),
        .tempC: ("outside temperature in Celsius", "外の気温"),
        .delayProbability: ("chance of a later delay", "あとで遅れる可能性"),
        .delayThreshold: ("size of that possible delay", "その遅れの大きさ"),
    ]

    /// Slot list and flags, without any value.
    static func prompt(facts: FactSheet) -> String {
        let japanese = facts.isJapanese
        var lines: [String] = [japanese ? "使えるスロット:" : "Available slots:"]
        for id in FactID.allCases {
            guard facts[id] != nil, let description = slotDescriptions[id] else { continue }
            lines.append("{\(id.rawValue)}: \(japanese ? description.ja : description.en)")
        }
        let reason = facts.text(.reason) ?? "onTime"
        let flags = [
            "reason=\(reason)",
            "isDelayed=\(facts[.delay] != nil)",
            "extraSleepGiven=\(facts[.extraSleep] != nil)",
            "weatherWet=\(facts.text(.precipitation) == "wet")",
            "hasEvent=\(facts[.firstEventTime] != nil)",
        ]
        lines.append((japanese ? "状況: " : "Situation: ") + flags.joined(separator: ", "))
        lines.append(japanese ? "ブリーフィングを書いてください。" : "Write the briefing.")
        return lines.joined(separator: "\n")
    }
}

// MARK: - Validator

enum BriefingValidator {
    /// The briefing reports what happened; it never announces a future alarm change.
    static let futureChangeWords = ["will move", "will change", "will ring", "we'll move", "動かします", "変更します", "変わります"]

    /// Raw-number check on the model's slot templates, slot filling, language check,
    /// grounding check, future-change check and length check, in that order.
    static func validate(sentenceTemplates: [String], facts: FactSheet, maxCharacters: Int) -> Result<String, GroundingFailure> {
        let sentences = sentenceTemplates
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !sentences.isEmpty else {
            return .failure(.unsupported(GroundingReport(ok: false, unsupportedNumbers: [], unsupportedEntities: [],
                                                         forbiddenClaims: ["empty"])))
        }
        for sentence in sentences {
            if let raw = NumberConsistencyChecker.rawNumber(in: sentence) {
                return .failure(.rawNumberInModelText(raw))
            }
        }
        let locale = Locale(identifier: facts.isJapanese ? "ja_JP" : "en_US")
        var rendered: [String] = []
        for sentence in sentences {
            switch SlotRenderer.render(sentence, facts: facts, locale: locale) {
            case .success(let text): rendered.append(text)
            case .failure(let failure): return .failure(failure)
            }
        }
        let text = rendered.joined(separator: facts.isJapanese ? "" : " ")

        var withoutTitle = text
        if let title = facts.text(.firstEventTitle), !title.isEmpty {
            withoutTitle = withoutTitle.replacingOccurrences(of: title, with: " ")
        }
        let hasJapanese = GroundingText.containsJapanese(withoutTitle)
        if facts.isJapanese != hasJapanese { return .failure(.wrongLanguage) }

        var report = NumberConsistencyChecker.check(text, against: facts)
        let lower = withoutTitle.lowercased()
        let futureClaims = futureChangeWords.filter { lower.contains($0) }
        if !futureClaims.isEmpty {
            report.forbiddenClaims += futureClaims
            report.ok = false
        }
        guard report.ok else { return .failure(.unsupported(report)) }
        guard text.count <= maxCharacters else { return .failure(.tooLong(text.count)) }
        return .success(text)
    }
}

// MARK: - Template (fallback)

enum BriefingTemplate {
    /// The deterministic briefing: same slots, same renderer, so it is grounded by construction.
    static func render(_ facts: FactSheet, style: BriefingStyle) -> String {
        let templates = sentenceTemplates(facts, style: style)
        let locale = Locale(identifier: facts.isJapanese ? "ja_JP" : "en_US")
        let rendered = templates.compactMap { template -> String? in
            if case .success(let text) = SlotRenderer.render(template, facts: facts, locale: locale) { return text }
            return nil
        }
        return rendered.joined(separator: facts.isJapanese ? "" : " ")
    }

    /// The slot templates the fallback speaks (exposed for tests).
    static func sentenceTemplates(_ facts: FactSheet, style: BriefingStyle) -> [String] {
        let reason = facts.text(.reason).flatMap(WakeOutcome.Reason.init(rawValue:)) ?? .noData
        let ja = facts.isJapanese
        let hasDelay = facts[.delay] != nil
        let hasExtra = facts[.extraSleep] != nil
        var out: [String] = []

        // 1. What happened.
        switch reason {
        case .delayed where hasExtra && hasDelay:
            out.append(pick(style, ja: ja,
                            calm: ("Good morning. Your {trainName} is running {delay} late, so you slept {extraSleep} longer.",
                                   "おはようございます。{trainName}が{delay}遅れているため、{extraSleep}長く眠れました。"),
                            cheerful: ("Good morning! Your {trainName} is {delay} late, so you got {extraSleep} of bonus sleep.",
                                       "おはようございます！{trainName}が{delay}遅れているので、{extraSleep}おまけで眠れました。"),
                            brief: ("{trainName} {delay} late. You slept {extraSleep} extra.",
                                    "{trainName}は{delay}遅れ。{extraSleep}多く眠れました。")))
        case .delayed, .capped:
            if hasExtra {
                out.append(pick(style, ja: ja,
                                calm: ("Good morning. Your {trainName} is running late. You slept {extraSleep} longer, as much as still gets you there.",
                                       "おはようございます。{trainName}が遅れています。間に合う範囲で{extraSleep}長く眠れました。"),
                                cheerful: ("Good morning! Your {trainName} is running late, so you got {extraSleep} of bonus sleep, as much as fits.",
                                           "おはようございます！{trainName}が遅れているので、間に合う範囲で{extraSleep}おまけで眠れました。"),
                                brief: ("{trainName} running late. You slept {extraSleep} extra.",
                                        "{trainName}は遅れています。{extraSleep}多く眠れました。")))
            } else {
                out.append(pick(style, ja: ja,
                                calm: ("Good morning. Your {trainName} is running late, but there was no room for extra sleep.",
                                       "おはようございます。{trainName}が遅れていますが、余裕がないためいつもの時刻に起こしました。"),
                                cheerful: ("Good morning! Your {trainName} is running late, but there was no room for extra sleep today.",
                                           "おはようございます！{trainName}が遅れていますが、今日は余裕がないためいつもの時刻です。"),
                                brief: ("{trainName} running late. No room for extra sleep.",
                                        "{trainName}は遅れ。いつもの時刻です。")))
            }
        case .onTime:
            out.append(pick(style, ja: ja,
                            calm: ("Good morning. Your {trainName} is on time.",
                                   "おはようございます。{trainName}は定刻どおりです。"),
                            cheerful: ("Good morning! Your {trainName} is on time, a smooth start.",
                                       "おはようございます！{trainName}は定刻どおり、順調な朝です。"),
                            brief: ("{trainName} on time.", "{trainName}は定刻どおり。")))
        case .belowThreshold:
            out.append(pick(style, ja: ja,
                            calm: ("Good morning. Your {trainName} is only slightly late, so your alarm stayed at {wakeTime}.",
                                   "おはようございます。{trainName}は少し遅れていますが、アラームはいつもの{wakeTime}のままです。"),
                            cheerful: ("Good morning! Your {trainName} is only slightly late, so you're up at the usual {wakeTime}.",
                                       "おはようございます！{trainName}は少し遅れていますが、いつもの{wakeTime}に起きられました。"),
                            brief: ("{trainName} slightly late. Alarm at {wakeTime}.",
                                    "{trainName}は少し遅れ。アラームは{wakeTime}。")))
        case .suspended:
            out.append(ja
                       ? "{line}は運転を見合わせています。別の経路を考えられるよう、いつもの{wakeTime}に起こしました。"
                       : "The {line} is suspended. Your alarm rang at your normal time, {wakeTime}, so you can plan another route.")
        case .noData:
            out.append(ja
                       ? "遅延情報を確認できなかったため、いつもの{wakeTime}に起こしました。"
                       : "There was no reliable delay information, so your alarm rang at your normal time, {wakeTime}.")
        case .stale:
            out.append(ja
                       ? "遅延情報が古かったため、いつもの{wakeTime}に起こしました。"
                       : "The delay information was out of date, so your alarm rang at your normal time, {wakeTime}.")
        }

        // 2. Departure (not when suspended: there may be no train).
        if reason != .suspended, style != .brief || reason == .onTime {
            out.append(ja ? "出発は{departureTime}の予定です。" : "It is scheduled to leave at {departureTime}.")
        }

        // 3. First event.
        if facts[.firstEventTime] != nil {
            if facts[.firstEventTitle] != nil, style != .brief {
                out.append(ja ? "最初の予定「{firstEventTitle}」は{firstEventTime}からです。"
                              : "Your first event, {firstEventTitle}, starts at {firstEventTime}.")
            } else {
                out.append(ja ? "最初の予定は{firstEventTime}から。" : "First event at {firstEventTime}.")
            }
        }

        // 4. Weather.
        if facts[.tempC] != nil, style != .brief {
            if facts.text(.precipitation) == "wet" {
                out.append(ja ? "外は{tempC}度で雨模様です。傘をお忘れなく。" : "It's {tempC}°C and wet outside, so take an umbrella.")
            } else {
                out.append(ja ? "外の気温は{tempC}度です。" : "It's {tempC}°C outside.")
            }
        }

        // 5. Possible later delay (on-time mornings only; informational).
        if reason == .onTime, facts[.delayProbability] != nil, facts[.delayThreshold] != nil, style != .brief {
            out.append(ja ? "あとで{delayThreshold}以上遅れる可能性は{delayProbability}です。"
                          : "There is a {delayProbability} chance of a delay of {delayThreshold} or more later on.")
        }
        return out
    }

    private static func pick(_ style: BriefingStyle, ja: Bool,
                             calm: (String, String), cheerful: (String, String), brief: (String, String)) -> String {
        let pair = switch style {
        case .calm: calm
        case .cheerful: cheerful
        case .brief: brief
        }
        return ja ? pair.1 : pair.0
    }
}
