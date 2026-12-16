//
//  AppSettings.swift
//  Shinkansleep — Services
//
//  User-facing settings persisted in UserDefaults.
//

import Foundation
import Observation

@MainActor
@Observable
final class AppSettings {
    /// The delay server this build talks to. Comes from the `SHINKANSLEEP_BACKEND_URL` build setting
    /// (Info.plist key `ShinkansleepBackendURL`): the hosted HTTPS server in both Debug and Release.
    static let defaultBackendURL: URL = {
        if let raw = Bundle.main.object(forInfoDictionaryKey: "ShinkansleepBackendURL") as? String,
           let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
           url.scheme != nil, url.host() != nil {
            return url
        }
        return URL(string: "http://localhost:8787")!
    }()

    /// Whether the backend URL can be changed in Settings. Only in Debug builds: App Store builds
    /// always use the hosted server, so a stale local address can't break a real user's alarms.
    static var allowsBackendOverride: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    private enum Key {
        static let backendURL = "settings.backendURL"
        static let demoDelay = "settings.demoDelayEnabled"
        static let onboarded = "settings.hasCompletedOnboarding"
        static let sceneMode = "settings.sceneMode"
        static let weatherMode = "settings.weatherMode"
        static let liveActivity = "settings.platform.liveActivityEnabled"
        static let bedtimeHour = "settings.platform.bedtimeHour"
        static let bedtimeMinute = "settings.platform.bedtimeMinute"
        static let walkMinutes = "settings.platform.walkMinutes"
        static let rideMinutes = "settings.platform.rideMinutes"
        static let calendarAware = "settings.platform.calendarAwarenessEnabled"
        static let travelFromArrival = "settings.platform.travelFromArrivalMinutes"
        static let locationTriggers = "settings.platform.locationTriggersEnabled"
        static let homeLatitude = "settings.platform.homeLatitude"
        static let homeLongitude = "settings.platform.homeLongitude"
        static let livery = "settings.platform.liveryID"
    }

    @ObservationIgnored private let defaults: UserDefaults

    /// Base URL of the delay backend, e.g. http://localhost:8787.
    var backendURLString: String {
        didSet { defaults.set(backendURLString, forKey: Key.backendURL) }
    }

    /// Testing from outside Japan: enter and see every time in Japan time (JST). Applied to
    /// the whole process by `JapanTimeMode`; stored in the App Group for the widgets.
    var japanTimeMode: Bool {
        didSet { JapanTimeMode.setEnabled(japanTimeMode) }
    }

    /// Feeds a fake 25 min delay for every planned line, to demo the feature.
    var demoDelayEnabled: Bool {
        didSet { defaults.set(demoDelayEnabled, forKey: Key.demoDelay) }
    }

    var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: Key.onboarded) }
    }

    /// Home background: Fuji + konbini scene by time of day, always day/night, or plain cream.
    var sceneMode: SceneMode {
        didSet { defaults.set(sceneMode.rawValue, forKey: Key.sceneMode) }
    }

    /// Weather on the Home background: live Tokyo weather, off, or one effect to try out.
    var weatherMode: WeatherMode {
        didSet { defaults.set(weatherMode.rawValue, forKey: Key.weatherMode) }
    }

    // MARK: Platform (widgets, Live Activity, calendar, location). All opt-in.

    /// Show the morning journey (night-before state, alarm, walk, platform) as a Live Activity.
    var liveActivityEnabled: Bool {
        didSet { defaults.set(liveActivityEnabled, forKey: Key.liveActivity) }
    }

    /// Usual bedtime (hour, minute). The night-before Live Activity may start from here.
    var bedtime: DateComponents {
        didSet {
            defaults.set(bedtime.hour ?? 23, forKey: Key.bedtimeHour)
            defaults.set(bedtime.minute ?? 0, forKey: Key.bedtimeMinute)
        }
    }

    /// Minutes from the front door to the platform. Used for "Leave home" and "Time to leave".
    var walkMinutes: Int {
        didSet { defaults.set(walkMinutes, forKey: Key.walkMinutes) }
    }

    /// Scheduled ride on the Shinkansen, for arrival times and the calendar check.
    var rideMinutes: Int {
        didSet { defaults.set(rideMinutes, forKey: Key.rideMinutes) }
    }

    /// Read tomorrow's first calendar event so extra sleep never makes you late for it.
    var calendarAwarenessEnabled: Bool {
        didSet { defaults.set(calendarAwarenessEnabled, forKey: Key.calendarAware) }
    }

    /// From the arrival station to the first event.
    var travelFromArrivalMinutes: Int {
        didSet { defaults.set(travelFromArrivalMinutes, forKey: Key.travelFromArrival) }
    }

    /// "Time to leave" and "You're at the station" hints from geofences.
    var locationTriggersEnabled: Bool {
        didSet { defaults.set(locationTriggersEnabled, forKey: Key.locationTriggers) }
    }

    /// Home, set with "Use current location" in Settings. nil until set.
    var homeCoordinate: SavedCoordinate? {
        didSet {
            if let homeCoordinate {
                defaults.set(homeCoordinate.latitude, forKey: Key.homeLatitude)
                defaults.set(homeCoordinate.longitude, forKey: Key.homeLongitude)
            } else {
                defaults.removeObject(forKey: Key.homeLatitude)
                defaults.removeObject(forKey: Key.homeLongitude)
            }
        }
    }

    /// The mascot livery shown in widgets and the Live Activity (`TrainLivery` raw value).
    var liveryID: String {
        didSet { defaults.set(liveryID, forKey: Key.livery) }
    }

    /// The alarm sound (system or an original station chime). AlarmService reads the same key.
    var alarmSound: AlarmSound {
        didSet { defaults.set(alarmSound.rawValue, forKey: AlarmSound.storageKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        backendURLString = defaults.string(forKey: Key.backendURL) ?? Self.defaultBackendURL.absoluteString
        demoDelayEnabled = defaults.bool(forKey: Key.demoDelay)
        japanTimeMode = JapanTimeMode.isEnabled
        hasCompletedOnboarding = defaults.bool(forKey: Key.onboarded)
        sceneMode = defaults.string(forKey: Key.sceneMode).flatMap(SceneMode.init(rawValue:)) ?? .auto
        weatherMode = defaults.string(forKey: Key.weatherMode).flatMap(WeatherMode.init(rawValue:)) ?? .live
        liveActivityEnabled = defaults.bool(forKey: Key.liveActivity)
        bedtime = DateComponents(hour: (defaults.object(forKey: Key.bedtimeHour) as? Int) ?? 23,
                                 minute: (defaults.object(forKey: Key.bedtimeMinute) as? Int) ?? 0)
        walkMinutes = (defaults.object(forKey: Key.walkMinutes) as? Int) ?? 10
        rideMinutes = (defaults.object(forKey: Key.rideMinutes) as? Int) ?? JourneyTimeline.defaultRideMinutes
        calendarAwarenessEnabled = defaults.bool(forKey: Key.calendarAware)
        travelFromArrivalMinutes = (defaults.object(forKey: Key.travelFromArrival) as? Int) ?? 15
        locationTriggersEnabled = defaults.bool(forKey: Key.locationTriggers)
        if let lat = defaults.object(forKey: Key.homeLatitude) as? Double,
           let lon = defaults.object(forKey: Key.homeLongitude) as? Double {
            homeCoordinate = SavedCoordinate(latitude: lat, longitude: lon)
        } else {
            homeCoordinate = nil
        }
        liveryID = defaults.string(forKey: Key.livery) ?? TrainLivery.default.rawValue
        alarmSound = defaults.string(forKey: AlarmSound.storageKey).flatMap(AlarmSound.init(rawValue:)) ?? .system
    }

    /// The configured backend URL, falling back to the default when the text is not a valid http(s) URL.
    var backendURL: URL {
        guard Self.allowsBackendOverride else { return Self.defaultBackendURL }
        let trimmed = backendURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host() != nil
        else { return Self.defaultBackendURL }
        return url
    }

    var isBackendURLValid: Bool {
        let trimmed = backendURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() else { return false }
        return (scheme == "http" || scheme == "https") && url.host() != nil
    }

    /// Demo delay, in minutes, fed to the planner when `demoDelayEnabled` is on.
    static let demoDelayMinutes = 25
}

/// A latitude/longitude pair stored in settings (no CoreLocation types in AppSettings).
struct SavedCoordinate: Codable, Sendable, Equatable {
    var latitude: Double
    var longitude: Double
}

/// The weather setting. `live` follows Tokyo; the others pin one effect so it can be shown off.
enum WeatherMode: String, CaseIterable, Codable, Sendable {
    case live, off, rain, snow, heat

    var label: String {
        switch self {
        case .live: "Live Tokyo"
        case .off: "Off"
        case .rain: "Rain"
        case .snow: "Snow"
        case .heat: "Sweltering"
        }
    }

    /// What to draw, given the live effect (nil when there is no fresh reading).
    func effect(live: WeatherEffect?) -> WeatherEffect {
        switch self {
        case .live: live ?? .clear
        case .off: .clear
        case .rain: .rain
        case .snow: .snow
        case .heat: .heat
        }
    }
}
