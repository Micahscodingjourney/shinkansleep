//
//  SharedSnapshotPublisher.swift
//  Shinkansleep — Services
//
//  Writes the widget snapshot to the App Group after every refresh and asks WidgetKit to
//  reload timelines and controls, throttled: right away when something a widget shows has
//  changed (an alarm time, a status, a plan), otherwise at most every 15 minutes, and never
//  more than once per 30 seconds (later changes are coalesced into one deferred reload).
//

import Foundation
import WidgetKit

@MainActor
final class SharedSnapshotPublisher {
    static let minimumReloadInterval: TimeInterval = 30
    static let quietReloadInterval: TimeInterval = 15 * 60

    private var lastFingerprint: String?
    private var lastReloadAt: Date?
    private var deferredReload: Task<Void, Never>?

    func publish(_ snapshot: WidgetSnapshot, now: Date = Date()) {
        guard SharedSnapshotStore.write(snapshot) else { return }
        let fingerprint = Self.fingerprint(snapshot)
        let changed = fingerprint != lastFingerprint
        lastFingerprint = fingerprint
        let sinceReload = lastReloadAt.map { now.timeIntervalSince($0) } ?? .infinity
        guard changed || sinceReload >= Self.quietReloadInterval else { return }
        if sinceReload >= Self.minimumReloadInterval {
            reloadNow(at: now)
        } else if deferredReload == nil {
            let wait = Self.minimumReloadInterval - sinceReload
            deferredReload = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                self?.reloadNow(at: Date())
            }
        }
    }

    private func reloadNow(at now: Date) {
        deferredReload?.cancel()
        deferredReload = nil
        lastReloadAt = now
        WidgetCenter.shared.reloadAllTimelines()
        ControlCenter.shared.reloadAllControls()
    }

    /// What widgets visibly depend on (not fetch timestamps, which change on every refresh).
    static func fingerprint(_ snapshot: WidgetSnapshot) -> String {
        var parts: [String] = []
        for entry in snapshot.plans {
            parts.append([
                entry.plan.id.uuidString, entry.plan.label, entry.plan.line.rawValue,
                "\(entry.plan.isEnabled)",
                "\(entry.alarmAt?.timeIntervalSince1970 ?? 0)",
                "\(entry.decision?.wakeAt.timeIntervalSince1970 ?? 0)",
                entry.decision?.reason ?? "-",
                "\(entry.skippedOccurrence?.timeIntervalSince1970 ?? 0)",
            ].joined(separator: "|"))
        }
        for status in snapshot.statuses {
            parts.append("\(status.line.rawValue):\(status.kind.rawValue):\(status.delayMinutes ?? -1)")
        }
        parts.append(snapshot.liveryID)
        parts.append("\(snapshot.sleepFocusActive)")
        parts.append(snapshot.fetchError == nil ? "ok" : "error")
        return parts.joined(separator: "\n")
    }
}
