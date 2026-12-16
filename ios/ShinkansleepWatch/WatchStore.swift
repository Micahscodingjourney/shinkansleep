//
//  WatchStore.swift
//  ShinkansleepWatch
//
//  The latest `WatchContext` from the iPhone, kept in the watch's App Group so the
//  complications (ShinkansleepWatchWidgets) and a relaunched app see the same data. The
//  snapshot goes through `SharedSnapshotStore`, exactly like the iPhone widgets.
//

import Foundation
import Observation
import WidgetKit

@MainActor
@Observable
final class WatchStore {
    static let shared = WatchStore()

    static let contextKey = "watch.context.v1"

    private(set) var context: WatchContext?

    var snapshot: WidgetSnapshot? { context?.snapshot ?? SharedSnapshotStore.read() }

    private init() {
        if let data = AppGroup.defaults.data(forKey: Self.contextKey) {
            context = WatchContext.decode(data)
        }
    }

    /// Stores a context from the phone. Older contexts than the one we have are ignored.
    func apply(_ data: Data) {
        guard let incoming = WatchContext.decode(data) else { return }
        if let current = context, current.sentAt > incoming.sentAt { return }
        let changed = incoming.snapshot != context?.snapshot
        context = incoming
        AppGroup.defaults.set(data, forKey: Self.contextKey)
        SharedSnapshotStore.write(incoming.snapshot)
        if changed {
            WidgetCenter.shared.reloadAllTimelines()
        }
        SmartAlarmController.shared.contextChanged()
    }
}
