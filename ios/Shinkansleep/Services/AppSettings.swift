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
    /// (Info.plist key `ShinkansleepBackendURL`): localhost for Debug, the hosted HTTPS server for Release.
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
    }

    @ObservationIgnored private let defaults: UserDefaults

    /// Base URL of the delay backend, e.g. http://localhost:8787.
    var backendURLString: String {
        didSet { defaults.set(backendURLString, forKey: Key.backendURL) }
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

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        backendURLString = defaults.string(forKey: Key.backendURL) ?? Self.defaultBackendURL.absoluteString
        demoDelayEnabled = defaults.bool(forKey: Key.demoDelay)
        hasCompletedOnboarding = defaults.bool(forKey: Key.onboarded)
        sceneMode = defaults.string(forKey: Key.sceneMode).flatMap(SceneMode.init(rawValue:)) ?? .auto
        weatherMode = defaults.string(forKey: Key.weatherMode).flatMap(WeatherMode.init(rawValue:)) ?? .live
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
