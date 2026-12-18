# Shipping Shinkansleep to the App Store

What's already done in the repo, and the steps only you can do (they need your Apple account,
your Mac and a hosting account). Do them in order: roughly 1 to 3 evenings, then Apple's review
(usually 1 to 3 days).

## Already done in code

- **App icon**: `ios/Shinkansleep/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png` (1024 px, no transparency).
- **Privacy manifests**: `ios/Shinkansleep/Resources/PrivacyInfo.xcprivacy` (UserDefaults reasons `CA92.1` and `1C8F.1` for the App Group; push token, plan data and rider reports, not linked, not tracking), plus one each in `ShinkansleepWidgets/`, `ShinkansleepWatch/` and `ShinkansleepWatchWidgets/` (UserDefaults only, nothing collected).
- **Release backend URL**: Release builds read `SHINKANSLEEP_BACKEND_URL` from `ios/project.yml`. A build script **stops Release builds** until you replace `https://CHANGE-ME.example.com`. Debug still uses `http://localhost:8787`.
- **Settings**: the backend URL field only shows in Debug builds. App Store users can't break their alarms with a wrong address. Demo delay stays: it's how a reviewer sees the feature.
- **Privacy policy and support pages** are served by the backend at `/privacy` and `/support`. Set `SUPPORT_EMAIL` on the server to show a contact address.
- Already set before: export compliance (`ITSAppUsesNonExemptEncryption = false`), AlarmKit usage text, iOS 26 deployment target.

## 1. Apple Developer Program (you, 1 to 2 days)

1. Enroll at <https://developer.apple.com/programs/enroll/> (USD 99 / JPY 12,980 a year). As an individual, your legal name is shown as the seller.
2. In App Store Connect → Business, accept the **Paid Apps** agreement only if you'll charge. A free app needs just the free agreement.

## 2. Host the delay server (you, about 1 hour)

The app needs a public **HTTPS** server. `backend/Dockerfile` works on any container host
(Fly.io, Render, Railway, Google Cloud Run). Run **one** instance (device registrations are in memory).

Environment variables:

| Var | Value |
| --- | --- |
| `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_KEY_P8` | From developer.apple.com → Keys → **+** → *Apple Push Notifications service*. Download the `.p8` once. For `APNS_KEY_P8`, paste the whole file including the BEGIN/END lines (one line is fine), or its base64 (`base64 -i AuthKey_XXXX.p8`). A bad key logs `[push] APNs disabled` and the server keeps running without push |
| `APNS_ENV` | `production` (TestFlight and App Store builds use production APNs) |
| `APNS_BUNDLE_ID` | `com.shinkansleep.app` (or yours, see step 3) |
| `SUPPORT_EMAIL` | An address you're happy to make public |
| `ODPT_CONSUMER_KEY` | Optional |

Check `https://<your-host>/healthz`, `/v1/status`, `/privacy`, `/support`.

## 3. Point the app at it (you or Claude, 5 min)

In `ios/project.yml`, set Release `SHINKANSLEEP_BACKEND_URL` to your server and `DEVELOPMENT_TEAM`
to your 10-character Team ID (Membership page). If `com.shinkansleep.app` is taken, change
`bundleIdPrefix` / `PRODUCT_BUNDLE_IDENTIFIER`. Then `cd ios && xcodegen`.

## 4. Create the app in App Store Connect (you, 30 min)

<https://appstoreconnect.apple.com> → Apps → **+** → New App: iOS, name **Shinkansleep**
(if taken, try "Shinkansleep: Delay Alarm"), primary language English (add Japanese later), bundle id from step 3, SKU `shinkansleep-1`.

Fill in:

- **Category**: Utilities (secondary: Travel).
- **Price**: Free. (Open-Meteo's free weather API is for non-commercial use. If you ever charge or add ads, buy an Open-Meteo plan or turn Live weather off.)
- **Age rating**: answer "None" to everything. Expect 4+.
- **App Privacy**: Data collection → Yes → *Identifiers → Device ID*, *Usage Data → Other usage data* and *User Content → Other user content* (rider reports). For all three: App Functionality, **not** linked to the user, **not** used for tracking.
- **Privacy Policy URL**: `https://<your-host>/privacy`. **Support URL**: `https://<your-host>/support`.

### Listing text (paste and tweak)

**Subtitle** (30 chars): `Sleep in when your train's late`

**Promotional text**: `Your Shinkansen is late? Your alarm knows. Sleep in, safely.`

**Description**:
> Shinkansleep is an alarm for Shinkansen commuters. When your train is confirmed delayed, it moves your alarm later so you get the extra sleep, never past the latest time you can safely wake up.
>
> • Set your wake-up time, your line and your max extra sleep
> • Uses Apple's alarm system, so it rings even in silent mode
> • Fail safe: no data, old data or a suspended line means your normal time
> • A Shinkansen blows past every time you tap, with smoke
> • Day and night scenes with Mount Fuji, plus live Tokyo weather
>
> Live delays come from JR East's public service status, which reports delays of 30 minutes or more on JR East Shinkansen lines (Tohoku, Hokkaido, Joetsu, Hokuriku, Yamagata, Akita). Other lines ring at your normal time. Not affiliated with any railway company.

**Keywords** (100 chars): `shinkansen,alarm,train,delay,commute,JR,bullet train,wake up,sleep,Tohoku,Joetsu,Hokuriku,新幹線,遅延`

### Screenshots

Required: **6.9" iPhone** (1320 × 2868 or 1290 × 2796). `cd ios && bundle exec fastlane screenshots`
takes all six on the iPhone 17 Pro Max simulator (Home with **Demo delay**, night, snow, heat, the
editor, onboarding), and `bundle exec fastlane upload_screenshots` uploads them.
See [`ios/fastlane/README.md`](../ios/fastlane/README.md). The listing text below is also in
`ios/fastlane/metadata/` for `fastlane upload_metadata`.

### App Review notes (paste into "Notes")

> Live delays only appear when a JR East Shinkansen line is delayed 30+ minutes, so you probably won't see one during review. To see the feature: Settings → turn on **Demo delay**. Every planned line is then treated as 25 minutes late, the next alarm moves later (within the "max extra sleep" setting) and the Home card shows "+N min sleep". No account or login is needed. Alarms use AlarmKit and ring at the scheduled time.

## 5. Archive and upload (you, on your Mac, 20 min)

1. Xcode 26 → open `ios/Shinkansleep.xcodeproj` → Signing & Capabilities: your team, automatic signing. Confirm **Push Notifications** and **Background Modes** appear.
2. Destination **Any iOS Device (arm64)** → Product → **Archive**.
3. Organizer → **Distribute App** → App Store Connect → Upload. Xcode switches `aps-environment` to production for you.
4. After processing (10 to 30 min), install it via **TestFlight** on your iPhone and test a real overnight alarm plus Demo delay.
5. Bump `CURRENT_PROJECT_VERSION` in `project.yml` for every new upload.

## 6. Submit

In the 1.0 version page, pick the build, add screenshots and notes, then **Add for Review → Submit**.
Choose "Manually release" if you want to pick the launch day.

## Known risks for review

- **Guideline 2.1 (completeness)**: if the server is down during review, the app still works but shows no data. Keep the server up and the Demo delay note in.
- **Data source**: the server reads JR East's public status page. Read JR East's site terms before launch. Delays under 30 min aren't reported there.
- **Device registrations are in memory**: a server restart drops them until each phone next opens or refreshes. Fine for launch; move to Redis/Postgres before scaling.
