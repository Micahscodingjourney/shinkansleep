//
//  ExperienceSettingsSection.swift
//  Shinkansleep — Features/Settings
//
//  Alarm sound (system or an original station chime, with a preview), the train-aware
//  snooze explanation, and a way into "My journey" (trains, badges, Year in Sleep).
//

import AVFoundation
import SwiftUI

struct ExperienceSettingsSection: View {
    @Environment(AppServices.self) private var services
    @State private var preview = ChimePreview()
    @State private var showsCollection = false

    var body: some View {
        @Bindable var settings = services.settings
        Section {
            Picker("Alarm sound", selection: $settings.alarmSound) {
                ForEach(AlarmSound.allCases) { sound in
                    Text(LocalizedStringKey(sound.displayName)).tag(sound)
                }
            }
            .onChange(of: settings.alarmSound) { _, sound in
                preview.play(sound)
                Task {
                    await services.alarms.refreshPresentation(plans: services.planStore.enabledPlans,
                                                              decisions: services.refresh.decisions)
                }
            }
            if settings.alarmSound != .system {
                Button(preview.isPlaying ? "Stop preview" : "Play preview",
                       systemImage: preview.isPlaying ? "stop.fill" : "play.fill") {
                    if preview.isPlaying { preview.stop() } else { preview.play(settings.alarmSound) }
                }
            }
            Button("My trains, badges and Year in Sleep", systemImage: "tram.circle") {
                showsCollection = true
            }
            .fullScreenCover(isPresented: $showsCollection) {
                CollectionView(tab: .trains)
            }
        } header: {
            Text("Wake-up")
        } footer: {
            Text("Snooze is train-aware: the alarm offers a snooze only when two in a row still leave your full prep time; otherwise it offers “Open app”. The chimes are original Shinkansleep melodies.")
        }
        .onDisappear { preview.stop() }
    }
}

/// Plays a chime once from the app bundle.
@MainActor
@Observable
final class ChimePreview {
    private(set) var isPlaying = false
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var token = 0

    func play(_ sound: AlarmSound) {
        stop()
        guard let file = sound.fileName,
              let url = Bundle.main.url(forResource: (file as NSString).deletingPathExtension,
                                        withExtension: (file as NSString).pathExtension),
              let player = try? AVAudioPlayer(contentsOf: url) else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        player.play()
        let duration = player.duration
        self.player = player
        isPlaying = true
        token += 1
        let current = token
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard let self, self.token == current else { return }
            self.isPlaying = false
        }
    }

    func stop() {
        player?.stop()
        player = nil
        isPlaying = false
    }
}
