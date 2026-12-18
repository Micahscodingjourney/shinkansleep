//
//  BoardTextParserTests.swift
//  ShinkansleepTests
//
//  Wave 3 (camera): the departure-board reader's pure half. Hand-made OCR fixtures of
//  Japanese and English boards (Shinkansen and commuter), with noise (0/O, 1/l), split rows,
//  boxes in random order and rows in rotated order, plus the matcher, the model-fill fusion
//  (adversarial values must be rejected), the cross-check, the card text and the hand-offs.
//

import Foundation
import Testing
@testable import Shinkansleep

private let tokyo: TimeZone = TimeZone(identifier: "Asia/Tokyo") ?? .current

private var jst: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = tokyo
    return calendar
}

private func at(_ hour: Int, _ minute: Int) -> Date {
    jst.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: hour, minute: minute)) ?? Date()
}

private func clock(_ hour: Int, _ minute: Int) -> BoardClock { BoardClock(hour: hour, minute: minute) }

private func plan(_ line: ShinkansenLine, from: String, to: String, departs hour: Int, _ minute: Int) -> TrainPlan {
    TrainPlan(id: UUID(), label: "Trip", line: line, departureStation: from,
              departureTime: DateComponents(hour: hour, minute: minute), weekdays: [],
              normalWakeTime: DateComponents(hour: 6, minute: 0), prepMinutes: 45,
              maxExtraSleepMinutes: 30, isEnabled: true, arrivalStation: to)
}

private func status(_ line: ShinkansenLine, _ kind: LineStatusKind, _ minutes: Int? = nil, fetched: Date) -> LineStatus {
    LineStatus(line: line, kind: kind, delayMinutes: minutes, message: nil, source: "mock", fetchedAt: fetched)
}

// MARK: - Fixtures

enum BoardFixtures {
    static let tokyoShinkansenJa = [
        "東京駅 新幹線 発車案内",
        "列車名 発車時刻 行先 番線 備考",
        "のぞみ 225号 7:33 新大阪 14",
        "ひかり 633号 7:42 岡山 16 5分遅れ",
        "こだま 709号 7:56 名古屋 18",
        "はやぶさ 5号 7:36 新青森 21",
    ]

    static let tokyoShinkansenEn = [
        "Departures Tokyo Station",
        "Train Time For Track Remarks",
        "NOZOMI 225 7:33 Shin-Osaka 14",
        "HIKARI 633 7:42 Okayama 16 Delayed 5 min",
        "KODAMA 709 7:56 Nagoya 18",
        "HAYABUSA 5 7:36 Shin-Aomori 21",
    ]

    static let shinjukuChuoJa = [
        "新宿駅 中央線快速 下り",
        "種別 時刻 行先 番線",
        "快速 8:02 高尾 8",
        "特別快速 8:05 高尾 8",
        "中央特快 8:09 立川 7",
        "快速 8:12 武蔵小金井 8 運転見合わせ",
    ]

    static let shibuyaYamanoteEn = [
        "Yamanote Line Shibuya Station",
        "Time Destination Track",
        "Local 8:03 for Shinagawa 2",
        "Local 8:06 for Ikebukuro 1 Delayed approx. 10 min",
        "Local 8:08 for Shinagawa 2",
    ]

    /// 0/O, 1/l confusions and a glued "N0ZOMI".
    static let noisyEn = [
        "Train Time For Track",
        "N0ZOMI 2l5 7:3O Shin-0saka l4",
        "HIKARl 5O9 l0:O3 Kyoto 15",
    ]

    static let noisyJa = [
        "のぞみ225号 l0:O5 新大阪 l4番線",
        "ひかり 5O9号 1O:l2 京都 15番線 遅れ 7分",
    ]
}

// MARK: - Normalization and noise

@Suite("Board reader — noise repair")
struct BoardNoiseTests {
    @Test func digitLookalikesNextToDigitsBecomeDigits() {
        #expect(BoardTextParser.fixDigitNoise("7:3O") == "7:30")
        #expect(BoardTextParser.fixDigitNoise("l0:O5") == "10:05")
        #expect(BoardTextParser.fixDigitNoise("lO:OO") == "10:00")
        #expect(BoardTextParser.fixDigitNoise("l4番線") == "14番線")
        #expect(BoardTextParser.fixDigitNoise("Track l4") == "Track 14")
    }

    @Test func wordsAreLeftAlone() {
        #expect(BoardTextParser.fixDigitNoise("Local for Ofuna") == "Local for Ofuna")
        #expect(BoardTextParser.fixDigitNoise("Shin-Osaka") == "Shin-Osaka")
        #expect(BoardTextParser.fixDigitNoise("No1O") == "No10")
        #expect(BoardTextParser.fixDigitNoise("Hello I am") == "Hello I am")
    }

    @Test func digitsInsideWordsBecomeLetters() {
        #expect(BoardTextParser.fixLetterNoise("N0ZOMI 225") == "NoZOMI 225")
        #expect(BoardTextParser.fixLetterNoise("Hikar1 509") == "Hikari 509")
        #expect(BoardTextParser.fixLetterNoise("Shin-0saka") == "Shin-osaka")
        #expect(BoardTextParser.fixLetterNoise("7:10 No. 10") == "7:10 No. 10")
    }

    @Test func normalizeFoldsWidthAndSpaces() {
        #expect(BoardTextParser.normalize("７：３３　　のぞみ  ２２５号 ") == "7:33 のぞみ 225号")
    }
}

// MARK: - Japanese boards

@Suite("Board reader — Japanese boards")
struct BoardJapaneseTests {
    @Test func tokyoShinkansenBoard() {
        let reading = BoardTextParser.parse(text: BoardFixtures.tokyoShinkansenJa)
        #expect(reading.stationID == "tokyo")
        #expect(reading.isJapanese)
        #expect(reading.rows.map(\.time) == [clock(7, 33), clock(7, 36), clock(7, 42), clock(7, 56)])

        let nozomi = reading.rows[0]
        #expect(nozomi.service?.english == "Nozomi")
        #expect(nozomi.trainNumber == 225)
        #expect(nozomi.destinationID == "shin-osaka")
        #expect(nozomi.destinationJa == "新大阪")
        #expect(nozomi.platform == 14)
        #expect(nozomi.confidence(for: .platform) >= 0.8)
        #expect(nozomi.line == .tokaido)
        #expect(nozomi.status == .unknown)
        #expect(nozomi.weakFields.isEmpty)

        let hayabusa = reading.rows[1]
        #expect(hayabusa.service?.english == "Hayabusa")
        #expect(hayabusa.trainNumber == 5)
        #expect(hayabusa.line == .tohoku)
        #expect(hayabusa.platform == 21)

        let hikari = reading.rows[2]
        #expect(hikari.status == .delayed(minutes: 5))
        #expect(hikari.platform == 16)
        #expect(hikari.destinationID == "okayama")

        let kodama = reading.rows[3]
        #expect(kodama.service?.stopsEverywhere == true)
        #expect(kodama.destinationID == "nagoya")
    }

    @Test func commuterBoardWithTypesAndSuspension() {
        let reading = BoardTextParser.parse(text: BoardFixtures.shinjukuChuoJa)
        #expect(reading.stationID == "shinjuku")
        #expect(reading.lines == [.chuoRapid])
        #expect(reading.rows.count == 4)
        let types = reading.rows.map { $0.service?.english }
        #expect(types == ["Rapid", "Special Rapid", "Chūō Special Rapid", "Rapid"])
        #expect(reading.rows.allSatisfy { $0.line == .chuoRapid })
        #expect(reading.rows[0].destinationID == "takao")
        #expect(reading.rows[0].platform == 8)
        #expect(reading.rows[2].destinationID == "tachikawa")
        #expect(reading.rows[2].platform == 7)
        #expect(reading.rows[3].status == .suspended)
        // A commuter row has no train number.
        #expect(reading.rows.allSatisfy { $0.trainNumber == nil })
    }

    @Test func labelledDestinationAndPlatform() {
        let reading = BoardTextParser.parse(text: ["各停 8:15 大船行 3番線 約4分遅れ"])
        let row = reading.rows.first
        #expect(row?.service?.english == "Local")
        #expect(row?.destinationID == "ofuna")
        #expect(row?.confidence(for: .destination) == 0.95)
        #expect(row?.platform == 3)
        #expect(row?.confidence(for: .platform) == 0.95)
        #expect(row?.status == .delayed(minutes: 4))
    }

    @Test func unknownDestinationKeepsTheText() {
        let reading = BoardTextParser.parse(text: ["急行 9:01 小田原行 2番線"])
        let row = reading.rows.first
        // 急行 is the type, not part of a destination; 小田原 is a known station.
        #expect(row?.service?.english == "Express")
        #expect(row?.destinationID == "odawara")
        let other = BoardTextParser.parse(text: ["普通 9:04 唐木田行 4番線"]).rows.first
        #expect(other?.service?.english == "Local")
        #expect(other?.destination == "唐木田")
        #expect(other?.destinationID == nil)
        #expect(other?.confidence(for: .destination) == 0.7)
    }

    @Test func carNumbersAndCountsAreNotPlatforms() {
        let row = BoardTextParser.parse(text: ["こだま 709号 7:56 名古屋 16両 自由席 1-3号車"]).rows.first
        #expect(row?.platform == nil)
        #expect(row?.trainNumber == 709)
    }

    @Test func viaStationIsNotTheDestination() {
        let row = BoardTextParser.parse(text: ["快速 8:20 品川経由 横浜行 5番線"]).rows.first
        #expect(row?.destinationID == "yokohama")
    }

    @Test func lineNamesAreNotTrainTypes() {
        // 中央線快速 is a line; the row's type is 各駅停車.
        let row = BoardTextParser.parse(text: ["中央・総武線各駅停車 8:30 千葉 3"]).rows.first
        #expect(row?.line == .chuoSobuLocal)
        #expect(row?.service == nil)
        #expect(row?.destinationID == "chiba")
    }

    @Test func expectedTimeGivesTheDelay() {
        let row = BoardTextParser.parse(text: ["のぞみ 9号 8:00 博多 15 見込 8:12"]).rows.first
        #expect(row?.time == clock(8, 0))
        #expect(row?.expectedTime == clock(8, 12))
        #expect(row?.status == .delayed(minutes: 12))
    }

    @Test func noticeAboutTheLineIsNotATrain() {
        let reading = BoardTextParser.parse(text: [
            "のぞみ 225号 7:33 新大阪 14",
            "東海道新幹線は大雨のため運転を見合わせています",
        ])
        #expect(reading.rows.count == 1)
        #expect(reading.rows[0].status == .unknown)
        #expect(reading.notices.first?.status == .suspended)
        #expect(reading.notices.first?.line == .tokaido)
    }
}

// MARK: - English boards

@Suite("Board reader — English boards")
struct BoardEnglishTests {
    @Test func tokyoShinkansenBoard() {
        let reading = BoardTextParser.parse(text: BoardFixtures.tokyoShinkansenEn)
        #expect(reading.stationID == "tokyo")
        #expect(!reading.isJapanese)
        #expect(reading.rows.count == 4)
        let nozomi = reading.rows[0]
        #expect(nozomi.service?.english == "Nozomi")
        #expect(nozomi.trainNumber == 225)
        #expect(nozomi.destinationID == "shin-osaka")
        #expect(nozomi.platform == 14)
        #expect(nozomi.line == .tokaido)
        #expect(reading.rows[1].line == .tohoku)
        #expect(reading.rows[2].status == .delayed(minutes: 5))
        #expect(reading.rows[2].platform == 16)
    }

    @Test func commuterBoardWithForAndDelay() {
        let reading = BoardTextParser.parse(text: BoardFixtures.shibuyaYamanoteEn)
        #expect(reading.stationID == "shibuya")
        #expect(reading.lines == [.yamanote])
        #expect(reading.rows.count == 3)
        #expect(reading.rows.allSatisfy { $0.service?.english == "Local" && $0.line == .yamanote })
        #expect(reading.rows[0].destinationID == "shinagawa")
        #expect(reading.rows[0].confidence(for: .destination) == 0.95)
        #expect(reading.rows[0].platform == 2)
        #expect(reading.rows[1].destinationID == "ikebukuro")
        #expect(reading.rows[1].status == .delayed(minutes: 10))
        #expect(reading.rows[1].platform == 1)
    }

    @Test func privateLineTypeAndUnknownDestination() {
        let row = BoardTextParser.parse(text: ["Rapid Ltd. Exp. 8:10 for Misakiguchi 1"]).rows.first
        #expect(row?.service?.english == "Rapid Limited Express")
        #expect(row?.destination == "Misakiguchi")
        #expect(row?.destinationID == nil)
        #expect(row?.platform == 1)
    }

    @Test func labelledTrackAndCancelled() {
        let row = BoardTextParser.parse(text: ["Special Rapid 9:12 Takao Track 7 Cancelled"]).rows.first
        #expect(row?.service?.english == "Special Rapid")
        #expect(row?.platform == 7)
        #expect(row?.confidence(for: .platform) == 0.95)
        #expect(row?.status == .cancelled)
    }

    @Test func plusMinutesAndExpectedTime() {
        let a = BoardTextParser.parse(text: ["Hikari 641 9:03 Shin-Osaka 17 +8"]).rows.first
        #expect(a?.status == .delayed(minutes: 8))
        #expect(a?.platform == 17)
        let b = BoardTextParser.parse(text: ["Kagayaki 503 9:24 Kanazawa 22 Exp 9:31"]).rows.first
        #expect(b?.status == .delayed(minutes: 7))
        #expect(b?.platform == 22)
        #expect(b?.line == .hokuriku)
    }
}

// MARK: - Noise, split rows, order

@Suite("Board reader — noise and order")
struct BoardRobustnessTests {
    @Test func noisyEnglishBoard() {
        let reading = BoardTextParser.parse(text: BoardFixtures.noisyEn)
        #expect(reading.rows.count == 2)
        let nozomi = reading.rows[0]
        #expect(nozomi.time == clock(7, 30))
        #expect(nozomi.confidence(for: .time) == 0.75)
        #expect(nozomi.service?.english == "Nozomi")
        #expect(nozomi.confidence(for: .service) == 0.75)
        #expect(nozomi.trainNumber == 215)
        #expect(nozomi.confidence(for: .trainNumber) == 0.75)
        #expect(nozomi.destinationID == "shin-osaka")
        #expect(nozomi.platform == 14)
        #expect(nozomi.confidence(for: .platform) == 0.75)
        // Repaired fields are flagged for checking.
        #expect(nozomi.weakFields.contains(.time))
        #expect(nozomi.weakFields.contains(.platform))

        let hikari = reading.rows[1]
        #expect(hikari.service?.english == "Hikari")
        #expect(hikari.trainNumber == 509)
        #expect(hikari.time == clock(10, 3))
        #expect(hikari.destinationID == "kyoto")
        #expect(hikari.platform == 15)
    }

    @Test func noisyJapaneseBoard() {
        let reading = BoardTextParser.parse(text: BoardFixtures.noisyJa)
        #expect(reading.rows.count == 2)
        #expect(reading.rows[0].time == clock(10, 5))
        #expect(reading.rows[0].platform == 14)
        #expect(reading.rows[0].confidence(for: .platform) == 0.75)
        #expect(reading.rows[0].trainNumber == 225)
        #expect(reading.rows[1].time == clock(10, 12))
        #expect(reading.rows[1].trainNumber == 509)
        #expect(reading.rows[1].status == .delayed(minutes: 7))
        #expect(reading.rows[1].destinationID == "kyoto")
    }

    @Test func rotatedRowOrderIsSortedByDeparture() {
        // A scrolling board photographed mid-scroll: the later trains are on top.
        let reading = BoardTextParser.parse(text: [
            "こだま 709号 7:56 名古屋 18",
            "ひかり 633号 7:42 岡山 16",
            "のぞみ 225号 7:33 新大阪 14",
            "はやぶさ 5号 7:36 新青森 21",
        ])
        #expect(reading.rows.map(\.trainNumber) == [225, 5, 633, 709])
    }

    @Test func midnightOrder() {
        let reading = BoardTextParser.parse(text: [
            "Local 0:10 for Shinagawa 2",
            "Local 23:45 for Shinagawa 2",
            "Local 23:58 for Ikebukuro 1",
        ])
        #expect(reading.rows.map(\.time) == [clock(23, 45), clock(23, 58), clock(0, 10)])
    }

    @Test func fragmentsWithBoxesInRandomOrder() {
        // Vision returns each column as its own observation, in no particular order, with a
        // little vertical jitter; rows are 0.06 high.
        func box(_ x: Double, _ y: Double) -> BoardBox { BoardBox(x: x, y: y, width: 0.15, height: 0.05) }
        let lines = [
            BoardOCRLine("14", box: box(0.8, 0.301)),
            BoardOCRLine("7:42", box: box(0.3, 0.402)),
            BoardOCRLine("のぞみ 225号", box: box(0.05, 0.30)),
            BoardOCRLine("岡山", box: box(0.55, 0.399)),
            BoardOCRLine("新大阪", box: box(0.55, 0.302)),
            BoardOCRLine("ひかり 633号", box: box(0.05, 0.40)),
            BoardOCRLine("7:33", box: box(0.3, 0.298)),
            BoardOCRLine("16", box: box(0.8, 0.401)),
        ]
        let rows = BoardTextParser.assembleRows(lines)
        #expect(rows.map(\.text) == ["のぞみ 225号 7:33 新大阪 14", "ひかり 633号 7:42 岡山 16"])
        let reading = BoardTextParser.parse(lines: lines)
        #expect(reading.rows.map(\.platform) == [14, 16])
        #expect(reading.rows.map(\.destinationID) == ["shin-osaka", "okayama"])
    }

    @Test func splitRowWithoutBoxesIsJoined() {
        let reading = BoardTextParser.parse(text: [
            "のぞみ 225号 7:33",
            "新大阪 14番線",
            "ひかり 633号 7:42",
            "岡山 16番線",
        ])
        #expect(reading.rows.count == 2)
        #expect(reading.rows[0].destinationID == "shin-osaka")
        #expect(reading.rows[0].platform == 14)
        #expect(reading.rows[1].destinationID == "okayama")
        #expect(reading.rows[1].platform == 16)
    }

    @Test func bilingualDuplicatesMerge() {
        let reading = BoardTextParser.parse(text: [
            "のぞみ 225号 7:33 新大阪 14",
            "NOZOMI 225 7:33 Shin-Osaka 14 Delayed 3 min",
        ])
        #expect(reading.rows.count == 1)
        #expect(reading.rows[0].status == .delayed(minutes: 3))
        #expect(reading.rows[0].platform == 14)
    }

    @Test func lowOCRConfidenceCapsFields() {
        let reading = BoardTextParser.parse(lines: [BoardOCRLine("のぞみ 225号 7:33 新大阪 14番線", confidence: 0.3)])
        #expect(reading.rows.first?.confidence(for: .platform) == 0.75)
        #expect(reading.rows.first?.weakFields.contains(.platform) == true)
    }
}

// MARK: - Golden set

@Suite("Board reader — golden set")
struct BoardGoldenSetTests {
    struct Expected {
        var row: String
        var time: BoardClock
        var service: String?
        var number: Int?
        var destinationID: String?
        var platform: Int?
        var status: BoardTrainStatus
    }

    static let cases: [Expected] = [
        Expected(row: "のぞみ 1号 6:00 博多 14", time: clock(6, 0), service: "Nozomi", number: 1,
                 destinationID: "hakata", platform: 14, status: .unknown),
        Expected(row: "やまびこ 51号 6:04 仙台 20 定刻", time: clock(6, 4), service: "Yamabiko", number: 51,
                 destinationID: "sendai", platform: 20, status: .onTime),
        Expected(row: "かがやき 501号 6:16 金沢 23 10分遅れ", time: clock(6, 16), service: "Kagayaki", number: 501,
                 destinationID: "kanazawa", platform: 23, status: .delayed(minutes: 10)),
        Expected(row: "とき 301号 6:08 新潟 22", time: clock(6, 8), service: "Toki", number: 301,
                 destinationID: "niigata", platform: 22, status: .unknown),
        Expected(row: "こまち 1号 6:32 秋田 22 運休", time: clock(6, 32), service: "Komachi", number: 1,
                 destinationID: "akita", platform: 22, status: .cancelled),
        Expected(row: "MIZUHO 601 6:00 Kagoshima-Chuo 11", time: clock(6, 0), service: "Mizuho", number: 601,
                 destinationID: "kagoshima-chuo", platform: 11, status: .unknown),
        Expected(row: "Sakura No. 541 7:05 Kumamoto Track 12", time: clock(7, 5), service: "Sakura", number: 541,
                 destinationID: "kumamoto", platform: 12, status: .unknown),
        Expected(row: "TSUBASA 123 7:12 Yamagata 23 Suspended", time: clock(7, 12), service: "Tsubasa", number: 123,
                 destinationID: "yamagata", platform: 23, status: .suspended),
        Expected(row: "快速 7:41 大船行 3番線", time: clock(7, 41), service: "Rapid", number: nil,
                 destinationID: "ofuna", platform: 3, status: .unknown),
        Expected(row: "通勤快速 7:50 高尾 7 遅れ", time: clock(7, 50), service: "Commuter Rapid", number: nil,
                 destinationID: "takao", platform: 7, status: .delayed(minutes: nil)),
        Expected(row: "Commuter Rapid 7:52 for Ome 6", time: clock(7, 52), service: "Commuter Rapid", number: nil,
                 destinationID: nil, platform: 6, status: .unknown),
        Expected(row: "特急 8:00 小田原 1 定刻", time: clock(8, 0), service: "Limited Express", number: nil,
                 destinationID: "odawara", platform: 1, status: .onTime),
        Expected(row: "Semi Express 8:14 for Chiba Platform 4", time: clock(8, 14), service: "Semi Express", number: nil,
                 destinationID: "chiba", platform: 4, status: .unknown),
        Expected(row: "N0ZOMI 22l 8:2O Shin-0saka l7", time: clock(8, 20), service: "Nozomi", number: 221,
                 destinationID: "shin-osaka", platform: 17, status: .unknown),
        Expected(row: "はやぶさ 1O号 8:2O 新函館北斗 2l 遅れ l5分", time: clock(8, 20), service: "Hayabusa", number: 10,
                 destinationID: "shin-hakodate-hokuto", platform: 21, status: .delayed(minutes: 15)),
    ]

    @Test func everyFieldOfEveryRow() {
        var misses: [String] = []
        for expected in Self.cases {
            guard let row = BoardTextParser.parse(text: [expected.row]).rows.first else {
                misses.append("no row: \(expected.row)")
                continue
            }
            if row.time != expected.time { misses.append("time: \(expected.row)") }
            if row.service?.english != expected.service { misses.append("service \(row.service?.english ?? "nil"): \(expected.row)") }
            if row.trainNumber != expected.number { misses.append("number \(row.trainNumber ?? -1): \(expected.row)") }
            if expected.destinationID != nil, row.destinationID != expected.destinationID {
                misses.append("destination \(row.destinationID ?? "nil"): \(expected.row)")
            }
            if row.platform != expected.platform { misses.append("platform \(row.platform ?? -1): \(expected.row)") }
            if row.status != expected.status { misses.append("status \(row.status): \(expected.row)") }
        }
        #expect(misses.isEmpty, "\(misses)")
    }
}

// MARK: - Matcher

@Suite("Board reader — your train")
struct BoardMatcherTests {
    @Test func plannedTrainByTime() throws {
        let reading = BoardTextParser.parse(text: BoardFixtures.tokyoShinkansenJa)
        let trip = plan(.tokaido, from: "Tokyo", to: "Shin-Osaka", departs: 7, 33)
        let match = try #require(BoardMatcher.yourTrain(in: reading, plan: trip, now: at(7, 20), calendar: jst))
        #expect(match.reason == .plannedTrain)
        #expect(reading.rows[match.rowIndex].trainNumber == 225)
        #expect(match.minutesUntil == 13)
    }

    @Test func nextTrainToTheDestination() throws {
        let reading = BoardTextParser.parse(text: BoardFixtures.tokyoShinkansenJa)
        // No 7:30 on the board: the next train that goes to Okayama.
        let trip = plan(.tokaido, from: "Tokyo", to: "Okayama", departs: 7, 30)
        let match = try #require(BoardMatcher.yourTrain(in: reading, plan: trip, now: at(7, 25), calendar: jst))
        #expect(match.reason == .towardDestination(exact: true))
        #expect(reading.rows[match.rowIndex].trainNumber == 633)
    }

    @Test func beyondTheDestinationOnTheSameLine() throws {
        let reading = BoardTextParser.parse(text: BoardFixtures.tokyoShinkansenJa)
        let trip = plan(.tokaido, from: "Tokyo", to: "Kyoto", departs: 7, 0)
        let match = try #require(BoardMatcher.yourTrain(in: reading, plan: trip, now: at(7, 25), calendar: jst))
        #expect(match.reason == .towardDestination(exact: false))
        #expect(reading.rows[match.rowIndex].trainNumber == 225)
    }

    @Test func noPlanMeansNextDepartureAndSkipsGoneTrains() throws {
        let reading = BoardTextParser.parse(text: BoardFixtures.tokyoShinkansenJa)
        let match = try #require(BoardMatcher.yourTrain(in: reading, plan: nil, now: at(7, 35), calendar: jst))
        #expect(match.reason == .nextDeparture)
        #expect(reading.rows[match.rowIndex].trainNumber == 5)
    }

    @Test func aDelayedTrainStillCounts() throws {
        let reading = BoardTextParser.parse(text: ["のぞみ 225号 7:33 新大阪 14 10分遅れ", "のぞみ 227号 7:50 新大阪 15"])
        let match = try #require(BoardMatcher.yourTrain(in: reading, plan: nil, now: at(7, 38), calendar: jst))
        #expect(reading.rows[match.rowIndex].trainNumber == 225)
        #expect(match.minutesUntil == 5)
    }

    @Test func cancelledTrainIsSkipped() throws {
        let reading = BoardTextParser.parse(text: ["Local 8:03 for Shinagawa 2 Cancelled", "Local 8:08 for Shinagawa 2"])
        let match = try #require(BoardMatcher.yourTrain(in: reading, plan: nil, now: at(8, 0), calendar: jst))
        #expect(reading.rows[match.rowIndex].time == clock(8, 8))
    }

    @Test func oppositeDirectionIsNotYourTrain() {
        let reading = BoardTextParser.parse(text: ["Local 8:03 for Ikebukuro 1"], context: BoardContext(stationID: "shibuya"))
        let trip = plan(.yamanote, from: "Shibuya", to: "Shinagawa", departs: 8, 3)
        let match = BoardMatcher.yourTrain(in: reading, plan: trip, now: at(8, 0), calendar: jst)
        #expect(match?.reason == .nextDeparture)
    }
}

// MARK: - Model fill

@Suite("Board reader — model fill and evidence")
struct BoardFusionTests {
    @Test func candidatesComeFromTheText() {
        let c = BoardCandidates.extract("のぞみ 225号 7:33 新大阪 14 5分遅れ")
        #expect(c.times == ["7:33"])
        #expect(c.services == ["Nozomi"])
        #expect(c.trainNumbers.contains(225))
        #expect(c.platforms.contains(14))
        #expect(c.delays.contains(5))
        #expect(c.stations.contains("Shin-Ōsaka"))
        #expect(BoardCandidates.extract("Local 8:03 for Shinagawa 2").delays.isEmpty)
    }

    @Test func supportedValuesFillWeakFields() {
        // Platform without a heading: a bare number, low confidence.
        var row = BoardTextParser.parse(text: ["のぞみ 225号 7:33 新大阪 14"]).rows[0]
        #expect(row.confidence(for: .platform) == 0.5)
        row = BoardFieldFusion.merge(row: row, llm: BoardLLMFields(platform: 14))
        #expect(row.platform == 14)
        #expect(row.confidence(for: .platform) == BoardFieldFusion.modelConfidence)
    }

    @Test func adversarialValuesAreRejected() {
        let original = BoardTextParser.parse(text: ["のぞみ 225号 7:33 新大阪 14"]).rows[0]
        let attacks = [
            BoardLLMFields(platform: 15),                 // not on the board
            BoardLLMFields(platform: 33),                 // the minute of the time
            BoardLLMFields(platform: 7),                  // the hour
            BoardLLMFields(service: "Hikari"),            // another service
            BoardLLMFields(trainNumber: 999),
            BoardLLMFields(destination: "Hakata"),
            BoardLLMFields(time: "7:35"),
            BoardLLMFields(delayMinutes: 14),             // a number in the text, but no delay word
            BoardLLMFields(service: "unknown", destination: "unknown"),
        ]
        var accepted: [String] = []
        for attack in attacks {
            var weakened = original
            for field in BoardField.allCases { weakened.confidence[field] = 0.3 }
            let merged = BoardFieldFusion.merge(row: weakened, llm: attack)
            if merged.platform != original.platform || merged.service != original.service
                || merged.trainNumber != original.trainNumber || merged.destinationID != original.destinationID
                || merged.time != original.time || merged.status != original.status {
                accepted.append("\(attack)")
            }
        }
        #expect(accepted.isEmpty, "\(accepted)")
    }

    @Test func strongFieldsAlwaysWin() {
        let row = BoardTextParser.parse(text: ["列車名 発車時刻 行先 番線", "のぞみ 225号 7:33 新大阪 14 / 16"]).rows[0]
        let merged = BoardFieldFusion.merge(row: row, llm: BoardLLMFields(trainNumber: 16))
        #expect(merged.trainNumber == 225)
    }

    @Test func delayNeedsADelayWord() {
        var row = BoardTextParser.parse(text: ["Hikari 641 9:03 Shin-Osaka 17 delay 6"]).rows[0]
        row.confidence[.status] = 0.3
        let merged = BoardFieldFusion.merge(row: row, llm: BoardLLMFields(delayMinutes: 6))
        #expect(merged.status == .delayed(minutes: 6))
    }

    @Test func promptListsTheRowFirst() {
        let prompt = BoardLLMPrompt.prompt(row: "のぞみ 225号 7:33", context: ["列車名 発車時刻", "のぞみ 225号 7:33"])
        #expect(prompt.hasPrefix("Row to read:\nのぞみ 225号 7:33"))
        #expect(prompt.contains("1. 列車名 発車時刻"))
        #expect(!prompt.contains("2. "))
    }
}

// MARK: - Cross-check

@Suite("Board reader — cross-check")
struct BoardCrossCheckTests {
    private var row: BoardRow { BoardTextParser.parse(text: ["のぞみ 225号 7:33 新大阪 14 5分遅れ"], context: BoardContext(stationID: "tokyo")).rows[0] }

    @Test func boardDelayWhileFeedNormal() {
        let now = at(7, 20)
        let checks = BoardCrossCheck.evaluate(row: row, status: status(.tokaido, .normal, fetched: now), plan: nil, now: now)
        #expect(checks == [.boardShowsDelay(minutes: 5)])
    }

    @Test func feedAgreesWithinFiveMinutes() {
        let now = at(7, 20)
        let checks = BoardCrossCheck.evaluate(row: row, status: status(.tokaido, .delayed, 8, fetched: now), plan: nil, now: now)
        #expect(checks == [.feedAgrees])
        let far = BoardCrossCheck.evaluate(row: row, status: status(.tokaido, .delayed, 25, fetched: now), plan: nil, now: now)
        #expect(far == [.delayDiffers(board: 5, feed: 25)])
    }

    @Test func staleOrMissingFeed() {
        let now = at(7, 20)
        #expect(BoardCrossCheck.evaluate(row: row, status: status(.tokaido, .normal, fetched: at(7, 0)), plan: nil, now: now) == [.feedStale])
        #expect(BoardCrossCheck.evaluate(row: row, status: nil, plan: nil, now: now) == [.noFeed])
    }

    @Test func suspensions() {
        let now = at(7, 20)
        #expect(BoardCrossCheck.evaluate(row: row, status: status(.tokaido, .suspended, fetched: now), plan: nil, now: now) == [.feedSuspended])
        var stopped = row
        stopped.status = .suspended
        #expect(BoardCrossCheck.evaluate(row: stopped, status: status(.tokaido, .normal, fetched: now), plan: nil, now: now) == [.boardStopped])
    }

    @Test func planAndPinDifferences() {
        let now = at(7, 20)
        let trip = plan(.tohoku, from: "Tokyo", to: "Sendai", departs: 7, 36)
        let checks = BoardCrossCheck.evaluate(row: row, status: nil, plan: trip, pinnedPlatform: 15, now: now)
        #expect(checks.contains(.otherLine(board: .tokaido, plan: .tohoku)))
        #expect(checks.contains(.differentTrain(planned: clock(7, 36), board: clock(7, 33))))
        #expect(checks.contains(.platformChanged(from: 15, to: 14)))
    }
}

// MARK: - Card text and hand-offs

@Suite("Board reader — card and hand-offs")
struct BoardCardTests {
    @Test func summaryInBothLanguages() {
        let row = BoardTextParser.parse(text: ["のぞみ 225号 7:33 新大阪 14 3分遅れ"]).rows[0]
        #expect(BoardCardText.summary(row, japanese: false) == "Platform 14, Nozomi 225 to Shin-Ōsaka, 3 min late")
        #expect(BoardCardText.summary(row, japanese: true) == "14番線 のぞみ225号 新大阪行き 3分遅れ")
        #expect(BoardCardText.groundedSummary(row, japanese: false) == BoardCardText.summary(row, japanese: false))
        #expect(BoardCardText.groundedSummary(row, japanese: true) == BoardCardText.summary(row, japanese: true))
    }

    @Test func computedDelayIsGrounded() {
        let row = BoardTextParser.parse(text: ["Kagayaki 503 9:24 Kanazawa 22 Exp 9:31"]).rows[0]
        #expect(BoardCardText.groundedSummary(row, japanese: false) == "Platform 22, Kagayaki 503 to Kanazawa, 7 min late")
    }

    @Test func suspendedIsAllowedOnlyWhenTheBoardSaysSo() {
        let row = BoardTextParser.parse(text: ["TSUBASA 123 7:12 Yamagata 23 Suspended"]).rows[0]
        #expect(BoardCardText.groundedSummary(row, japanese: false).contains("suspended"))
    }

    @Test func aNumberNotOnTheBoardFallsBack() {
        var row = BoardTextParser.parse(text: ["のぞみ 225号 7:33 新大阪 14"]).rows[0]
        row.platform = 99
        #expect(BoardCardText.groundedSummary(row, japanese: false) == "Check the board")
    }

    @Test func pinIsForToday() {
        let row = BoardTextParser.parse(text: ["のぞみ 225号 7:33 新大阪 14"]).rows[0]
        let id = UUID()
        let pin = BoardPin.make(planID: id, row: row, now: at(7, 20), calendar: jst)
        #expect(pin.trainLabel == "Nozomi 225")
        #expect(pin.platform == 14)
        #expect(pin.departure == "7:33")
        #expect(pin.isFor(at(23, 0), calendar: jst))
        #expect(!pin.isFor(at(7, 20).addingTimeInterval(86_400), calendar: jst))
    }

    @Test func napHandOffToThePlansStop() throws {
        let reading = BoardTextParser.parse(text: BoardFixtures.tokyoShinkansenJa)
        let trip = plan(.tokaido, from: "Tokyo", to: "Kyoto", departs: 7, 33)
        let nozomi = try #require(BoardNapHandoff.make(row: reading.rows[0], boardStationID: reading.stationID, plan: trip))
        #expect(nozomi.line == .tokaido)
        #expect(nozomi.fromID == "tokyo")
        #expect(nozomi.toID == "kyoto")
        #expect(!nozomi.allStations)

        let kodama = try #require(BoardNapHandoff.make(row: reading.rows[3], boardStationID: reading.stationID, plan: nil))
        #expect(kodama.toID == "nagoya")
        #expect(kodama.allStations)
    }

    @Test func noNapWithoutATimetable() {
        let row = BoardTextParser.parse(text: ["Local 8:03 for Shinagawa 2"], context: BoardContext(stationID: "shibuya")).rows[0]
        // Yamanote has a nap timetable; a line without one gives nil.
        #expect(BoardNapHandoff.make(row: row, boardStationID: "shibuya", plan: nil)?.toID == "shinagawa")
        let metro = BoardTextParser.parse(text: ["銀座線 8:03 浅草行 1番線"]).rows[0]
        #expect(BoardNapHandoff.make(row: metro, boardStationID: "shibuya", plan: nil) == nil)
    }
}
