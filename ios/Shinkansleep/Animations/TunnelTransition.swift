import SwiftUI

// A "through the tunnel" transition: the screen darkens from the edges inwards as if the
// train enters a tunnel, a few light streaks rush past, and the next view emerges.
//
// Two ways to use it:
//
// 1. As a plain SwiftUI `Transition` on views that are inserted / removed:
//
//        if showDetails {
//            DetailsView()
//                .tunnelTransition()
//        }
//        // withAnimation(.smooth(duration: 0.6)) { showDetails.toggle() }
//
// 2. As a container that swaps its content through the tunnel in a proper two-step
//    sequence (close over the old view, swap in the dark, open onto the new one):
//
//        TunnelSwap(value: selectedTab) { tab in
//            TabContent(tab)
//        }
//
// Custom `NavigationTransition`s are not public API on iOS 26 (only `.automatic` and
// `.zoom`), so push/pop transitions are not faked here; use `TunnelSwap` for in-place
// screen changes instead.
//
// Reduce Motion: both fall back to a calm cross-fade.

// MARK: - Transition

/// The tunnel as a SwiftUI `Transition`. Insertion emerges from the dark tunnel with a
/// light streak; removal is swallowed by the tunnel. Reduce Motion: opacity only.
struct TunnelTransition: Transition {
    /// Colour of the tunnel walls.
    var darkness: Color = Color(red: 0.03, green: 0.04, blue: 0.08)
    /// Colour of the rushing light streaks.
    var light: Color = TrainPalette.headlight

    func body(content: Content, phase: TransitionPhase) -> some View {
        TunnelTransitionBody(content: content, phase: phase, darkness: darkness, light: light)
    }
}

private struct TunnelTransitionBody<Content: View>: View {
    let content: Content
    let phase: TransitionPhase
    let darkness: Color
    let light: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // -1 = about to appear, 0 = on screen, 1 = gone.
        let value = phase.value
        let closure = min(abs(value), 1)
        if reduceMotion {
            content.opacity(phase.isIdentity ? 1 : 0)
        } else {
            content
                .scaleEffect(1 + 0.1 * value)
                .blur(radius: 6 * closure)
                .overlay {
                    TunnelOverlay(
                        closure: closure,
                        streak: value < 0 ? value + 1 : value,
                        darkness: darkness,
                        light: light
                    )
                }
        }
    }
}

extension View {
    /// Inserts / removes this view through a tunnel (see `TunnelTransition`).
    /// Drive it with an animation, e.g. `withAnimation(.smooth(duration: 0.6))`.
    func tunnelTransition(
        darkness: Color = Color(red: 0.03, green: 0.04, blue: 0.08),
        light: Color = TrainPalette.headlight
    ) -> some View {
        transition(TunnelTransition(darkness: darkness, light: light))
    }
}

// MARK: - Container

/// Swaps its content through the tunnel whenever `value` changes:
/// the edges close in over the old content (0.35 s), the content is swapped in the dark,
/// then the tunnel opens onto the new content while light streaks rush past.
/// Interruptible: changing `value` again mid-way continues from the current state.
///
///     TunnelSwap(value: step) { step in
///         OnboardingPage(step)
///     }
struct TunnelSwap<Value: Hashable, Content: View>: View {
    var value: Value
    var darkness: Color
    var light: Color
    @ViewBuilder var content: (Value) -> Content

    init(
        value: Value,
        darkness: Color = Color(red: 0.03, green: 0.04, blue: 0.08),
        light: Color = TrainPalette.headlight,
        @ViewBuilder content: @escaping (Value) -> Content
    ) {
        self.value = value
        self.darkness = darkness
        self.light = light
        self.content = content
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: Value?
    @State private var closure: Double = 0
    @State private var streak: Double = 0
    @State private var zoom: CGFloat = 1

    var body: some View {
        let current = shown ?? value
        ZStack {
            content(current)
                .id(current)
                .transition(.opacity)
                .scaleEffect(zoom)
                .blur(radius: 6 * closure)
        }
        .overlay {
            if !reduceMotion {
                TunnelOverlay(closure: closure, streak: streak, darkness: darkness, light: light)
            }
        }
        .clipped()
        .task(id: value) {
            await swap(to: value)
        }
    }

    private func swap(to target: Value) async {
        guard let from = shown else {
            shown = target
            return
        }
        guard from != target || closure > 0 else { return }

        if reduceMotion {
            withAnimation(.easeInOut(duration: 0.35)) { shown = target }
            return
        }

        // Into the tunnel.
        withAnimation(.easeIn(duration: 0.35)) {
            closure = 1
            zoom = 1.08
        }
        try? await Task.sleep(for: .seconds(0.35))
        guard !Task.isCancelled else { return }

        // Swap in the dark, then rush out with the light.
        var snap = Transaction()
        snap.disablesAnimations = true
        withTransaction(snap) {
            shown = target
            zoom = 0.94
            streak = 0
        }
        withAnimation(.spring(response: 0.6, dampingFraction: 0.9)) {
            closure = 0
            zoom = 1
        }
        withAnimation(.easeOut(duration: 0.55)) {
            streak = 1
        }
    }
}

// MARK: - Overlay pieces

/// The darkness closing in from the edges plus the light streaks.
private struct TunnelOverlay: View {
    /// 0 = open (nothing drawn), 1 = fully dark.
    var closure: Double
    /// 0...1 sweep of the light streaks; nothing is drawn at the ends.
    var streak: Double
    var darkness: Color
    var light: Color

    var body: some View {
        ZStack {
            TunnelWalls(closure: closure)
                .fill(darkness, style: FillStyle(eoFill: true))
                .blur(radius: 28)
            LightStreaks(progress: streak)
                .fill(light)
                .blur(radius: 1.5)
                .shadow(color: light.opacity(0.9), radius: 10)
                .blendMode(.plusLighter)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A rectangle with an elliptical hole that shrinks to nothing as `closure` goes 0 → 1.
/// Fill it with `eoFill`.
struct TunnelWalls: Shape {
    var closure: Double

    var animatableData: Double {
        get { closure }
        set { closure = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard closure > 0.001 else { return path }
        // Overshoot the bounds so the blur never shows a soft outer edge.
        path.addRect(rect.insetBy(dx: -60, dy: -60))
        let open = 1 - min(max(closure, 0), 1)
        // At open == 1 the hole is comfortably bigger than the corners.
        let rx = rect.width * 0.8 * open
        let ry = rect.height * 0.8 * open
        if rx > 0.5, ry > 0.5 {
            path.addEllipse(in: CGRect(x: rect.midX - rx, y: rect.midY - ry, width: rx * 2, height: ry * 2))
        }
        return path
    }
}

/// A few thin light streaks rushing left to right as `progress` goes 0 → 1, at
/// slightly different speeds and heights, like lamps in a tunnel wall.
struct LightStreaks: Shape {
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    /// (height as a fraction, length as a fraction of width, speed, thickness)
    private static let lanes: [(y: CGFloat, length: CGFloat, speed: Double, thickness: CGFloat)] = [
        (0.22, 0.45, 1.25, 2.0),
        (0.48, 0.7, 1.0, 3.5),
        (0.55, 0.35, 1.4, 1.5),
        (0.8, 0.5, 1.15, 2.5),
    ]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard progress > 0, progress < 1 else { return path }
        for lane in Self.lanes {
            let length = rect.width * lane.length
            let p = CGFloat(min(progress * lane.speed, 1))
            let x = rect.minX - length + (rect.width + length) * p
            let y = rect.minY + rect.height * lane.y
            path.addRoundedRect(
                in: CGRect(x: x, y: y - lane.thickness / 2, width: length, height: lane.thickness),
                cornerSize: CGSize(width: lane.thickness / 2, height: lane.thickness / 2)
            )
        }
        return path
    }
}

// MARK: - Previews

#Preview("Tunnel swap") {
    @Previewable @State var page = 0
    TunnelSwap(value: page) { page in
        ZStack {
            (page.isMultiple(of: 2) ? Theme.cream : Color(hex: "#CFE3F7"))
            VStack(spacing: 12) {
                Text("Page \(page + 1)")
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                ShinkansenView(cars: 2).frame(width: 220)
            }
        }
    }
    .ignoresSafeArea()
    .onTapGesture { page += 1 }
}

#Preview("Tunnel transition") {
    @Previewable @State var show = false
    ZStack {
        Theme.cream.ignoresSafeArea()
        if show {
            Theme.blue
                .overlay(Text("Arrived").font(.largeTitle.bold()).foregroundStyle(.white))
                .ignoresSafeArea()
                .tunnelTransition()
        }
        Button(show ? "Back" : "Depart") {
            withAnimation(.smooth(duration: 0.7)) { show.toggle() }
        }
        .buttonStyle(PrimaryButtonStyle())
        .padding()
        .frame(maxHeight: .infinity, alignment: .bottom)
    }
}
