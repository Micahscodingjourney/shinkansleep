# Shinkansleep backend API

Base URL: configurable in the app; default `http://localhost:8787`.
All dates are ISO-8601 UTC. All responses are JSON. CORS is enabled for all origins.
Line ids are the `ShinkansenLine` raw values:
`tokaido, sanyo, kyushu, tohoku, yamagata, akita, joetsu, hokuriku, hokkaido, nishiKyushu`.

## `LineStatus`

| Field | Type | Notes |
|---|---|---|
| `line` | string | line id |
| `kind` | `"normal" \| "delayed" \| "suspended" \| "notice" \| "unknown"` | `notice` = operator message that is neither a delay nor a suspension (e.g. fewer cars) |
| `delayMinutes` | int \| null | best estimate (largest number in the operator text); `null` when the source gives none. JR East only reports delays ≥ 30 min. |
| `message` | string \| null | operator text (English when available) or an explanation for `unknown` |
| `source` | string | `jrwest`, `jrcentral`, `jrkyushu`, `jrhokkaido`, `jreast`, `odpt`, `mock`, or `none` |
| `fetchedAt` | string | when the backend fetched the source data. May be up to 10 min old if the source is briefly failing; the app must treat data older than 10 min as stale. |

`unknown` means "do not shift the alarm" (no feed for this line, source failing, or ambiguous).

## `GET /v1/status`

All lines, always all ten. Cached server-side for 60 s.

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

## `GET /healthz`
→ `200 {"ok": true}`
