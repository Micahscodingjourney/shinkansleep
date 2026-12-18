# Shinkansleep booking (prototype)

An interactive prototype of Shinkansen ticket booking, built the Shinkansleep way: every plan
starts at your alarm and ends at your door. **It is not part of the iOS app or the backend**: no
real booking, no payment, nothing talks to operator systems. Fares follow published 2026 rules
(sources in `RESEARCH.md`, `research/fare-anchors.json` and comments in `engine/fares.js`);
timetables are a realistic pattern model and seat availability is simulated.

## Run it

```sh
cd prototypes/booking
npm ci && npm test          # 238 tests: engine, AI, golden intent set
python3 -m http.server 8765  # then open http://localhost:8765/
```

Plain ES modules, no build step. The page uses the Claude artifact `sample` capability for the
model and `dictation` for voice when it is published as an artifact; anywhere else it falls back
to the deterministic rules and still works end to end.

## What is in it

| Folder | What |
|---|---|
| `engine/` | Stations Tokyo to Hakata, places (first and last mile), pattern timetable, fares and products (standard, smartEX, EX予約, EX早特21/7/3, ファミリー早特7, ぷらっとこだま, Supreme Class), N700S seat map with Fuji side and oversized-baggage rows, delay-risk prior, wake planner, Pareto trip planner, rebooking rules |
| `ai/` | Where-to understanding (EN/JA/mixed, voice), grounded plan explanations, "ask" with engine tools and one-tap patches, disruption agent. LLM proposes, code disposes: schema checks, a grounding checker on every number, and a rules fallback for every feature |
| `web/`, `index.html` | The phone-style booking flow: trip, plans, seats, review, ticketless pass, disruption simulator, agent trace |
| `RESEARCH.md` | How SmartEX, Eki-net, e5489, IC-card ticketless boarding and the fare rules work, pain points, and what to copy from Trainline, DB, SNCF, airlines |
| `CONTRACT.md` | Module contract between engine, AI and UI |

## What makes it different

1. **Sleep-first planning.** Options show wake, leave, depart, arrive and door times; "most sleep"
   is a first-class objective next to price and speed.
2. **Cheapest legal product picked for you.** The engine prices every product you are eligible
   for (advance-purchase windows, membership, train type, group rules) and shows the saving.
3. **Seat intelligence.** Fuji side (E westbound, A eastbound, D in Green), seats together,
   oversized-baggage rows, car nearest your exit.
4. **Disruption autopilot.** A delay re-ranks rebook options under each product's real change and
   refund rules (2h+ express-fee refund, no-change products), and your Shinkansleep alarm moves.
5. **AI that can't make numbers up.** Every number in model text must match an engine fact or the
   sentence is replaced by a template.

## Known limits

Tokaido and Sanyo only; EX prices for pairs other than Tokyo to Kyoto, Shin-Osaka, Hiroshima and
Hakata are fitted (`model: true`); the announced 2027 fare rises are noted, not applied.
