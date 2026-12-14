//
//  HomeView.swift
//  Shinkansleep — Features/Home
//
//  The one main screen: next alarm (normal vs adjusted), live line status, and plans.
//  Swiping a plan card left/right sends a Shinkansen past in that direction.
//  Behind it all sits the Fuji + konbini scene (day or night) chosen in Settings.
//

import SwiftUI

struct HomeView: View {
    @Environment(AppServices.self) private var services
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var editorTarget: EditorTarget?
    @State private var showSettings = false
    @State private var passBy = PassByState()
    /// Re-read every minute so Auto flips between day and night on time.
    @State private var sceneNow = Date.now

    private var sceneAppearance: SceneAppearance {
        services.settings.sceneMode.appearance(at: sceneNow)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                NextAlarmCard(next: nextAlarm) {
                    editorTarget = .new
                }
                .onTapGesture { passBy.fire(passBy.direction.opposite) }
                .accessibilityAction(named: "Send a train past") { passBy.fire(.right) }
                // Leave room for Fuji and the konbini to show above the card.
                .padding(.top, sceneAppearance.showsScenery ? 150 : 0)

                LineStatusStrip(lines: watchedLines,
                                statuses: services.statusCache.statuses,
                                isRefreshing: services.refresh.isRefreshing,
                                fetchError: services.refresh.lastFetchError,
                                demo: services.settings.demoDelayEnabled)

                plansSection
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 32)
            .animation(reduceMotion ? nil : .spring(duration: 0.5), value: sceneAppearance)
        }
        .scrollIndicators(.hidden)
        .background {
            SceneBackground(appearance: sceneAppearance)
                .ignoresSafeArea()
        }
        .environment(\.sceneIsNight, sceneAppearance.isNight)
        .toolbarColorScheme(sceneAppearance.isNight ? .dark : nil, for: .navigationBar)
        .task {
            // Wake at each minute boundary; the loop ends when the view goes away.
            while !Task.isCancelled {
                let second = Calendar.current.component(.second, from: .now)
                try? await Task.sleep(for: .seconds(60 - second))
                sceneNow = .now
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { sceneNow = .now }
        }
        .refreshable {
            await services.refresh.refresh(trigger: .manual)
        }
        .trainPassBy(passBy)
        .navigationTitle("Shinkansleep")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape.fill")
                }
                .accessibilityLabel("Settings")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editorTarget = .new
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
                .accessibilityLabel("Add a train")
            }
        }
        .sheet(item: $editorTarget) { target in
            NavigationStack {
                AlarmEditorView(existing: target.plan) { _ in
                    Haptics.success()
                    passBy.fire(.right)
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack { SettingsView() }
        }
    }

    // MARK: Plans

    @ViewBuilder
    private var plansSection: some View {
        HStack {
            Text("Your trains")
                .font(.system(.title2, design: .rounded, weight: .bold))
                .foregroundStyle(sceneAppearance.isNight ? Color.white : Theme.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer()
        }
        .padding(.top, 4)

        if services.planStore.plans.isEmpty {
            EmptyPlansView { editorTarget = .new }
        } else {
            ForEach(services.planStore.plans) { plan in
                PlanCard(
                    plan: plan,
                    record: services.alarms.record(for: plan.id),
                    status: services.statusCache.status(for: plan.line),
                    onToggle: { isOn in
                        Task { await services.setEnabled(isOn, planID: plan.id) }
                    },
                    onSwipe: { direction in passBy.fire(direction) }
                )
                .onTapGesture { editorTarget = .edit(plan) }
                .contextMenu {
                    Button("Edit", systemImage: "pencil") { editorTarget = .edit(plan) }
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        Task { await services.delete(planID: plan.id) }
                    }
                }
                .accessibilityAction(named: "Edit") { editorTarget = .edit(plan) }
                .accessibilityAction(named: "Delete") {
                    Task { await services.delete(planID: plan.id) }
                }
                .accessibilityAction(named: "Send a train past") { passBy.fire(.right) }
            }
        }
    }

    // MARK: Derived data

    /// The soonest pending alarm among enabled plans.
    private var nextAlarm: NextAlarm? {
        let now = Date()
        return services.planStore.enabledPlans
            .compactMap { plan -> NextAlarm? in
                guard let record = services.alarms.record(for: plan.id), record.fireDate > now else { return nil }
                return NextAlarm(plan: plan, record: record,
                                 decision: services.refresh.decisions[plan.id],
                                 status: services.statusCache.status(for: plan.line))
            }
            .min { $0.record.fireDate < $1.record.fireDate }
    }

    /// Lines the user cares about (from plans); falls back to a few popular lines.
    private var watchedLines: [ShinkansenLine] {
        let fromPlans = services.planStore.plans.map(\.line)
        let unique = ShinkansenLine.allCases.filter { fromPlans.contains($0) }
        return unique.isEmpty ? [.tohoku, .tokaido, .hokuriku] : unique
    }
}

// MARK: - Editor routing

enum EditorTarget: Identifiable {
    case new
    case edit(TrainPlan)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let plan): plan.id.uuidString
        }
    }

    var plan: TrainPlan? {
        if case .edit(let plan) = self { return plan }
        return nil
    }
}

struct NextAlarm {
    var plan: TrainPlan
    var record: ScheduledAlarm
    var decision: WakeDecision?
    var status: LineStatus?
}

// MARK: - Empty state

private struct EmptyPlansView: View {
    var onAdd: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text("No trains yet")
                .font(.system(.title3, design: .rounded, weight: .bold))
                .foregroundStyle(Theme.ink)
            Text("Add your Shinkansen and we'll wake you at the right time — a little later when it's running late.")
                .font(.system(.body, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
                .multilineTextAlignment(.center)
            Button("Add my train", systemImage: "tram.fill", action: onAdd)
                .buttonStyle(PrimaryButtonStyle())
        }
        .card()
    }
}

#Preview {
    NavigationStack { HomeView() }
        .environment(AppServices.shared)
}
