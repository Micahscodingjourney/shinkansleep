//
//  WatchSync.swift
//  Shinkansleep — Core
//
//  What the iPhone and Apple Watch say to each other over WatchConnectivity, as plain
//  Codable values (tested on Linux). The phone sends a `WatchContext` with
//  `updateApplicationContext` after each refresh; the watch sends `WatchAction`s back
//  ("I'm up", "On the platform", and the wrist session log used for training).
//
//  WatchConnectivity dictionaries carry one key, `payload`, holding JSON `Data`, so both
//  sides share one decoder and unknown versions are ignored instead of crashing.
//

import Foundation

// MARK: - Phone → watch

/// What the watch needs to arm a smart-alarm session for the next morning.
struct WatchWakeArming: Codable, Sendable, Equatable {
    var planID: UUID
    var planLabel: String
    /// The window (from `WakeEnvelope`): never later than the phone's decision.
    var window: WristWakeWindow
    /// The phone's AlarmKit alarm (fail-safe) for this occurrence.
    var phoneAlarmAt: Date
    /// P(light sleep) from the learned `LightSleepProfile`, one value per minute from
    /// `window.earliest` (empty when the profile has no history yet).
    var minutePriors: [Double]

    /// Prior for the minute containing `date` (nil outside the window or without history).
    func prior(at date: Date) -> Double? {
        let index = Int(date.timeIntervalSince(window.earliest) / 60)
        guard index >= 0, index < minutePriors.count else { return nil }
        return minutePriors[index]
    }
}

struct WatchContext: Codable, Sendable, Equatable {
    static let currentVersion = 1
    static let payloadKey = "payload"

    var version: Int
    var sentAt: Date
    var snapshot: WidgetSnapshot
    /// Settings > Wake on my wrist.
    var wristWakeEnabled: Bool
    var arming: WatchWakeArming?
    /// The detector model, refined on the phone from the user's own nights.
    var weights: WristDetectorWeights

    init(version: Int = WatchContext.currentVersion, sentAt: Date, snapshot: WidgetSnapshot,
         wristWakeEnabled: Bool, arming: WatchWakeArming?, weights: WristDetectorWeights = .handSet) {
        self.version = version
        self.sentAt = sentAt
        self.snapshot = snapshot
        self.wristWakeEnabled = wristWakeEnabled
        self.arming = arming
        self.weights = weights
    }

    func encoded() -> Data? { try? WatchCoding.encoder.encode(self) }

    static func decode(_ data: Data) -> WatchContext? {
        guard let context = try? WatchCoding.decoder.decode(WatchContext.self, from: data),
              context.version == currentVersion else { return nil }
        return context
    }
}

// MARK: - Watch → phone

/// Everything the watch recorded during one smart-alarm session.
struct WristSessionLog: Codable, Sendable, Equatable {
    var planID: UUID
    var window: WristWakeWindow
    var scores: [WristEpochScore]
    var firedAt: Date?
    var kind: WristWakeVerdict.Kind?
    var reason: String?
}

struct WatchAction: Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable {
        /// The user confirmed they are awake.
        case imUp
        /// The user is on the platform (commute learning).
        case onPlatform
        /// The wrist woke the user (carries the session log).
        case wristWoke
    }

    var kind: Kind
    var at: Date
    var planID: UUID?
    var sessionLog: WristSessionLog?

    func encoded() -> Data? { try? WatchCoding.encoder.encode(self) }

    static func decode(_ data: Data) -> WatchAction? {
        try? WatchCoding.decoder.decode(WatchAction.self, from: data)
    }
}

enum WatchCoding {
    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}

// MARK: - Arming

enum WatchArmingPlanner {
    /// Window used when the phone's smart wake is off (still ≤ `WakeEnvelope.maxWindowMinutes`).
    static let defaultWindowMinutes = 20

    /// The arming for the next alarm in `snapshot`, or nil when there is none or smart wake
    /// does not apply (no data, stale, suspended). `onset` is tonight's estimated sleep onset.
    static func arming(snapshot: WidgetSnapshot, now: Date, windowMinutes: Int = defaultWindowMinutes,
                       profile: LightSleepProfile? = nil, onset: Date? = nil) -> WatchWakeArming? {
        guard let entry = snapshot.nextAlarm(after: now), let alarmAt = entry.alarmAt,
              let shared = entry.decision else { return nil }
        let decision = shared.wakeDecision
        let normal = entry.normalWakeAt ?? alarmAt
        // The phone alarm is the hard ceiling even if the stored decision disagrees.
        let ceiling = WakeDecision(wakeAt: min(decision.wakeAt, alarmAt), extraSleepMinutes: decision.extraSleepMinutes,
                                   reason: decision.reason)
        guard let window = WristWakeWindow.make(decision: ceiling, normalWake: normal, windowMinutes: windowMinutes),
              window.latest > now else { return nil }
        var priors: [Double] = []
        if let profile, let onset, profile.nights > 0 {
            let minutes = Int(window.durationMinutes.rounded(.up))
            priors = (0..<max(0, minutes)).map {
                profile.pLight(at: window.earliest.addingTimeInterval(Double($0) * 60), onset: onset)
            }
        }
        return WatchWakeArming(planID: entry.plan.id, planLabel: entry.plan.label, window: window,
                               phoneAlarmAt: alarmAt, minutePriors: priors)
    }
}
