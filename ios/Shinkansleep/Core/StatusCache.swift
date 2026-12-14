//
//  StatusCache.swift
//  Shinkansleep — Core
//
//  Last known [LineStatus] for offline display and fail-safe decisions.
//  Freshness is always judged by each status's own `fetchedAt` (WakePlanner
//  treats >10 min as stale), so serving cached data can never shift an alarm
//  on old information.
//

import Foundation
import Observation

/// What the cache persists.
struct StatusSnapshot: Codable, Sendable, Equatable {
    var statuses: [LineStatus]
    /// When the app received this snapshot (not the backend fetch time).
    var receivedAt: Date
}

@Observable
@MainActor
final class StatusCache {
    nonisolated static let defaultKey = "shinkansleep.statusCache.v1"

    /// Latest status per line.
    private(set) var statuses: [ShinkansenLine: LineStatus]
    /// When the cache was last written by the app, nil if never.
    private(set) var lastUpdatedAt: Date?

    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = StatusCache.defaultKey) {
        self.defaults = defaults
        self.key = key
        let snapshot = Self.load(from: defaults, key: key)
        self.statuses = Self.index(snapshot?.statuses ?? [])
        self.lastUpdatedAt = snapshot?.receivedAt
    }

    func status(for line: ShinkansenLine) -> LineStatus? {
        statuses[line]
    }

    /// All cached statuses in `ShinkansenLine.allCases` order.
    var allStatuses: [LineStatus] {
        ShinkansenLine.allCases.compactMap { statuses[$0] }
    }

    /// Most recent backend `fetchedAt` across cached lines.
    var latestFetchedAt: Date? {
        statuses.values.map(\.fetchedAt).max()
    }

    /// Merges new statuses (per line). An incoming status replaces the cached one
    /// unless the cached one was fetched later (out-of-order responses/pushes).
    func store(_ incoming: [LineStatus], receivedAt: Date = Date()) {
        for status in incoming {
            if let existing = statuses[status.line], existing.fetchedAt > status.fetchedAt { continue }
            statuses[status.line] = status
        }
        lastUpdatedAt = receivedAt
        save()
    }

    func store(_ status: LineStatus, receivedAt: Date = Date()) {
        store([status], receivedAt: receivedAt)
    }

    /// True when `line` has no status or its status is older than `WakePlanner.staleAfter`.
    func isStale(_ line: ShinkansenLine, now: Date) -> Bool {
        guard let status = statuses[line] else { return true }
        return abs(now.timeIntervalSince(status.fetchedAt)) > WakePlanner.staleAfter
    }

    func clear() {
        statuses = [:]
        lastUpdatedAt = nil
        defaults.removeObject(forKey: key)
    }

    // MARK: Persistence

    private func save() {
        let snapshot = StatusSnapshot(statuses: allStatuses, receivedAt: lastUpdatedAt ?? Date())
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: key)
    }

    private static func load(from defaults: UserDefaults, key: String) -> StatusSnapshot? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(StatusSnapshot.self, from: data)
    }

    private static func index(_ list: [LineStatus]) -> [ShinkansenLine: LineStatus] {
        var result: [ShinkansenLine: LineStatus] = [:]
        for status in list {
            if let existing = result[status.line], existing.fetchedAt > status.fetchedAt { continue }
            result[status.line] = status
        }
        return result
    }
}
