//
//  LineSuggesterTests.swift
//  ShinkansleepTests
//
//  Line suggestions for common commutes and trips.
//

import Foundation
import Testing
@testable import Shinkansleep

private func station(_ id: String) -> ShinkansenStation {
    guard let station = StationCatalog.station(id: id) else {
        Issue.record("no station \(id)")
        return StationCatalog.all[0]
    }
    return station
}

private func best(_ from: String, _ to: String? = nil, at hour: Int? = nil) -> LineSuggestion? {
    let departure = hour.map { DateComponents(hour: $0, minute: 0) }
    return LineSuggester.suggest(from: station(from), to: to.map(station), departure: departure).first
}

private func all(_ from: String, _ to: String? = nil) -> [LineSuggestion] {
    LineSuggester.suggest(from: station(from), to: to.map(station), departure: nil)
}

@Suite("Line suggester — common trips")
struct LineSuggesterTripTests {
    @Test func commonCommutes() {
        #expect(best("shinagawa", "shin-osaka")?.line == .tokaido)
        #expect(best("tokyo", "sendai")?.line == .tohoku)
        #expect(best("tokyo", "kanazawa")?.line == .hokuriku)
        #expect(best("tokyo", "niigata")?.line == .joetsu)
        #expect(best("hakata", "kagoshima-chuo")?.line == .kyushu)
        #expect(best("omiya", "akita")?.line == .akita)
        #expect(best("shin-osaka", "hakata")?.line == .sanyo)
        #expect(best("takeo-onsen", "nagasaki")?.line == .nishiKyushu)
    }

    @Test func moreTrips() {
        #expect(best("tokyo", "yamagata")?.line == .yamagata)
        #expect(best("ueno", "nagano")?.line == .hokuriku)
        #expect(best("tokyo", "takasaki")?.line == .hokuriku || best("tokyo", "takasaki")?.line == .joetsu)
        #expect(best("sendai", "tokyo")?.line == .tohoku)
        #expect(best("kyoto", "nagoya")?.line == .tokaido)
        #expect(best("kumamoto", "hakata")?.line == .kyushu)
        #expect(best("shin-aomori", "shin-hakodate-hokuto")?.line == .hokkaido)
        #expect(best("takasaki", "kanazawa")?.line == .hokuriku)
        #expect(best("nagasaki", "isahaya")?.line == .nishiKyushu)
    }

    @Test func directTripIsConfident() {
        let suggestion = best("shinagawa", "shin-osaka")
        #expect((suggestion?.confidence ?? 0) >= 0.9)
        #expect(suggestion?.typicalTrains == ["Nozomi", "Hikari", "Kodama"])
        #expect(suggestion?.reason.contains("Shin-Ōsaka") == true)
    }

    @Test func alternativesWhenSeveralLinesFit() {
        let suggestions = all("tokyo", "sendai")
        #expect(suggestions.first?.line == .tohoku)
        #expect(suggestions.contains { $0.line == .akita })
        let first = suggestions.first?.confidence ?? 0
        let rest = suggestions.dropFirst().map(\.confidence).max() ?? 0
        #expect(first > rest)
    }

    @Test func sameStationActsLikeNoDestination() {
        let suggestion = best("sendai", "sendai")
        #expect(suggestion?.line == .tohoku)
    }
}

@Suite("Line suggester — crossing lines")
struct LineSuggesterTransferTests {
    @Test func throughRunningNozomiFollowsFirstLeg() {
        let suggestion = best("tokyo", "hiroshima")
        #expect(suggestion?.line == .tokaido)
        #expect(suggestion?.transferStation?.id == "shin-osaka")
        #expect(suggestion?.reason.contains("Nozomi") == true)
        #expect(suggestion?.reason.contains("alarm") == true)
    }

    @Test func sanyoIntoKyushu() {
        #expect(best("hiroshima", "kumamoto")?.line == .sanyo)
        #expect(best("kagoshima-chuo", "okayama")?.line == .kyushu)
        #expect(best("hiroshima", "kumamoto")?.transferStation?.id == "hakata")
    }

    @Test func tohokuIntoHokkaido() {
        let suggestion = best("tokyo", "shin-hakodate-hokuto")
        #expect(suggestion?.line == .tohoku)
        #expect(suggestion?.transferStation?.id == "shin-aomori")
        #expect(best("shin-hakodate-hokuto", "sendai")?.line == .hokkaido)
    }

    @Test func miniShinkansenJunctions() {
        let yamagata = best("utsunomiya", "yamagata")
        #expect(yamagata?.line == .tohoku)
        #expect(yamagata?.transferStation?.id == "fukushima")
        let alternatives = all("utsunomiya", "yamagata")
        #expect(alternatives.contains { $0.line == .yamagata })
        let akita = best("hachinohe", "akita")
        #expect(akita?.line == .tohoku)
        #expect(akita?.transferStation?.id == "morioka")
    }

    @Test func changeAtOmiyaOrTakasaki() {
        let niigata = best("sendai", "niigata")
        #expect(niigata?.line == .tohoku)
        #expect(niigata?.transferStation?.id == "omiya")
        let kanazawa = best("niigata", "kanazawa")
        #expect(kanazawa?.line == .joetsu)
        #expect(kanazawa?.transferStation?.id == "takasaki")
        #expect(best("nagano", "sendai")?.transferStation?.id == "omiya")
    }

    @Test func nishiKyushuIsNotJoinedYet() {
        let toNagasaki = best("hakata", "nagasaki")
        #expect(toNagasaki?.line == .nishiKyushu)
        #expect(toNagasaki?.transferStation?.id == "takeo-onsen")
        #expect(toNagasaki?.reason.contains("Relay Kamome") == true)
        #expect(best("nagasaki", "hakata")?.line == .nishiKyushu)
    }
}

@Suite("Line suggester — one station")
struct LineSuggesterStationTests {
    @Test func singleLineStation() {
        let suggestions = all("shin-kobe")
        #expect(suggestions.count == 1)
        #expect(suggestions.first?.line == .sanyo)
        #expect((suggestions.first?.confidence ?? 0) >= 0.9)
        #expect(best("kanazawa")?.line == .hokuriku)
        #expect(best("niigata")?.line == .joetsu)
        #expect(best("yamagata")?.typicalTrains == ["Tsubasa"])
    }

    @Test func hubAsksForADestination() {
        let suggestions = all("tokyo")
        #expect(suggestions.first?.line == .tokaido)
        #expect(suggestions.filter(\.line.isShinkansen).count == 6)
        #expect(suggestions.first?.reason.contains("going") == true)
        #expect((suggestions.first?.confidence ?? 1) < 0.9)
        let lines = Set(suggestions.map(\.line))
        #expect(lines.contains(.tohoku))
        #expect(lines.contains(.hokuriku))
        let ordered = zip(suggestions, suggestions.dropFirst()).allSatisfy { $0.confidence >= $1.confidence }
        #expect(ordered)
    }

    @Test func otherHubs() {
        #expect(best("shin-osaka")?.line == .tokaido)
        #expect(best("hakata")?.line == .sanyo)
        #expect(best("omiya")?.line == .tohoku)
        let omiya = Set(all("omiya").map(\.line))
        #expect(omiya.contains(.joetsu))
        #expect(omiya.contains(.akita))
    }
}

@Suite("Line suggester — Tokyo commuter lines")
struct LineSuggesterCommuterTests {
    @Test func yokohamaToTokyo() {
        let suggestions = all("yokohama", "tokyo")
        #expect(suggestions.first?.line == .tokaidoLine)
        let lines = Set(suggestions.map(\.line))
        #expect(lines.isSuperset(of: [.tokaidoLine, .keihinTohoku, .yokosuka, .uenoTokyo]))
        #expect(suggestions.first?.typicalTrains.isEmpty == true)
        #expect(suggestions.first?.reason.contains("Tōkaidō Line") == true)
    }

    @Test func yokohamaToShibuya() {
        let line = best("yokohama", "shibuya")?.line
        #expect(line == .shonanShinjuku || line == .tokyuToyoko)
        #expect(Set(all("yokohama", "shibuya").map(\.line)).isSuperset(of: [.shonanShinjuku, .tokyuToyoko]))
    }

    @Test func shortHopsInTokyoPreferCommuterLines() {
        #expect(best("shinagawa", "tokyo")?.line.isShinkansen == false)
        #expect(best("tokyo", "omiya")?.line.isShinkansen == false)
        #expect(best("shibuya", "asakusa")?.line == .metroGinza)
    }

    @Test func longTripsStayOnTheShinkansen() {
        #expect(best("tokyo", "takasaki")?.line.isShinkansen == true)
        #expect(best("tokyo", "utsunomiya")?.line == .tohoku)
    }

    @Test func commuterLegIntoTheShinkansen() {
        let suggestion = best("kichijoji", "sendai")
        #expect(suggestion?.line == .chuoRapid)
        #expect(suggestion?.transferStation?.id == "tokyo")
    }
}

@Suite("Line suggester — time hints")
struct LineSuggesterTimeTests {
    @Test func smallHoursGetAGentleWarning() {
        let early = best("tokyo", "sendai", at: 3)
        #expect(early?.note != nil)
        #expect(early?.line == .tohoku)
    }

    @Test func normalTimesStayQuiet() {
        #expect(best("tokyo", "sendai", at: 7)?.note == nil)
        #expect(best("tokyo", "sendai", at: 22)?.note == nil)
        #expect(best("tokyo")?.note == nil)
    }

    @Test func neverInventsTrainNumbers() {
        let trips = [("tokyo", "sendai"), ("shinagawa", "shin-osaka"), ("tokyo", "hiroshima"), ("hakata", "nagasaki")]
        for (from, to) in trips {
            for suggestion in all(from, to) {
                let hasDigit = suggestion.reason.contains { $0.isNumber }
                #expect(!hasDigit, "\(suggestion.reason)")
            }
        }
    }

    @Test func listedJoinsNicely() {
        #expect(LineSuggester.listed(["A"]) == "A")
        #expect(LineSuggester.listed(["A", "B"]) == "A and B")
        #expect(LineSuggester.listed(["A", "B", "C"]) == "A, B and C")
    }
}
