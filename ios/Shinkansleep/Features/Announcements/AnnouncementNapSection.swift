//
//  AnnouncementNapSection.swift
//  Shinkansleep — Features/Announcements
//
//  Wave 3 (listen), docs/WAVE3.md §4: the announcement listener during a train nap. Off by
//  default. When on, hearing "次は<your stop>" or "まもなく<your stop>" (or a stop past yours) can
//  make the nap alarm ring sooner, never later (`AnnouncementNapRule`). Other events are shown.
//

import SwiftUI

struct AnnouncementNapSection: View {
    let trip: NapTrip

    @State private var listener = AnnouncementListener.shared

    /// True when the listener runs for this nap.
    private var isOn: Bool {
        guard listener.isRunning, case .nap(let napID, _) = listener.mode else { return false }
        return napID == trip.id
    }

    private var forThisNap: [HeardAnnouncement] {
        guard case .nap(let napID, _) = listener.mode, napID == trip.id else { return [] }
        return listener.heard
    }

    /// The phrase the train will say, in Japanese as announced: "次は京都".
    private var cue: String {
        "次は\(AnnouncementWording.stationName(trip.route.destinationID, japanese: true))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: Binding(get: { isOn }, set: { on in
                Task {
                    if on {
                        await listener.start(.nap(napID: trip.id, line: trip.route.line))
                    } else {
                        await listener.stop()
                    }
                }
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Listen for announcements", systemImage: "ear.badge.waveform")
                        .font(.system(.subheadline, design: .rounded, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Text("If I hear “\(cue)”, I'll wake you sooner. Announcements never make the alarm later.")
                        .font(.system(.caption, design: .rounded))
                        .foregroundStyle(Theme.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(trip.route.line.color)
            if isOn {
                ListeningPill(listener: listener)
            } else if let problem = listener.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(.footnote, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(forThisNap) { item in
                AnnouncementEventCard(item: item)
            }
            Text("Transcribed on this iPhone and never recorded. Keep your iPhone where it can hear the train.")
                .font(.system(.caption2, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}
