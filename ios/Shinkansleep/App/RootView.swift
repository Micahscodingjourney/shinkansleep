//
//  RootView.swift
//  Shinkansleep — App
//
//  Onboarding the first time, then the one main screen (Home).
//

import SwiftUI

struct RootView: View {
    @Environment(AppServices.self) private var services
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if services.settings.hasCompletedOnboarding {
                NavigationStack {
                    HomeView()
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
        }
    }
}

#Preview {
    RootView()
        .environment(AppServices.shared)
}
