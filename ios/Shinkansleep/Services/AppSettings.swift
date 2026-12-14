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
    static let defaultBackendURL = URL(string: "http://localhost:8787")!

    private enum Key {
        static let backendURL = "settings.backendURL"
        static let demoDelay = "settings.demoDelayEnabled"
        static let onboarded = "settings.hasCompletedOnboarding"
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

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        backendURLString = defaults.string(forKey: Key.backendURL) ?? Self.defaultBackendURL.absoluteString
        demoDelayEnabled = defaults.bool(forKey: Key.demoDelay)
        hasCompletedOnboarding = defaults.bool(forKey: Key.onboarded)
    }

    /// The configured backend URL, falling back to the default when the text is not a valid http(s) URL.
    var backendURL: URL {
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
