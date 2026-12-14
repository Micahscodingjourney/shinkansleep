# Shinkansleep 🚄😴

Shinkansen + sleep. An iOS alarm that watches your Shinkansen line and, when your train is
confirmed late, moves your alarm later so you get the extra sleep. Fail-safe: no data, old
data or a suspended line means your alarm rings at the normal time.

| Folder | What | Stack |
|---|---|---|
| `ios/` | The app | SwiftUI, iOS 26, AlarmKit, XcodeGen |
| `backend/` | Delay status API + silent push | Node 22, TypeScript, Hono |
| `docs/` | Architecture, API, browser preview | |

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the rules and team contracts.

## Workflow
- `main` is protected by convention: every change lands through a pull request from a
  `feat/…`, `fix/…` or `chore/…` branch, with CI green.
- Small commits, imperative subject lines (`Add WakePlanner cap rounding`).
