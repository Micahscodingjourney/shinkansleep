//
//  AlarmTimeBoard.swift
//  Shinkansleep — Features/Home
//
//  The big alarm time on Home, as a split-flap departure board. When a decision moves the
//  alarm later, the extra-sleep reveal plays once for that change (old time pushed off by a
//  train, new time flips in, "+N min sleep" pops with the extraSleepWin haptic).
//  "Once" survives relaunches: the last revealed change is remembered in UserDefaults.
//

import SwiftUI

struct AlarmTimeBoard: View {
    var record: ScheduledAlarm
    var accent: Color
    var fontSize: CGFloat

    /// Key of the last shift we celebrated (normal wake + fire date).
    @AppStorage("home.revealedShiftKey") private var revealedKey = ""
    /// The change being revealed while this view lives (stays in its finished state).
    @State private var revealing: String?

    private var shiftKey: String {
        "\(Int(record.normalWakeAt.timeIntervalSince1970))-\(Int(record.fireDate.timeIntervalSince1970))"
    }

    private var isShifted: Bool { record.extraSleepMinutes > 0 }

    var body: some View {
        Group {
            if isShifted, revealing == shiftKey {
                ExtraSleepReveal(oldTime: record.normalWakeAt, newTime: record.fireDate,
                                 extraMinutes: record.extraSleepMinutes, trigger: shiftKey,
                                 fontSize: fontSize, accent: accent, revealOnAppear: true)
                    .id(shiftKey)
            } else {
                VStack(alignment: .leading, spacing: fontSize * 0.25) {
                    SplitFlapDisplay(time: record.fireDate, fontSize: fontSize, haptics: false)
                        .accessibilityHidden(true)
                    if isShifted {
                        ExtraSleepBadge(minutes: record.extraSleepMinutes, accent: accent, fontSize: fontSize)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task(id: shiftKey) {
            guard isShifted, revealedKey != shiftKey, !ScreenshotMode.isActive else { return }
            revealedKey = shiftKey
            revealing = shiftKey
        }
    }
}

/// The static "+N min sleep" capsule shown after the reveal has played.
struct ExtraSleepBadge: View {
    var minutes: Int
    var accent: Color
    var fontSize: CGFloat

    var body: some View {
        Label {
            Text("+\(minutes) min sleep")
        } icon: {
            Image(systemName: "moon.zzz.fill")
        }
        .font(.system(size: max(14, fontSize * 0.3), weight: .bold, design: .rounded))
        .foregroundStyle(.white)
        .padding(.horizontal, fontSize * 0.28)
        .padding(.vertical, fontSize * 0.12)
        .background(accent.gradient, in: .capsule)
        .accessibilityHidden(true)
    }
}
