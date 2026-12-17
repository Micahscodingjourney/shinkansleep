//
//  LineStopsTests.swift
//  ShinkansleepTests
//

import XCTest
@testable import Shinkansleep

final class LineStopsTests: XCTestCase {
    func testEveryShinkansenLineAndTheThreeCommuterExamplesHaveATimetable() {
        for line in ShinkansenLine.allCases where line.isShinkansen {
            XCTAssertNotNil(LineStops.timetable(for: line), "\(line)")
        }
        for line in [ShinkansenLine.yamanote, .chuoRapid, .tokaidoLine] {
            XCTAssertNotNil(LineStops.timetable(for: line), "\(line)")
        }
        XCTAssertNil(LineStops.timetable(for: .metroGinza))
        XCTAssertEqual(Set(LineStops.supportedLines).count, LineStops.supportedLines.count)
    }

    func testStationsMatchTheCatalogInOrder() {
        for line in LineStops.supportedLines {
            guard let table = LineStops.timetable(for: line) else { return XCTFail("\(line)") }
            let catalog = StationCatalog.stations(on: line).map(\.id)
            var last = -1
            for stop in table.stops {
                XCTAssertNotNil(StationCatalog.station(id: stop.stationID), "\(line): \(stop.stationID)")
                guard let position = catalog.firstIndex(of: stop.stationID) else {
                    XCTFail("\(line): \(stop.stationID) is not on the line in StationCatalog")
                    continue
                }
                XCTAssertGreaterThan(position, last, "\(line): \(stop.stationID) out of order")
                last = position
            }
        }
    }

    func testMinutesStartAtZeroAndIncreaseAndTheEndsAreFastStops() {
        for line in LineStops.supportedLines {
            guard let table = LineStops.timetable(for: line) else { return XCTFail("\(line)") }
            XCTAssertEqual(table.stops.first?.minutes, 0, "\(line)")
            for (a, b) in zip(table.stops, table.stops.dropFirst()) {
                XCTAssertGreaterThan(b.minutes, a.minutes, "\(line): \(a.stationID) → \(b.stationID)")
            }
            XCTAssertEqual(table.stops.first?.fastStop, true, "\(line)")
            XCTAssertEqual(table.stops.last?.fastStop, true, "\(line)")
        }
    }

    func testTypicalFastestTimesArePlausible() {
        func minutes(_ line: ShinkansenLine, _ from: String, _ to: String) -> Double {
            LineStops.route(line: line, from: from, to: to)?.totalMinutes ?? -1
        }
        XCTAssertEqual(minutes(.tokaido, "tokyo", "shin-osaka"), 145, accuracy: 10)
        XCTAssertEqual(minutes(.tohoku, "tokyo", "sendai"), 90, accuracy: 6)
        XCTAssertEqual(minutes(.hokuriku, "tokyo", "kanazawa"), 148, accuracy: 8)
        XCTAssertEqual(minutes(.sanyo, "shin-osaka", "hakata"), 150, accuracy: 10)
        XCTAssertEqual(minutes(.yamanote, "tokyo", "shinagawa"), 12, accuracy: 3)
    }

    func testNozomiFromTokyoToKyotoKeepsOnlyItsStops() throws {
        let route = try XCTUnwrap(LineStops.route(line: .tokaido, from: "tokyo", to: "kyoto"))
        XCTAssertEqual(route.stationIDs, ["tokyo", "shinagawa", "shin-yokohama", "nagoya", "kyoto"])
        XCTAssertEqual(route.minutes, [0, 7, 18, 95, 131])
        XCTAssertEqual(route.segmentMinutes, [7, 11, 77, 36])
        XCTAssertEqual(route.stopCount, 4)
        XCTAssertEqual(route.destinationID, "kyoto")
        XCTAssertEqual(route.destinationName, "Kyōto")
    }

    func testReverseDirection() throws {
        let route = try XCTUnwrap(LineStops.route(line: .tokaido, from: "kyoto", to: "tokyo"))
        XCTAssertEqual(route.stationIDs, ["kyoto", "nagoya", "shin-yokohama", "shinagawa", "tokyo"])
        XCTAssertEqual(route.minutes, [0, 36, 113, 124, 131])
    }

    func testAllStationsAddsTheStopsAndTheirTime() throws {
        let fast = try XCTUnwrap(LineStops.route(line: .tokaido, from: "tokyo", to: "atami", service: .fastest))
        XCTAssertEqual(fast.stationIDs, ["tokyo", "shinagawa", "shin-yokohama", "atami"])
        XCTAssertEqual(fast.totalMinutes, 36)
        let local = try XCTUnwrap(LineStops.route(line: .tokaido, from: "tokyo", to: "atami", service: .allStations))
        XCTAssertEqual(local.stationIDs, ["tokyo", "shinagawa", "shin-yokohama", "odawara", "atami"])
        // One extra stop (Odawara) costs the table's 6 minutes.
        XCTAssertEqual(local.minutes, [0, 7, 18, 31, 42])
    }

    func testBoardingAtAStationTheFastestTrainPasses() throws {
        let route = try XCTUnwrap(LineStops.route(line: .tokaido, from: "odawara", to: "nagoya"))
        XCTAssertEqual(route.stationIDs, ["odawara", "nagoya"])
        XCTAssertEqual(route.totalMinutes, 64)
    }

    func testYamanoteGoesTheShortWayRound() throws {
        let short = try XCTUnwrap(LineStops.route(line: .yamanote, from: "tokyo", to: "yurakucho"))
        XCTAssertEqual(short.stationIDs, ["tokyo", "yurakucho"])
        XCTAssertEqual(short.totalMinutes, 2)

        let across = try XCTUnwrap(LineStops.route(line: .yamanote, from: "shinagawa", to: "tokyo"))
        XCTAssertEqual(across.stationIDs, ["shinagawa", "takanawa-gateway", "tamachi", "hamamatsucho",
                                           "shimbashi", "yurakucho", "tokyo"])
        XCTAssertEqual(across.totalMinutes, 12)

        let west = try XCTUnwrap(LineStops.route(line: .yamanote, from: "shinjuku", to: "shibuya"))
        XCTAssertEqual(west.stationIDs, ["shinjuku", "yoyogi", "harajuku", "shibuya"])
        XCTAssertEqual(west.minutes, [0, 2, 4, 6])
    }

    func testInvalidRequestsGiveNil() {
        XCTAssertNil(LineStops.route(line: .tokaido, from: "kyoto", to: "kyoto"))
        XCTAssertNil(LineStops.route(line: .tokaido, from: "tokyo", to: "sendai"))
        XCTAssertNil(LineStops.route(line: .joetsu, from: "tokyo", to: "gala-yuzawa"))
        XCTAssertNil(LineStops.route(line: .metroGinza, from: "shibuya", to: "asakusa"))
    }

    func testSegmentsAddUpToTheRide() throws {
        for line in LineStops.supportedLines {
            let ids = LineStops.stationIDs(on: line)
            guard let first = ids.first, let last = ids.last else { return XCTFail("\(line)") }
            for service in NapService.allCases {
                let route = try XCTUnwrap(LineStops.route(line: line, from: first, to: last, service: service))
                XCTAssertEqual(route.segmentMinutes.reduce(0, +), route.totalMinutes, accuracy: 1e-9, "\(line)")
                XCTAssertEqual(route.originID, first)
                XCTAssertEqual(route.destinationID, last)
            }
        }
    }

    func testRouteRoundTripsThroughJSON() throws {
        let route = try XCTUnwrap(LineStops.route(line: .hokuriku, from: "omiya", to: "toyama"))
        let decoded = try JSONDecoder().decode(NapRoute.self, from: JSONEncoder().encode(route))
        XCTAssertEqual(decoded, route)
    }
}
