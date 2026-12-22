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
| `DISABLE_PROVIDERS` | – | Comma list of providers to turn off: `jrwest`, `jrcentral`, `jrkyushu`, `jrhokkaido`, `jreast`, `jreast-kanto`, `private-rail`, `odpt`, `odpt-public`, `mock` |
| `ODPT_CONSUMER_KEY` | – | Enables the keyed ODPT `odpt:TrainInformation` provider (api.odpt.org; free registration at developer.odpt.org), used for Tokyo Metro, Toei and the Yokohama Blue Line. The keyless `odpt-public` provider (api-public.odpt.org) always runs. |
| `APNS_KEY_ID` | – | APNs auth key id (10 chars) |
| `APNS_TEAM_ID` | – | Apple developer team id |
| `APNS_KEY_P8` | – | Contents of the `.p8` key (PEM). Real newlines or literal `\n` both work. |
| `APNS_BUNDLE_ID` | `com.shinkansleep.app` | `apns-topic` |
| `APNS_ENV` | `sandbox` | `sandbox` or `production` |
| `PUSH_INTERVAL_MS` | `60000` | Push scheduler tick (min 30000) |
| `SUPPORT_EMAIL` | — | Contact address shown on `/privacy` and `/support` (the App Store listing links there) |
| `DATABASE_URL` | – | Postgres connection string (e.g. Neon/Supabase free tier, include `?sslmode=require`). Enables durable delay history + crowd reports; migrations run at startup. If unset or unreachable the server logs it and keeps history in memory. |
| `HISTORY_INTERVAL_MS` | `300000` | Delay-history recorder pass interval (min `60000`) |
| `POSITIONS_INTERVAL_MS` | `60000` | ODPT train-position poll for the early trouble detector (min `20000`; `0` = no polling, `/v1/positions` still fetches on demand) |
| `POSITIONS_RETENTION_DAYS` | `7` | Days of `train_positions` kept in Postgres (pruned hourly; 1-90) |
| `HISTORY_LINE_HEARTBEAT_MS` | `0` | `0`: store all 49 lines every pass. Set e.g. `3600000` to store line rows only on change plus an hourly heartbeat (saves database space) |
| `HISTORY_FILE` | – | Without a database: also append history to this JSONL file and reload it on start (dev only; Render's disk is ephemeral). Unset → memory only (bounded ring buffer, 50 000 rows per table). |
| `HISTORY_EXPORT_TOKEN` | – | Bearer token (at least 32 characters) for `GET /v1/history/export` (NDJSON for model training). Unset → the endpoint answers 404. |
| `CRON_TOKEN` | – | Bearer token (at least 32 characters, e.g. `openssl rand -hex 32`; shorter values are refused) for `/v1/cron/tick` (runs one recording pass; used by the `History cron` workflow). Unset → 404. |
| `ADMIN_TOKEN` | – | Bearer token (at least 32 characters) for `POST /v1/admin/retrain` and `GET /v1/admin/model` (nightly `Nightly retrain` workflow). Unset → 404. |
| `ANTHROPIC_API_KEY` | – | Enables the Claude disruption analyst (`GET /v1/disruptions/:line`). Unset → the rule-based analyst only. Keep it a Render secret; never commit it. |
| `ANTHROPIC_MODEL` | `claude-opus-5-5` | Model for the analyst. Opus/Sonnet/Fable models get the server-side refusal fallback. |
| `AI_MAX_CALLS_PER_HOUR` | `30` | Claude analyses per hour across all lines (token bucket); `0` disables Claude calls. |
| `ML_TRAIN_DAYS` | `120` | Days of history per nightly retrain (14-366). Training is bounded to 60 000 rows. |
| `OPEN_METEO_API_KEY` | – | Wave 2 (risk): commercial Open-Meteo key. Set → the suspension-risk forecasts (`/v1/risk`) use `customer-api.open-meteo.com`; unset → the free, non-commercial `api.open-meteo.com`. See docs/API.md, licences. |

If any of `APNS_KEY_ID`/`APNS_TEAM_ID`/`APNS_KEY_P8` is missing the server uses the
**DryRunPusher**, which logs pushes instead of sending them.

## How it works

```
providers (priority order)          aggregator (60 s cache)         HTTP (Hono)
  MockProvider       (MOCK_STATUS) ─┐                              GET /v1/status
  JrWestProvider     (JSON)        ─┤                              GET /v1/status/:line
  JrCentralProvider  (JSON)        ─┼─► StatusAggregator ─────────► POST /v1/devices ─► DeviceStore
  JrKyushuProvider   (XML)         ─┤     one status per line                            │
  JrHokkaidoProvider (JSON)        ─┤            │                                        │
  JrEastProvider     (HTML scrape) ─┤            │                                        │
  JrEastKantoProvider (HTML)       ─┤            │                                        │
  OdptProvider       (if key)      ─┤            │                                        │
  OdptProvider public (no key)     ─┘            │                                        │
                                                 └──── PushScheduler (60 s) ◄────────────┘
                                                          └─► ApnsPusher | DryRunPusher
```

- **Sources** (all official operator pages; each page loads these files itself):

  | Line(s) | Operator | URL | Notes |
  |---|---|---|---|
  | Sanyō, Hokuriku (Jōetsumyōkō–Tsuruga) | JR West | `trafficinfo.westjr.co.jp/api/v1/trafficinfo.json` | incidents with condition (一部列車遅延, 運転見合わせ…) and text; minutes from text |
  | Tōkaidō (+ Sanyō, Kyūshū through trains) | JR Central | `traininfo.jr-central.co.jp/shinkansen/var/train_info/{service_status,train_location_info,suspension_info,ti01_ja}.json` | every running train's delay; line is `delayed` when the median train is ≥ 5 min late |
  | Kyūshū, Nishi-Kyūshū | JR Kyushu | `www.jrkyushu.co.jp/trains/info/data/IDS2Web.xml` (+ `shin.txt`, `nishi.txt`) | area flag + notice text |
  | Hokkaido | JR Hokkaido | `www3.jrhokkaido.co.jp/webunkou/json/senku/senku_24_en.json` | only cancellations / 30+ min delays |
  | Tōhoku, Yamagata, Akita, Jōetsu, Hokuriku (Tokyo side) | JR East | `traininfo.jreast.co.jp/train_info/e/shinkansen.aspx` | HTML; only 30+ min delays |

  Google, Yahoo and NAVITIME are deliberately not used (their terms forbid scraping).
- **Merging:** for each line, in the order above: the first `delayed`/`suspended` answer wins
  (two operators can see the same line, e.g. Hokuriku, and a disruption must not be hidden by the
  other's "normal"); otherwise the first `normal`/`notice`; otherwise `unknown`. `MOCK_STATUS`
  always wins. Every line id is always present.
- **Failure handling:** each provider has a 10 s timeout. If one throws, its last good result is
  reused for up to 10 min (keeping the original `fetchedAt`, so the app can judge staleness),
  after which its lines become `unknown`. Endpoints never 500 because of a provider.
- **JR East Kanto parser** (`src/providers/jreastKanto.ts`): Tokyo-area commuter lines from
  `train_info/e/kanto.aspx`. Rows are matched by exact English name (so the commuter "Tōkaidō Line"
  never maps to the Shinkansen); a line listed several times keeps its most severe row. The status
  class (`normal`/`delay`/`adjust`=suspended/`info`=notice) decides the kind.
- **Tokyo subway** (Tokyo Metro, Toei) and the Yokohama Blue Line come from ODPT (`src/providers/odpt.ts`), matched by exact
  `odpt.Railway:Operator.Line` id. Lines no source reports stay `unknown`, so alarms ring on time.
- **Tōkyū, Keikyū, Sōtetsu, Minatomirai** are not in ODPT; `src/providers/privateRail.ts` reads each operator's own
  feed (tokyu.co.jp/unten/unten2.json, unkou.keikyu.co.jp, cdn.sotetsu.co.jp/unkou/dat/train_status1_v2.json,
  mm21railway.co.jp). One operator failing only makes its own lines `unknown`.
- **JR East parser** (`src/providers/jreast.ts`): reads the page's `.rosenBox` rows (one per line)
  when present. Otherwise it falls back to a structure-agnostic scan: for each line it finds the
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

## Delay history (training data for the ML/AI features)

`HistoryRecorder` (`src/history/recorder.ts`) runs every `HISTORY_INTERVAL_MS` (and on each
`/v1/cron/tick`) and writes to a `HistoryStore`:

| Table / row type | What | Stored when |
|---|---|---|
| `line_observations` / `LineObservation` | each line's merged `LineStatus`, all 49 lines (Shinkansen, JR East Kanto, ODPT subway and private lines) | every pass (`change` when kind, delay, source or message with digits ignored changed, else `heartbeat`); with `HISTORY_LINE_HEARTBEAT_MS` > 0 only on change plus a heartbeat after that long |
| `train_observations` / `TrainObservation` | every running JR Central train (Tōkaidō, Sanyō, Kyūshū through trains): type/name, number, direction, delay, station, at/between | first sighting, delay or line changed; else 30-min heartbeat |
| `weather_observations` / `WeatherObservation` | Open-Meteo current temperature, precipitation, snowfall, wind, gusts, WMO code at 19 points along the lines (one call, no key, 10 s timeout, at most every 15 min) | Open-Meteo reading changed (15-min resolution), or went missing/returned; failures are stored as `missing: true` rows |
| `notice_observations` / `NoticeObservation` | operator message texts (corpus for retrieval over past incidents) | once per distinct (line, source, text) |
| `crowd_reports` / `CrowdReport` | `POST /v1/reports` (hashed device id) | every accepted report |
| `train_positions` / `PositionObservation` | wave 2 hook: per-train positions from a `PositionSource` | every pass, when a source is configured (none in wave 1, so the table stays empty) |

`reason` is `change` or `heartbeat`, so a gap in the data means "recorder was down", not "no
change". Every pass is fail-safe: a failing provider, weather call or database is logged and
reported in the pass result; it never throws and never affects `/v1/status`.

Storage: **Postgres** when `DATABASE_URL` is set (`PostgresHistoryStore`; versioned idempotent
migrations under an advisory lock; parameterized queries only), else `MemoryHistoryStore`
(memory ring buffer, optional JSONL `HISTORY_FILE`). Training jobs read with
`HistoryStore.iterate({from, to}, {types})` (streams, keyset-paginated in Postgres) or remotely
with `GET /v1/history/export`.

**Render free plan:** the disk is ephemeral and the instance sleeps after ~15 min idle.
- For history that survives restarts/deploys, create a free external Postgres (e.g.
  [Neon](https://neon.tech) or [Supabase](https://supabase.com) free tier) and set `DATABASE_URL`
  on Render to its connection string (with `sslmode=require`). Without it history lives in memory
  and is lost on every spin-down.
  On Supabase, migrations turn on row level security with no policies, so the project's public REST API
  can't read or write these tables. The Security Advisor's "RLS enabled, no policy" info notes are expected.
- To keep recording while nobody uses the app, set `CRON_TOKEN` on Render and the repository
  secrets `SHINKANSLEEP_URL` (`https://shinkansleep.onrender.com`) and `CRON_TOKEN` (same value) in
  GitHub → Settings → Secrets and variables → Actions. `.github/workflows/history-cron.yml` then
  calls `/v1/cron/tick` every 10 min (GitHub runs schedules only from the default branch, may delay
  them by a few minutes, and pauses them after 60 days without repository activity). Keeping one
  free instance awake uses ~744 of the 750 free instance-hours per month.
- Optional: set `HISTORY_EXPORT_TOKEN` to download training data:
  `curl -H "Authorization: Bearer $TOKEN" "https://shinkansleep.onrender.com/v1/history/export?from=2026-12-01&to=2026-12-15" > history.ndjson`

Size estimate: lines ≈ a few hundred rows/day, trains ≈ 1–3 k/day, weather ≈ 1.8 k/day, so well
under a free tier's 0.5 GB for years.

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
add the env vars above as secrets. Use a paid instance (free instances sleep → no pushes), or on
the free plan set up the history cron keep-alive and an external Postgres (see *Delay history*).

## Layout

```
src/
  server.ts            entry: wiring, scheduler start, graceful shutdown
  app.ts               Hono routes + zod validation (createApp is test-friendly)
  aggregator.ts        StatusAggregator (cache, timeouts, fallback, merge)
  config.ts services.ts  env parsing, provider/pusher factories
  types.ts             LineId / LineStatus (mirror of the Swift Core models)
  providers/           jrwest, jrcentral, jrkyushu, jrhokkaido, jreast, jreastKanto, odpt, mock, http, text
  push/                scheduler, apns (HTTP/2 + ES256 JWT), dryrun
  store/devices.ts     DeviceStore interface + InMemoryDeviceStore
  history/             HistoryStore (store.ts: interface + MemoryHistoryStore; postgres.ts:
                       PostgresHistoryStore + migrations), HistoryRecorder, row types, routes
  reports/             crowd reports: ReportStore (memory/Postgres), ReportService (rate limit,
                       dedupe), summarizeReports, routes
  weather/openMeteo.ts Open-Meteo client + locations along the lines
  ml/                  delay model: labels, features, ordinal fit, calibration, backtest, predictor
  ai/                  disruption analyst (Claude loop + rules), retrieval, survival, crowd fusion
eval/                  npm run eval harness, golden disruption scenarios, ML CLI
test/                  vitest suites; fixtures/ = real captures from each operator (2026-12-15);
                       fixtures/openmeteo is in Open-Meteo's documented response format
                       Postgres tests run only with TEST_DATABASE_URL=postgres://… (throwaway DB)
```

## Delay prediction and AI (docs/AI.md)

- `src/ml/`: ordinal (proportional-odds, interval-censored) delay model trained in-process by
  Newton-MAP with a prior centred on the heuristic model, per-horizon Platt/isotonic calibration,
  Venn-Abers intervals, rolling-origin backtest against climatology and the prior, ship gate and
  regression guard, optional GBDT challenger. Artifacts live in Postgres `kv_store`
  (`ml:delay:latest`); without one, `GET /v1/forecast` serves the heuristic prior (`source: "prior"`).
- `src/ai/`: incidents from history, cause classifier, BM25 + reciprocal-rank-fusion retrieval,
  Kaplan-Meier clearance times, a Claude tool-using agent loop with strict tools, a terminal
  `submit_analysis` tool, prompt caching, a grounding validator and a rule-based fallback; crowd fusion
  with reporter reputation (`GET /v1/crowd/:line`).
- `eval/`: `npm run eval` (offline, runs in CI): synthetic backtest table, analyst on 40 golden
  scenarios replayed from `test/fixtures/llm/`, adversarial fallbacks, retrieval recall@5/MRR, crowd
  simulations, grounding vectors; writes `reports/eval-<date>.json`, exits non-zero on a failed gate.
  `npm run eval:record` re-records fixtures with the real API (needs `ANTHROPIC_API_KEY`;
  `-- --simulate` records the scripted policy instead); `npm run eval:live` measures latency, tokens
  and cost against the API. `npm run ml:backtest -- --from D --to D` and `npm run ml:train` run on the
  real history in `DATABASE_URL`.
- The checked-in fixtures were produced by the scripted policy (`producer: "simulated"` in each file):
  they exercise the loop, tools and validator in CI, not Claude's quality. Run `npm run eval:record`
  once with a key to replace them with real transcripts.

## Known gaps / TODO
- JR East's and JR Kyushu's CDN (Akamai) answers `curl` with "Access Denied" but serves Node's
  `fetch`; to re-capture a fixture use Node, not curl.
- The operator JSON formats are undocumented. Each parser validates the shape (zod) and throws on
  surprises, so a format change shows up as `unknown` for that line, never as a wrong delay.
- Line-level only: a "40 min" delay may apply to a few trains. The app caps extra sleep.
- ODPT railway ids for Shinkansen are matched by name pattern (`…TohokuShinkansen`); verify
  against real ODPT data once a key is available.
- Not yet checked against live ODPT data (the dev sandbox can't reach odpt.org): which operators
  api-public.odpt.org serves without a key, and the exact Minatomirai / Tokyo Monorail railway ids.
- Native `fetch` ignores `HTTPS_PROXY`; if deploying behind an egress proxy, add an undici
  `ProxyAgent` dispatcher.
- No auth/rate limiting on `POST /v1/devices` yet (consider App Attest or a shared secret).
