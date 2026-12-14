import SwiftUI

/// A playful button style: the label squishes down like a train settling on its
/// springs and a few little steam puffs pop out from the bottom corners.
/// A light haptic plays on press. Reduce Motion: a subtle dim only, no puffs.
///
///     Button("Snooze") { ... }
///         .trainTapStyle()
///
/// The style does not draw a background; style the label as you like.
struct TrainButtonStyle: ButtonStyle {
    var puffTint: Color
    var haptics: Bool

    init(puffTint: Color = Color(white: 0.9), haptics: Bool = true) {
        self.puffTint = puffTint
        self.haptics = haptics
    }

    func makeBody(configuration: Configuration) -> some View {
        TrainButtonStyleBody(configuration: configuration, puffTint: puffTint, haptics: haptics)
    }
}

extension View {
    /// Applies `TrainButtonStyle` to buttons in this view.
    func trainTapStyle(puffTint: Color = Color(white: 0.9), haptics: Bool = true) -> some View {
        buttonStyle(TrainButtonStyle(puffTint: puffTint, haptics: haptics))
    }
}

private struct TrainButtonStyleBody: View {
    let configuration: ButtonStyleConfiguration
    let puffTint: Color
    let haptics: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shinkansenHapticsEnabled) private var hapticsEnabled
    @Environment(\.isEnabled) private var isEnabled
    @State private var puffs = 0

    var body: some View {
        let pressed = configuration.isPressed
        let squish = pressed && !reduceMotion
        let playHaptic = haptics && hapticsEnabled && isEnabled

        configuration.label
            .scaleEffect(x: squish ? 1.03 : 1, y: squish ? 0.92 : 1, anchor: .bottom)
            .opacity(pressed && reduceMotion ? 0.75 : 1)
            .animation(
                pressed
                    ? .spring(response: 0.16, dampingFraction: 0.7)
                    : .spring(response: 0.38, dampingFraction: 0.45),
                value: pressed
            )
            .background {
                if puffs > 0, !reduceMotion {
                    PuffBurst(tint: puffTint)
                        .id(puffs)
                }
            }
            .onChange(of: pressed) { _, isDown in
                if isDown { puffs &+= 1 }
            }
            .sensoryFeedback(.impact(weight: .light, intensity: 0.55), trigger: pressed) { _, isDown in
                isDown && playHaptic
            }
    }
}

/// One burst of puffs from the two bottom corners. Recreated (via `.id`) per press.
private struct PuffBurst: View {
    let tint: Color
    @State private var progress: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                ForEach(0..<6, id: \.self) { i in
                    let side: CGFloat = i.isMultiple(of: 2) ? -1 : 1
                    let k = CGFloat(i / 2)
                    let diameter = 9 + k * 4
                    Circle()
                        .fill(tint)
                        .overlay(Circle().stroke(Color.black.opacity(0.05), lineWidth: 0.5))
                        .frame(width: diameter, height: diameter)
                        .scaleEffect(0.3 + 0.9 * progress)
                        .position(
                            x: size.width / 2 + side * (size.width / 2 - 6 + (6 + k * 9) * progress),
                            y: size.height - 3 - k * 3 * progress
                        )
                        .opacity(Double(1 - progress) * 0.95)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            withAnimation(.easeOut(duration: 0.5)) { progress = 1 }
        }
    }
}
