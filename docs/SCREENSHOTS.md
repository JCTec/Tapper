# Screenshots and marketing assets

Every App Store screenshot and every image in the README is generated. Nothing
is cropped by hand, and no file in `AppStoreAssets/`, `InstagramAssets/`, or
`docs/assets/` should ever be edited directly — the next run replaces each of
them wholesale.

## The pipeline

```
AppStoreScreenshotUITests            fastlane snapshot drives the app on
  -ShowcaseData                      3 iPhones, then the iPad, status bar 9:41
        │
        ▼
fastlane/screenshots/en-US/          raw PNGs, already at upload sizes
  iPhone 17 Pro-01-dashboard.png     (<captureName>-<id>.png)
        │      AppStoreSimulatorCaptures/iPhone Duo inner-*.png  (by hand)
        ▼
Marketing/copy.json  ──────────►  Scripts/generate_appstore_assets.swift
  captions, palettes, targets         AppKit renderer
        │
        ├──► AppStoreAssets/         upload-ready, plain + captioned, no alpha
        ├──► InstagramAssets/        3 feed posts, 1080 × 1350
        ├──► docs/assets/            README hero, feature strip, icon
        └──► AppStoreSimulatorCaptures/   committed copies of every capture
```

## Commands

```sh
bundle exec fastlane screenshots   # capture on all devices, then render
bundle exec fastlane marketing     # re-render from existing captures (no simulator)
swift Scripts/generate_appstore_assets.swift   # what `marketing` runs
```

`marketing` is the fast path. Every capture is mirrored into
`AppStoreSimulatorCaptures/` as `<captureName>-<id>.png` and committed, so you
can re-render every size after a copy change without booting a simulator.

The renderer handles each size on its own. If a size's captures are missing,
the other sizes are still written, the generated README marks that size
**missing**, a warning prints what App Store Connect needs it for, and the run
exits 1.

## Devices

Sizes follow App Store Connect's
[screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/screenshot-specifications)
(checked 2026-11-26). Each simulator renders natively at an upload size, so the
renderer never upscales:

| Simulator | Native pixels | App Store display | Rule |
| --- | --- | --- | --- |
| iPhone 17 Pro Max | 1320 × 2868 | iPhone with Dynamic Island (large) | Optional; replaces the 6.5-inch set |
| iPhone 17 Pro | 1206 × 2622 | iPhone with Dynamic Island (medium) | **Required** |
| iPhone Duo | 1398 × 2034 | iPhone Duo outer | Required from April 2027 (iOS 27.1 SDK) |
| *(by hand)* | 2007 × 2853 | iPhone Duo inner | Required from April 2027 (iOS 27.1 SDK) |
| iPad Pro 13-inch (M5) | 2064 × 2752 | iPad 13-inch | Required because Tapper runs on iPad |

The old 6.5-inch set (iPhone 11 Pro Max) is gone: App Store Connect only asks
for it when there is no Dynamic Island (large) set.

These are declared in three places that must agree: `fastlane/Fastfile`
(`IPHONE_DEVICES`, `IPAD_DEVICES`), `fastlane/Snapfile` (`devices`, the iPhone
list), and `Marketing/copy.json` (`targets[].captureName`).

The `capture_screens` lane runs the iPhones and the iPad as two separate
snapshot passes. The iPad pass only runs when the app's
`TARGETED_DEVICE_FAMILY` includes iPad (`2`). An iPhone-only app still installs
on an iPad simulator in compatibility mode, and those captures would show the
iPhone layout, which App Store Connect rejects under Guideline 2.3.3.

The `prepare_simulators` lane runs first and creates any of them that the
machine is missing, using the newest installed iOS runtime. That is what makes
the capture reproducible on a fresh checkout or a CI runner.

Two Snapfile settings matter for how the captures look, and both exist to keep
successive runs identical:

- `override_status_bar(true)` pins the status bar to 9:41 with full battery and
  signal, instead of whatever the simulator clock happens to read.
- `dark_mode(true)` forces the dark appearance. The showcase gradients were
  designed against dark captures; without this the simulator defaults to light
  and the frames lose their contrast against the dark navy background.

## Editing the copy

Captions, subtitles, gradients, and text colours all live in
[`Marketing/copy.json`](../Marketing/copy.json). Change it, run
`bundle exec fastlane marketing`, and the renders update. No Swift edits needed.

```json
{
  "id": "02-push-ups",
  "showcaseFilename": "02-tap-to-count.png",
  "title": "Tap To Count",
  "subtitle": "Big controls for quick sessions.",
  "gradient": { "top": [255, 221, 79], "bottom": [249, 196, 44] },
  "titleColor": [9, 12, 25],
  "subtitleColor": [57, 48, 21]
}
```

Colours are `[red, green, blue]` in the 0–255 range, optionally with a fourth
alpha component.

`id` is the contract with the UI test: `snapshot("02-push-ups")` in
`AppStoreScreenshotUITests` must match the `id` here. Adding a screenshot means
adding a `snapshot(...)` call *and* an entry in this file.

## iPhone Duo inner screen

This one can't be automated. In Xcode 27.1, neither XCUIAutomation nor `simctl`
can unfold the simulator, so a person has to. The Duo simulator exposes both
screens: `--display=primary` is the outer screen (1398 × 2034) and
`--display=primary-1` is the inner one (2007 × 2853).

```sh
xcrun simctl boot "iPhone Duo"; open -a Simulator
xcrun simctl ui "iPhone Duo" appearance dark
xcrun simctl status_bar "iPhone Duo" override --time 9:41 --batteryState charged \
  --batteryLevel 100 --cellularBars 4 --wifiBars 3
# Build and `simctl install` the Debug app, then unfold the Duo in Simulator.
xcrun simctl launch --terminate-running-process "iPhone Duo" com.jctec.Tapper \
  -ShowcaseData -AppleLanguages "(en)" -AppleLocale en_US
# Navigate to each screen the UI test captures, and save each one:
xcrun simctl io "iPhone Duo" screenshot --display=primary-1 \
  "AppStoreSimulatorCaptures/iPhone Duo inner-01-dashboard.png"
bundle exec fastlane marketing
```

The file names must be `iPhone Duo inner-<id>.png`, one per `id` in
`Marketing/copy.json`: `01-dashboard`, `02-push-ups`, `03-sit-ups`, and
`04-squats`. Commit them so later runs, including CI, find them.

## Output

`AppStoreAssets/` — upload-ready:

| Directory | Contents |
| --- | --- |
| `iPhone-6.9-plain/`, `iPhone-6.9-showcase/` | 4 bare / 4 captioned, 1320 × 2868 |
| `iPhone-6.3-plain/`, `iPhone-6.3-showcase/` | 4 bare / 4 captioned, 1206 × 2622 |
| `iPhone-Duo-outer-plain/`, `iPhone-Duo-outer-showcase/` | 4 bare / 4 captioned, 1398 × 2034 |
| `iPhone-Duo-inner-plain/`, `iPhone-Duo-inner-showcase/` | 4 bare / 4 captioned, 2007 × 2853 |
| `iPad-13-previews/` | 3 captioned frames, 2064 × 2752 |
| `AppIcon-1024.png` | Copied from the asset catalog |
| `README.md` | Inventory with a rendered/missing status per size |

Every PNG is written without an alpha channel, because App Store Connect
rejects screenshots with transparency. `sips -g hasAlpha <file>` should print
`no`.

`InstagramAssets/` — feed posts, 1080 × 1350 (4:5 portrait):

| File | Contents |
| --- | --- |
| `01-all-your-counters.png`, `02-tap-to-count.png`, `03-stay-in-flow.png` | Title only, screen running off the bottom edge |
| `README.md` | Inventory, in posting order |

The posts are configured in the `instagram` section of `Marketing/copy.json`:
`screenshots` lists the ids to post, in order, and each reuses that
screenshot's title, gradient, and `showcaseFilename`. Captures come from
`sourceTarget` (the 6.9-inch iPhone). If that size is missing, the folder is
left as it was and the run prints a warning.

`docs/assets/` — README artwork:

| File | Purpose |
| --- | --- |
| `hero.png` | 2400 × 1000 banner: icon, wordmark, tagline, 3 stepped screens |
| `feature-01..04.png` | Captioned frames scaled to 620 px wide |
| `app-icon.png` | 256 px icon |

## Render styles

The renderer paints each frame in code with AppKit — there is no device-bezel
artwork and no ImageMagick dependency:

1. Vertical `NSGradient` background from the palette.
2. Title in `systemFont(weight: .black)`, subtitle in `.semibold`.
3. The screenshot clipped into a rounded rect with a drop shadow and a
   0.18-alpha white hairline stroke.

One layout covers every canvas shape. Text scales with the canvas width (capped
at 1.45× the 1320-px iPhone design). The subtitle sits below the measured title
height, so a wrapped title pushes it down instead of overlapping. The framed
screen is 71.7% of the canvas width, or narrower when that would not fit below
the captions, as on the iPad and the squat Duo outer canvas. Its corner radius
is the target's `frameCorner` multiplied by the frame width.

Instagram posts drop the subtitle and draw the screen at 64% of the canvas
width at full height, so the canvas edge cuts off its bottom. The counter
controls stay in view.

Plain renders use aspect fill. A capture of the wrong size gets cropped and
prints a warning; it is never stretched.

## Environment overrides

The script honours five variables, mainly for CI:

| Variable | Default |
| --- | --- |
| `TAPPER_PROJECT_ROOT` | current directory |
| `SCREENSHOT_INPUT_DIR` | searched first, then `fastlane/screenshots/en-US`, then `AppStoreSimulatorCaptures` |
| `APPSTORE_OUTPUT_DIR` | `AppStoreAssets` |
| `DOCS_ASSET_DIR` | `docs/assets` |
| `INSTAGRAM_OUTPUT_DIR` | `instagram.directory` in `Marketing/copy.json` (`InstagramAssets`) |

Every directory uses the same `<captureName>-<id>.png` naming. If a size's
captures can't be found, the script prints the directories it searched and
exits 1 once the other sizes are written. It never falls back to a guess.

## Troubleshooting

**"N of M App Store sizes are missing"** — the warnings above it name each size
and the file pattern searched. For the iPhone Duo inner display, follow
[iPhone Duo inner screen](#iphone-duo-inner-screen). For the other sizes, run
`bundle exec fastlane screenshots`.

**A device is missing on this machine** — `prepare_simulators` should create it.
If the device type genuinely does not exist in your Xcode, check with
`xcrun simctl list devicetypes` and update the three declaration sites above.

**Status bar shows the wrong time** — `override_status_bar` in the Snapfile pins
it to 9:41. Capturing through Xcode directly bypasses that, which is why the
lane is the supported path.
