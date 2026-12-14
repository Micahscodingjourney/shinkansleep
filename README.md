<div align="center">

<img src="docs/readme/hero.svg" alt="Shinkansleep: a bullet train blows past Mount Fuji at night" width="100%">

<br>

**新幹線 + sleep.** An iPhone alarm that watches your Shinkansen line and,<br>
when your train is *confirmed* late, quietly moves your alarm later. 😴

<br>

![iOS 26](https://img.shields.io/badge/iOS-26-1F4FA0?style=for-the-badge&logo=apple&logoColor=white)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?style=for-the-badge&logo=swift&logoColor=white)
![SwiftUI](https://img.shields.io/badge/SwiftUI-AlarmKit-0A84FF?style=for-the-badge&logo=swift&logoColor=white)
![Node 22](https://img.shields.io/badge/Node-22-00A68A?style=for-the-badge&logo=nodedotjs&logoColor=white)
![TypeScript](https://img.shields.io/badge/TypeScript-Hono-3178C6?style=for-the-badge&logo=typescript&logoColor=white)

[**How it works**](#-how-it-works) ·
[**Screens**](#-screens) ·
[**Quick start**](#-quick-start) ·
[**Architecture**](docs/ARCHITECTURE.md) ·
[**API**](docs/API.md)

</div>

<br>

## 🚄 Shinkansen late? Sleep in.

<table>
<tr>
<td width="340" align="center">
<img src="docs/readme/passby.gif" alt="Tapping the alarm card sends a bullet train blowing past in a puff of smoke, and the alarm flips from 06:00 to 06:25" width="300">
</td>
<td>

You set your train once: line, departure, how long you need to get ready.
Shinkansleep keeps an eye on the line overnight.

- 🛏️ **Late train, later alarm.** A confirmed 25 minute delay turns your
  06:00 alarm into 06:25, and tells you why.
- 🛡️ **Fail safe, always.** No data, stale data or a suspended line? Your
  alarm rings at the normal time. We only ever move it *later*, and only on a
  confirmed delay.
- ⏱️ **Never too late.** Extra sleep is capped (30 min by default) and never
  past the last moment you can still make the platform.
- 🚅 **Fun on purpose.** Tap or swipe anything and a bullet train blows past
  in that direction, leaving a puff of smoke. The clock flips like a
  departure board.
- 🗻 **Fuji at your window.** The Home screen is a day or night scene with
  Mount Fuji and the corner konbini, and it follows Tokyo's live weather.

</td>
</tr>
</table>

## 🧭 How it works

```mermaid
flowchart LR
    A["⏰ Plan saved<br/>alarm set at normal time"] --> B{"🚄 Line status<br/>push · background refresh · app open"}
    B -- "on time / no data / stale" --> C["🔔 Ring at normal time"]
    B -- "suspended" --> D["🔔 Ring at normal time<br/>+ 'line suspended' alert"]
    B -- "confirmed delay ≥ 10 min" --> E["😴 Move alarm later<br/>capped · rounded down to 5 min"]
```

**A worked example.** Your Hayabusa leaves at **07:05**, you need **45 min** to
get ready, and your normal alarm is **06:00**. At 05:10 the Tōhoku line reports a
**25 min** delay:

| Step | Rule | Result |
|---|---|---|
| Delay | Ignore anything under 10 min | 25 min ✅ |
| Cap | Max extra sleep (default 30 min) | 25 min |
| Safety | Never past `departure + delay − prep` = 06:45 | 25 min |
| Rounding | Round **down** to 5 min steps | 25 min |
| **Alarm** | | **06:00 → 06:25** 🎉 |

The rules live in one pure, fully unit-tested function: `WakePlanner.decide` in
[`ios/Shinkansleep/Core`](ios/Shinkansleep/Core).

## 📱 Screens

<div align="center">

<table>
<tr>
<td align="center"><img src="docs/readme/home-day.png" width="230" alt="Home screen by day: cream sky, Mount Fuji, a konbini and the next alarm at 06:00"><br><sub><b>Day</b> · on time</sub></td>
<td align="center"><img src="docs/readme/delayed.png" width="230" alt="Home screen with the alarm moved to 06:25 and a '+25 min sleep' pill"><br><sub><b>Delayed</b> · +25 min sleep</sub></td>
<td align="center"><img src="docs/readme/home-night.png" width="230" alt="Home screen at night: blue sky, stars, moon and a glowing konbini"><br><sub><b>Night</b> · stars and a glowing konbini</sub></td>
</tr>
<tr>
<td align="center"><img src="docs/readme/rain.png" width="230" alt="Home screen with rain falling over the scene"><br><sub><b>Rain</b> in Tokyo</sub></td>
<td align="center"><img src="docs/readme/snow.png" width="230" alt="Home screen at night with snow falling"><br><sub><b>Snow</b> at night</sub></td>
<td align="center"><img src="docs/readme/heat.png" width="230" alt="Home screen in a heatwave with wilting plants and a tumbleweed"><br><sub><b>Sweltering</b> · wilting plants, tumbleweed</sub></td>
</tr>
</table>

</div>

> [!TIP]
> Want to poke at it without Xcode? Open the clickable
> [browser preview](https://claude.ai/artifact/7x7itpfTNjcRAL5CD6Bc3H)
> (source in [`docs/preview`](docs/preview)). Tap the sun to open Settings and
> drag the demo delay to watch the clock flip.

## 🗾 Line coverage

| Line | Live status | Where it comes from |
|---|:---:|---|
| Tōhoku · Yamagata · Akita · Jōetsu · Hokuriku · Hokkaidō | 🟢 | JR East public status page (reports delays of 30 min or more) |
| Any line with an ODPT feed | 🟡 | [ODPT](https://www.odpt.org/) `odpt:TrainInformation`, with a consumer key |
| Tōkaidō · San'yō · Kyūshū · Nishi-Kyūshū | ⚪ | No public feed yet, so the alarm rings at your normal time |

## ⚡ Quick start

<details open>
<summary><b>📱 iOS app</b> · Xcode 26, iPhone on iOS 26</summary>

```sh
brew install xcodegen
cd ios && xcodegen && open Shinkansleep.xcodeproj
```

Pick your signing team, run on a real iPhone (AlarmKit alarms only ring on a
device), and allow **Alarms** and **Notifications**. No real delay handy? Turn
on **Settings → Demo delay**. Full guide: [`ios/README.md`](ios/README.md).

</details>

<details>
<summary><b>🖥️ Backend</b> · Node 22</summary>

```sh
cd backend
npm install
npm run dev        # http://localhost:8787
npm test
```

Fake a delay without touching the network:

```sh
MOCK_STATUS='{"tohoku":{"kind":"delayed","delayMinutes":25,"message":"Snow near Sendai"}}' \
DISABLE_PROVIDERS=jreast npm run dev
curl localhost:8787/v1/status/tohoku
```

APNs keys, ODPT and every env var: [`backend/README.md`](backend/README.md).

</details>

## 🏗️ What's inside

```
shinkansleep/
├── ios/                 📱 SwiftUI app · AlarmKit · XcodeGen
│   └── Shinkansleep/
│       ├── Core/        🧠 Models + WakePlanner (pure Swift, unit-tested)
│       ├── Services/    ⏰ Alarms, background refresh, push, API client
│       ├── Features/    🖼️ Home, Alarm editor, Settings, Onboarding
│       └── Animations/  🚅 Pass-by train, smoke, flip clock, haptics
├── backend/             🖥️ Node 22 · Hono · delay status + silent APNs push
└── docs/                📚 Architecture, API, browser preview
```

```mermaid
flowchart LR
    JR["JR East status page"] --> AG
    OD["ODPT API"] --> AG
    MK["Mock / demo"] --> AG
    AG["Backend aggregator<br/>60 s cache"] -->|GET /v1/status| APP["📱 Shinkansleep"]
    AG -->|silent APNs push| APP
    APP -->|WakePlanner| AK["⏰ AlarmKit alarm"]
```

## 🤝 Contributing

- `main` only changes through pull requests from `feat/…`, `fix/…` or `chore/…`
  branches, with CI green.
- Small commits with imperative subject lines (`Add WakePlanner cap rounding`).
- The product rules in [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) are
  non-negotiable. When in doubt, ring at the normal time.

<br>

<div align="center">
<sub>Made for everyone who has ever stood on a cold platform at 6 a.m. waiting for a late train. 🚄💤</sub>
</div>
