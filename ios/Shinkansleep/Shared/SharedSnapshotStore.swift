//
//  SharedSnapshotStore.swift
//  Shinkansleep — Shared (app + widget extension)
//
//  The App Group "group.com.shinkansleep.app" as a tiny JSON store. The app writes a
//  `WidgetSnapshot` after every refresh (see `Services/SharedSnapshotPublisher.swift`);
//  widgets, the control and the Live Activity read it.
//
//  If the App Group is missing (e.g. capability not enabled in the developer portal yet),
//  `UserDefaults(suiteName:)` returns nil and we fall back to `.standard`: the app keeps
//  working and widgets simply show their placeholder.
//

import Foundation

enum AppGroup {
    static let identifier = "group.com.shinkansleep.app"

    /// The shared defaults, or `.standard` when the group is unavailable.
    static var defaults: UserDefaults {
        UserDefaults(suiteName: identifier) ?? .standard
    }

    /// True when the App Group container is reachable (entitlement present).
    static var isAvailable: Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) != nil
    }
}

enum SharedSnapshotStore {
    static let snapshotKey = "shared.widgetSnapshot.v1"
    static let sleepFocusKey = "shared.sleepFocus.v1"
    static let pendingRouteKey = "shared.pendingRoute.v1"

    // MARK: Snapshot

    static func read() -> WidgetSnapshot? {
        guard let data = AppGroup.defaults.data(forKey: snapshotKey),
              let snapshot = try? decoder.decode(WidgetSnapshot.self, from: data),
              snapshot.version == WidgetSnapshot.currentVersion
        else { return nil }
        return snapshot
    }

    /// Writes the snapshot. Returns false when encoding failed.
    @discardableResult
    static func write(_ snapshot: WidgetSnapshot) -> Bool {
        guard let data = try? encoder.encode(snapshot) else { return false }
        AppGroup.defaults.set(data, forKey: snapshotKey)
        return true
    }

    // MARK: Sleep Focus

    /// Written by `SleepFocusFilter` when the Focus changes.
    static var sleepFocus: SleepFocusState {
        get {
            guard let data = AppGroup.defaults.data(forKey: sleepFocusKey),
                  let state = try? decoder.decode(SleepFocusState.self, from: data)
            else { return .off }
            return state
        }
        set {
            guard let data = try? encoder.encode(newValue) else { return }
            AppGroup.defaults.set(data, forKey: sleepFocusKey)
        }
    }

    // MARK: Routing (controls / widgets → app)

    /// A screen the app should show next time it is in front ("status").
    static var pendingRoute: String? {
        get { AppGroup.defaults.string(forKey: pendingRouteKey) }
        set { AppGroup.defaults.set(newValue, forKey: pendingRouteKey) }
    }

    private static var encoder: JSONEncoder { JSONEncoder() }
    private static var decoder: JSONDecoder { JSONDecoder() }
}

/// What the Sleep Focus filter asked for.
struct SleepFocusState: Codable, Sendable, Equatable {
    /// Calm UI (dim, fewer animations).
    var calmInterface: Bool
    /// Deliver only essential notifications (alarm safety) as banners.
    var quietNotifications: Bool
    var updatedAt: Date

    static let off = SleepFocusState(calmInterface: false, quietNotifications: false, updatedAt: .distantPast)

    var isActive: Bool { calmInterface || quietNotifications }
}

/// Deep links the widgets and controls use.
enum PlatformLink {
    static let scheme = "shinkansleep"
    static let status = URL(string: "shinkansleep://status")!
    static let settings = URL(string: "shinkansleep://settings")!

    /// Opens the rider-report sheet for `line` (Live Activity "Report" button).
    static func report(_ line: ShinkansenLine) -> URL {
        URL(string: "shinkansleep://report?line=\(line.rawValue)")!
    }
}
