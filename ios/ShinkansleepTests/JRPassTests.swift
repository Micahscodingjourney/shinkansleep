//
//  JRPassTests.swift
//  ShinkansleepTests
//
//  Wave 3 (visitor): nationwide Japan Rail Pass coverage as of 2026 (see the sources in
//  Core/JRPass.swift).
//

import Foundation
import Testing
@testable import Shinkansleep

struct JRPassTests {
    @Test func nozomiAndMizuhoNeedTheSupplementaryTicket() {
        #expect(JRPass.check(line: .tokaido, service: "Nozomi").verdict == .extraTicket)
        #expect(JRPass.check(line: .sanyo, service: "Nozomi 225").verdict == .extraTicket)
        #expect(JRPass.check(line: .sanyo, service: "Mizuho").verdict == .extraTicket)
        #expect(JRPass.check(line: .kyushu, service: "みずほ601").verdict == .extraTicket)
        #expect(JRPass.check(line: .tokaido, service: "nozomi").why.contains("extra ticket"))
        #expect(!PassVerdict.extraTicket.isCovered)
        #expect(PassVerdict.extraTicket.label == "Extra ticket needed")
    }

    @Test func hikariKodamaSakuraAreCovered() {
        for (line, service) in [(ShinkansenLine.tokaido, "Hikari"), (.tokaido, "Kodama"), (.sanyo, "Sakura"),
                                (.kyushu, "Tsubame"), (.tohoku, "Yamabiko"), (.joetsu, "Toki"),
                                (.hokuriku, "Hakutaka"), (.nishiKyushu, "Kamome")] {
            let check = JRPass.check(line: line, service: service)
            #expect(check.verdict == .covered, "\(line) \(service)")
            #expect(check.verdict.label == "Covered by your pass")
        }
    }

    @Test func allReservedTrainsAreCoveredWithAFreeReservation() {
        for service in ["Hayabusa", "Komachi", "Kagayaki", "Hayate", "はやぶさ"] {
            let check = JRPass.check(line: .tohoku, service: service)
            #expect(check.verdict == .coveredReserveSeat, "\(service)")
            #expect(check.verdict.isCovered)
            #expect(check.why.contains("free"))
        }
    }

    @Test func subwaysAndPrivateLinesAreNotCovered() {
        for line in LineCategory.subway.lines + LineCategory.privateRail.lines {
            let advice = JRPass.advice(for: line)
            #expect(advice.verdict == .notCovered, "\(line)")
            #expect(advice.summary.contains("IC card"))
            #expect(JRPass.check(line: line, service: "Hikari").verdict == .notCovered)
        }
        #expect(JRPass.advice(for: .metroGinza).summary.contains("Subways aren't JR"))
        #expect(JRPass.advice(for: .keikyuMain).summary.contains("private railway"))
    }

    @Test func jrLinesAndTheTokyoMonorailAreCovered() {
        for line in LineCategory.jrEast.lines {
            #expect(JRPass.advice(for: line).verdict == .covered, "\(line)")
        }
        let monorail = JRPass.advice(for: .tokyoMonorail)
        #expect(monorail.verdict == .covered)
        #expect(monorail.summary.contains("Haneda"))
        #expect(JRPass.advice(for: .saikyo).summary.contains("Sōtetsu"))
        #expect(JRPass.advice(for: .jobanLocal).summary.contains("Chiyoda"))
        #expect(JRPass.advice(for: .tokaidoLine).summary.contains("Green"))
        #expect(!JRPass.advice(for: .yamanote).summary.contains("Green"))
    }

    @Test func lineAdviceSplitsServices() {
        let tokaido = JRPass.advice(for: .tokaido)
        #expect(tokaido.verdict == .covered)
        #expect(tokaido.coveredServices == ["Hikari", "Kodama"])
        #expect(tokaido.extraTicketServices == ["Nozomi"])
        #expect(tokaido.summary == "The pass covers the Hikari and Kodama. The Nozomi needs an extra ticket on top of the pass.")

        let sanyo = JRPass.advice(for: .sanyo)
        #expect(sanyo.extraTicketServices == ["Nozomi", "Mizuho"])
        #expect(sanyo.coveredServices == ["Sakura", "Hikari", "Kodama"])
        #expect(sanyo.summary.contains("The Nozomi and Mizuho need an extra ticket"))

        // Every Akita train is a Komachi: covered, reservation needed.
        let akita = JRPass.advice(for: .akita)
        #expect(akita.verdict == .coveredReserveSeat)
        #expect(akita.reserveSeatServices == ["Komachi"])

        let tohoku = JRPass.advice(for: .tohoku)
        #expect(tohoku.verdict == .covered)
        #expect(tohoku.reserveSeatServices == ["Hayabusa"])
        #expect(tohoku.extraTicketServices.isEmpty)
    }

    @Test func everyLineHasAnAnswer() {
        for line in ShinkansenLine.allCases {
            let advice = JRPass.advice(for: line)
            #expect(!advice.summary.isEmpty, "\(line)")
            #expect(JRPass.check(line: line).verdict == advice.verdict, "\(line)")
        }
    }

    @Test func aTripIsOnlyCoveredWhenEveryLegIs() {
        #expect(JRPass.verdict(for: [.tokaido, .yamanote]) == .covered)
        #expect(JRPass.verdict(for: [.tokaido, .metroGinza]) == .notCovered)
        #expect(JRPass.verdict(for: [.akita, .yamanote]) == .coveredReserveSeat)
        #expect(JRPass.verdict(for: []) == .covered)
    }

    @Test func serviceNamesAreNormalised() {
        #expect(JRPass.canonicalService(" nozomi 225 ") == "Nozomi")
        #expect(JRPass.canonicalService("HIKARI") == "Hikari")
        #expect(JRPass.canonicalService("こだま") == "Kodama")
        #expect(JRPass.canonicalService("") == nil)
        #expect(JRPass.canonicalService(nil) == nil)
        #expect(JRPass.listed(["A", "B", "C"]) == "A, B and C")
    }

    @Test func passKinds() {
        #expect(!JRPassKind.none.hasPass)
        #expect(JRPassKind.ordinary.hasPass)
        #expect(JRPassKind.green.hasPass)
    }
}
