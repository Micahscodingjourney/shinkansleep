# Wave 1: the odds engine (spec)

Status: approved by the owner 2026-12-17 ("Wave 1 + fix-first list"). Proposal page:
https://claude.ai/artifact/AJNtW1wBwT7odCAyc8Hvn2. This file is the contract the workstream
agents code from. Names, signatures, routes and file paths here are contracts: change them only
in this file, in the same PR.

The principles of [`AI.md`](AI.md) §1 still hold, above all: **nothing but `WakePlanner.decide`
moves an alarm later**; AI and odds only inform, or propose an *earlier* alarm the user confirms;
numbers come from code; personal data stays on device.

## 1. Workstreams, branches and file ownership

Integration branch: `claude/project-thread-8359ci`. Each workstream branches from it, pushes
`claude/project-thread-8359ci-<ws>`, and opens a PR **into the integration branch**. The integration
PR to `main` comes last. Small commits; CI must be green.

| ws | Features | Owns (may create/edit) | Touch only with a minimal insertion |
|---|---|---|---|
| `trips` | A (multi-leg + odds on device), fix-first F1-F3, merge branch `er4mpo` | `Core/Models.swift` (TrainPlan), `Core/WakePlanner.swift` (holidays only), `Core/JapanHolidays.swift`, `Core/TripOdds.swift`, `Features/AlarmEditor/*`, `Services/DelayAPIClient*.swift` (distribution fetch), `Services/DistributionStore.swift` | `Services/RefreshCoordinator.swift` (fetch distributions), `HomeView.swift` |
| `backend` | D, F, H, server half of A, merge branch `zaysu7` | everything under `backend/`, `docs/API.md`, `.github/workflows/history-cron.yml` | — |
| `decide` | B (decision card), C (self-replanning Live Activity) | `Core/DecisionAdvisor.swift`, `Features/Home/DecisionCardView.swift`, `Services/JourneyActivityController.swift`, `Shared/JourneyActivityAttributes.swift`, `ios/ShinkansleepWidgets/*Journey*` | `RefreshCoordinator.swift`, `HomeView.swift`, `NotificationService.swift` |
| `nap` | E (nap alarm before your stop) | `Core/ArrivalHMM.swift`, `Core/NapPlanner.swift`, `Core/LineStops.swift`, `Services/NapAlarmService.swift`, `Features/Nap/*`, `ios/ShinkansleepWatch/*Nap*` | `AppServices.swift`, `HomeView.swift`, `project.yml` (Info.plist motion usage string) |
| `polish` | G (delay certificate kit), fix-first F4-F8 | `Core/DelayCertificates.swift`, `Features/Certificate/*`, `Resources/*.xcstrings`, `Features/Settings/*`, `Intelligence/UI/*` (strings only), `Services/BackgroundRefresh.swift`, `Theme.swift` (JP names) | `HomeView.swift` (toolbar), `LiveCards.swift` (JP names) |

Rules: one owner per file. In a file you don't own, add at most a few lines at one clearly
marked spot (`// Wave 1 (<ws>)`) so merges stay trivial. Only `polish` edits
`Localizable.xcstrings`; other workstreams use `String(localized:)`/`Text("…")` with English keys
and list their new keys in their PR description, and the QA pass adds the Japanese.
Swift cannot be built on the Linux dev container: CI (`macos-26`) is the compiler. Keep Core pure
and covered by XCTest in `ios/ShinkansleepTests/`; backend changes need vitest + `npm run eval`.

## 2. Shared contract: `Core/ConnectionOdds.swift` (already on the integration branch)

- `DelayDistribution`: six fixed bins `[0,5) [5,10) [10,15) [15,30) [30,60) [60,∞ or suspended)`
  with `probabilities`, `source` (`live|model|prior|fallback`), optional `coverage`.
  `known(line:delayMinutes:)` for a confirmed live delay, `fallback(line:)` when nothing is known.
- `OddsLeg { line, scheduledDeparture, scheduledArrival, delay, minTransferMinutes }`.
- `ConnectionOdds.compute(legs:deadline:) -> JourneyOdds { pOnTime, legs:[LegOdds], weakestLeg,
  expectedArrivalDelayMinutes }`. Legs independent in wave 1. `trips` owns tests for it
  (`ConnectionOddsTests.swift`) and may fix bugs in it; the signatures stay. A `known` distribution
  also carries `exactMinutes`, so a confirmed +25 is not treated as the [15,30) midpoint (22).

## 3. `trips`: multi-leg trips (A) and plan fixes (F1-F3)

- `TrainPlan` gains, all decoding with defaults so old plans load:
  - `transfers: [PlanLeg] = []` — legs after the first. The first leg stays `line` /
    `departureStation` / `departureTime` so `WakePlanner` and the backend payload don't change.
  - `PlanLeg: Codable, Sendable, Equatable, Hashable { var line: ShinkansenLine; var fromStation: String;
    var departureTime: DateComponents; var rideMinutes: Int; var minTransferMinutes: Int = 4 }`.
  - `firstLegRideMinutes: Int? = nil`, `arriveBy: DateComponents? = nil`.
  - `skipHolidays: Bool = true`.
- `Core/TripOdds.swift`: `TripOdds.legs(for plan:, on day:, distributions:[ShinkansenLine: DelayDistribution], statuses:[ShinkansenLine: LineStatus], calendar:) -> [OddsLeg]`
  and `TripOdds.odds(...) -> JourneyOdds?` (nil for single-leg plans without `arriveBy`). A
  confirmed live delay beats a forecast distribution (`DelayDistribution.known`).
- `WakePlanner` multi-leg rule: **only the first leg can move the alarm later** (unchanged
  `decide`). Later legs are information for `decide`(B/C) only.
- F1 Japanese public holidays: `Core/JapanHolidays.swift` (port `backend/src/ml/calendar.ts`,
  2026-2030 plus the computed rules; substitute holidays and 国民の休日). `nextOccurrence` skips
  holidays when `plan.skipHolidays` and the plan repeats. Tests.
- F2 No silent default line: a new plan has no line until the user picks one (or the
  suggestion picks it); Save is disabled until then. Merge branch `claude/project-thread-er4mpo`
  ("Require a destination before a trip can be saved") first and build on it.
- F3 Wake time from departure: the editor derives wake = departure − prep (user can still
  override); label optional, auto "Shinagawa → Kyoto". Target: first alarm in ≤ 5 taps after
  picking stations.
- Editor UI to add/remove transfer legs (station + line suggestion reused per leg, departure
  time, ride minutes, transfer minutes) and an optional "arrive by".
- `Services/DistributionStore.swift` (`@MainActor @Observable`): fetches
  `GET /v1/delay-distribution?line=&at=` for every leg of enabled plans during the normal refresh,
  caches 30 min, exposes `distribution(for:at:) -> DelayDistribution` (fallback when missing)
  and `distributions(for: plan, on: day, calendar:)` keyed by line, ready for `TripOdds.odds`.

## 4. `backend`: distributions, clearance guarantees, recalibration, logger (A-server, D, F, H)

- `GET /v1/delay-distribution?line=<id>&at=<ISO>` for **all 49 lines** →
  `{ line, at, bins:[0,5,10,15,30,60], probabilities:[6], source:"live"|"model"|"prior",
     coverage:number|null, modelVersion, generatedAt }`.
  Shinkansen: from the ordinal forecast thresholds (10/15/30) split into bins with a documented
  within-class shape. Commuter lines: empirical prior from history (line × hour × weekday type,
  Beta/Dirichlet smoothed toward a network prior) until `L` (wave 2). If the line is delayed now
  and `at` is within 60 min, condition on the live delay. Unknown line → 404 `unsupported_line`.
- F `backend/src/ml/conformal.ts`: Adaptive Conformal Inference (Gibbs & Candès 2021) tracking
  coverage of the distribution's 90% upper quantile per line family, updated on each new
  observation from history; widens/narrows the upper tail. `/v1/admin/model` reports rolling
  coverage; `npm run eval` gains a coverage check on the backtest.
- D Clearance with a guarantee: in `ai/survival.ts` add a conformalized survival interval
  (split-conformal on censored durations, e.g. Candès-Lei-Ren 2023 / two-sided conformalized
  survival) conditioned on cause × line family × hour band, with KM as the fallback when n is small.
  `/v1/disruptions/:line` adds `clearance: { lowAt, highAt, lowMin, highMin, coverage:0.9,
  method:"conformal"|"km", n }`. Lift the Shinkansen-only filter for incidents so commuter lines
  get the analyst and clearance (keep the 404 for the ordinal forecast).
- H History logger: record all 49 lines every pass and allow `HISTORY_INTERVAL_MS=60000`; make
  sure ODPT lines are included; add a `positions` table hook (empty implementation is fine) for
  wave 2. Postgres and KV paths both.
- Merge branch `claude/project-thread-zaysu7` (rate limits, body limit, security headers,
  device cap) first, resolving conflicts in favour of current main behaviour + the hardening.
- Update `docs/API.md`.

## 5. `decide`: decision card (B) and self-replanning Live Activity (C)

- `Core/DecisionAdvisor.swift` (pure): input = plan, `JourneyOdds` for the current plan and for
  up to two alternatives (`leave N min earlier` and `take the next train` built by shifting leg
  times), user's lateness weight (0...1, Settings, default 0.7). Output
  `[DecisionOption { kind: .stay | .leaveEarlier(minutes) | .laterTrain(minutes), pOnTime,
  expectedLateMinutes, why: String }]` ranked by expected utility
  `U = −w·P(late)·latePenalty − (1−w)·waitMinutes`. `why` is built from facts (no model text).
- `Features/Home/DecisionCardView.swift`: shows when a plan has legs or `arriveBy` and something
  is not "all clear" (pOnTime < 0.9 or any live delay on any leg). "Leave earlier" proposes an
  earlier one-off alarm through the existing confirm path (`ProposedAction` / one-off wake);
  never later.
- C: on each refresh (foreground, BGAppRefresh, silent push) recompute odds; when pOnTime drops
  below 0.8 or crosses a 10-point band, update the Journey Live Activity
  (`JourneyActivityAttributes.ContentState` gains `pOnTime: Double?`, `weakestLegLine: String?`,
  `suggestion: String?`) and post one local notification per band change (rate-limited, quiet
  before the normal wake time unless the alarm is about to ring).
- Integration seam (added by `decide`): `DecisionAdvisor.swift` depends only on
  `ConnectionOdds.swift`. Plans become legs through
  `protocol JourneyOddsProviding { func journey(for plan: TrainPlan, occurrence: Date, statuses: [ShinkansenLine: LineStatus], distributions: [ShinkansenLine: DelayDistribution], defaultRideMinutes: Int, now: Date, calendar: Calendar) -> OddsJourney? }`
  (`OddsJourney { legs: [OddsLeg], deadline: Date? }`). The default `SingleLegOddsProvider`
  uses the plan's first leg + live `LineStatus` (`known` / forecast / `fallback`) and no
  deadline. The integrator sets `JourneyOddsMonitor.shared.provider` to a `TripOdds`-backed
  provider (`TripOdds.legs(...)`, deadline = `plan.arriveBy`) and
  `JourneyOddsMonitor.shared.distributions` to the `DistributionStore` snapshot.
  `JourneyOddsMonitor` (in `Services/JourneyActivityController.swift`) runs after every
  `RefreshCoordinator` pass. Lateness weight: UserDefaults `settings.decide.latenessWeight`.

## 6. `nap`: nap alarm before your stop (E)

- User flow: on a train, "Nap until Kyoto" → pick destination and margin (default 5 min) → the
  app sets an AlarmKit one-off alarm and keeps updating it as the ETA changes; Watch taps first.
- `Core/LineStops.swift`: ordered stops with cumulative scheduled minutes for the 10 Shinkansen
  lines (and Yamanote/Chuo Rapid/Tokaido Line as examples), from public timetables.
- `Core/ArrivalHMM.swift` (pure): HMM with states `cruising, braking, stopped, accelerating`
  over Core Motion features (accel magnitude variance, longitudinal jerk) and, when available,
  GNSS speed; forward filter counts stops passed and estimates the current segment.
- `Core/NapPlanner.swift` (pure): ETA = scheduled remaining + live delay; alarm time = ETA −
  margin − conformal pad, where the pad is an adaptive conformal quantile of past ETA errors
  (start 3 min, target 99% "early enough"). Never later than the scheduled arrival − margin +
  confirmed delay. Unit tests with synthetic motion traces (tunnel = no GPS).
- `Services/NapAlarmService.swift`: CMMotionManager (device motion), CLLocation when allowed,
  AlarmKit scheduling, background via a Live Activity. `NSMotionUsageDescription` in project.yml.

## 7. `polish`: delay certificate kit (G) and fix-first F4-F8

- G `Core/DelayCertificates.swift`: table operator → certificate page URL (JR East, JR Central,
  JR West, JR Kyushu, JR Hokkaido, Tokyo Metro, Toei, Tokyu, Keikyu, Sotetsu, Minatomirai,
  Yokohama Municipal); `Features/Certificate/CertificateSheet.swift`: lists the certificate links
  for every line in the user's plan that was delayed today, plus an "I'm late" message
  (deterministic bilingual template with slot-filled times; optional Foundation Models polish of
  wording only, checked by the existing number-consistency checker) with ShareLink.
- F4 Bedtime confidence line: before the user's bedtime (or at the last refresh before the
  normal wake), show "Checked 22:40 ✓" / "Couldn't reach the server, the alarm stays 06:00"
  in Home and the Lock Screen widget; warm the backend with a 25 s timeout fetch before the
  critical refresh so Render cold starts don't fail.
- F5 Full Japanese: move the ~74 literal strings into `Localizable.xcstrings` with Japanese, use
  `japaneseName` for line names in ja, localize `LineSuggester` reasons.
- F6 Demo delay toggle only in DEBUG builds (or at the bottom under "Developer").
- F7 Discoverable Settings: labelled toolbar/menu, visible edit/delete on plan cards.
- F8 Dynamic Type pass for the split-flap board and line chips.

## 8. Done means

- All PRs green in CI, merged into the integration branch; integration PR to `main` with
  screenshots from the Screenshots workflow.
- `docs/AI.md` §0 table gains rows for odds, clearance guarantee, nap alarm.
