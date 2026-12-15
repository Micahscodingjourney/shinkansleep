//
//  AlarmSound.swift
//  Shinkansleep — Services
//
//  The alarm sound: the system alarm, or one of Shinkansleep's original "station chime"
//  melodies (Resources/Sounds, made by ios/tools/make_chimes.py; not copies of any real
//  station melody). Each chime starts soft and builds up over about 20 seconds.
//

import Foundation

enum AlarmSound: String, CaseIterable, Identifiable, Sendable {
    case system
    case morningPlatform
    case sakuraBreeze
    case harbourLights
    case snowCountry

    static let storageKey = "settings.alarmSound"

    var id: String { rawValue }

    /// File in the app bundle, with extension (AlarmKit needs the extension). nil = system.
    var fileName: String? {
        switch self {
        case .system: nil
        case .morningPlatform: "chime-morning-platform.caf"
        case .sakuraBreeze: "chime-sakura-breeze.caf"
        case .harbourLights: "chime-harbour-lights.caf"
        case .snowCountry: "chime-snow-country.caf"
        }
    }

    var displayName: String {
        switch self {
        case .system: "System alarm"
        case .morningPlatform: "Morning Platform"
        case .sakuraBreeze: "Sakura Breeze"
        case .harbourLights: "Harbour Lights"
        case .snowCountry: "Snow Country"
        }
    }

    /// The saved choice; falls back to the system sound when the file is missing.
    static func current(_ defaults: UserDefaults) -> AlarmSound {
        guard let raw = defaults.string(forKey: storageKey), let sound = AlarmSound(rawValue: raw) else { return .system }
        guard let file = sound.fileName else { return sound }
        let name = (file as NSString).deletingPathExtension
        let ext = (file as NSString).pathExtension
        return Bundle.main.url(forResource: name, withExtension: ext) == nil ? .system : sound
    }
}
