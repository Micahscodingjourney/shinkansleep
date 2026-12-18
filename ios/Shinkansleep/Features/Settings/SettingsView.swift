//
//  SettingsView.swift
//  Shinkansleep — Features/Settings
//
//  Backend URL, permissions, test notification, the Home background and weather, and the "demo delay"
//  switch that feeds a fake 25 min delay so the feature can be shown without a real delay.
//  The demo switch and the server address live in a "Developer" section at the bottom, shown in
//  Debug builds only (a Release build shows the switch only while it is on, so it can be turned off).
//

import SwiftUI

struct SettingsView: View {
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    /// How to close when shown as an overlay (Home's circular reveal) rather than a sheet.
    /// When nil, Settings dismisses itself through the environment.
    var onClose: (() -> Void)? = nil

    @State private var health: HealthState = .idle
    @State private var notificationsAllowed: Bool?

    enum HealthState: Equatable {
        case idle, checking, ok, failed
    }

    var body: some View {
        @Bindable var settings = services.settings

        Form {
            Section {
                Picker("Background", selection: $settings.sceneMode) {
                    ForEach(SceneMode.allCases, id: \.self) { mode in
                        Text(LocalizedStringKey(mode.label)).tag(mode)
                    }
                }
                Picker("Weather", selection: $settings.weatherMode) {
                    ForEach(WeatherMode.allCases, id: \.self) { mode in
                        Text(LocalizedStringKey(mode.label)).tag(mode)
                    }
                }
                if settings.weatherMode == .live {
                    LabeledContent("Now in Tokyo") {
                        if let reading = services.weather.reading, reading.isFresh(at: .now) {
                            Label("\(reading.temperature, format: .number.precision(.fractionLength(0)))°C · \(AppLanguage.localized(reading.effect.label))",
                                  systemImage: reading.effect.symbol)
                        } else if services.weather.isFetching {
                            ProgressView()
                        } else {
                            Text("Not available")
                        }
                    }
                }
            } header: {
                Text("Appearance")
            } footer: {
                Text("Auto shows Mount Fuji by day from 6:00 to 17:59 and the night scene otherwise. Live Tokyo brings snow when it snows in Tokyo, rain when it rains, and wilting plants and a tumbleweed from 30 °C. Weather by Open-Meteo.com.")
            }

            ExperienceSettingsSection()

            PlatformSettingsSections()
            WatchSettingsSection()
            // Wave 1 (decide): lateness weight for the decision card (default 0.7).
            LatenessWeightSection()
            // Wave 2 (seats): sleep vs fast-exit car choice.
            SeatSettingsSection()
            JapanTimeSettingsSection()
            // Wave 3 (visitor): visitor mode, rail pass, English first, offline pack.
            VisitorSettingsSection()

            Section {
                Button {
                    checkHealth()
                } label: {
                    HStack {
                        Text("Check connection")
                        Spacer()
                        healthBadge
                    }
                }
                if let refreshed = services.refresh.lastRefreshAt {
                    LabeledContent("Last update") {
                        Text(refreshed, format: .relative(presentation: .named))
                    }
                }
            } header: {
                Text("Delay server")
            } footer: {
                Text("Live delays come from each operator's public status information (JR companies, Tokyo Metro, Toei and the private lines). When a line has no fresh status, your alarm rings at the normal time.")
            }

            Section {
                LabeledContent("Alarms") { Text(alarmStatusText) }
                if services.alarms.authorization != .authorized {
                    Button("Allow alarms") {
                        Task { await services.alarms.requestAuthorization() }
                    }
                }
                LabeledContent("Notifications") { Text(notificationStatusText) }
                if notificationsAllowed != true {
                    Button("Allow notifications") {
                        Task { notificationsAllowed = await NotificationService.requestAuthorization() }
                    }
                }
                Button("Send a test notification") {
                    Task {
                        await NotificationService.post(
                            title: String(localized: "+20 min sleep 😴"),
                            body: String(localized: "Your Hayabusa is 25 min late — sleep 20 more min. (This is a test.)"),
                            identifier: "test"
                        )
                    }
                }
                LabeledContent("Silent push") {
                    Text(services.push.apnsTokenHex == nil ? "Not registered" : "Registered")
                }
            } header: {
                Text("Permissions")
            } footer: {
                if let error = services.alarms.lastError ?? services.push.lastRegistrationError {
                    Text(error)
                }
            }

            IntelligenceSettingsSection()

            Section {
                Text("Shinkansleep only ever moves your alarm *later* on a confirmed delay. No data, old data or a suspended line means your normal time.")
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
                Button("Show the intro again") {
                    settings.hasCompletedOnboarding = false
                    close()
                }
            } header: {
                Text("About")
            }

            developerSection
        }
        .scrollContentBackground(.hidden)
        .creamBackground()
        .fontDesign(.rounded)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { close() }
            }
        }
        .task {
            notificationsAllowed = await NotificationService.isAuthorized()
        }
    }

    @ViewBuilder
    private var healthBadge: some View {
        switch health {
        case .idle: EmptyView()
        case .checking: ProgressView()
        case .ok:
            Label("Connected", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Theme.green)
        case .failed:
            Label("Unreachable", systemImage: "xmark.circle.fill")
                .foregroundStyle(Theme.red)
        }
    }

    // MARK: Developer

    /// Demo delay and the server address. Debug builds only; a Release build shows the demo
    /// switch only while it is on, so a stale demo can always be turned off.
    @ViewBuilder
    private var developerSection: some View {
        @Bindable var settings = services.settings
        if Self.isDebugBuild || settings.demoDelayEnabled {
            Section {
                Toggle(isOn: $settings.demoDelayEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Demo delay")
                            .font(.system(.body, design: .rounded, weight: .semibold))
                        Text("Pretend every train is \(AppSettings.demoDelayMinutes) min late.")
                            .font(.system(.footnote, design: .rounded))
                            .foregroundStyle(Theme.secondaryInk)
                    }
                }
                .tint(Theme.amber)
                .onChange(of: settings.demoDelayEnabled) { _, _ in
                    Task { await services.refresh.settingsChanged() }
                }
                #if DEBUG
                TextField("http://localhost:8787", text: $settings.backendURLString)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Backend URL")
                    .onSubmit {
                        Task { await services.refresh.settingsChanged() }
                    }
                if !settings.isBackendURLValid {
                    Label("Not a valid http(s) URL — using \(AppSettings.defaultBackendURL.absoluteString).",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(Theme.amber)
                }
                #endif
            } header: {
                Text("Developer")
            } footer: {
                #if DEBUG
                Text("On a real iPhone, use your Mac's local IP (e.g. http://192.168.1.20:8787) instead of localhost.")
                #else
                Text("Demo delay is on: every train pretends to be late. Turn it off to go back to live delays.")
                #endif
            }
        }
    }

    private static var isDebugBuild: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    // MARK: Status text

    private var alarmStatusText: LocalizedStringKey {
        switch services.alarms.authorization {
        case .authorized: "Allowed"
        case .denied: "Denied — enable in Settings"
        case .notDetermined: "Not asked yet"
        }
    }

    private var notificationStatusText: LocalizedStringKey {
        switch notificationsAllowed {
        case .some(true): "Allowed"
        case .some(false): "Off"
        case .none: "…"
        }
    }

    private func close() {
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }

    private func checkHealth() {
        health = .checking
        let client = DelayAPIClient(baseURL: services.settings.backendURL)
        Task {
            health = await client.healthCheck() ? .ok : .failed
        }
    }
}

#Preview {
    NavigationStack { SettingsView() }
        .environment(AppServices.shared)
        .environment(IntelligenceCoordinator.shared)
}
