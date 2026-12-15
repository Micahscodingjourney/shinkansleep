//
//  WidgetComponents.swift
//  ShinkansleepWidgets
//
//  Small, static pieces shared by the widgets and the Live Activity. Widgets render
//  snapshots (no running animations), so these draw the animation kit's art at rest:
//  `LivingTrackArt` for rails, `ShinkansenSilhouette` + livery colours for the train,
//  and split-flap style tiles for times.
//

import SwiftUI
import WidgetKit

// MARK: - Rail

/// A line-status rail drawn with the LivingTrack art, frozen (time 0, no all-clear pulse).
struct StaticRail: View {
    var kind: LineStatusKind
    var delayMinutes: Int?

    var body: some View {
        let kind = self.kind
        let delay = max(delayMinutes ?? 0, 0)
        Canvas { context, size in
            LivingTrackArt.draw(in: &context, size: size, kind: kind, delayMinutes: delay, time: 0, allClear: nil)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Line status"))
        .accessibilityValue(Text(kind.label))
    }
}

/// A rail with the little train parked at `progress` (0...1).
struct ProgressRail: View {
    var kind: LineStatusKind
    var delayMinutes: Int?
    var progress: Double
    var livery: TrainLiveryStyle

    var body: some View {
        GeometryReader { proxy in
            let trainWidth = min(proxy.size.width * 0.22, proxy.size.height * 2.6)
            let x = (proxy.size.width - trainWidth) * CGFloat(min(max(progress, 0), 1))
            ZStack(alignment: .leading) {
                StaticRail(kind: kind, delayMinutes: delayMinutes)
                MiniTrain(livery: livery)
                    .frame(width: trainWidth)
                    .offset(x: x, y: -proxy.size.height * 0.12)
            }
        }
    }
}

// MARK: - Train glyph

/// The mascot's nose car as a flat glyph in the chosen livery.
struct MiniTrain: View {
    var livery: TrainLiveryStyle
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let silhouette = ShinkansenSilhouette()
        silhouette
            .fill(renderingMode == .fullColor ? livery.body : Color.white)
            .overlay {
                GeometryReader { proxy in
                    Rectangle()
                        .fill(renderingMode == .fullColor ? livery.stripe : Color.white.opacity(0.5))
                        .frame(height: proxy.size.height * 0.16)
                        .offset(y: proxy.size.height * 0.58)
                }
                .clipShape(silhouette)
            }
            .overlay {
                silhouette.stroke(renderingMode == .fullColor ? livery.outline : Color.white.opacity(0.6), lineWidth: 0.8)
            }
            .aspectRatio(TrainGeometry.carLength / TrainGeometry.bodyHeight, contentMode: .fit)
            .widgetAccentable()
            .accessibilityHidden(true)
    }
}

// MARK: - Split-flap time

/// "06:50" as static split-flap tiles (the SplitFlapDisplay look, without the flip).
struct FlapTime: View {
    var text: String
    var fontSize: CGFloat
    var textColor: Color = .white
    var tileColor: Color = TrainPalette.boardTile

    init(_ text: String, fontSize: CGFloat, textColor: Color = .white, tileColor: Color = TrainPalette.boardTile) {
        self.text = text
        self.fontSize = fontSize
        self.textColor = textColor
        self.tileColor = tileColor
    }

    init(time: Date, fontSize: CGFloat, textColor: Color = .white, tileColor: Color = TrainPalette.boardTile) {
        self.init(SplitFlapDisplay.timeString(time), fontSize: fontSize, textColor: textColor, tileColor: tileColor)
    }

    var body: some View {
        let metrics = SplitFlapMetrics(fontSize: fontSize)
        HStack(spacing: fontSize * 0.06) {
            ForEach(Array(text.enumerated()), id: \.offset) { item in
                if item.element.isNumber || item.element.isLetter {
                    ZStack {
                        RoundedRectangle(cornerRadius: metrics.corner)
                            .fill(tileColor)
                        Text(String(item.element))
                            .font(.system(size: fontSize, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(textColor)
                        Rectangle()
                            .fill(Color.black.opacity(0.45))
                            .frame(height: metrics.seam)
                    }
                    .frame(width: metrics.width, height: metrics.height)
                } else {
                    Text(String(item.element))
                        .font(.system(size: fontSize, weight: .bold, design: .rounded))
                        .foregroundStyle(textColor.opacity(0.8))
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: text))
    }
}

// MARK: - Badges

/// "+25 min", "On time", "Suspended" in a capsule coloured by status.
struct DelayBadge: View {
    var kind: LineStatusKind
    var delayMinutes: Int?
    var compact = false

    var body: some View {
        let text: String = {
            if kind == .delayed, let delayMinutes, delayMinutes > 0 { return "+\(delayMinutes) min" }
            return kind.label
        }()
        Label(text, systemImage: kind.symbol)
            .labelStyle(.titleAndIcon)
            .font(.system(compact ? .caption2 : .caption, design: .rounded, weight: .bold))
            .lineLimit(1)
            .padding(.horizontal, compact ? 6 : 8)
            .padding(.vertical, compact ? 2 : 3)
            .foregroundStyle(.white)
            .background(kind.color, in: .capsule)
            .widgetAccentable()
    }
}

// MARK: - Helpers

extension SharedPlanEntry {
    /// The decision as the Core type (nil when the plan has none).
    var wakeDecision: WakeDecision? { decision?.wakeDecision }
}

extension TrainLiveryStyle {
    static func style(forSnapshot snapshot: WidgetSnapshot) -> TrainLiveryStyle {
        style(for: snapshot.liveryID)
    }
}

enum WidgetText {
    /// "6:50" (no leading zero), the app's clock style.
    static func clock(_ date: Date) -> String {
        SmartWakeWindow.clock(date, .current)
    }

    /// "+20 min sleep" or "Normal time".
    static func extraSleep(_ entry: SharedPlanEntry) -> String {
        guard let decision = entry.decision, decision.extraSleepMinutes > 0 else { return "Normal time" }
        return "+\(decision.extraSleepMinutes) min sleep"
    }
}
