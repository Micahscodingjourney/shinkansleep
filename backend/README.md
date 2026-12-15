# Shinkansleep backend

Small TypeScript (Node 22) service that tells the Shinkansleep iOS app whether a Shinkansen
line is running late, and sends a **silent APNs push** when a registered line's status changes
in the 2 hours before the user's normal wake time. API contract: [`../docs/API.md`](../docs/API.md)
(source of truth: [`../docs/ARCHITECTURE.md`](../docs/ARCHITECTURE.md)).

Stack: [Hono](https://hono.dev) + `@hono/node-server`, `cheerio` (HTML parsing), `zod`
(validation), `vitest`. APNs uses only `node:http2` + `node:crypto`.

## Run

```bash
npm install
npm run dev          # tsx watch, http://localhost:8787
npm test             # vitest
npm run typecheck    # tsc --noEmit
npm run build && npm start   # compiled (dist/)
```

Demo without network, forcing a delay:

```bash
MOCK_STATUS='{"tohoku":{"kind":"delayed","delayMinutes":25,"message":"Snow near Sendai"}}' \
DISABLE_PROVIDERS=jreast npm run dev
curl localhost:8787/v1/status/tohoku
```

## Environment variables

| Var | Default | Purpose |
|---|---|---|
| `PORT` | `8787` | HTTP port |
| `MOCK_STATUS` | – | JSON statuses that override real providers (demos/tests). Object form `{"tohoku":{"kind":"delayed","delayMinutes":25,"message":"…"}}` or array form `[{"line":"tohoku","kind":"suspended"}]`. Invalid JSON aborts startup. |
| `DISABLE_PROVIDERS` | – | Comma list of providers to turn off: `jreast`, `odpt`, `unsupported`, `mock` |
| `ODPT_CONSUMER_KEY` | – | Enables the ODPT `odpt:TrainInformation` provider. Skipped when unset. |
| `APNS_KEY_ID` | – | APNs auth key id (10 chars) |
| `APNS_TEAM_ID` | – | Apple developer team id |
| `APNS_KEY_P8` | – | Contents of the `.p8` key (PEM). Real newlines or literal `\n` both work. |
| `APNS_BUNDLE_ID` | `com.shinkansleep.app` | `apns-topic` |
| `APNS_ENV` | `sandbox` | `sandbox` or `production` |
| `PUSH_INTERVAL_MS` | `60000` | Push scheduler tick (min 30000) |
| `SUPPORT_EMAIL` | — | Contact address shown on `/privacy` and `/support` (the App Store listing links there) |

If any of `APNS_KEY_ID`/`APNS_TEAM_ID`/`APNS_KEY_P8` is missing the server uses the
**DryRunPusher**, which logs pushes instead of sending them.

## How it works

```
providers (priority order)          aggregator (60 s cache)         HTTP (Hono)
  MockProvider      (MOCK_STATUS)  ─┐                              GET /v1/status
  JrEastProvider    (HTML scrape)  ─┼─► StatusAggregator ─────────► GET /v1/status/:line
  OdptProvider      (if key)       ─┤     one status per line       POST /v1/devices ─► DeviceStore
  UnsupportedProvider (JRC/W/K)    ─┘            │                                        │
                                                 └──── PushScheduler (60 s) ◄────────────┘
                                                          └─► ApnsPusher | DryRunPusher
```

- **Merging:** for each line, the first provider (in the order above) with a non-`unknown`
  answer wins; otherwise `unknown`. Every line id is always present.
- **Failure handling:** each provider has a 10 s timeout. If one throws, its last good result is
  reused for up to 10 min (keeping the original `fetchedAt`, so the app can judge staleness),
  after which its lines become `unknown`. Endpoints never 500 because of a provider.
- **JR East parser** (`src/providers/jreast.ts`): structure-agnostic. For each line it finds the
  element naming "<Line> Shinkansen" (EN, macrons, or JA), climbs to the largest ancestor that
  names no other line, and classifies that block's text + icon `alt`/`title`
  (suspended > delayed > normal > notice). Delay minutes come from phrases like "delayed by up to
  40 minutes", "30 minutes or more", "1 hour 20 minutes", "最大40分". A line missing from the page is
  `unknown`; a page with no recognizable lines throws (→ fail safe). Hokkaido copies Tōhoku unless
  listed on its own. Note JR East only reports delays ≥ 30 min.
- **Push change detection** (`src/push/scheduler.ts`): per device + line, compares
  `kind:delayMinutes` with what was last pushed (initial assumption: normal). A device's lines are
  checked only while a plan's `normalWakeAt` is within the next 2 h. `unknown` is pushed only when it
  replaces a previously pushed non-normal state. Tokens APNs reports as `410`/`BadDeviceToken`/
  `Unregistered` are dropped; plans more than 1 h past their wake time are pruned.
- **Device store** is in-memory behind the `DeviceStore` interface (`src/store/devices.ts`);
  registrations are lost on restart. The app re-registers on launch and plan changes; swap in
  Redis/Postgres by implementing the four methods.

Being polite to JR East: at most one request per 60 s per instance (aggregate cache +
in-flight de-duplication), `User-Agent: Shinkansleep/0.1 (status checker)`, no retry loops.

## Deploy

Single small instance, no disk. Run **one** instance (the store and push dedupe state are
in-memory; multiple instances would send duplicate pushes and each scrape JR East).

**Fly.io**
```bash
fly launch --no-deploy --internal-port 8787     # uses the Dockerfile; pick region nrt (Tokyo)
fly secrets set APNS_KEY_ID=… APNS_TEAM_ID=… APNS_ENV=production APNS_KEY_P8="$(cat AuthKey_XXXX.p8)"
fly scale count 1 && fly deploy
```
Keep a machine always running (`min_machines_running = 1`, `auto_stop_machines = false`)
or the push scheduler stops while idle.

**Render**: New → Web Service → Docker, root dir `backend/`, health check path `/healthz`,
add the env vars above as secrets. Use a paid instance (free instances sleep → no pushes).

## Layout

```
src/
  server.ts            entry: wiring, scheduler start, graceful shutdown
  app.ts               Hono routes + zod validation (createApp is test-friendly)
  aggregator.ts        StatusAggregator (cache, timeouts, fallback, merge)
  config.ts services.ts  env parsing, provider/pusher factories
  types.ts             LineId / LineStatus (mirror of the Swift Core models)
  providers/           jreast, odpt, unsupported, mock, text (classify + delay extraction)
  push/                scheduler, apns (HTTP/2 + ES256 JWT), dryrun
  store/devices.ts     DeviceStore interface + InMemoryDeviceStore
test/                  vitest suites; fixtures/jreast-shinkansen.html
```

## Known gaps / TODO
- `test/fixtures/jreast-shinkansen.html` is **reconstructed**, not a real capture (the build
  sandbox could not reach traininfo.jreast.co.jp). Replace it with a real capture
  (`curl -A "Shinkansleep/0.1 (status checker)" https://traininfo.jreast.co.jp/train_info/e/shinkansen.aspx`)
  and check `npm test` plus `curl localhost:8787/v1/status` against the live page before launch.
- Tōkaidō / San'yō / Kyūshū / Nishi-Kyūshū: no public feed → always `unknown` (`UnsupportedProvider`).
- ODPT railway ids for Shinkansen are matched by name pattern (`…TohokuShinkansen`); verify
  against real ODPT data once a key is available.
- Native `fetch` ignores `HTTPS_PROXY`; if deploying behind an egress proxy, add an undici
  `ProxyAgent` dispatcher.
- No auth/rate limiting on `POST /v1/devices` yet (consider App Attest or a shared secret).
