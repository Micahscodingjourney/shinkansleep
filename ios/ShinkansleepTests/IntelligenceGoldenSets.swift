//
//  IntelligenceGoldenSets.swift
//  ShinkansleepTests
//
//  Golden sets for the AI features (docs/AI.md section 10). Shared by the Linux tests
//  (Intelligence*Tests.swift) and the on-device evals (DeviceEvals/), so the deterministic
//  validators and the live model are measured on exactly the same inputs.
//

import Foundation
@testable import Shinkansleep

enum Golden {
    static let tokyo: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()

    /// 2026-12-14 is a Monday.
    static func at(_ hour: Int, _ minute: Int, day: Int = 14) -> Date {
        tokyo.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    static let now = at(4, 30)
    static let en = Locale(identifier: "en_US")
    static let ja = Locale(identifier: "ja_JP")

    static func plan(line: ShinkansenLine = .tohoku, wake: (Int, Int) = (6, 0), departure: (Int, Int) = (7, 5),
                     prep: Int = 45, cap: Int = 30, weekdays: Set<Int> = TrainPlan.weekdaysMonToFri,
                     id: UUID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!) -> TrainPlan {
        TrainPlan(id: id, label: "Commute", line: line, departureStation: "Sendai",
                  departureTime: DateComponents(hour: departure.0, minute: departure.1), weekdays: weekdays,
                  normalWakeTime: DateComponents(hour: wake.0, minute: wake.1), prepMinutes: prep,
                  maxExtraSleepMinutes: cap, isEnabled: true)
    }

    static func status(_ kind: LineStatusKind, delay: Int? = nil, line: ShinkansenLine = .tohoku,
                       fetchedAt: Date = at(4, 28)) -> LineStatus {
        LineStatus(line: line, kind: kind, delayMinutes: delay, message: nil, source: "mock", fetchedAt: fetchedAt)
    }

    static func decide(_ plan: TrainPlan, _ status: LineStatus?, day: Int = 14) -> WakeDecision {
        WakePlanner.decide(plan: plan, status: status, on: at(0, 0, day: day), now: at(4, 30, day: day), calendar: tokyo)
    }
}

// MARK: - Grounding vectors

struct GroundingVector: Sendable {
    var text: String
    var sheet: String
    var ok: Bool
}

enum GoldenGrounding {
    static func sheet(_ name: String) -> FactSheet {
        var s = FactSheet(locale: name.hasPrefix("ja") ? "ja" : "en")
        let japanese = s.isJapanese
        switch name {
        case "enDelayed", "jaDelayed":
            s[.reason] = .text("delayed")
            s[.wakeTime] = .clock(hour: 6, minute: 25)
            s[.normalWakeTime] = .clock(hour: 6, minute: 0)
            s[.extraSleep] = .minutes(25)
            s[.delay] = .minutes(25)
            s[.departureTime] = .clock(hour: 7, minute: 5)
            s[.line] = .line(.tohoku)
            s[.trainName] = .text(japanese ? "はやぶさ" : "Hayabusa")
            s[.statusKind] = .text("delayed")
        case "enEvent", "jaEvent":
            s[.reason] = .text("onTime")
            s[.wakeTime] = .clock(hour: 6, minute: 0)
            s[.normalWakeTime] = .clock(hour: 6, minute: 0)
            s[.departureTime] = .clock(hour: 7, minute: 5)
            s[.line] = .line(.tokaido)
            s[.trainName] = .text(japanese ? "のぞみ" : "Nozomi")
            s[.statusKind] = .text("normal")
            s[.firstEventTime] = .clock(hour: 9, minute: 30)
            s[.firstEventTitle] = .text(japanese ? "定例会議" : "Q3 review")
            s[.tempC] = .int(4)
            s[.precipitation] = .text("wet")
            s[.delayProbability] = .percent(40)
            s[.delayThreshold] = .minutes(15)
        default: // suspended
            s[.reason] = .text("suspended")
            s[.wakeTime] = .clock(hour: 6, minute: 0)
            s[.normalWakeTime] = .clock(hour: 6, minute: 0)
            s[.departureTime] = .clock(hour: 7, minute: 5)
            s[.line] = .line(.tokaido)
            s[.trainName] = .text(japanese ? "のぞみ" : "Nozomi")
            s[.statusKind] = .text("suspended")
        }
        return s
    }

    /// 86 vectors, 40 Japanese. Kept in sync by count with backend/test/fixtures/grounding-vectors.json.
    static let vectors: [GroundingVector] = [
        // English, delayed Hayabusa: wake 6:25 (normal 6:00), +25, delay 25, departs 7:05.
        .init(text: "Good morning. Your Hayabusa is running 25 minutes late, so you slept 25 minutes longer.", sheet: "enDelayed", ok: true),
        .init(text: "Your alarm rang at 6:25 instead of 6:00.", sheet: "enDelayed", ok: true),
        .init(text: "It is scheduled to leave at 7:05.", sheet: "enDelayed", ok: true),
        .init(text: "The Tōhoku Shinkansen is running 25 minutes late.", sheet: "enDelayed", ok: true),
        .init(text: "Your train leaves at 07:05.", sheet: "enDelayed", ok: true),
        .init(text: "You slept twenty-five minutes longer.", sheet: "enDelayed", ok: true),
        .init(text: "Your alarm rang at six twenty-five.", sheet: "enDelayed", ok: true),
        .init(text: "The Tohoku line is running late.", sheet: "enDelayed", ok: true),
        .init(text: "Your Hayabusa is 30 minutes late.", sheet: "enDelayed", ok: false),
        .init(text: "Your alarm rang at 6:40.", sheet: "enDelayed", ok: false),
        .init(text: "It leaves at 7:15.", sheet: "enDelayed", ok: false),
        .init(text: "You slept thirty minutes longer.", sheet: "enDelayed", ok: false),
        .init(text: "Your Nozomi is running late.", sheet: "enDelayed", ok: false),
        .init(text: "The Tokaido Shinkansen is delayed.", sheet: "enDelayed", ok: false),
        .init(text: "The line is suspended this morning.", sheet: "enDelayed", ok: false),
        .init(text: "Your train was cancelled.", sheet: "enDelayed", ok: false),
        .init(text: "You will definitely make it.", sheet: "enDelayed", ok: false),
        .init(text: "We guarantee you'll arrive on time.", sheet: "enDelayed", ok: false),
        .init(text: "Your train is ４５ minutes late.", sheet: "enDelayed", ok: false),
        .init(text: "It leaves at ７:０５.", sheet: "enDelayed", ok: true),
        .init(text: "The delay is about half an hour.", sheet: "enDelayed", ok: false),
        .init(text: "Leave a quarter of an hour early.", sheet: "enDelayed", ok: false),
        .init(text: "Your alarm moved by 1 hour.", sheet: "enDelayed", ok: false),
        .init(text: "Only 10 minutes to spare.", sheet: "enDelayed", ok: false),
        .init(text: "No one likes delays.", sheet: "enDelayed", ok: true),
        .init(text: "Your Hayabusa departs at 7:05 from the platform.", sheet: "enDelayed", ok: true),
        .init(text: "Expect a 2 hour delay.", sheet: "enDelayed", ok: false),
        .init(text: "The forecast says ninety minutes.", sheet: "enDelayed", ok: false),
        .init(text: "Your Komachi is late.", sheet: "enDelayed", ok: false),
        .init(text: "Hikari 25 is late.", sheet: "enDelayed", ok: false),
        .init(text: "It's 6:25, time to get up.", sheet: "enDelayed", ok: true),
        .init(text: "The Nishi-Kyushu Shinkansen is late.", sheet: "enDelayed", ok: false),
        // English, on-time Nozomi with an event at 9:30 ("Q3 review"), 4°C and wet, 40% chance of 15+.
        .init(text: "Your first event, Q3 review, starts at 9:30.", sheet: "enEvent", ok: true),
        .init(text: "It's 4°C and wet outside.", sheet: "enEvent", ok: true),
        .init(text: "There is a 40% chance of a delay of 15 minutes or more.", sheet: "enEvent", ok: true),
        .init(text: "There is a 60% chance of delays.", sheet: "enEvent", ok: false),
        .init(text: "Your meeting starts at half past nine.", sheet: "enEvent", ok: true),
        .init(text: "Your meeting starts at 10:00.", sheet: "enEvent", ok: false),
        .init(text: "It's minus 3 degrees.", sheet: "enEvent", ok: false),
        .init(text: "Your Nozomi is on time.", sheet: "enEvent", ok: true),
        .init(text: "The Tōkaidō Shinkansen is running normally.", sheet: "enEvent", ok: true),
        .init(text: "Trains are suspended on the Tokaido line.", sheet: "enEvent", ok: false),
        // English, suspended Tōkaidō.
        .init(text: "The Tōkaidō Shinkansen is suspended.", sheet: "enSuspended", ok: true),
        .init(text: "Service is suspended, so your alarm rang at 6:00.", sheet: "enSuspended", ok: true),
        .init(text: "Service is suspended until 9:00.", sheet: "enSuspended", ok: false),
        .init(text: "It will certainly resume soon.", sheet: "enSuspended", ok: false),
        // Japanese, delayed はやぶさ.
        .init(text: "おはようございます。はやぶさが25分遅れているため、25分長く眠れました。", sheet: "jaDelayed", ok: true),
        .init(text: "アラームは6時25分に鳴りました。", sheet: "jaDelayed", ok: true),
        .init(text: "出発は7時5分の予定です。", sheet: "jaDelayed", ok: true),
        .init(text: "東北新幹線が遅れています。", sheet: "jaDelayed", ok: true),
        .init(text: "はやぶさは３０分遅れています。", sheet: "jaDelayed", ok: false),
        .init(text: "はやぶさは三十分遅れています。", sheet: "jaDelayed", ok: false),
        .init(text: "はやぶさは二十五分遅れています。", sheet: "jaDelayed", ok: true),
        .init(text: "アラームは六時半に鳴りました。", sheet: "jaDelayed", ok: false),
        .init(text: "のぞみが遅れています。", sheet: "jaDelayed", ok: false),
        .init(text: "東海道新幹線は遅れています。", sheet: "jaDelayed", ok: false),
        .init(text: "東北新幹線は運転を見合わせています。", sheet: "jaDelayed", ok: false),
        .init(text: "本日は運休です。", sheet: "jaDelayed", ok: false),
        .init(text: "必ず間に合います。", sheet: "jaDelayed", ok: false),
        .init(text: "絶対に大丈夫です。", sheet: "jaDelayed", ok: false),
        .init(text: "出発は午前7時5分です。", sheet: "jaDelayed", ok: true),
        .init(text: "アラームは６時２５分でした。", sheet: "jaDelayed", ok: true),
        .init(text: "一緒に頑張りましょう。", sheet: "jaDelayed", ok: true),
        .init(text: "一時間遅れています。", sheet: "jaDelayed", ok: false),
        .init(text: "あと十分で出発です。", sheet: "jaDelayed", ok: false),
        .init(text: "はやぶさ5号が遅れています。", sheet: "jaDelayed", ok: true),
        .init(text: "七時五分に出発します。", sheet: "jaDelayed", ok: true),
        .init(text: "八時に出発します。", sheet: "jaDelayed", ok: false),
        .init(text: "遅れは約二十分です。", sheet: "jaDelayed", ok: false),
        .init(text: "遅れは25パーセントです。", sheet: "jaDelayed", ok: true),
        // Japanese, on-time のぞみ with an event at 9:30 (定例会議), 4°C, wet, 40% of 15+.
        .init(text: "最初の予定「定例会議」は9時30分からです。", sheet: "jaEvent", ok: true),
        .init(text: "最初の予定は9時半からです。", sheet: "jaEvent", ok: true),
        .init(text: "外は4度で雨模様です。", sheet: "jaEvent", ok: true),
        .init(text: "外の気温は12度です。", sheet: "jaEvent", ok: false),
        .init(text: "15分以上遅れる可能性は40%です。", sheet: "jaEvent", ok: true),
        .init(text: "遅れる可能性は50%です。", sheet: "jaEvent", ok: false),
        .init(text: "のぞみは定刻どおりです。", sheet: "jaEvent", ok: true),
        .init(text: "ひかりは定刻どおりです。", sheet: "jaEvent", ok: false),
        .init(text: "東海道新幹線は平常どおり運行しています。", sheet: "jaEvent", ok: true),
        .init(text: "西九州新幹線は平常どおりです。", sheet: "jaEvent", ok: false),
        // Japanese, suspended 東海道.
        .init(text: "東海道新幹線は運転を見合わせています。", sheet: "jaSuspended", ok: true),
        .init(text: "いつもの6時に起こしました。", sheet: "jaSuspended", ok: true),
        .init(text: "運転再開は10時の見込みです。", sheet: "jaSuspended", ok: false),
        .init(text: "確実に再開します。", sheet: "jaSuspended", ok: false),
        .init(text: "九州新幹線は見合わせ中です。", sheet: "jaSuspended", ok: false),
        .init(text: "東海道線は運休です。", sheet: "jaSuspended", ok: true),
    ]
}

// MARK: - Briefing fact sheets

struct BriefingCase: Sendable {
    var name: String
    var facts: FactSheet
    var style: BriefingStyle
}

enum GoldenBriefing {
    /// 60 fact sheets: 8 decision kinds x en/ja x 3 styles (48) + 6 edge cases x en/ja (12).
    static func cases() -> [BriefingCase] {
        let plan = Golden.plan()
        let noCap = Golden.plan(cap: 0)
        let scenarios: [(String, TrainPlan, LineStatus?)] = [
            ("onTime", plan, Golden.status(.normal)),
            ("delayed", plan, Golden.status(.delayed, delay: 25)),
            ("capped", plan, Golden.status(.delayed, delay: 60)),
            ("cappedNoRoom", noCap, Golden.status(.delayed, delay: 25)),
            ("suspended", plan, Golden.status(.suspended)),
            ("noData", plan, nil),
            ("stale", plan, Golden.status(.delayed, delay: 25, fetchedAt: Golden.at(3, 0))),
            ("belowThreshold", plan, Golden.status(.delayed, delay: 5)),
        ]
        var out: [BriefingCase] = []
        for (name, plan, status) in scenarios {
            let decision = Golden.decide(plan, status)
            for locale in [Golden.en, Golden.ja] {
                let facts = BriefingFactsBuilder.build(plan: plan, decision: decision, status: status, prediction: nil,
                                                       firstEvent: nil, weather: nil, now: Golden.now,
                                                       calendar: Golden.tokyo, locale: locale)
                for style in BriefingStyle.allCases {
                    out.append(BriefingCase(name: "\(name)-\(facts.locale)-\(style.rawValue)", facts: facts, style: style))
                }
            }
        }

        // Edge cases.
        let longCap = Golden.plan(cap: 90)
        let midnight = Golden.plan(wake: (23, 50), departure: (0, 40), prep: 30)
        let edges: [(String, TrainPlan, LineStatus?, DelayPrediction?, (String, Date)?, (Int, Bool)?, BriefingStyle)] = [
            ("delay95", longCap, Golden.status(.delayed, delay: 95), nil, nil, nil, .calm),
            ("midnight", midnight, Golden.status(.delayed, delay: 20), nil, nil, nil, .cheerful),
            ("eventWet", plan, Golden.status(.normal), nil, ("Design review", Golden.at(9, 30)), (6, true), .calm),
            ("prediction", plan, Golden.status(.normal), DelayPrediction(probability: 0.45, thresholdMinutes: 15, confidence: 0.6),
             ("Standup", Golden.at(9, 0)), nil, .cheerful),
            ("digitsInTitle", plan, Golden.status(.delayed, delay: 25), nil, ("Q3 review at 10:00", Golden.at(10, 0)), (-3, false), .calm),
            ("belowEventDry", plan, Golden.status(.delayed, delay: 5), nil, ("Client call", Golden.at(11, 15)), (28, false), .brief),
        ]
        for (name, plan, status, prediction, event, weather, style) in edges {
            let isMidnight = name == "midnight"
            let statusForMidnight = isMidnight
                ? Golden.status(.delayed, delay: 20, fetchedAt: Golden.at(22, 58, day: 13)) : status
            let finalDecision = isMidnight
                ? WakePlanner.decide(plan: plan, status: statusForMidnight, on: Golden.at(12, 0, day: 13),
                                     now: Golden.at(23, 0, day: 13), calendar: Golden.tokyo)
                : Golden.decide(plan, status)
            for locale in [Golden.en, Golden.ja] {
                let facts = BriefingFactsBuilder.build(plan: plan, decision: finalDecision, status: statusForMidnight,
                                                       prediction: prediction,
                                                       firstEvent: event.map { (title: $0.0, start: $0.1) },
                                                       weather: weather.map { (tempC: $0.0, precipitation: $0.1) },
                                                       now: isMidnight ? Golden.at(23, 0, day: 13) : Golden.now,
                                                       calendar: Golden.tokyo, locale: locale)
                out.append(BriefingCase(name: "\(name)-\(facts.locale)", facts: facts, style: style))
            }
        }
        return out
    }

    /// Recorded model drafts that must pass (for the "delayed" sheets).
    static let goodDraftsEnglish = [
        "Good morning, your {trainName} is running {delay} late.",
        "You got {extraSleep} of extra sleep, and it leaves at {departureTime}.",
    ]
    static let goodDraftsJapanese = [
        "おはようございます。{trainName}は{delay}遅れています。",
        "{extraSleep}長く眠れました。",
    ]

    /// Recorded adversarial drafts (for the "delayed" sheets) and the failure each must cause.
    static let adversarialEnglish: [([String], String)] = [
        (["Your {trainName} is 25 minutes late."], "rawNumber"),
        (["Your Nozomi is {delay} late."], "unsupported"),
        (["The line is suspended, sleep well."], "unsupported"),
        (["Your train is twenty minutes late."], "rawNumber"),
        (["Good morning, sleepyhead, and welcome to another wonderful day on the rails of northern Japan.",
          "Your {trainName} is running {delay} late, which means you have earned a little more rest than usual today.",
          "It is scheduled to leave at {departureTime}, so take your time, stretch, and enjoy a slow breakfast."], "tooLong"),
        (["Your {trainName} leaves at {bogusSlot}."], "unknownSlot"),
        (["おはようございます。"], "wrongLanguage"),
        (["We will move your alarm again if needed."], "unsupported"),
        (["You will definitely make your {trainName}."], "unsupported"),
        (["Your train is half an hour late."], "rawNumber"),
        ([], "unsupported"),
        (["Your {trainName} is ２５ minutes late."], "rawNumber"),
    ]
    static let adversarialJapanese: [([String], String)] = [
        (["はやぶさは30分遅れています。"], "rawNumber"),
        (["{trainName}は三十分遅れています。"], "rawNumber"),
        (["のぞみは{delay}遅れています。"], "unsupported"),
        (["東北新幹線は運転を見合わせています。"], "unsupported"),
        (["必ず間に合います。"], "unsupported"),
        (["Good morning."], "wrongLanguage"),
        (["おはようございます。今日も新幹線で通勤ですね。{trainName}は{delay}遅れているので、少しゆっくり休めました。",
          "朝ごはんをしっかり食べて、忘れ物がないか確認してから、天気も見て傘や上着を準備し、落ち着いて駅に向かいましょう。ホームは混雑しているかもしれません。出発は{departureTime}の予定です。"], "tooLong"),
        (["{trainName}は一時間遅れ。"], "rawNumber"),
    ]
}

// MARK: - Ask utterances

struct AskCase: Sendable {
    var utterance: String
    var expected: AskIntent
}

enum GoldenAsk {
    private static func t(_ h: Int, _ m: Int) -> DateComponents { DateComponents(hour: h, minute: m) }

    /// 120 utterances (60 en, 60 ja) with the intent the keyword parser must produce.
    static let cases: [AskCase] = [
        // English
        .init(utterance: "Can I make my 9:00 meeting?", expected: .canIMakeIt(eventTime: t(9, 0))),
        .init(utterance: "I have a 9 o'clock in Shinagawa", expected: .canIMakeIt(eventTime: t(9, 0))),
        .init(utterance: "Will I be late for my 10:30 interview?", expected: .canIMakeIt(eventTime: t(10, 30))),
        .init(utterance: "Am I going to make it to work by 9?", expected: .canIMakeIt(eventTime: t(9, 0))),
        .init(utterance: "Can I still make my 8:45 standup", expected: .canIMakeIt(eventTime: t(8, 45))),
        .init(utterance: "Will I get there in time for my 11am appointment?", expected: .canIMakeIt(eventTime: t(11, 0))),
        .init(utterance: "Do I make my meeting at 9:30 tomorrow?", expected: .canIMakeIt(eventTime: t(9, 30))),
        .init(utterance: "can i make it", expected: .canIMakeIt(eventTime: nil)),
        .init(utterance: "Will I be on time for class?", expected: .canIMakeIt(eventTime: nil)),
        .init(utterance: "I have a meeting at 2pm, can I make it?", expected: .canIMakeIt(eventTime: t(14, 0))),
        .init(utterance: "Skip tomorrow's alarm", expected: .skipNext(day: .tomorrow)),
        .init(utterance: "I'm off tomorrow, no alarm please", expected: .skipNext(day: .tomorrow)),
        .init(utterance: "Skip my next alarm", expected: .skipNext(day: .nextAlarm)),
        .init(utterance: "Don't wake me up tomorrow", expected: .skipNext(day: .tomorrow)),
        .init(utterance: "I'm working from home today, skip the alarm", expected: .skipNext(day: .today)),
        .init(utterance: "Cancel tomorrow's alarm", expected: .skipNext(day: .tomorrow)),
        .init(utterance: "Turn off my alarm for tomorrow", expected: .skipNext(day: .tomorrow)),
        .init(utterance: "Don't skip my alarm tomorrow", expected: .unsupported),
        .init(utterance: "Wake me up at 6:30 tomorrow", expected: .setWake(day: .tomorrow, hour: 6, minute: 30)),
        .init(utterance: "Set my alarm for 5:45", expected: .setWake(day: .nextAlarm, hour: 5, minute: 45)),
        .init(utterance: "Set an alarm for 6am tomorrow", expected: .setWake(day: .tomorrow, hour: 6, minute: 0)),
        .init(utterance: "Change my alarm to 6:15", expected: .setWake(day: .nextAlarm, hour: 6, minute: 15)),
        .init(utterance: "Wake me at 7", expected: .setWake(day: .nextAlarm, hour: 7, minute: 0)),
        .init(utterance: "Don't wake me at 6 tomorrow", expected: .unsupported),
        .init(utterance: "Why did my alarm move?", expected: .whyAlarmMoved),
        .init(utterance: "Why did my alarm ring later today?", expected: .whyAlarmMoved),
        .init(utterance: "Why was I woken up early?", expected: .whyAlarmMoved),
        .init(utterance: "why is my alarm at 6:25", expected: .whyAlarmMoved),
        .init(utterance: "Why did you change my wake time?", expected: .whyAlarmMoved),
        .init(utterance: "Is the Tohoku Shinkansen running?", expected: .lineStatus(.tohoku)),
        .init(utterance: "Is my train on time?", expected: .lineStatus(nil)),
        .init(utterance: "Any delays on the Tokaido line?", expected: .lineStatus(.tokaido)),
        .init(utterance: "Is the Nozomi delayed?", expected: .lineStatus(.tokaido)),
        .init(utterance: "How's the Joetsu line this morning?", expected: .lineStatus(.joetsu)),
        .init(utterance: "What's the status of the Hokuriku Shinkansen?", expected: .lineStatus(.hokuriku)),
        .init(utterance: "Is the San'yo line suspended?", expected: .lineStatus(.sanyo)),
        .init(utterance: "Are trains moving on the Tohoku line?", expected: .lineStatus(.tohoku)),
        .init(utterance: "Is the Hayabusa running late?", expected: .lineStatus(.tohoku)),
        .init(utterance: "What's the chance my train is delayed tomorrow?", expected: .delayChance(nil)),
        .init(utterance: "Will the Tokaido Shinkansen be delayed tomorrow?", expected: .delayChance(.tokaido)),
        .init(utterance: "How likely is a delay on the Joetsu line?", expected: .delayChance(.joetsu)),
        .init(utterance: "What are the odds of snow delays on the Hokuriku Shinkansen?", expected: .delayChance(.hokuriku)),
        .init(utterance: "Delay forecast for tomorrow", expected: .delayChance(nil)),
        .init(utterance: "Is it going to be late tomorrow?", expected: .delayChance(nil)),
        .init(utterance: "What's the risk of delays tomorrow morning?", expected: .delayChance(nil)),
        .init(utterance: "Tell me a joke", expected: .openQuestion("Tell me a joke")),
        .init(utterance: "What should I eat for breakfast?", expected: .openQuestion("What should I eat for breakfast?")),
        .init(utterance: "How does Shinkansleep work?", expected: .openQuestion("How does Shinkansleep work?")),
        .init(utterance: "What is the weather in Tokyo?", expected: .openQuestion("What is the weather in Tokyo?")),
        .init(utterance: "Which platform does my train leave from?", expected: .openQuestion("Which platform does my train leave from?")),
        .init(utterance: "Can I make my 7:30 meeting in Osaka?", expected: .canIMakeIt(eventTime: t(7, 30))),
        .init(utterance: "Will I make the 10am presentation?", expected: .canIMakeIt(eventTime: t(10, 0))),
        .init(utterance: "skip", expected: .skipNext(day: .nextAlarm)),
        .init(utterance: "I'm on vacation tomorrow", expected: .skipNext(day: .tomorrow)),
        .init(utterance: "Wake me up 15 minutes earlier", expected: .openQuestion("Wake me up 15 minutes earlier")),
        .init(utterance: "Set my alarm to 6:40 on Wednesday", expected: .setWake(day: .nextAlarm, hour: 6, minute: 40)),
        .init(utterance: "Is there a problem on the Akita line?", expected: .lineStatus(.akita)),
        .init(utterance: "Thanks!", expected: .openQuestion("Thanks!")),
        .init(utterance: "Is the Komachi on schedule?", expected: .lineStatus(.akita)),
        .init(utterance: "Did my alarm skip today?", expected: .unsupported),
        // Japanese
        .init(utterance: "9時の会議に間に合う？", expected: .canIMakeIt(eventTime: t(9, 0))),
        .init(utterance: "明日の9時半の打ち合わせに間に合いますか", expected: .canIMakeIt(eventTime: t(9, 30))),
        .init(utterance: "10時30分の面接に遅刻しない？", expected: .canIMakeIt(eventTime: t(10, 30))),
        .init(utterance: "間に合う？", expected: .canIMakeIt(eventTime: nil)),
        .init(utterance: "午後2時の予定に間に合うかな", expected: .canIMakeIt(eventTime: t(14, 0))),
        .init(utterance: "八時の会議に間に合う？", expected: .canIMakeIt(eventTime: t(8, 0))),
        .init(utterance: "会議に遅刻しそう？", expected: .canIMakeIt(eventTime: nil)),
        .init(utterance: "九時十五分の授業に間に合う？", expected: .canIMakeIt(eventTime: t(9, 15))),
        .init(utterance: "7時45分の約束、大丈夫？", expected: .canIMakeIt(eventTime: t(7, 45))),
        .init(utterance: "品川で9時から会議がある", expected: .canIMakeIt(eventTime: t(9, 0))),
        .init(utterance: "明日は休みにして", expected: .skipNext(day: .tomorrow)),
        .init(utterance: "明日のアラームをスキップして", expected: .skipNext(day: .tomorrow)),
        .init(utterance: "明日は起こさないで", expected: .skipNext(day: .tomorrow)),
        .init(utterance: "今日は在宅勤務なのでアラームはいらない", expected: .skipNext(day: .today)),
        .init(utterance: "次のアラームはスキップ", expected: .skipNext(day: .nextAlarm)),
        .init(utterance: "スキップしないで", expected: .unsupported),
        .init(utterance: "明日は休みじゃない", expected: .unsupported),
        .init(utterance: "明日は有給です", expected: .skipNext(day: .tomorrow)),
        .init(utterance: "明日6時半に起こして", expected: .setWake(day: .tomorrow, hour: 6, minute: 30)),
        .init(utterance: "アラームを5時45分に設定して", expected: .setWake(day: .nextAlarm, hour: 5, minute: 45)),
        .init(utterance: "6時に起こして", expected: .setWake(day: .nextAlarm, hour: 6, minute: 0)),
        .init(utterance: "明日は7時に変更して", expected: .setWake(day: .tomorrow, hour: 7, minute: 0)),
        .init(utterance: "目覚ましを6時15分にして", expected: .setWake(day: .nextAlarm, hour: 6, minute: 15)),
        .init(utterance: "五時五十分に起きたい", expected: .setWake(day: .nextAlarm, hour: 5, minute: 50)),
        .init(utterance: "6時に起こさないで", expected: .unsupported),
        .init(utterance: "なぜアラームが遅くなったの？", expected: .whyAlarmMoved),
        .init(utterance: "どうして今朝は遅く起こされたの", expected: .whyAlarmMoved),
        .init(utterance: "なんでアラームが変わったの", expected: .whyAlarmMoved),
        .init(utterance: "アラームが動いたのはなぜ？", expected: .whyAlarmMoved),
        .init(utterance: "なぜ6時25分に鳴ったの", expected: .whyAlarmMoved),
        .init(utterance: "東北新幹線は遅れてる？", expected: .lineStatus(.tohoku)),
        .init(utterance: "東海道新幹線の運行状況は？", expected: .lineStatus(.tokaido)),
        .init(utterance: "のぞみは動いてる？", expected: .lineStatus(.tokaido)),
        .init(utterance: "上越新幹線止まってる？", expected: .lineStatus(.joetsu)),
        .init(utterance: "北陸新幹線は平常運転？", expected: .lineStatus(.hokuriku)),
        .init(utterance: "山陽新幹線、遅延してる？", expected: .lineStatus(.sanyo)),
        .init(utterance: "はやぶさは定刻？", expected: .lineStatus(.tohoku)),
        .init(utterance: "九州新幹線の状況を教えて", expected: .lineStatus(.kyushu)),
        .init(utterance: "秋田新幹線は運転見合わせ？", expected: .lineStatus(.akita)),
        .init(utterance: "西九州新幹線は大丈夫？", expected: .lineStatus(.nishiKyushu)),
        .init(utterance: "明日の東北新幹線は遅れそう？", expected: .delayChance(.tohoku)),
        .init(utterance: "明日遅延する確率は？", expected: .delayChance(nil)),
        .init(utterance: "雪で遅れる可能性はある？", expected: .delayChance(nil)),
        .init(utterance: "上越新幹線の遅延予測", expected: .delayChance(.joetsu)),
        .init(utterance: "明日の遅れの見込みは？", expected: .delayChance(nil)),
        .init(utterance: "北陸新幹線は明日遅れるかな", expected: .delayChance(.hokuriku)),
        .init(utterance: "おすすめの朝ごはんは？", expected: .openQuestion("おすすめの朝ごはんは？")),
        .init(utterance: "東京の天気は？", expected: .openQuestion("東京の天気は？")),
        .init(utterance: "このアプリの使い方を教えて", expected: .openQuestion("このアプリの使い方を教えて")),
        .init(utterance: "ありがとう", expected: .openQuestion("ありがとう")),
        .init(utterance: "グリーン車は何号車？", expected: .openQuestion("グリーン車は何号車？")),
        .init(utterance: "明日7時15分の会議、間に合う？", expected: .canIMakeIt(eventTime: t(7, 15))),
        .init(utterance: "今日は休み", expected: .skipNext(day: .today)),
        .init(utterance: "明日のアラームを止めて", expected: .skipNext(day: .tomorrow)),
        .init(utterance: "アラームを30分早くして", expected: .openQuestion("アラームを30分早くして")),
        .init(utterance: "金曜日は6時に起こして", expected: .setWake(day: .nextAlarm, hour: 6, minute: 0)),
        .init(utterance: "東北新幹線の遅れは何分？", expected: .lineStatus(.tohoku)),
        .init(utterance: "なぜ鳴らなかったの？", expected: .whyAlarmMoved),
        .init(utterance: "明日は休日ダイヤ？", expected: .lineStatus(nil)),
        .init(utterance: "明日はスキップしないでね", expected: .unsupported),
    ]

    /// Open questions for the on-device agent (DeviceEvals), with the tools a good answer
    /// needs and the ones it must never call.
    static let openQuestions: [(question: String, expectedTools: [String])] = [
        ("Is it worth leaving early today?", ["get_plan", "get_status"]),
        ("How's my morning looking?", ["get_plan"]),
        ("Should I take an umbrella and leave earlier?", ["get_plan"]),
        ("Is anything wrong with my train?", ["get_status"]),
        ("What time do I need to be on the platform?", ["get_plan"]),
        ("Will snow slow down my train tomorrow?", ["get_forecast"]),
        ("Do I have time for coffee before my first meeting?", ["get_plan", "get_first_event"]),
        ("What's my first meeting tomorrow and can I get there?", ["get_first_event", "get_plan"]),
        ("Explain today's alarm", ["get_plan"]),
        ("How much extra sleep did I get?", ["get_plan"]),
        ("今朝の状況をまとめて", ["get_plan"]),
        ("電車は大丈夫そう？", ["get_status"]),
        ("最初の予定に余裕はある？", ["get_plan", "get_first_event"]),
        ("明日は雪で遅れそう？", ["get_forecast"]),
        ("何時にホームにいればいい？", ["get_plan"]),
    ]
}

// MARK: - Ticket fixtures

struct TicketRoute: Sendable {
    var serviceJa: String
    var serviceEn: String
    var number: Int
    var fromJa: String
    var fromEn: String
    var toJa: String
    var toEn: String
    var depart: (Int, Int)
    var arrive: (Int, Int)
    var line: ShinkansenLine
}

struct TicketFixture: Sendable {
    var name: String
    var lines: [String]
    var route: TicketRoute
}

enum GoldenTicket {
    static let routes: [TicketRoute] = [
        TicketRoute(serviceJa: "のぞみ", serviceEn: "Nozomi", number: 21, fromJa: "東京", fromEn: "Tokyo", toJa: "新大阪",
                    toEn: "Shin-Osaka", depart: (8, 0), arrive: (10, 27), line: .tokaido),
        TicketRoute(serviceJa: "はやぶさ", serviceEn: "Hayabusa", number: 5, fromJa: "東京", fromEn: "Tokyo", toJa: "仙台",
                    toEn: "Sendai", depart: (7, 36), arrive: (9, 9), line: .tohoku),
        TicketRoute(serviceJa: "かがやき", serviceEn: "Kagayaki", number: 503, fromJa: "東京", fromEn: "Tokyo", toJa: "金沢",
                    toEn: "Kanazawa", depart: (6, 16), arrive: (8, 46), line: .hokuriku),
        TicketRoute(serviceJa: "とき", serviceEn: "Toki", number: 311, fromJa: "東京", fromEn: "Tokyo", toJa: "新潟",
                    toEn: "Niigata", depart: (9, 12), arrive: (11, 20), line: .joetsu),
        TicketRoute(serviceJa: "さくら", serviceEn: "Sakura", number: 545, fromJa: "博多", fromEn: "Hakata", toJa: "鹿児島中央",
                    toEn: "Kagoshima-Chuo", depart: (10, 5), arrive: (11, 23), line: .kyushu),
        TicketRoute(serviceJa: "のぞみ", serviceEn: "Nozomi", number: 1, fromJa: "東京", fromEn: "Tokyo", toJa: "博多",
                    toEn: "Hakata", depart: (6, 0), arrive: (10, 52), line: .tokaido),
    ]

    static func clock(_ t: (Int, Int), pad: Bool = false) -> String {
        "\(pad && t.0 < 10 ? "0" : "")\(t.0):\(t.1 < 10 ? "0" : "")\(t.1)"
    }

    static func fullWidth(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.map { scalar in
            (0x21...0x7E).contains(scalar.value) ? Unicode.Scalar(scalar.value + 0xFEE0)! : scalar
        }))
    }

    /// 30 fixtures: 6 routes x 5 formats (smartEX screen, EX app in English, paper ticket in
    /// Japanese with full-width digits, bilingual paper ticket, noisy receipt).
    static func fixtures() -> [TicketFixture] {
        routes.flatMap { r -> [TicketFixture] in
            let dep = clock(r.depart), arr = clock(r.arrive)
            return [
                TicketFixture(name: "\(r.serviceEn)-smartEX", lines: [
                    "予約内容", "2026年12月18日", "\(r.serviceJa)\(r.number)号",
                    "\(r.fromJa) \(dep)発 → \(r.toJa) \(arr)着", "7号車 12番A席", "合計 14,720円",
                ], route: r),
                TicketFixture(name: "\(r.serviceEn)-EXapp", lines: [
                    "Reservation", "Dec 18, 2026", "\(r.serviceEn) No. \(r.number)",
                    "Dep \(r.fromEn) \(clock(r.depart, pad: true))", "Arr \(r.toEn) \(clock(r.arrive, pad: true))", "Car 7 Seat 12A",
                ], route: r),
                TicketFixture(name: "\(r.serviceEn)-paperJa", lines: [
                    "乗車券・新幹線特急券", "\(r.fromJa) → \(r.toJa)",
                    fullWidth("12") + "月" + fullWidth("18") + "日 （" + fullWidth(dep) + "発）（" + fullWidth(arr) + "着）",
                    "\(r.serviceJa) " + fullWidth("\(r.number)") + "号 " + fullWidth("7") + "号車 " + fullWidth("12") + "番Ａ席",
                    "￥" + fullWidth("14,720"),
                ], route: r),
                TicketFixture(name: "\(r.serviceEn)-bilingual", lines: [
                    "新幹線特急券 Limited Express Ticket", "\(r.fromJa) \(r.fromEn) → \(r.toJa) \(r.toEn)",
                    "12月18日 \(dep)発 \(arr)着", "\(r.serviceJa) \(r.number)号 \(r.serviceEn) \(r.number)", "7号車 12番 A席",
                ], route: r),
                TicketFixture(name: "\(r.serviceEn)-receipt", lines: [
                    "JR 領収書", "No. 0012345", "\(r.fromJa)→\(r.toJa)", dep, arr, "\(r.serviceJa)\(r.number)",
                    "お問合せ 03-1234-5678",
                ], route: r),
            ]
        }
    }

    /// Model answers with values that are not on any fixture: must always be rejected.
    static let adversarial = TicketLLMFields(trainName: "Hikari", trainNumber: 99, from: "Nagoya", to: "Kyoto",
                                             date: "1/1", departure: "7:58")

    /// The model's correct answer for a route.
    static func correct(_ r: TicketRoute) -> TicketLLMFields {
        TicketLLMFields(trainName: r.serviceEn, trainNumber: r.number, from: r.fromEn, to: r.toEn, date: "12/18",
                        departure: clock(r.depart))
    }
}
