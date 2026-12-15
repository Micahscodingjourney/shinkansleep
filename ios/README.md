# Shinkansleep — iOS app

Shinkansen + sleep. An alarm for your Shinkansen commute that rings later when your
train is confirmed delayed, and never later than you can safely make it.
Product rules and team contracts live in [`../docs/ARCHITECTURE.md`](../docs/ARCHITECTURE.md).

## Requirements

- **Xcode 26** or newer (iOS 26 SDK, Swift 6).
- **An iPhone on iOS 26** to test alarms. AlarmKit alarms only ring on a real device.
  The simulator works for the UI, onboarding, the editor and the demo delay, but it
  can't ring alarms or receive silent pushes.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen). The `.xcodeproj` is generated
  from `project.yml` and isn't checked in.

## Setup

```sh
brew install xcodegen
cd ios && xcodegen && open Shinkansleep.xcodeproj
```

Then in Xcode:

1. Select the **Shinkansleep** target → *Signing & Capabilities* → choose your **Team**,
   or set `DEVELOPMENT_TEAM` in `project.yml` and run `xcodegen` again. If
   `com.shinkansleep.app` is already taken in your account, change the bundle id.
2. Check the capabilities (XcodeGen adds them from `project.yml`): **Push
   Notifications** (`aps-environment = development`) and **Background Modes**
   (*Background fetch*, *Remote notifications*).
3. Run on your iPhone. On first launch, allow **Alarms** and **Notifications**.

Run `xcodegen` again whenever you add or remove files.

## What's new (experience release)

| Feature | Where | Notes |
| --- | --- | --- |
| Split-flap alarm board + extra-sleep reveal | `Features/Home/AlarmTimeBoard.swift` | The reveal (train pushes the old time off, new time flips in, `extraSleepWin` haptic) plays once per change, remembered across launches |
| Living rails on the status chips | `Features/Home/LineStatusStrip.swift` | `LivingTrack`, static under Reduce Motion |
| Home backdrop | `Features/Home/HomeBackdrop.swift` | Rain on glass / heat shimmer shaders tied to live weather, tilt parallax, speed lines while a train passes, sunrise over Fuji in the last 10 min before the alarm |
| My journey (full screen, tabs swap through a tunnel) | `Features/Collection/` | Year in Sleep as a train journey (share as an image), badges and streaks, train collection (liveries) |
| Wake journal | `Core/WakeJournal.swift`, `Services/ExperienceStore.swift` | One `WakeOutcome` per morning from the scheduled ring (AlarmKit stop, app open, or "I'm on the platform"); JSON in Application Support. Feeds the Sleep Bank, badges and livery unlocks |
| Badge celebration | `BadgeCelebration` in `BadgesView.swift` | Train pass + haptic, once per new badge |
| Train-aware snooze | `AlarmService`, `Core/SnoozePolicy.swift` (`alarmKitSnooze`) | AlarmKit `.countdown` secondary button with `postAlert` = the safe snooze (halved so two snoozes still fit); "Open app" when no snooze fits. Snooze countdown Live Activity in `ShinkansleepWidgets/AlarmSnoozeActivity.swift` |
| Station chimes | `Resources/Sounds/*.caf`, `tools/make_chimes.py`, `Services/AlarmSound.swift` | Four original melodies (20 s, gentle build). Picked in Settings → Wake-up, played via `AlertConfiguration.AlertSound.named("<file>.caf")` |
| Night-before forecast | `LiveCards.swift`, `Core/LiveFeeds.swift` | `/v1/forecast`; words only until the server's model passed its ship gate (`source: "model"`) |
| Disruption card | same | `/v1/disruptions/:line` for delayed/suspended lines: cause, typical clearance, options, "why" (server fields only) |
| Rider reports | same, `CrowdReportSheet` | Not moving / Slow / Crowded / Resumed → `POST /v1/reports` with a random per-install id; client-side rate limit; unconfirmed badge from `/v1/crowd/:line` or the `crowd` field of `/v1/status`. The Live Activity has a "Report" link |
| Commute buddies | `Core/BuddyLink.swift`, `BuddyLinesCard` | Plan context menu → "Share my line" (`shinkansleep://buddy?line=…&station=…`). Opening it asks to follow; buddy lines stay on this iPhone |
| One skip store | `Core/SkipBook.swift`, `Services/SkipLedger.swift` | Widget/Control/Siri "Tomorrow off", Home and Ask skips all live in `PlanOverrides`; old stores are migrated |
| Japanese | `Resources/Localizable.xcstrings`, `AppShortcuts.xcstrings`, `ja.lproj/InfoPlist.strings` | Home, editor, Settings, onboarding, new screens, App Shortcut phrases, permission prompts |

None of these move an alarm later. Forecasts, disruption analyses and rider reports are information only.

### Manual QA checklist

- [ ] Demo delay on: Home's board plays the train reveal once (`+25 min sleep` badge, haptic); reopening the app shows the board without replaying.
- [ ] Reduce Motion on: no train/parallax/shaders/speed lines; the reveal cross-fades.
- [ ] Settings → Weather → Rain / Sweltering: the drawn weather plus the glass / shimmer shader; Snow has no shader.
- [ ] Set an alarm 8 min ahead with the app open: the sunrise replaces the scene; text stays readable.
- [ ] Swipe a plan card: speed lines streak behind the passing train.
- [ ] Toolbar tram button → My journey: tabs swap through the tunnel; Trains shows locked liveries with hints; picking one changes Home, the widgets and the Live Activity.
- [ ] Alarm rings and is stopped (real device): the Sleep Bank card and Year in Sleep update; "I'm on the platform" counts a caught train; a first delay nap shows the badge celebration.
- [ ] Year in Sleep → Share my year: the share sheet shows the rendered image.
- [ ] Snooze: an alarm with room shows "Snooze N min" and rings again after N min (countdown Live Activity); a tight alarm shows "Open app" instead.
- [ ] Settings → Wake-up → Alarm sound: preview plays; the next alarm rings with the chime (real device).
- [ ] Forecast card appears the evening before (from 14 h ahead) when the server answers; words only while `source` is `prior`.
- [ ] A delayed line shows the disruption card; "Why we think so" lists the operator text and the basis.
- [ ] Report sheet: a second identical report within 10 min is blocked with a "report again in N min" note.
- [ ] Open `shinkansleep://buddy?line=tokaido&station=Shinagawa&name=Aiko` in Safari: the follow sheet appears; the buddy line shows on Home; long-press → Stop following.
- [ ] Skip tomorrow from the widget, then ask "do I have an alarm tomorrow?" in Ask: both agree. Toggle again from Siri/the widget: Ask's skip is turned back on too. Editing the plan's wake time drops a widget skip (alarm rings).
- [ ] iPhone language Japanese: Home, editor, Settings, onboarding, My journey and Siri phrases are in Japanese.

## Run the backend locally (optional)

Both Debug and Release builds use the hosted server, `https://shinkansleep.onrender.com`, so you get live data with no setup. To work on the backend in `../backend` instead, run it locally:

```sh
cd backend
npm install
npm run dev          # serves http://localhost:8787 (GET /v1/status, /healthz)
```

- **Simulator:** open *Settings* in the app and set the Status server to `http://localhost:8787`.
- **iPhone:** open *Settings* in the app and set the backend URL to your Mac's LAN
  address, e.g. `http://192.168.1.20:8787`. Your phone and Mac must be on the same Wi-Fi.
  ATS allows plain HTTP to `localhost` and to local network addresses only.
- Use **Check connection** in Settings to ping `/healthz`.
- To get server-side fake delays, start the backend with the `MOCK_STATUS` env var.
  For silent pushes, set `APNS_KEY_ID`, `APNS_TEAM_ID` and `APNS_KEY_P8`. See `../backend/README.md`.

### Demo without a real delay

Turn on **Settings → Demo delay**. The app then treats every line in your plans as
25 min late. The alarm moves later (within your "max extra sleep" cap and the latest
safe wake time), the Home card shows `+N min sleep 😴`, and you get a notification.
Turn it off and the alarm moves back to your normal time.

## App Store screenshots

`cd ios && bundle exec fastlane screenshots` runs UI tests that tap through the app and save
every App Store screenshot. Uploads and TestFlight are lanes too. See [`fastlane/README.md`](fastlane/README.md).

## How it's wired

| Folder | What |
| --- | --- |
| `App/` | `ShinkansleepApp` (scene, app-refresh background task, app delegate adaptor), `RootView`, `AppServices` (the object graph) |
| `Core/` | Models, `WakePlanner`, `PlanStore`, `StatusCache` (Core team) |
| `Services/` | `AlarmService` (AlarmKit), `DelayAPIClient`, `RefreshCoordinator`, `BackgroundRefresh`, `PushService`, `NotificationService`, `AppSettings` |
| `Features/` | `Home`, `AlarmEditor`, `Settings`, `Onboarding`, shared `Theme` |
| `Animations/` | Bullet train, pass-by overlay, smoke, haptics (Animation team) |
| `Shared/` | Widget-safe code compiled into the app **and** `ShinkansleepWidgets`: App Group store, `JourneyActivityAttributes`, platform intents |
| `../ShinkansleepWidgets/` | Widget extension: Line board, Lock Screen accessories, StandBy bedside widget, journey Live Activity, Next train control |
| `Resources/` | Asset catalog. `Info.plist` and the entitlements file are generated by XcodeGen |

Every update (foreground, `BGAppRefreshTask` at T-90/T-45/T-20 min, silent push,
plan edit, alarm finished) goes through `RefreshCoordinator.refresh(trigger:)`:
fetch status → `StatusCache` → `WakePlanner.decide` → `AlarmService` reschedule →
local notification. When rescheduling, the new AlarmKit alarm is scheduled **before**
the old one is cancelled, so a failure leaves the original alarm in place.

### Debugging background refresh

Pause in the debugger, then run:

```
e -l objc -- (void)[[BGTaskScheduler sharedScheduler] _simulateLaunchForTaskWithIdentifier:@"com.shinkansleep.app.refresh"]
```

### Sending a test silent push

Drag a `.apns` file onto the simulator, or send this to the device with your APNs tooling:

```json
{ "aps": { "content-available": 1 },
  "Simulator Target Bundle": "com.shinkansleep.app",
  "shinkansleep": { "line": "tohoku", "kind": "delayed", "delayMinutes": 25 } }
```

## Widgets, Live Activity, controls, Focus, calendar, location

All opt-in, all display-only. Alarm times are still decided only by `WakePlanner` in
`RefreshCoordinator`.

| Piece | Where | Notes |
| --- | --- | --- |
| App Group snapshot | `Shared/SharedSnapshotStore.swift`, `Core/WidgetSnapshot.swift`, `Services/SharedSnapshotPublisher.swift` | Written after every refresh to `group.com.shinkansleep.app`; timelines and controls reload when something visible changes (≥ 30 s apart, else every 15 min) |
| Widgets | `ShinkansleepWidgets/LineBoardWidget.swift`, `NextAlarmAccessoryWidget.swift`, `BedsideWidget.swift` | Line board (S/M/L) with LivingTrack rails and Refresh / Tomorrow-off buttons; Lock Screen circular, rectangular, inline; StandBy bedside widget in the night palette |
| Live Activity | `Shared/JourneyActivityAttributes.swift`, `Services/JourneyActivityController.swift`, `ShinkansleepWidgets/JourneyLiveActivity.swift` | Night-before state ("Alarm 6:30, may shift to 6:50 if delays hold", `Core/NightBefore.swift`), then the journey from alarm to platform; ends after departure + ride |
| Control | `ShinkansleepWidgets/NextTrainControl.swift` | Control Center / Lock Screen / Action button: next departure + delay, opens the app |
| Intents | `Shared/PlatformIntents.swift` | `RefreshStatusIntent`, `ToggleTomorrowAlarmIntent` (LiveActivityIntents, so they run in the app), `OpenStatusIntent` |
| Sleep Focus | `Services/SleepFocusFilter.swift` | Focus filter: calm UI, quiet non-essential notifications (`filterCriteria`) |
| Calendar | `Services/CalendarService.swift` | Full access (iOS 17 API); first event → `CalendarConstraint` → `WakePlanner.decide(..., context:)`. Can only reduce extra sleep |
| Location | `Services/LocationService.swift` | `CLMonitor` geofences for home and the departure station; "Time to leave" and "You're at the station" |

Known limits:

- **Live Activities** start only while the app is in front (no push-to-start yet) and iOS ends
  them after 8 hours. `JourneyActivityController.onPushToken` exposes the per-activity APNs
  token; the backend does not send Live Activity pushes yet.
- **Sleep Focus**: apps can't turn it on or off or change when it ends. When it ends, iOS runs
  the filter again with default (off) values.
- **Station coordinates**: not wired yet (`LocationService.stationCoordinateProvider`,
  TODO(station-coordinates)): `StationCatalog` has no verified coordinates. Until then only the
  home geofence and the walk minutes from Settings are used.
- **Tomorrow off** skips one occurrence of a repeating plan (the next day is scheduled as usual)
  and switches a one-off plan off. It shares one store with Ask's skips (`Core/SkipBook.swift`).
  Editing the plan's wake time drops a widget skip (fail safe).

### Owner setup (Apple developer portal / Xcode)

1. Identifiers → App Groups → register `group.com.shinkansleep.app`.
2. App ID `com.shinkansleep.app`: enable **App Groups** (with that group) and keep **Push Notifications**.
3. Register App ID `com.shinkansleep.app.widgets`, enable **App Groups** with the same group.
4. Regenerate provisioning profiles (Xcode's automatic signing does this) and run `xcodegen`.

## Tests

`⌘U` runs `ShinkansleepTests` (Core / `WakePlanner` rules).
