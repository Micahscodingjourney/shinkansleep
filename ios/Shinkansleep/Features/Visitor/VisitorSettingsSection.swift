//
//  VisitorSettingsSection.swift
//  Shinkansleep — Features/Visitor
//
//  Wave 3 (visitor): the visitor mode switch in Settings and in onboarding.
//

import SwiftUI

/// Settings: visitor mode, rail pass, English first, offline pack.
struct VisitorSettingsSection: View {
    @State private var visitor = VisitorStore.shared

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { visitor.settings.isOn }, set: { visitor.settings.isOn = $0 })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Visiting Japan")
                        .font(.system(.body, design: .rounded, weight: .semibold))
                    Text("English first, station names as on the signs, rail pass tips and an offline pack.")
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(Theme.secondaryInk)
                }
            }
            .tint(Theme.green)

            if visitor.settings.isOn {
                Picker("Rail pass", selection: Binding(get: { visitor.settings.pass }, set: { visitor.settings.pass = $0 })) {
                    ForEach(JRPassKind.allCases) { kind in
                        Text(LocalizedStringKey(kind.label)).tag(kind)
                    }
                }
                Toggle("English first", isOn: Binding(get: { visitor.settings.englishFirst },
                                                      set: { visitor.settings.englishFirst = $0 }))
                OfflinePackRow()
            }
        } header: {
            Text("Visitor mode")
        } footer: {
            if visitor.settings.isOn {
                Text("Pass labels follow the nationwide Japan Rail Pass rules as of \(JRPass.rulesAsOf): Nozomi and Mizuho need an extra ticket, subways and private lines aren't covered, the Tokyo Monorail is. Check at the ticket office if unsure.")
            }
        }
    }
}

/// Offline pack status and the download button.
struct OfflinePackRow: View {
    @Environment(AppServices.self) private var services
    @State private var visitor = VisitorStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Offline pack", systemImage: "arrow.down.circle.fill")
                    .font(.system(.body, design: .rounded, weight: .semibold))
                Spacer()
                if visitor.isDownloading {
                    ProgressView()
                } else if let pack = visitor.pack {
                    Text(pack.downloadedAt, format: .relative(presentation: .named))
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(Theme.secondaryInk)
                }
            }
            Text(summary)
                .font(.system(.footnote, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            if let error = visitor.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(Theme.amber)
            }
            Button(visitor.pack == nil ? LocalizedStringKey("Download offline pack") : LocalizedStringKey("Update offline pack"),
                   systemImage: "arrow.down.to.line") {
                Task {
                    await visitor.downloadPack(baseURL: services.settings.backendURL, plans: services.planStore.plans)
                }
            }
            .disabled(visitor.isDownloading || !visitor.isOnline)
        }
        .padding(.vertical, 4)
    }

    private var summary: LocalizedStringKey {
        if let pack = visitor.pack {
            "^[\(pack.lines.count) line](inflect: true), ^[\(pack.pack.stations.count) station](inflect: true), ^[\(pack.lastTrains.count) last train](inflect: true) saved. Works without data."
        } else {
            "Saves stations, line stops, delay certificate links and tonight's last trains for your trips, so the app still helps without data."
        }
    }
}

/// Onboarding: one switch under the intro.
struct VisitorOnboardingToggle: View {
    @State private var visitor = VisitorStore.shared

    var body: some View {
        Toggle(isOn: Binding(get: { visitor.settings.isOn }, set: { visitor.settings.isOn = $0 })) {
            Label("I'm visiting Japan", systemImage: "airplane.arrival")
                .font(.system(.headline, design: .rounded))
                .foregroundStyle(Theme.ink)
        }
        .tint(Theme.green)
        .padding(16)
        .background(Theme.card, in: .rect(cornerRadius: 18))
        .accessibilityHint("English first, rail pass tips and an offline pack. You can change it in Settings.")
    }
}
