//
//  OfflinePackTests.swift
//  ShinkansleepTests
//
//  Wave 3 (visitor): decoding `GET /v1/visitor/pack` (hand-made fixture in the server's shape),
//  lookups, saved last trains, the stored archive and the "Offline, last updated …" state.
//

import Foundation
import Testing
@testable import Shinkansleep

private let packJSON = #"""
{"version":1,"catalogVersion":"a1e46e7f52da","generatedAt":"2026-12-18T04:27:58.768Z",
 "lines":[
  {"id":"tokaido","name":"Tōkaidō","nameJa":"東海道","kind":"shinkansen","operators":["jrCentral"],
   "stations":["tokyo","shinagawa","shin-yokohama","nagoya","kyoto","shin-osaka"]},
  {"id":"tokyoMonorail","name":"Tokyo Monorail","nameJa":"東京モノレール","kind":"jr","operators":["tokyoMonorail"],
   "stations":["hamamatsucho","tennozu-isle","haneda-airport-t3","haneda-airport-t1-t2"]},
  {"id":"maglevChuo","name":"Chūō Maglev","nameJa":"中央新幹線","kind":"shinkansen","operators":[],"stations":["shinagawa"]}
 ],
 "stations":{"tokyo":["Tokyo","東京"],"shinagawa":["Shinagawa","品川"],"shin-yokohama":["Shin-Yokohama","新横浜"],
  "nagoya":["Nagoya","名古屋"],"kyoto":["Kyōto","京都"],"shin-osaka":["Shin-Ōsaka","新大阪"],
  "hamamatsucho":["Hamamatsuchō","浜松町"],"tennozu-isle":["Tennōzu Isle","天王洲アイル"],
  "haneda-airport-t3":["Haneda Airport Terminal 3","羽田空港第3ターミナル"],
  "haneda-airport-t1-t2":["Haneda Airport Terminal 1·2","羽田空港第1・第2ターミナル"]},
 "operators":{
  "jrCentral":{"name":"JR Central","url":"https://traininfo.jr-central.co.jp/shinkansen/sp/ja/index.html","urlEn":"https://traininfo.jr-central.co.jp/shinkansen/sp/en/index.html","kind":"status"},
  "tokyoMonorail":{"name":"Tokyo Monorail","url":"https://www.tokyo-monorail.co.jp/","urlEn":null,"kind":"status"}}
}
"""#

private func date(_ iso: String) -> Date { LastTrain.parseDate(iso)! }

private func connection(from: String = "shibuya", to: String = "asakusa", consistent: Bool = true) -> LastTrainConnection {
    let departs = date("2026-12-18T14:50:00Z")
    let arrives = consistent ? date("2026-12-18T15:20:00Z") : date("2026-12-18T14:40:00Z")
    return LastTrainConnection(
        from: from, to: to, serviceDate: "2026-12-18",
        legs: [.init(line: "metroGinza", from: from, to: to, departs: departs, arrives: arrives, trainNumber: "B2350")],
        leaveBy: date("2026-12-18T14:47:00Z"), source: "odpt",
        live: .init(delayed: false), generatedAt: date("2026-12-18T12:00:00Z"))
}

struct OfflinePackTests {
    private func loadPack() throws -> VisitorPack { try OfflinePack.decodePack(Data(packJSON.utf8)) }

    @Test func decodesTheServerPack() throws {
        let pack = try loadPack()
        #expect(pack.version == 1)
        #expect(pack.catalogVersion == "a1e46e7f52da")
        #expect(pack.generatedAt == date("2026-12-18T04:27:58.768Z"))
        #expect(pack.lines.count == 3)
        #expect(pack.lines[0].railLine == .tokaido)
        #expect(pack.lines[2].railLine == nil) // a line this app version doesn't know is kept but skipped
        #expect(pack.operators["tokyoMonorail"]?.urlEn == nil)
    }

    @Test func rejectsOtherVersionsAndGarbage() {
        let v2 = packJSON.replacingOccurrences(of: #""version":1"#, with: #""version":2"#)
        #expect(throws: (any Error).self) { try OfflinePack.decodePack(Data(v2.utf8)) }
        #expect(throws: (any Error).self) { try OfflinePack.decodePack(Data("{}".utf8)) }
    }

    @Test func lookups() throws {
        let offline = OfflinePack(pack: try loadPack(), downloadedAt: date("2026-12-18T05:00:00Z"))
        #expect(offline.lines == [.tokaido, .tokyoMonorail])
        #expect(offline.stations(on: .tokaido).last == "shin-osaka")
        #expect(offline.stations(on: .tohoku).isEmpty)
        #expect(offline.romajiName("shin-osaka") == "Shin-Osaka")
        #expect(offline.romajiName("sendai") == "Sendai") // not in the pack: built-in catalog
        #expect(offline.japaneseName("kyoto") == "京都")
        #expect(offline.covers([.tokaido, .tokyoMonorail]))
        #expect(!offline.covers([.tokaido, .yamanote]))
    }

    @Test func certificateLinksPreferEnglish() throws {
        let offline = OfflinePack(pack: try loadPack(), downloadedAt: .now)
        let tokaido = offline.certificateLinks(for: .tokaido)
        #expect(tokaido.count == 1)
        #expect(tokaido[0].url.absoluteString == "https://traininfo.jr-central.co.jp/shinkansen/sp/en/index.html")
        #expect(!tokaido[0].isCertificate)
        #expect(offline.certificateLinks(for: .tokyoMonorail).first?.url.absoluteString == "https://www.tokyo-monorail.co.jp/")
        #expect(offline.certificateLinks(for: .yamanote).isEmpty)
    }

    @Test func savesLastTrainsNewestFirstAndIgnoresBadChains() throws {
        var offline = OfflinePack(pack: try loadPack(), downloadedAt: .now)
        let fetched = date("2026-12-18T12:00:00Z")
        offline.save(SavedLastTrain(from: "shibuya", to: "asakusa", connection: connection(), fetchedAt: fetched))
        #expect(offline.lastTrain(from: "shibuya", to: "asakusa")?.connection.legs.first?.trainNumber == "B2350")
        #expect(offline.lastTrain(from: "asakusa", to: "shibuya") == nil)

        offline.save(SavedLastTrain(from: "shibuya", to: "ueno", connection: connection(consistent: false), fetchedAt: fetched))
        #expect(offline.lastTrain(from: "shibuya", to: "ueno") == nil)

        // Replacing keeps one entry per trip; the cap keeps the newest.
        offline.save(SavedLastTrain(from: "shibuya", to: "asakusa", connection: connection(), fetchedAt: fetched.addingTimeInterval(60)))
        #expect(offline.lastTrains.count == 1)
        for i in 0..<(OfflinePack.maxLastTrains + 3) {
            let to = "stop-\(i)"
            offline.save(SavedLastTrain(from: "shibuya", to: to, connection: connection(to: to), fetchedAt: fetched))
        }
        #expect(offline.lastTrains.count == OfflinePack.maxLastTrains)
        #expect(offline.lastTrains.first?.to == "stop-\(OfflinePack.maxLastTrains + 2)")
        #expect(offline.lastTrain(from: "shibuya", to: "asakusa") == nil)
    }

    @Test func archiveRoundTrips() throws {
        var offline = OfflinePack(pack: try loadPack(), downloadedAt: date("2026-12-18T05:00:00Z"))
        offline.save(SavedLastTrain(from: "shibuya", to: "asakusa", connection: connection(),
                                    fetchedAt: date("2026-12-18T12:00:00Z")))
        let data = try offline.encoded()
        let back = try #require(OfflinePack.decodeArchive(data))
        #expect(back.downloadedAt == offline.downloadedAt)
        #expect(back.lastTrains == offline.lastTrains)
        #expect(back.pack.lines == offline.pack.lines)
        #expect(back.pack.stations == offline.pack.stations)
        // generatedAt loses its milliseconds in the archive, nothing else.
        #expect(abs(back.pack.generatedAt.timeIntervalSince(offline.pack.generatedAt)) < 1)
        #expect(OfflinePack.decodeArchive(Data("not json".utf8)) == nil)
    }

    @Test func refreshPolicy() throws {
        let downloaded = date("2026-12-18T05:00:00Z")
        let offline = OfflinePack(pack: try loadPack(), downloadedAt: downloaded)
        #expect(!offline.needsRefresh(now: downloaded.addingTimeInterval(86_400)))
        #expect(offline.needsRefresh(now: downloaded.addingTimeInterval(8 * 86_400)))
        #expect(offline.needsRefresh(now: downloaded, serverCatalogVersion: "something-else"))
        #expect(!offline.needsRefresh(now: downloaded, serverCatalogVersion: "a1e46e7f52da"))
    }

    @Test func offlineState() throws {
        let downloaded = date("2026-12-18T05:00:00Z")
        let status = date("2026-12-18T09:00:00Z")
        let offline = OfflinePack(pack: try loadPack(), downloadedAt: downloaded)
        #expect(OfflineState.make(isOnline: true, pack: offline, lastStatusAt: status) == .online(packUpdated: downloaded))
        #expect(OfflineState.make(isOnline: true, pack: nil, lastStatusAt: nil) == .online(packUpdated: nil))
        #expect(OfflineState.make(isOnline: false, pack: offline, lastStatusAt: status) == .offline(lastUpdated: status))
        #expect(OfflineState.make(isOnline: false, pack: offline, lastStatusAt: nil) == .offline(lastUpdated: downloaded))
        #expect(OfflineState.make(isOnline: false, pack: nil, lastStatusAt: nil) == .offlineNoData)
        #expect(OfflineState.offlineNoData.isOffline)
        #expect(!OfflineState.online(packUpdated: nil).isOffline)
    }
}
