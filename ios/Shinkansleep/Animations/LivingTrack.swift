import SwiftUI

/// The line-status strip as a living rail.
///
/// - `.normal`: a calm rail with a faint green sheen.
/// - `.delayed`: an amber glow breathes under the rail and slow particles crawl along it
///   like congested traffic; more delay = more, slower particles and a stronger glow.
/// - `.suspended`: the rail turns red and pulses out from the middle.
/// - `.notice`: a soft blue glow. `.unknown`: a dim, dashed rail.
/// - When the status goes from delayed/suspended back to normal, a bright green
///   "all clear" pulse runs along the rail (with the `.allClear` haptic).
///
///     LivingTrack(kind: status.kind, delayMinutes: status.delayMinutes)
///         .frame(height: 28)
///
/// Reduce Motion: static glow and particles; the all-clear is a soft green cross-fade.
/// Haptics honour `\.shinkansenHapticsEnabled`.
struct LivingTrack: View {
    var kind: LineStatusKind
    var delayMinutes: Int?
    var haptics: Bool

    init(kind: LineStatusKind, delayMinutes: Int? = nil, haptics: Bool = true) {
        self.kind = kind
        self.delayMinutes = delayMinutes
        self.haptics = haptics
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shinkansenHapticsEnabled) private var hapticsEnabled
    @State private var clearStart: Date?
    @State private var staticClearGlow = false

    /// How long the all-clear pulse takes to run the length of the rail.
    static let allClearDuration: TimeInterval = 1.4

    var body: some View {
        let kind = self.kind
        let delay = max(delayMinutes ?? 0, 0)
        let frozen = reduceMotion
        let animating = !frozen && (LivingTrackArt.isAnimated(kind) || clearStart != nil)
        let clearStart = self.clearStart

        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animating)) { timeline in
            let time = frozen ? 0 : timeline.date.timeIntervalSinceReferenceDate
            let clear: Double? = clearStart.map {
                timeline.date.timeIntervalSince($0) / Self.allClearDuration
            }
            Canvas { context, size in
                LivingTrackArt.draw(
                    in: &context, size: size, kind: kind, delayMinutes: delay,
                    time: time, allClear: frozen ? nil : clear
                )
            }
        }
        .overlay {
            if staticClearGlow {
                Capsule()
                    .fill(Theme.green.opacity(0.35))
                    .blur(radius: 6)
                    .transition(.opacity)
            }
        }
        .frame(minHeight: 16)
        .onChange(of: kind) { old, new in
            guard new == .normal, old == .delayed || old == .suspended else { return }
            playAllClear()
        }
        .task(id: clearStart) {
            guard clearStart != nil else { return }
            try? await Task.sleep(for: .seconds(Self.allClearDuration + 0.2))
            if !Task.isCancelled { self.clearStart = nil }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Line status"))
        .accessibilityValue(accessibilityValue)
    }

    private var accessibilityValue: Text {
        if kind == .delayed, let delayMinutes, delayMinutes > 0 {
            Text("\(kind.localizedLabel), \(delayMinutes) minutes")
        } else {
            Text(kind.localizedLabel)
        }
    }

    private func playAllClear() {
        if haptics, hapticsEnabled {
            HapticChoreography.shared.play(.allClear)
        }
        if reduceMotion {
            Task { @MainActor in
                withAnimation(.easeInOut(duration: 0.5)) { staticClearGlow = true }
                try? await Task.sleep(for: .seconds(1))
                withAnimation(.easeInOut(duration: 0.8)) { staticClearGlow = false }
            }
        } else {
            clearStart = .now
        }
    }
}

/// Canvas drawing for `LivingTrack`. Plain, non-isolated code.
enum LivingTrackArt {
    static func isAnimated(_ kind: LineStatusKind) -> Bool {
        switch kind {
        case .delayed, .suspended, .notice: true
        case .normal, .unknown: false
        }
    }

    static func draw(
        in context: inout GraphicsContext,
        size: CGSize,
        kind: LineStatusKind,
        delayMinutes: Int,
        time: TimeInterval,
        allClear: Double?
    ) {
        let w = size.width
        let h = size.height
        guard w > 0, h > 0 else { return }
        let railY = h * 0.55
        let railHeight = max(2, h * 0.09)
        let rail = Path(roundedRect: CGRect(x: 0, y: railY - railHeight / 2, width: w, height: railHeight), cornerRadius: railHeight / 2)

        // Sleepers.
        let spacing = max(8, h * 0.4)
        let sleeperW = spacing * 0.5
        var sleepers = Path()
        var x: CGFloat = spacing * 0.25
        while x < w {
            sleepers.addRoundedRect(
                in: CGRect(x: x, y: railY + railHeight * 0.6, width: sleeperW, height: max(2, h * 0.12)),
                cornerSize: CGSize(width: 1, height: 1)
            )
            x += spacing
        }
        context.fill(sleepers, with: .color(TrainPalette.sleeper.opacity(kind == .unknown ? 0.35 : 0.6)))

        // Status glow beneath the rail.
        switch kind {
        case .delayed:
            let severity = min(Double(delayMinutes) / 30, 1)
            let breathe = 0.75 + 0.25 * sin(time * 1.6)
            glow(in: &context, rail: rail, color: TrainPalette.amber, opacity: (0.45 + 0.45 * severity) * breathe, radius: h * 0.28)
        case .suspended:
            glow(in: &context, rail: rail, color: TrainPalette.red, opacity: 0.55 + 0.2 * sin(time * 3), radius: h * 0.25)
        case .notice:
            glow(in: &context, rail: rail, color: Theme.blue, opacity: 0.3 + 0.1 * sin(time * 1.2), radius: h * 0.25)
        case .normal:
            glow(in: &context, rail: rail, color: Theme.green, opacity: 0.18, radius: h * 0.2)
        case .unknown:
            break
        }

        // The rail itself.
        switch kind {
        case .unknown:
            context.stroke(
                Path { p in
                    p.move(to: CGPoint(x: 0, y: railY))
                    p.addLine(to: CGPoint(x: w, y: railY))
                },
                with: .color(TrainPalette.rail.opacity(0.5)),
                style: StrokeStyle(lineWidth: railHeight, lineCap: .round, dash: [railHeight * 3, railHeight * 2])
            )
        case .suspended:
            context.fill(rail, with: .color(TrainPalette.red))
        default:
            context.fill(rail, with: .color(TrainPalette.rail))
        }

        // Congestion particles: slow, bunched-up dots crawling along the rail.
        if kind == .delayed {
            let severity = min(Double(delayMinutes) / 30, 1)
            let count = 5 + Int(severity * 15)
            let speed = 0.05 - 0.03 * severity // fractions of the width per second
            let dot = max(2, h * 0.11)
            for i in 0..<count {
                let base = TrainNoise.unit(i, 11)
                let jitter = sin(time * (0.8 + TrainNoise.unit(i, 12)) + Double(i)) * 0.01
                var p = (base + time * speed * (0.7 + 0.6 * TrainNoise.unit(i, 13)) + jitter)
                p -= p.rounded(.down)
                let px = CGFloat(p) * (w + dot * 2) - dot
                let py = railY - railHeight - dot * (0.6 + CGFloat(TrainNoise.unit(i, 14)) * 0.8)
                context.fill(
                    Path(ellipseIn: CGRect(x: px - dot / 2, y: py - dot / 2, width: dot, height: dot)),
                    with: .color(TrainPalette.amber.opacity(0.55 + 0.4 * TrainNoise.unit(i, 15)))
                )
            }
        }

        // Suspension: red rings pulsing out from the middle.
        if kind == .suspended {
            for ring in 0..<2 {
                var phase = time / 1.6 + Double(ring) * 0.5
                phase -= phase.rounded(.down)
                let spread = CGFloat(phase) * w * 0.5
                let pulse = Path(roundedRect: CGRect(x: w / 2 - spread, y: railY - railHeight, width: spread * 2, height: railHeight * 2), cornerRadius: railHeight)
                context.stroke(pulse, with: .color(TrainPalette.red.opacity((1 - phase) * 0.7)), lineWidth: max(1, h * 0.05))
            }
        }

        // All clear: a bright green band racing along the rail with a soft tail.
        if let allClear, allClear >= 0, allClear <= 1 {
            let head = CGFloat(allClear) * (w * 1.3) - w * 0.15
            let tail = w * 0.35
            let fade = allClear > 0.8 ? (1 - allClear) / 0.2 : 1
            let band = CGRect(x: head - tail, y: railY - h * 0.3, width: tail, height: h * 0.6)
            let shading = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [Theme.green.opacity(0), Theme.green.opacity(0.9 * fade), Color.white.opacity(0.9 * fade)]),
                startPoint: CGPoint(x: band.minX, y: 0),
                endPoint: CGPoint(x: band.maxX, y: 0)
            )
            context.drawLayer { layer in
                layer.addFilter(.blur(radius: h * 0.18))
                layer.fill(Path(roundedRect: band, cornerRadius: band.height / 2), with: shading)
            }
            var railLayer = context
            railLayer.clip(to: rail)
            railLayer.fill(Path(band), with: shading)
        }
    }

    private static func glow(in context: inout GraphicsContext, rail: Path, color: Color, opacity: Double, radius: CGFloat) {
        guard opacity > 0 else { return }
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: radius))
            layer.opacity = min(max(opacity, 0), 1)
            layer.stroke(rail, with: .color(color), lineWidth: radius)
        }
    }
}

#Preview("Living track") {
    @Previewable @State var kind: LineStatusKind = .delayed
    @Previewable @State var delay = 15.0
    VStack(alignment: .leading, spacing: 18) {
        ForEach([LineStatusKind.normal, .delayed, .suspended, .notice, .unknown], id: \.self) { k in
            VStack(alignment: .leading, spacing: 4) {
                Text(k.label).font(.system(.caption, design: .rounded, weight: .semibold))
                LivingTrack(kind: k, delayMinutes: 20).frame(height: 28)
            }
        }
        Divider()
        LivingTrack(kind: kind, delayMinutes: Int(delay)).frame(height: 32)
        Slider(value: $delay, in: 0...60)
        Button(kind == .normal ? "Delay" : "Resolve") {
            kind = kind == .normal ? .delayed : .normal
        }
        .buttonStyle(PrimaryButtonStyle())
    }
    .padding()
    .background(Theme.cream)
}
