import SwiftUI

// Previews and a small playground for everything in Animations/.
// Nothing here is used by the app at runtime.

/// Interactive playground: buttons send trains left/right, swipe the card,
/// tap a side of the module, flip the departure board.
struct AnimationPlayground: View {
    @State private var passes = 0
    @State private var direction: TrainDirection = .right
    @State private var late = false
    @State private var lastSwipe: TrainDirection?
    @State private var accent: Color = TrainPalette.green

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                ShinkansenView(accent: accent, cars: 1, isSleeping: !late)
                    .frame(width: 220)
                    .padding(.top, 40)

                DepartureBoardText(late ? "07:00" : "06:40", fontSize: 54)

                HStack(spacing: 16) {
                    Button {
                        direction = .left
                        passes += 1
                    } label: {
                        Label("Left", systemImage: "arrow.left")
                            .playgroundPill(TrainPalette.blue)
                    }
                    Button {
                        late.toggle()
                    } label: {
                        Text(late ? "On time" : "25 min late")
                            .playgroundPill(late ? TrainPalette.green : TrainPalette.amber)
                    }
                    Button {
                        direction = .right
                        passes += 1
                    } label: {
                        Label("Right", systemImage: "arrow.right")
                            .labelStyle(TrailingIconLabelStyle())
                            .playgroundPill(TrainPalette.blue)
                    }
                }
                .trainTapStyle()

                Picker("Accent", selection: $accent) {
                    Text("Green").tag(TrainPalette.green)
                    Text("Pink").tag(Color.pink)
                    Text("Amber").tag(TrainPalette.amber)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                VStack(spacing: 8) {
                    Text("Swipe me")
                        .font(.headline)
                    Text(verbatim: lastSwipe.map { "Last swipe: \($0.rawValue)" } ?? "Swipe left or right")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 110)
                .background(.white, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .shinkansenSwipe(accent: accent) { lastSwipe = $0 }
                .padding(.horizontal)

                Text("Tap the left or right side")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 90)
                    .background(.white, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .shinkansenTap(accent: accent)
                    .padding(.horizontal)

                HStack(spacing: 0) {
                    GustView(direction: .right, intensity: 0.8)
                        .frame(width: 140, height: 60)
                    ShinkansenView(accent: accent, cars: 1)
                        .frame(height: 30)
                }

                TrackLoadingView(accent: accent, label: "Checking the Tohoku line…")
                    .padding(.horizontal, 40)
                    .padding(.bottom, 40)
            }
            .fontDesign(.rounded)
        }
        .background(TrainPalette.cream.ignoresSafeArea())
        .shinkansenPassBy(trigger: passes, direction: direction, accent: accent)
        .shinkansenScreenShake()
    }
}

private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.title
            configuration.icon
        }
    }
}

private extension View {
    func playgroundPill(_ color: Color) -> some View {
        font(.callout.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(color, in: Capsule())
    }
}

// MARK: - Previews

#Preview("Playground") {
    AnimationPlayground()
}

#Preview("Trains") {
    VStack(spacing: 32) {
        ShinkansenView()
        ShinkansenView(accent: .pink, cars: 2, facing: .left)
        ShinkansenView(cars: 1, isSleeping: true)
            .frame(width: 200)
        ShinkansenSilhouette()
            .fill(TrainPalette.blue)
            .frame(width: 60, height: 14)
    }
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(TrainPalette.cream)
}

#Preview("Gust of wind") {
    VStack(spacing: 24) {
        GustView(direction: .right, intensity: 1)
            .frame(height: 80)
        GustView(direction: .left, intensity: 0.4)
            .frame(height: 80)
    }
    .padding()
    .background(TrainPalette.blue.opacity(0.15))
}

#Preview("Pass-by") {
    @Previewable @State var count = 0
    @Previewable @State var direction: TrainDirection = .right
    VStack(spacing: 20) {
        Text("Sleep tight")
            .font(.largeTitle.bold())
        HStack {
            Button { direction = .left; count += 1 } label: {
                Text("← Left").playgroundPill(TrainPalette.blue)
            }
            Button { direction = .right; count += 1 } label: {
                Text("Right →").playgroundPill(TrainPalette.blue)
            }
        }
        .trainTapStyle()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(TrainPalette.cream)
    .shinkansenPassBy(trigger: count, direction: direction)
    .shinkansenScreenShake()
}

#Preview("Departure board") {
    @Previewable @State var late = false
    VStack(spacing: 24) {
        DepartureBoardText(late ? "07:00" : "06:40", fontSize: 64)
        DepartureBoardText(time: .now, fontSize: 32)
        Button(late ? "Back on time" : "Delay 20 min") { late.toggle() }
            .trainTapStyle()
    }
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(TrainPalette.cream)
}

#Preview("Loading") {
    VStack(spacing: 30) {
        TrackLoadingView()
        TrackLoadingView(accent: .pink, label: "Fetching delays…")
            .frame(width: 220)
    }
    .padding()
    .background(TrainPalette.cream)
}
