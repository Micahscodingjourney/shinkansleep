//
//  LocationService.swift
//  Shinkansleep — Services
//
//  Opt-in location triggers (Settings → "Leave-home reminders"):
//  - Home is set once with "Use current location" (stored as two numbers in AppSettings).
//  - Two CLMonitor (iOS 17) geofences: home and the plan's departure station.
//  - "Time to leave" is a local notification at the journey's "Leave home" time, using the
//    real walk (home → station distance when both are known, else the walk minutes from
//    Settings). Leaving home before then cancels it.
//  - Arriving inside the station geofence posts "You're at the station" with the departure.
//
//  Nothing here changes an alarm. Station coordinates are an optional input: see
//  `stationCoordinate(for:)`.
//

import CoreLocation
import Foundation
import Observation

@MainActor
@Observable
final class LocationService {
    enum Access: Sendable, Equatable { case notDetermined, whenInUse, always, denied }

    enum Region: String, Sendable { case home, station }

    private(set) var access: Access = .notDetermined
    private(set) var isMonitoring = false
    private(set) var lastError: String?

    /// Called on geofence changes: (region, inside).
    @ObservationIgnored var onRegionEvent: (@MainActor (Region, Bool) -> Void)?

    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var monitored: Monitored?

    private struct Monitored: Equatable {
        var home: SavedCoordinate?
        var station: SavedCoordinate?
    }

    /// Geofence radius around home (metres).
    nonisolated static let homeRadius: CLLocationDistance = 150
    /// Geofence radius around the departure station (metres); stations are big.
    nonisolated static let stationRadius: CLLocationDistance = 250

    init() {
        refreshAccess()
    }

    func refreshAccess() {
        switch manager.authorizationStatus {
        case .notDetermined: access = .notDetermined
        case .authorizedWhenInUse: access = .whenInUse
        case .authorizedAlways: access = .always
        case .denied, .restricted: access = .denied
        @unknown default: access = .denied
        }
    }

    /// Asks for When In Use, then (on a later tap) Always, which geofences need in the background.
    func requestAccess() {
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse: manager.requestAlwaysAuthorization()
        default: break
        }
    }

    /// One location fix for "Use current location", or nil after 15 s / on error.
    func currentLocation() async -> SavedCoordinate? {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
        let fix = await Self.oneFix(timeout: .seconds(15))
        refreshAccess()
        if fix == nil { lastError = "Couldn't get your location. Try again outside or near a window." }
        else { lastError = nil }
        return fix
    }

    // MARK: Station coordinates

    /// Approximate coordinates of the plan's departure station, if known.
    ///
    /// TODO(station-coordinates): `StationCatalog.match(name: plan.departureStation)` already
    /// finds the station; it has no coordinates yet. Add verified lat/lon (to ~100 m, from an
    /// authoritative source such as the operators' station pages or GSI data) to the catalog
    /// rows and return them here. Unverified coordinates would put the "You're at the station"
    /// geofence in the wrong place, so until then station geofences and the computed walk are
    /// off and the walk minutes from Settings are used.
    @ObservationIgnored var stationCoordinateProvider: (@MainActor (TrainPlan) -> SavedCoordinate?)?

    func stationCoordinate(for plan: TrainPlan) -> SavedCoordinate? {
        stationCoordinateProvider?(plan)
    }

    /// Walking minutes from home to the station when both are known.
    func walkMinutes(home: SavedCoordinate?, station: SavedCoordinate?) -> Int? {
        guard let home, let station else { return nil }
        let a = CLLocation(latitude: home.latitude, longitude: home.longitude)
        let b = CLLocation(latitude: station.latitude, longitude: station.longitude)
        return NightBefore.walkMinutes(straightLineMetres: a.distance(from: b))
    }

    // MARK: Monitoring

    /// Starts (or restarts) geofences for `home` and `station`; stops when both are nil.
    func configure(home: SavedCoordinate?, station: SavedCoordinate?) async {
        let wanted = Monitored(home: home, station: station)
        if wanted == monitored, monitorTask != nil { return }
        await stop()
        guard home != nil || station != nil else { return }
        monitored = wanted
        isMonitoring = true
        let handler: @MainActor @Sendable (String, Bool) -> Void = { [weak self] identifier, inside in
            guard let region = Region(rawValue: identifier) else { return }
            self?.onRegionEvent?(region, inside)
        }
        monitorTask = Task {
            await Self.runMonitor(home: home, station: station, handler: handler)
        }
    }

    func stop() async {
        guard let task = monitorTask else { return }
        task.cancel()
        await task.value
        monitorTask = nil
        monitored = nil
        isMonitoring = false
    }

    // MARK: CoreLocation bridge (nonisolated, Sendable values only)

    private nonisolated static let monitorName = "shinkansleep.geofences"

    private nonisolated static func runMonitor(home: SavedCoordinate?, station: SavedCoordinate?,
                                               handler: @escaping @MainActor @Sendable (String, Bool) -> Void) async {
        let monitor = await CLMonitor(monitorName)
        for identifier in await monitor.identifiers {
            await monitor.remove(identifier)
        }
        if let home {
            let condition = CLMonitor.CircularGeographicCondition(
                center: CLLocationCoordinate2D(latitude: home.latitude, longitude: home.longitude),
                radius: homeRadius)
            await monitor.add(condition, identifier: Region.home.rawValue, assuming: .satisfied)
        }
        if let station {
            let condition = CLMonitor.CircularGeographicCondition(
                center: CLLocationCoordinate2D(latitude: station.latitude, longitude: station.longitude),
                radius: stationRadius)
            await monitor.add(condition, identifier: Region.station.rawValue, assuming: .unsatisfied)
        }
        do {
            for try await event in await monitor.events {
                if Task.isCancelled { break }
                let inside = event.state == .satisfied
                await handler(event.identifier, inside)
            }
        } catch {
            // Monitoring ended (cancelled or denied); Settings shows the access state.
        }
    }

    private nonisolated static func oneFix(timeout: Duration) async -> SavedCoordinate? {
        await withTaskGroup(of: SavedCoordinate?.self) { group in
            group.addTask {
                do {
                    for try await update in CLLocationUpdate.liveUpdates() {
                        if let location = update.location,
                           location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 200 {
                            return SavedCoordinate(latitude: location.coordinate.latitude,
                                                   longitude: location.coordinate.longitude)
                        }
                        if Task.isCancelled { return nil }
                    }
                } catch {}
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
