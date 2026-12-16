//
//  TrainsView.swift
//  Shinkansleep — Features/Collection
//
//  The train collection: every livery, locked ones greyed out with how to unlock them.
//  The pick is saved in AppSettings and used everywhere (Home, reveals, widgets, the Live
//  Activity).
//

import SwiftUI

extension TrainLivery {
    /// The drawing style for this Core livery.
    var style: TrainLiveryStyle { TrainLiveryStyle.style(for: rawValue) }
}

struct TrainsView: View {
    @Environment(AppServices.self) private var services
    @Environment(ExperienceStore.self) private var experience

    var body: some View {
        let badges = experience.report.badges
        let selected = experience.resolvedLivery(selectedID: services.settings.liveryID)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Collect paint schemes by earning badges. Your pick runs everywhere: on Home, in widgets and on the Lock Screen.")
                    .font(.system(.subheadline, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
                ForEach(TrainLivery.allCases) { livery in
                    LiveryRow(livery: livery, isUnlocked: livery.isUnlocked(by: badges),
                              isSelected: livery == selected) {
                        choose(livery)
                    }
                }
            }
            .padding(20)
        }
    }

    private func choose(_ livery: TrainLivery) {
        services.settings.liveryID = livery.rawValue
        Haptics.success()
        Task { await services.platform.platformSettingsChanged() }
    }
}

private struct LiveryRow: View {
    var livery: TrainLivery
    var isUnlocked: Bool
    var isSelected: Bool
    var onChoose: () -> Void

    var body: some View {
        Button(action: onChoose) {
            VStack(alignment: .leading, spacing: 10) {
                ShinkansenView(accent: Color(hex: livery.accentHex), cars: 2, livery: livery.style)
                    .frame(height: 40)
                    .saturation(isUnlocked ? 1 : 0)
                    .opacity(isUnlocked ? 1 : 0.45)
                HStack {
                    Text(LocalizedStringKey(livery.displayName))
                        .font(.system(.headline, design: .rounded))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    statusIcon
                }
                if !isUnlocked {
                    Text(LocalizedStringKey(livery.unlockHint))
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(Theme.secondaryInk)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: .rect(cornerRadius: Theme.cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.cornerRadius)
                    .strokeBorder(isSelected ? Theme.green : .clear, lineWidth: 2.5)
            }
        }
        .buttonStyle(.plain)
        .disabled(!isUnlocked)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(isUnlocked ? Text("Use this train") : Text(LocalizedStringKey(livery.unlockHint)))
    }

    @ViewBuilder
    private var statusIcon: some View {
        if isSelected {
            Label("In service", systemImage: "checkmark.circle.fill")
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(Theme.green)
        } else if !isUnlocked {
            Image(systemName: "lock.fill")
                .foregroundStyle(Theme.secondaryInk)
                .accessibilityLabel("Locked")
        }
    }
}
