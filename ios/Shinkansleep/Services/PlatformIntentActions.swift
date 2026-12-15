//
//  PlatformIntentActions.swift
//  Shinkansleep — Services
//
//  App-side bodies of the platform intents in `Shared/PlatformIntents.swift`
//  (RefreshStatusIntent, ToggleTomorrowAlarmIntent, OpenStatusIntent). App target only.
//

import Foundation

@MainActor
enum PlatformIntentActions {
    static func refresh() async {
        await AppServices.shared.refresh.refresh(trigger: .manual)
    }

    static func toggleTomorrow() async {
        await AppServices.shared.platform.toggleTomorrow()
    }

    static func openStatus() async {
        SharedSnapshotStore.pendingRoute = nil
        AppServices.shared.platform.pendingRoute = "status"
    }
}
