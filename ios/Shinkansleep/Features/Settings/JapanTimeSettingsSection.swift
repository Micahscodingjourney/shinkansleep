//
//  JapanTimeSettingsSection.swift
//  Shinkansleep — Features/Settings
//
//  "Japan time" for trying Shinkansleep from outside Japan: times are entered and shown
//  in JST, so you can pick a real train leaving soon in Japan and watch live delays move
//  your alarm, which still rings at the matching moment where you are.
//

import SwiftUI

struct JapanTimeSettingsSection: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        @Bindable var settings = services.settings
        Section {
            Toggle("Use Japan time", isOn: $settings.japanTimeMode)
                .onChange(of: settings.japanTimeMode) {
                    Task { await services.clockModeChanged() }
                }
            if settings.japanTimeMode {
                TimelineView(.everyMinute) { context in
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("Now in Japan") {
                            Text(context.date, format: Self.clock(in: JapanTimeMode.tokyo))
                                .monospacedDigit()
                        }
                        LabeledContent("Now here") {
                            Text(context.date, format: Self.clock(in: JapanTimeMode.deviceTimeZone))
                                .monospacedDigit()
                        }
                    }
                }
            }
        } header: {
            Text("Testing outside Japan")
        } footer: {
            Text("Every train and alarm time is entered and shown in Japan time (JST). Your alarm still rings at the matching moment here: 8:30 AM in Japan is 6:30 PM the day before in New York. Pick a train leaving soon in Japan to watch live delays move your alarm. The Apple Watch keeps showing your local time. If a time looks off after switching, close and reopen the app.")
        }
    }

    private static func clock(in zone: TimeZone) -> Date.FormatStyle {
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened)
        style.timeZone = zone
        return style
    }
}
