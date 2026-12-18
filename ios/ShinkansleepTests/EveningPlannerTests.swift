//
//  EveningPlannerTests.swift
//  ShinkansleepTests
//
//  Wave 2 (evening, docs/WAVE2.md §7): `PlanKind` decoding (old plans are morning plans), the
//  rule that evening plans never get a wake alarm, `/v1/last-train` decoding, and the
//  evening planner: tonight's window, leave time, card states, nudges and their rate limit,
//  and the location helpers. Asia/Tokyo calendar; 2026-12-18 is a Friday (weekday 6).
//

import Foundation
import Testing
@testable import Shinkansleep

private let tokyo: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
    calendar.locale = Locale(identifier: "en_US_POSIX")
    return calendar
}()

/// Friday 2026-12-18 at hh:mm JST (hour 24+ rolls into Saturday).
private func at(_ hour: Int, _ minute: Int) -> Date {
    let day = tokyo.date(from: DateComponents(year: 2026, month: 12, day: 18))!
    return day.addingTimeInterval(TimeInterval(hour * 3600 + minute * 60))
}

private func plan(kind: PlanKind, weekdays: Set<Int> = TrainPlan.weekdaysMonToFri, enabled: Bool = true) -> TrainPlan {
    var plan = TrainPlan.sample()
    plan.kind = kind
    plan.weekdays = weekdays
    plan.isEnabled = enabled
    plan.departureStation = "Shibuya"
    plan.arrivalStation = "Kita-senju"
    return plan
}

/// Shibuya 23:41 (Ginza) → Ueno 00:10, Ueno 00:14 (Hibiya) → Kita-senju 00:21; be at Shibuya by 23:38.
private func connection(firstDeparture: Date = at(23, 41), leaveBy: Date? = nil,
                        lost: Bool = false) -> LastTrainConnection {
    let shift = firstDeparture.timeIntervalSince(at(23, 41))
    return LastTrainConnection(
        from: "shibuya", to: "kita-senju", serviceDate: "2026-12-18",
        legs: [
            .init(line: "metroGinza", from: "shibuya", to: "ueno", departs: firstDeparture,
                  arrives: at(24, 10).addingTimeInterval(shift), trainNumber: "A2341", delayMin: 0),
            .init(line: "metroHibiya", from: "ueno", to: "kita-senju", departs: at(24, 14),
                  arrives: at(24, 21), trainNumber: "B0014", delayMin: 0),
        ],
        leaveBy: leaveBy ?? firstDeparture.addingTimeInterval(-3 * 60),
        source: "odpt",
        live: .init(delayed: lost, lostConnection: lost, scheduledLeaveBy: nil, note: nil),
        generatedAt: at(21, 0))
}

// MARK: - PlanKind and the wake alarm

@Suite("Plan kind")
struct PlanKindTests {
    @Test("Plans saved before evening mode decode as morning plans")
    func oldPlansAreMorning() throws {
        let data = try JSONEncoder().encode(TrainPlan.sample())
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "kind")
        let old = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(TrainPlan.self, from: old)
        #expect(decoded.kind == .morning)
        #expect(decoded.createsWakeAlarm)
    }

    @Test("An unknown kind from a newer app falls back to morning")
    func unknownKindIsMorning() throws {
        let data = try JSONEncoder().encode(TrainPlan.sample())
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["kind"] = "afternoonNap"
        let decoded = try JSONDecoder().decode(TrainPlan.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.kind == .morning)
    }

    @Test("Evening plans round-trip")
    func eveningRoundTrip() throws {
        let evening = plan(kind: .evening)
        let decoded = try JSONDecoder().decode(TrainPlan.self, from: JSONEncoder().encode(evening))
        #expect(decoded.kind == .evening)
        #expect(decoded == evening)
    }

    @Test("Evening plans never get a wake alarm; morning plans keep theirs")
    func eveningPlansNeverWake() {
        let morning = plan(kind: .morning)
        let evening = plan(kind: .evening)
        let alarmPlans = EveningPlanner.wakeAlarmPlans([morning, evening, plan(kind: .evening, weekdays: [])])
        #expect(alarmPlans.map(\.id) == [morning.id])
        #expect(!evening.createsWakeAlarm)
        #expect(EveningPlanner.wakeAlarmPlans([evening]).isEmpty)
    }

    @Test("A sanitized evening plan stays an evening plan")
    func sanitizeKeepsKind() {
        #expect(plan(kind: .evening).sanitized().kind == .evening)
    }
}

// MARK: - /v1/last-train decoding

@Suite("Last train JSON")
struct LastTrainDecodingTests {
    static let body = """
    {"from":"shibuya","to":"kita-senju","serviceDate":"2026-12-18",
     "legs":[{"line":"metroGinza","from":"shibuya","to":"ueno","departs":"2026-12-18T14:41:00.000Z",
              "arrives":"2026-12-18T15:10:00.000Z","trainNumber":"A2341","delayMin":0},
             {"line":"metroHibiya","from":"ueno","to":"kita-senju","departs":"2026-12-18T15:14:00.000Z",
              "arrives":"2026-12-18T15:21:00.000Z","trainNumber":"B0014","delayMin":0}],
     "leaveBy":"2026-12-18T14:38:00.000Z","source":"odpt",
     "live":{"delayed":false,"lostConnection":false,"scheduledLeaveBy":null,"note":null},
     "generatedAt":"2026-12-18T12:00:00.000Z"}
    """

    @Test("Decodes the documented shape with fractional-second dates")
    func decodesBackendBody() throws {
        let decoded = try LastTrain.decode(Data(Self.body.utf8))
        #expect(decoded.legs.count == 2)
        #expect(decoded.legs[0].railLine == .metroGinza)
        #expect(decoded.firstDeparture == at(23, 41))
        #expect(decoded.finalArrival == at(24, 21))
        #expect(decoded.leaveBy == at(23, 38))
        #expect(decoded.changes == ["ueno"])
        #expect(decoded.isConsistent)
        #expect(decoded == connection())
    }

    @Test("Tolerates missing optional fields and plain ISO dates")
    func tolerant() throws {
        let minimal = """
        {"from":"a","to":"b","legs":[{"line":"futureLine","from":"a","to":"b",
          "departs":"2026-12-18T14:41:00Z","arrives":"2026-12-18T15:00:00Z"}],
         "leaveBy":"2026-12-18T14:38:00Z","source":"odpt","live":{"delayed":true}}
        """
        let decoded = try LastTrain.decode(Data(minimal.utf8))
        #expect(decoded.legs[0].railLine == nil)
        #expect(decoded.legs[0].delayMin == 0)
        #expect(decoded.live.delayed)
        #expect(!decoded.live.lostConnection)
        #expect(decoded.isConsistent)
    }

    @Test("Broken chains are not trusted")
    func inconsistent() {
        var broken = connection()
        broken.legs[1].from = "ginza"
        #expect(!broken.isConsistent)
        var late = connection()
        late.leaveBy = at(23, 45)
        #expect(!late.isConsistent)
        var empty = connection()
        empty.legs = []
        #expect(!empty.isConsistent)
        var missed = connection()
        missed.legs[1].departs = at(24, 5)
        #expect(!missed.isConsistent)
    }

    @Test("Station slugs come from the catalog")
    func slugs() {
        #expect(LastTrain.stationSlug(for: "Akasaka-mitsuke") == "akasaka-mitsuke")
        #expect(LastTrain.stationName("shibuya") == "Shibuya")
        #expect(LastTrain.stationName("nowhere-st") == "nowhere-st")
    }
}

// MARK: - Evening planner

@Suite("Evening planner")
struct EveningPlannerTests {
    @Test("After midnight still belongs to last night")
    func eveningDay() {
        let friday = tokyo.startOfDay(for: at(12, 0))
        #expect(EveningPlanner.eveningDay(containing: at(23, 0), calendar: tokyo) == friday)
        #expect(EveningPlanner.eveningDay(containing: at(24, 30), calendar: tokyo) == friday)
        #expect(EveningPlanner.eveningDay(containing: at(27, 30), calendar: tokyo) != friday)
    }

    @Test("Only enabled evening plans for tonight's weekday are guarded, from 20:00 to 03:00")
    func guardWindow() {
        let weekdays = plan(kind: .evening)
        let saturdays = plan(kind: .evening, weekdays: [7])
        let everyEvening = plan(kind: .evening, weekdays: [])
        let off = plan(kind: .evening, enabled: false)
        let morning = plan(kind: .morning)
        let all = [weekdays, saturdays, everyEvening, off, morning]
        #expect(EveningPlanner.plansToGuard(all, now: at(19, 59), calendar: tokyo).isEmpty)
        #expect(EveningPlanner.plansToGuard(all, now: at(21, 0), calendar: tokyo).map(\.id) == [weekdays.id, everyEvening.id])
        // 00:30 Saturday is still Friday evening.
        #expect(EveningPlanner.plansToGuard(all, now: at(24, 30), calendar: tokyo).map(\.id) == [weekdays.id, everyEvening.id])
        #expect(EveningPlanner.plansToGuard(all, now: at(27, 0), calendar: tokyo).isEmpty)
    }

    @Test("The card shows from 21:00")
    func cardWindow() {
        #expect(!EveningPlanner.showsCard(now: at(20, 59), calendar: tokyo))
        #expect(EveningPlanner.showsCard(now: at(21, 0), calendar: tokyo))
        #expect(EveningPlanner.showsCard(now: at(25, 0), calendar: tokyo))
    }

    @Test("Last train tonight 23:41, leave by 23:20 with an 18 min walk")
    func cardStates() {
        let last = connection()
        #expect(EveningPlanner.leaveTime(for: last, walkMinutes: 18) == at(23, 20))
        #expect(EveningPlanner.cardState(connection: last, walkMinutes: 18, now: at(22, 0))
                == .upcoming(lastTrain: at(23, 41), leaveAt: at(23, 20), minutesLeft: 80))
        #expect(EveningPlanner.cardState(connection: last, walkMinutes: 18, now: at(23, 25))
                == .leaveNow(lastTrain: at(23, 41), leaveAt: at(23, 20)))
        #expect(EveningPlanner.cardState(connection: last, walkMinutes: 18, now: at(23, 41))
                == .gone(lastTrain: at(23, 41)))
        var broken = last
        broken.legs = []
        #expect(EveningPlanner.cardState(connection: broken, walkMinutes: 18, now: at(22, 0)) == nil)
    }

    @Test("Heads-up 20 min before the leave time, then leave now")
    func nudgesOnTime() {
        let nudges = EveningPlanner.nudges(connection: connection(), walkMinutes: 18, now: at(22, 0),
                                           previousLeaveAt: nil, isHome: false)
        #expect(nudges.map(\.kind) == [.headsUp, .leaveNow])
        #expect(nudges.map(\.fireAt) == [at(23, 0), at(23, 20)])
    }

    @Test("Already home: no nudges. Train gone: no nudges.")
    func noNudges() {
        #expect(EveningPlanner.nudges(connection: connection(), walkMinutes: 18, now: at(22, 0),
                                      previousLeaveAt: nil, isHome: true).isEmpty)
        #expect(EveningPlanner.nudges(connection: connection(), walkMinutes: 18, now: at(23, 42),
                                      previousLeaveAt: nil, isHome: false).isEmpty)
    }

    @Test("A late rider still gets 'leave now' right away, within the grace")
    func lateRider() {
        let nudges = EveningPlanner.nudges(connection: connection(), walkMinutes: 18, now: at(23, 23),
                                           previousLeaveAt: nil, isHome: false)
        #expect(nudges.map(\.kind) == [.leaveNow])
        #expect(nudges.first?.fireAt == at(23, 23))
        #expect(EveningPlanner.nudges(connection: connection(), walkMinutes: 18, now: at(23, 26),
                                      previousLeaveAt: nil, isHome: false).isEmpty)
    }

    @Test("A delay that moves the chain earlier tells the rider at once")
    func changedConnection() {
        // Live: the 23:28 instead of the 23:41; we had told them 23:20.
        let live = connection(firstDeparture: at(23, 28), lost: true)
        let nudges = EveningPlanner.nudges(connection: live, walkMinutes: 18, now: at(22, 30),
                                           previousLeaveAt: at(23, 20), isHome: false)
        #expect(nudges.first?.kind == .changed)
        #expect(nudges.first?.fireAt == at(22, 30))
        #expect(nudges.contains { $0.kind == .leaveNow && $0.fireAt == at(23, 7) })
        // A one-minute wobble is not worth a notification.
        let wobble = EveningPlanner.nudges(connection: connection(), walkMinutes: 18, now: at(22, 30),
                                           previousLeaveAt: at(23, 21), isHome: false)
        #expect(!wobble.contains { $0.kind == .changed })
    }

    @Test("Rate limit: at most three a night, ten minutes apart, 'leave now' first")
    func rateLimit() {
        let night = tokyo.startOfDay(for: at(12, 0))
        var log = EveningPlanner.NudgeLog(eveningDay: night)
        let first = EveningPlanner.nudges(connection: connection(), walkMinutes: 18, now: at(22, 0),
                                          previousLeaveAt: nil, isHome: false)
        let admitted = log.admit(first, now: at(22, 0))
        #expect(admitted.count == 2)
        log.commit(admitted, now: at(22, 0))
        #expect(log.leaveAt == at(23, 20))

        // 23:05: heads-up delivered. A delay moves the leave time to 23:10: "changed" (now) is
        // 5 min after the heads-up, so it waits; "leave now" at 23:10 is in.
        let live = connection(firstDeparture: at(23, 31), lost: true)
        let later = EveningPlanner.nudges(connection: live, walkMinutes: 18, now: at(23, 5),
                                          previousLeaveAt: log.leaveAt, isHome: false)
        #expect(later.map(\.kind) == [.changed, .leaveNow])
        let admittedLater = log.admit(later, now: at(23, 5))
        #expect(admittedLater.map(\.kind) == [.leaveNow])
        log.commit(admittedLater, now: at(23, 5))
        #expect(log.fireDates == [at(23, 0), at(23, 10)])

        // Never more than three a night.
        let crowded = [at(23, 30), at(23, 45), at(24, 0)].map {
            EveningPlanner.Nudge(kind: .headsUp, fireAt: $0, leaveAt: $0, lastTrain: $0)
        }
        #expect(log.admit(crowded, now: at(23, 20)).count == 1)
    }

    @Test("A new evening starts a fresh log")
    func freshLog() {
        let night = tokyo.startOfDay(for: at(12, 0))
        let old = EveningPlanner.NudgeLog(eveningDay: night.addingTimeInterval(-86_400), fireDates: [at(-1, 0)], leaveAt: nil)
        #expect(EveningPlanner.NudgeLog.tonight(old, eveningDay: night).fireDates.isEmpty)
        let current = EveningPlanner.NudgeLog(eveningDay: night, fireDates: [at(23, 0)], leaveAt: nil)
        #expect(EveningPlanner.NudgeLog.tonight(current, eveningDay: night) == current)
    }

    @Test("Refetch every 15 min, every 5 min close to the leave time")
    func refetch() {
        #expect(EveningPlanner.shouldFetch(lastFetch: nil, leaveAt: nil, now: at(21, 0)))
        #expect(!EveningPlanner.shouldFetch(lastFetch: at(21, 0), leaveAt: at(23, 20), now: at(21, 10)))
        #expect(EveningPlanner.shouldFetch(lastFetch: at(21, 0), leaveAt: at(23, 20), now: at(21, 15)))
        #expect(!EveningPlanner.shouldFetch(lastFetch: at(23, 0), leaveAt: at(23, 20), now: at(23, 4)))
        #expect(EveningPlanner.shouldFetch(lastFetch: at(23, 0), leaveAt: at(23, 20), now: at(23, 5)))
    }

    @Test("Home geofence and walk from the rider's position")
    func location() {
        let shibuya = EveningPlanner.GeoPoint(latitude: 35.6580, longitude: 139.7016)
        let nearby = EveningPlanner.GeoPoint(latitude: 35.6590, longitude: 139.7016) // ~111 m north
        let ebisu = EveningPlanner.GeoPoint(latitude: 35.6467, longitude: 139.7101)
        let metres = EveningPlanner.distanceMetres(shibuya, nearby)
        #expect(metres > 100 && metres < 120)
        #expect(EveningPlanner.isAtHome(fix: nearby, home: shibuya, radiusMetres: 150))
        #expect(!EveningPlanner.isAtHome(fix: ebisu, home: shibuya, radiusMetres: 150))
        #expect(!EveningPlanner.isAtHome(fix: nil, home: shibuya, radiusMetres: 150))
        #expect(EveningPlanner.walkMinutes(fix: nil, station: shibuya, fallback: 12) == 12)
        let walk = EveningPlanner.walkMinutes(fix: ebisu, station: shibuya, fallback: 12)
        #expect(walk == NightBefore.walkMinutes(straightLineMetres: EveningPlanner.distanceMetres(ebisu, shibuya)))
        #expect(walk > 10)
    }
}
