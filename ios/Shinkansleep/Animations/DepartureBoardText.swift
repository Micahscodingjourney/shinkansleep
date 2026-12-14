import SwiftUI

/// Split-flap "departure board" text, e.g. for the (adjusted) alarm time.
/// When the text changes, each changed tile flips (staggered left to right).
/// Separators such as ":" are drawn without a tile. Reduce Motion: cross-fade.
///
///     DepartureBoardText("06:40")
///     DepartureBoardText(time: decision.wakeAt, fontSize: 64)
struct DepartureBoardText: View {
    var text: String
    var fontSize: CGFloat
    var textColor: Color
    var tileColor: Color

    init(
        _ text: String,
        fontSize: CGFloat = 44,
        textColor: Color = .white,
        tileColor: Color = TrainPalette.boardTile
    ) {
        self.text = text
        self.fontSize = fontSize
        self.textColor = textColor
        self.tileColor = tileColor
    }

    /// Formats `time` as 24-hour "HH:mm" (Japanese timetable style).
    init(
        time: Date,
        fontSize: CGFloat = 44,
        textColor: Color = .white,
        tileColor: Color = TrainPalette.boardTile,
        calendar: Calendar = .current
    ) {
        let parts = calendar.dateComponents([.hour, .minute], from: time)
        let text = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        self.init(text, fontSize: fontSize, textColor: textColor, tileColor: tileColor)
    }

    var body: some View {
        HStack(spacing: fontSize * 0.08) {
            ForEach(Array(text.enumerated()), id: \.offset) { item in
                let character = item.element
                if character.isLetter || character.isNumber {
                    FlapTile(
                        character: character,
                        index: item.offset,
                        fontSize: fontSize,
                        textColor: textColor,
                        tileColor: tileColor
                    )
                } else {
                    Text(String(character))
                        .font(.system(size: fontSize, weight: .bold, design: .rounded))
                        .foregroundStyle(tileColor)
                        .padding(.horizontal, fontSize * 0.02)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: text))
    }
}

/// One split-flap tile. Flips away to edge-on, swaps the glyph, flips back.
private struct FlapTile: View {
    let character: Character
    let index: Int
    let fontSize: CGFloat
    let textColor: Color
    let tileColor: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: Character
    @State private var flip: Double = 0

    init(character: Character, index: Int, fontSize: CGFloat, textColor: Color, tileColor: Color) {
        self.character = character
        self.index = index
        self.fontSize = fontSize
        self.textColor = textColor
        self.tileColor = tileColor
        _shown = State(initialValue: character)
    }

    var body: some View {
        let corner = fontSize * 0.14
        Text(String(shown))
            .font(.system(size: fontSize, weight: .bold, design: .rounded).monospacedDigit())
            .foregroundStyle(textColor)
            .frame(width: fontSize * 0.74, height: fontSize * 1.2)
            .background {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(tileColor.gradient)
            }
            .overlay {
                // The split between the two flaps.
                Rectangle()
                    .fill(Color.black.opacity(0.4))
                    .frame(height: max(1, fontSize * 0.03))
            }
            .overlay {
                // Darken as the flap turns edge-on.
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(Color.black.opacity(min(abs(flip) / 90, 1) * 0.45))
            }
            .rotation3DEffect(.degrees(flip), axis: (x: 1, y: 0, z: 0), anchor: .center, perspective: 0.5)
            .task(id: character) {
                await flipToCurrent()
            }
    }

    private func flipToCurrent() async {
        guard shown != character else {
            if flip != 0 {
                withAnimation(.easeOut(duration: 0.15)) { flip = 0 }
            }
            return
        }
        if reduceMotion {
            withAnimation(.easeInOut(duration: 0.2)) { shown = character }
            return
        }
        try? await Task.sleep(for: .milliseconds(55 * index))
        if Task.isCancelled { return }
        withAnimation(.easeIn(duration: 0.11)) { flip = 88 }
        try? await Task.sleep(for: .milliseconds(110))
        if Task.isCancelled { return }
        shown = character
        withAnimation(.spring(response: 0.22, dampingFraction: 0.62)) { flip = 0 }
    }
}
