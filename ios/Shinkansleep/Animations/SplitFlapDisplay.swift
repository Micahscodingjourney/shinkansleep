import SwiftUI

/// A true split-flap departure board: every character is a tile split in two. When the
/// text changes, the upper flap of each changed tile falls forward with a 3D rotation to
/// reveal the new character, tiles flipping one by one from left to right with a small
/// haptic tick as each one lands.
///
///     SplitFlapDisplay("06:50")
///     SplitFlapDisplay(time: decision.wakeAt, fontSize: 64)
///     SplitFlapDisplay("07:10", stagger: 0.12, cyclesThroughDigits: false)
///
/// - Digits can roll through the intermediate values (6 → 7 → 8 → 9), like a real board.
/// - Separators (":" or spaces) are drawn without a tile.
/// - Interruptible: a new value mid-flip restarts from what is on screen.
/// - Reduce Motion: a calm cross-fade, no rotation.
/// - Haptics honour `\.shinkansenHapticsEnabled`.
///
/// Compared with `DepartureBoardText` (one rotation of the whole tile), this is the
/// premium, two-flap version for hero moments such as `ExtraSleepReveal`.
struct SplitFlapDisplay: View {
    var text: String
    var fontSize: CGFloat
    var textColor: Color
    var tileColor: Color
    /// Seconds between one tile starting to flip and the next.
    var stagger: Double
    /// Roll digits through the values in between (at most 9 extra flips per tile).
    var cyclesThroughDigits: Bool
    /// Play a light tick as each tile lands.
    var haptics: Bool

    init(
        _ text: String,
        fontSize: CGFloat = 44,
        textColor: Color = .white,
        tileColor: Color = TrainPalette.boardTile,
        stagger: Double = 0.08,
        cyclesThroughDigits: Bool = true,
        haptics: Bool = true
    ) {
        self.text = text
        self.fontSize = fontSize
        self.textColor = textColor
        self.tileColor = tileColor
        self.stagger = max(0, stagger)
        self.cyclesThroughDigits = cyclesThroughDigits
        self.haptics = haptics
    }

    /// Shows `time` as 24-hour "HH:mm" (Japanese timetable style).
    init(
        time: Date,
        fontSize: CGFloat = 44,
        textColor: Color = .white,
        tileColor: Color = TrainPalette.boardTile,
        stagger: Double = 0.08,
        cyclesThroughDigits: Bool = true,
        haptics: Bool = true,
        calendar: Calendar = .current
    ) {
        self.init(
            Self.timeString(time, calendar: calendar),
            fontSize: fontSize,
            textColor: textColor,
            tileColor: tileColor,
            stagger: stagger,
            cyclesThroughDigits: cyclesThroughDigits,
            haptics: haptics
        )
    }

    /// "HH:mm" for `date` in `calendar`'s time zone.
    static func timeString(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// Dynamic Type: callers scale `fontSize` with `@ScaledMetric`; when the board would no
    /// longer fit the available width (large accessibility sizes, long text), it steps down
    /// to a smaller tile size instead of overflowing the card.
    static let fallbackScales: [CGFloat] = [0.8, 0.64, 0.5]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            board(fontSize: fontSize)
            ForEach(Self.fallbackScales, id: \.self) { scale in
                board(fontSize: fontSize * scale)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: text))
        .accessibilityAddTraits(.updatesFrequently)
    }
}

extension SplitFlapDisplay {
    /// One row of tiles at `fontSize`.
    private func board(fontSize: CGFloat) -> some View {
        HStack(spacing: fontSize * 0.08) {
            ForEach(Array(text.enumerated()), id: \.offset) { item in
                let character = item.element
                if character.isLetter || character.isNumber {
                    SplitFlapTile(
                        character: character,
                        delay: Double(item.offset) * stagger,
                        metrics: SplitFlapMetrics(fontSize: fontSize),
                        textColor: textColor,
                        tileColor: tileColor,
                        cyclesThroughDigits: cyclesThroughDigits,
                        haptics: haptics
                    )
                } else {
                    Text(String(character))
                        .font(.system(size: fontSize, weight: .bold, design: .rounded))
                        .foregroundStyle(tileColor)
                        .padding(.horizontal, fontSize * 0.02)
                }
            }
        }
        .fixedSize()
    }
}

/// Sizes for one tile, derived from the font size.
struct SplitFlapMetrics: Sendable, Equatable {
    let fontSize: CGFloat
    var width: CGFloat { fontSize * 0.76 }
    var height: CGFloat { fontSize * 1.22 }
    var seam: CGFloat { max(1, fontSize * 0.035) }
    var corner: CGFloat { fontSize * 0.14 }
}

/// The steps a tile flips through to get from `from` to `to`.
enum SplitFlapSequence {
    /// For two digits with cycling on: every digit after `from` up to `to`, wrapping 9 → 0.
    /// Otherwise just `[to]`.
    static func steps(from: Character, to: Character, cycling: Bool) -> [Character] {
        guard from != to else { return [] }
        guard cycling, let a = from.wholeNumberValue, let b = to.wholeNumberValue,
              (0...9).contains(a), (0...9).contains(b) else {
            return [to]
        }
        let count = (b - a + 10) % 10
        return (1...max(count, 1)).map { offset in
            Character(String((a + offset) % 10))
        }
    }
}

/// One split-flap tile.
private struct SplitFlapTile: View {
    let character: Character
    let delay: Double
    let metrics: SplitFlapMetrics
    let textColor: Color
    let tileColor: Color
    let cyclesThroughDigits: Bool
    let haptics: Bool

    private enum Phase { case idle, falling, landing }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shinkansenHapticsEnabled) private var hapticsEnabled

    /// The character on the upper static half (the newest one).
    @State private var current: Character
    /// The character being flipped away (lower static half and the falling flap).
    @State private var previous: Character
    @State private var phase: Phase = .idle
    @State private var topAngle: Double = 0
    @State private var bottomAngle: Double = 90
    @State private var ticks = 0

    init(
        character: Character,
        delay: Double,
        metrics: SplitFlapMetrics,
        textColor: Color,
        tileColor: Color,
        cyclesThroughDigits: Bool,
        haptics: Bool
    ) {
        self.character = character
        self.delay = delay
        self.metrics = metrics
        self.textColor = textColor
        self.tileColor = tileColor
        self.cyclesThroughDigits = cyclesThroughDigits
        self.haptics = haptics
        _current = State(initialValue: character)
        _previous = State(initialValue: character)
    }

    var body: some View {
        let flipping = phase != .idle
        VStack(spacing: metrics.seam) {
            ZStack {
                half(current, top: true)
                if phase == .falling {
                    half(previous, top: true)
                        .overlay(shade(for: topAngle))
                        .rotation3DEffect(
                            .degrees(topAngle), axis: (x: 1, y: 0, z: 0),
                            anchor: .bottom, perspective: 0.55
                        )
                }
            }
            .zIndex(phase == .falling ? 1 : 0)
            ZStack {
                half(flipping ? previous : current, top: false)
                if phase == .landing {
                    half(current, top: false)
                        .overlay(shade(for: bottomAngle))
                        .rotation3DEffect(
                            .degrees(bottomAngle), axis: (x: 1, y: 0, z: 0),
                            anchor: .top, perspective: 0.55
                        )
                }
            }
        }
        .sensoryFeedback(.impact(weight: .light, intensity: 0.45), trigger: ticks) { _, _ in
            haptics && hapticsEnabled
        }
        .task(id: character) {
            await flip(to: character)
        }
    }

    private func half(_ glyph: Character, top: Bool) -> some View {
        Text(String(glyph))
            .font(.system(size: metrics.fontSize, weight: .bold, design: .rounded).monospacedDigit())
            .foregroundStyle(textColor)
            .frame(width: metrics.width, height: metrics.height)
            .background {
                RoundedRectangle(cornerRadius: metrics.corner, style: .continuous)
                    .fill(tileColor.gradient)
            }
            // Keep only the upper or lower half of the full tile.
            .frame(width: metrics.width, height: metrics.height / 2, alignment: top ? .top : .bottom)
            .clipped()
            .overlay(alignment: top ? .bottom : .top) {
                // A soft inner shadow along the split.
                LinearGradient(
                    colors: [.black.opacity(0.28), .clear],
                    startPoint: top ? .bottom : .top,
                    endPoint: top ? .top : .bottom
                )
                .frame(height: metrics.fontSize * 0.12)
            }
    }

    /// Darkens a flap as it turns edge-on.
    private func shade(for angle: Double) -> some View {
        Color.black.opacity(min(abs(angle) / 90, 1) * 0.5)
    }

    private func flip(to target: Character) async {
        if reduceMotion {
            settle()
            withAnimation(.easeInOut(duration: 0.25)) {
                current = target
                previous = target
            }
            return
        }
        let steps = SplitFlapSequence.steps(from: current, to: target, cycling: cyclesThroughDigits)
        guard !steps.isEmpty else {
            settle()
            return
        }
        try? await Task.sleep(for: .seconds(delay))
        guard !Task.isCancelled else { return }

        // Faster flips while rolling through digits, a full-weight flip for the last one.
        for (index, glyph) in steps.enumerated() {
            let isLast = index == steps.count - 1
            let fall = isLast ? 0.12 : 0.05
            var snap = Transaction()
            snap.disablesAnimations = true
            withTransaction(snap) {
                previous = current
                current = glyph
                topAngle = 0
                bottomAngle = 90
                phase = .falling
            }
            withAnimation(.easeIn(duration: fall)) { topAngle = -90 }
            try? await Task.sleep(for: .seconds(fall))
            if Task.isCancelled { settle(); return }

            withTransaction(snap) { phase = .landing }
            withAnimation(isLast
                ? .spring(response: 0.3, dampingFraction: 0.55)
                : .easeOut(duration: fall)
            ) {
                bottomAngle = 0
            }
            if isLast { ticks &+= 1 }
            try? await Task.sleep(for: .seconds(isLast ? 0.32 : fall))
            if Task.isCancelled { settle(); return }
        }
        settle()
    }

    /// Ends any flip immediately, showing `current`.
    private func settle() {
        var snap = Transaction()
        snap.disablesAnimations = true
        withTransaction(snap) {
            previous = current
            phase = .idle
            topAngle = 0
            bottomAngle = 90
        }
    }
}

#Preview("Split-flap") {
    @Previewable @State var times = ["06:50", "07:10", "07:25", "23:59"]
    @Previewable @State var index = 0
    VStack(spacing: 28) {
        SplitFlapDisplay(times[index], fontSize: 56)
        SplitFlapDisplay(times[index], fontSize: 32, cyclesThroughDigits: false)
        Button("Next time") { index = (index + 1) % times.count }
            .buttonStyle(PrimaryButtonStyle())
    }
    .padding()
    .background(Theme.cream)
}
