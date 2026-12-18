# Shinkansleep backend API

Base URL: configurable in the app; default `http://localhost:8787`.
All dates are ISO-8601 UTC. All responses are JSON. CORS is enabled for all origins.
Line ids are the `ShinkansenLine` raw values (`LINES` in backend/src/types.ts):

- Shinkansen: `tokaido, sanyo, kyushu, tohoku, yamagata, akita, joetsu, hokuriku, hokkaido, nishiKyushu`
- JR East Tokyo area: `yamanote, keihinTohoku, saikyo, shonanShinjuku, uenoTokyo, tokaidoLine, yokosuka,
  chuoRapid, chuoSobuLocal, sobuRapid, keiyo, musashino, nambu, yokohamaLine, jobanRapid, jobanLocal,
  utsunomiya, takasaki, tokyoMonorail` (`tokaidoLine` is the commuter Tōkaidō Line, not the Shinkansen)
- Tokyo subway: `metroGinza, metroMarunouchi, metroHibiya, metroTozai, metroChiyoda, metroYurakucho,
  metroHanzomon, metroNamboku, metroFukutoshin, toeiAsakusa, toeiMita, toeiShinjuku, toeiOedo`
- Yokohama ↔ Tokyo private lines: `tokyuToyoko, tokyuMeguro, tokyuDenEnToshi, keikyuMain, minatomirai,
  sotetsuMain, yokohamaBlue`

Clients must skip line ids they don't know (new lines get added). The ordinal forecast
(`/v1/forecast`) and crowd fusion (`/v1/crowd/:line`) cover the Shinkansen; since wave 2 `/v1/forecast`
also answers for a commuter line that has a foundation forecast or history (else `404
{"error":"unsupported_line"}`, as crowd fusion always does for commuter lines). Delay distributions (`/v1/delay-distribution`), disruption
analysis and clearance intervals (`/v1/disruptions/:line`) and the history cover all 49 lines.
(`/v1/forecast`) and crowd fusion (`/v1/crowd/:line`) cover the Shinkansen only; a commuter line there
gets `404 {"error":"unsupported_line"}`. Delay distributions (`/v1/delay-distribution`), disruption
analysis and clearance intervals (`/v1/disruptions/:line`), suspension risk (`/v1/risk/:line`) and the
history cover all 49 lines.

## `LineStatus`

| Field | Type | Notes |
|---|---|---|
| `line` | string | line id |
| `kind` | `"normal" \| "delayed" \| "suspended" \| "notice" \| "unknown"` | `notice` = operator message that is neither a delay nor a suspension (e.g. fewer cars) |
| `delayMinutes` | int \| null | best estimate (largest number in the operator text); `null` when the source gives none. JR East only reports delays ≥ 30 min. |
| `message` | string \| null | operator text (English when available) or an explanation for `unknown` |
| `source` | string | `jrwest`, `jrcentral`, `jrkyushu`, `jrhokkaido`, `jreast`, `jreast-kanto`, `tokyu`, `keikyu`, `sotetsu`, `minatomirai`, `odpt`, `odpt-public`, `mock`, or `none` |
| `fetchedAt` | string | when the backend fetched the source data. May be up to 10 min old if the source is briefly failing; the app must treat data older than 10 min as stale. |

`unknown` means "do not shift the alarm" (no feed for this line, source failing, or ambiguous).

## `GET /v1/status`

All lines, always every id above. Cached server-side for 60 s.

```bash
curl http://localhost:8787/v1/status
```
```json
{
  "generatedAt": "2026-12-14T21:50:00.000Z",
  "lines": [
    { "line": "tokaido", "kind": "normal", "delayMinutes": null,
      "message": "Operating normally. 70 trains running; typical delay 0 min, longest 3 min",
      "source": "jrcentral", "fetchedAt": "2026-12-14T21:49:30.000Z" },
    { "line": "tohoku", "kind": "normal", "delayMinutes": null,
      "message": "Normal operation", "source": "jreast", "fetchedAt": "2026-12-14T21:49:30.000Z" },
    { "line": "yamagata", "kind": "delayed", "delayMinutes": 40,
      "message": "Delay Due to snow, some trains between Fukushima and Shinjo are delayed by up to 40 minutes.",
      "source": "jreast", "fetchedAt": "2026-12-14T21:49:30.000Z" },
    { "line": "akita", "kind": "suspended", "delayMinutes": null,
      "message": "Service suspended Due to strong winds, operations between Omagari and Akita have been suspended. Resumption is expected around 9:00.",
      "source": "jreast", "fetchedAt": "2026-12-14T21:49:30.000Z" }
  ]
}
```
(truncated to four lines for brevity)

## `GET /v1/status/:line`

```bash
curl http://localhost:8787/v1/status/tohoku
```
```json
{ "line": "tohoku", "kind": "delayed", "delayMinutes": 25, "message": "Snow near Sendai",
  "source": "jreast", "fetchedAt": "2026-12-14T21:49:30.000Z" }
```
Unknown line → `404 {"error":"unknown_line","validLines":[…]}`.
A failing upstream never produces a 5xx: you get `200` with `kind: "unknown"`.

## `POST /v1/devices`

Registers (or replaces) a device's push registration. The `plans` list is authoritative:
send the full list every time; send `[]` to unregister.

```bash
curl -X POST http://localhost:8787/v1/devices \
  -H 'Content-Type: application/json' \
  -d '{
    "apnsToken": "8f3c…e1a0",
    "plans": [
      { "planId": "6C1E0F4B-2B7A-4C8E-9C6F-1D2E3F4A5B6C", "line": "tohoku",
        "normalWakeAt": "2026-12-15T21:30:00Z" }
    ]
  }'
```
→ `204 No Content`.

Validation: `apnsToken` hex (32–200 chars, case-insensitive); ≤ 50 plans; `line` must be a
valid id; `normalWakeAt` ISO-8601 with `Z` or offset. Errors → `400`:
```json
{ "error": "invalid_body", "issues": [ { "path": "plans.0.line", "message": "Invalid option: …" } ] }
```
Registrations are kept in memory (lost on server restart) — the app should re-register on
launch and whenever plans or the next wake time change. Plans more than 1 h past
`normalWakeAt` are pruned.

### Silent push

Every 60 s, for each registered plan whose `normalWakeAt` is within the next 2 hours, the
backend compares the line's `kind`/`delayMinutes` with what it last pushed to that device and,
if it changed, sends a background push (`apns-push-type: background`, priority 5):
```json
{ "aps": { "content-available": 1 },
  "shinkansleep": { "line": "tohoku", "kind": "delayed", "delayMinutes": 25 } }
```
- Initial assumption is `normal`, so a line already delayed when the window opens triggers a push.
- Recovery to `normal` is pushed (so the app can move the alarm back).
- `unknown` is pushed only after a non-normal state was pushed (so the app falls back to the normal
  time); otherwise it is silent.
- At most one push per device + line per change, even with several plans on that line.
iOS may throttle or drop background pushes, so the app must keep its BG refresh as well.

### Optional `crowd` field

When crowd reports are enabled (always, on the server) and a line has reports from the last
30 min, its `LineStatus` in `/v1/status` and `/v1/status/:line` also carries an informational
`crowd` object (Swift `Codable` ignores it unless the model declares it):
```json
"crowd": { "total": 3, "counts": { "not_moving": 2, "slow": 1, "crowded": 0, "resumed": 0 },
           "evidence": 0.52, "level": "moderate", "lastReportAt": "2026-12-15T06:28:10.000Z" }
```
**Official data always wins for the alarm**: `kind`/`delayMinutes` never change because of crowd
reports. Lines without recent reports have no `crowd` key. If the report store is slow (>1.5 s)
or failing, the field is simply omitted.

## Crowd reports

### `POST /v1/reports`

```bash
curl -X POST http://localhost:8787/v1/reports -H 'Content-Type: application/json' \
  -d '{"line":"tohoku","kind":"not_moving","station":"Sendai","deviceId":"6F1D2C3B-0A4E-4F5A-9B8C-1D2E3F4A5B6C"}'
```
| Field | Type | Notes |
|---|---|---|
| `line` | string | line id |
| `kind` | `"not_moving" \| "slow" \| "crowded" \| "resumed"` | |
| `station` | string? | free text, trimmed, 1–60 chars |
| `deviceId` | string | opaque UUID generated by the app (e.g. `identifierForVendor` or a random UUID kept in the keychain). Only a salted SHA-256 hash is stored. |

→ `201 {"id":"…","receivedAt":"…","line":"tohoku","kind":"not_moving","station":"Sendai"}`

Errors: `400 invalid_json | invalid_body` (with `issues`), `409 {"error":"duplicate","retryAfterSec":n}`
when the same device reported the same line + kind in the last 10 min, `429
{"error":"rate_limited","retryAfterSec":n}` (per device: burst 5 then 1 per 2 min; per client IP:
burst 30 then 1 per 20 s). 409/429 carry `Retry-After`. `503 reports_unavailable` if storage fails.

Seat reports (wave 2): `kind: "seat" | "standing"` ("got a seat" / "stood") after a ride go to the seat
model (`GET /v1/seats`), not to the disruption summaries below. Extra fields: `station` (boarding
station, **required**), `to` (destination, gives the direction), `car` (1–20), `at` (ride start, ISO
8601; ignored when older than 12 h or in the future). Same `201` body. Limits: one per device and line
per 30 min (`409 duplicate`), per device burst 4 then 1 per 10 min, per IP burst 30 then 1 per 20 s.
Only decayed counts per (line, direction, station, car, JST hour, day type) are kept, no raw reports.

### `GET /v1/reports/summary?line=`

Last-30-min summary. With `line`: one object; without: `{ "generatedAt": "…", "lines": [ … all ten … ] }`.
```json
{ "line": "tohoku", "windowMinutes": 30, "halfLifeMinutes": 10, "total": 3,
  "counts":   { "not_moving": 2, "slow": 1, "crowded": 0, "resumed": 0 },
  "weighted": { "not_moving": 1.5, "slow": 0.25, "crowded": 0, "resumed": 0 },
  "evidence": 0.423, "level": "weak", "lastReportAt": "2026-12-15T06:30:00.000Z" }
```
- Only the latest report per (device, kind) counts.
- Each report weighs `w = 2^(−age_min / 10)`; `weighted` is Σw per kind.
- `net = Σ w · {not_moving: 1, slow: 0.6, crowded: 0.2, resumed: −1}`;
  `evidence = 1 − exp(−max(0, net) / 3)`; `level`: `none` < 0.2 ≤ `weak` < 0.5 ≤ `moderate` < 0.8 ≤ `strong`.

## Delay history

Recorded every 5 min (see backend/README.md, *Delay history*). All four endpoints take the same
query parameters and return rows oldest first:

| Param | Default | Notes |
|---|---|---|
| `line` | all | line id. For weather: points whose `lines` include it. |
| `from` | `to` − 24 h | ISO-8601 date-time with `Z`/offset, or a date (`2026-12-01` = midnight UTC). Inclusive. |
| `to` | now | Exclusive. `to − from` must be > 0 and ≤ 31 days. |
| `limit` | 1000 | 1–5000 |

```json
{ "from": "…", "to": "…", "line": "tohoku", "limit": 1000, "count": 2, "truncated": false,
  "storage": "postgres", "observations": [ … ] }
```
`truncated: true` means `count == limit`: page by passing the last row's `observedAt` as the next
`from` (rows sharing that instant may repeat). `storage` is `postgres`, `file` or `memory` (memory
loses data on restart). Errors: `400 invalid_query` (with `issues`) / `invalid_range`; `503
history_unavailable` when the database fails.

### `GET /v1/history/lines` — `LineObservation`
```json
{ "observedAt": "2026-12-15T06:05:00.000Z", "line": "tohoku", "kind": "delayed", "delayMinutes": 25,
  "source": "jreast", "message": "Snow near Sendai", "fetchedAt": "2026-12-15T06:04:31.000Z", "reason": "change" }
```
All 49 lines are stored on every recorder pass: `"reason": "change"` when kind/delay/source/message
changed (numbers inside the message ignored), else `"heartbeat"`. With `HISTORY_LINE_HEARTBEAT_MS` > 0
unchanged lines are only re-stored after that long.

### `GET /v1/history/trains` — `TrainObservation` (JR Central data: Tōkaidō, Sanyō, Kyūshū)
```json
{ "observedAt": "…", "serviceDate": "2026-12-15", "line": "tokaido", "operator": "jrcentral",
  "trainType": "6", "trainName": "Nozomi", "trainNumber": "76", "direction": "up", "delayMinutes": 0,
  "stationId": "2", "stationName": "Shinagawa", "position": "at", "reason": "change" }
```
`direction`: `up` = towards Tokyo, `down` = away. `position`: `at` the station or `between` it and
the next. A run is identified by (`serviceDate`, `direction`, `trainType`, `trainNumber`). Stored on
first sighting, delay or line change, and every 30 min while unchanged.

### `GET /v1/history/weather` — `WeatherObservation`
```json
{ "observedAt": "…", "location": "niigata", "latitude": 37.912, "longitude": 139.061, "lines": ["joetsu"],
  "weatherTime": "2026-12-15T06:00:00.000Z", "temperatureC": -1.2, "precipitationMm": 0.4, "snowfallCm": 0.28,
  "windSpeedKmh": 18.0, "windGustsKmh": 41.4, "weatherCode": 73, "missing": false, "reason": "change" }
```
Open-Meteo (CC BY 4.0) current conditions, 15-min resolution. `missing: true` (all values `null`)
when the fetch failed.

### `GET /v1/history/notices` — `NoticeObservation`
```json
{ "observedAt": "…", "line": "akita", "source": "jreast", "kind": "suspended", "delayMinutes": null,
  "message": "Due to strong winds, operations between Omagari and Akita have been suspended." }
```
Each distinct operator text once (first time seen).

### `GET /v1/history/export?from=&to=&types=`

NDJSON for model training. `Authorization: Bearer <HISTORY_EXPORT_TOKEN>`; `404` when the server
has no token configured, `401` on a missing/wrong token. Range defaults to the last 7 days, max 366
days. `types` = comma list of `line,train,weather,notice,report` (default all). One JSON object per
line, the row fields plus `type`; all `line` rows first, then `train`, `weather`, `notice`,
`report` (each in time order). If storage fails mid-stream the last line is
`{"type":"error","error":"export_incomplete"}`.
```bash
curl -H "Authorization: Bearer $HISTORY_EXPORT_TOKEN" \
  "https://shinkansleep.onrender.com/v1/history/export?from=2026-12-01&to=2026-12-15" > history.ndjson
```
```
{"type":"line","observedAt":"…","line":"tokaido","kind":"normal",…}
{"type":"report","id":"…","receivedAt":"…","line":"tohoku","kind":"slow","station":null,"deviceHash":"…"}
```

## Delay forecast and AI endpoints

Design and evaluation: `docs/AI.md` sections 3, 7 and 9. All responses are bilingual where they carry
text. Every endpoint degrades instead of failing: no trained model → the heuristic prior; no
`ANTHROPIC_API_KEY` or any model/validation failure → the rule-based analyst.

### `GET /v1/forecast?line=&departure=`

Calibrated probabilities that trains on `line` around `departure` (ISO 8601 with offset, from 10 min
ago to 36 h ahead) are delayed by at least 10, 15 and 30 minutes (30 also covers suspension).
`400 invalid_query` / `400 invalid_range` otherwise. `Cache-Control: public, max-age=60`.
```json
{ "line": "tohoku", "departureAt": "2026-12-15T23:30:00.000Z", "generatedAt": "2026-12-15T22:00:00.000Z",
  "horizonMinutes": 90,
  "thresholds": [
    { "minutes": 10, "p": 0.11, "interval": [0, 0.26], "observable": false },
    { "minutes": 15, "p": 0.07, "interval": [0, 0.19], "observable": false },
    { "minutes": 30, "p": 0.03, "interval": [0, 0.11], "observable": true } ],
  "drivers": [ { "feature": "winter_snow_belt", "direction": "up",
                 "text": "Winter on a snow-belt line.", "textJa": "冬の豪雪地帯を走る路線です。" } ],
  "source": "prior", "modelVersion": "prior-v1", "trainedThrough": null }
```
- `p` is non-increasing across thresholds. `interval` is the Venn-Abers interval (model) or a
  pseudo-count interval (prior): show it as uncertainty, not as a promise.
- `observable: false`: the line's operator (JR East, JR Hokkaido) only reports 30+ minute delays, so
  the 10/15 values cannot be checked against what riders will see; clients should show only 30.
- `source: "prior"` means no model has passed the ship gate yet: the UI must show words only
  ("higher chance than usual"), not percentages. `source: "model"` → percentages are allowed.
- `drivers`: at most 3, the largest contributions relative to an average departure.
- Commuter lines (wave 2): `200` when the line has a foundation forecast covering `departure` or any history,
  else `404 unsupported_line`. The thresholds are P(≥ 10/15/30) of the served `/v1/delay-distribution`
  (foundation model where it passed the backtest gate, else the empirical prior; ACI-recalibrated);
  `observable: false` for 10 (commuter operators report from about 15 min); `interval` is a Wilson interval;
  `drivers` is empty; `source: "model"` with `modelVersion: "foundation-…"` or `source: "prior"` with
  `empirical-v1` (`+live` when conditioned on a live delay); `trainedThrough` is the forecast's issue time or
  the prior's data end.

### `GET /v1/delay-distribution?line=&at=`

Wave 1 odds engine input (`DelayDistribution` in `ios/Shinkansleep/Core/ConnectionOdds.swift`): the
probability that the worst delay of trains on `line` in the window [`at` − 5 min, `at` + 30 min] falls in
each of six fixed bins. **All 49 lines.** `at` is ISO 8601 with offset, from 60 min ago to 8 days ahead
(default: now). `404 {"error":"unsupported_line","supportedLines":[…49 ids]}` for an unknown line,
`400 invalid_query` / `400 invalid_range` otherwise, `503 distribution_unavailable` on an internal
error. `Cache-Control: public, max-age=60`.
```json
{ "line": "tokaido", "at": "2026-12-16T09:30:00.000Z", "bins": [0, 5, 10, 15, 30, 60],
  "probabilities": [0.923, 0.027, 0.02, 0.02, 0, 0.01],
  "source": "prior", "coverage": null, "modelVersion": "prior-v1",
  "generatedAt": "2026-12-15T22:00:00.000Z" }
```
- `bins` are the lower edges: `[0,5) [5,10) [10,15) [15,30) [30,60) [60,∞ or suspended)`.
  `probabilities` has six entries, rounded to 1e-4, summing to exactly 1.
- Shinkansen: the ordinal forecast's P(≥10), P(≥15), P(≥30) (`/v1/forecast`, trained model or prior) are
  kept exactly; the within-class split ([0,5) vs [5,10), [30,60) vs [60,∞)) comes from the line's
  empirical prior. `source` and `modelVersion` are the forecast's (`"model"` / `"prior"`).
- Commuter lines: the empirical prior from history (line × JST hour × working day/weekend-holiday,
  Dirichlet-smoothed toward the network level; `modelVersion: "empirical-v1"`, `source: "prior"`).
  With no history it equals the device's fallback shape `[0.8, 0.1, 0.04, 0.03, 0.02, 0.01]`.
  Wave 2: for a line whose nightly foundation forecast beat the prior on the rolling backtest, and `at`
  within its 36 h, the distribution comes from the model instead (`source: "model"`,
  `modelVersion: "foundation-chronos-bolt-small-2026-12-18"`); the same ACI and live conditioning apply.
- Upper tail: recalibrated per line family (Shinkansen, JR East Kanto, subway, private) by Adaptive
  Conformal Inference so that the distribution's 90% upper bound keeps ≥ 90% long-run coverage.
  `coverage: 0.9` once the family has ≥ 100 conformal observations, else `null`.
- `source: "live"` (`modelVersion` gains `+live`, `coverage: null`): the line is `delayed`/`suspended`
  now and `at` is within 60 min of now. The distribution is then conditioned on the live delay `d`
  (`delayMinutes`, or the source's reporting threshold when the operator gives no number: 15 min for
  commuter lines, 30 for JR East/JR Hokkaido Shinkansen, 5 for JR Central, 10 otherwise; suspended = 60):
  with probability S(e + Δ)/S(e) from the clearance survival curve (e = minutes since the disruption
  began, Δ = `at` − now) it is truncated to ≥ `d`, else it is the usual distribution.
- Like every forecast this is information only; it never moves an alarm later.

### `GET /v1/risk/:line?at=`

Wave 2 (K): weather and quake **suspension risk**, P(the line is suspended or 30+ min late at some point
in the 12 h from `at`). **All 49 lines.** `at` is ISO 8601 with offset, from 60 min ago to 72 h ahead
(default: now). `404 {"error":"unsupported_line","supportedLines":[…]}` for an unknown line,
`400 invalid_query` / `400 invalid_range`, `503 risk_unavailable` on an internal error.
`Cache-Control: public, max-age=300`. The app asks during the night before a plan with
`at = max(now, departure − 11 h)` so the window covers the departure.
```json
{ "line": "keiyo", "at": "2026-12-18T13:00:00.000Z", "p": 0.73, "level": "high",
  "drivers": [
    { "text": "Gusts up to 22 m/s forecast (trains slow at 20 m/s and stop at 25 m/s)",
      "textJa": "最大瞬間風速22m/sの予報（20m/sで徐行、25m/sで運転見合わせ）" },
    { "text": "JMA strong wind advisory in effect (Chiba)", "textJa": "気象庁の強風注意報が発表中（千葉県）" } ],
  "warnings": ["Strong wind advisory (Chiba)"],
  "quake": null,
  "generatedAt": "2026-12-18T12:00:00.000Z",
  "source": "prior", "modelVersion": "risk-prior-v1",
  "weather": { "gustMaxMs": 22, "rainMaxMmH": 1.5, "snowMaxCmH": 0, "gustPeakAt": "2026-12-18T20:00:00.000Z" } }
```
- `p` is rounded to 0.01; `level`: `low` < 0.2 ≤ `medium` < 0.5 ≤ `high`.
- `drivers`: at most three reasons, strongest first, plus "No weather forecast available right now…" when
  Open-Meteo could not be reached. Every number in them comes from the response (forecast maxima, the
  line's thresholds, the quake), never from a language model.
- `warnings`: active JMA warnings and advisories (wind, rain, snow, snowstorm, flood, and their emergency
  levels) on the prefectures the line crosses; only when `at` is within 24 h of now.
- `quake`: `{ "maxShindo": "5-", "epicenter": "千葉県北西部", "at": "…" }` after a quake of shindo 4 or more
  (`"4"`, `"5-"`, `"5+"`, `"6-"`, `"6+"`, `"7"`, the largest in the line's prefectures) in the 2 h before
  `at`: trains are likely held for track inspection. **Not an earthquake early warning** (EEW needs a
  licensed delivery service); reports arrive minutes after the shaking.
- `weather`: forecast maxima at the line's points over the window (null = no forecast).
- Model (`backend/src/risk/`): logistic over threshold-scaled features — max gust / the line's wind stop
  speed, max hourly rain / its rain stop rate, snowfall / its trouble rate (each hinged: 0 at half the
  threshold, 1 at it, capped at 2), the highest JMA warning level (0-3), the quake flag, and exposure ×
  wind (river bridges, bay shore, elevated track). Per-line thresholds with sources:
  `backend/src/risk/thresholds.ts`. Coefficients: a documented prior (`risk-prior-v1`) until a MAP fit on
  our history (12 h windows labelled from line rows, hindsight weather at the logged points; warnings and
  quakes keep their prior coefficients) beats it on the newest 20% of windows (`source: "model"`,
  `modelVersion: "risk-logit-<date>"`); then Platt scaling; then label-conditional Adaptive Conformal
  Inference (`ml/conformal.ts`) tracking that ≥ 90% of actual disruptions were served at `medium` or
  above, which may only *raise* the served risk. Refit when the stored fit is older than 20 h; tracking
  every 15 min (one self-forecast per line per hour, resolved 12 h later).
- Information only: the app may propose an *earlier* one-off wake the user confirms; the risk never moves
  an alarm later.

### `GET /v1/admin/risk`

`Authorization: Bearer <ADMIN_TOKEN>` (`404` when unset, `401` on a wrong token): the serving risk model
(coefficients by feature name, Platt parameters, fit report with test log loss / Brier vs the prior) and
the conformal state (`conformal`: `targetCoverage`, `alphaT`, `alphaServed`, `n` resolved disruptions,
`longRunCoverage` = share served at medium or above, `guaranteeBound`), plus `pending` self-forecasts.

### `GET /v1/disruptions/:line`

Analysis of the line's current disruption: cause, typical time to clear (from our own history), a
clearance interval with 90% coverage, similar past incidents and curated options. **All 49 lines**
(commuter lines since wave 1; `place` is `null` for them). One analysis per status change, shared by
all users. `200` with the analysis, `204` when the line is not `delayed`/`suspended`, `404` unknown line,
`429` (with `Retry-After`) past the per-IP limit (burst 30, then 1 per 2 s), `503` on an internal
error. `Cache-Control: public, max-age=30`.
```json
{ "line": "tokaido", "statusKind": "delayed", "statusHash": "1e5562dc4572a209",
  "cause": "signal",
  "causeEvidence": ["小田原駅構内での信号トラブルの影響で、列車に最大25分の遅れが出ています。"],
  "clearance": { "medianMin": 60, "p25Min": 40, "p75Min": 90, "n": 10, "basis": "line+cause",
                 "lowAt": "2026-12-15T22:24:00.000Z", "highAt": "2026-12-16T01:41:00.000Z",
                 "lowMin": 24, "highMin": 221, "coverage": 0.9, "method": "conformal",
                 "intervalN": 48, "cell": "family" },
  "similar": [ { "id": "tokaido-20261201T1325", "date": "2026-12-01", "durationMin": 35, "place": "Odawara" } ],
  "options": [ { "id": "wait_update", "kind": "wait",
                 "textEn": "Wait for the operator's next update before leaving.",
                 "textJa": "出発前に運行会社の次の発表を確認してください。" } ],
  "summaryEn": "Trains are running up to 25 min late because of a signal problem. Similar disruptions usually cleared in about 1 h.",
  "summaryJa": "信号トラブルの影響で、最大25分の遅れが出ています。過去の同様の事例では約1時間で平常に戻りました。",
  "promptVersion": "analyst-v2", "generatedAt": "2026-12-15T22:00:00.000Z",
  "source": "rules", "model": null }
```
- `cause`: `signal | power | rolling_stock | track | snow | wind | rain | earthquake | person_injury |
  animal | obstacle | inspection | congestion | other`. `causeEvidence` are verbatim operator sentences.
- `clearance`: Kaplan-Meier quantiles of past durations (`p25Min` = the fastest quarter cleared by
  then; these are the numbers the summary quotes); `basis` is `line+cause`, `cause` or `all` (back-off
  when fewer than 10 incidents) and `n` the number of incidents behind them; all `null` with `n: 0` when
  there is no history yet.
- Clearance interval (wave 1, present when there is any past incident): normal service is expected
  back between `lowAt` and `highAt` (`lowMin` / `highMin` minutes from now) with `coverage: 0.9`.
  `method: "conformal"`: a two-sided split-conformal interval on past incidents of the same cause × line
  family × JST hour band of the start (backing off to cause × family, then family; `cell` says which),
  conditioned on how long this disruption has lasted; `intervalN` calibration incidents.
  `method: "km"`: too few incidents for conformal (< 20 calibration incidents); Kaplan-Meier 5%/95%
  quantiles instead. `highAt`/`highMin` are `null` when no finite upper bound is supported (heavy
  censoring). The guarantee is statistical over many disruptions, not a promise for this one: show it
  as "usually back between … and …".
- `options[].id` always comes from the curated table in `backend/src/ai/options.ts`.
- `source: "claude"` (with `model`) once the background Claude analysis passed validation; the first
  request after a status change returns `source: "rules"` immediately. Clients should re-fetch after
  ~30 s if they want the richer version, and treat both the same way.
- Text never contains alarm or sleep advice; clients must not change alarms from it.

### `GET /v1/crowd/:line`

Shinkansen lines only (`404 unsupported_line` for commuter lines). Rider reports (`POST /v1/reports`) fused with the official status: log-odds pooling weighted by each
reporter's track record and report age, one vote per reporter, crowd influence capped at ±2.5
log-odds. `404` unknown line. `Cache-Control: public, max-age=15`.
```json
{ "line": "tokaido", "pDisrupted": 0.04, "officialPrior": 0.04, "crowdLogOdds": 0,
  "effectiveReporters": 0, "badge": "none" }
```
`badge`: `none | riders_report_delays | riders_report_normal`, only with at least 3 established
reporters (3+ scored reports each). Always present it as unconfirmed rider reports; crowd data
never makes the app let anyone sleep longer.

### `POST /v1/admin/retrain?days=`

`Authorization: Bearer <ADMIN_TOKEN>`; `404` when `ADMIN_TOKEN` is unset, `401` on a wrong token,
`409` while a retrain runs. Builds the dataset from history (`days` 7-366, default `ML_TRAIN_DAYS`),
trains, backtests, applies the ship gate and regression guard, stores the artifact, reloads it, then
re-scores crowd reporter reputation and rebuilds the incident index. Called nightly by
`.github/workflows/retrain.yml`.
```json
{ "ok": true, "status": "promoted", "version": "ordinal-2026-12-15-78ed84", "previousVersion": null,
  "rows": 24056, "serving": "prior",
  "shipGate": { "passed": false, "reasons": ["only 3.1 weeks of data (< 8)"], "checks": { "dataWeeks": 3.1 } },
  "regression": null, "durationMs": 9812, "backtest": { "…": "…" },
  "reputation": { "scored": 12, "skipped": 0, "scoredThrough": "…" } }
```
`status`: `promoted | kept_previous | insufficient_data`. A promoted artifact that has not passed the
ship gate is stored but not served (`serving: "prior"`).

### `GET /v1/admin/model`

Same auth. The loaded artifact's metadata (version, kind, sigma, rows, training range, backtest
metrics, ship gate) and `serving: "model" | "prior"`, plus `distributions`:
```json
{ "serving": "prior", "artifact": null,
  "distributions": {
    "conformal": {
      "shinkansen": { "targetCoverage": 0.9, "gamma": 0.005, "alphaT": 0.1, "alphaServed": 0.1, "n": 0,
                      "longRunCoverage": null, "rollingCoverage": null, "rollingN": 0, "guaranteeBound": null },
      "jrEastKanto": { "…": "…" }, "subway": { "…": "…" }, "private": { "…": "…" } },
    "pending": 49,
    "empirical": { "version": "empirical-v1", "builtAt": "…", "windows": 120345, "cells": 2352 } } }
```
`conformal.<family>`: the Adaptive Conformal Inference state. Every 10 min the server forecasts every
line 30 min ahead, and after the window has passed checks against history whether the delay stayed
below the 90% upper bound (rounded up to the line's observable grid: commuter lines only reveal "below
15 min" when normal); `longRunCoverage` over all `n` checks, `rollingCoverage` over the last 500,
`guaranteeBound`: long-run coverage ≥ 0.9 − `guaranteeBound`. `alphaT` is the adaptive miss level
(projected to ≤ 0.5), `alphaServed` the value used to reshape the served tail.

## Train positions and early trouble signals (wave 2)

Lines with a position feed (31): the 18 JR East Tokyo-area lines except `tokyoMonorail`, and the 13 Tokyo
Metro and Toei lines. Every other line id (and an unknown id) gets `404 {"error":"unsupported_line"}`.
Tokyo Metro positions need `ODPT_CONSUMER_KEY` (its `odpt:Train` is keyed only); without the key the
Metro lines answer 404 as well.

### `GET /v1/positions/:line`

Live train positions from ODPT `odpt:Train` (Tokyo Metro on `api.odpt.org`; Toei and JR East on the public
centre `api-public.odpt.org`, keyed API as fallback), at most 30 s old. `Cache-Control: public, max-age=30`.
`tokaido` and `sanyo` come from JR Central's `train_location_info.json` instead (`"source": "jrcentral"`,
`trainNumber` like `"Nozomi 76"`, delay in whole minutes × 60, at most ~60 s old; the list JR Central already
serves for the line status, so no extra requests). Other Shinkansen lines answer `404 unsupported_line`: JR East,
JR West (Hokuriku), JR Kyushu and JR Hokkaido publish no per-train positions.
```json
{ "line": "keihinTohoku", "observedAt": "2026-12-18T22:00:40.000Z", "source": "odpt",
  "trains": [
    { "line": "keihinTohoku", "trainNumber": "611B", "direction": "ascending",
      "fromStation": "oimachi", "toStation": "kamata", "delaySec": 0, "observedAt": "2026-12-18T22:00:35.000Z" } ],
  "stations": ["omiya", "saitama-shintoshin", "urawa", "…", "ofuna"] }
```
- `stations`: the line's stations in order, exactly the app's `StationCatalog.sequences[line]` ids.
- `fromStation` / `toStation`: catalog ids. At a station: `toStation: null`. Between two: `fromStation` is
  the station behind the train, `toStation` the one ahead. The catalog lists main stations only; a train at
  or between stations the catalog does not have is shown between the enclosing catalog stations (placed
  through the operator's station order, `odpt:Railway`). Trains that cannot be placed (branch lines such as
  the Marunouchi Hōnanchō branch, stations beyond the catalog's ends) are left out.
- `direction`: relative to `stations`: `ascending` moves towards the last station, `descending` towards the
  first, `unknown` when the feed does not say. On the Yamanote loop `ascending` is the inner loop (Tokyo →
  Kanda → Ueno), and `toStation` wraps from `yurakucho` to `tokyo`.
- `delaySec`: ODPT `odpt:delay` in seconds, `null` when the feed has no number.
- `observedAt` (top level): newest train time on the line, or the fetch time when no train runs.
- Fail-soft: when ODPT is unreachable or answers garbage, `trains` is `[]` (never a 5xx). Positions older
  than 10 min are not served.

Licence: ODPT data is used under the Public Transportation Open Data Center terms. The JR East Kanto train
location dataset (`jreast__r_train_location`, `odpt.Operator:JR-East`) is listed on the public centre under
licence id `odpt-ptodcll`; the dev container cannot reach odpt.org, so the licence text and its attribution
wording were **not verified** from here. Before release, open the dataset page on
`ckan.odpt.org`/`developer.odpt.org`, confirm the licence id and copy the required attribution into the app
(About / data sources). Do the same for the Tokyo Metro and Toei `odpt:Train` datasets (ODPT licences
require attribution and carry no guarantee of accuracy, which suits an "unofficial" label).

### `GET /v1/anomalies/:line`

Early trouble detection (unofficial). `Cache-Control: public, max-age=30`.
```json
{ "line": "keihinTohoku", "generatedAt": "2026-12-18T22:06:10.000Z",
  "signal": { "p": 0.82, "kind": "stalled", "segment": { "from": "oimachi", "to": "kamata" }, "sinceMin": 7,
              "evidence": [ "Train 611B has not moved between Ōimachi and Kamata for 7 min (usually about 2 min).",
                            "3 trains in this direction are standing longer than usual.",
                            "The official status still says normal service." ],
              "label": "unofficial" } }
```
- `signal` is `null` unless P(disruption) ≥ 0.7 **and** the official status of the line is `normal`, and
  when the position feed has been silent for 3 min.
- `kind`: `stalled` (a train has stood still for ≥ 1.5× the robust threshold of its segment; `segment` is
  where it stands, `from == to` when it stands at a station) or `gap` (no train reached `segment.to` for
  much longer than the running median headway there; `segment.from` is where the next train is).
- `sinceMin`: minutes the train has not moved, or since a train last reached the station.
- `evidence`: English sentences built from the numbers (show them as they are; Japanese at integration).
- `p` is calibrated for a 1% base rate on synthetic sequences (see `docs/AI.md` §13); crowd reports add
  their reliability-weighted log-odds. Informational only: the app never moves an alarm on it.

Silent push: when a new signal starts on a line, devices with a plan on that line whose normal wake time is
within the next 2 h (or passed less than 1 h ago) get the usual silent push with the official
`kind`/`delayMinutes` plus `"signal": {"kind": "stalled", "p": 0.82}` (at most one per line per 20 min).
### `GET /v1/admin/history-export?days=&to=&lines=` (wave 2)

`Authorization: Bearer <ADMIN_TOKEN>` (`404` unset, `401` wrong). Compact CSV of 15-min bins for the
foundation-forecast job, streamed (`text/csv`). `days` 1-92 (default 35) before `to` (default now); `lines` a
comma list of ids, `commuter` or `all` (default). `400 invalid_query` otherwise.
```
line,t,maxDelayMin,kind
yamanote,2026-12-01T00:00Z,0,normal
yamanote,2026-12-01T00:15Z,15,delayed
```
One row per line and bin [t, t + 15 min) whose state is known (the state in effect at the bin start, carried at
most 75 min, plus every row in the bin). `maxDelayMin` is the largest *lower bound* of the delay in the bin
(normal/notice 0, "delayed" without minutes the source's threshold, 15 on commuter lines, suspended 60); `kind`
the worst kind. Bins with the recorder down or the status unknown are absent (missing, never "normal").

### `POST /v1/admin/foundation-forecast` (wave 2)

Same auth (checked before the body is read; the body may be up to 2 MB). Called nightly by
`.github/workflows/foundation-forecast.yml`.
```json
{ "schemaVersion": 1, "model": "chronos-bolt-small", "modelRevision": "…hf commit…",
  "createdAt": "2026-12-18T19:20:00.000Z", "stepMinutes": 60,
  "quantileLevels": [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9],
  "forecast": { "issuedAt": "2026-12-18T19:00:00.000Z",
                "lines": { "yamanote": [[0, 0, 0, 0, 0, 0, 0, 0.4, 3.1], "… 36 rows …"] } },
  "hindcasts": [ { "issuedAt": "2026-12-04T19:00:00.000Z", "lines": { "yamanote": ["… 24 rows …"] } } ] }
```
Row k of a line holds the quantiles (minutes, of the hourly series in the export) for
[issuedAt + k·step, issuedAt + (k+1)·step). Validation (`400 {"error":"invalid_forecast","issues":[{path,
message}]}`, nothing stored): the schema above; `stepMinutes` 15/30/60 with `issuedAt` aligned to it; levels
strictly increasing in (0, 1); every row has one value per level, each in [0, 1440] and non-decreasing across
levels (monotone quantiles); the live forecast covers 36-48 h and was issued within the last 12 h; at most 28
hindcasts of up to 48 h, distinct origins, each ending at or before `forecast.issuedAt`; known line ids.
`409 ingest_in_progress`, `503 store_failed`. On success the server runs the rolling backtest gate on the
hindcasts (per commuter line: censored CRPS and Brier@10/15 of the model vs the empirical prior on the same
history windows; docs/AI.md §13), stores the set with the gate in `kv_store` (`ml:foundation:v1`; hindcasts
are not kept) and serves it at once:
```json
{ "ok": true, "schemaVersion": 1, "model": "chronos-bolt-small", "modelRevision": "…",
  "modelVersion": "foundation-chronos-bolt-small-2026-12-18", "createdAt": "…", "receivedAt": "…",
  "stepMinutes": 60, "quantileLevels": ["…"],
  "forecast": { "issuedAt": "2026-12-18T19:00:00.000Z", "lines": 39, "steps": 36, "servedLines": ["keiyo"] },
  "gate": { "evaluatedAt": "…", "hindcasts": 14, "priorVersion": "empirical-v1",
            "lines": { "keiyo": { "n": 336, "n10": 0, "events15": 12,
                                  "model": { "crps": 3.13, "brier10": null, "brier15": 0.031 },
                                  "prior": { "crps": 3.71, "brier10": null, "brier15": 0.062 },
                                  "useModel": true, "reason": "CRPS 3.13 < prior 3.71, Brier@15 0.031 <= 0.062" } } } }
```
`GET /v1/admin/foundation-forecast` (same auth) returns `{ "set": <the same summary> | null }`.
## Delay propagation (wave 3)

### `GET /v1/propagation?line=<id>`

P(the line shows a 10+ min delay, or is suspended, 15 / 30 / 60 min from now | the whole network's state now),
and the delayed lines whose delay can reach it. From the graph neural network when an uploaded model passed the
server's backtest gate (`source: "gnn"`), else from the diffusion baseline (`source: "diffusion"`,
`modelVersion: "diffusion-v1"`). docs/AI.md §14. All lines are computed together and cached 60 s
(`Cache-Control: public, max-age=60`). Statuses older than 10 min count as unknown. Information only.
```json
{ "line": "tokyuToyoko", "generatedAt": "2026-12-18T07:05:00.000Z", "source": "diffusion",
  "horizons": [ { "min": 15, "p": 0.27 }, { "min": 30, "p": 0.22 }, { "min": 60, "p": 0.13 } ],
  "upstream": [ { "line": "metroFukutoshin", "delayMin": 25, "via": "shibuya" } ],
  "modelVersion": "diffusion-v1" }
```
`p` rounded to 0.01. `upstream`: at most 5 lines delayed 10+ min (or suspended, `delayMin: null`) within three
cross-line hops, strongest first; `via` is the station (iOS `StationCatalog` id) on the asked line where the delay
arrives. `400 invalid_query` without `line`, `404 {"error":"unsupported_line"}` for an unknown id, `503
{"error":"unavailable"}` if the computation fails.

### `GET /v1/admin/history-export/positions?days=&to=` (wave 3)

`Authorization: Bearer <ADMIN_TOKEN>` (`404` unset, `401` wrong). The positions sibling of
`/v1/admin/history-export` for `.github/workflows/graph-train.yml`: `train_positions` binned per line, catalog
station and 15 min, `text/csv`. `days` 1-14 (default 7, the default retention) before `to` (default now).
```
line,t,station,maxDelayMin,trains
metroGinza,2026-12-18T06:00Z,shibuya,6,2
metroGinza,2026-12-18T06:00Z,,,1
```
`station` is the catalog station the train is at or last passed (empty when the operator station is not in the
catalog: the row still says the line had positions in that bin); `maxDelayMin` the largest delay reported there
(empty when no train gave a number); `trains` the number of position rows.

### `POST /v1/admin/graph-weights` (wave 3)

Same auth (the default 64 KB body limit; the weights are about 21 KB). Posted weekly by `graph-train.yml`.
```json
{ "schemaVersion": 1, "model": "stgnn-v1", "createdAt": "2026-12-20T20:30:00.000Z",
  "trainedThrough": "2026-12-15T20:00:00.000Z",
  "weights": { "schemaVersion": 1, "networkHash": "6453b1a3dd4a8416", "arch": "stgnn-v1", "numFeatures": 6,
               "hidden1": 8, "hidden2": 8, "gruHidden": 16, "windowSteps": 4, "horizonsMin": [15, 30, 60],
               "gc1": { "w": [["…"]], "b": ["…"] }, "gc2": { "w": [["…"]], "b": ["…"] },
               "gru": { "wIh": [["…"]], "wHh": [["…"]], "bIh": ["…"], "bHh": ["…"] },
               "head": { "w": [["…"]], "b": ["…"] }, "lineBias": [["… 49 x 3 …"]] },
  "jobBacktest": { "origins": 119, "horizons": ["…"], "modelBeatsBaseline": true } }
```
Matrices are row-major `[out][in]` (torch layout; the GRU's rows are r, z, n). `400 {"error":"invalid_upload",
"issues":[string]}` on a wrong shape, a non-finite value, `networkHash` not matching the server's
`network.json`, or `trainedThrough` in the future; `409 ingest_in_progress`; `503 store_failed`. On success the
server backtests the weights on its own history from `trainedThrough` (docs/AI.md §14), stores weights + gate in
`kv_store` (`ml:graph:v1`) and serves the GNN at once if the gate passed:
```json
{ "ok": true, "schemaVersion": 1, "model": "stgnn-v1", "modelVersion": "stgnn-v1-2026-12-20", "served": true,
  "parameters": 1922, "createdAt": "…", "receivedAt": "…", "trainedThrough": "…", "jobBacktest": { "…": "…" },
  "gate": { "evaluatedAt": "…", "from": "…", "to": "…", "origins": 119, "useModel": true,
            "reason": "Brier below the baseline at +15 (0.0723 < 0.0766), …",
            "horizons": [ { "horizonMin": 15, "n": 5770, "events": 845, "brierModel": 0.0723, "brierBaseline": 0.0766,
                            "brierDiffusion": 0.0774, "logLossModel": 0.25, "logLossBaseline": 0.27 } ] } }
```
`GET /v1/admin/graph-weights` (same auth) returns `{ "model": <the same summary> | null }`.

## Third-party data and licences (risk, wave 2)

| Source | Used for | Terms |
|---|---|---|
| JMA bosai JSON, `https://www.jma.go.jp/bosai/warning/data/warning/<office>.json` | Warnings and advisories (`/v1/risk`) | JMA website terms of use (気象庁ホームページ利用規約, compatible with the Public Data License / CC BY 4.0): free reuse including commercial, with attribution such as "出典：気象庁ホームページ" and a note when the content is edited. The bosai JSON is undocumented and may change without notice; the parser fails soft (unknown office = no warnings). We poll at most one file per office every 10 min. |
| P2P地震情報 JSON API v2, `https://api.p2pquake.net/v2/history?codes=551` | Recent quakes, shindo per prefecture | Free, no key; the service asks clients to keep request rates low (we cache 60 s and fetch on demand) and to credit "P2P地震情報". Data relayed from JMA earthquake information. Not an early warning: EEW (緊急地震速報) redistribution needs a licensed vendor and is out of scope. |
| Open-Meteo forecast API, `models=jma_seamless` | Gust, rain and snow forecasts | Data CC BY 4.0 (credit Open-Meteo and the JMA model). The free `api.open-meteo.com` tier is **non-commercial only** (and rate-limited); a paid app or ads count as commercial. Set `OPEN_METEO_API_KEY` (commercial subscription) to switch the risk forecasts to `customer-api.open-meteo.com`. The recorder (`weather/openMeteo.ts`) and the delay model (`ml/weatherForecast.ts`) still use the free host: the owner must move them too before a commercial launch. |

The app shows "From JMA warnings, Open-Meteo forecasts and P2P quake reports" on the risk card.
## Seats (wave 2)

### `GET /v1/seats?line=&from=&to=&at=`

Sleep-seat planner: P(seat | line, direction, car, boarding station, JST hour, weekday/holiday) per car
for the ride `from` → `to` on `line`, and the car that stops by the exit at `to`. `from`/`to` are the
app's station ids (`monzen-nakacho`), English names (`Monzen-nakacho`, `Shin-Ōsaka · 新大阪`) or, for the
subway, kanji (`大手町`). `at` ISO 8601 with offset (default now). `Cache-Control: public, max-age=300`.

Lines: the Tokyo subway (Tokyo Metro, Toei) once ODPT data has loaded, and the Shinkansen non-reserved
cars 1–3 of `tokaido`, `sanyo`, `kyushu`. Errors: `400 invalid_query | same_station`,
`404 unsupported_line` (other lines; Hayabusa & co. are all-reserved), `404 unknown_station`,
`404 no_seat_data` (subway line without ODPT data yet), `503 seats_unavailable` (took > 8 s).
```json
{ "line": "tokaido", "from": "tokyo", "to": "kyoto", "at": "2026-12-16T02:00:00.000Z",
  "cars": [ { "car": 1, "pSeat": 0.93, "nearExit": false, "note": "Non-reserved, far end of the platform: shortest queue" },
            { "car": 2, "pSeat": 0.88, "nearExit": false, "note": "Non-reserved" },
            { "car": 3, "pSeat": 0.82, "nearExit": false, "note": "Non-reserved" } ],
  "best": { "car": 1, "pSeat": 0.93, "reason": "The train starts here: queue at the car 1 marker for the best odds." },
  "exitCar": null, "source": "prior", "reports": 0, "modelVersion": "seats-bb-v1",
  "generatedAt": "2026-12-15T22:00:00.000Z" }
```
A subway answer has one entry per car (10 on the Tōzai line) and, when `odpt:StationFacility` knows
the destination platform, `"exitCar": { "car": 3, "exitName": "丸の内北口" }` (exit names as ODPT
publishes them, usually Japanese) and `nearExit: true` on cars that stop by an exit, e.g.
`{ "car": 3, "pSeat": 0.07, "nearExit": true, "note": "Change for Hanzomon at Otemachi" }`.

- `pSeat`: posterior mean of a hierarchical Beta-Binomial model, 2 decimals (docs/AI.md §0 row 15).
  Prior: subway from an ODPT `odpt:PassengerSurvey` gravity flow model, weekday/holiday load curves and
  car position (`odpt:StationFacility`); Shinkansen from time of day, day type, peak seasons (Nozomi is
  all-reserved at New Year, Golden Week and Obon) and the boarding station. Rider seat reports shift the
  whole train first, then each car.
- `best`: the car with the highest `pSeat` (ties: the one by the exit). The app re-ranks by the user's
  sleep / fast-exit preference (`Core/SeatPlanner.swift`).
- `source`: `"odpt"` or `"prior"`, with `"+crowd"` once rider reports weigh ≥ 1; `reports` is their
  decayed, similarity-weighted count.
- ODPT data: `odpt:Railway`, `odpt:PassengerSurvey`, `odpt:StationFacility` for `TokyoMetro` and
  `Toei` from `api.odpt.org` (with `ODPT_CONSUMER_KEY`), then the keyless `api-public.odpt.org`;
  refreshed daily, a failure retries after 30 min and keeps the last good data.
- Information only: never touches an alarm.
## `GET /v1/last-train?from=&to=&at=` (wave 2, evening)

Tonight's real last connection between two stations, for the evening last-train guardian.
`from`, `to`: the app's station slugs (`StationCatalog` ids, e.g. `shibuya`, `akasaka-mitsuke`);
`at` (optional, default now): ISO-8601, from 6 h ago to 7 days ahead. Only these go to the server.

Source: ODPT API v4 `odpt:TrainTimetable` per railway (Tokyo Metro and JR East Tokyo-area railways via
`api.odpt.org` with `ODPT_CONSUMER_KEY`; Toei via the keyless `api-public.odpt.org`), falling back to
`odpt:StationTimetable` joined on `odpt:train` when a railway publishes no train timetables. ODPT
station ids map to slugs by their last segment (`odpt.Station:TokyoMetro.Ginza.AkasakaMitsuke` →
`akasaka-mitsuke`). Evening trains (still running after 17:00) are cached 12 h per railway; a failed
railway is skipped for 10 min. The calendar follows the service day (the Japan date of `at` − 3 h,
so 00:30 is still last night): `Weekday`, `Saturday`/`SaturdayHoliday` on Saturdays,
`Holiday`/`SaturdayHoliday` on Sundays and Japanese public holidays.

The chain is the latest departure from `from` that still reaches `to` (reverse connection scan, 4 min
to change trains). Live delays from `/v1/status` (fresh, ≤ 10 min old) are applied to trains leaving
within the next 2 h: a delayed train still *leaves* on time (be on the platform) but *arrives* late, so
an earlier delayed leg can lose its connection and the chain moves to an earlier train. Suspended
lines are left out. Delays only ever make `leaveBy` earlier, never later.

→ `200`, `Cache-Control: public, max-age=60`
```json
{ "from": "shibuya", "to": "kita-senju", "serviceDate": "2026-12-18",
  "legs": [
    { "line": "metroGinza", "from": "shibuya", "to": "ueno",
      "departs": "2026-12-18T14:28:00.000Z", "arrives": "2026-12-18T14:57:00.000Z", "trainNumber": "A2328", "delayMin": 5 },
    { "line": "metroHibiya", "from": "ueno", "to": "kita-senju",
      "departs": "2026-12-18T15:14:00.000Z", "arrives": "2026-12-18T15:21:00.000Z", "trainNumber": "B0014", "delayMin": 0 }
  ],
  "leaveBy": "2026-12-18T14:25:00.000Z",
  "source": "odpt",
  "live": { "delayed": true, "lostConnection": true, "scheduledLeaveBy": "2026-12-18T14:38:00.000Z",
            "note": "With current delays the 23:41 may miss its connection: take the 23:28 instead. metroGinza about 5 min late; connections planned with the delay." },
  "generatedAt": "2026-12-18T14:00:00.000Z" }
```
`departs`/`arrives` are scheduled times; `delayMin` is the live delay assumed for that leg's arrival.
`leaveBy` is the latest time to walk in at `from`: first departure − 3 min (gate to platform). The app
subtracts the user's walk to the station. `line` is a line id, or the raw ODPT railway id for a railway
the app doesn't know. `live.scheduledLeaveBy` is the timetable's `leaveBy`, set only when
`lostConnection` is true.

Errors: `400 invalid_query` (bad slug, `from` = `to`), `400 invalid_range`; `404 {"error":"no_timetable"}`
when no loaded timetable serves `from` or `to` (no key, feed down, station outside the covered
railways); `404 {"error":"no_connection"}` when the last train has left or a suspension leaves no way.
Fails soft: a failing ODPT feed never makes the request fail.

## `GET /v1/visitor/pack?lines=` (wave 3, visitor)

The offline pack for visitor mode: a compact, static bundle the app downloads once (e.g. on hotel
wifi) and keeps on the device, so stations, line stops and certificate links work without data.
`lines` (optional): comma-separated line ids; missing or empty → all 49 lines. Duplicates are ignored;
lines come back in `LINES` order. Only line ids go to the server.

Source: generated from the app's own `StationCatalog.swift` and line names in `Models.swift`
(`backend/src/visitor/catalog.ts`, regenerate with `npx tsx src/visitor/genCatalog.ts`; a test fails
when they drift apart), and the certificate pages of `DelayCertificates.swift`. No live data: a status
in an offline pack would go stale and look current, so the app keeps using `/v1/status` for that.
Last-train answers for saved trips are fetched by the app from `/v1/last-train` and stored next to the pack.

→ `200`, `Cache-Control: public, max-age=86400`, `ETag` (changes with the catalog and the set of lines;
`If-None-Match` → `304`). About 31 KB for all 49 lines.
```json
{ "version": 1,
  "catalogVersion": "a1e46e7f52da",
  "generatedAt": "2026-12-18T04:27:58.768Z",
  "lines": [
    { "id": "tokaido", "name": "Tōkaidō", "nameJa": "東海道", "kind": "shinkansen", "operators": ["jrCentral"],
      "stations": ["tokyo", "shinagawa", "shin-yokohama", "odawara", "…", "kyoto", "shin-osaka"] },
    { "id": "tokyoMonorail", "name": "Tokyo Monorail", "nameJa": "東京モノレール", "kind": "jr",
      "operators": ["tokyoMonorail"], "stations": ["hamamatsucho", "tennozu-isle", "haneda-airport-t3", "haneda-airport-t1-t2"] }
  ],
  "stations": { "tokyo": ["Tokyo", "東京"], "kyoto": ["Kyōto", "京都"], "…": ["…", "…"] },
  "operators": {
    "jrCentral": { "name": "JR Central", "url": "https://traininfo.jr-central.co.jp/shinkansen/sp/ja/index.html",
                   "urlEn": "https://traininfo.jr-central.co.jp/shinkansen/sp/en/index.html", "kind": "status" },
    "tokyoMonorail": { "name": "Tokyo Monorail", "url": "https://www.tokyo-monorail.co.jp/", "urlEn": null, "kind": "status" } } }
```
- `version`: pack format (1). The app rejects other versions and keeps its old pack.
- `catalogVersion`: hash of the whole catalog (all lines); the app re-downloads when it changes or the
  pack is older than 7 days.
- `lines[].name` / `nameJa`: short names (`ShinkansenLine.englishName` / `japaneseName`; the app adds
  "Shinkansen"/"Line"). `kind`: `shinkansen | jr | subway | private` (the Tokyo Monorail is `jr`).
  `stations`: station slugs in line order, through-running stops first (Komachi: `tokyo, ueno, omiya,
  sendai, morioka, …`). Clients skip line ids they don't know.
- `stations`: slug → `[English with macrons, Japanese]`, only stations of the returned lines. The app
  shows romaji without macrons ("Shin-Osaka"), as on most station signs.
- `operators`: only those of the returned lines; `kind` `certificate` (a web delay certificate) or
  `status` (status page; get the certificate at the station).

Errors: `400 {"error":"unknown_line","line":"<id>"}` for an id the server doesn't know.
JR Pass coverage is not in the pack: the app's `Core/JRPass.swift` decides it on the device.
## `GET /v1/fares?from=&to=` (wave 3, report)

Adult fares and commuter-pass (通勤定期) prices between two stations, for the app's 定期 advisor
(`Core/TeikiAdvisor.swift`). `from`, `to`: `StationCatalog` slugs; nothing else goes to the server (the
ride count and the wake journal stay on the phone). One option per operator that serves **both** stations;
no through fares across operators.

- **JR East** (`source:"table"`, `estimate:true`): the fare is computed on the shortest route in operating
  km (営業キロ), as JR's rules require inside the Tokyo suburban area, by Dijkstra over a hand-entered km
  graph (`backend/src/fares/jr.ts`, every JR station of the position map), then a fare band: km rounded
  up → ticket / IC fare and the 1-month pass. The table (`tableVersion:"jreast-kansen-2026-03-estimate"`)
  approximates JR East's 幹線 table after the March 2026 revision (which folded the 電車特定区間 /
  山手線内 fares into it); it was entered by hand without access to JR's site and **must be checked by the
  owner** before exact yen are promised. Ignored: 選択乗車, 特定運賃, the 品鶴線 special km.
- **Tokyo Metro, Toei, private lines** (`source:"odpt"`): ODPT API v4 `odpt:RailwayFare` queried by
  `odpt:fromStation` (`odpt.Station:<Operator>.<Railway>.<Name>`; Metro, Tōkyū, Keikyū, Sōtetsu and
  Minatomirai via `api.odpt.org` with `ODPT_CONSUMER_KEY`, Toei and Yokohama Municipal via the keyless
  `api-public.odpt.org`), asking from the destination too when the origin has no data (fares are
  symmetric); the cheapest matching adult IC fare wins. ODPT has no pass prices: Metro and Toei passes come
  from per-fare tables (`tableVersion:"tokyo-subway-2026-estimate"`, `estimate:true`, also to be verified);
  private lines have `commuterPass: null`. ODPT answers are cached 24 h per station (failures 10 min).
- Multi-month passes: 3-month = 1-month × 3 × 0.95, 6-month = 1-month × 6 × 0.9, rounded down to 10 yen.

→ `200`, `Cache-Control: public, max-age=3600`, options cheapest IC fare first:
```json
{ "from": "shibuya", "to": "ueno",
  "options": [
    { "id": "tokyo-metro", "operator": "TokyoMetro", "lines": ["metroGinza"], "ticketFare": 260, "icFare": 252,
      "commuterPass": { "oneMonth": 9590, "threeMonths": 27330, "sixMonths": 51780 }, "distanceKm": null,
      "source": "odpt", "estimate": true, "tableVersion": "tokyo-subway-2026-estimate" },
    { "id": "jr-east", "operator": "JR-East", "lines": ["yamanote"], "ticketFare": 260, "icFare": 253,
      "commuterPass": { "oneMonth": 7700, "threeMonths": 21940, "sixMonths": 41580 }, "distanceKm": 12.2,
      "source": "table", "estimate": true, "tableVersion": "jreast-kansen-2026-03-estimate" }
  ],
  "notes": ["JR East fares are estimates from a fare-band table on the shortest route.",
            "Subway commuter-pass prices are estimates from fare-band tables."],
  "generatedAt": "2026-12-18T12:00:00.000Z" }
```
`id` is one of `jr-east, tokyo-metro, toei, tokyu, keikyu, sotetsu, yokohama-municipal, minatomirai`;
`lines` are the operator's line ids serving both stations (else those at either end). `estimate: true`
means some number comes from a hand-entered table: the app writes "≈".

Errors: `400 invalid_query` (bad slug, `from` = `to`); `404 {"error":"unknown_station"}` for a slug no
operator here serves; `404 {"error":"no_fare"}` when nothing prices the pair (different operators only,
ODPT down for a subway-only pair, beyond the JR table). Fails soft: a failing ODPT feed only removes
that operator's option. Information only: never touches an alarm.

## `GET|POST /v1/cron/tick`

Runs one history recording pass now (and wakes a sleeping free instance). `Authorization: Bearer
<CRON_TOKEN>`; `404` when `CRON_TOKEN` is unset, `401` on a wrong token. Called every 10 min by
`.github/workflows/history-cron.yml`.
```json
{ "ok": true, "storage": "postgres",
  "result": { "observedAt": "…", "lines": 49, "trains": 14, "weather": 0, "notices": 0, "positions": 0, "errors": [], "durationMs": 812 } }
```
`ok` is `false` when part of the pass failed (`errors` lists what); the status is still `200`.
`positions` counts `train_positions` rows: a train's row is stored when its operator station, delay or
direction changed since its last row, or after 30 min unchanged (wave 2). Expect roughly 100-200k rows a
day with the 5-min pass; the table has no retention job yet.

## `GET /healthz`
→ `200 {"ok": true}`
