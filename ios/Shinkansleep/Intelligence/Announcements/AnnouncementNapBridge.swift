//
//  AnnouncementNapBridge.swift
//  Shinkansleep — Intelligence/Announcements
//
//  Wave 3 (listen), docs/WAVE3.md §4: hands a heard "次は京都" / "まもなく京都" to the running nap
//  alarm. `NapAlarmService.replan` passes every plan through `applied(to:napID:now:)`, which can
//  only pull the alarm in (`AnnouncementNapRule.applying`): an announcement never makes a nap
//  alarm later, and never touches the morning alarm.
//
//  The cap is kept per nap (by id) in UserDefaults so a relaunch mid-nap keeps it.
//

import Foundation

@MainActor
enum AnnouncementNapBridge {
    private struct Cap: Codable, Equatable {
        var napID: UUID
        var wakeAt: Date
    }

    private static let key = "shinkansleep.announcements.napCap.v1"
    private static var current: Cap? = load()

    /// Asks the nap `napID` to ring by `wakeAt` at the latest. Keeps the earliest offer.
    static func offer(_ wakeAt: Date, napID: UUID) {
        if let current, current.napID == napID, current.wakeAt <= wakeAt { return }
        let cap = Cap(napID: napID, wakeAt: wakeAt)
        current = cap
        if let data = try? JSONEncoder().encode(cap) { UserDefaults.standard.set(data, forKey: key) }
    }

    /// The cap for this nap, if any.
    static func wakeAt(napID: UUID) -> Date? {
        guard let current, current.napID == napID else { return nil }
        return current.wakeAt
    }

    /// `plan` with the cap applied (earlier only).
    static func applied(to plan: NapPlan, napID: UUID, now: Date) -> NapPlan {
        AnnouncementNapRule.applying(cap: wakeAt(napID: napID), to: plan, now: now)
    }

    static func clear() {
        current = nil
        UserDefaults.standard.removeObject(forKey: key)
    }

    private static func load() -> Cap? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Cap.self, from: data)
    }
}
