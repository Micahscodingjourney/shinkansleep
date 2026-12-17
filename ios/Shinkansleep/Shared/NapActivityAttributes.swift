//
//  NapActivityAttributes.swift
//  Shinkansleep — Shared (app + widget extension)
//
//  The "Nap until Kyōto" Live Activity: where the train is, the ETA and when the nap alarm rings.
//  The app starts, updates and ends it (`Services/NapAlarmService.swift`); the widget extension
//  draws it (`ShinkansleepWidgets/NapLiveActivity.swift`). Separate from the journey activity, so
//  the morning journey and a nap never replace each other.
//

import ActivityKit
import Foundation

struct NapActivityAttributes: ActivityAttributes, Sendable, Hashable {
    struct ContentState: Codable, Sendable, Hashable {
        /// Best-guess arrival.
        var eta: Date
        /// When the nap alarm rings.
        var alarmAt: Date
        /// Station stops left, destination included.
        var stopsLeft: Int
        /// 0...1 along the ride.
        var progress: Double
        /// English name of the next stop.
        var nextStopName: String
        /// Confirmed extra delay since boarding, minutes.
        var delayMinutes: Int
        /// True while the train is stopped between stations.
        var isHolding: Bool
        var updatedAt: Date
    }

    var napID: UUID
    var line: ShinkansenLine
    var originName: String
    var destinationName: String
    var marginMinutes: Int
}
