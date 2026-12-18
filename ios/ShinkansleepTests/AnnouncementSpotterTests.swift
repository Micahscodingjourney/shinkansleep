//
//  AnnouncementSpotterTests.swift
//  ShinkansleepTests
//
//  Wave 3 (listen), docs/WAVE3.md §4: transcript fixtures for the announcement spotter, written
//  by hand the way on-device ASR returns them: kanji and kana numbers, full-width digits, missing
//  punctuation and the usual mistakes (送れ for 遅れ, 月は for 次は, 番戦/番せん for 番線). Plus the
//  feed cross-check, de-duplication, the nap rule (earlier only) and the card wording.
//

import Foundation
import Testing
@testable import Shinkansleep

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func only(_ transcript: String, _ kind: AnnouncementKind,
                  line: ShinkansenLine? = nil) -> AnnouncementEvent? {
    let events = AnnouncementSpotter.spot(transcript, context: .init(line: line)).filter { $0.kind == kind }
    return events.count == 1 ? events[0] : nil
}

// MARK: - Platform changes

@Suite("Announcement spotter: platform changes")
struct AnnouncementPlatformTests {
    @Test func fromAndToPlatform() throws {
        let event = try #require(only("のぞみ225号は、14番線から15番線に変更になりました", .platformChange))
        #expect(event.platform == 15)
        #expect(event.previousPlatform == 14)
        #expect(event.confidence >= 0.9)
    }

    @Test(arguments: [
        "本日の発車番線は十五番線に変更となります",
        "発車番線が変更になり、じゅうごばんせんから発車いたします",
        "十五番戦に変更です",
        "１５番線に変更",
        "15 番 線 に 変更",
        "えー、お客様にお知らせいたします。のぞみ号の発車番線は、じゅうご番せんに変更となりました",
        "15晩線に変更になります",
    ])
    func kanjiKanaAndAsrVariantsAllMeanFifteen(_ transcript: String) throws {
        let event = try #require(only(transcript, .platformChange), "\(transcript)")
        #expect(event.platform == 15, "\(transcript)")
        #expect(event.confidence >= AnnouncementSpotter.reportThreshold)
    }

    @Test func englishTrackChange() throws {
        let event = try #require(only("Platform change. This train will now depart from track 12.", .platformChange))
        #expect(event.platform == 12)
    }

    @Test func departureWithoutChangeIsNotAnEvent() {
        #expect(AnnouncementSpotter.spot("まもなく15番線に東京行きが参ります").isEmpty)
        #expect(AnnouncementSpotter.spot("15番線から発車いたします").isEmpty)
    }

    @Test func trainNumbersAreNotPlatforms() {
        let platforms = AnnouncementSlots.platforms(in: AnnouncementText("のぞみ225号 1番目 15番線").chars)
        #expect(platforms.map(\.value) == [15])
    }
}

// MARK: - Delays and suspensions

@Suite("Announcement spotter: delays and suspensions")
struct AnnouncementDisruptionTests {
    @Test func yamanoteDelayInKanjiNumbers() throws {
        let event = try #require(only("ただいま山手線は、約二十分の遅れが出ております", .delay))
        #expect(event.line == .yamanote)
        #expect(event.minutes == 20)
    }

    @Test func misheardOkureStillCounts() throws {
        let event = try #require(only("京浜東北線は人身事故の影響で30分ほど送れています", .delay))
        #expect(event.line == .keihinTohoku)
        #expect(event.minutes == 30)
        #expect(event.confidence < 1)
    }

    @Test func hoursAndMinutes() throws {
        let event = try #require(only("東北新幹線は1時間20分の遅れが出ています", .delay))
        #expect(event.line == .tohoku)
        #expect(event.minutes == 80)
    }

    @Test func lineNamesWithNumeralsSurvive() throws {
        let event = try #require(only("九州新幹線は30分の遅れ", .delay))
        #expect(event.line == .kyushu)
        #expect(event.minutes == 30)
    }

    @Test(arguments: [
        "お乗り遅れのないようご注意ください",
        "現在、遅れはありません",
        "足元に十分ご注意ください",
        "遅れが出ていましたが、現在は平常通り運転しています",
    ])
    func notADelay(_ transcript: String) {
        #expect(AnnouncementSpotter.spot(transcript).filter { $0.kind == .delay }.isEmpty, "\(transcript)")
    }

    @Test func suspension() throws {
        let event = try #require(only("東海道新幹線は、大雨の影響で、運転を見合わせています", .suspended))
        #expect(event.line == .tokaido)
    }

    @Test func suspensionWithMissingOkurigana() throws {
        let event = try #require(only("中央線快速は運転を見合せています", .suspended))
        #expect(event.line == .chuoRapid)
    }

    @Test func resumedIsNotSuspended() {
        let events = AnnouncementSpotter.spot("中央線快速は運転を見合わせていましたが、運転を再開しました")
        #expect(events.filter { $0.kind == .suspended }.isEmpty)
    }

    @Test func askingToContactUsIsNotSuspended() {
        #expect(AnnouncementSpotter.spot("詳しくは駅係員にお問い合わせください").isEmpty)
    }

    @Test func substituteTransport() throws {
        let events = AnnouncementSpotter.spot("山手線の運転見合わせに伴い、京浜東北線で振替輸送を実施しています")
        #expect(events.map(\.kind) == [.suspended, .substituteTransport])
        let substitute = try #require(events.last)
        #expect(substitute.line == .yamanote)
        #expect(substitute.lines == [.yamanote, .keihinTohoku])
        #expect(events.first?.line == .yamanote)
    }
}

// MARK: - Stops

@Suite("Announcement spotter: stops and transfers")
struct AnnouncementStopTests {
    @Test(arguments: [
        ("次は品川です", "shinagawa"),
        ("次は、新横浜です", "shin-yokohama"),
        ("次は終点、東京です", "tokyo"),
        ("つぎは、しながわです", "shinagawa"),
        ("The next station is Shinagawa.", "shinagawa"),
    ])
    func nextStop(_ transcript: String, _ station: String) throws {
        let event = try #require(only(transcript, .nextStop), "\(transcript)")
        #expect(event.stationID == station)
        #expect(event.confidence >= 0.9)
    }

    @Test func misheardTsugiWa() throws {
        let event = try #require(only("月は品川です", .nextStop))
        #expect(event.stationID == "shinagawa")
        #expect(event.confidence < 1)
    }

    @Test func arriving() throws {
        let event = try #require(only("まもなく、京都です。", .arriving))
        #expect(event.stationID == "kyoto")
        let arrive = try #require(only("まもなく京都に到着します", .arriving))
        #expect(arrive.stationID == "kyoto")
    }

    @Test func directionIsNotAStop() {
        let events = AnnouncementSpotter.spot("この電車は東京行きです")
        #expect(events.isEmpty)
    }

    @Test func listOfStops() throws {
        let event = try #require(only("この電車の停車駅は、品川、新横浜、名古屋、京都です", .stops))
        #expect(event.stationIDs == ["shinagawa", "shin-yokohama", "nagoya", "kyoto"])
    }

    @Test func nextStopIsNotAlsoAListOfStops() {
        let events = AnnouncementSpotter.spot("次の停車駅は名古屋です")
        #expect(events.map(\.kind) == [.nextStop])
        #expect(events.first?.stationID == "nagoya")
    }

    @Test func transfer() throws {
        let event = try #require(only("山手線、京浜東北線はお乗り換えです", .transfer))
        #expect(event.lines == [.yamanote, .keihinTohoku])
    }

    @Test func longestLineNameWins() {
        let lines = AnnouncementSlots.lines(in: AnnouncementText("京浜東北線と東北新幹線と東海道線と東海道新幹線").chars)
        #expect(lines.map(\.line) == [.keihinTohoku, .tohoku, .tokaidoLine, .tokaido])
    }

    @Test func stationInsideALineNameIsNotAStation() {
        let chars = AnnouncementText("都営新宿線と新宿").chars
        let lines = AnnouncementSlots.lines(in: chars)
        #expect(lines.map(\.line) == [.toeiShinjuku])
        #expect(AnnouncementSlots.stations(in: chars, excluding: lines).map(\.id) == ["shinjuku"])
    }

    @Test func emptyAndNoise() {
        #expect(AnnouncementSpotter.spot("").isEmpty)
        #expect(AnnouncementSpotter.spot("   、。").isEmpty)
        #expect(AnnouncementSpotter.spot("今日はいい天気ですね").isEmpty)
    }

    @Test func transcriptIsTrimmedOnTheEvent() throws {
        let long = "次は品川です。" + String(repeating: "あ", count: 300)
        let event = try #require(only(long, .nextStop))
        #expect(event.transcript.count <= AnnouncementSpotter.transcriptLimit + 1)
    }
}

// MARK: - Normalisation

@Suite("Announcement text normalisation")
struct AnnouncementTextTests {
    @Test(arguments: [
        ("二十五分", "25分"),
        ("十五番線", "15番線"),
        ("百二十分", "120分"),
        ("じゅうごふん", "15分"),
        ("いっぷん", "1分"),
        ("にじゅっぷん", "20分"),
        ("まもなく、にばんせん", "まもなく2番線"),
        ("１５番 線", "15番線"),
        ("一時間", "1時間"),
        ("九州", "九州"),
        ("三田線", "三田線"),
        ("十分ご注意ください", "十分ご注意ください"),
        ("一番前の車両", "一番前の車両"),
        ("Shin-Ōsaka", "shinosaka"),
    ])
    func normalises(_ raw: String, _ expected: String) {
        #expect(AnnouncementText(raw).string == expected, "\(raw)")
    }

    @Test func clockTimesAreNotMinutes() {
        #expect(AnnouncementSlots.minutes(in: AnnouncementText("10時15分発").chars).isEmpty)
        #expect(AnnouncementSlots.minutes(in: AnnouncementText("1時間20分の遅れ").chars).map(\.value) == [80])
        #expect(AnnouncementSlots.minutes(in: AnnouncementText("about 25 minutes late").chars).map(\.value) == [25])
    }

    @Test func numeralValues() {
        #expect(AnnouncementNumerals.value([.multiplier(10), .digit(5)]) == 15)
        #expect(AnnouncementNumerals.value([.digit(2), .multiplier(10)]) == 20)
        #expect(AnnouncementNumerals.value([.multiplier(100), .digit(2), .multiplier(10)]) == 120)
        #expect(AnnouncementNumerals.value([.digit(1), .digit(5)]) == 15)
        #expect(AnnouncementNumerals.value([]) == nil)
    }

    @Test func fuzzySubstring() {
        let matches = AnnouncementFuzzy.find(Array("見合わせ"), in: Array("運転を見合せています"), maxDistance: 1)
        #expect(matches == [AnnouncementFuzzy.Match(start: 3, end: 6, distance: 1)])
        #expect(AnnouncementFuzzy.find(Array("見合わせ"), in: Array("運転を見合せています"), maxDistance: 0).isEmpty)
        #expect(AnnouncementFuzzy.find(Array("遅れ"), in: Array("遅れ遅れ"), maxDistance: 0).count == 2)
    }
}

// MARK: - Feed, dedupe

@Suite("Announcement feed cross-check and de-duplication")
struct AnnouncementFeedTests {
    private func status(_ line: ShinkansenLine, _ kind: LineStatusKind, age: TimeInterval = 60) -> [ShinkansenLine: LineStatus] {
        [line: LineStatus(line: line, kind: kind, delayMinutes: kind == .delayed ? 20 : nil, message: nil,
                          source: "mock", fetchedAt: now.addingTimeInterval(-age))]
    }

    private let delay = AnnouncementEvent(kind: .delay, minutes: 20, line: .yamanote, confidence: 0.9)

    @Test func delayOnANormalLineIsUnconfirmed() {
        #expect(AnnouncementFeed.check(delay, statuses: status(.yamanote, .normal), contextLine: nil, now: now) == .unconfirmed)
    }

    @Test func delayTheFeedAlsoShowsIsConfirmed() {
        #expect(AnnouncementFeed.check(delay, statuses: status(.yamanote, .delayed), contextLine: nil, now: now) == .confirmed)
        let suspended = AnnouncementEvent(kind: .suspended, line: .yamanote, confidence: 0.9)
        #expect(AnnouncementFeed.check(suspended, statuses: status(.yamanote, .suspended), contextLine: nil, now: now) == .confirmed)
    }

    @Test func staleOrMissingFeedIsNoData() {
        #expect(AnnouncementFeed.check(delay, statuses: status(.yamanote, .normal, age: 20 * 60), contextLine: nil,
                                       now: now) == .noData)
        #expect(AnnouncementFeed.check(delay, statuses: [:], contextLine: nil, now: now) == .noData)
    }

    @Test func unnamedLineUsesTheUsersLine() {
        let event = AnnouncementEvent(kind: .delay, minutes: 10, confidence: 0.9)
        #expect(AnnouncementFeed.check(event, statuses: status(.tokaido, .normal), contextLine: .tokaido, now: now) == .unconfirmed)
        #expect(AnnouncementFeed.check(event, statuses: status(.tokaido, .normal), contextLine: nil, now: now) == .noData)
    }

    @Test func platformsAreNotChecked() {
        let event = AnnouncementEvent(kind: .platformChange, platform: 15, confidence: 0.9)
        #expect(AnnouncementFeed.check(event, statuses: status(.tokaido, .normal), contextLine: .tokaido, now: now) == .notApplicable)
    }

    @Test func repeatsWithinThreeMinutesAreDropped() {
        var deduper = AnnouncementDeduper()
        let event = AnnouncementEvent(kind: .platformChange, platform: 15, confidence: 0.9)
        let first = deduper.admit(event, at: now)
        let repeated = deduper.admit(event, at: now.addingTimeInterval(60))
        var other = event
        other.platform = 16
        let different = deduper.admit(other, at: now.addingTimeInterval(61))
        let later = deduper.admit(event, at: now.addingTimeInterval(200))
        #expect(first)
        #expect(!repeated)
        #expect(different)
        #expect(later)
    }
}

// MARK: - Nap (earlier only)

@Suite("Announcement nap rule")
struct AnnouncementNapRuleTests {
    /// Tokyo → Kyoto by Nozomi.
    private let route = LineStops.route(line: .tokaido, from: "tokyo", to: "kyoto")!

    private var trip: NapTrip { NapTrip(route: route, marginMinutes: 5, startedAt: now.addingTimeInterval(-100 * 60)) }

    private func event(_ kind: AnnouncementKind, _ station: String, confidence: Double = 0.95) -> AnnouncementEvent {
        AnnouncementEvent(kind: kind, stationID: station, confidence: confidence)
    }

    private func plan(alarmAt: Date) -> NapPlan {
        NapPlan(eta: alarmAt.addingTimeInterval(8 * 60), earlyETA: alarmAt.addingTimeInterval(8 * 60), alarmAt: alarmAt,
                watchTapAt: alarmAt.addingTimeInterval(-60), latestAlarm: alarmAt, padMinutes: 3,
                confirmedDelayMinutes: 0, lagMinutes: 0, remainingMinutes: 30, progress: 0.8, stopsLeft: 1,
                nextStopID: "kyoto", ringsNow: false, basis: .onSchedule)
    }

    @Test func arrivingAtYourStopRingsNow() {
        #expect(AnnouncementNapRule.wakeCap(for: event(.arriving, "kyoto"), trip: trip, now: now) == now)
    }

    @Test func nextStopIsYoursRingsALegMinusTheMarginLater() throws {
        let leg = try #require(route.segmentMinutes.last)
        let cap = try #require(AnnouncementNapRule.wakeCap(for: event(.nextStop, "kyoto"), trip: trip, now: now))
        #expect(abs(cap.timeIntervalSince(now) - max(0, leg - 5) * 60) < 0.001)
    }

    @Test func aStopPastYoursRingsNow() {
        #expect(AnnouncementNapRule.isPastDestination("shin-osaka", route: route))
        #expect(AnnouncementNapRule.wakeCap(for: event(.nextStop, "shin-osaka"), trip: trip, now: now) == now)
    }

    @Test func otherStopsAndKindsDoNothing() {
        #expect(AnnouncementNapRule.wakeCap(for: event(.nextStop, "nagoya"), trip: trip, now: now) == nil)
        #expect(AnnouncementNapRule.wakeCap(for: event(.nextStop, "kyoto", confidence: 0.5), trip: trip, now: now) == nil)
        let delay = AnnouncementEvent(kind: .delay, minutes: 30, line: .tokaido, confidence: 0.99)
        #expect(AnnouncementNapRule.wakeCap(for: delay, trip: trip, now: now) == nil)
    }

    @Test func capOnlyEverMakesTheAlarmEarlier() {
        let original = plan(alarmAt: now.addingTimeInterval(20 * 60))
        #expect(AnnouncementNapRule.applying(cap: nil, to: original, now: now) == original)
        #expect(AnnouncementNapRule.applying(cap: now.addingTimeInterval(40 * 60), to: original, now: now) == original)

        let earlier = AnnouncementNapRule.applying(cap: now.addingTimeInterval(10 * 60), to: original, now: now)
        #expect(earlier.alarmAt == now.addingTimeInterval(10 * 60))
        #expect(earlier.watchTapAt <= earlier.alarmAt.addingTimeInterval(-60))

        let past = AnnouncementNapRule.applying(cap: now.addingTimeInterval(-60), to: original, now: now)
        #expect(past.alarmAt == now.addingTimeInterval(NapPlanner.ringNowLead))
        #expect(past.ringsNow)

        for minutes in stride(from: -10.0, through: 60, by: 2.5) {
            let result = AnnouncementNapRule.applying(cap: now.addingTimeInterval(minutes * 60), to: original, now: now)
            #expect(result.alarmAt <= original.alarmAt)
            #expect(result.watchTapAt <= original.watchTapAt)
        }
    }

    @Test func endToEndFromATranscript() throws {
        let heard = try #require(AnnouncementSpotter.spot("まもなく、京都です").first)
        #expect(AnnouncementNapRule.wakeCap(for: heard, trip: trip, now: now) == now)
    }
}

// MARK: - Wording

@Suite("Announcement card wording")
struct AnnouncementWordingTests {
    @Test func platform() {
        let event = AnnouncementEvent(kind: .platformChange, platform: 15, confidence: 0.9)
        #expect(AnnouncementWording.headline(event, japanese: false) == "Platform changed to 15")
        #expect(AnnouncementWording.headline(event, japanese: true) == "15番線に変更")
        var moved = event
        moved.previousPlatform = 14
        #expect(AnnouncementWording.headline(moved, japanese: false) == "Platform changed from 14 to 15")
    }

    @Test func delay() {
        let event = AnnouncementEvent(kind: .delay, minutes: 20, line: .yamanote, confidence: 0.9)
        #expect(AnnouncementWording.headline(event, japanese: false) == "Yamanote Line: about 20 min delay announced")
        #expect(AnnouncementWording.headline(event, japanese: true) == "山手線：約20分の遅れ")
    }

    @Test func nextStop() {
        let event = AnnouncementEvent(kind: .nextStop, stationID: "shin-osaka", confidence: 0.9)
        #expect(AnnouncementWording.headline(event, japanese: false) == "Next stop: Shin-Ōsaka")
        #expect(AnnouncementWording.headline(event, japanese: true) == "次は新大阪")
    }

    @Test func unconfirmedNote() throws {
        var event = AnnouncementEvent(kind: .delay, minutes: 20, line: .yamanote, confidence: 0.9)
        event.feedCheck = .unconfirmed
        let note = try #require(AnnouncementWording.feedNote(event, contextLine: nil, japanese: false))
        #expect(note.hasPrefix("Unconfirmed"))
        #expect(AnnouncementWording.feedNote(AnnouncementEvent(kind: .stops, stationIDs: ["kyoto"], confidence: 1),
                                             contextLine: nil, japanese: false) == nil)
    }
}
