//
//  WatchSettingsSection.swift
//  Shinkansleep — Features/Settings
//
//  Settings > Apple Watch: the opt-in "Wake on my wrist" smart alarm (docs/AI.md 8.5).
//

import SwiftUI

struct WatchSettingsSection: View {
    @State private var watch = WatchSyncService.shared

    var body: some View {
        Section {
            Toggle(isOn: $watch.wristWakeEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Wake on my wrist")
                        .font(.system(.body, design: .rounded, weight: .semibold))
                    Text("Your watch buzzes when you are in light sleep, up to \(watch.wristWindowMinutes) min before your alarm. Never later.")
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(Theme.secondaryInk)
                }
            }
            .tint(Theme.green)
            if watch.wristWakeEnabled {
                Picker("Wake window", selection: $watch.wristWindowMinutes) {
                    ForEach(WatchSyncService.windowChoices, id: \.self) { minutes in
                        Text("\(minutes) min").tag(minutes)
                    }
                }
                if !watch.isPaired {
                    Label("No paired Apple Watch found.", systemImage: "applewatch.slash")
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(Theme.secondaryInk)
                } else if !watch.isWatchAppInstalled {
                    Label("Install Shinkansleep on your watch from the Watch app.", systemImage: "applewatch")
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(Theme.amber)
                }
                if let last = watch.lastWristWake, let reason = last.reason, let fired = last.firedAt {
                    LabeledContent("Last wrist wake") {
                        Text(fired, format: .dateTime.weekday().hour().minute())
                    }
                    Text(reason)
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(Theme.secondaryInk)
                }
                LabeledContent("Detector") {
                    if watch.weights.trainedNights == 0 {
                        Text("Starting settings")
                    } else {
                        Text("Learned from \(watch.weights.trainedNights) nights")
                    }
                }
                Button("Reset wrist learning", role: .destructive) {
                    watch.resetLearning()
                }
            }
        } header: {
            Text("Apple Watch")
        } footer: {
            Text("Open Shinkansleep on your watch before bed to arm it (watchOS only lets an open app schedule its smart alarm). Your watch reads heart rate and motion in the wake window; nothing leaves your devices. Your iPhone alarm still rings at the decided time as a backup.")
        }
    }
}
