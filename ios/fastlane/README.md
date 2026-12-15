# fastlane: App Store screenshots, listing text and TestFlight

One command takes every App Store screenshot. UI tests in
[`../ShinkansleepUITests/ScreenshotTests.swift`](../ShinkansleepUITests/ScreenshotTests.swift)
launch the app in **screenshot mode**, tap through it and save a PNG per screen on the
iPhone 17 Pro Max simulator (6.9", the size App Store Connect requires).

| # | Screen |
| --- | --- |
| 01 | Home, day scene, Demo delay (+25 min sleep), a Shinkansen blowing past |
| 02 | Home, night scene |
| 03 | Home, night scene with snow |
| 04 | Home, day scene with sweltering heat and a tumbleweed |
| 05 | The train editor |
| 06 | Onboarding, first page |

## Setup (once, on your Mac)

```sh
brew install xcodegen
gem install bundler          # Ruby 3.4+ recommended (brew install ruby)
cd ios
bundle install
```

You need Xcode 26 with the iPhone 17 Pro Max simulator (Xcode → Settings → Components).

## Take the screenshots

```sh
cd ios
bundle exec fastlane screenshots
```

About 5 minutes. The PNGs land in `ios/fastlane/screenshots/en-US/` (not committed). The status
bar shows 9:41 with full battery, like Apple's own screenshots.

No Mac handy? On GitHub: **Actions → Screenshots → Run workflow**, then download the
`app-store-screenshots` artifact from the run.

## Upload to App Store Connect

Uploads need an App Store Connect API key: App Store Connect → Users and Access →
Integrations → App Store Connect API → **+** (role *App Manager*). Download the `.p8` once, then:

```sh
export ASC_KEY_ID=XXXXXXXXXX
export ASC_ISSUER_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx
export ASC_KEY_PATH=~/keys/AuthKey_XXXXXXXXXX.p8   # or ASC_KEY_P8="$(cat …p8)"

bundle exec fastlane upload_screenshots   # replaces the screenshots on the version being prepared
bundle exec fastlane upload_metadata      # name, subtitle, description, keywords, URLs, review notes
bundle exec fastlane beta                 # signed Release build → TestFlight (bumps the build number)
```

The app must already exist in App Store Connect (step 4 of `docs/APP_STORE.md`). Nothing is
submitted for review: you still press **Submit** yourself. Never commit the `.p8` (it is gitignored).

`beta` signs with your Xcode account (automatic signing, team `PQ9B59WU25`), so run it on your Mac
with Xcode signed in.

## Listing text

`metadata/en-US/*.txt` is the App Store listing (from `docs/APP_STORE.md`), `metadata/review_information/notes.txt`
the note for App Review. Edit the files, then run `upload_metadata`.

## Changing the screenshots

- Add or change a shot in `ScreenshotTests.swift`. Name it with a number so it sorts in App Store order.
- Screenshot mode (`Shinkansleep/App/ScreenshotMode.swift`) is turned on by the `-ShinkansleepScreenshots`
  launch argument. Options: `-scene day|night|plain`, `-weather off|rain|snow|heat`, `-onboarding`, `-openEditor` (opens the first train's editor), and
  `-passBy <seconds>` to freeze the passing Shinkansen at that moment of its 0.9 s run.
  It uses its own wiped storage with two sample trains and Demo delay on, and never calls AlarmKit,
  so no permission prompt covers the screen. Normal launches are not affected.
- Other devices or languages: edit `Snapfile`.
