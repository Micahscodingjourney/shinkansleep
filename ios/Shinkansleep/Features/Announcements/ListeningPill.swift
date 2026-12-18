//
//  ListeningPill.swift
//  Shinkansleep — Features/Announcements
//
//  Wave 3 (listen), docs/WAVE3.md §4: the "Listening" pill shown while the microphone is on, with
//  a running timer, the words being heard (memory only) and a stop button. Always visible while
//  listening so the microphone is never on without the user seeing it.
//

import SwiftUI

struct ListeningPill: View {
    let listener: AnnouncementListener

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .symbolEffect(.variableColor.iterative, isActive: listener.isListening && !reduceMotion)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
                if listener.isListening, let startedAt = listener.startedAt {
                    Text(startedAt, style: .timer)
                        .font(.system(.subheadline, design: .rounded, weight: .semibold))
                        .monospacedDigit()
                        .opacity(0.8)
                }
                Spacer(minLength: 4)
                if listener.isRunning {
                    Button {
                        Task { await listener.stop() }
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .font(.title3)
                    }
                    .accessibilityLabel("Stop listening")
                }
            }
            if listener.isListening, !listener.liveText.isEmpty {
                Text(verbatim: listener.liveText)
                    .font(.system(.caption, design: .rounded))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .opacity(0.85)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Theme.blue.gradient, in: .rect(cornerRadius: 22))
        .animation(reduceMotion ? nil : .spring(duration: 0.35), value: listener.liveText)
        .accessibilityElement(children: .contain)
    }

    private var symbol: String {
        switch listener.phase {
        case .downloading: "arrow.down.circle"
        case .preparing: "ear"
        default: "waveform"
        }
    }

    private var title: LocalizedStringKey {
        switch listener.phase {
        case .preparing: "Getting ready…"
        case .downloading: "Downloading Japanese speech…"
        default: "Listening"
        }
    }
}
