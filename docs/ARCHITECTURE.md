# Shinkansleep — architecture & team contracts

Shinkansen + sleep. An iOS alarm that knows when your Shinkansen is running late
and lets you sleep a little longer, safely.

## Product rules (non-negotiable)

1. **Fail safe.** If delay data is missing, stale (>10 min old), or ambiguous, the alarm
   rings at the user's normal time. We only ever push an alarm *later* on a confirmed delay.
2. **Bounded.** Extra sleep is capped by the user's "max extra sleep" (default 30 min,
   range 0–90) and never past `scheduledDeparture + delay - prepTime` (the latest safe wake).
3. **Granularity.** Shifts are rounded *down* to 5-minute steps. Ignore delays < 10 min.
4. **Cancellation/suspension** of the line = alarm rings at normal time and the alert
   says the line is suspended (user must decide; we don't guess alternative routes).
5. Simple, friendly, fun. One main screen. Animations everywhere but never in the way.

## Repository layout and ownership

```
ios/                         iOS app (SwiftUI, iOS 26+, Swift 6, XcodeGen)
  project.yml                XcodeGen spec  — owner: iOS app agent
  Shinkansleep/
    App/                     app entry, root nav — iOS app agent
    Core/                    pure-Swift models + WakePlanner — Core agent
    Services/                AlarmKit, BG refresh, API client, push — iOS app agent
    Features/                screens (Home, AlarmEditor, Settings, Onboarding) — iOS app agent
    Animations/              Shinkansen views, smoke, transitions, haptics — Animation agent
    Resources/               Info.plist, assets — iOS app agent
  ShinkansleepTests/         XCTest/Swift Testing for Core — Core agent
backend/                     TypeScript (Node 22) delay service — Backend agent
docs/                        this file, API spec, runbook
```

Agents only write inside their own folders. Shared types are defined below; do not
redefine them differently.

## Shared domain model (Swift, in `Core/Models.swift`, owned by Core agent)

```swift
enum ShinkansenLine: String, Codable, CaseIterable, Sendable {
  case tokaido, sanyo, kyushu, tohoku, yamagata, akita, joetsu, hokuriku, hokkaido, nishiKyushu
}
enum LineStatusKind: String, Codable, Sendable { case normal, delayed, suspended, notice, unknown }

struct LineStatus: Codable, Sendable, Equatable {
  var line: ShinkansenLine
  var kind: LineStatusKind
  var delayMinutes: Int?      // best estimate; nil when the source gives no number
  var message: String?        // human text from the operator (EN if available)
  var source: String          // "jreast", "jrcentral", "odpt", "mock"
  var fetchedAt: Date         // when the backend fetched it
}

struct TrainPlan: Codable, Sendable, Identifiable, Equatable {
  var id: UUID
  var label: String                    // "Commute to Shinagawa"
  var line: ShinkansenLine
  var departureStation: String
  var departureTime: DateComponents    // hour, minute
  var weekdays: Set<Int>               // 1=Sun … 7=Sat (Calendar weekday); empty = one-off
  var normalWakeTime: DateComponents   // hour, minute
  var prepMinutes: Int                 // time needed from wake to being on the platform
  var maxExtraSleepMinutes: Int        // cap, default 30
  var isEnabled: Bool
  var arrivalStation: String? = nil    // optional destination; older saved plans decode with nil
}

struct WakeDecision: Sendable, Equatable {
  enum Reason: Equatable, Sendable { case onTime, delayed(minutes: Int), suspended, noData, stale, belowThreshold, capped }
  var wakeAt: Date
  var extraSleepMinutes: Int
  var reason: Reason
}

/// Pure function, fully unit-tested.
enum WakePlanner {
  static func decide(plan: TrainPlan, status: LineStatus?, on date: Date,
                     now: Date, calendar: Calendar) -> WakeDecision
}
```

## Backend HTTP API (owned by Backend agent, consumed by iOS `Services/DelayAPIClient.swift`)

Base URL configurable in app settings; default `http://localhost:8787`.

`GET /v1/status` → 200
```json
{
  "generatedAt": "2026-12-14T21:50:00Z",
  "lines": [
    { "line": "tohoku", "kind": "normal", "delayMinutes": null,
      "message": "Normal operation", "source": "jreast", "fetchedAt": "2026-12-14T21:49:30Z" }
  ]
}
```
`GET /v1/status/:line` → 200 single `LineStatus`, 404 for unknown line.
`POST /v1/devices` body `{ "apnsToken": "hex", "plans": [ { "planId","line","normalWakeAt": ISO8601 } ] }`
→ 204. Backend sends a silent APNs push (`content-available: 1`, payload
`{"shinkansleep":{"line":"tohoku","kind":"delayed","delayMinutes":25}}`) when a
registered line's status changes during the 2 hours before `normalWakeAt`.
`GET /healthz` → 200 `{ "ok": true }`.

Dates are ISO-8601 UTC. Line ids are the `ShinkansenLine` raw values.

### Data sources
- **JR East** (tohoku, yamagata, akita, joetsu, hokuriku, hokkaido-through): public status page
  `https://traininfo.jreast.co.jp/train_info/e/shinkansen.aspx` (HTML, categorical status,
  only reports delays ≥ 30 min, free text). Parse status + extract "N minutes" if present.
- **ODPT** (`api.odpt.org`, needs `ODPT_CONSUMER_KEY`): `odpt:TrainInformation` where available.
- **JR West** (sanyo, hokuriku west of Jōetsumyōkō): `trafficinfo.westjr.co.jp/api/v1/trafficinfo.json`.
- **JR Central** (tokaido; also sanyo and kyushu through trains): JSON under
  `traininfo.jr-central.co.jp/shinkansen/var/train_info/`, incl. every running train's delay.
- **JR Kyushu** (kyushu, nishiKyushu): `www.jrkyushu.co.jp/trains/info/data/IDS2Web.xml`.
- **JR Hokkaido** (hokkaido): `www3.jrhokkaido.co.jp/webunkou/json/senku/senku_24_en.json`.
  Details and merge rules: `backend/README.md`.
- **Mock** provider for demos/tests, driven by env `MOCK_STATUS` JSON.
Cache results 60 s. Never throw to the client: a failing provider yields `kind: "unknown"`.

## How the app keeps the alarm current
1. Plan saved → AlarmKit alarm scheduled at `normalWakeTime` (the fail-safe).
2. Updates arrive via (a) silent push from backend, (b) `BGAppRefreshTask` requested for
   T-90, T-45, T-20 min, (c) foreground refresh.
3. On update: `WakePlanner.decide` → if `wakeAt` differs from the scheduled alarm by ≥ 5 min
   and is later, cancel + reschedule AlarmKit alarm; post a quiet notification
   "Your Hayabusa is 25 min late — sleep 20 more min 😴". If it becomes on-time again before
   the new wake time, move the alarm back earlier (never later than `now + 1 min`).

## Design language
Cream background (#F7F3EA), Shinkansen white (#FFFFFF) with blue stripe (#1F4FA0) and
accent green (#00A68A, Tohoku/Hayabusa), warning amber, suspended red. Rounded, SF Rounded
type. Big friendly time display. The train is the mascot.

## AI features
Design, interfaces, file ownership and eval gates for the AI features (delay prediction, briefing,
Ask, ticket scan, disruption analyst, smart wake, crowd reports): [`AI.md`](AI.md). The product
rules above still win: AI output never moves an alarm later on its own.
