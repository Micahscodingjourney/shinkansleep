//
//  ShinkansleepWidgetsBundle.swift
//  ShinkansleepWidgets
//
//  The widget extension: Home Screen line board, Lock Screen accessories, the StandBy
//  bedside widget, the journey Live Activity and the Control Center "Next train" control.
//  Everything reads the App Group snapshot the app writes after each refresh; nothing here
//  can move an alarm.
//

import SwiftUI
import WidgetKit

@main
struct ShinkansleepWidgetsBundle: WidgetBundle {
    init() {
        // Follow the app's "Japan time" testing mode.
        JapanTimeMode.apply()
    }

    var body: some Widget {
        LineBoardWidget()
        NextAlarmAccessoryWidget()
        BedsideWidget()
        JourneyLiveActivity()
        AlarmSnoozeActivity()
        NapLiveActivity() // Wave 1 (nap)
        NextTrainControl()
    }
}
