//
//  DelayCertificates.swift
//  Shinkansleep — Core
//
//  Delay certificate kit (docs/WAVE1.md §7 G):
//  - `CertificateOperator`: every operator behind the 49 lines, with the official page where
//    it publishes its 遅延証明書 (delay certificate),
//  - `DelayCertificates.delayedToday`: the lines in the user's plans that were delayed or
//    suspended today,
//  - `LateNoteTemplate`: a deterministic bilingual "I'm late" message whose times are filled
//    from code (`SlotRenderer`), plus the checks an optional on-device rewording must pass
//    (`NumberConsistencyChecker` via `BriefingValidator`). Words may change, numbers never.
//
//  About the URLs (checked 2026-12-18 by following links from each operator's official
//  status page; see docs/WAVE2.md §8):
//  - Certificate pages: JR East, JR West, Tokyu, Keikyu, Sotetsu and Minatomirai. JR West's and
//    Keikyu's pages are on their own `delay.` subdomains, linked from their status pages.
//  - JR Central and JR Kyushu publish web certificates for conventional lines only (JR Kyushu's
//    page says the Shinkansen is excluded; JR Central's list has no Shinkansen line), and the
//    app follows only their Shinkansen, so they keep the Shinkansen status page
//    (`CertificatePageKind.statusPage`); riders get a certificate at the station.
//  - JR Hokkaido's status site links no web certificate: status page.
//  - Tokyo Metro, Toei, Yokohama Municipal Subway and Tokyo Monorail could not be checked from
//    the dev container: status pages until someone verifies a direct page.
//
//  Nothing here changes an alarm. Pure Foundation: compiled and tested on Linux.
//

import Foundation

// MARK: - Operators and pages

/// Whether a link opens the certificate itself or the status page that links to it.
enum CertificatePageKind: String, Sendable, Equatable {
    case certificate
    case statusPage
}

/// One official web page of an operator.
struct CertificatePage: Sendable, Equatable {
    var japaneseURL: URL
    /// The operator's English version, when it has one.
    var englishURL: URL?
    var kind: CertificatePageKind

    /// The English page in English (when there is one), the Japanese page otherwise.
    func url(japanese: Bool) -> URL {
        japanese ? japaneseURL : (englishURL ?? japaneseURL)
    }
}

/// The railway companies behind the lines the app follows.
enum CertificateOperator: String, CaseIterable, Sendable, Identifiable {
    case jrEast, jrCentral, jrWest, jrKyushu, jrHokkaido
    case tokyoMetro, toei, tokyu, keikyu, sotetsu, minatomirai, yokohamaMunicipal, tokyoMonorail

    var id: String { rawValue }

    var englishName: String {
        switch self {
        case .jrEast: "JR East"
        case .jrCentral: "JR Central"
        case .jrWest: "JR West"
        case .jrKyushu: "JR Kyushu"
        case .jrHokkaido: "JR Hokkaido"
        case .tokyoMetro: "Tokyo Metro"
        case .toei: "Toei Subway"
        case .tokyu: "Tokyu"
        case .keikyu: "Keikyu"
        case .sotetsu: "Sotetsu"
        case .minatomirai: "Yokohama Minatomirai Railway"
        case .yokohamaMunicipal: "Yokohama Municipal Subway"
        case .tokyoMonorail: "Tokyo Monorail"
        }
    }

    var japaneseName: String {
        switch self {
        case .jrEast: "JR東日本"
        case .jrCentral: "JR東海"
        case .jrWest: "JR西日本"
        case .jrKyushu: "JR九州"
        case .jrHokkaido: "JR北海道"
        case .tokyoMetro: "東京メトロ"
        case .toei: "都営地下鉄"
        case .tokyu: "東急電鉄"
        case .keikyu: "京急電鉄"
        case .sotetsu: "相鉄"
        case .minatomirai: "横浜高速鉄道"
        case .yokohamaMunicipal: "横浜市営地下鉄"
        case .tokyoMonorail: "東京モノレール"
        }
    }

    func name(japanese: Bool) -> String { japanese ? japaneseName : englishName }

    /// The operator's own domain; every page of the operator is on it (tested).
    var officialDomain: String {
        switch self {
        case .jrEast: "jreast.co.jp"
        case .jrCentral: "jr-central.co.jp"
        case .jrWest: "westjr.co.jp"
        case .jrKyushu: "jrkyushu.co.jp"
        case .jrHokkaido: "jrhokkaido.co.jp"
        case .tokyoMetro: "tokyometro.jp"
        case .toei: "kotsu.metro.tokyo.jp"
        case .tokyu: "tokyu.co.jp"
        case .keikyu: "keikyu.co.jp"
        case .sotetsu: "sotetsu.co.jp"
        case .minatomirai: "mm21railway.co.jp"
        case .yokohamaMunicipal: "city.yokohama.lg.jp"
        case .tokyoMonorail: "tokyo-monorail.co.jp"
        }
    }

    /// Where the operator publishes its delay certificates.
    var certificatePage: CertificatePage {
        switch self {
        case .jrEast:
            page("https://traininfo.jreast.co.jp/delay_certificate/",
                 en: "https://traininfo.jreast.co.jp/delay_certificate/e/", .certificate)
        case .jrCentral:
            page("https://traininfo.jr-central.co.jp/shinkansen/sp/ja/index.html",
                 en: "https://traininfo.jr-central.co.jp/shinkansen/sp/en/index.html", .statusPage)
        case .jrWest:
            page("https://delay.trafficinfo.westjr.co.jp/", .certificate)
        case .jrKyushu:
            page("https://www.jrkyushu.co.jp/trains/info/", .statusPage)
        case .jrHokkaido:
            page("https://www3.jrhokkaido.co.jp/webunkou/", .statusPage)
        case .tokyoMetro:
            page("https://www.tokyometro.jp/unkou/", .statusPage)
        case .toei:
            page("https://www.kotsu.metro.tokyo.jp/subway/", .statusPage)
        case .tokyu:
            page("https://www.tokyu.co.jp/railway/delay/", .certificate)
        case .keikyu:
            page("https://delay.keikyu.co.jp/delay/", .certificate)
        case .sotetsu:
            page("https://www.sotetsu.co.jp/train/status/certificate/", .certificate)
        case .minatomirai:
            page("https://www.mm21railway.co.jp/service/delay/", .certificate)
        case .yokohamaMunicipal:
            page("https://www.city.yokohama.lg.jp/kotsu/", .statusPage)
        case .tokyoMonorail:
            page("https://www.tokyo-monorail.co.jp/", .statusPage)
        }
    }

    private func page(_ ja: String, en: String? = nil, _ kind: CertificatePageKind) -> CertificatePage {
        // The literals above are constant and covered by tests, so this never falls back.
        let japaneseURL = URL(string: ja) ?? URL(fileURLWithPath: "/")
        return CertificatePage(japaneseURL: japaneseURL, englishURL: en.flatMap { URL(string: $0) }, kind: kind)
    }
}

// MARK: - Delayed lines

/// A line in the user's plans that was delayed or suspended today.
struct DelayedLine: Sendable, Equatable, Identifiable {
    var line: ShinkansenLine
    /// Largest delay seen today, in minutes; nil when the operator gave no number.
    var delayMinutes: Int?
    var suspended: Bool
    /// The first plan (in the user's order) that rides this line; its times go in the message.
    var plan: TrainPlan
    /// Who issues the certificate (two for the Hokuriku Shinkansen).
    var operators: [CertificateOperator]

    var id: ShinkansenLine { line }
}

enum DelayCertificates {
    /// The operators that run `line`, the one most riders deal with first.
    static func operators(for line: ShinkansenLine) -> [CertificateOperator] {
        switch line {
        case .tokaido: [.jrCentral]
        case .sanyo: [.jrWest]
        case .kyushu, .nishiKyushu: [.jrKyushu]
        case .hokkaido: [.jrHokkaido]
        // JR East runs Tokyo–Jōetsumyōkō, JR West the rest to Tsuruga.
        case .hokuriku: [.jrEast, .jrWest]
        case .tohoku, .yamagata, .akita, .joetsu: [.jrEast]
        case .yamanote, .keihinTohoku, .saikyo, .shonanShinjuku, .uenoTokyo, .tokaidoLine, .yokosuka,
             .chuoRapid, .chuoSobuLocal, .sobuRapid, .keiyo, .musashino, .nambu, .yokohamaLine,
             .jobanRapid, .jobanLocal, .utsunomiya, .takasaki:
            [.jrEast]
        case .tokyoMonorail: [.tokyoMonorail]
        case .metroGinza, .metroMarunouchi, .metroHibiya, .metroTozai, .metroChiyoda, .metroYurakucho,
             .metroHanzomon, .metroNamboku, .metroFukutoshin:
            [.tokyoMetro]
        case .toeiAsakusa, .toeiMita, .toeiShinjuku, .toeiOedo: [.toei]
        case .tokyuToyoko, .tokyuMeguro, .tokyuDenEnToshi: [.tokyu]
        case .keikyuMain: [.keikyu]
        case .minatomirai: [.minatomirai]
        case .sotetsuMain: [.sotetsu]
        case .yokohamaBlue: [.yokohamaMunicipal]
        }
    }

    /// Lines of today's plans that were delayed or suspended today, in plan order, one entry
    /// per line. Evidence: a status fetched today (delayed or suspended), or this morning's
    /// recorded wake outcome (delayed, capped or suspended), so a delay that has since cleared
    /// still gets its certificate link.
    static func delayedToday(plans: [TrainPlan], statuses: [LineStatus], outcomes: [WakeOutcome],
                             now: Date, calendar: Calendar) -> [DelayedLine] {
        let weekday = calendar.component(.weekday, from: now)
        let todaysOutcomes = outcomes.filter { calendar.isDate($0.normalWakeAt, inSameDayAs: now) }
        var result: [DelayedLine] = []
        var seen = Set<ShinkansenLine>()
        for plan in plans {
            let outcomeToday = todaysOutcomes.contains { $0.planId == plan.id }
            let ridesToday = plan.isEnabled && (plan.isOneOff || plan.weekdays.contains(weekday))
            guard ridesToday || outcomeToday, !seen.contains(plan.line) else { continue }

            var delay: Int?
            var suspended = false
            var disrupted = false
            func note(_ minutes: Int?) {
                guard let minutes, minutes > 0 else { return }
                delay = max(delay ?? 0, minutes)
            }
            for status in statuses where status.line == plan.line && calendar.isDate(status.fetchedAt, inSameDayAs: now) {
                switch status.kind {
                case .delayed:
                    disrupted = true
                    note(status.delayMinutes)
                case .suspended:
                    disrupted = true
                    suspended = true
                    note(status.delayMinutes)
                case .normal, .notice, .unknown:
                    break
                }
            }
            for outcome in todaysOutcomes where outcome.line == plan.line {
                switch outcome.reason {
                case .delayed, .capped:
                    disrupted = true
                    note(outcome.delayMinutes)
                case .suspended:
                    disrupted = true
                    suspended = true
                case .onTime, .noData, .stale, .belowThreshold:
                    break
                }
            }
            guard disrupted else { continue }
            seen.insert(plan.line)
            result.append(DelayedLine(line: plan.line, delayMinutes: delay, suspended: suspended,
                                      plan: plan, operators: operators(for: plan.line)))
        }
        return result
    }
}

// MARK: - "I'm late" message

/// A message the user can send: the facts, the slot templates and the rendered text.
struct LateNote: Sendable, Equatable {
    var facts: FactSheet
    /// The deterministic sentences with `{slots}`.
    var sentenceTemplates: [String]
    /// The deterministic message (slots filled by `SlotRenderer`).
    var text: String
}

enum LateNoteTemplate {
    static let promptVersion = "late-note-v1"

    /// Facts for one delayed line. Times come from the plan; the expected departure is the
    /// scheduled departure plus the delay (wrapping past midnight).
    static func facts(for delayed: DelayedLine, japanese: Bool) -> FactSheet {
        var facts = FactSheet(locale: japanese ? "ja" : "en")
        facts[.line] = .line(delayed.line)
        facts[.statusKind] = .text(delayed.suspended ? LineStatusKind.suspended.rawValue : LineStatusKind.delayed.rawValue)
        let hour = delayed.plan.departureTime.hour ?? 0
        let minute = delayed.plan.departureTime.minute ?? 0
        facts[.departureTime] = .clock(hour: hour, minute: minute)
        if !delayed.suspended, let delay = delayed.delayMinutes, delay > 0 {
            facts[.delay] = .minutes(delay)
            let total = ((hour * 60 + minute + delay) % 1440 + 1440) % 1440
            facts[.expectedDeparture] = .clock(hour: total / 60, minute: total % 60)
        }
        return facts
    }

    /// The deterministic sentences. Every value is a slot.
    static func sentenceTemplates(for facts: FactSheet) -> [String] {
        let suspended = facts.text(.statusKind) == LineStatusKind.suspended.rawValue
        let hasDelay = facts[.delay] != nil && facts[.expectedDeparture] != nil
        if facts.isJapanese {
            if suspended {
                return ["申し訳ありません、今朝は遅れます。",
                        "{line}が運転を見合わせているため、到着時刻はまだわかりません。",
                        "わかり次第ご連絡します。"]
            }
            if hasDelay {
                return ["申し訳ありません、今朝は遅れます。",
                        "{line}が約{delay}遅れていて、{departureTime}発の列車は{expectedDeparture}頃の発車になりそうです。",
                        "できるだけ早く向かいます。"]
            }
            return ["申し訳ありません、今朝は遅れます。",
                    "{line}に遅れが出ていて、{departureTime}発の列車が遅れています。",
                    "できるだけ早く向かいます。"]
        }
        if suspended {
            return ["Sorry, I'm running late this morning.",
                    "The {line} is suspended right now, so I can't say yet when I'll arrive.",
                    "I'll keep you posted."]
        }
        if hasDelay {
            return ["Sorry, I'm running late this morning.",
                    "The {line} is delayed by about {delay}: my train was due at {departureTime} and now looks like {expectedDeparture}.",
                    "I'll be there as soon as I can."]
        }
        return ["Sorry, I'm running late this morning.",
                "The {line} is running late, so my {departureTime} train is delayed.",
                "I'll be there as soon as I can."]
    }

    static func make(for delayed: DelayedLine, japanese: Bool) -> LateNote {
        let facts = facts(for: delayed, japanese: japanese)
        let templates = sentenceTemplates(for: facts)
        return LateNote(facts: facts, sentenceTemplates: templates, text: render(templates, facts: facts))
    }

    /// Fills the slots. Templates here only use slots that `facts(for:)` sets, so every
    /// sentence renders; a sentence that somehow doesn't is left out rather than shown raw.
    static func render(_ templates: [String], facts: FactSheet) -> String {
        let locale = Locale(identifier: facts.isJapanese ? "ja_JP" : "en_US")
        let sentences = templates.compactMap { template -> String? in
            if case .success(let text) = SlotRenderer.render(template, facts: facts, locale: locale) { return text }
            return nil
        }
        return sentences.joined(separator: facts.isJapanese ? "" : " ")
    }

    // MARK: Optional rewording

    /// Instructions for the on-device model: reword only, keep every slot, no numbers.
    static func polishInstructions(japanese: Bool) -> String {
        if japanese {
            return """
            電車の遅れで遅刻することを職場や学校に伝える短いメッセージを、丁寧で自然な言い回しに整えます。\
            内容は変えず、{line}のようなスロットはそのまま全部使ってください。\
            数字や数を表す言葉は絶対に書かないでください。到着を約束しないでください。文は最大三つまでです。
            """
        }
        return """
        You reword a short message telling a workplace or school that the sender is late because of a \
        train delay. Keep the meaning. Keep every slot such as {line} exactly as written and use each \
        one. Never write digits or number words. Never promise an arrival time. At most three short sentences.
        """
    }

    /// The deterministic message with its slots, for the model to reword.
    static func polishPrompt(_ note: LateNote) -> String {
        let japanese = note.facts.isJapanese
        return (japanese ? "このメッセージを整えてください:\n" : "Reword this message:\n")
            + note.sentenceTemplates.joined(separator: japanese ? "" : " ")
    }

    /// The reworded message, or nil when it fails any check: it must use exactly the slots
    /// of the template (no fact dropped or added), contain no raw number, render, be in the
    /// right language, and pass the number/entity/claim grounding check.
    static func validatePolish(_ sentences: [String], note: LateNote) -> String? {
        let expected = Set(note.sentenceTemplates.flatMap { SlotRenderer.slots(in: $0) })
        let used = Set(sentences.flatMap { SlotRenderer.slots(in: $0) })
        guard used == expected else { return nil }
        let limit = Int(Double(note.text.count) * 1.6) + 40
        switch BriefingValidator.validate(sentenceTemplates: sentences, facts: note.facts, maxCharacters: limit) {
        case .success(let text): return text
        case .failure: return nil
        }
    }
}
