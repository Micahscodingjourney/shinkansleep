//
//  CollectionView.swift
//  Shinkansleep — Features/Collection
//
//  "My journey": the Sleep Bank and Year in Sleep, badges and streaks, and the train
//  collection (liveries). Opened full screen from Home; the tabs swap through a tunnel
//  (`TunnelSwap`, a cross-fade under Reduce Motion).
//

import SwiftUI

enum CollectionTab: String, CaseIterable, Identifiable, Hashable {
    case sleep, badges, trains
    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .sleep: "Sleep"
        case .badges: "Badges"
        case .trains: "Trains"
        }
    }

    var symbol: String {
        switch self {
        case .sleep: "moon.zzz.fill"
        case .badges: "rosette"
        case .trains: "tram.fill"
        }
    }
}

struct CollectionView: View {
    @State var tab: CollectionTab
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Section", selection: $tab) {
                    ForEach(CollectionTab.allCases) { item in
                        Label(item.title, systemImage: item.symbol).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)

                TunnelSwap(value: tab) { current in
                    page(for: current)
                }
            }
            .creamBackground()
            .navigationTitle("My journey")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func page(for tab: CollectionTab) -> some View {
        switch tab {
        case .sleep: YearInSleepView()
        case .badges: BadgesView()
        case .trains: TrainsView()
        }
    }
}

#Preview {
    CollectionView(tab: .sleep)
        .environment(AppServices.shared)
        .environment(ExperienceStore.shared)
}
