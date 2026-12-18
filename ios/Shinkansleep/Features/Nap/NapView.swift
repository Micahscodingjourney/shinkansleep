import SwiftUI

/// "Nap until Kyoto": pick the line, where you are and where you get off, and how many
/// minutes of warning you want. The nap alarm follows the train (motion, GPS when already
/// allowed, live delays) and rings that many minutes before your stop.
///
/// The nap alarm is its own one-off AlarmKit alarm. It never touches the morning alarm.
struct NapView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var naps = NapAlarmService.shared

    var body: some View {
        NavigationStack {
            Group {
                if naps.isActive {
                    NapLiveView(naps: naps)
                } else {
                    NapSetupView(naps: naps)
                }
            }
            .creamBackground()
            .navigationTitle("Train nap")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }
}

/// The Home toolbar button that opens the nap sheet. Shows a moon while a nap is running.
struct NapToolbarButton: View {
    @State private var naps = NapAlarmService.shared
    @State private var showNap = false

    var body: some View {
        Button {
            showNap = true
        } label: {
            Image(systemName: naps.isActive ? "moon.zzz.fill" : "moon.zzz")
                .symbolEffect(.pulse, isActive: naps.isActive)
        }
        .accessibilityLabel(naps.isActive ? "Train nap, running" : "Train nap")
        .sheet(isPresented: $showNap) { NapView() }
    }
}

// MARK: - Setup

private struct NapSetupView: View {
    let naps: NapAlarmService

    @AppStorage("nap.lastLine") private var lineRaw = ShinkansenLine.tokaido.rawValue
    @AppStorage("nap.lastFrom") private var fromID = ""
    @AppStorage("nap.lastTo") private var toID = ""
    @AppStorage("nap.lastMargin") private var margin = NapPlanner.defaultMarginMinutes
    @AppStorage("nap.lastAllStations") private var allStations = false
    @State private var justLeft = false
    @State private var isStarting = false

    private var line: ShinkansenLine { ShinkansenLine(rawValue: lineRaw) ?? .tokaido }
    private var stations: [String] { LineStops.stationIDs(on: line) }
    private var timetable: LineTimetable? { LineStops.timetable(for: line) }
    private var route: NapRoute? {
        LineStops.route(line: line, from: fromID, to: toID, service: allStations ? .allStations : .fastest)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                hero
                lineCard
                stationsCard
                marginCard
                if let error = naps.lastError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(.footnote, design: .rounded, weight: .semibold))
                        .foregroundStyle(Theme.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button {
                    start()
                } label: {
                    Label(route.map { String(localized: "Nap until \($0.destinationName)") } ?? String(localized: "Pick your stop"),
                          systemImage: "moon.zzz.fill")
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(route == nil || isStarting)
                Text("Keeps your iPhone's motion sensor listening while you sleep, so plug in if the ride is long. Your motion data stays on this iPhone.")
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
                    .multilineTextAlignment(.center)
            }
            .padding(20)
        }
        .onAppear(perform: normalize)
        .onChange(of: lineRaw) { _, _ in normalize() }
    }

    private var hero: some View {
        ZStack(alignment: .topTrailing) {
            ShinkansenView(accent: line.color, cars: 3, isSleeping: true)
                .frame(height: 70)
            SleepyZsView(fontSize: 20)
                .offset(x: -24, y: 8)
        }
        .padding(.top, 8)
        .accessibilityHidden(true)
    }

    private var lineCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Which train?")
                .font(.system(.headline, design: .rounded))
                .foregroundStyle(Theme.ink)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(LineStops.supportedLines, id: \.self) { candidate in
                        Button {
                            lineRaw = candidate.rawValue
                        } label: {
                            LineChip(line: candidate, isSelected: candidate == line)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if let timetable, timetable.hasServiceChoice {
                Picker("Service", selection: $allStations) {
                    Text(timetable.fastServiceName).tag(false)
                    Text("Stops at every station").tag(true)
                }
                .pickerStyle(.segmented)
            }
        }
        .card()
    }

    private var stationsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            stationPicker("From", selection: $fromID, systemImage: "figure.seated.side")
            stationPicker("Wake me for", selection: $toID, systemImage: "flag.checkered")
            Toggle(isOn: $justLeft) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("The train already left")
                        .font(.system(.subheadline, design: .rounded, weight: .semibold))
                    Text("Turn on if the train pulled out of \(NapRoute.name(of: fromID)) a moment ago.")
                        .font(.system(.caption, design: .rounded))
                        .foregroundStyle(Theme.secondaryInk)
                }
            }
            .tint(line.color)
            if let route {
                Divider()
                HStack {
                    Label("\(Int(route.totalMinutes.rounded())) min", systemImage: "clock")
                    Spacer()
                    Label(route.stopCount == 1 ? String(localized: "Non-stop")
                                               : String(localized: "\(route.stopCount - 1) stops on the way"),
                          systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                }
                .font(.system(.footnote, design: .rounded, weight: .semibold))
                .foregroundStyle(Theme.secondaryInk)
            }
        }
        .card()
    }

    private func stationPicker(_ title: LocalizedStringKey, selection: Binding<String>,
                               systemImage: String) -> some View {
        HStack {
            Label(title, systemImage: systemImage)
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Spacer()
            Picker(title, selection: selection) {
                ForEach(stations, id: \.self) { id in
                    Text(NapRoute.name(of: id)).tag(id)
                }
            }
            .labelsHidden()
            .tint(line.color)
        }
    }

    private var marginCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Stepper(value: $margin, in: NapPlanner.marginRange) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Wake me \(margin) min before")
                        .font(.system(.subheadline, design: .rounded, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Text("Time to wake up, stretch and grab your bag.")
                        .font(.system(.caption, design: .rounded))
                        .foregroundStyle(Theme.secondaryInk)
                }
            }
        }
        .card()
    }

    /// Keeps the stored stations valid for the chosen line (Tokyo → Kyoto by default).
    private func normalize() {
        let ids = stations
        guard !ids.isEmpty else { return }
        if !ids.contains(fromID) { fromID = ids.first ?? "" }
        if !ids.contains(toID) || toID == fromID {
            toID = ids.contains("kyoto") && fromID != "kyoto" ? "kyoto" : (ids.last ?? "")
        }
        margin = NapPlanner.clampMargin(margin)
        if timetable?.hasServiceChoice != true { allStations = false }
    }

    private func start() {
        guard let route else { return }
        isStarting = true
        Haptics.tap()
        Task {
            await naps.start(route: route, marginMinutes: margin, startedMoving: justLeft)
            isStarting = false
        }
    }
}

// MARK: - Live

private struct NapLiveView: View {
    let naps: NapAlarmService
    @State private var confirmEnd = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            if let trip = naps.trip {
                VStack(spacing: 20) {
                    sleepingTrain(trip)
                    alarmCard(trip)
                    rideCard(trip)
                    marginCard(trip)
                    // Wave 3 (listen): opt-in announcement listener; it can only make the nap alarm earlier.
                    AnnouncementNapSection(trip: trip)
                    Button(role: .destructive) {
                        confirmEnd = true
                    } label: {
                        Label("End nap", systemImage: "sun.max.fill")
                    }
                    .buttonStyle(PrimaryButtonStyle(tint: Theme.amber))
                    .confirmationDialog("End the nap and cancel its alarm?", isPresented: $confirmEnd,
                                        titleVisibility: .visible) {
                        Button("End nap", role: .destructive) {
                            Task { await naps.end() }
                        }
                    }
                    Text("Your morning alarm is not changed by a nap.")
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(Theme.secondaryInk)
                }
                .padding(20)
            }
        }
    }

    private func sleepingTrain(_ trip: NapTrip) -> some View {
        let progress = naps.plan?.progress ?? 0
        let moving = naps.estimate.map { $0.likelyPhase != .stopped && $0.likelyPhase != .holding } ?? false
        return VStack(spacing: 6) {
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(trip.route.line.color.opacity(0.15))
                        .frame(height: 6)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                    Capsule()
                        .fill(trip.route.line.color)
                        .frame(width: max(6, width * progress), height: 6)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                    ZStack(alignment: .topTrailing) {
                        ShinkansenView(accent: trip.route.line.color, cars: 2, isSleeping: !naps.alarmFinished)
                            .frame(width: 120, height: 48)
                        if !naps.alarmFinished {
                            SleepyZsView(fontSize: 16)
                        }
                    }
                    .offset(x: (width - 120) * progress, y: moving && !reduceMotion ? -2 : 0)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 1.2), value: progress)
                }
            }
            .frame(height: 70)
            HStack {
                Text(trip.route.originName)
                Spacer()
                Text(trip.route.destinationName)
            }
            .font(.system(.caption, design: .rounded, weight: .semibold))
            .foregroundStyle(Theme.secondaryInk)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Train \(Int((progress * 100).rounded())) percent of the way to \(trip.route.destinationName)")
    }

    private func alarmCard(_ trip: NapTrip) -> some View {
        VStack(spacing: 8) {
            if naps.alarmFinished {
                Text("Good morning! Almost at \(trip.route.destinationName).")
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .foregroundStyle(Theme.ink)
            } else if let alarmAt = naps.alarmAt ?? naps.plan?.alarmAt {
                Text("Alarm")
                    .font(.system(.subheadline, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.secondaryInk)
                Text(alarmAt, style: .time)
                    .font(.system(size: 54, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Theme.ink)
                    .contentTransition(.numericText())
                Text(alarmAt, style: .relative)
                    .font(.system(.footnote, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.secondaryInk)
            }
            if let plan = naps.plan {
                basisChip(plan.basis, line: trip.route.line)
            }
        }
        .frame(maxWidth: .infinity)
        .card()
        .animation(reduceMotion ? nil : .spring(duration: 0.4), value: naps.alarmAt)
    }

    private func basisChip(_ basis: NapPlan.Basis, line: ShinkansenLine) -> some View {
        let (text, color, symbol): (String, Color, String) = switch basis {
        case .onSchedule:
            (String(localized: "On schedule"), Theme.green, "checkmark.circle.fill")
        case .aheadOfSchedule(let minutes):
            (String(localized: "Running \(minutes) min ahead"), Theme.green, "hare.fill")
        case .confirmedDelay(let minutes):
            (String(localized: "\(minutes) min delay on \(line.localizedName)"), Theme.amber, "clock.badge.exclamationmark.fill")
        case .unconfirmedLag(let minutes):
            (String(localized: "Train looks \(minutes) min slow, alarm kept early"), Theme.amber, "tortoise.fill")
        case .arrived:
            (String(localized: "Arriving"), Theme.blue, "flag.checkered")
        }
        return Label(text, systemImage: symbol)
            .font(.system(.caption, design: .rounded, weight: .bold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(color)
            .background(color.opacity(0.14), in: .capsule)
    }

    private func rideCard(_ trip: NapTrip) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let plan = naps.plan {
                row("Arrives at \(trip.route.destinationName)", value: Text(plan.eta, style: .time),
                    systemImage: "flag.checkered")
                row("Stops left", value: Text("\(plan.stopsLeft)"), systemImage: "point.3.connected.trianglepath.dotted")
                if plan.stopsLeft > 1 {
                    row("Next stop", value: Text(NapRoute.name(of: plan.nextStopID)), systemImage: "arrow.right.circle")
                }
            }
            if let phase = naps.estimate?.likelyPhase {
                row("The train is", value: Text(phaseText(phase)), systemImage: phaseSymbol(phase))
            }
            if !naps.motionAvailable && !naps.usingLocation {
                Label("No motion sensor: the alarm follows the timetable and live delays.",
                      systemImage: "sensor.tag.radiowaves.forward")
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
            }
        }
        .card()
    }

    private func marginCard(_ trip: NapTrip) -> some View {
        Stepper(value: Binding(get: { trip.marginMinutes }, set: { naps.setMargin($0) }),
                in: NapPlanner.marginRange) {
            Text("Wake me \(trip.marginMinutes) min before")
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(Theme.ink)
        }
        .card()
    }

    private func row(_ title: LocalizedStringKey, value: Text, systemImage: String) -> some View {
        HStack {
            Label(title, systemImage: systemImage)
                .foregroundStyle(Theme.secondaryInk)
            Spacer()
            value
                .monospacedDigit()
                .foregroundStyle(Theme.ink)
        }
        .font(.system(.subheadline, design: .rounded, weight: .semibold))
    }

    private func phaseText(_ phase: TrainPhase) -> String {
        switch phase {
        case .stopped: String(localized: "At a station")
        case .accelerating: String(localized: "Pulling away")
        case .cruising: String(localized: "Cruising")
        case .braking: String(localized: "Slowing down")
        case .holding: String(localized: "Waiting between stations")
        }
    }

    private func phaseSymbol(_ phase: TrainPhase) -> String {
        switch phase {
        case .stopped: "building.columns"
        case .accelerating: "gauge.with.dots.needle.67percent"
        case .cruising: "tram.fill"
        case .braking: "gauge.with.dots.needle.33percent"
        case .holding: "pause.circle"
        }
    }
}

#Preview {
    NapView()
}
