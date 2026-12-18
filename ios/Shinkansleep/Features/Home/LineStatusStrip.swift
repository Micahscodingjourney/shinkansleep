//
//  LineStatusStrip.swift
//  Shinkansleep — Features/Home
//
//  Live status chips for the lines the user rides.
//

import SwiftUI

struct LineStatusStrip: View {
    var lines: [ShinkansenLine]
    var statuses: [ShinkansenLine: LineStatus]
    var isRefreshing: Bool
    var fetchError: String?
    var demo: Bool

    @Environment(\.sceneIsNight) private var sceneIsNight

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Live status")
                    .font(.system(.headline, design: .rounded))
                    .foregroundStyle(sceneIsNight ? Color.white : Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                if demo {
                    Text("DEMO")
                        .font(.system(.caption, design: .rounded, weight: .heavy))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Theme.amber.opacity(0.2), in: .capsule)
                        .foregroundStyle(Theme.amber)
                        .accessibilityLabel("Demo delay is on")
                }
                Spacer()
                if isRefreshing {
                    ProgressView()
                        .tint(sceneIsNight ? Color.white : nil)
                        .accessibilityLabel("Refreshing")
                }
            }

            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(lines) { line in
                        LineStatusChip(line: line, status: statuses[line])
                            .lineMapEntry(line) // Wave 2 (networkui): tap a chip for the live line map.
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)

            // Wave 1 (polish): the night before an alarm the bedtime confidence line replaces the
            // plain server error; the certificate shortcut shows on days with a delay.
            BedtimeConfidenceLine(onNight: sceneIsNight) {
                if let fetchError {
                    Label("Can't reach the delay server — alarms stay at your normal time.", systemImage: "wifi.exclamationmark")
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(sceneIsNight ? Color(hex: "#C9D6F2") : Theme.secondaryInk)
                        .accessibilityHint(fetchError)
                }
            }
            CertificateShortcut()
        }
    }
}

struct LineStatusChip: View {
    var line: ShinkansenLine
    var status: LineStatus?

    // Not `private`: keeps the memberwise init internal. Grows with Dynamic Type.
    @ScaledMetric(relativeTo: .subheadline) var dotSize: CGFloat = 10

    private var kind: LineStatusKind {
        guard let status else { return .unknown }
        // Old data is shown as "No data": the planner ignores it too.
        if Date().timeIntervalSince(status.fetchedAt) > WakePlanner.staleAfter { return .unknown }
        return status.kind
    }

    private var detail: String {
        if kind == .delayed, let minutes = status?.delayMinutes { return "+\(minutes) min" }
        return kind.label
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let code = line.lineCode {
                    LineCodeBadge(line: line, code: code)
                } else {
                    Circle()
                        .fill(line.color)
                        .frame(width: dotSize, height: dotSize)
                }
                Text(line.localizedName)
                    .font(.system(.subheadline, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Label(LocalizedStringKey(detail), systemImage: kind.symbol)
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
                    .foregroundStyle(kind.color)
            }
            // The rail breathes with the line: calm when on time, pulsing when delayed,
            // broken when suspended. Static under Reduce Motion.
            LivingTrack(kind: kind, delayMinutes: status?.delayMinutes, haptics: false)
                .frame(maxWidth: .infinity)
                .frame(height: 12)
        }
        // Equal-width trick: the rail stretches to the label row's width.
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.card, in: .rect(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(kind.color.opacity(0.35), lineWidth: 1.5))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var text = "\(line.localizedFullName): \(kind.localizedLabel)"
        if kind == .delayed, let minutes = status?.delayMinutes { text += String(localized: ", about \(minutes) minutes") }
        if let message = status?.message, kind != .unknown { text += ". \(message)" }
        return text
    }
}
