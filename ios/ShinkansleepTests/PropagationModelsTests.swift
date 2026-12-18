//
//  PropagationModelsTests.swift
//  ShinkansleepTests
//
//  Wave 3 (graph): decoding `GET /v1/propagation?line=`, the "should we tell the user" rule
//  (p ≥ 0.5 at 30 min while the user's line is still normal, all fresh) and the cache.
//

import Foundation
import Testing
@testable import Shinkansleep

private let now = PropagationDates.parse("2026-12-18T07:05:00.000Z")!

private func json(line: String = "tokaidoLine", generatedAt: String = "2026-12-18T07:04:30.000Z",
                  source: String = "diffusion", p15: Double = 0.42, p30: Double = 0.61, p60: Double = 0.55,
                  upstream: String = #"[{"line":"yamanote","delayMin":20,"via":"shinagawa"},{"line":"narnia","delayMin":5,"via":"x"}]"#) -> Data {
    """
    {"line":"\(line)","generatedAt":"\(generatedAt)","source":"\(source)",
     "horizons":[{"min":60,"p":\(p60)},{"min":15,"p":\(p15)},{"min":30,"p":\(p30)}],
     "upstream":\(upstream),"modelVersion":"diffusion-v1"}
    """.data(using: .utf8)!
}

private func forecast(_ data: Data = json(), line: ShinkansenLine = .tokaidoLine) -> PropagationForecast {
    PropagationWire.parse(data, expecting: line)!
}

private func status(_ kind: LineStatusKind, line: ShinkansenLine = .tokaidoLine, age: TimeInterval = 60) -> LineStatus {
    LineStatus(line: line, kind: kind, delayMinutes: kind == .delayed ? 15 : nil, message: nil, source: "jreast",
               fetchedAt: now.addingTimeInterval(-age))
}

@Suite("PropagationModels")
struct PropagationModelsTests {

    // MARK: Decoding

    @Test func decodesTheContract() {
        let f = forecast()
        #expect(f.line == .tokaidoLine)
        #expect(f.source == .diffusion)
        #expect(f.modelVersion == "diffusion-v1")
        #expect(f.horizons.map(\.minutes) == [15, 30, 60])
        #expect(f.p(at: 30) == 0.61)
        #expect(f.p(at: 45) == nil)
        // Unknown upstream lines are skipped.
        #expect(f.upstream == [PropagationUpstream(line: .yamanote, delayMinutes: 20, via: "shinagawa")])
        #expect(f.generatedAt == PropagationDates.parse("2026-12-18T07:04:30Z"))
    }

    @Test func decodesTheGnnSourceAndSuspendedUpstream() {
        let f = forecast(json(source: "gnn", upstream: #"[{"line":"yamanote","delayMin":null,"via":"tokyo"}]"#))
        #expect(f.source == .gnn)
        #expect(f.upstream.first?.delayMinutes == nil)
    }

    @Test func rejectsBodiesOutsideTheContract() {
        #expect(PropagationWire.parse(json(line: "yamanote"), expecting: .tokaidoLine) == nil)
        #expect(PropagationWire.parse(json(source: "magic"), expecting: .tokaidoLine) == nil)
        #expect(PropagationWire.parse(json(p30: 1.4), expecting: .tokaidoLine) == nil)
        #expect(PropagationWire.parse(json(generatedAt: "yesterday"), expecting: .tokaidoLine) == nil)
        #expect(PropagationWire.parse(Data("{}".utf8), expecting: .tokaidoLine) == nil)
        #expect(PropagationWire.parse(Data(#"{"error":"unsupported_line"}"#.utf8), expecting: .tokaidoLine) == nil)
    }

    // MARK: The rule

    @Test func tellsWhenLikelyAndTheLineIsStillNormal() {
        let alert = PropagationAdvisor.alert(forecast(), status: status(.normal), now: now)
        #expect(alert != nil)
        #expect(alert?.line == .tokaidoLine)
        #expect(alert?.minutes == 30) // p15 0.42 < 0.5, p30 0.61
        #expect(alert?.percent == 61)
        #expect(alert?.upstream?.line == .yamanote)
        #expect(alert?.upstream?.via == "shinagawa")
    }

    @Test func saysFifteenMinutesWhenAlreadyLikelyThen() {
        let alert = PropagationAdvisor.alert(forecast(json(p15: 0.7, p30: 0.8)), status: status(.normal), now: now)
        #expect(alert?.minutes == 15)
    }

    @Test func thresholdIsInclusiveAtHalf() {
        #expect(PropagationAdvisor.shouldTell(forecast(json(p30: 0.5)), status: status(.normal), now: now))
        #expect(!PropagationAdvisor.shouldTell(forecast(json(p30: 0.49)), status: status(.normal), now: now))
        // A high 60-min value alone does not count: the rule reads 30 min.
        #expect(!PropagationAdvisor.shouldTell(forecast(json(p15: 0.1, p30: 0.3, p60: 0.9)), status: status(.normal), now: now))
    }

    @Test func staysQuietUnlessTheLineIsNormalNow() {
        let f = forecast()
        for kind in [LineStatusKind.delayed, .suspended, .notice, .unknown] {
            #expect(!PropagationAdvisor.shouldTell(f, status: status(kind), now: now))
        }
        #expect(!PropagationAdvisor.shouldTell(f, status: nil, now: now))
        #expect(!PropagationAdvisor.shouldTell(f, status: status(.normal, line: .yamanote), now: now))
    }

    @Test func staysQuietOnStaleData() {
        // Status older than 10 min.
        #expect(!PropagationAdvisor.shouldTell(forecast(), status: status(.normal, age: 11 * 60), now: now))
        // Forecast older than 10 min.
        #expect(!PropagationAdvisor.shouldTell(forecast(json(generatedAt: "2026-12-18T06:50:00Z")), status: status(.normal), now: now))
        // Forecast from the future (clock skew beyond 5 min).
        #expect(!PropagationAdvisor.shouldTell(forecast(json(generatedAt: "2026-12-18T07:20:00Z")), status: status(.normal), now: now))
    }

    @Test func ordersAlertsByLikelihood() {
        let a = forecast(json(p30: 0.55))
        let b = forecast(json(line: "keihinTohoku", p30: 0.9), line: .keihinTohoku)
        let c = forecast(json(line: "yokosuka", p30: 0.2), line: .yokosuka)
        let alerts = PropagationAdvisor.alerts(
            lines: [.tokaidoLine, .keihinTohoku, .yokosuka, .tokaidoLine],
            forecasts: [.tokaidoLine: a, .keihinTohoku: b, .yokosuka: c],
            statuses: [.tokaidoLine: status(.normal), .keihinTohoku: status(.normal, line: .keihinTohoku),
                       .yokosuka: status(.normal, line: .yokosuka)],
            now: now)
        #expect(alerts.map(\.line) == [.keihinTohoku, .tokaidoLine])
    }

    // MARK: Cache

    @Test func cacheRefetchesAfterTwoMinutesAndDropsFailures() {
        var cache = PropagationCache()
        #expect(cache.needsFetch(.tokaidoLine, now: now))
        cache.store(forecast(), fetchedAt: now)
        #expect(!cache.needsFetch(.tokaidoLine, now: now.addingTimeInterval(60)))
        #expect(cache.needsFetch(.tokaidoLine, now: now.addingTimeInterval(121)))
        #expect(cache.forecasts[.tokaidoLine] != nil)
        cache.markFailed(.tokaidoLine, at: now.addingTimeInterval(130))
        #expect(cache.forecasts[.tokaidoLine] == nil)
        cache.store(forecast(), fetchedAt: now)
        cache.keep(only: [.yamanote])
        #expect(cache.forecasts.isEmpty)
    }
}
