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
        // Sleep Focus filter "Calm interface": no haptics, no decorative motion.
        .shinkansenHaptics(!services.platform.sleepFocus.calmInterface)
        .transaction { [calm = services.platform.sleepFocus.calmInterface] transaction in
            if calm { transaction.animation = nil }
        }
        .task { services.start() }
        .onOpenURL { url in
            guard url.scheme == PlatformLink.scheme else { return }
            services.platform.pendingRoute = url.host()
        }
        .onChange(of: services.platform.pendingRoute) { _, route in
            guard let route else { return }
            services.platform.pendingRoute = nil
            switch route {
            case "status":
                // Home is the status screen.
                closeSettings()
            case "settings":
                settingsReveal.isPresented = true
            default:
                break
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            services.alarms.refreshAuthorization()
            services.platform.calendarService.refreshAccess()
            services.platform.location.refreshAccess()
            Task {
                await services.platform.consumePendingRequests()
                await services.refresh.refresh(trigger: .foreground)
            }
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
