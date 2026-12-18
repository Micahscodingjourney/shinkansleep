# Wave 2: see the network (spec)

Status: approved by the owner 2026-12-18 ("okay proceed" after wave 1 shipped). Proposal page:
https://claude.ai/artifact/AJNtW1wBwT7odCAyc8Hvn2 (items I-N). Wave 1 spec: [`WAVE1.md`](WAVE1.md).
Contracts here (routes, JSON, type and file names) are binding; change them only in this file in
the same PR.

[`AI.md`](AI.md) §1 still holds: **only `WakePlanner.decide` moves an alarm later**. Everything in
wave 2 informs, or proposes an *earlier* alarm the user confirms. Unofficial signals (J) and risk
forecasts (K, L) never add sleep. Numbers come from code; personal data stays on device.

## 1. Workstreams, branches, ownership

Integration branch `claude/project-thread-8359ci`; each workstream pushes
`claude/project-thread-8359ci-<ws>` and opens a PR into it. One owner per file; in another file add
only a few lines at one spot marked `// Wave 2 (<ws>)`.

| ws | Items | Owns |
|---|---|---|
| `positions` | I backend + J | `backend/src/positions/*` (new), `backend/src/anomaly/*` (new), position wiring in `history/recorder.ts` + `services.ts` (marked), `backend/test/positions*`, `backend/test/anomaly*` |
| `networkui` | I + J on iOS | `Features/Network/*` (new: live line map, "your train is N stations away", unofficial-signal card), `Services/PositionsClient.swift`, `Core/NetworkModels.swift` |
| `risk` | K | `backend/src/risk/*` (new: JMA warnings, per-line wind/rain thresholds, quakes), `Core/RiskModels.swift`, `Features/Home/RiskCardView.swift`, `Services/RiskClient.swift` |
| `forecast` | L | `backend/src/ml/foundation/*` (new), `forecast/` Python job (new, repo root), `.github/workflows/foundation-forecast.yml` (new), commuter branch of `ml/routes.ts` (marked) |
| `seats` | M | `backend/src/seats/*` (new), `Core/SeatPlanner.swift`, `Features/Seats/*` |
| `evening` | N | `Core/EveningPlanner.swift`, `Core/LastTrain.swift`, `Features/Evening/*`, `backend/src/lasttrain/*` (new); `TrainPlan` gains one field (see §7) |
| `jp` | Wave 1 follow-ups | `Localizable.xcstrings`, `InfoPlist` strings, `Core/DelayCertificates.swift` |

Only `jp` edits `Localizable.xcstrings`. Others use English keys and list them in the PR; `jp` adds
Japanese for wave 1 now and wave 2 at integration. Swift is compiled only by CI (`macos-26`); keep
Core pure and tested (Swift Testing, like the rest of `ShinkansleepTests/`). Backend: vitest +
`npm run eval` green; no heavy npm deps (Render free tier, 512 MB).

ODPT (`api.odpt.org`, `api-public.odpt.org`) is reachable from Render (key `ODPT_CONSUMER_KEY` is
set) but **not** from the dev container: write parsers against hand-made fixtures that follow the
published ODPT v4 schema, and fail soft (empty result, never a thrown request) on anything else.

## 2. `positions`: train positions (I, backend) and early trouble detection (J)

- `backend/src/positions/odpt.ts`: poll `odpt:Train` for Tokyo Metro, Toei and JR East (the
  JR East Kanto train location dataset `jreast__r_train_location` / `odpt.Operator:JR-East` on the
  public centre; check its licence id `odpt-ptodcll` and document the result in `docs/API.md`).
  Map `odpt:fromStation`, `odpt:toStation`, `odpt:railDirection`, `odpt:delay` (seconds),
  `odpt:trainNumber`, `dc:date` to
  `TrainPosition { line, trainNumber, direction, fromStation, toStation|null, delaySec|null, observedAt }`.
  Implement the recorder's `PositionSource` so positions land in `train_positions`.
- `GET /v1/positions/:line` → `{ line, observedAt, trains: TrainPosition[], stations: string[] }`
  (stations in line order, ids matching the app's `StationCatalog` names; 404 `unsupported_line`
  for lines with no position feed; `source:"odpt"`). Cache 30 s.
- J `backend/src/anomaly/`: per line and direction, from consecutive position snapshots compute
  (a) trains stationary between the same two stations for longer than a robust threshold
  (median + k·MAD of historical dwell for that segment and hour, k tuned by backtest),
  (b) headway gaps (time since last train passed a station vs. the timetable-free running median),
  and fuse them with crowd reports (`reports/` reliability-weighted log-odds) into
  `P(disruption)` via a calibrated logistic combiner. Emit when P ≥ 0.7 and the official status
  is still normal.
  `GET /v1/anomalies/:line` → `{ line, generatedAt, signal: null | { p, kind:"stalled"|"gap",
  segment:{from,to}, sinceMin, evidence:[string], label:"unofficial" } }`.
  As built (positions PR): `TrainPosition.direction` is `"ascending" | "descending" | "unknown"` relative to
  the `stations` array (Yamanote: ascending = inner loop, Tokyo → Kanda → Ueno); `fromStation` is the
  station behind a running train, `toStation` the one ahead (null at a station). A stall at a station has
  `segment.from == segment.to`; a gap's `segment.to` is the station nobody reached and `segment.from` where
  the next train is. Push payload: the usual `{line, kind, delayMinutes}` plus `signal: {kind, p}`.
  Tests with synthetic snapshot sequences (a stall, a gap, normal dwell at a busy station).
- Silent push: when a signal fires for a line a registered device watches, use the existing push
  scheduler to wake devices (informational; the app never moves alarms on it).

## 3. `networkui`: live line map and unofficial-signal card (I, J on iOS)

- `Core/NetworkModels.swift`: Codable mirrors of the two JSON shapes above, plus pure
  `NetworkMap.layout(stations:trains:userStation:direction:) -> [MapSlot]` and
  `NetworkMap.stationsAway(...) -> Int?` ("your train is 2 stations away" for the next train
  towards the user's direction). Tests.
- `Services/PositionsClient.swift`: fetch on demand + every 30 s while visible; fail soft.
- `Features/Network/LineMapView.swift`: a horizontal, scrollable line diagram (line colour,
  station ticks, little Shinkansen/commuter train glyphs sliding between stations with the app's
  animations), the user's station highlighted, delays as badges. Reachable from the line status
  strip and plan card (marked insertions). Supports Dynamic Type and VoiceOver ("Train 1234,
  between Shinagawa and Oimachi, 3 minutes late").
- `Features/Network/UnofficialSignalCard.swift`: Home card when `/v1/anomalies` has a signal for a
  watched line: "Unofficial: trains haven't moved for 6 min near Kamata", clearly labelled, with
  "Not an official announcement" and the evidence lines.
- Journey Live Activity: add "N stations away" when known (marked insertion).

## 4. `risk`: weather and quake suspension risk (K)

- `backend/src/risk/jma.ts`: JMA warnings from the public bosai JSON
  (`https://www.jma.go.jp/bosai/warning/data/warning/<areaCode>.json`) for the prefectures the
  49 lines cross; parse wind/heavy-rain/snow/storm warnings and advisories. Fail soft.
- `backend/src/risk/quake.ts`: P2P地震情報 API (`https://api.p2pquake.net/v2/history?codes=551`)
  for recent quakes; a quake with max intensity ≥ 4 (shindo) in a prefectures the line crosses
  within the last 2 h flags "likely held for inspection". Not an early warning (EEW needs a
  licensed vendor; say so in docs).
- `backend/src/risk/thresholds.ts`: per-line operating rules from public operator practice
  (e.g. Keiyo Line slows at 20 m/s and stops at 25 m/s; Shinkansen rain/wind regulation), each
  with a source comment; wind gust and rain forecasts from the existing Open-Meteo client
  (`weather/openMeteo.ts`, JMA model where available; note commercial-use licence in docs).
- Model: logistic risk `P(suspension or ≥30 min delay in the next 12 h)` with features
  (max gust / threshold, rain rate / threshold, active warning level, quake flag, line exposure),
  coefficients fitted on our history when labels exist (`history/` + incidents), otherwise a
  documented prior; calibrated with Platt scaling; recalibrated by `ml/conformal.ts` coverage.
  `GET /v1/risk/:line?at=<ISO>` → `{ line, at, p, level:"low"|"medium"|"high", drivers:[{text,
  textJa}], warnings:[string], quake: null | {maxShindo, epicenter, at}, generatedAt }`.
  As built (additive): `source:"model"|"prior"`, `modelVersion`, `weather:{gustMaxMs, rainMaxMmH,
  snowMaxCmH, gustPeakAt}` (forecast maxima over the window, for the card's "gusts 22 m/s"); the window is
  the 12 h from `at` (`at` ∈ [now − 1 h, now + 72 h]); `maxShindo` is `"4"|"5-"|"5+"|"6-"|"6+"|"7"`;
  levels: medium ≥ 0.2, high ≥ 0.5. ACI is label-conditional (target: ≥ 90% of disruptions served at
  medium or above) and may only raise the served risk. Details: `docs/API.md`.
- iOS: `Core/RiskModels.swift`, `Services/RiskClient.swift`, `Features/Home/RiskCardView.swift`
  (night-before card when level ≥ medium for a plan's line: "High chance the Keiyo line is
  suspended by 07:00 (gusts 22 m/s). Leave earlier?" → earlier one-off wake through the existing
  confirm path). Tests for the pure parts.

## 5. `forecast`: forecasts for all 49 lines (L)

- A nightly GitHub Actions job (`.github/workflows/foundation-forecast.yml`, Python 3.11,
  CPU only) exports per-line delay series from `GET /v1/admin/history-export` (new admin route,
  ADMIN_TOKEN, compact CSV of 15-min bins: line, t, maxDelayMin, kind), runs a pretrained
  time-series foundation model zero-shot with weather covariates where supported
  (Chronos-Bolt small or TiRex via their pip packages; pick one, pin versions, cache weights),
  writes quantile forecasts for the next 36 h per line, and `POST`s them to
  `/v1/admin/foundation-forecast`. Skip cleanly when secrets are missing.
- Backend stores the latest forecast set (KV/Postgres), and `/v1/delay-distribution` uses it for
  commuter lines (`source:"model"`, `modelVersion:"foundation-<name>-<date>"`) when it beats the
  empirical prior on the rolling backtest (CRPS / Brier at 10 and 15 min, stored with the set);
  otherwise it keeps `empirical-v1`. Always pass through ACI recalibration.
- `/v1/forecast` for commuter lines may now return 200 with thresholds derived from the
  distribution (keep the 404 when neither model nor history exists).
- Tests: the selection gate, CSV export, ingestion validation (schema, horizon, monotone
  quantiles). The Python job has its own small pytest run in the workflow.

## 6. `seats`: sleep-seat planner (M)

- Backend `seats/`: ingest ODPT `odpt:PassengerSurvey` (yearly station counts) and
  `odpt:StationFacility` (platform car positions for exits, stairs, lifts, transfers) for Metro
  and Toei; fixtures by hand. Model `P(seat available | line, direction, car, boarding station,
  hour, weekday type)` as a hierarchical Bayesian (Beta-Binomial) model: prior from passenger
  survey flow and line-level load curves, pooled by car position, updated by crowd reports
  ("got a seat"/"standing", new report kind in `reports/`). Shinkansen: non-reserved cars only
  (Tokaido/Sanyo cars 1-3 on Nozomi/Hikari), prior from time of day and season.
  `GET /v1/seats?line=&from=&to=&at=` → `{ cars:[{ car, pSeat, nearExit:bool, note }],
  best:{car, pSeat, reason}, exitCar:{car, exitName}|null, source }`.
- iOS: `Core/SeatPlanner.swift` (pure chooser: trade seat odds against exit nearness, the user's
  "sleep" vs "fast exit" preference), `Features/Seats/SeatCardView.swift` on the plan card and
  in the decision card ("Car 3: 60% chance of a seat, stops by the Karasuma exit"), and a
  one-tap "got a seat / standing" report after the ride. Tests.

## 7. `evening`: last-train guardian and evening mode (N)

- `TrainPlan` gains `kind: PlanKind = .morning` (`.morning | .evening`), decoding with default.
  Evening plans never create AlarmKit wake alarms; they create "leave now" notifications.
- `backend/src/lasttrain/`: `GET /v1/last-train?from=<station>&to=<station>&at=<ISO>` using ODPT
  `odpt:StationTimetable` / `odpt:TrainTimetable` (Metro, Toei, JR East where published) and our
  `LineSuggester`-compatible station ids; returns the real last connection chain
  `{ legs:[{line, from, to, departs, arrives}], leaveBy, source, live:{delayed:bool, note} }`,
  adjusted for live delays (a delayed earlier leg can lose the connection). Fixtures by hand;
  fail soft (404 `no_timetable`; 404 `no_connection` once the last train has left). The response
  also carries `from`, `to`, `serviceDate`, `generatedAt`, per-leg `trainNumber`/`delayMin` and
  `live.lostConnection`/`live.scheduledLeaveBy` (docs/API.md).
- iOS `Core/LastTrain.swift` + `Core/EveningPlanner.swift` (pure: when to nudge, taking walking
  time and live delays into account), `Features/Evening/*` (evening plan editor section, a
  "Last train tonight 23:41, leave by 23:20" card from 21:00, geofence nudge via the existing
  `LocationService` when allowed). Tests.

## 8. `jp`: wave 1 follow-ups

- Japanese for every wave 1 key listed in PRs #39, #40, #42 (and the in-code Japanese of
  `DecisionAdvisor` stays). Use natural, short Japanese; keep format specifiers aligned.
- Verify the delay-certificate URLs on operator hosts the dev container can reach
  (`traininfo.jreast.co.jp`, `traininfo.jr-central.co.jp`, `trafficinfo.westjr.co.jp`,
  `www.jrkyushu.co.jp`, `www3.jrhokkaido.co.jp`, `www.tokyu.co.jp`, `www.keikyu.co.jp`,
  `unkou.keikyu.co.jp`, `www.sotetsu.co.jp`, `www.mm21railway.co.jp`): fetch with Node
  (`NODE_USE_ENV_PROXY=1`, UA `Shinkansleep/0.1 (status checker)`), find the real certificate page,
  update `Core/DelayCertificates.swift` and its tests; list unverifiable ones in the PR.
- At integration, add Japanese for all wave 2 keys.

## 9. Done means

All workstream PRs green and merged into the integration branch, integration PR to `main` green and
merged (owner said to merge what is ready), `docs/AI.md` §0 rows for J, K, L, M, `docs/API.md`
updated.
