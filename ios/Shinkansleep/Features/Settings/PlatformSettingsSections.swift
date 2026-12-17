//
//  PlatformSettingsSections.swift
//  Shinkansleep — Features/Settings
//
//  Settings for the platform features: Live Activity, calendar awareness, location hints and
//  the Sleep Focus filter. Everything is off until the user turns it on.
//

import SwiftUI

struct PlatformSettingsSections: View {
    @Environment(AppServices.self) private var services
    @State private var locating = false
    @State private var bedtime = Date()

    var body: some View {
        @Bindable var settings = services.settings
        let platform = services.platform

        Section {
            Toggle(isOn: $settings.liveActivityEnabled) {
                settingLabel("Journey on the Lock Screen",
                             "From bedtime to the platform: alarm, delay and when to leave, in a Live Activity and the Dynamic Island.")
            }
            .onChange(of: settings.liveActivityEnabled) { _, _ in
                Task { await platform.platformSettingsChanged() }
            }
            if settings.liveActivityEnabled {
                DatePicker("Usual bedtime", selection: $bedtime, displayedComponents: .hourAndMinute)
                    .onAppear { bedtime = Self.bedtimeDate(settings.bedtime) }
                    .onChange(of: bedtime) { _, date in
                        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                        let new = DateComponents(hour: parts.hour, minute: parts.minute)
                        guard new.hour != settings.bedtime.hour || new.minute != settings.bedtime.minute else { return }
                        settings.bedtime = new
                        Task { await platform.platformSettingsChanged() }
                    }
            }
            Stepper(value: $settings.walkMinutes, in: 1...90) {
                LabeledContent("Door to platform") { Text("\(settings.walkMinutes) min") }
            }
            .onChange(of: settings.walkMinutes) { _, _ in
                Task { await platform.platformSettingsChanged() }
            }
            Stepper(value: $settings.rideMinutes, in: 10...360, step: 5) {
                LabeledContent("Ride") { Text("\(settings.rideMinutes) min") }
            }
            .onChange(of: settings.rideMinutes) { _, _ in
                Task { await platform.platformSettingsChanged() }
            }
        } header: {
            Text("Morning journey")
        } footer: {
            Text("The Live Activity starts the night before, once the alarm is within 10 hours or after your bedtime. iOS ends Live Activities after 8 hours; opening the app starts a fresh one. Add the Line board and alarm widgets from your Home and Lock Screen, and the Next train control from Control Center or the Action button.")
        }

        Section {
            Toggle(isOn: $settings.calendarAwarenessEnabled) {
                settingLabel("Check my first meeting",
                             "Extra sleep never makes you late for the first event of the day.")
            }
            .onChange(of: settings.calendarAwarenessEnabled) { _, enabled in
                Task {
                    if enabled, platform.calendarService.access != .granted {
                        let granted = await platform.calendarService.requestAccess()
                        if !granted { services.settings.calendarAwarenessEnabled = false }
                    }
                    await services.refresh.settingsChanged()
                }
            }
            if settings.calendarAwarenessEnabled {
                Stepper(value: $settings.travelFromArrivalMinutes, in: 0...120, step: 5) {
                    LabeledContent("Station to meeting") { Text("\(settings.travelFromArrivalMinutes) min") }
                }
            }
            if platform.calendarService.access == .denied {
                Label("Calendar access is off. Turn it on in the Settings app.", systemImage: "calendar.badge.exclamationmark")
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(Theme.amber)
            }
        } header: {
            Text("Calendar")
        } footer: {
            Text("Reads only tomorrow's first event, on this iPhone. It can only make your alarm earlier (less extra sleep), never later.")
        }

        Section {
            Toggle(isOn: $settings.locationTriggersEnabled) {
                settingLabel("Leave-home reminders",
                             "“Time to leave” timed to your walk, and a hint when you reach the station.")
            }
            .onChange(of: settings.locationTriggersEnabled) { _, enabled in
                if enabled { platform.location.requestAccess() }
                Task { await platform.platformSettingsChanged() }
            }
            if settings.locationTriggersEnabled {
                Button {
                    useCurrentLocation()
                } label: {
                    HStack {
                        Text(settings.homeCoordinate == nil ? "Set home to my current location" : "Update home to my current location")
                        Spacer()
                        if locating { ProgressView() }
                    }
                }
                .disabled(locating)
                LabeledContent("Home") { Text(settings.homeCoordinate == nil ? "Not set" : "Set") }
                LabeledContent("Location access") { Text(accessText(platform.location.access)) }
                if platform.location.access == .whenInUse {
                    Button("Allow in the background (Always)") { platform.location.requestAccess() }
                }
                if let error = platform.location.lastError {
                    Text(error)
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(Theme.amber)
                }
            }
        } header: {
            Text("Location")
        } footer: {
            Text("Your home stays on this iPhone. Geofences need “Always” access to work while the app is closed.")
        }

        Section {
            LabeledContent("Sleep Focus filter") { Text(platform.sleepFocus.isActive ? "On now" : "Off") }
        } header: {
            Text("Sleep Focus")
        } footer: {
            Text("In the Settings app, open Focus → Sleep → Add Filter → Shinkansleep to keep the app calm and quiet non-essential notifications while you sleep. Apps can't change when Sleep Focus ends; your alarm always rings.")
        }
    }

    private static func bedtimeDate(_ bedtime: DateComponents) -> Date {
        Calendar.current.date(bySettingHour: bedtime.hour ?? 23, minute: bedtime.minute ?? 0,
                              second: 0, of: Date()) ?? Date()
    }

    private func settingLabel(_ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(.body, design: .rounded, weight: .semibold))
            Text(detail)
                .font(.system(.footnote, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
        }
    }

    private func accessText(_ access: LocationService.Access) -> LocalizedStringKey {
        switch access {
        case .notDetermined: "Not asked yet"
        case .whenInUse: "While using the app"
        case .always: "Always"
        case .denied: "Off — enable in Settings"
        }
    }

    private func useCurrentLocation() {
        locating = true
        Task {
            if let fix = await services.platform.location.currentLocation() {
                services.settings.homeCoordinate = fix
                await services.platform.platformSettingsChanged()
            }
            locating = false
        }
    }
}
