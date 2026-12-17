//
//  Theme.swift
//  Shinkansleep — Features
//
//  Design language from docs/ARCHITECTURE.md: cream background, Shinkansen white with a
//  blue stripe, accent green, amber warnings, red for suspensions. SF Rounded everywhere.
//

import SwiftUI

enum Theme {
    static let cream = Color(hex: "#F7F3EA")
    static let card = Color.white
    static let blue = Color(hex: "#1F4FA0")
    static let green = Color(hex: "#00A68A")
    static let amber = Color(hex: "#E8A317")
    static let red = Color(hex: "#D23B3B")
    static let ink = Color(red: 0.12, green: 0.14, blue: 0.20)
    static let secondaryInk = Color(red: 0.36, green: 0.38, blue: 0.45)

    static let cornerRadius: CGFloat = 24
}

extension Color {
    /// "#RRGGBB" or "RRGGBB". Invalid strings give gray.
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        var value: UInt64 = 0
        guard cleaned.count == 6, Scanner(string: cleaned).scanHexInt64(&value) else {
            self = .gray
            return
        }
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

extension ShinkansenLine {
    var color: Color { Color(hex: accentHex) }
}

extension LineStatusKind {
    var color: Color {
        switch self {
        case .normal: Theme.green
        case .delayed: Theme.amber
        case .suspended: Theme.red
        case .notice: Theme.blue
        case .unknown: Theme.secondaryInk
        }
    }

    var symbol: String {
        switch self {
        case .normal: "checkmark.circle.fill"
        case .delayed: "clock.badge.exclamationmark.fill"
        case .suspended: "xmark.octagon.fill"
        case .notice: "info.circle.fill"
        case .unknown: "questionmark.circle.fill"
        }
    }

    var label: String {
        switch self {
        case .normal: "On time"
        case .delayed: "Delayed"
        case .suspended: "Suspended"
        case .notice: "Notice"
        case .unknown: "No data"
        }
    }

    /// `label` in the app's language (String Catalog).
    var localizedLabel: String {
        AppLanguage.localized(label)
    }
}

// MARK: - Reusable styles

/// Rounded white card on the cream background.
struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: .rect(cornerRadius: Theme.cornerRadius))
            .shadow(color: .black.opacity(0.06), radius: 12, y: 4)
    }
}

extension View {
    func card() -> some View { modifier(CardBackground()) }

    /// Cream screen background that also fills under the safe areas.
    func creamBackground() -> some View {
        background(Theme.cream.ignoresSafeArea())
    }
}

/// Big, chunky primary button (blue, white rounded text).
struct PrimaryButtonStyle: ButtonStyle {
    var tint: Color = Theme.blue
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.title3, design: .rounded, weight: .bold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 56)
            .padding(.horizontal, 20)
            .background(tint.opacity(isEnabled ? 1 : 0.4), in: .capsule)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil : .spring(duration: 0.25), value: configuration.isPressed)
    }
}

/// The station-sign style line code ("JY", "G") in a small rounded square.
struct LineCodeBadge: View {
    var line: ShinkansenLine
    var code: String
    /// True when drawn on the line's own color (a selected chip).
    var onColor: Bool = false

    var body: some View {
        Text(code)
            .font(.system(.caption2, design: .rounded, weight: .heavy))
            .monospaced()
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .foregroundStyle(onColor ? line.color : .white)
            .background(onColor ? Color.white : line.color, in: .rect(cornerRadius: 4))
            .accessibilityHidden(true)
    }
}

/// A colored capsule chip for a line. The name follows the app's language (山手線 in
/// Japanese) and the padding grows with Dynamic Type; long names wrap instead of clipping.
struct LineChip: View {
    var line: ShinkansenLine
    var isSelected: Bool = true

    // Not `private`: keeps the memberwise init internal (used from other files).
    @ScaledMetric(relativeTo: .subheadline) var horizontalPadding: CGFloat = 14
    @ScaledMetric(relativeTo: .subheadline) var verticalPadding: CGFloat = 8

    var body: some View {
        HStack(spacing: 6) {
            if let code = line.lineCode {
                LineCodeBadge(line: line, code: code, onColor: isSelected)
            }
            Text(line.localizedName)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
            .font(.system(.subheadline, design: .rounded, weight: .semibold))
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .foregroundStyle(isSelected ? .white : line.color)
            .background(isSelected ? line.color : line.color.opacity(0.12), in: .capsule)
            .overlay(Capsule().strokeBorder(line.color, lineWidth: isSelected ? 0 : 1.5))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(line.localizedFullName)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
