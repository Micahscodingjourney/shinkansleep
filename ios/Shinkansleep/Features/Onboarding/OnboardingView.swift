//
//  OnboardingView.swift
//  Shinkansleep — Features/Onboarding
//
//  Three pages: the idea, permissions (alarms + notifications), set the first train.
//

import SwiftUI

struct OnboardingView: View {
    @Environment(AppServices.self) private var services
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var page = 0
    @State private var showEditor = false
    @State private var notificationsAllowed = false
    @State private var passBy = PassByState()

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                IdeaPage().tag(0)
                PermissionsPage(notificationsAllowed: $notificationsAllowed).tag(1)
                FirstTrainPage(hasPlan: !services.planStore.plans.isEmpty) {
                    showEditor = true
                }
                .tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))

            // Wave 3 (visitor): "I'm visiting Japan" switch on the first page.
            if page == 0 { VisitorOnboardingToggle().padding(.horizontal, 24).padding(.bottom, 12) }

            Button {
                next()
            } label: {
                Text(buttonTitle)
            }
            .buttonStyle(PrimaryButtonStyle(tint: page == 2 ? Theme.green : Theme.blue))
            .padding(.horizontal, 24)
            .padding(.bottom, 12)

            if page < 2 {
                Button("Skip") { finish() }
                    .font(.system(.body, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
                    .padding(.bottom, 8)
            }
        }
        .creamBackground()
        .trainPassBy(passBy)
        .sheet(isPresented: $showEditor) {
            NavigationStack {
                AlarmEditorView { _ in finish() }
            }
        }
    }

    private var buttonTitle: LocalizedStringKey {
        switch page {
        case 0: "How does it work?"
        case 1: "Next"
        default: services.planStore.plans.isEmpty ? "Set my first train" : "Let's go!"
        }
    }

    private func next() {
        if page < 2 {
            passBy.fire(.left)
            if reduceMotion { page += 1 } else { withAnimation(.snappy) { page += 1 } }
        } else if services.planStore.plans.isEmpty {
            showEditor = true
        } else {
            finish()
        }
    }

    private func finish() {
        services.settings.hasCompletedOnboarding = true
    }
}

// MARK: - Pages

private struct OnboardingPage<Art: View>: View {
    var title: LocalizedStringKey
    var message: LocalizedStringKey
    @ViewBuilder var art: Art

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                art
                    .frame(maxWidth: .infinity)
                    .frame(height: 200)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(.largeTitle, design: .rounded, weight: .heavy))
                    .foregroundStyle(Theme.ink)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .font(.system(.title3, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 28)
            .padding(.top, 48)
            .padding(.bottom, 60)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

private struct IdeaPage: View {
    var body: some View {
        OnboardingPage(
            title: "Your train is late?\nSleep in. 😴",
            message: "Shinkansleep sets your alarm for your Shinkansen, JR line or Tokyo subway. When the train is confirmed late, your alarm moves later — never past the time you need to still catch it."
        ) {
            HStack(spacing: 0) {
                GustView(direction: .right, intensity: 0.7)
                    .frame(width: 90)
                ShinkansenView(accent: ShinkansenLine.tohoku.color, cars: 2, isSleeping: true)
            }
            .frame(height: 90)
        }
    }
}

private struct PermissionsPage: View {
    @Environment(AppServices.self) private var services
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var notificationsAllowed: Bool

    var body: some View {
        OnboardingPage(
            title: "Two quick permissions",
            message: "Alarms ring even in Silent and Focus. Notifications tell you when we moved your alarm."
        ) {
            Image(systemName: "alarm.waves.left.and.right.fill")
                .font(.system(size: 96))
                .foregroundStyle(Theme.blue)
                .symbolEffect(.wiggle, options: .repeat(.periodic(delay: 2)), isActive: !reduceMotion)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 12) {
                PermissionRow(
                    title: "Alarms",
                    systemImage: "alarm.fill",
                    isGranted: services.alarms.authorization == .authorized
                ) {
                    Task { await services.alarms.requestAuthorization() }
                }
                PermissionRow(
                    title: "Notifications",
                    systemImage: "bell.badge.fill",
                    isGranted: notificationsAllowed
                ) {
                    Task { notificationsAllowed = await NotificationService.requestAuthorization() }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 40)
        }
        .task { notificationsAllowed = await NotificationService.isAuthorized() }
    }
}

private struct PermissionRow: View {
    var title: LocalizedStringKey
    var systemImage: String
    var isGranted: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: systemImage)
                    .font(.system(.headline, design: .rounded))
                    .foregroundStyle(Theme.ink)
                Spacer()
                if isGranted {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Theme.green)
                        .font(.title2)
                } else {
                    Text("Allow")
                        .font(.system(.subheadline, design: .rounded, weight: .bold))
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(Theme.blue, in: .capsule)
                        .foregroundStyle(.white)
                }
            }
            .padding(16)
            .background(Theme.card, in: .rect(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .disabled(isGranted)
        .accessibilityLabel(title)
        .accessibilityValue(isGranted ? "Allowed" : "Not allowed")
        .accessibilityHint(isGranted ? "" : "Asks for permission")
    }
}

private struct FirstTrainPage: View {
    var hasPlan: Bool
    var onAdd: () -> Void

    var body: some View {
        OnboardingPage(
            title: hasPlan ? "You're all set!" : "Set your first train",
            message: hasPlan
                ? "We'll keep an eye on your line. Swipe a train card for a little surprise."
                : "Pick your line, departure and normal wake-up. We'll handle the rest."
        ) {
            ShinkansenView(accent: ShinkansenLine.tokaido.color, cars: 3)
                .frame(height: 90)
        }
    }
}

#Preview {
    OnboardingView()
        .environment(AppServices.shared)
}
