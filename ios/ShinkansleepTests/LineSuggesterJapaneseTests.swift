//
//  LineSuggesterJapaneseTests.swift
//  ShinkansleepTests
//
//  Japanese line-suggestion reasons (docs/WAVE1.md §7 F5): every reason the suggester
//  produces for catalog stations has a Japanese version with Japanese names only.
//

import Foundation
import Testing
@testable import Shinkansleep

private func hasLatin(_ text: String) -> Bool {
    text.unicodeScalars.contains { ("A"..."Z").contains($0) || ("a"..."z").contains($0) }
}

@Suite("Line suggester — Japanese")
struct LineSuggesterJapaneseTests {
    @Test func knownSentences() {
        #expect(LineSuggesterJapanese.translate("The Tōkaidō Shinkansen runs straight from Tokyo to Kyōto.")
                == "東海道新幹線なら東京から京都まで乗り換えなしで行けます。")
        #expect(LineSuggesterJapanese.translate("Shibuya is only on the Yamanote Line.") == "渋谷を通るのは山手線だけです。")
        #expect(LineSuggesterJapanese.translate("Nozomi and Hikari trains run through onto the San'yō line, but your alarm follows the Tōkaidō Shinkansen you board at Tokyo.")
                == "のぞみ・ひかりは山陽新幹線に直通しますが、アラームは東京から乗る東海道新幹線に合わせます。")
        #expect(LineSuggesterJapanese.translate("Shinkansen don't run between midnight and 5 a.m., so double-check that departure time.")
                == "新幹線は0時から5時までは走っていません。出発時刻をもう一度確かめてください。")
        #expect(LineSuggesterJapanese.translate("Something new the suggester says.") == nil)
    }

    @Test func unknownNamesStayEnglish() {
        let suggestion = LineSuggestion(line: .tohoku, confidence: 0.9, reason: "The Tōhoku Shinkansen also stops at Atlantis.",
                                        typicalTrains: [])
        #expect(LineSuggesterJapanese.translated(suggestion).reason == suggestion.reason)
    }

    @Test func everyReasonForEveryStationIsCovered() {
        var failures: [String] = []
        func check(_ suggestions: [LineSuggestion]) {
            for suggestion in suggestions {
                let japanese = LineSuggesterJapanese.translated(suggestion)
                if hasLatin(japanese.reason) { failures.append(suggestion.reason) }
                if let note = japanese.note, hasLatin(note) { failures.append(note) }
            }
        }
        let stations = StationCatalog.all
        for station in stations {
            check(LineSuggester.suggest(from: station, to: nil, departure: DateComponents(hour: 4, minute: 30)))
        }
        // A spread of trips: each station to every 23rd station (direct, transfer and
        // unconnected cases all occur).
        for (i, from) in stations.enumerated() {
            for j in stride(from: (i * 7) % 23, to: stations.count, by: 23) where j != i {
                check(LineSuggester.suggest(from: from, to: stations[j], departure: nil))
            }
        }
        let unique = Array(Set(failures)).sorted()
        #expect(unique.isEmpty, "\(unique.prefix(20).joined(separator: "\n"))")
    }
}
