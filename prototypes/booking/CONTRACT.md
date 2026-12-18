# Booking prototype: module contract

Status: 2026-12-17. This prototype lives ONLY in `prototypes/booking/`. Nothing here is part of
the iOS app target, the backend, or `ios/project.yml`. No real booking, no payment, no calls to
operator systems. Fares and timetables are modelled from published rules (sources in
`RESEARCH.md` and in comments), seat availability is simulated with a seeded RNG.

Everything is plain ES modules (`.js` + JSDoc types), no build step, so the same files run in
vitest (Node 22) and directly in the browser page (`index.html` imports them by relative path).
No Node-only APIs in `engine/` or `ai/`. No dependencies at runtime. Deterministic: same input
-> same output (seeded RNG in `engine/rng.js`, never `Math.random`, never `Date.now()` inside
engine functions: time is always passed in).

Time convention: `date` is a local Japan date string `YYYY-MM-DD`. Times are integer minutes
since 00:00 of that date (`depMin`, `arrMin`; may exceed 1440 for after-midnight). Helper
`fmt(min) -> "HH:MM"` in `engine/time.js`.

Money: integer yen.

Scope: Tokaido + Sanyo Shinkansen corridor (Tokyo <-> Hakata). That is the Tokyo -> Kyoto
corridor and the corridor the leading ticketless system covers. Other corridors are listed as
future work in README.

## Folder layout

```
prototypes/booking/
  CONTRACT.md            this file
  README.md              what it is, how to run, what is real vs modelled
  RESEARCH.md            how JP rail ticketing works (research agent)
  index.html             the interactive prototype page (UI agent)
  web/                   app.js, styles.css, ui helpers (UI agent)
  engine/                pure booking engine (engine agent)
  ai/                    AI trip concierge (AI agent)
  test/                  vitest tests: engine.*.test.js, ai.*.test.js
  package.json           { "type":"module", devDependencies: vitest } ; "test": "vitest run"
```

## engine/ (owner: engine agent)

### engine/time.js
- `fmt(min:number): string` -> "06:05" (mod 1440, zero padded)
- `parseHHMM(s:string): number|null`
- `addDays(date:string, n:number): string`, `weekday(date:string): 0..6` (0 = Sunday)

### engine/rng.js
- `seeded(seedString): () => number` (mulberry32 over a string hash)

### engine/stations.js
```
Station = { id, en, ja, kana, km, line: 'tokaido'|'sanyo', stops: { nozomi, hikari, kodama, mizuho, sakura } (booleans),
            exits?: { [exitName]: { car: number, note } } }   // which car is nearest the main exit/transfer
```
- `STATIONS: Station[]` Tokyo .. Hakata in order, real operating km (Tokyo=0, Shin-Osaka=552.6, Hakata=1174.9 approx; cite source).
  Ids match the iOS StationCatalog ids: "tokyo", "shinagawa", "shin-yokohama", "odawara", "atami", "mishima",
  "shin-fuji", "shizuoka", "kakegawa", "hamamatsu", "toyohashi", "mikawa-anjo", "nagoya", "gifu-hashima",
  "maibara", "kyoto", "shin-osaka", "shin-kobe", "nishi-akashi", "himeji", "aioi", "okayama", "shin-kurashiki",
  "fukuyama", "shin-onomichi", "mihara", "higashi-hiroshima", "hiroshima", "shin-iwakuni", "tokuyama",
  "shin-yamaguchi", "asa", "shin-shimonoseki", "kokura", "hakata".
- `findStation(query:string): Station|null` en/ja/kana/romaji with or without macrons, case-insensitive, small typos (edit distance <= 1 for len >= 5).
- `stationById(id): Station`
- `direction(fromId, toId): 'down'|'up'` (down = away from Tokyo)

### engine/places.js
```
Place = { id, en, ja, kind: 'home'|'poi', stationId, minutes, via, note? }
```
- `PLACES: Place[]` ~25 entries. First-mile homes to a Shinkansen station (e.g. Shibuya -> Tokyo 25 min via
  Yamanote/Chuo, Shinjuku, Ikebukuro, Yokohama -> Shin-Yokohama, Kichijoji, Omiya...) and last-mile POIs at the
  far end (Kyoto: Fushimi Inari, Kiyomizu-dera, Kinkaku-ji, Arashiyama, Gion; Osaka: Dotonbori, USJ, Osaka Castle;
  Hiroshima: Peace Park, Miyajima; Nagoya, Kobe, Hakata examples). `minutes` is door-to-platform or
  platform-to-door including walking/transfers, `via` short route text.
- `findPlace(query): Place|null`

### engine/timetable.js
```
Train = { id: 'nozomi-21', type: 'nozomi'|'hikari'|'kodama'|'mizuho'|'sakura', number, name: 'Nozomi 21',
          fromId, toId, depMin, arrMin, durationMin, stops: [{ stationId, arrMin|null, depMin|null }],
          originId, terminusId, consist: 'N700S', cars: 16|8 }
```
- `trainsBetween(date, fromId, toId, { afterMin=0, beforeMin=1440*1.25 }): Train[]` sorted by depMin.
  Deterministic pattern timetable that mirrors the real standard pattern (e.g. westbound from Tokyo: Nozomi
  roughly every 10 min at peak with up to 12/h on the line, Hikari 2/h, Kodama 2/h; first departures ~06:00,
  last Nozomi to Shin-Osaka ~21:24). Running times realistic: Tokyo -> Kyoto Nozomi ~2h12-2h15, Hikari ~2h40,
  Kodama ~3h40+. Trains must only stop where the type stops. Mizuho/Sakura only Shin-Osaka <-> Hakata.
  Document the pattern + sources in comments. Weekend/holiday has extra morning Nozomi.
- `trainById(date, id): Train|null`

### engine/fares.js
```
Product = 'standard' | 'smartex' | 'ex-reserve' | 'ex-hayatoku-21' | 'ex-hayatoku' | 'ex-green-hayatoku' | 'platt-kodama'
SeatClass = 'nonreserved' | 'reserved' | 'green' | 'gran'
Quote = { product, productName, seatClass, eligible: boolean, reason?: string, perAdult, perChild, total,
          breakdown: [{ label, yen }], bookBy?: string /* e.g. '21 days before' */,
          changeRule: string, refundRule: string, notes: string[] }
```
- `PRODUCTS: { [Product]: { name, summary, requires: string[], changeRule, refundRule } }`
- `baseFare(km): number` JR base fare (運賃) by operating km (business-km fare table; cite).
- `expressFee(fromId, toId, trainType, seatClass, season): number` (特急料金 incl. Nozomi/Mizuho extra,
  seasonal +-200/+400 for reserved, green fee). `season(date): 'offpeak'|'regular'|'peak'|'peakest'`.
- `quote({ fromId, toId, train, seatClass, product, passengers:{adults, children}, date, bookingDate }): Quote`
  Child = half (rounded down to 10 yen) per component. Eligibility rules: e.g. EX hayatoku 21 needs booking >= 21 days
  ahead, limited trains (06:00-06:59 Nozomi etc. as published), limited seats (model as seeded quota), Platt Kodama
  only Kodama, includes drink coupon, etc. Use the best published numbers you can verify; when a number is a model,
  say so in `notes`.
- `bestQuotes(args without product): Quote[]` all products, eligible first, cheapest first.
- Required anchor (test it): Tokyo -> Kyoto, Nozomi, reserved, standard ticket, regular season, adult = the published
  fare (expected ~14,170-14,770 yen; verify the 2026 number and cite it).

### engine/seats.js
```
Seat = { id: '7-12E', car, row, letter: 'A'|'B'|'C'|'D'|'E', cls: SeatClass, taken: boolean,
         features: Array<'window'|'aisle'|'middle'|'fuji'|'oversized'|'nearDoor'|'outlet'|'quietZone'|'tableRow'|'s-work'> }
Car = { no, cls: SeatClass, rows: number, letters: string[], seats: Seat[], note? }
```
- `seatMap(train, date, { seed? }): Car[]` 16-car N700S layout (cars 1-3 non-reserved on Nozomi, 8-10 Green with A-B/C-D,
  ordinary 3+2 A-B-C / D-E; last row of each ordinary car = oversized-baggage seats; car 7 S Work on Nozomi).
  Taken seats simulated: occupancy depends on hour (morning/evening peak busier), weekday/weekend and season.
- `fujiSide(fromId, toId): 'E'|'A'|null` Mt Fuji visible between Mishima and Shin-Fuji (E side going west).
- `recommendSeats(cars, prefs, { fromId, toId, together=1 }): Recommendation[]`
  `prefs = { window?, aisle?, fuji?, oversized?, quiet?, nearExitAt?: stationId, cls?: SeatClass }`
  `Recommendation = { seatIds: string[], score, reasons: string[] /* codes: 'fuji','window','together','near-exit:kyoto','oversized','quiet' */ }`
  Groups: adjacent seats same row (or 2+2 rows facing for 4).

### engine/risk.js
- `delayRisk(train, date, { weather?: 'clear'|'rain'|'heavy-rain'|'snow'|'typhoon' }): { p10, p30, expectedMin, factors: [{ code, effect }] }`
  Prior model: base rates by line section (Tokaido punctual: mean delay < 1 min), boosted by weather (heavy rain at
  Shizuoka section, snow at Sekigahara between Gifu-Hashima and Maibara), late evening, holidays. Deterministic.
- `missProbability(arrMin, deadlineMin, risk): number` probability the train arrives after `deadlineMin`.

### engine/sleep.js
- `wakePlan({ train, home: Place|null, prepMin = 35, bufferMin = 10 }): { wakeMin, leaveMin, firstMileMin, platformByMin }`
  wake = dep - buffer - firstMile - prep.
- `sleepGain(planA, planB): number` minutes.

### engine/planner.js
```
TripRequest = {
  fromId, toId, date, passengers: { adults, children },
  departAfterMin?, arriveByMin?, seatClass?: SeatClass,
  budgetYen?, homePlaceId?, destPlaceId?,
  prefs: { fuji?, window?, aisle?, quiet?, oversized?, together? },
  priorities: { price, sleep, speed, comfort, reliability },   // weights 0..1
  bookingDate,                                                   // for advance-purchase rules
  return?: { date, departAfterMin?, arriveByMin? }
}
Option = { id, labels: string[] /* 'cheapest','most-sleep','fastest','balanced','fuji','safest' */,
           train, quote: Quote, seats: Recommendation|null, wake, risk, arriveAtDestMin,
           scores: { price, sleep, speed, comfort, reliability, total }, dominated: boolean,
           facts: { [key]: string|number }  // every number the AI may mention, see ai/grounding.js
         }
PlanResult = { request, options: Option[] /* best first, <= 6, Pareto-optimal first */, rejected: [{ trainId, reason }],
               outbound: Option[], inbound?: Option[] }
```
- `plan(request): PlanResult` hard constraints filter (arriveBy incl. last mile, budget, eligibility), then
  multi-objective scoring + Pareto frontier over (price, wake time, arrival, risk, comfort), then label winners.
  `facts` keys are stable snake_case: `dep_time`, `arr_time`, `price_total`, `saving_vs_standard`, `wake_time`,
  `sleep_gain_min`, `p_late_10`, `train_name`, `seat_ids`, `product_name`, `arrive_dest_time`, ...

### engine/rebook.js
- `rebookOptions(booking, disruption, nowMin): { rule, options: [{ train, wake, deltaYen, deltaSleepMin, note }] }`
  `booking = { option: Option, request: TripRequest }`, `disruption = { delayMin, cancelled? }`.
  Encodes published rules: change before departure free on ticketless products (once for discount products as published),
  delay >= 120 min at arrival -> express fee refund, cancellations -> full refund or free change. Cite.

### engine/index.js
Re-exports everything above.

### Engine as implemented (2026-12-17): additions and deviations
Everything above is implemented with the listed signatures. All changes are **additive**; nothing listed
above was removed or renamed.
- New module `engine/calendar.js`: `season(date)` (also re-exported from `fares.js` as specified),
  `seasonAdjustment(season)`, `daysOffRun(date)`.
- `time.js` also exports `fmtDuration(min) -> "2h14"`, `daysBetween(a, b)`, `oneMonthBefore(date)`,
  `isHoliday(date)`, `isWeekendOrHoliday(date)` (JP holidays 2026-2027).
- `rng.js` also exports `hashString(s)` and `unit(key)`.
- `stations.js` also exports `stationIndex(id)`, `stationsBetween(a, b)`, `primaryExit(id)`,
  `normalizeName(q)`, `editDistance(a, b)`. City aliases: "Osaka" -> shin-osaka, "Fukuoka" -> hakata, etc.
- `places.js`: `Place.alt?: { [stationId]: minutes }` (other boarding stations), plus `placeById(id)` and
  `minutesToStation(place, stationId)`. 28 places.
- `timetable.js`: `Train` also has `direction: 'down'|'up'`, `extra: boolean` (demand-driven extra run),
  `supreme: boolean` (has Supreme Class cabins) and `continuesTo?` (Mizuho/Sakura -> kagoshima-chuo).
  Also exports `dayTimetable(date)` and `legOf(train, fromId, toId)`. `trainById(date, id, fromId?, toId?)`
  returns the full run, or the leg when from/to are given.
- `fares.js`: `Product` adds `'ex-family-hayatoku-7'` (EXファミリー早特7). `'ex-hayatoku'` = EX早特7
  (Hikari/Kodama on the Tokaido, Nozomi on Tokaido->Sanyo through trips). `'ex-green-hayatoku'` = EX早特3
  Green. `Quote` adds `model: boolean` (price derived, not published for this pair) and `source: string`.
  `PRODUCTS[p].source` is the rules URL. Also exports `fareKm(fromId, toId)`.
  SeatClass `'gran'` is the line's premium class: on the Tokaido/Sanyo that is the **Supreme Class** private cabin
  (since 2026-10-01, about 12 round trips a day, `train.supreme`), sold only as `smartex` / `ex-reserve`.
  Child prices: per component (base fare and express fee) for `standard`; EX products and Platt Kodama are
  single combined prices, so their child price is half the adult price, rounded down to 10 yen.
- `seats.js`: `Car.occupancy` (0..1), `Recommendation.car`, `prefs.work` (prefer S Work car 7),
  `recommendSeats(..., { limit=5 })`. Also exports `loadFactor(train, date)` and `freeSeats(cars, cls)`.
  `cls: 'nonreserved'|'gran'` -> `[]` (no seat assignment).
- `risk.js`: as specified; `factors[].code` values: `base:tokaido|base:sanyo`, `weather:*`,
  `heavy-rain:shizuoka-section`, `snow:sekigahara`, `late-evening`, `through-train-from-hakata`, `season:*`.
- `sleep.js`: `wakePlan` with `home = null` uses first mile 0. If the home is not near the boarding station
  (no `alt` entry), first mile = `home.minutes + 15`. `sleepGain(a, b) = b.wakeMin - a.wakeMin`.
- `planner.js`: `TripRequest` adds optional `weather`, `windowMin` (default 180: with only `departAfterMin` the
  search covers departures in [departAfter, departAfter + 180]), `prepMin`, `bufferMin`,
  `memberships: Array<'smartex'|'ex'>` (default `['smartex']`; EX予約 prices are offered only with `'ex'`),
  `prefs.nearExitAt`, `prefs.work`. `toId` may be omitted when `destPlaceId` is set. `Option` adds
  `missProbability` (null without arriveBy). `PlanResult` adds `inboundRejected`. Exports `DEFAULT_PRIORITIES`.
  Labels: `balanced`, `cheapest`, `most-sleep`, `fastest`, `fuji` (only if `prefs.fuji` and a Fuji seat
  exists), `safest`. One option can carry several labels.
  `facts` keys (all options): `train_name, train_type, consist, date, from_name, to_name, dep_time, arr_time,
  duration_min, duration_text, arrive_dest_time, last_mile_min, wake_time, leave_time, platform_by_time,
  first_mile_min, sleep_gain_min, product_name, seat_class, price_total, price_per_adult, price_per_child,
  standard_total, saving_vs_standard, adults, children, p_late_10, p_late_30, expected_delay_min,
  occupancy_pct`. When applicable: `book_by, miss_prob_pct, seat_ids, car_no, seat_count, fuji_side,
  dest_name, home_name`. `p_late_*`, `miss_prob_pct` and `occupancy_pct` are integer percents;
  `sleep_gain_min` is relative to the earliest-wake candidate in the search.
- `rebook.js`: `Disruption.lineWide?` (default true for delays: trains queue behind the hold, so an earlier
  train cannot overtake the delay). Returns `{ rule, expressRefundYen, options }`. Each option adds
  `kind: 'keep'|'change'|'refund'`, `meetsArriveBy`, `effectiveDepMin` and `effectiveArrMin`. The ranking is
  deadline first, then least arrival lateness, sleep lost and extra cost. The `keep` option is always
  included when the train still runs.

## ai/ (owner: AI agent)

The AI is NOT a chat window. It is: (1) a one-line "where to?" bar that turns free text or voice
(English, Japanese, mixed) into a structured, editable trip; (2) a planning agent that calls the
engine as tools and returns grounded, labelled plans with one-sentence reasons; (3) a disruption
agent that proposes rebooking. LLM proposes, deterministic code disposes: every LLM output is
schema-validated and grounding-checked, and every feature has a deterministic fallback.

LLM access in the page: the artifact `sample` capability, passed in as a function, so ai/ never touches globals:
```
Sampler = { (input, opts) => Promise<{ text }>, json: (input, opts) => Promise<any> } | null
opts.tools = [{ name, description, inputSchema, execute(input) }]   // page functions the model may call
```
In tests, the sampler is a recorded fake.

### ai/intent.js (as implemented; `INTENT_PROMPT_VERSION = 'intent-v3'`)
- `INTENT_SCHEMA` JSON schema of `IntentDraft` = loose LLM output:
  `{ from, to, date, depart_after, depart_before, arrive_by, arrive_by_is_event, adults, children, seat_class, budget_yen,
     home, destination_place, prefs: { fuji, window, aisle, quiet, oversized, together, near_exit }, priorities: {...}, return: { date, depart_after, arrive_by }|null, notes }`
  Names as heard; `date` is the phrase verbatim ("this Saturday", "明日", "Dec 24"); times "HH:MM" or a phrase ("morning", "朝").
  `arrive_by_is_event: true` = the time is the START of a meeting; code subtracts a 15 min buffer (the model never does arithmetic).
- `validateDraft(raw): IntentDraft` structural validation of model output (throws on garbage / impossible counts).
- `intentPrompt(text, ctx): string` ctx = `{ today: 'YYYY-MM-DD', nowMin?, defaultHomeId? }`. Self-contained, 4 bilingual few-shots, carries promptVersion.
- `resolveIntent(draft, ctx): { request: TripRequest, issues: [{ field, message, severity? }], confidence: {[field]: 0..1} }`
  deterministic: names -> ids (engine `findStation`/`findPlace` + city/POI aliases, POI implies `toId` + `destPlaceId`, home area -> `homePlaceId` + its station),
  dates via `resolveDatePhrase` (this/next/来週/今週 weekday, weekend, tomorrow/明日/明後日, in N days, M/D, Dec 24, 12月24日, the 24th, New Year/Christmas; rolls to next year),
  times via `parseTimePhrase` (10, 10:30, 3pm, 10時半, 午後3時, 夜8時, morning/朝 -> window). Rules: never depart in the past today; gran -> green (+issue, no Gran Class on Tokaido/Sanyo);
  Fuji pref dropped when the route does not pass Mishima-Shin-Fuji (+issue); oversized forces reserved; together=true for parties > 1; window wins over aisle.
- `parseIntentFallback(text, ctx): IntentDraft` rule-based EN+JA+mixed parser (no LLM), typo tolerant. Golden set: 100% field accuracy (282 fields / 77 cases);
  the 20 held-out `ho-*` cases written after the parser scored 97.4% on first run (2 misses, then fixed).
- `understand(text, ctx, sampler, opts?) -> Promise<{ request, issues, confidence, source: 'llm'|'rules', draft, diagnostics: string[], promptVersion }>`
  `opts = { timeoutMs = 6000, onRules?(rulesResult), cache = true }`. Rules run first and `onRules` fires immediately (UI can render chips
  before the model answers); then `sampler.json(prompt, { modelTier: 'quick' })` with timeout; validated; merged (`mergeDrafts`): model values that do
  not resolve (hallucinated station, unreadable date), places the user's text never mentions (evidence check), ISO dates the user never typed, and
  origin/destination that contradict explicit cue words ("from X", "Xから", "X → Y") are replaced by the rules' values; rules fill model gaps.
  An adversarial model (hallucinates every field) leaves golden accuracy at 100% in tests.
  Never rejects. LRU cache (50) keyed on prompt version + today + normalized text.
- Also exported: `resolveDatePhrase(phrase, today, anchor?)`, `parseTimePhrase`, `resolveLocation`, `mergeDrafts`, `parseJsonLoose`, `withTimeout`, `addDaysISO`, `weekdayISO`.

**TripRequest additions produced by ai/ (optional, engine may ignore):** `departBeforeMin` (end of a time-of-day window: "morning" = 06:00-11:00,
"evening" = 17:00-21:00) plus the planner's own `windowMin = departBeforeMin - departAfterMin` so the planner honours the window, `prefs.nearExitAt: stationId` ("near the exit"), `notes: string[]` (`infant`, `wheelchair`, `pet`, `jr-pass`, `day-trip`, `train:nozomi` ... UI hints).

### ai/grounding.js
- `checkGrounded(text, facts, opts?): { ok, violations: string[] }`. `opts = { allowedStations?: id[], allowDisruptionWords?, extraNumbers?, maxLength? }`.
  Every time/yen/percent/duration/date/plain number/number word/kanji numeral in `text` must be backed by `facts` (normalizes "¥14,170", "14170 yen",
  "1万4170円", "6:05", "6:05 am", "6時5分", "7時半", "午後3時", full-width digits, "2 h 15 min", "2時間15分", "half an hour", "twenty-five", "二十五").
  Stations named (en or ja, longest match so 東京都 is not 京都) must appear in fact values or `allowedStations`. Always forbidden: guarantee/definitely/必ず/保証;
  cancel/suspend/運休/運転見合わせ unless `facts.status` is cancelled or `allowDisruptionWords`.
- `fillSlots(template, facts, { lang }): string` `{dep_time}` style; formats by key (`*price*|*yen*|*saving*|*total*` -> "¥14,170"/"14,170円",
  `*_min` -> "25 min"/"1 h 5 min"/"25分", `p_*` -> "8%"). Throws `GroundingError('unknown-slot')`.
- `checkTemplate(template, facts)`: raw model template must contain no number outside slots and only known slots.
- `renderGrounded(template, facts, opts) -> { ok, text } | { ok: false, violations }` = checkTemplate -> fillSlots -> checkGrounded. Used by every LLM path.
- Also: `extractMentions`, `formatFact`, `stationsIn`, `kanjiToNumber`, `allowedFromFacts`.

### ai/concierge.js (`CONCIERGE_PROMPT_VERSION = 'concierge-v2'`, `EXPLAIN_PROMPT_VERSION = 'explain-v2'`)
- `conciergeTools(engine, request, ctx?) -> Tool[]`, ctx = `{ planResult?, selectedId?, registry? }`. Read-only: `search_trains`, `quote_fares`,
  `recommend_seats` (also `fuji_side`, `fuji_time` = when this train passes Fuji, interpolated by km), `delay_risk` (+ `p_miss_deadline` when arriveBy),
  `wake_plan`, `plan_trip` (what-if re-plan with a patch; returns `patch_ref` and deltas vs the selected option: `delta_price_yen`, `delta_sleep_min`, `delta_arrive_min`).
  Every result has `ref` ("r3") and `facts` with keys prefixed by the ref (`r3_price_total`); the model may use those as slots. Errors come back as `{ error }`.
- `explainPlans(planResult, sampler, opts?) -> { headline, perOption: { [optionId]: string }, source: 'llm'|'rules'|'mixed', diagnostics, facts: { [optionId]: facts }, headlineFacts }`
  opts `{ lang: 'en'|'ja', engine, timeoutMs, cache }`. Model (quick tier) writes slot templates per option over that option's facts plus code-computed
  comparative facts (`more_than_cheapest_yen`, `extra_sleep_vs_earliest_min`, `later_than_fastest_min`); each sentence is accepted or replaced by the
  label template individually ('mixed').
- `askConcierge(question, planResult, sampler, opts?) -> { answer, proposedRequestPatch?, patchLabel?, preview?, verdict?: 'yes'|'no'|'depends', source, toolTrace, diagnostics }`
  opts `{ engine, selectedId, lang, timeoutMs }`. Model (default tier) gets the 6 tools; output `{ answer, patch_ref, patch_label, verdict }`; answer is a
  slot template over `sel_*`, `o2_*`, tool facts. `patch_ref` must name a `plan_trip` call that actually ran: the patch shown is the one evaluated, never
  model-written. Patch is applied by the UI only on tap: `applyRequestPatch(request, patch)` (pure). Fallback `routeQuestion` (green/shift/cheaper/faster/
  fuji/risk/wake/luggage/seats) -> same tools -> bilingual templates, including the patch.
- `suggestQuestions(planResult, opts?) -> [{ id, kind, question }]` deterministic, context-aware chips (only when the data makes the answer interesting).
- Also: `normalizePatch`, `applyRequestPatch`, `routeQuestion`, `optionFacts`, `fujiTime`, `createRegistry`.

### ai/disruption.js (`DISRUPTION_PROMPT_VERSION = 'disruption-v2'`)
- `proposeRebook(booking, disruption, nowMin, sampler, opts?) -> { summary, options, recommendedIndex, rule, ruleText, alarm, facts, source, diagnostics }`
  opts `{ engine, lang, timeoutMs }`. `rankRebook` (exported, deterministic): engine `rebookOptions` + a synthesized "stay on the delayed train" option,
  scored by the trip's priorities (sleep gained only while still asleep, lateness, cost, delay/miss risk), hard deadline (`meetsDeadline`) and feasibility
  (`leaveMin >= nowMin`). Options carry `kind: 'stay'|'switch'|'refund'`, `engineKind`, `depMin`/`arrMin` (effective), `sleepGainMin`, `arriveDestMin`, `facts`;
  for 'stay' the `train` is a copy shifted by the delay (`train.delayMin`, original in `scheduledTrain`) so the UI shows real times. 2h+ delays add
  `facts.express_refund_yen` (from engine `expressRefundYen`) and the summary mentions it when staying is recommended.
  `alarm = { current, proposed, deltaMin, applicable, requiresConfirmation: true }` is a proposal only (AI never moves an alarm; not applicable once the alarm has rung).
  Model (quick tier) only words the summary as a slot template; "cancelled" wording rejected for delays.

### ai/evals/
- `intents.golden.json` 77 cases / 282 expected fields (EN, JA, mixed, typos, relative dates, POIs, party sizes, return legs, budgets, luggage, Fuji, meetings), `today` per case.
- Tests: `test/ai.intent.test.js` (golden >= 90%, date/time tables, recorded-fake sampler incl. malformed/hallucinated/computed-date/timeouts/rejections),
  `test/ai.grounding.test.js`, `test/ai.concierge.test.js`, `test/ai.disruption.test.js` (recorded fakes over `test/ai.stub-engine.js`, a test-only
  engine stand-in) and `test/ai.integration.test.js` (the same paths over the real engine).

## web/ + index.html (owner: UI agent)

Phone-first interactive page that imports `./engine/index.js` and `./ai/*.js`. Flow:
1. Where to: one bar ("Kyoto Saturday morning, 2 people, Fuji seat") + mic (artifact `dictation` capability,
   hidden when null) + example chips. Parsed trip appears as editable chips (from, to, date, time window, people,
   class, prefs). Source badge: "AI" or "rules".
2. Plans: 3-6 labelled options on a timeline (wake -> leave home -> depart -> arrive -> destination), price, saving,
   sleep gain vs earliest option, delay risk, Fuji badge, product name. One-sentence why per option.
3. Seats: car strip (16 cars) + seat grid for chosen car, recommended seats highlighted, Fuji-side marked.
4. Review: fare breakdown, change/refund rules, link IC card (mock), "Confirm booking (prototype, nothing is charged)".
5. Ticket: ticketless pass card with car/seat, gate instructions, Shinkansleep alarm auto-set from wake plan.
6. Simulate disruption: delay slider / cancel -> disruption agent proposes rebook; alarm shifts.
Shinkansleep look (cream/night palette, M PLUS Rounded 1c), Shinkansen pass-by on confirm.
