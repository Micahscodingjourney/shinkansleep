//
//  NetworkModelsTests.swift
//  ShinkansleepTests
//
//  Wave 2 (networkui), docs/WAVE2.md §3: the /v1/positions and /v1/anomalies wire shapes and
//  the pure map layout / "N stations away". Fixtures are hand-made from the spec's JSON.
//

import Foundation
import Testing
@testable import Shinkansleep

private let observed = NetworkWire.parseDate("2026-12-18T07:30:00Z")!

private func train(_ number: String, _ direction: String, _ from: String, _ to: String? = nil,
                   delay: Int? = nil, line: String = "keihinTohoku") -> TrainPosition {
    TrainPosition(line: line, trainNumber: number, direction: direction, fromStation: from, toStation: to,
                  delaySec: delay, observedAt: observed)
}

/// A stretch of the Keihin-Tōhoku Line, southbound = ascending.
private let stretch = ["shinagawa", "oimachi", "kamata", "kawasaki"]

// MARK: - Wire

@Suite("Network wire shapes")
struct NetworkWireTests {
    @Test func decodesPositionsAndSkipsMalformedTrains() throws {
        let json = """
        { "line": "keihinTohoku", "observedAt": "2026-12-18T07:30:00.250Z", "source": "odpt",
          "stations": ["shinagawa", "oimachi", "kamata", ""],
          "trains": [
            { "line": "keihinTohoku", "trainNumber": "1234A", "direction": "Southbound",
              "fromStation": "shinagawa", "toStation": "oimachi", "delaySec": 180,
              "observedAt": "2026-12-18T07:29:40Z" },
            { "line": "keihinTohoku", "trainNumber": 845, "direction": "Northbound",
              "fromStation": "kamata", "toStation": null, "delaySec": null,
              "observedAt": "2026-12-18T07:29:41Z" },
            { "line": "keihinTohoku", "trainNumber": "999" }
          ] }
        """
        let snapshot = try #require(PositionsSnapshot.decode(Data(json.utf8)))
        #expect(snapshot.line == "keihinTohoku")
        #expect(snapshot.source == "odpt")
        #expect(snapshot.stations == ["shinagawa", "oimachi", "kamata"])
        #expect(snapshot.trains.count == 2)
        #expect(snapshot.trains[0].toStation == "oimachi")
        #expect(snapshot.trains[0].delayMinutes == 3)
        #expect(snapshot.trains[0].railLine == .keihinTohoku)
        #expect(snapshot.trains[1].trainNumber == "845")
        #expect(snapshot.trains[1].toStation == nil)
        #expect(snapshot.trains[1].delayMinutes == nil)
    }

    @Test func garbageIsNilNotAThrow() {
        #expect(PositionsSnapshot.decode(Data("{\"error\":\"unsupported_line\"}".utf8)) == nil)
        #expect(PositionsSnapshot.decode(Data("not json".utf8)) == nil)
        #expect(AnomalyResponse.decode(Data("[]".utf8)) == nil)
    }

    @Test func delayMinutesRoundAndNeverGoNegative() {
        #expect(train("1", "x", "kamata", delay: 170).delayMinutes == 3)
        #expect(train("1", "x", "kamata", delay: 29).delayMinutes == 0)
        #expect(train("1", "x", "kamata", delay: -60).delayMinutes == 0)
    }

    @Test func decodesASignal() throws {
        let json = """
        { "line": "keihinTohoku", "generatedAt": "2026-12-18T07:30:00Z",
          "signal": { "p": 0.82, "kind": "stalled", "segment": { "from": "kamata", "to": "kawasaki" },
                      "sinceMin": 6.4, "evidence": ["3 trains stopped between Kamata and Kawasaki", ""],
                      "label": "unofficial" } }
        """
        let response = try #require(AnomalyResponse.decode(Data(json.utf8)))
        let signal = try #require(response.signal)
        #expect(signal.kind == .stalled)
        #expect(signal.segment == AnomalySignal.Segment(from: "kamata", to: "kawasaki"))
        #expect(signal.minutes == 6)
        #expect(signal.evidence == ["3 trains stopped between Kamata and Kawasaki"])
        #expect(signal.label == "unofficial")
        #expect(response.showableSignal(now: observed.addingTimeInterval(60)) == signal)
    }

    @Test func nullUnknownAndMalformedSignals() throws {
        let none = try #require(AnomalyResponse.decode(Data(
            #"{"line":"yamanote","generatedAt":"2026-12-18T07:30:00Z","signal":null}"#.utf8)))
        #expect(none.signal == nil)
        let unknown = try #require(AnomalyResponse.decode(Data(
            #"{"line":"yamanote","generatedAt":"2026-12-18T07:30:00Z","signal":{"p":0.9,"kind":"ghost","segment":{"from":"tokyo","to":null},"sinceMin":3,"evidence":[],"label":"unofficial"}}"#.utf8)))
        #expect(unknown.signal?.kind == .other)
        #expect(unknown.signal?.segment.to == nil)
        let broken = try #require(AnomalyResponse.decode(Data(
            #"{"line":"yamanote","generatedAt":"2026-12-18T07:30:00Z","signal":{"kind":"gap"}}"#.utf8)))
        #expect(broken.signal == nil)
    }

    @Test func onlyConfidentFreshSignalsAreShown() {
        let signal = AnomalySignal(p: 0.75, kind: .gap, segment: .init(from: "kamata", to: nil), sinceMin: 8)
        let response = AnomalyResponse(line: "keihinTohoku", generatedAt: observed, signal: signal)
        #expect(response.showableSignal(now: observed) == signal)
        #expect(response.showableSignal(now: observed.addingTimeInterval(16 * 60)) == nil)
        var low = response
        low.signal?.p = 0.69
        #expect(low.showableSignal(now: observed) == nil)
        var bogus = response
        bogus.signal?.p = .nan
        #expect(bogus.showableSignal(now: observed) == nil)
    }
}

// MARK: - Layout

@Suite("NetworkMap")
struct NetworkMapTests {
    private let trains = [
        train("A", "Southbound", "shinagawa", "oimachi", delay: 120), // moving south: 0.5
        train("B", "Southbound", "kamata"),                             // standing: heading from the vote
        train("C", "Northbound", "kawasaki", "kamata"),                 // moving north: 2.5
    ]

    @Test func placesTrainsBetweenAndAtStations() {
        let slots = NetworkMap.layout(stations: stretch, trains: trains, userStation: "kawasaki", direction: .ascending)
        #expect(slots.map(\.stationID) == stretch)
        #expect(slots.map(\.isUserStation) == [false, false, false, true])
        #expect(slots[0].trainsAfter.map(\.trainNumber) == ["A"])
        #expect(slots[0].trainsAfter.first?.position == 0.5)
        #expect(slots[0].trainsAfter.first?.delayMinutes == 2)
        #expect(slots[2].trainsAt.map(\.trainNumber) == ["B"])
        #expect(slots[2].trainsAt.first?.heading == .ascending)
        #expect(slots[2].trainsAfter.map(\.trainNumber) == ["C"])
        #expect(slots[2].trainsAfter.first?.heading == .descending)
        // B is one station from Kawasaki and is the user's next train; A is three away.
        let all = slots.flatMap(\.allTrains)
        #expect(all.first { $0.trainNumber == "B" }?.stationsAway == 1)
        #expect(all.first { $0.trainNumber == "B" }?.isUsersNextTrain == true)
        #expect(all.first { $0.trainNumber == "A" }?.stationsAway == 3)
        #expect(all.first { $0.trainNumber == "A" }?.isUsersNextTrain == false)
        #expect(all.first { $0.trainNumber == "C" }?.stationsAway == nil) // already past Kawasaki
    }

    @Test func stationsAwayFollowsTheUsersDirection() {
        #expect(NetworkMap.stationsAway(stations: stretch, trains: trains, userStation: "kawasaki", direction: .ascending) == 1)
        #expect(NetworkMap.stationsAway(stations: stretch, trains: trains, userStation: "oimachi", direction: .descending) == 2)
        #expect(NetworkMap.stationsAway(stations: stretch, trains: trains, userStation: "kamata", direction: .ascending) == 0)
        // Either way: the nearest.
        #expect(NetworkMap.stationsAway(stations: stretch, trains: trains, userStation: "shinagawa", direction: nil) == 3)
        // Nothing heading north reaches Kawasaki (the end of the list).
        #expect(NetworkMap.stationsAway(stations: stretch, trains: trains, userStation: "kawasaki", direction: .descending) == nil)
        #expect(NetworkMap.stationsAway(stations: stretch, trains: trains, userStation: "tokyo", direction: .ascending) == nil)
        #expect(NetworkMap.stationsAway(stations: stretch, trains: [], userStation: "kamata", direction: .ascending) == nil)
    }

    @Test func betweenStationsCountsTheStationsStillToReach() {
        let one = [train("X", "S", "oimachi", "kamata")]
        #expect(NetworkMap.stationsAway(stations: stretch, trains: one, userStation: "kamata", direction: .ascending) == 1)
        #expect(NetworkMap.stationsAway(stations: stretch, trains: one, userStation: "kawasaki", direction: .ascending) == 2)
    }

    @Test func standingTrainWithoutMoversHasNoHeading() {
        let lonely = [train("Z", "Inbound", "oimachi")]
        #expect(NetworkMap.stationsAway(stations: stretch, trains: lonely, userStation: "kamata", direction: .ascending) == nil)
        let slots = NetworkMap.layout(stations: stretch, trains: lonely, userStation: "kamata", direction: .ascending)
        #expect(slots[1].trainsAt.first?.heading == nil)
    }

    @Test func shinkansenUpDownLabelsAreAFallback() {
        let line = ["tokyo", "shinagawa", "shin-yokohama", "odawara"]
        let up = [train("N76", "up", "odawara", line: "tokaido")]
        #expect(NetworkMap.stationsAway(stations: line, trains: up, userStation: "shinagawa", direction: .descending) == 2)
        let down = [train("N1", "odpt.RailDirection:Down", "tokyo", line: "tokaido")]
        #expect(NetworkMap.stationsAway(stations: line, trains: down, userStation: "shin-yokohama", direction: .ascending) == 2)
    }

    @Test func loopLinesWrapAround() {
        let loop = ["tokyo", "kanda", "akihabara", "ueno"]
        let wrapping = [train("L1", "Outer", "ueno", "tokyo", line: "yamanote")]
        let slots = NetworkMap.layout(stations: loop, trains: wrapping, userStation: "kanda", direction: .ascending, loop: true)
        #expect(slots[3].trainsAfter.first?.position == 3.5)
        #expect(slots[3].trainsAfter.first?.heading == .ascending)
        #expect(NetworkMap.stationsAway(stations: loop, trains: wrapping, userStation: "kanda", direction: .ascending, loop: true) == 2)
        // Without the loop flag the same pair reads as a long jump backwards.
        #expect(NetworkMap.stationsAway(stations: loop, trains: wrapping, userStation: "kanda", direction: .ascending) == nil)
        #expect(NetworkMap.direction(stations: loop, from: "tokyo", to: "ueno", loop: true) == .descending)
        #expect(NetworkMap.direction(stations: loop, from: "tokyo", to: "kanda", loop: true) == .ascending)
        #expect(NetworkMap.isLoop(.yamanote))
        #expect(!NetworkMap.isLoop(.keihinTohoku))
    }

    @Test func directionFromPlanStations() {
        #expect(NetworkMap.direction(stations: stretch, from: "shinagawa", to: "kawasaki") == .ascending)
        #expect(NetworkMap.direction(stations: stretch, from: "kawasaki", to: "oimachi") == .descending)
        #expect(NetworkMap.direction(stations: stretch, from: "kawasaki", to: nil) == nil)
        #expect(NetworkMap.direction(stations: stretch, from: "kawasaki", to: "kawasaki") == nil)
        #expect(NetworkMap.direction(stations: stretch, from: "kawasaki", to: "tokyo") == nil)
    }

    @Test func firstLegUsesTheFirstTransfer() {
        var plan = TrainPlan.sample()
        plan.departureStation = "shinagawa"
        plan.arrivalStation = "yokohama"
        #expect(NetworkMap.firstLeg(of: plan).to == "yokohama")
        plan.transfers = [PlanLeg(line: .tokyuToyoko, fromStation: "kawasaki",
                                  departureTime: DateComponents(hour: 8, minute: 0), rideMinutes: 10)]
        #expect(NetworkMap.firstLeg(of: plan).from == "shinagawa")
        #expect(NetworkMap.firstLeg(of: plan).to == "kawasaki")
    }

    @Test func stationIDsMatchLeniently() {
        #expect(NetworkMap.index(of: "odpt.Station:JR-East.KeihinTohokuNegishi.Oimachi", in: stretch) == 1)
        #expect(NetworkMap.index(of: "Kawasaki", in: stretch) == 3)
        #expect(NetworkMap.index(of: "Ōimachi", in: stretch) == 1)
        #expect(NetworkMap.index(of: "", in: stretch) == nil)
        let odpt = [train("Q", "S", "odpt.Station:JR-East.KeihinTohokuNegishi.Shinagawa",
                          "odpt.Station:JR-East.KeihinTohokuNegishi.Oimachi")]
        let slots = NetworkMap.layout(stations: stretch, trains: odpt, userStation: nil, direction: nil)
        #expect(slots[0].trainsAfter.first?.fromStation == "shinagawa")
        #expect(slots[0].trainsAfter.first?.toStation == "oimachi")
    }

    @Test func duplicateAndUnknownStationsAreDropped() {
        let slots = NetworkMap.layout(stations: ["tokyo", "kanda", "tokyo", ""], trains: [train("U", "S", "nowhere")],
                                      userStation: "kanda", direction: .ascending)
        #expect(slots.map(\.stationID) == ["tokyo", "kanda"])
        #expect(slots.flatMap(\.allTrains).isEmpty)
        #expect(NetworkMap.layout(stations: [], trains: [], userStation: nil, direction: nil).isEmpty)
    }

    @Test func trainIDsStayUniqueAndStable() {
        let twins = [train("", "S", "shinagawa"), train("", "S", "kamata"), train("7", "S", "oimachi", "kamata")]
        let ids = NetworkMap.layout(stations: stretch, trains: twins, userStation: nil, direction: nil)
            .flatMap(\.allTrains).map(\.id)
        #expect(Set(ids).count == 3)
        #expect(ids.contains("7|S"))
    }

    @Test func stationNamesAndFreshness() {
        #expect(NetworkMap.stationName("shin-yokohama") == "Shin-Yokohama")
        #expect(NetworkMap.stationName("shinyokohama") == "Shin-Yokohama")
        #expect(NetworkMap.stationName("shin-yokohama", japanese: true) == "新横浜")
        #expect(NetworkMap.stationName("nowhere-town") == "Nowhere-Town")
        #expect(NetworkMap.isFresh(observed, now: observed.addingTimeInterval(170)))
        #expect(!NetworkMap.isFresh(observed, now: observed.addingTimeInterval(200)))
        #expect(!NetworkMap.catalogStations(for: .keihinTohoku).isEmpty)
    }
}
