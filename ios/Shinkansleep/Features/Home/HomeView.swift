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
    @Environment(ExperienceStore.self) private var experience
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var editorTarget: EditorTarget?
    @State private var passBy = PassByState()
    @State private var showAsk = false
    /// "My journey" (sleep bank, badges, trains), full screen.
    @State private var collectionTab: CollectionTab?
    /// Speed lines behind a passing train (0 = none).
    @State private var speedLines: Double = 0
    /// Re-read every minute so Auto flips between day and night on time.
    @State private var sceneNow = Date.now

    private var sceneAppearance: SceneAppearance {
        services.settings.sceneMode.appearance(at: sceneNow)
    }

    /// True during the 10-minute sunrise before the next alarm: text sits on a dark sky.
    private var isSunrise: Bool {
        HomeBackdrop.showsSunrise(nextAlarm: nextAlarm?.record.fireDate, now: sceneNow)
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

                // Wave 3 (visitor): offline state, pass and the Tokyo → Kyoto quick trip; visitor mode only.
                VisitorHomeCard()

                // Wave 1 (decide): "Will you make it?" odds and choices; hidden when all clear.
                DecisionCardView()

                // Wave 2 (risk): night-before weather/quake suspension risk; hidden unless medium or high.
                RiskCardView()
                // Wave 2 (evening): "Last train tonight 23:41, leave by 23:20" from 21:00; hidden otherwise.
                EveningCardView()
                // Wave 2 (networkui): unofficial early-trouble signal for a watched line (never moves an alarm).
                UnofficialSignalCard()
                // Wave 3 (graph): a delay elsewhere likely to reach a watched line that is still normal (information only).
                PropagationBanner()
                // Wave 3 (listen): platform mode, the opt-in on-device announcement listener (information only).
                AnnouncementHomeCard()

                MorningCards()

                SleepBankCard { collectionTab = .sleep }
                // Wave 3 (report): "Your November commute report is ready" on the 1st of the month.
                CommuteReportTeaser()

                LiveCards(reportLine: reportLine) { line in
                    experience.reportRequest = line
                }

                // Wave 2 (seats): "Got a seat / Standing" one tap after the ride.
                SeatReportCard()

                plansSection
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 32)
            .animation(reduceMotion ? nil : .spring(duration: 0.5), value: sceneAppearance)
        }
        .scrollIndicators(.hidden)
        .background {
            // No painted moon: the Settings button is the moon. Weather shaders, parallax,
            // speed lines and the pre-alarm sunrise live in HomeBackdrop.
            HomeBackdrop(appearance: sceneAppearance, weather: weatherEffect,
                         nextAlarm: nextAlarm?.record.fireDate, now: sceneNow,
                         speedLines: speedLines, speedDirection: passBy.direction)
                .ignoresSafeArea()
        }
        .environment(\.sceneIsNight, sceneAppearance.isNight || isSunrise)
        .toolbarColorScheme(sceneAppearance.isNight || isSunrise ? .dark : nil, for: .navigationBar)
        .task(id: passBy.count) {
            // A short streak of speed lines while the train rushes past.
            guard passBy.count > 0, !reduceMotion else { return }
            speedLines = 0.8
            try? await Task.sleep(for: .seconds(0.7))
            speedLines = 0
        }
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
                experience.appBecameActive()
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
            // Wave 1 (polish): a labelled menu so Settings and delay certificates are easy to find.
            ToolbarItem(placement: .topBarTrailing) {
                HomeMenu(onSettings: {
                    settingsReveal.appearance = sceneAppearance
                    settingsReveal.isPresented = true
                }, onAddTrain: { editorTarget = .new })
            }
            // Wave 1 (nap): "Nap until Kyoto" entry point.
            ToolbarItem(placement: .topBarTrailing) { NapToolbarButton() }
            // Wave 3 (camera): read a departure board (your train, platform, delay).
            ToolbarItem(placement: .topBarTrailing) { BoardScanToolbarButton() }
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
                    collectionTab = .trains
                } label: {
                    Image(systemName: "tram.circle")
                }
                .accessibilityLabel("My trains and badges")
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
        .modifier(HomeExperiencePresentation(collectionTab: $collectionTab))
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
                    onSwipe: { direction in passBy.fire(direction) },
                    // Wave 1 (polish): visible Edit / Delete menu on the card.
                    onEdit: { editorTarget = .edit(plan) },
                    onDelete: { Task { await services.delete(planID: plan.id) } }
                )
                .onTapGesture { editorTarget = .edit(plan) }
                .accessibilityIdentifier("planCard")
                .contextMenu {
                    Button("Edit", systemImage: "pencil") { editorTarget = .edit(plan) }
                    ShareLineButton(plan: plan)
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

    /// The line to offer rider reports for: the next alarm's line from 30 min before the alarm
    /// until 2 h after it, or any watched line that is disrupted right now.
    private var reportLine: ShinkansenLine? {
        if let next = nextAlarm {
            let start = next.record.fireDate.addingTimeInterval(-30 * 60)
            if sceneNow >= start { return next.plan.line }
        }
        if let morning = experience.journal.latestMorning(now: sceneNow) { return morning.line }
        return experience.watchedLines().first { line in
            guard let kind = services.statusCache.status(for: line)?.kind else { return false }
            return kind == .delayed || kind == .suspended
        }
    }

    /// Lines the user cares about (from plans); falls back to a few popular lines.
    private var watchedLines: [ShinkansenLine] {
        let fromPlans = services.planStore.plans.map(\.line)
        let unique = ShinkansenLine.allCases.filter { fromPlans.contains($0) }
        return unique.isEmpty ? [.tohoku, .tokaido, .hokuriku] : unique
    }
}

// MARK: - Experience sheets

/// "My journey", rider reports, buddy invites and badge celebrations (kept out of
/// HomeView.body to keep its type-checking fast).
private struct HomeExperiencePresentation: ViewModifier {
    @Binding var collectionTab: CollectionTab?
    @Environment(ExperienceStore.self) private var experience

    func body(content: Content) -> some View {
        @Bindable var experience = experience
        content
            .fullScreenCover(item: $collectionTab) { tab in
                CollectionView(tab: tab)
            }
            .sheet(item: $experience.reportRequest) { line in
                CrowdReportSheet(line: line)
            }
            .sheet(item: $experience.incomingBuddy) { buddy in
                BuddyInviteSheet(buddy: buddy)
            }
            .overlay {
                if let badge = experience.celebration {
                    BadgeCelebration(badge: badge) { experience.dismissCelebration() }
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.3), value: experience.celebration)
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
            Text("Add your train (Shinkansen, JR or subway) and we'll wake you at the right time — a little later when it's running late.")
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
        .environment(ExperienceStore.shared)
}
