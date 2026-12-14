//
//  TokyoWeather.swift
//  Shinkansleep — Services
//
//  The current weather in Tokyo, boiled down to the one thing the Home background cares
//  about: is it snowing, raining, sweltering, or none of those. Source: Open-Meteo's free
//  forecast API (no key, WMO weather codes). Pure value types, so they are easy to test.
//

import Foundation

/// What the Home background shows on top of the scene.
enum WeatherEffect: String, CaseIterable, Codable, Sendable {
    /// Nothing special: the scene as it is.
    case clear
    /// Falling rain with splashes on the pavement.
    case rain
    /// Drifting snowflakes and snow on the konbini roof.
    case snow
    /// Sweltering: heat shimmer, wilting potted plants, and a tumbleweed rolling past.
    case heat

    var label: String {
        switch self {
        case .clear: "Clear"
        case .rain: "Rain"
        case .snow: "Snow"
        case .heat: "Sweltering"
        }
    }

    var symbol: String {
        switch self {
        case .clear: "sun.max"
        case .rain: "cloud.rain"
        case .snow: "snowflake"
        case .heat: "thermometer.sun"
        }
    }
}

/// One reading of Tokyo's current weather.
struct TokyoWeatherReading: Codable, Equatable, Sendable {
    /// WMO weather interpretation code (0 clear … 99 thunderstorm with hail).
    var code: Int
    /// Air temperature, °C.
    var temperature: Double
    /// Feels-like temperature, °C.
    var apparentTemperature: Double
    /// When the app fetched it (not the station time).
    var fetchedAt: Date

    var effect: WeatherEffect {
        WeatherClassifier.effect(code: code, temperature: temperature, apparentTemperature: apparentTemperature)
    }

    /// Older readings are ignored, so the background never shows yesterday's snow.
    static let maxAge: TimeInterval = 3 * 60 * 60

    func isFresh(at now: Date) -> Bool {
        now.timeIntervalSince(fetchedAt) < Self.maxAge
    }
}

enum WeatherClassifier {
    /// 真夏日 (manatsubi): Japan calls a day of 30 °C or more a "midsummer day".
    static let heatTemperature: Double = 30
    /// Muggy days can feel sweltering below 30 °C, so the feels-like value counts too.
    static let heatApparentTemperature: Double = 33

    /// Snow and rain win over heat: falling weather is what you see out the window.
    static func effect(code: Int, temperature: Double, apparentTemperature: Double) -> WeatherEffect {
        switch code {
        case 71...77, 85, 86:
            return .snow
        case 51...67, 80...82, 95...99:
            return .rain
        default:
            if temperature >= heatTemperature || apparentTemperature >= heatApparentTemperature {
                return .heat
            }
            return .clear
        }
    }
}

// MARK: - Open-Meteo

enum OpenMeteo {
    /// Central Tokyo (Shinjuku / Tokyo Metropolitan Government).
    static let tokyo = (latitude: 35.6895, longitude: 139.6917)

    static var currentWeatherURL: URL {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(tokyo.latitude)),
            URLQueryItem(name: "longitude", value: String(tokyo.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,apparent_temperature,weather_code"),
            URLQueryItem(name: "timezone", value: "Asia/Tokyo"),
        ]
        return components.url!
    }

    private struct Response: Decodable {
        struct Current: Decodable {
            let temperature_2m: Double
            let apparent_temperature: Double
            let weather_code: Int
        }
        let current: Current
    }

    static func decode(_ data: Data, fetchedAt: Date) throws -> TokyoWeatherReading {
        let current = try JSONDecoder().decode(Response.self, from: data).current
        return TokyoWeatherReading(code: current.weather_code,
                                   temperature: current.temperature_2m,
                                   apparentTemperature: current.apparent_temperature,
                                   fetchedAt: fetchedAt)
    }
}
