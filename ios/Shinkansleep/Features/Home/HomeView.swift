//
//  HomeView.swift
//  Shinkansleep — Features/Home
//
//  The one main screen: next alarm (normal vs adjusted), live line status, and plans.
//  Swiping a plan card left/right sends a Shinkansen past in that direction.
//  Behind it all sits the Fuji + konbini scene (day or night) chosen in Settings, with
//  Tokyo's live weather on top: snow, rain, or sweltering heat with a tumbleweed.
//  The Settings button is the sky's sun (day) or moon (night); RootView grows it into the
//  Settings screen with a circular reveal.
//

import SwiftUI

/// What Home tells RootView about the Settings reveal.
struct SettingsReveal: Equatable {
    var isPresented = false
    /// The sun/moon button's frame in the global coordinate space.
    var origin: CGRect = .zero
    /// The scene behind Home when Settings was opened (picks the reveal's starting colour).
    var appearance: SceneAppearance = .day
}

struct HomeView: View {
    @Binding var settingsReveal: SettingsReveal

    @Environment(AppServices.self) private var services
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var editorTarget: EditorTarget?
    @State private var passBy = PassByState()
    @State private var showAsk = false
    /// Re-read every minute so Auto flips between day and night on time.
    @State private var sceneNow = Date.now

    private var sceneAppearance: SceneAppearance {
        services.settings.sceneMode.appearance(at: sceneNow)
    }

    /// Snow, rain or heat from Tokyo's live weather (or the effect picked in Settings).
    private var weatherEffect: WeatherEffect {
        services.settings.weatherMode.effect(live: services.weather.liveEffect(at: sceneNow))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                NextAlarmCard(next: nextAlarm) {
                    editorTarget = .new
                }
                .onTapGesture { passBy.fire(passBy.direction.opposite) }
                .accessibilityAction(named: "Send a train past") { passBy.fire(.right) }
                .accessibilityIdentifier("nextAlarmCard")
                // Leave room for Fuji and the konbini to show above the card.
                .padding(.top, sceneAppearance.showsScenery ? 150 : 0)

                LineStatusStrip(lines: watchedLines,
                                statuses: services.statusCache.statuses,
                                isRefreshing: services.refresh.isRefreshing,
                                fetchError: services.refresh.lastFetchError,
                                demo: services.settings.demoDelayEnabled)

                MorningCards()

                plansSection
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 32)
            .animation(reduceMotion ? nil : .spring(duration: 0.5), value: sceneAppearance)
        }
        .scrollIndicators(.hidden)
        .background {
            // No painted moon: the Settings button is the moon.
            SceneBackground(appearance: sceneAppearance, showsMoon: false, weather: weatherEffect)
                .ignoresSafeArea()
        }
        .environment(\.sceneIsNight, sceneAppearance.isNight)
        .toolbarColorScheme(sceneAppearance.isNight ? .dark : nil, for: .navigationBar)
        .task {
            // App Store screenshots (`-openEditor`): show the editor for the first train.
            guard ScreenshotMode.isActive, ScreenshotMode.flag("openEditor"),
                  let first = services.planStore.plans.first else { return }
            try? await Task.sleep(for: .seconds(1))
            editorTarget = .edit(first)
        }
        .task {
            // Wake at each minute boundary; the loop ends when the view goes away.
            while !Task.isCancelled {
                let second = Calendar.current.component(.second, from: .now)
                try? await Task.sleep(for: .seconds(60 - second))
                sceneNow = .now
                // Throttled inside: really fetches at most every 20 min.
                await services.weather.refresh()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                sceneNow = .now
                IntelligenceCoordinator.shared.appBecameActive()
            }
        }
        .refreshable {
            await services.refresh.refresh(trigger: .manual)
        }
        .trainPassBy(passBy)
        .navigationTitle("Shinkansleep")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                CelestialButton(appearance: sceneAppearance, size: 44) {
                    settingsReveal.appearance = sceneAppearance
                    settingsReveal.isPresented = true
                }
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .global)
                } action: { frame in
                    settingsReveal.origin = frame
                }
                // The sun/moon swells into the reveal, then comes back when Settings closes.
                .scaleEffect(settingsReveal.isPresented && !reduceMotion ? 1.6 : 1)
                .opacity(settingsReveal.isPresented ? 0 : 1)
                .animation(reduceMotion ? .easeInOut(duration: 0.25) : .spring(duration: 0.45, bounce: 0.2),
                           value: settingsReveal.isPresented)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editorTarget = .new
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
                .accessibilityLabel("Add a train")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAsk = true
                } label: {
                    Image(systemName: "bubble.left.and.text.bubble.right")
                }
                .accessibilityLabel("Ask Shinkansleep")
            }
        }
        .sheet(isPresented: $showAsk) { AskSheet() }
        .sheet(item: $editorTarget) { target in
            NavigationStack {
                AlarmEditorView(existing: target.plan) { _ in
                    Haptics.success()
                    passBy.fire(.right)
                }
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: settingsReveal.isPresented) { _, isOpen in
            isOpen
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
                .accessibilityIdentifier("planCard")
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
    @Previewable @State var reveal = SettingsReveal()
    NavigationStack { HomeView(settingsReveal: $reveal) }
        .environment(AppServices.shared)
        .environment(IntelligenceCoordinator.shared)
}
