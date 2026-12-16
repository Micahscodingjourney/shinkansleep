//
//  JourneyActivityController.swift
//  Shinkansleep — Services
//
//  Starts, updates and ends the "journey mode" Live Activity (JourneyActivityAttributes).
//
//  - Night before: from the user's bedtime, or once the next alarm is within 10 hours, the
//    Lock Screen shows "Alarm 6:30, may shift to 6:50 if delays hold" (NightBefore.note).
//  - Morning: every refresh pushes a new JourneyTimeline snapshot (phase, departure, delay,
//    progress, next milestone).
//  - Ends after departure + ride, or right away when the plan is disabled / the feature is off.
//
//  Limits (ActivityKit):
//  - A Live Activity can only be *started* while the app is in the foreground (or by a
//    push-to-start token). Updates and ends work from background refresh and silent pushes.
//  - The system ends an activity after 8 hours; an activity started more than 8 hours before
//    arrival may be ended early. The next foreground (e.g. tapping "Open app" on the alarm)
//    starts a fresh one.
//
//  Push updates: set `onPushToken` to receive each activity's APNs push token (hex). Sending
//  it to the backend (and the backend sending `liveactivity` pushes with a ContentState JSON)
//  is not implemented yet; with no hook set, activities are requested without push.
//
//  All ActivityKit calls live in the nonisolated `JourneyActivityBridge`, with Sendable inputs.
//

import ActivityKit
import Foundation

/// Everything needed to show one journey.
struct JourneyActivityInput: Sendable, Equatable {
    var plan: TrainPlan
    var decision: WakeDecision
    var status: LineStatus?
    var liveryID: String
    var walkMinutes: Int
    var rideMinutes: Int
    var bedtime: DateComponents?
    /// Display-only "if delays hold" forecast for the night-before sentence.
    var forecast: WakeDecision
}

@MainActor
final class JourneyActivityController {
    /// Receives (plan id, hex push token) for each activity. See the file header.
    var onPushToken: (@MainActor @Sendable (UUID, String) -> Void)?

    var calendar: Calendar = .current

    /// The plan id and normal wake time of the running journey, if any.
    func activeJourney() -> (planID: UUID, normalWakeAt: Date)? {
        JourneyActivityBridge.running().first
    }

    /// Brings the Live Activity in line with `input` (nil = end everything).
    /// `canStart` is false in background contexts, where ActivityKit cannot start activities.
    func sync(_ input: JourneyActivityInput?, now: Date, canStart: Bool) async {
        guard let input else {
            await JourneyActivityBridge.endAll(except: nil)
            return
        }
        let snapshot = JourneyTimeline.compute(plan: input.plan, decision: input.decision, now: now,
                                               calendar: calendar, walkMinutes: input.walkMinutes,
                                               rideMinutes: input.rideMinutes)
        let end = NightBefore.journeyEnd(plan: input.plan, decision: input.decision,
                                         rideMinutes: input.rideMinutes, calendar: calendar)
        let state = Self.contentState(input: input, snapshot: snapshot, now: now, calendar: calendar)

        if now >= end {
            await JourneyActivityBridge.endAll(except: nil, final: state)
            return
        }
        let visible = snapshot.phase >= .gettingReady
            || NightBefore.shouldShow(now: now, nextAlarm: input.decision.wakeAt,
                                      bedtime: input.bedtime, calendar: calendar)
        let attributes = JourneyActivityAttributes(planID: input.plan.id, planLabel: input.plan.label,
                                                   line: input.plan.line,
                                                   departureStation: input.plan.departureStation,
                                                   liveryID: input.liveryID)
        let stale = snapshot.nextMilestone?.at ?? end
        let relevance: Double = snapshot.phase >= .gettingReady ? 100 : 50

        await JourneyActivityBridge.endAll(except: input.plan.id)
        let tokenHandler: (@MainActor @Sendable (UUID, String) -> Void)? = onPushToken
        await JourneyActivityBridge.upsert(attributes: attributes, state: state, staleDate: stale,
                                           relevance: relevance, dismissAt: end,
                                           start: visible && canStart, wantsPush: tokenHandler != nil,
                                           onToken: tokenHandler)
    }

    // MARK: Content

    static func contentState(input: JourneyActivityInput, snapshot: JourneySnapshot, now: Date,
                             calendar: Calendar) -> JourneyActivityAttributes.ContentState {
        let delay = WakePlanner.assumedDelayMinutes(for: input.decision)
        let kind = input.status?.kind ?? .unknown
        let isNight = snapshot.phase < .gettingReady
        let nightNote = isNight
            ? NightBefore.note(plan: input.plan, current: input.decision, forecast: input.forecast, calendar: calendar)
            : nil
        let nextText: String
        if let next = snapshot.nextMilestone {
            nextText = "\(next.title) \(SmartWakeWindow.clock(next.at, calendar))"
        } else {
            nextText = "Arrived"
        }
        let platformHint: String?
        switch snapshot.phase {
        case .walkingToStation, .gettingReady:
            let platform = snapshot.milestones.first { $0.phase == .onPlatform }?.at
            platformHint = platform.map { "Be on the platform by \(SmartWakeWindow.clock($0, calendar))" }
        case .onPlatform:
            platformHint = kind == .delayed && delay > 0 ? "Running about \(delay) min late" : "Your train leaves soon"
        default:
            platformHint = input.status?.message
        }
        return JourneyActivityAttributes.ContentState(
            phase: snapshot.phase,
            wakeAt: input.decision.wakeAt,
            normalWakeAt: WakePlanner.normalWake(for: input.decision),
            expectedDeparture: snapshot.expectedDeparture,
            expectedArrival: snapshot.expectedArrival,
            delayMinutes: delay,
            statusKind: kind,
            progress: snapshot.progress,
            nextMilestoneText: nextText,
            nextMilestoneAt: snapshot.nextMilestone?.at,
            nightNote: nightNote,
            platformHint: platformHint,
            updatedAt: now
        )
    }
}

// MARK: - ActivityKit bridge

/// The only place that touches `Activity`. Nonisolated, Sendable inputs only.
enum JourneyActivityBridge {
    typealias State = JourneyActivityAttributes.ContentState

    nonisolated static var isEnabledBySystem: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    /// (plan id, normal wake) of every activity still on screen.
    nonisolated static func running() -> [(planID: UUID, normalWakeAt: Date)] {
        Activity<JourneyActivityAttributes>.activities
            .filter { $0.activityState == .active || $0.activityState == .stale }
            .map { (planID: $0.attributes.planID, normalWakeAt: $0.content.state.normalWakeAt) }
    }

    /// Ends every journey activity except the one for `planID`.
    nonisolated static func endAll(except planID: UUID?, final: State? = nil) async {
        for activity in Activity<JourneyActivityAttributes>.activities where activity.attributes.planID != planID {
            let content = final.map { ActivityContent(state: $0, staleDate: nil) }
            await activity.end(content, dismissalPolicy: final == nil ? .immediate : .default)
        }
    }

    /// Updates the plan's activity, or starts one when `start` is true and none is running.
    nonisolated static func upsert(attributes: JourneyActivityAttributes, state: State, staleDate: Date,
                                   relevance: Double, dismissAt: Date, start: Bool, wantsPush: Bool,
                                   onToken: (@MainActor @Sendable (UUID, String) -> Void)?) async {
        let content = ActivityContent(state: state, staleDate: staleDate, relevanceScore: relevance)
        let existing = Activity<JourneyActivityAttributes>.activities.filter {
            $0.attributes.planID == attributes.planID
                && ($0.activityState == .active || $0.activityState == .stale)
        }
        if let activity = existing.first {
            await activity.update(content)
            return
        }
        guard start, isEnabledBySystem else { return }
        do {
            let activity = try Activity.request(attributes: attributes, content: content,
                                                pushType: wantsPush ? .token : nil)
            if wantsPush, let onToken {
                let planID = attributes.planID
                Task {
                    for await data in activity.pushTokenUpdates {
                        let hex = data.map { String(format: "%02x", $0) }.joined()
                        await onToken(planID, hex)
                    }
                }
            }
        } catch {
            // Not allowed now (background, user turned Live Activities off, too many): try next time.
        }
    }
}
