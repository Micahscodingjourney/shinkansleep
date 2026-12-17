//
//  StationCatalogTests.swift
//  ShinkansleepTests
//
//  The station catalog and the station picker's autocomplete.
//

import Foundation
import Testing
@testable import Shinkansleep

private func top(_ query: String) -> String? { StationCatalog.search(query).first?.id }
private func ids(_ query: String, limit: Int = 8) -> [String] { StationCatalog.search(query, limit: limit).map(\.id) }

@Suite("Station catalog — data")
struct StationCatalogDataTests {
    @Test func hasEveryStation() {
        let count = StationCatalog.all.count
        // 119 Shinkansen stations + 326 Tokyo-area commuter stations.
        #expect(count == 445)
    }

    @Test func idsAreUnique() {
        let unique = Set(StationCatalog.all.map(\.id))
        #expect(unique.count == StationCatalog.all.count)
    }

    @Test func everyStationHasNamesAndALine() {
        let broken = StationCatalog.all.filter {
            $0.nameEn.isEmpty || $0.nameJa.isEmpty || $0.kana.isEmpty || $0.lines.isEmpty
        }
        #expect(broken.isEmpty)
    }

    @Test func everyLineHasStations() {
        let empty = ShinkansenLine.allCases.filter { StationCatalog.stations(on: $0).count < 4 }
        #expect(empty.isEmpty)
    }

    @Test func orderMatchesLinePosition() {
        for line in ShinkansenLine.allCases {
            let stations = StationCatalog.stations(on: line)
            let orders = stations.map { $0.order[line] ?? -1 }
            #expect(orders == Array(0..<stations.count), "\(line)")
        }
    }

    @Test func tokaidoRunsTokyoToShinOsaka() {
        let names = StationCatalog.stations(on: .tokaido).map(\.id)
        #expect(names.first == "tokyo")
        #expect(names.last == "shin-osaka")
        #expect(names.count == 17)
        let nagoya = names.firstIndex(of: "nagoya") ?? -1
        let kyoto = names.firstIndex(of: "kyoto") ?? -1
        #expect(nagoya < kyoto)
    }

    @Test func lineLengths() {
        #expect(StationCatalog.stations(on: .sanyo).count == 19)
        #expect(StationCatalog.stations(on: .kyushu).count == 12)
        #expect(StationCatalog.stations(on: .nishiKyushu).count == 5)
        #expect(StationCatalog.stations(on: .tohoku).count == 23)
        #expect(StationCatalog.stations(on: .hokkaido).count == 4)
        // Through stops (Tokyo, Ueno, Ōmiya) + Fukushima–Shinjō.
        #expect(StationCatalog.stations(on: .yamagata).count == 14)
        // Hokuriku runs through Tsuruga.
        #expect(StationCatalog.stations(on: .hokuriku).last?.id == "tsuruga")
        #expect(StationCatalog.stations(on: .joetsu).last?.id == "niigata")
        #expect(StationCatalog.stations(on: .akita).last?.id == "akita")
        #expect(StationCatalog.stations(on: .hokkaido).last?.id == "shin-hakodate-hokuto")
    }

    @Test func hubsServeSeveralLines() {
        let tokyo = StationCatalog.station(id: "tokyo")
        #expect(tokyo?.lines.first == .tokaido)
        #expect(tokyo?.lines.contains(.tohoku) == true)
        #expect(tokyo?.lines.contains(.hokuriku) == true)
        #expect(tokyo?.lines.contains(.hokkaido) == false)
        let shinOsaka = StationCatalog.station(id: "shin-osaka")
        #expect(shinOsaka?.lines == [.tokaido, .sanyo])
        let hakata = StationCatalog.station(id: "hakata")
        #expect(hakata?.lines == [.sanyo, .kyushu])
        let takasaki = StationCatalog.station(id: "takasaki")
        #expect(takasaki?.lines.prefix(2) == [.hokuriku, .joetsu])
        #expect(takasaki?.lines.contains(.takasaki) == true)
        let morioka = StationCatalog.station(id: "morioka")
        #expect(morioka?.lines == [.tohoku, .akita])
    }

    @Test func ownTrackVersusThroughStops() {
        let ueno = StationCatalog.station(id: "ueno")
        #expect(ueno?.isOnOwnTrack(of: .tohoku) == true)
        #expect(ueno?.isOnOwnTrack(of: .akita) == false)
        #expect(ueno?.lines.contains(.akita) == true)
    }

    @Test func namesUseMacrons() {
        #expect(StationCatalog.station(id: "shin-osaka")?.nameEn == "Shin-Ōsaka")
        #expect(StationCatalog.station(id: "shin-osaka")?.nameJa == "新大阪")
        #expect(StationCatalog.station(id: "shin-osaka")?.kana == "しんおおさか")
        #expect(StationCatalog.station(id: "koriyama")?.nameEn == "Kōriyama")
    }

    @Test func codableRoundTrip() throws {
        let station = try #require(StationCatalog.station(id: "sendai"))
        let data = try JSONEncoder().encode(station)
        let decoded = try JSONDecoder().decode(ShinkansenStation.self, from: data)
        #expect(decoded == station)
    }
}

@Suite("Station catalog — search")
struct StationSearchTests {
    @Test func englishWithOrWithoutMacronsHyphensCase() {
        #expect(top("shin osaka") == "shin-osaka")
        #expect(top("shinosaka") == "shin-osaka")
        #expect(top("Shin-Osaka") == "shin-osaka")
        #expect(top("Shin-Ōsaka") == "shin-osaka")
        #expect(top("SHIN OSAKA") == "shin-osaka")
        #expect(top("kyoto") == "kyoto")
        #expect(top("Kyōto") == "kyoto")
        #expect(top("kagoshima chuo") == "kagoshima-chuo")
        #expect(top("Kagoshima-Chuo") == "kagoshima-chuo")
    }

    @Test func longVowelSpellings() {
        #expect(top("toukyou") == "tokyo")
        #expect(top("oomiya") == "omiya")
        #expect(top("Ohmiya") == "omiya")
        #expect(top("kooriyama") == "koriyama")
    }

    @Test func romajiPrefixes() {
        #expect(top("send") == "sendai")
        #expect(top("sen") == "sendai")
        #expect(top("kana") == "kanazawa")
        #expect(top("hak") == "hakata")
        #expect(top("nii") == "niigata")
        #expect(top("shin yoko") == "shin-yokohama")
    }

    @Test func wordPrefixFindsSecondWord() {
        #expect(top("osaka") == "shin-osaka")
        #expect(top("hakodate") == "shin-hakodate-hokuto")
        #expect(ids("yokohama").contains("shin-yokohama"))
        #expect(top("hakodate") == "shin-hakodate-hokuto")
    }

    @Test func prefixBeatsWordPrefixBeatsSubstring() {
        let results = ids("aki")
        #expect(results.prefix(2).contains("akita"))
        #expect(results.prefix(2).contains("akihabara"))
        let kobe = ids("kobe")
        #expect(kobe.first == "shin-kobe")
    }

    @Test func kanji() {
        #expect(top("仙台") == "sendai")
        #expect(top("新大阪") == "shin-osaka")
        #expect(top("東京") == "tokyo")
        #expect(top("博多") == "hakata")
        #expect(top("金沢") == "kanazawa")
        #expect(top("新大阪駅") == "shin-osaka")
        #expect(top("鹿児島") == "kagoshima-chuo")
    }

    @Test func hiraganaAndKatakana() {
        #expect(top("せんだい") == "sendai")
        #expect(top("センダイ") == "sendai")
        #expect(top("しんおおさか") == "shin-osaka")
        #expect(top("ハカタ") == "hakata")
        #expect(top("かなざ") == "kanazawa")
        #expect(top("ガーラ") == "gala-yuzawa")
    }

    @Test func fullWidthInput() {
        #expect(top("ｓｅｎｄａｉ") == "sendai")
        #expect(top("ＳＨＩＮ－ＯＳＡＫＡ") == "shin-osaka")
        #expect(top("　東京　") == "tokyo")
    }

    @Test func typos() {
        #expect(top("sendia") == "sendai")
        #expect(top("kanazwa") == "kanazawa")
        #expect(top("niigta") == "niigata")
        #expect(top("nagoyaa") == "nagoya")
        #expect(top("tokio") == "tokyo")
        #expect(top("hirosima") == "hiroshima")
    }

    @Test func shortTyposAreNotFuzzy() {
        let results = ids("xyz")
        #expect(results.isEmpty)
    }

    @Test func homonymsRankMajorFirst() {
        let results = ids("sendai")
        #expect(results.first == "sendai")
        #expect(results.contains("sendai-kagoshima"))
        let kana = ids("せんだい")
        #expect(kana.first == "sendai")
    }

    @Test func stationSuffixIsIgnored() {
        #expect(top("kyoto station") == "kyoto")
        #expect(top("Nagoya eki") == "nagoya")
    }

    @Test func emptyQueryGivesPopularStations() {
        let results = StationCatalog.search("", limit: 5)
        #expect(results.count == 5)
        #expect(results.first?.id == "tokyo")
        let allMajor = results.allSatisfy(\.isMajor)
        #expect(allMajor)
    }

    @Test func limitIsRespected() {
        let results = StationCatalog.search("shin", limit: 3)
        #expect(results.count == 3)
        let none = StationCatalog.search("tokyo", limit: 0)
        #expect(none.isEmpty)
    }

    @Test func matchKinds() throws {
        let sendai = try #require(StationCatalog.station(id: "sendai"))
        #expect(StationCatalog.matchKind("Sendai", sendai) == .exact)
        #expect(StationCatalog.matchKind("Sen", sendai) == .prefix)
        #expect(StationCatalog.matchKind("ndai", sendai) == .substring)
        #expect(StationCatalog.matchKind("sendia", sendai) == .fuzzy)
        #expect(StationCatalog.matchKind("Osaka", sendai) == nil)
    }
}

@Suite("Station catalog — match free text")
struct StationMatchTests {
    @Test func resolvesOldPlanStrings() {
        #expect(StationCatalog.match(name: "Sendai")?.id == "sendai")
        #expect(StationCatalog.match(name: "Shinagawa")?.id == "shinagawa")
        #expect(StationCatalog.match(name: " shin-osaka ")?.id == "shin-osaka")
        #expect(StationCatalog.match(name: "東京")?.id == "tokyo")
        #expect(StationCatalog.match(name: "Kagoshima-Chuo")?.id == "kagoshima-chuo")
        #expect(StationCatalog.match(name: "Sendai (Kagoshima)")?.id == "sendai-kagoshima")
        #expect(StationCatalog.match(name: "Kanazwa")?.id == "kanazawa")
        #expect(StationCatalog.match(name: "代々木")?.id == "yoyogi")
        #expect(StationCatalog.match(name: "代々木上原駅")?.id == "yoyogi-uehara")
    }

    @Test func rejectsPartialOrUnknownText() {
        #expect(StationCatalog.match(name: "") == nil)
        #expect(StationCatalog.match(name: "Sen") == nil)
        #expect(StationCatalog.match(name: "My house") == nil)
        #expect(StationCatalog.match(name: "Disneyland") == nil)
    }

    @Test func everyTicketParserStationResolves() {
        let unresolved = TicketTextParser.stations.filter { StationCatalog.match(name: $0.english) == nil }
        #expect(unresolved.isEmpty)
        let unresolvedJa = TicketTextParser.stations.filter { StationCatalog.match(name: $0.japanese) == nil }
        #expect(unresolvedJa.isEmpty)
    }

    @Test func everyCatalogNameResolvesToItself() {
        let wrong = StationCatalog.all.filter { StationCatalog.match(name: $0.nameEn)?.id != $0.id }
        #expect(wrong.isEmpty)
        let wrongJa = StationCatalog.all.filter { StationCatalog.match(name: $0.nameJa)?.id != $0.id }
        #expect(wrongJa.isEmpty)
    }
}

@Suite("Station catalog — Tokyo commuter lines")
struct StationCatalogCommuterTests {
    @Test func tokyoAreaStationsAreSearchable() {
        #expect(top("yokohama") == "yokohama")
        #expect(top("shibuya") == "shibuya")
        #expect(top("渋谷") == "shibuya")
        #expect(top("ikebukuro") == "ikebukuro")
        #expect(top("musashi kosugi") == "musashi-kosugi")
        #expect(top("じゆうがおか") == "jiyugaoka")
        #expect(StationCatalog.match(name: "Shibuya")?.id == "shibuya")
    }

    @Test func commuterLinesServeTheirStations() {
        let yokohama = StationCatalog.station(id: "yokohama")
        for line: ShinkansenLine in [.tokaidoLine, .keihinTohoku, .yokosuka, .shonanShinjuku, .tokyuToyoko, .keikyuMain] {
            #expect(yokohama?.lines.contains(line) == true, "\(line)")
        }
        let shibuya = StationCatalog.station(id: "shibuya")
        #expect(shibuya?.lines.contains(.yamanote) == true)
        #expect(shibuya?.lines.contains(.metroGinza) == true)
        #expect(StationCatalog.stations(on: .yamanote).count == 30)
        #expect(StationCatalog.stations(on: .metroGinza).first?.id == "shibuya")
        #expect(StationCatalog.stations(on: .metroGinza).last?.id == "asakusa")
    }

    @Test func shinkansenStationsKeepShinkansenFirst() {
        #expect(StationCatalog.station(id: "tokyo")?.lines.first == .tokaido)
        #expect(StationCatalog.station(id: "omiya")?.lines.first == .tohoku)
        #expect(StationCatalog.station(id: "shin-yokohama")?.lines.first == .tokaido)
    }
}

@Suite("TrainPlan — arrival station")
struct TrainPlanArrivalTests {
    @Test func oldSavedPlansStillDecode() throws {
        let json = """
        {"id":"5A3E0F3C-0000-4000-8000-000000000001","label":"Commute","line":"tohoku",
         "departureStation":"Sendai","departureTime":{"hour":7,"minute":5},"weekdays":[2,3],
         "normalWakeTime":{"hour":6,"minute":0},"prepMinutes":45,"maxExtraSleepMinutes":30,"isEnabled":true}
        """
        let plan = try JSONDecoder().decode(TrainPlan.self, from: Data(json.utf8))
        #expect(plan.arrivalStation == nil)
        #expect(plan.departureStation == "Sendai")
        #expect(plan.line == .tohoku)
    }

    @Test func arrivalRoundTrips() throws {
        var plan = TrainPlan.sample()
        plan.arrivalStation = "Tokyo"
        let data = try JSONEncoder().encode(plan)
        let decoded = try JSONDecoder().decode(TrainPlan.self, from: data)
        #expect(decoded == plan)
        #expect(decoded.arrivalStation == "Tokyo")
    }

    @Test func memberwiseInitDefaultsToNoArrival() {
        let plan = TrainPlan.sample()
        #expect(plan.arrivalStation == nil)
    }

    @Test func routeNeedsBothStations() {
        var plan = TrainPlan.sample()
        #expect(!plan.hasRoute)
        plan.arrivalStation = "   "
        #expect(!plan.hasRoute)
        plan.arrivalStation = "Tokyo"
        #expect(plan.hasRoute)
        plan.departureStation = " "
        #expect(!plan.hasRoute)
    }
}
