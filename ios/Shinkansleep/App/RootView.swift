//
//  RootView.swift
//  Shinkansleep — App
//
//  Onboarding the first time, then the one main screen (Home). Settings opens over Home
//  as a circular reveal growing out of the sun/moon button.
//

import SwiftUI

struct RootView: View {
    @Environment(AppServices.self) private var services
    @Environment(\.scenePhase) private var scenePhase

    @State private var settingsReveal = SettingsReveal()

    var body: some View {
        Group {
            if services.settings.hasCompletedOnboarding {
                NavigationStack {
                    HomeView(settingsReveal: $settingsReveal)
                }
                .circularReveal(isPresented: settingsReveal.isPresented,
                                origin: settingsReveal.origin,
                                tint: Celestial.color(for: settingsReveal.appearance),
                                onDismiss: closeSettings) {
                    NavigationStack {
                        SettingsView(onClose: closeSettings)
                    }
                }
            } else {
                OnboardingView()
            }
        }
        .tint(Theme.blue)
        .fontDesign(.rounded)
        .task { services.start() }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            services.alarms.refreshAuthorization()
            Task { await services.refresh.refresh(trigger: .foreground) }
            Task { await services.weather.refresh() }
        }
    }

    private func closeSettings() {
        settingsReveal.isPresented = false
    }
}

#Preview {
    RootView()
        .environment(AppServices.shared)
        .environment(IntelligenceCoordinator.shared)
}
