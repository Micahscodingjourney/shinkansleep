//
//  Livery.swift
//  Shinkansleep — Core
//
//  Collectible paint schemes for the mascot train. Original designs (no real train
//  series). Colors are "#RRGGBB" strings like `ShinkansenLine.accentHex`; the UI
//  converts them. Unlocks are tied to `Badge`s.
//

import Foundation

/// How a livery is unlocked.
enum LiveryUnlockRule: Sendable, Equatable {
    /// Available from the start.
    case always
    /// Unlocked by earning the badge (for any plan, for per-plan badges).
    case badge(Badge)
}

/// A collectible paint scheme for the mascot train.
enum TrainLivery: String, Codable, Sendable, CaseIterable, Identifiable {
    case classicBlueStripe
    case auroraGreen
    case sakuraPink
    case midnightGold
    case snowOwl
    case kitsuneRed

    var id: String { rawValue }

    static let `default`: TrainLivery = .classicBlueStripe

    var displayName: String {
        switch self {
        case .classicBlueStripe: "Classic Blue Stripe"
        case .auroraGreen: "Aurora Green"
        case .sakuraPink: "Sakura Pink"
        case .midnightGold: "Midnight Gold"
        case .snowOwl: "Snow Owl"
        case .kitsuneRed: "Kitsune Red"
        }
    }

    /// Main body color.
    var bodyHex: String {
        switch self {
        case .classicBlueStripe: "#FFFFFF"
        case .auroraGreen: "#F4FBF8"
        case .sakuraPink: "#FFF5F8"
        case .midnightGold: "#1B1F3B"
        case .snowOwl: "#F2F5FA"
        case .kitsuneRed: "#FFF8F0"
        }
    }

    /// The long stripe along the side.
    var stripeHex: String {
        switch self {
        case .classicBlueStripe: "#1F4FA0"
        case .auroraGreen: "#00A68A"
        case .sakuraPink: "#F29BB8"
        case .midnightGold: "#D4AF37"
        case .snowOwl: "#8FA3BF"
        case .kitsuneRed: "#D9481C"
        }
    }

    /// Small details: window line, nose tip, logo.
    var accentHex: String {
        switch self {
        case .classicBlueStripe: "#7FB2E5"
        case .auroraGreen: "#6C5CE7"
        case .sakuraPink: "#C2185B"
        case .midnightGold: "#F5E6A8"
        case .snowOwl: "#2E3A4F"
        case .kitsuneRed: "#F2C14E"
        }
    }

    var unlockRule: LiveryUnlockRule {
        switch self {
        case .classicBlueStripe: .always
        case .auroraGreen: .badge(.firstExtraSleep)
        case .sakuraPink: .badge(.earlyBird)
        case .midnightGold: .badge(.sleepBank10h)
        case .snowOwl: .badge(.snowDaySurvivor)
        case .kitsuneRed: .badge(.typhoonSleeper)
        }
    }

    /// One sentence for a locked livery, e.g. "Unlock by earning Snow Day Survivor."
    var unlockHint: String {
        switch unlockRule {
        case .always: "Included with Shinkansleep."
        case .badge(let badge): "Unlock by earning \(badge.title): \(badge.rule)"
        }
    }

    func isUnlocked(by badges: Set<Badge>) -> Bool {
        switch unlockRule {
        case .always: true
        case .badge(let badge): badges.contains(badge)
        }
    }

    /// Liveries available for `report`, in `allCases` order.
    static func unlocked(by report: AchievementReport) -> [TrainLivery] {
        let badges = report.badges
        return allCases.filter { $0.isUnlocked(by: badges) }
    }

    /// The livery to show: the user's choice if it is unlocked, otherwise the default.
    static func resolve(selected: TrainLivery?, badges: Set<Badge>) -> TrainLivery {
        guard let selected, selected.isUnlocked(by: badges) else { return .default }
        return selected
    }
}
