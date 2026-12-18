//
//  AnnouncementHomeCard.swift
//  Shinkansleep — Features/Announcements
//
//  Wave 3 (listen), docs/WAVE3.md §4: "Platform mode" on Home. Off by default; one tap turns on
//  the on-device announcement listener for up to 30 minutes, with the Listening pill and the
//  events heard ("Platform changed to 15"). Information only: nothing here moves an alarm.
//

import SwiftUI

struct AnnouncementHomeCard: View {
    @Environment(AppServices.self) private var services
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var listener = AnnouncementListener.shared

    /// The line of the next enabled plan, for the feed cross-check.
    private var planLine: ShinkansenLine? { services.planStore.enabledPlans.first?.line }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if listener.isRunning {
                ListeningPill(listener: listener)
                    .transition(.opacity)
                if listener.mode?.isNap == true {
                    Text("Listening during your train nap.")
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(Theme.secondaryInk)
                }
            } else {
                intro
            }
            ForEach(listener.heard) { item in
                AnnouncementEventCard(item: item)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
            if !listener.isRunning, !listener.heard.isEmpty {
                Button("Clear") { listener.clear() }
                    .font(.system(.footnote, design: .rounded, weight: .semibold))
                    .buttonStyle(.borderless)
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.45), value: listener.heard)
        .animation(reduceMotion ? nil : .spring(duration: 0.35), value: listener.phase)
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "ear.badge.waveform")
                    .font(.title2)
                    .foregroundStyle(Theme.blue)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Platform mode")
                        .font(.system(.headline, design: .rounded))
                        .foregroundStyle(Theme.ink)
                    Text("Listens for platform changes and delays in Japanese announcements.")
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(Theme.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let problem = listener.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(.footnote, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                Task { await listener.start(.platform(line: planLine)) }
            } label: {
                Label("Start listening", systemImage: "mic.fill")
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
            }
            .buttonStyle(.bordered)
            .tint(Theme.blue)
            Text("Transcribed on this iPhone and never recorded. Stops by itself after 30 minutes.")
                .font(.system(.caption, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}
