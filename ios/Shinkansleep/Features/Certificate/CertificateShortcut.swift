//
//  CertificateShortcut.swift
//  Shinkansleep — Features/Certificate
//
//  A small Home button that appears only when a line in today's plans was delayed or
//  suspended, and opens the delay certificate kit.
//

import SwiftUI

struct CertificateShortcut: View {
    @Environment(AppServices.self) private var services
    @Environment(ExperienceStore.self) private var experience
    @State private var showsSheet = false

    private var hasDelayToday: Bool {
        !DelayCertificates.delayedToday(plans: services.planStore.plans,
                                        statuses: services.statusCache.allStatuses,
                                        outcomes: experience.journal.outcomes,
                                        now: .now, calendar: services.refresh.calendar).isEmpty
    }

    var body: some View {
        if hasDelayToday {
            Button {
                showsSheet = true
            } label: {
                Label("Delay certificate and “I'm late” message", systemImage: "doc.text.fill")
                    .font(.system(.subheadline, design: .rounded, weight: .semibold))
                    .multilineTextAlignment(.leading)
            }
            .buttonStyle(.bordered)
            .tint(Theme.amber)
            .accessibilityIdentifier("certificateShortcut")
            .sheet(isPresented: $showsSheet) {
                CertificateSheet()
            }
        }
    }
}
