import SwiftUI

/// The signature "extra sleep" moment. When `trigger` changes:
///
/// 1. a bullet train slides in from the right and pushes the old wake time off the board,
/// 2. the board slides back and the new time flips in tile by tile (`SplitFlapDisplay`),
/// 3. a "+20 min sleep" badge pops in with a spring and a soft success haptic plays.
///
///     @State private var reveals = 0
///     ExtraSleepReveal(oldTime: scheduled, newTime: adjusted, extraMinutes: 20, trigger: reveals)
///     // when the alarm moves later: reveals += 1
///
/// Before the first trigger it shows `oldTime` (or the finished state if `revealOnAppear`
/// is set, after playing once). Retriggering mid-animation restarts cleanly.
/// Reduce Motion: no train; the time and badge cross-fade in.
/// The train uses `\.shinkansenLivery`; haptics honour `\.shinkansenHapticsEnabled`.
struct ExtraSleepReveal<Trigger: Equatable>: View {
    var oldTime: Date
    var newTime: Date
    var extraMinutes: Int
    var trigger: Trigger
    var fontSize: CGFloat
    var accent: Color
    var revealOnAppear: Bool
    var calendar: Calendar

    init(
        oldTime: Date,
        newTime: Date,
        extraMinutes: Int,
        trigger: Trigger,
        fontSize: CGFloat = 56,
        accent: Color = TrainPalette.green,
        revealOnAppear: Bool = false,
        calendar: Calendar = .current
    ) {
        self.oldTime = oldTime
        self.newTime = newTime
        self.extraMinutes = extraMinutes
        self.trigger = trigger
        self.fontSize = fontSize
        self.accent = accent
        self.revealOnAppear = revealOnAppear
        self.calendar = calendar
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shinkansenHapticsEnabled) private var hapticsEnabled
    @Environment(\.shinkansenLivery) private var livery

    /// Text on the board; nil until the first layout means "old time".
    @State private var boardText: String?
    @State private var boardOffset: CGFloat = 0
    @State private var boardOpacity: Double = 1
    /// 0 = train just off the right edge, 1 = just off the left edge.
    @State private var trainProgress: CGFloat = 0
    @State private var trainVisible = false
    @State private var badgeShown = false
    @State private var run = 0
    @State private var width: CGFloat = 0

    private var oldText: String { SplitFlapDisplay.timeString(oldTime, calendar: calendar) }
    private var newText: String { SplitFlapDisplay.timeString(newTime, calendar: calendar) }

    var body: some View {
        let trainHeight = fontSize * 0.85
        let trainWidth = trainHeight * TrainGeometry.aspectRatio(cars: 3)
        let travel = (width + trainWidth) / 2

        VStack(spacing: fontSize * 0.3) {
            ZStack {
                SplitFlapDisplay(boardText ?? oldText, fontSize: fontSize, haptics: true)
                    .offset(x: boardOffset)
                    .opacity(boardOpacity)
                    .blur(radius: reduceMotion ? 0 : abs(boardOffset) / max(width, 1) * 6)

                if trainVisible {
                    ShinkansenView(accent: accent, cars: 3, facing: .left, livery: livery)
                        .frame(width: trainWidth, height: trainHeight)
                        .offset(x: travel - 2 * travel * trainProgress, y: fontSize * 0.1)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity)
            .clipped()

            badge
                .scaleEffect(badgeShown ? 1 : (reduceMotion ? 1 : 0.3))
                .opacity(badgeShown ? 1 : 0)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            width = newWidth
        }
        .onChange(of: trigger) {
            run &+= 1
        }
        .onAppear {
            if revealOnAppear, run == 0 { run = 1 }
        }
        .task(id: run) {
            guard run > 0 else { return }
            await play()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var badge: some View {
        Label {
            Text("+\(extraMinutes) min sleep")
        } icon: {
            Image(systemName: "moon.zzz.fill")
        }
        .font(.system(size: max(14, fontSize * 0.3), weight: .bold, design: .rounded))
        .foregroundStyle(.white)
        .padding(.horizontal, fontSize * 0.28)
        .padding(.vertical, fontSize * 0.12)
        .background(accent.gradient, in: .capsule)
        .shadow(color: accent.opacity(0.35), radius: 10, y: 4)
    }

    private var accessibilityText: Text {
        if badgeShown {
            Text("Wake-up moved from \(oldText) to \(newText). \(extraMinutes) more minutes of sleep.")
        } else {
            Text("Wake-up at \(boardText ?? oldText)")
        }
    }

    // MARK: Sequence

    private func play() async {
        let old = oldText
        let new = newText
        resetInstantly(showing: old)

        if reduceMotion {
            withAnimation(.easeInOut(duration: 0.45)) {
                boardText = new
                badgeShown = true
            }
            playHaptic(.extraSleepWin)
            return
        }

        // 1. The train slides in from the right and shoves the old time away.
        trainVisible = true
        playHaptic(.trainPass(approach: 0.45, fade: 0.55))
        withAnimation(.timingCurve(0.45, 0.0, 0.25, 1.0, duration: 1.0)) {
            trainProgress = 1
        }
        guard await pause(0.3) else { return }
        withAnimation(.easeIn(duration: 0.32)) {
            boardOffset = -max(width, 200) * 0.75
            boardOpacity = 0
        }
        guard await pause(0.36) else { return }

        // 2. The board springs back in behind the train and flips to the new time.
        var snap = Transaction()
        snap.disablesAnimations = true
        withTransaction(snap) { boardOffset = max(width, 200) * 0.35 }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.82)) {
            boardOffset = 0
            boardOpacity = 1
        }
        guard await pause(0.2) else { return }
        boardText = new
        let flipTime = 0.08 * Double(new.count) + 0.45
        guard await pause(flipTime) else { return }

        // 3. The badge pops.
        withAnimation(.spring(response: 0.42, dampingFraction: 0.55)) {
            badgeShown = true
        }
        playHaptic(.extraSleepWin)
        guard await pause(0.4) else { return }
        trainVisible = false
    }

    /// Sleeps; false if the sequence was interrupted.
    private func pause(_ seconds: Double) async -> Bool {
        try? await Task.sleep(for: .seconds(seconds))
        return !Task.isCancelled
    }

    private func resetInstantly(showing text: String) {
        var snap = Transaction()
        snap.disablesAnimations = true
        withTransaction(snap) {
            boardText = text
            boardOffset = 0
            boardOpacity = 1
            trainProgress = 0
            trainVisible = false
            badgeShown = false
        }
    }

    private func playHaptic(_ cue: HapticCue) {
        guard hapticsEnabled else { return }
        HapticChoreography.shared.play(cue)
    }
}

#Preview("Extra sleep reveal") {
    @Previewable @State var reveals = 0
    let old = Date(timeIntervalSinceReferenceDate: 0).addingTimeInterval(6 * 3600 + 30 * 60)
    VStack(spacing: 40) {
        ExtraSleepReveal(
            oldTime: old,
            newTime: old.addingTimeInterval(20 * 60),
            extraMinutes: 20,
            trigger: reveals,
            calendar: {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
                return calendar
            }()
        )
        Button("Delay!") { reveals += 1 }
            .buttonStyle(PrimaryButtonStyle())
    }
    .padding()
    .background(Theme.cream)
}
