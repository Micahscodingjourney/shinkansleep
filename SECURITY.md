# Security

Shinkansleep wakes people up, so the two things that matter most are that nobody can tamper with
someone's alarm, and that the little personal data the app touches stays on the phone.

## What the app keeps, and where

| Data | Where it lives | Leaves the phone? |
| --- | --- | --- |
| Train plans, wake times, home location, sleep stages (HealthKit), ticket scans, wake journal | On the iPhone (UserDefaults / App Group / Application Support) | No |
| APNs push token + each plan's line and normal wake time | Server memory only (lost on restart) | Yes, so the server can push a delay |
| Crowd reports (line, kind, optional station) | Server (Postgres when configured), deleted after 90 days | Yes, tied only to a one-way hash of a random per-install id |
| Seat reports (line, station, car) | Server, folded into anonymous per-car counts | Yes, same hash, used only for duplicate checks in memory |
| Home location, calendar, camera, microphone / speech, motion, Health | On the iPhone / Watch only, processed on device | No |

There are no accounts, passwords, emails or analytics SDKs. Health data is read only, on device.

## Server protections

- **Validation:** every request body and query is parsed with a strict Zod schema; bodies over 64 KB get `413`.
- **Rate limits (per IP):** 120 burst / 2 per second on all `/v1/*`; device registrations 20 burst / 1 per 30 s;
  crowd reports 30 burst / 1 per 20 s plus 5 / 1 per 2 min per device; AI endpoints 30 burst / 1 per 2 s,
  plus a global hourly budget for Claude calls.
- **Memory cap:** at most 100,000 push registrations; new ones past that get `503`.
- **Admin routes** (`/v1/admin/*`: model, retrain, risk, history exports, foundation-forecast and graph-weights uploads;
  `/v1/cron/tick`; `/v1/history/export`) need a bearer token, compared in
  constant time. Each is off (`404`) until its token is set, and tokens shorter than 32 characters are refused.
- **Headers:** HSTS, `nosniff`, frame denial, a strict CSP on the HTML pages, no-referrer.
- **CORS:** browsers may only `GET` public data; they can't register devices, post reports or call admin routes.
- **LLM:** operator notices are wrapped as untrusted data in the prompt (any `operator_text` tag inside a notice is
  stripped, whatever its case or spacing, so it can't close the block early), and the model's output is checked
  against a schema and against the real line status before it is shown.
- **Retention:** crowd reports are deleted after `CROWD_REPORTS_RETENTION_DAYS` (default and maximum 90); train
  positions after `POSITIONS_RETENTION_DAYS` (default 7).
- **Container:** runs as the unprivileged `node` user, production dependencies only.

## App protections

- App Store builds always use the hosted HTTPS server; the server URL can only be changed in Debug builds.
- App Transport Security is on. The only plain-HTTP exception is `localhost`/`127.0.0.1` for local development.
- Deep links (`shinkansleep://buddy`, `report`) only fill in a screen for the user to confirm; text from
  them is stripped of control characters and length-capped.

## Owner checklist

1. Generate tokens with `openssl rand -hex 32`, one per variable (`CRON_TOKEN`, `ADMIN_TOKEN`,
   `HISTORY_EXPORT_TOKEN`). Put them in Render's environment and the matching GitHub Actions secrets only.
2. Keep the APNs `.p8` key, `ANTHROPIC_API_KEY` and `DATABASE_URL` only in Render's environment. Never commit them.
3. Set a monthly spending limit on the Anthropic console.
4. Turn on GitHub secret scanning, push protection and Dependabot alerts (Settings → Code security).
5. If a secret leaks (including pasting it into a chat, an issue or a screenshot): rotate it at its source,
   update Render and GitHub, then redeploy. For the bearer tokens: run `openssl rand -hex 32` again, paste the
   new value straight into Render and the GitHub secret, and don't print it anywhere else.

## Reporting a problem

Please open a private security advisory on GitHub (Security → Report a vulnerability) rather than a public issue.
