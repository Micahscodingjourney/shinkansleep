//
//  LineMapView.swift
//  Shinkansleep — Features/Network
//
//  Wave 2 (networkui), docs/WAVE2.md §3: the live line map. A horizontal, scrollable line
//  diagram in the line's colour: two rails (towards the first station above, towards the last
//  below) around the station band, little Shinkansen or commuter trains that slide between
//  stations as new positions arrive (every 30 s while the map is open), the user's station
//  highlighted, delays as amber badges and an unofficial trouble signal as a hazard on its
//  segment. Friendly empty states when the line has no position feed (404) or the server
//  can't be reached. Dynamic Type and VoiceOver ("Train 1234, between Shinagawa and Ōimachi,
//  3 minutes late"). Reduce Motion: trains jump instead of sliding, nothing pulses.
//
//  Information only: nothing on this screen changes an alarm.
//
//  Entry points: `.lineMapEntry(_:)` on the Home status chips and `LineMapButton` on plan cards.
//

import SwiftUI

// MARK: - Screen

struct LineMapView: View {
    var line: ShinkansenLine
    /// The user's boarding station (highlighted), if any.
    var userStation: String?
    /// Where the user's leg goes (sets "your next train"'s direction), if known.
    var towards: String?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var client: PositionsClient { PositionsClient.shared }
    private var japanese: Bool { AppLanguage.isJapanese }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 15)) { context in
                content(now: context.date)
            }
            .background(Theme.cream.ignoresSafeArea())
            .navigationTitle(line.localizedFullName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        // Poll every 30 s while the map is on screen and the app is active.
        .task(id: scenePhase == .active) {
            guard scenePhase == .active else { return }
            await client.poll(line)
        }
    }

    // MARK: Content

    private func content(now: Date) -> some View {
        let feed = client.feed(for: line)
        let stations = PositionsClient.stations(for: line, snapshot: feed.snapshot)
        let loop = NetworkMap.isLoop(line)
        let direction = userStation.flatMap { NetworkMap.direction(stations: stations, from: $0, to: towards, loop: loop) }
        let fresh = feed.snapshot.map { NetworkMap.isFresh($0.observedAt, now: now) } ?? false
        let trains = feed.state == .unsupported ? [] : (feed.snapshot?.trains ?? [])
        let slots = NetworkMap.layout(stations: stations, trains: trains, userStation: userStation,
                                      direction: direction, loop: loop)
        let signal = client.anomalies[line]?.showableSignal(now: now)
        let next = slots.flatMap(\.allTrains).first(where: \.isUsersNextTrain)

        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header(feed: feed, fresh: fresh, trainCount: trains.count)

                if fresh, let next, let away = next.stationsAway, userStation != nil {
                    NextTrainBanner(line: line, away: away, delayMinutes: next.delayMinutes)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                if let signal {
                    MapSignalBanner(signal: signal, japanese: japanese)
                }
                // Wave 3 (graph): "The Yamanote delay will likely reach ..." for this line (information only).
                PropagationBanner(lines: [line])

                VStack(alignment: .leading, spacing: 10) {
                    directionLegend(stations: stations, loop: loop, edge: .top)
                    LineDiagram(line: line, slots: slots, loop: loop, hazard: signal?.segment,
                                dimmed: !fresh, japanese: japanese)
                    directionLegend(stations: stations, loop: loop, edge: .bottom)
                }
                .padding(.vertical, 16)
                .background(Theme.card, in: .rect(cornerRadius: Theme.cornerRadius))
                .shadow(color: .black.opacity(0.06), radius: 12, y: 4)

                emptyState(feed: feed, fresh: fresh, trainCount: trains.count)

                if !trains.isEmpty {
                    TrainList(trains: slots.flatMap(\.allTrains), stations: stations, loop: loop,
                              line: line, japanese: japanese)
                }

                Text("Positions come from operators' open data (ODPT) and refresh about every 30 seconds. Information only: your alarm follows the official status.")
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            .animation(reduceMotion ? nil : .spring(duration: 0.5), value: next?.stationsAway)
        }
        .scrollIndicators(.hidden)
    }

    private func header(feed: PositionsClient.LineFeed, fresh: Bool, trainCount: Int) -> some View {
        HStack(spacing: 10) {
            LineChip(line: line)
            Spacer(minLength: 8)
            if feed.state == .loading && feed.snapshot == nil {
                ProgressView()
                    .accessibilityLabel("Loading train positions")
            } else if let snapshot = feed.snapshot, feed.state != .unsupported {
                VStack(alignment: .trailing, spacing: 2) {
                    LivePill(isLive: fresh)
                    Text("Updated \(Text(snapshot.observedAt, style: .relative)) ago")
                        .font(.system(.caption2, design: .rounded))
                        .foregroundStyle(Theme.secondaryInk)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder
    private func directionLegend(stations: [String], loop: Bool, edge: VerticalEdge) -> some View {
        if let first = stations.first, let last = stations.last, stations.count > 1 {
            let name = NetworkMap.stationName(edge == .top ? first : last, japanese: japanese)
            HStack {
                if edge == .top {
                    if loop {
                        Label("This way round", systemImage: "arrow.left")
                    } else {
                        Label("Towards \(name)", systemImage: "arrow.left")
                    }
                    Spacer()
                } else {
                    Spacer()
                    Group {
                        if loop {
                            Label("The other way round", systemImage: "arrow.right")
                        } else {
                            Label("Towards \(name)", systemImage: "arrow.right")
                        }
                    }
                    .labelStyle(TrailingIconLabelStyle())
                }
            }
            .font(.system(.caption, design: .rounded, weight: .semibold))
            .foregroundStyle(Theme.secondaryInk)
            .padding(.horizontal, 16)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func emptyState(feed: PositionsClient.LineFeed, fresh: Bool, trainCount: Int) -> some View {
        switch feed.state {
        case .unsupported:
            MapEmptyState(line: line, symbol: nil,
                          title: "Live positions aren't available for this line yet",
                          message: "You can still see its stations. Your alarm follows the official status as always.")
        case .failed where feed.snapshot == nil:
            MapEmptyState(line: line, symbol: "wifi.exclamationmark",
                          title: "Can't reach the train map right now",
                          message: "We'll try again every 30 seconds while this screen is open.")
        case .idle, .loading:
            if feed.snapshot == nil {
                TrackLoadingView(accent: line.color, label: "Finding trains…")
                    .frame(maxWidth: .infinity)
            }
        default:
            if feed.snapshot != nil, !fresh {
                Label("These positions may be out of date. We'll keep trying.", systemImage: "clock.badge.exclamationmark")
                    .font(.system(.footnote, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.amber)
            } else if trainCount == 0 {
                MapEmptyState(line: line, symbol: "moon.zzz.fill",
                              title: "No trains on the line right now",
                              message: "Trains appear here as soon as the operator reports them.")
            }
        }
    }
}

// MARK: - Diagram

/// The scrollable line diagram: station cells in a row with the train layer on top.
struct LineDiagram: View {
    var line: ShinkansenLine
    var slots: [MapSlot]
    var loop: Bool
    var hazard: AnomalySignal.Segment?
    var dimmed: Bool
    var japanese: Bool

    // Not `private`: keeps the memberwise init internal. Grows with Dynamic Type.
    @ScaledMetric(relativeTo: .caption) var spacing: CGFloat = 96
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var trains: [MapTrain] { slots.flatMap(\.allTrains) }

    /// The hazard's station indices (lo...hi), nil without a signal on this map.
    private var hazardRange: ClosedRange<Int>? {
        guard let hazard else { return nil }
        let ids = slots.map(\.stationID)
        guard let a = NetworkMap.index(of: hazard.from, in: ids) else { return nil }
        let b = hazard.to.flatMap { NetworkMap.index(of: $0, in: ids) } ?? a
        return min(a, b)...max(a, b)
    }

    private var contentWidth: CGFloat { spacing * CGFloat(slots.count + (loop ? 1 : 0)) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(slots) { slot in
                        cell(for: slot)
                            .frame(width: spacing)
                            .id(slot.stationID)
                    }
                    if loop, let first = slots.first {
                        LoopReturnCell(line: line, name: NetworkMap.stationName(first.stationID, japanese: japanese))
                            .frame(width: spacing)
                    }
                }
                .overlay(alignment: .topLeading) {
                    trainLayer
                }
                .padding(.horizontal, 8)
            }
            .scrollIndicators(.hidden)
            .onAppear {
                if let user = slots.first(where: \.isUserStation) {
                    proxy.scrollTo(user.stationID, anchor: .center)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Line map")
    }

    private func cell(for slot: MapSlot) -> StationCell {
        let hazard = LineMapArt.hazardFlags(index: slot.index, range: hazardRange)
        return StationCell(line: line, slot: slot, isFirst: slot.index == 0, isLast: slot.index == slots.count - 1,
                           loop: loop, hazardLeft: hazard.left, hazardRight: hazard.right,
                           hazardAtStation: hazard.atStation, japanese: japanese)
    }

    private var trainLayer: some View {
        ZStack(alignment: .topLeading) {
            if let range = hazardRange {
                HazardMarker()
                    .position(x: spacing * (CGFloat(range.lowerBound + range.upperBound) / 2 + 0.5),
                              y: LineMapArt.band - 24)
                    .accessibilityHidden(true)
            }
            ForEach(trains) { train in
                MapTrainGlyph(train: train, line: line, dimmed: dimmed)
                    .frame(width: MapTrainGlyph.size.width, height: MapTrainGlyph.size.height)
                    .offset(x: spacing * (CGFloat(train.position) + 0.5) - MapTrainGlyph.size.width / 2,
                            y: railY(train) - MapTrainGlyph.size.height + 4)
                    .transition(.opacity.combined(with: .scale(scale: 0.5)))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(TrainSpeech.describe(train, stations: slots.map(\.stationID),
                                                             loop: loop, japanese: japanese))
            }
        }
        .frame(width: contentWidth, height: LineMapArt.trackHeight, alignment: .topLeading)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 1.6, bounce: 0.15), value: trains)
    }

    private func railY(_ train: MapTrain) -> CGFloat {
        train.heading == .ascending ? LineMapArt.lowerRail : LineMapArt.upperRail
    }
}

/// One station: its slice of rails and band, the station dot and its name.
private struct StationCell: View {
    var line: ShinkansenLine
    var slot: MapSlot
    var isFirst: Bool
    var isLast: Bool
    var loop: Bool
    var hazardLeft: Bool
    var hazardRight: Bool
    var hazardAtStation: Bool
    var japanese: Bool

    @ScaledMetric(relativeTo: .caption) var dotSize: CGFloat = 16
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .top) {
                let segment = LineMapArt.Segment(isFirst: isFirst, isLast: isLast, loop: loop,
                                                 hazardLeft: hazardLeft, hazardRight: hazardRight)
                let color = line.color
                Canvas { context, size in
                    LineMapArt.drawTrack(in: &context, size: size, segment: segment, color: color)
                }
                .accessibilityHidden(true)
                stationDot
                    .offset(y: LineMapArt.band - dotDiameter / 2)
            }
            .frame(height: LineMapArt.trackHeight)

            label
                .padding(.horizontal, 4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var name: String { NetworkMap.stationName(slot.stationID, japanese: japanese) }

    private var dotDiameter: CGFloat { slot.isUserStation ? dotSize * 1.4 : dotSize }

    private var stationDot: some View {
        let size = dotDiameter
        return ZStack {
            if slot.isUserStation && !reduceMotion {
                Circle()
                    .stroke(line.color, lineWidth: 2)
                    .frame(width: size, height: size)
                    .phaseAnimator([false, true]) { ring, grown in
                        ring.scaleEffect(grown ? 2.1 : 1).opacity(grown ? 0 : 0.7)
                    } animation: { grown in
                        grown ? .easeOut(duration: 1.6) : .linear(duration: 0.01)
                    }
            }
            Circle()
                .fill(.white)
                .frame(width: size, height: size)
                .overlay(Circle().strokeBorder(hazardAtStation ? Theme.amber : line.color,
                                               lineWidth: slot.isUserStation ? 5 : 3.5))
                .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
        }
    }

    @ViewBuilder
    private var label: some View {
        if slot.isUserStation {
            VStack(spacing: 3) {
                Label("You", systemImage: "figure.stand")
                    .font(.system(.caption2, design: .rounded, weight: .heavy))
                    .foregroundStyle(line.color)
                Text(name)
                    .font(.system(.caption, design: .rounded, weight: .bold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(line.color, in: .capsule)
            }
        } else {
            Text(name)
                .font(.system(.caption, design: .rounded, weight: .medium))
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var accessibilityText: String {
        var parts = [name]
        if slot.isUserStation { parts.append(String(localized: "your station")) }
        let count = slot.trainsAt.count
        if count == 1 { parts.append(String(localized: "1 train here")) }
        if count > 1 { parts.append(String(localized: "\(count) trains here")) }
        if hazardLeft || hazardRight || hazardAtStation { parts.append(String(localized: "unofficial trouble signal nearby")) }
        return parts.joined(separator: japanese ? "、" : ", ")
    }
}

/// The loop's last segment back to the first station.
private struct LoopReturnCell: View {
    var line: ShinkansenLine
    var name: String

    var body: some View {
        VStack(spacing: 6) {
            let color = line.color
            Canvas { context, size in
                LineMapArt.drawLoopReturn(in: &context, size: size, color: color)
            }
            .frame(height: LineMapArt.trackHeight)
            Label("Back to \(name)", systemImage: "arrow.triangle.capsulepath")
                .font(.system(.caption2, design: .rounded, weight: .semibold))
                .foregroundStyle(Theme.secondaryInk)
                .multilineTextAlignment(.center)
        }
        .accessibilityHidden(true)
    }
}

/// A small pulsing warning sign over a hazard segment.
private struct HazardMarker: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(Theme.amber)
            .padding(5)
            .background(.white, in: .circle)
            .shadow(color: Theme.amber.opacity(0.5), radius: 4)
            .symbolEffect(.pulse, isActive: !reduceMotion)
    }
}

// MARK: - Trains

/// One train on the map: the glyph (Shinkansen or commuter) facing its way, with a delay
/// badge, speed lines while it is moving, and a green glow when it is the user's next train.
struct MapTrainGlyph: View {
    var train: MapTrain
    var line: ShinkansenLine
    var dimmed: Bool

    static var size: CGSize { LineMapArt.glyphSize }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var facing: TrainDirection { train.heading == .descending ? .left : .right }

    var body: some View {
        VStack(spacing: 3) {
            badges
                .frame(height: 18)
            ZStack {
                if train.isUsersNextTrain {
                    Capsule()
                        .fill(Theme.green.opacity(0.28))
                        .frame(width: 56, height: 22)
                        .blur(radius: 4)
                }
                if train.isBetweenStations, train.heading != nil, !reduceMotion, !dimmed {
                    SpeedLines(facing: facing)
                        .frame(width: 16, height: 12)
                        .offset(x: facing == .right ? -32 : 32)
                }
                glyph
            }
            .frame(height: 22)
        }
        .opacity(dimmed ? 0.45 : (train.heading == nil ? 0.75 : 1))
    }

    @ViewBuilder
    private var glyph: some View {
        if line.isShinkansen {
            ShinkansenView(accent: line.color, cars: 1, facing: facing)
                .frame(width: 46)
        } else {
            CommuterTrainGlyph(color: line.color, facing: facing)
                .frame(width: 42, height: 17)
        }
    }

    @ViewBuilder
    private var badges: some View {
        HStack(spacing: 3) {
            if train.isUsersNextTrain, let away = train.stationsAway {
                Group {
                    if away == 0 { Text("Here") } else { Text("\(away) away") }
                }
                    .font(.system(size: 10, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Theme.green, in: .capsule)
            }
            if let minutes = train.delayMinutes, minutes > 0 {
                Text(verbatim: "+\(minutes)")
                    .font(.system(size: 10, weight: .heavy, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(minutes >= 10 ? Theme.red : Theme.amber, in: .capsule)
            }
        }
    }
}

/// A short commuter EMU in the line's colour, drawn with paths: white body, coloured stripe,
/// windows, a sloped cab and a headlight at the front.
struct CommuterTrainGlyph: View {
    var color: Color
    var facing: TrainDirection

    var body: some View {
        let color = self.color
        Canvas { context, size in
            LineMapArt.drawCommuter(in: &context, size: size, color: color)
        }
        .scaleEffect(x: facing == .left ? -1 : 1, y: 1)
        .accessibilityHidden(true)
    }
}

extension LineMapArt {
    /// A short EMU facing right: white body, line-colour stripe, windows, cab and headlight.
    static func drawCommuter(in context: inout GraphicsContext, size: CGSize, color: Color) {
        let w = size.width, h = size.height
        let bodyRect = CGRect(x: 0.5, y: 0.5, width: w - 1, height: h * 0.82)
        // Shadow on the rail.
        context.fill(Path(ellipseIn: CGRect(x: w * 0.08, y: h * 0.86, width: w * 0.84, height: h * 0.14)),
                     with: .color(.black.opacity(0.15)))
        // Body with a sloped nose on the right (mirrored below for left-facing trains).
        var shell = Path()
        shell.move(to: CGPoint(x: bodyRect.minX + 3, y: bodyRect.minY))
        shell.addLine(to: CGPoint(x: bodyRect.maxX - 6, y: bodyRect.minY))
        shell.addQuadCurve(to: CGPoint(x: bodyRect.maxX, y: bodyRect.midY),
                           control: CGPoint(x: bodyRect.maxX - 1, y: bodyRect.minY + 1))
        shell.addLine(to: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY - 2))
        shell.addQuadCurve(to: CGPoint(x: bodyRect.maxX - 2, y: bodyRect.maxY),
                           control: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY))
        shell.addLine(to: CGPoint(x: bodyRect.minX + 2, y: bodyRect.maxY))
        shell.addQuadCurve(to: CGPoint(x: bodyRect.minX, y: bodyRect.maxY - 2),
                           control: CGPoint(x: bodyRect.minX, y: bodyRect.maxY))
        shell.addLine(to: CGPoint(x: bodyRect.minX, y: bodyRect.minY + 3))
        shell.addQuadCurve(to: CGPoint(x: bodyRect.minX + 3, y: bodyRect.minY),
                           control: CGPoint(x: bodyRect.minX, y: bodyRect.minY))
        shell.closeSubpath()
        context.fill(shell, with: .color(TrainPalette.body))
        // Line-colour stripe.
        context.clip(to: shell)
        context.fill(Path(CGRect(x: 0, y: bodyRect.minY + bodyRect.height * 0.58,
                                 width: w, height: bodyRect.height * 0.22)), with: .color(color))
        // Side windows.
        let windowY = bodyRect.minY + bodyRect.height * 0.18
        let windowH = bodyRect.height * 0.3
        for i in 0..<4 {
            let x = bodyRect.minX + 4 + CGFloat(i) * (w * 0.17)
            context.fill(Path(roundedRect: CGRect(x: x, y: windowY, width: w * 0.11, height: windowH), cornerRadius: 1.5),
                         with: .color(TrainPalette.window))
        }
        // Cab window and headlight.
        context.fill(Path(roundedRect: CGRect(x: bodyRect.maxX - w * 0.14, y: windowY, width: w * 0.11, height: windowH),
                          cornerRadius: 2), with: .color(TrainPalette.windowGlint))
        context.fill(Path(ellipseIn: CGRect(x: bodyRect.maxX - 4, y: bodyRect.maxY - 5, width: 3, height: 3)),
                     with: .color(TrainPalette.headlight))
        context.stroke(shell, with: .color(TrainPalette.outline), lineWidth: 0.8)
    }
}

/// Three short streaks behind a moving train, flickering gently.
private struct SpeedLines: View {
    var facing: TrainDirection

    var body: some View {
        VStack(alignment: facing == .right ? .trailing : .leading, spacing: 2) {
            ForEach(0..<3, id: \.self) { i in
                Capsule()
                    .fill(TrainPalette.speedLine.opacity(0.6))
                    .frame(width: i == 1 ? 16 : 10, height: 1.5)
            }
        }
        .phaseAnimator([0.25, 0.9]) { lines, opacity in
            lines.opacity(opacity)
        } animation: { _ in
            .easeInOut(duration: 0.45)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Drawing

/// Geometry and drawing for the line map (nonisolated, value inputs only).
enum LineMapArt {
    static let trackHeight: CGFloat = 132
    /// Trains heading towards the first station run on the upper rail.
    static let upperRail: CGFloat = 42
    /// The line-coloured band with the station dots.
    static let band: CGFloat = 72
    /// Trains heading towards the last station run on the lower rail.
    static let lowerRail: CGFloat = 108
    /// A train glyph with its badge row.
    static let glyphSize = CGSize(width: 84, height: 46)

    /// Which parts of a station cell to draw.
    struct Segment: Sendable, Equatable {
        var isFirst: Bool
        var isLast: Bool
        var loop: Bool
        var hazardLeft: Bool
        var hazardRight: Bool
    }

    /// Hazard stripes left/right of station `index`, or a ring on it, for the signal's range.
    static func hazardFlags(index: Int, range: ClosedRange<Int>?) -> (left: Bool, right: Bool, atStation: Bool) {
        guard let range else { return (false, false, false) }
        return (left: range.lowerBound < index && index <= range.upperBound,
                right: range.lowerBound <= index && index < range.upperBound,
                atStation: range.lowerBound == range.upperBound && range.lowerBound == index)
    }

    static func drawTrack(in context: inout GraphicsContext, size: CGSize, segment: Segment, color: Color) {
        let mid = size.width / 2
        let start: CGFloat = segment.isFirst ? mid : 0
        let end: CGFloat = (segment.isLast && !segment.loop) ? mid : size.width

        // Rails with sleepers, quiet grey: trains run on these.
        for y in [upperRail, lowerRail] {
            var sleepers = Path()
            var x = start + 4
            while x < end {
                sleepers.addRect(CGRect(x: x, y: y - 3, width: 2, height: 6))
                x += 9
            }
            context.fill(sleepers, with: .color(TrainPalette.sleeper.opacity(0.35)))
            var rail = Path()
            rail.move(to: CGPoint(x: start, y: y))
            rail.addLine(to: CGPoint(x: end, y: y))
            context.stroke(rail, with: .color(TrainPalette.rail.opacity(0.55)), lineWidth: 1.5)
        }

        // The line-coloured band joining the stations.
        var line = Path()
        line.move(to: CGPoint(x: start, y: band))
        line.addLine(to: CGPoint(x: end, y: band))
        context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 7, lineCap: .round))

        // An unofficial trouble signal: amber hazard stripes on its segment.
        for (isOn, from, to) in [(segment.hazardLeft, start, mid), (segment.hazardRight, mid, end)] where isOn {
            var hazard = Path()
            hazard.move(to: CGPoint(x: from, y: band))
            hazard.addLine(to: CGPoint(x: to, y: band))
            context.stroke(hazard, with: .color(Theme.amber), style: StrokeStyle(lineWidth: 7, lineCap: .butt, dash: [6, 5]))
        }
    }

    /// The loop's dotted way back to the first station.
    static func drawLoopReturn(in context: inout GraphicsContext, size: CGSize, color: Color) {
        for y in [upperRail, lowerRail] {
            var rail = Path()
            rail.move(to: CGPoint(x: 0, y: y))
            rail.addLine(to: CGPoint(x: size.width * 0.7, y: y))
            context.stroke(rail, with: .color(TrainPalette.rail.opacity(0.55)), lineWidth: 1.5)
        }
        var line = Path()
        line.move(to: CGPoint(x: 0, y: band))
        line.addLine(to: CGPoint(x: size.width * 0.7, y: band))
        context.stroke(line, with: .color(color.opacity(0.5)), style: StrokeStyle(lineWidth: 7, lineCap: .round, dash: [2, 10]))
    }
}

// MARK: - Banners and empty states

/// "Your next train is 2 stations away" on a split-flap board.
private struct NextTrainBanner: View {
    var line: ShinkansenLine
    var away: Int
    var delayMinutes: Int?

    @Environment(\.shinkansenHapticsEnabled) private var hapticsEnabled

    var body: some View {
        HStack(spacing: 14) {
            DepartureBoardText(String(min(away, 99)), fontSize: 34)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Group {
                    if away == 0 {
                        Text("Your next train is at your station")
                    } else {
                        Text("Your next train is ^[\(away) station](inflect: true) away")
                    }
                }
                .font(.system(.headline, design: .rounded))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                if let delayMinutes, delayMinutes > 0 {
                    Text("Running about \(delayMinutes) min late")
                        .font(.system(.subheadline, design: .rounded, weight: .semibold))
                        .foregroundStyle(Theme.amber)
                } else if delayMinutes == 0 {
                    Text("On time")
                        .font(.system(.subheadline, design: .rounded, weight: .semibold))
                        .foregroundStyle(Theme.green)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(Theme.card, in: .rect(cornerRadius: Theme.cornerRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.cornerRadius).strokeBorder(Theme.green.opacity(0.4), lineWidth: 1.5))
        .accessibilityElement(children: .combine)
        .sensoryFeedback(.impact(weight: .light), trigger: away) { old, new in
            hapticsEnabled && new < old
        }
    }
}

/// The unofficial signal, repeated on the map with its label.
private struct MapSignalBanner: View {
    var signal: AnomalySignal
    var japanese: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(UnofficialSignalText.headline(signal, japanese: japanese), systemImage: "exclamationmark.triangle.fill")
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Text("Not an official announcement")
                .font(.system(.caption, design: .rounded, weight: .bold))
                .foregroundStyle(Theme.amber)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.amber.opacity(0.12), in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .combine)
    }
}

private struct MapEmptyState: View {
    var line: ShinkansenLine
    /// nil draws the sleeping mascot.
    var symbol: String?
    var title: LocalizedStringKey
    var message: LocalizedStringKey

    var body: some View {
        VStack(spacing: 10) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(.largeTitle, design: .rounded))
                    .foregroundStyle(line.color)
                    .accessibilityHidden(true)
            } else {
                ShinkansenView(accent: line.color, cars: 2, isSleeping: true)
                    .frame(width: 150)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.system(.headline, design: .rounded))
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .card()
        .accessibilityElement(children: .combine)
    }
}

/// "● Live" when positions are fresh, "Out of date" otherwise.
private struct LivePill: View {
    var isLive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(isLive ? Theme.green : Theme.amber)
                .frame(width: 8, height: 8)
                .phaseAnimator([1.0, 0.35]) { dot, opacity in
                    dot.opacity(isLive && !reduceMotion ? opacity : 1)
                } animation: { _ in .easeInOut(duration: 0.9) }
            Group {
                if isLive { Text("Live") } else { Text("Out of date") }
            }
                .font(.system(.caption, design: .rounded, weight: .heavy))
                .foregroundStyle(isLive ? Theme.green : Theme.amber)
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background((isLive ? Theme.green : Theme.amber).opacity(0.12), in: .capsule)
    }
}

private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.title
            configuration.icon
        }
    }
}

// MARK: - Train list (VoiceOver and large text)

/// Every train as a sentence, nearest to the user first. Collapsed by default.
private struct TrainList: View {
    var trains: [MapTrain]
    var stations: [String]
    var loop: Bool
    var line: ShinkansenLine
    var japanese: Bool

    @State var isExpanded = false

    private var sorted: [MapTrain] {
        trains.sorted { a, b in
            switch (a.stationsAway, b.stationsAway) {
            case let (x?, y?) where x != y: return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.position < b.position
            }
        }
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(sorted) { train in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: train.heading == .descending ? "arrow.left" : "arrow.right")
                            .foregroundStyle(line.color)
                            .accessibilityHidden(true)
                        Text(TrainSpeech.describe(train, stations: stations, loop: loop, japanese: japanese))
                            .font(.system(.subheadline, design: .rounded))
                            .foregroundStyle(train.isUsersNextTrain ? Theme.green : Theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.top, 8)
        } label: {
            Text("All trains (\(trains.count))")
                .font(.system(.headline, design: .rounded))
                .foregroundStyle(Theme.ink)
        }
        .tint(line.color)
        .card()
    }
}

/// Spoken / written description of one train.
enum TrainSpeech {
    /// "Train 1234, between Shinagawa and Ōimachi, 3 minutes late, towards Ōfuna".
    static func describe(_ train: MapTrain, stations: [String], loop: Bool, japanese: Bool) -> String {
        var parts: [String] = []
        parts.append(train.trainNumber.isEmpty ? String(localized: "Train") : String(localized: "Train \(train.trainNumber)"))
        let from = NetworkMap.stationName(train.fromStation, japanese: japanese)
        if let to = train.toStation {
            parts.append(String(localized: "between \(from) and \(NetworkMap.stationName(to, japanese: japanese))"))
        } else {
            parts.append(String(localized: "at \(from)"))
        }
        if let minutes = train.delayMinutes {
            parts.append(minutes == 0 ? String(localized: "on time")
                         : minutes == 1 ? String(localized: "1 minute late") : String(localized: "\(minutes) minutes late"))
        }
        if !loop, let heading = train.heading,
           let terminal = heading == .ascending ? stations.last : stations.first {
            parts.append(String(localized: "towards \(NetworkMap.stationName(terminal, japanese: japanese))"))
        }
        if train.isUsersNextTrain, let away = train.stationsAway {
            parts.append(away == 0 ? String(localized: "your next train, at your station")
                         : away == 1 ? String(localized: "your next train, 1 station away")
                         : String(localized: "your next train, \(away) stations away"))
        }
        return parts.joined(separator: japanese ? "、" : ", ")
    }
}

// MARK: - Entry points

extension View {
    /// Wave 2 (networkui): tapping opens the live map of `line`. The user's station and
    /// direction come from the first plan riding that line (or the ones given).
    func lineMapEntry(_ line: ShinkansenLine, station: String? = nil, towards: String? = nil) -> some View {
        modifier(LineMapEntry(line: line, station: station, towards: towards))
    }
}

private struct LineMapEntry: ViewModifier {
    var line: ShinkansenLine
    var station: String?
    var towards: String?

    @Environment(AppServices.self) private var services
    // Not `private`: keeps the memberwise init internal.
    @State var isPresented = false

    func body(content: Content) -> some View {
        content
            .contentShape(.rect)
            .onTapGesture { isPresented = true }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Opens the live map of this line.")
            .sheet(isPresented: $isPresented) {
                let leg = resolvedLeg
                LineMapView(line: line, userStation: leg.station, towards: leg.towards)
            }
    }

    private var resolvedLeg: (station: String?, towards: String?) {
        if station != nil { return (station, towards) }
        guard let plan = services.planStore.plans.first(where: { $0.line == line }) else { return (nil, nil) }
        let leg = NetworkMap.firstLeg(of: plan)
        return (leg.from, leg.to)
    }
}

/// "Live map" capsule for a plan card: the map of the plan's first train, from its station.
struct LineMapButton: View {
    var plan: TrainPlan
    // Not `private`: keeps the memberwise init internal.
    @State var isPresented = false

    var body: some View {
        let leg = NetworkMap.firstLeg(of: plan)
        Button {
            isPresented = true
        } label: {
            Label("Live map", systemImage: "point.topleft.down.to.point.bottomright.curvepath.fill")
                .font(.system(.caption, design: .rounded, weight: .bold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .foregroundStyle(leg.line.color)
                .background(leg.line.color.opacity(0.12), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Live map of the \(leg.line.localizedFullName)")
        .sheet(isPresented: $isPresented) {
            LineMapView(line: leg.line, userStation: leg.from, towards: leg.to)
        }
    }
}

// MARK: - Previews

#if DEBUG
enum NetworkPreviewData {
    static func keihinTohoku(now: Date = .now) -> PositionsSnapshot {
        func train(_ number: String, _ direction: String, _ from: String, _ to: String?, _ delay: Int?) -> TrainPosition {
            TrainPosition(line: "keihinTohoku", trainNumber: number, direction: direction, fromStation: from,
                          toStation: to, delaySec: delay, observedAt: now)
        }
        return PositionsSnapshot(
            line: "keihinTohoku", observedAt: now,
            trains: [
                train("1201A", "Southbound", "hamamatsucho", "tamachi", 0),
                train("1187A", "Southbound", "shinagawa", "oimachi", 180),
                train("1150B", "Southbound", "kamata", nil, 60),
                train("1342B", "Northbound", "kawasaki", "kamata", 540),
                train("1310A", "Northbound", "oimachi", nil, 0),
                train("1298C", "Northbound", "tamachi", "hamamatsucho", nil),
            ],
            stations: NetworkMap.catalogStations(for: .keihinTohoku))
    }

    static func stalled(now: Date = .now) -> AnomalyResponse {
        AnomalyResponse(line: "keihinTohoku", generatedAt: now, signal: AnomalySignal(
            p: 0.83, kind: .stalled, segment: .init(from: "kamata", to: "kawasaki"), sinceMin: 6,
            evidence: ["2 trains stopped between Kamata and Kawasaki for 6 min (usual: under 2)",
                       "No official delay announced yet"]))
    }
}

#Preview("Live map") {
    let client = PositionsClient.shared
    client.preview(NetworkPreviewData.keihinTohoku(), for: .keihinTohoku, anomaly: NetworkPreviewData.stalled())
    return LineMapView(line: .keihinTohoku, userStation: "kawasaki", towards: "yokohama")
}

#Preview("No feed") {
    PositionsClient.shared.preview(nil, state: .unsupported, for: .tokaido)
    return LineMapView(line: .tokaido, userStation: "shinagawa", towards: "nagoya")
}
#endif
