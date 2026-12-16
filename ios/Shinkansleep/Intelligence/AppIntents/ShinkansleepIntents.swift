//
//  ShinkansleepIntents.swift
//  Shinkansleep — Intelligence
//
//  App Intents for Siri, Shortcuts and Spotlight (docs/AI.md 5.3). They share Ask's
//  deterministic executor, so Siri answers match the in-app answers. Changes (skip, one-off
//  wake) are proposals: the intent asks for confirmation with `requestConfirmation`, and only
//  a confirmed proposal is applied (re-validated) by `AskService.confirm`.
//
//  AI.md names a `ShinkansenLineEntity`; the lines are a fixed set, so an `AppEnum` is used.
//

import AppIntents
import Foundation

enum ShinkansenLineAppEnum: String, AppEnum {
    case tokaido, sanyo, kyushu, tohoku, yamagata, akita
    case joetsu, hokuriku, hokkaido, nishiKyushu, yamanote, keihinTohoku
    case saikyo, shonanShinjuku, uenoTokyo, tokaidoLine, yokosuka, chuoRapid
    case chuoSobuLocal, sobuRapid, keiyo, musashino, nambu, yokohamaLine
    case jobanRapid, jobanLocal, utsunomiya, takasaki, tokyoMonorail, metroGinza
    case metroMarunouchi, metroHibiya, metroTozai, metroChiyoda, metroYurakucho, metroHanzomon
    case metroNamboku, metroFukutoshin, toeiAsakusa, toeiMita, toeiShinjuku, toeiOedo
    case tokyuToyoko, tokyuMeguro, tokyuDenEnToshi, keikyuMain, minatomirai, sotetsuMain
    case yokohamaBlue

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Train line" }
    static var caseDisplayRepresentations: [ShinkansenLineAppEnum: DisplayRepresentation] {
        [
         .tokaido: "Tōkaidō",
         .sanyo: "San'yō",
         .kyushu: "Kyūshū",
         .tohoku: "Tōhoku",
         .yamagata: "Yamagata",
         .akita: "Akita",
         .joetsu: "Jōetsu",
         .hokuriku: "Hokuriku",
         .hokkaido: "Hokkaidō",
         .nishiKyushu: "Nishi-Kyūshū",
         .yamanote: "Yamanote Line",
         .keihinTohoku: "Keihin-Tōhoku Line",
         .saikyo: "Saikyō Line",
         .shonanShinjuku: "Shōnan-Shinjuku Line",
         .uenoTokyo: "Ueno-Tōkyō Line",
         .tokaidoLine: "Tōkaidō Line",
         .yokosuka: "Yokosuka Line",
         .chuoRapid: "Chūō Line (Rapid)",
         .chuoSobuLocal: "Chūō-Sōbu Line (Local)",
         .sobuRapid: "Sōbu Line (Rapid)",
         .keiyo: "Keiyō Line",
         .musashino: "Musashino Line",
         .nambu: "Nambu Line",
         .yokohamaLine: "Yokohama Line",
         .jobanRapid: "Jōban Line (Rapid)",
         .jobanLocal: "Jōban Line (Local)",
         .utsunomiya: "Utsunomiya Line",
         .takasaki: "Takasaki Line",
         .tokyoMonorail: "Tokyo Monorail",
         .metroGinza: "Ginza Line",
         .metroMarunouchi: "Marunouchi Line",
         .metroHibiya: "Hibiya Line",
         .metroTozai: "Tōzai Line",
         .metroChiyoda: "Chiyoda Line",
         .metroYurakucho: "Yūrakuchō Line",
         .metroHanzomon: "Hanzōmon Line",
         .metroNamboku: "Namboku Line",
         .metroFukutoshin: "Fukutoshin Line",
         .toeiAsakusa: "Toei Asakusa Line",
         .toeiMita: "Toei Mita Line",
         .toeiShinjuku: "Toei Shinjuku Line",
         .toeiOedo: "Toei Ōedo Line",
         .tokyuToyoko: "Tōkyū Tōyoko Line",
         .tokyuMeguro: "Tōkyū Meguro Line",
         .tokyuDenEnToshi: "Tōkyū Den-en-toshi Line",
         .keikyuMain: "Keikyū Main Line",
         .minatomirai: "Minatomirai Line",
         .sotetsuMain: "Sōtetsu Main Line",
         .yokohamaBlue: "Yokohama Blue Line"]
    }

    var line: ShinkansenLine? { ShinkansenLine(rawValue: rawValue) }
}

@MainActor
enum IntentSupport {
    static func ask() -> AskService? {
        let coordinator = IntelligenceCoordinator.shared
        coordinator.attach(to: AppServices.shared)
        return coordinator.ask
    }

    static var locale: Locale { Locale(identifier: Locale.current.identifier.hasPrefix("ja") ? "ja_JP" : "en_US") }

    static func execute(_ intent: AskIntent) async -> AskOutcome? {
        guard let ask = ask() else { return nil }
        let snapshot = await ask.snapshot(locale: locale)
        return AskExecutor.execute(intent, snapshot: snapshot)
    }
}

struct AskShinkansleepIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Shinkansleep"
    static var description: IntentDescription { IntentDescription("Ask about your train or alarm. Changes need your confirmation.") }

    @Parameter(title: "Question")
    var question: String

    init() { question = "" }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let ask = IntentSupport.ask() else { return .result(dialog: "Shinkansleep isn't ready yet.") }
        let outcome = await ask.ask(question, locale: IntentSupport.locale)
        return .result(dialog: try await IntentSupport.finish(outcome, ask: ask, intent: self))
    }
}

extension IntentSupport {
    /// The answer; for a proposal, asks `intent`'s user to confirm first and applies it.
    static func finish<I: AppIntent>(_ outcome: AskOutcome, ask: AskService, intent: I) async throws -> IntentDialog {
        guard let proposal = outcome.proposal else { return IntentDialog(stringLiteral: outcome.text) }
        // Throws when the user cancels: nothing changes.
        try await intent.requestConfirmation(conditions: [], actionName: .go, dialog: IntentDialog(stringLiteral: outcome.text))
        let ok = await ask.confirm(proposal)
        let japanese = locale.identifier.hasPrefix("ja")
        let done = ok ? (japanese ? "アラームを変更しました。" : "Done. Your alarm is updated.")
                      : (japanese ? "この変更はもう使えません。" : "That change is no longer possible.")
        return IntentDialog(stringLiteral: done)
    }
}

struct NextAlarmIntent: AppIntent {
    static let title: LocalizedStringResource = "When is my alarm?"
    static var description: IntentDescription { IntentDescription("Your next alarm and why it rings then.") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let outcome = await IntentSupport.execute(.whyAlarmMoved)
        return .result(dialog: IntentDialog(stringLiteral: outcome?.text ?? "No alarm yet."))
    }
}

struct TrainStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Is my Shinkansen running?"
    static var description: IntentDescription { IntentDescription("The latest status of your line or another train line.") }

    @Parameter(title: "Line")
    var line: ShinkansenLineAppEnum?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let outcome = await IntentSupport.execute(.lineStatus(line?.line))
        return .result(dialog: IntentDialog(stringLiteral: outcome?.text ?? "No status yet."))
    }
}

struct DelayChanceIntent: AppIntent {
    static let title: LocalizedStringResource = "Will my train be late?"
    static var description: IntentDescription { IntentDescription("The forecast chance of a delay on your line (advice only).") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let outcome = await IntentSupport.execute(.delayChance(nil))
        return .result(dialog: IntentDialog(stringLiteral: outcome?.text ?? "No forecast yet."))
    }
}

struct SkipNextAlarmIntent: AppIntent {
    static let title: LocalizedStringResource = "Skip my next alarm"
    static var description: IntentDescription { IntentDescription("Skips your next Shinkansleep alarm after you confirm.") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let ask = IntentSupport.ask(), let outcome = await IntentSupport.execute(.skipNext(day: .nextAlarm)) else {
            return .result(dialog: "Shinkansleep isn't ready yet.")
        }
        return .result(dialog: try await IntentSupport.finish(outcome, ask: ask, intent: self))
    }
}

struct SetOneOffWakeIntent: AppIntent {
    static let title: LocalizedStringResource = "Wake me at a different time"
    static var description: IntentDescription { IntentDescription("Sets a one-time wake time for your next alarm, never later than is safe for your train.") }

    @Parameter(title: "Time")
    var time: Date

    init() { time = Date() }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        guard let ask = IntentSupport.ask(),
              let outcome = await IntentSupport.execute(.setWake(day: .nextAlarm, hour: parts.hour ?? 0, minute: parts.minute ?? 0))
        else { return .result(dialog: "Shinkansleep isn't ready yet.") }
        return .result(dialog: try await IntentSupport.finish(outcome, ask: ask, intent: self))
    }
}

struct PlayBriefingIntent: AppIntent {
    static let title: LocalizedStringResource = "Play my morning briefing"
    static var description: IntentDescription { IntentDescription("Hear your train, alarm and day in a few sentences.") }
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        let coordinator = IntelligenceCoordinator.shared
        coordinator.attach(to: AppServices.shared)
        await coordinator.previewBriefing()
        return .result()
    }
}

/// The app's only `AppShortcutsProvider`.
struct ShinkansleepShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AskShinkansleepIntent(),
                    phrases: ["Ask \(.applicationName)", "Ask \(.applicationName) a question"],
                    shortTitle: "Ask", systemImageName: "bubble.left.and.text.bubble.right")
        AppShortcut(intent: NextAlarmIntent(),
                    phrases: ["When is my \(.applicationName) alarm", "Why did my \(.applicationName) alarm move"],
                    shortTitle: "Next alarm", systemImageName: "alarm")
        AppShortcut(intent: TrainStatusIntent(),
                    phrases: ["Is my train running in \(.applicationName)", "\(.applicationName) train status"],
                    shortTitle: "Train status", systemImageName: "tram")
        AppShortcut(intent: DelayChanceIntent(),
                    phrases: ["Will my train be late in \(.applicationName)"],
                    shortTitle: "Delay chance", systemImageName: "chart.bar")
        AppShortcut(intent: SkipNextAlarmIntent(),
                    phrases: ["Skip my next \(.applicationName) alarm"],
                    shortTitle: "Skip alarm", systemImageName: "moon.zzz")
        AppShortcut(intent: PlayBriefingIntent(),
                    phrases: ["Play my \(.applicationName) briefing"],
                    shortTitle: "Briefing", systemImageName: "sun.horizon")
    }
}
