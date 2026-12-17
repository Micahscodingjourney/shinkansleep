//
//  IntelligenceSettingsSection.swift
//  Shinkansleep — Intelligence
//
//  Settings for the on-device AI features: Smart features (model on/off), Morning briefing
//  (style, voice, preview), Smart wake (opt-in, window), Use my calendar, and the local eval
//  log summary (docs/AI.md 10.3).
//

import AVFoundation
import SwiftUI

struct IntelligenceSettingsSection: View {
    @Environment(IntelligenceCoordinator.self) private var intelligence

    var body: some View {
        @Bindable var store = intelligence.store

        Section {
            Toggle("Smart features", isOn: $store.smartFeaturesEnabled)
                .onChange(of: store.smartFeaturesEnabled) { _, _ in intelligence.availability.refresh() }
            LabeledContent("Apple Intelligence") { Text(availabilityText) }
        } header: {
            Text("Intelligence")
        } footer: {
            Text("Everything runs on this iPhone. When Apple Intelligence isn't available, answers come from built-in rules.")
        }

        Section {
            Toggle("Morning briefing", isOn: $store.briefingEnabled)
            if store.briefingEnabled {
                Picker("Style", selection: $store.briefingStyle) {
                    Text("Calm").tag(BriefingStyle.calm)
                    Text("Cheerful").tag(BriefingStyle.cheerful)
                    Text("Brief").tag(BriefingStyle.brief)
                }
                Picker("Voice", selection: $store.briefingVoiceIdentifier) {
                    Text("Automatic").tag(String?.none)
                    ForEach(voices, id: \.identifier) { voice in
                        Text(verbatim: "\(voice.name) (\(voice.language))").tag(String?.some(voice.identifier))
                    }
                }
                Button("Preview") { Task { await intelligence.previewBriefing() } }
            }
        } footer: {
            Text("Spoken when you open the app after your alarm. Follows the silent switch.")
        }

        Section {
            Toggle("Smart wake", isOn: Binding(
                get: { store.smartWakeEnabled },
                set: { value in Task { await intelligence.enableSmartWake(value) } }))
            if store.smartWakeEnabled {
                Stepper(value: $store.smartWakeWindowMinutes, in: 5...WakeEnvelope.maxWindowMinutes, step: 5) {
                    LabeledContent("Up to") { Text("\(store.smartWakeWindowMinutes) min earlier") }
                }
                LabeledContent("Nights learned", value: "\(store.profile.nights)")
                if store.profile.nights < IntelligenceCoordinator.minimumNights {
                    Text("Needs \(IntelligenceCoordinator.minimumNights) nights of sleep stages from Apple Watch in Health.")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryInk)
                }
                Button("Reset learning", role: .destructive) { store.resetLearning() }
            }
            Toggle("Use my calendar", isOn: Binding(
                get: { store.calendarEnabled },
                set: { value in Task { await intelligence.enableCalendar(value) } }))
        } footer: {
            Text("Smart wake may ring a little earlier when you're usually in light sleep, never later. Your mood check-ins teach it; they stay on this iPhone.")
        }

        Section("Model checks") {
            ForEach(features, id: \.self) { feature in
                LabeledContent(featureName(feature), value: summary(feature))
            }
        }
    }

    private var features: [IntelligenceEvalRecord.Feature] { [.briefing, .askRouter, .askAgent, .ticket] }

    private var voices: [AVSpeechSynthesisVoice] {
        BriefingSpeaker.voices(language: Locale.current.identifier.hasPrefix("ja") ? "ja-JP" : "en-US")
    }

    private var availabilityText: LocalizedStringKey {
        switch intelligence.availability.mode {
        case .onDevice: "On"
        case .unavailable(let reason): reason == "userDisabled" ? "Off" : "Unavailable"
        }
    }

    private func featureName(_ feature: IntelligenceEvalRecord.Feature) -> LocalizedStringKey {
        switch feature {
        case .briefing: "Briefing"
        case .askRouter: "Ask (router)"
        case .askAgent: "Ask (agent)"
        case .ticket: "Ticket scan"
        }
    }

    private func summary(_ feature: IntelligenceEvalRecord.Feature) -> String {
        let log = intelligence.store.evalLog
        guard let rate = log.passRate(feature) else { return String(localized: "No runs yet") }
        let p95 = log.p95Latency(feature).map { " · p95 \($0) ms" } ?? ""
        let percent = "\(Int((rate * 100).rounded()))%"
        return String(localized: "\(percent) passed") + p95
    }
}
